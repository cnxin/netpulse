import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/network_models.dart';
import '../models/ops_models.dart';
import '../utils/address_converter.dart';
import '../utils/formatters.dart';

typedef SslInspectFn = Future<SslCertInfo> Function({
  required String rawHost,
  int? portOverride,
  String? connectIpOverride,
  Duration timeout,
});

class SslService {
  static Future<SslCertInfo> inspect({
    required String rawHost,
    int? portOverride,
    String? connectIpOverride,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final parsed = AddressConverter.parseHostPort(rawHost);
    final host = parsed.host.trim();
    final port = portOverride ?? parsed.port ?? 443;
    if (host.isEmpty || port < 1 || port > 65535) {
      throw const FormatException('请输入有效的域名与端口（如 github.com:443）');
    }

    final sw = Stopwatch()..start();
    final target = (connectIpOverride != null && connectIpOverride.trim().isNotEmpty)
        ? connectIpOverride.trim()
        : host;

    final rawSocket = await Socket.connect(target, port, timeout: timeout);
    final connectedIp = rawSocket.remoteAddress.address;
    var trusted = true;
    SecureSocket? secure;
    try {
      secure = await SecureSocket.secure(
        rawSocket,
        host: host,
        onBadCertificate: (_) {
          trusted = false;
          return true;
        },
      ).timeout(timeout);
      sw.stop();
      final cert = secure.peerCertificate;
      if (cert == null) {
        throw StateError('服务端未返回 X.509 证书');
      }
      final now = DateTime.now();
      final days = cert.endValidity.difference(now).inDays;
      final sha1 = cert.sha1
          .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
          .join(':');
      return SslCertInfo(
        host: host,
        port: port,
        connectedIp: connectedIp,
        subject: cert.subject,
        issuer: cert.issuer,
        commonName: _extractCn(cert.subject) ?? host,
        issuerCn: _extractCn(cert.issuer) ?? cert.issuer,
        validFrom: cert.startValidity,
        validTo: cert.endValidity,
        daysRemaining: days,
        isTrusted: trusted,
        sha1Hex: sha1,
        protocol: secure.selectedProtocol?.isNotEmpty == true
            ? 'TLS (${secure.selectedProtocol})'
            : 'TLS',
        elapsedMs: sw.elapsedMilliseconds,
        pem: cert.pem,
      );
    } finally {
      secure?.destroy();
      rawSocket.destroy();
    }
  }

  static String? _extractCn(String dn) {
    final m = RegExp(r'(?:^|/|,\s*)CN=([^/,]+)').firstMatch(dn);
    return m?.group(1)?.trim();
  }

  static const String _watchlistKey = 'np_ssl_batch_watchlist_v1';

  /// Parses multi-line batch SSL targets:
  /// `host`, `host:port`, `https://host:port/path`, `host:port@connectIp`, optional `,label`.
  static List<SslBatchTarget> parseBatchTargets(String raw) {
    final out = <SslBatchTarget>[];
    final seen = <String>{};
    for (final line in raw.replaceAll('\r\n', '\n').split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
      final commaIdx = trimmed.indexOf(',');
      final spec = (commaIdx >= 0 ? trimmed.substring(0, commaIdx) : trimmed).trim();
      final label = commaIdx >= 0 ? trimmed.substring(commaIdx + 1).trim() : null;
      if (spec.isEmpty) continue;

      String hostSpec = spec;
      String? connectIp;
      final atIdx = spec.lastIndexOf('@');
      if (atIdx > 0 && !spec.substring(0, atIdx).contains('://')) {
        hostSpec = spec.substring(0, atIdx).trim();
        final ipPart = spec.substring(atIdx + 1).trim();
        if (ipPart.isNotEmpty) connectIp = ipPart;
      }

      final parsed = AddressConverter.parseHostPort(hostSpec);
      final host = parsed.host.trim();
      final port = (parsed.port ?? 443).clamp(1, 65535);
      if (host.isEmpty) continue;
      final key = '${host.toLowerCase()}:$port@${connectIp ?? ""}';
      if (seen.add(key)) {
        out.add(SslBatchTarget(
          raw: trimmed,
          host: host,
          port: port,
          connectIp: connectIp,
          label: (label != null && label.isNotEmpty) ? label : null,
        ));
      }
    }
    return out;
  }

  static String classifyCert(SslCertInfo cert) {
    if (!cert.isTrusted || cert.daysRemaining < 7) return 'crit';
    if (cert.daysRemaining < 30) return 'warn';
    return 'ok';
  }

  /// Inspects multiple TLS endpoints concurrently and streams progress snapshots.
  static Stream<({List<SslBatchItem> items, int completed, int total, bool done})> inspectBatch({
    required List<SslBatchTarget> targets,
    int concurrency = 6,
    Duration timeout = const Duration(seconds: 6),
    bool Function()? isCancelled,
    @visibleForTesting SslInspectFn? inspectFn,
  }) async* {
    if (targets.isEmpty) {
      yield (items: const [], completed: 0, total: 0, done: true);
      return;
    }
    final results = targets
        .map((t) => SslBatchItem(target: t, status: 'pending'))
        .toList();
    yield (items: List<SslBatchItem>.from(results), completed: 0, total: targets.length, done: false);

    final runner = inspectFn ?? inspect;
    final ctrl = StreamController<int>();
    var nextIdx = 0;
    var completed = 0;
    final workers = concurrency.clamp(1, math.min(16, targets.length)).toInt();

    Future<void> worker() async {
      while (true) {
        if (isCancelled != null && isCancelled()) return;
        if (nextIdx >= targets.length) return;
        final i = nextIdx++;
        final t = targets[i];
        try {
          final cert = await runner(
            rawHost: t.host,
            portOverride: t.port,
            connectIpOverride: t.connectIp,
            timeout: timeout,
          );
          if (isCancelled != null && isCancelled()) return;
          results[i] = SslBatchItem(target: t, status: classifyCert(cert), cert: cert);
        } catch (e) {
          results[i] = SslBatchItem(target: t, status: 'error', error: '$e');
        }
        completed++;
        if (!ctrl.isClosed) ctrl.add(completed);
      }
    }

    final doneFuture = Future.wait(List.generate(workers, (_) => worker())).whenComplete(() {
      if (!ctrl.isClosed) ctrl.close();
    });
    await for (final n in ctrl.stream) {
      yield (items: List<SslBatchItem>.from(results), completed: n, total: targets.length, done: false);
    }
    await doneFuture;
    yield (items: List<SslBatchItem>.from(results), completed: completed, total: targets.length, done: true);
  }

  static Future<String> loadBatchWatchlist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_watchlistKey) ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<void> saveBatchWatchlist(String text) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_watchlistKey, text);
  }

  static String exportBatchCsv(List<SslBatchItem> items, {bool privacyMode = false}) {
    final buf = StringBuffer('target,connect_ip,label,status,days_remaining,trusted,common_name,issuer,valid_to,rtt_ms,error\n');
    for (final it in items) {
      final c = it.cert;
      final rawIp = it.target.connectIp ?? c?.connectedIp ?? '';
      buf.writeln([
        csvEscape(maskIp(it.target.displayTarget, privacyMode)),
        csvEscape(rawIp.isEmpty ? '' : maskIp(rawIp, privacyMode)),
        csvEscape(it.target.label ?? ''),
        it.status,
        '${c?.daysRemaining ?? ""}',
        c == null ? '' : (c.isTrusted ? 'true' : 'false'),
        csvEscape(c?.commonName ?? ''),
        csvEscape(c?.issuerCn ?? ''),
        csvEscape(c != null ? formatDate(c.validTo) : ''),
        '${c?.elapsedMs ?? ""}',
        csvEscape(it.error ?? ''),
      ].join(','));
    }
    return buf.toString();
  }

  static String exportBatchMarkdown(List<SslBatchItem> items) {
    final buf = StringBuffer()
      ..writeln('# NetPulse SSL 证书批量巡检报告')
      ..writeln()
      ..writeln('- **巡检时间**：${formatDateTime(DateTime.now())}')
      ..writeln('- **总数**：${items.length} · 紧急/不可信：${items.where((e) => e.status == "crit").length} · 即将到期：${items.where((e) => e.status == "warn").length} · 失败：${items.where((e) => e.status == "error").length}')
      ..writeln()
      ..writeln('| 目标 | 状态 | 剩余天数 | CN | 颁发机构 | 到期日 | 说明 |')
      ..writeln('| :--- | :--- | ---: | :--- | :--- | :--- | :--- |');
    for (final it in items) {
      final c = it.cert;
      buf.writeln(
        '| ${it.target.displayTarget} | ${it.status.toUpperCase()} | ${c?.daysRemaining ?? "—"} | '
        '${c?.commonName ?? "—"} | ${c?.issuerCn ?? "—"} | '
        '${c != null ? formatDate(c.validTo) : "—"} | ${it.error ?? (c != null && !c.isTrusted ? "不受信任" : "")} |',
      );
    }
    return buf.toString();
  }
}

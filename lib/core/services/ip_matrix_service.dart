import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/network_models.dart';
import '../models/ops_models.dart';
import '../utils/formatters.dart';
import '../utils/subnet_math.dart';
import 'probe_service.dart';

typedef IpMatrixProbeFn = Future<({bool pingOk, List<int> openPorts, double? rttMs})> Function(
  String ip,
  List<int> ports,
  bool enablePing,
  Duration timeout,
);

/// IP asset matrix target parser, concurrent scanner, snapshot store & diff helper.
class IpMatrixService {
  static const String _snapshotsKey = 'np_ip_matrix_snapshots_v1';
  static const int maxSnapshots = 15;
  static const List<int> defaultPorts = [22, 23, 80, 443, 3389];
  static const List<int> presetPorts = [22, 23, 53, 80, 443, 445, 3306, 3389, 5900, 6379, 8080, 8443];

  /// Parses CIDR (`10.0.0.0/24`), range (`10.0.0.1-50` or `10.0.0.1-10.0.0.50`),
  /// single IPv4, or CSV/text lines (`ip,label,group`, skipping `#` comments & headers).
  static ({List<IpMatrixTarget> targets, bool truncated, String? error, String? cidr24Prefix})
      parseTargets(String raw, {int maxHosts = 4096}) {
    final text = raw.trim();
    if (text.isEmpty) {
      return (targets: const [], truncated: false, error: '请输入 CIDR、IP 段或 CSV 资产列表', cidr24Prefix: null);
    }

    final seen = <String>{};
    final out = <IpMatrixTarget>[];
    var truncated = false;
    String? cidr24Prefix;

    void addTarget(String ip, {String label = '', String group = ''}) {
      if (out.length >= maxHosts) {
        truncated = true;
        return;
      }
      if (seen.add(ip)) {
        out.add(IpMatrixTarget(ip: ip, label: label.trim(), group: group.trim()));
      }
    }

    final lines = text.replaceAll('\r\n', '\n').split('\n');
    final nonCommentLines = lines
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('#'))
        .toList();

    for (var idx = 0; idx < nonCommentLines.length; idx++) {
      final line = nonCommentLines[idx];
      // CSV header skip
      if (idx == 0 && RegExp(r'^(ip|address|host|主机|地址)\b', caseSensitive: false).hasMatch(line)) {
        if (SubnetMath.parseIpv4(line.split(RegExp(r'[,\t;]')).first.trim()) == null) continue;
      }

      final cols = line.split(RegExp(r'[,\t;]'));
      final head = cols[0].trim();
      final label = cols.length > 1 ? cols[1].trim() : '';
      final group = cols.length > 2 ? cols[2].trim() : '';

      if (head.contains('/')) {
        final info = SubnetMath.calculateIpv4(head);
        if (info == null) continue;
        if (info.prefix == 24 && nonCommentLines.length == 1) {
          final parts = SubnetMath.intToIpv4(info.networkInt).split('.');
          cidr24Prefix = '${parts[0]}.${parts[1]}.${parts[2]}';
        }
        final start = info.prefix >= 31 ? info.networkInt : info.networkInt + 1;
        final end = info.prefix >= 31 ? info.broadcastInt : info.broadcastInt - 1;
        for (var v = start; v <= end; v++) {
          addTarget(SubnetMath.intToIpv4(v), label: label, group: group);
          if (out.length >= maxHosts && v < end) {
            truncated = true;
            break;
          }
        }
      } else if (head.contains('-')) {
        final ab = head.split('-');
        if (ab.length != 2) continue;
        final startIp = SubnetMath.parseIpv4(ab[0].trim());
        if (startIp == null) continue;
        int? endIp = SubnetMath.parseIpv4(ab[1].trim());
        if (endIp == null) {
          final lastOct = int.tryParse(ab[1].trim());
          if (lastOct != null && lastOct >= 0 && lastOct <= 255) {
            endIp = (startIp & 0xFFFFFF00) | lastOct;
          }
        }
        if (endIp == null || endIp < startIp) continue;
        final count = math.min(endIp - startIp + 1, maxHosts + 1);
        for (var i = 0; i < count; i++) {
          addTarget(SubnetMath.intToIpv4(startIp + i), label: label, group: group);
        }
        if (endIp - startIp + 1 > maxHosts) truncated = true;
      } else {
        final ipInt = SubnetMath.parseIpv4(head);
        if (ipInt != null) {
          addTarget(SubnetMath.intToIpv4(ipInt), label: label, group: group);
        }
      }
      if (truncated) break;
    }

    if (out.isEmpty) {
      return (
        targets: const [],
        truncated: false,
        error: '未能解析出有效 IPv4 地址（支持如 192.168.1.0/24、10.0.0.1-50 或 CSV 行 ip,名称,分组）',
        cidr24Prefix: null,
      );
    }

    return (targets: out, truncated: truncated, error: null, cidr24Prefix: cidr24Prefix);
  }

  static Future<({bool pingOk, List<int> openPorts, double? rttMs})> _defaultProbe(
    String ip,
    List<int> ports,
    bool enablePing,
    Duration timeout,
  ) async {
    var pingOk = false;
    double? bestRtt;
    final openPorts = <int>[];

    final futures = <Future<void>>[];
    if (enablePing) {
      futures.add(ProbeService.pingOnce(seq: 1, host: ip, timeout: timeout).then((sample) {
        if (sample.status == ProbeStatus.ok) {
          pingOk = true;
          if (sample.rttMs != null && (bestRtt == null || sample.rttMs! < bestRtt!)) {
            bestRtt = sample.rttMs;
          }
        }
      }).catchError((_) {}));
    }
    for (final p in ports) {
      futures.add(ProbeService.tcpingOnce(seq: 1, host: ip, port: p, timeout: timeout).then((sample) {
        if (sample.status == ProbeStatus.ok) {
          openPorts.add(p);
          if (sample.rttMs != null && (bestRtt == null || sample.rttMs! < bestRtt!)) {
            bestRtt = sample.rttMs;
          }
        }
      }).catchError((_) {}));
    }
    await Future.wait(futures);
    openPorts.sort();
    return (pingOk: pingOk, openPorts: openPorts, rttMs: bestRtt);
  }

  /// Scans [targets] with a bounded worker pool and streams progress snapshots.
  static Stream<({List<IpMatrixEntry> entries, int completed, int total, bool done})> scan({
    required List<IpMatrixTarget> targets,
    List<int> ports = defaultPorts,
    bool enablePing = true,
    int concurrency = 32,
    Duration timeout = const Duration(milliseconds: 900),
    bool Function()? isCancelled,
    @visibleForTesting IpMatrixProbeFn? probeFn,
  }) async* {
    if (targets.isEmpty) {
      yield (entries: const [], completed: 0, total: 0, done: true);
      return;
    }

    final results = List<IpMatrixEntry>.generate(
      targets.length,
      (i) => IpMatrixEntry(
        ip: targets[i].ip,
        label: targets[i].label,
        group: targets[i].group,
        status: 'pending',
      ),
    );
    yield (entries: List<IpMatrixEntry>.from(results), completed: 0, total: targets.length, done: false);

    final runner = probeFn ?? _defaultProbe;
    final ctrl = StreamController<int>();
    var nextIdx = 0;
    var completed = 0;
    final workerCount = concurrency.clamp(1, math.min(128, targets.length)).toInt();

    Future<void> worker() async {
      while (true) {
        if (isCancelled != null && isCancelled()) return;
        if (nextIdx >= targets.length) return;
        final i = nextIdx++;
        final t = targets[i];
        try {
          final r = await runner(t.ip, ports, enablePing, timeout);
          if (isCancelled != null && isCancelled()) return;
          final online = r.pingOk || r.openPorts.isNotEmpty;
          results[i] = IpMatrixEntry(
            ip: t.ip,
            label: t.label,
            group: t.group,
            status: online ? 'online' : 'offline',
            rttMs: r.rttMs,
            openPorts: r.openPorts,
            pingOk: r.pingOk,
          );
        } catch (_) {
          results[i] = IpMatrixEntry(ip: t.ip, label: t.label, group: t.group, status: 'offline');
        }
        completed++;
        if (!ctrl.isClosed) ctrl.add(completed);
      }
    }

    final allWorkers = Future.wait(List.generate(workerCount, (_) => worker())).whenComplete(() {
      if (!ctrl.isClosed) ctrl.close();
    });

    final emitSw = Stopwatch()..start();
    await for (final doneCount in ctrl.stream) {
      if (emitSw.elapsedMilliseconds >= 80 || doneCount == targets.length) {
        emitSw.reset();
        yield (
          entries: List<IpMatrixEntry>.from(results),
          completed: doneCount,
          total: targets.length,
          done: false,
        );
      }
    }
    await allWorkers;

    yield (
      entries: List<IpMatrixEntry>.from(results),
      completed: completed,
      total: targets.length,
      done: true,
    );
  }

  static Future<List<IpMatrixSnapshot>> loadSnapshots() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_snapshotsKey);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(IpMatrixSnapshot.fromJson)
          .where((s) => s.id.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<void> saveSnapshots(List<IpMatrixSnapshot> items) async {
    final prefs = await SharedPreferences.getInstance();
    final trimmed = items.take(maxSnapshots).map((e) => e.toJson()).toList();
    await prefs.setString(_snapshotsKey, jsonEncode(trimmed));
  }

  /// Compares [baseline] snapshot against [current] scan entries.
  static ({
    List<IpMatrixDiffRow> rows,
    int added,
    int removed,
    int portsChanged,
    int unchanged,
  }) diffSnapshots(List<IpMatrixEntry> baseline, List<IpMatrixEntry> current) {
    final bMap = <String, IpMatrixEntry>{for (final e in baseline) e.ip: e};
    final cMap = <String, IpMatrixEntry>{for (final e in current) e.ip: e};
    final allIps = <String>{...bMap.keys, ...cMap.keys}.toList()
      ..sort((a, b) => (SubnetMath.parseIpv4(a) ?? 0).compareTo(SubnetMath.parseIpv4(b) ?? 0));

    final rows = <IpMatrixDiffRow>[];
    var added = 0;
    var removed = 0;
    var portsChanged = 0;
    var unchanged = 0;

    for (final ip in allIps) {
      final b = bMap[ip];
      final c = cMap[ip];
      final bUp = b?.isOnline ?? false;
      final cUp = c?.isOnline ?? false;
      final label = (c?.label.isNotEmpty == true ? c!.label : b?.label) ?? '';

      if (!bUp && cUp) {
        added++;
        rows.add(IpMatrixDiffRow(
          ip: ip,
          label: label,
          kind: IpMatrixDiffKind.added,
          before: b,
          after: c,
          addedPorts: c?.openPorts ?? const [],
        ));
      } else if (bUp && !cUp) {
        removed++;
        rows.add(IpMatrixDiffRow(
          ip: ip,
          label: label,
          kind: IpMatrixDiffKind.removed,
          before: b,
          after: c,
          removedPorts: b?.openPorts ?? const [],
        ));
      } else if (bUp && cUp) {
        final bp = (b?.openPorts ?? const []).toSet();
        final cp = (c?.openPorts ?? const []).toSet();
        final addP = cp.difference(bp).toList()..sort();
        final remP = bp.difference(cp).toList()..sort();
        if (addP.isNotEmpty || remP.isNotEmpty) {
          portsChanged++;
          rows.add(IpMatrixDiffRow(
            ip: ip,
            label: label,
            kind: IpMatrixDiffKind.portsChanged,
            before: b,
            after: c,
            addedPorts: addP,
            removedPorts: remP,
          ));
        } else {
          unchanged++;
        }
      }
    }

    return (rows: rows, added: added, removed: removed, portsChanged: portsChanged, unchanged: unchanged);
  }

  static String exportEntriesCsv(List<IpMatrixEntry> entries, {bool privacyMode = false}) {
    final buf = StringBuffer('ip,label,group,status,ping_ok,rtt_ms,open_ports\n');
    for (final e in entries) {
      buf.writeln([
        maskIp(e.ip, privacyMode),
        csvEscape(e.label),
        csvEscape(e.group),
        e.status,
        e.pingOk ? '1' : '0',
        e.rttMs?.toStringAsFixed(2) ?? '',
        csvEscape(e.openPorts.join(' ')),
      ].join(','));
    }
    return buf.toString();
  }

  static String exportDiffCsv(List<IpMatrixDiffRow> rows, {bool privacyMode = false}) {
    final buf = StringBuffer('ip,label,change,added_ports,removed_ports\n');
    for (final r in rows) {
      final tag = switch (r.kind) {
        IpMatrixDiffKind.added => 'ADDED',
        IpMatrixDiffKind.removed => 'REMOVED',
        IpMatrixDiffKind.portsChanged => 'PORTS_CHANGED',
        IpMatrixDiffKind.unchanged => 'UNCHANGED',
      };
      buf.writeln([
        maskIp(r.ip, privacyMode),
        csvEscape(r.label),
        tag,
        csvEscape(r.addedPorts.join(' ')),
        csvEscape(r.removedPorts.join(' ')),
      ].join(','));
    }
    return buf.toString();
  }
}

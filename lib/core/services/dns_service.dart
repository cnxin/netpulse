import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/batch2_models.dart';
import '../models/network_models.dart';
import '../utils/address_converter.dart';
import '../utils/app_info.dart';
import 'proxy_test_service.dart';
import 'system_info_service.dart';

typedef DnsProxySpec = ({String mode, String host, int port, String label});

class DnsService {
  static const List<String> recordTypes = [
    'A', 'AAAA', 'CNAME', 'MX', 'TXT', 'NS', 'SOA', 'SRV', 'CAA', 'PTR',
  ];

  static const Map<int, String> _typeIdNames = {
    1: 'A', 2: 'NS', 5: 'CNAME', 6: 'SOA', 12: 'PTR',
    15: 'MX', 16: 'TXT', 28: 'AAAA', 33: 'SRV', 257: 'CAA',
  };

  static const List<({String name, String endpoint, bool overseas})> defaultResolvers = [
    (name: '阿里 DoH', endpoint: 'https://dns.alidns.com/resolve', overseas: false),
    (name: '腾讯 DoH', endpoint: 'https://doh.pub/resolve', overseas: false),
    (name: 'Cloudflare DoH', endpoint: 'https://cloudflare-dns.com/dns-query', overseas: true),
    (name: 'Google DoH', endpoint: 'https://dns.google/resolve', overseas: true),
  ];

  static bool isOverseasResolver(String name) =>
      defaultResolvers.any((r) => r.name == name && r.overseas);

  /// Extracts a usable HTTP/SOCKS5 proxy from [SystemProxyInfo] (Windows registry, macOS scutil, Linux env).
  static DnsProxySpec? parseSystemProxy(SystemProxyInfo info) {
    final candidates = <(String? raw, String defaultMode)>[
      if (info.httpsEnabled) (info.httpsProxy, 'http'),
      if (info.httpEnabled) (info.httpProxy, 'http'),
      if (info.socksEnabled) (info.socksProxy, 'socks5'),
    ];
    for (final (raw, defMode) in candidates) {
      final parsed = parseProxyAddress(raw, defaultMode: defMode);
      if (parsed != null) return parsed;
    }
    return null;
  }

  /// Parses proxy strings such as `127.0.0.1:7890`, `http://127.0.0.1:7897`,
  /// `http=127.0.0.1:7890;https=127.0.0.1:7891`, or `socks=127.0.0.1:7891`.
  static DnsProxySpec? parseProxyAddress(String? raw, {String defaultMode = 'http'}) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    // Windows per-scheme `ProxyServer`: `http=127.0.0.1:7890;https=127.0.0.1:7891;socks=127.0.0.1:7892`
    if (trimmed.contains('=')) {
      final byScheme = <String, String>{};
      for (final part in trimmed.split(';')) {
        final eq = part.indexOf('=');
        if (eq <= 0) continue;
        byScheme[part.substring(0, eq).trim().toLowerCase()] = part.substring(eq + 1).trim();
      }
      for (final entry in const [('https', 'http'), ('http', 'http'), ('socks5', 'socks5'), ('socks', 'socks5')]) {
        final val = byScheme[entry.$1];
        if (val != null && val.isNotEmpty) {
          final p = parseProxyAddress(val, defaultMode: entry.$2);
          if (p != null) return p;
        }
      }
      return null;
    }

    var mode = defaultMode;
    var rest = trimmed;
    final schemeIdx = rest.indexOf('://');
    if (schemeIdx > 0) {
      final scheme = rest.substring(0, schemeIdx).toLowerCase();
      rest = rest.substring(schemeIdx + 3);
      if (scheme.startsWith('socks')) {
        mode = 'socks5';
      } else if (scheme == 'http' || scheme == 'https') {
        mode = 'http';
      }
    }
    // Strip trailing slash / path if any
    final slashIdx = rest.indexOf('/');
    if (slashIdx > 0) rest = rest.substring(0, slashIdx);
    // Strip credentials if present
    final atIdx = rest.lastIndexOf('@');
    if (atIdx >= 0) rest = rest.substring(atIdx + 1);

    String host;
    int? port;
    if (rest.startsWith('[')) {
      final close = rest.indexOf(']');
      if (close <= 1) return null;
      host = rest.substring(1, close);
      if (close + 2 <= rest.length && rest[close + 1] == ':') {
        port = int.tryParse(rest.substring(close + 2));
      }
    } else {
      final colon = rest.lastIndexOf(':');
      if (colon <= 0) return null;
      host = rest.substring(0, colon).trim();
      port = int.tryParse(rest.substring(colon + 1).trim());
    }
    if (host.isEmpty || port == null || port < 1 || port > 65535) return null;
    final hostDisplay = host.contains(':') ? '[$host]' : host;
    return (mode: mode, host: host, port: port, label: '$hostDisplay:$port');
  }

  /// Resolves the active proxy according to [proxyMode] (`system` | `direct` | `http` | `socks5`).
  static Future<DnsProxySpec?> resolveActiveProxy({
    required String proxyMode,
    String proxyHost = '',
    int proxyPort = 7890,
    @visibleForTesting Future<SystemProxyInfo> Function()? systemProxyLoader,
  }) async {
    if (proxyMode == 'direct') return null;
    if (proxyMode == 'http' || proxyMode == 'socks5') {
      final h = proxyHost.trim();
      if (h.isEmpty || proxyPort < 1 || proxyPort > 65535) return null;
      final disp = h.contains(':') ? '[$h]' : h;
      return (mode: proxyMode, host: h, port: proxyPort, label: '$disp:$proxyPort');
    }
    // `system`: read OS proxy settings (Windows registry / macOS scutil / Linux env)
    try {
      final sys = await (systemProxyLoader ?? SystemInfoService.readSystemProxy)();
      final parsed = parseSystemProxy(sys);
      if (parsed != null) return parsed;
    } catch (_) {}
    return null;
  }

  static Future<List<DnsResolverResult>> queryAll({
    required String rawHost,
    required String recordType,
    String proxyMode = 'system', // system | direct | http | socks5
    String proxyHost = '',
    int proxyPort = 7890,
    bool proxyOverseasOnly = false,
    Duration timeout = const Duration(seconds: 6),
    @visibleForTesting Future<SystemProxyInfo> Function()? systemProxyLoader,
  }) async {
    final host = AddressConverter.parseHostPort(rawHost).host.trim();
    if (host.isEmpty) return const [];

    final activeProxy = await resolveActiveProxy(
      proxyMode: proxyMode,
      proxyHost: proxyHost,
      proxyPort: proxyPort,
      systemProxyLoader: systemProxyLoader,
    );
    final invalidCustom = (proxyMode == 'http' || proxyMode == 'socks5') && activeProxy == null;

    final futures = <Future<DnsResolverResult>>[
      if (recordType == 'A' || recordType == 'AAAA') _querySystem(host, recordType),
      for (final r in defaultResolvers)
        _queryDoh(
          r.name,
          r.endpoint,
          host,
          recordType,
          proxy: (proxyOverseasOnly && !r.overseas) ? null : activeProxy,
          isSystemProxy: proxyMode == 'system',
          invalidProxy: invalidCustom && (!proxyOverseasOnly || r.overseas),
          timeout: timeout,
        ),
    ];
    return Future.wait(futures);
  }

  static Future<DnsResolverResult> _querySystem(String host, String recordType) async {
    final sw = Stopwatch()..start();
    try {
      final type = recordType == 'AAAA' ? InternetAddressType.IPv6 : InternetAddressType.IPv4;
      final addrs = await InternetAddress.lookup(host, type: type)
          .timeout(const Duration(seconds: 3));
      sw.stop();
      return DnsResolverResult(
        resolverName: '系统默认 DNS',
        endpoint: 'OS Resolver',
        elapsedMs: sw.elapsedMilliseconds,
        answers: addrs
            .map((a) => DnsAnswer(name: host, type: recordType, ttl: 0, data: a.address))
            .toList(),
      );
    } catch (_) {
      sw.stop();
      return DnsResolverResult(
        resolverName: '系统默认 DNS',
        endpoint: 'OS Resolver',
        elapsedMs: sw.elapsedMilliseconds,
        answers: const [],
        error: '解析失败或无记录',
      );
    }
  }

  static Future<DnsResolverResult> _queryDoh(
    String name,
    String endpoint,
    String host,
    String recordType, {
    required DnsProxySpec? proxy,
    required bool isSystemProxy,
    required bool invalidProxy,
    required Duration timeout,
  }) async {
    if (invalidProxy) {
      return DnsResolverResult(
        resolverName: name,
        endpoint: endpoint,
        elapsedMs: 0,
        answers: const [],
        error: '代理地址或端口无效，请检查设置',
      );
    }

    final routeLabel = proxy == null
        ? '直连'
        : (isSystemProxy ? '经系统代理' : '经 ${proxy.mode.toUpperCase()} 代理');
    final sw = Stopwatch()..start();
    try {
      final uri = Uri.parse(endpoint).replace(queryParameters: {
        'name': host,
        'type': recordType,
      });

      int statusCode;
      String rawBody;
      if (proxy != null && proxy.mode == 'socks5') {
        final res = await ProxyTestService.probeSocks5(
          proxyHost: proxy.host,
          proxyPort: proxy.port,
          uri: uri,
          accept: 'application/dns-json',
          timeout: timeout,
          maxBytes: 64 * 1024,
        );
        statusCode = res.statusCode;
        rawBody = res.body;
      } else {
        final client = HttpClient()..connectionTimeout = timeout;
        if (proxy != null) {
          final h = proxy.host.contains(':') ? '[${proxy.host}]' : proxy.host;
          client.findProxy = (_) => 'PROXY $h:${proxy.port}';
        } else {
          client.findProxy = (_) => 'DIRECT';
        }
        try {
          final req = await client.getUrl(uri).timeout(timeout);
          req.headers.set(HttpHeaders.acceptHeader, 'application/dns-json');
          req.headers.set(HttpHeaders.userAgentHeader, kAppUserAgent);
          final res = await req.close().timeout(timeout);
          statusCode = res.statusCode;
          rawBody = await const Utf8Decoder(allowMalformed: true).bind(res).join().timeout(timeout);
        } finally {
          client.close(force: true);
        }
      }

      sw.stop();
      if (statusCode != 200) {
        return DnsResolverResult(
          resolverName: name,
          endpoint: endpoint,
          elapsedMs: sw.elapsedMilliseconds,
          answers: const [],
          routeLabel: routeLabel,
          error: 'HTTP $statusCode',
        );
      }
      final body = jsonDecode(rawBody) as Map<String, dynamic>;
      final status = body['Status'] as int?;
      final rawAnswers = (body['Answer'] as List<dynamic>?) ?? const [];
      final answers = rawAnswers.whereType<Map<String, dynamic>>().map((a) {
        final tVal = a['type'];
        final tName = tVal is int ? (_typeIdNames[tVal] ?? 'TYPE$tVal') : '$tVal';
        return DnsAnswer(
          name: a['name']?.toString() ?? host,
          type: tName,
          ttl: (a['TTL'] is int) ? a['TTL'] as int : int.tryParse('${a['TTL']}') ?? 0,
          data: a['data']?.toString() ?? '',
        );
      }).toList();
      return DnsResolverResult(
        resolverName: name,
        endpoint: endpoint,
        elapsedMs: sw.elapsedMilliseconds,
        answers: answers,
        statusCode: status,
        routeLabel: routeLabel,
        error: status != null && status != 0 ? _rcodeLabel(status) : null,
      );
    } catch (e) {
      sw.stop();
      return DnsResolverResult(
        resolverName: name,
        endpoint: endpoint,
        elapsedMs: sw.elapsedMilliseconds,
        answers: const [],
        routeLabel: routeLabel,
        error: _friendlyError(e, timeout, hasProxy: proxy != null),
      );
    }
  }

  static String _friendlyError(Object e, Duration timeout, {required bool hasProxy}) {
    if (e is TimeoutException) {
      return hasProxy
          ? '连接超时（${timeout.inSeconds}s，请检查代理连通性）'
          : '连接超时（${timeout.inSeconds}s，直连不可达）';
    }
    if (e is HandshakeException || e is TlsException) return 'TLS 握手失败或连接被重置';
    if (e is FormatException) return '响应 JSON 解析失败';
    if (e is SocketException) {
      final all = '${e.message} ${e.osError?.message ?? ''}'.toLowerCase();
      if (all.contains('failed host lookup') || all.contains('nodename') || all.contains('no address')) {
        return 'DoH 服务器域名解析失败';
      }
      if (all.contains('refused')) {
        return hasProxy ? '连接代理被拒绝（请确认代理已启动）' : '连接被拒绝';
      }
      if (all.contains('reset') || all.contains('broken pipe')) return '连接被重置 (RST)';
      if (all.contains('unreachable') || all.contains('no route')) return '网络不可达';
      if (all.contains('timed out')) return '连接超时';
    }
    final text = e.toString().replaceFirst('Bad state: ', '');
    return text.length > 60 ? '${text.substring(0, 60)}...' : text;
  }

  static String _rcodeLabel(int code) => switch (code) {
        1 => 'FORMERR (格式错误)',
        2 => 'SERVFAIL (服务端失败)',
        3 => 'NXDOMAIN (域名不存在)',
        5 => 'REFUSED (拒绝查询)',
        _ => 'RCODE $code',
      };
}

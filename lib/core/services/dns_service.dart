import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../models/batch2_models.dart';
import '../models/network_models.dart';
import '../utils/address_converter.dart';
import '../utils/app_info.dart';
import 'proxy_test_service.dart';
import 'system_info_service.dart';

typedef DnsProxySpec = ({String mode, String host, int port, String label});

/// Decoded RFC 1035 DNS wire-format response.
@immutable
class DnsWireResponse {
  const DnsWireResponse({
    required this.id,
    required this.rcode,
    required this.ad,
    required this.cd,
    required this.tc,
    required this.hasRrsig,
    required this.answers,
    required this.rawBytes,
  });

  final int id;
  final int rcode;
  final bool ad;
  final bool cd;
  final bool tc;
  final bool hasRrsig;
  final List<DnsAnswer> answers;
  final int rawBytes;
}

/// Pure-Dart RFC 1035 + EDNS0 (RFC 6891) DNS wire-format encoder/decoder for DoT (RFC 7858).
class DnsWireCodec {
  static const Map<int, String> typeIdNames = {
    1: 'A',
    2: 'NS',
    5: 'CNAME',
    6: 'SOA',
    12: 'PTR',
    15: 'MX',
    16: 'TXT',
    28: 'AAAA',
    33: 'SRV',
    43: 'DS',
    46: 'RRSIG',
    48: 'DNSKEY',
    257: 'CAA',
  };

  static int typeCode(String name) {
    final upper = name.trim().toUpperCase();
    for (final e in typeIdNames.entries) {
      if (e.value == upper) return e.key;
    }
    return 1;
  }

  /// Encodes a standard recursive DNS query with optional EDNS0 OPT (`DO=0x8000`).
  static Uint8List encodeQuery(
    String host,
    int qtype, {
    int id = 0x1234,
    bool dnssecOk = true,
  }) {
    final clean = host.trim().replaceAll(RegExp(r'\.+$'), '');
    if (clean.isEmpty) {
      throw const FormatException('域名不能为空');
    }
    final labels = clean.split('.');
    final out = BytesBuilder(copy: false);

    void u16(int v) => out.add([(v >> 8) & 0xFF, v & 0xFF]);

    // Header: RD=1, AD=1 when requesting DNSSEC status (RFC 6840 §5.7)
    final flags = dnssecOk ? 0x0120 : 0x0100;
    u16(id);
    u16(flags);
    u16(1); // QDCOUNT
    u16(0); // ANCOUNT
    u16(0); // NSCOUNT
    u16(dnssecOk ? 1 : 0); // ARCOUNT

    var nameLen = 1; // trailing root 0x00
    for (final label in labels) {
      final bytes = utf8.encode(label);
      if (bytes.isEmpty || bytes.length > 63) {
        throw FormatException('无效的 DNS 标签：$label');
      }
      nameLen += 1 + bytes.length;
      if (nameLen > 255) {
        throw const FormatException('域名总长度超过 255 字节');
      }
      out.addByte(bytes.length);
      out.add(bytes);
    }
    out.addByte(0); // root label
    u16(qtype);
    u16(1); // IN class

    if (dnssecOk) {
      // EDNS0 OPT pseudo-record (RFC 6891)
      out.addByte(0); // root
      u16(41); // OPT
      u16(4096); // requestor's UDP payload size
      out.addByte(0); // extended RCODE
      out.addByte(0); // EDNS version 0
      u16(0x8000); // DO bit = 1
      u16(0); // RDLENGTH = 0
    }
    return out.toBytes();
  }

  static DnsWireResponse decodeResponse(Uint8List packet) {
    if (packet.length < 12) {
      throw const FormatException('DNS 响应报文长度不足 12 字节');
    }
    final bd = ByteData.sublistView(packet);
    final id = bd.getUint16(0);
    final flags = bd.getUint16(2);
    final qdCount = bd.getUint16(4);
    final anCount = bd.getUint16(6);

    final rcode = flags & 0x0F;
    final tc = (flags & 0x0200) != 0;
    final ad = (flags & 0x0020) != 0;
    final cd = (flags & 0x0010) != 0;

    var offset = 12;
    for (var i = 0; i < qdCount; i++) {
      final (_, next) = _readName(packet, offset);
      offset = next + 4; // QTYPE + QCLASS
      if (offset > packet.length) {
        throw const FormatException('DNS 问题段越界');
      }
    }

    final answers = <DnsAnswer>[];
    var hasRrsig = false;
    for (var i = 0; i < anCount; i++) {
      if (offset >= packet.length) break;
      final (rrName, afterName) = _readName(packet, offset);
      if (afterName + 10 > packet.length) {
        throw const FormatException('DNS 应答记录头越界');
      }
      final rtype = bd.getUint16(afterName);
      final ttl = bd.getUint32(afterName + 4);
      final rdLen = bd.getUint16(afterName + 8);
      final rdStart = afterName + 10;
      if (rdStart + rdLen > packet.length) {
        throw const FormatException('DNS 应答记录数据越界');
      }
      offset = rdStart + rdLen;

      if (rtype == 46) {
        hasRrsig = true;
        continue; // Keep RRSIG out of consistency comparison rows.
      }
      if (rtype == 43 || rtype == 48) {
        hasRrsig = true;
      }

      final typeName = typeIdNames[rtype] ?? 'TYPE$rtype';
      final data = _decodeRdata(packet, rtype, rdStart, rdLen);
      answers.add(DnsAnswer(
        name: rrName.isEmpty ? '.' : rrName,
        type: typeName,
        ttl: ttl,
        data: data,
      ));
    }

    return DnsWireResponse(
      id: id,
      rcode: rcode,
      ad: ad,
      cd: cd,
      tc: tc,
      hasRrsig: hasRrsig,
      answers: answers,
      rawBytes: packet.length,
    );
  }

  static (String name, int nextOffset) _readName(Uint8List pkt, int start) {
    final labels = <String>[];
    var offset = start;
    var jumped = false;
    var nextOffset = start;
    var jumps = 0;
    final visited = <int>{};

    while (true) {
      if (offset < 0 || offset >= pkt.length) {
        throw const FormatException('DNS 域名偏移越界');
      }
      final len = pkt[offset];
      if (len == 0) {
        if (!jumped) nextOffset = offset + 1;
        break;
      }
      if ((len & 0xC0) == 0xC0) {
        if (offset + 1 >= pkt.length) {
          throw const FormatException('DNS 压缩指针截断');
        }
        final ptr = ((len & 0x3F) << 8) | pkt[offset + 1];
        if (!visited.add(ptr) || ++jumps > 64) {
          throw const FormatException('DNS 名称压缩指针存在循环');
        }
        if (ptr >= pkt.length) {
          throw const FormatException('DNS 压缩指针越界');
        }
        if (!jumped) {
          nextOffset = offset + 2;
          jumped = true;
        }
        offset = ptr;
      } else if ((len & 0xC0) != 0) {
        throw const FormatException('不支持的 DNS 标签前缀位');
      } else {
        offset++;
        if (offset + len > pkt.length) {
          throw const FormatException('DNS 标签长度越界');
        }
        labels.add(utf8.decode(pkt.sublist(offset, offset + len), allowMalformed: true));
        offset += len;
        if (labels.length > 128) {
          throw const FormatException('DNS 域名层级过多');
        }
      }
    }
    return (labels.join('.'), nextOffset);
  }

  static String _decodeRdata(Uint8List pkt, int rtype, int start, int len) {
    final slice = Uint8List.sublistView(pkt, start, start + len);
    switch (rtype) {
      case 1: // A
        if (len == 4) return '${slice[0]}.${slice[1]}.${slice[2]}.${slice[3]}';
        break;
      case 28: // AAAA
        if (len == 16) return InternetAddress.fromRawAddress(slice, type: InternetAddressType.IPv6).address;
        break;
      case 2: // NS
      case 5: // CNAME
      case 12: // PTR
        return _readName(pkt, start).$1;
      case 15: // MX
        if (len >= 3) {
          final pref = (slice[0] << 8) | slice[1];
          final exch = _readName(pkt, start + 2).$1;
          return '$pref $exch';
        }
        break;
      case 16: // TXT
        final parts = <String>[];
        var i = 0;
        while (i < len) {
          final segLen = slice[i++];
          if (i + segLen > len) break;
          parts.add(utf8.decode(slice.sublist(i, i + segLen), allowMalformed: true));
          i += segLen;
        }
        return parts.join('');
      case 6: // SOA
        final (mname, o1) = _readName(pkt, start);
        final (rname, o2) = _readName(pkt, o1);
        if (o2 + 20 <= start + len) {
          final bd = ByteData.sublistView(pkt, o2, o2 + 20);
          return '$mname $rname ${bd.getUint32(0)} ${bd.getUint32(4)} ${bd.getUint32(8)} ${bd.getUint32(12)} ${bd.getUint32(16)}';
        }
        return '$mname $rname';
      case 33: // SRV
        if (len >= 7) {
          final bd = ByteData.sublistView(pkt, start, start + 6);
          final target = _readName(pkt, start + 6).$1;
          return '${bd.getUint16(0)} ${bd.getUint16(2)} ${bd.getUint16(4)} $target';
        }
        break;
      case 257: // CAA
        if (len >= 2) {
          final flags = slice[0];
          final tagLen = slice[1];
          if (2 + tagLen <= len) {
            final tag = ascii.decode(slice.sublist(2, 2 + tagLen), allowInvalid: true);
            final val = utf8.decode(slice.sublist(2 + tagLen), allowMalformed: true);
            return '$flags $tag "$val"';
          }
        }
        break;
    }
    return slice.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}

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

  static const List<({String name, String host, int port, bool overseas})> defaultDotResolvers = [
    (name: '阿里 DoT', host: '223.5.5.5', port: 853, overseas: false),
    (name: '腾讯 DoT', host: 'dot.pub', port: 853, overseas: false),
    (name: 'Cloudflare DoT', host: '1.1.1.1', port: 853, overseas: true),
    (name: 'Google DoT', host: '8.8.8.8', port: 853, overseas: true),
  ];

  static final math.Random _rng = math.Random.secure();

  static bool isOverseasResolver(String name) =>
      defaultResolvers.any((r) => r.name == name && r.overseas) ||
      defaultDotResolvers.any((r) => r.name == name && r.overseas);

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
    Set<String> enabledDotNames = const {},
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
      for (final r in defaultDotResolvers)
        if (enabledDotNames.contains(r.name))
          queryDot(
            name: r.name,
            dotHost: r.host,
            dotPort: r.port,
            queryHost: host,
            recordType: recordType,
            timeout: timeout,
          ),
    ];
    return Future.wait(futures);
  }

  /// Queries a DNS-over-TLS (RFC 7858, TCP 853) resolver directly using [SecureSocket].
  static Future<DnsResolverResult> queryDot({
    required String name,
    required String dotHost,
    int dotPort = 853,
    required String queryHost,
    required String recordType,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final endpoint = 'tls://$dotHost:$dotPort';
    if (kIsWeb) {
      return DnsResolverResult(
        resolverName: name,
        endpoint: endpoint,
        elapsedMs: 0,
        answers: const [],
        routeLabel: 'DoT 853 直连',
        error: 'Web 端不支持直连 TCP/TLS 853',
      );
    }
    final sw = Stopwatch()..start();
    SecureSocket? socket;
    try {
      final qtype = DnsWireCodec.typeCode(recordType);
      final queryId = _rng.nextInt(0x10000);
      final payload = DnsWireCodec.encodeQuery(queryHost, qtype, id: queryId, dnssecOk: true);
      final framed = Uint8List(payload.length + 2)
        ..[0] = (payload.length >> 8) & 0xFF
        ..[1] = payload.length & 0xFF
        ..setRange(2, payload.length + 2, payload);

      socket = await SecureSocket.connect(dotHost, dotPort, timeout: timeout);
      socket.add(framed);
      await socket.flush().timeout(timeout);

      final responsePacket = await _readDotFrame(socket, timeout);
      sw.stop();
      final decoded = DnsWireCodec.decodeResponse(responsePacket);
      if (decoded.id != queryId) {
        return DnsResolverResult(
          resolverName: name,
          endpoint: endpoint,
          elapsedMs: sw.elapsedMilliseconds,
          answers: const [],
          routeLabel: 'DoT 853 直连',
          responseBytes: decoded.rawBytes,
          error: 'DNS 响应事务 ID 不匹配',
        );
      }
      return DnsResolverResult(
        resolverName: name,
        endpoint: endpoint,
        elapsedMs: sw.elapsedMilliseconds,
        answers: decoded.answers,
        statusCode: decoded.rcode,
        routeLabel: 'DoT 853 直连',
        dnssecAd: decoded.ad,
        hasRrsig: decoded.hasRrsig,
        responseBytes: decoded.rawBytes,
        error: decoded.rcode != 0 ? _rcodeLabel(decoded.rcode) : null,
      );
    } catch (e) {
      sw.stop();
      return DnsResolverResult(
        resolverName: name,
        endpoint: endpoint,
        elapsedMs: sw.elapsedMilliseconds,
        answers: const [],
        routeLabel: 'DoT 853 直连',
        error: _friendlyError(e, timeout, hasProxy: false),
      );
    } finally {
      try {
        await socket?.close();
      } catch (_) {}
      socket?.destroy();
    }
  }

  static Future<Uint8List> _readDotFrame(SecureSocket socket, Duration timeout) {
    final completer = Completer<Uint8List>();
    final buf = BytesBuilder(copy: false);
    int? expectedLen;
    late StreamSubscription<Uint8List> sub;
    sub = socket.listen(
      (chunk) {
        buf.add(chunk);
        final bytes = buf.toBytes();
        if (expectedLen == null && bytes.length >= 2) {
          expectedLen = (bytes[0] << 8) | bytes[1];
          if (expectedLen! < 12) {
            if (!completer.isCompleted) {
              completer.completeError(const FormatException('DoT 响应帧过短'));
            }
            unawaited(sub.cancel());
            return;
          }
        }
        if (expectedLen != null && bytes.length >= expectedLen! + 2) {
          if (!completer.isCompleted) {
            completer.complete(Uint8List.sublistView(bytes, 2, expectedLen! + 2));
          }
          unawaited(sub.cancel());
        }
      },
      onError: (Object err) {
        if (!completer.isCompleted) completer.completeError(err);
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.completeError(const SocketException('DoT 连接在返回完整响应前关闭'));
        }
      },
      cancelOnError: true,
    );
    return completer.future.timeout(timeout, onTimeout: () {
      unawaited(sub.cancel());
      throw TimeoutException('DoT 响应超时', timeout);
    });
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
      final dnssecAd = body['AD'] == true;
      final rawAnswers = (body['Answer'] as List<dynamic>?) ?? const [];
      var hasRrsig = false;
      final answers = <DnsAnswer>[];
      for (final a in rawAnswers.whereType<Map<String, dynamic>>()) {
        final tVal = a['type'];
        final tName = tVal is int ? (_typeIdNames[tVal] ?? 'TYPE$tVal') : '$tVal';
        if (tVal == 46 || tName == 'RRSIG') {
          hasRrsig = true;
          continue;
        }
        if (tVal == 43 || tVal == 48) hasRrsig = true;
        answers.add(DnsAnswer(
          name: a['name']?.toString() ?? host,
          type: tName,
          ttl: (a['TTL'] is int) ? a['TTL'] as int : int.tryParse('${a['TTL']}') ?? 0,
          data: a['data']?.toString() ?? '',
        ));
      }
      return DnsResolverResult(
        resolverName: name,
        endpoint: endpoint,
        elapsedMs: sw.elapsedMilliseconds,
        answers: answers,
        statusCode: status,
        routeLabel: routeLabel,
        dnssecAd: dnssecAd,
        hasRrsig: hasRrsig,
        responseBytes: utf8.encode(rawBody).length,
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
    if (e is FormatException) return '响应报文解析失败：${e.message}';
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

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/batch2_models.dart';
import '../utils/text_encoding.dart';

/// Pure-Dart HTTP (via `HttpClient.findProxy`) and SOCKS5 (RFC 1928/1929 via
/// `RawSocket` + `RawSecureSocket.secure`) proxy connectivity tester.
class ProxyTestService {
  static Future<ProxyTestResult> test({
    required String protocol, // 'http' | 'socks5'
    required String host,
    required int port,
    String username = '',
    String password = '',
    String testUrl = 'https://www.gstatic.com/generate_204',
    bool fetchExitIp = true,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final cleanHost = host.trim();
    if (cleanHost.isEmpty || port < 1 || port > 65535) {
      return ProxyTestResult(
        protocol: protocol,
        host: cleanHost,
        port: port,
        reachable: false,
        error: '代理地址或端口无效',
      );
    }

    final uri = Uri.tryParse(
      testUrl.trim().isEmpty ? 'https://www.gstatic.com/generate_204' : testUrl.trim(),
    );
    if (uri == null || uri.host.isEmpty) {
      return ProxyTestResult(
        protocol: protocol,
        host: cleanHost,
        port: port,
        reachable: false,
        error: '目标测试 URL 无效',
      );
    }

    try {
      // Measure bare TCP reachability / handshake to proxy port first
      final tcpSw = Stopwatch()..start();
      final probeSock = await Socket.connect(cleanHost, port, timeout: timeout);
      tcpSw.stop();
      probeSock.destroy();
      final handshakeMs = tcpSw.elapsedMilliseconds;

      final ({int statusCode, String body, int elapsedMs}) mainRes;
      if (protocol == 'socks5') {
        final s = await _socks5Get(cleanHost, port, username, password, uri, timeout);
        mainRes = (statusCode: s.statusCode, body: s.body, elapsedMs: s.elapsedMs);
      } else {
        mainRes = await _httpProxyGet(cleanHost, port, username, password, uri, timeout);
      }

      String? exitIp;
      String? exitLoc;
      if (fetchExitIp) {
        final ipInfo = await _fetchExitInfo(protocol, cleanHost, port, username, password);
        exitIp = ipInfo.$1;
        exitLoc = ipInfo.$2;
      }

      return ProxyTestResult(
        protocol: protocol,
        host: cleanHost,
        port: port,
        reachable: true,
        handshakeMs: handshakeMs,
        targetMs: mainRes.elapsedMs,
        targetStatusCode: mainRes.statusCode,
        exitIp: exitIp,
        exitLocation: exitLoc,
      );
    } catch (e) {
      return ProxyTestResult(
        protocol: protocol,
        host: cleanHost,
        port: port,
        reachable: false,
        error: '$e',
      );
    }
  }

  /// Lightweight SOCKS5 probe exposing response status, lowercase headers,
  /// truncated body snippet, and elapsed ms for reuse by connectivity checks.
  static Future<({int statusCode, Map<String, String> headers, String body, int elapsedMs})> probeSocks5({
    required String proxyHost,
    required int proxyPort,
    required Uri uri,
    String username = '',
    String password = '',
    String? accept,
    Duration timeout = const Duration(seconds: 6),
    int maxBytes = 16 * 1024,
  }) async {
    final res = await _socks5Get(
      proxyHost,
      proxyPort,
      username,
      password,
      uri,
      timeout,
      accept: accept,
      maxBytes: maxBytes,
    );
    return (
      statusCode: res.statusCode,
      headers: res.headers,
      body: res.body,
      elapsedMs: res.elapsedMs,
    );
  }

  static Future<(String?, String?)> _fetchExitInfo(
    String protocol,
    String host,
    int port,
    String username,
    String password,
  ) async {
    Future<({int statusCode, String body, int elapsedMs})> req(Uri u, Duration t) async {
      if (protocol == 'socks5') {
        final s = await _socks5Get(host, port, username, password, u, t);
        return (statusCode: s.statusCode, body: s.body, elapsedMs: s.elapsedMs);
      }
      return _httpProxyGet(host, port, username, password, u, t);
    }

    try {
      final r = await req(Uri.parse('https://ipwho.is/?lang=zh-CN'), const Duration(seconds: 5));
      if (r.statusCode == 200 && r.body.isNotEmpty) {
        final m = jsonDecode(r.body) as Map<String, dynamic>;
        if (m['success'] == true) {
          final ip = m['ip']?.toString();
          final loc = [m['country'], m['region'], m['city']]
              .where((e) => e != null && e.toString().isNotEmpty)
              .map((e) => e.toString())
              .join(' · ');
          return (ip, loc.isEmpty ? null : loc);
        }
      }
    } catch (_) {}

    try {
      final r = await req(Uri.parse('https://4.ipw.cn/'), const Duration(seconds: 4));
      if (r.statusCode == 200) {
        return (r.body.trim(), null);
      }
    } catch (_) {}

    return (null, null);
  }

  static Future<({int statusCode, String body, int elapsedMs})> _httpProxyGet(
    String proxyHost,
    int proxyPort,
    String username,
    String password,
    Uri uri,
    Duration timeout,
  ) async {
    final client = HttpClient()..connectionTimeout = timeout;
    client.findProxy = (_) => 'PROXY $proxyHost:$proxyPort';
    if (username.isNotEmpty) {
      client.addProxyCredentials(
        proxyHost,
        proxyPort,
        '',
        HttpClientBasicCredentials(username, password),
      );
    }
    final sw = Stopwatch()..start();
    try {
      final req = await client.getUrl(uri).timeout(timeout);
      req.headers.set(HttpHeaders.userAgentHeader, 'NetPulse/2.0');
      final res = await req.close().timeout(timeout);
      final bytes = <int>[];
      await for (final chunk in res.timeout(timeout)) {
        bytes.addAll(chunk);
        if (bytes.length > 256 * 1024) break;
      }
      final body = TextEncodingUtils.decodeHttpBody(
        bytes,
        contentType: res.headers.value(HttpHeaders.contentTypeHeader),
      );
      sw.stop();
      return (statusCode: res.statusCode, body: body, elapsedMs: sw.elapsedMilliseconds);
    } finally {
      client.close(force: true);
    }
  }

  static Future<({int statusCode, Map<String, String> headers, String body, int elapsedMs})> _socks5Get(
    String proxyHost,
    int proxyPort,
    String username,
    String password,
    Uri uri,
    Duration timeout, {
    String? accept,
    int maxBytes = 64 * 1024,
  }) async {
    final isHttps = uri.scheme.toLowerCase() == 'https';
    final targetPort = uri.hasPort ? uri.port : (isHttps ? 443 : 80);
    final raw = await RawSocket.connect(proxyHost, proxyPort, timeout: timeout);
    final buf = <int>[];
    var closed = false;
    Object? sockErr;
    Completer<void>? waiter;

    void wake() {
      if (waiter != null && !waiter!.isCompleted) waiter!.complete();
    }

    StreamSubscription<RawSocketEvent>? sub;
    sub = raw.listen(
      (ev) {
        if (ev == RawSocketEvent.read) {
          final data = raw.read();
          if (data != null) buf.addAll(data);
          wake();
        } else if (ev == RawSocketEvent.readClosed || ev == RawSocketEvent.closed) {
          closed = true;
          wake();
        }
      },
      onError: (Object e) {
        sockErr = e;
        closed = true;
        wake();
      },
      onDone: () {
        closed = true;
        wake();
      },
    );

    Future<List<int>> readExact(int n) async {
      while (buf.length < n) {
        if (sockErr != null) throw sockErr!;
        if (closed) throw StateError('SOCKS5 连接提前关闭');
        waiter = Completer<void>();
        await waiter!.future.timeout(timeout);
      }
      final out = buf.sublist(0, n);
      buf.removeRange(0, n);
      return out;
    }

    RawSocket? active;
    try {
      // 1. Greeting
      final hasAuth = username.isNotEmpty;
      raw.write(hasAuth ? [0x05, 0x02, 0x00, 0x02] : [0x05, 0x01, 0x00]);
      final greet = await readExact(2);
      if (greet[0] != 0x05) throw StateError('非 SOCKS5 协议响应');
      if (greet[1] == 0xFF) throw StateError('SOCKS5 代理拒绝认证方式');
      if (greet[1] == 0x02) {
        if (!hasAuth) throw StateError('SOCKS5 代理需要用户名/密码认证');
        final u = utf8.encode(username);
        final p = utf8.encode(password);
        raw.write([0x01, u.length, ...u, p.length, ...p]);
        final auth = await readExact(2);
        if (auth[1] != 0x00) throw StateError('SOCKS5 用户名或密码错误');
      }

      // 2. CONNECT (ATYP=0x03 remote domain DNS)
      final hostBytes = utf8.encode(uri.host);
      raw.write([
        0x05, 0x01, 0x00, 0x03, hostBytes.length, ...hostBytes,
        (targetPort >> 8) & 0xFF, targetPort & 0xFF,
      ]);
      final hdr = await readExact(4);
      if (hdr[1] != 0x00) throw StateError('SOCKS5 CONNECT 失败 (reply=${hdr[1]})');
      switch (hdr[3]) {
        case 0x01:
          await readExact(6);
        case 0x03:
          final len = (await readExact(1))[0];
          await readExact(len + 2);
        case 0x04:
          await readExact(18);
      }

      // 3. Upgrade to TLS if HTTPS, handing off existing RawSocket subscription cleanly
      final sw = Stopwatch()..start();
      final path = (uri.path.isEmpty ? '/' : uri.path) + (uri.hasQuery ? '?${uri.query}' : '');
      final acceptLine = accept != null && accept.isNotEmpty ? 'Accept: $accept\r\n' : '';
      final reqBytes = Uint8List.fromList(utf8.encode(
        'GET $path HTTP/1.1\r\nHost: ${uri.host}\r\nUser-Agent: NetPulse/2.0\r\n${acceptLine}Accept-Encoding: identity\r\nConnection: close\r\n\r\n',
      ));

      final resp = <int>[...buf];
      if (isHttps) {
        final secure = await RawSecureSocket.secure(raw, subscription: sub, host: uri.host).timeout(timeout);
        active = secure;
        sub = null; // owned by secure socket
        _writeAll(secure, reqBytes);
        final done = Completer<void>();
        secure.listen(
          (ev) {
            if (ev == RawSocketEvent.read) {
              final d = secure.read();
              if (d != null) resp.addAll(d);
              if (resp.length > maxBytes && !done.isCompleted) done.complete();
            } else if (ev == RawSocketEvent.readClosed || ev == RawSocketEvent.closed) {
              if (!done.isCompleted) done.complete();
            }
          },
          onError: (Object e) {
            if (!done.isCompleted) done.completeError(e);
          },
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
        );
        await done.future.timeout(timeout);
      } else {
        active = raw;
        _writeAll(raw, reqBytes);
        while (!closed && buf.length < maxBytes) {
          waiter = Completer<void>();
          await waiter!.future.timeout(timeout);
        }
        resp.addAll(buf);
      }
      sw.stop();
      final parsed = _parseHttp(resp);
      return (statusCode: parsed.$1, headers: parsed.$2, body: parsed.$3, elapsedMs: sw.elapsedMilliseconds);
    } finally {
      await sub?.cancel();
      active?.close();
      if (!identical(active, raw)) raw.close();
    }
  }

  static void _writeAll(RawSocket sock, Uint8List data) {
    var offset = 0;
    while (offset < data.length) {
      final written = sock.write(data, offset);
      if (written <= 0) break;
      offset += written;
    }
  }

  static (int, Map<String, String>, String) _parseHttp(List<int> bytes) {
    var sep = -1;
    for (var i = 0; i <= bytes.length - 4; i++) {
      if (bytes[i] == 13 && bytes[i + 1] == 10 && bytes[i + 2] == 13 && bytes[i + 3] == 10) {
        sep = i;
        break;
      }
    }
    final hdr = utf8.decode(sep == -1 ? bytes : bytes.sublist(0, sep), allowMalformed: true);
    final rawBodyBytes = sep == -1 ? const <int>[] : bytes.sublist(sep + 4);
    final lines = hdr.split('\r\n');
    final first = lines.isEmpty ? '' : lines.first;
    final code = int.tryParse(RegExp(r'^HTTP/\S+\s+(\d{3})').firstMatch(first)?.group(1) ?? '0') ?? 0;
    final headers = <String, String>{};
    for (var i = 1; i < lines.length; i++) {
      final colon = lines[i].indexOf(':');
      if (colon > 0) {
        final k = lines[i].substring(0, colon).trim().toLowerCase();
        final v = lines[i].substring(colon + 1).trim();
        headers[k] = v;
      }
    }
    final isChunked = (headers['transfer-encoding'] ?? '').toLowerCase().contains('chunked');
    final bodyBytes = isChunked ? _decodeChunkedBytes(rawBodyBytes) : rawBodyBytes;
    return (
      code,
      headers,
      TextEncodingUtils.decodeHttpBody(bodyBytes, contentType: headers['content-type']),
    );
  }

  static List<int> _decodeChunkedBytes(List<int> raw) {
    final out = <int>[];
    var i = 0;
    while (i < raw.length) {
      var lineEnd = -1;
      for (var j = i; j < raw.length - 1; j++) {
        if (raw[j] == 13 && raw[j + 1] == 10) {
          lineEnd = j;
          break;
        }
      }
      if (lineEnd == -1) break;
      final sizeLine = ascii.decode(raw.sublist(i, lineEnd), allowInvalid: true);
      final size = int.tryParse(sizeLine.split(';').first.trim(), radix: 16);
      if (size == null || size <= 0) break;
      final start = lineEnd + 2;
      final end = start + size;
      if (end > raw.length) {
        out.addAll(raw.sublist(start));
        break;
      }
      out.addAll(raw.sublist(start, end));
      i = end + 2;
    }
    return out.isEmpty ? raw : out;
  }
}

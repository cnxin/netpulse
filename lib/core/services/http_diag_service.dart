import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/network_models.dart';

class HttpDiagService {
  /// Performs timed HTTP/HTTPS request(s) with genuine per-phase timings:
  /// DNS -> TCP -> TLS -> TTFB -> Download, tracking redirects manually.
  static Future<HttpDiagResult> diagnose({
    required String rawUrl,
    String method = 'GET',
    bool followRedirects = true,
    bool ignoreBadCert = false,
    String? customHostHeader,
    int maxRedirects = 6,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    var input = rawUrl.trim();
    if (input.isEmpty) {
      return const HttpDiagResult(hops: [], error: '请输入 URL（如 https://example.com）');
    }
    if (!input.startsWith('http://') && !input.startsWith('https://')) {
      input = 'https://$input';
    }

    var currentUri = Uri.tryParse(input);
    if (currentUri == null || currentUri.host.isEmpty) {
      return const HttpDiagResult(hops: [], error: 'URL 格式无效');
    }

    final hops = <HttpHop>[];
    for (var i = 0; i <= (followRedirects ? maxRedirects : 0); i++) {
      try {
        final hop = await _singleHop(
          currentUri!,
          method: method,
          ignoreBadCert: ignoreBadCert,
          customHostHeader: i == 0 ? customHostHeader : null,
          timeout: timeout,
        );
        hops.add(hop);
        final isRedirect = const {301, 302, 303, 307, 308}.contains(hop.statusCode);
        if (!followRedirects || !isRedirect || hop.location == null || hop.location!.isEmpty) {
          break;
        }
        currentUri = currentUri.resolve(hop.location!);
      } catch (e) {
        return HttpDiagResult(hops: hops, error: '请求失败 ($currentUri)：$e');
      }
    }
    return HttpDiagResult(hops: hops);
  }

  static Future<HttpHop> _singleHop(
    Uri uri, {
    required String method,
    required bool ignoreBadCert,
    String? customHostHeader,
    required Duration timeout,
  }) async {
    final totalSw = Stopwatch()..start();
    final isHttps = uri.scheme.toLowerCase() == 'https';
    final port = uri.hasPort ? uri.port : (isHttps ? 443 : 80);

    // 1. DNS
    final dnsSw = Stopwatch()..start();
    final literal = InternetAddress.tryParse(uri.host);
    InternetAddress ip;
    if (literal != null) {
      ip = literal;
    } else {
      final addrs = await InternetAddress.lookup(uri.host).timeout(timeout);
      if (addrs.isEmpty) throw StateError('DNS 解析为空');
      ip = addrs.first;
    }
    dnsSw.stop();

    // 2. TCP
    final tcpSw = Stopwatch()..start();
    final rawSock = await Socket.connect(ip, port, timeout: timeout);
    tcpSw.stop();

    Socket activeSock = rawSock;
    int tlsMs = 0;
    try {
      // 3. TLS
      if (isHttps) {
        final tlsSw = Stopwatch()..start();
        final sni = (customHostHeader != null && customHostHeader.trim().isNotEmpty)
            ? customHostHeader.trim().split(':').first
            : uri.host;
        activeSock = await SecureSocket.secure(
          rawSock,
          host: sni,
          onBadCertificate: ignoreBadCert ? (_) => true : null,
        ).timeout(timeout);
        tlsSw.stop();
        tlsMs = tlsSw.elapsedMilliseconds;
      }

      // 4. Send request & measure TTFB + download
      final path = (uri.path.isEmpty ? '/' : uri.path) + (uri.hasQuery ? '?${uri.query}' : '');
      final hostHeader = (customHostHeader != null && customHostHeader.trim().isNotEmpty)
          ? customHostHeader.trim()
          : (uri.hasPort ? '${uri.host}:$port' : uri.host);
      final req = '$method $path HTTP/1.1\r\n'
          'Host: $hostHeader\r\n'
          'User-Agent: NetPulse/2.0\r\n'
          'Accept: */*\r\n'
          'Accept-Encoding: identity\r\n'
          'Connection: close\r\n\r\n';

      final ttfbSw = Stopwatch()..start();
      activeSock.write(req);
      await activeSock.flush();

      final bytes = <int>[];
      int? ttfbMs;
      final dlSw = Stopwatch();
      const maxRead = 512 * 1024;
      await for (final chunk in activeSock.timeout(timeout)) {
        if (ttfbMs == null) {
          ttfbSw.stop();
          ttfbMs = ttfbSw.elapsedMilliseconds;
          dlSw.start();
        }
        bytes.addAll(chunk);
        if (bytes.length >= maxRead) break;
      }
      dlSw.stop();
      totalSw.stop();

      // Split headers and body
      var sep = -1;
      for (var i = 0; i <= bytes.length - 4; i++) {
        if (bytes[i] == 13 && bytes[i + 1] == 10 && bytes[i + 2] == 13 && bytes[i + 3] == 10) {
          sep = i;
          break;
        }
      }
      final headerBytes = sep == -1 ? bytes : bytes.sublist(0, sep);
      final bodyBytes = sep == -1 ? 0 : (bytes.length - sep - 4);
      final headerText = utf8.decode(headerBytes, allowMalformed: true);
      final lines = headerText.split('\r\n');
      final statusLine = lines.isNotEmpty ? lines.first : 'HTTP/1.1 0 Unknown';
      final sm = RegExp(r'^(HTTP/\S+)\s+(\d{3})\s*(.*)$').firstMatch(statusLine);
      final httpVer = sm?.group(1) ?? 'HTTP/1.1';
      final code = int.tryParse(sm?.group(2) ?? '0') ?? 0;
      final reason = sm?.group(3) ?? '';

      final headers = <String, String>{};
      String? location;
      for (var i = 1; i < lines.length; i++) {
        final idx = lines[i].indexOf(':');
        if (idx <= 0) continue;
        final k = lines[i].substring(0, idx).trim();
        final v = lines[i].substring(idx + 1).trim();
        headers[k] = headers.containsKey(k) ? '${headers[k]}, $v' : v;
        if (k.toLowerCase() == 'location') location = v;
      }

      return HttpHop(
        url: uri.toString(),
        statusCode: code,
        statusReason: reason,
        dnsMs: dnsSw.elapsedMilliseconds,
        tcpMs: tcpSw.elapsedMilliseconds,
        tlsMs: tlsMs,
        ttfbMs: ttfbMs ?? ttfbSw.elapsedMilliseconds,
        downloadMs: dlSw.elapsedMilliseconds,
        totalMs: totalSw.elapsedMilliseconds,
        bodyBytes: bodyBytes,
        headers: headers,
        resolvedIp: ip.address,
        httpVersion: httpVer,
        location: location,
      );
    } finally {
      activeSock.destroy();
      if (!identical(activeSock, rawSock)) rawSock.destroy();
    }
  }
}

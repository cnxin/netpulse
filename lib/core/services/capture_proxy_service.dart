import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/v2_models.dart';
import '../utils/platform_info.dart';
import '../utils/system_parsers.dart';
import '../utils/text_encoding.dart';

/// Pure-Dart zero-root, zero-certificate local HTTP/1.1 forward proxy.
/// - Plain HTTP: forwards request/response and records headers + body preview.
/// - HTTPS CONNECT: relays opaque TCP tunnel and records host/port/duration/TX/RX metadata only.
class CaptureProxyService {
  static const int maxHeaderBytes = 64 * 1024;
  static const int maxBodyBytes = 4 * 1024 * 1024;
  static const int maxPreviewChars = 128 * 1024;

  static const Set<String> _hopByHop = {
    'connection',
    'keep-alive',
    'proxy-authenticate',
    'proxy-authorization',
    'proxy-connection',
    'te',
    'trailers',
    'transfer-encoding',
    'upgrade',
  };

  ServerSocket? _server;
  final Set<Socket> _sockets = {};
  int _seq = 0;
  int _port = 8888;
  bool _allowLan = false;
  void Function(CaptureEntry entry, {bool update})? _onEntry;

  bool get isRunning => _server != null;
  int get port => _port;
  bool get allowLan => _allowLan;

  Future<String?> start({
    int port = 8888,
    bool allowLan = false,
    required void Function(CaptureEntry entry, {bool update}) onEntry,
  }) async {
    await stop();
    try {
      final addr = allowLan ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4;
      final server = await ServerSocket.bind(addr, port);
      _server = server;
      _port = server.port;
      _allowLan = allowLan;
      _onEntry = onEntry;
      server.listen(
        _handleClient,
        onError: (_) {},
        cancelOnError: false,
      );
      return null;
    } on SocketException catch (e) {
      return '无法监听端口 $port：${e.message}';
    } catch (e) {
      return '启动代理失败：$e';
    }
  }

  Future<void> stop() async {
    final s = _server;
    _server = null;
    _onEntry = null;
    if (s != null) {
      try {
        await s.close();
      } catch (_) {}
    }
    for (final sock in _sockets.toList()) {
      try {
        sock.destroy();
      } catch (_) {}
    }
    _sockets.clear();
  }

  void _emit(CaptureEntry entry, {bool update = false}) {
    _onEntry?.call(entry, update: update);
  }

  Future<void> _handleClient(Socket client) async {
    _sockets.add(client);
    final iter = StreamIterator<Uint8List>(client);
    try {
      final reader = _BufferedSocketReader(iter);
      final headBytes = await reader
          .readUntilCrlfCrlf(maxHeaderBytes)
          .timeout(const Duration(seconds: 15));
      if (headBytes == null || headBytes.isEmpty) return;

      final headText = latin1.decode(headBytes);
      final lines = headText.split('\r\n');
      if (lines.isEmpty) return;
      final parts = lines.first.trim().split(RegExp(r'\s+'));
      if (parts.length < 3) return;
      final method = parts[0].toUpperCase();
      final target = parts[1];

      final headers = <String, String>{};
      final headersLower = <String, String>{};
      for (var i = 1; i < lines.length; i++) {
        final line = lines[i];
        final colon = line.indexOf(':');
        if (colon <= 0) continue;
        final k = line.substring(0, colon).trim();
        final v = line.substring(colon + 1).trim();
        headers[k] = v;
        headersLower[k.toLowerCase()] = v;
      }

      if (method == 'CONNECT') {
        await _handleConnect(client, reader, target, headers);
      } else {
        await _handleHttp(client, reader, method, target, headers, headersLower);
      }
    } catch (_) {
      // Ignore abrupt client disconnects
    } finally {
      try {
        await iter.cancel();
      } catch (_) {}
      _sockets.remove(client);
      try {
        client.destroy();
      } catch (_) {}
    }
  }

  ({String host, int port})? _parseAuthority(String authority, int defaultPort) {
    final s = authority.trim();
    if (s.isEmpty) return null;
    if (s.startsWith('[')) {
      final end = s.indexOf(']');
      if (end < 0) return null;
      final host = s.substring(1, end);
      final rest = s.substring(end + 1);
      final p = rest.startsWith(':') ? (int.tryParse(rest.substring(1)) ?? defaultPort) : defaultPort;
      return (host: host, port: p.clamp(1, 65535));
    }
    final colon = s.lastIndexOf(':');
    if (colon > 0) {
      final p = int.tryParse(s.substring(colon + 1));
      if (p != null && p >= 1 && p <= 65535) {
        return (host: s.substring(0, colon), port: p);
      }
    }
    return (host: s, port: defaultPort);
  }

  Future<void> _handleConnect(
    Socket client,
    _BufferedSocketReader reader,
    String target,
    Map<String, String> headers,
  ) async {
    final parsed = _parseAuthority(target, 443);
    if (parsed == null) {
      _safeWrite(client, 'HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n');
      return;
    }

    final id = 'cap_${++_seq}_${DateTime.now().microsecondsSinceEpoch}';
    final startedAt = DateTime.now();
    final sw = Stopwatch()..start();

    Socket? upstream;
    try {
      upstream = await Socket.connect(
        parsed.host,
        parsed.port,
        timeout: const Duration(seconds: 10),
      );
      _sockets.add(upstream);
    } catch (e) {
      sw.stop();
      _safeWrite(client, 'HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\n\r\n');
      _emit(CaptureEntry(
        id: id,
        timestamp: startedAt,
        scheme: 'https',
        method: 'CONNECT',
        host: parsed.host,
        port: parsed.port,
        path: 'HTTPS CONNECT 隧道（连接失败）',
        statusCode: 502,
        elapsedMs: sw.elapsedMilliseconds,
        txBytes: 0,
        rxBytes: 0,
        contentType: 'TLS',
        requestHeaders: headers,
        responseBody: '// 连接上游 ${parsed.host}:${parsed.port} 失败：$e',
        isTunnel: true,
      ));
      return;
    }

    var txBytes = 0;
    var rxBytes = 0;
    final initialEntry = CaptureEntry(
      id: id,
      timestamp: startedAt,
      scheme: 'https',
      method: 'CONNECT',
      host: parsed.host,
      port: parsed.port,
      path: 'HTTPS CONNECT 隧道（仅元数据）',
      statusCode: 200,
      elapsedMs: sw.elapsedMilliseconds,
      txBytes: 0,
      rxBytes: 0,
      contentType: 'TLS',
      requestHeaders: headers,
      responseHeaders: const {'X-NetPulse-Mode': 'Zero-Cert Tunnel (metadata only)'},
      responseBody: '// 零证书模式：仅记录 HTTPS 隧道域名、耗时与上下行字节数，不解密 TLS 明文。',
      isTunnel: true,
    );
    _emit(initialEntry);

    _safeWrite(client, 'HTTP/1.1 200 Connection Established\r\n\r\n');

    final leftover = reader.takeRemaining();
    if (leftover.isNotEmpty) {
      txBytes += leftover.length;
      upstream.add(leftover);
    }

    final up = upstream;
    final c2u = () async {
      try {
        while (await reader.iterator.moveNext()) {
          final chunk = reader.iterator.current;
          txBytes += chunk.length;
          up.add(chunk);
        }
      } catch (_) {
      } finally {
        try {
          await up.flush();
          await up.close();
        } catch (_) {}
      }
    }();

    final u2c = () async {
      try {
        await for (final chunk in up) {
          rxBytes += chunk.length;
          client.add(chunk);
        }
      } catch (_) {
      } finally {
        try {
          await client.flush();
          await client.close();
        } catch (_) {}
      }
    }();

    await Future.wait([c2u, u2c]);
    sw.stop();
    _sockets.remove(up);
    try {
      up.destroy();
    } catch (_) {}

    _emit(
      initialEntry.copyWith(
        elapsedMs: sw.elapsedMilliseconds,
        txBytes: txBytes,
        rxBytes: rxBytes,
        responseBody:
            '// 零证书模式：仅记录 HTTPS 隧道元数据，不解密 TLS 明文。\n// 上行：$txBytes 字节 · 下行：$rxBytes 字节 · 持续：${sw.elapsedMilliseconds} ms',
      ),
      update: true,
    );
  }

  Future<void> _handleHttp(
    Socket client,
    _BufferedSocketReader reader,
    String method,
    String target,
    Map<String, String> headers,
    Map<String, String> headersLower,
  ) async {
    final via = headersLower['via'] ?? '';
    if (via.contains('NetPulseProxy')) {
      _safeWrite(client, 'HTTP/1.1 508 Loop Detected\r\nConnection: close\r\n\r\n');
      return;
    }

    Uri? uri;
    if (target.startsWith('http://') || target.startsWith('https://')) {
      uri = Uri.tryParse(target);
    } else {
      final host = headersLower['host'] ?? '';
      if (host.isNotEmpty) {
        final path = target.startsWith('/') ? target : '/$target';
        uri = Uri.tryParse('http://$host$path');
      }
    }
    if (uri == null || uri.host.isEmpty) {
      _safeWrite(client, 'HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n');
      return;
    }

    // Read request body
    List<int> reqBodyBytes = const [];
    final te = (headersLower['transfer-encoding'] ?? '').toLowerCase();
    final cl = int.tryParse(headersLower['content-length'] ?? '');
    if (te.contains('chunked')) {
      final decoded = await reader.readChunked(maxBodyBytes);
      if (decoded == null) {
        _safeWrite(client, 'HTTP/1.1 413 Payload Too Large\r\nConnection: close\r\n\r\n');
        return;
      }
      reqBodyBytes = decoded;
    } else if (cl != null && cl > 0) {
      if (cl > maxBodyBytes) {
        _safeWrite(client, 'HTTP/1.1 413 Payload Too Large\r\nConnection: close\r\n\r\n');
        return;
      }
      reqBodyBytes = await reader.readExact(cl);
    }

    final id = 'cap_${++_seq}_${DateTime.now().microsecondsSinceEpoch}';
    final startedAt = DateTime.now();
    final sw = Stopwatch()..start();

    final httpClient = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..autoUncompress = false
      ..userAgent = null
      ..findProxy = (_) => 'DIRECT';

    try {
      final outReq = await httpClient.openUrl(method, uri).timeout(const Duration(seconds: 15));
      outReq.followRedirects = false;
      headers.forEach((k, v) {
        final lower = k.toLowerCase();
        if (_hopByHop.contains(lower) || lower == 'content-length') return;
        outReq.headers.set(k, v);
      });
      outReq.headers.add('Via', '1.1 NetPulseProxy');
      if (reqBodyBytes.isNotEmpty) {
        outReq.contentLength = reqBodyBytes.length;
        outReq.add(reqBodyBytes);
      }

      final outRes = await outReq.close().timeout(const Duration(seconds: 25));
      final bodyBuilder = BytesBuilder(copy: false);
      await for (final chunk in outRes) {
        if (bodyBuilder.length + chunk.length <= maxBodyBytes * 2) {
          bodyBuilder.add(chunk);
        } else {
          // Stop buffering overly huge responses to protect app memory
          break;
        }
      }
      sw.stop();

      final resBytes = bodyBuilder.takeBytes();
      final resHeaders = <String, String>{};
      final rawHead = StringBuffer('HTTP/1.1 ${outRes.statusCode} ${outRes.reasonPhrase}\r\n');
      outRes.headers.forEach((name, values) {
        final lower = name.toLowerCase();
        resHeaders[name] = values.join(', ');
        if (_hopByHop.contains(lower) || lower == 'content-length') return;
        for (final v in values) {
          rawHead.write('$name: $v\r\n');
        }
      });
      rawHead.write('Content-Length: ${resBytes.length}\r\n');
      rawHead.write('Connection: close\r\n\r\n');

      client.add(latin1.encode(rawHead.toString()));
      if (resBytes.isNotEmpty) client.add(resBytes);
      await client.flush();

      final ct = resHeaders['content-type'] ?? '';
      final ce = (resHeaders['content-encoding'] ?? '').toLowerCase();
      final reqCt = headersLower['content-type'] ?? '';

      _emit(CaptureEntry(
        id: id,
        timestamp: startedAt,
        scheme: uri.scheme,
        method: method,
        host: uri.host,
        port: uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80),
        path: '${uri.path.isEmpty ? '/' : uri.path}${uri.hasQuery ? '?${uri.query}' : ''}',
        statusCode: outRes.statusCode,
        elapsedMs: sw.elapsedMilliseconds,
        txBytes: reqBodyBytes.length,
        rxBytes: resBytes.length,
        contentType: ct,
        requestHeaders: headers,
        requestBody: _formatBodyPreview(reqBodyBytes, reqCt, ''),
        responseHeaders: resHeaders,
        responseBody: _formatBodyPreview(resBytes, ct, ce),
      ));
    } catch (e) {
      sw.stop();
      final msg = 'Bad Gateway: $e';
      final msgBytes = utf8.encode(msg);
      _safeWriteBytes(
        client,
        utf8.encode(
          'HTTP/1.1 502 Bad Gateway\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: ${msgBytes.length}\r\nConnection: close\r\n\r\n',
        ),
        msgBytes,
      );
      _emit(CaptureEntry(
        id: id,
        timestamp: startedAt,
        scheme: uri.scheme,
        method: method,
        host: uri.host,
        port: uri.hasPort ? uri.port : 80,
        path: '${uri.path.isEmpty ? '/' : uri.path}${uri.hasQuery ? '?${uri.query}' : ''}',
        statusCode: 502,
        elapsedMs: sw.elapsedMilliseconds,
        txBytes: reqBodyBytes.length,
        rxBytes: 0,
        contentType: 'text/plain',
        requestHeaders: headers,
        requestBody: _formatBodyPreview(reqBodyBytes, headersLower['content-type'] ?? '', ''),
        responseBody: msg,
      ));
    } finally {
      httpClient.close(force: true);
    }
  }

  static String _formatBodyPreview(List<int> bytes, String contentType, String contentEncoding) {
    if (bytes.isEmpty) return '';
    final ct = contentType.toLowerCase();
    if (ct.startsWith('image/') ||
        ct.startsWith('audio/') ||
        ct.startsWith('video/') ||
        ct.contains('octet-stream') ||
        ct.contains('pdf') ||
        ct.contains('zip')) {
      return '// 二进制内容（${bytes.length} 字节，${contentType.isEmpty ? 'binary' : contentType}）';
    }
    var view = bytes;
    if (contentEncoding.contains('gzip') && bytes.length <= 2 * 1024 * 1024) {
      try {
        view = gzip.decode(bytes);
      } catch (_) {}
    }
    var text = TextEncodingUtils.decodeHttpBody(view, contentType: contentType);
    if (text.length > maxPreviewChars) {
      text = '${text.substring(0, maxPreviewChars)}\n\n// [超过 128 KB，已截断预览]';
    } else if (ct.contains('json') ||
        text.trimLeft().startsWith('{') ||
        text.trimLeft().startsWith('[')) {
      try {
        text = const JsonEncoder.withIndent('  ').convert(jsonDecode(text));
      } catch (_) {}
    }
    return text;
  }

  void _safeWrite(Socket s, String ascii) {
    try {
      s.add(latin1.encode(ascii));
    } catch (_) {}
  }

  void _safeWriteBytes(Socket s, List<int> head, List<int> body) {
    try {
      s.add(head);
      s.add(body);
    } catch (_) {}
  }

  /// Reads active TCP/UDP connections on desktop platforms using `lsof` / `netstat`.
  static Future<({List<ActiveConnection> connections, String? note})> loadActiveConnections() async {
    if (!PlatformInfo.canReadListeningPorts) {
      return (
        connections: const <ActiveConnection>[],
        note: '活跃连接与进程查看仅支持 Windows / macOS / Linux 桌面端；移动端受系统沙盒限制无法枚举其他应用连接。',
      );
    }
    try {
      if (PlatformInfo.isMacOS || PlatformInfo.isLinux) {
        final bin = PlatformInfo.isMacOS ? '/usr/sbin/lsof' : 'lsof';
        final res = await Process.run(bin, ['-nP', '-iTCP', '-iUDP'])
            .timeout(const Duration(seconds: 3));
        final list = SystemParsers.parseLsofConnections(res.stdout.toString());
        return (connections: list, note: list.isEmpty ? '当前未读取到活跃网络连接' : null);
      }
      if (PlatformInfo.isWindows) {
        final res = await Process.run('netstat', ['-ano'])
            .timeout(const Duration(seconds: 3));
        final list = SystemParsers.parseWindowsActiveNetstat(res.stdout.toString());
        return (connections: list, note: list.isEmpty ? '当前未读取到活跃网络连接' : null);
      }
    } catch (e) {
      return (connections: const <ActiveConnection>[], note: '读取活跃连接失败：$e');
    }
    return (connections: const <ActiveConnection>[], note: '当前平台不支持读取活跃连接');
  }
}

class _BufferedSocketReader {
  _BufferedSocketReader(this.iterator);

  final StreamIterator<Uint8List> iterator;
  final List<int> _buf = [];

  List<int> takeRemaining() {
    if (_buf.isEmpty) return const [];
    final out = Uint8List.fromList(_buf);
    _buf.clear();
    return out;
  }

  int _indexOfCrlfCrlf() {
    for (var i = 0; i <= _buf.length - 4; i++) {
      if (_buf[i] == 13 && _buf[i + 1] == 10 && _buf[i + 2] == 13 && _buf[i + 3] == 10) {
        return i;
      }
    }
    return -1;
  }

  int _indexOfCrlf() {
    for (var i = 0; i <= _buf.length - 2; i++) {
      if (_buf[i] == 13 && _buf[i + 1] == 10) return i;
    }
    return -1;
  }

  Future<List<int>?> readUntilCrlfCrlf(int maxBytes) async {
    while (true) {
      final idx = _indexOfCrlfCrlf();
      if (idx >= 0) {
        final out = _buf.sublist(0, idx);
        _buf.removeRange(0, idx + 4);
        return out;
      }
      if (_buf.length > maxBytes) return null;
      if (!await iterator.moveNext()) return null;
      _buf.addAll(iterator.current);
    }
  }

  Future<String?> _readLine(int maxLen) async {
    while (true) {
      final idx = _indexOfCrlf();
      if (idx >= 0) {
        final line = latin1.decode(_buf.sublist(0, idx));
        _buf.removeRange(0, idx + 2);
        return line;
      }
      if (_buf.length > maxLen) return null;
      if (!await iterator.moveNext()) return null;
      _buf.addAll(iterator.current);
    }
  }

  Future<List<int>> readExact(int count) async {
    while (_buf.length < count) {
      if (!await iterator.moveNext()) break;
      _buf.addAll(iterator.current);
    }
    final take = _buf.length < count ? _buf.length : count;
    final out = _buf.sublist(0, take);
    _buf.removeRange(0, take);
    return out;
  }

  Future<List<int>?> readChunked(int maxBytes) async {
    final out = BytesBuilder(copy: false);
    while (true) {
      final sizeLine = await _readLine(1024);
      if (sizeLine == null) return null;
      final sizeHex = sizeLine.split(';').first.trim();
      final size = int.tryParse(sizeHex, radix: 16);
      if (size == null || size < 0) return null;
      if (size == 0) {
        // Drain trailing CRLF
        await _readLine(1024);
        return out.takeBytes();
      }
      if (out.length + size > maxBytes) return null;
      final chunk = await readExact(size);
      out.add(chunk);
      await readExact(2); // trailing CRLF
    }
  }
}

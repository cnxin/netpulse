import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/v2_models.dart';
import '../utils/app_info.dart';
import '../utils/text_encoding.dart';

class ApiDebugService {
  static const int maxPreviewBytes = 2 * 1024 * 1024;

  static String applyEnv(String input, Map<String, String> env) {
    if (env.isEmpty || !input.contains('{{')) return input;
    return input.replaceAllMapped(RegExp(r'\{\{\s*([a-zA-Z0-9_.-]+)\s*\}\}'), (m) {
      final key = m.group(1)!;
      return env[key] ?? m.group(0)!;
    });
  }

  static Uri? buildFinalUri(
    String rawUrl,
    List<ApiKeyValue> params,
    Map<String, String> env,
  ) {
    var resolved = applyEnv(rawUrl.trim(), env);
    if (resolved.isEmpty) return null;
    if (!resolved.startsWith('http://') && !resolved.startsWith('https://')) {
      resolved = 'https://$resolved';
    }
    final base = Uri.tryParse(resolved);
    if (base == null || base.host.isEmpty) return null;
    if (base.scheme != 'http' && base.scheme != 'https') return null;

    final enabledParams = params
        .where((p) => p.enabled && p.key.trim().isNotEmpty)
        .toList();
    if (enabledParams.isEmpty) return base;

    final merged = <String, List<String>>{};
    base.queryParametersAll.forEach((k, v) => merged[k] = List<String>.from(v));
    for (final p in enabledParams) {
      final k = applyEnv(p.key.trim(), env);
      final v = applyEnv(p.value, env);
      merged.putIfAbsent(k, () => <String>[]).add(v);
    }
    final queryParts = <String>[];
    merged.forEach((k, vals) {
      for (final v in vals) {
        queryParts.add('${Uri.encodeQueryComponent(k)}=${Uri.encodeQueryComponent(v)}');
      }
    });
    return base.replace(query: queryParts.join('&'));
  }

  static Map<String, String> buildHeaders(
    ApiRequestItem req,
    Map<String, String> env,
  ) {
    final map = <String, String>{};
    bool hasKey(String lower) => map.keys.any((k) => k.toLowerCase() == lower);

    for (final h in req.headers) {
      if (!h.enabled || h.key.trim().isEmpty) continue;
      map[applyEnv(h.key.trim(), env)] = applyEnv(h.value, env);
    }

    switch (req.authType) {
      case ApiAuthType.bearer:
        final token = applyEnv(req.authToken.trim(), env);
        if (token.isNotEmpty && !hasKey('authorization')) {
          map['Authorization'] = 'Bearer $token';
        }
      case ApiAuthType.apiKey:
        final name = applyEnv(req.authKeyName.trim(), env);
        final val = applyEnv(req.authToken, env);
        if (name.isNotEmpty && val.isNotEmpty && !hasKey(name.toLowerCase())) {
          map[name] = val;
        }
      case ApiAuthType.basic:
        final user = applyEnv(req.authUsername, env);
        final pass = applyEnv(req.authPassword, env);
        if ((user.isNotEmpty || pass.isNotEmpty) && !hasKey('authorization')) {
          final encoded = base64.encode(utf8.encode('$user:$pass'));
          map['Authorization'] = 'Basic $encoded';
        }
      case ApiAuthType.none:
        break;
    }

    final allowsBody = req.method != 'GET' && req.method != 'HEAD';
    if (allowsBody && req.bodyType != 'none' && !hasKey('content-type')) {
      switch (req.bodyType) {
        case 'json':
          map['Content-Type'] = 'application/json; charset=utf-8';
        case 'form':
          map['Content-Type'] = 'application/x-www-form-urlencoded; charset=utf-8';
        case 'text':
          map['Content-Type'] = 'text/plain; charset=utf-8';
      }
    }

    if (!hasKey('user-agent')) {
      map['User-Agent'] = kAppUserAgent;
    }
    return map;
  }

  static Future<ApiResponseResult> send(
    ApiRequestItem req, {
    Map<String, String> env = const {},
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final uri = buildFinalUri(req.url, req.params, env);
    if (uri == null) {
      return const ApiResponseResult(
        statusCode: 0,
        statusReason: '',
        elapsedMs: 0,
        sizeBytes: 0,
        headers: {},
        body: '',
        error: '请输入有效的 HTTP / HTTPS 请求地址',
      );
    }

    final client = HttpClient()
      ..connectionTimeout = timeout
      ..userAgent = null;
    final sw = Stopwatch()..start();
    try {
      final httpReq = await client.openUrl(req.method.toUpperCase(), uri).timeout(timeout);
      httpReq.followRedirects = true;
      httpReq.maxRedirects = 5;

      final headers = buildHeaders(req, env);
      headers.forEach((k, v) => httpReq.headers.set(k, v));

      final allowsBody = req.method != 'GET' && req.method != 'HEAD';
      if (allowsBody && req.bodyType != 'none' && req.body.isNotEmpty) {
        final resolvedBody = applyEnv(req.body, env);
        final bytes = utf8.encode(resolvedBody);
        httpReq.contentLength = bytes.length;
        httpReq.add(bytes);
      }

      final httpRes = await httpReq.close().timeout(timeout);
      final chunks = BytesBuilder(copy: false);
      var totalBytes = 0;
      var truncated = false;
      await for (final chunk in httpRes.timeout(timeout)) {
        totalBytes += chunk.length;
        if (chunks.length < maxPreviewBytes) {
          final remaining = maxPreviewBytes - chunks.length;
          if (chunk.length <= remaining) {
            chunks.add(chunk);
          } else {
            chunks.add(chunk.sublist(0, remaining));
            truncated = true;
          }
        } else {
          truncated = true;
        }
      }
      sw.stop();

      final resHeaders = <String, String>{};
      httpRes.headers.forEach((name, values) {
        resHeaders[name] = values.join(', ');
      });
      final contentType = resHeaders['content-type'] ?? '';
      final rawBytes = chunks.takeBytes();
      final bodyText = _decodePreview(rawBytes, contentType);
      String? pretty;
      if (!truncated &&
          (contentType.toLowerCase().contains('json') ||
              bodyText.trimLeft().startsWith('{') ||
              bodyText.trimLeft().startsWith('['))) {
        try {
          pretty = const JsonEncoder.withIndent('  ').convert(jsonDecode(bodyText));
        } catch (_) {}
      }

      return ApiResponseResult(
        statusCode: httpRes.statusCode,
        statusReason: httpRes.reasonPhrase,
        elapsedMs: sw.elapsedMilliseconds,
        sizeBytes: totalBytes,
        headers: resHeaders,
        body: truncated ? '$bodyText\n\n// [响应超过 2 MB，已截断预览]' : bodyText,
        prettyBody: pretty,
        contentType: contentType,
        truncated: truncated,
      );
    } on SocketException catch (e) {
      sw.stop();
      return ApiResponseResult(
        statusCode: 0,
        statusReason: '',
        elapsedMs: sw.elapsedMilliseconds,
        sizeBytes: 0,
        headers: const {},
        body: '',
        error: '网络连接失败：${e.message}',
      );
    } on HandshakeException catch (e) {
      sw.stop();
      return ApiResponseResult(
        statusCode: 0,
        statusReason: '',
        elapsedMs: sw.elapsedMilliseconds,
        sizeBytes: 0,
        headers: const {},
        body: '',
        error: 'TLS/SSL 握手失败：${e.message}',
      );
    } catch (e) {
      sw.stop();
      return ApiResponseResult(
        statusCode: 0,
        statusReason: '',
        elapsedMs: sw.elapsedMilliseconds,
        sizeBytes: 0,
        headers: const {},
        body: '',
        error: '请求失败：$e',
      );
    } finally {
      client.close(force: true);
    }
  }

  static String _decodePreview(List<int> bytes, String contentType) {
    final ct = contentType.toLowerCase();
    final isLikelyBinary = ct.startsWith('image/') ||
        ct.startsWith('audio/') ||
        ct.startsWith('video/') ||
        ct.contains('octet-stream') ||
        ct.contains('pdf') ||
        ct.contains('zip');
    if (isLikelyBinary) {
      return '// 二进制响应内容（${bytes.length} 字节，Content-Type: $contentType）';
    }
    return TextEncodingUtils.decodeHttpBody(bytes, contentType: contentType);
  }

  static String _shellQuote(String s) => "'${s.replaceAll("'", "'\\''")}'";

  static String toCurl(
    ApiRequestItem req, {
    Map<String, String> env = const {},
  }) {
    final uri = buildFinalUri(req.url, req.params, env);
    final urlStr = uri?.toString() ?? applyEnv(req.url.trim(), env);
    final buf = StringBuffer('curl -X ${req.method.toUpperCase()} ${_shellQuote(urlStr)}');
    final headers = buildHeaders(req, env);
    headers.forEach((k, v) {
      buf.write(' \\\n  -H ${_shellQuote('$k: $v')}');
    });
    final allowsBody = req.method != 'GET' && req.method != 'HEAD';
    if (allowsBody && req.bodyType != 'none' && req.body.isNotEmpty) {
      buf.write(' \\\n  --data-raw ${_shellQuote(applyEnv(req.body, env))}');
    }
    return buf.toString();
  }
}

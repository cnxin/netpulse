import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show immutable;

import '../models/batch2_models.dart';
import '../models/v2_models.dart';
import '../utils/app_info.dart';
import '../utils/text_encoding.dart';
import 'dns_service.dart';

@immutable
class ApiMultipartField {
  const ApiMultipartField({
    required this.name,
    this.value = '',
    this.isFile = false,
    this.filePath = '',
    this.fileName = '',
    this.fileBytes,
    this.enabled = true,
  });

  final String name;
  final String value;
  final bool isFile;
  final String filePath;
  final String fileName;
  final Uint8List? fileBytes;
  final bool enabled;
}

class ApiDebugService {
  static const int maxPreviewBytes = 2 * 1024 * 1024;
  static const int maxMultipartFileBytes = 20 * 1024 * 1024;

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
    if (allowsBody && req.bodyType != 'none' && req.bodyType != 'multipart' && !hasKey('content-type')) {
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

  /// Builds an RFC 7578 `multipart/form-data` payload from text and file fields.
  static Future<({Uint8List bytes, String boundary})> buildMultipartBody(
    List<ApiMultipartField> fields,
    Map<String, String> env,
  ) async {
    final rng = math.Random.secure();
    final randHex = List.generate(12, (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    final boundary = '----NetPulseFormBoundary$randHex';
    final out = BytesBuilder(copy: false);

    String sanitizeQuoted(String s) => s.replaceAll(RegExp(r'[\r\n"]'), '_');

    for (final field in fields) {
      if (!field.enabled) continue;
      final name = applyEnv(field.name.trim(), env);
      if (name.isEmpty) continue;
      out.add(utf8.encode('--$boundary\r\n'));
      if (field.isFile) {
        Uint8List fileData;
        String fileName = field.fileName.trim();
        if (field.fileBytes != null) {
          fileData = field.fileBytes!;
          if (fileName.isEmpty) fileName = 'upload.bin';
        } else if (field.filePath.trim().isNotEmpty) {
          final file = File(field.filePath.trim());
          if (!await file.exists()) {
            throw FileSystemException('附件文件不存在', field.filePath);
          }
          final stat = await file.stat();
          if (stat.size > maxMultipartFileBytes) {
            throw const FormatException('单个 Multipart 附件不能超过 20 MB');
          }
          fileData = await file.readAsBytes();
          if (fileName.isEmpty) {
            fileName = field.filePath.split(RegExp(r'[/\\]')).last;
          }
        } else {
          fileData = Uint8List(0);
          if (fileName.isEmpty) fileName = 'empty.bin';
        }
        out.add(utf8.encode(
          'Content-Disposition: form-data; name="${sanitizeQuoted(name)}"; filename="${sanitizeQuoted(fileName)}"\r\n'
          'Content-Type: application/octet-stream\r\n\r\n',
        ));
        out.add(fileData);
        out.add(const [13, 10]);
      } else {
        final val = applyEnv(field.value, env);
        out.add(utf8.encode(
          'Content-Disposition: form-data; name="${sanitizeQuoted(name)}"\r\n\r\n',
        ));
        out.add(utf8.encode(val));
        out.add(const [13, 10]);
      }
    }
    out.add(utf8.encode('--$boundary--\r\n'));
    return (bytes: out.takeBytes(), boundary: boundary);
  }

  /// Parses a pasted shell `curl` command into an [ApiRequestItem] (plus TLS/multipart hints).
  static ({
    ApiRequestItem? request,
    bool insecure,
    List<ApiMultipartField> multipartFields,
    String? error,
  }) parseCurl(String raw) {
    final cleaned = raw
        .replaceAll('\\\r\n', ' ')
        .replaceAll('\\\n', ' ')
        .replaceAll('^\r\n', ' ')
        .replaceAll('^\n', ' ')
        .trim();
    if (cleaned.isEmpty) {
      return (request: null, insecure: false, multipartFields: const [], error: '请先粘贴 cURL 命令');
    }

    final tokens = _tokenizeShell(cleaned);
    if (tokens.isEmpty) {
      return (request: null, insecure: false, multipartFields: const [], error: '无法解析 cURL 命令');
    }
    var i = 0;
    if (tokens[0].toLowerCase() == 'curl' || tokens[0].toLowerCase() == 'curl.exe') {
      i = 1;
    }

    String? explicitMethod;
    String rawUrl = '';
    final headers = <ApiKeyValue>[];
    final bodyParts = <String>[];
    final multipart = <ApiMultipartField>[];
    var authType = ApiAuthType.none;
    var authToken = '';
    var authKeyName = 'X-API-Key';
    var authUser = '';
    var authPass = '';
    var insecure = false;
    var hasUrlEncodeData = false;

    String? nextVal() => (i + 1 < tokens.length) ? tokens[++i] : null;

    for (; i < tokens.length; i++) {
      final tok = tokens[i];
      if (tok == '-X' || tok == '--request') {
        explicitMethod = nextVal()?.toUpperCase();
      } else if (tok == '-H' || tok == '--header') {
        final hv = nextVal();
        if (hv != null) {
          final colon = hv.indexOf(':');
          if (colon > 0) {
            final k = hv.substring(0, colon).trim();
            final v = hv.substring(colon + 1).trim();
            if (k.toLowerCase() == 'authorization' && v.toLowerCase().startsWith('bearer ')) {
              authType = ApiAuthType.bearer;
              authToken = v.substring(7).trim();
            } else if (k.toLowerCase() == 'authorization' && v.toLowerCase().startsWith('basic ')) {
              try {
                final decoded = utf8.decode(base64Decode(v.substring(6).trim()));
                final sep = decoded.indexOf(':');
                authType = ApiAuthType.basic;
                authUser = sep >= 0 ? decoded.substring(0, sep) : decoded;
                authPass = sep >= 0 ? decoded.substring(sep + 1) : '';
              } catch (_) {
                headers.add(ApiKeyValue(key: k, value: v));
              }
            } else {
              headers.add(ApiKeyValue(key: k, value: v));
            }
          }
        }
      } else if (tok == '-d' ||
          tok == '--data' ||
          tok == '--data-raw' ||
          tok == '--data-binary' ||
          tok == '--data-ascii') {
        final dv = nextVal();
        if (dv != null) bodyParts.add(dv);
      } else if (tok == '--data-urlencode') {
        final dv = nextVal();
        if (dv != null) {
          bodyParts.add(dv);
          hasUrlEncodeData = true;
        }
      } else if (tok == '-F' || tok == '--form') {
        final fv = nextVal();
        if (fv != null) {
          final eq = fv.indexOf('=');
          if (eq > 0) {
            final name = fv.substring(0, eq).trim();
            final val = fv.substring(eq + 1).trim();
            if (val.startsWith('@')) {
              final path = val.substring(1);
              multipart.add(ApiMultipartField(
                name: name,
                isFile: true,
                filePath: path,
                fileName: path.split(RegExp(r'[/\\]')).last,
              ));
            } else {
              multipart.add(ApiMultipartField(name: name, value: val));
            }
          }
        }
      } else if (tok == '-u' || tok == '--user') {
        final uv = nextVal();
        if (uv != null) {
          final sep = uv.indexOf(':');
          authType = ApiAuthType.basic;
          authUser = sep >= 0 ? uv.substring(0, sep) : uv;
          authPass = sep >= 0 ? uv.substring(sep + 1) : '';
        }
      } else if (tok == '-A' || tok == '--user-agent') {
        final ua = nextVal();
        if (ua != null) headers.add(ApiKeyValue(key: 'User-Agent', value: ua));
      } else if (tok == '-b' || tok == '--cookie') {
        final ck = nextVal();
        if (ck != null) headers.add(ApiKeyValue(key: 'Cookie', value: ck));
      } else if (tok == '-k' || tok == '--insecure') {
        insecure = true;
      } else if (tok == '-I' || tok == '--head') {
        explicitMethod ??= 'HEAD';
      } else if (tok == '--url') {
        final u = nextVal();
        if (u != null) rawUrl = u;
      } else if (tok.startsWith('http://') || tok.startsWith('https://')) {
        rawUrl = tok;
      } else if (!tok.startsWith('-') && rawUrl.isEmpty && tok.contains('.')) {
        rawUrl = tok;
      }
    }

    if (rawUrl.isEmpty) {
      return (request: null, insecure: insecure, multipartFields: const [], error: '未在 cURL 命令中找到目标 URL');
    }

    final normalizedUrl = (rawUrl.startsWith('http://') || rawUrl.startsWith('https://'))
        ? rawUrl
        : 'https://$rawUrl';
    final uri = Uri.tryParse(normalizedUrl);
    if (uri == null || uri.host.isEmpty) {
      return (request: null, insecure: insecure, multipartFields: const [], error: '解析出的 URL 无效：$rawUrl');
    }

    final baseUrl = '${uri.scheme}://${uri.authority}${uri.path}';
    final params = <ApiKeyValue>[];
    uri.queryParametersAll.forEach((k, vals) {
      for (final v in vals) {
        params.add(ApiKeyValue(key: k, value: v));
      }
    });

    final body = bodyParts.join('&');
    final ctHeader = headers
        .where((h) => h.key.toLowerCase() == 'content-type')
        .map((h) => h.value.toLowerCase())
        .firstOrNull ??
        '';
    final method = explicitMethod ?? ((body.isNotEmpty || multipart.isNotEmpty) ? 'POST' : 'GET');
    String bodyType;
    if (multipart.isNotEmpty) {
      bodyType = 'multipart';
    } else if (body.isEmpty) {
      bodyType = 'none';
    } else if (ctHeader.contains('json') ||
        body.trimLeft().startsWith('{') ||
        body.trimLeft().startsWith('[')) {
      bodyType = 'json';
    } else if (hasUrlEncodeData || ctHeader.contains('x-www-form-urlencoded')) {
      bodyType = 'form';
    } else {
      bodyType = 'text';
    }

    final req = ApiRequestItem(
      id: 'curl_${DateTime.now().microsecondsSinceEpoch}',
      name: uri.path.length > 1 ? '${uri.host}${uri.path}' : uri.host,
      method: method,
      url: baseUrl,
      params: params,
      headers: headers,
      body: body,
      bodyType: bodyType,
      authType: authType,
      authToken: authToken,
      authKeyName: authKeyName,
      authUsername: authUser,
      authPassword: authPass,
    );
    return (request: req, insecure: insecure, multipartFields: multipart, error: null);
  }

  static List<String> _tokenizeShell(String input) {
    final out = <String>[];
    final buf = StringBuffer();
    var inSingle = false;
    var inDouble = false;
    var hasToken = false;

    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (inSingle) {
        if (ch == "'") {
          inSingle = false;
        } else {
          buf.write(ch);
        }
      } else if (inDouble) {
        if (ch == '"') {
          inDouble = false;
        } else if (ch == r'\' && i + 1 < input.length) {
          final next = input[i + 1];
          if (next == '"' || next == r'\' || next == r'$' || next == '`') {
            buf.write(next);
            i++;
          } else {
            buf.write(ch);
          }
        } else {
          buf.write(ch);
        }
      } else {
        if (ch == "'") {
          inSingle = true;
          hasToken = true;
        } else if (ch == '"') {
          inDouble = true;
          hasToken = true;
        } else if (ch == r'\' && i + 1 < input.length) {
          buf.write(input[++i]);
          hasToken = true;
        } else if (ch.trim().isEmpty) {
          if (hasToken) {
            out.add(buf.toString());
            buf.clear();
            hasToken = false;
          }
        } else {
          buf.write(ch);
          hasToken = true;
        }
      }
    }
    if (hasToken) {
      out.add(buf.toString());
    }
    return out;
  }

  static Future<ApiResponseResult> send(
    ApiRequestItem req, {
    Map<String, String> env = const {},
    Duration timeout = const Duration(seconds: 20),
    String proxyMode = 'system', // 'system' | 'direct' | 'http'
    String proxyHost = '',
    int proxyPort = 7890,
    bool allowInsecureTls = false,
    List<ApiMultipartField> multipartFields = const [],
    Future<SystemProxyInfo> Function()? systemProxyLoader,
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

    DnsProxySpec? activeProxy;
    if (proxyMode == 'http') {
      final cleanProxy = proxyHost.trim();
      if (cleanProxy.isEmpty || proxyPort < 1 || proxyPort > 65535) {
        return const ApiResponseResult(
          statusCode: 0,
          statusReason: '',
          elapsedMs: 0,
          sizeBytes: 0,
          headers: {},
          body: '',
          error: '手动 HTTP 代理地址或端口无效',
        );
      }
      final disp = cleanProxy.contains(':') ? '[$cleanProxy]' : cleanProxy;
      activeProxy = (mode: 'http', host: cleanProxy, port: proxyPort, label: '$disp:$proxyPort');
    } else if (proxyMode == 'system') {
      final resolved = await DnsService.resolveActiveProxy(
        proxyMode: 'system',
        systemProxyLoader: systemProxyLoader,
      );
      if (resolved != null && resolved.mode == 'http') {
        activeProxy = resolved;
      }
    }

    final client = HttpClient()
      ..connectionTimeout = timeout
      ..userAgent = null;
    if (activeProxy != null) {
      final h = activeProxy.host;
      final fmtHost = h.contains(':') && !h.startsWith('[') ? '[$h]' : h;
      client.findProxy = (_) => 'PROXY $fmtHost:${activeProxy!.port}';
    } else if (proxyMode == 'direct') {
      client.findProxy = (_) => 'DIRECT';
    }
    if (allowInsecureTls) {
      client.badCertificateCallback = (_, _, _) => true;
    }

    final sw = Stopwatch()..start();
    try {
      final httpReq = await client.openUrl(req.method.toUpperCase(), uri).timeout(timeout);
      httpReq.followRedirects = true;
      httpReq.maxRedirects = 5;

      final headers = buildHeaders(req, env);
      headers.forEach((k, v) => httpReq.headers.set(k, v));

      final allowsBody = req.method != 'GET' && req.method != 'HEAD';
      if (allowsBody && req.bodyType == 'multipart') {
        final built = await buildMultipartBody(multipartFields, env);
        httpReq.headers.set(
          HttpHeaders.contentTypeHeader,
          'multipart/form-data; boundary=${built.boundary}',
        );
        httpReq.contentLength = built.bytes.length;
        httpReq.add(built.bytes);
      } else if (allowsBody && req.bodyType != 'none' && req.body.isNotEmpty) {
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
        error: 'TLS/SSL 握手失败：${e.message}${allowInsecureTls ? "" : "（如为自签测试证书，可开启「忽略自签 TLS」重试）"}',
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
    bool allowInsecureTls = false,
    List<ApiMultipartField> multipartFields = const [],
  }) {
    final uri = buildFinalUri(req.url, req.params, env);
    final urlStr = uri?.toString() ?? applyEnv(req.url.trim(), env);
    final buf = StringBuffer('curl');
    if (allowInsecureTls) buf.write(' -k');
    buf.write(' -X ${req.method.toUpperCase()} ${_shellQuote(urlStr)}');
    final headers = buildHeaders(req, env);
    headers.forEach((k, v) {
      buf.write(' \\\n  -H ${_shellQuote('$k: $v')}');
    });
    final allowsBody = req.method != 'GET' && req.method != 'HEAD';
    if (allowsBody && req.bodyType == 'multipart') {
      for (final f in multipartFields.where((e) => e.enabled && e.name.trim().isNotEmpty)) {
        final name = applyEnv(f.name.trim(), env);
        final rhs = f.isFile
            ? '@${f.filePath.isNotEmpty ? f.filePath : (f.fileName.isNotEmpty ? f.fileName : "file.bin")}'
            : applyEnv(f.value, env);
        buf.write(' \\\n  -F ${_shellQuote('$name=$rhs')}');
      }
    } else if (allowsBody && req.bodyType != 'none' && req.body.isNotEmpty) {
      buf.write(' \\\n  --data-raw ${_shellQuote(applyEnv(req.body, env))}');
    }
    return buf.toString();
  }
}

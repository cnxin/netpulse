import 'dart:convert';

import '../models/v2_models.dart';
import '../utils/app_info.dart';
import '../utils/formatters.dart';
import '../utils/secret_redactor.dart';

/// HAR 1.2 export and traffic analysis service (compatible with Chrome / Charles / Reqable).
class HarService {
  /// Exports captured entries to HAR 1.2 JSON.
  ///
  /// Defaults to [redactSecrets] = `true` (v2.8.0) so Authorization, Cookie, Set-Cookie,
  /// custom auth headers, URL/query secrets, and sensitive request/response bodies are
  /// safely scrubbed before leaving the app.
  static String exportHarJson(
    List<CaptureEntry> entries, {
    bool redactSecrets = true,
    bool privacyMode = false,
  }) {
    String maskUrlHost(String raw) {
      if (!privacyMode) return raw;
      var out = raw;
      final uri = Uri.tryParse(raw);
      if (uri != null && uri.host.isNotEmpty) {
        final masked = maskIp(uri.host, true);
        if (masked != uri.host) {
          out = out.replaceFirst(uri.host, masked);
        }
      }
      return SecretRedactor.redactIpsInText(out);
    }

    Map<String, String> maskHeadersIfNeeded(Map<String, String> headers) {
      if (!privacyMode) return headers;
      return headers.map((k, v) => MapEntry(k, SecretRedactor.redactIpsInText(v)));
    }

    String maskTextIfNeeded(String body) {
      if (!privacyMode || body.isEmpty) return body;
      return SecretRedactor.redactIpsInText(body);
    }

    final harEntries = entries.map((e) {
      final rawUrl = redactSecrets ? SecretRedactor.redactUrl(e.fullUrl) : e.fullUrl;
      final outUrl = maskUrlHost(rawUrl);
      final reqHeaders = maskHeadersIfNeeded(
        redactSecrets ? SecretRedactor.redactHeaderMap(e.requestHeaders) : e.requestHeaders,
      );
      final resHeaders = maskHeadersIfNeeded(
        redactSecrets ? SecretRedactor.redactHeaderMap(e.responseHeaders) : e.responseHeaders,
      );
      final reqBody = maskTextIfNeeded(
        redactSecrets ? SecretRedactor.redactBody(e.requestBody) : e.requestBody,
      );
      final resBody = maskTextIfNeeded(
        redactSecrets ? SecretRedactor.redactBody(e.responseBody) : e.responseBody,
      );

      return {
        'startedDateTime': e.timestamp.toUtc().toIso8601String(),
        'time': e.elapsedMs,
        'request': {
          'method': e.method,
          'url': outUrl,
          'httpVersion': 'HTTP/1.1',
          'cookies': const [],
          'headers': reqHeaders.entries
              .map((h) => {'name': h.key, 'value': h.value})
              .toList(),
          'queryString': const [],
          'headersSize': -1,
          'bodySize': e.txBytes,
          if (reqBody.isNotEmpty)
            'postData': {
              'mimeType': reqHeaders['content-type'] ??
                  reqHeaders['Content-Type'] ??
                  'text/plain',
              'text': reqBody,
            },
        },
        'response': {
          'status': e.statusCode,
          'statusText': e.isTunnel ? 'Connection Established' : '',
          'httpVersion': 'HTTP/1.1',
          'cookies': const [],
          'headers': resHeaders.entries
              .map((h) => {'name': h.key, 'value': h.value})
              .toList(),
          'content': {
            'size': e.rxBytes,
            'mimeType': e.contentType.isEmpty ? 'application/octet-stream' : e.contentType,
            if (!e.isTunnel && resBody.isNotEmpty) 'text': resBody,
          },
          'redirectURL': '',
          'headersSize': -1,
          'bodySize': e.rxBytes,
        },
        'cache': const {},
        'timings': {'send': 0, 'wait': e.elapsedMs, 'receive': 0},
        if (e.isTunnel) '_tunnel': true,
      };
    }).toList();

    final root = {
      'log': {
        'version': '1.2',
        'creator': {'name': 'NetPulse', 'version': kAppVersion},
        'entries': harEntries,
      },
    };
    return const JsonEncoder.withIndent('  ').convert(root);
  }

  static HarAnalysis analyzeEntries(List<CaptureEntry> entries, {String sourceName = '当前代理抓包'}) {
    if (entries.isEmpty) {
      return HarAnalysis(
        sourceName: sourceName,
        totalRequests: 0,
        totalBytes: 0,
        avgMs: 0,
        errorCount: 0,
        byHost: const [],
        byStatus: const {},
        entries: const [],
      );
    }

    var totalBytes = 0;
    var totalMs = 0;
    var errorCount = 0;
    final statusBuckets = <String, int>{};
    final hostAcc = <String, ({int count, int bytes, int ms})>{};

    for (final e in entries) {
      final bytes = e.totalBytes < 0 ? 0 : e.totalBytes;
      totalBytes += bytes;
      totalMs += e.elapsedMs < 0 ? 0 : e.elapsedMs;
      if (e.statusCode >= 400 || e.statusCode == 0) errorCount++;

      final bucket = e.isTunnel
          ? 'TUNNEL'
          : (e.statusCode <= 0 ? 'ERR' : '${e.statusCode ~/ 100}xx');
      statusBuckets[bucket] = (statusBuckets[bucket] ?? 0) + 1;

      final hostKey = e.host.isEmpty ? '(unknown)' : e.host;
      final prev = hostAcc[hostKey] ?? (count: 0, bytes: 0, ms: 0);
      hostAcc[hostKey] = (
        count: prev.count + 1,
        bytes: prev.bytes + bytes,
        ms: prev.ms + (e.elapsedMs < 0 ? 0 : e.elapsedMs),
      );
    }

    final denom = totalBytes > 0 ? totalBytes : entries.length;
    final byHost = hostAcc.entries.map((kv) {
      final v = kv.value;
      final pct = totalBytes > 0 ? (v.bytes * 100.0 / denom) : (v.count * 100.0 / denom);
      return HarHostStat(
        host: kv.key,
        count: v.count,
        totalBytes: v.bytes,
        avgMs: v.count > 0 ? (v.ms / v.count).round() : 0,
        percent: pct,
      );
    }).toList()
      ..sort((a, b) {
        final cmp = b.totalBytes.compareTo(a.totalBytes);
        return cmp != 0 ? cmp : b.count.compareTo(a.count);
      });

    return HarAnalysis(
      sourceName: sourceName,
      totalRequests: entries.length,
      totalBytes: totalBytes,
      avgMs: (totalMs / entries.length).round(),
      errorCount: errorCount,
      byHost: byHost,
      byStatus: statusBuckets,
      entries: entries,
    );
  }

  static HarAnalysis parseAndAnalyzeHar(String rawJson, {String sourceName = '导入 HAR'}) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) {
        return HarAnalysis(
          sourceName: sourceName,
          totalRequests: 0,
          totalBytes: 0,
          avgMs: 0,
          errorCount: 0,
          byHost: const [],
          byStatus: const {},
          entries: const [],
          error: 'HAR JSON 根节点必须为对象',
        );
      }
      final log = decoded['log'];
      if (log is! Map<String, dynamic> || log['entries'] is! List) {
        return HarAnalysis(
          sourceName: sourceName,
          totalRequests: 0,
          totalBytes: 0,
          avgMs: 0,
          errorCount: 0,
          byHost: const [],
          byStatus: const {},
          entries: const [],
          error: '缺少标准的 log.entries 字段',
        );
      }

      Map<String, String> readHeaders(dynamic list) {
        final out = <String, String>{};
        if (list is List) {
          for (final item in list.whereType<Map<String, dynamic>>()) {
            final name = item['name']?.toString() ?? '';
            if (name.isEmpty) continue;
            out[name] = item['value']?.toString() ?? '';
          }
        }
        return out;
      }

      int readInt(dynamic v) {
        if (v is int) return v < 0 ? 0 : v;
        if (v is num) return v < 0 ? 0 : v.round();
        final p = int.tryParse(v?.toString() ?? '');
        return (p == null || p < 0) ? 0 : p;
      }

      final parsed = <CaptureEntry>[];
      var idx = 0;
      for (final raw in (log['entries'] as List).whereType<Map<String, dynamic>>()) {
        idx++;
        final req = raw['request'] is Map<String, dynamic>
            ? raw['request'] as Map<String, dynamic>
            : const <String, dynamic>{};
        final res = raw['response'] is Map<String, dynamic>
            ? raw['response'] as Map<String, dynamic>
            : const <String, dynamic>{};
        final content = res['content'] is Map<String, dynamic>
            ? res['content'] as Map<String, dynamic>
            : const <String, dynamic>{};
        final postData = req['postData'] is Map<String, dynamic>
            ? req['postData'] as Map<String, dynamic>
            : const <String, dynamic>{};

        final method = (req['method']?.toString() ?? 'GET').toUpperCase();
        final urlStr = req['url']?.toString() ?? '';
        final uri = Uri.tryParse(urlStr);
        final isTunnel = method == 'CONNECT' || raw['_tunnel'] == true;
        final scheme = (uri?.scheme == 'http' || uri?.scheme == 'https')
            ? uri!.scheme
            : (isTunnel ? 'https' : 'http');
        final host = uri?.host.isNotEmpty == true ? uri!.host : urlStr;
        final port = (uri != null && uri.hasPort) ? uri.port : (scheme == 'https' ? 443 : 80);
        final path = isTunnel
            ? 'HTTPS CONNECT 隧道'
            : (uri == null
                ? '/'
                : '${uri.path.isEmpty ? '/' : uri.path}${uri.hasQuery ? '?${uri.query}' : ''}');

        final reqHeaders = readHeaders(req['headers']);
        final resHeaders = readHeaders(res['headers']);
        final reqBody = postData['text']?.toString() ?? '';
        var resBody = content['text']?.toString() ?? '';
        if (resBody.length > 262144) {
          resBody = '${resBody.substring(0, 262144)}\n\n// [响应内容超过 256 KB，已截断]';
        }
        final tx = readInt(req['bodySize']) > 0 ? readInt(req['bodySize']) : utf8.encode(reqBody).length;
        final rxFromBody = readInt(res['bodySize']);
        final rxFromContent = readInt(content['size']);
        final rx = rxFromBody > 0 ? rxFromBody : rxFromContent;

        parsed.add(CaptureEntry(
          id: 'har_$idx',
          timestamp: DateTime.tryParse(raw['startedDateTime']?.toString() ?? '') ?? DateTime.now(),
          scheme: scheme,
          method: method,
          host: host,
          port: port,
          path: path,
          statusCode: readInt(res['status']),
          elapsedMs: readInt(raw['time']),
          txBytes: tx,
          rxBytes: rx,
          contentType: content['mimeType']?.toString() ?? resHeaders['content-type'] ?? '',
          requestHeaders: reqHeaders,
          requestBody: reqBody,
          responseHeaders: resHeaders,
          responseBody: resBody,
          isTunnel: isTunnel,
        ));
      }

      return analyzeEntries(parsed, sourceName: sourceName);
    } catch (e) {
      return HarAnalysis(
        sourceName: sourceName,
        totalRequests: 0,
        totalBytes: 0,
        avgMs: 0,
        errorCount: 0,
        byHost: const [],
        byStatus: const {},
        entries: const [],
        error: '解析 HAR 失败：$e',
      );
    }
  }
}

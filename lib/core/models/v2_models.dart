import 'package:flutter/foundation.dart';

import '../utils/secret_redactor.dart';

/// Models for NetPulse v2: API Debugger, Traffic Capture / HAR, and Active Connections.

enum ApiAuthType { none, bearer, apiKey, basic }

@immutable
class ApiKeyValue {
  const ApiKeyValue({
    required this.key,
    required this.value,
    this.enabled = true,
  });

  final String key;
  final String value;
  final bool enabled;

  ApiKeyValue copyWith({String? key, String? value, bool? enabled}) {
    return ApiKeyValue(
      key: key ?? this.key,
      value: value ?? this.value,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'value': value,
        'enabled': enabled,
      };

  factory ApiKeyValue.fromJson(Map<String, dynamic> m) => ApiKeyValue(
        key: m['key']?.toString() ?? '',
        value: m['value']?.toString() ?? '',
        enabled: m['enabled'] != false,
      );
}

@immutable
class ApiRequestItem {
  const ApiRequestItem({
    required this.id,
    required this.name,
    required this.method,
    required this.url,
    this.params = const [],
    this.headers = const [],
    this.body = '',
    this.bodyType = 'json', // none | json | text | form
    this.authType = ApiAuthType.none,
    this.authToken = '',
    this.authKeyName = 'X-API-Key',
    this.authUsername = '',
    this.authPassword = '',
    this.updatedAt,
  });

  final String id;
  final String name;
  final String method;
  final String url;
  final List<ApiKeyValue> params;
  final List<ApiKeyValue> headers;
  final String body;
  final String bodyType;
  final ApiAuthType authType;
  final String authToken;
  final String authKeyName;
  final String authUsername;
  final String authPassword;
  final DateTime? updatedAt;

  ApiRequestItem copyWith({
    String? id,
    String? name,
    String? method,
    String? url,
    List<ApiKeyValue>? params,
    List<ApiKeyValue>? headers,
    String? body,
    String? bodyType,
    ApiAuthType? authType,
    String? authToken,
    String? authKeyName,
    String? authUsername,
    String? authPassword,
    DateTime? updatedAt,
  }) {
    return ApiRequestItem(
      id: id ?? this.id,
      name: name ?? this.name,
      method: method ?? this.method,
      url: url ?? this.url,
      params: params ?? this.params,
      headers: headers ?? this.headers,
      body: body ?? this.body,
      bodyType: bodyType ?? this.bodyType,
      authType: authType ?? this.authType,
      authToken: authToken ?? this.authToken,
      authKeyName: authKeyName ?? this.authKeyName,
      authUsername: authUsername ?? this.authUsername,
      authPassword: authPassword ?? this.authPassword,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  /// Deeply strips all sensitive credentials (auth fields, URL userinfo/query secrets,
  /// Params secrets, sensitive headers, and JSON/form/text body secrets) for safe
  /// local persistence and secret-free sharing/export (v2.8.0).
  ApiRequestItem redacted() {
    return copyWith(
      url: SecretRedactor.redactUrl(url),
      params: SecretRedactor.redactQueryParams(params),
      headers: SecretRedactor.redactHeaders(headers),
      body: SecretRedactor.redactBody(body, bodyType: bodyType),
      authToken: '',
      authPassword: '',
      authUsername: authType == ApiAuthType.basic ? '' : authUsername,
    );
  }

  /// Returns true if this request currently holds any sensitive field that differs
  /// from its [redacted] form.
  bool get containsSensitiveData {
    if (authToken.isNotEmpty || authPassword.isNotEmpty) return true;
    final r = redacted();
    if (r.url != url || r.body != body) return true;
    for (var i = 0; i < params.length; i++) {
      if (params[i].value != r.params[i].value) return true;
    }
    for (var i = 0; i < headers.length; i++) {
      if (headers[i].value != r.headers[i].value) return true;
    }
    return false;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'method': method,
        'url': url,
        'params': params.map((e) => e.toJson()).toList(),
        'headers': headers.map((e) => e.toJson()).toList(),
        'body': body,
        'bodyType': bodyType,
        'authType': authType.name,
        'authToken': authToken,
        'authKeyName': authKeyName,
        'authUsername': authUsername,
        'authPassword': authPassword,
        if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
      };

  factory ApiRequestItem.fromJson(Map<String, dynamic> m) {
    final authRaw = m['authType']?.toString() ?? 'none';
    final auth = ApiAuthType.values.firstWhere(
      (e) => e.name == authRaw,
      orElse: () => ApiAuthType.none,
    );
    List<ApiKeyValue> parseKv(dynamic v) {
      if (v is! List) return const [];
      return v.whereType<Map<String, dynamic>>().map(ApiKeyValue.fromJson).toList();
    }

    return ApiRequestItem(
      id: m['id']?.toString() ?? 'req_${DateTime.now().microsecondsSinceEpoch}',
      name: m['name']?.toString() ?? '未命名请求',
      method: (m['method']?.toString() ?? 'GET').toUpperCase(),
      url: m['url']?.toString() ?? '',
      params: parseKv(m['params']),
      headers: parseKv(m['headers']),
      body: m['body']?.toString() ?? '',
      bodyType: m['bodyType']?.toString() ?? 'json',
      authType: auth,
      authToken: m['authToken']?.toString() ?? '',
      authKeyName: m['authKeyName']?.toString() ?? 'X-API-Key',
      authUsername: m['authUsername']?.toString() ?? '',
      authPassword: m['authPassword']?.toString() ?? '',
      updatedAt: DateTime.tryParse(m['updatedAt']?.toString() ?? ''),
    );
  }
}

const List<ApiRequestItem> kDefaultApiCollection = [
  ApiRequestItem(
    id: 'sample_icp',
    name: '查域名 ICP 备案',
    method: 'GET',
    url: 'https://uapis.cn/api/v1/network/icp',
    params: [ApiKeyValue(key: 'domain', value: 'baidu.com')],
    headers: [ApiKeyValue(key: 'Accept', value: 'application/json')],
    bodyType: 'none',
  ),
  ApiRequestItem(
    id: 'sample_github',
    name: 'GitHub 仓库信息',
    method: 'GET',
    url: 'https://api.github.com/repos/cnxin/netpulse',
    headers: [ApiKeyValue(key: 'Accept', value: 'application/vnd.github+json')],
    bodyType: 'none',
  ),
  ApiRequestItem(
    id: 'sample_post',
    name: 'POST JSON 测试',
    method: 'POST',
    url: 'https://httpbin.org/post',
    headers: [ApiKeyValue(key: 'Accept', value: 'application/json')],
    bodyType: 'json',
    body: '{\n  "client": "NetPulse",\n  "version": "2.0.0"\n}',
  ),
];

@immutable
class ApiResponseResult {
  const ApiResponseResult({
    required this.statusCode,
    required this.statusReason,
    required this.elapsedMs,
    required this.sizeBytes,
    required this.headers,
    required this.body,
    this.prettyBody,
    this.contentType = '',
    this.truncated = false,
    this.error,
  });

  final int statusCode;
  final String statusReason;
  final int elapsedMs;
  final int sizeBytes;
  final Map<String, String> headers;
  final String body;
  final String? prettyBody;
  final String contentType;
  final bool truncated;
  final String? error;

  bool get isOk => error == null && statusCode >= 200 && statusCode < 300;
  bool get isRedirect => error == null && statusCode >= 300 && statusCode < 400;
  bool get isError => error != null || statusCode >= 400;
}

@immutable
class CaptureEntry {
  const CaptureEntry({
    required this.id,
    required this.timestamp,
    required this.scheme,
    required this.method,
    required this.host,
    required this.port,
    required this.path,
    required this.statusCode,
    required this.elapsedMs,
    required this.txBytes,
    required this.rxBytes,
    this.contentType = '',
    this.requestHeaders = const {},
    this.requestBody = '',
    this.responseHeaders = const {},
    this.responseBody = '',
    this.isTunnel = false,
    this.note,
  });

  final String id;
  final DateTime timestamp;
  final String scheme; // http | https
  final String method; // GET | POST | CONNECT | ...
  final String host;
  final int port;
  final String path;
  final int statusCode;
  final int elapsedMs;
  final int txBytes;
  final int rxBytes;
  final String contentType;
  final Map<String, String> requestHeaders;
  final String requestBody;
  final Map<String, String> responseHeaders;
  final String responseBody;
  final bool isTunnel;
  final String? note;

  int get totalBytes => txBytes + rxBytes;

  String get displayMethod => isTunnel ? 'TUNNEL' : method;

  String get hostWithPort {
    final isDefault = (scheme == 'http' && port == 80) || (scheme == 'https' && port == 443);
    if (isDefault && !isTunnel) return host;
    return host.contains(':') && !host.startsWith('[') ? '[$host]:$port' : '$host:$port';
  }

  String get fullUrl => '$scheme://$hostWithPort${isTunnel ? '' : (path.startsWith('/') ? path : '/$path')}';

  CaptureEntry copyWith({
    int? statusCode,
    int? elapsedMs,
    int? txBytes,
    int? rxBytes,
    String? contentType,
    Map<String, String>? responseHeaders,
    String? responseBody,
    String? note,
  }) {
    return CaptureEntry(
      id: id,
      timestamp: timestamp,
      scheme: scheme,
      method: method,
      host: host,
      port: port,
      path: path,
      statusCode: statusCode ?? this.statusCode,
      elapsedMs: elapsedMs ?? this.elapsedMs,
      txBytes: txBytes ?? this.txBytes,
      rxBytes: rxBytes ?? this.rxBytes,
      contentType: contentType ?? this.contentType,
      requestHeaders: requestHeaders,
      requestBody: requestBody,
      responseHeaders: responseHeaders ?? this.responseHeaders,
      responseBody: responseBody ?? this.responseBody,
      isTunnel: isTunnel,
      note: note ?? this.note,
    );
  }
}

@immutable
class HarHostStat {
  const HarHostStat({
    required this.host,
    required this.count,
    required this.totalBytes,
    required this.avgMs,
    required this.percent,
  });

  final String host;
  final int count;
  final int totalBytes;
  final int avgMs;
  final double percent;
}

@immutable
class HarAnalysis {
  const HarAnalysis({
    required this.sourceName,
    required this.totalRequests,
    required this.totalBytes,
    required this.avgMs,
    required this.errorCount,
    required this.byHost,
    required this.byStatus,
    required this.entries,
    this.error,
  });

  final String sourceName;
  final int totalRequests;
  final int totalBytes;
  final int avgMs;
  final int errorCount;
  final List<HarHostStat> byHost;
  final Map<String, int> byStatus;
  final List<CaptureEntry> entries;
  final String? error;
}

@immutable
class ActiveConnection {
  const ActiveConnection({
    required this.protocol,
    required this.localAddress,
    required this.remoteAddress,
    required this.state,
    required this.pid,
    required this.processName,
  });

  final String protocol; // TCP | UDP
  final String localAddress;
  final String remoteAddress;
  final String state; // ESTABLISHED | TIME_WAIT | CLOSE_WAIT | LISTEN | ...
  final String pid;
  final String processName;
}

import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/network_models.dart';
import '../utils/address_converter.dart';
import '../utils/formatters.dart';
import '../utils/text_encoding.dart';

/// Compliant ICP filing lookup service.
///
/// Does NOT scrape MIIT or bypass CAPTCHAs:
/// - By default queries the publicly documented, keyless OpenAPI endpoint
///   provided by UApiPro (`https://uapis.cn/api/v1/network/icp?domain={domain}`).
/// - When the user configures a custom URL template in Settings, queries that
///   authorized endpoint instead (credentials are never sent to the public API).
/// - Also generates direct-URL web lookup links for manual verification
///   (including the official MIIT portal `https://beian.miit.gov.cn/`).
class IcpService {
  static const String officialPortalUrl = 'https://beian.miit.gov.cn/';
  static const String defaultPublicApiUrl = 'https://uapis.cn/api/v1/network/icp?domain={domain}';
  static const String defaultPublicApiName = 'UApiPro (uapis.cn)';

  static String normalizeInput(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final isDomainLike = trimmed.contains('.') && !trimmed.contains('备');
    return isDomainLike ? AddressConverter.normalizeDomain(trimmed, stripWww: true) : trimmed;
  }

  static List<({String label, String url, bool needsCopy})> publicLookupLinks(String rawQuery) {
    final firstLine = rawQuery.split(RegExp(r'[\r\n,，]+')).first.trim();
    final clean = normalizeInput(firstLine);
    final encoded = Uri.encodeComponent(clean);
    if (clean.isEmpty) {
      return const [
        (label: '工信部官网', url: officialPortalUrl, needsCopy: false),
        (label: '站长之家', url: 'https://icp.chinaz.com/', needsCopy: false),
        (label: 'BeianX', url: 'https://www.beianx.cn/', needsCopy: false),
        (label: '爱站备案', url: 'https://icp.aizhan.com/', needsCopy: false),
      ];
    }
    return [
      (label: '工信部官网', url: officialPortalUrl, needsCopy: true),
      (label: '站长之家', url: 'https://icp.chinaz.com/$encoded', needsCopy: false),
      (label: 'BeianX', url: 'https://www.beianx.cn/search/$encoded', needsCopy: false),
      (label: '爱站备案', url: 'https://icp.aizhan.com/$encoded/', needsCopy: false),
    ];
  }

  static Future<IcpRecord> lookup({
    required String rawQuery,
    String apiUrlTemplate = '',
    String apiKey = '',
    String authHeader = '',
  }) async {
    final now = DateTime.now();
    final trimmed = rawQuery.trim();
    final isDomainLike = trimmed.contains('.') && !trimmed.contains('备');
    final normalized = normalizeInput(trimmed);
    if (normalized.isEmpty) {
      return IcpRecord(query: rawQuery, domain: '', found: false, error: '请输入域名', queriedAt: now);
    }

    final usingDefault = apiUrlTemplate.trim().isEmpty;
    if (usingDefault && !isDomainLike) {
      return IcpRecord(
        query: rawQuery,
        domain: normalized,
        found: false,
        error: '默认公开接口仅支持按域名查询；查主办单位或备案号请点「工信部官网」或配置自定义 API',
        queriedAt: now,
      );
    }

    try {
      final template = usingDefault ? defaultPublicApiUrl : apiUrlTemplate.trim();
      final resolvedUrl = template
          .replaceAll('{domain}', Uri.encodeQueryComponent(normalized))
          .replaceAll('{query}', Uri.encodeQueryComponent(normalized))
          .replaceAll('{key}', usingDefault ? '' : Uri.encodeQueryComponent(apiKey));
      final uri = Uri.parse(resolvedUrl);
      final headers = <String, String>{
        'Accept': 'application/json',
        'User-Agent': 'NetPulse/2.0',
        if (!usingDefault && authHeader.trim().isNotEmpty) 'Authorization': authHeader.trim(),
      };
      final res = await http.get(uri, headers: headers).timeout(const Duration(seconds: 10));
      final rawBody = TextEncodingUtils.decodeHttpBody(
        res.bodyBytes,
        contentType: res.headers['content-type'],
      );
      return parseHttpResponse(
        statusCode: res.statusCode,
        rawBody: rawBody,
        rawQuery: rawQuery,
        normalized: normalized,
        now: now,
        usingDefault: usingDefault,
      );
    } catch (e) {
      return IcpRecord(
        query: rawQuery,
        domain: normalized,
        found: false,
        error: usingDefault ? '公开接口请求失败，请检查网络或点下方网页直达（$e）' : '请求或解析失败：$e',
        queriedAt: now,
      );
    }
  }

  /// Parses an HTTP status code + JSON payload into an [IcpRecord].
  static IcpRecord parseHttpResponse({
    required int statusCode,
    required String rawBody,
    required String rawQuery,
    required String normalized,
    required DateTime now,
    bool usingDefault = false,
  }) {
    if (statusCode == 404) {
      return IcpRecord(
        query: rawQuery,
        domain: normalized,
        found: false,
        error: '未查询到该域名的 ICP 备案记录',
        queriedAt: now,
      );
    }
    if (statusCode == 400) {
      return IcpRecord(
        query: rawQuery,
        domain: normalized,
        found: false,
        error: '域名格式无效，请检查后重试',
        queriedAt: now,
      );
    }
    if (statusCode == 429) {
      return IcpRecord(
        query: rawQuery,
        domain: normalized,
        found: false,
        error: usingDefault ? '公开免费接口请求过于频繁，请稍后再试或使用下方网页直达' : '接口请求过于频繁 (HTTP 429)',
        queriedAt: now,
      );
    }
    if (statusCode == 502 || statusCode == 503 || statusCode == 504) {
      return IcpRecord(
        query: rawQuery,
        domain: normalized,
        found: false,
        error: usingDefault
            ? '公开免费接口临时维护或繁忙，请点击下方网页直达或在设置页配置自定义 API'
            : '接口服务暂不可用 (HTTP $statusCode)',
        queriedAt: now,
      );
    }
    if (statusCode != 200) {
      return IcpRecord(
        query: rawQuery,
        domain: normalized,
        found: false,
        error: '接口返回 HTTP $statusCode',
        queriedAt: now,
      );
    }

    try {
      final body = jsonDecode(rawBody);
      return _parseFlexibleResponse(rawQuery, normalized, body, now);
    } catch (_) {
      return IcpRecord(
        query: rawQuery,
        domain: normalized,
        found: false,
        error: '接口返回内容不是有效 JSON',
        queriedAt: now,
      );
    }
  }

  /// Auto-adapts common JSON shapes returned by ICP APIs.
  static IcpRecord _parseFlexibleResponse(
    String rawQuery,
    String normalized,
    dynamic body,
    DateTime now,
  ) {
    if (body is! Map<String, dynamic>) {
      return IcpRecord(query: rawQuery, domain: normalized, found: false, error: '响应不是 JSON 对象', queriedAt: now);
    }

    Map<String, dynamic> node = body;
    for (final key in ['params', 'data', 'result']) {
      final child = node[key];
      if (child is Map<String, dynamic>) {
        node = child;
        break;
      } else if (child is List && child.isNotEmpty && child.first is Map<String, dynamic>) {
        node = child.first as Map<String, dynamic>;
        break;
      }
    }
    if (node['list'] is List &&
        (node['list'] as List).isNotEmpty &&
        (node['list'] as List).first is Map<String, dynamic>) {
      node = (node['list'] as List).first as Map<String, dynamic>;
    }

    String? pick(List<String> keys) {
      for (final k in keys) {
        final v = node[k];
        if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
      }
      return null;
    }

    final serviceLicence = pick(['serviceLicence', 'icp', 'site_license', 'licence', 'license', 'siteLicense']);
    final mainLicence = pick(['mainLicence', 'main_licence', 'mainLicense', 'subject_license']);
    final unitName = pick(['unitName', 'unit_name', 'organizer', 'company', 'name']);
    final natureName = pick(['natureName', 'nature', 'type', 'unitType']);
    final serviceName = pick(['serviceName', 'siteName', 'site_name', 'title', 'webName']);
    final domain = pick(['domain', 'host']) ?? normalized;
    final updateTime = pick(['updateRecordTime', 'audit_time', 'updateTime', 'verifyTime', 'time']);
    final limitAccess = pick(['limitAccess', 'limit_access', 'status']);

    final found = (serviceLicence != null || mainLicence != null || unitName != null);
    final apiMsg = body['msg']?.toString() ?? body['message']?.toString();
    return IcpRecord(
      query: rawQuery,
      domain: domain,
      found: found,
      unitName: unitName,
      natureName: natureName,
      mainLicence: mainLicence,
      serviceLicence: serviceLicence,
      serviceName: serviceName,
      updateTime: updateTime,
      limitAccess: limitAccess,
      error: found ? null : (apiMsg ?? '未查询到备案记录'),
      queriedAt: now,
    );
  }

  static String toCsv(List<IcpRecord> records) {
    final buf = StringBuffer()
      ..writeln('域名,是否备案,备案号,主体备案号,主办单位,单位性质,网站/服务名称,审核日期,查询时间,说明');
    for (final r in records) {
      buf.writeln([
        r.domain,
        r.found ? '已备案' : '未查到',
        r.serviceLicence ?? '',
        r.mainLicence ?? '',
        r.unitName ?? '',
        r.natureName ?? '',
        r.serviceName ?? '',
        r.updateTime ?? '',
        formatDateTime(r.queriedAt),
        r.error ?? '',
      ].map(csvEscape).join(','));
    }
    return buf.toString();
  }
}

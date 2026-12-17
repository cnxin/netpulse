import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/network_models.dart';
import '../utils/address_converter.dart';
import '../utils/formatters.dart';

/// Compliant ICP filing lookup service.
/// Does NOT scrape MIIT or bypass CAPTCHAs: queries user-configured
/// authorized third-party APIs / custom endpoints and supports direct
/// handoff to the official MIIT portal (`https://beian.miit.gov.cn/`).
class IcpService {
  static const String officialPortalUrl = 'https://beian.miit.gov.cn/';

  static Future<IcpRecord> lookup({
    required String rawQuery,
    required String apiUrlTemplate,
    String apiKey = '',
    String authHeader = '',
  }) async {
    final now = DateTime.now();
    final isDomainLike = rawQuery.contains('.') && !rawQuery.contains('备');
    final normalized = isDomainLike
        ? AddressConverter.normalizeDomain(rawQuery, stripWww: true)
        : rawQuery.trim();
    if (normalized.isEmpty) {
      return IcpRecord(query: rawQuery, domain: '', found: false, error: '请输入域名、主体或备案号', queriedAt: now);
    }
    if (apiUrlTemplate.trim().isEmpty) {
      return IcpRecord(
        query: rawQuery,
        domain: normalized,
        found: false,
        error: '尚未配置备案查询 API（请在下方或设置页填写合法接口模板，或点击「官网核验」）',
        queriedAt: now,
      );
    }

    try {
      final resolvedUrl = apiUrlTemplate
          .replaceAll('{domain}', Uri.encodeQueryComponent(normalized))
          .replaceAll('{query}', Uri.encodeQueryComponent(normalized))
          .replaceAll('{key}', Uri.encodeQueryComponent(apiKey));
      final uri = Uri.parse(resolvedUrl);
      final headers = <String, String>{
        'Accept': 'application/json',
        if (authHeader.trim().isNotEmpty) 'Authorization': authHeader.trim(),
      };
      final res = await http.get(uri, headers: headers).timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) {
        return IcpRecord(
          query: rawQuery,
          domain: normalized,
          found: false,
          error: '接口返回 HTTP ${res.statusCode}',
          queriedAt: now,
        );
      }
      final body = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
      return _parseFlexibleResponse(rawQuery, normalized, body, now);
    } catch (e) {
      return IcpRecord(
        query: rawQuery,
        domain: normalized,
        found: false,
        error: '请求或解析失败：$e',
        queriedAt: now,
      );
    }
  }

  /// Auto-adapts common JSON shapes returned by third-party Chinese ICP APIs.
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
    if (node['list'] is List && (node['list'] as List).isNotEmpty && (node['list'] as List).first is Map<String, dynamic>) {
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

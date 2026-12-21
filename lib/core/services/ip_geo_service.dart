import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../models/network_models.dart';
import '../utils/address_converter.dart';
import '../utils/subnet_math.dart';
import '../utils/text_encoding.dart';

class IpGeoService {
  static Future<IpGeoResult> lookupOne(String raw) async {
    final query = raw.trim();
    if (query.isEmpty) {
      return const IpGeoResult(query: '', ip: '', error: '请输入 IP 或域名');
    }
    var target = AddressConverter.parseHostPort(query).host;
    if (SubnetMath.parseIpv4(target) == null && SubnetMath.parseIpv6(target) == null) {
      try {
        final addrs = await InternetAddress.lookup(target)
            .timeout(const Duration(seconds: 3));
        if (addrs.isEmpty) {
          return IpGeoResult(query: query, ip: '', error: '域名解析为空');
        }
        target = addrs.first.address;
      } catch (_) {
        return IpGeoResult(query: query, ip: '', error: '域名解析失败');
      }
    }

    try {
      final res = await http
          .get(Uri.parse('https://ipwho.is/${Uri.encodeComponent(target)}?lang=zh-CN'))
          .timeout(const Duration(seconds: 5));
      if (res.statusCode == 200) {
        final rawBody = TextEncodingUtils.decodeHttpBody(
          res.bodyBytes,
          contentType: res.headers['content-type'],
        );
        final m = jsonDecode(rawBody) as Map<String, dynamic>;
        if (m['success'] == true) {
          final conn = m['connection'] as Map<String, dynamic>?;
          final tz = m['timezone'] as Map<String, dynamic>?;
          return IpGeoResult(
            query: query,
            ip: m['ip']?.toString() ?? target,
            country: m['country']?.toString(),
            region: m['region']?.toString(),
            city: m['city']?.toString(),
            isp: conn?['isp']?.toString(),
            org: conn?['org']?.toString(),
            asn: conn?['asn'] != null ? 'AS${conn!['asn']}' : null,
            timezone: tz?['id']?.toString(),
            source: 'ipwho.is',
          );
        }
        return IpGeoResult(
          query: query,
          ip: target,
          error: m['message']?.toString() ?? '未查到归属地（可能是私网地址）',
        );
      }
    } catch (_) {}

    // Fallback: freeipapi.com
    try {
      final res = await http
          .get(Uri.parse('https://freeipapi.com/api/json/${Uri.encodeComponent(target)}'))
          .timeout(const Duration(seconds: 5));
      if (res.statusCode == 200) {
        final rawBody = TextEncodingUtils.decodeHttpBody(
          res.bodyBytes,
          contentType: res.headers['content-type'],
        );
        final m = jsonDecode(rawBody) as Map<String, dynamic>;
        return IpGeoResult(
          query: query,
          ip: m['ipAddress']?.toString() ?? target,
          country: m['countryName']?.toString(),
          region: m['regionName']?.toString(),
          city: m['cityName']?.toString(),
          source: 'freeipapi.com',
        );
      }
    } catch (_) {}

    return IpGeoResult(query: query, ip: target, error: '归属地服务暂不可达');
  }

  static Future<List<IpGeoResult>> lookupBatch(List<String> inputs) async {
    final cleaned = inputs
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .take(50)
        .toList();
    final results = <IpGeoResult>[];
    for (var i = 0; i < cleaned.length; i += 4) {
      final chunk = cleaned.sublist(i, (i + 4).clamp(0, cleaned.length));
      results.addAll(await Future.wait(chunk.map(lookupOne)));
    }
    return results;
  }
}

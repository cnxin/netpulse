import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../models/network_models.dart';
import '../utils/address_converter.dart';

class DnsService {
  static const List<String> recordTypes = [
    'A', 'AAAA', 'CNAME', 'MX', 'TXT', 'NS', 'SOA', 'SRV', 'CAA', 'PTR',
  ];

  static const Map<int, String> _typeIdNames = {
    1: 'A', 2: 'NS', 5: 'CNAME', 6: 'SOA', 12: 'PTR',
    15: 'MX', 16: 'TXT', 28: 'AAAA', 33: 'SRV', 257: 'CAA',
  };

  static const List<({String name, String endpoint})> defaultResolvers = [
    (name: '阿里 DoH', endpoint: 'https://dns.alidns.com/resolve'),
    (name: '腾讯 DoH', endpoint: 'https://doh.pub/resolve'),
    (name: 'Cloudflare DoH', endpoint: 'https://cloudflare-dns.com/dns-query'),
    (name: 'Google DoH', endpoint: 'https://dns.google/resolve'),
  ];

  static Future<List<DnsResolverResult>> queryAll({
    required String rawHost,
    required String recordType,
  }) async {
    final host = AddressConverter.parseHostPort(rawHost).host.trim();
    if (host.isEmpty) return const [];
    final futures = <Future<DnsResolverResult>>[
      if (recordType == 'A' || recordType == 'AAAA') _querySystem(host, recordType),
      for (final r in defaultResolvers) _queryDoh(r.name, r.endpoint, host, recordType),
    ];
    return Future.wait(futures);
  }

  static Future<DnsResolverResult> _querySystem(String host, String recordType) async {
    final sw = Stopwatch()..start();
    try {
      final type = recordType == 'AAAA' ? InternetAddressType.IPv6 : InternetAddressType.IPv4;
      final addrs = await InternetAddress.lookup(host, type: type)
          .timeout(const Duration(seconds: 3));
      sw.stop();
      return DnsResolverResult(
        resolverName: '系统默认 DNS',
        endpoint: 'OS Resolver',
        elapsedMs: sw.elapsedMilliseconds,
        answers: addrs
            .map((a) => DnsAnswer(name: host, type: recordType, ttl: 0, data: a.address))
            .toList(),
      );
    } catch (e) {
      sw.stop();
      return DnsResolverResult(
        resolverName: '系统默认 DNS',
        endpoint: 'OS Resolver',
        elapsedMs: sw.elapsedMilliseconds,
        answers: const [],
        error: '解析失败或无记录',
      );
    }
  }

  static Future<DnsResolverResult> _queryDoh(
    String name,
    String endpoint,
    String host,
    String recordType,
  ) async {
    final sw = Stopwatch()..start();
    try {
      final uri = Uri.parse(endpoint).replace(queryParameters: {
        'name': host,
        'type': recordType,
      });
      final res = await http.get(uri, headers: {
        'Accept': 'application/dns-json',
      }).timeout(const Duration(seconds: 4));
      sw.stop();
      if (res.statusCode != 200) {
        return DnsResolverResult(
          resolverName: name,
          endpoint: endpoint,
          elapsedMs: sw.elapsedMilliseconds,
          answers: const [],
          error: 'HTTP ${res.statusCode}',
        );
      }
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final status = body['Status'] as int?;
      final rawAnswers = (body['Answer'] as List<dynamic>?) ?? const [];
      final answers = rawAnswers.whereType<Map<String, dynamic>>().map((a) {
        final tVal = a['type'];
        final tName = tVal is int ? (_typeIdNames[tVal] ?? 'TYPE$tVal') : '$tVal';
        return DnsAnswer(
          name: a['name']?.toString() ?? host,
          type: tName,
          ttl: (a['TTL'] is int) ? a['TTL'] as int : int.tryParse('${a['TTL']}') ?? 0,
          data: a['data']?.toString() ?? '',
        );
      }).toList();
      return DnsResolverResult(
        resolverName: name,
        endpoint: endpoint,
        elapsedMs: sw.elapsedMilliseconds,
        answers: answers,
        statusCode: status,
        error: status != null && status != 0 ? _rcodeLabel(status) : null,
      );
    } catch (e) {
      sw.stop();
      return DnsResolverResult(
        resolverName: name,
        endpoint: endpoint,
        elapsedMs: sw.elapsedMilliseconds,
        answers: const [],
        error: '超时或无法连接',
      );
    }
  }

  static String _rcodeLabel(int code) => switch (code) {
        1 => 'FORMERR (格式错误)',
        2 => 'SERVFAIL (服务端失败)',
        3 => 'NXDOMAIN (域名不存在)',
        5 => 'REFUSED (拒绝查询)',
        _ => 'RCODE $code',
      };
}

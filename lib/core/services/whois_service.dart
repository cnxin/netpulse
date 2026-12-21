import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../models/network_models.dart';
import '../utils/address_converter.dart';
import '../utils/subnet_math.dart';
import '../utils/text_encoding.dart';

class WhoisService {
  static Future<WhoisResult> query(String raw) async {
    final clean = AddressConverter.normalizeDomain(raw, stripWww: true);
    if (clean.isEmpty) {
      return const WhoisResult(query: '', source: '', raw: '', error: '请输入域名或 IP 地址');
    }
    final isIp = SubnetMath.parseIpv4(clean) != null || SubnetMath.parseIpv6(clean) != null;

    // 1. Prefer structured RDAP via rdap.org bootstrap
    try {
      final path = isIp ? 'ip/$clean' : 'domain/$clean';
      final res = await http.get(
        Uri.parse('https://rdap.org/$path'),
        headers: {'Accept': 'application/rdap+json, application/json'},
      ).timeout(const Duration(seconds: 7));
      if (res.statusCode == 200) {
        final rawBody = TextEncodingUtils.decodeHttpBody(
          res.bodyBytes,
          contentType: res.headers['content-type'],
        );
        final data = jsonDecode(rawBody) as Map<String, dynamic>;
        return _parseRdap(clean, data);
      }
    } catch (_) {}

    // 2. Fallback to raw WHOIS over TCP 43
    try {
      final server = isIp ? 'whois.arin.net' : _whoisServerFor(clean);
      final rawText = await _rawWhois(server, clean);
      return _parseRawWhois(clean, server, rawText);
    } catch (e) {
      return WhoisResult(
        query: clean,
        source: 'RDAP / WHOIS',
        raw: '',
        error: '查询失败（请检查网络或尝试输入主域名）：$e',
      );
    }
  }

  static WhoisResult _parseRdap(String query, Map<String, dynamic> data) {
    String? created;
    String? updated;
    String? expiry;
    for (final ev in (data['events'] as List<dynamic>? ?? const [])) {
      if (ev is! Map<String, dynamic>) continue;
      final action = ev['eventAction']?.toString().toLowerCase() ?? '';
      final date = ev['eventDate']?.toString();
      if (action == 'registration') created ??= date;
      if (action == 'last changed' || action == 'last update of rdap database') {
        updated ??= date;
      }
      if (action == 'expiration') expiry ??= date;
    }

    String? registrar;
    for (final ent in (data['entities'] as List<dynamic>? ?? const [])) {
      if (ent is! Map<String, dynamic>) continue;
      final roles = (ent['roles'] as List<dynamic>? ?? const []).map((e) => e.toString()).toList();
      if (roles.contains('registrar')) {
        registrar = _vcardFn(ent['vcardArray']);
        if (registrar != null) break;
      }
    }
    registrar ??= data['name']?.toString();

    final ns = (data['nameservers'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map((n) => n['ldhName']?.toString() ?? '')
        .where((s) => s.isNotEmpty)
        .toList();

    final statuses = (data['status'] as List<dynamic>? ?? const [])
        .map((s) => s.toString())
        .toList();

    return WhoisResult(
      query: query,
      source: 'RDAP (rdap.org)',
      raw: const JsonEncoder.withIndent('  ').convert(data),
      registrar: registrar,
      createdDate: _shortDate(created),
      updatedDate: _shortDate(updated),
      expiryDate: _shortDate(expiry),
      nameservers: ns,
      statuses: statuses,
    );
  }

  static String? _vcardFn(dynamic vcard) {
    if (vcard is! List || vcard.length < 2 || vcard[1] is! List) return null;
    for (final item in vcard[1] as List) {
      if (item is List && item.length >= 4 && item[0] == 'fn') {
        return item[3]?.toString();
      }
    }
    return null;
  }

  static String _whoisServerFor(String domain) {
    final tld = domain.split('.').last.toLowerCase();
    return switch (tld) {
      'com' || 'net' => 'whois.verisign-grs.com',
      'org' => 'whois.pir.org',
      'cn' => 'whois.cnnic.cn',
      'io' => 'whois.nic.io',
      'dev' || 'app' => 'whois.nic.google',
      'me' => 'whois.nic.me',
      'cc' => 'ccwhois.verisign-grs.com',
      'xyz' => 'whois.nic.xyz',
      'top' => 'whois.nic.top',
      _ => 'whois.iana.org',
    };
  }

  static Future<String> _rawWhois(String server, String query) async {
    final sock = await Socket.connect(server, 43, timeout: const Duration(seconds: 6));
    try {
      sock.write('$query\r\n');
      final chunks = <int>[];
      await for (final data in sock.timeout(const Duration(seconds: 6))) {
        chunks.addAll(data);
        if (chunks.length > 128 * 1024) break;
      }
      return TextEncodingUtils.decodeNetworkText(chunks);
    } finally {
      sock.destroy();
    }
  }

  static WhoisResult _parseRawWhois(String query, String server, String raw) {
    String? pick(List<String> keys) {
      for (final k in keys) {
        final m = RegExp('^\\s*${RegExp.escape(k)}\\s*:\\s*(.+)\$',
                caseSensitive: false, multiLine: true)
            .firstMatch(raw);
        if (m != null) return m.group(1)!.trim();
      }
      return null;
    }

    final ns = RegExp(r'^\s*Name Server\s*:\s*(\S+)', caseSensitive: false, multiLine: true)
        .allMatches(raw)
        .map((m) => m.group(1)!.toLowerCase())
        .toSet()
        .toList();

    final statuses = RegExp(r'^\s*(?:Domain )?Status\s*:\s*(\S+)', caseSensitive: false, multiLine: true)
        .allMatches(raw)
        .map((m) => m.group(1)!)
        .toSet()
        .toList();

    return WhoisResult(
      query: query,
      source: 'WHOIS ($server)',
      raw: raw.trim(),
      registrar: pick(['Registrar', 'Sponsoring Registrar', 'OrgName']),
      createdDate: _shortDate(pick(['Creation Date', 'Registration Time', 'Created'])),
      updatedDate: _shortDate(pick(['Updated Date', 'Last Modified'])),
      expiryDate: _shortDate(pick(['Registry Expiry Date', 'Expiration Time', 'Expiry Date'])),
      nameservers: ns,
      statuses: statuses,
    );
  }

  static String? _shortDate(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    return raw.length > 19 ? raw.substring(0, 19).replaceFirst('T', ' ') : raw;
  }
}

import 'package:flutter/foundation.dart';

import '../data/oui_database.dart';
import 'subnet_math.dart';

@immutable
class ParsedTarget {
  const ParsedTarget({required this.host, this.port});
  final String host;
  final int? port;
}

@immutable
class IpConversionResult {
  const IpConversionResult({
    required this.dotted,
    required this.uint32,
    required this.hex,
    required this.binary,
    required this.ipv4MappedIpv6,
    required this.type,
  });

  final String dotted;
  final int uint32;
  final String hex;
  final String binary;
  final String ipv4MappedIpv6;
  final String type;
}

@immutable
class MacConversionResult {
  const MacConversionResult({
    required this.colonUpper,
    required this.colonLower,
    required this.hyphenUpper,
    required this.huaweiLower,
    required this.ciscoLower,
    required this.bareUpper,
    required this.isLocalAdmin,
    required this.isMulticast,
    required this.vendor,
  });

  final String colonUpper;
  final String colonLower;
  final String hyphenUpper;
  final String huaweiLower;
  final String ciscoLower;
  final String bareUpper;
  final bool isLocalAdmin;
  final bool isMulticast;
  final String vendor;
}

enum InputIntent { empty, cidr, ipv4, ipv6, mac, port, domain, url, keyword }

class AddressConverter {
  /// Parses URLs, `[IPv6]:port`, `host:port`, or bare hosts.
  static ParsedTarget parseHostPort(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return const ParsedTarget(host: '');
    final uri = Uri.tryParse(s);
    if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
      final p = uri.hasPort
          ? uri.port
          : (uri.scheme == 'https' ? 443 : (uri.scheme == 'http' ? 80 : null));
      return ParsedTarget(host: uri.host, port: p);
    }
    s = s.split('/').first.trim();
    final bracket = RegExp(r'^\[([^\]]+)\](?::(\d+))?$').firstMatch(s);
    if (bracket != null) {
      return ParsedTarget(
        host: bracket.group(1)!,
        port: int.tryParse(bracket.group(2) ?? ''),
      );
    }
    final colons = ':'.allMatches(s).length;
    if (colons == 1) {
      final parts = s.split(':');
      final p = int.tryParse(parts[1]);
      if (p != null && p >= 1 && p <= 65535) {
        return ParsedTarget(host: parts[0], port: p);
      }
    }
    return ParsedTarget(host: s);
  }

  /// Extracts a clean lowercase hostname / root domain candidate for ICP/WHOIS.
  static String normalizeDomain(String raw, {bool stripWww = true}) {
    var s = parseHostPort(raw).host.trim().toLowerCase();
    s = s.replaceAll(RegExp(r'\.+$'), '');
    if (stripWww && s.startsWith('www.')) {
      s = s.substring(4);
    }
    return s;
  }

  /// Strict validation before passing user input as an argument to system commands.
  static bool isSafeHostArg(String host) {
    final s = host.trim();
    if (s.isEmpty || s.length > 255 || s.startsWith('-')) return false;
    return RegExp(r'^[a-zA-Z0-9._:%-]+$').hasMatch(s);
  }

  static IpConversionResult? convertIpv4(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    int? val = SubnetMath.parseIpv4(s);
    if (val == null && s.toLowerCase().startsWith('0x')) {
      final v = int.tryParse(s.substring(2), radix: 16);
      if (v != null && v >= 0 && v <= 0xFFFFFFFF) val = v;
    }
    if (val == null && RegExp(r'^\d+$').hasMatch(s)) {
      final v = int.tryParse(s);
      if (v != null && v >= 0 && v <= 0xFFFFFFFF) val = v;
    }
    if (val == null) {
      final cleanBin = s.replaceAll('.', '').replaceAll(' ', '');
      if (cleanBin.length == 32 && RegExp(r'^[01]+$').hasMatch(cleanBin)) {
        val = int.tryParse(cleanBin, radix: 2);
      }
    }
    if (val == null) return null;
    final dotted = SubnetMath.intToIpv4(val);
    final hex8 = val.toRadixString(16).padLeft(8, '0');
    return IpConversionResult(
      dotted: dotted,
      uint32: val,
      hex: '0x${hex8.toUpperCase()}',
      binary: SubnetMath.toBinary32(val),
      ipv4MappedIpv6: '::ffff:$dotted',
      type: SubnetMath.classifyIpv4(val),
    );
  }

  static MacConversionResult? convertMac(String raw) {
    final hex = raw.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
    if (hex.length != 12) return null;
    final up = hex.toUpperCase();
    final lo = hex.toLowerCase();
    final pairsUp = List.generate(6, (i) => up.substring(i * 2, i * 2 + 2));
    final pairsLo = List.generate(6, (i) => lo.substring(i * 2, i * 2 + 2));
    final firstByte = int.parse(pairsUp[0], radix: 16);
    final colonUpper = pairsUp.join(':');
    return MacConversionResult(
      colonUpper: colonUpper,
      colonLower: pairsLo.join(':'),
      hyphenUpper: pairsUp.join('-'),
      huaweiLower: '${lo.substring(0, 4)}-${lo.substring(4, 8)}-${lo.substring(8, 12)}',
      ciscoLower: '${lo.substring(0, 4)}.${lo.substring(4, 8)}.${lo.substring(8, 12)}',
      bareUpper: up,
      isLocalAdmin: (firstByte & 0x02) != 0,
      isMulticast: (firstByte & 0x01) != 0,
      vendor: lookupOuiVendor(colonUpper) ?? '未知厂商',
    );
  }

  /// Parses port specifications like `22,80,443,8000-8010`.
  static List<int> parsePortList(String raw, {int maxCount = 2000}) {
    final out = <int>{};
    for (final token in raw.split(RegExp(r'[,，\s]+'))) {
      final t = token.trim();
      if (t.isEmpty) continue;
      if (t.contains('-')) {
        final parts = t.split('-');
        if (parts.length != 2) continue;
        final a = int.tryParse(parts[0].trim());
        final b = int.tryParse(parts[1].trim());
        if (a == null || b == null) continue;
        final start = (a < b ? a : b).clamp(1, 65535);
        final end = (a < b ? b : a).clamp(1, 65535);
        for (var p = start; p <= end && out.length < maxCount; p++) {
          out.add(p);
        }
      } else {
        final p = int.tryParse(t);
        if (p != null && p >= 1 && p <= 65535 && out.length < maxCount) {
          out.add(p);
        }
      }
    }
    final list = out.toList()..sort();
    return list;
  }

  /// Classifies free-form text entered into the `Ctrl/Cmd + K` command palette.
  static InputIntent classifyIntent(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return InputIntent.empty;
    if (s.startsWith('http://') || s.startsWith('https://')) return InputIntent.url;
    if (s.contains('/') && SubnetMath.calculateIpv4(s) != null) return InputIntent.cidr;
    if (SubnetMath.parseIpv4(s) != null) return InputIntent.ipv4;
    if (s.contains(':') && !s.contains('.') && convertMac(s) != null) return InputIntent.mac;
    if (s.contains('-') && convertMac(s) != null) return InputIntent.mac;
    if (RegExp(r'^[0-9a-fA-F]{4}\.[0-9a-fA-F]{4}\.[0-9a-fA-F]{4}$').hasMatch(s)) {
      return InputIntent.mac;
    }
    if (SubnetMath.parseIpv6(s) != null) return InputIntent.ipv6;
    final p = int.tryParse(s);
    if (p != null && p >= 1 && p <= 65535) return InputIntent.port;
    if (RegExp(r'^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$').hasMatch(s)) {
      return InputIntent.domain;
    }
    return InputIntent.keyword;
  }

  static String? normalizeMac(String raw) => convertMac(raw)?.colonUpper;
}

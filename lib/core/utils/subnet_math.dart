import 'package:flutter/foundation.dart';

/// Pure-Dart IPv4 & IPv6 subnet mathematics:
/// - CIDR / dotted mask / wildcard mask / binary layout
/// - VLSM subnet splitting
/// - CIDR summarization (supernetting) & containment check
/// - IPv6 expand / compress / prefix calculation / EUI-64

@immutable
class Ipv4SubnetInfo {
  const Ipv4SubnetInfo({
    required this.inputIp,
    required this.prefix,
    required this.network,
    required this.broadcast,
    required this.mask,
    required this.wildcard,
    required this.firstHost,
    required this.lastHost,
    required this.totalAddresses,
    required this.usableHosts,
    required this.ipType,
    required this.ipBinary,
    required this.maskBinary,
    required this.networkInt,
    required this.broadcastInt,
  });

  final String inputIp;
  final int prefix;
  final String network;
  final String broadcast;
  final String mask;
  final String wildcard;
  final String firstHost;
  final String lastHost;
  final int totalAddresses;
  final int usableHosts;
  final String ipType;
  final String ipBinary;
  final String maskBinary;
  final int networkInt;
  final int broadcastInt;

  String get cidr => '$network/$prefix';
}

@immutable
class VlsmAllocation {
  const VlsmAllocation({
    required this.label,
    required this.requested,
    required this.subnet,
  });

  final String label;
  final int requested;
  final Ipv4SubnetInfo subnet;
}

@immutable
class Ipv6SubnetInfo {
  const Ipv6SubnetInfo({
    required this.input,
    required this.prefix,
    required this.compressed,
    required this.expanded,
    required this.networkCompressed,
    required this.networkExpanded,
    required this.endCompressed,
    required this.totalAddresses,
    required this.scope,
  });

  final String input;
  final int prefix;
  final String compressed;
  final String expanded;
  final String networkCompressed;
  final String networkExpanded;
  final String endCompressed;
  final BigInt totalAddresses;
  final String scope;
}

class SubnetMath {
  static const int _u32Max = 0xFFFFFFFF;
  static final BigInt _u128Max = (BigInt.one << 128) - BigInt.one;

  static int? parseIpv4(String raw) {
    final s = raw.trim();
    final parts = s.split('.');
    if (parts.length != 4) return null;
    var acc = 0;
    for (final p in parts) {
      if (p.isEmpty || p.length > 3) return null;
      final v = int.tryParse(p);
      if (v == null || v < 0 || v > 255) return null;
      acc = (acc << 8) | v;
    }
    return acc & _u32Max;
  }

  static String intToIpv4(int value) {
    final v = value & _u32Max;
    return '${(v >> 24) & 0xFF}.${(v >> 16) & 0xFF}.${(v >> 8) & 0xFF}.${v & 0xFF}';
  }

  static int prefixToMaskInt(int prefix) {
    final p = prefix.clamp(0, 32);
    if (p == 0) return 0;
    return ((_u32Max << (32 - p)) & _u32Max);
  }

  /// Returns prefix `0..32` if [raw] is a valid contiguous IPv4 subnet mask.
  static int? maskToPrefix(String raw) {
    final m = parseIpv4(raw);
    if (m == null) return null;
    final inv = (~m) & _u32Max;
    if ((inv & (inv + 1)) != 0) return null;
    var count = 0;
    var temp = m;
    while (temp != 0) {
      count += temp & 1;
      temp >>= 1;
    }
    return count;
  }

  static String toBinary32(int value) {
    final bits = (value & _u32Max).toRadixString(2).padLeft(32, '0');
    return '${bits.substring(0, 8)}.${bits.substring(8, 16)}.'
        '${bits.substring(16, 24)}.${bits.substring(24, 32)}';
  }

  static String classifyIpv4(int ip) {
    final a = (ip >> 24) & 0xFF;
    final b = (ip >> 16) & 0xFF;
    if (a == 10) return '私网 A 类 (RFC 1918)';
    if (a == 172 && b >= 16 && b <= 31) return '私网 B 类 (RFC 1918)';
    if (a == 192 && b == 168) return '私网 C 类 (RFC 1918)';
    if (a == 100 && b >= 64 && b <= 127) return 'CGNAT (RFC 6598)';
    if (a == 127) return '回环地址 (Loopback)';
    if (a == 169 && b == 254) return '链路本地 (APIPA)';
    if (a == 198 && (b == 18 || b == 19)) return '基准测试 / Fake-IP';
    if (a >= 224 && a <= 239) return '组播地址 (Multicast)';
    if (a >= 240) return '保留 / 广播';
    if (a == 0) return '本网络 (RFC 1122)';
    return '公网单播地址';
  }

  static Ipv4SubnetInfo? calculateIpv4(String ipOrCidr, {int? prefixOverride}) {
    final trimmed = ipOrCidr.trim();
    if (trimmed.isEmpty) return null;
    String ipPart = trimmed;
    int? prefix = prefixOverride;

    if (trimmed.contains('/')) {
      final segs = trimmed.split('/');
      if (segs.length != 2) return null;
      ipPart = segs[0].trim();
      final pStr = segs[1].trim();
      prefix = int.tryParse(pStr) ?? maskToPrefix(pStr);
      if (prefix == null || prefix < 0 || prefix > 32) return null;
    }

    final ipInt = parseIpv4(ipPart);
    if (ipInt == null) return null;
    final p = (prefix ?? 24).clamp(0, 32);

    final maskInt = prefixToMaskInt(p);
    final wildcardInt = (~maskInt) & _u32Max;
    final netInt = ipInt & maskInt;
    final bcastInt = (netInt | wildcardInt) & _u32Max;
    final total = 1 << (32 - p);

    int usable;
    int firstInt;
    int lastInt;
    if (p == 32) {
      usable = 1;
      firstInt = netInt;
      lastInt = netInt;
    } else if (p == 31) {
      // RFC 3021 point-to-point link
      usable = 2;
      firstInt = netInt;
      lastInt = bcastInt;
    } else {
      usable = total - 2;
      firstInt = netInt + 1;
      lastInt = bcastInt - 1;
    }

    return Ipv4SubnetInfo(
      inputIp: intToIpv4(ipInt),
      prefix: p,
      network: intToIpv4(netInt),
      broadcast: intToIpv4(bcastInt),
      mask: intToIpv4(maskInt),
      wildcard: intToIpv4(wildcardInt),
      firstHost: intToIpv4(firstInt),
      lastHost: intToIpv4(lastInt),
      totalAddresses: total,
      usableHosts: usable,
      ipType: classifyIpv4(ipInt),
      ipBinary: toBinary32(ipInt),
      maskBinary: toBinary32(maskInt),
      networkInt: netInt,
      broadcastInt: bcastInt,
    );
  }

  /// Enumerate usable host IPs inside an IPv4 CIDR (capped by [maxHosts]).
  static List<String> enumerateHosts(String cidr, {int maxHosts = 1024}) {
    final info = calculateIpv4(cidr);
    if (info == null) return const [];
    final start = info.prefix >= 31 ? info.networkInt : info.networkInt + 1;
    final end = info.prefix >= 31 ? info.broadcastInt : info.broadcastInt - 1;
    final count = (end - start + 1).clamp(0, maxHosts);
    return List.generate(count, (i) => intToIpv4(start + i));
  }

  /// VLSM split of [baseCidr] for requested host counts `(label, hostCount)`.
  static ({List<VlsmAllocation> allocations, String? error, int remaining})
      splitVlsm(String baseCidr, List<(String, int)> requests) {
    final base = calculateIpv4(baseCidr);
    if (base == null) {
      return (allocations: const [], error: '基础网段格式无效，请输入如 192.168.1.0/24', remaining: 0);
    }
    final valid = requests.where((r) => r.$2 > 0).toList();
    if (valid.isEmpty) {
      return (allocations: const [], error: '请至少输入一个大于 0 的主机数量', remaining: base.totalAddresses);
    }
    // Sort descending by requested hosts for optimal packing
    valid.sort((a, b) => b.$2.compareTo(a.$2));

    var cursor = base.networkInt;
    final end = base.broadcastInt;
    final result = <VlsmAllocation>[];
    var used = 0;

    for (final (label, req) in valid) {
      int hostBits;
      if (req == 1) {
        hostBits = 0;
      } else if (req == 2) {
        hostBits = 2; // standard /30 (2 usable)
      } else {
        hostBits = 2;
        while (((1 << hostBits) - 2) < req && hostBits < 32) {
          hostBits++;
        }
      }
      final prefix = 32 - hostBits;
      final size = 1 << hostBits;
      // Align cursor to block size
      final rem = cursor % size;
      if (rem != 0) cursor += (size - rem);

      if (cursor + size - 1 > end) {
        return (
          allocations: result,
          error: '基础网段 ${base.cidr} 空间不足，无法为「$label」（需 $req 主机）分配 /$prefix',
          remaining: (end - cursor + 1).clamp(0, base.totalAddresses),
        );
      }

      final sub = calculateIpv4(intToIpv4(cursor), prefixOverride: prefix)!;
      result.add(VlsmAllocation(label: label, requested: req, subnet: sub));
      cursor += size;
      used += size;
    }

    return (
      allocations: result,
      error: null,
      remaining: (base.totalAddresses - used).clamp(0, base.totalAddresses),
    );
  }

  static bool ipv4Contains(String cidr, String ip) {
    final sub = calculateIpv4(cidr);
    final addr = parseIpv4(ip);
    if (sub == null || addr == null) return false;
    return addr >= sub.networkInt && addr <= sub.broadcastInt;
  }

  /// Summarizes a list of IPv4 CIDRs into minimal non-overlapping CIDRs.
  static List<String> summarizeIpv4(List<String> cidrs) {
    final ranges = <(int, int)>[];
    for (final raw in cidrs) {
      final s = calculateIpv4(raw.contains('/') ? raw : '${raw.trim()}/32');
      if (s != null) ranges.add((s.networkInt, s.broadcastInt));
    }
    if (ranges.isEmpty) return const [];
    ranges.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));

    // Merge overlapping / adjacent ranges
    final merged = <(int, int)>[ranges.first];
    for (var i = 1; i < ranges.length; i++) {
      final (s, e) = ranges[i];
      final (ms, me) = merged.last;
      if (s <= me + 1) {
        merged[merged.length - 1] = (ms, e > me ? e : me);
      } else {
        merged.add((s, e));
      }
    }

    // Split merged ranges back into exact power-of-two aligned CIDR blocks
    final out = <String>[];
    for (final (start, end) in merged) {
      var cur = start;
      while (cur <= end) {
        var maxBits = 0;
        while (maxBits < 32 &&
            (cur & (1 << maxBits)) == 0 &&
            cur + (1 << (maxBits + 1)) - 1 <= end) {
          maxBits++;
        }
        out.add('${intToIpv4(cur)}/${32 - maxBits}');
        cur += 1 << maxBits;
      }
    }
    return out;
  }

  // ==================== IPv6 ====================

  static BigInt? parseIpv6(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    // Strip zone ID (e.g. %en0)
    final zoneIdx = s.indexOf('%');
    if (zoneIdx != -1) s = s.substring(0, zoneIdx);

    // Handle embedded IPv4 suffix (e.g. ::ffff:192.0.2.128)
    if (s.contains('.')) {
      final lastColon = s.lastIndexOf(':');
      if (lastColon == -1) return null;
      final v4 = parseIpv4(s.substring(lastColon + 1));
      if (v4 == null) return null;
      final hi = ((v4 >> 16) & 0xFFFF).toRadixString(16);
      final lo = (v4 & 0xFFFF).toRadixString(16);
      s = '${s.substring(0, lastColon + 1)}$hi:$lo';
    }

    final doubleColons = '::'.allMatches(s).length;
    if (doubleColons > 1) return null;

    List<String> groups;
    if (doubleColons == 1) {
      final halves = s.split('::');
      final left = halves[0].isEmpty ? <String>[] : halves[0].split(':');
      final right = halves[1].isEmpty ? <String>[] : halves[1].split(':');
      final missing = 8 - left.length - right.length;
      if (missing < 1) return null;
      groups = [...left, ...List.filled(missing, '0'), ...right];
    } else {
      groups = s.split(':');
      if (groups.length != 8) return null;
    }

    var acc = BigInt.zero;
    for (final g in groups) {
      if (g.isEmpty || g.length > 4) return null;
      final v = int.tryParse(g, radix: 16);
      if (v == null || v < 0 || v > 0xFFFF) return null;
      acc = (acc << 16) | BigInt.from(v);
    }
    return acc;
  }

  static String formatIpv6Expanded(BigInt value) {
    final hex = (value & _u128Max).toRadixString(16).padLeft(32, '0');
    return List.generate(8, (i) => hex.substring(i * 4, i * 4 + 4)).join(':');
  }

  static String formatIpv6Compressed(BigInt value) {
    final groups = List.generate(
      8,
      (i) => ((value >> ((7 - i) * 16)) & BigInt.from(0xFFFF)).toInt(),
    );
    var bestStart = -1;
    var bestLen = 0;
    var curStart = -1;
    var curLen = 0;
    for (var i = 0; i < 8; i++) {
      if (groups[i] == 0) {
        if (curStart == -1) curStart = i;
        curLen++;
        if (curLen > bestLen) {
          bestStart = curStart;
          bestLen = curLen;
        }
      } else {
        curStart = -1;
        curLen = 0;
      }
    }
    if (bestLen < 2) {
      return groups.map((g) => g.toRadixString(16)).join(':');
    }
    final left = groups.sublist(0, bestStart).map((g) => g.toRadixString(16)).join(':');
    final right = groups.sublist(bestStart + bestLen).map((g) => g.toRadixString(16)).join(':');
    return '$left::$right';
  }

  static String classifyIpv6Scope(BigInt value) {
    if (value == BigInt.one) return 'loopback';
    if (value == BigInt.zero) return 'unspecified';
    final top16 = (value >> 112).toInt();
    if ((top16 & 0xFFC0) == 0xFE80) return 'linkLocal';
    if ((top16 & 0xFE00) == 0xFC00) return 'ula';
    if ((top16 & 0xE000) == 0x2000) return 'gua';
    if ((top16 & 0xFF00) == 0xFF00) return 'multicast';
    return 'other';
  }

  static Ipv6SubnetInfo? calculateIpv6(String raw, {int? prefixOverride}) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    var addrPart = s;
    int? prefix = prefixOverride;
    if (s.contains('/')) {
      final segs = s.split('/');
      if (segs.length != 2) return null;
      addrPart = segs[0].trim();
      prefix = int.tryParse(segs[1].trim());
      if (prefix == null || prefix < 0 || prefix > 128) return null;
    }
    final val = parseIpv6(addrPart);
    if (val == null) return null;
    final p = (prefix ?? 64).clamp(0, 128);

    final mask = p == 0 ? BigInt.zero : ((_u128Max << (128 - p)) & _u128Max);
    final wildcard = (~mask) & _u128Max;
    final net = val & mask;
    final end = (net | wildcard) & _u128Max;
    final total = BigInt.one << (128 - p);

    final scope = switch (classifyIpv6Scope(val)) {
      'gua' => 'GUA 全球单播公网 (2000::/3)',
      'ula' => 'ULA 唯一本地内网 (fc00::/7)',
      'linkLocal' => 'Link-Local 链路本地 (fe80::/10)',
      'loopback' => '回环地址 (::1/128)',
      'multicast' => '组播地址 (ff00::/8)',
      'unspecified' => '未指定地址 (::)',
      _ => '其他 / 保留前缀',
    };

    return Ipv6SubnetInfo(
      input: addrPart,
      prefix: p,
      compressed: formatIpv6Compressed(val),
      expanded: formatIpv6Expanded(val),
      networkCompressed: formatIpv6Compressed(net),
      networkExpanded: formatIpv6Expanded(net),
      endCompressed: formatIpv6Compressed(end),
      totalAddresses: total,
      scope: scope,
    );
  }

  /// Computes modified EUI-64 interface identifier + full IPv6 under a /64 prefix.
  static String? macToEui64(String mac, {String prefix64 = 'fe80::'}) {
    final hex = mac.replaceAll(RegExp(r'[^0-9a-fA-F]'), '').toLowerCase();
    if (hex.length != 12) return null;
    final bytes = List.generate(6, (i) => int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16));
    bytes[0] ^= 0x02; // flip U/L bit
    final eui = [bytes[0], bytes[1], bytes[2], 0xff, 0xfe, bytes[3], bytes[4], bytes[5]];
    var iid = BigInt.zero;
    for (final b in eui) {
      iid = (iid << 8) | BigInt.from(b);
    }
    final cleanPrefix = prefix64.split('/').first.trim();
    final base = parseIpv6(cleanPrefix);
    if (base == null) return null;
    final mask64 = ((_u128Max << 64) & _u128Max);
    final combined = (base & mask64) | iid;
    return formatIpv6Compressed(combined);
  }
}

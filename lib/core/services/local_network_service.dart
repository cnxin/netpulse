import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../models/network_models.dart';
import '../utils/platform_info.dart';
import '../utils/subnet_math.dart';
import '../utils/system_parsers.dart';
import '../utils/text_encoding.dart';

T? _firstOrNull<T>(Iterable<T> it) => it.isEmpty ? null : it.first;

class LocalNetworkService {
  static Future<List<InterfaceInfo>> listInterfaces() async {
    if (PlatformInfo.isWeb) return const [];
    final raw = await NetworkInterface.list(
      includeLoopback: true,
      includeLinkLocal: true,
      type: InternetAddressType.any,
    );

    String? defaultIface;
    String? defaultGateway;
    List<String> systemDns = const [];
    final macByIface = <String, String>{};
    final mtuByIface = <String, int>{};

    if (PlatformInfo.isMacOS || PlatformInfo.isLinux) {
      final routeInfo = await _readUnixDefaultRoute();
      defaultIface = routeInfo.$1;
      defaultGateway = routeInfo.$2;
      if (PlatformInfo.isMacOS) {
        systemDns = await _readMacDns();
        await _readMacIfconfigMeta(macByIface, mtuByIface);
      }
    } else if (PlatformInfo.isWindows) {
      final routeInfo = await _readWindowsDefaultRoute();
      defaultGateway = routeInfo.$1;
      defaultIface = routeInfo.$2;
    }

    final result = <InterfaceInfo>[];
    for (final iface in raw) {
      final v4 = <String>[];
      final v6 = <Ipv6AddressEntry>[];
      var isLoopback = false;
      for (final addr in iface.addresses) {
        if (addr.isLoopback) isLoopback = true;
        if (addr.type == InternetAddressType.IPv4) {
          v4.add(addr.address);
        } else if (addr.type == InternetAddressType.IPv6) {
          final clean = addr.address.split('%').first;
          final parsed = SubnetMath.parseIpv6(clean);
          final scope = parsed == null ? 'other' : SubnetMath.classifyIpv6Scope(parsed);
          v6.add(Ipv6AddressEntry(address: clean, scope: scope));
        }
      }
      final name = iface.name;
      final lower = name.toLowerCase();
      final isTunnel = lower.startsWith('utun') ||
          lower.startsWith('tun') ||
          lower.startsWith('wg') ||
          lower.startsWith('ppp') ||
          lower.contains('tailscale') ||
          lower.contains('clash') ||
          lower.contains('wireguard') ||
          lower.contains('wintun');
      final isVirtual = isLoopback ||
          lower.startsWith('awdl') ||
          lower.startsWith('llw') ||
          lower.startsWith('anpi') ||
          lower.startsWith('ap1') ||
          lower.startsWith('stf') ||
          lower.startsWith('gif') ||
          lower.startsWith('bridge');
      final isPrimary = (defaultIface != null && name == defaultIface) ||
          (defaultIface == null && !isVirtual && !isTunnel && v4.isNotEmpty);

      result.add(InterfaceInfo(
        name: name,
        displayName: _friendlyName(name, isTunnel, isLoopback),
        ipv4: v4,
        ipv6: v6,
        mac: PlatformInfo.isDesktop ? macByIface[name] : null,
        gateway: isPrimary ? defaultGateway : null,
        dns: isPrimary ? systemDns : const [],
        mtu: mtuByIface[name],
        isActive: !isVirtual && (v4.isNotEmpty || v6.isNotEmpty),
        isPrimary: isPrimary,
        isTunnel: isTunnel,
        isLoopback: isLoopback,
      ));
    }

    // Ensure at least one primary flag if non-loopback IPv4 exists
    if (!result.any((e) => e.isPrimary)) {
      final idx = result.indexWhere((e) => e.isActive && e.ipv4.isNotEmpty && !e.isTunnel);
      if (idx >= 0) {
        final it = result[idx];
        result[idx] = InterfaceInfo(
          name: it.name,
          displayName: it.displayName,
          ipv4: it.ipv4,
          ipv6: it.ipv6,
          mac: it.mac,
          gateway: defaultGateway ?? it.gateway,
          dns: systemDns.isNotEmpty ? systemDns : it.dns,
          mtu: it.mtu,
          isActive: it.isActive,
          isPrimary: true,
          isTunnel: it.isTunnel,
          isLoopback: it.isLoopback,
        );
      }
    }

    result.sort((a, b) {
      if (a.isPrimary != b.isPrimary) return a.isPrimary ? -1 : 1;
      if (a.isActive != b.isActive) return a.isActive ? -1 : 1;
      if (a.isTunnel != b.isTunnel) return a.isTunnel ? 1 : -1;
      return a.name.compareTo(b.name);
    });
    return result;
  }

  static String _friendlyName(String name, bool isTunnel, bool isLoopback) {
    final l = name.toLowerCase();
    if (isLoopback) return '本机回环';
    if (isTunnel) return 'VPN / 虚拟隧道';
    if (l == 'en0' || l.startsWith('wlan') || l.contains('wi-fi')) return 'Wi-Fi 无线网络';
    if (l.startsWith('en') || l.startsWith('eth') || l.contains('ethernet') || l.contains('以太网')) {
      return '以太网';
    }
    if (l.startsWith('pdp_ip') || l.startsWith('rmnet') || l.startsWith('ccmni')) {
      return '蜂窝数据';
    }
    if (l.startsWith('bridge')) return '虚拟桥接';
    if (l.startsWith('awdl') || l.startsWith('llw')) return 'Apple 点对点链路';
    return name;
  }

  static Future<(String?, String?)> _readUnixDefaultRoute() async {
    try {
      if (PlatformInfo.isMacOS) {
        final res = await Process.run('/sbin/route', ['-n', 'get', 'default'])
            .timeout(const Duration(seconds: 2));
        final out = res.stdout.toString();
        final iface = RegExp(r'interface:\s*(\S+)').firstMatch(out)?.group(1);
        final gw = RegExp(r'gateway:\s*(\S+)').firstMatch(out)?.group(1);
        return (iface, gw);
      } else {
        final res = await Process.run('ip', ['route', 'show', 'default'])
            .timeout(const Duration(seconds: 2));
        final out = res.stdout.toString();
        final gw = RegExp(r'via\s+(\S+)').firstMatch(out)?.group(1);
        final iface = RegExp(r'dev\s+(\S+)').firstMatch(out)?.group(1);
        return (iface, gw);
      }
    } catch (_) {
      return (null, null);
    }
  }

  static Future<(String?, String?)> _readWindowsDefaultRoute() async {
    try {
      final res = await Process.run('route', ['print', '0.0.0.0'])
          .timeout(const Duration(seconds: 2));
      final routes = SystemParsers.parseWindowsRoutePrint(res.stdout.toString());
      final def = _firstOrNull(routes.where((r) => r.type == '默认路由'));
      return (def?.gateway, null);
    } catch (_) {
      return (null, null);
    }
  }

  static Future<List<String>> _readMacDns() async {
    try {
      final res = await Process.run('/usr/sbin/scutil', ['--dns'])
          .timeout(const Duration(seconds: 2));
      return SystemParsers.parseScutilDns(res.stdout.toString());
    } catch (_) {
      return const [];
    }
  }

  static Future<void> _readMacIfconfigMeta(
    Map<String, String> macByIface,
    Map<String, int> mtuByIface,
  ) async {
    try {
      final res = await Process.run('/sbin/ifconfig', const [])
          .timeout(const Duration(seconds: 2));
      String? current;
      for (final line in res.stdout.toString().split('\n')) {
        if (!line.startsWith('\t') && !line.startsWith(' ') && line.contains(':')) {
          current = line.split(':').first.trim();
          final mtu = RegExp(r'mtu\s+(\d+)').firstMatch(line)?.group(1);
          if (mtu != null) mtuByIface[current] = int.tryParse(mtu) ?? 1500;
        } else if (current != null) {
          final mac = RegExp(r'ether\s+([0-9a-fA-F:]{17})').firstMatch(line)?.group(1);
          if (mac != null) macByIface[current] = mac.toUpperCase();
        }
      }
    } catch (_) {}
  }

  /// Runs the 4-step IPv6 diagnostic ladder.
  static Future<Ipv6Report> checkIpv6({
    required List<InterfaceInfo> interfaces,
    required bool offlineMode,
    String probeUrl = 'https://6.ipw.cn',
  }) async {
    final allV6 = interfaces.where((i) => !i.isLoopback).expand((i) => i.ipv6).toList();
    final linkLocal = _firstOrNull(allV6.where((e) => e.scope == 'linkLocal'));
    final gua = _firstOrNull(allV6.where((e) => e.scope == 'gua'));
    final ula = _firstOrNull(allV6.where((e) => e.scope == 'ula'));

    final step1 = Ipv6Step(
      index: 1,
      title: '本地链路 (Link-Local)',
      detail: linkLocal?.address ?? '未检测到 fe80:: 地址',
      status: linkLocal != null ? StepStatus.ok : StepStatus.fail,
      label: linkLocal != null ? '通过' : '未启用',
    );

    final hasGua = gua != null;
    final step2 = Ipv6Step(
      index: 2,
      title: '全局地址 (GUA)',
      detail: hasGua
          ? gua.address
          : (ula != null ? '仅发现内网 ULA ${ula.address}' : '无 2000::/3 公网地址'),
      status: hasGua
          ? StepStatus.ok
          : (ula != null ? StepStatus.warn : StepStatus.fail),
      label: hasGua ? '通过' : (ula != null ? '仅内网' : '缺失'),
    );

    if (offlineMode) {
      return Ipv6Report(
        verdict: 'offline',
        headline: hasGua ? '纯离线模式 · 已分配 IPv6 地址' : '纯离线模式 · 未检测到公网 IPv6',
        badge: '离线未测外网',
        topBadge: hasGua ? 'IPv6 已分配' : '仅本地',
        summary: '当前处于纯离线模式，已跳过 DNS AAAA 与公网端到端连通性探测。',
        steps: [
          step1,
          step2,
          const Ipv6Step(index: 3, title: 'DNS AAAA 解析', detail: '离线模式已跳过', status: StepStatus.skipped, label: '跳过'),
          const Ipv6Step(index: 4, title: '公网端到端连通', detail: '离线模式已跳过', status: StepStatus.skipped, label: '跳过'),
        ],
      );
    }

    if (linkLocal == null && !hasGua && ula == null) {
      return Ipv6Report(
        verdict: 'none',
        headline: '网络正常 · 仅 IPv4 模式',
        badge: '未启用 IPv6',
        topBadge: '无 IPv6',
        summary: '当前活跃网络接口未检测到任何 IPv6 地址，流量均通过 IPv4 转发。',
        steps: [
          step1,
          step2,
          const Ipv6Step(index: 3, title: 'DNS AAAA 解析', detail: '已跳过', status: StepStatus.skipped, label: '跳过'),
          const Ipv6Step(index: 4, title: '公网端到端连通', detail: '已跳过', status: StepStatus.skipped, label: '跳过'),
        ],
      );
    }

    // Step 3: DNS AAAA resolution
    final dnsSw = Stopwatch()..start();
    String? resolvedV6;
    for (final host in ['alidns.com', '6.ipw.cn', 'cloudflare.com']) {
      try {
        final addrs = await InternetAddress.lookup(host, type: InternetAddressType.IPv6)
            .timeout(const Duration(seconds: 2));
        if (addrs.isNotEmpty) {
          resolvedV6 = '${addrs.first.address} ($host)';
          break;
        }
      } catch (_) {}
    }
    dnsSw.stop();
    final dnsOk = resolvedV6 != null;
    final step3 = Ipv6Step(
      index: 3,
      title: 'DNS AAAA 解析',
      detail: dnsOk ? '$resolvedV6 · ${dnsSw.elapsedMilliseconds} ms' : '未返回 AAAA 记录',
      status: dnsOk ? StepStatus.ok : StepStatus.fail,
      label: dnsOk ? '通过' : '缺失',
    );

    // Step 4: End-to-end IPv6 reachability (+ IPv4 RTT comparison)
    final probeHosts = <String>[
      Uri.tryParse(probeUrl)?.host ?? '6.ipw.cn',
      '6.ipw.cn',
      'api6.ipify.org',
      'v6.ident.me',
    ].where((h) => h.isNotEmpty).toSet().toList();

    int? v6Rtt;
    String? v6Source;
    for (final host in probeHosts) {
      v6Rtt = await _tcpProbeHost(host, 443, InternetAddressType.IPv6);
      if (v6Rtt != null) {
        v6Source = host;
        break;
      }
    }
    // Also try well-known AliDNS/Cloudflare literal IPv6 if DNS failed
    if (v6Rtt == null && !dnsOk) {
      for (final ip in ['2400:3200::1', '2606:4700:4700::1111']) {
        v6Rtt = await _tcpProbeLiteral(ip, 443);
        if (v6Rtt != null) {
          v6Source = ip;
          break;
        }
      }
    }

    int? v4Rtt;
    for (final host in ['4.ipw.cn', '223.5.5.5', '1.1.1.1']) {
      v4Rtt = await _tcpProbeHost(host, 443, InternetAddressType.IPv4);
      if (v4Rtt != null) break;
    }

    final e2eOk = v6Rtt != null;
    final step4 = Ipv6Step(
      index: 4,
      title: '公网端到端连通',
      detail: e2eOk ? '$v6Source · $v6Rtt ms 可达' : 'IPv6 探针连接超时 / 不可达',
      status: e2eOk ? (dnsOk ? StepStatus.ok : StepStatus.warn) : StepStatus.fail,
      label: e2eOk ? (dnsOk ? '通过' : '仅直连') : '不通',
    );

    if (e2eOk && dnsOk) {
      return Ipv6Report(
        verdict: 'full',
        headline: '网络正常 · IPv4 / IPv6 双栈就绪',
        badge: 'IPv6 完整可用',
        topBadge: 'IPv6 可用',
        summary: '已通过全部四项检测，可正常访问双栈及纯 IPv6 站点。',
        steps: [step1, step2, step3, step4],
        v6RttMs: v6Rtt,
        v4RttMs: v4Rtt,
      );
    }
    if (e2eOk && !dnsOk) {
      return Ipv6Report(
        verdict: 'nodns',
        headline: 'IPv4 正常 · DNS 未返回 AAAA',
        badge: 'DNS 无 AAAA',
        topBadge: 'DNS 受限',
        summary: 'IPv6 直连探针可达，但当前 DNS 未返回 AAAA 记录（常见于代理工具过滤 IPv6）。',
        steps: [step1, step2, step3, step4],
        v6RttMs: v6Rtt,
        v4RttMs: v4Rtt,
      );
    }
    return Ipv6Report(
      verdict: 'local',
      headline: 'IPv4 正常 · IPv6 仅内网可达',
      badge: '仅本地分配',
      topBadge: 'IPv6 受限',
      summary: '本机存在 IPv6 地址但外网探针不可达，请检查光猫/路由器是否开启 IPv6 透传或上游路由。',
      steps: [step1, step2, step3, step4],
      v6RttMs: v6Rtt,
      v4RttMs: v4Rtt,
    );
  }

  static Future<int?> _tcpProbeHost(String host, int port, InternetAddressType type) async {
    try {
      final lit = InternetAddress.tryParse(host);
      InternetAddress target;
      if (lit != null && lit.type == type) {
        target = lit;
      } else {
        final addrs = await InternetAddress.lookup(host, type: type)
            .timeout(const Duration(seconds: 2));
        if (addrs.isEmpty) return null;
        target = addrs.first;
      }
      final sw = Stopwatch()..start();
      final sock = await Socket.connect(target, port, timeout: const Duration(seconds: 3));
      sw.stop();
      sock.destroy();
      return sw.elapsedMilliseconds;
    } catch (_) {
      return null;
    }
  }

  static Future<int?> _tcpProbeLiteral(String ip, int port) async {
    try {
      final sw = Stopwatch()..start();
      final sock = await Socket.connect(ip, port, timeout: const Duration(seconds: 3));
      sw.stop();
      sock.destroy();
      return sw.elapsedMilliseconds;
    } catch (_) {
      return null;
    }
  }

  /// Fetches public IPv4, IPv6, ISP/ASN and region (respects offline mode).
  static Future<EgressInfo> fetchPublicEgress({String v6ProbeUrl = 'https://6.ipw.cn'}) async {
    String? v4;
    String? v6;
    String? isp;
    String? asn;
    String? location;
    String? source;

    await Future.wait([
      () async {
        for (final url in ['https://4.ipw.cn', 'https://api4.ipify.org']) {
          try {
            final res = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 4));
            if (res.statusCode == 200) {
              final ip = res.body.trim();
              if (SubnetMath.parseIpv4(ip) != null) {
                v4 = ip;
                break;
              }
            }
          } catch (_) {}
        }
      }(),
      () async {
        for (final url in {v6ProbeUrl, 'https://6.ipw.cn', 'https://api6.ipify.org'}) {
          try {
            final res = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 4));
            if (res.statusCode == 200) {
              final ip = res.body.trim();
              if (SubnetMath.parseIpv6(ip) != null) {
                v6 = ip;
                break;
              }
            }
          } catch (_) {}
        }
      }(),
      () async {
        try {
          final res = await http
              .get(Uri.parse('https://ipwho.is/?lang=zh-CN'))
              .timeout(const Duration(seconds: 5));
          if (res.statusCode == 200) {
            final rawBody = TextEncodingUtils.decodeHttpBody(
              res.bodyBytes,
              contentType: res.headers['content-type'],
            );
            final data = jsonDecode(rawBody) as Map<String, dynamic>;
            if (data['success'] == true) {
              v4 ??= (data['type'] == 'IPv4') ? data['ip']?.toString() : null;
              v6 ??= (data['type'] == 'IPv6') ? data['ip']?.toString() : null;
              final conn = data['connection'] as Map<String, dynamic>?;
              isp = conn?['isp']?.toString() ?? conn?['org']?.toString();
              if (conn?['asn'] != null) asn = 'AS${conn!['asn']}';
              final parts = [data['country'], data['region'], data['city']]
                  .where((e) => e != null && e.toString().trim().isNotEmpty)
                  .map((e) => e.toString())
                  .toList();
              if (parts.isNotEmpty) location = parts.join(' · ');
              source = 'ipwho.is';
            }
          }
        } catch (_) {}
      }(),
    ]);

    if (v4 == null && v6 == null && location == null) {
      return const EgressInfo(error: '无法连接公网探测节点，请检查网络或代理设置');
    }
    return EgressInfo(
      ipv4: v4,
      ipv6: v6,
      isp: isp,
      asn: asn,
      location: location,
      source: source ?? 'ipw.cn',
    );
  }
}

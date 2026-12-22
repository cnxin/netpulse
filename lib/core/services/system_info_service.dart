import 'dart:io';

import 'package:flutter/services.dart';

import '../data/oui_database.dart';
import '../models/batch2_models.dart';
import '../models/batch3_models.dart';
import '../utils/platform_info.dart';
import '../utils/system_parsers.dart';
import '../utils/text_encoding.dart';
import 'wifi_service.dart';

class SystemInfoService {
  static const MethodChannel _androidUpdaterChannel = MethodChannel('com.cnxin.netpulse/updater');

  static String get hostsFilePath =>
      PlatformInfo.isWindows ? r'C:\Windows\System32\drivers\etc\hosts' : '/etc/hosts';

  static String get dnsFlushCommand {
    if (PlatformInfo.isMacOS) return 'sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder';
    if (PlatformInfo.isWindows) return 'ipconfig /flushdns';
    if (PlatformInfo.isLinux) return 'sudo resolvectl flush-caches';
    return '移动端请开关飞行模式以刷新系统 DNS 缓存';
  }

  static Future<({List<HostEntry> entries, String? note})> readHosts() async {
    if (PlatformInfo.isIOS || PlatformInfo.isWeb) {
      return (entries: const <HostEntry>[], note: '当前平台受沙盒限制，无法读取系统 hosts 文件。');
    }
    try {
      final file = File(hostsFilePath);
      if (!await file.exists()) {
        return (entries: const <HostEntry>[], note: '未找到 $hostsFilePath');
      }
      final bytes = await file.readAsBytes();
      final content = TextEncodingUtils.decodeBytes(bytes).text;
      return (entries: SystemParsers.parseHostsFile(content), note: null);
    } catch (e) {
      return (entries: const <HostEntry>[], note: '读取 $hostsFilePath 失败：$e');
    }
  }

  static Future<SystemProxyInfo> readSystemProxy() async {
    if (PlatformInfo.isIOS || PlatformInfo.isWeb) {
      return const SystemProxyInfo(note: 'iOS 沙盒暂不支持直接枚举系统代理配置，请在「系统设置 → 无线局域网」中查看。');
    }
    if (PlatformInfo.isAndroid) {
      try {
        final raw = await _androidUpdaterChannel
            .invokeMapMethod<String, dynamic>('getSystemProxy')
            .timeout(const Duration(seconds: 2));
        final host = raw?['host']?.toString().trim() ?? '';
        final port = (raw?['port'] as num?)?.toInt() ?? 0;
        final pacUrl = raw?['pacUrl']?.toString().trim() ?? '';
        if (host.isNotEmpty && port > 0 && port <= 65535) {
          final endpoint = '$host:$port';
          return SystemProxyInfo(
            httpEnabled: true,
            httpProxy: endpoint,
            httpsEnabled: true,
            httpsProxy: endpoint,
            pacEnabled: pacUrl.isNotEmpty,
            pacUrl: pacUrl.isNotEmpty ? pacUrl : null,
            raw: 'Android ConnectivityManager defaultProxy=$endpoint',
          );
        }
        if (pacUrl.isNotEmpty) {
          return SystemProxyInfo(
            pacEnabled: true,
            pacUrl: pacUrl,
            raw: 'Android ConnectivityManager pacUrl=$pacUrl',
          );
        }
      } catch (_) {}
      return const SystemProxyInfo(note: '当前未检测到 Android 系统 HTTP 代理（如需配置，请前往「系统设置 → WLAN → 代理」或使用工具箱代理设置）。');
    }
    try {
      if (PlatformInfo.isMacOS) {
        final res = await Process.run('/usr/sbin/scutil', ['--proxy'])
            .timeout(const Duration(seconds: 2));
        final out = res.stdout.toString();
        String? field(String k) => RegExp('^\\s*$k\\s*:\\s*(.+)\$', multiLine: true)
            .firstMatch(out)
            ?.group(1)
            ?.trim();
        final httpOn = field('HTTPEnable') == '1';
        final httpsOn = field('HTTPSEnable') == '1';
        final socksOn = field('SOCKSEnable') == '1';
        final pacOn = field('ProxyAutoConfigEnable') == '1';
        final httpP = field('HTTPProxy') != null ? '${field("HTTPProxy")}:${field("HTTPPort") ?? ""}' : null;
        final httpsP = field('HTTPSProxy') != null ? '${field("HTTPSProxy")}:${field("HTTPSPort") ?? ""}' : null;
        final socksP = field('SOCKSProxy') != null ? '${field("SOCKSProxy")}:${field("SOCKSPort") ?? ""}' : null;
        return SystemProxyInfo(
          httpEnabled: httpOn,
          httpProxy: httpOn ? httpP : null,
          httpsEnabled: httpsOn,
          httpsProxy: httpsOn ? httpsP : null,
          socksEnabled: socksOn,
          socksProxy: socksOn ? socksP : null,
          pacEnabled: pacOn,
          pacUrl: pacOn ? field('ProxyAutoConfigURLString') : null,
          raw: out.trim(),
        );
      }
      if (PlatformInfo.isWindows) {
        final res = await Process.run('reg', [
          'query',
          r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
        ]).timeout(const Duration(seconds: 2));
        final out = res.stdout.toString();
        String? regVal(String name) =>
            RegExp('^\\s*$name\\s+REG_\\w+\\s+(.+)\$', multiLine: true, caseSensitive: false)
                .firstMatch(out)
                ?.group(1)
                ?.trim();
        final enabled = regVal('ProxyEnable') == '0x1';
        final server = regVal('ProxyServer');
        final pac = regVal('AutoConfigURL');
        return SystemProxyInfo(
          httpEnabled: enabled && server != null,
          httpProxy: enabled ? server : null,
          httpsEnabled: enabled && server != null,
          httpsProxy: enabled ? server : null,
          pacEnabled: pac != null && pac.isNotEmpty,
          pacUrl: pac,
          raw: out.trim(),
        );
      }
      // Linux: environment variables
      final env = Platform.environment;
      final hp = env['http_proxy'] ?? env['HTTP_PROXY'];
      final hsp = env['https_proxy'] ?? env['HTTPS_PROXY'];
      final ap = env['all_proxy'] ?? env['ALL_PROXY'];
      return SystemProxyInfo(
        httpEnabled: hp != null && hp.isNotEmpty,
        httpProxy: hp,
        httpsEnabled: hsp != null && hsp.isNotEmpty,
        httpsProxy: hsp,
        socksEnabled: ap != null && ap.isNotEmpty,
        socksProxy: ap,
      );
    } catch (e) {
      return SystemProxyInfo(note: '读取系统代理失败：$e');
    }
  }

  static Future<({List<ArpEntry> entries, String? note})> readArpCache() async {
    if (!PlatformInfo.canReadLanMac) {
      return (
        entries: const <ArpEntry>[],
        note: 'Android 11+ 与 iOS 在非 root 环境下禁止读取系统 ARP 邻居表。',
      );
    }
    final list = <ArpEntry>[];
    try {
      final arpRes = PlatformInfo.isWindows
          ? await Process.run('arp', ['-a']).timeout(const Duration(seconds: 2))
          : await Process.run('/usr/sbin/arp', ['-a']).timeout(const Duration(seconds: 2));
      final out = arpRes.stdout.toString();
      final arp = SystemParsers.parseArpTable(out);
      final hosts = SystemParsers.parseArpHostnames(out);
      for (final e in arp.entries) {
        list.add(ArpEntry(
          ip: e.key,
          mac: e.value,
          isIpv6: false,
          vendor: lookupOuiVendor(e.value),
          hostname: hosts[e.key],
        ));
      }
    } catch (_) {}

    if (PlatformInfo.isMacOS || PlatformInfo.isLinux) {
      try {
        final ndpRes = PlatformInfo.isMacOS
            ? await Process.run('/usr/sbin/ndp', ['-an']).timeout(const Duration(seconds: 2))
            : await Process.run('ip', ['-6', 'neigh']).timeout(const Duration(seconds: 2));
        final ndp = SystemParsers.parseNdpByMac(ndpRes.stdout.toString());
        for (final e in ndp.entries) {
          list.add(ArpEntry(
            ip: e.value,
            mac: e.key,
            isIpv6: true,
            vendor: lookupOuiVendor(e.key),
          ));
        }
      } catch (_) {}
    }

    list.sort((a, b) {
      if (a.isIpv6 != b.isIpv6) return a.isIpv6 ? 1 : -1;
      return a.ip.compareTo(b.ip);
    });
    return (entries: list, note: list.isEmpty ? '当前 ARP 缓存为空' : null);
  }

  static Future<String> readRawArpOutput() async {
    if (!PlatformInfo.canReadLanMac) return '';
    try {
      final res = PlatformInfo.isWindows
          ? await Process.run('arp', ['-a']).timeout(const Duration(seconds: 2))
          : await Process.run('/usr/sbin/arp', ['-a']).timeout(const Duration(seconds: 2));
      return res.stdout.toString();
    } catch (_) {
      return '';
    }
  }

  static Future<WifiInfo> readWifiInfo() => WifiService.getCurrentWifi();

  static Future<TrafficCounter?> readTrafficCounter() async {
    final now = DateTime.now();
    try {
      if (PlatformInfo.isMacOS) {
        final res = await Process.run('/usr/sbin/netstat', ['-ibn'])
            .timeout(const Duration(seconds: 2));
        final parsed = SystemParsers.parseMacNetstatIbn(res.stdout.toString());
        if (parsed != null) {
          return TrafficCounter(timestamp: now, rxBytes: parsed.rx, txBytes: parsed.tx, source: 'netstat -ibn');
        }
      } else if (PlatformInfo.isLinux || PlatformInfo.isAndroid) {
        final f = File('/proc/net/dev');
        if (await f.exists()) {
          final parsed = SystemParsers.parseProcNetDev(await f.readAsString());
          if (parsed != null) {
            return TrafficCounter(timestamp: now, rxBytes: parsed.rx, txBytes: parsed.tx, source: '/proc/net/dev');
          }
        }
      } else if (PlatformInfo.isWindows) {
        final res = await Process.run('netstat', ['-e'])
            .timeout(const Duration(seconds: 2));
        final parsed = SystemParsers.parseWindowsNetstatE(res.stdout.toString());
        if (parsed != null) {
          return TrafficCounter(timestamp: now, rxBytes: parsed.rx, txBytes: parsed.tx, source: 'netstat -e');
        }
      }
    } catch (_) {}
    return null;
  }
}

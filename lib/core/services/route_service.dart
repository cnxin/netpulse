import 'dart:io';

import '../models/network_models.dart';
import '../utils/address_converter.dart';
import '../utils/platform_info.dart';
import '../utils/system_parsers.dart';
import '../utils/text_encoding.dart';

class RouteService {
  static Future<({List<RouteEntry> routes, String? note})> loadRoutes() async {
    if (!PlatformInfo.canReadFullRoutes) {
      return (routes: const <RouteEntry>[], note: '当前平台受沙盒限制无法读取完整路由表');
    }
    try {
      if (PlatformInfo.isMacOS) {
        final res = await Process.run('/usr/sbin/netstat', ['-rn'])
            .timeout(const Duration(seconds: 3));
        return (routes: SystemParsers.parseMacNetstatRoutes(res.stdout.toString()), note: null);
      }
      if (PlatformInfo.isWindows) {
        final res = await Process.run('route', ['print'])
            .timeout(const Duration(seconds: 3));
        return (routes: SystemParsers.parseWindowsRoutePrint(res.stdout.toString()), note: null);
      }
      if (PlatformInfo.isLinux || PlatformInfo.isAndroid) {
        final v4 = await Process.run('ip', ['route', 'show'])
            .timeout(const Duration(seconds: 2));
        final v6 = await Process.run('ip', ['-6', 'route', 'show'])
            .timeout(const Duration(seconds: 2));
        final list = [
          ...SystemParsers.parseIpRoute(v4.stdout.toString(), isIpv6: false),
          ...SystemParsers.parseIpRoute(v6.stdout.toString(), isIpv6: true),
        ];
        final note = list.isEmpty && PlatformInfo.isAndroid
            ? 'Android 11+ 非 root 环境下 SELinux 可能限制读取 ip route'
            : null;
        return (routes: list, note: note);
      }
    } catch (e) {
      return (routes: const <RouteEntry>[], note: '读取路由表失败：$e');
    }
    return (routes: const <RouteEntry>[], note: null);
  }

  static Future<RouteLookupResult> lookupRoute(String rawQuery) async {
    final clean = AddressConverter.parseHostPort(rawQuery).host;
    if (!AddressConverter.isSafeHostArg(clean)) {
      return RouteLookupResult(query: rawQuery, error: '请输入有效的 IP 地址或域名');
    }
    if (!PlatformInfo.canReadFullRoutes) {
      return RouteLookupResult(query: clean, error: '当前平台不支持系统路由命中查询');
    }

    String target = clean;
    String? resolved;
    if (InternetAddress.tryParse(clean) == null) {
      try {
        final addrs = await InternetAddress.lookup(clean)
            .timeout(const Duration(seconds: 3));
        if (addrs.isNotEmpty) {
          resolved = addrs.first.address;
          target = resolved;
        }
      } catch (_) {}
    } else {
      resolved = clean;
    }

    try {
      if (PlatformInfo.isMacOS) {
        final isV6 = target.contains(':');
        final res = await Process.run('/sbin/route', [
          '-n', 'get', if (isV6) '-inet6', target,
        ]).timeout(const Duration(seconds: 2));
        final out = '${res.stdout}\n${res.stderr}';
        return SystemParsers.parseMacRouteGet(clean, resolved, out);
      }
      if (PlatformInfo.isLinux || PlatformInfo.isAndroid) {
        final res = await Process.run('ip', ['route', 'get', target])
            .timeout(const Duration(seconds: 2));
        final out = res.stdout.toString().trim();
        final gw = RegExp(r'via\s+(\S+)').firstMatch(out)?.group(1);
        final iface = RegExp(r'dev\s+(\S+)').firstMatch(out)?.group(1);
        if (iface == null) {
          return RouteLookupResult(query: clean, resolvedIp: resolved, error: out);
        }
        return RouteLookupResult(
          query: clean,
          resolvedIp: resolved,
          destination: target,
          gateway: gw ?? '直连',
          interfaceName: iface,
          isDirect: gw == null,
        );
      }
      if (PlatformInfo.isWindows) {
        // Use Find-NetRoute via PowerShell on Windows 10/11 (force UTF-8 + auto-decode bytes for Chinese adapter names).
        final safeIp = resolved ?? target;
        final res = await Process.run(
          'powershell',
          [
            '-NoProfile',
            '-Command',
            '[Console]::OutputEncoding=[System.Text.Encoding]::UTF8; Find-NetRoute -RemoteIPAddress "$safeIp" | Select-Object -First 1 DestinationPrefix,NextHop,InterfaceAlias | ConvertTo-Json',
          ],
          stdoutEncoding: null,
          stderrEncoding: null,
        ).timeout(const Duration(seconds: 4));
        final out = TextEncodingUtils.decodeProcessOutput(res.stdout);
        final dest = RegExp(r'"DestinationPrefix"\s*:\s*"([^"]+)"').firstMatch(out)?.group(1);
        final gw = RegExp(r'"NextHop"\s*:\s*"([^"]+)"').firstMatch(out)?.group(1);
        final iface = RegExp(r'"InterfaceAlias"\s*:\s*"([^"]+)"').firstMatch(out)?.group(1);
        if (dest != null || iface != null) {
          final isDirect = gw == null || gw == '0.0.0.0' || gw == '::';
          return RouteLookupResult(
            query: clean,
            resolvedIp: resolved,
            destination: dest ?? 'default',
            gateway: isDirect ? '直连' : gw,
            interfaceName: iface ?? '—',
            isDirect: isDirect,
          );
        }
        return RouteLookupResult(query: clean, resolvedIp: resolved, error: '未能匹配路由规则');
      }
    } catch (e) {
      return RouteLookupResult(query: clean, resolvedIp: resolved, error: '$e');
    }
    return RouteLookupResult(query: clean, resolvedIp: resolved, error: '不支持的平台');
  }

  static Future<({List<ListeningPort> ports, String? error})> loadListeningPorts() async {
    if (!PlatformInfo.canReadListeningPorts) {
      return (ports: const <ListeningPort>[], error: '本机监听端口与进程查看仅支持 Windows / macOS / Linux 桌面端');
    }
    try {
      if (PlatformInfo.isMacOS) {
        final tcp = await Process.run('/usr/sbin/lsof', ['-nP', '-iTCP', '-sTCP:LISTEN'])
            .timeout(const Duration(seconds: 3));
        return (ports: SystemParsers.parseLsofListening(tcp.stdout.toString()), error: null);
      }
      if (PlatformInfo.isWindows) {
        final res = await Process.run('netstat', ['-ano'])
            .timeout(const Duration(seconds: 3));
        return (ports: SystemParsers.parseWindowsNetstat(res.stdout.toString()), error: null);
      }
      if (PlatformInfo.isLinux) {
        final res = await Process.run('lsof', ['-nP', '-iTCP', '-sTCP:LISTEN'])
            .timeout(const Duration(seconds: 3));
        return (ports: SystemParsers.parseLsofListening(res.stdout.toString()), error: null);
      }
    } catch (e) {
      return (ports: const <ListeningPort>[], error: '读取监听端口失败：$e');
    }
    return (ports: const <ListeningPort>[], error: null);
  }
}

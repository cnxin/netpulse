import '../models/network_models.dart';
import 'address_converter.dart';

/// Pure-Dart parsers for standard OS networking command outputs
/// (macOS, Windows, Linux/Android). Isolated for easy unit testing.

class SystemParsers {
  /// Parses `arp -a` / `arp -an` (macOS/Linux/Windows) into `ip -> MAC (XX:XX:XX:XX:XX:XX)`.
  static Map<String, String> parseArpTable(String output) {
    final map = <String, String>{};
    for (final line in output.split(RegExp(r'\r?\n'))) {
      final ipMatch = RegExp(r'\b(\d{1,3}(?:\.\d{1,3}){3})\b').firstMatch(line);
      if (ipMatch == null) continue;
      final macMatch = RegExp(
        r'\b([0-9a-fA-F]{1,2}(?:[:-][0-9a-fA-F]{1,2}){5})\b',
      ).firstMatch(line);
      if (macMatch == null) continue;
      final parts = macMatch.group(1)!.split(RegExp(r'[:-]'));
      if (parts.length != 6) continue;
      final norm = parts.map((p) => p.padLeft(2, '0').toUpperCase()).join(':');
      if (norm == 'FF:FF:FF:FF:FF:FF' || norm == '00:00:00:00:00:00') continue;
      map[ipMatch.group(1)!] = norm;
    }
    return map;
  }

  /// Parses `arp -a` hostnames when present (e.g. `router.lan (192.168.1.1) at ...`).
  static Map<String, String> parseArpHostnames(String output) {
    final map = <String, String>{};
    final re = RegExp(r'^([^\s?()]+)\s+\((\d{1,3}(?:\.\d{1,3}){3})\)');
    for (final line in output.split(RegExp(r'\r?\n'))) {
      final m = re.firstMatch(line.trim());
      if (m != null) {
        map[m.group(2)!] = m.group(1)!;
      }
    }
    return map;
  }

  /// Parses `ndp -an` / `ip -6 neigh` into `mac -> ipv6`.
  static Map<String, String> parseNdpByMac(String output) {
    final map = <String, String>{};
    for (final line in output.split(RegExp(r'\r?\n'))) {
      final t = line.trim();
      if (t.isEmpty || t.startsWith('Neighbor')) continue;
      final tokens = t.split(RegExp(r'\s+'));
      if (tokens.length < 2) continue;
      final ip = tokens[0].split('%').first;
      if (!ip.contains(':')) continue;
      final macMatch = RegExp(
        r'\b([0-9a-fA-F]{1,2}(?:[:-][0-9a-fA-F]{1,2}){5})\b',
      ).firstMatch(t);
      if (macMatch == null) continue;
      final norm = AddressConverter.normalizeMac(
        macMatch.group(1)!.split(RegExp(r'[:-]')).map((p) => p.padLeft(2, '0')).join(':'),
      );
      if (norm != null) {
        // Prefer non-link-local GUA over fe80::
        final existing = map[norm];
        if (existing == null || (existing.startsWith('fe80') && !ip.startsWith('fe80'))) {
          map[norm] = ip;
        }
      }
    }
    return map;
  }

  /// Parses macOS/BSD `netstat -rn` output (both IPv4 and IPv6 sections).
  static List<RouteEntry> parseMacNetstatRoutes(String output) {
    final out = <RouteEntry>[];
    var section = '';
    for (final rawLine in output.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('Internet6:')) {
        section = 'v6';
        continue;
      }
      if (line.startsWith('Internet:')) {
        section = 'v4';
        continue;
      }
      if (line.startsWith('Destination') || line.startsWith('Routing tables')) {
        continue;
      }
      if (section != 'v4' && section != 'v6') continue;

      final cols = line.split(RegExp(r'\s+'));
      if (cols.length < 4) continue;
      final dest = cols[0];
      final gw = cols[1];
      final flags = cols[2];
      final iface = cols[3];
      final isV6 = section == 'v6';
      final isDirect = gw.startsWith('link#') || gw == dest || gw.startsWith('utun') || gw.startsWith('lo');
      final isTunnel = iface.startsWith('utun') || iface.startsWith('tun') || iface.startsWith('ppp') || iface.startsWith('wg');
      final isDefault = dest == 'default' || dest == '0.0.0.0/0' || dest == '::/0';
      final isNoise = iface.startsWith('lo') ||
          dest.startsWith('127') ||
          dest.startsWith('224.') ||
          dest.startsWith('239.') ||
          dest.startsWith('255.255.255.255') ||
          dest.startsWith('169.254') ||
          dest.startsWith('ff01:') ||
          dest.startsWith('ff02:') ||
          dest.startsWith('ff00:') ||
          dest.startsWith('::1') ||
          dest.endsWith('.255') ||
          flags.contains('m');

      final type = isDefault
          ? '默认路由'
          : isTunnel
              ? '隧道分流'
              : iface.startsWith('lo')
                  ? '回环'
                  : (flags.contains('m') || dest.startsWith('224.') || dest.startsWith('ff'))
                      ? '组播'
                      : isDirect
                          ? '直连网段'
                          : flags.contains('H')
                              ? '主机路由'
                              : '静态路由';

      out.add(RouteEntry(
        destination: isDefault ? (isV6 ? 'default (::/0)' : 'default (0.0.0.0/0)') : dest,
        gateway: gw,
        interfaceName: iface,
        flags: flags,
        type: type,
        isIpv6: isV6,
        isDirect: isDirect,
        isNoise: isNoise,
        isTunnel: isTunnel,
        note: _routeNote(dest, isDefault, isTunnel, isDirect, iface),
      ));
    }
    return out;
  }

  /// Parses Windows `route print` (locale-independent numeric row matching).
  static List<RouteEntry> parseWindowsRoutePrint(String output) {
    final out = <RouteEntry>[];
    final v4Re = RegExp(
      r'^\s*(\d{1,3}(?:\.\d{1,3}){3})\s+(\d{1,3}(?:\.\d{1,3}){3})\s+(\S+)\s+(\d{1,3}(?:\.\d{1,3}){3})\s+(\d+)\s*$',
    );
    for (final line in output.split(RegExp(r'\r?\n'))) {
      final m = v4Re.firstMatch(line);
      if (m == null) continue;
      final net = m.group(1)!;
      final mask = m.group(2)!;
      final gw = m.group(3)!;
      final iface = m.group(4)!;
      final metric = m.group(5)!;
      final isDefault = net == '0.0.0.0' && mask == '0.0.0.0';
      final isDirect = !RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}$').hasMatch(gw);
      final isNoise = net.startsWith('127.') ||
          net.startsWith('224.') ||
          net == '255.255.255.255' ||
          net.startsWith('169.254.');
      final dest = isDefault ? 'default (0.0.0.0/0)' : '$net ($mask)';
      out.add(RouteEntry(
        destination: dest,
        gateway: isDirect ? '直连' : gw,
        interfaceName: iface,
        flags: isDefault ? 'UG' : (isDirect ? 'U' : 'UGS'),
        type: isDefault ? '默认路由' : (isDirect ? '直连网段' : '静态路由'),
        isIpv6: false,
        isDirect: isDirect,
        isNoise: isNoise,
        metric: metric,
        note: _routeNote(net, isDefault, false, isDirect, iface),
      ));
    }
    return out;
  }

  /// Parses Linux/Android `ip route` output.
  static List<RouteEntry> parseIpRoute(String output, {bool isIpv6 = false}) {
    final out = <RouteEntry>[];
    for (final raw in output.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final tokens = line.split(RegExp(r'\s+'));
      final dest = tokens.first;
      String gw = '直连';
      String iface = '—';
      String? metric;
      var isDirect = true;
      for (var i = 1; i < tokens.length - 1; i++) {
        if (tokens[i] == 'via') {
          gw = tokens[i + 1];
          isDirect = false;
        } else if (tokens[i] == 'dev') {
          iface = tokens[i + 1];
        } else if (tokens[i] == 'metric') {
          metric = tokens[i + 1];
        }
      }
      final isDefault = dest == 'default' || dest == '0.0.0.0/0' || dest == '::/0';
      final isTunnel = iface.startsWith('tun') || iface.startsWith('wg') || iface.startsWith('utun');
      final isNoise = iface == 'lo' || dest.startsWith('169.254') || dest.startsWith('ff00:');
      out.add(RouteEntry(
        destination: isDefault ? (isIpv6 ? 'default (::/0)' : 'default (0.0.0.0/0)') : dest,
        gateway: gw,
        interfaceName: iface,
        flags: isDefault ? 'UG' : (isDirect ? 'U' : 'UGS'),
        type: isDefault ? '默认路由' : (isTunnel ? '隧道分流' : (isDirect ? '直连网段' : '静态路由')),
        isIpv6: isIpv6,
        isDirect: isDirect,
        isNoise: isNoise,
        isTunnel: isTunnel,
        metric: metric,
      ));
    }
    return out;
  }

  static String? _routeNote(String dest, bool isDefault, bool isTunnel, bool isDirect, String iface) {
    if (isDefault) return '主默认出口';
    if (dest.startsWith('198.18')) return 'Fake-IP / 透明代理段';
    if (dest.startsWith('100.64')) return 'CGNAT / 组网段';
    if (isTunnel) return '经隧道接口 $iface';
    if (iface.startsWith('lo') || dest.startsWith('127')) return '本机回环';
    if (dest.startsWith('224.') || dest.startsWith('ff')) return '系统组播';
    if (dest.startsWith('255.')) return '局域网广播';
    if (isDirect) return '二层直连子网';
    return null;
  }

  /// Parses macOS `route -n get <target>` output.
  static RouteLookupResult parseMacRouteGet(String query, String? resolvedIp, String output) {
    String? getField(String key) {
      final m = RegExp('^\\s*$key:\\s*(.+)\$', multiLine: true).firstMatch(output);
      return m?.group(1)?.trim();
    }

    final dest = getField('destination');
    final gw = getField('gateway');
    final iface = getField('interface');
    final flags = getField('flags')?.replaceAll(RegExp(r'[<>]'), '').replaceAll(',', '');
    if (iface == null && dest == null) {
      return RouteLookupResult(
        query: query,
        resolvedIp: resolvedIp,
        error: output.trim().isEmpty ? '未命中任何路由规则' : output.trim(),
      );
    }
    final isDirect = gw == null || gw.startsWith('link#');
    return RouteLookupResult(
      query: query,
      resolvedIp: resolvedIp,
      destination: dest ?? 'default',
      gateway: gw ?? '直连',
      interfaceName: iface ?? '—',
      flags: flags ?? '',
      isDirect: isDirect,
    );
  }

  /// Parses macOS `lsof -nP -iTCP -sTCP:LISTEN` and `lsof -nP -iUDP`.
  static List<ListeningPort> parseLsofListening(String output) {
    final out = <ListeningPort>[];
    final seen = <String>{};
    for (final line in output.split(RegExp(r'\r?\n'))) {
      final t = line.trim();
      if (t.isEmpty || t.startsWith('COMMAND')) continue;
      final cols = t.split(RegExp(r'\s+'));
      if (cols.length < 9) continue;
      final proc = cols[0].replaceAll(r'\x20', ' ');
      final pid = cols[1];
      final proto = cols[7]; // TCP or UDP
      final nameField = cols[8]; // e.g. *:5173 or 127.0.0.1:8080 or [::1]:3000
      final state = cols.length > 9 ? cols[9].replaceAll(RegExp(r'[()]'), '') : (proto == 'UDP' ? 'UNCONN' : 'LISTEN');
      if (proto == 'TCP' && state != 'LISTEN') continue;
      final idx = nameField.lastIndexOf(':');
      if (idx == -1) continue;
      final addr = nameField.substring(0, idx);
      final port = int.tryParse(nameField.substring(idx + 1).split('->').first);
      if (port == null) continue;
      final key = '$proto|$addr|$port|$pid';
      if (seen.add(key)) {
        out.add(ListeningPort(
          protocol: proto,
          localAddress: addr,
          port: port,
          state: state,
          pid: pid,
          processName: proc,
        ));
      }
    }
    out.sort((a, b) => a.port.compareTo(b.port));
    return out;
  }

  /// Parses Windows `netstat -ano` output.
  static List<ListeningPort> parseWindowsNetstat(String output) {
    final out = <ListeningPort>[];
    for (final line in output.split(RegExp(r'\r?\n'))) {
      final t = line.trim();
      final cols = t.split(RegExp(r'\s+'));
      if (cols.length < 4) continue;
      final proto = cols[0].toUpperCase();
      if (proto != 'TCP' && proto != 'UDP') continue;
      final local = cols[1];
      final isTcp = proto == 'TCP';
      final state = isTcp ? cols[3] : 'LISTEN';
      final pid = isTcp ? (cols.length >= 5 ? cols[4] : '?') : cols[3];
      if (isTcp && state.toUpperCase() != 'LISTENING') continue;
      final idx = local.lastIndexOf(':');
      if (idx == -1) continue;
      final addr = local.substring(0, idx);
      final port = int.tryParse(local.substring(idx + 1));
      if (port == null) continue;
      out.add(ListeningPort(
        protocol: proto,
        localAddress: addr,
        port: port,
        state: 'LISTEN',
        pid: pid,
        processName: 'PID $pid',
      ));
    }
    out.sort((a, b) => a.port.compareTo(b.port));
    return out;
  }

  /// Parses one single-shot `ping` stdout across macOS, Linux/Android, and Windows.
  static ({double? rttMs, int? ttl, String? resolvedIp}) parsePingLine(String output) {
    final ipMatch = RegExp(r'\(([0-9a-fA-F.:]+)\)').firstMatch(output) ??
        RegExp(r'\[([0-9a-fA-F.:]+)\]').firstMatch(output);
    final rttMatch = RegExp(r'(?:time|时间)[=<]\s*([0-9.]+)\s*ms', caseSensitive: false)
        .firstMatch(output);
    final ttlMatch = RegExp(r'ttl=(\d+)', caseSensitive: false).firstMatch(output);
    return (
      rttMs: double.tryParse(rttMatch?.group(1) ?? ''),
      ttl: int.tryParse(ttlMatch?.group(1) ?? ''),
      resolvedIp: ipMatch?.group(1),
    );
  }

  /// Extracts DNS servers from macOS `scutil --dns`.
  static List<String> parseScutilDns(String output) {
    final out = <String>{};
    final re = RegExp(r'nameserver\[\d+\]\s*:\s*([0-9a-fA-F.:]+)');
    for (final m in re.allMatches(output)) {
      out.add(m.group(1)!);
      if (out.length >= 6) break;
    }
    return out.toList();
  }
}

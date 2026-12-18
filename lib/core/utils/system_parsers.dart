import '../models/batch2_models.dart';
import '../models/batch3_models.dart';
import '../models/network_models.dart';
import '../models/v2_models.dart';
import 'address_converter.dart';
import 'wifi_math.dart';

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

  /// Parses macOS/Linux `lsof -nP -iTCP -iUDP` output for active connections.
  static List<ActiveConnection> parseLsofConnections(String output) {
    final out = <ActiveConnection>[];
    final seen = <String>{};
    for (final line in output.split(RegExp(r'\r?\n'))) {
      final t = line.trim();
      if (t.isEmpty || t.startsWith('COMMAND')) continue;
      final cols = t.split(RegExp(r'\s+'));
      if (cols.length < 9) continue;
      final proc = cols[0].replaceAll(r'\x20', ' ');
      final pid = cols[1];
      final proto = cols[7].toUpperCase();
      if (proto != 'TCP' && proto != 'UDP') continue;
      final nameField = cols[8];
      final state = cols.length > 9
          ? cols[9].replaceAll(RegExp(r'[()]'), '').toUpperCase()
          : (proto == 'UDP' ? 'UDP' : '');
      if (state == 'LISTEN') continue;
      final arrow = nameField.indexOf('->');
      if (arrow < 0 && proto == 'UDP' && nameField.startsWith('*:')) continue;
      final local = arrow >= 0 ? nameField.substring(0, arrow) : nameField;
      final remote = arrow >= 0 ? nameField.substring(arrow + 2) : '*:*';
      final key = '$proto|$local|$remote|$pid|$state';
      if (seen.add(key)) {
        out.add(ActiveConnection(
          protocol: proto,
          localAddress: local,
          remoteAddress: remote,
          state: state.isEmpty ? 'OPEN' : state,
          pid: pid,
          processName: proc,
        ));
      }
    }
    int rank(String s) => switch (s) {
          'ESTABLISHED' => 0,
          'SYN_SENT' => 1,
          'CLOSE_WAIT' => 2,
          'TIME_WAIT' => 3,
          _ => 4,
        };
    out.sort((a, b) {
      final r = rank(a.state).compareTo(rank(b.state));
      return r != 0 ? r : a.processName.toLowerCase().compareTo(b.processName.toLowerCase());
    });
    return out;
  }

  /// Parses Windows `netstat -ano` output for non-listening active connections.
  static List<ActiveConnection> parseWindowsActiveNetstat(String output) {
    final out = <ActiveConnection>[];
    for (final line in output.split(RegExp(r'\r?\n'))) {
      final cols = line.trim().split(RegExp(r'\s+'));
      if (cols.length < 4) continue;
      final proto = cols[0].toUpperCase();
      if (proto != 'TCP' && proto != 'UDP') continue;
      final local = cols[1];
      final remote = cols[2];
      final isTcp = proto == 'TCP';
      final state = isTcp ? cols[3].toUpperCase() : 'UDP';
      final pid = isTcp ? (cols.length >= 5 ? cols[4] : '?') : cols[3];
      if (isTcp && state == 'LISTENING') continue;
      out.add(ActiveConnection(
        protocol: proto,
        localAddress: local,
        remoteAddress: remote,
        state: state,
        pid: pid,
        processName: 'PID $pid',
      ));
    }
    int rank(String s) => switch (s) {
          'ESTABLISHED' => 0,
          'SYN_SENT' => 1,
          'CLOSE_WAIT' => 2,
          'TIME_WAIT' => 3,
          _ => 4,
        };
    out.sort((a, b) => rank(a.state).compareTo(rank(b.state)));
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

  /// Parses one hop line from `traceroute -n` (macOS/Linux) or `tracert -d` (Windows, incl. Chinese `毫秒`).
  static ({int hop, String? ip, List<double> rttsMs, bool isTimeout})?
      parseTracerouteLine(String line) {
    final t = line.trim();
    if (t.isEmpty) return null;
    final hopMatch = RegExp(r'^(\d{1,2})\s+(.*)$').firstMatch(t);
    if (hopMatch == null) return null;
    final hop = int.tryParse(hopMatch.group(1)!);
    if (hop == null || hop <= 0 || hop > 64) return null;
    final rest = hopMatch.group(2)!.trim();
    final rttRe = RegExp(r'(?:<)?([0-9]+(?:\.[0-9]+)?)\s*(?:ms|毫秒|\uFFFD+)', caseSensitive: false);
    if (rest.startsWith('*') && !rttRe.hasMatch(rest)) {
      return (hop: hop, ip: null, rttsMs: const [], isTimeout: true);
    }
    final ipMatch = RegExp(r'\b(\d{1,3}(?:\.\d{1,3}){3})\b').firstMatch(rest) ??
        RegExp(r'([0-9a-fA-F:]*:[0-9a-fA-F:]*:[0-9a-fA-F:]*)').firstMatch(rest);
    final rtts = <double>[];
    for (final m in rttRe.allMatches(rest)) {
      final v = double.tryParse(m.group(1)!);
      if (v != null) rtts.add(v);
    }
    if (ipMatch == null && rtts.isEmpty) {
      if (rest.contains('*') || rest.toLowerCase().contains('timed out') || rest.contains('超时')) {
        return (hop: hop, ip: null, rttsMs: const [], isTimeout: true);
      }
      return null;
    }
    return (hop: hop, ip: ipMatch?.group(1), rttsMs: rtts, isTimeout: ipMatch == null);
  }

  /// Parses single-TTL `ping -n -c 1 -t <ttl>` output (Android/Linux fallback).
  /// Returns wire status: `reply` | `ttl_exceeded` | `dest_unreach` | `timeout`.
  static ({String status, String? ip, double? rttMs}) parsePingHopOutput(
    String output,
    String targetIp,
  ) {
    final v4Re = RegExp(r'\b(\d{1,3}(?:\.\d{1,3}){3})\b');
    final v6Re = RegExp(r'([0-9a-fA-F]*:[0-9a-fA-F:]*:[0-9a-fA-F:]*)');
    final timeRe = RegExp(r'time[=<]\s*([0-9]+(?:\.[0-9]+)?)\s*ms', caseSensitive: false);

    String? extractIp(String line) {
      final m4 = v4Re.firstMatch(line);
      if (m4 != null) return m4.group(1);
      final m6 = v6Re.firstMatch(line);
      if (m6 != null) {
        final raw = m6.group(1)!.replaceAll(RegExp(r':$'), '');
        if (raw.contains(':')) return raw;
      }
      return null;
    }

    for (final rawLine in output.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final lower = line.toLowerCase();
      if (lower.startsWith('ping ') ||
          lower.startsWith('ping6 ') ||
          lower.startsWith('---') ||
          lower.startsWith('rtt ') ||
          lower.startsWith('round-trip ')) {
        continue;
      }
      final ip = extractIp(line);
      final rtt = double.tryParse(timeRe.firstMatch(line)?.group(1) ?? '');
      if (lower.contains('time to live exceeded') ||
          lower.contains('hop limit exceeded') ||
          lower.contains('time exceeded')) {
        return (status: 'ttl_exceeded', ip: ip, rttMs: rtt);
      }
      if (lower.contains('bytes from') || (rtt != null && ip != null)) {
        return (status: 'reply', ip: ip ?? targetIp, rttMs: rtt);
      }
      if (lower.contains('unreachable')) {
        return (status: 'dest_unreach', ip: ip, rttMs: rtt);
      }
    }
    return (status: 'timeout', ip: null, rttMs: null);
  }

  /// Parses `/etc/hosts` or Windows `hosts` file into active & commented IP entries.
  static List<HostEntry> parseHostsFile(String content) {
    final out = <HostEntry>[];
    final lines = content.split(RegExp(r'\r?\n'));
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i].trim();
      if (line.isEmpty) continue;
      var enabled = true;
      if (line.startsWith('#')) {
        enabled = false;
        line = line.replaceFirst(RegExp(r'^#+\s*'), '');
      }
      String? comment;
      final hashIdx = line.indexOf('#');
      if (hashIdx != -1) {
        comment = line.substring(hashIdx + 1).trim();
        line = line.substring(0, hashIdx).trim();
      }
      final parts = line.split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
      if (parts.length < 2) continue;
      final ip = parts.first;
      final isIp = RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}$').hasMatch(ip) ||
          (ip.contains(':') && RegExp(r'^[0-9a-fA-F:]+$').hasMatch(ip));
      if (!isIp) continue;
      out.add(HostEntry(
        lineNumber: i + 1,
        ip: ip,
        hostnames: parts.sublist(1),
        enabled: enabled,
        comment: comment?.isEmpty == true ? null : comment,
      ));
    }
    return out;
  }

  /// Aggregates total RX/TX bytes from macOS `netstat -ibn` across non-loopback Link# rows.
  static ({int rx, int tx})? parseMacNetstatIbn(String output) {
    var rx = 0;
    var tx = 0;
    var seen = <String>{};
    for (final line in output.split(RegExp(r'\r?\n'))) {
      final t = line.trim();
      if (t.isEmpty || t.startsWith('Name')) continue;
      final cols = t.split(RegExp(r'\s+'));
      if (cols.length < 10) continue;
      final name = cols[0];
      final net = cols[2];
      if (name.startsWith('lo') || !net.startsWith('<Link#')) continue;
      if (!seen.add(name)) continue;
      // With or without MAC address column: take the 4th-from-last (Ibytes) and 1st-from-last (Obytes) when Coll omitted,
      // standard macOS columns: Name Mtu Network [Address] Ipkts Ierrs Ibytes Opkts Oerrs Obytes Coll
      final ib = int.tryParse(cols[cols.length - 5]);
      final ob = int.tryParse(cols[cols.length - 2]);
      if (ib != null && ob != null) {
        rx += ib;
        tx += ob;
      }
    }
    return seen.isEmpty ? null : (rx: rx, tx: tx);
  }

  /// Aggregates total RX/TX bytes from Linux/Android `/proc/net/dev`.
  static ({int rx, int tx})? parseProcNetDev(String content) {
    var rx = 0;
    var tx = 0;
    var found = false;
    for (final line in content.split(RegExp(r'\r?\n'))) {
      final idx = line.indexOf(':');
      if (idx == -1) continue;
      final name = line.substring(0, idx).trim();
      if (name == 'lo' || name.isEmpty) continue;
      final nums = line.substring(idx + 1).trim().split(RegExp(r'\s+'));
      if (nums.length < 9) continue;
      final ib = int.tryParse(nums[0]);
      final ob = int.tryParse(nums[8]);
      if (ib != null && ob != null) {
        rx += ib;
        tx += ob;
        found = true;
      }
    }
    return found ? (rx: rx, tx: tx) : null;
  }

  /// Parses Windows `netstat -e` first two byte counters (locale-independent).
  static ({int rx, int tx})? parseWindowsNetstatE(String output) {
    for (final line in output.split(RegExp(r'\r?\n'))) {
      final m = RegExp(r'^\s*\S+\s+(\d{4,})\s+(\d{4,})\s*$').firstMatch(line);
      if (m != null) {
        final rx = int.tryParse(m.group(1)!);
        final tx = int.tryParse(m.group(2)!);
        if (rx != null && tx != null) return (rx: rx, tx: tx);
      }
    }
    return null;
  }

  /// Computes a diff between two routing table snapshots (ignoring noise entries by default).
  static RouteDiffResult diffRoutes(
    List<RouteEntry> before,
    List<RouteEntry> after,
    DateTime snapshotAt, {
    bool ignoreNoise = true,
  }) {
    String idOf(RouteEntry r) => '${r.isIpv6 ? "6" : "4"}|${r.destination}|${r.interfaceName}';
    final bMap = <String, RouteEntry>{};
    for (final r in before) {
      if (ignoreNoise && r.isNoise) continue;
      bMap[idOf(r)] = r;
    }
    final aMap = <String, RouteEntry>{};
    for (final r in after) {
      if (ignoreNoise && r.isNoise) continue;
      aMap[idOf(r)] = r;
    }
    final added = <RouteEntry>[];
    final removed = <RouteEntry>[];
    final changed = <RouteChange>[];

    for (final e in aMap.entries) {
      final prev = bMap[e.key];
      if (prev == null) {
        added.add(e.value);
      } else if (prev.gateway != e.value.gateway || prev.flags != e.value.flags) {
        changed.add(RouteChange(before: prev, after: e.value));
      }
    }
    for (final e in bMap.entries) {
      if (!aMap.containsKey(e.key)) {
        removed.add(e.value);
      }
    }
    return RouteDiffResult(
      snapshotAt: snapshotAt,
      added: added,
      removed: removed,
      changed: changed,
    );
  }

  /// Detects IP-to-multiple-MAC conflicts, multi-IP-sharing-one-MAC notices,
  /// and baseline gateway/host MAC changes from raw `arp -a` output.
  static List<ArpAnomaly> detectArpAnomalies(
    String rawArpOutput, {
    Map<String, String>? baselineIpToMac,
    String? gatewayIp,
  }) {
    final macsByIp = <String, Set<String>>{};
    final ipsByMac = <String, Set<String>>{};
    for (final line in rawArpOutput.split(RegExp(r'\r?\n'))) {
      final ip = RegExp(r'\b(\d{1,3}(?:\.\d{1,3}){3})\b').firstMatch(line)?.group(1);
      final mac = RegExp(r'\b([0-9a-fA-F]{1,2}(?:[:-][0-9a-fA-F]{1,2}){5})\b').firstMatch(line)?.group(1);
      if (ip == null || mac == null) continue;
      final norm = mac.split(RegExp(r'[:-]')).map((p) => p.padLeft(2, '0').toUpperCase()).join(':');
      if (norm == 'FF:FF:FF:FF:FF:FF' || norm == '00:00:00:00:00:00') continue;
      macsByIp.putIfAbsent(ip, () => <String>{}).add(norm);
      ipsByMac.putIfAbsent(norm, () => <String>{}).add(ip);
    }

    final anomalies = <ArpAnomaly>[];
    for (final e in macsByIp.entries) {
      if (e.value.length > 1) {
        anomalies.add(ArpAnomaly(
          severity: 'err',
          title: 'IP 冲突 / 疑似 ARP 异常：${e.key}',
          detail: '同一 IP 对应多个 MAC：${e.value.join(", ")}',
        ));
      }
      if (baselineIpToMac != null && baselineIpToMac.containsKey(e.key)) {
        final prev = baselineIpToMac[e.key]!;
        if (!e.value.contains(prev)) {
          final isGw = gatewayIp != null && e.key == gatewayIp;
          anomalies.add(ArpAnomaly(
            severity: 'err',
            title: isGw ? '警告：网关 MAC 发生变化！' : '设备 MAC 变更：${e.key}',
            detail: '基线 $prev → 当前 ${e.value.join(", ")}',
          ));
        }
      }
    }
    for (final e in ipsByMac.entries) {
      if (e.value.length > 1) {
        anomalies.add(ArpAnomaly(
          severity: 'warn',
          title: '多 IP 共享同一 MAC：${e.key}',
          detail: '关联 IP：${e.value.join(", ")}（常见于虚拟化/双 IP/网关）',
        ));
      }
    }
    return anomalies;
  }

  /// Parses Windows `netsh wlan show interfaces` output (English or Chinese UTF-8).
  static WifiInfo? parseWindowsWlan(String output) {
    String? pick(List<String> keys) {
      for (final k in keys) {
        final m = RegExp('^\\s*${RegExp.escape(k)}\\s*[:：]\\s*(.+)\$', multiLine: true, caseSensitive: false)
            .firstMatch(output);
        if (m != null) {
          final v = m.group(1)!.trim();
          if (v.isNotEmpty) return v;
        }
      }
      return null;
    }

    final ssid = pick(['SSID']);
    final sigStr = pick(['Signal', '信号'])?.replaceAll('%', '').trim();
    final sig = int.tryParse(sigStr ?? '');
    final chRaw = pick(['Channel', '信道']);
    final chNum = WifiMath.parseChannelNumber(chRaw);
    if ((ssid == null || ssid.isEmpty) && sig == null && chNum == null) return null;
    final bandRaw = pick(['Band', '频段']);
    final band = WifiMath.normalizeBand(bandRaw, channel: chNum);
    final freqMhz = (chNum != null && band != '未知') ? WifiMath.channelToFrequency(chNum, band) : null;
    return WifiInfo(
      ssid: ssid,
      bssid: pick(['BSSID', 'AP BSSID']),
      signalPercent: sig,
      rssiDbm: sig != null ? WifiMath.percentToRssi(sig) : null,
      channel: chRaw,
      channelNumber: chNum,
      frequencyMhz: freqMhz,
      band: band == '未知' ? null : band,
      phyMode: pick(['Radio type', '无线电类型']),
      rxRateMbps: pick(['Receive rate (Mbps)', '接收速率 (Mbps)', '接收速率(Mbps)']),
      txRateMbps: pick(['Transmit rate (Mbps)', '传输速率 (Mbps)', '传输速率(Mbps)']),
      security: pick(['Authentication', '身份验证']),
      interfaceName: pick(['Name', '名称']),
      source: 'netsh',
      sampledAt: DateTime.now(),
    );
  }

  /// Parses Windows `netsh wlan show networks mode=bssid` output into per-BSSID entries.
  static List<WifiNetwork> parseWindowsWlanScan(String output, {String? currentBssid}) {
    final out = <WifiNetwork>[];
    String? curSsid;
    String? curAuth;
    String? bssid;
    int? signalPct;
    String? phy;
    int? channel;
    String? bandRaw;

    void flushBssid() {
      if (bssid == null) return;
      final norm = bssid!.trim().replaceAll('-', ':').toUpperCase();
      final band = WifiMath.normalizeBand(bandRaw, channel: channel);
      final freq = (channel != null && band != '未知') ? WifiMath.channelToFrequency(channel!, band) : null;
      final isHidden = curSsid == null || curSsid.isEmpty;
      out.add(WifiNetwork(
        ssid: isHidden ? null : curSsid,
        bssid: norm,
        signalPercent: signalPct,
        rssiDbm: signalPct != null ? WifiMath.percentToRssi(signalPct!) : null,
        channel: channel,
        frequencyMhz: freq,
        band: band,
        phyMode: phy,
        security: curAuth,
        isHidden: isHidden,
        isCurrent: currentBssid != null && norm == currentBssid,
      ));
      bssid = null;
      signalPct = null;
      phy = null;
      channel = null;
      bandRaw = null;
    }

    final ssidRe = RegExp(r'^\s*SSID\s+\d+\s*[:：]\s*(.*)$', caseSensitive: false);
    final bssidRe = RegExp(r'^\s*BSSID\s+\d+\s*[:：]\s*([0-9a-fA-F:.-]+)', caseSensitive: false);
    final authRe = RegExp(r'^\s*(?:Authentication|身份验证)\s*[:：]\s*(.+)$', caseSensitive: false);
    final sigRe = RegExp(r'^\s*(?:Signal|信号)\s*[:：]\s*(\d+)\s*%', caseSensitive: false);
    final phyRe = RegExp(r'^\s*(?:Radio type|无线电类型)\s*[:：]\s*(.+)$', caseSensitive: false);
    final chRe = RegExp(r'^\s*(?:Channel|信道)\s*[:：]\s*(\d+)', caseSensitive: false);
    final bandRe = RegExp(r'^\s*(?:Band|频段)\s*[:：]\s*(.+)$', caseSensitive: false);

    for (final line in output.split(RegExp(r'\r?\n'))) {
      final sm = ssidRe.firstMatch(line);
      if (sm != null) {
        flushBssid();
        curSsid = sm.group(1)!.trim();
        curAuth = null;
        continue;
      }
      final am = authRe.firstMatch(line);
      if (am != null) {
        curAuth = am.group(1)!.trim();
        continue;
      }
      final bm = bssidRe.firstMatch(line);
      if (bm != null) {
        flushBssid();
        bssid = bm.group(1)!.trim();
        continue;
      }
      final sigm = sigRe.firstMatch(line);
      if (sigm != null) {
        signalPct = int.tryParse(sigm.group(1)!);
        continue;
      }
      final pm = phyRe.firstMatch(line);
      if (pm != null) {
        phy = pm.group(1)!.trim();
        continue;
      }
      final cm = chRe.firstMatch(line);
      if (cm != null) {
        channel = int.tryParse(cm.group(1)!);
        continue;
      }
      final bndm = bandRe.firstMatch(line);
      if (bndm != null) {
        bandRaw = bndm.group(1)!.trim();
      }
    }
    flushBssid();
    return out;
  }

  /// Parses macOS `system_profiler SPAirPortDataType` current network block (strictly bounded by indentation).
  static WifiInfo? parseMacAirport(String output) {
    final lines = output.split(RegExp(r'\r?\n'));
    var start = -1;
    var headerIndent = 0;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].trim() == 'Current Network Information:') {
        headerIndent = lines[i].length - lines[i].trimLeft().length;
        // Skip empty/awdl0 blocks whose immediate next non-empty line is `Network Type:` without SSID header
        if (i + 1 < lines.length && lines[i + 1].trim().endsWith(':')) {
          start = i + 1;
          break;
        }
      }
    }
    if (start == -1) return null;

    final ssidLine = lines[start];
    final ssidIndent = ssidLine.length - ssidLine.trimLeft().length;
    if (ssidIndent <= headerIndent) return null;
    final ssidRaw = ssidLine.trim().replaceAll(RegExp(r':$'), '');
    final fields = <String, String>{};
    for (var i = start + 1; i < lines.length; i++) {
      final line = lines[i];
      if (line.trim().isEmpty) continue;
      final indent = line.length - line.trimLeft().length;
      if (indent <= ssidIndent) break;
      final colon = line.indexOf(':');
      if (colon > 0) {
        fields[line.substring(0, colon).trim()] = line.substring(colon + 1).trim();
      }
    }
    if (fields.isEmpty && ssidRaw.isEmpty) return null;

    int? rssi;
    int? noise;
    final sn = fields['Signal / Noise'];
    if (sn != null) {
      final nums = RegExp(r'(-?\d+)\s*dBm').allMatches(sn).map((m) => int.parse(m.group(1)!)).toList();
      if (nums.isNotEmpty) rssi = nums[0];
      if (nums.length > 1) noise = nums[1];
    }
    final chRaw = fields['Channel'];
    final chNum = WifiMath.parseChannelNumber(chRaw);
    final widthMhz = WifiMath.parseChannelWidth(chRaw);
    final band = WifiMath.normalizeBand(chRaw, channel: chNum);
    final freqMhz = (chNum != null && band != '未知') ? WifiMath.channelToFrequency(chNum, band) : null;
    final isRedacted = ssidRaw == '<redacted>';
    return WifiInfo(
      ssid: isRedacted ? null : ssidRaw,
      rssiDbm: rssi,
      noiseDbm: noise,
      channel: chRaw,
      channelNumber: chNum,
      channelWidthMhz: widthMhz,
      frequencyMhz: freqMhz,
      band: band == '未知' ? null : band,
      phyMode: fields['PHY Mode'],
      txRateMbps: fields['Transmit Rate'],
      security: fields['Security'],
      countryCode: fields['Country Code'],
      source: 'system_profiler',
      isRedacted: isRedacted,
      needsLocationPermission: isRedacted,
      note: isRedacted ? 'macOS 14+ 未授予定位权限时系统会隐藏 SSID，其余信道、频宽与信号指标不受影响。' : null,
      sampledAt: DateTime.now(),
    );
  }

  /// Parses macOS `system_profiler SPAirPortDataType` `Other Local Wi-Fi Networks:` entries.
  static List<WifiNetwork> parseMacAirportScan(String output) {
    final out = <WifiNetwork>[];
    final current = parseMacAirport(output);
    if (current != null && current.channelNumber != null) {
      out.add(WifiNetwork(
        ssid: current.ssid,
        rssiDbm: current.rssiDbm,
        noiseDbm: current.noiseDbm,
        channel: current.channelNumber,
        channelWidthMhz: current.channelWidthMhz ?? 20,
        frequencyMhz: current.frequencyMhz,
        band: current.band ?? '未知',
        phyMode: current.phyMode,
        security: current.security,
        isCurrent: true,
        isRedacted: current.isRedacted,
      ));
    }

    final lines = output.split(RegExp(r'\r?\n'));
    var secIdx = -1;
    var secIndent = 0;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].trim() == 'Other Local Wi-Fi Networks:') {
        secIdx = i;
        secIndent = lines[i].length - lines[i].trimLeft().length;
        break;
      }
    }
    if (secIdx == -1) return out;

    String? entrySsid;
    var entryIndent = -1;
    final fields = <String, String>{};
    void flush() {
      if (entrySsid == null) return;
      final chRaw = fields['Channel'];
      final chNum = WifiMath.parseChannelNumber(chRaw);
      final widthMhz = WifiMath.parseChannelWidth(chRaw) ?? 20;
      final band = WifiMath.normalizeBand(chRaw, channel: chNum);
      final freqMhz = (chNum != null && band != '未知') ? WifiMath.channelToFrequency(chNum, band) : null;
      int? rssi;
      int? noise;
      final sn = fields['Signal / Noise'];
      if (sn != null) {
        final nums = RegExp(r'(-?\d+)\s*dBm').allMatches(sn).map((m) => int.parse(m.group(1)!)).toList();
        if (nums.isNotEmpty) rssi = nums[0];
        if (nums.length > 1) noise = nums[1];
      }
      final isRedacted = entrySsid == '<redacted>';
      out.add(WifiNetwork(
        ssid: isRedacted ? null : entrySsid,
        rssiDbm: rssi,
        noiseDbm: noise,
        channel: chNum,
        channelWidthMhz: widthMhz,
        frequencyMhz: freqMhz,
        band: band,
        phyMode: fields['PHY Mode'],
        security: fields['Security'],
        isRedacted: isRedacted,
      ));
      entrySsid = null;
      fields.clear();
    }

    for (var i = secIdx + 1; i < lines.length; i++) {
      final line = lines[i];
      if (line.trim().isEmpty) continue;
      final indent = line.length - line.trimLeft().length;
      if (indent <= secIndent) break;
      final trimmed = line.trim();
      if (trimmed.endsWith(':') && (entryIndent == -1 || indent <= entryIndent)) {
        flush();
        entryIndent = indent;
        entrySsid = trimmed.substring(0, trimmed.length - 1).trim();
      } else if (entrySsid != null) {
        final colon = trimmed.indexOf(':');
        if (colon > 0) {
          fields[trimmed.substring(0, colon).trim()] = trimmed.substring(colon + 1).trim();
        }
      }
    }
    flush();
    return out;
  }

  /// Parses Linux `nmcli -t -f active,ssid,bssid,signal,chan,freq,security dev wifi list` (handles `\:` escapes).
  static List<WifiNetwork> parseNmcliWifiScan(String output) {
    final out = <WifiNetwork>[];
    for (final line in output.split(RegExp(r'\r?\n'))) {
      if (line.trim().isEmpty) continue;
      final cols = <String>[];
      final buf = StringBuffer();
      for (var i = 0; i < line.length; i++) {
        if (line[i] == r'\' && i + 1 < line.length) {
          buf.write(line[i + 1]);
          i++;
        } else if (line[i] == ':') {
          cols.add(buf.toString());
          buf.clear();
        } else {
          buf.write(line[i]);
        }
      }
      cols.add(buf.toString());
      if (cols.length < 7) continue;
      final active = cols[0] == 'yes';
      final ssid = cols[1].trim();
      final bssid = cols[2].trim().toUpperCase();
      final sig = int.tryParse(cols[3].trim());
      final ch = int.tryParse(cols[4].trim());
      final freqMatch = RegExp(r'(\d+)').firstMatch(cols[5]);
      final freq = freqMatch != null ? int.tryParse(freqMatch.group(1)!) : null;
      final sec = cols[6].trim();
      final band = WifiMath.normalizeBand(null, channel: ch, freqMhz: freq);
      out.add(WifiNetwork(
        ssid: ssid.isEmpty ? null : ssid,
        bssid: bssid.isEmpty ? null : bssid,
        signalPercent: sig,
        rssiDbm: sig != null ? WifiMath.percentToRssi(sig) : null,
        channel: ch,
        frequencyMhz: freq,
        band: band,
        security: sec.isEmpty ? '开放' : sec,
        isCurrent: active,
        isHidden: ssid.isEmpty,
      ));
    }
    return out;
  }
}

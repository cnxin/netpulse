import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../data/oui_database.dart';
import '../data/reference_data.dart';
import '../models/batch2_models.dart';
import '../models/network_models.dart';
import '../utils/platform_info.dart';
import '../utils/subnet_math.dart';
import '../utils/system_parsers.dart';
import '../utils/text_encoding.dart';
import 'discovery_service.dart';

class LanScanProgress {
  const LanScanProgress({
    required this.progress,
    required this.stage,
    required this.devices,
    this.done = false,
  });

  final double progress;
  final String stage;
  final List<LanDevice> devices;
  final bool done;
}

class LanScannerService {
  /// 3-stage unprivileged LAN scanner:
  /// 1) Read existing ARP/NDP cache
  /// 2) Concurrent lightweight TCP/ICMP probe across subnet to refresh ARP & measure RTT
  /// 3) Re-read ARP + reverse DNS + offline OUI vendor & device kind inference
  static Stream<LanScanProgress> scanSubnet({
    required String cidr,
    required Set<String> selfIps,
    String? gatewayIp,
    required Set<String> knownKeys,
    int concurrency = 64,
    bool Function()? isCancelled,
  }) async* {
    final hosts = SubnetMath.enumerateHosts(cidr, maxHosts: 1024);
    if (hosts.isEmpty) {
      yield const LanScanProgress(progress: 1, stage: '网段无效', devices: [], done: true);
      return;
    }

    yield const LanScanProgress(
      progress: 0.06,
      stage: '阶段 1/3：读取系统 ARP / NDP 邻居缓存...',
      devices: [],
    );

    final found = <String, LanDevice>{};
    final hostnames = <String, String>{};
    Map<String, String> arp = {};
    Map<String, String> ndpByMac = {};

    if (PlatformInfo.canReadLanMac) {
      final initial = await _readArpAndHostnames();
      arp = initial.$1;
      hostnames.addAll(initial.$2);
      ndpByMac = await _readNdp();
    }

    final subnetSet = hosts.toSet();
    void mergeArp() {
      for (final entry in arp.entries) {
        if (!subnetSet.contains(entry.key)) continue;
        final existing = found[entry.key];
        final mac = entry.value;
        final vendor = lookupOuiVendor(mac);
        found[entry.key] = (existing ?? LanDevice(ip: entry.key)).copyWith(
          mac: mac,
          vendor: vendor,
          ipv6: existing?.ipv6 ?? ndpByMac[mac],
          hostname: existing?.hostname ?? hostnames[entry.key],
          online: true,
          lastSeen: DateTime.now(),
        );
      }
      for (final ip in selfIps) {
        if (subnetSet.contains(ip)) {
          found[ip] = (found[ip] ?? LanDevice(ip: ip)).copyWith(
            isSelf: true,
            rttMs: 0,
            online: true,
            hostname: found[ip]?.hostname ?? Platform.localHostname,
            lastSeen: DateTime.now(),
          );
        }
      }
    }

    mergeArp();
    yield LanScanProgress(
      progress: 0.14,
      stage: '阶段 2/3：并发探测 ${hosts.length} 个地址...',
      devices: _finalize(found, selfIps, gatewayIp, knownKeys),
    );

    // Stage 2: Concurrent TCP poke to common ports (triggers OS ARP even when ICMP blocked)
    var completed = 0;
    final probePorts = const [80, 443, 22, 445, 135, 62078, 5353, 8080];
    final queue = List<String>.from(hosts);
    final workers = concurrency.clamp(16, 128);

    Future<void> worker() async {
      while (queue.isNotEmpty) {
        if (isCancelled?.call() == true) return;
        final ip = queue.removeAt(0);
        if (selfIps.contains(ip)) {
          completed++;
          continue;
        }
        final sw = Stopwatch()..start();
        var alive = false;
        // Quick probe of 2 ports sequentially / first response wins
        for (final port in probePorts.take(3)) {
          final res = await _quickTcpPoke(ip, port, const Duration(milliseconds: 220));
          if (res) {
            alive = true;
            break;
          }
        }
        sw.stop();
        if (alive) {
          found[ip] = (found[ip] ?? LanDevice(ip: ip)).copyWith(
            online: true,
            rttMs: sw.elapsedMilliseconds,
            lastSeen: DateTime.now(),
          );
        }
        completed++;
      }
    }

    final futureAll = Future.wait(List.generate(workers, (_) => worker()));
    while (completed < hosts.length && isCancelled?.call() != true) {
      await Future.delayed(const Duration(milliseconds: 220));
      final pct = 0.14 + (completed / hosts.length) * 0.66;
      yield LanScanProgress(
        progress: pct.clamp(0.14, 0.8),
        stage: '阶段 2/3：已探测 $completed / ${hosts.length} 个地址...',
        devices: _finalize(found, selfIps, gatewayIp, knownKeys),
      );
      if (completed >= hosts.length) break;
    }
    await futureAll;
    if (isCancelled?.call() == true) {
      yield LanScanProgress(
        progress: 1,
        stage: '已取消',
        devices: _finalize(found, selfIps, gatewayIp, knownKeys),
        done: true,
      );
      return;
    }

    // Stage 3: Refresh ARP table + mDNS/SSDP enrichment + reverse DNS lookup
    yield LanScanProgress(
      progress: 0.85,
      stage: '阶段 3/3：刷新 ARP、合并 mDNS/SSDP 与反向 DNS 主机名...',
      devices: _finalize(found, selfIps, gatewayIp, knownKeys),
    );

    if (PlatformInfo.canReadLanMac) {
      final refreshed = await _readArpAndHostnames();
      arp.addAll(refreshed.$1);
      hostnames.addAll(refreshed.$2);
      ndpByMac.addAll(await _readNdp());
      mergeArp();
    }

    final mdnsFuture = DiscoveryService.discover(duration: const Duration(milliseconds: 1100))
        .catchError((_) => const <DiscoveredService>[]);

    final ipsToResolve = found.keys
        .where((ip) => (found[ip]?.hostname ?? '').isEmpty)
        .take(40)
        .toList();
    final reverseFuture = Future.wait(ipsToResolve.map((ip) async {
      try {
        final rev = await InternetAddress(ip)
            .reverse()
            .timeout(const Duration(milliseconds: 500));
        if (rev.host.isNotEmpty && rev.host != ip) {
          found[ip] = found[ip]!.copyWith(hostname: rev.host);
        }
      } catch (_) {}
    }));

    final discovered = await mdnsFuture;
    await reverseFuture;
    mergeDiscoveredServices(found, discovered, subnetSet);

    yield LanScanProgress(
      progress: 1,
      stage: '扫描完成：发现 ${found.length} 台设备',
      devices: _finalize(found, selfIps, gatewayIp, knownKeys),
      done: true,
    );
  }

  /// Merges mDNS / Bonjour & SSDP discovered services into LAN scan results, enriching
  /// hostnames (`.local`), open service ports, and device kind inference (especially helpful
  /// on Android 11+ / iOS where OS sandboxes hide peer MAC addresses).
  static void mergeDiscoveredServices(
    Map<String, LanDevice> found,
    List<DiscoveredService> services,
    Set<String> subnetSet,
  ) {
    final now = DateTime.now();
    for (final svc in services) {
      final ip = (svc.ip ?? '').trim();
      if (ip.isEmpty) continue;
      if (!subnetSet.contains(ip) && !found.containsKey(ip)) continue;

      final existing = found[ip] ?? LanDevice(ip: ip, online: true, lastSeen: now);
      var nextHost = existing.hostname;
      if (nextHost == null || nextHost.isEmpty) {
        final candidate = (svc.host ?? '').trim().isNotEmpty
            ? svc.host!.trim()
            : svc.name.trim();
        if (candidate.isNotEmpty && candidate != ip) {
          nextHost = candidate;
        }
      }

      var nextPorts = existing.ports;
      if (svc.port != null && svc.port! > 0 && svc.port! <= 65535) {
        final already = nextPorts.any((p) => p.port == svc.port);
        if (!already) {
          final svcLabel = svc.serviceType
              .replaceAll(RegExp(r'^_'), '')
              .replaceAll(RegExp(r'\._(?:tcp|udp)$'), '')
              .toUpperCase();
          nextPorts = [
            ...nextPorts,
            OpenPort(
              port: svc.port!,
              service: svcLabel.isEmpty ? serviceNameForPort(svc.port!) : svcLabel,
              banner: '${svc.protocol}: ${svc.name}',
            ),
          ];
        }
      }

      found[ip] = existing.copyWith(
        hostname: nextHost,
        ports: nextPorts,
        online: true,
        lastSeen: existing.lastSeen ?? now,
      );
    }
  }

  /// Returns true if the host responded either with SYN-ACK (open) OR RST (closed).
  /// Both prove the host is alive on the LAN!
  static Future<bool> _quickTcpPoke(String ip, int port, Duration timeout) async {
    try {
      final sock = await Socket.connect(ip, port, timeout: timeout);
      sock.destroy();
      return true;
    } on SocketException catch (e) {
      final code = e.osError?.errorCode;
      // ECONNREFUSED: macOS=61, Linux/Android=111, Windows=10061
      if (code == 61 || code == 111 || code == 10061) return true;
      return false;
    } catch (_) {
      return false;
    }
  }

  static Future<(Map<String, String>, Map<String, String>)> _readArpAndHostnames() async {
    try {
      final res = PlatformInfo.isWindows
          ? await Process.run('arp', ['-a']).timeout(const Duration(seconds: 2))
          : await Process.run('/usr/sbin/arp', ['-a']).timeout(const Duration(seconds: 3));
      final out = res.stdout.toString();
      return (SystemParsers.parseArpTable(out), SystemParsers.parseArpHostnames(out));
    } catch (_) {
      try {
        final res = await Process.run('arp', ['-a']).timeout(const Duration(seconds: 2));
        final out = res.stdout.toString();
        return (SystemParsers.parseArpTable(out), SystemParsers.parseArpHostnames(out));
      } catch (_) {
        return (<String, String>{}, <String, String>{});
      }
    }
  }

  static Future<Map<String, String>> _readNdp() async {
    try {
      if (PlatformInfo.isMacOS) {
        final res = await Process.run('/usr/sbin/ndp', ['-an'])
            .timeout(const Duration(seconds: 2));
        return SystemParsers.parseNdpByMac(res.stdout.toString());
      }
      if (PlatformInfo.isLinux) {
        final res = await Process.run('ip', ['-6', 'neigh'])
            .timeout(const Duration(seconds: 2));
        return SystemParsers.parseNdpByMac(res.stdout.toString());
      }
    } catch (_) {}
    return <String, String>{};
  }

  static List<LanDevice> _finalize(
    Map<String, LanDevice> map,
    Set<String> selfIps,
    String? gatewayIp,
    Set<String> knownKeys,
  ) {
    final list = map.values.map((d) {
      final isSelf = selfIps.contains(d.ip);
      final isGw = gatewayIp != null && d.ip == gatewayIp;
      final key = d.mac ?? d.ip;
      final isNew = knownKeys.isNotEmpty && !knownKeys.contains(key) && !isSelf && !isGw;
      return d.copyWith(
        isSelf: isSelf,
        isGateway: isGw,
        isNew: isNew,
        kind: inferDeviceKind(
          isGateway: isGw,
          isSelf: isSelf,
          hostname: d.hostname,
          vendor: d.vendor,
          ports: d.ports,
        ),
      );
    }).toList();

    list.sort((a, b) {
      if (a.isGateway != b.isGateway) return a.isGateway ? -1 : 1;
      if (a.isSelf != b.isSelf) return a.isSelf ? -1 : 1;
      final ai = SubnetMath.parseIpv4(a.ip) ?? 0;
      final bi = SubnetMath.parseIpv4(b.ip) ?? 0;
      return ai.compareTo(bi);
    });
    return list;
  }

  static String inferDeviceKind({
    required bool isGateway,
    required bool isSelf,
    String? hostname,
    String? vendor,
    List<OpenPort> ports = const [],
  }) {
    if (isGateway) return 'router';
    final h = (hostname ?? '').toLowerCase();
    final v = (vendor ?? '').toLowerCase();
    final portSet = ports.map((p) => p.port).toSet();
    if (h.contains('iphone') || h.contains('ipad') || h.contains('pixel') || h.contains('android') || v.contains('oppo') || v.contains('vivo') || v.contains('oneplus')) {
      return 'phone';
    }
    if (h.contains('nas') || h.contains('synology') || h.contains('qnap') || v.contains('synology') || v.contains('qnap') || portSet.contains(5000) || portSet.contains(8006)) {
      return 'server';
    }
    if (h.contains('printer') || h.contains('laserjet') || v.contains('epson') || v.contains('brother') || v.contains('canon') || portSet.contains(631) || portSet.contains(9100)) {
      return 'printer';
    }
    if (h.contains('apple-tv') || h.contains('tv') || portSet.contains(7000) || portSet.contains(8009)) {
      return 'tv';
    }
    if (v.contains('raspberry') || v.contains('espressif') || h.contains('pi')) {
      return 'cpu';
    }
    if (v.contains('ubiquiti') || v.contains('mikrotik') || v.contains('tp-link') || v.contains('cisco') || v.contains('h3c')) {
      return 'router';
    }
    if (portSet.contains(3389) || h.contains('desktop') || h.contains('win')) {
      return 'desktop';
    }
    if (isSelf || h.contains('macbook') || h.contains('laptop') || v.contains('apple') || v.contains('dell') || v.contains('lenovo')) {
      return 'laptop';
    }
    return 'unknown';
  }

  /// Concurrent TCP Connect port scanner with optional banner grab.
  static Stream<({double progress, List<OpenPort> openPorts, bool done})> scanPorts({
    required String host,
    required List<int> ports,
    int concurrency = 80,
    Duration timeout = const Duration(milliseconds: 550),
    bool grabBanner = true,
    bool Function()? isCancelled,
  }) async* {
    if (ports.isEmpty) {
      yield (progress: 1, openPorts: const [], done: true);
      return;
    }
    final open = <OpenPort>[];
    final queue = List<int>.from(ports);
    var done = 0;

    Future<void> worker() async {
      while (queue.isNotEmpty) {
        if (isCancelled?.call() == true) return;
        final port = queue.removeAt(0);
        final sw = Stopwatch()..start();
        try {
          final sock = await Socket.connect(host, port, timeout: timeout);
          sw.stop();
          String? banner;
          if (grabBanner && (port == 22 || port == 21 || port == 25 || port == 80 || port == 8080 || port == 5000)) {
            banner = await _tryReadBanner(sock, host, port);
          }
          sock.destroy();
          open.add(OpenPort(
            port: port,
            service: serviceNameForPort(port),
            banner: banner,
            rttMs: sw.elapsedMilliseconds,
          ));
        } catch (_) {}
        done++;
      }
    }

    final workers = concurrency.clamp(8, 128);
    final all = Future.wait(List.generate(workers, (_) => worker()));
    while (done < ports.length && isCancelled?.call() != true) {
      await Future.delayed(const Duration(milliseconds: 160));
      open.sort((a, b) => a.port.compareTo(b.port));
      yield (progress: done / ports.length, openPorts: List.of(open), done: false);
    }
    await all;
    open.sort((a, b) => a.port.compareTo(b.port));
    yield (progress: 1, openPorts: List.of(open), done: true);
  }

  static Future<String?> _tryReadBanner(Socket sock, String host, int port) async {
    try {
      if (port == 80 || port == 8080 || port == 5000) {
        sock.write('HEAD / HTTP/1.0\r\nHost: $host\r\n\r\n');
      }
      final chunk = await sock.first.timeout(const Duration(milliseconds: 300));
      final text = TextEncodingUtils.decodeNetworkText(chunk);
      if (port == 80 || port == 8080 || port == 5000) {
        final srv = RegExp(r'^Server:\s*(.+)$', caseSensitive: false, multiLine: true)
            .firstMatch(text)
            ?.group(1)
            ?.trim();
        if (srv != null && srv.isNotEmpty) return srv;
      }
      final firstLine = text.split(RegExp(r'\r?\n')).first.trim();
      if (firstLine.isNotEmpty) {
        return firstLine.length > 48 ? '${firstLine.substring(0, 48)}…' : firstLine;
      }
    } catch (_) {}
    return null;
  }

  /// Scans a CIDR subnet for a small set of TCP ports (e.g. find all SSH/HTTP hosts).
  static Stream<({double progress, List<SubnetPortHit> hits, bool done})>
      scanSubnetPorts({
    required String cidr,
    required List<int> ports,
    int concurrency = 80,
    Duration timeout = const Duration(milliseconds: 350),
    bool Function()? isCancelled,
  }) async* {
    final hosts = SubnetMath.enumerateHosts(cidr, maxHosts: 512);
    final tasks = <(String, int)>[
      for (final h in hosts)
        for (final p in ports.take(10)) (h, p),
    ];
    if (tasks.isEmpty) {
      yield (progress: 1, hits: const [], done: true);
      return;
    }
    final hits = <SubnetPortHit>[];
    final queue = List<(String, int)>.from(tasks);
    var done = 0;

    Future<void> worker() async {
      while (queue.isNotEmpty) {
        if (isCancelled?.call() == true) return;
        final (ip, port) = queue.removeAt(0);
        final sw = Stopwatch()..start();
        try {
          final sock = await Socket.connect(ip, port, timeout: timeout);
          sw.stop();
          sock.destroy();
          hits.add(SubnetPortHit(
            ip: ip,
            port: port,
            service: serviceNameForPort(port),
            rttMs: sw.elapsedMilliseconds,
          ));
        } catch (_) {}
        done++;
      }
    }

    final all = Future.wait(List.generate(concurrency.clamp(12, 128), (_) => worker()));
    while (done < tasks.length && isCancelled?.call() != true) {
      await Future.delayed(const Duration(milliseconds: 180));
      yield (progress: done / tasks.length, hits: List.of(hits), done: false);
    }
    await all;
    hits.sort((a, b) {
      final ai = SubnetMath.parseIpv4(a.ip) ?? 0;
      final bi = SubnetMath.parseIpv4(b.ip) ?? 0;
      return ai != bi ? ai.compareTo(bi) : a.port.compareTo(b.port);
    });
    yield (progress: 1, hits: List.of(hits), done: true);
  }

  /// Sends a standard 102-byte Wake-on-LAN Magic Packet via UDP broadcast.
  static Future<String?> sendWakeOnLan({
    required String mac,
    String broadcast = '255.255.255.255',
    int port = 9,
  }) async {
    final hex = mac.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
    if (hex.length != 12) return 'MAC 地址格式无效';
    final macBytes = List.generate(
      6,
      (i) => int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16),
    );
    final packet = Uint8List(102);
    for (var i = 0; i < 6; i++) {
      packet[i] = 0xFF;
    }
    for (var i = 0; i < 16; i++) {
      for (var j = 0; j < 6; j++) {
        packet[6 + i * 6 + j] = macBytes[j];
      }
    }
    final target = InternetAddress.tryParse(broadcast.trim());
    if (target == null || target.type != InternetAddressType.IPv4) {
      return '广播地址格式无效';
    }
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;
      socket.send(packet, target, port);
      if (port == 9) {
        socket.send(packet, target, 7);
      }
      return null;
    } catch (e) {
      return '发送唤醒包失败：$e';
    } finally {
      socket?.close();
    }
  }
}

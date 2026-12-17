import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/batch2_models.dart';

/// Pure-Dart LAN service discovery over UDP multicast:
/// - SSDP / UPnP (`239.255.255.250:1900`)
/// - mDNS / Bonjour (`224.0.0.251:5353`)
class DiscoveryService {
  static const List<String> mdnsServiceTypes = [
    '_services._dns-sd._udp.local',
    '_http._tcp.local',
    '_https._tcp.local',
    '_ssh._tcp.local',
    '_smb._tcp.local',
    '_sftp-ssh._tcp.local',
    '_airplay._tcp.local',
    '_raop._tcp.local',
    '_printer._tcp.local',
    '_ipp._tcp.local',
    '_hap._tcp.local',
    '_googlecast._tcp.local',
  ];

  static Future<List<DiscoveredService>> discover({
    Duration duration = const Duration(milliseconds: 2400),
    void Function(List<DiscoveredService> current)? onUpdate,
  }) async {
    final map = <String, DiscoveredService>{};
    void add(DiscoveredService svc) {
      map[svc.uniqueKey] = svc;
      onUpdate?.call(_sorted(map));
    }

    await Future.wait([
      _discoverSsdp(duration, add),
      _discoverMdns(duration, add),
    ]);
    return _sorted(map);
  }

  static List<DiscoveredService> _sorted(Map<String, DiscoveredService> map) {
    final list = map.values.toList()
      ..sort((a, b) {
        final c1 = a.protocol.compareTo(b.protocol);
        if (c1 != 0) return c1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    return list;
  }

  static Future<void> _discoverSsdp(
    Duration duration,
    void Function(DiscoveredService) onFound,
  ) async {
    RawDatagramSocket? sock;
    try {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0, reuseAddress: true);
      sock.broadcastEnabled = true;
      sock.listen((ev) {
        if (ev != RawSocketEvent.read) return;
        final dg = sock?.receive();
        if (dg == null) return;
        final text = utf8.decode(dg.data, allowMalformed: true);
        final headers = <String, String>{};
        for (final line in text.split('\r\n')) {
          final idx = line.indexOf(':');
          if (idx > 0) {
            headers[line.substring(0, idx).trim().toLowerCase()] =
                line.substring(idx + 1).trim();
          }
        }
        final st = headers['st'] ?? headers['nt'] ?? 'upnp:rootdevice';
        final server = headers['server'] ?? '';
        final loc = headers['location'] ?? '';
        final uri = Uri.tryParse(loc);
        final name = server.isNotEmpty
            ? server.split(' ').first
            : (st.split(':').length > 2 ? st.split(':')[st.split(':').length - 2] : st);
        onFound(DiscoveredService(
          protocol: 'SSDP',
          name: name,
          serviceType: st,
          ip: dg.address.address,
          port: uri?.hasPort == true ? uri!.port : null,
          detail: loc.isNotEmpty ? loc : server,
        ));
      });

      const payload = 'M-SEARCH * HTTP/1.1\r\n'
          'HOST: 239.255.255.250:1900\r\n'
          'MAN: "ssdp:discover"\r\n'
          'MX: 2\r\n'
          'ST: ssdp:all\r\n\r\n';
      sock.send(utf8.encode(payload), InternetAddress('239.255.255.250'), 1900);
      await Future.delayed(duration);
    } catch (_) {
      // Ignore if platform/network blocks multicast
    } finally {
      sock?.close();
    }
  }

  static Future<void> _discoverMdns(
    Duration duration,
    void Function(DiscoveredService) onFound,
  ) async {
    RawDatagramSocket? sock;
    try {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0, reuseAddress: true);
      final targetByInstance = <String, ({String host, int port})>{};
      final ipByHost = <String, String>{};
      final ptrs = <({String type, String instance, String senderIp})>[];

      sock.listen((ev) {
        if (ev != RawSocketEvent.read) return;
        final dg = sock?.receive();
        if (dg == null || dg.data.length < 12) return;
        _parseMdnsPacket(dg.data, dg.address.address, ptrs, targetByInstance, ipByHost);
        for (final p in ptrs) {
          if (p.type == '_services._dns-sd._udp.local') continue;
          final srv = targetByInstance[p.instance];
          final ip = srv != null ? (ipByHost[srv.host] ?? p.senderIp) : p.senderIp;
          final cleanName = p.instance.replaceAll('.${p.type}', '');
          final shortType = p.type.replaceAll('.local', '');
          onFound(DiscoveredService(
            protocol: 'mDNS',
            name: cleanName.isEmpty ? p.instance : cleanName,
            serviceType: shortType,
            ip: ip,
            host: srv?.host,
            port: srv?.port,
            detail: srv?.host,
          ));
        }
      });

      final group = InternetAddress('224.0.0.251');
      for (final st in mdnsServiceTypes) {
        sock.send(_buildPtrQuery(st), group, 5353);
      }
      await Future.delayed(duration);
    } catch (_) {
      // Ignore if platform/network blocks multicast
    } finally {
      sock?.close();
    }
  }

  static Uint8List _buildPtrQuery(String name) {
    final b = BytesBuilder();
    // DNS header: ID=0, Flags=0, QDCOUNT=1, AN/NS/AR=0
    b.add([0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
    for (final label in name.split('.')) {
      final bytes = utf8.encode(label);
      b.addByte(bytes.length);
      b.add(bytes);
    }
    b.addByte(0); // root terminator
    // QTYPE = PTR (12), QCLASS = IN with QU bit (0x8001) so replies come back unicast to ephemeral port
    b.add([0x00, 0x0c, 0x80, 0x01]);
    return b.toBytes();
  }

  static void _parseMdnsPacket(
    Uint8List data,
    String senderIp,
    List<({String type, String instance, String senderIp})> ptrs,
    Map<String, ({String host, int port})> srvs,
    Map<String, String> ips,
  ) {
    try {
      final bd = ByteData.sublistView(data);
      final qd = bd.getUint16(4);
      final an = bd.getUint16(6);
      final ns = bd.getUint16(8);
      final ar = bd.getUint16(10);
      var off = 12;

      for (var i = 0; i < qd && off < data.length; i++) {
        off = _readName(data, off).$2 + 4;
      }
      final totalRr = an + ns + ar;
      for (var i = 0; i < totalRr && off + 10 <= data.length; i++) {
        final (name, nextOff) = _readName(data, off);
        off = nextOff;
        if (off + 10 > data.length) break;
        final type = bd.getUint16(off);
        final rdlen = bd.getUint16(off + 8);
        off += 10;
        if (off + rdlen > data.length) break;
        if (type == 12) {
          // PTR
          final target = _readName(data, off).$1;
          ptrs.add((type: name, instance: target, senderIp: senderIp));
        } else if (type == 33 && rdlen >= 6) {
          // SRV
          final port = bd.getUint16(off + 4);
          final target = _readName(data, off + 6).$1;
          srvs[name] = (host: target, port: port);
        } else if (type == 1 && rdlen == 4) {
          // A
          ips[name] = '${data[off]}.${data[off + 1]}.${data[off + 2]}.${data[off + 3]}';
        }
        off += rdlen;
      }
    } catch (_) {}
  }

  static (String, int) _readName(Uint8List data, int offset) {
    final labels = <String>[];
    var pos = offset;
    var jumped = false;
    var returnPos = offset;
    var hops = 0;
    while (pos < data.length && hops < 24) {
      final len = data[pos];
      if (len == 0) {
        if (!jumped) returnPos = pos + 1;
        break;
      }
      if ((len & 0xC0) == 0xC0) {
        if (pos + 1 >= data.length) break;
        final ptr = ((len & 0x3F) << 8) | data[pos + 1];
        if (!jumped) returnPos = pos + 2;
        pos = ptr;
        jumped = true;
        hops++;
        continue;
      }
      pos++;
      if (pos + len > data.length) break;
      labels.add(utf8.decode(data.sublist(pos, pos + len), allowMalformed: true));
      pos += len;
    }
    return (labels.join('.'), jumped ? returnPos : pos + 1);
  }
}

import 'package:flutter_test/flutter_test.dart';
import 'package:netpulse/core/models/network_models.dart';
import 'package:netpulse/core/utils/bandwidth_math.dart';
import 'package:netpulse/core/utils/system_parsers.dart';

void main() {
  group('BandwidthMath', () {
    test('converts Mbps to MB/s under SI and IEC', () {
      expect(
        BandwidthMath.convertRate(1000, RateUnit.mbps, RateUnit.mbPerSec, binaryBytes: false),
        closeTo(125.0, 0.001),
      );
      expect(
        BandwidthMath.convertRate(1000, RateUnit.mbps, RateUnit.mbPerSec, binaryBytes: true),
        closeTo(119.209, 0.01),
      );
      expect(
        BandwidthMath.convertRate(2.5, RateUnit.gbps, RateUnit.mbps),
        closeTo(2500.0, 0.001),
      );
    });

    test('estimates transfer duration and MTU/MSS', () {
      final sec = BandwidthMath.transferSeconds(
        fileSize: 1000,
        sizeUnit: SizeUnit.mb,
        bandwidth: 100,
        rateUnit: RateUnit.mbps,
        efficiency: 1.0,
        binaryBytes: false,
      )!;
      expect(sec, closeTo(80.0, 0.01));
      expect(BandwidthMath.formatDuration(3665), '1 小时 1 分 5 秒');
      final wg = BandwidthMath.mtuPresets.firstWhere((p) => p.name.contains('WireGuard (IPv4'));
      expect(wg.mtuFor(1500), 1420);
      expect(wg.mssV4For(1500), 1380);
    });
  });

  group('Batch 2 SystemParsers', () {
    test('parses traceroute lines on macOS, Windows, and timeouts', () {
      final mac = SystemParsers.parseTracerouteLine(' 1  192.168.31.1  1.421 ms')!;
      expect(mac.hop, 1);
      expect(mac.ip, '192.168.31.1');
      expect(mac.rttsMs, [1.421]);
      expect(mac.isTimeout, isFalse);

      final win = SystemParsers.parseTracerouteLine('  2    <1 ms     2 ms     1 ms  10.0.0.1')!;
      expect(win.hop, 2);
      expect(win.ip, '10.0.0.1');
      expect(win.rttsMs.length, 3);

      final star = SystemParsers.parseTracerouteLine(' 3  *')!;
      expect(star.hop, 3);
      expect(star.isTimeout, isTrue);
    });

    test('parses hosts file including commented entries', () {
      const sample = '''
# Comment header
127.0.0.1   localhost local.dev # loopback
# 10.0.0.5  staging.internal
::1         localhost
''';
      final entries = SystemParsers.parseHostsFile(sample);
      expect(entries.length, 3);
      expect(entries[0].enabled, isTrue);
      expect(entries[0].hostnames, ['localhost', 'local.dev']);
      expect(entries[1].enabled, isFalse);
      expect(entries[1].ip, '10.0.0.5');
    });

    test('parses traffic counters for macOS, Linux/Android, and Windows', () {
      const mac = '''
Name       Mtu   Network       Address            Ipkts Ierrs     Ibytes    Opkts Oerrs     Obytes  Coll
lo0        16384 <Link#1>                          1000     0     500000     1000     0     500000     0
en0        1500  <Link#14>     a4:83:e7:4b:19:c2  20000     0   12000000    15000     0    3000000     0
en0        1500  192.168.31/24 192.168.31.23      20000     -   12000000    15000     -    3000000     -
''';
      final m = SystemParsers.parseMacNetstatIbn(mac)!;
      expect(m.rx, 12000000);
      expect(m.tx, 3000000);

      const linux = '''
Inter-|   Receive | Transmit
    lo: 100 1 0 0 0 0 0 0 100 1 0 0 0 0 0 0
 wlan0: 5000 10 0 0 0 0 0 0 2000 5 0 0 0 0 0 0
''';
      final l = SystemParsers.parseProcNetDev(linux)!;
      expect(l.rx, 5000);
      expect(l.tx, 2000);

      const win = '''
Interface Statistics
Bytes                     123456789       98765432
''';
      final w = SystemParsers.parseWindowsNetstatE(win)!;
      expect(w.rx, 123456789);
      expect(w.tx, 98765432);
    });

    test('diffs routing table snapshots accurately', () {
      const r1 = RouteEntry(destination: 'default (0.0.0.0/0)', gateway: '192.168.1.1', interfaceName: 'en0', flags: 'UGScg', type: '默认路由', isIpv6: false);
      const r1Changed = RouteEntry(destination: 'default (0.0.0.0/0)', gateway: '192.168.1.254', interfaceName: 'en0', flags: 'UGScg', type: '默认路由', isIpv6: false);
      const rAdded = RouteEntry(destination: '198.18.0.0/15', gateway: '198.18.0.1', interfaceName: 'utun4', flags: 'UGSc', type: '隧道分流', isIpv6: false);
      const rRemoved = RouteEntry(destination: '10.0.12.0/24', gateway: 'direct', interfaceName: 'en7', flags: 'UCS', type: '直连网段', isIpv6: false);

      final diff = SystemParsers.diffRoutes([r1, rRemoved], [r1Changed, rAdded], DateTime(2026));
      expect(diff.added.length, 1);
      expect(diff.added.first.interfaceName, 'utun4');
      expect(diff.removed.length, 1);
      expect(diff.removed.first.destination, '10.0.12.0/24');
      expect(diff.changed.length, 1);
      expect(diff.changed.first.after.gateway, '192.168.1.254');
    });
  });
}

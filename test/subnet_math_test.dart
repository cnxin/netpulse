import 'package:flutter_test/flutter_test.dart';
import 'package:netpulse/core/utils/subnet_math.dart';

void main() {
  group('SubnetMath IPv4', () {
    test('calculates standard /24 subnet', () {
      final info = SubnetMath.calculateIpv4('192.168.31.23/24')!;
      expect(info.network, '192.168.31.0');
      expect(info.broadcast, '192.168.31.255');
      expect(info.mask, '255.255.255.0');
      expect(info.wildcard, '0.0.0.255');
      expect(info.firstHost, '192.168.31.1');
      expect(info.lastHost, '192.168.31.254');
      expect(info.totalAddresses, 256);
      expect(info.usableHosts, 254);
      expect(info.ipType, contains('RFC 1918'));
    });

    test('handles /31 RFC 3021 and /32 host routes', () {
      final p31 = SubnetMath.calculateIpv4('10.0.0.10/31')!;
      expect(p31.usableHosts, 2);
      expect(p31.firstHost, '10.0.0.10');
      expect(p31.lastHost, '10.0.0.11');

      final p32 = SubnetMath.calculateIpv4('203.0.113.5/32')!;
      expect(p32.usableHosts, 1);
      expect(p32.firstHost, '203.0.113.5');
      expect(p32.lastHost, '203.0.113.5');
      expect(p32.wildcard, '0.0.0.0');
    });

    test('converts contiguous subnet masks to prefix and rejects invalid ones', () {
      expect(SubnetMath.maskToPrefix('255.255.252.0'), 22);
      expect(SubnetMath.maskToPrefix('0.0.0.0'), 0);
      expect(SubnetMath.maskToPrefix('255.255.255.255'), 32);
      expect(SubnetMath.maskToPrefix('255.0.255.0'), isNull);
    });

    test('VLSM split allocates non-overlapping descending blocks', () {
      final res = SubnetMath.splitVlsm('10.0.0.0/24', [
        ('Link', 2),
        ('Dev', 100),
        ('Office', 50),
        ('Guest', 20),
      ]);
      expect(res.error, isNull);
      expect(res.allocations.length, 4);
      expect(res.allocations[0].label, 'Dev');
      expect(res.allocations[0].subnet.cidr, '10.0.0.0/25');
      expect(res.allocations[1].label, 'Office');
      expect(res.allocations[1].subnet.cidr, '10.0.0.128/26');
      expect(res.allocations[2].label, 'Guest');
      expect(res.allocations[2].subnet.cidr, '10.0.0.192/27');
      expect(res.allocations[3].label, 'Link');
      expect(res.allocations[3].subnet.cidr, '10.0.0.224/30');
      expect(res.remaining, 28);
    });

    test('VLSM reports error on insufficient space', () {
      final res = SubnetMath.splitVlsm('192.168.1.0/28', [('Big', 30)]);
      expect(res.error, isNotNull);
    });

    test('summarizes adjacent CIDRs and checks containment', () {
      final sum = SubnetMath.summarizeIpv4([
        '192.168.0.0/24',
        '192.168.1.0/24',
        '192.168.2.0/24',
        '192.168.3.0/24',
        '10.0.0.0/25',
        '10.0.0.128/25',
      ]);
      expect(sum, ['10.0.0.0/24', '192.168.0.0/22']);
      expect(SubnetMath.ipv4Contains('192.168.0.0/22', '192.168.2.99'), isTrue);
      expect(SubnetMath.ipv4Contains('192.168.0.0/22', '192.168.4.1'), isFalse);
    });
  });

  group('SubnetMath IPv6', () {
    test('expands, compresses, classifies scope, and derives EUI-64', () {
      final info = SubnetMath.calculateIpv6('240e:03b4:8a10:0000:0000:0000:0000:0023/64')!;
      expect(info.compressed, '240e:3b4:8a10::23');
      expect(info.expanded, '240e:03b4:8a10:0000:0000:0000:0000:0023');
      expect(info.networkCompressed, '240e:3b4:8a10::');
      expect(info.scope, contains('GUA'));
      expect(info.totalAddresses, BigInt.one << 64);

      expect(SubnetMath.macToEui64('00:1A:2B:3C:4D:5E', prefix64: 'fe80::'),
          'fe80::21a:2bff:fe3c:4d5e');
    });
  });
}

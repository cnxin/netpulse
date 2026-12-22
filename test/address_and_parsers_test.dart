import 'package:flutter_test/flutter_test.dart';
import 'package:netpulse/core/data/oui_database.dart';
import 'package:netpulse/core/utils/address_converter.dart';
import 'package:netpulse/core/utils/formatters.dart';
import 'package:netpulse/core/utils/system_parsers.dart';

void main() {
  group('AddressConverter', () {
    test('parses URLs, host:port, and bracketed IPv6', () {
      expect(AddressConverter.parseHostPort('https://example.com/a').host, 'example.com');
      expect(AddressConverter.parseHostPort('https://example.com/a').port, 443);
      expect(AddressConverter.parseHostPort('github.com:22').port, 22);
      final v6 = AddressConverter.parseHostPort('[2400:3200::1]:853');
      expect(v6.host, '2400:3200::1');
      expect(v6.port, 853);
    });

    test('rejects unsafe command arguments', () {
      expect(AddressConverter.isSafeHostArg('223.5.5.5'), isTrue);
      expect(AddressConverter.isSafeHostArg('github.com'), isTrue);
      expect(AddressConverter.isSafeHostArg('2400:3200::1'), isTrue);
      expect(AddressConverter.isSafeHostArg('-f 1.1.1.1'), isFalse);
      expect(AddressConverter.isSafeHostArg('1.1.1.1; rm -rf /'), isFalse);
      expect(AddressConverter.isSafeHostArg(''), isFalse);
    });

    test('converts IPv4 representations and MAC formats', () {
      final ip = AddressConverter.convertIpv4('192.168.1.1')!;
      expect(ip.uint32, 3232235777);
      expect(ip.hex, '0xC0A80101');
      expect(AddressConverter.convertIpv4('3232235777')!.dotted, '192.168.1.1');
      expect(AddressConverter.convertIpv4('0xC0A80101')!.dotted, '192.168.1.1');

      final mac = AddressConverter.convertMac('a483.e74b.19c2')!;
      expect(mac.colonUpper, 'A4:83:E7:4B:19:C2');
      expect(mac.hyphenUpper, 'A4-83-E7-4B-19-C2');
      expect(mac.huaweiLower, 'a483-e74b-19c2');
      expect(mac.ciscoLower, 'a483.e74b.19c2');
      expect(mac.vendor, 'Apple');
      final hwMac = AddressConverter.convertMac('0835-712e-4913')!;
      expect(hwMac.colonUpper, '08:35:71:2E:49:13');
      expect(hwMac.huaweiLower, '0835-712e-4913');
      expect(hwMac.ciscoLower, '0835.712e.4913');
      expect(AddressConverter.classifyIntent('0835-712e-4913'), InputIntent.mac);
      expect(lookupOuiVendor('F2:11:22:33:44:55'), contains('随机'));
    });

    test('parses port ranges and classifies command palette intents', () {
      expect(AddressConverter.parsePortList('443, 80, 8000-8002'), [80, 443, 8000, 8001, 8002]);
      expect(AddressConverter.classifyIntent('192.168.1.0/24'), InputIntent.cidr);
      expect(AddressConverter.classifyIntent('223.5.5.5'), InputIntent.ipv4);
      expect(AddressConverter.classifyIntent('A4:83:E7:4B:19:C2'), InputIntent.mac);
      expect(AddressConverter.classifyIntent('5432'), InputIntent.port);
      expect(AddressConverter.classifyIntent('baidu.com'), InputIntent.domain);
      expect(AddressConverter.classifyIntent('https://baidu.com'), InputIntent.url);
    });
  });

  group('SystemParsers', () {
    test('parses macOS and Windows arp output', () {
      const macArp = '''
router.lan (192.168.31.1) at 64:cc:2e:18:90:a1 on en0 ifscope [ethernet]
? (192.168.31.10) at 0:11:32:e9:44:10 on en0 ifscope [ethernet]
? (192.168.31.255) at ff:ff:ff:ff:ff:ff on en0 ifscope [ethernet]
''';
      final m = SystemParsers.parseArpTable(macArp);
      expect(m['192.168.31.1'], '64:CC:2E:18:90:A1');
      expect(m['192.168.31.10'], '00:11:32:E9:44:10');
      expect(m.containsKey('192.168.31.255'), isFalse);
      expect(SystemParsers.parseArpHostnames(macArp)['192.168.31.1'], 'router.lan');
    });

    test('parses macOS netstat -rn and route -n get', () {
      const sample = '''
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            192.168.31.1       UGScg                 en0
198.18/15          198.18.0.1         UGSc                utun4
127.0.0.1          127.0.0.1          UH                    lo0

Internet6:
Destination                             Gateway                         Flags         Netif Expire
default                                 fe80::1%en0                     UGcg            en0
''';
      final routes = SystemParsers.parseMacNetstatRoutes(sample);
      expect(routes.length, 4);
      expect(routes[0].type, '默认路由');
      expect(routes[1].isTunnel, isTrue);
      expect(routes[2].isNoise, isTrue);
      expect(routes[3].isIpv6, isTrue);

      const getOut = '''
   route to: 198.18.0.42
destination: 198.18.0.0
    gateway: 198.18.0.1
  interface: utun4
      flags: <UP,GATEWAY,STATIC,DONE,CLONING>
''';
      final lookup = SystemParsers.parseMacRouteGet('github.com', '198.18.0.42', getOut);
      expect(lookup.interfaceName, 'utun4');
      expect(lookup.gateway, '198.18.0.1');
      expect(lookup.isDirect, isFalse);
    });

    test('parses ping output across locales', () {
      final mac = SystemParsers.parsePingLine(
        'PING 223.5.5.5 (223.5.5.5): 56 data bytes\n64 bytes from 223.5.5.5: icmp_seq=0 ttl=118 time=11.421 ms',
      );
      expect(mac.rttMs, closeTo(11.421, 0.001));
      expect(mac.ttl, 118);
      expect(mac.resolvedIp, '223.5.5.5');

      final winZh = SystemParsers.parsePingLine(
        '来自 223.5.5.5 的回复: 字节=32 时间=12ms TTL=117',
      );
      expect(winZh.rttMs, 12);
      expect(winZh.ttl, 117);
    });

    test('masks sensitive values properly', () {
      expect(maskIpv4('203.0.113.84', true), '203.0.***.84');
      expect(maskMac('A4:83:E7:4B:19:C2', true), 'A4:83:E7:**:**:**');
      expect(maskIpv4('203.0.113.84', false), '203.0.113.84');
    });
  });
}

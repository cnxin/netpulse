import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/app.dart';
import 'package:netpulse/core/models/batch2_models.dart';
import 'package:netpulse/core/models/batch3_models.dart';
import 'package:netpulse/core/models/network_models.dart';
import 'package:netpulse/core/services/dns_service.dart';
import 'package:netpulse/core/services/wifi_service.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/utils/system_parsers.dart';
import 'package:netpulse/core/utils/wifi_math.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppController v2.0.2 preferences', () {
    test('persists trace label language and DNS proxy configuration', () async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      expect(ctrl.traceLabelsZh, isTrue);
      expect(ctrl.dnsProxyMode, 'system');

      ctrl.toggleTraceLabelsLang();
      ctrl.saveDnsProxy(mode: 'socks5', host: '127.0.0.1', port: 7897, overseasOnly: true);

      final reloaded = AppController();
      await reloaded.load();
      expect(reloaded.traceLabelsZh, isFalse);
      expect(reloaded.dnsProxyMode, 'socks5');
      expect(reloaded.dnsProxyHost, '127.0.0.1');
      expect(reloaded.dnsProxyPort, 7897);
      expect(reloaded.dnsProxyOverseasOnly, isTrue);
    });
  });

  group('WifiMath conversions & channel recommendation', () {
    test('converts frequencies in MHz and kHz across 2.4/5/6 GHz', () {
      expect(WifiMath.frequencyToChannel(2412), (channel: 1, band: '2.4 GHz'));
      expect(WifiMath.frequencyToChannel(2437000), (channel: 6, band: '2.4 GHz'));
      expect(WifiMath.frequencyToChannel(2484), (channel: 14, band: '2.4 GHz'));
      expect(WifiMath.frequencyToChannel(5200), (channel: 40, band: '5 GHz'));
      expect(WifiMath.frequencyToChannel(5745000), (channel: 149, band: '5 GHz'));
      expect(WifiMath.frequencyToChannel(5935), (channel: 2, band: '6 GHz'));
      expect(WifiMath.frequencyToChannel(6135), (channel: 37, band: '6 GHz'));

      expect(WifiMath.channelToFrequency(6, '2.4 GHz'), 2437);
      expect(WifiMath.channelToFrequency(149, '5 GHz'), 5745);
      expect(WifiMath.channelToFrequency(37, '6 GHz'), 6135);
      expect(WifiMath.parseChannelNumber('40 (5GHz, 160MHz)'), 40);
      expect(WifiMath.parseChannelWidth('40 (5GHz, 160MHz)'), 160);
    });

    test('recommends least-congested non-overlapping channel excluding current AP', () {
      final aps = [
        // User's own AP on CH 1 (should be excluded from interference penalty)
        const WifiNetwork(ssid: 'Home', bssid: 'AA:00:00:00:00:01', channel: 1, band: '2.4 GHz', rssiDbm: -38, isCurrent: true),
        // Strong neighbor on CH 6 & CH 11
        const WifiNetwork(ssid: 'N1', bssid: 'AA:00:00:00:00:02', channel: 6, band: '2.4 GHz', rssiDbm: -45),
        const WifiNetwork(ssid: 'N2', bssid: 'AA:00:00:00:00:03', channel: 11, band: '2.4 GHz', rssiDbm: -48),
      ];
      final rec24 = WifiMath.recommendChannel(aps, '2.4 GHz');
      expect(rec24.channel, 1);

      // Now add heavy interference on CH 1 and CH 11 -> recommends CH 6
      final aps2 = [
        const WifiNetwork(ssid: 'N1', bssid: 'AA:00:00:00:00:02', channel: 1, band: '2.4 GHz', rssiDbm: -42),
        const WifiNetwork(ssid: 'N2', bssid: 'AA:00:00:00:00:03', channel: 2, band: '2.4 GHz', rssiDbm: -50),
        const WifiNetwork(ssid: 'N3', bssid: 'AA:00:00:00:00:04', channel: 11, band: '2.4 GHz', rssiDbm: -45),
      ];
      expect(WifiMath.recommendChannel(aps2, '2.4 GHz').channel, 6);

      final aps5 = [
        for (final ch in [36, 40, 44, 48, 149, 153, 157, 165])
          WifiNetwork(ssid: 'AP$ch', channel: ch, band: '5 GHz', rssiDbm: -50),
      ];
      expect(WifiMath.recommendChannel(aps5, '5 GHz').channel, 161);
    });
  });

  group('SystemParsers Wi-Fi parsers', () {
    test('parseWindowsWlan handles Chinese UTF-8 netsh output', () {
      const sample = '''
    名称                   : WLAN
    SSID                   : Office-5G
    AP BSSID               : 11:22:33:44:55:66
    无线电类型             : 802.11ax
    身份验证               : WPA3-个人
    频段                   : 5 GHz
    信道                   : 149
    接收速率 (Mbps)        : 1201
    传输速率 (Mbps)        : 864
    信号                   : 88%
''';
      final info = SystemParsers.parseWindowsWlan(sample)!;
      expect(info.ssid, 'Office-5G');
      expect(info.bssid, '11:22:33:44:55:66');
      expect(info.channelNumber, 149);
      expect(info.band, '5 GHz');
      expect(info.frequencyMhz, 5745);
      expect(info.signalPercent, 88);
      expect(info.txRateMbps, '864');
      expect(info.rxRateMbps, '1201');
      expect(info.phyMode, '802.11ax');
    });

    test('parseWindowsWlanScan parses multiple SSIDs and BSSIDs', () {
      const sample = '''
SSID 1 : Studio
    网络类型                : 结构
    身份验证                : WPA2-个人
    加密                    : CCMP
    BSSID 1                 : aa:bb:cc:dd:ee:01
         信号               : 90%
         无线电类型         : 802.11ax
         频段               : 5 GHz
         信道               : 36
    BSSID 2                 : aa:bb:cc:dd:ee:02
         信号               : 62%
         无线电类型         : 802.11n
         信道               : 6
''';
      final list = SystemParsers.parseWindowsWlanScan(sample, currentBssid: 'AA:BB:CC:DD:EE:01');
      expect(list.length, 2);
      expect(list[0].isCurrent, isTrue);
      expect(list[0].channel, 36);
      expect(list[0].band, '5 GHz');
      expect(list[1].channel, 6);
      expect(list[1].band, '2.4 GHz');
      expect(list[1].signalPercent, 62);
    });

    test('parseMacAirport stays bounded before Other Local Wi-Fi Networks and parses scan', () {
      const sample = '''
      Interfaces:
        en1:
          Current Network Information:
            <redacted>:
              PHY Mode: 802.11ax
              Channel: 40 (5GHz, 160MHz)
              Country Code: CN
              Security: WPA3 Personal
              Signal / Noise: -55 dBm / -91 dBm
              Transmit Rate: 1921
          Other Local Wi-Fi Networks:
            GuestNet:
              PHY Mode: 802.11n
              Channel: 11 (2GHz, 20MHz)
              Security: WPA2 Personal
              Signal / Noise: -72 dBm / -90 dBm
''';
      final cur = SystemParsers.parseMacAirport(sample)!;
      expect(cur.isRedacted, isTrue);
      expect(cur.ssid, isNull);
      expect(cur.channelNumber, 40);
      expect(cur.channelWidthMhz, 160);
      expect(cur.band, '5 GHz');
      expect(cur.rssiDbm, -55);
      expect(cur.snrDb, 36);

      final scan = SystemParsers.parseMacAirportScan(sample);
      expect(scan.length, 2);
      expect(scan[0].isCurrent, isTrue);
      expect(scan[1].ssid, 'GuestNet');
      expect(scan[1].channel, 11);
      expect(scan[1].band, '2.4 GHz');
    });

    test('parseNmcliWifiScan unescapes colons in BSSID', () {
      const sample = r'yes:LabWiFi:AA\:BB\:CC\:11\:22\:33:78:149:5745 MHz:WPA2';
      final list = SystemParsers.parseNmcliWifiScan(sample);
      expect(list.length, 1);
      expect(list[0].isCurrent, isTrue);
      expect(list[0].bssid, 'AA:BB:CC:11:22:33');
      expect(list[0].band, '5 GHz');
      expect(list[0].channel, 149);
    });
  });

  group('DnsService proxy parsing', () {
    test('parses single host:port, scheme URLs, Windows per-scheme strings, and IPv6', () {
      final p1 = DnsService.parseProxyAddress('127.0.0.1:7897')!;
      expect((p1.mode, p1.host, p1.port), ('http', '127.0.0.1', 7897));

      final p2 = DnsService.parseProxyAddress('http=127.0.0.1:7890;https=127.0.0.1:7891')!;
      expect((p2.mode, p2.host, p2.port), ('http', '127.0.0.1', 7891));

      final p3 = DnsService.parseProxyAddress('socks=127.0.0.1:10808')!;
      expect((p3.mode, p3.host, p3.port), ('socks5', '127.0.0.1', 10808));

      final p4 = DnsService.parseProxyAddress('socks5://[::1]:7891')!;
      expect((p4.mode, p4.host, p4.port), ('socks5', '::1', 7891));

      const sys = SystemProxyInfo(
        httpEnabled: true,
        httpProxy: 'http=127.0.0.1:7890;https=127.0.0.1:7897',
      );
      final sysParsed = DnsService.parseSystemProxy(sys)!;
      expect(sysParsed.label, '127.0.0.1:7897');
    });
  });

  group('WifiService channel mapping & widgets', () {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      messenger.setMockMethodCallHandler(WifiService.channel, null);
    });

    test('maps native getCurrentWifi and scanWifi payloads accurately', () async {
      messenger.setMockMethodCallHandler(WifiService.channel, (call) async {
        if (call.method == 'getCurrentWifi') {
          return {
            'supported': true,
            'connected': true,
            'ssid': 'Demo-5G',
            'bssid': '00:11:22:33:44:55',
            'rssiDbm': -52,
            'noiseDbm': -90,
            'frequencyMhz': 5745,
            'channelWidthMhz': 80,
            'txRateMbps': 1201,
            'phyMode': 'Wi-Fi 6 (802.11ax)',
            'security': 'WPA3-SAE',
            'source': 'Windows WLAN API',
          };
        }
        if (call.method == 'scanWifi') {
          return {
            'supported': true,
            'source': 'Windows WLAN API',
            'currentBssid': '00:11:22:33:44:55',
            'networks': [
              {
                'ssid': 'CafeFree',
                'bssid': '00:11:22:33:44:66',
                'rssiDbm': -74,
                'frequencyMhz': 2437,
                'channelWidthMhz': 20,
                'security': 'Open',
              },
              {
                'ssid': 'Demo-5G',
                'bssid': '00:11:22:33:44:55',
                'rssiDbm': -52,
                'frequencyMhz': 5745,
                'channelWidthMhz': 80,
                'phyMode': 'Wi-Fi 6 (802.11ax)',
                'security': 'WPA3-SAE',
              },
            ],
          };
        }
        return null;
      });

      final cur = await WifiService.getCurrentWifi();
      expect(cur.ssid, 'Demo-5G');
      expect(cur.channelNumber, 149);
      expect(cur.band, '5 GHz');
      expect(cur.snrDb, 38);

      final scan = await WifiService.scanNetworks();
      expect(scan.networks.length, 2);
      // Sorted strongest first
      expect(scan.networks[0].ssid, 'Demo-5G');
      expect(scan.networks[0].isCurrent, isTrue);
      expect(scan.networks[1].security, '开放');
      expect(scan.networks[1].band, '2.4 GHz');
      expect(scan.networks[1].channel, 6);
    });

    testWidgets('WifiInfoPage renders all 3 tabs and DnsPage proxy bar cleanly on 390px and 1280px', (tester) async {
      SharedPreferences.setMockInitialValues({'np_offline': true, 'np_theme': 'light'});
      messenger.setMockMethodCallHandler(WifiService.channel, (call) async {
        if (call.method == 'getCurrentWifi') {
          return {
            'supported': true,
            'connected': true,
            'ssid': 'Demo-5G',
            'bssid': '00:11:22:33:44:55',
            'rssiDbm': -54,
            'noiseDbm': -90,
            'frequencyMhz': 5745,
            'channelWidthMhz': 80,
            'phyMode': 'Wi-Fi 6 (802.11ax)',
            'security': 'WPA3-SAE',
            'source': 'CoreWLAN',
          };
        }
        if (call.method == 'scanWifi') {
          return {
            'supported': true,
            'source': 'CoreWLAN',
            'networks': [
              {
                'ssid': 'Demo-5G',
                'bssid': '00:11:22:33:44:55',
                'rssiDbm': -54,
                'frequencyMhz': 5745,
                'channelWidthMhz': 80,
                'security': 'WPA3-SAE',
                'isCurrent': true,
              },
              {
                'ssid': 'Neighbor-2G',
                'bssid': '00:11:22:33:44:77',
                'rssiDbm': -68,
                'frequencyMhz': 2437,
                'channelWidthMhz': 20,
                'security': 'Open',
              },
            ],
          };
        }
        return null;
      });

      final ctrl = AppController();
      await ctrl.load();
      ctrl.openTool(ToolIds.wifiInfo);

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(NetPulseApp(controller: ctrl));
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull);
      expect(find.text('Demo-5G'), findsOneWidget);

      await tester.tap(find.text('周边扫描'));
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull);
      expect(find.text('Neighbor-2G'), findsOneWidget);
      expect(find.text('开放'), findsOneWidget);

      await tester.tap(find.text('信道分析'));
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('wifi_channel_chart')), findsOneWidget);

      // Switch to desktop 1280x860 & verify DnsPage proxy controls
      tester.view.physicalSize = const Size(1280, 860);
      ctrl.openTool(ToolIds.dns);
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('dns_proxy_mode')), findsOneWidget);
      ctrl.saveDnsProxy(mode: 'http');
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byKey(const Key('dns_proxy_host')), findsOneWidget);
      expect(find.byKey(const Key('dns_proxy_port')), findsOneWidget);
      expect(find.text('仅海外源走代理'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
    });
  });
}

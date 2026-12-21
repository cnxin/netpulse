import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/app.dart';
import 'package:netpulse/core/data/oui_database.dart';
import 'package:netpulse/core/models/batch3_models.dart';
import 'package:netpulse/core/models/network_models.dart';
import 'package:netpulse/core/services/wifi_service.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/utils/wifi_analyzer.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('v2.10.0 enterprise OUI expansion & WifiAnalyzer RF engine', () {
    test('recognizes expanded enterprise AP and ONT OUI prefixes', () {
      expect(lookupOuiVendor('1C:AB:34:AA:BB:13'), 'H3C');
      expect(lookupOuiVendor('74:EA:CB:11:22:33'), 'H3C');
      expect(lookupOuiVendor('24:7E:51:AA:BB:60'), 'ZTE');
      expect(lookupOuiVendor('80:8F:1D:AA:BB:02'), 'TP-Link');
      expect(lookupOuiVendor('00:D0:F8:01:02:03'), 'Ruijie');
      expect(lookupOuiVendor('00:24:6C:10:20:30'), 'Aruba / HPE');
      expect(lookupOuiVendor('78:46:5F:10:20:30'), 'FiberHome');
    });

    test('aggregates same-radio VAPs without false-merging distinct APs or self-interference', () {
      final scan = <WifiNetwork>[
        // AP #1 (H3C, 5G CH149 40MHz, 2 VAPs on :13 and :11)
        const WifiNetwork(
          ssid: 'Corp-Office',
          bssid: '1C:AB:34:A1:20:13',
          rssiDbm: -67,
          channel: 149,
          channelWidthMhz: 40,
          frequencyMhz: 5745,
          band: '5 GHz',
          phyMode: 'Wi-Fi 4 (802.11n)',
          security: '开放',
          isCurrent: true,
        ),
        const WifiNetwork(
          ssid: 'Corp-Guest',
          bssid: '1C:AB:34:A1:20:11',
          rssiDbm: -68,
          channel: 149,
          channelWidthMhz: 40,
          frequencyMhz: 5745,
          band: '5 GHz',
          phyMode: 'Wi-Fi 4 (802.11n)',
          security: '开放',
        ),
        // AP #2 (H3C, 2.4G CH11 20MHz)
        const WifiNetwork(
          ssid: 'Corp-Office',
          bssid: '74:EA:CB:C2:50:A3',
          rssiDbm: -69,
          channel: 11,
          channelWidthMhz: 20,
          frequencyMhz: 2462,
          band: '2.4 GHz',
          phyMode: 'Wi-Fi 4 (802.11n)',
          security: '开放',
        ),
        // AP #3 (ZTE, 2.4G non-standard CH4)
        const WifiNetwork(
          ssid: 'ISP-Home',
          bssid: '24:7E:51:D4:10:60',
          rssiDbm: -72,
          channel: 4,
          channelWidthMhz: 20,
          frequencyMhz: 2427,
          band: '2.4 GHz',
          phyMode: 'Wi-Fi 4 (802.11n)',
          security: 'WPA/WPA2-PSK',
        ),
        // AP #4 (TP-Link, 2.4G CH11)
        const WifiNetwork(
          ssid: 'Home-Router',
          bssid: '80:8F:1D:E5:08:02',
          rssiDbm: -78,
          channel: 11,
          channelWidthMhz: 20,
          frequencyMhz: 2462,
          band: '2.4 GHz',
          phyMode: 'Wi-Fi 4 (802.11n)',
          security: 'WPA/WPA2-PSK',
        ),
        // AP #5 (H3C, 5G CH149 80MHz Wi-Fi 5 — separate physical AP!)
        const WifiNetwork(
          ssid: 'Corp-Office',
          bssid: '1C:AB:34:B8:40:E3',
          rssiDbm: -79,
          channel: 149,
          channelWidthMhz: 80,
          frequencyMhz: 5745,
          band: '5 GHz',
          phyMode: 'Wi-Fi 5 (802.11ac)',
          security: '开放',
        ),
      ];

      final report = WifiAnalyzer.analyze(scan);

      // 6 BSSIDs aggregate cleanly into 5 physical APs
      expect(report.totalBssids, 6);
      expect(report.physicalAps.length, 5);

      // AP #1 holds both Corp-Office (:13) and Corp-Guest (:11)
      final ap1 = report.physicalAps.first;
      expect(ap1.vendor, 'H3C');
      expect(ap1.vaps.length, 2);
      expect(ap1.vaps.map((v) => v.ssid).toSet(), {'Corp-Office', 'Corp-Guest'});
      expect(ap1.estimatedRateLabel, '150/300M');
      expect(ap1.isCurrent, isTrue);

      // Roaming group for Corp-Office detects PHY + width + co-channel mismatch across 3 APs
      final officeGroup = report.ssidGroups.firstWhere((g) => g.ssid == 'Corp-Office');
      expect(officeGroup.physicalApCount, 3);
      expect(officeGroup.rssiSpreadDb, 12);
      expect(officeGroup.hasCoChannelConflict, isTrue);
      expect(officeGroup.hasPhyMismatch, isTrue);
      expect(officeGroup.hasWidthMismatch, isTrue);

      // Diagnostics include high co-channel, medium roaming, medium 2.4G CH4 ACI, info open security
      expect(report.highCount, 1);
      expect(report.issues.any((i) => i.category == '同频冲突' && i.severity == WifiIssueSeverity.high), isTrue);
      expect(report.issues.any((i) => i.category == '漫游代差' && i.severity == WifiIssueSeverity.medium), isTrue);
      expect(report.issues.any((i) => i.category == '邻频干扰' && i.severity == WifiIssueSeverity.medium), isTrue);
      expect(report.issues.any((i) => i.category == '安全提示' && i.severity == WifiIssueSeverity.info), isTrue);

      // Vendor CLI hint automatically includes H3C
      expect(report.vendorHints.any((h) => h.vendor == 'H3C' && h.apCount == 3), isTrue);

      // Privacy mode masks full MAC addresses in Markdown export
      final maskedMd = report.toMarkdownReport(privacyMode: true);
      expect(maskedMd, isNot(contains('1C:AB:34:A1:20:13')));
      expect(maskedMd, contains('1C:AB:34:**:**:**'));
    });

    test('single AP with two VAPs on same channel does NOT trigger false co-channel warning', () {
      final scan = <WifiNetwork>[
        const WifiNetwork(
          ssid: 'Solo-Work',
          bssid: '38:22:D6:10:20:11',
          rssiDbm: -60,
          channel: 149,
          channelWidthMhz: 40,
          frequencyMhz: 5745,
          band: '5 GHz',
          phyMode: 'Wi-Fi 6 (802.11ax)',
          security: 'WPA3-SAE',
        ),
        const WifiNetwork(
          ssid: 'Solo-Guest',
          bssid: '38:22:D6:10:20:12',
          rssiDbm: -61,
          channel: 149,
          channelWidthMhz: 40,
          frequencyMhz: 5745,
          band: '5 GHz',
          phyMode: 'Wi-Fi 6 (802.11ax)',
          security: 'WPA2-PSK',
        ),
      ];

      final report = WifiAnalyzer.analyze(scan);
      expect(report.physicalAps.length, 1);
      expect(report.physicalAps.first.vaps.length, 2);
      expect(report.issues, isEmpty);
      expect(report.score, 100);
    });

    test('merges co-located dual-band radios (2.4G :0x + 5G :1x) into one physical AP', () {
      final scan = <WifiNetwork>[
        const WifiNetwork(
          ssid: 'DualBand-Net',
          bssid: '38:22:D6:55:66:11',
          rssiDbm: -62,
          channel: 36,
          channelWidthMhz: 80,
          frequencyMhz: 5180,
          band: '5 GHz',
          phyMode: 'Wi-Fi 6 (802.11ax)',
          security: 'WPA3-SAE',
        ),
        const WifiNetwork(
          ssid: 'DualBand-Net',
          bssid: '38:22:D6:55:66:01',
          rssiDbm: -56,
          channel: 6,
          channelWidthMhz: 20,
          frequencyMhz: 2437,
          band: '2.4 GHz',
          phyMode: 'Wi-Fi 6 (802.11ax)',
          security: 'WPA3-SAE',
        ),
      ];

      final report = WifiAnalyzer.analyze(scan);
      expect(report.physicalAps.length, 1);
      expect(report.physicalAps.first.isDualBandMerged, isTrue);
      expect(report.physicalAps.first.bands, containsAll(['5 GHz', '2.4 GHz']));
    });
  });

  group('v2.10.0 WifiInfoPage & WifiHealthPage widget integration', () {
    testWidgets('renders aggregated AP/SSID/Raw modes and navigates to/from WifiHealthPage without overflow on 390px and 1280px', (tester) async {
      SharedPreferences.setMockInitialValues({'np_offline': true, 'np_theme': 'light'});
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(WifiService.channel, (call) async {
        if (call.method == 'getCurrentWifi') {
          return {
            'supported': true,
            'connected': true,
            'ssid': 'Corp-Office',
            'bssid': '1C:AB:34:A1:20:13',
            'rssiDbm': -67,
            'frequencyMhz': 5745,
            'channelWidthMhz': 40,
            'phyMode': 'Wi-Fi 4 (802.11n)',
            'security': 'Open',
            'source': 'Android WifiManager',
          };
        }
        if (call.method == 'scanWifi') {
          return {
            'supported': true,
            'source': 'Android WifiManager',
            'networks': [
              {
                'ssid': 'Corp-Office',
                'bssid': '1C:AB:34:A1:20:13',
                'rssiDbm': -67,
                'frequencyMhz': 5745,
                'channelWidthMhz': 40,
                'phyMode': 'Wi-Fi 4 (802.11n)',
                'security': 'Open',
                'isCurrent': true,
              },
              {
                'ssid': 'Corp-Guest',
                'bssid': '1C:AB:34:A1:20:11',
                'rssiDbm': -68,
                'frequencyMhz': 5745,
                'channelWidthMhz': 40,
                'phyMode': 'Wi-Fi 4 (802.11n)',
                'security': 'Open',
              },
              {
                'ssid': 'Corp-Office',
                'bssid': '1C:AB:34:B8:40:E3',
                'rssiDbm': -79,
                'frequencyMhz': 5745,
                'channelWidthMhz': 80,
                'phyMode': 'Wi-Fi 5 (802.11ac)',
                'security': 'Open',
              },
              {
                'ssid': 'ISP-Home',
                'bssid': '24:7E:51:D4:10:60',
                'rssiDbm': -72,
                'frequencyMhz': 2427,
                'channelWidthMhz': 20,
                'phyMode': 'Wi-Fi 4 (802.11n)',
                'security': 'WPA/WPA2-PSK',
              },
            ],
          };
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(WifiService.channel, null));

      final ctrl = AppController();
      await ctrl.load();
      addTearDown(ctrl.dispose);
      ctrl.openTool(ToolIds.wifiInfo);

      // Mobile 390x844
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(NetPulseApp(controller: ctrl));
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('周边扫描'));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.takeException(), isNull);

      // Main scan page shows slim Health entry bar and 3 aggregated APs (4 BSSIDs)
      expect(find.byKey(const Key('wifi_health_entry_bar')), findsOneWidget);
      expect(find.text('物理 AP (3)'), findsOneWidget);
      expect(find.text('H3C AP #1'), findsOneWidget);
      expect(find.text('2 SSID'), findsOneWidget);
      expect(find.text('Corp-Office'), findsWidgets);
      expect(find.text('Corp-Guest'), findsOneWidget);

      // Switch to SSID Roaming mode & Raw mode cleanly (all 3 fit inside 390px without clipping)
      await tester.tap(find.text('漫游 (3)'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('wifi_ssid_card_Corp-Office')), findsOneWidget);

      await tester.tap(find.text('原始 (4)'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);

      // Open dedicated RF Health Subpage
      await tester.tap(find.byKey(const Key('wifi_health_entry_bar')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(tester.takeException(), isNull);
      expect(find.text('射频健康体检报告'), findsOneWidget);

      // Scroll down to verify auto-detected H3C AC CLI commands card
      final healthScroll = find.byType(Scrollable).last;
      await tester.scrollUntilVisible(
        find.text('H3C AC 无线核查命令'),
        200,
        scrollable: healthScroll,
      );
      expect(find.text('H3C AC 无线核查命令'), findsOneWidget);

      // Scroll back up to tap jump-back -> Roaming comparison with highlight banner
      final roamingJump = find.byKey(const Key('wifi_issue_jump_roaming_Corp-Office'));
      await tester.scrollUntilVisible(
        roamingJump,
        -200,
        scrollable: healthScroll,
      );
      await tester.ensureVisible(roamingJump);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tap(roamingJump);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('wifi_highlight_banner')), findsOneWidget);
      expect(find.byKey(const Key('wifi_ssid_card_Corp-Office')), findsOneWidget);

      // Switch to Desktop 1280x860 & verify clean rendering
      tester.view.physicalSize = const Size(1280, 860);
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull);

      // Drain background RouteService timeout timers spawned by NetPulseApp IndexedStack
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
    });
  });
}

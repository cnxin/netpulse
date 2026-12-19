import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:netpulse/core/data/tool_registry.dart';
import 'package:netpulse/core/models/batch2_models.dart';
import 'package:netpulse/core/models/inventory_models.dart';
import 'package:netpulse/core/models/network_models.dart';
import 'package:netpulse/core/models/terminal_models.dart';
import 'package:netpulse/core/services/credential_vault.dart';
import 'package:netpulse/core/services/dns_service.dart';
import 'package:netpulse/core/services/inventory_store.dart';
import 'package:netpulse/core/services/local_shell_transport.dart';
import 'package:netpulse/core/services/terminal_transport.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_theme.dart';
import 'package:netpulse/core/utils/platform_info.dart';
import 'package:netpulse/features/probe/traceroute_view.dart';
import 'package:netpulse/features/toolbox/tools/assets_page.dart';
import 'package:netpulse/features/toolbox/tools/dns_page.dart';
import 'package:netpulse/features/toolbox/tools/snapshots_page.dart';
import 'package:netpulse/features/toolbox/tools/terminal_page.dart';

void main() {
  group('v2.6.0 registry & cross-tool navigation', () {
    test('registers assets and snapshots under ops (14 ops tools, 38 total)', () {
      expect(findToolMeta(ToolIds.assets)?.category, ToolModuleIds.ops);
      expect(findToolMeta(ToolIds.snapshots)?.category, ToolModuleIds.ops);
      expect(toolsInModule(ToolModuleIds.ops).length, 14);
      expect(kAllTools.length, 38);
    });

    test('AppController jumpToTraceroute, openTerminalTarget, openSnapshotsForDevice', () async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();

      ctrl.jumpToTraceroute('10.0.0.1', mtr: true);
      expect(ctrl.activeTab, MainTab.probe);
      var p = ctrl.consumePending()!;
      expect(p.probeSection, 'trace');
      expect(p.probeHost, '10.0.0.1');
      expect(p.probeAutoMtr, isTrue);

      ctrl.openTerminalTarget(
        profileId: 'prof_1',
        protocol: 'ssh',
        host: '10.0.0.2',
        port: 2222,
        openSftp: true,
      );
      expect(ctrl.activeTab, MainTab.toolbox);
      expect(ctrl.activeToolId, ToolIds.terminal);
      p = ctrl.consumePending()!;
      expect(p.terminalProfileId, 'prof_1');
      expect(p.terminalHost, '10.0.0.2');
      expect(p.terminalPort, 2222);
      expect(p.terminalOpenSftp, isTrue);

      ctrl.openSnapshotsForDevice('10.0.0.3');
      expect(ctrl.activeToolId, ToolIds.snapshots);
      p = ctrl.consumePending()!;
      expect(p.snapshotDeviceFilter, '10.0.0.3');
    });
  });

  group('v2.6.0 DeviceAssetStore', () {
    test('round-trips assets and excludes stray secret keys on export/import', () async {
      SharedPreferences.setMockInitialValues({});
      const asset = DeviceAsset(
        id: 'a1',
        name: 'core-sw-01',
        host: '10.0.0.1',
        group: 'Core',
        vendor: 'huawei',
        role: 'switch',
        tags: ['bgp', 'spine'],
        mac: '00:11:22:33:44:55',
        sshPort: 2222,
        note: 'rack A1',
        updatedAtIso: '2026-12-19T00:00:00.000Z',
      );
      await DeviceAssetStore.saveAssets([asset]);
      final loaded = await DeviceAssetStore.loadAssets();
      expect(loaded.length, 1);
      expect(loaded.first.name, 'core-sw-01');
      expect(loaded.first.sshPort, 2222);
      expect(loaded.first.tags, ['bgp', 'spine']);

      final exported = DeviceAssetStore.exportJson(loaded);
      expect(exported, contains('core-sw-01'));
      expect(exported, isNot(contains('"password"')));
      expect(exported, isNot(contains('"privateKey"')));
      expect(exported, isNot(contains('"community"')));

      // Inject secret-like fields into imported JSON and verify they are ignored.
      final decoded = jsonDecode(exported) as Map<String, dynamic>;
      final first = (decoded['assets'] as List).first as Map<String, dynamic>;
      expect(first.containsKey('password'), isFalse);
      expect(first.containsKey('privateKey'), isFalse);
      expect(first.containsKey('community'), isFalse);
      first['password'] = 'should-be-dropped';
      first['community'] = 'public';
      final imported = DeviceAssetStore.importJson(jsonEncode(decoded));
      final reExported = DeviceAssetStore.exportJson(imported);
      expect(reExported, isNot(contains('should-be-dropped')));
      expect(reExported, isNot(contains('"password"')));
      expect(reExported, isNot(contains('"community"')));
    });

    test('imports candidates from terminal profiles (excluding serial/local) and WOL devices', () {
      const profiles = [
        TerminalSessionProfile(id: 'p1', name: 'sw1', protocol: TerminalProtocol.ssh, host: '10.0.1.1', port: 2200),
        TerminalSessionProfile(id: 'p2', name: 'console', protocol: TerminalProtocol.serial, serialPath: '/dev/ttyUSB0'),
        TerminalSessionProfile(id: 'p3', name: 'sh', protocol: TerminalProtocol.local, serialPath: '/bin/sh'),
      ];
      final fromProf = DeviceAssetStore.fromTerminalProfiles(profiles);
      expect(fromProf.length, 1);
      expect(fromProf.first.sshPort, 2200);
      expect(fromProf.first.linkedTerminalProfileId, 'p1');

      const wol = [WolDevice(id: 'w1', name: 'nas', mac: 'aa:bb:cc:dd:ee:ff')];
      final fromWol = DeviceAssetStore.fromWolDevices(wol);
      expect(fromWol.length, 1);
      expect(fromWol.first.mac, 'AA:BB:CC:DD:EE:FF');
    });
  });

  group('v2.6.0 ConfigSnapshotStore', () {
    test('compresses, round-trips, deduplicates CRLF/LF via SHA-256, and rejects >512KB', () async {
      SharedPreferences.setMockInitialValues({});
      expect(snapshotCommandForVendor('huawei'), 'display current-configuration');
      expect(snapshotCommandForVendor('cisco'), 'show running-config');
      expect(snapshotCommandForVendor('juniper'), contains('display set'));

      const cfg = 'sysname CORE-SW-01\nvlan batch 10 20\ninterface Vlanif10\n ip address 10.0.10.1 24\n#\n';
      final r1 = await ConfigSnapshotStore.saveSnapshot(
        deviceName: 'CORE-SW-01',
        host: '10.0.0.1',
        vendor: 'huawei',
        content: cfg,
      );
      expect(r1.saved, isTrue);
      expect(r1.deduplicated, isFalse);
      expect(r1.meta, isNotNull);

      final loaded = await ConfigSnapshotStore.loadContent(r1.meta!.id);
      expect(loaded, cfg);

      // Identical content with CRLF line endings is deduplicated.
      final r2 = await ConfigSnapshotStore.saveSnapshot(
        deviceName: 'CORE-SW-01',
        host: '10.0.0.1',
        content: cfg.replaceAll('\n', '\r\n'),
      );
      expect(r2.saved, isFalse);
      expect(r2.deduplicated, isTrue);

      // Oversized payload (>512 KB) is rejected.
      final huge = 'a' * (ConfigSnapshotStore.maxRawBytes + 10);
      final r3 = await ConfigSnapshotStore.saveSnapshot(
        deviceName: 'CORE-SW-01',
        host: '10.0.0.1',
        content: huge,
      );
      expect(r3.saved, isFalse);
      expect(r3.error, contains('512 KB'));
    });

    test('evicts oldest snapshots beyond maxPerDevice (10)', () async {
      SharedPreferences.setMockInitialValues({});
      final base = DateTime.utc(2026, 12, 19, 10, 0, 0);
      for (var i = 0; i < 12; i++) {
        final r = await ConfigSnapshotStore.saveSnapshot(
          deviceName: 'SW-CAP',
          host: '10.0.2.1',
          content: 'config-version-$i\n',
          capturedAt: base.add(Duration(minutes: i)),
        );
        expect(r.saved, isTrue);
      }
      final index = await ConfigSnapshotStore.loadIndex();
      expect(index.length, ConfigSnapshotStore.maxPerDevice);
      expect(await ConfigSnapshotStore.loadContent(index.first.id), 'config-version-11\n');
      expect(await ConfigSnapshotStore.loadContent(index.last.id), 'config-version-2\n');
    });
  });

  group('v2.6.0 terminal enhancements', () {
    test('persists highlight rules and supports copyWith', () async {
      SharedPreferences.setMockInitialValues({});
      final defaults = await TerminalStore.loadHighlightRules();
      expect(defaults.length, kDefaultHighlightRules.length);

      final custom = [
        defaults.first.copyWith(name: 'Updated', ansiCode: '1;36', enabled: false),
        const HighlightRule(name: 'BGP', pattern: r'\bIdle\b', ansiCode: '1;31'),
      ];
      await TerminalStore.saveHighlightRules(custom);
      final loaded = await TerminalStore.loadHighlightRules();
      expect(loaded.length, 2);
      expect(loaded.first.name, 'Updated');
      expect(loaded.first.ansiCode, '1;36');
      expect(loaded.first.enabled, isFalse);
      expect(loaded.last.name, 'BGP');
    });

    test('tracks alt-screen and timestamps non-empty lines while skipping alt-screen', () {
      final hl = TerminalHighlighter()..setRules(const []);
      expect(hl.inAltScreen, isFalse);
      hl.apply('\x1B[?1049hfull screen');
      expect(hl.inAltScreen, isTrue);
      hl.observe('exit\x1B[?1049l');
      expect(hl.inAltScreen, isFalse);

      final ts = TerminalLineTimestamper();
      final fixed = DateTime(2026, 12, 19, 9, 5, 3);
      final stamped = ts.apply('line1\r\n\r\nline2', now: fixed);
      expect(stamped, contains('[09:05:03]'));
      expect(stamped, contains('line1'));
      expect(stamped, contains('line2'));

      // Continuation on same line must not inject a second timestamp.
      final cont = ts.apply(' tail\n', now: fixed);
      expect(cont, ' tail\n');

      // Alt-screen chunks are returned untouched.
      final skipped = ts.apply('vim-row', skip: true, now: fixed);
      expect(skipped, 'vim-row');
    });

    test('LocalShellTransport enforces protocol wiring and executable allowlist', () async {
      expect(TerminalProtocol.fromWire('local'), TerminalProtocol.local);
      if (PlatformInfo.isDesktop) {
        expect(LocalShellTransport.availableShells(), isNotEmpty);
        expect(LocalShellTransport.isAllowedShell('/tmp/not-a-shell'), isFalse);
        await expectLater(
          () => LocalShellTransport.connect(shell: '/tmp/not-a-shell'),
          throwsArgumentError,
        );
      }
    });
  });

  group('v2.6.0 TraceHop percentiles & ECMP', () {
    test('computes P50/P95/P99 and preserves recentSamples and alternateIps', () {
      final hop = TraceHop(
        hop: 3,
        ip: '192.0.2.1',
        rttsMs: const [10, 20, 30, 40, 100],
        recentSamples: const [10, null, 20, 30, 40, 100],
        alternateIps: const ['192.0.2.2', '192.0.2.3'],
        sent: 6,
        lost: 1,
      );
      expect(hop.p50Ms, closeTo(30.0, 0.001));
      expect(hop.p95Ms, closeTo(88.0, 0.001));
      expect(hop.p99Ms, closeTo(97.6, 0.001));
      expect(hop.recentSamples[1], isNull);
      expect(hop.alternateIps.length, 2);

      const empty = TraceHop(hop: 1);
      expect(empty.p50Ms, isNull);
      expect(empty.p95Ms, isNull);
      expect(empty.p99Ms, isNull);
    });
  });

  group('v2.6.0 DnsWireCodec (RFC 1035 / EDNS0)', () {
    test('encodes query with RD+AD and EDNS0 OPT DO bit', () {
      final pkt = DnsWireCodec.encodeQuery('example.com.', 1, id: 0xABCD, dnssecOk: true);
      final bd = ByteData.sublistView(pkt);
      expect(bd.getUint16(0), 0xABCD);
      expect(bd.getUint16(2) & 0x0120, 0x0120); // RD + AD
      expect(bd.getUint16(4), 1); // QDCOUNT
      expect(bd.getUint16(10), 1); // ARCOUNT (EDNS0 OPT)
      // Last 11 bytes are EDNS0 OPT (0x00, type=41, class=4096, ext/ver=0, flags=0x8000, rdlen=0)
      final opt = pkt.sublist(pkt.length - 11);
      expect(opt[0], 0);
      expect((opt[1] << 8) | opt[2], 41);
      expect((opt[7] << 8) | opt[8], 0x8000);
    });

    test('decodes compressed A + RRSIG response with AD flag', () {
      // Header: id=0x1234, flags=0x81A0 (QR=1, RD=1, RA=1, AD=1, RCODE=0), QD=1, AN=2
      final pkt = Uint8List.fromList([
        0x12, 0x34, 0x81, 0xA0, 0x00, 0x01, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00,
        // Question at offset 12: example.com IN A
        7, ...utf8.encode('example'), 3, ...utf8.encode('com'), 0,
        0x00, 0x01, 0x00, 0x01,
        // Answer 1: pointer -> 12, A, IN, TTL=300, 93.184.216.34
        0xC0, 0x0C, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x01, 0x2C, 0x00, 0x04,
        93, 184, 216, 34,
        // Answer 2: pointer -> 12, RRSIG (46), IN, TTL=300, dummy 4 bytes
        0xC0, 0x0C, 0x00, 0x2E, 0x00, 0x01, 0x00, 0x00, 0x01, 0x2C, 0x00, 0x04,
        1, 2, 3, 4,
      ]);
      final res = DnsWireCodec.decodeResponse(pkt);
      expect(res.id, 0x1234);
      expect(res.rcode, 0);
      expect(res.ad, isTrue);
      expect(res.hasRrsig, isTrue);
      expect(res.answers.length, 1); // RRSIG filtered out of comparison rows
      expect(res.answers.first.name, 'example.com');
      expect(res.answers.first.type, 'A');
      expect(res.answers.first.ttl, 300);
      expect(res.answers.first.data, '93.184.216.34');
    });

    test('rejects cyclic compression pointers with FormatException', () {
      // Question name at offset 12 points directly to offset 12 (self-loop).
      final cyclic = Uint8List.fromList([
        0x00, 0x01, 0x81, 0x80, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0xC0, 0x0C, 0x00, 0x01, 0x00, 0x01,
      ]);
      expect(() => DnsWireCodec.decodeResponse(cyclic), throwsFormatException);
    });
  });

  group('v2.6.0 widgets at desktop, medium & mobile sizes', () {
    Future<AppController> mkCtrl() async {
      SharedPreferences.setMockInitialValues({
        'np_offline': true,
        'np_dns_proxy_mode': 'direct',
      });
      await DeviceAssetStore.saveAssets(const [
        DeviceAsset(
          id: 'w_a1',
          name: 'CORE-SW-01',
          host: '10.0.0.1',
          group: 'Core',
          vendor: 'huawei',
          role: 'switch',
          tags: ['BGP', 'Spine'],
          mac: '00:11:22:33:44:55',
          note: '机柜 A-01',
          updatedAtIso: '2026-12-19T00:00:00.000Z',
        ),
      ]);
      await ConfigSnapshotStore.saveSnapshot(
        deviceName: 'CORE-SW-01',
        host: '10.0.0.1',
        vendor: 'huawei',
        command: 'display current-configuration',
        source: 'ssh',
        note: '变更前',
        content: 'sysname CORE-SW-01\nvlan 10\n',
      );
      await ConfigSnapshotStore.saveSnapshot(
        deviceName: 'CORE-SW-01',
        host: '10.0.0.1',
        vendor: 'huawei',
        command: 'display current-configuration',
        source: 'buffer',
        note: '变更后',
        content: 'sysname CORE-SW-01\nvlan 10\nvlan 20\n',
      );
      final ctrl = AppController();
      await ctrl.load();
      return ctrl;
    }

    Widget wrap(AppController ctrl, Widget child) => AppScope(
          controller: ctrl,
          child: MaterialApp(theme: AppTheme.light(), home: Scaffold(body: child)),
        );

    testWidgets('AssetsPage, SnapshotsPage, TerminalPage, DnsPage, TracerouteView render with zero overflow',
        (tester) async {
      final ctrl = await mkCtrl();
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const sampleHops = [
        TraceHop(
          hop: 1,
          ip: '10.0.0.1',
          rttsMs: [1.2, 1.5, 2.0, 1.8],
          recentSamples: [1.2, 1.5, null, 2.0, 1.8],
          alternateIps: ['10.0.0.2'],
          sent: 5,
          lost: 1,
        ),
        TraceHop(
          hop: 2,
          ip: '203.0.113.10',
          rttsMs: [12.0, 14.0, 18.0, 15.0],
          recentSamples: [12.0, 14.0, 18.0, 15.0],
          sent: 4,
          lost: 0,
          isTarget: true,
        ),
      ];
      const sampleDns = [
        DnsResolverResult(
          resolverName: '阿里 DoT',
          endpoint: 'tls://223.5.5.5:853',
          elapsedMs: 24,
          routeLabel: 'DoT 853 直连',
          dnssecAd: true,
          hasRrsig: true,
          responseBytes: 186,
          answers: [DnsAnswer(name: 'example.com', type: 'A', ttl: 300, data: '93.184.216.34')],
        ),
      ];

      for (final size in const [Size(1280, 800), Size(680, 800), Size(390, 844)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        final pages = <Widget>[
          const AssetsPage(),
          const SnapshotsPage(),
          const TerminalPage(),
          const DnsPage(initialResults: sampleDns),
          const SingleChildScrollView(
            padding: EdgeInsets.all(12),
            child: TracerouteView(initialHops: sampleHops),
          ),
        ];
        for (final page in pages) {
          await tester.pumpWidget(wrap(ctrl, page));
          await tester.pump(const Duration(milliseconds: 80));
          expect(tester.takeException(), isNull, reason: '${page.runtimeType} failed at $size');
        }
      }
    });
  });
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/app.dart';
import 'package:netpulse/core/models/batch2_models.dart';
import 'package:netpulse/core/models/batch3_models.dart';
import 'package:netpulse/core/models/inventory_models.dart';
import 'package:netpulse/core/models/network_models.dart';
import 'package:netpulse/core/models/ops_models.dart';
import 'package:netpulse/core/models/terminal_models.dart';
import 'package:netpulse/core/models/v2_models.dart';
import 'package:netpulse/core/services/api_debug_service.dart';
import 'package:netpulse/core/services/credential_vault.dart';
import 'package:netpulse/core/services/inventory_store.dart';
import 'package:netpulse/core/services/lan_scanner_service.dart';
import 'package:netpulse/core/services/monitor_service.dart';
import 'package:netpulse/core/services/snmp_service.dart';
import 'package:netpulse/core/services/snmp_v3_usm.dart';
import 'package:netpulse/core/services/socket_debug_service.dart';
import 'package:netpulse/core/services/ssl_service.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/utils/codec_recipe_engine.dart';
import 'package:netpulse/core/utils/config_lint_engine.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CredentialVault.instance.lock();
  });

  tearDown(() {
    CredentialVault.instance.lock();
  });

  group('CredentialVault async KDF, auto-lock, and password rotation', () {
    test('deriveKeyAsync in background Isolate matches synchronous deriveKey', () async {
      final salt = Uint8List.fromList(List.generate(16, (i) => i + 1));
      final syncKey = CredentialVault.deriveKey('VaultPass#123', salt, iterations: 2000);
      final asyncKey = await CredentialVault.deriveKeyAsync(
        'VaultPass#123',
        salt,
        iterations: 2000,
        useIsolate: true,
      );
      expect(asyncKey, equals(syncKey));
    });

    test('idle auto-lock locks the vault and records lockedByTimeout', () async {
      final vault = CredentialVault.instance;
      expect(await vault.unlockOrCreate('AutoLock#123', iterations: 500), isTrue);
      expect(vault.isUnlocked, isTrue);

      vault.touchActivity(overrideTimeout: const Duration(milliseconds: 40));
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(vault.isUnlocked, isFalse);
      expect(vault.lockedByTimeout, isTrue);
    });

    test('rotateVaultPassword re-encrypts vault and encrypted snapshots losslessly', () async {
      final vault = CredentialVault.instance;
      expect(await vault.unlockOrCreate('OldMaster#1', iterations: 500), isTrue);
      await vault.putAppSecret('demo_slot', 'super-secret-value');

      final saveRes = await ConfigSnapshotStore.saveSnapshot(
        deviceName: 'Core-SW-01',
        host: '10.0.0.1',
        vendor: 'huawei',
        content: 'sysname Core-SW-01\nsnmp-agent community read simple SecretRO\n',
      );
      expect(saveRes.saved, isTrue);
      expect(saveRes.meta?.encrypted, isTrue);

      // Wrong current password must fail without damaging existing data
      final wrong = await ConfigSnapshotStore.rotateVaultPassword(
        currentPassword: 'WrongPassword',
        newPassword: 'NewMaster#2',
        iterations: 500,
      );
      expect(wrong.ok, isFalse);
      expect(await ConfigSnapshotStore.loadContent(saveRes.meta!.id), contains('SecretRO'));

      // Correct current password rotates vault + re-encrypts snapshot
      final ok = await ConfigSnapshotStore.rotateVaultPassword(
        currentPassword: 'OldMaster#1',
        newPassword: 'NewMaster#2',
        iterations: 500,
      );
      expect(ok.ok, isTrue);
      expect(ok.reencryptedSnapshots, 1);

      vault.lock();
      expect(await vault.unlockOrCreate('OldMaster#1'), isFalse);
      expect(await vault.unlockOrCreate('NewMaster#2'), isTrue);
      expect(vault.getAppSecret('demo_slot'), 'super-secret-value');
      expect(await ConfigSnapshotStore.loadContent(saveRes.meta!.id), contains('SecretRO'));
    });
  });

  group('MonitorService background polling, persistence & webhook alerts', () {
    test('detects down/recovery transitions, persists events, and formats webhooks', () async {
      var seqCall = 0;
      final sentWebhooks = <(Uri, Map<String, dynamic>)>[];
      final sentNotifs = <(String, String)>[];

      final service = MonitorService(
        probeRunner: (target, seq) async {
          seqCall++;
          // Poll 1: ok -> Poll 2: timeout (down!) -> Poll 3: ok (recovered!)
          final isDown = seqCall == 2;
          return ProbeSample(
            seq: seq,
            target: target.host,
            timestamp: DateTime(2026, 12, 22, 10, 0, seq),
            status: isDown ? ProbeStatus.timeout : ProbeStatus.ok,
            rttMs: isDown ? null : 12.5,
            message: isDown ? '请求超时' : null,
          );
        },
        webhookSender: (uri, payload) async {
          sentWebhooks.add((uri, payload));
          return (ok: true, message: 'OK');
        },
        desktopNotifier: (title, body) async {
          sentNotifs.add((title, body));
        },
      );

      expect(service.setWebhookUrl('javascript:alert(1)'), isNotNull);
      expect(
        service.setWebhookUrl('https://open.feishu.cn/open-apis/bot/v2/hook/demo-token'),
        isNull,
      );
      await service.setDesktopNotify(true);

      const target = MonitorTarget(
        id: 't1',
        name: '核心网关',
        host: '10.0.0.1',
        mode: ProbeMode.ping,
      );

      expect(await service.pollNow(overrideTargets: const [target]), isEmpty);
      expect(service.upCount, 1);
      expect(service.downCount, 0);

      final downEvents = await service.pollNow(overrideTargets: const [target]);
      expect(downEvents.length, 1);
      expect(downEvents.first.isDown, isTrue);
      expect(service.downCount, 1);

      final upEvents = await service.pollNow(overrideTargets: const [target]);
      expect(upEvents.length, 1);
      expect(upEvents.first.isDown, isFalse);
      expect(service.events.length, 2);

      // Give unawaited async dispatchers a microtask turn
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sentWebhooks.length, 2);
      expect(sentWebhooks.first.$2['msg_type'], 'text');
      expect((sentWebhooks.first.$2['content'] as Map)['text'], contains('[掉线告警]'));
      expect(sentNotifs.length, 2);

      final csv = service.exportEventsCsv(privacyMode: true);
      expect(csv, contains('核心网关'));

      // Reload into a fresh instance to verify persistence
      final reloaded = MonitorService();
      await reloaded.load();
      expect(reloaded.events.length, 2);
      service.dispose();
      reloaded.dispose();
    });

    test('adapts DingTalk, WeCom, and Generic webhook payload schemas', () {
      final ev = MonitorEvent(
        timestamp: DateTime(2026, 12, 22, 11, 0),
        targetName: 'GW',
        isDown: true,
        message: 'timeout',
      );
      final ding = MonitorService.buildWebhookPayload(
        uri: Uri.parse('https://oapi.dingtalk.com/robot/send?access_token=abc'),
        event: ev,
        endpoint: '10.0.0.1',
      );
      expect(ding['msgtype'], 'text');

      final generic = MonitorService.buildWebhookPayload(
        uri: Uri.parse('https://hooks.example.com/alert'),
        event: ev,
        endpoint: '10.0.0.1',
      );
      expect(generic['event'], 'down');
      expect(generic['target'], 'GW');
    });
  });

  group('Root rebuild isolation & lazy tab mounting', () {
    testWidgets('non-theme updates do not notify themeModeNotifier and tabs mount lazily', (tester) async {
      SharedPreferences.setMockInitialValues({'np_offline': true, 'np_theme': 'light'});
      final ctrl = AppController();
      await ctrl.load();

      var themeRebuilds = 0;
      ctrl.themeModeNotifier.addListener(() => themeRebuilds++);

      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(NetPulseApp(controller: ctrl));
      await tester.pump(const Duration(milliseconds: 80));

      // Non-theme state mutations must not trigger themeModeNotifier
      ctrl.setPrivacyMode(true);
      ctrl.triggerGlobalRefresh();
      await tester.pump(const Duration(milliseconds: 50));
      expect(themeRebuilds, 0);

      // Theme change updates themeModeNotifier exactly once
      ctrl.setThemeMode(ThemeMode.dark);
      await tester.pump(const Duration(milliseconds: 50));
      expect(themeRebuilds, 1);

      // Visiting another tab mounts it lazily without exceptions
      ctrl.selectTab(MainTab.settings);
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('空闲自动锁定超时'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pump(const Duration(seconds: 5));
      ctrl.dispose();
    });
  });

  group('API Debug cURL import, multipart body & proxy', () {
    test('parseCurl parses method, headers, bearer auth, JSON body, query params, and -k', () {
      const cmd = r'''
curl -k -X POST 'https://api.example.com/v1/items?page=2&tag=net' \
  -H 'Authorization: Bearer tok_demo_123' \
  -H 'X-Custom: hello' \
  --data-raw '{"name":"switch-01"}'
''';
      final parsed = ApiDebugService.parseCurl(cmd);
      expect(parsed.error, isNull);
      expect(parsed.insecure, isTrue);
      final req = parsed.request!;
      expect(req.method, 'POST');
      expect(req.url, 'https://api.example.com/v1/items');
      expect(req.params.length, 2);
      expect(req.authType, ApiAuthType.bearer);
      expect(req.authToken, 'tok_demo_123');
      expect(req.bodyType, 'json');
      expect(req.body, '{"name":"switch-01"}');
      expect(req.headers.any((h) => h.key == 'X-Custom' && h.value == 'hello'), isTrue);
    });

    test('parseCurl parses -F multipart fields and send() posts real multipart/form-data', () async {
      final parsed = ApiDebugService.parseCurl(
        "curl https://upload.example.com/put -F 'env=prod' -F 'cfg=@/tmp/a.cfg'",
      );
      expect(parsed.request?.method, 'POST');
      expect(parsed.request?.bodyType, 'multipart');
      expect(parsed.multipartFields.length, 2);
      expect(parsed.multipartFields[1].isFile, isTrue);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      String? receivedCt;
      String? receivedBody;
      server.listen((req) async {
        receivedCt = req.headers.value(HttpHeaders.contentTypeHeader);
        receivedBody = await utf8.decoder.bind(req).join();
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write('{"ok":true}');
        await req.response.close();
      });

      final res = await HttpOverrides.runWithHttpOverrides(
        () => ApiDebugService.send(
          ApiRequestItem(
            id: 'mp1',
            name: 'upload',
            method: 'POST',
            url: 'http://127.0.0.1:${server.port}/upload',
            bodyType: 'multipart',
          ),
          proxyMode: 'direct',
          multipartFields: [
            const ApiMultipartField(name: 'env', value: 'prod'),
            ApiMultipartField(
              name: 'file',
              isFile: true,
              fileName: 'router.cfg',
              fileBytes: Uint8List.fromList(utf8.encode('sysname R1\n')),
            ),
          ],
        ),
        _DirectHttpOverrides(),
      );

      expect(res.error, isNull);
      expect(res.statusCode, 200);
      expect(receivedCt, startsWith('multipart/form-data; boundary='));
      expect(receivedBody, contains('name="env"'));
      expect(receivedBody, contains('prod'));
      expect(receivedBody, contains('filename="router.cfg"'));
      expect(receivedBody, contains('sysname R1'));
    });
  });

  group('LAN Scanner mDNS merge', () {
    test('mergeDiscoveredServices enriches .local hostname, ports and kind without MAC', () {
      final found = <String, LanDevice>{
        '192.168.1.50': const LanDevice(ip: '192.168.1.50', online: true),
      };
      LanScannerService.mergeDiscoveredServices(
        found,
        const [
          DiscoveredService(
            protocol: 'mDNS',
            name: 'Office LaserJet',
            serviceType: '_ipp._tcp',
            ip: '192.168.1.50',
            host: 'laserjet-office.local',
            port: 631,
          ),
          DiscoveredService(
            protocol: 'mDNS',
            name: 'Living Room TV',
            serviceType: '_airplay._tcp',
            ip: '192.168.1.60',
            host: 'apple-tv.local',
            port: 7000,
          ),
        ],
        const {'192.168.1.50', '192.168.1.60'},
      );

      expect(found['192.168.1.50']?.hostname, 'laserjet-office.local');
      expect(found['192.168.1.50']?.ports.map((p) => p.port), contains(631));
      expect(
        LanScannerService.inferDeviceKind(
          isGateway: false,
          isSelf: false,
          hostname: found['192.168.1.50']?.hostname,
          ports: found['192.168.1.50']!.ports,
        ),
        'printer',
      );
      expect(found['192.168.1.60']?.hostname, 'apple-tv.local');
      expect(
        LanScannerService.inferDeviceKind(
          isGateway: false,
          isSelf: false,
          hostname: found['192.168.1.60']?.hostname,
          ports: found['192.168.1.60']!.ports,
        ),
        'tv',
      );
    });
  });

  group('Full v3 workspace backup & restore', () {
    test('exports and restores workspace stores while keeping terminal secrets stripped', () async {
      final ctrl = AppController();
      await ctrl.load();

      await DeviceAssetStore.saveAssets(const [
        DeviceAsset(
          id: 'a1',
          name: 'Core-FW',
          host: '10.10.0.1',
          vendor: 'huawei',
          role: 'firewall',
          updatedAtIso: '2026-12-22T10:00:00Z',
        ),
      ]);
      await TerminalStore.saveProfiles(const [
        TerminalSessionProfile(
          id: 'p1',
          name: 'Core-FW SSH',
          protocol: TerminalProtocol.ssh,
          host: '10.10.0.1',
          username: 'admin',
          hasSavedSecret: true,
        ),
      ]);
      await SslService.saveBatchWatchlist('example.com:443\ngithub.com:443');
      await SocketPresetStore.saveTemplates(const [
        SocketPacketTemplate(id: 'st1', name: 'Ping', protocol: 'tcp', payload: 'PING\r\n'),
      ]);
      await CodecRecipeStore.save(const [
        SavedRecipe(
          id: 'r1',
          name: 'B64->Hex',
          steps: [RecipeStep(id: 's1', op: 'b64_enc')],
        ),
      ]);

      final exported = await ctrl.exportFullConfigJson(includeWorkspaceData: true);
      final preview = ctrl.inspectConfigImport(exported);
      expect(preview.error, isNull);
      expect(preview.workspaceModules, isNotEmpty);

      // Wipe storage and import into a fresh controller
      SharedPreferences.setMockInitialValues({});
      final ctrl2 = AppController();
      await ctrl2.load();
      final err = await ctrl2.importFullConfigJson(exported);
      expect(err, isNull);

      final restoredAssets = await DeviceAssetStore.loadAssets();
      expect(restoredAssets.length, 1);
      expect(restoredAssets.first.name, 'Core-FW');

      final restoredProfiles = await TerminalStore.loadProfiles();
      expect(restoredProfiles.length, 1);
      expect(restoredProfiles.first.hasSavedSecret, isFalse);

      expect(await SslService.loadBatchWatchlist(), contains('github.com:443'));
      expect((await SocketPresetStore.loadTemplates()).first.name, 'Ping');
      expect((await CodecRecipeStore.load()).first.name, 'B64->Hex');

      ctrl.dispose();
      ctrl2.dispose();
    });
  });

  group('Firewall ConfigLint rules (USG / SecPath / Hillstone / Sangfor)', () {
    test('detects Huawei USG vendor and triggers FW-001, FW-002, FW-003 without false positives', () {
      const usgCfg = '''
#
sysname FW-EDGE-01
#
firewall zone untrust
 add interface GigabitEthernet1/0/1
#
interface GigabitEthernet1/0/1
 description WAN_UPLINK
 ip address 203.0.113.2 255.255.255.252
 service-manage http permit
 service-manage all permit
#
security-policy
 rule name ALLOW_ALL_TEMP
  source-zone any
  destination-zone any
  action permit
 rule name DISABLED_ANY
  disable
  source-zone any
  destination-zone any
  action permit
 rule name WEB_OUT
  source-zone trust
  destination-zone untrust
  source-address 10.0.0.0 24
  service https
  action permit
  session logging enable
#
ntp-service unicast-server 10.0.0.123
info-center loghost 10.0.0.51
''';
      final res = ConfigLintEngine.analyze(usgCfg);
      expect(res.detectedVendor, 'huawei_usg');
      final ruleIds = res.findings.map((f) => f.ruleId).toSet();
      expect(ruleIds, contains('FW-001'));
      expect(ruleIds, contains('FW-002'));
      expect(ruleIds, contains('FW-003'));
      // Disabled rule must NOT trigger FW-001, and logged WEB_OUT must NOT trigger FW-001
      expect(
        res.findings.where((f) => f.ruleId == 'FW-001').length,
        1,
      );
      expect(
        res.findings.firstWhere((f) => f.ruleId == 'FW-001').section,
        contains('ALLOW_ALL_TEMP'),
      );
    });

    test('detects Hillstone StoneOS any-any permit and plaintext manage service', () {
      const hillstoneCfg = '''
hostname SG-6000-EDGE
ip vrouter trust-vr
interface ethernet0/1
 zone untrust
 manage telnet
rule id 1
 src-zone trust
 dst-zone untrust
 src-addr any
 dst-addr any
 service any
 action permit
''';
      final res = ConfigLintEngine.analyze(hillstoneCfg);
      expect(res.detectedVendor, 'hillstone');
      final ruleIds = res.findings.map((f) => f.ruleId).toSet();
      expect(ruleIds, containsAll(['FW-001', 'FW-002', 'FW-003']));
    });
  });

  group('SNMPv3 USM crypto codec & loopback engine discovery', () {
    test('round-trips noAuthNoPriv, authNoPriv (SHA-256), authPriv (AES-128) and rejects tampering', () {
      final engine = SnmpV3EngineParams(
        engineId: Uint8List.fromList([0x80, 0x00, 0x1F, 0x88, 0x80, 0x11, 0x22, 0x33, 0x44]),
        engineBoots: 7,
        engineTime: 4200,
      );

      for (final level in SnmpV3SecurityLevel.values) {
        final creds = SnmpV3Credentials(
          username: 'netops_ro',
          securityLevel: level,
          authProtocol: SnmpV3AuthProtocol.sha256,
          authPassphrase: 'AuthPassword#2026',
          privPassphrase: 'PrivPassword#2026',
          contextName: 'vrf-mgmt',
        );

        final encoded = SnmpV3Usm.encodeMessage(
          msgId: 1001,
          requestId: 2002,
          pduTag: SnmpCodec.pduGetResponse,
          responseVarBinds: const [
            SnmpVarBind(
              oid: '1.3.6.1.2.1.1.5.0',
              type: SnmpValueType.octetString,
              stringValue: 'CORE-SW-V3',
              displayValue: 'CORE-SW-V3',
            ),
          ],
          credentials: creds,
          engine: engine,
        );

        final decoded = SnmpV3Usm.decodeMessage(encoded, credentials: creds);
        expect(decoded.msgId, 1001);
        expect(decoded.requestId, 2002);
        expect(decoded.userName, 'netops_ro');
        expect(decoded.contextName, 'vrf-mgmt');
        expect(decoded.authenticated, level.usesAuth);
        expect(decoded.varBinds.length, 1);
        expect(decoded.varBinds.first.displayValue, 'CORE-SW-V3');

        if (level.usesAuth) {
          final tampered = Uint8List.fromList(encoded);
          tampered[tampered.length - 1] ^= 0xFF;
          expect(
            () => SnmpV3Usm.decodeMessage(tampered, credentials: creds),
            throwsA(isA<SnmpException>()),
          );
        }
      }
    });

    test('performs real loopback UDP SNMPv3 engine discovery + authPriv GET', () async {
      final serverSock = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(serverSock.close);

      final engine = SnmpV3EngineParams(
        engineId: Uint8List.fromList([0x80, 0x00, 0x07, 0xDB, 0x03, 0xAA, 0xBB, 0xCC]),
        engineBoots: 3,
        engineTime: 120,
      );
      const creds = SnmpV3Credentials(
        username: 'netpulse_v3',
        securityLevel: SnmpV3SecurityLevel.authPriv,
        authProtocol: SnmpV3AuthProtocol.sha256,
        authPassphrase: 'AuthPass#2026!',
        privPassphrase: 'PrivPass#2026!',
      );

      var sawDiscovery = false;
      var sawAuthPrivGet = false;

      serverSock.listen((ev) {
        if (ev != RawSocketEvent.read) return;
        final dg = serverSock.receive();
        if (dg == null) return;
        if (!sawDiscovery) {
          final probe = SnmpV3Usm.decodeMessage(dg.data);
          expect(probe.authoritativeEngineId, isEmpty);
          expect(probe.userName, isEmpty);
          sawDiscovery = true;
          final report = SnmpV3Usm.encodeMessage(
            msgId: probe.msgId,
            requestId: probe.requestId,
            pduTag: SnmpV3Usm.pduReport,
            responseVarBinds: const [
              SnmpVarBind(
                oid: '1.3.6.1.6.3.15.1.1.4.0',
                type: SnmpValueType.counter32,
                intValue: 1,
                displayValue: '1',
              ),
            ],
            credentials: const SnmpV3Credentials(
              username: '',
              securityLevel: SnmpV3SecurityLevel.noAuthNoPriv,
            ),
            engine: engine,
            reportable: false,
          );
          serverSock.send(report, dg.address, dg.port);
        } else {
          final req = SnmpV3Usm.decodeMessage(dg.data, credentials: creds);
          expect(req.authenticated, isTrue);
          sawAuthPrivGet = true;
          final reply = SnmpV3Usm.encodeMessage(
            msgId: req.msgId,
            requestId: req.requestId,
            pduTag: SnmpCodec.pduGetResponse,
            responseVarBinds: const [
              SnmpVarBind(
                oid: '1.3.6.1.2.1.1.1.0',
                type: SnmpValueType.octetString,
                stringValue: 'Huawei VRP SNMPv3 Mock',
                displayValue: 'Huawei VRP SNMPv3 Mock',
              ),
            ],
            credentials: creds,
            engine: engine,
            reportable: false,
          );
          serverSock.send(reply, dg.address, dg.port);
        }
      });

      final vbs = await SnmpService.get(
        host: '127.0.0.1',
        port: serverSock.port,
        community: '',
        version: SnmpVersion.v3,
        v3: creds,
        oids: const ['1.3.6.1.2.1.1.1.0'],
      );

      expect(sawDiscovery, isTrue);
      expect(sawAuthPrivGet, isTrue);
      expect(vbs.length, 1);
      expect(vbs.first.displayValue, 'Huawei VRP SNMPv3 Mock');
    });
  });
}

class _DirectHttpOverrides extends HttpOverrides {}

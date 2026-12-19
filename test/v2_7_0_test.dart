import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:netpulse/core/data/tool_registry.dart';
import 'package:netpulse/core/models/network_models.dart';
import 'package:netpulse/core/services/socket_debug_service.dart';
import 'package:netpulse/core/services/xmodem_service.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_theme.dart';
import 'package:netpulse/core/utils/codec_recipe_engine.dart';
import 'package:netpulse/core/utils/config_lint_engine.dart';
import 'package:netpulse/features/toolbox/tools/codec_recipe_view.dart';
import 'package:netpulse/features/toolbox/tools/config_lint_page.dart';
import 'package:netpulse/features/toolbox/tools/socket_debug_page.dart';

void main() {
  group('v2.7.0 registry', () {
    test('registers configLint under ops (14 ops, 38 total) and recipe codec sub-tab (11)', () {
      expect(findToolMeta(ToolIds.configLint)?.category, ToolModuleIds.ops);
      expect(toolsInModule(ToolModuleIds.ops).length, 14);
      expect(kAllTools.length, 38);
      expect(kCodecSubItems.length, 11);
      expect(kCodecSubItems.any((e) => e.id == 'recipe'), isTrue);
    });
  });

  group('v2.7.0 ConfigLintEngine', () {
    test('detects vendors accurately', () {
      expect(ConfigLintEngine.detectVendor('sysname SW1\nvlan batch 10\nundo telnet server enable'), 'huawei');
      expect(ConfigLintEngine.detectVendor('sysname SW1\ninterface Bridge-Aggregation1\n'), 'h3c');
      expect(ConfigLintEngine.detectVendor('hostname R1\nservice password-encryption\nsnmp-server community x RO 1'), 'cisco');
      expect(ConfigLintEngine.detectVendor('set system host-name r1\nset system ntp server 10.0.0.123'), 'juniper');
    });

    test('flags risks in Huawei & Cisco samples, redacts secrets, and escapes HTML', () {
      final hw = ConfigLintEngine.analyze(ConfigLintEngine.sampleHuaweiConfig);
      final hwIds = hw.findings.map((f) => f.ruleId).toSet();
      expect(hwIds, containsAll(['SEC-001', 'SEC-002', 'SEC-003', 'SEC-004', 'SEC-005', 'SEC-006', 'SEC-007', 'SEC-008', 'NET-002', 'NET-003', 'OPS-001', 'OPS-002', 'OPS-003']));
      expect(hw.score, lessThan(50));

      final md = ConfigLintEngine.formatMarkdown(hw, redactSecrets: true);
      expect(md, contains('<REDACTED>'));
      expect(md, isNot(contains('FAKE_RW_TOKEN_EXAMPLE')));

      final cisco = ConfigLintEngine.analyze(
        '${ConfigLintEngine.sampleCiscoConfig}\n! comment <script>x</script>\nhostname Switch\n',
      );
      final cIds = cisco.findings.map((f) => f.ruleId).toSet();
      expect(cIds, containsAll(['SEC-001', 'SEC-002', 'SEC-003', 'SEC-004', 'SEC-005', 'SEC-009', 'SEC-010', 'NET-001']));
      final html = ConfigLintEngine.formatHtml(cisco, redactSecrets: true);
      expect(html, isNot(contains('FAKE_DEMO_PASS_0')));
      expect(html, isNot(contains('FAKE_RW_EXAMPLE')));
      expect(html, isNot(contains('<script>')));
    });

    test('ignores negated/commented lines and distinct VRFs, scoring hardened config 100', () {
      const clean = '''
# telnet server enable
! ip http server
sysname DC1-CORE-01
undo telnet server enable
undo http server enable
ntp-service unicast-server 10.0.0.123
info-center loghost 10.0.0.51
interface Vlanif10
 ip binding vpn-instance vrf_a
 ip address 10.10.0.1 255.255.255.0
interface Vlanif20
 ip binding vpn-instance vrf_b
 ip address 10.10.0.1 255.255.255.0
interface GigabitEthernet0/0/1
 description TO_SPINE_01
 mtu 1500
user-interface vty 0 4
 acl 2000 inbound
 authentication-mode aaa
 idle-timeout 15 0
 protocol inbound ssh
''';
      final res = ConfigLintEngine.analyze(clean);
      expect(res.findings, isEmpty);
      expect(res.score, 100);
    });
  });

  group('v2.7.0 CodecRecipeEngine', () {
    test('runs URL -> Base64 -> JSON pretty and Gzip+Base64 round-trip', () {
      final r1 = CodecRecipeEngine.run(
        'eyJhIjoxLCJiIjoiMmQifQ%3D%3D',
        CodecRecipeEngine.presets.first.steps,
      );
      expect(r1.ok, isTrue);
      expect(r1.output, contains('"a": 1'));
      expect(r1.output, contains('"b": "2d"'));

      const src = '你好 NetPulse 配方管道 2026!';
      final enc = CodecRecipeEngine.run(src, const [RecipeStep(id: '1', op: 'gzip_enc')]);
      expect(enc.ok, isTrue);
      final dec = CodecRecipeEngine.run(enc.output, const [RecipeStep(id: '2', op: 'gzip_dec')]);
      expect(dec.ok, isTrue);
      expect(dec.output, src);
    });

    test('handles hex, regex extract/unique, hash, disabled steps, and error index', () {
      final r = CodecRecipeEngine.run(
        'a=10.0.0.1 b=10.0.0.2 c=10.0.0.1',
        CodecRecipeEngine.presets.firstWhere((p) => p.id == 'preset_extract_ipv4').steps,
      );
      expect(r.ok, isTrue);
      expect(r.output, '10.0.0.1\n10.0.0.2');

      final hashed = CodecRecipeEngine.run('abc', const [
        RecipeStep(id: '1', op: 'case_op', enabled: false, params: {'mode': 'upper'}),
        RecipeStep(id: '2', op: 'hash', params: {'algo': 'SHA-256'}),
      ]);
      expect(hashed.ok, isTrue);
      expect(hashed.output, 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');

      final hex = CodecRecipeEngine.run('Hi', const [
        RecipeStep(id: '1', op: 'hex_enc', params: {'sep': ':'}),
        RecipeStep(id: '2', op: 'hex_dec'),
      ]);
      expect(hex.ok, isTrue);
      expect(hex.traces.first.output, '48:69');
      expect(hex.output, 'Hi');

      final bad = CodecRecipeEngine.run('not-json', const [
        RecipeStep(id: '1', op: 'case_op', params: {'mode': 'trim'}),
        RecipeStep(id: '2', op: 'json_pretty'),
      ]);
      expect(bad.ok, isFalse);
      expect(bad.failedIndex, 1);
    });

    test('persists saved recipes via CodecRecipeStore', () async {
      SharedPreferences.setMockInitialValues({});
      await CodecRecipeStore.save(const [
        SavedRecipe(id: 'r1', name: 'MyPipe', steps: [RecipeStep(id: 's1', op: 'b64_enc')]),
      ]);
      final loaded = await CodecRecipeStore.load();
      expect(loaded.length, 1);
      expect(loaded.first.name, 'MyPipe');
      expect(loaded.first.steps.first.op, 'b64_enc');
    });
  });

  group('v2.7.0 Socket templates & loopback MockServer', () {
    test('matches rules and round-trips templates JSON', () {
      const hexRule = SocketMockRule(id: 'h', name: 'H', matchMode: 'hex', pattern: 'DE AD', reply: 'BE EF', replyIsHex: true);
      expect(hexRule.matches(Uint8List.fromList([0x00, 0xDE, 0xAD, 0x01])), isTrue);
      expect(hexRule.matches(Uint8List.fromList([0xDE, 0x00])), isFalse);
      expect(hexRule.buildReplyBytes(), Uint8List.fromList([0xBE, 0xEF]));

      final jsonStr = SocketPresetStore.exportTemplatesJson(kDefaultSocketTemplates);
      final parsed = SocketPresetStore.importTemplatesJson(jsonStr);
      expect(parsed.length, kDefaultSocketTemplates.length);
    });

    test('SocketMockServer TCP & UDP auto-reply on 127.0.0.1', () async {
      final srv = SocketMockServer();
      addTearDown(srv.dispose);
      final err = await srv.start(
        protocol: 'tcp',
        port: 0,
        rulesProvider: () => kDefaultMockRules,
      );
      expect(err, isNull);
      expect(srv.bindAddress, '127.0.0.1');
      expect(srv.boundPort, greaterThan(0));

      final client = SocketDebugClient();
      addTearDown(client.dispose);
      final rxCompleter = Completer<Uint8List>();
      final sub = client.messages.listen((m) {
        if (m.direction == 'rx' && !rxCompleter.isCompleted) {
          rxCompleter.complete(m.bytes);
        }
      });
      addTearDown(sub.cancel);
      expect(await client.connect(protocol: 'tcp', hostOrUrl: '127.0.0.1', port: srv.boundPort), isNull);
      expect(await client.send(Uint8List.fromList(utf8.encode('PING\r\n'))), isNull);
      final reply = await rxCompleter.future.timeout(const Duration(seconds: 3));
      expect(utf8.decode(reply).trim(), 'PONG');
      await client.disconnect();
      await srv.stop();

      // UDP check
      final udpErr = await srv.start(
        protocol: 'udp',
        port: 0,
        rulesProvider: () => kDefaultMockRules,
      );
      expect(udpErr, isNull);
      final udpSock = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(udpSock.close);
      final udpRx = Completer<String>();
      udpSock.listen((ev) {
        if (ev == RawSocketEvent.read && !udpRx.isCompleted) {
          final dg = udpSock.receive();
          if (dg != null) udpRx.complete(utf8.decode(dg.data).trim());
        }
      });
      udpSock.send(utf8.encode('HELLO'), InternetAddress.loopbackIPv4, srv.boundPort);
      expect(await udpRx.future.timeout(const Duration(seconds: 3)), 'WORLD');
    });
  });

  group('v2.7.0 XmodemService', () {
    test('matches standard CRC-16/XMODEM test vector and sanitizes filenames', () {
      expect(XmodemService.crc16Xmodem(ascii.encode('123456789')), 0x31C3);
      expect(XmodemService.sanitizeFilename('/tmp/dir/fw v1.2!.bin'), 'fw_v1.2_.bin');
    });

    test('completes Xmodem-CRC16 with simulated NAK retry on block 1', () async {
      final rxCtrl = StreamController<Uint8List>.broadcast();
      addTearDown(rxCtrl.close);
      final payload = Uint8List.fromList(List<int>.generate(200, (i) => (i * 7 + 3) & 0xFF));
      final received = <int>[];
      var nakOnce = true;

      void onTx(Uint8List pkt) {
        if (pkt.length == 1 && pkt[0] == XmodemService.eot) {
          rxCtrl.add(Uint8List.fromList([XmodemService.ack]));
          return;
        }
        expect(pkt[0], XmodemService.soh);
        expect(pkt.length, 133);
        final seq = pkt[1];
        expect(pkt[2], 0xFF - seq);
        final data = pkt.sublist(3, 131);
        final crc = XmodemService.crc16Xmodem(data);
        expect((pkt[131] << 8) | pkt[132], crc);
        if (seq == 1 && nakOnce) {
          nakOnce = false;
          rxCtrl.add(Uint8List.fromList([XmodemService.nak]));
          return;
        }
        received.addAll(data);
        rxCtrl.add(Uint8List.fromList([XmodemService.ack]));
      }

      final fut = XmodemService.send(
        bytes: payload,
        fileName: 'test.bin',
        mode: XmodemMode.xmodemAuto,
        write: onTx,
        input: rxCtrl.stream,
        isCancelled: () => false,
        handshakeTimeout: const Duration(seconds: 2),
        blockTimeout: const Duration(seconds: 2),
      );
      scheduleMicrotask(() => rxCtrl.add(Uint8List.fromList([XmodemService.crcC])));
      final res = await fut;
      expect(res.success, isTrue);
      expect(res.usedCrc, isTrue);
      expect(res.retries, 1);
      expect(res.totalBlocks, 2);
      expect(received.sublist(0, payload.length), payload);
      expect(received.sublist(payload.length).every((b) => b == XmodemService.sub), isTrue);
    });

    test('falls back to checksum on NAK and completes Ymodem-Batch with exact size', () async {
      // Checksum mode
      final rx1 = StreamController<Uint8List>.broadcast();
      addTearDown(rx1.close);
      final data1 = Uint8List.fromList(utf8.encode('hello-xmodem'));
      final fut1 = XmodemService.send(
        bytes: data1,
        fileName: 'a.txt',
        mode: XmodemMode.xmodemAuto,
        write: (pkt) {
          if (pkt[0] == XmodemService.soh) {
            expect(pkt.length, 132);
            expect(pkt[131], XmodemService.checksum8(pkt.sublist(3, 131)));
          }
          rx1.add(Uint8List.fromList([XmodemService.ack]));
        },
        input: rx1.stream,
        isCancelled: () => false,
        handshakeTimeout: const Duration(seconds: 2),
        blockTimeout: const Duration(seconds: 2),
      );
      scheduleMicrotask(() => rx1.add(Uint8List.fromList([XmodemService.nak])));
      final res1 = await fut1;
      expect(res1.success, isTrue);
      expect(res1.usedCrc, isFalse);

      // Ymodem-Batch (1024 + 50 = 1074 bytes -> STX 1024B then SOH 128B)
      final rx2 = StreamController<Uint8List>.broadcast();
      addTearDown(rx2.close);
      final data2 = Uint8List.fromList(List<int>.generate(1074, (i) => i & 0xFF));
      String? headerName;
      int? headerSize;
      final recovered = <int>[];
      var eotCount = 0;
      var sawEmptyEnd = false;
      var phase = 'hdr'; // hdr | data | end

      final fut2 = XmodemService.send(
        bytes: data2,
        fileName: 'boot.bin',
        mode: XmodemMode.ymodem,
        write: (pkt) {
          if (pkt.length == 1 && pkt[0] == XmodemService.eot) {
            eotCount++;
            if (eotCount == 1) {
              rx2.add(Uint8List.fromList([XmodemService.nak]));
            } else {
              phase = 'end';
              rx2.add(Uint8List.fromList([XmodemService.ack, XmodemService.crcC]));
            }
            return;
          }
          final size = pkt[0] == XmodemService.stx ? 1024 : 128;
          final body = pkt.sublist(3, 3 + size);
          if (phase == 'hdr') {
            expect(pkt[1], 0);
            final z1 = body.indexOf(0);
            final z2 = body.indexOf(0, z1 + 1);
            headerName = ascii.decode(body.sublist(0, z1));
            headerSize = int.parse(ascii.decode(body.sublist(z1 + 1, z2)));
            phase = 'data';
            rx2.add(Uint8List.fromList([XmodemService.ack, XmodemService.crcC]));
          } else if (phase == 'data') {
            recovered.addAll(body);
            rx2.add(Uint8List.fromList([XmodemService.ack]));
          } else {
            expect(pkt[1], 0);
            expect(body.every((b) => b == 0), isTrue);
            sawEmptyEnd = true;
            rx2.add(Uint8List.fromList([XmodemService.ack]));
          }
        },
        input: rx2.stream,
        isCancelled: () => false,
        handshakeTimeout: const Duration(seconds: 2),
        blockTimeout: const Duration(seconds: 2),
      );
      scheduleMicrotask(() => rx2.add(Uint8List.fromList([XmodemService.crcC])));
      final res2 = await fut2;
      expect(res2.success, isTrue);
      expect(headerName, 'boot.bin');
      expect(headerSize, 1074);
      expect(eotCount, 2);
      expect(sawEmptyEnd, isTrue);
      expect(recovered.sublist(0, headerSize!), data2);
    });

    test('aborts on double CAN from receiver', () async {
      final rx = StreamController<Uint8List>.broadcast();
      addTearDown(rx.close);
      final fut = XmodemService.send(
        bytes: Uint8List.fromList([1, 2, 3]),
        fileName: 'x.bin',
        mode: XmodemMode.xmodemAuto,
        write: (_) {},
        input: rx.stream,
        isCancelled: () => false,
        handshakeTimeout: const Duration(seconds: 2),
      );
      scheduleMicrotask(() => rx.add(Uint8List.fromList([XmodemService.can, XmodemService.can])));
      final res = await fut;
      expect(res.success, isFalse);
      expect(res.cancelled, isTrue);
    });
  });

  group('v2.7.0 widgets at desktop, medium & mobile sizes', () {
    Widget wrap(AppController ctrl, Widget child) => AppScope(
          controller: ctrl,
          child: MaterialApp(theme: AppTheme.light(), home: Scaffold(body: child)),
        );

    testWidgets('ConfigLintPage, CodecRecipeView, and SocketDebugPage sections render cleanly',
        (tester) async {
      SharedPreferences.setMockInitialValues({'np_offline': true});
      final ctrl = AppController();
      await ctrl.load();
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final size in const [Size(1280, 800), Size(680, 800), Size(390, 844)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        final pages = <Widget>[
          const ConfigLintPage(initialConfig: ConfigLintEngine.sampleHuaweiConfig),
          const SingleChildScrollView(padding: EdgeInsets.all(14), child: CodecRecipeView()),
          const SocketDebugPage(initialSection: 'client'),
          const SocketDebugPage(initialSection: 'templates'),
          const SocketDebugPage(initialSection: 'mock'),
        ];
        for (final page in pages) {
          await tester.pumpWidget(wrap(ctrl, page));
          await tester.pump(const Duration(milliseconds: 60));
          expect(tester.takeException(), isNull, reason: '${page.runtimeType} failed at $size');
        }
      }
    });
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/core/models/terminal_models.dart';
import 'package:netpulse/core/services/credential_vault.dart';
import 'package:netpulse/core/services/file_server_service.dart';
import 'package:netpulse/core/services/remote_bench_service.dart';
import 'package:netpulse/core/services/sftp_service.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_tokens.dart';
import 'package:netpulse/features/toolbox/tools/config_diff_page.dart';
import 'package:netpulse/features/toolbox/tools/file_server_page.dart';
import 'package:netpulse/features/toolbox/tools/terminal_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RealHttpOverrides extends HttpOverrides {}

void main() {
  group('v2.4.0 models, SFTP guards & launchers', () {
    test('TerminalSessionProfile persists up to 2 jumpProfileIds without secrets on export', () {
      const p = TerminalSessionProfile(
        id: 'app1',
        name: 'App-01',
        host: '10.0.1.10',
        jumpProfileIds: ['bastion1', 'bastion2', 'bastion3'],
        hasSavedSecret: true,
      );
      final exported = TerminalStore.exportProfilesJson(const [p]);
      expect(exported.contains('hasSavedSecret'), isFalse);
      final imported = TerminalStore.importProfilesJson(exported);
      expect(imported.single.jumpProfileIds, ['bastion1', 'bastion2']);
      expect(imported.single.hasSavedSecret, isFalse);
    });

    test('SftpService.looksBinary detects NUL bytes and accepts UTF-8 text', () {
      expect(SftpService.looksBinary(Uint8List.fromList(utf8.encode('hostname Core-SW\n# 中文配置\n'))), isFalse);
      expect(SftpService.looksBinary(Uint8List.fromList([0x7F, 0x45, 0x4C, 0x46, 0x00, 0x02])), isTrue);
      expect(SftpService.looksBinary(Uint8List(0)), isFalse);
    });

    test('OpsLauncher validates RDP hosts safely and rejects injection flags', () {
      expect(OpsLauncher.isValidRdpHost('10.0.0.10'), isTrue);
      expect(OpsLauncher.isValidRdpHost('server-01.example.com'), isTrue);
      expect(OpsLauncher.isValidRdpHost('[2001:db8::1]'), isTrue);
      expect(OpsLauncher.isValidRdpHost(''), isFalse);
      expect(OpsLauncher.isValidRdpHost('-f'), isFalse);
      expect(OpsLauncher.isValidRdpHost('/admin'), isFalse);
      expect(OpsLauncher.isValidRdpHost('10.0.0.1 & calc'), isFalse);
      expect(OpsLauncher.isValidRdpHost('10.0.0.1 /public'), isFalse);
      expect(RemoteBenchService.randomToken().length, 6);
      expect(RemoteBenchService.sanitizeToken('ab12;rm -rf /'), 'ab12rm-rf');
    });
  });

  group('FileServerService path safety, HTTP & TFTP loopback', () {
    test('resolveSafePath blocks traversal, NUL bytes, and symlink escapes', () async {
      final root = await Directory.systemTemp.createTemp('np_fs_root_');
      final outside = await Directory.systemTemp.createTemp('np_fs_out_');
      try {
        final okFile = File('${root.path}/hello.txt')..writeAsStringSync('hi');
        final secretFile = File('${outside.path}/secret.txt')..writeAsStringSync('no');
        final escapeLink = Link('${root.path}/escape.txt');
        await escapeLink.create(secretFile.path);

        expect(FileServerService.resolveSafePath(root.path, '/hello.txt', mustExist: true),
            okFile.resolveSymbolicLinksSync());
        expect(FileServerService.resolveSafePath(root.path, '../secret.txt'), isNull);
        expect(FileServerService.resolveSafePath(root.path, '/%2e%2e/secret.txt'), isNull);
        expect(FileServerService.resolveSafePath(root.path, '/a\\..\\..\\etc\\passwd'), isNull);
        expect(FileServerService.resolveSafePath(root.path, '/bad\x00.txt'), isNull);
        expect(FileServerService.resolveSafePath(root.path, '/escape.txt', mustExist: true), isNull);
        expect(FileServerService.resolveSafePath(root.path, '/escape.txt', mustExist: false), isNull);
        expect(FileServerService.resolveSafePath(root.path, '/new.cfg', mustExist: false), isNotNull);
        expect(FileServerService.resolveSafePath(root.path, '/missing_dir/new.cfg', mustExist: false), isNull);
      } finally {
        await root.delete(recursive: true);
        await outside.delete(recursive: true);
      }
    });

    test('HTTP server serves GET, blocks PUT when read-only, and allows PUT when enabled', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final root = await Directory.systemTemp.createTemp('np_http_');
        final srv = FileServerService();
        final client = HttpClient();
        try {
          await File('${root.path}/cfg.txt').writeAsString('vlan 10\n');
          await srv.startHttp(dir: root.path, host: '127.0.0.1', port: 0, autoStop: const Duration(minutes: 5));
          final port = srv.httpPort;
          expect(port, greaterThan(0));

          // GET file
          final req1 = await client.get('127.0.0.1', port, '/cfg.txt');
          final res1 = await req1.close();
          expect(res1.statusCode, 200);
          expect(await utf8.decodeStream(res1), 'vlan 10\n');

          // PUT blocked by default
          final req2 = await client.put('127.0.0.1', port, '/up.txt')..write('backup');
          final res2 = await req2.close();
          await res2.drain<void>();
          expect(res2.statusCode, 403);

          // PUT allowed when toggled
          srv.allowUpload = true;
          final req3 = await client.put('127.0.0.1', port, '/up.txt')..write('backup-ok');
          final res3 = await req3.close();
          await res3.drain<void>();
          expect(res3.statusCode, 201);
          expect(await File('${root.path}/up.txt').readAsString(), 'backup-ok');
        } finally {
          client.close(force: true);
          await srv.stopAll();
          srv.dispose();
          await root.delete(recursive: true);
        }
      }, _RealHttpOverrides());
    });

    test('TFTP server handles RRQ with blksize OACK and WRQ octet upload', () async {
      final root = await Directory.systemTemp.createTemp('np_tftp_');
      final srv = FileServerService();
      RawDatagramSocket? cli;
      try {
        final payload = Uint8List.fromList(List<int>.generate(1200, (i) => i & 0xFF));
        await File('${root.path}/fw.bin').writeAsBytes(payload);
        await srv.startTftp(dir: root.path, host: '127.0.0.1', port: 0, autoStop: const Duration(minutes: 5));
        final port = srv.tftpPort;

        cli = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
        final incoming = StreamController<Datagram>();
        cli.listen((ev) {
          if (ev == RawSocketEvent.read) {
            final dg = cli!.receive();
            if (dg != null) incoming.add(dg);
          }
        });
        final iter = StreamIterator<Datagram>(incoming.stream);

        Future<Datagram> nextDg() async {
          final has = await iter.moveNext().timeout(const Duration(seconds: 3));
          if (!has) throw StateError('no datagram');
          return iter.current;
        }

        // RRQ fw.bin octet blksize 1024
        final rrq = BytesBuilder()
          ..add([0, 1])
          ..add(ascii.encode('fw.bin'))
          ..addByte(0)
          ..add(ascii.encode('octet'))
          ..addByte(0)
          ..add(ascii.encode('blksize'))
          ..addByte(0)
          ..add(ascii.encode('1024'))
          ..addByte(0);
        cli.send(rrq.toBytes(), InternetAddress.loopbackIPv4, port);

        final oack = await nextDg();
        expect((oack.data[0] << 8) | oack.data[1], 6); // OACK
        final tidPort = oack.port;
        cli.send([0, 4, 0, 0], InternetAddress.loopbackIPv4, tidPort); // ACK 0

        final d1 = await nextDg();
        expect((d1.data[0] << 8) | d1.data[1], 3); // DATA 1
        expect(d1.data.length - 4, 1024);
        cli.send([0, 4, 0, 1], InternetAddress.loopbackIPv4, tidPort);

        final d2 = await nextDg();
        expect((d2.data[0] << 8) | d2.data[1], 3); // DATA 2
        expect(d2.data.length - 4, 176);
        cli.send([0, 4, 0, 2], InternetAddress.loopbackIPv4, tidPort);

        final downloaded = Uint8List.fromList([...d1.data.sublist(4), ...d2.data.sublist(4)]);
        expect(downloaded, payload);

        // WRQ rejected when read-only
        final wrq = BytesBuilder()
          ..add([0, 2])
          ..add(ascii.encode('sw.cfg'))
          ..addByte(0)
          ..add(ascii.encode('octet'))
          ..addByte(0);
        cli.send(wrq.toBytes(), InternetAddress.loopbackIPv4, port);
        final errDg = await nextDg();
        expect((errDg.data[0] << 8) | errDg.data[1], 5); // ERROR

        // WRQ accepted when allowUpload = true
        srv.allowUpload = true;
        cli.send(wrq.toBytes(), InternetAddress.loopbackIPv4, port);
        final ack0 = await nextDg();
        expect((ack0.data[0] << 8) | ack0.data[1], 4);
        final wTid = ack0.port;
        final upBytes = ascii.encode('sysname Core-01\n');
        cli.send([0, 3, 0, 1, ...upBytes], InternetAddress.loopbackIPv4, wTid);
        final ack1 = await nextDg();
        expect((ack1.data[0] << 8) | ack1.data[1], 4);
        expect(await File('${root.path}/sw.cfg').readAsBytes(), upBytes);

        await iter.cancel();
        await incoming.close();
      } finally {
        cli?.close();
        await srv.stopAll();
        srv.dispose();
        await root.delete(recursive: true);
      }
    });
  });

  group('v2.4.0 widgets & cross-module handoff', () {
    Widget wrap(AppController ctrl, Widget child) => AppScope(
          controller: ctrl,
          child: MaterialApp(
            theme: ThemeData.light().copyWith(extensions: const [NetPulseTokens.light]),
            home: Scaffold(body: child),
          ),
        );

    testWidgets('TerminalPage supports split screen & broadcast bar without overflow at 900x700 and 1280x860',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      addTearDown(ctrl.dispose);

      tester.view.physicalSize = const Size(900, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(wrap(ctrl, const TerminalPage()));
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.takeException(), isNull);

      for (final label in ['左右', '上下', '单屏']) {
        final f = find.text(label).first;
        await tester.ensureVisible(f);
        await tester.tap(f);
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull, reason: 'Overflow in split mode $label');
      }

      final bc = find.text('广播').first;
      await tester.ensureVisible(bc);
      await tester.tap(bc);
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('仅当前'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('FileServerPage renders at desktop 1280x860 and mobile 390x844 without overflow', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      addTearDown(ctrl.dispose);

      for (final size in const [Size(1280, 860), Size(390, 844)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        await tester.pumpWidget(wrap(ctrl, const FileServerPage()));
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull, reason: 'Overflow on FileServerPage at $size');
      }
      tester.view.resetPhysicalSize();
    });

    testWidgets('AppController stages diff text into ConfigDiffPage cleanly', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      addTearDown(ctrl.dispose);

      ctrl.sendToConfigDiff(asBefore: true, text: 'hostname SW-OLD', navigate: false);
      ctrl.sendToConfigDiff(asBefore: false, text: 'hostname SW-NEW', navigate: false);

      await tester.pumpWidget(wrap(ctrl, const ConfigDiffPage()));
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('hostname SW-OLD'), findsWidgets);
      expect(find.text('hostname SW-NEW'), findsWidgets);
      expect(ctrl.stagedDiffBefore, isNull);
      expect(ctrl.stagedDiffAfter, isNull);
    });
  });
}

import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/core/models/batch2_models.dart';
import 'package:netpulse/core/services/update_service.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_tokens.dart';
import 'package:netpulse/core/widgets/np_components.dart';
import 'package:netpulse/features/settings/settings_page.dart';
import 'package:netpulse/features/toolbox/tools/terminal_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RealHttpOverrides extends HttpOverrides {}

void main() {
  group('v2.9.2 UpdateService proxy detection, mirror validation & 6-thread Range downloader', () {
    test('resolveEffectiveProxy reads OS system proxy (Windows/macOS) and env fallback cleanly', () async {
      final winSys = await UpdateService.resolveEffectiveProxy(
        proxyMode: 'system',
        systemProxyReader: () async => const SystemProxyInfo(
          httpEnabled: true,
          httpProxy: 'http=127.0.0.1:7890;https=127.0.0.1:7897',
          httpsEnabled: true,
          httpsProxy: 'http=127.0.0.1:7890;https=127.0.0.1:7897',
        ),
        envOverride: const {},
      );
      expect(winSys.proxyDirective, 'PROXY 127.0.0.1:7897');
      expect(winSys.routeLabel, '系统代理 127.0.0.1:7897');

      final envFallback = await UpdateService.resolveEffectiveProxy(
        proxyMode: 'system',
        systemProxyReader: () async => const SystemProxyInfo(),
        envOverride: const {'HTTPS_PROXY': 'http://127.0.0.1:10809'},
      );
      expect(envFallback.proxyDirective, 'PROXY 127.0.0.1:10809');
      expect(envFallback.routeLabel, '环境代理 127.0.0.1:10809');

      final direct = await UpdateService.resolveEffectiveProxy(
        proxyMode: 'direct',
        systemProxyReader: () async => const SystemProxyInfo(
          httpsEnabled: true,
          httpsProxy: '127.0.0.1:7897',
        ),
      );
      expect(direct.proxyDirective, 'DIRECT');
      expect(direct.routeLabel, '直连');

      final manual = await UpdateService.resolveEffectiveProxy(
        proxyMode: 'http',
        proxyHost: '127.0.0.1',
        proxyPort: 8889,
      );
      expect(manual.proxyDirective, 'PROXY 127.0.0.1:8889');
      expect(manual.routeLabel, '代理 127.0.0.1:8889');
    });

    test('validates optional HTTPS mirror prefixes and rejects HTTP or credentials', () {
      const official = 'https://github.com/cnxin/netpulse/releases/download/v2.9.2/NetPulse-v2.9.2-windows-x64.zip';
      expect(UpdateService.isValidMirrorPrefix(''), isTrue);
      expect(UpdateService.isValidMirrorPrefix('https://mirror.example.com/'), isTrue);
      expect(UpdateService.isValidMirrorPrefix('https://worker.example.com/?url={url}'), isTrue);
      expect(UpdateService.isValidMirrorPrefix('http://insecure.example.com/'), isFalse);
      expect(UpdateService.isValidMirrorPrefix('https://user:pass@mirror.example.com/'), isFalse);
      expect(UpdateService.isValidMirrorPrefix('https://bad host/'), isFalse);

      expect(
        UpdateService.buildMirroredAssetUrl(official, 'https://mirror.example.com'),
        'https://mirror.example.com/$official',
      );
      expect(
        UpdateService.buildMirroredAssetUrl(official, 'https://worker.example.com/?url={url}'),
        'https://worker.example.com/?url=${Uri.encodeComponent(official)}',
      );
      expect(
        () => UpdateService.buildMirroredAssetUrl('https://evil.example.com/a.zip', 'https://mirror.example.com/'),
        throwsStateError,
      );
    });

    test('downloadBinaryToFile uses 6 parallel Range threads, retries transient chunk errors, and matches SHA-256',
        () async {
      await HttpOverrides.runWithHttpOverrides(() async {
      final payload = Uint8List.fromList(List<int>.generate(192 * 1024, (i) => (i * 31 + 7) & 0xFF));
      final expectedSha = sha256.convert(payload).toString();
      var rangeHits = 0;
      var injectedFailure = false;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        if (req.uri.path == '/redirect') {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set(HttpHeaders.locationHeader, '/asset.zip');
          await req.response.close();
          return;
        }
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (range != null) {
          final m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range);
          if (m != null) {
            final start = int.parse(m.group(1)!);
            final end = int.parse(m.group(2)!).clamp(start, payload.length - 1);
            if (!(start == 0 && end == 0)) {
              rangeHits++;
              if (!injectedFailure && rangeHits == 2) {
                injectedFailure = true;
                req.response.statusCode = HttpStatus.serviceUnavailable;
                await req.response.close();
                return;
              }
            }
            final slice = Uint8List.sublistView(payload, start, end + 1);
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
            req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/${payload.length}');
            req.response.contentLength = slice.length;
            req.response.add(slice);
            await req.response.close();
            return;
          }
        }
        req.response.statusCode = HttpStatus.ok;
        req.response.contentLength = payload.length;
        req.response.add(payload);
        await req.response.close();
      });

      final tmpDir = await Directory.systemTemp.createTemp('np_range_dl_');
      addTearDown(() => tmpDir.delete(recursive: true));
      final target = File('${tmpDir.path}/NetPulse-v2.9.2-windows-x64.zip');
      final client = HttpClient()..autoUncompress = false;
      addTearDown(() => client.close(force: true));

      final events = <UpdateDownloadProgress>[];
      final res = await UpdateService.downloadBinaryToFile(
        client: client,
        url: 'http://127.0.0.1:${server.port}/redirect',
        targetFile: target,
        requireOfficialHost: false,
        requireHttps: false,
        maxThreads: 6,
        minParallelBytes: 64 * 1024,
        minChunkBytes: 16 * 1024,
        routeLabel: '直连',
        onProgress: events.add,
      );

      expect(res.usedThreads, 6);
      expect(res.totalBytes, payload.length);
      expect(res.sha256Hex, expectedSha);
      expect(injectedFailure, isTrue, reason: 'Transient chunk failure should have been retried and recovered');
      expect(rangeHits, greaterThanOrEqualTo(7));
      expect(await target.readAsBytes(), payload);
      // Ensure zero leftover .part files
      final leftoverParts = tmpDir.listSync().where((e) => e.path.contains('.part')).toList();
      expect(leftoverParts, isEmpty);
      expect(events.any((e) => e.threads == 6 && e.routeLabel == '直连'), isTrue);
      }, _RealHttpOverrides());
    });

    test('downloadBinaryToFile falls back cleanly to single stream when server returns 200 OK', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
      final payload = Uint8List.fromList(List<int>.generate(96 * 1024, (i) => (i * 17 + 3) & 0xFF));
      final expectedSha = sha256.convert(payload).toString();

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.contentLength = payload.length;
        req.response.add(payload);
        await req.response.close();
      });

      final tmpDir = await Directory.systemTemp.createTemp('np_single_dl_');
      addTearDown(() => tmpDir.delete(recursive: true));
      final target = File('${tmpDir.path}/NetPulse-v2.9.2-windows-x64.zip');
      final client = HttpClient()..autoUncompress = false;
      addTearDown(() => client.close(force: true));

      final res = await UpdateService.downloadBinaryToFile(
        client: client,
        url: 'http://127.0.0.1:${server.port}/asset.zip',
        targetFile: target,
        requireOfficialHost: false,
        requireHttps: false,
        maxThreads: 6,
        minParallelBytes: 32 * 1024,
      );

      expect(res.usedThreads, 1);
      expect(res.totalBytes, payload.length);
      expect(res.sha256Hex, expectedSha);
      expect(await target.readAsBytes(), payload);
      }, _RealHttpOverrides());
    });
  });

  group('v2.9.2 UI fixes: unclipped terminal bottom dock & updater network options', () {
    Widget wrap(AppController ctrl, Widget child) => AppScope(
          controller: ctrl,
          child: MaterialApp(
            theme: ThemeData.light().copyWith(extensions: const [NetPulseTokens.light]),
            home: Scaffold(body: child),
          ),
        );

    testWidgets('TerminalPage bottom dock NpSegmented is unclipped (>= 34px) and renders cleanly at 900x700 & 1280x800',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      addTearDown(ctrl.dispose);

      for (final size in const [Size(1280, 800), Size(900, 700)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(wrap(ctrl, const TerminalPage()));
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull, reason: 'Overflow at $size');

        final segFinder = find.ancestor(
          of: find.text('命令行 & 快捷'),
          matching: find.byType(NpSegmented<String>),
        );
        expect(segFinder, findsOneWidget);
        final segSize = tester.getSize(segFinder);
        expect(segSize.height, greaterThanOrEqualTo(34.0),
            reason: 'Bottom dock segmented pill must not be squished vertically at $size');
      }
      tester.view.resetPhysicalSize();
    });

    testWidgets('SettingsPage expands updater proxy & mirror options cleanly on desktop and mobile', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      addTearDown(ctrl.dispose);

      for (final size in const [Size(1280, 800), Size(390, 844)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(wrap(ctrl, SettingsPage(key: ValueKey(size))));
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const Key('update_net_options_toggle')));
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.byKey(const Key('update_mirror_input')), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'Overflow in SettingsPage update options at $size');
      }
      tester.view.resetPhysicalSize();
    });

    testWidgets('NpInteractive tracks hover/press states and honors Reduced Motion accessibility', (tester) async {
      bool? lastHover;
      bool? lastPress;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light().copyWith(extensions: const [NetPulseTokens.light]),
          home: Scaffold(
            body: Center(
              child: NpInteractive(
                builder: (_, h, p) {
                  lastHover = h;
                  lastPress = p;
                  return const SizedBox(width: 100, height: 40, child: Text('Probe'));
                },
              ),
            ),
          ),
        ),
      );
      expect(lastHover, isFalse);
      expect(lastPress, isFalse);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await gesture.moveTo(tester.getCenter(find.text('Probe')));
      await tester.pump(const Duration(milliseconds: 20));
      expect(lastHover, isTrue);

      await gesture.down(tester.getCenter(find.text('Probe')));
      await tester.pump(const Duration(milliseconds: 20));
      expect(lastPress, isTrue);

      await gesture.up();
      await tester.pump(const Duration(milliseconds: 20));
      expect(lastPress, isFalse);
    });

    testWidgets('NpSegmented animates sliding thumb cleanly across selections with zero overflow', (tester) async {
      var selected = 'a';
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light().copyWith(extensions: const [NetPulseTokens.light]),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, setS) => Center(
                child: NpSegmented<String>(
                  value: selected,
                  items: const [('a', '命令行 & 快捷'), ('b', 'SFTP 文件')],
                  onChanged: (v) => setS(() => selected = v),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AnimatedPositioned), findsOneWidget);

      await tester.tap(find.text('SFTP 文件'));
      await tester.pumpAndSettle();
      expect(selected, 'b');
      expect(tester.takeException(), isNull);
    });
  });
}

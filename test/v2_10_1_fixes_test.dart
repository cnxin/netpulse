import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/core/models/batch2_models.dart';
import 'package:netpulse/core/models/site_check_models.dart';
import 'package:netpulse/core/services/site_check_service.dart';
import 'package:netpulse/core/services/update_service.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_tokens.dart';
import 'package:netpulse/features/toolbox/tools/site_check_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LoopbackHttpOverrides extends HttpOverrides {}

void main() {
  group('v2.10.1 UpdateService double-gzip fix', () {
    test('decodeHttpTextBytes never double-decompresses when HttpClient(autoUncompress: true) already gunzipped/inflated body', () => HttpOverrides.runWithHttpOverrides(() async {
      const sampleJson = '{"tag_name":"v2.10.1","body":"修复检查更新重复解压问题"}';
      final gzBytes = gzip.encode(utf8.encode(sampleJson));
      final zlBytes = zlib.encode(utf8.encode(sampleJson));

      // Direct unit check: plain UTF-8 bytes paired with lingering Content-Encoding header.
      expect(
        UpdateService.decodeHttpTextBytes(
          utf8.encode(sampleJson),
          contentEncoding: 'gzip',
          maxOutputBytes: 64 * 1024,
        ),
        sampleJson,
      );
      expect(
        UpdateService.decodeHttpTextBytes(
          utf8.encode(sampleJson),
          contentEncoding: 'deflate',
          maxOutputBytes: 64 * 1024,
        ),
        sampleJson,
      );

      // End-to-end local HttpServer verification with real Dart HttpClient
      // (both autoUncompress: true and autoUncompress: false).
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) {
        if (req.uri.path == '/deflate') {
          req.response.headers.set(HttpHeaders.contentEncodingHeader, 'deflate');
          req.response.headers.contentType = ContentType.json;
          req.response.add(zlBytes);
        } else {
          req.response.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
          req.response.headers.contentType = ContentType.json;
          req.response.add(gzBytes);
        }
        req.response.close();
      });

      for (final autoUncompress in [true, false]) {
        for (final path in ['/gzip', '/deflate']) {
          final client = HttpClient()..autoUncompress = autoUncompress;
          try {
            final req = await client.getUrl(Uri.parse('http://127.0.0.1:${server.port}$path'));
            final res = await req.close();
            final builder = BytesBuilder(copy: false);
            await for (final chunk in res) {
              builder.add(chunk);
            }
            final decoded = UpdateService.decodeHttpTextBytes(
              builder.toBytes(),
              contentEncoding: res.headers.value(HttpHeaders.contentEncodingHeader),
              maxOutputBytes: 64 * 1024,
            );
            expect(decoded, sampleJson, reason: 'Failed for autoUncompress=$autoUncompress path=$path');
          } finally {
            client.close(force: true);
          }
        }
      }
    }, _LoopbackHttpOverrides()));
  });

  group('v2.10.1 SiteCheckService system proxy & SiteCheckPage UI polish', () {
    test('SiteCheckService routes via detected OS HTTP proxy in system mode and bypasses it in direct mode', () => HttpOverrides.runWithHttpOverrides(() async {
      final proxyServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => proxyServer.close(force: true));
      var proxyHits = 0;
      proxyServer.listen((req) {
        proxyHits++;
        req.response.statusCode = 204;
        req.response.close();
      });

      Future<SystemProxyInfo> mockSysProxy() async => SystemProxyInfo(
            httpEnabled: true,
            httpProxy: '127.0.0.1:${proxyServer.port}',
          );

      final detected = await SiteCheckService.detectSystemProxy(systemProxyLoader: mockSysProxy);
      expect(detected, isNotNull);
      expect(detected!.mode, 'http');
      expect(detected.port, proxyServer.port);

      const target = SiteCheckTarget(
        id: 't_demo',
        name: 'Demo',
        url: 'http://example.invalid/ping',
        group: SiteCheckGroups.custom,
      );

      final viaSys = await SiteCheckService.checkOne(
        target,
        proxyMode: 'system',
        timeout: const Duration(seconds: 3),
        systemProxyLoader: mockSysProxy,
      );
      expect(viaSys.verdict, SiteCheckVerdict.reachable);
      expect(viaSys.statusCode, 204);
      expect(proxyHits, 1);

      // Direct mode intentionally bypasses the OS proxy (example.invalid fails DNS/connect).
      final viaDirect = await SiteCheckService.checkOne(
        target,
        proxyMode: 'direct',
        timeout: const Duration(seconds: 2),
        systemProxyLoader: mockSysProxy,
      );
      expect(viaDirect.verdict, SiteCheckVerdict.unreachable);
      expect(proxyHits, 1);
    }, _LoopbackHttpOverrides()));

    testWidgets('SiteCheckPage aligns header button heights (40px), explains 4 modes, and warns when direct bypasses VPN system proxy', (tester) async {
      SharedPreferences.setMockInitialValues({'np_offline': false, 'np_theme': 'light'});
      final ctrl = AppController();
      await ctrl.load();
      addTearDown(ctrl.dispose);

      Future<SystemProxyInfo> mockSysProxy() async => const SystemProxyInfo(
            httpEnabled: true,
            httpProxy: '127.0.0.1:7890',
          );

      Widget buildApp() => AppScope(
            controller: ctrl,
            child: MaterialApp(
              theme: ThemeData.light().copyWith(extensions: const [NetPulseTokens.light]),
              home: Scaffold(body: SiteCheckPage(systemProxyLoader: mockSysProxy)),
            ),
          );

      // Desktop 1280x860: verify header twin buttons have exact matching 40px height.
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildApp());
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull);

      final addSize = tester.getSize(find.byKey(const Key('site_check_add_btn')));
      final runSize = tester.getSize(find.byKey(const Key('site_check_run_btn')));
      expect(addSize.height, 40.0);
      expect(runSize.height, 40.0);
      expect(addSize.height, runSize.height);

      // Default mode is `系统代理` and shows detected system proxy pill.
      expect(find.textContaining('已检测系统 HTTP 代理：127.0.0.1:7890'), findsOneWidget);

      // Switching to `直连 / TUN` displays the helpful VPN system-proxy bypass warning.
      await tester.tap(find.text('直连 / TUN'));
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('site_check_direct_vpn_hint')), findsOneWidget);

      // One-click switch back to `系统代理`.
      await tester.tap(find.text('切至系统代理'));
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byKey(const Key('site_check_direct_vpn_hint')), findsNothing);

      // Expand 4-mode explanation guide on both desktop and mobile 390px without overflow.
      await tester.tap(find.byKey(const Key('site_check_mode_guide_toggle')));
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byKey(const Key('site_check_mode_guide_box')), findsOneWidget);
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(390, 844);
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull);
    });
  });
}

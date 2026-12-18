import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/app.dart';
import 'package:netpulse/core/data/tool_registry.dart';
import 'package:netpulse/core/models/batch2_models.dart';
import 'package:netpulse/core/models/network_models.dart';
import 'package:netpulse/core/models/v2_models.dart';
import 'package:netpulse/core/services/native_icmp_service.dart';
import 'package:netpulse/core/services/probe_service.dart';
import 'package:netpulse/core/services/traceroute_service.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_tokens.dart';
import 'package:netpulse/core/utils/system_parsers.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppController deduplicated navigation history', () {
    test('preserves cross-tool back stack and stops at overview root', () {
      final ctrl = AppController();
      expect(ctrl.activeTab, MainTab.overview);
      expect(ctrl.canGoBack, isFalse);
      expect(ctrl.goBack(), isFalse);

      // overview -> capture -> openApiDraft(apiDebug) -> capture -> overview
      ctrl.openTool(ToolIds.capture);
      expect(ctrl.activeTab, MainTab.toolbox);
      expect(ctrl.activeToolId, ToolIds.capture);

      const draft = ApiRequestItem(
        id: 'd1',
        name: 'Replay',
        method: 'GET',
        url: 'https://example.com',
      );
      ctrl.openApiDraft(draft);
      expect(ctrl.activeToolId, ToolIds.apiDebug);
      expect(ctrl.navigationHistory.length, 2);

      expect(ctrl.goBack(), isTrue);
      expect(ctrl.activeToolId, ToolIds.capture);

      ctrl.closeActiveTool();
      expect(ctrl.activeTab, MainTab.overview);
      expect(ctrl.activeToolId, isNull);

      expect(ctrl.goBack(), isFalse);
    });

    test('returns from settings to toolbox and collapses cycles', () {
      final ctrl = AppController();
      ctrl.selectTab(MainTab.toolbox);
      ctrl.selectTab(MainTab.settings);
      expect(ctrl.goBack(), isTrue);
      expect(ctrl.activeTab, MainTab.toolbox);

      // Cycle: overview -> lan -> probe -> lan collapses to [overview]
      ctrl.selectTab(MainTab.overview);
      ctrl.selectTab(MainTab.lan);
      ctrl.selectTab(MainTab.probe);
      ctrl.selectTab(MainTab.lan);
      expect(ctrl.navigationHistory.length, 1);
      expect(ctrl.goBack(), isTrue);
      expect(ctrl.activeTab, MainTab.overview);
      expect(ctrl.goBack(), isFalse);

      // Navigating back to overview clears history
      ctrl.selectTab(MainTab.lan);
      ctrl.selectTab(MainTab.routes);
      ctrl.selectTab(MainTab.overview);
      expect(ctrl.navigationHistory, isEmpty);
      expect(ctrl.goBack(), isFalse);
    });

    test('openCodecTab within codec updates pending without duplicate entry and caps stack at 20', () {
      final ctrl = AppController();
      ctrl.openCodecTab('hash');
      final before = ctrl.navigationHistory.length;
      ctrl.openCodecTab('aes');
      expect(ctrl.navigationHistory.length, before);
      expect(ctrl.consumePending()?.codecTab, 'aes');

      for (final tool in kAllTools) {
        ctrl.openTool(tool.id);
      }
      expect(ctrl.navigationHistory.length, lessThanOrEqualTo(20));

      var steps = 0;
      while (ctrl.goBack()) {
        steps++;
        expect(steps, lessThan(30));
      }
      expect(ctrl.activeTab, MainTab.overview);
      expect(ctrl.activeToolId, isNull);
    });
  });

  group('TraceHop & SystemParsers v2.0.1', () {
    test('TraceHop.stdevMs handles empty, single, and multiple samples', () {
      expect(const TraceHop(hop: 1).stdevMs, isNull);
      expect(const TraceHop(hop: 1, rttsMs: [12.5]).stdevMs, 0.0);
      final sd = const TraceHop(hop: 1, rttsMs: [10, 20, 30]).stdevMs!;
      expect(sd, closeTo(math.sqrt(200 / 3), 1e-6));
    });

    test('parseTracerouteLine handles Chinese 毫秒, malformed UTF-8, and mixed timeouts', () {
      final cn = SystemParsers.parseTracerouteLine(
        '  1    <1 毫秒    <1 毫秒     2 毫秒  192.168.1.1',
      )!;
      expect(cn.hop, 1);
      expect(cn.ip, '192.168.1.1');
      expect(cn.rttsMs, [1.0, 1.0, 2.0]);
      expect(cn.isTimeout, isFalse);

      final gbkDecoded = SystemParsers.parseTracerouteLine(
        '  2    <1 \uFFFD\uFFFD     3 \uFFFD\uFFFD  10.0.0.1',
      )!;
      expect(gbkDecoded.ip, '10.0.0.1');
      expect(gbkDecoded.rttsMs, [1.0, 3.0]);

      final mixed = SystemParsers.parseTracerouteLine(
        '  3     *       12 毫秒    14 毫秒  10.0.0.2',
      )!;
      expect(mixed.ip, '10.0.0.2');
      expect(mixed.rttsMs, [12.0, 14.0]);

      final timeout = SystemParsers.parseTracerouteLine(
        '  4     *        *        *     请求超时。',
      )!;
      expect(timeout.isTimeout, isTrue);
      expect(timeout.ip, isNull);
    });

    test('parsePingHopOutput classifies ttl_exceeded, reply, unreachable, and timeout', () {
      final v4Ttl = SystemParsers.parsePingHopOutput(
        'PING 10.9.0.1 (10.9.0.1) 56(84) bytes of data.\n'
        'From 10.0.0.1 icmp_seq=1 Time to live exceeded\n',
        '10.9.0.1',
      );
      expect(v4Ttl.status, 'ttl_exceeded');
      expect(v4Ttl.ip, '10.0.0.1');

      final v6Ttl = SystemParsers.parsePingHopOutput(
        'PING 2001:db8::9(2001:db8::9) 56 data bytes\n'
        'From 2001:db8::1: Hop limit exceeded\n',
        '2001:db8::9',
      );
      expect(v6Ttl.status, 'ttl_exceeded');
      expect(v6Ttl.ip, '2001:db8::1');

      final v4Reply = SystemParsers.parsePingHopOutput(
        'PING 223.5.5.5 (223.5.5.5) 56(84) bytes of data.\n'
        '64 bytes from 223.5.5.5: icmp_seq=1 ttl=118 time=12.4 ms\n',
        '223.5.5.5',
      );
      expect(v4Reply.status, 'reply');
      expect(v4Reply.ip, '223.5.5.5');
      expect(v4Reply.rttMs, 12.4);

      final v6Reply = SystemParsers.parsePingHopOutput(
        '64 bytes from 2400:3200::1: icmp_seq=1 ttl=56 time=8.21 ms\n',
        '2400:3200::1',
      );
      expect(v6Reply.status, 'reply');
      expect(v6Reply.ip, '2400:3200::1');
      expect(v6Reply.rttMs, 8.21);

      final unreach = SystemParsers.parsePingHopOutput(
        'From 10.0.0.1 icmp_seq=1 Destination Host Unreachable\n',
        '10.9.0.1',
      );
      expect(unreach.status, 'dest_unreach');
      expect(unreach.ip, '10.0.0.1');

      final timeout = SystemParsers.parsePingHopOutput(
        'PING 10.9.0.1 (10.9.0.1) 56(84) bytes of data.\n'
        '--- 10.9.0.1 ping statistics ---\n'
        '1 packets transmitted, 0 received, 100% packet loss\n',
        '10.9.0.1',
      );
      expect(timeout.status, 'timeout');
    });
  });

  group('TracerouteService & ProbeService with mocked native channel', () {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      messenger.setMockMethodCallHandler(NativeIcmpService.channel, null);
    });

    test('discovers hops concurrently and truncates past target reply', () async {
      messenger.setMockMethodCallHandler(NativeIcmpService.channel, (call) async {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        final ttl = args['ttl'] as int;
        if (ttl == 1) return {'status': 'ttl_exceeded', 'ip': '10.0.0.1', 'rttMs': 1.2};
        if (ttl == 2) return {'status': 'timeout'};
        if (ttl == 3) return {'status': 'reply', 'ip': '10.0.0.3', 'rttMs': 9.5};
        return {'status': 'reply', 'ip': '10.0.0.3', 'rttMs': 10.0};
      });

      final events = await TracerouteService.trace(
        rawHost: 'example.com',
        maxHops: 10,
        lookupGeo: false,
        dnsLookup: (host, type) async => [InternetAddress('10.0.0.3')],
      ).toList();

      final last = events.last;
      expect(last.running, isFalse);
      expect(last.resolvedIp, '10.0.0.3');
      expect(last.engineLabel, '原生 ICMP');
      expect(last.hops.map((h) => h.hop).toList(), [1, 2, 3]);
      expect(last.hops[0].ip, '10.0.0.1');
      expect(last.hops[1].isTimeout, isTrue);
      expect(last.hops[2].ip, '10.0.0.3');
    });

    test('auto-falls back from ICMP to UDP on Android/Linux when ICMP unsupported', () async {
      messenger.setMockMethodCallHandler(NativeIcmpService.channel, (call) async {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        final mode = args['mode'] as String;
        final ttl = args['ttl'] as int;
        if (mode == 'icmp') return {'status': 'unsupported', 'message': 'EACCES'};
        if (ttl == 1) return {'status': 'ttl_exceeded', 'ip': '10.0.0.1', 'rttMs': 2.0};
        return {'status': 'dest_unreach', 'ip': '10.0.0.2', 'rttMs': 5.0, 'code': 3};
      });

      final events = await TracerouteService.trace(
        rawHost: '10.0.0.2',
        maxHops: 8,
        lookupGeo: false,
        isAndroidOrLinuxOverride: true,
      ).toList();

      final last = events.last;
      expect(last.engineLabel, '原生 UDP');
      expect(last.note, contains('UDP'));
      expect(last.hops.length, 2);
      expect(last.hops.last.ip, '10.0.0.2');
    });

    test('stops early after 10 consecutive timeouts with no reply', () async {
      messenger.setMockMethodCallHandler(NativeIcmpService.channel, (call) async {
        return {'status': 'timeout'};
      });

      final events = await TracerouteService.trace(
        rawHost: '10.255.255.1',
        maxHops: 20,
        lookupGeo: false,
        launchStagger: Duration.zero,
        roundGap: Duration.zero,
      ).toList();

      final last = events.last;
      expect(last.hops.length, 10);
      expect(last.round, 1);
      expect(last.totalRounds, 1);
      expect(last.reachedTarget, isFalse);
      expect(last.earlyStopped, isTrue);
      expect(last.note, contains('无响应'));
    });

    test('continuous MTR accumulates rounds and cancels immediately via token', () async {
      final counts = <int, int>{};
      messenger.setMockMethodCallHandler(NativeIcmpService.channel, (call) async {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        final ttl = args['ttl'] as int;
        final c = (counts[ttl] ?? 0) + 1;
        counts[ttl] = c;
        if (ttl == 1) return {'status': 'ttl_exceeded', 'ip': '10.0.0.1', 'rttMs': c * 1.0};
        if (ttl == 2) return {'status': 'reply', 'ip': '10.0.0.2', 'rttMs': 10.0 + c * 2.0};
        return {'status': 'timeout'};
      });

      final token = TraceCancellationToken();
      final done = Completer<TraceUpdate>();
      TraceUpdate? latest;

      final sub = TracerouteService.trace(
        rawHost: '10.0.0.2',
        maxHops: 6,
        continuous: true,
        lookupGeo: false,
        mtrInterval: const Duration(milliseconds: 20),
        cancelToken: token,
      ).listen((ev) {
        latest = ev;
        if (ev.round >= 3 && ev.hops.length == 2 && ev.hops.every((h) => h.sent >= 3)) {
          token.cancel();
          if (!done.isCompleted) done.complete(ev);
        }
      });

      final snap = await done.future.timeout(const Duration(seconds: 2));
      await sub.cancel();
      expect(latest, isNotNull);
      expect(snap.round, greaterThanOrEqualTo(3));
      expect(snap.hops[1].sent, greaterThanOrEqualTo(3));
      expect(snap.hops[1].stdevMs, isNotNull);
      expect(snap.hops[1].stdevMs!, greaterThan(0));
    });

    test('ProbeService.pingViaNative maps all native statuses', () async {
      final responses = <String, Map<String, dynamic>>{
        '10.0.0.1': {'status': 'reply', 'ip': '10.0.0.1', 'rttMs': 4.2},
        '10.0.0.2': {'status': 'dest_unreach', 'ip': '10.0.0.254', 'rttMs': 1.5},
        '10.0.0.3': {'status': 'timeout'},
        '10.0.0.4': {'status': 'unsupported', 'message': 'no socket'},
      };
      messenger.setMockMethodCallHandler(NativeIcmpService.channel, (call) async {
        final ip = (call.arguments as Map)['ip'] as String;
        return responses[ip];
      });

      final ok = await ProbeService.pingViaNative(seq: 1, host: '10.0.0.1');
      expect(ok.status, ProbeStatus.ok);
      expect(ok.rttMs, 4.2);

      final unreach = await ProbeService.pingViaNative(seq: 2, host: '10.0.0.2');
      expect(unreach.status, ProbeStatus.unreachable);

      final to = await ProbeService.pingViaNative(seq: 3, host: '10.0.0.3');
      expect(to.status, ProbeStatus.timeout);

      final err = await ProbeService.pingViaNative(seq: 4, host: '10.0.0.4');
      expect(err.status, ProbeStatus.error);
    });
  });

  group('Mobile shell navigation & TracerouteView widgets', () {
    testWidgets('unified bottom bar highlights icon+label tile and clears highlight on settings', (tester) async {
      SharedPreferences.setMockInitialValues({'np_offline': true, 'np_theme': 'light'});
      final ctrl = AppController();
      await ctrl.load();

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(NetPulseApp(controller: ctrl));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(NavigationBar), findsNothing);
      final ctx = tester.element(find.byKey(const Key('mobile_nav_tile_overview')));
      final tokens = NetPulseTokens.of(ctx);

      expect(
        tester.widget<Material>(find.byKey(const Key('mobile_nav_tile_overview'))).color,
        tokens.accentSoft,
      );

      // Tap the label text inside the unified tile
      await tester.tap(find.descendant(
        of: find.byKey(const Key('mobile_nav_probe')),
        matching: find.text('诊断'),
      ));
      await tester.pump(const Duration(milliseconds: 80));
      expect(ctrl.activeTab, MainTab.probe);
      expect(
        tester.widget<Material>(find.byKey(const Key('mobile_nav_tile_probe'))).color,
        tokens.accentSoft,
      );
      expect(
        tester.widget<Material>(find.byKey(const Key('mobile_nav_tile_overview'))).color,
        Colors.transparent,
      );

      // Settings tab leaves all 5 bottom tiles unhighlighted
      ctrl.selectTab(MainTab.settings);
      await tester.pump(const Duration(milliseconds: 80));
      for (final tab in [MainTab.overview, MainTab.lan, MainTab.probe, MainTab.routes, MainTab.toolbox]) {
        expect(
          tester.widget<Material>(find.byKey(Key('mobile_nav_tile_${tab.name}'))).color,
          Colors.transparent,
          reason: 'Expected bottom tile ${tab.name} inactive on settings',
        );
      }

      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('system back pops tool, shows double-back prompt on root, and exits on second press', (tester) async {
      SharedPreferences.setMockInitialValues({'np_offline': true, 'np_theme': 'dark'});
      final ctrl = AppController();
      await ctrl.load();

      var systemPopped = 0;
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemNavigator.pop') systemPopped++;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(NetPulseApp(controller: ctrl));
      await tester.pump(const Duration(milliseconds: 100));

      ctrl.openTool(ToolIds.subnet);
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byKey(const Key('mobile_topbar_back')), findsOneWidget);
      expect(find.byKey(const Key('mobile_edge_swipe_back')), findsOneWidget);

      // First system back pops subnet -> overview
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 80));
      expect(ctrl.activeTab, MainTab.overview);
      expect(ctrl.activeToolId, isNull);
      expect(systemPopped, 0);

      // Edge swipe back from settings returns to overview
      ctrl.selectTab(MainTab.settings);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.drag(find.byKey(const Key('mobile_edge_swipe_back')), const Offset(120, 0));
      await tester.pump(const Duration(milliseconds: 80));
      expect(ctrl.activeTab, MainTab.overview);

      // At overview root: first back shows prompt, second back within 2s pops app
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('再按一次返回桌面'), findsOneWidget);
      expect(systemPopped, 0);

      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 80));
      expect(systemPopped, 1);

      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('TracerouteView renders mocked hops cleanly on mobile 390x844 and desktop 1000x800', (tester) async {
      SharedPreferences.setMockInitialValues({'np_offline': true, 'np_theme': 'light'});
      final ctrl = AppController();
      await ctrl.load();
      ctrl.selectTab(MainTab.probe);

      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(NativeIcmpService.channel, (call) async {
        final ttl = (call.arguments as Map)['ttl'] as int;
        if (ttl == 1) return {'status': 'ttl_exceeded', 'ip': '10.0.0.1', 'rttMs': 1.5};
        if (ttl == 2) return {'status': 'reply', 'ip': '223.5.5.5', 'rttMs': 12.8};
        return {'status': 'timeout'};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(NativeIcmpService.channel, null));

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(NetPulseApp(controller: ctrl));
      await tester.pump(const Duration(milliseconds: 100));

      await tester.tap(find.text('路由追踪 / MTR'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('开始追踪'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      expect(tester.takeException(), isNull);
      expect(find.text('原生 ICMP'), findsOneWidget);
      expect(find.text('10.0.0.1'), findsOneWidget);

      // Resize to desktop 1000x800 (AppShell rebuilds desktop scaffold), re-open trace tab
      tester.view.physicalSize = const Size(1000, 800);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('路由追踪 / MTR'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('开始追踪'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      // Defaults to Chinese metric headers, toggles to English on tap
      expect(find.text('抖动'), findsOneWidget);
      expect(find.text('最近'), findsOneWidget);
      await tester.tap(find.byKey(const Key('trace_lang_toggle')));
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('StDev'), findsOneWidget);
      expect(find.text('Last'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
    });
  });
}

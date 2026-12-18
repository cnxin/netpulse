import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/app.dart';
import 'package:netpulse/core/models/network_models.dart';
import 'package:netpulse/core/services/native_icmp_service.dart';
import 'package:netpulse/core/services/traceroute_service.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TracerouteService v2.0.3 multi-round, pacing, and reachability', () {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      messenger.setMockMethodCallHandler(NativeIcmpService.channel, null);
      TracerouteService.clearGeoCacheForTesting();
    });

    test('runs 3 rounds in single-shot mode and exposes outlier spread', () async {
      final targetRtts = [297.0, 29.0, 31.0];
      var targetIdx = 0;
      messenger.setMockMethodCallHandler(NativeIcmpService.channel, (call) async {
        final ttl = (call.arguments as Map)['ttl'] as int;
        if (ttl == 1) return {'status': 'ttl_exceeded', 'ip': '10.0.0.1', 'rttMs': 3.0};
        if (ttl == 2) {
          final rtt = targetRtts[targetIdx < targetRtts.length ? targetIdx++ : targetRtts.length - 1];
          return {'status': 'reply', 'ip': '10.0.0.2', 'rttMs': rtt};
        }
        return {'status': 'reply', 'ip': '10.0.0.2', 'rttMs': 30.0};
      });

      final events = await TracerouteService.trace(
        rawHost: '10.0.0.2',
        maxHops: 10,
        lookupGeo: false,
        launchStagger: Duration.zero,
        roundGap: Duration.zero,
      ).toList();

      final last = events.last;
      expect(last.running, isFalse);
      expect(last.round, 3);
      expect(last.totalRounds, 3);
      expect(last.reachedTarget, isTrue);
      expect(last.earlyStopped, isFalse);
      expect(last.note, isNull);
      expect(last.hops.length, 2);
      expect(last.hops[0].isTarget, isFalse);
      expect(last.hops[0].sent, 3);
      expect(last.hops[1].isTarget, isTrue);
      expect(last.hops[1].sent, 3);
      expect(last.hops[1].bestMs, 29.0);
      expect(last.hops[1].worstMs, 297.0);
      expect(last.hops[1].lastMs, 31.0);
      expect(last.hops[1].avgMs!, closeTo(119.0, 0.01));
      expect(last.hops[1].stdevMs!, greaterThan(100.0));
    });

    test('traverses 7 consecutive silent hops without premature cutoff', () async {
      messenger.setMockMethodCallHandler(NativeIcmpService.channel, (call) async {
        final ttl = (call.arguments as Map)['ttl'] as int;
        if (ttl == 1) return {'status': 'ttl_exceeded', 'ip': '10.0.0.1', 'rttMs': 2.0};
        if (ttl >= 2 && ttl <= 8) return {'status': 'timeout'};
        if (ttl == 9) return {'status': 'reply', 'ip': '10.0.0.9', 'rttMs': 30.0};
        return {'status': 'reply', 'ip': '10.0.0.9', 'rttMs': 30.0};
      });

      final events = await TracerouteService.trace(
        rawHost: '10.0.0.9',
        maxHops: 20,
        singleShotRounds: 1,
        lookupGeo: false,
        launchStagger: Duration.zero,
        roundGap: Duration.zero,
      ).toList();

      final last = events.last;
      expect(last.reachedTarget, isTrue);
      expect(last.earlyStopped, isFalse);
      expect(last.hops.length, 9);
      expect(last.hops.last.ip, '10.0.0.9');
      expect(last.hops.last.isTarget, isTrue);
    });

    test('marks earlyStopped and truncates to highestReplied after 10 consecutive timeouts', () async {
      messenger.setMockMethodCallHandler(NativeIcmpService.channel, (call) async {
        final ttl = (call.arguments as Map)['ttl'] as int;
        if (ttl == 1) return {'status': 'ttl_exceeded', 'ip': '10.0.0.1', 'rttMs': 2.0};
        if (ttl == 2) return {'status': 'ttl_exceeded', 'ip': '10.0.0.2', 'rttMs': 5.0};
        return {'status': 'timeout'};
      });

      final events = await TracerouteService.trace(
        rawHost: '10.0.0.99',
        maxHops: 20,
        singleShotRounds: 2,
        lookupGeo: false,
        launchStagger: Duration.zero,
        roundGap: Duration.zero,
      ).toList();

      final last = events.last;
      expect(last.running, isFalse);
      expect(last.reachedTarget, isFalse);
      expect(last.earlyStopped, isTrue);
      expect(last.hops.map((h) => h.hop).toList(), [1, 2]);
      expect(last.hops.last.sent, 2);
      expect(last.note, contains('提前截断'));
      expect(last.note, contains('10.0.0.99'));
    });

    test('reports unreached maxHops when target does not answer within limit', () async {
      messenger.setMockMethodCallHandler(NativeIcmpService.channel, (call) async {
        final ttl = (call.arguments as Map)['ttl'] as int;
        return {'status': 'ttl_exceeded', 'ip': '10.0.0.$ttl', 'rttMs': ttl.toDouble()};
      });

      final events = await TracerouteService.trace(
        rawHost: '10.0.9.9',
        maxHops: 3,
        singleShotRounds: 1,
        lookupGeo: false,
        launchStagger: Duration.zero,
        roundGap: Duration.zero,
      ).toList();

      final last = events.last;
      expect(last.reachedTarget, isFalse);
      expect(last.earlyStopped, isFalse);
      expect(last.hops.length, 3);
      expect(last.note, contains('最大跳数'));
    });

    test('defers geo lookups until all single-shot probing rounds finish and does not cache failures', () async {
      TracerouteService.clearGeoCacheForTesting();
      final timeline = <String>[];
      var geoAttempts = 0;

      messenger.setMockMethodCallHandler(NativeIcmpService.channel, (call) async {
        final ttl = (call.arguments as Map)['ttl'] as int;
        timeline.add('probe:$ttl');
        if (ttl == 1) return {'status': 'reply', 'ip': '1.1.1.1', 'rttMs': 12.0};
        return {'status': 'timeout'};
      });

      final firstRun = await TracerouteService.trace(
        rawHost: '1.1.1.1',
        maxHops: 5,
        singleShotRounds: 2,
        lookupGeo: true,
        launchStagger: Duration.zero,
        roundGap: Duration.zero,
        geoLookup: (ip) async {
          geoAttempts++;
          timeline.add('geo:$ip');
          return null; // Simulate transient failure
        },
      ).toList();

      expect(firstRun.last.running, isFalse);
      expect(geoAttempts, 1);
      final lastProbeIdx = timeline.lastIndexOf('probe:1');
      final geoIdx = timeline.indexOf('geo:1.1.1.1');
      expect(geoIdx, greaterThan(lastProbeIdx));
      expect(firstRun.last.hops.single.geo, isNull);

      // Second run should retry because failed lookup was not cached as empty
      final secondRun = await TracerouteService.trace(
        rawHost: '1.1.1.1',
        maxHops: 5,
        singleShotRounds: 1,
        lookupGeo: true,
        launchStagger: Duration.zero,
        roundGap: Duration.zero,
        geoLookup: (ip) async {
          geoAttempts++;
          return (geo: 'Anycast', asn: 'AS13335');
        },
      ).toList();

      expect(geoAttempts, 2);
      expect(secondRun.last.hops.single.geo, 'Anycast');
      expect(secondRun.last.hops.single.asn, 'AS13335');
    });

    test('maps ICMPv4/v6 dest_unreach flags, clears on recovery, and omits on UDP target hit', () async {
      expect(TracerouteService.formatUnreachableFlag(0), '!N');
      expect(TracerouteService.formatUnreachableFlag(1), '!H');
      expect(TracerouteService.formatUnreachableFlag(2), '!P');
      expect(TracerouteService.formatUnreachableFlag(4), '!F');
      expect(TracerouteService.formatUnreachableFlag(13), '!X');
      expect(TracerouteService.formatUnreachableFlag(0, isIpv6: true), '!N');
      expect(TracerouteService.formatUnreachableFlag(1, isIpv6: true), '!X');
      expect(TracerouteService.formatUnreachableFlag(2, isIpv6: true), '!S');
      expect(TracerouteService.formatUnreachableFlag(3, isIpv6: true), '!H');
      expect(TracerouteService.formatUnreachableFlag(4, isIpv6: true), '!P');
      expect(TracerouteService.formatUnreachableFlag(null), '!U');

      var hop1Calls = 0;
      messenger.setMockMethodCallHandler(NativeIcmpService.channel, (call) async {
        final ttl = (call.arguments as Map)['ttl'] as int;
        if (ttl == 1) {
          hop1Calls++;
          if (hop1Calls == 1) {
            return {'status': 'dest_unreach', 'ip': '10.0.0.1', 'rttMs': 4.0, 'code': 1};
          }
          return {'status': 'ttl_exceeded', 'ip': '10.0.0.1', 'rttMs': 3.0};
        }
        return {'status': 'reply', 'ip': '10.0.0.2', 'rttMs': 8.0};
      });

      final events = await TracerouteService.trace(
        rawHost: '10.0.0.2',
        maxHops: 4,
        singleShotRounds: 2,
        lookupGeo: false,
        launchStagger: Duration.zero,
        roundGap: Duration.zero,
      ).toList();

      expect(events.any((e) => e.hops.isNotEmpty && e.hops.first.flag == '!H'), isTrue);
      expect(events.last.hops.first.flag, isNull);
      expect(events.last.hops.last.isTarget, isTrue);

      // UDP port unreachable (code 3) at target is a normal target hit, not an error flag
      messenger.setMockMethodCallHandler(NativeIcmpService.channel, (call) async {
        final ttl = (call.arguments as Map)['ttl'] as int;
        if (ttl == 1) return {'status': 'dest_unreach', 'ip': '10.0.0.2', 'rttMs': 5.0, 'code': 3};
        return {'status': 'timeout'};
      });
      final udpEvents = await TracerouteService.trace(
        rawHost: '10.0.0.2',
        maxHops: 4,
        mode: IcmpProbeMode.udp,
        singleShotRounds: 1,
        lookupGeo: false,
        launchStagger: Duration.zero,
        roundGap: Duration.zero,
        isAndroidOrLinuxOverride: true,
      ).toList();
      expect(udpEvents.last.reachedTarget, isTrue);
      expect(udpEvents.last.hops.single.flag, isNull);
      expect(udpEvents.last.hops.single.isTarget, isTrue);
    });
  });

  group('TracerouteView v2.0.3 status & unreachable badges', () {
    testWidgets('shows reached target pill and early-stopped/unreachable badges', (tester) async {
      SharedPreferences.setMockInitialValues({'np_offline': true, 'np_theme': 'light'});
      final ctrl = AppController();
      await ctrl.load();
      ctrl.selectTab(MainTab.probe);

      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var unreachableMode = false;
      messenger.setMockMethodCallHandler(NativeIcmpService.channel, (call) async {
        final ttl = (call.arguments as Map)['ttl'] as int;
        if (unreachableMode) {
          if (ttl == 1) {
            return {'status': 'dest_unreach', 'ip': '10.0.0.1', 'rttMs': 2.0, 'code': 1};
          }
          return {'status': 'timeout'};
        }
        if (ttl == 1) return {'status': 'ttl_exceeded', 'ip': '10.0.0.1', 'rttMs': 1.5};
        if (ttl == 2) return {'status': 'reply', 'ip': '223.5.5.5', 'rttMs': 29.0};
        return {'status': 'timeout'};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(NativeIcmpService.channel, null));

      tester.view.physicalSize = const Size(1000, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(NetPulseApp(controller: ctrl));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('路由追踪 / MTR'));
      await tester.pump(const Duration(milliseconds: 100));

      await tester.tap(find.text('开始追踪'));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.takeException(), isNull);
      expect(find.text('已到达目标'), findsOneWidget);
      expect(find.text('目标'), findsOneWidget);
      expect(find.text('0% (3)'), findsNWidgets(2));
      expect(find.textContaining('第 3/3 轮'), findsOneWidget);

      unreachableMode = true;
      await tester.tap(find.text('开始追踪'));
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.takeException(), isNull);
      expect(find.text('未到达 · 提前截断'), findsOneWidget);
      expect(find.text('!H'), findsOneWidget);
      expect(find.textContaining('提前截断'), findsAtLeastNWidgets(1));

      await tester.pump(const Duration(seconds: 5));
    });
  });
}

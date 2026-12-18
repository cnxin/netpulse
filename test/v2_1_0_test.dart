import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/core/data/vendor_cli_data.dart';
import 'package:netpulse/core/models/neteng_models.dart';
import 'package:netpulse/core/services/bench_service.dart';
import 'package:netpulse/core/services/pmtud_service.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_theme.dart';
import 'package:netpulse/core/utils/neteng_utils.dart';
import 'package:netpulse/features/toolbox/tools/bench_page.dart';
import 'package:netpulse/features/toolbox/tools/speedtest_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('BenchService UDP framing & UdpRxTracker', () {
    test('encodes and decodes NPB2 UDP packet cleanly', () {
      final hash = benchSessionHash('sess-abc');
      final pkt = encodeBenchUdpPacket(
        sessionHash: hash,
        streamId: 2,
        seq: 42,
        sendTsUs: 123456789,
        totalBytes: 1400,
        flags: kBenchUdpFlagPunch,
      );
      expect(pkt.length, 1400);
      final dec = decodeBenchUdpPacket(pkt)!;
      expect(dec.sessionHash, hash);
      expect(dec.streamId, 2);
      expect(dec.seq, 42);
      expect(dec.sendTsUs, 123456789);
      expect(dec.flags, kBenchUdpFlagPunch);

      pkt[0] = 0;
      expect(decodeBenchUdpPacket(pkt), isNull);
    });

    test('tracks loss, out-of-order, duplicates, and RFC 3550 jitter', () {
      final tr = UdpRxTracker();
      tr.record(1, 1000, 2000, 1000); // transit 1000
      tr.record(2, 2000, 3000, 1000); // transit 1000, d=0
      tr.record(4, 4000, 6600, 1000); // seq 3 missing; transit 2600, d=1600 -> jitter=100us
      tr.record(3, 3000, 4000, 1000); // out-of-order arrives -> lost returns to 0
      tr.record(4, 4000, 6600, 1000); // duplicate
      tr.record(6, 6000, 7000, 1000); // seq 5 lost
      expect(tr.received, 5);
      expect(tr.outOfOrder, 1);
      expect(tr.duplicates, 1);
      expect(tr.lost, 1);
      expect(tr.bytes, 5000);
      expect(tr.jitterMs, greaterThan(0));
    });
  });

  group('BenchServer + BenchService loopback (Protocol v2)', () {
    test('rejects wrong pairing token', () async {
      final server = await BenchServer.start(port: 0, token: '654321', ipv6: false);
      try {
        final snaps = await BenchService.runNetPulseClient(
          BenchConfig(
            host: '127.0.0.1',
            port: server.port,
            token: '000000',
            proto: BenchProto.tcp,
            direction: BenchDirection.up,
            streams: 1,
            durationSeconds: 1,
          ),
        ).toList();
        expect(snaps.isNotEmpty, isTrue);
        expect(snaps.last.done, isTrue);
        expect(snaps.last.error, isNotNull);
      } finally {
        await server.close();
      }
    });

    test('runs TCP multi-stream upload and bidirectional loopback', () async {
      final server = await BenchServer.start(port: 0, token: '123456', ipv6: false);
      try {
        final upSnaps = await BenchService.runNetPulseClient(
          BenchConfig(
            host: '127.0.0.1',
            port: server.port,
            token: '123456',
            proto: BenchProto.tcp,
            direction: BenchDirection.up,
            streams: 2,
            durationSeconds: 1,
            blockBytes: 32768,
          ),
        ).toList();
        final upLast = upSnaps.last;
        expect(upLast.done, isTrue);
        expect(upLast.error, isNull);
        expect(upLast.summary, isNotNull);
        expect(upLast.summary!.totalUpBytes, greaterThan(0));

        final biSnaps = await BenchService.runNetPulseClient(
          BenchConfig(
            host: '127.0.0.1',
            port: server.port,
            token: '123456',
            proto: BenchProto.tcp,
            direction: BenchDirection.bidir,
            streams: 1,
            durationSeconds: 1,
            blockBytes: 32768,
          ),
        ).toList();
        final biLast = biSnaps.last;
        expect(biLast.done, isTrue);
        expect(biLast.error, isNull);
        expect(biLast.summary!.totalUpBytes, greaterThan(0));
        expect(biLast.summary!.totalDownBytes, greaterThan(0));
      } finally {
        await server.close();
      }
    });

    test('runs UDP upload loopback and reports received packets', () async {
      final server = await BenchServer.start(port: 0, ipv6: false);
      try {
        final snaps = await BenchService.runNetPulseClient(
          BenchConfig(
            host: '127.0.0.1',
            port: server.port,
            proto: BenchProto.udp,
            direction: BenchDirection.up,
            durationSeconds: 1,
            targetMbps: 20,
            packetBytes: 1200,
          ),
        ).toList();
        final last = snaps.last;
        expect(last.done, isTrue);
        expect(last.error, isNull);
        expect(last.summary, isNotNull);
        expect(last.summary!.udpReceived, greaterThan(0));
        expect(last.summary!.totalUpBytes, greaterThan(0));
      } finally {
        await server.close();
      }
    });
  });

  group('BenchService iperf3 parser, command preview & export', () {
    test('parses single TCP, SUM, bidir TX/RX, omitted, summary, and UDP lines', () {
      final tcp = BenchService.parseIperf3Line(
        '[  5]   0.00-1.00   sec   112 MBytes   941 Mbits/sec    2    452 KBytes',
      )!;
      expect(tcp.streamTag, '5');
      expect(tcp.isSum, isFalse);
      expect(tcp.isSummary, isFalse);
      expect(tcp.mbps, closeTo(941, 0.1));
      expect(tcp.retransmits, 2);
      expect(tcp.cwndText, '452 KBytes');

      final sum = BenchService.parseIperf3Line(
        '[SUM]   0.00-1.00   sec   1.05 GBytes   9020 Mbits/sec    0',
      )!;
      expect(sum.isSum, isTrue);
      expect(sum.mbps, closeTo(9020, 0.1));
      expect(sum.retransmits, 0);

      final tx = BenchService.parseIperf3Line(
        '[SUM][TX-C]   1.00-2.00   sec   110 MBytes   923 Mbits/sec    1',
      )!;
      expect(tx.isSum, isTrue);
      expect(tx.bidirRole, 'tx');
      final rx = BenchService.parseIperf3Line(
        '[SUM][RX-C]   1.00-2.00   sec   108 MBytes   906 Mbits/sec',
      )!;
      expect(rx.bidirRole, 'rx');

      expect(
        BenchService.parseIperf3Line(
          '[  5]   0.00-1.00   sec   100 MBytes   839 Mbits/sec    0    256 KBytes  (omitted)',
        ),
        isNull,
      );

      final sender = BenchService.parseIperf3Line(
        '[  5]   0.00-10.00  sec  1.10 GBytes   945 Mbits/sec    3             sender',
      )!;
      expect(sender.isSummary, isTrue);
      expect(sender.retransmits, 3);

      final udp = BenchService.parseIperf3Line(
        '[  5]   0.00-1.00   sec  11.9 MBytes  99.8 Mbits/sec  0.142 ms  3/8900 (0.034%)',
      )!;
      expect(udp.jitterMs, closeTo(0.142, 0.001));
      expect(udp.udpLost, 3);
      expect(udp.udpTotal, 8900);
    });

    test('exports CSV and Markdown report cleanly', () {
      const intervals = [
        BenchInterval(second: 1, upMbps: 920.5, downMbps: 0, upBytes: 115062500, retransmits: 1),
        BenchInterval(second: 2, upMbps: 940.0, downMbps: 0, upBytes: 117500000, retransmits: 0),
      ];
      const summary = BenchSummary(
        avgUpMbps: 930.25,
        avgDownMbps: 0,
        minMbps: 920.5,
        maxMbps: 940.0,
        p95Mbps: 940.0,
        totalUpBytes: 232562500,
        totalDownBytes: 0,
        elapsedSeconds: 2.0,
        retransmits: 1,
      );
      final csv = BenchService.exportCsv(intervals);
      expect(csv, contains('sec,up_mbps,down_mbps'));
      expect(csv, contains('1,920.50,0.00'));
      final md = BenchService.exportMarkdownReport(
        engine: 'iperf3',
        target: '192.168.1.10:5201',
        proto: 'TCP',
        direction: '上行',
        streams: 4,
        summary: summary,
        intervals: intervals,
      );
      expect(md, contains('# NetPulse 打流测试报告'));
      expect(md, contains('192.168.1.10:5201'));
      expect(md, contains('930.25'));
    });

    test('builds iperf3 preview args with expected flags', () {
      final cmd = BenchService.buildIperf3CommandPreview(
        const Iperf3Config(
          host: '10.0.0.10',
          port: 5202,
          proto: BenchProto.udp,
          direction: BenchDirection.down,
          streams: 2,
          durationSeconds: 15,
          omitSeconds: 2,
          targetBandwidth: '500M',
          dscp: 46,
          ipv6: true,
        ),
      );
      expect(cmd, contains('-c 10.0.0.10'));
      expect(cmd, contains('-p 5202'));
      expect(cmd, contains('-u'));
      expect(cmd, contains('-R'));
      expect(cmd, contains('-b 500M'));
      expect(cmd, contains('-6'));
    });
  });

  group('PmtudService', () {
    test('discovers PPPoE 1492 MTU', () async {
      final events = await PmtudService.discover(
        rawHost: '203.0.113.10',
        canRunOverride: true,
        probeFn: (host, payload, isIpv6) async => (
          ok: payload + 28 <= 1492,
          rttMs: payload + 28 <= 1492 ? 4.2 : null,
          detail: null,
        ),
      ).toList();
      final last = events.last;
      expect(last.done, isTrue);
      expect(last.error, isNull);
      expect(last.mtu, 1492);
      expect(last.mss, 1452);
    });

    test('discovers jumbo 9000 MTU', () async {
      final events = await PmtudService.discover(
        rawHost: '10.0.0.1',
        includeJumbo: true,
        canRunOverride: true,
        probeFn: (host, payload, isIpv6) async => (
          ok: payload + 28 <= 9000,
          rttMs: 0.8,
          detail: null,
        ),
      ).toList();
      expect(events.last.mtu, 9000);
      expect(events.last.mss, 8960);
    });

    test('reports error when 64B probe is unreachable', () async {
      final events = await PmtudService.discover(
        rawHost: '203.0.113.99',
        canRunOverride: true,
        probeFn: (host, payload, isIpv6) async => (ok: false, rttMs: null, detail: 'timeout'),
      ).toList();
      expect(events.last.done, isTrue);
      expect(events.last.error, isNotNull);
    });
  });

  group('NetengUtils & vendor CLI', () {
    test('diffConfigs supports ignoreBlank, ignoreComments, and unified diff', () {
      const a = 'hostname SW1\n! comment\n\ninterface Gi0/1\n description old\n';
      const b = 'hostname SW1\n! changed comment\ninterface Gi0/1\n description new\n switchport mode trunk\n';
      final res = NetengUtils.diffConfigs(a, b, ignoreBlank: true, ignoreComments: true);
      expect(res.removed, 1);
      expect(res.added, 2);
      expect(res.unchanged, 2);
      final uni = NetengUtils.formatUnifiedDiff(res.lines);
      expect(uni, contains('- description old'));
      expect(uni, contains('+ description new'));
      expect(uni, contains('+ switchport mode trunk'));
    });

    test('parseCron handles presets, steps, weekday names, and invalid input', () {
      final base = DateTime(2026, 12, 18, 10, 0);
      final daily = NetengUtils.parseCron('@daily', from: base, count: 3);
      expect(daily.error, isNull);
      expect(daily.nextRuns.length, 3);
      expect(daily.nextRuns.first, DateTime(2026, 12, 19, 0, 0));

      final step = NetengUtils.parseCron('*/15 9-17 * * MON-FRI', from: base, count: 4);
      expect(step.error, isNull);
      expect(step.nextRuns.first, DateTime(2026, 12, 18, 10, 15));
      expect(step.summary, isNotEmpty);

      final bad = NetengUtils.parseCron('99 * * * *');
      expect(bad.error, isNotNull);
    });

    test('converts between JSON, YAML, and TOML', () {
      const jsonSrc = '{"name":"netpulse","port":5209,"enabled":true,"tags":["ops","bench"],"server":{"host":"0.0.0.0"}}';
      final parsed = NetengUtils.parseConfig(jsonSrc, 'json');
      final yaml = NetengUtils.formatConfig(parsed, 'yaml');
      expect(yaml, contains('name: netpulse'));
      final fromYaml = NetengUtils.parseConfig(yaml, 'yaml');
      expect((fromYaml as Map)['port'], 5209);
      expect(fromYaml['enabled'], isTrue);

      final toml = NetengUtils.formatConfig(fromYaml, 'toml');
      expect(toml, contains('[server]'));
      final fromToml = NetengUtils.parseConfig(toml, 'toml');
      expect((fromToml as Map)['server']['host'], '0.0.0.0');
    });

    test('converts dBm/mW and classifies optical budgets', () {
      expect(NetengUtils.dbmToMw(0), closeTo(1.0, 1e-6));
      expect(NetengUtils.dbmToMw(-3), closeTo(0.5012, 1e-3));
      expect(NetengUtils.mwToDbm(10), closeTo(10.0, 1e-6));

      final ok = NetengUtils.calcOpticalBudget(
        txDbm: -2,
        rxSensitivityDbm: -14.4,
        rxOverloadDbm: 0.5,
        distanceKm: 5,
        attenuationDbPerKm: 0.35,
      );
      expect(ok.status, 'ok');

      final warn = NetengUtils.calcOpticalBudget(
        txDbm: -5,
        rxSensitivityDbm: -14,
        rxOverloadDbm: 0.5,
        distanceKm: 18,
        attenuationDbPerKm: 0.35,
      );
      expect(warn.status, 'warn');

      final fail = NetengUtils.calcOpticalBudget(
        txDbm: -5,
        rxSensitivityDbm: -14,
        rxOverloadDbm: 0.5,
        distanceKm: 40,
        attenuationDbPerKm: 0.35,
      );
      expect(fail.status, 'fail');

      final overload = NetengUtils.calcOpticalBudget(
        txDbm: 3,
        rxSensitivityDbm: -24,
        rxOverloadDbm: -1,
        distanceKm: 0.1,
        attenuationDbPerKm: 0.25,
      );
      expect(overload.status, 'overload');

      expect(kOpticalModules.length, 12);
    });

    test('vendor CLI dataset covers 10 vendors and 156 entries', () {
      expect(kCliVendors.length, 10);
      expect(kVendorCliEntries.length, 156);
    });
  });

  group('BenchPage & SpeedtestPage widget tabs', () {
    testWidgets('BenchPage switches across tabs and server/stepped modes without exception', (tester) async {
      SharedPreferences.setMockInitialValues({'np_offline': true});
      final ctrl = AppController();
      await ctrl.load();

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        AppScope(
          controller: ctrl,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(body: BenchPage()),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('双端打流'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('服务端（监听）'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('netpulse-bench.py'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('客户端（发起）'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('阶梯扫描 (NDR)'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('开始阶梯扫描'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('历史对比'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('暂无打流历史记录'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('SpeedtestPage focuses on public HTTP speedtest without exception', (tester) async {
      SharedPreferences.setMockInitialValues({'np_offline': true});
      final ctrl = AppController();
      await ctrl.load();

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        AppScope(
          controller: ctrl,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(body: SpeedtestPage()),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('开始测速'), findsOneWidget);
      expect(find.text('一键测延迟优选'), findsOneWidget);
      expect(find.text('下载速率'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

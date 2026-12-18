import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:netpulse/core/data/tool_registry.dart';
import 'package:netpulse/core/data/vendor_cli_data.dart';
import 'package:netpulse/core/models/neteng_models.dart';
import 'package:netpulse/core/models/network_models.dart';
import 'package:netpulse/core/services/speedtest_service.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_theme.dart';
import 'package:netpulse/core/utils/config_diff_engine.dart';
import 'package:netpulse/features/toolbox/tools/bench_page.dart';
import 'package:netpulse/features/toolbox/tools/config_diff_page.dart';
import 'package:netpulse/features/toolbox/tools/speedtest_page.dart';
import 'package:netpulse/features/toolbox/tools/vendor_cli_page.dart';

void main() {
  group('v2.5.0 speedtest & bench split', () {
    test('registers ToolIds.bench under perf and routes openBenchTarget there', () async {
      final meta = findToolMeta(ToolIds.bench);
      expect(meta, isNotNull);
      expect(meta!.category, ToolModuleIds.perf);
      expect(findToolMeta(ToolIds.speedtest)!.category, ToolModuleIds.perf);

      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      ctrl.openBenchTarget(engine: 'netpulse', host: '10.0.0.10', port: 5209, token: '123456');
      expect(ctrl.activeToolId, ToolIds.bench);
      final pending = ctrl.consumePending();
      expect(pending?.benchHost, '10.0.0.10');
      expect(pending?.benchPort, 5209);
      expect(pending?.benchToken, '123456');
    });

    test('SpeedtestService presets have unique IDs and valid URLs', () {
      expect(SpeedtestService.presets.length, greaterThanOrEqualTo(3));
      final ids = SpeedtestService.presets.map((p) => p.id).toSet();
      expect(ids.length, SpeedtestService.presets.length);
      for (final p in SpeedtestService.presets) {
        expect(Uri.parse(p.downUrl).hasScheme, isTrue);
        expect(Uri.parse(p.pingUrl).hasScheme, isTrue);
      }
    });

    test('BenchHistoryItem preserves optional latencyMs and public engine round-trip', () {
      const item = BenchHistoryItem(
        id: 'pub_1',
        engine: 'public',
        target: 'Cloudflare',
        proto: 'HTTP',
        direction: '下载/上传',
        streams: 3,
        avgUpMbps: 80.5,
        avgDownMbps: 320.2,
        p95Mbps: 320.2,
        totalBytes: 1024000,
        durationSec: 8,
        timestampIso: '2026-12-18T10:00:00.000Z',
        latencyMs: 18.4,
        jitterMs: 2.1,
      );
      final decoded = BenchHistoryItem.fromJson(item.toJson());
      expect(decoded.engine, 'public');
      expect(decoded.latencyMs, closeTo(18.4, 1e-6));
      expect(decoded.jitterMs, closeTo(2.1, 1e-6));
    });
  });

  group('v2.5.0 vendor CLI catalog', () {
    test('covers 10 vendors (incl. 4 domestic firewalls), 12 categories, 156 unique entries', () {
      expect(kCliVendors.length, 10);
      final vendorIds = kCliVendors.map((v) => v.$1).toSet();
      expect(vendorIds, containsAll(['usg', 'secpath', 'hillstone', 'sangfor']));
      expect(kCliCategories.length, 13);
      expect(kCliCategories.first, '全部');
      expect(kVendorCliEntries.length, 156);

      final seen = <String>{};
      for (final e in kVendorCliEntries) {
        expect(seen.add(e.stableKey), isTrue, reason: 'duplicate ${e.stableKey}');
        expect(kCliCategories.contains(e.category), isTrue, reason: 'bad cat ${e.category}');
        expect(['read', 'config', 'danger'], contains(e.risk));
        for (final vid in vendorIds) {
          expect((e.commands[vid] ?? '').trim(), isNotEmpty, reason: 'missing $vid in ${e.task}');
        }
      }
    });

    test('applyCliPlaceholders replaces filled tokens and keeps unfilled tokens intact', () {
      const cmd = 'ping -a <SRC> -vpn-instance <VRF> <IP> && int <IF>.<VLAN>';
      final out = applyCliPlaceholders(cmd, {
        '<IF>': 'Gi0/0/1',
        '<VLAN>': '100',
        '<IP>': '10.0.0.1',
        '<SRC>': '   ',
      });
      expect(out, 'ping -a <SRC> -vpn-instance <VRF> 10.0.0.1 && int Gi0/0/1.100');
    });

    test('CliEntry JSON round-trip preserves custom fields', () {
      const entry = CliEntry(
        id: 'c_1',
        category: '基础与系统',
        task: '查看自定义状态',
        risk: 'config',
        commands: {'huawei': 'display foo', 'usg': 'display bar'},
        note: '测试备注',
        isCustom: true,
      );
      final restored = CliEntry.fromJson(entry.toJson());
      expect(restored.id, 'c_1');
      expect(restored.risk, 'config');
      expect(restored.commands['usg'], 'display bar');
      expect(restored.isCustom, isTrue);
    });
  });

  group('v2.5.0 ConfigDiffEngine', () {
    test('filters dynamic headers, secrets, and handles custom/invalid regex safely', () {
      const a = '# Last updated 2026-01-01\nLast configuration change at 01:00\nsysname SW1\n local-user admin password cipher AAA\nkeep-me\n';
      const b = '# Last updated 2026-12-18\nLast configuration change at 02:00\nsysname SW1\n local-user admin password cipher BBB\nkeep-me\n';
      final res = ConfigDiffEngine.compute(
        a,
        b,
        opts: const ConfigDiffOptions(ignoreDynamicHeaders: true, ignoreSecrets: true),
      );
      expect(res.added, 0);
      expect(res.removed, 0);
      expect(res.modified, 0);
      expect(res.regexError, isNull);

      final bad = ConfigDiffEngine.compute(
        a,
        b,
        opts: const ConfigDiffOptions(customIgnorePattern: '[unclosed'),
      );
      expect(bad.regexError, isNotNull);
    });

    test('pairs modified lines, computes inline token spans, and preserves parent block headers', () {
      const a = 'interface GigabitEthernet0/0/1\n description Old\n port link-type trunk\n port trunk allow-pass vlan 10 20\n mtu 1500\n#\n';
      const b = 'interface GigabitEthernet0/0/1\n description Old\n port link-type trunk\n port trunk allow-pass vlan 10 20 30\n mtu 9000\n#\n';
      final res = ConfigDiffEngine.compute(a, b);
      expect(res.modified, 2);
      expect(res.blocks.length, 1);
      expect(res.blocks.first.header, 'interface GigabitEthernet0/0/1');

      final mtuRow = res.rows.firstWhere((r) => (r.leftText ?? '').contains('mtu 1500'));
      expect(mtuRow.leftSpans.any((s) => s.changed && s.text.contains('1500')), isTrue);
      expect(mtuRow.rightSpans.any((s) => s.changed && s.text.contains('9000')), isTrue);

      final only = ConfigDiffEngine.buildVisibleItems(res.rows, onlyChanges: true, foldContext: false);
      expect(only.first, isA<BlockHeaderItem>());
      expect((only.first as BlockHeaderItem).header, 'interface GigabitEthernet0/0/1');
    });

    test('folds and expands unchanged context cleanly', () {
      final before = List.generate(30, (i) => 'line-$i').join('\n');
      final after = List.generate(30, (i) => i == 25 ? 'line-25-changed' : 'line-$i').join('\n');
      final res = ConfigDiffEngine.compute(before, after);
      final folded = ConfigDiffEngine.buildVisibleItems(res.rows, onlyChanges: false, foldContext: true, contextLines: 2);
      final fold = folded.whereType<FoldPlaceholderItem>().first;
      expect(fold.hiddenCount, greaterThan(15));

      final expanded = ConfigDiffEngine.buildVisibleItems(
        res.rows,
        onlyChanges: false,
        foldContext: true,
        contextLines: 2,
        expandedFoldIds: {fold.foldId},
      );
      expect(expanded.whereType<FoldPlaceholderItem>(), isEmpty);
      expect(expanded.whereType<DiffRowItem>().length, 30);
    });

    test('handles large configs (>1500x1500 DP threshold) via block alignment without truncation', () {
      final bufA = StringBuffer();
      final bufB = StringBuffer();
      for (var i = 0; i < 400; i++) {
        bufA.writeln('interface Gi0/0/$i');
        bufA.writeln(' description port-$i');
        bufA.writeln(' port link-type access');
        bufA.writeln(' port default vlan ${100 + (i % 50)}');
        bufA.writeln('#');
        bufB.writeln('interface Gi0/0/$i');
        bufB.writeln(i == 0 || i == 399 ? ' description port-$i-updated' : ' description port-$i');
        bufB.writeln(' port link-type access');
        bufB.writeln(' port default vlan ${100 + (i % 50)}');
        bufB.writeln('#');
      }
      final res = ConfigDiffEngine.compute(bufA.toString(), bufB.toString());
      expect(res.usedBlockAlignment, isTrue);
      expect(res.rows.length, 2000);
      expect(res.modified, 2);
      expect(res.blocks.length, 2);
    });

    test('generates heuristic vendor patch/rollback drafts without double negation and escapes HTML', () {
      const a = 'interface Gi0/0/1\n undo shutdown\n mtu 1500\n#\n';
      const b = 'interface Gi0/0/1\n mtu 9000\n description <script>alert(1)</script>\n#\n';
      final res = ConfigDiffEngine.compute(a, b);
      final hw = ConfigDiffEngine.generatePatchAndRollback(res, vendor: 'huawei');
      expect(hw.patch, contains('启发式草稿'));
      expect(hw.patch, contains('interface Gi0/0/1'));
      expect(hw.patch, contains(' shutdown'));
      expect(hw.patch, isNot(contains('undo undo')));
      expect(hw.rollback, contains('undo description'));

      final cisco = ConfigDiffEngine.generatePatchAndRollback(res, vendor: 'cisco');
      expect(cisco.rollback, contains('no description'));

      final html = ConfigDiffEngine.formatHtmlReport(res);
      expect(html, contains('&lt;script&gt;'));
      expect(html, isNot(contains('<script>alert(1)</script>')));
    });
  });

  group('v2.5.0 widgets at desktop & mobile sizes', () {
    Future<AppController> mkCtrl() async {
      SharedPreferences.setMockInitialValues({'np_offline': true});
      final ctrl = AppController();
      await ctrl.load();
      return ctrl;
    }

    Widget wrap(AppController ctrl, Widget child) => AppScope(
          controller: ctrl,
          child: MaterialApp(theme: AppTheme.light(), home: Scaffold(body: child)),
        );

    testWidgets('VendorCliPage, ConfigDiffPage, BenchPage, SpeedtestPage render cleanly on 1280x800 and 390x844',
        (tester) async {
      final ctrl = await mkCtrl();
      for (final size in const [Size(1280, 800), Size(390, 844)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        for (final page in const <Widget>[SpeedtestPage(), BenchPage(), VendorCliPage(), ConfigDiffPage()]) {
          await tester.pumpWidget(wrap(ctrl, page));
          await tester.pump(const Duration(milliseconds: 60));
          expect(tester.takeException(), isNull, reason: '${page.runtimeType} failed at $size');
        }
      }
    });
  });
}

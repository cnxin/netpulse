import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/core/data/tool_registry.dart';
import 'package:netpulse/core/models/network_models.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_tokens.dart';
import 'package:netpulse/features/toolbox/toolbox_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('v2.9.5 dismissible tool update dot (replaces permanent 新/升 pills)', () {
    test('only the 2 recently upgraded tools define badgeRev (configDiff & terminal)', () {
      final badged = kAllTools.where((t) => t.badgeRev != null).map((t) => t.id).toSet();
      expect(badged, {ToolIds.configDiff, ToolIds.terminal});
    });

    test('AppController dismisses tool dot on openTool and persists across reloads', () async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();

      final diffMeta = findToolMeta(ToolIds.configDiff)!;
      final termMeta = findToolMeta(ToolIds.terminal)!;
      final dnsMeta = findToolMeta(ToolIds.dns)!;

      expect(ctrl.hasUnseenToolBadge(diffMeta), isTrue);
      expect(ctrl.hasUnseenToolBadge(termMeta), isTrue);
      expect(ctrl.hasUnseenToolBadge(dnsMeta), isFalse);

      ctrl.openTool(ToolIds.configDiff);
      expect(ctrl.hasUnseenToolBadge(diffMeta), isFalse);
      expect(ctrl.hasUnseenToolBadge(termMeta), isTrue);
      ctrl.dispose();

      // Reload a fresh AppController from the same SharedPreferences instance.
      final reloaded = AppController();
      await reloaded.load();
      addTearDown(reloaded.dispose);
      expect(reloaded.hasUnseenToolBadge(diffMeta), isFalse);
      expect(reloaded.hasUnseenToolBadge(termMeta), isTrue);
    });

    testWidgets('ToolboxPage renders dismissible dot in card/grid/list views with zero 新/升 pills', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      addTearDown(ctrl.dispose);

      Widget buildApp() => AppScope(
            controller: ctrl,
            child: MaterialApp(
              theme: ThemeData.light().copyWith(extensions: const [NetPulseTokens.light]),
              home: const Scaffold(body: ToolboxPage()),
            ),
          );

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      ctrl.openToolboxCategory(ToolModuleIds.ops);

      for (final mode in ToolboxViewMode.values) {
        ctrl.setToolboxView(mode: mode, isDesktop: true);
        await tester.pumpWidget(buildApp());
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull, reason: 'Layout error in mode $mode');
        expect(find.byKey(const Key('tool_dot_${ToolIds.configDiff}')), findsOneWidget);
        expect(find.byKey(const Key('tool_dot_${ToolIds.terminal}')), findsOneWidget);
        expect(find.text('新'), findsNothing);
        expect(find.text('升级'), findsNothing);
        expect(find.text('升'), findsNothing);
      }

      // Open configDiff and navigate back -> dot must vanish immediately.
      ctrl.openTool(ToolIds.configDiff);
      ctrl.closeActiveTool();
      await tester.pumpWidget(buildApp());
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byKey(const Key('tool_dot_${ToolIds.configDiff}')), findsNothing);
      expect(find.byKey(const Key('tool_dot_${ToolIds.terminal}')), findsOneWidget);
    });
  });
}

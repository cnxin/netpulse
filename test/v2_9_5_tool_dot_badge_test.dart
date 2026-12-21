import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/core/data/tool_registry.dart';
import 'package:netpulse/core/models/network_models.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_tokens.dart';
import 'package:netpulse/features/toolbox/toolbox_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('v2.9.5+ dismissible tool update dot (replaces permanent 新/升 pills)', () {
    test('only the 2 most recently upgraded tools define badgeRev (wifiInfo & configDiff)', () {
      final badged = kAllTools.where((t) => t.badgeRev != null).map((t) => t.id).toSet();
      expect(badged, {ToolIds.wifiInfo, ToolIds.configDiff});
    });

    test('AppController dismisses tool dot on openTool and persists across reloads', () async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();

      final wifiMeta = findToolMeta(ToolIds.wifiInfo)!;
      final diffMeta = findToolMeta(ToolIds.configDiff)!;
      final dnsMeta = findToolMeta(ToolIds.dns)!;

      expect(ctrl.hasUnseenToolBadge(wifiMeta), isTrue);
      expect(ctrl.hasUnseenToolBadge(diffMeta), isTrue);
      expect(ctrl.hasUnseenToolBadge(dnsMeta), isFalse);

      ctrl.openTool(ToolIds.wifiInfo);
      expect(ctrl.hasUnseenToolBadge(wifiMeta), isFalse);
      expect(ctrl.hasUnseenToolBadge(diffMeta), isTrue);
      ctrl.dispose();

      // Reload a fresh AppController from the same SharedPreferences instance.
      final reloaded = AppController();
      await reloaded.load();
      addTearDown(reloaded.dispose);
      expect(reloaded.hasUnseenToolBadge(wifiMeta), isFalse);
      expect(reloaded.hasUnseenToolBadge(diffMeta), isTrue);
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

      ctrl.openToolboxCategory(ToolModuleIds.lan);

      for (final mode in ToolboxViewMode.values) {
        ctrl.setToolboxView(mode: mode, isDesktop: true);
        await tester.pumpWidget(buildApp());
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull, reason: 'Layout error in mode $mode');
        expect(find.byKey(const Key('tool_dot_${ToolIds.wifiInfo}')), findsOneWidget);
        expect(find.text('新'), findsNothing);
        expect(find.text('升级'), findsNothing);
        expect(find.text('升'), findsNothing);
      }

      // Open wifiInfo and navigate back -> dot must vanish immediately.
      ctrl.openTool(ToolIds.wifiInfo);
      ctrl.closeActiveTool();
      await tester.pumpWidget(buildApp());
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byKey(const Key('tool_dot_${ToolIds.wifiInfo}')), findsNothing);
    });
  });
}

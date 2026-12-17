import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netpulse/app.dart';
import 'package:netpulse/core/data/tool_registry.dart';
import 'package:netpulse/core/models/network_models.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Desktop layout renders all tabs, toolbox tools, and dark mode without overflow', (tester) async {
    SharedPreferences.setMockInitialValues({'np_offline': true, 'np_theme': 'light'});
    final controller = AppController();
    await controller.load();

    tester.view.physicalSize = const Size(1280, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(NetPulseApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('NetPulse'), findsWidgets);
    expect(tester.takeException(), isNull);

    for (final tab in [MainTab.lan, MainTab.probe, MainTab.routes, MainTab.toolbox, MainTab.settings, MainTab.overview]) {
      controller.selectTab(tab);
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.takeException(), isNull, reason: 'Exception on desktop tab $tab');
    }

    for (final cat in ['all', 'fav', ...kToolModules.map((m) => m.id)]) {
      controller.openToolboxCategory(cat);
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.takeException(), isNull, reason: 'Exception on desktop toolbox module $cat');
    }

    for (final toolId in [
      ToolIds.subnet,
      ToolIds.converter,
      ToolIds.reference,
      ToolIds.icp,
      ToolIds.wol,
      ToolIds.dns,
      ToolIds.ssl,
      ToolIds.whois,
      ToolIds.httpDiag,
      ToolIds.ipGeo,
      ToolIds.portScan,
      ToolIds.proxyTest,
      ToolIds.serviceDiscovery,
      ToolIds.bandwidthCalc,
      ToolIds.speedtest,
      ToolIds.socketDebug,
      ToolIds.monitor,
      ToolIds.codec,
      ToolIds.wifiInfo,
      ToolIds.siteCheck,
    ]) {
      controller.openTool(toolId);
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.takeException(), isNull, reason: 'Exception on desktop tool $toolId');
    }

    controller.openTool(ToolIds.subnet);
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.text('192.168.31.0/24'), findsOneWidget);

    controller.setThemeMode(ThemeMode.dark);
    await tester.pump(const Duration(milliseconds: 80));
    expect(controller.themeMode, ThemeMode.dark);
    expect(tester.takeException(), isNull);

    // Narrow/short desktop viewport (checks scrollable sidebar & topbar breadcrumb)
    tester.view.physicalSize = const Size(860, 620);
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.takeException(), isNull, reason: 'Exception on narrow desktop 860x620');
    controller.openToolboxCategory('all');
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.takeException(), isNull, reason: 'Exception on narrow desktop toolbox');
    controller.selectTab(MainTab.overview);
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.takeException(), isNull, reason: 'Exception on narrow desktop overview');

    // Drain any FakeAsync timeout timers from initial OS probes
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Mobile 390x844 layout renders all tabs and all 20 tools cleanly without layout exception', (tester) async {
    SharedPreferences.setMockInitialValues({'np_offline': true, 'np_theme': 'dark'});
    final controller = AppController();
    await controller.load();

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(NetPulseApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);

    for (final tab in [MainTab.lan, MainTab.probe, MainTab.routes, MainTab.toolbox, MainTab.settings]) {
      controller.selectTab(tab);
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.takeException(), isNull, reason: 'Exception on mobile tab $tab');
    }

    for (final cat in ['all', 'fav', ...kToolModules.map((m) => m.id)]) {
      controller.openToolboxCategory(cat);
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.takeException(), isNull, reason: 'Exception on mobile toolbox module $cat');
    }

    for (final toolId in [
      ToolIds.subnet,
      ToolIds.converter,
      ToolIds.reference,
      ToolIds.icp,
      ToolIds.wol,
      ToolIds.dns,
      ToolIds.ssl,
      ToolIds.whois,
      ToolIds.httpDiag,
      ToolIds.ipGeo,
      ToolIds.portScan,
      ToolIds.proxyTest,
      ToolIds.serviceDiscovery,
      ToolIds.bandwidthCalc,
      ToolIds.speedtest,
      ToolIds.socketDebug,
      ToolIds.monitor,
      ToolIds.codec,
      ToolIds.wifiInfo,
      ToolIds.siteCheck,
    ]) {
      controller.openTool(toolId);
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.takeException(), isNull, reason: 'Exception on mobile tool $toolId');
    }

    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 5));
  });
}

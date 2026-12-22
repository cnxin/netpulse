import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/tool_registry.dart';
import '../../core/models/network_models.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/app_info.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/platform_info.dart';
import '../../core/widgets/command_palette.dart';
import '../../core/widgets/np_components.dart';
import '../lan/lan_page.dart';
import '../overview/overview_page.dart';
import '../probe/probe_page.dart';
import '../routes/routes_page.dart';
import '../settings/settings_page.dart';
import '../toolbox/toolbox_page.dart';

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  static const double _sidebarWidth = 244;

  static const _workspaceItems = <(MainTab tab, String label, String shortLabel, IconData icon)>[
    (MainTab.overview, '概览与 IPv6', '概览', Icons.dashboard_rounded),
    (MainTab.lan, '局域网扫描', '局域网', Icons.radar_rounded),
    (MainTab.probe, '连通性诊断', '诊断', Icons.show_chart_rounded),
    (MainTab.routes, '本机与路由', '路由', Icons.alt_route_rounded),
  ];

  static const _mobileNavItems = <(MainTab tab, String shortLabel, IconData icon)>[
    (MainTab.overview, '概览', Icons.dashboard_rounded),
    (MainTab.lan, '局域网', Icons.radar_rounded),
    (MainTab.probe, '诊断', Icons.show_chart_rounded),
    (MainTab.routes, '路由', Icons.alt_route_rounded),
    (MainTab.toolbox, '工具箱', Icons.grid_view_rounded),
  ];

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  DateTime? _lastBackAt;
  double _edgeDragDx = 0;
  bool _startupUpdateChecked = false;
  final Set<MainTab> _mountedTabs = {};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_startupUpdateChecked) {
      _startupUpdateChecked = true;
      final ctrl = AppScope.of(context);
      if (!PlatformInfo.isWeb) {
        unawaited(_runStartupUpdateCheckAfterLoad(ctrl));
      }
    }
  }

  Future<void> _runStartupUpdateCheckAfterLoad(AppController ctrl) async {
    // Wait until persisted user preferences (offlineMode / autoCheckUpdates) are loaded (v2.8.1 P2-2).
    await ctrl.whenLoaded;
    if (!mounted || ctrl.offlineMode || !ctrl.autoCheckUpdates) return;
    await ctrl.checkForUpdates(silent: true);
  }

  int _indexFor(MainTab tab) => switch (tab) {
        MainTab.overview => 0,
        MainTab.lan => 1,
        MainTab.probe => 2,
        MainTab.routes => 3,
        MainTab.toolbox => 4,
        MainTab.settings => 5,
      };

  String _mobileTitleFor(AppController ctrl) {
    if (ctrl.activeTab == MainTab.toolbox) {
      if (ctrl.activeToolId != null) {
        return findToolMeta(ctrl.activeToolId!)?.title ?? '工具箱';
      }
      if (ctrl.selectedToolCategory == 'fav') return '已收藏工具';
      return findToolModule(ctrl.selectedToolCategory)?.title ?? '工具箱';
    }
    return switch (ctrl.activeTab) {
      MainTab.overview => 'NetPulse',
      MainTab.lan => '局域网扫描',
      MainTab.probe => '连通性诊断',
      MainTab.routes => '本机与路由',
      MainTab.settings => '设置',
      MainTab.toolbox => '工具箱',
    };
  }

  void _handleMobileBack(BuildContext context, AppController ctrl) {
    if (ctrl.goBack()) {
      return;
    }
    final now = DateTime.now();
    if (_lastBackAt != null && now.difference(_lastBackAt!) < const Duration(seconds: 2)) {
      _lastBackAt = null;
      SystemNavigator.pop();
      return;
    }
    _lastBackAt = now;
    showNotice(context, '再按一次返回桌面');
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final isDesktop = width >= 820;

    _mountedTabs.add(ctrl.activeTab);
    final body = IndexedStack(
      index: _indexFor(ctrl.activeTab),
      children: [
        _mountedTabs.contains(MainTab.overview) ? const OverviewPage() : const SizedBox.shrink(),
        _mountedTabs.contains(MainTab.lan) ? const LanPage() : const SizedBox.shrink(),
        _mountedTabs.contains(MainTab.probe) ? const ProbePage() : const SizedBox.shrink(),
        _mountedTabs.contains(MainTab.routes) ? const RoutesPage() : const SizedBox.shrink(),
        _mountedTabs.contains(MainTab.toolbox) ? const ToolboxPage() : const SizedBox.shrink(),
        _mountedTabs.contains(MainTab.settings) ? const SettingsPage() : const SizedBox.shrink(),
      ],
    );

    if (isDesktop) {
      final isZen = ctrl.terminalZenMode;
      final showSidebar = !isZen && !ctrl.desktopSidebarCollapsed;
      final contentWidth = showSidebar ? (width - AppShell._sidebarWidth) : width;
      return Scaffold(
        backgroundColor: t.canvas,
        body: Row(
          children: [
            if (showSidebar)
              _DesktopSidebar(
                width: AppShell._sidebarWidth,
                ctrl: ctrl,
                workspaceItems: AppShell._workspaceItems,
              ),
            Expanded(
              child: Column(
                children: [
                  if (!isZen)
                    _TopStatusBar(ctrl: ctrl, isDesktop: true, width: contentWidth),
                  Expanded(child: body),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final canEdgeSwipeBack = (ctrl.activeTab == MainTab.toolbox && ctrl.activeToolId != null) ||
        ctrl.activeTab == MainTab.settings;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _handleMobileBack(context, ctrl);
        }
      },
      child: Scaffold(
        backgroundColor: t.canvas,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              _TopStatusBar(
                ctrl: ctrl,
                isDesktop: false,
                width: width,
                mobileTitle: _mobileTitleFor(ctrl),
              ),
              Expanded(
                child: Stack(
                  children: [
                    body,
                    if (canEdgeSwipeBack)
                      Positioned(
                        left: 0,
                        top: 0,
                        bottom: 0,
                        width: 24,
                        child: GestureDetector(
                          key: const Key('mobile_edge_swipe_back'),
                          behavior: HitTestBehavior.translucent,
                          onHorizontalDragStart: (_) => _edgeDragDx = 0,
                          onHorizontalDragUpdate: (d) => _edgeDragDx += d.delta.dx,
                          onHorizontalDragCancel: () => _edgeDragDx = 0,
                          onHorizontalDragEnd: (d) {
                            final vx = d.primaryVelocity ?? 0;
                            final shouldPop = _edgeDragDx > 72 || (vx > 320 && _edgeDragDx > 24);
                            _edgeDragDx = 0;
                            if (shouldPop) {
                              HapticFeedback.lightImpact();
                              ctrl.goBack();
                            }
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        bottomNavigationBar: _MobileBottomBar(
          items: AppShell._mobileNavItems,
          activeTab: ctrl.activeTab,
          onSelect: (tab) {
            if (tab == MainTab.toolbox && ctrl.activeTab == MainTab.toolbox) {
              ctrl.openToolboxCategory('all');
              return;
            }
            ctrl.selectTab(tab);
          },
        ),
      ),
    );
  }
}

class _MobileBottomBar extends StatelessWidget {
  const _MobileBottomBar({
    required this.items,
    required this.activeTab,
    required this.onSelect,
  });

  final List<(MainTab tab, String shortLabel, IconData icon)> items;
  final MainTab activeTab;
  final ValueChanged<MainTab> onSelect;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(top: BorderSide(color: t.border)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
          child: Row(
            children: [
              for (final it in items)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Semantics(
                      button: true,
                      selected: activeTab == it.$1,
                      label: it.$2,
                      child: Material(
                        key: Key('mobile_nav_tile_${it.$1.name}'),
                        color: activeTab == it.$1 ? t.accentSoft : Colors.transparent,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: activeTab == it.$1
                              ? BorderSide(
                                  color: isDark
                                      ? t.borderStrong
                                      : t.accentBorder.withValues(alpha: 0.6),
                                )
                              : BorderSide.none,
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          key: Key('mobile_nav_${it.$1.name}'),
                          borderRadius: BorderRadius.circular(14),
                          splashColor: t.accent.withValues(alpha: 0.14),
                          highlightColor: t.accent.withValues(alpha: 0.08),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            onSelect(it.$1);
                          },
                          child: SizedBox(
                            height: 52,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  it.$3,
                                  size: 21,
                                  color: activeTab == it.$1 ? t.accent : t.muted,
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  it.$2,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight:
                                        activeTab == it.$1 ? FontWeight.w600 : FontWeight.w500,
                                    color: activeTab == it.$1 ? t.accent : t.muted,
                                    height: 1.1,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopSidebar extends StatelessWidget {
  const _DesktopSidebar({
    required this.width,
    required this.ctrl,
    required this.workspaceItems,
  });

  final double width;
  final AppController ctrl;
  final List<(MainTab, String, String, IconData)> workspaceItems;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final activeTool = ctrl.activeToolId != null ? findToolMeta(ctrl.activeToolId!) : null;
    final inToolbox = ctrl.activeTab == MainTab.toolbox;
    final allToolsActive = inToolbox &&
        activeTool == null &&
        (ctrl.selectedToolCategory == 'all' || ctrl.selectedToolCategory == 'fav');

    return Container(
      width: width,
      decoration: BoxDecoration(
        color: t.sidebar,
        border: Border(right: BorderSide(color: t.border)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Brand header
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 20),
            child: Row(
              children: [
                const NpBrandMark(size: 34),
                const SizedBox(width: 11),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'NetPulse',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        color: t.ink,
                        letterSpacing: -0.3,
                      ),
                    ),
                    Text('网络诊断与开发工具', style: TextStyle(fontSize: 11.5, color: t.muted)),
                  ],
                ),
              ],
            ),
          ),

          // Scrollable grouped navigation
          Expanded(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                _SidebarGroupLabel('工作台'),
                const SizedBox(height: 6),
                for (final it in workspaceItems)
                  _SidebarNavTile(
                    icon: it.$4,
                    label: it.$2,
                    active: ctrl.activeTab == it.$1,
                    trailing: _workspaceTrailing(t, it.$1),
                    onTap: () => ctrl.selectTab(it.$1),
                  ),
                const SizedBox(height: 20),
                _SidebarGroupLabel('工具模块'),
                const SizedBox(height: 6),
                _SidebarNavTile(
                  icon: Icons.grid_view_rounded,
                  label: '全部工具',
                  active: allToolsActive,
                  count: kAllTools.length,
                  onTap: () => ctrl.openToolboxCategory('all'),
                ),
                for (final mod in kToolModules)
                  _SidebarNavTile(
                    icon: mod.icon,
                    label: mod.title,
                    active: inToolbox &&
                        (activeTool?.category == mod.id ||
                            (activeTool == null && ctrl.selectedToolCategory == mod.id)),
                    count: toolsInModule(mod.id).length,
                    onTap: () => ctrl.openToolboxCategory(mod.id),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),

          // Pinned footer
          Divider(color: t.border),
          const SizedBox(height: 8),
          _SidebarNavTile(
            icon: Icons.settings_outlined,
            label: '设置',
            active: ctrl.activeTab == MainTab.settings,
            trailing: ctrl.hasAvailableUpdate
                ? const NpPill('新版本', tone: NpTone.ok)
                : null,
            onTap: () => ctrl.selectTab(MainTab.settings),
          ),
          const SizedBox(height: 6),
          Tooltip(
            message: PlatformInfo.permissionSummary,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(PlatformInfo.label, style: TextStyle(fontSize: 11.5, color: t.muted)),
                  Text(kAppShortVersion, style: monoText(context, size: 11.5, color: t.muted)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget? _workspaceTrailing(NetPulseTokens t, MainTab tab) {
    if (tab == MainTab.overview) {
      final (_, fg, _) = toneColors(t, toneForStep(ctrl.ipv6TopStatus));
      return Container(width: 7, height: 7, decoration: BoxDecoration(color: fg, shape: BoxShape.circle));
    }
    if (tab == MainTab.lan && ctrl.lanDeviceCount > 0) {
      return Text('${ctrl.lanDeviceCount}', style: kMonoStyle.copyWith(fontSize: 11.5, color: t.muted));
    }
    if (tab == MainTab.probe && ctrl.probeRunning) {
      return Container(width: 7, height: 7, decoration: BoxDecoration(color: t.ok, shape: BoxShape.circle));
    }
    if (tab == MainTab.routes && PlatformInfo.isIOS) {
      return Text('受限', style: TextStyle(fontSize: 11, color: t.warn, fontWeight: FontWeight.w500));
    }
    return null;
  }
}

class _SidebarGroupLabel extends StatelessWidget {
  const _SidebarGroupLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: t.muted,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

class _SidebarNavTile extends StatelessWidget {
  const _SidebarNavTile({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
    this.trailing,
    this.count,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  final Widget? trailing;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: NpInteractive(
        pressScale: 0.98,
        hoverLiftY: 0,
        builder: (_, hovered, pressed) {
          final bg = active
              ? (hovered ? Color.lerp(t.accentSoft, t.accent, 0.10)! : t.accentSoft)
              : (pressed ? t.surfaceHover : (hovered ? t.surface2 : Colors.transparent));
          return Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              hoverColor: Colors.transparent,
              splashColor: t.accent.withValues(alpha: 0.08),
              onTap: onTap,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                curve: NpInteractive.springCurve,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: active ? t.accentBorder : Colors.transparent),
                ),
                child: Row(
                  children: [
                    Icon(icon, size: 18, color: active ? t.accent : (hovered ? t.ink : t.muted)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                          color: active ? t.accent : (hovered ? t.ink : t.ink2),
                        ),
                      ),
                    ),
                    if (trailing != null)
                      trailing!
                    else if (count != null)
                      Text(
                        '$count',
                        style: monoText(
                          context,
                          size: 11.5,
                          color: active ? t.accent.withValues(alpha: 0.85) : t.muted,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _TopStatusBar extends StatelessWidget {
  const _TopStatusBar({
    required this.ctrl,
    required this.isDesktop,
    required this.width,
    this.mobileTitle,
  });

  final AppController ctrl;
  final bool isDesktop;
  final double width;
  final String? mobileTitle;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activeTool = (ctrl.activeTab == MainTab.toolbox && ctrl.activeToolId != null)
        ? findToolMeta(ctrl.activeToolId!)
        : null;

    return Container(
      height: 56,
      padding: EdgeInsets.symmetric(horizontal: isDesktop ? 24 : 14),
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(bottom: BorderSide(color: t.border)),
      ),
      child: Row(
        children: [
          if (isDesktop) ...[
            _TopIconBtn(
              key: const Key('desktop_sidebar_toggle'),
              icon: ctrl.desktopSidebarCollapsed ? Icons.menu_rounded : Icons.menu_open_rounded,
              tooltip: ctrl.desktopSidebarCollapsed ? '展开左侧导航栏' : '收起左侧导航栏',
              active: ctrl.desktopSidebarCollapsed,
              onTap: ctrl.toggleDesktopSidebar,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: activeTool != null
                  ? _ToolBreadcrumb(ctrl: ctrl, tool: activeTool)
                  : Row(
                      children: [
                        Container(width: 7, height: 7, decoration: BoxDecoration(color: t.ok, shape: BoxShape.circle)),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            ctrl.primaryInterfaceName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink),
                          ),
                        ),
                        if (width >= 760 && ctrl.primaryIpv4 != null) ...[
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Text('·', style: TextStyle(color: t.borderStrong, fontWeight: FontWeight.w700)),
                          ),
                          NpCopyable(display: ctrl.primaryIpv4!),
                        ],
                        if (width >= 640) ...[
                          const SizedBox(width: 10),
                          NpPill(ctrl.ipv6TopBadge, tone: toneForStep(ctrl.ipv6TopStatus)),
                        ],
                        if (width >= 900 && ctrl.hasVpnTunnel) ...[
                          const SizedBox(width: 6),
                          const NpPill('VPN', tone: NpTone.violet),
                        ],
                      ],
                    ),
            ),
          ] else
            Expanded(
              child: Row(
                children: [
                  if (activeTool != null || ctrl.activeTab == MainTab.settings) ...[
                    _TopIconBtn(
                      key: const Key('mobile_topbar_back'),
                      icon: Icons.arrow_back_rounded,
                      tooltip: '返回',
                      onTap: ctrl.goBack,
                    ),
                    const SizedBox(width: 6),
                  ] else ...[
                    const NpBrandMark(size: 28),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Text(
                      mobileTitle ?? 'NetPulse',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink, letterSpacing: -0.2),
                    ),
                  ),
                ],
              ),
            ),

          if (isDesktop) ...[
            const SizedBox(width: 12),
            ListenableBuilder(
              listenable: ctrl.monitor,
              builder: (context, _) {
                if (!ctrl.monitor.running) return const SizedBox.shrink();
                final down = ctrl.monitor.downCount;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => ctrl.openTool(ToolIds.monitor),
                    child: NpPill(
                      down > 0 ? '监控告警 · $down 掉线' : '监控中',
                      tone: down > 0 ? NpTone.err : NpTone.ok,
                      dot: true,
                    ),
                  ),
                );
              },
            ),
            if (ctrl.offlineMode) ...[
              const NpPill('离线模式', tone: NpTone.warn),
              const SizedBox(width: 8),
            ],
            _SearchTrigger(
              width: width >= 820 ? 236 : 168,
              onTap: () => showCommandPalette(context, ctrl),
            ),
            const SizedBox(width: 8),
            _TopIconBtn(
              icon: ctrl.privacyMode ? Icons.visibility_off_outlined : Icons.visibility_outlined,
              tooltip: ctrl.privacyMode ? '关闭隐私脱敏' : '开启隐私脱敏',
              active: ctrl.privacyMode,
              onTap: () {
                ctrl.setPrivacyMode(!ctrl.privacyMode);
                showNotice(context, ctrl.privacyMode ? '已开启隐私脱敏' : '已关闭隐私脱敏');
              },
            ),
            const SizedBox(width: 4),
            _TopIconBtn(
              icon: Icons.refresh_rounded,
              tooltip: '刷新网络状态',
              onTap: () {
                ctrl.triggerGlobalRefresh();
                showNotice(context, '已刷新网络状态');
              },
            ),
            const SizedBox(width: 4),
            _TopIconBtn(
              icon: isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
              tooltip: '切换浅色 / 深色主题',
              onTap: () => ctrl.toggleLightDark(context),
            ),
          ] else ...[
            _TopIconBtn(
              icon: Icons.search_rounded,
              tooltip: '快捷搜索',
              onTap: () => showCommandPalette(context, ctrl),
            ),
            const SizedBox(width: 4),
            _TopIconBtn(
              icon: isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
              tooltip: '切换浅色 / 深色主题',
              onTap: () => ctrl.toggleLightDark(context),
            ),
            const SizedBox(width: 4),
            _TopIconBtn(
              icon: Icons.settings_outlined,
              tooltip: ctrl.hasAvailableUpdate ? '设置（发现新版本）' : '设置',
              active: ctrl.activeTab == MainTab.settings,
              showDot: ctrl.privacyMode || ctrl.offlineMode || ctrl.hasAvailableUpdate,
              onTap: () => ctrl.selectTab(MainTab.settings),
            ),
          ],
        ],
      ),
    );
  }
}

class _ToolBreadcrumb extends StatelessWidget {
  const _ToolBreadcrumb({required this.ctrl, required this.tool});
  final AppController ctrl;
  final ToolMeta tool;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return LayoutBuilder(
      builder: (context, c) {
        final showRoot = c.maxWidth >= 220;
        final showCategory = c.maxWidth >= 140;
        return Row(
          children: [
            if (showRoot) ...[
              InkWell(
                onTap: () => ctrl.openToolboxCategory('all'),
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Text('工具箱', style: TextStyle(fontSize: 13, color: t.muted)),
                ),
              ),
              Icon(Icons.chevron_right_rounded, size: 16, color: t.muted),
            ],
            if (showCategory) ...[
              Flexible(
                flex: 0,
                child: InkWell(
                  onTap: () => ctrl.openToolboxCategory(tool.category),
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    child: Text(
                      tool.categoryLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: t.muted),
                    ),
                  ),
                ),
              ),
              Icon(Icons.chevron_right_rounded, size: 16, color: t.muted),
            ],
            Flexible(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  tool.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _SearchTrigger extends StatelessWidget {
  const _SearchTrigger({required this.width, required this.onTap});
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return SizedBox(
      width: width,
      height: 34,
      child: NpInteractive(
        pressScale: 0.985,
        hoverLiftY: 0,
        builder: (_, hovered, pressed) => InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          hoverColor: Colors.transparent,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            curve: NpInteractive.springCurve,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: pressed ? t.surfaceHover : (hovered ? t.surfaceHover : t.surface2),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: hovered ? t.accentBorder : t.border),
            ),
            child: Row(
              children: [
                Icon(Icons.search_rounded, size: 16, color: hovered ? t.accent : t.muted),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '搜索工具、IP 或域名...',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, color: hovered ? t.ink2 : t.muted),
                  ),
                ),
                const SizedBox(width: 6),
                Text(PlatformInfo.shortcutHint, style: monoText(context, size: 11, color: t.muted)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TopIconBtn extends StatelessWidget {
  const _TopIconBtn({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
    this.showDot = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;
  final bool showDot;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Tooltip(
      message: tooltip,
      child: NpInteractive(
        pressScale: 0.90,
        hoverLiftY: 0,
        hoverScale: 1.04,
        builder: (_, hovered, pressed) {
          final bg = active
              ? (hovered ? Color.lerp(t.accentSoft, t.accent, 0.14)! : t.accentSoft)
              : (pressed ? t.surfaceHover : (hovered ? t.surface2 : Colors.transparent));
          final bd = active
              ? (hovered ? t.accent : t.accentBorder)
              : (hovered ? t.border : Colors.transparent);
          return Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(10),
              hoverColor: Colors.transparent,
              splashColor: t.accent.withValues(alpha: 0.10),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                curve: NpInteractive.springCurve,
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: bd),
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Icon(icon, size: 18, color: active ? t.accent : (hovered ? t.ink : t.ink2)),
                    if (showDot)
                      Positioned(
                        top: 6,
                        right: 6,
                        child: Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(color: t.accent, shape: BoxShape.circle),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

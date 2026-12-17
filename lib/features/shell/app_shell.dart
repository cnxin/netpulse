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

class AppShell extends StatelessWidget {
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
        return findToolMeta(ctrl.activeToolId!)?.categoryLabel ?? '工具箱';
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

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final width = MediaQuery.of(context).size.width;
    final isDesktop = width >= 820;

    final body = IndexedStack(
      index: _indexFor(ctrl.activeTab),
      children: const [
        OverviewPage(),
        LanPage(),
        ProbePage(),
        RoutesPage(),
        ToolboxPage(),
        SettingsPage(),
      ],
    );

    if (isDesktop) {
      return Scaffold(
        backgroundColor: t.canvas,
        body: Row(
          children: [
            _DesktopSidebar(
              width: _sidebarWidth,
              ctrl: ctrl,
              workspaceItems: _workspaceItems,
            ),
            Expanded(
              child: Column(
                children: [
                  _TopStatusBar(ctrl: ctrl, isDesktop: true, width: width - _sidebarWidth),
                  Expanded(child: body),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final bottomIdx = ctrl.activeTab == MainTab.settings ? 0 : _indexFor(ctrl.activeTab);
    return Scaffold(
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
            Expanded(child: body),
          ],
        ),
      ),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: t.surface,
          border: Border(top: BorderSide(color: t.border)),
        ),
        child: NavigationBar(
          height: 64,
          elevation: 0,
          backgroundColor: t.surface,
          indicatorColor: t.accentSoft,
          selectedIndex: bottomIdx,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          onDestinationSelected: (i) {
            final tab = _mobileNavItems[i].$1;
            if (tab == MainTab.toolbox && ctrl.activeTab == MainTab.toolbox) {
              ctrl.openToolboxCategory('all');
              return;
            }
            ctrl.selectTab(tab);
          },
          destinations: _mobileNavItems
              .map((it) => NavigationDestination(
                    icon: Icon(it.$3, size: 21, color: t.muted),
                    selectedIcon: Icon(it.$3, size: 21, color: t.accent),
                    label: it.$2,
                  ))
              .toList(),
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
      child: Material(
        color: active ? t.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          hoverColor: active ? t.accentSoft : t.surfaceHover,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(
              children: [
                Icon(icon, size: 18, color: active ? t.accent : t.muted),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: active ? t.accent : t.ink2,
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
          if (isDesktop)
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
            )
          else
            Expanded(
              child: Row(
                children: [
                  const NpBrandMark(size: 28),
                  const SizedBox(width: 10),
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
              tooltip: '设置',
              active: ctrl.activeTab == MainTab.settings,
              showDot: ctrl.privacyMode || ctrl.offlineMode,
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
    return Row(
      children: [
        InkWell(
          onTap: () => ctrl.openToolboxCategory('all'),
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Text('工具箱', style: TextStyle(fontSize: 13, color: t.muted)),
          ),
        ),
        Icon(Icons.chevron_right_rounded, size: 16, color: t.muted),
        InkWell(
          onTap: () => ctrl.openToolboxCategory(tool.category),
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Text(tool.categoryLabel, style: TextStyle(fontSize: 13, color: t.muted)),
          ),
        ),
        Icon(Icons.chevron_right_rounded, size: 16, color: t.muted),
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
  }
}

class _SearchTrigger extends StatelessWidget {
  const _SearchTrigger({required this.width, required this.onTap});
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: width,
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: t.surface2,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: t.border),
        ),
        child: Row(
          children: [
            Icon(Icons.search_rounded, size: 16, color: t.muted),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '搜索工具、IP 或域名...',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, color: t.muted),
              ),
            ),
            const SizedBox(width: 6),
            Text(PlatformInfo.shortcutHint, style: monoText(context, size: 11, color: t.muted)),
          ],
        ),
      ),
    );
  }
}

class _TopIconBtn extends StatelessWidget {
  const _TopIconBtn({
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
      child: Material(
        color: active ? t.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          hoverColor: active ? t.accentSoft : t.surfaceHover,
          child: SizedBox(
            width: 34,
            height: 34,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(icon, size: 18, color: active ? t.accent : t.ink2),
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
      ),
    );
  }
}

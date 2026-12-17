import 'package:material_ui/material_ui.dart';

import '../../core/models/network_models.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_tokens.dart';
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

  static const _navItems = <(MainTab tab, String label, String shortLabel, IconData icon)>[
    (MainTab.overview, '概览与 IPv6', '概览', Icons.dashboard_rounded),
    (MainTab.lan, '局域网扫描', '局域网', Icons.radar_rounded),
    (MainTab.probe, 'Ping / TCPing', '诊断', Icons.show_chart_rounded),
    (MainTab.routes, '本机与路由', '路由', Icons.alt_route_rounded),
    (MainTab.toolbox, '工具箱', '工具箱', Icons.grid_view_rounded),
  ];

  int _indexFor(MainTab tab) => switch (tab) {
        MainTab.overview => 0,
        MainTab.lan => 1,
        MainTab.probe => 2,
        MainTab.routes => 3,
        MainTab.toolbox => 4,
        MainTab.settings => 5,
      };

  String _titleFor(MainTab tab) => switch (tab) {
        MainTab.overview => '概览与 IPv6',
        MainTab.lan => '局域网扫描',
        MainTab.probe => 'Ping / TCPing',
        MainTab.routes => '本机与路由',
        MainTab.toolbox => '工具箱',
        MainTab.settings => '设置',
      };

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
            _DesktopSidebar(ctrl: ctrl, items: _navItems),
            Expanded(
              child: Column(
                children: [
                  _TopStatusBar(ctrl: ctrl, isDesktop: true, width: width - 228),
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
              mobileTitle: _titleFor(ctrl.activeTab),
            ),
            Expanded(child: body),
          ],
        ),
      ),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: t.canvas,
          border: Border(top: BorderSide(color: t.border)),
        ),
        child: NavigationBar(
          height: 62,
          elevation: 0,
          backgroundColor: t.canvas,
          indicatorColor: t.accentSoft,
          selectedIndex: bottomIdx,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          onDestinationSelected: (i) {
            final tab = _navItems[i].$1;
            if (tab == MainTab.toolbox && ctrl.activeTab == MainTab.toolbox) {
              ctrl.closeActiveTool();
            }
            ctrl.selectTab(tab);
          },
          destinations: _navItems
              .map((it) => NavigationDestination(
                    icon: Icon(it.$4, size: 21, color: t.muted),
                    selectedIcon: Icon(it.$4, size: 21, color: t.accent),
                    label: it.$3,
                  ))
              .toList(),
        ),
      ),
    );
  }
}

class _DesktopSidebar extends StatelessWidget {
  const _DesktopSidebar({required this.ctrl, required this.items});
  final AppController ctrl;
  final List<(MainTab, String, String, IconData)> items;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Container(
      width: 228,
      decoration: BoxDecoration(
        color: t.sidebar,
        border: Border(right: BorderSide(color: t.border)),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 18),
            child: Row(
              children: [
                const NpBrandMark(size: 36),
                const SizedBox(width: 10),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('NetPulse', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: t.ink, letterSpacing: -0.2)),
                    Text('跨平台网络工具', style: TextStyle(fontSize: 12, color: t.muted)),
                  ],
                ),
              ],
            ),
          ),
          ...items.map((it) {
            final active = ctrl.activeTab == it.$1;
            Widget? trailing;
            if (it.$1 == MainTab.overview) {
              final (_, fg, _) = toneColors(t, toneForStep(ctrl.ipv6TopStatus));
              trailing = Container(width: 8, height: 8, decoration: BoxDecoration(color: fg, shape: BoxShape.circle));
            } else if (it.$1 == MainTab.lan && ctrl.lanDeviceCount > 0) {
              trailing = NpPill('${ctrl.lanDeviceCount}', mono: true, rounded: false);
            } else if (it.$1 == MainTab.probe && ctrl.probeRunning) {
              trailing = const NpPill('实时', tone: NpTone.ok, rounded: false);
            } else if (it.$1 == MainTab.routes && PlatformInfo.isIOS) {
              trailing = const NpPill('受限', tone: NpTone.warn, rounded: false);
            }
            return Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Material(
                color: active ? t.accentSoft : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  hoverColor: active ? t.accentSoft : t.surfaceHover,
                  onTap: () {
                    if (it.$1 == MainTab.toolbox && active) ctrl.closeActiveTool();
                    ctrl.selectTab(it.$1);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    child: Row(
                      children: [
                        Icon(it.$4, size: 18, color: active ? t.accent : t.ink2),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            it.$2,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                              color: active ? t.accent : t.ink2,
                            ),
                          ),
                        ),
                        ?trailing,
                      ],
                    ),
                  ),
                ),
              ),
            );
          }),
          const SizedBox(height: 12),
          Divider(color: t.border),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Text('快捷探测', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: t.muted)),
          ),
          const SizedBox(height: 6),
          if (ctrl.primaryGateway != null)
            _QuickTargetRow(
              label: '主路由网关',
              tag: ctrl.primaryGateway!,
              onTap: () => ctrl.jumpToProbe(ProbeMode.ping, ctrl.primaryGateway!),
            ),
          _QuickTargetRow(
            label: '阿里 DNS',
            tag: '223.5.5.5',
            onTap: () => ctrl.jumpToProbe(ProbeMode.ping, '223.5.5.5'),
          ),
          _QuickTargetRow(
            label: 'github.com:443',
            tag: 'TCP',
            onTap: () => ctrl.jumpToProbe(ProbeMode.tcping, 'github.com', port: 443),
          ),
          const Spacer(),
          Material(
            color: ctrl.activeTab == MainTab.settings ? t.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => ctrl.selectTab(MainTab.settings),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                child: Row(
                  children: [
                    Icon(Icons.settings_outlined, size: 17, color: ctrl.activeTab == MainTab.settings ? t.accent : t.ink2),
                    const SizedBox(width: 10),
                    Text('设置', style: TextStyle(fontSize: 13, color: ctrl.activeTab == MainTab.settings ? t.accent : t.ink2)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          NpCard(
            soft: true,
            radius: 12,
            padding: const EdgeInsets.all(11),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(PlatformInfo.label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink)),
                    Text('v0.1', style: TextStyle(fontSize: 12, color: t.muted)),
                  ],
                ),
                const SizedBox(height: 2),
                Text(PlatformInfo.permissionSummary, style: TextStyle(fontSize: 12, color: t.muted)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickTargetRow extends StatelessWidget {
  const _QuickTargetRow({required this.label, required this.tag, required this.onTap});
  final String label;
  final String tag;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(child: Text(label, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: t.ink2))),
            const SizedBox(width: 6),
            Text(tag, style: monoText(context, size: 12, color: t.muted)),
          ],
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
    return Container(
      height: 54,
      padding: EdgeInsets.symmetric(horizontal: isDesktop ? 20 : 12),
      decoration: BoxDecoration(
        color: t.canvas,
        border: Border(bottom: BorderSide(color: t.border)),
      ),
      child: Row(
        children: [
          if (isDesktop)
            Expanded(
              child: Row(
                children: [
                  Container(width: 8, height: 8, decoration: BoxDecoration(color: t.ok, shape: BoxShape.circle)),
                  const SizedBox(width: 7),
                  Text(ctrl.primaryInterfaceName, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink)),
                  if (width >= 680 && ctrl.primaryIpv4 != null) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text('/', style: TextStyle(color: t.borderStrong)),
                    ),
                    NpCopyable(display: ctrl.primaryIpv4!),
                  ],
                  if (width >= 580) ...[
                    const SizedBox(width: 8),
                    NpPill(ctrl.ipv6TopBadge, tone: toneForStep(ctrl.ipv6TopStatus)),
                  ],
                  if (width >= 880 && ctrl.hasVpnTunnel) ...[
                    const SizedBox(width: 8),
                    const NpPill('VPN 隧道已连', tone: NpTone.violet),
                  ],
                ],
              ),
            )
          else
            Expanded(
              child: Row(
                children: [
                  const NpBrandMark(size: 28),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      mobileTitle ?? 'NetPulse',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink),
                    ),
                  ),
                ],
              ),
            ),
          if (isDesktop) ...[
            NpGhostButton(
              label: '搜索 ${PlatformInfo.shortcutHint}',
              icon: Icons.search_rounded,
              height: 32,
              onPressed: () => showCommandPalette(context, ctrl),
            ),
            const SizedBox(width: 6),
          ] else
            _TopIconBtn(
              icon: Icons.search_rounded,
              tooltip: '快捷搜索',
              onTap: () => showCommandPalette(context, ctrl),
            ),
          if (isDesktop)
            NpGhostButton(
              label: ctrl.privacyMode ? '已脱敏' : '脱敏',
              icon: ctrl.privacyMode ? Icons.visibility_off_outlined : Icons.visibility_outlined,
              height: 32,
              active: ctrl.privacyMode,
              onPressed: () {
                ctrl.setPrivacyMode(!ctrl.privacyMode);
                showNotice(context, ctrl.privacyMode ? '已开启隐私脱敏' : '已关闭隐私脱敏');
              },
            )
          else ...[
            const SizedBox(width: 6),
            _TopIconBtn(
              icon: ctrl.privacyMode ? Icons.visibility_off_outlined : Icons.visibility_outlined,
              tooltip: '隐私脱敏模式',
              active: ctrl.privacyMode,
              onTap: () {
                ctrl.setPrivacyMode(!ctrl.privacyMode);
                showNotice(context, ctrl.privacyMode ? '已开启隐私脱敏' : '已关闭隐私脱敏');
              },
            ),
          ],
          const SizedBox(width: 6),
          _TopIconBtn(
            icon: Icons.refresh_rounded,
            tooltip: '刷新网络状态',
            onTap: () {
              ctrl.triggerGlobalRefresh();
              showNotice(context, '已刷新网络状态');
            },
          ),
          const SizedBox(width: 6),
          _TopIconBtn(
            icon: isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            tooltip: '切换浅色 / 深色主题',
            onTap: () => ctrl.toggleLightDark(context),
          ),
          if (!isDesktop) ...[
            const SizedBox(width: 6),
            _TopIconBtn(
              icon: Icons.settings_outlined,
              tooltip: '设置',
              onTap: () => ctrl.selectTab(MainTab.settings),
            ),
          ],
        ],
      ),
    );
  }
}

class _TopIconBtn extends StatelessWidget {
  const _TopIconBtn({required this.icon, required this.tooltip, required this.onTap, this.active = false});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: active ? t.accentSoft : t.surface2,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: active ? t.accentBorder : t.border),
          ),
          child: Icon(icon, size: 16, color: active ? t.accent : t.ink),
        ),
      ),
    );
  }
}

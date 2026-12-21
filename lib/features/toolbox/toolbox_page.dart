import 'package:material_ui/material_ui.dart';

import '../../core/data/tool_registry.dart';
import '../../core/models/network_models.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/np_components.dart';
import 'tools/address_convert_page.dart';
import 'tools/api_debug_page.dart';
import 'tools/assets_page.dart';
import 'tools/bandwidth_calc_page.dart';
import 'tools/bench_page.dart';
import 'tools/capture_page.dart';
import 'tools/codec_page.dart';
import 'tools/config_diff_page.dart';
import 'tools/config_lint_page.dart';
import 'tools/dns_page.dart';
import 'tools/file_server_page.dart';
import 'tools/http_diag_page.dart';
import 'tools/icp_page.dart';
import 'tools/ip_geo_page.dart';
import 'tools/ip_matrix_page.dart';
import 'tools/monitor_page.dart';
import 'tools/ops_calc_page.dart';
import 'tools/optical_page.dart';
import 'tools/pmtud_page.dart';
import 'tools/port_scan_page.dart';
import 'tools/proxy_test_page.dart';
import 'tools/reference_page.dart';
import 'tools/regex_page.dart';
import 'tools/service_discovery_page.dart';
import 'tools/site_check_page.dart';
import 'tools/snapshots_page.dart';
import 'tools/snmp_page.dart';
import 'tools/socket_debug_page.dart';
import 'tools/speedtest_page.dart';
import 'tools/ssl_page.dart';
import 'tools/subnet_calc_page.dart';
import 'tools/syslog_page.dart';
import 'tools/terminal_page.dart';
import 'tools/twamp_page.dart';
import 'tools/vendor_cli_page.dart';
import 'tools/whois_page.dart';
import 'tools/wifi_info_page.dart';
import 'tools/wol_page.dart';

class ToolboxPage extends StatefulWidget {
  const ToolboxPage({super.key});

  @override
  State<ToolboxPage> createState() => _ToolboxPageState();
}

class _ToolboxPageState extends State<ToolboxPage> {
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Widget _buildActiveTool(String id) {
    return switch (id) {
      ToolIds.subnet => const SubnetCalcPage(),
      ToolIds.converter => const AddressConvertPage(),
      ToolIds.reference => const ReferencePage(),
      ToolIds.wol => const WolPage(),
      ToolIds.icp => const IcpPage(),
      ToolIds.dns => const DnsPage(),
      ToolIds.ssl => const SslPage(),
      ToolIds.whois => const WhoisPage(),
      ToolIds.httpDiag => const HttpDiagPage(),
      ToolIds.ipGeo => const IpGeoPage(),
      ToolIds.portScan => const PortScanPage(),
      ToolIds.proxyTest => const ProxyTestPage(),
      ToolIds.serviceDiscovery => const ServiceDiscoveryPage(),
      ToolIds.bandwidthCalc => const BandwidthCalcPage(),
      ToolIds.speedtest => const SpeedtestPage(),
      ToolIds.bench => const BenchPage(),
      ToolIds.socketDebug => const SocketDebugPage(),
      ToolIds.monitor => const MonitorPage(),
      ToolIds.codec => const CodecPage(),
      ToolIds.wifiInfo => const WifiInfoPage(),
      ToolIds.siteCheck => const SiteCheckPage(),
      ToolIds.apiDebug => const ApiDebugPage(),
      ToolIds.capture => const CapturePage(),
      ToolIds.regex => const RegexPage(),
      ToolIds.pmtud => const PmtudPage(),
      ToolIds.configDiff => const ConfigDiffPage(),
      ToolIds.configLint => const ConfigLintPage(),
      ToolIds.vendorCli => const VendorCliPage(),
      ToolIds.opsCalc => const OpsCalcPage(),
      ToolIds.optical => const OpticalPage(),
      ToolIds.snmp => const SnmpPage(),
      ToolIds.syslog => const SyslogPage(),
      ToolIds.ipMatrix => const IpMatrixPage(),
      ToolIds.twamp => const TwampPage(),
      ToolIds.terminal => const TerminalPage(),
      ToolIds.fileServer => const FileServerPage(),
      ToolIds.assets => const AssetsPage(),
      ToolIds.snapshots => const SnapshotsPage(),
      _ => const SubnetCalcPage(),
    };
  }

  Widget? _moduleCrossLink(AppController ctrl, String moduleId) {
    if (moduleId == ToolModuleIds.perf) {
      return NpGhostButton(
        label: '前往连通性诊断',
        icon: Icons.show_chart_rounded,
        height: 30,
        pill: true,
        onPressed: () => ctrl.selectTab(MainTab.probe),
      );
    }
    if (moduleId == ToolModuleIds.lan) {
      return NpGhostButton(
        label: '前往局域网扫描',
        icon: Icons.radar_rounded,
        height: 30,
        pill: true,
        onPressed: () => ctrl.selectTab(MainTab.lan),
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);

    if (ctrl.activeToolId != null) {
      if (ctrl.activeToolId == ToolIds.terminal) {
        return SizedBox.expand(child: _buildActiveTool(ctrl.activeToolId!));
      }
      return Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1180),
          child: _buildActiveTool(ctrl.activeToolId!),
        ),
      );
    }

    final category = ctrl.selectedToolCategory;
    final activeModule = findToolModule(category);
    final q = _searchCtrl.text.trim().toLowerCase();
    final favTools = kAllTools.where((tool) => ctrl.isFavoriteTool(tool.id)).toList();

    final searchMatches = q.isEmpty
        ? const <ToolMeta>[]
        : kAllTools.where((tool) {
            final hay =
                '${tool.title} ${tool.shortTitle} ${tool.subtitle} ${tool.categoryLabel} ${tool.keywords.join(" ")}'
                    .toLowerCase();
            return hay.contains(q);
          }).toList();

    return LayoutBuilder(
      builder: (context, c) {
        final isDesktop = c.maxWidth >= 700;
        final isMobile = c.maxWidth < 560;
        final mode = ctrl.toolboxViewFor(isDesktop: isDesktop);

        final searchField = TextField(
          controller: _searchCtrl,
          onChanged: (_) => setState(() {}),
          style: TextStyle(fontSize: 13, color: t.ink),
          decoration: InputDecoration(
            hintText: '搜索工具（如 编码 / 正则 / API / 抓包）',
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            suffixIcon: _searchCtrl.text.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close_rounded, size: 16),
                    onPressed: () {
                      _searchCtrl.clear();
                      setState(() {});
                    },
                  ),
          ),
        );

        final viewToggle = _ViewModeToggle(
          value: mode,
          onChanged: (m) => ctrl.setToolboxView(isDesktop: isDesktop, mode: m),
        );

        final header = switch (category) {
          'fav' => NpPageHeader(
              title: '已收藏工具',
              subtitle: '共 ${favTools.length} 个收藏，前 4 个会同步置顶在概览页',
            ),
          _ when activeModule != null => NpPageHeader(
              eyebrow: '工具箱 · 功能模块',
              title: activeModule.title,
              subtitle: activeModule.subtitle,
              trailing: _moduleCrossLink(ctrl, activeModule.id),
            ),
          _ => isMobile
              ? null
              : NpPageHeader(
                  title: '工具箱',
                  subtitle: '按 ${kToolModules.length} 大模块整理，共 ${kAllTools.length} 个工具；长按宫格或点星标可收藏',
                ),
        };

        return ListView(
          padding: isMobile
              ? const EdgeInsets.fromLTRB(14, 14, 14, 24)
              : npPagePadding(c.maxWidth, maxContentWidth: 1120),
          children: [
            if (header != null) ...[
              header,
              const SizedBox(height: 16),
            ],

            // Search bar + View mode switcher
            if (!isMobile)
              Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 380),
                        child: searchField,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  viewToggle,
                ],
              )
            else ...[
              searchField,
              const SizedBox(height: 10),
              Align(alignment: Alignment.centerLeft, child: viewToggle),
            ],
            const SizedBox(height: 12),

            // Single-line scrollable category chips
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  NpFilterChip(
                    label: '全部',
                    count: kAllTools.length,
                    selected: category == 'all' && q.isEmpty,
                    onTap: () {
                      _searchCtrl.clear();
                      ctrl.setToolCategory('all');
                      setState(() {});
                    },
                  ),
                  const SizedBox(width: 8),
                  NpFilterChip(
                    label: '收藏',
                    count: favTools.length,
                    selected: category == 'fav' && q.isEmpty,
                    onTap: () {
                      _searchCtrl.clear();
                      ctrl.setToolCategory('fav');
                      setState(() {});
                    },
                  ),
                  for (final mod in kToolModules) ...[
                    const SizedBox(width: 8),
                    NpFilterChip(
                      label: isMobile ? mod.shortTitle : mod.title,
                      count: isMobile ? null : toolsInModule(mod.id).length,
                      selected: category == mod.id && q.isEmpty,
                      onTap: () {
                        _searchCtrl.clear();
                        ctrl.setToolCategory(mod.id);
                        setState(() {});
                      },
                    ),
                  ],
                ],
              ),
            ),
            SizedBox(height: isMobile ? 16 : 22),

            // Content
            if (q.isNotEmpty) ...[
              _ToolGroup(
                title: '搜索结果',
                tools: searchMatches,
                mode: mode,
                isMobile: isMobile,
                maxWidth: c.maxWidth,
                emptyMessage: '没有匹配「${_searchCtrl.text.trim()}」的工具',
              ),
            ] else if (category == 'fav') ...[
              if (favTools.isEmpty)
                NpCard(
                  child: NpEmptyState(
                    icon: Icons.star_outline_rounded,
                    message: '还没有收藏工具，点击星标或长按宫格图标即可收藏',
                    action: NpGhostButton(
                      label: '浏览全部工具',
                      pill: true,
                      onPressed: () => ctrl.setToolCategory('all'),
                    ),
                  ),
                )
              else
                _ToolGroup(
                  title: '常用收藏',
                  icon: Icons.star_rounded,
                  tone: NpTone.warn,
                  tools: favTools,
                  mode: mode,
                  isMobile: isMobile,
                  maxWidth: c.maxWidth,
                ),
            ] else if (activeModule != null) ...[
              _ToolGroup(
                title: activeModule.title,
                icon: activeModule.icon,
                tone: activeModule.tone,
                tools: toolsInModule(activeModule.id),
                mode: mode,
                isMobile: isMobile,
                maxWidth: c.maxWidth,
                showHeader: false,
              ),
            ] else ...[
              if (favTools.isNotEmpty) ...[
                _ToolGroup(
                  title: '常用置顶',
                  icon: Icons.star_rounded,
                  tone: NpTone.warn,
                  tools: favTools,
                  mode: mode,
                  isMobile: isMobile,
                  maxWidth: c.maxWidth,
                ),
                SizedBox(height: isMobile ? 18 : 24),
              ],
              for (var i = 0; i < kToolModules.length; i++) ...[
                _ToolGroup(
                  title: kToolModules[i].title,
                  icon: kToolModules[i].icon,
                  tone: kToolModules[i].tone,
                  tools: toolsInModule(kToolModules[i].id),
                  mode: mode,
                  isMobile: isMobile,
                  maxWidth: c.maxWidth,
                  trailing: isMobile ? null : _moduleCrossLink(ctrl, kToolModules[i].id),
                ),
                if (i < kToolModules.length - 1) SizedBox(height: isMobile ? 18 : 24),
              ],
            ],
          ],
        );
      },
    );
  }
}

class _ViewModeToggle extends StatelessWidget {
  const _ViewModeToggle({required this.value, required this.onChanged});

  final ToolboxViewMode value;
  final ValueChanged<ToolboxViewMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const items = <(ToolboxViewMode, IconData, String)>[
      (ToolboxViewMode.grid, Icons.grid_view_rounded, '宫格'),
      (ToolboxViewMode.list, Icons.view_list_rounded, '列表'),
      (ToolboxViewMode.card, Icons.view_agenda_outlined, '卡片'),
    ];
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: isDark ? t.surface2 : t.surfaceHover,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: t.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: items.map((it) {
          final active = it.$1 == value;
          return GestureDetector(
            onTap: () => onChanged(it.$1),
            behavior: HitTestBehavior.opaque,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              decoration: BoxDecoration(
                color: active ? t.surface : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
                border: active && isDark ? Border.all(color: t.borderStrong) : null,
                boxShadow: active && !isDark
                    ? const [BoxShadow(color: Color(0x100F172A), blurRadius: 3, offset: Offset(0, 1))]
                    : null,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(it.$2, size: 14, color: active ? t.ink : t.muted),
                  const SizedBox(width: 4),
                  Text(
                    it.$3,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: active ? t.ink : t.muted,
                    ),
                  ),
                ],
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

class _ToolGroup extends StatelessWidget {
  const _ToolGroup({
    required this.title,
    required this.tools,
    required this.mode,
    required this.isMobile,
    required this.maxWidth,
    this.icon,
    this.tone = NpTone.accent,
    this.trailing,
    this.showHeader = true,
    this.emptyMessage,
  });

  final String title;
  final List<ToolMeta> tools;
  final ToolboxViewMode mode;
  final bool isMobile;
  final double maxWidth;
  final IconData? icon;
  final NpTone tone;
  final Widget? trailing;
  final bool showHeader;
  final String? emptyMessage;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final (_, fg, _) = toneColors(t, tone);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showHeader) ...[
          Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 15, color: fg),
                const SizedBox(width: 6),
              ],
              Text(
                title,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: t.ink,
                ),
              ),
              const SizedBox(width: 6),
              Text('${tools.length}', style: monoText(context, size: 12, color: t.muted)),
              const Spacer(),
              ?trailing,
            ],
          ),
          const SizedBox(height: 10),
        ],
        if (tools.isEmpty)
          NpCard(child: NpEmptyState(message: emptyMessage ?? '暂无工具'))
        else
          switch (mode) {
            ToolboxViewMode.grid => _buildGrid(context),
            ToolboxViewMode.list => _buildList(context),
            ToolboxViewMode.card => _buildCards(context),
          },
      ],
    );
  }

  Widget _buildGrid(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final cols = isMobile ? 4 : (maxWidth >= 980 ? 6 : (maxWidth >= 720 ? 5 : 4));
    final iconSize = isMobile ? 40.0 : 42.0;

    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: cols,
        crossAxisSpacing: isMobile ? 8 : 10,
        mainAxisSpacing: isMobile ? 8 : 10,
        mainAxisExtent: isMobile ? 84 : 88,
      ),
      itemCount: tools.length,
      itemBuilder: (_, i) {
        final tool = tools[i];
        final showDot = ctrl.hasUnseenToolBadge(tool);
        return Tooltip(
          message: '${tool.title} · ${tool.subtitle}',
          child: NpInteractive(
            pressScale: 0.96,
            hoverLiftY: -1.5,
            builder: (_, hovered, pressed) => Material(
              color: pressed ? t.surface2 : t.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(isMobile ? 12 : 13),
                side: BorderSide(color: hovered ? t.accentBorder : t.border),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => ctrl.openTool(tool.id),
                onLongPress: () {
                  ctrl.toggleFavoriteTool(tool.id);
                  showNotice(
                    context,
                    ctrl.isFavoriteTool(tool.id) ? '已收藏「${tool.shortTitle}」' : '已取消收藏「${tool.shortTitle}」',
                  );
                },
                hoverColor: Colors.transparent,
                splashColor: t.accent.withValues(alpha: 0.08),
                child: Stack(
                  children: [
                    Center(
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: isMobile ? 4 : 8),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            NpSquircleIcon(icon: tool.icon, tone: tool.tone, size: iconSize),
                            const SizedBox(height: 6),
                            Text(
                              tool.shortTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: t.ink,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (showDot)
                      Positioned(
                        top: 7,
                        right: 7,
                        child: _UpdateDot(key: Key('tool_dot_${tool.id}'), outlined: true),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildList(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    return NpCard(
      padding: EdgeInsets.zero,
      radius: 14,
      child: Column(
        children: [
          for (var i = 0; i < tools.length; i++) ...[
            Builder(
              builder: (_) {
                final tool = tools[i];
                final fav = ctrl.isFavoriteTool(tool.id);
                return InkWell(
                  onTap: () => ctrl.openTool(tool.id),
                  hoverColor: t.surfaceHover.withValues(alpha: 0.6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: i < tools.length - 1
                        ? BoxDecoration(border: Border(bottom: BorderSide(color: t.border)))
                        : null,
                    child: Row(
                      children: [
                        NpSquircleIcon(icon: tool.icon, tone: tool.tone, size: 32),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      tool.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: t.ink,
                                      ),
                                    ),
                                  ),
                                  if (ctrl.hasUnseenToolBadge(tool)) ...[
                                    const SizedBox(width: 6),
                                    _UpdateDot(key: Key('tool_dot_${tool.id}')),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 1),
                              Text(
                                tool.subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: t.muted),
                              ),
                            ],
                          ),
                        ),
                        if (!isMobile) ...[
                          const SizedBox(width: 8),
                          Text(
                            tool.offline ? '离线' : '联网',
                            style: TextStyle(
                              fontSize: 12,
                              color: tool.offline ? t.ok : t.muted,
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        InkWell(
                          onTap: () => ctrl.toggleFavoriteTool(tool.id),
                          borderRadius: BorderRadius.circular(8),
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(
                              fav ? Icons.star_rounded : Icons.star_outline_rounded,
                              size: 16,
                              color: fav ? t.warn : t.muted.withValues(alpha: 0.45),
                            ),
                          ),
                        ),
                        Icon(Icons.chevron_right_rounded, size: 18, color: t.muted),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCards(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final cols = isMobile ? 2 : (maxWidth >= 960 ? 4 : (maxWidth >= 680 ? 3 : 2));
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: cols,
        crossAxisSpacing: isMobile ? 10 : 12,
        mainAxisSpacing: isMobile ? 10 : 12,
        mainAxisExtent: 68,
      ),
      itemCount: tools.length,
      itemBuilder: (_, i) {
        final tool = tools[i];
        final fav = ctrl.isFavoriteTool(tool.id);
        final showDot = ctrl.hasUnseenToolBadge(tool);
        return Stack(
          children: [
            Positioned.fill(
              child: NpCard(
                radius: 13,
                padding: EdgeInsets.symmetric(horizontal: isMobile ? 10 : 12, vertical: 10),
                onTap: () => ctrl.openTool(tool.id),
                child: Row(
                  children: [
                    NpSquircleIcon(icon: tool.icon, tone: tool.tone, size: 36),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isMobile ? tool.shortTitle : tool.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: t.ink,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            tool.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: t.muted),
                          ),
                        ],
                      ),
                    ),
                    if (!isMobile)
                      InkWell(
                        onTap: () => ctrl.toggleFavoriteTool(tool.id),
                        borderRadius: BorderRadius.circular(8),
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: Icon(
                            fav ? Icons.star_rounded : Icons.star_outline_rounded,
                            size: 16,
                            color: fav ? t.warn : t.muted.withValues(alpha: 0.4),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (showDot)
              Positioned(
                top: 7,
                right: 7,
                child: IgnorePointer(
                  child: _UpdateDot(key: Key('tool_dot_${tool.id}'), outlined: true),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Subtle, dismissible 7.5px update indicator dot (replaces permanent text pills).
class _UpdateDot extends StatelessWidget {
  const _UpdateDot({super.key, this.outlined = false});

  final bool outlined;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Semantics(
      label: '近期已升级',
      child: Tooltip(
        message: '近期已升级（点击进入后消除）',
        child: Container(
          width: outlined ? 9.5 : 7,
          height: outlined ? 9.5 : 7,
          decoration: BoxDecoration(
            color: t.accent,
            shape: BoxShape.circle,
            border: outlined ? Border.all(color: t.surface, width: 1.5) : null,
          ),
        ),
      ),
    );
  }
}

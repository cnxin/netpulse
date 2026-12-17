import 'package:material_ui/material_ui.dart';

import '../../core/data/tool_registry.dart';
import '../../core/models/network_models.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/widgets/np_components.dart';
import 'tools/address_convert_page.dart';
import 'tools/bandwidth_calc_page.dart';
import 'tools/codec_page.dart';
import 'tools/dns_page.dart';
import 'tools/http_diag_page.dart';
import 'tools/icp_page.dart';
import 'tools/ip_geo_page.dart';
import 'tools/monitor_page.dart';
import 'tools/port_scan_page.dart';
import 'tools/proxy_test_page.dart';
import 'tools/reference_page.dart';
import 'tools/service_discovery_page.dart';
import 'tools/site_check_page.dart';
import 'tools/socket_debug_page.dart';
import 'tools/speedtest_page.dart';
import 'tools/ssl_page.dart';
import 'tools/subnet_calc_page.dart';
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
      ToolIds.socketDebug => const SocketDebugPage(),
      ToolIds.monitor => const MonitorPage(),
      ToolIds.codec => const CodecPage(),
      ToolIds.wifiInfo => const WifiInfoPage(),
      ToolIds.siteCheck => const SiteCheckPage(),
      _ => const SubnetCalcPage(),
    };
  }

  Widget? _moduleCrossLink(AppController ctrl, String moduleId) {
    if (moduleId == ToolModuleIds.perf) {
      return NpGhostButton(
        label: '前往连通性诊断',
        icon: Icons.show_chart_rounded,
        pill: true,
        onPressed: () => ctrl.selectTab(MainTab.probe),
      );
    }
    if (moduleId == ToolModuleIds.lan) {
      return NpGhostButton(
        label: '前往局域网扫描',
        icon: Icons.radar_rounded,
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
      return Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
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
            final hay = '${tool.title} ${tool.subtitle} ${tool.categoryLabel} ${tool.keywords.join(" ")}'.toLowerCase();
            return hay.contains(q);
          }).toList();

    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 900;
        final medium = c.maxWidth >= 560;
        final cols = wide ? 3 : (medium ? 2 : 1);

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
          _ => NpPageHeader(
              title: '工具箱',
              subtitle: '按 ${kToolModules.length} 大功能模块分类整理，共 ${kAllTools.length} 个工具；点击星标可收藏置顶',
            ),
        };

        return ListView(
          padding: npPagePadding(c.maxWidth),
          children: [
            header,
            const SizedBox(height: 20),

            // Search bar
            Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: medium ? 420 : double.infinity),
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (_) => setState(() {}),
                  style: TextStyle(fontSize: 13, color: t.ink),
                  decoration: InputDecoration(
                    hintText: '搜索全部工具（如 测速、掩码、备案、DNS、JWT）...',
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
                ),
              ),
            ),
            const SizedBox(height: 14),

            // Clean single-line scrollable category filter chips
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
                    label: '已收藏',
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
                      label: mod.title,
                      count: toolsInModule(mod.id).length,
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
            const SizedBox(height: 28),

            // Content area
            if (q.isNotEmpty) ...[
              NpSectionHeader(title: '搜索结果', count: searchMatches.length),
              const SizedBox(height: 14),
              if (searchMatches.isEmpty)
                const NpCard(child: NpEmptyState(message: '没有匹配的工具，试试其他关键词'))
              else
                _ToolGrid(tools: searchMatches, cols: cols, showModuleTag: true),
            ] else if (category == 'fav') ...[
              if (favTools.isEmpty)
                NpCard(
                  child: NpEmptyState(
                    icon: Icons.star_outline_rounded,
                    message: '还没有收藏工具，点击任意工具卡片右上角星标即可收藏',
                    action: NpGhostButton(
                      label: '浏览全部工具',
                      pill: true,
                      onPressed: () => ctrl.setToolCategory('all'),
                    ),
                  ),
                )
              else
                _ToolGrid(tools: favTools, cols: cols, showModuleTag: true),
            ] else if (activeModule != null) ...[
              _ToolGrid(tools: toolsInModule(activeModule.id), cols: cols, showModuleTag: false),
            ] else ...[
              if (favTools.isNotEmpty) ...[
                NpSectionHeader(
                  title: '常用收藏',
                  subtitle: '前 4 个同步显示在概览页',
                  icon: Icons.star_rounded,
                  tone: NpTone.warn,
                  count: favTools.length,
                ),
                const SizedBox(height: 14),
                _ToolGrid(tools: favTools, cols: cols, showModuleTag: true),
                const SizedBox(height: 32),
              ],
              for (var i = 0; i < kToolModules.length; i++) ...[
                Builder(
                  builder: (context) {
                    final mod = kToolModules[i];
                    final modTools = toolsInModule(mod.id);
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        NpSectionHeader(
                          title: mod.title,
                          subtitle: mod.subtitle,
                          icon: mod.icon,
                          tone: mod.tone,
                          count: modTools.length,
                          trailing: _moduleCrossLink(ctrl, mod.id),
                        ),
                        const SizedBox(height: 14),
                        _ToolGrid(tools: modTools, cols: cols, showModuleTag: false),
                      ],
                    );
                  },
                ),
                if (i < kToolModules.length - 1) const SizedBox(height: 32),
              ],
            ],
          ],
        );
      },
    );
  }
}

class _ToolGrid extends StatelessWidget {
  const _ToolGrid({
    required this.tools,
    required this.cols,
    required this.showModuleTag,
  });

  final List<ToolMeta> tools;
  final int cols;
  final bool showModuleTag;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: cols,
        crossAxisSpacing: 16,
        mainAxisSpacing: 16,
        mainAxisExtent: showModuleTag ? 124 : 108,
      ),
      itemCount: tools.length,
      itemBuilder: (_, i) {
        final tool = tools[i];
        final fav = ctrl.isFavoriteTool(tool.id);
        return NpCard(
          radius: 16,
          padding: const EdgeInsets.all(18),
          onTap: () => ctrl.openTool(tool.id),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              NpSquircleIcon(icon: tool.icon, tone: tool.tone, size: 44),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Text(
                            tool.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: t.ink,
                              letterSpacing: -0.1,
                            ),
                          ),
                        ),
                        if (tool.offline) ...[
                          const SizedBox(width: 6),
                          Text(
                            '离线',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: t.ok,
                            ),
                          ),
                        ],
                        const SizedBox(width: 2),
                        InkWell(
                          onTap: () => ctrl.toggleFavoriteTool(tool.id),
                          borderRadius: BorderRadius.circular(8),
                          child: Padding(
                            padding: const EdgeInsets.all(3),
                            child: Icon(
                              fav ? Icons.star_rounded : Icons.star_outline_rounded,
                              size: 18,
                              color: fav ? t.warn : t.muted.withValues(alpha: 0.55),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      tool.subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: t.muted, height: 1.4),
                    ),
                    if (showModuleTag) ...[
                      const Spacer(),
                      Text(
                        tool.categoryLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: t.muted),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

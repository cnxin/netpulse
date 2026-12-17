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
  String _category = 'all';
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
      _ => const SubnetCalcPage(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);

    if (ctrl.activeToolId != null) {
      return _buildActiveTool(ctrl.activeToolId!);
    }

    final q = _searchCtrl.text.trim().toLowerCase();
    final tools = kBatch1Tools.where((tool) {
      if (_category == 'fav' && !ctrl.isFavoriteTool(tool.id)) return false;
      if (_category != 'all' && _category != 'fav' && tool.category != _category) {
        return false;
      }
      if (q.isNotEmpty) {
        final hay = '${tool.title} ${tool.subtitle} ${tool.keywords.join(" ")}'.toLowerCase();
        return hay.contains(q);
      }
      return true;
    }).toList();

    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 900;
        final medium = c.maxWidth >= 560;
        final cols = wide ? 3 : (medium ? 2 : 1);
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            const NpPageHeader(
              title: '工具箱',
              subtitle: '离线地址计算、域名与站长查询、局域网运维工具合集；点击星标可置顶到概览页',
            ),
            const SizedBox(height: 16),

            // UI Notes style filter bar
            Container(
              padding: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
              child: Flex(
                direction: medium ? Axis.horizontal : Axis.vertical,
                crossAxisAlignment: medium ? CrossAxisAlignment.center : CrossAxisAlignment.stretch,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final (k, lbl) in [
                        ('all', '全部'),
                        ('fav', '已收藏'),
                        ('calc', '离线计算'),
                        ('domain', '域名与站长'),
                        ('lan', '局域网运维'),
                      ])
                        NpFilterChip(
                          label: lbl,
                          selected: _category == k,
                          onTap: () => setState(() => _category = k),
                        ),
                      SizedBox(
                        width: medium ? 210 : double.infinity,
                        child: TextField(
                          controller: _searchCtrl,
                          onChanged: (_) => setState(() {}),
                          style: TextStyle(fontSize: 12, color: t.ink),
                          decoration: const InputDecoration(
                            hintText: '搜索工具（如 掩码 / 备案 / DNS）...',
                            prefixIcon: Icon(Icons.search_rounded, size: 16),
                            contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          ),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(width: medium ? 12 : 0, height: medium ? 0 : 8),
                  Text('共 ${tools.length} 个工具', style: TextStyle(fontSize: 12, color: t.muted)),
                ],
              ),
            ),
            const SizedBox(height: 16),

            if (tools.isEmpty)
              const NpCard(child: NpEmptyState(message: '没有匹配的工具'))
            else
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  crossAxisSpacing: 14,
                  mainAxisSpacing: 14,
                  mainAxisExtent: 128,
                ),
                itemCount: tools.length,
                itemBuilder: (_, i) {
                  final tool = tools[i];
                  final fav = ctrl.isFavoriteTool(tool.id);
                  return NpCard(
                    padding: const EdgeInsets.all(16),
                    onTap: () => ctrl.openTool(tool.id),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            NpSquircleIcon(icon: tool.icon, tone: tool.tone, size: 42),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(tool.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
                                  const SizedBox(height: 3),
                                  Text(tool.subtitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: t.muted, height: 1.35)),
                                ],
                              ),
                            ),
                            InkWell(
                              onTap: () => ctrl.toggleFavoriteTool(tool.id),
                              borderRadius: BorderRadius.circular(8),
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: Icon(
                                  fav ? Icons.star_rounded : Icons.star_outline_rounded,
                                  size: 18,
                                  color: fav ? t.warn : t.muted,
                                ),
                              ),
                            ),
                          ],
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            NpPill(tool.categoryLabel, rounded: false),
                            NpPill(tool.offline ? '离线' : '联网', tone: tool.offline ? NpTone.ok : NpTone.muted, rounded: false),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
          ],
        );
      },
    );
  }
}

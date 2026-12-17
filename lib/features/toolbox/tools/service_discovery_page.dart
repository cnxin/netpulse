import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/models/batch2_models.dart';
import '../../../core/models/network_models.dart';
import '../../../core/services/discovery_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/widgets/np_components.dart';

class ServiceDiscoveryPage extends StatefulWidget {
  const ServiceDiscoveryPage({super.key});

  @override
  State<ServiceDiscoveryPage> createState() => _ServiceDiscoveryPageState();
}

class _ServiceDiscoveryPageState extends State<ServiceDiscoveryPage> {
  String _filter = 'all'; // all | mDNS | SSDP
  bool _scanning = false;
  List<DiscoveredService> _services = const [];

  Future<void> _scan() async {
    setState(() {
      _scanning = true;
      _services = const [];
    });
    final list = await DiscoveryService.discover(
      onUpdate: (cur) {
        if (mounted) setState(() => _services = cur);
      },
    );
    if (!mounted) return;
    setState(() {
      _services = list;
      _scanning = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final visible = _services.where((s) => _filter == 'all' || s.protocol == _filter).toList();

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: 'mDNS / SSDP 服务发现',
              subtitle: '发现局域网内广播的 Bonjour 与 UPnP 服务（SSH、SMB、AirPlay、打印机、HTTP 管理页等）',
              onBack: ctrl.closeActiveTool,
              trailing: NpCtaButton(
                label: _scanning ? '发现中...' : '开始发现',
                icon: Icons.sensors_rounded,
                loading: _scanning,
                onPressed: _scan,
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: NpSegmented<String>(
                    value: _filter,
                    items: const [
                      ('all', '全部'),
                      ('mDNS', 'mDNS / Bonjour'),
                      ('SSDP', 'SSDP / UPnP'),
                    ],
                    onChanged: (v) => setState(() => _filter = v),
                  ),
                ),
                Text('共 ${visible.length} 项服务', style: TextStyle(fontSize: 12, color: t.muted)),
              ],
            ),
            const SizedBox(height: 12),
            NpCard(
              padding: EdgeInsets.zero,
              child: visible.isEmpty
                  ? NpEmptyState(
                      icon: Icons.sensors_rounded,
                      message: _scanning ? '正在监听 UDP 组播响应（约 2.5 秒）...' : '点击右上角「开始发现」扫描局域网广播服务',
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: visible.length,
                      separatorBuilder: (_, _) => Divider(color: t.border),
                      itemBuilder: (_, i) {
                        final s = visible[i];
                        final endpoint = s.ip != null ? (s.port != null ? '${s.ip}:${s.port}' : s.ip!) : (s.host ?? '—');
                        final isHttp = (s.detail?.startsWith('http') == true) || s.port == 80 || s.port == 443;
                        return ListTile(
                          leading: NpPill(
                            s.protocol,
                            mono: true,
                            rounded: false,
                            tone: s.protocol == 'mDNS' ? NpTone.ok : NpTone.accent,
                          ),
                          title: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('${s.serviceType} · $endpoint', maxLines: 1, overflow: TextOverflow.ellipsis, style: monoText(context, size: 12, color: t.muted)),
                              if (s.detail != null && s.detail!.isNotEmpty && s.detail != s.host)
                                Text(s.detail!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: t.muted)),
                            ],
                          ),
                          trailing: Wrap(
                            spacing: 6,
                            children: [
                              if (isHttp)
                                NpGhostButton(
                                  label: '打开',
                                  height: 28,
                                  onPressed: () {
                                    final url = s.detail?.startsWith('http') == true
                                        ? s.detail!
                                        : '${s.port == 443 ? "https" : "http"}://$endpoint';
                                    launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
                                  },
                                ),
                              if (s.ip != null && s.port != null)
                                NpGhostButton(
                                  label: 'TCPing',
                                  height: 28,
                                  onPressed: () => ctrl.jumpToProbe(ProbeMode.tcping, s.ip!, port: s.port),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

import 'package:material_ui/material_ui.dart';

import '../../core/models/batch2_models.dart';
import '../../core/services/system_info_service.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/widgets/np_components.dart';

class HostsProxyView extends StatefulWidget {
  const HostsProxyView({super.key});

  @override
  State<HostsProxyView> createState() => _HostsProxyViewState();
}

class _HostsProxyViewState extends State<HostsProxyView> {
  List<HostEntry> _hosts = const [];
  String? _hostsNote;
  SystemProxyInfo? _proxy;
  bool _loading = true;
  bool _showDisabled = false;
  final _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final res = await Future.wait([
      SystemInfoService.readHosts(),
      SystemInfoService.readSystemProxy(),
    ]);
    if (!mounted) return;
    final h = res[0] as ({List<HostEntry> entries, String? note});
    final p = res[1] as SystemProxyInfo;
    setState(() {
      _hosts = h.entries;
      _hostsNote = h.note;
      _proxy = p;
      _loading = false;
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final p = _proxy;
    final q = _searchCtrl.text.trim().toLowerCase();
    final visibleHosts = _hosts.where((e) {
      if (!_showDisabled && !e.enabled) return false;
      if (q.isEmpty) return true;
      return '${e.ip} ${e.hostnames.join(" ")} ${e.comment ?? ""}'.toLowerCase().contains(q);
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // System proxy card
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Text('系统代理配置', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink)),
                      const SizedBox(width: 8),
                      if (p != null && p.note == null)
                        NpPill(p.anyEnabled ? '已启用' : '未启用', tone: p.anyEnabled ? NpTone.violet : NpTone.muted),
                    ],
                  ),
                  NpGhostButton(label: '刷新', icon: Icons.refresh_rounded, height: 30, onPressed: _load),
                ],
              ),
              const SizedBox(height: 10),
              if (_loading)
                const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
              else if (p?.note != null)
                NpBanner(message: p!.note!, tone: NpTone.accent)
              else if (p != null) ...[
                NpKeyValueRow(label: 'HTTP 代理', value: p.httpEnabled ? (p.httpProxy ?? '已开启') : '未启用', copyValue: p.httpProxy, valueColor: p.httpEnabled ? t.ink : t.muted),
                NpKeyValueRow(label: 'HTTPS 代理', value: p.httpsEnabled ? (p.httpsProxy ?? '已开启') : '未启用', copyValue: p.httpsProxy, valueColor: p.httpsEnabled ? t.ink : t.muted),
                NpKeyValueRow(label: 'SOCKS 代理', value: p.socksEnabled ? (p.socksProxy ?? '已开启') : '未启用', copyValue: p.socksProxy, valueColor: p.socksEnabled ? t.ink : t.muted),
                NpKeyValueRow(label: 'PAC 自动脚本', value: p.pacEnabled ? (p.pacUrl ?? '已开启') : '未启用', copyValue: p.pacUrl, showDivider: false, valueColor: p.pacEnabled ? t.ink : t.muted),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Hosts section
        NpSectionHeader(
          title: '系统 Hosts（只读）',
          subtitle: SystemInfoService.hostsFilePath,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('含注释项', style: TextStyle(fontSize: 12, color: t.muted)),
              const SizedBox(width: 4),
              SizedBox(
                height: 24,
                child: Switch(value: _showDisabled, onChanged: (v) => setState(() => _showDisabled = v)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (_hostsNote != null)
          NpBanner(message: _hostsNote!, tone: NpTone.warn)
        else ...[
          TextField(
            controller: _searchCtrl,
            onChanged: (_) => setState(() {}),
            style: TextStyle(fontSize: 12, color: t.ink),
            decoration: const InputDecoration(
              hintText: '搜索 IP 或域名映射...',
              prefixIcon: Icon(Icons.search_rounded, size: 16),
            ),
          ),
          const SizedBox(height: 10),
          NpCard(
            padding: EdgeInsets.zero,
            child: visibleHosts.isEmpty
                ? const NpEmptyState(message: '无匹配的 Hosts 条目')
                : ListView.separated(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: visibleHosts.length,
                    separatorBuilder: (_, _) => Divider(color: t.border),
                    itemBuilder: (_, i) {
                      final h = visibleHosts[i];
                      return Opacity(
                        opacity: h.enabled ? 1.0 : 0.55,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                          child: Row(
                            children: [
                              SizedBox(width: 128, child: NpCopyable(display: h.ip)),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  h.hostnames.join('  '),
                                  style: monoText(context, size: 12, color: t.ink),
                                ),
                              ),
                              if (!h.enabled) const NpPill('已注释', rounded: false),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ],
    );
  }
}

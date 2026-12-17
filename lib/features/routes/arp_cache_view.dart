import 'package:material_ui/material_ui.dart';

import '../../core/models/batch2_models.dart';
import '../../core/models/batch3_models.dart';
import '../../core/services/system_info_service.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/system_parsers.dart';
import '../../core/widgets/np_components.dart';

class ArpCacheView extends StatefulWidget {
  const ArpCacheView({super.key});

  @override
  State<ArpCacheView> createState() => _ArpCacheViewState();
}

class _ArpCacheViewState extends State<ArpCacheView> {
  List<ArpEntry> _entries = const [];
  List<ArpAnomaly> _anomalies = const [];
  Map<String, String>? _baseline;
  String? _note;
  bool _loading = true;
  final _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final res = await SystemInfoService.readArpCache();
    final raw = await SystemInfoService.readRawArpOutput();
    if (!mounted) return;
    final gw = AppScope.of(context).primaryGateway;
    setState(() {
      _entries = res.entries;
      _note = res.note;
      _anomalies = raw.isEmpty
          ? const []
          : SystemParsers.detectArpAnomalies(raw, baselineIpToMac: _baseline, gatewayIp: gw);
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
    final ctrl = AppScope.of(context);
    final q = _searchCtrl.text.trim().toLowerCase();
    final visible = _entries.where((e) {
      if (q.isEmpty) return true;
      return '${e.ip} ${e.mac} ${e.vendor ?? ""} ${e.hostname ?? ""}'.toLowerCase().contains(q);
    }).toList();
    final flushCmd = SystemInfoService.dnsFlushCommand;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpBanner(
          title: 'DNS 缓存刷新参考命令',
          message: flushCmd,
          tone: NpTone.accent,
          icon: Icons.terminal_rounded,
          action: NpGhostButton(
            label: '复制',
            height: 30,
            onPressed: () => copyWithToast(context, flushCmd, label: '已复制 DNS 刷新命令'),
          ),
        ),
        const SizedBox(height: 12),
        if (_anomalies.isNotEmpty) ...[
          for (final a in _anomalies)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: NpBanner(
                title: a.title,
                message: a.detail,
                tone: a.severity == 'err' ? NpTone.err : NpTone.warn,
                icon: a.severity == 'err' ? Icons.gpp_maybe_outlined : Icons.info_outline_rounded,
              ),
            ),
        ],
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _searchCtrl,
                onChanged: (_) => setState(() {}),
                style: TextStyle(fontSize: 12, color: t.ink),
                decoration: const InputDecoration(
                  hintText: '搜索 IP / MAC / 厂商 / 主机名...',
                  prefixIcon: Icon(Icons.search_rounded, size: 16),
                ),
              ),
            ),
            const SizedBox(width: 8),
            NpGhostButton(
              label: _baseline == null ? '记录基线' : '更新基线',
              height: 36,
              onPressed: _entries.isEmpty
                  ? null
                  : () {
                      _baseline = {for (final e in _entries.where((x) => !x.isIpv6)) e.ip: e.mac};
                      _load();
                      showNotice(context, '已记录 ${_baseline!.length} 条 ARP 基线（网关 MAC 变化将告警）');
                    },
            ),
            const SizedBox(width: 6),
            NpGhostButton(label: '刷新', icon: Icons.refresh_rounded, onPressed: _load),
          ],
        ),
        const SizedBox(height: 10),
        if (_note != null && _entries.isEmpty)
          NpBanner(message: _note!, tone: NpTone.warn)
        else
          NpCard(
            padding: EdgeInsets.zero,
            child: _loading
                ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
                : visible.isEmpty
                    ? const NpEmptyState(message: '无匹配的 ARP / NDP 邻居记录')
                    : ListView.separated(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: visible.length,
                        separatorBuilder: (_, _) => Divider(color: t.border),
                        itemBuilder: (_, i) {
                          final e = visible[i];
                          return Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            child: Row(
                              children: [
                                NpPill(e.isIpv6 ? 'NDP' : 'ARP', mono: true, rounded: false, tone: e.isIpv6 ? NpTone.violet : NpTone.ok),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      NpCopyable(display: e.isIpv6 ? maskIpv6(e.ip, ctrl.privacyMode) : e.ip, rawToCopy: e.ip),
                                      if (e.hostname != null || e.vendor != null)
                                        Padding(
                                          padding: const EdgeInsets.only(left: 4),
                                          child: Text(
                                            [e.hostname, e.vendor].where((x) => x != null && x.isNotEmpty).join(' · '),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(fontSize: 12, color: t.muted),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                NpCopyable(
                                  display: maskMac(e.mac, ctrl.privacyMode),
                                  rawToCopy: e.mac,
                                  style: monoText(context, size: 12, color: t.ink2),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
          ),
      ],
    );
  }
}

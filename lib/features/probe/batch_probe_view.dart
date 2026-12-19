import 'package:material_ui/material_ui.dart';

import '../../core/models/batch2_models.dart';
import '../../core/models/network_models.dart';
import '../../core/services/probe_service.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/address_converter.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/platform_info.dart';
import '../../core/widgets/np_components.dart';

class BatchProbeView extends StatefulWidget {
  const BatchProbeView({super.key, required this.onJumpSingle});
  final void Function(ProbeMode mode, String host, int? port) onJumpSingle;

  @override
  State<BatchProbeView> createState() => _BatchProbeViewState();
}

class _BatchProbeViewState extends State<BatchProbeView> {
  final _targetsCtrl = TextEditingController(
    text: '223.5.5.5\n119.29.29.29\n114.114.114.114\n1.1.1.1\n8.8.8.8',
  );
  ProbeMode _mode = PlatformInfo.canPing ? ProbeMode.ping : ProbeMode.tcping;
  String _sort = 'rtt'; // rtt | fail | order
  bool _running = false;
  List<BatchProbeResult> _results = const [];

  @override
  void dispose() {
    _targetsCtrl.dispose();
    super.dispose();
  }

  List<String> _parseTargets() => _targetsCtrl.text
      .split(RegExp(r'[\r\n,，]+'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .take(100)
      .toList();

  Future<void> _run() async {
    final targets = _parseTargets();
    if (targets.isEmpty) {
      showNotice(context, '请至少输入一个目标地址');
      return;
    }
    setState(() {
      _running = true;
      _results = const [];
    });
    final out = <BatchProbeResult>[];
    for (var i = 0; i < targets.length; i += 8) {
      final chunk = targets.sublist(i, (i + 8).clamp(0, targets.length));
      final batch = await Future.wait(chunk.map((raw) async {
        final parsed = AddressConverter.parseHostPort(raw);
        final effectiveMode = parsed.port != null ? ProbeMode.tcping : _mode;
        final s = effectiveMode == ProbeMode.tcping
            ? await ProbeService.tcpingOnce(seq: 1, host: parsed.host, port: parsed.port ?? 443)
            : await ProbeService.pingOnce(seq: 1, host: parsed.host);
        return BatchProbeResult(
          target: raw,
          mode: effectiveMode,
          status: s.status,
          checkedAt: s.timestamp,
          resolvedIp: s.resolvedIp,
          rttMs: s.rttMs,
          dnsMs: s.dnsMs,
          message: s.message,
        );
      }));
      out.addAll(batch);
      if (mounted) setState(() => _results = List.of(out));
    }
    if (mounted) setState(() => _running = false);
  }

  Future<void> _saveGroupDialog(AppController ctrl) async {
    final targets = _parseTargets();
    if (targets.isEmpty) {
      showNotice(context, '目标列表为空，无法保存');
      return;
    }
    final nameCtrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('保存为拨测分组'),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: '输入分组名称，如：生产服务器'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          NpCtaButton(
            label: '保存',
            height: 36,
            onPressed: () {
              final name = nameCtrl.text.trim();
              if (name.isEmpty) return;
              ctrl.saveBatchGroup(BatchTargetGroup(
                id: DateTime.now().microsecondsSinceEpoch.toString(),
                name: name,
                mode: _mode,
                targets: targets,
              ));
              Navigator.pop(ctx);
              showNotice(context, '已保存分组「$name」');
            },
          ),
        ],
      ),
    );
    nameCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);

    final sorted = List<BatchProbeResult>.of(_results);
    if (_sort == 'rtt') {
      sorted.sort((a, b) {
        if (a.isUp != b.isUp) return a.isUp ? -1 : 1;
        return (a.rttMs ?? 1e9).compareTo(b.rttMs ?? 1e9);
      });
    } else if (_sort == 'fail') {
      sorted.sort((a, b) {
        if (a.isUp != b.isUp) return a.isUp ? 1 : -1;
        return (b.rttMs ?? 0).compareTo(a.rttMs ?? 0);
      });
    }

    final upCount = _results.where((r) => r.isUp).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Saved groups strip
        if (ctrl.batchGroups.isNotEmpty) ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                Text('分组：', style: TextStyle(fontSize: 12, color: t.muted)),
                for (final g in ctrl.batchGroups) ...[
                  NpFilterChip(
                    label: '${g.name} (${g.targets.length})',
                    selected: false,
                    onTap: () => setState(() {
                      _mode = g.mode;
                      _targetsCtrl.text = g.targets.join('\n');
                    }),
                  ),
                  const SizedBox(width: 6),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],

        NpCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  NpSegmented<ProbeMode>(
                    value: _mode,
                    items: const [
                      (ProbeMode.ping, '默认 Ping'),
                      (ProbeMode.tcping, '默认 TCPing'),
                    ],
                    onChanged: (v) => setState(() => _mode = v),
                  ),
                  Text('带 :端口 的行自动走 TCPing', style: TextStyle(fontSize: 12, color: t.muted)),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _targetsCtrl,
                maxLines: 5,
                style: monoText(context, size: 12),
                decoration: const InputDecoration(
                  hintText: '每行一个目标（最多 100 条），如：\n223.5.5.5\ngithub.com:443',
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  NpGhostButton(
                    label: '保存分组',
                    icon: Icons.bookmark_add_outlined,
                    height: 38,
                    onPressed: () => _saveGroupDialog(ctrl),
                  ),
                  NpCtaButton(
                    label: '开始批量拨测',
                    icon: Icons.play_arrow_rounded,
                    height: 38,
                    loading: _running,
                    onPressed: _run,
                  ),
                ],
              ),
            ],
          ),
        ),

        if (_results.isNotEmpty) ...[
          const SizedBox(height: 14),
          NpSectionHeader(
            title: '拨测结果',
            subtitle: '$upCount / ${_results.length} 可达',
            trailing: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                NpDropdown<String>(
                  value: _sort,
                  height: 32,
                  items: const [
                    ('rtt', '按延迟升序'),
                    ('fail', '失败优先'),
                    ('order', '原始顺序'),
                  ],
                  onChanged: (v) => setState(() => _sort = v),
                ),
                InkWell(
                  onTap: () {
                    final priv = ctrl.privacyMode;
                    final csv = [
                      '目标,模式,状态,解析IP,延迟ms,说明',
                      ...sorted.map((r) => [
                            maskIp(r.target, priv),
                            r.mode.name,
                            r.status.name,
                            r.resolvedIp == null ? '' : maskIp(r.resolvedIp!, priv),
                            r.rttMs?.toStringAsFixed(1) ?? '',
                            r.message ?? '',
                          ].map(csvEscape).join(',')),
                    ].join('\n');
                    copyWithToast(context, csv, label: priv ? '已复制脱敏批量拨测 CSV' : '已复制批量拨测 CSV');
                  },
                  child: Text('复制 CSV', style: TextStyle(fontSize: 12, color: t.accent, fontWeight: FontWeight.w500)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          NpCard(
            padding: EdgeInsets.zero,
            child: ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: sorted.length,
              separatorBuilder: (_, _) => Divider(color: t.border),
              itemBuilder: (_, i) {
                final r = sorted[i];
                final tone = r.status == ProbeStatus.ok
                    ? NpTone.ok
                    : (r.status == ProbeStatus.rst ? NpTone.warn : NpTone.err);
                final stLabel = switch (r.status) {
                  ProbeStatus.ok => '可达',
                  ProbeStatus.rst => 'RST',
                  ProbeStatus.timeout => '超时',
                  ProbeStatus.unreachable => '不可达',
                  ProbeStatus.error => '错误',
                };
                return InkWell(
                  onTap: () {
                    final p = AddressConverter.parseHostPort(r.target);
                    widget.onJumpSingle(r.mode, p.host, p.port);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(r.target, style: monoText(context, size: 13, weight: FontWeight.w600)),
                              Text(
                                r.message ?? (r.resolvedIp ?? r.mode.name.toUpperCase()),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: t.muted),
                              ),
                            ],
                          ),
                        ),
                        NpPill(r.mode == ProbeMode.tcping ? 'TCP' : 'ICMP', mono: true, rounded: false),
                        const SizedBox(width: 8),
                        SizedBox(
                          width: 72,
                          child: Text(
                            r.rttMs != null ? '${r.rttMs!.toStringAsFixed(1)} ms' : '—',
                            textAlign: TextAlign.right,
                            style: monoText(context, size: 12, weight: FontWeight.w600, color: r.isUp ? t.ok : t.muted),
                          ),
                        ),
                        const SizedBox(width: 8),
                        NpPill(stLabel, tone: tone, rounded: false),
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

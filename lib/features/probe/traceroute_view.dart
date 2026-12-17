import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/models/batch2_models.dart';
import '../../core/services/traceroute_service.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/platform_info.dart';
import '../../core/widgets/np_components.dart';

class TracerouteView extends StatefulWidget {
  const TracerouteView({super.key});

  @override
  State<TracerouteView> createState() => _TracerouteViewState();
}

class _TracerouteViewState extends State<TracerouteView> {
  final _hostCtrl = TextEditingController(text: '223.5.5.5');
  int _maxHops = 20;
  bool _ipv6 = false;
  bool _mtr = false;
  bool _lookupGeo = true;
  bool _running = false;
  bool _cancelled = false;
  int _round = 0;
  String? _note;
  List<TraceHop> _hops = const [];
  StreamSubscription? _sub;

  @override
  void dispose() {
    _cancelled = true;
    _sub?.cancel();
    _hostCtrl.dispose();
    super.dispose();
  }

  void _start(AppController ctrl) {
    if (_hostCtrl.text.trim().isEmpty) {
      showNotice(context, '请输入目标域名或 IP');
      return;
    }
    _cancelled = false;
    setState(() {
      _running = true;
      _round = 0;
      _note = null;
      _hops = const [];
    });
    _sub?.cancel();
    _sub = TracerouteService.trace(
      rawHost: _hostCtrl.text,
      maxHops: _maxHops,
      ipv6: _ipv6,
      continuous: _mtr,
      lookupGeo: _lookupGeo && !ctrl.offlineMode,
      isCancelled: () => _cancelled,
    ).listen((ev) {
      if (!mounted) return;
      setState(() {
        _hops = ev.hops;
        _round = ev.round;
        _running = ev.running;
        if (ev.note != null) _note = ev.note;
      });
    }, onDone: () {
      if (mounted) setState(() => _running = false);
    });
  }

  void _stop() {
    _cancelled = true;
    _sub?.cancel();
    setState(() => _running = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final maxAvg = _hops.map((h) => h.avgMs ?? 0.0).fold<double>(50.0, math.max);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (PlatformInfo.isIOS) ...[
          const NpBanner(
            message: 'iOS 沙盒暂不支持调用系统 traceroute，请在 Windows / macOS / Android 端使用。',
            tone: NpTone.warn,
          ),
          const SizedBox(height: 12),
        ],
        NpCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _hostCtrl,
                      style: monoText(context, size: 13),
                      onSubmitted: (_) => _start(ctrl),
                      decoration: const InputDecoration(hintText: '输入目标域名或 IP，如 223.5.5.5 / github.com'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  NpCtaButton(
                    label: _running ? '停止' : (_mtr ? '开始 MTR' : '开始追踪'),
                    icon: _running ? Icons.stop_rounded : Icons.route_rounded,
                    onPressed: _running ? _stop : () => _start(ctrl),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  NpDropdown<int>(
                    value: _maxHops,
                    height: 32,
                    items: const [(15, '最多 15 跳'), (20, '最多 20 跳'), (30, '最多 30 跳')],
                    onChanged: (v) => setState(() => _maxHops = v),
                  ),
                  NpDropdown<bool>(
                    value: _ipv6,
                    height: 32,
                    items: const [(false, 'IPv4'), (true, 'IPv6')],
                    onChanged: (v) => setState(() => _ipv6 = v),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(height: 24, child: Switch(value: _mtr, onChanged: (v) => setState(() => _mtr = v))),
                      Text('MTR 持续刷新', style: TextStyle(fontSize: 12, color: t.ink2)),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        height: 24,
                        child: Switch(
                          value: _lookupGeo && !ctrl.offlineMode,
                          onChanged: ctrl.offlineMode ? null : (v) => setState(() => _lookupGeo = v),
                        ),
                      ),
                      Text('节点归属地', style: TextStyle(fontSize: 12, color: ctrl.offlineMode ? t.muted : t.ink2)),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
        if (_note != null) ...[
          const SizedBox(height: 12),
          NpBanner(message: _note!, tone: NpTone.warn),
        ],
        const SizedBox(height: 14),
        NpSectionHeader(
          title: _mtr ? 'MTR 逐跳统计' : '路由追踪路径',
          subtitle: _round > 0 ? '第 $_round 轮 · 共 ${_hops.length} 跳' : '等待开始',
          trailing: _running
              ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: t.accent))
              : (_hops.isNotEmpty
                  ? InkWell(
                      onTap: () {
                        final text = _hops
                            .map((h) => '${h.hop}\t${h.ip ?? "*"}\tloss=${h.lossPercent.toStringAsFixed(0)}%\tavg=${h.avgMs?.toStringAsFixed(1) ?? "-"}ms\t${h.geo ?? ""} ${h.asn ?? ""}')
                            .join('\n');
                        copyWithToast(context, text, label: '已复制路由追踪结果');
                      },
                      child: Text('复制结果', style: TextStyle(fontSize: 12, color: t.accent)),
                    )
                  : null),
        ),
        const SizedBox(height: 10),
        NpCard(
          padding: EdgeInsets.zero,
          child: _hops.isEmpty
              ? NpEmptyState(
                  icon: Icons.route_rounded,
                  message: _running ? '正在探测第 1 跳...' : '点击「开始追踪」查看逐跳节点、延迟与丢包',
                )
              : ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: _hops.length,
                  separatorBuilder: (_, _) => Divider(color: t.border),
                  itemBuilder: (_, i) {
                    final h = _hops[i];
                    final avg = h.avgMs;
                    final ratio = avg == null ? 0.0 : (avg / maxAvg).clamp(0.04, 1.0);
                    final lossTone = h.lossPercent >= 50
                        ? NpTone.err
                        : (h.lossPercent > 0 ? NpTone.warn : NpTone.ok);
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 30,
                            child: Text('${h.hop}', style: monoText(context, size: 12, weight: FontWeight.w700, color: t.muted)),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (h.isTimeout)
                                  Text('*  (请求超时 / 节点禁回 ICMP)', style: monoText(context, size: 12, color: t.muted))
                                else
                                  NpCopyable(display: h.ip!),
                                if (h.geo != null || h.asn != null)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 4),
                                    child: Text(
                                      [h.geo, h.asn].where((e) => e != null && e.isNotEmpty).join(' · '),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 12, color: t.muted),
                                    ),
                                  ),
                                if (avg != null) ...[
                                  const SizedBox(height: 5),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(999),
                                    child: LinearProgressIndicator(
                                      value: ratio,
                                      minHeight: 4,
                                      backgroundColor: t.surface2,
                                      color: avg > 150 ? t.err : (avg > 80 ? t.warn : t.chart1),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                avg != null ? '${avg.toStringAsFixed(1)} ms' : '—',
                                style: monoText(context, size: 12, weight: FontWeight.w700, color: avg != null ? t.ink : t.muted),
                              ),
                              const SizedBox(height: 2),
                              NpPill('${h.lossPercent.toStringAsFixed(0)}% (${h.sent})', tone: lossTone, mono: true, rounded: false),
                            ],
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

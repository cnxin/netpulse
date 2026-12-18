import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/models/batch2_models.dart';
import '../../core/services/native_icmp_service.dart';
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
  IcmpProbeMode _mode = IcmpProbeMode.icmp;
  bool _running = false;
  int _round = 0;
  int? _totalRounds;
  bool _reachedTarget = false;
  bool _earlyStopped = false;
  String? _resolvedIp;
  String? _engineLabel;
  String? _note;
  List<TraceHop> _hops = const [];
  TraceCancellationToken? _cancelToken;
  StreamSubscription<TraceUpdate>? _sub;

  bool get _supportsUdpChoice => PlatformInfo.isAndroid || PlatformInfo.isLinux;

  @override
  void dispose() {
    _cancelToken?.cancel();
    _sub?.cancel();
    _hostCtrl.dispose();
    super.dispose();
  }

  void _start(AppController ctrl) {
    if (_hostCtrl.text.trim().isEmpty) {
      showNotice(context, '请输入目标域名或 IP');
      return;
    }
    _cancelToken?.cancel();
    _sub?.cancel();
    final token = TraceCancellationToken();
    _cancelToken = token;
    setState(() {
      _running = true;
      _round = 0;
      _totalRounds = null;
      _reachedTarget = false;
      _earlyStopped = false;
      _resolvedIp = null;
      _engineLabel = null;
      _note = null;
      _hops = const [];
    });
    _sub = TracerouteService.trace(
      rawHost: _hostCtrl.text,
      maxHops: _maxHops,
      ipv6: _ipv6,
      continuous: _mtr,
      lookupGeo: _lookupGeo && !ctrl.offlineMode,
      mode: _supportsUdpChoice ? _mode : IcmpProbeMode.icmp,
      cancelToken: token,
    ).listen((ev) {
      if (!mounted || token.isCancelled) return;
      setState(() {
        _hops = ev.hops;
        _round = ev.round;
        _totalRounds = ev.totalRounds;
        _running = ev.running;
        _reachedTarget = ev.reachedTarget;
        _earlyStopped = ev.earlyStopped;
        if (ev.resolvedIp != null) _resolvedIp = ev.resolvedIp;
        if (ev.engineLabel != null) _engineLabel = ev.engineLabel;
        _note = ev.note;
      });
    }, onDone: () {
      if (mounted && identical(_cancelToken, token)) {
        setState(() => _running = false);
      }
    });
  }

  void _stop() {
    _cancelToken?.cancel();
    _cancelToken = null;
    _sub?.cancel();
    _sub = null;
    setState(() => _running = false);
  }

  String _fmtMs(double? v) => v == null ? '—' : v.toStringAsFixed(1);

  void _copyResults(bool zh) {
    final header = zh
        ? '#\t节点\t丢包率\t发送\t最近\t平均\t最快\t最慢\t抖动\t归属地'
        : '#\tHost\tLoss%\tSnt\tLast\tAvg\tBest\tWrst\tStDev\tGeo';
    final rows = _hops.map((h) {
      final geo = [h.geo, h.asn].where((e) => e != null && e.isNotEmpty).join(' ');
      final hostText = h.ip == null
          ? '*'
          : (h.flag != null && h.flag!.isNotEmpty ? '${h.ip} ${h.flag}' : h.ip!);
      return '${h.hop}\t$hostText\t${h.lossPercent.toStringAsFixed(0)}%\t${h.sent}\t'
          '${_fmtMs(h.lastMs)}\t${_fmtMs(h.avgMs)}\t${_fmtMs(h.bestMs)}\t'
          '${_fmtMs(h.worstMs)}\t${_fmtMs(h.stdevMs)}\t$geo';
    });
    copyWithToast(context, [header, ...rows].join('\n'), label: '已复制路由追踪结果');
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final zh = ctrl.traceLabelsZh;
    final maxAvg = _hops.map((h) => h.avgMs ?? 0.0).fold<double>(50.0, math.max);

    final roundText = _totalRounds != null && !_mtr && _totalRounds! > 1
        ? '第 $_round/$_totalRounds 轮'
        : '第 $_round 轮';
    final subtitleParts = <String>[
      if (_resolvedIp != null && _resolvedIp!.isNotEmpty) _resolvedIp!,
      if (_round > 0) '$roundText · 共 ${_hops.length} 跳' else '等待开始',
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
                      decoration: const InputDecoration(
                        hintText: '输入目标域名或 IP，如 223.5.5.5 / github.com',
                      ),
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
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_supportsUdpChoice)
                    NpDropdown<IcmpProbeMode>(
                      value: _mode,
                      height: 32,
                      items: const [
                        (IcmpProbeMode.icmp, 'ICMP'),
                        (IcmpProbeMode.udp, 'UDP'),
                      ],
                      onChanged: (v) => setState(() => _mode = v),
                    )
                  else
                    const NpPill(
                      '协议 ICMP',
                      mono: true,
                      rounded: false,
                      padding: EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    ),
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
                      SizedBox(
                        height: 24,
                        child: Switch(value: _mtr, onChanged: (v) => setState(() => _mtr = v)),
                      ),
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
                          onChanged:
                              ctrl.offlineMode ? null : (v) => setState(() => _lookupGeo = v),
                        ),
                      ),
                      Text(
                        '节点归属地',
                        style: TextStyle(fontSize: 12, color: ctrl.offlineMode ? t.muted : t.ink2),
                      ),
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
          subtitle: subtitleParts.join(' · '),
          trailing: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _LangTogglePill(
                key: const Key('trace_lang_toggle'),
                isZh: zh,
                onTap: ctrl.toggleTraceLabelsLang,
              ),
              if (_reachedTarget)
                const NpPill(
                  '已到达目标',
                  tone: NpTone.ok,
                  rounded: true,
                )
              else if (!_running && _round > 0 && _hops.isNotEmpty)
                NpPill(
                  _earlyStopped ? '未到达 · 提前截断' : '未到达目标',
                  tone: NpTone.warn,
                  rounded: true,
                ),
              if (_engineLabel != null)
                NpPill(
                  _engineLabel!,
                  tone: _engineLabel!.startsWith('原生') ? NpTone.accent : NpTone.warn,
                  rounded: true,
                ),
              if (_running)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2, color: t.accent),
                )
              else if (_hops.isNotEmpty)
                InkWell(
                  onTap: () => _copyResults(zh),
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    child: Text('复制结果', style: TextStyle(fontSize: 12, color: t.accent)),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        NpCard(
          padding: EdgeInsets.zero,
          child: _hops.isEmpty
              ? NpEmptyState(
                  icon: Icons.route_rounded,
                  message: _running ? '正在探测第 1 跳...' : '点击「开始追踪」查看逐跳节点、延迟与丢包',
                )
              : LayoutBuilder(
                  builder: (context, c) {
                    final wide = c.maxWidth >= 660;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (wide)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                            decoration: BoxDecoration(
                              color: t.surface2,
                              border: Border(bottom: BorderSide(color: t.border)),
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 28,
                                  child: Text('#', style: _hdrStyle(t)),
                                ),
                                Expanded(child: Text(zh ? '节点' : 'Host', style: _hdrStyle(t))),
                                _hdrCell(
                                  zh ? '丢包 (发)' : 'Loss% (Snt)',
                                  zh ? '丢包率与已发包数 (Loss% / Snt)' : '丢包 (发)',
                                  82,
                                  t,
                                ),
                                _hdrCell(
                                  zh ? '最近' : 'Last',
                                  zh ? '最近一次延迟 (Last, ms)' : '最近 (ms)',
                                  58,
                                  t,
                                ),
                                _hdrCell(
                                  zh ? '平均' : 'Avg',
                                  zh ? '平均延迟 (Avg, ms)' : '平均 (ms)',
                                  58,
                                  t,
                                ),
                                _hdrCell(
                                  zh ? '最快' : 'Best',
                                  zh ? '最小延迟 (Best, ms)' : '最快 (ms)',
                                  58,
                                  t,
                                ),
                                _hdrCell(
                                  zh ? '最慢' : 'Wrst',
                                  zh ? '最大延迟 (Wrst, ms)' : '最慢 (ms)',
                                  58,
                                  t,
                                ),
                                _hdrCell(
                                  zh ? '抖动' : 'StDev',
                                  zh ? '延迟标准差 (StDev, ms)' : '抖动 / 标准差 (ms)',
                                  56,
                                  t,
                                ),
                              ],
                            ),
                          ),
                        ListView.separated(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: _hops.length,
                          separatorBuilder: (_, _) => Divider(height: 1, color: t.border),
                          itemBuilder: (_, i) => _buildHopRow(context, t, _hops[i], maxAvg, wide, zh),
                        ),
                      ],
                    );
                  },
                ),
        ),
      ],
    );
  }

  TextStyle _hdrStyle(NetPulseTokens t) => TextStyle(
        fontSize: 11.5,
        fontWeight: FontWeight.w600,
        color: t.muted,
      );

  Widget _hdrCell(String label, String tooltip, double width, NetPulseTokens t) => SizedBox(
        width: width,
        child: Tooltip(
          message: tooltip,
          child: Text(label, textAlign: TextAlign.right, style: _hdrStyle(t)),
        ),
      );

  Widget _buildHopRow(
    BuildContext context,
    NetPulseTokens t,
    TraceHop h,
    double maxAvg,
    bool wide,
    bool zh,
  ) {
    final avg = h.avgMs;
    final ratio = avg == null ? 0.0 : (avg / maxAvg).clamp(0.04, 1.0);
    final lossTone =
        h.lossPercent >= 50 ? NpTone.err : (h.lossPercent > 0 ? NpTone.warn : NpTone.ok);
    final barColor = avg == null ? t.surface2 : (avg > 150 ? t.err : (avg > 80 ? t.warn : t.chart1));
    final geoText = [h.geo, h.asn].where((e) => e != null && e.isNotEmpty).join(' · ');

    final hostColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (h.isTimeout)
          Text(
            '*  (请求超时 / 节点禁回 ICMP)',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: monoText(context, size: 12, color: t.muted),
          )
        else
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              NpCopyable(display: h.ip!),
              if (h.isTarget)
                const NpPill(
                  '目标',
                  tone: NpTone.ok,
                  rounded: false,
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                ),
              if (h.flag != null && h.flag!.isNotEmpty)
                Tooltip(
                  message: _flagTooltip(h.flag!),
                  child: NpPill(
                    h.flag!,
                    tone: NpTone.warn,
                    mono: true,
                    rounded: false,
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                  ),
                ),
            ],
          ),
        if (geoText.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Text(
              geoText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: t.muted),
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
              color: barColor,
            ),
          ),
        ],
      ],
    );

    if (wide) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            SizedBox(
              width: 28,
              child: Text(
                '${h.hop}',
                style: monoText(context, size: 12, weight: FontWeight.w700, color: t.muted),
              ),
            ),
            Expanded(child: hostColumn),
            const SizedBox(width: 8),
            SizedBox(
              width: 82,
              child: Align(
                alignment: Alignment.centerRight,
                child: NpPill(
                  '${h.lossPercent.toStringAsFixed(0)}% (${h.sent})',
                  tone: lossTone,
                  mono: true,
                  rounded: false,
                ),
              ),
            ),
            _numCell(context, _fmtMs(h.lastMs), 58, t.ink2),
            _numCell(context, _fmtMs(h.avgMs), 58, avg != null ? t.ink : t.muted, bold: true),
            _numCell(context, _fmtMs(h.bestMs), 58, t.muted),
            _numCell(context, _fmtMs(h.worstMs), 58, t.muted),
            _numCell(context, _fmtMs(h.stdevMs), 56, t.muted),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 26,
                child: Text(
                  '${h.hop}',
                  style: monoText(context, size: 12, weight: FontWeight.w700, color: t.muted),
                ),
              ),
              Expanded(child: hostColumn),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    avg != null ? '${avg.toStringAsFixed(1)} ms' : '—',
                    style: monoText(
                      context,
                      size: 12,
                      weight: FontWeight.w700,
                      color: avg != null ? t.ink : t.muted,
                    ),
                  ),
                  const SizedBox(height: 2),
                  NpPill(
                    '${h.lossPercent.toStringAsFixed(0)}% (${h.sent})',
                    tone: lossTone,
                    mono: true,
                    rounded: false,
                  ),
                ],
              ),
            ],
          ),
          if (h.rttsMs.isNotEmpty) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 26),
              child: Wrap(
                spacing: 10,
                runSpacing: 2,
                children: [
                  _miniStat(context, zh ? '最近' : 'Last', _fmtMs(h.lastMs), t),
                  _miniStat(context, zh ? '最快' : 'Best', _fmtMs(h.bestMs), t),
                  _miniStat(context, zh ? '最慢' : 'Wrst', _fmtMs(h.worstMs), t),
                  _miniStat(context, zh ? '抖动' : 'StDev', _fmtMs(h.stdevMs), t),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _numCell(
    BuildContext context,
    String text,
    double width,
    Color color, {
    bool bold = false,
  }) {
    return SizedBox(
      width: width,
      child: Text(
        text,
        textAlign: TextAlign.right,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: monoText(
          context,
          size: 11.5,
          weight: bold ? FontWeight.w700 : FontWeight.w400,
          color: color,
        ),
      ),
    );
  }

  String _flagTooltip(String flag) => switch (flag) {
        '!N' => '目标网络不可达 / 无路由',
        '!H' => '目标主机或地址不可达',
        '!P' => '目标协议或端口不可达',
        '!F' => '需要分片但设置了 DF',
        '!X' => '被管理策略或防火墙禁止',
        '!S' => '超出源地址作用域',
        _ => '目标不可达 (ICMP Destination Unreachable)',
      };

  Widget _miniStat(BuildContext context, String label, String value, NetPulseTokens t) {
    return Text(
      '$label $value',
      style: monoText(context, size: 11, color: t.muted),
    );
  }
}

class _LangTogglePill extends StatelessWidget {
  const _LangTogglePill({
    super.key,
    required this.isZh,
    required this.onTap,
  });

  final bool isZh;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Tooltip(
      message: isZh ? '切换延迟指标列为英文 (Last/Avg/Best/Wrst/StDev)' : '切换延迟指标列为中文 (最近/平均/最快/最慢/抖动)',
      child: Material(
        color: t.surface2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
          side: BorderSide(color: t.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '中',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: isZh ? FontWeight.w700 : FontWeight.w400,
                    color: isZh ? t.accent : t.muted,
                  ),
                ),
                Text(' / ', style: TextStyle(fontSize: 10.5, color: t.borderStrong)),
                Text(
                  'EN',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: !isZh ? FontWeight.w700 : FontWeight.w400,
                    color: !isZh ? t.accent : t.muted,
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

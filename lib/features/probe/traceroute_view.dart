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
  const TracerouteView({
    super.key,
    this.initialHost,
    this.initialMtr = false,
    this.triggerEpoch = 0,
    @visibleForTesting this.initialHops,
  });

  final String? initialHost;
  final bool initialMtr;
  final int triggerEpoch;
  final List<TraceHop>? initialHops;

  @override
  State<TracerouteView> createState() => _TracerouteViewState();

  /// Formats traceroute hops into a TSV table, masking IPs when [privacyMode] is enabled.
  static String formatResultsTable(
    List<TraceHop> hops, {
    required bool zh,
    bool privacyMode = false,
  }) {
    String fmt(double? v) => v == null ? '—' : v.toStringAsFixed(1);
    final header = zh
        ? '#\t节点\t丢包率\t发送\t最近\t平均\t最快\t最慢\tP95\t抖动\tECMP\t归属地'
        : '#\tHost\tLoss%\tSnt\tLast\tAvg\tBest\tWrst\tP95\tStDev\tECMP\tGeo';
    final rows = hops.map((h) {
      final geo = [h.geo, h.asn].where((e) => e != null && e.isNotEmpty).join(' ');
      final displayIp = h.ip == null ? null : maskIp(h.ip!, privacyMode);
      final hostText = displayIp == null
          ? '*'
          : (h.flag != null && h.flag!.isNotEmpty ? '$displayIp ${h.flag}' : displayIp);
      final ecmp = h.alternateIps.map((ip) => maskIp(ip, privacyMode)).join(',');
      return '${h.hop}\t$hostText\t${h.lossPercent.toStringAsFixed(0)}%\t${h.sent}\t'
          '${fmt(h.lastMs)}\t${fmt(h.avgMs)}\t${fmt(h.bestMs)}\t'
          '${fmt(h.worstMs)}\t${fmt(h.p95Ms)}\t${fmt(h.stdevMs)}\t$ecmp\t$geo';
    });
    return [header, ...rows].join('\n');
  }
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
  void initState() {
    super.initState();
    if (widget.initialHost != null && widget.initialHost!.trim().isNotEmpty) {
      _hostCtrl.text = widget.initialHost!.trim();
    }
    _mtr = widget.initialMtr;
    if (widget.initialHops != null) {
      _hops = List<TraceHop>.from(widget.initialHops!);
      _round = _hops.fold<int>(0, (m, h) => math.max(m, h.sent));
    } else if (widget.triggerEpoch > 0 && _hostCtrl.text.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _start(AppScope.of(context));
      });
    }
  }

  @override
  void didUpdateWidget(TracerouteView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.triggerEpoch != oldWidget.triggerEpoch &&
        widget.initialHost != null &&
        widget.initialHost!.trim().isNotEmpty) {
      setState(() {
        _hostCtrl.text = widget.initialHost!.trim();
        _mtr = widget.initialMtr;
      });
      if (widget.initialHops == null && widget.triggerEpoch > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _start(AppScope.of(context));
        });
      }
    }
  }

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

  void _copyResults(bool zh, bool privacyMode) {
    final text = TracerouteView.formatResultsTable(_hops, zh: zh, privacyMode: privacyMode);
    copyWithToast(
      context,
      text,
      label: privacyMode ? '已复制脱敏路由追踪结果' : '已复制路由追踪结果',
    );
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
                  onTap: () => _copyResults(zh, ctrl.privacyMode),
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
                    final extraWide = c.maxWidth >= 820;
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
                                if (extraWide)
                                  _hdrCell(
                                    zh ? '趋势' : 'Trend',
                                    '最近 30 次探测延迟火花线（红线表示丢包）',
                                    64,
                                    t,
                                  ),
                                _hdrCell(
                                  zh ? '丢包 (发)' : 'Loss% (Snt)',
                                  zh ? '丢包率与已发包数 (Loss% / Snt)' : '丢包 (发)',
                                  82,
                                  t,
                                ),
                                _hdrCell(
                                  zh ? '最近' : 'Last',
                                  zh ? '最近一次延迟 (Last, ms)' : '最近 (ms)',
                                  54,
                                  t,
                                ),
                                _hdrCell(
                                  zh ? '平均' : 'Avg',
                                  zh ? '平均延迟 (Avg, ms)' : '平均 (ms)',
                                  54,
                                  t,
                                ),
                                _hdrCell(
                                  zh ? '最快' : 'Best',
                                  zh ? '最小延迟 (Best, ms)' : '最快 (ms)',
                                  54,
                                  t,
                                ),
                                _hdrCell(
                                  zh ? '最慢' : 'Wrst',
                                  zh ? '最大延迟 (Wrst, ms)' : '最慢 (ms)',
                                  54,
                                  t,
                                ),
                                if (extraWide)
                                  _hdrCell(
                                    'P95',
                                    '第 95 百分位延迟 (ms)',
                                    52,
                                    t,
                                  ),
                                _hdrCell(
                                  zh ? '抖动' : 'StDev',
                                  zh ? '延迟标准差 (StDev, ms)' : '抖动 / 标准差 (ms)',
                                  52,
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
                          itemBuilder: (_, i) =>
                              _buildHopRow(context, t, _hops[i], maxAvg, wide, extraWide, zh),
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
    bool extraWide,
    bool zh,
  ) {
    final avg = h.avgMs;
    final ratio = avg == null ? 0.0 : (avg / maxAvg).clamp(0.04, 1.0);
    final lossTone =
        h.lossPercent >= 50 ? NpTone.err : (h.lossPercent > 0 ? NpTone.warn : NpTone.ok);
    final barColor = avg == null ? t.surface2 : (avg > 150 ? t.err : (avg > 80 ? t.warn : t.chart1));
    final geoText = [h.geo, h.asn].where((e) => e != null && e.isNotEmpty).join(' · ');
    final hasSpark = h.recentSamples.length >= 2;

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
              if (h.alternateIps.isNotEmpty)
                NpPill(
                  '+${h.alternateIps.length} ECMP',
                  tone: NpTone.violet,
                  mono: true,
                  rounded: false,
                  tooltip:
                      '发现等价多路径节点：\n${[if (h.ip != null) h.ip!, ...h.alternateIps].join('\n')}',
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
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
        if (wide && (h.rttsMs.length >= 2 || (hasSpark && !extraWide))) ...[
          const SizedBox(height: 4),
          Wrap(
            spacing: 10,
            runSpacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (h.rttsMs.length >= 2)
                Text(
                  'P50 ${_fmtMs(h.p50Ms)} · P95 ${_fmtMs(h.p95Ms)} · P99 ${_fmtMs(h.p99Ms)} ms',
                  style: monoText(context, size: 10.5, color: t.muted),
                ),
              if (hasSpark && !extraWide)
                HopSparkline(samples: h.recentSamples, lineColor: barColor, lossColor: t.err),
            ],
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
            if (extraWide)
              SizedBox(
                width: 64,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: hasSpark
                      ? HopSparkline(samples: h.recentSamples, lineColor: barColor, lossColor: t.err)
                      : Text('—', style: monoText(context, size: 11, color: t.muted)),
                ),
              ),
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
            _numCell(context, _fmtMs(h.lastMs), 54, t.ink2),
            _numCell(context, _fmtMs(h.avgMs), 54, avg != null ? t.ink : t.muted, bold: true),
            _numCell(context, _fmtMs(h.bestMs), 54, t.muted),
            _numCell(context, _fmtMs(h.worstMs), 54, t.muted),
            if (extraWide) _numCell(context, _fmtMs(h.p95Ms), 52, t.ink2),
            _numCell(context, _fmtMs(h.stdevMs), 52, t.muted),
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
          if (h.rttsMs.isNotEmpty || hasSpark) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 26),
              child: Wrap(
                spacing: 10,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (hasSpark)
                    HopSparkline(samples: h.recentSamples, lineColor: barColor, lossColor: t.err),
                  if (h.rttsMs.isNotEmpty) ...[
                    _miniStat(context, zh ? '最近' : 'Last', _fmtMs(h.lastMs), t),
                    _miniStat(context, zh ? '最快' : 'Best', _fmtMs(h.bestMs), t),
                    _miniStat(context, zh ? '最慢' : 'Wrst', _fmtMs(h.worstMs), t),
                    _miniStat(context, zh ? '抖动' : 'StDev', _fmtMs(h.stdevMs), t),
                  ],
                  if (h.rttsMs.length >= 2) ...[
                    _miniStat(context, 'P50', _fmtMs(h.p50Ms), t),
                    _miniStat(context, 'P95', _fmtMs(h.p95Ms), t),
                    _miniStat(context, 'P99', _fmtMs(h.p99Ms), t),
                  ],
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

class HopSparkline extends StatelessWidget {
  const HopSparkline({
    super.key,
    required this.samples,
    required this.lineColor,
    required this.lossColor,
    this.width = 56,
    this.height = 18,
  });

  final List<double?> samples;
  final Color lineColor;
  final Color lossColor;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _HopSparklinePainter(
          samples: samples,
          lineColor: lineColor,
          lossColor: lossColor,
        ),
      ),
    );
  }
}

class _HopSparklinePainter extends CustomPainter {
  const _HopSparklinePainter({
    required this.samples,
    required this.lineColor,
    required this.lossColor,
  });

  final List<double?> samples;
  final Color lineColor;
  final Color lossColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.isEmpty || size.width <= 0 || size.height <= 0) return;
    final basePaint = Paint()
      ..color = lineColor.withValues(alpha: 0.16)
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, size.height - 1), Offset(size.width, size.height - 1), basePaint);

    final valid = samples.whereType<double>().toList();
    final minV = valid.isEmpty ? 0.0 : valid.reduce(math.min);
    final maxV = valid.isEmpty ? 1.0 : valid.reduce(math.max);
    final span = (maxV - minV).abs();
    final n = samples.length;
    final step = n > 1 ? size.width / (n - 1) : 0.0;
    const padY = 2.5;
    final usableH = math.max(1.0, size.height - padY * 2);

    final linePaint = Paint()
      ..color = lineColor
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final lossPaint = Paint()
      ..color = lossColor
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;

    Path? seg;
    for (var i = 0; i < n; i++) {
      final x = n > 1 ? i * step : size.width / 2;
      final v = samples[i];
      if (v == null) {
        if (seg != null) {
          canvas.drawPath(seg, linePaint);
          seg = null;
        }
        canvas.drawLine(Offset(x, size.height * 0.42), Offset(x, size.height - 1), lossPaint);
        continue;
      }
      final norm = span < 0.001 ? 0.5 : (v - minV) / span;
      final y = padY + (1.0 - norm) * usableH;
      if (seg == null) {
        seg = Path()..moveTo(x, y);
      } else {
        seg.lineTo(x, y);
      }
    }
    if (seg != null) canvas.drawPath(seg, linePaint);
  }

  @override
  bool shouldRepaint(_HopSparklinePainter oldDelegate) =>
      oldDelegate.samples != samples ||
      oldDelegate.lineColor != lineColor ||
      oldDelegate.lossColor != lossColor;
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

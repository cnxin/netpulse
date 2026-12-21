import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/data/tool_registry.dart';
import '../../core/models/network_models.dart';
import '../../core/services/probe_service.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/address_converter.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/platform_info.dart';
import '../../core/widgets/np_components.dart';
import 'batch_probe_view.dart';
import 'latency_chart.dart';
import 'traceroute_view.dart';

class ProbePage extends StatefulWidget {
  const ProbePage({super.key});

  @override
  State<ProbePage> createState() => _ProbePageState();
}

class _ProbePageState extends State<ProbePage> {
  final _hostCtrl = TextEditingController(text: '223.5.5.5');
  final _portCtrl = TextEditingController(text: '443');
  final _extraCtrl = TextEditingController(text: '1.1.1.1');

  /// `ping` | `tcping` | `batch` | `trace`
  String _section = PlatformInfo.canPing ? 'ping' : 'tcping';
  String? _traceHost;
  bool _traceMtr = false;
  int _traceEpoch = 0;
  IpStack _stack = IpStack.auto;
  int _intervalSec = 1;
  int _maxCount = 0; // 0 = continuous
  bool _running = false;
  bool _inFlight = false;
  bool _compare = false;
  int _seq = 0;
  final List<ProbeSample> _samples = [];
  final Map<String, List<ProbeSample>> _compareSamples = {};
  Timer? _timer;
  AppController? _controller;

  ProbeMode get _mode => _section == 'tcping' ? ProbeMode.tcping : ProbeMode.ping;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    _controller = ctrl;
    final pending = ctrl.pending;
    if (ctrl.activeTab == MainTab.probe && pending != null && pending.probeHost != null) {
      final consumed = ctrl.consumePending()!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (consumed.probeSection == 'trace') {
          _stop();
          setState(() {
            _section = 'trace';
            _traceHost = consumed.probeHost;
            _traceMtr = consumed.probeAutoMtr;
            _traceEpoch++;
          });
        } else {
          _jumpAndRun(consumed.probeMode ?? _mode, consumed.probeHost!, consumed.probePort);
        }
      });
    }
  }

  void _jumpAndRun(ProbeMode mode, String host, int? port) {
    setState(() {
      _section = mode == ProbeMode.tcping ? 'tcping' : 'ping';
      _hostCtrl.text = host;
      if (port != null) _portCtrl.text = '$port';
    });
    _clear();
    _start();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _extraCtrl.dispose();
    super.dispose();
  }

  void _applySmartParse() {
    final parsed = AddressConverter.parseHostPort(_hostCtrl.text);
    if (parsed.host.isNotEmpty) {
      _hostCtrl.text = parsed.host;
      if (parsed.port != null) {
        _portCtrl.text = '${parsed.port}';
        _section = 'tcping';
      }
    }
  }

  List<String> _compareTargets() {
    if (!_compare) return const [];
    return _extraCtrl.text
        .split(RegExp(r'[,，\s]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty && e != _hostCtrl.text.trim())
        .take(3)
        .toList();
  }

  void _start() {
    _applySmartParse();
    if (_hostCtrl.text.trim().isEmpty) {
      showNotice(context, '请输入目标主机或 IP');
      return;
    }
    _timer?.cancel();
    setState(() => _running = true);
    _controller?.updateGlobalNetworkSummary(probeRunning: true);
    _tick();
    _timer = Timer.periodic(Duration(seconds: _intervalSec), (_) => _tick());
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    if (mounted) setState(() => _running = false);
    _controller?.updateGlobalNetworkSummary(probeRunning: false);
  }

  void _clear() {
    setState(() {
      _seq = 0;
      _samples.clear();
      _compareSamples.clear();
    });
  }

  Future<void> _tick() async {
    if (!_running || _inFlight) return;
    if (_maxCount > 0 && _seq >= _maxCount) {
      _stop();
      return;
    }
    _inFlight = true;
    final nextSeq = ++_seq;
    final host = _hostCtrl.text.trim();
    final port = int.tryParse(_portCtrl.text.trim()) ?? 443;
    final extras = _compareTargets();

    Future<ProbeSample> runOne(String h) {
      final p = AddressConverter.parseHostPort(h);
      if (_mode == ProbeMode.tcping || p.port != null) {
        return ProbeService.tcpingOnce(seq: nextSeq, host: p.host, port: p.port ?? port, stack: _stack);
      }
      return ProbeService.pingOnce(seq: nextSeq, host: p.host, stack: _stack);
    }

    final results = await Future.wait([runOne(host), ...extras.map(runOne)]);
    _inFlight = false;
    if (!mounted) return;
    setState(() {
      _samples.add(results.first);
      if (_samples.length > 300) _samples.removeAt(0);
      for (var i = 0; i < extras.length; i++) {
        final key = extras[i];
        final list = _compareSamples.putIfAbsent(key, () => []);
        list.add(results[i + 1]);
        if (list.length > 300) list.removeAt(0);
      }
      _compareSamples.removeWhere((k, _) => !extras.contains(k));
    });
    if (_maxCount > 0 && _seq >= _maxCount) {
      _stop();
    }
  }

  String _formatLogLine(ProbeSample s) {
    final time = formatTimeHms(s.timestamp);
    final isTcp = _mode == ProbeMode.tcping;
    final ip = s.resolvedIp ?? s.target;
    final st = switch (s.status) {
      ProbeStatus.ok => isTcp ? '[Connected]' : '[OK]',
      ProbeStatus.rst => '[RST Refused]',
      ProbeStatus.timeout => '[Timeout]',
      ProbeStatus.unreachable => '[Unreachable]',
      ProbeStatus.error => '[Error]',
    };
    final detail = isTcp
        ? 'dns=${s.dnsMs?.toStringAsFixed(0) ?? "0"}ms  tcp=${s.rttMs != null ? "${s.rttMs!.toStringAsFixed(1)}ms" : (s.message ?? "timeout")}'
        : (s.rttMs != null
            ? 'ttl=${s.ttl ?? "—"}  time=${s.rttMs!.toStringAsFixed(1)} ms'
            : (s.message ?? 'request timed out'));
    return '$time  #${s.seq.toString().padLeft(2, "0")}  $ip  $detail  $st';
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final isTcp = _mode == ProbeMode.tcping;

    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 780;
        final medium = c.maxWidth >= 520;
        return ListView(
          padding: npPagePadding(c.maxWidth),
          children: [
            NpPageHeader(
              title: '连通性诊断',
              subtitle: '支持 Ping、TCPing 端口握手、批量拨测与路由追踪 / MTR',
              trailing: NpGhostButton(
                label: '测速与监控工具',
                icon: Icons.speed_rounded,
                pill: true,
                onPressed: () => ctrl.openToolboxCategory(ToolModuleIds.perf),
              ),
            ),
            const SizedBox(height: 18),
            Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: NpSegmented<String>(
                  value: _section,
                  items: const [
                    ('ping', 'Ping'),
                    ('tcping', 'TCPing'),
                    ('batch', '批量拨测'),
                    ('trace', '路由追踪 / MTR'),
                  ],
                  onChanged: (v) {
                    if (v == 'ping' || v == 'tcping') {
                      if (_section != v) {
                        _stop();
                        setState(() => _section = v);
                        _clear();
                      }
                    } else {
                      setState(() => _section = v);
                    }
                  },
                ),
              ),
            ),
            const SizedBox(height: 20),
            if (_section == 'batch')
              BatchProbeView(onJumpSingle: _jumpAndRun)
            else if (_section == 'trace')
              TracerouteView(
                initialHost: _traceHost,
                initialMtr: _traceMtr,
                triggerEpoch: _traceEpoch,
              )
            else
              _buildSingleProbe(context, t, ctrl, isTcp, wide, medium),
          ],
        );
      },
    );
  }

  Widget _buildSingleProbe(
    BuildContext context,
    NetPulseTokens t,
    AppController ctrl,
    bool isTcp,
    bool wide,
    bool medium,
  ) {
    final valid = _samples.where((s) => s.status == ProbeStatus.ok && s.rttMs != null).map((s) => s.rttMs!).toList();
    final fails = _samples.where((s) => s.status != ProbeStatus.ok).length;
    final last = _samples.isEmpty ? null : _samples.last;

    double? avg;
    double? minV;
    double? maxV;
    double jitter = 0;
    if (valid.isNotEmpty) {
      avg = valid.reduce((a, b) => a + b) / valid.length;
      minV = valid.reduce(math.min);
      maxV = valid.reduce(math.max);
      if (valid.length > 1) {
        var diff = 0.0;
        for (var i = 1; i < valid.length; i++) {
          diff += (valid[i] - valid[i - 1]).abs();
        }
        jitter = diff / (valid.length - 1);
      }
    }
    final lossPct = _samples.isEmpty ? 0.0 : (fails / _samples.length) * 100.0;
    final curText = last == null
        ? '—'
        : switch (last.status) {
            ProbeStatus.ok => '${last.rttMs!.toStringAsFixed(1)} ms',
            ProbeStatus.rst => 'RST',
            ProbeStatus.timeout => '超时',
            ProbeStatus.unreachable => '不可达',
            ProbeStatus.error => '错误',
          };
    final curColor = last == null
        ? t.muted
        : switch (last.status) {
            ProbeStatus.ok => (last.rttMs! > 150 ? t.err : (last.rttMs! > 80 ? t.warn : t.ok)),
            ProbeStatus.rst => t.warn,
            _ => t.err,
          };

    final palette = [t.chart2, t.chart3, t.warn];
    final extraSeries = <LatencySeries>[];
    if (_compare) {
      var idx = 0;
      for (final e in _compareSamples.entries) {
        extraSeries.add(LatencySeries(label: e.key, color: palette[idx % palette.length], samples: e.value));
        idx++;
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flex(
                direction: medium ? Axis.horizontal : Axis.vertical,
                crossAxisAlignment: medium ? CrossAxisAlignment.center : CrossAxisAlignment.stretch,
                children: [
                  Flexible(
                    flex: medium ? 1 : 0,
                    fit: medium ? FlexFit.tight : FlexFit.loose,
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _hostCtrl,
                            style: monoText(context, size: 13),
                            onSubmitted: (_) => _start(),
                            decoration: const InputDecoration(
                              hintText: '域名或 IP（支持粘贴 https://... 或 host:port）',
                            ),
                          ),
                        ),
                        if (isTcp) ...[
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 88,
                            child: TextField(
                              controller: _portCtrl,
                              keyboardType: TextInputType.number,
                              style: monoText(context, size: 13),
                              onSubmitted: (_) => _start(),
                              decoration: const InputDecoration(hintText: '端口'),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  SizedBox(width: medium ? 8 : 0, height: medium ? 0 : 8),
                  Row(
                    children: [
                      NpDropdown<IpStack>(
                        value: _stack,
                        height: 40,
                        items: const [
                          (IpStack.auto, '自动栈'),
                          (IpStack.ipv4, '仅 IPv4'),
                          (IpStack.ipv6, '仅 IPv6'),
                        ],
                        onChanged: (v) => setState(() => _stack = v),
                      ),
                      const SizedBox(width: 8),
                      if (medium)
                        NpCtaButton(
                          label: _running ? '停止' : '开始',
                          icon: _running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                          onPressed: _running ? _stop : _start,
                        )
                      else
                        Expanded(
                          child: NpCtaButton(
                            label: _running ? '停止' : '开始',
                            icon: _running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                            onPressed: _running ? _stop : _start,
                          ),
                        ),
                      const SizedBox(width: 6),
                      NpGhostButton(label: '清空', height: 40, pill: true, onPressed: _clear),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 14),
              // Host presets
              Row(
                children: [
                  Text('常用目标', style: TextStyle(fontSize: 12, color: t.muted)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          if (ctrl.primaryGateway != null) ...[
                            NpFilterChip(
                              label: '网关',
                              selected: _hostCtrl.text == ctrl.primaryGateway,
                              onTap: () => _jumpAndRun(_mode, ctrl.primaryGateway!, isTcp ? 80 : null),
                            ),
                            const SizedBox(width: 6),
                          ],
                          for (final h in ['223.5.5.5', '119.29.29.29', '1.1.1.1', 'github.com']) ...[
                            NpFilterChip(
                              label: h,
                              selected: _hostCtrl.text == h,
                              mono: true,
                              onTap: () => _jumpAndRun(_mode, h, null),
                            ),
                            const SizedBox(width: 6),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              if (isTcp) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Text('常用端口', style: TextStyle(fontSize: 12, color: t.muted)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (final pt in ['80', '443', '22', '3306', '6379']) ...[
                              NpFilterChip(
                                label: pt,
                                selected: _portCtrl.text == pt,
                                mono: true,
                                onTap: () {
                                  setState(() => _portCtrl.text = pt);
                                  _clear();
                                  _start();
                                },
                              ),
                              const SizedBox(width: 6),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              Divider(color: t.border),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      NpDropdown<int>(
                        value: _intervalSec,
                        height: 32,
                        items: const [(1, '间隔 1s'), (2, '间隔 2s'), (5, '间隔 5s')],
                        onChanged: (v) => setState(() => _intervalSec = v),
                      ),
                      NpDropdown<int>(
                        value: _maxCount,
                        height: 32,
                        items: const [(0, '持续探测'), (10, '10 次'), (30, '30 次')],
                        onChanged: (v) => setState(() => _maxCount = v),
                      ),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        height: 24,
                        child: Switch(
                          value: _compare,
                          onChanged: (v) {
                            setState(() {
                              _compare = v;
                              if (v && _extraCtrl.text.trim().isEmpty && ctrl.primaryGateway != null) {
                                _extraCtrl.text = '${ctrl.primaryGateway}, 1.1.1.1';
                              }
                            });
                          },
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text('多目标对比', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                    ],
                  ),
                ],
              ),
              if (_compare) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _extraCtrl,
                  style: monoText(context, size: 12),
                  decoration: const InputDecoration(
                    hintText: '输入 1–3 个对比目标（逗号分隔），如：192.168.1.1, 1.1.1.1',
                    contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 18),

        // KPI row
        LayoutBuilder(
          builder: (context, kc) {
            final cols = wide ? 5 : 2;
            final w = (kc.maxWidth - (cols - 1) * 12) / cols;
            final cards = [
              _KpiCard(title: '当前延迟', value: curText, valueColor: curColor, sub: last == null ? '点击开始探测' : (last.message ?? (last.rttMs! < 40 ? '连接稳定' : '正常响应'))),
              _KpiCard(title: '平均延迟', value: avg != null ? '${avg.toStringAsFixed(1)} ms' : '—', sub: minV != null ? '${minV.toStringAsFixed(1)} / ${maxV!.toStringAsFixed(1)} ms' : '最小 / 最大'),
              _KpiCard(title: '抖动 (Jitter)', value: valid.length > 1 ? '${jitter.toStringAsFixed(1)} ms' : '—', sub: '相邻波动'),
              _KpiCard(title: '丢包 / 失败率', value: '${lossPct.toStringAsFixed(1)}%', valueColor: lossPct >= 10 ? t.err : (lossPct > 0 ? t.warn : t.ok), sub: '已发 ${_samples.length} · 成功 ${valid.length}'),
              _KpiCard(title: isTcp ? 'DNS 解析' : 'TTL / 解析', value: isTcp ? (last?.dnsMs != null ? '${last!.dnsMs!.toStringAsFixed(0)} ms' : '—') : (last?.ttl != null ? 'TTL ${last!.ttl}' : '—'), sub: last?.resolvedIp ?? '—'),
            ];
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (var i = 0; i < cards.length; i++)
                  SizedBox(width: (!wide && i == 4) ? kc.maxWidth : w, child: cards[i]),
              ],
            );
          },
        ),
        const SizedBox(height: 18),

        // Chart
        NpCard(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 6,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('实时延迟曲线', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: t.ink)),
                      const SizedBox(width: 8),
                      Text('${_hostCtrl.text}${isTcp ? ":${_portCtrl.text}" : ""}', style: monoText(context, size: 12, color: t.muted)),
                    ],
                  ),
                  Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    children: [
                      _LegendDot(color: t.chart1, label: _hostCtrl.text.trim()),
                      for (final es in extraSeries) _LegendDot(color: es.color, label: es.label),
                      _LegendDot(color: t.err, label: '丢包/超时', square: true),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),
              LatencyChart(samples: _samples, extraSeries: extraSeries),
            ],
          ),
        ),
        const SizedBox(height: 18),

        // Raw logs
        NpCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('原始探测日志 (${_samples.length})', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                    InkWell(
                      onTap: _samples.isEmpty
                          ? null
                          : () => copyWithToast(context, _samples.map(_formatLogLine).join('\n'), label: '已复制探测日志'),
                      child: Text('复制日志', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: t.accent)),
                    ),
                  ],
                ),
              ),
              Container(
                width: double.infinity,
                constraints: const BoxConstraints(minHeight: 80, maxHeight: 200),
                color: t.logBg,
                padding: const EdgeInsets.all(12),
                child: _samples.isEmpty
                    ? Text('暂无日志，点击「开始」发起探测。', style: monoText(context, size: 12, color: t.muted))
                    : ListView.builder(
                        shrinkWrap: true,
                        itemCount: math.min(_samples.length, 40),
                        itemBuilder: (_, i) {
                          final s = _samples[_samples.length - 1 - i];
                          final stColor = switch (s.status) {
                            ProbeStatus.ok => t.ink2,
                            ProbeStatus.rst => t.warn,
                            _ => t.err,
                          };
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Text(_formatLogLine(s), style: monoText(context, size: 12, color: stColor)),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label, this.square = false});
  final Color color;
  final String label;
  final bool square;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: square ? 8 : 10,
          height: square ? 8 : 3,
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
        ),
        const SizedBox(width: 4),
        Text(label, style: TextStyle(fontSize: 12, color: t.muted)),
      ],
    );
  }
}

class _KpiCard extends StatelessWidget {
  const _KpiCard({required this.title, required this.value, required this.sub, this.valueColor});
  final String title;
  final String value;
  final String sub;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return NpCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: TextStyle(fontSize: 12.5, color: t.muted)),
          const SizedBox(height: 8),
          Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: monoText(context, size: 22, weight: FontWeight.w800, color: valueColor ?? t.ink)),
          const SizedBox(height: 4),
          Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: t.muted)),
        ],
      ),
    );
  }
}

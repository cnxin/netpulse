import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/batch3_models.dart';
import '../../../core/models/neteng_models.dart';
import '../../../core/models/network_models.dart';
import '../../../core/services/bench_service.dart';
import '../../../core/services/speedtest_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';
import 'bench_charts.dart';

/// Focused, ad-free public HTTP speedtest inspired by LibreSpeed:
/// preset nodes with latency probing, custom LibreSpeed/URL endpoint,
/// 4-metric readout cards (download / upload / latency / jitter), and isolated history.
class SpeedtestPage extends StatefulWidget {
  const SpeedtestPage({super.key});

  @override
  State<SpeedtestPage> createState() => _SpeedtestPageState();
}

class _SpeedtestPageState extends State<SpeedtestPage> {
  String _selectedPresetId = SpeedtestService.presets.first.id;
  final _downUrlCtrl = TextEditingController(text: SpeedtestService.defaultDownUrl);
  final _upUrlCtrl = TextEditingController(text: SpeedtestService.defaultUpUrl);
  final _pingUrlCtrl = TextEditingController(text: SpeedtestService.defaultPingUrl);
  bool _showCustomUrls = false;
  int _streams = 3;

  bool _probingNodes = false;
  final Map<String, double?> _nodeLatencies = {};
  final Set<String> _probedNodeIds = {};

  bool _running = false;
  bool _cancelled = false;
  SpeedtestProgress _progress = const SpeedtestProgress(phase: 'idle', progress: 0);
  StreamSubscription<SpeedtestProgress>? _sub;
  List<BenchHistoryItem> _history = const [];

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    try {
      final all = await BenchService.loadHistory();
      if (mounted) {
        setState(() => _history = all.where((e) => e.engine == 'public').toList());
      }
    } catch (_) {}
  }

  Future<void> _appendHistory(BenchHistoryItem item) async {
    final nextPublic = [item, ..._history].take(20).toList();
    if (mounted) setState(() => _history = nextPublic);
    try {
      final all = await BenchService.loadHistory();
      final benchOnly = all.where((e) => e.engine != 'public').take(20).toList();
      await BenchService.saveHistory([...nextPublic, ...benchOnly]);
    } catch (_) {}
  }

  Future<void> _deleteHistory(String id) async {
    final nextPublic = _history.where((e) => e.id != id).toList();
    setState(() => _history = nextPublic);
    final all = await BenchService.loadHistory();
    final benchOnly = all.where((e) => e.engine != 'public').toList();
    await BenchService.saveHistory([...nextPublic, ...benchOnly]);
  }

  Future<void> _clearHistory() async {
    setState(() => _history = const []);
    final all = await BenchService.loadHistory();
    final benchOnly = all.where((e) => e.engine != 'public').toList();
    await BenchService.saveHistory(benchOnly);
  }

  @override
  void dispose() {
    _cancelled = true;
    _sub?.cancel();
    _downUrlCtrl.dispose();
    _upUrlCtrl.dispose();
    _pingUrlCtrl.dispose();
    super.dispose();
  }

  void _selectPreset(SpeedtestNodePreset preset) {
    if (_running) return;
    setState(() {
      _selectedPresetId = preset.id;
      _downUrlCtrl.text = preset.downUrl;
      _upUrlCtrl.text = preset.upUrl;
      _pingUrlCtrl.text = preset.pingUrl;
    });
  }

  String _activeNodeLabel() {
    if (_selectedPresetId == 'custom') {
      final uri = Uri.tryParse(_downUrlCtrl.text.trim());
      return (uri != null && uri.host.isNotEmpty) ? uri.host : '自定义节点';
    }
    for (final p in SpeedtestService.presets) {
      if (p.id == _selectedPresetId) return p.name;
    }
    return 'Cloudflare';
  }

  Future<void> _probeAllNodes(AppController ctrl) async {
    if (_probingNodes || _running) return;
    if (ctrl.offlineMode) {
      showNotice(context, '当前处于纯离线模式，请先关闭或使用「专业打流」');
      return;
    }
    setState(() {
      _probingNodes = true;
      _nodeLatencies.clear();
      _probedNodeIds.clear();
    });
    final results = await Future.wait(
      SpeedtestService.presets.map((preset) async {
        final ms = await SpeedtestService.probeNodeLatency(
          preset.pingUrl,
          useHead: preset.useHeadForPing,
        );
        return (preset: preset, ms: ms);
      }),
    );
    if (!mounted) return;
    SpeedtestNodePreset? best;
    double bestMs = double.infinity;
    setState(() {
      for (final r in results) {
        _probedNodeIds.add(r.preset.id);
        _nodeLatencies[r.preset.id] = r.ms;
        if (r.ms != null && r.ms! < bestMs) {
          bestMs = r.ms!;
          best = r.preset;
        }
      }
      _probingNodes = false;
    });
    if (best != null) {
      _selectPreset(best!);
      showNotice(context, '已优选最低延迟节点：${best!.name}（${bestMs.toStringAsFixed(0)} ms）');
    } else {
      showNotice(context, '预设节点均未响应，可检查网络或填写自定义测速节点');
    }
  }

  void _start(AppController ctrl) {
    if (ctrl.offlineMode) {
      showNotice(context, '当前处于纯离线模式，请先关闭或使用「专业打流」');
      return;
    }
    final downUrl = _downUrlCtrl.text.trim();
    final upUrl = _upUrlCtrl.text.trim();
    final pingUrl = _pingUrlCtrl.text.trim();
    if (downUrl.isEmpty) {
      showNotice(context, '请填写有效的下载测速 URL');
      return;
    }
    final nodeLabel = _activeNodeLabel();
    _cancelled = false;
    setState(() {
      _running = true;
      _progress = const SpeedtestProgress(phase: 'latency', progress: 0.02);
    });
    _sub?.cancel();
    _sub = SpeedtestService.runPublic(
      downUrl: downUrl,
      upUrl: upUrl,
      pingUrl: pingUrl,
      downloadStreams: _streams,
      isCancelled: () => _cancelled,
    ).listen((ev) {
      if (!mounted) return;
      setState(() {
        _progress = ev;
        if (ev.done) _running = false;
      });
      if (ev.done && ev.phase == 'done' && ev.error == null && !_cancelled) {
        final dl = ev.downloadMbps ?? 0;
        final ul = ev.uploadMbps ?? 0;
        if (dl > 0 || ul > 0 || ev.latencyMs != null) {
          _appendHistory(BenchHistoryItem(
            id: '${DateTime.now().microsecondsSinceEpoch}',
            engine: 'public',
            target: nodeLabel,
            proto: 'HTTP',
            direction: ul > 0 ? '下载/上传' : '仅下载',
            streams: _streams,
            avgUpMbps: ul,
            avgDownMbps: dl,
            p95Mbps: dl,
            totalBytes: ev.totalBytes,
            durationSec: 8,
            timestampIso: DateTime.now().toIso8601String(),
            latencyMs: ev.latencyMs,
            jitterMs: ev.jitterMs,
          ));
        }
      }
    }, onError: (Object e) {
      if (!mounted) return;
      setState(() {
        _progress = SpeedtestProgress(phase: 'error', progress: 0, error: '测速失败：$e', done: true);
        _running = false;
      });
    });
  }

  void _stop() {
    _cancelled = true;
    _sub?.cancel();
    if (_running) setState(() => _running = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final p = _progress;
    final phaseLabel = switch (p.phase) {
      'latency' => '正在测延迟与抖动...',
      'download' => '正在测试下载速度...',
      'upload' => '正在测试上传速度...',
      'done' => '测速完成',
      'error' => '测速中断',
      _ => '就绪',
    };

    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 720;
        final medium = c.maxWidth >= 560;
        final tiles = [
          BenchRateTile(
            icon: Icons.download_rounded,
            label: '下载速率',
            value: p.downloadMbps != null ? p.downloadMbps!.toStringAsFixed(1) : '—',
            unit: 'Mbps',
            subtext: p.downloadMbps != null ? '${(p.downloadMbps! / 8.0).toStringAsFixed(2)} MB/s' : '等待测试',
            color: t.ok,
            active: _running && p.phase == 'download',
          ),
          BenchRateTile(
            icon: Icons.upload_rounded,
            label: '上传速率',
            value: p.uploadMbps != null ? p.uploadMbps!.toStringAsFixed(1) : '—',
            unit: 'Mbps',
            subtext: p.uploadMbps != null
                ? '${(p.uploadMbps! / 8.0).toStringAsFixed(2)} MB/s'
                : (_upUrlCtrl.text.trim().isEmpty ? '当前节点仅下载' : '等待测试'),
            color: t.chart1,
            active: _running && p.phase == 'upload',
          ),
          BenchRateTile(
            icon: Icons.network_ping_rounded,
            label: '往返延迟',
            value: p.latencyMs != null ? p.latencyMs!.toStringAsFixed(1) : '—',
            unit: 'ms',
            subtext: 'HTTP RTT 均值',
            color: t.accent,
            active: _running && p.phase == 'latency',
          ),
          BenchRateTile(
            icon: Icons.graphic_eq_rounded,
            label: '网络抖动',
            value: p.jitterMs != null ? p.jitterMs!.toStringAsFixed(1) : '—',
            unit: 'ms',
            subtext: '相邻 RTT 差均值',
            color: t.violet,
            active: _running && p.phase == 'latency',
          ),
        ];

        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: '网络测速',
              subtitle: '无广告公网 HTTP 下载 / 上传 / 延迟测速，支持多节点延迟优选与自定义 LibreSpeed',
              onBack: ctrl.closeActiveTool,
              trailing: NpGhostButton(
                label: '专业打流',
                icon: Icons.shutter_speed_rounded,
                onPressed: () => ctrl.openTool(ToolIds.bench),
              ),
            ),
            const SizedBox(height: 14),
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('测速节点：', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink2)),
                      for (final preset in SpeedtestService.presets)
                        NpFilterChip(
                          label: _probedNodeIds.contains(preset.id)
                              ? '${preset.name} · ${_nodeLatencies[preset.id] != null ? "${_nodeLatencies[preset.id]!.toStringAsFixed(0)}ms" : "超时"}'
                              : preset.name,
                          selected: _selectedPresetId == preset.id,
                          onTap: () => _selectPreset(preset),
                        ),
                      NpFilterChip(
                        label: '自定义节点',
                        selected: _selectedPresetId == 'custom',
                        onTap: () {
                          if (_running) return;
                          setState(() {
                            _selectedPresetId = 'custom';
                            _showCustomUrls = true;
                          });
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          NpDropdown<int>(
                            value: _streams,
                            height: 36,
                            items: const [(1, '单线程'), (3, '3 并发'), (6, '6 并发')],
                            onChanged: (v) => setState(() => _streams = v),
                          ),
                          NpGhostButton(
                            label: _probingNodes ? '测延迟中...' : '一键测延迟优选',
                            icon: Icons.bolt_rounded,
                            height: 36,
                            onPressed: (_probingNodes || _running) ? null : () => _probeAllNodes(ctrl),
                          ),
                          NpGhostButton(
                            label: _showCustomUrls ? '收起 URL' : '编辑节点 URL',
                            height: 36,
                            onPressed: () => setState(() => _showCustomUrls = !_showCustomUrls),
                          ),
                        ],
                      ),
                      NpCtaButton(
                        label: _running ? '停止测速' : '开始测速',
                        icon: _running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                        height: 36,
                        onPressed: _running ? _stop : () => _start(ctrl),
                      ),
                    ],
                  ),
                  if (_showCustomUrls) ...[
                    const SizedBox(height: 12),
                    Text('下载 URL（可填自建 LibreSpeed garbage.php）', style: TextStyle(fontSize: 12, color: t.muted)),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _downUrlCtrl,
                      enabled: !_running,
                      style: monoText(context, size: 12),
                      onChanged: (_) => setState(() => _selectedPresetId = 'custom'),
                    ),
                    const SizedBox(height: 10),
                    Text('上传 POST URL（留空跳过上传测试）', style: TextStyle(fontSize: 12, color: t.muted)),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _upUrlCtrl,
                      enabled: !_running,
                      style: monoText(context, size: 12),
                      onChanged: (_) => setState(() => _selectedPresetId = 'custom'),
                    ),
                    const SizedBox(height: 10),
                    Text('延迟探测 URL（可填 empty.php 或留空复用默认）', style: TextStyle(fontSize: 12, color: t.muted)),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _pingUrlCtrl,
                      enabled: !_running,
                      style: monoText(context, size: 12),
                      onChanged: (_) => setState(() => _selectedPresetId = 'custom'),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
            if (p.error != null) ...[
              NpBanner(message: p.error!, tone: NpTone.err),
              const SizedBox(height: 12),
            ],
            NpCard(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      NpPill(
                        phaseLabel,
                        tone: p.phase == 'done'
                            ? NpTone.ok
                            : (p.phase == 'error' ? NpTone.err : NpTone.accent),
                        dot: _running,
                      ),
                      Text(
                        p.totalBytes > 0
                            ? '${_activeNodeLabel()}  ·  已传输 ${formatBytes(p.totalBytes)}'
                            : _activeNodeLabel(),
                        style: monoText(context, size: 12, color: t.muted),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Center(
                    child: BenchBigRate(
                      label: p.phase == 'upload' ? '当前上传速率' : (p.phase == 'download' ? '当前下载速率' : '瞬时速率'),
                      mbps: p.currentMbps ?? 0,
                      color: p.phase == 'upload' ? t.chart1 : (p.phase == 'download' ? t.ok : t.ink),
                    ),
                  ),
                  if (_running) ...[
                    const SizedBox(height: 14),
                    LinearProgressIndicator(
                      value: p.progress.clamp(0.0, 1.0),
                      minHeight: 5,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ],
                  if (p.samplesMbps.length >= 2) ...[
                    const SizedBox(height: 14),
                    SizedBox(
                      height: 96,
                      child: CustomPaint(
                        painter: DualBenchChartPainter(upValues: const [], downValues: p.samplesMbps, t: t),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  if (wide)
                    Row(
                      children: [
                        for (var i = 0; i < tiles.length; i++) ...[
                          Expanded(child: tiles[i]),
                          if (i < tiles.length - 1) const SizedBox(width: 10),
                        ],
                      ],
                    )
                  else
                    Column(
                      children: [
                        Row(
                          children: [
                            Expanded(child: tiles[0]),
                            const SizedBox(width: 10),
                            Expanded(child: tiles[1]),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(child: tiles[2]),
                            const SizedBox(width: 10),
                            Expanded(child: tiles[3]),
                          ],
                        ),
                      ],
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  NpSectionHeader(
                    title: '公网测速历史',
                    subtitle: _history.isEmpty ? '仅记录公网 HTTP 测速，与专业打流历史独立保存' : '共 ${_history.length} 条记录（最多保留 20 条）',
                    trailing: _history.isEmpty
                        ? null
                        : NpGhostButton(label: '清空', height: 30, onPressed: _clearHistory),
                  ),
                  if (_history.isEmpty) ...[
                    const SizedBox(height: 8),
                    const NpEmptyState(
                      icon: Icons.history_rounded,
                      message: '暂无测速记录，点击上方「开始测速」后自动保存',
                    ),
                  ] else ...[
                    const SizedBox(height: 10),
                    for (var i = 0; i < _history.length; i++) ...[
                      _buildHistoryRow(context, t, _history[i]),
                      if (i < _history.length - 1) Divider(color: t.border, height: 12),
                    ],
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
            NpCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Icon(Icons.shutter_speed_rounded, size: 16, color: t.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '需要内网 / 交换机双端打流、UDP 丢包、阶梯 NDR 或 iperf3？',
                      style: TextStyle(fontSize: 12.5, color: t.muted),
                    ),
                  ),
                  NpGhostButton(
                    label: '前往专业打流 ↗',
                    height: 30,
                    onPressed: () => ctrl.openTool(ToolIds.bench),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildHistoryRow(BuildContext context, NetPulseTokens t, BenchHistoryItem item) {
    final dt = DateTime.tryParse(item.timestampIso);
    final timeStr = dt != null ? formatDateTime(dt) : item.timestampIso;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(item.target, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                  NpPill('${item.streams} 并发'),
                  if (item.latencyMs != null)
                    NpPill('${item.latencyMs!.toStringAsFixed(0)} ms', mono: true, tone: NpTone.accent),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                '$timeStr  ·  下载 ${item.avgDownMbps.toStringAsFixed(1)} Mbps'
                '${item.avgUpMbps > 0 ? "  ·  上传 ${item.avgUpMbps.toStringAsFixed(1)} Mbps" : ""}'
                '${item.jitterMs != null ? "  ·  抖动 ${item.jitterMs!.toStringAsFixed(1)} ms" : ""}',
                style: monoText(context, size: 11.5, color: t.muted),
              ),
            ],
          ),
        ),
        IconButton(
          icon: Icon(Icons.delete_outline_rounded, size: 18, color: t.muted),
          tooltip: '删除记录',
          onPressed: () => _deleteHistory(item.id),
        ),
      ],
    );
  }
}

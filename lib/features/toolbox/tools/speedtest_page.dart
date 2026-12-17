import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/models/batch3_models.dart';
import '../../../core/services/local_network_service.dart';
import '../../../core/services/speedtest_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class SpeedtestPage extends StatefulWidget {
  const SpeedtestPage({super.key});

  @override
  State<SpeedtestPage> createState() => _SpeedtestPageState();
}

class _SpeedtestPageState extends State<SpeedtestPage> {
  String _mode = 'public'; // public | lan
  // Public
  final _downUrlCtrl = TextEditingController(text: SpeedtestService.defaultDownUrl);
  final _upUrlCtrl = TextEditingController(text: SpeedtestService.defaultUpUrl);
  bool _showCustomUrls = false;
  int _streams = 3;

  // LAN peer-to-peer
  String _lanRole = 'client'; // client | server
  final _lanHostCtrl = TextEditingController();
  final _lanPortCtrl = TextEditingController(text: '5209');
  bool _lanUpload = true;
  int _lanSeconds = 8;
  LanSpeedServer? _server;
  List<String> _localIps = const [];

  // Shared run state
  bool _running = false;
  bool _cancelled = false;
  SpeedtestProgress _progress = const SpeedtestProgress(phase: 'idle', progress: 0);
  StreamSubscription<SpeedtestProgress>? _sub;

  @override
  void initState() {
    super.initState();
    _loadLocalIps();
  }

  Future<void> _loadLocalIps() async {
    final ifaces = await LocalNetworkService.listInterfaces();
    final ips = ifaces
        .where((i) => i.isActive && !i.isLoopback && !i.isTunnel)
        .expand((i) => i.ipv4)
        .toList();
    if (mounted) setState(() => _localIps = ips);
  }

  @override
  void dispose() {
    _cancelled = true;
    _sub?.cancel();
    _server?.close();
    _downUrlCtrl.dispose();
    _upUrlCtrl.dispose();
    _lanHostCtrl.dispose();
    _lanPortCtrl.dispose();
    super.dispose();
  }

  void _startPublic(AppController ctrl) {
    if (ctrl.offlineMode) {
      showNotice(context, '当前处于纯离线模式，请先关闭或使用「局域网互测」');
      return;
    }
    _cancelled = false;
    setState(() {
      _running = true;
      _progress = const SpeedtestProgress(phase: 'latency', progress: 0.02);
    });
    _sub?.cancel();
    _sub = SpeedtestService.runPublic(
      downUrl: _downUrlCtrl.text,
      upUrl: _upUrlCtrl.text,
      downloadStreams: _streams,
      isCancelled: () => _cancelled,
    ).listen((ev) {
      if (!mounted) return;
      setState(() {
        _progress = ev;
        if (ev.done) _running = false;
      });
    });
  }

  void _startLanClient() {
    _cancelled = false;
    final port = int.tryParse(_lanPortCtrl.text.trim()) ?? 5209;
    setState(() {
      _running = true;
      _progress = SpeedtestProgress(phase: _lanUpload ? 'upload' : 'download', progress: 0.02);
    });
    _sub?.cancel();
    _sub = SpeedtestService.runLanClient(
      host: _lanHostCtrl.text,
      port: port,
      upload: _lanUpload,
      durationSeconds: _lanSeconds,
      isCancelled: () => _cancelled,
    ).listen((ev) {
      if (!mounted) return;
      setState(() {
        _progress = ev;
        if (ev.done) _running = false;
      });
    });
  }

  void _stop() {
    _cancelled = true;
    _sub?.cancel();
    setState(() => _running = false);
  }

  Future<void> _toggleServer() async {
    if (_server != null) {
      await _server!.close();
      if (mounted) setState(() => _server = null);
      return;
    }
    final port = int.tryParse(_lanPortCtrl.text.trim()) ?? 5209;
    try {
      final s = await SpeedtestService.startLanServer(port: port);
      s.onStatsChanged = () {
        if (mounted) setState(() {});
      };
      if (mounted) {
        setState(() => _server = s);
      } else {
        await s.close();
      }
    } catch (e) {
      if (mounted) showNotice(context, '启动服务端失败：$e');
    }
  }

  String _phaseLabel(String p) => switch (p) {
        'latency' => '正在测延迟与抖动...',
        'download' => '正在测试下载速度...',
        'upload' => '正在测试上传速度...',
        'done' => '测速完成',
        'error' => '测速中断',
        _ => '就绪',
      };

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final p = _progress;

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: '网络测速 / 局域网互测',
              subtitle: '无广告 HTTP 公网测速（支持自建 LibreSpeed 节点），以及两台 NetPulse 设备的局域网真实 TCP 吞吐互测',
              onBack: ctrl.closeActiveTool,
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: NpSegmented<String>(
                  value: _mode,
                  items: const [
                    ('public', '公网测速'),
                    ('lan', '局域网双端互测'),
                  ],
                  onChanged: (v) {
                    if (_running) _stop();
                    setState(() {
                      _mode = v;
                      _progress = const SpeedtestProgress(phase: 'idle', progress: 0);
                    });
                  },
                ),
              ),
            ),
            const SizedBox(height: 14),

            if (_mode == 'public')
              _buildPublicCard(context, ctrl, t)
            else
              _buildLanCard(context, t),

            if (_mode == 'public' || _lanRole == 'client') ...[
              const SizedBox(height: 14),
              if (p.error != null) ...[
                NpBanner(message: p.error!, tone: NpTone.err),
                const SizedBox(height: 12),
              ],
              // Big readout card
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
                          _phaseLabel(p.phase),
                          tone: p.phase == 'done'
                              ? NpTone.ok
                              : (p.phase == 'error' ? NpTone.err : NpTone.accent),
                          dot: _running,
                        ),
                        if (p.totalBytes > 0)
                          Text('已传输 ${formatBytes(p.totalBytes)}', style: monoText(context, size: 12, color: t.muted)),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Center(
                      child: Column(
                        children: [
                          Text(
                            (p.currentMbps ?? 0).toStringAsFixed(1),
                            style: monoText(context, size: 48, weight: FontWeight.w800, color: t.ink, height: 1.05),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Mbps  ·  ${((p.currentMbps ?? 0) / 8.0).toStringAsFixed(2)} MB/s',
                            style: monoText(context, size: 13, color: t.muted),
                          ),
                        ],
                      ),
                    ),
                    if (_running) ...[
                      const SizedBox(height: 14),
                      LinearProgressIndicator(value: p.progress.clamp(0.0, 1.0), minHeight: 5, borderRadius: BorderRadius.circular(999)),
                    ],
                    if (p.samplesMbps.length >= 2) ...[
                      const SizedBox(height: 14),
                      SizedBox(
                        height: 90,
                        child: CustomPaint(painter: _SpeedSparkPainter(p.samplesMbps, t)),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Divider(color: t.border),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 16,
                      runSpacing: 10,
                      alignment: WrapAlignment.spaceAround,
                      children: [
                        _MiniMetric('延迟', p.latencyMs != null ? '${p.latencyMs!.toStringAsFixed(1)} ms' : '—'),
                        _MiniMetric('抖动', p.jitterMs != null ? '${p.jitterMs!.toStringAsFixed(1)} ms' : '—'),
                        _MiniMetric('下载', p.downloadMbps != null ? '${p.downloadMbps!.toStringAsFixed(1)} Mbps' : '—', color: t.ok),
                        _MiniMetric('上传', p.uploadMbps != null ? '${p.uploadMbps!.toStringAsFixed(1)} Mbps' : '—', color: t.chart1),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildPublicCard(BuildContext context, AppController ctrl, NetPulseTokens t) {
    return NpCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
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
                    label: _showCustomUrls ? '收起节点设置' : '自定义测速节点',
                    height: 36,
                    onPressed: () => setState(() => _showCustomUrls = !_showCustomUrls),
                  ),
                ],
              ),
              NpCtaButton(
                label: _running ? '停止测速' : '开始测速',
                icon: _running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                onPressed: _running ? _stop : () => _startPublic(ctrl),
              ),
            ],
          ),
          if (_showCustomUrls) ...[
            const SizedBox(height: 12),
            Text('下载 URL（默认 Cloudflare，可换为自建 LibreSpeed garbage.php）', style: TextStyle(fontSize: 12, color: t.muted)),
            const SizedBox(height: 6),
            TextField(controller: _downUrlCtrl, style: monoText(context, size: 12)),
            const SizedBox(height: 10),
            Text('上传 POST URL（留空跳过上传测试）', style: TextStyle(fontSize: 12, color: t.muted)),
            const SizedBox(height: 6),
            TextField(controller: _upUrlCtrl, style: monoText(context, size: 12)),
          ],
        ],
      ),
    );
  }

  Widget _buildLanCard(BuildContext context, NetPulseTokens t) {
    return NpCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: NpSegmented<String>(
                  value: _lanRole,
                  items: const [('client', '客户端（发起测速）'), ('server', '服务端（等待连接）')],
                  onChanged: (v) {
                    if (_running) _stop();
                    setState(() => _lanRole = v);
                  },
                ),
              ),
              Text('在两台设备打开 NetPulse 即可互测', style: TextStyle(fontSize: 12, color: t.muted)),
            ],
          ),
          const SizedBox(height: 12),
          if (_lanRole == 'server') ...[
            Row(
              children: [
                SizedBox(
                  width: 110,
                  child: TextField(
                    controller: _lanPortCtrl,
                    enabled: _server == null,
                    keyboardType: TextInputType.number,
                    style: monoText(context, size: 13),
                    decoration: const InputDecoration(hintText: '5209'),
                  ),
                ),
                const SizedBox(width: 8),
                NpCtaButton(
                  label: _server == null ? '启动测速服务端' : '停止服务端',
                  icon: _server == null ? Icons.play_arrow_rounded : Icons.stop_rounded,
                  onPressed: _toggleServer,
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_server != null) ...[
              NpBanner(
                title: '服务端已监听端口 :${_server!.port}',
                message: '请在另一台设备的客户端中输入下方任一局域网 IP 与端口：',
                tone: NpTone.ok,
                icon: Icons.check_circle_outline_rounded,
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: _localIps.isEmpty
                    ? [const NpPill('未检测到局域网 IPv4')]
                    : _localIps
                        .map((ip) => InkWell(
                              onTap: () => copyWithToast(context, ip),
                              child: NpPill('$ip:${_server!.port}', mono: true, tone: NpTone.accent, rounded: false),
                            ))
                        .toList(),
              ),
              const SizedBox(height: 10),
              Text(
                '当前连接数：${_server!.activeClients}  ·  累计中转：${formatBytes(_server!.totalBytesTransferred)}',
                style: monoText(context, size: 12, color: t.muted),
              ),
            ],
          ] else ...[
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _lanHostCtrl,
                    style: monoText(context, size: 13),
                    decoration: const InputDecoration(hintText: '输入服务端局域网 IP，如 192.168.1.10'),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 84,
                  child: TextField(
                    controller: _lanPortCtrl,
                    keyboardType: TextInputType.number,
                    style: monoText(context, size: 13),
                    decoration: const InputDecoration(hintText: '5209'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    NpDropdown<bool>(
                      value: _lanUpload,
                      height: 36,
                      items: const [(true, '测上传（发往服务端）'), (false, '测下载（从服务端拉取）')],
                      onChanged: (v) => setState(() => _lanUpload = v),
                    ),
                    NpDropdown<int>(
                      value: _lanSeconds,
                      height: 36,
                      items: const [(5, '5 秒'), (8, '8 秒'), (15, '15 秒')],
                      onChanged: (v) => setState(() => _lanSeconds = v),
                    ),
                  ],
                ),
                NpCtaButton(
                  label: _running ? '停止' : '开始互测',
                  icon: _running ? Icons.stop_rounded : Icons.bolt_rounded,
                  onPressed: _running ? _stop : _startLanClient,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _MiniMetric extends StatelessWidget {
  const _MiniMetric(this.label, this.value, {this.color});
  final String label;
  final String value;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Column(
      children: [
        Text(label, style: TextStyle(fontSize: 12, color: t.muted)),
        const SizedBox(height: 4),
        Text(value, style: monoText(context, size: 15, weight: FontWeight.w700, color: color ?? t.ink)),
      ],
    );
  }
}

class _SpeedSparkPainter extends CustomPainter {
  _SpeedSparkPainter(this.values, this.t);
  final List<double> values;
  final NetPulseTokens t;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    final maxV = math.max(10.0, values.reduce(math.max) * 1.15);
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = (i / (values.length - 1)) * size.width;
      final y = size.height - (values[i] / maxV).clamp(0.0, 1.0) * size.height;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    final area = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      area,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [t.ok.withValues(alpha: 0.22), t.ok.withValues(alpha: 0.0)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = t.ok
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _SpeedSparkPainter old) => true;
}

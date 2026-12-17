import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/models/batch2_models.dart';
import '../../core/services/system_info_service.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/bandwidth_math.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/platform_info.dart';
import '../../core/widgets/np_components.dart';

class TrafficView extends StatefulWidget {
  const TrafficView({super.key});

  @override
  State<TrafficView> createState() => _TrafficViewState();
}

class _TrafficViewState extends State<TrafficView> {
  Timer? _timer;
  bool _running = true;
  bool _unsupported = false;
  TrafficCounter? _baseline;
  TrafficCounter? _prev;
  final List<TrafficSample> _samples = [];
  double _peakRx = 0;
  double _peakTx = 0;
  String _source = '—';

  @override
  void initState() {
    super.initState();
    if (PlatformInfo.isIOS || PlatformInfo.isWeb) {
      _unsupported = true;
      _running = false;
    } else {
      _poll();
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (_running) _poll();
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _poll() async {
    final cur = await SystemInfoService.readTrafficCounter();
    if (!mounted) return;
    if (cur == null) {
      setState(() {
        _unsupported = true;
        _running = false;
      });
      return;
    }
    _source = cur.source;
    _baseline ??= cur;
    if (_prev != null) {
      final dt = cur.timestamp.difference(_prev!.timestamp).inMilliseconds / 1000.0;
      if (dt > 0.1) {
        final rxRate = math.max(0.0, (cur.rxBytes - _prev!.rxBytes) / dt);
        final txRate = math.max(0.0, (cur.txBytes - _prev!.txBytes) / dt);
        _peakRx = math.max(_peakRx, rxRate);
        _peakTx = math.max(_peakTx, txRate);
        _samples.add(TrafficSample(
          timestamp: cur.timestamp,
          rxBytesPerSec: rxRate,
          txBytesPerSec: txRate,
          sessionRxBytes: math.max(0, cur.rxBytes - _baseline!.rxBytes),
          sessionTxBytes: math.max(0, cur.txBytes - _baseline!.txBytes),
        ));
        if (_samples.length > 60) _samples.removeAt(0);
      }
    }
    _prev = cur;
    setState(() {});
  }

  void _reset() {
    setState(() {
      _baseline = _prev;
      _samples.clear();
      _peakRx = 0;
      _peakTx = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    if (_unsupported) {
      return const NpBanner(
        title: '当前平台不支持全局网速读取',
        message: '实时流量统计通过系统非回环网卡字节计数器差分实现，支持 macOS、Windows、Linux 与部分 Android 设备（iOS 与部分受限 Android 设备不支持）。',
        tone: NpTone.warn,
      );
    }
    final last = _samples.isEmpty ? null : _samples.last;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _SpeedCard(
              title: '实时下行 (RX)',
              value: BandwidthMath.formatSpeed(last?.rxBytesPerSec ?? 0),
              sub: '峰值 ${BandwidthMath.formatSpeed(_peakRx)}',
              color: t.ok,
            ),
            _SpeedCard(
              title: '实时上行 (TX)',
              value: BandwidthMath.formatSpeed(last?.txBytesPerSec ?? 0),
              sub: '峰值 ${BandwidthMath.formatSpeed(_peakTx)}',
              color: t.chart1,
            ),
            _SpeedCard(
              title: '本次累计下载',
              value: formatBytes(last?.sessionRxBytes ?? 0),
              sub: '数据源 $_source',
              color: t.ink,
            ),
            _SpeedCard(
              title: '本次累计上传',
              value: formatBytes(last?.sessionTxBytes ?? 0),
              sub: '非回环网卡合计',
              color: t.ink,
            ),
          ],
        ),
        const SizedBox(height: 14),
        NpCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('实时速率曲线（最近 60 秒）', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: t.ink)),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(width: 8, height: 3, color: t.ok),
                          const SizedBox(width: 4),
                          Text('下行', style: TextStyle(fontSize: 12, color: t.muted)),
                          const SizedBox(width: 8),
                          Container(width: 8, height: 3, color: t.chart1),
                          const SizedBox(width: 4),
                          Text('上行', style: TextStyle(fontSize: 12, color: t.muted)),
                        ],
                      ),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      NpGhostButton(
                        label: _running ? '暂停' : '继续',
                        height: 30,
                        onPressed: () => setState(() => _running = !_running),
                      ),
                      const SizedBox(width: 6),
                      NpGhostButton(label: '清零', height: 30, onPressed: _reset),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 200,
                child: CustomPaint(painter: _TrafficPainter(_samples, t)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SpeedCard extends StatelessWidget {
  const _SpeedCard({required this.title, required this.value, required this.sub, required this.color});
  final String title;
  final String value;
  final String sub;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return SizedBox(
      width: 210,
      child: NpCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: TextStyle(fontSize: 12, color: t.muted)),
            const SizedBox(height: 6),
            Text(value, style: monoText(context, size: 20, weight: FontWeight.w800, color: color)),
            const SizedBox(height: 2),
            Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: t.muted)),
          ],
        ),
      ),
    );
  }
}

class _TrafficPainter extends CustomPainter {
  _TrafficPainter(this.samples, this.t);
  final List<TrafficSample> samples;
  final NetPulseTokens t;

  @override
  void paint(Canvas canvas, Size size) {
    const padL = 68.0;
    const padR = 12.0;
    const padT = 12.0;
    const padB = 14.0;
    final cw = size.width - padL - padR;
    final ch = size.height - padT - padB;
    if (cw <= 0 || ch <= 0) return;

    var maxV = 10240.0; // min 10 KB/s scale
    for (final s in samples) {
      maxV = math.max(maxV, math.max(s.rxBytesPerSec, s.txBytesPerSec));
    }
    maxV *= 1.2;

    double yAt(double v) => padT + ch - (v / maxV).clamp(0, 1) * ch;
    final grid = Paint()..color = t.chartGrid..strokeWidth = 1;
    for (final v in [0.0, maxV * 0.5, maxV]) {
      final y = yAt(v);
      canvas.drawLine(Offset(padL, y), Offset(size.width - padR, y), grid);
      final tp = TextPainter(
        text: TextSpan(text: BandwidthMath.formatSpeed(v), style: kMonoStyle.copyWith(fontSize: 12, color: t.muted)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(padL - 6 - tp.width, y - tp.height / 2));
    }

    if (samples.length < 2) return;
    double xAt(int i) => padL + (i / 59.0) * cw;
    final offset = 60 - samples.length;

    void drawLine(double Function(TrafficSample) pick, Color color, bool fill) {
      final path = Path();
      for (var i = 0; i < samples.length; i++) {
        final x = xAt(i + offset);
        final y = yAt(pick(samples[i]));
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      if (fill) {
        final area = Path.from(path)
          ..lineTo(xAt(samples.length - 1 + offset), padT + ch)
          ..lineTo(xAt(offset), padT + ch)
          ..close();
        canvas.drawPath(
          area,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [color.withValues(alpha: 0.2), color.withValues(alpha: 0.0)],
            ).createShader(Rect.fromLTWH(0, padT, size.width, ch)),
        );
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..strokeWidth = 2
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round,
      );
    }

    drawLine((s) => s.rxBytesPerSec, t.ok, true);
    drawLine((s) => s.txBytesPerSec, t.chart1, false);
  }

  @override
  bool shouldRepaint(covariant _TrafficPainter old) => true;
}

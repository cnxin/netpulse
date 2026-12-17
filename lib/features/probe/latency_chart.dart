import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/models/network_models.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/formatters.dart';

/// High-DPI interactive latency line/area chart matching the approved prototype.
class LatencyChart extends StatefulWidget {
  const LatencyChart({super.key, required this.samples});
  final List<ProbeSample> samples;

  @override
  State<LatencyChart> createState() => _LatencyChartState();
}

class _LatencyChartState extends State<LatencyChart> {
  int? _hoverIdx;
  double? _hoverX;

  void _updateHover(Offset localPos, double width, int count) {
    if (count == 0) return;
    const padL = 46.0;
    const padR = 14.0;
    final cw = math.max(1.0, width - padL - padR);
    final ratio = ((localPos.dx - padL) / cw).clamp(0.0, 1.0);
    final idx = (ratio * math.max(0, count - 1)).round();
    setState(() {
      _hoverIdx = idx;
      _hoverX = localPos.dx;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final visible = widget.samples.length > 40
        ? widget.samples.sublist(widget.samples.length - 40)
        : widget.samples;

    return LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth;
        final hovered = (_hoverIdx != null && _hoverIdx! < visible.length)
            ? visible[_hoverIdx!]
            : null;
        return MouseRegion(
          onHover: (e) => _updateHover(e.localPosition, w, visible.length),
          onExit: (_) => setState(() {
            _hoverIdx = null;
            _hoverX = null;
          }),
          child: GestureDetector(
            onTapDown: (d) => _updateHover(d.localPosition, w, visible.length),
            child: Stack(
              children: [
                SizedBox(
                  width: w,
                  height: 220,
                  child: CustomPaint(
                    painter: _LatencyPainter(
                      samples: visible,
                      tokens: t,
                      hoverIdx: _hoverIdx,
                    ),
                  ),
                ),
                if (hovered != null && _hoverX != null)
                  Positioned(
                    top: 6,
                    left: (_hoverX! - 90).clamp(8.0, math.max(8.0, w - 210)),
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: t.ctaBg,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          _tooltipText(hovered),
                          style: kMonoStyle.copyWith(fontSize: 12, color: t.ctaFg),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _tooltipText(ProbeSample s) {
    final time = formatTimeHms(s.timestamp);
    return switch (s.status) {
      ProbeStatus.ok => '#${s.seq} · $time · ${s.rttMs?.toStringAsFixed(1)} ms',
      ProbeStatus.rst => '#${s.seq} · $time · RST (${s.rttMs?.toStringAsFixed(1)} ms)',
      ProbeStatus.timeout => '#${s.seq} · $time · 超时',
      ProbeStatus.unreachable => '#${s.seq} · $time · 不可达',
      ProbeStatus.error => '#${s.seq} · $time · 错误',
    };
  }
}

class _LatencyPainter extends CustomPainter {
  _LatencyPainter({
    required this.samples,
    required this.tokens,
    this.hoverIdx,
  });

  final List<ProbeSample> samples;
  final NetPulseTokens tokens;
  final int? hoverIdx;

  @override
  void paint(Canvas canvas, Size size) {
    const padL = 46.0;
    const padR = 14.0;
    const padT = 14.0;
    const padB = 22.0;
    final cw = size.width - padL - padR;
    final ch = size.height - padT - padB;
    if (cw <= 0 || ch <= 0) return;

    final valid = samples.where((s) => s.rttMs != null).map((s) => s.rttMs!).toList();
    final maxVal = valid.isEmpty ? 60.0 : valid.reduce(math.max);
    final yMax = math.max(120.0, ((maxVal * 1.25) / 50.0).ceil() * 50.0);

    double yAt(double v) => padT + ch - (v.clamp(0, yMax) / yMax) * ch;
    double xAt(int i) => samples.length <= 1 ? padL : padL + (i / (samples.length - 1)) * cw;

    final gridPaint = Paint()
      ..color = tokens.chartGrid
      ..strokeWidth = 1;

    // Gridlines
    for (final v in [0.0, yMax * 0.5, yMax]) {
      final y = yAt(v);
      canvas.drawLine(Offset(padL, y), Offset(size.width - padR, y), gridPaint);
      _drawText(canvas, '${v.round()}ms', Offset(padL - 6, y), tokens.muted, alignRight: true);
    }

    // Threshold dashed lines (100ms warn, 200ms err)
    for (final (v, col, lbl) in [
      (100.0, tokens.warn, '100ms'),
      (200.0, tokens.err, '200ms'),
    ]) {
      if (v < yMax) {
        final y = yAt(v);
        _drawDashed(canvas, Offset(padL, y), Offset(size.width - padR, y), col.withValues(alpha: 0.55));
        _drawText(canvas, lbl, Offset(size.width - padR, y - 9), col, alignRight: true);
      }
    }

    if (samples.isEmpty) return;

    // Area + line segments broken by timeouts/errors
    final linePaint = Paint()
      ..color = tokens.chart1
      ..strokeWidth = 2.2
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;

    var seg = <Offset>[];
    void flush() {
      if (seg.isEmpty) return;
      if (seg.length > 1) {
        final area = Path()..moveTo(seg.first.dx, padT + ch);
        for (final pt in seg) {
          area.lineTo(pt.dx, pt.dy);
        }
        area
          ..lineTo(seg.last.dx, padT + ch)
          ..close();
        final fill = Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [tokens.chart1.withValues(alpha: 0.22), tokens.chart1.withValues(alpha: 0.0)],
          ).createShader(Rect.fromLTWH(0, padT, size.width, ch));
        canvas.drawPath(area, fill);

        final line = Path()..moveTo(seg.first.dx, seg.first.dy);
        for (var i = 1; i < seg.length; i++) {
          line.lineTo(seg[i].dx, seg[i].dy);
        }
        canvas.drawPath(line, linePaint);
      }
      seg = [];
    }

    for (var i = 0; i < samples.length; i++) {
      final s = samples[i];
      if (s.rttMs == null) {
        flush();
      } else {
        seg.add(Offset(xAt(i), yAt(s.rttMs!)));
      }
    }
    flush();

    // Loss bars and RST markers
    for (var i = 0; i < samples.length; i++) {
      final s = samples[i];
      final x = xAt(i);
      if (s.status == ProbeStatus.timeout || s.status == ProbeStatus.unreachable || s.status == ProbeStatus.error) {
        canvas.drawRect(
          Rect.fromLTWH(x - 3, padT, 6, ch),
          Paint()..color = tokens.err.withValues(alpha: 0.18),
        );
        canvas.drawCircle(Offset(x, padT + 6), 3.5, Paint()..color = tokens.err);
      } else if (s.status == ProbeStatus.rst && s.rttMs != null) {
        canvas.drawCircle(Offset(x, yAt(s.rttMs!)), 3.2, Paint()..color = tokens.warn);
      }
    }

    // Latest live dot
    final lastIdx = samples.length - 1;
    final last = samples[lastIdx];
    if (last.rttMs != null) {
      final pt = Offset(xAt(lastIdx), yAt(last.rttMs!));
      canvas.drawCircle(pt, 7, Paint()..color = tokens.chart1.withValues(alpha: 0.25));
      canvas.drawCircle(pt, 3.5, Paint()..color = tokens.chart1);
    }

    // X-axis sequence labels
    _drawText(canvas, '#${samples.first.seq}', Offset(padL, size.height - 9), tokens.muted);
    _drawText(canvas, '#${samples.last.seq}', Offset(size.width - padR, size.height - 9), tokens.muted, alignRight: true);

    // Hover guide
    if (hoverIdx != null && hoverIdx! < samples.length) {
      final hx = xAt(hoverIdx!);
      _drawDashed(canvas, Offset(hx, padT), Offset(hx, padT + ch), tokens.chart1.withValues(alpha: 0.45));
    }
  }

  void _drawDashed(Canvas canvas, Offset a, Offset b, Color color) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1;
    final total = (b - a).distance;
    const dash = 4.0;
    const gap = 4.0;
    var cur = 0.0;
    final dir = (b - a) / total;
    while (cur < total) {
      final next = math.min(cur + dash, total);
      canvas.drawLine(a + dir * cur, a + dir * next, p);
      cur += dash + gap;
    }
  }

  void _drawText(Canvas canvas, String text, Offset anchor, Color color, {bool alignRight = false}) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: kMonoStyle.copyWith(fontSize: 12, color: color),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final dx = alignRight ? anchor.dx - tp.width : anchor.dx;
    tp.paint(canvas, Offset(dx, anchor.dy - tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _LatencyPainter old) => true;
}

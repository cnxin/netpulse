import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/models/network_models.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/formatters.dart';

class LatencySeries {
  const LatencySeries({
    required this.label,
    required this.color,
    required this.samples,
  });

  final String label;
  final Color color;
  final List<ProbeSample> samples;
}

/// High-DPI interactive latency line/area chart supporting primary + optional comparison series.
class LatencyChart extends StatefulWidget {
  const LatencyChart({
    super.key,
    required this.samples,
    this.extraSeries = const [],
  });

  final List<ProbeSample> samples;
  final List<LatencySeries> extraSeries;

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
    final visibleExtra = widget.extraSeries
        .map((s) => LatencySeries(
              label: s.label,
              color: s.color,
              samples: s.samples.length > 40
                  ? s.samples.sublist(s.samples.length - 40)
                  : s.samples,
            ))
        .toList();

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
                      extraSeries: visibleExtra,
                      tokens: t,
                      hoverIdx: _hoverIdx,
                    ),
                  ),
                ),
                if (hovered != null && _hoverX != null)
                  Positioned(
                    top: 6,
                    left: (_hoverX! - 100).clamp(8.0, math.max(8.0, w - 230)),
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: t.ctaBg,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _tooltipText(hovered),
                              style: kMonoStyle.copyWith(fontSize: 12, color: t.ctaFg),
                            ),
                            for (final es in visibleExtra)
                              if (_hoverIdx! < es.samples.length)
                                Text(
                                  '${es.label}: ${es.samples[_hoverIdx!].rttMs != null ? "${es.samples[_hoverIdx!].rttMs!.toStringAsFixed(1)} ms" : "超时"}',
                                  style: kMonoStyle.copyWith(fontSize: 12, color: t.ctaFg.withValues(alpha: 0.85)),
                                ),
                          ],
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
    required this.extraSeries,
    required this.tokens,
    this.hoverIdx,
  });

  final List<ProbeSample> samples;
  final List<LatencySeries> extraSeries;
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

    final allVals = <double>[
      for (final s in samples) if (s.rttMs != null) s.rttMs!,
      for (final es in extraSeries)
        for (final s in es.samples) if (s.rttMs != null) s.rttMs!,
    ];
    final maxVal = allVals.isEmpty ? 60.0 : allVals.reduce(math.max);
    final yMax = math.max(120.0, ((maxVal * 1.25) / 50.0).ceil() * 50.0);

    final maxLen = math.max(
      samples.length,
      extraSeries.fold<int>(0, (m, e) => math.max(m, e.samples.length)),
    );
    double yAt(double v) => padT + ch - (v.clamp(0, yMax) / yMax) * ch;
    double xAt(int i, int len) => len <= 1 ? padL : padL + (i / (len - 1)) * cw;

    final gridPaint = Paint()
      ..color = tokens.chartGrid
      ..strokeWidth = 1;

    for (final v in [0.0, yMax * 0.5, yMax]) {
      final y = yAt(v);
      canvas.drawLine(Offset(padL, y), Offset(size.width - padR, y), gridPaint);
      _drawText(canvas, '${v.round()}ms', Offset(padL - 6, y), tokens.muted, alignRight: true);
    }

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

    if (maxLen == 0) return;

    void drawSeries(List<ProbeSample> list, Color color, bool fill) {
      if (list.isEmpty) return;
      final linePaint = Paint()
        ..color = color
        ..strokeWidth = fill ? 2.2 : 1.7
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round;

      var seg = <Offset>[];
      void flush() {
        if (seg.isEmpty) return;
        if (seg.length > 1) {
          if (fill) {
            final area = Path()..moveTo(seg.first.dx, padT + ch);
            for (final pt in seg) {
              area.lineTo(pt.dx, pt.dy);
            }
            area
              ..lineTo(seg.last.dx, padT + ch)
              ..close();
            final fillPaint = Paint()
              ..shader = LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [color.withValues(alpha: 0.22), color.withValues(alpha: 0.0)],
              ).createShader(Rect.fromLTWH(0, padT, size.width, ch));
            canvas.drawPath(area, fillPaint);
          }
          final line = Path()..moveTo(seg.first.dx, seg.first.dy);
          for (var i = 1; i < seg.length; i++) {
            line.lineTo(seg[i].dx, seg[i].dy);
          }
          canvas.drawPath(line, linePaint);
        }
        seg = [];
      }

      final offset = maxLen - list.length;
      for (var i = 0; i < list.length; i++) {
        final s = list[i];
        if (s.rttMs == null) {
          flush();
        } else {
          seg.add(Offset(xAt(i + offset, maxLen), yAt(s.rttMs!)));
        }
      }
      flush();
    }

    // Draw comparison series underneath primary
    for (final es in extraSeries) {
      drawSeries(es.samples, es.color, false);
    }
    drawSeries(samples, tokens.chart1, true);

    // Primary loss markers
    final primaryOffset = maxLen - samples.length;
    for (var i = 0; i < samples.length; i++) {
      final s = samples[i];
      final x = xAt(i + primaryOffset, maxLen);
      if (s.status == ProbeStatus.timeout ||
          s.status == ProbeStatus.unreachable ||
          s.status == ProbeStatus.error) {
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
    if (samples.isNotEmpty && samples.last.rttMs != null) {
      final pt = Offset(xAt(maxLen - 1, maxLen), yAt(samples.last.rttMs!));
      canvas.drawCircle(pt, 7, Paint()..color = tokens.chart1.withValues(alpha: 0.25));
      canvas.drawCircle(pt, 3.5, Paint()..color = tokens.chart1);
    }

    if (samples.isNotEmpty) {
      _drawText(canvas, '#${samples.first.seq}', Offset(padL, size.height - 9), tokens.muted);
      _drawText(canvas, '#${samples.last.seq}', Offset(size.width - padR, size.height - 9), tokens.muted, alignRight: true);
    }

    if (hoverIdx != null && hoverIdx! < maxLen) {
      final hx = xAt(hoverIdx!, maxLen);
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
      text: TextSpan(text: text, style: kMonoStyle.copyWith(fontSize: 12, color: color)),
      textDirection: TextDirection.ltr,
    )..layout();
    final dx = alignRight ? anchor.dx - tp.width : anchor.dx;
    tp.paint(canvas, Offset(dx, anchor.dy - tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _LatencyPainter old) => true;
}

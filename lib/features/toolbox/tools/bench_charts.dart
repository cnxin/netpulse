import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

/// Shared throughput readout, compact metric tiles, log box, and dual-series area chart
/// reused by both [SpeedtestPage] (public HTTP) and [BenchPage] (dual-end / iperf3).

class BenchBigRate extends StatelessWidget {
  const BenchBigRate({
    super.key,
    required this.label,
    required this.mbps,
    required this.color,
    this.size = 42,
  });

  final String label;
  final double mbps;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Column(
      children: [
        Text(label, style: TextStyle(fontSize: 12, color: t.muted)),
        const SizedBox(height: 2),
        Text(
          mbps.toStringAsFixed(1),
          style: monoText(context, size: size, weight: FontWeight.w800, color: color, height: 1.05),
        ),
        const SizedBox(height: 2),
        Text(
          'Mbps  ·  ${(mbps / 8.0).toStringAsFixed(2)} MB/s',
          style: monoText(context, size: 12.5, color: t.muted),
        ),
      ],
    );
  }
}

/// LibreSpeed-style single-metric card tile (download / upload / latency / jitter).
class BenchRateTile extends StatelessWidget {
  const BenchRateTile({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.unit,
    this.subtext,
    this.color,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final String unit;
  final String? subtext;
  final Color? color;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final accent = color ?? t.ink;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: t.surface2,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: active ? accent.withValues(alpha: 0.7) : t.border,
          width: active ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: color ?? t.muted),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.muted),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (active)
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                child: Text(
                  value,
                  style: monoText(context, size: 22, weight: FontWeight.w800, color: accent, height: 1.05),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 4),
              Text(unit, style: monoText(context, size: 11.5, color: t.muted)),
            ],
          ),
          if (subtext != null) ...[
            const SizedBox(height: 3),
            Text(
              subtext!,
              style: monoText(context, size: 11, color: t.muted),
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }
}

class BenchLegendDot extends StatelessWidget {
  const BenchLegendDot({super.key, required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 5),
        Text(label, style: TextStyle(fontSize: 11.5, color: t.muted)),
      ],
    );
  }
}

class BenchCommandCopyBox extends StatelessWidget {
  const BenchCommandCopyBox({super.key, required this.label, required this.command});
  final String label;
  final String command;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: t.surface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: t.border),
      ),
      child: Row(
        children: [
          NpPill(label),
          const SizedBox(width: 8),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SelectableText(command, style: monoText(context, size: 12, color: t.ink)),
            ),
          ),
          const SizedBox(width: 6),
          InkWell(
            onTap: () => copyWithToast(context, command),
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(Icons.copy_rounded, size: 16, color: t.muted),
            ),
          ),
        ],
      ),
    );
  }
}

class BenchLogBox extends StatelessWidget {
  const BenchLogBox({super.key, required this.lines, required this.placeholder});
  final List<String> lines;
  final String placeholder;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 80, maxHeight: 240),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: t.logBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: t.border),
      ),
      child: SingleChildScrollView(
        child: SelectableText(
          lines.isEmpty ? placeholder : lines.join('\n'),
          style: monoText(context, size: 11.5, color: lines.isEmpty ? t.muted : t.ink, height: 1.4),
        ),
      ),
    );
  }
}

class BenchMiniMetric extends StatelessWidget {
  const BenchMiniMetric(this.label, this.value, {super.key, this.color});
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
        Text(value, style: monoText(context, size: 14, weight: FontWeight.w700, color: color ?? t.ink)),
      ],
    );
  }
}

class DualBenchChartPainter extends CustomPainter {
  DualBenchChartPainter({
    required this.upValues,
    required this.downValues,
    required this.t,
  });

  final List<double> upValues;
  final List<double> downValues;
  final NetPulseTokens t;

  @override
  void paint(Canvas canvas, Size size) {
    final all = [...upValues, ...downValues];
    if (all.isEmpty) return;
    final maxV = math.max(10.0, all.reduce(math.max) * 1.15);

    final gridPaint = Paint()
      ..color = t.chartGrid
      ..strokeWidth = 1;
    for (final frac in const [0.25, 0.5, 0.75, 1.0]) {
      final y = size.height * (1 - frac);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    void drawSeries(List<double> values, Color color) {
      if (values.length < 2) return;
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
            colors: [color.withValues(alpha: 0.18), color.withValues(alpha: 0.0)],
          ).createShader(Offset.zero & size),
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..strokeWidth = 2
          ..style = PaintingStyle.stroke,
      );
    }

    drawSeries(downValues, t.ok);
    drawSeries(upValues, t.chart1);
  }

  @override
  bool shouldRepaint(covariant DualBenchChartPainter old) => true;
}

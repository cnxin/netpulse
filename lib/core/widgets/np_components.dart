import 'package:material_ui/material_ui.dart';

import '../models/network_models.dart';
import '../theme/app_tokens.dart';
import '../utils/formatters.dart';

enum NpTone { muted, accent, ok, warn, err, violet }

class NpBrandMark extends StatelessWidget {
  const NpBrandMark({super.key, this.size = 36});
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: t.ctaBg,
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: CustomPaint(
        painter: _BrandPulsePainter(t.ctaFg),
      ),
    );
  }
}

class _BrandPulsePainter extends CustomPainter {
  _BrandPulsePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final ring = Paint()
      ..color = color.withValues(alpha: 0.32)
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.065;
    canvas.drawCircle(c, size.width * 0.36, ring);

    final pulse = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.085
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final p = Path()
      ..moveTo(size.width * 0.18, size.height * 0.54)
      ..lineTo(size.width * 0.35, size.height * 0.54)
      ..lineTo(size.width * 0.45, size.height * 0.31)
      ..lineTo(size.width * 0.56, size.height * 0.69)
      ..lineTo(size.width * 0.66, size.height * 0.50)
      ..lineTo(size.width * 0.82, size.height * 0.50);
    canvas.drawPath(p, pulse);
  }

  @override
  bool shouldRepaint(covariant _BrandPulsePainter old) => old.color != color;
}

(Color bg, Color fg, Color border) toneColors(NetPulseTokens t, NpTone tone) {
  return switch (tone) {
    NpTone.ok => (t.okSoft, t.ok, t.okBorder),
    NpTone.warn => (t.warnSoft, t.warn, t.warnBorder),
    NpTone.err => (t.errSoft, t.err, t.errBorder),
    NpTone.accent => (t.accentSoft, t.accent, t.accentBorder),
    NpTone.violet => (t.violetSoft, t.violet, Colors.transparent),
    NpTone.muted => (t.surface2, t.muted, t.border),
  };
}

NpTone toneForStep(StepStatus status) => switch (status) {
      StepStatus.ok => NpTone.ok,
      StepStatus.warn => NpTone.warn,
      StepStatus.fail => NpTone.err,
      StepStatus.pending => NpTone.accent,
      StepStatus.skipped => NpTone.muted,
    };

class NpPill extends StatelessWidget {
  const NpPill(
    this.text, {
    super.key,
    this.tone = NpTone.muted,
    this.mono = false,
    this.rounded = true,
    this.dot = false,
    this.tooltip,
    this.padding,
  });

  final String text;
  final NpTone tone;
  final bool mono;
  final bool rounded;
  final bool dot;
  final String? tooltip;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final (bg, fg, bd) = toneColors(t, tone);
    final child = Container(
      padding: padding ?? const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(rounded ? 999 : 6),
        border: Border.all(color: bd),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: (mono ? kMonoStyle : const TextStyle()).copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: fg,
                height: 1.2,
              ),
            ),
          ),
        ],
      ),
    );
    if (tooltip != null && tooltip!.isNotEmpty) {
      return Tooltip(message: tooltip!, child: child);
    }
    return child;
  }
}

class NpCard extends StatelessWidget {
  const NpCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.radius = 16,
    this.soft = false,
    this.color,
    this.borderColor,
    this.gradient,
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool soft;
  final Color? color;
  final Color? borderColor;
  final Gradient? gradient;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final inner = onTap == null
        ? Padding(padding: padding, child: child)
        : InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(radius),
            hoverColor: t.surfaceHover.withValues(alpha: 0.6),
            child: Padding(padding: padding, child: child),
          );
    if (gradient != null) {
      return Container(
        decoration: BoxDecoration(
          gradient: gradient,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: borderColor ?? t.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(type: MaterialType.transparency, child: inner),
      );
    }
    return Material(
      color: color ?? (soft ? t.surface2 : t.surface),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(color: borderColor ?? t.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: inner,
    );
  }
}

class NpCtaButton extends StatelessWidget {
  const NpCtaButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.loading = false,
    this.height = 40,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool loading;
  final double height;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return SizedBox(
      height: height,
      child: FilledButton(
        onPressed: loading ? null : onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: t.ctaBg,
          foregroundColor: t.ctaFg,
          disabledBackgroundColor: t.ctaBg.withValues(alpha: 0.5),
          disabledForegroundColor: t.ctaFg.withValues(alpha: 0.8),
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 18),
          elevation: 0,
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (loading) ...[
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: t.ctaFg),
              ),
              const SizedBox(width: 8),
            ] else if (icon != null) ...[
              Icon(icon, size: 16),
              const SizedBox(width: 6),
            ],
            Text(label),
          ],
        ),
      ),
    );
  }
}

class NpGhostButton extends StatelessWidget {
  const NpGhostButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.height = 36,
    this.active = false,
    this.pill = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final double height;
  final bool active;
  final bool pill;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return SizedBox(
      height: height,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          backgroundColor: active ? t.accentSoft : t.surface2,
          foregroundColor: active ? t.accent : t.ink,
          side: BorderSide(color: active ? t.accentBorder : t.border),
          shape: pill
              ? const StadiumBorder()
              : RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 15),
              const SizedBox(width: 5),
            ],
            Text(label),
          ],
        ),
      ),
    );
  }
}

class NpFilterChip extends StatelessWidget {
  const NpFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.mono = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Material(
      color: selected ? t.accentSoft : t.surface2,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: selected ? t.accentBorder : Colors.transparent),
          ),
          child: Text(
            label,
            style: (mono ? kMonoStyle : const TextStyle()).copyWith(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? t.accent : t.ink2,
            ),
          ),
        ),
      ),
    );
  }
}

class NpSquircleIcon extends StatelessWidget {
  const NpSquircleIcon({
    super.key,
    required this.icon,
    this.tone = NpTone.accent,
    this.size = 40,
  });

  final IconData icon;
  final NpTone tone;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final (bg, fg, _) = toneColors(t, tone);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(size * 0.28),
      ),
      child: Icon(icon, size: size * 0.48, color: fg),
    );
  }
}

class NpCopyable extends StatelessWidget {
  const NpCopyable({
    super.key,
    required this.display,
    this.rawToCopy,
    this.toastLabel,
    this.style,
    this.maxLines = 1,
  });

  final String display;
  final String? rawToCopy;
  final String? toastLabel;
  final TextStyle? style;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final value = rawToCopy ?? display;
    return InkWell(
      onTap: value.isEmpty ? null : () => copyWithToast(context, value, label: toastLabel),
      borderRadius: BorderRadius.circular(6),
      hoverColor: t.surfaceHover,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Text(
          display,
          maxLines: maxLines,
          overflow: TextOverflow.ellipsis,
          style: style ?? monoText(context, size: 12, weight: FontWeight.w500),
        ),
      ),
    );
  }
}

class NpKeyValueRow extends StatelessWidget {
  const NpKeyValueRow({
    super.key,
    required this.label,
    required this.value,
    this.copyValue,
    this.mono = true,
    this.showDivider = true,
    this.valueColor,
    this.trailing,
  });

  final String label;
  final String value;
  final String? copyValue;
  final bool mono;
  final bool showDivider;
  final Color? valueColor;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final effectiveStyle = (mono ? monoText(context, size: 12, weight: FontWeight.w500, color: valueColor) : TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: valueColor ?? t.ink));
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: showDivider
          ? BoxDecoration(border: Border(bottom: BorderSide(color: t.border)))
          : null,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(label, style: TextStyle(fontSize: 12, color: t.muted)),
          const SizedBox(width: 12),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: trailing ??
                  (copyValue != null && copyValue!.isNotEmpty
                      ? NpCopyable(
                          display: value,
                          rawToCopy: copyValue,
                          style: effectiveStyle,
                        )
                      : SelectableText(
                          value,
                          textAlign: TextAlign.right,
                          style: effectiveStyle,
                        )),
            ),
          ),
        ],
      ),
    );
  }
}

class NpBanner extends StatelessWidget {
  const NpBanner({
    super.key,
    required this.message,
    this.title,
    this.tone = NpTone.warn,
    this.icon = Icons.info_outline_rounded,
    this.action,
  });

  final String message;
  final String? title;
  final NpTone tone;
  final IconData icon;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final (bg, fg, bd) = toneColors(t, tone);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: bd == Colors.transparent ? fg.withValues(alpha: 0.25) : bd),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: fg),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(title!, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                  ),
                Text(message, style: TextStyle(fontSize: 12, color: t.ink2, height: 1.45)),
              ],
            ),
          ),
          if (action != null) ...[
            const SizedBox(width: 8),
            action!,
          ],
        ],
      ),
    );
  }
}

class NpSectionHeader extends StatelessWidget {
  const NpSectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Container(
      padding: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 8,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink)),
              if (subtitle != null) ...[
                const SizedBox(width: 8),
                Text(subtitle!, style: TextStyle(fontSize: 12, color: t.muted)),
              ],
            ],
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class NpPageHeader extends StatelessWidget {
  const NpPageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onBack,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return LayoutBuilder(
      builder: (context, c) {
        final narrow = c.maxWidth < 560;
        final heading = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (onBack != null) ...[
              InkWell(
                onTap: onBack,
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: t.surface2,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: t.border),
                  ),
                  child: Icon(Icons.arrow_back_rounded, size: 18, color: t.ink),
                ),
              ),
              const SizedBox(width: 10),
            ],
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: t.ink, letterSpacing: -0.2)),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle!, style: TextStyle(fontSize: 12, color: t.muted)),
                  ],
                ],
              ),
            ),
          ],
        );
        if (trailing == null) return heading;
        if (narrow) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              heading,
              const SizedBox(height: 12),
              trailing!,
            ],
          );
        }
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(child: heading),
            const SizedBox(width: 12),
            trailing!,
          ],
        );
      },
    );
  }
}

class NpEmptyState extends StatelessWidget {
  const NpEmptyState({
    super.key,
    required this.message,
    this.icon = Icons.inbox_outlined,
    this.action,
  });

  final String message;
  final IconData icon;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 32, color: t.muted.withValues(alpha: 0.7)),
            const SizedBox(height: 10),
            Text(message, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: t.muted)),
            if (action != null) ...[
              const SizedBox(height: 14),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

class NpDropdown<T> extends StatelessWidget {
  const NpDropdown({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
    this.height = 40,
    this.mono = false,
  });

  final T value;
  final List<(T value, String label)> items;
  final ValueChanged<T> onChanged;
  final double height;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: t.surface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: t.border),
      ),
      alignment: Alignment.center,
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isDense: true,
          dropdownColor: t.surface,
          borderRadius: BorderRadius.circular(12),
          icon: Icon(Icons.keyboard_arrow_down_rounded, size: 18, color: t.muted),
          style: (mono ? kMonoStyle : const TextStyle()).copyWith(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: t.ink,
          ),
          items: items
              .map((e) => DropdownMenuItem<T>(
                    value: e.$1,
                    child: Text(e.$2, overflow: TextOverflow.ellipsis),
                  ))
              .toList(),
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }
}

class NpSegmented<T> extends StatelessWidget {
  const NpSegmented({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final T value;
  final List<(T value, String label)> items;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: t.surface2,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: t.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: items.map((item) {
          final active = item.$1 == value;
          return GestureDetector(
            onTap: () => onChanged(item.$1),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: active ? t.surface : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
                boxShadow: active
                    ? [BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 4, offset: const Offset(0, 1))]
                    : null,
              ),
              child: Text(
                item.$2,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: active ? t.ink : t.muted,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

IconData iconForDeviceKind(String kind) => switch (kind) {
      'router' => Icons.router_rounded,
      'laptop' => Icons.laptop_mac_rounded,
      'desktop' => Icons.desktop_windows_rounded,
      'server' => Icons.dns_rounded,
      'phone' => Icons.smartphone_rounded,
      'cpu' => Icons.memory_rounded,
      'printer' => Icons.print_rounded,
      'tv' => Icons.tv_rounded,
      _ => Icons.devices_other_rounded,
    };

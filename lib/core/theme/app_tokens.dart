import 'package:material_ui/material_ui.dart';

/// Scoped design tokens matching the approved NetPulse prototype
/// (UI Notes airy light mode + deep-navy teal monitoring dark mode).
@immutable
class NetPulseTokens extends ThemeExtension<NetPulseTokens> {
  const NetPulseTokens({
    required this.canvas,
    required this.sidebar,
    required this.surface,
    required this.surface2,
    required this.surfaceHover,
    required this.border,
    required this.borderStrong,
    required this.ink,
    required this.ink2,
    required this.muted,
    required this.ctaBg,
    required this.ctaFg,
    required this.accent,
    required this.accentSoft,
    required this.accentBorder,
    required this.ok,
    required this.okSoft,
    required this.okBorder,
    required this.warn,
    required this.warnSoft,
    required this.warnBorder,
    required this.err,
    required this.errSoft,
    required this.errBorder,
    required this.violet,
    required this.violetSoft,
    required this.heroOk,
    required this.heroWarn,
    required this.heroOff,
    required this.rowHighlight,
    required this.rowTunnel,
    required this.logBg,
    required this.chart1,
    required this.chart2,
    required this.chart3,
    required this.chartGrid,
  });

  final Color canvas;
  final Color sidebar;
  final Color surface;
  final Color surface2;
  final Color surfaceHover;
  final Color border;
  final Color borderStrong;
  final Color ink;
  final Color ink2;
  final Color muted;
  final Color ctaBg;
  final Color ctaFg;
  final Color accent;
  final Color accentSoft;
  final Color accentBorder;
  final Color ok;
  final Color okSoft;
  final Color okBorder;
  final Color warn;
  final Color warnSoft;
  final Color warnBorder;
  final Color err;
  final Color errSoft;
  final Color errBorder;
  final Color violet;
  final Color violetSoft;
  final List<Color> heroOk;
  final List<Color> heroWarn;
  final List<Color> heroOff;
  final Color rowHighlight;
  final Color rowTunnel;
  final Color logBg;
  final Color chart1;
  final Color chart2;
  final Color chart3;
  final Color chartGrid;

  static const light = NetPulseTokens(
    canvas: Color(0xFFF5F7FA),
    sidebar: Color(0xFFFFFFFF),
    surface: Color(0xFFFFFFFF),
    surface2: Color(0xFFF1F3F7),
    surfaceHover: Color(0xFFEAEFF5),
    border: Color(0xFFE5E9F0),
    borderStrong: Color(0xFFD2D8E3),
    ink: Color(0xFF1A1F29),
    ink2: Color(0xFF475467),
    muted: Color(0xFF667085),
    ctaBg: Color(0xFF1F2329),
    ctaFg: Color(0xFFFFFFFF),
    accent: Color(0xFF2F6BFF),
    accentSoft: Color(0xFFEBF1FF),
    accentBorder: Color(0xFFCFE0FF),
    ok: Color(0xFF059669),
    okSoft: Color(0xFFECFDF5),
    okBorder: Color(0xFFA7F3D0),
    warn: Color(0xFFD97706),
    warnSoft: Color(0xFFFFFBEB),
    warnBorder: Color(0xFFFDE68A),
    err: Color(0xFFDC2626),
    errSoft: Color(0xFFFEF2F2),
    errBorder: Color(0xFFFECACA),
    violet: Color(0xFF6D28D9),
    violetSoft: Color(0xFFF5F3FF),
    heroOk: [Color(0xFFEBFDFB), Color(0xFFEFF5FF), Color(0xFFF4EFFF)],
    heroWarn: [Color(0xFFFFFBEB), Color(0xFFFFF7ED), Color(0xFFFEF2F2)],
    heroOff: [Color(0xFFF3F4F6), Color(0xFFF8FAFC), Color(0xFFEEF2F7)],
    rowHighlight: Color(0xFFF2F6FF),
    rowTunnel: Color(0xFFF8F6FF),
    logBg: Color(0xFFF8F9FB),
    chart1: Color(0xFF2F6BFF),
    chart2: Color(0xFF059669),
    chart3: Color(0xFF8B5CF6),
    chartGrid: Color(0x100F172A),
  );

  static const dark = NetPulseTokens(
    canvas: Color(0xFF090F1D),
    sidebar: Color(0xFF0D1526),
    surface: Color(0xFF121C31),
    surface2: Color(0xFF182540),
    surfaceHover: Color(0xFF203154),
    border: Color(0xFF1E2E4E),
    borderStrong: Color(0xFF2D436F),
    ink: Color(0xFFF1F5F9),
    ink2: Color(0xFFCBD5E1),
    muted: Color(0xFF94A3B8),
    ctaBg: Color(0xFF00D8B8),
    ctaFg: Color(0xFF04211C),
    accent: Color(0xFF38BDF8),
    accentSoft: Color(0xFF102A46),
    accentBorder: Color(0xFF1C4A75),
    ok: Color(0xFF00D8B8),
    okSoft: Color(0xFF092C2A),
    okBorder: Color(0xFF11524D),
    warn: Color(0xFFFBBF24),
    warnSoft: Color(0xFF2E2410),
    warnBorder: Color(0xFF594317),
    err: Color(0xFFF87171),
    errSoft: Color(0xFF31151B),
    errBorder: Color(0xFF5F2530),
    violet: Color(0xFFA78BFA),
    violetSoft: Color(0xFF1F193B),
    heroOk: [Color(0xFF09232C), Color(0xFF0F1C38), Color(0xFF1A1634)],
    heroWarn: [Color(0xFF271F0F), Color(0xFF1D1924), Color(0xFF2A141A)],
    heroOff: [Color(0xFF131B2C), Color(0xFF111827), Color(0xFF161F33)],
    rowHighlight: Color(0xFF122845),
    rowTunnel: Color(0xFF1A1A38),
    logBg: Color(0xFF0A101E),
    chart1: Color(0xFF00D8B8),
    chart2: Color(0xFF38BDF8),
    chart3: Color(0xFFA78BFA),
    chartGrid: Color(0x1894A3B8),
  );

  static NetPulseTokens of(BuildContext context) {
    return Theme.of(context).extension<NetPulseTokens>() ??
        (Theme.of(context).brightness == Brightness.dark ? dark : light);
  }

  @override
  NetPulseTokens copyWith({Color? canvas}) => this;

  @override
  NetPulseTokens lerp(ThemeExtension<NetPulseTokens>? other, double t) {
    if (other is! NetPulseTokens) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t) ?? a;
    List<Color> ll(List<Color> a, List<Color> b) =>
        List.generate(a.length, (i) => l(a[i], b[i]));
    return NetPulseTokens(
      canvas: l(canvas, other.canvas),
      sidebar: l(sidebar, other.sidebar),
      surface: l(surface, other.surface),
      surface2: l(surface2, other.surface2),
      surfaceHover: l(surfaceHover, other.surfaceHover),
      border: l(border, other.border),
      borderStrong: l(borderStrong, other.borderStrong),
      ink: l(ink, other.ink),
      ink2: l(ink2, other.ink2),
      muted: l(muted, other.muted),
      ctaBg: l(ctaBg, other.ctaBg),
      ctaFg: l(ctaFg, other.ctaFg),
      accent: l(accent, other.accent),
      accentSoft: l(accentSoft, other.accentSoft),
      accentBorder: l(accentBorder, other.accentBorder),
      ok: l(ok, other.ok),
      okSoft: l(okSoft, other.okSoft),
      okBorder: l(okBorder, other.okBorder),
      warn: l(warn, other.warn),
      warnSoft: l(warnSoft, other.warnSoft),
      warnBorder: l(warnBorder, other.warnBorder),
      err: l(err, other.err),
      errSoft: l(errSoft, other.errSoft),
      errBorder: l(errBorder, other.errBorder),
      violet: l(violet, other.violet),
      violetSoft: l(violetSoft, other.violetSoft),
      heroOk: ll(heroOk, other.heroOk),
      heroWarn: ll(heroWarn, other.heroWarn),
      heroOff: ll(heroOff, other.heroOff),
      rowHighlight: l(rowHighlight, other.rowHighlight),
      rowTunnel: l(rowTunnel, other.rowTunnel),
      logBg: l(logBg, other.logBg),
      chart1: l(chart1, other.chart1),
      chart2: l(chart2, other.chart2),
      chart3: l(chart3, other.chart3),
      chartGrid: l(chartGrid, other.chartGrid),
    );
  }
}

const TextStyle kMonoStyle = TextStyle(
  fontFamily: 'monospace',
  fontFamilyFallback: [
    'SF Mono',
    'Menlo',
    'Consolas',
    'Courier New',
    'PingFang SC',
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'Noto Sans Mono CJK SC',
    'Noto Sans CJK SC',
    'SimHei',
  ],
  fontFeatures: [FontFeature.tabularFigures()],
);

TextStyle monoText(
  BuildContext context, {
  double size = 12,
  FontWeight weight = FontWeight.w400,
  Color? color,
  double? height,
}) {
  return kMonoStyle.copyWith(
    fontSize: size,
    fontWeight: weight,
    color: color ?? NetPulseTokens.of(context).ink,
    height: height,
  );
}

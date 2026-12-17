import 'package:material_ui/material_ui.dart';

import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/regex_utils.dart';
import '../../../core/widgets/np_components.dart';

class RegexPage extends StatefulWidget {
  const RegexPage({super.key});

  @override
  State<RegexPage> createState() => _RegexPageState();
}

class _RegexPageState extends State<RegexPage> {
  final _patternCtrl = TextEditingController(text: kRegexTemplates.first.pattern);
  final _textCtrl = TextEditingController(text: kRegexTemplates.first.sample);
  final _replaceCtrl = TextEditingController(text: kRegexTemplates.first.replacement);

  bool _flagG = true;
  bool _flagI = true;
  bool _flagM = false;
  bool _flagS = false;

  @override
  void dispose() {
    _patternCtrl.dispose();
    _textCtrl.dispose();
    _replaceCtrl.dispose();
    super.dispose();
  }

  void _applyTemplate(RegexTemplate tpl) {
    setState(() {
      _patternCtrl.text = tpl.pattern;
      _textCtrl.text = tpl.sample;
      _replaceCtrl.text = tpl.replacement;
    });
  }

  List<TextSpan> _buildHighlightedSpans(
    BuildContext context,
    String text,
    List<RegexMatchInfo> matches,
  ) {
    final t = NetPulseTokens.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final palette = isDark
        ? const [
            (Color(0xFF1E3A5F), Color(0xFF93C5FD)),
            (Color(0xFF0F3D34), Color(0xFF6EE7B7)),
            (Color(0xFF453112), Color(0xFFFCD34D)),
          ]
        : const [
            (Color(0xFFDBEAFE), Color(0xFF1E40AF)),
            (Color(0xFFD1FAE5), Color(0xFF065F46)),
            (Color(0xFFFEF3C7), Color(0xFF92400E)),
          ];

    final baseStyle = monoText(context, size: 12.5, color: t.ink, height: 1.7);
    if (matches.isEmpty) return [TextSpan(text: text, style: baseStyle)];

    final spans = <TextSpan>[];
    var cursor = 0;
    for (var i = 0; i < matches.length; i++) {
      final m = matches[i];
      if (m.end <= m.start || m.start < cursor) continue;
      if (m.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, m.start), style: baseStyle));
      }
      final (bg, fg) = palette[i % palette.length];
      spans.add(TextSpan(
        text: text.substring(m.start, m.end),
        style: baseStyle.copyWith(backgroundColor: bg, color: fg, fontWeight: FontWeight.w600),
      ));
      cursor = m.end;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor), style: baseStyle));
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final result = RegexUtils.run(
      pattern: _patternCtrl.text,
      text: _textCtrl.text,
      replacement: _replaceCtrl.text,
      global: _flagG,
      caseInsensitive: _flagI,
      multiLine: _flagM,
      dotAll: _flagS,
    );

    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 780;

        final mainCol = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Pattern & flags bar
            NpCard(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text('/', style: monoText(context, size: 16, weight: FontWeight.w700, color: t.muted)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _patternCtrl,
                          style: monoText(context, size: 13),
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(hintText: '输入正则表达式...'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text('/', style: monoText(context, size: 16, weight: FontWeight.w700, color: t.muted)),
                      const SizedBox(width: 8),
                      _FlagBtn(label: 'g', tooltip: '全局匹配', active: _flagG, onTap: () => setState(() => _flagG = !_flagG)),
                      const SizedBox(width: 4),
                      _FlagBtn(label: 'i', tooltip: '忽略大小写', active: _flagI, onTap: () => setState(() => _flagI = !_flagI)),
                      const SizedBox(width: 4),
                      _FlagBtn(label: 'm', tooltip: '多行模式', active: _flagM, onTap: () => setState(() => _flagM = !_flagM)),
                      const SizedBox(width: 4),
                      _FlagBtn(label: 's', tooltip: '点号匹配换行', active: _flagS, onTap: () => setState(() => _flagS = !_flagS)),
                    ],
                  ),
                  if (result.error != null) ...[
                    const SizedBox(height: 10),
                    NpBanner(message: result.error!, tone: NpTone.err),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),

            // Editable test text + highlighted result + replacement
            NpCard(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('待匹配文本（可直接粘贴编辑）', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink)),
                      if (_textCtrl.text.isNotEmpty)
                        InkWell(
                          onTap: () => setState(() => _textCtrl.clear()),
                          child: Text('清空', style: TextStyle(fontSize: 12, color: t.muted)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _textCtrl,
                    maxLines: 4,
                    style: monoText(context, size: 12.5),
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(hintText: '粘贴测试文本...'),
                  ),
                  const SizedBox(height: 14),
                  Text('匹配高亮结果', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink)),
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: t.logBg,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: t.border),
                    ),
                    child: SelectableText.rich(
                      TextSpan(children: _buildHighlightedSpans(context, _textCtrl.text, result.matches)),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(r'替换预览（支持 $1 / $2 / $&）', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink)),
                      InkWell(
                        onTap: () => copyWithToast(context, result.replaced, label: '已复制替换结果'),
                        child: Text('复制结果', style: TextStyle(fontSize: 12, color: t.accent)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _replaceCtrl,
                    style: monoText(context, size: 12.5),
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(hintText: r'替换模板，如 $1****$3'),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: t.logBg,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: t.border),
                    ),
                    child: SelectableText(
                      result.replaced,
                      style: monoText(context, size: 12.5, color: t.ink2, height: 1.6),
                    ),
                  ),
                ],
              ),
            ),

            if (result.matches.isNotEmpty) ...[
              const SizedBox(height: 14),
              NpCard(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Text('捕获组明细', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink)),
                        const SizedBox(width: 8),
                        NpPill('${result.matches.length}${result.truncated ? '+' : ''}', mono: true),
                      ],
                    ),
                    const SizedBox(height: 6),
                    for (var i = 0; i < result.matches.length && i < 30; i++)
                      Builder(
                        builder: (_) {
                          final m = result.matches[i];
                          final groups = <String>[];
                          for (var g = 0; g < m.groups.length; g++) {
                            if (m.groups[g] != null) groups.add('\$${g + 1}=${m.groups[g]}');
                          }
                          final detail = groups.isEmpty ? m.text : '${m.text}  [${groups.join(', ')}]';
                          return NpKeyValueRow(
                            label: '#${i + 1} @${m.start}',
                            value: detail,
                            copyValue: m.text,
                            showDivider: i < result.matches.length - 1 && i < 29,
                          );
                        },
                      ),
                    if (result.matches.length > 30)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          '仅展示前 30 条明细（共 ${result.matches.length} 处命中）',
                          style: TextStyle(fontSize: 12, color: t.muted),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        );

        final tplCard = NpCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('常用模板', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: t.ink)),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final tpl in kRegexTemplates)
                    NpGhostButton(
                      label: tpl.name,
                      height: 30,
                      onPressed: () => _applyTemplate(tpl),
                    ),
                ],
              ),
            ],
          ),
        );

        return ListView(
          padding: npPagePadding(c.maxWidth, maxContentWidth: 1120),
          children: [
            NpPageHeader(
              title: '正则表达式测试器',
              subtitle: '实时高亮匹配、捕获组拆解、替换预览与常用网络/开发模板库',
              onBack: ctrl.closeActiveTool,
              trailing: NpPill(
                result.error != null
                    ? '语法错误'
                    : '命中 ${result.matches.length}${result.truncated ? '+' : ''} 处',
                tone: result.error != null ? NpTone.err : NpTone.ok,
              ),
            ),
            const SizedBox(height: 18),
            if (wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: mainCol),
                  const SizedBox(width: 14),
                  SizedBox(width: 232, child: tplCard),
                ],
              )
            else ...[
              mainCol,
              const SizedBox(height: 14),
              tplCard,
            ],
          ],
        );
      },
    );
  }
}

class _FlagBtn extends StatelessWidget {
  const _FlagBtn({
    required this.label,
    required this.tooltip,
    required this.active,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 28,
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? t.accentSoft : t.surface2,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: active ? t.accentBorder : t.border),
          ),
          child: Text(
            label,
            style: monoText(
              context,
              size: 12.5,
              weight: FontWeight.w700,
              color: active ? t.accent : t.muted,
            ),
          ),
        ),
      ),
    );
  }
}

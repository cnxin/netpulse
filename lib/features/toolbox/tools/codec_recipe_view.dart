import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/codec_recipe_engine.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

/// CyberChef-lite composable codec recipe pipeline panel (v2.7.0).
class CodecRecipeView extends StatefulWidget {
  const CodecRecipeView({super.key, this.initialInput});

  final String? initialInput;

  @override
  State<CodecRecipeView> createState() => _CodecRecipeViewState();
}

class _CodecRecipeViewState extends State<CodecRecipeView> {
  final _inCtrl = TextEditingController(
    text: 'eyJhcHAiOiJOZXRQdWxzZSIsInZlcnNpb24iOiIyLjcuMCIsIm1vZGUiOiJvZmZsaW5lIn0%3D',
  );
  List<RecipeStep> _steps = CodecRecipeEngine.presets.first.steps.toList();
  List<SavedRecipe> _saved = const [];
  String _nextOp = 'b64_dec';
  bool _autoRun = true;
  int _seq = 1;
  late RecipeRunResult _result;

  @override
  void initState() {
    super.initState();
    if (widget.initialInput != null && widget.initialInput!.isNotEmpty) {
      _inCtrl.text = widget.initialInput!;
    }
    _result = CodecRecipeEngine.run(_inCtrl.text, _steps);
    unawaited(_loadSaved());
  }

  @override
  void didUpdateWidget(CodecRecipeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialInput != null &&
        widget.initialInput!.isNotEmpty &&
        widget.initialInput != oldWidget.initialInput) {
      _inCtrl.text = widget.initialInput!;
      _recompute();
    }
  }

  @override
  void dispose() {
    _inCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSaved() async {
    final list = await CodecRecipeStore.load();
    if (mounted) setState(() => _saved = list);
  }

  void _recompute({bool force = false}) {
    if (!_autoRun && !force) {
      setState(() {});
      return;
    }
    setState(() => _result = CodecRecipeEngine.run(_inCtrl.text, _steps));
  }

  void _addStep(String op) {
    _steps = [
      ..._steps,
      RecipeStep(
        id: 'st_${_seq++}_${DateTime.now().microsecondsSinceEpoch}',
        op: op,
        params: Map<String, String>.from(CodecRecipeEngine.defaultParamsFor(op)),
      ),
    ];
    _recompute();
  }

  void _updateStep(int i, RecipeStep next) {
    final copy = List<RecipeStep>.from(_steps);
    copy[i] = next;
    _steps = copy;
    _recompute();
  }

  void _moveStep(int i, int delta) {
    final j = i + delta;
    if (j < 0 || j >= _steps.length) return;
    final copy = List<RecipeStep>.from(_steps);
    final item = copy.removeAt(i);
    copy.insert(j, item);
    _steps = copy;
    _recompute();
  }

  void _removeStep(int i) {
    final copy = List<RecipeStep>.from(_steps)..removeAt(i);
    _steps = copy;
    _recompute();
  }

  Future<void> _saveCurrentRecipe() async {
    if (_steps.isEmpty) {
      showNotice(context, '请先添加至少一个步骤');
      return;
    }
    final nameCtrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('保存配方'),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: '配方名称', hintText: '例如：解包告警载荷'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, nameCtrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    nameCtrl.dispose();
    if (name == null || name.isEmpty || !mounted) return;
    final item = SavedRecipe(
      id: 'rec_${DateTime.now().microsecondsSinceEpoch}',
      name: name,
      steps: List<RecipeStep>.from(_steps),
    );
    final next = [item, ..._saved];
    setState(() => _saved = next);
    await CodecRecipeStore.save(next);
    if (mounted) showNotice(context, '已保存配方「$name」');
  }

  Future<void> _deleteSaved(SavedRecipe r) async {
    final next = _saved.where((e) => e.id != r.id).toList();
    setState(() => _saved = next);
    await CodecRecipeStore.save(next);
    if (mounted) showNotice(context, '已删除配方「${r.name}」');
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('配方管道（CyberChef 风格）', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink)),
                Text('按顺序串行执行多个离线编解码步骤，实时查看每一步字节数与报错定位', style: TextStyle(fontSize: 12, color: t.muted)),
              ],
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                NpFilterChip(
                  label: '自动执行',
                  selected: _autoRun,
                  onTap: () {
                    setState(() => _autoRun = !_autoRun);
                    if (_autoRun) _recompute(force: true);
                  },
                ),
                if (!_autoRun)
                  NpCtaButton(label: '执行管道', height: 32, onPressed: () => _recompute(force: true)),
                NpGhostButton(label: '保存配方', icon: Icons.bookmark_add_outlined, height: 32, onPressed: () => unawaited(_saveCurrentRecipe())),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Presets & saved recipes
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('预设：', style: TextStyle(fontSize: 11.5, color: t.muted)),
            for (final p in CodecRecipeEngine.presets)
              NpFilterChip(
                label: p.name,
                selected: false,
                onTap: () {
                  _steps = p.steps.map((s) => s.copyWith(id: '${s.id}_${_seq++}')).toList();
                  _recompute(force: true);
                },
              ),
          ],
        ),
        if (_saved.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('已保存：', style: TextStyle(fontSize: 11.5, color: t.muted)),
              for (final r in _saved)
                InputChip(
                  label: Text(r.name, style: const TextStyle(fontSize: 11.5)),
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    _steps = r.steps.map((s) => s.copyWith(id: '${s.id}_${_seq++}')).toList();
                    _recompute(force: true);
                  },
                  onDeleted: () => unawaited(_deleteSaved(r)),
                ),
            ],
          ),
        ],
        const SizedBox(height: 14),

        // Input
        Text('输入文本', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink2)),
        const SizedBox(height: 6),
        TextField(
          controller: _inCtrl,
          maxLines: 4,
          style: kMonoStyle.copyWith(fontSize: 12),
          onChanged: (_) => _recompute(),
          decoration: const InputDecoration(hintText: '粘贴待处理的原始字符串…'),
        ),
        const SizedBox(height: 14),

        // Add step bar
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('流水线步骤 (${_steps.length})', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: t.ink)),
            NpDropdown<String>(
              value: _nextOp,
              height: 34,
              items: kRecipeOps.map((m) => (m.id, '[${m.category}] ${m.label}')).toList(),
              onChanged: (v) => setState(() => _nextOp = v),
            ),
            NpGhostButton(label: '添加步骤', icon: Icons.add_rounded, height: 34, onPressed: () => _addStep(_nextOp)),
            if (_steps.isNotEmpty)
              NpGhostButton(
                label: '清空步骤',
                height: 34,
                onPressed: () {
                  _steps = [];
                  _recompute(force: true);
                },
              ),
          ],
        ),
        const SizedBox(height: 10),

        if (_steps.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: t.surface2,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: t.border),
            ),
            child: Text('暂无步骤（输出将直接等于输入）。请从上方下拉框添加步骤或点选预设。', style: TextStyle(fontSize: 12, color: t.muted)),
          )
        else
          for (var i = 0; i < _steps.length; i++) _buildStepRow(t, i),

        const SizedBox(height: 14),

        // Output
        if (_result.error != null) ...[
          NpBanner(tone: NpTone.err, icon: Icons.error_outline_rounded, message: _result.error!),
          const SizedBox(height: 8),
        ],
        Wrap(
          spacing: 8,
          runSpacing: 6,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '输出结果（${formatBytes(_result.traces.isEmpty ? _inCtrl.text.length : _result.traces.last.byteLength)}）',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink2),
            ),
            Wrap(
              spacing: 6,
              children: [
                NpGhostButton(
                  label: '回填输入',
                  icon: Icons.north_rounded,
                  height: 30,
                  onPressed: () {
                    _inCtrl.text = _result.output;
                    _recompute(force: true);
                  },
                ),
                NpGhostButton(
                  label: '复制输出',
                  icon: Icons.copy_rounded,
                  height: 30,
                  onPressed: () => copyWithToast(context, _result.output, label: '已复制管道输出'),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 6),
        Container(
          width: double.infinity,
          constraints: const BoxConstraints(minHeight: 80, maxHeight: 280),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: t.logBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _result.ok ? t.border : t.err),
          ),
          child: SingleChildScrollView(
            child: SelectableText(
              _result.output.isEmpty ? '（空）' : _result.output,
              style: kMonoStyle.copyWith(fontSize: 12, color: t.ink, height: 1.4),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStepRow(NetPulseTokens t, int i) {
    final step = _steps[i];
    final trace = i < _result.traces.length ? _result.traces[i] : null;
    final hasErr = trace?.error != null;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: hasErr ? t.errSoft : t.surface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: hasErr ? t.err : t.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Checkbox(
                value: step.enabled,
                visualDensity: VisualDensity.compact,
                onChanged: (v) => _updateStep(i, step.copyWith(enabled: v == true)),
              ),
              NpPill('#${i + 1}', mono: true),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  recipeOpLabel(step.op),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: step.enabled ? t.ink : t.muted,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (trace != null)
                NpPill(
                  hasErr ? '失败' : formatBytes(trace.byteLength),
                  mono: true,
                  tone: hasErr ? NpTone.err : NpTone.ok,
                ),
              IconButton(
                tooltip: '上移',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.arrow_upward_rounded, size: 16),
                onPressed: i == 0 ? null : () => _moveStep(i, -1),
              ),
              IconButton(
                tooltip: '下移',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.arrow_downward_rounded, size: 16),
                onPressed: i == _steps.length - 1 ? null : () => _moveStep(i, 1),
              ),
              IconButton(
                tooltip: '删除',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.close_rounded, size: 16, color: t.err),
                onPressed: () => _removeStep(i),
              ),
            ],
          ),
          ..._buildStepParams(step, i),
        ],
      ),
    );
  }

  List<Widget> _buildStepParams(RecipeStep step, int i) {
    void setParam(String k, String v) {
      final p = Map<String, String>.from(step.params)..[k] = v;
      _updateStep(i, step.copyWith(params: p));
    }

    switch (step.op) {
      case 'b64_enc':
        return [
          Padding(
            padding: const EdgeInsets.only(left: 12, top: 4),
            child: NpFilterChip(
              label: 'Base64URL 安全字符',
              selected: step.params['urlSafe'] == '1',
              onTap: () => setParam('urlSafe', step.params['urlSafe'] == '1' ? '0' : '1'),
            ),
          ),
        ];
      case 'hex_enc':
        return [
          Padding(
            padding: const EdgeInsets.only(left: 12, top: 4),
            child: NpDropdown<String>(
              value: step.params['sep'] ?? ' ',
              height: 30,
              items: const [(' ', '空格分隔'), ('none', '无分隔符'), (':', '冒号分隔')],
              onChanged: (v) => setParam('sep', v),
            ),
          ),
        ];
      case 'hash':
        return [
          Padding(
            padding: const EdgeInsets.only(left: 12, top: 4),
            child: NpDropdown<String>(
              value: step.params['algo'] ?? 'SHA-256',
              height: 30,
              mono: true,
              items: const [
                ('MD5', 'MD5'),
                ('SHA-1', 'SHA-1'),
                ('SHA-256', 'SHA-256'),
                ('SHA-512', 'SHA-512'),
              ],
              onChanged: (v) => setParam('algo', v),
            ),
          ),
        ];
      case 'case_op':
        return [
          Padding(
            padding: const EdgeInsets.only(left: 12, top: 4),
            child: NpDropdown<String>(
              value: step.params['mode'] ?? 'trim',
              height: 30,
              items: const [
                ('trim', '去除首尾空白'),
                ('upper', '全部大写'),
                ('lower', '全部小写'),
                ('reverse', '字符反转'),
              ],
              onChanged: (v) => setParam('mode', v),
            ),
          ),
        ];
      case 'lines_op':
        return [
          Padding(
            padding: const EdgeInsets.only(left: 12, top: 4),
            child: NpDropdown<String>(
              value: step.params['mode'] ?? 'sort_unique',
              height: 30,
              items: const [
                ('unique', '去重（保持顺序）'),
                ('sort', '排序'),
                ('sort_unique', '去重并排序'),
                ('drop_empty', '移除空行'),
                ('count', '统计非空行数'),
              ],
              onChanged: (v) => setParam('mode', v),
            ),
          ),
        ];
      case 'regex_extract':
        return [
          Padding(
            padding: const EdgeInsets.only(left: 12, top: 6),
            child: TextFormField(
              key: ValueKey('${step.id}_pat'),
              initialValue: step.params['pattern'] ?? '',
              style: kMonoStyle.copyWith(fontSize: 12),
              decoration: const InputDecoration(isDense: true, labelText: '正则模式'),
              onChanged: (v) => setParam('pattern', v),
            ),
          ),
        ];
      case 'regex_replace':
        return [
          Padding(
            padding: const EdgeInsets.only(left: 12, top: 6),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                SizedBox(
                  width: 220,
                  child: TextFormField(
                    key: ValueKey('${step.id}_rp'),
                    initialValue: step.params['pattern'] ?? '',
                    style: kMonoStyle.copyWith(fontSize: 12),
                    decoration: const InputDecoration(isDense: true, labelText: '查找正则'),
                    onChanged: (v) => setParam('pattern', v),
                  ),
                ),
                SizedBox(
                  width: 180,
                  child: TextFormField(
                    key: ValueKey('${step.id}_rr'),
                    initialValue: step.params['replacement'] ?? '',
                    style: kMonoStyle.copyWith(fontSize: 12),
                    decoration: const InputDecoration(isDense: true, labelText: '替换为'),
                    onChanged: (v) => setParam('replacement', v),
                  ),
                ),
              ],
            ),
          ),
        ];
      default:
        return const [];
    }
  }
}

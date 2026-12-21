import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/config_diff_engine.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/text_encoding.dart';
import '../../../core/widgets/np_components.dart';

class ConfigDiffPage extends StatefulWidget {
  const ConfigDiffPage({super.key});

  @override
  State<ConfigDiffPage> createState() => _ConfigDiffPageState();
}

class _ConfigDiffPageState extends State<ConfigDiffPage> {
  static const int _maxFileBytes = 10 * 1024 * 1024;
  static const double _estRowHeight = 26.0;

  static const _sampleBefore =
      '# Last updated 2026-12-01 00:00:00\n'
      'sysname CORE-SW-01\n'
      '#\n'
      'vlan batch 10 20\n'
      '#\n'
      'interface GigabitEthernet0/0/1\n'
      ' description Uplink-Old\n'
      ' port link-type trunk\n'
      ' port trunk allow-pass vlan 10 20\n'
      ' mtu 1500\n'
      '#\n'
      'ip route-static 0.0.0.0 0.0.0.0 10.0.0.254\n'
      'return';

  static const _sampleAfter =
      '# Last updated 2026-12-18 12:00:00\n'
      'sysname CORE-SW-01\n'
      '#\n'
      'vlan batch 10 20 30\n'
      '#\n'
      'interface GigabitEthernet0/0/1\n'
      ' description Uplink-Core-01\n'
      ' port link-type trunk\n'
      ' port trunk allow-pass vlan 10 20 30\n'
      ' mtu 9000\n'
      '#\n'
      'ip route-static 0.0.0.0 0.0.0.0 10.0.0.1\n'
      'return';

  final _beforeCtrl = TextEditingController(text: _sampleBefore);
  final _afterCtrl = TextEditingController(text: _sampleAfter);
  final _regexCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();
  final _diffScrollCtrl = ScrollController();

  String _beforeName = 'before.cfg';
  String _afterName = 'after.cfg';
  Uint8List? _beforeRawBytes;
  Uint8List? _afterRawBytes;
  String? _beforeCharset;
  String? _afterCharset;
  bool _showInputs = true;
  bool _showAdvancedFilters = false;
  bool _syntaxColor = true;
  String _viewMode = 'auto'; // auto | split | unified
  bool _onlyChanges = false;
  bool _foldContext = true;
  final Set<int> _expandedFolds = <int>{};
  ConfigDiffOptions _opts = const ConfigDiffOptions();

  late ConfigDiffResult _diff;
  late List<VisibleDiffItem> _visible;
  int _activeChangeCursor = 0;
  int? _highlightRowIndex;
  Timer? _debounce;
  bool _consumedInitial = false;

  String _draftVendor = 'huawei';

  @override
  void initState() {
    super.initState();
    _recomputeSync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_consumedInitial) return;
    _consumedInitial = true;
    final ctrl = AppScope.of(context);
    var changed = false;
    if (ctrl.stagedDiffBefore != null) {
      _beforeCtrl.text = ctrl.stagedDiffBefore!;
      _beforeName = 'staged-before.cfg';
      ctrl.stagedDiffBefore = null;
      changed = true;
    }
    if (ctrl.stagedDiffAfter != null) {
      _afterCtrl.text = ctrl.stagedDiffAfter!;
      _afterName = 'staged-after.cfg';
      ctrl.stagedDiffAfter = null;
      changed = true;
    }
    if (changed) _recomputeSync();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _beforeCtrl.dispose();
    _afterCtrl.dispose();
    _regexCtrl.dispose();
    _searchCtrl.dispose();
    _diffScrollCtrl.dispose();
    super.dispose();
  }

  void _recomputeSync() {
    _diff = ConfigDiffEngine.compute(_beforeCtrl.text, _afterCtrl.text, opts: _opts);
    _expandedFolds.clear();
    _rebuildVisible();
    _activeChangeCursor = 0;
    _highlightRowIndex = null;
  }

  void _rebuildVisible() {
    _visible = ConfigDiffEngine.buildVisibleItems(
      _diff.rows,
      onlyChanges: _onlyChanges,
      foldContext: _foldContext,
      contextLines: 3,
      expandedFoldIds: _expandedFolds,
    );
  }

  void _scheduleRecompute() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 120), () {
      if (!mounted) return;
      setState(_recomputeSync);
    });
  }

  void _updateOpts(ConfigDiffOptions next) {
    setState(() {
      _opts = next;
      _recomputeSync();
    });
  }

  Future<void> _pickFile({required bool isBefore}) async {
    try {
      const group = XTypeGroup(
        label: '配置文件',
        extensions: ['cfg', 'txt', 'conf', 'log', 'yaml', 'yml', 'ini', 'json'],
      );
      final picked = await openFile(acceptedTypeGroups: const [group]);
      if (picked == null) return;
      final len = await picked.length();
      if (len > _maxFileBytes) {
        if (mounted) showNotice(context, '文件超过 10 MB 限制，请先裁剪后再对比');
        return;
      }
      final bytes = await picked.readAsBytes();
      final decoded = TextEncodingUtils.decodeBytes(bytes);
      if (!mounted) return;
      setState(() {
        if (isBefore) {
          _beforeRawBytes = bytes;
          _beforeCharset = decoded.charset;
          _beforeCtrl.text = decoded.text;
          _beforeName = picked.name;
        } else {
          _afterRawBytes = bytes;
          _afterCharset = decoded.charset;
          _afterCtrl.text = decoded.text;
          _afterName = picked.name;
        }
        _recomputeSync();
      });
      if (decoded.isNonUtf8) {
        showNotice(context, '已自动按 ${decoded.displayLabel} 编码载入 ${picked.name}');
      }
    } catch (e) {
      if (mounted) showNotice(context, '读取文件失败：$e');
    }
  }

  void _redecodeSide({required bool isBefore, required String charsetChoice}) {
    final raw = isBefore ? _beforeRawBytes : _afterRawBytes;
    if (raw == null) return;
    final decoded = TextEncodingUtils.decodeBytes(
      raw,
      forcedCharset: charsetChoice == 'auto' ? null : charsetChoice,
    );
    setState(() {
      if (isBefore) {
        _beforeCharset = decoded.charset;
        _beforeCtrl.text = decoded.text;
      } else {
        _afterCharset = decoded.charset;
        _afterCtrl.text = decoded.text;
      }
      _recomputeSync();
    });
    showNotice(context, '已切换为 ${decoded.displayLabel} 重新解码');
  }

  void _swapSides() {
    setState(() {
      final tmpText = _beforeCtrl.text;
      final tmpName = _beforeName;
      final tmpRaw = _beforeRawBytes;
      final tmpCs = _beforeCharset;
      _beforeCtrl.text = _afterCtrl.text;
      _beforeName = _afterName;
      _beforeRawBytes = _afterRawBytes;
      _beforeCharset = _afterCharset;
      _afterCtrl.text = tmpText;
      _afterName = tmpName;
      _afterRawBytes = tmpRaw;
      _afterCharset = tmpCs;
      _recomputeSync();
    });
  }

  void _jumpToRow(int rowIndex) {
    var visIdx = _visible.indexWhere((it) => it is DiffRowItem && it.rowIndex == rowIndex);
    if (visIdx < 0) {
      // Expand any fold covering rowIndex.
      for (final it in _visible) {
        if (it is FoldPlaceholderItem && rowIndex >= it.startRow && rowIndex <= it.endRow) {
          _expandedFolds.add(it.foldId);
        }
      }
      setState(_rebuildVisible);
      visIdx = _visible.indexWhere((it) => it is DiffRowItem && it.rowIndex == rowIndex);
    }
    if (visIdx < 0) return;
    setState(() => _highlightRowIndex = rowIndex);
    if (_diffScrollCtrl.hasClients) {
      final target = (visIdx * _estRowHeight - 80.0).clamp(0.0, _diffScrollCtrl.position.maxScrollExtent);
      _diffScrollCtrl.animateTo(target, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    }
  }

  void _stepChange(int delta) {
    final changes = _diff.changeRowIndices;
    if (changes.isEmpty) return;
    _activeChangeCursor = (_activeChangeCursor + delta) % changes.length;
    if (_activeChangeCursor < 0) _activeChangeCursor += changes.length;
    _jumpToRow(changes[_activeChangeCursor]);
  }

  Future<void> _exportHtml() async {
    final html = ConfigDiffEngine.formatHtmlReport(
      _diff,
      beforeName: _beforeName,
      afterName: _afterName,
      foldContext: _foldContext,
    );
    try {
      final loc = await getSaveLocation(suggestedName: 'netpulse-diff-report.html');
      if (loc == null) return;
      await File(loc.path).writeAsString(html, encoding: utf8);
      if (mounted) showNotice(context, '已保存离线 HTML 审计报告');
    } catch (_) {
      if (mounted) {
        await copyWithToast(context, html, label: '当前平台不支持直接保存，已复制 HTML 源码');
      }
    }
  }

  Future<void> _openRollbackDialog() async {
    var vendor = _draftVendor;
    var tab = 'patch'; // patch | rollback
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final scripts = ConfigDiffEngine.generatePatchAndRollback(_diff, vendor: vendor);
          final content = tab == 'patch' ? scripts.patch : scripts.rollback;
          return AlertDialog(
            title: const Text('增量下发 / 回滚草案'),
            content: SizedBox(
              width: 660,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const NpBanner(
                    tone: NpTone.err,
                    icon: Icons.warning_amber_rounded,
                    message: '启发式草稿：基于行级缩进与厂商否定前缀自动推导，下发前必须人工复核语法与依赖顺序，NetPulse 绝不自动执行。',
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      NpSegmented<String>(
                        value: tab,
                        items: const [('patch', '增量下发草案'), ('rollback', '回滚恢复草案')],
                        onChanged: (v) => setDlg(() => tab = v),
                      ),
                      NpDropdown<String>(
                        value: vendor,
                        height: 36,
                        items: const [
                          ('huawei', 'Huawei / USG (undo)'),
                          ('h3c', 'H3C / SecPath (undo)'),
                          ('cisco', 'Cisco IOS (no)'),
                          ('ruijie', 'Ruijie RGOS (no)'),
                          ('juniper', 'Juniper JunOS (delete)'),
                        ],
                        onChanged: (v) {
                          _draftVendor = v;
                          setDlg(() => vendor = v);
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Container(
                    constraints: const BoxConstraints(minHeight: 160, maxHeight: 360),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: NetPulseTokens.of(ctx).logBg,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: NetPulseTokens.of(ctx).border),
                    ),
                    child: SingleChildScrollView(
                      child: SelectableText(
                        content,
                        style: monoText(ctx, size: 12, height: 1.45),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('关闭')),
              FilledButton.icon(
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: Text(tab == 'patch' ? '复制下发草案' : '复制回滚草案'),
                onPressed: () => copyWithToast(ctx, content, label: '已复制草案，请人工核对后再使用'),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final searchQ = _searchCtrl.text.trim().toLowerCase();
    final matchingRows = searchQ.isEmpty
        ? const <int>[]
        : [
            for (final it in _visible)
              if (it is DiffRowItem &&
                  ((it.row.leftText?.toLowerCase().contains(searchQ) ?? false) ||
                      (it.row.rightText?.toLowerCase().contains(searchQ) ?? false)))
                it.rowIndex,
          ];

    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 760;
        final useSplit = _viewMode == 'split' || (_viewMode == 'auto' && c.maxWidth >= 820);
        final viewerH = math.max(360.0, math.min(620.0, c.maxHeight.isFinite ? c.maxHeight * 0.65 : 520.0));

        return ListView(
          padding: npPagePadding(c.maxWidth),
          children: [
            NpPageHeader(
              title: '配置对比 Diff',
              subtitle: '并排 / 统一视图、行内词级高亮、缩进块父级保留、智能去噪、大文件块对齐与离线 HTML 审计报告',
              onBack: ctrl.closeActiveTool,
              trailing: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  NpGhostButton(
                    label: '回滚草案',
                    icon: Icons.history_edu_rounded,
                    height: 32,
                    onPressed: _openRollbackDialog,
                  ),
                  PopupMenuButton<String>(
                    tooltip: '导出对比报告',
                    onSelected: (v) {
                      if (v == 'diff') {
                        copyWithToast(
                          context,
                          ConfigDiffEngine.formatUnified(_diff.rows, beforeName: _beforeName, afterName: _afterName),
                          label: '已复制 Unified Diff',
                        );
                      } else if (v == 'md') {
                        copyWithToast(
                          context,
                          ConfigDiffEngine.formatMarkdownReport(_diff, beforeName: _beforeName, afterName: _afterName),
                          label: '已复制 Markdown 审计报告',
                        );
                      } else if (v == 'html_save') {
                        _exportHtml();
                      } else if (v == 'html_copy') {
                        copyWithToast(
                          context,
                          ConfigDiffEngine.formatHtmlReport(
                            _diff,
                            beforeName: _beforeName,
                            afterName: _afterName,
                            foldContext: _foldContext,
                          ),
                          label: '已复制离线 HTML 源码',
                        );
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'diff', child: Text('复制 Unified Diff (.diff)')),
                      PopupMenuItem(value: 'md', child: Text('复制 Markdown 审计报告')),
                      PopupMenuItem(value: 'html_save', child: Text('保存离线 HTML 报告 (.html)')),
                      PopupMenuItem(value: 'html_copy', child: Text('复制离线 HTML 源码')),
                    ],
                    child: Container(
                      height: 32,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: t.surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: t.borderStrong),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.download_rounded, size: 15, color: t.ink2),
                          const SizedBox(width: 4),
                          Text('导出', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink)),
                          Icon(Icons.arrow_drop_down_rounded, size: 16, color: t.muted),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          NpGhostButton(
                            label: _showInputs ? '收起输入区' : '展开输入区',
                            icon: _showInputs ? Icons.unfold_less_rounded : Icons.unfold_more_rounded,
                            height: 30,
                            onPressed: () => setState(() => _showInputs = !_showInputs),
                          ),
                          NpGhostButton(
                            label: 'A ↔ B 互换',
                            icon: Icons.swap_horiz_rounded,
                            height: 30,
                            onPressed: _swapSides,
                          ),
                          NpGhostButton(
                            label: '打开 A',
                            icon: Icons.folder_open_rounded,
                            height: 30,
                            onPressed: () => _pickFile(isBefore: true),
                          ),
                          NpGhostButton(
                            label: '打开 B',
                            icon: Icons.folder_open_rounded,
                            height: 30,
                            onPressed: () => _pickFile(isBefore: false),
                          ),
                        ],
                      ),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          NpPill('+${_diff.added}', tone: NpTone.ok, mono: true),
                          NpPill('-${_diff.removed}', tone: NpTone.err, mono: true),
                          NpPill('~${_diff.modified}', tone: NpTone.warn, mono: true),
                          NpPill('${_diff.unchanged} 相同', mono: true),
                          if (_diff.usedBlockAlignment)
                            const NpPill('大文件块对齐', tone: NpTone.accent),
                        ],
                      ),
                    ],
                  ),
                  if (_showInputs) ...[
                    const SizedBox(height: 10),
                    if (wide)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: _buildEditor(context, t, isBefore: true, maxLines: 8)),
                          const SizedBox(width: 12),
                          Expanded(child: _buildEditor(context, t, isBefore: false, maxLines: 8)),
                        ],
                      )
                    else
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildEditor(context, t, isBefore: true, maxLines: 6),
                          const SizedBox(height: 10),
                          _buildEditor(context, t, isBefore: false, maxLines: 6),
                        ],
                      ),
                  ],
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: NpSegmented<String>(
                          value: useSplit ? 'split' : 'unified',
                          items: const [('split', '并排视图'), ('unified', '统一视图')],
                          onChanged: (v) => setState(() => _viewMode = v),
                        ),
                      ),
                      NpFilterChip(
                        label: '折叠上下文 (±3)',
                        selected: _foldContext && !_onlyChanges,
                        onTap: () => setState(() {
                          _onlyChanges = false;
                          _foldContext = !_foldContext;
                          _rebuildVisible();
                        }),
                      ),
                      NpFilterChip(
                        label: '仅看差异',
                        selected: _onlyChanges,
                        onTap: () => setState(() {
                          _onlyChanges = !_onlyChanges;
                          _rebuildVisible();
                        }),
                      ),
                      NpFilterChip(
                        label: '忽略空行',
                        selected: _opts.ignoreBlank,
                        onTap: () => _updateOpts(_opts.copyWith(ignoreBlank: !_opts.ignoreBlank)),
                      ),
                      NpFilterChip(
                        label: '忽略动态头',
                        selected: _opts.ignoreDynamicHeaders,
                        onTap: () => _updateOpts(_opts.copyWith(ignoreDynamicHeaders: !_opts.ignoreDynamicHeaders)),
                      ),
                      NpFilterChip(
                        label: '忽略注释',
                        selected: _opts.ignoreComments,
                        onTap: () => _updateOpts(_opts.copyWith(ignoreComments: !_opts.ignoreComments)),
                      ),
                      NpFilterChip(
                        label: '语法着色',
                        selected: _syntaxColor,
                        onTap: () => setState(() => _syntaxColor = !_syntaxColor),
                      ),
                      NpFilterChip(
                        label: _showAdvancedFilters ? '收起更多过滤' : '更多过滤…',
                        selected: _showAdvancedFilters,
                        onTap: () => setState(() => _showAdvancedFilters = !_showAdvancedFilters),
                      ),
                    ],
                  ),
                  if (_showAdvancedFilters) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        NpFilterChip(
                          label: '忽略纯分隔线',
                          selected: _opts.ignoreSeparators,
                          onTap: () => _updateOpts(_opts.copyWith(ignoreSeparators: !_opts.ignoreSeparators)),
                        ),
                        NpFilterChip(
                          label: '忽略多余空白',
                          selected: _opts.ignoreExtraWhitespace,
                          onTap: () => _updateOpts(_opts.copyWith(ignoreExtraWhitespace: !_opts.ignoreExtraWhitespace)),
                        ),
                        NpFilterChip(
                          label: '忽略大小写',
                          selected: _opts.ignoreCase,
                          onTap: () => _updateOpts(_opts.copyWith(ignoreCase: !_opts.ignoreCase)),
                        ),
                        NpFilterChip(
                          label: '忽略密文/口令行',
                          selected: _opts.ignoreSecrets,
                          onTap: () => _updateOpts(_opts.copyWith(ignoreSecrets: !_opts.ignoreSecrets)),
                        ),
                        SizedBox(
                          width: wide ? 260 : double.infinity,
                          child: TextField(
                            controller: _regexCtrl,
                            style: monoText(context, size: 12),
                            decoration: const InputDecoration(
                              labelText: '自定义忽略正则',
                              hintText: r'如 ^clock |^# version',
                              isDense: true,
                            ),
                            onChanged: (v) {
                              _opts = _opts.copyWith(customIgnorePattern: v);
                              _scheduleRecompute();
                            },
                          ),
                        ),
                      ],
                    ),
                    if (_diff.regexError != null) ...[
                      const SizedBox(height: 6),
                      Text(_diff.regexError!, style: TextStyle(fontSize: 11.5, color: t.err)),
                    ],
                  ],
                ],
              ),
            ),
            if (_diff.blocks.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('变更块 (${_diff.blocks.length})：', style: TextStyle(fontSize: 12, color: t.muted)),
                  for (final b in _diff.blocks.take(40))
                    InkWell(
                      onTap: () => _jumpToRow(b.firstRowIndex),
                      borderRadius: BorderRadius.circular(8),
                      child: NpPill(
                        '${b.header} (+${b.added}/-${b.removed}/~${b.modified})',
                        mono: true,
                        rounded: false,
                        tone: b.removed > 0 ? NpTone.err : (b.modified > 0 ? NpTone.warn : NpTone.ok),
                      ),
                    ),
                  if (_diff.blocks.length > 40)
                    NpPill('… 其余 ${_diff.blocks.length - 40} 块', rounded: false),
                ],
              ),
            ],
            const SizedBox(height: 10),
            NpCard(
              padding: EdgeInsets.zero,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: t.surface2,
                      borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
                      border: Border(bottom: BorderSide(color: t.border)),
                    ),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            NpGhostButton(
                              label: '上一处',
                              icon: Icons.arrow_upward_rounded,
                              height: 28,
                              onPressed: _diff.changeRowIndices.isEmpty ? null : () => _stepChange(-1),
                            ),
                            NpGhostButton(
                              label: '下一处',
                              icon: Icons.arrow_downward_rounded,
                              height: 28,
                              onPressed: _diff.changeRowIndices.isEmpty ? null : () => _stepChange(1),
                            ),
                            Text(
                              _diff.changeRowIndices.isEmpty
                                  ? '0 处差异'
                                  : '${_activeChangeCursor + 1} / ${_diff.changeRowIndices.length} 处',
                              style: monoText(context, size: 11.5, color: t.muted),
                            ),
                          ],
                        ),
                        SizedBox(
                          width: wide ? 240 : 180,
                          height: 32,
                          child: TextField(
                            controller: _searchCtrl,
                            style: monoText(context, size: 12),
                            onChanged: (_) => setState(() {}),
                            onSubmitted: (_) {
                              if (matchingRows.isNotEmpty) _jumpToRow(matchingRows.first);
                            },
                            decoration: InputDecoration(
                              hintText: '搜索差异文本...',
                              prefixIcon: const Icon(Icons.search_rounded, size: 15),
                              contentPadding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
                              isDense: true,
                              suffixText: searchQ.isEmpty ? null : '${matchingRows.length}',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_visible.isEmpty || _diff.changeRowIndices.isEmpty && _onlyChanges)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: NpEmptyState(
                        icon: Icons.check_circle_outline_rounded,
                        message: '两份配置在当前过滤规则下完全一致（无差异）',
                      ),
                    )
                  else
                    SizedBox(
                      height: viewerH,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: SelectionArea(
                              child: ListView.builder(
                                controller: _diffScrollCtrl,
                                itemCount: _visible.length,
                                itemBuilder: (ctx, idx) => _buildVisibleItem(ctx, t, _visible[idx], useSplit, searchQ),
                              ),
                            ),
                          ),
                          if (_visible.length > 8)
                            _DiffMinimap(
                              items: _visible,
                              tokens: t,
                              onJumpFraction: (frac) {
                                if (!_diffScrollCtrl.hasClients) return;
                                final off = (frac * _diffScrollCtrl.position.maxScrollExtent)
                                    .clamp(0.0, _diffScrollCtrl.position.maxScrollExtent);
                                _diffScrollCtrl.jumpTo(off);
                              },
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildEditor(BuildContext context, NetPulseTokens t, {required bool isBefore, required int maxLines}) {
    final ctrl = isBefore ? _beforeCtrl : _afterCtrl;
    final name = isBefore ? _beforeName : _afterName;
    final rawBytes = isBefore ? _beforeRawBytes : _afterRawBytes;
    final charset = isBefore ? _beforeCharset : _afterCharset;
    final label = isBefore ? '变更前 (A)' : '变更后 (B)';
    final lines = ctrl.text.isEmpty ? 0 : ctrl.text.split('\n').length;
    final csLabel = charset == null
        ? null
        : DecodedTextResult(text: '', charset: charset).displayLabel;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: t.ink2)),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '$name · $lines 行',
                style: monoText(context, size: 11, color: t.muted),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (rawBytes != null && csLabel != null) ...[
              PopupMenuButton<String>(
                tooltip: '切换文件读取编码（当前：$csLabel）',
                onSelected: (v) => _redecodeSide(isBefore: isBefore, charsetChoice: v),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'auto', child: Text('自动识别 (UTF-8 / GBK / UTF-16)')),
                  PopupMenuItem(value: 'utf-8', child: Text('UTF-8')),
                  PopupMenuItem(value: 'gbk', child: Text('GBK / GB18030')),
                  PopupMenuItem(value: 'utf-16le', child: Text('UTF-16 LE')),
                  PopupMenuItem(value: 'utf-16be', child: Text('UTF-16 BE')),
                  PopupMenuItem(value: 'latin1', child: Text('Latin-1')),
                ],
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: NpPill(
                    '$csLabel ▾',
                    tone: charset == 'gbk' ? NpTone.accent : NpTone.muted,
                    mono: true,
                  ),
                ),
              ),
              const SizedBox(width: 2),
            ],
            TextButton(
              onPressed: () {
                ctrl.clear();
                setState(() {
                  if (isBefore) {
                    _beforeName = 'before.cfg';
                    _beforeRawBytes = null;
                    _beforeCharset = null;
                  } else {
                    _afterName = 'after.cfg';
                    _afterRawBytes = null;
                    _afterCharset = null;
                  }
                  _recomputeSync();
                });
              },
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              child: const Text('清空', style: TextStyle(fontSize: 11.5)),
            ),
          ],
        ),
        TextField(
          controller: ctrl,
          maxLines: maxLines,
          style: monoText(context, size: 12),
          onChanged: (_) => _scheduleRecompute(),
          decoration: InputDecoration(hintText: isBefore ? '粘贴或打开变更前配置...' : '粘贴或打开变更后配置...'),
        ),
      ],
    );
  }

  Widget _buildVisibleItem(BuildContext context, NetPulseTokens t, VisibleDiffItem item, bool useSplit, String searchQ) {
    if (item is FoldPlaceholderItem) {
      return InkWell(
        onTap: () => setState(() {
          _expandedFolds.add(item.foldId);
          _rebuildVisible();
        }),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          color: t.surface2,
          alignment: Alignment.center,
          child: Text(
            '⋯ 点击展开隐藏的 ${item.hiddenCount} 行相同上下文 ⋯',
            style: monoText(context, size: 11.5, color: t.muted),
          ),
        ),
      );
    }
    if (item is BlockHeaderItem) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        color: t.accentSoft,
        child: Text(
          '↳ ${item.header}',
          style: monoText(context, size: 11.5, weight: FontWeight.w700, color: t.accent),
        ),
      );
    }
    final rowItem = item as DiffRowItem;
    final r = rowItem.row;
    final isFocused = _highlightRowIndex == rowItem.rowIndex;
    final searchHit = searchQ.isNotEmpty &&
        ((r.leftText?.toLowerCase().contains(searchQ) ?? false) ||
            (r.rightText?.toLowerCase().contains(searchQ) ?? false));

    if (useSplit) {
      final lBg = (r.kind == DiffRowKind.removed || r.kind == DiffRowKind.modified) ? t.errSoft : Colors.transparent;
      final rBg = (r.kind == DiffRowKind.added || r.kind == DiffRowKind.modified) ? t.okSoft : Colors.transparent;
      return Container(
        decoration: BoxDecoration(
          border: isFocused
              ? Border.symmetric(horizontal: BorderSide(color: t.accent, width: 1.5))
              : Border(bottom: BorderSide(color: t.border.withValues(alpha: 0.35), width: 0.5)),
        ),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Container(
                  color: searchHit ? t.warnSoft.withValues(alpha: 0.5) : lBg,
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 38,
                        child: Text(
                          '${r.leftLine ?? ""}',
                          textAlign: TextAlign.right,
                          style: monoText(context, size: 11, color: t.muted),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _buildLineText(
                          context,
                          t,
                          r.leftText,
                          r.leftSpans,
                          markBg: t.err.withValues(alpha: 0.28),
                          baseColor: r.kind == DiffRowKind.equal ? t.ink2 : t.ink,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              VerticalDivider(width: 1, thickness: 1, color: t.border),
              Expanded(
                child: Container(
                  color: searchHit ? t.warnSoft.withValues(alpha: 0.5) : rBg,
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 38,
                        child: Text(
                          '${r.rightLine ?? ""}',
                          textAlign: TextAlign.right,
                          style: monoText(context, size: 11, color: t.muted),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _buildLineText(
                          context,
                          t,
                          r.rightText,
                          r.rightSpans,
                          markBg: t.ok.withValues(alpha: 0.28),
                          baseColor: r.kind == DiffRowKind.equal ? t.ink2 : t.ink,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Unified view
    Widget unifiedRow({
      required Color bg,
      required Color signColor,
      required String sign,
      required int? lnA,
      required int? lnB,
      required String? text,
      required List<DiffSpan> spans,
      required Color markBg,
    }) {
      return Container(
        color: searchHit ? t.warnSoft.withValues(alpha: 0.5) : bg,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 32,
              child: Text('${lnA ?? ""}', textAlign: TextAlign.right, style: monoText(context, size: 11, color: t.muted)),
            ),
            const SizedBox(width: 4),
            SizedBox(
              width: 32,
              child: Text('${lnB ?? ""}', textAlign: TextAlign.right, style: monoText(context, size: 11, color: t.muted)),
            ),
            const SizedBox(width: 6),
            SizedBox(
              width: 12,
              child: Text(sign, style: monoText(context, size: 12, weight: FontWeight.w700, color: signColor)),
            ),
            Expanded(child: _buildLineText(context, t, text, spans, markBg: markBg, baseColor: t.ink)),
          ],
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        border: isFocused
            ? Border.symmetric(horizontal: BorderSide(color: t.accent, width: 1.5))
            : Border(bottom: BorderSide(color: t.border.withValues(alpha: 0.3), width: 0.5)),
      ),
      child: switch (r.kind) {
        DiffRowKind.equal => unifiedRow(
            bg: Colors.transparent,
            signColor: t.muted,
            sign: ' ',
            lnA: r.leftLine,
            lnB: r.rightLine,
            text: r.rightText ?? r.leftText,
            spans: const [],
            markBg: Colors.transparent,
          ),
        DiffRowKind.removed => unifiedRow(
            bg: t.errSoft,
            signColor: t.err,
            sign: '-',
            lnA: r.leftLine,
            lnB: null,
            text: r.leftText,
            spans: r.leftSpans,
            markBg: t.err.withValues(alpha: 0.28),
          ),
        DiffRowKind.added => unifiedRow(
            bg: t.okSoft,
            signColor: t.ok,
            sign: '+',
            lnA: null,
            lnB: r.rightLine,
            text: r.rightText,
            spans: r.rightSpans,
            markBg: t.ok.withValues(alpha: 0.28),
          ),
        DiffRowKind.modified => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              unifiedRow(
                bg: t.errSoft,
                signColor: t.err,
                sign: '-',
                lnA: r.leftLine,
                lnB: null,
                text: r.leftText,
                spans: r.leftSpans,
                markBg: t.err.withValues(alpha: 0.28),
              ),
              unifiedRow(
                bg: t.okSoft,
                signColor: t.ok,
                sign: '+',
                lnA: null,
                lnB: r.rightLine,
                text: r.rightText,
                spans: r.rightSpans,
                markBg: t.ok.withValues(alpha: 0.28),
              ),
            ],
          ),
      },
    );
  }

  static final RegExp _combinedSyntaxRe = RegExp(
    r'(\b\d{1,3}(?:\.\d{1,3}){3}(?:/\d{1,2})?\b)|(\b(?:interface|vlan|ip|ipv6|bgp|ospf|isis|acl|security-policy|nat-policy|nat|undo|no|delete|set|permit|deny|route-static|route|switchport|port|mtu|description|shutdown|vrf|vpn-instance|zone|security-zone|hrp|rbm|vrrp|bfd|stp|eth-trunk|hostname|sysname|router|line|user-interface|snmp-agent|snmp-server|info-center|logging|rule|action|source-address|destination-address|return|quit)\b)',
  );

  Widget _buildLineText(
    BuildContext context,
    NetPulseTokens t,
    String? text,
    List<DiffSpan> spans, {
    required Color markBg,
    required Color baseColor,
  }) {
    final baseStyle = monoText(context, size: 12, color: baseColor, height: 1.45);
    if (text == null || text.isEmpty) {
      return Text(' ', style: baseStyle);
    }
    if (spans.isNotEmpty) {
      return Text.rich(
        TextSpan(
          style: baseStyle,
          children: [
            for (final sp in spans)
              TextSpan(
                text: sp.text,
                style: sp.changed ? baseStyle.copyWith(backgroundColor: markBg, fontWeight: FontWeight.w700) : null,
              ),
          ],
        ),
      );
    }
    if (!_syntaxColor) {
      return Text(text, style: baseStyle);
    }
    final trimmed = text.trimLeft();
    if (trimmed.startsWith('!') || trimmed.startsWith('#') || trimmed.startsWith('//') || trimmed.startsWith('--')) {
      return Text(text, style: baseStyle.copyWith(color: t.muted, fontStyle: FontStyle.italic));
    }
    final children = <TextSpan>[];
    var cursor = 0;
    for (final m in _combinedSyntaxRe.allMatches(text)) {
      if (m.start > cursor) {
        children.add(TextSpan(text: text.substring(cursor, m.start)));
      }
      final isIp = m.group(1) != null;
      children.add(TextSpan(
        text: m.group(0),
        style: TextStyle(
          color: isIp ? t.violet : t.accent,
          fontWeight: isIp ? FontWeight.w600 : FontWeight.w700,
        ),
      ));
      cursor = m.end;
    }
    if (cursor < text.length) {
      children.add(TextSpan(text: text.substring(cursor)));
    }
    return Text.rich(TextSpan(style: baseStyle, children: children));
  }
}

class _DiffMinimap extends StatelessWidget {
  const _DiffMinimap({
    required this.items,
    required this.tokens,
    required this.onJumpFraction,
  });

  final List<VisibleDiffItem> items;
  final NetPulseTokens tokens;
  final ValueChanged<double> onJumpFraction;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (ctx, c) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) {
          if (c.maxHeight > 0) onJumpFraction((d.localPosition.dy / c.maxHeight).clamp(0.0, 1.0));
        },
        onVerticalDragUpdate: (d) {
          if (c.maxHeight > 0) onJumpFraction((d.localPosition.dy / c.maxHeight).clamp(0.0, 1.0));
        },
        child: Container(
          width: 14,
          decoration: BoxDecoration(
            color: tokens.surface2,
            border: Border(left: BorderSide(color: tokens.border)),
          ),
          child: CustomPaint(painter: _MinimapPainter(items: items, t: tokens)),
        ),
      ),
    );
  }
}

class _MinimapPainter extends CustomPainter {
  _MinimapPainter({required this.items, required this.t});
  final List<VisibleDiffItem> items;
  final NetPulseTokens t;

  @override
  void paint(Canvas canvas, Size size) {
    final n = items.length;
    if (n == 0 || size.height <= 0) return;
    final barH = math.max(1.5, size.height / n);
    final paintAdd = Paint()..color = t.ok;
    final paintDel = Paint()..color = t.err;
    final paintMod = Paint()..color = t.warn;
    for (var i = 0; i < n; i++) {
      final it = items[i];
      if (it is! DiffRowItem || !it.row.isChange) continue;
      final y = (i / n) * size.height;
      final p = switch (it.row.kind) {
        DiffRowKind.added => paintAdd,
        DiffRowKind.removed => paintDel,
        DiffRowKind.modified => paintMod,
        DiffRowKind.equal => paintAdd,
      };
      canvas.drawRect(Rect.fromLTWH(2, y, size.width - 4, barH), p);
    }
  }

  @override
  bool shouldRepaint(covariant _MinimapPainter old) => old.items != items || old.t != t;
}

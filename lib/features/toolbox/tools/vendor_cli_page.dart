import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/data/vendor_cli_data.dart';
import '../../../core/models/neteng_models.dart';
import '../../../core/models/terminal_models.dart';
import '../../../core/services/credential_vault.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class VendorCliPage extends StatefulWidget {
  const VendorCliPage({super.key});

  @override
  State<VendorCliPage> createState() => _VendorCliPageState();
}

class _VendorCliPageState extends State<VendorCliPage> {
  static const _kVendors = 'np_cli_vendors_v2';
  static const _kFavs = 'np_cli_favs_v2';
  static const _kCustom = 'np_cli_custom_v2';

  static const _defaultVendors = {'cisco', 'huawei', 'h3c', 'usg', 'linux'};
  static const _switchPreset = {'cisco', 'huawei', 'h3c', 'ruijie', 'juniper', 'linux'};
  static const _fwPreset = {'usg', 'secpath', 'hillstone', 'sangfor'};

  final _searchCtrl = TextEditingController();
  final Map<String, TextEditingController> _slotCtrls = {
    for (final (tok, _, _) in kCliPlaceholders) tok: TextEditingController(),
  };

  String _category = '全部';
  String _riskFilter = 'all'; // all | read | config | danger
  bool _onlyFavs = false;
  bool _showSlots = false;
  bool _showAllSlots = false;
  Set<String> _selectedVendors = Set<String>.from(_defaultVendors);
  Set<String> _favKeys = <String>{};
  List<CliEntry> _customEntries = <CliEntry>[];

  @override
  void initState() {
    super.initState();
    _loadPrefs();
  }

  Future<void> _loadPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final validIds = kCliVendors.map((v) => v.$1).toSet();
      final savedVendors = prefs.getStringList(_kVendors);
      final savedFavs = prefs.getStringList(_kFavs);
      final savedCustom = prefs.getString(_kCustom);
      if (!mounted) return;
      setState(() {
        if (savedVendors != null) {
          final filtered = savedVendors.where(validIds.contains).toSet();
          if (filtered.isNotEmpty) _selectedVendors = filtered;
        }
        if (savedFavs != null) {
          _favKeys = savedFavs.toSet();
        }
        if (savedCustom != null && savedCustom.isNotEmpty) {
          try {
            final list = jsonDecode(savedCustom) as List<dynamic>;
            _customEntries = list.whereType<Map<String, dynamic>>().map(CliEntry.fromJson).toList();
          } catch (_) {}
        }
      });
    } catch (_) {}
  }

  Future<void> _saveVendors() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_kVendors, _selectedVendors.toList());
    } catch (_) {}
  }

  Future<void> _saveFavs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_kFavs, _favKeys.toList());
    } catch (_) {}
  }

  Future<void> _saveCustom() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kCustom, jsonEncode(_customEntries.map((e) => e.toJson()).toList()));
    } catch (_) {}
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    for (final c in _slotCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, String> get _slotValues {
    final map = <String, String>{};
    for (final e in _slotCtrls.entries) {
      final v = e.value.text.trim();
      if (v.isNotEmpty) map[e.key] = v;
    }
    return map;
  }

  void _toggleFav(CliEntry entry) {
    final key = entry.stableKey;
    setState(() {
      if (_favKeys.contains(key)) {
        _favKeys.remove(key);
      } else {
        _favKeys.add(key);
      }
    });
    _saveFavs();
  }

  Future<void> _addToTerminalQuickButton({
    required CliEntry entry,
    required String vendorLabel,
    required String command,
  }) async {
    final trimmed = command.trim();
    if (trimmed.isEmpty || trimmed == '—' || trimmed.startsWith('WebUI:') || trimmed.startsWith('— (')) {
      showNotice(context, '该条目无直接 CLI 命令，未加入终端快捷按钮');
      return;
    }
    // High-risk commands omit trailing \r so the engineer must manually review and press Enter.
    final payload = entry.risk == 'danger' ? trimmed : '$trimmed\\r';
    final shortLabel = entry.task.length > 10 ? '${entry.task.substring(0, 10)}…' : entry.task;
    final group = vendorLabel.split(' ').first;
    final existing = await TerminalStore.loadQuickButtons();
    final btn = QuickButton(
      id: 'cli_${DateTime.now().microsecondsSinceEpoch}',
      group: group,
      label: shortLabel,
      command: payload,
      tone: entry.risk == 'danger' ? 'err' : (entry.risk == 'config' ? 'warn' : 'muted'),
    );
    await TerminalStore.saveQuickButtons([...existing, btn]);
    if (!mounted) return;
    showNotice(
      context,
      entry.risk == 'danger'
          ? '已加入终端快捷按钮（$group），高危命令未自动回车'
          : '已加入终端快捷按钮（$group · $shortLabel）',
    );
  }

  Future<void> _openCustomEditor([CliEntry? editing]) async {
    final taskCtrl = TextEditingController(text: editing?.task ?? '');
    final noteCtrl = TextEditingController(text: editing?.note ?? '');
    var category = editing != null && kCliCategories.contains(editing.category) && editing.category != '全部'
        ? editing.category
        : kCliCategories[1];
    var risk = editing?.risk ?? 'read';
    final cmdCtrls = {
      for (final (vid, _) in kCliVendors) vid: TextEditingController(text: editing?.commands[vid] ?? ''),
    };

    final saved = await showDialog<CliEntry>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(editing == null ? '新增自定义 CLI 命令' : '编辑自定义 CLI 命令'),
          content: SizedBox(
            width: 560,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: taskCtrl,
                    decoration: const InputDecoration(labelText: '场景 / 任务名称 *', hintText: '例如：查看核心光模块告警'),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      NpDropdown<String>(
                        value: category,
                        height: 36,
                        items: [for (final c in kCliCategories.skip(1)) (c, c)],
                        onChanged: (v) => setDlg(() => category = v),
                      ),
                      NpDropdown<String>(
                        value: risk,
                        height: 36,
                        items: const [('read', '只读巡检'), ('config', '变更配置'), ('danger', '高危操作')],
                        onChanged: (v) => setDlg(() => risk = v),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(labelText: '备注 / 注意事项（可选）'),
                  ),
                  const SizedBox(height: 12),
                  const Text('各厂商命令（至少填写 1 项，支持 <IF>/<VLAN>/<IP> 占位符）', style: TextStyle(fontSize: 12)),
                  const SizedBox(height: 8),
                  for (final (vid, vlabel) in kCliVendors) ...[
                    TextField(
                      controller: cmdCtrls[vid],
                      style: monoText(ctx, size: 12),
                      decoration: InputDecoration(labelText: vlabel, isDense: true),
                    ),
                    const SizedBox(height: 8),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                final task = taskCtrl.text.trim();
                final cmds = <String, String>{};
                for (final e in cmdCtrls.entries) {
                  final v = e.value.text.trim();
                  if (v.isNotEmpty) cmds[e.key] = v;
                }
                if (task.isEmpty || cmds.isEmpty) return;
                Navigator.of(ctx).pop(CliEntry(
                  id: editing?.id ?? 'custom_${DateTime.now().microsecondsSinceEpoch}',
                  category: category,
                  task: task,
                  risk: risk,
                  commands: cmds,
                  note: noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim(),
                  isCustom: true,
                ));
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );

    taskCtrl.dispose();
    noteCtrl.dispose();
    for (final c in cmdCtrls.values) {
      c.dispose();
    }
    if (saved == null) return;
    setState(() {
      final idx = _customEntries.indexWhere((e) => e.stableKey == saved.stableKey);
      if (idx >= 0) {
        _customEntries[idx] = saved;
      } else {
        _customEntries.insert(0, saved);
      }
    });
    await _saveCustom();
  }

  Future<void> _openImportExportDialog() async {
    final ctrl = TextEditingController(
      text: const JsonEncoder.withIndent('  ').convert(_customEntries.map((e) => e.toJson()).toList()),
    );
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('自定义命令 JSON 导入 / 导出'),
        content: SizedBox(
          width: 560,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '当前文本框展示你的全部自定义命令；可复制备份，或粘贴 JSON 数组后点击「合并导入」。',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: ctrl,
                maxLines: 12,
                style: monoText(ctx, size: 11.5),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => copyWithToast(ctx, ctrl.text, label: '已复制自定义命令 JSON'),
            child: const Text('复制 JSON'),
          ),
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('关闭')),
          FilledButton(
            onPressed: () async {
              try {
                final decoded = jsonDecode(ctrl.text.trim());
                if (decoded is! List) throw const FormatException('根节点必须是数组');
                final imported = decoded
                    .whereType<Map<String, dynamic>>()
                    .map(CliEntry.fromJson)
                    .where((e) => e.commands.isNotEmpty)
                    .toList();
                if (!mounted) return;
                setState(() {
                  for (var i = 0; i < imported.length; i++) {
                    final item = imported[i];
                    final withId = item.id != null
                        ? item
                        : CliEntry(
                            id: 'imp_${DateTime.now().microsecondsSinceEpoch}_$i',
                            category: item.category,
                            task: item.task,
                            risk: item.risk,
                            commands: item.commands,
                            note: item.note,
                            isCustom: true,
                          );
                    final idx = _customEntries.indexWhere((e) => e.stableKey == withId.stableKey);
                    if (idx >= 0) {
                      _customEntries[idx] = withId;
                    } else {
                      _customEntries.add(withId);
                    }
                  }
                });
                await _saveCustom();
                if (ctx.mounted) Navigator.of(ctx).pop();
                if (mounted) showNotice(context, '已合并导入 ${imported.length} 条自定义命令');
              } catch (e) {
                if (mounted) showNotice(context, 'JSON 格式无效：$e');
              }
            },
            child: const Text('合并导入'),
          ),
        ],
      ),
    );
    ctrl.dispose();
  }

  Future<void> _deleteCustom(CliEntry entry) async {
    setState(() {
      _customEntries.removeWhere((e) => e.stableKey == entry.stableKey);
      _favKeys.remove(entry.stableKey);
    });
    await _saveCustom();
    await _saveFavs();
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final allEntries = [..._customEntries, ...kVendorCliEntries];
    final slots = _slotValues;
    final q = _searchCtrl.text.trim().toLowerCase();

    final catCounts = <String, int>{'全部': allEntries.length};
    for (final e in allEntries) {
      catCounts[e.category] = (catCounts[e.category] ?? 0) + 1;
    }

    final filtered = allEntries.where((e) {
      if (_onlyFavs && !_favKeys.contains(e.stableKey)) return false;
      if (_category != '全部' && e.category != _category) return false;
      if (_riskFilter != 'all' && e.risk != _riskFilter) return false;
      if (q.isEmpty) return true;
      if (e.task.toLowerCase().contains(q) ||
          e.category.toLowerCase().contains(q) ||
          (e.note?.toLowerCase().contains(q) ?? false)) {
        return true;
      }
      return e.commands.values.any((c) {
        if (c.toLowerCase().contains(q)) return true;
        if (slots.isNotEmpty && applyCliPlaceholders(c, slots).toLowerCase().contains(q)) return true;
        return false;
      });
    }).toList();

    // Sort favorites to top while preserving deterministic order inside each group.
    filtered.sort((a, b) {
      final fa = _favKeys.contains(a.stableKey) ? 0 : 1;
      final fb = _favKeys.contains(b.stableKey) ? 0 : 1;
      return fa.compareTo(fb);
    });

    final activeVendors = kCliVendors.where((v) => _selectedVendors.contains(v.$1)).toList();
    final visibleSlots = _showAllSlots ? kCliPlaceholders : kCliPlaceholders.take(7).toList();

    return LayoutBuilder(
      builder: (context, c) {
        final pad = npPagePadding(c.maxWidth);
        final narrow = c.maxWidth < 560;
        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(pad.left, pad.top, pad.right, 10),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    NpPageHeader(
                      title: '多厂商 CLI 命令对照',
                      subtitle: '${kCliVendors.length} 大厂商 · ${kVendorCliEntries.length} 条内置命令（含华为 USG / 华三 SecPath / 山石 / 深信服），支持参数填槽、收藏与一键加入终端',
                      onBack: ctrl.closeActiveTool,
                      trailing: narrow
                          ? null
                          : Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                NpGhostButton(
                                  label: '新增',
                                  icon: Icons.add_rounded,
                                  height: 32,
                                  onPressed: () => _openCustomEditor(),
                                ),
                                NpGhostButton(
                                  label: 'JSON',
                                  icon: Icons.import_export_rounded,
                                  height: 32,
                                  onPressed: _openImportExportDialog,
                                ),
                              ],
                            ),
                    ),
                    if (narrow) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          NpGhostButton(
                            label: '新增命令',
                            icon: Icons.add_rounded,
                            height: 30,
                            onPressed: () => _openCustomEditor(),
                          ),
                          NpGhostButton(
                            label: '导入 / 导出 JSON',
                            icon: Icons.import_export_rounded,
                            height: 30,
                            onPressed: _openImportExportDialog,
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 12),
                    NpCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextField(
                            controller: _searchCtrl,
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.search_rounded, size: 18),
                              hintText: '搜索任务、命令或关键字，如 会话表 / hrp / rbm / 光模块 / lldp / bgp / 黑名单...',
                              suffixIcon: _searchCtrl.text.isEmpty
                                  ? null
                                  : IconButton(
                                      icon: const Icon(Icons.close_rounded, size: 18),
                                      onPressed: () => setState(_searchCtrl.clear),
                                    ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              for (final (id, lbl) in const [
                                ('all', '全部级别'),
                                ('read', '只读巡检'),
                                ('config', '变更配置'),
                                ('danger', '高危操作'),
                              ])
                                NpFilterChip(
                                  label: lbl,
                                  selected: _riskFilter == id,
                                  onTap: () => setState(() => _riskFilter = id),
                                ),
                              NpFilterChip(
                                label: _favKeys.isEmpty ? '仅看收藏' : '仅看收藏 (${_favKeys.length})',
                                selected: _onlyFavs,
                                onTap: () => setState(() => _onlyFavs = !_onlyFavs),
                              ),
                              NpFilterChip(
                                label: slots.isEmpty ? '参数填槽' : '参数填槽 (${slots.length})',
                                selected: _showSlots,
                                onTap: () => setState(() => _showSlots = !_showSlots),
                              ),
                            ],
                          ),
                          if (_showSlots) ...[
                            const SizedBox(height: 10),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: t.surface2,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: t.border),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          '填入常用参数后，整页所有匹配占位符将实时替换并直接复制：',
                                          style: TextStyle(fontSize: 11.5, color: t.muted),
                                        ),
                                      ),
                                      TextButton(
                                        onPressed: () => setState(() => _showAllSlots = !_showAllSlots),
                                        child: Text(_showAllSlots ? '精简' : '展开全部 (${kCliPlaceholders.length})', style: const TextStyle(fontSize: 11.5)),
                                      ),
                                      if (slots.isNotEmpty)
                                        TextButton(
                                          onPressed: () => setState(() {
                                            for (final c in _slotCtrls.values) {
                                              c.clear();
                                            }
                                          }),
                                          child: const Text('清空', style: TextStyle(fontSize: 11.5)),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      for (final (tok, lbl, hint) in visibleSlots)
                                        SizedBox(
                                          width: narrow ? 140 : 155,
                                          child: TextField(
                                            controller: _slotCtrls[tok],
                                            style: monoText(context, size: 12),
                                            onChanged: (_) => setState(() {}),
                                            decoration: InputDecoration(
                                              labelText: '$lbl $tok',
                                              hintText: hint,
                                              isDense: true,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final cat in kCliCategories)
                                NpFilterChip(
                                  label: cat,
                                  count: catCounts[cat] ?? 0,
                                  selected: _category == cat,
                                  onTap: () => setState(() => _category = cat),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text('对比厂商：', style: TextStyle(fontSize: 12, color: t.muted)),
                              for (final (id, label) in kCliVendors)
                                NpFilterChip(
                                  label: label,
                                  selected: _selectedVendors.contains(id),
                                  onTap: () {
                                    setState(() {
                                      if (_selectedVendors.contains(id) && _selectedVendors.length > 1) {
                                        _selectedVendors.remove(id);
                                      } else {
                                        _selectedVendors.add(id);
                                      }
                                    });
                                    _saveVendors();
                                  },
                                ),
                              NpGhostButton(
                                label: '常用交换',
                                height: 26,
                                onPressed: () {
                                  setState(() => _selectedVendors = Set<String>.from(_switchPreset));
                                  _saveVendors();
                                },
                              ),
                              NpGhostButton(
                                label: '国内防火墙',
                                height: 26,
                                onPressed: () {
                                  setState(() => _selectedVendors = Set<String>.from(_fwPreset));
                                  _saveVendors();
                                },
                              ),
                              NpGhostButton(
                                label: '全选',
                                height: 26,
                                onPressed: () {
                                  setState(() => _selectedVendors = kCliVendors.map((v) => v.$1).toSet());
                                  _saveVendors();
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '匹配 ${filtered.length} / ${allEntries.length} 条（显示 ${activeVendors.length} 家厂商${_customEntries.isNotEmpty ? " · 含 ${_customEntries.length} 条自定义" : ""}）',
                      style: TextStyle(fontSize: 12, color: t.muted),
                    ),
                  ],
                ),
              ),
            ),
            if (filtered.isEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(pad.left, 4, pad.right, pad.bottom),
                sliver: const SliverToBoxAdapter(
                  child: NpCard(child: NpEmptyState(icon: Icons.terminal_rounded, message: '未找到匹配的命令，请尝试更换关键字或筛选条件')),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(pad.left, 0, pad.right, pad.bottom),
                sliver: SliverList.builder(
                  itemCount: filtered.length,
                  itemBuilder: (context, index) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _buildEntryCard(context, t, filtered[index], activeVendors, slots, narrow),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildEntryCard(
    BuildContext context,
    NetPulseTokens t,
    CliEntry entry,
    List<(String, String)> activeVendors,
    Map<String, String> slots,
    bool narrow,
  ) {
    final isFav = _favKeys.contains(entry.stableKey);
    final (riskLabel, riskTone) = switch (entry.risk) {
      'danger' => ('高危', NpTone.err),
      'config' => ('变更', NpTone.warn),
      _ => ('只读', NpTone.ok),
    };

    return NpCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(entry.task, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
                    NpPill(riskLabel, tone: riskTone, rounded: false),
                    NpPill(entry.category, rounded: false),
                    if (entry.isCustom) const NpPill('自定义', tone: NpTone.accent, rounded: false),
                  ],
                ),
              ),
              if (entry.isCustom) ...[
                IconButton(
                  icon: Icon(Icons.edit_outlined, size: 17, color: t.muted),
                  tooltip: '编辑',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _openCustomEditor(entry),
                ),
                IconButton(
                  icon: Icon(Icons.delete_outline_rounded, size: 17, color: t.muted),
                  tooltip: '删除',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _deleteCustom(entry),
                ),
              ],
              IconButton(
                icon: Icon(
                  isFav ? Icons.star_rounded : Icons.star_border_rounded,
                  size: 19,
                  color: isFav ? t.warn : t.muted,
                ),
                tooltip: isFav ? '取消收藏' : '收藏置顶',
                visualDensity: VisualDensity.compact,
                onPressed: () => _toggleFav(entry),
              ),
            ],
          ),
          if (entry.risk == 'danger') ...[
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: t.errSoft,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: t.err.withValues(alpha: 0.35)),
              ),
              child: Text(
                '高危操作提示：${entry.note ?? "可能中断业务或影响在线会话，请在变更窗口内人工核对后执行"}',
                style: TextStyle(fontSize: 11.5, color: t.err, fontWeight: FontWeight.w600),
              ),
            ),
          ] else if (entry.note != null) ...[
            const SizedBox(height: 4),
            Text(entry.note!, style: TextStyle(fontSize: 11.5, color: t.warn)),
          ],
          const SizedBox(height: 8),
          for (final (vid, vlabel) in activeVendors)
            if (entry.commands[vid] != null) _buildVendorRow(context, t, entry, vlabel, entry.commands[vid]!, slots, narrow),
        ],
      ),
    );
  }

  Widget _buildVendorRow(
    BuildContext context,
    NetPulseTokens t,
    CliEntry entry,
    String vlabel,
    String rawCmd,
    Map<String, String> slots,
    bool narrow,
  ) {
    final cmd = applyCliPlaceholders(rawCmd, slots);
    final isActionable = cmd != '—' && !cmd.startsWith('— (') && !cmd.startsWith('WebUI:');
    final copyWidget = NpCopyable(display: cmd, rawToCopy: cmd, maxLines: 3);
    final addBtn = isActionable
        ? Tooltip(
            message: entry.risk == 'danger' ? '加入终端快捷按钮（不自动回车）' : '加入终端快捷按钮',
            child: InkWell(
              onTap: () => _addToTerminalQuickButton(entry: entry, vendorLabel: vlabel, command: cmd),
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Icon(Icons.playlist_add_rounded, size: 17, color: t.muted),
              ),
            ),
          )
        : const SizedBox(width: 25);

    if (narrow) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(vlabel, style: TextStyle(fontSize: 11.5, color: t.muted, fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: copyWidget),
                const SizedBox(width: 4),
                addBtn,
              ],
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 132,
            child: Text(vlabel, style: TextStyle(fontSize: 12, color: t.muted, fontWeight: FontWeight.w600)),
          ),
          Expanded(child: copyWidget),
          const SizedBox(width: 4),
          addBtn,
        ],
      ),
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../../core/models/network_models.dart';
import '../../../core/services/inventory_store.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/config_lint_engine.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/text_encoding.dart';
import '../../../core/widgets/np_components.dart';

/// Offline network configuration security & hygiene Lint tool (v2.7.0, Batfish-lite).
class ConfigLintPage extends StatefulWidget {
  const ConfigLintPage({super.key, this.initialConfig});

  final String? initialConfig;

  @override
  State<ConfigLintPage> createState() => _ConfigLintPageState();
}

class _ConfigLintPageState extends State<ConfigLintPage> {
  final _ctrl = TextEditingController();
  String _vendor = 'auto';
  bool _redactSecrets = true;
  bool _inputCollapsed = false;
  LintSeverity? _severityFilter;
  LintResult? _result;

  @override
  void initState() {
    super.initState();
    if (widget.initialConfig != null && widget.initialConfig!.isNotEmpty) {
      _ctrl.text = widget.initialConfig!;
      _result = ConfigLintEngine.analyze(_ctrl.text, vendor: _vendor);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.of(context);
    final pending = app.pending;
    if (app.activeToolId == ToolIds.configLint && pending != null && pending.toolInput != null) {
      final consumed = app.consumePending()!;
      if (consumed.toolInput != null && consumed.toolInput!.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          setState(() {
            _ctrl.text = consumed.toolInput!;
            _severityFilter = null;
          });
          _run();
        });
      }
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _run() {
    final text = _ctrl.text;
    if (text.trim().isEmpty) {
      showNotice(context, '请先粘贴配置文本、打开本地文件或从快照库载入');
      return;
    }
    setState(() {
      _result = ConfigLintEngine.analyze(text, vendor: _vendor);
      _severityFilter = null;
    });
  }

  Future<void> _openLocalFile() async {
    try {
      final file = await openFile();
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (bytes.length > 2 * 1024 * 1024) {
        if (mounted) showNotice(context, '文件超过 2 MB 上限，未载入');
        return;
      }
      if (!mounted) return;
      final decoded = TextEncodingUtils.decodeBytes(bytes);
      setState(() => _ctrl.text = decoded.text);
      _run();
      if (decoded.isNonUtf8) {
        showNotice(context, '已自动按 ${decoded.displayLabel} 编码载入 ${file.name}');
      }
    } catch (e) {
      if (mounted) showNotice(context, '读取文件失败：$e');
    }
  }

  Future<void> _pickSnapshot() async {
    final snaps = await ConfigSnapshotStore.loadIndex();
    if (!mounted) return;
    if (snaps.isEmpty) {
      showNotice(context, '配置快照库暂无快照，可先在终端或快照库保存');
      return;
    }
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('从配置快照库载入'),
        content: SizedBox(
          width: 480,
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: snaps.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (_, i) {
              final s = snaps[i];
              return ListTile(
                dense: true,
                title: Text('${s.deviceName} · ${s.shortHash}'),
                subtitle: Text('${formatDateTime(s.capturedAt)} · ${s.lineCount} 行 · ${s.note.isEmpty ? s.sourceLabel : s.note}'),
                onTap: () => Navigator.pop(ctx, s.id),
              );
            },
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    final content = await ConfigSnapshotStore.loadContent(picked);
    if (!mounted) return;
    if (content == null) {
      showNotice(context, '快照内容读取失败');
      return;
    }
    setState(() => _ctrl.text = content);
    _run();
  }

  Future<void> _exportHtml() async {
    final res = _result;
    if (res == null) return;
    final html = ConfigLintEngine.formatHtml(res, redactSecrets: _redactSecrets);
    try {
      final loc = await getSaveLocation(suggestedName: 'netpulse-config-lint.html');
      if (loc == null) return;
      if (!kIsWeb) {
        await File(loc.path).writeAsString(html, encoding: utf8);
        if (mounted) showNotice(context, '已保存离线 HTML 体检报告');
        return;
      }
      if (mounted) await copyWithToast(context, html, label: '已复制 HTML 体检报告');
    } catch (_) {
      if (mounted) {
        await copyWithToast(context, html, label: '当前平台不支持直接保存，已复制 HTML 源码');
      }
    }
  }

  NpTone _sevTone(LintSeverity s) => switch (s) {
        LintSeverity.critical => NpTone.err,
        LintSeverity.high => NpTone.warn,
        LintSeverity.medium => NpTone.violet,
        LintSeverity.low => NpTone.accent,
      };

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final app = AppScope.of(context);
    final res = _result;
    final visible = res == null
        ? const <LintFinding>[]
        : (_severityFilter == null
            ? res.findings
            : res.findings.where((f) => f.severity == _severityFilter).toList());

    return LayoutBuilder(
      builder: (context, c) {
        return ListView(
          padding: npPagePadding(c.maxWidth, maxContentWidth: 1120),
          children: [
            NpPageHeader(
              title: '配置安全体检 Lint',
              subtitle: '纯本地离线扫描 ${ConfigLintEngine.rules.length} 项安全与规范基线（绝不上传配置，默认脱敏口令）',
              onBack: app.closeActiveTool,
              trailing: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  NpGhostButton(
                    label: '打开文件',
                    icon: Icons.upload_file_outlined,
                    height: 36,
                    onPressed: () => unawaited(_openLocalFile()),
                  ),
                  NpGhostButton(
                    label: '从快照载入',
                    icon: Icons.history_edu_rounded,
                    height: 36,
                    onPressed: () => unawaited(_pickSnapshot()),
                  ),
                  NpCtaButton(
                    label: '开始体检',
                    icon: Icons.health_and_safety_outlined,
                    height: 36,
                    onPressed: _run,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            NpCard(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      NpDropdown<String>(
                        value: _vendor,
                        height: 34,
                        items: ConfigLintEngine.vendors,
                        onChanged: (v) {
                          setState(() => _vendor = v);
                          if (_ctrl.text.trim().isNotEmpty && _result != null) _run();
                        },
                      ),
                      NpFilterChip(
                        label: '敏感口令脱敏',
                        selected: _redactSecrets,
                        onTap: () => setState(() => _redactSecrets = !_redactSecrets),
                      ),
                      NpGhostButton(
                        label: '华为示例',
                        height: 32,
                        onPressed: () {
                          setState(() {
                            _vendor = 'huawei';
                            _ctrl.text = ConfigLintEngine.sampleHuaweiConfig.trim();
                          });
                          _run();
                        },
                      ),
                      NpGhostButton(
                        label: '思科示例',
                        height: 32,
                        onPressed: () {
                          setState(() {
                            _vendor = 'cisco';
                            _ctrl.text = ConfigLintEngine.sampleCiscoConfig.trim();
                          });
                          _run();
                        },
                      ),
                      if (_ctrl.text.isNotEmpty)
                        NpGhostButton(
                          label: _inputCollapsed ? '展开输入区' : '折叠输入区',
                          height: 32,
                          onPressed: () => setState(() => _inputCollapsed = !_inputCollapsed),
                        ),
                      if (_ctrl.text.isNotEmpty)
                        NpGhostButton(
                          label: '清空',
                          height: 32,
                          onPressed: () => setState(() {
                            _ctrl.clear();
                            _result = null;
                            _inputCollapsed = false;
                          }),
                        ),
                    ],
                  ),
                  if (!_inputCollapsed) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: _ctrl,
                      maxLines: 8,
                      style: kMonoStyle.copyWith(fontSize: 12),
                      decoration: const InputDecoration(
                        hintText: '粘贴 display current-configuration / show running-config / show configuration | display set...',
                        alignLabelWithHint: true,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
            if (res == null)
              const NpCard(
                child: NpEmptyState(
                  icon: Icons.health_and_safety_outlined,
                  message: '粘贴设备配置后点击「开始体检」，或点击上方「华为示例 / 思科示例」快速体验。',
                ),
              )
            else ...[
              NpCard(
                padding: const EdgeInsets.all(16),
                child: Wrap(
                  spacing: 16,
                  runSpacing: 12,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${res.score}',
                          style: kMonoStyle.copyWith(
                            fontSize: 34,
                            fontWeight: FontWeight.w800,
                            color: res.score >= 85 ? t.ok : (res.score >= 60 ? t.warn : t.err),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(res.grade, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink)),
                                NpPill(ConfigLintEngine.vendorLabel(res.vendor), tone: NpTone.accent),
                              ],
                            ),
                            Text(
                              '共扫描 ${res.totalLines} 行 · 命中 ${res.findings.length} 项',
                              style: TextStyle(fontSize: 12, color: t.muted),
                            ),
                          ],
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        NpGhostButton(
                          label: '复制 Markdown 清单',
                          icon: Icons.copy_rounded,
                          height: 34,
                          onPressed: () => copyWithToast(
                            context,
                            ConfigLintEngine.formatMarkdown(res, redactSecrets: _redactSecrets),
                            label: '已复制 Markdown 整改清单',
                          ),
                        ),
                        NpGhostButton(
                          label: '导出 HTML 报告',
                          icon: Icons.html_rounded,
                          height: 34,
                          onPressed: () => unawaited(_exportHtml()),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  NpFilterChip(
                    label: '全部',
                    count: res.findings.length,
                    selected: _severityFilter == null,
                    onTap: () => setState(() => _severityFilter = null),
                  ),
                  for (final s in LintSeverity.values)
                    NpFilterChip(
                      label: s.label,
                      count: res.countOf(s),
                      selected: _severityFilter == s,
                      onTap: () => setState(() => _severityFilter = _severityFilter == s ? null : s),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              if (visible.isEmpty)
                const NpCard(
                  child: NpEmptyState(
                    icon: Icons.verified_user_outlined,
                    message: '当前筛选下没有风险项。',
                  ),
                )
              else
                ...visible.map((f) {
                  final ev = f.evidence(redact: _redactSecrets);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: NpCard(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: double.infinity,
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                NpPill(f.severity.label, tone: _sevTone(f.severity)),
                                NpPill(f.ruleId, mono: true),
                                NpPill(f.category, tone: NpTone.muted),
                                Text(
                                  f.title,
                                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink),
                                ),
                                if (f.lineNumber != null)
                                  NpPill('第 ${f.lineNumber} 行', mono: true),
                                if (f.section != null && f.section!.isNotEmpty)
                                  NpPill(f.section!, mono: true),
                              ],
                            ),
                          ),
                          if (ev.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                              decoration: BoxDecoration(
                                color: t.logBg,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: SelectableText(
                                ev,
                                style: kMonoStyle.copyWith(fontSize: 11.5, color: t.ink),
                              ),
                            ),
                          ],
                          const SizedBox(height: 8),
                          Text(f.description, style: TextStyle(fontSize: 12.5, color: t.ink2, height: 1.45)),
                          const SizedBox(height: 6),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Text(
                                  '建议：${f.remediation}',
                                  style: kMonoStyle.copyWith(fontSize: 11.5, color: t.ok),
                                ),
                              ),
                              IconButton(
                                tooltip: '复制整改建议',
                                visualDensity: VisualDensity.compact,
                                icon: Icon(Icons.copy_rounded, size: 15, color: t.muted),
                                onPressed: () => copyWithToast(context, f.remediation, label: '已复制整改建议'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                }),
            ],
          ],
        );
      },
    );
  }
}

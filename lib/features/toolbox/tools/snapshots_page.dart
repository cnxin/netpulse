import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../../core/models/inventory_models.dart';
import '../../../core/models/network_models.dart';
import '../../../core/services/credential_vault.dart';
import '../../../core/services/inventory_store.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/config_diff_engine.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/text_encoding.dart';
import '../../../core/widgets/np_components.dart';
import '../../../core/widgets/vault_dialog.dart';

/// Local compressed Config Snapshot Library (v2.6.0, Oxidized-lite).
///
/// Stores snapshots gzip+base64 encoded in SharedPreferences (zero extra plugins),
/// caps each snapshot at 512 KB raw (max 10 per device, max 60 globally),
/// and deduplicates consecutive identical snapshots per device via SHA-256.
class SnapshotsPage extends StatefulWidget {
  const SnapshotsPage({super.key});

  @override
  State<SnapshotsPage> createState() => _SnapshotsPageState();
}

class _SnapshotsPageState extends State<SnapshotsPage> {
  final _searchCtrl = TextEditingController();
  List<ConfigSnapshotMeta> _index = const [];
  final List<String> _selectedIds = []; // ordered [A, B], max 2
  String _deviceFilter = '全部';
  bool _loading = true;
  String? _pendingDeviceHint;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    final pending = ctrl.pending;
    if (ctrl.activeToolId == ToolIds.snapshots &&
        pending != null &&
        pending.snapshotDeviceFilter != null) {
      final consumed = ctrl.consumePending()!;
      final hint = consumed.snapshotDeviceFilter!.trim();
      if (hint.isNotEmpty) {
        _pendingDeviceHint = hint;
        _applyPendingDeviceHint();
      }
    }
  }

  void _applyPendingDeviceHint() {
    final hint = _pendingDeviceHint;
    if (hint == null || _loading) return;
    _pendingDeviceHint = null;
    final key = normalizeDeviceKey(hint);
    final matched = _index.where((m) => m.deviceKey == key).firstOrNull;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        if (matched != null) {
          _deviceFilter = matched.deviceKey;
          _searchCtrl.clear();
        } else {
          _deviceFilter = '全部';
          _searchCtrl.text = hint;
        }
      });
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final list = await ConfigSnapshotStore.loadIndex();
    if (!mounted) return;
    setState(() {
      _index = list;
      _selectedIds.removeWhere((id) => !list.any((m) => m.id == id));
      if (_deviceFilter != '全部' && !list.any((m) => m.deviceKey == _deviceFilter)) {
        _deviceFilter = '全部';
      }
      _loading = false;
    });
    _applyPendingDeviceHint();
  }

  List<(String key, String label)> get _deviceOptions {
    final seen = <String, String>{};
    for (final m in _index) {
      seen.putIfAbsent(m.deviceKey, () => m.host.isNotEmpty && m.host != m.deviceName ? '${m.deviceName} (${m.host})' : m.deviceName);
    }
    final entries = seen.entries.toList()..sort((a, b) => a.value.compareTo(b.value));
    return [('全部', '全部设备 (${_index.length})'), ...entries.map((e) => (e.key, e.value))];
  }

  List<ConfigSnapshotMeta> get _filtered {
    final q = _searchCtrl.text.trim().toLowerCase();
    return _index.where((m) {
      if (_deviceFilter != '全部' && m.deviceKey != _deviceFilter) return false;
      if (q.isEmpty) return true;
      final hay = [
        m.deviceName,
        m.host,
        assetVendorLabel(m.vendor),
        m.command,
        m.note,
        m.shortHash,
        m.sourceLabel,
      ].join(' ').toLowerCase();
      return hay.contains(q);
    }).toList();
  }

  void _toggleSelect(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        if (_selectedIds.length >= 2) {
          _selectedIds.removeAt(0);
        }
        _selectedIds.add(id);
      }
    });
  }

  Future<String?> _loadSnapshotTextWithUnlock(ConfigSnapshotMeta meta) async {
    final encrypted = meta.encrypted || await ConfigSnapshotStore.isEncryptedSnapshot(meta.id);
    if (encrypted && !CredentialVault.instance.isUnlocked) {
      if (!mounted) return null;
      final ok = await showVaultUnlockDialog(context);
      if (!ok || !mounted) return null;
    }
    return ConfigSnapshotStore.loadContent(meta.id);
  }

  Future<(ConfigSnapshotMeta, String, ConfigSnapshotMeta, String)?> _loadSelectedPair() async {
    if (_selectedIds.length != 2) return null;
    final aMeta = _index.where((m) => m.id == _selectedIds[0]).firstOrNull;
    final bMeta = _index.where((m) => m.id == _selectedIds[1]).firstOrNull;
    if (aMeta == null || bMeta == null) return null;
    // Order chronologically so older snapshot is A (before) and newer is B (after).
    final ordered = aMeta.capturedAtIso.compareTo(bMeta.capturedAtIso) <= 0
        ? (aMeta, bMeta)
        : (bMeta, aMeta);
    final aText = await _loadSnapshotTextWithUnlock(ordered.$1);
    if (aText == null) {
      if (mounted) showNotice(context, ordered.$1.encrypted ? '需解锁加密凭据库才能解密该快照' : '部分快照正文已丢失，无法对比');
      return null;
    }
    final bText = await _loadSnapshotTextWithUnlock(ordered.$2);
    if (bText == null) {
      if (mounted) showNotice(context, ordered.$2.encrypted ? '需解锁加密凭据库才能解密该快照' : '部分快照正文已丢失，无法对比');
      return null;
    }
    return (ordered.$1, aText, ordered.$2, bText);
  }

  Future<void> _sendPairToDiff(AppController ctrl) async {
    final pair = await _loadSelectedPair();
    if (pair == null || !mounted) return;
    ctrl.sendToConfigDiff(asBefore: true, text: pair.$2, navigate: false);
    ctrl.sendToConfigDiff(asBefore: false, text: pair.$4, navigate: true);
  }

  Future<void> _exportPairHtml() async {
    final pair = await _loadSelectedPair();
    if (pair == null || !mounted) return;
    final (aMeta, aText, bMeta, bText) = pair;
    final diff = ConfigDiffEngine.compute(aText, bText);
    final aLabel = '${aMeta.deviceName}_${formatDateTime(aMeta.capturedAt)}_${aMeta.shortHash}';
    final bLabel = '${bMeta.deviceName}_${formatDateTime(bMeta.capturedAt)}_${bMeta.shortHash}';
    final html = ConfigDiffEngine.formatHtmlReport(
      diff,
      beforeName: aLabel,
      afterName: bLabel,
      foldContext: true,
    );
    try {
      final loc = await getSaveLocation(suggestedName: 'netpulse-snapshot-diff.html');
      if (loc == null) return;
      if (!kIsWeb) {
        await File(loc.path).writeAsString(html, encoding: utf8);
        if (mounted) showNotice(context, '已保存离线 HTML 对比报告');
        return;
      }
      if (mounted) await copyWithToast(context, html, label: '已复制 HTML 报告源码');
    } catch (_) {
      if (mounted) {
        await copyWithToast(context, html, label: '当前平台不支持直接保存，已复制 HTML 源码');
      }
    }
  }

  Future<void> _openCreateDialog() async {
    final assets = await DeviceAssetStore.loadAssets();
    if (!mounted) return;
    final nameCtrl = TextEditingController();
    final hostCtrl = TextEditingController();
    final cmdCtrl = TextEditingController(text: snapshotCommandForVendor('generic'));
    final noteCtrl = TextEditingController();
    final contentCtrl = TextEditingController();
    var vendor = 'generic';
    var source = 'manual';
    var selectedAssetId = '';

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('新建 / 导入配置快照'),
          content: SizedBox(
            width: 560,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (assets.isNotEmpty) ...[
                    const Text('从资产台账快速填充（可选）', style: TextStyle(fontSize: 12)),
                    const SizedBox(height: 4),
                    NpDropdown<String>(
                      value: selectedAssetId,
                      items: [
                        ('', '手动填写设备信息'),
                        ...assets.map((a) => (a.id, '${a.displayName}${a.host.isNotEmpty ? ' (${a.host})' : ''}')),
                      ],
                      onChanged: (v) {
                        setDlg(() {
                          selectedAssetId = v;
                          final found = assets.where((a) => a.id == v).firstOrNull;
                          if (found != null) {
                            nameCtrl.text = found.displayName;
                            hostCtrl.text = found.host;
                            vendor = kAssetVendors.any((e) => e.$1 == found.vendor) ? found.vendor : 'generic';
                            cmdCtrl.text = snapshotCommandForVendor(vendor);
                          }
                        });
                      },
                    ),
                    const SizedBox(height: 10),
                  ],
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: '设备名称 *', hintText: '例如：核心交换机-01'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: hostCtrl,
                    decoration: const InputDecoration(labelText: '主机 IP / 域名（可选，用于归组）', hintText: '例如：10.0.0.1'),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      NpDropdown<String>(
                        value: vendor,
                        items: kAssetVendors,
                        onChanged: (v) => setDlg(() {
                          vendor = v;
                          cmdCtrl.text = snapshotCommandForVendor(v);
                        }),
                      ),
                      NpGhostButton(
                        label: '从本地文件导入 (≤512KB)',
                        icon: Icons.upload_file_outlined,
                        height: 38,
                        onPressed: () async {
                          try {
                            final f = await openFile();
                            if (f == null) return;
                            final bytes = await f.readAsBytes();
                            if (bytes.length > ConfigSnapshotStore.maxRawBytes) {
                              if (ctx.mounted) showNotice(ctx, '文件超过 512 KB 上限，未导入');
                              return;
                            }
                            final decoded = TextEncodingUtils.decodeBytes(bytes);
                            setDlg(() {
                              contentCtrl.text = decoded.text;
                              source = 'file';
                              if (nameCtrl.text.trim().isEmpty) {
                                nameCtrl.text = f.name.replaceAll(RegExp(r'\.(cfg|conf|txt|log)$', caseSensitive: false), '');
                              }
                            });
                            if (decoded.isNonUtf8 && ctx.mounted) {
                              showNotice(ctx, '已自动按 ${decoded.displayLabel} 编码导入 ${f.name}');
                            }
                          } catch (e) {
                            if (ctx.mounted) showNotice(ctx, '读取文件失败：$e');
                          }
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: cmdCtrl,
                    style: kMonoStyle.copyWith(fontSize: 12),
                    decoration: const InputDecoration(labelText: '来源命令（可选）'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(labelText: '备注（例如：割接前基线）'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: contentCtrl,
                    maxLines: 8,
                    style: kMonoStyle.copyWith(fontSize: 11.5),
                    decoration: const InputDecoration(
                      labelText: '配置文本 *（自动 gzip 压缩存储，≤512 KB）',
                      alignLabelWithHint: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                if (nameCtrl.text.trim().isEmpty && hostCtrl.text.trim().isEmpty) {
                  showNotice(ctx, '请填写设备名称或主机地址');
                  return;
                }
                if (contentCtrl.text.trim().isEmpty) {
                  showNotice(ctx, '请粘贴或导入配置内容');
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('保存快照'),
            ),
          ],
        ),
      ),
    );

    if (ok == true && mounted) {
      final res = await ConfigSnapshotStore.saveSnapshot(
        deviceName: nameCtrl.text.trim(),
        host: hostCtrl.text.trim(),
        vendor: vendor,
        command: cmdCtrl.text.trim(),
        source: source,
        note: noteCtrl.text.trim(),
        content: contentCtrl.text,
      );
      if (mounted) {
        if (res.error != null) {
          showNotice(context, res.error!);
        } else if (res.deduplicated) {
          showNotice(context, '与该设备最新快照 SHA-256 相同，已跳过重复保存');
        } else {
          final evictNote = res.evictedCount > 0 ? '（已自动清理 ${res.evictedCount} 份较早快照）' : '';
          showNotice(context, '已保存配置快照$evictNote');
          await _load();
        }
      }
    }

    nameCtrl.dispose();
    hostCtrl.dispose();
    cmdCtrl.dispose();
    noteCtrl.dispose();
    contentCtrl.dispose();
  }

  Future<void> _viewSnapshot(ConfigSnapshotMeta meta, AppController ctrl) async {
    final content = await _loadSnapshotTextWithUnlock(meta);
    if (!mounted) return;
    if (content == null) {
      showNotice(context, meta.encrypted ? '需解锁加密凭据库才能查看该快照' : '快照正文读取失败');
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${meta.deviceName} · ${meta.shortHash}'),
        content: SizedBox(
          width: 680,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  NpPill(formatDateTime(meta.capturedAt), mono: true),
                  NpPill(assetVendorLabel(meta.vendor), tone: NpTone.violet),
                  NpPill(meta.sourceLabel, tone: NpTone.accent),
                  NpPill('${meta.lineCount} 行 · ${formatBytes(meta.rawBytes)}', mono: true),
                  if (meta.command.isNotEmpty) NpPill(meta.command, mono: true),
                ],
              ),
              const SizedBox(height: 10),
              Flexible(
                child: Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxHeight: 420),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: NetPulseTokens.of(ctx).surface2,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: NetPulseTokens.of(ctx).border),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(content, style: kMonoStyle.copyWith(fontSize: 11.5, height: 1.4)),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
          TextButton(
            onPressed: () => copyWithToast(ctx, content, label: '已复制配置正文'),
            child: const Text('复制'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              ctrl.openTool(ToolIds.configLint, initialInput: content);
            },
            child: const Text('安全体检'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              ctrl.sendToConfigDiff(asBefore: true, text: content);
            },
            child: const Text('送入 Diff (A)'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              ctrl.sendToConfigDiff(asBefore: false, text: content);
            },
            child: const Text('送入 Diff (B)'),
          ),
        ],
      ),
    );
  }

  Future<void> _migrateLegacySnapshots({required bool encrypt}) async {
    if (encrypt && !CredentialVault.instance.isUnlocked) {
      final ok = await showVaultUnlockDialog(context);
      if (!ok || !mounted) return;
    }
    final res = await ConfigSnapshotStore.migrateLegacySnapshots(encrypt: encrypt);
    if (!mounted) return;
    await _load();
    if (!mounted) return;
    if (res.error != null) {
      showNotice(context, '${res.error!}（已处理 ${res.migrated} 份）');
    } else if (res.migrated > 0) {
      showNotice(
        context,
        encrypt
            ? '已将 ${res.migrated} 份旧版快照迁移为 AES-256-GCM 加密存储'
            : '已将 ${res.migrated} 份旧版快照完成敏感口令脱敏处理',
      );
    } else {
      showNotice(context, '没有需要迁移的旧版未加密快照');
    }
  }

  Future<void> _deleteSnapshot(ConfigSnapshotMeta meta) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除快照'),
        content: Text('确认删除 ${meta.deviceName} 于 ${formatDateTime(meta.capturedAt)} 的快照（${meta.shortHash}）？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await ConfigSnapshotStore.deleteSnapshot(meta.id);
    if (mounted) {
      showNotice(context, '已删除快照');
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final items = _filtered;
    final opts = _deviceOptions;
    final totalStored = _index.fold<int>(0, (acc, m) => acc + m.storedBytes);
    final totalRaw = _index.fold<int>(0, (acc, m) => acc + m.rawBytes);
    final legacyPlaintextCount = _index.where((m) => m.isLegacyPlaintext).length;

    return LayoutBuilder(
      builder: (context, c) {
        return ListView(
          padding: npPagePadding(c.maxWidth, maxContentWidth: 1120),
          children: [
            NpPageHeader(
              title: '配置快照库',
              subtitle:
                  '共 ${_index.length}/${ConfigSnapshotStore.maxGlobal} 份（每设备最多 ${ConfigSnapshotStore.maxPerDevice} 份）· 已压缩占用 ${formatBytes(totalStored)} / 原始 ${formatBytes(totalRaw)}',
              onBack: ctrl.closeActiveTool,
              trailing: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  NpGhostButton(
                    label: '打开终端拉取',
                    icon: Icons.terminal_rounded,
                    height: 36,
                    onPressed: () => ctrl.openTool(ToolIds.terminal),
                  ),
                  NpCtaButton(
                    label: '新建 / 导入快照',
                    icon: Icons.add_rounded,
                    height: 36,
                    onPressed: () => unawaited(_openCreateDialog()),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            NpBanner(
              tone: NpTone.muted,
              icon: Icons.compress_rounded,
              message: '快照以 gzip 压缩保存在本机，单份上限 512 KB；同一设备连续相同内容（SHA-256 一致）会自动去重。提示：网络设备配置可能含加密口令，导出或分享报告前请先确认。',
            ),
            const SizedBox(height: 12),
            ValueListenableBuilder<int>(
              valueListenable: CredentialVault.instance.revision,
              builder: (context, _, _) {
                final unlocked = CredentialVault.instance.isUnlocked;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: NpBanner(
                    tone: unlocked ? NpTone.ok : NpTone.warn,
                    title: unlocked ? '加密凭据库已解锁 · 快照将完整 AES-256-GCM 加密保存' : '加密凭据库未解锁 · 新快照将自动脱敏口令与团体字',
                    message: unlocked
                        ? '锁定凭据库后，已加密快照在重新输入主密码前不可读取。'
                        : '如需加密保存完整配置原文（含明文段），可先创建或解锁本地加密凭据库。',
                    action: NpGhostButton(
                      label: unlocked ? '锁定' : '解锁 / 创建',
                      height: 30,
                      onPressed: () async {
                        if (unlocked) {
                          CredentialVault.instance.lock();
                          if (mounted) showNotice(context, '加密凭据库已锁定');
                        } else {
                          await showVaultUnlockDialog(context);
                        }
                      },
                    ),
                  ),
                );
              },
            ),
            if (legacyPlaintextCount > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: NpBanner(
                  tone: NpTone.err,
                  title: '检测到 $legacyPlaintextCount 份旧版（≤ v2.7.0）未加密配置快照',
                  message: '历史未加密快照可能保留原始口令或 SNMP 团体字，建议立即批量加密或脱敏处理。',
                  action: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      NpCtaButton(
                        label: '一键 AES 加密迁移',
                        height: 30,
                        onPressed: () => unawaited(_migrateLegacySnapshots(encrypt: true)),
                      ),
                      NpGhostButton(
                        label: '一键批量脱敏',
                        height: 30,
                        onPressed: () => unawaited(_migrateLegacySnapshots(encrypt: false)),
                      ),
                    ],
                  ),
                ),
              ),
            NpCard(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: _searchCtrl,
                    onChanged: (_) => setState(() {}),
                    style: TextStyle(fontSize: 13, color: t.ink),
                    decoration: InputDecoration(
                      hintText: '搜索设备名、IP、备注、命令或 SHA-256 前缀…',
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      suffixIcon: _searchCtrl.text.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close_rounded, size: 16),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() {});
                              },
                            ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      NpDropdown<String>(
                        value: opts.any((e) => e.$1 == _deviceFilter) ? _deviceFilter : '全部',
                        height: 34,
                        items: opts,
                        onChanged: (v) => setState(() => _deviceFilter = v),
                      ),
                      NpPill(
                        '已选 ${_selectedIds.length}/2 份用于对比',
                        tone: _selectedIds.length == 2 ? NpTone.accent : NpTone.muted,
                        mono: true,
                      ),
                      NpCtaButton(
                        label: '送入配置 Diff',
                        icon: Icons.difference_outlined,
                        height: 34,
                        onPressed: _selectedIds.length == 2 ? () => unawaited(_sendPairToDiff(ctrl)) : null,
                      ),
                      NpGhostButton(
                        label: '导出 HTML 报告',
                        icon: Icons.html_rounded,
                        height: 34,
                        onPressed: _selectedIds.length == 2 ? () => unawaited(_exportPairHtml()) : null,
                      ),
                      if (_selectedIds.isNotEmpty)
                        NpGhostButton(
                          label: '清空选择',
                          height: 34,
                          onPressed: () => setState(() => _selectedIds.clear()),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else if (_index.isEmpty)
              NpCard(
                child: NpEmptyState(
                  icon: Icons.history_edu_rounded,
                  message: '还没有配置快照。\n可在 SSH/Telnet/串口终端点击工具栏「快照」直接抓取，或在此处粘贴/导入配置文件。',
                  action: NpCtaButton(
                    label: '新建第一份快照',
                    icon: Icons.add_rounded,
                    onPressed: () => unawaited(_openCreateDialog()),
                  ),
                ),
              )
            else if (items.isEmpty)
              const NpCard(
                child: NpEmptyState(
                  icon: Icons.filter_alt_off_outlined,
                  message: '没有匹配当前筛选条件的配置快照。',
                ),
              )
            else
              ...items.map((m) {
                final selIdx = _selectedIds.indexOf(m.id);
                final selected = selIdx >= 0;
                final displayHost = ctrl.privacyMode && m.host.isNotEmpty ? maskIpv4(m.host, true) : m.host;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: NpCard(
                    padding: const EdgeInsets.all(12),
                    borderColor: selected ? t.accent : null,
                    onTap: () => _toggleSelect(m.id),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Checkbox(
                          value: selected,
                          visualDensity: VisualDensity.compact,
                          onChanged: (_) => _toggleSelect(m.id),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  if (selected)
                                    NpPill(selIdx == 0 ? '已选 #1' : '已选 #2', tone: NpTone.accent),
                                  Text(
                                    m.deviceName,
                                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink),
                                  ),
                                  if (displayHost.isNotEmpty && displayHost != m.deviceName)
                                    Text(displayHost, style: kMonoStyle.copyWith(fontSize: 12, color: t.muted)),
                                  NpPill(assetVendorLabel(m.vendor), tone: NpTone.violet),
                                  NpPill(m.sourceLabel, tone: NpTone.ok),
                                  if (m.encrypted)
                                    const NpPill('AES 加密', tone: NpTone.ok)
                                  else if (m.redacted)
                                    const NpPill('已自动脱敏', tone: NpTone.warn)
                                  else
                                    const NpPill('旧版未加密', tone: NpTone.err),
                                ],
                              ),
                              const SizedBox(height: 5),
                              Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(formatDateTime(m.capturedAt), style: kMonoStyle.copyWith(fontSize: 11.5, color: t.ink2)),
                                  NpPill(m.shortHash, mono: true, tooltip: 'SHA-256: ${m.sha256Hex}'),
                                  Text(
                                    '${m.lineCount} 行 · ${formatBytes(m.rawBytes)}',
                                    style: kMonoStyle.copyWith(fontSize: 11.5, color: t.muted),
                                  ),
                                  if (m.command.isNotEmpty)
                                    Text(m.command, style: kMonoStyle.copyWith(fontSize: 11.5, color: t.muted)),
                                ],
                              ),
                              if (m.note.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(m.note, style: TextStyle(fontSize: 12, color: t.ink2)),
                              ],
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: '查看全文',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(Icons.visibility_outlined, size: 18, color: t.ink2),
                          onPressed: () => unawaited(_viewSnapshot(m, ctrl)),
                        ),
                        IconButton(
                          tooltip: '删除',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(Icons.delete_outline_rounded, size: 18, color: t.err),
                          onPressed: () => unawaited(_deleteSnapshot(m)),
                        ),
                      ],
                    ),
                  ),
                );
              }),
          ],
        );
      },
    );
  }
}

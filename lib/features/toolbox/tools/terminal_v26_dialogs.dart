import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/inventory_models.dart';
import '../../../core/models/terminal_models.dart';
import '../../../core/services/inventory_store.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/text_encoding.dart';
import '../../../core/widgets/np_components.dart';

/// Persistent CRUD editor for terminal keyword highlight rules (v2.6.0).
/// Returns the updated rule list on save, or `null` if cancelled.
Future<List<HighlightRule>?> showHighlightRulesDialog(
  BuildContext context,
  List<HighlightRule> initialRules,
) async {
  final rules = List<HighlightRule>.from(initialRules);

  Future<HighlightRule?> editSingle(BuildContext parentCtx, {HighlightRule? rule}) async {
    final nameCtrl = TextEditingController(text: rule?.name ?? '');
    final patCtrl = TextEditingController(text: rule?.pattern ?? '');
    var ansi = rule?.ansiCode ?? kHighlightAnsiSwatches.first.ansiCode;
    var enabled = rule?.enabled ?? true;
    String? error;

    final out = await showDialog<HighlightRule>(
      context: parentCtx,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(rule == null ? '新增高亮规则' : '编辑高亮规则'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: '规则名称 *', hintText: '例如：BGP 状态'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: patCtrl,
                    style: kMonoStyle.copyWith(fontSize: 12),
                    decoration: InputDecoration(
                      labelText: '正则表达式（忽略大小写）*',
                      hintText: r'例如：\b(Idle|Connect|Active)\b',
                      errorText: error,
                    ),
                    onChanged: (_) {
                      if (error != null) setDlg(() => error = null);
                    },
                  ),
                  const SizedBox(height: 12),
                  const Text('高亮颜色 (ANSI SGR)', style: TextStyle(fontSize: 12)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final sw in kHighlightAnsiSwatches)
                        InkWell(
                          onTap: () => setDlg(() => ansi = sw.ansiCode),
                          borderRadius: BorderRadius.circular(999),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: const Color(0xFF0B1120),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: ansi == sw.ansiCode
                                    ? Color(sw.colorValue)
                                    : const Color(0xFF334155),
                                width: ansi == sw.ansiCode ? 2 : 1,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 10,
                                  height: 10,
                                  decoration: BoxDecoration(
                                    color: Color(sw.colorValue),
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  sw.name,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: Color(sw.colorValue),
                                    fontWeight: ansi == sw.ansiCode ? FontWeight.w700 : FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    value: enabled,
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('启用此规则', style: TextStyle(fontSize: 12.5)),
                    onChanged: (v) => setDlg(() => enabled = v == true),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                final name = nameCtrl.text.trim();
                final pat = patCtrl.text.trim();
                if (name.isEmpty || pat.isEmpty) {
                  setDlg(() => error = '名称与正则表达式均不能为空');
                  return;
                }
                try {
                  RegExp(pat, caseSensitive: false);
                } on FormatException catch (e) {
                  setDlg(() => error = '正则语法无效：${e.message}');
                  return;
                }
                Navigator.pop(
                  ctx,
                  HighlightRule(name: name, pattern: pat, ansiCode: ansi, enabled: enabled),
                );
              },
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    patCtrl.dispose();
    return out;
  }

  Color swatchColor(String ansiCode) {
    for (final sw in kHighlightAnsiSwatches) {
      if (sw.ansiCode == ansiCode) return Color(sw.colorValue);
    }
    return const Color(0xFF38BDF8);
  }

  return showDialog<List<HighlightRule>>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlg) {
        final t = NetPulseTokens.of(ctx);
        return AlertDialog(
          title: const Text('关键字高亮规则'),
          content: SizedBox(
            width: 540,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '仅对未着色的普通输出文本生效，自动跳过 ANSI 控制序列与全屏交互程序（如 vim / top）。',
                  style: TextStyle(fontSize: 12, color: t.muted),
                ),
                const SizedBox(height: 10),
                Flexible(
                  child: rules.isEmpty
                      ? const NpEmptyState(message: '暂无高亮规则，可点击下方「新增规则」或「恢复默认」。')
                      : ListView.separated(
                          shrinkWrap: true,
                          itemCount: rules.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 6),
                          itemBuilder: (_, i) {
                            final r = rules[i];
                            return Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              decoration: BoxDecoration(
                                color: t.surface2,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: t.border),
                              ),
                              child: Row(
                                children: [
                                  Checkbox(
                                    value: r.enabled,
                                    visualDensity: VisualDensity.compact,
                                    onChanged: (v) => setDlg(() => rules[i] = r.copyWith(enabled: v == true)),
                                  ),
                                  Container(
                                    width: 10,
                                    height: 10,
                                    decoration: BoxDecoration(
                                      color: swatchColor(r.ansiCode),
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          r.name,
                                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink),
                                        ),
                                        Text(
                                          r.pattern,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: kMonoStyle.copyWith(fontSize: 11, color: t.muted),
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: '编辑',
                                    visualDensity: VisualDensity.compact,
                                    icon: Icon(Icons.edit_outlined, size: 17, color: t.ink2),
                                    onPressed: () async {
                                      final updated = await editSingle(ctx, rule: r);
                                      if (updated != null && ctx.mounted) {
                                        setDlg(() => rules[i] = updated);
                                      }
                                    },
                                  ),
                                  IconButton(
                                    tooltip: '删除',
                                    visualDensity: VisualDensity.compact,
                                    icon: Icon(Icons.delete_outline_rounded, size: 17, color: t.err),
                                    onPressed: () => setDlg(() => rules.removeAt(i)),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    NpGhostButton(
                      label: '新增规则',
                      icon: Icons.add_rounded,
                      height: 32,
                      onPressed: () async {
                        final created = await editSingle(ctx);
                        if (created != null && ctx.mounted) {
                          setDlg(() => rules.add(created));
                        }
                      },
                    ),
                    NpGhostButton(
                      label: '恢复默认',
                      icon: Icons.restore_rounded,
                      height: 32,
                      onPressed: () => setDlg(() {
                        rules
                          ..clear()
                          ..addAll(kDefaultHighlightRules);
                      }),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, List<HighlightRule>.from(rules)),
              child: const Text('保存并应用'),
            ),
          ],
        );
      },
    ),
  );
}

/// Captures a device configuration snapshot either via SSH `exec` or from the
/// current terminal scrollback buffer (fallback for switches rejecting SSH exec,
/// as well as Telnet / Serial / Local Shell sessions).
Future<SnapshotSaveResult?> showCaptureSnapshotDialog(
  BuildContext context, {
  required String deviceName,
  required String host,
  required String bufferText,
  SSHClient? sshClient,
}) async {
  final nameCtrl = TextEditingController(text: deviceName);
  final hostCtrl = TextEditingController(text: host);
  var vendor = 'huawei';
  final cmdCtrl = TextEditingController(text: snapshotCommandForVendor(vendor));
  final noteCtrl = TextEditingController();
  var busy = false;
  String? error;

  final res = await showDialog<SnapshotSaveResult>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlg) {
        final t = NetPulseTokens.of(ctx);
        Future<void> saveText(String content, String source) async {
          final saved = await ConfigSnapshotStore.saveSnapshot(
            deviceName: nameCtrl.text.trim(),
            host: hostCtrl.text.trim(),
            vendor: vendor,
            command: cmdCtrl.text.trim(),
            source: source,
            note: noteCtrl.text.trim(),
            content: content,
          );
          if (!ctx.mounted) return;
          if (saved.error != null) {
            setDlg(() {
              busy = false;
              error = saved.error;
            });
            return;
          }
          Navigator.pop(ctx, saved);
        }

        Future<void> runSsh() async {
          final client = sshClient;
          if (client == null || busy) return;
          final cmd = cmdCtrl.text.trim();
          if (cmd.isEmpty) {
            setDlg(() => error = '请输入要执行的配置查看命令');
            return;
          }
          setDlg(() {
            busy = true;
            error = null;
          });
          try {
            final bytes = await client.run(cmd).timeout(const Duration(seconds: 25));
            final text = TextEncodingUtils.decodeNetworkText(bytes);
            if (text.trim().isEmpty) {
              if (!ctx.mounted) return;
              setDlg(() {
                busy = false;
                error = '远端命令返回为空。若交换机禁用了 SSH exec 通道，请先在终端执行命令后再点「从当前终端缓冲保存」。';
              });
              return;
            }
            await saveText(text, 'ssh');
          } catch (e) {
            if (!ctx.mounted) return;
            setDlg(() {
              busy = false;
              error = 'SSH 远程拉取失败（部分交换机不支持 exec 通道）：$e\n可改用「从当前终端缓冲保存」。';
            });
          }
        }

        return AlertDialog(
          title: const Text('抓取并保存配置快照'),
          content: SizedBox(
            width: 500,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: '设备名称'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: hostCtrl,
                    decoration: const InputDecoration(labelText: '主机 IP / 域名（用于归组）'),
                  ),
                  const SizedBox(height: 10),
                  const Text('厂商默认命令', style: TextStyle(fontSize: 12)),
                  const SizedBox(height: 4),
                  NpDropdown<String>(
                    value: vendor,
                    items: kAssetVendors,
                    onChanged: (v) => setDlg(() {
                      vendor = v;
                      cmdCtrl.text = snapshotCommandForVendor(v);
                    }),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: cmdCtrl,
                    style: kMonoStyle.copyWith(fontSize: 12),
                    decoration: const InputDecoration(labelText: '采集命令（SSH 拉取使用）'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(labelText: '备注（可选，例如：割接前基线）'),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '当前终端缓冲约 ${formatBytes(utf8.encode(bufferText).length)}（单份快照上限 512 KB）。',
                    style: TextStyle(fontSize: 11.5, color: t.muted),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 8),
                    NpBanner(tone: NpTone.err, icon: Icons.error_outline_rounded, message: error!),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            OutlinedButton(
              onPressed: busy
                  ? null
                  : () async {
                      setDlg(() {
                        busy = true;
                        error = null;
                      });
                      await saveText(bufferText, 'buffer');
                    },
              child: const Text('从当前终端缓冲保存'),
            ),
            if (sshClient != null)
              FilledButton(
                onPressed: busy ? null : runSsh,
                child: busy
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Text('SSH 远程拉取并保存'),
              ),
          ],
        );
      },
    ),
  );

  nameCtrl.dispose();
  hostCtrl.dispose();
  cmdCtrl.dispose();
  noteCtrl.dispose();
  return res;
}

import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/neteng_models.dart';
import '../../../core/models/terminal_models.dart';
import '../../../core/services/remote_bench_service.dart';
import '../../../core/services/sftp_service.dart';
import '../../../core/services/ssh_transport.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/neteng_utils.dart';
import '../../../core/utils/platform_info.dart';
import '../../../core/utils/text_encoding.dart';
import '../../../core/widgets/np_components.dart';

/// v2.4.0 dialogs: SFTP inline text editor (<= 2 MB, Diff preview, .bak),
/// SSH `-L/-R` port forwarding, batch read-only exec, remote bench launcher, and Windows `mstsc`.

Future<bool> showSftpTextEditorDialog(
  BuildContext context, {
  required SftpService sftp,
  required String remotePath,
  required String initialText,
  String charset = 'utf-8',
  required void Function(bool asBefore, String text) onSendToDiff,
}) async {
  final ctrl = TextEditingController(text: initialText);
  final findCtrl = TextEditingController();
  var backup = true;
  var showDiff = false;
  var saving = false;
  String? error;
  var savedAny = false;
  var baseline = initialText;
  var findOffset = 0;

  Future<void> doSave(BuildContext ctx, StateSetter setS) async {
    if (saving) return;
    final current = ctrl.text;
    if (current == baseline) {
      showNotice(ctx, '内容无变化');
      return;
    }
    setS(() {
      saving = true;
      error = null;
    });
    try {
      await sftp.writeTextFile(
        remotePath,
        current,
        backupOriginal: backup ? baseline : null,
        charset: charset,
      );
      baseline = current;
      savedAny = true;
      if (!ctx.mounted) return;
      setS(() {
        saving = false;
        showDiff = false;
      });
      showNotice(ctx, backup ? '已保存并写入 .bak 备份' : '已保存写回远端');
    } catch (e) {
      if (!ctx.mounted) return;
      setS(() {
        saving = false;
        error = '保存失败：$e';
      });
    }
  }

  void findNext(BuildContext ctx) {
    final q = findCtrl.text;
    if (q.isEmpty) return;
    final hay = ctrl.text.toLowerCase();
    final needle = q.toLowerCase();
    var idx = hay.indexOf(needle, findOffset.clamp(0, hay.length));
    if (idx < 0 && findOffset > 0) idx = hay.indexOf(needle, 0);
    if (idx < 0) {
      showNotice(ctx, '未找到「$q」');
      return;
    }
    findOffset = idx + needle.length;
    ctrl.selection = TextSelection(baseOffset: idx, extentOffset: idx + needle.length);
  }

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        final t = NetPulseTokens.of(ctx);
        final dirty = ctrl.text != baseline;
        final lines = ctrl.text.split('\n').length;
        final bytes = utf8.encode(ctrl.text).length;
        final diff = showDiff ? NetengUtils.diffConfigs(baseline, ctrl.text) : null;

        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyS, control: true): () => unawaited(doSave(ctx, setS)),
            const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () => unawaited(doSave(ctx, setS)),
          },
          child: AlertDialog(
            backgroundColor: t.surface,
            titlePadding: const EdgeInsets.fromLTRB(16, 14, 12, 6),
            contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            title: Row(
              children: [
                Icon(Icons.edit_note_rounded, size: 20, color: t.accent),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${remotePath.split('/').last}${dirty ? " *" : ""}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: monoText(ctx, size: 13.5, weight: FontWeight.w700, color: t.ink),
                  ),
                ),
                Text(
                  '$lines 行 · ${formatBytes(bytes)} · ${DecodedTextResult(text: '', charset: charset).displayLabel}',
                  style: monoText(ctx, size: 11, color: t.muted),
                ),
              ],
            ),
            content: SizedBox(
              width: 760,
              height: 480,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(remotePath, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: monoText(ctx, size: 11, color: t.muted)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SizedBox(
                        width: 190,
                        height: 30,
                        child: TextField(
                          controller: findCtrl,
                          style: monoText(ctx, size: 11.5),
                          decoration: const InputDecoration(
                            hintText: '查找文本…',
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                          ),
                          onSubmitted: (_) => findNext(ctx),
                        ),
                      ),
                      NpGhostButton(label: '下一个', height: 28, onPressed: () => findNext(ctx)),
                      NpGhostButton(
                        label: showDiff ? '返回编辑' : 'Diff 预览',
                        icon: Icons.difference_outlined,
                        height: 28,
                        active: showDiff,
                        onPressed: () => setS(() => showDiff = !showDiff),
                      ),
                      NpGhostButton(
                        label: '送入 Diff(A)',
                        height: 28,
                        onPressed: () {
                          onSendToDiff(true, ctrl.text);
                          Navigator.of(ctx).pop();
                        },
                      ),
                      NpGhostButton(
                        label: '送入 Diff(B)',
                        height: 28,
                        onPressed: () {
                          onSendToDiff(false, ctrl.text);
                          Navigator.of(ctx).pop();
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Checkbox(
                        value: backup,
                        visualDensity: VisualDensity.compact,
                        onChanged: (v) => setS(() => backup = v == true),
                      ),
                      Text('保存前写入 .bak 备份（支持 Ctrl/⌘+S）', style: TextStyle(fontSize: 12, color: t.ink2)),
                    ],
                  ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(error!, style: TextStyle(fontSize: 12, color: t.err)),
                    ),
                  Expanded(
                    child: showDiff && diff != null
                        ? Container(
                            decoration: BoxDecoration(
                              color: t.logBg,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: t.border),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  child: Text(
                                    '保存前差异预览：+${diff.added} / -${diff.removed} / =${diff.unchanged}',
                                    style: monoText(ctx, size: 11.5, color: t.muted),
                                  ),
                                ),
                                Divider(height: 1, color: t.border),
                                Expanded(
                                  child: ListView.builder(
                                    itemCount: diff.lines.length,
                                    itemBuilder: (_, i) {
                                      final l = diff.lines[i];
                                      final bg = switch (l.kind) {
                                        DiffKind.added => t.okSoft,
                                        DiffKind.removed => t.errSoft,
                                        DiffKind.equal => Colors.transparent,
                                      };
                                      final fg = switch (l.kind) {
                                        DiffKind.added => t.ok,
                                        DiffKind.removed => t.err,
                                        DiffKind.equal => t.ink2,
                                      };
                                      final mark = switch (l.kind) {
                                        DiffKind.added => '+',
                                        DiffKind.removed => '-',
                                        DiffKind.equal => ' ',
                                      };
                                      return Container(
                                        color: bg,
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                                        child: Text('$mark ${l.text}', style: monoText(ctx, size: 11.5, color: fg)),
                                      );
                                    },
                                  ),
                                ),
                              ],
                            ),
                          )
                        : TextField(
                            controller: ctrl,
                            expands: true,
                            maxLines: null,
                            minLines: null,
                            textAlignVertical: TextAlignVertical.top,
                            onChanged: (_) => setS(() {}),
                            style: monoText(ctx, size: 12),
                            decoration: const InputDecoration(
                              contentPadding: EdgeInsets.all(10),
                              border: OutlineInputBorder(),
                            ),
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.of(ctx).pop(),
                child: Text(dirty ? '放弃更改并关闭' : '关闭'),
              ),
              if (dirty && !showDiff)
                NpGhostButton(
                  label: '预览后保存',
                  height: 36,
                  onPressed: saving ? null : () => setS(() => showDiff = true),
                ),
              NpCtaButton(
                label: '保存写回',
                height: 36,
                loading: saving,
                onPressed: dirty ? () => unawaited(doSave(ctx, setS)) : null,
              ),
            ],
          ),
        );
      },
    ),
  );
  ctrl.dispose();
  findCtrl.dispose();
  return savedAny;
}

Future<void> showSshTunnelsDialog(
  BuildContext context, {
  required SshTransport transport,
}) async {
  var dir = 'local'; // 'local' | 'remote'
  final bindHostCtrl = TextEditingController(text: '127.0.0.1');
  final bindPortCtrl = TextEditingController(text: '18080');
  final targetHostCtrl = TextEditingController(text: '127.0.0.1');
  final targetPortCtrl = TextEditingController(text: '80');
  var busy = false;
  String? err;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        final t = NetPulseTokens.of(ctx);
        final list = transport.tunnels;
        return AlertDialog(
          backgroundColor: t.surface,
          title: Text('SSH 端口转发（-L / -R）', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink)),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: NpSegmented<String>(
                      value: dir,
                      items: const [('local', '本地转发 -L'), ('remote', '远程转发 -R')],
                      onChanged: (v) => setS(() => dir = v),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    dir == 'local'
                        ? '默认仅监听本机 127.0.0.1，经 SSH 隧道转发至远端内网目标。'
                        : '由远端 SSH 服务器监听端口并回连到本机可达目标（受 sshd GatewayPorts 限制）。',
                    style: TextStyle(fontSize: 11.5, color: t.muted),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      SizedBox(
                        width: 150,
                        child: TextField(
                          controller: bindHostCtrl,
                          style: monoText(ctx, size: 12),
                          decoration: const InputDecoration(labelText: '监听地址', isDense: true),
                        ),
                      ),
                      SizedBox(
                        width: 78,
                        child: TextField(
                          controller: bindPortCtrl,
                          keyboardType: TextInputType.number,
                          style: monoText(ctx, size: 12),
                          decoration: const InputDecoration(labelText: '监听端口', isDense: true),
                        ),
                      ),
                      SizedBox(
                        width: 150,
                        child: TextField(
                          controller: targetHostCtrl,
                          style: monoText(ctx, size: 12),
                          decoration: const InputDecoration(labelText: '目标主机', isDense: true),
                        ),
                      ),
                      SizedBox(
                        width: 78,
                        child: TextField(
                          controller: targetPortCtrl,
                          keyboardType: TextInputType.number,
                          style: monoText(ctx, size: 12),
                          decoration: const InputDecoration(labelText: '目标端口', isDense: true),
                        ),
                      ),
                    ],
                  ),
                  if (err != null) ...[
                    const SizedBox(height: 6),
                    Text(err!, style: TextStyle(fontSize: 12, color: t.err)),
                  ],
                  const SizedBox(height: 10),
                  NpCtaButton(
                    label: '启动隧道',
                    icon: Icons.add_link_rounded,
                    height: 34,
                    loading: busy,
                    onPressed: () async {
                      final bp = int.tryParse(bindPortCtrl.text.trim()) ?? 0;
                      final tp = int.tryParse(targetPortCtrl.text.trim()) ?? 0;
                      if (tp <= 0 || tp > 65535) {
                        setS(() => err = '请输入有效目标端口 (1–65535)');
                        return;
                      }
                      setS(() {
                        busy = true;
                        err = null;
                      });
                      try {
                        if (dir == 'local') {
                          await transport.startLocalForward(
                            bindHost: bindHostCtrl.text.trim(),
                            bindPort: bp,
                            targetHost: targetHostCtrl.text.trim(),
                            targetPort: tp,
                          );
                        } else {
                          await transport.startRemoteForward(
                            bindHost: bindHostCtrl.text.trim(),
                            bindPort: bp,
                            targetHost: targetHostCtrl.text.trim(),
                            targetPort: tp,
                          );
                        }
                        if (ctx.mounted) setS(() => busy = false);
                      } catch (e) {
                        if (ctx.mounted) {
                          setS(() {
                            busy = false;
                            err = '$e';
                          });
                        }
                      }
                    },
                  ),
                  const SizedBox(height: 14),
                  Text('活跃隧道 (${list.length})', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: t.ink2)),
                  const SizedBox(height: 6),
                  if (list.isEmpty)
                    Text('暂无运行中的端口转发；断开 SSH 会话时将自动关闭全部隧道。', style: TextStyle(fontSize: 12, color: t.muted))
                  else
                    for (final item in list)
                      Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: t.surface2,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: t.border),
                        ),
                        child: Row(
                          children: [
                            Expanded(child: SelectableText(item.summary, style: monoText(ctx, size: 11.5))),
                            TextButton(
                              onPressed: () async {
                                await transport.stopForward(item.id);
                                if (ctx.mounted) setS(() {});
                              },
                              child: Text('停止', style: TextStyle(color: t.err, fontSize: 12)),
                            ),
                          ],
                        ),
                      ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('关闭')),
          ],
        );
      },
    ),
  );
  bindHostCtrl.dispose();
  bindPortCtrl.dispose();
  targetHostCtrl.dispose();
  targetPortCtrl.dispose();
}

Future<void> showBatchExecDialog(
  BuildContext context, {
  required List<({String id, String label, SSHClient? ssh, TerminalProtocol protocol})> tabs,
}) async {
  final selected = <String>{for (final t in tabs) if (t.ssh != null) t.id};
  final cmdCtrl = TextEditingController(text: 'uptime');
  var running = false;
  List<BatchExecResult> results = const [];
  const presets = ['uptime', 'uname -sr', 'df -h /', 'free -h', 'ip -br a', 'display version', 'show version'];

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        final t = NetPulseTokens.of(ctx);
        return AlertDialog(
          backgroundColor: t.surface,
          title: Text('多机批量只读巡检（SSH exec）', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink)),
          content: SizedBox(
            width: 680,
            height: 460,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('通过各已连接 SSH 标签的独立 exec 通道并发执行只读命令，不干扰主交互终端。', style: TextStyle(fontSize: 12, color: t.muted)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final item in tabs)
                      item.ssh != null
                          ? NpFilterChip(
                              label: item.label,
                              selected: selected.contains(item.id),
                              onTap: () => setS(() {
                                if (!selected.add(item.id)) selected.remove(item.id);
                              }),
                            )
                          : Tooltip(
                              message: '仅已连接的 SSH 支持独立 exec；Telnet/Serial 请使用底部命令广播',
                              child: NpPill('${item.label} (不支持)', tone: NpTone.muted),
                            ),
                  ],
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final p in presets)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: NpFilterChip(
                            label: p,
                            mono: true,
                            selected: cmdCtrl.text.trim() == p,
                            onTap: () => setS(() => cmdCtrl.text = p),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 36,
                        child: TextField(
                          controller: cmdCtrl,
                          style: monoText(ctx, size: 12),
                          decoration: const InputDecoration(
                            hintText: '输入只读巡检命令…',
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    NpCtaButton(
                      label: '并发执行',
                      icon: Icons.play_arrow_rounded,
                      height: 36,
                      loading: running,
                      onPressed: selected.isEmpty || cmdCtrl.text.trim().isEmpty
                          ? null
                          : () async {
                              final cmd = cmdCtrl.text.trim();
                              setS(() {
                                running = true;
                                results = const [];
                              });
                              final targets = tabs.where((e) => selected.contains(e.id) && e.ssh != null).toList();
                              final out = await Future.wait(targets.map((target) async {
                                final sw = Stopwatch()..start();
                                try {
                                  final r = await target.ssh!
                                      .runWithResult(cmd, runInPty: false)
                                      .timeout(const Duration(seconds: 10));
                                  sw.stop();
                                  final text = TextEncodingUtils.decodeNetworkText(r.output).trimRight();
                                  return BatchExecResult(
                                    tabId: target.id,
                                    label: target.label,
                                    command: cmd,
                                    output: text,
                                    exitCode: r.exitCode,
                                    elapsedMs: sw.elapsedMilliseconds,
                                  );
                                } catch (e) {
                                  sw.stop();
                                  return BatchExecResult(
                                    tabId: target.id,
                                    label: target.label,
                                    command: cmd,
                                    output: '',
                                    elapsedMs: sw.elapsedMilliseconds,
                                    error: '$e',
                                  );
                                }
                              }));
                              if (ctx.mounted) {
                                setS(() {
                                  running = false;
                                  results = out;
                                });
                              }
                            },
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: results.isEmpty
                      ? Center(child: Text('勾选目标并点击「并发执行」查看结果', style: TextStyle(fontSize: 12, color: t.muted)))
                      : ListView.separated(
                          itemCount: results.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (_, i) {
                            final r = results[i];
                            final ok = r.error == null && (r.exitCode == null || r.exitCode == 0);
                            return Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: t.logBg,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: ok ? t.border : t.errBorder),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Text(r.label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: t.ink)),
                                      const SizedBox(width: 8),
                                      NpPill(
                                        r.error != null ? '失败' : 'exit=${r.exitCode ?? 0}',
                                        tone: ok ? NpTone.ok : NpTone.err,
                                        mono: true,
                                      ),
                                      const Spacer(),
                                      Text('${r.elapsedMs} ms', style: monoText(ctx, size: 11, color: t.muted)),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  SelectableText(
                                    r.error ?? (r.output.isEmpty ? '(无输出)' : r.output),
                                    style: monoText(ctx, size: 11.5, color: r.error != null ? t.err : t.ink2),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
          actions: [
            if (results.isNotEmpty) ...[
              TextButton(
                onPressed: () {
                  final csv = StringBuffer('host,command,exit_code,elapsed_ms,output,error\n');
                  for (final r in results) {
                    csv.writeln('${csvEscape(r.label)},${csvEscape(r.command)},${r.exitCode ?? ""},${r.elapsedMs},${csvEscape(r.output)},${csvEscape(r.error)}');
                  }
                  unawaited(copyWithToast(ctx, csv.toString(), label: '已复制巡检 CSV'));
                },
                child: const Text('复制 CSV'),
              ),
              TextButton(
                onPressed: () {
                  final txt = results.map((r) => '===== ${r.label} (${r.elapsedMs} ms, exit=${r.exitCode ?? 0}) =====\n${r.error ?? r.output}').join('\n\n');
                  unawaited(copyWithToast(ctx, txt, label: '已复制巡检汇总文本'));
                },
                child: const Text('复制汇总'),
              ),
            ],
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('关闭')),
          ],
        );
      },
    ),
  );
  cmdCtrl.dispose();
}

Future<void> showRemoteBenchDialog(
  BuildContext context, {
  required SshTransport transport,
  required String host,
  RemoteBenchInfo? existing,
  required ValueChanged<RemoteBenchInfo?> onChanged,
  required void Function(RemoteBenchInfo info) onOpenSpeedtest,
}) async {
  var probing = true;
  var hasIperf3 = false;
  var hasPython3 = false;
  var isLinux = false;
  var engine = 'netpulse';
  final portCtrl = TextEditingController(text: '5209');
  final tokenCtrl = TextEditingController(text: RemoteBenchService.randomToken());
  var busy = false;
  String? err;
  var active = existing;
  var probeStarted = false;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        if (!probeStarted) {
          probeStarted = true;
          unawaited(RemoteBenchService.probeCapabilities(transport.client).then((cap) {
            if (!ctx.mounted) return;
            setS(() {
              probing = false;
              hasIperf3 = cap.hasIperf3;
              hasPython3 = cap.hasPython3;
              isLinux = cap.isLinux;
              if (!hasPython3 && hasIperf3) {
                engine = 'iperf3';
                portCtrl.text = '5201';
              }
            });
          }).catchError((Object e) {
            if (!ctx.mounted) return;
            setS(() {
              probing = false;
              err = '环境探测失败：$e';
            });
          }));
        }
        final t = NetPulseTokens.of(ctx);
        return AlertDialog(
          backgroundColor: t.surface,
          title: Text('SSH 一键远端拉起打流服务端', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink)),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('目标主机：$host · 仅启动双端受控服务端，内置 30 分钟自动停止与清理。',
                      style: TextStyle(fontSize: 12, color: t.muted)),
                  const SizedBox(height: 10),
                  if (probing)
                    const Row(
                      children: [
                        SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                        SizedBox(width: 8),
                        Text('正在探测远端 python3 / iperf3…', style: TextStyle(fontSize: 12)),
                      ],
                    )
                  else
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        NpPill(isLinux ? 'Linux ✓' : '非 Linux / 受限', tone: isLinux ? NpTone.ok : NpTone.warn),
                        NpPill(hasPython3 ? 'python3 ✓' : 'python3 未安装', tone: hasPython3 ? NpTone.ok : NpTone.muted),
                        NpPill(hasIperf3 ? 'iperf3 ✓' : 'iperf3 未安装', tone: hasIperf3 ? NpTone.ok : NpTone.muted),
                      ],
                    ),
                  const SizedBox(height: 12),
                  if (active != null) ...[
                    NpBanner(
                      tone: NpTone.ok,
                      icon: Icons.check_circle_outline_rounded,
                      title: '远端 ${active!.engine == 'iperf3' ? 'iperf3 -s -1' : 'netpulse-bench.py'} 已启动',
                      message: '地址：${active!.host}:${active!.port}'
                          '${active!.token.isNotEmpty ? " · 配对码：${active!.token}" : ""}\n'
                          '手动清理：${active!.cleanupCommand}',
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        NpCtaButton(
                          label: '前往打流中心',
                          icon: Icons.shutter_speed_rounded,
                          height: 34,
                          onPressed: () {
                            final info = active!;
                            Navigator.of(ctx).pop();
                            onOpenSpeedtest(info);
                          },
                        ),
                        NpGhostButton(
                          label: '复制清理命令',
                          height: 34,
                          onPressed: () => unawaited(copyWithToast(ctx, active!.cleanupCommand, label: '已复制清理命令')),
                        ),
                        NpGhostButton(
                          label: '停止并清理',
                          icon: Icons.stop_rounded,
                          height: 34,
                          onPressed: busy
                              ? null
                              : () async {
                                  setS(() => busy = true);
                                  try {
                                    await RemoteBenchService.stopRemote(transport.client, active!);
                                    active = null;
                                    onChanged(null);
                                  } catch (e) {
                                    err = '停止失败：$e';
                                  }
                                  if (ctx.mounted) setS(() => busy = false);
                                },
                        ),
                      ],
                    ),
                  ] else ...[
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: NpSegmented<String>(
                        value: engine,
                        items: const [('netpulse', 'NetPulse v2 (python3)'), ('iperf3', 'iperf3 -s -1')],
                        onChanged: (v) => setS(() {
                          engine = v;
                          portCtrl.text = v == 'iperf3' ? '5201' : '5209';
                        }),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        SizedBox(
                          width: 110,
                          child: TextField(
                            controller: portCtrl,
                            keyboardType: TextInputType.number,
                            style: monoText(ctx, size: 12),
                            decoration: const InputDecoration(labelText: '监听端口', isDense: true),
                          ),
                        ),
                        if (engine == 'netpulse') ...[
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: tokenCtrl,
                              style: monoText(ctx, size: 12),
                              decoration: const InputDecoration(labelText: '6 位配对码（防误连）', isDense: true),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 10),
                    NpCtaButton(
                      label: engine == 'netpulse' ? '下发脚本并启动' : '启动 iperf3 -s -1',
                      icon: Icons.rocket_launch_outlined,
                      height: 36,
                      loading: busy,
                      onPressed: probing || (engine == 'netpulse' ? !hasPython3 : !hasIperf3)
                          ? null
                          : () async {
                              setS(() {
                                busy = true;
                                err = null;
                              });
                              try {
                                final port = int.tryParse(portCtrl.text.trim()) ?? (engine == 'iperf3' ? 5201 : 5209);
                                final info = engine == 'iperf3'
                                    ? await RemoteBenchService.launchIperf3(transport.client, host: host, port: port)
                                    : await RemoteBenchService.launchNetPulseBench(
                                        transport.client,
                                        host: host,
                                        port: port,
                                        token: tokenCtrl.text.trim(),
                                      );
                                active = info;
                                onChanged(info);
                              } catch (e) {
                                err = '$e'.replaceFirst('Bad state: ', '');
                              }
                              if (ctx.mounted) setS(() => busy = false);
                            },
                    ),
                  ],
                  if (err != null) ...[
                    const SizedBox(height: 8),
                    Text(err!, style: TextStyle(fontSize: 12, color: t.err)),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('关闭')),
          ],
        );
      },
    ),
  );
  portCtrl.dispose();
  tokenCtrl.dispose();
}

Future<void> showMstscDialog(BuildContext context, {String initialHost = ''}) async {
  final hostCtrl = TextEditingController(text: initialHost);
  final portCtrl = TextEditingController(text: '3389');
  String? err;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        final t = NetPulseTokens.of(ctx);
        return AlertDialog(
          backgroundColor: t.surface,
          title: Text('唤起 Windows 远程桌面 (mstsc)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink)),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!PlatformInfo.isWindows)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 8),
                    child: NpBanner(
                      tone: NpTone.warn,
                      message: '当前非 Windows 平台，无法调用系统 mstsc.exe（NetPulse 不内置 FreeRDP）。',
                    ),
                  ),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: hostCtrl,
                        style: monoText(ctx, size: 12.5),
                        decoration: const InputDecoration(labelText: '目标主机 / IP'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 82,
                      child: TextField(
                        controller: portCtrl,
                        keyboardType: TextInputType.number,
                        style: monoText(ctx, size: 12.5),
                        decoration: const InputDecoration(labelText: '端口'),
                      ),
                    ),
                  ],
                ),
                if (err != null) ...[
                  const SizedBox(height: 6),
                  Text(err!, style: TextStyle(fontSize: 12, color: t.err)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
            NpCtaButton(
              label: '启动 mstsc',
              height: 36,
              onPressed: PlatformInfo.isWindows
                  ? () async {
                      try {
                        final p = int.tryParse(portCtrl.text.trim()) ?? 3389;
                        await OpsLauncher.launchMstsc(hostCtrl.text.trim(), port: p);
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      } catch (e) {
                        setS(() => err = '$e');
                      }
                    }
                  : null,
            ),
          ],
        );
      },
    ),
  );
  hostCtrl.dispose();
  portCtrl.dispose();
}

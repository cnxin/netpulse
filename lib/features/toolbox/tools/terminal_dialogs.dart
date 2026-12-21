import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/terminal_models.dart';
import '../../../core/services/credential_vault.dart';
import '../../../core/services/terminal_transport.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/text_encoding.dart';
import '../../../core/widgets/np_components.dart';
import '../../../core/widgets/vault_dialog.dart';

/// Dialogs for the v2.3.0 Unified Terminal Workbench.

Future<({TerminalSecret secret, String authType, bool saveToVault})?> showSshAuthDialog(
  BuildContext context, {
  required String endpoint,
  required String initialAuthType,
  required bool canOfferSave,
  required bool vaultUnlocked,
}) async {
  var authType = initialAuthType == 'key' ? 'key' : 'password';
  var saveToVault = false;
  var obscure = true;
  final pwCtrl = TextEditingController();
  final keyCtrl = TextEditingController();
  final ppCtrl = TextEditingController();

  final res = await showDialog<({TerminalSecret secret, String authType, bool saveToVault})>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        final t = NetPulseTokens.of(ctx);
        return AlertDialog(
          backgroundColor: t.surface,
          title: Text('SSH 身份验证', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink)),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('目标：$endpoint', style: monoText(ctx, size: 12, color: t.muted)),
                  const SizedBox(height: 12),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: NpSegmented<String>(
                      value: authType,
                      items: const [('password', '密码认证'), ('key', '私钥 (PEM)')],
                      onChanged: (v) => setS(() => authType = v),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (authType == 'password') ...[
                    TextField(
                      controller: pwCtrl,
                      obscureText: obscure,
                      autofocus: true,
                      onSubmitted: (_) {
                        Navigator.of(ctx).pop((
                          secret: TerminalSecret(password: pwCtrl.text),
                          authType: authType,
                          saveToVault: saveToVault,
                        ));
                      },
                      decoration: InputDecoration(
                        labelText: '密码',
                        hintText: '输入 SSH 登录密码（默认仅保留本次会话）',
                        suffixIcon: IconButton(
                          icon: Icon(obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 18),
                          onPressed: () => setS(() => obscure = !obscure),
                        ),
                      ),
                    ),
                  ] else ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('OpenSSH / PEM 私钥', style: TextStyle(fontSize: 12, color: t.muted)),
                        TextButton.icon(
                          icon: const Icon(Icons.upload_file_rounded, size: 15),
                          label: const Text('从文件导入', style: TextStyle(fontSize: 12)),
                          onPressed: () async {
                            try {
                              final f = await openFile();
                              if (f == null) return;
                              final bytes = await f.readAsBytes();
                              final content = TextEncodingUtils.decodeBytes(bytes).text;
                              setS(() => keyCtrl.text = content);
                            } catch (_) {}
                          },
                        ),
                      ],
                    ),
                    TextField(
                      controller: keyCtrl,
                      maxLines: 5,
                      style: monoText(ctx, size: 11.5),
                      decoration: const InputDecoration(
                        hintText: '-----BEGIN OPENSSH PRIVATE KEY-----',
                        alignLabelWithHint: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: ppCtrl,
                      obscureText: obscure,
                      decoration: const InputDecoration(
                        labelText: '私钥口令（Passphrase，可选）',
                        hintText: '无口令请留空',
                      ),
                    ),
                  ],
                  if (canOfferSave) ...[
                    const SizedBox(height: 10),
                    CheckboxListTile(
                      value: saveToVault,
                      onChanged: (v) => setS(() => saveToVault = v == true),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(
                        vaultUnlocked ? '保存到本地加密凭据库（AES-256-GCM）' : '保存到本地加密凭据库（需先解锁/设置主密码）',
                        style: TextStyle(fontSize: 12, color: t.ink2),
                      ),
                    ),
                  ] else ...[
                    const SizedBox(height: 8),
                    Text('提示：临时连接凭据仅保存在本次内存，断开或关闭后自动清除。', style: TextStyle(fontSize: 11.5, color: t.muted)),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
            NpCtaButton(
              label: '连接',
              height: 36,
              onPressed: () {
                Navigator.of(ctx).pop((
                  secret: TerminalSecret(
                    password: pwCtrl.text,
                    privateKeyPem: keyCtrl.text,
                    passphrase: ppCtrl.text,
                  ),
                  authType: authType,
                  saveToVault: saveToVault,
                ));
              },
            ),
          ],
        );
      },
    ),
  );
  pwCtrl.dispose();
  keyCtrl.dispose();
  ppCtrl.dispose();
  return res;
}

Future<bool> showHostKeyVerifyDialog(
  BuildContext context, {
  required String hostKeyId,
  required String keyType,
  required String fingerprint,
  KnownHostEntry? existing,
}) async {
  final changed = existing != null && existing.sha256Fingerprint != fingerprint;
  final res = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) {
      final t = NetPulseTokens.of(ctx);
      return AlertDialog(
        backgroundColor: t.surface,
        title: Row(
          children: [
            Icon(
              changed ? Icons.warning_amber_rounded : Icons.verified_user_outlined,
              color: changed ? t.err : t.accent,
              size: 20,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                changed ? '主机指纹已变更！' : '首次连接主机指纹校验',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: changed ? t.err : t.ink),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (changed) ...[
                  const NpBanner(
                    tone: NpTone.err,
                    icon: Icons.gpp_bad_outlined,
                    title: '可能存在中间人攻击 (MITM) 或远端已重装系统',
                    message: '除非你确认管理员更换了该主机的 SSH 密钥或重装了系统，否则请立即断开并核实。',
                  ),
                  const SizedBox(height: 12),
                ] else ...[
                  Text('尚未记录该主机的公钥指纹，请核对后决定是否信任（TOFU）：', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                  const SizedBox(height: 10),
                ],
                _fpBox(ctx, '主机', hostKeyId),
                const SizedBox(height: 6),
                _fpBox(ctx, '算法', keyType),
                const SizedBox(height: 6),
                if (changed) ...[
                  _fpBox(ctx, '原记录指纹', existing.sha256Fingerprint, tint: t.muted),
                  const SizedBox(height: 6),
                  _fpBox(ctx, '当前新指纹', fingerprint, tint: t.err),
                ] else
                  _fpBox(ctx, 'SHA-256 指纹', fingerprint, tint: t.accent),
              ],
            ),
          ),
        ),
        actions: changed
            ? [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: Text('仍要信任并覆盖', style: TextStyle(color: t.err, fontSize: 12.5)),
                ),
                NpCtaButton(
                  label: '断开连接',
                  height: 36,
                  onPressed: () => Navigator.of(ctx).pop(false),
                ),
              ]
            : [
                TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('拒绝')),
                NpCtaButton(
                  label: '信任并连接',
                  height: 36,
                  onPressed: () => Navigator.of(ctx).pop(true),
                ),
              ],
      );
    },
  );
  return res == true;
}

Widget _fpBox(BuildContext context, String label, String value, {Color? tint}) {
  final t = NetPulseTokens.of(context);
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(
      color: t.surface2,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: t.border),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 11, color: t.muted)),
        const SizedBox(height: 2),
        SelectableText(value, style: monoText(context, size: 11.5, color: tint ?? t.ink)),
      ],
    ),
  );
}

Future<bool> showVaultDialog(BuildContext context, {required bool hasVault}) async {
  final vault = CredentialVault.instance;
  final pwCtrl = TextEditingController();
  final confirmCtrl = TextEditingController();
  String? err;
  var busy = false;
  var exists = hasVault;

  final changed = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        final t = NetPulseTokens.of(ctx);
        if (vault.isUnlocked) {
          return AlertDialog(
            backgroundColor: t.surface,
            title: Text('本地加密凭据库', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink)),
            content: SizedBox(
              width: 380,
              child: Text(
                '当前已解锁（PBKDF2-HMAC-SHA256 100k + AES-256-GCM）。锁定后将立即清零内存密钥；导出会话 JSON 时永远不会包含任何密码或私钥。',
                style: TextStyle(fontSize: 12.5, color: t.ink2, height: 1.45),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('关闭')),
              TextButton(
                onPressed: () async {
                  final resetOk = await showVaultResetConfirmDialog(ctx);
                  if (resetOk && ctx.mounted) Navigator.of(ctx).pop(true);
                },
                child: Text('清空并重置', style: TextStyle(color: t.err)),
              ),
              NpCtaButton(
                label: '立即锁定',
                height: 36,
                onPressed: () {
                  vault.lock();
                  Navigator.of(ctx).pop(true);
                },
              ),
            ],
          );
        }
        return AlertDialog(
          backgroundColor: t.surface,
          title: Text(
            exists ? '解锁本地凭据库' : '创建本地加密凭据库',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink),
          ),
          content: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    exists
                        ? '输入主密码以解密已保存的 SSH 密码/私钥（导出会话时始终忽略凭据）。'
                        : '主密码不会上传或明文存储，遗忘后无法找回，仅可清空重置。',
                    style: TextStyle(fontSize: 12, color: t.muted, height: 1.4),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: pwCtrl,
                    obscureText: true,
                    autofocus: true,
                    decoration: InputDecoration(labelText: exists ? '主密码' : '设置主密码'),
                  ),
                  if (!exists) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: confirmCtrl,
                      obscureText: true,
                      decoration: const InputDecoration(labelText: '确认主密码'),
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
            if (exists)
              TextButton(
                onPressed: busy
                    ? null
                    : () async {
                        final resetOk = await showVaultResetConfirmDialog(ctx);
                        if (!resetOk || !ctx.mounted) return;
                        setS(() {
                          exists = false;
                          err = null;
                          pwCtrl.clear();
                          confirmCtrl.clear();
                        });
                      },
                child: Text('重置凭据库', style: TextStyle(color: t.err, fontSize: 12)),
              ),
            TextButton(onPressed: busy ? null : () => Navigator.of(ctx).pop(false), child: const Text('取消')),
            NpCtaButton(
              label: exists ? '解锁' : '创建并解锁',
              height: 36,
              loading: busy,
              onPressed: () async {
                final pw = pwCtrl.text;
                if (pw.length < 4) {
                  setS(() => err = '主密码至少 4 位');
                  return;
                }
                if (!exists && pw != confirmCtrl.text) {
                  setS(() => err = '两次输入的主密码不一致');
                  return;
                }
                setS(() {
                  busy = true;
                  err = null;
                });
                await Future<void>.delayed(const Duration(milliseconds: 16));
                final ok = await vault.unlockOrCreate(pw);
                if (!ctx.mounted) return;
                if (ok) {
                  Navigator.of(ctx).pop(true);
                } else {
                  setS(() {
                    busy = false;
                    err = '主密码错误，无法解密';
                  });
                }
              },
            ),
          ],
        );
      },
    ),
  );
  pwCtrl.dispose();
  confirmCtrl.dispose();
  return changed == true;
}

Future<TerminalSessionProfile?> showSaveSessionDialog(
  BuildContext context,
  TerminalSessionProfile initial, {
  List<TerminalSessionProfile> savedSshProfiles = const [],
}) async {
  final nameCtrl = TextEditingController(
    text: initial.name.isEmpty || initial.name == '新会话'
        ? (initial.protocol == TerminalProtocol.serial
            ? (initial.serialPath.isEmpty ? '串口会话' : initial.serialPath.split('/').last)
            : initial.protocol == TerminalProtocol.local
                ? (initial.serialPath.isEmpty ? '本地 Shell' : initial.serialPath.split(RegExp(r'[/\\]')).last)
                : (initial.host.isEmpty ? '新会话' : initial.host))
        : initial.name,
  );
  final groupCtrl = TextEditingController(text: initial.group.isEmpty ? '默认分组' : initial.group);
  final noteCtrl = TextEditingController(text: initial.note);
  var bs = initial.backspaceAsBs;
  var autoMon = initial.autoMonitor;
  var antiIdle = initial.antiIdleSec;
  final candidates = savedSshProfiles
      .where((p) => p.protocol == TerminalProtocol.ssh && p.id != initial.id && p.host.isNotEmpty)
      .toList();
  var hop1 = initial.jumpProfileIds.isNotEmpty && candidates.any((c) => c.id == initial.jumpProfileIds[0])
      ? initial.jumpProfileIds[0]
      : '';
  var hop2 = initial.jumpProfileIds.length > 1 &&
          initial.jumpProfileIds[1] != hop1 &&
          candidates.any((c) => c.id == initial.jumpProfileIds[1])
      ? initial.jumpProfileIds[1]
      : '';

  final res = await showDialog<TerminalSessionProfile>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        final t = NetPulseTokens.of(ctx);
        return AlertDialog(
          backgroundColor: t.surface,
          title: Text('保存会话配置', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink)),
          content: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: '会话名称')),
                  const SizedBox(height: 10),
                  TextField(controller: groupCtrl, decoration: const InputDecoration(labelText: '分组（如 核心交换 / 生产服务器）')),
                  const SizedBox(height: 10),
                  TextField(controller: noteCtrl, decoration: const InputDecoration(labelText: '备注（可选）')),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Text('反空闲心跳', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                      const Spacer(),
                      NpDropdown<int>(
                        value: const [0, 15, 30, 60, 120].contains(antiIdle) ? antiIdle : 30,
                        height: 34,
                        items: const [
                          (0, '关闭'),
                          (15, '15 秒'),
                          (30, '30 秒'),
                          (60, '60 秒'),
                          (120, '120 秒'),
                        ],
                        onChanged: (v) => setS(() => antiIdle = v),
                      ),
                    ],
                  ),
                  SwitchListTile(
                    value: bs,
                    onChanged: (v) => setS(() => bs = v),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('退格键发送 BS (0x08)', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                    subtitle: Text('默认 DEL (0x7F)，老旧交换机可开启', style: TextStyle(fontSize: 11, color: t.muted)),
                  ),
                  if (initial.protocol == TerminalProtocol.ssh) ...[
                    SwitchListTile(
                      value: autoMon,
                      onChanged: (v) => setS(() => autoMon = v),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text('连接后自动探测 Linux 监控', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                    ),
                    if (candidates.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Text('跳板机 1', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                          const Spacer(),
                          NpDropdown<String>(
                            value: hop1,
                            height: 32,
                            items: [
                              const ('', '直连（无跳板）'),
                              for (final c in candidates) (c.id, c.name),
                            ],
                            onChanged: (v) => setS(() {
                              hop1 = v;
                              if (hop1.isEmpty || hop2 == hop1) hop2 = '';
                            }),
                          ),
                        ],
                      ),
                      if (hop1.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Text('跳板机 2', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                            const Spacer(),
                            NpDropdown<String>(
                              value: hop2,
                              height: 32,
                              items: [
                                const ('', '无'),
                                for (final c in candidates.where((c) => c.id != hop1)) (c.id, c.name),
                              ],
                              onChanged: (v) => setS(() => hop2 = v),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
            NpCtaButton(
              label: '保存',
              height: 36,
              onPressed: () {
                final n = nameCtrl.text.trim();
                final g = groupCtrl.text.trim();
                Navigator.of(ctx).pop(initial.copyWith(
                  id: initial.id.startsWith('tmp_')
                      ? 's_${DateTime.now().microsecondsSinceEpoch}'
                      : initial.id,
                  name: n.isEmpty ? initial.endpointLabel : n,
                  group: g.isEmpty ? '默认分组' : g,
                  note: noteCtrl.text.trim(),
                  backspaceAsBs: bs,
                  autoMonitor: autoMon,
                  antiIdleSec: antiIdle,
                  jumpProfileIds: [if (hop1.isNotEmpty) hop1, if (hop1.isNotEmpty && hop2.isNotEmpty) hop2],
                ));
              },
            ),
          ],
        );
      },
    ),
  );
  nameCtrl.dispose();
  groupCtrl.dispose();
  noteCtrl.dispose();
  return res;
}

Future<TerminalSessionProfile?> showSerialConfigDialog(
  BuildContext context,
  TerminalSessionProfile initial,
) async {
  var baud = initial.baudRate;
  final customBaudCtrl = TextEditingController(text: '$baud');
  var dataBits = initial.dataBits;
  var parity = initial.parity;
  var stopBits = initial.stopBits;
  var flow = initial.flowControl;
  var eol = initial.lineEnding;
  var localEcho = initial.localEcho;
  var bs = initial.backspaceAsBs;
  var charset = initial.charset;

  final res = await showDialog<TerminalSessionProfile>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        final t = NetPulseTokens.of(ctx);
        Widget row(String label, Widget trailing) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  Text(label, style: TextStyle(fontSize: 12.5, color: t.ink2)),
                  const Spacer(),
                  trailing,
                ],
              ),
            );
        return AlertDialog(
          backgroundColor: t.surface,
          title: Text('串口参数设置', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink)),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  row(
                    '常用波特率',
                    NpDropdown<int>(
                      value: kCommonBaudRates.contains(baud) ? baud : -1,
                      height: 34,
                      mono: true,
                      items: [
                        for (final b in kCommonBaudRates) (b, '$b'),
                        (-1, '自定义'),
                      ],
                      onChanged: (v) {
                        if (v > 0) {
                          setS(() {
                            baud = v;
                            customBaudCtrl.text = '$v';
                          });
                        } else {
                          setS(() => baud = -1);
                        }
                      },
                    ),
                  ),
                  if (baud <= 0)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: TextField(
                        controller: customBaudCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: '自定义波特率（如 74880）'),
                      ),
                    ),
                  row(
                    '数据位',
                    NpDropdown<int>(
                      value: dataBits,
                      height: 34,
                      mono: true,
                      items: const [(5, '5'), (6, '6'), (7, '7'), (8, '8')],
                      onChanged: (v) => setS(() => dataBits = v),
                    ),
                  ),
                  row(
                    '校验位',
                    NpDropdown<String>(
                      value: parity,
                      height: 34,
                      items: const [
                        ('none', 'None (N)'),
                        ('odd', 'Odd (O)'),
                        ('even', 'Even (E)'),
                        ('mark', 'Mark (M)'),
                        ('space', 'Space (S)'),
                      ],
                      onChanged: (v) => setS(() => parity = v),
                    ),
                  ),
                  row(
                    '停止位',
                    NpDropdown<String>(
                      value: stopBits,
                      height: 34,
                      mono: true,
                      items: const [('1', '1'), ('1.5', '1.5'), ('2', '2')],
                      onChanged: (v) => setS(() => stopBits = v),
                    ),
                  ),
                  row(
                    '流控',
                    NpDropdown<String>(
                      value: flow,
                      height: 34,
                      items: const [
                        ('none', '无 (None)'),
                        ('rtscts', 'RTS/CTS 硬件'),
                        ('xonxoff', 'XON/XOFF 软件'),
                      ],
                      onChanged: (v) => setS(() => flow = v),
                    ),
                  ),
                  row(
                    '回车换行符',
                    NpDropdown<String>(
                      value: eol,
                      height: 34,
                      mono: true,
                      items: const [('cr', r'CR (\r)'), ('lf', r'LF (\n)'), ('crlf', r'CRLF (\r\n)')],
                      onChanged: (v) => setS(() => eol = v),
                    ),
                  ),
                  row(
                    '字符编码',
                    NpDropdown<TerminalCharset>(
                      value: charset,
                      height: 34,
                      items: [for (final c in TerminalCharset.values) (c, c.label)],
                      onChanged: (v) => setS(() => charset = v),
                    ),
                  ),
                  SwitchListTile(
                    value: localEcho,
                    onChanged: (v) => setS(() => localEcho = v),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('本地回显 (Local Echo)', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                  ),
                  SwitchListTile(
                    value: bs,
                    onChanged: (v) => setS(() => bs = v),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('退格键发送 BS (0x08)', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
            NpCtaButton(
              label: '应用',
              height: 36,
              onPressed: () {
                final parsed = int.tryParse(customBaudCtrl.text.trim()) ?? 9600;
                Navigator.of(ctx).pop(initial.copyWith(
                  baudRate: parsed.clamp(50, 4000000),
                  dataBits: dataBits,
                  parity: parity,
                  stopBits: stopBits,
                  flowControl: flow,
                  lineEnding: eol,
                  localEcho: localEcho,
                  backspaceAsBs: bs,
                  charset: charset,
                ));
              },
            ),
          ],
        );
      },
    ),
  );
  customBaudCtrl.dispose();
  return res;
}

Future<({String text, int lineDelayMs, int charDelayMs})?> showSlowPasteDialog(
  BuildContext context, {
  int defaultLineDelayMs = 80,
}) async {
  final textCtrl = TextEditingController();
  var lineDelay = defaultLineDelayMs;
  var charDelay = 0;

  final res = await showDialog<({String text, int lineDelayMs, int charDelayMs})>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        final t = NetPulseTokens.of(ctx);
        final raw = textCtrl.text;
        final lines = raw.isEmpty ? 0 : raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n').length;
        final estSec = ((lines * lineDelay) + (raw.length * charDelay)) / 1000.0;
        return AlertDialog(
          backgroundColor: t.surface,
          title: Text('安全慢粘贴', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink)),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text('适合 9600 波特率 Console / 交换机批量刷配置', style: TextStyle(fontSize: 12, color: t.muted)),
                      const Spacer(),
                      TextButton(
                        onPressed: () async {
                          final data = await Clipboard.getData(Clipboard.kTextPlain);
                          if (data?.text != null) setS(() => textCtrl.text = data!.text!);
                        },
                        child: const Text('读取剪贴板', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                  TextField(
                    controller: textCtrl,
                    maxLines: 8,
                    onChanged: (_) => setS(() {}),
                    style: monoText(ctx, size: 12),
                    decoration: const InputDecoration(hintText: '在此粘贴待下发命令，发送中可随时中止…'),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('行间隔 ', style: TextStyle(fontSize: 12, color: t.ink2)),
                          NpDropdown<int>(
                            value: lineDelay,
                            height: 32,
                            mono: true,
                            items: const [
                              (0, '0 ms'),
                              (30, '30 ms'),
                              (80, '80 ms'),
                              (150, '150 ms'),
                              (300, '300 ms'),
                              (500, '500 ms'),
                            ],
                            onChanged: (v) => setS(() => lineDelay = v),
                          ),
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('字符间隔 ', style: TextStyle(fontSize: 12, color: t.ink2)),
                          NpDropdown<int>(
                            value: charDelay,
                            height: 32,
                            mono: true,
                            items: const [
                              (0, '0 ms'),
                              (2, '2 ms'),
                              (5, '5 ms'),
                              (10, '10 ms'),
                            ],
                            onChanged: (v) => setS(() => charDelay = v),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text('共 $lines 行 · 预计耗时 ${estSec.toStringAsFixed(1)} s', style: monoText(ctx, size: 11.5, color: t.muted)),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
            NpCtaButton(
              label: '开始发送',
              height: 36,
              onPressed: textCtrl.text.isEmpty
                  ? null
                  : () => Navigator.of(ctx).pop((text: textCtrl.text, lineDelayMs: lineDelay, charDelayMs: charDelay)),
            ),
          ],
        );
      },
    ),
  );
  textCtrl.dispose();
  return res;
}

Future<({String path, bool stripAnsi, bool timestampLines})?> showLogStartDialog(
  BuildContext context, {
  required String hostLabel,
}) async {
  final tplCtrl = TextEditingController(text: '%H_%Y%M%D_%h%m%s.log');
  var stripAnsi = true;
  var timestampLines = true;

  final res = await showDialog<({String path, bool stripAnsi, bool timestampLines})>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        final t = NetPulseTokens.of(ctx);
        final preview = TerminalLogRecorder.expandTemplate(tplCtrl.text, host: hostLabel);
        return AlertDialog(
          backgroundColor: t.surface,
          title: Text('开始会话日志录制', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink)),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: tplCtrl,
                  onChanged: (_) => setS(() {}),
                  decoration: const InputDecoration(
                    labelText: '文件名模板',
                    helperText: '支持 %H(主机) %Y %M %D %h %m %s',
                  ),
                ),
                const SizedBox(height: 6),
                Text('建议文件名：$preview', style: monoText(ctx, size: 11.5, color: t.muted)),
                SwitchListTile(
                  value: stripAnsi,
                  onChanged: (v) => setS(() => stripAnsi = v),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('去除 ANSI 颜色控制符', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                ),
                SwitchListTile(
                  value: timestampLines,
                  onChanged: (v) => setS(() => timestampLines = v),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('每行附加本地时间戳', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
            NpCtaButton(
              label: '选择保存位置',
              height: 36,
              onPressed: () async {
                try {
                  final loc = await getSaveLocation(suggestedName: preview);
                  if (loc == null || loc.path.isEmpty) return;
                  if (ctx.mounted) {
                    Navigator.of(ctx).pop((
                      path: loc.path,
                      stripAnsi: stripAnsi,
                      timestampLines: timestampLines,
                    ));
                  }
                } catch (_) {
                  if (ctx.mounted) Navigator.of(ctx).pop();
                }
              },
            ),
          ],
        );
      },
    ),
  );
  tplCtrl.dispose();
  return res;
}

Future<List<TerminalSessionProfile>?> showImportSessionsDialog(BuildContext context) async {
  final ctrl = TextEditingController();
  String? err;
  final res = await showDialog<List<TerminalSessionProfile>>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        final t = NetPulseTokens.of(ctx);
        return AlertDialog(
          backgroundColor: t.surface,
          title: Text('导入会话 JSON', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink)),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('仅导入主机/串口参数，不包含密码与私钥。', style: TextStyle(fontSize: 12, color: t.muted)),
                const SizedBox(height: 8),
                TextField(
                  controller: ctrl,
                  maxLines: 7,
                  style: monoText(ctx, size: 11.5),
                  decoration: const InputDecoration(hintText: '粘贴导出的 JSON 内容…'),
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
              label: '导入',
              height: 36,
              onPressed: () {
                try {
                  final list = TerminalStore.importProfilesJson(ctrl.text);
                  Navigator.of(ctx).pop(list);
                } catch (e) {
                  setS(() => err = '解析失败：$e');
                }
              },
            ),
          ],
        );
      },
    ),
  );
  ctrl.dispose();
  return res;
}

Future<QuickButton?> showAddQuickButtonDialog(BuildContext context) async {
  final groupCtrl = TextEditingController(text: '自定义');
  final labelCtrl = TextEditingController();
  final cmdCtrl = TextEditingController();
  final res = await showDialog<QuickButton>(
    context: context,
    builder: (ctx) {
      final t = NetPulseTokens.of(ctx);
      return AlertDialog(
        backgroundColor: t.surface,
        title: Text('新增快捷命令按钮', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink)),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: groupCtrl, decoration: const InputDecoration(labelText: '分组')),
              const SizedBox(height: 8),
              TextField(controller: labelCtrl, decoration: const InputDecoration(labelText: '按钮标题')),
              const SizedBox(height: 8),
              TextField(
                controller: cmdCtrl,
                style: monoText(ctx, size: 12),
                decoration: const InputDecoration(
                  labelText: '发送内容',
                  helperText: r'支持 \r 回车、\p 暂停 1 秒（例：save\r\py\r）',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
          NpCtaButton(
            label: '添加',
            height: 36,
            onPressed: () {
              final l = labelCtrl.text.trim();
              final c = cmdCtrl.text;
              if (l.isEmpty || c.isEmpty) return;
              Navigator.of(ctx).pop(QuickButton(
                id: 'qb_${DateTime.now().microsecondsSinceEpoch}',
                group: groupCtrl.text.trim().isEmpty ? '自定义' : groupCtrl.text.trim(),
                label: l,
                command: c,
              ));
            },
          ),
        ],
      );
    },
  );
  groupCtrl.dispose();
  labelCtrl.dispose();
  cmdCtrl.dispose();
  return res;
}

Future<String?> showTextPromptDialog(
  BuildContext context, {
  required String title,
  required String label,
  String initialValue = '',
  String? hint,
}) async {
  final ctrl = TextEditingController(text: initialValue);
  final res = await showDialog<String>(
    context: context,
    builder: (ctx) {
      final t = NetPulseTokens.of(ctx);
      return AlertDialog(
        backgroundColor: t.surface,
        title: Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink)),
        content: SizedBox(
          width: 340,
          child: TextField(
            controller: ctrl,
            autofocus: true,
            style: monoText(ctx, size: 12.5),
            decoration: InputDecoration(labelText: label, hintText: hint),
            onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
          NpCtaButton(
            label: '确定',
            height: 36,
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
          ),
        ],
      );
    },
  );
  ctrl.dispose();
  return res;
}

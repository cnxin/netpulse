import 'package:material_ui/material_ui.dart';

import '../services/credential_vault.dart';
import '../services/inventory_store.dart';
import '../theme/app_tokens.dart';
import '../utils/formatters.dart';
import 'np_components.dart';

/// Shared dialog for creating or unlocking the local PBKDF2-100k + AES-256-GCM CredentialVault.
Future<bool> showVaultUnlockDialog(BuildContext context) async {
  final hasVault = await CredentialVault.instance.hasVault();
  if (!context.mounted) return false;

  final passCtrl = TextEditingController();
  final confirmCtrl = TextEditingController();
  String? errText;
  var busy = false;

  final unlocked = await showDialog<bool>(
    context: context,
    barrierDismissible: !busy,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        final t = NetPulseTokens.of(ctx);
        return AlertDialog(
          title: Text(hasVault ? '解锁本地加密凭据库' : '创建本地加密凭据库'),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  hasVault
                      ? '输入主密码以解密本地保存的终端凭据、API / ICP 密钥与完整设备配置快照（PBKDF2-100k + AES-256-GCM）。'
                      : '设置主密码后，终端凭据、API / ICP 密钥与完整设备配置快照将以 AES-256-GCM 加密保存在本机；忘记主密码只能重置凭据库。',
                  style: TextStyle(fontSize: 12.5, color: t.muted),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: passCtrl,
                  obscureText: true,
                  autofocus: true,
                  enabled: !busy,
                  decoration: const InputDecoration(labelText: '主密码'),
                ),
                if (!hasVault) ...[
                  const SizedBox(height: 10),
                  TextField(
                    controller: confirmCtrl,
                    obscureText: true,
                    enabled: !busy,
                    decoration: const InputDecoration(labelText: '确认主密码'),
                  ),
                ],
                if (errText != null) ...[
                  const SizedBox(height: 8),
                  Text(errText!, style: TextStyle(fontSize: 12, color: t.err)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            NpCtaButton(
              label: busy ? '解密中…' : (hasVault ? '解锁' : '创建并解锁'),
              height: 36,
              onPressed: busy
                  ? null
                  : () async {
                      final p1 = passCtrl.text;
                      if (p1.length < 6) {
                        setLocal(() => errText = '主密码长度至少为 6 位');
                        return;
                      }
                      if (!hasVault && p1 != confirmCtrl.text) {
                        setLocal(() => errText = '两次输入的主密码不一致');
                        return;
                      }
                      setLocal(() {
                        busy = true;
                        errText = null;
                      });
                      final ok = await CredentialVault.instance.unlockOrCreate(p1);
                      if (!ctx.mounted) return;
                      if (ok) {
                        Navigator.pop(ctx, true);
                      } else {
                        setLocal(() {
                          busy = false;
                          errText = '主密码错误，无法解密凭据库';
                        });
                      }
                    },
            ),
          ],
        );
      },
    ),
  );

  passCtrl.dispose();
  confirmCtrl.dispose();
  if (unlocked == true && context.mounted) {
    showNotice(context, hasVault ? '本地加密凭据库已解锁' : '本地加密凭据库已创建并解锁');
    return true;
  }
  return false;
}

/// Destructive secondary confirmation dialog before resetting [CredentialVault] (v2.8.1 P2-1).
///
/// Clearly reports the count of affected AES-encrypted config snapshots, warns that
/// recreating the vault with the same master password will NOT recover old snapshots,
/// offers a one-click redacted backup when unlocked, and lets the user purge unusable
/// encrypted snapshot entries in the same operation.
Future<bool> showVaultResetConfirmDialog(BuildContext context) async {
  final encryptedCount = await ConfigSnapshotStore.countEncryptedSnapshots();
  if (!context.mounted) return false;
  final unlocked = CredentialVault.instance.isUnlocked;
  var purgeEncryptedSnapshots = encryptedCount > 0;
  var busy = false;

  final confirmed = await showDialog<bool>(
    context: context,
    barrierDismissible: !busy,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        final t = NetPulseTokens.of(ctx);
        return AlertDialog(
          backgroundColor: t.surface,
          title: Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: t.err, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '确认清空并重置凭据库？',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.ink),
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
                  Text(
                    '此操作不可撤销，将永久销毁当前主密钥盐与全部已加密凭据（SSH 密码/私钥、API 密钥与 ICP 凭据）。',
                    style: TextStyle(fontSize: 12.5, color: t.ink2, height: 1.45),
                  ),
                  const SizedBox(height: 10),
                  if (encryptedCount > 0) ...[
                    NpBanner(
                      tone: NpTone.err,
                      title: '将影响 $encryptedCount 份 AES 加密配置快照',
                      message: '重置后将生成全新随机盐与密钥，即使使用完全相同的主密码重新创建凭据库，原有加密快照也将永久无法解密。',
                    ),
                    const SizedBox(height: 10),
                    if (unlocked)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: NpGhostButton(
                          label: '先复制 $encryptedCount 份快照的脱敏 JSON 备份',
                          icon: Icons.copy_all_rounded,
                          height: 34,
                          onPressed: busy
                              ? null
                              : () async {
                                  final backup = await ConfigSnapshotStore.exportRedactedEncryptedSnapshotsBackup();
                                  if (backup != null && ctx.mounted) {
                                    await copyWithToast(
                                      ctx,
                                      backup,
                                      label: '已复制 $encryptedCount 份加密快照的脱敏备份 JSON',
                                    );
                                  }
                                },
                        ),
                      ),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Checkbox(
                          value: purgeEncryptedSnapshots,
                          onChanged: busy
                              ? null
                              : (v) => setLocal(() => purgeEncryptedSnapshots = v ?? true),
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              '同步清理这 $encryptedCount 份重置后无法再解密的加密快照索引与密文（推荐，避免残留无效条目）',
                              style: TextStyle(fontSize: 12, color: t.ink2, height: 1.4),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ] else
                    Text(
                      '当前本地没有加密配置快照，仅清空加密凭据库本身。',
                      style: TextStyle(fontSize: 12, color: t.muted),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: t.err, foregroundColor: Colors.white),
              onPressed: busy
                  ? null
                  : () async {
                      setLocal(() => busy = true);
                      if (purgeEncryptedSnapshots && encryptedCount > 0) {
                        await ConfigSnapshotStore.deleteEncryptedSnapshots();
                      }
                      await CredentialVault.instance.resetVault();
                      if (ctx.mounted) Navigator.of(ctx).pop(true);
                    },
              child: Text(busy ? '重置中…' : '确认清空并重置'),
            ),
          ],
        );
      },
    ),
  );

  if (confirmed == true && context.mounted) {
    final snapNote = (purgeEncryptedSnapshots && encryptedCount > 0)
        ? '，并已清理 $encryptedCount 份关联加密快照'
        : '';
    showNotice(context, '本地加密凭据库已重置$snapNote');
    return true;
  }
  return false;
}

/// Safe master password rotation dialog that re-encrypts the vault and all AES-encrypted
/// config snapshots atomically (without losing any existing encrypted data).
Future<bool> showVaultChangePasswordDialog(BuildContext context) async {
  if (!CredentialVault.instance.isUnlocked) {
    showNotice(context, '请先解锁凭据库后再修改主密码');
    return false;
  }
  final encryptedCount = await ConfigSnapshotStore.countEncryptedSnapshots();
  if (!context.mounted) return false;

  final curCtrl = TextEditingController();
  final newCtrl = TextEditingController();
  final confirmCtrl = TextEditingController();
  String? errText;
  var busy = false;
  var reencrypted = 0;

  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: !busy,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        final t = NetPulseTokens.of(ctx);
        return AlertDialog(
          title: const Text('修改凭据库主密码'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  encryptedCount > 0
                      ? '将使用全新随机盐重新派生 AES-256 密钥，并自动无损重加密 $encryptedCount 份加密配置快照。'
                      : '将使用全新随机盐重新派生 AES-256 密钥并更新本地加密凭据库。',
                  style: TextStyle(fontSize: 12.5, color: t.muted),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: curCtrl,
                  obscureText: true,
                  autofocus: true,
                  enabled: !busy,
                  decoration: const InputDecoration(labelText: '当前主密码'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: newCtrl,
                  obscureText: true,
                  enabled: !busy,
                  decoration: const InputDecoration(labelText: '新主密码（至少 6 位）'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: confirmCtrl,
                  obscureText: true,
                  enabled: !busy,
                  decoration: const InputDecoration(labelText: '确认新主密码'),
                ),
                if (errText != null) ...[
                  const SizedBox(height: 8),
                  Text(errText!, style: TextStyle(fontSize: 12, color: t.err)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            NpCtaButton(
              label: busy ? '重加密中…' : '确认修改',
              height: 36,
              onPressed: busy
                  ? null
                  : () async {
                      final cur = curCtrl.text;
                      final next = newCtrl.text;
                      if (cur.isEmpty) {
                        setLocal(() => errText = '请输入当前主密码');
                        return;
                      }
                      if (next.length < 6) {
                        setLocal(() => errText = '新主密码长度至少为 6 位');
                        return;
                      }
                      if (next != confirmCtrl.text) {
                        setLocal(() => errText = '两次输入的新主密码不一致');
                        return;
                      }
                      setLocal(() {
                        busy = true;
                        errText = null;
                      });
                      final res = await ConfigSnapshotStore.rotateVaultPassword(
                        currentPassword: cur,
                        newPassword: next,
                      );
                      if (!ctx.mounted) return;
                      if (res.ok) {
                        reencrypted = res.reencryptedSnapshots;
                        Navigator.pop(ctx, true);
                      } else {
                        setLocal(() {
                          busy = false;
                          errText = res.error ?? '修改主密码失败';
                        });
                      }
                    },
            ),
          ],
        );
      },
    ),
  );

  curCtrl.dispose();
  newCtrl.dispose();
  confirmCtrl.dispose();
  if (ok == true && context.mounted) {
    final snapNote = reencrypted > 0 ? '，已无损重加密 $reencrypted 份快照' : '';
    showNotice(context, '主密码已更新$snapNote');
    return true;
  }
  return false;
}

import 'package:material_ui/material_ui.dart';

import '../services/credential_vault.dart';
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

import 'package:material_ui/material_ui.dart';

import '../../core/state/app_controller.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/app_info.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/np_components.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _icpUrlCtrl = TextEditingController();
  final _icpKeyCtrl = TextEditingController();
  final _icpAuthCtrl = TextEditingController();
  final _v6ProbeCtrl = TextEditingController();
  double _concurrency = 64;
  bool _includeSecretsExport = false;
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      final ctrl = AppScope.of(context);
      _icpUrlCtrl.text = ctrl.icpApiUrl;
      _icpKeyCtrl.text = ctrl.icpApiKey;
      _icpAuthCtrl.text = ctrl.icpAuthHeader;
      _v6ProbeCtrl.text = ctrl.v6ProbeUrl;
      _concurrency = ctrl.scanConcurrency.toDouble();
      _initialized = true;
    }
  }

  @override
  void dispose() {
    _icpUrlCtrl.dispose();
    _icpKeyCtrl.dispose();
    _icpAuthCtrl.dispose();
    _v6ProbeCtrl.dispose();
    super.dispose();
  }

  Future<void> _showImportDialog(AppController ctrl) async {
    final input = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导入 JSON 配置'),
        content: SizedBox(
          width: 440,
          child: TextField(
            controller: input,
            maxLines: 8,
            style: monoText(ctx, size: 12),
            decoration: const InputDecoration(hintText: '粘贴此前导出的 JSON 配置文本...'),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          NpCtaButton(
            label: '导入',
            height: 36,
            onPressed: () {
              final err = ctrl.importConfigJson(input.text);
              Navigator.pop(ctx);
              showNotice(context, err ?? '配置已成功导入');
              if (err == null) {
                setState(() {
                  _icpUrlCtrl.text = ctrl.icpApiUrl;
                  _icpKeyCtrl.text = ctrl.icpApiKey;
                  _icpAuthCtrl.text = ctrl.icpAuthHeader;
                  _v6ProbeCtrl.text = ctrl.v6ProbeUrl;
                  _concurrency = ctrl.scanConcurrency.toDouble();
                });
              }
            },
          ),
        ],
      ),
    );
    input.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);

    return LayoutBuilder(
      builder: (context, c) {
        return ListView(
          padding: npPagePadding(c.maxWidth, maxContentWidth: 820),
          children: [
            const NpPageHeader(
              title: '设置',
              subtitle: '管理外观主题、隐私脱敏、探测参数、ICP 备案 API 与配置备份',
              trailing: NpPill('v$kAppVersion', mono: true),
              compactOnMobile: true,
            ),
            const SizedBox(height: 24),

            // Appearance & Privacy
            const NpSectionHeader(
              title: '外观与隐私',
              subtitle: '主题切换、敏感信息脱敏与纯离线模式',
              icon: Icons.palette_outlined,
              tone: NpTone.accent,
            ),
            const SizedBox(height: 12),
            NpCard(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 10,
                    children: [
                      Text('主题模式', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500, color: t.ink)),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: NpSegmented<ThemeMode>(
                          value: ctrl.themeMode,
                          items: const [
                            (ThemeMode.light, '浅色'),
                            (ThemeMode.dark, '深色'),
                            (ThemeMode.system, '跟随系统'),
                          ],
                          onChanged: ctrl.setThemeMode,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Divider(color: t.border),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('隐私脱敏模式', style: TextStyle(fontSize: 13, color: t.ink)),
                    subtitle: Text('在界面与导出报告中遮蔽公网 IPv4、IPv6 前缀与 MAC 后段', style: TextStyle(fontSize: 12, color: t.muted)),
                    value: ctrl.privacyMode,
                    onChanged: ctrl.setPrivacyMode,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('纯离线模式', style: TextStyle(fontSize: 13, color: t.ink)),
                    subtitle: Text('禁止首页自动发起公网 IP 与 IPv6 外部探针请求', style: TextStyle(fontSize: 12, color: t.muted)),
                    value: ctrl.offlineMode,
                    onChanged: ctrl.setOfflineMode,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 28),

            // Network Probe settings
            const NpSectionHeader(
              title: '探测与扫描参数',
              subtitle: 'IPv6 探针地址与局域网扫描并发控制',
              icon: Icons.tune_rounded,
              tone: NpTone.ok,
            ),
            const SizedBox(height: 12),
            NpCard(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('首选 IPv6 连通探针 URL', style: TextStyle(fontSize: 12.5, color: t.muted)),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _v6ProbeCtrl,
                    style: monoText(context, size: 12),
                    decoration: const InputDecoration(hintText: 'https://6.ipw.cn'),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('局域网 / 端口扫描并发数', style: TextStyle(fontSize: 12, color: t.muted)),
                      Text('${_concurrency.round()}', style: monoText(context, size: 12, weight: FontWeight.w600, color: t.accent)),
                    ],
                  ),
                  Slider(
                    value: _concurrency,
                    min: 16,
                    max: 256,
                    divisions: 15,
                    onChanged: (v) => setState(() => _concurrency = v),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: NpCtaButton(
                      label: '保存探测参数',
                      height: 36,
                      onPressed: () {
                        ctrl.saveNetworkSettings(
                          v6ProbeUrl: _v6ProbeCtrl.text,
                          scanConcurrency: _concurrency.round(),
                        );
                        showNotice(context, '已保存探测参数');
                      },
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 28),

            // ICP API Configuration
            const NpSectionHeader(
              title: 'ICP 备案查询 API（可选）',
              subtitle: '留空默认使用免 Key 的 UApiPro 公开接口；如需更高稳定性可覆盖为自己的授权接口',
              icon: Icons.verified_user_outlined,
              tone: NpTone.violet,
            ),
            const SizedBox(height: 12),
            NpCard(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '仅支持合法第三方/自建接口，所有凭证仅保存在本机。URL 模板支持 {domain} 与 {key} 占位符；清空保存即可恢复默认公开接口。',
                    style: TextStyle(fontSize: 12.5, color: t.muted),
                  ),
                  const SizedBox(height: 12),
                  Text('接口 URL 模板', style: TextStyle(fontSize: 12, color: t.muted)),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _icpUrlCtrl,
                    style: monoText(context, size: 12),
                    decoration: const InputDecoration(
                      hintText: 'https://api.example.com/icp?domain={domain}&key={key}',
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text('API Key（可选）', style: TextStyle(fontSize: 12, color: t.muted)),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _icpKeyCtrl,
                    obscureText: true,
                    style: monoText(context, size: 12),
                    decoration: const InputDecoration(hintText: '填入对应服务商的 Key / Token'),
                  ),
                  const SizedBox(height: 10),
                  Text('Authorization 请求头（可选）', style: TextStyle(fontSize: 12, color: t.muted)),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _icpAuthCtrl,
                    obscureText: true,
                    style: monoText(context, size: 12),
                    decoration: const InputDecoration(hintText: '如 APPCODE xxxxx 或 Bearer xxxxx'),
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: NpCtaButton(
                      label: '保存 ICP 配置',
                      height: 36,
                      onPressed: () {
                        ctrl.saveIcpConfig(
                          url: _icpUrlCtrl.text,
                          key: _icpKeyCtrl.text,
                          authHeader: _icpAuthCtrl.text,
                        );
                        showNotice(context, '已保存 ICP 备案接口配置');
                      },
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 28),

            // Backup & Restore
            const NpSectionHeader(
              title: '配置备份与迁移',
              subtitle: '导入导出备注、收藏、WOL、分组、监控目标与基础设置',
              icon: Icons.sync_alt_rounded,
              tone: NpTone.warn,
            ),
            const SizedBox(height: 12),
            NpCard(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Checkbox(
                        value: _includeSecretsExport,
                        onChanged: (v) => setState(() => _includeSecretsExport = v ?? false),
                      ),
                      Expanded(
                        child: Text('导出时包含 ICP API 密钥、Authorization 与 API 环境变量（请妥善保管）', style: TextStyle(fontSize: 12, color: t.ink2)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      NpGhostButton(
                        label: '复制导出 JSON',
                        icon: Icons.upload_rounded,
                        onPressed: () => copyWithToast(
                          context,
                          ctrl.exportConfigJson(includeSecrets: _includeSecretsExport),
                          label: _includeSecretsExport ? '已复制完整配置 JSON（含密钥）' : '已复制配置 JSON（不含密钥）',
                        ),
                      ),
                      NpGhostButton(
                        label: '导入 JSON 配置',
                        icon: Icons.download_rounded,
                        onPressed: () => _showImportDialog(ctrl),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

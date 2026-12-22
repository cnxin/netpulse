import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/services/credential_vault.dart';
import '../../core/services/update_service.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/app_info.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/platform_info.dart';
import '../../core/widgets/np_components.dart';
import '../../core/widgets/vault_dialog.dart';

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
  final _updateProxyHostCtrl = TextEditingController();
  final _updateProxyPortCtrl = TextEditingController();
  final _updateMirrorCtrl = TextEditingController();
  double _concurrency = 64;
  bool _includeSecretsExport = false;
  bool _includeWorkspaceExport = true;
  bool _showUpdateNetOptions = false;
  bool _initialized = false;

  // In-app updater state
  bool _downloading = false;
  UpdateDownloadProgress? _dlProgress;
  UpdateCancelToken? _dlCancel;
  VerifiedUpdatePackage? _verifiedPkg;
  String? _dlError;
  bool _installing = false;
  String? _lastUpdateFailure;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      final ctrl = AppScope.of(context);
      _syncFieldsFromController(ctrl);
      _initialized = true;
      unawaited(_loadLastUpdateFailure());
    }
  }

  Future<void> _loadLastUpdateFailure() async {
    final msg = await UpdateService.readLastUpdateFailureSummary();
    if (!mounted || msg == null) return;
    setState(() => _lastUpdateFailure = msg);
  }

  void _syncFieldsFromController(AppController ctrl) {
    _icpUrlCtrl.text = ctrl.icpApiUrl;
    _icpKeyCtrl.text = ctrl.icpApiKey;
    _icpAuthCtrl.text = ctrl.icpAuthHeader;
    _v6ProbeCtrl.text = ctrl.v6ProbeUrl;
    _updateProxyHostCtrl.text = ctrl.dnsProxyHost;
    _updateProxyPortCtrl.text = '${ctrl.dnsProxyPort}';
    _updateMirrorCtrl.text = ctrl.updateMirrorUrl;
    _concurrency = ctrl.scanConcurrency.toDouble();
  }

  @override
  void dispose() {
    _dlCancel?.cancel();
    _icpUrlCtrl.dispose();
    _icpKeyCtrl.dispose();
    _icpAuthCtrl.dispose();
    _v6ProbeCtrl.dispose();
    _updateProxyHostCtrl.dispose();
    _updateProxyPortCtrl.dispose();
    _updateMirrorCtrl.dispose();
    super.dispose();
  }

  Future<void> _showImportDialog(AppController ctrl) async {
    final input = TextEditingController();
    final rawJson = await showDialog<String>(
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
            label: '检查并导入',
            height: 36,
            onPressed: () => Navigator.pop(ctx, input.text),
          ),
        ],
      ),
    );
    input.dispose();
    if (rawJson == null || rawJson.trim().isEmpty || !mounted) return;

    final preview = ctrl.inspectConfigImport(rawJson);
    if (preview.error != null) {
      showNotice(context, preview.error!);
      return;
    }

    var allowImportedSecrets = false;
    final needsConfirm = preview.icpUrlChanged ||
        preview.v6ProbeUrlChanged ||
        preview.apiHosts.isNotEmpty ||
        preview.containsSecrets ||
        preview.workspaceModules.isNotEmpty;

    if (needsConfirm) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) {
            final t = NetPulseTokens.of(ctx);
            return AlertDialog(
              title: const Text('确认导入外部配置'),
              content: SizedBox(
                width: 460,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '请核对以下外部地址与安全变更（切勿随意导入不可信来源的配置）：',
                      style: TextStyle(fontSize: 12.5, color: t.ink2),
                    ),
                    const SizedBox(height: 10),
                    if (preview.icpUrlChanged)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          '• ICP 接口地址将变更为：${preview.newIcpApiUrl.isEmpty ? "（默认公开接口）" : preview.newIcpApiUrl}',
                          style: TextStyle(fontSize: 12, color: t.warn, fontWeight: FontWeight.w600),
                        ),
                      ),
                    if (preview.willClearExistingIcpCredentials)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          '• 安全保护：因 ICP 接口变更，原本地保存的 API Key 与 Authorization 将自动清空。',
                          style: TextStyle(fontSize: 12, color: t.ok),
                        ),
                      ),
                    if (preview.v6ProbeUrlChanged)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          '• IPv6 探针地址将变更为：${preview.newV6ProbeUrl}',
                          style: TextStyle(fontSize: 12, color: t.ink2),
                        ),
                      ),
                    if (preview.apiHosts.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          '• API 集合包含外部主机：${preview.apiHosts.join(", ")}',
                          style: TextStyle(fontSize: 12, color: t.muted),
                        ),
                      ),
                    if (preview.workspaceModules.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          '• 包含工作区数据：${preview.workspaceModules.join(" · ")}',
                          style: TextStyle(fontSize: 12, color: t.accent),
                        ),
                      ),
                    if (preview.containsSecrets) ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Checkbox(
                            value: allowImportedSecrets,
                            onChanged: (v) => setLocal(() => allowImportedSecrets = v ?? false),
                          ),
                          Expanded(
                            child: Text(
                              '导入该备份中包含的密钥 / 环境变量（默认剥离，仅导入本人备份时勾选）',
                              style: TextStyle(fontSize: 12, color: t.ink2),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
                NpCtaButton(
                  label: '确认导入',
                  height: 36,
                  onPressed: () => Navigator.pop(ctx, true),
                ),
              ],
            );
          },
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    final err = await ctrl.importFullConfigJson(
      rawJson,
      allowImportedSecrets: allowImportedSecrets,
    );
    if (!mounted) return;
    showNotice(context, err ?? '配置已安全导入');
    if (err == null) {
      setState(() => _syncFieldsFromController(ctrl));
    }
  }

  Future<void> _downloadUpdate(AppController ctrl, UpdateCheckResult rel) async {
    if (_downloading) return;
    final token = UpdateCancelToken();
    setState(() {
      _downloading = true;
      _dlCancel = token;
      _dlProgress = const UpdateDownloadProgress(receivedBytes: 0, totalBytes: 0, stage: 'checksums');
      _dlError = null;
      _verifiedPkg = null;
    });
    final res = await UpdateService.downloadAndVerify(
      rel,
      proxyMode: ctrl.dnsProxyMode,
      proxyHost: ctrl.dnsProxyHost,
      proxyPort: ctrl.dnsProxyPort,
      mirrorPrefix: ctrl.updateMirrorUrl,
      cancelToken: token,
      onProgress: (p) {
        if (mounted) setState(() => _dlProgress = p);
      },
    );
    if (!mounted) return;
    setState(() {
      _downloading = false;
      _dlCancel = null;
      _verifiedPkg = res.package;
      _dlError = res.error;
    });
    if (res.package != null) {
      final att = res.package!.attestation;
      showNotice(
        context,
        att?.isVerified == true
            ? 'SHA-256 与 GitHub SLSA 构建溯源均校验通过，可立即安装'
            : 'SHA-256 校验通过（未能在线核验构建溯源，请安装前确认）',
      );
    } else if (res.error != null) {
      showNotice(context, res.error!);
    }
  }

  Future<void> _installUpdate(VerifiedUpdatePackage pkg, {bool openFolderOnly = false}) async {
    if (_installing) return;
    // Hybrid attestation policy (v2.8.1): when online attestation could not be fetched
    // (network/rate-limit) and user wants to install directly, prompt explicit confirmation.
    if (!openFolderOnly && pkg.attestation?.status == AttestationStatus.unavailable) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) {
          final t = NetPulseTokens.of(ctx);
          return AlertDialog(
            title: const Text('确认继续安装更新'),
            content: SizedBox(
              width: 440,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '安装包已通过官方 SHA256SUMS.txt 摘要校验，但本次未能在线完成 GitHub SLSA 构建来源证明核验：',
                    style: TextStyle(fontSize: 12.5, color: t.ink2, height: 1.45),
                  ),
                  const SizedBox(height: 8),
                  NpBanner(
                    tone: NpTone.warn,
                    message: pkg.attestation!.message,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '安装前应用仍会再次复验本地文件 SHA-256。是否确认继续安装，或取消后通过 gh attestation verify 手动核验？',
                    style: TextStyle(fontSize: 12, color: t.muted, height: 1.45),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
              NpCtaButton(
                label: '已知晓，继续安装',
                height: 36,
                onPressed: () => Navigator.pop(ctx, true),
              ),
            ],
          );
        },
      );
      if (proceed != true || !mounted) return;
    }

    setState(() => _installing = true);
    final res = await UpdateService.installVerifiedUpdate(pkg, openFolderOnly: openFolderOnly);
    final stillExists = res.ok || res.status == 'permission_required'
        ? true
        : await UpdateService.packageFileExists(pkg.filePath);
    if (!mounted) return;
    setState(() {
      _installing = false;
      if (!res.ok && !stillExists) _verifiedPkg = null;
    });
    showNotice(context, res.message);
  }

  Future<void> _openExternalUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return;
    try {
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        if (mounted) await copyWithToast(context, rawUrl, label: '已复制下载链接');
      }
    } catch (_) {
      if (mounted) await copyWithToast(context, rawUrl, label: '已复制下载链接');
    }
  }

  String _formatSpeed(double bps) {
    if (bps <= 0) return '测速中…';
    if (bps >= 1024 * 1024) return '${(bps / (1024 * 1024)).toStringAsFixed(2)} MB/s';
    if (bps >= 1024) return '${(bps / 1024).toStringAsFixed(0)} KB/s';
    return '${bps.round()} B/s';
  }

  String _formatEta(int? sec) {
    if (sec == null || sec <= 0) return '';
    if (sec < 60) return '剩余 ${sec}s';
    final m = sec ~/ 60;
    final s = sec % 60;
    return '剩余 $m 分 ${s}s';
  }

  Widget _buildReleaseNotes(BuildContext context, NetPulseTokens t, String raw) {
    final lines = raw.replaceAll('\r\n', '\n').trim().split('\n');
    final children = <Widget>[];
    final inlineRe = RegExp(r'\*\*(.+?)\*\*|`([^`]+)`');

    List<InlineSpan> parseInline(String line, TextStyle base) {
      final spans = <InlineSpan>[];
      var cursor = 0;
      for (final m in inlineRe.allMatches(line)) {
        if (m.start > cursor) {
          spans.add(TextSpan(text: line.substring(cursor, m.start)));
        }
        if (m.group(1) != null) {
          spans.add(TextSpan(
            text: m.group(1),
            style: base.copyWith(fontWeight: FontWeight.w600, color: t.ink),
          ));
        } else if (m.group(2) != null) {
          spans.add(TextSpan(
            text: m.group(2),
            style: monoText(context, size: 11.5, color: t.accent),
          ));
        }
        cursor = m.end;
      }
      if (cursor < line.length) {
        spans.add(TextSpan(text: line.substring(cursor)));
      }
      return spans;
    }

    final baseStyle = TextStyle(fontSize: 12, height: 1.5, color: t.ink2);
    for (final rawLine in lines) {
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty) {
        children.add(const SizedBox(height: 5));
        continue;
      }
      if (trimmed.startsWith('### ') || trimmed.startsWith('## ')) {
        final text = trimmed.replaceFirst(RegExp(r'^#{2,3}\s+'), '');
        children.add(Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 3),
          child: Text(
            text,
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: t.ink),
          ),
        ));
        continue;
      }
      final bulletMatch = RegExp(r'^(\s*)[-*]\s+(.*)$').firstMatch(rawLine);
      if (bulletMatch != null) {
        final indentLevel = (bulletMatch.group(1)!.length ~/ 2).clamp(0, 2);
        final body = bulletMatch.group(2)!;
        children.add(Padding(
          padding: EdgeInsets.only(left: indentLevel * 12.0, bottom: 2.5),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(indentLevel == 0 ? '• ' : '◦ ', style: baseStyle.copyWith(color: t.muted)),
              Expanded(
                child: Text.rich(TextSpan(style: baseStyle, children: parseInline(body, baseStyle))),
              ),
            ],
          ),
        ));
        continue;
      }
      children.add(Padding(
        padding: const EdgeInsets.only(bottom: 2.5),
        child: Text.rich(TextSpan(style: baseStyle, children: parseInline(trimmed, baseStyle))),
      ));
    }

    return SelectionArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }

  Widget _buildUpdateCard(BuildContext context, NetPulseTokens t, AppController ctrl) {
    final rel = ctrl.latestUpdate;
    final hasUpdate = rel?.hasUpdate == true;

    final versionHeader = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '当前版本 $kAppShortVersion',
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: t.ink),
            ),
            if (hasUpdate && rel?.latestVersion != null)
              NpPill('有新版 v${rel!.latestVersion}', tone: NpTone.ok)
            else if (rel != null && rel.error == null)
              const NpPill('已是最新', tone: NpTone.accent),
          ],
        ),
        const SizedBox(height: 3),
        Text(
          '默认读取系统代理并启用 6 线程 HTTP Range 并发加速，强制核验官方 SHA256SUMS.txt 与 SLSA 溯源',
          style: TextStyle(fontSize: 12, color: t.muted, height: 1.4),
        ),
      ],
    );

    final checkButton = NpCtaButton(
      key: const Key('settings_check_update_btn'),
      label: ctrl.checkingUpdate ? '检查中…' : '检查更新',
      icon: Icons.system_update_alt_rounded,
      height: 36,
      onPressed: ctrl.checkingUpdate || _downloading
          ? null
          : () async {
              setState(() {
                _dlError = null;
                _verifiedPkg = null;
              });
              final res = await ctrl.checkForUpdates(silent: false);
              if (!context.mounted) return;
              if (res.error != null) {
                showNotice(context, res.error!);
              } else if (res.hasUpdate) {
                showNotice(context, '发现新版本 v${res.latestVersion}');
              } else {
                showNotice(context, '当前已是最新版本（$kAppShortVersion）');
              }
            },
    );

    return NpCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, c) {
              if (c.maxWidth < 520) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    versionHeader,
                    const SizedBox(height: 10),
                    checkButton,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: versionHeader),
                  const SizedBox(width: 16),
                  checkButton,
                ],
              );
            },
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('启动时自动检查更新', style: TextStyle(fontSize: 13, color: t.ink)),
            subtitle: Text('开启「纯离线模式」时自动禁用；自动读取系统代理（Windows/macOS/Android）', style: TextStyle(fontSize: 12, color: t.muted)),
            value: ctrl.autoCheckUpdates,
            onChanged: ctrl.setAutoCheckUpdates,
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              InkWell(
                key: const Key('update_net_options_toggle'),
                onTap: () => setState(() => _showUpdateNetOptions = !_showUpdateNetOptions),
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _showUpdateNetOptions ? Icons.expand_less_rounded : Icons.tune_rounded,
                        size: 16,
                        color: t.accent,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '下载代理与加速镜像设置',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.accent),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (ctrl.updateMirrorUrl.isNotEmpty) const NpPill('已配置加速镜像', tone: NpTone.accent),
            ],
          ),
          if (_showUpdateNetOptions) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: t.surface2,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: t.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('网络代理模式（与 DNS 多源解析共用）', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink2)),
                  const SizedBox(height: 6),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: NpSegmented<String>(
                      value: ctrl.dnsProxyMode == 'socks5' ? 'http' : ctrl.dnsProxyMode,
                      items: const [
                        ('system', '跟随系统代理'),
                        ('direct', '直连'),
                        ('http', '手动 HTTP 代理'),
                      ],
                      onChanged: (m) {
                        ctrl.saveDnsProxy(mode: m);
                        showNotice(context, m == 'system' ? '已切换为自动读取系统代理' : (m == 'direct' ? '已切换为直连模式' : '请填写下方 HTTP 代理地址并保存'));
                      },
                    ),
                  ),
                  if (ctrl.dnsProxyMode == 'http' || ctrl.dnsProxyMode == 'socks5') ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SizedBox(
                          width: 170,
                          height: 36,
                          child: TextField(
                            controller: _updateProxyHostCtrl,
                            style: monoText(context, size: 12),
                            decoration: const InputDecoration(
                              hintText: '127.0.0.1',
                              isDense: true,
                              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 82,
                          height: 36,
                          child: TextField(
                            controller: _updateProxyPortCtrl,
                            keyboardType: TextInputType.number,
                            style: monoText(context, size: 12),
                            decoration: const InputDecoration(
                              hintText: '7890',
                              isDense: true,
                              contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                            ),
                          ),
                        ),
                        NpGhostButton(
                          label: '保存代理',
                          height: 34,
                          onPressed: () {
                            final port = int.tryParse(_updateProxyPortCtrl.text.trim()) ?? 0;
                            if (_updateProxyHostCtrl.text.trim().isEmpty || port < 1 || port > 65535) {
                              showNotice(context, '请输入有效的代理主机与端口（1-65535）');
                              return;
                            }
                            ctrl.saveDnsProxy(
                              mode: 'http',
                              host: _updateProxyHostCtrl.text.trim(),
                              port: port,
                            );
                            showNotice(context, '已保存代理 ${_updateProxyHostCtrl.text.trim()}:$port');
                          },
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  Text('自定义下载加速镜像前缀（HTTPS，可选）', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink2)),
                  const SizedBox(height: 4),
                  Text(
                    '留空则直连官方 GitHub；若国内移动/宽带网络无法解析 release-assets.githubusercontent.com，可填自建 Worker 或可信 HTTPS 镜像前缀（仅加速安装包拉取，SHA-256 摘要与 SLSA 溯源仍强制走官方 api.github.com 核验）。',
                    style: TextStyle(fontSize: 11.5, color: t.muted, height: 1.4),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 36,
                          child: TextField(
                            key: const Key('update_mirror_input'),
                            controller: _updateMirrorCtrl,
                            style: monoText(context, size: 12),
                            decoration: const InputDecoration(
                              hintText: '留空走官方（示例：https://your-mirror.example.com/）',
                              isDense: true,
                              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      NpGhostButton(
                        label: '保存',
                        height: 34,
                        onPressed: () {
                          final err = ctrl.setUpdateMirrorUrl(_updateMirrorCtrl.text);
                          if (err != null) {
                            showNotice(context, err);
                          } else {
                            showNotice(
                              context,
                              ctrl.updateMirrorUrl.isEmpty ? '已恢复官方 GitHub 默认下载源' : '已保存自定义下载加速前缀',
                            );
                          }
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          if (_lastUpdateFailure != null) ...[
            const SizedBox(height: 8),
            NpBanner(
              tone: NpTone.warn,
              title: '上次自动更新未完成（已保持原版本）',
              message: _lastUpdateFailure!,
              action: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  NpGhostButton(
                    label: '打开更新目录',
                    height: 30,
                    onPressed: () => unawaited(UpdateService.openUpdateCacheDirectory()),
                  ),
                  NpGhostButton(
                    label: '忽略',
                    height: 30,
                    onPressed: () async {
                      await UpdateService.clearLastUpdateFailureLog();
                      if (mounted) setState(() => _lastUpdateFailure = null);
                    },
                  ),
                ],
              ),
            ),
          ],
          if (rel?.error != null) ...[
            const SizedBox(height: 8),
            NpBanner(
              tone: NpTone.warn,
              message: rel!.error!,
              action: NpGhostButton(
                label: '打开 Releases',
                height: 30,
                onPressed: () => unawaited(_openExternalUrl(rel.releaseUrl ?? UpdateService.releasesPageUrl)),
              ),
            ),
          ],
          if (hasUpdate && rel != null) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: t.surface2,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: t.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'NetPulse v${rel.latestVersion} 更新说明',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: t.ink),
                        ),
                      ),
                      if (rel.asset != null)
                        NpPill(formatBytes(rel.asset!.sizeBytes), mono: true),
                    ],
                  ),
                  if (rel.releaseNotes.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 170),
                      child: SingleChildScrollView(
                        child: _buildReleaseNotes(context, t, rel.releaseNotes),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  if (_downloading && _dlProgress != null) ...[
                    LinearProgressIndicator(value: _dlProgress!.fraction),
                    const SizedBox(height: 6),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                switch (_dlProgress!.stage) {
                                  'checksums' => '正在获取官方 SHA256SUMS.txt 校验清单…',
                                  'verifying' => '正在合并分片并校验安装包 SHA-256 与压缩包安全…',
                                  'attestation' => '正在核验官方 GitHub SLSA 构建来源证明…',
                                  _ => () {
                                      final pct = _dlProgress!.fraction != null
                                          ? ' ${(_dlProgress!.fraction! * 100).toStringAsFixed(0)}%'
                                          : '';
                                      final spd = _dlProgress!.bytesPerSecond > 0
                                          ? ' · ${_formatSpeed(_dlProgress!.bytesPerSecond)}'
                                          : '';
                                      final eta = _formatEta(_dlProgress!.etaSeconds);
                                      final etaStr = eta.isNotEmpty ? ' · $eta' : '';
                                      return '下载中$pct  ${formatBytes(_dlProgress!.receivedBytes)}'
                                          '${_dlProgress!.totalBytes > 0 ? " / ${formatBytes(_dlProgress!.totalBytes)}" : ""}'
                                          '$spd$etaStr';
                                    }(),
                                },
                                style: monoText(context, size: 11.5, color: t.ink2),
                              ),
                              if (_dlProgress!.routeLabel.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  '${_dlProgress!.routeLabel} · ${_dlProgress!.threads} 线程并发',
                                  style: TextStyle(fontSize: 11, color: t.muted),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        NpGhostButton(
                          label: '取消',
                          height: 28,
                          onPressed: () => _dlCancel?.cancel(),
                        ),
                      ],
                    ),
                  ] else if (_verifiedPkg != null) ...[
                    NpBanner(
                      tone: _verifiedPkg!.attestation?.isVerified == true ? NpTone.ok : NpTone.warn,
                      title: _verifiedPkg!.attestation?.isVerified == true
                          ? 'SHA-256 & SLSA 构建溯源已核验 · ${_verifiedPkg!.fileName}'
                          : 'SHA-256 校验通过（未在线核验 SLSA 溯源）· ${_verifiedPkg!.fileName}',
                      message: _verifiedPkg!.attestation?.isVerified == true
                          ? 'SHA-256: ${_verifiedPkg!.sha256Hex.substring(0, 24)}… · 提交 ${_verifiedPkg!.attestation!.shortCommit} (${_verifiedPkg!.attestation!.workflowPath ?? ".github/workflows/ci.yml"})'
                          : 'SHA-256: ${_verifiedPkg!.sha256Hex.substring(0, 24)}… · ${_verifiedPkg!.attestation?.message ?? "仅完成 SHA-256 校验，安装前将再次复验"}',
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (PlatformInfo.isAndroid)
                          NpCtaButton(
                            label: _installing ? '调起安装器…' : '立即覆盖安装 APK',
                            icon: Icons.install_mobile_rounded,
                            height: 36,
                            onPressed: _installing ? null : () => unawaited(_installUpdate(_verifiedPkg!)),
                          )
                        else if (PlatformInfo.isWindows || PlatformInfo.isMacOS) ...[
                          NpCtaButton(
                            label: _installing ? '正在应用更新…' : '立即替换并重启',
                            icon: Icons.restart_alt_rounded,
                            height: 36,
                            onPressed: _installing ? null : () => unawaited(_installUpdate(_verifiedPkg!)),
                          ),
                          NpGhostButton(
                            label: '仅打开更新包目录',
                            icon: Icons.folder_open_rounded,
                            height: 36,
                            onPressed: _installing
                                ? null
                                : () => unawaited(_installUpdate(_verifiedPkg!, openFolderOnly: true)),
                          ),
                        ],
                      ],
                    ),
                  ] else ...[
                    if (_dlError != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: NpBanner(
                          tone: NpTone.err,
                          message: _dlError!,
                          action: !_showUpdateNetOptions
                              ? NpGhostButton(
                                  key: const Key('update_err_open_net_options_btn'),
                                  label: '配置代理 / 加速镜像',
                                  height: 30,
                                  onPressed: () => setState(() => _showUpdateNetOptions = true),
                                )
                              : null,
                        ),
                      ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (rel.asset != null && !PlatformInfo.isIOS)
                          NpCtaButton(
                            label: '下载并校验 SHA-256',
                            icon: Icons.download_rounded,
                            height: 36,
                            onPressed: () => unawaited(_downloadUpdate(ctrl, rel)),
                          ),
                        NpGhostButton(
                          label: PlatformInfo.isIOS ? '打开 Release 下载 IPA 自签' : '在浏览器打开 Release',
                          icon: Icons.open_in_new_rounded,
                          height: 36,
                          onPressed: () => unawaited(_openExternalUrl(rel.releaseUrl ?? UpdateService.releasesPageUrl)),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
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
              subtitle: '管理外观主题、隐私脱敏、应用更新、加密凭据库、探测参数与配置备份',
              trailing: NpPill('v$kAppVersion', mono: true),
              compactOnMobile: true,
            ),
            const SizedBox(height: 24),

            // In-app Updater
            const NpSectionHeader(
              title: '应用更新',
              subtitle: '官方 GitHub Releases 安全检测、SHA-256 强制校验与应用内安装',
              icon: Icons.system_update_alt_rounded,
              tone: NpTone.ok,
            ),
            const SizedBox(height: 12),
            _buildUpdateCard(context, t, ctrl),
            const SizedBox(height: 28),

            // Appearance & Privacy
            const NpSectionHeader(
              title: '外观与隐私',
              subtitle: '主题切换、敏感信息脱敏、纯离线模式与本地加密凭据库',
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
                    subtitle: Text('在界面、路由追踪复制、HAR 与 CSV 导出中遮蔽 IP 与 MAC', style: TextStyle(fontSize: 12, color: t.muted)),
                    value: ctrl.privacyMode,
                    onChanged: ctrl.setPrivacyMode,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('纯离线模式', style: TextStyle(fontSize: 13, color: t.ink)),
                    subtitle: Text('禁止首页公网探针与启动检查更新等自动外部请求', style: TextStyle(fontSize: 12, color: t.muted)),
                    value: ctrl.offlineMode,
                    onChanged: ctrl.setOfflineMode,
                  ),
                  Divider(color: t.border),
                  const SizedBox(height: 10),
                  ValueListenableBuilder<int>(
                    valueListenable: CredentialVault.instance.revision,
                    builder: (context, _, _) {
                      final vault = CredentialVault.instance;
                      final unlocked = vault.isUnlocked;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 12,
                            runSpacing: 8,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text('本地加密凭据库', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                                      const SizedBox(width: 8),
                                      NpPill(
                                        unlocked
                                            ? '已解锁 · AES-256-GCM'
                                            : (vault.lockedByTimeout ? '空闲已自动锁定' : '未解锁 · 凭据仅存内存'),
                                        tone: unlocked ? NpTone.ok : (vault.lockedByTimeout ? NpTone.warn : NpTone.muted),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '后台 Isolate 派生密钥（不卡顿），用于加密终端密码、API/ICP 密钥与完整设备配置快照',
                                    style: TextStyle(fontSize: 11.5, color: t.muted),
                                  ),
                                ],
                              ),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  if (unlocked) ...[
                                    NpGhostButton(
                                      label: '立即锁定',
                                      icon: Icons.lock_outline_rounded,
                                      height: 34,
                                      onPressed: () {
                                        vault.lock();
                                        setState(() => _syncFieldsFromController(ctrl));
                                        showNotice(context, '凭据库已锁定，内存密文已清除');
                                      },
                                    ),
                                    NpGhostButton(
                                      label: '修改主密码',
                                      icon: Icons.password_rounded,
                                      height: 34,
                                      onPressed: () async {
                                        final ok = await showVaultChangePasswordDialog(context);
                                        if (ok && mounted) {
                                          setState(() => _syncFieldsFromController(ctrl));
                                        }
                                      },
                                    ),
                                  ] else
                                    NpGhostButton(
                                      label: '创建 / 解锁凭据库',
                                      icon: Icons.lock_open_rounded,
                                      height: 34,
                                      onPressed: () async {
                                        final ok = await showVaultUnlockDialog(context);
                                        if (ok && mounted) {
                                          setState(() => _syncFieldsFromController(ctrl));
                                        }
                                      },
                                    ),
                                  NpGhostButton(
                                    label: '清空并重置',
                                    icon: Icons.delete_forever_outlined,
                                    height: 34,
                                    onPressed: () async {
                                      final hasVault = await vault.hasVault();
                                      if (!context.mounted) return;
                                      if (!hasVault) {
                                        showNotice(context, '当前尚未创建本地加密凭据库');
                                        return;
                                      }
                                      final ok = await showVaultResetConfirmDialog(context);
                                      if (ok && mounted) {
                                        setState(() => _syncFieldsFromController(ctrl));
                                      }
                                    },
                                  ),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 12,
                            runSpacing: 8,
                            children: [
                              Text(
                                '空闲自动锁定超时',
                                style: TextStyle(fontSize: 12.5, color: t.ink2),
                              ),
                              NpDropdown<int>(
                                value: CredentialVault.autoLockMinuteOptions.contains(vault.autoLockMinutes)
                                    ? vault.autoLockMinutes
                                    : 15,
                                height: 34,
                                items: const [
                                  (5, '5 分钟'),
                                  (15, '15 分钟（推荐）'),
                                  (30, '30 分钟'),
                                  (60, '60 分钟'),
                                  (0, '不自动锁定'),
                                ],
                                onChanged: (v) async {
                                  await vault.setAutoLockMinutes(v);
                                  if (context.mounted) {
                                    showNotice(
                                      context,
                                      v == 0 ? '已关闭凭据库自动锁定' : '已设为 $v 分钟无操作自动锁定',
                                    );
                                  }
                                },
                              ),
                            ],
                          ),
                        ],
                      );
                    },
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
                        final err = ctrl.saveNetworkSettings(
                          v6ProbeUrl: _v6ProbeCtrl.text,
                          scanConcurrency: _concurrency.round(),
                        );
                        showNotice(context, err ?? '已保存探测参数');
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
                    '仅支持合法 http/https 接口。URL 模板支持 {domain} 与 {key} 占位符；API Key 与 Authorization 绝不明文落盘（默认仅存当前会话内存，解锁本地加密凭据库后 AES-256-GCM 加密保存）。',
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
                        final err = ctrl.saveIcpConfig(
                          url: _icpUrlCtrl.text,
                          key: _icpKeyCtrl.text,
                          authHeader: _icpAuthCtrl.text,
                        );
                        showNotice(
                          context,
                          err ??
                              (CredentialVault.instance.isUnlocked
                                  ? '已加密保存 ICP 备案接口配置'
                                  : '已保存 ICP 接口地址（凭据仅存本次会话内存）'),
                        );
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
              subtitle: '导入导出备注、收藏、WOL、分组、监控目标与基础设置（默认自动脱敏常见凭据，分享前请人工复核）',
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
                        value: _includeWorkspaceExport,
                        onChanged: (v) => setState(() => _includeWorkspaceExport = v ?? true),
                      ),
                      Expanded(
                        child: Text(
                          '包含完整工作区数据（设备资产台账、无密钥终端会话、快捷按钮、高亮规则、SSL 巡检清单、Socket 模板与自定义配方）',
                          style: TextStyle(fontSize: 12, color: t.ink2),
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      Checkbox(
                        value: _includeSecretsExport,
                        onChanged: (v) => setState(() => _includeSecretsExport = v ?? false),
                      ),
                      Expanded(
                        child: Text('导出时包含 API / ICP 完整凭据（终端密码与私钥始终不导出，切勿分享给他人）', style: TextStyle(fontSize: 12, color: t.ink2)),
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
                        onPressed: () async {
                          final payload = await ctrl.exportFullConfigJson(
                            includeSecrets: _includeSecretsExport,
                            includeWorkspaceData: _includeWorkspaceExport,
                          );
                          if (!context.mounted) return;
                          await copyWithToast(
                            context,
                            payload,
                            label: _includeSecretsExport
                                ? '已复制完整配置 JSON（含 API/ICP 密钥，请勿分享）'
                                : '已复制脱敏配置 JSON（v3 全量备份，分享前请人工复核）',
                          );
                        },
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

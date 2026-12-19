import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/services/file_server_service.dart';
import '../../../core/services/local_network_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/platform_info.dart';
import '../../../core/widgets/np_components.dart';

/// Temporary field TFTP / HTTP file server (v2.4.0) with 30-minute auto-shutdown,
/// strict root confinement, vendor copy command templates, and live transfer logs.
class FileServerPage extends StatefulWidget {
  const FileServerPage({super.key});

  @override
  State<FileServerPage> createState() => _FileServerPageState();
}

class _FileServerPageState extends State<FileServerPage> {
  final _dirCtrl = TextEditingController();
  final _httpPortCtrl = TextEditingController();
  final _tftpPortCtrl = TextEditingController();
  final _sampleFileCtrl = TextEditingController(text: 'firmware.bin');
  List<String> _bindOptions = const ['127.0.0.1', '0.0.0.0'];
  bool _initialized = false;
  Timer? _tickTimer;

  static bool _isSensitiveShareDir(String path) {
    final norm = path.trim().replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '').toLowerCase();
    if (norm.isEmpty) return false;
    final parts = norm.split('/').where((p) => p.isNotEmpty).toList();
    if (parts.length <= 2) return true; // Root or /Users/<name> or C:/Users/<name>
    final last = parts.last;
    return last == 'desktop' ||
        last == 'downloads' ||
        last == 'documents' ||
        last == '桌面' ||
        last == '下载' ||
        last == '文稿' ||
        last == '.ssh';
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    final srv = AppScope.of(context).fileServer;
    _dirCtrl.text = srv.rootDir;
    _httpPortCtrl.text = '${srv.httpPort}';
    _tftpPortCtrl.text = '${srv.tftpPort}';
    if (!_bindOptions.contains(srv.bindIp)) {
      _bindOptions = [srv.bindIp, ..._bindOptions];
    }
    _syncTicker(srv.isRunning);
    unawaited(_loadIps());
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    _dirCtrl.dispose();
    _httpPortCtrl.dispose();
    _tftpPortCtrl.dispose();
    _sampleFileCtrl.dispose();
    super.dispose();
  }

  void _syncTicker(bool running) {
    if (running && _tickTimer == null) {
      _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!running && _tickTimer != null) {
      _tickTimer?.cancel();
      _tickTimer = null;
    }
  }

  Future<void> _loadIps() async {
    try {
      final ifaces = await LocalNetworkService.listInterfaces();
      final ips = ifaces
          .where((i) => i.isActive && !i.isLoopback)
          .expand((i) => i.ipv4)
          .toSet()
          .toList();
      if (!mounted) return;
      final srv = AppScope.of(context).fileServer;
      setState(() {
        _bindOptions = <String>{'127.0.0.1', ...ips, srv.bindIp, '0.0.0.0'}.toList();
      });
    } catch (_) {}
  }

  String _fmtRemain(Duration? d) {
    if (d == null) return '—';
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final srv = ctrl.fileServer;

    return ListenableBuilder(
      listenable: srv,
      builder: (context, _) {
        _syncTicker(srv.isRunning);
        final displayIp = srv.bindIp == '0.0.0.0'
            ? _bindOptions.firstWhere((ip) => ip != '0.0.0.0' && ip != '127.0.0.1', orElse: () => '127.0.0.1')
            : srv.bindIp;
        final cmds = FileServerService.buildCopyCommands(
          ip: displayIp,
          tftpPort: int.tryParse(_tftpPortCtrl.text.trim()) ?? srv.tftpPort,
          httpPort: int.tryParse(_httpPortCtrl.text.trim()) ?? srv.httpPort,
          fileName: _sampleFileCtrl.text.trim().isEmpty ? 'firmware.bin' : _sampleFileCtrl.text.trim(),
        );

        return LayoutBuilder(
          builder: (context, c) {
            return ListView(
              padding: npPagePadding(c.maxWidth),
              children: [
                NpPageHeader(
                  title: '临时 TFTP / HTTP 服务',
                  subtitle: '机房刷固件与备份配置专用：零依赖、严格防路径穿越、切页保持运行、30 分钟自动关闭',
                  onBack: ctrl.closeActiveTool,
                ),
                const SizedBox(height: 14),
                if (!FileServerService.supportsHttp)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: NpBanner(
                      tone: NpTone.warn,
                      message: '当前平台受系统沙盒限制，不支持本地后台监听临时文件服务，请在桌面端或 Android 使用。',
                    ),
                  )
                else if (!FileServerService.supportsTftp)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: NpBanner(
                      tone: NpTone.accent,
                      message: 'Android 端已启用 HTTP 临时文件服务；TFTP (UDP 69/6969) 建议使用桌面端。',
                    ),
                  ),
                if (srv.isRunning)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: NpBanner(
                      tone: NpTone.ok,
                      icon: Icons.timer_outlined,
                      title: '服务运行中 · 距自动关闭还有 ${_fmtRemain(srv.remaining)}',
                      message: '切换至「全协议终端」执行拷贝命令期间服务将保持运行；超时后自动关闭以防忘关暴露。',
                      action: NpGhostButton(
                        label: '延长 30 分钟',
                        height: 30,
                        onPressed: srv.extendAutoStop,
                      ),
                    ),
                  ),
                if (srv.bindIp == '0.0.0.0')
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: NpBanner(
                      tone: NpTone.warn,
                      title: '当前选择了全部网卡 (0.0.0.0)',
                      message: '同一网络下所有可达设备均可访问共享目录；切勿在公共 Wi-Fi 使用，更推荐使用具体局域网网卡 IP。',
                    ),
                  ),
                if (_isSensitiveShareDir(_dirCtrl.text))
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: NpBanner(
                      tone: NpTone.err,
                      title: '高敏感目录警告',
                      message: '检测到共享目录为桌面/下载/文稿或用户主目录，建议新建专用空文件夹仅存放待传输固件或配置。',
                    ),
                  ),
                if (srv.lastError != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: NpBanner(tone: NpTone.err, message: srv.lastError!),
                  ),
                NpCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('共享目录与监听参数', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _dirCtrl,
                              enabled: !srv.isRunning,
                              style: monoText(context, size: 12),
                              decoration: const InputDecoration(
                                labelText: '共享根目录（仅允许访问该目录内文件）',
                                hintText: '点击右侧选择文件夹',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          NpGhostButton(
                            label: '选择目录',
                            icon: Icons.folder_open_rounded,
                            height: 40,
                            onPressed: srv.isRunning || !FileServerService.supportsHttp
                                ? null
                                : () async {
                                    try {
                                      final dir = await getDirectoryPath();
                                      if (dir != null && dir.isNotEmpty) {
                                        setState(() {
                                          _dirCtrl.text = dir;
                                          srv.rootDir = dir;
                                        });
                                      }
                                    } catch (e) {
                                      if (context.mounted) showNotice(context, '无法打开目录选择器：$e');
                                    }
                                  },
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 12,
                        runSpacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text('绑定地址 ', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                              Flexible(
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: NpDropdown<String>(
                                    value: _bindOptions.contains(srv.bindIp) ? srv.bindIp : _bindOptions.first,
                                    height: 36,
                                    mono: true,
                                    items: [
                                      for (final ip in _bindOptions)
                                        (
                                          ip,
                                          ip == '127.0.0.1'
                                              ? '127.0.0.1 (仅本机)'
                                              : (ip == '0.0.0.0' ? '0.0.0.0 (全部网卡)' : ip),
                                        ),
                                    ],
                                    onChanged: (v) {
                                      if (!srv.isRunning) setState(() => srv.bindIp = v);
                                    },
                                  ),
                                ),
                              ),
                            ],
                          ),
                          SizedBox(
                            width: 110,
                            child: TextField(
                              controller: _httpPortCtrl,
                              enabled: !srv.httpRunning,
                              keyboardType: TextInputType.number,
                              style: monoText(context, size: 12.5),
                              decoration: const InputDecoration(labelText: 'HTTP 端口', isDense: true),
                            ),
                          ),
                          if (FileServerService.supportsTftp)
                            SizedBox(
                              width: 118,
                              child: TextField(
                                controller: _tftpPortCtrl,
                                enabled: !srv.tftpRunning,
                                keyboardType: TextInputType.number,
                                style: monoText(context, size: 12.5),
                                decoration: InputDecoration(
                                  labelText: 'TFTP 端口',
                                  helperText: PlatformInfo.isWindows ? '默认 69' : '非 root 推荐 6969',
                                  isDense: true,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SwitchListTile(
                        value: srv.allowUpload,
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        onChanged: (v) => setState(() => srv.allowUpload = v),
                        title: Text('允许客户端上传（HTTP PUT/POST 与 TFTP WRQ）', style: TextStyle(fontSize: 13, color: t.ink)),
                        subtitle: Text('默认关闭（只读）；开启后可接收交换机配置备份，同名文件将被覆盖。',
                            style: TextStyle(fontSize: 11.5, color: srv.allowUpload ? t.warn : t.muted)),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          NpCtaButton(
                            label: srv.httpRunning ? '停止 HTTP (:${srv.httpPort})' : '启动 HTTP',
                            icon: srv.httpRunning ? Icons.stop_rounded : Icons.http_rounded,
                            height: 36,
                            onPressed: !FileServerService.supportsHttp
                                ? null
                                : () async {
                                    try {
                                      if (srv.httpRunning) {
                                        await srv.stopHttp();
                                      } else {
                                        await srv.startHttp(
                                          dir: _dirCtrl.text.trim(),
                                          port: int.tryParse(_httpPortCtrl.text.trim()) ?? 8080,
                                        );
                                      }
                                    } catch (e) {
                                      if (context.mounted) {
                                        showNotice(context, '$e'.replaceFirst('FormatException: ', ''));
                                      }
                                    }
                                  },
                          ),
                          if (FileServerService.supportsTftp)
                            NpGhostButton(
                              label: srv.tftpRunning ? '停止 TFTP (:${srv.tftpPort})' : '启动 TFTP',
                              icon: srv.tftpRunning ? Icons.stop_rounded : Icons.swap_vert_rounded,
                              height: 36,
                              active: srv.tftpRunning,
                              onPressed: () async {
                                try {
                                  if (srv.tftpRunning) {
                                    await srv.stopTftp();
                                  } else {
                                    await srv.startTftp(
                                      dir: _dirCtrl.text.trim(),
                                      port: int.tryParse(_tftpPortCtrl.text.trim()) ?? (PlatformInfo.isWindows ? 69 : 6969),
                                    );
                                  }
                                } catch (e) {
                                  if (context.mounted) {
                                    showNotice(context, '$e'.replaceFirst('FormatException: ', ''));
                                  }
                                }
                              },
                            ),
                          if (srv.isRunning)
                            NpGhostButton(
                              label: '全部停止',
                              height: 36,
                              onPressed: () => unawaited(srv.stopAll()),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                NpCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text('设备拷贝命令速用', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
                          SizedBox(
                            width: 180,
                            height: 32,
                            child: TextField(
                              controller: _sampleFileCtrl,
                              onChanged: (_) => setState(() {}),
                              style: monoText(context, size: 12),
                              decoration: const InputDecoration(
                                hintText: '示例文件名',
                                isDense: true,
                                contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      for (final item in cmds)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: InkWell(
                            onTap: () => unawaited(copyWithToast(context, item.command, label: '已复制 ${item.vendor} 命令')),
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                              decoration: BoxDecoration(
                                color: t.surface2,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: c.maxWidth < 600
                                  ? Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Flexible(child: NpPill('${item.vendor} · ${item.label}', tone: NpTone.muted)),
                                            const SizedBox(width: 6),
                                            Icon(Icons.copy_rounded, size: 14, color: t.muted),
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          item.command,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: monoText(context, size: 11.5),
                                        ),
                                      ],
                                    )
                                  : Row(
                                      children: [
                                        ConstrainedBox(
                                          constraints: const BoxConstraints(maxWidth: 210),
                                          child: NpPill('${item.vendor} · ${item.label}', tone: NpTone.muted),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            item.command,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: monoText(context, size: 11.5),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Icon(Icons.copy_rounded, size: 14, color: t.muted),
                                      ],
                                    ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                NpCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text('传输日志 (${srv.logs.length})', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
                          if (srv.activeTftpSessions > 0) ...[
                            const SizedBox(width: 8),
                            NpPill('活跃 TFTP: ${srv.activeTftpSessions}', tone: NpTone.accent, mono: true),
                          ],
                          const Spacer(),
                          if (srv.logs.isNotEmpty)
                            TextButton(onPressed: srv.clearLogs, child: const Text('清空', style: TextStyle(fontSize: 12))),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (srv.logs.isEmpty)
                        const NpEmptyState(icon: Icons.swap_horiz_rounded, message: '暂无传输记录；启动服务后这里会实时显示客户端请求。')
                      else
                        for (final l in srv.logs.take(50))
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                Text(formatTimeHms(l.timestamp), style: monoText(context, size: 11, color: t.muted)),
                                const SizedBox(width: 6),
                                NpPill(l.protocol, tone: l.protocol == 'HTTP' ? NpTone.accent : NpTone.violet, mono: true),
                                const SizedBox(width: 6),
                                Text(l.method, style: monoText(context, size: 11, weight: FontWeight.w600)),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '${l.clientIp} ${l.path}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: monoText(context, size: 11, color: t.ink2),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(l.status, style: monoText(context, size: 11, color: t.muted)),
                                if (l.bytes > 0) ...[
                                  const SizedBox(width: 6),
                                  Text(formatBytes(l.bytes), style: monoText(context, size: 11, color: t.ok)),
                                ],
                              ],
                            ),
                          ),
                    ],
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

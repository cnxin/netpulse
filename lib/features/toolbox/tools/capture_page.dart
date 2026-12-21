import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/v2_models.dart';
import '../../../core/services/api_debug_service.dart';
import '../../../core/services/capture_proxy_service.dart';
import '../../../core/services/har_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/platform_info.dart';
import '../../../core/utils/text_encoding.dart';
import '../../../core/widgets/np_components.dart';

class CapturePage extends StatefulWidget {
  const CapturePage({super.key});

  @override
  State<CapturePage> createState() => _CapturePageState();
}

class _CapturePageState extends State<CapturePage> {
  String _tab = 'proxy'; // proxy | har | conn
  final _portCtrl = TextEditingController(text: '8888');
  final _filterCtrl = TextEditingController();
  final _connFilterCtrl = TextEditingController();
  bool _allowLan = false;
  bool _toggling = false;
  String? _selectedId;
  String _detailTab = 'res'; // res | req | resh | reqb

  List<ActiveConnection> _connections = const [];
  String? _connNote;
  bool _loadingConn = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    if (ctrl.captureRunning) {
      _portCtrl.text = '${ctrl.captureProxy.port}';
      _allowLan = ctrl.captureProxy.allowLan;
    }
  }

  @override
  void dispose() {
    _portCtrl.dispose();
    _filterCtrl.dispose();
    _connFilterCtrl.dispose();
    super.dispose();
  }

  Future<void> _toggleProxy(AppController ctrl) async {
    if (_toggling) return;
    setState(() => _toggling = true);
    if (ctrl.captureRunning) {
      await ctrl.stopCaptureProxy();
      if (mounted) showNotice(context, '已停止本地 HTTP 代理');
    } else {
      final port = int.tryParse(_portCtrl.text.trim()) ?? 8888;
      if (port < 1024 || port > 65535) {
        if (mounted) {
          showNotice(context, '请填写 1024–65535 之间的端口');
          setState(() => _toggling = false);
        }
        return;
      }
      final err = await ctrl.startCaptureProxy(port: port, allowLan: _allowLan);
      if (mounted) {
        if (err != null) {
          showNotice(context, err);
        } else {
          final host = _allowLan ? '0.0.0.0' : '127.0.0.1';
          showNotice(context, '代理已监听 $host:$port');
        }
      }
    }
    if (mounted) setState(() => _toggling = false);
  }

  Future<void> _exportHar(List<CaptureEntry> entries) async {
    if (entries.isEmpty) {
      showNotice(context, '暂无可导出的抓包记录');
      return;
    }
    final ctrl = AppScope.of(context);
    final jsonStr = HarService.exportHarJson(
      entries,
      redactSecrets: true,
      privacyMode: ctrl.privacyMode,
    );
    if (PlatformInfo.isDesktop) {
      try {
        final loc = await getSaveLocation(
          suggestedName: 'netpulse-capture.har',
          acceptedTypeGroups: const [
            XTypeGroup(label: 'HAR 文件', extensions: ['har', 'json']),
          ],
        );
        if (loc == null) return;
        final file = XFile.fromData(
          Uint8List.fromList(utf8.encode(jsonStr)),
          mimeType: 'application/json',
          name: 'netpulse-capture.har',
        );
        await file.saveTo(loc.path);
        if (mounted) showNotice(context, '已导出脱敏 HAR 到 ${loc.path}');
        return;
      } catch (_) {
        // Fallback to clipboard
      }
    }
    if (mounted) {
      await copyWithToast(context, jsonStr, label: '已复制脱敏 HAR 1.2 JSON（共 ${entries.length} 条）');
    }
  }

  Future<void> _importHarFile(AppController ctrl) async {
    try {
      const group = XTypeGroup(
        label: 'HAR / JSON',
        extensions: ['har', 'json'],
        uniformTypeIdentifiers: ['public.json', 'public.plain-text', 'public.data'],
      );
      final file = await openFile(acceptedTypeGroups: const [group]);
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (bytes.length > 20 * 1024 * 1024) {
        if (mounted) showNotice(context, 'HAR 文件超过 20 MB，请先裁剪后再导入');
        return;
      }
      final raw = TextEncodingUtils.decodeBytes(bytes).text;
      final analysis = HarService.parseAndAnalyzeHar(raw, sourceName: file.name);
      ctrl.setHarAnalysis(analysis);
      if (mounted) {
        showNotice(
          context,
          analysis.error ?? '已分析 ${file.name}（共 ${analysis.totalRequests} 条请求）',
        );
      }
    } catch (e) {
      if (mounted) showNotice(context, '读取文件失败：$e');
    }
  }

  Future<void> _pasteHarDialog(AppController ctrl) async {
    final input = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('粘贴 HAR 1.2 JSON'),
        content: SizedBox(
          width: 460,
          child: TextField(
            controller: input,
            maxLines: 9,
            style: monoText(ctx, size: 12),
            decoration: const InputDecoration(
              hintText: '粘贴 Chrome DevTools / Charles / Reqable 导出的 .har 内容...',
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          NpCtaButton(label: '开始分析', height: 36, onPressed: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    if (ok == true && mounted) {
      final analysis = HarService.parseAndAnalyzeHar(input.text, sourceName: '粘贴的 HAR');
      ctrl.setHarAnalysis(analysis);
      showNotice(
        context,
        analysis.error ?? '已分析 ${analysis.totalRequests} 条请求',
      );
    }
    input.dispose();
  }

  Future<void> _loadConnections() async {
    if (_loadingConn) return;
    setState(() => _loadingConn = true);
    final res = await CaptureProxyService.loadActiveConnections();
    if (!mounted) return;
    setState(() {
      _connections = res.connections;
      _connNote = res.note;
      _loadingConn = false;
    });
  }

  ApiRequestItem _entryToApiDraft(CaptureEntry e) {
    final uri = Uri.tryParse(e.fullUrl);
    final baseUrl = uri == null ? e.fullUrl : '${uri.scheme}://${uri.authority}${uri.path}';
    final params = <ApiKeyValue>[];
    uri?.queryParametersAll.forEach((k, vals) {
      for (final v in vals) {
        params.add(ApiKeyValue(key: k, value: v));
      }
    });
    final headers = e.requestHeaders.entries
        .where((h) => h.key.toLowerCase() != 'host' && h.key.toLowerCase() != 'content-length')
        .map((h) => ApiKeyValue(key: h.key, value: h.value))
        .toList();
    return ApiRequestItem(
      id: 'draft_${DateTime.now().microsecondsSinceEpoch}',
      name: e.host,
      method: e.method,
      url: baseUrl,
      params: params,
      headers: headers,
      body: e.requestBody,
      bodyType: e.requestBody.isEmpty ? 'none' : 'json',
    );
  }

  void _replay(AppController ctrl, CaptureEntry e) {
    if (e.isTunnel) return;
    ctrl.openApiDraft(_entryToApiDraft(e));
    showNotice(context, '已载入 API 调试台');
  }

  Color _methodColor(NetPulseTokens t, CaptureEntry e) {
    if (e.isTunnel) return t.violet;
    return switch (e.method) {
      'GET' => t.ok,
      'POST' => t.warn,
      'PUT' => t.accent,
      'PATCH' => t.violet,
      'DELETE' => t.err,
      _ => t.muted,
    };
  }

  String _formatHeaders(String firstLine, Map<String, String> headers) {
    final buf = StringBuffer(firstLine);
    headers.forEach((k, v) => buf.write('\n$k: $v'));
    return buf.toString();
  }

  Widget _buildDetailInspector(
    BuildContext context,
    AppController ctrl,
    CaptureEntry item, {
    required String activeTab,
    required ValueChanged<String> onTabChanged,
    VoidCallback? beforeReplay,
  }) {
    final t = NetPulseTokens.of(context);
    final content = switch (activeTab) {
      'req' => _formatHeaders('${item.method} ${item.path} HTTP/1.1', item.requestHeaders),
      'resh' => _formatHeaders('HTTP/1.1 ${item.statusCode}', item.responseHeaders),
      'reqb' => item.requestBody.isEmpty ? '（无请求体）' : item.requestBody,
      _ => item.responseBody.isEmpty ? '（无响应体）' : item.responseBody,
    };
    final tabs = <(String, String)>[
      ('res', '响应内容'),
      ('req', '请求头'),
      ('resh', '响应头'),
      if (!item.isTunnel) ('reqb', '请求体'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    TextSpan(children: [
                      TextSpan(
                        text: '${item.displayMethod} ',
                        style: monoText(context, size: 12, weight: FontWeight.w700, color: _methodColor(t, item)),
                      ),
                      TextSpan(
                        text: '${item.hostWithPort}${item.isTunnel ? '' : item.path}',
                        style: monoText(context, size: 12, weight: FontWeight.w600, color: t.ink),
                      ),
                    ]),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'HTTP ${item.statusCode} · ${item.elapsedMs} ms · ↑${formatBytes(item.txBytes)} ↓${formatBytes(item.rxBytes)}',
                    style: monoText(context, size: 11.5, color: t.muted),
                  ),
                ],
              ),
            ),
            if (!item.isTunnel) ...[
              const SizedBox(width: 8),
              NpGhostButton(
                label: 'cURL',
                height: 28,
                onPressed: () => copyWithToast(
                  context,
                  ApiDebugService.toCurl(_entryToApiDraft(item)),
                  label: '已复制 cURL',
                ),
              ),
              const SizedBox(width: 6),
              NpGhostButton(
                label: '重放 ↗',
                height: 28,
                onPressed: () {
                  beforeReplay?.call();
                  _replay(ctrl, item);
                },
              ),
            ],
          ],
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.only(bottom: 8),
          margin: const EdgeInsets.only(bottom: 8),
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final tab in tabs)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: InkWell(
                      onTap: () => onTabChanged(tab.$1),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: activeTab == tab.$1 ? t.accentSoft : Colors.transparent,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          tab.$2,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: activeTab == tab.$1 ? FontWeight.w600 : FontWeight.w500,
                            color: activeTab == tab.$1 ? t.accent : t.muted,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        Container(
          constraints: const BoxConstraints(maxHeight: 340, minHeight: 120),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: t.logBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: t.border),
          ),
          child: SingleChildScrollView(
            child: SelectableText(
              content,
              style: monoText(context, size: 12, color: t.ink, height: 1.5),
            ),
          ),
        ),
      ],
    );
  }

  void _openMobileDetailSheet(AppController ctrl, CaptureEntry item) {
    var sheetTab = _detailTab;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.78),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('请求详情', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                      NpGhostButton(
                        label: '关闭',
                        height: 28,
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  _buildDetailInspector(
                    ctx,
                    ctrl,
                    item,
                    activeTab: sheetTab,
                    onTabChanged: (v) {
                      sheetTab = v;
                      setLocal(() {});
                    },
                    beforeReplay: () => Navigator.pop(ctx),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCaptureTable(
    BuildContext context,
    AppController ctrl,
    List<CaptureEntry> entries, {
    required bool wide,
    String emptyText = '启动代理并将客户端 HTTP 代理指向监听端口后，请求会实时出现在此。',
  }) {
    final t = NetPulseTokens.of(context);
    if (entries.isEmpty) {
      return NpCard(child: NpEmptyState(icon: Icons.troubleshoot_rounded, message: emptyText));
    }

    final selected = entries.firstWhere(
      (e) => e.id == _selectedId,
      orElse: () => entries.first,
    );

    final listCard = NpCard(
      padding: EdgeInsets.zero,
      radius: 14,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: t.surface2,
              border: Border(bottom: BorderSide(color: t.border)),
            ),
            child: Row(
              children: [
                SizedBox(width: 56, child: Text('方法', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.muted))),
                if (wide)
                  SizedBox(width: 44, child: Text('状态', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.muted))),
                Expanded(child: Text('主机 / 路径', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.muted))),
                SizedBox(width: 58, child: Text('耗时', textAlign: TextAlign.right, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.muted))),
                if (wide)
                  SizedBox(width: 68, child: Text('流量', textAlign: TextAlign.right, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.muted))),
              ],
            ),
          ),
          for (var i = 0; i < entries.length; i++)
            Builder(
              builder: (_) {
                final e = entries[i];
                final isSel = wide && e.id == selected.id;
                final stColor = e.statusCode >= 400 || e.statusCode == 0 ? t.err : t.ok;
                return InkWell(
                  onTap: () {
                    setState(() => _selectedId = e.id);
                    if (!wide) _openMobileDetailSheet(ctrl, e);
                  },
                  hoverColor: t.surfaceHover.withValues(alpha: 0.6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(
                      color: isSel ? t.accentSoft : Colors.transparent,
                      border: i < entries.length - 1 ? Border(bottom: BorderSide(color: t.border)) : null,
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 56,
                          child: Text(
                            e.displayMethod,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: monoText(context, size: 11.5, weight: FontWeight.w700, color: _methodColor(t, e)),
                          ),
                        ),
                        if (wide)
                          SizedBox(
                            width: 44,
                            child: Text(
                              '${e.statusCode}',
                              style: monoText(context, size: 12, weight: FontWeight.w600, color: stColor),
                            ),
                          ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                e.hostWithPort,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: monoText(context, size: 12, weight: FontWeight.w600, color: t.ink),
                              ),
                              Text(
                                e.path,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 11.5, color: t.muted),
                              ),
                            ],
                          ),
                        ),
                        SizedBox(
                          width: 58,
                          child: Text(
                            '${e.elapsedMs}ms',
                            textAlign: TextAlign.right,
                            style: monoText(context, size: 11.5, color: t.muted),
                          ),
                        ),
                        if (wide)
                          SizedBox(
                            width: 68,
                            child: Text(
                              formatBytes(e.totalBytes),
                              textAlign: TextAlign.right,
                              style: monoText(context, size: 11.5, color: t.muted),
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );

    if (!wide) return listCard;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: listCard),
        const SizedBox(width: 14),
        SizedBox(
          width: 390,
          child: NpCard(
            padding: const EdgeInsets.all(14),
            child: _buildDetailInspector(
              context,
              ctrl,
              selected,
              activeTab: _detailTab,
              onTabChanged: (v) => setState(() => _detailTab = v),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildProxyTab(BuildContext context, AppController ctrl, {required bool wide}) {
    final t = NetPulseTokens.of(context);
    final running = ctrl.captureRunning;
    final q = _filterCtrl.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? ctrl.capturedEntries
        : ctrl.capturedEntries.where((e) {
            return '${e.method} ${e.displayMethod} ${e.hostWithPort} ${e.path} ${e.statusCode}'
                .toLowerCase()
                .contains(q);
          }).toList();
    final lanIp = ctrl.primaryIpv4 ?? '本机局域网IP';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      NpCtaButton(
                        label: running ? '停止代理' : '启动代理',
                        icon: running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                        height: 36,
                        loading: _toggling,
                        onPressed: () => _toggleProxy(ctrl),
                      ),
                      NpPill(
                        running
                            ? '监听 ${_allowLan ? '0.0.0.0' : '127.0.0.1'}:${ctrl.captureProxy.port}'
                            : '已停止',
                        tone: running ? NpTone.ok : NpTone.muted,
                        mono: running,
                        dot: running,
                      ),
                      if (!running)
                        SizedBox(
                          width: 92,
                          child: TextField(
                            controller: _portCtrl,
                            keyboardType: TextInputType.number,
                            style: monoText(context, size: 12),
                            decoration: const InputDecoration(hintText: '8888'),
                          ),
                        ),
                      if (!running)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('允许局域网接入', style: TextStyle(fontSize: 12, color: t.ink2)),
                            const SizedBox(width: 4),
                            SizedBox(
                              height: 24,
                              child: Switch(
                                value: _allowLan,
                                onChanged: (v) => setState(() => _allowLan = v),
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      SizedBox(
                        width: 170,
                        child: TextField(
                          controller: _filterCtrl,
                          style: TextStyle(fontSize: 12, color: t.ink),
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(hintText: '过滤域名 / 状态码...'),
                        ),
                      ),
                      NpGhostButton(
                        label: '导出 HAR',
                        height: 34,
                        icon: Icons.download_rounded,
                        onPressed: () => _exportHar(ctrl.capturedEntries),
                      ),
                      NpGhostButton(
                        label: '清空',
                        height: 34,
                        onPressed: ctrl.capturedEntries.isEmpty
                            ? null
                            : () {
                                ctrl.clearCapturedEntries();
                                setState(() => _selectedId = null);
                              },
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                _allowLan
                    ? '本机代理填 127.0.0.1:${_portCtrl.text.trim()}；同局域网手机 Wi-Fi 代理可填 $lanIp:${_portCtrl.text.trim()}（注意：开放局域网接入时请仅在可信 Wi-Fi 使用）。'
                    : '默认仅监听本机 127.0.0.1:${_portCtrl.text.trim()}；如需用电脑抓手机流量，请开启「允许局域网接入」后再启动。',
                style: TextStyle(fontSize: 12, color: t.muted),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        const NpBanner(
          message: '零证书模式：明文 HTTP 记录完整请求/响应；HTTPS 仅透传 CONNECT 隧道并统计域名、耗时与上下行字节，不解密 TLS 明文（可选本地自签 CA 解密留作后续扩展）。',
          tone: NpTone.accent,
        ),
        const SizedBox(height: 12),
        _buildCaptureTable(
          context,
          ctrl,
          filtered,
          wide: wide,
          emptyText: q.isEmpty
              ? '启动代理并将客户端 HTTP 代理指向监听端口后，请求会实时出现在此。'
              : '没有匹配「${_filterCtrl.text.trim()}」的抓包记录',
        ),
      ],
    );
  }

  Widget _buildHarTab(BuildContext context, AppController ctrl, {required bool wide}) {
    final t = NetPulseTokens.of(context);
    final analysis = ctrl.harAnalysis;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          padding: const EdgeInsets.all(14),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                analysis == null
                    ? '支持导入 Chrome DevTools / Charles / Reqable 导出的 .har 文件'
                    : '当前分析：${analysis.sourceName}',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  NpCtaButton(
                    label: '导入 .har 文件',
                    height: 34,
                    icon: Icons.upload_file_rounded,
                    onPressed: () => _importHarFile(ctrl),
                  ),
                  NpGhostButton(
                    label: '粘贴 HAR JSON',
                    height: 34,
                    onPressed: () => _pasteHarDialog(ctrl),
                  ),
                  if (ctrl.capturedEntries.isNotEmpty)
                    NpGhostButton(
                      label: '分析当前抓包 (${ctrl.capturedEntries.length})',
                      height: 34,
                      onPressed: () {
                        ctrl.setHarAnalysis(HarService.analyzeEntries(ctrl.capturedEntries));
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (analysis == null)
          const NpCard(
            child: NpEmptyState(
              icon: Icons.analytics_outlined,
              message: '导入 .har 文件或直接分析当前代理抓包记录，即可查看流量占比、平均耗时与错误分布',
            ),
          )
        else if (analysis.error != null)
          NpBanner(message: analysis.error!, tone: NpTone.err)
        else ...[
          GridView(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: wide ? 4 : 2,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
              mainAxisExtent: 74,
            ),
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              _KpiCard(label: '总请求数', value: '${analysis.totalRequests}', color: t.ink),
              _KpiCard(label: '总流量', value: formatBytes(analysis.totalBytes), color: t.accent),
              _KpiCard(label: '平均耗时', value: '${analysis.avgMs} ms', color: t.ok),
              _KpiCard(label: '4xx / 5xx / 错误', value: '${analysis.errorCount}', color: analysis.errorCount > 0 ? t.err : t.ok),
            ],
          ),
          if (analysis.byStatus.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final e in analysis.byStatus.entries)
                  NpPill(
                    '${e.key}: ${e.value}',
                    mono: true,
                    tone: e.key == '2xx'
                        ? NpTone.ok
                        : (e.key == '4xx' || e.key == '5xx' || e.key == 'ERR')
                            ? NpTone.err
                            : (e.key == 'TUNNEL' ? NpTone.violet : NpTone.accent),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          NpCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('按域名流量占比', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink)),
                const SizedBox(height: 12),
                for (final h in analysis.byHost.take(12)) ...[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text.rich(
                          TextSpan(children: [
                            TextSpan(text: h.host, style: monoText(context, size: 12, weight: FontWeight.w600, color: t.ink)),
                            TextSpan(text: '  (${h.count} 次 · 均 ${h.avgMs}ms)', style: TextStyle(fontSize: 11.5, color: t.muted)),
                          ]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${formatBytes(h.totalBytes)} · ${h.percent.toStringAsFixed(0)}%',
                        style: monoText(context, size: 12, color: t.ink2),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                      value: (h.percent / 100.0).clamp(0.0, 1.0),
                      minHeight: 7,
                      backgroundColor: t.surface2,
                      valueColor: AlwaysStoppedAnimation<Color>(t.accent),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          _buildCaptureTable(context, ctrl, analysis.entries, wide: wide),
        ],
      ],
    );
  }

  Widget _buildConnTab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final q = _connFilterCtrl.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _connections
        : _connections.where((c) {
            return '${c.processName} ${c.pid} ${c.protocol} ${c.localAddress} ${c.remoteAddress} ${c.state}'
                .toLowerCase()
                .contains(q);
          }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          padding: const EdgeInsets.all(14),
          child: Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  NpCtaButton(
                    label: '刷新连接',
                    height: 34,
                    icon: Icons.refresh_rounded,
                    loading: _loadingConn,
                    onPressed: _loadConnections,
                  ),
                  const SizedBox(width: 10),
                  NpPill('${filtered.length} 条', mono: true),
                ],
              ),
              SizedBox(
                width: 220,
                child: TextField(
                  controller: _connFilterCtrl,
                  style: TextStyle(fontSize: 12, color: t.ink),
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(hintText: '过滤进程 / IP / 状态...'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (_connNote != null)
          NpBanner(message: _connNote!, tone: PlatformInfo.isMobile ? NpTone.warn : NpTone.muted)
        else if (filtered.isEmpty)
          const NpCard(child: NpEmptyState(message: '点击「刷新连接」读取当前系统的活跃 TCP/UDP 连接'))
        else
          NpCard(
            padding: EdgeInsets.zero,
            radius: 14,
            child: Column(
              children: [
                for (var i = 0; i < filtered.length && i < 150; i++)
                  Builder(
                    builder: (_) {
                      final c = filtered[i];
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: i < filtered.length - 1 && i < 149
                            ? BoxDecoration(border: Border(bottom: BorderSide(color: t.border)))
                            : null,
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text.rich(
                                    TextSpan(children: [
                                      TextSpan(text: c.processName, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                                      TextSpan(text: '  ${c.protocol} · PID ${c.pid}', style: monoText(context, size: 11.5, color: t.muted)),
                                    ]),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${c.localAddress} → ${c.remoteAddress}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: monoText(context, size: 12, color: t.ink2),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            NpPill(
                              c.state,
                              mono: true,
                              tone: c.state == 'ESTABLISHED'
                                  ? NpTone.ok
                                  : (c.state == 'CLOSE_WAIT' || c.state == 'TIME_WAIT' ? NpTone.warn : NpTone.muted),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = AppScope.of(context);
    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 820;
        return ListView(
          padding: npPagePadding(c.maxWidth, maxContentWidth: 1160),
          children: [
            NpPageHeader(
              title: '抓包与流量分析',
              subtitle: '零 root 本地 HTTP 代理抓包、HTTPS 隧道元数据、HAR 导入分析与活跃连接',
              onBack: ctrl.closeActiveTool,
            ),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: NpSegmented<String>(
                  value: _tab,
                  items: const [
                    ('proxy', 'HTTP 代理抓包'),
                    ('har', 'HAR 流量分析'),
                    ('conn', '活跃连接'),
                  ],
                  onChanged: (v) {
                    setState(() => _tab = v);
                    if (v == 'conn' && _connections.isEmpty && _connNote == null) {
                      _loadConnections();
                    }
                  },
                ),
              ),
            ),
            const SizedBox(height: 14),
            switch (_tab) {
              'proxy' => _buildProxyTab(context, ctrl, wide: wide),
              'har' => _buildHarTab(context, ctrl, wide: wide),
              _ => _buildConnTab(context),
            },
          ],
        );
      },
    );
  }
}

class _KpiCard extends StatelessWidget {
  const _KpiCard({required this.label, required this.value, required this.color});
  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return NpCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      radius: 13,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: t.muted)),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: monoText(context, size: 17, weight: FontWeight.w800, color: color),
          ),
        ],
      ),
    );
  }
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/ops_models.dart';
import '../../../core/services/local_network_service.dart';
import '../../../core/services/syslog_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/platform_info.dart';
import '../../../core/widgets/np_components.dart';

class SyslogPage extends StatefulWidget {
  const SyslogPage({super.key});

  @override
  State<SyslogPage> createState() => _SyslogPageState();
}

class _SyslogPageState extends State<SyslogPage> {
  final _portCtrl = TextEditingController(text: '5140');
  String _proto = 'both'; // udp | tcp | both
  final bool _ipv6 = true;
  bool _loopbackOnly = false;
  int _maxBuffer = 5000;

  SyslogServer? _server;
  StreamSubscription<SyslogEntry>? _sub;
  List<String> _localIps = const [];

  final List<SyslogEntry> _entries = [];
  bool _paused = false;
  int _pausedNewCount = 0;

  // Filters
  int _maxSeverity = 7; // show severity <= _maxSeverity (7 = all)
  int? _facilityFilter; // null = all
  final _sourceCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();
  bool _useRegex = false;
  SyslogEntry? _selected;

  @override
  void initState() {
    super.initState();
    _loadLocalIps();
  }

  Future<void> _loadLocalIps() async {
    try {
      final ifaces = await LocalNetworkService.listInterfaces();
      final ips = ifaces
          .where((i) => i.isActive && !i.isLoopback && !i.isTunnel)
          .expand((i) => i.ipv4)
          .toList();
      if (mounted) setState(() => _localIps = ips);
    } catch (_) {}
  }

  @override
  void dispose() {
    _sub?.cancel();
    _server?.close();
    _portCtrl.dispose();
    _sourceCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _toggleServer() async {
    if (_server != null) {
      await _sub?.cancel();
      _sub = null;
      await _server!.close();
      if (mounted) setState(() => _server = null);
      return;
    }
    final port = (int.tryParse(_portCtrl.text.trim()) ?? 5140).clamp(1, 65535);
    try {
      final s = await SyslogServer.start(
        port: port,
        enableUdp: _proto == 'udp' || _proto == 'both',
        enableTcp: _proto == 'tcp' || _proto == 'both',
        ipv6: _ipv6,
        loopbackOnly: _loopbackOnly,
      );
      _sub = s.onEntry.listen((entry) {
        _entries.insert(0, entry);
        if (_entries.length > _maxBuffer) {
          _entries.removeRange(_maxBuffer, _entries.length);
        }
        if (!mounted) return;
        if (_paused) {
          setState(() => _pausedNewCount++);
        } else {
          setState(() {});
        }
      });
      if (mounted) {
        setState(() => _server = s);
      } else {
        await s.close();
      }
    } catch (e) {
      if (mounted) showNotice(context, '启动 Syslog 监听失败：$e');
    }
  }

  NpTone _sevTone(int sev) {
    if (sev <= 3) return NpTone.err;
    if (sev == 4) return NpTone.warn;
    if (sev == 5) return NpTone.accent;
    if (sev == 6) return NpTone.ok;
    return NpTone.muted;
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final running = _server != null;
    final port = int.tryParse(_portCtrl.text.trim()) ?? 5140;
    final privilegedHint = port < 1024 && (PlatformInfo.isMacOS || PlatformInfo.isLinux || PlatformInfo.isAndroid);

    final srcQ = _sourceCtrl.text.trim().toLowerCase();
    final q = _searchCtrl.text.trim();
    RegExp? re;
    String? regexErr;
    if (_useRegex && q.isNotEmpty) {
      try {
        re = RegExp(q, caseSensitive: false);
      } catch (e) {
        regexErr = '正则无效：$e';
      }
    }

    final filtered = _entries.where((e) {
      if (e.severity > _maxSeverity) return false;
      if (_facilityFilter != null && e.facility != _facilityFilter) return false;
      if (srcQ.isNotEmpty && !e.sourceIp.toLowerCase().contains(srcQ) && !(e.hostname?.toLowerCase().contains(srcQ) ?? false)) {
        return false;
      }
      if (q.isEmpty) return true;
      final hay = '${e.hostname ?? ""} ${e.appName ?? ""} ${e.message} ${e.raw}';
      if (_useRegex) return re?.hasMatch(hay) ?? true;
      return hay.toLowerCase().contains(q.toLowerCase());
    }).toList();

    final displayIp = _localIps.isNotEmpty ? _localIps.first : '10.0.0.100';
    final actualPort = _server?.udpPort ?? _server?.tcpPort ?? port;

    return LayoutBuilder(
      builder: (context, c) => ListView(
        padding: npPagePadding(c.maxWidth),
        children: [
          NpPageHeader(
            title: 'Syslog 轻量接收器',
            subtitle: '本地监听 UDP / TCP（含 RFC 6587 长度帧），实时解析 RFC 3164 / 5424 与交换机日志，支持分级过滤与导出',
            onBack: ctrl.closeActiveTool,
          ),
          const SizedBox(height: 14),
          NpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: 96,
                      child: TextField(
                        controller: _portCtrl,
                        enabled: !running,
                        keyboardType: TextInputType.number,
                        style: monoText(context, size: 13),
                        onChanged: (_) => setState(() {}),
                        decoration: const InputDecoration(labelText: '端口', hintText: '5140'),
                      ),
                    ),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: NpSegmented<String>(
                        value: _proto,
                        items: const [('both', 'UDP + TCP'), ('udp', '仅 UDP'), ('tcp', '仅 TCP')],
                        onChanged: (v) {
                          if (!running) setState(() => _proto = v);
                        },
                      ),
                    ),
                    NpDropdown<int>(
                      value: _maxBuffer,
                      height: 36,
                      items: const [(1000, '缓冲 1000 条'), (5000, '缓冲 5000 条'), (10000, '缓冲 1 万条')],
                      onChanged: (v) => setState(() => _maxBuffer = v),
                    ),
                    NpFilterChip(
                      label: '仅本机 127.0.0.1',
                      selected: _loopbackOnly,
                      onTap: running ? () {} : () => setState(() => _loopbackOnly = !_loopbackOnly),
                    ),
                    NpCtaButton(
                      label: running ? '停止监听' : '开始监听',
                      icon: running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                      height: 36,
                      onPressed: _toggleServer,
                    ),
                  ],
                ),
                if (privilegedHint && !running) ...[
                  const SizedBox(height: 8),
                  Text('提示：非 root 权限通常无法绑定 < 1024 端口（如 514），建议使用默认 5140。', style: TextStyle(fontSize: 12, color: t.warn)),
                ],
                if (running) ...[
                  const SizedBox(height: 10),
                  NpBanner(
                    title: '正在监听 ${_loopbackOnly ? "127.0.0.1" : (_server!.dualStack ? "0.0.0.0 / ::" : "0.0.0.0")}:$actualPort'
                        '（${_server!.udpPort != null ? "UDP" : ""}${_server!.udpPort != null && _server!.tcpPort != null ? "+" : ""}${_server!.tcpPort != null ? "TCP" : ""}）',
                    message: '累计接收 ${_server!.totalReceived} 条 · 活跃 TCP 连接 ${_server!.activeTcpClients} · 点击下方示例命令可快速配置交换机推送：',
                    tone: NpTone.ok,
                    icon: Icons.hearing_rounded,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final ip in _localIps)
                        InkWell(
                          onTap: () => copyWithToast(context, '$ip:$actualPort'),
                          child: NpPill('$ip:$actualPort', mono: true, tone: NpTone.accent, rounded: false),
                        ),
                      InkWell(
                        onTap: () => copyWithToast(context, 'logging host $displayIp transport udp port $actualPort'),
                        child: const NpPill('复制 Cisco 命令', rounded: false),
                      ),
                      InkWell(
                        onTap: () => copyWithToast(context, 'info-center loghost $displayIp port $actualPort'),
                        child: const NpPill('复制 华为/H3C 命令', rounded: false),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          NpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: 210,
                      child: TextField(
                        controller: _searchCtrl,
                        onChanged: (_) => setState(() {}),
                        style: TextStyle(fontSize: 12.5, color: t.ink),
                        decoration: const InputDecoration(hintText: '搜索关键字 / 正则...', isDense: true),
                      ),
                    ),
                    NpFilterChip(
                      label: '正则',
                      selected: _useRegex,
                      onTap: () => setState(() => _useRegex = !_useRegex),
                    ),
                    SizedBox(
                      width: 145,
                      child: TextField(
                        controller: _sourceCtrl,
                        onChanged: (_) => setState(() {}),
                        style: monoText(context, size: 12.5),
                        decoration: const InputDecoration(hintText: '来源 IP / 主机', isDense: true),
                      ),
                    ),
                    NpDropdown<int>(
                      value: _maxSeverity,
                      height: 34,
                      items: [
                        for (var i = 0; i < kSyslogSeverityLabels.length; i++)
                          (i, '≤ ${kSyslogSeverityLabels[i]} (${kSyslogSeverityCn[i]})'),
                      ],
                      onChanged: (v) => setState(() => _maxSeverity = v),
                    ),
                    NpDropdown<int?>(
                      value: _facilityFilter,
                      height: 34,
                      items: [
                        const (null, '全部 Facility'),
                        for (var i = 0; i < kSyslogFacilityLabels.length; i++) (i, '$i · ${kSyslogFacilityLabels[i]}'),
                      ],
                      onChanged: (v) => setState(() => _facilityFilter = v),
                    ),
                  ],
                ),
                if (regexErr != null) ...[
                  const SizedBox(height: 6),
                  Text(regexErr, style: TextStyle(fontSize: 11.5, color: t.err)),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    NpPill('显示 ${filtered.length} / ${_entries.length}', mono: true),
                    NpGhostButton(
                      label: _paused ? '恢复刷新${_pausedNewCount > 0 ? " (+$_pausedNewCount)" : ""}' : '暂停刷新',
                      height: 30,
                      onPressed: () => setState(() {
                        _paused = !_paused;
                        if (!_paused) _pausedNewCount = 0;
                      }),
                    ),
                    if (_entries.isNotEmpty) ...[
                      NpGhostButton(
                        label: '复制 CSV',
                        height: 30,
                        onPressed: () => copyWithToast(
                          context,
                          SyslogService.exportCsv(filtered, privacyMode: ctrl.privacyMode),
                          label: ctrl.privacyMode ? '已复制脱敏 Syslog CSV' : '已复制 Syslog CSV',
                        ),
                      ),
                      NpGhostButton(
                        label: '复制 TXT',
                        height: 30,
                        onPressed: () => copyWithToast(context, SyslogService.exportText(filtered), label: '已复制 Syslog 日志'),
                      ),
                      NpGhostButton(
                        label: '清空',
                        height: 30,
                        onPressed: () => setState(() {
                          _entries.clear();
                          _selected = null;
                          _pausedNewCount = 0;
                        }),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          if (_selected != null) ...[
            const SizedBox(height: 12),
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text('日志详情 #${_selected!.id}', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: t.ink)),
                      const Spacer(),
                      NpGhostButton(label: '复制原文', height: 28, onPressed: () => copyWithToast(context, _selected!.raw)),
                      const SizedBox(width: 6),
                      IconButton(
                        icon: const Icon(Icons.close_rounded, size: 16),
                        onPressed: () => setState(() => _selected = null),
                      ),
                    ],
                  ),
                  NpKeyValueRow(label: '接收时间', value: '${formatDateTime(_selected!.receivedAt)} (${_selected!.transport})'),
                  NpKeyValueRow(label: '来源', value: '${_selected!.sourceIp}:${_selected!.sourcePort}'),
                  NpKeyValueRow(label: '级别 / 设施', value: '${_selected!.severityLabel} (${_selected!.severity}) / ${_selected!.facilityLabel} (${_selected!.facility}) · ${_selected!.format}'),
                  if (_selected!.hostname != null) NpKeyValueRow(label: '主机名', value: _selected!.hostname!),
                  if (_selected!.appName != null) NpKeyValueRow(label: '应用 / 标签', value: _selected!.appName!),
                  if (_selected!.structuredData != null) NpKeyValueRow(label: '结构化数据', value: _selected!.structuredData!),
                  const SizedBox(height: 6),
                  SelectableText(_selected!.raw, style: monoText(context, size: 11.5, color: t.ink2)),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          NpCard(
            padding: EdgeInsets.zero,
            child: filtered.isEmpty
                ? NpEmptyState(
                    icon: Icons.article_outlined,
                    message: running ? '已启动监听，等待设备推送 Syslog 日志...' : '点击「开始监听」接收局域网设备推送的 Syslog 日志',
                  )
                : ListView.separated(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: filtered.length > 200 ? 200 : filtered.length,
                    separatorBuilder: (_, _) => Divider(height: 1, color: t.border),
                    itemBuilder: (_, i) {
                      final e = filtered[i];
                      final isSel = _selected?.id == e.id;
                      return InkWell(
                        onTap: () => setState(() => _selected = e),
                        child: Container(
                          color: isSel ? t.rowHighlight : null,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 64,
                                child: Text(formatTimeHms(e.receivedAt), style: monoText(context, size: 11, color: t.muted)),
                              ),
                              SizedBox(
                                width: 62,
                                child: NpPill(e.severityLabel, tone: _sevTone(e.severity), rounded: false),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '${e.hostname ?? e.sourceIp} · ${e.facilityLabel}${e.appName != null ? " · ${e.appName}" : ""}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: monoText(context, size: 11, color: t.muted),
                                    ),
                                    const SizedBox(height: 1),
                                    Text(
                                      e.message,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: monoText(context, size: 12, color: t.ink),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

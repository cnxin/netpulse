import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/batch3_models.dart';
import '../../../core/services/socket_debug_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/codec_utils.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/text_encoding.dart';
import '../../../core/widgets/np_components.dart';

/// TCP / TLS / UDP / WebSocket debugger + saved packet templates + local rule Mock (v2.7.0).
class SocketDebugPage extends StatefulWidget {
  const SocketDebugPage({super.key, this.initialSection = 'client'});

  final String initialSection; // client | templates | mock

  @override
  State<SocketDebugPage> createState() => _SocketDebugPageState();
}

class _SocketDebugPageState extends State<SocketDebugPage> {
  final _client = SocketDebugClient();
  final _mockServer = SocketMockServer();
  StreamSubscription<SocketMessage>? _sub;
  StreamSubscription<SocketMockLogEntry>? _mockSub;
  final List<SocketMessage> _logs = [];
  final List<SocketMockLogEntry> _mockLogs = [];

  late String _section;
  String _protocol = 'tcp'; // tcp | tls | udp | ws
  final _hostCtrl = TextEditingController(text: '127.0.0.1');
  final _portCtrl = TextEditingController(text: '8080');
  final _wsUrlCtrl = TextEditingController(text: 'wss://echo.websocket.events');
  final _payloadCtrl = TextEditingController(text: 'HELLO');

  bool _connecting = false;
  bool _hexSend = false;
  bool _hexView = false;
  bool _appendCrlf = true;

  List<SocketPacketTemplate> _templates = List<SocketPacketTemplate>.from(kDefaultSocketTemplates);
  List<SocketMockRule> _mockRules = List<SocketMockRule>.from(kDefaultMockRules);
  String _mockProto = 'tcp';
  final _mockPortCtrl = TextEditingController(text: '9000');
  bool _mockAllowLan = false;
  bool _mockHexView = false;

  @override
  void initState() {
    super.initState();
    _section = widget.initialSection;
    _sub = _client.messages.listen((m) {
      if (!mounted) return;
      setState(() {
        _logs.add(m);
        if (_logs.length > 300) _logs.removeAt(0);
      });
    });
    _mockSub = _mockServer.logs.listen((entry) {
      if (!mounted) return;
      setState(() {
        _mockLogs.insert(0, entry);
        if (_mockLogs.length > 200) _mockLogs.removeRange(200, _mockLogs.length);
      });
    });
    unawaited(_loadPresets());
  }

  Future<void> _loadPresets() async {
    final res = await Future.wait([
      SocketPresetStore.loadTemplates(),
      SocketPresetStore.loadMockRules(),
    ]);
    if (!mounted) return;
    setState(() {
      _templates = res[0] as List<SocketPacketTemplate>;
      _mockRules = res[1] as List<SocketMockRule>;
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _mockSub?.cancel();
    unawaited(_client.dispose());
    unawaited(_mockServer.dispose());
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _wsUrlCtrl.dispose();
    _payloadCtrl.dispose();
    _mockPortCtrl.dispose();
    super.dispose();
  }

  Future<void> _toggleConnect() async {
    if (_client.isConnected) {
      await _client.disconnect();
      if (mounted) setState(() {});
      return;
    }
    setState(() => _connecting = true);
    final err = await _client.connect(
      protocol: _protocol,
      hostOrUrl: _protocol == 'ws' ? _wsUrlCtrl.text : _hostCtrl.text,
      port: int.tryParse(_portCtrl.text.trim()),
    );
    if (!mounted) return;
    setState(() => _connecting = false);
    if (err != null) showNotice(context, err);
  }

  Future<void> _send() async {
    Uint8List bytes;
    if (_hexSend) {
      final parsed = CodecUtils.hexToBytes(_payloadCtrl.text);
      if (parsed == null) {
        showNotice(context, 'Hex 格式无效，请输入偶数位十六进制（如 48 65 6C 6C 6F）');
        return;
      }
      bytes = parsed;
    } else {
      final text = _appendCrlf && _protocol != 'ws'
          ? '${_payloadCtrl.text}\r\n'
          : _payloadCtrl.text;
      bytes = Uint8List.fromList(utf8.encode(text));
    }
    final err = await _client.send(bytes, asText: !_hexSend);
    if (err != null && mounted) showNotice(context, err);
  }

  Future<void> _saveCurrentAsTemplate() async {
    final nameCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('保存为报文模板'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: nameCtrl, autofocus: true, decoration: const InputDecoration(labelText: '模板名称 *')),
            const SizedBox(height: 8),
            TextField(controller: noteCtrl, decoration: const InputDecoration(labelText: '备注（可选）')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
        ],
      ),
    );
    final name = nameCtrl.text.trim();
    final note = noteCtrl.text.trim();
    nameCtrl.dispose();
    noteCtrl.dispose();
    if (ok != true || name.isEmpty || !mounted) return;
    final tpl = SocketPacketTemplate(
      id: 'tpl_${DateTime.now().microsecondsSinceEpoch}',
      name: name,
      protocol: _protocol,
      host: _protocol == 'ws' ? _wsUrlCtrl.text.trim() : _hostCtrl.text.trim(),
      port: (int.tryParse(_portCtrl.text.trim()) ?? (_protocol == 'tls' ? 443 : 8080)).clamp(1, 65535),
      payload: _payloadCtrl.text,
      isHex: _hexSend,
      appendCrLf: _appendCrlf,
      note: note,
    );
    final next = [tpl, ..._templates];
    setState(() => _templates = next);
    await SocketPresetStore.saveTemplates(next);
    if (mounted) showNotice(context, '已保存模板「$name」');
  }

  Future<void> _loadTemplate(SocketPacketTemplate tpl) async {
    if (_client.isConnected) await _client.disconnect();
    setState(() {
      _protocol = tpl.protocol;
      if (tpl.protocol == 'ws') {
        _wsUrlCtrl.text = tpl.host;
      } else {
        _hostCtrl.text = tpl.host;
        _portCtrl.text = '${tpl.port}';
      }
      _payloadCtrl.text = tpl.payload;
      _hexSend = tpl.isHex;
      _appendCrlf = tpl.appendCrLf;
      _section = 'client';
    });
    if (mounted) showNotice(context, '已载入模板「${tpl.name}」');
  }

  Future<void> _openTemplatesJsonDialog() async {
    final exported = SocketPresetStore.exportTemplatesJson(_templates);
    final importCtrl = TextEditingController();
    var mode = 'export';
    final imported = await showDialog<List<SocketPacketTemplate>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('报文模板 JSON 导入 / 导出'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  NpSegmented<String>(
                    value: mode,
                    items: const [('export', '导出'), ('import', '导入')],
                    onChanged: (v) => setDlg(() => mode = v),
                  ),
                  const SizedBox(height: 10),
                  if (mode == 'export')
                    Container(
                      constraints: const BoxConstraints(maxHeight: 260),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: NetPulseTokens.of(ctx).border),
                      ),
                      child: SingleChildScrollView(child: SelectableText(exported, style: kMonoStyle.copyWith(fontSize: 11))),
                    )
                  else
                    TextField(
                      controller: importCtrl,
                      maxLines: 8,
                      style: kMonoStyle.copyWith(fontSize: 11),
                      decoration: const InputDecoration(hintText: '粘贴 socket-templates JSON…'),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
            if (mode == 'export')
              FilledButton(
                onPressed: () => copyWithToast(ctx, exported, label: '已复制模板 JSON'),
                child: const Text('复制'),
              )
            else
              FilledButton(
                onPressed: () {
                  try {
                    Navigator.pop(ctx, SocketPresetStore.importTemplatesJson(importCtrl.text));
                  } catch (e) {
                    showNotice(ctx, '解析失败：$e');
                  }
                },
                child: const Text('合并导入'),
              ),
          ],
        ),
      ),
    );
    importCtrl.dispose();
    if (imported == null || imported.isEmpty || !mounted) return;
    final map = {for (final t in _templates) t.id: t};
    for (final t in imported) {
      map[t.id] = t;
    }
    final next = map.values.toList();
    setState(() => _templates = next);
    await SocketPresetStore.saveTemplates(next);
    if (mounted) showNotice(context, '已合并导入 ${imported.length} 条模板');
  }

  Future<void> _toggleMockServer() async {
    if (_mockServer.isRunning) {
      await _mockServer.stop();
      if (mounted) setState(() {});
      return;
    }
    final port = (int.tryParse(_mockPortCtrl.text.trim()) ?? 9000).clamp(1, 65535);
    final err = await _mockServer.start(
      protocol: _mockProto,
      port: port,
      allowLan: _mockAllowLan,
      rulesProvider: () => _mockRules,
    );
    if (!mounted) return;
    setState(() {});
    if (err != null) {
      showNotice(context, err);
    } else {
      showNotice(context, 'Mock 已监听 ${_mockProto.toUpperCase()} ${_mockServer.bindAddress}:${_mockServer.boundPort}');
    }
  }

  Future<void> _addMockRule() async {
    final nameCtrl = TextEditingController();
    final patCtrl = TextEditingController();
    final replyCtrl = TextEditingController(text: 'OK');
    var mode = 'contains';
    var replyIsHex = false;
    var appendCrlf = true;
    final rule = await showDialog<SocketMockRule>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('新增 Mock 自动应答规则'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: '规则名称 *')),
                  const SizedBox(height: 10),
                  NpDropdown<String>(
                    value: mode,
                    items: const [
                      ('contains', '文本包含 (contains)'),
                      ('exact', '文本完全匹配 (exact)'),
                      ('regex', '正则匹配 (regex)'),
                      ('hex', 'Hex 子序列匹配'),
                      ('any', '匹配任意报文 (兜底)'),
                    ],
                    onChanged: (v) => setDlg(() => mode = v),
                  ),
                  if (mode != 'any') ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: patCtrl,
                      style: kMonoStyle.copyWith(fontSize: 12),
                      decoration: InputDecoration(labelText: mode == 'hex' ? '匹配 Hex（如 01 03）' : '匹配内容'),
                    ),
                  ],
                  const SizedBox(height: 8),
                  TextField(
                    controller: replyCtrl,
                    maxLines: 2,
                    style: kMonoStyle.copyWith(fontSize: 12),
                    decoration: InputDecoration(labelText: replyIsHex ? '返回 Hex 字节' : '返回文本内容'),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      NpFilterChip(label: '返回 Hex', selected: replyIsHex, onTap: () => setDlg(() => replyIsHex = !replyIsHex)),
                      if (!replyIsHex)
                        NpFilterChip(label: '追加 \\r\\n', selected: appendCrlf, onTap: () => setDlg(() => appendCrlf = !appendCrlf)),
                    ],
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
                if (name.isEmpty) return;
                if (replyIsHex && CodecUtils.hexToBytes(replyCtrl.text) == null) {
                  showNotice(ctx, '返回 Hex 格式无效');
                  return;
                }
                if (mode == 'regex') {
                  try {
                    RegExp(patCtrl.text);
                  } catch (_) {
                    showNotice(ctx, '正则表达式无效');
                    return;
                  }
                }
                Navigator.pop(
                  ctx,
                  SocketMockRule(
                    id: 'mr_${DateTime.now().microsecondsSinceEpoch}',
                    name: name,
                    matchMode: mode,
                    pattern: patCtrl.text,
                    reply: replyCtrl.text,
                    replyIsHex: replyIsHex,
                    appendCrLf: appendCrlf,
                  ),
                );
              },
              child: const Text('添加'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    patCtrl.dispose();
    replyCtrl.dispose();
    if (rule == null || !mounted) return;
    final next = [..._mockRules, rule];
    setState(() => _mockRules = next);
    await SocketPresetStore.saveMockRules(next);
  }

  String _formatBytes(Uint8List bytes, bool hex) =>
      hex ? CodecUtils.bytesToHex(bytes) : TextEncodingUtils.decodeNetworkText(bytes).trimRight();

  String _formatMsg(SocketMessage m) {
    if (m.direction == 'sys') return m.note ?? '';
    return _formatBytes(m.bytes, _hexView);
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final connected = _client.isConnected;

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: 'Socket 调试助手',
              subtitle: 'TCP / TLS / UDP / WebSocket 收发客户端、可保存报文模板库与本地规则 Mock 应答',
              onBack: ctrl.closeActiveTool,
              trailing: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  if (_mockServer.isRunning)
                    NpPill('Mock :${_mockServer.boundPort}', tone: NpTone.violet, dot: true, mono: true),
                  NpPill(connected ? '已连接' : '未连接', tone: connected ? NpTone.ok : NpTone.muted, dot: connected),
                ],
              ),
            ),
            const SizedBox(height: 12),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: NpSegmented<String>(
                value: _section,
                items: [
                  const ('client', '收发客户端'),
                  ('templates', '报文模板 (${_templates.length})'),
                  ('mock', _mockServer.isRunning ? 'Mock 运行中' : '本地 Mock'),
                ],
                onChanged: (v) => setState(() => _section = v),
              ),
            ),
            const SizedBox(height: 14),
            if (_section == 'client')
              ..._buildClientSection(context, t, connected)
            else if (_section == 'templates')
              ..._buildTemplatesSection(context, t)
            else
              ..._buildMockSection(context, t),
          ],
        );
      },
    );
  }

  List<Widget> _buildClientSection(BuildContext context, NetPulseTokens t, bool connected) {
    return [
      NpCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: NpSegmented<String>(
                value: _protocol,
                items: const [
                  ('tcp', 'TCP'),
                  ('tls', 'TLS'),
                  ('udp', 'UDP'),
                  ('ws', 'WebSocket'),
                ],
                onChanged: (v) async {
                  if (connected) await _client.disconnect();
                  setState(() {
                    _protocol = v;
                    if (v == 'tls' && _portCtrl.text.trim() == '8080') _portCtrl.text = '443';
                    if (v == 'tcp' && _portCtrl.text.trim() == '443') _portCtrl.text = '8080';
                  });
                },
              ),
            ),
            if (_protocol == 'tls') ...[
              const SizedBox(height: 8),
              Text('TLS 模式默认强制校验证书链与主机名。', style: TextStyle(fontSize: 11.5, color: t.muted)),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                if (_protocol == 'ws')
                  Expanded(
                    child: TextField(
                      controller: _wsUrlCtrl,
                      style: monoText(context, size: 12),
                      decoration: const InputDecoration(hintText: 'wss://example.com/ws'),
                    ),
                  )
                else ...[
                  Expanded(
                    child: TextField(
                      controller: _hostCtrl,
                      style: monoText(context, size: 13),
                      decoration: const InputDecoration(hintText: '主机 / IP'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 88,
                    child: TextField(
                      controller: _portCtrl,
                      keyboardType: TextInputType.number,
                      style: monoText(context, size: 13),
                      decoration: const InputDecoration(hintText: '端口'),
                    ),
                  ),
                ],
                const SizedBox(width: 8),
                NpCtaButton(
                  label: connected ? '断开' : (_protocol == 'udp' ? '就绪' : '连接'),
                  loading: _connecting,
                  onPressed: _toggleConnect,
                ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      NpCard(
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
              child: SizedBox(
                width: double.infinity,
                child: Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('收发日志 (${_logs.length})', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                    Wrap(
                      spacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        NpFilterChip(
                          label: _hexView ? '显示：Hex' : '显示：UTF-8',
                          selected: _hexView,
                          onTap: () => setState(() => _hexView = !_hexView),
                        ),
                        InkWell(
                          onTap: () => setState(() => _logs.clear()),
                          child: Text('清空', style: TextStyle(fontSize: 12, color: t.muted)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Container(
              width: double.infinity,
              height: 220,
              color: t.logBg,
              padding: const EdgeInsets.all(12),
              child: _logs.isEmpty
                  ? Text('建立连接后在此查看 TX/RX 报文。', style: monoText(context, size: 12, color: t.muted))
                  : ListView.builder(
                      itemCount: _logs.length,
                      itemBuilder: (_, i) {
                        final m = _logs[_logs.length - 1 - i];
                        final tag = m.direction == 'tx' ? 'TX' : (m.direction == 'rx' ? 'RX' : 'SYS');
                        final col = m.direction == 'tx' ? t.accent : (m.direction == 'rx' ? t.ok : t.muted);
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: SelectableText(
                            '${formatTimeHms(m.timestamp)} [$tag]${m.bytes.isNotEmpty ? " (${m.bytes.length}B)" : ""}${m.note != null && m.direction != "sys" ? " ${m.note}" : ""}: ${_formatMsg(m)}',
                            style: monoText(context, size: 12, color: col),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      NpCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _payloadCtrl,
              maxLines: 3,
              style: monoText(context, size: 12),
              decoration: InputDecoration(
                hintText: _hexSend ? '输入十六进制字节，如 48 65 6C 6C 6F' : '输入要发送的文本数据...',
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    NpFilterChip(
                      label: 'Hex 发送',
                      selected: _hexSend,
                      onTap: () => setState(() => _hexSend = !_hexSend),
                    ),
                    if (_protocol != 'ws' && !_hexSend)
                      NpFilterChip(
                        label: '追加 \\r\\n',
                        selected: _appendCrlf,
                        onTap: () => setState(() => _appendCrlf = !_appendCrlf),
                      ),
                    NpGhostButton(
                      label: '存为模板',
                      icon: Icons.bookmark_add_outlined,
                      height: 36,
                      onPressed: () => unawaited(_saveCurrentAsTemplate()),
                    ),
                  ],
                ),
                NpCtaButton(
                  label: '发送',
                  icon: Icons.send_rounded,
                  height: 36,
                  onPressed: connected ? _send : null,
                ),
              ],
            ),
          ],
        ),
      ),
    ];
  }

  List<Widget> _buildTemplatesSection(BuildContext context, NetPulseTokens t) {
    return [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          NpGhostButton(
            label: 'JSON 导入/导出',
            icon: Icons.import_export_rounded,
            height: 34,
            onPressed: () => unawaited(_openTemplatesJsonDialog()),
          ),
          NpGhostButton(
            label: '恢复默认示例',
            icon: Icons.restore_rounded,
            height: 34,
            onPressed: () async {
              final next = List<SocketPacketTemplate>.from(kDefaultSocketTemplates);
              setState(() => _templates = next);
              await SocketPresetStore.saveTemplates(next);
            },
          ),
        ],
      ),
      const SizedBox(height: 10),
      if (_templates.isEmpty)
        const NpCard(child: NpEmptyState(message: '暂无保存的报文模板，可在「收发客户端」点击「存为模板」。'))
      else
        ..._templates.map((tpl) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: NpCard(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(tpl.name, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink)),
                              NpPill(tpl.protocol.toUpperCase(), mono: true, tone: NpTone.accent),
                              if (tpl.isHex) const NpPill('HEX', mono: true, tone: NpTone.violet),
                              Text(
                                tpl.protocol == 'ws' ? tpl.host : '${tpl.host}:${tpl.port}',
                                style: kMonoStyle.copyWith(fontSize: 11.5, color: t.muted),
                              ),
                            ],
                          ),
                        ),
                        NpGhostButton(
                          label: '载入',
                          height: 30,
                          onPressed: () => unawaited(_loadTemplate(tpl)),
                        ),
                        IconButton(
                          tooltip: '删除',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(Icons.delete_outline_rounded, size: 17, color: t.err),
                          onPressed: () async {
                            final next = _templates.where((e) => e.id != tpl.id).toList();
                            setState(() => _templates = next);
                            await SocketPresetStore.saveTemplates(next);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      tpl.payload.replaceAll('\r', r'\r').replaceAll('\n', r'\n'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: kMonoStyle.copyWith(fontSize: 11.5, color: t.ink2),
                    ),
                    if (tpl.note.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(tpl.note, style: TextStyle(fontSize: 11.5, color: t.muted)),
                    ],
                  ],
                ),
              ),
            )),
    ];
  }

  List<Widget> _buildMockSection(BuildContext context, NetPulseTokens t) {
    final running = _mockServer.isRunning;
    return [
      NpCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                NpSegmented<String>(
                  value: _mockProto,
                  items: const [('tcp', 'TCP'), ('udp', 'UDP')],
                  onChanged: running ? (_) {} : (v) => setState(() => _mockProto = v),
                ),
                SizedBox(
                  width: 96,
                  height: 36,
                  child: TextField(
                    controller: _mockPortCtrl,
                    enabled: !running,
                    keyboardType: TextInputType.number,
                    style: monoText(context, size: 12.5),
                    decoration: const InputDecoration(
                      labelText: '监听端口',
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    ),
                  ),
                ),
                NpFilterChip(
                  label: _mockAllowLan ? '监听 0.0.0.0 (局域网)' : '仅本机 127.0.0.1',
                  selected: _mockAllowLan,
                  onTap: running ? () {} : () => setState(() => _mockAllowLan = !_mockAllowLan),
                ),
                NpCtaButton(
                  label: running ? '停止 Mock' : '启动 Mock',
                  icon: running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                  height: 36,
                  onPressed: () => unawaited(_toggleMockServer()),
                ),
              ],
            ),
            if (_mockAllowLan) ...[
              const SizedBox(height: 8),
              const NpBanner(
                tone: NpTone.warn,
                icon: Icons.warning_amber_rounded,
                message: '已开启局域网监听（0.0.0.0），仅建议在受控内网联调时使用；内建每秒 64 条应答速率上限。',
              ),
            ],
          ],
        ),
      ),
      const SizedBox(height: 12),
      NpCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('自动应答规则（按顺序首条命中）', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: t.ink)),
                NpGhostButton(
                  label: '新增规则',
                  icon: Icons.add_rounded,
                  height: 30,
                  onPressed: () => unawaited(_addMockRule()),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_mockRules.isEmpty)
              Text('暂无规则（将仅记录收到的数据，不自动回复）。', style: TextStyle(fontSize: 12, color: t.muted))
            else
              for (var i = 0; i < _mockRules.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Checkbox(
                        value: _mockRules[i].enabled,
                        visualDensity: VisualDensity.compact,
                        onChanged: (v) async {
                          final copy = List<SocketMockRule>.from(_mockRules);
                          copy[i] = copy[i].copyWith(enabled: v == true);
                          setState(() => _mockRules = copy);
                          await SocketPresetStore.saveMockRules(copy);
                        },
                      ),
                      Expanded(
                        child: Text(
                          '${_mockRules[i].name}  [${_mockRules[i].matchMode}${_mockRules[i].pattern.isNotEmpty ? ": ${_mockRules[i].pattern}" : ""}] → ${_mockRules[i].reply}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: kMonoStyle.copyWith(fontSize: 11.5, color: _mockRules[i].enabled ? t.ink : t.muted),
                        ),
                      ),
                      IconButton(
                        tooltip: '删除',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(Icons.close_rounded, size: 16, color: t.err),
                        onPressed: () async {
                          final copy = List<SocketMockRule>.from(_mockRules)..removeAt(i);
                          setState(() => _mockRules = copy);
                          await SocketPresetStore.saveMockRules(copy);
                        },
                      ),
                    ],
                  ),
                ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      NpCard(
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
              child: SizedBox(
                width: double.infinity,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('Mock 收发记录 (${_mockLogs.length})', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                    Wrap(
                      spacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        NpFilterChip(
                          label: _mockHexView ? 'Hex' : 'UTF-8',
                          selected: _mockHexView,
                          onTap: () => setState(() => _mockHexView = !_mockHexView),
                        ),
                        InkWell(
                          onTap: () => setState(() => _mockLogs.clear()),
                          child: Text('清空', style: TextStyle(fontSize: 12, color: t.muted)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Container(
              width: double.infinity,
              height: 180,
              color: t.logBg,
              padding: const EdgeInsets.all(12),
              child: _mockLogs.isEmpty
                  ? Text('启动 Mock 后，收到的报文与命中的自动回复会显示在这里。', style: monoText(context, size: 12, color: t.muted))
                  : ListView.builder(
                      itemCount: _mockLogs.length,
                      itemBuilder: (_, i) {
                        final e = _mockLogs[i];
                        final rx = _formatBytes(e.rxBytes, _mockHexView);
                        final tx = e.txBytes == null ? '未命中规则' : '→ ${_formatBytes(e.txBytes!, _mockHexView)} (${e.matchedRuleName})';
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: SelectableText(
                            '${formatTimeHms(e.timestamp)} ${e.peer}  RX: $rx  $tx',
                            style: monoText(context, size: 11.5, color: e.txBytes != null ? t.ok : t.muted),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    ];
  }
}

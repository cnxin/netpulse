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
import '../../../core/widgets/np_components.dart';

class SocketDebugPage extends StatefulWidget {
  const SocketDebugPage({super.key});

  @override
  State<SocketDebugPage> createState() => _SocketDebugPageState();
}

class _SocketDebugPageState extends State<SocketDebugPage> {
  final _client = SocketDebugClient();
  StreamSubscription<SocketMessage>? _sub;
  final List<SocketMessage> _logs = [];

  String _protocol = 'tcp'; // tcp | udp | ws
  final _hostCtrl = TextEditingController(text: '127.0.0.1');
  final _portCtrl = TextEditingController(text: '8080');
  final _wsUrlCtrl = TextEditingController(text: 'wss://echo.websocket.events');
  final _payloadCtrl = TextEditingController(text: 'HELLO');

  bool _connecting = false;
  bool _hexSend = false;
  bool _hexView = false;
  bool _appendCrlf = true;

  @override
  void initState() {
    super.initState();
    _sub = _client.messages.listen((m) {
      if (!mounted) return;
      setState(() {
        _logs.add(m);
        if (_logs.length > 300) _logs.removeAt(0);
      });
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _client.dispose();
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _wsUrlCtrl.dispose();
    _payloadCtrl.dispose();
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

  String _formatMsg(SocketMessage m) {
    if (m.direction == 'sys') return m.note ?? '';
    if (_hexView) return CodecUtils.bytesToHex(m.bytes);
    return utf8.decode(m.bytes, allowMalformed: true);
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
              subtitle: '轻量 TCP / UDP / WebSocket 收发客户端，支持 UTF-8 与 Hex 报文查看',
              onBack: ctrl.closeActiveTool,
              trailing: NpPill(connected ? '已连接' : '未连接', tone: connected ? NpTone.ok : NpTone.muted, dot: connected),
            ),
            const SizedBox(height: 14),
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
                        ('udp', 'UDP'),
                        ('ws', 'WebSocket'),
                      ],
                      onChanged: (v) async {
                        if (connected) await _client.disconnect();
                        setState(() => _protocol = v);
                      },
                    ),
                  ),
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

            // Message log
            NpCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                    decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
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
                  Container(
                    width: double.infinity,
                    height: 240,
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
                                  '${formatTimeHms(m.timestamp)} [$tag]${m.bytes.isNotEmpty ? " (${m.bytes.length}B)" : ""}${m.note != null && m.direction != "sys" ? " ${m.note}" : ""}: ${_formatMsg(m).trimRight()}',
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

            // Composer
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
                        spacing: 10,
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
          ],
        );
      },
    );
  }
}

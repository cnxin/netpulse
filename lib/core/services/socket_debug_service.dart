import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show immutable, kIsWeb;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/batch3_models.dart';
import '../utils/codec_utils.dart';
import '../utils/text_encoding.dart';

/// Unified TCP / TLS / UDP / WebSocket debugging client built purely on `dart:io`.
class SocketDebugClient {
  Socket? _tcp;
  RawDatagramSocket? _udp;
  WebSocket? _ws;
  String? _udpTargetHost;
  int? _udpTargetPort;
  String _protocol = 'tcp';

  final _controller = StreamController<SocketMessage>.broadcast();
  Stream<SocketMessage> get messages => _controller.stream;

  bool get isConnected => _tcp != null || _udp != null || _ws != null;
  String get protocol => _protocol;

  void _emitSys(String text) {
    if (!_controller.isClosed) {
      _controller.add(SocketMessage(
        direction: 'sys',
        timestamp: DateTime.now(),
        bytes: Uint8List(0),
        note: text,
      ));
    }
  }

  Future<String?> connect({
    required String protocol, // 'tcp' | 'tls' | 'udp' | 'ws'
    required String hostOrUrl,
    int? port,
  }) async {
    await disconnect(silent: true);
    _protocol = protocol;
    try {
      if (protocol == 'tcp' || protocol == 'tls') {
        if (kIsWeb) return 'Web 端不支持原生 TCP/TLS 套接字';
        final host = hostOrUrl.trim();
        final p = port ?? (protocol == 'tls' ? 443 : 80);
        if (protocol == 'tls') {
          // Always enforce standard TLS certificate verification.
          _tcp = await SecureSocket.connect(host, p, timeout: const Duration(seconds: 6));
          _emitSys('TLS 已连接 → $host:$p');
        } else {
          _tcp = await Socket.connect(host, p, timeout: const Duration(seconds: 6));
          _emitSys('TCP 已连接 → $host:$p');
        }
        final label = protocol.toUpperCase();
        _tcp!.listen(
          (data) {
            if (!_controller.isClosed) {
              _controller.add(SocketMessage(direction: 'rx', timestamp: DateTime.now(), bytes: data));
            }
          },
          onError: (Object e) {
            _emitSys('$label 错误：$e');
            disconnect(silent: true);
          },
          onDone: () {
            _emitSys('$label 对端已关闭连接');
            _tcp = null;
          },
        );
      } else if (protocol == 'udp') {
        if (kIsWeb) return 'Web 端不支持原生 UDP 套接字';
        final p = port ?? 5353;
        _udpTargetHost = hostOrUrl.trim();
        _udpTargetPort = p;
        _udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
        _emitSys('UDP 本地端口 :${_udp!.port} 已就绪 → 目标 $_udpTargetHost:$p');
        _udp!.listen((ev) {
          if (ev != RawSocketEvent.read) return;
          final dg = _udp?.receive();
          if (dg != null && !_controller.isClosed) {
            _controller.add(SocketMessage(
              direction: 'rx',
              timestamp: DateTime.now(),
              bytes: dg.data,
              note: '来自 ${dg.address.address}:${dg.port}',
            ));
          }
        });
      } else {
        var url = hostOrUrl.trim();
        if (!url.startsWith('ws://') && !url.startsWith('wss://')) {
          url = 'wss://$url';
        }
        _ws = await WebSocket.connect(url).timeout(const Duration(seconds: 6));
        _emitSys('WebSocket 已连接 → $url');
        _ws!.listen(
          (data) {
            final bytes = data is List<int>
                ? Uint8List.fromList(data)
                : Uint8List.fromList(utf8.encode(data.toString()));
            if (!_controller.isClosed) {
              _controller.add(SocketMessage(direction: 'rx', timestamp: DateTime.now(), bytes: bytes));
            }
          },
          onError: (Object e) {
            _emitSys('WebSocket 错误：$e');
            disconnect(silent: true);
          },
          onDone: () {
            _emitSys('WebSocket 连接已关闭 (code=${_ws?.closeCode})');
            _ws = null;
          },
        );
      }
      return null;
    } catch (e) {
      await disconnect(silent: true);
      return '连接失败：$e';
    }
  }

  Future<String?> send(Uint8List bytes, {bool asText = true}) async {
    if (!isConnected) return '尚未建立连接';
    try {
      if (_tcp != null) {
        _tcp!.add(bytes);
        await _tcp!.flush();
      } else if (_udp != null) {
        final addrs = InternetAddress.tryParse(_udpTargetHost!) != null
            ? [InternetAddress(_udpTargetHost!)]
            : await InternetAddress.lookup(_udpTargetHost!);
        if (addrs.isEmpty) return '无法解析 UDP 目标地址';
        _udp!.send(bytes, addrs.first, _udpTargetPort!);
      } else if (_ws != null) {
        _ws!.add(asText ? utf8.decode(bytes, allowMalformed: true) : bytes);
      }
      if (!_controller.isClosed) {
        _controller.add(SocketMessage(direction: 'tx', timestamp: DateTime.now(), bytes: bytes));
      }
      return null;
    } catch (e) {
      return '发送失败：$e';
    }
  }

  Future<void> disconnect({bool silent = false}) async {
    final had = isConnected;
    _tcp?.destroy();
    _tcp = null;
    _udp?.close();
    _udp = null;
    try {
      await _ws?.close();
    } catch (_) {}
    _ws = null;
    if (had && !silent) _emitSys('已断开连接');
  }

  Future<void> dispose() async {
    await disconnect(silent: true);
    await _controller.close();
  }
}

/// Reusable saved packet template (PacketSender-lite, v2.7.0).
@immutable
class SocketPacketTemplate {
  const SocketPacketTemplate({
    required this.id,
    required this.name,
    this.protocol = 'tcp', // tcp | tls | udp | ws
    this.host = '127.0.0.1',
    this.port = 8080,
    required this.payload,
    this.isHex = false,
    this.appendCrLf = true,
    this.note = '',
  });

  final String id;
  final String name;
  final String protocol;
  final String host;
  final int port;
  final String payload;
  final bool isHex;
  final bool appendCrLf;
  final String note;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'protocol': protocol,
        'host': host,
        'port': port,
        'payload': payload,
        'isHex': isHex,
        'appendCrLf': appendCrLf,
        if (note.isNotEmpty) 'note': note,
      };

  factory SocketPacketTemplate.fromJson(Map<String, dynamic> m) {
    final proto = m['protocol']?.toString() ?? 'tcp';
    return SocketPacketTemplate(
      id: m['id']?.toString() ?? 'tpl_${DateTime.now().microsecondsSinceEpoch}',
      name: m['name']?.toString() ?? '未命名模板',
      protocol: const {'tcp', 'tls', 'udp', 'ws'}.contains(proto) ? proto : 'tcp',
      host: m['host']?.toString() ?? '127.0.0.1',
      port: ((m['port'] is int) ? m['port'] as int : int.tryParse('${m['port']}') ?? 8080).clamp(1, 65535),
      payload: m['payload']?.toString() ?? '',
      isHex: m['isHex'] == true,
      appendCrLf: m['appendCrLf'] != false,
      note: m['note']?.toString() ?? '',
    );
  }
}

const List<SocketPacketTemplate> kDefaultSocketTemplates = [
  SocketPacketTemplate(
    id: 'tpl_http_head',
    name: 'HTTP/1.1 HEAD 探测',
    protocol: 'tcp',
    host: 'example.com',
    port: 80,
    payload: 'HEAD / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n',
    isHex: false,
    appendCrLf: true,
    note: '查看服务端响应头',
  ),
  SocketPacketTemplate(
    id: 'tpl_redis_ping',
    name: 'Redis RESP PING',
    protocol: 'tcp',
    host: '127.0.0.1',
    port: 6379,
    payload: 'PING',
    isHex: false,
    appendCrLf: true,
    note: '期望返回 +PONG',
  ),
  SocketPacketTemplate(
    id: 'tpl_modbus_read',
    name: 'Modbus/TCP 读保持寄存器 (Hex)',
    protocol: 'tcp',
    host: '127.0.0.1',
    port: 502,
    payload: '00 01 00 00 00 06 01 03 00 00 00 02',
    isHex: true,
    appendCrLf: false,
    note: 'Unit 1, FC 03, 起始 0x0000, 数量 2',
  ),
  SocketPacketTemplate(
    id: 'tpl_syslog_udp',
    name: 'Syslog RFC 3164 测试 (UDP)',
    protocol: 'udp',
    host: '127.0.0.1',
    port: 5140,
    payload: '<134>Dec 19 12:00:00 SW01 netpulse: test syslog message',
    isHex: false,
    appendCrLf: false,
    note: '可配合本机 Syslog 接收器联调',
  ),
];

/// Ordered auto-reply matching rule for [SocketMockServer].
@immutable
class SocketMockRule {
  const SocketMockRule({
    required this.id,
    required this.name,
    this.matchMode = 'contains', // contains | exact | regex | hex | any
    this.pattern = '',
    this.reply = 'OK',
    this.replyIsHex = false,
    this.appendCrLf = true,
    this.enabled = true,
  });

  final String id;
  final String name;
  final String matchMode;
  final String pattern;
  final String reply;
  final bool replyIsHex;
  final bool appendCrLf;
  final bool enabled;

  SocketMockRule copyWith({bool? enabled}) => SocketMockRule(
        id: id,
        name: name,
        matchMode: matchMode,
        pattern: pattern,
        reply: reply,
        replyIsHex: replyIsHex,
        appendCrLf: appendCrLf,
        enabled: enabled ?? this.enabled,
      );

  bool matches(Uint8List data) {
    if (!enabled) return false;
    switch (matchMode) {
      case 'any':
        return true;
      case 'hex':
        final target = CodecUtils.hexToBytes(pattern);
        if (target == null || target.isEmpty) return false;
        if (target.length > data.length) return false;
        for (var i = 0; i <= data.length - target.length; i++) {
          var ok = true;
          for (var j = 0; j < target.length; j++) {
            if (data[i + j] != target[j]) {
              ok = false;
              break;
            }
          }
          if (ok) return true;
        }
        return false;
      case 'exact':
        return TextEncodingUtils.decodeNetworkText(data).trim() == pattern.trim();
      case 'regex':
        if (pattern.isEmpty) return false;
        try {
          return RegExp(pattern).hasMatch(TextEncodingUtils.decodeNetworkText(data));
        } catch (_) {
          return false;
        }
      default: // contains
        if (pattern.isEmpty) return false;
        return TextEncodingUtils.decodeNetworkText(data).contains(pattern);
    }
  }

  Uint8List? buildReplyBytes() {
    if (replyIsHex) return CodecUtils.hexToBytes(reply);
    final text = appendCrLf ? '$reply\r\n' : reply;
    return Uint8List.fromList(utf8.encode(text));
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'matchMode': matchMode,
        'pattern': pattern,
        'reply': reply,
        'replyIsHex': replyIsHex,
        'appendCrLf': appendCrLf,
        'enabled': enabled,
      };

  factory SocketMockRule.fromJson(Map<String, dynamic> m) => SocketMockRule(
        id: m['id']?.toString() ?? 'mr_${DateTime.now().microsecondsSinceEpoch}',
        name: m['name']?.toString() ?? '规则',
        matchMode: m['matchMode']?.toString() ?? 'contains',
        pattern: m['pattern']?.toString() ?? '',
        reply: m['reply']?.toString() ?? '',
        replyIsHex: m['replyIsHex'] == true,
        appendCrLf: m['appendCrLf'] != false,
        enabled: m['enabled'] != false,
      );
}

const List<SocketMockRule> kDefaultMockRules = [
  SocketMockRule(id: 'mr_ping', name: 'PING → PONG', matchMode: 'contains', pattern: 'PING', reply: 'PONG'),
  SocketMockRule(id: 'mr_hello', name: 'HELLO 应答', matchMode: 'exact', pattern: 'HELLO', reply: 'WORLD'),
  SocketMockRule(id: 'mr_hex', name: 'Hex 01 02 → 06', matchMode: 'hex', pattern: '01 02', reply: '06', replyIsHex: true, appendCrLf: false),
];

@immutable
class SocketMockLogEntry {
  const SocketMockLogEntry({
    required this.timestamp,
    required this.peer,
    required this.rxBytes,
    this.txBytes,
    this.matchedRuleName,
  });

  final DateTime timestamp;
  final String peer;
  final Uint8List rxBytes;
  final Uint8List? txBytes;
  final String? matchedRuleName;
}

/// Lightweight local TCP/UDP auto-reply mock server (defaults strictly to 127.0.0.1).
class SocketMockServer {
  static const int maxRepliesPerSecond = 64;
  static const int maxTcpClients = 32;

  ServerSocket? _tcpServer;
  RawDatagramSocket? _udpSocket;
  final List<Socket> _clients = [];
  final _logCtrl = StreamController<SocketMockLogEntry>.broadcast();

  String _protocol = 'tcp';
  String _bindAddress = '127.0.0.1';
  int _boundPort = 0;
  int _rateWindowSec = 0;
  int _rateCount = 0;

  Stream<SocketMockLogEntry> get logs => _logCtrl.stream;
  bool get isRunning => _tcpServer != null || _udpSocket != null;
  String get protocol => _protocol;
  String get bindAddress => _bindAddress;
  int get boundPort => _boundPort;

  bool _allowReply() {
    final sec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (sec != _rateWindowSec) {
      _rateWindowSec = sec;
      _rateCount = 0;
    }
    if (_rateCount >= maxRepliesPerSecond) return false;
    _rateCount++;
    return true;
  }

  Future<String?> start({
    required String protocol, // 'tcp' | 'udp'
    required int port,
    bool allowLan = false,
    required List<SocketMockRule> Function() rulesProvider,
  }) async {
    if (kIsWeb) return 'Web 端不支持监听本地 TCP/UDP 端口';
    await stop();
    final addr = allowLan ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4;
    _protocol = protocol;
    _bindAddress = allowLan ? '0.0.0.0' : '127.0.0.1';
    try {
      if (protocol == 'udp') {
        final sock = await RawDatagramSocket.bind(addr, port);
        _udpSocket = sock;
        _boundPort = sock.port;
        sock.listen((ev) {
          if (ev != RawSocketEvent.read) return;
          final dg = sock.receive();
          if (dg == null) return;
          final peer = '${dg.address.address}:${dg.port}';
          final matched = _findMatch(rulesProvider(), dg.data);
          Uint8List? reply;
          if (matched != null && _allowReply()) {
            reply = matched.buildReplyBytes();
            if (reply != null) {
              sock.send(reply, dg.address, dg.port);
            }
          }
          _emit(peer, dg.data, reply, matched?.name);
        });
      } else {
        final srv = await ServerSocket.bind(addr, port);
        _tcpServer = srv;
        _boundPort = srv.port;
        srv.listen((client) {
          if (_clients.length >= maxTcpClients) {
            _clients.removeAt(0).destroy();
          }
          _clients.add(client);
          final peer = '${client.remoteAddress.address}:${client.remotePort}';
          client.listen(
            (data) {
              final matched = _findMatch(rulesProvider(), data);
              Uint8List? reply;
              if (matched != null && _allowReply()) {
                reply = matched.buildReplyBytes();
                if (reply != null) {
                  try {
                    client.add(reply);
                  } catch (_) {}
                }
              }
              _emit(peer, data, reply, matched?.name);
            },
            onDone: () => _clients.remove(client),
            onError: (_) {
              _clients.remove(client);
              client.destroy();
            },
          );
        });
      }
      return null;
    } catch (e) {
      await stop();
      return '启动 Mock 失败：$e';
    }
  }

  SocketMockRule? _findMatch(List<SocketMockRule> rules, Uint8List data) {
    for (final r in rules) {
      if (r.matches(data)) return r;
    }
    return null;
  }

  void _emit(String peer, Uint8List rx, Uint8List? tx, String? ruleName) {
    if (_logCtrl.isClosed) return;
    _logCtrl.add(SocketMockLogEntry(
      timestamp: DateTime.now(),
      peer: peer,
      rxBytes: rx,
      txBytes: tx,
      matchedRuleName: ruleName,
    ));
  }

  Future<void> stop() async {
    for (final c in List<Socket>.from(_clients)) {
      c.destroy();
    }
    _clients.clear();
    final srv = _tcpServer;
    _tcpServer = null;
    if (srv != null) {
      try {
        await srv.close();
      } catch (_) {}
    }
    final udp = _udpSocket;
    _udpSocket = null;
    udp?.close();
    _boundPort = 0;
  }

  Future<void> dispose() async {
    await stop();
    await _logCtrl.close();
  }
}

class SocketPresetStore {
  static const String _tplKey = 'np_socket_templates_v1';
  static const String _ruleKey = 'np_socket_mock_rules_v1';

  static Future<List<SocketPacketTemplate>> loadTemplates() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_tplKey);
      if (raw == null || raw.isEmpty) return List<SocketPacketTemplate>.from(kDefaultSocketTemplates);
      final list = jsonDecode(raw);
      if (list is! List) return List<SocketPacketTemplate>.from(kDefaultSocketTemplates);
      return list.whereType<Map<String, dynamic>>().map(SocketPacketTemplate.fromJson).toList();
    } catch (_) {
      return List<SocketPacketTemplate>.from(kDefaultSocketTemplates);
    }
  }

  static Future<void> saveTemplates(List<SocketPacketTemplate> list) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tplKey, jsonEncode(list.take(100).map((e) => e.toJson()).toList()));
  }

  static String exportTemplatesJson(List<SocketPacketTemplate> list) =>
      const JsonEncoder.withIndent('  ').convert({
        'app': 'NetPulse',
        'type': 'socket-templates',
        'version': 1,
        'templates': list.map((e) => e.toJson()).toList(),
      });

  static List<SocketPacketTemplate> importTemplatesJson(String raw) {
    final decoded = jsonDecode(raw);
    final list = decoded is Map ? decoded['templates'] : decoded;
    if (list is! List) throw const FormatException('无效的报文模板 JSON 格式');
    return list.whereType<Map<String, dynamic>>().map(SocketPacketTemplate.fromJson).take(100).toList();
  }

  static Future<List<SocketMockRule>> loadMockRules() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_ruleKey);
      if (raw == null || raw.isEmpty) return List<SocketMockRule>.from(kDefaultMockRules);
      final list = jsonDecode(raw);
      if (list is! List) return List<SocketMockRule>.from(kDefaultMockRules);
      return list.whereType<Map<String, dynamic>>().map(SocketMockRule.fromJson).toList();
    } catch (_) {
      return List<SocketMockRule>.from(kDefaultMockRules);
    }
  }

  static Future<void> saveMockRules(List<SocketMockRule> list) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_ruleKey, jsonEncode(list.take(50).map((e) => e.toJson()).toList()));
  }
}

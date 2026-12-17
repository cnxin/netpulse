import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/batch3_models.dart';

/// Unified TCP / UDP / WebSocket debugging client built purely on `dart:io`.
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
    required String protocol, // 'tcp' | 'udp' | 'ws'
    required String hostOrUrl,
    int? port,
  }) async {
    await disconnect(silent: true);
    _protocol = protocol;
    try {
      if (protocol == 'tcp') {
        final p = port ?? 80;
        _tcp = await Socket.connect(hostOrUrl.trim(), p, timeout: const Duration(seconds: 6));
        _emitSys('TCP 已连接 → ${hostOrUrl.trim()}:$p');
        _tcp!.listen(
          (data) {
            if (!_controller.isClosed) {
              _controller.add(SocketMessage(direction: 'rx', timestamp: DateTime.now(), bytes: data));
            }
          },
          onError: (Object e) {
            _emitSys('TCP 错误：$e');
            disconnect(silent: true);
          },
          onDone: () {
            _emitSys('TCP 对端已关闭连接');
            _tcp = null;
          },
        );
      } else if (protocol == 'udp') {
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

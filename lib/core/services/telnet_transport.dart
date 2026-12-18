import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/terminal_models.dart';
import 'terminal_transport.dart';

/// Pure-Dart RFC 854 Telnet transport with IAC state machine:
/// ECHO (1), SGA (3), TTYPE (24 -> xterm-256color), NAWS (31), BINARY (0), BRK, NOP, IAC IAC escaping.
class TelnetTransport extends TerminalTransport {
  TelnetTransport._(this._socket, this._cols, this._rows) {
    _socket.listen(
      _onBytes,
      onError: (Object e) {
        if (!_closed) {
          _statusCtrl.add('连接错误：$e');
          close();
        }
      },
      onDone: () => close(),
    );
  }

  static const int iac = 255;
  static const int dont = 254;
  static const int doCmd = 253;
  static const int wont = 252;
  static const int will = 251;
  static const int sb = 250;
  static const int nop = 241;
  static const int brk = 243;
  static const int se = 240;

  static const int optBinary = 0;
  static const int optEcho = 1;
  static const int optSga = 3;
  static const int optTtype = 24;
  static const int optNaws = 31;

  final Socket _socket;
  int _cols;
  int _rows;
  bool _nawsEnabled = false;
  bool _closed = false;

  // IAC parser state: 0=data, 1=iac, 2=cmd(opt), 3=sb, 4=sb_iac
  int _state = 0;
  int _pendingCmd = 0;
  final List<int> _sbBuf = <int>[];

  final _outCtrl = StreamController<Uint8List>.broadcast();
  final _statusCtrl = StreamController<String>.broadcast();
  final _done = Completer<void>();

  @override
  TerminalProtocol get protocol => TerminalProtocol.telnet;

  @override
  TerminalCapabilities get capabilities => const TerminalCapabilities(
        supportsResize: true,
        supportsBreak: true,
        isPlaintext: true,
        supportsKeepAlive: true,
      );

  @override
  Stream<Uint8List> get output => _outCtrl.stream;

  @override
  Stream<String> get statusEvents => _statusCtrl.stream;

  @override
  Future<void> get done => _done.future;

  @override
  bool get isConnected => !_closed;

  static Future<TelnetTransport> connect({
    required String host,
    int port = 23,
    int cols = 100,
    int rows = 30,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final sock = await Socket.connect(host.trim(), port.clamp(1, 65535), timeout: timeout);
    sock.setOption(SocketOption.tcpNoDelay, true);
    return TelnetTransport._(sock, cols, rows);
  }

  void _sendRaw(List<int> bytes) {
    if (_closed) return;
    try {
      _socket.add(bytes);
    } catch (_) {}
  }

  void _sendNaws() {
    final c = _cols.clamp(20, 500);
    final r = _rows.clamp(5, 200);
    final body = <int>[(c >> 8) & 0xFF, c & 0xFF, (r >> 8) & 0xFF, r & 0xFF];
    final escaped = <int>[iac, sb, optNaws];
    for (final b in body) {
      escaped.add(b);
      if (b == iac) escaped.add(iac);
    }
    escaped.addAll([iac, se]);
    _sendRaw(escaped);
  }

  void _handleNegotiation(int cmd, int opt) {
    switch (cmd) {
      case doCmd:
        if (opt == optTtype || opt == optSga || opt == optBinary) {
          _sendRaw([iac, will, opt]);
        } else if (opt == optNaws) {
          _nawsEnabled = true;
          _sendRaw([iac, will, optNaws]);
          _sendNaws();
        } else {
          _sendRaw([iac, wont, opt]);
        }
      case dont:
        if (opt == optNaws) _nawsEnabled = false;
        _sendRaw([iac, wont, opt]);
      case will:
        if (opt == optEcho || opt == optSga || opt == optBinary) {
          _sendRaw([iac, doCmd, opt]);
        } else {
          _sendRaw([iac, dont, opt]);
        }
      case wont:
        _sendRaw([iac, dont, opt]);
    }
  }

  void _handleSubnegotiation(List<int> payload) {
    if (payload.length >= 2 && payload[0] == optTtype && payload[1] == 1) {
      // RFC 1091 SEND -> IS xterm-256color
      _sendRaw([iac, sb, optTtype, 0, ...ascii.encode('xterm-256color'), iac, se]);
    }
  }

  void _onBytes(Uint8List chunk) {
    final plain = <int>[];
    for (final b in chunk) {
      switch (_state) {
        case 0:
          if (b == iac) {
            _state = 1;
          } else {
            plain.add(b);
          }
        case 1:
          if (b == iac) {
            plain.add(iac); // escaped 0xFF data byte
            _state = 0;
          } else if (b == doCmd || b == dont || b == will || b == wont) {
            _pendingCmd = b;
            _state = 2;
          } else if (b == sb) {
            _sbBuf.clear();
            _state = 3;
          } else {
            _state = 0; // ignore NOP/GA/etc.
          }
        case 2:
          _handleNegotiation(_pendingCmd, b);
          _state = 0;
        case 3:
          if (b == iac) {
            _state = 4;
          } else if (_sbBuf.length < 512) {
            _sbBuf.add(b);
          }
        case 4:
          if (b == se) {
            _handleSubnegotiation(List<int>.from(_sbBuf));
            _sbBuf.clear();
            _state = 0;
          } else if (b == iac) {
            if (_sbBuf.length < 512) _sbBuf.add(iac);
            _state = 3;
          } else {
            _sbBuf.clear();
            _state = 0;
          }
      }
    }
    if (plain.isNotEmpty && !_outCtrl.isClosed) {
      _outCtrl.add(Uint8List.fromList(plain));
    }
  }

  @override
  void write(Uint8List data) {
    if (_closed || data.isEmpty) return;
    final hasIac = data.contains(iac);
    if (!hasIac) {
      _sendRaw(data);
      return;
    }
    final escaped = <int>[];
    for (final b in data) {
      escaped.add(b);
      if (b == iac) escaped.add(iac);
    }
    _sendRaw(escaped);
  }

  @override
  void resize(int cols, int rows) {
    _cols = cols;
    _rows = rows;
    if (_nawsEnabled) _sendNaws();
  }

  @override
  Future<void> sendBreak() async => _sendRaw([iac, brk]);

  @override
  Future<void> sendKeepAlive() async => _sendRaw([iac, nop]);

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      _socket.destroy();
    } catch (_) {}
    if (!_outCtrl.isClosed) await _outCtrl.close();
    if (!_statusCtrl.isClosed) await _statusCtrl.close();
    if (!_done.isCompleted) _done.complete();
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/terminal_models.dart';
import 'terminal_transport.dart';

/// Pure RFC 854 + RFC 1143 (Q-Method) Telnet byte-stream processor.
///
/// Tracks per-option local/remote negotiation state so:
/// - `WONT` / `DONT` for already-disabled options NEVER trigger reply ping-pong.
/// - Repeated `WILL` / `DO` for already-enabled options NEVER trigger duplicate replies.
/// - RFC 854 NVT `CR NUL` (`\r\x00`) and stray `NUL` (`0x00`) bytes are cleanly stripped.
/// - `SB ... IAC SE` handles embedded IAC commands safely without leaking trailing bytes.
/// - RFC 1091 `TTYPE` cycles through `xterm-256color -> xterm -> vt100` for legacy switch compatibility.
class TelnetProtocolProcessor {
  TelnetProtocolProcessor({
    required this.sendRaw,
    int cols = 100,
    int rows = 30,
  })  : _cols = cols.clamp(20, 400),
        _rows = rows.clamp(10, 200);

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

  static const List<String> _ttypeCycle = ['xterm-256color', 'xterm', 'vt100'];

  final void Function(List<int> bytes) sendRaw;
  int _cols;
  int _rows;
  bool _nawsEnabled = false;
  int _ttypeIndex = 0;

  // RFC 1143 Q-Method option state: true = enabled (YES), false = declined (NO), null = untouched.
  final Map<int, bool> _localOpt = {};
  final Map<int, bool> _remoteOpt = {};

  // IAC parser state: 0=data, 1=iac, 2=cmd(opt), 3=sb, 4=sb_iac
  int _state = 0;
  int _pendingCmd = 0;
  bool _pendingCr = false;
  final List<int> _sbBuf = <int>[];

  bool get nawsEnabled => _nawsEnabled;

  void sendNaws() {
    final c = _cols.clamp(20, 500);
    final r = _rows.clamp(5, 200);
    final body = <int>[(c >> 8) & 0xFF, c & 0xFF, (r >> 8) & 0xFF, r & 0xFF];
    final escaped = <int>[iac, sb, optNaws];
    for (final b in body) {
      escaped.add(b);
      if (b == iac) escaped.add(iac);
    }
    escaped.addAll([iac, se]);
    sendRaw(escaped);
  }

  void resize(int cols, int rows) {
    _cols = cols;
    _rows = rows;
    if (_nawsEnabled) sendNaws();
  }

  void _handleNegotiation(int cmd, int opt) {
    switch (cmd) {
      case doCmd:
        final supportedLocal = opt == optTtype || opt == optSga || opt == optNaws;
        if (supportedLocal) {
          if (_localOpt[opt] != true) {
            _localOpt[opt] = true;
            sendRaw([iac, will, opt]);
            if (opt == optNaws) {
              _nawsEnabled = true;
              sendNaws();
            }
          }
        } else {
          // Reply WONT only once if not already declined, preventing loop with strict switches.
          if (_localOpt[opt] != false) {
            _localOpt[opt] = false;
            sendRaw([iac, wont, opt]);
          }
        }
      case dont:
        // RFC 1143: ONLY reply WONT when transitioning YES -> NO.
        if (_localOpt[opt] == true) {
          _localOpt[opt] = false;
          if (opt == optNaws) _nawsEnabled = false;
          sendRaw([iac, wont, opt]);
        } else {
          _localOpt[opt] = false;
          if (opt == optNaws) _nawsEnabled = false;
        }
      case will:
        final supportedRemote = opt == optEcho || opt == optSga;
        if (supportedRemote) {
          if (_remoteOpt[opt] != true) {
            _remoteOpt[opt] = true;
            sendRaw([iac, doCmd, opt]);
          }
        } else {
          if (_remoteOpt[opt] != false) {
            _remoteOpt[opt] = false;
            sendRaw([iac, dont, opt]);
          }
        }
      case wont:
        // RFC 1143: ONLY reply DONT when transitioning YES -> NO.
        if (_remoteOpt[opt] == true) {
          _remoteOpt[opt] = false;
          sendRaw([iac, dont, opt]);
        } else {
          _remoteOpt[opt] = false;
        }
    }
  }

  void _handleSubnegotiation(List<int> payload) {
    if (payload.length >= 2 && payload[0] == optTtype && payload[1] == 1) {
      // RFC 1091 SEND -> cycle xterm-256color -> xterm -> vt100 so both modern and legacy switches match.
      final name = _ttypeCycle[_ttypeIndex.clamp(0, _ttypeCycle.length - 1)];
      if (_ttypeIndex < _ttypeCycle.length - 1) _ttypeIndex++;
      sendRaw([iac, sb, optTtype, 0, ...ascii.encode(name), iac, se]);
    }
  }

  Uint8List processIncoming(Uint8List chunk) {
    final plain = <int>[];
    void emitByte(int b) {
      if (_pendingCr) {
        _pendingCr = false;
        // RFC 854 NVT: CR followed by NUL represents bare CR; strip the NUL.
        if (b == 0x00) return;
      }
      if (b == 0x00) return; // Strip stray NVT NUL padding bytes.
      if (b == 0x0D) _pendingCr = true;
      plain.add(b);
    }

    for (final b in chunk) {
      switch (_state) {
        case 0:
          if (b == iac) {
            _state = 1;
          } else {
            emitByte(b);
          }
        case 1:
          if (b == iac) {
            emitByte(iac); // escaped 0xFF data byte
            _state = 0;
          } else if (b == doCmd || b == dont || b == will || b == wont) {
            _pendingCmd = b;
            _state = 2;
          } else if (b == sb) {
            _sbBuf.clear();
            _state = 3;
          } else {
            _state = 0; // ignore 2-byte commands (NOP / GA / AYT / EC / EL / DM / BRK)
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
          } else if (b == doCmd || b == dont || b == will || b == wont) {
            // Embedded negotiation inside broken subnegotiation: finish cleanly instead of leaking bytes.
            _sbBuf.clear();
            _pendingCmd = b;
            _state = 2;
          } else {
            // Ignore embedded 2-byte IAC command inside subnegotiation and stay in SB until IAC SE.
            _state = 3;
          }
      }
    }
    return plain.isEmpty ? Uint8List(0) : Uint8List.fromList(plain);
  }
}

/// Pure-Dart RFC 854 + RFC 1143 Telnet transport with buffered startup stream so initial
/// banners and login prompts arriving before UI subscription are never dropped (v2.9.0).
class TelnetTransport extends TerminalTransport {
  TelnetTransport._(this._socket, int cols, int rows) {
    _processor = TelnetProtocolProcessor(sendRaw: _sendRaw, cols: cols, rows: rows);
    _outCtrl = StreamController<Uint8List>.broadcast(
      onListen: _flushPreListenBuffer,
    );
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

  static const int iac = TelnetProtocolProcessor.iac;
  static const int dont = TelnetProtocolProcessor.dont;
  static const int doCmd = TelnetProtocolProcessor.doCmd;
  static const int wont = TelnetProtocolProcessor.wont;
  static const int will = TelnetProtocolProcessor.will;
  static const int sb = TelnetProtocolProcessor.sb;
  static const int nop = TelnetProtocolProcessor.nop;
  static const int brk = TelnetProtocolProcessor.brk;
  static const int se = TelnetProtocolProcessor.se;

  static const int optBinary = TelnetProtocolProcessor.optBinary;
  static const int optEcho = TelnetProtocolProcessor.optEcho;
  static const int optSga = TelnetProtocolProcessor.optSga;
  static const int optTtype = TelnetProtocolProcessor.optTtype;
  static const int optNaws = TelnetProtocolProcessor.optNaws;

  final Socket _socket;
  late final TelnetProtocolProcessor _processor;
  late final StreamController<Uint8List> _outCtrl;
  final List<Uint8List> _preListenBuffer = <Uint8List>[];
  bool _hasHadListener = false;
  bool _closed = false;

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

  void _flushPreListenBuffer() {
    _hasHadListener = true;
    if (_preListenBuffer.isEmpty || _outCtrl.isClosed) return;
    final pending = List<Uint8List>.from(_preListenBuffer);
    _preListenBuffer.clear();
    for (final chunk in pending) {
      if (!_outCtrl.isClosed) _outCtrl.add(chunk);
    }
  }

  void _onBytes(Uint8List chunk) {
    final plain = _processor.processIncoming(chunk);
    if (plain.isEmpty || _outCtrl.isClosed) return;
    if (!_hasHadListener && !_outCtrl.hasListener) {
      if (_preListenBuffer.length < 128) {
        _preListenBuffer.add(plain);
      }
      return;
    }
    _outCtrl.add(plain);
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
  void resize(int cols, int rows) => _processor.resize(cols, rows);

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
    _preListenBuffer.clear();
    if (!_outCtrl.isClosed) await _outCtrl.close();
    if (!_statusCtrl.isClosed) await _statusCtrl.close();
    if (!_done.isCompleted) _done.complete();
  }
}

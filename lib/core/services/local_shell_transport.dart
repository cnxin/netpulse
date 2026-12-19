import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../models/terminal_models.dart';
import '../utils/platform_info.dart';
import 'terminal_transport.dart';

/// Lightweight desktop local shell transport (v2.6.0, zero extra native plugins).
///
/// - macOS / Linux: uses `/usr/bin/script` to attach a real PTY when available,
///   falling back to direct interactive stdio pipes otherwise.
/// - Windows: uses `powershell.exe -NoLogo -NoExit` or `cmd.exe` via stdio pipes
///   (no embedded ConPTY — full raw-TTY TUIs like vim/top are not supported).
class LocalShellTransport implements TerminalTransport {
  LocalShellTransport._(this._process, {required this.pipeMode}) {
    _stdoutSub = _process.stdout.listen(
      _emitChunk,
      onError: (_) {},
    );
    _stderrSub = _process.stderr.listen(
      _emitChunk,
      onError: (_) {},
    );
    _process.exitCode.then((code) async {
      _connected = false;
      if (!_statusCtrl.isClosed) {
        _statusCtrl.add('本地 Shell 已退出（code=$code）');
      }
      await _cleanup(killProcess: false);
    });
  }

  static const List<String> _posixAllowlist = [
    '/bin/zsh',
    '/bin/bash',
    '/usr/bin/zsh',
    '/usr/bin/bash',
    '/opt/homebrew/bin/zsh',
    '/opt/homebrew/bin/bash',
    '/opt/homebrew/bin/fish',
    '/usr/bin/fish',
    '/bin/sh',
  ];

  static const List<String> _windowsAllowlist = [
    'powershell.exe',
    'cmd.exe',
  ];

  static bool get isSupportedPlatform => PlatformInfo.isDesktop;
  static bool get isPipeModeDefault => PlatformInfo.isWindows;
  static const String unsupportedReason = '本地 Shell 仅支持桌面端（Windows / macOS / Linux）。';

  static bool isAllowedShell(String shell) {
    final clean = shell.trim();
    if (clean.isEmpty) return false;
    if (PlatformInfo.isWindows) {
      return _windowsAllowlist.contains(clean.toLowerCase());
    }
    return _posixAllowlist.contains(clean);
  }

  /// Returns allowlisted shells available on the current desktop OS.
  static List<(String executable, String label)> availableShells() {
    if (!isSupportedPlatform) return const [];
    if (PlatformInfo.isWindows) {
      return const [
        ('powershell.exe', 'PowerShell (管道模式)'),
        ('cmd.exe', 'CMD (管道模式)'),
      ];
    }
    final found = <String>[];
    final envShell = Platform.environment['SHELL']?.trim();
    if (envShell != null && _posixAllowlist.contains(envShell) && File(envShell).existsSync()) {
      found.add(envShell);
    }
    for (final candidate in _posixAllowlist) {
      if (!found.contains(candidate) && File(candidate).existsSync()) {
        found.add(candidate);
      }
    }
    if (found.isEmpty) {
      return const [('/bin/sh', 'sh')];
    }
    return found.map((p) {
      final base = p.split('/').last;
      final isDefault = envShell != null && p == envShell;
      return (p, isDefault ? '$base (默认)' : '$base ($p)');
    }).toList();
  }

  static Future<LocalShellTransport> connect({
    String? shell,
    String? workingDirectory,
    int cols = 80,
    int rows = 24,
  }) async {
    if (!isSupportedPlatform) {
      throw UnsupportedError(unsupportedReason);
    }
    final shells = availableShells();
    final chosen = (shell == null || shell.trim().isEmpty)
        ? shells.first.$1
        : shell.trim();
    if (!isAllowedShell(chosen)) {
      throw ArgumentError.value(chosen, 'shell', '仅允许启动系统白名单内的本地 Shell');
    }

    final env = Map<String, String>.from(Platform.environment);
    env['TERM'] = 'xterm-256color';
    env['COLUMNS'] = '${cols.clamp(40, 400)}';
    env['LINES'] = '${rows.clamp(12, 160)}';
    env.remove('NO_COLOR');

    String? cwd = workingDirectory;
    if (cwd == null || cwd.isEmpty || !Directory(cwd).existsSync()) {
      final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
      if (home != null && home.isNotEmpty && Directory(home).existsSync()) {
        cwd = home;
      } else {
        cwd = null;
      }
    }

    Process process;
    bool pipeMode;
    if (PlatformInfo.isWindows) {
      final lower = chosen.toLowerCase();
      final args = lower == 'powershell.exe' ? const ['-NoLogo', '-NoExit'] : const <String>[];
      process = await Process.start(chosen, args, workingDirectory: cwd, environment: env);
      pipeMode = true;
    } else if (PlatformInfo.isMacOS && File('/usr/bin/script').existsSync()) {
      process = await Process.start(
        '/usr/bin/script',
        ['-q', '/dev/null', chosen, '-i'],
        workingDirectory: cwd,
        environment: env,
      );
      pipeMode = false;
    } else if (PlatformInfo.isLinux && File('/usr/bin/script').existsSync()) {
      // Safe: `chosen` is strictly validated against `_posixAllowlist` (no spaces or quotes).
      process = await Process.start(
        '/usr/bin/script',
        ['-qfc', '$chosen -i', '/dev/null'],
        workingDirectory: cwd,
        environment: env,
      );
      pipeMode = false;
    } else {
      process = await Process.start(chosen, const ['-i'], workingDirectory: cwd, environment: env);
      pipeMode = true;
    }

    return LocalShellTransport._(process, pipeMode: pipeMode);
  }

  final Process _process;
  final bool pipeMode;
  final StreamController<Uint8List> _outCtrl = StreamController<Uint8List>.broadcast();
  final StreamController<String> _statusCtrl = StreamController<String>.broadcast();
  final Completer<void> _done = Completer<void>();
  StreamSubscription<List<int>>? _stdoutSub;
  StreamSubscription<List<int>>? _stderrSub;
  bool _connected = true;
  bool _closed = false;
  int _lastOutByte = 0;

  void _emitChunk(List<int> raw) {
    if (_outCtrl.isClosed || raw.isEmpty) return;
    if (!pipeMode) {
      _outCtrl.add(raw is Uint8List ? raw : Uint8List.fromList(raw));
      return;
    }
    // In pipe mode, normalize bare LF to CRLF so xterm returns to column 0.
    final normalized = <int>[];
    for (final b in raw) {
      if (b == 0x0A && _lastOutByte != 0x0D) {
        normalized.add(0x0D);
      }
      normalized.add(b);
      _lastOutByte = b;
    }
    _outCtrl.add(Uint8List.fromList(normalized));
  }

  @override
  TerminalProtocol get protocol => TerminalProtocol.local;

  @override
  TerminalCapabilities get capabilities => TerminalCapabilities(
        supportsResize: !pipeMode,
      );

  @override
  Stream<Uint8List> get output => _outCtrl.stream;

  @override
  Stream<String> get statusEvents => _statusCtrl.stream;

  @override
  Future<void> get done => _done.future;

  @override
  bool get isConnected => _connected && !_closed;

  @override
  void write(Uint8List data) {
    if (!isConnected || data.isEmpty) return;
    try {
      if (pipeMode) {
        final out = <int>[];
        for (var i = 0; i < data.length; i++) {
          final b = data[i];
          if (b == 0x0D) {
            out.add(0x0D);
            if (i + 1 >= data.length || data[i + 1] != 0x0A) {
              out.add(0x0A);
            }
          } else {
            out.add(b);
          }
        }
        _process.stdin.add(out);
      } else {
        _process.stdin.add(data);
      }
    } catch (_) {}
  }

  @override
  void resize(int cols, int rows) {
    // `/usr/bin/script` inherits initial COLUMNS/LINES without a direct ioctl handle.
  }

  @override
  Future<void> sendBreak() async {
    if (!isConnected) return;
    write(Uint8List.fromList(const [0x03]));
  }

  @override
  Future<void> setDtrRts({bool? dtr, bool? rts}) async {}

  @override
  Future<void> sendKeepAlive() async {}

  Future<void> _cleanup({required bool killProcess}) async {
    if (_closed) return;
    _closed = true;
    _connected = false;
    await _stdoutSub?.cancel();
    await _stderrSub?.cancel();
    _stdoutSub = null;
    _stderrSub = null;
    try {
      await _process.stdin.close();
    } catch (_) {}
    if (killProcess) {
      try {
        _process.kill();
      } catch (_) {}
    }
    if (!_outCtrl.isClosed) await _outCtrl.close();
    if (!_statusCtrl.isClosed) await _statusCtrl.close();
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<void> close() => _cleanup(killProcess: true);
}

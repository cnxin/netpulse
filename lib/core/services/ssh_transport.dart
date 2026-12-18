import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dartssh2/dartssh2.dart';

import '../models/terminal_models.dart';
import 'terminal_transport.dart';

typedef SshHostVerifyCallback = Future<bool> Function({
  required String hostKeyId,
  required String keyType,
  required String sha256Fingerprint,
});

/// SSH2 transport powered by `dartssh2 4.5.0` with TOFU SHA-256 host key verification.
class SshTransport extends TerminalTransport {
  SshTransport._(this.client, this.session) {
    session.stdout.listen(
      (b) {
        if (!_outCtrl.isClosed) _outCtrl.add(b);
      },
      onError: (_) {},
    );
    session.stderr.listen(
      (b) {
        if (!_outCtrl.isClosed) _outCtrl.add(b);
      },
      onError: (_) {},
    );
    unawaited(Future.any([session.done, client.done]).whenComplete(() => close()));
  }

  final SSHClient client;
  final SSHSession session;
  final _outCtrl = StreamController<Uint8List>.broadcast();
  final _statusCtrl = StreamController<String>.broadcast();
  final _done = Completer<void>();
  bool _closed = false;

  @override
  TerminalProtocol get protocol => TerminalProtocol.ssh;

  @override
  TerminalCapabilities get capabilities => const TerminalCapabilities(
        supportsResize: true,
        supportsBreak: false,
        supportsSftp: true,
        supportsLinuxMonitor: true,
        isPlaintext: false,
        supportsKeepAlive: true,
      );

  @override
  Stream<Uint8List> get output => _outCtrl.stream;

  @override
  Stream<String> get statusEvents => _statusCtrl.stream;

  @override
  Future<void> get done => _done.future;

  @override
  bool get isConnected => !_closed && !client.isClosed;

  static String formatSha256Fingerprint(Uint8List hostKeyBlob) {
    final digest = sha256.convert(hostKeyBlob).bytes;
    return 'SHA256:${base64.encode(digest).replaceAll('=', '')}';
  }

  static Future<SshTransport> connect({
    required String host,
    int port = 22,
    required String username,
    required TerminalSecret secret,
    required String authType, // 'password' | 'key'
    required SshHostVerifyCallback onVerifyHostKey,
    int cols = 100,
    int rows = 30,
    int keepAliveSec = 15,
    Duration timeout = const Duration(seconds: 12),
    Future<List<String>?> Function(SSHUserInfoRequest req)? onUserInfoRequest,
  }) async {
    final cleanHost = host.trim();
    final safePort = port.clamp(1, 65535);
    final hostKeyId = '$cleanHost:$safePort';

    List<SSHKeyPair>? identities;
    if (authType == 'key') {
      if (secret.privateKeyPem.trim().isEmpty) {
        throw const FormatException('请粘贴或导入 OpenSSH 私钥（PEM）');
      }
      try {
        identities = SSHKeyPair.fromPem(
          secret.privateKeyPem.trim(),
          secret.passphrase.isEmpty ? null : secret.passphrase,
        );
      } catch (e) {
        throw FormatException('解析私钥失败（请检查 PEM 格式或私钥口令）：$e');
      }
    }

    SSHSocket socket;
    try {
      socket = await SSHSocket.connect(cleanHost, safePort, timeout: timeout);
    } catch (e) {
      throw StateError('无法连接 SSH $hostKeyId：$e');
    }

    final client = SSHClient(
      socket,
      username: username.trim().isEmpty ? 'root' : username.trim(),
      identities: identities,
      onPasswordRequest: authType == 'password' ? () => secret.password : null,
      onUserInfoRequest: onUserInfoRequest ??
          (authType == 'password'
              ? (req) => req.prompts.map((_) => secret.password).toList()
              : null),
      onVerifyHostKeyBlob: (type, _, hostKeyBlob) {
        final fp = formatSha256Fingerprint(hostKeyBlob);
        return onVerifyHostKey(hostKeyId: hostKeyId, keyType: type, sha256Fingerprint: fp);
      },
      keepAliveInterval: keepAliveSec > 0 ? Duration(seconds: keepAliveSec) : null,
      handshakeTimeout: timeout,
      authTimeout: timeout,
    );

    try {
      await client.authenticated;
      final session = await client.shell(
        pty: SSHPtyConfig(
          type: 'xterm-256color',
          width: cols.clamp(20, 500),
          height: rows.clamp(5, 200),
        ),
      );
      return SshTransport._(client, session);
    } catch (e) {
      await client.close();
      final msg = '$e';
      if (msg.contains('kex') || msg.contains('algorithm') || msg.contains('negotiate') || msg.contains('cipher')) {
        throw StateError('SSH 算法协商失败（$msg）。提示：极老旧交换机若仅支持 diffie-hellman-group1-sha1 等淘汰算法，可在内网/带外改用 Telnet 或 Serial 串口。');
      }
      rethrow;
    }
  }

  @override
  void write(Uint8List data) {
    if (_closed || data.isEmpty) return;
    try {
      session.write(data);
    } catch (_) {}
  }

  @override
  void resize(int cols, int rows) {
    if (_closed) return;
    try {
      session.resizeTerminal(cols.clamp(20, 500), rows.clamp(5, 200));
    } catch (_) {}
  }

  @override
  Future<void> sendKeepAlive() async {
    if (_closed || client.isClosed) return;
    try {
      await client.ping().timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      session.close();
    } catch (_) {}
    try {
      await client.close();
    } catch (_) {}
    if (!_outCtrl.isClosed) await _outCtrl.close();
    if (!_statusCtrl.isClosed) await _statusCtrl.close();
    if (!_done.isCompleted) _done.complete();
  }
}

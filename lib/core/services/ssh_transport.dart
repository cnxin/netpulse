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

/// Single ProxyJump bastion hop specification (ephemeral credentials stay in memory).
class SshHopConfig {
  const SshHopConfig({
    required this.host,
    this.port = 22,
    required this.username,
    required this.authType, // 'password' | 'key'
    required this.secret,
    this.label = '',
  });

  final String host;
  final int port;
  final String username;
  final String authType;
  final TerminalSecret secret;
  final String label;
}

/// SSH2 transport powered by `dartssh2 4.5.0` with TOFU SHA-256 host key verification,
/// optional 1-2 hop in-memory ProxyJump (`direct-tcpip`), and `-L` / `-R` port forwarding.
class SshTransport extends TerminalTransport {
  SshTransport._(this.client, this.session, this._jumpClients) {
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
  final List<SSHClient> _jumpClients;
  final _outCtrl = StreamController<Uint8List>.broadcast();
  final _statusCtrl = StreamController<String>.broadcast();
  final _done = Completer<void>();
  final Map<String, ({SshTunnelSpec spec, SSHPortForward handle})> _tunnels = {};
  int _tunnelSeq = 1;
  bool _closed = false;

  int get jumpHopCount => _jumpClients.length;
  List<SshTunnelSpec> get tunnels => _tunnels.values.map((e) => e.spec).toList(growable: false);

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

  static List<SSHKeyPair>? _parseIdentities(String authType, TerminalSecret secret) {
    if (authType != 'key') return null;
    if (secret.privateKeyPem.trim().isEmpty) {
      throw const FormatException('请粘贴或导入 OpenSSH 私钥（PEM）');
    }
    try {
      return SSHKeyPair.fromPem(
        secret.privateKeyPem.trim(),
        secret.passphrase.isEmpty ? null : secret.passphrase,
      );
    } catch (e) {
      throw FormatException('解析私钥失败（请检查 PEM 格式或私钥口令）：$e');
    }
  }

  static Future<SSHClient> _dialAndAuth({
    required String host,
    required int port,
    required String username,
    required String authType,
    required TerminalSecret secret,
    required SshHostVerifyCallback onVerifyHostKey,
    required Duration timeout,
    required int keepAliveSec,
    SSHClient? viaClient,
    Future<List<String>?> Function(SSHUserInfoRequest req)? onUserInfoRequest,
  }) async {
    final cleanHost = host.trim();
    final safePort = port.clamp(1, 65535);
    final hostKeyId = '$cleanHost:$safePort';
    final identities = _parseIdentities(authType, secret);

    SSHSocket socket;
    try {
      if (viaClient != null) {
        socket = await viaClient.forwardLocal(cleanHost, safePort).timeout(timeout);
      } else {
        socket = await SSHSocket.connect(cleanHost, safePort, timeout: timeout);
      }
    } catch (e) {
      throw StateError(viaClient != null ? '经跳板机转发至 $hostKeyId 失败：$e' : '无法连接 SSH $hostKeyId：$e');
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
      return client;
    } catch (e) {
      await client.close();
      final msg = '$e';
      if (msg.contains('kex') || msg.contains('algorithm') || msg.contains('negotiate') || msg.contains('cipher')) {
        throw StateError('SSH 算法协商失败（$msg）。提示：极老旧交换机若仅支持 diffie-hellman-group1-sha1 等淘汰算法，可在内网/带外改用 Telnet 或 Serial 串口。');
      }
      rethrow;
    }
  }

  static Future<SshTransport> connect({
    required String host,
    int port = 22,
    required String username,
    required TerminalSecret secret,
    required String authType, // 'password' | 'key'
    required SshHostVerifyCallback onVerifyHostKey,
    List<SshHopConfig> jumpChain = const [],
    int cols = 100,
    int rows = 30,
    int keepAliveSec = 15,
    Duration timeout = const Duration(seconds: 12),
    Future<List<String>?> Function(SSHUserInfoRequest req)? onUserInfoRequest,
    void Function(String step)? onProgress,
  }) async {
    final jumpClients = <SSHClient>[];
    try {
      for (final hop in jumpChain.take(2)) {
        final hopLabel = hop.label.isNotEmpty ? hop.label : '${hop.host}:${hop.port}';
        onProgress?.call('正在连接跳板机 $hopLabel…');
        final jc = await _dialAndAuth(
          host: hop.host,
          port: hop.port,
          username: hop.username,
          authType: hop.authType,
          secret: hop.secret,
          onVerifyHostKey: onVerifyHostKey,
          timeout: timeout,
          keepAliveSec: keepAliveSec,
          viaClient: jumpClients.isEmpty ? null : jumpClients.last,
        );
        jumpClients.add(jc);
      }

      if (jumpClients.isNotEmpty) {
        onProgress?.call('正在经 ${jumpClients.length} 跳隧道连接目标 ${host.trim()}:${port.clamp(1, 65535)}…');
      }
      final client = await _dialAndAuth(
        host: host,
        port: port,
        username: username,
        authType: authType,
        secret: secret,
        onVerifyHostKey: onVerifyHostKey,
        timeout: timeout,
        keepAliveSec: keepAliveSec,
        viaClient: jumpClients.isEmpty ? null : jumpClients.last,
        onUserInfoRequest: onUserInfoRequest,
      );

      try {
        final session = await client.shell(
          pty: SSHPtyConfig(
            type: 'xterm-256color',
            width: cols.clamp(20, 500),
            height: rows.clamp(5, 200),
          ),
        );
        return SshTransport._(client, session, jumpClients);
      } catch (_) {
        await client.close();
        rethrow;
      }
    } catch (_) {
      for (final jc in jumpClients.reversed) {
        try {
          await jc.close();
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// Starts a local port forward (`-L`). Defaults to binding strictly on `127.0.0.1`.
  Future<SshTunnelSpec> startLocalForward({
    String bindHost = '127.0.0.1',
    required int bindPort,
    required String targetHost,
    required int targetPort,
    void Function(String err)? onError,
  }) async {
    if (!isConnected) throw StateError('SSH 未连接');
    final safeBindHost = bindHost.trim().isEmpty ? '127.0.0.1' : bindHost.trim();
    final safeTargetHost = targetHost.trim();
    if (safeTargetHost.isEmpty) throw const FormatException('目标主机不能为空');
    final handle = await client.forwardLocalPort(
      safeTargetHost,
      targetPort.clamp(1, 65535),
      bindHost: safeBindHost,
      bindPort: bindPort <= 0 ? null : bindPort.clamp(1, 65535),
      onConnectionError: (Object e, StackTrace _) => onError?.call('$e'),
    );
    final id = 'tun_${_tunnelSeq++}';
    final spec = SshTunnelSpec(
      id: id,
      direction: 'local',
      bindHost: handle.host.isEmpty ? safeBindHost : handle.host,
      bindPort: handle.port,
      targetHost: safeTargetHost,
      targetPort: targetPort.clamp(1, 65535),
    );
    _tunnels[id] = (spec: spec, handle: handle);
    unawaited(handle.done.whenComplete(() => _tunnels.remove(id)));
    return spec;
  }

  /// Starts a remote port forward (`-R`).
  Future<SshTunnelSpec> startRemoteForward({
    String bindHost = '127.0.0.1',
    required int bindPort,
    required String targetHost,
    required int targetPort,
    void Function(String err)? onError,
  }) async {
    if (!isConnected) throw StateError('SSH 未连接');
    final safeBindHost = bindHost.trim().isEmpty ? '127.0.0.1' : bindHost.trim();
    final safeTargetHost = targetHost.trim().isEmpty ? '127.0.0.1' : targetHost.trim();
    final handle = await client.forwardRemotePort(
      safeTargetHost,
      targetPort.clamp(1, 65535),
      bindHost: safeBindHost,
      bindPort: bindPort <= 0 ? null : bindPort.clamp(1, 65535),
      onConnectionError: (Object e, StackTrace _) => onError?.call('$e'),
    );
    final id = 'tun_${_tunnelSeq++}';
    final spec = SshTunnelSpec(
      id: id,
      direction: 'remote',
      bindHost: handle.host.isEmpty ? safeBindHost : handle.host,
      bindPort: handle.port,
      targetHost: safeTargetHost,
      targetPort: targetPort.clamp(1, 65535),
    );
    _tunnels[id] = (spec: spec, handle: handle);
    unawaited(handle.done.whenComplete(() => _tunnels.remove(id)));
    return spec;
  }

  Future<void> stopForward(String id) async {
    final removed = _tunnels.remove(id);
    if (removed != null) {
      try {
        await removed.handle.close();
      } catch (_) {}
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
    final activeTunnels = _tunnels.values.toList();
    _tunnels.clear();
    for (final t in activeTunnels) {
      try {
        await t.handle.close();
      } catch (_) {}
    }
    try {
      session.close();
    } catch (_) {}
    try {
      await client.close();
    } catch (_) {}
    for (final jc in _jumpClients.reversed) {
      try {
        await jc.close();
      } catch (_) {}
    }
    _jumpClients.clear();
    if (!_outCtrl.isClosed) await _outCtrl.close();
    if (!_statusCtrl.isClosed) await _statusCtrl.close();
    if (!_done.isCompleted) _done.complete();
  }
}

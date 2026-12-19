import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';

import '../models/terminal_models.dart';
import '../utils/platform_info.dart';

/// Pure-Dart temporary field HTTP + TFTP (RFC 1350 + RFC 2347/2348 `blksize`) file server
/// for switch firmware upgrades and config backups, with strict root-path confinement and
/// a 30-minute automatic shutdown guard.
class FileServerService extends ChangeNotifier {
  static const int _maxLogs = 200;
  static const int _maxTftpSessions = 16;
  static const int _maxUploadBytes = 2 * 1024 * 1024 * 1024; // 2 GiB
  static const Duration autoStopDuration = Duration(minutes: 30);

  String rootDir = '';
  String bindIp = '127.0.0.1';
  int httpPort = 8080;
  int tftpPort = PlatformInfo.isWindows ? 69 : 6969;
  bool allowUpload = false;

  HttpServer? _httpServer;
  RawDatagramSocket? _tftpSocket;
  final Set<_TftpSession> _tftpSessions = {};
  Timer? _autoStopTimer;
  DateTime? _autoStopAt;
  final List<FileTransferLog> _logs = [];
  String? lastError;

  bool get httpRunning => _httpServer != null;
  bool get tftpRunning => _tftpSocket != null;
  bool get isRunning => httpRunning || tftpRunning;
  DateTime? get autoStopAt => _autoStopAt;
  int get activeTftpSessions => _tftpSessions.length;
  List<FileTransferLog> get logs => List.unmodifiable(_logs);

  static bool get supportsHttp => PlatformInfo.isDesktop || PlatformInfo.isAndroid;
  static bool get supportsTftp => PlatformInfo.isDesktop;

  Duration? get remaining {
    final at = _autoStopAt;
    if (at == null || !isRunning) return null;
    final diff = at.difference(DateTime.now());
    return diff.isNegative ? Duration.zero : diff;
  }

  /// Resolves [requestPath] strictly inside [rootDir], blocking traversal (`..`),
  /// NUL bytes, absolute escapes, and symbolic links pointing outside [rootDir].
  @visibleForTesting
  static String? resolveSafePath(String rootDir, String requestPath, {bool mustExist = false}) {
    if (rootDir.trim().isEmpty) return null;
    final rootEntity = Directory(rootDir);
    if (!rootEntity.existsSync()) return null;
    String canonicalRoot;
    try {
      canonicalRoot = rootEntity.resolveSymbolicLinksSync();
    } catch (_) {
      return null;
    }
    final sep = Platform.pathSeparator;
    final rootPrefix = canonicalRoot.endsWith(sep) ? canonicalRoot : '$canonicalRoot$sep';

    String decoded;
    try {
      decoded = Uri.decodeComponent(requestPath);
    } catch (_) {
      return null;
    }
    if (decoded.contains('\x00')) return null;
    final normalized = decoded.replaceAll(r'\', '/');
    final parts = <String>[];
    for (final seg in normalized.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') return null;
      parts.add(seg);
    }
    if (parts.isEmpty) return canonicalRoot;

    final candidate = '$rootPrefix${parts.join(sep)}';
    final fileType = FileSystemEntity.typeSync(candidate, followLinks: false);
    if (fileType != FileSystemEntityType.notFound) {
      if (fileType == FileSystemEntityType.link) {
        try {
          final target = File(candidate).resolveSymbolicLinksSync();
          if (target != canonicalRoot && !target.startsWith(rootPrefix)) return null;
          return target;
        } catch (_) {
          return null;
        }
      }
      try {
        final resolved = fileType == FileSystemEntityType.directory
            ? Directory(candidate).resolveSymbolicLinksSync()
            : File(candidate).resolveSymbolicLinksSync();
        if (resolved != canonicalRoot && !resolved.startsWith(rootPrefix)) return null;
        return resolved;
      } catch (_) {
        return null;
      }
    }
    if (mustExist) return null;

    // For new uploads, verify the parent directory exists and resolves inside canonicalRoot.
    final parent = Directory(File(candidate).parent.path);
    if (!parent.existsSync()) return null;
    try {
      final resolvedParent = parent.resolveSymbolicLinksSync();
      if (resolvedParent != canonicalRoot && !resolvedParent.startsWith(rootPrefix)) return null;
      return resolvedParent.endsWith(sep) ? '$resolvedParent${parts.last}' : '$resolvedParent$sep${parts.last}';
    } catch (_) {
      return null;
    }
  }

  static List<({String vendor, String label, String command})> buildCopyCommands({
    required String ip,
    required int tftpPort,
    required int httpPort,
    String fileName = 'firmware.bin',
  }) {
    final host = (ip.isEmpty || ip == '0.0.0.0') ? '<本机IP>' : ip;
    final tftpNote = tftpPort == 69 ? '' : '  # 提示：多数交换机仅连 UDP 69，当前端口 $tftpPort';
    return [
      (vendor: 'Cisco IOS', label: 'TFTP 下载', command: 'copy tftp://$host/$fileName flash:$fileName$tftpNote'),
      (vendor: 'Cisco IOS', label: 'TFTP 备份配置', command: 'copy running-config tftp://$host/switch-backup.cfg$tftpNote'),
      (vendor: 'Cisco IOS', label: 'HTTP 下载', command: 'copy http://$host:$httpPort/$fileName flash:$fileName'),
      (vendor: 'Huawei VRP', label: 'TFTP 下载', command: 'tftp $host get $fileName$tftpNote'),
      (vendor: 'Huawei VRP', label: 'TFTP 备份配置', command: 'tftp $host put vrpcfg.zip$tftpNote'),
      (vendor: 'H3C Comware', label: 'TFTP 下载', command: 'tftp $host get $fileName$tftpNote'),
      (vendor: 'Linux / OpenWrt', label: 'HTTP 下载', command: 'curl -O http://$host:$httpPort/$fileName'),
      (vendor: 'Linux / OpenWrt', label: 'HTTP 上传', command: 'curl -T backup.cfg http://$host:$httpPort/backup.cfg'),
      (vendor: 'Linux', label: 'TFTP 下载', command: 'tftp $host $tftpPort -m binary -c get $fileName'),
    ];
  }

  void _log(String protocol, String clientIp, String method, String path, String status, int bytes) {
    _logs.insert(
      0,
      FileTransferLog(
        timestamp: DateTime.now(),
        protocol: protocol,
        clientIp: clientIp,
        method: method,
        path: path,
        status: status,
        bytes: bytes,
      ),
    );
    if (_logs.length > _maxLogs) _logs.removeLast();
    notifyListeners();
  }

  void clearLogs() {
    _logs.clear();
    notifyListeners();
  }

  void _scheduleAutoStop({Duration? duration}) {
    _autoStopTimer?.cancel();
    final d = duration ?? autoStopDuration;
    _autoStopAt = DateTime.now().add(d);
    _autoStopTimer = Timer(d, () => unawaited(stopAll(reason: '已达 30 分钟自动关闭时限')));
  }

  void extendAutoStop() {
    if (!isRunning) return;
    _scheduleAutoStop();
    notifyListeners();
  }

  void _clearAutoStopIfIdle() {
    if (!isRunning) {
      _autoStopTimer?.cancel();
      _autoStopTimer = null;
      _autoStopAt = null;
    }
  }

  void _validateRoot() {
    if (rootDir.trim().isEmpty || !Directory(rootDir).existsSync()) {
      throw const FormatException('请先选择有效的共享根目录');
    }
  }

  Future<void> startHttp({String? dir, String? host, int? port, Duration? autoStop}) async {
    if (dir != null) rootDir = dir;
    if (host != null) bindIp = host;
    if (port != null) httpPort = port;
    _validateRoot();
    await stopHttp();
    lastError = null;
    final safePort = httpPort.clamp(0, 65535);
    try {
      final addr = bindIp.trim().isEmpty ? InternetAddress.anyIPv4 : InternetAddress(bindIp.trim());
      final srv = await HttpServer.bind(addr, safePort, shared: false);
      _httpServer = srv;
      httpPort = srv.port;
      srv.listen((req) => unawaited(_handleHttp(req)), onError: (_) {});
      if (_autoStopTimer == null || autoStop != null) {
        _scheduleAutoStop(duration: autoStop);
      }
      _log('HTTP', bindIp, 'START', rootDir, '监听 :$httpPort', 0);
    } on SocketException catch (e) {
      lastError = safePort > 0 && safePort < 1024
          ? 'HTTP 绑定端口 $safePort 失败（非 root 请使用 ≥ 1024 端口，如 8080）：${e.message}'
          : 'HTTP 启动失败：${e.message}';
      notifyListeners();
      rethrow;
    }
  }

  Future<void> stopHttp() async {
    final srv = _httpServer;
    _httpServer = null;
    if (srv != null) {
      try {
        await srv.close(force: true);
      } catch (_) {}
      _log('HTTP', bindIp, 'STOP', '', '已停止', 0);
    }
    _clearAutoStopIfIdle();
    notifyListeners();
  }

  static String _htmlEscape(String s) => const HtmlEscape().convert(s);

  Future<void> _handleHttp(HttpRequest req) async {
    final clientIp = req.connectionInfo?.remoteAddress.address ?? '?';
    final rawPath = req.uri.path;
    final res = req.response;
    res.headers.set('X-Content-Type-Options', 'nosniff');
    try {
      if (req.method == 'GET' || req.method == 'HEAD') {
        final resolved = resolveSafePath(rootDir, rawPath, mustExist: true);
        if (resolved == null) {
          res.statusCode = HttpStatus.notFound;
          res.write('404 Not Found');
          await res.close();
          _log('HTTP', clientIp, req.method, rawPath, '404', 0);
          return;
        }
        final type = FileSystemEntity.typeSync(resolved);
        if (type == FileSystemEntityType.directory) {
          final entries = Directory(resolved).listSync(followLinks: false);
          entries.sort((a, b) {
            final ad = a is Directory;
            final bd = b is Directory;
            if (ad != bd) return ad ? -1 : 1;
            return a.path.toLowerCase().compareTo(b.path.toLowerCase());
          });
          final sep = Platform.pathSeparator;
          final baseHref = rawPath.endsWith('/') ? rawPath : '$rawPath/';
          final buf = StringBuffer()
            ..writeln('<!doctype html><html><head><meta charset="utf-8"><title>NetPulse ${_htmlEscape(rawPath)}</title>')
            ..writeln('<style>body{font-family:system-ui,sans-serif;max-width:860px;margin:24px auto;padding:0 16px}a{text-decoration:none}li{padding:4px 0;font-family:monospace}</style></head><body>')
            ..writeln('<h3>NetPulse 临时文件服务 · ${_htmlEscape(rawPath)}</h3><ul>');
          if (rawPath != '/') buf.writeln('<li><a href="../">../</a></li>');
          for (final e in entries) {
            final name = e.path.split(sep).last;
            final isDir = e is Directory;
            final href = '$baseHref${Uri.encodeComponent(name)}${isDir ? '/' : ''}';
            final sizeStr = isDir ? '[DIR]' : '${(e as File).lengthSync()} B';
            buf.writeln('<li><a href="$href">${_htmlEscape(name)}${isDir ? '/' : ''}</a> — $sizeStr</li>');
          }
          buf.writeln('</ul>');
          if (allowUpload) {
            buf.writeln('<p>上传示例：<code>curl -T local.cfg http://${_htmlEscape(req.headers.host ?? '')}:${req.headers.port}/local.cfg</code></p>');
          }
          buf.writeln('</body></html>');
          final body = utf8.encode(buf.toString());
          res.headers.contentType = ContentType.html;
          res.headers.contentLength = body.length;
          if (req.method == 'GET') res.add(body);
          await res.close();
          _log('HTTP', clientIp, req.method, rawPath, '200 (dir)', body.length);
          return;
        }
        final file = File(resolved);
        final len = await file.length();
        res.headers.contentType = ContentType.binary;
        res.headers.contentLength = len;
        if (req.method == 'GET') {
          await res.addStream(file.openRead());
        }
        await res.close();
        _log('HTTP', clientIp, req.method, rawPath, '200', len);
        return;
      }

      if (req.method == 'PUT' || req.method == 'POST') {
        if (!allowUpload) {
          res.statusCode = HttpStatus.forbidden;
          res.write('403 Upload disabled');
          await res.close();
          _log('HTTP', clientIp, req.method, rawPath, '403', 0);
          return;
        }
        final target = resolveSafePath(rootDir, rawPath, mustExist: false);
        if (target == null || target == Directory(rootDir).resolveSymbolicLinksSync()) {
          res.statusCode = HttpStatus.badRequest;
          res.write('400 Invalid target path');
          await res.close();
          _log('HTTP', clientIp, req.method, rawPath, '400', 0);
          return;
        }
        final file = File(target);
        final sink = file.openWrite();
        var written = 0;
        var tooBig = false;
        try {
          await for (final chunk in req) {
            written += chunk.length;
            if (written > _maxUploadBytes) {
              tooBig = true;
              break;
            }
            sink.add(chunk);
          }
          if (!tooBig) await sink.flush();
        } finally {
          await sink.close();
          if (tooBig && await file.exists()) await file.delete();
        }
        if (tooBig) {
          res.statusCode = HttpStatus.requestEntityTooLarge;
          res.write('413 Payload Too Large');
          await res.close();
          _log('HTTP', clientIp, req.method, rawPath, '413', written);
          return;
        }
        res.statusCode = HttpStatus.created;
        res.write('OK ($written bytes)');
        await res.close();
        _log('HTTP', clientIp, req.method, rawPath, '201', written);
        return;
      }

      res.statusCode = HttpStatus.methodNotAllowed;
      await res.close();
    } catch (e) {
      try {
        res.statusCode = HttpStatus.internalServerError;
        res.write('500 Error');
        await res.close();
      } catch (_) {}
      _log('HTTP', clientIp, req.method, rawPath, '500 ($e)', 0);
    }
  }

  Future<void> startTftp({String? dir, String? host, int? port, Duration? autoStop}) async {
    if (dir != null) rootDir = dir;
    if (host != null) bindIp = host;
    if (port != null) tftpPort = port;
    _validateRoot();
    await stopTftp();
    lastError = null;
    final safePort = tftpPort.clamp(0, 65535);
    try {
      final addr = bindIp.trim().isEmpty ? InternetAddress.anyIPv4 : InternetAddress(bindIp.trim());
      final sock = await RawDatagramSocket.bind(addr, safePort, reuseAddress: true);
      _tftpSocket = sock;
      tftpPort = sock.port;
      sock.listen((ev) {
        if (ev != RawSocketEvent.read) return;
        final dg = sock.receive();
        if (dg == null || dg.data.length < 4) return;
        unawaited(_handleTftpRequest(dg));
      }, onError: (_) {});
      if (_autoStopTimer == null || autoStop != null) {
        _scheduleAutoStop(duration: autoStop);
      }
      _log('TFTP', bindIp, 'START', rootDir, '监听 UDP :$tftpPort', 0);
    } on SocketException catch (e) {
      lastError = safePort > 0 && safePort < 1024
          ? '非 root 权限无法绑定 UDP $safePort 端口，建议改用 6969（或以管理员权限运行）：${e.message}'
          : 'TFTP 启动失败：${e.message}';
      notifyListeners();
      rethrow;
    }
  }

  Future<void> stopTftp() async {
    for (final s in _tftpSessions.toList()) {
      s.close();
    }
    _tftpSessions.clear();
    final sock = _tftpSocket;
    _tftpSocket = null;
    if (sock != null) {
      sock.close();
      _log('TFTP', bindIp, 'STOP', '', '已停止', 0);
    }
    _clearAutoStopIfIdle();
    notifyListeners();
  }

  Future<void> stopAll({String? reason}) async {
    if (reason != null && isRunning) {
      _log('HTTP', bindIp, 'AUTO', '', reason, 0);
    }
    await stopHttp();
    await stopTftp();
  }

  @override
  void dispose() {
    _autoStopTimer?.cancel();
    for (final s in _tftpSessions.toList()) {
      s.close();
    }
    _tftpSessions.clear();
    _tftpSocket?.close();
    _tftpSocket = null;
    unawaited(_httpServer?.close(force: true));
    _httpServer = null;
    super.dispose();
  }

  static List<String> _parseNullStrings(Uint8List data, int offset) {
    final out = <String>[];
    var start = offset;
    for (var i = offset; i < data.length; i++) {
      if (data[i] == 0) {
        out.add(latin1.decode(Uint8List.sublistView(data, start, i)));
        start = i + 1;
      }
    }
    return out;
  }

  static Uint8List buildTftpError(int code, String message) {
    final msgBytes = ascii.encode(message);
    final pkt = Uint8List(4 + msgBytes.length + 1);
    pkt[0] = 0;
    pkt[1] = 5; // ERROR
    pkt[2] = (code >> 8) & 0xFF;
    pkt[3] = code & 0xFF;
    pkt.setRange(4, 4 + msgBytes.length, msgBytes);
    pkt[4 + msgBytes.length] = 0;
    return pkt;
  }

  Future<void> _handleTftpRequest(Datagram dg) async {
    final data = dg.data;
    final opcode = (data[0] << 8) | data[1];
    final clientIp = dg.address.address;
    if (opcode != 1 && opcode != 2) return;
    final fields = _parseNullStrings(data, 2);
    if (fields.length < 2) return;
    final fileName = fields[0];
    final mode = fields[1].toLowerCase();
    final isWrite = opcode == 2;

    final opts = <String, String>{};
    for (var i = 2; i + 1 < fields.length; i += 2) {
      opts[fields[i].toLowerCase()] = fields[i + 1];
    }

    if (_tftpSessions.length >= _maxTftpSessions) {
      _tftpSocket?.send(buildTftpError(0, 'Too many concurrent transfers'), dg.address, dg.port);
      return;
    }
    if (isWrite && !allowUpload) {
      _tftpSocket?.send(buildTftpError(2, 'Upload disabled'), dg.address, dg.port);
      _log('TFTP', clientIp, 'WRQ', fileName, '拒绝(只读)', 0);
      return;
    }
    if (mode != 'octet' && mode != 'netascii') {
      _tftpSocket?.send(buildTftpError(4, 'Unsupported mode'), dg.address, dg.port);
      return;
    }

    final resolved = resolveSafePath(rootDir, fileName, mustExist: !isWrite);
    if (resolved == null ||
        (!isWrite && FileSystemEntity.typeSync(resolved) != FileSystemEntityType.file)) {
      _tftpSocket?.send(buildTftpError(isWrite ? 2 : 1, isWrite ? 'Access violation' : 'File not found'), dg.address, dg.port);
      _log('TFTP', clientIp, isWrite ? 'WRQ' : 'RRQ', fileName, isWrite ? '路径非法' : '404', 0);
      return;
    }

    final reqBlk = int.tryParse(opts['blksize'] ?? '');
    final blkSize = reqBlk == null ? 512 : reqBlk.clamp(512, 1428);
    final negotiated = <String, String>{};
    if (reqBlk != null) negotiated['blksize'] = '$blkSize';
    if (!isWrite && opts.containsKey('tsize')) {
      negotiated['tsize'] = '${File(resolved).lengthSync()}';
    }

    try {
      final tidSock = await RawDatagramSocket.bind(
        dg.address.type == InternetAddressType.IPv6 ? InternetAddress.anyIPv6 : InternetAddress.anyIPv4,
        0,
      );
      final session = _TftpSession(
        sock: tidSock,
        peer: dg.address,
        peerPort: dg.port,
        file: File(resolved),
        fileName: fileName,
        isWrite: isWrite,
        netascii: mode == 'netascii',
        blkSize: blkSize,
        oackOptions: negotiated,
        onDone: (s, status, bytes) {
          _tftpSessions.remove(s);
          _log('TFTP', clientIp, isWrite ? 'WRQ' : 'RRQ', fileName, status, bytes);
        },
      );
      _tftpSessions.add(session);
      session.start();
      notifyListeners();
    } catch (e) {
      _tftpSocket?.send(buildTftpError(0, 'Internal error'), dg.address, dg.port);
      _log('TFTP', clientIp, isWrite ? 'WRQ' : 'RRQ', fileName, '失败($e)', 0);
    }
  }
}

class _TftpSession {
  _TftpSession({
    required this.sock,
    required this.peer,
    required this.peerPort,
    required this.file,
    required this.fileName,
    required this.isWrite,
    required this.netascii,
    required this.blkSize,
    required this.oackOptions,
    required this.onDone,
  });

  final RawDatagramSocket sock;
  final InternetAddress peer;
  final int peerPort;
  final File file;
  final String fileName;
  final bool isWrite;
  final bool netascii;
  final int blkSize;
  final Map<String, String> oackOptions;
  final void Function(_TftpSession session, String status, int bytes) onDone;

  RandomAccessFile? _raf;
  final List<int> _netasciiCarry = <int>[];
  bool _readEof = false;
  Timer? _retryTimer;
  Uint8List? _lastPacket;
  int _retries = 0;
  int _block = 0;
  int _totalBytes = 0;
  bool _lastBlockSent = false;
  bool _closed = false;

  void start() {
    sock.listen((ev) {
      if (ev != RawSocketEvent.read || _closed) return;
      final dg = sock.receive();
      if (dg == null || dg.data.length < 4) return;
      if (dg.address != peer || dg.port != peerPort) {
        sock.send(FileServerService.buildTftpError(5, 'Unknown transfer ID'), dg.address, dg.port);
        return;
      }
      _onPacket(dg.data);
    }, onError: (_) => _finish('Socket 错误'));

    try {
      if (isWrite) {
        _raf = file.openSync(mode: FileMode.write);
        _block = 0;
        if (oackOptions.isNotEmpty) {
          _sendAndArm(_buildOack());
        } else {
          _sendAndArm(_buildAck(0));
        }
      } else {
        _raf = file.openSync(mode: FileMode.read);
        if (oackOptions.isNotEmpty) {
          _block = 0;
          _sendAndArm(_buildOack());
        } else {
          _sendNextDataBlock();
        }
      }
    } catch (e) {
      sock.send(FileServerService.buildTftpError(0, 'IO error'), peer, peerPort);
      _finish('IO 错误($e)');
    }
  }

  Uint8List _buildAck(int blk) => Uint8List.fromList([0, 4, (blk >> 8) & 0xFF, blk & 0xFF]);

  Uint8List _buildOack() {
    final bb = BytesBuilder()..add(const [0, 6]);
    for (final e in oackOptions.entries) {
      bb
        ..add(ascii.encode(e.key))
        ..addByte(0)
        ..add(ascii.encode(e.value))
        ..addByte(0);
    }
    return bb.takeBytes();
  }

  void _sendNextDataBlock() {
    final raf = _raf;
    if (raf == null || _closed) return;
    _block = (_block + 1) & 0xFFFF;
    Uint8List chunk;
    if (!netascii) {
      chunk = raf.readSync(blkSize);
    } else {
      while (_netasciiCarry.length < blkSize && !_readEof) {
        final raw = raf.readSync(blkSize);
        if (raw.isEmpty) {
          _readEof = true;
          break;
        }
        final converted = latin1.encode(latin1.decode(raw).replaceAll('\r\n', '\n').replaceAll('\n', '\r\n'));
        _netasciiCarry.addAll(converted);
      }
      final take = _netasciiCarry.length < blkSize ? _netasciiCarry.length : blkSize;
      chunk = Uint8List.fromList(_netasciiCarry.sublist(0, take));
      _netasciiCarry.removeRange(0, take);
    }
    _totalBytes += chunk.length;
    _lastBlockSent = chunk.length < blkSize;
    final pkt = Uint8List(4 + chunk.length);
    pkt[0] = 0;
    pkt[1] = 3; // DATA
    pkt[2] = (_block >> 8) & 0xFF;
    pkt[3] = _block & 0xFF;
    pkt.setRange(4, pkt.length, chunk);
    _sendAndArm(pkt);
  }

  void _sendAndArm(Uint8List pkt) {
    _lastPacket = pkt;
    _retries = 0;
    sock.send(pkt, peer, peerPort);
    _armRetry();
  }

  void _armRetry() {
    _retryTimer?.cancel();
    _retryTimer = Timer(const Duration(milliseconds: 1500), () {
      if (_closed) return;
      if (_retries >= 5 || _lastPacket == null) {
        _finish('超时');
        return;
      }
      _retries++;
      sock.send(_lastPacket!, peer, peerPort);
      _armRetry();
    });
  }

  void _onPacket(Uint8List data) {
    final op = (data[0] << 8) | data[1];
    final blk = (data[2] << 8) | data[3];
    if (op == 5) {
      _finish('对端中止');
      return;
    }
    if (!isWrite && op == 4) {
      if (blk != _block) return;
      if (_lastBlockSent) {
        _finish('完成');
      } else {
        _sendNextDataBlock();
      }
    } else if (isWrite && op == 3) {
      final expected = (_block + 1) & 0xFFFF;
      if (blk == expected) {
        var payload = Uint8List.sublistView(data, 4);
        if (netascii && payload.isNotEmpty) {
          payload = Uint8List.fromList(latin1.encode(latin1.decode(payload).replaceAll('\r\n', '\n')));
        }
        if (payload.isNotEmpty) {
          _raf?.writeFromSync(payload);
        }
        _totalBytes += payload.length;
        _block = expected;
        if (data.length - 4 < blkSize) {
          try {
            _raf?.flushSync();
            _raf?.closeSync();
          } catch (_) {}
          _raf = null;
          sock.send(_buildAck(_block), peer, peerPort);
          _finish('完成');
        } else {
          _sendAndArm(_buildAck(_block));
        }
      } else if (blk == _block) {
        sock.send(_buildAck(_block), peer, peerPort);
      }
    }
  }

  void _finish(String status) {
    if (_closed) return;
    final bytes = _totalBytes;
    close();
    onDone(this, status, bytes);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _retryTimer?.cancel();
    _retryTimer = null;
    try {
      _raf?.closeSync();
    } catch (_) {}
    _raf = null;
    sock.close();
  }
}

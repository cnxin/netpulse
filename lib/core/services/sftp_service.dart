import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import '../models/terminal_models.dart';
import '../utils/text_encoding.dart';

class SftpCancelledException implements Exception {
  const SftpCancelledException();
  @override
  String toString() => '传输已取消';
}

/// Thin streaming SFTP helper backed by an existing `dartssh2` [SSHClient].
class SftpService {
  SftpService._(this._client);

  final SSHClient _client;
  SftpClient? _sftp;
  bool _closed = false;

  static const int maxEditableBytes = 2 * 1024 * 1024;

  static SftpService attach(SSHClient client) => SftpService._(client);

  /// Heuristic binary detector: checks the first 8 KiB for NUL or excessive C0 control bytes,
  /// while allowing UTF-16 LE/BE BOM text files.
  static bool looksBinary(Uint8List bytes) {
    final len = bytes.length < 8192 ? bytes.length : 8192;
    if (len == 0) return false;
    if (TextEncodingUtils.hasUtf16Bom(bytes)) return false;
    var ctrl = 0;
    for (var i = 0; i < len; i++) {
      final b = bytes[i];
      if (b == 0x00) return true;
      if (b < 0x07 || (b > 0x0D && b < 0x20 && b != 0x1B)) ctrl++;
    }
    return (ctrl / len) > 0.30;
  }

  Future<SftpClient> _ensure() async {
    if (_closed) throw StateError('SFTP 会话已关闭');
    return _sftp ??= await _client.sftp();
  }

  static String joinPath(String dir, String name) {
    final cleanDir = dir.trim().isEmpty ? '/' : dir.trim();
    if (cleanDir == '/') return '/$name';
    return cleanDir.endsWith('/') ? '$cleanDir$name' : '$cleanDir/$name';
  }

  static String parentPath(String path) {
    var p = path.trim();
    if (p.isEmpty || p == '/') return '/';
    while (p.length > 1 && p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    final idx = p.lastIndexOf('/');
    if (idx <= 0) return '/';
    return p.substring(0, idx);
  }

  static String? formatOctalMode(SftpFileMode? mode) {
    if (mode == null) return null;
    final perm = mode.value & 0x0FFF;
    return perm.toRadixString(8).padLeft(perm > 0x1FF ? 4 : 3, '0');
  }

  Future<String> resolveHome() async {
    final sftp = await _ensure();
    try {
      final abs = await sftp.absolute('.');
      return abs.isEmpty ? '/' : abs;
    } catch (_) {
      return '/';
    }
  }

  Future<List<SftpEntry>> listDir(String path, {bool showHidden = false}) async {
    final sftp = await _ensure();
    final target = path.trim().isEmpty ? '/' : path.trim();
    final raw = await sftp.listdir(target);
    final out = <SftpEntry>[];
    for (final item in raw) {
      final name = item.filename;
      if (name == '.' || name == '..') continue;
      if (!showHidden && name.startsWith('.')) continue;
      final type = item.attr.mode?.type;
      final isDir = type == SftpFileType.directory;
      final isLink = type == SftpFileType.symbolicLink;
      final mtime = item.attr.modifyTime;
      out.add(SftpEntry(
        name: name,
        fullPath: joinPath(target, name),
        isDirectory: isDir,
        isSymlink: isLink,
        size: item.attr.size ?? 0,
        modeOctal: formatOctalMode(item.attr.mode),
        modifyTime: mtime != null ? DateTime.fromMillisecondsSinceEpoch(mtime * 1000) : null,
      ));
    }
    out.sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return out;
  }

  Future<void> mkdir(String path) async {
    final sftp = await _ensure();
    await sftp.mkdir(path);
  }

  Future<void> rename(String oldPath, String newPath) async {
    final sftp = await _ensure();
    await sftp.rename(oldPath, newPath);
  }

  Future<void> delete(SftpEntry entry) async {
    final sftp = await _ensure();
    if (entry.isDirectory) {
      await sftp.rmdir(entry.fullPath);
    } else {
      await sftp.remove(entry.fullPath);
    }
  }

  Future<void> chmod(String path, int octalMode) async {
    final sftp = await _ensure();
    await sftp.setStat(path, SftpFileAttrs(mode: SftpFileMode.value(octalMode)));
  }

  /// Reads a small remote text file (<= [maxBytes], default 2 MB), returning text + detected charset.
  Future<DecodedTextResult> readTextFileWithEncoding(
    String remotePath, {
    int maxBytes = maxEditableBytes,
  }) async {
    final sftp = await _ensure();
    try {
      final st = await sftp.stat(remotePath);
      if (st.size != null && st.size! > maxBytes) {
        final mb = (st.size! / (1024 * 1024)).toStringAsFixed(2);
        throw FormatException('文件大小 $mb MB 超过在线编辑 2 MB 上限，请下载后本地编辑。');
      }
    } on FormatException {
      rethrow;
    } catch (_) {
      // Fall through to bounded streaming read if server omits stat size.
    }
    final remote = await sftp.open(remotePath, mode: SftpFileOpenMode.read);
    final builder = BytesBuilder(copy: false);
    try {
      await for (final chunk in remote.read(chunkSize: 32768)) {
        if (builder.length + chunk.length > maxBytes) {
          throw const FormatException('文件超过在线编辑 2 MB 上限，请下载后本地编辑。');
        }
        builder.add(chunk);
      }
    } finally {
      try {
        await remote.close();
      } catch (_) {}
    }
    final bytes = builder.takeBytes();
    if (looksBinary(bytes)) {
      throw const FormatException('检测到二进制内容，为避免损坏文件已拦截在线文本编辑。');
    }
    return TextEncodingUtils.decodeBytes(bytes);
  }

  /// Reads a small remote text file (<= [maxBytes], default 2 MB), rejecting binary payloads.
  Future<String> readTextFile(String remotePath, {int maxBytes = maxEditableBytes}) async =>
      (await readTextFileWithEncoding(remotePath, maxBytes: maxBytes)).text;

  /// Writes text to [remotePath] preserving [charset], optionally backing up [backupOriginal] to `<path>.bak` first.
  Future<void> writeTextFile(
    String remotePath,
    String content, {
    String? backupOriginal,
    String charset = 'utf-8',
  }) async {
    final sftp = await _ensure();
    if (backupOriginal != null) {
      final bak = await sftp.open(
        '$remotePath.bak',
        mode: SftpFileOpenMode.create | SftpFileOpenMode.write | SftpFileOpenMode.truncate,
      );
      try {
        await bak.writeBytes(TextEncodingUtils.encodeText(backupOriginal, charset: charset));
      } finally {
        try {
          await bak.close();
        } catch (_) {}
      }
    }
    final remote = await sftp.open(
      remotePath,
      mode: SftpFileOpenMode.create | SftpFileOpenMode.write | SftpFileOpenMode.truncate,
    );
    try {
      await remote.writeBytes(TextEncodingUtils.encodeText(content, charset: charset));
    } finally {
      try {
        await remote.close();
      } catch (_) {}
    }
  }

  Future<void> downloadFile({
    required String remotePath,
    required String localPath,
    required void Function(int transferred) onProgress,
    required bool Function() isCancelled,
  }) async {
    final sftp = await _ensure();
    final localFile = File(localPath);
    await localFile.parent.create(recursive: true);
    final sink = localFile.openWrite();
    final remote = await sftp.open(remotePath, mode: SftpFileOpenMode.read);
    var transferred = 0;
    var cancelled = false;
    try {
      await for (final chunk in remote.read(chunkSize: 32768)) {
        if (isCancelled()) {
          cancelled = true;
          throw const SftpCancelledException();
        }
        sink.add(chunk);
        transferred += chunk.length;
        onProgress(transferred);
      }
      await sink.flush();
    } finally {
      await sink.close();
      try {
        await remote.close();
      } catch (_) {}
      if (cancelled) {
        try {
          if (await localFile.exists()) await localFile.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> uploadFile({
    required String localPath,
    required String remotePath,
    required void Function(int transferred) onProgress,
    required bool Function() isCancelled,
  }) async {
    final sftp = await _ensure();
    final localFile = File(localPath);
    final remote = await sftp.open(
      remotePath,
      mode: SftpFileOpenMode.create | SftpFileOpenMode.write | SftpFileOpenMode.truncate,
    );
    try {
      Stream<Uint8List> source() async* {
        await for (final raw in localFile.openRead()) {
          if (isCancelled()) throw const SftpCancelledException();
          yield raw is Uint8List ? raw : Uint8List.fromList(raw);
        }
      }

      final writer = remote.write(
        source(),
        onProgress: (total) => onProgress(total),
        chunkSize: 32768,
      );
      await writer.done;
    } finally {
      try {
        await remote.close();
      } catch (_) {}
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final s = _sftp;
    _sftp = null;
    if (s != null) {
      try {
        await s.close();
      } catch (_) {}
    }
  }
}

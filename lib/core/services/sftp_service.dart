import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import '../models/terminal_models.dart';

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

  static SftpService attach(SSHClient client) => SftpService._(client);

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

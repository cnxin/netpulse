import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpulse/core/services/update_service.dart';

List<int> _u16(int v) => [v & 0xFF, (v >> 8) & 0xFF];
List<int> _u32(int v) => [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];

/// Builds a valid ZIP archive containing multiple entries with either STORE (0) or raw DEFLATE (8).
Uint8List _buildZip(List<({String name, List<int> data, bool deflate})> entries) {
  final localBuf = BytesBuilder();
  final cdBuf = BytesBuilder();

  for (final e in entries) {
    final offset = localBuf.length;
    final nameBytes = utf8.encode(e.name);
    final method = e.deflate ? 8 : 0;
    final compBytes = e.deflate ? ZLibEncoder(raw: true).convert(e.data) : e.data;

    localBuf
      ..add([0x50, 0x4B, 0x03, 0x04])
      ..add(_u16(20))
      ..add(_u16(0x0800)) // UTF-8 filename flag
      ..add(_u16(method))
      ..add([0, 0, 0, 0])
      ..add([0, 0, 0, 0])
      ..add(_u32(compBytes.length))
      ..add(_u32(e.data.length))
      ..add(_u16(nameBytes.length))
      ..add(_u16(0))
      ..add(nameBytes)
      ..add(compBytes);

    cdBuf
      ..add([0x50, 0x4B, 0x01, 0x02])
      ..add(_u16(20))
      ..add(_u16(20))
      ..add(_u16(0x0800))
      ..add(_u16(method))
      ..add([0, 0, 0, 0])
      ..add([0, 0, 0, 0])
      ..add(_u32(compBytes.length))
      ..add(_u32(e.data.length))
      ..add(_u16(nameBytes.length))
      ..add(_u16(0))
      ..add(_u16(0))
      ..add(_u16(0))
      ..add(_u16(0))
      ..add(_u32(0))
      ..add(_u32(offset))
      ..add(nameBytes);
  }

  final localBytes = localBuf.toBytes();
  final cdBytes = cdBuf.toBytes();
  final eocd = BytesBuilder()
    ..add([0x50, 0x4B, 0x05, 0x06])
    ..add(_u16(0))
    ..add(_u16(0))
    ..add(_u16(entries.length))
    ..add(_u16(entries.length))
    ..add(_u32(cdBytes.length))
    ..add(_u32(localBytes.length))
    ..add(_u16(0));

  return (BytesBuilder()
        ..add(localBytes)
        ..add(cdBytes)
        ..add(eocd.toBytes()))
      .toBytes();
}

void main() {
  group('v2.11.3 pure-Dart ZIP extraction, native Windows job file & stale artifact cleanup', () {
    test('extractZipBytesToDir extracts STORE & DEFLATE entries, empty files, and Chinese paths with zero shell', () async {
      final tmpDir = await Directory.systemTemp.createTemp('np_pure_zip_');
      addTearDown(() => tmpDir.delete(recursive: true));

      final bigPayload = utf8.encode(List.filled(400, 'NetPulse-v2.11.3-DEFLATE-测试数据\n').join());
      final zipBytes = _buildZip([
        (name: 'NetPulse/', data: const [], deflate: false),
        (name: 'NetPulse/netpulse.exe', data: utf8.encode('MZ_FAKE_BINARY'), deflate: false),
        (name: 'NetPulse/data/app.so', data: bigPayload, deflate: true),
        (name: 'NetPulse/data/空文件.txt', data: const [], deflate: false),
        (name: 'NetPulse/data/中文目录/配置 [1].json', data: utf8.encode('{"ok":true}'), deflate: true),
      ]);

      final err = await UpdateService.extractZipBytesToDir(zipBytes, tmpDir);
      expect(err, isNull);
      expect(await File('${tmpDir.path}/NetPulse/netpulse.exe').readAsString(), 'MZ_FAKE_BINARY');
      expect(await File('${tmpDir.path}/NetPulse/data/app.so').readAsBytes(), bigPayload);
      expect(await File('${tmpDir.path}/NetPulse/data/空文件.txt').readAsBytes(), isEmpty);
      expect(await File('${tmpDir.path}/NetPulse/data/中文目录/配置 [1].json').readAsString(), '{"ok":true}');

      // Zip-Slip path traversal must be rejected before creating any file.
      final evilZip = _buildZip([
        (name: '../escape.exe', data: utf8.encode('BAD'), deflate: false),
      ]);
      final evilDir = Directory('${tmpDir.path}/evil_out');
      final evilErr = await UpdateService.extractZipBytesToDir(evilZip, evilDir);
      expect(evilErr, isNotNull);
      expect(await File('${tmpDir.path}/escape.exe').exists(), isFalse);
    });

    test('buildWindowsUpdateJobFile formats UTF-8 key=value metadata for native C++ Win32 updater', () {
      final job = UpdateService.buildWindowsUpdateJobFile(
        curPid: 8888,
        payloadDirPath: r'C:\Users\张三\AppData\Local\NetPulse\updates\stage_2.11.3\NetPulse',
        targetDirPath: r'D:\工具 [Win]\NetPulse',
        stageRootPath: r'C:\Users\张三\AppData\Local\NetPulse\updates\stage_2.11.3',
        zipFilePath: r'C:\Users\张三\AppData\Local\NetPulse\updates\NetPulse-v2.11.3-windows-x64.zip',
        logFilePath: r'C:\Users\张三\AppData\Local\NetPulse\updates\last_update.log',
        targetVersion: '2.11.3',
      );
      expect(job, contains('pid=8888\r\n'));
      expect(job, contains(r'target=D:\工具 [Win]\NetPulse'));
      expect(job, contains(r'backup=C:\Users\张三\AppData\Local\NetPulse\updates\stage_2.11.3\backup'));
      expect(job, contains('target_version=2.11.3\r\n'));
    });

    test('extractAssetVersion parses all 4 platform release packages accurately', () {
      expect(UpdateService.extractAssetVersion('NetPulse-v2.11.3-android.apk'), '2.11.3');
      expect(UpdateService.extractAssetVersion('NetPulse-v2.11.3-windows-x64.zip'), '2.11.3');
      expect(UpdateService.extractAssetVersion('NetPulse-v2.11.3-macos-arm64.zip'), '2.11.3');
      expect(UpdateService.extractAssetVersion('NetPulse-v2.11.3-ios-unsigned.ipa'), '2.11.3');
      expect(UpdateService.extractAssetVersion('NetPulse-v3.0.0-rc.1-windows-x64.zip'), '3.0.0-rc.1');
      expect(UpdateService.extractAssetVersion('last_update.log'), isNull);
      expect(UpdateService.extractAssetVersion('SHA256SUMS.txt'), isNull);
    });

    test('cleanupStaleUpdateArtifacts removes installed/old packages and stale stages while keeping recent failed newer package', () async {
      final tmpDir = await Directory.systemTemp.createTemp('np_upd_clean_');
      addTearDown(() => tmpDir.delete(recursive: true));

      final installedApk = File('${tmpDir.path}/NetPulse-v2.11.3-android.apk')..writeAsStringSync('apk');
      final olderZip = File('${tmpDir.path}/NetPulse-v2.11.2-windows-x64.zip')..writeAsStringSync('old');
      final newerFailedZip = File('${tmpDir.path}/NetPulse-v2.12.0-windows-x64.zip')..writeAsStringSync('new');
      final stalePart = File('${tmpDir.path}/NetPulse-v2.12.0-windows-x64.zip.part0')..writeAsStringSync('part');
      final staleStage = Directory('${tmpDir.path}/stage_2.12.0_old')..createSync(recursive: true);
      final logFile = File('${tmpDir.path}/last_update.log')..writeAsStringSync('log');

      final now = DateTime.now();
      // Pass `nowOverride` 30 minutes in the future -> stage & part are > 10 min old, newerZip is only 30 min old (< 7 days).
      final removed1 = await UpdateService.cleanupStaleUpdateArtifacts(
        cacheDirOverride: tmpDir,
        currentVersionOverride: '2.11.3',
        nowOverride: now.add(const Duration(minutes: 30)),
      );
      expect(removed1, 4);
      expect(await installedApk.exists(), isFalse, reason: 'Already-installed APK must be auto-deleted on startup');
      expect(await olderZip.exists(), isFalse, reason: 'Older zip must be auto-deleted on startup');
      expect(await stalePart.exists(), isFalse, reason: 'Abandoned .part chunk must be auto-deleted');
      expect(await staleStage.exists(), isFalse, reason: 'Abandoned stage_ folder must be auto-deleted');
      expect(await newerFailedZip.exists(), isTrue, reason: 'Recent newer package (< 7d) kept for manual fallback');
      expect(await logFile.exists(), isTrue, reason: 'Diagnostic log preserved');

      // After 8 days, even the unapplied newer package expires and gets auto-deleted.
      final removed2 = await UpdateService.cleanupStaleUpdateArtifacts(
        cacheDirOverride: tmpDir,
        currentVersionOverride: '2.11.3',
        nowOverride: now.add(const Duration(days: 8)),
      );
      expect(removed2, 1);
      expect(await newerFailedZip.exists(), isFalse);
    });
  });
}

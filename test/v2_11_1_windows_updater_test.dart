import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpulse/core/services/update_service.dart';

String _decodeUtf16LeBase64(String b64) {
  final bytes = base64Decode(b64);
  expect(bytes.length.isEven, isTrue, reason: 'UTF-16LE byte length must be even');
  final units = List<int>.generate(
    bytes.length ~/ 2,
    (i) => bytes[i * 2] | (bytes[i * 2 + 1] << 8),
  );
  return String.fromCharCodes(units);
}

void main() {
  group('v2.11.1 Windows in-app updater hardening', () {
    test('encodeWindowsPs1Bytes writes UTF-8 BOM and CRLF line endings for Chinese/Unicode paths', () {
      const sample = "\$target = 'D:\\工具\\NetPulse [测试]\\Bob''s App'\nWrite-Host '完成'\r\n";
      final bytes = UpdateService.encodeWindowsPs1Bytes(sample);

      expect(bytes.length, greaterThan(3));
      expect(bytes[0], 0xEF);
      expect(bytes[1], 0xBB);
      expect(bytes[2], 0xBF);

      final decoded = utf8.decode(bytes.sublist(3));
      expect(decoded, contains(r"D:\工具\NetPulse [测试]\Bob''s App"));
      expect(decoded, contains('完成'));
      // Verify every '\n' is preceded by '\r' (strict CRLF).
      final withoutCrlf = decoded.replaceAll('\r\n', '');
      expect(withoutCrlf.contains('\n'), isFalse);
      expect(withoutCrlf.contains('\r'), isFalse);
    });

    test('encodePowerShellEncodedCommand produces valid UTF-16LE Base64 for Chinese & special paths', () {
      const scriptPath = r"C:\Users\张三\AppData\Local\Temp\netpulse_updates\stage [1]\Bob's\apply_update.ps1";
      final launchCmd = UpdateService.buildWindowsScriptLaunchCommand(scriptPath);
      final encoded = UpdateService.encodePowerShellEncodedCommand(launchCmd);

      // Base64 contains only ASCII characters, immune to Windows CLI quoting & codepage bugs.
      expect(RegExp(r'^[A-Za-z0-9+/=]+$').hasMatch(encoded), isTrue);

      final decoded = _decodeUtf16LeBase64(encoded);
      expect(decoded, launchCmd);
      expect(decoded, contains("C:\\Users\\张三\\AppData\\Local\\Temp\\netpulse_updates\\stage [1]\\Bob''s\\apply_update.ps1"));
      expect(decoded, contains('[System.Management.Automation.WildcardPattern]::Escape('));
    });

    test('buildWindowsExtractCommand uses .NET ZipFile with Expand-Archive -LiteralPath fallback', () {
      final cmd = UpdateService.buildWindowsExtractCommand(
        zipFilePath: r"C:\Users\李四\Temp\NetPulse [v2.11.1]'s.zip",
        stageDirPath: r'C:\Users\李四\Temp\stage_2.11.1',
      );
      expect(cmd, contains('[System.IO.Compression.ZipFile]::ExtractToDirectory'));
      expect(cmd, contains('Expand-Archive -LiteralPath'));
      expect(cmd, contains("NetPulse [v2.11.1]''s.zip"));
    });

    test('resolveWindowsPowerShellExecutable prefers System32 full path and falls back cleanly', () {
      final resolved = UpdateService.resolveWindowsPowerShellExecutable(
        envOverride: const {'SystemRoot': r'C:\Windows\'},
        fileExistsOverride: (p) => p == r'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe',
      );
      expect(resolved, r'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe');

      final fallback = UpdateService.resolveWindowsPowerShellExecutable(
        envOverride: const {'SystemRoot': r'C:\Windows'},
        fileExistsOverride: (_) => false,
      );
      expect(fallback, 'powershell.exe');
    });

    test('buildWindowsUpdateScript avoids parent-dir backup, wildcard Copy-Item, and guarantees rollback relaunch', () {
      final script = UpdateService.buildWindowsUpdateScript(
        curPid: 4242,
        payloadDirPath: r'C:\Users\王五\AppData\Local\Temp\netpulse_updates\stage_1\NetPulse',
        targetDirPath: r"D:\网络工具\NetPulse [Win64]\Bob's",
        stageRootPath: r'C:\Users\王五\AppData\Local\Temp\netpulse_updates\stage_1',
        zipFilePath: r'C:\Users\王五\AppData\Local\Temp\netpulse_updates\NetPulse-v2.11.1-windows-x64.zip',
        logFilePath: r'C:\Users\王五\AppData\Local\Temp\netpulse_updates\last_update.log',
        targetVersion: '2.11.1',
      );

      // Backup must stay inside $stageRoot (never next to $target in parent directory).
      expect(script, contains(r"$backup = [System.IO.Path]::Combine($stageRoot, 'backup')"));
      expect(script.contains(r'$target.bak.'), isFalse);

      // Must NOT use wildcard-unsafe Copy-Item -Path.
      expect(script.contains('Copy-Item -Path'), isFalse);
      expect(script, contains('Wait-FilesUnlocked'));
      expect(script, contains('Copy-TreeWithRetry'));
      expect(script, contains('Copy-FileWithRetry'));
      expect(script, contains(r"'data\app.so'"));
      expect(script, contains(r"$trimChars = [char[]]@('\', '/')"));

      // Must preserve Chinese, bracket, and single-quote paths.
      expect(script, contains(r"D:\网络工具\NetPulse [Win64]\Bob''s"));
      expect(script, contains(r'C:\Users\王五\AppData\Local\Temp\netpulse_updates\last_update.log'));

      // Must launch with explicit WorkingDirectory & Normal window style.
      expect(script, contains(r'Start-Process -FilePath $targetExe -WorkingDirectory $target -WindowStyle Normal -PassThru'));
      expect(script, contains(r'Start-Process -FilePath $relaunchExe -WorkingDirectory $target -WindowStyle Normal'));

      // Must record structured lifecycle markers for diagnostics.
      expect(script, contains('STATUS=LAUNCHED'));
      expect(script, contains('STATUS=SUCCESS'));
      expect(script, contains('STATUS=FAILED:'));
      expect(script, contains('Invoke-Rollback'));
      expect(script, contains('HasExited'));

      // Basic syntax sanity: balanced braces and parentheses.
      final openBraces = '{'.allMatches(script).length;
      final closeBraces = '}'.allMatches(script).length;
      expect(openBraces, closeBraces, reason: 'Unbalanced curly braces in PowerShell script');
      final openParens = '('.allMatches(script).length;
      final closeParens = ')'.allMatches(script).length;
      expect(openParens, closeParens, reason: 'Unbalanced parentheses in PowerShell script');
    });

    test('readLastUpdateFailureSummary detects failed/stalled updates and ignores succeeded or already-upgraded logs', () async {
      final tmpDir = await Directory.systemTemp.createTemp('np_win_upd_log_');
      addTearDown(() => tmpDir.delete(recursive: true));
      final logPath = '${tmpDir.path}/last_update.log';
      final logFile = File(logPath);

      // 1. Explicit STATUS=FAILED when current version is still older -> surfaced to user.
      await logFile.writeAsString(
        '[2026-12-22 12:00:00] STATUS=LAUNCHED TARGET_VERSION=2.11.1 PID=100\n'
        '[2026-12-22 12:00:15] STATUS=FAILED: 目标目录程序文件仍被占用\n',
        encoding: utf8,
      );
      final failedMsg = await UpdateService.readLastUpdateFailureSummary(
        logFilePathOverride: logPath,
        currentVersionOverride: '2.11.0',
      );
      expect(failedMsg, contains('目标目录程序文件仍被占用'));

      // 2. Same log once user is already on 2.11.1 -> ignored.
      final upgradedMsg = await UpdateService.readLastUpdateFailureSummary(
        logFilePathOverride: logPath,
        currentVersionOverride: '2.11.1',
      );
      expect(upgradedMsg, isNull);

      // 3. Log ending in STATUS=SUCCESS -> ignored.
      await logFile.writeAsString(
        '[2026-12-22 12:00:00] STATUS=LAUNCHED TARGET_VERSION=2.11.1 PID=100\n'
        '[2026-12-22 12:00:05] STATUS=SUCCESS NewPID=200\n',
        encoding: utf8,
      );
      expect(
        await UpdateService.readLastUpdateFailureSummary(
          logFilePathOverride: logPath,
          currentVersionOverride: '2.11.0',
        ),
        isNull,
      );

      // 4. Stalled STATUS=LAUNCHED older than 20 seconds -> warns user script never completed.
      await logFile.writeAsString(
        '[2026-12-22 12:00:00] STATUS=LAUNCHED TARGET_VERSION=2.11.1 PID=100\n',
        encoding: utf8,
      );
      final stat = await logFile.stat();
      final stalledMsg = await UpdateService.readLastUpdateFailureSummary(
        logFilePathOverride: logPath,
        currentVersionOverride: '2.11.0',
        nowOverride: stat.modified.add(const Duration(seconds: 45)),
      );
      expect(stalledMsg, isNotNull);
      expect(stalledMsg, contains('后台更新脚本未能正常执行'));

      // 5. Log older than 24 hours -> expired and ignored.
      final expiredMsg = await UpdateService.readLastUpdateFailureSummary(
        logFilePathOverride: logPath,
        currentVersionOverride: '2.11.0',
        nowOverride: stat.modified.add(const Duration(hours: 25)),
      );
      expect(expiredMsg, isNull);

      // 6. clearLastUpdateFailureLog deletes the file cleanly.
      await UpdateService.clearLastUpdateFailureLog(logFilePathOverride: logPath);
      expect(await logFile.exists(), isFalse);
    });

    test(
      'Windows PowerShell 5.1 parses UTF-8 BOM update script, executes Chinese/bracket launch, and extracts ZIP cleanly',
      () async {
        final tmpDir = await Directory.systemTemp.createTemp('np_win_ps51_');
        addTearDown(() => tmpDir.delete(recursive: true));

        final psExe = UpdateService.resolveWindowsPowerShellExecutable();
        final specialRoot = Directory('${tmpDir.path}\\工具 测试 [v2.11.1]');
        final stageDir = Directory('${specialRoot.path}\\stage [1]');
        final payloadDir = Directory('${stageDir.path}\\NetPulse');
        final targetDir = Directory('${specialRoot.path}\\目标 目录 [正式]');
        await payloadDir.create(recursive: true);
        await targetDir.create(recursive: true);

        final logPath = '${specialRoot.path}\\last_update.log';
        final zipPath = '${specialRoot.path}\\NetPulse [测试].zip';
        final scriptPath = '${stageDir.path}\\apply_update.ps1';

        final script = UpdateService.buildWindowsUpdateScript(
          curPid: 999999,
          payloadDirPath: payloadDir.path,
          targetDirPath: targetDir.path,
          stageRootPath: stageDir.path,
          zipFilePath: zipPath,
          logFilePath: logPath,
          targetVersion: '2.11.1',
        );
        await File(scriptPath).writeAsBytes(UpdateService.encodeWindowsPs1Bytes(script), flush: true);

        // 1. Real Windows PowerShell parser check (zero syntax errors + exact Chinese path AST).
        final parseCmd = '''\$ErrorActionPreference = 'Stop'
\$tokens = \$null
\$errors = \$null
\$ast = [System.Management.Automation.Language.Parser]::ParseFile('${scriptPath.replaceAll("'", "''")}', [ref]\$tokens, [ref]\$errors)
if (\$errors.Count -gt 0) {
  throw (\$errors | ForEach-Object { \$_.Message } | Out-String)
}
if (-not \$ast.Extent.Text.Contains('目标 目录 [正式]')) {
  throw 'Parsed script lost Chinese/bracket target path!'
}
''';
        final parseRes = await Process.run(
          psExe,
          [
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy',
            'Bypass',
            '-EncodedCommand',
            UpdateService.encodePowerShellEncodedCommand(parseCmd),
          ],
        );
        expect(parseRes.exitCode, 0, reason: 'PS AST parse failed: ${parseRes.stderr}\n${parseRes.stdout}');

        // 2. Real execution via buildWindowsScriptLaunchCommand + -EncodedCommand on Chinese/bracket path.
        final probeScriptPath = '${specialRoot.path}\\脚本 [中文]\\probe.ps1';
        final probeOutPath = '${specialRoot.path}\\输出 [中文].txt';
        await Directory('${specialRoot.path}\\脚本 [中文]').create(recursive: true);
        final probeBody =
            "[System.IO.File]::WriteAllText('${probeOutPath.replaceAll("'", "''")}', 'OK:中文路径 [测试]', (New-Object System.Text.UTF8Encoding(\$false)))\n";
        await File(probeScriptPath).writeAsBytes(UpdateService.encodeWindowsPs1Bytes(probeBody), flush: true);

        final launchCmd = UpdateService.buildWindowsScriptLaunchCommand(probeScriptPath);
        final launchRes = await Process.run(
          psExe,
          [
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy',
            'Bypass',
            '-EncodedCommand',
            UpdateService.encodePowerShellEncodedCommand(launchCmd),
          ],
        );
        expect(launchRes.exitCode, 0, reason: 'PS launch failed: ${launchRes.stderr}\n${launchRes.stdout}');
        expect((await File(probeOutPath).readAsString(encoding: utf8)).replaceFirst('\uFEFF', ''), 'OK:中文路径 [测试]');

        // 3. Real ZIP creation + extraction via buildWindowsExtractCommand on Chinese/bracket paths.
        final zipSrcDir = Directory('${specialRoot.path}\\zip_src');
        await Directory('${zipSrcDir.path}\\NetPulse\\data').create(recursive: true);
        await File('${zipSrcDir.path}\\NetPulse\\netpulse.exe').writeAsString('NEW_EXE_PAYLOAD');
        await File('${zipSrcDir.path}\\NetPulse\\data\\app.so').writeAsString('NEW_APP_SO');

        final makeZipCmd = '''\$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory('${zipSrcDir.path.replaceAll("'", "''")}', '${zipPath.replaceAll("'", "''")}')
''';
        final makeZipRes = await Process.run(
          psExe,
          [
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy',
            'Bypass',
            '-EncodedCommand',
            UpdateService.encodePowerShellEncodedCommand(makeZipCmd),
          ],
        );
        expect(makeZipRes.exitCode, 0, reason: 'CreateFromDirectory failed: ${makeZipRes.stderr}');

        final extractDir = Directory('${specialRoot.path}\\解压 [目录]');
        await extractDir.create(recursive: true);
        final extractCmd = UpdateService.buildWindowsExtractCommand(
          zipFilePath: zipPath,
          stageDirPath: extractDir.path,
        );
        final extractRes = await Process.run(
          psExe,
          [
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy',
            'Bypass',
            '-EncodedCommand',
            UpdateService.encodePowerShellEncodedCommand(extractCmd),
          ],
        );
        expect(extractRes.exitCode, 0, reason: 'Extract failed: ${extractRes.stderr}\n${extractRes.stdout}');
        expect(await File('${extractDir.path}\\NetPulse\\netpulse.exe').readAsString(), 'NEW_EXE_PAYLOAD');
        expect(await File('${extractDir.path}\\NetPulse\\data\\app.so').readAsString(), 'NEW_APP_SO');
      },
      skip: !Platform.isWindows,
    );
  });
}

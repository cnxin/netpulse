import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/services.dart';

import '../models/terminal_models.dart';
import '../utils/platform_info.dart';
import 'sftp_service.dart';

/// Launches a controlled remote `iperf3 -s -1` or `tools/netpulse-bench.py` server over SSH
/// with an automatic 30-minute self-cleanup guard.
class RemoteBenchService {
  static String randomToken() {
    final rng = math.Random.secure();
    return List<int>.generate(6, (_) => rng.nextInt(10)).join();
  }

  static String _randomTag() {
    final rng = math.Random.secure();
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    return 'npb_${List<int>.generate(8, (_) => chars.codeUnitAt(rng.nextInt(chars.length))).join()}';
  }

  static String sanitizeToken(String raw) => raw.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');

  static Future<({bool hasIperf3, bool hasPython3, bool isLinux})> probeCapabilities(
    SSHClient client,
  ) async {
    final res = await client
        .runWithResult(
          'sh -c \''
          '[ -r /proc/stat ] && echo LINUX=1 || echo LINUX=0; '
          'command -v iperf3 >/dev/null 2>&1 && echo IPERF3=1 || echo IPERF3=0; '
          'command -v python3 >/dev/null 2>&1 && echo PYTHON3=1 || echo PYTHON3=0\'',
        )
        .timeout(const Duration(seconds: 6));
    final text = utf8.decode(res.stdout.isNotEmpty ? res.stdout : res.output, allowMalformed: true);
    return (
      isLinux: text.contains('LINUX=1'),
      hasIperf3: text.contains('IPERF3=1'),
      hasPython3: text.contains('PYTHON3=1'),
    );
  }

  static Future<RemoteBenchInfo> launchIperf3(
    SSHClient client, {
    required String host,
    int port = 5201,
  }) async {
    final p = port.clamp(1024, 65535);
    final tag = _randomTag();
    final pidFile = '/tmp/$tag.pid';
    final logFile = '/tmp/$tag.log';
    final cleanup = 'kill \$(cat $pidFile 2>/dev/null) 2>/dev/null; rm -f $pidFile $logFile';
    final cmd = 'sh -c \''
        'nohup iperf3 -s -1 -p $p >$logFile 2>&1 </dev/null & '
        'echo \$! >$pidFile; '
        'sleep 0.3; '
        'if kill -0 \$(cat $pidFile 2>/dev/null) 2>/dev/null; then '
        '  echo __NP_BENCH_OK__; '
        '  (sleep 1800; $cleanup) >/dev/null 2>&1 </dev/null & '
        'else '
        '  cat $logFile 2>/dev/null; rm -f $pidFile $logFile; '
        'fi\'';
    final res = await client.runWithResult(cmd).timeout(const Duration(seconds: 8));
    final out = utf8.decode(res.stdout.isNotEmpty ? res.stdout : res.output, allowMalformed: true).trim();
    if (!out.contains('__NP_BENCH_OK__')) {
      throw StateError('远端启动 iperf3 失败：${out.isEmpty ? "请检查端口 $p 是否被占用" : out}');
    }
    return RemoteBenchInfo(
      host: host.trim(),
      port: p,
      engine: 'iperf3',
      token: '',
      cleanupCommand: cleanup,
      startedAt: DateTime.now(),
    );
  }

  static Future<RemoteBenchInfo> launchNetPulseBench(
    SSHClient client, {
    required String host,
    int port = 5209,
    String? token,
    String? scriptOverride,
  }) async {
    final p = port.clamp(1024, 65535);
    final safeToken = sanitizeToken(token ?? randomToken());
    final script = scriptOverride ?? await rootBundle.loadString('tools/netpulse-bench.py');
    final tag = _randomTag();
    final scriptPath = '/tmp/$tag.py';
    final pidFile = '/tmp/$tag.pid';
    final logFile = '/tmp/$tag.log';

    // Prefer SFTP upload; fall back to base64 stdin if SFTP subsystem is disabled.
    var uploaded = false;
    final sftp = SftpService.attach(client);
    try {
      await sftp.writeTextFile(scriptPath, script);
      uploaded = true;
    } catch (_) {
      uploaded = false;
    } finally {
      await sftp.close();
    }
    if (!uploaded) {
      final b64 = base64.encode(utf8.encode(script));
      final session = await client.execute('sh -c \'base64 -d > $scriptPath\'');
      session.stdin.add(ascii.encode(b64));
      await session.stdin.close();
      await session.done.timeout(const Duration(seconds: 10));
    }

    final tokenArg = safeToken.isEmpty ? '' : ' --token $safeToken';
    final cleanup = 'kill \$(cat $pidFile 2>/dev/null) 2>/dev/null; rm -f $scriptPath $pidFile $logFile';
    final cmd = 'sh -c \''
        'nohup python3 $scriptPath --port $p$tokenArg >$logFile 2>&1 </dev/null & '
        'echo \$! >$pidFile; '
        'sleep 0.35; '
        'if kill -0 \$(cat $pidFile 2>/dev/null) 2>/dev/null; then '
        '  echo __NP_BENCH_OK__; '
        '  (sleep 1800; $cleanup) >/dev/null 2>&1 </dev/null & '
        'else '
        '  cat $logFile 2>/dev/null; rm -f $scriptPath $pidFile $logFile; '
        'fi\'';
    final res = await client.runWithResult(cmd).timeout(const Duration(seconds: 10));
    final out = utf8.decode(res.stdout.isNotEmpty ? res.stdout : res.output, allowMalformed: true).trim();
    if (!out.contains('__NP_BENCH_OK__')) {
      throw StateError('远端启动 netpulse-bench.py 失败：${out.isEmpty ? "请确认 python3 可用且端口 $p 空闲" : out}');
    }
    return RemoteBenchInfo(
      host: host.trim(),
      port: p,
      engine: 'netpulse',
      token: safeToken,
      remoteScriptPath: scriptPath,
      cleanupCommand: cleanup,
      startedAt: DateTime.now(),
    );
  }

  static Future<void> stopRemote(SSHClient client, RemoteBenchInfo info) async {
    await client.runWithResult("sh -c '${info.cleanupCommand}'").timeout(const Duration(seconds: 6));
  }
}

/// Safe external tool launchers (no embedded RDP/VNC stack).
class OpsLauncher {
  static bool isValidRdpHost(String host) {
    final h = host.trim();
    if (h.isEmpty || h.length > 253) return false;
    if (h.startsWith('-') || h.startsWith('/')) return false;
    return RegExp(r'^[A-Za-z0-9.\-:\[\]]+$').hasMatch(h);
  }

  static Future<void> launchMstsc(String host, {int port = 3389}) async {
    if (!PlatformInfo.isWindows) {
      throw UnsupportedError('仅 Windows 支持直接唤起系统远程桌面 (mstsc.exe)。');
    }
    final clean = host.trim();
    if (!isValidRdpHost(clean)) {
      throw const FormatException('主机地址包含非法字符，已拒绝启动 mstsc。');
    }
    final safePort = port.clamp(1, 65535);
    await Process.start('mstsc.exe', ['/v:$clean:$safePort'], mode: ProcessStartMode.detached);
  }
}

import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import '../models/terminal_models.dart';

/// FinalShell-style lightweight Linux host monitor over an existing SSH connection.
/// Runs a single POSIX `sh -c` probe; returns `null` on switches / non-Linux targets so the UI
/// silently disables polling without throwing noisy errors.
class LinuxMonitorService {
  static const String _marker = '__NP_LINUX_OK__';

  static const String probeCommand =
      'sh -c \''
      'if [ -r /proc/stat ] && [ -r /proc/meminfo ]; then '
      'echo __NP_LINUX_OK__; '
      'echo "===OS==="; (grep -E "^(PRETTY_NAME|NAME)=" /etc/os-release 2>/dev/null | head -n 1); '
      'echo "===KERNEL==="; uname -sr 2>/dev/null; '
      'echo "===UPTIME==="; cat /proc/uptime 2>/dev/null; '
      'echo "===LOAD==="; cat /proc/loadavg 2>/dev/null; '
      'echo "===CPU==="; head -n 1 /proc/stat 2>/dev/null; '
      'echo "===MEM==="; head -n 20 /proc/meminfo 2>/dev/null; '
      'echo "===DISK==="; df -Pk 2>/dev/null | tail -n +2; '
      'echo "===NET==="; cat /proc/net/dev 2>/dev/null; '
      'echo "===PS==="; (ps -eo pid,pcpu,pmem,comm --sort=-pcpu 2>/dev/null | head -n 9); '
      'echo "===DOCKER==="; (command -v docker >/dev/null 2>&1 && docker ps -a --format "{{.Names}}\\t{{.Status}}" 2>/dev/null | head -n 10); '
      'fi\'';

  static Future<LinuxMonitorSnapshot?> poll(
    SSHClient client, {
    LinuxMonitorSnapshot? previous,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final res = await client.runWithResult(probeCommand, runInPty: false).timeout(timeout);
    final text = utf8.decode(res.stdout.isNotEmpty ? res.stdout : res.output, allowMalformed: true);
    return parse(text, previous: previous);
  }

  @visibleForTesting
  static LinuxMonitorSnapshot? parse(
    String stdout, {
    LinuxMonitorSnapshot? previous,
    DateTime? now,
  }) {
    if (!stdout.contains(_marker)) return null;
    final ts = now ?? DateTime.now();
    final sections = <String, List<String>>{};
    String? cur;
    for (final rawLine in stdout.replaceAll('\r', '').split('\n')) {
      final line = rawLine.trimRight();
      if (line.startsWith('===') && line.endsWith('===') && line.length > 6) {
        cur = line.substring(3, line.length - 3);
        sections[cur] = [];
      } else if (cur != null && line.isNotEmpty) {
        sections[cur]!.add(line);
      }
    }

    // OS
    var osName = 'Linux';
    final osLines = sections['OS'] ?? const [];
    if (osLines.isNotEmpty) {
      final l = osLines.first;
      final eq = l.indexOf('=');
      if (eq >= 0) {
        osName = l.substring(eq + 1).replaceAll('"', '').trim();
      }
    }

    final kernel = (sections['KERNEL'] ?? const []).isNotEmpty ? sections['KERNEL']!.first.trim() : '';

    // Uptime
    var uptimeText = '—';
    final upLines = sections['UPTIME'] ?? const [];
    if (upLines.isNotEmpty) {
      final secs = double.tryParse(upLines.first.trim().split(RegExp(r'\s+')).first)?.toInt();
      if (secs != null && secs >= 0) {
        final d = secs ~/ 86400;
        final h = (secs % 86400) ~/ 3600;
        final m = (secs % 3600) ~/ 60;
        uptimeText = d > 0 ? '$d天 $h时 $m分' : (h > 0 ? '$h时 $m分' : '$m分');
      }
    }

    // Load
    var loadAvg = '—';
    final loadLines = sections['LOAD'] ?? const [];
    if (loadLines.isNotEmpty) {
      final parts = loadLines.first.trim().split(RegExp(r'\s+'));
      if (parts.length >= 3) {
        loadAvg = '${parts[0]} / ${parts[1]} / ${parts[2]}';
      }
    }

    // CPU ticks (/proc/stat first line)
    var cpuTotal = 0;
    var cpuIdle = 0;
    final cpuLines = sections['CPU'] ?? const [];
    if (cpuLines.isNotEmpty) {
      final parts = cpuLines.first.trim().split(RegExp(r'\s+'));
      if (parts.length >= 5 && parts.first == 'cpu') {
        final vals = parts.skip(1).map((s) => int.tryParse(s) ?? 0).toList();
        for (final v in vals) {
          cpuTotal += v;
        }
        cpuIdle = vals[3] + (vals.length > 4 ? vals[4] : 0);
      }
    }
    double? cpuPct;
    if (previous != null && cpuTotal > previous.cpuTotalTicks) {
      final dt = cpuTotal - previous.cpuTotalTicks;
      final di = (cpuIdle - previous.cpuIdleTicks).clamp(0, dt);
      cpuPct = (((dt - di) / dt) * 100.0).clamp(0.0, 100.0);
    }

    // Memory
    final memMap = <String, int>{};
    for (final l in sections['MEM'] ?? const []) {
      final m = RegExp(r'^([A-Za-z0-9_()]+):\s+(\d+)').firstMatch(l);
      if (m != null) {
        memMap[m.group(1)!] = int.tryParse(m.group(2)!) ?? 0;
      }
    }
    final memTotal = memMap['MemTotal'] ?? 0;
    final memAvail = memMap['MemAvailable'] ??
        ((memMap['MemFree'] ?? 0) + (memMap['Buffers'] ?? 0) + (memMap['Cached'] ?? 0));
    final memUsed = (memTotal - memAvail).clamp(0, memTotal);
    final swapTotal = memMap['SwapTotal'] ?? 0;
    final swapFree = memMap['SwapFree'] ?? 0;
    final swapUsed = (swapTotal - swapFree).clamp(0, swapTotal);

    // Disks (df -Pk)
    final disks = <LinuxDiskUsage>[];
    final seenMounts = <String>{};
    for (final l in sections['DISK'] ?? const []) {
      final parts = l.trim().split(RegExp(r'\s+'));
      if (parts.length < 6) continue;
      final dev = parts[0];
      if (dev == 'tmpfs' ||
          dev == 'devtmpfs' ||
          dev == 'udev' ||
          dev == 'none' ||
          dev.startsWith('/dev/loop')) {
        continue;
      }
      final total = int.tryParse(parts[1]) ?? 0;
      final used = int.tryParse(parts[2]) ?? 0;
      if (total <= 0) continue;
      final mount = parts.sublist(5).join(' ');
      if (mount.startsWith('/snap/') || mount.startsWith('/sys') || mount.startsWith('/proc')) continue;
      if (!seenMounts.add(mount)) continue;
      final pctStr = parts[4].replaceAll('%', '');
      final pct = double.tryParse(pctStr) ?? ((used / total) * 100.0);
      disks.add(LinuxDiskUsage(
        mount: mount,
        device: dev,
        totalKb: total,
        usedKb: used,
        usedPct: pct.clamp(0.0, 100.0),
      ));
      if (disks.length >= 8) break;
    }

    // Network interfaces (/proc/net/dev)
    final prevNics = <String, LinuxNicRate>{
      if (previous != null)
        for (final n in previous.nics) n.name: n,
    };
    final elapsedSec =
        previous == null ? 0.0 : ts.difference(previous.timestamp).inMilliseconds / 1000.0;
    final nics = <LinuxNicRate>[];
    for (final l in sections['NET'] ?? const []) {
      final colon = l.indexOf(':');
      if (colon < 0) continue;
      final name = l.substring(0, colon).trim();
      if (name.isEmpty || name == 'lo') continue;
      final vals = l.substring(colon + 1).trim().split(RegExp(r'\s+'));
      if (vals.length < 9) continue;
      final rx = int.tryParse(vals[0]) ?? 0;
      final tx = int.tryParse(vals[8]) ?? 0;
      double? rxMbps;
      double? txMbps;
      final prev = prevNics[name];
      if (prev != null && elapsedSec > 0.1) {
        if (rx >= prev.rxBytes) rxMbps = ((rx - prev.rxBytes) * 8.0) / (elapsedSec * 1000000.0);
        if (tx >= prev.txBytes) txMbps = ((tx - prev.txBytes) * 8.0) / (elapsedSec * 1000000.0);
      }
      nics.add(LinuxNicRate(name: name, rxBytes: rx, txBytes: tx, rxMbps: rxMbps, txMbps: txMbps));
      if (nics.length >= 12) break;
    }

    // Top processes
    final procs = <LinuxProcRow>[];
    final psLines = sections['PS'] ?? const [];
    for (final l in psLines.skip(1)) {
      final parts = l.trim().split(RegExp(r'\s+'));
      if (parts.length < 4) continue;
      procs.add(LinuxProcRow(
        pid: parts[0],
        cpuPct: parts[1],
        memPct: parts[2],
        command: parts.sublist(3).join(' '),
      ));
      if (procs.length >= 8) break;
    }

    // Docker containers
    final containers = <LinuxDockerRow>[];
    for (final l in sections['DOCKER'] ?? const []) {
      final tab = l.indexOf('\t');
      if (tab <= 0) continue;
      containers.add(LinuxDockerRow(
        name: l.substring(0, tab).trim(),
        status: l.substring(tab + 1).trim(),
      ));
      if (containers.length >= 10) break;
    }

    return LinuxMonitorSnapshot(
      timestamp: ts,
      osName: osName,
      kernel: kernel,
      uptimeText: uptimeText,
      loadAvg: loadAvg,
      cpuTotalTicks: cpuTotal,
      cpuIdleTicks: cpuIdle,
      cpuPct: cpuPct,
      memTotalKb: memTotal,
      memUsedKb: memUsed,
      swapTotalKb: swapTotal,
      swapUsedKb: swapUsed,
      disks: disks,
      nics: nics,
      topProcs: procs,
      containers: containers,
    );
  }
}

import 'package:flutter/foundation.dart';

/// Models for v2.1.0 network-engineering benchmark, PMTUD, diff, CLI, Cron & optical tools.

enum BenchProto {
  tcp('tcp', 'TCP'),
  udp('udp', 'UDP');

  const BenchProto(this.wire, this.label);
  final String wire;
  final String label;
}

enum BenchDirection {
  up('up', '上行（发）'),
  down('down', '下行（收）'),
  bidir('bidir', '双向同时');

  const BenchDirection(this.wire, this.label);
  final String wire;
  final String label;
}

class DscpPreset {
  const DscpPreset(this.name, this.dscp, this.desc);
  final String name;
  final int dscp;
  final String desc;
  int get tos => (dscp & 0x3F) << 2;
}

const List<DscpPreset> kDscpPresets = [
  DscpPreset('CS0 (默认)', 0, '尽力而为 (Best Effort)'),
  DscpPreset('AF11', 10, '低丢弃普通业务'),
  DscpPreset('AF21', 18, '关键事务数据'),
  DscpPreset('AF31', 26, '流媒体 / 交互业务'),
  DscpPreset('AF41', 34, '视频会议'),
  DscpPreset('EF', 46, '加速转发 (VoIP / 语音)'),
  DscpPreset('CS6', 48, '网络控制流量'),
];

@immutable
class BenchConfig {
  const BenchConfig({
    required this.host,
    this.port = 5209,
    this.token = '',
    this.proto = BenchProto.tcp,
    this.direction = BenchDirection.up,
    this.streams = 4,
    this.durationSeconds = 10, // 0 = continuous
    this.blockBytes = 131072,
    this.targetMbps = 100.0,
    this.packetBytes = 1400,
    this.dscp = 0,
    this.tcpNoDelay = true,
  });

  final String host;
  final int port;
  final String token;
  final BenchProto proto;
  final BenchDirection direction;
  final int streams;
  final int durationSeconds;
  final int blockBytes;
  final double targetMbps;
  final int packetBytes;
  final int dscp;
  final bool tcpNoDelay;
}

@immutable
class BenchInterval {
  const BenchInterval({
    required this.second,
    this.upMbps = 0,
    this.downMbps = 0,
    this.upBytes = 0,
    this.downBytes = 0,
    this.udpReceived = 0,
    this.udpLost = 0,
    this.udpOutOfOrder = 0,
    this.udpDuplicates = 0,
    this.jitterMs,
    this.retransmits,
    this.cwndText,
    this.label,
  });

  final int second;
  final double upMbps;
  final double downMbps;
  final int upBytes;
  final int downBytes;
  final int udpReceived;
  final int udpLost;
  final int udpOutOfOrder;
  final int udpDuplicates;
  final double? jitterMs;
  final int? retransmits;
  final String? cwndText;
  final String? label;

  double get totalMbps => upMbps + downMbps;
  double get lossPercent {
    final total = udpReceived + udpLost;
    return total <= 0 ? 0.0 : (udpLost / total) * 100.0;
  }
}

@immutable
class BenchSummary {
  const BenchSummary({
    required this.avgUpMbps,
    required this.avgDownMbps,
    required this.minMbps,
    required this.maxMbps,
    required this.p95Mbps,
    required this.totalUpBytes,
    required this.totalDownBytes,
    required this.elapsedSeconds,
    this.udpReceived = 0,
    this.udpLost = 0,
    this.udpOutOfOrder = 0,
    this.udpDuplicates = 0,
    this.jitterMs,
    this.retransmits,
  });

  final double avgUpMbps;
  final double avgDownMbps;
  final double minMbps;
  final double maxMbps;
  final double p95Mbps;
  final int totalUpBytes;
  final int totalDownBytes;
  final double elapsedSeconds;
  final int udpReceived;
  final int udpLost;
  final int udpOutOfOrder;
  final int udpDuplicates;
  final double? jitterMs;
  final int? retransmits;

  double get lossPercent {
    final total = udpReceived + udpLost;
    return total <= 0 ? 0.0 : (udpLost / total) * 100.0;
  }

  int get totalBytes => totalUpBytes + totalDownBytes;
}

@immutable
class BenchSnapshot {
  const BenchSnapshot({
    required this.phase,
    this.progress = 0,
    this.intervals = const [],
    this.summary,
    this.message,
    this.error,
    this.done = false,
  });

  /// `idle` | `connecting` | `running` | `done` | `error`
  final String phase;
  final double progress;
  final List<BenchInterval> intervals;
  final BenchSummary? summary;
  final String? message;
  final String? error;
  final bool done;

  BenchInterval? get latest => intervals.isEmpty ? null : intervals.last;
}

@immutable
class BenchStepResult {
  const BenchStepResult({
    required this.targetMbps,
    required this.achievedMbps,
    required this.lossPercent,
    this.jitterMs,
    required this.passed,
  });

  final double targetMbps;
  final double achievedMbps;
  final double lossPercent;
  final double? jitterMs;
  final bool passed;
}

@immutable
class BenchHistoryItem {
  const BenchHistoryItem({
    required this.id,
    required this.engine,
    required this.target,
    required this.proto,
    required this.direction,
    required this.streams,
    required this.avgUpMbps,
    required this.avgDownMbps,
    required this.p95Mbps,
    required this.totalBytes,
    required this.durationSec,
    required this.timestampIso,
    this.lossPercent,
    this.jitterMs,
    this.retransmits,
    this.latencyMs,
  });

  final String id;
  final String engine; // 'netpulse-v2' | 'iperf3' | 'public'
  final String target;
  final String proto;
  final String direction;
  final int streams;
  final double avgUpMbps;
  final double avgDownMbps;
  final double p95Mbps;
  final int totalBytes;
  final double durationSec;
  final String timestampIso;
  final double? lossPercent;
  final double? jitterMs;
  final int? retransmits;
  final double? latencyMs;

  Map<String, dynamic> toJson() => {
        'id': id,
        'engine': engine,
        'target': target,
        'proto': proto,
        'direction': direction,
        'streams': streams,
        'avgUpMbps': avgUpMbps,
        'avgDownMbps': avgDownMbps,
        'p95Mbps': p95Mbps,
        'totalBytes': totalBytes,
        'durationSec': durationSec,
        'timestampIso': timestampIso,
        if (lossPercent != null) 'lossPercent': lossPercent,
        if (jitterMs != null) 'jitterMs': jitterMs,
        if (retransmits != null) 'retransmits': retransmits,
        if (latencyMs != null) 'latencyMs': latencyMs,
      };

  factory BenchHistoryItem.fromJson(Map<String, dynamic> m) => BenchHistoryItem(
        id: m['id']?.toString() ?? '',
        engine: m['engine']?.toString() ?? 'netpulse-v2',
        target: m['target']?.toString() ?? '',
        proto: m['proto']?.toString() ?? 'TCP',
        direction: m['direction']?.toString() ?? 'up',
        streams: (m['streams'] as num?)?.toInt() ?? 1,
        avgUpMbps: (m['avgUpMbps'] as num?)?.toDouble() ?? 0,
        avgDownMbps: (m['avgDownMbps'] as num?)?.toDouble() ?? 0,
        p95Mbps: (m['p95Mbps'] as num?)?.toDouble() ?? 0,
        totalBytes: (m['totalBytes'] as num?)?.toInt() ?? 0,
        durationSec: (m['durationSec'] as num?)?.toDouble() ?? 0,
        timestampIso: m['timestampIso']?.toString() ?? '',
        lossPercent: (m['lossPercent'] as num?)?.toDouble(),
        jitterMs: (m['jitterMs'] as num?)?.toDouble(),
        retransmits: (m['retransmits'] as num?)?.toInt(),
        latencyMs: (m['latencyMs'] as num?)?.toDouble(),
      );
}

@immutable
class Iperf3Info {
  const Iperf3Info({
    required this.available,
    required this.executable,
    this.version,
    this.rawHeader,
    this.error,
  });

  final bool available;
  final String executable;
  final String? version;
  final String? rawHeader;
  final String? error;
}

@immutable
class Iperf3Config {
  const Iperf3Config({
    required this.host,
    this.executable = 'iperf3',
    this.port = 5201,
    this.proto = BenchProto.tcp,
    this.direction = BenchDirection.up,
    this.streams = 4,
    this.durationSeconds = 10,
    this.omitSeconds = 1,
    this.targetBandwidth = '100M',
    this.lengthBytes,
    this.windowSize,
    this.dscp = 0,
    this.ipv6 = false,
    this.cport,
  });

  final String host;
  final String executable;
  final int port;
  final BenchProto proto;
  final BenchDirection direction;
  final int streams;
  final int durationSeconds;
  final int omitSeconds;
  final String targetBandwidth;
  final int? lengthBytes;
  final String? windowSize;
  final int dscp;
  final bool ipv6;
  final int? cport;
}

@immutable
class PmtudStep {
  const PmtudStep({
    required this.payloadBytes,
    required this.mtuBytes,
    required this.ok,
    this.rttMs,
    this.detail,
  });

  final int payloadBytes;
  final int mtuBytes;
  final bool ok;
  final double? rttMs;
  final String? detail;
}

@immutable
class PmtudResult {
  const PmtudResult({
    required this.host,
    required this.isIpv6,
    required this.steps,
    this.mtu,
    this.mss,
    this.hint,
    this.error,
    this.done = false,
  });

  final String host;
  final bool isIpv6;
  final List<PmtudStep> steps;
  final int? mtu;
  final int? mss;
  final String? hint;
  final String? error;
  final bool done;
}

enum DiffKind { equal, added, removed }

@immutable
class DiffLine {
  const DiffLine({
    required this.kind,
    required this.text,
    this.leftLine,
    this.rightLine,
  });

  final DiffKind kind;
  final String text;
  final int? leftLine;
  final int? rightLine;
}

@immutable
class CliEntry {
  const CliEntry({
    required this.category,
    required this.task,
    required this.commands,
    this.note,
    this.risk = 'read',
    this.id,
    this.isCustom = false,
  });

  final String category;
  final String task;

  /// Keys: `cisco`, `huawei`, `h3c`, `ruijie`, `juniper`, `linux`,
  /// `usg`, `secpath`, `hillstone`, `sangfor`.
  final Map<String, String> commands;
  final String? note;

  /// `'read'` (只读巡检) | `'config'` (变更配置) | `'danger'` (高危操作).
  final String risk;
  final String? id;
  final bool isCustom;

  String get stableKey => id ?? '$category::$task';

  Map<String, dynamic> toJson() => {
        if (id != null) 'id': id,
        'category': category,
        'task': task,
        'risk': risk,
        'commands': commands,
        if (note != null && note!.isNotEmpty) 'note': note,
      };

  factory CliEntry.fromJson(Map<String, dynamic> m) {
    final rawCmds = m['commands'];
    final cmds = <String, String>{};
    if (rawCmds is Map) {
      for (final e in rawCmds.entries) {
        final v = e.value?.toString().trim() ?? '';
        if (v.isNotEmpty) cmds[e.key.toString()] = v;
      }
    }
    final r = m['risk']?.toString() ?? 'read';
    return CliEntry(
      id: m['id']?.toString(),
      category: m['category']?.toString().trim().isNotEmpty == true
          ? m['category'].toString().trim()
          : '基础与系统',
      task: m['task']?.toString().trim() ?? '自定义命令',
      commands: cmds,
      note: m['note']?.toString().trim().isNotEmpty == true ? m['note'].toString().trim() : null,
      risk: (r == 'config' || r == 'danger') ? r : 'read',
      isCustom: true,
    );
  }
}

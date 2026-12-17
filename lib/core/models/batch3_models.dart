import 'package:flutter/foundation.dart';

import 'network_models.dart';

@immutable
class SpeedtestProgress {
  const SpeedtestProgress({
    required this.phase,
    required this.progress,
    this.latencyMs,
    this.jitterMs,
    this.downloadMbps,
    this.uploadMbps,
    this.currentMbps,
    this.totalBytes = 0,
    this.samplesMbps = const [],
    this.error,
    this.done = false,
  });

  /// `idle` | `latency` | `download` | `upload` | `done` | `error`
  final String phase;
  final double progress;
  final double? latencyMs;
  final double? jitterMs;
  final double? downloadMbps;
  final double? uploadMbps;
  final double? currentMbps;
  final int totalBytes;
  final List<double> samplesMbps;
  final String? error;
  final bool done;
}

@immutable
class SocketMessage {
  const SocketMessage({
    required this.direction,
    required this.timestamp,
    required this.bytes,
    this.note,
  });

  /// `tx` | `rx` | `sys`
  final String direction;
  final DateTime timestamp;
  final Uint8List bytes;
  final String? note;
}

@immutable
class MonitorTarget {
  const MonitorTarget({
    required this.id,
    required this.name,
    required this.host,
    required this.mode,
    this.port = 443,
    this.enabled = true,
  });

  final String id;
  final String name;
  final String host;
  final ProbeMode mode;
  final int port;
  final bool enabled;

  String get displayEndpoint =>
      mode == ProbeMode.tcping ? '$host:$port' : host;

  MonitorTarget copyWith({
    String? name,
    String? host,
    ProbeMode? mode,
    int? port,
    bool? enabled,
  }) =>
      MonitorTarget(
        id: id,
        name: name ?? this.name,
        host: host ?? this.host,
        mode: mode ?? this.mode,
        port: port ?? this.port,
        enabled: enabled ?? this.enabled,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'host': host,
        'mode': mode.name,
        'port': port,
        'enabled': enabled,
      };

  factory MonitorTarget.fromJson(Map<String, dynamic> m) => MonitorTarget(
        id: m['id']?.toString() ?? '',
        name: m['name']?.toString() ?? '',
        host: m['host']?.toString() ?? '',
        mode: m['mode'] == 'tcping' ? ProbeMode.tcping : ProbeMode.ping,
        port: (m['port'] is int) ? m['port'] as int : int.tryParse('${m['port']}') ?? 443,
        enabled: m['enabled'] != false,
      );
}

@immutable
class MonitorState {
  const MonitorState({
    this.status,
    this.lastRttMs,
    this.totalChecks = 0,
    this.failedChecks = 0,
    this.history = const [],
    this.lastChecked,
  });

  final ProbeStatus? status;
  final double? lastRttMs;
  final int totalChecks;
  final int failedChecks;
  /// Last 24 check statuses for status sparkline bars
  final List<ProbeStatus> history;
  final DateTime? lastChecked;

  double get uptimePercent =>
      totalChecks == 0 ? 100.0 : ((totalChecks - failedChecks) / totalChecks) * 100.0;
}

@immutable
class MonitorEvent {
  const MonitorEvent({
    required this.timestamp,
    required this.targetName,
    required this.isDown,
    required this.message,
  });

  final DateTime timestamp;
  final String targetName;
  final bool isDown;
  final String message;
}

@immutable
class ArpAnomaly {
  const ArpAnomaly({
    required this.severity,
    required this.title,
    required this.detail,
  });

  /// `err` (IP conflict / spoofing / gateway MAC changed) | `warn` (multi-IP shares MAC)
  final String severity;
  final String title;
  final String detail;
}

@immutable
class WifiInfo {
  const WifiInfo({
    this.ssid,
    this.bssid,
    this.signalPercent,
    this.rssiDbm,
    this.noiseDbm,
    this.channel,
    this.band,
    this.phyMode,
    this.rxRateMbps,
    this.txRateMbps,
    this.security,
    this.note,
    this.sampledAt,
  });

  final String? ssid;
  final String? bssid;
  final int? signalPercent;
  final int? rssiDbm;
  final int? noiseDbm;
  final String? channel;
  final String? band;
  final String? phyMode;
  final String? rxRateMbps;
  final String? txRateMbps;
  final String? security;
  final String? note;
  final DateTime? sampledAt;

  /// Unified 0..100 signal quality score.
  int? get qualityPercent {
    if (signalPercent != null) return signalPercent!.clamp(0, 100);
    if (rssiDbm == null) return null;
    if (rssiDbm! >= -50) return 100;
    if (rssiDbm! <= -100) return 0;
    return ((rssiDbm! + 100) * 2).clamp(0, 100);
  }

  String get qualityLabel {
    final q = qualityPercent;
    if (q == null) return '未知';
    if (q >= 80) return '极佳';
    if (q >= 60) return '良好';
    if (q >= 40) return '一般';
    return '较弱';
  }
}

@immutable
class JwtDecoded {
  const JwtDecoded({
    required this.headerJson,
    required this.payloadJson,
    required this.signature,
    this.issuedAt,
    this.notBefore,
    this.expiresAt,
    this.error,
  });

  final String headerJson;
  final String payloadJson;
  final String signature;
  final DateTime? issuedAt;
  final DateTime? notBefore;
  final DateTime? expiresAt;
  final String? error;

  bool get isExpired => expiresAt != null && expiresAt!.isBefore(DateTime.now());
}

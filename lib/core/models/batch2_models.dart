import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'network_models.dart';

@immutable
class TraceHop {
  const TraceHop({
    required this.hop,
    this.ip,
    this.hostname,
    this.rttsMs = const [],
    this.recentSamples = const [],
    this.alternateIps = const [],
    this.sent = 0,
    this.lost = 0,
    this.geo,
    this.asn,
    this.flag,
    this.isTarget = false,
  });

  final int hop;
  final String? ip;
  final String? hostname;
  final List<double> rttsMs;

  /// Ordered recent probe outcomes (capped at 30); `null` indicates packet loss.
  final List<double?> recentSamples;

  /// Distinct alternate responder IPs observed at this same hop TTL (ECMP).
  final List<String> alternateIps;
  final int sent;
  final int lost;
  final String? geo;
  final String? asn;
  final String? flag;
  final bool isTarget;

  bool get isTimeout => ip == null || ip!.isEmpty;
  double get lossPercent => sent == 0 ? 0 : (lost / sent) * 100.0;
  double? get lastMs => rttsMs.isEmpty ? null : rttsMs.last;
  double? get avgMs =>
      rttsMs.isEmpty ? null : rttsMs.reduce((a, b) => a + b) / rttsMs.length;
  double? get bestMs =>
      rttsMs.isEmpty ? null : rttsMs.reduce((a, b) => a < b ? a : b);
  double? get worstMs =>
      rttsMs.isEmpty ? null : rttsMs.reduce((a, b) => a > b ? a : b);
  double? get p50Ms => percentile(50);
  double? get p95Ms => percentile(95);
  double? get p99Ms => percentile(99);

  /// Linearly interpolated percentile over [rttsMs] where [p] is in `[0, 100]`.
  double? percentile(double p) {
    if (rttsMs.isEmpty) return null;
    if (rttsMs.length == 1) return rttsMs.first;
    final sorted = List<double>.from(rttsMs)..sort();
    final clamped = p.clamp(0.0, 100.0);
    final pos = (clamped / 100.0) * (sorted.length - 1);
    final lo = pos.floor();
    final hi = pos.ceil();
    if (lo == hi) return sorted[lo];
    final frac = pos - lo;
    return sorted[lo] + (sorted[hi] - sorted[lo]) * frac;
  }

  double? get stdevMs {
    if (rttsMs.isEmpty) return null;
    if (rttsMs.length == 1) return 0.0;
    final mean = avgMs!;
    var sumSq = 0.0;
    for (final v in rttsMs) {
      final d = v - mean;
      sumSq += d * d;
    }
    return math.sqrt(sumSq / rttsMs.length);
  }

  TraceHop copyWith({
    String? ip,
    String? hostname,
    List<double>? rttsMs,
    List<double?>? recentSamples,
    List<String>? alternateIps,
    int? sent,
    int? lost,
    String? geo,
    String? asn,
    String? flag,
    bool clearFlag = false,
    bool? isTarget,
  }) {
    return TraceHop(
      hop: hop,
      ip: ip ?? this.ip,
      hostname: hostname ?? this.hostname,
      rttsMs: rttsMs ?? this.rttsMs,
      recentSamples: recentSamples ?? this.recentSamples,
      alternateIps: alternateIps ?? this.alternateIps,
      sent: sent ?? this.sent,
      lost: lost ?? this.lost,
      geo: geo ?? this.geo,
      asn: asn ?? this.asn,
      flag: clearFlag ? null : (flag ?? this.flag),
      isTarget: isTarget ?? this.isTarget,
    );
  }
}

@immutable
class BatchTargetGroup {
  const BatchTargetGroup({
    required this.id,
    required this.name,
    required this.mode,
    required this.targets,
  });

  final String id;
  final String name;
  final ProbeMode mode;
  final List<String> targets;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'mode': mode.name,
        'targets': targets,
      };

  factory BatchTargetGroup.fromJson(Map<String, dynamic> m) => BatchTargetGroup(
        id: m['id']?.toString() ?? '',
        name: m['name']?.toString() ?? '未命名分组',
        mode: m['mode'] == 'tcping' ? ProbeMode.tcping : ProbeMode.ping,
        targets: (m['targets'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .where((e) => e.trim().isNotEmpty)
            .toList(),
      );
}

@immutable
class BatchProbeResult {
  const BatchProbeResult({
    required this.target,
    required this.mode,
    required this.status,
    required this.checkedAt,
    this.resolvedIp,
    this.rttMs,
    this.dnsMs,
    this.message,
  });

  final String target;
  final ProbeMode mode;
  final ProbeStatus status;
  final DateTime checkedAt;
  final String? resolvedIp;
  final double? rttMs;
  final double? dnsMs;
  final String? message;

  bool get isUp => status == ProbeStatus.ok;
}

@immutable
class ProxyTestResult {
  const ProxyTestResult({
    required this.protocol,
    required this.host,
    required this.port,
    required this.reachable,
    this.handshakeMs,
    this.targetMs,
    this.targetStatusCode,
    this.exitIp,
    this.exitLocation,
    this.error,
  });

  final String protocol;
  final String host;
  final int port;
  final bool reachable;
  final int? handshakeMs;
  final int? targetMs;
  final int? targetStatusCode;
  final String? exitIp;
  final String? exitLocation;
  final String? error;
}

@immutable
class DiscoveredService {
  const DiscoveredService({
    required this.protocol,
    required this.name,
    required this.serviceType,
    this.ip,
    this.host,
    this.port,
    this.detail,
  });

  /// `mDNS` | `SSDP`
  final String protocol;
  final String name;
  final String serviceType;
  final String? ip;
  final String? host;
  final int? port;
  final String? detail;

  String get uniqueKey => '$protocol|$serviceType|$name|${ip ?? host ?? ""}|${port ?? 0}';
}

@immutable
class SubnetPortHit {
  const SubnetPortHit({
    required this.ip,
    required this.port,
    required this.service,
    this.rttMs,
    this.banner,
  });

  final String ip;
  final int port;
  final String service;
  final int? rttMs;
  final String? banner;
}

@immutable
class HostEntry {
  const HostEntry({
    required this.lineNumber,
    required this.ip,
    required this.hostnames,
    required this.enabled,
    this.comment,
  });

  final int lineNumber;
  final String ip;
  final List<String> hostnames;
  final bool enabled;
  final String? comment;
}

@immutable
class SystemProxyInfo {
  const SystemProxyInfo({
    this.httpEnabled = false,
    this.httpProxy,
    this.httpsEnabled = false,
    this.httpsProxy,
    this.socksEnabled = false,
    this.socksProxy,
    this.pacEnabled = false,
    this.pacUrl,
    this.bypass = const [],
    this.raw = '',
    this.note,
  });

  final bool httpEnabled;
  final String? httpProxy;
  final bool httpsEnabled;
  final String? httpsProxy;
  final bool socksEnabled;
  final String? socksProxy;
  final bool pacEnabled;
  final String? pacUrl;
  final List<String> bypass;
  final String raw;
  final String? note;

  bool get anyEnabled => httpEnabled || httpsEnabled || socksEnabled || pacEnabled;
}

@immutable
class ArpEntry {
  const ArpEntry({
    required this.ip,
    required this.mac,
    required this.isIpv6,
    this.vendor,
    this.hostname,
  });

  final String ip;
  final String mac;
  final bool isIpv6;
  final String? vendor;
  final String? hostname;
}

@immutable
class TrafficCounter {
  const TrafficCounter({
    required this.timestamp,
    required this.rxBytes,
    required this.txBytes,
    required this.source,
  });

  final DateTime timestamp;
  final int rxBytes;
  final int txBytes;
  final String source;
}

@immutable
class TrafficSample {
  const TrafficSample({
    required this.timestamp,
    required this.rxBytesPerSec,
    required this.txBytesPerSec,
    required this.sessionRxBytes,
    required this.sessionTxBytes,
  });

  final DateTime timestamp;
  final double rxBytesPerSec;
  final double txBytesPerSec;
  final int sessionRxBytes;
  final int sessionTxBytes;
}

@immutable
class RouteChange {
  const RouteChange({required this.before, required this.after});
  final RouteEntry before;
  final RouteEntry after;
}

@immutable
class RouteDiffResult {
  const RouteDiffResult({
    required this.snapshotAt,
    required this.added,
    required this.removed,
    required this.changed,
  });

  final DateTime snapshotAt;
  final List<RouteEntry> added;
  final List<RouteEntry> removed;
  final List<RouteChange> changed;

  bool get hasChanges => added.isNotEmpty || removed.isNotEmpty || changed.isNotEmpty;
  int get totalChanges => added.length + removed.length + changed.length;
}

import 'package:flutter/foundation.dart';

import 'network_models.dart';

/// Models for v2.2.0 device inspection & monitoring suite:
/// SNMP v1/v2c, Syslog receiver, IP asset matrix + snapshot diff, batch SSL, TWAMP-Light.

// ==================== SNMP v1 / v2c / v3 ====================

enum SnmpVersion {
  v1(0, 'SNMPv1'),
  v2c(1, 'SNMPv2c'),
  v3(3, 'SNMPv3');

  const SnmpVersion(this.wire, this.label);
  final int wire;
  final String label;
}

enum SnmpV3SecurityLevel {
  noAuthNoPriv('noAuthNoPriv', '无认证无加密'),
  authNoPriv('authNoPriv', '仅认证 (Auth)'),
  authPriv('authPriv', '认证+加密 (AuthPriv)');

  const SnmpV3SecurityLevel(this.wire, this.label);
  final String wire;
  final String label;

  bool get usesAuth => this != noAuthNoPriv;
  bool get usesPriv => this == authPriv;
}

enum SnmpV3AuthProtocol {
  md5('MD5'),
  sha1('SHA-1'),
  sha256('SHA-256');

  const SnmpV3AuthProtocol(this.label);
  final String label;
}

enum SnmpV3PrivProtocol {
  aes128('AES-128');

  const SnmpV3PrivProtocol(this.label);
  final String label;
}

/// Session-only SNMPv3 USM credentials (never persisted to SharedPreferences).
@immutable
class SnmpV3Credentials {
  const SnmpV3Credentials({
    required this.username,
    this.securityLevel = SnmpV3SecurityLevel.authPriv,
    this.authProtocol = SnmpV3AuthProtocol.sha256,
    this.authPassphrase = '',
    this.privProtocol = SnmpV3PrivProtocol.aes128,
    this.privPassphrase = '',
    this.contextName = '',
  });

  final String username;
  final SnmpV3SecurityLevel securityLevel;
  final SnmpV3AuthProtocol authProtocol;
  final String authPassphrase;
  final SnmpV3PrivProtocol privProtocol;
  final String privPassphrase;
  final String contextName;
}

enum SnmpValueType {
  integer,
  octetString,
  nullValue,
  oid,
  ipAddress,
  counter32,
  gauge32,
  timeTicks,
  opaque,
  counter64,
  noSuchObject,
  noSuchInstance,
  endOfMibView,
  unknown,
}

@immutable
class SnmpVarBind {
  const SnmpVarBind({
    required this.oid,
    required this.type,
    required this.displayValue,
    this.intValue,
    this.bigIntValue,
    this.bytesValue,
    this.stringValue,
  });

  final String oid;
  final SnmpValueType type;
  final String displayValue;
  final int? intValue;
  final BigInt? bigIntValue;
  final Uint8List? bytesValue;
  final String? stringValue;

  bool get isException =>
      type == SnmpValueType.noSuchObject ||
      type == SnmpValueType.noSuchInstance ||
      type == SnmpValueType.endOfMibView;

  String get typeLabel => switch (type) {
        SnmpValueType.integer => 'INTEGER',
        SnmpValueType.octetString => 'STRING',
        SnmpValueType.nullValue => 'NULL',
        SnmpValueType.oid => 'OID',
        SnmpValueType.ipAddress => 'IpAddress',
        SnmpValueType.counter32 => 'Counter32',
        SnmpValueType.gauge32 => 'Gauge32',
        SnmpValueType.timeTicks => 'TimeTicks',
        SnmpValueType.opaque => 'Opaque',
        SnmpValueType.counter64 => 'Counter64',
        SnmpValueType.noSuchObject => 'noSuchObject',
        SnmpValueType.noSuchInstance => 'noSuchInstance',
        SnmpValueType.endOfMibView => 'endOfMibView',
        SnmpValueType.unknown => 'UNKNOWN',
      };
}

@immutable
class SnmpSystemInfo {
  const SnmpSystemInfo({
    this.descr,
    this.objectId,
    this.upTimeTicks,
    this.upTimeText,
    this.contact,
    this.name,
    this.location,
  });

  final String? descr;
  final String? objectId;
  final int? upTimeTicks;
  final String? upTimeText;
  final String? contact;
  final String? name;
  final String? location;
}

@immutable
class SnmpInterface {
  const SnmpInterface({
    required this.index,
    required this.descr,
    this.name,
    this.alias,
    this.mtu,
    this.speedBps = 0,
    this.highSpeedMbps,
    this.mac,
    this.adminStatus = 0,
    this.operStatus = 0,
    this.inOctets,
    this.outOctets,
    this.inErrors = 0,
    this.inDiscards = 0,
    this.outErrors = 0,
    this.outDiscards = 0,
    this.is64Bit = false,
    this.rxMbps,
    this.txMbps,
    this.deltaErrors,
    this.deltaDiscards,
  });

  final int index;
  final String descr;
  final String? name;
  final String? alias;
  final int? mtu;
  final int speedBps;
  final int? highSpeedMbps;
  final String? mac;
  /// 1=up, 2=down, 3=testing
  final int adminStatus;
  /// 1=up, 2=down, 3=testing, 4=unknown, 5=dormant, 6=notPresent, 7=lowerLayerDown
  final int operStatus;
  final BigInt? inOctets;
  final BigInt? outOctets;
  final int inErrors;
  final int inDiscards;
  final int outErrors;
  final int outDiscards;
  final bool is64Bit;
  final double? rxMbps;
  final double? txMbps;
  final int? deltaErrors;
  final int? deltaDiscards;

  String get displayName => (name != null && name!.isNotEmpty) ? name! : (descr.isNotEmpty ? descr : 'if#$index');
  bool get isUp => operStatus == 1;
  bool get isAdminDown => adminStatus == 2;
  int get totalErrors => inErrors + outErrors;
  int get totalDiscards => inDiscards + outDiscards;

  double get effectiveSpeedMbps {
    if (highSpeedMbps != null && highSpeedMbps! > 0) return highSpeedMbps!.toDouble();
    if (speedBps > 0) return speedBps / 1e6;
    return 0;
  }

  String get speedLabel {
    final m = effectiveSpeedMbps;
    if (m <= 0) return '—';
    if (m >= 1000) {
      final g = m / 1000.0;
      return '${g == g.roundToDouble() ? g.toInt() : g.toStringAsFixed(1)}G';
    }
    return '${m.round()}M';
  }

  String get operLabel => switch (operStatus) {
        1 => 'UP',
        2 => isAdminDown ? 'ADM-DN' : 'DOWN',
        3 => 'TEST',
        5 => 'DORM',
        6 => 'ABSENT',
        7 => 'LL-DN',
        _ => 'UNK',
      };

  double? get utilizationPct {
    final cap = effectiveSpeedMbps;
    if (cap <= 0 || (rxMbps == null && txMbps == null)) return null;
    final peak = (rxMbps ?? 0) >= (txMbps ?? 0) ? (rxMbps ?? 0) : (txMbps ?? 0);
    return (peak / cap) * 100.0;
  }

  SnmpInterface copyWithRates({
    double? rxMbps,
    double? txMbps,
    int? deltaErrors,
    int? deltaDiscards,
  }) {
    return SnmpInterface(
      index: index,
      descr: descr,
      name: name,
      alias: alias,
      mtu: mtu,
      speedBps: speedBps,
      highSpeedMbps: highSpeedMbps,
      mac: mac,
      adminStatus: adminStatus,
      operStatus: operStatus,
      inOctets: inOctets,
      outOctets: outOctets,
      inErrors: inErrors,
      inDiscards: inDiscards,
      outErrors: outErrors,
      outDiscards: outDiscards,
      is64Bit: is64Bit,
      rxMbps: rxMbps,
      txMbps: txMbps,
      deltaErrors: deltaErrors,
      deltaDiscards: deltaDiscards,
    );
  }
}

@immutable
class SnmpPollResult {
  const SnmpPollResult({
    required this.host,
    required this.port,
    required this.version,
    required this.timestamp,
    required this.elapsedMs,
    required this.system,
    required this.interfaces,
    this.used64Bit = false,
  });

  final String host;
  final int port;
  final SnmpVersion version;
  final DateTime timestamp;
  final int elapsedMs;
  final SnmpSystemInfo system;
  final List<SnmpInterface> interfaces;
  final bool used64Bit;
}

@immutable
class SnmpOidPreset {
  const SnmpOidPreset({
    required this.vendor,
    required this.label,
    required this.oid,
    required this.walk,
    this.note,
  });

  final String vendor;
  final String label;
  final String oid;
  final bool walk;
  final String? note;
}

const List<SnmpOidPreset> kSnmpOidPresets = [
  SnmpOidPreset(vendor: '通用', label: '系统信息 (system)', oid: '1.3.6.1.2.1.1', walk: true),
  SnmpOidPreset(vendor: '通用', label: '接口名称 (ifName)', oid: '1.3.6.1.2.1.31.1.1.1.1', walk: true),
  SnmpOidPreset(vendor: '通用', label: '接口描述 (ifAlias)', oid: '1.3.6.1.2.1.31.1.1.1.18', walk: true),
  SnmpOidPreset(vendor: '通用', label: '主机处理器负载 (hrProcessorLoad)', oid: '1.3.6.1.2.1.25.3.3.1.2', walk: true),
  SnmpOidPreset(vendor: '通用', label: 'IPv4 地址表 (ipAdEntAddr)', oid: '1.3.6.1.2.1.4.20.1.1', walk: true),
  SnmpOidPreset(vendor: 'Cisco', label: 'CPU 1 分钟 (cpmCPUTotal1minRev)', oid: '1.3.6.1.4.1.9.9.109.1.1.1.1.7', walk: true),
  SnmpOidPreset(vendor: 'Cisco', label: '内存池已用 (ciscoMemoryPoolUsed)', oid: '1.3.6.1.4.1.9.9.48.1.1.1.5', walk: true),
  SnmpOidPreset(vendor: 'Huawei', label: '板卡 CPU (hwEntityCpuUsage)', oid: '1.3.6.1.4.1.2011.5.25.31.1.1.1.1.5', walk: true),
  SnmpOidPreset(vendor: 'Huawei', label: '板卡内存 (hwEntityMemUsage)', oid: '1.3.6.1.4.1.2011.5.25.31.1.1.1.1.7', walk: true),
  SnmpOidPreset(vendor: 'Huawei', label: '板卡温度 (hwEntityTemperature)', oid: '1.3.6.1.4.1.2011.5.25.31.1.1.1.1.11', walk: true),
  SnmpOidPreset(vendor: 'H3C', label: 'CPU (hh3cEntityExtCpuUsage)', oid: '1.3.6.1.4.1.25506.2.6.1.1.1.1.6', walk: true),
  SnmpOidPreset(vendor: 'H3C', label: '内存 (hh3cEntityExtMemUsage)', oid: '1.3.6.1.4.1.25506.2.6.1.1.1.1.8', walk: true),
  SnmpOidPreset(vendor: 'Juniper', label: 'RE CPU (jnxOperatingCPU)', oid: '1.3.6.1.4.1.2636.3.1.13.1.8', walk: true),
  SnmpOidPreset(vendor: 'Linux', label: 'UCD 负载 (laLoad)', oid: '1.3.6.1.4.1.2021.10.1.3', walk: true),
  SnmpOidPreset(vendor: 'Linux', label: 'UCD 内存 (memory)', oid: '1.3.6.1.4.1.2021.4', walk: true),
];

// ==================== Syslog ====================

const List<String> kSyslogSeverityLabels = [
  'EMERG', // 0
  'ALERT', // 1
  'CRIT', // 2
  'ERR', // 3
  'WARN', // 4
  'NOTICE', // 5
  'INFO', // 6
  'DEBUG', // 7
];

const List<String> kSyslogSeverityCn = [
  '紧急',
  '警报',
  '严重',
  '错误',
  '告警',
  '通知',
  '信息',
  '调试',
];

const List<String> kSyslogFacilityLabels = [
  'kern', 'user', 'mail', 'daemon', 'auth', 'syslog', 'lpr', 'news',
  'uucp', 'cron', 'authpriv', 'ftp', 'ntp', 'audit', 'alert', 'clock',
  'local0', 'local1', 'local2', 'local3', 'local4', 'local5', 'local6', 'local7',
];

@immutable
class SyslogEntry {
  const SyslogEntry({
    required this.id,
    required this.receivedAt,
    required this.transport,
    required this.sourceIp,
    required this.sourcePort,
    required this.raw,
    required this.format,
    required this.facility,
    required this.severity,
    this.timestampText,
    this.hostname,
    this.appName,
    this.procId,
    this.msgId,
    this.structuredData,
    required this.message,
  });

  final int id;
  final DateTime receivedAt;
  final String transport; // 'UDP' | 'TCP'
  final String sourceIp;
  final int sourcePort;
  final String raw;
  final String format; // 'RFC5424' | 'RFC3164' | 'RAW'
  final int facility; // 0..23
  final int severity; // 0..7
  final String? timestampText;
  final String? hostname;
  final String? appName;
  final String? procId;
  final String? msgId;
  final String? structuredData;
  final String message;

  String get severityLabel =>
      (severity >= 0 && severity < kSyslogSeverityLabels.length) ? kSyslogSeverityLabels[severity] : 'UNK';
  String get facilityLabel =>
      (facility >= 0 && facility < kSyslogFacilityLabels.length) ? kSyslogFacilityLabels[facility] : 'f$facility';
}

// ==================== IP Asset Matrix & Snapshot Diff ====================

@immutable
class IpMatrixTarget {
  const IpMatrixTarget({
    required this.ip,
    this.label = '',
    this.group = '',
  });

  final String ip;
  final String label;
  final String group;
}

@immutable
class IpMatrixEntry {
  const IpMatrixEntry({
    required this.ip,
    this.label = '',
    this.group = '',
    this.status = 'pending', // 'pending' | 'online' | 'offline'
    this.rttMs,
    this.openPorts = const [],
    this.pingOk = false,
  });

  final String ip;
  final String label;
  final String group;
  final String status;
  final double? rttMs;
  final List<int> openPorts;
  final bool pingOk;

  bool get isOnline => status == 'online';
  bool get isOffline => status == 'offline';

  Map<String, dynamic> toJson() => {
        'ip': ip,
        if (label.isNotEmpty) 'label': label,
        if (group.isNotEmpty) 'group': group,
        'status': status,
        if (rttMs != null) 'rttMs': double.parse(rttMs!.toStringAsFixed(2)),
        if (openPorts.isNotEmpty) 'openPorts': openPorts,
        if (pingOk) 'pingOk': true,
      };

  factory IpMatrixEntry.fromJson(Map<String, dynamic> m) => IpMatrixEntry(
        ip: m['ip']?.toString() ?? '',
        label: m['label']?.toString() ?? '',
        group: m['group']?.toString() ?? '',
        status: m['status']?.toString() ?? 'offline',
        rttMs: (m['rttMs'] as num?)?.toDouble(),
        openPorts: (m['openPorts'] as List?)?.map((e) => (e as num).toInt()).toList() ?? const [],
        pingOk: m['pingOk'] == true,
      );
}

@immutable
class IpMatrixSnapshot {
  const IpMatrixSnapshot({
    required this.id,
    required this.name,
    required this.source,
    required this.createdAtIso,
    required this.ports,
    required this.entries,
  });

  final String id;
  final String name;
  final String source;
  final String createdAtIso;
  final List<int> ports;
  final List<IpMatrixEntry> entries;

  int get onlineCount => entries.where((e) => e.isOnline).length;
  int get totalCount => entries.length;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'source': source,
        'createdAtIso': createdAtIso,
        'ports': ports,
        'entries': entries.map((e) => e.toJson()).toList(),
      };

  factory IpMatrixSnapshot.fromJson(Map<String, dynamic> m) => IpMatrixSnapshot(
        id: m['id']?.toString() ?? '',
        name: m['name']?.toString() ?? '',
        source: m['source']?.toString() ?? '',
        createdAtIso: m['createdAtIso']?.toString() ?? '',
        ports: (m['ports'] as List?)?.map((e) => (e as num).toInt()).toList() ?? const [],
        entries: (m['entries'] as List?)
                ?.whereType<Map<String, dynamic>>()
                .map(IpMatrixEntry.fromJson)
                .toList() ??
            const [],
      );
}

enum IpMatrixDiffKind { added, removed, portsChanged, unchanged }

@immutable
class IpMatrixDiffRow {
  const IpMatrixDiffRow({
    required this.ip,
    required this.label,
    required this.kind,
    this.before,
    this.after,
    this.addedPorts = const [],
    this.removedPorts = const [],
  });

  final String ip;
  final String label;
  final IpMatrixDiffKind kind;
  final IpMatrixEntry? before;
  final IpMatrixEntry? after;
  final List<int> addedPorts;
  final List<int> removedPorts;
}

// ==================== Batch SSL ====================

@immutable
class SslBatchTarget {
  const SslBatchTarget({
    required this.raw,
    required this.host,
    this.port = 443,
    this.connectIp,
    this.label,
  });

  final String raw;
  final String host;
  final int port;
  final String? connectIp;
  final String? label;

  String get displayTarget => port == 443 ? host : '$host:$port';
}

@immutable
class SslBatchItem {
  const SslBatchItem({
    required this.target,
    required this.status, // 'pending' | 'ok' | 'warn' | 'crit' | 'error'
    this.cert,
    this.error,
  });

  final SslBatchTarget target;
  final String status;
  final SslCertInfo? cert;
  final String? error;
}

// ==================== TWAMP-Light (RFC 5357) ====================

@immutable
class TwampSample {
  const TwampSample({
    required this.seq,
    required this.ok,
    this.rttMs,
    this.reflectorProcMs,
    this.forwardEstMs,
    this.reverseEstMs,
    this.senderTtl,
    this.message,
  });

  final int seq;
  final bool ok;
  final double? rttMs;
  final double? reflectorProcMs;
  final double? forwardEstMs;
  final double? reverseEstMs;
  final int? senderTtl;
  final String? message;
}

@immutable
class TwampSummary {
  const TwampSummary({
    required this.sent,
    required this.received,
    required this.lossPercent,
    this.minRttMs,
    this.avgRttMs,
    this.maxRttMs,
    this.jitterMs,
    this.avgReflectorProcMs,
  });

  final int sent;
  final int received;
  final double lossPercent;
  final double? minRttMs;
  final double? avgRttMs;
  final double? maxRttMs;
  final double? jitterMs;
  final double? avgReflectorProcMs;
}

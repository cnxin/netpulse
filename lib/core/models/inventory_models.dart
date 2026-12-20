import 'package:flutter/foundation.dart';

/// Models for v2.6.0 Unified Device Assets Inventory & Local Config Snapshot Library.
///
/// Security invariant: neither [DeviceAsset] nor [ConfigSnapshot] ever stores
/// plaintext SSH passwords, private keys, or SNMP community strings.

const List<(String id, String label)> kAssetVendors = [
  ('generic', '通用 / 未指定'),
  ('huawei', '华为 VRP'),
  ('h3c', '华三 Comware'),
  ('cisco', '思科 IOS / NX-OS'),
  ('ruijie', '锐捷 RGOS'),
  ('juniper', 'Juniper Junos'),
  ('usg', '华为 USG 防火墙'),
  ('secpath', '华三 SecPath'),
  ('hillstone', '山石 StoneOS'),
  ('sangfor', '深信服 NGAF'),
  ('mikrotik', 'MikroTik RouterOS'),
  ('linux', 'Linux 服务器'),
  ('windows', 'Windows 主机'),
];

const List<(String id, String label)> kAssetRoles = [
  ('switch', '交换机'),
  ('router', '路由器'),
  ('firewall', '防火墙'),
  ('server', '服务器'),
  ('ap', '无线 AP / AC'),
  ('gateway', '网关 / 出口'),
  ('other', '其他设备'),
];

String assetVendorLabel(String id) {
  for (final e in kAssetVendors) {
    if (e.$1 == id) return e.$2;
  }
  return id.isEmpty ? '未指定' : id;
}

String assetRoleLabel(String id) {
  for (final e in kAssetRoles) {
    if (e.$1 == id) return e.$2;
  }
  return id.isEmpty ? '其他设备' : id;
}

/// Default non-destructive command to display running configuration for a vendor.
String snapshotCommandForVendor(String vendor) => switch (vendor) {
      'huawei' || 'usg' => 'display current-configuration',
      'h3c' || 'secpath' => 'display current-configuration',
      'cisco' || 'ruijie' => 'show running-config',
      'juniper' => 'show configuration | display set',
      'hillstone' => 'show configuration',
      'sangfor' => 'show running-config',
      'mikrotik' => '/export terse',
      'linux' => 'ip -br addr && echo "---" && ip route',
      _ => 'show running-config',
    };

/// Normalizes a device identifier so snapshots group cleanly across pages.
String normalizeDeviceKey(String raw) {
  final cleaned = raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '_');
  return cleaned.isEmpty ? 'unnamed' : cleaned;
}

@immutable
class DeviceAsset {
  const DeviceAsset({
    required this.id,
    required this.name,
    required this.host,
    this.group = '默认分组',
    this.vendor = 'generic',
    this.role = 'switch',
    this.tags = const [],
    this.mac = '',
    this.sshPort = 22,
    this.telnetPort = 23,
    this.snmpPort = 161,
    this.rdpPort = 3389,
    this.linkedTerminalProfileId,
    this.note = '',
    required this.updatedAtIso,
  });

  final String id;
  final String name;
  final String host;
  final String group;
  final String vendor;
  final String role;
  final List<String> tags;
  final String mac;
  final int sshPort;
  final int telnetPort;
  final int snmpPort;
  final int rdpPort;
  final String? linkedTerminalProfileId;
  final String note; // non-secret operational note only
  final String updatedAtIso;

  String get displayName => name.trim().isEmpty ? host : name.trim();
  String get deviceKey => normalizeDeviceKey(host.isNotEmpty ? host : name);

  DeviceAsset copyWith({
    String? id,
    String? name,
    String? host,
    String? group,
    String? vendor,
    String? role,
    List<String>? tags,
    String? mac,
    int? sshPort,
    int? telnetPort,
    int? snmpPort,
    int? rdpPort,
    String? linkedTerminalProfileId,
    bool clearLinkedProfile = false,
    String? note,
    String? updatedAtIso,
  }) {
    return DeviceAsset(
      id: id ?? this.id,
      name: name ?? this.name,
      host: host ?? this.host,
      group: group ?? this.group,
      vendor: vendor ?? this.vendor,
      role: role ?? this.role,
      tags: tags ?? this.tags,
      mac: mac ?? this.mac,
      sshPort: sshPort ?? this.sshPort,
      telnetPort: telnetPort ?? this.telnetPort,
      snmpPort: snmpPort ?? this.snmpPort,
      rdpPort: rdpPort ?? this.rdpPort,
      linkedTerminalProfileId:
          clearLinkedProfile ? null : (linkedTerminalProfileId ?? this.linkedTerminalProfileId),
      note: note ?? this.note,
      updatedAtIso: updatedAtIso ?? this.updatedAtIso,
    );
  }

  /// Secret-free JSON serialization (safe for local storage and export).
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'host': host,
        'group': group,
        'vendor': vendor,
        'role': role,
        'tags': tags,
        if (mac.isNotEmpty) 'mac': mac,
        'sshPort': sshPort,
        'telnetPort': telnetPort,
        'snmpPort': snmpPort,
        'rdpPort': rdpPort,
        if (linkedTerminalProfileId != null && linkedTerminalProfileId!.isNotEmpty)
          'linkedTerminalProfileId': linkedTerminalProfileId,
        if (note.isNotEmpty) 'note': note,
        'updatedAt': updatedAtIso,
      };

  static int _parsePort(dynamic raw, int fallback) {
    final v = raw is int ? raw : int.tryParse('${raw ?? ''}');
    if (v == null) return fallback;
    return v.clamp(1, 65535);
  }

  factory DeviceAsset.fromJson(Map<String, dynamic> m) {
    final rawTags = m['tags'];
    final tags = rawTags is List
        ? rawTags.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).take(12).toList()
        : const <String>[];
    final linked = m['linkedTerminalProfileId']?.toString().trim();
    return DeviceAsset(
      id: m['id']?.toString() ?? '',
      name: m['name']?.toString() ?? '',
      host: m['host']?.toString().trim() ?? '',
      group: (m['group']?.toString().trim().isNotEmpty ?? false)
          ? m['group'].toString().trim()
          : '默认分组',
      vendor: (m['vendor']?.toString().trim().isNotEmpty ?? false)
          ? m['vendor'].toString().trim()
          : 'generic',
      role: (m['role']?.toString().trim().isNotEmpty ?? false)
          ? m['role'].toString().trim()
          : 'switch',
      tags: tags,
      mac: m['mac']?.toString().trim() ?? '',
      sshPort: _parsePort(m['sshPort'], 22),
      telnetPort: _parsePort(m['telnetPort'], 23),
      snmpPort: _parsePort(m['snmpPort'], 161),
      rdpPort: _parsePort(m['rdpPort'], 3389),
      linkedTerminalProfileId: (linked != null && linked.isNotEmpty) ? linked : null,
      note: m['note']?.toString() ?? '',
      updatedAtIso: m['updatedAt']?.toString() ?? DateTime.now().toIso8601String(),
    );
  }
}

@immutable
class ConfigSnapshotMeta {
  const ConfigSnapshotMeta({
    required this.id,
    required this.deviceKey,
    required this.deviceName,
    this.host = '',
    this.vendor = 'generic',
    this.command = '',
    this.source = 'manual', // 'ssh' | 'buffer' | 'manual' | 'file'
    this.note = '',
    required this.sha256Hex,
    required this.lineCount,
    required this.rawBytes,
    required this.storedBytes,
    required this.capturedAtIso,
    this.encrypted = false,
    this.redacted = false,
  });

  final String id;
  final String deviceKey;
  final String deviceName;
  final String host;
  final String vendor;
  final String command;
  final String source;
  final String note;
  final String sha256Hex;
  final int lineCount;
  final int rawBytes;
  final int storedBytes;
  final String capturedAtIso;
  final bool encrypted;
  final bool redacted;

  String get shortHash => sha256Hex.length >= 8 ? sha256Hex.substring(0, 8) : sha256Hex;
  DateTime get capturedAt => DateTime.tryParse(capturedAtIso) ?? DateTime.now();

  /// True for legacy (≤ v2.7.0) unencrypted & unredacted plaintext snapshots.
  bool get isLegacyPlaintext => !encrypted && !redacted;

  ConfigSnapshotMeta copyWith({
    String? sha256Hex,
    int? lineCount,
    int? rawBytes,
    int? storedBytes,
    bool? encrypted,
    bool? redacted,
    String? note,
  }) =>
      ConfigSnapshotMeta(
        id: id,
        deviceKey: deviceKey,
        deviceName: deviceName,
        host: host,
        vendor: vendor,
        command: command,
        source: source,
        note: note ?? this.note,
        sha256Hex: sha256Hex ?? this.sha256Hex,
        lineCount: lineCount ?? this.lineCount,
        rawBytes: rawBytes ?? this.rawBytes,
        storedBytes: storedBytes ?? this.storedBytes,
        capturedAtIso: capturedAtIso,
        encrypted: encrypted ?? this.encrypted,
        redacted: redacted ?? this.redacted,
      );

  String get sourceLabel => switch (source) {
        'ssh' => 'SSH 拉取',
        'buffer' => '终端缓冲',
        'file' => '文件导入',
        _ => '手动粘贴',
      };

  Map<String, dynamic> toJson() => {
        'id': id,
        'deviceKey': deviceKey,
        'deviceName': deviceName,
        if (host.isNotEmpty) 'host': host,
        'vendor': vendor,
        if (command.isNotEmpty) 'command': command,
        'source': source,
        if (note.isNotEmpty) 'note': note,
        'sha256': sha256Hex,
        'lineCount': lineCount,
        'rawBytes': rawBytes,
        'storedBytes': storedBytes,
        'capturedAt': capturedAtIso,
        if (encrypted) 'encrypted': true,
        if (redacted) 'redacted': true,
      };

  factory ConfigSnapshotMeta.fromJson(Map<String, dynamic> m) => ConfigSnapshotMeta(
        id: m['id']?.toString() ?? '',
        deviceKey: m['deviceKey']?.toString() ?? '',
        deviceName: m['deviceName']?.toString() ?? '',
        host: m['host']?.toString() ?? '',
        vendor: m['vendor']?.toString() ?? 'generic',
        command: m['command']?.toString() ?? '',
        source: m['source']?.toString() ?? 'manual',
        note: m['note']?.toString() ?? '',
        sha256Hex: m['sha256']?.toString() ?? '',
        lineCount: (m['lineCount'] is int) ? m['lineCount'] as int : int.tryParse('${m['lineCount']}') ?? 0,
        rawBytes: (m['rawBytes'] is int) ? m['rawBytes'] as int : int.tryParse('${m['rawBytes']}') ?? 0,
        storedBytes: (m['storedBytes'] is int) ? m['storedBytes'] as int : int.tryParse('${m['storedBytes']}') ?? 0,
        capturedAtIso: m['capturedAt']?.toString() ?? DateTime.now().toIso8601String(),
        encrypted: m['encrypted'] == true,
        redacted: m['redacted'] == true,
      );
}

@immutable
class SnapshotSaveResult {
  const SnapshotSaveResult({
    required this.saved,
    required this.deduplicated,
    required this.meta,
    this.evictedCount = 0,
    this.error,
  });

  final bool saved;
  final bool deduplicated;
  final ConfigSnapshotMeta? meta;
  final int evictedCount;
  final String? error;
}

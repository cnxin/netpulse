import 'dart:convert';
import 'dart:io' show gzip;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/inventory_models.dart';
import '../models/network_models.dart';
import '../models/terminal_models.dart';

/// Persistence for v2.6.0 Device Assets (secret-free).
class DeviceAssetStore {
  static const String _assetsKey = 'np_device_assets_v1';
  static const int maxAssets = 500;

  static Future<List<DeviceAsset>> loadAssets() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_assetsKey);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(DeviceAsset.fromJson)
          .where((a) => a.id.isNotEmpty && (a.host.isNotEmpty || a.mac.isNotEmpty))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<void> saveAssets(List<DeviceAsset> assets) async {
    final prefs = await SharedPreferences.getInstance();
    final trimmed = assets.take(maxAssets).toList();
    await prefs.setString(_assetsKey, jsonEncode(trimmed.map((a) => a.toJson()).toList()));
  }

  /// Secret-free JSON export. Never includes passwords, keys, or SNMP communities.
  static String exportJson(List<DeviceAsset> assets) {
    return const JsonEncoder.withIndent('  ').convert({
      'app': 'NetPulse',
      'type': 'device-assets',
      'version': 1,
      'note': 'Secrets (passwords, private keys, SNMP communities) are intentionally excluded.',
      'assets': assets.map((a) => a.toJson()).toList(),
    });
  }

  /// Parses an exported JSON payload. Strips any unexpected secret-like keys implicitly
  /// because [DeviceAsset.fromJson] only reads allowlisted metadata fields.
  static List<DeviceAsset> importJson(String raw) {
    final decoded = jsonDecode(raw);
    final list = decoded is Map ? decoded['assets'] : decoded;
    if (list is! List) {
      throw const FormatException('无效的资产台账 JSON 格式');
    }
    final out = <DeviceAsset>[];
    var seq = 0;
    final now = DateTime.now();
    for (final item in list.whereType<Map<String, dynamic>>()) {
      final parsed = DeviceAsset.fromJson(item);
      if (parsed.host.isEmpty && parsed.mac.isEmpty) continue;
      final id = parsed.id.isEmpty ? 'asset_${now.microsecondsSinceEpoch}_${seq++}' : parsed.id;
      out.add(parsed.copyWith(id: id));
      if (out.length >= maxAssets) break;
    }
    return out;
  }

  /// Builds candidate assets from saved terminal session profiles (SSH / Telnet).
  static List<DeviceAsset> fromTerminalProfiles(List<TerminalSessionProfile> profiles) {
    final nowIso = DateTime.now().toIso8601String();
    final out = <DeviceAsset>[];
    for (final p in profiles) {
      if (p.protocol != TerminalProtocol.ssh && p.protocol != TerminalProtocol.telnet) continue;
      if (p.host.trim().isEmpty) continue;
      out.add(DeviceAsset(
        id: 'asset_prof_${p.id}',
        name: p.name.trim().isEmpty ? p.host.trim() : p.name.trim(),
        host: p.host.trim(),
        group: p.group.trim().isEmpty ? '默认分组' : p.group.trim(),
        sshPort: p.protocol == TerminalProtocol.ssh ? p.port.clamp(1, 65535) : 22,
        telnetPort: p.protocol == TerminalProtocol.telnet ? p.port.clamp(1, 65535) : 23,
        linkedTerminalProfileId: p.id,
        note: p.note,
        updatedAtIso: nowIso,
      ));
    }
    return out;
  }

  /// Builds candidate assets from saved Wake-on-LAN devices.
  static List<DeviceAsset> fromWolDevices(List<WolDevice> devices) {
    final nowIso = DateTime.now().toIso8601String();
    final out = <DeviceAsset>[];
    for (final d in devices) {
      if (d.mac.trim().isEmpty) continue;
      out.add(DeviceAsset(
        id: 'asset_wol_${d.id}',
        name: d.name.trim().isEmpty ? d.mac.trim() : d.name.trim(),
        host: '',
        group: 'WOL 主机',
        role: 'server',
        mac: d.mac.trim().toUpperCase(),
        note: '从 Wake-on-LAN 导入',
        updatedAtIso: nowIso,
      ));
    }
    return out;
  }
}

/// Persistence for v2.6.0 Local Config Snapshots (gzip + base64 in SharedPreferences).
///
/// Uses [SharedPreferences] directly to keep zero extra third-party plugins.
class ConfigSnapshotStore {
  static const String _indexKey = 'np_cfg_snap_index_v1';
  static const String _bodyPrefix = 'np_cfg_snap_body_v1_';

  static const int maxRawBytes = 512 * 1024; // 512 KB raw UTF-8 per snapshot
  static const int maxPerDevice = 10;
  static const int maxGlobal = 60;

  static Future<List<ConfigSnapshotMeta>> loadIndex() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_indexKey);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final list = decoded
          .whereType<Map<String, dynamic>>()
          .map(ConfigSnapshotMeta.fromJson)
          .where((m) => m.id.isNotEmpty)
          .toList();
      list.sort((a, b) => b.capturedAtIso.compareTo(a.capturedAtIso));
      return list;
    } catch (_) {
      return const [];
    }
  }

  static Future<void> _saveIndex(SharedPreferences prefs, List<ConfigSnapshotMeta> index) async {
    await prefs.setString(_indexKey, jsonEncode(index.map((m) => m.toJson()).toList()));
  }

  static String _encodeBody(List<int> utf8Bytes) {
    if (kIsWeb) {
      return 'raw:${base64Encode(utf8Bytes)}';
    }
    final compressed = gzip.encode(utf8Bytes);
    return 'gz:${base64Encode(compressed)}';
  }

  static String? _decodeBody(String encoded) {
    try {
      if (encoded.startsWith('gz:')) {
        if (kIsWeb) return null;
        final raw = gzip.decode(base64Decode(encoded.substring(3)));
        return utf8.decode(raw, allowMalformed: true);
      }
      if (encoded.startsWith('raw:')) {
        return utf8.decode(base64Decode(encoded.substring(4)), allowMalformed: true);
      }
      return encoded;
    } catch (_) {
      return null;
    }
  }

  /// Normalizes line endings so SHA-256 deduplication is consistent across CRLF/LF.
  static String normalizeContent(String raw) => raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

  static Future<SnapshotSaveResult> saveSnapshot({
    required String deviceName,
    String host = '',
    String vendor = 'generic',
    String command = '',
    String source = 'manual',
    String note = '',
    required String content,
    DateTime? capturedAt,
  }) async {
    final normalized = normalizeContent(content);
    if (normalized.trim().isEmpty) {
      return const SnapshotSaveResult(
        saved: false,
        deduplicated: false,
        meta: null,
        error: '配置内容为空，未保存。',
      );
    }

    final rawBytes = utf8.encode(normalized);
    if (rawBytes.length > maxRawBytes) {
      final kb = (rawBytes.length / 1024).toStringAsFixed(1);
      return SnapshotSaveResult(
        saved: false,
        deduplicated: false,
        meta: null,
        error: '配置体积为 $kb KB，超过单份快照 512 KB 上限。',
      );
    }

    final cleanName = deviceName.trim().isEmpty
        ? (host.trim().isEmpty ? '未命名设备' : host.trim())
        : deviceName.trim();
    final key = normalizeDeviceKey(host.trim().isNotEmpty ? host : cleanName);
    final hash = sha256.convert(rawBytes).toString();

    final prefs = await SharedPreferences.getInstance();
    final index = List<ConfigSnapshotMeta>.from(await loadIndex());

    // Deduplicate against the latest snapshot for the same device.
    final latestForDevice = index.where((m) => m.deviceKey == key).firstOrNull;
    if (latestForDevice != null && latestForDevice.sha256Hex == hash) {
      return SnapshotSaveResult(
        saved: false,
        deduplicated: true,
        meta: latestForDevice,
      );
    }

    final encoded = _encodeBody(rawBytes);
    final ts = capturedAt ?? DateTime.now();
    final id = 'snap_${ts.microsecondsSinceEpoch}_${hash.substring(0, 6)}';
    final lineCount = '\n'.allMatches(normalized).length + 1;
    final meta = ConfigSnapshotMeta(
      id: id,
      deviceKey: key,
      deviceName: cleanName,
      host: host.trim(),
      vendor: vendor,
      command: command.trim(),
      source: source,
      note: note.trim(),
      sha256Hex: hash,
      lineCount: lineCount,
      rawBytes: rawBytes.length,
      storedBytes: encoded.length,
      capturedAtIso: ts.toIso8601String(),
    );

    await prefs.setString('$_bodyPrefix$id', encoded);
    index.insert(0, meta);
    index.sort((a, b) => b.capturedAtIso.compareTo(a.capturedAtIso));

    final toEvict = <String>{};
    var deviceSeen = 0;
    for (final item in index) {
      if (item.deviceKey == key) {
        deviceSeen++;
        if (deviceSeen > maxPerDevice) toEvict.add(item.id);
      }
    }
    var kept = 0;
    for (final item in index) {
      if (toEvict.contains(item.id)) continue;
      kept++;
      if (kept > maxGlobal) toEvict.add(item.id);
    }
    if (toEvict.isNotEmpty) {
      index.removeWhere((m) => toEvict.contains(m.id));
      for (final eid in toEvict) {
        await prefs.remove('$_bodyPrefix$eid');
      }
    }

    await _saveIndex(prefs, index);
    return SnapshotSaveResult(
      saved: true,
      deduplicated: false,
      meta: meta,
      evictedCount: toEvict.length,
    );
  }

  static Future<String?> loadContent(String id) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = prefs.getString('$_bodyPrefix$id');
      if (encoded == null) return null;
      return _decodeBody(encoded);
    } catch (_) {
      return null;
    }
  }

  static Future<void> deleteSnapshot(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final index = List<ConfigSnapshotMeta>.from(await loadIndex())
      ..removeWhere((m) => m.id == id);
    await prefs.remove('$_bodyPrefix$id');
    await _saveIndex(prefs, index);
  }
}

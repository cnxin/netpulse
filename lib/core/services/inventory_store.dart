import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/inventory_models.dart';
import '../models/network_models.dart';
import '../models/terminal_models.dart';
import '../utils/secret_redactor.dart';
import 'credential_vault.dart';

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

  static bool _isEncryptedPayload(String encoded) =>
      encoded.startsWith('encgz:') || encoded.startsWith('encraw:');

  /// Strictly encodes [utf8Bytes]. When [encrypt] is true, atomically encrypts with
  /// [CredentialVault.tryEncryptBytes] and returns `null` if the vault was locked
  /// concurrently — NEVER silently downgrading to plaintext storage (v2.8.1 P1-2).
  static String? _encodeBodyStrict(List<int> utf8Bytes, {required bool encrypt}) {
    final payloadBytes = kIsWeb
        ? Uint8List.fromList(utf8Bytes)
        : Uint8List.fromList(gzip.encode(utf8Bytes));
    if (encrypt) {
      final env = CredentialVault.instance.tryEncryptBytes(payloadBytes);
      if (env == null) return null;
      return kIsWeb ? 'encraw:$env' : 'encgz:$env';
    }
    if (kIsWeb) {
      return 'raw:${base64Encode(payloadBytes)}';
    }
    return 'gz:${base64Encode(payloadBytes)}';
  }

  static String? _decodeBody(String encoded) {
    try {
      if (encoded.startsWith('encgz:')) {
        if (kIsWeb) return null;
        final decrypted = CredentialVault.instance.decryptBytes(encoded.substring(6));
        if (decrypted == null) return null;
        final raw = gzip.decode(decrypted);
        return utf8.decode(raw, allowMalformed: true);
      }
      if (encoded.startsWith('encraw:')) {
        final decrypted = CredentialVault.instance.decryptBytes(encoded.substring(7));
        if (decrypted == null) return null;
        return utf8.decode(decrypted, allowMalformed: true);
      }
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

  /// Returns true if the stored body for [id] is encrypted with [CredentialVault].
  static Future<bool> isEncryptedSnapshot(String id) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = prefs.getString('$_bodyPrefix$id');
      if (encoded == null) return false;
      return _isEncryptedPayload(encoded);
    } catch (_) {
      return false;
    }
  }

  /// Counts snapshots stored encrypted with [CredentialVault].
  static Future<int> countEncryptedSnapshots() async {
    final index = await loadIndex();
    final prefs = await SharedPreferences.getInstance();
    var count = 0;
    for (final m in index) {
      final raw = prefs.getString('$_bodyPrefix${m.id}');
      if (m.encrypted || (raw != null && _isEncryptedPayload(raw))) {
        count++;
      }
    }
    return count;
  }

  /// Counts legacy (≤ v2.7.0) unencrypted & unredacted plaintext snapshots.
  static Future<int> countLegacyPlaintextSnapshots() async {
    final index = await loadIndex();
    return index.where((m) => m.isLegacyPlaintext).length;
  }

  /// Removes all encrypted snapshots (both index metadata and ciphertext bodies).
  /// Used when resetting [CredentialVault] so permanently unreadable entries do not remain.
  static Future<int> deleteEncryptedSnapshots() async {
    final prefs = await SharedPreferences.getInstance();
    final index = List<ConfigSnapshotMeta>.from(await loadIndex());
    final toRemove = <String>{};
    for (final m in index) {
      final raw = prefs.getString('$_bodyPrefix${m.id}');
      if (m.encrypted || (raw != null && _isEncryptedPayload(raw))) {
        toRemove.add(m.id);
      }
    }
    if (toRemove.isEmpty) return 0;
    index.removeWhere((m) => toRemove.contains(m.id));
    for (final id in toRemove) {
      await prefs.remove('$_bodyPrefix$id');
    }
    await _saveIndex(prefs, index);
    return toRemove.length;
  }

  /// Atomically re-encrypts all AES-encrypted config snapshots from [oldKey] to [newKey]
  /// during master password rotation. Returns a backup map so the caller can rollback on write failure.
  static Future<({bool ok, int count, Map<String, String> backup, String? error})>
      reencryptEncryptedSnapshots({
    required Uint8List oldKey,
    required Uint8List newKey,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final index = await loadIndex();
    final backup = <String, String>{};
    final rewritten = <String, String>{};

    for (final m in index) {
      final key = '$_bodyPrefix${m.id}';
      final raw = prefs.getString(key);
      if (raw == null || !_isEncryptedPayload(raw)) continue;
      backup[key] = raw;
      final prefix = raw.startsWith('encgz:') ? 'encgz:' : 'encraw:';
      final envelope = raw.substring(prefix.length);
      final decrypted = CredentialVault.decryptBytesWithKey(oldKey, envelope);
      if (decrypted == null) {
        return (
          ok: false,
          count: 0,
          backup: backup,
          error: '快照「${m.deviceName}」无法使用当前主密钥解密，已中止改密。',
        );
      }
      final nextEnv = CredentialVault.encryptBytesWithKey(newKey, decrypted);
      rewritten[key] = '$prefix$nextEnv';
    }

    try {
      for (final entry in rewritten.entries) {
        await prefs.setString(entry.key, entry.value);
      }
      return (ok: true, count: rewritten.length, backup: backup, error: null);
    } catch (e) {
      await restoreEncryptedSnapshotBackup(backup);
      return (ok: false, count: 0, backup: backup, error: '重加密快照写入失败，已回滚：$e');
    }
  }

  static Future<void> restoreEncryptedSnapshotBackup(Map<String, String> backup) async {
    if (backup.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    for (final entry in backup.entries) {
      await prefs.setString(entry.key, entry.value);
    }
  }

  /// Convenience wrapper that rotates [CredentialVault] master password and atomically
  /// re-encrypts all encrypted config snapshots together.
  static Future<({bool ok, int reencryptedSnapshots, String? error})> rotateVaultPassword({
    required String currentPassword,
    required String newPassword,
    int? iterations,
    bool? useIsolate,
  }) async {
    Map<String, String> snapshotBackup = const {};
    final res = await CredentialVault.instance.changeMasterPassword(
      currentPassword: currentPassword,
      newPassword: newPassword,
      iterations: iterations,
      useIsolate: useIsolate,
      onReencryptExternal: (oldKey, newKey) async {
        final r = await reencryptEncryptedSnapshots(oldKey: oldKey, newKey: newKey);
        snapshotBackup = r.backup;
        return (ok: r.ok, count: r.count, error: r.error);
      },
      onRollbackExternal: () => restoreEncryptedSnapshotBackup(snapshotBackup),
    );
    return (
      ok: res.ok,
      reencryptedSnapshots: res.reencryptedCount,
      error: res.error,
    );
  }

  /// Exports a redacted JSON backup of all encrypted snapshots while the vault is unlocked
  /// (for safe pre-reset backup without leaking plaintext credentials).
  static Future<String?> exportRedactedEncryptedSnapshotsBackup() async {
    if (!CredentialVault.instance.isUnlocked) return null;
    final index = await loadIndex();
    final prefs = await SharedPreferences.getInstance();
    final exported = <Map<String, dynamic>>[];
    for (final m in index) {
      final raw = prefs.getString('$_bodyPrefix${m.id}');
      if (!m.encrypted && (raw == null || !_isEncryptedPayload(raw))) continue;
      if (raw == null) continue;
      final content = _decodeBody(raw);
      if (content == null) continue;
      exported.add({
        'deviceName': m.deviceName,
        'host': m.host,
        'vendor': m.vendor,
        'command': m.command,
        'note': m.note,
        'capturedAt': m.capturedAtIso,
        'content': SecretRedactor.redactConfigContent(content),
      });
    }
    return const JsonEncoder.withIndent('  ').convert({
      'format': 'netpulse-redacted-snapshots-backup',
      'version': 1,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'count': exported.length,
      'snapshots': exported,
    });
  }

  /// Migrates legacy (≤ v2.7.0) unencrypted plaintext snapshots by either encrypting them
  /// with AES-256-GCM ([encrypt] = true, requires unlocked vault) or redacting secrets in-place.
  static Future<({int migrated, int failed, String? error})> migrateLegacySnapshots({
    required bool encrypt,
  }) async {
    if (encrypt && !CredentialVault.instance.isUnlocked) {
      return (migrated: 0, failed: 0, error: '请先解锁本地加密凭据库后再执行加密迁移');
    }
    final prefs = await SharedPreferences.getInstance();
    final index = List<ConfigSnapshotMeta>.from(await loadIndex());
    var migrated = 0;
    var failed = 0;
    String? abortError;

    for (var i = 0; i < index.length; i++) {
      final meta = index[i];
      if (!meta.isLegacyPlaintext) continue;
      final rawBody = prefs.getString('$_bodyPrefix${meta.id}');
      if (rawBody == null) {
        failed++;
        continue;
      }
      if (_isEncryptedPayload(rawBody)) {
        index[i] = meta.copyWith(encrypted: true, redacted: false);
        migrated++;
        continue;
      }
      final plain = _decodeBody(rawBody);
      if (plain == null) {
        failed++;
        continue;
      }
      final nextText = encrypt ? plain : SecretRedactor.redactConfigContent(plain);
      final nextBytes = utf8.encode(nextText);
      final encoded = _encodeBodyStrict(nextBytes, encrypt: encrypt);
      if (encoded == null) {
        abortError = '迁移期间加密凭据库已锁定，已中止剩余快照迁移，请解锁后重试。';
        break;
      }
      final actualEncrypted = _isEncryptedPayload(encoded);
      if (encrypt && !actualEncrypted) {
        abortError = '加密迁移校验失败，已中止。';
        break;
      }
      final nextHash = sha256.convert(nextBytes).toString();
      await prefs.setString('$_bodyPrefix${meta.id}', encoded);
      index[i] = meta.copyWith(
        sha256Hex: nextHash,
        lineCount: '\n'.allMatches(nextText).length + 1,
        rawBytes: nextBytes.length,
        storedBytes: encoded.length,
        encrypted: actualEncrypted,
        redacted: !actualEncrypted,
      );
      migrated++;
    }

    if (migrated > 0) {
      await _saveIndex(prefs, index);
    }
    return (migrated: migrated, failed: failed, error: abortError);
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

    // Security policy (v2.8.0):
    // - When CredentialVault is unlocked -> store full original config AES-256-GCM encrypted.
    // - When CredentialVault is locked -> automatically redact secrets before plaintext storage.
    final useEncryption = CredentialVault.instance.isUnlocked;
    final storedText = useEncryption ? normalized : SecretRedactor.redactConfigContent(normalized);
    final wasRedacted = !useEncryption;

    final rawBytes = utf8.encode(storedText);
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

    // Deduplicate against the latest snapshot for the same device (with same protection mode).
    final latestForDevice = index.where((m) => m.deviceKey == key).firstOrNull;
    if (latestForDevice != null &&
        latestForDevice.sha256Hex == hash &&
        latestForDevice.encrypted == useEncryption) {
      return SnapshotSaveResult(
        saved: false,
        deduplicated: true,
        meta: latestForDevice,
      );
    }

    final encoded = _encodeBodyStrict(rawBytes, encrypt: useEncryption);
    if (encoded == null) {
      return const SnapshotSaveResult(
        saved: false,
        deduplicated: false,
        meta: null,
        error: '保存期间加密凭据库已锁定，已中止保存以避免明文落盘，请解锁后重试。',
      );
    }
    final actualEncrypted = _isEncryptedPayload(encoded);
    if (useEncryption && !actualEncrypted) {
      return const SnapshotSaveResult(
        saved: false,
        deduplicated: false,
        meta: null,
        error: '快照加密状态校验异常，已中止保存。',
      );
    }
    final ts = capturedAt ?? DateTime.now();
    final id = 'snap_${ts.microsecondsSinceEpoch}_${hash.substring(0, 6)}';
    final lineCount = '\n'.allMatches(storedText).length + 1;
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
      encrypted: actualEncrypted,
      redacted: !actualEncrypted && wasRedacted,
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
      // Defense-in-depth: if metadata claims encrypted, refuse to read non-encrypted body.
      final index = await loadIndex();
      final meta = index.where((m) => m.id == id).firstOrNull;
      if (meta != null && meta.encrypted && !_isEncryptedPayload(encoded)) {
        return null;
      }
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

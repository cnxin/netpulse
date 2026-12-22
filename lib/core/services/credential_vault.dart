import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier, compute, kIsWeb;
import 'package:pointycastle/export.dart' as pc;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/terminal_models.dart';

Uint8List _deriveKeyIsolateWorker((String password, Uint8List salt, int iterations) args) {
  return CredentialVault.deriveKey(args.$1, args.$2, iterations: args.$3);
}

/// Local encrypted credential vault using PBKDF2-HMAC-SHA256 (100k iterations) + AES-256-GCM.
///
/// Reuses `pointycastle` (no extra native keychain entitlements needed on unsigned macOS/iOS).
/// By default the vault is NEVER created until the user explicitly sets a master password.
/// Since v2.8.0, the unlocked vault also encrypts local config snapshots and app secrets
/// (API tokens/env secrets and ICP API keys).
class CredentialVault {
  CredentialVault._();
  static final CredentialVault instance = CredentialVault._();

  static const String _vaultKey = 'np_term_vault_v1';
  static const String _autoLockPrefKey = 'np_vault_autolock_min_v1';
  static const String _appSecretsSlot = '__netpulse_app_secrets__';
  static const String _textEnvelopePrefix = 'enc:v1:';
  static const int _iterations = 100000;
  static const int _keyBytes = 32;
  static const int _saltBytes = 16;
  static const int _ivBytes = 12;
  static const List<int> autoLockMinuteOptions = [5, 15, 30, 60, 0];

  /// Increments whenever the vault is unlocked, locked, rotated, or reset so UI/controllers can react.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  Uint8List? _derivedKey;
  Uint8List? _salt;
  int _activeIterations = _iterations;
  Map<String, TerminalSecret> _secrets = {};
  Map<String, String> _appSecrets = {};
  Timer? _autoLockTimer;
  int _autoLockMinutes = 15;
  bool _autoLockLoaded = false;
  bool _lockedByTimeout = false;
  DateTime? _lastActivityAt;
  DateTime? _autoLockAt;

  bool get isUnlocked => _derivedKey != null;
  int get autoLockMinutes => _autoLockMinutes;
  bool get lockedByTimeout => _lockedByTimeout;
  DateTime? get lastActivityAt => _lastActivityAt;
  DateTime? get autoLockAt => isUnlocked ? _autoLockAt : null;

  static Uint8List _randomBytes(int count) {
    final rng = math.Random.secure();
    return Uint8List.fromList(List<int>.generate(count, (_) => rng.nextInt(256)));
  }

  static Uint8List deriveKey(String masterPassword, Uint8List salt, {int iterations = _iterations}) {
    final derivator = pc.PBKDF2KeyDerivator(pc.HMac(pc.SHA256Digest(), 64));
    derivator.init(pc.Pbkdf2Parameters(salt, iterations, _keyBytes));
    return derivator.process(Uint8List.fromList(utf8.encode(masterPassword)));
  }

  /// Derives the AES-256 key off the main UI isolate for high-iteration PBKDF2 runs,
  /// preventing frame drops on desktop and mobile while remaining safe on Web and fast unit tests.
  static Future<Uint8List> deriveKeyAsync(
    String masterPassword,
    Uint8List salt, {
    int iterations = _iterations,
    bool? useIsolate,
  }) async {
    final runInBackground = useIsolate ?? (!kIsWeb && iterations >= 10000);
    if (!runInBackground) {
      return deriveKey(masterPassword, salt, iterations: iterations);
    }
    return compute(_deriveKeyIsolateWorker, (masterPassword, Uint8List.fromList(salt), iterations));
  }

  static Uint8List encryptAesGcm(Uint8List key, Uint8List iv, Uint8List plaintext) {
    final cipher = pc.GCMBlockCipher(pc.AESEngine());
    cipher.init(true, pc.AEADParameters<pc.KeyParameter>(pc.KeyParameter(key), 128, iv, Uint8List(0)));
    return cipher.process(plaintext);
  }

  static Uint8List decryptAesGcm(Uint8List key, Uint8List iv, Uint8List ciphertext) {
    final cipher = pc.GCMBlockCipher(pc.AESEngine());
    cipher.init(false, pc.AEADParameters<pc.KeyParameter>(pc.KeyParameter(key), 128, iv, Uint8List(0)));
    return cipher.process(ciphertext);
  }

  /// Encrypts [plaintext] using an explicit 256-bit [key] into the standard `enc:v1:` envelope.
  static String encryptBytesWithKey(Uint8List key, Uint8List plaintext) {
    final iv = _randomBytes(_ivBytes);
    final ct = encryptAesGcm(key, iv, plaintext);
    return '$_textEnvelopePrefix${base64Encode(iv)}:${base64Encode(ct)}';
  }

  /// Decrypts an `enc:v1:` [envelope] using an explicit 256-bit [key]. Returns `null` if invalid.
  static Uint8List? decryptBytesWithKey(Uint8List key, String envelope) {
    if (!envelope.startsWith(_textEnvelopePrefix)) return null;
    try {
      final body = envelope.substring(_textEnvelopePrefix.length);
      final sep = body.indexOf(':');
      if (sep <= 0) return null;
      final iv = base64Decode(body.substring(0, sep));
      final ct = base64Decode(body.substring(sep + 1));
      return decryptAesGcm(key, iv, ct);
    } catch (_) {
      return null;
    }
  }

  Future<void> loadAutoLockSetting() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getInt(_autoLockPrefKey);
    if (saved != null && saved >= 0) {
      _autoLockMinutes = saved;
    }
    _autoLockLoaded = true;
    if (isUnlocked) {
      _rescheduleAutoLock();
    }
  }

  Future<void> setAutoLockMinutes(int minutes) async {
    final normalized = minutes <= 0 ? 0 : minutes.clamp(1, 240);
    _autoLockMinutes = normalized;
    _autoLockLoaded = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_autoLockPrefKey, normalized);
    if (isUnlocked) {
      _rescheduleAutoLock();
    }
    revision.value++;
  }

  /// Resets the idle auto-lock countdown when the user actively uses vault-protected data.
  void touchActivity({Duration? overrideTimeout}) {
    if (!isUnlocked) return;
    _lastActivityAt = DateTime.now();
    _rescheduleAutoLock(overrideTimeout: overrideTimeout);
  }

  void _rescheduleAutoLock({Duration? overrideTimeout}) {
    _autoLockTimer?.cancel();
    _autoLockTimer = null;
    if (!isUnlocked) {
      _autoLockAt = null;
      return;
    }
    final duration = overrideTimeout ??
        (_autoLockMinutes > 0 ? Duration(minutes: _autoLockMinutes) : null);
    if (duration == null || duration <= Duration.zero) {
      _autoLockAt = null;
      return;
    }
    _autoLockAt = DateTime.now().add(duration);
    _autoLockTimer = Timer(duration, () {
      if (isUnlocked) {
        lock(byTimeout: true);
      }
    });
  }

  Future<bool> hasVault() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_vaultKey);
    return raw != null && raw.isNotEmpty;
  }

  /// Creates a new vault protected by [masterPassword] (or unlocks the existing one).
  Future<bool> unlockOrCreate(
    String masterPassword, {
    int iterations = _iterations,
    bool? useIsolate,
  }) async {
    if (masterPassword.isEmpty) return false;
    final prefs = await SharedPreferences.getInstance();
    if (!_autoLockLoaded) {
      final saved = prefs.getInt(_autoLockPrefKey);
      if (saved != null && saved >= 0) {
        _autoLockMinutes = saved;
      }
      _autoLockLoaded = true;
    }
    final raw = prefs.getString(_vaultKey);
    if (raw == null || raw.isEmpty) {
      final salt = _randomBytes(_saltBytes);
      final key = await deriveKeyAsync(
        masterPassword,
        salt,
        iterations: iterations,
        useIsolate: useIsolate,
      );
      _salt = salt;
      _derivedKey = key;
      _activeIterations = iterations;
      _secrets = {};
      _appSecrets = {};
      _lockedByTimeout = false;
      await _persist();
      touchActivity();
      revision.value++;
      return true;
    }
    try {
      final env = jsonDecode(raw) as Map<String, dynamic>;
      final salt = base64Decode(env['s'] as String);
      final iv = base64Decode(env['i'] as String);
      final ct = base64Decode(env['c'] as String);
      final iter = (env['n'] as num?)?.toInt() ?? _iterations;
      final key = await deriveKeyAsync(
        masterPassword,
        salt,
        iterations: iter,
        useIsolate: useIsolate,
      );
      final pt = decryptAesGcm(key, iv, ct);
      final map = jsonDecode(utf8.decode(pt)) as Map<String, dynamic>;
      final loaded = <String, TerminalSecret>{};
      final loadedApp = <String, String>{};
      for (final e in map.entries) {
        if (e.key == _appSecretsSlot && e.value is Map) {
          for (final ae in (e.value as Map).entries) {
            loadedApp[ae.key.toString()] = ae.value?.toString() ?? '';
          }
        } else if (e.value is Map<String, dynamic>) {
          loaded[e.key] = TerminalSecret.fromJson(e.value as Map<String, dynamic>);
        }
      }
      _salt = salt;
      _derivedKey = key;
      _activeIterations = iter;
      _secrets = loaded;
      _appSecrets = loadedApp;
      _lockedByTimeout = false;
      touchActivity();
      revision.value++;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Safely rotates the vault master password using a fresh random salt while atomically
  /// re-encrypting external blobs (such as AES-encrypted config snapshots) via [onReencryptExternal].
  Future<({bool ok, int reencryptedCount, String? error})> changeMasterPassword({
    required String currentPassword,
    required String newPassword,
    int? iterations,
    bool? useIsolate,
    Future<({bool ok, int count, String? error})> Function(
      Uint8List oldKey,
      Uint8List newKey,
    )? onReencryptExternal,
    Future<void> Function()? onRollbackExternal,
  }) async {
    if (!isUnlocked || _derivedKey == null || _salt == null) {
      return (ok: false, reencryptedCount: 0, error: '请先解锁本地加密凭据库');
    }
    if (newPassword.length < 6) {
      return (ok: false, reencryptedCount: 0, error: '新主密码长度至少为 6 位');
    }

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_vaultKey);
    if (raw == null || raw.isEmpty) {
      return (ok: false, reencryptedCount: 0, error: '本地尚未创建加密凭据库');
    }

    // 1. Verify currentPassword against persisted ciphertext before touching anything.
    try {
      final env = jsonDecode(raw) as Map<String, dynamic>;
      final storedSalt = base64Decode(env['s'] as String);
      final iv = base64Decode(env['i'] as String);
      final ct = base64Decode(env['c'] as String);
      final storedIter = (env['n'] as num?)?.toInt() ?? _activeIterations;
      final verifyKey = await deriveKeyAsync(
        currentPassword,
        storedSalt,
        iterations: storedIter,
        useIsolate: useIsolate,
      );
      try {
        decryptAesGcm(verifyKey, iv, ct);
      } finally {
        verifyKey.fillRange(0, verifyKey.length, 0);
      }
    } catch (_) {
      return (ok: false, reencryptedCount: 0, error: '当前主密码不正确');
    }

    final oldKey = Uint8List.fromList(_derivedKey!);
    final nextIter = iterations ?? _activeIterations;
    final newSalt = _randomBytes(_saltBytes);
    final newKey = await deriveKeyAsync(
      newPassword,
      newSalt,
      iterations: nextIter,
      useIsolate: useIsolate,
    );

    // 2. Prepare the new encrypted vault payload in memory.
    final nextEnvJson = _encodeVaultEnvelope(
      key: newKey,
      salt: newSalt,
      iterations: nextIter,
    );

    // 3. Re-encrypt external blobs (e.g., encrypted snapshots) first with rollback capability.
    var reencryptedCount = 0;
    if (onReencryptExternal != null) {
      final extRes = await onReencryptExternal(oldKey, newKey);
      if (!extRes.ok) {
        oldKey.fillRange(0, oldKey.length, 0);
        newKey.fillRange(0, newKey.length, 0);
        return (
          ok: false,
          reencryptedCount: 0,
          error: extRes.error ?? '关联加密快照重加密失败，已保持原主密码不变',
        );
      }
      reencryptedCount = extRes.count;
    }

    // 4. Persist rotated vault envelope; rollback external blobs if write fails.
    try {
      await prefs.setString(_vaultKey, nextEnvJson);
    } catch (e) {
      if (onRollbackExternal != null) {
        await onRollbackExternal();
      }
      oldKey.fillRange(0, oldKey.length, 0);
      newKey.fillRange(0, newKey.length, 0);
      return (ok: false, reencryptedCount: 0, error: '写入新凭据库失败：$e');
    }

    // 5. Commit in-memory key swap and wipe old keys.
    _derivedKey?.fillRange(0, _derivedKey!.length, 0);
    oldKey.fillRange(0, oldKey.length, 0);
    _derivedKey = newKey;
    _salt = newSalt;
    _activeIterations = nextIter;
    _lockedByTimeout = false;
    touchActivity();
    revision.value++;
    return (ok: true, reencryptedCount: reencryptedCount, error: null);
  }

  void lock({bool byTimeout = false}) {
    _autoLockTimer?.cancel();
    _autoLockTimer = null;
    _autoLockAt = null;
    if (_derivedKey != null) {
      _derivedKey!.fillRange(0, _derivedKey!.length, 0);
      _derivedKey = null;
    }
    _salt = null;
    _activeIterations = _iterations;
    _secrets = {};
    _appSecrets = {};
    _lockedByTimeout = byTimeout;
    revision.value++;
  }

  TerminalSecret? getSecret(String profileId) {
    if (!isUnlocked) return null;
    touchActivity();
    return _secrets[profileId];
  }

  Future<void> putSecret(String profileId, TerminalSecret secret) async {
    if (!isUnlocked) throw StateError('凭据库未解锁');
    if (secret.isEmpty) {
      _secrets.remove(profileId);
    } else {
      _secrets[profileId] = secret;
    }
    touchActivity();
    await _persist();
  }

  Future<void> removeSecret(String profileId) async {
    if (!isUnlocked) return;
    if (_secrets.remove(profileId) != null) {
      touchActivity();
      await _persist();
    }
  }

  /// Reads an encrypted application secret (e.g., API request credentials, ICP keys).
  String? getAppSecret(String key) {
    if (!isUnlocked) return null;
    touchActivity();
    return _appSecrets[key];
  }

  /// Stores an application secret inside the AES-256-GCM encrypted vault.
  Future<void> putAppSecret(String key, String value) async {
    if (!isUnlocked) throw StateError('凭据库未解锁');
    if (value.isEmpty) {
      _appSecrets.remove(key);
    } else {
      _appSecrets[key] = value;
    }
    touchActivity();
    await _persist();
  }

  Future<void> removeAppSecret(String key) async {
    if (!isUnlocked) return;
    if (_appSecrets.remove(key) != null) {
      touchActivity();
      await _persist();
    }
  }

  /// Removes all encrypted app secrets matching [prefix] (e.g. `api_req_`) in a single persist.
  Future<void> removeAppSecretsByPrefix(String prefix, {Set<String> keepKeys = const {}}) async {
    if (!isUnlocked) return;
    final toRemove = _appSecrets.keys
        .where((k) => k.startsWith(prefix) && !keepKeys.contains(k))
        .toList();
    if (toRemove.isEmpty) return;
    for (final k in toRemove) {
      _appSecrets.remove(k);
    }
    touchActivity();
    await _persist();
  }

  /// Returns all current app-secret keys matching [prefix] when unlocked.
  List<String> listAppSecretKeys({String prefix = ''}) {
    if (!isUnlocked) return const [];
    return _appSecrets.keys.where((k) => k.startsWith(prefix)).toList();
  }

  /// Atomically encrypts [plaintext] with the unlocked vault key, or returns `null`
  /// if the vault is currently locked (avoids TOCTOU race between `isUnlocked` and `encryptBytes`).
  String? tryEncryptBytes(Uint8List plaintext) {
    final key = _derivedKey;
    if (key == null) return null;
    touchActivity();
    return encryptBytesWithKey(key, plaintext);
  }

  /// Encrypts arbitrary UTF-8 text (e.g. compressed config snapshot) with the unlocked vault key.
  String encryptBytes(Uint8List plaintext) {
    final env = tryEncryptBytes(plaintext);
    if (env == null) throw StateError('凭据库未解锁');
    return env;
  }

  /// Decrypts an envelope created by [encryptBytes]. Returns `null` if locked or tampered.
  Uint8List? decryptBytes(String envelope) {
    final key = _derivedKey;
    if (key == null) return null;
    touchActivity();
    return decryptBytesWithKey(key, envelope);
  }

  Future<void> resetVault() async {
    lock();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_vaultKey);
  }

  String _encodeVaultEnvelope({
    required Uint8List key,
    required Uint8List salt,
    required int iterations,
  }) {
    final iv = _randomBytes(_ivBytes);
    final payload = <String, dynamic>{
      for (final e in _secrets.entries) e.key: e.value.toJson(),
      if (_appSecrets.isNotEmpty) _appSecretsSlot: _appSecrets,
    };
    final ct = encryptAesGcm(key, iv, Uint8List.fromList(utf8.encode(jsonEncode(payload))));
    return jsonEncode({
      'v': 1,
      'n': iterations,
      's': base64Encode(salt),
      'i': base64Encode(iv),
      'c': base64Encode(ct),
    });
  }

  Future<void> _persist() async {
    final key = _derivedKey;
    final salt = _salt;
    if (key == null || salt == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _vaultKey,
      _encodeVaultEnvelope(key: key, salt: salt, iterations: _activeIterations),
    );
  }
}

/// Persistence for session profiles (secret-free), TOFU known hosts, highlight rules, and quick buttons.
class TerminalStore {
  static const String _profilesKey = 'np_term_profiles_v1';
  static const String _knownHostsKey = 'np_term_known_hosts_v1';
  static const String _buttonsKey = 'np_term_buttons_v1';
  static const String _highlightsKey = 'np_term_highlights_v1';

  static Future<List<TerminalSessionProfile>> loadProfiles() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_profilesKey);
      if (raw == null || raw.isEmpty) return const [];
      final list = jsonDecode(raw);
      if (list is! List) return const [];
      return list
          .whereType<Map<String, dynamic>>()
          .map(TerminalSessionProfile.fromJson)
          .where((p) => p.id.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<void> saveProfiles(List<TerminalSessionProfile> profiles) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_profilesKey, jsonEncode(profiles.map((p) => p.toJson()).toList()));
  }

  /// Exports session profiles JSON strictly omitting all passwords / private keys.
  static String exportProfilesJson(List<TerminalSessionProfile> profiles) {
    return const JsonEncoder.withIndent('  ').convert({
      'app': 'NetPulse',
      'type': 'terminal-sessions',
      'version': 1,
      'note': 'Secrets (passwords & private keys) are intentionally omitted on export.',
      'sessions': profiles.map((p) => p.toJson(forExport: true)).toList(),
    });
  }

  static List<TerminalSessionProfile> importProfilesJson(String raw) {
    final decoded = jsonDecode(raw);
    final list = decoded is Map ? decoded['sessions'] : decoded;
    if (list is! List) throw const FormatException('无效的会话导出格式');
    return list
        .whereType<Map<String, dynamic>>()
        .map((m) => TerminalSessionProfile.fromJson({...m, 'hasSavedSecret': false}))
        .toList();
  }

  static Future<Map<String, KnownHostEntry>> loadKnownHosts() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_knownHostsKey);
      if (raw == null || raw.isEmpty) return {};
      final list = jsonDecode(raw);
      if (list is! List) return {};
      final out = <String, KnownHostEntry>{};
      for (final item in list.whereType<Map<String, dynamic>>()) {
        final e = KnownHostEntry.fromJson(item);
        if (e.hostKeyId.isNotEmpty) out[e.hostKeyId] = e;
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  static Future<void> saveKnownHost(KnownHostEntry entry) async {
    final map = await loadKnownHosts();
    map[entry.hostKeyId] = entry;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_knownHostsKey, jsonEncode(map.values.map((e) => e.toJson()).toList()));
  }

  static Future<List<QuickButton>> loadQuickButtons() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_buttonsKey);
      if (raw == null || raw.isEmpty) return List<QuickButton>.from(kDefaultQuickButtons);
      final list = jsonDecode(raw);
      if (list is! List) return List<QuickButton>.from(kDefaultQuickButtons);
      return list.whereType<Map<String, dynamic>>().map(QuickButton.fromJson).toList();
    } catch (_) {
      return List<QuickButton>.from(kDefaultQuickButtons);
    }
  }

  static Future<void> saveQuickButtons(List<QuickButton> buttons) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_buttonsKey, jsonEncode(buttons.map((b) => b.toJson()).toList()));
  }

  static Future<List<HighlightRule>> loadHighlightRules() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_highlightsKey);
      if (raw == null || raw.isEmpty) return List<HighlightRule>.from(kDefaultHighlightRules);
      final list = jsonDecode(raw);
      if (list is! List) return List<HighlightRule>.from(kDefaultHighlightRules);
      return list
          .whereType<Map<String, dynamic>>()
          .map(HighlightRule.fromJson)
          .where((r) => r.name.isNotEmpty && r.pattern.isNotEmpty)
          .toList();
    } catch (_) {
      return List<HighlightRule>.from(kDefaultHighlightRules);
    }
  }

  static Future<void> saveHighlightRules(List<HighlightRule> rules) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_highlightsKey, jsonEncode(rules.map((r) => r.toJson()).toList()));
  }
}

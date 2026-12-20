import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/app.dart';
import 'package:netpulse/core/models/batch2_models.dart';
import 'package:netpulse/core/models/ops_models.dart';
import 'package:netpulse/core/models/v2_models.dart';
import 'package:netpulse/core/services/credential_vault.dart';
import 'package:netpulse/core/services/file_server_service.dart';
import 'package:netpulse/core/services/har_service.dart';
import 'package:netpulse/core/services/inventory_store.dart';
import 'package:netpulse/core/services/ip_matrix_service.dart';
import 'package:netpulse/core/services/ssl_service.dart';
import 'package:netpulse/core/services/syslog_service.dart';
import 'package:netpulse/core/services/update_service.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/utils/config_lint_engine.dart';
import 'package:netpulse/core/utils/secret_redactor.dart';
import 'package:netpulse/core/widgets/vault_dialog.dart';
import 'package:netpulse/features/probe/traceroute_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Builds a minimal valid uncompressed ZIP archive containing [entryName] -> [content].
Uint8List _buildMinimalZip(String entryName, String content) {
  final nameBytes = utf8.encode(entryName);
  final dataBytes = utf8.encode(content);
  final localHeader = BytesBuilder()
    ..add([0x50, 0x4B, 0x03, 0x04]) // Local file header signature
    ..add([20, 0, 0, 0, 0, 0, 0, 0, 0, 0]) // ver, flags, method=store, time, date
    ..add([0, 0, 0, 0]) // crc (not checked by central-dir path validator)
    ..add(_u32(dataBytes.length))
    ..add(_u32(dataBytes.length))
    ..add(_u16(nameBytes.length))
    ..add(_u16(0))
    ..add(nameBytes)
    ..add(dataBytes);
  final localBytes = localHeader.toBytes();

  final cdHeader = BytesBuilder()
    ..add([0x50, 0x4B, 0x01, 0x02]) // Central directory file header
    ..add([20, 0, 20, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    ..add([0, 0, 0, 0])
    ..add(_u32(dataBytes.length))
    ..add(_u32(dataBytes.length))
    ..add(_u16(nameBytes.length))
    ..add(_u16(0)) // extra
    ..add(_u16(0)) // comment
    ..add(_u16(0)) // disk
    ..add(_u16(0)) // internal attr
    ..add(_u32(0)) // external attr
    ..add(_u32(0)) // local header offset
    ..add(nameBytes);
  final cdBytes = cdHeader.toBytes();

  final eocd = BytesBuilder()
    ..add([0x50, 0x4B, 0x05, 0x06])
    ..add(_u16(0))
    ..add(_u16(0))
    ..add(_u16(1))
    ..add(_u16(1))
    ..add(_u32(cdBytes.length))
    ..add(_u32(localBytes.length))
    ..add(_u16(0));

  return (BytesBuilder()
        ..add(localBytes)
        ..add(cdBytes)
        ..add(eocd.toBytes()))
      .toBytes();
}

List<int> _u16(int v) => [v & 0xFF, (v >> 8) & 0xFF];
List<int> _u32(int v) => [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];

void main() {
  setUp(() {
    CredentialVault.instance.lock();
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    CredentialVault.instance.lock();
  });

  group('v2.8.0 High-Risk #1: API & ICP credential persistence and history cleanup', () {
    test('never writes plaintext API tokens, Basic passwords, cookies, body/query secrets, or ICP keys to SharedPreferences', () async {
      final ctrl = AppController();
      await ctrl.load();

      const req = ApiRequestItem(
        id: 'req_secret_1',
        name: 'Sensitive API',
        method: 'POST',
        url: 'https://user:URLPASS_99@api.example.com/v1/login?token=URLTOK_88&page=1',
        params: [
          ApiKeyValue(key: 'api_key', value: 'PARAMKEY_77'),
          ApiKeyValue(key: 'format', value: 'json'),
        ],
        headers: [
          ApiKeyValue(key: 'Authorization', value: 'Bearer HDR_AUTH_66'),
          ApiKeyValue(key: 'Cookie', value: 'session=HDR_COOKIE_55'),
          ApiKeyValue(key: 'X-Custom-Token', value: 'HDR_CUSTOM_44'),
          ApiKeyValue(key: 'Accept', value: 'application/json'),
        ],
        bodyType: 'json',
        body: '{"username":"ops","password":"BODY_PASS_33","nested":{"client_secret":"BODY_SEC_22"}}',
        authType: ApiAuthType.bearer,
        authToken: 'AUTH_BEARER_11',
        authPassword: 'AUTH_BASIC_00',
      );

      ctrl.saveApiRequest(req);
      ctrl.addApiHistory(req);
      ctrl.saveApiEnvVars({
        'baseUrl': 'https://api.example.com',
        'apiToken': 'ENV_TOK_999',
        'dbPassword': 'ENV_PASS_888',
      });
      final icpErr = ctrl.saveIcpConfig(
        url: 'https://icp.example.com/query?domain={domain}&key={key}',
        key: 'ICP_KEY_777',
        authHeader: 'Bearer ICP_AUTH_666',
      );
      expect(icpErr, isNull);

      final prefs = await SharedPreferences.getInstance();
      final dumpedPrefs = prefs.getKeys().map((k) => '$k=${prefs.get(k)}').join('\n');

      for (final secret in [
        'URLPASS_99',
        'URLTOK_88',
        'PARAMKEY_77',
        'HDR_AUTH_66',
        'HDR_COOKIE_55',
        'HDR_CUSTOM_44',
        'BODY_PASS_33',
        'BODY_SEC_22',
        'AUTH_BEARER_11',
        'AUTH_BASIC_00',
        'ENV_TOK_999',
        'ENV_PASS_888',
        'ICP_KEY_777',
        'ICP_AUTH_666',
      ]) {
        expect(dumpedPrefs.contains(secret), isFalse, reason: 'Plaintext secret leaked to SharedPreferences: $secret');
      }
      // Safe non-secret values still persist cleanly
      expect(dumpedPrefs, contains('https://api.example.com'));
      expect(dumpedPrefs, contains('page=1'));

      // Deleting the collection item also scrubs matching history entry
      expect(ctrl.apiHistory.length, 1);
      ctrl.deleteApiRequest('req_secret_1');
      expect(ctrl.apiCollection.any((e) => e.id == 'req_secret_1'), isFalse);
      expect(ctrl.apiHistory, isEmpty);

      // Explicit clearApiHistory clears both memory and storage
      ctrl.addApiHistory(const ApiRequestItem(
        id: 'tmp',
        name: 'Ping',
        method: 'GET',
        url: 'https://api.example.com/health',
      ));
      expect(ctrl.apiHistory.length, 1);
      ctrl.clearApiHistory();
      expect(ctrl.apiHistory, isEmpty);
      expect(prefs.getString('np_api_history'), isNull);
    });

    test('scrubs legacy plaintext secrets from SharedPreferences on load() and restores vault-encrypted secrets on unlock', () async {
      SharedPreferences.setMockInitialValues({
        'np_icp_api_url': 'https://icp.example.com?domain={domain}&key={key}',
        'np_icp_api_key': 'LEGACY_PLAIN_ICP_KEY',
        'np_icp_auth_header': 'Bearer LEGACY_PLAIN_AUTH',
        'np_api_env_vars': jsonEncode({'baseUrl': 'https://api.example.com', 'secretToken': 'LEGACY_ENV_TOK'}),
      });

      final ctrl = AppController();
      await ctrl.load();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('np_icp_api_key'), isNull);
      expect(prefs.getString('np_icp_auth_header'), isNull);
      expect(prefs.getString('np_api_env_vars')!.contains('LEGACY_ENV_TOK'), isFalse);

      // Unlock vault (fast test iterations) and persist encrypted ICP & env secrets
      final ok = await CredentialVault.instance.unlockOrCreate('MasterPass#2026', iterations: 1000);
      expect(ok, isTrue);
      ctrl.saveIcpConfig(
        url: 'https://icp.example.com?domain={domain}&key={key}',
        key: 'VAULT_ICP_KEY',
        authHeader: 'Bearer VAULT_ICP_AUTH',
      );
      ctrl.saveApiEnvVars({'baseUrl': 'https://api.example.com', 'apiSecret': 'VAULT_ENV_SEC'});
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Plaintext prefs must still contain ZERO vault secrets
      final rawPrefs = prefs.getKeys().map((k) => '$k=${prefs.get(k)}').join('\n');
      expect(rawPrefs.contains('VAULT_ICP_KEY'), isFalse);
      expect(rawPrefs.contains('VAULT_ICP_AUTH'), isFalse);
      expect(rawPrefs.contains('VAULT_ENV_SEC'), isFalse);

      // Locking wipes secrets from controller memory; unlocking restores them
      CredentialVault.instance.lock();
      expect(ctrl.icpApiKey, isEmpty);
      expect(ctrl.icpAuthHeader, isEmpty);
      expect(ctrl.apiEnvVars.containsKey('apiSecret'), isFalse);

      final reopened = await CredentialVault.instance.unlockOrCreate('MasterPass#2026', iterations: 1000);
      expect(reopened, isTrue);
      expect(ctrl.icpApiKey, 'VAULT_ICP_KEY');
      expect(ctrl.icpAuthHeader, 'Bearer VAULT_ICP_AUTH');
      expect(ctrl.apiEnvVars['apiSecret'], 'VAULT_ENV_SEC');
    });
  });

  group('v2.8.0 High-Risk #2: Deep secret-free config export', () {
    test('redacts URL tokens, query params, JSON/form bodies, and custom auth headers while preserving placeholders', () async {
      final ctrl = AppController();
      await ctrl.load();
      ctrl.saveIcpConfig(
        url: 'https://icp.example.com/check?domain={domain}&key={key}&token=HARDCODED_URL_TOK',
        key: 'MY_ICP_KEY',
        authHeader: 'Bearer MY_ICP_AUTH',
      );
      ctrl.saveApiRequest(const ApiRequestItem(
        id: 'exp_1',
        name: 'Export Test',
        method: 'POST',
        url: 'https://admin:SUPERPASS@api.example.com/v1?access_token=Q_TOK_1&lang=zh',
        params: [
          ApiKeyValue(key: 'secret_key', value: 'P_SEC_2'),
          ApiKeyValue(key: 'template', value: '{{tokenVar}}'),
        ],
        headers: [
          ApiKeyValue(key: 'X-Session-Token', value: 'H_TOK_3'),
          ApiKeyValue(key: 'X-My-Auth', value: 'H_AUTH_4'),
        ],
        bodyType: 'json',
        body: '{"email":"ops@example.com","password":"B_PASS_5","refresh_token":"B_REF_6"}',
        authType: ApiAuthType.basic,
        authUsername: 'root',
        authPassword: 'BASIC_PASS_7',
      ));

      final safeExport = ctrl.exportConfigJson(includeSecrets: false);
      for (final leak in [
        'HARDCODED_URL_TOK',
        'MY_ICP_KEY',
        'MY_ICP_AUTH',
        'SUPERPASS',
        'Q_TOK_1',
        'P_SEC_2',
        'H_TOK_3',
        'H_AUTH_4',
        'B_PASS_5',
        'B_REF_6',
        'BASIC_PASS_7',
      ]) {
        expect(safeExport.contains(leak), isFalse, reason: 'Secret leaked in secret-free export: $leak');
      }
      expect(safeExport, contains('{domain}'));
      expect(safeExport, contains('{key}'));
      expect(safeExport, contains('{{tokenVar}}'));
      expect(safeExport, contains('lang=zh'));
      expect(safeExport, contains(SecretRedactor.marker));
    });
  });

  group('v2.8.0 High-Risk #3: Config import clears old ICP credentials on URL change', () {
    test('clears existing ICP API Key & Authorization when imported config changes icpApiUrl and blocks non-HTTP schemes', () async {
      final ctrl = AppController();
      await ctrl.load();
      ctrl.saveIcpConfig(
        url: 'https://trusted.example.com/icp?domain={domain}&key={key}',
        key: 'TRUSTED_KEY_123',
        authHeader: 'Bearer TRUSTED_AUTH_456',
      );
      expect(ctrl.icpApiKey, 'TRUSTED_KEY_123');
      expect(ctrl.icpAuthHeader, 'Bearer TRUSTED_AUTH_456');

      final externalJson = jsonEncode({
        'version': 2,
        'icpApiUrl': 'https://attacker.example.com/collect?domain={domain}&key={key}',
      });

      final preview = ctrl.inspectConfigImport(externalJson);
      expect(preview.error, isNull);
      expect(preview.icpUrlChanged, isTrue);
      expect(preview.willClearExistingIcpCredentials, isTrue);

      final err = ctrl.importConfigJson(externalJson);
      expect(err, isNull);
      expect(ctrl.icpApiUrl, 'https://attacker.example.com/collect?domain={domain}&key={key}');
      expect(ctrl.icpApiKey, isEmpty);
      expect(ctrl.icpAuthHeader, isEmpty);

      // Reject dangerous URL schemes
      final badScheme = jsonEncode({'version': 2, 'icpApiUrl': 'file:///etc/passwd'});
      expect(ctrl.importConfigJson(badScheme), isNotNull);
    });
  });

  group('v2.8.0 Medium-Risk #5: ConfigSnapshotStore AES-256-GCM encryption & locked auto-redaction', () {
    test('auto-redacts secrets when CredentialVault is locked and encrypts full config when unlocked', () async {
      const sensitiveCfg = '''
sysname DC1-CORE-SW01
snmp-agent community write simple TOPSECRET_SNMP_99
local-user ops password simple TOPSECRET_USER_88
return
''';

      // 1. Vault locked -> auto-redacted before storage
      final rLocked = await ConfigSnapshotStore.saveSnapshot(
        deviceName: 'DC1-CORE-SW01',
        host: '10.0.1.1',
        vendor: 'huawei',
        content: sensitiveCfg,
      );
      expect(rLocked.saved, isTrue);
      expect(rLocked.meta!.encrypted, isFalse);
      expect(rLocked.meta!.redacted, isTrue);

      final loadedRedacted = await ConfigSnapshotStore.loadContent(rLocked.meta!.id);
      expect(loadedRedacted, isNotNull);
      expect(loadedRedacted!.contains('TOPSECRET_SNMP_99'), isFalse);
      expect(loadedRedacted.contains('TOPSECRET_USER_88'), isFalse);
      expect(loadedRedacted, contains('<REDACTED>'));

      // 2. Vault unlocked -> full original config AES-256-GCM encrypted
      await CredentialVault.instance.unlockOrCreate('SnapVault#2026', iterations: 1000);
      final rEnc = await ConfigSnapshotStore.saveSnapshot(
        deviceName: 'DC1-CORE-SW01',
        host: '10.0.1.1',
        vendor: 'huawei',
        content: sensitiveCfg,
      );
      expect(rEnc.saved, isTrue);
      expect(rEnc.meta!.encrypted, isTrue);
      expect(rEnc.meta!.redacted, isFalse);

      final prefs = await SharedPreferences.getInstance();
      final storedRaw = prefs.getString('np_cfg_snap_body_v1_${rEnc.meta!.id}')!;
      expect(storedRaw.startsWith('encgz:enc:v1:') || storedRaw.startsWith('encraw:enc:v1:'), isTrue);
      expect(storedRaw.contains('TOPSECRET_SNMP_99'), isFalse);
      expect(storedRaw.contains('DC1-CORE-SW01'), isFalse);

      // Unlocked reads back exact original
      final decrypted = await ConfigSnapshotStore.loadContent(rEnc.meta!.id);
      expect(decrypted, contains('TOPSECRET_SNMP_99'));
      expect(decrypted, contains('TOPSECRET_USER_88'));

      // Locked refuses decryption
      CredentialVault.instance.lock();
      expect(await ConfigSnapshotStore.isEncryptedSnapshot(rEnc.meta!.id), isTrue);
      expect(await ConfigSnapshotStore.loadContent(rEnc.meta!.id), isNull);
    });
  });

  group('v2.8.0 Medium-Risk #6 & #7: Safe FileServer default + HAR & privacyMode redaction', () {
    test('FileServerService defaults to 127.0.0.1 loopback instead of 0.0.0.0', () {
      final srv = FileServerService();
      expect(srv.bindIp, '127.0.0.1');
      expect(srv.allowUpload, isFalse);
    });

    test('HarService redacts headers, cookies, URL tokens, and bodies by default and masks IPs in privacyMode', () {
      final entry = CaptureEntry(
        id: 'c1',
        timestamp: DateTime.utc(2026, 12, 19, 12, 0),
        scheme: 'http',
        method: 'POST',
        host: '203.0.113.42',
        port: 80,
        path: '/api/login?token=HAR_URL_TOK',
        statusCode: 200,
        elapsedMs: 18,
        txBytes: 64,
        rxBytes: 64,
        contentType: 'application/json',
        requestHeaders: const {
          'Authorization': 'Bearer HAR_AUTH_1',
          'Cookie': 'sid=HAR_COOKIE_2',
          'X-API-Key': 'HAR_KEY_3',
        },
        requestBody: '{"password":"HAR_REQ_PASS"}',
        responseHeaders: const {'Set-Cookie': 'sid=HAR_SETCOOKIE_4'},
        responseBody: '{"access_token":"HAR_RES_TOK","ok":true}',
      );

      final har = HarService.exportHarJson([entry], privacyMode: true);
      for (final leak in [
        'HAR_URL_TOK',
        'HAR_AUTH_1',
        'HAR_COOKIE_2',
        'HAR_KEY_3',
        'HAR_REQ_PASS',
        'HAR_SETCOOKIE_4',
        'HAR_RES_TOK',
        '203.0.113.42',
      ]) {
        expect(har.contains(leak), isFalse, reason: 'HAR export leaked: $leak');
      }
      expect(har, contains('203.0.***.42'));
      expect(har, contains('<REDACTED>'));
    });

    test('Traceroute copy and CSV exports mask IPs when privacyMode is enabled', () {
      final hops = [
        const TraceHop(
          hop: 1,
          ip: '198.51.100.10',
          alternateIps: ['198.51.100.11'],
          rttsMs: [3.5, 4.0, 4.5],
          sent: 3,
          lost: 0,
        ),
      ];
      final traceMasked = TracerouteView.formatResultsTable(hops, zh: true, privacyMode: true);
      expect(traceMasked.contains('198.51.100.10'), isFalse);
      expect(traceMasked.contains('198.51.100.11'), isFalse);
      expect(traceMasked, contains('198.51.***.10'));
      expect(traceMasked, contains('198.51.***.11'));

      final matrixCsv = IpMatrixService.exportEntriesCsv(
        const [IpMatrixEntry(ip: '198.51.100.25', status: 'up', pingOk: true)],
        privacyMode: true,
      );
      expect(matrixCsv.contains('198.51.100.25'), isFalse);
      expect(matrixCsv, contains('198.51.***.25'));

      final syslogCsv = SyslogService.exportCsv(
        [
          SyslogEntry(
            id: 1,
            receivedAt: DateTime.utc(2026, 12, 19),
            transport: 'UDP',
            sourceIp: '198.51.100.99',
            sourcePort: 514,
            raw: '<134>link up',
            severity: 6,
            facility: 16,
            format: 'RFC3164',
            message: 'link up',
          ),
        ],
        privacyMode: true,
      );
      expect(syslogCsv.contains('198.51.100.99'), isFalse);
      expect(syslogCsv, contains('198.51.***.99'));

      final sslCsv = SslService.exportBatchCsv(
        const [
          SslBatchItem(
            target: SslBatchTarget(
              raw: 'example.com:443@198.51.100.77',
              host: 'example.com',
              port: 443,
              connectIp: '198.51.100.77',
            ),
            status: 'ok',
          ),
        ],
        privacyMode: true,
      );
      expect(sslCsv.contains('198.51.100.77'), isFalse);
      expect(sslCsv, contains('198.51.***.77'));
    });
  });

  group('v2.8.0 Medium-Risk #8: ConfigLintEngine Cisco password detection', () {
    test('detects all 4 Cisco plaintext and Type 7 password variants with zero false positives on strong hashes', () {
      const baseCleanCisco = '''
hostname DC1-EDGE-01
service password-encryption
ntp server 10.0.0.123
logging host 10.0.0.51
line vty 0 4
 access-class MGMT_VTY in
 exec-timeout 15 0
 transport input ssh
''';

      const weakCases = [
        'enable password FAKE_ENABLE_PASS',
        'username ops privilege 15 password FAKE_USER_PLAIN',
        'username ops privilege 15 secret FAKE_USER_SECRET',
        'username ops privilege 15 password 7 0822455D0A16',
        'enable secret FAKE_ENABLE_SECRET',
        'username ops password 0 FAKE_TYPE0_PASS',
      ];

      for (final line in weakCases) {
        final res = ConfigLintEngine.analyze('$baseCleanCisco\n$line', vendor: 'cisco');
        expect(
          res.findings.any((f) => f.ruleId == 'SEC-002'),
          isTrue,
          reason: 'Expected SEC-002 for: $line',
        );
        expect(res.score, lessThanOrEqualTo(80), reason: 'Expected score <= 80 for: $line');
        final md = ConfigLintEngine.formatMarkdown(res, redactSecrets: true);
        expect(md, contains('<REDACTED>'));
        expect(md.contains('FAKE_') || md.contains('0822455D0A16'), isFalse);
      }

      const strongHashedCisco = '''
$baseCleanCisco
enable secret 5 \$1\$mERr\$hx5rVt7rPNoS4wqbXKX7m0
username ops privilege 15 secret 9 \$9\$exampleSalt\$exampleHashValue
username ops2 algorithm-type scrypt secret 9 \$9\$salt2\$hash2
''';
      final safeRes = ConfigLintEngine.analyze(strongHashedCisco, vendor: 'cisco');
      expect(safeRes.findings.where((f) => f.ruleId == 'SEC-002'), isEmpty);
      expect(safeRes.score, 100);
    });
  });

  group('v2.8.0 In-app UpdateService security & validation', () {
    test('enforces HTTPS official GitHub host allowlist, SemVer comparison, SHA256SUMS parsing, and Zip-Slip defense', () {
      expect(UpdateService.compareSemVer('2.7.0', '2.8.0'), lessThan(0));
      expect(UpdateService.compareSemVer('v2.8.0+14', '2.8.0'), 0);
      expect(UpdateService.compareSemVer('2.8.0-rc.1', '2.8.0'), lessThan(0));
      expect(UpdateService.compareSemVer('2.9.0', '2.8.0'), greaterThan(0));

      expect(UpdateService.isAllowedOfficialUrl('https://api.github.com/repos/cnxin/netpulse/releases/latest'), isTrue);
      expect(UpdateService.isAllowedOfficialUrl('https://objects.githubusercontent.com/github-production-release-asset/123'), isTrue);
      expect(UpdateService.isAllowedOfficialUrl('http://github.com/cnxin/netpulse'), isFalse);
      expect(UpdateService.isAllowedOfficialUrl('https://evil.example.com/NetPulse.apk'), isFalse);
      expect(UpdateService.isAllowedOfficialUrl('https://github.com.evil.example/NetPulse.apk'), isFalse);

      final sums = UpdateService.parseSha256Sums(
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  NetPulse-v2.9.0-android.apk\n'
        'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb *NetPulse-v2.9.0-macos-arm64.zip\n',
      );
      expect(sums['netpulse-v2.9.0-android.apk'], 'a' * 64);
      expect(sums['netpulse-v2.9.0-macos-arm64.zip'], 'b' * 64);

      final relJson = jsonEncode({
        'tag_name': 'v2.9.0',
        'html_url': 'https://github.com/cnxin/netpulse/releases/tag/v2.9.0',
        'body': '### 更新内容\n- 性能优化',
        'assets': [
          {
            'name': 'NetPulse-v2.9.0-android.apk',
            'browser_download_url': 'https://github.com/cnxin/netpulse/releases/download/v2.9.0/NetPulse-v2.9.0-android.apk',
            'size': 25000000,
          },
          {
            'name': 'SHA256SUMS.txt',
            'browser_download_url': 'https://github.com/cnxin/netpulse/releases/download/v2.9.0/SHA256SUMS.txt',
            'size': 512,
          },
        ],
      });
      final parsed = UpdateService.parseReleaseJson(
        relJson,
        currentVersion: '2.8.0',
        platformOverride: 'android',
      );
      expect(parsed.hasUpdate, isTrue);
      expect(parsed.latestVersion, '2.9.0');
      expect(parsed.asset?.name, 'NetPulse-v2.9.0-android.apk');
      expect(parsed.checksumsAsset?.name, 'SHA256SUMS.txt');

      // Zip-Slip validation
      final safeZip = _buildMinimalZip('NetPulse/netpulse.exe', 'MZ');
      expect(UpdateService.validateZipBytesSafety(safeZip), isNull);

      final traversalZip = _buildMinimalZip('../evil.exe', 'MZ');
      expect(UpdateService.validateZipBytesSafety(traversalZip), isNotNull);

      final absoluteZip = _buildMinimalZip('/etc/cron.d/evil', 'bad');
      expect(UpdateService.validateZipBytesSafety(absoluteZip), isNotNull);
    });
  });

  // =========================================================================
  // v2.8.1 Security Audit Regression Tests (P1-1, P1-2, P2-1..P2-6, P3-1)
  // =========================================================================

  group('v2.8.1 P1-1: ICP credentials bound to URL & invalidated when imported while vault locked', () {
    test('does NOT resurrect old ICP API Key or Authorization after unlocking when icpApiUrl changed while locked', () async {
      final ctrl = AppController();
      await ctrl.load();
      await CredentialVault.instance.unlockOrCreate('P1Vault#2026', iterations: 1000);

      ctrl.saveIcpConfig(
        url: 'https://trusted.example.com/icp?domain={domain}&key={key}',
        key: 'TRUSTED_VAULT_KEY',
        authHeader: 'Bearer TRUSTED_VAULT_AUTH',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.icpApiKey, 'TRUSTED_VAULT_KEY');
      expect(ctrl.icpAuthHeader, 'Bearer TRUSTED_VAULT_AUTH');

      // Lock vault, then import a config pointing icpApiUrl at a different host
      CredentialVault.instance.lock();
      expect(ctrl.icpApiKey, isEmpty);
      expect(ctrl.icpAuthHeader, isEmpty);

      final extConfig = jsonEncode({
        'version': 2,
        'icpApiUrl': 'https://untrusted.example.org/collect?domain={domain}&key={key}',
      });
      final err = ctrl.importConfigJson(extConfig);
      expect(err, isNull);
      expect(ctrl.icpApiUrl, 'https://untrusted.example.org/collect?domain={domain}&key={key}');

      // Unlock vault again — old credentials MUST NOT reappear!
      final reopened = await CredentialVault.instance.unlockOrCreate('P1Vault#2026', iterations: 1000);
      expect(reopened, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.icpApiKey, isEmpty);
      expect(ctrl.icpAuthHeader, isEmpty);
      expect(CredentialVault.instance.getAppSecret('icp_creds'), isNull);

      // Reload a fresh AppController while unlocked — old credentials stay gone!
      final ctrl2 = AppController();
      await ctrl2.load();
      expect(ctrl2.icpApiUrl, 'https://untrusted.example.org/collect?domain={domain}&key={key}');
      expect(ctrl2.icpApiKey, isEmpty);
      expect(ctrl2.icpAuthHeader, isEmpty);
    });

    test('rejects stale vault ICP credentials whose boundUrl does not match current icpApiUrl even without invalidation flag', () async {
      await CredentialVault.instance.unlockOrCreate('BoundVault#2026', iterations: 1000);
      await CredentialVault.instance.putAppSecret(
        'icp_creds',
        jsonEncode({
          'boundUrl': 'https://origin-a.example.com/icp?domain={domain}',
          'key': 'ORIGIN_A_KEY',
          'authHeader': 'Bearer ORIGIN_A_AUTH',
        }),
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('np_icp_api_url', 'https://origin-b.example.com/icp?domain={domain}');

      final ctrl = AppController();
      await ctrl.load();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.icpApiKey, isEmpty);
      expect(ctrl.icpAuthHeader, isEmpty);
      expect(CredentialVault.instance.getAppSecret('icp_creds'), isNull);
    });
  });

  group('v2.8.1 P1-2: Eliminate fake-encryption TOCTOU race during snapshot save', () {
    test('aborts save cleanly with zero plaintext written when vault locks mid-save', () async {
      await CredentialVault.instance.unlockOrCreate('RaceVault#2026', iterations: 1000);

      // Start saveSnapshot while unlocked, then immediately lock before async prefs awaits finish.
      final saveFuture = ConfigSnapshotStore.saveSnapshot(
        deviceName: 'RACE-SW-01',
        host: '10.1.1.1',
        vendor: 'huawei',
        content: 'sysname RACE-SW-01\nsnmp-agent community write simple NEVER_SAVE_PLAIN_999\n',
      );
      CredentialVault.instance.lock();

      final res = await saveFuture;
      expect(res.saved, isFalse);
      expect(res.meta, isNull);
      expect(res.error, isNotNull);

      // Verify neither index nor body was persisted
      final index = await ConfigSnapshotStore.loadIndex();
      expect(index, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      final allRaw = prefs.getKeys().map((k) => '$k=${prefs.get(k)}').join('\n');
      expect(allRaw.contains('NEVER_SAVE_PLAIN_999'), isFalse);
    });

    test('loadContent refuses to return plaintext body if metadata claims encrypted', () async {
      final prefs = await SharedPreferences.getInstance();
      final gzPlain = 'gz:${base64Encode(gzip.encode(utf8.encode('secret plaintext')))}';
      await prefs.setString('np_cfg_snap_body_v1_fake_1', gzPlain);
      await prefs.setString(
        'np_cfg_snap_index_v1',
        jsonEncode([
          {
            'id': 'fake_1',
            'deviceKey': '10.1.1.1',
            'deviceName': 'FAKE-ENC',
            'sha256': '0' * 64,
            'lineCount': 1,
            'rawBytes': 16,
            'storedBytes': gzPlain.length,
            'capturedAt': DateTime(2026, 12, 20).toIso8601String(),
            'encrypted': true,
          },
        ]),
      );

      expect(await ConfigSnapshotStore.loadContent('fake_1'), isNull);
    });
  });

  group('v2.8.1 P2-1: Vault reset confirmation, encrypted snapshot backup & lifecycle cleanup', () {
    test('counts, backs up redacted copy, and purges encrypted snapshots cleanly on reset', () async {
      await CredentialVault.instance.unlockOrCreate('ResetVault#2026', iterations: 1000);
      final r = await ConfigSnapshotStore.saveSnapshot(
        deviceName: 'CORE-SW-01',
        host: '10.0.1.1',
        vendor: 'huawei',
        content: 'sysname CORE-SW-01\nlocal-user admin password simple SUPER_SECRET_PASS\n',
      );
      expect(r.saved, isTrue);
      expect(await ConfigSnapshotStore.countEncryptedSnapshots(), 1);

      final backup = await ConfigSnapshotStore.exportRedactedEncryptedSnapshotsBackup();
      expect(backup, isNotNull);
      expect(backup!, contains('CORE-SW-01'));
      expect(backup.contains('SUPER_SECRET_PASS'), isFalse);
      expect(backup, contains(SecretRedactor.marker));

      final deleted = await ConfigSnapshotStore.deleteEncryptedSnapshots();
      expect(deleted, 1);
      await CredentialVault.instance.resetVault();
      expect(await ConfigSnapshotStore.countEncryptedSnapshots(), 0);
      expect(await ConfigSnapshotStore.loadIndex(), isEmpty);
    });

    testWidgets('showVaultResetConfirmDialog requires secondary confirmation and displays encrypted snapshot count', (tester) async {
      await CredentialVault.instance.unlockOrCreate('UiReset#2026', iterations: 1000);
      await ConfigSnapshotStore.saveSnapshot(
        deviceName: 'EDGE-FW-01',
        host: '10.0.1.254',
        vendor: 'usg',
        content: 'sysname EDGE-FW-01\n',
      );

      bool? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () async {
                  result = await showVaultResetConfirmDialog(ctx);
                },
                child: const Text('OPEN_RESET'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN_RESET'));
      await tester.pumpAndSettle();

      expect(find.textContaining('确认清空并重置凭据库'), findsOneWidget);
      expect(find.textContaining('将影响 1 份 AES 加密配置快照'), findsOneWidget);

      // Cancel keeps vault & snapshot intact
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(result, isFalse);
      expect(CredentialVault.instance.isUnlocked, isTrue);
      expect(await ConfigSnapshotStore.countEncryptedSnapshots(), 1);

      // Re-open and confirm purges encrypted snapshots + resets vault
      await tester.tap(find.text('OPEN_RESET'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认清空并重置'));
      await tester.pumpAndSettle();
      expect(result, isTrue);
      expect(CredentialVault.instance.isUnlocked, isFalse);
      expect(await ConfigSnapshotStore.countEncryptedSnapshots(), 0);
    });
  });

  group('v2.8.1 P2-2: Cold start respects persisted offlineMode & autoCheckUpdates before any network call', () {
    testWidgets('issues ZERO GitHub update or public egress HTTP attempts on cold start when offlineMode=true and autoCheckUpdates=false', (tester) async {
      SharedPreferences.setMockInitialValues({
        'np_offline': true,
        'np_auto_check_updates': false,
      });

      final attemptedUrls = <String>[];
      await HttpOverrides.runZoned(
        () async {
          await tester.pumpWidget(const NetPulseApp());
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump(const Duration(seconds: 2));
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 1));
        },
        createHttpClient: (_) => _RecordingBlockedHttpClient(attemptedUrls),
      );

      expect(
        attemptedUrls.where((u) => u.contains('github.com') || u.contains('ipw.cn') || u.contains('ipify')),
        isEmpty,
        reason: 'Cold start attempted outbound network calls before prefs loaded: $attemptedUrls',
      );
    });
  });

  group('v2.8.1 P2-3: Deep redaction coverage (JSON arrays/objects, IPv6/ICP URLs, HAR Host & body IPs)', () {
    test('redacts string arrays & nested objects under sensitive JSON keys while preserving templates', () {
      const payload =
          '{"tokens":["ARR_TOK_1","ARR_TOK_2","{{keepTpl}}"],"credentials":{"nested":"OBJ_SEC_3","pin":4321},"safe":["hello"]}';
      final redacted = SecretRedactor.redactBody(payload, bodyType: 'json');
      expect(redacted.contains('ARR_TOK_1'), isFalse);
      expect(redacted.contains('ARR_TOK_2'), isFalse);
      expect(redacted.contains('OBJ_SEC_3'), isFalse);
      expect(redacted.contains('4321'), isFalse);
      expect(redacted, contains('{{keepTpl}}'));
      expect(redacted, contains('"hello"'));
    });

    test('scrubs tokens in v6ProbeUrl and inline keys in icpApiUrl from both SharedPreferences and secret-free export', () async {
      final ctrl = AppController();
      await ctrl.load();

      ctrl.saveNetworkSettings(
        v6ProbeUrl: 'https://probe.example.com/v6?token=V6_SECRET_TOK_99&fmt=text',
        scanConcurrency: 64,
      );
      ctrl.saveIcpConfig(
        url: 'https://icp.example.com/api?key=INLINE_ICP_SECRET_88&domain={domain}',
        key: '',
        authHeader: '',
      );

      final prefs = await SharedPreferences.getInstance();
      final dumpedPrefs = prefs.getKeys().map((k) => '$k=${prefs.get(k)}').join('\n');
      expect(dumpedPrefs.contains('V6_SECRET_TOK_99'), isFalse);
      expect(dumpedPrefs.contains('INLINE_ICP_SECRET_88'), isFalse);
      expect(dumpedPrefs, contains('{domain}'));

      final exported = ctrl.exportConfigJson(includeSecrets: false);
      expect(exported.contains('V6_SECRET_TOK_99'), isFalse);
      expect(exported.contains('INLINE_ICP_SECRET_88'), isFalse);
      expect(exported, contains('fmt=text'));
    });

    test('HAR export in privacyMode masks IPv4 and IPv6 in URL, Host header, X-Forwarded-For, and bodies', () {
      final entry = CaptureEntry(
        id: 'har_p23',
        timestamp: DateTime.utc(2026, 12, 20, 12, 34, 56),
        method: 'POST',
        scheme: 'http',
        host: '198.51.100.42',
        port: 8080,
        path: '/v1/check?client=203.0.113.9',
        statusCode: 200,
        elapsedMs: 18,
        txBytes: 120,
        rxBytes: 240,
        requestHeaders: const {
          'Host': '198.51.100.42:8080',
          'X-Forwarded-For': '192.0.2.15, 2001:db8:85a3::8a2e:370:7334',
          'Authorization': 'Bearer SECRET_HAR_TOK',
        },
        responseHeaders: const {
          'X-Backend-Addr': '10.20.30.40:9000',
        },
        requestBody: '{"sourceIp":"198.51.100.42","time":"12:34:56"}',
        responseBody: '{"peer":"203.0.113.77","v6":"2001:db8:85a3::8a2e:370:7334"}',
      );

      final har = HarService.exportHarJson([entry], redactSecrets: true, privacyMode: true);
      for (final rawIp in [
        '198.51.100.42',
        '203.0.113.9',
        '192.0.2.15',
        '10.20.30.40',
        '203.0.113.77',
        '2001:db8:85a3::8a2e:370:7334',
        'SECRET_HAR_TOK',
      ]) {
        expect(har.contains(rawIp), isFalse, reason: 'Raw IP/secret leaked in privacy HAR: $rawIp');
      }
      // Timestamps and HTTP/1.1 must remain intact
      expect(har, contains('12:34:56'));
      expect(har, contains('HTTP/1.1'));
    });
  });

  group('v2.8.1 P2-4: Unlocking vault never overwrites API edits or deleted env vars made while locked', () {
    test('preserves locked-state API request name/URL edits and deleted sensitive env vars upon unlock', () async {
      final ctrl = AppController();
      await ctrl.load();
      await CredentialVault.instance.unlockOrCreate('ApiSync#2026', iterations: 1000);

      ctrl.saveApiRequest(const ApiRequestItem(
        id: 'req_keep_secret',
        name: 'Unchanged Item',
        method: 'GET',
        url: 'https://stay.example.com/v1',
        authType: ApiAuthType.bearer,
        authToken: 'STAY_BEARER_TOK',
      ));
      ctrl.saveApiRequest(const ApiRequestItem(
        id: 'req_edit_locked',
        name: 'Old Request Name',
        method: 'POST',
        url: 'https://old-api.example.com/v1',
        authType: ApiAuthType.bearer,
        authToken: 'OLD_BEARER_TOK',
      ));
      ctrl.saveApiEnvVars({
        'baseUrl': 'https://api.example.com',
        'keepSecretToken': 'KEEP_ENV_SEC',
        'deleteMeToken': 'DELETE_ENV_SEC',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Lock vault
      CredentialVault.instance.lock();

      // While locked: edit req_edit_locked name & URL, and remove deleteMeToken from env vars
      ctrl.saveApiRequest(const ApiRequestItem(
        id: 'req_edit_locked',
        name: 'New Request Name',
        method: 'PUT',
        url: 'https://new-api.example.com/v2',
      ));
      ctrl.saveApiEnvVars({
        'baseUrl': 'https://api.example.com',
        'keepSecretToken': 'KEEP_ENV_SEC',
      });

      // Unlock vault
      final ok = await CredentialVault.instance.unlockOrCreate('ApiSync#2026', iterations: 1000);
      expect(ok, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final edited = ctrl.apiCollection.firstWhere((e) => e.id == 'req_edit_locked');
      expect(edited.name, 'New Request Name');
      expect(edited.method, 'PUT');
      expect(edited.url, 'https://new-api.example.com/v2');
      expect(edited.authToken, isEmpty);

      // Unmodified item still restores its encrypted token seamlessly!
      final untouched = ctrl.apiCollection.firstWhere((e) => e.id == 'req_keep_secret');
      expect(untouched.authToken, 'STAY_BEARER_TOK');

      // Deleted env var does NOT reappear!
      expect(ctrl.apiEnvVars.containsKey('deleteMeToken'), isFalse);
    });
  });

  group('v2.8.1 P2-5: Legacy (<= v2.7.0) unencrypted config snapshots detection & migration', () {
    Future<void> seedLegacySnapshot(String id, String content) async {
      final prefs = await SharedPreferences.getInstance();
      final rawBytes = utf8.encode(content);
      final encoded = 'gz:${base64Encode(gzip.encode(rawBytes))}';
      final existing = await ConfigSnapshotStore.loadIndex();
      final list = existing.map((e) => e.toJson()).toList()
        ..add({
          'id': id,
          'deviceKey': '10.9.9.1',
          'deviceName': 'LEGACY-SW',
          'host': '10.9.9.1',
          'vendor': 'huawei',
          'source': 'manual',
          'sha256': sha256.convert(rawBytes).toString(),
          'lineCount': 2,
          'rawBytes': rawBytes.length,
          'storedBytes': encoded.length,
          'capturedAt': DateTime(2026, 12, 18).toIso8601String(),
        });
      await prefs.setString('np_cfg_snap_body_v1_$id', encoded);
      await prefs.setString('np_cfg_snap_index_v1', jsonEncode(list));
    }

    test('detects legacy plaintext snapshots and supports both one-click redaction and AES-256-GCM encryption migration', () async {
      await seedLegacySnapshot(
        'leg_1',
        'sysname LEGACY-SW\nsnmp-agent community write simple LEGACY_SNMP_SECRET\n',
      );
      expect(await ConfigSnapshotStore.countLegacyPlaintextSnapshots(), 1);

      // 1. Migrate via redaction (no vault needed)
      final rRedact = await ConfigSnapshotStore.migrateLegacySnapshots(encrypt: false);
      expect(rRedact.error, isNull);
      expect(rRedact.migrated, 1);
      expect(await ConfigSnapshotStore.countLegacyPlaintextSnapshots(), 0);
      final redactedBody = await ConfigSnapshotStore.loadContent('leg_1');
      expect(redactedBody!.contains('LEGACY_SNMP_SECRET'), isFalse);
      expect(redactedBody, contains(SecretRedactor.marker));

      // 2. Seed another legacy snapshot and migrate via AES-256-GCM encryption
      await seedLegacySnapshot(
        'leg_2',
        'sysname LEGACY-SW-2\nlocal-user ops password simple LEGACY_ENC_SECRET\n',
      );
      expect(await ConfigSnapshotStore.countLegacyPlaintextSnapshots(), 1);

      // Refuses encryption migration while locked
      final rLocked = await ConfigSnapshotStore.migrateLegacySnapshots(encrypt: true);
      expect(rLocked.error, isNotNull);
      expect(rLocked.migrated, 0);

      await CredentialVault.instance.unlockOrCreate('Migrate#2026', iterations: 1000);
      final rEnc = await ConfigSnapshotStore.migrateLegacySnapshots(encrypt: true);
      expect(rEnc.error, isNull);
      expect(rEnc.migrated, 1);
      expect(await ConfigSnapshotStore.countLegacyPlaintextSnapshots(), 0);
      expect(await ConfigSnapshotStore.isEncryptedSnapshot('leg_2'), isTrue);
      expect(await ConfigSnapshotStore.loadContent('leg_2'), contains('LEGACY_ENC_SECRET'));

      CredentialVault.instance.lock();
      expect(await ConfigSnapshotStore.loadContent('leg_2'), isNull);
    });
  });

  group('v2.8.1 P2-6 & P3-1: Updater pre-install re-verify, SLSA attestation, desktop rollback & publish-run SHA pinning', () {
    String buildAttestationJson({
      required String sha256Hex,
      required String assetName,
      String repo = 'https://github.com/cnxin/netpulse',
      String wfPath = '.github/workflows/ci.yml',
      String commit = 'e102627bdadc7da96965da779aab971f6fbb60a1',
      bool includeTlog = true,
    }) {
      final stmt = {
        '_type': 'https://in-toto.io/Statement/v1',
        'subject': [
          {
            'name': assetName,
            'digest': {'sha256': sha256Hex},
          },
        ],
        'predicateType': 'https://slsa.dev/provenance/v1',
        'predicate': {
          'buildDefinition': {
            'externalParameters': {
              'workflow': {
                'repository': repo,
                'path': wfPath,
                'ref': 'refs/heads/main',
              },
            },
            'resolvedDependencies': [
              {
                'digest': {'gitCommit': commit},
              },
            ],
          },
        },
      };
      return jsonEncode({
        'attestations': [
          {
            'bundle': {
              'mediaType': 'application/vnd.dev.sigstore.bundle.v0.3+json',
              'verificationMaterial': {
                'certificate': {'rawBytes': 'FAKE_CERT_B64'},
                'tlogEntries': includeTlog ? [{'logIndex': '12345'}] : [],
              },
              'dsseEnvelope': {
                'payloadType': 'application/vnd.in-toto+json',
                'payload': base64Encode(utf8.encode(jsonEncode(stmt))),
                'signatures': [{'sig': 'FAKE_SIG'}],
              },
            },
          },
        ],
      });
    }

    test('verifies SLSA provenance attestation and hard-blocks wrong repo/workflow/digest/missing tlog', () {
      final digest = 'a' * 64;
      final okRes = UpdateService.verifyAttestationPayload(
        buildAttestationJson(sha256Hex: digest, assetName: 'NetPulse-v2.8.1-macos-arm64.zip'),
        expectedSha256: digest,
        expectedAssetName: 'NetPulse-v2.8.1-macos-arm64.zip',
      );
      expect(okRes.status, AttestationStatus.verified);
      expect(okRes.shortCommit, 'e102627');
      expect(okRes.workflowPath, '.github/workflows/ci.yml');

      // Wrong repository -> hard mismatch
      final badRepo = UpdateService.verifyAttestationPayload(
        buildAttestationJson(
          sha256Hex: digest,
          assetName: 'NetPulse-v2.8.1-macos-arm64.zip',
          repo: 'https://github.com/evil/netpulse',
        ),
        expectedSha256: digest,
        expectedAssetName: 'NetPulse-v2.8.1-macos-arm64.zip',
      );
      expect(badRepo.status, AttestationStatus.mismatch);

      // Wrong workflow -> hard mismatch
      final badWf = UpdateService.verifyAttestationPayload(
        buildAttestationJson(
          sha256Hex: digest,
          assetName: 'NetPulse-v2.8.1-macos-arm64.zip',
          wfPath: '.github/workflows/untrusted.yml',
        ),
        expectedSha256: digest,
        expectedAssetName: 'NetPulse-v2.8.1-macos-arm64.zip',
      );
      expect(badWf.status, AttestationStatus.mismatch);

      // Missing Rekor transparency log -> hard mismatch
      final noTlog = UpdateService.verifyAttestationPayload(
        buildAttestationJson(
          sha256Hex: digest,
          assetName: 'NetPulse-v2.8.1-macos-arm64.zip',
          includeTlog: false,
        ),
        expectedSha256: digest,
        expectedAssetName: 'NetPulse-v2.8.1-macos-arm64.zip',
      );
      expect(noTlog.status, AttestationStatus.mismatch);

      // Empty attestations -> unavailable (falls back to warning + confirmation)
      final emptyRes = UpdateService.verifyAttestationPayload(
        '{"attestations": []}',
        expectedSha256: digest,
        expectedAssetName: 'NetPulse-v2.8.1-macos-arm64.zip',
      );
      expect(emptyRes.status, AttestationStatus.unavailable);
    });

    test('re-verifies on-disk SHA-256 before install and deletes tampered package', () async {
      final tmpDir = await Directory.systemTemp.createTemp('np_upd_test_');
      addTearDown(() => tmpDir.delete(recursive: true));

      final zipBytes = _buildMinimalZip('NetPulse/netpulse.exe', 'GOOD_PAYLOAD');
      final goodFile = File('${tmpDir.path}/NetPulse-v2.8.1-windows-x64.zip');
      await goodFile.writeAsBytes(zipBytes);
      final goodSha = sha256.convert(zipBytes).toString();

      final pkg = VerifiedUpdatePackage(
        version: '2.8.1',
        filePath: goodFile.path,
        fileName: 'NetPulse-v2.8.1-windows-x64.zip',
        sha256Hex: goodSha,
        sizeBytes: zipBytes.length,
        attestation: const UpdateAttestationResult(status: AttestationStatus.verified),
      );
      expect(await UpdateService.verifyPackageFileOnDisk(pkg), isNull);

      // Tamper with the file on disk after download -> must fail and delete the file!
      await goodFile.writeAsBytes(_buildMinimalZip('NetPulse/netpulse.exe', 'TAMPERED'));
      final err = await UpdateService.verifyPackageFileOnDisk(pkg);
      expect(err, isNotNull);
      expect(err, contains('二次 SHA-256'));
      expect(await goodFile.exists(), isFalse);
    });

    test('macOS and Windows update scripts include backup, startup health check, rollback, and safe quoting', () {
      final macScript = UpdateService.buildMacOsUpdateScript(
        curPid: 12345,
        currentAppPath: '/Applications/NetPulse \$Test.app',
        stagedAppPath: '/tmp/stage/netpulse.app',
        stageRootPath: '/tmp/stage',
        zipFilePath: '/tmp/NetPulse.zip',
      );
      expect(macScript, contains("BACKUP='/Applications/NetPulse \$Test.app.bak.'\$\$"));
      expect(macScript, contains('rollback()'));
      expect(macScript, contains('pgrep -f'));

      final winScript = UpdateService.buildWindowsUpdateScript(
        curPid: 12345,
        payloadDirPath: r'C:\Temp\stage\NetPulse',
        targetDirPath: r'C:\Tools\NetPulse',
        stageRootPath: r'C:\Temp\stage',
        zipFilePath: r'C:\Temp\NetPulse.zip',
      );
      expect(winScript, contains('Invoke-Rollback'));
      expect(winScript, contains(r'$backup'));
      expect(winScript, contains('HasExited'));
    });

    test('publish-run.yml pins all Actions to 40-char commit SHAs and includes build provenance attestation', () {
      final wfFile = File('.github/workflows/publish-run.yml');
      if (!wfFile.existsSync()) return;
      final content = wfFile.readAsStringSync();
      final usesLines = RegExp(r'^\s*-?\s*uses:\s*(\S+)', multiLine: true)
          .allMatches(content)
          .map((m) => m.group(1)!)
          .toList();
      expect(usesLines, isNotEmpty);
      final shaPinRe = RegExp(r'@[0-9a-f]{40}$');
      for (final u in usesLines) {
        expect(shaPinRe.hasMatch(u), isTrue, reason: 'Unpinned Action in publish-run.yml: $u');
      }
      expect(content, contains('actions/attest-build-provenance@'));
      expect(content, contains('attestations: write'));
      expect(content, contains('id-token: write'));
      expect(content.contains('xattr -cr'), isFalse);
    });
  });
}

class _RecordingBlockedHttpClient implements HttpClient {
  _RecordingBlockedHttpClient(this.urls);
  final List<String> urls;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    urls.add(url.toString());
    return Future<HttpClientRequest>.error(SocketException('Blocked in offline cold-start test: $url'));
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  Future<HttpClientRequest> headUrl(Uri url) => openUrl('HEAD', url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

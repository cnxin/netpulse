import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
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
}

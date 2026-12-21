import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/core/services/update_service.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_tokens.dart';
import 'package:netpulse/features/settings/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('v2.9.4 UpdateService gzip attestation fix & SettingsPage alignment', () {
    test('decodeHttpTextBytes decompresses gzip & deflate responses and guards against gzip bombs', () {
      const sample = '{"attestations":[{"ok":true,"note":"中文测试"}]}';
      final gz = gzip.encode(utf8.encode(sample));
      final zl = zlib.encode(utf8.encode(sample));

      // Decodes via Content-Encoding: gzip and also via gzip magic bytes even without header.
      expect(
        UpdateService.decodeHttpTextBytes(gz, contentEncoding: 'gzip', maxOutputBytes: 4096),
        sample,
      );
      expect(
        UpdateService.decodeHttpTextBytes(gz, contentEncoding: null, maxOutputBytes: 4096),
        sample,
      );
      expect(
        UpdateService.decodeHttpTextBytes(zl, contentEncoding: 'deflate', maxOutputBytes: 4096),
        sample,
      );
      expect(
        UpdateService.decodeHttpTextBytes(utf8.encode(sample), maxOutputBytes: 4096),
        sample,
      );

      // Enforces maxOutputBytes on decompressed output (gzip bomb guard).
      final hugePlain = List<int>.filled(8192, 0x41);
      final hugeGz = gzip.encode(hugePlain);
      expect(
        () => UpdateService.decodeHttpTextBytes(hugeGz, contentEncoding: 'gzip', maxOutputBytes: 1024),
        throwsFormatException,
      );
    });

    test('verifyAttestationPayload validates gzip-compressed real Sigstore v0.3 & x509Chain bundles', () {
      const targetSha = 'a598d3150c861b87ea0687fd3a96917d5a389fe744acf9eeb58434796f9675b2';
      final stmt = {
        '_type': 'https://in-toto.io/Statement/v1',
        'subject': [
          {
            'name': 'NetPulse-v2.9.3-android.apk',
            'digest': {'sha256': '0' * 64},
          },
          {
            'name': 'NetPulse-v2.9.3-windows-x64.zip',
            'digest': {'sha256': targetSha},
          },
        ],
        'predicateType': 'https://slsa.dev/provenance/v1',
        'predicate': {
          'buildDefinition': {
            'externalParameters': {
              'workflow': {
                'ref': 'refs/heads/main',
                'repository': 'https://github.com/cnxin/netpulse',
                'path': '.github/workflows/ci.yml',
              },
            },
            'resolvedDependencies': [
              {
                'digest': {'gitCommit': '28392df738dc9f7092b243c02082a2d98e754125'},
              },
            ],
          },
        },
      };
      // Strip trailing '=' to also test base64.normalize resilience.
      final payloadB64 = base64.encode(utf8.encode(jsonEncode(stmt))).replaceAll('=', '');

      final bundleV03 = jsonEncode({
        'attestations': [
          {
            'bundle': {
              'mediaType': 'application/vnd.dev.sigstore.bundle.v0.3+json',
              'verificationMaterial': {
                'certificate': {'rawBytes': 'MIIB'},
                'tlogEntries': [
                  {'logIndex': '12345'},
                ],
              },
              'dsseEnvelope': {
                'payloadType': 'application/vnd.in-toto+json',
                'payload': payloadB64,
                'signatures': [
                  {'sig': 'AAAA'},
                ],
              },
            },
          },
        ],
      });

      // Simulate GitHub API returning Content-Encoding: gzip to an autoUncompress=false client.
      final gzippedBody = gzip.encode(utf8.encode(bundleV03));
      final decompressed = UpdateService.decodeHttpTextBytes(
        gzippedBody,
        contentEncoding: 'gzip',
        maxOutputBytes: 512 * 1024,
      );
      final verified = UpdateService.verifyAttestationPayload(
        decompressed,
        expectedSha256: targetSha,
        expectedAssetName: 'NetPulse-v2.9.3-windows-x64.zip',
      );
      expect(verified.isVerified, isTrue);
      expect(verified.shortCommit, '28392df');
      expect(verified.workflowPath, '.github/workflows/ci.yml');

      // Also verify v0.1/v0.2 x509CertificateChain compatibility.
      final bundleV02 = jsonEncode({
        'attestations': [
          {
            'bundle': {
              'mediaType': 'application/vnd.dev.sigstore.bundle+json;version=0.2',
              'verificationMaterial': {
                'x509CertificateChain': {
                  'certificates': [
                    {'rawBytes': 'MIIB'},
                  ],
                },
                'tlogEntries': [
                  {'logIndex': '12345'},
                ],
              },
              'dsseEnvelope': {
                'payloadType': 'application/vnd.in-toto+json',
                'payload': payloadB64,
                'signatures': [
                  {'sig': 'AAAA'},
                ],
              },
            },
          },
        ],
      });
      final verifiedV02 = UpdateService.verifyAttestationPayload(
        bundleV02,
        expectedSha256: targetSha,
        expectedAssetName: 'NetPulse-v2.9.3-windows-x64.zip',
      );
      expect(verifiedV02.isVerified, isTrue);
    });

    testWidgets('SettingsPage right-aligns Check Update button with Switch on desktop and fits mobile cleanly',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      addTearDown(ctrl.dispose);

      Widget wrap(Widget child) => AppScope(
            controller: ctrl,
            child: MaterialApp(
              theme: ThemeData.light().copyWith(extensions: const [NetPulseTokens.light]),
              home: Scaffold(body: child),
            ),
          );

      // Desktop: Check Update button right edge should align closely with SwitchListTile right edge.
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(wrap(const SettingsPage(key: ValueKey('desk'))));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);

      final btnRect = tester.getRect(find.byKey(const Key('settings_check_update_btn')));
      final switchTileRect = tester.getRect(find.byType(SwitchListTile).first);
      expect((btnRect.right - switchTileRect.right).abs(), lessThan(8.0));

      // Mobile: stacks cleanly without overflow.
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpWidget(wrap(const SettingsPage(key: ValueKey('mob'))));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);

      tester.view.resetPhysicalSize();
    });
  });
}

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpulse/core/data/tool_registry.dart';
import 'package:netpulse/core/models/site_check_models.dart';
import 'package:netpulse/core/services/site_check_service.dart';
import 'package:netpulse/core/utils/codec_utils.dart';
import 'package:netpulse/core/utils/system_parsers.dart';

void main() {
  group('CodecUtils', () {
    test('encodes and decodes hex and base64/base64url', () {
      final bytes = Uint8List.fromList([0x48, 0x65, 0x6C, 0x6C, 0x6F]);
      expect(CodecUtils.bytesToHex(bytes), '48 65 6C 6C 6F');
      expect(CodecUtils.hexToBytes('48:65-6c 6C6f'), bytes);
      expect(CodecUtils.hexToBytes('123'), isNull);

      final b64 = CodecUtils.base64EncodeUtf8('NetPulse 网络');
      expect(CodecUtils.base64DecodeUtf8(b64).text, 'NetPulse 网络');
      expect(CodecUtils.base64DecodeUtf8('invalid!!!').error, isNotNull);
    });

    test('implements RFC 3492 Punycode domain roundtrips', () {
      expect(CodecUtils.domainToAscii('中国.cn'), 'xn--fiqs8s.cn');
      expect(CodecUtils.domainToUnicode('xn--fiqs8s.cn'), '中国.cn');
      expect(CodecUtils.domainToAscii('例子.测试'), 'xn--fsqu00a.xn--0zwm56d');
      expect(CodecUtils.domainToUnicode('xn--fsqu00a.xn--0zwm56d'), '例子.测试');
      expect(CodecUtils.domainToAscii('münchen.de'), 'xn--mnchen-3ya.de');
      expect(CodecUtils.domainToAscii('example.com'), 'example.com');
      expect(CodecUtils.domainToUnicode('xn--!!!.com'), 'xn--!!!.com');
      expect(CodecUtils.domainToUnicode('xn--9999999999'), 'xn--9999999999');
      expect(CodecUtils.domainToUnicode('xn--999999a'), 'xn--999999a');
      expect(CodecUtils.domainToUnicode('xn--中文-3ya'), 'xn--中文-3ya');
    });

    test('decodes JWT locally and parses timestamps', () {
      const token =
          'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6Ik5ldFB1bHNlIiwiaWF0IjoxNzAwMDAwMDAwLCJleHAiOjE3MDAwMDM2MDB9.sig';
      final decoded = CodecUtils.decodeJwt(token);
      expect(decoded.error, isNull);
      expect(decoded.headerJson, contains('HS256'));
      expect(decoded.payloadJson, contains('NetPulse'));
      expect(decoded.issuedAt, isNotNull);
      expect(decoded.expiresAt, isNotNull);
      expect(decoded.isExpired, isTrue);
      expect(decoded.signature, 'sig');
    });
  });

  group('Batch 3 SystemParsers', () {
    test('detects ARP IP conflicts, gateway MAC changes, and shared MACs', () {
      const conflictArp = '''
? (192.168.1.1) at aa:bb:cc:11:22:33 on en0
? (192.168.1.1) at dd:ee:ff:44:55:66 on en0
? (192.168.1.10) at 00:11:32:aa:bb:cc on en0
? (192.168.1.11) at 00:11:32:aa:bb:cc on en0
''';
      final anomalies = SystemParsers.detectArpAnomalies(
        conflictArp,
        baselineIpToMac: {'192.168.1.1': '11:11:11:11:11:11'},
        gatewayIp: '192.168.1.1',
      );
      expect(anomalies.any((a) => a.severity == 'err' && a.title.contains('IP 冲突')), isTrue);
      expect(anomalies.any((a) => a.severity == 'err' && a.title.contains('网关 MAC')), isTrue);
      expect(anomalies.any((a) => a.severity == 'warn' && a.title.contains('多 IP 共享')), isTrue);

      const clean = '? (192.168.1.1) at aa:bb:cc:11:22:33 on en0\n';
      expect(SystemParsers.detectArpAnomalies(clean), isEmpty);
    });

    test('parses Windows netsh wlan and macOS SPAirPortDataType', () {
      const win = '''
    SSID                   : Home-5G
    BSSID                  : 64:cc:2e:18:90:a1
    Radio type             : 802.11ax
    Authentication         : WPA3-Personal
    Channel                : 149
    Receive rate (Mbps)    : 1201
    Transmit rate (Mbps)   : 1201
    Signal                 : 88%
''';
      final w = SystemParsers.parseWindowsWlan(win)!;
      expect(w.ssid, 'Home-5G');
      expect(w.qualityPercent, 88);
      expect(w.qualityLabel, '极佳');
      expect(w.channel, '149');

      const mac = '''
Wi-Fi:
      Current Network Information:
        <redacted>:
          PHY Mode: 802.11ax
          Channel: 149 (5GHz, 80MHz)
          Security: WPA2/WPA3 Personal
          Signal / Noise: -54 dBm / -92 dBm
          Transmit Rate: 864
''';
      final m = SystemParsers.parseMacAirport(mac)!;
      expect(m.rssiDbm, -54);
      expect(m.noiseDbm, -92);
      expect(m.qualityPercent, 92);
      expect(m.note, isNotNull);
    });
  });

  group('ToolModule registry', () {
    test('groups all 20 unique tools into the 5 defined modules without gaps', () {
      expect(kToolModules.length, 5);
      expect(kAllTools.length, 20);
      final ids = kAllTools.map((t) => t.id).toSet();
      expect(ids.length, 20);

      final moduleIds = kToolModules.map((m) => m.id).toSet();
      for (final tool in kAllTools) {
        expect(moduleIds.contains(tool.category), isTrue, reason: '${tool.id} has unknown module ${tool.category}');
        expect(tool.categoryLabel, isNot('工具'));
      }
      final groupedCount = kToolModules.fold<int>(0, (sum, m) => sum + toolsInModule(m.id).length);
      expect(groupedCount, 20);
    });
  });

  group('SiteCheckService & presets', () {
    test('default presets cover requested services with unique IDs and valid URLs', () {
      final ids = kDefaultSiteCheckTargets.map((e) => e.id).toSet();
      expect(ids.length, kDefaultSiteCheckTargets.length);
      final names = kDefaultSiteCheckTargets.map((e) => e.name.toLowerCase()).toSet();
      for (final expected in ['chatgpt', 'gemini', 'grok', 'google', 'youtube']) {
        expect(names.contains(expected), isTrue, reason: 'missing preset $expected');
      }
      for (final t in kDefaultSiteCheckTargets) {
        expect(SiteCheckService.normalizeUrl(t.url), isNotNull, reason: 'invalid preset url ${t.url}');
        final decoded = SiteCheckTarget.fromJson(t.toJson());
        expect(decoded, isNotNull);
        expect(decoded!.url, t.url);
      }
    });

    test('normalizes URLs and classifies HTTP responses accurately', () {
      expect(SiteCheckService.normalizeUrl('grok.com').toString(), 'https://grok.com');
      expect(SiteCheckService.normalizeUrl('http://192.168.1.1:8080/ok')?.port, 8080);
      expect(SiteCheckService.normalizeUrl('ftp://example.com'), isNull);
      expect(SiteCheckService.normalizeUrl('not a url'), isNull);
      expect(SiteCheckService.normalizeUrl(''), isNull);

      expect(SiteCheckService.classifyResponse(statusCode: 204).$1, SiteCheckVerdict.reachable);
      expect(SiteCheckService.classifyResponse(statusCode: 200).$1, SiteCheckVerdict.reachable);
      expect(SiteCheckService.classifyResponse(statusCode: 401).$1, SiteCheckVerdict.reachable);
      expect(
        SiteCheckService.classifyResponse(statusCode: 302, location: 'https://www.google.com/sorry/index').$1,
        SiteCheckVerdict.restricted,
      );
      expect(
        SiteCheckService.classifyResponse(statusCode: 302, location: 'https://sorry.google.com/sorry/index').$1,
        SiteCheckVerdict.restricted,
      );
      expect(
        SiteCheckService.classifyResponse(statusCode: 403, cfMitigated: 'challenge').$1,
        SiteCheckVerdict.restricted,
      );
      expect(
        SiteCheckService.classifyResponse(statusCode: 403, bodySnippet: '{"error":{"code":"unsupported_country_region_territory"}}').$1,
        SiteCheckVerdict.restricted,
      );
      expect(SiteCheckService.classifyResponse(statusCode: 451).$1, SiteCheckVerdict.restricted);
      expect(SiteCheckService.classifyResponse(statusCode: 502).$1, SiteCheckVerdict.error);
      expect(SiteCheckService.classifyResponse(statusCode: 0).$1, SiteCheckVerdict.unreachable);
    });
  });
}

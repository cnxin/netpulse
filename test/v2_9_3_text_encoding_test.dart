import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart' as cs;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/core/services/sftp_service.dart';
import 'package:netpulse/core/services/snmp_service.dart';
import 'package:netpulse/core/services/socket_debug_service.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_tokens.dart';
import 'package:netpulse/core/utils/codec_recipe_engine.dart';
import 'package:netpulse/core/utils/codec_utils.dart';
import 'package:netpulse/core/utils/config_diff_engine.dart';
import 'package:netpulse/core/utils/text_encoding.dart';
import 'package:netpulse/features/toolbox/tools/config_diff_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('v2.9.3 TextEncodingUtils automatic UTF-8 / BOM / UTF-16 / GBK decoding', () {
    const sampleCfg = '# 核心交换机配置\ninterface GigabitEthernet0/0/1\n description 核心机房上联-办公楼\n';

    test('decodes UTF-8, UTF-8 BOM, GBK/GB18030, UTF-16 LE & UTF-16 BE cleanly', () {
      final utf8Res = TextEncodingUtils.decodeBytes(utf8.encode(sampleCfg));
      expect(utf8Res.charset, 'utf-8');
      expect(utf8Res.text, sampleCfg);

      final bomBytes = [0xEF, 0xBB, 0xBF, ...utf8.encode(sampleCfg)];
      final bomRes = TextEncodingUtils.decodeBytes(bomBytes);
      expect(bomRes.charset, 'utf-8-bom');
      expect(bomRes.text, sampleCfg); // BOM stripped cleanly

      final gbkBytes = const cs.GbkCodec(allowMalformed: false).encode(sampleCfg);
      final gbkRes = TextEncodingUtils.decodeBytes(gbkBytes);
      expect(gbkRes.charset, 'gbk');
      expect(gbkRes.text, sampleCfg);
      expect(gbkRes.hadReplacement, isFalse);

      final utf16LeBytes = const cs.Utf16Encoder().encodeUtf16Le(sampleCfg, true);
      final utf16LeRes = TextEncodingUtils.decodeBytes(utf16LeBytes);
      expect(utf16LeRes.charset, 'utf-16le');
      expect(utf16LeRes.text, sampleCfg);

      final utf16BeBytes = const cs.Utf16Encoder().encodeUtf16Be(sampleCfg, true);
      final utf16BeRes = TextEncodingUtils.decodeBytes(utf16BeBytes);
      expect(utf16BeRes.charset, 'utf-16be');
      expect(utf16BeRes.text, sampleCfg);
    });

    test('prefers GBK when a large GBK switch config contains a stray invalid byte', () {
      final gbkBytes = List<int>.from(const cs.GbkCodec(allowMalformed: false).encode(sampleCfg));
      gbkBytes.add(0xFF); // stray Telnet/garbage byte
      final res = TextEncodingUtils.decodeBytes(gbkBytes);
      expect(res.charset, 'gbk');
      expect(res.text, contains('核心机房上联-办公楼'));
    });

    test('round-trips encodeText cleanly across utf-8, utf-8-bom, gbk, utf-16le, utf-16be', () {
      for (final csName in const ['utf-8', 'utf-8-bom', 'gbk', 'utf-16le', 'utf-16be']) {
        final encoded = TextEncodingUtils.encodeText(sampleCfg, charset: csName);
        final decoded = TextEncodingUtils.decodeBytes(encoded);
        expect(decoded.text, sampleCfg, reason: 'Round-trip mismatch for $csName');
      }
    });

    test('decodeHttpBody honors Content-Type charset=gbk, HTML meta charset, and avoids Latin-1 JSON mojibake', () {
      final gbkHtml = '<html><head><meta charset="gb2312"></head><body>网络状态正常</body></html>';
      final gbkHtmlBytes = const cs.GbkCodec(allowMalformed: false).encode(gbkHtml);

      expect(
        TextEncodingUtils.decodeHttpBody(gbkHtmlBytes, contentType: 'text/html; charset=gbk'),
        gbkHtml,
      );
      expect(
        TextEncodingUtils.decodeHttpBody(gbkHtmlBytes, contentType: 'text/html'),
        gbkHtml,
      );

      // JSON without charset (Dart http.Response.body would wrongly decode this as Latin-1)
      const jsonStr = '{"country":"中国","city":"北京市"}';
      final jsonBytes = utf8.encode(jsonStr);
      expect(
        TextEncodingUtils.decodeHttpBody(jsonBytes, contentType: 'application/json'),
        jsonStr,
      );
      // Misconfigured proxy injecting iso-8859-1 over UTF-8 Chinese JSON
      expect(
        TextEncodingUtils.decodeHttpBody(jsonBytes, contentType: 'application/json; charset=iso-8859-1'),
        jsonStr,
      );
    });

    test('decodeByteLines decodes chunked Windows CP936 (GBK) subprocess output without mid-char breakage', () async {
      final gbkRaw = const cs.GbkCodec(allowMalformed: false)
          .encode('通过最多 30 个跃点跟踪到 1.1.1.1 的路由\r\n  1     2 ms     1 ms     1 ms  10.0.0.1\r\n  2     *        *        *     请求超时。\r\n');
      // Split into tiny 5-byte chunks so GBK double-byte chars cross chunk boundaries.
      final chunks = <List<int>>[];
      for (var i = 0; i < gbkRaw.length; i += 5) {
        final end = (i + 5 < gbkRaw.length) ? i + 5 : gbkRaw.length;
        chunks.add(gbkRaw.sublist(i, end));
      }
      final lines = await TextEncodingUtils.decodeByteLines(Stream.fromIterable(chunks)).toList();
      expect(lines.length, 3);
      expect(lines[0], contains('通过最多 30 个跃点跟踪到'));
      expect(lines[2], contains('请求超时。'));
    });
  });

  group('v2.9.3 cross-module Chinese encoding & ConfigDiff checks', () {
    test('ConfigDiffEngine ignores UTF-8 BOM mismatch on line 1 and preserves Chinese & surrogate pairs', () {
      const a = '\uFEFF# 核心配置\n description 旧链路-办公楼 🔒\n';
      const b = '# 核心配置\n description 新链路-机房 🔒\n';
      final res = ConfigDiffEngine.compute(a, b);
      expect(res.unchanged, 1); // Line 1 identical despite leading BOM
      expect(res.modified, 1);
      final modRow = res.rows.firstWhere((r) => r.kind == DiffRowKind.modified);
      expect(modRow.leftSpans.map((s) => s.text).join(), ' description 旧链路-办公楼 🔒');
      expect(modRow.rightSpans.map((s) => s.text).join(), ' description 新链路-机房 🔒');
      // Ensure no broken surrogate pairs in any span
      for (final sp in [...modRow.leftSpans, ...modRow.rightSpans]) {
        expect(sp.text.runes.contains(0xFFFD), isFalse);
      }
    });

    test('SnmpCodec.formatOctetString decodes GBK switch ifAlias as Chinese while keeping binary MAC as hex', () {
      final gbkAlias = Uint8List.fromList(const cs.GbkCodec(allowMalformed: false).encode('核心上联-办公楼'));
      expect(SnmpCodec.formatOctetString(gbkAlias), '核心上联-办公楼');

      final macBytes = Uint8List.fromList([0x00, 0x1A, 0x2B, 0x3C, 0x4D, 0x5E]);
      expect(SnmpCodec.formatOctetString(macBytes), '00:1A:2B:3C:4D:5E');
    });

    test('SftpService.looksBinary allows UTF-16 LE/BE BOM text files while still rejecting raw binaries', () {
      final utf16 = const cs.Utf16Encoder().encodeUtf16Le('sysname 核心交换机\n', true);
      expect(SftpService.looksBinary(utf16), isFalse);

      final bin = Uint8List.fromList([0x7F, 0x45, 0x4C, 0x46, 0x00, 0x02, 0x01, 0x01]);
      expect(SftpService.looksBinary(bin), isTrue);
    });

    test('SocketMockRule, CodecUtils Base64, and CodecRecipeEngine Hex handle GBK Chinese payloads', () {
      final gbkBytes = Uint8List.fromList(const cs.GbkCodec(allowMalformed: false).encode('告警：端口断开'));
      const rule = SocketMockRule(
        id: 'r1',
        name: 'gbk-rule',
        matchMode: 'contains',
        pattern: '端口断开',
        reply: 'OK',
      );
      expect(rule.matches(gbkBytes), isTrue);

      final b64 = base64.encode(gbkBytes);
      expect(CodecUtils.base64DecodeUtf8(b64).text, '告警：端口断开');

      final hex = CodecUtils.bytesToHex(gbkBytes);
      final recipeRes = CodecRecipeEngine.run(
        hex,
        const [RecipeStep(id: 's1', op: 'hex_dec')],
      );
      expect(recipeRes.error, isNull);
      expect(recipeRes.output, '告警：端口断开');
    });

    testWidgets('ConfigDiffPage renders Chinese diffs cleanly across desktop and mobile without overflow', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      addTearDown(ctrl.dispose);

      ctrl.sendToConfigDiff(
        asBefore: true,
        text: 'sysname 核心交换机-A\ninterface GE0/0/1\n description 上联旧核心\n',
      );
      ctrl.sendToConfigDiff(
        asBefore: false,
        text: 'sysname 核心交换机-A\ninterface GE0/0/1\n description 上联新核心-双链路\n',
      );

      for (final size in const [Size(1280, 800), Size(390, 844)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          AppScope(
            controller: ctrl,
            child: MaterialApp(
              theme: ThemeData.light().copyWith(extensions: const [NetPulseTokens.light]),
              home: Scaffold(body: ConfigDiffPage(key: ValueKey(size))),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull, reason: 'Overflow in ConfigDiffPage at $size');
      }
      tester.view.resetPhysicalSize();
    });
  });
}

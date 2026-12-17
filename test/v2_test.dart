import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpulse/core/models/v2_models.dart';
import 'package:netpulse/core/services/api_debug_service.dart';
import 'package:netpulse/core/services/capture_proxy_service.dart';
import 'package:netpulse/core/services/har_service.dart';
import 'package:netpulse/core/utils/crypto_codec_utils.dart';
import 'package:netpulse/core/utils/regex_utils.dart';
import 'package:netpulse/core/utils/system_parsers.dart';

void main() {
  group('CryptoCodecUtils', () {
    test('computes all hashes and RFC 2104 HMAC-MD5', () {
      final hashes = CryptoCodecUtils.hashAll('abc');
      expect(hashes['MD5'], '900150983cd24fb0d6963f7d28e17f72');
      expect(hashes['SHA-1'], 'a9993e364706816aba3e25717850c26c9cd0d89d');
      expect(hashes['SHA-224'], '23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7');
      expect(
        hashes['SHA-256'],
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(hashes.containsKey('SHA-384'), isTrue);
      expect(hashes.containsKey('SHA-512'), isTrue);

      final hmac = CryptoCodecUtils.hashAll(
        'The quick brown fox jumps over the lazy dog',
        hmacKey: 'key',
      );
      expect(hmac['HMAC-MD5'], '80070713463e7749b90c2dc24911e275');
      expect(hmac.containsKey('HMAC-SHA-256'), isTrue);

      final upper = CryptoCodecUtils.hashAll('abc', uppercase: true);
      expect(upper['MD5'], '900150983CD24FB0D6963F7D28E17F72');
    });

    test('round-trips AES-256-GCM, AES-128-GCM, and AES-256-CBC and rejects bad key/IV', () {
      const plain = '{"service":"NetPulse","cn":"网络工具"}';
      for (final mode in AesMode.values) {
        final enc = CryptoCodecUtils.aesEncrypt(
          plaintext: plain,
          passphrase: 'secret-passphrase',
          ivHex: mode.defaultIvHex,
          mode: mode,
        );
        expect(enc.error, isNull, reason: 'encrypt failed for $mode');
        final dec = CryptoCodecUtils.aesDecrypt(
          cipherBase64: enc.base64Cipher!,
          passphrase: 'secret-passphrase',
          ivHex: mode.defaultIvHex,
          mode: mode,
        );
        expect(dec.error, isNull, reason: 'decrypt failed for $mode');
        expect(dec.plaintext, plain);

        final wrong = CryptoCodecUtils.aesDecrypt(
          cipherBase64: enc.base64Cipher!,
          passphrase: 'wrong-passphrase',
          ivHex: mode.defaultIvHex,
          mode: mode,
        );
        expect(wrong.plaintext != plain || wrong.error != null, isTrue);
      }

      final badIv = CryptoCodecUtils.aesEncrypt(
        plaintext: plain,
        passphrase: 'pw',
        ivHex: 'abcd',
        mode: AesMode.aes256Gcm,
      );
      expect(badIv.error, isNotNull);
    });

    test('generates UUID v4, parses timestamps, Unicode, HTML, and radices', () {
      final u = CryptoCodecUtils.generateUuidV4();
      expect(
        RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$').hasMatch(u),
        isTrue,
      );
      final compact = CryptoCodecUtils.generateUuidV4(uppercase: true, noDash: true);
      expect(compact.length, 32);
      expect(compact, compact.toUpperCase());

      expect(CryptoCodecUtils.parseTimestamp('1700000000')?.millisecondsSinceEpoch, 1700000000000);
      expect(CryptoCodecUtils.parseTimestamp('1700000000123')?.millisecondsSinceEpoch, 1700000000123);
      expect(CryptoCodecUtils.parseTimestamp('2026-12-17 08:00:00'), isNotNull);
      expect(CryptoCodecUtils.parseTimestamp('not-a-date'), isNull);

      expect(CryptoCodecUtils.unicodeEncode('网络 A'), r'\u7f51\u7edc A');
      expect(CryptoCodecUtils.unicodeDecode(r'\u7f51\u7edc \u{41}'), '网络 A');

      expect(CryptoCodecUtils.htmlEscape('<a "b">&'), '&lt;a &quot;b&quot;&gt;&amp;');
      expect(CryptoCodecUtils.htmlUnescape('&lt;a &quot;b&quot;&gt;&amp;&#65;&#x42;'), '<a "b">&AB');

      final r = CryptoCodecUtils.convertRadixAll('25565', 10);
      expect(r.error, isNull);
      expect(r.values![2], '110001111011101');
      expect(r.values![8], '61735');
      expect(r.values![16], '63DD');
      expect(r.values![36], 'JQ5');
      final back62 = CryptoCodecUtils.parseRadix(r.values![62]!, 62);
      expect(back62, BigInt.from(25565));

      expect(CryptoCodecUtils.parseRadix('-0xFF', 16), BigInt.from(-255));
      expect(CryptoCodecUtils.convertRadixAll('12', 2).error, isNotNull);
    });
  });

  group('RegexUtils', () {
    test('matches groups, expands replacement tokens, and reports invalid syntax', () {
      final res = RegexUtils.run(
        pattern: r'\b(1[3-9]\d)(\d{4})(\d{4})\b',
        text: '13812345678 / 18900001111 / 123',
        replacement: r'$1****$3',
      );
      expect(res.error, isNull);
      expect(res.matches.length, 2);
      expect(res.matches.first.groups, ['138', '1234', '5678']);
      expect(res.replaced, '138****5678 / 189****1111 / 123');

      final single = RegexUtils.run(
        pattern: r'\d+',
        text: 'a1 b2 c3',
        replacement: r'[$&]',
        global: false,
      );
      expect(single.matches.length, 1);
      expect(single.replaced, 'a[1] b2 c3');

      final bad = RegexUtils.run(pattern: '[unclosed', text: 'abc', replacement: '');
      expect(bad.error, isNotNull);
    });
  });

  group('ApiDebugService', () {
    test('resolves env vars, auth headers, query params, and cURL escaping', () {
      const req = ApiRequestItem(
        id: '1',
        name: 'test',
        method: 'POST',
        url: '{{base}}/v1/items',
        params: [
          ApiKeyValue(key: 'q', value: 'net'),
          ApiKeyValue(key: 'off', value: '1', enabled: false),
        ],
        authType: ApiAuthType.bearer,
        authToken: '{{tok}}',
        bodyType: 'json',
        body: '{"a":"b\'c"}',
      );
      final env = {'base': 'https://api.example.com', 'tok': 'abc123'};
      final uri = ApiDebugService.buildFinalUri(req.url, req.params, env);
      expect(uri.toString(), 'https://api.example.com/v1/items?q=net');
      final headers = ApiDebugService.buildHeaders(req, env);
      expect(headers['Authorization'], 'Bearer abc123');
      expect(headers['Content-Type'], contains('application/json'));
      final curl = ApiDebugService.toCurl(req, env: env);
      expect(curl, contains('curl -X POST'));
      expect(curl, contains("b'\\''c"));
    });

    test('executes real loopback GET/POST request', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        final body = await utf8.decodeStream(req);
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'method': req.method, 'echo': body, 'q': req.uri.queryParameters['k']}));
        await req.response.close();
      });

      final res = await ApiDebugService.send(ApiRequestItem(
        id: 'r',
        name: 'local',
        method: 'POST',
        url: 'http://127.0.0.1:${server.port}/test',
        params: const [ApiKeyValue(key: 'k', value: 'v1')],
        bodyType: 'json',
        body: '{"hello":1}',
      ));
      expect(res.error, isNull);
      expect(res.statusCode, 200);
      expect(res.prettyBody, contains('"method": "POST"'));
      expect(res.prettyBody, contains('"q": "v1"'));
    });
  });

  group('CaptureProxyService & HarService', () {
    test('proxies HTTP request and HTTPS CONNECT tunnel metadata over loopback', () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      upstream.listen((req) async {
        final body = await utf8.decodeStream(req);
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'ok': true, 'path': req.uri.path, 'body': body}));
        await req.response.close();
      });

      final captured = <CaptureEntry>[];
      final httpCaptured = Completer<CaptureEntry>();
      final tunnelUpdated = Completer<CaptureEntry>();

      final proxy = CaptureProxyService();
      addTearDown(() => proxy.stop());
      final err = await proxy.start(
        port: 0,
        onEntry: (e, {bool update = false}) {
          if (update) {
            final idx = captured.indexWhere((x) => x.id == e.id);
            if (idx >= 0) captured[idx] = e;
            if (e.isTunnel && !tunnelUpdated.isCompleted) tunnelUpdated.complete(e);
          } else {
            captured.add(e);
            if (!e.isTunnel && !httpCaptured.isCompleted) httpCaptured.complete(e);
          }
        },
      );
      expect(err, isNull);

      final client = HttpClient()..findProxy = (_) => 'PROXY 127.0.0.1:${proxy.port}';
      addTearDown(() => client.close(force: true));
      final req = await client.postUrl(Uri.parse('http://127.0.0.1:${upstream.port}/hello'));
      req.write('ping-body');
      final res = await req.close();
      final resBody = await utf8.decodeStream(res);
      expect(res.statusCode, 200);
      expect(resBody, contains('ping-body'));

      final entry = await httpCaptured.future.timeout(const Duration(seconds: 5));
      expect(entry.method, 'POST');
      expect(entry.path, '/hello');
      expect(entry.requestBody, 'ping-body');
      expect(entry.responseBody, contains('"ok": true'));

      // Verify CONNECT tunnel with local TCP echo server
      final echo = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => echo.close());
      echo.listen((s) {
        s.listen((data) async {
          s.add(data);
          await s.flush();
          await s.close();
        });
      });

      final raw = await Socket.connect(InternetAddress.loopbackIPv4, proxy.port);
      raw.write('CONNECT 127.0.0.1:${echo.port} HTTP/1.1\r\nHost: 127.0.0.1:${echo.port}\r\n\r\n');
      await raw.flush();
      final buf = StringBuffer();
      final echoed = Completer<void>();
      var established = false;
      raw.listen((chunk) {
        buf.write(latin1.decode(chunk));
        if (!established && buf.toString().contains('200 Connection Established')) {
          established = true;
          raw.write('TUNNEL_DATA');
          raw.flush();
        }
        if (buf.toString().contains('TUNNEL_DATA') && !echoed.isCompleted) {
          echoed.complete();
        }
      });
      await echoed.future.timeout(const Duration(seconds: 5));
      await raw.close();

      final tunnelEntry = await tunnelUpdated.future.timeout(const Duration(seconds: 5));
      expect(tunnelEntry.isTunnel, isTrue);
      expect(tunnelEntry.txBytes, greaterThanOrEqualTo(11));
      expect(tunnelEntry.rxBytes, greaterThanOrEqualTo(11));

      // HAR round-trip
      final harJson = HarService.exportHarJson([entry, tunnelEntry]);
      final analysis = HarService.parseAndAnalyzeHar(harJson, sourceName: 'test.har');
      expect(analysis.error, isNull);
      expect(analysis.totalRequests, 2);
      expect(analysis.byHost, isNotEmpty);
      expect(analysis.byStatus['TUNNEL'], 1);
      expect(analysis.byStatus['2xx'], 1);

      expect(HarService.parseAndAnalyzeHar('{"bad":true}').error, isNotNull);
    });
  });

  group('Active connection parsers', () {
    test('parses lsof and Windows netstat active connections', () {
      const lsofOut = '''
COMMAND   PID USER   FD   TYPE DEVICE SIZE/OFF NODE NAME
Google\\x20Chrome 120 u   12u  IPv4 0x1 0t0 TCP 192.168.1.5:51234->142.250.1.1:443 (ESTABLISHED)
node      450 u   18u  IPv4 0x2 0t0 TCP *:3000 (LISTEN)
ssh       800 u    4u  IPv4 0x3 0t0 TCP 192.168.1.5:51235->192.168.1.1:22 (TIME_WAIT)
''';
      final mac = SystemParsers.parseLsofConnections(lsofOut);
      expect(mac.length, 2);
      expect(mac.first.processName, 'Google Chrome');
      expect(mac.first.state, 'ESTABLISHED');
      expect(mac.first.remoteAddress, '142.250.1.1:443');

      const winOut = '''
  Proto  Local Address          Foreign Address        State           PID
  TCP    0.0.0.0:135            0.0.0.0:0              LISTENING       100
  TCP    192.168.1.5:50000      140.82.121.6:443       ESTABLISHED     2222
  UDP    0.0.0.0:5353           *:*                                    3333
''';
      final win = SystemParsers.parseWindowsActiveNetstat(winOut);
      expect(win.length, 2);
      expect(win.first.state, 'ESTABLISHED');
      expect(win.first.pid, '2222');
    });
  });
}

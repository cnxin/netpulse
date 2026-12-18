import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart' as cs;
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/core/models/terminal_models.dart';
import 'package:netpulse/core/services/credential_vault.dart';
import 'package:netpulse/core/services/linux_monitor_service.dart';
import 'package:netpulse/core/services/sftp_service.dart';
import 'package:netpulse/core/services/ssh_transport.dart';
import 'package:netpulse/core/services/telnet_transport.dart';
import 'package:netpulse/core/services/terminal_transport.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_tokens.dart';
import 'package:netpulse/features/toolbox/tools/terminal_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('CredentialVault & TerminalStore', () {
    test('encrypts, unlocks, rejects wrong password, locks, and persists iteration count', () async {
      SharedPreferences.setMockInitialValues({});
      final vault = CredentialVault.instance;
      await vault.resetVault();
      expect(await vault.hasVault(), isFalse);
      expect(vault.isUnlocked, isFalse);

      expect(await vault.unlockOrCreate('master-pass-1', iterations: 1000), isTrue);
      expect(vault.isUnlocked, isTrue);
      await vault.putSecret('s1', const TerminalSecret(password: 'p@ss-1', privateKeyPem: 'KEY'));
      expect(vault.getSecret('s1')?.password, 'p@ss-1');

      vault.lock();
      expect(vault.isUnlocked, isFalse);
      expect(vault.getSecret('s1'), isNull);
      expect(await vault.hasVault(), isTrue);

      expect(await vault.unlockOrCreate('wrong-pass'), isFalse);
      expect(vault.isUnlocked, isFalse);

      // Re-open with persisted iteration count (1000) and verify secret intact.
      expect(await vault.unlockOrCreate('master-pass-1'), isTrue);
      expect(vault.getSecret('s1')?.password, 'p@ss-1');
      expect(vault.getSecret('s1')?.privateKeyPem, 'KEY');

      await vault.resetVault();
    });

    test('exportProfilesJson strictly omits secrets and imports cleanly', () async {
      SharedPreferences.setMockInitialValues({});
      const prof = TerminalSessionProfile(
        id: 'sw1',
        name: 'Core-SW',
        group: 'Core',
        host: '10.0.0.1',
        port: 22,
        username: 'admin',
        hasSavedSecret: true,
      );
      final raw = TerminalStore.exportProfilesJson(const [prof]);
      expect(raw.contains('hasSavedSecret'), isFalse);
      expect(raw.contains('password'), isTrue); // authType: 'password'
      expect(raw.contains('p@ss'), isFalse);

      final imported = TerminalStore.importProfilesJson(raw);
      expect(imported.length, 1);
      expect(imported.first.host, '10.0.0.1');
      expect(imported.first.hasSavedSecret, isFalse);

      const kh = KnownHostEntry(
        hostKeyId: '10.0.0.1:22',
        keyType: 'ssh-ed25519',
        sha256Fingerprint: 'SHA256:abc123',
        addedAtIso: '2026-12-18T00:00:00Z',
      );
      await TerminalStore.saveKnownHost(kh);
      final loaded = await TerminalStore.loadKnownHosts();
      expect(loaded['10.0.0.1:22']?.sha256Fingerprint, 'SHA256:abc123');
    });
  });

  group('TerminalStreamCodec, Highlighter & Recorder', () {
    test('decodes split UTF-8 and GBK multi-byte Chinese characters without corruption', () {
      final utf8Bytes = Uint8List.fromList(utf8.encode('核心交换机'));
      final uCodec = TerminalStreamCodec(TerminalCharset.utf8);
      final p1 = uCodec.decode(Uint8List.sublistView(utf8Bytes, 0, 2)); // partial 3-byte char
      final p2 = uCodec.decode(Uint8List.sublistView(utf8Bytes, 2, 7)); // completes + partial
      final p3 = uCodec.decode(Uint8List.sublistView(utf8Bytes, 7));
      expect('$p1$p2$p3', '核心交换机');

      final gbkBytes = Uint8List.fromList(const cs.GbkCodec(allowMalformed: true).encode('接口正常'));
      final gCodec = TerminalStreamCodec(TerminalCharset.gbk);
      final g1 = gCodec.decode(Uint8List.sublistView(gbkBytes, 0, 3)); // 1 char + 1 lead byte
      final g2 = gCodec.decode(Uint8List.sublistView(gbkBytes, 3));
      expect('$g1$g2', '接口正常');

      final lCodec = TerminalStreamCodec(TerminalCharset.latin1);
      expect(lCodec.decode(Uint8List.fromList([0x41, 0xE9])), 'Aé');
    });

    test('highlights plain keywords safely and skips colored runs and alt-screen', () {
      final hl = TerminalHighlighter()..setRules(kDefaultHighlightRules);
      final plain = hl.apply('GigabitEthernet0/0/1 is up 10.0.0.254');
      expect(AnsiUtils.stripAnsi(plain), 'GigabitEthernet0/0/1 is up 10.0.0.254');
      expect(plain, contains('\x1B[36mGigabitEthernet0/0/1\x1B[0m'));
      expect(plain, contains('\x1B[1;32mup\x1B[0m'));
      expect(plain, contains('\x1B[1;35m10.0.0.254\x1B[0m'));

      // Existing ANSI color stays untouched.
      const colored = '\x1B[31mdown\x1B[0m';
      expect(hl.apply(colored), colored);

      // Alt-screen (e.g. vim/top) skips highlighting until exited.
      final inAlt = hl.apply('\x1B[?1049hstatus down 10.0.0.1');
      expect(inAlt, '\x1B[?1049hstatus down 10.0.0.1');
      final afterAlt = hl.apply('\x1B[?1049lstatus down');
      expect(afterAlt, contains('\x1B[1;31mdown\x1B[0m'));
    });

    test('expands log template and writes stripped timestamped lines', () async {
      final name = TerminalLogRecorder.expandTemplate(
        '%Y-%M-%D_%H.log',
        host: '10.0.0.1:22',
        now: DateTime(2026, 12, 18, 9, 5, 3),
      );
      expect(name, '2026-12-18_10.0.0.1_22.log');

      final dir = await Directory.systemTemp.createTemp('np_term_test_');
      try {
        final path = '${dir.path}/out.log';
        final rec = await TerminalLogRecorder.open(path, stripAnsi: true, timestampLines: true);
        rec.write('\x1B[32mline1\x1B[0m\r\nline2\r\n');
        await rec.close();
        final text = await File(path).readAsString();
        expect(text.contains('\x1B['), isFalse);
        expect(text, contains('] line1\n'));
        expect(text, contains('] line2\n'));
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('supports sendSlowPaste cancellation and runQuickButtonCommand escapes', () async {
      final sent = <String>[];
      var cancel = false;
      await sendSlowPaste(
        text: 'a\r\nb\r\nc',
        lineEnding: 'cr',
        lineDelayMs: 1,
        writeText: sent.add,
        isCancelled: () => cancel,
        onProgress: (done, total) {
          if (done == 2) cancel = true;
        },
      );
      expect(sent.join(), 'a\rb\r');

      final btnOut = <String>[];
      await runQuickButtonCommand(
        template: r'save\r\py\r',
        lineEnding: 'crlf',
        writeText: btnOut.add,
        pauseDuration: const Duration(milliseconds: 5),
      );
      expect(btnOut, ['save\r\n', 'y\r\n']);
    });
  });

  group('TelnetTransport RFC 854 loopback', () {
    test('negotiates TTYPE/NAWS, escapes/unescapes IAC IAC, and sends BRK/NOP', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final receivedByServer = <int>[];
      final serverGotSocket = Completer<Socket>();
      server.listen((sock) {
        serverGotSocket.complete(sock);
        sock.listen(receivedByServer.addAll);
      });

      final client = await TelnetTransport.connect(host: '127.0.0.1', port: server.port, cols: 120, rows: 40);
      final receivedByClient = <int>[];
      final clientSub = client.output.listen(receivedByClient.addAll);
      final peer = await serverGotSocket.future;

      // Ask TTYPE + NAWS, send subneg TTYPE SEND, plus payload containing escaped IAC (0xFF 0xFF).
      peer.add([
        255, 253, 24, // DO TTYPE
        255, 250, 24, 1, 255, 240, // SB TTYPE SEND SE
        255, 253, 31, // DO NAWS
        0x48, 0x69, 255, 255, 0x21, // "Hi" + 0xFF + "!"
      ]);
      await peer.flush();
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(receivedByClient, [0x48, 0x69, 0xFF, 0x21]);
      expect(
        _containsSublist(receivedByServer, [255, 251, 24]), // WILL TTYPE
        isTrue,
      );
      expect(
        _containsSublist(receivedByServer, [255, 250, 24, 0, ...ascii.encode('xterm-256color'), 255, 240]),
        isTrue,
      );
      expect(
        _containsSublist(receivedByServer, [255, 251, 31, 255, 250, 31, 0, 120, 0, 40, 255, 240]),
        isTrue,
      );

      client.resize(80, 24);
      client.write(Uint8List.fromList([0x41, 0xFF, 0x42]));
      await client.sendBreak();
      await client.sendKeepAlive();
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(_containsSublist(receivedByServer, [255, 250, 31, 0, 80, 0, 24, 255, 240]), isTrue);
      expect(_containsSublist(receivedByServer, [0x41, 0xFF, 0xFF, 0x42]), isTrue);
      expect(_containsSublist(receivedByServer, [255, 243]), isTrue); // IAC BRK
      expect(_containsSublist(receivedByServer, [255, 241]), isTrue); // IAC NOP

      await clientSub.cancel();
      await client.close();
      peer.destroy();
      await server.close();
    });
  });

  group('LinuxMonitorService, SftpService & SSH fingerprint', () {
    test('parses Linux metrics with CPU and NIC deltas and ignores non-Linux output', () {
      expect(LinuxMonitorService.parse('Error: Unrecognized command found'), isNull);

      const sample1 = '''
__NP_LINUX_OK__
===OS===
PRETTY_NAME="Ubuntu 24.04 LTS"
===KERNEL===
Linux 6.8.0
===UPTIME===
90061.12 300000.00
===LOAD===
0.42 0.35 0.28 1/200 1234
===CPU===
cpu  100 0 100 800 0 0 0 0
===MEM===
MemTotal:        8000000 kB
MemFree:         1000000 kB
MemAvailable:    6000000 kB
SwapTotal:       2000000 kB
SwapFree:        1500000 kB
===DISK===
/dev/vda1 1000000 400000 600000 40% /
tmpfs 500000 100 499900 1% /run
===NET===
  lo: 1000 10 0 0 0 0 0 0 1000 10
  eth0: 1000000 100 0 0 0 0 0 0 2000000 100
===PS===
  PID %CPU %MEM COMMAND
  101 12.5  3.0 nginx
===DOCKER===
web\tUp 2 hours
''';
      final t1 = DateTime(2026, 12, 18, 12, 0, 0);
      final s1 = LinuxMonitorService.parse(sample1, now: t1)!;
      expect(s1.osName, 'Ubuntu 24.04 LTS');
      expect(s1.kernel, 'Linux 6.8.0');
      expect(s1.uptimeText, '1天 1时 1分');
      expect(s1.cpuPct, isNull);
      expect(s1.memPct, closeTo(25.0, 0.1));
      expect(s1.swapPct, closeTo(25.0, 0.1));
      expect(s1.disks.length, 1);
      expect(s1.disks.first.mount, '/');
      expect(s1.nics.length, 1);
      expect(s1.topProcs.first.command, 'nginx');
      expect(s1.containers.first.name, 'web');

      final sample2 = sample1
          .replaceFirst('cpu  100 0 100 800 0 0 0 0', 'cpu  300 0 200 1300 0 0 0 0')
          .replaceFirst('eth0: 1000000 100 0 0 0 0 0 0 2000000 100', 'eth0: 2250000 100 0 0 0 0 0 0 2500000 100');
      final s2 = LinuxMonitorService.parse(sample2, previous: s1, now: t1.add(const Duration(seconds: 2)))!;
      // dt = 800, di = 500 -> busy = 300/800 = 37.5%
      expect(s2.cpuPct, closeTo(37.5, 0.01));
      // rx delta = 1,250,000 B in 2s = 5.0 Mbps; tx delta = 500,000 B in 2s = 2.0 Mbps
      expect(s2.nics.first.rxMbps, closeTo(5.0, 0.01));
      expect(s2.nics.first.txMbps, closeTo(2.0, 0.01));
    });

    test('formats OpenSSH SHA256 fingerprint without padding and handles SFTP paths', () {
      final blob = Uint8List.fromList(utf8.encode('example-host-key'));
      final expected = 'SHA256:${base64.encode(sha256.convert(blob).bytes).replaceAll('=', '')}';
      final fp = SshTransport.formatSha256Fingerprint(blob);
      expect(fp, expected);
      expect(fp.endsWith('='), isFalse);

      expect(SftpService.joinPath('/', 'etc'), '/etc');
      expect(SftpService.joinPath('/etc', 'hosts'), '/etc/hosts');
      expect(SftpService.parentPath('/etc/hosts'), '/etc');
      expect(SftpService.parentPath('/etc'), '/');
      expect(SftpService.parentPath('/'), '/');
    });
  });

  group('TerminalPage widget layouts', () {
    Widget wrap(AppController ctrl) => AppScope(
          controller: ctrl,
          child: MaterialApp(
            theme: ThemeData.light().copyWith(extensions: const [NetPulseTokens.light]),
            home: const Scaffold(body: TerminalPage()),
          ),
        );

    testWidgets('renders cleanly at desktop 1280x860 and switches protocols', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(wrap(ctrl));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('全协议终端'), findsOneWidget);
      expect(tester.takeException(), isNull);

      for (final label in ['Telnet', 'Serial', 'SSH']) {
        final f = find.text(label).first;
        await tester.ensureVisible(f);
        await tester.tap(f);
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull, reason: 'Overflow on desktop protocol $label');
      }
    });

    testWidgets('renders cleanly at mobile 390x844 and switches all 5 panes', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(wrap(ctrl));
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.takeException(), isNull);

      for (final pane in ['会话', '文件', '状态', '按钮', '终端']) {
        final f = find.text(pane).first;
        await tester.ensureVisible(f);
        await tester.tap(f);
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull, reason: 'Overflow on mobile pane $pane');
      }

      for (final proto in ['Telnet', 'Serial']) {
        final f = find.text(proto).first;
        await tester.ensureVisible(f);
        await tester.tap(f);
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull, reason: 'Overflow on mobile protocol $proto');
      }
    });
  });
}

bool _containsSublist(List<int> haystack, List<int> needle) {
  if (needle.isEmpty || needle.length > haystack.length) return false;
  for (var i = 0; i <= haystack.length - needle.length; i++) {
    var ok = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        ok = false;
        break;
      }
    }
    if (ok) return true;
  }
  return false;
}

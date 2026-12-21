import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:charset/charset.dart' as cs;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/core/models/network_models.dart';
import 'package:netpulse/core/models/terminal_models.dart';
import 'package:netpulse/core/services/telnet_transport.dart';
import 'package:netpulse/core/services/terminal_transport.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_tokens.dart';
import 'package:netpulse/core/utils/platform_info.dart';
import 'package:netpulse/features/shell/app_shell.dart';
import 'package:netpulse/features/toolbox/tools/terminal_input.dart';
import 'package:netpulse/features/toolbox/tools/terminal_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

void main() {
  group('TelnetProtocolProcessor RFC 1143 Q-Method & NVT cleanup', () {
    test('does not ping-pong on WONT/DONT for disabled options or duplicate WILL/DO replies', () {
      final sent = <List<int>>[];
      final proc = TelnetProtocolProcessor(sendRaw: (b) => sent.add(List<int>.from(b)), cols: 120, rows: 36);

      // Server sends WONT and DONT for options that are already disabled (e.g. AUTH=37, ENCRYPT=38, BINARY=0).
      final out1 = proc.processIncoming(Uint8List.fromList([
        255, 252, 37, // IAC WONT AUTH
        255, 254, 38, // IAC DONT ENCRYPT
        255, 252, 0, // IAC WONT BINARY
        255, 254, 0, // IAC DONT BINARY
      ]));
      expect(out1, isEmpty);
      expect(sent, isEmpty, reason: 'RFC 1143: never reply to WONT/DONT for already-disabled options');

      // Server sends WILL ECHO and WILL SGA twice — should only acknowledge once each.
      proc.processIncoming(Uint8List.fromList([255, 251, 1, 255, 251, 3]));
      expect(sent.length, 2);
      expect(sent[0], [255, 253, 1]); // IAC DO ECHO
      expect(sent[1], [255, 253, 3]); // IAC DO SGA

      sent.clear();
      proc.processIncoming(Uint8List.fromList([255, 251, 1, 255, 251, 3]));
      expect(sent, isEmpty, reason: 'RFC 1143: repeated WILL for enabled remote option must not elicit duplicate DO');

      // Server sends DO NAWS twice — should reply WILL NAWS + SB NAWS only once.
      proc.processIncoming(Uint8List.fromList([255, 253, 31]));
      expect(sent.length, 2);
      expect(sent[0], [255, 251, 31]); // IAC WILL NAWS
      expect(sent[1].sublist(0, 3), [255, 250, 31]); // IAC SB NAWS ...
      sent.clear();
      proc.processIncoming(Uint8List.fromList([255, 253, 31]));
      expect(sent, isEmpty);
    });

    test('strips RFC 854 CR-NUL and stray NUL, recovers safely from SB_IAC, and cycles TTYPE', () {
      final sent = <List<int>>[];
      final proc = TelnetProtocolProcessor(sendRaw: (b) => sent.add(List<int>.from(b)));

      // Interleaved NVT CR-NUL, stray NUL, subnegotiation with embedded IAC, and switch prompt.
      final payload = <int>[
        ...ascii.encode('Password:\r'),
        0x00, // RFC 854 CR NUL
        0x00, // stray NUL
        255, 250, 24, 1, 255, 240, // IAC SB TTYPE SEND IAC SE (#1 -> xterm-256color)
        255, 250, 24, 1, 255, 240, // IAC SB TTYPE SEND IAC SE (#2 -> xterm)
        255, 250, 24, 1, 255, 240, // IAC SB TTYPE SEND IAC SE (#3 -> vt100)
        255, 250, 24, 1, 255, 240, // IAC SB TTYPE SEND IAC SE (#4 -> stays vt100)
        255, 250, 39, 1, 255, 251, 1, // Malformed/abrupt IAC WILL ECHO inside SB should recover cleanly
        ...ascii.encode('<SW-CORE-01>'),
      ];
      final out = proc.processIncoming(Uint8List.fromList(payload));
      final text = utf8.decode(out, allowMalformed: false);
      expect(text, 'Password:\r<SW-CORE-01>');
      expect(text.contains('\u0000'), isFalse);
      expect(text.contains('\uFFFD'), isFalse);

      // Verify TTYPE responses cycle xterm-256color -> xterm -> vt100 -> vt100.
      final ttypeReplies = sent.where((b) => b.length > 4 && b[0] == 255 && b[1] == 250 && b[2] == 24).toList();
      expect(ttypeReplies.length, 4);
      String extractTtype(List<int> pkt) => ascii.decode(pkt.sublist(4, pkt.length - 2));
      expect(extractTtype(ttypeReplies[0]), 'xterm-256color');
      expect(extractTtype(ttypeReplies[1]), 'xterm');
      expect(extractTtype(ttypeReplies[2]), 'vt100');
      expect(extractTtype(ttypeReplies[3]), 'vt100');
    });

    test('TelnetTransport loopback buffers pre-listen banner and strips negotiation cleanly', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      server.listen((sock) {
        // Send negotiation + banner immediately upon accept before client attaches output.listen.
        sock.add([
          255, 251, 1, // IAC WILL ECHO
          255, 251, 3, // IAC WILL SGA
          255, 253, 24, // IAC DO TTYPE
          ...ascii.encode('login:\r'),
          0x00,
          ...ascii.encode('<SW-CORE-01>'),
        ]);
        sock.flush();
      });

      final tr = await TelnetTransport.connect(host: '127.0.0.1', port: server.port, cols: 100, rows: 30);
      addTearDown(tr.close);

      // Deliberately delay before attaching listener to verify pre-listen buffering.
      await Future<void>.delayed(const Duration(milliseconds: 60));
      final chunks = <int>[];
      final gotPrompt = Completer<void>();
      final sub = tr.output.listen((bytes) {
        chunks.addAll(bytes);
        if (ascii.decode(chunks, allowInvalid: true).contains('<SW-CORE-01>') && !gotPrompt.isCompleted) {
          gotPrompt.complete();
        }
      });
      addTearDown(sub.cancel);

      await gotPrompt.future.timeout(const Duration(seconds: 3));
      final decoded = TerminalStreamCodec(TerminalCharset.auto).decode(Uint8List.fromList(chunks));
      expect(decoded, 'login:\r<SW-CORE-01>');
      expect(decoded.contains('\uFFFD'), isFalse);
    });
  });

  group('TerminalStreamCodec auto (UTF-8 / GBK / stray high-byte sanitization)', () {
    test('decodes split UTF-8 cleanly and encodes UTF-8 by default', () {
      final codec = TerminalStreamCodec(TerminalCharset.auto);
      final bytes = Uint8List.fromList(utf8.encode('接口状态：正常'));
      final part1 = codec.decode(Uint8List.sublistView(bytes, 0, 4));
      final part2 = codec.decode(Uint8List.sublistView(bytes, 4));
      expect('$part1$part2', '接口状态：正常');
      expect(codec.encode('配置'), utf8.encode('配置'));
    });

    test('auto-detects GBK across split chunks and adapts outgoing encode to GBK', () {
      final codec = TerminalStreamCodec(TerminalCharset.auto);
      final gbkBytes = Uint8List.fromList(const cs.GbkCodec().encode('华为交换机状态正常'));
      // Split right in the middle of a GBK double-byte character (index 3).
      final p1 = codec.decode(Uint8List.sublistView(gbkBytes, 0, 3));
      final p2 = codec.decode(Uint8List.sublistView(gbkBytes, 3));
      expect('$p1$p2', '华为交换机状态正常');
      expect(codec.encode('保存'), const cs.GbkCodec().encode('保存'));
    });

    test('sanitizes orphan reflected Telnet/high bytes before switch prompt with zero U+FFFD', () {
      final codec = TerminalStreamCodec(TerminalCharset.auto);
      // Simulate 6 stray reflected Telnet/control high bytes right before prompt.
      final raw = Uint8List.fromList([
        0xFF, 0xFB, 0x01, 0xFF, 0xFD, 0x18,
        ...ascii.encode('<SW-CORE-01>dis this'),
      ]);
      final decoded = codec.decode(raw);
      expect(decoded.contains('\uFFFD'), isFalse, reason: 'Must never render replacement diamonds for orphan bytes');
      expect(decoded, endsWith('<SW-CORE-01>dis this'));
    });

    test('TerminalSessionProfile defaults to TerminalCharset.auto', () {
      const p = TerminalSessionProfile(id: 'p1', name: 'Switch-01');
      expect(p.charset, TerminalCharset.auto);
      expect(TerminalCharset.fromWire(null), TerminalCharset.auto);
      expect(TerminalCharset.fromWire('auto'), TerminalCharset.auto);
      expect(TerminalCharset.fromWire('gbk'), TerminalCharset.gbk);
    });
  });

  group('AppController & AppShell collapsible sidebar and Zen mode', () {
    test('desktopSidebarCollapsed persists and terminalZenMode auto-resets outside terminal', () async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      addTearDown(ctrl.dispose);

      expect(ctrl.desktopSidebarCollapsed, isFalse);
      ctrl.setDesktopSidebarCollapsed(true);
      expect(ctrl.desktopSidebarCollapsed, isTrue);

      final ctrl2 = AppController();
      await ctrl2.load();
      addTearDown(ctrl2.dispose);
      expect(ctrl2.desktopSidebarCollapsed, isTrue);

      ctrl.openTool(ToolIds.terminal);
      ctrl.setTerminalZenMode(true);
      expect(ctrl.terminalZenMode, isTrue);

      // Leaving terminal must auto-deactivate terminalZenMode.
      ctrl.closeActiveTool();
      expect(ctrl.terminalZenMode, isFalse);
    });

    testWidgets('AppShell hides outer sidebar on toggle and enters Zen fullscreen cleanly', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      ctrl.openTool(ToolIds.terminal);
      addTearDown(ctrl.dispose);

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        AppScope(
          controller: ctrl,
          child: MaterialApp(
            theme: ThemeData.light().copyWith(extensions: const [NetPulseTokens.light]),
            home: const AppShell(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('desktop_sidebar_toggle')), findsOneWidget);

      // Collapse outer sidebar via top bar toggle button.
      await tester.tap(find.byKey(const Key('desktop_sidebar_toggle')));
      await tester.pump(const Duration(milliseconds: 80));
      expect(ctrl.desktopSidebarCollapsed, isTrue);
      expect(tester.takeException(), isNull);

      // Enter Zen Focus mode via terminal toolbar button.
      await tester.tap(find.byKey(const Key('terminal_toggle_zen')));
      await tester.pump(const Duration(milliseconds: 80));
      expect(ctrl.terminalZenMode, isTrue);
      expect(find.byKey(const Key('desktop_sidebar_toggle')), findsNothing);
      expect(find.byKey(const Key('terminal_exit_zen_btn')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Exit Zen Focus mode cleanly.
      await tester.tap(find.byKey(const Key('terminal_exit_zen_btn')));
      await tester.pump(const Duration(milliseconds: 80));
      expect(ctrl.terminalZenMode, isFalse);
      expect(find.byKey(const Key('desktop_sidebar_toggle')), findsOneWidget);
      // Drain background page startup timers cleanly before test teardown.
      await tester.pump(const Duration(seconds: 4));
      expect(tester.takeException(), isNull);
    });
  });

  group('TerminalPage v2.9.0 zoom, command window (A3), right-click (A1) & shortcuts', () {
    Widget wrap(AppController ctrl, Widget child) => AppScope(
          controller: ctrl,
          child: MaterialApp(
            theme: ThemeData.light().copyWith(extensions: const [NetPulseTokens.light]),
            home: Scaffold(body: child),
          ),
        );

    testWidgets('zoom A+/A-/reset updates TerminalView fontSize and persists', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      addTearDown(ctrl.dispose);

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(wrap(ctrl, const TerminalPage()));
      await tester.pump(const Duration(milliseconds: 100));

      double currentFontSize() => tester.widget<TerminalView>(find.byType(TerminalView)).textStyle.fontSize;
      expect(currentFontSize(), 13.5);

      await tester.tap(find.byKey(const Key('terminal_zoom_in')));
      await tester.pump(const Duration(milliseconds: 60));
      expect(currentFontSize(), 14.5);

      await tester.tap(find.byKey(const Key('terminal_zoom_out')));
      await tester.pump(const Duration(milliseconds: 60));
      expect(currentFontSize(), 13.5);

      await tester.tap(find.byKey(const Key('terminal_zoom_in')));
      await tester.tap(find.byKey(const Key('terminal_zoom_in')));
      await tester.pump(const Duration(milliseconds: 60));
      expect(currentFontSize(), 15.5);

      await tester.tap(find.byKey(const Key('terminal_zoom_reset')));
      await tester.pump(const Duration(milliseconds: 60));
      expect(currentFontSize(), 13.5);
      expect(tester.takeException(), isNull);
    });

    testWidgets('A3: clicking quick button defaults to filling bottom Command Window & toggles multiline safely',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      addTearDown(ctrl.dispose);

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(wrap(ctrl, const TerminalPage()));
      await tester.pump(const Duration(milliseconds: 100));

      final cmdField = find.byKey(const Key('terminal_cmd_input'));
      expect(cmdField, findsOneWidget);
      expect(tester.widget<TextField>(cmdField).controller!.text, isEmpty);

      // Tap a default quick button (e.g. '接口摘要').
      final qb = find.text('接口摘要').first;
      await tester.ensureVisible(qb);
      await tester.tap(qb);
      await tester.pump(const Duration(milliseconds: 80));

      final filled = tester.widget<TextField>(cmdField).controller!.text;
      expect(filled, isNotEmpty);
      expect(filled, contains('interface brief'));

      // Toggle multiline script mode and verify zero overflow.
      await tester.tap(find.byKey(const Key('cmd_multiline_toggle')));
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.takeException(), isNull);

      // Toggle all 4 layout chrome controls without overflow.
      for (final k in const [
        Key('terminal_toggle_connect'),
        Key('terminal_toggle_left'),
        Key('terminal_toggle_bottom'),
        Key('terminal_toggle_bottom'),
        Key('terminal_toggle_connect'),
      ]) {
        await tester.tap(find.byKey(k));
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull, reason: 'Overflow toggling $k');
      }
    });

    testWidgets('A1: secondary right-click opens context menu by default and toggles 网工极速模式', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ctrl = AppController();
      await ctrl.load();
      addTearDown(ctrl.dispose);

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(wrap(ctrl, const TerminalPage()));
      await tester.pump(const Duration(milliseconds: 100));

      final tvCenter = tester.getCenter(find.byType(TerminalView));
      final pointer = TestPointer(1, PointerDeviceKind.mouse, null, kSecondaryMouseButton);
      await tester.sendEventToBinding(pointer.down(tvCenter, buttons: kSecondaryMouseButton));
      await tester.sendEventToBinding(pointer.up());
      await tester.pumpAndSettle();

      expect(find.text('复制终端全部缓冲'), findsOneWidget);
      expect(find.text('粘贴到底部命令行编辑'), findsOneWidget);
      expect(find.textContaining('网工极速模式'), findsOneWidget);

      // Switch to 网工极速模式 via the right-click menu.
      await tester.tap(find.textContaining('网工极速模式'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('np_term_ui_rc_direct'), isTrue);
    });

    testWidgets('NpTerminalInput triggers F11 Zen, zoom shortcuts, and smart Ctrl+C when selection exists',
        (tester) async {
      final output = <String>[];
      final terminal = Terminal(onOutput: output.add);
      terminal.write('hello switch');
      final controller = TerminalController();
      final focusNode = FocusNode();
      addTearDown(() {
        controller.dispose();
        focusNode.dispose();
      });

      var zenCount = 0;
      var zoomInCount = 0;
      var zoomOutCount = 0;
      var zoomResetCount = 0;
      var copyCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 200,
              child: NpTerminalInput(
                terminal: terminal,
                controller: controller,
                focusNode: focusNode,
                isConnected: true,
                smartCtrlC: true,
                onScrollToBottom: () {},
                onToggleZen: () => zenCount++,
                onZoomIn: () => zoomInCount++,
                onZoomOut: () => zoomOutCount++,
                onZoomReset: () => zoomResetCount++,
                onCopySelection: () => copyCount++,
                child: const ColoredBox(color: Colors.black),
              ),
            ),
          ),
        ),
      );

      focusNode.requestFocus();
      await tester.pump();

      // F11 -> Zen toggle
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pump();
      expect(zenCount, 1);

      // Platform zoom modifier (Meta on Apple, Control on Windows/Linux)
      final modKey = (PlatformInfo.isMacOS || PlatformInfo.isIOS)
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await tester.sendKeyDownEvent(modKey);
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      await tester.sendKeyEvent(LogicalKeyboardKey.minus);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
      await tester.sendKeyUpEvent(modKey);
      await tester.pump();
      expect(zoomInCount, 1);
      expect(zoomOutCount, 1);
      expect(zoomResetCount, 1);

      // Explicit copy with selection calls onCopySelection and does NOT emit 0x03.
      controller.setSelection(
        terminal.buffer.createAnchor(0, 0),
        terminal.buffer.createAnchor(5, 0),
      );
      await tester.sendKeyDownEvent(modKey);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(modKey);
      await tester.pump();
      expect(copyCount, 1);
      expect(output, isNot(contains('\x03')));
    });
  });

  group('v2.9.1 TerminalPasteSanitizer & IME paste guard (no accidental Enter)', () {
    test('treats single line with trailing CR/LF as single line and strips trailing Enter', () {
      for (final sample in const [
        'display current-configuration\r\n',
        'display current-configuration\n',
        'display current-configuration\r',
        '10.0.0.1\r\n\r\n',
        'ping 10.0.0.1\u2028',
      ]) {
        final plan = TerminalPasteSanitizer.analyze(sample);
        expect(plan.isOnlyBlankNewlines, isFalse);
        expect(plan.isMultiLine, isFalse, reason: 'Trailing newline must not turn single command into multiline: $sample');
        expect(plan.hadTrailingNewline, isTrue);
        expect(plan.trimmedEnd.contains('\r'), isFalse);
        expect(plan.trimmedEnd.contains('\n'), isFalse);
      }

      final blank = TerminalPasteSanitizer.analyze('\r\n\n\r');
      expect(blank.isOnlyBlankNewlines, isTrue);
      expect(blank.lineCount, 0);
    });

    test('formats multiline direct paste with protocol EOL and defaults to stripping trailing Enter', () {
      final plan = TerminalPasteSanitizer.analyze('sys\r\nint g1/0/1\r\ndis this\r\n');
      expect(plan.isMultiLine, isTrue);
      expect(plan.lineCount, 3);
      expect(plan.hadTrailingNewline, isTrue);

      final safe = TerminalPasteSanitizer.formatForDirectPaste(
        plan,
        eol: '\r',
        stripTrailingEnter: true,
      );
      expect(safe, 'sys\rint g1/0/1\rdis this');
      expect(safe.endsWith('\r'), isFalse);
      expect(safe.contains('\n'), isFalse, reason: 'Never send raw Windows CRLF to CR-mode switches');

      final withFinalEnter = TerminalPasteSanitizer.formatForDirectPaste(
        plan,
        eol: '\r',
        stripTrailingEnter: false,
      );
      expect(withFinalEnter, 'sys\rint g1/0/1\rdis this\r');
    });

    test('cleanSelection strips trailing spaces per line and accidental trailing newline', () {
      expect(
        TerminalPasteSanitizer.cleanSelection('GigabitEthernet1/0/1    \n   \n'),
        'GigabitEthernet1/0/1',
      );
      expect(
        TerminalPasteSanitizer.cleanSelection('line1  \r\nline2\t \r\n'),
        'line1\nline2',
      );
    });

    testWidgets('NpTerminalInput routes Win+V / IME newline injections through onPasteText without sending Enter',
        (tester) async {
      final calls = <MethodCall>[];
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.textInput, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.textInput, null));

      final output = <String>[];
      final routedPastes = <String>[];
      final terminal = Terminal(onOutput: output.add);
      final controller = TerminalController();
      final focusNode = FocusNode();
      addTearDown(() {
        controller.dispose();
        focusNode.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 200,
              child: NpTerminalInput(
                terminal: terminal,
                controller: controller,
                focusNode: focusNode,
                isConnected: true,
                onScrollToBottom: () {},
                onPasteText: (t) async => routedPastes.add(t),
                child: const ColoredBox(color: Colors.black),
              ),
            ),
          ),
        ),
      );

      focusNode.requestFocus();
      await tester.pump();

      final setClientCall = calls.where((c) => c.method == 'TextInput.setClient').last;
      final clientId = (setClientCall.arguments as List<dynamic>)[0] as int;

      const injected = 'display version\r\n';
      final encoded = const JSONMethodCodec().encodeMethodCall(
        MethodCall('TextInputClient.updateEditingState', [
          clientId,
          {
            'text': injected,
            'selectionBase': injected.length,
            'selectionExtent': injected.length,
            'composingBase': -1,
            'composingExtent': -1,
          },
        ]),
      );
      await messenger.handlePlatformMessage(SystemChannels.textInput.name, encoded, (_) {});
      await tester.pump();

      expect(routedPastes, [injected]);
      expect(output, isEmpty, reason: 'IME/Win+V paste with newline must never directly emit CR to terminal');
    });
  });
}

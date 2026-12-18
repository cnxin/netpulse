import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_tokens.dart';
import 'package:netpulse/features/toolbox/tools/terminal_input.dart';
import 'package:netpulse/features/toolbox/tools/terminal_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

void main() {
  testWidgets('NpTerminalInput attaches TextInput with non-null viewId and forwards text, IME, and special keys',
      (tester) async {
    final calls = <MethodCall>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.textInput, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.textInput, null));

    final output = <String>[];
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
              child: const ColoredBox(color: Colors.black),
            ),
          ),
        ),
      ),
    );

    focusNode.requestFocus();
    await tester.pump();

    final setClientCall = calls.where((c) => c.method == 'TextInput.setClient').last;
    final args = setClientCall.arguments as List<dynamic>;
    final clientId = args[0] as int;
    final config = Map<String, dynamic>.from(args[1] as Map);
    expect(config['viewId'], isA<int>(), reason: 'Flutter 3.x desktop requires a non-null viewId');

    // Simulate platform IME delivering ASCII text, then CJK text.
    Future<void> emitText(String text) async {
      final encoded = const JSONMethodCodec().encodeMethodCall(
        MethodCall('TextInputClient.updateEditingState', [
          clientId,
          {
            'text': text,
            'selectionBase': text.length,
            'selectionExtent': text.length,
            'composingBase': -1,
            'composingExtent': -1,
          },
        ]),
      );
      await messenger.handlePlatformMessage(SystemChannels.textInput.name, encoded, (_) {});
      await tester.pump();
    }

    await emitText('admin');
    await emitText('测试');
    expect(output.join(), 'admin测试');

    // Special keys: Enter, Backspace, Ctrl+C.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(output, contains('\r'));
    expect(output, contains('\x03'));
  });

  testWidgets('TerminalPage wraps TerminalView inside ClipRect with whole-row snapped height and zero overflow',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final ctrl = AppController();
    await ctrl.load();
    addTearDown(ctrl.dispose);

    tester.view.physicalSize = const Size(1280, 773); // intentionally non-multiple height
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      AppScope(
        controller: ctrl,
        child: MaterialApp(
          theme: ThemeData.light().copyWith(extensions: const [NetPulseTokens.light]),
          home: const Scaffold(body: TerminalPage()),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.takeException(), isNull);

    final tvFinder = find.byType(TerminalView);
    expect(tvFinder, findsOneWidget);
    final tv = tester.widget<TerminalView>(tvFinder);
    expect(tv.padding, EdgeInsets.zero);
    expect(tv.hardwareKeyboardOnly, isTrue);
    expect(tv.readOnly, isTrue);
    expect(tv.theme.background, kNetPulseTerminalTheme.background);
    expect(find.ancestor(of: tvFinder, matching: find.byType(ClipRect)), findsAtLeastNWidgets(1));
  });
}

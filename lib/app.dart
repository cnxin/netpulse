import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'core/state/app_controller.dart';
import 'core/theme/app_theme.dart';
import 'core/widgets/command_palette.dart';
import 'features/shell/app_shell.dart';

class _OpenCommandPaletteIntent extends Intent {
  const _OpenCommandPaletteIntent();
}

class NetPulseApp extends StatefulWidget {
  const NetPulseApp({super.key, this.controller});
  final AppController? controller;

  @override
  State<NetPulseApp> createState() => _NetPulseAppState();
}

class _NetPulseAppState extends State<NetPulseApp> {
  late final AppController _controller;
  late final bool _ownsController;
  final _navKey = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? (AppController()..load());
  }

  @override
  void dispose() {
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      controller: _controller,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          return MaterialApp(
            navigatorKey: _navKey,
            title: 'NetPulse',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: _controller.themeMode,
            home: Shortcuts(
              shortcuts: const {
                SingleActivator(LogicalKeyboardKey.keyK, meta: true): _OpenCommandPaletteIntent(),
                SingleActivator(LogicalKeyboardKey.keyK, control: true): _OpenCommandPaletteIntent(),
              },
              child: Actions(
                actions: {
                  _OpenCommandPaletteIntent: CallbackAction<_OpenCommandPaletteIntent>(
                    onInvoke: (_) {
                      final ctx = _navKey.currentContext;
                      if (ctx != null) showCommandPalette(ctx, _controller);
                      return null;
                    },
                  ),
                },
                child: const Focus(
                  autofocus: true,
                  child: AppShell(),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

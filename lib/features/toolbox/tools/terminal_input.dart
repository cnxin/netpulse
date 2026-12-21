import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import '../../../core/utils/platform_info.dart';

/// Seamless dark-navy terminal theme matching NetPulse's terminal container (`#0B1120`).
const TerminalTheme kNetPulseTerminalTheme = TerminalTheme(
  cursor: Color(0xCC38BDF8),
  selection: Color(0x6638BDF8),
  foreground: Color(0xFFE2E8F0),
  background: Color(0xFF0B1120),
  black: Color(0xFF0F172A),
  red: Color(0xFFF87171),
  green: Color(0xFF34D399),
  yellow: Color(0xFFFBBF24),
  blue: Color(0xFF60A5FA),
  magenta: Color(0xFFC084FC),
  cyan: Color(0xFF22D3EE),
  white: Color(0xFFE2E8F0),
  brightBlack: Color(0xFF64748B),
  brightRed: Color(0xFFFCA5A5),
  brightGreen: Color(0xFF6EE7B7),
  brightYellow: Color(0xFFFDE68A),
  brightBlue: Color(0xFF93C5FD),
  brightMagenta: Color(0xFFD8B4FE),
  brightCyan: Color(0xFF67E8F9),
  brightWhite: Color(0xFFF8FAFC),
  searchHitBackground: Color(0x88F59E0B),
  searchHitBackgroundCurrent: Color(0xCCF59E0B),
  searchHitForeground: Color(0xFF0B1120),
);

/// Platform-aware monospace font style for `xterm` with clean CJK fallbacks and zoomable size.
TerminalStyle buildTerminalStyle({double fontSize = 13.5}) {
  final family = PlatformInfo.isWindows
      ? 'Consolas'
      : (PlatformInfo.isMacOS ? 'Menlo' : 'monospace');
  return TerminalStyle(
    fontSize: fontSize.clamp(10.0, 24.0),
    height: 1.28,
    fontFamily: family,
    fontFamilyFallback: const [
      'Consolas',
      'Menlo',
      'Monaco',
      'Sarasa Mono SC',
      'Microsoft YaHei Mono',
      'PingFang SC',
      'Microsoft YaHei UI',
      'Noto Sans Mono CJK SC',
      'Courier New',
      'monospace',
    ],
  );
}

/// Replicates `xterm` `TerminalPainter._measureCharSize()` so the outer viewport can snap
/// to an exact whole number of rows (preventing half-sliced top lines when stuck to bottom).
double measureTerminalCellHeight(BuildContext context, TerminalStyle style) {
  const sample = 'mmmmmmmmmm';
  final textStyle = style.toTextStyle();
  final scaler = MediaQuery.textScalerOf(context);
  final builder = ui.ParagraphBuilder(textStyle.getParagraphStyle())
    ..pushStyle(textStyle.getTextStyle(textScaler: scaler))
    ..addText(sample);
  final paragraph = builder.build()
    ..layout(const ui.ParagraphConstraints(width: double.infinity));
  final h = paragraph.height;
  paragraph.dispose();
  return h;
}

/// Parsed clipboard paste summary used to prevent accidental Enter execution.
class TerminalPastePlan {
  const TerminalPastePlan({
    required this.normalized,
    required this.trimmedEnd,
    required this.hadTrailingNewline,
    required this.hasInternalNewline,
    required this.lineCount,
  });

  final String normalized;
  final String trimmedEnd;
  final bool hadTrailingNewline;
  final bool hasInternalNewline;
  final int lineCount;

  bool get isOnlyBlankNewlines => trimmedEnd.isEmpty;
  bool get isMultiLine => hasInternalNewline;
}

/// Pure helpers for safe terminal copy & paste sanitization (v2.9.1).
class TerminalPasteSanitizer {
  /// Cleans terminal selection text copied from `xterm`:
  /// trims trailing spaces/tabs on each line and removes accidental trailing newlines
  /// caused by dragging slightly onto the next row's column 0.
  static String cleanSelection(String raw) {
    if (raw.isEmpty) return '';
    final normalized = raw
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\u2028', '\n')
        .replaceAll('\u2029', '\n');
    final cleanedLines = normalized
        .split('\n')
        .map((line) => line.replaceFirst(RegExp(r'[ \t]+$'), ''))
        .toList();
    while (cleanedLines.isNotEmpty && cleanedLines.last.isEmpty) {
      cleanedLines.removeLast();
    }
    return cleanedLines.join('\n');
  }

  /// Analyzes clipboard text before pasting into a live terminal.
  static TerminalPastePlan analyze(String raw) {
    final normalized = raw
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\u2028', '\n')
        .replaceAll('\u2029', '\n');
    final trimmedEnd = normalized.replaceFirst(RegExp(r'\n+$'), '');
    final hadTrailing = trimmedEnd.length < normalized.length;
    final hasInternal = trimmedEnd.contains('\n');
    final count = trimmedEnd.isEmpty ? 0 : trimmedEnd.split('\n').length;
    return TerminalPastePlan(
      normalized: normalized,
      trimmedEnd: trimmedEnd,
      hadTrailingNewline: hadTrailing,
      hasInternalNewline: hasInternal,
      lineCount: count,
    );
  }

  /// Formats analyzed text for direct terminal write using the session's protocol EOL
  /// (e.g. `\r` instead of Windows `\r\n`, preventing double-Enter on network switches).
  static String formatForDirectPaste(
    TerminalPastePlan plan, {
    required String eol,
    required bool stripTrailingEnter,
  }) {
    if (plan.trimmedEnd.isEmpty) return '';
    final body = plan.trimmedEnd.replaceAll('\n', eol);
    if (!stripTrailingEnter && plan.hadTrailingNewline) {
      return '$body$eol';
    }
    return body;
  }
}

/// Flutter 3.x multi-view compatible `TextInputClient` + keyboard wrapper for `xterm 4.0.0`.
///
/// `xterm 4.0.0`'s built-in `CustomTextEdit` omits `viewId` from `TextInputConfiguration`,
/// which causes Flutter desktop engines (Windows / macOS) to reject `TextInput.setClient`
/// with `view ID is null` — leaving only special `KeyEvent` keys (like Enter) working while
/// dropping all printable characters and IME input. Pair this with
/// `TerminalView(..., hardwareKeyboardOnly: true, readOnly: true)` so `CustomTextEdit` is
/// bypassed while rendering, scrolling, selection, and cursor focus continue to work.
class NpTerminalInput extends StatefulWidget {
  const NpTerminalInput({
    super.key,
    required this.terminal,
    required this.controller,
    required this.focusNode,
    required this.onScrollToBottom,
    required this.child,
    this.terminalViewKey,
    this.autofocus = false,
    this.isConnected = false,
    this.smartCtrlC = true,
    this.onSwitchTab,
    this.onCopySelection,
    this.onPasteRequest,
    this.onPasteText,
    this.onRightClick,
    this.onSelectionPointerUp,
    this.onZoomIn,
    this.onZoomOut,
    this.onZoomReset,
    this.onToggleZen,
  });

  final Terminal terminal;
  final TerminalController controller;
  final FocusNode focusNode;
  final VoidCallback onScrollToBottom;
  final Widget child;
  final GlobalKey<TerminalViewState>? terminalViewKey;
  final bool autofocus;
  final bool isConnected;
  final bool smartCtrlC;
  final ValueChanged<int>? onSwitchTab;
  final VoidCallback? onCopySelection;
  final Future<void> Function()? onPasteRequest;
  final Future<void> Function(String text)? onPasteText;
  final void Function(Offset globalPosition, {required bool shiftPressed})? onRightClick;
  final VoidCallback? onSelectionPointerUp;
  final VoidCallback? onZoomIn;
  final VoidCallback? onZoomOut;
  final VoidCallback? onZoomReset;
  final VoidCallback? onToggleZen;

  @override
  State<NpTerminalInput> createState() => NpTerminalInputState();
}

class NpTerminalInputState extends State<NpTerminalInput> with TextInputClient {
  TextInputConnection? _connection;
  int? _attachedViewId;
  String? _composingText;
  late TextEditingValue _currentState = _initState;

  bool get _deleteDetection => PlatformInfo.isAndroid;

  TextEditingValue get _initState => _deleteDetection
      ? const TextEditingValue(text: '  ', selection: TextSelection.collapsed(offset: 2))
      : const TextEditingValue(text: '', selection: TextSelection.collapsed(offset: 0));

  bool get hasInputConnection => _connection != null && _connection!.attached;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocusChange);
    if (widget.focusNode.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.focusNode.hasFocus) _openInputConnection();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final viewId = View.maybeOf(context)?.viewId;
    if (hasInputConnection && viewId != _attachedViewId) {
      _closeInputConnection();
      if (widget.focusNode.hasFocus) _openInputConnection();
    }
  }

  @override
  void didUpdateWidget(NpTerminalInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChange);
      widget.focusNode.addListener(_onFocusChange);
      _closeInputConnection();
      if (widget.focusNode.hasFocus) _openInputConnection();
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocusChange);
    _closeInputConnection();
    super.dispose();
  }

  void requestKeyboard() {
    if (widget.focusNode.hasFocus) {
      _openInputConnection();
    } else {
      widget.focusNode.requestFocus();
    }
  }

  void _onFocusChange() {
    if (widget.focusNode.hasFocus) {
      if (PlatformInfo.isDesktop) {
        widget.focusNode.consumeKeyboardToken();
        _openInputConnection();
      } else if (widget.focusNode.consumeKeyboardToken() || !hasInputConnection) {
        _openInputConnection();
      }
    } else {
      _closeInputConnection();
      if (_composingText != null && mounted) {
        setState(() => _composingText = null);
      }
    }
  }

  void _openInputConnection() {
    if (!mounted) return;
    final viewId = View.maybeOf(context)?.viewId;
    if (hasInputConnection) {
      _updateEditableRect();
      _connection!.show();
      return;
    }
    final config = TextInputConfiguration(
      viewId: viewId,
      inputType: TextInputType.text,
      inputAction: TextInputAction.done,
      keyboardAppearance: Brightness.dark,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
    );
    _attachedViewId = viewId;
    _currentState = _initState;
    _connection = TextInput.attach(this, config);
    _updateEditableRect();
    _connection!
      ..setEditingState(_initState)
      ..show();
  }

  void _closeInputConnection() {
    final conn = _connection;
    _connection = null;
    if (conn != null && conn.attached) {
      conn.close();
    }
  }

  void _updateEditableRect() {
    if (!hasInputConnection || !mounted) return;
    try {
      final viewState = widget.terminalViewKey?.currentState;
      final render = viewState?.renderTerminal;
      if (render != null && render.attached && render.hasSize) {
        final transform = render.getTransformTo(null);
        final caret = render.cursorOffset & render.cellSize;
        _connection!.setEditableSizeAndTransform(render.size, transform);
        _connection!.setCaretRect(caret);
        return;
      }
      final box = context.findRenderObject();
      if (box is RenderBox && box.attached && box.hasSize) {
        _connection!.setEditableSizeAndTransform(box.size, box.getTransformTo(null));
        _connection!.setCaretRect(const Rect.fromLTWH(0, 0, 8, 16));
      }
    } catch (_) {}
  }

  void _scheduleRectSync() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateEditableRect());
  }

  void _resetEditingState() {
    _currentState = _initState;
    if (hasInputConnection) {
      _connection!.setEditingState(_initState);
    }
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (!_currentState.composing.isCollapsed) {
      return KeyEventResult.skipRemainingHandlers;
    }
    if (event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final alt = HardwareKeyboard.instance.isAltPressed;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final meta = HardwareKeyboard.instance.isMetaPressed;
    final isApple = PlatformInfo.isMacOS || PlatformInfo.isIOS;

    // F11 toggles Zen Focus Fullscreen on desktop (KeyDown only to prevent repeat flicker).
    if (key == LogicalKeyboardKey.f11 && !ctrl && !alt && !meta && widget.onToggleZen != null) {
      if (event is KeyDownEvent) widget.onToggleZen!();
      return KeyEventResult.handled;
    }

    // Terminal font zoom shortcuts: Ctrl/Cmd + (= / + / - / 0).
    final zoomMod = isApple ? (meta && !ctrl && !alt) : (ctrl && !alt && !meta);
    if (zoomMod) {
      if ((key == LogicalKeyboardKey.equal ||
              key == LogicalKeyboardKey.add ||
              key == LogicalKeyboardKey.numpadAdd) &&
          widget.onZoomIn != null) {
        widget.onZoomIn!();
        return KeyEventResult.handled;
      }
      if ((key == LogicalKeyboardKey.minus || key == LogicalKeyboardKey.numpadSubtract) &&
          widget.onZoomOut != null) {
        widget.onZoomOut!();
        return KeyEventResult.handled;
      }
      if ((key == LogicalKeyboardKey.digit0 || key == LogicalKeyboardKey.numpad0) &&
          widget.onZoomReset != null) {
        widget.onZoomReset!();
        return KeyEventResult.handled;
      }
    }

    // Copy selection: Cmd+C (Apple), Ctrl+Shift+C / Ctrl+Insert (Windows/Linux),
    // and optional smart Ctrl+C when a text selection exists (plain Ctrl+C with no selection sends ^C).
    final hasSelection = widget.controller.selection != null;
    final isExplicitCopy = (isApple && meta && !ctrl && key == LogicalKeyboardKey.keyC) ||
        (!isApple && ctrl && shift && !alt && !meta && key == LogicalKeyboardKey.keyC) ||
        (!isApple && ctrl && !shift && !alt && !meta && key == LogicalKeyboardKey.insert);
    final isSmartCtrlC =
        widget.smartCtrlC && !isApple && ctrl && !shift && !alt && !meta && key == LogicalKeyboardKey.keyC && hasSelection;

    if (isExplicitCopy || isSmartCtrlC) {
      if (event is KeyDownEvent) {
        if (widget.onCopySelection != null) {
          widget.onCopySelection!();
        } else if (hasSelection) {
          final text = TerminalPasteSanitizer.cleanSelection(
            widget.terminal.buffer.getText(widget.controller.selection!),
          );
          if (text.isNotEmpty) unawaited(Clipboard.setData(ClipboardData(text: text)));
          widget.controller.clearSelection();
        }
      }
      return KeyEventResult.handled;
    }

    // Paste clipboard: Cmd+V (Apple), Ctrl+V / Ctrl+Shift+V / Shift+Insert (Windows/Linux).
    final isPaste = (isApple && meta && !ctrl && key == LogicalKeyboardKey.keyV) ||
        (!isApple && ctrl && !alt && !meta && key == LogicalKeyboardKey.keyV) ||
        (!isApple && shift && !ctrl && !alt && !meta && key == LogicalKeyboardKey.insert);
    if (isPaste) {
      if (event is KeyDownEvent) {
        if (widget.onPasteRequest != null) {
          unawaited(widget.onPasteRequest!());
        } else {
          unawaited(Clipboard.getData(Clipboard.kTextPlain).then((data) {
            final text = data?.text;
            if (text != null && text.isNotEmpty) {
              final plan = TerminalPasteSanitizer.analyze(text);
              if (!plan.isOnlyBlankNewlines) {
                final payload = TerminalPasteSanitizer.formatForDirectPaste(
                  plan,
                  eol: '\r',
                  stripTrailingEnter: true,
                );
                if (payload.isNotEmpty) {
                  widget.terminal.paste(payload);
                  widget.onScrollToBottom();
                  _scheduleRectSync();
                }
              }
            }
          }));
        }
      }
      return KeyEventResult.handled;
    }

    // Alt+1..9 (and Cmd+1..9 on Apple) switches terminal tabs when callback is wired.
    if (widget.onSwitchTab != null &&
        !ctrl &&
        !shift &&
        ((alt && !meta) || (isApple && meta && !alt))) {
      final tabIdx = _digitTabIndex(key);
      if (tabIdx != null) {
        widget.onSwitchTab!(tabIdx);
        return KeyEventResult.handled;
      }
    }

    // Let OS/app Meta shortcuts (Cmd+K/Q/W/H/M) and Alt+F4 propagate normally.
    if (meta || (alt && key == LogicalKeyboardKey.f4)) {
      return KeyEventResult.ignored;
    }

    // Map control & navigation keys directly to xterm's keyInput.
    final mapped = _mapSpecialKey(key);
    if (mapped != null) {
      final handled = widget.terminal.keyInput(mapped, ctrl: ctrl, alt: alt, shift: shift);
      if (handled) {
        widget.onScrollToBottom();
        _scheduleRectSync();
        return KeyEventResult.handled;
      }
      return KeyEventResult.skipRemainingHandlers;
    }

    // Ctrl + letter / control symbols (skip Ctrl+Alt for European AltGr layouts).
    if (ctrl && !alt) {
      final ctrlCode = _mapCtrlChar(key, shift: shift);
      if (ctrlCode != null) {
        // When idle, allow Ctrl+K to open the global command palette on Windows/Linux.
        if (ctrlCode == 0x0B && !widget.isConnected) {
          return KeyEventResult.ignored;
        }
        widget.terminal.textInput(String.fromCharCode(ctrlCode));
        widget.onScrollToBottom();
        _scheduleRectSync();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    // Alt + ASCII printable on non-Apple platforms (macOS Option emits symbols via TextInput).
    if (alt && !ctrl && !isApple) {
      final ch = event.character;
      if (ch != null && ch.length == 1 && ch.codeUnitAt(0) >= 0x20 && ch.codeUnitAt(0) <= 0x7E) {
        widget.terminal.textInput('\x1B$ch');
        widget.onScrollToBottom();
        _scheduleRectSync();
        return KeyEventResult.handled;
      }
    }

    // Safety fallback if the platform refused to attach a TextInputConnection.
    if (!hasInputConnection) {
      _openInputConnection();
      final ch = event.character;
      if (!ctrl && ch != null && ch.isNotEmpty) {
        widget.terminal.textInput(ch);
        widget.onScrollToBottom();
        _scheduleRectSync();
        return KeyEventResult.handled;
      }
    }

    // Do not swallow printable keys (so platform TextInput / IME receives them),
    // but skip parent Flutter focus handlers (so Space doesn't trigger Activate/Scroll).
    return KeyEventResult.skipRemainingHandlers;
  }

  static int? _digitTabIndex(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.digit1 || key == LogicalKeyboardKey.numpad1) return 0;
    if (key == LogicalKeyboardKey.digit2 || key == LogicalKeyboardKey.numpad2) return 1;
    if (key == LogicalKeyboardKey.digit3 || key == LogicalKeyboardKey.numpad3) return 2;
    if (key == LogicalKeyboardKey.digit4 || key == LogicalKeyboardKey.numpad4) return 3;
    if (key == LogicalKeyboardKey.digit5 || key == LogicalKeyboardKey.numpad5) return 4;
    if (key == LogicalKeyboardKey.digit6 || key == LogicalKeyboardKey.numpad6) return 5;
    if (key == LogicalKeyboardKey.digit7 || key == LogicalKeyboardKey.numpad7) return 6;
    if (key == LogicalKeyboardKey.digit8 || key == LogicalKeyboardKey.numpad8) return 7;
    if (key == LogicalKeyboardKey.digit9 || key == LogicalKeyboardKey.numpad9) return 8;
    return null;
  }

  static TerminalKey? _mapSpecialKey(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) return TerminalKey.enter;
    if (key == LogicalKeyboardKey.backspace) return TerminalKey.backspace;
    if (key == LogicalKeyboardKey.tab) return TerminalKey.tab;
    if (key == LogicalKeyboardKey.escape) return TerminalKey.escape;
    if (key == LogicalKeyboardKey.delete) return TerminalKey.delete;
    if (key == LogicalKeyboardKey.insert) return TerminalKey.insert;
    if (key == LogicalKeyboardKey.home) return TerminalKey.home;
    if (key == LogicalKeyboardKey.end) return TerminalKey.end;
    if (key == LogicalKeyboardKey.pageUp) return TerminalKey.pageUp;
    if (key == LogicalKeyboardKey.pageDown) return TerminalKey.pageDown;
    if (key == LogicalKeyboardKey.arrowUp) return TerminalKey.arrowUp;
    if (key == LogicalKeyboardKey.arrowDown) return TerminalKey.arrowDown;
    if (key == LogicalKeyboardKey.arrowLeft) return TerminalKey.arrowLeft;
    if (key == LogicalKeyboardKey.arrowRight) return TerminalKey.arrowRight;
    if (key == LogicalKeyboardKey.f1) return TerminalKey.f1;
    if (key == LogicalKeyboardKey.f2) return TerminalKey.f2;
    if (key == LogicalKeyboardKey.f3) return TerminalKey.f3;
    if (key == LogicalKeyboardKey.f4) return TerminalKey.f4;
    if (key == LogicalKeyboardKey.f5) return TerminalKey.f5;
    if (key == LogicalKeyboardKey.f6) return TerminalKey.f6;
    if (key == LogicalKeyboardKey.f7) return TerminalKey.f7;
    if (key == LogicalKeyboardKey.f8) return TerminalKey.f8;
    if (key == LogicalKeyboardKey.f9) return TerminalKey.f9;
    if (key == LogicalKeyboardKey.f10) return TerminalKey.f10;
    if (key == LogicalKeyboardKey.f11) return TerminalKey.f11;
    if (key == LogicalKeyboardKey.f12) return TerminalKey.f12;
    return null;
  }

  static int? _mapCtrlChar(LogicalKeyboardKey key, {required bool shift}) {
    final id = key.keyId;
    if (id >= LogicalKeyboardKey.keyA.keyId && id <= LogicalKeyboardKey.keyZ.keyId) {
      return (id - LogicalKeyboardKey.keyA.keyId) + 1;
    }
    if (key == LogicalKeyboardKey.bracketLeft) return 0x1B;
    if (key == LogicalKeyboardKey.backslash) return 0x1C;
    if (key == LogicalKeyboardKey.bracketRight) return 0x1D;
    if (key == LogicalKeyboardKey.space || (key == LogicalKeyboardKey.digit2 && shift)) return 0x00;
    if (key == LogicalKeyboardKey.digit6 && shift) return 0x1E;
    if (key == LogicalKeyboardKey.minus && shift) return 0x1F;
    return null;
  }

  // ==================== TextInputClient ====================

  @override
  TextEditingValue? get currentTextEditingValue => _currentState;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) {
    _currentState = value;
    if (!value.composing.isCollapsed) {
      final text = value.text;
      final start = value.composing.start.clamp(0, text.length);
      final end = value.composing.end.clamp(start, text.length);
      final next = text.substring(start, end);
      if (_composingText != next && mounted) {
        setState(() => _composingText = next);
      }
      return;
    }

    if (_composingText != null && mounted) {
      setState(() => _composingText = null);
    }

    final base = _initState.text;
    if (value.text.length < base.length) {
      final deletes = base.length - value.text.length;
      for (var i = 0; i < deletes; i++) {
        widget.terminal.keyInput(TerminalKey.backspace);
      }
      widget.onScrollToBottom();
      _scheduleRectSync();
    } else if (value.text.length > base.length) {
      final delta = value.text.startsWith(base)
          ? value.text.substring(base.length)
          : value.text.substring(base.length.clamp(0, value.text.length));
      if (delta.isNotEmpty) {
        final hasLineBreak = delta.contains('\n') ||
            delta.contains('\r') ||
            delta.contains('\u2028') ||
            delta.contains('\u2029');
        if (hasLineBreak) {
          // Route OS/IME clipboard injections (e.g. Win+V or IME clipboard paste) through safe paste handling
          // instead of blindly turning trailing newlines into Enter execution.
          if (widget.onPasteText != null) {
            unawaited(widget.onPasteText!(delta));
          } else {
            final plan = TerminalPasteSanitizer.analyze(delta);
            if (!plan.isOnlyBlankNewlines) {
              final payload = TerminalPasteSanitizer.formatForDirectPaste(
                plan,
                eol: '\r',
                stripTrailingEnter: true,
              );
              if (payload.isNotEmpty) {
                widget.terminal.textInput(payload);
                widget.onScrollToBottom();
                _scheduleRectSync();
              }
            }
          }
        } else {
          widget.terminal.textInput(delta);
          widget.onScrollToBottom();
          _scheduleRectSync();
        }
      }
    }

    if (value.text != base || value.selection != _initState.selection) {
      _resetEditingState();
    }
  }

  @override
  void performAction(TextInputAction action) {
    if (action == TextInputAction.done ||
        action == TextInputAction.newline ||
        action == TextInputAction.go ||
        action == TextInputAction.send) {
      widget.terminal.keyInput(TerminalKey.enter);
      widget.onScrollToBottom();
      _scheduleRectSync();
    }
    _resetEditingState();
  }

  @override
  void connectionClosed() {
    _connection = null;
    if (_composingText != null && mounted) {
      setState(() => _composingText = null);
    }
  }

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void insertTextPlaceholder(Size size) {}

  @override
  void removeTextPlaceholder() {}

  @override
  void showToolbar() {}

  @override
  Widget build(BuildContext context) {
    final isApple = PlatformInfo.isMacOS || PlatformInfo.isIOS;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        if ((e.buttons & kSecondaryMouseButton) != 0) {
          widget.onRightClick?.call(
            e.position,
            shiftPressed: HardwareKeyboard.instance.isShiftPressed,
          );
          return;
        }
        requestKeyboard();
      },
      onPointerUp: (_) {
        if (widget.controller.selection != null) {
          widget.onSelectionPointerUp?.call();
        }
      },
      onPointerSignal: (signal) {
        if (signal is PointerScrollEvent) {
          final zoomMod = isApple
              ? HardwareKeyboard.instance.isMetaPressed
              : HardwareKeyboard.instance.isControlPressed;
          if (zoomMod && signal.scrollDelta.dy != 0) {
            if (signal.scrollDelta.dy < 0) {
              widget.onZoomIn?.call();
            } else {
              widget.onZoomOut?.call();
            }
          }
        }
      },
      child: Focus(
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        onKeyEvent: _onKeyEvent,
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.child,
            if (_composingText != null && _composingText!.isNotEmpty)
              Positioned(
                left: 0,
                bottom: 0,
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xE61E293B),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: const Color(0xFF38BDF8)),
                    ),
                    child: Text(
                      _composingText!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFFF8FAFC),
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

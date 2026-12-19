import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart' as cs;

import '../models/terminal_models.dart';

/// Unified transport abstraction shared by SSH, Telnet, and Serial Console.
abstract class TerminalTransport {
  TerminalProtocol get protocol;
  TerminalCapabilities get capabilities;
  Stream<Uint8List> get output;
  Stream<String> get statusEvents;
  Future<void> get done;
  bool get isConnected;

  void write(Uint8List data);
  void resize(int cols, int rows) {}
  Future<void> sendBreak() async {}
  Future<void> setDtrRts({bool? dtr, bool? rts}) async {}
  Future<void> sendKeepAlive() async {}
  Future<void> close();
}

/// Stateful streaming decoder/encoder supporting UTF-8, GBK, and Latin-1 across chunk boundaries.
class TerminalStreamCodec {
  TerminalStreamCodec(this._charset) {
    _resetDecoder();
  }

  TerminalCharset _charset;
  final List<int> _gbkCarry = <int>[];
  late StringConversionSink _utf8Sink;
  late ByteConversionSink _utf8In;
  final StringBuffer _utf8Buf = StringBuffer();

  TerminalCharset get charset => _charset;

  set charset(TerminalCharset next) {
    if (_charset == next) return;
    _charset = next;
    _gbkCarry.clear();
    _resetDecoder();
  }

  void _resetDecoder() {
    _utf8Sink = StringConversionSink.fromStringSink(_utf8Buf);
    _utf8In = const Utf8Decoder(allowMalformed: true).startChunkedConversion(_utf8Sink);
  }

  String decode(Uint8List bytes) {
    if (bytes.isEmpty) return '';
    switch (_charset) {
      case TerminalCharset.latin1:
        return latin1.decode(bytes);
      case TerminalCharset.utf8:
        _utf8Buf.clear();
        // Flush-free chunked decode preserves trailing incomplete UTF-8 bytes automatically.
        _utf8In.add(bytes);
        return _utf8Buf.toString();
      case TerminalCharset.gbk:
        final merged = _gbkCarry.isEmpty ? bytes : Uint8List.fromList([..._gbkCarry, ...bytes]);
        _gbkCarry.clear();
        // Hold back a single trailing GBK lead byte (0x81..0xFE) for the next chunk.
        var usable = merged.length;
        var i = 0;
        while (i < merged.length) {
          final b = merged[i];
          if (b < 0x80) {
            i += 1;
          } else if (i + 1 < merged.length) {
            i += 2;
          } else {
            _gbkCarry.add(b);
            usable = i;
            break;
          }
        }
        if (usable == 0) return '';
        return const cs.GbkCodec(allowMalformed: true)
            .decode(Uint8List.sublistView(merged, 0, usable));
    }
  }

  Uint8List encode(String text) {
    if (text.isEmpty) return Uint8List(0);
    return switch (_charset) {
      TerminalCharset.utf8 => Uint8List.fromList(utf8.encode(text)),
      TerminalCharset.latin1 => Uint8List.fromList(text.codeUnits.map((c) => c & 0xFF).toList()),
      TerminalCharset.gbk => Uint8List.fromList(const cs.GbkCodec(allowMalformed: true).encode(text)),
    };
  }
}

class AnsiUtils {
  static final RegExp ansiRe = RegExp(
    r'\x1B\[[0-9;?]*[ -/]*[@-~]|\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)|\x1B[@-Z\\-_]',
  );

  static String stripAnsi(String input) => input.replaceAll(ansiRe, '');

  static String formatHexDump(Uint8List bytes) {
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join(' ');
  }
}

/// SecureCRT-style ANSI-safe keyword regex highlighter.
/// Only wraps uncolored plain-text runs outside existing ANSI CSI/OSC sequences and alt-screen mode.
class TerminalHighlighter {
  bool _inColor = false;
  bool _inAltScreen = false;
  List<(RegExp, String)> _compiled = const [];

  bool get inAltScreen => _inAltScreen;

  /// Updates ANSI color and alt-screen state without modifying [chunk].
  void observe(String chunk) {
    if (chunk.isEmpty) return;
    for (final m in AnsiUtils.ansiRe.allMatches(chunk)) {
      _trackSeq(m.group(0)!);
    }
  }

  void _trackSeq(String seq) {
    if (seq == '\x1B[?1049h' || seq == '\x1B[?47h') {
      _inAltScreen = true;
    } else if (seq == '\x1B[?1049l' || seq == '\x1B[?47l') {
      _inAltScreen = false;
    } else if (seq.startsWith('\x1B[') && seq.endsWith('m')) {
      final body = seq.substring(2, seq.length - 1);
      _inColor = body.isNotEmpty && body != '0';
    }
  }

  void setRules(List<HighlightRule> rules) {
    final next = <(RegExp, String)>[];
    for (final r in rules) {
      if (!r.enabled || r.pattern.trim().isEmpty) continue;
      try {
        next.add((RegExp(r.pattern, caseSensitive: false), r.ansiCode));
      } catch (_) {}
    }
    _compiled = next;
  }

  String apply(String chunk) {
    if (chunk.isEmpty) return chunk;
    if (_compiled.isEmpty) {
      observe(chunk);
      return chunk;
    }
    final out = StringBuffer();
    var cursor = 0;
    for (final m in AnsiUtils.ansiRe.allMatches(chunk)) {
      if (m.start > cursor) {
        final plain = chunk.substring(cursor, m.start);
        out.write((!_inAltScreen && !_inColor) ? _highlightPlain(plain) : plain);
      }
      final seq = m.group(0)!;
      _trackSeq(seq);
      out.write(seq);
      cursor = m.end;
    }
    if (cursor < chunk.length) {
      final tail = chunk.substring(cursor);
      out.write((!_inAltScreen && !_inColor) ? _highlightPlain(tail) : tail);
    }
    return out.toString();
  }

  String _highlightPlain(String text) {
    // Merge non-overlapping first-rule-wins spans.
    final hits = <(int start, int end, String code)>[];
    for (final (re, code) in _compiled) {
      for (final m in re.allMatches(text)) {
        if (m.start == m.end) continue;
        final overlaps = hits.any((h) => m.start < h.$2 && m.end > h.$1);
        if (!overlaps) hits.add((m.start, m.end, code));
      }
    }
    if (hits.isEmpty) return text;
    hits.sort((a, b) => a.$1.compareTo(b.$1));
    final buf = StringBuffer();
    var pos = 0;
    for (final h in hits) {
      if (h.$1 > pos) buf.write(text.substring(pos, h.$1));
      buf.write('\x1B[${h.$3}m${text.substring(h.$1, h.$2)}\x1B[0m');
      pos = h.$2;
    }
    if (pos < text.length) buf.write(text.substring(pos));
    return buf.toString();
  }
}

/// Prefixes non-empty incoming terminal lines with dim `[HH:mm:ss] ` timestamps.
/// Automatically skips stamping when [skip] is true (e.g. inside alt-screen TUIs).
class TerminalLineTimestamper {
  bool _atLineStart = true;

  void reset() => _atLineStart = true;

  String apply(String chunk, {bool skip = false, DateTime? now}) {
    if (chunk.isEmpty) return chunk;
    if (skip) {
      _atLineStart = chunk.endsWith('\n');
      return chunk;
    }
    final dt = now ?? DateTime.now();
    String p2(int n) => n.toString().padLeft(2, '0');
    final stamp = '\x1B[90m[${p2(dt.hour)}:${p2(dt.minute)}:${p2(dt.second)}]\x1B[0m ';
    final lines = chunk.split('\n');
    final out = StringBuffer();
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (_atLineStart && line.replaceAll('\r', '').isNotEmpty) {
        out.write(stamp);
        _atLineStart = false;
      }
      out.write(line);
      if (i < lines.length - 1) {
        out.write('\n');
        _atLineStart = true;
      }
    }
    return out.toString();
  }
}

/// Session log recorder with filename templates, ANSI stripping, and optional line timestamps.
class TerminalLogRecorder {
  TerminalLogRecorder._(this.filePath, this._sink, {required this.stripAnsi, required this.timestampLines});

  final String filePath;
  final IOSink _sink;
  final bool stripAnsi;
  final bool timestampLines;
  bool _atLineStart = true;
  bool _closed = false;

  static String expandTemplate(String template, {required String host, DateTime? now}) {
    final dt = now ?? DateTime.now();
    String p2(int n) => n.toString().padLeft(2, '0');
    final safeHost = host.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return template
        .replaceAll('%Y', '${dt.year}')
        .replaceAll('%M', p2(dt.month))
        .replaceAll('%D', p2(dt.day))
        .replaceAll('%h', p2(dt.hour))
        .replaceAll('%m', p2(dt.minute))
        .replaceAll('%s', p2(dt.second))
        .replaceAll('%H', safeHost.isEmpty ? 'session' : safeHost);
  }

  static Future<TerminalLogRecorder> open(
    String path, {
    bool stripAnsi = true,
    bool timestampLines = false,
  }) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    final sink = file.openWrite(mode: FileMode.append);
    return TerminalLogRecorder._(path, sink, stripAnsi: stripAnsi, timestampLines: timestampLines);
  }

  void write(String chunk) {
    if (_closed || chunk.isEmpty) return;
    final clean = stripAnsi ? AnsiUtils.stripAnsi(chunk).replaceAll('\r', '') : chunk;
    if (!timestampLines) {
      _sink.write(clean);
      return;
    }
    final now = DateTime.now();
    String p2(int n) => n.toString().padLeft(2, '0');
    final stamp = '[${now.year}-${p2(now.month)}-${p2(now.day)} ${p2(now.hour)}:${p2(now.minute)}:${p2(now.second)}] ';
    final lines = clean.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (_atLineStart && (line.isNotEmpty || i < lines.length - 1)) {
        _sink.write(stamp);
        _atLineStart = false;
      }
      _sink.write(line);
      if (i < lines.length - 1) {
        _sink.write('\n');
        _atLineStart = true;
      }
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _sink.flush();
    await _sink.close();
  }
}

/// Sends multi-line text with configurable per-line and per-char delays (for 9600-baud console / Telnet).
Future<void> sendSlowPaste({
  required String text,
  required String lineEnding, // 'cr' | 'lf' | 'crlf'
  required int lineDelayMs,
  int charDelayMs = 0,
  required void Function(String) writeText,
  required bool Function() isCancelled,
  void Function(int sentLines, int totalLines)? onProgress,
}) async {
  final eol = switch (lineEnding) {
    'lf' => '\n',
    'crlf' => '\r\n',
    _ => '\r',
  };
  final lines = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  for (var i = 0; i < lines.length; i++) {
    if (isCancelled()) return;
    final line = lines[i];
    if (charDelayMs > 0) {
      for (final rune in line.runes) {
        if (isCancelled()) return;
        writeText(String.fromCharCode(rune));
        await Future<void>.delayed(Duration(milliseconds: charDelayMs));
      }
    } else if (line.isNotEmpty) {
      writeText(line);
    }
    if (i < lines.length - 1) {
      writeText(eol);
      onProgress?.call(i + 1, lines.length);
      if (lineDelayMs > 0) {
        await Future<void>.delayed(Duration(milliseconds: lineDelayMs));
      }
    } else {
      onProgress?.call(lines.length, lines.length);
    }
  }
}

/// Executes a SecureCRT-style quick button command supporting `\r` (Enter), `\n`, and `\p` (1s pause).
Future<void> runQuickButtonCommand({
  required String template,
  required String lineEnding,
  required void Function(String) writeText,
  bool Function()? isCancelled,
  Duration pauseDuration = const Duration(seconds: 1),
}) async {
  final eol = switch (lineEnding) {
    'lf' => '\n',
    'crlf' => '\r\n',
    _ => '\r',
  };
  final buf = StringBuffer();
  var i = 0;
  while (i < template.length) {
    if (isCancelled != null && isCancelled()) return;
    if (template[i] == r'\' && i + 1 < template.length) {
      final nxt = template[i + 1];
      if (nxt == 'p') {
        if (buf.isNotEmpty) {
          writeText(buf.toString());
          buf.clear();
        }
        await Future<void>.delayed(pauseDuration);
        i += 2;
        continue;
      } else if (nxt == 'r' || nxt == 'n') {
        buf.write(eol);
        i += 2;
        continue;
      } else if (nxt == r'\') {
        buf.write(r'\');
        i += 2;
        continue;
      }
    }
    buf.write(template[i]);
    i++;
  }
  if (buf.isNotEmpty) writeText(buf.toString());
}

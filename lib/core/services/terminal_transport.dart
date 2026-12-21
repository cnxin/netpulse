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

/// Stateful streaming decoder/encoder supporting Auto (UTF-8/GBK), UTF-8, GBK, and Latin-1
/// across chunk boundaries (v2.9.0).
class TerminalStreamCodec {
  TerminalStreamCodec(this._charset) {
    _resetDecoder();
  }

  TerminalCharset _charset;
  final List<int> _gbkCarry = <int>[];
  final List<int> _autoCarry = <int>[];
  bool _autoDetectedGbk = false;
  late StringConversionSink _utf8Sink;
  late ByteConversionSink _utf8In;
  final StringBuffer _utf8Buf = StringBuffer();

  TerminalCharset get charset => _charset;
  bool get autoDetectedGbk => _autoDetectedGbk;

  set charset(TerminalCharset next) {
    if (_charset == next) return;
    _charset = next;
    _gbkCarry.clear();
    _autoCarry.clear();
    _autoDetectedGbk = false;
    _resetDecoder();
  }

  void _resetDecoder() {
    _utf8Sink = StringConversionSink.fromStringSink(_utf8Buf);
    _utf8In = const Utf8Decoder(allowMalformed: true).startChunkedConversion(_utf8Sink);
  }

  static bool _isValidGbkPair(int b1, int b2) =>
      b1 >= 0x81 && b1 <= 0xFE && b2 >= 0x40 && b2 <= 0xFE && b2 != 0x7F;

  /// Trailing incomplete UTF-8 sequence length (0..3) at the end of [data].
  static int _trailingIncompleteUtf8Len(Uint8List data) {
    final len = data.length;
    if (len == 0) return 0;
    // Check last 1..3 bytes for a valid UTF-8 lead byte missing continuation bytes.
    final maxBack = len < 3 ? len : 3;
    for (var back = 1; back <= maxBack; back++) {
      final idx = len - back;
      final b = data[idx];
      int expected = 0;
      if (b >= 0xC2 && b <= 0xDF) {
        expected = 2;
      } else if (b >= 0xE0 && b <= 0xEF) {
        expected = 3;
      } else if (b >= 0xF0 && b <= 0xF4) {
        expected = 4;
      } else {
        continue;
      }
      if (back < expected) {
        // Verify bytes after lead are valid continuation bytes (0x80..0xBF).
        var validCont = true;
        for (var j = idx + 1; j < len; j++) {
          if ((data[j] & 0xC0) != 0x80) {
            validCont = false;
            break;
          }
        }
        if (validCont) return back;
      }
    }
    return 0;
  }

  String _decodeAuto(Uint8List bytes) {
    final merged = _autoCarry.isEmpty ? bytes : Uint8List.fromList([..._autoCarry, ...bytes]);
    _autoCarry.clear();
    if (merged.isEmpty) return '';

    // 1. Fast path: pure ASCII
    var hasHigh = false;
    for (final b in merged) {
      if (b >= 0x80) {
        hasHigh = true;
        break;
      }
    }
    if (!hasHigh) {
      return String.fromCharCodes(merged);
    }

    String? tryWholeGbk() {
      var i = 0;
      var usable = merged.length;
      var hasGbkPair = false;
      while (i < merged.length) {
        final b = merged[i];
        if (b < 0x80) {
          i++;
        } else if (i + 1 < merged.length && _isValidGbkPair(b, merged[i + 1])) {
          hasGbkPair = true;
          i += 2;
        } else if (i == merged.length - 1 && b >= 0x81 && b <= 0xFE) {
          usable = i;
          break;
        } else {
          return null;
        }
      }
      if (!hasGbkPair) return null;
      try {
        final decoded = const cs.GbkCodec(allowMalformed: false)
            .decode(Uint8List.sublistView(merged, 0, usable));
        if (decoded.contains('\uFFFD')) return null;
        if (usable < merged.length) {
          _autoCarry.add(merged[usable]);
        }
        _autoDetectedGbk = true;
        return decoded;
      } catch (_) {
        return null;
      }
    }

    String? tryWholeUtf8() {
      final tailUtf8 = _trailingIncompleteUtf8Len(merged);
      final usableUtf8 = merged.length - tailUtf8;
      if (usableUtf8 > 0) {
        try {
          final decoded = utf8.decode(Uint8List.sublistView(merged, 0, usableUtf8), allowMalformed: false);
          if (tailUtf8 > 0) {
            _autoCarry.addAll(merged.sublist(usableUtf8));
          }
          return decoded;
        } catch (_) {
          return null;
        }
      } else if (tailUtf8 > 0) {
        _autoCarry.addAll(merged);
        return '';
      }
      return null;
    }

    // 2. Whole-chunk strict decode: prefer GBK once a GBK session is detected, otherwise UTF-8 first then GBK.
    if (_autoDetectedGbk) {
      final gbkWhole = tryWholeGbk();
      if (gbkWhole != null) return gbkWhole;
      final utfWhole = tryWholeUtf8();
      if (utfWhole != null) return utfWhole;
    } else {
      final utfWhole = tryWholeUtf8();
      if (utfWhole != null) return utfWhole;
      final gbkWhole = tryWholeGbk();
      if (gbkWhole != null) return gbkWhole;
    }

    // 3. Mixed fallback for legacy network gear (H3C / Huawei / Ruijie) with stray high bytes:
    //    - Valid 3/4-byte UTF-8 (CJK/symbols) -> UTF-8 (unless already in GBK mode)
    //    - Valid GBK double-byte pairs -> GBK (checked BEFORE 2-byte UTF-8 because GBK pairs often collide with 2-byte UTF-8)
    //    - Valid 2-byte UTF-8 -> UTF-8
    //    - Orphan Telnet/control high bytes (0x80..0x9F, 0xFF, stray invalid bytes) -> silently dropped
    //      instead of emitting U+FFFD replacement diamonds.
    final out = StringBuffer();
    var i = 0;
    while (i < merged.length) {
      final b = merged[i];
      if (b < 0x80) {
        out.writeCharCode(b);
        i++;
        continue;
      }
      // Prefer 3/4-byte UTF-8 when not already in GBK mode.
      if (!_autoDetectedGbk) {
        var utfLen = 0;
        if (b >= 0xE0 &&
            b <= 0xEF &&
            i + 2 < merged.length &&
            (merged[i + 1] & 0xC0) == 0x80 &&
            (merged[i + 2] & 0xC0) == 0x80) {
          utfLen = 3;
        } else if (b >= 0xF0 &&
            b <= 0xF4 &&
            i + 3 < merged.length &&
            (merged[i + 1] & 0xC0) == 0x80 &&
            (merged[i + 2] & 0xC0) == 0x80 &&
            (merged[i + 3] & 0xC0) == 0x80) {
          utfLen = 4;
        }
        if (utfLen > 0) {
          try {
            out.write(utf8.decode(Uint8List.sublistView(merged, i, i + utfLen), allowMalformed: false));
            i += utfLen;
            continue;
          } catch (_) {}
        }
      }

      // Check trailing lone GBK lead byte at end of chunk (hold for next chunk)
      if (i == merged.length - 1 && b >= 0x81 && b <= 0xFE) {
        _autoCarry.add(b);
        break;
      }

      // Check valid GBK double-byte pair (0x81..0xFE, 0x40..0xFE != 0x7F)
      // Exclude obvious repeated Telnet IAC option bytes (0xFA..0xFF followed by 0x00..0x3F)
      if (i + 1 < merged.length && _isValidGbkPair(b, merged[i + 1])) {
        try {
          final ch = const cs.GbkCodec(allowMalformed: false)
              .decode(Uint8List.sublistView(merged, i, i + 2));
          if (ch.isNotEmpty && !ch.contains('\uFFFD')) {
            _autoDetectedGbk = true;
            out.write(ch);
            i += 2;
            continue;
          }
        } catch (_) {}
      }

      // Fallback to 2-byte UTF-8 only if not valid GBK
      if (b >= 0xC2 && b <= 0xDF && i + 1 < merged.length && (merged[i + 1] & 0xC0) == 0x80) {
        try {
          out.write(utf8.decode(Uint8List.sublistView(merged, i, i + 2), allowMalformed: false));
          i += 2;
          continue;
        } catch (_) {}
      }

      // Drop orphan invalid high byte (e.g., reflected Telnet 0xFF/0xFB..0xFE or C1 control garbage)
      i++;
    }
    return out.toString();
  }

  String decode(Uint8List bytes) {
    if (bytes.isEmpty) return '';
    switch (_charset) {
      case TerminalCharset.auto:
        return _decodeAuto(bytes);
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
      TerminalCharset.auto => _autoDetectedGbk
          ? Uint8List.fromList(const cs.GbkCodec(allowMalformed: true).encode(text))
          : Uint8List.fromList(utf8.encode(text)),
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

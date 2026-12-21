import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart' as cs;

/// Decoded text payload together with its detected or applied character encoding.
class DecodedTextResult {
  const DecodedTextResult({
    required this.text,
    required this.charset,
    this.hadReplacement = false,
  });

  final String text;

  /// Canonical encoding key: `'utf-8'`, `'utf-8-bom'`, `'utf-16le'`, `'utf-16be'`,
  /// `'gbk'`, `'latin1'`, or a normalized IANA name.
  final String charset;
  final bool hadReplacement;

  String get displayLabel => switch (charset) {
        'utf-8' => 'UTF-8',
        'utf-8-bom' => 'UTF-8 BOM',
        'utf-16le' => 'UTF-16 LE',
        'utf-16be' => 'UTF-16 BE',
        'gbk' => 'GBK / GB18030',
        'latin1' => 'Latin-1',
        _ => charset.toUpperCase(),
      };

  bool get isNonUtf8 => charset != 'utf-8' && charset != 'utf-8-bom';
}

/// Unified, zero-mojibake text encoding detector & transcoder for NetPulse.
///
/// Handles UTF-8, UTF-8 with BOM, UTF-16 LE/BE, GBK / GB2312 / GB18030 / CP936,
/// Latin-1, and HTTP `Content-Type` / HTML `<meta charset>` declarations.
class TextEncodingUtils {
  static const cs.GbkCodec _gbkStrict = cs.GbkCodec(allowMalformed: false);
  static const cs.GbkCodec _gbkLenient = cs.GbkCodec(allowMalformed: true);
  static const cs.Utf16Decoder _utf16Decoder = cs.Utf16Decoder();
  static const cs.Utf16Encoder _utf16Encoder = cs.Utf16Encoder();

  static final RegExp _ctCharsetRe = RegExp(
    r'charset\s*=\s*"?([A-Za-z0-9._-]+)"?',
    caseSensitive: false,
  );
  static final RegExp _htmlMetaCharsetRe = RegExp(
    r'<meta[^>]+charset\s*=\s*["\x27]?\s*([A-Za-z0-9._-]+)',
    caseSensitive: false,
  );

  /// Returns `true` if [bytes] begins with a UTF-16 LE or UTF-16 BE BOM.
  static bool hasUtf16Bom(List<int> bytes) {
    if (bytes.length < 2) return false;
    final b0 = bytes[0];
    final b1 = bytes[1];
    if (b0 == 0xFE && b1 == 0xFF) return true;
    if (b0 == 0xFF && b1 == 0xFE) {
      // Distinguish UTF-16 LE from UTF-32 LE (`FF FE 00 00`).
      if (bytes.length >= 4 && bytes[2] == 0x00 && bytes[3] == 0x00) return false;
      return true;
    }
    return false;
  }

  /// Strips a single leading UTF-8 BOM (`\uFEFF`) if present.
  static String stripBom(String text) =>
      text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF ? text.substring(1) : text;

  /// Extracts a normalized charset name from an HTTP `Content-Type` header.
  static String? parseCharsetFromContentType(String? contentType) {
    if (contentType == null || contentType.isEmpty) return null;
    final m = _ctCharsetRe.firstMatch(contentType);
    if (m == null) return null;
    return _normalizeCharsetName(m.group(1)!);
  }

  /// Sniffs `<meta charset="...">` from the first 2 KiB of ASCII HTML bytes.
  static String? sniffHtmlMetaCharset(List<int> bytes) {
    if (bytes.isEmpty) return null;
    final limit = bytes.length < 2048 ? bytes.length : 2048;
    final buf = StringBuffer();
    for (var i = 0; i < limit; i++) {
      final b = bytes[i];
      buf.writeCharCode(b < 0x80 ? b : 0x20);
    }
    final m = _htmlMetaCharsetRe.firstMatch(buf.toString());
    if (m == null) return null;
    return _normalizeCharsetName(m.group(1)!);
  }

  static String _normalizeCharsetName(String raw) {
    final s = raw.trim().toLowerCase().replaceAll('_', '-');
    return switch (s) {
      'utf8' || 'utf-8' => 'utf-8',
      'utf8-bom' || 'utf-8-bom' => 'utf-8-bom',
      'gbk' || 'gb2312' || 'gb-2312' || 'gb18030' || 'gb-18030' || 'cp936' || 'ms936' || 'x-gbk' || 'windows-936' =>
        'gbk',
      'utf16le' || 'utf-16le' || 'ucs-2le' => 'utf-16le',
      'utf16be' || 'utf-16be' || 'ucs-2be' => 'utf-16be',
      'utf16' || 'utf-16' => 'utf-16',
      'latin1' || 'latin-1' || 'iso-8859-1' || 'iso8859-1' || 'ascii' || 'us-ascii' => 'latin1',
      _ => s,
    };
  }

  /// Decodes raw bytes into readable text with automatic UTF-8 / BOM / UTF-16 / GBK detection.
  ///
  /// - Pass [forcedCharset] (`'utf-8'`, `'gbk'`, `'utf-16le'`, `'utf-16be'`, `'latin1'`)
  ///   when the user explicitly overrides the charset (e.g. in Config Diff).
  /// - Pass [contentType] for HTTP responses to honor `charset=gbk` / HTML `<meta charset>`.
  static DecodedTextResult decodeBytes(
    List<int> raw, {
    String? contentType,
    String? forcedCharset,
  }) {
    if (raw.isEmpty) {
      return const DecodedTextResult(text: '', charset: 'utf-8');
    }

    // 1. User-forced explicit encoding override.
    if (forcedCharset != null && forcedCharset.trim().isNotEmpty && forcedCharset != 'auto') {
      final norm = _normalizeCharsetName(forcedCharset);
      return _decodeWithExplicit(raw, norm, allowSmartFallback: false);
    }

    // 2. Deterministic BOM detection (always strips BOM so JSON / Diff line 1 stays clean).
    if (raw.length >= 3 && raw[0] == 0xEF && raw[1] == 0xBB && raw[2] == 0xBF) {
      final slice = raw is Uint8List ? Uint8List.sublistView(raw, 3) : raw.sublist(3);
      final text = utf8.decode(slice, allowMalformed: true);
      return DecodedTextResult(
        text: text,
        charset: 'utf-8-bom',
        hadReplacement: text.contains('\uFFFD'),
      );
    }
    if (hasUtf16Bom(raw)) {
      final isBe = raw[0] == 0xFE && raw[1] == 0xFF;
      final text = isBe
          ? _utf16Decoder.decodeUtf16Be(raw, 0, raw.length, true)
          : _utf16Decoder.decodeUtf16Le(raw, 0, raw.length, true);
      return DecodedTextResult(
        text: text,
        charset: isBe ? 'utf-16be' : 'utf-16le',
        hadReplacement: text.contains('\uFFFD'),
      );
    }

    // 3. Fast path for pure ASCII.
    var hasHigh = false;
    var nulCount = 0;
    for (var i = 0; i < raw.length; i++) {
      final b = raw[i];
      if (b >= 0x80) hasHigh = true;
      if (b == 0x00) nulCount++;
    }
    if (!hasHigh && nulCount == 0) {
      return DecodedTextResult(text: String.fromCharCodes(raw), charset: 'utf-8');
    }

    // 4. BOM-less UTF-16 heuristic (many NULs aligned on alternating odd/even lanes).
    if (nulCount > 0 && raw.length >= 4 && raw.length.isEven) {
      final sampleLen = raw.length < 512 ? raw.length : 512;
      var evenNul = 0;
      var oddNul = 0;
      for (var i = 0; i < sampleLen; i += 2) {
        if (raw[i] == 0x00) evenNul++;
        if (raw[i + 1] == 0x00) oddNul++;
      }
      final pairs = sampleLen ~/ 2;
      if (oddNul > pairs * 0.4 && evenNul < pairs * 0.05) {
        final text = _utf16Decoder.decodeUtf16Le(raw, 0, raw.length, true);
        return DecodedTextResult(
          text: text,
          charset: 'utf-16le',
          hadReplacement: text.contains('\uFFFD'),
        );
      }
      if (evenNul > pairs * 0.4 && oddNul < pairs * 0.05) {
        final text = _utf16Decoder.decodeUtf16Be(raw, 0, raw.length, true);
        return DecodedTextResult(
          text: text,
          charset: 'utf-16be',
          hadReplacement: text.contains('\uFFFD'),
        );
      }
    }

    // 5. Explicit HTTP Content-Type or HTML <meta charset> hint.
    var declared = parseCharsetFromContentType(contentType);
    if (declared == null &&
        contentType != null &&
        (contentType.toLowerCase().contains('html') || contentType.toLowerCase().contains('xml'))) {
      declared = sniffHtmlMetaCharset(raw);
    }
    if (declared != null) {
      return _decodeWithExplicit(raw, declared, allowSmartFallback: true);
    }

    // 6. Strict UTF-8 (highest confidence when bytes satisfy multi-byte structure).
    try {
      final text = utf8.decode(raw, allowMalformed: false);
      return DecodedTextResult(text: text, charset: 'utf-8');
    } catch (_) {}

    // 7. Strict GBK / GB18030 (Windows / Huawei / H3C / Ruijie Chinese configs & logs).
    try {
      final text = _gbkStrict.decode(raw);
      if (!text.contains('\uFFFD')) {
        return DecodedTextResult(text: text, charset: 'gbk');
      }
    } catch (_) {}

    // 8. Partially corrupted / mixed payload fallback: pick whichever yields fewer bad chars.
    final utf8Text = utf8.decode(raw, allowMalformed: true);
    final gbkText = _gbkLenient.decode(raw);
    final utf8Bad = _badCharScore(utf8Text);
    final gbkBad = _badCharScore(gbkText);
    if (gbkBad < utf8Bad) {
      return DecodedTextResult(
        text: gbkText,
        charset: 'gbk',
        hadReplacement: gbkText.contains('\uFFFD'),
      );
    }
    return DecodedTextResult(
      text: utf8Text,
      charset: 'utf-8',
      hadReplacement: utf8Text.contains('\uFFFD'),
    );
  }

  static DecodedTextResult _decodeWithExplicit(
    List<int> raw,
    String norm, {
    required bool allowSmartFallback,
  }) {
    switch (norm) {
      case 'utf-8':
      case 'utf-8-bom':
        var slice = raw;
        var hasBom = false;
        if (raw.length >= 3 && raw[0] == 0xEF && raw[1] == 0xBB && raw[2] == 0xBF) {
          slice = raw is Uint8List ? Uint8List.sublistView(raw, 3) : raw.sublist(3);
          hasBom = true;
        }
        try {
          return DecodedTextResult(
            text: utf8.decode(slice, allowMalformed: false),
            charset: hasBom ? 'utf-8-bom' : 'utf-8',
          );
        } catch (_) {
          if (allowSmartFallback) {
            try {
              final gbkText = _gbkStrict.decode(slice);
              if (!gbkText.contains('\uFFFD')) {
                return DecodedTextResult(text: gbkText, charset: 'gbk');
              }
            } catch (_) {}
          }
          final text = utf8.decode(slice, allowMalformed: true);
          return DecodedTextResult(
            text: text,
            charset: hasBom ? 'utf-8-bom' : 'utf-8',
            hadReplacement: text.contains('\uFFFD'),
          );
        }
      case 'gbk':
        final text = _gbkLenient.decode(raw);
        return DecodedTextResult(
          text: text,
          charset: 'gbk',
          hadReplacement: text.contains('\uFFFD'),
        );
      case 'utf-16le':
        final text = _utf16Decoder.decodeUtf16Le(raw, 0, raw.length, true);
        return DecodedTextResult(
          text: text,
          charset: 'utf-16le',
          hadReplacement: text.contains('\uFFFD'),
        );
      case 'utf-16be':
        final text = _utf16Decoder.decodeUtf16Be(raw, 0, raw.length, true);
        return DecodedTextResult(
          text: text,
          charset: 'utf-16be',
          hadReplacement: text.contains('\uFFFD'),
        );
      case 'utf-16':
        final text = _utf16Decoder.convert(raw);
        return DecodedTextResult(
          text: text,
          charset: 'utf-16',
          hadReplacement: text.contains('\uFFFD'),
        );
      case 'latin1':
        // Many misconfigured servers send UTF-8 JSON/text while declaring iso-8859-1.
        if (allowSmartFallback) {
          var hasHigh = false;
          for (final b in raw) {
            if (b >= 0x80) {
              hasHigh = true;
              break;
            }
          }
          if (hasHigh) {
            try {
              final utf = utf8.decode(raw, allowMalformed: false);
              if (_containsCjk(utf)) {
                return DecodedTextResult(text: utf, charset: 'utf-8');
              }
            } catch (_) {}
          }
        }
        return DecodedTextResult(text: latin1.decode(raw), charset: 'latin1');
      default:
        final enc = cs.Charset.getByName(norm);
        if (enc != null) {
          try {
            final text = enc.decode(raw);
            return DecodedTextResult(
              text: text,
              charset: norm,
              hadReplacement: text.contains('\uFFFD'),
            );
          } catch (_) {}
        }
        return decodeBytes(raw);
    }
  }

  /// Encodes [text] into bytes matching [charset] (for saving edited remote/local files
  /// without silently corrupting GBK / UTF-16 originals).
  static Uint8List encodeText(String text, {String charset = 'utf-8'}) {
    final norm = _normalizeCharsetName(charset);
    return switch (norm) {
      'utf-8-bom' => Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(text)]),
      'gbk' => Uint8List.fromList(_gbkLenient.encode(text)),
      'utf-16le' => _utf16Encoder.encodeUtf16Le(text, true),
      'utf-16be' => _utf16Encoder.encodeUtf16Be(text, true),
      'latin1' => Uint8List.fromList(text.codeUnits.map((c) => c & 0xFF).toList()),
      _ => Uint8List.fromList(utf8.encode(text)),
    };
  }

  /// Decodes an HTTP response payload cleanly, avoiding Dart `package:http`'s Latin-1 default.
  static String decodeHttpBody(List<int> bytes, {String? contentType}) =>
      decodeBytes(bytes, contentType: contentType).text;

  /// Decodes raw network / subprocess bytes (SNMP, Syslog, WHOIS, Socket, SSH exec, Windows CLI).
  static String decodeNetworkText(List<int> bytes) => decodeBytes(bytes).text;

  /// Decodes `ProcessResult.stdout` / `stderr` whether returned as raw `List<int>` bytes or `String`.
  static String decodeProcessOutput(dynamic output) {
    if (output == null) return '';
    if (output is List<int>) return decodeBytes(output).text;
    return output.toString();
  }

  /// Splits a byte stream on `\n` (`0x0A`) and decodes each line with auto UTF-8/GBK detection.
  /// Safe for streaming Windows CP936/GBK subprocesses such as `tracert`.
  static Stream<String> decodeByteLines(Stream<List<int>> source) async* {
    final buf = <int>[];
    await for (final chunk in source) {
      var start = 0;
      for (var i = 0; i < chunk.length; i++) {
        if (chunk[i] == 0x0A) {
          buf.addAll(chunk.sublist(start, i));
          if (buf.isNotEmpty && buf.last == 0x0D) buf.removeLast();
          yield decodeBytes(buf).text;
          buf.clear();
          start = i + 1;
        }
      }
      if (start < chunk.length) {
        buf.addAll(chunk.sublist(start));
      }
    }
    if (buf.isNotEmpty) {
      if (buf.last == 0x0D) buf.removeLast();
      yield decodeBytes(buf).text;
    }
  }

  /// Strict-only decoder for SNMP OCTET STRING payloads: returns `null` if [bytes]
  /// is neither valid UTF-8 nor valid GBK (so binary values like MAC addresses stay hex).
  static String? tryDecodeStrictText(List<int> bytes) {
    if (bytes.isEmpty) return '';
    try {
      final s = utf8.decode(bytes, allowMalformed: false);
      if (_isPrintableText(s)) return s;
    } catch (_) {}
    try {
      final s = _gbkStrict.decode(bytes);
      if (!s.contains('\uFFFD') && _isPrintableText(s)) return s;
    } catch (_) {}
    return null;
  }

  static bool _isPrintableText(String s) {
    for (final cu in s.codeUnits) {
      if (cu < 0x20 && cu != 0x09 && cu != 0x0A && cu != 0x0D) return false;
      if (cu == 0x7F) return false;
    }
    return true;
  }

  static bool _containsCjk(String s) {
    for (final r in s.runes) {
      if ((r >= 0x4E00 && r <= 0x9FFF) ||
          (r >= 0x3400 && r <= 0x4DBF) ||
          (r >= 0x3000 && r <= 0x303F) ||
          (r >= 0xFF00 && r <= 0xFFEF)) {
        return true;
      }
    }
    return false;
  }

  static int _badCharScore(String s) {
    var score = 0;
    for (final cu in s.codeUnits) {
      if (cu == 0xFFFD) {
        score += 10;
      } else if ((cu < 0x20 && cu != 0x09 && cu != 0x0A && cu != 0x0D && cu != 0x1B) ||
          (cu >= 0x7F && cu <= 0x9F)) {
        score += 4;
      }
    }
    return score;
  }
}

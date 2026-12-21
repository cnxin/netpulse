import 'dart:convert';
import 'dart:typed_data';

import '../models/batch3_models.dart';
import 'text_encoding.dart';

/// Offline networking codec utilities:
/// - URL encode/decode + query parsing
/// - Punycode (RFC 3492) IDN domain encode/decode
/// - Base64 / Base64URL
/// - Local-only JWT decoding (no signature verification)
/// - Hex <-> bytes
class CodecUtils {
  // ==================== HEX ====================

  static String bytesToHex(Uint8List bytes) => bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
      .join(' ');

  static Uint8List? hexToBytes(String raw) {
    final clean = raw.replaceAll(RegExp(r'[\s,:_-]+'), '');
    if (clean.isEmpty) return Uint8List(0);
    if (clean.length.isOdd || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(clean)) {
      return null;
    }
    final out = Uint8List(clean.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  // ==================== BASE64 ====================

  static String base64EncodeUtf8(String input, {bool urlSafe = false}) {
    final bytes = utf8.encode(input);
    return urlSafe ? base64Url.encode(bytes) : base64.encode(bytes);
  }

  static ({String? text, String? error}) base64DecodeUtf8(String raw) {
    try {
      var s = raw.trim().replaceAll(RegExp(r'\s+'), '');
      if (s.isEmpty) return (text: '', error: null);
      s = s.replaceAll('-', '+').replaceAll('_', '/');
      final pad = (4 - s.length % 4) % 4;
      s += '=' * pad;
      final bytes = base64.decode(s);
      return (text: TextEncodingUtils.decodeBytes(bytes).text, error: null);
    } catch (e) {
      return (text: null, error: 'Base64 格式无效：$e');
    }
  }

  // ==================== JWT ====================

  static JwtDecoded decodeJwt(String raw) {
    final token = raw.trim().replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');
    final parts = token.split('.');
    if (parts.length < 2 || parts.length > 3) {
      return const JwtDecoded(
        headerJson: '',
        payloadJson: '',
        signature: '',
        error: 'JWT 应由 2 或 3 段以 "." 分隔的 Base64URL 组成',
      );
    }
    final h = base64DecodeUtf8(parts[0]);
    final p = base64DecodeUtf8(parts[1]);
    if (h.error != null || p.error != null) {
      return const JwtDecoded(
        headerJson: '',
        payloadJson: '',
        signature: '',
        error: 'Header 或 Payload Base64URL 解码失败',
      );
    }
    const encoder = JsonEncoder.withIndent('  ');
    String prettyHeader = h.text!;
    String prettyPayload = p.text!;
    DateTime? iat;
    DateTime? nbf;
    DateTime? exp;

    try {
      prettyHeader = encoder.convert(jsonDecode(h.text!));
    } catch (_) {}
    try {
      final obj = jsonDecode(p.text!);
      prettyPayload = encoder.convert(obj);
      if (obj is Map<String, dynamic>) {
        DateTime? readTs(String k) {
          final v = obj[k];
          if (v is num) return DateTime.fromMillisecondsSinceEpoch((v * 1000).round());
          return null;
        }
        iat = readTs('iat');
        nbf = readTs('nbf');
        exp = readTs('exp');
      }
    } catch (_) {}

    return JwtDecoded(
      headerJson: prettyHeader,
      payloadJson: prettyPayload,
      signature: parts.length == 3 ? parts[2] : '',
      issuedAt: iat,
      notBefore: nbf,
      expiresAt: exp,
    );
  }

  // ==================== PUNYCODE (RFC 3492) ====================

  static const int _base = 36;
  static const int _tMin = 1;
  static const int _tMax = 26;
  static const int _skew = 38;
  static const int _damp = 700;
  static const int _initialBias = 72;
  static const int _initialN = 128;

  static int _adapt(int delta, int numPoints, bool firstTime) {
    var d = firstTime ? delta ~/ _damp : delta >> 1;
    d += d ~/ numPoints;
    var k = 0;
    while (d > ((_base - _tMin) * _tMax) ~/ 2) {
      d ~/= _base - _tMin;
      k += _base;
    }
    return k + ((_base - _tMin + 1) * d) ~/ (d + _skew);
  }

  static int _digitToBasic(int digit) {
    return digit + 22 + 75 * (digit < 26 ? 1 : 0);
  }

  static int _basicToDigit(int cp) {
    if (cp >= 48 && cp <= 57) return cp - 22;
    if (cp >= 65 && cp <= 90) return cp - 65;
    if (cp >= 97 && cp <= 122) return cp - 97;
    return _base;
  }

  static String encodePunycodeLabel(String input) {
    final runes = input.runes.toList();
    final out = StringBuffer();
    var basic = 0;
    for (final r in runes) {
      if (r < 128) {
        out.writeCharCode(r);
        basic++;
      }
    }
    var h = basic;
    if (basic == runes.length) return input;
    if (basic > 0) out.write('-');

    var n = _initialN;
    var delta = 0;
    var bias = _initialBias;

    while (h < runes.length) {
      var m = 0x7FFFFFFF;
      for (final r in runes) {
        if (r >= n && r < m) m = r;
      }
      delta += (m - n) * (h + 1);
      n = m;
      for (final r in runes) {
        if (r < n) {
          delta++;
        } else if (r == n) {
          var q = delta;
          for (var k = _base;; k += _base) {
            final t = k <= bias ? _tMin : (k >= bias + _tMax ? _tMax : k - bias);
            if (q < t) break;
            out.writeCharCode(_digitToBasic(t + ((q - t) % (_base - t))));
            q = (q - t) ~/ (_base - t);
          }
          out.writeCharCode(_digitToBasic(q));
          bias = _adapt(delta, h + 1, h == basic);
          delta = 0;
          h++;
        }
      }
      delta++;
      n++;
    }
    return 'xn--${out.toString()}';
  }

  static String decodePunycodeLabel(String input) {
    final lower = input.toLowerCase();
    if (!lower.startsWith('xn--')) return input;
    final body = lower.substring(4);
    final out = <int>[];
    var basic = body.lastIndexOf('-');
    if (basic < 0) basic = 0;
    for (var j = 0; j < basic; j++) {
      final cu = body.codeUnitAt(j);
      if (cu >= 128) return input;
      out.add(cu);
    }
    var n = _initialN;
    var i = 0;
    var bias = _initialBias;
    var idx = basic > 0 ? basic + 1 : 0;

    while (idx < body.length) {
      final oldi = i;
      var w = 1;
      for (var k = _base;; k += _base) {
        if (idx >= body.length) return input;
        final digit = _basicToDigit(body.codeUnitAt(idx++));
        if (digit >= _base || digit > (0x7FFFFFFF - i) ~/ w) return input;
        i += digit * w;
        final t = k <= bias ? _tMin : (k >= bias + _tMax ? _tMax : k - bias);
        if (digit < t) break;
        if (w > 0x7FFFFFFF ~/ (_base - t)) return input;
        w *= _base - t;
      }
      final outLen = out.length + 1;
      bias = _adapt(i - oldi, outLen, oldi == 0);
      if (i ~/ outLen > 0x10FFFF - n) return input;
      n += i ~/ outLen;
      i %= outLen;
      out.insert(i++, n);
    }
    return String.fromCharCodes(out);
  }

  static String domainToAscii(String domain) {
    return domain
        .trim()
        .replaceAll('。', '.')
        .toLowerCase()
        .split('.')
        .map(encodePunycodeLabel)
        .join('.');
  }

  static String domainToUnicode(String domain) {
    return domain.trim().split('.').map(decodePunycodeLabel).join('.');
  }
}

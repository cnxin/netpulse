import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart' as pc;

enum AesMode {
  aes256Gcm('AES-256-GCM', 32, 12, '0102030405060708090a0b0c', false),
  aes128Gcm('AES-128-GCM', 16, 12, '0102030405060708090a0b0c', false),
  aes256Cbc('AES-256-CBC', 32, 16, '0102030405060708090a0b0c0d0e0f10', true);

  const AesMode(this.label, this.keyBytes, this.ivBytes, this.defaultIvHex, this.isCbc);
  final String label;
  final int keyBytes;
  final int ivBytes;
  final String defaultIvHex;
  final bool isCbc;
}

/// Offline encoding, hashing, symmetric encryption, timestamp, UUID, and radix utilities.
class CryptoCodecUtils {
  static final Random _secureRng = Random.secure();

  static const String _base62Alphabet =
      '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';

  static const List<int> supportedRadices = [2, 8, 10, 16, 36, 62];

  // ==================== HASH & HMAC ====================

  static Map<String, String> hashAll(
    String input, {
    String hmacKey = '',
    bool uppercase = false,
  }) {
    final data = utf8.encode(input);
    final isHmac = hmacKey.isNotEmpty;
    final keyBytes = isHmac ? utf8.encode(hmacKey) : const <int>[];
    final prefix = isHmac ? 'HMAC-' : '';

    String compute(Hash hash) {
      final digest = isHmac ? Hmac(hash, keyBytes).convert(data) : hash.convert(data);
      final hex = digest.toString();
      return uppercase ? hex.toUpperCase() : hex;
    }

    return {
      '${prefix}MD5': compute(md5),
      '${prefix}SHA-1': compute(sha1),
      '${prefix}SHA-224': compute(sha224),
      '${prefix}SHA-256': compute(sha256),
      '${prefix}SHA-384': compute(sha384),
      '${prefix}SHA-512': compute(sha512),
    };
  }

  // ==================== AES (GCM / CBC) ====================

  static Uint8List _deriveKey(String passphrase, int length) {
    final digest = sha256.convert(utf8.encode(passphrase)).bytes;
    return Uint8List.fromList(digest.sublist(0, length));
  }

  static Uint8List? _parseIv(String ivHex, int expectedLen) {
    final clean = ivHex.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
    if (clean.length != expectedLen * 2) return null;
    final out = Uint8List(expectedLen);
    for (var i = 0; i < expectedLen; i++) {
      out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static ({String? base64Cipher, String? error}) aesEncrypt({
    required String plaintext,
    required String passphrase,
    required String ivHex,
    required AesMode mode,
  }) {
    final iv = _parseIv(ivHex, mode.ivBytes);
    if (iv == null) {
      return (
        base64Cipher: null,
        error: '${mode.label} 需要 ${mode.ivBytes} 字节（${mode.ivBytes * 2} 位十六进制）IV',
      );
    }
    try {
      final key = _deriveKey(passphrase, mode.keyBytes);
      final input = Uint8List.fromList(utf8.encode(plaintext));
      final Uint8List out;
      if (mode.isCbc) {
        final cipher = pc.PaddedBlockCipherImpl(
          pc.PKCS7Padding(),
          pc.CBCBlockCipher(pc.AESEngine()),
        );
        cipher.init(
          true,
          pc.PaddedBlockCipherParameters(
            pc.ParametersWithIV<pc.KeyParameter>(pc.KeyParameter(key), iv),
            null,
          ),
        );
        out = cipher.process(input);
      } else {
        final cipher = pc.GCMBlockCipher(pc.AESEngine());
        cipher.init(
          true,
          pc.AEADParameters<pc.KeyParameter>(pc.KeyParameter(key), 128, iv, Uint8List(0)),
        );
        out = cipher.process(input);
      }
      return (base64Cipher: base64.encode(out), error: null);
    } catch (e) {
      return (base64Cipher: null, error: '加密失败：$e');
    }
  }

  static ({String? plaintext, String? error}) aesDecrypt({
    required String cipherBase64,
    required String passphrase,
    required String ivHex,
    required AesMode mode,
  }) {
    final iv = _parseIv(ivHex, mode.ivBytes);
    if (iv == null) {
      return (
        plaintext: null,
        error: '${mode.label} 需要 ${mode.ivBytes} 字节（${mode.ivBytes * 2} 位十六进制）IV',
      );
    }
    try {
      final cleanB64 = cipherBase64.trim().replaceAll(RegExp(r'\s+'), '');
      final input = base64.decode(cleanB64);
      final key = _deriveKey(passphrase, mode.keyBytes);
      final Uint8List out;
      if (mode.isCbc) {
        final cipher = pc.PaddedBlockCipherImpl(
          pc.PKCS7Padding(),
          pc.CBCBlockCipher(pc.AESEngine()),
        );
        cipher.init(
          false,
          pc.PaddedBlockCipherParameters(
            pc.ParametersWithIV<pc.KeyParameter>(pc.KeyParameter(key), iv),
            null,
          ),
        );
        out = cipher.process(input);
      } else {
        final cipher = pc.GCMBlockCipher(pc.AESEngine());
        cipher.init(
          false,
          pc.AEADParameters<pc.KeyParameter>(pc.KeyParameter(key), 128, iv, Uint8List(0)),
        );
        out = cipher.process(input);
      }
      return (plaintext: utf8.decode(out), error: null);
    } catch (_) {
      return (plaintext: null, error: '解密失败：请检查算法模式、口令、IV 或密文是否正确');
    }
  }

  static String randomHex(int byteLen) {
    final buf = StringBuffer();
    for (var i = 0; i < byteLen; i++) {
      buf.write(_secureRng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }

  // ==================== UUID & RANDOM ====================

  static String generateUuidV4({bool uppercase = false, bool noDash = false}) {
    final bytes = List<int>.generate(16, (_) => _secureRng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int start, int end) =>
        bytes.sublist(start, end).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    var out = noDash
        ? hex(0, 16)
        : '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
    if (uppercase) out = out.toUpperCase();
    return out;
  }

  static String generateRandomString({int length = 24, bool symbols = true}) {
    const base = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
    const extra = '!@#\$%^&*()-_=+[]{}';
    final chars = symbols ? '$base$extra' : base;
    return List.generate(length.clamp(4, 256), (_) => chars[_secureRng.nextInt(chars.length)])
        .join();
  }

  // ==================== TIMESTAMP ====================

  static DateTime? parseTimestamp(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    if (RegExp(r'^-?\d+$').hasMatch(s)) {
      final n = int.tryParse(s);
      if (n == null) return null;
      final digits = s.startsWith('-') ? s.length - 1 : s.length;
      try {
        if (digits <= 11) {
          return DateTime.fromMillisecondsSinceEpoch(n * 1000, isUtc: false);
        }
        return DateTime.fromMillisecondsSinceEpoch(n, isUtc: false);
      } catch (_) {
        return null;
      }
    }
    final normalized = s.replaceAll('/', '-');
    return DateTime.tryParse(normalized) ?? DateTime.tryParse(normalized.replaceFirst(' ', 'T'));
  }

  static String formatRelativeTime(DateTime target, {DateTime? now}) {
    final ref = now ?? DateTime.now();
    final diff = ref.difference(target);
    final past = !diff.isNegative;
    final abs = diff.abs();
    final suffix = past ? '前' : '后';
    if (abs.inSeconds < 5) return '刚刚';
    if (abs.inSeconds < 60) return '${abs.inSeconds} 秒$suffix';
    if (abs.inMinutes < 60) return '${abs.inMinutes} 分钟$suffix';
    if (abs.inHours < 24) return '${abs.inHours} 小时$suffix';
    if (abs.inDays < 30) return '${abs.inDays} 天$suffix';
    if (abs.inDays < 365) return '${abs.inDays ~/ 30} 个月$suffix';
    return '${abs.inDays ~/ 365} 年$suffix';
  }

  // ==================== UNICODE ====================

  static String unicodeEncode(String input) {
    final buf = StringBuffer();
    for (final cu in input.codeUnits) {
      if (cu > 0x7f) {
        buf.write('\\u${cu.toRadixString(16).padLeft(4, '0')}');
      } else {
        buf.writeCharCode(cu);
      }
    }
    return buf.toString();
  }

  static String unicodeDecode(String input) {
    final withBraces = input.replaceAllMapped(
      RegExp(r'\\u\{([0-9a-fA-F]{1,6})\}'),
      (m) {
        final cp = int.tryParse(m.group(1)!, radix: 16);
        if (cp == null || cp > 0x10FFFF) return m.group(0)!;
        return String.fromCharCode(cp);
      },
    );
    return withBraces.replaceAllMapped(
      RegExp(r'\\u([0-9a-fA-F]{4})'),
      (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
    );
  }

  // ==================== HTML ENTITIES ====================

  static const Map<String, String> _namedEntities = {
    'amp': '&',
    'lt': '<',
    'gt': '>',
    'quot': '"',
    'apos': "'",
    'nbsp': '\u00A0',
    'copy': '©',
    'reg': '®',
    'trade': '™',
    'mdash': '—',
    'ndash': '–',
    'hellip': '…',
    'laquo': '«',
    'raquo': '»',
  };

  static String htmlEscape(String input) => const HtmlEscape().convert(input);

  static String htmlUnescape(String input) {
    return input.replaceAllMapped(
      RegExp(r'&(#x[0-9a-fA-F]+|#\d+|[a-zA-Z]+);'),
      (m) {
        final body = m.group(1)!;
        if (body.startsWith('#x') || body.startsWith('#X')) {
          final cp = int.tryParse(body.substring(2), radix: 16);
          if (cp != null && cp >= 0 && cp <= 0x10FFFF) return String.fromCharCode(cp);
          return m.group(0)!;
        }
        if (body.startsWith('#')) {
          final cp = int.tryParse(body.substring(1));
          if (cp != null && cp >= 0 && cp <= 0x10FFFF) return String.fromCharCode(cp);
          return m.group(0)!;
        }
        return _namedEntities[body] ?? m.group(0)!;
      },
    );
  }

  // ==================== RADIX (2/8/10/16/36/62) ====================

  static BigInt? parseRadix(String raw, int base) {
    var s = raw.trim().replaceAll(RegExp(r'[\s_]+'), '');
    if (s.isEmpty) return null;
    var negative = false;
    if (s.startsWith('-')) {
      negative = true;
      s = s.substring(1);
    } else if (s.startsWith('+')) {
      s = s.substring(1);
    }
    if (base == 2 && (s.startsWith('0b') || s.startsWith('0B'))) s = s.substring(2);
    if (base == 8 && (s.startsWith('0o') || s.startsWith('0O'))) s = s.substring(2);
    if (base == 16 && (s.startsWith('0x') || s.startsWith('0X'))) s = s.substring(2);
    if (s.isEmpty) return null;

    if (base <= 36) {
      final parsed = BigInt.tryParse(s, radix: base);
      if (parsed == null) return null;
      return negative ? -parsed : parsed;
    }
    if (base == 62) {
      var acc = BigInt.zero;
      final b = BigInt.from(62);
      for (var i = 0; i < s.length; i++) {
        final idx = _base62Alphabet.indexOf(s[i]);
        if (idx < 0) return null;
        acc = acc * b + BigInt.from(idx);
      }
      return negative ? -acc : acc;
    }
    return null;
  }

  static String formatRadix(BigInt value, int base) {
    if (base <= 36) {
      return value.toRadixString(base).toUpperCase();
    }
    if (base == 62) {
      if (value == BigInt.zero) return '0';
      final neg = value.isNegative;
      var v = value.abs();
      final b = BigInt.from(62);
      final chars = <String>[];
      while (v > BigInt.zero) {
        final rem = (v % b).toInt();
        chars.add(_base62Alphabet[rem]);
        v = v ~/ b;
      }
      final body = chars.reversed.join();
      return neg ? '-$body' : body;
    }
    return value.toString();
  }

  static ({Map<int, String>? values, String? error}) convertRadixAll(String raw, int fromBase) {
    final parsed = parseRadix(raw, fromBase);
    if (parsed == null) {
      return (values: null, error: '不是有效的 $fromBase 进制整数');
    }
    return (
      values: {for (final b in supportedRadices) b: formatRadix(parsed, b)},
      error: null,
    );
  }
}

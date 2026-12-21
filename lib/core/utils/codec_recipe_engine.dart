import 'dart:convert';
import 'dart:io' show ZLibDecoder, gzip;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show immutable, kIsWeb;
import 'package:shared_preferences/shared_preferences.dart';

import 'codec_utils.dart';
import 'text_encoding.dart';

/// Pure-Dart CyberChef-lite composable codec recipe pipeline (v2.7.0).

@immutable
class RecipeOpMeta {
  const RecipeOpMeta({
    required this.id,
    required this.label,
    required this.category,
    this.hint = '',
  });

  final String id;
  final String label;
  final String category;
  final String hint;
}

const List<RecipeOpMeta> kRecipeOps = [
  RecipeOpMeta(id: 'b64_enc', label: 'Base64 编码', category: '编码', hint: 'UTF-8 文本 → Base64'),
  RecipeOpMeta(id: 'b64_dec', label: 'Base64 解码', category: '编码', hint: '支持标准与 Base64URL'),
  RecipeOpMeta(id: 'url_enc', label: 'URL 编码', category: '编码'),
  RecipeOpMeta(id: 'url_dec', label: 'URL 解码', category: '编码'),
  RecipeOpMeta(id: 'hex_enc', label: 'Hex 编码', category: '编码', hint: 'UTF-8 → 十六进制'),
  RecipeOpMeta(id: 'hex_dec', label: 'Hex 解码', category: '编码', hint: '忽略空格/冒号/逗号'),
  RecipeOpMeta(id: 'gzip_enc', label: 'Gzip 压缩 → Base64', category: '压缩'),
  RecipeOpMeta(id: 'gzip_dec', label: 'Base64 → Gzip 解压', category: '压缩', hint: '解压上限 4 MB'),
  RecipeOpMeta(id: 'json_pretty', label: 'JSON 格式化', category: '数据'),
  RecipeOpMeta(id: 'json_minify', label: 'JSON 压缩', category: '数据'),
  RecipeOpMeta(id: 'jwt_payload', label: 'JWT 提取 Payload', category: '数据', hint: '仅解码，不校验签名'),
  RecipeOpMeta(id: 'regex_extract', label: '正则提取匹配', category: '文本'),
  RecipeOpMeta(id: 'regex_replace', label: '正则替换', category: '文本'),
  RecipeOpMeta(id: 'hash', label: '哈希摘要', category: '摘要', hint: 'MD5 / SHA-1 / SHA-256 / SHA-512'),
  RecipeOpMeta(id: 'case_op', label: '大小写 / 去空白', category: '文本'),
  RecipeOpMeta(id: 'lines_op', label: '行去重 / 排序', category: '文本'),
  RecipeOpMeta(id: 'unicode_esc', label: 'Unicode 转义', category: '编码', hint: r'非 ASCII → \uXXXX'),
  RecipeOpMeta(id: 'unicode_unesc', label: 'Unicode 反转义', category: '编码', hint: r'\uXXXX → 字符'),
];

String recipeOpLabel(String op) {
  for (final m in kRecipeOps) {
    if (m.id == op) return m.label;
  }
  return op;
}

@immutable
class RecipeStep {
  const RecipeStep({
    required this.id,
    required this.op,
    this.enabled = true,
    this.params = const {},
  });

  final String id;
  final String op;
  final bool enabled;
  final Map<String, String> params;

  RecipeStep copyWith({
    String? id,
    String? op,
    bool? enabled,
    Map<String, String>? params,
  }) =>
      RecipeStep(
        id: id ?? this.id,
        op: op ?? this.op,
        enabled: enabled ?? this.enabled,
        params: params ?? this.params,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'op': op,
        'enabled': enabled,
        if (params.isNotEmpty) 'params': params,
      };

  factory RecipeStep.fromJson(Map<String, dynamic> m) {
    final rawParams = m['params'];
    final params = rawParams is Map
        ? rawParams.map((k, v) => MapEntry(k.toString(), v.toString()))
        : const <String, String>{};
    return RecipeStep(
      id: m['id']?.toString() ?? 's_${DateTime.now().microsecondsSinceEpoch}',
      op: m['op']?.toString() ?? 'b64_dec',
      enabled: m['enabled'] != false,
      params: params,
    );
  }
}

@immutable
class SavedRecipe {
  const SavedRecipe({
    required this.id,
    required this.name,
    required this.steps,
  });

  final String id;
  final String name;
  final List<RecipeStep> steps;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'steps': steps.map((s) => s.toJson()).toList(),
      };

  factory SavedRecipe.fromJson(Map<String, dynamic> m) {
    final rawSteps = m['steps'];
    final steps = rawSteps is List
        ? rawSteps.whereType<Map<String, dynamic>>().map(RecipeStep.fromJson).toList()
        : const <RecipeStep>[];
    return SavedRecipe(
      id: m['id']?.toString() ?? 'r_${DateTime.now().microsecondsSinceEpoch}',
      name: m['name']?.toString() ?? '未命名配方',
      steps: steps,
    );
  }
}

@immutable
class RecipeStepTrace {
  const RecipeStepTrace({
    required this.stepId,
    required this.opLabel,
    required this.enabled,
    required this.output,
    required this.byteLength,
    this.error,
  });

  final String stepId;
  final String opLabel;
  final bool enabled;
  final String output;
  final int byteLength;
  final String? error;
}

@immutable
class RecipeRunResult {
  const RecipeRunResult({
    required this.output,
    required this.traces,
    this.error,
    this.failedIndex,
  });

  final String output;
  final List<RecipeStepTrace> traces;
  final String? error;
  final int? failedIndex;

  bool get ok => error == null;
}

class _BoundedByteSink extends ByteConversionSinkBase {
  _BoundedByteSink(this.maxBytes);
  final int maxBytes;
  final BytesBuilder _builder = BytesBuilder(copy: false);
  int _total = 0;

  @override
  void add(List<int> chunk) {
    _total += chunk.length;
    if (_total > maxBytes) {
      throw FormatException('Gzip 解压结果超过 ${(maxBytes / (1024 * 1024)).round()} MB 安全上限');
    }
    _builder.add(chunk);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _builder.takeBytes();
}

class CodecRecipeEngine {
  static const int maxDecompressedBytes = 4 * 1024 * 1024; // 4 MB zip-bomb guard

  static const List<SavedRecipe> presets = [
    SavedRecipe(
      id: 'preset_url_b64_json',
      name: 'URL → Base64 解码 → JSON',
      steps: [
        RecipeStep(id: 'p1', op: 'url_dec'),
        RecipeStep(id: 'p2', op: 'b64_dec'),
        RecipeStep(id: 'p3', op: 'json_pretty'),
      ],
    ),
    SavedRecipe(
      id: 'preset_gzip_json',
      name: 'Gzip+Base64 解压 → JSON',
      steps: [
        RecipeStep(id: 'g1', op: 'gzip_dec'),
        RecipeStep(id: 'g2', op: 'json_pretty'),
      ],
    ),
    SavedRecipe(
      id: 'preset_extract_ipv4',
      name: '提取去重 IPv4',
      steps: [
        RecipeStep(
          id: 'i1',
          op: 'regex_extract',
          params: {
            'pattern': r'\b(?:(?:25[0-5]|2[0-4]\d|[01]?\d\d?)\.){3}(?:25[0-5]|2[0-4]\d|[01]?\d\d?)\b',
          },
        ),
        RecipeStep(id: 'i2', op: 'lines_op', params: {'mode': 'unique'}),
      ],
    ),
    SavedRecipe(
      id: 'preset_jwt',
      name: 'JWT Payload 解码',
      steps: [
        RecipeStep(id: 'j1', op: 'jwt_payload'),
      ],
    ),
    SavedRecipe(
      id: 'preset_json_b64url',
      name: 'JSON 压缩 → Base64URL',
      steps: [
        RecipeStep(id: 'c1', op: 'json_minify'),
        RecipeStep(id: 'c2', op: 'b64_enc', params: {'urlSafe': '1'}),
      ],
    ),
  ];

  static Map<String, String> defaultParamsFor(String op) => switch (op) {
        'b64_enc' => const {'urlSafe': '0'},
        'hex_enc' => const {'sep': ' '},
        'regex_extract' => const {'pattern': r'\d+'},
        'regex_replace' => const {'pattern': r'\s+', 'replacement': ' '},
        'hash' => const {'algo': 'SHA-256'},
        'case_op' => const {'mode': 'trim'},
        'lines_op' => const {'mode': 'sort_unique'},
        _ => const {},
      };

  static RecipeRunResult run(String input, List<RecipeStep> steps) {
    var current = input;
    final traces = <RecipeStepTrace>[];
    for (var i = 0; i < steps.length; i++) {
      final step = steps[i];
      final label = recipeOpLabel(step.op);
      if (!step.enabled) {
        traces.add(RecipeStepTrace(
          stepId: step.id,
          opLabel: label,
          enabled: false,
          output: current,
          byteLength: utf8.encode(current).length,
        ));
        continue;
      }
      try {
        current = _applyStep(current, step);
        traces.add(RecipeStepTrace(
          stepId: step.id,
          opLabel: label,
          enabled: true,
          output: current,
          byteLength: utf8.encode(current).length,
        ));
      } catch (e) {
        final msg = '$e'.replaceFirst(RegExp(r'^(FormatException|ArgumentError|StateError):\s*'), '');
        traces.add(RecipeStepTrace(
          stepId: step.id,
          opLabel: label,
          enabled: true,
          output: current,
          byteLength: utf8.encode(current).length,
          error: msg,
        ));
        return RecipeRunResult(
          output: current,
          traces: traces,
          error: '第 ${i + 1} 步（$label）失败：$msg',
          failedIndex: i,
        );
      }
    }
    return RecipeRunResult(output: current, traces: traces);
  }

  static String _applyStep(String input, RecipeStep step) {
    switch (step.op) {
      case 'b64_enc':
        return CodecUtils.base64EncodeUtf8(input, urlSafe: step.params['urlSafe'] == '1');
      case 'b64_dec':
        final r = CodecUtils.base64DecodeUtf8(input);
        if (r.error != null) throw FormatException(r.error!);
        return r.text!;
      case 'url_enc':
        return Uri.encodeComponent(input);
      case 'url_dec':
        return Uri.decodeComponent(input);
      case 'hex_enc':
        final sep = switch (step.params['sep']) {
          'none' => '',
          ':' => ':',
          _ => ' ',
        };
        final bytes = utf8.encode(input);
        return bytes.map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join(sep);
      case 'hex_dec':
        final bytes = CodecUtils.hexToBytes(input);
        if (bytes == null) throw const FormatException('Hex 长度必须为偶数且仅含 0-9 / A-F');
        return TextEncodingUtils.decodeBytes(bytes).text;
      case 'gzip_enc':
        if (kIsWeb) throw const FormatException('Web 端请在 NetPulse Web 中使用异步 Gzip');
        final compressed = gzip.encode(utf8.encode(input));
        return base64.encode(compressed);
      case 'gzip_dec':
        if (kIsWeb) throw const FormatException('Web 端请在 NetPulse Web 中使用异步 Gzip');
        var clean = input.trim().replaceAll(RegExp(r'\s+'), '').replaceAll('-', '+').replaceAll('_', '/');
        if (clean.isEmpty) return '';
        clean += '=' * ((4 - clean.length % 4) % 4);
        final raw = base64.decode(clean);
        final sink = _BoundedByteSink(maxDecompressedBytes);
        final decoder = ZLibDecoder().startChunkedConversion(sink);
        decoder.add(raw);
        decoder.close();
        return TextEncodingUtils.decodeBytes(sink.takeBytes()).text;
      case 'json_pretty':
        final decoded = jsonDecode(input);
        return const JsonEncoder.withIndent('  ').convert(decoded);
      case 'json_minify':
        final decoded = jsonDecode(input);
        return jsonEncode(decoded);
      case 'jwt_payload':
        final jwt = CodecUtils.decodeJwt(input);
        if (jwt.error != null) throw FormatException(jwt.error!);
        return jwt.payloadJson;
      case 'regex_extract':
        final pat = step.params['pattern'] ?? '';
        if (pat.isEmpty) throw const FormatException('正则表达式不能为空');
        final re = RegExp(pat, multiLine: true);
        final matches = re.allMatches(input).map((m) => m.group(0) ?? '').where((s) => s.isNotEmpty).toList();
        return matches.join('\n');
      case 'regex_replace':
        final pat = step.params['pattern'] ?? '';
        if (pat.isEmpty) throw const FormatException('正则表达式不能为空');
        final repl = step.params['replacement'] ?? '';
        return input.replaceAll(RegExp(pat, multiLine: true), repl);
      case 'hash':
        final algo = (step.params['algo'] ?? 'SHA-256').toUpperCase();
        final data = utf8.encode(input);
        return switch (algo) {
          'MD5' => md5.convert(data).toString(),
          'SHA-1' => sha1.convert(data).toString(),
          'SHA-512' => sha512.convert(data).toString(),
          _ => sha256.convert(data).toString(),
        };
      case 'case_op':
        return switch (step.params['mode']) {
          'upper' => input.toUpperCase(),
          'lower' => input.toLowerCase(),
          'reverse' => String.fromCharCodes(input.runes.toList().reversed),
          _ => input.trim(),
        };
      case 'lines_op':
        final lines = input.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
        return switch (step.params['mode']) {
          'unique' => _uniqueLines(lines).join('\n'),
          'sort' => (List<String>.from(lines)..sort()).join('\n'),
          'drop_empty' => lines.where((l) => l.trim().isNotEmpty).join('\n'),
          'count' => '${lines.where((l) => l.trim().isNotEmpty).length}',
          _ => (_uniqueLines(lines)..sort()).join('\n'),
        };
      case 'unicode_esc':
        final buf = StringBuffer();
        for (final unit in input.codeUnits) {
          if (unit >= 0x20 && unit <= 0x7E) {
            buf.writeCharCode(unit);
          } else {
            buf.write('\\u${unit.toRadixString(16).padLeft(4, '0')}');
          }
        }
        return buf.toString();
      case 'unicode_unesc':
        return input.replaceAllMapped(
          RegExp(r'\\u([0-9a-fA-F]{4})'),
          (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
        );
      default:
        throw FormatException('未知算子：${step.op}');
    }
  }

  static List<String> _uniqueLines(List<String> lines) {
    final seen = <String>{};
    final out = <String>[];
    for (final l in lines) {
      if (l.trim().isEmpty) continue;
      if (seen.add(l)) out.add(l);
    }
    return out;
  }
}

class CodecRecipeStore {
  static const String _key = 'np_codec_recipes_v1';

  static Future<List<SavedRecipe>> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded.whereType<Map<String, dynamic>>().map(SavedRecipe.fromJson).toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<void> save(List<SavedRecipe> recipes) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(recipes.take(50).map((r) => r.toJson()).toList()));
  }
}

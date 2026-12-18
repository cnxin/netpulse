import 'dart:convert';
import 'dart:math' as math;

import '../models/neteng_models.dart';

/// Pure-offline network-engineering & ops helpers (zero third-party dependencies):
/// Config Diff, Cron 5-field parser, JSON/YAML/TOML converter, Optical dBm/mW & budget.
class NetengUtils {
  // ==================== 1. CONFIG DIFF (LCS) ====================

  static ({List<DiffLine> lines, int added, int removed, int unchanged}) diffConfigs(
    String before,
    String after, {
    bool ignoreBlank = false,
    bool ignoreComments = false,
    bool trimTrailing = true,
  }) {
    List<({int no, String raw, String key})> prep(String src) {
      final rawLines = src.replaceAll('\r\n', '\n').split('\n');
      final out = <({int no, String raw, String key})>[];
      for (var i = 0; i < rawLines.length; i++) {
        final raw = rawLines[i];
        final trimmed = raw.trim();
        if (ignoreBlank && trimmed.isEmpty) continue;
        if (ignoreComments &&
            (trimmed.startsWith('!') ||
                trimmed.startsWith('#') ||
                trimmed.startsWith('//') ||
                trimmed.startsWith('--'))) {
          continue;
        }
        final key = trimTrailing ? raw.trimRight() : raw;
        out.add((no: i + 1, raw: raw, key: key));
      }
      return out;
    }

    final a = prep(before);
    final b = prep(after);
    final m = a.length;
    final n = b.length;

    // Trim common prefix and suffix to keep DP matrix tiny on large configs.
    var p = 0;
    while (p < m && p < n && a[p].key == b[p].key) {
      p++;
    }
    var s = 0;
    while (s < (m - p) && s < (n - p) && a[m - 1 - s].key == b[n - 1 - s].key) {
      s++;
    }

    final out = <DiffLine>[];
    for (var i = 0; i < p; i++) {
      out.add(DiffLine(
          kind: DiffKind.equal, text: a[i].raw, leftLine: a[i].no, rightLine: b[i].no));
    }

    final am = m - p - s;
    final bn = n - p - s;
    if (am * bn <= 1500000) {
      final dp = List.generate(am + 1, (_) => List<int>.filled(bn + 1, 0));
      for (var i = am - 1; i >= 0; i--) {
        for (var j = bn - 1; j >= 0; j--) {
          if (a[p + i].key == b[p + j].key) {
            dp[i][j] = dp[i + 1][j + 1] + 1;
          } else {
            dp[i][j] = math.max(dp[i + 1][j], dp[i][j + 1]);
          }
        }
      }
      var i = 0;
      var j = 0;
      while (i < am && j < bn) {
        if (a[p + i].key == b[p + j].key) {
          out.add(DiffLine(
            kind: DiffKind.equal,
            text: a[p + i].raw,
            leftLine: a[p + i].no,
            rightLine: b[p + j].no,
          ));
          i++;
          j++;
        } else if (dp[i + 1][j] >= dp[i][j + 1]) {
          out.add(DiffLine(
              kind: DiffKind.removed, text: a[p + i].raw, leftLine: a[p + i].no));
          i++;
        } else {
          out.add(DiffLine(
              kind: DiffKind.added, text: b[p + j].raw, rightLine: b[p + j].no));
          j++;
        }
      }
      while (i < am) {
        out.add(DiffLine(
            kind: DiffKind.removed, text: a[p + i].raw, leftLine: a[p + i].no));
        i++;
      }
      while (j < bn) {
        out.add(DiffLine(
            kind: DiffKind.added, text: b[p + j].raw, rightLine: b[p + j].no));
        j++;
      }
    } else {
      // Fallback for huge differing blocks: emit removed then added.
      for (var i = 0; i < am; i++) {
        out.add(DiffLine(
            kind: DiffKind.removed, text: a[p + i].raw, leftLine: a[p + i].no));
      }
      for (var j = 0; j < bn; j++) {
        out.add(DiffLine(
            kind: DiffKind.added, text: b[p + j].raw, rightLine: b[p + j].no));
      }
    }

    for (var i = 0; i < s; i++) {
      final la = a[m - s + i];
      final rb = b[n - s + i];
      out.add(DiffLine(
          kind: DiffKind.equal, text: la.raw, leftLine: la.no, rightLine: rb.no));
    }

    var added = 0;
    var removed = 0;
    var unchanged = 0;
    for (final l in out) {
      switch (l.kind) {
        case DiffKind.added:
          added++;
        case DiffKind.removed:
          removed++;
        case DiffKind.equal:
          unchanged++;
      }
    }
    return (lines: out, added: added, removed: removed, unchanged: unchanged);
  }

  static String formatUnifiedDiff(List<DiffLine> lines) {
    final buf = StringBuffer('--- before\n+++ after\n');
    for (final l in lines) {
      final prefix = switch (l.kind) {
        DiffKind.added => '+',
        DiffKind.removed => '-',
        DiffKind.equal => ' ',
      };
      buf.writeln('$prefix${l.text}');
    }
    return buf.toString();
  }

  // ==================== 2. CRON PARSER (5-FIELD) ====================

  static const Map<String, int> _monthNames = {
    'JAN': 1, 'FEB': 2, 'MAR': 3, 'APR': 4, 'MAY': 5, 'JUN': 6,
    'JUL': 7, 'AUG': 8, 'SEP': 9, 'OCT': 10, 'NOV': 11, 'DEC': 12,
  };
  static const Map<String, int> _dowNames = {
    'SUN': 0, 'MON': 1, 'TUE': 2, 'WED': 3, 'THU': 4, 'FRI': 5, 'SAT': 6,
  };

  static Set<int> _parseCronField(
    String raw,
    int min,
    int max, {
    Map<String, int>? names,
    bool allowSevenAsZero = false,
  }) {
    final result = <int>{};
    for (final part in raw.trim().toUpperCase().split(',')) {
      if (part.isEmpty) throw FormatException('空字段项：$raw');
      final stepSplit = part.split('/');
      if (stepSplit.length > 2) throw FormatException('步长格式错误：$part');
      final step = stepSplit.length == 2 ? int.tryParse(stepSplit[1]) : 1;
      if (step == null || step <= 0) throw FormatException('无效步长：$part');
      final rangePart = stepSplit[0];
      int start;
      int end;
      if (rangePart == '*') {
        start = min;
        end = max;
      } else if (rangePart.contains('-')) {
        final ab = rangePart.split('-');
        if (ab.length != 2) throw FormatException('范围格式错误：$part');
        start = _parseCronToken(ab[0], names);
        end = _parseCronToken(ab[1], names);
        if (allowSevenAsZero && end == 7 && start <= 6) end = 7;
      } else {
        start = _parseCronToken(rangePart, names);
        end = stepSplit.length == 2 ? max : start;
      }
      final hiLimit = allowSevenAsZero ? 7 : max;
      if (start < min || end > hiLimit || start > end) {
        throw FormatException('取值越界（$min–$max）：$part');
      }
      for (var v = start; v <= end; v += step) {
        result.add(allowSevenAsZero && v == 7 ? 0 : v);
      }
    }
    return result;
  }

  static int _parseCronToken(String tok, Map<String, int>? names) {
    if (names != null && names.containsKey(tok)) return names[tok]!;
    final n = int.tryParse(tok);
    if (n == null) throw FormatException('无法识别：$tok');
    return n;
  }

  static ({String summary, List<DateTime> nextRuns, String? error}) parseCron(
    String expr, {
    int count = 10,
    DateTime? from,
  }) {
    final normalized = switch (expr.trim().toLowerCase()) {
      '@yearly' || '@annually' => '0 0 1 1 *',
      '@monthly' => '0 0 1 * *',
      '@weekly' => '0 0 * * 0',
      '@daily' || '@midnight' => '0 0 * * *',
      '@hourly' => '0 * * * *',
      _ => expr.trim(),
    };
    final parts = normalized.split(RegExp(r'\s+'));
    if (parts.length != 5) {
      return (
        summary: '',
        nextRuns: const [],
        error: '标准 Cron 需包含 5 段：分 时 日 月 周（也支持 @daily / @hourly 等预设）',
      );
    }
    try {
      final mins = _parseCronField(parts[0], 0, 59);
      final hours = _parseCronField(parts[1], 0, 23);
      final doms = _parseCronField(parts[2], 1, 31);
      final months = _parseCronField(parts[3], 1, 12, names: _monthNames);
      final dows = _parseCronField(parts[4], 0, 6,
          names: _dowNames, allowSevenAsZero: true);
      final domWild = parts[2].trim() == '*';
      final dowWild = parts[4].trim() == '*';

      final base = from ?? DateTime.now();
      var cursor = DateTime(base.year, base.month, base.day, base.hour, base.minute)
          .add(const Duration(minutes: 1));
      final limit = cursor.add(const Duration(days: 366 * 2));
      final runs = <DateTime>[];

      while (runs.length < count && cursor.isBefore(limit)) {
        if (!months.contains(cursor.month)) {
          cursor = DateTime(cursor.year, cursor.month + 1, 1, 0, 0);
          continue;
        }
        final cronDow = cursor.weekday % 7; // Sunday = 0
        final dayOk = (domWild && dowWild)
            ? true
            : domWild
                ? dows.contains(cronDow)
                : dowWild
                    ? doms.contains(cursor.day)
                    : (doms.contains(cursor.day) || dows.contains(cronDow));
        if (!dayOk) {
          cursor = DateTime(cursor.year, cursor.month, cursor.day + 1, 0, 0);
          continue;
        }
        if (!hours.contains(cursor.hour)) {
          cursor = DateTime(cursor.year, cursor.month, cursor.day, cursor.hour + 1, 0);
          continue;
        }
        if (!mins.contains(cursor.minute)) {
          cursor = cursor.add(const Duration(minutes: 1));
          continue;
        }
        runs.add(cursor);
        cursor = cursor.add(const Duration(minutes: 1));
      }

      String desc(String raw, String unit, String all) {
        if (raw == '*') return all;
        if (raw.startsWith('*/')) return '每 ${raw.substring(2)} $unit';
        return '第 $raw $unit';
      }

      final summary = [
        desc(parts[3], '月', '每月'),
        if (!domWild) desc(parts[2], '日', ''),
        if (!dowWild) '周 ${parts[4]}',
        desc(parts[1], '点', '每小时'),
        desc(parts[0], '分', '每分钟'),
      ].where((e) => e.isNotEmpty).join(' · ');

      return (summary: summary, nextRuns: runs, error: null);
    } on FormatException catch (e) {
      return (summary: '', nextRuns: const [], error: e.message);
    }
  }

  // ==================== 3. JSON / YAML / TOML CONVERTER ====================

  static dynamic parseConfig(String raw, String format) {
    final s = raw.trim();
    if (s.isEmpty) throw const FormatException('输入内容为空');
    return switch (format) {
      'json' => jsonDecode(s),
      'yaml' => _parseYaml(s),
      'toml' => _parseToml(s),
      _ => throw FormatException('不支持的格式：$format'),
    };
  }

  static String formatConfig(dynamic data, String format) {
    return switch (format) {
      'json' => const JsonEncoder.withIndent('  ').convert(data),
      'yaml' => _toYaml(data, 0).trimRight(),
      'toml' => _toToml(data).trimRight(),
      _ => throw FormatException('不支持的格式：$format'),
    };
  }

  static String _stripInlineComment(String s) {
    var inSingle = false;
    var inDouble = false;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (c == "'" && !inDouble) inSingle = !inSingle;
      if (c == '"' && !inSingle && (i == 0 || s[i - 1] != r'\')) {
        inDouble = !inDouble;
      }
      if (c == '#' && !inSingle && !inDouble && (i == 0 || s[i - 1] == ' ' || s[i - 1] == '\t')) {
        return s.substring(0, i).trimRight();
      }
    }
    return s.trimRight();
  }

  static dynamic _parseScalar(String raw) {
    final s = raw.trim();
    if (s.isEmpty || s == 'null' || s == '~') return null;
    if (s == 'true') return true;
    if (s == 'false') return false;
    if ((s.startsWith('"') && s.endsWith('"') && s.length >= 2) ||
        (s.startsWith("'") && s.endsWith("'") && s.length >= 2)) {
      if (s.startsWith('"')) {
        try {
          return jsonDecode(s);
        } catch (_) {
          return s.substring(1, s.length - 1);
        }
      }
      return s.substring(1, s.length - 1).replaceAll("''", "'");
    }
    if (s.startsWith('[') && s.endsWith(']')) {
      final inner = s.substring(1, s.length - 1).trim();
      if (inner.isEmpty) return <dynamic>[];
      return _splitFlow(inner).map(_parseScalar).toList();
    }
    if (s.startsWith('{') && s.endsWith('}')) {
      try {
        return jsonDecode(s);
      } catch (_) {
        final inner = s.substring(1, s.length - 1).trim();
        final map = <String, dynamic>{};
        for (final item in _splitFlow(inner)) {
          final idx = item.indexOf(':');
          if (idx > 0) {
            map[item.substring(0, idx).trim()] =
                _parseScalar(item.substring(idx + 1));
          }
        }
        return map;
      }
    }
    final i = int.tryParse(s);
    if (i != null && !RegExp(r'^0\d+$').hasMatch(s)) return i;
    final d = double.tryParse(s);
    if (d != null && s.contains('.')) return d;
    return s;
  }

  static List<String> _splitFlow(String s) {
    final out = <String>[];
    final buf = StringBuffer();
    var depth = 0;
    var inS = false;
    var inD = false;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (c == "'" && !inD) inS = !inS;
      if (c == '"' && !inS) inD = !inD;
      if (!inS && !inD) {
        if (c == '[' || c == '{') depth++;
        if (c == ']' || c == '}') depth--;
        if (c == ',' && depth == 0) {
          out.add(buf.toString().trim());
          buf.clear();
          continue;
        }
      }
      buf.write(c);
    }
    if (buf.isNotEmpty) out.add(buf.toString().trim());
    return out;
  }

  static dynamic _parseYaml(String src) {
    final lines = <({int indent, String text})>[];
    for (final raw in src.replaceAll('\r\n', '\n').split('\n')) {
      final cleaned = _stripInlineComment(raw);
      final trimmed = cleaned.trimLeft();
      if (trimmed.isEmpty || trimmed == '---' || trimmed == '...') continue;
      lines.add((indent: cleaned.length - trimmed.length, text: trimmed));
    }
    if (lines.isEmpty) return <String, dynamic>{};

    (dynamic, int) parseBlock(int idx, int minIndent) {
      if (lines[idx].text.startsWith('- ') || lines[idx].text == '-') {
        final list = <dynamic>[];
        while (idx < lines.length && lines[idx].indent == minIndent) {
          final t = lines[idx].text;
          if (!t.startsWith('- ') && t != '-') break;
          final rest = t == '-' ? '' : t.substring(2).trim();
          idx++;
          if (rest.isEmpty) {
            if (idx < lines.length && lines[idx].indent > minIndent) {
              final (val, next) = parseBlock(idx, lines[idx].indent);
              list.add(val);
              idx = next;
            } else {
              list.add(null);
            }
          } else if (_findYamlColon(rest) > 0 &&
              !rest.startsWith('"') &&
              !rest.startsWith("'") &&
              !rest.startsWith('{') &&
              !rest.startsWith('[')) {
            final map = <String, dynamic>{};
            final ci = _findYamlColon(rest);
            final k = rest.substring(0, ci).trim();
            final v = rest.substring(ci + 1).trim();
            map[k] = v.isEmpty ? null : _parseScalar(v);
            final childIndent = idx < lines.length ? lines[idx].indent : -1;
            if (childIndent > minIndent) {
              final (sub, next) = parseBlock(idx, childIndent);
              if (v.isEmpty) {
                map[k] = sub;
              } else if (sub is Map<String, dynamic>) {
                map.addAll(sub);
              }
              idx = next;
            }
            list.add(map);
          } else {
            list.add(_parseScalar(rest));
          }
        }
        return (list, idx);
      }

      final map = <String, dynamic>{};
      while (idx < lines.length && lines[idx].indent == minIndent) {
        final t = lines[idx].text;
        final ci = _findYamlColon(t);
        if (ci <= 0) throw FormatException('YAML 语法错误：$t');
        final key = _unquoteKey(t.substring(0, ci).trim());
        final rest = t.substring(ci + 1).trim();
        idx++;
        if (rest.isEmpty || rest == '|' || rest == '>') {
          if (idx < lines.length && lines[idx].indent > minIndent) {
            final (val, next) = parseBlock(idx, lines[idx].indent);
            map[key] = val;
            idx = next;
          } else {
            map[key] = null;
          }
        } else {
          map[key] = _parseScalar(rest);
        }
      }
      return (map, idx);
    }

    final (val, _) = parseBlock(0, lines.first.indent);
    return val;
  }

  static int _findYamlColon(String s) {
    var inS = false;
    var inD = false;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (c == "'" && !inD) inS = !inS;
      if (c == '"' && !inS) inD = !inD;
      if (!inS && !inD && c == ':' && (i + 1 == s.length || s[i + 1] == ' ')) {
        return i;
      }
    }
    return -1;
  }

  static String _unquoteKey(String k) {
    if ((k.startsWith('"') && k.endsWith('"')) ||
        (k.startsWith("'") && k.endsWith("'"))) {
      return k.substring(1, k.length - 1);
    }
    return k;
  }

  static String _yamlScalar(dynamic v) {
    if (v == null) return 'null';
    if (v is bool || v is num) return '$v';
    final s = '$v';
    if (s.isEmpty ||
        s == 'true' ||
        s == 'false' ||
        s == 'null' ||
        RegExp(r'[:#\[\]{},&*!?|>%@`\n]|^\s|\s$').hasMatch(s) ||
        num.tryParse(s) != null) {
      return jsonEncode(s);
    }
    return s;
  }

  static String _toYaml(dynamic data, int indent) {
    final pad = '  ' * indent;
    if (data is Map) {
      if (data.isEmpty) return '$pad{}\n';
      final buf = StringBuffer();
      for (final e in data.entries) {
        final k = _yamlScalar(e.key);
        final v = e.value;
        if (v is Map || v is List) {
          if ((v is Map && v.isEmpty) || (v is List && v.isEmpty)) {
            buf.writeln('$pad$k: ${v is Map ? "{}" : "[]"}');
          } else {
            buf.writeln('$pad$k:');
            buf.write(_toYaml(v, indent + 1));
          }
        } else {
          buf.writeln('$pad$k: ${_yamlScalar(v)}');
        }
      }
      return buf.toString();
    }
    if (data is List) {
      if (data.isEmpty) return '$pad[]\n';
      final buf = StringBuffer();
      for (final item in data) {
        if (item is Map || item is List) {
          buf.writeln('$pad-');
          buf.write(_toYaml(item, indent + 1));
        } else {
          buf.writeln('$pad- ${_yamlScalar(item)}');
        }
      }
      return buf.toString();
    }
    return '$pad${_yamlScalar(data)}\n';
  }

  static Map<String, dynamic> _parseToml(String src) {
    final root = <String, dynamic>{};
    var current = root;
    for (final raw in src.replaceAll('\r\n', '\n').split('\n')) {
      final line = _stripInlineComment(raw).trim();
      if (line.isEmpty) continue;
      if (line.startsWith('[[') && line.endsWith(']]')) {
        final path = line.substring(2, line.length - 2).trim().split('.');
        var target = root;
        for (var i = 0; i < path.length - 1; i++) {
          target = (target.putIfAbsent(path[i].trim(), () => <String, dynamic>{}))
              as Map<String, dynamic>;
        }
        final list = (target.putIfAbsent(path.last.trim(), () => <dynamic>[]))
            as List<dynamic>;
        final entry = <String, dynamic>{};
        list.add(entry);
        current = entry;
      } else if (line.startsWith('[') && line.endsWith(']')) {
        final path = line.substring(1, line.length - 1).trim().split('.');
        var target = root;
        for (final seg in path) {
          target = (target.putIfAbsent(seg.trim(), () => <String, dynamic>{}))
              as Map<String, dynamic>;
        }
        current = target;
      } else {
        final eq = line.indexOf('=');
        if (eq <= 0) throw FormatException('TOML 语法错误：$line');
        final key = _unquoteKey(line.substring(0, eq).trim());
        final val = line.substring(eq + 1).trim();
        current[key] = _parseScalar(val);
      }
    }
    return root;
  }

  static String _tomlValue(dynamic v) {
    if (v == null) return '""';
    if (v is bool || v is num) return '$v';
    if (v is List) return '[${v.map(_tomlValue).join(', ')}]';
    if (v is Map) {
      return '{ ${v.entries.map((e) => '${e.key} = ${_tomlValue(e.value)}').join(', ')} }';
    }
    return jsonEncode('$v');
  }

  static String _toToml(dynamic data, [String prefix = '']) {
    if (data is! Map) throw const FormatException('TOML 根节点必须为对象 (Map)');
    final scalars = <MapEntry<dynamic, dynamic>>[];
    final tables = <MapEntry<dynamic, dynamic>>[];
    for (final e in data.entries) {
      if (e.value is Map) {
        tables.add(e);
      } else {
        scalars.add(e);
      }
    }
    final buf = StringBuffer();
    if (prefix.isNotEmpty) buf.writeln('[$prefix]');
    for (final e in scalars) {
      buf.writeln('${e.key} = ${_tomlValue(e.value)}');
    }
    if (scalars.isNotEmpty && tables.isNotEmpty) buf.writeln();
    for (final e in tables) {
      final next = prefix.isEmpty ? '${e.key}' : '$prefix.${e.key}';
      buf.writeln(_toToml(e.value, next).trimRight());
      buf.writeln();
    }
    return buf.toString();
  }

  // ==================== 4. OPTICAL POWER (dBm <-> mW) ====================

  static double dbmToMw(double dbm) => math.pow(10.0, dbm / 10.0).toDouble();

  static double mwToDbm(double mw) {
    if (mw <= 0) throw ArgumentError('毫瓦 (mW) 必须大于 0');
    return 10.0 * (math.log(mw) / math.ln10);
  }

  static ({
    double fiberLossDb,
    double connectorLossDb,
    double spliceLossDb,
    double totalLossDb,
    double expectedRxDbm,
    double marginDb,
    String status, // 'ok' | 'warn' | 'fail' | 'overload'
    String verdict,
  }) calcOpticalBudget({
    required double txDbm,
    required double rxSensitivityDbm,
    required double rxOverloadDbm,
    required double distanceKm,
    required double attenuationDbPerKm,
    int connectorPairs = 2,
    double lossPerConnectorDb = 0.3,
    int splices = 0,
    double lossPerSpliceDb = 0.1,
    double safetyMarginDb = 3.0,
  }) {
    final double fiber = math.max(0.0, distanceKm) * math.max(0.0, attenuationDbPerKm);
    final double conn = math.max(0, connectorPairs) * math.max(0.0, lossPerConnectorDb);
    final double splice = math.max(0, splices) * math.max(0.0, lossPerSpliceDb);
    final double total = fiber + conn + splice;
    final rx = txDbm - total;
    final margin = rx - rxSensitivityDbm - safetyMarginDb;
    if (rx > rxOverloadDbm) {
      return (
        fiberLossDb: fiber,
        connectorLossDb: conn,
        spliceLossDb: splice,
        totalLossDb: total,
        expectedRxDbm: rx,
        marginDb: margin,
        status: 'overload',
        verdict: '接收光功率过高（存在过载/烧毁风险），建议加装光衰耗器',
      );
    }
    if (rx < rxSensitivityDbm) {
      return (
        fiberLossDb: fiber,
        connectorLossDb: conn,
        spliceLossDb: splice,
        totalLossDb: total,
        expectedRxDbm: rx,
        marginDb: margin,
        status: 'fail',
        verdict: '低于接收灵敏度，链路无法 UP 或严重丢包',
      );
    }
    if (margin < 0) {
      return (
        fiberLossDb: fiber,
        connectorLossDb: conn,
        spliceLossDb: splice,
        totalLossDb: total,
        expectedRxDbm: rx,
        marginDb: margin,
        status: 'warn',
        verdict: '高于灵敏度但安全余量不足 ${safetyMarginDb.toStringAsFixed(1)} dB（临界状态，注意老化/弯曲）',
      );
    }
    return (
      fiberLossDb: fiber,
      connectorLossDb: conn,
      spliceLossDb: splice,
      totalLossDb: total,
      expectedRxDbm: rx,
      marginDb: margin,
      status: 'ok',
      verdict: '链路光功率健康（扣除 ${safetyMarginDb.toStringAsFixed(1)} dB 余量后仍富余 ${margin.toStringAsFixed(2)} dB）',
    );
  }
}

const List<({String name, String fiber, String wave, String reach, String tx, String rxSens, String rxMax})>
    kOpticalModules = [
  (name: '1G SFP-SX', fiber: '多模 MMF', wave: '850 nm', reach: '550 m', tx: '-9.5 ~ -4', rxSens: '-17 dBm', rxMax: '0 dBm'),
  (name: '1G SFP-LX', fiber: '单模 SMF', wave: '1310 nm', reach: '10 km', tx: '-9 ~ -3', rxSens: '-20 dBm', rxMax: '-3 dBm'),
  (name: '1G SFP-ZX', fiber: '单模 SMF', wave: '1550 nm', reach: '80 km', tx: '0 ~ +5', rxSens: '-23 dBm', rxMax: '-3 dBm'),
  (name: '10G SFP+-SR', fiber: '多模 OM3', wave: '850 nm', reach: '300 m', tx: '-7.3 ~ -1', rxSens: '-11.1 dBm', rxMax: '-1 dBm'),
  (name: '10G SFP+-LR', fiber: '单模 SMF', wave: '1310 nm', reach: '10 km', tx: '-8.2 ~ +0.5', rxSens: '-14.4 dBm', rxMax: '+0.5 dBm'),
  (name: '10G SFP+-ER', fiber: '单模 SMF', wave: '1550 nm', reach: '40 km', tx: '-4.7 ~ +4', rxSens: '-15.8 dBm', rxMax: '-1 dBm'),
  (name: '10G SFP+-ZR', fiber: '单模 SMF', wave: '1550 nm', reach: '80 km', tx: '0 ~ +4', rxSens: '-24 dBm', rxMax: '-7 dBm'),
  (name: '25G SFP28-SR', fiber: '多模 OM4', wave: '850 nm', reach: '100 m', tx: '-8.4 ~ +2.4', rxSens: '-10.3 dBm', rxMax: '+2.4 dBm'),
  (name: '25G SFP28-LR', fiber: '单模 SMF', wave: '1310 nm', reach: '10 km', tx: '-7 ~ +2', rxSens: '-13.3 dBm', rxMax: '+2 dBm'),
  (name: '100G QSFP28-SR4', fiber: '多模 OM4', wave: '850 nm', reach: '100 m', tx: '-8.4 ~ +2.4', rxSens: '-10.3 dBm', rxMax: '+2.4 dBm'),
  (name: '100G QSFP28-LR4', fiber: '单模 SMF', wave: '1310 nm', reach: '10 km', tx: '-4.3 ~ +4.5', rxSens: '-10.6 dBm', rxMax: '+4.5 dBm'),
  (name: 'GPON B+ (ONU)', fiber: '单模 SMF', wave: '1490/1310', reach: '20 km', tx: '+0.5 ~ +5', rxSens: '-27 dBm', rxMax: '-8 dBm'),
];

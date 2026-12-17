import 'package:flutter/foundation.dart';

@immutable
class RegexMatchInfo {
  const RegexMatchInfo({
    required this.text,
    required this.start,
    required this.end,
    required this.groups,
  });

  final String text;
  final int start;
  final int end;
  final List<String?> groups;
}

@immutable
class RegexRunResult {
  const RegexRunResult({
    required this.matches,
    required this.replaced,
    this.error,
    this.truncated = false,
  });

  final List<RegexMatchInfo> matches;
  final String replaced;
  final String? error;
  final bool truncated;
}

@immutable
class RegexTemplate {
  const RegexTemplate({
    required this.name,
    required this.pattern,
    required this.sample,
    required this.replacement,
  });

  final String name;
  final String pattern;
  final String sample;
  final String replacement;
}

const List<RegexTemplate> kRegexTemplates = [
  RegexTemplate(
    name: '邮箱地址',
    pattern: r'([a-zA-Z0-9._%+-]+)@([a-zA-Z0-9.-]+\.[a-zA-Z]{2,})',
    sample: '联系运维：ops@netpulse.dev，安全汇报请发 security@example.org。\n无效地址：admin@localhost 或 test@.com。\n备用邮箱：admin.cn@sub.domain.cn',
    replacement: r'$1 [at] $2',
  ),
  RegexTemplate(
    name: 'IPv4 地址',
    pattern: r'\b((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\b',
    sample: '网关 192.168.31.1，DNS 223.5.5.5，非法 999.1.2.3',
    replacement: r'[IP:$&]',
  ),
  RegexTemplate(
    name: 'IPv6 简写',
    pattern: r'(?<![0-9a-fA-F:])([0-9a-fA-F]{0,4}:){2,7}[0-9a-fA-F]{0,4}(?![0-9a-fA-F:])',
    sample: '公网 240e:390:1a2b::10，本地 fe80::1，回环 ::1',
    replacement: r'[$&]',
  ),
  RegexTemplate(
    name: 'HTTP URL',
    pattern: r'https?:\/\/[\w.-]+(?::\d+)?(?:\/[^\s,，。]*)?',
    sample: '访问 https://github.com/cnxin/netpulse 或 http://127.0.0.1:8080/api',
    replacement: r'<a href="$&">$&</a>',
  ),
  RegexTemplate(
    name: 'MAC 地址',
    pattern: r'([0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}',
    sample: 'Router 64:cc:2e:18:90:a1, NAS 00-11-32-AA-BB-CC',
    replacement: r'$&',
  ),
  RegexTemplate(
    name: '中国手机号',
    pattern: r'\b(1[3-9]\d)(\d{4})(\d{4})\b',
    sample: '值班电话 13812345678 / 18900001111 / 12345678901',
    replacement: r'$1****$3',
  ),
  RegexTemplate(
    name: 'CIDR 网段',
    pattern: r'\b\d{1,3}(?:\.\d{1,3}){3}\/(?:3[0-2]|[12]?\d)\b',
    sample: '内网 10.0.0.0/8、192.168.31.0/24、172.16.0.0/12',
    replacement: r'[$&]',
  ),
  RegexTemplate(
    name: '语义化版本',
    pattern: r'v?(\d+)\.(\d+)\.(\d+)(?:-[0-9A-Za-z.-]+)?',
    sample: '已从 v1.0.0 升级至 v2.0.0-rc.1，兼容 1.12.3',
    replacement: r'major=$1 minor=$2 patch=$3',
  ),
];

class RegexUtils {
  static const int maxMatches = 500;

  static String _expandReplacement(Match match, String template) {
    return template.replaceAllMapped(RegExp(r'\$([$&]|\d{1,2})'), (m) {
      final token = m.group(1)!;
      if (token == r'$') return r'$';
      if (token == '&') return match.group(0) ?? '';
      final idx = int.tryParse(token);
      if (idx == null || idx < 1 || idx > match.groupCount) return m.group(0)!;
      return match.group(idx) ?? '';
    });
  }

  static RegexRunResult run({
    required String pattern,
    required String text,
    required String replacement,
    bool global = true,
    bool caseInsensitive = true,
    bool multiLine = false,
    bool dotAll = false,
  }) {
    if (pattern.isEmpty) {
      return RegexRunResult(matches: const [], replaced: text);
    }
    try {
      final re = RegExp(
        pattern,
        caseSensitive: !caseInsensitive,
        multiLine: multiLine,
        dotAll: dotAll,
      );
      final matches = <RegexMatchInfo>[];
      var truncated = false;
      for (final m in re.allMatches(text)) {
        if (matches.length >= maxMatches) {
          truncated = true;
          break;
        }
        matches.add(RegexMatchInfo(
          text: m.group(0) ?? '',
          start: m.start,
          end: m.end,
          groups: [for (var i = 1; i <= m.groupCount; i++) m.group(i)],
        ));
        if (!global) break;
      }

      final String replaced;
      if (global) {
        replaced = text.replaceAllMapped(re, (m) => _expandReplacement(m, replacement));
      } else {
        replaced = text.replaceFirstMapped(re, (m) => _expandReplacement(m, replacement));
      }

      return RegexRunResult(matches: matches, replaced: replaced, truncated: truncated);
    } on FormatException catch (e) {
      return RegexRunResult(matches: const [], replaced: text, error: e.message);
    } catch (e) {
      return RegexRunResult(matches: const [], replaced: text, error: '$e');
    }
  }
}

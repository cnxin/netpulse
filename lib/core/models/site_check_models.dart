import 'package:flutter/foundation.dart';

class SiteCheckGroups {
  static const ai = 'ai';
  static const global = 'global';
  static const cn = 'cn';
  static const custom = 'custom';

  static const ordered = [ai, global, cn, custom];

  static String label(String group) => switch (group) {
        ai => 'AI 服务',
        global => '国际常用',
        cn => '国内基准',
        _ => '自定义',
      };
}

@immutable
class SiteCheckTarget {
  const SiteCheckTarget({
    required this.id,
    required this.name,
    required this.url,
    required this.group,
    this.isPreset = false,
  });

  final String id;
  final String name;
  final String url;

  /// One of [SiteCheckGroups].
  final String group;
  final bool isPreset;

  String get displayHost {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return url;
    final path = (uri.path.isNotEmpty && uri.path != '/') ? uri.path : '';
    return '${uri.host}$path';
  }

  SiteCheckTarget copyWith({
    String? id,
    String? name,
    String? url,
    String? group,
    bool? isPreset,
  }) {
    return SiteCheckTarget(
      id: id ?? this.id,
      name: name ?? this.name,
      url: url ?? this.url,
      group: group ?? this.group,
      isPreset: isPreset ?? this.isPreset,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'group': group,
        'isPreset': isPreset,
      };

  static SiteCheckTarget? fromJson(Map<String, dynamic> map) {
    final id = map['id']?.toString().trim() ?? '';
    final name = map['name']?.toString().trim() ?? '';
    final url = map['url']?.toString().trim() ?? '';
    if (id.isEmpty || name.isEmpty || url.isEmpty) return null;
    final rawGroup = map['group']?.toString() ?? SiteCheckGroups.custom;
    final group = SiteCheckGroups.ordered.contains(rawGroup) ? rawGroup : SiteCheckGroups.custom;
    return SiteCheckTarget(
      id: id,
      name: name,
      url: url,
      group: group,
      isPreset: map['isPreset'] == true,
    );
  }
}

const List<SiteCheckTarget> kDefaultSiteCheckTargets = [
  // AI 服务
  SiteCheckTarget(id: 'sc_chatgpt', name: 'ChatGPT', url: 'https://chatgpt.com', group: SiteCheckGroups.ai, isPreset: true),
  SiteCheckTarget(id: 'sc_gemini', name: 'Gemini', url: 'https://gemini.google.com', group: SiteCheckGroups.ai, isPreset: true),
  SiteCheckTarget(id: 'sc_grok', name: 'Grok', url: 'https://grok.com', group: SiteCheckGroups.ai, isPreset: true),
  SiteCheckTarget(id: 'sc_claude', name: 'Claude', url: 'https://claude.ai', group: SiteCheckGroups.ai, isPreset: true),
  SiteCheckTarget(id: 'sc_openai_api', name: 'OpenAI API', url: 'https://api.openai.com/v1/models', group: SiteCheckGroups.ai, isPreset: true),
  // 国际常用
  SiteCheckTarget(id: 'sc_google', name: 'Google', url: 'https://www.google.com/generate_204', group: SiteCheckGroups.global, isPreset: true),
  SiteCheckTarget(id: 'sc_youtube', name: 'YouTube', url: 'https://www.youtube.com/generate_204', group: SiteCheckGroups.global, isPreset: true),
  SiteCheckTarget(id: 'sc_github', name: 'GitHub', url: 'https://github.com', group: SiteCheckGroups.global, isPreset: true),
  SiteCheckTarget(id: 'sc_x', name: 'X (Twitter)', url: 'https://x.com', group: SiteCheckGroups.global, isPreset: true),
  SiteCheckTarget(id: 'sc_cloudflare', name: 'Cloudflare', url: 'https://www.cloudflare.com/cdn-cgi/trace', group: SiteCheckGroups.global, isPreset: true),
  // 国内基准（用于对照区分断网与单站不可达）
  SiteCheckTarget(id: 'sc_baidu', name: '百度', url: 'https://www.baidu.com', group: SiteCheckGroups.cn, isPreset: true),
  SiteCheckTarget(id: 'sc_bilibili', name: '哔哩哔哩', url: 'https://www.bilibili.com', group: SiteCheckGroups.cn, isPreset: true),
];

enum SiteCheckVerdict { reachable, restricted, error, unreachable }

@immutable
class SiteCheckResult {
  const SiteCheckResult({
    required this.targetId,
    required this.verdict,
    required this.detail,
    required this.checkedAt,
    this.statusCode,
    this.latencyMs,
  });

  final String targetId;
  final SiteCheckVerdict verdict;
  final int? statusCode;
  final int? latencyMs;
  final String detail;
  final DateTime checkedAt;
}

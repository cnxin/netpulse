import 'package:material_ui/material_ui.dart';

import '../data/tool_registry.dart';
import '../models/network_models.dart';
import '../models/v2_models.dart';
import '../state/app_controller.dart';
import '../theme/app_tokens.dart';
import '../utils/address_converter.dart';
import '../utils/formatters.dart';
import 'np_components.dart';

class _CommandItem {
  const _CommandItem({
    required this.title,
    required this.icon,
    required this.onRun,
    this.subtitle,
    this.badge,
    this.keywords = '',
  });

  final String title;
  final String? subtitle;
  final IconData icon;
  final String? badge;
  final String keywords;
  final VoidCallback onRun;
}

Future<void> showCommandPalette(BuildContext context, AppController controller) {
  return showDialog<void>(
    context: context,
    builder: (_) => _CommandPaletteDialog(controller: controller),
  );
}

class _CommandPaletteDialog extends StatefulWidget {
  const _CommandPaletteDialog({required this.controller});
  final AppController controller;

  @override
  State<_CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends State<_CommandPaletteDialog> {
  final _ctrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  List<_CommandItem> _buildItems(BuildContext context) {
    final c = widget.controller;
    final q = _query.trim();
    final intent = AddressConverter.classifyIntent(q);
    final smart = <_CommandItem>[];

    void closeAnd(VoidCallback fn) {
      Navigator.of(context).pop();
      fn();
    }

    switch (intent) {
      case InputIntent.cidr:
        smart.add(_CommandItem(
          title: '子网掩码计算：$q',
          subtitle: '查看网段范围、反掩码与二进制位',
          icon: Icons.calculate_rounded,
          badge: '智能推荐',
          onRun: () => closeAnd(() => c.openTool(ToolIds.subnet, initialInput: q)),
        ));
        smart.add(_CommandItem(
          title: '前往局域网扫描',
          icon: Icons.radar_rounded,
          onRun: () => closeAnd(() => c.selectTab(MainTab.lan)),
        ));
      case InputIntent.ipv4:
      case InputIntent.ipv6:
        smart.add(_CommandItem(
          title: 'Ping $q',
          icon: Icons.show_chart_rounded,
          badge: '智能推荐',
          onRun: () => closeAnd(() => c.jumpToProbe(ProbeMode.ping, q)),
        ));
        smart.add(_CommandItem(
          title: '查询路由命中：$q',
          icon: Icons.alt_route_rounded,
          onRun: () => closeAnd(() => c.jumpToRouteLookup(q)),
        ));
        smart.add(_CommandItem(
          title: '查 IP 归属地与 ASN：$q',
          icon: Icons.location_on_outlined,
          onRun: () => closeAnd(() => c.openTool(ToolIds.ipGeo, initialInput: q)),
        ));
        smart.add(_CommandItem(
          title: '子网掩码 / 格式换算：$q',
          icon: Icons.calculate_rounded,
          onRun: () => closeAnd(() => c.openTool(ToolIds.subnet, initialInput: q)),
        ));
      case InputIntent.mac:
        smart.add(_CommandItem(
          title: 'MAC 格式换算与查厂商：$q',
          icon: Icons.swap_horiz_rounded,
          badge: '智能推荐',
          onRun: () => closeAnd(() => c.openTool(ToolIds.converter, initialInput: q)),
        ));
        smart.add(_CommandItem(
          title: 'WOL 远程唤醒：$q',
          icon: Icons.power_settings_new_rounded,
          onRun: () => closeAnd(() => c.openTool(ToolIds.wol, initialInput: q)),
        ));
      case InputIntent.port:
        smart.add(_CommandItem(
          title: '在端口速查中搜索 $q',
          icon: Icons.menu_book_rounded,
          badge: '智能推荐',
          onRun: () => closeAnd(() => c.openTool(ToolIds.reference, initialInput: q)),
        ));
        smart.add(_CommandItem(
          title: '查看本机监听端口与路由',
          icon: Icons.alt_route_rounded,
          onRun: () => closeAnd(() => c.selectTab(MainTab.routes)),
        ));
      case InputIntent.domain:
      case InputIntent.url:
        final host = AddressConverter.parseHostPort(q).host;
        smart.add(_CommandItem(
          title: '查询 ICP 备案：$host',
          icon: Icons.verified_user_outlined,
          badge: '智能推荐',
          onRun: () => closeAnd(() => c.openTool(ToolIds.icp, initialInput: host)),
        ));
        smart.add(_CommandItem(
          title: 'DNS 多源解析对比：$host',
          icon: Icons.public_rounded,
          onRun: () => closeAnd(() => c.openTool(ToolIds.dns, initialInput: host)),
        ));
        smart.add(_CommandItem(
          title: '检测 SSL 证书：$host',
          icon: Icons.lock_outline_rounded,
          onRun: () => closeAnd(() => c.openTool(ToolIds.ssl, initialInput: host)),
        ));
        smart.add(_CommandItem(
          title: '在 API 调试台打开：$host',
          subtitle: q,
          icon: Icons.rocket_launch_outlined,
          onRun: () => closeAnd(() => c.openApiDraft(ApiRequestItem(
                id: 'draft_${DateTime.now().microsecondsSinceEpoch}',
                name: host,
                method: 'GET',
                url: q.startsWith('http') ? q : 'https://$q',
                bodyType: 'none',
              ))),
        ));
        smart.add(_CommandItem(
          title: 'HTTP 耗时与重定向诊断',
          icon: Icons.speed_rounded,
          onRun: () => closeAnd(() => c.openTool(ToolIds.httpDiag, initialInput: q)),
        ));
        smart.add(_CommandItem(
          title: 'WHOIS / RDAP 查询：$host',
          icon: Icons.badge_outlined,
          onRun: () => closeAnd(() => c.openTool(ToolIds.whois, initialInput: host)),
        ));
        smart.add(_CommandItem(
          title: 'Ping $host',
          icon: Icons.show_chart_rounded,
          onRun: () => closeAnd(() => c.jumpToProbe(ProbeMode.ping, host)),
        ));
      case InputIntent.empty:
      case InputIntent.keyword:
        if (RegExp(r'^\d{10}$').hasMatch(q) || RegExp(r'^\d{13}$').hasMatch(q)) {
          smart.add(_CommandItem(
            title: '转换时间戳：$q',
            subtitle: '在编码与加密工作台解析为本地时间与 UTC',
            icon: Icons.schedule_rounded,
            badge: '智能推荐',
            onRun: () => closeAnd(() => c.openCodecTab('time', initialInput: q)),
          ));
        }
    }

    final navs = <_CommandItem>[
      _CommandItem(title: '前往：概览与 IPv6', icon: Icons.dashboard_rounded, onRun: () => closeAnd(() => c.selectTab(MainTab.overview))),
      _CommandItem(title: '前往：局域网扫描', icon: Icons.radar_rounded, onRun: () => closeAnd(() => c.selectTab(MainTab.lan))),
      _CommandItem(title: '前往：连通性诊断', icon: Icons.show_chart_rounded, keywords: 'ping tcping mtr traceroute', onRun: () => closeAnd(() => c.selectTab(MainTab.probe))),
      _CommandItem(title: '前往：本机与路由', icon: Icons.alt_route_rounded, keywords: 'route arp hosts traffic port', onRun: () => closeAnd(() => c.selectTab(MainTab.routes))),
      _CommandItem(title: '前往：全部工具', icon: Icons.grid_view_rounded, onRun: () => closeAnd(() => c.openToolboxCategory('all'))),
      _CommandItem(title: '前往：设置', icon: Icons.settings_outlined, onRun: () => closeAnd(() => c.selectTab(MainTab.settings))),
      for (final tool in kAllTools)
        _CommandItem(
          title: tool.title,
          subtitle: tool.subtitle,
          icon: tool.icon,
          badge: tool.categoryLabel,
          keywords: tool.keywords.join(' '),
          onRun: () => closeAnd(() => c.openTool(tool.id)),
        ),
      for (final sub in kCodecSubItems)
        _CommandItem(
          title: '编码与加密 · ${sub.label}',
          subtitle: sub.subtitle,
          icon: sub.icon,
          badge: '子功能',
          keywords: sub.keywords.join(' '),
          onRun: () => closeAnd(() => c.openCodecTab(sub.id)),
        ),
      _CommandItem(
        title: '切换浅色 / 深色主题',
        icon: Icons.brightness_6_outlined,
        onRun: () => closeAnd(() => c.toggleLightDark(context)),
      ),
      _CommandItem(
        title: c.privacyMode ? '关闭隐私脱敏模式' : '开启隐私脱敏模式',
        icon: Icons.visibility_off_outlined,
        onRun: () => closeAnd(() {
          c.setPrivacyMode(!c.privacyMode);
          showNotice(context, c.privacyMode ? '已开启隐私脱敏' : '已关闭隐私脱敏');
        }),
      ),
    ];

    if (q.isEmpty) return navs;
    final lower = q.toLowerCase();
    final filtered = navs.where((it) {
      final hay = '${it.title} ${it.subtitle ?? ''} ${it.badge ?? ''} ${it.keywords}'.toLowerCase();
      return hay.contains(lower);
    }).toList();
    return [...smart, ...filtered];
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final items = _buildItems(context);
    return Dialog(
      alignment: Alignment.topCenter,
      insetPadding: const EdgeInsets.only(top: 64, left: 16, right: 16, bottom: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
              child: Row(
                children: [
                  Icon(Icons.search_rounded, size: 18, color: t.muted),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _ctrl,
                      autofocus: true,
                      onChanged: (v) => setState(() => _query = v),
                      onSubmitted: (_) {
                        if (items.isNotEmpty) items.first.onRun();
                      },
                      style: TextStyle(fontSize: 13, color: t.ink),
                      decoration: InputDecoration(
                        hintText: '输入域名、IP、工具名或 md5 / uuid / aes / 正则...',
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ),
                  const NpPill('ESC', mono: true, rounded: false),
                ],
              ),
            ),
            Flexible(
              child: items.isEmpty
                  ? const NpEmptyState(message: '没有匹配的命令或工具', icon: Icons.search_off_rounded)
                  : ListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.all(8),
                      itemCount: items.length,
                      itemBuilder: (_, i) {
                        final it = items[i];
                        return ListTile(
                          dense: true,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          leading: Icon(it.icon, size: 18, color: t.ink2),
                          title: Text(it.title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: t.ink)),
                          subtitle: it.subtitle == null
                              ? null
                              : Text(it.subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: t.muted)),
                          trailing: it.badge == null
                              ? null
                              : NpPill(
                                  it.badge!,
                                  tone: it.badge == '智能推荐' ? NpTone.accent : NpTone.muted,
                                ),
                          onTap: it.onRun,
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

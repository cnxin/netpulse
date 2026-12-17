import 'package:material_ui/material_ui.dart';

import '../../core/data/tool_registry.dart';
import '../../core/models/network_models.dart';
import '../../core/services/local_network_service.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/platform_info.dart';
import '../../core/widgets/np_components.dart';
import 'checkup_dialog.dart';

class OverviewPage extends StatefulWidget {
  const OverviewPage({super.key});

  @override
  State<OverviewPage> createState() => _OverviewPageState();
}

class _OverviewPageState extends State<OverviewPage> {
  List<InterfaceInfo> _interfaces = const [];
  Ipv6Report? _ipv6;
  EgressInfo? _egress;
  bool _loading = true;
  bool _showAllIfaces = false;
  int _lastRefreshEpoch = -1;
  bool _lastOffline = false;
  AppController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    if (_controller != ctrl) {
      _controller = ctrl;
      _lastOffline = ctrl.offlineMode;
      _lastRefreshEpoch = ctrl.refreshEpoch;
      _loadAll();
    } else if (_lastRefreshEpoch != ctrl.refreshEpoch || _lastOffline != ctrl.offlineMode) {
      _lastRefreshEpoch = ctrl.refreshEpoch;
      _lastOffline = ctrl.offlineMode;
      _loadAll();
    }
  }

  Future<void> _loadAll() async {
    final ctrl = _controller;
    if (ctrl == null) return;
    setState(() => _loading = true);
    try {
      final ifaces = await LocalNetworkService.listInterfaces();
      if (!mounted) return;
      final active = ifaces.where((i) => i.isActive).toList();
      final primaryList = active.where((i) => i.isPrimary);
      final primary = primaryList.isNotEmpty
          ? primaryList.first
          : (active.isNotEmpty ? active.first : null);
      final hasVpn = active.any((i) => i.isTunnel);

      setState(() => _interfaces = ifaces);
      ctrl.updateGlobalNetworkSummary(
        interfaceName: primary?.name ?? '未连接',
        ipv4: primary?.ipv4.isNotEmpty == true ? primary!.ipv4.first : '无 IPv4',
        gateway: primary?.gateway,
        hasVpn: hasVpn,
      );

      final v6Future = LocalNetworkService.checkIpv6(
        interfaces: ifaces,
        offlineMode: ctrl.offlineMode,
        probeUrl: ctrl.v6ProbeUrl,
      );
      final egressFuture = ctrl.offlineMode
          ? Future<EgressInfo?>.value(null)
          : LocalNetworkService.fetchPublicEgress(v6ProbeUrl: ctrl.v6ProbeUrl);

      final v6 = await v6Future;
      final egress = await egressFuture;
      if (!mounted) return;
      setState(() {
        _ipv6 = v6;
        _egress = egress;
        _loading = false;
      });
      ctrl.updateGlobalNetworkSummary(
        ipv6Badge: v6.topBadge,
        ipv6Status: switch (v6.verdict) {
          'full' => StepStatus.ok,
          'local' || 'nodns' => StepStatus.warn,
          'offline' => StepStatus.skipped,
          _ => StepStatus.skipped,
        },
      );
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  InterfaceInfo? get _primary {
    final active = _interfaces.where((i) => i.isActive);
    final p = active.where((i) => i.isPrimary);
    if (p.isNotEmpty) return p.first;
    return active.isNotEmpty ? active.first : null;
  }

  void _copySummary(BuildContext context, AppController ctrl) {
    final p = _primary;
    final buf = StringBuffer()
      ..writeln('NetPulse 网络诊断摘要 (${PlatformInfo.label})')
      ..writeln('时间: ${formatDateTime(DateTime.now())}')
      ..writeln('主网卡: ${p?.name ?? "—"}')
      ..writeln('内网 IPv4: ${p?.ipv4.join(", ") ?? "—"}')
      ..writeln('默认网关: ${p?.gateway ?? "—"}')
      ..writeln('IPv6 状态: ${_ipv6?.badge ?? "—"}');
    if (!ctrl.offlineMode && _egress != null) {
      buf
        ..writeln('公网 IPv4: ${_egress!.ipv4 != null ? maskIpv4(_egress!.ipv4!, ctrl.privacyMode) : "—"}')
        ..writeln('公网 IPv6: ${_egress!.ipv6 != null ? maskIpv6(_egress!.ipv6!, ctrl.privacyMode) : "—"}')
        ..writeln('运营商/地区: ${_egress!.isp ?? "—"} ${_egress!.asn ?? ""} (${_egress!.location ?? "—"})');
    }
    copyWithToast(context, buf.toString().trim(), label: '已复制诊断摘要');
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final primary = _primary;
    final v6 = _ipv6;

    final heroColors = switch (v6?.verdict) {
      'full' => t.heroOk,
      'local' || 'nodns' => t.heroWarn,
      'none' || 'offline' => t.heroOff,
      _ => t.heroOk,
    };

    final activeCount = _interfaces.where((i) => i.isActive).length;
    final hiddenCount = _interfaces.length - activeCount;
    final visibleIfaces = _showAllIfaces
        ? _interfaces
        : _interfaces.where((i) => i.isActive).toList();

    final favMetas = ctrl.favoriteTools
        .map(findToolMeta)
        .whereType<ToolMeta>()
        .take(4)
        .toList();

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 820;
        final medium = constraints.maxWidth >= 520;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            // Hero Banner (UI Notes soft gradient)
            NpCard(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: heroColors,
              ),
              padding: EdgeInsets.all(medium ? 24 : 16),
              child: Flex(
                direction: wide ? Axis.horizontal : Axis.vertical,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: wide ? CrossAxisAlignment.center : CrossAxisAlignment.start,
                children: [
                  Flexible(
                    flex: wide ? 1 : 0,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            NpPill(
                              primary != null ? '已连接 · 主出口' : '未检测到活跃网卡',
                              tone: primary != null ? NpTone.ok : NpTone.warn,
                              dot: true,
                            ),
                            if (primary != null)
                              Text(
                                '${primary.displayName} · ${primary.name}${primary.mtu != null ? " · MTU ${primary.mtu}" : ""}',
                                style: TextStyle(fontSize: 12, color: t.muted),
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          v6?.headline ?? (_loading ? '正在检测本机网络与 IPv6...' : '本机网络概览'),
                          style: TextStyle(
                            fontSize: medium ? 23 : 19,
                            fontWeight: FontWeight.w800,
                            color: t.ink,
                            letterSpacing: -0.3,
                            height: 1.25,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 14,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (primary?.ipv4.isNotEmpty == true)
                              _HeroStat(label: '内网', value: primary!.ipv4.first, copy: primary.ipv4.first),
                            if (primary?.gateway != null && primary!.gateway!.isNotEmpty)
                              _HeroStat(label: '网关', value: primary.gateway!, copy: primary.gateway!),
                            if (!ctrl.offlineMode && _egress?.ipv4 != null)
                              _HeroStat(
                                label: '公网',
                                value: maskIpv4(_egress!.ipv4!, ctrl.privacyMode),
                                copy: _egress!.ipv4!,
                              ),
                            if (v6?.v4RttMs != null || v6?.v6RttMs != null)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text('延迟 ', style: TextStyle(fontSize: 12, color: t.muted)),
                                  Text(
                                    '${v6?.v6RttMs ?? v6?.v4RttMs} ms',
                                    style: monoText(context, size: 12, weight: FontWeight.w700, color: t.ok),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  SizedBox(width: wide ? 20 : 0, height: wide ? 0 : 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      NpCtaButton(
                        label: '一键体检',
                        icon: Icons.health_and_safety_outlined,
                        onPressed: () => showCheckupDialog(context, ctrl),
                      ),
                      NpGhostButton(
                        label: '复制摘要',
                        icon: Icons.copy_rounded,
                        height: 40,
                        pill: true,
                        onPressed: () => _copySummary(context, ctrl),
                      ),
                      NpGhostButton(
                        label: _loading ? '检测中' : '重测',
                        icon: Icons.refresh_rounded,
                        height: 40,
                        pill: true,
                        onPressed: _loading ? null : _loadAll,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),

            // Mid 2-column: IPv6 4-step + Public Egress
            if (wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 7, child: _buildIpv6Card(context, ctrl, t, v6, twoCol: true)),
                  const SizedBox(width: 16),
                  Expanded(flex: 5, child: _buildEgressCard(context, ctrl, t, v6)),
                ],
              )
            else ...[
              _buildIpv6Card(context, ctrl, t, v6, twoCol: medium),
              const SizedBox(height: 14),
              _buildEgressCard(context, ctrl, t, v6),
            ],
            const SizedBox(height: 18),

            // Quick launch + Pinned favorites
            NpSectionHeader(
              title: '常用工具快捷入口',
              subtitle: '可在工具箱中点击星标自定义置顶',
              trailing: InkWell(
                onTap: () {
                  ctrl.closeActiveTool();
                  ctrl.selectTab(MainTab.toolbox);
                },
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text('全部工具 ›', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.accent)),
                ),
              ),
            ),
            const SizedBox(height: 12),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: wide ? 4 : 2,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                mainAxisExtent: 68,
              ),
              itemCount: favMetas.length,
              itemBuilder: (_, i) {
                final m = favMetas[i];
                return NpCard(
                  radius: 12,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  onTap: () => ctrl.openTool(m.id),
                  child: Row(
                    children: [
                      NpSquircleIcon(icon: m.icon, tone: m.tone, size: 36),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(m.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                            Text(m.offline ? '离线可用' : '联网查询', maxLines: 1, style: TextStyle(fontSize: 12, color: t.muted)),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 22),

            // Network Interfaces List
            NpSectionHeader(
              title: '网络接口',
              subtitle: _showAllIfaces
                  ? '共 ${_interfaces.length} 个（$activeCount 活跃）'
                  : '共 $activeCount 个活跃网卡',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('显示虚拟 / 回环 ($hiddenCount)', style: TextStyle(fontSize: 12, color: t.muted)),
                  const SizedBox(width: 6),
                  SizedBox(
                    height: 26,
                    child: Switch(
                      value: _showAllIfaces,
                      onChanged: (v) => setState(() => _showAllIfaces = v),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            if (_loading && _interfaces.isEmpty)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2.2)),
              )
            else if (visibleIfaces.isEmpty)
              const NpCard(child: NpEmptyState(message: '暂未检测到网络接口'))
            else
              ...visibleIfaces.map((it) => Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _InterfaceCard(info: it, privacy: ctrl.privacyMode),
                  )),
          ],
        );
      },
    );
  }

  Widget _buildIpv6Card(
    BuildContext context,
    AppController ctrl,
    NetPulseTokens t,
    Ipv6Report? v6, {
    required bool twoCol,
  }) {
    final badgeTone = switch (v6?.verdict) {
      'full' => NpTone.ok,
      'local' || 'nodns' => NpTone.warn,
      _ => NpTone.muted,
    };
    final steps = v6?.steps ??
        const [
          Ipv6Step(index: 1, title: '本地链路 (Link-Local)', detail: '检测中...', status: StepStatus.pending, label: '检测中'),
          Ipv6Step(index: 2, title: '全局地址 (GUA)', detail: '检测中...', status: StepStatus.pending, label: '检测中'),
          Ipv6Step(index: 3, title: 'DNS AAAA 解析', detail: '检测中...', status: StepStatus.pending, label: '检测中'),
          Ipv6Step(index: 4, title: '公网端到端连通', detail: '检测中...', status: StepStatus.pending, label: '检测中'),
        ];

    return NpCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('IPv6 可用性诊断', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink)),
              NpPill(v6?.badge ?? '检测中...', tone: badgeTone),
            ],
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, c) {
              final cols = twoCol && c.maxWidth >= 420 ? 2 : 1;
              final itemW = cols == 2 ? (c.maxWidth - 10) / 2 : c.maxWidth;
              return Wrap(
                spacing: 10,
                runSpacing: 10,
                children: steps.map((s) {
                  final tone = toneForStep(s.status);
                  final (bg, fg, _) = toneColors(t, tone);
                  final displayDetail = s.detail.startsWith('2') || s.detail.startsWith('3')
                      ? maskIpv6(s.detail, ctrl.privacyMode)
                      : s.detail;
                  return SizedBox(
                    width: itemW,
                    child: NpCard(
                      soft: true,
                      radius: 12,
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 20,
                            height: 20,
                            margin: const EdgeInsets.only(top: 1),
                            decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
                            alignment: Alignment.center,
                            child: s.status == StepStatus.pending
                                ? SizedBox(width: 10, height: 10, child: CircularProgressIndicator(strokeWidth: 1.6, color: fg))
                                : Icon(
                                    switch (s.status) {
                                      StepStatus.ok => Icons.check_rounded,
                                      StepStatus.warn => Icons.priority_high_rounded,
                                      StepStatus.fail => Icons.close_rounded,
                                      _ => Icons.remove_rounded,
                                    },
                                    size: 13,
                                    color: fg,
                                  ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(s.title, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink, height: 1.3)),
                                const SizedBox(height: 2),
                                Text(displayDetail, maxLines: 1, overflow: TextOverflow.ellipsis, style: monoText(context, size: 12, color: t.muted)),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          NpPill(s.label, tone: tone, rounded: false),
                        ],
                      ),
                    ),
                  );
                }).toList(),
              );
            },
          ),
          const SizedBox(height: 14),
          Divider(color: t.border),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(v6?.summary ?? '正在检测四项 IPv6 指标...', style: TextStyle(fontSize: 12, color: t.ink2)),
              if (v6?.v6RttMs != null || v6?.v4RttMs != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (v6?.v6RttMs != null) NpPill('v6 ${v6!.v6RttMs}ms', tone: NpTone.ok, mono: true, rounded: false),
                    if (v6?.v6RttMs != null && v6?.v4RttMs != null) const SizedBox(width: 6),
                    if (v6?.v4RttMs != null) NpPill('v4 ${v6!.v4RttMs}ms', tone: NpTone.muted, mono: true, rounded: false),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildEgressCard(
    BuildContext context,
    AppController ctrl,
    NetPulseTokens t,
    Ipv6Report? v6,
  ) {
    final eg = _egress;
    return NpCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('公网出口信息', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink)),
                    NpPill(ctrl.offlineMode ? '已离线' : (eg?.source ?? '联网探测')),
                  ],
                ),
              ),
              Text('离线', style: TextStyle(fontSize: 12, color: t.muted)),
              const SizedBox(width: 4),
              SizedBox(
                height: 26,
                child: Switch(
                  value: ctrl.offlineMode,
                  onChanged: ctrl.setOfflineMode,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (ctrl.offlineMode)
            NpCard(
              soft: true,
              radius: 12,
              padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
              child: Center(
                child: Column(
                  children: [
                    Icon(Icons.cloud_off_rounded, size: 26, color: t.muted),
                    const SizedBox(height: 8),
                    Text('已开启纯离线模式', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                    const SizedBox(height: 4),
                    Text('不会向外部探针发起请求，仅展示本机与局域网信息。', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: t.muted)),
                  ],
                ),
              ),
            )
          else if (_loading && eg == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 38),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (eg?.error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: NpBanner(message: eg!.error!, tone: NpTone.warn),
            )
          else ...[
            NpKeyValueRow(
              label: '公网 IPv4',
              value: eg?.ipv4 != null ? maskIpv4(eg!.ipv4!, ctrl.privacyMode) : '—',
              copyValue: eg?.ipv4,
            ),
            NpKeyValueRow(
              label: '公网 IPv6',
              value: eg?.ipv6 != null ? maskIpv6(eg!.ipv6!, ctrl.privacyMode) : '无公网地址',
              copyValue: eg?.ipv6,
              valueColor: eg?.ipv6 == null ? t.muted : null,
            ),
            NpKeyValueRow(
              label: '运营商 / ASN',
              value: [eg?.isp, eg?.asn].where((e) => e != null && e.isNotEmpty).join(' · ').ifEmpty('—'),
              mono: false,
            ),
            NpKeyValueRow(
              label: '归属地区',
              value: eg?.location ?? '—',
              mono: false,
            ),
            NpKeyValueRow(
              label: '协议栈状态',
              value: '',
              showDivider: false,
              trailing: NpPill(v6?.preferredStack ?? '检测中', tone: NpTone.accent, rounded: false),
            ),
          ],
        ],
      ),
    );
  }
}

class _HeroStat extends StatelessWidget {
  const _HeroStat({required this.label, required this.value, required this.copy});
  final String label;
  final String value;
  final String copy;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return InkWell(
      onTap: () => copyWithToast(context, copy),
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('$label ', style: TextStyle(fontSize: 12, color: t.muted)),
            Text(value, style: monoText(context, size: 12, weight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}

class _InterfaceCard extends StatelessWidget {
  const _InterfaceCard({required this.info, required this.privacy});
  final InterfaceInfo info;
  final bool privacy;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final tone = info.isPrimary
        ? NpTone.ok
        : info.isTunnel
            ? NpTone.violet
            : info.isActive
                ? NpTone.accent
                : NpTone.muted;
    final icon = info.isLoopback
        ? Icons.loop_rounded
        : info.isTunnel
            ? Icons.vpn_lock_rounded
            : info.displayName.contains('Wi-Fi')
                ? Icons.wifi_rounded
                : info.displayName.contains('蜂窝')
                    ? Icons.signal_cellular_alt_rounded
                    : Icons.settings_ethernet_rounded;

    final fields = <(String, String, String?)>[
      if (info.ipv4.isNotEmpty) ('IPv4 地址', info.ipv4.join(', '), info.ipv4.first),
      if (info.gateway != null && info.gateway!.isNotEmpty) ('默认网关', info.gateway!, info.gateway!),
      if (info.mac != null) ('MAC 地址', maskMac(info.mac!, privacy), info.mac!),
      for (final v6 in info.ipv6.take(3))
        (
          'IPv6 (${v6.scopeLabel})',
          v6.scope == 'gua' ? maskIpv6(v6.address, privacy) : v6.address,
          v6.address,
        ),
      if (info.dns.isNotEmpty) ('DNS 服务器', info.dns.take(3).join(', '), info.dns.first),
    ];

    return NpCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              NpSquircleIcon(icon: icon, tone: tone, size: 42),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(info.displayName, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
                        NpPill(info.name, mono: true, rounded: false),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      info.mtu != null ? 'MTU ${info.mtu}' : (info.isTunnel ? '虚拟隧道接口' : '系统网络接口'),
                      style: TextStyle(fontSize: 12, color: t.muted),
                    ),
                  ],
                ),
              ),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                alignment: WrapAlignment.end,
                children: [
                  NpPill(info.isActive ? '已连接' : '虚拟', tone: tone, rounded: false),
                  if (info.isPrimary) const NpPill('主出口', rounded: false),
                  if (info.hasGuaIpv6) const NpPill('双栈', rounded: false),
                ],
              ),
            ],
          ),
          if (fields.isNotEmpty) ...[
            const SizedBox(height: 12),
            Divider(color: t.border),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, c) {
                final cols = c.maxWidth >= 680 ? 3 : (c.maxWidth >= 420 ? 2 : 1);
                final w = (c.maxWidth - (cols - 1) * 14) / cols;
                return Wrap(
                  spacing: 14,
                  runSpacing: 10,
                  children: fields.map((f) {
                    return SizedBox(
                      width: w,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(f.$1, style: TextStyle(fontSize: 12, color: t.muted)),
                          const SizedBox(height: 2),
                          if (f.$3 != null)
                            NpCopyable(display: f.$2, rawToCopy: f.$3)
                          else
                            Text(f.$2, style: monoText(context, size: 12, color: t.muted)),
                        ],
                      ),
                    );
                  }).toList(),
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}

extension on String {
  String ifEmpty(String fallback) => trim().isEmpty ? fallback : this;
}

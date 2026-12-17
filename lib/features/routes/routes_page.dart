import 'package:material_ui/material_ui.dart';

import '../../core/data/reference_data.dart';
import '../../core/models/network_models.dart';
import '../../core/services/route_service.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/platform_info.dart';
import '../../core/widgets/np_components.dart';

class RoutesPage extends StatefulWidget {
  const RoutesPage({super.key});

  @override
  State<RoutesPage> createState() => _RoutesPageState();
}

class _RoutesPageState extends State<RoutesPage> {
  String _subTab = 'routes'; // routes | listening
  // Routes state
  List<RouteEntry> _routes = const [];
  String? _routeNote;
  bool _loadingRoutes = true;
  bool _showIpv6 = false;
  bool _hideNoise = true;
  String _ifaceFilter = 'all';
  final _routeSearchCtrl = TextEditingController();
  final _lookupCtrl = TextEditingController();
  RouteLookupResult? _lookupResult;
  bool _lookingUp = false;

  // Listening ports state
  List<ListeningPort> _ports = const [];
  String? _portsError;
  bool _loadingPorts = false;
  final _portSearchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadRoutes();
    if (PlatformInfo.canReadListeningPorts) {
      _loadPorts();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    final pending = ctrl.pending;
    if (ctrl.activeTab == MainTab.routes && pending?.routeQuery != null) {
      final q = ctrl.consumePending()!.routeQuery!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _subTab = 'routes';
          _lookupCtrl.text = q;
        });
        _runLookup(q);
      });
    }
  }

  @override
  void dispose() {
    _routeSearchCtrl.dispose();
    _lookupCtrl.dispose();
    _portSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadRoutes() async {
    setState(() => _loadingRoutes = true);
    final res = await RouteService.loadRoutes();
    if (!mounted) return;
    setState(() {
      _routes = res.routes;
      _routeNote = res.note;
      _loadingRoutes = false;
    });
  }

  Future<void> _loadPorts() async {
    setState(() => _loadingPorts = true);
    final res = await RouteService.loadListeningPorts();
    if (!mounted) return;
    setState(() {
      _ports = res.ports;
      _portsError = res.error;
      _loadingPorts = false;
    });
  }

  Future<void> _runLookup(String raw) async {
    final q = raw.trim();
    if (q.isEmpty) {
      showNotice(context, '请输入目标 IP 或域名');
      return;
    }
    setState(() => _lookingUp = true);
    final res = await RouteService.lookupRoute(q);
    if (!mounted) return;
    setState(() {
      _lookupResult = res;
      _lookingUp = false;
      if (res.resolvedIp != null && res.resolvedIp!.contains(':')) {
        _showIpv6 = true;
      } else if (res.resolvedIp != null) {
        _showIpv6 = false;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: '本机与路由',
              subtitle: '查询目标命中的出站路由规则，查看系统路由表与本机监听端口',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  NpSegmented<String>(
                    value: _subTab,
                    items: const [
                      ('routes', '路由规则'),
                      ('listening', '监听端口'),
                    ],
                    onChanged: (v) {
                      setState(() => _subTab = v);
                      if (v == 'listening' && _ports.isEmpty && !_loadingPorts) {
                        _loadPorts();
                      }
                    },
                  ),
                  const SizedBox(width: 8),
                  NpGhostButton(
                    label: '刷新',
                    icon: Icons.refresh_rounded,
                    onPressed: _subTab == 'routes' ? _loadRoutes : _loadPorts,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            if (_subTab == 'routes')
              _buildRoutesTab(context, medium)
            else
              _buildListeningTab(context, medium),
          ],
        );
      },
    );
  }

  Widget _buildRoutesTab(BuildContext context, bool medium) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);

    if (PlatformInfo.isIOS) {
      return Column(
        children: [
          const NpBanner(
            title: 'iOS 沙盒限制：无法读取完整系统路由表',
            message: '受苹果系统安全策略限制，App 无法枚举全部路由条目或执行 route get。以下展示当前活跃出口概要；如需完整路由表与命中查询，请使用 Windows / macOS / Android 端。',
            tone: NpTone.warn,
          ),
          const SizedBox(height: 14),
          NpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('当前活跃出口概要', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
                const SizedBox(height: 8),
                NpKeyValueRow(label: '主活跃网卡', value: ctrl.primaryInterfaceName),
                NpKeyValueRow(label: '本机 IPv4', value: ctrl.primaryIpv4 ?? '—'),
                NpKeyValueRow(
                  label: 'VPN 隧道状态',
                  value: '',
                  showDivider: false,
                  trailing: NpPill(ctrl.hasVpnTunnel ? '已检测到隧道' : '未激活', tone: ctrl.hasVpnTunnel ? NpTone.violet : NpTone.muted),
                ),
              ],
            ),
          ),
        ],
      );
    }

    final stackRoutes = _routes.where((r) => r.isIpv6 == _showIpv6).toList();
    final ifaces = <String>{'all', ...stackRoutes.map((r) => r.interfaceName)};
    if (!ifaces.contains(_ifaceFilter)) _ifaceFilter = 'all';
    final hiddenNoise = _hideNoise ? stackRoutes.where((r) => r.isNoise).length : 0;
    final q = _routeSearchCtrl.text.trim().toLowerCase();

    final visible = stackRoutes.where((r) {
      if (_hideNoise && r.isNoise) return false;
      if (_ifaceFilter != 'all' && r.interfaceName != _ifaceFilter) return false;
      if (q.isNotEmpty) {
        return '${r.destination} ${r.gateway} ${r.interfaceName} ${r.type} ${r.note ?? ""}'.toLowerCase().contains(q);
      }
      return true;
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_routeNote != null) ...[
          NpBanner(message: _routeNote!, tone: NpTone.accent),
          const SizedBox(height: 12),
        ],
        // Route lookup card
        NpCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('去哪儿走？路由命中查询', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: t.ink)),
                  const NpPill('只读安全模式', rounded: true),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _lookupCtrl,
                      style: monoText(context, size: 12),
                      onSubmitted: _runLookup,
                      decoration: const InputDecoration(hintText: '输入目标 IP 或域名，如 github.com / 223.5.5.5'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  NpCtaButton(
                    label: '查询命中',
                    loading: _lookingUp,
                    onPressed: () => _runLookup(_lookupCtrl.text),
                  ),
                ],
              ),
              if (_lookupResult != null) ...[
                const SizedBox(height: 10),
                if (_lookupResult!.error != null)
                  NpBanner(message: _lookupResult!.error!, tone: NpTone.err)
                else
                  NpCard(
                    soft: true,
                    radius: 10,
                    padding: const EdgeInsets.all(10),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        const NpPill('本机', rounded: false),
                        Text('→', style: TextStyle(color: t.muted)),
                        NpPill('命中 ${_lookupResult!.destination ?? "default"}', tone: NpTone.accent, mono: true, rounded: false),
                        Text('→', style: TextStyle(color: t.muted)),
                        NpPill(
                          _lookupResult!.isDirect ? '直连（无网关）' : '网关 ${_lookupResult!.gateway}',
                          mono: true,
                          rounded: false,
                        ),
                        Text('→', style: TextStyle(color: t.muted)),
                        NpPill(
                          '出站 ${_lookupResult!.interfaceName}',
                          tone: (_lookupResult!.interfaceName ?? '').startsWith('utun') ? NpTone.violet : NpTone.ok,
                          mono: true,
                          rounded: false,
                        ),
                        if (_lookupResult!.resolvedIp != null)
                          Text('解析 ${_lookupResult!.resolvedIp}', style: monoText(context, size: 12, color: t.muted)),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Filter bar
        Container(
          padding: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  NpSegmented<bool>(
                    value: _showIpv6,
                    items: const [(false, 'IPv4'), (true, 'IPv6')],
                    onChanged: (v) => setState(() => _showIpv6 = v),
                  ),
                  NpDropdown<String>(
                    value: _ifaceFilter,
                    height: 36,
                    items: [
                      for (final f in ifaces) (f, f == 'all' ? '网卡：全部' : f),
                    ],
                    onChanged: (v) => setState(() => _ifaceFilter = v),
                  ),
                  SizedBox(
                    width: medium ? 190 : 180,
                    child: TextField(
                      controller: _routeSearchCtrl,
                      onChanged: (_) => setState(() {}),
                      style: TextStyle(fontSize: 12, color: t.ink),
                      decoration: const InputDecoration(
                        hintText: '筛选网段或网关...',
                        contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      ),
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('隐藏噪声', style: TextStyle(fontSize: 12, color: t.muted)),
                  const SizedBox(width: 4),
                  SizedBox(
                    height: 26,
                    child: Switch(
                      value: _hideNoise,
                      onChanged: (v) => setState(() => _hideNoise = v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    hiddenNoise > 0 ? '共 ${visible.length} 条（已隐藏 $hiddenNoise）' : '共 ${visible.length} 条',
                    style: TextStyle(fontSize: 12, color: t.muted),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Route list
        NpCard(
          padding: EdgeInsets.zero,
          child: _loadingRoutes
              ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
              : visible.isEmpty
                  ? const NpEmptyState(message: '没有匹配的路由条目')
                  : ListView.separated(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: visible.length,
                      separatorBuilder: (_, _) => Divider(color: t.border),
                      itemBuilder: (_, i) {
                        final r = visible[i];
                        final isMatched = _lookupResult != null &&
                            _lookupResult!.error == null &&
                            _lookupResult!.interfaceName == r.interfaceName &&
                            (r.destination.startsWith(_lookupResult!.destination ?? '') ||
                                (_lookupResult!.destination == 'default' && r.type == '默认路由'));
                        final bg = isMatched
                            ? t.rowHighlight
                            : (r.isTunnel ? t.rowTunnel : Colors.transparent);
                        final typeTone = r.type == '默认路由'
                            ? NpTone.ok
                            : (r.isTunnel ? NpTone.violet : NpTone.muted);
                        return Container(
                          color: bg,
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                          child: medium
                              ? Row(
                                  children: [
                                    Expanded(
                                      flex: 3,
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 4,
                                            crossAxisAlignment: WrapCrossAlignment.center,
                                            children: [
                                              NpCopyable(display: r.destination),
                                              if (isMatched) const NpPill('当前命中', tone: NpTone.accent, rounded: false),
                                            ],
                                          ),
                                          if (r.note != null)
                                            Padding(
                                              padding: const EdgeInsets.only(left: 4),
                                              child: Text(r.note!, style: TextStyle(fontSize: 12, color: t.muted)),
                                            ),
                                        ],
                                      ),
                                    ),
                                    Expanded(
                                      flex: 2,
                                      child: r.isDirect
                                          ? Align(
                                              alignment: Alignment.centerLeft,
                                              child: NpPill('直连', rounded: false, tooltip: r.gateway),
                                            )
                                          : NpCopyable(display: r.gateway),
                                    ),
                                    SizedBox(
                                      width: 96,
                                      child: Text(r.interfaceName, style: monoText(context, size: 12, weight: FontWeight.w600)),
                                    ),
                                    SizedBox(width: 84, child: Align(alignment: Alignment.centerLeft, child: NpPill(r.type, tone: typeTone, rounded: false))),
                                    SizedBox(
                                      width: 88,
                                      child: Align(
                                        alignment: Alignment.centerRight,
                                        child: NpPill(r.flags, mono: true, rounded: false, tooltip: decodeRouteFlags(r.flags)),
                                      ),
                                    ),
                                  ],
                                )
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(child: NpCopyable(display: r.destination)),
                                        NpPill(r.interfaceName, mono: true, rounded: false, tone: r.isTunnel ? NpTone.violet : NpTone.muted),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 4,
                                      children: [
                                        Text(r.isDirect ? '直连' : r.gateway, style: monoText(context, size: 12, color: t.muted)),
                                        NpPill(r.type, tone: typeTone, rounded: false),
                                        if (r.flags.isNotEmpty)
                                          NpPill(r.flags, mono: true, rounded: false, tooltip: decodeRouteFlags(r.flags)),
                                      ],
                                    ),
                                  ],
                                ),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  Widget _buildListeningTab(BuildContext context, bool medium) {
    final t = NetPulseTokens.of(context);
    if (!PlatformInfo.canReadListeningPorts) {
      return const NpBanner(
        title: '仅桌面端支持',
        message: '受移动端系统沙盒限制，本机监听端口与进程查看功能仅支持 Windows / macOS / Linux。',
        tone: NpTone.accent,
      );
    }
    final q = _portSearchCtrl.text.trim().toLowerCase();
    final visible = _ports.where((p) {
      if (q.isEmpty) return true;
      return '${p.port} ${p.processName} ${p.pid} ${p.localAddress}'.toLowerCase().contains(q);
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_portsError != null) ...[
          NpBanner(message: _portsError!, tone: NpTone.warn),
          const SizedBox(height: 12),
        ],
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _portSearchCtrl,
                onChanged: (_) => setState(() {}),
                style: TextStyle(fontSize: 12, color: t.ink),
                decoration: const InputDecoration(
                  hintText: '搜索端口号、进程名或 PID（如 3000 / node / 8080）...',
                  prefixIcon: Icon(Icons.search_rounded, size: 16),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Text('共 ${visible.length} 个监听端口', style: TextStyle(fontSize: 12, color: t.muted)),
          ],
        ),
        const SizedBox(height: 12),
        NpCard(
          padding: EdgeInsets.zero,
          child: _loadingPorts
              ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
              : visible.isEmpty
                  ? const NpEmptyState(message: '未发现匹配的监听端口')
                  : ListView.separated(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: visible.length,
                      separatorBuilder: (_, _) => Divider(color: t.border),
                      itemBuilder: (_, i) {
                        final p = visible[i];
                        return Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 68,
                                child: NpPill(':${p.port}', mono: true, rounded: false, tone: p.isExposed ? NpTone.warn : NpTone.ok),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                flex: 2,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(p.processName, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                                    Text('PID ${p.pid} · ${p.protocol}', style: monoText(context, size: 12, color: t.muted)),
                                  ],
                                ),
                              ),
                              Expanded(
                                child: Text(p.localAddress, style: monoText(context, size: 12, color: t.ink2)),
                              ),
                              NpPill(
                                p.isExposed ? '全网卡暴露' : '仅本机',
                                tone: p.isExposed ? NpTone.warn : NpTone.muted,
                                rounded: false,
                              ),
                            ],
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }
}

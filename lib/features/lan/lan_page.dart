import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/data/tool_registry.dart';
import '../../core/models/network_models.dart';
import '../../core/services/lan_scanner_service.dart';
import '../../core/services/local_network_service.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/platform_info.dart';
import '../../core/utils/subnet_math.dart';
import '../../core/widgets/np_components.dart';
import 'device_detail_sheet.dart';

class LanPage extends StatefulWidget {
  const LanPage({super.key});

  @override
  State<LanPage> createState() => _LanPageState();
}

class _LanPageState extends State<LanPage> {
  final _cidrCtrl = TextEditingController(text: '192.168.1.0/24');
  final _searchCtrl = TextEditingController();
  List<String> _detectedSubnets = const [];
  Set<String> _selfIps = const {};
  String? _gateway;

  List<LanDevice> _devices = const [];
  String _filter = 'all';
  bool _scanning = false;
  bool _cancelled = false;
  double _progress = 0;
  String _stage = '';
  StreamSubscription<LanScanProgress>? _sub;

  @override
  void initState() {
    super.initState();
    _detectSubnets();
  }

  Future<void> _detectSubnets() async {
    final ifaces = await LocalNetworkService.listInterfaces();
    final subnets = <String>{};
    final self = <String>{};
    String? gw;
    for (final it in ifaces) {
      if (!it.isActive || it.isLoopback) continue;
      if (it.isPrimary && it.gateway != null) gw = it.gateway;
      for (final ip in it.ipv4) {
        self.add(ip);
        final sub = SubnetMath.calculateIpv4(ip, prefixOverride: 24);
        if (sub != null && !ip.startsWith('198.18.')) {
          subnets.add(sub.cidr);
        }
      }
    }
    if (!mounted) return;
    final list = subnets.toList();
    setState(() {
      _detectedSubnets = list;
      _selfIps = self;
      _gateway = gw;
      if (list.isNotEmpty) _cidrCtrl.text = list.first;
    });
  }

  @override
  void dispose() {
    _cancelled = true;
    _sub?.cancel();
    _cidrCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _startScan(AppController ctrl) {
    final cidr = _cidrCtrl.text.trim();
    final info = SubnetMath.calculateIpv4(cidr);
    if (info == null) {
      showNotice(context, '网段格式无效，请输入如 192.168.1.0/24');
      return;
    }
    if (info.prefix < 22) {
      showNotice(context, '网段过大（超过 /22），将自动限制前 1024 个地址');
    }
    _cancelled = false;
    setState(() {
      _scanning = true;
      _progress = 0.02;
      _stage = '准备扫描 ${info.cidr}...';
    });
    _sub?.cancel();
    _sub = LanScannerService.scanSubnet(
      cidr: info.cidr,
      selfIps: _selfIps,
      gatewayIp: _gateway ?? ctrl.primaryGateway,
      knownKeys: ctrl.knownDeviceKeys,
      concurrency: ctrl.scanConcurrency,
      isCancelled: () => _cancelled,
    ).listen((ev) {
      if (!mounted) return;
      // Preserve previously scanned ports per IP
      final oldPorts = {for (final d in _devices) d.ip: d.ports};
      final merged = ev.devices.map((d) => oldPorts[d.ip]?.isNotEmpty == true && d.ports.isEmpty ? d.copyWith(ports: oldPorts[d.ip]) : d).toList();
      setState(() {
        _progress = ev.progress;
        _stage = ev.stage;
        _devices = merged;
        if (ev.done) _scanning = false;
      });
      ctrl.updateGlobalNetworkSummary(lanCount: merged.length);
      if (ev.done && merged.isNotEmpty) {
        ctrl.rememberDevices(merged.map((d) => d.mac ?? d.ip));
      }
    });
  }

  void _stopScan() {
    _cancelled = true;
    _sub?.cancel();
    setState(() {
      _scanning = false;
      _stage = '已停止';
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final q = _searchCtrl.text.trim().toLowerCase();

    final filtered = _devices.where((d) {
      if (_filter == 'ports' && d.ports.isEmpty) return false;
      if (_filter == 'new' && !d.isNew) return false;
      if (_filter == 'v6' && (d.ipv6 == null || d.ipv6!.isEmpty)) return false;
      if (q.isNotEmpty) {
        final alias = ctrl.aliasFor(d.mac ?? d.ip);
        final hay = '${d.ip} ${d.hostname ?? ""} $alias ${d.vendor ?? ""} ${d.mac ?? ""}'.toLowerCase();
        return hay.contains(q);
      }
      return true;
    }).toList();

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: npPagePadding(c.maxWidth),
          children: [
            NpPageHeader(
              title: '局域网扫描',
              subtitle: '发现同网段在线设备与地址，点击任意行可备注、WOL 唤醒及扫描 TCP 端口',
              trailing: NpGhostButton(
                label: '更多局域网工具',
                icon: Icons.hub_outlined,
                pill: true,
                onPressed: () => ctrl.openToolboxCategory(ToolModuleIds.lan),
              ),
            ),
            const SizedBox(height: 18),
            NpCard(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _cidrCtrl,
                          style: monoText(context, size: 13),
                          onSubmitted: (_) {
                            if (!_scanning) _startScan(ctrl);
                          },
                          decoration: const InputDecoration(
                            hintText: '输入目标网段，如 192.168.1.0/24',
                            prefixIcon: Icon(Icons.lan_outlined, size: 18),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      NpCtaButton(
                        label: _scanning ? '停止' : '开始扫描',
                        icon: _scanning ? Icons.stop_rounded : Icons.radar_rounded,
                        onPressed: _scanning ? _stopScan : () => _startScan(ctrl),
                      ),
                    ],
                  ),
                  if (_detectedSubnets.length > 1) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text('检测到的网段', style: TextStyle(fontSize: 12, color: t.muted)),
                        for (final s in _detectedSubnets)
                          NpFilterChip(
                            label: s,
                            selected: _cidrCtrl.text == s,
                            mono: true,
                            onTap: () => setState(() => _cidrCtrl.text = s),
                          ),
                      ],
                    ),
                  ],
                  if (_scanning) ...[
                    const SizedBox(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(child: Text(_stage, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: t.ink))),
                        Text('${(_progress * 100).round()}%', style: monoText(context, size: 12.5, color: t.accent, weight: FontWeight.w600)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    LinearProgressIndicator(value: _progress, minHeight: 5, borderRadius: BorderRadius.circular(999)),
                  ],
                ],
              ),
            ),
            if (PlatformInfo.isAndroid) ...[
              const SizedBox(height: 12),
              const NpBanner(
                message: 'Android 11+ 系统限制：非 root 环境下已自动隐藏其他设备 MAC 地址与厂商，仍可正常发现活跃 IP、主机名与开放端口。',
                tone: NpTone.warn,
              ),
            ] else if (PlatformInfo.isIOS) ...[
              const SizedBox(height: 12),
              const NpBanner(
                message: 'iOS 本地网络沙盒模式：请允许「本地网络」权限以探测局域网主机；受系统限制无法读取 MAC 地址与厂商信息。',
                tone: NpTone.warn,
              ),
            ],
            const SizedBox(height: 20),

            // Filter bar (overflow-safe across all widths)
            Wrap(
              spacing: 12,
              runSpacing: 12,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final (k, lbl) in [
                        ('all', '全部'),
                        ('ports', '有开放端口'),
                        ('v6', '含 IPv6'),
                        ('new', '新发现'),
                      ]) ...[
                        NpFilterChip(
                          label: lbl,
                          selected: _filter == k,
                          onTap: () => setState(() => _filter = k),
                        ),
                        const SizedBox(width: 8),
                      ],
                    ],
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: medium ? 230 : 200,
                      child: TextField(
                        controller: _searchCtrl,
                        onChanged: (_) => setState(() {}),
                        style: TextStyle(fontSize: 12.5, color: t.ink),
                        decoration: const InputDecoration(
                          hintText: '搜索 IP / 主机名 / 厂商...',
                          prefixIcon: Icon(Icons.search_rounded, size: 16),
                          contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text('共 ${filtered.length} 台', style: TextStyle(fontSize: 12.5, color: t.muted)),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 14),

            // Device list
            NpCard(
              padding: EdgeInsets.zero,
              child: filtered.isEmpty
                  ? NpEmptyState(
                      icon: Icons.radar_rounded,
                      message: _devices.isEmpty
                          ? '点击右上角「开始扫描」发现局域网设备'
                          : '没有符合当前筛选条件的设备',
                      action: _devices.isEmpty
                          ? NpCtaButton(label: '立即扫描 ${_cidrCtrl.text}', onPressed: () => _startScan(ctrl))
                          : null,
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => Divider(color: t.border),
                      itemBuilder: (_, i) {
                        final d = filtered[i];
                        final alias = ctrl.aliasFor(d.mac ?? d.ip);
                        final title = alias.isNotEmpty
                            ? '$alias${d.hostname != null ? " · ${d.hostname}" : ""}'
                            : (d.hostname ?? d.ip);
                        return InkWell(
                          onTap: () => showDeviceDetail(
                            context: context,
                            device: d,
                            controller: ctrl,
                            onPortsUpdated: (ports) {
                              setState(() {
                                final idx = _devices.indexWhere((x) => x.ip == d.ip);
                                if (idx >= 0) _devices[idx] = _devices[idx].copyWith(ports: ports);
                              });
                            },
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                            child: Row(
                              children: [
                                NpSquircleIcon(icon: iconForDeviceKind(d.kind), tone: NpTone.muted, size: 40),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Wrap(
                                        spacing: 6,
                                        runSpacing: 4,
                                        crossAxisAlignment: WrapCrossAlignment.center,
                                        children: [
                                          Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                                          if (d.isGateway) const NpPill('网关', tone: NpTone.ok, rounded: false),
                                          if (d.isSelf) const NpPill('本机', tone: NpTone.accent, rounded: false),
                                          if (d.isNew) const NpPill('新发现', tone: NpTone.warn, rounded: false),
                                          if (d.ipv6 != null && d.ipv6!.isNotEmpty) const NpPill('IPv6', rounded: false),
                                        ],
                                      ),
                                      const SizedBox(height: 3),
                                      Wrap(
                                        spacing: 10,
                                        runSpacing: 2,
                                        children: [
                                          Text(d.ip, style: monoText(context, size: 12, color: t.ink2, weight: FontWeight.w500)),
                                          if (!PlatformInfo.canReadLanMac)
                                            Text('MAC 受系统限制', style: TextStyle(fontSize: 12, color: t.muted))
                                          else ...[
                                            if (d.mac != null)
                                              Text(maskMac(d.mac!, ctrl.privacyMode), style: monoText(context, size: 12, color: t.muted)),
                                            if (d.vendor != null)
                                              Text(d.vendor!, style: TextStyle(fontSize: 12, color: t.muted)),
                                          ],
                                        ],
                                      ),
                                      if (!medium && d.ports.isNotEmpty) ...[
                                        const SizedBox(height: 6),
                                        Wrap(
                                          spacing: 4,
                                          runSpacing: 4,
                                          children: [
                                            for (final pt in d.ports.take(4)) NpPill('${pt.port}', mono: true, rounded: false),
                                            if (d.ports.length > 4) Text('+${d.ports.length - 4}', style: TextStyle(fontSize: 12, color: t.muted)),
                                          ],
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                if (medium && d.ports.isNotEmpty) ...[
                                  const SizedBox(width: 12),
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      for (final pt in d.ports.take(4))
                                        Padding(
                                          padding: const EdgeInsets.only(right: 4),
                                          child: NpPill('${pt.port}', mono: true, rounded: false),
                                        ),
                                      if (d.ports.length > 4) Text('+${d.ports.length - 4}', style: TextStyle(fontSize: 12, color: t.muted)),
                                    ],
                                  ),
                                ],
                                const SizedBox(width: 12),
                                Text(
                                  d.rttMs != null ? (d.rttMs == 0 ? '<1 ms' : '${d.rttMs} ms') : '—',
                                  style: monoText(context, size: 12, color: d.rttMs != null ? t.ok : t.muted),
                                ),
                                const SizedBox(width: 4),
                                Icon(Icons.chevron_right_rounded, size: 18, color: t.muted),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

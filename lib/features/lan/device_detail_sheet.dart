import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/data/reference_data.dart';
import '../../core/models/network_models.dart';
import '../../core/services/lan_scanner_service.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/address_converter.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/platform_info.dart';
import '../../core/widgets/np_components.dart';

Future<void> showDeviceDetail({
  required BuildContext context,
  required LanDevice device,
  required AppController controller,
  required ValueChanged<List<OpenPort>> onPortsUpdated,
}) {
  final isWide = MediaQuery.of(context).size.width >= 760;
  if (isWide) {
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭设备详情',
      barrierColor: Colors.black.withValues(alpha: 0.35),
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (_, _, _) => Align(
        alignment: Alignment.centerRight,
        child: Material(
          color: NetPulseTokens.of(context).surface,
          child: SizedBox(
            width: 420,
            height: double.infinity,
            child: _DeviceDetailContent(
              device: device,
              controller: controller,
              onPortsUpdated: onPortsUpdated,
            ),
          ),
        ),
      ),
      transitionBuilder: (_, anim, _, child) => SlideTransition(
        position: Tween(begin: const Offset(1, 0), end: Offset.zero)
            .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
        child: child,
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (_, scrollCtrl) => _DeviceDetailContent(
        device: device,
        controller: controller,
        onPortsUpdated: onPortsUpdated,
        scrollController: scrollCtrl,
      ),
    ),
  );
}

class _DeviceDetailContent extends StatefulWidget {
  const _DeviceDetailContent({
    required this.device,
    required this.controller,
    required this.onPortsUpdated,
    this.scrollController,
  });

  final LanDevice device;
  final AppController controller;
  final ValueChanged<List<OpenPort>> onPortsUpdated;
  final ScrollController? scrollController;

  @override
  State<_DeviceDetailContent> createState() => _DeviceDetailContentState();
}

class _DeviceDetailContentState extends State<_DeviceDetailContent> {
  late final TextEditingController _aliasCtrl;
  final _customPortsCtrl = TextEditingController(text: '22,80,443,3000,8080');
  String _preset = 'top50';
  bool _scanning = false;
  bool _cancelled = false;
  double _progress = 0;
  late List<OpenPort> _ports;
  StreamSubscription? _sub;

  String get _aliasKey => widget.device.mac ?? widget.device.ip;

  @override
  void initState() {
    super.initState();
    _aliasCtrl = TextEditingController(text: widget.controller.aliasFor(_aliasKey));
    _ports = List.of(widget.device.ports);
  }

  @override
  void dispose() {
    _cancelled = true;
    _sub?.cancel();
    _aliasCtrl.dispose();
    _customPortsCtrl.dispose();
    super.dispose();
  }

  void _startPortScan() {
    final ports = _preset == 'custom'
        ? AddressConverter.parsePortList(_customPortsCtrl.text)
        : (kPortPresets[_preset] ?? kPortPresets['top50']!);
    if (ports.isEmpty) {
      showNotice(context, '请输入有效的端口范围（如 22,80,8000-8020）');
      return;
    }
    _cancelled = false;
    setState(() {
      _scanning = true;
      _progress = 0;
    });
    _sub?.cancel();
    _sub = LanScannerService.scanPorts(
      host: widget.device.ip,
      ports: ports,
      concurrency: widget.controller.scanConcurrency,
      isCancelled: () => _cancelled,
    ).listen((ev) {
      if (!mounted) return;
      setState(() {
        _progress = ev.progress;
        _ports = ev.openPorts;
        if (ev.done) _scanning = false;
      });
      widget.onPortsUpdated(ev.openPorts);
      if (ev.done) {
        showNotice(context, '端口扫描完成：发现 ${ev.openPorts.length} 个开放端口');
      }
    });
  }

  void _stopPortScan() {
    _cancelled = true;
    _sub?.cancel();
    setState(() => _scanning = false);
  }

  Future<void> _sendWol() async {
    final mac = widget.device.mac;
    if (mac == null || mac.isEmpty) {
      showNotice(context, '当前设备缺少 MAC 地址，无法发送 WOL 唤醒包');
      return;
    }
    final err = await LanScannerService.sendWakeOnLan(mac: mac);
    if (!mounted) return;
    showNotice(context, err ?? '已向 $mac 发送 Wake-on-LAN 魔术包');
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final d = widget.device;
    final ctrl = widget.controller;
    final displayTitle = _aliasCtrl.text.trim().isNotEmpty
        ? _aliasCtrl.text.trim()
        : (d.hostname ?? d.ip);

    return Container(
      decoration: BoxDecoration(border: Border(left: BorderSide(color: t.border))),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
            child: Row(
              children: [
                NpSquircleIcon(icon: iconForDeviceKind(d.kind), tone: NpTone.accent, size: 38),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(displayTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink)),
                      Text('${d.ip}${d.hostname != null ? " · ${d.hostname}" : ""}', style: monoText(context, size: 12, color: t.muted)),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(Icons.close_rounded, color: t.muted),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              controller: widget.scrollController,
              padding: const EdgeInsets.all(16),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: NpCtaButton(
                        label: 'Ping',
                        icon: Icons.show_chart_rounded,
                        height: 36,
                        onPressed: () {
                          Navigator.of(context).pop();
                          ctrl.jumpToProbe(ProbeMode.ping, d.ip);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: NpGhostButton(
                        label: 'TCPing',
                        pill: true,
                        onPressed: () {
                          Navigator.of(context).pop();
                          ctrl.jumpToProbe(ProbeMode.tcping, d.ip, port: _ports.isNotEmpty ? _ports.first.port : 80);
                        },
                      ),
                    ),
                    if (d.mac != null) ...[
                      const SizedBox(width: 8),
                      NpGhostButton(label: '唤醒', icon: Icons.power_settings_new_rounded, pill: true, onPressed: _sendWol),
                    ],
                  ],
                ),
                const SizedBox(height: 14),
                NpCard(
                  soft: true,
                  radius: 12,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  child: Column(
                    children: [
                      NpKeyValueRow(label: 'IPv4 地址', value: d.ip, copyValue: d.ip),
                      NpKeyValueRow(
                        label: 'IPv6 地址',
                        value: d.ipv6 != null ? maskIpv6(d.ipv6!, ctrl.privacyMode) : '未检测到',
                        copyValue: d.ipv6,
                        valueColor: d.ipv6 == null ? t.muted : null,
                      ),
                      NpKeyValueRow(
                        label: 'MAC / 厂商',
                        value: !PlatformInfo.canReadLanMac
                            ? '系统隐藏（免 root）'
                            : (d.mac != null ? '${maskMac(d.mac!, ctrl.privacyMode)}${d.vendor != null ? " · ${d.vendor}" : ""}' : '未知'),
                        copyValue: d.mac,
                        valueColor: d.mac == null ? t.muted : null,
                      ),
                      NpKeyValueRow(
                        label: '往返延迟',
                        value: d.rttMs != null ? (d.rttMs == 0 ? '<1 ms' : '${d.rttMs} ms') : '—',
                        showDivider: false,
                        valueColor: d.rttMs != null ? t.ok : t.muted,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Text('设备备注', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink)),
                const SizedBox(height: 6),
                TextField(
                  controller: _aliasCtrl,
                  onChanged: (v) {
                    ctrl.setDeviceAlias(_aliasKey, v);
                    setState(() {});
                  },
                  style: TextStyle(fontSize: 13, color: t.ink),
                  decoration: const InputDecoration(hintText: '例如：客厅主路由、书房 NAS...'),
                ),
                const SizedBox(height: 18),
                Divider(color: t.border),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('TCP 端口扫描', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
                    NpGhostButton(
                      label: _scanning ? '停止' : '开始扫描',
                      icon: _scanning ? Icons.stop_rounded : Icons.radar_rounded,
                      height: 32,
                      pill: true,
                      active: _scanning,
                      onPressed: _scanning ? _stopPortScan : _startPortScan,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final (k, lbl) in [
                      ('top50', '常用 Top 50'),
                      ('web', 'Web 服务'),
                      ('db', '数据库'),
                      ('dev', '开发调试'),
                      ('custom', '自定义'),
                    ])
                      NpFilterChip(
                        label: lbl,
                        selected: _preset == k,
                        onTap: () => setState(() => _preset = k),
                      ),
                  ],
                ),
                if (_preset == 'custom') ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: _customPortsCtrl,
                    style: monoText(context, size: 12),
                    decoration: const InputDecoration(hintText: '如 22,80,443,8000-8050'),
                  ),
                ],
                if (_scanning) ...[
                  const SizedBox(height: 10),
                  LinearProgressIndicator(value: _progress, minHeight: 5, borderRadius: BorderRadius.circular(999)),
                ],
                const SizedBox(height: 12),
                if (_ports.isEmpty)
                  NpCard(
                    soft: true,
                    radius: 12,
                    padding: const EdgeInsets.symmetric(vertical: 22),
                    child: Center(
                      child: Text(
                        _scanning ? '正在探测开放端口...' : '暂未发现开放端口，点击「开始扫描」探测',
                        style: TextStyle(fontSize: 12, color: t.muted),
                      ),
                    ),
                  )
                else
                  ..._ports.map((pt) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: NpCard(
                          radius: 12,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                          child: Row(
                            children: [
                              NpPill('${pt.port}', tone: NpTone.ok, mono: true, rounded: false),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(pt.service, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                                    if (pt.banner != null && pt.banner!.isNotEmpty)
                                      Text(pt.banner!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: t.muted)),
                                  ],
                                ),
                              ),
                              if (pt.port == 22)
                                Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: NpGhostButton(
                                    label: 'SSH',
                                    height: 28,
                                    onPressed: () => copyWithToast(context, 'ssh root@${d.ip}'),
                                  ),
                                ),
                              if (pt.port == 80 || pt.port == 443 || pt.port == 8080 || pt.port == 5000)
                                Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: NpGhostButton(
                                    label: '打开',
                                    height: 28,
                                    onPressed: () {
                                      final scheme = pt.port == 443 ? 'https' : 'http';
                                      launchUrl(Uri.parse('$scheme://${d.ip}:${pt.port}'), mode: LaunchMode.externalApplication);
                                    },
                                  ),
                                ),
                              NpGhostButton(
                                label: 'TCPing',
                                height: 28,
                                onPressed: () {
                                  Navigator.of(context).pop();
                                  ctrl.jumpToProbe(ProbeMode.tcping, d.ip, port: pt.port);
                                },
                              ),
                            ],
                          ),
                        ),
                      )),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/data/reference_data.dart';
import '../../../core/models/batch2_models.dart';
import '../../../core/models/network_models.dart';
import '../../../core/services/lan_scanner_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/address_converter.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/subnet_math.dart';
import '../../../core/widgets/np_components.dart';

class PortScanPage extends StatefulWidget {
  const PortScanPage({super.key});

  @override
  State<PortScanPage> createState() => _PortScanPageState();
}

class _PortScanPageState extends State<PortScanPage> {
  String _mode = 'host'; // host | subnet
  final _hostCtrl = TextEditingController(text: '127.0.0.1');
  final _portsCtrl = TextEditingController(text: '22,80,443,3000,5000,8080');
  final _cidrCtrl = TextEditingController(text: '192.168.1.0/24');
  final _subnetPortsCtrl = TextEditingController(text: '22,80,443,3389,5000');
  String _preset = 'top50';
  bool _grabBanner = true;

  bool _scanning = false;
  bool _cancelled = false;
  double _progress = 0;
  List<OpenPort> _hostResults = const [];
  List<SubnetPortHit> _subnetResults = const [];
  StreamSubscription? _sub;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    if (_cidrCtrl.text == '192.168.1.0/24' && ctrl.primaryIpv4 != null) {
      final sub = SubnetMath.calculateIpv4(ctrl.primaryIpv4!, prefixOverride: 24);
      if (sub != null) _cidrCtrl.text = sub.cidr;
    }
    final pending = ctrl.pending;
    if (pending?.toolInput != null) {
      final raw = ctrl.consumePending()!.toolInput!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          if (raw.contains('/')) {
            _mode = 'subnet';
            _cidrCtrl.text = raw;
          } else {
            _mode = 'host';
            _hostCtrl.text = AddressConverter.parseHostPort(raw).host;
          }
        });
      });
    }
  }

  @override
  void dispose() {
    _cancelled = true;
    _sub?.cancel();
    _hostCtrl.dispose();
    _portsCtrl.dispose();
    _cidrCtrl.dispose();
    _subnetPortsCtrl.dispose();
    super.dispose();
  }

  void _start(AppController ctrl) {
    _cancelled = false;
    _sub?.cancel();
    if (_mode == 'host') {
      final host = AddressConverter.parseHostPort(_hostCtrl.text).host;
      if (host.isEmpty) {
        showNotice(context, '请输入目标 IP 或域名');
        return;
      }
      final ports = _preset == 'custom'
          ? AddressConverter.parsePortList(_portsCtrl.text, maxCount: 2000)
          : (kPortPresets[_preset] ?? kPortPresets['top50']!);
      if (ports.isEmpty) {
        showNotice(context, '请输入有效端口（如 22,80,8000-8050）');
        return;
      }
      setState(() {
        _scanning = true;
        _progress = 0;
        _hostResults = const [];
      });
      _sub = LanScannerService.scanPorts(
        host: host,
        ports: ports,
        concurrency: ctrl.scanConcurrency,
        grabBanner: _grabBanner,
        isCancelled: () => _cancelled,
      ).listen((ev) {
        if (!mounted) return;
        setState(() {
          _progress = ev.progress;
          _hostResults = ev.openPorts;
          if (ev.done) _scanning = false;
        });
      });
    } else {
      final info = SubnetMath.calculateIpv4(_cidrCtrl.text);
      if (info == null) {
        showNotice(context, '请输入有效的 CIDR 网段（如 192.168.1.0/24）');
        return;
      }
      final ports = AddressConverter.parsePortList(_subnetPortsCtrl.text, maxCount: 10);
      if (ports.isEmpty) {
        showNotice(context, '请输入 1–10 个目标端口');
        return;
      }
      setState(() {
        _scanning = true;
        _progress = 0;
        _subnetResults = const [];
      });
      _sub = LanScannerService.scanSubnetPorts(
        cidr: info.cidr,
        ports: ports,
        concurrency: ctrl.scanConcurrency,
        isCancelled: () => _cancelled,
      ).listen((ev) {
        if (!mounted) return;
        setState(() {
          _progress = ev.progress;
          _subnetResults = ev.hits;
          if (ev.done) _scanning = false;
        });
      });
    }
  }

  void _stop() {
    _cancelled = true;
    _sub?.cancel();
    setState(() => _scanning = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: '独立端口扫描',
              subtitle: '支持单机多端口 TCP Connect 扫描，以及整网段快速查找指定开放端口（最多 512 主机 × 10 端口）',
              onBack: ctrl.closeActiveTool,
              trailing: const NpPill('免 root TCP', tone: NpTone.ok),
            ),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: NpSegmented<String>(
                  value: _mode,
                  items: const [
                    ('host', '单机端口扫描'),
                    ('subnet', '网段端口发现'),
                  ],
                  onChanged: (v) {
                    if (_scanning) _stop();
                    setState(() => _mode = v);
                  },
                ),
              ),
            ),
            const SizedBox(height: 14),
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_mode == 'host') ...[
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _hostCtrl,
                            style: monoText(context, size: 13),
                            decoration: const InputDecoration(hintText: '目标 IP 或域名'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        NpCtaButton(
                          label: _scanning ? '停止' : '开始扫描',
                          icon: _scanning ? Icons.stop_rounded : Icons.radar_rounded,
                          onPressed: _scanning ? _stop : () => _start(ctrl),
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
                          ('web', 'Web'),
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
                      const SizedBox(height: 10),
                      TextField(
                        controller: _portsCtrl,
                        style: monoText(context, size: 12),
                        decoration: const InputDecoration(hintText: '如 22,80,443,8000-8100（最多 2000 端口）'),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Checkbox(value: _grabBanner, onChanged: (v) => setState(() => _grabBanner = v ?? true)),
                        Expanded(
                          child: Text('抓取常见服务 Banner (SSH / HTTP Server)', style: TextStyle(fontSize: 12, color: t.ink2)),
                        ),
                      ],
                    ),
                  ] else ...[
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _cidrCtrl,
                            style: monoText(context, size: 13),
                            decoration: const InputDecoration(hintText: '网段 CIDR，如 192.168.1.0/24'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        NpCtaButton(
                          label: _scanning ? '停止' : '开始发现',
                          icon: _scanning ? Icons.stop_rounded : Icons.radar_rounded,
                          onPressed: _scanning ? _stop : () => _start(ctrl),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _subnetPortsCtrl,
                      style: monoText(context, size: 12),
                      decoration: const InputDecoration(hintText: '目标端口（最多 10 个），如 22,80,443,3389,5000'),
                    ),
                  ],
                  if (_scanning) ...[
                    const SizedBox(height: 12),
                    LinearProgressIndicator(value: _progress, minHeight: 5, borderRadius: BorderRadius.circular(999)),
                    const SizedBox(height: 4),
                    Text('进度 ${(_progress * 100).round()}%', style: monoText(context, size: 12, color: t.muted)),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),
            if (_mode == 'host') ...[
              NpSectionHeader(title: '开放端口', subtitle: '共 ${_hostResults.length} 个'),
              const SizedBox(height: 10),
              NpCard(
                padding: EdgeInsets.zero,
                child: _hostResults.isEmpty
                    ? NpEmptyState(message: _scanning ? '正在探测...' : '点击「开始扫描」查看开放端口')
                    : ListView.separated(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: _hostResults.length,
                        separatorBuilder: (_, _) => Divider(color: t.border),
                        itemBuilder: (_, i) {
                          final pt = _hostResults[i];
                          return ListTile(
                            leading: NpPill('${pt.port}', tone: NpTone.ok, mono: true, rounded: false),
                            title: Text(pt.service, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                            subtitle: Text(
                              [if (pt.banner != null) pt.banner!, if (pt.rttMs != null) '${pt.rttMs} ms'].join(' · '),
                              style: TextStyle(fontSize: 12, color: t.muted),
                            ),
                            trailing: NpGhostButton(
                              label: 'TCPing',
                              height: 30,
                              onPressed: () => ctrl.jumpToProbe(ProbeMode.tcping, _hostCtrl.text.trim(), port: pt.port),
                            ),
                          );
                        },
                      ),
              ),
            ] else ...[
              NpSectionHeader(title: '命中主机', subtitle: '共 ${_subnetResults.length} 条'),
              const SizedBox(height: 10),
              NpCard(
                padding: EdgeInsets.zero,
                child: _subnetResults.isEmpty
                    ? NpEmptyState(message: _scanning ? '正在扫描网段...' : '点击「开始发现」查找网段内开放指定端口的主机')
                    : ListView.separated(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: _subnetResults.length,
                        separatorBuilder: (_, _) => Divider(color: t.border),
                        itemBuilder: (_, i) {
                          final h = _subnetResults[i];
                          return ListTile(
                            leading: NpPill('${h.port}', tone: NpTone.ok, mono: true, rounded: false),
                            title: NpCopyable(display: '${h.ip}:${h.port}'),
                            subtitle: Text('${h.service}${h.rttMs != null ? " · ${h.rttMs} ms" : ""}', style: TextStyle(fontSize: 12, color: t.muted)),
                            trailing: Wrap(
                              spacing: 6,
                              children: [
                                if (h.port == 22)
                                  NpGhostButton(label: 'SSH', height: 28, onPressed: () => copyWithToast(context, 'ssh root@${h.ip}')),
                                if (h.port == 80 || h.port == 443 || h.port == 8080 || h.port == 5000)
                                  NpGhostButton(
                                    label: '打开',
                                    height: 28,
                                    onPressed: () => launchUrl(
                                      Uri.parse('${h.port == 443 ? "https" : "http"}://${h.ip}:${h.port}'),
                                      mode: LaunchMode.externalApplication,
                                    ),
                                  ),
                                NpGhostButton(
                                  label: 'TCPing',
                                  height: 28,
                                  onPressed: () => ctrl.jumpToProbe(ProbeMode.tcping, h.ip, port: h.port),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          ],
        );
      },
    );
  }
}

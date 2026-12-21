import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/ops_models.dart';
import '../../../core/services/local_network_service.dart';
import '../../../core/services/twamp_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/platform_info.dart';
import '../../../core/widgets/np_components.dart';

class TwampPage extends StatefulWidget {
  const TwampPage({super.key});

  @override
  State<TwampPage> createState() => _TwampPageState();
}

class _TwampPageState extends State<TwampPage> {
  String _role = 'sender'; // sender | reflector
  final _hostCtrl = TextEditingController();
  final _portCtrl = TextEditingController(text: '862');
  final _refPortCtrl = TextEditingController(text: '8620');
  int _count = 20;
  int _intervalMs = 250;

  bool _running = false;
  bool _cancelled = false;
  List<TwampSample> _samples = const [];
  TwampSummary? _summary;
  String? _error;
  StreamSubscription<({List<TwampSample> samples, TwampSummary summary, bool done, String? error})>? _sub;

  TwampReflector? _reflector;
  List<String> _localIps = const [];

  @override
  void initState() {
    super.initState();
    _loadLocalIps();
  }

  Future<void> _loadLocalIps() async {
    try {
      final ifaces = await LocalNetworkService.listInterfaces();
      final ips = ifaces
          .where((i) => i.isActive && !i.isLoopback && !i.isTunnel)
          .expand((i) => i.ipv4)
          .toList();
      if (mounted) setState(() => _localIps = ips);
    } catch (_) {}
  }

  @override
  void dispose() {
    _cancelled = true;
    _sub?.cancel();
    _reflector?.close();
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _refPortCtrl.dispose();
    super.dispose();
  }

  void _start() {
    _cancelled = false;
    _sub?.cancel();
    final port = (int.tryParse(_portCtrl.text.trim()) ?? 862).clamp(1, 65535);
    setState(() {
      _running = true;
      _samples = const [];
      _summary = null;
      _error = null;
    });
    _sub = TwampService.runProbe(
      rawHost: _hostCtrl.text,
      port: port,
      count: _count,
      interval: Duration(milliseconds: _intervalMs),
      isCancelled: () => _cancelled,
    ).listen((ev) {
      if (!mounted) return;
      setState(() {
        _samples = ev.samples;
        _summary = ev.summary;
        _error = ev.error;
        if (ev.done) _running = false;
      });
    }, onDone: () {
      if (mounted) setState(() => _running = false);
    });
  }

  void _stop() {
    _cancelled = true;
    _sub?.cancel();
    setState(() => _running = false);
  }

  Future<void> _toggleReflector() async {
    if (_reflector != null) {
      _reflector!.close();
      setState(() => _reflector = null);
      return;
    }
    final port = (int.tryParse(_refPortCtrl.text.trim()) ?? 8620).clamp(1, 65535);
    try {
      final r = await TwampReflector.start(port: port);
      if (mounted) {
        setState(() => _reflector = r);
      } else {
        r.close();
      }
    } catch (e) {
      if (mounted) showNotice(context, '启动 TWAMP-Light 反射端失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final refPort = int.tryParse(_refPortCtrl.text.trim()) ?? 8620;
    final sum = _summary;

    return LayoutBuilder(
      builder: (context, c) => ListView(
        padding: npPagePadding(c.maxWidth),
        children: [
          NpPageHeader(
            title: 'TWAMP-Light 探测',
            subtitle: 'RFC 5357 简化无认证 UDP 双向延迟与抖动探测，扣除反射端处理耗时；可对接华为/华三/思科/Juniper 或另一台 NetPulse 反射端',
            onBack: ctrl.closeActiveTool,
          ),
          const SizedBox(height: 14),
          NpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: NpSegmented<String>(
                    value: _role,
                    items: const [('sender', '发起端 (Sender)'), ('reflector', '反射端 (Reflector)')],
                    onChanged: (v) {
                      if (_running) _stop();
                      setState(() => _role = v);
                    },
                  ),
                ),
                const SizedBox(height: 12),
                if (_role == 'reflector') ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SizedBox(
                        width: 110,
                        child: TextField(
                          controller: _refPortCtrl,
                          enabled: _reflector == null,
                          keyboardType: TextInputType.number,
                          style: monoText(context, size: 13),
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(labelText: 'UDP 端口', hintText: '8620'),
                        ),
                      ),
                      NpCtaButton(
                        label: _reflector == null ? '启动反射端' : '停止反射端',
                        icon: _reflector == null ? Icons.play_arrow_rounded : Icons.stop_rounded,
                        height: 36,
                        onPressed: _toggleReflector,
                      ),
                      if (_reflector != null)
                        NpGhostButton(label: '刷新计数', height: 36, onPressed: () => setState(() {})),
                    ],
                  ),
                  if (refPort < 1024 && (PlatformInfo.isMacOS || PlatformInfo.isLinux || PlatformInfo.isAndroid)) ...[
                    const SizedBox(height: 6),
                    Text('提示：非 root 绑定 UDP 862 可能失败，同网互测建议使用 8620 等高位端口。', style: TextStyle(fontSize: 12, color: t.warn)),
                  ],
                  if (_reflector != null) ...[
                    const SizedBox(height: 10),
                    NpBanner(
                      title: '反射端已监听 UDP :${_reflector!.port}',
                      message: '已反射报文：${_reflector!.reflectedCount} · 在另一台 NetPulse 的「发起端」填入下方地址即可测试。',
                      tone: NpTone.ok,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final ip in _localIps)
                          InkWell(
                            onTap: () => copyWithToast(context, ip),
                            child: NpPill('$ip:${_reflector!.port}', mono: true, tone: NpTone.accent, rounded: false),
                          ),
                      ],
                    ),
                  ],
                ] else ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SizedBox(
                        width: 220,
                        child: TextField(
                          controller: _hostCtrl,
                          enabled: !_running,
                          style: monoText(context, size: 13),
                          decoration: const InputDecoration(labelText: '反射端 IP / 域名', hintText: '如 10.0.0.1'),
                        ),
                      ),
                      SizedBox(
                        width: 86,
                        child: TextField(
                          controller: _portCtrl,
                          enabled: !_running,
                          keyboardType: TextInputType.number,
                          style: monoText(context, size: 13),
                          decoration: const InputDecoration(labelText: '端口', hintText: '862'),
                        ),
                      ),
                      NpDropdown<int>(
                        value: _count,
                        height: 36,
                        items: const [(10, '10 包'), (20, '20 包'), (50, '50 包'), (100, '100 包')],
                        onChanged: (v) => setState(() => _count = v),
                      ),
                      NpDropdown<int>(
                        value: _intervalMs,
                        height: 36,
                        items: const [(100, '间隔 100ms'), (250, '间隔 250ms'), (500, '间隔 500ms'), (1000, '间隔 1s')],
                        onChanged: (v) => setState(() => _intervalMs = v),
                      ),
                      NpCtaButton(
                        label: _running ? '停止' : '开始探测',
                        icon: _running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                        height: 36,
                        onPressed: _running ? _stop : _start,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '说明：需对端显式开启 TWAMP-Light Responder（默认 UDP 862，部分厂商常用 50000+）；单向时延仅在两端 NTP/PTP 时钟同步时具绝对参考意义，RTT 不受时钟偏差影响。',
                    style: TextStyle(fontSize: 11.5, color: t.muted),
                  ),
                ],
              ],
            ),
          ),
          if (_role == 'sender') ...[
            const SizedBox(height: 12),
            if (_error != null) ...[
              NpBanner(message: _error!, tone: NpTone.err),
              const SizedBox(height: 10),
            ],
            if (sum != null) ...[
              NpCard(
                child: Wrap(
                  spacing: 18,
                  runSpacing: 10,
                  alignment: WrapAlignment.spaceAround,
                  children: [
                    _Metric('已发 / 已收', '${sum.sent} / ${sum.received}'),
                    _Metric('丢包率', '${sum.lossPercent.toStringAsFixed(1)}%', color: sum.lossPercent > 0 ? t.err : t.ok),
                    _Metric('平均 RTT', sum.avgRttMs != null ? '${sum.avgRttMs!.toStringAsFixed(2)} ms' : '—', color: t.accent),
                    _Metric('最小 / 最大', sum.minRttMs != null ? '${sum.minRttMs!.toStringAsFixed(2)} / ${sum.maxRttMs!.toStringAsFixed(2)} ms' : '—'),
                    _Metric('抖动', sum.jitterMs != null ? '${sum.jitterMs!.toStringAsFixed(2)} ms' : '—'),
                    _Metric('反射处理', sum.avgReflectorProcMs != null ? '${sum.avgReflectorProcMs!.toStringAsFixed(2)} ms' : '—'),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
            NpCard(
              padding: EdgeInsets.zero,
              child: _samples.isEmpty
                  ? const NpEmptyState(icon: Icons.compare_arrows_rounded, message: '输入已启用 TWAMP-Light 反射端的设备地址后开始探测')
                  : SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        headingRowHeight: 32,
                        dataRowMinHeight: 30,
                        dataRowMaxHeight: 34,
                        columnSpacing: 18,
                        columns: const [
                          DataColumn(label: Text('#'), numeric: true),
                          DataColumn(label: Text('状态')),
                          DataColumn(label: Text('RTT (ms)'), numeric: true),
                          DataColumn(label: Text('反射处理 (ms)'), numeric: true),
                          DataColumn(label: Text('去程估计 (ms)'), numeric: true),
                          DataColumn(label: Text('回程估计 (ms)'), numeric: true),
                        ],
                        rows: _samples.reversed.map((s) {
                          return DataRow(cells: [
                            DataCell(Text('${s.seq}', style: monoText(context, size: 12))),
                            DataCell(NpPill(s.ok ? 'OK' : (s.message ?? '超时'), tone: s.ok ? NpTone.ok : NpTone.err, rounded: false)),
                            DataCell(Text(s.rttMs?.toStringAsFixed(2) ?? '—', style: monoText(context, size: 12, weight: FontWeight.w600))),
                            DataCell(Text(s.reflectorProcMs?.toStringAsFixed(2) ?? '—', style: monoText(context, size: 12))),
                            DataCell(Text(s.forwardEstMs?.toStringAsFixed(2) ?? '—', style: monoText(context, size: 12, color: t.muted))),
                            DataCell(Text(s.reverseEstMs?.toStringAsFixed(2) ?? '—', style: monoText(context, size: 12, color: t.muted))),
                          ]);
                        }).toList(),
                      ),
                    ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric(this.label, this.value, {this.color});
  final String label;
  final String value;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Column(
      children: [
        Text(label, style: TextStyle(fontSize: 12, color: t.muted)),
        const SizedBox(height: 3),
        Text(value, style: monoText(context, size: 14, weight: FontWeight.w700, color: color ?? t.ink)),
      ],
    );
  }
}

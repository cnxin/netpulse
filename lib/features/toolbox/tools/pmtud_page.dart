import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/neteng_models.dart';
import '../../../core/services/pmtud_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class PmtudPage extends StatefulWidget {
  const PmtudPage({super.key});

  @override
  State<PmtudPage> createState() => _PmtudPageState();
}

class _PmtudPageState extends State<PmtudPage> {
  final _hostCtrl = TextEditingController(text: '223.5.5.5');
  bool _ipv6 = false;
  bool _jumbo = false;
  bool _running = false;
  bool _cancelled = false;
  PmtudResult? _result;
  StreamSubscription<PmtudResult>? _sub;

  @override
  void dispose() {
    _cancelled = true;
    _sub?.cancel();
    _hostCtrl.dispose();
    super.dispose();
  }

  void _start() {
    _cancelled = false;
    _sub?.cancel();
    setState(() {
      _running = true;
      _result = null;
    });
    _sub = PmtudService.discover(
      rawHost: _hostCtrl.text,
      isIpv6: _ipv6,
      includeJumbo: _jumbo,
      isCancelled: () => _cancelled,
    ).listen((ev) {
      if (!mounted) return;
      setState(() {
        _result = ev;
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

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final res = _result;

    return LayoutBuilder(
      builder: (context, c) => ListView(
        padding: npPagePadding(c.maxWidth),
        children: [
          NpPageHeader(
            title: '路径 MTU / 巨型帧探测',
            subtitle: '通过系统 ping 不分片 (DF) 标志二分查找真实路径 MTU，排查隧道与交换机 MTU 黑洞',
            onBack: ctrl.closeActiveTool,
          ),
          const SizedBox(height: 14),
          NpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _hostCtrl,
                        style: monoText(context, size: 13),
                        onSubmitted: (_) {
                          if (!_running) _start();
                        },
                        decoration: const InputDecoration(
                          hintText: '输入目标 IP 或域名，如 223.5.5.5 / 192.168.1.1',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    NpCtaButton(
                      label: _running ? '停止' : '开始探测',
                      icon: _running ? Icons.stop_rounded : Icons.straighten_rounded,
                      onPressed: _running ? _stop : _start,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: NpSegmented<bool>(
                        value: _jumbo,
                        items: const [(false, '标准 1500'), (true, '巨型帧 9000')],
                        onChanged: (v) => setState(() => _jumbo = v),
                      ),
                    ),
                    NpDropdown<bool>(
                      value: _ipv6,
                      height: 34,
                      items: const [(false, 'IPv4'), (true, 'IPv6')],
                      onChanged: (v) => setState(() => _ipv6 = v),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (res?.error != null) ...[
            const SizedBox(height: 12),
            NpBanner(message: res!.error!, tone: NpTone.warn),
          ],
          if (res?.mtu != null) ...[
            const SizedBox(height: 12),
            NpCard(
              color: t.okSoft,
              borderColor: t.okBorder,
              child: Wrap(
                spacing: 24,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('探测到的最大路径 MTU', style: TextStyle(fontSize: 12, color: t.muted)),
                      const SizedBox(height: 2),
                      Text(
                        '${res!.mtu} Bytes',
                        style: monoText(context, size: 28, weight: FontWeight.w800, color: t.ok),
                      ),
                      if (res.hint != null)
                        Text(res.hint!, style: TextStyle(fontSize: 12.5, color: t.ink2)),
                    ],
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      NpPill('建议 TCP MSS: ${res.mss}', tone: NpTone.accent, mono: true),
                      const SizedBox(height: 6),
                      Text(
                        '最大 ICMP 载荷: ${res.mtu! - (res.isIpv6 ? 48 : 28)} B · 共 ${res.steps.length} 次二分',
                        style: monoText(context, size: 11.5, color: t.muted),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),
          NpSectionHeader(
            title: '二分探测记录',
            subtitle: res == null ? '等待开始' : '目标 ${res.host} · ${res.isIpv6 ? "IPv6 (头48B)" : "IPv4 (头28B)"}',
            trailing: res != null && res.steps.isNotEmpty
                ? NpGhostButton(
                    label: '复制结果',
                    height: 30,
                    onPressed: () {
                      final lines = [
                        '#\tMTU(B)\t载荷(B)\t状态\tRTT(ms)\t说明',
                        for (var i = 0; i < res.steps.length; i++)
                          '${i + 1}\t${res.steps[i].mtuBytes}\t${res.steps[i].payloadBytes}\t'
                              '${res.steps[i].ok ? "OK" : "FAIL"}\t${res.steps[i].rttMs?.toStringAsFixed(1) ?? "—"}\t${res.steps[i].detail ?? ""}',
                      ];
                      copyWithToast(context, lines.join('\n'), label: '已复制 MTU 探测记录');
                    },
                  )
                : null,
          ),
          const SizedBox(height: 8),
          NpCard(
            padding: EdgeInsets.zero,
            child: res == null || res.steps.isEmpty
                ? NpEmptyState(
                    icon: Icons.straighten_rounded,
                    message: _running ? '正在发送初始 64 字节探测包...' : '点击「开始探测」自动二分查找路径 MTU',
                  )
                : ListView.separated(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: res.steps.length,
                    separatorBuilder: (_, _) => Divider(height: 1, color: t.border),
                    itemBuilder: (_, i) {
                      final s = res.steps[i];
                      return Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 28,
                              child: Text('${i + 1}', style: monoText(context, size: 12, color: t.muted)),
                            ),
                            Expanded(
                              child: Text(
                                'MTU ${s.mtuBytes} B  (payload ${s.payloadBytes} B)',
                                style: monoText(context, size: 12.5, weight: FontWeight.w600),
                              ),
                            ),
                            NpPill(
                              s.ok ? '通过' : (s.detail ?? '失败'),
                              tone: s.ok ? NpTone.ok : NpTone.warn,
                              rounded: false,
                            ),
                            const SizedBox(width: 10),
                            SizedBox(
                              width: 62,
                              child: Text(
                                s.rttMs != null ? '${s.rttMs!.toStringAsFixed(1)} ms' : '—',
                                textAlign: TextAlign.right,
                                style: monoText(context, size: 12, color: t.ink2),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

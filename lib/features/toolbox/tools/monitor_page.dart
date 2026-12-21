import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/batch3_models.dart';
import '../../../core/models/network_models.dart';
import '../../../core/services/probe_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class MonitorPage extends StatefulWidget {
  const MonitorPage({super.key});

  @override
  State<MonitorPage> createState() => _MonitorPageState();
}

class _MonitorPageState extends State<MonitorPage> {
  int _intervalSec = 10;
  bool _running = false;
  Timer? _timer;
  final Map<String, MonitorState> _states = {};
  final List<MonitorEvent> _events = [];

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _start(AppController ctrl) {
    if (ctrl.monitorTargets.where((t) => t.enabled).isEmpty) {
      showNotice(context, '请先添加并启用至少一个监控目标');
      return;
    }
    _timer?.cancel();
    setState(() => _running = true);
    _poll(ctrl);
    _timer = Timer.periodic(Duration(seconds: _intervalSec), (_) => _poll(ctrl));
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    if (mounted) setState(() => _running = false);
  }

  Future<void> _poll(AppController ctrl) async {
    final targets = ctrl.monitorTargets.where((t) => t.enabled).toList();
    await Future.wait(targets.map((target) async {
      final prev = _states[target.id] ?? const MonitorState();
      final sample = target.mode == ProbeMode.tcping
          ? await ProbeService.tcpingOnce(seq: prev.totalChecks + 1, host: target.host, port: target.port)
          : await ProbeService.pingOnce(seq: prev.totalChecks + 1, host: target.host);
      if (!mounted) return;

      final wasOk = prev.status == ProbeStatus.ok;
      final isOk = sample.status == ProbeStatus.ok;
      final hist = [...prev.history, sample.status];
      if (hist.length > 24) hist.removeAt(0);

      String? notice;
      setState(() {
        _states[target.id] = MonitorState(
          status: sample.status,
          lastRttMs: sample.rttMs,
          totalChecks: prev.totalChecks + 1,
          failedChecks: prev.failedChecks + (isOk ? 0 : 1),
          history: hist,
          lastChecked: sample.timestamp,
        );
        if (prev.status != null && wasOk != isOk) {
          final ev = MonitorEvent(
            timestamp: sample.timestamp,
            targetName: target.name,
            isDown: !isOk,
            message: isOk
                ? '已恢复在线 (${sample.rttMs?.toStringAsFixed(1) ?? "—"} ms)'
                : '检测到掉线（${sample.message ?? sample.status.name}）',
          );
          _events.insert(0, ev);
          if (_events.length > 50) _events.removeLast();
          notice = '${isOk ? "恢复" : "告警"}：${target.name} ${ev.message}';
        }
      });
      if (notice != null) showNotice(context, notice!);
    }));
  }

  Future<void> _addTargetDialog(AppController ctrl) async {
    final nameCtrl = TextEditingController();
    final hostCtrl = TextEditingController();
    final portCtrl = TextEditingController(text: '443');
    var mode = ProbeMode.ping;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('新增监控目标'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: nameCtrl, decoration: const InputDecoration(hintText: '名称（如：书房 NAS）')),
              const SizedBox(height: 8),
              NpSegmented<ProbeMode>(
                value: mode,
                items: const [(ProbeMode.ping, 'Ping'), (ProbeMode.tcping, 'TCPing')],
                onChanged: (v) => setDlg(() => mode = v),
              ),
              const SizedBox(height: 8),
              TextField(controller: hostCtrl, style: monoText(ctx, size: 12), decoration: const InputDecoration(hintText: '主机 / IP')),
              if (mode == ProbeMode.tcping) ...[
                const SizedBox(height: 8),
                TextField(controller: portCtrl, keyboardType: TextInputType.number, style: monoText(ctx, size: 12), decoration: const InputDecoration(hintText: '端口，如 443')),
              ],
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            NpCtaButton(
              label: '添加',
              height: 36,
              onPressed: () {
                final h = hostCtrl.text.trim();
                if (h.isEmpty) return;
                ctrl.saveMonitorTarget(MonitorTarget(
                  id: DateTime.now().microsecondsSinceEpoch.toString(),
                  name: nameCtrl.text.trim().isEmpty ? h : nameCtrl.text.trim(),
                  host: h,
                  mode: mode,
                  port: int.tryParse(portCtrl.text.trim()) ?? 443,
                ));
                Navigator.pop(ctx);
              },
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    hostCtrl.dispose();
    portCtrl.dispose();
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
              title: '定时掉线监控',
              subtitle: '周期性巡检目标可用率并记录状态变更告警（页面打开期间运行）',
              onBack: ctrl.closeActiveTool,
              trailing: Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  NpDropdown<int>(
                    value: _intervalSec,
                    height: 38,
                    items: const [(5, '每 5 秒'), (10, '每 10 秒'), (30, '每 30 秒'), (60, '每 60 秒')],
                    onChanged: (v) {
                      setState(() => _intervalSec = v);
                      if (_running) _start(ctrl);
                    },
                  ),
                  NpGhostButton(label: '新增', icon: Icons.add_rounded, height: 38, pill: true, onPressed: () => _addTargetDialog(ctrl)),
                  NpCtaButton(
                    label: _running ? '停止监控' : '开始监控',
                    icon: _running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                    height: 38,
                    onPressed: _running ? _stop : () => _start(ctrl),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            if (ctrl.monitorTargets.isEmpty)
              NpCard(
                child: NpEmptyState(
                  message: '暂无监控目标，点击「新增」添加需要巡检的主机或端口',
                  action: NpCtaButton(label: '新增目标', onPressed: () => _addTargetDialog(ctrl)),
                ),
              )
            else
              ...ctrl.monitorTargets.map((target) {
                final st = _states[target.id] ?? const MonitorState();
                final tone = st.status == null
                    ? NpTone.muted
                    : (st.status == ProbeStatus.ok ? NpTone.ok : NpTone.err);
                final label = st.status == null
                    ? '待检'
                    : (st.status == ProbeStatus.ok ? '在线' : '掉线');
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: NpCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 6,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Text(target.name, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
                                      NpPill(label, tone: tone, dot: st.status == ProbeStatus.ok),
                                      NpPill(target.mode.name.toUpperCase(), mono: true, rounded: false),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${target.displayEndpoint}  ·  可用率 ${st.uptimePercent.toStringAsFixed(1)}%  ·  ${st.totalChecks} 次 (${st.failedChecks} 失败)',
                                    style: monoText(context, size: 12, color: t.muted),
                                  ),
                                ],
                              ),
                            ),
                            if (st.lastRttMs != null)
                              Text('${st.lastRttMs!.toStringAsFixed(1)} ms', style: monoText(context, size: 13, weight: FontWeight.w700, color: t.ok)),
                            IconButton(
                              icon: Icon(Icons.delete_outline_rounded, size: 18, color: t.muted),
                              onPressed: () => ctrl.deleteMonitorTarget(target.id),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        // 24-bar Uptime-Kuma-style sparkline
                        Row(
                          children: List.generate(24, (i) {
                            final idx = i - (24 - st.history.length);
                            Color barColor = t.surface2;
                            if (idx >= 0) {
                              final s = st.history[idx];
                              barColor = s == ProbeStatus.ok
                                  ? t.ok
                                  : (s == ProbeStatus.rst ? t.warn : t.err);
                            }
                            return Expanded(
                              child: Container(
                                height: 18,
                                margin: const EdgeInsets.symmetric(horizontal: 1.5),
                                decoration: BoxDecoration(color: barColor, borderRadius: BorderRadius.circular(3)),
                              ),
                            );
                          }),
                        ),
                      ],
                    ),
                  ),
                );
              }),

            if (_events.isNotEmpty) ...[
              const SizedBox(height: 14),
              NpSectionHeader(
                title: '状态变更告警日志',
                subtitle: '共 ${_events.length} 条',
                trailing: InkWell(
                  onTap: () => setState(() => _events.clear()),
                  child: Text('清空', style: TextStyle(fontSize: 12, color: t.muted)),
                ),
              ),
              const SizedBox(height: 8),
              NpCard(
                padding: EdgeInsets.zero,
                child: ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: _events.length,
                  separatorBuilder: (_, _) => Divider(color: t.border),
                  itemBuilder: (_, i) {
                    final ev = _events[i];
                    return ListTile(
                      dense: true,
                      leading: NpPill(ev.isDown ? '掉线' : '恢复', tone: ev.isDown ? NpTone.err : NpTone.ok, rounded: false),
                      title: Text('${ev.targetName} — ${ev.message}', style: TextStyle(fontSize: 12, color: t.ink)),
                      trailing: Text(formatTimeHms(ev.timestamp), style: monoText(context, size: 12, color: t.muted)),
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

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/batch3_models.dart';
import '../../../core/models/network_models.dart';
import '../../../core/services/credential_vault.dart';
import '../../../core/services/monitor_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/platform_info.dart';
import '../../../core/widgets/np_components.dart';

class MonitorPage extends StatefulWidget {
  const MonitorPage({super.key});

  @override
  State<MonitorPage> createState() => _MonitorPageState();
}

class _MonitorPageState extends State<MonitorPage> {
  final _webhookCtrl = TextEditingController();
  bool _showAlertSettings = false;
  bool _testingWebhook = false;
  bool _syncedWebhook = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_syncedWebhook) {
      _syncedWebhook = true;
      _webhookCtrl.text = AppScope.of(context).monitor.webhookUrl;
    }
  }

  @override
  void dispose() {
    _webhookCtrl.dispose();
    super.dispose();
  }

  void _start(AppController ctrl) {
    final err = ctrl.monitor.start(() => ctrl.monitorTargets);
    if (err != null) {
      showNotice(context, err);
    } else {
      showNotice(context, '已开启后台定时监控（切换页面仍会持续运行）');
    }
  }

  void _stop(AppController ctrl) {
    ctrl.monitor.stop();
    showNotice(context, '已停止后台定时监控');
  }

  Future<void> _editTargetDialog(AppController ctrl, {MonitorTarget? initial}) async {
    final nameCtrl = TextEditingController(text: initial?.name ?? '');
    final hostCtrl = TextEditingController(text: initial?.host ?? '');
    final portCtrl = TextEditingController(text: '${initial?.port ?? 443}');
    var mode = initial?.mode ?? ProbeMode.ping;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(initial == null ? '新增监控目标' : '编辑监控目标'),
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
              label: initial == null ? '添加' : '保存',
              height: 36,
              onPressed: () {
                final h = hostCtrl.text.trim();
                if (h.isEmpty) return;
                ctrl.saveMonitorTarget(MonitorTarget(
                  id: initial?.id ?? DateTime.now().microsecondsSinceEpoch.toString(),
                  name: nameCtrl.text.trim().isEmpty ? h : nameCtrl.text.trim(),
                  host: h,
                  mode: mode,
                  port: (int.tryParse(portCtrl.text.trim()) ?? 443).clamp(1, 65535),
                  enabled: initial?.enabled ?? true,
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

  Future<void> _saveWebhook(MonitorService monitor) async {
    final err = monitor.setWebhookUrl(_webhookCtrl.text);
    if (err != null) {
      showNotice(context, err);
      return;
    }
    final unlocked = CredentialVault.instance.isUnlocked;
    showNotice(
      context,
      monitor.webhookUrl.isEmpty
          ? '已清空 Webhook 告警地址'
          : (unlocked ? 'Webhook 已加密保存至凭据库' : 'Webhook 已生效（仅本次会话，解锁凭据库可加密持久化）'),
    );
  }

  Future<void> _testWebhook(MonitorService monitor) async {
    final err = monitor.setWebhookUrl(_webhookCtrl.text);
    if (err != null) {
      showNotice(context, err);
      return;
    }
    setState(() => _testingWebhook = true);
    final res = await monitor.sendTestWebhook();
    if (mounted) {
      setState(() => _testingWebhook = false);
      showNotice(context, res.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final monitor = ctrl.monitor;

    return ListenableBuilder(
      listenable: monitor,
      builder: (context, _) {
        final running = monitor.running;
        final events = monitor.events;

        return LayoutBuilder(
          builder: (context, c) {
            final medium = c.maxWidth >= 560;
            return ListView(
              padding: EdgeInsets.all(medium ? 24 : 14),
              children: [
                NpPageHeader(
                  title: '定时掉线监控',
                  subtitle: running
                      ? '后台持续运行中（切换页面不中断，顶部状态栏实时提示告警）'
                      : '周期性 Ping/TCPing 巡检可用率、状态条记录与桌面/Webhook 告警',
                  onBack: ctrl.closeActiveTool,
                  trailing: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      NpDropdown<int>(
                        value: monitor.intervalSec,
                        height: 38,
                        items: const [(5, '每 5 秒'), (10, '每 10 秒'), (30, '每 30 秒'), (60, '每 60 秒')],
                        onChanged: (v) => unawaited(monitor.setIntervalSec(v)),
                      ),
                      NpGhostButton(
                        label: '告警设置',
                        icon: Icons.notifications_active_outlined,
                        height: 38,
                        pill: true,
                        onPressed: () => setState(() => _showAlertSettings = !_showAlertSettings),
                      ),
                      NpGhostButton(
                        label: '新增',
                        icon: Icons.add_rounded,
                        height: 38,
                        pill: true,
                        onPressed: () => _editTargetDialog(ctrl),
                      ),
                      NpCtaButton(
                        label: running ? '停止监控' : '开始监控',
                        icon: running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                        height: 38,
                        onPressed: running ? () => _stop(ctrl) : () => _start(ctrl),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                if (running) ...[
                  NpBanner(
                    tone: monitor.downCount > 0 ? NpTone.err : NpTone.ok,
                    title: monitor.downCount > 0
                        ? '后台监控中 · 检测到 ${monitor.downCount} 个目标掉线'
                        : '后台监控运行中 · ${monitor.upCount} 个目标在线（每 ${monitor.intervalSec}s 巡检）',
                    message: '离开本页或使用终端/诊断等工具时监控仍持续执行，状态变更将自动写入下方告警日志。',
                    action: NpGhostButton(
                      label: '立即巡检',
                      icon: Icons.refresh_rounded,
                      height: 30,
                      onPressed: monitor.polling ? null : () => unawaited(monitor.pollNow()),
                    ),
                  ),
                  const SizedBox(height: 14),
                ],

                if (_showAlertSettings) ...[
                  NpCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.notifications_none_rounded, size: 17, color: t.accent),
                            const SizedBox(width: 8),
                            Text('通知与 Webhook 告警设置', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (PlatformInfo.isDesktop)
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            title: Text('桌面系统通知推送', style: TextStyle(fontSize: 13, color: t.ink)),
                            subtitle: Text('目标掉线或恢复在线时发送系统原生通知弹窗', style: TextStyle(fontSize: 11.5, color: t.muted)),
                            value: monitor.desktopNotify,
                            onChanged: (v) => unawaited(monitor.setDesktopNotify(v)),
                          ),
                        const SizedBox(height: 6),
                        Text('Webhook 告警地址（可选，自动适配飞书 / 钉钉 / 企业微信 / 通用 JSON）', style: TextStyle(fontSize: 12, color: t.ink2)),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _webhookCtrl,
                                style: monoText(context, size: 12),
                                decoration: const InputDecoration(
                                  hintText: 'https://open.feishu.cn/open-apis/bot/v2/hook/...',
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            NpGhostButton(
                              label: '保存',
                              height: 36,
                              onPressed: () => unawaited(_saveWebhook(monitor)),
                            ),
                            const SizedBox(width: 6),
                            NpGhostButton(
                              label: _testingWebhook ? '发送中…' : '测试推送',
                              height: 36,
                              onPressed: _testingWebhook ? null : () => unawaited(_testWebhook(monitor)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          monitor.lastWebhookStatus ??
                              '安全边界：Webhook 地址常含机器人 Token，仅在加密凭据库解锁时加密落盘，未解锁时仅存当前会话内存。',
                          style: TextStyle(fontSize: 11.5, color: t.muted),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                ],

                if (ctrl.monitorTargets.isEmpty)
                  NpCard(
                    child: NpEmptyState(
                      message: '暂无监控目标，点击「新增」添加需要巡检的主机或端口',
                      action: NpCtaButton(label: '新增目标', onPressed: () => _editTargetDialog(ctrl)),
                    ),
                  )
                else
                  ...ctrl.monitorTargets.map((target) {
                    final st = monitor.stateOf(target.id);
                    final tone = !target.enabled
                        ? NpTone.muted
                        : st.status == null
                            ? NpTone.muted
                            : (st.status == ProbeStatus.ok ? NpTone.ok : NpTone.err);
                    final label = !target.enabled
                        ? '已暂停'
                        : st.status == null
                            ? '待检'
                            : (st.status == ProbeStatus.ok ? '在线' : '掉线');
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Opacity(
                        opacity: target.enabled ? 1.0 : 0.65,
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
                                            NpPill(label, tone: tone, dot: target.enabled && st.status == ProbeStatus.ok),
                                            NpPill(target.mode.name.toUpperCase(), mono: true, rounded: false),
                                          ],
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '${maskIpInText(target.displayEndpoint, ctrl.privacyMode)}  ·  可用率 ${st.uptimePercent.toStringAsFixed(1)}%  ·  ${st.totalChecks} 次 (${st.failedChecks} 失败)',
                                          style: monoText(context, size: 12, color: t.muted),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (st.lastRttMs != null)
                                    Padding(
                                      padding: const EdgeInsets.only(right: 6),
                                      child: Text('${st.lastRttMs!.toStringAsFixed(1)} ms', style: monoText(context, size: 13, weight: FontWeight.w700, color: t.ok)),
                                    ),
                                  Switch(
                                    value: target.enabled,
                                    onChanged: (v) => ctrl.saveMonitorTarget(target.copyWith(enabled: v)),
                                  ),
                                  IconButton(
                                    tooltip: '编辑',
                                    icon: Icon(Icons.edit_outlined, size: 18, color: t.muted),
                                    onPressed: () => _editTargetDialog(ctrl, initial: target),
                                  ),
                                  IconButton(
                                    tooltip: '删除',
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
                      ),
                    );
                  }),

                if (events.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  NpSectionHeader(
                    title: '状态变更告警日志（已持久保存）',
                    subtitle: '共 ${events.length} 条',
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        InkWell(
                          onTap: () => copyWithToast(
                            context,
                            monitor.exportEventsCsv(privacyMode: ctrl.privacyMode),
                            label: '已复制告警日志 CSV（共 ${events.length} 条）',
                          ),
                          child: Text('复制 CSV', style: TextStyle(fontSize: 12, color: t.accent)),
                        ),
                        const SizedBox(width: 12),
                        InkWell(
                          onTap: () => unawaited(monitor.clearEvents()),
                          child: Text('清空', style: TextStyle(fontSize: 12, color: t.muted)),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  NpCard(
                    padding: EdgeInsets.zero,
                    child: ListView.separated(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: events.length,
                      separatorBuilder: (_, _) => Divider(color: t.border),
                      itemBuilder: (_, i) {
                        final ev = events[i];
                        return ListTile(
                          dense: true,
                          leading: NpPill(ev.isDown ? '掉线' : '恢复', tone: ev.isDown ? NpTone.err : NpTone.ok, rounded: false),
                          title: Text(
                            '${ev.targetName} — ${maskIpInText(ev.message, ctrl.privacyMode)}',
                            style: TextStyle(fontSize: 12, color: t.ink),
                          ),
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
      },
    );
  }
}

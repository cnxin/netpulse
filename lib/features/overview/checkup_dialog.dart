import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/models/network_models.dart';
import '../../core/services/checkup_service.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_tokens.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/np_components.dart';

Future<void> showCheckupDialog(BuildContext context, AppController controller) {
  return showDialog<void>(
    context: context,
    builder: (_) => _CheckupDialog(controller: controller),
  );
}

class _CheckupDialog extends StatefulWidget {
  const _CheckupDialog({required this.controller});
  final AppController controller;

  @override
  State<_CheckupDialog> createState() => _CheckupDialogState();
}

class _CheckupDialogState extends State<_CheckupDialog> {
  StreamSubscription<List<CheckupItem>>? _sub;
  List<CheckupItem> _items = const [];
  bool _running = true;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    _sub?.cancel();
    setState(() => _running = true);
    _sub = CheckupService.run(
      offlineMode: widget.controller.offlineMode,
      v6ProbeUrl: widget.controller.v6ProbeUrl,
    ).listen(
      (data) {
        if (mounted) setState(() => _items = data);
      },
      onDone: () {
        if (mounted) setState(() => _running = false);
      },
      onError: (_) {
        if (mounted) setState(() => _running = false);
      },
    );
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      const NpSquircleIcon(icon: Icons.health_and_safety_outlined, tone: NpTone.ok, size: 36),
                      const SizedBox(width: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('一键综合网络体检', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink)),
                          Text(_running ? '正在依次检测链路与协议栈...' : '体检完成，可一键复制 Markdown 报告', style: TextStyle(fontSize: 12, color: t.muted)),
                        ],
                      ),
                    ],
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, color: t.muted),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              ..._items.map((it) {
                final tone = toneForStep(it.status);
                final (_, fg, _) = toneColors(t, tone);
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: NpCard(
                    soft: true,
                    radius: 12,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: it.status == StepStatus.pending && _running
                              ? SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: t.accent),
                                )
                              : Icon(
                                  switch (it.status) {
                                    StepStatus.ok => Icons.check_circle_rounded,
                                    StepStatus.warn => Icons.warning_amber_rounded,
                                    StepStatus.fail => Icons.cancel_rounded,
                                    _ => Icons.remove_circle_outline_rounded,
                                  },
                                  size: 18,
                                  color: fg,
                                ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(it.title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                              const SizedBox(height: 2),
                              Text(it.detail, style: TextStyle(fontSize: 12, color: t.ink2, height: 1.35)),
                            ],
                          ),
                        ),
                        if (it.durationMs != null) ...[
                          const SizedBox(width: 8),
                          NpPill('${it.durationMs} ms', mono: true, rounded: false),
                        ],
                      ],
                    ),
                  ),
                );
              }),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  NpGhostButton(label: '重新体检', onPressed: _running ? null : _start, pill: true),
                  const SizedBox(width: 8),
                  NpCtaButton(
                    label: widget.controller.privacyMode ? '复制脱敏报告' : '复制报告',
                    icon: Icons.copy_rounded,
                    height: 36,
                    onPressed: _items.isEmpty
                        ? null
                        : () {
                            final md = CheckupService.toMarkdown(
                              _items,
                              maskPrivacy: widget.controller.privacyMode,
                            );
                            copyWithToast(context, md, label: '已复制 Markdown 体检报告');
                          },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

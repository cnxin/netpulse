import 'package:material_ui/material_ui.dart';

import '../../../core/models/neteng_models.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/neteng_utils.dart';
import '../../../core/widgets/np_components.dart';

class ConfigDiffPage extends StatefulWidget {
  const ConfigDiffPage({super.key});

  @override
  State<ConfigDiffPage> createState() => _ConfigDiffPageState();
}

class _ConfigDiffPageState extends State<ConfigDiffPage> {
  final _beforeCtrl = TextEditingController(
    text: '# Before change\ninterface GigabitEthernet0/0/1\n description Uplink-Old\n port link-type trunk\n port trunk allow-pass vlan 10 20\n mtu 1500\n#',
  );
  final _afterCtrl = TextEditingController(
    text: '# After change\ninterface GigabitEthernet0/0/1\n description Uplink-Core-01\n port link-type trunk\n port trunk allow-pass vlan 10 20 30\n mtu 9000\n#',
  );
  bool _ignoreBlank = true;
  bool _ignoreComments = false;
  bool _onlyChanges = false;
  bool _consumedInitial = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_consumedInitial) return;
    _consumedInitial = true;
    final ctrl = AppScope.of(context);
    if (ctrl.stagedDiffBefore != null) {
      _beforeCtrl.text = ctrl.stagedDiffBefore!;
      ctrl.stagedDiffBefore = null;
    }
    if (ctrl.stagedDiffAfter != null) {
      _afterCtrl.text = ctrl.stagedDiffAfter!;
      ctrl.stagedDiffAfter = null;
    }
  }

  @override
  void dispose() {
    _beforeCtrl.dispose();
    _afterCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final diff = NetengUtils.diffConfigs(
      _beforeCtrl.text,
      _afterCtrl.text,
      ignoreBlank: _ignoreBlank,
      ignoreComments: _ignoreComments,
    );
    final visible = _onlyChanges
        ? diff.lines.where((l) => l.kind != DiffKind.equal).toList()
        : diff.lines;

    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 720;
        final editors = [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('变更前配置 (Before)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink2)),
                const SizedBox(height: 6),
                TextField(
                  controller: _beforeCtrl,
                  maxLines: 8,
                  style: monoText(context, size: 12),
                  onChanged: (_) => setState(() {}),
                ),
              ],
            ),
          ),
          SizedBox(width: wide ? 12 : 0, height: wide ? 0 : 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('变更后配置 (After)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink2)),
                const SizedBox(height: 6),
                TextField(
                  controller: _afterCtrl,
                  maxLines: 8,
                  style: monoText(context, size: 12),
                  onChanged: (_) => setState(() {}),
                ),
              ],
            ),
          ),
        ];

        return ListView(
          padding: npPagePadding(c.maxWidth),
          children: [
            NpPageHeader(
              title: '配置文本 Diff',
              subtitle: '离线对比交换机 / 路由器 / 防火墙 / Nginx 变更前后配置，支持忽略注释与空行',
              onBack: ctrl.closeActiveTool,
              trailing: NpGhostButton(
                label: '复制 Unified Diff',
                icon: Icons.copy_rounded,
                onPressed: () => copyWithToast(
                  context,
                  NetengUtils.formatUnifiedDiff(diff.lines),
                  label: '已复制 Diff 结果',
                ),
              ),
            ),
            const SizedBox(height: 14),
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (wide)
                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: editors)
                  else
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('变更前配置 (Before)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink2)),
                        const SizedBox(height: 6),
                        TextField(controller: _beforeCtrl, maxLines: 6, style: monoText(context, size: 12), onChanged: (_) => setState(() {})),
                        const SizedBox(height: 12),
                        Text('变更后配置 (After)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink2)),
                        const SizedBox(height: 6),
                        TextField(controller: _afterCtrl, maxLines: 6, style: monoText(context, size: 12), onChanged: (_) => setState(() {})),
                      ],
                    ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      NpFilterChip(label: '忽略空行', selected: _ignoreBlank, onTap: () => setState(() => _ignoreBlank = !_ignoreBlank)),
                      NpFilterChip(label: '忽略注释 (! / # / //)', selected: _ignoreComments, onTap: () => setState(() => _ignoreComments = !_ignoreComments)),
                      NpFilterChip(label: '仅看差异行', selected: _onlyChanges, onTap: () => setState(() => _onlyChanges = !_onlyChanges)),
                      NpPill('+${diff.added} 新增', tone: NpTone.ok, mono: true),
                      NpPill('-${diff.removed} 删除', tone: NpTone.err, mono: true),
                      NpPill('${diff.unchanged} 相同', mono: true),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            NpCard(
              padding: EdgeInsets.zero,
              child: visible.isEmpty
                  ? const NpEmptyState(icon: Icons.check_circle_outline_rounded, message: '两份配置完全一致（无差异）')
                  : ListView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: visible.length.clamp(0, 1000),
                      itemBuilder: (_, i) {
                        final l = visible[i];
                        final bg = switch (l.kind) {
                          DiffKind.added => t.okSoft,
                          DiffKind.removed => t.errSoft,
                          DiffKind.equal => Colors.transparent,
                        };
                        final fg = switch (l.kind) {
                          DiffKind.added => t.ok,
                          DiffKind.removed => t.err,
                          DiffKind.equal => t.muted,
                        };
                        final sign = switch (l.kind) {
                          DiffKind.added => '+',
                          DiffKind.removed => '-',
                          DiffKind.equal => ' ',
                        };
                        return Container(
                          color: bg,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 32,
                                child: Text('${l.leftLine ?? ""}', style: monoText(context, size: 11, color: t.muted)),
                              ),
                              SizedBox(
                                width: 32,
                                child: Text('${l.rightLine ?? ""}', style: monoText(context, size: 11, color: t.muted)),
                              ),
                              SizedBox(
                                width: 16,
                                child: Text(sign, style: monoText(context, size: 12, weight: FontWeight.w700, color: fg)),
                              ),
                              Expanded(
                                child: SelectableText(
                                  l.text.isEmpty ? ' ' : l.text,
                                  style: monoText(context, size: 12, color: t.ink),
                                ),
                              ),
                            ],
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

import 'package:material_ui/material_ui.dart';

import '../../../core/data/vendor_cli_data.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/widgets/np_components.dart';

class VendorCliPage extends StatefulWidget {
  const VendorCliPage({super.key});

  @override
  State<VendorCliPage> createState() => _VendorCliPageState();
}

class _VendorCliPageState extends State<VendorCliPage> {
  final _searchCtrl = TextEditingController();
  String _category = '全部';
  final Set<String> _selectedVendors = {'cisco', 'huawei', 'h3c', 'linux'};

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final q = _searchCtrl.text.trim().toLowerCase();
    final filtered = kVendorCliEntries.where((e) {
      if (_category != '全部' && e.category != _category) return false;
      if (q.isEmpty) return true;
      if (e.task.toLowerCase().contains(q) || e.category.toLowerCase().contains(q)) {
        return true;
      }
      return e.commands.values.any((c) => c.toLowerCase().contains(q));
    }).toList();
    final activeVendors = kCliVendors.where((v) => _selectedVendors.contains(v.$1)).toList();

    return LayoutBuilder(
      builder: (context, c) => ListView(
        padding: npPagePadding(c.maxWidth),
        children: [
          NpPageHeader(
            title: '多厂商 CLI 命令对照',
            subtitle: 'Cisco / Huawei / H3C / Ruijie / Juniper / Linux 高频网工命令离线速查，点击命令即可复制',
            onBack: ctrl.closeActiveTool,
          ),
          const SizedBox(height: 14),
          NpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _searchCtrl,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search_rounded, size: 18),
                    hintText: '搜索任务或命令，如 光模块 / lldp / bgp / mac / transceiver / 分页...',
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final cat in kCliCategories)
                      NpFilterChip(
                        label: cat,
                        selected: _category == cat,
                        onTap: () => setState(() => _category = cat),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('对比厂商：', style: TextStyle(fontSize: 12, color: t.muted)),
                    for (final (id, label) in kCliVendors)
                      NpFilterChip(
                        label: label,
                        selected: _selectedVendors.contains(id),
                        onTap: () {
                          setState(() {
                            if (_selectedVendors.contains(id) && _selectedVendors.length > 1) {
                              _selectedVendors.remove(id);
                            } else {
                              _selectedVendors.add(id);
                            }
                          });
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (filtered.isEmpty)
            const NpCard(child: NpEmptyState(icon: Icons.terminal_rounded, message: '未找到匹配的命令'))
          else
            for (final entry in filtered) ...[
              NpCard(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(entry.task, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
                        NpPill(entry.category, rounded: false),
                      ],
                    ),
                    if (entry.note != null) ...[
                      const SizedBox(height: 4),
                      Text(entry.note!, style: TextStyle(fontSize: 11.5, color: t.warn)),
                    ],
                    const SizedBox(height: 8),
                    for (final (vid, vlabel) in activeVendors)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 124,
                              child: Text(vlabel, style: TextStyle(fontSize: 12, color: t.muted, fontWeight: FontWeight.w600)),
                            ),
                            Expanded(
                              child: NpCopyable(
                                display: entry.commands[vid] ?? '—',
                                maxLines: 2,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
        ],
      ),
    );
  }
}

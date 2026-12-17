import 'package:material_ui/material_ui.dart';

import '../../../core/data/reference_data.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/widgets/np_components.dart';

class ReferencePage extends StatefulWidget {
  const ReferencePage({super.key});

  @override
  State<ReferencePage> createState() => _ReferencePageState();
}

class _ReferencePageState extends State<ReferencePage> {
  String _tab = 'ports'; // ports | http | cidr
  final _searchCtrl = TextEditingController();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    final pending = ctrl.pending;
    if (pending?.toolInput != null) {
      final raw = ctrl.consumePending()!.toolInput!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _searchCtrl.text = raw);
      });
    }
  }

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

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: '端口与协议速查',
              subtitle: '离线秒搜常用端口、HTTP 状态码与保留/私有 CIDR 网段',
              onBack: ctrl.closeActiveTool,
              trailing: const NpPill('纯离线', tone: NpTone.ok),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                NpSegmented<String>(
                  value: _tab,
                  items: const [
                    ('ports', '常用端口'),
                    ('http', 'HTTP 状态码'),
                    ('cidr', '保留网段'),
                  ],
                  onChanged: (v) => setState(() => _tab = v),
                ),
                SizedBox(
                  width: medium ? 260 : double.infinity,
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (_) => setState(() {}),
                    style: TextStyle(fontSize: 12, color: t.ink),
                    decoration: const InputDecoration(
                      hintText: '搜索端口号、服务、状态码或网段...',
                      prefixIcon: Icon(Icons.search_rounded, size: 16),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            NpCard(
              padding: EdgeInsets.zero,
              child: switch (_tab) {
                'ports' => _buildPorts(context, q),
                'http' => _buildHttp(context, q),
                _ => _buildCidrs(context, q),
              },
            ),
          ],
        );
      },
    );
  }

  Widget _buildPorts(BuildContext context, String q) {
    final t = NetPulseTokens.of(context);
    final list = kCommonPorts.where((p) {
      if (q.isEmpty) return true;
      return '${p.port} ${p.name} ${p.desc} ${p.category} ${p.proto}'.toLowerCase().contains(q);
    }).toList();
    if (list.isEmpty) return const NpEmptyState(message: '无匹配端口');
    return ListView.separated(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: list.length,
      separatorBuilder: (_, _) => Divider(color: t.border),
      itemBuilder: (_, i) {
        final p = list[i];
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              SizedBox(
                width: 68,
                child: NpCopyable(
                  display: '${p.port}',
                  style: monoText(context, size: 13, weight: FontWeight.w700, color: t.accent),
                ),
              ),
              SizedBox(width: 72, child: NpPill(p.proto, mono: true, rounded: false)),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(p.name, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                    Text(p.desc, style: TextStyle(fontSize: 12, color: t.muted)),
                  ],
                ),
              ),
              NpPill(p.category, rounded: false),
            ],
          ),
        );
      },
    );
  }

  Widget _buildHttp(BuildContext context, String q) {
    final t = NetPulseTokens.of(context);
    final list = kHttpStatuses.where((s) {
      if (q.isEmpty) return true;
      return '${s.code} ${s.name} ${s.desc} ${s.group}'.toLowerCase().contains(q);
    }).toList();
    if (list.isEmpty) return const NpEmptyState(message: '无匹配状态码');
    return ListView.separated(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: list.length,
      separatorBuilder: (_, _) => Divider(color: t.border),
      itemBuilder: (_, i) {
        final s = list[i];
        final tone = switch (s.group) {
          '2xx' => NpTone.ok,
          '3xx' => NpTone.accent,
          '4xx' => NpTone.warn,
          '5xx' => NpTone.err,
          _ => NpTone.muted,
        };
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              NpPill('${s.code}', tone: tone, mono: true, rounded: false),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(s.name, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                    Text(s.desc, style: TextStyle(fontSize: 12, color: t.muted)),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCidrs(BuildContext context, String q) {
    final t = NetPulseTokens.of(context);
    final list = kReservedCidrs.where((c) {
      if (q.isEmpty) return true;
      return '${c.cidr} ${c.name} ${c.desc}'.toLowerCase().contains(q);
    }).toList();
    if (list.isEmpty) return const NpEmptyState(message: '无匹配网段');
    return ListView.separated(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: list.length,
      separatorBuilder: (_, _) => Divider(color: t.border),
      itemBuilder: (_, i) {
        final c = list[i];
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              SizedBox(width: 160, child: NpCopyable(display: c.cidr)),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(c.name, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                    Text(c.desc, style: TextStyle(fontSize: 12, color: t.muted)),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

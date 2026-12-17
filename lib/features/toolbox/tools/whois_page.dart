import 'package:material_ui/material_ui.dart';

import '../../../core/data/reference_data.dart';
import '../../../core/models/network_models.dart';
import '../../../core/services/whois_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class WhoisPage extends StatefulWidget {
  const WhoisPage({super.key});

  @override
  State<WhoisPage> createState() => _WhoisPageState();
}

class _WhoisPageState extends State<WhoisPage> {
  final _ctrl = TextEditingController(text: 'example.com');
  bool _loading = false;
  WhoisResult? _res;
  bool _showRaw = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.of(context);
    final pending = app.pending;
    if (pending?.toolInput != null) {
      final raw = app.consumePending()!.toolInput!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _ctrl.text = raw);
        _query();
      });
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _query() async {
    final app = AppScope.of(context);
    if (app.offlineMode) {
      showNotice(context, '当前处于纯离线模式，请先关闭');
      return;
    }
    setState(() => _loading = true);
    final r = await WhoisService.query(_ctrl.text);
    if (!mounted) return;
    setState(() {
      _res = r;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final app = AppScope.of(context);
    final r = _res;

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: 'WHOIS / RDAP 查询',
              subtitle: '优先通过标准化 RDAP 获取域名或 IP 注册信息，自动回退传统 WHOIS (TCP 43)',
              onBack: app.closeActiveTool,
              trailing: const NpPill('联网'),
            ),
            const SizedBox(height: 16),
            NpCard(
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ctrl,
                      style: monoText(context, size: 13),
                      onSubmitted: (_) => _query(),
                      decoration: const InputDecoration(hintText: '输入主域名或 IP，如 github.com / 8.8.8.8'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  NpCtaButton(label: '查询', loading: _loading, onPressed: _query),
                ],
              ),
            ),
            if (r != null) ...[
              const SizedBox(height: 14),
              if (r.error != null)
                NpBanner(message: r.error!, tone: NpTone.err)
              else ...[
                NpCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          NpCopyable(display: r.query, style: monoText(context, size: 15, weight: FontWeight.w800)),
                          NpPill(r.source),
                        ],
                      ),
                      const SizedBox(height: 8),
                      NpKeyValueRow(label: '注册商 / 组织', value: r.registrar ?? '—', mono: false),
                      NpKeyValueRow(label: '注册时间', value: r.createdDate ?? '—'),
                      NpKeyValueRow(label: '最近更新', value: r.updatedDate ?? '—'),
                      NpKeyValueRow(label: '到期时间', value: r.expiryDate ?? '—'),
                      if (r.nameservers.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Text('DNS 服务器 (NS)', style: TextStyle(fontSize: 12, color: t.muted)),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: r.nameservers.map((n) => NpPill(n, mono: true, rounded: false)).toList(),
                        ),
                      ],
                      if (r.statuses.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text('域名状态', style: TextStyle(fontSize: 12, color: t.muted)),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: r.statuses.map((s) {
                            final norm = s.replaceAll(' ', '').toLowerCase();
                            final zh = kDomainStatusZh[norm];
                            return NpPill(zh != null ? '$zh ($s)' : s, rounded: false, tone: NpTone.accent);
                          }).toList(),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                NpCard(
                  padding: EdgeInsets.zero,
                  child: Column(
                    children: [
                      InkWell(
                        onTap: () => setState(() => _showRaw = !_showRaw),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text('原始响应内容', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                              Row(
                                children: [
                                  InkWell(
                                    onTap: () => copyWithToast(context, r.raw, label: '已复制原始响应'),
                                    child: Text('复制', style: TextStyle(fontSize: 12, color: t.accent)),
                                  ),
                                  const SizedBox(width: 8),
                                  Icon(_showRaw ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: t.muted),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_showRaw)
                        Container(
                          width: double.infinity,
                          constraints: const BoxConstraints(maxHeight: 300),
                          color: t.logBg,
                          padding: const EdgeInsets.all(12),
                          child: SingleChildScrollView(
                            child: SelectableText(r.raw, style: monoText(context, size: 12, color: t.ink2)),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ],
        );
      },
    );
  }
}

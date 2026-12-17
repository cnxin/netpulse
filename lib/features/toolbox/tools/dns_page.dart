import 'package:material_ui/material_ui.dart';

import '../../../core/models/network_models.dart';
import '../../../core/services/dns_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class DnsPage extends StatefulWidget {
  const DnsPage({super.key});

  @override
  State<DnsPage> createState() => _DnsPageState();
}

class _DnsPageState extends State<DnsPage> {
  final _hostCtrl = TextEditingController(text: 'github.com');
  String _type = 'A';
  bool _loading = false;
  List<DnsResolverResult> _results = const [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    final pending = ctrl.pending;
    if (pending?.toolInput != null) {
      final raw = ctrl.consumePending()!.toolInput!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _hostCtrl.text = raw);
        _query();
      });
    }
  }

  @override
  void dispose() {
    _hostCtrl.dispose();
    super.dispose();
  }

  Future<void> _query() async {
    final ctrl = AppScope.of(context);
    if (ctrl.offlineMode) {
      showNotice(context, '当前处于纯离线模式，请先关闭');
      return;
    }
    if (_hostCtrl.text.trim().isEmpty) {
      showNotice(context, '请输入域名');
      return;
    }
    setState(() => _loading = true);
    final res = await DnsService.queryAll(rawHost: _hostCtrl.text, recordType: _type);
    if (!mounted) return;
    setState(() {
      _results = res;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);

    // Check if non-empty resolvers return differing answer sets
    final sets = _results
        .where((r) => r.error == null && r.answers.isNotEmpty)
        .map((r) => r.normalizedData)
        .toList();
    var hasDiff = false;
    for (var i = 1; i < sets.length; i++) {
      if (sets[i].length != sets.first.length || !sets[i].containsAll(sets.first)) {
        hasDiff = true;
        break;
      }
    }

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: 'DNS 多源解析对比',
              subtitle: '并发查询系统默认 DNS 与阿里 / 腾讯 / Cloudflare / Google DoH，快速发现分流或差异',
              onBack: ctrl.closeActiveTool,
              trailing: const NpPill('联网'),
            ),
            const SizedBox(height: 16),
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
                          onSubmitted: (_) => _query(),
                          decoration: const InputDecoration(hintText: '输入域名，如 github.com / baidu.com'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      NpCtaButton(label: '并发查询', loading: _loading, onPressed: _query),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final rt in DnsService.recordTypes)
                        NpFilterChip(
                          label: rt,
                          selected: _type == rt,
                          mono: true,
                          onTap: () => setState(() => _type = rt),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            if (_results.isNotEmpty) ...[
              const SizedBox(height: 14),
              if (sets.length > 1) ...[
                NpBanner(
                  message: hasDiff
                      ? '不同 DNS 返回的解析结果存在差异（常见于 CDN 就近调度、国内外分流或 DNS 劫持/污染）。'
                      : '所有成功响应的 DNS 返回结果完全一致。',
                  tone: hasDiff ? NpTone.warn : NpTone.ok,
                  icon: hasDiff ? Icons.difference_outlined : Icons.check_circle_outline_rounded,
                ),
                const SizedBox(height: 12),
              ],
              ..._results.map((r) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: NpCard(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(r.resolverName, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
                              ),
                              NpPill('${r.elapsedMs} ms', mono: true, rounded: false, tone: r.error == null ? NpTone.ok : NpTone.err),
                            ],
                          ),
                          const SizedBox(height: 8),
                          if (r.error != null)
                            Text(r.error!, style: TextStyle(fontSize: 12, color: t.err))
                          else if (r.answers.isEmpty)
                            Text('无 $_type 记录', style: TextStyle(fontSize: 12, color: t.muted))
                          else
                            ...r.answers.map((a) => Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 3),
                                  child: Row(
                                    children: [
                                      NpPill(a.type, mono: true, rounded: false, tone: NpTone.accent),
                                      const SizedBox(width: 8),
                                      Expanded(child: NpCopyable(display: a.data, maxLines: 2)),
                                      if (a.ttl > 0) ...[
                                        const SizedBox(width: 8),
                                        Text('TTL ${a.ttl}s', style: monoText(context, size: 12, color: t.muted)),
                                      ],
                                    ],
                                  ),
                                )),
                        ],
                      ),
                    ),
                  )),
            ],
          ],
        );
      },
    );
  }
}

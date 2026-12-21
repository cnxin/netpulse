import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/models/network_models.dart';
import '../../../core/services/http_diag_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class HttpDiagPage extends StatefulWidget {
  const HttpDiagPage({super.key});

  @override
  State<HttpDiagPage> createState() => _HttpDiagPageState();
}

class _HttpDiagPageState extends State<HttpDiagPage> {
  final _urlCtrl = TextEditingController(text: 'https://www.baidu.com');
  final _hostHeaderCtrl = TextEditingController();
  String _method = 'GET';
  bool _follow = true;
  bool _ignoreCert = false;
  bool _loading = false;
  HttpDiagResult? _res;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    final pending = ctrl.pending;
    if (pending?.toolInput != null) {
      final raw = ctrl.consumePending()!.toolInput!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _urlCtrl.text = raw);
        _run();
      });
    }
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _hostHeaderCtrl.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    final ctrl = AppScope.of(context);
    if (ctrl.offlineMode) {
      showNotice(context, '当前处于纯离线模式，请先关闭');
      return;
    }
    setState(() => _loading = true);
    final r = await HttpDiagService.diagnose(
      rawUrl: _urlCtrl.text,
      method: _method,
      followRedirects: _follow,
      ignoreBadCert: _ignoreCert,
      customHostHeader: _hostHeaderCtrl.text.trim().isEmpty ? null : _hostHeaderCtrl.text.trim(),
    );
    if (!mounted) return;
    setState(() {
      _res = r;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final r = _res;

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: 'HTTP / HTTPS 耗时诊断',
              subtitle: '真实分阶段计时 DNS / TCP / TLS / TTFB / 下载，完整记录重定向链与响应头',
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
                      NpDropdown<String>(
                        value: _method,
                        height: 40,
                        items: const [('GET', 'GET'), ('HEAD', 'HEAD')],
                        onChanged: (v) => setState(() => _method = v),
                        mono: true,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _urlCtrl,
                          style: monoText(context, size: 13),
                          onSubmitted: (_) => _run(),
                          decoration: const InputDecoration(hintText: 'https://example.com'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      NpCtaButton(label: '发送请求', loading: _loading, onPressed: _run),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 14,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Checkbox(value: _follow, onChanged: (v) => setState(() => _follow = v ?? true)),
                          Text('跟随重定向', style: TextStyle(fontSize: 12, color: t.ink2)),
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Checkbox(value: _ignoreCert, onChanged: (v) => setState(() => _ignoreCert = v ?? false)),
                          Text('忽略证书错误', style: TextStyle(fontSize: 12, color: t.ink2)),
                        ],
                      ),
                      SizedBox(
                        width: 210,
                        child: TextField(
                          controller: _hostHeaderCtrl,
                          style: monoText(context, size: 12),
                          decoration: const InputDecoration(
                            hintText: '可选自定义 Host 头',
                            contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (r != null) ...[
              const SizedBox(height: 14),
              if (r.error != null) ...[
                NpBanner(message: r.error!, tone: NpTone.err),
                const SizedBox(height: 12),
              ],
              if (r.hops.length > 1) ...[
                NpCard(
                  soft: true,
                  radius: 12,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('重定向链 (${r.hops.length} 跳)：', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink)),
                      for (var i = 0; i < r.hops.length; i++) ...[
                        NpPill('${r.hops[i].statusCode} ${Uri.tryParse(r.hops[i].url)?.host ?? ""}', mono: true, rounded: false, tone: r.hops[i].statusCode >= 300 && r.hops[i].statusCode < 400 ? NpTone.warn : NpTone.ok),
                        if (i < r.hops.length - 1) Text('→', style: TextStyle(color: t.muted)),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
              ...r.hops.asMap().entries.map((entry) => Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _HopCard(index: entry.key + 1, hop: entry.value),
                  )),
            ],
          ],
        );
      },
    );
  }
}

class _HopCard extends StatelessWidget {
  const _HopCard({required this.index, required this.hop});
  final int index;
  final HttpHop hop;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final codeTone = hop.statusCode >= 200 && hop.statusCode < 300
        ? NpTone.ok
        : (hop.statusCode >= 300 && hop.statusCode < 400 ? NpTone.warn : NpTone.err);
    final stages = <(String, int, Color)>[
      ('DNS 解析', hop.dnsMs, t.chart1),
      ('TCP 握手', hop.tcpMs, t.ok),
      if (hop.tlsMs > 0) ('TLS 握手', hop.tlsMs, t.violet),
      ('TTFB 首字节', hop.ttfbMs, t.warn),
      ('内容下载', hop.downloadMs, t.accent),
    ];
    final sum = math.max(1, stages.fold<int>(0, (a, b) => a + b.$2));

    return NpCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              NpPill('${hop.statusCode} ${hop.statusReason}', tone: codeTone, mono: true),
              const SizedBox(width: 8),
              Expanded(child: NpCopyable(display: hop.url)),
              NpPill('${hop.totalMs} ms', mono: true, rounded: false),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${hop.httpVersion ?? "HTTP/1.1"} · IP ${hop.resolvedIp ?? "—"} · Body ${formatBytes(hop.bodyBytes)}',
            style: monoText(context, size: 12, color: t.muted),
          ),
          const SizedBox(height: 14),
          // Stacked horizontal waterfall bar
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: SizedBox(
              height: 10,
              child: Row(
                children: stages
                    .map((s) => Expanded(
                          flex: math.max(1, ((s.$2 / sum) * 100).round()),
                          child: Container(color: s.$3),
                        ))
                    .toList(),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 14,
            runSpacing: 6,
            children: stages
                .map((s) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(width: 8, height: 8, decoration: BoxDecoration(color: s.$3, borderRadius: BorderRadius.circular(2))),
                        const SizedBox(width: 5),
                        Text('${s.$1} ', style: TextStyle(fontSize: 12, color: t.muted)),
                        Text('${s.$2} ms', style: monoText(context, size: 12, weight: FontWeight.w600)),
                      ],
                    ))
                .toList(),
          ),
          const SizedBox(height: 12),
          Divider(color: t.border),
          const SizedBox(height: 6),
          ...hop.headers.entries.take(18).map((e) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 150, child: Text(e.key, style: monoText(context, size: 12, color: t.muted, weight: FontWeight.w500))),
                    const SizedBox(width: 8),
                    Expanded(child: SelectableText(e.value, style: monoText(context, size: 12, color: t.ink2))),
                  ],
                ),
              )),
        ],
      ),
    );
  }
}

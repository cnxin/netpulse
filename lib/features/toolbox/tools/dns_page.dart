import 'package:material_ui/material_ui.dart';

import '../../../core/models/network_models.dart';
import '../../../core/services/dns_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class DnsPage extends StatefulWidget {
  const DnsPage({super.key, @visibleForTesting this.initialResults});

  final List<DnsResolverResult>? initialResults;

  @override
  State<DnsPage> createState() => _DnsPageState();
}

class _DnsPageState extends State<DnsPage> {
  final _hostCtrl = TextEditingController(text: 'github.com');
  final _proxyHostCtrl = TextEditingController();
  final _proxyPortCtrl = TextEditingController();
  String _type = 'A';
  bool _loading = false;
  bool _initialized = false;
  DnsProxySpec? _detectedSysProxy;
  final Set<String> _enabledDot = {};
  List<DnsResolverResult> _results = const [];

  @override
  void initState() {
    super.initState();
    if (widget.initialResults != null) {
      _results = List<DnsResolverResult>.from(widget.initialResults!);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    if (!_initialized) {
      _initialized = true;
      _proxyHostCtrl.text = ctrl.dnsProxyHost;
      _proxyPortCtrl.text = '${ctrl.dnsProxyPort}';
      if (ctrl.dnsProxyMode == 'system') {
        _refreshSystemProxy();
      }
    }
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

  Future<void> _refreshSystemProxy() async {
    final spec = await DnsService.resolveActiveProxy(proxyMode: 'system');
    if (mounted) setState(() => _detectedSysProxy = spec);
  }

  @override
  void dispose() {
    _hostCtrl.dispose();
    _proxyHostCtrl.dispose();
    _proxyPortCtrl.dispose();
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
    final mode = ctrl.dnsProxyMode;
    final port = int.tryParse(_proxyPortCtrl.text.trim()) ?? ctrl.dnsProxyPort;
    if (mode == 'http' || mode == 'socks5') {
      ctrl.saveDnsProxy(host: _proxyHostCtrl.text, port: port);
    }
    setState(() => _loading = true);
    if (mode == 'system') {
      final spec = await DnsService.resolveActiveProxy(proxyMode: 'system');
      if (mounted) _detectedSysProxy = spec;
    }
    final res = await DnsService.queryAll(
      rawHost: _hostCtrl.text,
      recordType: _type,
      proxyMode: mode,
      proxyHost: _proxyHostCtrl.text.trim(),
      proxyPort: port,
      proxyOverseasOnly: ctrl.dnsProxyOverseasOnly,
      enabledDotNames: _enabledDot,
    );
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
    final proxyMode = ctrl.dnsProxyMode;
    final isCustomProxy = proxyMode == 'http' || proxyMode == 'socks5';
    final hasAnyProxy = isCustomProxy || (proxyMode == 'system' && _detectedSysProxy != null);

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

    final overseasDirectFailed = _results.any(
      (r) => r.error != null && DnsService.isOverseasResolver(r.resolverName) && r.routeLabel == '直连',
    );

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: 'DNS 多源解析对比',
              subtitle: '并发对比系统 DNS、DoH 与可选 DoT (TCP 853)，展示 DNSSEC AD 状态与响应体积',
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
                  const SizedBox(height: 12),
                  Divider(height: 1, color: t.border),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('DoH 出口', style: TextStyle(fontSize: 12, color: t.muted)),
                      NpDropdown<String>(
                        key: const Key('dns_proxy_mode'),
                        value: proxyMode,
                        height: 32,
                        items: const [
                          ('system', '跟随系统代理'),
                          ('direct', '直连'),
                          ('http', 'HTTP 代理'),
                          ('socks5', 'SOCKS5 代理'),
                        ],
                        onChanged: (v) {
                          ctrl.saveDnsProxy(mode: v);
                          if (v == 'system') _refreshSystemProxy();
                        },
                      ),
                      if (proxyMode == 'system')
                        InkWell(
                          onTap: _refreshSystemProxy,
                          borderRadius: BorderRadius.circular(999),
                          child: NpPill(
                            _detectedSysProxy != null
                                ? '${_detectedSysProxy!.mode.toUpperCase()} ${_detectedSysProxy!.label}'
                                : '未检测到系统代理 · 将直连',
                            tone: _detectedSysProxy != null ? NpTone.accent : NpTone.muted,
                            mono: _detectedSysProxy != null,
                            tooltip: '点击重新读取系统代理配置',
                          ),
                        ),
                      if (isCustomProxy) ...[
                        SizedBox(
                          width: 148,
                          height: 32,
                          child: TextField(
                            key: const Key('dns_proxy_host'),
                            controller: _proxyHostCtrl,
                            style: monoText(context, size: 12),
                            decoration: const InputDecoration(
                              hintText: '127.0.0.1',
                              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            ),
                            onChanged: (v) => ctrl.saveDnsProxy(host: v),
                          ),
                        ),
                        SizedBox(
                          width: 76,
                          height: 32,
                          child: TextField(
                            key: const Key('dns_proxy_port'),
                            controller: _proxyPortCtrl,
                            keyboardType: TextInputType.number,
                            style: monoText(context, size: 12),
                            decoration: const InputDecoration(
                              hintText: '7890',
                              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            ),
                            onChanged: (v) {
                              final p = int.tryParse(v.trim());
                              if (p != null) ctrl.saveDnsProxy(port: p);
                            },
                          ),
                        ),
                      ],
                      if (hasAnyProxy)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              height: 24,
                              child: Switch(
                                value: ctrl.dnsProxyOverseasOnly,
                                onChanged: (v) => ctrl.saveDnsProxy(overseasOnly: v),
                              ),
                            ),
                            Text('仅海外源走代理', style: TextStyle(fontSize: 12, color: t.ink2)),
                          ],
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('DoT (853)', style: TextStyle(fontSize: 12, color: t.muted)),
                      for (final dot in DnsService.defaultDotResolvers)
                        NpFilterChip(
                          label: dot.name,
                          selected: _enabledDot.contains(dot.name),
                          onTap: () => setState(() {
                            if (!_enabledDot.add(dot.name)) {
                              _enabledDot.remove(dot.name);
                            }
                          }),
                        ),
                      Text(
                        '直连 TLS 853（不经过 HTTP 代理）',
                        style: TextStyle(fontSize: 11, color: t.muted),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (_results.isNotEmpty) ...[
              const SizedBox(height: 14),
              if (overseasDirectFailed) ...[
                const NpBanner(
                  message: 'Cloudflare / Google DoH 在部分直连网络环境不可达；若本机已开启代理（如 127.0.0.1:7890 / 7897），请开启系统代理或在上方切换为 HTTP / SOCKS5 代理后重试。',
                  tone: NpTone.accent,
                ),
                const SizedBox(height: 10),
              ],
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
                          SizedBox(
                            width: double.infinity,
                            child: Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                Text(
                                  r.resolverName,
                                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink),
                                ),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    if (r.dnssecAd == true)
                                      const NpPill(
                                        'DNSSEC AD',
                                        tone: NpTone.ok,
                                        tooltip: '上游解析器已通过 DNSSEC 校验 (AD=1)',
                                      ),
                                    if (r.hasRrsig == true)
                                      const NpPill('RRSIG', tone: NpTone.accent, mono: true),
                                    if (r.responseBytes != null && r.responseBytes! > 0)
                                      NpPill('${r.responseBytes} B', mono: true),
                                    if (r.routeLabel != null)
                                      NpPill(
                                        r.routeLabel!,
                                        tone: r.routeLabel == '直连' ? NpTone.muted : NpTone.violet,
                                      ),
                                    NpPill(
                                      '${r.elapsedMs} ms',
                                      mono: true,
                                      rounded: false,
                                      tone: r.error == null ? NpTone.ok : NpTone.err,
                                    ),
                                  ],
                                ),
                              ],
                            ),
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

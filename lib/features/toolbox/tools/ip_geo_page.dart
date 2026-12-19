import 'package:material_ui/material_ui.dart';

import '../../../core/models/network_models.dart';
import '../../../core/services/ip_geo_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class IpGeoPage extends StatefulWidget {
  const IpGeoPage({super.key});

  @override
  State<IpGeoPage> createState() => _IpGeoPageState();
}

class _IpGeoPageState extends State<IpGeoPage> {
  final _ctrl = TextEditingController(text: '223.5.5.5\n1.1.1.1\n8.8.8.8');
  bool _loading = false;
  List<IpGeoResult> _results = const [];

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
    final lines = _ctrl.text.split(RegExp(r'[\r\n,，]+')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (lines.isEmpty) {
      showNotice(context, '请输入至少一个 IP 或域名');
      return;
    }
    setState(() => _loading = true);
    final res = await IpGeoService.lookupBatch(lines);
    if (!mounted) return;
    setState(() {
      _results = res;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final app = AppScope.of(context);

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: 'IP 归属地与 ASN 查询',
              subtitle: '支持单个或批量查询 IPv4 / IPv6 与域名（每行一条，最多 50 条）',
              onBack: app.closeActiveTool,
              trailing: const NpPill('联网'),
            ),
            const SizedBox(height: 16),
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _ctrl,
                    maxLines: 4,
                    style: monoText(context, size: 12),
                    decoration: const InputDecoration(hintText: '每行输入一个 IP 或域名'),
                  ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: NpCtaButton(label: '批量查询', loading: _loading, onPressed: _query),
                  ),
                ],
              ),
            ),
            if (_results.isNotEmpty) ...[
              const SizedBox(height: 14),
              NpSectionHeader(
                title: '查询结果',
                subtitle: '共 ${_results.length} 条',
                trailing: InkWell(
                  onTap: () {
                    final priv = app.privacyMode;
                    final csv = [
                      '输入,IP,归属地,运营商,ASN,时区',
                      ..._results.map((r) => [
                            maskIp(r.query, priv),
                            maskIp(r.ip, priv),
                            r.locationText,
                            r.isp ?? '',
                            r.asn ?? '',
                            r.timezone ?? '',
                          ].map(csvEscape).join(',')),
                    ].join('\n');
                    copyWithToast(context, csv, label: priv ? '已复制脱敏 CSV' : '已复制 CSV');
                  },
                  child: Text('复制 CSV', style: TextStyle(fontSize: 12, color: t.accent)),
                ),
              ),
              const SizedBox(height: 10),
              NpCard(
                padding: EdgeInsets.zero,
                child: ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: _results.length,
                  separatorBuilder: (_, _) => Divider(color: t.border),
                  itemBuilder: (_, i) {
                    final r = _results[i];
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 145,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                NpCopyable(display: r.ip.isNotEmpty ? r.ip : r.query),
                                if (r.query != r.ip && r.ip.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 4),
                                    child: Text(r.query, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: t.muted)),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: r.error != null
                                ? Text(r.error!, style: TextStyle(fontSize: 12, color: t.warn))
                                : Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(r.locationText, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                                      Text(
                                        [r.isp ?? r.org, r.timezone].where((e) => e != null && e.isNotEmpty).join(' · '),
                                        style: TextStyle(fontSize: 12, color: t.muted),
                                      ),
                                    ],
                                  ),
                          ),
                          if (r.asn != null) NpPill(r.asn!, mono: true, rounded: false, tone: NpTone.accent),
                        ],
                      ),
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

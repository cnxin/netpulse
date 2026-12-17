import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/models/network_models.dart';
import '../../../core/services/icp_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class IcpPage extends StatefulWidget {
  const IcpPage({super.key});

  @override
  State<IcpPage> createState() => _IcpPageState();
}

class _IcpPageState extends State<IcpPage> {
  final _inputCtrl = TextEditingController();
  bool _batch = false;
  bool _loading = false;
  List<IcpRecord> _results = const [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    final pending = ctrl.pending;
    if (ctrl.activeTab == MainTab.toolbox &&
        ctrl.activeToolId == ToolIds.icp &&
        pending?.toolInput != null) {
      final raw = ctrl.consumePending()!.toolInput!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _batch = false;
          _inputCtrl.text = raw;
        });
        if (!ctrl.offlineMode) {
          _query(ctrl);
        }
      });
    }
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    super.dispose();
  }

  Future<void> _openWebLink(String label, String url, {required bool needsCopy, String? rawToCopy}) async {
    if (needsCopy && rawToCopy != null) {
      final clean = IcpService.normalizeInput(rawToCopy.split(RegExp(r'[\r\n,，]+')).first);
      if (clean.isNotEmpty) {
        await copyWithToast(context, clean, label: '已复制 $clean，正在打开$label');
      }
    }
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  Future<void> _query(AppController ctrl) async {
    if (ctrl.offlineMode) {
      showNotice(context, '当前处于纯离线模式，请先在概览或设置中关闭');
      return;
    }
    final lines = _batch
        ? _inputCtrl.text.split(RegExp(r'[\r\n,，]+')).map((e) => e.trim()).where((e) => e.isNotEmpty).take(50).toList()
        : [_inputCtrl.text.trim()].where((e) => e.isNotEmpty).toList();
    if (lines.isEmpty) {
      showNotice(context, '请输入域名（如 baidu.com）');
      return;
    }
    setState(() {
      _loading = true;
      _results = const [];
    });

    final isCustom = ctrl.icpApiUrl.trim().isNotEmpty;
    final chunkSize = isCustom ? 3 : 2;
    final out = <IcpRecord>[];
    for (var i = 0; i < lines.length; i += chunkSize) {
      final chunk = lines.sublist(i, (i + chunkSize).clamp(0, lines.length));
      final batchRes = await Future.wait(chunk.map((q) => IcpService.lookup(
            rawQuery: q,
            apiUrlTemplate: ctrl.icpApiUrl,
            apiKey: ctrl.icpApiKey,
            authHeader: ctrl.icpAuthHeader,
          )));
      out.addAll(batchRes);
      if (!mounted) return;
      setState(() => _results = List.of(out));
      if (!isCustom && i + chunkSize < lines.length) {
        await Future.delayed(const Duration(milliseconds: 250));
      }
    }
    final foundRecords = out.where((r) => r.found).toList();
    if (foundRecords.isNotEmpty) {
      ctrl.addIcpRecords(foundRecords);
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final configured = ctrl.icpApiUrl.trim().isNotEmpty;
    final quickLinks = IcpService.publicLookupLinks(_inputCtrl.text);

    return LayoutBuilder(
      builder: (context, c) {
        return ListView(
          padding: npPagePadding(c.maxWidth),
          children: [
            NpPageHeader(
              eyebrow: '域名与站长',
              title: 'ICP 备案查询',
              subtitle: '输入域名一键查询，免申请 API Key；支持批量查询、CSV 导出与网页直达核验',
              onBack: ctrl.closeActiveTool,
              trailing: NpGhostButton(
                label: configured ? '接口设置' : '自定义接口',
                icon: Icons.tune_rounded,
                pill: true,
                onPressed: () => ctrl.selectTab(MainTab.settings),
              ),
            ),
            const SizedBox(height: 20),

            NpCard(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      NpSegmented<bool>(
                        value: _batch,
                        items: const [(false, '单个查询'), (true, '批量查询')],
                        onChanged: (v) => setState(() => _batch = v),
                      ),
                      NpPill(
                        configured ? '已切换自定义 API' : '免 Key 公开接口',
                        tone: configured ? NpTone.accent : NpTone.ok,
                        dot: true,
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    crossAxisAlignment: _batch ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _inputCtrl,
                          maxLines: _batch ? 5 : 1,
                          style: monoText(context, size: 13),
                          onChanged: (_) => setState(() {}),
                          onSubmitted: _batch ? null : (_) => _query(ctrl),
                          decoration: InputDecoration(
                            hintText: _batch
                                ? '每行一个域名（最多 50 条），如：\nbaidu.com\naliyun.com'
                                : (configured
                                    ? '输入域名（自动去 https:// 与 www.）、主体或备案号'
                                    : '输入域名（自动去 https:// 与 www.），如 baidu.com'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      NpCtaButton(
                        label: '查询备案',
                        loading: _loading,
                        onPressed: () => _query(ctrl),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Divider(color: t.border),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('网页直达', style: TextStyle(fontSize: 12, color: t.muted)),
                      for (final link in quickLinks)
                        NpGhostButton(
                          label: link.label,
                          icon: Icons.open_in_new_rounded,
                          height: 30,
                          pill: true,
                          onPressed: () => _openWebLink(
                            link.label,
                            link.url,
                            needsCopy: link.needsCopy,
                            rawToCopy: _inputCtrl.text,
                          ),
                        ),
                    ],
                  ),
                  if (!configured) ...[
                    const SizedBox(height: 10),
                    Text(
                      '默认调用 ${IcpService.defaultPublicApiName} 公开文档接口（仅按域名查询）；如遇偶发限流/维护，或需查主办单位/备案号，可直接点上方网页直达。',
                      style: TextStyle(fontSize: 12, color: t.muted, height: 1.4),
                    ),
                  ],
                ],
              ),
            ),

            if (_results.isNotEmpty) ...[
              const SizedBox(height: 24),
              NpSectionHeader(
                title: '查询结果',
                count: _results.length,
                trailing: InkWell(
                  onTap: () => copyWithToast(context, IcpService.toCsv(_results), label: '已复制 CSV'),
                  child: Text('复制 CSV', style: TextStyle(fontSize: 12.5, color: t.accent, fontWeight: FontWeight.w600)),
                ),
              ),
              const SizedBox(height: 12),
              ..._results.map((r) => Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _IcpRecordCard(
                      record: r,
                      onOpenLink: (label, url, needsCopy) =>
                          _openWebLink(label, url, needsCopy: needsCopy, rawToCopy: r.domain.isNotEmpty ? r.domain : r.query),
                    ),
                  )),
            ],

            if (ctrl.icpHistory.isNotEmpty) ...[
              const SizedBox(height: 28),
              NpSectionHeader(
                title: '本地查询历史',
                count: ctrl.icpHistory.length,
                trailing: Wrap(
                  spacing: 14,
                  children: [
                    InkWell(
                      onTap: () => copyWithToast(context, IcpService.toCsv(ctrl.icpHistory), label: '已复制历史 CSV'),
                      child: Text('导出 CSV', style: TextStyle(fontSize: 12.5, color: t.accent, fontWeight: FontWeight.w500)),
                    ),
                    InkWell(
                      onTap: ctrl.clearIcpHistory,
                      child: Text('清空', style: TextStyle(fontSize: 12.5, color: t.muted)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              ...ctrl.icpHistory.take(15).map((r) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _IcpRecordCard(record: r, compact: true),
                  )),
            ],
          ],
        );
      },
    );
  }
}

class _IcpRecordCard extends StatelessWidget {
  const _IcpRecordCard({
    required this.record,
    this.compact = false,
    this.onOpenLink,
  });

  final IcpRecord record;
  final bool compact;
  final void Function(String label, String url, bool needsCopy)? onOpenLink;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final fallbacks = !record.found && onOpenLink != null
        ? IcpService.publicLookupLinks(record.domain.isNotEmpty ? record.domain : record.query).take(2).toList()
        : const <({String label, String url, bool needsCopy})>[];

    return NpCard(
      padding: EdgeInsets.all(compact ? 14 : 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: NpCopyable(display: record.domain, style: monoText(context, size: 14.5, weight: FontWeight.w700))),
              NpPill(record.found ? '已备案' : '未查到', tone: record.found ? NpTone.ok : NpTone.warn, dot: true),
            ],
          ),
          if (!record.found && record.error != null) ...[
            const SizedBox(height: 8),
            Text(record.error!, style: TextStyle(fontSize: 12.5, color: t.muted, height: 1.4)),
            if (fallbacks.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final link in fallbacks)
                    NpGhostButton(
                      label: '去${link.label}核验',
                      icon: Icons.open_in_new_rounded,
                      height: 30,
                      pill: true,
                      onPressed: () => onOpenLink!(link.label, link.url, link.needsCopy),
                    ),
                ],
              ),
            ],
          ] else if (record.found) ...[
            const SizedBox(height: 8),
            ...() {
              final rows = <(String label, String value, bool mono, String? copy)>[
                if (record.serviceLicence != null) ('服务备案号', record.serviceLicence!, true, record.serviceLicence),
                if (record.mainLicence != null && record.mainLicence != record.serviceLicence)
                  ('主体备案号', record.mainLicence!, true, record.mainLicence),
                if (record.unitName != null) ('主办单位', record.unitName!, false, record.unitName),
                if (record.natureName != null) ('单位性质', record.natureName!, false, null),
                if (record.serviceName != null) ('网站/服务名', record.serviceName!, false, null),
                if (record.updateTime != null) ('审核日期', record.updateTime!, true, null),
              ];
              return [
                for (var i = 0; i < rows.length; i++)
                  NpKeyValueRow(
                    label: rows[i].$1,
                    value: rows[i].$2,
                    mono: rows[i].$3,
                    copyValue: rows[i].$4,
                    showDivider: i < rows.length - 1,
                  ),
              ];
            }(),
          ],
        ],
      ),
    );
  }
}

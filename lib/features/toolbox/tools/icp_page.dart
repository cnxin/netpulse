import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/models/network_models.dart';
import '../../../core/services/icp_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/address_converter.dart';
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
    if (pending?.toolInput != null) {
      final raw = ctrl.consumePending()!.toolInput!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _inputCtrl.text = raw);
      });
    }
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    super.dispose();
  }

  Future<void> _openOfficial(String raw) async {
    final clean = AddressConverter.normalizeDomain(raw.split(RegExp(r'[\r\n]+')).first);
    if (clean.isNotEmpty) {
      await copyWithToast(context, clean, label: '已复制 $clean 并打开工信部官网');
    }
    await launchUrl(Uri.parse(IcpService.officialPortalUrl), mode: LaunchMode.externalApplication);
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
      showNotice(context, '请输入域名、主办单位或备案号');
      return;
    }
    setState(() {
      _loading = true;
      _results = const [];
    });

    final out = <IcpRecord>[];
    for (var i = 0; i < lines.length; i += 3) {
      final chunk = lines.sublist(i, (i + 3).clamp(0, lines.length));
      final batchRes = await Future.wait(chunk.map((q) => IcpService.lookup(
            rawQuery: q,
            apiUrlTemplate: ctrl.icpApiUrl,
            apiKey: ctrl.icpApiKey,
            authHeader: ctrl.icpAuthHeader,
          )));
      out.addAll(batchRes);
      if (mounted) setState(() => _results = List.of(out));
    }
    if (ctrl.icpApiUrl.isNotEmpty && out.any((r) => r.found)) {
      ctrl.addIcpRecords(out.where((r) => r.found).toList());
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final configured = ctrl.icpApiUrl.trim().isNotEmpty;

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: 'ICP 备案查询',
              subtitle: '支持单个/批量查询、CSV 导出与历史缓存；不内置绕过验证码逻辑',
              onBack: ctrl.closeActiveTool,
              trailing: NpGhostButton(
                label: '工信部官网核验',
                icon: Icons.open_in_new_rounded,
                pill: true,
                onPressed: () => _openOfficial(_inputCtrl.text),
              ),
            ),
            const SizedBox(height: 14),
            if (!configured) ...[
              NpBanner(
                title: '尚未配置备案查询 API',
                message: '为确保合规与稳定，请在「设置 → ICP 备案查询 API 配置」中填入你自己的合法第三方/云市场或自建接口模板（如 https://api.example.com/icp?domain={domain}&key={key}）；也可直接点击右上角「工信部官网核验」。',
                tone: NpTone.accent,
                action: NpGhostButton(
                  label: '去配置',
                  height: 30,
                  onPressed: () => ctrl.selectTab(MainTab.settings),
                ),
              ),
              const SizedBox(height: 14),
            ],
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      NpSegmented<bool>(
                        value: _batch,
                        items: const [(false, '单个查询'), (true, '批量查询')],
                        onChanged: (v) => setState(() => _batch = v),
                      ),
                      if (configured) const NpPill('已配置 API', tone: NpTone.ok),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: _batch ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _inputCtrl,
                          maxLines: _batch ? 5 : 1,
                          style: monoText(context, size: 13),
                          onSubmitted: _batch ? null : (_) => _query(ctrl),
                          decoration: InputDecoration(
                            hintText: _batch
                                ? '每行一个域名（最多 50 条），如：\nbaidu.com\naliyun.com'
                                : '输入域名（自动去 https:// 与 www.）、主体名称或备案号',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      NpCtaButton(
                        label: '查询备案',
                        loading: _loading,
                        onPressed: () => _query(ctrl),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (_results.isNotEmpty) ...[
              const SizedBox(height: 16),
              NpSectionHeader(
                title: '查询结果',
                subtitle: '共 ${_results.length} 条',
                trailing: InkWell(
                  onTap: () => copyWithToast(context, IcpService.toCsv(_results), label: '已复制 CSV'),
                  child: Text('复制 CSV', style: TextStyle(fontSize: 12, color: t.accent, fontWeight: FontWeight.w500)),
                ),
              ),
              const SizedBox(height: 10),
              ..._results.map((r) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _IcpRecordCard(record: r),
                  )),
            ],
            if (ctrl.icpHistory.isNotEmpty) ...[
              const SizedBox(height: 18),
              NpSectionHeader(
                title: '本地查询历史',
                subtitle: '共 ${ctrl.icpHistory.length} 条',
                trailing: Wrap(
                  spacing: 12,
                  children: [
                    InkWell(
                      onTap: () => copyWithToast(context, IcpService.toCsv(ctrl.icpHistory), label: '已复制历史 CSV'),
                      child: Text('导出 CSV', style: TextStyle(fontSize: 12, color: t.accent)),
                    ),
                    InkWell(
                      onTap: ctrl.clearIcpHistory,
                      child: Text('清空', style: TextStyle(fontSize: 12, color: t.muted)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              ...ctrl.icpHistory.take(15).map((r) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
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
  const _IcpRecordCard({required this.record, this.compact = false});
  final IcpRecord record;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return NpCard(
      padding: EdgeInsets.all(compact ? 12 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: NpCopyable(display: record.domain, style: monoText(context, size: 14, weight: FontWeight.w700))),
              NpPill(record.found ? '已备案' : '未查到', tone: record.found ? NpTone.ok : NpTone.warn),
            ],
          ),
          if (!record.found && record.error != null) ...[
            const SizedBox(height: 6),
            Text(record.error!, style: TextStyle(fontSize: 12, color: t.muted)),
          ] else if (record.found) ...[
            const SizedBox(height: 6),
            if (record.serviceLicence != null)
              NpKeyValueRow(label: '服务备案号', value: record.serviceLicence!, copyValue: record.serviceLicence!),
            if (record.mainLicence != null && record.mainLicence != record.serviceLicence)
              NpKeyValueRow(label: '主体备案号', value: record.mainLicence!, copyValue: record.mainLicence!),
            if (record.unitName != null)
              NpKeyValueRow(label: '主办单位', value: record.unitName!, mono: false, copyValue: record.unitName!),
            if (record.natureName != null)
              NpKeyValueRow(label: '单位性质', value: record.natureName!, mono: false),
            if (record.serviceName != null)
              NpKeyValueRow(label: '网站/服务名', value: record.serviceName!, mono: false),
            if (record.updateTime != null)
              NpKeyValueRow(label: '审核日期', value: record.updateTime!, showDivider: false),
          ],
        ],
      ),
    );
  }
}

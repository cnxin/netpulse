import 'package:material_ui/material_ui.dart';

import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/neteng_utils.dart';
import '../../../core/widgets/np_components.dart';

class OpsCalcPage extends StatefulWidget {
  const OpsCalcPage({super.key});

  @override
  State<OpsCalcPage> createState() => _OpsCalcPageState();
}

class _OpsCalcPageState extends State<OpsCalcPage> {
  String _tab = 'cron'; // cron | convert
  final _cronCtrl = TextEditingController(text: '*/15 9-18 * * 1-5');
  String _srcFmt = 'yaml';
  String _dstFmt = 'json';
  final _srcCtrl = TextEditingController(
    text: 'network:\n  version: 2\n  ethernets:\n    eth0:\n      dhcp4: false\n      addresses: [10.0.0.10/24]\n      mtu: 1500',
  );
  String _dstOut = '';
  String? _convErr;

  static const _cronPresets = [
    ('每 5 分钟', '*/5 * * * *'),
    ('每小时整点', '0 * * * *'),
    ('每天凌晨 3 点', '0 3 * * *'),
    ('工作日 9–18 点每 15 分', '*/15 9-18 * * 1-5'),
    ('每周日 02:30', '30 2 * * 0'),
    ('每月 1 号 0 点', '0 0 1 * *'),
  ];

  @override
  void initState() {
    super.initState();
    _convert();
  }

  @override
  void dispose() {
    _cronCtrl.dispose();
    _srcCtrl.dispose();
    super.dispose();
  }

  void _convert() {
    try {
      final parsed = NetengUtils.parseConfig(_srcCtrl.text, _srcFmt);
      final out = NetengUtils.formatConfig(parsed, _dstFmt);
      setState(() {
        _dstOut = out;
        _convErr = null;
      });
    } catch (e) {
      setState(() {
        _convErr = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final cron = NetengUtils.parseCron(_cronCtrl.text);

    return LayoutBuilder(
      builder: (context, c) => ListView(
        padding: npPagePadding(c.maxWidth),
        children: [
          NpPageHeader(
            title: 'Cron 与配置格式互转',
            subtitle: '5 段 Cron 表达式解析与未来 10 次触发预览，以及 JSON / YAML / TOML 离线校验互转',
            onBack: ctrl.closeActiveTool,
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerLeft,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: NpSegmented<String>(
                value: _tab,
                items: const [('cron', 'Cron 表达式'), ('convert', 'JSON / YAML / TOML')],
                onChanged: (v) => setState(() => _tab = v),
              ),
            ),
          ),
          const SizedBox(height: 14),
          if (_tab == 'cron') ...[
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('输入 5 段 Cron（分 时 日 月 周，支持 @daily / @hourly / MON-FRI）', style: TextStyle(fontSize: 12, color: t.muted)),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _cronCtrl,
                    style: monoText(context, size: 15, weight: FontWeight.w600),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final (label, expr) in _cronPresets)
                        NpFilterChip(
                          label: label,
                          selected: _cronCtrl.text.trim() == expr,
                          onTap: () => setState(() => _cronCtrl.text = expr),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            if (cron.error != null)
              NpBanner(message: cron.error!, tone: NpTone.err)
            else ...[
              NpBanner(message: cron.summary, title: '中文释义', tone: NpTone.ok, icon: Icons.schedule_rounded),
              const SizedBox(height: 12),
              NpCard(
                padding: EdgeInsets.zero,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
                      child: Text('未来 ${cron.nextRuns.length} 次触发时间（本地时区）', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: t.ink)),
                    ),
                    Divider(height: 1, color: t.border),
                    for (var i = 0; i < cron.nextRuns.length; i++)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        child: Row(
                          children: [
                            SizedBox(width: 28, child: Text('${i + 1}', style: monoText(context, size: 12, color: t.muted))),
                            Flexible(
                              child: Text(
                                formatDateTime(cron.nextRuns[i]),
                                overflow: TextOverflow.ellipsis,
                                style: monoText(context, size: 12.5, weight: FontWeight.w600),
                              ),
                            ),
                            const SizedBox(width: 10),
                            NpPill('周${const ["", "一", "二", "三", "四", "五", "六", "日"][cron.nextRuns[i].weekday]}', rounded: false),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ] else ...[
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      NpDropdown<String>(
                        value: _srcFmt,
                        height: 34,
                        items: const [('yaml', 'YAML'), ('json', 'JSON'), ('toml', 'TOML')],
                        onChanged: (v) {
                          _srcFmt = v;
                          _convert();
                        },
                      ),
                      const Icon(Icons.arrow_forward_rounded, size: 16),
                      NpDropdown<String>(
                        value: _dstFmt,
                        height: 34,
                        items: const [('json', 'JSON'), ('yaml', 'YAML'), ('toml', 'TOML')],
                        onChanged: (v) {
                          _dstFmt = v;
                          _convert();
                        },
                      ),
                      NpCtaButton(label: '转换 / 格式化', height: 34, onPressed: _convert),
                      if (_dstOut.isNotEmpty)
                        NpGhostButton(
                          label: '复制结果',
                          height: 34,
                          icon: Icons.copy_rounded,
                          onPressed: () => copyWithToast(context, _dstOut, label: '已复制转换结果'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text('输入 (${_srcFmt.toUpperCase()})', style: TextStyle(fontSize: 12, color: t.muted)),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _srcCtrl,
                    maxLines: 9,
                    style: monoText(context, size: 12),
                  ),
                  if (_convErr != null) ...[
                    const SizedBox(height: 10),
                    NpBanner(message: _convErr!, tone: NpTone.err),
                  ],
                  const SizedBox(height: 12),
                  Text('输出 (${_dstFmt.toUpperCase()})', style: TextStyle(fontSize: 12, color: t.muted)),
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: t.logBg,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: t.border),
                    ),
                    child: SelectableText(
                      _dstOut.isEmpty ? '—' : _dstOut,
                      style: monoText(context, size: 12),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

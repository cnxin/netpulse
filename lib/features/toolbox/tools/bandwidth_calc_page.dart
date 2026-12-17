import 'package:material_ui/material_ui.dart';

import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/bandwidth_math.dart';
import '../../../core/widgets/np_components.dart';

class BandwidthCalcPage extends StatefulWidget {
  const BandwidthCalcPage({super.key});

  @override
  State<BandwidthCalcPage> createState() => _BandwidthCalcPageState();
}

class _BandwidthCalcPageState extends State<BandwidthCalcPage> {
  final _rateCtrl = TextEditingController(text: '1000');
  RateUnit _rateUnit = RateUnit.mbps;
  bool _binaryBytes = true;

  final _sizeCtrl = TextEditingController(text: '10');
  SizeUnit _sizeUnit = SizeUnit.gb;
  double _efficiency = 0.92;

  int _baseMtu = 1500;

  @override
  void dispose() {
    _rateCtrl.dispose();
    _sizeCtrl.dispose();
    super.dispose();
  }

  String _fmtNum(double v) {
    if (v == 0) return '0';
    if (v >= 1000) return v.toStringAsFixed(1);
    if (v >= 1) return v.toStringAsFixed(3).replaceAll(RegExp(r'\.?0+$'), '');
    return v.toStringAsPrecision(3);
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final rateVal = double.tryParse(_rateCtrl.text.trim()) ?? 0;
    final sizeVal = double.tryParse(_sizeCtrl.text.trim()) ?? 0;
    final seconds = BandwidthMath.transferSeconds(
      fileSize: sizeVal,
      sizeUnit: _sizeUnit,
      bandwidth: rateVal,
      rateUnit: _rateUnit,
      efficiency: _efficiency,
      binaryBytes: _binaryBytes,
    );

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: '带宽、传输时间与 MTU 计算',
              subtitle: '速率单位换算、文件传输耗时估算与常见隧道封装 MTU / MSS 对照',
              onBack: ctrl.closeActiveTool,
              trailing: const NpPill('纯离线', tone: NpTone.ok),
            ),
            const SizedBox(height: 16),

            // 1. Rate conversion
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('带宽 / 速率换算', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink)),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_binaryBytes ? '字节按 1024' : '字节按 1000', style: TextStyle(fontSize: 12, color: t.muted)),
                          const SizedBox(width: 4),
                          SizedBox(height: 24, child: Switch(value: _binaryBytes, onChanged: (v) => setState(() => _binaryBytes = v))),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _rateCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          style: monoText(context, size: 13),
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(hintText: '输入数值'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      NpDropdown<RateUnit>(
                        value: _rateUnit,
                        mono: true,
                        items: [for (final u in RateUnit.values) (u, u.label)],
                        onChanged: (v) => setState(() => _rateUnit = v),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final (lbl, v, u) in [
                        ('100M 宽带', '100', RateUnit.mbps),
                        ('500M', '500', RateUnit.mbps),
                        ('千兆 1G', '1000', RateUnit.mbps),
                        ('2.5G 内网', '2.5', RateUnit.gbps),
                        ('万兆 10G', '10', RateUnit.gbps),
                      ])
                        NpFilterChip(
                          label: lbl,
                          selected: _rateCtrl.text == v && _rateUnit == u,
                          onTap: () => setState(() {
                            _rateCtrl.text = v;
                            _rateUnit = u;
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  LayoutBuilder(
                    builder: (context, bc) {
                      final cols = bc.maxWidth >= 560 ? 4 : 2;
                      final w = (bc.maxWidth - (cols - 1) * 8) / cols;
                      return Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: RateUnit.values.map((u) {
                          final conv = BandwidthMath.convertRate(rateVal, _rateUnit, u, binaryBytes: _binaryBytes);
                          final txt = _fmtNum(conv);
                          return SizedBox(
                            width: w,
                            child: NpCard(
                              soft: true,
                              radius: 10,
                              padding: const EdgeInsets.all(10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(u.label, style: TextStyle(fontSize: 12, color: t.muted)),
                                  const SizedBox(height: 2),
                                  NpCopyable(
                                    display: txt,
                                    rawToCopy: '$txt ${u.label}',
                                    style: monoText(context, size: 13, weight: FontWeight.w700, color: u == RateUnit.mbPerSec ? t.ok : t.ink),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }).toList(),
                      );
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // 2. Transfer time
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('文件传输耗时估算', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink)),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _sizeCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          style: monoText(context, size: 13),
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(hintText: '文件大小'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      NpDropdown<SizeUnit>(
                        value: _sizeUnit,
                        mono: true,
                        items: [for (final u in SizeUnit.values) (u, u.label)],
                        onChanged: (v) => setState(() => _sizeUnit = v),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(child: Text('有效传输效率（扣除 TCP/TLS/SMB 协议开销）', style: TextStyle(fontSize: 12, color: t.muted))),
                      const SizedBox(width: 8),
                      Text('${(_efficiency * 100).round()}%', style: monoText(context, size: 12, weight: FontWeight.w600, color: t.accent)),
                    ],
                  ),
                  Slider(
                    value: _efficiency,
                    min: 0.5,
                    max: 1.0,
                    divisions: 25,
                    onChanged: (v) => setState(() => _efficiency = v),
                  ),
                  NpKeyValueRow(
                    label: '按上方速率预计耗时',
                    value: seconds != null ? BandwidthMath.formatDuration(seconds) : '请输入大于 0 的速率',
                    showDivider: false,
                    valueColor: seconds != null ? t.ok : t.muted,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // 3. MTU / MSS
            NpCard(
              padding: EdgeInsets.zero,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text('常见封装 MTU / MSS 对照', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink)),
                        NpDropdown<int>(
                          value: _baseMtu,
                          height: 32,
                          mono: true,
                          items: const [
                            (1500, '基础 MTU 1500'),
                            (1492, 'PPPoE 1492'),
                            (9000, '巨型帧 9000'),
                          ],
                          onChanged: (v) => setState(() => _baseMtu = v),
                        ),
                      ],
                    ),
                  ),
                  Divider(color: t.border),
                  ...BandwidthMath.mtuPresets.map((p) => Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
                        child: Wrap(
                          spacing: 10,
                          runSpacing: 6,
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(p.name, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                                Text(p.note, style: TextStyle(fontSize: 12, color: t.muted)),
                              ],
                            ),
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                NpPill('MTU ${p.mtuFor(_baseMtu)}', tone: NpTone.accent, mono: true, rounded: false),
                                NpPill('MSS4 ${p.mssV4For(_baseMtu)}', mono: true, rounded: false),
                                if (medium) NpPill('MSS6 ${p.mssV6For(_baseMtu)}', mono: true, rounded: false),
                              ],
                            ),
                          ],
                        ),
                      )),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

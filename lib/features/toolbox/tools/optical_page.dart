import 'package:material_ui/material_ui.dart';

import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/neteng_utils.dart';
import '../../../core/widgets/np_components.dart';

class OpticalPage extends StatefulWidget {
  const OpticalPage({super.key});

  @override
  State<OpticalPage> createState() => _OpticalPageState();
}

class _OpticalPageState extends State<OpticalPage> {
  final _dbmCtrl = TextEditingController(text: '-3.0');
  final _mwCtrl = TextEditingController(text: '0.5012');
  final _txCtrl = TextEditingController(text: '-5.0');
  final _rxSensCtrl = TextEditingController(text: '-14.4');
  final _rxMaxCtrl = TextEditingController(text: '0.5');
  final _distCtrl = TextEditingController(text: '5');
  final _connCtrl = TextEditingController(text: '2');
  final _spliceCtrl = TextEditingController(text: '2');
  double _atten = 0.35; // SMF 1310nm

  @override
  void dispose() {
    _dbmCtrl.dispose();
    _mwCtrl.dispose();
    _txCtrl.dispose();
    _rxSensCtrl.dispose();
    _rxMaxCtrl.dispose();
    _distCtrl.dispose();
    _connCtrl.dispose();
    _spliceCtrl.dispose();
    super.dispose();
  }

  void _onDbmChanged(String v) {
    final n = double.tryParse(v.trim());
    if (n == null) return;
    _mwCtrl.text = NetengUtils.dbmToMw(n).toStringAsPrecision(4);
    setState(() {});
  }

  void _onMwChanged(String v) {
    final n = double.tryParse(v.trim());
    if (n == null || n <= 0) return;
    _dbmCtrl.text = NetengUtils.mwToDbm(n).toStringAsFixed(2);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final budget = NetengUtils.calcOpticalBudget(
      txDbm: double.tryParse(_txCtrl.text) ?? -5.0,
      rxSensitivityDbm: double.tryParse(_rxSensCtrl.text) ?? -14.4,
      rxOverloadDbm: double.tryParse(_rxMaxCtrl.text) ?? 0.5,
      distanceKm: double.tryParse(_distCtrl.text) ?? 0,
      attenuationDbPerKm: _atten,
      connectorPairs: int.tryParse(_connCtrl.text) ?? 2,
      splices: int.tryParse(_spliceCtrl.text) ?? 0,
    );
    final tone = switch (budget.status) {
      'ok' => NpTone.ok,
      'warn' => NpTone.warn,
      _ => NpTone.err,
    };

    return LayoutBuilder(
      builder: (context, c) => ListView(
        padding: npPagePadding(c.maxWidth),
        children: [
          NpPageHeader(
            title: '光功率换算与光衰预算',
            subtitle: 'dBm ↔ mW 实时互转、光纤链路光衰余量评估与常见光模块 DDM 参考值',
            onBack: ctrl.closeActiveTool,
          ),
          const SizedBox(height: 14),
          NpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('光功率单位互转', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink)),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _dbmCtrl,
                        style: monoText(context, size: 14, weight: FontWeight.w600),
                        onChanged: _onDbmChanged,
                        decoration: const InputDecoration(labelText: 'dBm', hintText: '例如 -3.0'),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 10),
                      child: Icon(Icons.swap_horiz_rounded),
                    ),
                    Expanded(
                      child: TextField(
                        controller: _mwCtrl,
                        style: monoText(context, size: 14, weight: FontWeight.w600),
                        onChanged: _onMwChanged,
                        decoration: const InputDecoration(labelText: 'mW (毫瓦)', hintText: '例如 0.5'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final v in [0, -3, -6, -10, -15, -20])
                      NpFilterChip(
                        label: '$v dBm = ${NetengUtils.dbmToMw(v.toDouble()).toStringAsPrecision(2)} mW',
                        selected: false,
                        mono: true,
                        onTap: () {
                          _dbmCtrl.text = '$v';
                          _onDbmChanged('$v');
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          NpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('光纤链路光衰预算', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink)),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    _numField(context, '发光 Tx (dBm)', _txCtrl),
                    _numField(context, '灵敏度 (dBm)', _rxSensCtrl),
                    _numField(context, '过载点 (dBm)', _rxMaxCtrl),
                    _numField(context, '距离 (km)', _distCtrl),
                    _numField(context, '法兰对数 (0.3dB)', _connCtrl),
                    _numField(context, '熔接点 (0.1dB)', _spliceCtrl),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: NpDropdown<double>(
                        value: _atten,
                        height: 44,
                        items: const [
                          (0.35, '单模 1310nm (0.35 dB/km)'),
                          (0.22, '单模 1550nm (0.22 dB/km)'),
                          (3.0, '多模 850nm (3.0 dB/km)'),
                          (1.0, '多模 1300nm (1.0 dB/km)'),
                        ],
                        onChanged: (v) => setState(() => _atten = v),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                NpBanner(
                  title: '预计收光 ${budget.expectedRxDbm.toStringAsFixed(2)} dBm · 总衰耗 ${budget.totalLossDb.toStringAsFixed(2)} dB',
                  message: '${budget.verdict}（光纤 ${budget.fiberLossDb.toStringAsFixed(2)} + 连接器 ${budget.connectorLossDb.toStringAsFixed(2)} + 熔接 ${budget.spliceLossDb.toStringAsFixed(2)} dB）',
                  tone: tone,
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          const NpSectionHeader(title: '常见光模块收发光参考', subtitle: '典型 IEEE 802.3 / ITU-T 范围，具体请以模块厂商手册为准'),
          const SizedBox(height: 8),
          NpCard(
            padding: EdgeInsets.zero,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                columnSpacing: 18,
                headingRowHeight: 38,
                dataRowMinHeight: 36,
                dataRowMaxHeight: 42,
                columns: const [
                  DataColumn(label: Text('型号')),
                  DataColumn(label: Text('光纤')),
                  DataColumn(label: Text('波长')),
                  DataColumn(label: Text('距离')),
                  DataColumn(label: Text('发光 Tx (dBm)')),
                  DataColumn(label: Text('灵敏度')),
                  DataColumn(label: Text('过载')),
                ],
                rows: [
                  for (final m in kOpticalModules)
                    DataRow(cells: [
                      DataCell(Text(m.name, style: monoText(context, size: 12, weight: FontWeight.w600))),
                      DataCell(Text(m.fiber, style: const TextStyle(fontSize: 12))),
                      DataCell(Text(m.wave, style: monoText(context, size: 12))),
                      DataCell(Text(m.reach, style: monoText(context, size: 12))),
                      DataCell(Text(m.tx, style: monoText(context, size: 12))),
                      DataCell(Text(m.rxSens, style: monoText(context, size: 12, color: t.ok))),
                      DataCell(Text(m.rxMax, style: monoText(context, size: 12, color: t.warn))),
                    ]),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _numField(BuildContext context, String label, TextEditingController ctrl) {
    return SizedBox(
      width: 132,
      child: TextField(
        controller: ctrl,
        style: monoText(context, size: 13),
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(labelText: label, isDense: true),
      ),
    );
  }
}

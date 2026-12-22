import 'package:material_ui/material_ui.dart';

import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/address_converter.dart';
import '../../../core/widgets/np_components.dart';

class AddressConvertPage extends StatefulWidget {
  const AddressConvertPage({super.key});

  @override
  State<AddressConvertPage> createState() => _AddressConvertPageState();
}

class _AddressConvertPageState extends State<AddressConvertPage> {
  final _ipCtrl = TextEditingController(text: '192.168.1.1');
  final _macCtrl = TextEditingController(text: 'A4:83:E7:4B:19:C2');

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    final pending = ctrl.pending;
    if (pending?.toolInput != null) {
      final raw = ctrl.consumePending()!.toolInput!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          if (AddressConverter.convertMac(raw) != null) {
            _macCtrl.text = raw;
          } else {
            _ipCtrl.text = raw;
          }
        });
      });
    }
  }

  @override
  void dispose() {
    _ipCtrl.dispose();
    _macCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final ipRes = AddressConverter.convertIpv4(_ipCtrl.text);
    final macRes = AddressConverter.convertMac(_macCtrl.text);

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: 'IP / MAC 格式换算',
              subtitle: '支持 IP 进制互转（点分十进制 / 整数 / 十六进制 / 二进制）与 MAC 多厂商格式及 OUI 查询',
              onBack: ctrl.closeActiveTool,
              trailing: const NpPill('纯离线', tone: NpTone.ok),
            ),
            const SizedBox(height: 16),

            // IPv4 Converter
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('IPv4 进制换算', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink)),
                  const SizedBox(height: 4),
                  Text('可输入点分十进制、32 位整数、0x 十六进制或 32 位二进制', style: TextStyle(fontSize: 12, color: t.muted)),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _ipCtrl,
                    style: monoText(context, size: 13),
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(hintText: '192.168.1.1 / 3232235777 / 0xC0A80101'),
                  ),
                  const SizedBox(height: 10),
                  if (ipRes == null)
                    const NpBanner(message: '请输入有效的 IPv4 数值或点分地址', tone: NpTone.warn)
                  else ...[
                    NpKeyValueRow(label: '点分十进制', value: ipRes.dotted, copyValue: ipRes.dotted),
                    NpKeyValueRow(label: '无符号整数 (uint32)', value: '${ipRes.uint32}', copyValue: '${ipRes.uint32}'),
                    NpKeyValueRow(label: '十六进制', value: ipRes.hex, copyValue: ipRes.hex),
                    NpKeyValueRow(label: '32 位二进制', value: ipRes.binary, copyValue: ipRes.binary),
                    NpKeyValueRow(label: 'IPv4 映射 IPv6', value: ipRes.ipv4MappedIpv6, copyValue: ipRes.ipv4MappedIpv6),
                    NpKeyValueRow(label: '地址类型', value: ipRes.type, mono: false, showDivider: false),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),

            // MAC Converter
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('MAC 地址换算与离线 OUI 查询', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: t.ink)),
                  const SizedBox(height: 4),
                  Text('自动兼容冒号、连字符、华为/华三 4-4-4 短横线、思科点分或 12 位纯十六进制', style: TextStyle(fontSize: 12, color: t.muted)),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _macCtrl,
                    style: monoText(context, size: 13),
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(hintText: 'A4:83:E7:4B:19:C2 / 0835-712e-4913 / a483.e74b.19c2'),
                  ),
                  const SizedBox(height: 10),
                  if (macRes == null)
                    const NpBanner(message: '请输入包含 12 位十六进制字符的 MAC 地址', tone: NpTone.warn)
                  else ...[
                    NpKeyValueRow(label: '冒号大写 (Linux / macOS)', value: macRes.colonUpper, copyValue: macRes.colonUpper),
                    NpKeyValueRow(label: '冒号小写', value: macRes.colonLower, copyValue: macRes.colonLower),
                    NpKeyValueRow(label: '连字符大写 (Windows)', value: macRes.hyphenUpper, copyValue: macRes.hyphenUpper),
                    NpKeyValueRow(label: '华为 / 华三 (4-4-4 短横线)', value: macRes.huaweiLower, copyValue: macRes.huaweiLower),
                    NpKeyValueRow(label: '思科 / 锐捷 (点分)', value: macRes.ciscoLower, copyValue: macRes.ciscoLower),
                    NpKeyValueRow(label: '无分隔符', value: macRes.bareUpper, copyValue: macRes.bareUpper),
                    NpKeyValueRow(
                      label: '属性标志',
                      value: '',
                      trailing: Wrap(
                        spacing: 6,
                        children: [
                          NpPill(macRes.isLocalAdmin ? '本地管理 / 随机' : '全局唯一 (OUI)', tone: macRes.isLocalAdmin ? NpTone.warn : NpTone.ok, rounded: false),
                          NpPill(macRes.isMulticast ? '组播' : '单播', rounded: false),
                        ],
                      ),
                    ),
                    NpKeyValueRow(label: '离线厂商识别', value: macRes.vendor, mono: false, showDivider: false),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

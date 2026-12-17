import 'package:material_ui/material_ui.dart';

import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/subnet_math.dart';
import '../../../core/widgets/np_components.dart';

class SubnetCalcPage extends StatefulWidget {
  const SubnetCalcPage({super.key});

  @override
  State<SubnetCalcPage> createState() => _SubnetCalcPageState();
}

class _SubnetCalcPageState extends State<SubnetCalcPage> {
  String _tab = 'v4'; // v4 | vlsm | agg | v6

  // IPv4 tab
  final _ipCtrl = TextEditingController(text: '192.168.31.23');
  final _maskCtrl = TextEditingController(text: '255.255.255.0');
  int _prefix = 24;

  // VLSM tab
  final _vlsmBaseCtrl = TextEditingController(text: '10.0.0.0/24');
  final _vlsmReqCtrl = TextEditingController(text: '研发部:100\n办公区:50\n访客:20\n互联链路:2');

  // Aggregate & Contains tab
  final _aggCtrl = TextEditingController(
    text: '192.168.0.0/24\n192.168.1.0/24\n192.168.2.0/24\n192.168.3.0/24\n10.0.0.0/25\n10.0.0.128/25',
  );
  final _containsCidrCtrl = TextEditingController(text: '10.0.0.0/16');
  final _containsIpCtrl = TextEditingController(text: '10.0.12.8');

  // IPv6 tab
  final _v6Ctrl = TextEditingController(text: '240e:3b4:8a10::23/64');
  final _euiMacCtrl = TextEditingController(text: 'A4:83:E7:4B:19:C2');
  final _euiPrefixCtrl = TextEditingController(text: 'fe80::');

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    final pending = ctrl.pending;
    if (pending?.toolInput != null) {
      final raw = ctrl.consumePending()!.toolInput!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (raw.contains(':')) {
          setState(() {
            _tab = 'v6';
            _v6Ctrl.text = raw.contains('/') ? raw : '$raw/64';
          });
        } else {
          final parsed = SubnetMath.calculateIpv4(raw);
          if (parsed != null) {
            setState(() {
              _tab = 'v4';
              _ipCtrl.text = parsed.inputIp;
              _prefix = parsed.prefix;
              _maskCtrl.text = parsed.mask;
            });
          }
        }
      });
    }
  }

  @override
  void dispose() {
    _ipCtrl.dispose();
    _maskCtrl.dispose();
    _vlsmBaseCtrl.dispose();
    _vlsmReqCtrl.dispose();
    _aggCtrl.dispose();
    _containsCidrCtrl.dispose();
    _containsIpCtrl.dispose();
    _v6Ctrl.dispose();
    _euiMacCtrl.dispose();
    _euiPrefixCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = AppScope.of(context);
    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: '子网掩码计算器',
              subtitle: '纯离线 IPv4 / IPv6 掩码计算、反掩码、VLSM 拆分、CIDR 聚合与 EUI-64',
              onBack: ctrl.closeActiveTool,
              trailing: const NpPill('纯离线', tone: NpTone.ok),
            ),
            const SizedBox(height: 16),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: NpSegmented<String>(
                value: _tab,
                items: const [
                  ('v4', 'IPv4 计算'),
                  ('vlsm', 'VLSM 拆分'),
                  ('agg', '聚合与包含'),
                  ('v6', 'IPv6 与 EUI-64'),
                ],
                onChanged: (v) => setState(() => _tab = v),
              ),
            ),
            const SizedBox(height: 16),
            switch (_tab) {
              'v4' => _buildIpv4Tab(context),
              'vlsm' => _buildVlsmTab(context),
              'agg' => _buildAggTab(context),
              _ => _buildIpv6Tab(context),
            },
          ],
        );
      },
    );
  }

  Widget _buildIpv4Tab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final info = SubnetMath.calculateIpv4(_ipCtrl.text, prefixOverride: _ipCtrl.text.contains('/') ? null : _prefix);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('IPv4 地址或 CIDR', style: TextStyle(fontSize: 12, color: t.muted)),
                        const SizedBox(height: 6),
                        TextField(
                          controller: _ipCtrl,
                          style: monoText(context, size: 13),
                          onChanged: (v) {
                            if (v.contains('/')) {
                              final parsed = SubnetMath.calculateIpv4(v);
                              if (parsed != null) {
                                _prefix = parsed.prefix;
                                _maskCtrl.text = parsed.mask;
                              }
                            }
                            setState(() {});
                          },
                          decoration: const InputDecoration(hintText: '192.168.1.1 或 192.168.1.0/24'),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('子网掩码', style: TextStyle(fontSize: 12, color: t.muted)),
                        const SizedBox(height: 6),
                        TextField(
                          controller: _maskCtrl,
                          style: monoText(context, size: 13),
                          onChanged: (v) {
                            final p = SubnetMath.maskToPrefix(v);
                            if (p != null) {
                              setState(() {
                                _prefix = p;
                                if (_ipCtrl.text.contains('/')) {
                                  _ipCtrl.text = _ipCtrl.text.split('/').first;
                                }
                              });
                            }
                          },
                          decoration: const InputDecoration(hintText: '255.255.255.0'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('前缀长度 (CIDR)', style: TextStyle(fontSize: 12, color: t.muted)),
                  NpPill('/$_prefix', tone: NpTone.accent, mono: true),
                ],
              ),
              Slider(
                value: _prefix.toDouble(),
                min: 0,
                max: 32,
                divisions: 32,
                onChanged: (v) {
                  final p = v.round();
                  setState(() {
                    _prefix = p;
                    _maskCtrl.text = SubnetMath.intToIpv4(SubnetMath.prefixToMaskInt(p));
                    if (_ipCtrl.text.contains('/')) {
                      _ipCtrl.text = '${_ipCtrl.text.split('/').first}/$p';
                    }
                  });
                },
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final p in [8, 16, 20, 22, 24, 25, 26, 27, 28, 29, 30, 31, 32])
                    NpFilterChip(
                      label: '/$p',
                      selected: _prefix == p,
                      mono: true,
                      onTap: () {
                        setState(() {
                          _prefix = p;
                          _maskCtrl.text = SubnetMath.intToIpv4(SubnetMath.prefixToMaskInt(p));
                          if (_ipCtrl.text.contains('/')) {
                            _ipCtrl.text = '${_ipCtrl.text.split('/').first}/$p';
                          }
                        });
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (info == null)
          const NpBanner(message: '请输入有效的 IPv4 地址或 CIDR（如 192.168.10.25/22）', tone: NpTone.warn)
        else ...[
          // 32-bit binary visual bar
          NpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('32 位二进制划分（点击结果可复制）', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                    Wrap(
                      spacing: 8,
                      children: [
                        NpPill('网络位 ${info.prefix} bit', tone: NpTone.accent, rounded: false),
                        NpPill('主机位 ${32 - info.prefix} bit', rounded: false),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _BinaryBar(binaryWithDots: info.ipBinary, prefix: info.prefix),
              ],
            ),
          ),
          const SizedBox(height: 14),
          NpCard(
            child: Column(
              children: [
                NpKeyValueRow(label: '标准 CIDR', value: info.cidr, copyValue: info.cidr),
                NpKeyValueRow(label: '网络地址', value: info.network, copyValue: info.network),
                NpKeyValueRow(label: '广播地址', value: info.broadcast, copyValue: info.broadcast),
                NpKeyValueRow(label: '可用主机范围', value: '${info.firstHost}  –  ${info.lastHost}', copyValue: '${info.firstHost}-${info.lastHost}'),
                NpKeyValueRow(label: '总地址数', value: formatInt(info.totalAddresses), copyValue: '${info.totalAddresses}'),
                NpKeyValueRow(label: '可用主机数', value: formatInt(info.usableHosts), copyValue: '${info.usableHosts}', valueColor: t.ok),
                NpKeyValueRow(label: '子网掩码', value: info.mask, copyValue: info.mask),
                NpKeyValueRow(label: '反掩码 / 通配符 (Wildcard)', value: info.wildcard, copyValue: info.wildcard),
                NpKeyValueRow(label: '地址类型', value: info.ipType, mono: false, showDivider: false),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildVlsmTab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final reqs = <(String, int)>[];
    var idx = 1;
    for (final line in _vlsmReqCtrl.text.split(RegExp(r'[\r\n,，]+'))) {
      final s = line.trim();
      if (s.isEmpty) continue;
      if (s.contains(':') || s.contains('：')) {
        final parts = s.split(RegExp(r'[:：]'));
        final count = int.tryParse(parts.last.trim());
        if (count != null) reqs.add((parts.first.trim(), count));
      } else {
        final count = int.tryParse(s);
        if (count != null) reqs.add(('子网 ${idx++}', count));
      }
    }
    final res = SubnetMath.splitVlsm(_vlsmBaseCtrl.text, reqs);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('基础大网段', style: TextStyle(fontSize: 12, color: t.muted)),
              const SizedBox(height: 6),
              TextField(
                controller: _vlsmBaseCtrl,
                style: monoText(context, size: 13),
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(hintText: '10.0.0.0/24'),
              ),
              const SizedBox(height: 12),
              Text('所需子网主机数（每行一项，支持「名称:数量」或纯数字）', style: TextStyle(fontSize: 12, color: t.muted)),
              const SizedBox(height: 6),
              TextField(
                controller: _vlsmReqCtrl,
                maxLines: 5,
                style: monoText(context, size: 12),
                onChanged: (_) => setState(() {}),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (res.error != null) ...[
          NpBanner(message: res.error!, tone: NpTone.err),
          const SizedBox(height: 10),
        ],
        if (res.allocations.isNotEmpty)
          NpCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('VLSM 分配结果（剩余 ${res.remaining} 个地址）', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                      InkWell(
                        onTap: () {
                          final csv = [
                            '名称,需求主机,分配网段,掩码,可用范围,可用数',
                            ...res.allocations.map((a) => '${a.label},${a.requested},${a.subnet.cidr},${a.subnet.mask},${a.subnet.firstHost}-${a.subnet.lastHost},${a.subnet.usableHosts}'),
                          ].join('\n');
                          copyWithToast(context, csv, label: '已复制 VLSM CSV');
                        },
                        child: Text('复制 CSV', style: TextStyle(fontSize: 12, color: t.accent, fontWeight: FontWeight.w500)),
                      ),
                    ],
                  ),
                ),
                Divider(color: t.border),
                ...res.allocations.map((a) => Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
                      child: Wrap(
                        spacing: 12,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SizedBox(width: 90, child: Text(a.label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink))),
                          NpPill('需 ${a.requested} / 供 ${a.subnet.usableHosts}', tone: NpTone.ok, mono: true, rounded: false),
                          NpCopyable(display: a.subnet.cidr, style: monoText(context, size: 12, weight: FontWeight.w700, color: t.accent)),
                          Text('${a.subnet.firstHost} – ${a.subnet.lastHost}', style: monoText(context, size: 12, color: t.muted)),
                        ],
                      ),
                    )),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildAggTab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final lines = _aggCtrl.text.split(RegExp(r'[\r\n,，]+')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    final summarized = SubnetMath.summarizeIpv4(lines);
    final contained = SubnetMath.ipv4Contains(_containsCidrCtrl.text, _containsIpCtrl.text);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('CIDR 聚合 / 超网合并', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
              const SizedBox(height: 8),
              TextField(
                controller: _aggCtrl,
                maxLines: 5,
                style: monoText(context, size: 12),
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(hintText: '每行输入一个网段或 IP'),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('合并结果（${lines.length} → ${summarized.length} 条）', style: TextStyle(fontSize: 12, color: t.muted)),
                  if (summarized.isNotEmpty)
                    InkWell(
                      onTap: () => copyWithToast(context, summarized.join('\n'), label: '已复制合并结果'),
                      child: Text('复制全部', style: TextStyle(fontSize: 12, color: t.accent)),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: summarized
                    .map((s) => InkWell(
                          onTap: () => copyWithToast(context, s),
                          child: NpPill(s, tone: NpTone.accent, mono: true, rounded: false),
                        ))
                    .toList(),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('IP 包含判断', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _containsCidrCtrl,
                      style: monoText(context, size: 12),
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(hintText: '目标网段，如 10.0.0.0/16'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _containsIpCtrl,
                      style: monoText(context, size: 12),
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(hintText: '待测 IP，如 10.0.12.8'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  NpPill(contained ? '属于该网段' : '不属于', tone: contained ? NpTone.ok : NpTone.err),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildIpv6Tab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final info = SubnetMath.calculateIpv6(_v6Ctrl.text);
    final eui = SubnetMath.macToEui64(_euiMacCtrl.text, prefix64: _euiPrefixCtrl.text);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('IPv6 地址 / 前缀', style: TextStyle(fontSize: 12, color: t.muted)),
              const SizedBox(height: 6),
              TextField(
                controller: _v6Ctrl,
                style: monoText(context, size: 13),
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(hintText: '240e:3b4:8a10::23/64'),
              ),
              if (info != null) ...[
                const SizedBox(height: 12),
                NpKeyValueRow(label: '压缩格式', value: info.compressed, copyValue: info.compressed),
                NpKeyValueRow(label: '完整展开', value: info.expanded, copyValue: info.expanded),
                NpKeyValueRow(label: '前缀网络', value: '${info.networkCompressed}/${info.prefix}', copyValue: '${info.networkCompressed}/${info.prefix}'),
                NpKeyValueRow(label: '结束地址', value: info.endCompressed, copyValue: info.endCompressed),
                NpKeyValueRow(label: '地址数量', value: formatBigInt(info.totalAddresses)),
                NpKeyValueRow(label: '作用域类型', value: info.scope, mono: false, showDivider: false),
              ] else ...[
                const SizedBox(height: 10),
                const NpBanner(message: '请输入有效的 IPv6 地址或 CIDR', tone: NpTone.warn),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('MAC → EUI-64 IPv6 生成', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _euiPrefixCtrl,
                      style: monoText(context, size: 12),
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(hintText: '/64 前缀，如 fe80::'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _euiMacCtrl,
                      style: monoText(context, size: 12),
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(hintText: 'MAC 地址'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              NpKeyValueRow(
                label: '生成结果',
                value: eui ?? '请输入有效 MAC 与 /64 前缀',
                copyValue: eui,
                showDivider: false,
                valueColor: eui != null ? t.ok : t.muted,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _BinaryBar extends StatelessWidget {
  const _BinaryBar({required this.binaryWithDots, required this.prefix});
  final String binaryWithDots;
  final int prefix;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final octets = binaryWithDots.split('.');
    var bitIdx = 0;
    return Wrap(
      spacing: 10,
      runSpacing: 8,
      children: octets.map((oct) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: oct.split('').map((ch) {
            final isNet = bitIdx < prefix;
            bitIdx++;
            return Container(
              width: 17,
              height: 24,
              margin: const EdgeInsets.only(right: 1.5),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: isNet ? t.accentSoft : t.surface2,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: isNet ? t.accentBorder : t.border),
              ),
              child: Text(
                ch,
                style: kMonoStyle.copyWith(
                  fontSize: 12,
                  fontWeight: isNet ? FontWeight.w700 : FontWeight.w400,
                  color: isNet ? t.accent : t.muted,
                ),
              ),
            );
          }).toList(),
        );
      }).toList(),
    );
  }
}

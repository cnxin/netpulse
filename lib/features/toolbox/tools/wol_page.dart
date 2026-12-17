import 'package:material_ui/material_ui.dart';

import '../../../core/models/network_models.dart';
import '../../../core/services/lan_scanner_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/address_converter.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class WolPage extends StatefulWidget {
  const WolPage({super.key});

  @override
  State<WolPage> createState() => _WolPageState();
}

class _WolPageState extends State<WolPage> {
  final _nameCtrl = TextEditingController();
  final _macCtrl = TextEditingController();
  final _bcastCtrl = TextEditingController(text: '255.255.255.255');
  final _portCtrl = TextEditingController(text: '9');

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    final pending = ctrl.pending;
    if (pending?.toolInput != null) {
      final raw = ctrl.consumePending()!.toolInput!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _macCtrl.text = raw);
      });
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _macCtrl.dispose();
    _bcastCtrl.dispose();
    _portCtrl.dispose();
    super.dispose();
  }

  Future<void> _send(String mac, String bcast, int port) async {
    final err = await LanScannerService.sendWakeOnLan(mac: mac, broadcast: bcast, port: port);
    if (!mounted) return;
    showNotice(context, err ?? '已发送 Magic Packet → $mac ($bcast:$port)');
  }

  void _save(AppController ctrl) {
    final norm = AddressConverter.normalizeMac(_macCtrl.text);
    if (norm == null) {
      showNotice(context, '请输入有效的 MAC 地址');
      return;
    }
    final name = _nameCtrl.text.trim().isEmpty ? norm : _nameCtrl.text.trim();
    final bcast = _bcastCtrl.text.trim().isEmpty ? '255.255.255.255' : _bcastCtrl.text.trim();
    final port = int.tryParse(_portCtrl.text.trim()) ?? 9;
    ctrl.saveWolDevice(WolDevice(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: name,
      mac: norm,
      broadcast: bcast,
      port: port,
    ));
    _nameCtrl.clear();
    _macCtrl.clear();
    showNotice(context, '已保存唤醒主机：$name');
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: 'WOL 网络唤醒',
              subtitle: '向局域网发送 102 字节 UDP Magic Packet 远程开机（需目标主板/网卡开启 Wake-on-LAN）',
              onBack: ctrl.closeActiveTool,
              trailing: const NpPill('局域网离线', tone: NpTone.ok),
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
                          controller: _macCtrl,
                          style: monoText(context, size: 13),
                          decoration: const InputDecoration(hintText: '目标 MAC，如 A4:83:E7:4B:19:C2'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _nameCtrl,
                          style: TextStyle(fontSize: 13, color: t.ink),
                          decoration: const InputDecoration(hintText: '备注名称（保存时必填，可选）'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _bcastCtrl,
                          style: monoText(context, size: 12),
                          decoration: const InputDecoration(hintText: '广播地址 255.255.255.255'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 86,
                        child: TextField(
                          controller: _portCtrl,
                          keyboardType: TextInputType.number,
                          style: monoText(context, size: 12),
                          decoration: const InputDecoration(hintText: '端口 9'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.end,
                    children: [
                      NpGhostButton(label: '保存主机', height: 40, onPressed: () => _save(ctrl)),
                      NpCtaButton(
                        label: '立即唤醒',
                        icon: Icons.power_settings_new_rounded,
                        onPressed: () => _send(_macCtrl.text, _bcastCtrl.text, int.tryParse(_portCtrl.text) ?? 9),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            NpSectionHeader(title: '已保存的主机', subtitle: '共 ${ctrl.wolDevices.length} 台'),
            const SizedBox(height: 12),
            NpCard(
              padding: EdgeInsets.zero,
              child: ctrl.wolDevices.isEmpty
                  ? const NpEmptyState(message: '暂未保存 WOL 主机，也可在「局域网扫描」设备详情中直接唤醒')
                  : ListView.separated(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: ctrl.wolDevices.length,
                      separatorBuilder: (_, _) => Divider(color: t.border),
                      itemBuilder: (_, i) {
                        final d = ctrl.wolDevices[i];
                        return ListTile(
                          leading: const NpSquircleIcon(icon: Icons.desktop_windows_rounded, tone: NpTone.warn, size: 38),
                          title: Text(d.name, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                          subtitle: Text('${maskMac(d.mac, ctrl.privacyMode)} · ${d.broadcast}:${d.port}', style: monoText(context, size: 12, color: t.muted)),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              NpGhostButton(
                                label: '唤醒',
                                icon: Icons.power_settings_new_rounded,
                                height: 32,
                                pill: true,
                                onPressed: () => _send(d.mac, d.broadcast, d.port),
                              ),
                              IconButton(
                                icon: Icon(Icons.delete_outline_rounded, size: 18, color: t.muted),
                                onPressed: () => ctrl.deleteWolDevice(d.id),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/batch3_models.dart';
import '../../../core/services/system_info_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class WifiInfoPage extends StatefulWidget {
  const WifiInfoPage({super.key});

  @override
  State<WifiInfoPage> createState() => _WifiInfoPageState();
}

class _WifiInfoPageState extends State<WifiInfoPage> {
  WifiInfo? _info;
  bool _loading = true;
  bool _autoRefresh = false;
  Timer? _timer;
  final List<int> _qualityHistory = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final info = await SystemInfoService.readWifiInfo();
    if (!mounted) return;
    setState(() {
      _info = info;
      _loading = false;
      final q = info.qualityPercent;
      if (q != null) {
        _qualityHistory.add(q);
        if (_qualityHistory.length > 30) _qualityHistory.removeAt(0);
      }
    });
  }

  void _toggleAuto(bool v) {
    _timer?.cancel();
    setState(() => _autoRefresh = v);
    if (v) {
      _timer = Timer.periodic(const Duration(seconds: 3), (_) {
        if (!_loading) _load();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final info = _info;
    final q = info?.qualityPercent;
    final qTone = q == null
        ? NpTone.muted
        : (q >= 70 ? NpTone.ok : (q >= 45 ? NpTone.warn : NpTone.err));

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: 'Wi-Fi 信号与链路',
              subtitle: '查看当前无线网络 SSID、信道、协议模式、协商速率与信号强度趋势',
              onBack: ctrl.closeActiveTool,
              trailing: Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('定时采样', style: TextStyle(fontSize: 12, color: t.muted)),
                      const SizedBox(width: 4),
                      SizedBox(height: 24, child: Switch(value: _autoRefresh, onChanged: _toggleAuto)),
                    ],
                  ),
                  NpGhostButton(label: '刷新', icon: Icons.refresh_rounded, height: 34, onPressed: _loading ? null : _load),
                ],
              ),
            ),
            const SizedBox(height: 16),
            if (_loading && info == null)
              const Padding(padding: EdgeInsets.all(36), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
            else if (info != null) ...[
              if (info.note != null) ...[
                NpBanner(message: info.note!, tone: info.ssid == null ? NpTone.warn : NpTone.accent),
                const SizedBox(height: 12),
              ],
              if (info.ssid != null || q != null) ...[
                NpCard(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          NpSquircleIcon(icon: Icons.wifi_rounded, tone: qTone, size: 46),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(info.ssid ?? '已连接 Wi-Fi', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: t.ink)),
                                const SizedBox(height: 2),
                                Text(
                                  [info.phyMode, info.security].where((e) => e != null && e.isNotEmpty).join(' · '),
                                  style: TextStyle(fontSize: 12, color: t.muted),
                                ),
                              ],
                            ),
                          ),
                          if (q != null)
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text('$q%', style: monoText(context, size: 28, weight: FontWeight.w800, color: toneColors(t, qTone).$2)),
                                NpPill(info.qualityLabel, tone: qTone, rounded: false),
                              ],
                            ),
                        ],
                      ),
                      if (q != null) ...[
                        const SizedBox(height: 14),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            value: q / 100.0,
                            minHeight: 8,
                            backgroundColor: t.surface2,
                            color: toneColors(t, qTone).$2,
                          ),
                        ),
                      ],
                      if (_qualityHistory.length >= 2) ...[
                        const SizedBox(height: 14),
                        Text('信号质量趋势（最近 ${_qualityHistory.length} 次）', style: TextStyle(fontSize: 12, color: t.muted)),
                        const SizedBox(height: 6),
                        SizedBox(
                          height: 60,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: _qualityHistory.map((v) {
                              final col = v >= 70 ? t.ok : (v >= 45 ? t.warn : t.err);
                              return Expanded(
                                child: Container(
                                  height: (v / 100.0) * 56 + 4,
                                  margin: const EdgeInsets.symmetric(horizontal: 1.5),
                                  decoration: BoxDecoration(color: col, borderRadius: BorderRadius.circular(3)),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                NpCard(
                  child: Column(
                    children: [
                      if (info.rssiDbm != null)
                        NpKeyValueRow(label: '信号强度 (RSSI)', value: '${info.rssiDbm} dBm'),
                      if (info.noiseDbm != null)
                        NpKeyValueRow(label: '底噪 (Noise)', value: '${info.noiseDbm} dBm'),
                      if (info.channel != null)
                        NpKeyValueRow(label: '信道 (Channel)', value: info.channel!),
                      if (info.band != null)
                        NpKeyValueRow(label: '频段', value: info.band!),
                      if (info.txRateMbps != null)
                        NpKeyValueRow(label: '发送协商速率', value: '${info.txRateMbps} Mbps'),
                      if (info.rxRateMbps != null)
                        NpKeyValueRow(label: '接收协商速率', value: '${info.rxRateMbps} Mbps'),
                      if (info.bssid != null)
                        NpKeyValueRow(
                          label: 'BSSID (AP MAC)',
                          value: maskMac(info.bssid!, ctrl.privacyMode),
                          copyValue: info.bssid,
                        ),
                      NpKeyValueRow(
                        label: '采样时间',
                        value: info.sampledAt != null ? formatTimeHms(info.sampledAt!) : '—',
                        showDivider: false,
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ],
        );
      },
    );
  }
}

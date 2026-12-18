import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/data/oui_database.dart';
import '../../../core/models/batch3_models.dart';
import '../../../core/services/wifi_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/platform_info.dart';
import '../../../core/utils/wifi_math.dart';
import '../../../core/widgets/np_components.dart';

class WifiInfoPage extends StatefulWidget {
  const WifiInfoPage({super.key});

  @override
  State<WifiInfoPage> createState() => _WifiInfoPageState();
}

class _WifiInfoPageState extends State<WifiInfoPage> {
  String _tab = 'current'; // current | scan | channels
  WifiInfo? _info;
  WifiScanResult? _scanResult;
  bool _loadingInfo = true;
  bool _scanning = false;
  bool _autoRefresh = false;
  Timer? _timer;
  final List<int> _qualityHistory = [];

  final _searchCtrl = TextEditingController();
  String _bandFilter = 'all'; // all | 2.4 GHz | 5 GHz | 6 GHz
  String _sortBy = 'rssi'; // rssi | channel | ssid
  String _chartBand = '2.4 GHz';
  bool _chartBandInitialized = false;

  @override
  void initState() {
    super.initState();
    _loadCurrent();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCurrent() async {
    if (mounted) setState(() => _loadingInfo = true);
    final info = await WifiService.getCurrentWifi();
    if (!mounted) return;
    setState(() {
      _info = info;
      _loadingInfo = false;
      final q = info.qualityPercent;
      if (q != null) {
        _qualityHistory.add(q);
        if (_qualityHistory.length > 30) _qualityHistory.removeAt(0);
      }
      if (!_chartBandInitialized && info.band != null && info.band != '未知') {
        _chartBand = info.band!;
        _chartBandInitialized = true;
      }
    });
  }

  Future<void> _scan() async {
    if (_scanning) return;
    setState(() => _scanning = true);
    final res = await WifiService.scanNetworks(currentBssid: _info?.bssid);
    if (!mounted) return;
    setState(() {
      _scanResult = res;
      _scanning = false;
      if (!_chartBandInitialized && res.networks.isNotEmpty) {
        final c5 = res.networks.where((n) => n.band == '5 GHz').length;
        final c24 = res.networks.where((n) => n.band == '2.4 GHz').length;
        final c6 = res.networks.where((n) => n.band == '6 GHz').length;
        if (c5 >= c24 && c5 >= c6 && c5 > 0) {
          _chartBand = '5 GHz';
        } else if (c24 > 0) {
          _chartBand = '2.4 GHz';
        } else if (c6 > 0) {
          _chartBand = '6 GHz';
        }
        _chartBandInitialized = true;
      }
    });
  }

  Future<void> _requestPermission() async {
    final granted = await WifiService.requestLocationPermission();
    if (!mounted) return;
    if (granted) {
      showNotice(context, '已授予定位权限，正在重新读取...');
      await _loadCurrent();
      if (_tab != 'current') await _scan();
    } else if (PlatformInfo.isMacOS) {
      showNotice(context, '请在弹出的系统提示中允许定位；若未弹出可点击「打开定位设置」手动开启。');
    } else {
      showNotice(context, '未获取定位权限，请在系统设置中手动允许');
    }
  }

  void _toggleAuto(bool v) {
    _timer?.cancel();
    setState(() => _autoRefresh = v);
    if (v) {
      _timer = Timer.periodic(const Duration(seconds: 3), (_) {
        if (!_loadingInfo) _loadCurrent();
      });
    }
  }

  void _switchTab(String next) {
    if (_tab == next) return;
    setState(() => _tab = next);
    if ((next == 'scan' || next == 'channels') && _scanResult == null && !_scanning) {
      _scan();
    }
  }

  void _copyScanTsv(List<WifiNetwork> list) {
    const header = 'SSID\tBSSID\tBand\tChannel\tWidthMHz\tFreqMHz\tRSSI\tQuality%\tPHY\tSecurity\tVendor\tCurrent';
    final rows = list.map((n) => [
          n.displaySsid,
          n.bssid ?? '—',
          n.band,
          n.channel?.toString() ?? '—',
          '${n.channelWidthMhz}',
          n.frequencyMhz?.toString() ?? '—',
          n.rssiDbm?.toString() ?? '—',
          '${n.qualityPercent}',
          n.phyMode ?? '—',
          n.security ?? '—',
          n.vendor ?? '—',
          n.isCurrent ? 'yes' : '',
        ].join('\t'));
    copyWithToast(context, [header, ...rows].join('\n'), label: '已复制 ${list.length} 条 Wi-Fi 扫描结果');
  }

  NpTone _toneForQuality(int? q) {
    if (q == null) return NpTone.muted;
    if (q >= 70) return NpTone.ok;
    if (q >= 45) return NpTone.warn;
    return NpTone.err;
  }

  Widget _permissionBanner({
    required String message,
    required bool needsPermission,
    required bool locDisabled,
    NpTone tone = NpTone.warn,
  }) {
    final actions = <Widget>[];
    if (needsPermission && (PlatformInfo.isAndroid || PlatformInfo.isMacOS)) {
      actions.add(NpGhostButton(
        label: '申请定位权限',
        height: 30,
        onPressed: _requestPermission,
      ));
    }
    if ((needsPermission || locDisabled) &&
        (PlatformInfo.isAndroid || PlatformInfo.isWindows || PlatformInfo.isMacOS)) {
      actions.add(NpGhostButton(
        label: '打开定位设置',
        height: 30,
        onPressed: () => WifiService.openLocationSettings(),
      ));
    }
    return NpBanner(
      message: message,
      tone: tone,
      action: actions.isEmpty
          ? null
          : Wrap(spacing: 6, runSpacing: 6, children: actions),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final scanCount = _scanResult?.networks.length;

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: 'Wi-Fi 扫描与分析',
              subtitle: '查看当前无线链路信号与速率、扫描周边 Wi-Fi 热点并分析 2.4 / 5 / 6 GHz 信道拥挤度',
              onBack: ctrl.closeActiveTool,
              trailing: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_tab == 'current')
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('定时采样', style: TextStyle(fontSize: 12, color: t.muted)),
                        const SizedBox(width: 4),
                        SizedBox(height: 24, child: Switch(value: _autoRefresh, onChanged: _toggleAuto)),
                      ],
                    ),
                  NpGhostButton(
                    label: _tab == 'current' ? '刷新' : (_scanning ? '扫描中' : '重新扫描'),
                    icon: Icons.refresh_rounded,
                    height: 34,
                    onPressed: _tab == 'current'
                        ? (_loadingInfo ? null : _loadCurrent)
                        : (_scanning ? null : _scan),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: NpSegmented<String>(
                  key: const Key('wifi_tab_segmented'),
                  value: _tab,
                  items: [
                    ('current', '当前链路'),
                    ('scan', scanCount != null ? '周边扫描 ($scanCount)' : '周边扫描'),
                    ('channels', '信道分析'),
                  ],
                  onChanged: _switchTab,
                ),
              ),
            ),
            const SizedBox(height: 14),
            if (_tab == 'current')
              _buildCurrentTab(context, t, ctrl)
            else if (_tab == 'scan')
              _buildScanTab(context, t, ctrl)
            else
              _buildChannelTab(context, t, ctrl),
          ],
        );
      },
    );
  }

  Widget _buildCurrentTab(BuildContext context, NetPulseTokens t, AppController ctrl) {
    final info = _info;
    if (_loadingInfo && info == null) {
      return const Padding(
        padding: EdgeInsets.all(40),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    if (info == null) return const SizedBox.shrink();

    final q = info.qualityPercent;
    final qTone = _toneForQuality(q);
    final vendor = info.bssid != null ? lookupOuiVendor(info.bssid!) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (info.note != null) ...[
          _permissionBanner(
            message: info.note!,
            needsPermission: info.needsLocationPermission,
            locDisabled: false,
            tone: info.hasConnectionData ? NpTone.accent : NpTone.warn,
          ),
          const SizedBox(height: 12),
        ],
        if (!info.hasConnectionData)
          NpCard(
            child: NpEmptyState(
              icon: Icons.wifi_off_rounded,
              message: PlatformInfo.isIOS
                  ? 'iOS 系统沙盒限制无法直接读取 Wi-Fi 信道与 RSSI'
                  : '当前未连接 Wi-Fi（或缺少定位权限）',
              action: PlatformInfo.isIOS
                  ? null
                  : NpGhostButton(
                      label: '扫描周边 Wi-Fi',
                      icon: Icons.radar_rounded,
                      onPressed: () => _switchTab('scan'),
                    ),
            ),
          )
        else ...[
          NpCard(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    NpSquircleIcon(icon: Icons.wifi_rounded, tone: qTone, size: 46),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            info.isRedacted
                                ? '（已连接 · 需定位权限显示名称）'
                                : (info.ssid ?? '已连接 Wi-Fi'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: t.ink),
                          ),
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              if (info.band != null)
                                NpPill(info.band!, tone: NpTone.accent, mono: true),
                              if (info.channelNumber != null)
                                NpPill(
                                  info.channelWidthMhz != null
                                      ? 'CH ${info.channelNumber} · ${info.channelWidthMhz}MHz'
                                      : 'CH ${info.channelNumber}',
                                  tone: NpTone.violet,
                                  mono: true,
                                ),
                              if (info.phyMode != null) NpPill(info.phyMode!),
                              if (info.security != null)
                                NpPill(
                                  info.security!,
                                  tone: info.security == '开放' ? NpTone.warn : NpTone.muted,
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (q != null || info.rssiDbm != null) ...[
                      const SizedBox(width: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            q != null ? '$q%' : '${info.rssiDbm} dBm',
                            style: monoText(
                              context,
                              size: 26,
                              weight: FontWeight.w800,
                              color: toneColors(t, qTone).$2,
                            ),
                          ),
                          if (info.rssiDbm != null && q != null)
                            Text(
                              '${info.rssiDbm} dBm · ${info.qualityLabel}',
                              style: monoText(context, size: 11, color: t.muted),
                            )
                          else
                            NpPill(info.qualityLabel, tone: qTone, rounded: false),
                        ],
                      ),
                    ],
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
                if (info.snrDb != null)
                  NpKeyValueRow(label: '信噪比 (SNR)', value: '${info.snrDb} dB'),
                NpKeyValueRow(
                  label: '信道 (Channel)',
                  value: info.channel ?? (info.channelNumber != null ? 'CH ${info.channelNumber}' : '—'),
                ),
                if (info.frequencyMhz != null)
                  NpKeyValueRow(label: '中心频率', value: '${info.frequencyMhz} MHz'),
                if (info.band != null)
                  NpKeyValueRow(label: '频段', value: info.band!),
                if (info.channelWidthMhz != null)
                  NpKeyValueRow(label: '信道频宽', value: '${info.channelWidthMhz} MHz'),
                if (info.txRateMbps != null)
                  NpKeyValueRow(label: '发送协商速率', value: '${info.txRateMbps} Mbps'),
                if (info.rxRateMbps != null)
                  NpKeyValueRow(label: '接收协商速率', value: '${info.rxRateMbps} Mbps'),
                if (info.bssid != null)
                  NpKeyValueRow(
                    label: 'BSSID (AP MAC)',
                    value: vendor != null
                        ? '${maskMac(info.bssid!, ctrl.privacyMode)} ($vendor)'
                        : maskMac(info.bssid!, ctrl.privacyMode),
                    copyValue: info.bssid,
                  ),
                if (info.interfaceName != null)
                  NpKeyValueRow(label: '无线网卡', value: info.interfaceName!, mono: false),
                if (info.countryCode != null)
                  NpKeyValueRow(label: '国家/地区码', value: info.countryCode!),
                if (info.source != null)
                  NpKeyValueRow(label: '采集引擎', value: info.source!),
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
    );
  }

  Widget _buildScanTab(BuildContext context, NetPulseTokens t, AppController ctrl) {
    final res = _scanResult;
    final all = res?.networks ?? const <WifiNetwork>[];
    final q = _searchCtrl.text.trim().toLowerCase();
    final c24 = all.where((n) => n.band == '2.4 GHz').length;
    final c5 = all.where((n) => n.band == '5 GHz').length;
    final c6 = all.where((n) => n.band == '6 GHz').length;

    final filtered = all.where((n) {
      if (_bandFilter != 'all' && n.band != _bandFilter) return false;
      if (q.isEmpty) return true;
      return n.displaySsid.toLowerCase().contains(q) ||
          (n.bssid?.toLowerCase().contains(q) ?? false) ||
          (n.vendor?.toLowerCase().contains(q) ?? false) ||
          (n.channel?.toString() == q);
    }).toList();

    filtered.sort((a, b) {
      if (_sortBy == 'channel') {
        final cmp = (a.channel ?? 999).compareTo(b.channel ?? 999);
        if (cmp != 0) return cmp;
      } else if (_sortBy == 'ssid') {
        final cmp = a.displaySsid.toLowerCase().compareTo(b.displaySsid.toLowerCase());
        if (cmp != 0) return cmp;
      }
      return b.effectiveRssiDbm.compareTo(a.effectiveRssiDbm);
    });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (_) => setState(() {}),
                      style: const TextStyle(fontSize: 13),
                      decoration: const InputDecoration(
                        hintText: '搜索 SSID、BSSID、厂商或信道号...',
                        prefixIcon: Icon(Icons.search_rounded, size: 18),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  NpCtaButton(
                    key: const Key('wifi_scan_btn'),
                    label: _scanning ? '扫描中' : '立即扫描',
                    icon: Icons.radar_rounded,
                    loading: _scanning,
                    onPressed: _scan,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  NpFilterChip(
                    label: '全部',
                    count: all.length,
                    selected: _bandFilter == 'all',
                    onTap: () => setState(() => _bandFilter = 'all'),
                  ),
                  NpFilterChip(
                    label: '2.4G',
                    count: c24,
                    selected: _bandFilter == '2.4 GHz',
                    mono: true,
                    onTap: () => setState(() => _bandFilter = '2.4 GHz'),
                  ),
                  NpFilterChip(
                    label: '5G',
                    count: c5,
                    selected: _bandFilter == '5 GHz',
                    mono: true,
                    onTap: () => setState(() => _bandFilter = '5 GHz'),
                  ),
                  NpFilterChip(
                    label: '6G',
                    count: c6,
                    selected: _bandFilter == '6 GHz',
                    mono: true,
                    onTap: () => setState(() => _bandFilter = '6 GHz'),
                  ),
                  NpDropdown<String>(
                    value: _sortBy,
                    height: 32,
                    items: const [
                      ('rssi', '按信号强弱'),
                      ('channel', '按信道号'),
                      ('ssid', '按名称'),
                    ],
                    onChanged: (v) => setState(() => _sortBy = v),
                  ),
                  if (filtered.isNotEmpty)
                    NpGhostButton(
                      label: '复制列表',
                      icon: Icons.copy_rounded,
                      height: 32,
                      onPressed: () => _copyScanTsv(filtered),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (res?.note != null) ...[
          const SizedBox(height: 12),
          _permissionBanner(
            message: res!.note!,
            needsPermission: res.needsLocationPermission,
            locDisabled: res.locationServiceDisabled,
            tone: all.isEmpty ? NpTone.warn : NpTone.accent,
          ),
        ],
        const SizedBox(height: 12),
        if (res != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: NpSectionHeader(
              title: '周边 Wi-Fi 列表',
              subtitle: '共 ${filtered.length} / ${all.length} 个热点 · 扫描于 ${formatTimeHms(res.scannedAt)}',
              trailing: res.source != null ? NpPill(res.source!, tone: NpTone.accent) : null,
            ),
          ),
        if (_scanning && all.isEmpty)
          const Padding(
            padding: EdgeInsets.all(40),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else if (filtered.isEmpty)
          NpCard(
            child: NpEmptyState(
              icon: Icons.wifi_find_rounded,
              message: all.isEmpty
                  ? (res?.supported == false ? '当前平台不支持扫描周边 Wi-Fi' : '未发现周边 Wi-Fi 热点，请确认无线开关与定位权限已开启')
                  : '没有符合筛选条件的热点',
            ),
          )
        else
          NpCard(
            padding: EdgeInsets.zero,
            child: ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: filtered.length,
              separatorBuilder: (_, _) => Divider(height: 1, color: t.border),
              itemBuilder: (_, i) => _buildApRow(context, t, ctrl, filtered[i]),
            ),
          ),
      ],
    );
  }

  Widget _buildApRow(BuildContext context, NetPulseTokens t, AppController ctrl, WifiNetwork n) {
    final q = n.qualityPercent;
    final tone = _toneForQuality(q);
    final (_, fg, _) = toneColors(t, tone);
    final signalIcon = q >= 75
        ? Icons.wifi_rounded
        : (q >= 45 ? Icons.wifi_2_bar_rounded : Icons.wifi_1_bar_rounded);

    return Container(
      color: n.isCurrent ? t.accentSoft.withValues(alpha: 0.35) : null,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 58,
            child: Column(
              children: [
                Icon(signalIcon, size: 22, color: fg),
                const SizedBox(height: 2),
                Text(
                  '${n.effectiveRssiDbm}',
                  style: monoText(context, size: 12, weight: FontWeight.w700, color: fg),
                ),
                Text(
                  'dBm · $q%',
                  style: monoText(context, size: 9.5, color: t.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        n.displaySsid,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: n.isCurrent ? FontWeight.w700 : FontWeight.w600,
                          color: (n.isHidden || n.isRedacted) ? t.muted : t.ink,
                        ),
                      ),
                    ),
                    if (n.isCurrent) ...[
                      const SizedBox(width: 6),
                      const NpPill('当前', tone: NpTone.ok, dot: true),
                    ],
                  ],
                ),
                const SizedBox(height: 5),
                Wrap(
                  spacing: 5,
                  runSpacing: 4,
                  children: [
                    NpPill(
                      n.bandShort,
                      tone: n.band == '5 GHz'
                          ? NpTone.accent
                          : (n.band == '6 GHz' ? NpTone.violet : NpTone.muted),
                      mono: true,
                      rounded: false,
                    ),
                    if (n.channel != null)
                      NpPill(
                        'CH ${n.channel} · ${n.channelWidthMhz}MHz',
                        mono: true,
                        rounded: false,
                      ),
                    if (n.phyMode != null) NpPill(n.phyMode!, rounded: false),
                    if (n.security != null)
                      NpPill(
                        n.security!,
                        tone: n.isOpen ? NpTone.warn : NpTone.muted,
                        rounded: false,
                      ),
                  ],
                ),
                if (n.bssid != null) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Flexible(
                        child: NpCopyable(
                          display: maskMac(n.bssid!, ctrl.privacyMode),
                          rawToCopy: n.bssid,
                          style: monoText(context, size: 11, color: t.muted),
                        ),
                      ),
                      if (n.vendor != null && n.vendor!.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            '· ${n.vendor!}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: t.muted),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildChannelTab(BuildContext context, NetPulseTokens t, AppController ctrl) {
    final res = _scanResult;
    final all = res?.networks ?? const <WifiNetwork>[];
    final c24 = all.where((n) => n.band == '2.4 GHz').length;
    final c5 = all.where((n) => n.band == '5 GHz').length;
    final c6 = all.where((n) => n.band == '6 GHz').length;
    final bandAps = all.where((n) => n.band == _chartBand && n.channel != null).toList();
    final rec = WifiMath.recommendChannel(all, _chartBand);

    // Group occupied primary channels
    final byChannel = <int, List<WifiNetwork>>{};
    for (final ap in bandAps) {
      byChannel.putIfAbsent(ap.channel!, () => []).add(ap);
    }
    final sortedChannels = byChannel.keys.toList()..sort();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            NpFilterChip(
              label: '2.4 GHz',
              count: c24,
              mono: true,
              selected: _chartBand == '2.4 GHz',
              onTap: () => setState(() => _chartBand = '2.4 GHz'),
            ),
            NpFilterChip(
              label: '5 GHz',
              count: c5,
              mono: true,
              selected: _chartBand == '5 GHz',
              onTap: () => setState(() => _chartBand = '5 GHz'),
            ),
            NpFilterChip(
              label: '6 GHz',
              count: c6,
              mono: true,
              selected: _chartBand == '6 GHz',
              onTap: () => setState(() => _chartBand = '6 GHz'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (rec.channel != null) ...[
          NpCard(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                NpSquircleIcon(icon: Icons.auto_awesome_rounded, tone: NpTone.ok, size: 40),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '推荐 $_chartBand 信道：CH ${rec.channel}',
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink),
                      ),
                      const SizedBox(height: 2),
                      Text(rec.reason, style: TextStyle(fontSize: 12, color: t.muted)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        NpCard(
          padding: const EdgeInsets.fromLTRB(12, 14, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '$_chartBand 信道频谱分布',
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink),
                  ),
                  Text(
                    '${bandAps.length} 个热点 · 纵轴 dBm',
                    style: monoText(context, size: 11, color: t.muted),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (_scanning && all.isEmpty)
                const SizedBox(
                  height: 200,
                  child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                )
              else if (bandAps.isEmpty)
                SizedBox(
                  height: 160,
                  child: Center(
                    child: Text(
                      all.isEmpty ? '请先执行一次周边扫描' : '$_chartBand 频段暂未发现周边热点',
                      style: TextStyle(fontSize: 12.5, color: t.muted),
                    ),
                  ),
                )
              else
                SizedBox(
                  key: const Key('wifi_channel_chart'),
                  height: 220,
                  width: double.infinity,
                  child: CustomPaint(
                    painter: _WifiChannelChartPainter(
                      networks: bandAps,
                      band: _chartBand,
                      tokens: t,
                      textDirection: Directionality.of(context),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (sortedChannels.isNotEmpty) ...[
          const SizedBox(height: 12),
          const NpSectionHeader(title: '主信道占用统计', subtitle: '按主信道汇总热点数量与最强信号'),
          const SizedBox(height: 8),
          NpCard(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Column(
              children: [
                for (var i = 0; i < sortedChannels.length; i++) ...[
                  _buildChannelStatRow(
                    context,
                    t,
                    sortedChannels[i],
                    byChannel[sortedChannels[i]]!,
                    isRecommended: sortedChannels[i] == rec.channel,
                  ),
                  if (i < sortedChannels.length - 1) Divider(height: 1, color: t.border),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildChannelStatRow(
    BuildContext context,
    NetPulseTokens t,
    int ch,
    List<WifiNetwork> aps, {
    required bool isRecommended,
  }) {
    final strongest = aps.map((e) => e.effectiveRssiDbm).reduce(math.max);
    final hasCurrent = aps.any((e) => e.isCurrent);
    final ratio = ((strongest + 100) / 70.0).clamp(0.08, 1.0);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        children: [
          SizedBox(
            width: 56,
            child: Text('CH $ch', style: monoText(context, size: 12.5, weight: FontWeight.w700, color: t.ink)),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: ratio,
                minHeight: 7,
                backgroundColor: t.surface2,
                color: hasCurrent ? t.ok : (aps.length >= 3 ? t.err : (aps.length == 2 ? t.warn : t.chart1)),
              ),
            ),
          ),
          const SizedBox(width: 10),
          if (isRecommended) ...[
            const NpPill('推荐', tone: NpTone.ok, rounded: false),
            const SizedBox(width: 6),
          ],
          Text(
            '${aps.length} 个 · $strongest dBm',
            style: monoText(context, size: 11.5, color: t.muted),
          ),
        ],
      ),
    );
  }
}

class _WifiChannelChartPainter extends CustomPainter {
  _WifiChannelChartPainter({
    required this.networks,
    required this.band,
    required this.tokens,
    required this.textDirection,
  });

  final List<WifiNetwork> networks;
  final String band;
  final NetPulseTokens tokens;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    const leftPad = 36.0;
    const rightPad = 10.0;
    const topPad = 18.0;
    const bottomPad = 24.0;
    final plotW = math.max(1.0, size.width - leftPad - rightPad);
    final plotH = math.max(1.0, size.height - topPad - bottomPad);

    const minRssi = -100.0;
    const maxRssi = -30.0;

    final (double minFreq, double maxFreq, List<int> ticks) = switch (band) {
      '2.4 GHz' => (2397.0, 2498.0, const [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14]),
      '5 GHz' => (5160.0, 5865.0, WifiMath.all5Ticks),
      _ => (5930.0, 7130.0, const [5, 37, 69, 101, 133, 165, 197, 229]),
    };

    double xForFreq(double f) => leftPad + ((f - minFreq) / (maxFreq - minFreq)) * plotW;
    double yForRssi(double r) => topPad + (1.0 - ((r.clamp(minRssi, maxRssi) - minRssi) / (maxRssi - minRssi))) * plotH;

    final gridPaint = Paint()
      ..color = tokens.border
      ..strokeWidth = 0.8;

    // Horizontal RSSI grid lines
    for (final r in const [-30, -50, -70, -90, -100]) {
      final y = yForRssi(r.toDouble());
      canvas.drawLine(Offset(leftPad, y), Offset(leftPad + plotW, y), gridPaint);
      _drawText(
        canvas,
        '$r',
        Offset(leftPad - 4, y - 6),
        alignRight: true,
        color: tokens.muted,
        size: 9.5,
      );
    }

    // Vertical channel ticks
    for (final ch in ticks) {
      final f = WifiMath.channelToFrequency(ch, band);
      if (f == null) continue;
      final x = xForFreq(f.toDouble());
      if (x < leftPad || x > leftPad + plotW) continue;
      canvas.drawLine(Offset(x, topPad + plotH), Offset(x, topPad + plotH + 4), gridPaint);
      _drawText(
        canvas,
        '$ch',
        Offset(x, topPad + plotH + 6),
        center: true,
        color: (band == '2.4 GHz' && (ch == 1 || ch == 6 || ch == 11)) ? tokens.ink2 : tokens.muted,
        size: 9.5,
        bold: band == '2.4 GHz' && (ch == 1 || ch == 6 || ch == 11),
      );
    }

    final palette = <Color>[
      tokens.accent,
      tokens.chart2,
      tokens.violet,
      tokens.warn,
      tokens.chart3,
      tokens.err,
    ];

    // Clip spectrum curves inside the plot area
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(leftPad, topPad, plotW, plotH));

    // Draw weaker APs first so stronger / current AP stays crisp on top
    final ordered = List<WifiNetwork>.from(networks)
      ..sort((a, b) {
        if (a.isCurrent != b.isCurrent) return a.isCurrent ? 1 : -1;
        return a.effectiveRssiDbm.compareTo(b.effectiveRssiDbm);
      });

    for (var i = 0; i < ordered.length; i++) {
      final ap = ordered[i];
      final ch = ap.channel;
      if (ch == null) continue;
      final center = (ap.frequencyMhz ?? WifiMath.channelToFrequency(ch, band))?.toDouble();
      if (center == null) continue;
      final spanMhz = band == '2.4 GHz'
          ? math.max(22.0, ap.channelWidthMhz.toDouble())
          : math.max(20.0, ap.channelWidthMhz.toDouble());
      final half = spanMhz / 2.0;
      final xStart = xForFreq(center - half);
      final xEnd = xForFreq(center + half);
      final yBase = topPad + plotH;
      final yPeak = yForRssi(ap.effectiveRssiDbm.toDouble());
      final amp = math.max(2.0, yBase - yPeak);

      final color = ap.isCurrent ? tokens.ok : palette[i % palette.length];
      final path = Path()..moveTo(xStart, yBase);
      const steps = 28;
      for (var s = 0; s <= steps; s++) {
        final u = (s / steps) * 2.0 - 1.0; // -1..1
        // Smooth raised-cosine / bell curve representing channel power envelope
        final envelope = math.pow(math.cos(u * math.pi / 2.0), 1.4).toDouble();
        final x = xStart + (s / steps) * (xEnd - xStart);
        final y = yBase - amp * envelope;
        path.lineTo(x, y);
      }
      path.lineTo(xEnd, yBase);

      final fillPath = Path.from(path)..close();
      canvas.drawPath(
        fillPath,
        Paint()
          ..color = color.withValues(alpha: ap.isCurrent ? 0.22 : 0.11)
          ..style = PaintingStyle.fill,
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = color.withValues(alpha: ap.isCurrent ? 1.0 : 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = ap.isCurrent ? 2.2 : 1.5,
      );
    }
    canvas.restore();

    // Draw labels for top 6 strongest APs (plus current)
    final labeled = ordered.reversed.take(7).toList();
    for (final ap in labeled) {
      final ch = ap.channel;
      if (ch == null) continue;
      final center = (ap.frequencyMhz ?? WifiMath.channelToFrequency(ch, band))?.toDouble();
      if (center == null) continue;
      final x = xForFreq(center).clamp(leftPad + 16, leftPad + plotW - 16);
      final y = (yForRssi(ap.effectiveRssiDbm.toDouble()) - 13).clamp(2.0, topPad + plotH - 14);
      final rawName = ap.isRedacted || ap.isHidden || ap.ssid == null ? 'CH$ch' : ap.ssid!;
      final short = rawName.length > 10 ? '${rawName.substring(0, 9)}…' : rawName;
      _drawText(
        canvas,
        short,
        Offset(x, y),
        center: true,
        color: ap.isCurrent ? tokens.ok : tokens.ink2,
        size: 9.5,
        bold: ap.isCurrent,
      );
    }
  }

  void _drawText(
    Canvas canvas,
    String text,
    Offset pos, {
    required Color color,
    required double size,
    bool center = false,
    bool alignRight = false,
    bool bold = false,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: size,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      textDirection: textDirection,
      maxLines: 1,
    )..layout();
    var dx = pos.dx;
    if (center) dx -= tp.width / 2;
    if (alignRight) dx -= tp.width;
    tp.paint(canvas, Offset(dx, pos.dy));
  }

  @override
  bool shouldRepaint(covariant _WifiChannelChartPainter oldDelegate) =>
      oldDelegate.networks != networks || oldDelegate.band != band || oldDelegate.tokens != tokens;
}

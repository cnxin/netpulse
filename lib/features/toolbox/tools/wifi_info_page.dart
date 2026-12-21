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
import '../../../core/utils/wifi_analyzer.dart';
import '../../../core/utils/wifi_math.dart';
import '../../../core/widgets/np_components.dart';
import 'wifi_health_page.dart';

class WifiInfoPage extends StatefulWidget {
  const WifiInfoPage({super.key});

  @override
  State<WifiInfoPage> createState() => _WifiInfoPageState();
}

class _WifiInfoPageState extends State<WifiInfoPage> {
  String _tab = 'current'; // current | scan | channels
  WifiInfo? _info;
  WifiScanResult? _scanResult;
  WifiHealthReport? _report;
  bool _loadingInfo = true;
  bool _scanning = false;
  bool _autoRefresh = false;
  Timer? _timer;
  final List<int> _qualityHistory = [];

  final _searchCtrl = TextEditingController();
  String _groupMode = 'ap'; // ap | ssid | raw
  String _bandFilter = 'all'; // all | 2.4 GHz | 5 GHz | 6 GHz
  bool _warnOnly = false;
  String _sortBy = 'rssi'; // rssi | channel | ssid
  String _chartBand = '2.4 GHz';
  bool _chartBandInitialized = false;
  final Set<String> _expandedApKeys = {};
  Set<String> _highlightApKeys = {};
  Set<String> _highlightSsids = {};
  String? _highlightBanner;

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
    final report = WifiAnalyzer.analyze(res.networks);
    setState(() {
      _scanResult = res;
      _report = report;
      _scanning = false;
      _highlightApKeys = {};
      _highlightSsids = {};
      _highlightBanner = null;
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

  NpTone _toneForSeverity(WifiIssueSeverity sev) => switch (sev) {
        WifiIssueSeverity.high => NpTone.err,
        WifiIssueSeverity.medium => NpTone.warn,
        WifiIssueSeverity.info => NpTone.muted,
      };

  Future<void> _openHealthSubpage(WifiHealthReport report) async {
    final action = await Navigator.of(context).push<WifiHealthJumpAction>(
      MaterialPageRoute(
        builder: (_) => WifiHealthPage(
          report: report,
          scannedAt: _scanResult?.scannedAt,
        ),
      ),
    );
    if (!mounted || action == null) return;
    setState(() {
      _tab = action.targetTab;
      if (action.targetTab == 'channels' && action.bandFilter != null && action.bandFilter != 'all') {
        _chartBand = action.bandFilter!;
        _chartBandInitialized = true;
      }
      if (action.groupMode != null) {
        _groupMode = action.groupMode!;
      }
      if (action.bandFilter != null) {
        _bandFilter = action.bandFilter!;
      }
      _warnOnly = false;
      _highlightApKeys = action.highlightApKeys.toSet();
      _highlightSsids = action.highlightSsids.toSet();
      _highlightBanner = action.bannerLabel.isNotEmpty ? action.bannerLabel : null;
      if (action.highlightApKeys.isNotEmpty) {
        _expandedApKeys.addAll(action.highlightApKeys);
      }
    });
  }

  void _clearHighlight() {
    setState(() {
      _highlightApKeys = {};
      _highlightSsids = {};
      _highlightBanner = null;
      _bandFilter = 'all';
      _warnOnly = false;
    });
  }

  static String _maskBaseMac(String baseMac, bool privacyMode) {
    if (!privacyMode) return baseMac;
    final parts = baseMac.split(':');
    if (parts.length == 6) {
      return '${parts[0]}:${parts[1]}:${parts[2]}:**:**:**';
    }
    return baseMac;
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
    final apCount = _report?.physicalAps.length;
    final scanCount = _scanResult?.networks.length;

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: 'Wi-Fi 扫描与分析',
              subtitle: '查看当前无线链路信号与速率、按物理 AP 聚合周边热点并提供射频健康体检',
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
                    (
                      'scan',
                      scanCount != null
                          ? '周边扫描 (${apCount ?? scanCount} AP)'
                          : '周边扫描',
                    ),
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
              _buildScanTab(context, t, ctrl, isWide: medium)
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

  Widget _buildScanTab(
    BuildContext context,
    NetPulseTokens t,
    AppController ctrl, {
    required bool isWide,
  }) {
    final res = _scanResult;
    final all = res?.networks ?? const <WifiNetwork>[];
    final report = _report ?? WifiAnalyzer.analyze(all);
    final q = _searchCtrl.text.trim().toLowerCase();
    final c24 = all.where((n) => n.band == '2.4 GHz').length;
    final c5 = all.where((n) => n.band == '5 GHz').length;
    final c6 = all.where((n) => n.band == '6 GHz').length;

    bool matchesQueryNet(WifiNetwork n) {
      if (_bandFilter != 'all' && n.band != _bandFilter) return false;
      if (q.isEmpty) return true;
      return n.displaySsid.toLowerCase().contains(q) ||
          (n.bssid?.toLowerCase().contains(q) ?? false) ||
          (n.vendor?.toLowerCase().contains(q) ?? false) ||
          (n.channel?.toString() == q);
    }

    final filteredRaw = all.where((n) {
      if (!matchesQueryNet(n)) return false;
      if (_warnOnly) {
        final isNonStd24 = n.band == '2.4 GHz' && n.channel != null && !WifiMath.nonOverlap24.contains(n.channel!);
        final is5g11n = n.band == '5 GHz' && WifiAnalyzer.shortPhyLabel(n.phyMode) == 'Wi-Fi 4';
        if (!isNonStd24 && !is5g11n && !n.isOpen) return false;
      }
      return true;
    }).toList();

    filteredRaw.sort((a, b) {
      if (_sortBy == 'channel') {
        final cmp = (a.channel ?? 999).compareTo(b.channel ?? 999);
        if (cmp != 0) return cmp;
      } else if (_sortBy == 'ssid') {
        final cmp = a.displaySsid.toLowerCase().compareTo(b.displaySsid.toLowerCase());
        if (cmp != 0) return cmp;
      }
      return b.effectiveRssiDbm.compareTo(a.effectiveRssiDbm);
    });

    final filteredAps = report.physicalAps.where((ap) {
      if (_bandFilter != 'all' && !ap.bands.contains(_bandFilter)) return false;
      if (_warnOnly && !ap.hasHighOrMediumIssue) return false;
      if (q.isEmpty) return true;
      if (ap.displayName.toLowerCase().contains(q)) return true;
      if (ap.baseMacDisplay?.toLowerCase().contains(q) ?? false) return true;
      if (ap.vendor?.toLowerCase().contains(q) ?? false) return true;
      return ap.vaps.any(matchesQueryNet);
    }).toList();

    filteredAps.sort((a, b) {
      if (_sortBy == 'channel') {
        final cmp = (a.primary.channel ?? 999).compareTo(b.primary.channel ?? 999);
        if (cmp != 0) return cmp;
      } else if (_sortBy == 'ssid') {
        final cmp = a.primary.displaySsid.toLowerCase().compareTo(b.primary.displaySsid.toLowerCase());
        if (cmp != 0) return cmp;
      }
      return b.bestRssiDbm.compareTo(a.bestRssiDbm);
    });

    final filteredSsids = report.ssidGroups.where((g) {
      if (_bandFilter != 'all' && !g.aps.any((n) => n.band == _bandFilter)) return false;
      if (_warnOnly && !g.hasWarning) return false;
      if (q.isEmpty) return true;
      if (g.ssid.toLowerCase().contains(q)) return true;
      return g.aps.any(matchesQueryNet);
    }).toList();

    filteredSsids.sort((a, b) {
      if (_sortBy == 'ssid') {
        return a.ssid.toLowerCase().compareTo(b.ssid.toLowerCase());
      }
      if (_sortBy == 'channel') {
        final cmp = (a.aps.first.channel ?? 999).compareTo(b.aps.first.channel ?? 999);
        if (cmp != 0) return cmp;
      }
      final cnt = b.physicalApCount.compareTo(a.physicalApCount);
      if (cnt != 0) return cnt;
      return b.bestRssiDbm.compareTo(a.bestRssiDbm);
    });

    final isEmptyView = switch (_groupMode) {
      'ap' => filteredAps.isEmpty,
      'ssid' => filteredSsids.isEmpty,
      _ => filteredRaw.isEmpty,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (all.isNotEmpty) ...[
          _buildHealthEntryBar(context, t, report),
          const SizedBox(height: 10),
        ],
        if (_highlightBanner != null) ...[
          NpBanner(
            key: const Key('wifi_highlight_banner'),
            message: _highlightBanner!,
            tone: NpTone.accent,
            action: NpGhostButton(
              label: '清除定位',
              height: 28,
              onPressed: _clearHighlight,
            ),
          ),
          const SizedBox(height: 10),
        ],
        NpCard(
          padding: const EdgeInsets.all(12),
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
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: NpSegmented<String>(
                  key: const Key('wifi_group_mode_segmented'),
                  value: _groupMode,
                  items: [
                    ('ap', '物理 AP (${report.physicalAps.length})'),
                    ('ssid', '漫游 (${report.ssidGroups.length})'),
                    ('raw', '原始 (${all.length})'),
                  ],
                  onChanged: (v) => setState(() => _groupMode = v),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  NpFilterChip(
                    label: '全部',
                    count: all.length,
                    selected: _bandFilter == 'all' && !_warnOnly,
                    onTap: () => setState(() {
                      _bandFilter = 'all';
                      _warnOnly = false;
                    }),
                  ),
                  NpFilterChip(
                    label: '5G',
                    count: c5,
                    selected: _bandFilter == '5 GHz',
                    mono: true,
                    onTap: () => setState(() => _bandFilter = _bandFilter == '5 GHz' ? 'all' : '5 GHz'),
                  ),
                  NpFilterChip(
                    label: '2.4G',
                    count: c24,
                    selected: _bandFilter == '2.4 GHz',
                    mono: true,
                    onTap: () => setState(() => _bandFilter = _bandFilter == '2.4 GHz' ? 'all' : '2.4 GHz'),
                  ),
                  if (c6 > 0)
                    NpFilterChip(
                      label: '6G',
                      count: c6,
                      selected: _bandFilter == '6 GHz',
                      mono: true,
                      onTap: () => setState(() => _bandFilter = _bandFilter == '6 GHz' ? 'all' : '6 GHz'),
                    ),
                  NpFilterChip(
                    label: '仅看告警',
                    selected: _warnOnly,
                    onTap: () => setState(() => _warnOnly = !_warnOnly),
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
                  if (filteredRaw.isNotEmpty)
                    NpGhostButton(
                      label: '复制列表',
                      icon: Icons.copy_rounded,
                      height: 32,
                      onPressed: () => _copyScanTsv(filteredRaw),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (res?.note != null) ...[
          const SizedBox(height: 10),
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
              title: switch (_groupMode) {
                'ap' => '物理 AP 聚合列表',
                'ssid' => '同名 SSID 漫游对比',
                _ => '原始 BSSID 列表',
              },
              subtitle: switch (_groupMode) {
                'ap' =>
                  '共 ${filteredAps.length} 台物理 AP（${all.length} BSSID）· 扫描于 ${formatTimeHms(res.scannedAt)}',
                'ssid' =>
                  '共 ${filteredSsids.length} 个 SSID 组 · 扫描于 ${formatTimeHms(res.scannedAt)}',
                _ =>
                  '共 ${filteredRaw.length} / ${all.length} 个 BSSID · 扫描于 ${formatTimeHms(res.scannedAt)}',
              },
              trailing: res.source != null ? NpPill(res.source!, tone: NpTone.accent) : null,
            ),
          ),
        if (_scanning && all.isEmpty)
          const Padding(
            padding: EdgeInsets.all(40),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else if (isEmptyView)
          NpCard(
            child: NpEmptyState(
              icon: Icons.wifi_find_rounded,
              message: all.isEmpty
                  ? (res?.supported == false ? '当前平台不支持扫描周边 Wi-Fi' : '未发现周边 Wi-Fi 热点，请确认无线开关与定位权限已开启')
                  : '没有符合筛选条件的热点',
            ),
          )
        else if (_groupMode == 'ap')
          Column(
            children: [
              for (var i = 0; i < filteredAps.length; i++) ...[
                _buildPhysicalApCard(context, t, ctrl, filteredAps[i], report, isWide: isWide),
                if (i < filteredAps.length - 1) const SizedBox(height: 10),
              ],
            ],
          )
        else if (_groupMode == 'ssid')
          Column(
            children: [
              for (var i = 0; i < filteredSsids.length; i++) ...[
                _buildSsidRoamingCard(context, t, ctrl, filteredSsids[i]),
                if (i < filteredSsids.length - 1) const SizedBox(height: 10),
              ],
            ],
          )
        else
          NpCard(
            padding: EdgeInsets.zero,
            child: ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: filteredRaw.length,
              separatorBuilder: (_, _) => Divider(height: 1, color: t.border),
              itemBuilder: (_, i) => _buildApRow(context, t, ctrl, filteredRaw[i]),
            ),
          ),
      ],
    );
  }

  Widget _buildHealthEntryBar(BuildContext context, NetPulseTokens t, WifiHealthReport report) {
    final tone = report.highCount > 0
        ? NpTone.warn
        : (report.mediumCount > 0 ? NpTone.warn : NpTone.ok);
    final (bg, fg, border) = toneColors(t, tone);
    final scoreTone = report.score >= 85
        ? NpTone.ok
        : (report.score >= 65 ? NpTone.warn : NpTone.err);
    final (sBg, sFg, sBorder) = toneColors(t, scoreTone);

    return NpInteractive(
      key: const Key('wifi_health_entry_bar'),
      pressScale: 0.985,
      builder: (context, hovered, pressed) => GestureDetector(
        onTap: () => _openHealthSubpage(report),
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: pressed
                ? bg
                : (hovered ? bg.withValues(alpha: 0.72) : bg.withValues(alpha: 0.45)),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: (hovered || pressed) ? fg : border),
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: sBg,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: sBorder),
                ),
                child: Text(
                  '${report.score}',
                  style: monoText(context, size: 13.5, weight: FontWeight.w800, color: sFg),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '射频健康体检',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: t.ink),
                        ),
                        if (report.highCount > 0)
                          NpPill('${report.highCount} 严重', tone: NpTone.err, rounded: false),
                        if (report.mediumCount > 0)
                          NpPill('${report.mediumCount} 提示', tone: NpTone.warn, rounded: false),
                        if (report.highCount == 0 && report.mediumCount == 0)
                          const NpPill('环境良好', tone: NpTone.ok, rounded: false),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      report.compactSubtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: t.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('详情', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: fg)),
                  Icon(Icons.chevron_right_rounded, size: 17, color: fg),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPhysicalApCard(
    BuildContext context,
    NetPulseTokens t,
    AppController ctrl,
    WifiPhysicalApGroup ap,
    WifiHealthReport report, {
    required bool isWide,
  }) {
    final p = ap.primary;
    final q = ap.bestQualityPercent;
    final tone = _toneForQuality(q);
    final (_, fg, _) = toneColors(t, tone);
    final signalIcon = q >= 75
        ? Icons.wifi_rounded
        : (q >= 45 ? Icons.wifi_2_bar_rounded : Icons.wifi_1_bar_rounded);
    final expanded = _expandedApKeys.contains(ap.apKey);
    final highlighted = _highlightApKeys.contains(ap.apKey);
    final phyShort = WifiAnalyzer.shortPhyLabel(p.phyMode);

    return Container(
      key: Key('wifi_ap_card_${ap.apKey}'),
      decoration: BoxDecoration(
        color: ap.isCurrent ? t.accentSoft.withValues(alpha: 0.28) : t.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: highlighted ? t.warn : t.border,
          width: highlighted ? 1.6 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => setState(() {
              if (expanded) {
                _expandedApKeys.remove(ap.apKey);
              } else {
                _expandedApKeys.add(ap.apKey);
              }
            }),
            child: Padding(
              padding: const EdgeInsets.all(13),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 54,
                        child: Column(
                          children: [
                            Icon(signalIcon, size: 21, color: fg),
                            const SizedBox(height: 2),
                            Text(
                              '${ap.bestRssiDbm}',
                              style: monoText(context, size: 12.5, weight: FontWeight.w800, color: fg),
                            ),
                            Text(
                              '$q%',
                              style: monoText(context, size: 10, color: t.muted),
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
                                  child: Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      if (ap.vendor != null && ap.vendor!.isNotEmpty)
                                        NpPill(ap.vendor!, tone: NpTone.violet, rounded: false),
                                      Text(
                                        ap.displayName,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                          color: t.ink,
                                        ),
                                      ),
                                      if (ap.hasMultiVap)
                                        NpPill('${ap.vaps.length} SSID', tone: NpTone.accent, rounded: false),
                                      if (ap.isDualBandMerged)
                                        const NpPill('双频', tone: NpTone.ok, rounded: false),
                                      if (ap.isCurrent)
                                        const NpPill('当前', tone: NpTone.ok, dot: true),
                                    ],
                                  ),
                                ),
                                Icon(
                                  expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                                  size: 18,
                                  color: t.muted,
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 5,
                              runSpacing: 4,
                              children: [
                                for (final b in ap.bands)
                                  NpPill(
                                    switch (b) {
                                      '2.4 GHz' => '2.4G',
                                      '5 GHz' => '5G',
                                      '6 GHz' => '6G',
                                      _ => b,
                                    },
                                    tone: b == '5 GHz'
                                        ? NpTone.accent
                                        : (b == '6 GHz' ? NpTone.violet : NpTone.muted),
                                    mono: true,
                                    rounded: false,
                                  ),
                                if (!ap.isDualBandMerged && p.channel != null)
                                  NpPill(
                                    'CH ${p.channel} · ${p.channelWidthMhz}MHz',
                                    mono: true,
                                    rounded: false,
                                  ),
                                if (phyShort != null) NpPill(phyShort, rounded: false),
                                for (final tag in ap.tags)
                                  NpPill(
                                    tag.label,
                                    tone: _toneForSeverity(tag.severity),
                                    rounded: false,
                                  ),
                              ],
                            ),
                            if (ap.baseMacDisplay != null || ap.estimatedRateLabel != null) ...[
                              const SizedBox(height: 5),
                              Wrap(
                                spacing: 8,
                                runSpacing: 2,
                                children: [
                                  if (ap.baseMacDisplay != null)
                                    Text(
                                      _maskBaseMac(ap.baseMacDisplay!, ctrl.privacyMode),
                                      style: monoText(context, size: 11, color: t.muted),
                                    ),
                                  if (ap.estimatedRateLabel != null)
                                    Text(
                                      '理论峰值 ${ap.estimatedRateLabel}',
                                      style: monoText(context, size: 11, color: t.muted),
                                    ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Divider(height: 1, color: t.border),
                  const SizedBox(height: 8),
                  for (var i = 0; i < ap.vaps.length; i++) ...[
                    _buildVapSubRow(
                      context,
                      t,
                      ctrl,
                      ap.vaps[i],
                      showRadioHint: ap.isDualBandMerged,
                      isWide: isWide,
                    ),
                    if (i < ap.vaps.length - 1) const SizedBox(height: 5),
                  ],
                ],
              ),
            ),
          ),
          if (expanded) ...[
            Divider(height: 1, color: t.border),
            Container(
              padding: const EdgeInsets.fromLTRB(13, 10, 13, 12),
              decoration: BoxDecoration(
                color: t.surface2.withValues(alpha: 0.65),
                borderRadius: const BorderRadius.vertical(bottom: Radius.circular(13)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ap.summary,
                    style: TextStyle(fontSize: 12, height: 1.45, color: t.ink2),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      NpGhostButton(
                        label: '查看体检报告',
                        icon: Icons.health_and_safety_outlined,
                        height: 29,
                        onPressed: () => _openHealthSubpage(report),
                      ),
                      NpGhostButton(
                        label: '复制该 AP 信息',
                        icon: Icons.copy_rounded,
                        height: 29,
                        onPressed: () {
                          final lines = [
                            '${ap.displayName} (${ap.vendor ?? '未知厂商'}) ${ap.baseMacDisplay != null ? _maskBaseMac(ap.baseMacDisplay!, ctrl.privacyMode) : ''}',
                            for (final v in ap.vaps)
                              '  - ${v.displaySsid} | ${v.bssid != null ? maskMac(v.bssid!, ctrl.privacyMode) : '—'} | ${v.bandShort} CH ${v.channel ?? '—'} ${v.channelWidthMhz}MHz | ${v.effectiveRssiDbm} dBm | ${v.phyMode ?? '—'} | ${v.security ?? '—'}',
                          ];
                          copyWithToast(context, lines.join('\n'), label: '已复制 ${ap.displayName} 射频详情');
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildVapSubRow(
    BuildContext context,
    NetPulseTokens t,
    AppController ctrl,
    WifiNetwork v, {
    required bool showRadioHint,
    required bool isWide,
  }) {
    final bssidTail = v.bssid != null && v.bssid!.length >= 2
        ? ':${v.bssid!.substring(v.bssid!.length - 2)}'
        : null;
    final bssidShown = v.bssid == null
        ? null
        : (isWide ? maskMac(v.bssid!, ctrl.privacyMode) : bssidTail);
    final metaParts = <String>[
      if (showRadioHint && v.channel != null) '${v.bandShort} CH${v.channel}',
      ?bssidShown,
    ];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: t.surface2,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: v.isCurrent ? t.ok : t.accent,
            ),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: isWide
                ? Row(
                    children: [
                      Flexible(
                        child: Text(
                          v.displaySsid,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: (v.isHidden || v.isRedacted) ? t.muted : t.ink,
                          ),
                        ),
                      ),
                      if (metaParts.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          metaParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: monoText(context, size: 11, color: t.muted),
                        ),
                      ],
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        v.displaySsid,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: (v.isHidden || v.isRedacted) ? t.muted : t.ink,
                        ),
                      ),
                      if (metaParts.isNotEmpty)
                        Text(
                          metaParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: monoText(context, size: 10.5, color: t.muted),
                        ),
                    ],
                  ),
          ),
          const SizedBox(width: 6),
          Text(
            '${v.effectiveRssiDbm} dBm',
            style: monoText(context, size: 11, color: t.muted),
          ),
          if (v.security != null) ...[
            const SizedBox(width: 6),
            NpPill(
              v.security!,
              tone: v.isOpen ? NpTone.warn : NpTone.muted,
              rounded: false,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSsidRoamingCard(
    BuildContext context,
    NetPulseTokens t,
    AppController ctrl,
    WifiSsidRoamingGroup g,
  ) {
    final highlighted = _highlightSsids.contains(g.ssid);
    return Container(
      key: Key('wifi_ssid_card_${g.ssid}'),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: highlighted ? t.warn : t.border,
          width: highlighted ? 1.6 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 5,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                g.ssid,
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: t.ink),
              ),
              NpPill(
                '${g.physicalApCount} 台 AP',
                tone: g.isRoamingCluster ? NpTone.accent : NpTone.muted,
                rounded: false,
              ),
              if (g.rssiSpreadDb > 0)
                NpPill('Δ${g.rssiSpreadDb} dB', mono: true, rounded: false),
              if (g.hasCoChannelConflict)
                const NpPill('同频冲突', tone: NpTone.err, rounded: false),
              if (g.phyMismatchDetail != null)
                NpPill(g.phyMismatchDetail!, tone: NpTone.warn, rounded: false),
              if (g.widthMismatchDetail != null)
                NpPill(g.widthMismatchDetail!, tone: NpTone.warn, rounded: false),
            ],
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < g.aps.length; i++) ...[
            _buildRoamingMemberRow(context, t, ctrl, g.aps[i], bestRssi: g.bestRssiDbm, isStrongest: i == 0),
            if (i < g.aps.length - 1) const SizedBox(height: 6),
          ],
        ],
      ),
    );
  }

  Widget _buildRoamingMemberRow(
    BuildContext context,
    NetPulseTokens t,
    AppController ctrl,
    WifiNetwork ap, {
    required int bestRssi,
    required bool isStrongest,
  }) {
    final delta = ap.effectiveRssiDbm - bestRssi;
    final tone = _toneForQuality(ap.qualityPercent);
    final (_, fg, _) = toneColors(t, tone);
    final phyShort = WifiAnalyzer.shortPhyLabel(ap.phyMode);
    final rate = WifiAnalyzer.estimatePeakRate(ap.phyMode, ap.channelWidthMhz, ap.band);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: t.surface2,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 5,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    NpPill(
                      ap.bandShort,
                      tone: ap.band == '5 GHz'
                          ? NpTone.accent
                          : (ap.band == '6 GHz' ? NpTone.violet : NpTone.muted),
                      mono: true,
                      rounded: false,
                    ),
                    if (ap.channel != null)
                      NpPill('CH ${ap.channel} · ${ap.channelWidthMhz}MHz', mono: true, rounded: false),
                    if (phyShort != null) NpPill(phyShort, rounded: false),
                    if (ap.vendor != null && ap.vendor!.isNotEmpty)
                      NpPill(ap.vendor!, tone: NpTone.violet, rounded: false),
                    if (ap.isCurrent) const NpPill('当前', tone: NpTone.ok, dot: true),
                  ],
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 2,
                  children: [
                    if (ap.bssid != null)
                      NpCopyable(
                        display: maskMac(ap.bssid!, ctrl.privacyMode),
                        rawToCopy: ap.bssid,
                        style: monoText(context, size: 11, color: t.muted),
                      ),
                    if (rate != null)
                      Text('峰值 $rate', style: monoText(context, size: 11, color: t.muted)),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${ap.effectiveRssiDbm} dBm',
                style: monoText(context, size: 12.5, weight: FontWeight.w800, color: fg),
              ),
              Text(
                isStrongest ? '信号最强' : '$delta dB',
                style: monoText(context, size: 10.5, color: t.muted),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildApRow(BuildContext context, NetPulseTokens t, AppController ctrl, WifiNetwork n) {
    final q = n.qualityPercent;
    final tone = _toneForQuality(q);
    final (_, fg, _) = toneColors(t, tone);
    final signalIcon = q >= 75
        ? Icons.wifi_rounded
        : (q >= 45 ? Icons.wifi_2_bar_rounded : Icons.wifi_1_bar_rounded);
    final rate = WifiAnalyzer.estimatePeakRate(n.phyMode, n.channelWidthMhz, n.band);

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
                    if (n.vendor != null && n.vendor!.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      NpPill(n.vendor!, tone: NpTone.violet, rounded: false),
                    ],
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
                if (n.bssid != null || rate != null) ...[
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 8,
                    runSpacing: 2,
                    children: [
                      if (n.bssid != null)
                        NpCopyable(
                          display: maskMac(n.bssid!, ctrl.privacyMode),
                          rawToCopy: n.bssid,
                          style: monoText(context, size: 11, color: t.muted),
                        ),
                      if (rate != null)
                        Text(
                          '理论峰值 $rate',
                          style: monoText(context, size: 11, color: t.muted),
                        ),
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

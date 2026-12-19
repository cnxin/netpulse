import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/batch2_models.dart';
import '../models/batch3_models.dart';
import '../models/network_models.dart';
import '../models/site_check_models.dart';
import '../models/terminal_models.dart';
import '../models/v2_models.dart';
import '../services/capture_proxy_service.dart';
import '../services/file_server_service.dart';

@immutable
class NavEntry {
  const NavEntry({
    required this.tab,
    this.activeToolId,
    this.toolCategory = 'all',
  });

  final MainTab tab;
  final String? activeToolId;
  final String toolCategory;

  @override
  bool operator ==(Object other) =>
      other is NavEntry &&
      other.tab == tab &&
      other.activeToolId == activeToolId &&
      other.toolCategory == toolCategory;

  @override
  int get hashCode => Object.hash(tab, activeToolId, toolCategory);
}

@immutable
class PendingNavigation {
  const PendingNavigation({
    this.probeMode,
    this.probeHost,
    this.probePort,
    this.probeSection,
    this.probeAutoMtr = false,
    this.routeQuery,
    this.toolInput,
    this.codecTab,
    this.apiDraft,
    this.apiPreviewResponse,
    this.benchEngine,
    this.benchHost,
    this.benchPort,
    this.benchToken,
    this.terminalProfileId,
    this.terminalProtocol,
    this.terminalHost,
    this.terminalPort,
    this.terminalOpenSftp = false,
    this.snapshotDeviceFilter,
  });

  final ProbeMode? probeMode;
  final String? probeHost;
  final int? probePort;
  final String? probeSection; // e.g. 'trace'
  final bool probeAutoMtr;
  final String? routeQuery;
  final String? toolInput;
  final String? codecTab;
  final ApiRequestItem? apiDraft;
  final ApiResponseResult? apiPreviewResponse;
  final String? benchEngine; // 'netpulse' | 'iperf3'
  final String? benchHost;
  final int? benchPort;
  final String? benchToken;
  final String? terminalProfileId;
  final String? terminalProtocol; // 'ssh' | 'telnet' | 'serial' | 'local'
  final String? terminalHost;
  final int? terminalPort;
  final bool terminalOpenSftp;
  final String? snapshotDeviceFilter;
}

class AppController extends ChangeNotifier {
  static const _kTheme = 'np_theme';
  static const _kOffline = 'np_offline';
  static const _kPrivacy = 'np_privacy';
  static const _kFavorites = 'np_favorites';
  static const _kAliases = 'np_aliases';
  static const _kKnownIps = 'np_known_ips';
  static const _kWol = 'np_wol';
  static const _kBatchGroups = 'np_batch_groups';
  static const _kMonitorTargets = 'np_monitor_targets';
  static const _kSiteCheckTargets = 'np_site_check_targets';
  static const _kIcpHistory = 'np_icp_history';
  static const _kIcpApiUrl = 'np_icp_api_url';
  static const _kIcpApiKey = 'np_icp_api_key';
  static const _kIcpAuthHeader = 'np_icp_auth_header';
  static const _kV6ProbeUrl = 'np_v6_probe_url';
  static const _kScanConcurrency = 'np_scan_concurrency';
  static const _kToolboxViewDesktop = 'np_tb_view_desktop';
  static const _kToolboxViewMobile = 'np_tb_view_mobile';
  static const _kApiCollection = 'np_api_collection';
  static const _kApiHistory = 'np_api_history';
  static const _kApiEnvVars = 'np_api_env_vars';
  static const _kTraceLabelsZh = 'np_trace_labels_zh';
  static const _kDnsProxyMode = 'np_dns_proxy_mode';
  static const _kDnsProxyHost = 'np_dns_proxy_host';
  static const _kDnsProxyPort = 'np_dns_proxy_port';
  static const _kDnsProxyOverseasOnly = 'np_dns_proxy_overseas_only';

  SharedPreferences? _prefs;

  ThemeMode _themeMode = ThemeMode.light;
  bool _offlineMode = false;
  bool _privacyMode = false;
  bool _traceLabelsZh = true;
  String _dnsProxyMode = 'system'; // system | direct | http | socks5
  String _dnsProxyHost = '127.0.0.1';
  int _dnsProxyPort = 7890;
  bool _dnsProxyOverseasOnly = false;
  MainTab _activeTab = MainTab.overview;
  String? _activeToolId;
  String _selectedToolCategory = 'all';
  static const int _maxHistoryLength = 20;
  final List<NavEntry> _history = [];
  PendingNavigation? _pending;
  ToolboxViewMode _toolboxViewDesktop = ToolboxViewMode.card;
  ToolboxViewMode _toolboxViewMobile = ToolboxViewMode.grid;
  List<ApiRequestItem> _apiCollection = List<ApiRequestItem>.from(kDefaultApiCollection);
  List<ApiRequestItem> _apiHistory = [];
  Map<String, String> _apiEnvVars = const {'baseUrl': 'https://api.example.com'};

  final CaptureProxyService captureProxy = CaptureProxyService();
  final FileServerService fileServer = FileServerService();
  final List<CaptureEntry> _capturedEntries = [];
  HarAnalysis? _harAnalysis;
  String? stagedDiffBefore;
  String? stagedDiffAfter;
  RemoteBenchInfo? activeRemoteBench;

  List<String> _favoriteTools = [
    ToolIds.siteCheck,
    ToolIds.icp,
    ToolIds.dns,
    ToolIds.apiDebug,
  ];
  Map<String, String> _deviceAliases = {};
  Set<String> _knownDeviceKeys = {};
  List<WolDevice> _wolDevices = [];
  List<BatchTargetGroup> _batchGroups = const [
    BatchTargetGroup(
      id: 'default_dns',
      name: '常用 DNS',
      mode: ProbeMode.ping,
      targets: ['223.5.5.5', '119.29.29.29', '114.114.114.114', '1.1.1.1', '8.8.8.8'],
    ),
    BatchTargetGroup(
      id: 'default_web',
      name: '常见站点 443',
      mode: ProbeMode.tcping,
      targets: ['www.baidu.com:443', 'www.aliyun.com:443', 'github.com:443', 'cloudflare.com:443'],
    ),
  ];
  List<IcpRecord> _icpHistory = [];

  String _icpApiUrl = '';
  String _icpApiKey = '';
  String _icpAuthHeader = '';
  String _v6ProbeUrl = 'https://6.ipw.cn';
  int _scanConcurrency = 64;

  // Global status bar summary populated by Overview / LocalNetworkService
  String _primaryInterfaceName = '—';
  String? _primaryIpv4;
  String? _primaryGateway;
  String _ipv6TopBadge = '检测中';
  StepStatus _ipv6TopStatus = StepStatus.pending;
  bool _hasVpnTunnel = false;
  int _lanDeviceCount = 0;
  bool _probeRunning = false;
  int _refreshEpoch = 0;

  ThemeMode get themeMode => _themeMode;
  bool get offlineMode => _offlineMode;
  bool get privacyMode => _privacyMode;
  bool get traceLabelsZh => _traceLabelsZh;
  String get dnsProxyMode => _dnsProxyMode;
  String get dnsProxyHost => _dnsProxyHost;
  int get dnsProxyPort => _dnsProxyPort;
  bool get dnsProxyOverseasOnly => _dnsProxyOverseasOnly;
  MainTab get activeTab => _activeTab;
  String? get activeToolId => _activeToolId;
  String get selectedToolCategory => _selectedToolCategory;
  bool get canGoBack =>
      _history.isNotEmpty ||
      (_activeTab == MainTab.toolbox && _activeToolId != null) ||
      _activeTab != MainTab.overview;
  List<NavEntry> get navigationHistory => List.unmodifiable(_history);
  PendingNavigation? get pending => _pending;
  ToolboxViewMode get toolboxViewDesktop => _toolboxViewDesktop;
  ToolboxViewMode get toolboxViewMobile => _toolboxViewMobile;
  ToolboxViewMode toolboxViewFor({required bool isDesktop}) =>
      isDesktop ? _toolboxViewDesktop : _toolboxViewMobile;
  List<ApiRequestItem> get apiCollection => List.unmodifiable(_apiCollection);
  List<ApiRequestItem> get apiHistory => List.unmodifiable(_apiHistory);
  Map<String, String> get apiEnvVars => Map.unmodifiable(_apiEnvVars);
  bool get captureRunning => captureProxy.isRunning;
  List<CaptureEntry> get capturedEntries => List.unmodifiable(_capturedEntries);
  HarAnalysis? get harAnalysis => _harAnalysis;
  List<String> get favoriteTools => List.unmodifiable(_favoriteTools);
  Map<String, String> get deviceAliases => Map.unmodifiable(_deviceAliases);
  Set<String> get knownDeviceKeys => Set.unmodifiable(_knownDeviceKeys);
  List<WolDevice> get wolDevices => List.unmodifiable(_wolDevices);
  List<BatchTargetGroup> get batchGroups => List.unmodifiable(_batchGroups);
  List<MonitorTarget> _monitorTargets = const [
    MonitorTarget(id: 'm_dns', name: '阿里 DNS', host: '223.5.5.5', mode: ProbeMode.ping),
    MonitorTarget(id: 'm_gh', name: 'GitHub HTTPS', host: 'github.com', mode: ProbeMode.tcping, port: 443),
  ];
  List<MonitorTarget> get monitorTargets => List.unmodifiable(_monitorTargets);
  List<SiteCheckTarget> _siteCheckTargets = List<SiteCheckTarget>.from(kDefaultSiteCheckTargets);
  List<SiteCheckTarget> get siteCheckTargets => List.unmodifiable(_siteCheckTargets);
  List<IcpRecord> get icpHistory => List.unmodifiable(_icpHistory);
  String get icpApiUrl => _icpApiUrl;
  String get icpApiKey => _icpApiKey;
  String get icpAuthHeader => _icpAuthHeader;
  String get v6ProbeUrl => _v6ProbeUrl;
  int get scanConcurrency => _scanConcurrency;

  String get primaryInterfaceName => _primaryInterfaceName;
  String? get primaryIpv4 => _primaryIpv4;
  String? get primaryGateway => _primaryGateway;
  String get ipv6TopBadge => _ipv6TopBadge;
  StepStatus get ipv6TopStatus => _ipv6TopStatus;
  bool get hasVpnTunnel => _hasVpnTunnel;
  int get lanDeviceCount => _lanDeviceCount;
  bool get probeRunning => _probeRunning;
  int get refreshEpoch => _refreshEpoch;

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    final t = _prefs!.getString(_kTheme);
    _themeMode = switch (t) {
      'dark' => ThemeMode.dark,
      'system' => ThemeMode.system,
      _ => ThemeMode.light,
    };
    _offlineMode = _prefs!.getBool(_kOffline) ?? false;
    _privacyMode = _prefs!.getBool(_kPrivacy) ?? false;
    _traceLabelsZh = _prefs!.getBool(_kTraceLabelsZh) ?? true;
    final dnsMode = _prefs!.getString(_kDnsProxyMode);
    if (dnsMode == 'system' || dnsMode == 'direct' || dnsMode == 'http' || dnsMode == 'socks5') {
      _dnsProxyMode = dnsMode!;
    }
    _dnsProxyHost = _prefs!.getString(_kDnsProxyHost) ?? '127.0.0.1';
    _dnsProxyPort = (_prefs!.getInt(_kDnsProxyPort) ?? 7890).clamp(1, 65535);
    _dnsProxyOverseasOnly = _prefs!.getBool(_kDnsProxyOverseasOnly) ?? false;

    final favs = _prefs!.getStringList(_kFavorites);
    if (favs != null) _favoriteTools = favs;

    final aliasRaw = _prefs!.getString(_kAliases);
    if (aliasRaw != null) {
      try {
        final decoded = jsonDecode(aliasRaw) as Map<String, dynamic>;
        _deviceAliases = decoded.map((k, v) => MapEntry(k, v.toString()));
      } catch (_) {}
    }

    _knownDeviceKeys = (_prefs!.getStringList(_kKnownIps) ?? []).toSet();

    final wolRaw = _prefs!.getString(_kWol);
    if (wolRaw != null) {
      try {
        final list = jsonDecode(wolRaw) as List<dynamic>;
        _wolDevices = list
            .whereType<Map<String, dynamic>>()
            .map(WolDevice.fromJson)
            .toList();
      } catch (_) {}
    }

    final bgRaw = _prefs!.getString(_kBatchGroups);
    if (bgRaw != null) {
      try {
        final list = jsonDecode(bgRaw) as List<dynamic>;
        _batchGroups = list
            .whereType<Map<String, dynamic>>()
            .map(BatchTargetGroup.fromJson)
            .toList();
      } catch (_) {}
    }

    final icpRaw = _prefs!.getString(_kIcpHistory);
    if (icpRaw != null) {
      try {
        final list = jsonDecode(icpRaw) as List<dynamic>;
        _icpHistory = list
            .whereType<Map<String, dynamic>>()
            .map(IcpRecord.fromJson)
            .toList();
      } catch (_) {}
    }

    final mtRaw = _prefs!.getString(_kMonitorTargets);
    if (mtRaw != null) {
      try {
        final list = jsonDecode(mtRaw) as List<dynamic>;
        _monitorTargets = list
            .whereType<Map<String, dynamic>>()
            .map(MonitorTarget.fromJson)
            .toList();
      } catch (_) {}
    }

    final scRaw = _prefs!.getString(_kSiteCheckTargets);
    if (scRaw != null) {
      try {
        final list = jsonDecode(scRaw) as List<dynamic>;
        final parsed = list
            .whereType<Map<String, dynamic>>()
            .map(SiteCheckTarget.fromJson)
            .whereType<SiteCheckTarget>()
            .toList();
        if (parsed.isNotEmpty) _siteCheckTargets = parsed;
      } catch (_) {}
    }

    _icpApiUrl = _prefs!.getString(_kIcpApiUrl) ?? '';
    _icpApiKey = _prefs!.getString(_kIcpApiKey) ?? '';
    _icpAuthHeader = _prefs!.getString(_kIcpAuthHeader) ?? '';
    _v6ProbeUrl = _prefs!.getString(_kV6ProbeUrl) ?? 'https://6.ipw.cn';
    _scanConcurrency = (_prefs!.getInt(_kScanConcurrency) ?? 64).clamp(16, 256);

    ToolboxViewMode parseView(String? raw, ToolboxViewMode fallback) {
      return ToolboxViewMode.values.firstWhere((e) => e.name == raw, orElse: () => fallback);
    }

    _toolboxViewDesktop = parseView(_prefs!.getString(_kToolboxViewDesktop), ToolboxViewMode.card);
    _toolboxViewMobile = parseView(_prefs!.getString(_kToolboxViewMobile), ToolboxViewMode.grid);

    final apiColRaw = _prefs!.getString(_kApiCollection);
    if (apiColRaw != null) {
      try {
        final list = jsonDecode(apiColRaw) as List<dynamic>;
        _apiCollection = list
            .whereType<Map<String, dynamic>>()
            .map(ApiRequestItem.fromJson)
            .toList();
      } catch (_) {}
    }

    final apiHistRaw = _prefs!.getString(_kApiHistory);
    if (apiHistRaw != null) {
      try {
        final list = jsonDecode(apiHistRaw) as List<dynamic>;
        _apiHistory = list
            .whereType<Map<String, dynamic>>()
            .map(ApiRequestItem.fromJson)
            .toList();
      } catch (_) {}
    }

    final apiEnvRaw = _prefs!.getString(_kApiEnvVars);
    if (apiEnvRaw != null) {
      try {
        final map = jsonDecode(apiEnvRaw) as Map<String, dynamic>;
        _apiEnvVars = map.map((k, v) => MapEntry(k, v.toString()));
      } catch (_) {}
    }

    notifyListeners();
  }

  void setThemeMode(ThemeMode mode) {
    _themeMode = mode;
    _prefs?.setString(_kTheme, switch (mode) {
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
      ThemeMode.light => 'light',
    });
    notifyListeners();
  }

  void toggleLightDark(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    setThemeMode(isDark ? ThemeMode.light : ThemeMode.dark);
  }

  void setOfflineMode(bool value) {
    _offlineMode = value;
    _prefs?.setBool(_kOffline, value);
    notifyListeners();
  }

  void setPrivacyMode(bool value) {
    _privacyMode = value;
    _prefs?.setBool(_kPrivacy, value);
    notifyListeners();
  }

  void setTraceLabelsZh(bool value) {
    if (_traceLabelsZh == value) return;
    _traceLabelsZh = value;
    _prefs?.setBool(_kTraceLabelsZh, value);
    notifyListeners();
  }

  void toggleTraceLabelsLang() => setTraceLabelsZh(!_traceLabelsZh);

  void saveDnsProxy({
    String? mode,
    String? host,
    int? port,
    bool? overseasOnly,
  }) {
    if (mode != null && (mode == 'system' || mode == 'direct' || mode == 'http' || mode == 'socks5')) {
      _dnsProxyMode = mode;
      _prefs?.setString(_kDnsProxyMode, mode);
    }
    if (host != null) {
      _dnsProxyHost = host.trim();
      _prefs?.setString(_kDnsProxyHost, _dnsProxyHost);
    }
    if (port != null && port >= 1 && port <= 65535) {
      _dnsProxyPort = port;
      _prefs?.setInt(_kDnsProxyPort, port);
    }
    if (overseasOnly != null) {
      _dnsProxyOverseasOnly = overseasOnly;
      _prefs?.setBool(_kDnsProxyOverseasOnly, overseasOnly);
    }
    notifyListeners();
  }

  void triggerGlobalRefresh() {
    _refreshEpoch += 1;
    notifyListeners();
  }

  NavEntry _currentNavEntry() {
    if (_activeTab == MainTab.toolbox) {
      return NavEntry(
        tab: MainTab.toolbox,
        activeToolId: _activeToolId,
        toolCategory: _selectedToolCategory,
      );
    }
    return NavEntry(tab: _activeTab);
  }

  void _navigateTo({
    required MainTab tab,
    String? activeToolId,
    String? toolCategory,
    PendingNavigation? pending,
  }) {
    final nextCategory = toolCategory ?? _selectedToolCategory;
    final nextToolId = tab == MainTab.toolbox ? activeToolId : null;
    final next = tab == MainTab.toolbox
        ? NavEntry(
            tab: MainTab.toolbox,
            activeToolId: nextToolId,
            toolCategory: nextCategory,
          )
        : NavEntry(tab: tab);
    final current = _currentNavEntry();

    if (next == current) {
      if (pending != null) {
        _pending = pending;
        notifyListeners();
      }
      return;
    }

    if (next.tab == MainTab.overview && next.activeToolId == null) {
      _history.clear();
    } else {
      final existingIdx = _history.indexOf(next);
      if (existingIdx >= 0) {
        _history.removeRange(existingIdx, _history.length);
      } else {
        _history.add(current);
        if (_history.length > _maxHistoryLength) {
          _history.removeAt(0);
        }
      }
    }

    _activeTab = next.tab;
    if (next.tab == MainTab.toolbox) {
      _activeToolId = next.activeToolId;
      _selectedToolCategory = next.toolCategory;
    } else {
      _activeToolId = null;
    }
    if (pending != null) {
      _pending = pending;
    }
    notifyListeners();
  }

  /// Pops the deduplicated navigation stack. Returns `false` only at the overview root.
  bool goBack() {
    _pending = null;
    if (_history.isNotEmpty) {
      final prev = _history.removeLast();
      _activeTab = prev.tab;
      if (prev.tab == MainTab.toolbox) {
        _activeToolId = prev.activeToolId;
        _selectedToolCategory = prev.toolCategory;
      } else {
        _activeToolId = null;
      }
      notifyListeners();
      return true;
    }
    if (_activeTab == MainTab.toolbox && _activeToolId != null) {
      _activeToolId = null;
      notifyListeners();
      return true;
    }
    if (_activeTab != MainTab.overview) {
      _activeTab = MainTab.overview;
      _activeToolId = null;
      notifyListeners();
      return true;
    }
    return false;
  }

  void selectTab(MainTab tab) {
    _navigateTo(tab: tab, activeToolId: null);
  }

  void openTool(String toolId, {String? initialInput}) {
    final trimmed = initialInput?.trim();
    _navigateTo(
      tab: MainTab.toolbox,
      activeToolId: toolId,
      pending: (trimmed != null && trimmed.isNotEmpty)
          ? PendingNavigation(toolInput: trimmed)
          : null,
    );
  }

  void openCodecTab(String tab, {String? initialInput}) {
    final trimmed = initialInput?.trim();
    _navigateTo(
      tab: MainTab.toolbox,
      activeToolId: ToolIds.codec,
      pending: PendingNavigation(
        codecTab: tab,
        toolInput: (trimmed != null && trimmed.isNotEmpty) ? trimmed : null,
      ),
    );
  }

  void openApiDraft(ApiRequestItem draft, {ApiResponseResult? previewResponse}) {
    _navigateTo(
      tab: MainTab.toolbox,
      activeToolId: ToolIds.apiDebug,
      pending: PendingNavigation(apiDraft: draft, apiPreviewResponse: previewResponse),
    );
  }

  void setToolboxView({required bool isDesktop, required ToolboxViewMode mode}) {
    if (isDesktop) {
      if (_toolboxViewDesktop == mode) return;
      _toolboxViewDesktop = mode;
      _prefs?.setString(_kToolboxViewDesktop, mode.name);
    } else {
      if (_toolboxViewMobile == mode) return;
      _toolboxViewMobile = mode;
      _prefs?.setString(_kToolboxViewMobile, mode.name);
    }
    notifyListeners();
  }

  void saveApiRequest(ApiRequestItem item) {
    final copy = List<ApiRequestItem>.from(_apiCollection);
    final idx = copy.indexWhere((e) => e.id == item.id);
    if (idx >= 0) {
      copy[idx] = item.copyWith(updatedAt: DateTime.now());
    } else {
      copy.insert(0, item.copyWith(updatedAt: DateTime.now()));
    }
    _apiCollection = copy;
    _prefs?.setString(_kApiCollection, jsonEncode(_apiCollection.map((e) => e.toJson()).toList()));
    notifyListeners();
  }

  void deleteApiRequest(String id) {
    _apiCollection = _apiCollection.where((e) => e.id != id).toList();
    _prefs?.setString(_kApiCollection, jsonEncode(_apiCollection.map((e) => e.toJson()).toList()));
    notifyListeners();
  }

  void addApiHistory(ApiRequestItem item) {
    final entry = item.copyWith(
      id: 'hist_${DateTime.now().microsecondsSinceEpoch}',
      updatedAt: DateTime.now(),
    );
    _apiHistory = [entry, ..._apiHistory].take(30).toList();
    _prefs?.setString(_kApiHistory, jsonEncode(_apiHistory.map((e) => e.toJson()).toList()));
    notifyListeners();
  }

  void saveApiEnvVars(Map<String, String> vars) {
    _apiEnvVars = Map<String, String>.from(vars);
    _prefs?.setString(_kApiEnvVars, jsonEncode(_apiEnvVars));
    notifyListeners();
  }

  Future<String?> startCaptureProxy({int port = 8888, bool allowLan = false}) async {
    final err = await captureProxy.start(
      port: port,
      allowLan: allowLan,
      onEntry: (entry, {bool update = false}) {
        if (update) {
          final idx = _capturedEntries.indexWhere((e) => e.id == entry.id);
          if (idx >= 0) {
            _capturedEntries[idx] = entry;
          } else {
            _capturedEntries.insert(0, entry);
          }
        } else {
          _capturedEntries.insert(0, entry);
          if (_capturedEntries.length > 300) {
            _capturedEntries.removeRange(300, _capturedEntries.length);
          }
        }
        notifyListeners();
      },
    );
    notifyListeners();
    return err;
  }

  Future<void> stopCaptureProxy() async {
    await captureProxy.stop();
    notifyListeners();
  }

  void clearCapturedEntries() {
    _capturedEntries.clear();
    notifyListeners();
  }

  void setHarAnalysis(HarAnalysis? analysis) {
    _harAnalysis = analysis;
    notifyListeners();
  }

  /// Inserts sample entries for UI preview / tests only.
  void seedCapturedEntriesForPreview(List<CaptureEntry> entries) {
    _capturedEntries
      ..clear()
      ..addAll(entries);
    notifyListeners();
  }

  @override
  void dispose() {
    captureProxy.stop();
    fileServer.dispose();
    super.dispose();
  }

  void setToolCategory(String category) {
    if (_activeTab == MainTab.toolbox) {
      _navigateTo(tab: MainTab.toolbox, activeToolId: _activeToolId, toolCategory: category);
      return;
    }
    if (_selectedToolCategory == category) return;
    _selectedToolCategory = category;
    notifyListeners();
  }

  void openToolboxCategory(String category) {
    _navigateTo(tab: MainTab.toolbox, activeToolId: null, toolCategory: category);
  }

  void closeActiveTool() {
    goBack();
  }

  void jumpToProbe(ProbeMode mode, String host, {int? port}) {
    _navigateTo(
      tab: MainTab.probe,
      pending: PendingNavigation(probeMode: mode, probeHost: host, probePort: port),
    );
  }

  void jumpToTraceroute(String host, {bool mtr = false}) {
    final clean = host.trim();
    if (clean.isEmpty) return;
    _navigateTo(
      tab: MainTab.probe,
      pending: PendingNavigation(
        probeSection: 'trace',
        probeHost: clean,
        probeAutoMtr: mtr,
      ),
    );
  }

  void openTerminalTarget({
    String? profileId,
    String protocol = 'ssh',
    String? host,
    int? port,
    bool openSftp = false,
  }) {
    _navigateTo(
      tab: MainTab.toolbox,
      activeToolId: ToolIds.terminal,
      pending: PendingNavigation(
        terminalProfileId: profileId,
        terminalProtocol: protocol,
        terminalHost: host?.trim(),
        terminalPort: port,
        terminalOpenSftp: openSftp,
      ),
    );
  }

  void openSnapshotsForDevice(String deviceKeyOrName) {
    final clean = deviceKeyOrName.trim();
    _navigateTo(
      tab: MainTab.toolbox,
      activeToolId: ToolIds.snapshots,
      pending: clean.isEmpty ? null : PendingNavigation(snapshotDeviceFilter: clean),
    );
  }

  void sendToConfigDiff({required bool asBefore, required String text, bool navigate = true}) {
    if (asBefore) {
      stagedDiffBefore = text;
    } else {
      stagedDiffAfter = text;
    }
    if (navigate) {
      _navigateTo(tab: MainTab.toolbox, activeToolId: ToolIds.configDiff);
    } else {
      notifyListeners();
    }
  }

  void openBenchTarget({
    required String engine,
    required String host,
    required int port,
    String token = '',
  }) {
    _navigateTo(
      tab: MainTab.toolbox,
      activeToolId: ToolIds.bench,
      pending: PendingNavigation(
        benchEngine: engine,
        benchHost: host,
        benchPort: port,
        benchToken: token,
      ),
    );
  }

  void jumpToRouteLookup(String query) {
    _navigateTo(
      tab: MainTab.routes,
      pending: PendingNavigation(routeQuery: query),
    );
  }

  PendingNavigation? consumePending() {
    final p = _pending;
    _pending = null;
    return p;
  }

  void toggleFavoriteTool(String toolId) {
    if (_favoriteTools.contains(toolId)) {
      _favoriteTools.remove(toolId);
    } else {
      _favoriteTools.insert(0, toolId);
    }
    _prefs?.setStringList(_kFavorites, _favoriteTools);
    notifyListeners();
  }

  bool isFavoriteTool(String toolId) => _favoriteTools.contains(toolId);

  String aliasFor(String key) => _deviceAliases[key] ?? '';

  void setDeviceAlias(String key, String alias) {
    final trimmed = alias.trim();
    if (trimmed.isEmpty) {
      _deviceAliases.remove(key);
    } else {
      _deviceAliases[key] = trimmed;
    }
    _prefs?.setString(_kAliases, jsonEncode(_deviceAliases));
    notifyListeners();
  }

  void rememberDevices(Iterable<String> keys) {
    var changed = false;
    for (final k in keys) {
      if (_knownDeviceKeys.add(k)) changed = true;
    }
    if (changed) {
      _prefs?.setStringList(_kKnownIps, _knownDeviceKeys.take(1000).toList());
    }
  }

  void saveWolDevice(WolDevice device) {
    final idx = _wolDevices.indexWhere((d) => d.id == device.id);
    if (idx >= 0) {
      _wolDevices[idx] = device;
    } else {
      _wolDevices.insert(0, device);
    }
    _prefs?.setString(_kWol, jsonEncode(_wolDevices.map((d) => d.toJson()).toList()));
    notifyListeners();
  }

  void deleteWolDevice(String id) {
    _wolDevices.removeWhere((d) => d.id == id);
    _prefs?.setString(_kWol, jsonEncode(_wolDevices.map((d) => d.toJson()).toList()));
    notifyListeners();
  }

  void saveBatchGroup(BatchTargetGroup group) {
    final copy = List<BatchTargetGroup>.from(_batchGroups);
    final idx = copy.indexWhere((g) => g.id == group.id);
    if (idx >= 0) {
      copy[idx] = group;
    } else {
      copy.insert(0, group);
    }
    _batchGroups = copy;
    _prefs?.setString(_kBatchGroups, jsonEncode(_batchGroups.map((g) => g.toJson()).toList()));
    notifyListeners();
  }

  void deleteBatchGroup(String id) {
    _batchGroups = _batchGroups.where((g) => g.id != id).toList();
    _prefs?.setString(_kBatchGroups, jsonEncode(_batchGroups.map((g) => g.toJson()).toList()));
    notifyListeners();
  }

  void saveMonitorTarget(MonitorTarget target) {
    final copy = List<MonitorTarget>.from(_monitorTargets);
    final idx = copy.indexWhere((t) => t.id == target.id);
    if (idx >= 0) {
      copy[idx] = target;
    } else {
      copy.insert(0, target);
    }
    _monitorTargets = copy;
    _prefs?.setString(_kMonitorTargets, jsonEncode(_monitorTargets.map((t) => t.toJson()).toList()));
    notifyListeners();
  }

  void deleteMonitorTarget(String id) {
    _monitorTargets = _monitorTargets.where((t) => t.id != id).toList();
    _prefs?.setString(_kMonitorTargets, jsonEncode(_monitorTargets.map((t) => t.toJson()).toList()));
    notifyListeners();
  }

  void saveSiteCheckTarget(SiteCheckTarget target) {
    final copy = List<SiteCheckTarget>.from(_siteCheckTargets);
    final idx = copy.indexWhere((t) => t.id == target.id);
    if (idx >= 0) {
      copy[idx] = target;
    } else {
      copy.add(target);
    }
    _siteCheckTargets = copy;
    _prefs?.setString(_kSiteCheckTargets, jsonEncode(_siteCheckTargets.map((t) => t.toJson()).toList()));
    notifyListeners();
  }

  void deleteSiteCheckTarget(String id) {
    _siteCheckTargets = _siteCheckTargets.where((t) => t.id != id).toList();
    _prefs?.setString(_kSiteCheckTargets, jsonEncode(_siteCheckTargets.map((t) => t.toJson()).toList()));
    notifyListeners();
  }

  void resetSiteCheckTargets() {
    _siteCheckTargets = List<SiteCheckTarget>.from(kDefaultSiteCheckTargets);
    _prefs?.remove(_kSiteCheckTargets);
    notifyListeners();
  }

  void addIcpRecords(List<IcpRecord> records) {
    for (final r in records.reversed) {
      _icpHistory.removeWhere((e) => e.domain.toLowerCase() == r.domain.toLowerCase());
      _icpHistory.insert(0, r);
    }
    if (_icpHistory.length > 200) {
      _icpHistory = _icpHistory.sublist(0, 200);
    }
    _prefs?.setString(_kIcpHistory, jsonEncode(_icpHistory.map((e) => e.toJson()).toList()));
    notifyListeners();
  }

  void clearIcpHistory() {
    _icpHistory.clear();
    _prefs?.remove(_kIcpHistory);
    notifyListeners();
  }

  void saveIcpConfig({required String url, required String key, required String authHeader}) {
    _icpApiUrl = url.trim();
    _icpApiKey = key.trim();
    _icpAuthHeader = authHeader.trim();
    _prefs?.setString(_kIcpApiUrl, _icpApiUrl);
    _prefs?.setString(_kIcpApiKey, _icpApiKey);
    _prefs?.setString(_kIcpAuthHeader, _icpAuthHeader);
    notifyListeners();
  }

  void saveNetworkSettings({required String v6ProbeUrl, required int scanConcurrency}) {
    _v6ProbeUrl = v6ProbeUrl.trim().isEmpty ? 'https://6.ipw.cn' : v6ProbeUrl.trim();
    _scanConcurrency = scanConcurrency.clamp(16, 256);
    _prefs?.setString(_kV6ProbeUrl, _v6ProbeUrl);
    _prefs?.setInt(_kScanConcurrency, _scanConcurrency);
    notifyListeners();
  }

  void updateGlobalNetworkSummary({
    String? interfaceName,
    String? ipv4,
    String? gateway,
    String? ipv6Badge,
    StepStatus? ipv6Status,
    bool? hasVpn,
    int? lanCount,
    bool? probeRunning,
  }) {
    var changed = false;
    if (interfaceName != null && interfaceName != _primaryInterfaceName) {
      _primaryInterfaceName = interfaceName;
      changed = true;
    }
    if (ipv4 != null && ipv4 != _primaryIpv4) {
      _primaryIpv4 = ipv4;
      changed = true;
    }
    if (gateway != null && gateway != _primaryGateway) {
      _primaryGateway = gateway;
      changed = true;
    }
    if (ipv6Badge != null && ipv6Badge != _ipv6TopBadge) {
      _ipv6TopBadge = ipv6Badge;
      changed = true;
    }
    if (ipv6Status != null && ipv6Status != _ipv6TopStatus) {
      _ipv6TopStatus = ipv6Status;
      changed = true;
    }
    if (hasVpn != null && hasVpn != _hasVpnTunnel) {
      _hasVpnTunnel = hasVpn;
      changed = true;
    }
    if (lanCount != null && lanCount != _lanDeviceCount) {
      _lanDeviceCount = lanCount;
      changed = true;
    }
    if (probeRunning != null && probeRunning != _probeRunning) {
      _probeRunning = probeRunning;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  String exportConfigJson({bool includeSecrets = false}) {
    final map = <String, dynamic>{
      'version': 2,
      'theme': _themeMode.name,
      'offlineMode': _offlineMode,
      'privacyMode': _privacyMode,
      'toolboxViewDesktop': _toolboxViewDesktop.name,
      'toolboxViewMobile': _toolboxViewMobile.name,
      'favoriteTools': _favoriteTools,
      'deviceAliases': _deviceAliases,
      'wolDevices': _wolDevices.map((e) => e.toJson()).toList(),
      'batchGroups': _batchGroups.map((e) => e.toJson()).toList(),
      'monitorTargets': _monitorTargets.map((e) => e.toJson()).toList(),
      'siteCheckTargets': _siteCheckTargets.map((e) => e.toJson()).toList(),
      'apiCollection': _apiCollection
          .map((e) => (includeSecrets ? e : e.redacted()).toJson())
          .toList(),
      'v6ProbeUrl': _v6ProbeUrl,
      'scanConcurrency': _scanConcurrency,
      'icpApiUrl': _icpApiUrl,
      if (includeSecrets) 'icpApiKey': _icpApiKey,
      if (includeSecrets) 'icpAuthHeader': _icpAuthHeader,
      if (includeSecrets) 'apiEnvVars': _apiEnvVars,
    };
    return const JsonEncoder.withIndent('  ').convert(map);
  }

  String? importConfigJson(String raw) {
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      if (map['theme'] is String) {
        setThemeMode(switch (map['theme']) {
          'dark' => ThemeMode.dark,
          'system' => ThemeMode.system,
          _ => ThemeMode.light,
        });
      }
      if (map['offlineMode'] is bool) setOfflineMode(map['offlineMode'] as bool);
      if (map['privacyMode'] is bool) setPrivacyMode(map['privacyMode'] as bool);
      if (map['favoriteTools'] is List) {
        _favoriteTools = (map['favoriteTools'] as List).map((e) => e.toString()).toList();
        _prefs?.setStringList(_kFavorites, _favoriteTools);
      }
      if (map['deviceAliases'] is Map) {
        _deviceAliases = (map['deviceAliases'] as Map)
            .map((k, v) => MapEntry(k.toString(), v.toString()));
        _prefs?.setString(_kAliases, jsonEncode(_deviceAliases));
      }
      if (map['wolDevices'] is List) {
        _wolDevices = (map['wolDevices'] as List)
            .whereType<Map<String, dynamic>>()
            .map(WolDevice.fromJson)
            .toList();
        _prefs?.setString(_kWol, jsonEncode(_wolDevices.map((d) => d.toJson()).toList()));
      }
      if (map['batchGroups'] is List) {
        _batchGroups = (map['batchGroups'] as List)
            .whereType<Map<String, dynamic>>()
            .map(BatchTargetGroup.fromJson)
            .toList();
        _prefs?.setString(_kBatchGroups, jsonEncode(_batchGroups.map((g) => g.toJson()).toList()));
      }
      if (map['monitorTargets'] is List) {
        _monitorTargets = (map['monitorTargets'] as List)
            .whereType<Map<String, dynamic>>()
            .map(MonitorTarget.fromJson)
            .toList();
        _prefs?.setString(_kMonitorTargets, jsonEncode(_monitorTargets.map((t) => t.toJson()).toList()));
      }
      if (map['siteCheckTargets'] is List) {
        final parsed = (map['siteCheckTargets'] as List)
            .whereType<Map<String, dynamic>>()
            .map(SiteCheckTarget.fromJson)
            .whereType<SiteCheckTarget>()
            .toList();
        if (parsed.isNotEmpty) {
          _siteCheckTargets = parsed;
          _prefs?.setString(_kSiteCheckTargets, jsonEncode(_siteCheckTargets.map((t) => t.toJson()).toList()));
        }
      }
      if (map['v6ProbeUrl'] is String) {
        _v6ProbeUrl = map['v6ProbeUrl'] as String;
        _prefs?.setString(_kV6ProbeUrl, _v6ProbeUrl);
      }
      if (map['scanConcurrency'] is int) {
        _scanConcurrency = (map['scanConcurrency'] as int).clamp(16, 256);
        _prefs?.setInt(_kScanConcurrency, _scanConcurrency);
      }
      if (map['icpApiUrl'] is String) {
        _icpApiUrl = map['icpApiUrl'] as String;
        _prefs?.setString(_kIcpApiUrl, _icpApiUrl);
      }
      if (map['icpApiKey'] is String) {
        _icpApiKey = map['icpApiKey'] as String;
        _prefs?.setString(_kIcpApiKey, _icpApiKey);
      }
      if (map['icpAuthHeader'] is String) {
        _icpAuthHeader = map['icpAuthHeader'] as String;
        _prefs?.setString(_kIcpAuthHeader, _icpAuthHeader);
      }
      if (map['toolboxViewDesktop'] is String) {
        _toolboxViewDesktop = ToolboxViewMode.values.firstWhere(
          (e) => e.name == map['toolboxViewDesktop'],
          orElse: () => _toolboxViewDesktop,
        );
        _prefs?.setString(_kToolboxViewDesktop, _toolboxViewDesktop.name);
      }
      if (map['toolboxViewMobile'] is String) {
        _toolboxViewMobile = ToolboxViewMode.values.firstWhere(
          (e) => e.name == map['toolboxViewMobile'],
          orElse: () => _toolboxViewMobile,
        );
        _prefs?.setString(_kToolboxViewMobile, _toolboxViewMobile.name);
      }
      if (map['apiCollection'] is List) {
        _apiCollection = (map['apiCollection'] as List)
            .whereType<Map<String, dynamic>>()
            .map(ApiRequestItem.fromJson)
            .toList();
        _prefs?.setString(_kApiCollection, jsonEncode(_apiCollection.map((e) => e.toJson()).toList()));
      }
      if (map['apiEnvVars'] is Map) {
        _apiEnvVars = (map['apiEnvVars'] as Map)
            .map((k, v) => MapEntry(k.toString(), v.toString()));
        _prefs?.setString(_kApiEnvVars, jsonEncode(_apiEnvVars));
      }
      notifyListeners();
      return null;
    } catch (e) {
      return 'JSON 格式无效：$e';
    }
  }
}

class AppScope extends InheritedNotifier<AppController> {
  const AppScope({
    super.key,
    required AppController controller,
    required super.child,
  }) : super(notifier: controller);

  static AppController of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope not found in widget tree');
    return scope!.notifier!;
  }
}

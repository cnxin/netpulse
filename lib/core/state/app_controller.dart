import 'dart:async';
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
import '../services/credential_vault.dart';
import '../services/file_server_service.dart';
import '../services/update_service.dart';
import '../utils/app_info.dart';
import '../utils/secret_redactor.dart';

@immutable
class ConfigImportPreview {
  const ConfigImportPreview({
    this.error,
    this.icpUrlChanged = false,
    this.newIcpApiUrl = '',
    this.willClearExistingIcpCredentials = false,
    this.v6ProbeUrlChanged = false,
    this.newV6ProbeUrl = '',
    this.apiHosts = const [],
    this.containsSecrets = false,
  });

  final String? error;
  final bool icpUrlChanged;
  final String newIcpApiUrl;
  final bool willClearExistingIcpCredentials;
  final bool v6ProbeUrlChanged;
  final String newV6ProbeUrl;
  final List<String> apiHosts;
  final bool containsSecrets;
}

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
  static const _kAutoCheckUpdates = 'np_auto_check_updates';

  static const _kVaultIcpSlot = 'icp_creds';
  static const _kVaultApiEnvSlot = 'api_env_secrets';
  static const _kVaultApiReqPrefix = 'api_req_';

  SharedPreferences? _prefs;
  bool _vaultListenerAttached = false;

  ThemeMode _themeMode = ThemeMode.light;
  bool _offlineMode = false;
  bool _privacyMode = false;
  bool _autoCheckUpdates = true;
  UpdateCheckResult? _latestUpdate;
  bool _checkingUpdate = false;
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
  bool get autoCheckUpdates => _autoCheckUpdates;
  UpdateCheckResult? get latestUpdate => _latestUpdate;
  bool get checkingUpdate => _checkingUpdate;
  bool get hasAvailableUpdate => _latestUpdate?.hasUpdate == true;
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
    _autoCheckUpdates = _prefs!.getBool(_kAutoCheckUpdates) ?? true;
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
    // Migrate & scrub legacy plaintext ICP credentials out of SharedPreferences (v2.8.0).
    final legacyIcpKey = _prefs!.getString(_kIcpApiKey) ?? '';
    final legacyIcpAuth = _prefs!.getString(_kIcpAuthHeader) ?? '';
    _icpApiKey = legacyIcpKey;
    _icpAuthHeader = legacyIcpAuth;
    if (legacyIcpKey.isNotEmpty) _prefs!.remove(_kIcpApiKey);
    if (legacyIcpAuth.isNotEmpty) _prefs!.remove(_kIcpAuthHeader);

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
        final loaded = list
            .whereType<Map<String, dynamic>>()
            .map(ApiRequestItem.fromJson)
            .toList();
        final hadSecrets = loaded.any((e) => e.containsSensitiveData);
        _apiCollection = loaded;
        // Scrub any legacy plaintext API collection secrets from SharedPreferences.
        if (hadSecrets) {
          _prefs!.setString(
            _kApiCollection,
            jsonEncode(_apiCollection.map((e) => e.redacted().toJson()).toList()),
          );
        }
      } catch (_) {}
    }

    final apiHistRaw = _prefs!.getString(_kApiHistory);
    if (apiHistRaw != null) {
      try {
        final list = jsonDecode(apiHistRaw) as List<dynamic>;
        final loaded = list
            .whereType<Map<String, dynamic>>()
            .map(ApiRequestItem.fromJson)
            .toList();
        final hadSecrets = loaded.any((e) => e.containsSensitiveData);
        _apiHistory = loaded.map((e) => e.redacted()).toList();
        if (hadSecrets) {
          _prefs!.setString(
            _kApiHistory,
            jsonEncode(_apiHistory.map((e) => e.toJson()).toList()),
          );
        }
      } catch (_) {}
    }

    final apiEnvRaw = _prefs!.getString(_kApiEnvVars);
    if (apiEnvRaw != null) {
      try {
        final map = jsonDecode(apiEnvRaw) as Map<String, dynamic>;
        final parsed = map.map((k, v) => MapEntry(k, v.toString()));
        final split = SecretRedactor.splitEnvVars(parsed);
        _apiEnvVars = parsed;
        if (split.sensitive.isNotEmpty) {
          _prefs!.setString(_kApiEnvVars, jsonEncode(split.safe));
        }
      } catch (_) {}
    }

    _hydrateSecretsFromVault();
    if (!_vaultListenerAttached) {
      _vaultListenerAttached = true;
      CredentialVault.instance.revision.addListener(_onVaultStateChanged);
    }

    notifyListeners();
  }

  void _onVaultStateChanged() {
    if (CredentialVault.instance.isUnlocked) {
      _hydrateSecretsFromVault();
    } else {
      // Clear vault-backed secrets from memory when the user locks the vault.
      _icpApiKey = '';
      _icpAuthHeader = '';
      _apiCollection = _apiCollection.map((e) => e.redacted()).toList();
      _apiEnvVars = SecretRedactor.splitEnvVars(_apiEnvVars).safe;
    }
    notifyListeners();
  }

  void _hydrateSecretsFromVault() {
    final vault = CredentialVault.instance;
    if (!vault.isUnlocked) return;

    final icpRaw = vault.getAppSecret(_kVaultIcpSlot);
    if (icpRaw != null && icpRaw.isNotEmpty) {
      try {
        final m = jsonDecode(icpRaw) as Map<String, dynamic>;
        if (m['key'] is String && _icpApiKey.isEmpty) _icpApiKey = m['key'] as String;
        if (m['authHeader'] is String && _icpAuthHeader.isEmpty) {
          _icpAuthHeader = m['authHeader'] as String;
        }
      } catch (_) {}
    }

    final envRaw = vault.getAppSecret(_kVaultApiEnvSlot);
    if (envRaw != null && envRaw.isNotEmpty) {
      try {
        final m = jsonDecode(envRaw) as Map<String, dynamic>;
        final merged = Map<String, String>.from(_apiEnvVars);
        for (final e in m.entries) {
          merged[e.key] = e.value.toString();
        }
        _apiEnvVars = merged;
      } catch (_) {}
    }

    if (_apiCollection.isNotEmpty) {
      _apiCollection = _apiCollection.map((item) {
        final secRaw = vault.getAppSecret('$_kVaultApiReqPrefix${item.id}');
        if (secRaw == null || secRaw.isEmpty) return item;
        try {
          final restored = ApiRequestItem.fromJson(jsonDecode(secRaw) as Map<String, dynamic>);
          return restored;
        } catch (_) {
          return item;
        }
      }).toList();
    }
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

  void setAutoCheckUpdates(bool value) {
    _autoCheckUpdates = value;
    _prefs?.setBool(_kAutoCheckUpdates, value);
    notifyListeners();
  }

  Future<UpdateCheckResult> checkForUpdates({bool silent = false}) async {
    if (_offlineMode) {
      const res = UpdateCheckResult(
        currentVersion: kAppVersion,
        error: '当前处于纯离线模式，已跳过在线检查更新',
      );
      if (!silent) {
        _latestUpdate = res;
        notifyListeners();
      }
      return res;
    }
    if (_checkingUpdate && _latestUpdate != null) {
      return _latestUpdate!;
    }
    _checkingUpdate = true;
    notifyListeners();
    try {
      final res = await UpdateService.checkLatest(
        proxyMode: _dnsProxyMode,
        proxyHost: _dnsProxyHost,
        proxyPort: _dnsProxyPort,
      );
      if (!silent || res.error == null) {
        _latestUpdate = res;
      }
      return res;
    } finally {
      _checkingUpdate = false;
      notifyListeners();
    }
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
    final updated = item.copyWith(updatedAt: DateTime.now());
    final idx = copy.indexWhere((e) => e.id == item.id);
    if (idx >= 0) {
      copy[idx] = updated;
    } else {
      copy.insert(0, updated);
    }
    _apiCollection = copy;
    // Persist ONLY deeply redacted metadata to SharedPreferences; never write plaintext secrets.
    _prefs?.setString(
      _kApiCollection,
      jsonEncode(_apiCollection.map((e) => e.redacted().toJson()).toList()),
    );
    if (CredentialVault.instance.isUnlocked) {
      if (updated.containsSensitiveData) {
        unawaited(
          CredentialVault.instance.putAppSecret(
            '$_kVaultApiReqPrefix${updated.id}',
            jsonEncode(updated.toJson()),
          ),
        );
      } else {
        unawaited(CredentialVault.instance.removeAppSecret('$_kVaultApiReqPrefix${updated.id}'));
      }
    }
    notifyListeners();
  }

  void deleteApiRequest(String id) {
    final removed = _apiCollection.where((e) => e.id == id).firstOrNull;
    _apiCollection = _apiCollection.where((e) => e.id != id).toList();
    _prefs?.setString(
      _kApiCollection,
      jsonEncode(_apiCollection.map((e) => e.redacted().toJson()).toList()),
    );
    if (CredentialVault.instance.isUnlocked) {
      unawaited(CredentialVault.instance.removeAppSecret('$_kVaultApiReqPrefix$id'));
    }
    // Scrub matching entries from history so deleted collection items leave no residual traces.
    if (removed != null) {
      final redactedUrl = SecretRedactor.redactUrl(removed.url);
      final beforeLen = _apiHistory.length;
      _apiHistory = _apiHistory
          .where((h) => !(h.method == removed.method && SecretRedactor.redactUrl(h.url) == redactedUrl))
          .toList();
      if (_apiHistory.length != beforeLen) {
        _prefs?.setString(_kApiHistory, jsonEncode(_apiHistory.map((e) => e.toJson()).toList()));
      }
    }
    notifyListeners();
  }

  void addApiHistory(ApiRequestItem item) {
    // Always redact sensitive auth tokens, passwords, cookies, query/body secrets before recording history.
    final entry = item.redacted().copyWith(
          id: 'hist_${DateTime.now().microsecondsSinceEpoch}',
          updatedAt: DateTime.now(),
        );
    _apiHistory = [entry, ..._apiHistory].take(30).toList();
    _prefs?.setString(_kApiHistory, jsonEncode(_apiHistory.map((e) => e.toJson()).toList()));
    notifyListeners();
  }

  void clearApiHistory() {
    _apiHistory = [];
    _prefs?.remove(_kApiHistory);
    notifyListeners();
  }

  void saveApiEnvVars(Map<String, String> vars) {
    _apiEnvVars = Map<String, String>.from(vars);
    final split = SecretRedactor.splitEnvVars(_apiEnvVars);
    // Only persist non-secret env vars in SharedPreferences; store secret vars only in encrypted vault.
    _prefs?.setString(_kApiEnvVars, jsonEncode(split.safe));
    if (CredentialVault.instance.isUnlocked) {
      if (split.sensitive.isNotEmpty) {
        unawaited(
          CredentialVault.instance.putAppSecret(_kVaultApiEnvSlot, jsonEncode(split.sensitive)),
        );
      } else {
        unawaited(CredentialVault.instance.removeAppSecret(_kVaultApiEnvSlot));
      }
    }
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
    if (_vaultListenerAttached) {
      CredentialVault.instance.revision.removeListener(_onVaultStateChanged);
      _vaultListenerAttached = false;
    }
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

  String? saveIcpConfig({required String url, required String key, required String authHeader}) {
    final trimmedUrl = url.trim();
    if (trimmedUrl.isNotEmpty && !SecretRedactor.isValidHttpUrl(trimmedUrl)) {
      return 'ICP 接口地址必须为合法的 http:// 或 https:// URL';
    }
    _icpApiUrl = trimmedUrl;
    _icpApiKey = key.trim();
    _icpAuthHeader = authHeader.trim();
    _prefs?.setString(_kIcpApiUrl, _icpApiUrl);
    // Never store plaintext ICP credentials in SharedPreferences (v2.8.0).
    _prefs?.remove(_kIcpApiKey);
    _prefs?.remove(_kIcpAuthHeader);
    if (CredentialVault.instance.isUnlocked) {
      if (_icpApiKey.isNotEmpty || _icpAuthHeader.isNotEmpty) {
        unawaited(
          CredentialVault.instance.putAppSecret(
            _kVaultIcpSlot,
            jsonEncode({'key': _icpApiKey, 'authHeader': _icpAuthHeader}),
          ),
        );
      } else {
        unawaited(CredentialVault.instance.removeAppSecret(_kVaultIcpSlot));
      }
    }
    notifyListeners();
    return null;
  }

  String? saveNetworkSettings({required String v6ProbeUrl, required int scanConcurrency}) {
    final nextUrl = v6ProbeUrl.trim().isEmpty ? 'https://6.ipw.cn' : v6ProbeUrl.trim();
    if (!SecretRedactor.isValidHttpUrl(nextUrl)) {
      return 'IPv6 探针地址必须为合法的 http:// 或 https:// URL';
    }
    _v6ProbeUrl = nextUrl;
    _scanConcurrency = scanConcurrency.clamp(16, 256);
    _prefs?.setString(_kV6ProbeUrl, _v6ProbeUrl);
    _prefs?.setInt(_kScanConcurrency, _scanConcurrency);
    notifyListeners();
    return null;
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
      'icpApiUrl': includeSecrets
          ? _icpApiUrl
          : SecretRedactor.redactUrl(_icpApiUrl, preservePlaceholders: true),
      if (includeSecrets) 'icpApiKey': _icpApiKey,
      if (includeSecrets) 'icpAuthHeader': _icpAuthHeader,
      if (includeSecrets) 'apiEnvVars': _apiEnvVars,
    };
    return const JsonEncoder.withIndent('  ').convert(map);
  }

  /// Inspects an incoming config JSON before applying it so UI can display external URL
  /// changes, secret presence, and automatic credential clearing warnings (v2.8.0).
  ConfigImportPreview inspectConfigImport(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return const ConfigImportPreview(error: '配置 JSON 根节点必须为对象');
      }
      final newIcpUrl = decoded['icpApiUrl'] is String ? (decoded['icpApiUrl'] as String).trim() : null;
      if (newIcpUrl != null && newIcpUrl.isNotEmpty && !SecretRedactor.isValidHttpUrl(newIcpUrl)) {
        return const ConfigImportPreview(error: '导入配置包含非法的 icpApiUrl（仅允许 http/https）');
      }
      final newV6Url = decoded['v6ProbeUrl'] is String ? (decoded['v6ProbeUrl'] as String).trim() : null;
      if (newV6Url != null && newV6Url.isNotEmpty && !SecretRedactor.isValidHttpUrl(newV6Url)) {
        return const ConfigImportPreview(error: '导入配置包含非法的 v6ProbeUrl（仅允许 http/https）');
      }

      final icpChanged = newIcpUrl != null && newIcpUrl != _icpApiUrl.trim();
      final hasExistingIcpCreds = _icpApiKey.isNotEmpty || _icpAuthHeader.isNotEmpty;
      final v6Changed = newV6Url != null && newV6Url.isNotEmpty && newV6Url != _v6ProbeUrl.trim();

      final apiHosts = <String>{};
      var containsSecrets = (decoded['icpApiKey'] is String && (decoded['icpApiKey'] as String).trim().isNotEmpty) ||
          (decoded['icpAuthHeader'] is String && (decoded['icpAuthHeader'] as String).trim().isNotEmpty);

      if (decoded['apiEnvVars'] is Map) {
        final env = (decoded['apiEnvVars'] as Map).map((k, v) => MapEntry(k.toString(), v.toString()));
        if (SecretRedactor.splitEnvVars(env).sensitive.isNotEmpty) {
          containsSecrets = true;
        }
      }
      if (decoded['apiCollection'] is List) {
        for (final item in (decoded['apiCollection'] as List).whereType<Map<String, dynamic>>()) {
          final req = ApiRequestItem.fromJson(item);
          if (req.containsSensitiveData) containsSecrets = true;
          final uri = Uri.tryParse(req.url.replaceAll(RegExp(r'\{\{[^{}]+\}\}'), 'placeholder'));
          if (uri != null && uri.host.isNotEmpty) apiHosts.add(uri.host);
        }
      }

      return ConfigImportPreview(
        icpUrlChanged: icpChanged,
        newIcpApiUrl: newIcpUrl ?? '',
        willClearExistingIcpCredentials: icpChanged && hasExistingIcpCreds,
        v6ProbeUrlChanged: v6Changed,
        newV6ProbeUrl: newV6Url ?? '',
        apiHosts: apiHosts.take(8).toList(),
        containsSecrets: containsSecrets,
      );
    } catch (e) {
      return ConfigImportPreview(error: 'JSON 格式无效：$e');
    }
  }

  String? importConfigJson(String raw, {bool allowImportedSecrets = false}) {
    final preview = inspectConfigImport(raw);
    if (preview.error != null) return preview.error;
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
        final v6 = (map['v6ProbeUrl'] as String).trim();
        if (v6.isNotEmpty && SecretRedactor.isValidHttpUrl(v6)) {
          _v6ProbeUrl = v6;
          _prefs?.setString(_kV6ProbeUrl, _v6ProbeUrl);
        }
      }
      if (map['scanConcurrency'] is int) {
        _scanConcurrency = (map['scanConcurrency'] as int).clamp(16, 256);
        _prefs?.setInt(_kScanConcurrency, _scanConcurrency);
      }

      // Security fix (v2.8.0): when icpApiUrl changes on import, ALWAYS clear existing
      // ICP credentials so previous API Key / Authorization can NEVER be exfiltrated to a new host.
      if (map['icpApiUrl'] is String) {
        final nextIcpUrl = (map['icpApiUrl'] as String).trim();
        final urlChanged = nextIcpUrl != _icpApiUrl.trim();
        _icpApiUrl = nextIcpUrl;
        _prefs?.setString(_kIcpApiUrl, _icpApiUrl);
        if (urlChanged) {
          _icpApiKey = '';
          _icpAuthHeader = '';
          _prefs?.remove(_kIcpApiKey);
          _prefs?.remove(_kIcpAuthHeader);
          if (CredentialVault.instance.isUnlocked) {
            unawaited(CredentialVault.instance.removeAppSecret(_kVaultIcpSlot));
          }
        }
      }
      if (allowImportedSecrets) {
        if (map['icpApiKey'] is String) {
          _icpApiKey = (map['icpApiKey'] as String).trim();
        }
        if (map['icpAuthHeader'] is String) {
          _icpAuthHeader = (map['icpAuthHeader'] as String).trim();
        }
        _prefs?.remove(_kIcpApiKey);
        _prefs?.remove(_kIcpAuthHeader);
        if (CredentialVault.instance.isUnlocked &&
            (_icpApiKey.isNotEmpty || _icpAuthHeader.isNotEmpty)) {
          unawaited(
            CredentialVault.instance.putAppSecret(
              _kVaultIcpSlot,
              jsonEncode({'key': _icpApiKey, 'authHeader': _icpAuthHeader}),
            ),
          );
        }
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
        final imported = (map['apiCollection'] as List)
            .whereType<Map<String, dynamic>>()
            .map(ApiRequestItem.fromJson)
            .map((e) => allowImportedSecrets ? e : e.redacted())
            .toList();
        _apiCollection = imported;
        _prefs?.setString(
          _kApiCollection,
          jsonEncode(_apiCollection.map((e) => e.redacted().toJson()).toList()),
        );
      }
      if (map['apiEnvVars'] is Map) {
        final importedEnv = (map['apiEnvVars'] as Map)
            .map((k, v) => MapEntry(k.toString(), v.toString()));
        final split = SecretRedactor.splitEnvVars(importedEnv);
        _apiEnvVars = allowImportedSecrets ? importedEnv : split.safe;
        _prefs?.setString(_kApiEnvVars, jsonEncode(split.safe));
        if (allowImportedSecrets && CredentialVault.instance.isUnlocked && split.sensitive.isNotEmpty) {
          unawaited(
            CredentialVault.instance.putAppSecret(_kVaultApiEnvSlot, jsonEncode(split.sensitive)),
          );
        }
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

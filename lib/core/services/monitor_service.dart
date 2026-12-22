import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/batch3_models.dart';
import '../models/network_models.dart';
import '../utils/app_info.dart';
import '../utils/formatters.dart';
import '../utils/platform_info.dart';
import '../utils/secret_redactor.dart';
import 'credential_vault.dart';
import 'probe_service.dart';

typedef MonitorProbeRunner = Future<ProbeSample> Function(MonitorTarget target, int seq);
typedef MonitorWebhookSender = Future<({bool ok, String message})> Function(
  Uri uri,
  Map<String, dynamic> payload,
);
typedef MonitorDesktopNotifier = Future<void> Function(String title, String body);

/// App-wide background uptime monitor hosted by [AppController].
///
/// Continues running when the user switches away from [MonitorPage], persists recent
/// status-change alerts, supports best-effort desktop OS notifications (zero extra native
/// plugins) and optional Webhook alerts (Feishu / DingTalk / WeCom / generic JSON).
class MonitorService extends ChangeNotifier {
  static const String _kIntervalKey = 'np_monitor_interval_sec_v1';
  static const String _kDesktopNotifyKey = 'np_monitor_desktop_notify_v1';
  static const String _kEventsKey = 'np_monitor_events_v1';
  static const String _kVaultWebhookSlot = 'monitor_webhook_url';
  static const int maxHistoryPerTarget = 24;
  static const int maxPersistedEvents = 100;

  MonitorService({
    this.probeRunner,
    this.webhookSender,
    this.desktopNotifier,
  });

  final MonitorProbeRunner? probeRunner;
  final MonitorWebhookSender? webhookSender;
  final MonitorDesktopNotifier? desktopNotifier;

  int _intervalSec = 10;
  bool _running = false;
  bool _polling = false;
  bool _desktopNotify = PlatformInfo.isDesktop;
  String _webhookUrl = '';
  String? _lastWebhookStatus;
  MonitorEvent? _latestAlert;

  Timer? _timer;
  List<MonitorTarget> Function()? _targetsProvider;
  final Map<String, MonitorState> _states = {};
  final List<MonitorEvent> _events = [];

  int get intervalSec => _intervalSec;
  bool get running => _running;
  bool get polling => _polling;
  bool get desktopNotify => _desktopNotify;
  String get webhookUrl => _webhookUrl;
  String? get lastWebhookStatus => _lastWebhookStatus;
  MonitorEvent? get latestAlert => _latestAlert;
  Map<String, MonitorState> get states => Map.unmodifiable(_states);
  List<MonitorEvent> get events => List.unmodifiable(_events);

  MonitorState stateOf(String targetId) => _states[targetId] ?? const MonitorState();

  int get downCount =>
      _states.values.where((s) => s.status != null && s.status != ProbeStatus.ok).length;

  int get upCount => _states.values.where((s) => s.status == ProbeStatus.ok).length;

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedInterval = prefs.getInt(_kIntervalKey);
      if (savedInterval != null && savedInterval >= 5 && savedInterval <= 3600) {
        _intervalSec = savedInterval;
      }
      final savedNotify = prefs.getBool(_kDesktopNotifyKey);
      if (savedNotify != null) {
        _desktopNotify = savedNotify;
      }
      final rawEvents = prefs.getString(_kEventsKey);
      if (rawEvents != null && rawEvents.isNotEmpty) {
        final decoded = jsonDecode(rawEvents);
        if (decoded is List) {
          _events
            ..clear()
            ..addAll(
              decoded
                  .whereType<Map<String, dynamic>>()
                  .map(MonitorEvent.fromJson)
                  .take(maxPersistedEvents),
            );
        }
      }
      hydrateFromVault();
      notifyListeners();
    } catch (_) {}
  }

  void hydrateFromVault() {
    if (!CredentialVault.instance.isUnlocked) return;
    final saved = CredentialVault.instance.getAppSecret(_kVaultWebhookSlot);
    if (saved != null && saved.isNotEmpty) {
      _webhookUrl = saved;
      notifyListeners();
    }
  }

  void onVaultLocked() {
    if (_webhookUrl.isNotEmpty) {
      _webhookUrl = '';
      notifyListeners();
    }
  }

  Future<void> setIntervalSec(int sec) async {
    final normalized = sec.clamp(5, 3600);
    if (_intervalSec == normalized) return;
    _intervalSec = normalized;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kIntervalKey, normalized);
    } catch (_) {}
    if (_running && _targetsProvider != null) {
      _timer?.cancel();
      _timer = Timer.periodic(Duration(seconds: _intervalSec), (_) {
        unawaited(pollNow());
      });
    }
    notifyListeners();
  }

  Future<void> setDesktopNotify(bool enabled) async {
    if (_desktopNotify == enabled) return;
    _desktopNotify = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kDesktopNotifyKey, enabled);
    } catch (_) {}
    notifyListeners();
  }

  /// Sets optional Webhook URL (strictly validated http/https).
  /// Stored in [CredentialVault] when unlocked; kept in session memory only when locked.
  String? setWebhookUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isNotEmpty && !SecretRedactor.isValidHttpUrl(trimmed)) {
      return 'Webhook 地址必须为合法的 http:// 或 https:// URL';
    }
    _webhookUrl = trimmed;
    _lastWebhookStatus = null;
    if (CredentialVault.instance.isUnlocked) {
      if (trimmed.isEmpty) {
        unawaited(CredentialVault.instance.removeAppSecret(_kVaultWebhookSlot));
      } else {
        unawaited(CredentialVault.instance.putAppSecret(_kVaultWebhookSlot, trimmed));
      }
    }
    notifyListeners();
    return null;
  }

  /// Starts periodic background monitoring using [targetsProvider].
  /// Returns an error string if no enabled targets exist, or `null` on success.
  String? start(List<MonitorTarget> Function() targetsProvider) {
    final active = targetsProvider().where((t) => t.enabled).toList();
    if (active.isEmpty) {
      return '请先添加并启用至少一个监控目标';
    }
    _targetsProvider = targetsProvider;
    _timer?.cancel();
    _running = true;
    notifyListeners();
    unawaited(pollNow());
    _timer = Timer.periodic(Duration(seconds: _intervalSec), (_) {
      unawaited(pollNow());
    });
    return null;
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    if (_running) {
      _running = false;
      notifyListeners();
    }
  }

  void removeTargetState(String id) {
    if (_states.remove(id) != null) {
      notifyListeners();
    }
  }

  Future<void> clearEvents() async {
    _events.clear();
    _latestAlert = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kEventsKey);
    } catch (_) {}
    notifyListeners();
  }

  void resetStats() {
    _states.clear();
    notifyListeners();
  }

  /// Runs a single poll cycle across all enabled targets.
  Future<List<MonitorEvent>> pollNow({List<MonitorTarget>? overrideTargets}) async {
    if (_polling) return const [];
    final targets = (overrideTargets ?? _targetsProvider?.call() ?? const <MonitorTarget>[])
        .where((t) => t.enabled)
        .toList();
    if (targets.isEmpty) return const [];

    _polling = true;
    final triggered = <MonitorEvent>[];
    try {
      await Future.wait(targets.map((target) async {
        final prev = _states[target.id] ?? const MonitorState();
        final seq = prev.totalChecks + 1;
        final sample = await _runProbe(target, seq);

        final wasOk = prev.status == ProbeStatus.ok;
        final isOk = sample.status == ProbeStatus.ok;
        final hist = [...prev.history, sample.status];
        if (hist.length > maxHistoryPerTarget) {
          hist.removeRange(0, hist.length - maxHistoryPerTarget);
        }

        _states[target.id] = MonitorState(
          status: sample.status,
          lastRttMs: sample.rttMs,
          totalChecks: seq,
          failedChecks: prev.failedChecks + (isOk ? 0 : 1),
          history: hist,
          lastChecked: sample.timestamp,
        );

        if (prev.status != null && wasOk != isOk) {
          final ev = MonitorEvent(
            timestamp: sample.timestamp,
            targetName: target.name,
            isDown: !isOk,
            message: isOk
                ? '已恢复在线 (${sample.rttMs?.toStringAsFixed(1) ?? "—"} ms)'
                : '检测到掉线（${sample.message ?? sample.status.name}）',
          );
          triggered.add(ev);
          _events.insert(0, ev);
          if (_events.length > maxPersistedEvents) {
            _events.removeRange(maxPersistedEvents, _events.length);
          }
          _latestAlert = ev;
          unawaited(_dispatchAlerts(ev, target));
        }
      }));

      if (triggered.isNotEmpty) {
        unawaited(_persistEvents());
      }
      return triggered;
    } finally {
      _polling = false;
      notifyListeners();
    }
  }

  Future<ProbeSample> _runProbe(MonitorTarget target, int seq) {
    if (probeRunner != null) {
      return probeRunner!(target, seq);
    }
    return target.mode == ProbeMode.tcping
        ? ProbeService.tcpingOnce(seq: seq, host: target.host, port: target.port)
        : ProbeService.pingOnce(seq: seq, host: target.host);
  }

  Future<void> _persistEvents() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _kEventsKey,
        jsonEncode(_events.take(maxPersistedEvents).map((e) => e.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<void> _dispatchAlerts(MonitorEvent ev, MonitorTarget target) async {
    final title = ev.isDown ? 'NetPulse 掉线告警：${ev.targetName}' : 'NetPulse 恢复在线：${ev.targetName}';
    final body = '${target.displayEndpoint} · ${ev.message}';
    if (_desktopNotify) {
      unawaited(_sendDesktopNotification(title, body));
    }
    if (_webhookUrl.isNotEmpty) {
      final res = await sendWebhookEvent(
        url: _webhookUrl,
        event: ev,
        endpoint: target.displayEndpoint,
      );
      _lastWebhookStatus = '${formatTimeHms(DateTime.now())} ${res.message}';
      notifyListeners();
    }
  }

  /// Sends a test Webhook message to verify connectivity and payload formatting.
  Future<({bool ok, String message})> sendTestWebhook() async {
    if (_webhookUrl.isEmpty) {
      return (ok: false, message: '请先填写 Webhook 地址');
    }
    final ev = MonitorEvent(
      timestamp: DateTime.now(),
      targetName: 'NetPulse 监控测试',
      isDown: false,
      message: '这是一条来自 NetPulse 后台掉线监控的测试通知',
    );
    final res = await sendWebhookEvent(url: _webhookUrl, event: ev, endpoint: '127.0.0.1');
    _lastWebhookStatus = '${formatTimeHms(DateTime.now())} ${res.message}';
    notifyListeners();
    return res;
  }

  /// Builds a provider-compatible JSON payload (Feishu / DingTalk / WeCom / Generic).
  static Map<String, dynamic> buildWebhookPayload({
    required Uri uri,
    required MonitorEvent event,
    required String endpoint,
  }) {
    final tag = event.isDown ? '[掉线告警]' : '[恢复在线]';
    final text =
        '$tag NetPulse 监控 · ${event.targetName} ($endpoint)\n${event.message}\n时间：${formatDateTime(event.timestamp)}';
    final host = uri.host.toLowerCase();
    if (host.contains('feishu.cn') || host.contains('larksuite.com')) {
      return {
        'msg_type': 'text',
        'content': {'text': text},
      };
    }
    if (host.contains('dingtalk.com') || host.contains('qyapi.weixin.qq.com')) {
      return {
        'msgtype': 'text',
        'text': {'content': text},
      };
    }
    return {
      'app': 'NetPulse',
      'event': event.isDown ? 'down' : 'recovered',
      'target': event.targetName,
      'endpoint': endpoint,
      'message': event.message,
      'timestamp': event.timestamp.toUtc().toIso8601String(),
      'text': text,
      'content': text,
    };
  }

  Future<({bool ok, String message})> sendWebhookEvent({
    required String url,
    required MonitorEvent event,
    required String endpoint,
  }) async {
    final trimmed = url.trim();
    if (!SecretRedactor.isValidHttpUrl(trimmed)) {
      return (ok: false, message: 'Webhook URL 无效');
    }
    final uri = Uri.parse(trimmed);
    final payload = buildWebhookPayload(uri: uri, event: event, endpoint: endpoint);
    if (webhookSender != null) {
      return webhookSender!(uri, payload);
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..userAgent = kAppUserAgent;
    try {
      final req = await client.postUrl(uri).timeout(const Duration(seconds: 8));
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
      final bytes = utf8.encode(jsonEncode(payload));
      req.contentLength = bytes.length;
      req.add(bytes);
      final res = await req.close().timeout(const Duration(seconds: 8));
      await res.drain<void>();
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return (ok: true, message: 'Webhook 推送成功 (HTTP ${res.statusCode})');
      }
      return (ok: false, message: 'Webhook 返回 HTTP ${res.statusCode}');
    } catch (e) {
      return (ok: false, message: 'Webhook 推送失败：$e');
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _sendDesktopNotification(String title, String body) async {
    if (desktopNotifier != null) {
      await desktopNotifier!(title, body);
      return;
    }
    if (!PlatformInfo.isDesktop) return;
    String sanitize(String s) => s.replaceAll(RegExp(r'[\r\n\x00-\x1F]'), ' ').trim();
    final safeTitle = sanitize(title);
    final safeBody = sanitize(body);
    try {
      if (PlatformInfo.isMacOS) {
        final escTitle = safeTitle.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
        final escBody = safeBody.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
        await Process.run('/usr/bin/osascript', [
          '-e',
          'display notification "$escBody" with title "$escTitle"',
        ]).timeout(const Duration(seconds: 3));
      } else if (PlatformInfo.isLinux) {
        await Process.run('notify-send', [safeTitle, safeBody])
            .timeout(const Duration(seconds: 3));
      } else if (PlatformInfo.isWindows) {
        final psTitle = safeTitle.replaceAll("'", "''");
        final psBody = safeBody.replaceAll("'", "''");
        await Process.run('powershell', [
          '-NoProfile',
          '-WindowStyle',
          'Hidden',
          '-Command',
          "Add-Type -AssemblyName System.Windows.Forms; "
              "\$n = New-Object System.Windows.Forms.NotifyIcon; "
              "\$n.Icon = [System.Drawing.SystemIcons]::Information; "
              "\$n.Visible = \$true; "
              "\$n.ShowBalloonTip(4000, '$psTitle', '$psBody', [System.Windows.Forms.ToolTipIcon]::Warning); "
              "Start-Sleep -Milliseconds 4200; \$n.Dispose()",
        ]).timeout(const Duration(seconds: 6));
      }
    } catch (_) {
      // Best-effort OS notification: never fail monitoring if desktop notification is unavailable.
    }
  }

  /// Exports persisted alert events as CSV text.
  String exportEventsCsv({bool privacyMode = false}) {
    final buf = StringBuffer('时间,目标,状态,详情\n');
    for (final ev in _events) {
      final ts = formatDateTime(ev.timestamp);
      final target = privacyMode ? maskIpInText(ev.targetName, true) : ev.targetName;
      final state = ev.isDown ? '掉线' : '恢复';
      final msg = (privacyMode ? maskIpInText(ev.message, true) : ev.message).replaceAll('"', '""');
      buf.writeln('"$ts","${target.replaceAll('"', '""')}","$state","$msg"');
    }
    return buf.toString();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }
}

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import '../models/batch2_models.dart';
import '../models/site_check_models.dart';
import '../utils/text_encoding.dart';
import 'dns_service.dart';
import 'proxy_test_service.dart';

/// Concurrent HTTP/HTTPS reachability checker for popular AI/web services
/// and user-defined URLs. Reports responses faithfully without attempting to
/// solve or bypass CAPTCHAs, anti-bot challenges, or regional restrictions.
class SiteCheckService {
  static const int _maxSnippetBytes = 16 * 1024;

  /// Normalizes user input such as `chatgpt.com` or `https://grok.com` into an
  /// http/https [Uri], or returns `null` if invalid.
  static Uri? normalizeUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) return null;
    final withScheme = trimmed.contains('://') ? trimmed : 'https://$trimmed';
    final uri = Uri.tryParse(withScheme);
    if (uri == null) return null;
    final scheme = uri.scheme.toLowerCase();
    if ((scheme != 'http' && scheme != 'https') || uri.host.isEmpty) return null;
    return uri;
  }

  /// Classifies an HTTP response into a reachability verdict and concise note.
  static (SiteCheckVerdict, String) classifyResponse({
    required int statusCode,
    String? location,
    String? cfMitigated,
    String bodySnippet = '',
  }) {
    if (statusCode <= 0) {
      return (SiteCheckVerdict.unreachable, '未收到有效 HTTP 响应');
    }
    if ((cfMitigated ?? '').toLowerCase() == 'challenge') {
      return (SiteCheckVerdict.restricted, 'HTTP $statusCode · 需人机验证');
    }
    if (statusCode == 451) {
      return (SiteCheckVerdict.restricted, 'HTTP 451 · 地区或法律受限');
    }
    if (statusCode == 403) {
      final lower = bodySnippet.toLowerCase();
      if (lower.contains('unsupported_country') ||
          lower.contains('not available in your country') ||
          lower.contains('not available in your region') ||
          lower.contains('unavailable in your region')) {
        return (SiteCheckVerdict.restricted, 'HTTP 403 · 当前地区暂不支持');
      }
      if (lower.contains('just a moment') || lower.contains('cf-challenge') || lower.contains('turnstile')) {
        return (SiteCheckVerdict.restricted, 'HTTP 403 · 触发人机验证');
      }
      return (SiteCheckVerdict.restricted, 'HTTP 403 · 访问受限 / 风控');
    }
    if (statusCode == 401 || statusCode == 405) {
      return (SiteCheckVerdict.reachable, 'HTTP $statusCode · 接口可达');
    }
    if (statusCode >= 200 && statusCode < 400) {
      final loc = (location ?? '').toLowerCase();
      if (loc.contains('sorry.google.com') || loc.contains('/sorry/') || loc.contains('captcha')) {
        return (SiteCheckVerdict.restricted, 'HTTP $statusCode · 跳转验证页');
      }
      if (loc.contains('unsupported') || loc.contains('not-available') || loc.contains('unavailable')) {
        return (SiteCheckVerdict.restricted, 'HTTP $statusCode · 地区受限');
      }
      if (statusCode == 204) return (SiteCheckVerdict.reachable, 'HTTP 204 · 畅通');
      if (statusCode >= 300) {
        final targetHost = Uri.tryParse(location ?? '')?.host ?? '';
        return (
          SiteCheckVerdict.reachable,
          targetHost.isNotEmpty ? 'HTTP $statusCode → $targetHost' : 'HTTP $statusCode · 可达',
        );
      }
      return (SiteCheckVerdict.reachable, 'HTTP $statusCode · 正常');
    }
    if (statusCode >= 500) {
      return (SiteCheckVerdict.error, 'HTTP $statusCode · 服务端异常');
    }
    return (SiteCheckVerdict.error, 'HTTP $statusCode · 异常响应');
  }

  static String _friendlyError(Object e) {
    if (e is TimeoutException) return '连接超时';
    if (e is HandshakeException || e is TlsException) return 'TLS 握手失败 / 重置';
    if (e is SocketException) {
      final msg = e.message.toLowerCase();
      final os = e.osError?.message.toLowerCase() ?? '';
      final all = '$msg $os';
      if (all.contains('failed host lookup') || all.contains('nodename') || all.contains('no address')) {
        return 'DNS 解析失败';
      }
      if (all.contains('connection refused') || all.contains('refused')) {
        return '连接被拒绝';
      }
      if (all.contains('connection reset') || all.contains('broken pipe')) {
        return '连接被重置 (RST)';
      }
      if (all.contains('network is unreachable') || all.contains('no route')) {
        return '网络不可达';
      }
      if (all.contains('timed out')) return '连接超时';
      return '网络异常：${e.message}';
    }
    final text = e.toString().replaceFirst('Bad state: ', '');
    return text.length > 60 ? '${text.substring(0, 60)}...' : text;
  }

  /// Detects the active OS / environment system proxy (`http` or `socks5`),
  /// or returns `null` when no system proxy is enabled.
  static Future<DnsProxySpec?> detectSystemProxy({
    Future<SystemProxyInfo> Function()? systemProxyLoader,
  }) {
    return DnsService.resolveActiveProxy(
      proxyMode: 'system',
      systemProxyLoader: systemProxyLoader,
    );
  }

  static Future<SiteCheckResult> checkOne(
    SiteCheckTarget target, {
    String proxyMode = 'system', // 'system' | 'direct' | 'http' | 'socks5'
    String proxyHost = '',
    int proxyPort = 7890,
    Duration timeout = const Duration(seconds: 6),
    DnsProxySpec? preResolvedProxy,
    bool hasPreResolvedProxy = false,
    Future<SystemProxyInfo> Function()? systemProxyLoader,
  }) async {
    final now = DateTime.now();
    final uri = normalizeUrl(target.url);
    if (uri == null) {
      return SiteCheckResult(
        targetId: target.id,
        verdict: SiteCheckVerdict.error,
        detail: 'URL 格式无效',
        checkedAt: now,
      );
    }

    final useManualProxy = proxyMode == 'http' || proxyMode == 'socks5';
    final cleanProxy = proxyHost.trim();
    if (useManualProxy && (cleanProxy.isEmpty || proxyPort < 1 || proxyPort > 65535)) {
      return SiteCheckResult(
        targetId: target.id,
        verdict: SiteCheckVerdict.error,
        detail: '代理地址或端口无效',
        checkedAt: now,
      );
    }

    DnsProxySpec? activeProxy;
    if (proxyMode == 'http' || proxyMode == 'socks5') {
      final disp = cleanProxy.contains(':') ? '[$cleanProxy]' : cleanProxy;
      activeProxy = (mode: proxyMode, host: cleanProxy, port: proxyPort, label: '$disp:$proxyPort');
    } else if (proxyMode == 'system') {
      activeProxy = hasPreResolvedProxy
          ? preResolvedProxy
          : await detectSystemProxy(systemProxyLoader: systemProxyLoader);
    } else {
      activeProxy = null; // 'direct': intentionally bypass OS & env proxies
    }

    try {
      if (activeProxy != null && activeProxy.mode == 'socks5') {
        final res = await ProxyTestService.probeSocks5(
          proxyHost: activeProxy.host,
          proxyPort: activeProxy.port,
          uri: uri,
          timeout: timeout,
          maxBytes: _maxSnippetBytes,
        );
        final (verdict, detail) = classifyResponse(
          statusCode: res.statusCode,
          location: res.headers['location'],
          cfMitigated: res.headers['cf-mitigated'],
          bodySnippet: res.body,
        );
        return SiteCheckResult(
          targetId: target.id,
          verdict: verdict,
          statusCode: res.statusCode > 0 ? res.statusCode : null,
          latencyMs: res.elapsedMs,
          detail: detail,
          checkedAt: DateTime.now(),
        );
      }

      final client = HttpClient()..connectionTimeout = timeout;
      if (activeProxy != null && activeProxy.mode == 'http') {
        final h = activeProxy.host;
        final fmtHost = h.contains(':') && !h.startsWith('[') ? '[$h]' : h;
        client.findProxy = (_) => 'PROXY $fmtHost:${activeProxy!.port}';
      } else {
        client.findProxy = (_) => 'DIRECT';
      }

      try {
        final sw = Stopwatch()..start();
        final req = await client.getUrl(uri).timeout(timeout);
        req.followRedirects = false;
        req.headers.set(HttpHeaders.userAgentHeader, 'NetPulse/2.0');
        req.headers.set(HttpHeaders.acceptHeader, 'text/html,application/json,*/*;q=0.8');
        final res = await req.close().timeout(timeout);
        sw.stop();

        String snippet = '';
        if (res.statusCode == 403 || res.statusCode == 451) {
          final bytes = <int>[];
          try {
            await for (final chunk in res.timeout(const Duration(seconds: 2))) {
              final remaining = _maxSnippetBytes - bytes.length;
              if (remaining <= 0) break;
              bytes.addAll(chunk.length <= remaining ? chunk : chunk.sublist(0, remaining));
              if (bytes.length >= _maxSnippetBytes) break;
            }
          } catch (_) {}
          snippet = TextEncodingUtils.decodeHttpBody(
            bytes,
            contentType: res.headers.value(HttpHeaders.contentTypeHeader),
          );
        }

        final (verdict, detail) = classifyResponse(
          statusCode: res.statusCode,
          location: res.headers.value(HttpHeaders.locationHeader),
          cfMitigated: res.headers.value('cf-mitigated'),
          bodySnippet: snippet,
        );
        return SiteCheckResult(
          targetId: target.id,
          verdict: verdict,
          statusCode: res.statusCode,
          latencyMs: sw.elapsedMilliseconds,
          detail: detail,
          checkedAt: DateTime.now(),
        );
      } finally {
        client.close(force: true);
      }
    } catch (e) {
      return SiteCheckResult(
        targetId: target.id,
        verdict: SiteCheckVerdict.unreachable,
        detail: _friendlyError(e),
        checkedAt: DateTime.now(),
      );
    }
  }

  /// Runs connectivity checks concurrently and emits each result as soon as it finishes.
  static Stream<SiteCheckResult> checkAll(
    List<SiteCheckTarget> targets, {
    String proxyMode = 'system',
    String proxyHost = '',
    int proxyPort = 7890,
    Duration timeout = const Duration(seconds: 6),
    int concurrency = 6,
    bool Function()? isCancelled,
    Future<SystemProxyInfo> Function()? systemProxyLoader,
  }) {
    final controller = StreamController<SiteCheckResult>();
    if (targets.isEmpty) {
      controller.close();
      return controller.stream;
    }

    var cursor = 0;
    final workerCount = math.min(concurrency.clamp(1, 12), targets.length);

    () async {
      DnsProxySpec? resolvedSysProxy;
      var hasPreResolved = false;
      if (proxyMode == 'system') {
        resolvedSysProxy = await detectSystemProxy(systemProxyLoader: systemProxyLoader);
        hasPreResolved = true;
      }

      Future<void> worker() async {
        while (true) {
          if (isCancelled?.call() == true || controller.isClosed) return;
          final idx = cursor++;
          if (idx >= targets.length) return;
          final res = await checkOne(
            targets[idx],
            proxyMode: proxyMode,
            proxyHost: proxyHost,
            proxyPort: proxyPort,
            timeout: timeout,
            preResolvedProxy: resolvedSysProxy,
            hasPreResolvedProxy: hasPreResolved,
            systemProxyLoader: systemProxyLoader,
          );
          if (isCancelled?.call() == true || controller.isClosed) return;
          controller.add(res);
        }
      }

      await Future.wait(List.generate(workerCount, (_) => worker()));
      if (!controller.isClosed) controller.close();
    }();

    return controller.stream;
  }
}

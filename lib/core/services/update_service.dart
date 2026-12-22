import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb, immutable, visibleForTesting;
import 'package:flutter/services.dart';

import '../models/batch2_models.dart';
import '../utils/app_info.dart';
import '../utils/platform_info.dart';
import 'dns_service.dart';
import 'system_info_service.dart';

/// Strict HTTPS host allowlist for official GitHub Releases metadata and assets.
const Set<String> kAllowedUpdateHosts = {
  'api.github.com',
  'github.com',
  'objects.githubusercontent.com',
  'release-assets.githubusercontent.com',
  'github-releases.githubusercontent.com',
};

@immutable
class UpdateAssetInfo {
  const UpdateAssetInfo({
    required this.name,
    required this.downloadUrl,
    required this.sizeBytes,
    this.sha256Digest,
  });

  final String name;
  final String downloadUrl;
  final int sizeBytes;

  /// Official server-computed SHA-256 hex digest from GitHub Releases API (`digest: "sha256:..."`).
  final String? sha256Digest;
}

@immutable
class UpdateCheckResult {
  const UpdateCheckResult({
    required this.currentVersion,
    this.latestVersion,
    this.tagName,
    this.releaseUrl,
    this.releaseNotes = '',
    this.publishedAt,
    this.asset,
    this.checksumsAsset,
    this.hasUpdate = false,
    this.error,
  });

  final String currentVersion;
  final String? latestVersion;
  final String? tagName;
  final String? releaseUrl;
  final String releaseNotes;
  final DateTime? publishedAt;
  final UpdateAssetInfo? asset;
  final UpdateAssetInfo? checksumsAsset;
  final bool hasUpdate;
  final String? error;
}

@immutable
class UpdateDownloadProgress {
  const UpdateDownloadProgress({
    required this.receivedBytes,
    required this.totalBytes,
    this.stage = 'downloading', // checksums | downloading | verifying | attestation
    this.bytesPerSecond = 0,
    this.etaSeconds,
    this.threads = 1,
    this.routeLabel = '',
  });

  final int receivedBytes;
  final int totalBytes;
  final String stage;
  final double bytesPerSecond;
  final int? etaSeconds;
  final int threads;
  final String routeLabel;

  double? get fraction => totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : null;
}

enum AttestationStatus { verified, unavailable, mismatch }

@immutable
class UpdateAttestationResult {
  const UpdateAttestationResult({
    required this.status,
    this.commitSha,
    this.workflowPath,
    this.repository,
    this.message = '',
  });

  final AttestationStatus status;
  final String? commitSha;
  final String? workflowPath;
  final String? repository;
  final String message;

  bool get isVerified => status == AttestationStatus.verified;
  bool get isMismatch => status == AttestationStatus.mismatch;

  String get shortCommit {
    final c = commitSha ?? '';
    return c.length >= 7 ? c.substring(0, 7) : c;
  }
}

@immutable
class VerifiedUpdatePackage {
  const VerifiedUpdatePackage({
    required this.version,
    required this.filePath,
    required this.fileName,
    required this.sha256Hex,
    required this.sizeBytes,
    this.attestation,
  });

  final String version;
  final String filePath;
  final String fileName;
  final String sha256Hex;
  final int sizeBytes;
  final UpdateAttestationResult? attestation;
}

@immutable
class UpdateInstallResult {
  const UpdateInstallResult({
    required this.status, // launched | restarting | opened_folder | permission_required | unsupported | error
    required this.message,
  });

  final String status;
  final String message;

  bool get ok => status == 'launched' || status == 'restarting' || status == 'opened_folder';
}

class UpdateCancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

/// Secure in-app self-updater backed exclusively by official GitHub Releases
/// with mandatory HTTPS host allowlisting, SHA-256 verification against `SHA256SUMS.txt`,
/// ZIP path-traversal validation, and platform-native safe installation (v2.8.0).
class UpdateService {
  static const String latestReleaseApiUrl = 'https://api.github.com/repos/cnxin/netpulse/releases/latest';
  static const String attestationsApiPrefix = 'https://api.github.com/repos/cnxin/netpulse/attestations/sha256:';
  static const String expectedRepositoryUrl = 'https://github.com/cnxin/netpulse';
  static const Set<String> allowedWorkflowPaths = {
    '.github/workflows/ci.yml',
    '.github/workflows/publish-run.yml',
  };
  static const String releasesPageUrl = 'https://github.com/cnxin/netpulse/releases/latest';
  static const MethodChannel _updaterChannel = MethodChannel('com.cnxin.netpulse/updater');
  static const int _maxChecksumsBytes = 128 * 1024;
  static const int _maxAttestationBytes = 512 * 1024;
  static const int _maxAssetBytes = 250 * 1024 * 1024; // 250 MB safety cap
  static const int _maxExtractedBytes = 512 * 1024 * 1024; // 512 MB zip-bomb cap
  static const int defaultParallelThreads = 6;
  static const int defaultMinParallelBytes = 2 * 1024 * 1024; // 2 MB threshold for Range parallelism
  static const int _minChunkBytes = 512 * 1024; // avoid tiny chunks on medium files

  static final RegExp _safeAssetNameRe = RegExp(r'^NetPulse-v[0-9A-Za-z._-]+\.(?:apk|zip|ipa)$');

  /// Validates that [rawUrl] uses `https://` and targets an official GitHub Releases host.
  static bool isAllowedOfficialUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null) return false;
    if (uri.scheme.toLowerCase() != 'https') return false;
    final host = uri.host.toLowerCase();
    return kAllowedUpdateHosts.contains(host);
  }

  /// Validates an optional user-configured HTTPS mirror/accelerator prefix.
  /// Empty string means official GitHub direct (default).
  static bool isValidMirrorPrefix(String rawPrefix) {
    final s = rawPrefix.trim();
    if (s.isEmpty) return true;
    if (RegExp(r'[\s\x00-\x1F\x7F]').hasMatch(s)) return false;
    final probe = s.contains('{url}') ? s.replaceAll('{url}', 'https://github.com/test') : s;
    final uri = Uri.tryParse(probe);
    if (uri == null) return false;
    if (uri.scheme.toLowerCase() != 'https') return false;
    if (uri.host.trim().isEmpty) return false;
    if (uri.userInfo.isNotEmpty) return false;
    return true;
  }

  /// Builds the asset download URL when an optional HTTPS mirror prefix is configured.
  /// Only used for the large binary asset (NEVER for SHA256SUMS.txt or SLSA attestation).
  static String buildMirroredAssetUrl(String officialAssetUrl, String mirrorPrefix) {
    if (!isAllowedOfficialUrl(officialAssetUrl)) {
      throw StateError('拦截到非官方更新资产链接：$officialAssetUrl');
    }
    final prefix = mirrorPrefix.trim();
    if (prefix.isEmpty) return officialAssetUrl;
    if (!isValidMirrorPrefix(prefix)) {
      throw StateError('自定义加速前缀无效（必须为 https:// 地址且不含凭据）');
    }
    if (prefix.contains('{url}')) {
      return prefix.replaceAll('{url}', Uri.encodeComponent(officialAssetUrl));
    }
    final normalizedPrefix = prefix.endsWith('/') ? prefix : '$prefix/';
    return '$normalizedPrefix$officialAssetUrl';
  }

  /// Resolves the effective HTTP proxy directive by reading OS system proxy settings
  /// (Windows Registry `Internet Settings`, macOS `scutil --proxy`, Linux env vars)
  /// instead of relying solely on `HttpClient.findProxyFromEnvironment`.
  static Future<({String proxyDirective, String routeLabel})> resolveEffectiveProxy({
    String proxyMode = 'system',
    String proxyHost = '127.0.0.1',
    int proxyPort = 7890,
    Future<SystemProxyInfo> Function()? systemProxyReader,
    Map<String, String>? envOverride,
  }) async {
    if (proxyMode == 'direct') {
      return (proxyDirective: 'DIRECT', routeLabel: '直连');
    }
    if (proxyMode == 'http' || proxyMode == 'socks5') {
      final h = proxyHost.trim();
      if (h.isNotEmpty && proxyPort >= 1 && proxyPort <= 65535) {
        final fmtHost = h.contains(':') && !h.startsWith('[') ? '[$h]' : h;
        return (
          proxyDirective: 'PROXY $fmtHost:$proxyPort',
          routeLabel: '代理 $fmtHost:$proxyPort',
        );
      }
      return (proxyDirective: 'DIRECT', routeLabel: '直连');
    }

    // `system` mode: query real OS proxy settings first (Windows Registry / macOS scutil).
    try {
      final info = await (systemProxyReader ?? SystemInfoService.readSystemProxy)();
      final parsed = DnsService.parseSystemProxy(info);
      if (parsed != null && parsed.mode == 'http') {
        final fmtHost = parsed.host.contains(':') && !parsed.host.startsWith('[')
            ? '[${parsed.host}]'
            : parsed.host;
        return (
          proxyDirective: 'PROXY $fmtHost:${parsed.port}',
          routeLabel: '系统代理 $fmtHost:${parsed.port}',
        );
      }
    } catch (_) {}

    // Fallback to standard HTTP(S)_PROXY environment variables.
    final env = envOverride ?? Platform.environment;
    final rawEnv = env['HTTPS_PROXY'] ?? env['https_proxy'] ?? env['HTTP_PROXY'] ?? env['http_proxy'];
    if (rawEnv != null && rawEnv.trim().isNotEmpty) {
      final parsed = DnsService.parseProxyAddress(rawEnv, defaultMode: 'http');
      if (parsed != null && parsed.mode == 'http') {
        final fmtHost = parsed.host.contains(':') && !parsed.host.startsWith('[')
            ? '[${parsed.host}]'
            : parsed.host;
        return (
          proxyDirective: 'PROXY $fmtHost:${parsed.port}',
          routeLabel: '环境代理 $fmtHost:${parsed.port}',
        );
      }
    }

    return (proxyDirective: 'DIRECT', routeLabel: '直连');
  }

  /// Compares two semantic versions (`v2.8.0+14`, `2.9.0`, etc.).
  /// Returns negative if [a] < [b], 0 if equal, positive if [a] > [b].
  static int compareSemVer(String a, String b) {
    final pa = _parseSemVer(a);
    final pb = _parseSemVer(b);
    for (var i = 0; i < 3; i++) {
      final diff = pa.$1[i].compareTo(pb.$1[i]);
      if (diff != 0) return diff;
    }
    // Stable release > prerelease
    if (pa.$2.isEmpty && pb.$2.isNotEmpty) return 1;
    if (pa.$2.isNotEmpty && pb.$2.isEmpty) return -1;
    return pa.$2.compareTo(pb.$2);
  }

  static (List<int>, String) _parseSemVer(String raw) {
    var s = raw.trim();
    if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
    final plusIdx = s.indexOf('+');
    if (plusIdx >= 0) s = s.substring(0, plusIdx);
    var pre = '';
    final dashIdx = s.indexOf('-');
    if (dashIdx >= 0) {
      pre = s.substring(dashIdx + 1);
      s = s.substring(0, dashIdx);
    }
    final parts = s.split('.').map((p) => int.tryParse(p) ?? 0).toList();
    while (parts.length < 3) {
      parts.add(0);
    }
    return (parts.take(3).toList(), pre);
  }

  /// Parses a GitHub Releases API asset `digest` field (`"sha256:<64-hex>"`) into lowercase hex.
  @visibleForTesting
  static String? parseApiDigestSha256(Object? raw) {
    final s = raw?.toString().trim() ?? '';
    final m = RegExp(r'^sha256:([0-9a-fA-F]{64})$').firstMatch(s);
    return m?.group(1)?.toLowerCase();
  }

  /// Formats network/DNS/TLS errors during update checks or downloads into actionable Chinese guidance.
  @visibleForTesting
  static String formatDownloadError(
    Object error, {
    bool usingMirror = false,
    String routeLabel = '',
  }) {
    final raw = '$error'.replaceFirst(RegExp(r'^(Bad state|StateError|HttpException):\s*'), '').trim();
    if (raw == '已取消下载') return '已取消下载';

    final lower = raw.toLowerCase();
    final isDnsFail = lower.contains('failed host lookup') ||
        lower.contains('no address associated with hostname') ||
        lower.contains('errno = 7') ||
        lower.contains('errno = 8') ||
        lower.contains('errno = 11001');
    final isGithubCdn = lower.contains('githubusercontent.com') || lower.contains('github.com');

    if (isDnsFail && isGithubCdn) {
      final hostMatch = RegExp(r"'([^']+)'").firstMatch(raw);
      final host = hostMatch?.group(1) ?? 'release-assets.githubusercontent.com';
      if (usingMirror) {
        return '无法解析 GitHub 节点（$host）：当前网络 DNS 拦截了该域名，请检查代理或加速镜像配置后重试。';
      }
      return '无法解析 GitHub 下载节点（$host）：当前移动/运营商网络 DNS 可能拦截了该域名。请开启代理/VPN、展开「下载代理与加速镜像设置」填写 HTTPS 镜像前缀，或点击「在浏览器打开 Release」下载。';
    }
    if (isDnsFail) {
      return '域名 DNS 解析失败（$raw），请检查网络连接、代理主机或加速镜像地址是否正确。';
    }
    if (error is TimeoutException || lower.contains('timeoutexception') || lower.contains('timed out')) {
      return usingMirror
          ? '连接加速镜像超时（${routeLabel.isEmpty ? '当前线路' : routeLabel}），请稍后重试或更换镜像/代理。'
          : '连接 GitHub 下载节点超时：建议开启代理、在「下载代理与加速镜像设置」中配置 HTTPS 加速镜像，或点击「在浏览器打开 Release」。';
    }
    if (error is HandshakeException || lower.contains('handshakeexception') || lower.contains('connection reset')) {
      return usingMirror
          ? 'TLS 握手失败或连接被重置（$raw），请确认加速镜像支持有效 HTTPS 证书且代理正常。'
          : '连接 GitHub 下载节点被重置（$raw）：建议开启代理、配置 HTTPS 加速镜像或在浏览器中下载。';
    }
    return '下载或校验失败：$raw';
  }

  /// Parses `SHA256SUMS.txt` (`<64-hex>  <filename>`) into lowercase filename -> sha256 map.
  static Map<String, String> parseSha256Sums(String raw) {
    final out = <String, String>{};
    final lineRe = RegExp(r'^([0-9a-fA-F]{64})\s+\*?([^\s/\\]+)\s*$');
    for (final line in raw.split(RegExp(r'\r?\n'))) {
      final m = lineRe.firstMatch(line.trim());
      if (m != null) {
        out[m.group(2)!.toLowerCase()] = m.group(1)!.toLowerCase();
      }
    }
    return out;
  }

  /// Selects the official asset matching the current OS platform.
  static UpdateAssetInfo? selectAssetForPlatform(
    List<UpdateAssetInfo> assets, {
    String? platformOverride,
  }) {
    final plat = platformOverride ??
        (PlatformInfo.isAndroid
            ? 'android'
            : PlatformInfo.isWindows
                ? 'windows'
                : PlatformInfo.isMacOS
                    ? 'macos'
                    : PlatformInfo.isIOS
                        ? 'ios'
                        : 'other');
    final suffix = switch (plat) {
      'android' => '-android.apk',
      'windows' => '-windows-x64.zip',
      'macos' => '-macos-arm64.zip',
      'ios' => '-ios-unsigned.ipa',
      _ => '',
    };
    if (suffix.isEmpty) return null;
    for (final a in assets) {
      if (a.name.toLowerCase().endsWith(suffix) && _safeAssetNameRe.hasMatch(a.name)) {
        return a;
      }
    }
    return null;
  }

  /// Parses a GitHub `/releases/latest` JSON payload into an [UpdateCheckResult].
  static UpdateCheckResult parseReleaseJson(
    String rawJson, {
    String currentVersion = kAppVersion,
    String? platformOverride,
  }) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) {
      return UpdateCheckResult(
        currentVersion: currentVersion,
        error: 'GitHub Releases 返回数据格式异常',
      );
    }
    final tag = decoded['tag_name']?.toString().trim() ?? '';
    if (tag.isEmpty) {
      return UpdateCheckResult(
        currentVersion: currentVersion,
        error: '未在 Release 响应中找到版本标签',
      );
    }
    final cleanVer = tag.startsWith('v') || tag.startsWith('V') ? tag.substring(1) : tag;
    final htmlUrl = decoded['html_url']?.toString().trim() ?? releasesPageUrl;
    final body = decoded['body']?.toString().trim() ?? '';
    final publishedAt = DateTime.tryParse(decoded['published_at']?.toString() ?? '');

    final assetsRaw = decoded['assets'];
    final assets = <UpdateAssetInfo>[];
    UpdateAssetInfo? checksums;
    if (assetsRaw is List) {
      for (final item in assetsRaw.whereType<Map<String, dynamic>>()) {
        final name = item['name']?.toString().trim() ?? '';
        final url = item['browser_download_url']?.toString().trim() ?? '';
        final size = (item['size'] as num?)?.toInt() ?? 0;
        if (name.isEmpty || !isAllowedOfficialUrl(url)) continue;
        final info = UpdateAssetInfo(
          name: name,
          downloadUrl: url,
          sizeBytes: size,
          sha256Digest: parseApiDigestSha256(item['digest']),
        );
        if (name.toUpperCase() == 'SHA256SUMS.TXT') {
          checksums = info;
        } else {
          assets.add(info);
        }
      }
    }

    final matched = selectAssetForPlatform(assets, platformOverride: platformOverride);
    final hasUpdate = compareSemVer(currentVersion, cleanVer) < 0;

    return UpdateCheckResult(
      currentVersion: currentVersion,
      latestVersion: cleanVer,
      tagName: tag,
      releaseUrl: isAllowedOfficialUrl(htmlUrl) ? htmlUrl : releasesPageUrl,
      releaseNotes: body,
      publishedAt: publishedAt,
      asset: matched,
      checksumsAsset: checksums,
      hasUpdate: hasUpdate,
    );
  }

  static Future<({HttpClient client, String routeLabel})> _createConfiguredHttpClient({
    String proxyMode = 'system',
    String proxyHost = '127.0.0.1',
    int proxyPort = 7890,
    bool autoUncompress = true,
  }) async {
    final resolved = await resolveEffectiveProxy(
      proxyMode: proxyMode,
      proxyHost: proxyHost,
      proxyPort: proxyPort,
    );
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..idleTimeout = const Duration(seconds: 20)
      ..maxConnectionsPerHost = 8
      ..autoUncompress = autoUncompress
      ..userAgent = kAppUserAgent;
    client.findProxy = (_) => resolved.proxyDirective;
    return (client: client, routeLabel: resolved.routeLabel);
  }

  /// Performs a manual-redirect HTTPS GET while re-checking URL policy on every hop.
  static Future<({HttpClientResponse response, String finalUrl})> _getManualRedirects(
    HttpClient client,
    String initialUrl, {
    Map<String, String> headers = const {},
    int maxRedirects = 6,
    bool requireOfficialHost = true,
    bool requireHttps = true,
  }) async {
    var currentUrl = initialUrl;
    for (var hop = 0; hop <= maxRedirects; hop++) {
      final uri = Uri.tryParse(currentUrl);
      if (uri == null) {
        throw StateError('无效的更新下载链接：$currentUrl');
      }
      if (requireHttps && uri.scheme.toLowerCase() != 'https') {
        throw StateError('拦截到非 HTTPS 更新链接：$currentUrl');
      }
      if (requireOfficialHost && !isAllowedOfficialUrl(currentUrl)) {
        throw StateError('拦截到非官方更新域名：$currentUrl');
      }
      final req = await client.getUrl(uri);
      req.followRedirects = false;
      headers.forEach((k, v) => req.headers.set(k, v));
      final res = await req.close();
      if (res.statusCode == 301 ||
          res.statusCode == 302 ||
          res.statusCode == 303 ||
          res.statusCode == 307 ||
          res.statusCode == 308) {
        final loc = res.headers.value(HttpHeaders.locationHeader);
        await res.drain<void>();
        if (loc == null || loc.trim().isEmpty) {
          throw StateError('更新服务器返回空重定向地址');
        }
        currentUrl = uri.resolve(loc.trim()).toString();
        continue;
      }
      return (response: res, finalUrl: currentUrl);
    }
    throw StateError('更新下载重定向次数过多');
  }

  /// Performs a manual-redirect HTTPS GET while re-checking [isAllowedOfficialUrl] on every hop.
  static Future<HttpClientResponse> _getAllowlisted(
    HttpClient client,
    String initialUrl, {
    Map<String, String> headers = const {},
    int maxRedirects = 5,
  }) async {
    final res = await _getManualRedirects(
      client,
      initialUrl,
      headers: headers,
      maxRedirects: maxRedirects,
      requireOfficialHost: true,
      requireHttps: true,
    );
    return res.response;
  }

  /// Safely decodes an HTTP text/JSON payload whether the underlying [HttpClient]
  /// already transparently decompressed it (`autoUncompress = true`, where Dart
  /// retains the `Content-Encoding: gzip` response header even though the body
  /// stream is already plain UTF-8!) or left it compressed (`autoUncompress = false`).
  /// Enforces [maxOutputBytes] on decompressed output to guard against gzip bombs.
  @visibleForTesting
  static String decodeHttpTextBytes(
    List<int> raw, {
    String? contentEncoding,
    required int maxOutputBytes,
  }) {
    if (raw.isEmpty) return '';
    final ce = (contentEncoding ?? '').trim().toLowerCase();
    // Only run gzip.decoder when payload bytes actually start with RFC 1952 magic
    // `0x1F 0x8B` — never double-decompress plain JSON just because the header
    // still says `Content-Encoding: gzip` after HttpClient autoUncompress.
    final isGzipMagic = raw.length >= 2 && raw[0] == 0x1F && raw[1] == 0x8B;
    // Only run zlib.decoder when Content-Encoding indicates deflate AND payload
    // starts with a valid RFC 1950 zlib header (CM=8, (CMF*256+FLG) % 31 == 0).
    final isZlibMagic = !isGzipMagic &&
        ce.contains('deflate') &&
        raw.length >= 2 &&
        (raw[0] & 0x0F) == 0x08 &&
        ((raw[0] << 8) | raw[1]) % 31 == 0;

    List<int> plain = raw;
    if (isGzipMagic || isZlibMagic) {
      final sink = _BoundedBytesSink(maxOutputBytes);
      final conv = (isGzipMagic ? gzip.decoder : zlib.decoder).startChunkedConversion(sink);
      conv.add(raw);
      conv.close();
      plain = sink.takeBytes();
    } else if (raw.length > maxOutputBytes) {
      throw const FormatException('HTTP 响应体积超过安全上限');
    }
    return utf8.decode(plain, allowMalformed: true);
  }

  /// Parses total byte size from an HTTP `Content-Range: bytes 0-0/12345` header.
  static int? parseContentRangeTotal(String? header) {
    if (header == null) return null;
    final m = RegExp(r'bytes\s+\d+-\d+/(\d+)', caseSensitive: false).firstMatch(header.trim());
    if (m == null) return null;
    return int.tryParse(m.group(1)!);
  }

  /// Downloads a binary asset to [targetFile] using multi-connection HTTP Range parallelism
  /// (when supported by the server and size >= [minParallelBytes]), falling back seamlessly
  /// to single-stream download, and returns `(sha256Hex, totalBytes, usedThreads)`.
  @visibleForTesting
  static Future<({String sha256Hex, int totalBytes, int usedThreads})> downloadBinaryToFile({
    required HttpClient client,
    required String url,
    required File targetFile,
    int expectedSizeHint = 0,
    bool requireOfficialHost = true,
    bool requireHttps = true,
    int maxThreads = defaultParallelThreads,
    int minParallelBytes = defaultMinParallelBytes,
    int minChunkBytes = _minChunkBytes,
    String routeLabel = '',
    void Function(UpdateDownloadProgress progress)? onProgress,
    UpdateCancelToken? cancelToken,
  }) async {
    final sw = Stopwatch()..start();
    final speedSamples = <(int ms, int bytes)>[];
    var lastEmitMs = -1000;

    void emitThrottled({
      required int received,
      required int total,
      required int threads,
      bool force = false,
      String stage = 'downloading',
    }) {
      final nowMs = sw.elapsedMilliseconds;
      if (!force && nowMs - lastEmitMs < 120) return;
      lastEmitMs = nowMs;
      speedSamples.add((nowMs, received));
      while (speedSamples.length > 2 && nowMs - speedSamples.first.$1 > 1500) {
        speedSamples.removeAt(0);
      }
      double bps = 0;
      if (speedSamples.length >= 2) {
        final dtMs = speedSamples.last.$1 - speedSamples.first.$1;
        final db = speedSamples.last.$2 - speedSamples.first.$2;
        if (dtMs > 0 && db > 0) {
          bps = db * 1000.0 / dtMs;
        }
      } else if (nowMs > 0 && received > 0) {
        bps = received * 1000.0 / nowMs;
      }
      int? eta;
      if (bps > 100 && total > received) {
        eta = ((total - received) / bps).ceil();
      }
      onProgress?.call(UpdateDownloadProgress(
        receivedBytes: received,
        totalBytes: total,
        stage: stage,
        bytesPerSecond: bps,
        etaSeconds: eta,
        threads: threads,
        routeLabel: routeLabel,
      ));
    }

    // Probe Range support & resolve final signed CDN URL in a single round-trip.
    // Using GET with `Range: bytes=0-0` avoids HEAD 403 errors on signed S3/Azure/GitHub URLs.
    final probe = await _getManualRedirects(
      client,
      url,
      headers: const {'Range': 'bytes=0-0', 'Accept-Encoding': 'identity'},
      requireOfficialHost: requireOfficialHost,
      requireHttps: requireHttps,
    ).timeout(const Duration(seconds: 30));
    final probeRes = probe.response;
    final finalUrl = probe.finalUrl;

    // Case A: Server returned 206 Partial Content -> check if large enough for parallel Range download.
    if (probeRes.statusCode == 206) {
      final total = parseContentRangeTotal(probeRes.headers.value(HttpHeaders.contentRangeHeader)) ??
          expectedSizeHint;
      await probeRes.drain<void>();

      if (total > _maxAssetBytes) {
        throw StateError('安装包响应体积超过安全上限（250 MB）');
      }

      if (total >= minParallelBytes && maxThreads > 1) {
        final effectiveChunkMin = math.max(1024, minChunkBytes);
        final threads = math.min(maxThreads, math.max(2, (total / effectiveChunkMin).ceil()));
        final baseChunk = total ~/ threads;
        final partFiles = <File>[];
        final partReceived = List<int>.filled(threads, 0);

        int sumReceived() {
          var s = 0;
          for (final v in partReceived) {
            s += v;
          }
          return s;
        }

        Future<void> downloadRangePart(int idx, int start, int end, File partFile) async {
          final expectedLen = end - start + 1;
          Object? lastErr;
          for (var attempt = 0; attempt < 3; attempt++) {
            if (cancelToken?.isCancelled ?? false) {
              throw StateError('已取消下载');
            }
            partReceived[idx] = 0;
            IOSink? sink;
            try {
              if (await partFile.exists()) await partFile.delete();
              final partResPair = await _getManualRedirects(
                client,
                finalUrl,
                headers: {'Range': 'bytes=$start-$end', 'Accept-Encoding': 'identity'},
                requireOfficialHost: requireOfficialHost,
                requireHttps: requireHttps,
              ).timeout(const Duration(seconds: 30));
              final partRes = partResPair.response;
              if (partRes.statusCode != 206) {
                await partRes.drain<void>();
                throw HttpException('分片 #$idx 未返回 206（HTTP ${partRes.statusCode}）');
              }
              sink = partFile.openWrite();
              var got = 0;
              await for (final chunk in partRes) {
                if (cancelToken?.isCancelled ?? false) {
                  throw StateError('已取消下载');
                }
                got += chunk.length;
                if (got > expectedLen) {
                  throw StateError('分片 #$idx 返回字节数越界');
                }
                sink.add(chunk);
                partReceived[idx] = got;
                emitThrottled(received: sumReceived(), total: total, threads: threads);
              }
              await sink.flush();
              await sink.close();
              sink = null;
              if (got != expectedLen) {
                throw HttpException('分片 #$idx 不完整（$got / $expectedLen B）');
              }
              return;
            } catch (e) {
              try {
                await sink?.close();
              } catch (_) {}
              lastErr = e;
              if (cancelToken?.isCancelled ?? false) rethrow;
              if (attempt < 2) {
                await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
              }
            }
          }
          throw lastErr ?? StateError('分片 #$idx 下载失败');
        }

        try {
          final tasks = <Future<void>>[];
          for (var i = 0; i < threads; i++) {
            final start = i * baseChunk;
            final end = (i == threads - 1) ? total - 1 : (start + baseChunk - 1);
            final pf = File('${targetFile.path}.part$i');
            partFiles.add(pf);
            tasks.add(downloadRangePart(i, start, end, pf));
          }
          emitThrottled(received: 0, total: total, threads: threads, force: true);
          await Future.wait(tasks, eagerError: true);
          emitThrottled(received: total, total: total, threads: threads, force: true);

          // Sequentially assemble parts into targetFile while streaming into SHA-256 (low memory).
          emitThrottled(received: total, total: total, threads: threads, force: true, stage: 'verifying');
          Digest? digest;
          final digestSink = _SingleDigestSink((d) => digest = d);
          final hashInput = sha256.startChunkedConversion(digestSink);
          final outSink = targetFile.openWrite();
          var written = 0;
          try {
            for (final pf in partFiles) {
              await for (final chunk in pf.openRead()) {
                outSink.add(chunk);
                hashInput.add(chunk);
                written += chunk.length;
              }
            }
            await outSink.flush();
            await outSink.close();
            hashInput.close();
          } catch (_) {
            await outSink.close();
            rethrow;
          }
          if (written != total) {
            throw StateError('合并后安装包体积异常（$written / $total B）');
          }
          return (
            sha256Hex: digest?.toString().toLowerCase() ?? '',
            totalBytes: written,
            usedThreads: threads,
          );
        } finally {
          for (final pf in partFiles) {
            try {
              if (await pf.exists()) await pf.delete();
            } catch (_) {}
          }
        }
      }

      // Small file (< minParallelBytes): fetch cleanly in 1 stream from finalUrl.
      final singlePair = await _getManualRedirects(
        client,
        finalUrl,
        headers: const {'Accept-Encoding': 'identity'},
        requireOfficialHost: requireOfficialHost,
        requireHttps: requireHttps,
      ).timeout(const Duration(seconds: 30));
      final singleRes = singlePair.response;
      if (singleRes.statusCode != 200) {
        await singleRes.drain<void>();
        throw HttpException('下载安装包失败（HTTP ${singleRes.statusCode}）');
      }
      return _streamResponseToFile(
        res: singleRes,
        targetFile: targetFile,
        expectedTotal: singleRes.contentLength > 0 ? singleRes.contentLength : total,
        emit: ({required received, required total, force = false}) =>
            emitThrottled(received: received, total: total, threads: 1, force: force),
        cancelToken: cancelToken,
      );
    }

    // Case B: Server ignored Range and returned 200 OK -> stream this exact response (zero wasted bytes!).
    if (probeRes.statusCode == 200) {
      final total = probeRes.contentLength > 0 ? probeRes.contentLength : expectedSizeHint;
      if (total > _maxAssetBytes) {
        await probeRes.drain<void>();
        throw StateError('安装包响应体积超过安全上限（250 MB）');
      }
      return _streamResponseToFile(
        res: probeRes,
        targetFile: targetFile,
        expectedTotal: total,
        emit: ({required received, required total, force = false}) =>
            emitThrottled(received: received, total: total, threads: 1, force: force),
        cancelToken: cancelToken,
      );
    }

    await probeRes.drain<void>();
    throw HttpException('下载安装包失败（HTTP ${probeRes.statusCode}）');
  }

  static Future<({String sha256Hex, int totalBytes, int usedThreads})> _streamResponseToFile({
    required HttpClientResponse res,
    required File targetFile,
    required int expectedTotal,
    required void Function({required int received, required int total, bool force}) emit,
    UpdateCancelToken? cancelToken,
  }) async {
    Digest? digest;
    final digestSink = _SingleDigestSink((d) => digest = d);
    final hashInput = sha256.startChunkedConversion(digestSink);
    final sink = targetFile.openWrite();
    var received = 0;

    try {
      emit(received: 0, total: expectedTotal, force: true);
      await for (final chunk in res) {
        if (cancelToken?.isCancelled ?? false) {
          throw StateError('已取消下载');
        }
        received += chunk.length;
        if (received > _maxAssetBytes) {
          throw StateError('下载体积超过 250 MB 上限，已中止');
        }
        sink.add(chunk);
        hashInput.add(chunk);
        emit(received: received, total: expectedTotal);
      }
      await sink.flush();
      await sink.close();
      hashInput.close();
      emit(received: received, total: expectedTotal > 0 ? expectedTotal : received, force: true);
      return (
        sha256Hex: digest?.toString().toLowerCase() ?? '',
        totalBytes: received,
        usedThreads: 1,
      );
    } catch (_) {
      await sink.close();
      if (await targetFile.exists()) await targetFile.delete();
      rethrow;
    }
  }

  /// Checks GitHub Releases for the latest stable version.
  static Future<UpdateCheckResult> checkLatest({
    String currentVersion = kAppVersion,
    String proxyMode = 'system',
    String proxyHost = '127.0.0.1',
    int proxyPort = 7890,
    String apiUrl = latestReleaseApiUrl,
  }) async {
    if (kIsWeb) {
      return UpdateCheckResult(
        currentVersion: currentVersion,
        error: '网页版刷新页面即可获取最新版本',
      );
    }
    final built = await _createConfiguredHttpClient(
      proxyMode: proxyMode,
      proxyHost: proxyHost,
      proxyPort: proxyPort,
    );
    final client = built.client;
    try {
      final res = await _getAllowlisted(
        client,
        apiUrl,
        headers: const {
          'Accept': 'application/vnd.github+json',
          'X-GitHub-Api-Version': '2022-11-28',
        },
      ).timeout(const Duration(seconds: 20));
      final bodyBuilder = BytesBuilder(copy: false);
      await for (final chunk in res) {
        if (bodyBuilder.length + chunk.length > _maxAttestationBytes) {
          break;
        }
        bodyBuilder.add(chunk);
      }
      final body = decodeHttpTextBytes(
        bodyBuilder.toBytes(),
        contentEncoding: res.headers.value(HttpHeaders.contentEncodingHeader),
        maxOutputBytes: _maxAttestationBytes,
      );
      if (res.statusCode == 403 || res.statusCode == 429) {
        return UpdateCheckResult(
          currentVersion: currentVersion,
          releaseUrl: releasesPageUrl,
          error: 'GitHub API 触发频率限制（HTTP ${res.statusCode}），请稍后重试或配置代理',
        );
      }
      if (res.statusCode != 200) {
        return UpdateCheckResult(
          currentVersion: currentVersion,
          releaseUrl: releasesPageUrl,
          error: '检查更新失败（HTTP ${res.statusCode}）',
        );
      }
      return parseReleaseJson(body, currentVersion: currentVersion);
    } catch (e) {
      return UpdateCheckResult(
        currentVersion: currentVersion,
        releaseUrl: releasesPageUrl,
        error: '无法连接 GitHub 检查更新：$e',
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Resolves the platform-safe staging directory for downloaded updates.
  /// On Windows, uses `%LOCALAPPDATA%\NetPulse\updates` (matching modern Windows updaters
  /// like VS Code / Arke to avoid AV false positives when executing binaries from `%TEMP%`).
  static Future<Directory> resolveUpdateCacheDir() async {
    if (PlatformInfo.isAndroid) {
      try {
        final nativeDir = await _updaterChannel.invokeMethod<String>('getUpdateCacheDir');
        if (nativeDir != null && nativeDir.trim().isNotEmpty) {
          final d = Directory(nativeDir.trim());
          await d.create(recursive: true);
          return d;
        }
      } catch (_) {}
    }
    if (PlatformInfo.isWindows) {
      final localAppData = (Platform.environment['LOCALAPPDATA'] ?? '').trim();
      if (localAppData.isNotEmpty) {
        final clean = localAppData.replaceAll(RegExp(r'[\\/]+$'), '');
        final d = Directory('$clean\\NetPulse\\updates');
        try {
          await d.create(recursive: true);
          return d;
        } catch (_) {}
      }
    }
    final d = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}netpulse_updates');
    await d.create(recursive: true);
    return d;
  }

  /// Extracts version from a standard NetPulse release asset filename (e.g. `NetPulse-v2.11.3-android.apk`).
  @visibleForTesting
  static String? extractAssetVersion(String fileName) {
    final m = RegExp(
      r'^NetPulse-v([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z._-]+)?)-(?:android\.apk|windows-x64\.zip|macos-arm64\.zip|ios-unsigned\.ipa)$',
      caseSensitive: false,
    ).firstMatch(fileName.trim());
    return m?.group(1);
  }

  /// Automatically cleans up stale update staging folders, abandoned `.part*` chunks,
  /// already-installed version packages (`<= currentVersion`, e.g. Android APKs after upgrade),
  /// and expired installers older than 7 days.
  ///
  /// Preserves a recently downloaded newer-version package (< 7 days old) after a failed
  /// install so the user can retry or manually apply it without re-downloading.
  static Future<int> cleanupStaleUpdateArtifacts({
    Directory? cacheDirOverride,
    String? currentVersionOverride,
    DateTime? nowOverride,
  }) async {
    if (kIsWeb) return 0;
    if (cacheDirOverride == null && Platform.environment.containsKey('FLUTTER_TEST')) {
      return 0;
    }
    final curVer = currentVersionOverride ?? kAppVersion;
    final now = nowOverride ?? DateTime.now();
    var removed = 0;

    Future<void> sweepDir(Directory dir, {required bool removeAllLegacy}) async {
      if (!await dir.exists()) return;
      await for (final entity in dir.list(followLinks: false)) {
        try {
          final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? '';
          if (name.isEmpty) continue;
          final stat = await entity.stat();
          final age = now.difference(stat.modified);

          if (entity is Directory && name.startsWith('stage_')) {
            if (removeAllLegacy || age > const Duration(minutes: 10)) {
              await entity.delete(recursive: true);
              removed++;
            }
            continue;
          }

          if (entity is File) {
            if (name.contains('.part')) {
              if (removeAllLegacy || age > const Duration(minutes: 10)) {
                await entity.delete();
                removed++;
              }
              continue;
            }
            final assetVer = extractAssetVersion(name);
            if (assetVer != null) {
              final alreadyInstalledOrOlder = compareSemVer(assetVer, curVer) <= 0;
              final expired = age > const Duration(days: 7);
              if (alreadyInstalledOrOlder || expired) {
                await entity.delete();
                removed++;
              }
            }
          }
        } catch (_) {}
      }
    }

    try {
      final primary = cacheDirOverride ?? await resolveUpdateCacheDir();
      await sweepDir(primary, removeAllLegacy: false);

      // Also clean up legacy Windows `%TEMP%\netpulse_updates` directory from <= v2.11.2.
      if (cacheDirOverride == null && PlatformInfo.isWindows) {
        final legacy = Directory('${Directory.systemTemp.path}\\netpulse_updates');
        if (legacy.path.toLowerCase() != primary.path.toLowerCase() && await legacy.exists()) {
          await sweepDir(legacy, removeAllLegacy: true);
        }
      }
    } catch (_) {}
    return removed;
  }

  /// Downloads [release]'s platform asset and verifies its SHA-256 against `SHA256SUMS.txt`.
  /// Deletes any partial or mismatched file immediately.
  static Future<({VerifiedUpdatePackage? package, String? error})> downloadAndVerify(
    UpdateCheckResult release, {
    String proxyMode = 'system',
    String proxyHost = '127.0.0.1',
    int proxyPort = 7890,
    String mirrorPrefix = '',
    void Function(UpdateDownloadProgress progress)? onProgress,
    UpdateCancelToken? cancelToken,
  }) async {
    final asset = release.asset;
    final checksumsAsset = release.checksumsAsset;
    if (asset == null) {
      return (package: null, error: '当前平台未匹配到可下载的安装包');
    }
    if (!_safeAssetNameRe.hasMatch(asset.name)) {
      return (package: null, error: '安装包文件名不符合安全格式规范：${asset.name}');
    }
    final apiSha = asset.sha256Digest?.trim().toLowerCase();
    final hasApiSha = apiSha != null && RegExp(r'^[0-9a-f]{64}$').hasMatch(apiSha);
    if (checksumsAsset == null && !hasApiSha) {
      return (package: null, error: '该 Release 缺少 SHA256SUMS.txt 校验文件，为保障安全已拒绝自动下载');
    }
    if (asset.sizeBytes > _maxAssetBytes) {
      return (package: null, error: '安装包体积超过安全上限（250 MB）');
    }

    final cleanMirror = mirrorPrefix.trim();
    if (!isValidMirrorPrefix(cleanMirror)) {
      return (package: null, error: '自定义下载加速前缀无效（必须为 https:// 地址且不含凭据）');
    }
    final usingMirror = cleanMirror.isNotEmpty;
    final assetDownloadUrl = usingMirror
        ? buildMirroredAssetUrl(asset.downloadUrl, cleanMirror)
        : asset.downloadUrl;

    // Separate clients: `metaClient` keeps autoUncompress=true for official JSON/checksums
    // metadata, while `binaryClient` uses autoUncompress=false + Accept-Encoding: identity for
    // exact HTTP Range byte offsets and SHA-256 verification (v2.9.4 fix).
    final metaBuilt = await _createConfiguredHttpClient(
      proxyMode: proxyMode,
      proxyHost: proxyHost,
      proxyPort: proxyPort,
      autoUncompress: true,
    );
    final binaryBuilt = await _createConfiguredHttpClient(
      proxyMode: proxyMode,
      proxyHost: proxyHost,
      proxyPort: proxyPort,
      autoUncompress: false,
    );
    final metaClient = metaBuilt.client;
    final binaryClient = binaryBuilt.client;
    final routeLabel = usingMirror ? '加速镜像 · ${metaBuilt.routeLabel}' : metaBuilt.routeLabel;
    File? targetFile;
    try {
      // 1. Resolve official expected SHA-256 (NEVER mirrored).
      // Prefer GitHub Releases API server-computed `digest` when using a mirror (so users on
      // networks where `release-assets.githubusercontent.com` is DNS-blocked can still download
      // via mirror with full official SHA-256 + SLSA verification), and cross-check against
      // `SHA256SUMS.txt` whenever directly reachable.
      onProgress?.call(UpdateDownloadProgress(
        receivedBytes: 0,
        totalBytes: 0,
        stage: 'checksums',
        routeLabel: metaBuilt.routeLabel,
      ));
      String? expectedSha;
      if (checksumsAsset != null && (!usingMirror || !hasApiSha)) {
        try {
          final sumRes = await _getAllowlisted(metaClient, checksumsAsset.downloadUrl)
              .timeout(Duration(seconds: hasApiSha ? 8 : 20));
          if (sumRes.statusCode == 200) {
            final sumBuilder = BytesBuilder(copy: false);
            await for (final chunk in sumRes) {
              if (cancelToken?.isCancelled ?? false) {
                return (package: null, error: '已取消下载');
              }
              if (sumBuilder.length + chunk.length > _maxChecksumsBytes) {
                return (package: null, error: 'SHA256SUMS.txt 体积异常，已中止');
              }
              sumBuilder.add(chunk);
            }
            final sumText = decodeHttpTextBytes(
              sumBuilder.toBytes(),
              contentEncoding: sumRes.headers.value(HttpHeaders.contentEncodingHeader),
              maxOutputBytes: _maxChecksumsBytes,
            );
            final sums = parseSha256Sums(sumText);
            final sumSha = sums[asset.name.toLowerCase()];
            if (sumSha != null) {
              if (hasApiSha && sumSha != apiSha) {
                return (
                  package: null,
                  error: '官方 GitHub API 摘要与 SHA256SUMS.txt 不一致，已拒绝下载！',
                );
              }
              expectedSha = sumSha;
            } else if (!hasApiSha) {
              return (package: null, error: 'SHA256SUMS.txt 中未包含 ${asset.name} 的校验值，已拒绝下载');
            }
          } else if (!hasApiSha) {
            return (package: null, error: '下载 SHA256SUMS.txt 失败（HTTP ${sumRes.statusCode}）');
          }
        } catch (_) {
          if (cancelToken?.isCancelled ?? false) {
            return (package: null, error: '已取消下载');
          }
          if (!hasApiSha) rethrow;
          // Official api.github.com SHA-256 digest is already verified; fall back cleanly.
        }
      }
      expectedSha ??= hasApiSha ? apiSha : null;
      if (expectedSha == null) {
        return (package: null, error: '未能获取官方 SHA-256 校验值，已拒绝下载');
      }

      // 2. Download asset using up to 6 parallel HTTP Range streams (auto-fallback to single stream).
      final cacheDir = await resolveUpdateCacheDir();
      targetFile = File('${cacheDir.path}${Platform.pathSeparator}${asset.name}');
      if (await targetFile.exists()) {
        await targetFile.delete();
      }

      final dl = await downloadBinaryToFile(
        client: binaryClient,
        url: assetDownloadUrl,
        targetFile: targetFile,
        expectedSizeHint: asset.sizeBytes,
        requireOfficialHost: !usingMirror,
        requireHttps: true,
        routeLabel: routeLabel,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
      final received = dl.totalBytes;
      final actualSha = dl.sha256Hex;

      // 3. Enforce strict SHA-256 integrity match against official SHA256SUMS.txt
      onProgress?.call(UpdateDownloadProgress(
        receivedBytes: received,
        totalBytes: received,
        stage: 'verifying',
        threads: dl.usedThreads,
        routeLabel: routeLabel,
      ));
      if (actualSha != expectedSha) {
        if (await targetFile.exists()) await targetFile.delete();
        return (
          package: null,
          error: 'SHA-256 校验失败，已自动删除安装包！（期望 ${expectedSha.substring(0, 12)}…，实际 ${actualSha.isEmpty ? '空' : '${actualSha.substring(0, 12)}…'}）',
        );
      }

      // 4. For desktop ZIP archives, validate zero Zip-Slip paths before returning
      if (asset.name.toLowerCase().endsWith('.zip')) {
        final zipErr = await validateZipArchiveSafety(targetFile);
        if (zipErr != null) {
          if (await targetFile.exists()) await targetFile.delete();
          return (package: null, error: zipErr);
        }
      }

      // 5. Verify official GitHub SLSA Build Provenance Attestation (v2.8.1 P2-6).
      // Always fetched from official api.github.com via `metaClient` (autoUncompress=true).
      onProgress?.call(UpdateDownloadProgress(
        receivedBytes: received,
        totalBytes: received,
        stage: 'attestation',
        threads: dl.usedThreads,
        routeLabel: metaBuilt.routeLabel,
      ));
      final attestation = await fetchAndVerifyAttestation(
        sha256Hex: actualSha,
        assetName: asset.name,
        client: metaClient,
      );
      if (attestation.isMismatch) {
        if (await targetFile.exists()) await targetFile.delete();
        return (package: null, error: attestation.message);
      }

      return (
        package: VerifiedUpdatePackage(
          version: release.latestVersion ?? '',
          filePath: targetFile.path,
          fileName: asset.name,
          sha256Hex: actualSha,
          sizeBytes: received,
          attestation: attestation,
        ),
        error: null,
      );
    } catch (e) {
      if (targetFile != null && await targetFile.exists()) {
        try {
          await targetFile.delete();
        } catch (_) {}
      }
      return (
        package: null,
        error: formatDownloadError(e, usingMirror: usingMirror, routeLabel: routeLabel),
      );
    } finally {
      metaClient.close(force: true);
      binaryClient.close(force: true);
    }
  }

  /// Inspects a ZIP archive's Central Directory in pure Dart to reject any entry
  /// containing `..`, leading `/` or `\`, drive letters, or NUL bytes (Zip-Slip guard).
  static Future<String?> validateZipArchiveSafety(File zipFile) async {
    final bytes = await zipFile.readAsBytes();
    return validateZipBytesSafety(bytes);
  }

  /// Pure-Dart Zip-Slip validator over raw ZIP bytes. Returns `null` when safe.
  static String? validateZipBytesSafety(Uint8List bytes) {
    if (bytes.length < 22) return '压缩包结构不完整';
    // Find End of Central Directory record (PK\x05\x06) searching from end (max 64KB comment)
    final minStart = (bytes.length - 65557).clamp(0, bytes.length - 22);
    var eocdOffset = -1;
    for (var i = bytes.length - 22; i >= minStart; i--) {
      if (bytes[i] == 0x50 &&
          bytes[i + 1] == 0x4B &&
          bytes[i + 2] == 0x05 &&
          bytes[i + 3] == 0x06) {
        eocdOffset = i;
        break;
      }
    }
    if (eocdOffset < 0) return '无效的 ZIP 压缩包（未找到中央目录）';

    final bd = ByteData.sublistView(bytes);
    final totalEntries = bd.getUint16(eocdOffset + 10, Endian.little);
    final cdOffset = bd.getUint32(eocdOffset + 16, Endian.little);
    if (cdOffset >= bytes.length) return '压缩包中央目录偏移越界';

    var cursor = cdOffset;
    for (var i = 0; i < totalEntries; i++) {
      if (cursor + 46 > bytes.length) return '压缩包中央目录截断';
      if (bytes[cursor] != 0x50 ||
          bytes[cursor + 1] != 0x4B ||
          bytes[cursor + 2] != 0x01 ||
          bytes[cursor + 3] != 0x02) {
        return '压缩包中央目录签名异常';
      }
      final nameLen = bd.getUint16(cursor + 28, Endian.little);
      final extraLen = bd.getUint16(cursor + 30, Endian.little);
      final commentLen = bd.getUint16(cursor + 32, Endian.little);
      final nameStart = cursor + 46;
      final nameEnd = nameStart + nameLen;
      if (nameEnd > bytes.length) return '压缩包文件名越界';

      final entryName = utf8.decode(bytes.sublist(nameStart, nameEnd), allowMalformed: true);
      if (entryName.contains('\x00') ||
          entryName.startsWith('/') ||
          entryName.startsWith('\\') ||
          RegExp(r'^[a-zA-Z]:').hasMatch(entryName)) {
        return '检测到不安全的压缩包绝对路径：$entryName';
      }
      final segs = entryName.split(RegExp(r'[/\\]'));
      if (segs.any((s) => s == '..')) {
        return '检测到压缩包路径穿越条目：$entryName';
      }
      cursor = nameEnd + extraLen + commentLen;
    }
    return null;
  }

  /// Extracts a verified ZIP archive directly in pure Dart (`dart:io` raw DEFLATE + STORE)
  /// with zero external shell/PowerShell invocation, strict Zip-Slip validation, and a
  /// decompression size cap ([_maxExtractedBytes]). Returns `null` on success or an error message.
  @visibleForTesting
  static Future<String?> extractZipArchiveToDir(File zipFile, Directory destDir) async {
    try {
      final bytes = await zipFile.readAsBytes();
      return await extractZipBytesToDir(bytes, destDir);
    } catch (e) {
      return '读取或解压更新包失败：$e';
    }
  }

  /// Pure-Dart ZIP extractor operating on raw [bytes]. Supports STORE (0) and DEFLATE (8).
  @visibleForTesting
  static Future<String?> extractZipBytesToDir(Uint8List bytes, Directory destDir) async {
    final safetyErr = validateZipBytesSafety(bytes);
    if (safetyErr != null) return safetyErr;

    final minStart = (bytes.length - 65557).clamp(0, bytes.length - 22);
    var eocdOffset = -1;
    for (var i = bytes.length - 22; i >= minStart; i--) {
      if (bytes[i] == 0x50 &&
          bytes[i + 1] == 0x4B &&
          bytes[i + 2] == 0x05 &&
          bytes[i + 3] == 0x06) {
        eocdOffset = i;
        break;
      }
    }
    if (eocdOffset < 0) return '无效的 ZIP 压缩包（未找到中央目录）';

    final bd = ByteData.sublistView(bytes);
    final totalEntries = bd.getUint16(eocdOffset + 10, Endian.little);
    final cdOffset = bd.getUint32(eocdOffset + 16, Endian.little);
    if (totalEntries == 0xFFFF || cdOffset == 0xFFFFFFFF) {
      return '暂不支持 ZIP64 格式更新包';
    }

    await destDir.create(recursive: true);
    final basePath = destDir.path.replaceAll(RegExp(r'[\\/]+$'), '');
    final rawDeflate = ZLibDecoder(raw: true);
    var totalExtracted = 0;

    var cursor = cdOffset;
    for (var i = 0; i < totalEntries; i++) {
      if (cursor + 46 > bytes.length) return '压缩包中央目录截断';
      final method = bd.getUint16(cursor + 10, Endian.little);
      final compSize = bd.getUint32(cursor + 20, Endian.little);
      final uncompSize = bd.getUint32(cursor + 24, Endian.little);
      final nameLen = bd.getUint16(cursor + 28, Endian.little);
      final extraLen = bd.getUint16(cursor + 30, Endian.little);
      final commentLen = bd.getUint16(cursor + 32, Endian.little);
      final localHeaderOffset = bd.getUint32(cursor + 42, Endian.little);

      if (compSize == 0xFFFFFFFF || uncompSize == 0xFFFFFFFF || localHeaderOffset == 0xFFFFFFFF) {
        return '暂不支持 ZIP64 条目';
      }

      final nameStart = cursor + 46;
      final nameEnd = nameStart + nameLen;
      final entryName = utf8.decode(bytes.sublist(nameStart, nameEnd), allowMalformed: false);
      cursor = nameEnd + extraLen + commentLen;

      final isDir = entryName.endsWith('/') || entryName.endsWith('\\');
      final parts = entryName.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).toList();
      if (parts.isEmpty) continue;
      if (parts.any((s) => s == '.' || s == '..')) {
        return '检测到不安全的压缩包路径条目：$entryName';
      }
      final outPath = '$basePath${Platform.pathSeparator}${parts.join(Platform.pathSeparator)}';

      if (isDir) {
        await Directory(outPath).create(recursive: true);
        continue;
      }

      if (localHeaderOffset + 30 > bytes.length) return '压缩包本地文件头越界：$entryName';
      if (bytes[localHeaderOffset] != 0x50 ||
          bytes[localHeaderOffset + 1] != 0x4B ||
          bytes[localHeaderOffset + 2] != 0x03 ||
          bytes[localHeaderOffset + 3] != 0x04) {
        return '压缩包本地文件头签名异常：$entryName';
      }
      final localNameLen = bd.getUint16(localHeaderOffset + 26, Endian.little);
      final localExtraLen = bd.getUint16(localHeaderOffset + 28, Endian.little);
      final dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen;
      final dataEnd = dataStart + compSize;
      if (dataEnd > bytes.length) return '压缩包文件数据越界：$entryName';

      if (totalExtracted + uncompSize > _maxExtractedBytes) {
        return '解压总体积超过安全上限（512 MB），已中止';
      }

      final compressedSlice = Uint8List.sublistView(bytes, dataStart, dataEnd);
      late final List<int> plainBytes;
      if (uncompSize == 0 && compSize == 0) {
        plainBytes = const <int>[];
      } else if (method == 0) {
        plainBytes = compressedSlice;
      } else if (method == 8) {
        plainBytes = rawDeflate.convert(compressedSlice);
      } else {
        return '不支持的 ZIP 压缩算法（method=$method）：$entryName';
      }

      if (plainBytes.length != uncompSize) {
        return '解压文件长度校验不一致：$entryName（期望 $uncompSize，实际 ${plainBytes.length}）';
      }
      totalExtracted += plainBytes.length;

      final outFile = File(outPath);
      await outFile.parent.create(recursive: true);
      await outFile.writeAsBytes(plainBytes, flush: false);
    }
    return null;
  }

  /// Pure-Dart verifier for GitHub's `/repos/cnxin/netpulse/attestations/sha256:<digest>`
  /// Sigstore bundle response (SLSA Provenance v1).
  static UpdateAttestationResult verifyAttestationPayload(
    String rawJson, {
    required String expectedSha256,
    required String expectedAssetName,
  }) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) {
        return const UpdateAttestationResult(
          status: AttestationStatus.mismatch,
          message: '构建来源证明响应格式异常，已拦截安装',
        );
      }
      final list = decoded['attestations'];
      if (list is! List) {
        return const UpdateAttestationResult(
          status: AttestationStatus.mismatch,
          message: '构建来源证明缺少 attestations 字段，已拦截安装',
        );
      }
      if (list.isEmpty) {
        return const UpdateAttestationResult(
          status: AttestationStatus.unavailable,
          message: '未查询到该安装包的在线构建溯源证明（仅通过 SHA256SUMS.txt 校验）',
        );
      }

      final wantSha = expectedSha256.trim().toLowerCase();
      final wantName = expectedAssetName.trim().toLowerCase();

      for (final item in list.whereType<Map<String, dynamic>>()) {
        final bundle = item['bundle'];
        if (bundle is! Map<String, dynamic>) continue;
        final mediaType = bundle['mediaType']?.toString() ?? '';
        if (!mediaType.startsWith('application/vnd.dev.sigstore.bundle')) continue;

        final vm = bundle['verificationMaterial'];
        if (vm is! Map<String, dynamic>) continue;
        final cert = vm['certificate'];
        final certChain = vm['x509CertificateChain'];
        final tlogs = vm['tlogEntries'];
        final hasSingleCert = cert is Map && (cert['rawBytes']?.toString().isNotEmpty ?? false);
        final hasChainCert = certChain is Map &&
            certChain['certificates'] is List &&
            (certChain['certificates'] as List).isNotEmpty;
        final hasCert = hasSingleCert || hasChainCert;
        final hasTlog = tlogs is List && tlogs.isNotEmpty;
        if (!hasCert || !hasTlog) continue;

        final dsse = bundle['dsseEnvelope'];
        if (dsse is! Map<String, dynamic>) continue;
        if (dsse['payloadType']?.toString() != 'application/vnd.in-toto+json') continue;
        final sigs = dsse['signatures'];
        if (sigs is! List || sigs.isEmpty) continue;
        final payloadB64 = (dsse['payload']?.toString() ?? '').replaceAll(RegExp(r'\s+'), '');
        if (payloadB64.isEmpty) continue;

        final stmtJson = utf8.decode(base64Decode(base64.normalize(payloadB64)), allowMalformed: false);
        final stmt = jsonDecode(stmtJson);
        if (stmt is! Map<String, dynamic>) continue;
        if (stmt['predicateType']?.toString() != 'https://slsa.dev/provenance/v1') continue;

        final subjects = stmt['subject'];
        if (subjects is! List) continue;
        final matchedSubject = subjects.whereType<Map<String, dynamic>>().any((sub) {
          final digest = sub['digest'];
          if (digest is! Map) return false;
          final subSha = digest['sha256']?.toString().trim().toLowerCase() ?? '';
          if (subSha != wantSha) return false;
          final subName = sub['name']?.toString().trim().toLowerCase() ?? '';
          return subName.isEmpty || subName == wantName;
        });
        if (!matchedSubject) continue;

        final pred = stmt['predicate'];
        if (pred is! Map<String, dynamic>) continue;
        final buildDef = pred['buildDefinition'];
        if (buildDef is! Map<String, dynamic>) continue;
        final extParams = buildDef['externalParameters'];
        if (extParams is! Map<String, dynamic>) continue;
        final wf = extParams['workflow'];
        if (wf is! Map<String, dynamic>) continue;
        final repo = wf['repository']?.toString().trim() ?? '';
        final wfPath = wf['path']?.toString().trim() ?? '';
        if (repo != expectedRepositoryUrl || !allowedWorkflowPaths.contains(wfPath)) continue;

        String? commitSha;
        final deps = buildDef['resolvedDependencies'];
        if (deps is List) {
          for (final d in deps.whereType<Map<String, dynamic>>()) {
            final dg = d['digest'];
            if (dg is Map && dg['gitCommit'] is String && (dg['gitCommit'] as String).isNotEmpty) {
              commitSha = (dg['gitCommit'] as String).trim();
              break;
            }
          }
        }

        return UpdateAttestationResult(
          status: AttestationStatus.verified,
          commitSha: commitSha,
          workflowPath: wfPath,
          repository: repo,
          message: 'GitHub SLSA 构建溯源已核验',
        );
      }

      return const UpdateAttestationResult(
        status: AttestationStatus.mismatch,
        message: '构建来源证明核验失败（仓库、工作流或摘要不匹配），已删除安装包并拦截安装！',
      );
    } catch (e) {
      return UpdateAttestationResult(
        status: AttestationStatus.mismatch,
        message: '构建来源证明解析异常（${e.runtimeType}），已拦截安装',
      );
    }
  }

  /// Queries GitHub's official Attestations API for [sha256Hex] and validates provenance.
  static Future<UpdateAttestationResult> fetchAndVerifyAttestation({
    required String sha256Hex,
    required String assetName,
    HttpClient? client,
    String proxyMode = 'system',
    String proxyHost = '127.0.0.1',
    int proxyPort = 7890,
  }) async {
    final ownClient = client == null;
    final httpClient = client ??
        (await _createConfiguredHttpClient(
          proxyMode: proxyMode,
          proxyHost: proxyHost,
          proxyPort: proxyPort,
        ))
            .client;
    try {
      final url = '$attestationsApiPrefix${sha256Hex.trim().toLowerCase()}';
      final res = await _getAllowlisted(
        httpClient,
        url,
        headers: const {
          'Accept': 'application/vnd.github+json',
          'X-GitHub-Api-Version': '2022-11-28',
        },
      ).timeout(const Duration(seconds: 15));
      if (res.statusCode == 404) {
        await res.drain<void>();
        return const UpdateAttestationResult(
          status: AttestationStatus.unavailable,
          message: '该版本尚未检索到在线构建溯源证明（HTTP 404，仅通过 SHA256SUMS.txt 校验）',
        );
      }
      if (res.statusCode == 403 || res.statusCode == 429) {
        await res.drain<void>();
        return UpdateAttestationResult(
          status: AttestationStatus.unavailable,
          message: 'GitHub Attestation API 限流（HTTP ${res.statusCode}），暂无法在线核验构建溯源',
        );
      }
      if (res.statusCode != 200) {
        await res.drain<void>();
        return UpdateAttestationResult(
          status: AttestationStatus.unavailable,
          message: '构建溯源接口暂时不可用（HTTP ${res.statusCode}）',
        );
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in res) {
        if (builder.length + chunk.length > _maxAttestationBytes) {
          return const UpdateAttestationResult(
            status: AttestationStatus.mismatch,
            message: '构建来源证明响应体积异常，已拦截安装',
          );
        }
        builder.add(chunk);
      }
      final rawJson = decodeHttpTextBytes(
        builder.toBytes(),
        contentEncoding: res.headers.value(HttpHeaders.contentEncodingHeader),
        maxOutputBytes: _maxAttestationBytes,
      );
      return verifyAttestationPayload(
        rawJson,
        expectedSha256: sha256Hex,
        expectedAssetName: assetName,
      );
    } catch (e) {
      return UpdateAttestationResult(
        status: AttestationStatus.unavailable,
        message: '当前网络无法连接 GitHub 溯源接口：$e',
      );
    } finally {
      if (ownClient) httpClient.close(force: true);
    }
  }

  /// Computes streaming SHA-256 hex digest of [file] on disk.
  static Future<String> computeFileSha256(File file) async {
    Digest? digest;
    final digestSink = _SingleDigestSink((d) => digest = d);
    final hashInput = sha256.startChunkedConversion(digestSink);
    await for (final chunk in file.openRead()) {
      hashInput.add(chunk);
    }
    hashInput.close();
    return digest?.toString().toLowerCase() ?? '';
  }

  /// Re-validates a previously verified package on disk immediately prior to installation
  /// (prevents TOCTOU tampering in temp/cache directories between download and install, v2.8.1 P2-6).
  /// Returns `null` if completely valid, or an error message (deleting tampered files).
  static Future<String?> verifyPackageFileOnDisk(VerifiedUpdatePackage pkg) async {
    if (pkg.attestation?.isMismatch == true) {
      return pkg.attestation!.message.isNotEmpty
          ? pkg.attestation!.message
          : '构建来源证明不匹配，已拦截安装';
    }
    final file = File(pkg.filePath);
    if (!await file.exists()) {
      return '已校验的安装包文件不存在，请重新下载';
    }
    final actualSha = await computeFileSha256(file);
    if (actualSha != pkg.sha256Hex.trim().toLowerCase()) {
      try {
        await file.delete();
      } catch (_) {}
      return '安装前二次 SHA-256 校验失败（文件已被修改或损坏），已自动删除并中止安装！';
    }
    if (pkg.fileName.toLowerCase().endsWith('.zip')) {
      final zipErr = await validateZipArchiveSafety(file);
      if (zipErr != null) {
        try {
          await file.delete();
        } catch (_) {}
        return '安装前压缩包安全复检失败：$zipErr';
      }
    }
    return null;
  }

  /// Launches the platform-appropriate installer for a SHA-256-verified package.
  ///
  /// Re-verifies on-disk SHA-256 (and ZIP safety on desktop) immediately before installing.
  /// When [openFolderOnly] is true on desktop, reveals the verified archive in Finder / Explorer
  /// without replacing the running binary.
  static Future<UpdateInstallResult> installVerifiedUpdate(
    VerifiedUpdatePackage pkg, {
    bool openFolderOnly = false,
  }) async {
    final preCheckErr = await verifyPackageFileOnDisk(pkg);
    if (preCheckErr != null) {
      return UpdateInstallResult(status: 'error', message: preCheckErr);
    }

    if (PlatformInfo.isAndroid) {
      try {
        final raw = await _updaterChannel.invokeMapMethod<String, dynamic>(
          'installApk',
          {'path': pkg.filePath},
        );
        final status = raw?['status']?.toString() ?? 'error';
        final msg = raw?['message']?.toString() ?? '无法调起系统安装器';
        return UpdateInstallResult(status: status, message: msg);
      } catch (e) {
        return UpdateInstallResult(status: 'error', message: '调起 Android 安装器失败：$e');
      }
    }

    if (PlatformInfo.isMacOS) {
      if (openFolderOnly) {
        await Process.start('/usr/bin/open', ['-R', pkg.filePath], mode: ProcessStartMode.detached);
        return const UpdateInstallResult(status: 'opened_folder', message: '已在访达中定位校验通过的安装包');
      }
      return _installMacOsZip(pkg);
    }

    if (PlatformInfo.isWindows) {
      if (openFolderOnly) {
        await Process.start('explorer.exe', ['/select,${pkg.filePath}'], mode: ProcessStartMode.detached);
        return const UpdateInstallResult(status: 'opened_folder', message: '已在资源管理器中定位校验通过的更新包');
      }
      return _installWindowsZip(pkg);
    }

    return const UpdateInstallResult(
      status: 'unsupported',
      message: '当前平台受沙盒限制，不支持应用内自动覆盖安装，请使用上方链接手动签名或解压安装。',
    );
  }

  static Future<bool> _isDirectoryWritable(Directory dir) async {
    try {
      final probe = File('${dir.path}${Platform.pathSeparator}.np_write_probe_${DateTime.now().microsecondsSinceEpoch}');
      await probe.writeAsString('ok');
      await probe.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  @visibleForTesting
  static String buildMacOsUpdateScript({
    required int curPid,
    required String currentAppPath,
    required String stagedAppPath,
    required String stageRootPath,
    required String zipFilePath,
  }) {
    String shQuote(String s) => "'${s.replaceAll("'", "'\\''")}'";
    return '''#!/bin/sh
set -e
CUR_PID=$curPid
TARGET=${shQuote(currentAppPath)}
STAGED=${shQuote(stagedAppPath)}
BACKUP=${shQuote('$currentAppPath.bak.')}\$\$
STAGE_ROOT=${shQuote(stageRootPath)}
ZIP_FILE=${shQuote(zipFilePath)}

rollback() {
  rm -rf "\$TARGET" || true
  if [ -d "\$BACKUP" ]; then
    mv "\$BACKUP" "\$TARGET" || true
    /usr/bin/open -n "\$TARGET" || true
  fi
  rm -rf "\$STAGE_ROOT" || true
  exit 1
}

i=0
while kill -0 "\$CUR_PID" 2>/dev/null && [ "\$i" -lt 60 ]; do
  sleep 0.5
  i=\$((i + 1))
done

mv "\$TARGET" "\$BACKUP"
if ! mv "\$STAGED" "\$TARGET"; then
  rollback
fi

if ! /usr/bin/open -n "\$TARGET"; then
  rollback
fi

# Verify the newly launched bundle stays alive before discarding backup (v2.8.1 P2-6).
ALIVE=0
j=0
while [ "\$j" -lt 12 ]; do
  sleep 0.5
  if pgrep -f "\$TARGET/Contents/MacOS/" >/dev/null 2>&1; then
    ALIVE=\$((ALIVE + 1))
    if [ "\$ALIVE" -ge 4 ]; then
      break
    fi
  fi
  j=\$((j + 1))
done

if [ "\$ALIVE" -lt 2 ]; then
  rollback
fi

rm -rf "\$BACKUP" "\$STAGE_ROOT" "\$ZIP_FILE" || true
''';
  }

  static Future<UpdateInstallResult> _installMacOsZip(VerifiedUpdatePackage pkg) async {
    final stageDir = Directory(
      '${Directory.systemTemp.path}/netpulse_updates/stage_${pkg.version}_${DateTime.now().millisecondsSinceEpoch}',
    );
    await stageDir.create(recursive: true);

    final unpack = await Process.run('/usr/bin/ditto', ['-x', '-k', pkg.filePath, stageDir.path]);
    if (unpack.exitCode != 0) {
      return UpdateInstallResult(status: 'error', message: '解压 macOS 更新包失败：${unpack.stderr}');
    }
    final stagedApp = Directory('${stageDir.path}/netpulse.app');
    if (!await stagedApp.exists()) {
      return const UpdateInstallResult(status: 'error', message: '更新包中未找到 netpulse.app');
    }

    // Detect if currently running from a writable `.app` bundle
    final exePath = Platform.resolvedExecutable;
    final appMarker = '.app/Contents/MacOS/';
    final idx = exePath.indexOf(appMarker);
    if (idx <= 0) {
      await Process.start('/usr/bin/open', ['-R', stagedApp.path], mode: ProcessStartMode.detached);
      return const UpdateInstallResult(
        status: 'opened_folder',
        message: '已解压新版 netpulse.app（当前非标准 .app 启动路径），已在访达中打开，请手动替换。',
      );
    }

    final currentAppPath = '${exePath.substring(0, idx)}.app';
    final parentDir = Directory(currentAppPath).parent;
    if (!await _isDirectoryWritable(parentDir)) {
      await Process.start('/usr/bin/open', ['-R', stagedApp.path], mode: ProcessStartMode.detached);
      return const UpdateInstallResult(
        status: 'opened_folder',
        message: '当前应用目录无写入权限，已在访达中打开已校验的新版 netpulse.app，请手动拖入「应用程序」。',
      );
    }

    final scriptFile = File('${stageDir.path}/apply_update.sh');
    final script = buildMacOsUpdateScript(
      curPid: pid,
      currentAppPath: currentAppPath,
      stagedAppPath: stagedApp.path,
      stageRootPath: stageDir.path,
      zipFilePath: pkg.filePath,
    );
    await scriptFile.writeAsString(script);
    await Process.run('/bin/chmod', ['700', scriptFile.path]);
    await Process.start('/bin/sh', [scriptFile.path], mode: ProcessStartMode.detached);
    Timer(const Duration(milliseconds: 350), () => exit(0));
    return const UpdateInstallResult(
      status: 'restarting',
      message: '已复验 SHA-256，正在替换应用并验证新版启动（失败自动回滚）…',
    );
  }

  /// Encodes a Windows PowerShell `.ps1` script as UTF-8 **with BOM** (`EF BB BF`) and CRLF
  /// line endings so Windows PowerShell 5.1 always parses Chinese / non-ASCII paths as UTF-8
  /// instead of falling back to the legacy ANSI code page (GBK / CP936).
  @visibleForTesting
  static Uint8List encodeWindowsPs1Bytes(String script) {
    final crlf = script.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n');
    final body = utf8.encode(crlf);
    final out = Uint8List(3 + body.length);
    out[0] = 0xEF;
    out[1] = 0xBB;
    out[2] = 0xBF;
    out.setRange(3, out.length, body);
    return out;
  }

  /// Encodes a PowerShell command string as UTF-16LE Base64 for `-EncodedCommand`,
  /// completely bypassing Windows command-line quoting, space, bracket, and ANSI code page bugs.
  @visibleForTesting
  static String encodePowerShellEncodedCommand(String command) {
    final units = command.codeUnits;
    final bytes = Uint8List(units.length * 2);
    for (var i = 0; i < units.length; i++) {
      final u = units[i];
      bytes[i * 2] = u & 0xFF;
      bytes[i * 2 + 1] = (u >> 8) & 0xFF;
    }
    return base64Encode(bytes);
  }

  static String _psQuote(String s) => "'${s.replaceAll("'", "''")}'";

  @visibleForTesting
  static String buildWindowsExtractCommand({
    required String zipFilePath,
    required String stageDirPath,
  }) {
    return '''\$ErrorActionPreference = 'Stop'
\$zip = ${_psQuote(zipFilePath)}
\$dst = ${_psQuote(stageDirPath)}
try {
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  [System.IO.Compression.ZipFile]::ExtractToDirectory(\$zip, \$dst)
} catch {
  Expand-Archive -LiteralPath \$zip -DestinationPath \$dst -Force
}
''';
  }

  @visibleForTesting
  static String buildWindowsScriptLaunchCommand(String scriptFilePath) {
    return '''\$scriptPath = ${_psQuote(scriptFilePath)}
\$escapedPath = [System.Management.Automation.WildcardPattern]::Escape(\$scriptPath)
& \$escapedPath
''';
  }

  @visibleForTesting
  static String resolveWindowsPowerShellExecutable({
    Map<String, String>? envOverride,
    bool Function(String path)? fileExistsOverride,
  }) {
    final env = envOverride ?? Platform.environment;
    final sysRoot = (env['SystemRoot'] ?? env['WINDIR'] ?? r'C:\Windows').replaceAll(RegExp(r'[\\/]+$'), '');
    final candidate = '$sysRoot\\System32\\WindowsPowerShell\\v1.0\\powershell.exe';
    final exists = fileExistsOverride ?? (p) => File(p).existsSync();
    if (exists(candidate)) return candidate;
    return 'powershell.exe';
  }

  /// Returns true if the verified package file still exists on disk.
  static Future<bool> packageFileExists(String filePath) async {
    try {
      return await File(filePath).exists();
    } catch (_) {
      return false;
    }
  }

  static Future<File> _resolveWindowsUpdateLogFile({String? logFilePathOverride}) async {
    if (logFilePathOverride != null && logFilePathOverride.isNotEmpty) {
      return File(logFilePathOverride);
    }
    final cacheDir = await resolveUpdateCacheDir();
    return File('${cacheDir.path}${Platform.pathSeparator}last_update.log');
  }

  /// Reads the most recent Windows updater diagnostic log and returns a user-friendly
  /// failure summary if the last automatic update failed or stalled before completion.
  static Future<String?> readLastUpdateFailureSummary({
    String? logFilePathOverride,
    String? currentVersionOverride,
    DateTime? nowOverride,
  }) async {
    if (logFilePathOverride == null && !PlatformInfo.isWindows) return null;
    try {
      final logFile = await _resolveWindowsUpdateLogFile(logFilePathOverride: logFilePathOverride);
      if (!await logFile.exists()) return null;
      final stat = await logFile.stat();
      final now = nowOverride ?? DateTime.now();
      if (now.difference(stat.modified) > const Duration(hours: 24)) return null;

      final raw = await logFile.readAsString(encoding: const Utf8Codec(allowMalformed: true));
      final lines = raw.replaceAll('\r\n', '\n').split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
      if (lines.isEmpty) return null;

      String? targetVer;
      String? lastStatus;
      String? failReason;
      for (final line in lines) {
        final targetMatch = RegExp(r'TARGET_VERSION=([^\s]+)').firstMatch(line);
        if (targetMatch != null) targetVer = targetMatch.group(1);
        if (line.contains('STATUS=SUCCESS')) {
          lastStatus = 'SUCCESS';
          failReason = null;
        } else if (line.contains('STATUS=FAILED:')) {
          lastStatus = 'FAILED';
          failReason = line.substring(line.indexOf('STATUS=FAILED:') + 'STATUS=FAILED:'.length).trim();
        } else if (line.contains('STATUS=LAUNCHED')) {
          lastStatus = 'LAUNCHED';
        }
      }

      final curVer = currentVersionOverride ?? kAppVersion;
      if (targetVer != null && compareSemVer(curVer, targetVer) >= 0) {
        // Already running the target (or newer) version; clear stale log silently.
        return null;
      }
      if (lastStatus == 'SUCCESS') return null;
      if (lastStatus == 'FAILED') {
        return (failReason != null && failReason.isNotEmpty)
            ? failReason
            : '替换文件或启动新版本失败，请查看更新目录中的 last_update.log';
      }
      if (lastStatus == 'LAUNCHED' && now.difference(stat.modified) > const Duration(seconds: 20)) {
        return '后台更新脚本未能正常执行（可能被安全软件拦截或权限受限），可点击「仅打开更新包目录」手动覆盖';
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Dismisses/removes the persisted Windows updater diagnostic log.
  static Future<void> clearLastUpdateFailureLog({String? logFilePathOverride}) async {
    try {
      final logFile = await _resolveWindowsUpdateLogFile(logFilePathOverride: logFilePathOverride);
      if (await logFile.exists()) {
        await logFile.delete();
      }
    } catch (_) {}
  }

  /// Opens the local update cache/log directory in Explorer or Finder.
  static Future<bool> openUpdateCacheDirectory() async {
    try {
      final dir = await resolveUpdateCacheDir();
      if (PlatformInfo.isWindows) {
        await Process.start('explorer.exe', [dir.path], mode: ProcessStartMode.detached);
        return true;
      }
      if (PlatformInfo.isMacOS) {
        await Process.start('/usr/bin/open', [dir.path], mode: ProcessStartMode.detached);
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  @visibleForTesting
  static String buildWindowsUpdateScript({
    required int curPid,
    required String payloadDirPath,
    required String targetDirPath,
    required String stageRootPath,
    required String zipFilePath,
    String? logFilePath,
    String? targetVersion,
  }) {
    final logExpr = (logFilePath != null && logFilePath.trim().isNotEmpty)
        ? _psQuote(logFilePath)
        : r"[System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($stageRoot), 'last_update.log')";
    final verLiteral = _psQuote((targetVersion ?? '').trim());
    return '''\$ErrorActionPreference = 'Stop'
\$curPid = $curPid
\$payload = ${_psQuote(payloadDirPath)}
\$target = ${_psQuote(targetDirPath)}
\$stageRoot = ${_psQuote(stageRootPath)}
\$backup = [System.IO.Path]::Combine(\$stageRoot, 'backup')
\$zipFile = ${_psQuote(zipFilePath)}
\$logFile = $logExpr
\$targetVersion = $verLiteral
\$targetModified = \$false

function Write-UpdateLog {
  param([string]\$Message)
  try {
    \$logParent = [System.IO.Path]::GetDirectoryName(\$logFile)
    if (-not [string]::IsNullOrEmpty(\$logParent)) {
      [System.IO.Directory]::CreateDirectory(\$logParent) | Out-Null
    }
    \$ts = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss.fff')
    \$line = "[\$ts] \$Message" + [Environment]::NewLine
    [System.IO.File]::AppendAllText(\$logFile, \$line, [System.Text.Encoding]::UTF8)
  } catch {}
}

function Wait-FilesUnlocked {
  param(
    [string]\$DirPath,
    [int]\$MaxAttempts = 30,
    [int]\$DelayMs = 500
  )
  \$probeNames = @('netpulse.exe', 'flutter_windows.dll', 'data\\app.so')
  for (\$attempt = 1; \$attempt -le \$MaxAttempts; \$attempt++) {
    \$locked = \$null
    foreach (\$rel in \$probeNames) {
      \$fp = [System.IO.Path]::Combine(\$DirPath, \$rel)
      if ([System.IO.File]::Exists(\$fp)) {
        try {
          \$fs = [System.IO.File]::Open(\$fp, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
          \$fs.Close()
          \$fs.Dispose()
        } catch {
          \$locked = "\$rel (\$(\$_.Exception.Message))"
          break
        }
      }
    }
    if (\$null -eq \$locked) {
      Write-UpdateLog "Target binaries unlocked (attempt \$attempt)."
      return \$true
    }
    if (\$attempt -eq 1 -or (\$attempt % 5) -eq 0 -or \$attempt -eq \$MaxAttempts) {
      Write-UpdateLog "Waiting for file unlock (attempt \$attempt/\$MaxAttempts): \$locked"
    }
    Start-Sleep -Milliseconds \$DelayMs
  }
  return \$false
}

function Copy-FileWithRetry {
  param(
    [string]\$SrcFile,
    [string]\$DstFile,
    [int]\$MaxAttempts = 16,
    [int]\$DelayMs = 400
  )
  \$parent = [System.IO.Path]::GetDirectoryName(\$DstFile)
  if (-not [string]::IsNullOrEmpty(\$parent)) {
    [System.IO.Directory]::CreateDirectory(\$parent) | Out-Null
  }
  for (\$i = 1; \$i -le \$MaxAttempts; \$i++) {
    try {
      if ([System.IO.File]::Exists(\$DstFile)) {
        \$attr = [System.IO.File]::GetAttributes(\$DstFile)
        if ((\$attr -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
          \$cleared = [System.IO.FileAttributes](\$attr -band (-bnot [int][System.IO.FileAttributes]::ReadOnly))
          [System.IO.File]::SetAttributes(\$DstFile, \$cleared)
        }
      }
      [System.IO.File]::Copy(\$SrcFile, \$DstFile, \$true)
      return
    } catch {
      if (\$i -eq \$MaxAttempts) {
        throw "Copy failed '\$SrcFile' -> '\$DstFile' after \$MaxAttempts attempts: \$(\$_.Exception.Message)"
      }
      Start-Sleep -Milliseconds \$DelayMs
    }
  }
}

function Copy-TreeWithRetry {
  param(
    [string]\$SrcDir,
    [string]\$DstDir
  )
  \$trimChars = [char[]]@('\\', '/')
  \$srcFull = [System.IO.Path]::GetFullPath(\$SrcDir)
  if (\$srcFull.Length -gt 3) { \$srcFull = \$srcFull.TrimEnd(\$trimChars) }
  \$dstFull = [System.IO.Path]::GetFullPath(\$DstDir)
  if (\$dstFull.Length -gt 3) { \$dstFull = \$dstFull.TrimEnd(\$trimChars) }
  [System.IO.Directory]::CreateDirectory(\$dstFull) | Out-Null
  foreach (\$dir in [System.IO.Directory]::EnumerateDirectories(\$srcFull, '*', [System.IO.SearchOption]::AllDirectories)) {
    \$rel = \$dir.Substring(\$srcFull.Length).TrimStart(\$trimChars)
    [System.IO.Directory]::CreateDirectory([System.IO.Path]::Combine(\$dstFull, \$rel)) | Out-Null
  }
  foreach (\$file in [System.IO.Directory]::EnumerateFiles(\$srcFull, '*', [System.IO.SearchOption]::AllDirectories)) {
    \$rel = \$file.Substring(\$srcFull.Length).TrimStart(\$trimChars)
    \$dstFile = [System.IO.Path]::Combine(\$dstFull, \$rel)
    Copy-FileWithRetry -SrcFile \$file -DstFile \$dstFile
  }
}

function Invoke-Rollback {
  param([string]\$Reason = 'Unknown error')
  Write-UpdateLog "STATUS=FAILED: \$Reason"
  if (\$targetModified -and [System.IO.Directory]::Exists(\$backup)) {
    try {
      Wait-FilesUnlocked -DirPath \$target -MaxAttempts 12 -DelayMs 400 | Out-Null
      Copy-TreeWithRetry -SrcDir \$backup -DstDir \$target
      Write-UpdateLog "Rollback restored original files successfully."
    } catch {
      Write-UpdateLog "Rollback restore error: \$(\$_.Exception.Message)"
    }
  }
  # Always attempt to relaunch the app even if backup restore was unneeded or partially failed.
  try {
    \$relaunchExe = [System.IO.Path]::Combine(\$target, 'netpulse.exe')
    if ([System.IO.File]::Exists(\$relaunchExe)) {
      Start-Process -FilePath \$relaunchExe -WorkingDirectory \$target -WindowStyle Normal -ErrorAction SilentlyContinue | Out-Null
      Write-UpdateLog "Relaunched application after rollback."
    }
  } catch {
    Write-UpdateLog "Rollback relaunch error: \$(\$_.Exception.Message)"
  }
  try { Remove-Item -LiteralPath \$stageRoot -Recurse -Force -ErrorAction SilentlyContinue } catch {}
  exit 1
}

try {
  \$logParent = [System.IO.Path]::GetDirectoryName(\$logFile)
  if (-not [string]::IsNullOrEmpty(\$logParent)) {
    [System.IO.Directory]::CreateDirectory(\$logParent) | Out-Null
  }
  [System.IO.File]::WriteAllText(\$logFile, '', [System.Text.Encoding]::UTF8)
} catch {}

Write-UpdateLog "STATUS=LAUNCHED Updater script started. PS=\$(\$PSVersionTable.PSVersion) PID=\$curPid TARGET_VERSION=\$targetVersion"
Write-UpdateLog "Target=\$target"
Write-UpdateLog "Payload=\$payload"

try {
  \$oldProc = Get-Process -Id \$curPid -ErrorAction SilentlyContinue
  if (\$null -ne \$oldProc) {
    Write-UpdateLog "Waiting for PID \$curPid to exit..."
    Wait-Process -Id \$curPid -Timeout 30 -ErrorAction SilentlyContinue
  }
} catch {}
Start-Sleep -Milliseconds 500

try {
  if (-not [System.IO.Directory]::Exists(\$payload)) {
    throw "Payload directory missing: \$payload"
  }
  if (-not [System.IO.Directory]::Exists(\$target)) {
    throw "Target directory missing: \$target"
  }
  \$unlocked = Wait-FilesUnlocked -DirPath \$target -MaxAttempts 30 -DelayMs 500
  if (-not \$unlocked) {
    throw '目标目录程序文件仍被占用（请关闭其他正在运行的 NetPulse 窗口或稍后重试）'
  }

  if ([System.IO.Directory]::Exists(\$backup)) {
    Remove-Item -LiteralPath \$backup -Recurse -Force
  }
  Write-UpdateLog "Backing up current installation to \$backup"
  Copy-TreeWithRetry -SrcDir \$target -DstDir \$backup

  Write-UpdateLog "Applying new files from \$payload to \$target"
  \$targetModified = \$true
  Copy-TreeWithRetry -SrcDir \$payload -DstDir \$target

  \$payloadExe = [System.IO.Path]::Combine(\$payload, 'netpulse.exe')
  \$targetExe = [System.IO.Path]::Combine(\$target, 'netpulse.exe')
  if (-not [System.IO.File]::Exists(\$targetExe)) {
    throw 'Updated netpulse.exe missing after copy'
  }
  \$expectedLen = (New-Object System.IO.FileInfo(\$payloadExe)).Length
  \$actualLen = (New-Object System.IO.FileInfo(\$targetExe)).Length
  if (\$expectedLen -ne \$actualLen) {
    throw "Updated netpulse.exe size mismatch (expected=\$expectedLen actual=\$actualLen)"
  }

  # Best-effort cleanup of stale asset files under target\\data that are absent from payload\\data.
  try {
    \$payloadData = [System.IO.Path]::Combine(\$payload, 'data')
    \$targetData = [System.IO.Path]::Combine(\$target, 'data')
    if ([System.IO.Directory]::Exists(\$payloadData) -and [System.IO.Directory]::Exists(\$targetData)) {
      \$trimChars = [char[]]@('\\', '/')
      \$pFull = [System.IO.Path]::GetFullPath(\$payloadData).TrimEnd(\$trimChars)
      \$tFull = [System.IO.Path]::GetFullPath(\$targetData).TrimEnd(\$trimChars)
      foreach (\$existing in [System.IO.Directory]::EnumerateFiles(\$tFull, '*', [System.IO.SearchOption]::AllDirectories)) {
        \$rel = \$existing.Substring(\$tFull.Length).TrimStart(\$trimChars)
        if (-not [System.IO.File]::Exists([System.IO.Path]::Combine(\$pFull, \$rel))) {
          try { [System.IO.File]::Delete(\$existing) } catch {}
        }
      }
    }
  } catch {}

  Write-UpdateLog "Launching updated binary: \$targetExe"
  \$proc = Start-Process -FilePath \$targetExe -WorkingDirectory \$target -WindowStyle Normal -PassThru
  Start-Sleep -Seconds 3
  if (\$null -ne \$proc) {
    try { \$proc.Refresh() } catch {}
  }
  if (\$null -eq \$proc -or \$proc.HasExited) {
    \$exitCode = if (\$null -ne \$proc) { \$proc.ExitCode } else { 'null' }
    throw "新版本启动后异常退出（ExitCode=\$exitCode）"
  }
  Write-UpdateLog "STATUS=SUCCESS NewPID=\$(\$proc.Id)"
} catch {
  Invoke-Rollback -Reason \$_.Exception.Message
}

Remove-Item -LiteralPath \$backup -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath \$stageRoot -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath \$zipFile -Force -ErrorAction SilentlyContinue
''';
  }

  /// Formats the UTF-8 key=value job file consumed by Windows native C++ updater (`--np-apply-update`).
  @visibleForTesting
  static String buildWindowsUpdateJobFile({
    required int curPid,
    required String payloadDirPath,
    required String targetDirPath,
    required String stageRootPath,
    required String zipFilePath,
    required String logFilePath,
    required String targetVersion,
  }) {
    final cleanStage = stageRootPath.replaceAll(RegExp(r'[\\/]+$'), '');
    final backupPath = '$cleanStage\\backup';
    return 'pid=$curPid\r\n'
        'payload=$payloadDirPath\r\n'
        'target=$targetDirPath\r\n'
        'backup=$backupPath\r\n'
        'stage_root=$stageRootPath\r\n'
        'zip_file=$zipFilePath\r\n'
        'log_file=$logFilePath\r\n'
        'target_version=${targetVersion.trim()}\r\n';
  }

  static Future<UpdateInstallResult> _installWindowsZip(VerifiedUpdatePackage pkg) async {
    final cacheDir = await resolveUpdateCacheDir();
    final stageDir = Directory(
      '${cacheDir.path}\\stage_${pkg.version}_${DateTime.now().millisecondsSinceEpoch}',
    );
    await stageDir.create(recursive: true);

    // 1. Extract verified ZIP in pure Dart (zero PowerShell, zero Zone.Identifier MotW).
    final extractErr = await extractZipArchiveToDir(File(pkg.filePath), stageDir);
    if (extractErr != null) {
      try {
        await stageDir.delete(recursive: true);
      } catch (_) {}
      return UpdateInstallResult(status: 'error', message: '解压 Windows 更新包失败：$extractErr');
    }

    var payloadDir = Directory('${stageDir.path}\\NetPulse');
    if (!await File('${payloadDir.path}\\netpulse.exe').exists()) {
      payloadDir = stageDir;
    }
    final stagedExe = File('${payloadDir.path}\\netpulse.exe');
    if (!await stagedExe.exists()) {
      try {
        await stageDir.delete(recursive: true);
      } catch (_) {}
      return const UpdateInstallResult(status: 'error', message: '更新包中未找到 netpulse.exe');
    }

    final currentDir = File(Platform.resolvedExecutable).parent;
    final hasCurrentExe = await File('${currentDir.path}\\netpulse.exe').exists();
    if (!hasCurrentExe || !await _isDirectoryWritable(currentDir)) {
      await Process.start('explorer.exe', [payloadDir.path], mode: ProcessStartMode.detached);
      return const UpdateInstallResult(
        status: 'opened_folder',
        message: '当前安装目录无写入权限，已在资源管理器中打开已校验的新版目录，请退出后覆盖。',
      );
    }

    // 2. Write UTF-8 job file & pre-launch sentinel log.
    final logFile = File('${cacheDir.path}\\last_update.log');
    final jobFile = File('${stageDir.path}\\update_job.txt');
    final jobText = buildWindowsUpdateJobFile(
      curPid: pid,
      payloadDirPath: payloadDir.path,
      targetDirPath: currentDir.path,
      stageRootPath: stageDir.path,
      zipFilePath: pkg.filePath,
      logFilePath: logFile.path,
      targetVersion: pkg.version,
    );
    await jobFile.writeAsString(jobText, encoding: utf8, flush: true);

    try {
      await logFile.writeAsString(
        '[${DateTime.now().toIso8601String()}] STATUS=LAUNCHED TARGET_VERSION=${pkg.version} PID=$pid\r\n',
        encoding: utf8,
        flush: true,
      );
    } catch (_) {}

    // 3. Launch staged native Win32 C++ updater (`netpulse.exe --np-apply-update <job>`) via
    //    native MethodChannel `CreateProcessW` (zero PowerShell/cmd/script interpreters!).
    String? launchError;
    try {
      final res = await _updaterChannel.invokeMapMethod<String, dynamic>(
        'launchWindowsUpdater',
        {
          'stagedExePath': stagedExe.path,
          'jobFilePath': jobFile.path,
        },
      );
      if (res == null || res['ok'] != true) {
        launchError = res?['message']?.toString() ?? '原生更新通道未返回成功状态';
      }
    } catch (e) {
      // Fallback: spawn the staged native binary directly if channel is unavailable.
      try {
        await Process.start(
          stagedExe.path,
          ['--np-apply-update', jobFile.path],
          workingDirectory: payloadDir.path,
          mode: ProcessStartMode.detached,
        );
      } catch (e2) {
        launchError = '$e / $e2';
      }
    }

    if (launchError != null) {
      try {
        await stageDir.delete(recursive: true);
      } catch (_) {}
      return UpdateInstallResult(
        status: 'error',
        message: '无法启动 Windows 原生更新器（$launchError）。已保留校验通过的安装包，可点击「仅打开更新包目录」手动覆盖。',
      );
    }

    // 4. Handshake: confirm native C++ updater actually started and is waiting for our PID
    //    BEFORE calling exit(0), so the app never silently vanishes if blocked by AV.
    var updaterStarted = false;
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      try {
        if (await logFile.exists()) {
          final content = await logFile.readAsString(encoding: const Utf8Codec(allowMalformed: true));
          if (content.contains('Native Win32 updater started.')) {
            updaterStarted = true;
            break;
          }
          if (content.contains('STATUS=FAILED:')) {
            break;
          }
        }
      } catch (_) {}
    }

    if (!updaterStarted) {
      try {
        await logFile.writeAsString(
          '[${DateTime.now().toIso8601String()}] STATUS=FAILED: 原生更新进程未能启动（可能被安全软件拦截），已保留安装包未退出\r\n',
          encoding: utf8,
          flush: true,
        );
      } catch (_) {}
      try {
        await stageDir.delete(recursive: true);
      } catch (_) {}
      return const UpdateInstallResult(
        status: 'error',
        message: '原生更新进程未能启动（可能被安全软件拦截）。已保留下载好的更新包，可点击「仅打开更新包目录」关闭程序后手动覆盖。',
      );
    }

    Timer(const Duration(milliseconds: 200), () => exit(0));
    return const UpdateInstallResult(
      status: 'restarting',
      message: '已复验 SHA-256，原生更新器已就绪，正在替换文件并重启（失败自动回滚）…',
    );
  }
}

class _SingleDigestSink implements Sink<Digest> {
  _SingleDigestSink(this._onValue);
  final void Function(Digest) _onValue;

  @override
  void add(Digest data) => _onValue(data);

  @override
  void close() {}
}

class _BoundedBytesSink implements Sink<List<int>> {
  _BoundedBytesSink(this.maxBytes);
  final int maxBytes;
  final BytesBuilder _builder = BytesBuilder(copy: false);

  @override
  void add(List<int> data) {
    if (_builder.length + data.length > maxBytes) {
      throw const FormatException('解压后的响应体积超过安全上限');
    }
    _builder.add(data);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _builder.takeBytes();
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/oui_database.dart';
import '../models/batch3_models.dart';
import '../utils/platform_info.dart';
import '../utils/system_parsers.dart';
import '../utils/wifi_math.dart';

/// Unified Wi-Fi link & scanner service backed by the native
/// `com.cnxin.netpulse/wifi` MethodChannel (Windows WLAN API, macOS CoreWLAN,
/// Android WifiManager, iOS sandbox notice) with safe CLI fallbacks on desktop.
class WifiService {
  static const MethodChannel channel = MethodChannel('com.cnxin.netpulse/wifi');

  static Future<WifiInfo> getCurrentWifi() async {
    if (PlatformInfo.isWeb) {
      return const WifiInfo(
        note: 'Web 浏览器沙盒不支持读取或扫描 Wi-Fi 信息，请在 Windows / macOS / Android 端使用。',
      );
    }

    try {
      final raw = await channel.invokeMethod<dynamic>('getCurrentWifi');
      if (raw is Map) {
        return _mapToWifiInfo(raw);
      }
    } on MissingPluginException {
      // Fall through to desktop CLI fallback below.
    } on PlatformException catch (e) {
      return WifiInfo(note: '读取 Wi-Fi 信息失败：${e.message ?? e.code}');
    } catch (_) {}

    if (PlatformInfo.isIOS) {
      return const WifiInfo(
        note: 'iOS 系统沙盒限制：苹果未向普通应用开放周边 Wi-Fi 扫描、信道与 RSSI 接口，请在 Android / Windows / macOS 端使用。',
      );
    }
    if (PlatformInfo.isAndroid) {
      return const WifiInfo(note: 'Android 原生 Wi-Fi 通道不可用。');
    }
    return _fallbackCurrentWifi();
  }

  static Future<WifiScanResult> scanNetworks({String? currentBssid}) async {
    final now = DateTime.now();
    if (PlatformInfo.isWeb) {
      return WifiScanResult(
        networks: const [],
        scannedAt: now,
        supported: false,
        note: 'Web 端不支持扫描周边 Wi-Fi，请在 Windows / macOS / Android 端使用。',
      );
    }

    final normCurrent = _normalizeMac(currentBssid);
    try {
      final raw = await channel.invokeMethod<dynamic>('scanWifi');
      if (raw is Map) {
        return _mapToScanResult(raw, normCurrent: normCurrent);
      }
    } on MissingPluginException {
      // Fall through to desktop CLI fallback below.
    } on PlatformException catch (e) {
      return WifiScanResult(
        networks: const [],
        scannedAt: now,
        note: '扫描 Wi-Fi 失败：${e.message ?? e.code}',
      );
    } catch (_) {}

    if (PlatformInfo.isIOS) {
      return WifiScanResult(
        networks: const [],
        scannedAt: now,
        supported: false,
        note: 'iOS 系统沙盒限制：苹果未向普通/无签名应用开放周边 Wi-Fi 扫描与信道接口，请在 Android / Windows / macOS 端使用。',
      );
    }
    if (PlatformInfo.isAndroid) {
      return WifiScanResult(
        networks: const [],
        scannedAt: now,
        note: 'Android 原生 Wi-Fi 通道不可用。',
      );
    }
    return _fallbackScanNetworks(normCurrent: normCurrent);
  }

  static Future<bool> requestLocationPermission() async {
    if (PlatformInfo.isWeb || PlatformInfo.isWindows || PlatformInfo.isLinux) {
      return false;
    }
    try {
      final res = await channel.invokeMethod<dynamic>('requestPermission');
      return res == true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> openLocationSettings() async {
    if (PlatformInfo.isAndroid) {
      try {
        await channel.invokeMethod<dynamic>('openLocationSettings');
      } catch (_) {}
      return;
    }
    if (PlatformInfo.isWindows) {
      await launchUrl(Uri.parse('ms-settings:privacy-location'));
      return;
    }
    if (PlatformInfo.isMacOS) {
      await launchUrl(
        Uri.parse('x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices'),
      );
    }
  }

  static WifiInfo _mapToWifiInfo(Map<dynamic, dynamic> raw) {
    final supported = raw['supported'] != false;
    final connected = raw['connected'] != false;
    final needsLoc = raw['needsLocationPermission'] == true;
    final ssidRaw = _cleanStr(raw['ssid']);
    final isRedacted = raw['isRedacted'] == true || ssidRaw == '<redacted>' || ssidRaw == '<unknown ssid>';
    final ssid = isRedacted ? null : ssidRaw;
    final bssid = _normalizeMac(_cleanStr(raw['bssid']));
    final rssi = _asInt(raw['rssiDbm']);
    final noise = _asInt(raw['noiseDbm']);
    final sigPct = _asInt(raw['signalPercent']);
    final freqRaw = _asInt(raw['frequencyMhz']);
    var chNum = _asInt(raw['channelNumber']) ?? _asInt(raw['channel']);
    final chStr = _cleanStr(raw['channel']);
    chNum ??= WifiMath.parseChannelNumber(chStr);
    var widthMhz = _asInt(raw['channelWidthMhz']) ?? WifiMath.parseChannelWidth(chStr);
    int? freqMhz = freqRaw != null && freqRaw > 0
        ? (freqRaw >= 100000 ? (freqRaw / 1000).round() : freqRaw)
        : null;
    if (freqMhz != null && chNum == null) {
      chNum = WifiMath.frequencyToChannel(freqMhz).channel;
    }
    final band = WifiMath.normalizeBand(
      _cleanStr(raw['band']) ?? chStr,
      channel: chNum,
      freqMhz: freqMhz,
    );
    if (freqMhz == null && chNum != null && band != '未知') {
      freqMhz = WifiMath.channelToFrequency(chNum, band);
    }
    final chDisplay = chStr != null && chStr.contains('MHz')
        ? chStr
        : (chNum != null
            ? 'CH $chNum${band != '未知' ? ' ($band' : ''}${widthMhz != null ? (band != '未知' ? ', ${widthMhz}MHz)' : ' (${widthMhz}MHz)') : (band != '未知' ? ')' : '')}'
            : chStr);

    String? note = _translateNativeNote(_cleanStr(raw['note']), _cleanStr(raw['errorCode']));
    if (!supported) {
      note ??= '当前系统不支持读取 Wi-Fi 链路与信道信息。';
    } else if (needsLoc && note == null) {
      if (PlatformInfo.isWindows) {
        note = 'Windows 11 24H2+ 需在「设置 → 隐私和安全性 → 位置」开启定位与桌面应用访问权限才能读取 Wi-Fi 详情。';
      } else if (PlatformInfo.isMacOS) {
        note = 'macOS 未授予定位权限时系统会隐藏 SSID 与 BSSID，其余信道、频宽与信号指标已正常读取。';
      } else if (PlatformInfo.isAndroid) {
        note = 'Android 需授予定位权限才能读取当前 SSID、BSSID 及扫描周边 Wi-Fi。';
      }
    } else if (!connected && rssi == null && chNum == null && note == null) {
      note = '未检测到活跃的 Wi-Fi 连接（可能正在使用有线网络或未开启 WLAN）。';
    }

    return WifiInfo(
      ssid: ssid,
      bssid: bssid,
      signalPercent: sigPct,
      rssiDbm: rssi,
      noiseDbm: noise,
      channel: chDisplay,
      channelNumber: chNum,
      channelWidthMhz: widthMhz,
      frequencyMhz: freqMhz,
      band: band == '未知' ? null : band,
      phyMode: _cleanStr(raw['phyMode']),
      rxRateMbps: _cleanRate(raw['rxRateMbps']),
      txRateMbps: _cleanRate(raw['txRateMbps']),
      security: _formatSecurity(_cleanStr(raw['security'])),
      interfaceName: _cleanStr(raw['interfaceName']),
      countryCode: _cleanStr(raw['countryCode']),
      source: _cleanStr(raw['source']),
      needsLocationPermission: needsLoc,
      isRedacted: isRedacted && connected,
      note: note,
      sampledAt: DateTime.now(),
    );
  }

  static WifiScanResult _mapToScanResult(
    Map<dynamic, dynamic> raw, {
    String? normCurrent,
  }) {
    final supported = raw['supported'] != false;
    final needsLoc = raw['needsLocationPermission'] == true;
    final locDisabled = raw['locationServiceDisabled'] == true;
    final throttled = raw['isThrottled'] == true;
    final source = _cleanStr(raw['source']);
    final currentFromNative = _normalizeMac(_cleanStr(raw['currentBssid'])) ?? normCurrent;
    final items = (raw['networks'] as List<dynamic>? ?? const []);
    final out = <WifiNetwork>[];

    for (final item in items) {
      if (item is! Map) continue;
      final ssidRaw = _cleanStr(item['ssid']);
      final isRedacted = item['isRedacted'] == true || ssidRaw == '<redacted>';
      final isHidden = !isRedacted && (item['isHidden'] == true || ssidRaw == null || ssidRaw.isEmpty);
      final bssid = _normalizeMac(_cleanStr(item['bssid']));
      final rssi = _asInt(item['rssiDbm']);
      final noise = _asInt(item['noiseDbm']);
      final sigPct = _asInt(item['signalPercent']);
      final freqRaw = _asInt(item['frequencyMhz']);
      int? freqMhz = freqRaw != null && freqRaw > 0
          ? (freqRaw >= 100000 ? (freqRaw / 1000).round() : freqRaw)
          : null;
      var chNum = _asInt(item['channelNumber']) ?? _asInt(item['channel']);
      if (freqMhz != null && chNum == null) {
        chNum = WifiMath.frequencyToChannel(freqMhz).channel;
      }
      final band = WifiMath.normalizeBand(
        _cleanStr(item['band']),
        channel: chNum,
        freqMhz: freqMhz,
      );
      if (freqMhz == null && chNum != null && band != '未知') {
        freqMhz = WifiMath.channelToFrequency(chNum, band);
      }
      final widthMhz = _asInt(item['channelWidthMhz']) ?? 20;
      final isCurrent = item['isCurrent'] == true ||
          (currentFromNative != null && bssid != null && bssid == currentFromNative);
      out.add(WifiNetwork(
        ssid: (isRedacted || isHidden) ? null : ssidRaw,
        bssid: bssid,
        rssiDbm: rssi,
        noiseDbm: noise,
        signalPercent: sigPct,
        channel: chNum,
        channelWidthMhz: widthMhz.clamp(20, 320),
        frequencyMhz: freqMhz,
        band: band,
        phyMode: _cleanStr(item['phyMode']),
        security: _formatSecurity(_cleanStr(item['security'])),
        vendor: bssid != null ? lookupOuiVendor(bssid) : null,
        isCurrent: isCurrent,
        isHidden: isHidden,
        isRedacted: isRedacted,
      ));
    }

    out.sort((a, b) => b.effectiveRssiDbm.compareTo(a.effectiveRssiDbm));

    String? note = _translateNativeNote(_cleanStr(raw['note']), _cleanStr(raw['errorCode']));
    if (locDisabled && note == null) {
      note = '系统位置服务（定位开关）未开启，Android 要求开启后才能扫描周边 Wi-Fi 列表。';
    } else if (needsLoc && note == null) {
      if (PlatformInfo.isWindows) {
        note = 'Windows 11 24H2+ 需在「设置 → 隐私和安全性 → 位置」开启定位与桌面应用访问权限才能扫描周边 Wi-Fi。';
      } else if (PlatformInfo.isMacOS) {
        note = out.isEmpty
            ? 'macOS 未授予定位权限，无法显示周边 Wi-Fi 名称与 BSSID。'
            : 'macOS 未授予定位权限，已展示真实信道、频宽与信号强度；授予定位后可显示 SSID / BSSID。';
      } else if (PlatformInfo.isAndroid) {
        note = '需要授予定位权限才能扫描周边 Wi-Fi 热点与信道。';
      }
    } else if (throttled && note == null) {
      note = '已返回系统缓存扫描结果（Android 前台限制每 2 分钟最多主动触发 4 次扫描）。';
    }

    return WifiScanResult(
      networks: out,
      scannedAt: DateTime.now(),
      source: source,
      note: note,
      needsLocationPermission: needsLoc,
      locationServiceDisabled: locDisabled,
      isThrottled: throttled,
      supported: supported,
    );
  }

  static Future<WifiInfo> _fallbackCurrentWifi() async {
    try {
      if (PlatformInfo.isWindows) {
        final res = await Process.run(
          'cmd',
          ['/c', 'chcp 65001>nul & netsh wlan show interfaces'],
          stdoutEncoding: const Utf8Codec(allowMalformed: true),
          stderrEncoding: const Utf8Codec(allowMalformed: true),
        ).timeout(const Duration(seconds: 4));
        final out = res.stdout.toString();
        final parsed = SystemParsers.parseWindowsWlan(out);
        if (parsed != null) return parsed;
        if (out.toLowerCase().contains('location') || out.contains('位置权限')) {
          return const WifiInfo(
            needsLocationPermission: true,
            source: 'netsh',
            note: 'Windows 11 24H2+ 需开启定位权限以读取 Wi-Fi 链路信息。',
          );
        }
        return const WifiInfo(source: 'netsh', note: '未检测到活跃的 Wi-Fi 连接');
      }
      if (PlatformInfo.isMacOS) {
        final res = await Process.run(
          '/usr/sbin/system_profiler',
          ['SPAirPortDataType', '-detailLevel', 'basic'],
          stdoutEncoding: const Utf8Codec(allowMalformed: true),
          stderrEncoding: const Utf8Codec(allowMalformed: true),
        ).timeout(const Duration(seconds: 6));
        return SystemParsers.parseMacAirport(res.stdout.toString()) ??
            const WifiInfo(source: 'system_profiler', note: '未检测到活跃的 Wi-Fi 连接（可能正在使用有线网络）');
      }
      if (PlatformInfo.isLinux) {
        final scan = await _fallbackScanNetworks();
        for (final n in scan.networks) {
          if (n.isCurrent) {
            return WifiInfo(
              ssid: n.ssid,
              bssid: n.bssid,
              signalPercent: n.signalPercent,
              rssiDbm: n.rssiDbm,
              channel: n.channel != null ? 'CH ${n.channel}' : null,
              channelNumber: n.channel,
              channelWidthMhz: n.channelWidthMhz,
              frequencyMhz: n.frequencyMhz,
              band: n.band == '未知' ? null : n.band,
              security: n.security,
              source: 'nmcli',
              sampledAt: DateTime.now(),
            );
          }
        }
        return const WifiInfo(source: 'nmcli', note: '未检测到活跃的 Wi-Fi 连接');
      }
    } catch (e) {
      return WifiInfo(note: '读取 Wi-Fi 信息失败：$e');
    }
    return const WifiInfo(note: '未检测到活跃的 Wi-Fi 连接');
  }

  static Future<WifiScanResult> _fallbackScanNetworks({String? normCurrent}) async {
    final now = DateTime.now();
    try {
      if (PlatformInfo.isWindows) {
        final res = await Process.run(
          'cmd',
          ['/c', 'chcp 65001>nul & netsh wlan show networks mode=bssid'],
          stdoutEncoding: const Utf8Codec(allowMalformed: true),
          stderrEncoding: const Utf8Codec(allowMalformed: true),
        ).timeout(const Duration(seconds: 5));
        final out = res.stdout.toString();
        final list = SystemParsers.parseWindowsWlanScan(out, currentBssid: normCurrent);
        final needsLoc = list.isEmpty &&
            (out.toLowerCase().contains('location') || out.contains('位置权限'));
        return WifiScanResult(
          networks: _enrichAndSort(list),
          scannedAt: now,
          source: 'netsh',
          needsLocationPermission: needsLoc,
          note: needsLoc ? 'Windows 11 24H2+ 需在「设置 → 隐私和安全性 → 位置」开启定位权限后才能扫描周边 Wi-Fi。' : null,
        );
      }
      if (PlatformInfo.isMacOS) {
        final res = await Process.run(
          '/usr/sbin/system_profiler',
          ['SPAirPortDataType'],
          stdoutEncoding: const Utf8Codec(allowMalformed: true),
          stderrEncoding: const Utf8Codec(allowMalformed: true),
        ).timeout(const Duration(seconds: 8));
        final list = SystemParsers.parseMacAirportScan(res.stdout.toString());
        final anyRedacted = list.any((n) => n.isRedacted);
        return WifiScanResult(
          networks: _enrichAndSort(list),
          scannedAt: now,
          source: 'system_profiler',
          needsLocationPermission: anyRedacted,
          note: anyRedacted
              ? 'macOS 未授予定位权限，已展示真实信道、频宽与信号强度；授予定位后可显示 SSID / BSSID。'
              : null,
        );
      }
      if (PlatformInfo.isLinux) {
        final res = await Process.run(
          'nmcli',
          ['-t', '-f', 'active,ssid,bssid,signal,chan,freq,security', 'dev', 'wifi', 'list'],
          stdoutEncoding: const Utf8Codec(allowMalformed: true),
          stderrEncoding: const Utf8Codec(allowMalformed: true),
        ).timeout(const Duration(seconds: 5));
        final list = SystemParsers.parseNmcliWifiScan(res.stdout.toString());
        return WifiScanResult(
          networks: _enrichAndSort(list),
          scannedAt: now,
          source: 'nmcli',
        );
      }
    } catch (e) {
      return WifiScanResult(networks: const [], scannedAt: now, note: '扫描周边 Wi-Fi 失败：$e');
    }
    return WifiScanResult(networks: const [], scannedAt: now, note: '当前平台暂不支持扫描周边 Wi-Fi');
  }

  static List<WifiNetwork> _enrichAndSort(List<WifiNetwork> list) {
    final enriched = list
        .map((n) => n.vendor == null && n.bssid != null
            ? n.copyWith(vendor: lookupOuiVendor(n.bssid!))
            : n)
        .toList()
      ..sort((a, b) => b.effectiveRssiDbm.compareTo(a.effectiveRssiDbm));
    return enriched;
  }

  static String? _translateNativeNote(String? raw, String? errorCode) {
    switch (errorCode) {
      case 'service_not_active':
        return 'Windows WLAN AutoConfig (WlanSvc) 服务未运行，请在系统「服务」中启动或确认设备具备无线网卡。';
      case 'no_interface':
        return '未检测到可用的无线网卡（Wi-Fi 适配器可能已禁用或本机无 Wi-Fi 硬件）。';
      case 'access_denied':
        return null; // Handled via needsLocationPermission localized hint.
      case 'ios_sandbox':
        return 'iOS 系统沙盒限制：苹果未向普通/无签名应用开放周边 Wi-Fi 扫描、信道与 RSSI 接口，请在 Android / Windows / macOS 端使用。';
      case 'wifi_disabled':
        return '设备 Wi-Fi 开关未开启，请开启 WLAN 后重试。';
      case 'location_disabled':
        return '系统位置服务未开启，请在系统设置中打开定位开关后重试。';
      default:
        return raw;
    }
  }

  static String? _formatSecurity(String? raw) {
    if (raw == null) return null;
    final lower = raw.toLowerCase();
    if (lower == 'open' || lower == 'none') return '开放';
    return raw;
  }

  static String? _cleanStr(dynamic v) {
    if (v == null) return null;
    final s = v.toString().trim();
    return s.isEmpty ? null : s;
  }

  static String? _cleanRate(dynamic v) {
    if (v == null) return null;
    if (v is num) {
      if (v <= 0) return null;
      return v % 1 == 0 ? '${v.toInt()}' : v.toStringAsFixed(1);
    }
    return _cleanStr(v);
  }

  static int? _asInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.round();
    if (v is String) return int.tryParse(v.trim());
    return null;
  }

  @visibleForTesting
  static String? normalizeMac(String? raw) => _normalizeMac(raw);

  static String? _normalizeMac(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final s = raw.trim().replaceAll('-', ':').toUpperCase();
    if (s == '00:00:00:00:00:00' || s == '02:00:00:00:00:00') return null;
    return RegExp(r'^([0-9A-F]{2}:){5}[0-9A-F]{2}$').hasMatch(s) ? s : null;
  }
}

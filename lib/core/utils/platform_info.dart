import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;

/// Centralized platform identity and OS sandbox capability flags.
class PlatformInfo {
  static bool get isWeb => kIsWeb;
  static bool get isWindows => !kIsWeb && Platform.isWindows;
  static bool get isMacOS => !kIsWeb && Platform.isMacOS;
  static bool get isLinux => !kIsWeb && Platform.isLinux;
  static bool get isAndroid => !kIsWeb && Platform.isAndroid;
  static bool get isIOS => !kIsWeb && Platform.isIOS;

  static bool get isDesktop => isWindows || isMacOS || isLinux;
  static bool get isMobile => isAndroid || isIOS;

  static String get label {
    if (isWindows) return 'Windows 桌面端';
    if (isMacOS) return 'macOS 桌面端';
    if (isLinux) return 'Linux 桌面端';
    if (isAndroid) return 'Android 移动端';
    if (isIOS) return 'iOS 移动端';
    return 'Web';
  }

  static String get permissionSummary {
    if (isWindows) return '标准权限 · 免管理员运行';
    if (isMacOS) return '标准权限 · 非特权 ICMP';
    if (isLinux) return '标准权限 · 只读路由';
    if (isAndroid) return '免 root · 受限字段自动降级';
    if (isIOS) return '本地网络沙盒模式';
    return '浏览器受限模式';
  }

  static String get shortcutHint => isMacOS ? '⌘K' : 'Ctrl K';

  /// Android 11+ and iOS hide other LAN devices' MAC addresses without root.
  static bool get canReadLanMac => isDesktop;

  /// iOS sandbox prevents reading the full routing table.
  static bool get canReadFullRoutes => isDesktop || isAndroid;

  /// Desktop platforms expose full listening sockets + owning PID/process.
  static bool get canReadListeningPorts => isDesktop;

  /// System `ping` subprocess is available on desktop and Android.
  static bool get canRunPingProcess => isDesktop || isAndroid;

  /// ICMP ping is supported via system `ping` or the native ICMP channel (iOS).
  static bool get canPing => !isWeb;
}

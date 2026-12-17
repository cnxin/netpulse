import 'package:flutter/foundation.dart';

enum RateUnit { bps, kbps, mbps, gbps, bytePerSec, kbPerSec, mbPerSec, gbPerSec }

extension RateUnitMeta on RateUnit {
  String get label => switch (this) {
        RateUnit.bps => 'bps',
        RateUnit.kbps => 'Kbps',
        RateUnit.mbps => 'Mbps',
        RateUnit.gbps => 'Gbps',
        RateUnit.bytePerSec => 'B/s',
        RateUnit.kbPerSec => 'KB/s',
        RateUnit.mbPerSec => 'MB/s',
        RateUnit.gbPerSec => 'GB/s',
      };

  bool get isBits => switch (this) {
        RateUnit.bps || RateUnit.kbps || RateUnit.mbps || RateUnit.gbps => true,
        _ => false,
      };
}

enum SizeUnit { kb, mb, gb, tb }

extension SizeUnitMeta on SizeUnit {
  String get label => switch (this) {
        SizeUnit.kb => 'KB',
        SizeUnit.mb => 'MB',
        SizeUnit.gb => 'GB',
        SizeUnit.tb => 'TB',
      };

  double bytesMultiplier(bool binary) {
    final k = binary ? 1024.0 : 1000.0;
    return switch (this) {
      SizeUnit.kb => k,
      SizeUnit.mb => k * k,
      SizeUnit.gb => k * k * k,
      SizeUnit.tb => k * k * k * k,
    };
  }
}

@immutable
class MtuPreset {
  const MtuPreset({
    required this.name,
    required this.overhead,
    required this.note,
  });

  final String name;
  final int overhead;
  final String note;

  int mtuFor(int baseMtu) => (baseMtu - overhead).clamp(576, 9000);
  int mssV4For(int baseMtu) => (mtuFor(baseMtu) - 40).clamp(536, 8960);
  int mssV6For(int baseMtu) => (mtuFor(baseMtu) - 60).clamp(1220, 8940);
}

class BandwidthMath {
  static double _unitToBpsFactor(RateUnit unit, bool binary) {
    final k = binary ? 1024.0 : 1000.0;
    return switch (unit) {
      RateUnit.bps => 1.0,
      RateUnit.kbps => 1000.0,
      RateUnit.mbps => 1e6,
      RateUnit.gbps => 1e9,
      RateUnit.bytePerSec => 8.0,
      RateUnit.kbPerSec => 8.0 * k,
      RateUnit.mbPerSec => 8.0 * k * k,
      RateUnit.gbPerSec => 8.0 * k * k * k,
    };
  }

  static double convertRate(
    double value,
    RateUnit from,
    RateUnit to, {
    bool binaryBytes = true,
  }) {
    final bps = value * _unitToBpsFactor(from, binaryBytes);
    return bps / _unitToBpsFactor(to, binaryBytes);
  }

  /// Returns estimated transfer duration in seconds (or null if bandwidth <= 0).
  static double? transferSeconds({
    required double fileSize,
    required SizeUnit sizeUnit,
    required double bandwidth,
    required RateUnit rateUnit,
    double efficiency = 0.92,
    bool binaryBytes = true,
  }) {
    if (fileSize < 0 || bandwidth <= 0 || efficiency <= 0) return null;
    final bytes = fileSize * sizeUnit.bytesMultiplier(binaryBytes);
    final bytesPerSec = convertRate(bandwidth, rateUnit, RateUnit.bytePerSec, binaryBytes: binaryBytes) *
        efficiency.clamp(0.1, 1.0);
    if (bytesPerSec <= 0) return null;
    return bytes / bytesPerSec;
  }

  static String formatDuration(double seconds) {
    if (seconds < 1) return '${(seconds * 1000).round()} ms';
    final total = seconds.round();
    final d = total ~/ 86400;
    final h = (total % 86400) ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final parts = <String>[];
    if (d > 0) parts.add('$d 天');
    if (h > 0) parts.add('$h 小时');
    if (m > 0) parts.add('$m 分');
    if (s > 0 || parts.isEmpty) parts.add('$s 秒');
    return parts.join(' ');
  }

  static String formatSpeed(double bytesPerSec) {
    if (bytesPerSec < 1024) return '${bytesPerSec.toStringAsFixed(0)} B/s';
    if (bytesPerSec < 1024 * 1024) return '${(bytesPerSec / 1024).toStringAsFixed(1)} KB/s';
    if (bytesPerSec < 1024 * 1024 * 1024) {
      return '${(bytesPerSec / (1024 * 1024)).toStringAsFixed(2)} MB/s';
    }
    return '${(bytesPerSec / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB/s';
  }

  static const List<MtuPreset> mtuPresets = [
    MtuPreset(name: '标准以太网 (Ethernet)', overhead: 0, note: '默认链路 MTU'),
    MtuPreset(name: '802.1Q VLAN', overhead: 4, note: '4 字节 VLAN Tag'),
    MtuPreset(name: 'PPPoE 宽带拨号', overhead: 8, note: '6B PPPoE + 2B PPP'),
    MtuPreset(name: 'GRE 隧道', overhead: 24, note: '20B IP + 4B GRE'),
    MtuPreset(name: 'VXLAN', overhead: 50, note: '外层 UDP + VXLAN + 内层以太网'),
    MtuPreset(name: 'WireGuard (IPv4 外层)', overhead: 80, note: '20B IPv4 + 8B UDP + 52B WG'),
    MtuPreset(name: 'WireGuard (IPv6 外层)', overhead: 100, note: '40B IPv6 + 8B UDP + 52B WG'),
    MtuPreset(name: 'OpenVPN (UDP)', overhead: 88, note: '典型 AES-GCM 封装开销'),
    MtuPreset(name: 'IPsec / L2TP', overhead: 100, note: '建议将 MTU 下调至 1400 左右'),
  ];
}

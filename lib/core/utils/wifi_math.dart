import 'dart:math' as math;

import '../models/batch3_models.dart';

/// Wi-Fi frequency / channel / band conversions and channel congestion scoring.
class WifiMath {
  static const List<int> channels24 = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14];
  static const List<int> nonOverlap24 = [1, 6, 11];
  static const List<int> preferred5 = [36, 40, 44, 48, 149, 153, 157, 161, 165];
  static const List<int> all5Ticks = [36, 48, 52, 64, 100, 116, 132, 149, 165];
  static const List<int> psc6 = [
    5, 21, 37, 53, 69, 85, 101, 117, 133, 149, 165, 181, 197, 213, 229,
  ];

  /// Converts a center/primary frequency in MHz (or kHz if >= 100000) to `(channel, band)`.
  static ({int? channel, String band}) frequencyToChannel(int rawFreq) {
    final freq = rawFreq >= 100000 ? (rawFreq / 1000).round() : rawFreq;
    if (freq == 2484) return (channel: 14, band: '2.4 GHz');
    if (freq >= 2412 && freq <= 2472) {
      return (channel: (freq - 2407) ~/ 5, band: '2.4 GHz');
    }
    if (freq >= 5160 && freq <= 5895) {
      return (channel: (freq - 5000) ~/ 5, band: '5 GHz');
    }
    if (freq == 5935) return (channel: 2, band: '6 GHz');
    if (freq >= 5955 && freq <= 7115) {
      return (channel: (freq - 5950) ~/ 5, band: '6 GHz');
    }
    return (channel: null, band: '未知');
  }

  /// Converts `(channel, band)` back to primary center frequency in MHz.
  static int? channelToFrequency(int channel, String band) {
    if (band == '2.4 GHz') {
      if (channel == 14) return 2484;
      if (channel >= 1 && channel <= 13) return 2407 + channel * 5;
      return null;
    }
    if (band == '5 GHz') {
      if (channel >= 32 && channel <= 179) return 5000 + channel * 5;
      return null;
    }
    if (band == '6 GHz') {
      if (channel == 2) return 5935;
      if (channel >= 1 && channel <= 233) return 5950 + channel * 5;
      return null;
    }
    return null;
  }

  /// Extracts the numeric channel from strings like `40 (5GHz, 160MHz)`, `CH 149`, or `6`.
  static int? parseChannelNumber(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final m = RegExp(r'\b(\d{1,3})\b').firstMatch(raw);
    if (m == null) return null;
    final v = int.tryParse(m.group(1)!);
    if (v == null || v <= 0 || v > 233) return null;
    return v;
  }

  /// Extracts channel width in MHz (20/40/80/160/320) from strings like `40 (5GHz, 160MHz)`.
  static int? parseChannelWidth(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final m = RegExp(r'(320|160|80|40|20)\s*MHz', caseSensitive: false).firstMatch(raw);
    return m != null ? int.tryParse(m.group(1)!) : null;
  }

  /// Normalizes a band label into `2.4 GHz`, `5 GHz`, `6 GHz`, or `未知`.
  static String normalizeBand(String? raw, {int? channel, int? freqMhz}) {
    if (freqMhz != null && freqMhz > 0) {
      final fromFreq = frequencyToChannel(freqMhz).band;
      if (fromFreq != '未知') return fromFreq;
    }
    if (raw != null && raw.isNotEmpty) {
      final lower = raw.trim().toLowerCase();
      if (RegExp(r'(^|[^0-9.])6\s*g(?:hz)?\b').hasMatch(lower) || lower == '6') {
        return '6 GHz';
      }
      if (RegExp(r'(^|[^0-9.])5\s*g(?:hz)?\b').hasMatch(lower) || lower == '5') {
        return '5 GHz';
      }
      if (RegExp(r'(^|[^0-9.])2(?:\.4)?\s*g(?:hz)?\b').hasMatch(lower) ||
          lower == '2.4' ||
          lower == '2') {
        return '2.4 GHz';
      }
    }
    if (channel != null) {
      if (channel >= 1 && channel <= 14) return '2.4 GHz';
      if (channel >= 32 && channel <= 179) return '5 GHz';
    }
    return '未知';
  }

  /// Computes signal quality 0..100 from RSSI dBm.
  static int rssiToPercent(int rssiDbm) {
    if (rssiDbm >= -50) return 100;
    if (rssiDbm <= -100) return 0;
    return ((rssiDbm + 100) * 2).clamp(0, 100);
  }

  /// Approximate RSSI dBm from 0..100 quality percentage.
  static int percentToRssi(int percent) {
    return ((percent.clamp(0, 100) / 2.0) - 100.0).round();
  }

  /// Recommends the least-congested non-overlapping channel for [band], excluding the user's
  /// currently connected AP when scoring neighbor interference so it doesn't penalize itself.
  static ({int? channel, String reason, Map<int, double> scores}) recommendChannel(
    List<WifiNetwork> networks,
    String band,
  ) {
    final candidates = switch (band) {
      '2.4 GHz' => nonOverlap24,
      '5 GHz' => preferred5,
      '6 GHz' => psc6,
      _ => const <int>[],
    };
    if (candidates.isEmpty) {
      return (channel: null, reason: '暂不支持该频段的信道推荐', scores: const {});
    }

    final sameBand = networks.where((n) => n.band == band && n.channel != null).toList();
    final neighbors = sameBand.where((n) => !n.isCurrent).toList();
    final evalSet = neighbors.isEmpty ? sameBand : neighbors;
    final scores = <int, double>{};

    for (final ch in candidates) {
      final fA = channelToFrequency(ch, band);
      if (fA == null) continue;
      var score = 0.0;
      const candHalfWidth = 10.0; // 20 MHz baseline reference
      for (final ap in evalSet) {
        final fB = ap.frequencyMhz ?? channelToFrequency(ap.channel!, band);
        if (fB == null) continue;
        final apHalfWidth = math.max(10.0, ap.channelWidthMhz / 2.0);
        // On 2.4 GHz 802.11 DSSS/OFDM spans ~22 MHz; use 11 MHz half-width for overlap check.
        final reach = band == '2.4 GHz' ? (candHalfWidth + apHalfWidth + 1.0) : (candHalfWidth + apHalfWidth);
        final dist = (fA - fB).abs().toDouble();
        if (dist >= reach) continue;
        final overlap = 1.0 - (dist / reach);
        final weight = (ap.effectiveRssiDbm + 100).clamp(5, 75).toDouble();
        score += weight * overlap;
      }
      scores[ch] = score;
    }

    int? bestCh;
    var bestScore = double.infinity;
    for (final e in scores.entries) {
      if (e.value < bestScore) {
        bestScore = e.value;
        bestCh = e.key;
      }
    }
    if (bestCh == null) {
      return (channel: null, reason: '暂无可评估信道', scores: scores);
    }
    final poolNote = neighbors.isEmpty && sameBand.isNotEmpty ? '（仅检测到当前热点）' : '（已排除当前连接热点）';
    final scopeNote = switch (band) {
      '2.4 GHz' => '在 1 / 6 / 11 非重叠信道中对比',
      '5 GHz' => '在非 DFS 常用信道 36–48 / 149–165 中对比',
      _ => '在 6 GHz 优先发现信道 (PSC) 中对比',
    };
    final level = bestScore <= 1
        ? '几乎无邻频/同频干扰'
        : (bestScore < 45 ? '干扰较低' : (bestScore < 100 ? '存在中度干扰，仍是相对最优' : '周边较拥挤，已是相对最优'));
    return (
      channel: bestCh,
      reason: '$scopeNote，$level$poolNote',
      scores: scores,
    );
  }
}

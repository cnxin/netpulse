import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../data/oui_database.dart';
import '../models/batch3_models.dart';
import 'formatters.dart';
import 'wifi_math.dart';

enum WifiIssueSeverity { high, medium, info }

@immutable
class WifiApTag {
  const WifiApTag({
    required this.label,
    required this.severity,
  });

  final String label;
  final WifiIssueSeverity severity;
}

/// One physical AP aggregated from multiple VAPs (same radio) and optionally
/// co-located dual-band radios (e.g. 2.4 GHz + 5 GHz on the exact same chassis).
@immutable
class WifiPhysicalApGroup {
  const WifiPhysicalApGroup({
    required this.apKey,
    required this.displayName,
    required this.baseMacDisplay,
    required this.vaps,
    required this.bands,
    required this.tags,
    required this.summary,
    this.vendor,
    this.estimatedRateLabel,
    this.isDualBandMerged = false,
  });

  final String apKey;
  final String displayName;
  final String? baseMacDisplay;
  final String? vendor;
  final List<WifiNetwork> vaps;
  final List<String> bands;
  final String? estimatedRateLabel;
  final List<WifiApTag> tags;
  final String summary;
  final bool isDualBandMerged;

  WifiNetwork get primary => vaps.first;
  int get bestRssiDbm => primary.effectiveRssiDbm;
  int get bestQualityPercent => primary.qualityPercent;
  bool get isCurrent => vaps.any((v) => v.isCurrent);
  bool get hasMultiVap => vaps.length > 1;
  bool get hasHighOrMediumIssue =>
      tags.any((t) => t.severity == WifiIssueSeverity.high || t.severity == WifiIssueSeverity.medium);
}

/// Roaming comparison group aggregating all APs broadcasting the same SSID.
@immutable
class WifiSsidRoamingGroup {
  const WifiSsidRoamingGroup({
    required this.ssid,
    required this.aps,
    required this.physicalApCount,
    required this.rssiSpreadDb,
    required this.hasCoChannelConflict,
    required this.hasPhyMismatch,
    required this.hasWidthMismatch,
    required this.hasOpenSecurity,
    this.phyMismatchDetail,
    this.widthMismatchDetail,
  });

  final String ssid;
  final List<WifiNetwork> aps;
  final int physicalApCount;
  final int rssiSpreadDb;
  final bool hasCoChannelConflict;
  final bool hasPhyMismatch;
  final bool hasWidthMismatch;
  final bool hasOpenSecurity;
  final String? phyMismatchDetail;
  final String? widthMismatchDetail;

  int get bestRssiDbm => aps.first.effectiveRssiDbm;
  bool get isRoamingCluster => physicalApCount > 1;
  bool get hasWarning => hasCoChannelConflict || hasPhyMismatch || hasWidthMismatch;
}

@immutable
class WifiDiagnosticIssue {
  const WifiDiagnosticIssue({
    required this.id,
    required this.severity,
    required this.category,
    required this.title,
    required this.detail,
    required this.recommendation,
    this.affectedApKeys = const [],
    this.affectedSsids = const [],
    this.affectedSummaryLines = const [],
    this.jumpMode,
    this.jumpBand,
    this.jumpLabel,
  });

  final String id;
  final WifiIssueSeverity severity;
  final String category;
  final String title;
  final String detail;
  final String recommendation;
  final List<String> affectedApKeys;
  final List<String> affectedSsids;
  final List<String> affectedSummaryLines;

  /// `'ap'` | `'ssid'` | `'channel'`
  final String? jumpMode;

  /// `'all'` | `'2.4 GHz'` | `'5 GHz'` | `'6 GHz'`
  final String? jumpBand;
  final String? jumpLabel;
}

@immutable
class WifiVendorCliHint {
  const WifiVendorCliHint({
    required this.vendor,
    required this.apCount,
    required this.title,
    required this.commands,
  });

  final String vendor;
  final int apCount;
  final String title;
  final String commands;
}

@immutable
class WifiHealthReport {
  const WifiHealthReport({
    required this.score,
    required this.headline,
    required this.physicalAps,
    required this.ssidGroups,
    required this.issues,
    required this.vendorHints,
    required this.totalBssids,
    this.recommended5Channel,
    this.recommended24Channel,
  });

  final int score;
  final String headline;
  final List<WifiPhysicalApGroup> physicalAps;
  final List<WifiSsidRoamingGroup> ssidGroups;
  final List<WifiDiagnosticIssue> issues;
  final List<WifiVendorCliHint> vendorHints;
  final int totalBssids;
  final int? recommended5Channel;
  final int? recommended24Channel;

  int get highCount => issues.where((i) => i.severity == WifiIssueSeverity.high).length;
  int get mediumCount => issues.where((i) => i.severity == WifiIssueSeverity.medium).length;
  int get infoCount => issues.where((i) => i.severity == WifiIssueSeverity.info).length;
  bool get hasActionableIssues => highCount > 0 || mediumCount > 0;

  String get compactSubtitle {
    if (issues.isEmpty) {
      return '周边 ${physicalAps.length} 台物理 AP 信道与漫游配置整体健康';
    }
    return issues.take(3).map((i) => i.category).toSet().join(' · ');
  }

  /// Generates a clean Markdown diagnostics report that respects [privacyMode].
  String toMarkdownReport({bool privacyMode = false}) {
    final buf = StringBuffer()
      ..writeln('# NetPulse Wi-Fi 射频健康体检报告')
      ..writeln()
      ..writeln('- **健康评分**：$score / 100（$headline）')
      ..writeln('- **扫描概览**：${physicalAps.length} 台物理 AP（共 $totalBssids 个 BSSID）')
      ..writeln('- **发现问题**：高优 $highCount 项 · 中优 $mediumCount 项 · 提示 $infoCount 项');
    if (recommended5Channel != null) {
      buf.writeln('- **推荐 5 GHz 信道**：CH $recommended5Channel');
    }
    if (recommended24Channel != null) {
      buf.writeln('- **推荐 2.4 GHz 信道**：CH $recommended24Channel');
    }
    buf.writeln();

    if (issues.isNotEmpty) {
      buf.writeln('## 诊断发现');
      for (final issue in issues) {
        final sev = switch (issue.severity) {
          WifiIssueSeverity.high => '高优',
          WifiIssueSeverity.medium => '中优',
          WifiIssueSeverity.info => '提示',
        };
        buf
          ..writeln('### [$sev · ${issue.category}] ${issue.title}')
          ..writeln(issue.detail)
          ..writeln('- **优化建议**：${issue.recommendation}')
          ..writeln();
      }
    }

    if (physicalAps.isNotEmpty) {
      buf
        ..writeln('## 物理 AP 聚合清单')
        ..writeln('| AP | 厂商 | 频段/信道 | 协议 | 最强信号 | 广播 SSID (VAP) |')
        ..writeln('| :--- | :--- | :--- | :--- | :--- | :--- |');
      for (final ap in physicalAps) {
        final p = ap.primary;
        final ch = p.channel != null ? 'CH ${p.channel} (${p.channelWidthMhz}MHz)' : '—';
        final vaps = ap.vaps
            .map((v) => v.bssid != null
                ? '${v.displaySsid} (${maskMac(v.bssid!, privacyMode)})'
                : v.displaySsid)
            .join(', ');
        buf.writeln(
          '| ${ap.displayName} | ${ap.vendor ?? '未知'} | ${ap.bands.map(_shortBand).join('+')} $ch | ${WifiAnalyzer.shortPhyLabel(p.phyMode) ?? '—'} | ${ap.bestRssiDbm} dBm | $vaps |',
        );
      }
    }
    return buf.toString().trimRight();
  }

  static String _shortBand(String band) => switch (band) {
        '2.4 GHz' => '2.4G',
        '5 GHz' => '5G',
        '6 GHz' => '6G',
        _ => band,
      };
}

class _RadioCluster {
  _RadioCluster({
    required this.radioKey,
    required this.band,
    required this.channel,
    required this.widthMhz,
    required this.prefix5,
    required this.lastByteUpper,
    required this.vaps,
  });

  final String radioKey;
  final String band;
  final int? channel;
  final int widthMhz;
  final String? prefix5;
  final int? lastByteUpper;
  final List<WifiNetwork> vaps;

  int get bestRssi => vaps.map((v) => v.effectiveRssiDbm).reduce(math.max);
}

class _MutableAp {
  _MutableAp({
    required this.apKey,
    required this.baseMacDisplay,
    required this.vendor,
    required this.clusters,
    required this.isDualBandMerged,
  });

  final String apKey;
  final String? baseMacDisplay;
  final String? vendor;
  final List<_RadioCluster> clusters;
  final bool isDualBandMerged;

  late String displayName;
  final List<WifiApTag> tags = [];
  final List<String> notes = [];

  List<WifiNetwork> get allVaps {
    final all = clusters.expand((c) => c.vaps).toList()
      ..sort((a, b) => b.effectiveRssiDbm.compareTo(a.effectiveRssiDbm));
    return all;
  }

  int get bestRssi => allVaps.first.effectiveRssiDbm;
}

/// Physical AP aggregation, roaming comparison, PHY speed estimation, and
/// automated RF health diagnostics for NetPulse Wi-Fi Scan & Analysis.
class WifiAnalyzer {
  static WifiHealthReport analyze(List<WifiNetwork> rawNetworks) {
    if (rawNetworks.isEmpty) {
      return const WifiHealthReport(
        score: 100,
        headline: '暂无扫描样本',
        physicalAps: [],
        ssidGroups: [],
        issues: [],
        vendorHints: [],
        totalBssids: 0,
      );
    }

    // Ensure vendor is resolved with the latest OUI table even for mocked/cached inputs.
    final networks = rawNetworks.map((n) {
      if ((n.vendor == null || n.vendor!.isEmpty) && n.bssid != null) {
        final v = lookupOuiVendor(n.bssid);
        if (v != null) return n.copyWith(vendor: v);
      }
      return n;
    }).toList();

    // ── Pass 1: Aggregate same-radio multi-VAPs ───────────────────────────
    final radioGroups = <String, List<WifiNetwork>>{};
    final metaByKey = <String, ({String? prefix5, int? lastUpper, String? baseDisplay})>{};

    for (var i = 0; i < networks.length; i++) {
      final n = networks[i];
      final bytes = _parseMacBytes(n.bssid);
      final bandKey = n.band;
      final chKey = n.channel?.toString() ?? 'x';

      if (bytes != null) {
        final prefix5 = _formatPrefix5(bytes);
        final lastUpper = bytes[5] & 0xF0;
        final upperHex = (lastUpper >> 4).toRadixString(16).toUpperCase();
        // Check if another already-seen radio shares bytes[1..5] (Byte-0 VAP allocation,
        // common on UniFi/Qualcomm/MediaTek where only byte 0's U/L nibble increments).
        String? matchedByte0Key;
        if ((bytes[0] & 0x01) == 0) {
          final tail5 = bytes.sublist(1).map(_hex2).join(':');
          for (final entry in radioGroups.entries) {
            final sample = entry.value.first;
            if (sample.band != n.band || sample.channel != n.channel) continue;
            final sb = _parseMacBytes(sample.bssid);
            if (sb == null || (sb[0] & 0x01) != 0) continue;
            final sTail5 = sb.sublist(1).map(_hex2).join(':');
            if (sTail5 == tail5 && (sb[0] & 0x0D) == (bytes[0] & 0x0D)) {
              matchedByte0Key = entry.key;
              break;
            }
          }
        }

        final key = matchedByte0Key ?? '$prefix5:${upperHex}x|$bandKey|$chKey';
        radioGroups.putIfAbsent(key, () => []).add(n);
        metaByKey.putIfAbsent(
          key,
          () => (
            prefix5: prefix5,
            lastUpper: lastUpper,
            baseDisplay: '$prefix5:${upperHex}x',
          ),
        );
      } else {
        final fallback = 'no_mac_${n.displaySsid}_${bandKey}_${chKey}_$i';
        radioGroups[fallback] = [n];
        metaByKey[fallback] = (prefix5: null, lastUpper: null, baseDisplay: null);
      }
    }

    final radioClusters = <_RadioCluster>[];
    for (final entry in radioGroups.entries) {
      final vaps = List<WifiNetwork>.from(entry.value)
        ..sort((a, b) => b.effectiveRssiDbm.compareTo(a.effectiveRssiDbm));
      final meta = metaByKey[entry.key]!;
      final primary = vaps.first;
      radioClusters.add(_RadioCluster(
        radioKey: entry.key,
        band: primary.band,
        channel: primary.channel,
        widthMhz: vaps.map((v) => v.channelWidthMhz).reduce(math.max),
        prefix5: meta.prefix5,
        lastByteUpper: meta.lastUpper,
        vaps: vaps,
      ));
    }
    radioClusters.sort((a, b) => b.bestRssi.compareTo(a.bestRssi));

    // ── Pass 2: Merge co-located dual-band radios (e.g. 2.4G :0x + 5G :1x) ─
    final usedCluster = List<bool>.filled(radioClusters.length, false);
    final mutableAps = <_MutableAp>[];

    for (var i = 0; i < radioClusters.length; i++) {
      if (usedCluster[i]) continue;
      usedCluster[i] = true;
      final base = radioClusters[i];
      final merged = <_RadioCluster>[base];
      final usedBands = <String>{base.band};

      if (base.prefix5 != null && base.lastByteUpper != null) {
        for (var j = i + 1; j < radioClusters.length; j++) {
          if (usedCluster[j]) continue;
          final cand = radioClusters[j];
          if (cand.prefix5 != base.prefix5 || cand.lastByteUpper == null) continue;
          if (usedBands.contains(cand.band)) continue; // Never merge two same-band APs.
          if ((cand.lastByteUpper! - base.lastByteUpper!).abs() > 0x20) continue;
          if ((cand.bestRssi - base.bestRssi).abs() > 16) continue;
          usedCluster[j] = true;
          merged.add(cand);
          usedBands.add(cand.band);
        }
      }

      final isDual = merged.length > 1;
      final allVaps = merged.expand((c) => c.vaps).toList()
        ..sort((a, b) => b.effectiveRssiDbm.compareTo(a.effectiveRssiDbm));
      final vendor = allVaps.map((v) => v.vendor).firstWhere((v) => v != null && v.isNotEmpty, orElse: () => null);
      final baseDisplay = base.prefix5 != null
          ? (isDual
              ? '${base.prefix5}:xx'
              : '${base.prefix5}:${(base.lastByteUpper! >> 4).toRadixString(16).toUpperCase()}x')
          : allVaps.first.bssid;
      final apKey = baseDisplay != null
          ? (isDual ? '$baseDisplay|dual' : '$baseDisplay|${base.band}|${base.channel ?? 'x'}')
          : base.radioKey;

      mutableAps.add(_MutableAp(
        apKey: apKey,
        baseMacDisplay: baseDisplay,
        vendor: vendor,
        clusters: merged,
        isDualBandMerged: isDual,
      ));
    }

    mutableAps.sort((a, b) => b.bestRssi.compareTo(a.bestRssi));

    // Assign friendly vendor-numbered AP names (e.g. "H3C AP #1", "H3C AP #2").
    final vendorSeq = <String, int>{};
    for (final ap in mutableAps) {
      final labelBase = (ap.vendor != null && ap.vendor != '随机 / 本地 MAC')
          ? ap.vendor!
          : (ap.allVaps.first.isHidden || ap.allVaps.first.isRedacted
              ? '未知 AP'
              : ap.allVaps.first.displaySsid);
      final n = (vendorSeq[labelBase] ?? 0) + 1;
      vendorSeq[labelBase] = n;
      ap.displayName = ap.vendor != null && ap.vendor != '随机 / 本地 MAC'
          ? '$labelBase AP #$n'
          : (n > 1 ? '$labelBase #$n' : labelBase);
    }

    // Lookup map: network identity -> owning physical AP
    final apByNet = Map<WifiNetwork, _MutableAp>.identity();
    for (final ap in mutableAps) {
      for (final c in ap.clusters) {
        for (final v in c.vaps) {
          apByNet[v] = ap;
        }
      }
    }

    final rec5 = WifiMath.recommendChannel(networks, '5 GHz');
    final rec24 = WifiMath.recommendChannel(networks, '2.4 GHz');
    final issues = <WifiDiagnosticIssue>[];
    var score = 100;

    // ── Diagnostic 1: Co-channel & spectrum overlap across DISTINCT APs ───
    for (final band in const ['5 GHz', '6 GHz', '2.4 GHz']) {
      final slices = <({_MutableAp ap, _RadioCluster cluster, int freqMhz})>[];
      for (final ap in mutableAps) {
        for (final c in ap.clusters) {
          if (c.band != band || c.channel == null) continue;
          final f = c.vaps.first.frequencyMhz ?? WifiMath.channelToFrequency(c.channel!, band);
          if (f == null) continue;
          slices.add((ap: ap, cluster: c, freqMhz: f));
        }
      }
      if (slices.length < 2) continue;

      // Build overlap connected components among distinct physical APs (RSSI >= -85 dBm).
      final activeSlices = slices.where((s) => s.cluster.bestRssi >= -85).toList();
      final visited = <int>{};
      for (var i = 0; i < activeSlices.length; i++) {
        if (visited.contains(i)) continue;
        final comp = <int>[i];
        visited.add(i);
        var queuePos = 0;
        var maxOverlapMhz = 0;
        while (queuePos < comp.length) {
          final cur = activeSlices[comp[queuePos++]];
          for (var j = 0; j < activeSlices.length; j++) {
            if (visited.contains(j)) continue;
            final other = activeSlices[j];
            if (identical(cur.ap, other.ap)) continue;
            final ov = _overlapMhz(
              cur.freqMhz,
              cur.cluster.widthMhz,
              other.freqMhz,
              other.cluster.widthMhz,
              band,
            );
            // On 2.4G only flag co-channel here (non-standard ACI is reported separately below).
            final shouldLink = band == '2.4 GHz'
                ? (cur.cluster.channel == other.cluster.channel && ov > 0)
                : (ov >= 20);
            if (shouldLink) {
              visited.add(j);
              comp.add(j);
              if (ov > maxOverlapMhz) maxOverlapMhz = ov;
            }
          }
        }
        if (comp.length < 2) continue;

        final involved = comp.map((idx) => activeSlices[idx]).toList()
          ..sort((a, b) => b.cluster.bestRssi.compareTo(a.cluster.bestRssi));
        final chSet = involved.map((e) => e.cluster.channel!).toSet().toList()..sort();
        final chLabel = chSet.map((c) => 'CH $c').join('/');
        final isHighBand = band == '5 GHz' || band == '6 GHz';

        // On 2.4G, 2 APs sharing CH 1/6/11 with one weaker than -75 dBm is mild;
        // >= 3 APs or 2 strong APs (both >= -72 dBm) deserves medium warning.
        final isSevere24 = band == '2.4 GHz' &&
            (involved.length >= 3 || involved.where((e) => e.cluster.bestRssi >= -72).length >= 2);
        if (band == '2.4 GHz' && !isSevere24) {
          for (final e in involved) {
            e.ap.notes.add('2.4G 标准信道 CH ${e.cluster.channel} 当前与周边共 ${involved.length} 台设备共享，干扰可控。');
          }
          continue;
        }

        final severity = isHighBand ? WifiIssueSeverity.high : WifiIssueSeverity.medium;
        score -= isHighBand ? 14 : 8;

        final recCh = band == '5 GHz' ? rec5.channel : (band == '2.4 GHz' ? rec24.channel : null);
        final recText = isHighBand
            ? (recCh != null
                ? '建议在 AC 上将相邻 AP 错开至互不重叠的空闲信道（推荐 CH $recCh），高密办公场景统一收窄为 40MHz 通常更稳。'
                : '建议开启 AC RRM 自动信道调优，并将高密区频宽统一为 40MHz。')
            : (recCh != null
                ? '建议把部分 2.4G AP 调整至干扰更低的非重叠信道 CH $recCh，并适当调低 2.4G 发射功率。'
                : '建议仅使用 CH 1 / 6 / 11 并适当调低 2.4G 发射功率。');

        for (final e in involved) {
          _addUniqueTag(
            e.ap.tags,
            WifiApTag(label: '同频 CH ${e.cluster.channel}', severity: severity),
          );
          final peers = involved.where((o) => !identical(o.ap, e.ap)).map((o) => o.ap.displayName).join('、');
          e.ap.notes.add('与 $peers 在 $chLabel 存在约 ${maxOverlapMhz}MHz 频谱重叠，繁忙时易引发同频退避与重传。');
        }

        issues.add(WifiDiagnosticIssue(
          id: 'cochannel_${band}_${chSet.join("_")}',
          severity: severity,
          category: '同频冲突',
          title: '${involved.length} 台 ${WifiHealthReport._shortBand(band)} AP 同占 $chLabel${maxOverlapMhz > 0 ? '（重叠 ${maxOverlapMhz}MHz）' : ''}',
          detail:
              '检测到 ${involved.length} 台不同物理 AP 在 $band 频段存在频谱重叠：${involved.map((e) => '${e.ap.displayName}（CH ${e.cluster.channel} · ${e.cluster.widthMhz}MHz · ${e.cluster.bestRssi} dBm）').join(' 与 ')}。',
          recommendation: recText,
          affectedApKeys: involved.map((e) => e.ap.apKey).toList(),
          affectedSsids: involved.expand((e) => e.cluster.vaps.map((v) => v.displaySsid)).toSet().toList(),
          affectedSummaryLines: involved
              .map((e) =>
                  '${e.ap.displayName} (${e.ap.baseMacDisplay ?? '—'}) · CH ${e.cluster.channel} · ${e.cluster.widthMhz}MHz · ${e.cluster.bestRssi} dBm')
              .toList(),
          jumpMode: 'ap',
          jumpBand: band,
          jumpLabel: '在列表中定位',
        ));
      }
    }

    // ── Diagnostic 2: SSID Roaming Consistency (PHY / Width mismatch) ─────
    final bySsid = <String, List<WifiNetwork>>{};
    for (final n in networks) {
      if (n.isHidden || n.isRedacted || n.ssid == null || n.ssid!.trim().isEmpty) continue;
      bySsid.putIfAbsent(n.ssid!, () => []).add(n);
    }

    final ssidGroups = <WifiSsidRoamingGroup>[];
    for (final entry in bySsid.entries) {
      final ssid = entry.key;
      final aps = List<WifiNetwork>.from(entry.value)
        ..sort((a, b) => b.effectiveRssiDbm.compareTo(a.effectiveRssiDbm));
      final distinctApKeys = aps.map((n) => apByNet[n]!.apKey).toSet();
      final spread = aps.first.effectiveRssiDbm - aps.last.effectiveRssiDbm;

      var hasCoChannel = false;
      var hasPhyMismatch = false;
      var hasWidthMismatch = false;
      String? phyMismatchDetail;
      String? widthMismatchDetail;
      final affectedMismatchAps = <_MutableAp>{};

      for (final band in const ['5 GHz', '6 GHz', '2.4 GHz']) {
        final sameBand = aps.where((a) => a.band == band).toList();
        final bandApKeys = sameBand.map((a) => apByNet[a]!.apKey).toSet();
        if (bandApKeys.length < 2) continue;

        // Check co-channel among distinct APs for this SSID
        for (var i = 0; i < sameBand.length; i++) {
          for (var j = i + 1; j < sameBand.length; j++) {
            final apA = apByNet[sameBand[i]]!;
            final apB = apByNet[sameBand[j]]!;
            if (identical(apA, apB)) continue;
            if (sameBand[i].channel != null && sameBand[i].channel == sameBand[j].channel) {
              hasCoChannel = true;
            }
          }
        }

        // Check PHY generation mismatch on same band
        final gens = sameBand.map((a) => shortPhyLabel(a.phyMode)).whereType<String>().toSet();
        if (gens.length > 1) {
          hasPhyMismatch = true;
          final sortedGens = gens.toList()..sort();
          phyMismatchDetail ??= '${WifiHealthReport._shortBand(band)} 混布 ${sortedGens.join(' / ')}';
          for (final a in sameBand) {
            affectedMismatchAps.add(apByNet[a]!);
          }
        }

        // Check channel width mismatch on 5G/6G
        if (band != '2.4 GHz') {
          final widths = sameBand.map((a) => a.channelWidthMhz).toSet();
          if (widths.length > 1) {
            hasWidthMismatch = true;
            final sortedW = widths.toList()..sort();
            widthMismatchDetail ??= '${WifiHealthReport._shortBand(band)} 频宽 ${sortedW.map((w) => '${w}MHz').join(' vs ')}';
            for (final a in sameBand) {
              affectedMismatchAps.add(apByNet[a]!);
            }
          }
        }
      }

      ssidGroups.add(WifiSsidRoamingGroup(
        ssid: ssid,
        aps: aps,
        physicalApCount: distinctApKeys.length,
        rssiSpreadDb: spread,
        hasCoChannelConflict: hasCoChannel,
        hasPhyMismatch: hasPhyMismatch,
        hasWidthMismatch: hasWidthMismatch,
        hasOpenSecurity: aps.any((a) => a.isOpen),
        phyMismatchDetail: phyMismatchDetail,
        widthMismatchDetail: widthMismatchDetail,
      ));

      if (hasPhyMismatch || hasWidthMismatch) {
        score -= 10;
        final parts = <String>[
          ?phyMismatchDetail,
          ?widthMismatchDetail,
        ];
        final fiveG = aps.where((a) => a.band == '5 GHz').toList();
        final sampleList = fiveG.length >= 2 ? fiveG : aps;
        final near = sampleList.first;
        final far = sampleList.last;
        final delta = near.effectiveRssiDbm - far.effectiveRssiDbm;
        final nearPhy = shortPhyLabel(near.phyMode) ?? '未知协议';
        final farPhy = shortPhyLabel(far.phyMode) ?? '未知协议';

        // Tag any 5G AP stuck on Wi-Fi 4 (11n) inside a mixed SSID
        for (final n in fiveG) {
          if (shortPhyLabel(n.phyMode) == 'Wi-Fi 4') {
            final ap = apByNet[n]!;
            _addUniqueTag(ap.tags, const WifiApTag(label: '5G 仅 11n', severity: WifiIssueSeverity.medium));
            ap.notes.add('5G 射频仅广播 Wi-Fi 4 (802.11n)，而同 SSID 其他 AP 已启用更高代际协议，建议核对硬件型号或 AC 射频模板。');
          }
        }

        issues.add(WifiDiagnosticIssue(
          id: 'roaming_$ssid',
          severity: WifiIssueSeverity.medium,
          category: '漫游代差',
          title: '$ssid 存在 ${parts.join('、')}',
          detail:
              '同名漫游 SSID「$ssid」下共检测到 ${distinctApKeys.length} 台物理 AP。近端 ${apByNet[near]!.displayName} 为 $nearPhy · ${near.channelWidthMhz}MHz（${near.effectiveRssiDbm} dBm），较远 ${apByNet[far]!.displayName} 为 $farPhy · ${far.channelWidthMhz}MHz（${far.effectiveRssiDbm} dBm），相差 $delta dB，终端易优先粘连在近端较慢的射频上。',
          recommendation: '在无线控制器（AC）核对两台 AP 的硬件型号与所属 ap-group 射频模板，确认是否新老 AP 混布或个别模板关闭了 11ac / 11ax。',
          affectedApKeys: affectedMismatchAps.map((a) => a.apKey).toList(),
          affectedSsids: [ssid],
          affectedSummaryLines: sampleList
              .map((n) =>
                  '${apByNet[n]!.displayName} · ${n.bandShort} CH ${n.channel ?? '—'} · ${n.channelWidthMhz}MHz · ${shortPhyLabel(n.phyMode) ?? '—'} · ${n.effectiveRssiDbm} dBm')
              .toList(),
          jumpMode: 'ssid',
          jumpBand: 'all',
          jumpLabel: '切至漫游对比',
        ));
      }
    }

    ssidGroups.sort((a, b) {
      final c = b.physicalApCount.compareTo(a.physicalApCount);
      if (c != 0) return c;
      return b.bestRssiDbm.compareTo(a.bestRssiDbm);
    });

    // ── Diagnostic 3: 2.4 GHz Non-Standard Overlapping Channels (ACI) ─────
    final nonStd24 = <({_MutableAp ap, _RadioCluster cluster})>[];
    for (final ap in mutableAps) {
      for (final c in ap.clusters) {
        if (c.band == '2.4 GHz' &&
            c.channel != null &&
            !WifiMath.nonOverlap24.contains(c.channel!) &&
            c.bestRssi >= -85) {
          nonStd24.add((ap: ap, cluster: c));
          _addUniqueTag(ap.tags, WifiApTag(label: '非标 CH ${c.channel}', severity: WifiIssueSeverity.medium));
          ap.notes.add('2.4GHz 工作在非标准信道 CH ${c.channel}，会同时对相邻的 1 / 6 / 11 信道造成邻频串扰（ACI）。');
        }
      }
    }
    if (nonStd24.isNotEmpty) {
      score -= 6;
      final chs = nonStd24.map((e) => 'CH ${e.cluster.channel}').toSet().join('、');
      issues.add(WifiDiagnosticIssue(
        id: 'aci_24_${nonStd24.map((e) => e.cluster.channel).join("_")}',
        severity: WifiIssueSeverity.medium,
        category: '邻频干扰',
        title: '2.4G 检测到 ${nonStd24.length} 台 AP 使用非标准信道（$chs）',
        detail:
            '${nonStd24.map((e) => '${e.ap.displayName}（${e.cluster.vaps.first.displaySsid}，CH ${e.cluster.channel}，${e.cluster.bestRssi} dBm）').join('、')} 位于 1 / 6 / 11 之外的过渡信道，频谱会同时跨压相邻信道造成底噪抬升与误码。',
        recommendation: rec24.channel != null
            ? '若属于自有设备请改为 1 / 6 / 11 非重叠信道；当前 2.4G 相对最干净的推荐信道为 CH ${rec24.channel}。'
            : '建议将自有 2.4G 热点统一固定在 CH 1 / 6 / 11。',
        affectedApKeys: nonStd24.map((e) => e.ap.apKey).toList(),
        affectedSsids: nonStd24.expand((e) => e.cluster.vaps.map((v) => v.displaySsid)).toSet().toList(),
        affectedSummaryLines: nonStd24
            .map((e) => '${e.ap.displayName} · ${e.cluster.vaps.first.displaySsid} · CH ${e.cluster.channel} · ${e.cluster.bestRssi} dBm')
            .toList(),
        jumpMode: 'ap',
        jumpBand: '2.4 GHz',
        jumpLabel: '在列表中定位',
      ));
    }

    // ── Diagnostic 4: Open (Unencrypted) Wireless Security Hint ───────────
    final openAps = mutableAps.where((ap) => ap.allVaps.any((v) => v.isOpen)).toList();
    if (openAps.isNotEmpty) {
      score -= 4;
      final openSsids = openAps
          .expand((ap) => ap.allVaps.where((v) => v.isOpen).map((v) => v.displaySsid))
          .toSet()
          .toList();
      issues.add(WifiDiagnosticIssue(
        id: 'open_security',
        severity: WifiIssueSeverity.info,
        category: '安全提示',
        title: '${openSsids.take(3).join(' / ')}${openSsids.length > 3 ? ' 等' : ''} 为开放式空口（Open）',
        detail:
            '共检测到 ${openAps.length} 台物理 AP 广播无加密开放热点（${openSsids.join('、')}）。企业网常搭配 Portal 或 MAC 认证使用，但无线空口帧本身处于明文状态。',
        recommendation: '如对内网办公无线有安全合规要求，建议办公 SSID 评估迁移至 WPA2/WPA3-Enterprise (802.1X)，仅访客网络保留开放 + Portal。',
        affectedApKeys: openAps.map((a) => a.apKey).toList(),
        affectedSsids: openSsids,
        jumpMode: 'ap',
        jumpBand: 'all',
        jumpLabel: '查看涉及 AP',
      ));
    }

    // Also annotate any 5G-only-11n standalone AP or weak-edge AP gently
    for (final ap in mutableAps) {
      final p = ap.allVaps.first;
      if (p.band == '5 GHz' && shortPhyLabel(p.phyMode) == 'Wi-Fi 4') {
        _addUniqueTag(ap.tags, const WifiApTag(label: '仅 11n', severity: WifiIssueSeverity.medium));
      }
      if (ap.bestRssi <= -79) {
        _addUniqueTag(ap.tags, const WifiApTag(label: '边缘弱信号', severity: WifiIssueSeverity.info));
      }
    }

    // Build final immutable WifiPhysicalApGroup list
    final physicalAps = mutableAps.map((ap) {
      final vaps = ap.allVaps;
      final p = vaps.first;
      final bands = ap.clusters.map((c) => c.band).toSet().toList()
        ..sort((a, b) => _bandOrder(a).compareTo(_bandOrder(b)));
      final rate = estimatePeakRate(p.phyMode, p.channelWidthMhz, p.band);

      final summaryBuf = <String>[];
      if (ap.isDualBandMerged) {
        summaryBuf.add('同 OUI 连续射频段合并双频（${bands.map(WifiHealthReport._shortBand).join(' + ')}），共 ${vaps.length} 个 VAP。');
      } else if (vaps.length > 1) {
        summaryBuf.add('同 MAC 射频块（${ap.baseMacDisplay ?? '—'}）+ 同信道 CH ${p.channel ?? '—'}，聚合为同一物理射频广播的 ${vaps.length} 个 VAP。');
      }
      if (ap.notes.isNotEmpty) {
        summaryBuf.addAll(ap.notes.toSet());
      } else {
        summaryBuf.add(
          '${p.bandShort} CH ${p.channel ?? '—'} (${p.channelWidthMhz}MHz)${rate != null ? '，理论单/双流峰值 $rate' : ''}，当前未检测到明显同频或邻频异常。',
        );
      }

      return WifiPhysicalApGroup(
        apKey: ap.apKey,
        displayName: ap.displayName,
        baseMacDisplay: ap.baseMacDisplay,
        vendor: ap.vendor,
        vaps: vaps,
        bands: bands,
        estimatedRateLabel: rate,
        tags: List.unmodifiable(ap.tags),
        summary: summaryBuf.join(' '),
        isDualBandMerged: ap.isDualBandMerged,
      );
    }).toList();

    // Build vendor-specific AC CLI troubleshoot hints for detected enterprise vendors
    final vendorHints = _buildVendorCliHints(physicalAps);

    final clampedScore = score.clamp(25, 100);
    final headline = clampedScore >= 90
        ? '无线射频环境健康，干扰较低'
        : (clampedScore >= 75
            ? '整体可用，存在少量可优化项'
            : (clampedScore >= 60 ? '整体可用，建议优化信道与射频模板' : '存在较多信道冲突或漫游隐患，建议尽快调优'));

    // Sort issues by severity: high -> medium -> info
    issues.sort((a, b) => a.severity.index.compareTo(b.severity.index));

    return WifiHealthReport(
      score: clampedScore,
      headline: headline,
      physicalAps: physicalAps,
      ssidGroups: ssidGroups,
      issues: issues,
      vendorHints: vendorHints,
      totalBssids: networks.length,
      recommended5Channel: rec5.channel,
      recommended24Channel: rec24.channel,
    );
  }

  /// Extracts concise generation tag such as `Wi-Fi 4`, `Wi-Fi 5`, `Wi-Fi 6`, `Wi-Fi 7`.
  static String? shortPhyLabel(String? phyMode) {
    if (phyMode == null || phyMode.trim().isEmpty) return null;
    final lower = phyMode.toLowerCase();
    if (lower.contains('wi-fi 7') || lower.contains('11be')) return 'Wi-Fi 7';
    if (lower.contains('wi-fi 6') || lower.contains('11ax')) return 'Wi-Fi 6';
    if (lower.contains('wi-fi 5') || lower.contains('11ac')) return 'Wi-Fi 5';
    if (lower.contains('wi-fi 4') || lower.contains('11n')) return 'Wi-Fi 4';
    if (lower.contains('11a') || lower.contains('11g') || lower.contains('11b')) return '802.11a/b/g';
    return phyMode.trim();
  }

  /// Estimates theoretical 1×1 / 2×2 PHY link speed label (e.g. `150/300M`, `433/866M`).
  static String? estimatePeakRate(String? phyMode, int widthMhz, String band) {
    final gen = shortPhyLabel(phyMode);
    if (gen == null) return null;
    switch (gen) {
      case 'Wi-Fi 7':
        if (widthMhz >= 320) return '2882/5764M';
        if (widthMhz >= 160) return '1441/2882M';
        if (widthMhz >= 80) return '720/1441M';
        if (widthMhz >= 40) return '344/688M';
        return '172/344M';
      case 'Wi-Fi 6':
        if (widthMhz >= 160) return '1201/2402M';
        if (widthMhz >= 80) return '600/1201M';
        if (widthMhz >= 40) return '287/574M';
        return '143/287M';
      case 'Wi-Fi 5':
        if (widthMhz >= 160) return '866/1733M';
        if (widthMhz >= 80) return '433/866M';
        if (widthMhz >= 40) return '200/400M';
        return '86/173M';
      case 'Wi-Fi 4':
        if (widthMhz >= 40) return '150/300M';
        return '72/144M';
      default:
        return band == '2.4 GHz' ? '54M' : '54M';
    }
  }

  static int _overlapMhz(int fA, int wA, int fB, int wB, String band) {
    final spanA = band == '2.4 GHz' ? math.max(22, wA) : math.max(20, wA);
    final spanB = band == '2.4 GHz' ? math.max(22, wB) : math.max(20, wB);
    final startA = fA - spanA / 2.0;
    final endA = fA + spanA / 2.0;
    final startB = fB - spanB / 2.0;
    final endB = fB + spanB / 2.0;
    final ov = math.min(endA, endB) - math.max(startA, startB);
    return ov > 0 ? ov.round() : 0;
  }

  static List<int>? _parseMacBytes(String? mac) {
    if (mac == null) return null;
    final hex = mac.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
    if (hex.length != 12) return null;
    final out = <int>[];
    for (var i = 0; i < 12; i += 2) {
      final v = int.tryParse(hex.substring(i, i + 2), radix: 16);
      if (v == null) return null;
      out.add(v);
    }
    return out;
  }

  static String _formatPrefix5(List<int> b) =>
      '${_hex2(b[0])}:${_hex2(b[1])}:${_hex2(b[2])}:${_hex2(b[3])}:${_hex2(b[4])}';

  static String _hex2(int v) => v.toRadixString(16).toUpperCase().padLeft(2, '0');

  static int _bandOrder(String band) => switch (band) {
        '6 GHz' => 0,
        '5 GHz' => 1,
        '2.4 GHz' => 2,
        _ => 3,
      };

  static void _addUniqueTag(List<WifiApTag> list, WifiApTag tag) {
    if (!list.any((t) => t.label == tag.label)) {
      list.add(tag);
    }
  }

  static List<WifiVendorCliHint> _buildVendorCliHints(List<WifiPhysicalApGroup> aps) {
    final counts = <String, int>{};
    for (final ap in aps) {
      final v = ap.vendor;
      if (v == null) continue;
      if (v.contains('H3C')) {
        counts['H3C'] = (counts['H3C'] ?? 0) + 1;
      } else if (v.contains('Huawei')) {
        counts['Huawei'] = (counts['Huawei'] ?? 0) + 1;
      } else if (v.contains('Cisco')) {
        counts['Cisco'] = (counts['Cisco'] ?? 0) + 1;
      } else if (v.contains('Ruijie')) {
        counts['Ruijie'] = (counts['Ruijie'] ?? 0) + 1;
      } else if (v.contains('Aruba')) {
        counts['Aruba / HPE'] = (counts['Aruba / HPE'] ?? 0) + 1;
      }
    }

    final hints = <WifiVendorCliHint>[];
    if (counts.containsKey('H3C')) {
      hints.add(WifiVendorCliHint(
        vendor: 'H3C',
        apCount: counts['H3C']!,
        title: 'H3C AC 无线核查命令',
        commands: 'display wlan ap all\n'
            'display wlan ap name <AP名称> radio\n'
            'display wlan rrm channel-info\n'
            'display wlan client ap <AP名称>',
      ));
    }
    if (counts.containsKey('Huawei')) {
      hints.add(WifiVendorCliHint(
        vendor: 'Huawei',
        apCount: counts['Huawei']!,
        title: '华为 AC 无线核查命令',
        commands: 'display ap all\n'
            'display radio all\n'
            'display vap all\n'
            'display station all',
      ));
    }
    if (counts.containsKey('Cisco')) {
      hints.add(WifiVendorCliHint(
        vendor: 'Cisco',
        apCount: counts['Cisco']!,
        title: 'Cisco WLC 无线核查命令',
        commands: 'show ap summary\n'
            'show ap dot11 5ghz summary\n'
            'show ap dot11 24ghz summary\n'
            'show wireless client summary',
      ));
    }
    if (counts.containsKey('Ruijie')) {
      hints.add(WifiVendorCliHint(
        vendor: 'Ruijie',
        apCount: counts['Ruijie']!,
        title: '锐捷 AC 无线核查命令',
        commands: 'show ap-config summary\n'
            'show ap-config running <AP名称>\n'
            'show dot11 channel\n'
            'show ac-config client',
      ));
    }
    if (counts.containsKey('Aruba / HPE')) {
      hints.add(WifiVendorCliHint(
        vendor: 'Aruba / HPE',
        apCount: counts['Aruba / HPE']!,
        title: 'Aruba 控制器无线核查命令',
        commands: 'show ap database\n'
            'show ap radio-summary\n'
            'show ap arm state\n'
            'show user-table',
      ));
    }
    return hints;
  }
}

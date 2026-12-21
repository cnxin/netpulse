import 'package:material_ui/material_ui.dart';

import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/wifi_analyzer.dart';
import '../../../core/widgets/np_components.dart';

/// Action returned when the user taps a locate / jump shortcut inside [WifiHealthPage].
@immutable
class WifiHealthJumpAction {
  const WifiHealthJumpAction({
    required this.targetTab,
    this.groupMode,
    this.bandFilter,
    this.highlightApKeys = const [],
    this.highlightSsids = const [],
    this.bannerLabel = '',
  });

  /// `'scan'` | `'channels'`
  final String targetTab;

  /// `'ap'` | `'ssid'` | `'raw'`
  final String? groupMode;

  /// `'all'` | `'2.4 GHz'` | `'5 GHz'` | `'6 GHz'`
  final String? bandFilter;
  final List<String> highlightApKeys;
  final List<String> highlightSsids;
  final String bannerLabel;
}

/// Dedicated subpage for automated Wi-Fi RF health diagnostics.
/// Opened via Navigator.push so Android system back & iOS swipe-back return
/// directly to the scan list without exiting the Wi-Fi tool.
class WifiHealthPage extends StatelessWidget {
  const WifiHealthPage({
    super.key,
    required this.report,
    this.scannedAt,
  });

  final WifiHealthReport report;
  final DateTime? scannedAt;

  NpTone _scoreTone(int score) {
    if (score >= 85) return NpTone.ok;
    if (score >= 65) return NpTone.warn;
    return NpTone.err;
  }

  NpTone _severityTone(WifiIssueSeverity sev) => switch (sev) {
        WifiIssueSeverity.high => NpTone.err,
        WifiIssueSeverity.medium => NpTone.warn,
        WifiIssueSeverity.info => NpTone.muted,
      };

  String _severityPrefix(WifiIssueSeverity sev) => switch (sev) {
        WifiIssueSeverity.high => '高优',
        WifiIssueSeverity.medium => '中优',
        WifiIssueSeverity.info => '提示',
      };

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final scoreTone = _scoreTone(report.score);
    final (scoreBg, scoreFg, scoreBorder) = toneColors(t, scoreTone);

    return Scaffold(
      backgroundColor: t.canvas,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, c) {
            final wide = c.maxWidth >= 600;
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 960),
                child: ListView(
                  padding: EdgeInsets.all(wide ? 24 : 14),
                  children: [
                    if (c.maxWidth < 820) ...[
                      Row(
                        children: [
                          Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              color: t.surface,
                              borderRadius: BorderRadius.circular(9),
                              border: Border.all(color: t.border),
                            ),
                            child: IconButton(
                              padding: EdgeInsets.zero,
                              iconSize: 18,
                              tooltip: '返回扫描列表',
                              icon: Icon(Icons.arrow_back_rounded, color: t.ink),
                              onPressed: () => Navigator.of(context).pop(),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '射频健康体检报告',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: t.ink),
                                ),
                                Text(
                                  '${report.physicalAps.length} 台物理 AP · ${report.totalBssids} BSSID${scannedAt != null ? ' · ${formatTimeHms(scannedAt!)}' : ''}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11.5, color: t.muted),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          NpGhostButton(
                            key: const Key('wifi_health_copy_report_btn'),
                            label: '复制报告',
                            icon: Icons.copy_rounded,
                            height: 32,
                            onPressed: () => copyWithToast(
                              context,
                              report.toMarkdownReport(privacyMode: ctrl.privacyMode),
                              label: '已复制 Markdown 射频体检报告',
                            ),
                          ),
                        ],
                      ),
                    ] else
                      NpPageHeader(
                        title: '射频健康体检报告',
                        subtitle:
                            '基于 ${report.physicalAps.length} 台物理 AP · ${report.totalBssids} 个 BSSID${scannedAt != null ? ' · 扫描于 ${formatTimeHms(scannedAt!)}' : ''}',
                        onBack: () => Navigator.of(context).pop(),
                        trailing: NpGhostButton(
                          key: const Key('wifi_health_copy_report_btn'),
                          label: '复制报告',
                          icon: Icons.copy_rounded,
                          height: 34,
                          onPressed: () => copyWithToast(
                            context,
                            report.toMarkdownReport(privacyMode: ctrl.privacyMode),
                            label: '已复制 Markdown 射频体检报告',
                          ),
                        ),
                      ),
                    const SizedBox(height: 14),

                    // Overall Health Score Card
                    NpCard(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Container(
                            width: 62,
                            height: 62,
                            decoration: BoxDecoration(
                              color: scoreBg,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: scoreBorder),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  '${report.score}',
                                  style: monoText(
                                    context,
                                    size: 22,
                                    weight: FontWeight.w800,
                                    color: scoreFg,
                                  ),
                                ),
                                Text(
                                  '健康分',
                                  style: TextStyle(fontSize: 10.5, color: scoreFg, fontWeight: FontWeight.w600),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  report.headline,
                                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: t.ink),
                                ),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 5,
                                  children: [
                                    if (report.highCount > 0)
                                      NpPill('${report.highCount} 项高优冲突', tone: NpTone.err, rounded: false),
                                    if (report.mediumCount > 0)
                                      NpPill('${report.mediumCount} 项漫游/频谱提示', tone: NpTone.warn, rounded: false),
                                    if (report.infoCount > 0)
                                      NpPill('${report.infoCount} 项安全提示', tone: NpTone.muted, rounded: false),
                                    if (report.issues.isEmpty)
                                      const NpPill('无冲突与配置隐患', tone: NpTone.ok, rounded: false),
                                    if (report.recommended5Channel != null)
                                      NpPill('推荐 5G CH ${report.recommended5Channel}',
                                          tone: NpTone.ok, mono: true, rounded: false),
                                    if (report.recommended24Channel != null)
                                      NpPill('推荐 2.4G CH ${report.recommended24Channel}',
                                          tone: NpTone.accent, mono: true, rounded: false),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          if (wide) ...[
                            const SizedBox(width: 10),
                            NpGhostButton(
                              label: '查看信道图谱',
                              icon: Icons.bar_chart_rounded,
                              height: 34,
                              onPressed: () => Navigator.of(context).pop(
                                WifiHealthJumpAction(
                                  targetTab: 'channels',
                                  bandFilter: report.recommended5Channel != null ? '5 GHz' : '2.4 GHz',
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (!wide) ...[
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerRight,
                        child: NpGhostButton(
                          label: '查看信道频谱图谱',
                          icon: Icons.bar_chart_rounded,
                          height: 32,
                          onPressed: () => Navigator.of(context).pop(
                            WifiHealthJumpAction(
                              targetTab: 'channels',
                              bandFilter: report.recommended5Channel != null ? '5 GHz' : '2.4 GHz',
                            ),
                          ),
                        ),
                      ),
                    ],

                    const SizedBox(height: 16),
                    if (report.issues.isEmpty)
                      NpCard(
                        child: NpEmptyState(
                          icon: Icons.verified_rounded,
                          message: '当前未发现同频重叠、漫游协议代差或 2.4G 非标信道干扰',
                          action: NpGhostButton(
                            label: '返回扫描列表',
                            onPressed: () => Navigator.of(context).pop(),
                          ),
                        ),
                      )
                    else ...[
                      NpSectionHeader(
                        title: '诊断详情与优化建议',
                        subtitle: '共 ${report.issues.length} 项分析结论，点击右侧按钮可直达对应 AP 或漫游对比视图',
                      ),
                      const SizedBox(height: 10),
                      for (var i = 0; i < report.issues.length; i++) ...[
                        _buildIssueCard(context, t, ctrl, report.issues[i]),
                        if (i < report.issues.length - 1) const SizedBox(height: 10),
                      ],
                    ],

                    if (report.vendorHints.isNotEmpty) ...[
                      const SizedBox(height: 18),
                      const NpSectionHeader(
                        title: '厂商 AC 快捷核查命令',
                        subtitle: '根据当前扫描自动识别到的企业无线厂商生成，可直接复制到控制器排查',
                      ),
                      const SizedBox(height: 10),
                      for (var i = 0; i < report.vendorHints.length; i++) ...[
                        _buildVendorHintCard(context, t, report.vendorHints[i]),
                        if (i < report.vendorHints.length - 1) const SizedBox(height: 10),
                      ],
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildIssueCard(
    BuildContext context,
    NetPulseTokens t,
    AppController ctrl,
    WifiDiagnosticIssue issue,
  ) {
    final tone = _severityTone(issue.severity);
    final (_, fg, _) = toneColors(t, tone);
    return NpCard(
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              NpPill(
                '${_severityPrefix(issue.severity)} · ${issue.category}',
                tone: tone,
                rounded: false,
              ),
              Text(
                issue.title,
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            issue.detail,
            style: TextStyle(fontSize: 12.5, height: 1.5, color: t.ink2),
          ),
          if (issue.affectedSummaryLines.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: t.surface2,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: t.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < issue.affectedSummaryLines.length; i++) ...[
                    Text(
                      ctrl.privacyMode
                          ? _maskMacsInText(issue.affectedSummaryLines[i])
                          : issue.affectedSummaryLines[i],
                      style: monoText(context, size: 11.5, color: t.ink2),
                    ),
                    if (i < issue.affectedSummaryLines.length - 1) const SizedBox(height: 4),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.tips_and_updates_outlined, size: 15, color: fg),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  issue.recommendation,
                  style: TextStyle(fontSize: 12, height: 1.45, color: t.muted),
                ),
              ),
            ],
          ),
          if (issue.jumpMode != null && issue.jumpLabel != null) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: NpGhostButton(
                key: Key('wifi_issue_jump_${issue.id}'),
                label: issue.jumpLabel!,
                icon: Icons.my_location_rounded,
                height: 30,
                onPressed: () => Navigator.of(context).pop(
                  WifiHealthJumpAction(
                    targetTab: issue.jumpMode == 'channel' ? 'channels' : 'scan',
                    groupMode: issue.jumpMode == 'channel' ? null : issue.jumpMode,
                    bandFilter: issue.jumpBand,
                    highlightApKeys: issue.affectedApKeys,
                    highlightSsids: issue.affectedSsids,
                    bannerLabel: '已定位：${issue.title}',
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildVendorHintCard(BuildContext context, NetPulseTokens t, WifiVendorCliHint hint) {
    return NpCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              NpPill('${hint.vendor} (${hint.apCount} 台)', tone: NpTone.violet, rounded: false),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  hint.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink),
                ),
              ),
              NpGhostButton(
                label: '复制命令',
                icon: Icons.copy_rounded,
                height: 30,
                onPressed: () => copyWithToast(context, hint.commands, label: '已复制 ${hint.vendor} 排查命令'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: t.surface2,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: t.border),
            ),
            child: SelectableText(
              hint.commands,
              style: monoText(context, size: 12, color: t.ink),
            ),
          ),
        ],
      ),
    );
  }

  static String _maskMacsInText(String raw) {
    return raw.replaceAllMapped(
      RegExp(r'([0-9A-Fa-f]{2}:){5}[0-9A-Fa-fXx]{2}'),
      (m) {
        final s = m.group(0)!;
        final parts = s.split(':');
        return '${parts[0]}:${parts[1]}:${parts[2]}:**:**:**';
      },
    );
  }
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/batch2_models.dart';
import '../../../core/models/site_check_models.dart';
import '../../../core/services/dns_service.dart';
import '../../../core/services/site_check_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class SiteCheckPage extends StatefulWidget {
  const SiteCheckPage({
    super.key,
    this.systemProxyLoader,
  });

  final Future<SystemProxyInfo> Function()? systemProxyLoader;

  @override
  State<SiteCheckPage> createState() => _SiteCheckPageState();
}

class _SiteCheckPageState extends State<SiteCheckPage> {
  String _proxyMode = 'system'; // system | direct | http | socks5
  final _proxyHostCtrl = TextEditingController(text: '127.0.0.1');
  final _proxyPortCtrl = TextEditingController(text: '7890');
  int _timeoutSec = 6;
  bool _showModeGuide = false;
  bool _detectingProxy = false;
  DnsProxySpec? _detectedSysProxy;

  bool _running = false;
  bool _cancelled = false;
  int _totalCount = 0;
  int _doneCount = 0;
  final Set<String> _testingIds = {};
  final Map<String, SiteCheckResult> _results = {};
  StreamSubscription<SiteCheckResult>? _sub;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshSystemProxy());
  }

  Future<void> _refreshSystemProxy() async {
    if (_detectingProxy) return;
    if (mounted) setState(() => _detectingProxy = true);
    try {
      final spec = await SiteCheckService.detectSystemProxy(
        systemProxyLoader: widget.systemProxyLoader,
      );
      if (!mounted) return;
      setState(() {
        _detectedSysProxy = spec;
        _detectingProxy = false;
      });
    } catch (_) {
      if (mounted) setState(() => _detectingProxy = false);
    }
  }

  @override
  void dispose() {
    _cancelled = true;
    _sub?.cancel();
    _proxyHostCtrl.dispose();
    _proxyPortCtrl.dispose();
    super.dispose();
  }

  int get _proxyPort => int.tryParse(_proxyPortCtrl.text.trim()) ?? 7890;

  bool _ensureReady(AppController ctrl) {
    if (ctrl.offlineMode) {
      showNotice(context, '当前处于纯离线模式，请先关闭后再进行联网连通性测试');
      return false;
    }
    if (_proxyMode == 'http' || _proxyMode == 'socks5') {
      final host = _proxyHostCtrl.text.trim();
      final port = int.tryParse(_proxyPortCtrl.text.trim());
      if (host.isEmpty || port == null || port < 1 || port > 65535) {
        showNotice(context, '请填写有效的代理地址与端口（1–65535）');
        return false;
      }
    }
    return true;
  }

  void _runTargets(AppController ctrl, List<SiteCheckTarget> targets) {
    if (targets.isEmpty) {
      showNotice(context, '当前没有可测试的站点，请先点击「添加站点」');
      return;
    }
    if (!_ensureReady(ctrl)) return;
    _sub?.cancel();
    _cancelled = false;
    setState(() {
      _running = true;
      _totalCount = targets.length;
      _doneCount = 0;
      _testingIds.addAll(targets.map((e) => e.id));
    });
    _sub = SiteCheckService.checkAll(
      targets,
      proxyMode: _proxyMode,
      proxyHost: _proxyHostCtrl.text,
      proxyPort: _proxyPort,
      timeout: Duration(seconds: _timeoutSec),
      isCancelled: () => _cancelled,
      systemProxyLoader: widget.systemProxyLoader,
    ).listen(
      (res) {
        if (!mounted) return;
        setState(() {
          _results[res.targetId] = res;
          _testingIds.remove(res.targetId);
          _doneCount++;
        });
      },
      onDone: () {
        if (!mounted) return;
        setState(() {
          _running = false;
          for (final target in targets) {
            _testingIds.remove(target.id);
          }
        });
      },
    );
  }

  Future<void> _runSingle(AppController ctrl, SiteCheckTarget target) async {
    if (!_ensureReady(ctrl)) return;
    if (_testingIds.contains(target.id)) return;
    setState(() => _testingIds.add(target.id));
    final res = await SiteCheckService.checkOne(
      target,
      proxyMode: _proxyMode,
      proxyHost: _proxyHostCtrl.text,
      proxyPort: _proxyPort,
      timeout: Duration(seconds: _timeoutSec),
      systemProxyLoader: widget.systemProxyLoader,
    );
    if (!mounted) return;
    setState(() {
      _testingIds.remove(target.id);
      _results[target.id] = res;
    });
  }

  void _stop() {
    _cancelled = true;
    _sub?.cancel();
    setState(() {
      _running = false;
      _testingIds.clear();
    });
  }

  Future<void> _openEditor(AppController ctrl, {SiteCheckTarget? existing}) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final urlCtrl = TextEditingController(text: existing?.url ?? '');
    var group = existing?.group ?? SiteCheckGroups.custom;
    String? errText;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(existing == null ? '添加自定义站点' : '编辑站点'),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: nameCtrl,
                  autofocus: existing == null,
                  decoration: const InputDecoration(
                    labelText: '站点名称',
                    hintText: '如：Perplexity / Notion / 自建服务',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: urlCtrl,
                  style: monoText(ctx, size: 12.5),
                  decoration: const InputDecoration(
                    labelText: '测试地址 URL',
                    hintText: '如：perplexity.ai 或 https://example.com/health',
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Text('所属分组', style: TextStyle(fontSize: 13, color: NetPulseTokens.of(ctx).muted)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: NpDropdown<String>(
                        value: group,
                        items: [
                          for (final g in SiteCheckGroups.ordered) (g, SiteCheckGroups.label(g)),
                        ],
                        onChanged: (v) => setDlg(() => group = v),
                      ),
                    ),
                  ],
                ),
                if (errText != null) ...[
                  const SizedBox(height: 10),
                  Text(errText!, style: TextStyle(fontSize: 12, color: NetPulseTokens.of(ctx).err)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            NpCtaButton(
              label: existing == null ? '添加' : '保存',
              height: 36,
              onPressed: () {
                final uri = SiteCheckService.normalizeUrl(urlCtrl.text);
                if (uri == null) {
                  setDlg(() => errText = '请输入有效的域名或 http/https 地址');
                  return;
                }
                final name = nameCtrl.text.trim().isEmpty ? uri.host : nameCtrl.text.trim();
                ctrl.saveSiteCheckTarget(
                  existing?.copyWith(name: name, url: uri.toString(), group: group) ??
                      SiteCheckTarget(
                        id: 'sc_custom_${DateTime.now().microsecondsSinceEpoch}',
                        name: name,
                        url: uri.toString(),
                        group: group,
                      ),
                );
                Navigator.pop(ctx);
              },
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    urlCtrl.dispose();
  }

  Future<void> _confirmReset(AppController ctrl) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('恢复默认站点列表？'),
        content: const Text('将恢复内置的 12 个常用站点，并清除自定义添加或修改的条目。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          NpCtaButton(label: '确认恢复', height: 36, onPressed: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    if (ok == true && mounted) {
      _stop();
      ctrl.resetSiteCheckTargets();
      setState(() => _results.clear());
      showNotice(context, '已恢复默认站点列表');
    }
  }

  IconData _groupIcon(String group) => switch (group) {
        SiteCheckGroups.ai => Icons.auto_awesome_outlined,
        SiteCheckGroups.global => Icons.public_rounded,
        SiteCheckGroups.cn => Icons.home_outlined,
        _ => Icons.bookmark_outline_rounded,
      };

  NpTone _groupTone(String group) => switch (group) {
        SiteCheckGroups.ai => NpTone.violet,
        SiteCheckGroups.global => NpTone.accent,
        SiteCheckGroups.cn => NpTone.ok,
        _ => NpTone.warn,
      };

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final targets = ctrl.siteCheckTargets;

    final currentResults = [
      for (final target in targets)
        if (_results.containsKey(target.id)) _results[target.id]!,
    ];
    final okCount = currentResults.where((r) => r.verdict == SiteCheckVerdict.reachable).length;
    final restrictedCount = currentResults.where((r) => r.verdict == SiteCheckVerdict.restricted).length;
    final failCount = currentResults
        .where((r) => r.verdict == SiteCheckVerdict.unreachable || r.verdict == SiteCheckVerdict.error)
        .length;
    final latencies = currentResults
        .where((r) => r.verdict == SiteCheckVerdict.reachable && r.latencyMs != null)
        .map((r) => r.latencyMs!)
        .toList();
    final avgMs = latencies.isEmpty ? null : (latencies.reduce((a, b) => a + b) / latencies.length).round();

    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 860;
        final medium = c.maxWidth >= 560;
        final cols = wide ? 3 : (medium ? 2 : 1);

        return ListView(
          padding: npPagePadding(c.maxWidth),
          children: [
            NpPageHeader(
              eyebrow: '连通与测速',
              title: '站点 / AI 连通性测试',
              subtitle: '并发检测常见 AI 与国内外服务的 HTTP 响应和延迟；点击任意卡片可单项重测，支持自定义添加',
              onBack: ctrl.closeActiveTool,
              trailing: Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  NpGhostButton(
                    key: const Key('site_check_add_btn'),
                    label: '添加站点',
                    icon: Icons.add_rounded,
                    pill: true,
                    height: 40,
                    onPressed: () => _openEditor(ctrl),
                  ),
                  NpCtaButton(
                    key: const Key('site_check_run_btn'),
                    label: _running ? '停止' : '全部测试',
                    icon: _running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                    height: 40,
                    onPressed: _running ? _stop : () => _runTargets(ctrl, targets),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),

            // Connection mode & options card
            NpCard(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 10,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: NpSegmented<String>(
                          key: const Key('site_check_proxy_mode'),
                          value: _proxyMode,
                          items: const [
                            ('system', '系统代理'),
                            ('direct', '直连 / TUN'),
                            ('http', 'HTTP 代理'),
                            ('socks5', 'SOCKS5 代理'),
                          ],
                          onChanged: (v) {
                            setState(() => _proxyMode = v);
                            if (v == 'system' || v == 'direct') {
                              unawaited(_refreshSystemProxy());
                            }
                          },
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          NpDropdown<int>(
                            value: _timeoutSec,
                            height: 34,
                            items: const [(4, '超时 4s'), (6, '超时 6s'), (10, '超时 10s')],
                            onChanged: (v) => setState(() => _timeoutSec = v),
                          ),
                          NpGhostButton(
                            label: '恢复默认',
                            height: 34,
                            onPressed: () => _confirmReset(ctrl),
                          ),
                        ],
                      ),
                    ],
                  ),
                  if (_proxyMode == 'http' || _proxyMode == 'socks5') ...[
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _proxyHostCtrl,
                            style: monoText(context, size: 13),
                            decoration: const InputDecoration(hintText: '代理地址，如 127.0.0.1'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 96,
                          child: TextField(
                            controller: _proxyPortCtrl,
                            keyboardType: TextInputType.number,
                            style: monoText(context, size: 13),
                            decoration: const InputDecoration(hintText: '端口'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _proxyMode == 'http'
                          ? 'HTTP 代理：手动走指定 HTTP/HTTPS 代理端口（常见：Clash 7890/7897 · Surge 6152 · v2rayN 10809），不受系统代理开关影响。'
                          : 'SOCKS5 代理：手动走指定 SOCKS5 端口（常见：Clash 7891 · v2rayN 10808），由代理端完成远端域名解析，可避开本机 DNS 污染。',
                      style: TextStyle(fontSize: 12, color: t.muted, height: 1.45),
                    ),
                  ] else if (_proxyMode == 'system') ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (_detectedSysProxy != null)
                          NpPill(
                            '已检测系统 ${_detectedSysProxy!.mode == 'socks5' ? 'SOCKS5' : 'HTTP'} 代理：${_detectedSysProxy!.host}:${_detectedSysProxy!.port}',
                            tone: NpTone.ok,
                            mono: true,
                            dot: true,
                          )
                        else
                          NpPill(
                            _detectingProxy ? '正在读取系统代理…' : '未检测到系统代理（将走本机网卡 / TUN）',
                            tone: NpTone.muted,
                          ),
                        InkWell(
                          onTap: _detectingProxy ? null : () => unawaited(_refreshSystemProxy()),
                          borderRadius: BorderRadius.circular(6),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                            child: Text(
                              '重新探测',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.accent),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '系统代理（推荐）：自动读取 Windows / macOS 系统代理设置，与浏览器上网路径一致；若未开系统代理则自动回退本机网卡或 VPN 的 TUN 虚拟网卡。',
                      style: TextStyle(fontSize: 12, color: t.muted, height: 1.45),
                    ),
                  ] else ...[
                    const SizedBox(height: 12),
                    Text(
                      '直连 / TUN：强制绕过系统代理，直接从本机物理网卡或 VPN 的 TUN 虚拟网卡发出请求；若 VPN 仅开启了「系统代理」而未启用 TUN，此模式下测海外站点会不通。',
                      style: TextStyle(fontSize: 12, color: t.muted, height: 1.45),
                    ),
                    if (_detectedSysProxy != null) ...[
                      const SizedBox(height: 10),
                      NpBanner(
                        key: const Key('site_check_direct_vpn_hint'),
                        tone: NpTone.warn,
                        message:
                            '检测到本机已开启系统代理（${_detectedSysProxy!.host}:${_detectedSysProxy!.port}），当前「直连 / TUN」会绕过该代理；若想测试 VPN 代理链路请切换「系统代理」。',
                        action: NpGhostButton(
                          label: '切至系统代理',
                          height: 30,
                          onPressed: () => setState(() => _proxyMode = 'system'),
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: InkWell(
                      key: const Key('site_check_mode_guide_toggle'),
                      onTap: () => setState(() => _showModeGuide = !_showModeGuide),
                      borderRadius: BorderRadius.circular(6),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.help_outline_rounded, size: 14, color: t.accent),
                            const SizedBox(width: 4),
                            Text(
                              _showModeGuide ? '收起四种网络模式区别' : '四种网络模式有什么区别？',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.accent),
                            ),
                            Icon(
                              _showModeGuide ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                              size: 16,
                              color: t.accent,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (_showModeGuide) ...[
                    const SizedBox(height: 8),
                    Container(
                      key: const Key('site_check_mode_guide_box'),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: t.surface2,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: t.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _ModeGuideRow(
                            title: '系统代理',
                            tag: 'VPN 日常首选',
                            tone: NpTone.ok,
                            desc: '自动跟随操作系统「系统代理」开关（如 Clash / v2rayN / Surge），与浏览器实际访问路径一致；未开系统代理时自动回退直连/TUN。',
                          ),
                          Divider(height: 14, color: t.border),
                          _ModeGuideRow(
                            title: '直连 / TUN',
                            tag: '绕过系统代理',
                            tone: NpTone.warn,
                            desc: '强制跳过系统代理，仅走本机物理网卡或 VPN 的 TUN 虚拟网卡模式。用来排查裸网直连或验证 TUN 全局接管是否生效（仅开系统代理的 VPN 在此模式下无法代理流量）。',
                          ),
                          Divider(height: 14, color: t.border),
                          _ModeGuideRow(
                            title: 'HTTP 代理',
                            tag: '指定本地端口',
                            tone: NpTone.accent,
                            desc: '手动经由指定 HTTP/HTTPS 代理端口转发（如 127.0.0.1:7890），无需开启系统代理即可单独测试某条代理出站。',
                          ),
                          Divider(height: 14, color: t.border),
                          _ModeGuideRow(
                            title: 'SOCKS5 代理',
                            tag: '远端 DNS 解析',
                            tone: NpTone.violet,
                            desc: '手动经由 SOCKS5 协议端口转发（如 127.0.0.1:7891），域名直接交由代理远端解析，可排查本机 DNS 污染或劫持。',
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (_running && _totalCount > 0) ...[
                    const SizedBox(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('正在并发检测...', style: TextStyle(fontSize: 12, color: t.ink2)),
                        Text('$_doneCount / $_totalCount', style: monoText(context, size: 12, color: t.accent, weight: FontWeight.w600)),
                      ],
                    ),
                    const SizedBox(height: 6),
                    LinearProgressIndicator(
                      value: (_doneCount / _totalCount).clamp(0.0, 1.0),
                      minHeight: 5,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ],
                ],
              ),
            ),

            // Summary strip
            if (currentResults.isNotEmpty) ...[
              const SizedBox(height: 18),
              LayoutBuilder(
                builder: (context, sc) {
                  final sCols = sc.maxWidth >= 560 ? 4 : 2;
                  final w = (sc.maxWidth - (sCols - 1) * 12) / sCols;
                  return Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      SizedBox(width: w, child: _StatTile(label: '正常可达', value: '$okCount', color: t.ok)),
                      SizedBox(width: w, child: _StatTile(label: '受限 / 需验证', value: '$restrictedCount', color: t.warn)),
                      SizedBox(width: w, child: _StatTile(label: '不可达 / 异常', value: '$failCount', color: t.err)),
                      SizedBox(width: w, child: _StatTile(label: '平均延迟', value: avgMs != null ? '$avgMs ms' : '—', color: t.ink)),
                    ],
                  );
                },
              ),
            ],
            const SizedBox(height: 26),

            // Grouped site lists
            if (targets.isEmpty)
              NpCard(
                child: NpEmptyState(
                  icon: Icons.language_rounded,
                  message: '站点列表为空，可点击下方按钮添加自定义站点或恢复默认',
                  action: Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      NpCtaButton(label: '添加站点', onPressed: () => _openEditor(ctrl)),
                      NpGhostButton(label: '恢复默认', pill: true, height: 40, onPressed: () => _confirmReset(ctrl)),
                    ],
                  ),
                ),
              )
            else
              for (final g in SiteCheckGroups.ordered) ...[
                Builder(
                  builder: (context) {
                    final items = targets.where((e) => e.group == g).toList();
                    if (items.isEmpty) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 28),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          NpSectionHeader(
                            title: SiteCheckGroups.label(g),
                            icon: _groupIcon(g),
                            tone: _groupTone(g),
                            count: items.length,
                            trailing: InkWell(
                              onTap: _running ? null : () => _runTargets(ctrl, items),
                              borderRadius: BorderRadius.circular(8),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                child: Text(
                                  '仅测本组',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: _running ? t.muted : t.accent,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          GridView.builder(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: cols,
                              crossAxisSpacing: 14,
                              mainAxisSpacing: 14,
                              mainAxisExtent: 112,
                            ),
                            itemCount: items.length,
                            itemBuilder: (_, i) {
                              final item = items[i];
                              final testing = _testingIds.contains(item.id);
                              final res = _results[item.id];
                              return _SiteCard(
                                target: item,
                                testing: testing,
                                result: res,
                                onTap: () => _runSingle(ctrl, item),
                                onEdit: () => _openEditor(ctrl, existing: item),
                                onDelete: () {
                                  ctrl.deleteSiteCheckTarget(item.id);
                                  setState(() => _results.remove(item.id));
                                },
                              );
                            },
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ],
          ],
        );
      },
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({required this.label, required this.value, required this.color});
  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return NpCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      radius: 14,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 12, color: t.muted)),
          const SizedBox(height: 6),
          Text(value, style: monoText(context, size: 20, weight: FontWeight.w800, color: color)),
        ],
      ),
    );
  }
}

class _SiteCard extends StatelessWidget {
  const _SiteCard({
    required this.target,
    required this.testing,
    required this.result,
    required this.onTap,
    required this.onEdit,
    required this.onDelete,
  });

  final SiteCheckTarget target;
  final bool testing;
  final SiteCheckResult? result;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final Color statusColor;
    final String rightText;
    final String detailText;

    if (testing) {
      statusColor = t.accent;
      rightText = '检测中';
      detailText = '正在请求响应...';
    } else if (result == null) {
      statusColor = t.borderStrong;
      rightText = '—';
      detailText = '点击卡片开始检测';
    } else {
      switch (result!.verdict) {
        case SiteCheckVerdict.reachable:
          final ms = result!.latencyMs ?? 0;
          statusColor = ms > 1200 ? t.warn : t.ok;
          rightText = result!.latencyMs != null ? '${result!.latencyMs} ms' : '可达';
        case SiteCheckVerdict.restricted:
          statusColor = t.warn;
          rightText = result!.latencyMs != null ? '${result!.latencyMs} ms' : '受限';
        case SiteCheckVerdict.error:
          statusColor = t.err;
          rightText = result!.statusCode != null ? '${result!.statusCode}' : '异常';
        case SiteCheckVerdict.unreachable:
          statusColor = t.err;
          rightText = '失败';
      }
      detailText = result!.detail;
    }

    return NpCard(
      radius: 14,
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 14),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  target.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: t.ink),
                ),
              ),
              const SizedBox(width: 6),
              if (testing)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 1.8, color: t.accent),
                )
              else
                Text(
                  rightText,
                  style: monoText(
                    context,
                    size: 13,
                    weight: FontWeight.w700,
                    color: result == null ? t.muted : statusColor,
                  ),
                ),
              PopupMenuButton<String>(
                padding: EdgeInsets.zero,
                iconSize: 18,
                icon: Icon(Icons.more_vert_rounded, size: 17, color: t.muted),
                tooltip: '操作',
                constraints: const BoxConstraints(minWidth: 110),
                onSelected: (v) {
                  if (v == 'test') onTap();
                  if (v == 'edit') onEdit();
                  if (v == 'delete') onDelete();
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'test', child: Text('重新检测')),
                  PopupMenuItem(value: 'edit', child: Text('编辑站点')),
                  PopupMenuItem(value: 'delete', child: Text('删除')),
                ],
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Text(
              target.displayHost,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: monoText(context, size: 12, color: t.muted),
            ),
          ),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Text(
              detailText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: result == null ? t.muted : (result!.verdict == SiteCheckVerdict.reachable ? t.ink2 : statusColor),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModeGuideRow extends StatelessWidget {
  const _ModeGuideRow({
    required this.title,
    required this.tag,
    required this.tone,
    required this.desc,
  });

  final String title;
  final String tag;
  final NpTone tone;
  final String desc;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              title,
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: t.ink),
            ),
            NpPill(tag, tone: tone, rounded: false),
          ],
        ),
        const SizedBox(height: 3),
        Text(
          desc,
          style: TextStyle(fontSize: 12, color: t.muted, height: 1.45),
        ),
      ],
    );
  }
}

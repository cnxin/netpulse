import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/network_models.dart';
import '../../../core/models/ops_models.dart';
import '../../../core/services/ssl_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class SslPage extends StatefulWidget {
  const SslPage({super.key});

  @override
  State<SslPage> createState() => _SslPageState();
}

class _SslPageState extends State<SslPage> {
  String _tab = 'single'; // single | batch

  // Single check
  final _hostCtrl = TextEditingController(text: 'github.com');
  final _portCtrl = TextEditingController(text: '443');
  final _ipCtrl = TextEditingController();
  bool _loading = false;
  SslCertInfo? _cert;
  String? _error;

  // Batch check
  final _batchCtrl = TextEditingController(
    text: '# 每行一个：域名、域名:端口、或 域名:端口@回源IP,备注\ngithub.com\ncloudflare.com\nexample.com:443,示例站点',
  );
  int _batchConcurrency = 6;
  bool _batchRunning = false;
  bool _batchCancelled = false;
  int _batchDone = 0;
  int _batchTotal = 0;
  String _batchFilter = 'all'; // all | crit | warn | error | ok
  List<SslBatchItem> _batchItems = const [];
  StreamSubscription<({List<SslBatchItem> items, int completed, int total, bool done})>? _batchSub;

  @override
  void initState() {
    super.initState();
    _loadWatchlist();
  }

  Future<void> _loadWatchlist() async {
    final saved = await SslService.loadBatchWatchlist();
    if (mounted && saved.trim().isNotEmpty) {
      setState(() => _batchCtrl.text = saved);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    final pending = ctrl.pending;
    if (pending?.toolInput != null) {
      final raw = ctrl.consumePending()!.toolInput!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _tab = 'single';
          _hostCtrl.text = raw;
        });
        _inspect();
      });
    }
  }

  @override
  void dispose() {
    _batchCancelled = true;
    _batchSub?.cancel();
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _ipCtrl.dispose();
    _batchCtrl.dispose();
    super.dispose();
  }

  Future<void> _inspect() async {
    final ctrl = AppScope.of(context);
    if (ctrl.offlineMode) {
      showNotice(context, '当前处于纯离线模式，请先关闭');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final info = await SslService.inspect(
        rawHost: _hostCtrl.text,
        portOverride: int.tryParse(_portCtrl.text.trim()),
        connectIpOverride: _ipCtrl.text.trim().isEmpty ? null : _ipCtrl.text.trim(),
      );
      if (mounted) setState(() => _cert = info);
    } catch (e) {
      if (mounted) {
        setState(() {
          _cert = null;
          _error = '检测失败：$e';
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _startBatch(AppController ctrl) {
    if (ctrl.offlineMode) {
      showNotice(context, '当前处于纯离线模式，请先关闭');
      return;
    }
    final targets = SslService.parseBatchTargets(_batchCtrl.text);
    if (targets.isEmpty) {
      showNotice(context, '请至少输入一个有效域名或地址');
      return;
    }
    unawaited(SslService.saveBatchWatchlist(_batchCtrl.text));
    _batchCancelled = false;
    _batchSub?.cancel();
    setState(() {
      _batchRunning = true;
      _batchDone = 0;
      _batchTotal = targets.length;
    });
    _batchSub = SslService.inspectBatch(
      targets: targets,
      concurrency: _batchConcurrency,
      isCancelled: () => _batchCancelled,
    ).listen((ev) {
      if (!mounted) return;
      setState(() {
        _batchItems = ev.items;
        _batchDone = ev.completed;
        _batchTotal = ev.total;
        if (ev.done) _batchRunning = false;
      });
    }, onDone: () {
      if (mounted) setState(() => _batchRunning = false);
    });
  }

  void _stopBatch() {
    _batchCancelled = true;
    _batchSub?.cancel();
    setState(() => _batchRunning = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);

    return LayoutBuilder(
      builder: (context, box) {
        final medium = box.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: 'SSL / TLS 证书检测',
              subtitle: '单站证书有效期、信任状态与指纹检测（支持指定 IP + SNI），以及多站点批量到期巡检与报告导出',
              onBack: ctrl.closeActiveTool,
              trailing: const NpPill('联网'),
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: NpSegmented<String>(
                  value: _tab,
                  items: [
                    ('single', '单站检测'),
                    ('batch', _batchItems.isEmpty ? '批量巡检' : '批量巡检 (${_batchItems.length})'),
                  ],
                  onChanged: (v) => setState(() => _tab = v),
                ),
              ),
            ),
            const SizedBox(height: 14),
            if (_tab == 'single') _buildSingleTab(context, t) else _buildBatchTab(context, ctrl, t),
          ],
        );
      },
    );
  }

  Widget _buildSingleTab(BuildContext context, NetPulseTokens t) {
    final c = _cert;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _hostCtrl,
                      style: monoText(context, size: 13),
                      onSubmitted: (_) => _inspect(),
                      decoration: const InputDecoration(hintText: '域名 / SNI，如 github.com'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 86,
                    child: TextField(
                      controller: _portCtrl,
                      keyboardType: TextInputType.number,
                      style: monoText(context, size: 13),
                      decoration: const InputDecoration(hintText: '443'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  NpCtaButton(label: '检测证书', loading: _loading, onPressed: _inspect),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _ipCtrl,
                style: monoText(context, size: 12),
                decoration: const InputDecoration(
                  hintText: '可选：指定连接的目标 IP（用于未切 DNS 时按上方 SNI 检测源站证书）',
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (_error != null) NpBanner(message: _error!, tone: NpTone.err),
        if (c != null) ...[
          NpCard(
            color: c.daysRemaining <= 7 || !c.isTrusted
                ? t.errSoft
                : (c.daysRemaining <= 30 ? t.warnSoft : t.okSoft),
            borderColor: c.daysRemaining <= 7 || !c.isTrusted
                ? t.errBorder
                : (c.daysRemaining <= 30 ? t.warnBorder : t.okBorder),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          NpPill(
                            c.isTrusted ? '系统受信任' : '证书不受信任 / 已过期',
                            tone: c.isTrusted ? NpTone.ok : NpTone.err,
                          ),
                          NpPill(c.protocol, mono: true),
                          NpPill('${c.elapsedMs} ms', mono: true),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(c.commonName, style: monoText(context, size: 16, weight: FontWeight.w800)),
                      Text('颁发机构：${c.issuerCn}', style: TextStyle(fontSize: 12, color: t.ink2)),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      '${c.daysRemaining}',
                      style: monoText(
                        context,
                        size: 32,
                        weight: FontWeight.w800,
                        color: c.daysRemaining <= 7
                            ? t.err
                            : (c.daysRemaining <= 30 ? t.warn : t.ok),
                      ),
                    ),
                    Text('剩余天数', style: TextStyle(fontSize: 12, color: t.muted)),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          NpCard(
            child: Column(
              children: [
                NpKeyValueRow(label: '连接目标', value: '${c.host}:${c.port} (${c.connectedIp})', copyValue: c.connectedIp),
                NpKeyValueRow(label: '生效时间', value: formatDateTime(c.validFrom)),
                NpKeyValueRow(label: '到期时间', value: formatDateTime(c.validTo)),
                NpKeyValueRow(label: '主题 (Subject)', value: c.subject),
                NpKeyValueRow(label: '签发者 (Issuer)', value: c.issuer),
                NpKeyValueRow(label: 'SHA-1 指纹', value: c.sha1Hex, copyValue: c.sha1Hex, showDivider: c.pem != null),
                if (c.pem != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: NpGhostButton(
                        label: '复制 PEM 证书',
                        icon: Icons.copy_rounded,
                        onPressed: () => copyWithToast(context, c.pem!, label: '已复制 PEM'),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildBatchTab(BuildContext context, AppController ctrl, NetPulseTokens t) {
    final critCount = _batchItems.where((e) => e.status == 'crit').length;
    final warnCount = _batchItems.where((e) => e.status == 'warn').length;
    final okCount = _batchItems.where((e) => e.status == 'ok').length;
    final errCount = _batchItems.where((e) => e.status == 'error').length;

    final sorted = List<SslBatchItem>.from(_batchItems)
      ..sort((a, b) {
        int rank(String s) => switch (s) {
              'crit' => 0,
              'warn' => 1,
              'error' => 2,
              'ok' => 3,
              _ => 4,
            };
        final r = rank(a.status).compareTo(rank(b.status));
        if (r != 0) return r;
        final da = a.cert?.daysRemaining ?? 999999;
        final db = b.cert?.daysRemaining ?? 999999;
        return da.compareTo(db);
      });

    final visible = _batchFilter == 'all'
        ? sorted
        : sorted.where((e) => e.status == _batchFilter).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '巡检清单（自动本地保存；支持 host、host:port、https://url、host:port@回源IP,备注，# 开头为注释）',
                style: TextStyle(fontSize: 12, color: t.muted),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: _batchCtrl,
                enabled: !_batchRunning,
                maxLines: 6,
                style: monoText(context, size: 12.5),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Wrap(
                    spacing: 8,
                    children: [
                      NpDropdown<int>(
                        value: _batchConcurrency,
                        height: 36,
                        items: const [(4, '4 并发'), (6, '6 并发'), (10, '10 并发')],
                        onChanged: (v) => setState(() => _batchConcurrency = v),
                      ),
                      NpGhostButton(
                        label: '仅保存清单',
                        height: 36,
                        onPressed: () async {
                          await SslService.saveBatchWatchlist(_batchCtrl.text);
                          if (context.mounted) showNotice(context, '已保存 SSL 巡检清单');
                        },
                      ),
                    ],
                  ),
                  NpCtaButton(
                    label: _batchRunning ? '停止巡检' : '开始批量巡检',
                    icon: _batchRunning ? Icons.stop_rounded : Icons.playlist_play_rounded,
                    height: 36,
                    onPressed: _batchRunning ? _stopBatch : () => _startBatch(ctrl),
                  ),
                ],
              ),
              if (_batchRunning || _batchTotal > 0) ...[
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  value: _batchTotal == 0 ? 0 : (_batchDone / _batchTotal).clamp(0.0, 1.0),
                  minHeight: 5,
                  borderRadius: BorderRadius.circular(999),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (_batchItems.isEmpty)
          const NpCard(
            child: NpEmptyState(
              icon: Icons.verified_user_outlined,
              message: '输入待巡检域名清单后点击「开始批量巡检」；<7 天或不受信任标红，<30 天标黄',
            ),
          )
        else
          NpCard(
            padding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    alignment: WrapAlignment.spaceBetween,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          NpFilterChip(label: '全部', count: _batchItems.length, selected: _batchFilter == 'all', onTap: () => setState(() => _batchFilter = 'all')),
                          NpFilterChip(label: '紧急/不可信', count: critCount, selected: _batchFilter == 'crit', onTap: () => setState(() => _batchFilter = 'crit')),
                          NpFilterChip(label: '即将到期', count: warnCount, selected: _batchFilter == 'warn', onTap: () => setState(() => _batchFilter = 'warn')),
                          NpFilterChip(label: '正常', count: okCount, selected: _batchFilter == 'ok', onTap: () => setState(() => _batchFilter = 'ok')),
                          NpFilterChip(label: '失败', count: errCount, selected: _batchFilter == 'error', onTap: () => setState(() => _batchFilter = 'error')),
                        ],
                      ),
                      Wrap(
                        spacing: 6,
                        children: [
                          NpGhostButton(
                            label: '复制 CSV',
                            height: 30,
                            onPressed: () => copyWithToast(
                              context,
                              SslService.exportBatchCsv(sorted, privacyMode: ctrl.privacyMode),
                              label: ctrl.privacyMode ? '已复制脱敏 SSL CSV' : '已复制 SSL CSV',
                            ),
                          ),
                          NpGhostButton(
                            label: '复制 Markdown',
                            height: 30,
                            onPressed: () => copyWithToast(context, SslService.exportBatchMarkdown(sorted), label: '已复制 Markdown 报告'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: t.border),
                if (visible.isEmpty)
                  const NpEmptyState(message: '当前筛选条件下无记录')
                else
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DataTable(
                      headingRowHeight: 34,
                      dataRowMinHeight: 36,
                      dataRowMaxHeight: 44,
                      columnSpacing: 16,
                      columns: const [
                        DataColumn(label: Text('目标')),
                        DataColumn(label: Text('状态')),
                        DataColumn(label: Text('剩余天数'), numeric: true),
                        DataColumn(label: Text('到期日')),
                        DataColumn(label: Text('CN / 颁发机构')),
                        DataColumn(label: Text('RTT'), numeric: true),
                        DataColumn(label: Text('说明')),
                      ],
                      rows: visible.map((it) {
                        final cert = it.cert;
                        final (label, tone) = switch (it.status) {
                          'ok' => ('正常', NpTone.ok),
                          'warn' => ('<30天', NpTone.warn),
                          'crit' => (cert != null && !cert.isTrusted ? '不可信' : '<7天/过期', NpTone.err),
                          'error' => ('失败', NpTone.err),
                          _ => ('检测中', NpTone.muted),
                        };
                        return DataRow(cells: [
                          DataCell(InkWell(
                            onTap: () {
                              if (cert == null) return;
                              setState(() {
                                _tab = 'single';
                                _hostCtrl.text = it.target.host;
                                _portCtrl.text = '${it.target.port}';
                                _ipCtrl.text = it.target.connectIp ?? '';
                                _cert = cert;
                                _error = null;
                              });
                            },
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(it.target.displayTarget, style: monoText(context, size: 12, weight: FontWeight.w600, color: t.accent)),
                                if (it.target.connectIp != null || it.target.label != null)
                                  Text(
                                    [if (it.target.connectIp != null) '@${it.target.connectIp}', if (it.target.label != null) it.target.label!].join(' · '),
                                    style: TextStyle(fontSize: 10.5, color: t.muted),
                                  ),
                              ],
                            ),
                          )),
                          DataCell(NpPill(label, tone: tone, rounded: false)),
                          DataCell(Text(
                            cert != null ? '${cert.daysRemaining} 天' : '—',
                            style: monoText(
                              context,
                              size: 12,
                              weight: FontWeight.w700,
                              color: it.status == 'crit' ? t.err : (it.status == 'warn' ? t.warn : t.ink),
                            ),
                          )),
                          DataCell(Text(cert != null ? formatDate(cert.validTo) : '—', style: monoText(context, size: 12))),
                          DataCell(Text(
                            cert != null ? '${cert.commonName} · ${cert.issuerCn}' : '—',
                            style: const TextStyle(fontSize: 12),
                          )),
                          DataCell(Text(cert != null ? '${cert.elapsedMs} ms' : '—', style: monoText(context, size: 12, color: t.muted))),
                          DataCell(Text(it.error ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: t.err))),
                        ]);
                      }).toList(),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

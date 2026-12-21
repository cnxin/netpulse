import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/models/ops_models.dart';
import '../../../core/services/ip_matrix_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class IpMatrixPage extends StatefulWidget {
  const IpMatrixPage({super.key});

  @override
  State<IpMatrixPage> createState() => _IpMatrixPageState();
}

class _IpMatrixPageState extends State<IpMatrixPage> {
  final _inputCtrl = TextEditingController(text: '192.168.1.0/24');
  final _snapNameCtrl = TextEditingController();
  bool _enablePing = true;
  final Set<int> _ports = Set<int>.from(IpMatrixService.defaultPorts);
  int _concurrency = 32;
  int _timeoutMs = 900;

  String _view = 'matrix'; // matrix | list | diff
  int _matrixPage = 0;
  String? _cidr24Prefix;
  bool _running = false;
  bool _cancelled = false;
  int _completed = 0;
  int _total = 0;
  List<IpMatrixEntry> _entries = const [];
  String? _selectedIp;
  StreamSubscription<({List<IpMatrixEntry> entries, int completed, int total, bool done})>? _sub;

  List<IpMatrixSnapshot> _snapshots = const [];
  String? _baselineId;

  @override
  void initState() {
    super.initState();
    _loadSnapshots();
  }

  Future<void> _loadSnapshots() async {
    final list = await IpMatrixService.loadSnapshots();
    if (mounted) setState(() => _snapshots = list);
  }

  @override
  void dispose() {
    _cancelled = true;
    _sub?.cancel();
    _inputCtrl.dispose();
    _snapNameCtrl.dispose();
    super.dispose();
  }

  void _start() {
    final parsed = IpMatrixService.parseTargets(_inputCtrl.text);
    if (parsed.error != null) {
      showNotice(context, parsed.error!);
      return;
    }
    if (!_enablePing && _ports.isEmpty) {
      showNotice(context, '请至少开启 ICMP Ping 或选择一个 TCP 管理端口');
      return;
    }
    if (parsed.truncated) {
      showNotice(context, '目标数超过上限 4096，已自动截断至前 4096 个主机');
    }
    _cancelled = false;
    _sub?.cancel();
    setState(() {
      _running = true;
      _cidr24Prefix = parsed.cidr24Prefix;
      _matrixPage = 0;
      _completed = 0;
      _total = parsed.targets.length;
      _selectedIp = null;
    });
    final sortedPorts = _ports.toList()..sort();
    _sub = IpMatrixService.scan(
      targets: parsed.targets,
      ports: sortedPorts,
      enablePing: _enablePing,
      concurrency: _concurrency,
      timeout: Duration(milliseconds: _timeoutMs),
      isCancelled: () => _cancelled,
    ).listen((ev) {
      if (!mounted) return;
      setState(() {
        _entries = ev.entries;
        _completed = ev.completed;
        _total = ev.total;
        if (ev.done) _running = false;
      });
    }, onDone: () {
      if (mounted) setState(() => _running = false);
    });
  }

  void _stop() {
    _cancelled = true;
    _sub?.cancel();
    setState(() => _running = false);
  }

  Future<void> _saveSnapshot() async {
    if (_entries.isEmpty) return;
    final now = DateTime.now();
    final rawSrc = _inputCtrl.text.trim().split('\n').first.trim();
    final custom = _snapNameCtrl.text.trim();
    final name = custom.isNotEmpty
        ? custom
        : '${rawSrc.length > 22 ? rawSrc.substring(0, 22) : rawSrc} · ${formatTimeHms(now)}';
    final snap = IpMatrixSnapshot(
      id: '${now.microsecondsSinceEpoch}',
      name: name,
      source: rawSrc,
      createdAtIso: now.toIso8601String(),
      ports: _ports.toList()..sort(),
      entries: _entries,
    );
    final next = [snap, ..._snapshots].take(IpMatrixService.maxSnapshots).toList();
    setState(() {
      _snapshots = next;
      _snapNameCtrl.clear();
      _baselineId ??= snap.id;
    });
    await IpMatrixService.saveSnapshots(next);
    if (mounted) showNotice(context, '已保存快照「$name」');
  }

  Future<void> _deleteSnapshot(String id) async {
    final next = _snapshots.where((s) => s.id != id).toList();
    setState(() {
      _snapshots = next;
      if (_baselineId == id) _baselineId = null;
    });
    await IpMatrixService.saveSnapshots(next);
  }

  IpMatrixSnapshot? get _baseline {
    if (_baselineId == null) return null;
    for (final s in _snapshots) {
      if (s.id == _baselineId) return s;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final onlineCount = _entries.where((e) => e.isOnline).length;
    final offlineCount = _entries.where((e) => e.isOffline).length;
    final base = _baseline;
    final diff = (base != null && _entries.isNotEmpty)
        ? IpMatrixService.diffSnapshots(base.entries, _entries)
        : null;
    final diffByIp = <String, IpMatrixDiffRow>{
      if (diff != null)
        for (final r in diff.rows) r.ip: r,
    };

    IpMatrixEntry? selectedEntry;
    if (_selectedIp != null) {
      for (final e in _entries) {
        if (e.ip == _selectedIp) {
          selectedEntry = e;
          break;
        }
      }
    }

    return LayoutBuilder(
      builder: (context, c) => ListView(
        padding: npPagePadding(c.maxWidth),
        children: [
          NpPageHeader(
            title: 'IP 资产矩阵与快照 Diff',
            subtitle: '支持 CIDR、IP 段或 CSV 资产表并发探测 ICMP 与 TCP 管理端口，16×16 热力格展示并对比历史快照变更',
            onBack: ctrl.closeActiveTool,
          ),
          const SizedBox(height: 14),
          NpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '目标网段或资产列表（支持 CIDR 如 10.0.0.0/24、范围 10.0.0.1-50，或多行 CSV：ip,名称,分组；最多 4096 台）',
                  style: TextStyle(fontSize: 12, color: t.muted),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: _inputCtrl,
                  enabled: !_running,
                  maxLines: 3,
                  minLines: 1,
                  style: monoText(context, size: 12.5),
                  decoration: const InputDecoration(hintText: '192.168.1.0/24 或每行一个 ip,名称,分组'),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    NpFilterChip(
                      label: 'ICMP Ping',
                      selected: _enablePing,
                      onTap: _running ? () {} : () => setState(() => _enablePing = !_enablePing),
                    ),
                    for (final p in IpMatrixService.presetPorts)
                      NpFilterChip(
                        label: ':$p',
                        selected: _ports.contains(p),
                        mono: true,
                        onTap: _running
                            ? () {}
                            : () => setState(() {
                                  if (_ports.contains(p)) {
                                    _ports.remove(p);
                                  } else {
                                    _ports.add(p);
                                  }
                                }),
                      ),
                  ],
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
                      runSpacing: 6,
                      children: [
                        NpDropdown<int>(
                          value: _concurrency,
                          height: 36,
                          items: const [(16, '16 并发'), (32, '32 并发'), (64, '64 并发')],
                          onChanged: (v) => setState(() => _concurrency = v),
                        ),
                        NpDropdown<int>(
                          value: _timeoutMs,
                          height: 36,
                          items: const [(600, '超时 600ms'), (900, '超时 900ms'), (1500, '超时 1.5s'), (2500, '超时 2.5s')],
                          onChanged: (v) => setState(() => _timeoutMs = v),
                        ),
                      ],
                    ),
                    NpCtaButton(
                      label: _running ? '停止扫描' : '开始扫描',
                      icon: _running ? Icons.stop_rounded : Icons.grid_on_rounded,
                      height: 36,
                      onPressed: _running ? _stop : _start,
                    ),
                  ],
                ),
                if (_running || _total > 0) ...[
                  const SizedBox(height: 10),
                  LinearProgressIndicator(
                    value: _total == 0 ? 0 : (_completed / _total).clamp(0.0, 1.0),
                    minHeight: 5,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      NpPill('进度 $_completed / $_total', mono: true),
                      NpPill('在线 $onlineCount', tone: NpTone.ok, mono: true),
                      NpPill('离线 $offlineCount', tone: NpTone.muted, mono: true),
                      if (diff != null) ...[
                        NpPill('+${diff.added} 新增', tone: NpTone.ok, mono: true),
                        NpPill('-${diff.removed} 掉线', tone: NpTone.err, mono: true),
                        NpPill('~${diff.portsChanged} 端口变动', tone: NpTone.warn, mono: true),
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: NpSegmented<String>(
                  value: _view,
                  items: [
                    ('matrix', '16×16 热力矩阵'),
                    ('list', '在线列表 ($onlineCount)'),
                    ('diff', '快照对比 (${_snapshots.length})'),
                  ],
                  onChanged: (v) => setState(() => _view = v),
                ),
              ),
              if (_entries.isNotEmpty)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    NpGhostButton(
                      label: '保存快照',
                      icon: Icons.bookmark_add_outlined,
                      height: 32,
                      onPressed: _running ? null : _saveSnapshot,
                    ),
                    NpGhostButton(
                      label: '复制 CSV',
                      height: 32,
                      onPressed: () => copyWithToast(
                        context,
                        IpMatrixService.exportEntriesCsv(_entries, privacyMode: ctrl.privacyMode),
                        label: ctrl.privacyMode ? '已复制脱敏矩阵 CSV' : '已复制矩阵 CSV',
                      ),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (_view == 'matrix')
            _buildMatrixView(context, t, diffByIp, selectedEntry)
          else if (_view == 'list')
            _buildListView(context, t, diffByIp)
          else
            _buildDiffView(context, t, base, diff),
        ],
      ),
    );
  }

  Color _cellColor(NetPulseTokens t, IpMatrixEntry? e) {
    if (e == null || e.status == 'pending') return t.surface2;
    if (!e.isOnline) return t.surfaceHover;
    final rtt = e.rttMs ?? 0;
    if (rtt <= 20) return t.ok;
    if (rtt <= 100) return t.accent;
    return t.warn;
  }

  Widget _buildMatrixView(
    BuildContext context,
    NetPulseTokens t,
    Map<String, IpMatrixDiffRow> diffByIp,
    IpMatrixEntry? selectedEntry,
  ) {
    if (_entries.isEmpty) {
      return const NpCard(
        child: NpEmptyState(
          icon: Icons.grid_view_rounded,
          message: '输入目标网段或 CSV 资产列表后点击「开始扫描」，将以 16×16 热力矩阵实时展示在线状态',
        ),
      );
    }

    final byIp = <String, IpMatrixEntry>{for (final e in _entries) e.ip: e};
    final isExact24 = _cidr24Prefix != null;
    final pageCount = isExact24 ? 1 : math.max(1, (_entries.length / 256).ceil());
    final safePage = _matrixPage.clamp(0, pageCount - 1);

    final cells = <Widget>[];
    if (isExact24) {
      for (var oct = 0; oct < 256; oct++) {
        final ip = '$_cidr24Prefix.$oct';
        final e = byIp[ip];
        final isNetOrBcast = oct == 0 || oct == 255;
        final d = diffByIp[ip];
        cells.add(_buildCell(
          t: t,
          text: isNetOrBcast ? (oct == 0 ? 'N' : 'B') : '$oct',
          tooltip: isNetOrBcast ? '$ip (${oct == 0 ? "网络号" : "广播地址"})' : '$ip · ${e?.status ?? ""}',
          bg: isNetOrBcast ? t.canvas : _cellColor(t, e),
          fg: isNetOrBcast ? t.muted : (e?.isOnline == true ? Colors.white : t.muted),
          ring: d == null
              ? null
              : (d.kind == IpMatrixDiffKind.added
                  ? t.ok
                  : (d.kind == IpMatrixDiffKind.removed ? t.err : t.warn)),
          selected: _selectedIp == ip,
          onTap: isNetOrBcast ? null : () => setState(() => _selectedIp = ip),
        ));
      }
    } else {
      final slice = _entries.skip(safePage * 256).take(256).toList();
      for (final e in slice) {
        final last = e.ip.split('.').last;
        final d = diffByIp[e.ip];
        cells.add(_buildCell(
          t: t,
          text: last,
          tooltip: '${e.ip}${e.label.isNotEmpty ? " (${e.label})" : ""} · ${e.status}',
          bg: _cellColor(t, e),
          fg: e.isOnline ? Colors.white : t.muted,
          ring: d == null
              ? null
              : (d.kind == IpMatrixDiffKind.added
                  ? t.ok
                  : (d.kind == IpMatrixDiffKind.removed ? t.err : t.warn)),
          selected: _selectedIp == e.ip,
          onTap: () => setState(() => _selectedIp = e.ip),
        ));
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    children: [
                      _Legend(color: t.ok, label: '≤20ms'),
                      _Legend(color: t.accent, label: '21–100ms'),
                      _Legend(color: t.warn, label: '>100ms'),
                      _Legend(color: t.surfaceHover, label: '离线'),
                      _Legend(color: t.surface2, label: '待测'),
                    ],
                  ),
                  if (pageCount > 1)
                    Wrap(
                      spacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        NpGhostButton(
                          label: '上一页',
                          height: 28,
                          onPressed: safePage > 0 ? () => setState(() => _matrixPage = safePage - 1) : null,
                        ),
                        Text('${safePage + 1} / $pageCount', style: monoText(context, size: 12)),
                        NpGhostButton(
                          label: '下一页',
                          height: 28,
                          onPressed: safePage < pageCount - 1 ? () => setState(() => _matrixPage = safePage + 1) : null,
                        ),
                      ],
                    ),
                ],
              ),
              const SizedBox(height: 10),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: 496,
                  child: GridView.count(
                    crossAxisCount: 16,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 3,
                    crossAxisSpacing: 3,
                    children: cells,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (selectedEntry != null) ...[
          const SizedBox(height: 12),
          NpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(selectedEntry.ip, style: monoText(context, size: 15, weight: FontWeight.w800)),
                    NpPill(
                      selectedEntry.isOnline ? '在线' : (selectedEntry.isOffline ? '离线' : '待测'),
                      tone: selectedEntry.isOnline ? NpTone.ok : NpTone.muted,
                    ),
                    if (selectedEntry.rttMs != null)
                      NpPill('${selectedEntry.rttMs!.toStringAsFixed(1)} ms', mono: true),
                    if (selectedEntry.pingOk) const NpPill('ICMP OK', tone: NpTone.ok),
                  ],
                ),
                if (selectedEntry.label.isNotEmpty || selectedEntry.group.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    '${selectedEntry.label}${selectedEntry.group.isNotEmpty ? " · ${selectedEntry.group}" : ""}',
                    style: TextStyle(fontSize: 12.5, color: t.ink2),
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: selectedEntry.openPorts.isEmpty
                      ? [const NpPill('无已探测的开放 TCP 端口')]
                      : selectedEntry.openPorts.map((p) => NpPill('TCP/$p', tone: NpTone.accent, mono: true, rounded: false)).toList(),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildCell({
    required NetPulseTokens t,
    required String text,
    required String tooltip,
    required Color bg,
    required Color fg,
    Color? ring,
    required bool selected,
    VoidCallback? onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(4),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(4),
            border: selected
                ? Border.all(color: t.ink, width: 2)
                : (ring != null ? Border.all(color: ring, width: 1.8) : Border.all(color: t.border.withValues(alpha: 0.6), width: 0.5)),
          ),
          child: Text(text, style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: fg)),
        ),
      ),
    );
  }

  Widget _buildListView(BuildContext context, NetPulseTokens t, Map<String, IpMatrixDiffRow> diffByIp) {
    final online = _entries.where((e) => e.isOnline).toList();
    if (online.isEmpty) {
      return const NpCard(child: NpEmptyState(message: '当前暂无在线主机记录'));
    }
    return NpCard(
      padding: EdgeInsets.zero,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          headingRowHeight: 34,
          dataRowMinHeight: 32,
          dataRowMaxHeight: 40,
          columnSpacing: 16,
          columns: const [
            DataColumn(label: Text('IP')),
            DataColumn(label: Text('名称 / 分组')),
            DataColumn(label: Text('ICMP')),
            DataColumn(label: Text('RTT'), numeric: true),
            DataColumn(label: Text('开放 TCP 端口')),
            DataColumn(label: Text('快照变更')),
          ],
          rows: online.map((e) {
            final d = diffByIp[e.ip];
            return DataRow(cells: [
              DataCell(InkWell(
                onTap: () => copyWithToast(context, e.ip),
                child: Text(e.ip, style: monoText(context, size: 12, weight: FontWeight.w600)),
              )),
              DataCell(Text('${e.label}${e.group.isNotEmpty ? " (${e.group})" : ""}', style: const TextStyle(fontSize: 12))),
              DataCell(NpPill(e.pingOk ? 'OK' : '—', tone: e.pingOk ? NpTone.ok : NpTone.muted, rounded: false)),
              DataCell(Text(e.rttMs != null ? '${e.rttMs!.toStringAsFixed(1)} ms' : '—', style: monoText(context, size: 12))),
              DataCell(Text(e.openPorts.isEmpty ? '—' : e.openPorts.join(', '), style: monoText(context, size: 12))),
              DataCell(d == null
                  ? const Text('—')
                  : NpPill(
                      d.kind == IpMatrixDiffKind.added ? '新增' : '端口变动',
                      tone: d.kind == IpMatrixDiffKind.added ? NpTone.ok : NpTone.warn,
                      rounded: false,
                    )),
            ]);
          }).toList(),
        ),
      ),
    );
  }

  Widget _buildDiffView(
    BuildContext context,
    NetPulseTokens t,
    IpMatrixSnapshot? base,
    ({List<IpMatrixDiffRow> rows, int added, int removed, int portsChanged, int unchanged})? diff,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 220,
                    child: TextField(
                      controller: _snapNameCtrl,
                      style: TextStyle(fontSize: 12.5, color: t.ink),
                      decoration: const InputDecoration(hintText: '可选：自定义快照名称', isDense: true),
                    ),
                  ),
                  NpCtaButton(
                    label: '保存当前为快照',
                    icon: Icons.bookmark_add_outlined,
                    height: 34,
                    onPressed: (_entries.isEmpty || _running) ? null : _saveSnapshot,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_snapshots.isEmpty)
                Text('尚无历史快照（最多保留 15 份）。扫描完成后点击「保存当前为快照」。', style: TextStyle(fontSize: 12, color: t.muted))
              else
                for (final s in _snapshots) ...[
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: () => setState(() => _baselineId = _baselineId == s.id ? null : s.id),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Icon(
                                  _baselineId == s.id ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                                  size: 16,
                                  color: _baselineId == s.id ? t.accent : t.muted,
                                ),
                                Text(s.name, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                                NpPill('${s.onlineCount}/${s.totalCount} 在线', mono: true),
                                Text(formatDateTime(DateTime.tryParse(s.createdAtIso) ?? DateTime.now()), style: monoText(context, size: 11, color: t.muted)),
                              ],
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.delete_outline_rounded, size: 17, color: t.muted),
                        onPressed: () => _deleteSnapshot(s.id),
                      ),
                    ],
                  ),
                  Divider(height: 1, color: t.border),
                ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (base == null)
          const NpCard(child: NpEmptyState(message: '请从上方选择一个历史快照作为基线，再与当前扫描结果对比'))
        else if (diff == null)
          const NpCard(child: NpEmptyState(message: '请先运行一次扫描以与基线快照对比'))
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
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    alignment: WrapAlignment.spaceBetween,
                    children: [
                      Wrap(
                        spacing: 6,
                        children: [
                          NpPill('+${diff.added} 新增上线', tone: NpTone.ok, mono: true),
                          NpPill('-${diff.removed} 掉线离线', tone: NpTone.err, mono: true),
                          NpPill('~${diff.portsChanged} 端口变动', tone: NpTone.warn, mono: true),
                          NpPill('${diff.unchanged} 保持在线', mono: true),
                        ],
                      ),
                      if (diff.rows.isNotEmpty)
                        NpGhostButton(
                          label: '复制 Diff CSV',
                          height: 30,
                          onPressed: () {
                            final priv = AppScope.of(context).privacyMode;
                            copyWithToast(
                              context,
                              IpMatrixService.exportDiffCsv(diff.rows, privacyMode: priv),
                              label: priv ? '已复制脱敏 Diff CSV' : '已复制 Diff CSV',
                            );
                          },
                        ),
                    ],
                  ),
                ),
                Divider(height: 1, color: t.border),
                if (diff.rows.isEmpty)
                  const NpEmptyState(message: '本次扫描与基线快照相比无在线/端口变更')
                else
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DataTable(
                      headingRowHeight: 32,
                      dataRowMinHeight: 32,
                      dataRowMaxHeight: 40,
                      columnSpacing: 16,
                      columns: const [
                        DataColumn(label: Text('变更')),
                        DataColumn(label: Text('IP')),
                        DataColumn(label: Text('名称')),
                        DataColumn(label: Text('新增端口')),
                        DataColumn(label: Text('关闭端口')),
                      ],
                      rows: diff.rows.map((r) {
                        final (label, tone) = switch (r.kind) {
                          IpMatrixDiffKind.added => ('新增', NpTone.ok),
                          IpMatrixDiffKind.removed => ('掉线', NpTone.err),
                          IpMatrixDiffKind.portsChanged => ('端口变动', NpTone.warn),
                          IpMatrixDiffKind.unchanged => ('未变', NpTone.muted),
                        };
                        return DataRow(cells: [
                          DataCell(NpPill(label, tone: tone, rounded: false)),
                          DataCell(Text(r.ip, style: monoText(context, size: 12, weight: FontWeight.w600))),
                          DataCell(Text(r.label.isEmpty ? '—' : r.label, style: const TextStyle(fontSize: 12))),
                          DataCell(Text(r.addedPorts.isEmpty ? '—' : r.addedPorts.join(', '), style: monoText(context, size: 12, color: t.ok))),
                          DataCell(Text(r.removedPorts.isEmpty ? '—' : r.removedPorts.join(', '), style: monoText(context, size: 12, color: t.err))),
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

class _Legend extends StatelessWidget {
  const _Legend({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 10, height: 10, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 4),
        Text(label, style: TextStyle(fontSize: 11.5, color: t.muted)),
      ],
    );
  }
}

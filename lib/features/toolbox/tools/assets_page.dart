import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/inventory_models.dart';
import '../../../core/models/network_models.dart';
import '../../../core/models/terminal_models.dart';
import '../../../core/services/credential_vault.dart';
import '../../../core/services/inventory_store.dart';
import '../../../core/services/remote_bench_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/platform_info.dart';
import '../../../core/widgets/np_components.dart';

/// Unified secret-free Device Assets Inventory (v2.6.0).
class AssetsPage extends StatefulWidget {
  const AssetsPage({super.key});

  @override
  State<AssetsPage> createState() => _AssetsPageState();
}

class _AssetsPageState extends State<AssetsPage> {
  final _searchCtrl = TextEditingController();
  List<DeviceAsset> _assets = const [];
  List<TerminalSessionProfile> _profiles = const [];
  bool _loading = true;

  String _groupFilter = '全部';
  String _vendorFilter = 'all';
  String _roleFilter = 'all';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final res = await Future.wait([
      DeviceAssetStore.loadAssets(),
      TerminalStore.loadProfiles(),
    ]);
    if (!mounted) return;
    setState(() {
      _assets = res[0] as List<DeviceAsset>;
      _profiles = res[1] as List<TerminalSessionProfile>;
      _loading = false;
    });
  }

  Future<void> _persist(List<DeviceAsset> next) async {
    setState(() => _assets = next);
    await DeviceAssetStore.saveAssets(next);
  }

  List<String> get _groups {
    final set = <String>{};
    for (final a in _assets) {
      if (a.group.isNotEmpty) set.add(a.group);
    }
    final list = set.toList()..sort();
    return ['全部', ...list];
  }

  List<DeviceAsset> get _filtered {
    final q = _searchCtrl.text.trim().toLowerCase();
    return _assets.where((a) {
      if (_groupFilter != '全部' && a.group != _groupFilter) return false;
      if (_vendorFilter != 'all' && a.vendor != _vendorFilter) return false;
      if (_roleFilter != 'all' && a.role != _roleFilter) return false;
      if (q.isEmpty) return true;
      final hay = [
        a.name,
        a.host,
        a.group,
        assetVendorLabel(a.vendor),
        a.vendor,
        assetRoleLabel(a.role),
        a.mac,
        a.note,
        ...a.tags,
      ].join(' ').toLowerCase();
      return hay.contains(q);
    }).toList();
  }

  Future<void> _openEditDialog({DeviceAsset? initial}) async {
    final nameCtrl = TextEditingController(text: initial?.name ?? '');
    final hostCtrl = TextEditingController(text: initial?.host ?? '');
    final groupCtrl = TextEditingController(text: initial?.group ?? '默认分组');
    final tagsCtrl = TextEditingController(text: (initial?.tags ?? const []).join(', '));
    final macCtrl = TextEditingController(text: initial?.mac ?? '');
    final sshCtrl = TextEditingController(text: '${initial?.sshPort ?? 22}');
    final telnetCtrl = TextEditingController(text: '${initial?.telnetPort ?? 23}');
    final snmpCtrl = TextEditingController(text: '${initial?.snmpPort ?? 161}');
    final rdpCtrl = TextEditingController(text: '${initial?.rdpPort ?? 3389}');
    final noteCtrl = TextEditingController(text: initial?.note ?? '');

    var vendor = initial?.vendor ?? 'generic';
    if (!kAssetVendors.any((e) => e.$1 == vendor)) vendor = 'generic';
    var role = initial?.role ?? 'switch';
    if (!kAssetRoles.any((e) => e.$1 == role)) role = 'switch';

    final sshProfiles = _profiles
        .where((p) => p.protocol == TerminalProtocol.ssh || p.protocol == TerminalProtocol.telnet)
        .toList();
    String? linkedId = initial?.linkedTerminalProfileId;
    if (linkedId != null && !sshProfiles.any((p) => p.id == linkedId)) {
      linkedId = null;
    }

    final saved = await showDialog<DeviceAsset>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(initial == null ? '新增设备资产' : '编辑设备资产'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: '设备名称 *', hintText: '例如：核心交换机-01'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: hostCtrl,
                    decoration: const InputDecoration(labelText: '管理 IP / 域名', hintText: '例如：10.0.0.1'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: groupCtrl,
                    decoration: const InputDecoration(labelText: '分组', hintText: '例如：核心机房 / 接入层'),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      SizedBox(
                        width: 230,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('厂商 / 系统', style: TextStyle(fontSize: 12)),
                            const SizedBox(height: 4),
                            NpDropdown<String>(
                              value: vendor,
                              items: kAssetVendors,
                              onChanged: (v) => setDlg(() => vendor = v),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(
                        width: 200,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('设备角色', style: TextStyle(fontSize: 12)),
                            const SizedBox(height: 4),
                            NpDropdown<String>(
                              value: role,
                              items: kAssetRoles,
                              onChanged: (v) => setDlg(() => role = v),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: tagsCtrl,
                    decoration: const InputDecoration(labelText: '标签（逗号分隔）', hintText: '核心, BGP, 双机热备'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: macCtrl,
                    decoration: const InputDecoration(labelText: 'MAC 地址（可选，用于 WOL）', hintText: '00:11:22:33:44:55'),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      SizedBox(
                        width: 96,
                        child: TextField(
                          controller: sshCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'SSH 端口'),
                        ),
                      ),
                      SizedBox(
                        width: 96,
                        child: TextField(
                          controller: telnetCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Telnet'),
                        ),
                      ),
                      SizedBox(
                        width: 96,
                        child: TextField(
                          controller: snmpCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'SNMP'),
                        ),
                      ),
                      SizedBox(
                        width: 96,
                        child: TextField(
                          controller: rdpCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'RDP'),
                        ),
                      ),
                    ],
                  ),
                  if (sshProfiles.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const Text('关联终端会话（可选）', style: TextStyle(fontSize: 12)),
                    const SizedBox(height: 4),
                    NpDropdown<String>(
                      value: linkedId ?? '',
                      items: [
                        ('', '不关联（按 IP/端口临时打开）'),
                        ...sshProfiles.map((p) => (p.id, '${p.name} · ${p.endpointLabel}')),
                      ],
                      onChanged: (v) => setDlg(() => linkedId = v.isEmpty ? null : v),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: '备注（请勿填写密码、私钥或 SNMP 团体字）',
                      hintText: '机柜位置、上联口、维保信息等',
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                final name = nameCtrl.text.trim();
                final host = hostCtrl.text.trim();
                final mac = macCtrl.text.trim();
                if (name.isEmpty || (host.isEmpty && mac.isEmpty)) {
                  showNotice(ctx, '请填写设备名称，并至少提供管理 IP/域名 或 MAC 地址');
                  return;
                }
                int port(TextEditingController c, int fb) =>
                    (int.tryParse(c.text.trim()) ?? fb).clamp(1, 65535);
                final tags = tagsCtrl.text
                    .split(RegExp(r'[,，]+'))
                    .map((e) => e.trim())
                    .where((e) => e.isNotEmpty)
                    .take(12)
                    .toList();
                Navigator.pop(
                  ctx,
                  DeviceAsset(
                    id: initial?.id ?? 'asset_${DateTime.now().microsecondsSinceEpoch}',
                    name: name,
                    host: host,
                    group: groupCtrl.text.trim().isEmpty ? '默认分组' : groupCtrl.text.trim(),
                    vendor: vendor,
                    role: role,
                    tags: tags,
                    mac: mac,
                    sshPort: port(sshCtrl, 22),
                    telnetPort: port(telnetCtrl, 23),
                    snmpPort: port(snmpCtrl, 161),
                    rdpPort: port(rdpCtrl, 3389),
                    linkedTerminalProfileId: linkedId,
                    note: noteCtrl.text.trim(),
                    updatedAtIso: DateTime.now().toIso8601String(),
                  ),
                );
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );

    nameCtrl.dispose();
    hostCtrl.dispose();
    groupCtrl.dispose();
    tagsCtrl.dispose();
    macCtrl.dispose();
    sshCtrl.dispose();
    telnetCtrl.dispose();
    snmpCtrl.dispose();
    rdpCtrl.dispose();
    noteCtrl.dispose();

    if (saved == null || !mounted) return;
    final next = List<DeviceAsset>.from(_assets);
    final idx = next.indexWhere((a) => a.id == saved.id);
    if (idx >= 0) {
      next[idx] = saved;
    } else {
      next.insert(0, saved);
    }
    await _persist(next);
    if (mounted) showNotice(context, initial == null ? '已添加资产「${saved.displayName}」' : '已更新资产');
  }

  Future<void> _importFromExisting(AppController ctrl) async {
    final profiles = await TerminalStore.loadProfiles();
    final fromProfiles = DeviceAssetStore.fromTerminalProfiles(profiles);
    final fromWol = DeviceAssetStore.fromWolDevices(ctrl.wolDevices);
    final candidates = [...fromProfiles, ...fromWol];
    if (candidates.isEmpty) {
      if (mounted) showNotice(context, '未找到可导入的终端会话或 WOL 设备');
      return;
    }
    final existingHosts = _assets
        .map((a) => a.host.trim().toLowerCase())
        .where((h) => h.isNotEmpty)
        .toSet();
    final existingMacs = _assets
        .map((a) => a.mac.trim().toUpperCase())
        .where((m) => m.isNotEmpty)
        .toSet();
    final existingIds = _assets.map((a) => a.id).toSet();

    final added = <DeviceAsset>[];
    for (final c in candidates) {
      if (existingIds.contains(c.id)) continue;
      if (c.host.isNotEmpty && existingHosts.contains(c.host.toLowerCase())) continue;
      if (c.host.isEmpty && c.mac.isNotEmpty && existingMacs.contains(c.mac.toUpperCase())) continue;
      added.add(c);
      existingIds.add(c.id);
      if (c.host.isNotEmpty) existingHosts.add(c.host.toLowerCase());
      if (c.mac.isNotEmpty) existingMacs.add(c.mac.toUpperCase());
    }
    if (added.isEmpty) {
      if (mounted) showNotice(context, '所有终端会话与 WOL 设备均已在台账中（已自动去重）');
      return;
    }
    await _persist([...added, ..._assets]);
    if (mounted) showNotice(context, '已导入 ${added.length} 台设备（零明文凭据）');
  }

  Future<void> _openJsonDialog() async {
    final exportText = DeviceAssetStore.exportJson(_assets);
    final importCtrl = TextEditingController();
    var mode = 'export'; // export | import
    var replaceAll = false;

    final result = await showDialog<(List<DeviceAsset>, bool)>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('资产台账 JSON 导入 / 导出'),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  NpSegmented<String>(
                    value: mode,
                    items: const [('export', '导出（无凭据）'), ('import', '导入 JSON')],
                    onChanged: (v) => setDlg(() => mode = v),
                  ),
                  const SizedBox(height: 12),
                  if (mode == 'export') ...[
                    const Text(
                      '导出的 JSON 仅包含设备元数据，绝不包含密码、私钥或 SNMP 团体字。',
                      style: TextStyle(fontSize: 12),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      constraints: const BoxConstraints(maxHeight: 280),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: NetPulseTokens.of(ctx).border),
                      ),
                      child: SingleChildScrollView(
                        child: SelectableText(exportText, style: kMonoStyle.copyWith(fontSize: 11.5)),
                      ),
                    ),
                  ] else ...[
                    TextField(
                      controller: importCtrl,
                      maxLines: 9,
                      style: kMonoStyle.copyWith(fontSize: 11.5),
                      decoration: const InputDecoration(
                        hintText: '粘贴 NetPulse 导出的 device-assets JSON...',
                        alignLabelWithHint: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                    CheckboxListTile(
                      value: replaceAll,
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('覆盖现有台账（取消勾选则按 ID 合并）', style: TextStyle(fontSize: 12.5)),
                      onChanged: (v) => setDlg(() => replaceAll = v == true),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
            if (mode == 'export')
              FilledButton.icon(
                onPressed: () => copyWithToast(ctx, exportText, label: '已复制无凭据资产 JSON'),
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('复制 JSON'),
              )
            else
              FilledButton(
                onPressed: () {
                  try {
                    final parsed = DeviceAssetStore.importJson(importCtrl.text);
                    if (parsed.isEmpty) {
                      showNotice(ctx, 'JSON 中未找到有效设备条目');
                      return;
                    }
                    Navigator.pop(ctx, (parsed, replaceAll));
                  } catch (e) {
                    showNotice(ctx, '解析失败：$e');
                  }
                },
                child: const Text('确认导入'),
              ),
          ],
        ),
      ),
    );
    importCtrl.dispose();
    if (result == null || !mounted) return;
    final (items, replace) = result;
    if (replace) {
      await _persist(items);
    } else {
      final map = {for (final a in _assets) a.id: a};
      for (final a in items) {
        map[a.id] = a;
      }
      await _persist(map.values.toList());
    }
    if (mounted) showNotice(context, '已${replace ? '覆盖' : '合并'}导入 ${items.length} 条设备记录');
  }

  Future<void> _deleteAsset(DeviceAsset asset) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除资产'),
        content: Text('确认从台账移除「${asset.displayName}」？不会删除已保存的终端会话或配置快照。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _persist(_assets.where((a) => a.id != asset.id).toList());
    if (mounted) showNotice(context, '已移除「${asset.displayName}」');
  }

  IconData _roleIcon(String role) => switch (role) {
        'switch' => Icons.hub_outlined,
        'router' => Icons.router_outlined,
        'firewall' => Icons.security_rounded,
        'server' => Icons.dns_outlined,
        'ap' => Icons.wifi_tethering_rounded,
        'gateway' => Icons.alt_route_rounded,
        _ => Icons.devices_other_rounded,
      };

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final items = _filtered;

    return LayoutBuilder(
      builder: (context, c) {
        final narrow = c.maxWidth < 600;
        final headerActions = Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            NpGhostButton(
              label: '同步会话/WOL',
              icon: Icons.sync_rounded,
              height: 36,
              onPressed: () => unawaited(_importFromExisting(ctrl)),
            ),
            NpGhostButton(
              label: 'JSON 导入/导出',
              icon: Icons.import_export_rounded,
              height: 36,
              onPressed: () => unawaited(_openJsonDialog()),
            ),
            NpCtaButton(
              label: '新增设备',
              icon: Icons.add_rounded,
              height: 36,
              onPressed: () => unawaited(_openEditDialog()),
            ),
          ],
        );

        return ListView(
          padding: npPagePadding(c.maxWidth, maxContentWidth: 1120),
          children: [
            NpPageHeader(
              title: '设备资产台账',
              subtitle: '共 ${_assets.length} 台设备 · 仅存元数据（零明文凭据），一键跳转终端、诊断与快照库',
              onBack: ctrl.closeActiveTool,
              trailing: headerActions,
            ),
            const SizedBox(height: 14),
            NpCard(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: _searchCtrl,
                    onChanged: (_) => setState(() {}),
                    style: TextStyle(fontSize: 13, color: t.ink),
                    decoration: InputDecoration(
                      hintText: '搜索名称、IP、MAC、厂商、分组或标签…',
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      suffixIcon: _searchCtrl.text.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close_rounded, size: 16),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() {});
                              },
                            ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      NpDropdown<String>(
                        value: _groups.contains(_groupFilter) ? _groupFilter : '全部',
                        height: 34,
                        items: _groups.map((g) => (g, '分组：$g')).toList(),
                        onChanged: (v) => setState(() => _groupFilter = v),
                      ),
                      NpDropdown<String>(
                        value: _vendorFilter,
                        height: 34,
                        items: [
                          ('all', '全部厂商'),
                          ...kAssetVendors.map((e) => (e.$1, e.$2)),
                        ],
                        onChanged: (v) => setState(() => _vendorFilter = v),
                      ),
                      NpDropdown<String>(
                        value: _roleFilter,
                        height: 34,
                        items: [
                          ('all', '全部角色'),
                          ...kAssetRoles.map((e) => (e.$1, e.$2)),
                        ],
                        onChanged: (v) => setState(() => _roleFilter = v),
                      ),
                      if (_groupFilter != '全部' ||
                          _vendorFilter != 'all' ||
                          _roleFilter != 'all' ||
                          _searchCtrl.text.isNotEmpty)
                        NpGhostButton(
                          label: '重置筛选',
                          height: 34,
                          onPressed: () => setState(() {
                            _groupFilter = '全部';
                            _vendorFilter = 'all';
                            _roleFilter = 'all';
                            _searchCtrl.clear();
                          }),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else if (_assets.isEmpty)
              NpCard(
                child: NpEmptyState(
                  icon: Icons.inventory_2_outlined,
                  message: '资产台账还是空的。\n可点击「新增设备」手动登记，或点击「同步会话/WOL」一键导入已有主机。',
                  action: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      NpGhostButton(
                        label: '同步会话/WOL',
                        icon: Icons.sync_rounded,
                        height: 40,
                        pill: true,
                        onPressed: () => unawaited(_importFromExisting(ctrl)),
                      ),
                      NpCtaButton(
                        label: '新增第一台设备',
                        icon: Icons.add_rounded,
                        onPressed: () => unawaited(_openEditDialog()),
                      ),
                    ],
                  ),
                ),
              )
            else if (items.isEmpty)
              NpCard(
                child: const NpEmptyState(
                  icon: Icons.filter_alt_off_outlined,
                  message: '没有匹配当前筛选条件的设备。',
                ),
              )
            else
              ...items.map((a) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _buildAssetCard(context, t, ctrl, a, narrow),
                  )),
          ],
        );
      },
    );
  }

  Widget _buildAssetCard(
    BuildContext context,
    NetPulseTokens t,
    AppController ctrl,
    DeviceAsset a,
    bool narrow,
  ) {
    final hasHost = a.host.isNotEmpty;
    final hasMac = a.mac.isNotEmpty;
    final displayHost = ctrl.privacyMode && hasHost ? maskIpv4(a.host, true) : a.host;
    final displayMac = ctrl.privacyMode && hasMac ? maskMac(a.mac, true) : a.mac;

    Widget actionBtn(String label, IconData icon, VoidCallback onTap, {bool primary = false}) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
          decoration: BoxDecoration(
            color: primary ? t.accentSoft : t.surface2,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: primary ? t.accentBorder : t.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13.5, color: primary ? t.accent : t.ink2),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: primary ? FontWeight.w600 : FontWeight.w500,
                  color: primary ? t.accent : t.ink2,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return NpCard(
      padding: EdgeInsets.all(narrow ? 12 : 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              NpSquircleIcon(icon: _roleIcon(a.role), tone: NpTone.accent, size: 36),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          a.displayName,
                          style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: t.ink),
                        ),
                        NpPill(a.group, tone: NpTone.muted),
                        NpPill(assetVendorLabel(a.vendor), tone: NpTone.violet),
                        NpPill(assetRoleLabel(a.role), tone: NpTone.ok),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      children: [
                        if (hasHost)
                          InkWell(
                            onTap: () => copyWithToast(context, a.host, label: '已复制 ${a.host}'),
                            child: Text(
                              displayHost,
                              style: kMonoStyle.copyWith(fontSize: 12.5, color: t.accent, fontWeight: FontWeight.w600),
                            ),
                          ),
                        if (hasMac)
                          Text('MAC $displayMac', style: kMonoStyle.copyWith(fontSize: 11.5, color: t.muted)),
                        if (a.linkedTerminalProfileId != null)
                          const NpPill('已关联终端会话', tone: NpTone.accent),
                      ],
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '编辑',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.edit_outlined, size: 18, color: t.ink2),
                onPressed: () => unawaited(_openEditDialog(initial: a)),
              ),
              IconButton(
                tooltip: '删除',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.delete_outline_rounded, size: 18, color: t.err),
                onPressed: () => unawaited(_deleteAsset(a)),
              ),
            ],
          ),
          if (a.tags.isNotEmpty || a.note.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ...a.tags.map((tag) => NpPill('#$tag', tone: NpTone.muted)),
                if (a.note.isNotEmpty)
                  Text(a.note, style: TextStyle(fontSize: 12, color: t.muted)),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Divider(height: 1, color: t.border.withValues(alpha: 0.7)),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (hasHost || a.linkedTerminalProfileId != null) ...[
                actionBtn(
                  'SSH',
                  Icons.terminal_rounded,
                  () => ctrl.openTerminalTarget(
                    profileId: a.linkedTerminalProfileId,
                    protocol: 'ssh',
                    host: a.host,
                    port: a.sshPort,
                  ),
                  primary: true,
                ),
                actionBtn(
                  'Telnet',
                  Icons.settings_ethernet_rounded,
                  () => ctrl.openTerminalTarget(
                    protocol: 'telnet',
                    host: a.host,
                    port: a.telnetPort,
                  ),
                ),
                actionBtn(
                  'SFTP',
                  Icons.folder_open_rounded,
                  () => ctrl.openTerminalTarget(
                    profileId: a.linkedTerminalProfileId,
                    protocol: 'ssh',
                    host: a.host,
                    port: a.sshPort,
                    openSftp: true,
                  ),
                ),
              ],
              if (hasHost) ...[
                actionBtn(
                  'Ping',
                  Icons.show_chart_rounded,
                  () => ctrl.jumpToProbe(ProbeMode.ping, a.host),
                ),
                actionBtn(
                  'MTR',
                  Icons.alt_route_rounded,
                  () => ctrl.jumpToTraceroute(a.host, mtr: true),
                ),
                actionBtn(
                  'SNMP',
                  Icons.router_outlined,
                  () => ctrl.openTool(ToolIds.snmp, initialInput: a.host),
                ),
                actionBtn(
                  '打流',
                  Icons.shutter_speed_rounded,
                  () => ctrl.openBenchTarget(engine: 'netpulse', host: a.host, port: 5209),
                ),
              ],
              actionBtn(
                '快照',
                Icons.history_edu_rounded,
                () => ctrl.openSnapshotsForDevice(hasHost ? a.host : a.displayName),
              ),
              if (hasMac)
                actionBtn(
                  'WOL',
                  Icons.power_settings_new_rounded,
                  () => ctrl.openTool(ToolIds.wol, initialInput: a.mac),
                ),
              if (hasHost && PlatformInfo.isWindows)
                actionBtn(
                  'mstsc',
                  Icons.desktop_windows_outlined,
                  () async {
                    try {
                      await OpsLauncher.launchMstsc(a.host, port: a.rdpPort);
                    } catch (e) {
                      if (context.mounted) showNotice(context, '启动 mstsc 失败：$e');
                    }
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/network_models.dart';
import '../../../core/models/ops_models.dart';
import '../../../core/services/snmp_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class SnmpPage extends StatefulWidget {
  const SnmpPage({super.key});

  @override
  State<SnmpPage> createState() => _SnmpPageState();
}

class _SnmpPageState extends State<SnmpPage> {
  final _hostCtrl = TextEditingController();
  final _portCtrl = TextEditingController(text: '161');
  final _communityCtrl = TextEditingController(); // session-only, never persisted
  bool _obscureCommunity = true;
  SnmpVersion _version = SnmpVersion.v2c;
  bool _includeIfX = true;

  // SNMPv3 USM fields (session-only, never persisted)
  final _v3UserCtrl = TextEditingController();
  final _v3AuthPassCtrl = TextEditingController();
  final _v3PrivPassCtrl = TextEditingController();
  final _v3ContextCtrl = TextEditingController();
  SnmpV3SecurityLevel _v3SecLevel = SnmpV3SecurityLevel.authPriv;
  SnmpV3AuthProtocol _v3AuthProto = SnmpV3AuthProtocol.sha256;
  bool _obscureV3Pass = true;

  String _tab = 'interfaces'; // interfaces | oid
  String _ifFilter = 'all'; // all | up | down | err
  final _ifSearchCtrl = TextEditingController();

  bool _polling = false;
  bool _autoPoll = false;
  int _intervalSec = 3;
  Timer? _timer;
  bool _disposed = false;
  SnmpPollResult? _result;
  String? _error;

  // Custom OID tab
  final _oidCtrl = TextEditingController(text: '1.3.6.1.2.1.1');
  bool _oidLoading = false;
  bool _oidCancelled = false;
  List<SnmpVarBind> _oidResults = const [];
  String? _oidError;
  String _vendorFilter = '全部';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    final pending = ctrl.pending;
    if (ctrl.activeToolId == ToolIds.snmp && pending != null && pending.toolInput != null) {
      final consumed = ctrl.consumePending()!;
      if (consumed.toolInput != null && consumed.toolInput!.isNotEmpty) {
        _hostCtrl.text = consumed.toolInput!;
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _oidCancelled = true;
    _timer?.cancel();
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _communityCtrl.dispose();
    _v3UserCtrl.dispose();
    _v3AuthPassCtrl.dispose();
    _v3PrivPassCtrl.dispose();
    _v3ContextCtrl.dispose();
    _ifSearchCtrl.dispose();
    _oidCtrl.dispose();
    super.dispose();
  }

  int get _port => (int.tryParse(_portCtrl.text.trim()) ?? 161).clamp(1, 65535);

  SnmpV3Credentials? get _v3Creds => _version == SnmpVersion.v3
      ? SnmpV3Credentials(
          username: _v3UserCtrl.text.trim(),
          securityLevel: _v3SecLevel,
          authProtocol: _v3AuthProto,
          authPassphrase: _v3AuthPassCtrl.text,
          privPassphrase: _v3PrivPassCtrl.text,
          contextName: _v3ContextCtrl.text.trim(),
        )
      : null;

  String? _validateAuthInputs() {
    if (_version == SnmpVersion.v3) {
      if (_v3UserCtrl.text.trim().isEmpty) return '请输入 SNMPv3 用户名 (Security Name)';
      if (_v3SecLevel.usesAuth && _v3AuthPassCtrl.text.length < 8) {
        return 'SNMPv3 认证口令长度至少为 8 位';
      }
      if (_v3SecLevel.usesPriv && _v3PrivPassCtrl.text.length < 8) {
        return 'SNMPv3 AES-128 加密口令长度至少为 8 位';
      }
      return null;
    }
    if (_communityCtrl.text.isEmpty) {
      return '请输入只读团体字（仅本次会话使用，不落盘）';
    }
    return null;
  }

  Future<void> _pollOnce() async {
    if (_polling) return;
    final host = _hostCtrl.text.trim();
    final community = _communityCtrl.text;
    if (host.isEmpty) {
      showNotice(context, '请输入设备 IP 或域名');
      return;
    }
    final authErr = _validateAuthInputs();
    if (authErr != null) {
      showNotice(context, authErr);
      return;
    }
    setState(() {
      _polling = true;
      _error = null;
    });
    try {
      final res = await SnmpService.pollDevice(
        host: host,
        community: community,
        port: _port,
        version: _version,
        v3: _v3Creds,
        previous: _result,
        includeIfX: _includeIfX,
        isCancelled: () => _disposed,
      );
      if (mounted) setState(() => _result = res);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _polling = false);
    }
  }

  void _toggleAutoPoll() {
    if (_autoPoll) {
      _timer?.cancel();
      _timer = null;
      setState(() => _autoPoll = false);
      return;
    }
    final authErr = _validateAuthInputs();
    if (_hostCtrl.text.trim().isEmpty || authErr != null) {
      showNotice(context, authErr ?? '请先填写设备地址');
      return;
    }
    setState(() => _autoPoll = true);
    _pollOnce();
    _timer = Timer.periodic(Duration(seconds: _intervalSec), (_) {
      if (mounted && _autoPoll && !_polling) _pollOnce();
    });
  }

  Future<void> _runOid({required bool walk}) async {
    final host = _hostCtrl.text.trim();
    final community = _communityCtrl.text;
    final oid = _oidCtrl.text.trim();
    final authErr = _validateAuthInputs();
    if (host.isEmpty || oid.isEmpty || authErr != null) {
      showNotice(context, authErr ?? '请填写设备地址与 OID');
      return;
    }
    _oidCancelled = false;
    setState(() {
      _oidLoading = true;
      _oidError = null;
    });
    try {
      final rows = walk
          ? await SnmpService.walk(
              host: host,
              community: community,
              rootOid: oid,
              port: _port,
              version: _version,
              v3: _v3Creds,
              isCancelled: () => _oidCancelled || _disposed,
            )
          : await SnmpService.get(
              host: host,
              community: community,
              oids: oid.split(RegExp(r'[\s,;]+')).where((e) => e.isNotEmpty).toList(),
              port: _port,
              version: _version,
              v3: _v3Creds,
            );
      if (mounted) setState(() => _oidResults = rows);
    } catch (e) {
      if (mounted) setState(() => _oidError = '$e');
    } finally {
      if (mounted) setState(() => _oidLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final res = _result;

    return LayoutBuilder(
      builder: (context, c) => ListView(
        padding: npPagePadding(c.maxWidth),
        children: [
          NpPageHeader(
            title: 'SNMP v1 / v2c / v3 实时监控',
            subtitle: '纯 Dart UDP ASN.1/BER（含 SNMPv3 USM SHA/AES 加密认证）：系统信息、IF-MIB / 64 位接口实时速率与自定义 OID GET / WALK',
            onBack: ctrl.closeActiveTool,
          ),
          const SizedBox(height: 14),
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
                      width: 210,
                      child: TextField(
                        controller: _hostCtrl,
                        style: monoText(context, size: 13),
                        decoration: const InputDecoration(labelText: '设备 IP / 域名', hintText: '如 10.0.0.1'),
                      ),
                    ),
                    SizedBox(
                      width: 82,
                      child: TextField(
                        controller: _portCtrl,
                        keyboardType: TextInputType.number,
                        style: monoText(context, size: 13),
                        decoration: const InputDecoration(labelText: '端口', hintText: '161'),
                      ),
                    ),
                    if (_version != SnmpVersion.v3)
                      SizedBox(
                        width: 195,
                        child: TextField(
                          controller: _communityCtrl,
                          obscureText: _obscureCommunity,
                          style: monoText(context, size: 13),
                          decoration: InputDecoration(
                            labelText: '团体字 (RO)',
                            hintText: '仅本次会话使用',
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscureCommunity ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                                size: 16,
                              ),
                              onPressed: () => setState(() => _obscureCommunity = !_obscureCommunity),
                            ),
                          ),
                        ),
                      ),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: NpSegmented<SnmpVersion>(
                        value: _version,
                        items: const [
                          (SnmpVersion.v3, 'v3 USM'),
                          (SnmpVersion.v2c, 'v2c'),
                          (SnmpVersion.v1, 'v1'),
                        ],
                        onChanged: (v) => setState(() => _version = v),
                      ),
                    ),
                    if (_version == SnmpVersion.v2c || _version == SnmpVersion.v3)
                      NpFilterChip(
                        label: '64 位 ifXTable',
                        selected: _includeIfX,
                        onTap: () => setState(() => _includeIfX = !_includeIfX),
                      ),
                  ],
                ),
                if (_version == SnmpVersion.v3) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SizedBox(
                        width: 170,
                        child: TextField(
                          controller: _v3UserCtrl,
                          style: monoText(context, size: 12.5),
                          decoration: const InputDecoration(labelText: 'SNMPv3 用户名', hintText: '如 monitor_ro'),
                        ),
                      ),
                      NpDropdown<SnmpV3SecurityLevel>(
                        value: _v3SecLevel,
                        height: 38,
                        items: SnmpV3SecurityLevel.values.map((e) => (e, e.label)).toList(),
                        onChanged: (v) => setState(() => _v3SecLevel = v),
                      ),
                      if (_v3SecLevel.usesAuth) ...[
                        NpDropdown<SnmpV3AuthProtocol>(
                          value: _v3AuthProto,
                          height: 38,
                          items: SnmpV3AuthProtocol.values.map((e) => (e, '认证 ${e.label}')).toList(),
                          onChanged: (v) => setState(() => _v3AuthProto = v),
                        ),
                        SizedBox(
                          width: 175,
                          child: TextField(
                            controller: _v3AuthPassCtrl,
                            obscureText: _obscureV3Pass,
                            style: monoText(context, size: 12.5),
                            decoration: InputDecoration(
                              labelText: '认证口令 (≥8位)',
                              suffixIcon: IconButton(
                                icon: Icon(
                                  _obscureV3Pass ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                                  size: 16,
                                ),
                                onPressed: () => setState(() => _obscureV3Pass = !_obscureV3Pass),
                              ),
                            ),
                          ),
                        ),
                      ],
                      if (_v3SecLevel.usesPriv)
                        SizedBox(
                          width: 175,
                          child: TextField(
                            controller: _v3PrivPassCtrl,
                            obscureText: _obscureV3Pass,
                            style: monoText(context, size: 12.5),
                            decoration: const InputDecoration(labelText: 'AES-128 加密口令'),
                          ),
                        ),
                      SizedBox(
                        width: 130,
                        child: TextField(
                          controller: _v3ContextCtrl,
                          style: monoText(context, size: 12.5),
                          decoration: const InputDecoration(labelText: 'Context (可选)'),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    Text(
                      _version == SnmpVersion.v3
                          ? 'SNMPv3 USM：支持 RFC 3414 引擎自动发现、MD5/SHA-1/SHA-256 认证与 AES-128-CFB 加密；口令仅限本次会话不落盘。'
                          : '安全提示：SNMP v1/v2c 团体字为明文传输，建议生产环境优先选用 SNMPv3 authPriv 或配合只读 ACL；本工具不落盘保存凭据。',
                      style: TextStyle(fontSize: 11.5, color: t.muted),
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        NpDropdown<int>(
                          value: _intervalSec,
                          height: 36,
                          items: const [(2, '每 2 秒'), (3, '每 3 秒'), (5, '每 5 秒'), (10, '每 10 秒')],
                          onChanged: (v) {
                            setState(() => _intervalSec = v);
                            if (_autoPoll) {
                              _timer?.cancel();
                              _timer = Timer.periodic(Duration(seconds: v), (_) {
                                if (mounted && _autoPoll && !_polling) _pollOnce();
                              });
                            }
                          },
                        ),
                        NpGhostButton(
                          label: _autoPoll ? '停止轮询' : '持续轮询',
                          icon: _autoPoll ? Icons.pause_rounded : Icons.autorenew_rounded,
                          height: 36,
                          onPressed: _toggleAutoPoll,
                        ),
                        NpCtaButton(
                          label: '立即采集',
                          icon: Icons.radar_rounded,
                          height: 36,
                          loading: _polling,
                          onPressed: _polling ? null : _pollOnce,
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerLeft,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: NpSegmented<String>(
                value: _tab,
                items: [
                  ('interfaces', res == null ? '系统与接口表' : '系统与接口表 (${res.interfaces.length})'),
                  ('oid', '自定义 OID (GET/WALK)'),
                ],
                onChanged: (v) => setState(() => _tab = v),
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (_tab == 'interfaces')
            _buildInterfacesTab(context, t, res)
          else
            _buildOidTab(context, t),
        ],
      ),
    );
  }

  Widget _buildInterfacesTab(BuildContext context, NetPulseTokens t, SnmpPollResult? res) {
    if (_error != null && res == null) {
      return NpBanner(message: _error!, tone: NpTone.err);
    }
    if (res == null) {
      return const NpCard(
        child: NpEmptyState(
          icon: Icons.router_outlined,
          message: '填写设备 IP 与只读团体字后点击「立即采集」；连续采集两次即可计算各端口实时 Rx / Tx Mbps 速率（支持千兆/万兆 64 位计数器）',
        ),
      );
    }

    final q = _ifSearchCtrl.text.trim().toLowerCase();
    final upCount = res.interfaces.where((i) => i.isUp).length;
    final downCount = res.interfaces.length - upCount;
    final errCount = res.interfaces.where((i) => i.totalErrors > 0 || i.totalDiscards > 0).length;

    final filtered = res.interfaces.where((i) {
      if (_ifFilter == 'up' && !i.isUp) return false;
      if (_ifFilter == 'down' && i.isUp) return false;
      if (_ifFilter == 'err' && i.totalErrors == 0 && i.totalDiscards == 0) return false;
      if (q.isEmpty) return true;
      return '${i.index} ${i.displayName} ${i.descr} ${i.alias ?? ""} ${i.mac ?? ""}'
          .toLowerCase()
          .contains(q);
    }).toList();

    final sys = res.system;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_error != null) ...[
          NpBanner(message: '最近一次轮询失败：$_error', tone: NpTone.warn),
          const SizedBox(height: 10),
        ],
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    sys.name?.isNotEmpty == true ? sys.name! : res.host,
                    style: monoText(context, size: 15, weight: FontWeight.w800, color: t.ink),
                  ),
                  NpPill(res.version.label, tone: NpTone.accent),
                  NpPill(res.used64Bit ? '64-bit HC' : '32-bit', tone: res.used64Bit ? NpTone.ok : NpTone.warn),
                  NpPill('${res.elapsedMs} ms', mono: true),
                  if (_autoPoll) NpPill('轮询中 · 每 ${_intervalSec}s', tone: NpTone.ok, dot: true),
                ],
              ),
              const SizedBox(height: 8),
              if (sys.descr != null && sys.descr!.isNotEmpty)
                Text(sys.descr!, style: TextStyle(fontSize: 12, color: t.ink2)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 16,
                runSpacing: 4,
                children: [
                  Text('运行时长：${sys.upTimeText ?? "—"}', style: monoText(context, size: 12, color: t.muted)),
                  if (sys.location != null && sys.location!.isNotEmpty)
                    Text('位置：${sys.location}', style: TextStyle(fontSize: 12, color: t.muted)),
                  if (sys.contact != null && sys.contact!.isNotEmpty)
                    Text('联系人：${sys.contact}', style: TextStyle(fontSize: 12, color: t.muted)),
                  Text('采集时间：${formatTimeHms(res.timestamp)}', style: monoText(context, size: 12, color: t.muted)),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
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
                        NpFilterChip(label: '全部', count: res.interfaces.length, selected: _ifFilter == 'all', onTap: () => setState(() => _ifFilter = 'all')),
                        NpFilterChip(label: 'UP', count: upCount, selected: _ifFilter == 'up', onTap: () => setState(() => _ifFilter = 'up')),
                        NpFilterChip(label: 'DOWN', count: downCount, selected: _ifFilter == 'down', onTap: () => setState(() => _ifFilter = 'down')),
                        NpFilterChip(label: '有错包/丢包', count: errCount, selected: _ifFilter == 'err', onTap: () => setState(() => _ifFilter = 'err')),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SizedBox(
                          width: 170,
                          child: TextField(
                            controller: _ifSearchCtrl,
                            onChanged: (_) => setState(() {}),
                            style: TextStyle(fontSize: 12, color: t.ink),
                            decoration: const InputDecoration(hintText: '过滤接口名/描述...', isDense: true),
                          ),
                        ),
                        NpGhostButton(
                          label: '复制 CSV',
                          height: 32,
                          onPressed: () => copyWithToast(context, SnmpService.exportInterfacesCsv(filtered), label: '已复制接口 CSV'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: t.border),
              if (filtered.isEmpty)
                const NpEmptyState(message: '没有符合筛选条件的接口')
              else
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    headingRowHeight: 34,
                    dataRowMinHeight: 36,
                    dataRowMaxHeight: 44,
                    columnSpacing: 16,
                    columns: const [
                      DataColumn(label: Text('#'), numeric: true),
                      DataColumn(label: Text('接口')),
                      DataColumn(label: Text('状态')),
                      DataColumn(label: Text('速率'), numeric: true),
                      DataColumn(label: Text('Rx (Mbps)'), numeric: true),
                      DataColumn(label: Text('Tx (Mbps)'), numeric: true),
                      DataColumn(label: Text('利用率'), numeric: true),
                      DataColumn(label: Text('错包 (Δ)'), numeric: true),
                      DataColumn(label: Text('丢包 (Δ)'), numeric: true),
                      DataColumn(label: Text('MTU'), numeric: true),
                      DataColumn(label: Text('描述 / MAC')),
                    ],
                    rows: filtered.map((i) {
                      final tone = i.isUp ? NpTone.ok : (i.isAdminDown ? NpTone.muted : NpTone.err);
                      final hasNewErr = (i.deltaErrors ?? 0) > 0;
                      final hasNewDrop = (i.deltaDiscards ?? 0) > 0;
                      final util = i.utilizationPct;
                      return DataRow(cells: [
                        DataCell(Text('${i.index}', style: monoText(context, size: 11.5, color: t.muted))),
                        DataCell(Text(i.displayName, style: monoText(context, size: 12, weight: FontWeight.w600))),
                        DataCell(NpPill(i.operLabel, tone: tone, rounded: false)),
                        DataCell(Text(i.speedLabel, style: monoText(context, size: 12))),
                        DataCell(Text(
                          i.rxMbps != null ? i.rxMbps!.toStringAsFixed(2) : '—',
                          style: monoText(context, size: 12, color: (i.rxMbps ?? 0) > 0 ? t.ok : t.muted),
                        )),
                        DataCell(Text(
                          i.txMbps != null ? i.txMbps!.toStringAsFixed(2) : '—',
                          style: monoText(context, size: 12, color: (i.txMbps ?? 0) > 0 ? t.chart1 : t.muted),
                        )),
                        DataCell(Text(
                          util != null ? '${util.toStringAsFixed(1)}%' : '—',
                          style: monoText(
                            context,
                            size: 12,
                            color: (util ?? 0) >= 80 ? t.err : ((util ?? 0) >= 50 ? t.warn : t.muted),
                          ),
                        )),
                        DataCell(Text(
                          '${i.totalErrors}${hasNewErr ? " (+${i.deltaErrors})" : ""}',
                          style: monoText(context, size: 12, color: hasNewErr ? t.err : (i.totalErrors > 0 ? t.warn : t.muted)),
                        )),
                        DataCell(Text(
                          '${i.totalDiscards}${hasNewDrop ? " (+${i.deltaDiscards})" : ""}',
                          style: monoText(context, size: 12, color: hasNewDrop ? t.err : (i.totalDiscards > 0 ? t.warn : t.muted)),
                        )),
                        DataCell(Text('${i.mtu ?? "—"}', style: monoText(context, size: 12, color: t.muted))),
                        DataCell(Text(
                          (i.alias != null && i.alias!.isNotEmpty) ? i.alias! : (i.mac ?? '—'),
                          style: TextStyle(fontSize: 12, color: t.ink2),
                        )),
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

  Widget _buildOidTab(BuildContext context, NetPulseTokens t) {
    final vendors = ['全部', '通用', 'Cisco', 'Huawei', 'H3C', 'Juniper', 'Linux'];
    final presets = _vendorFilter == '全部'
        ? kSnmpOidPresets
        : kSnmpOidPresets.where((p) => p.vendor == _vendorFilter).toList();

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
                    width: 280,
                    child: TextField(
                      controller: _oidCtrl,
                      style: monoText(context, size: 13),
                      decoration: const InputDecoration(
                        labelText: 'OID（GET 支持逗号/空格分隔多个）',
                        hintText: '1.3.6.1.2.1.1.1.0',
                      ),
                    ),
                  ),
                  NpCtaButton(
                    label: 'GET',
                    height: 36,
                    onPressed: _oidLoading ? null : () => _runOid(walk: false),
                  ),
                  NpGhostButton(
                    label: _oidLoading ? 'WALK 中...' : 'WALK 子树',
                    icon: Icons.account_tree_outlined,
                    height: 36,
                    onPressed: _oidLoading ? null : () => _runOid(walk: true),
                  ),
                  if (_oidLoading)
                    NpGhostButton(
                      label: '中止',
                      height: 36,
                      onPressed: () => setState(() => _oidCancelled = true),
                    ),
                  if (_oidResults.isNotEmpty)
                    NpGhostButton(
                      label: '复制 TSV',
                      height: 36,
                      onPressed: () => copyWithToast(context, SnmpService.exportVarBindsTsv(_oidResults), label: '已复制 OID 结果'),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final v in vendors) ...[
                      NpFilterChip(
                        label: v,
                        selected: _vendorFilter == v,
                        onTap: () => setState(() => _vendorFilter = v),
                      ),
                      const SizedBox(width: 6),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final p in presets)
                    Tooltip(
                      message: '${p.label} · ${p.oid}',
                      child: NpFilterChip(
                        label: '${p.vendor} · ${p.label.split(" (").first}',
                        selected: _oidCtrl.text.trim() == p.oid,
                        onTap: () => setState(() => _oidCtrl.text = p.oid),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (_oidError != null) ...[
          NpBanner(message: _oidError!, tone: NpTone.err),
          const SizedBox(height: 10),
        ],
        NpCard(
          padding: EdgeInsets.zero,
          child: _oidResults.isEmpty
              ? const NpEmptyState(message: '选择上方预设或输入 OID 后点击 GET / WALK')
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    headingRowHeight: 34,
                    dataRowMinHeight: 32,
                    dataRowMaxHeight: 40,
                    columnSpacing: 16,
                    columns: const [
                      DataColumn(label: Text('OID')),
                      DataColumn(label: Text('类型')),
                      DataColumn(label: Text('值')),
                    ],
                    rows: _oidResults
                        .map((vb) => DataRow(cells: [
                              DataCell(InkWell(
                                onTap: () => copyWithToast(context, vb.oid),
                                child: Text(vb.oid, style: monoText(context, size: 12, color: t.accent)),
                              )),
                              DataCell(NpPill(vb.typeLabel, tone: vb.isException ? NpTone.warn : NpTone.muted, rounded: false)),
                              DataCell(InkWell(
                                onTap: () => copyWithToast(context, vb.displayValue),
                                child: Text(vb.displayValue, style: monoText(context, size: 12)),
                              )),
                            ]))
                        .toList(),
                  ),
                ),
        ),
      ],
    );
  }
}

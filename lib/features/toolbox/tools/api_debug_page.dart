import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/v2_models.dart';
import '../../../core/services/api_debug_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class _MultipartDraft {
  _MultipartDraft({
    String name = '',
    String value = '',
    this.isFile = false,
    this.filePath = '',
    this.fileName = '',
  })  : nameCtrl = TextEditingController(text: name),
        valCtrl = TextEditingController(text: value);

  final TextEditingController nameCtrl;
  final TextEditingController valCtrl;
  bool isFile;
  String filePath;
  String fileName;
  Uint8List? fileBytes;
  bool enabled = true;

  ApiMultipartField toModel() => ApiMultipartField(
        name: nameCtrl.text,
        value: valCtrl.text,
        isFile: isFile,
        filePath: filePath,
        fileName: fileName,
        fileBytes: fileBytes,
        enabled: enabled,
      );

  void dispose() {
    nameCtrl.dispose();
    valCtrl.dispose();
  }
}

class _KvDraft {
  _KvDraft({String key = '', String value = '', this.enabled = true})
      : keyCtrl = TextEditingController(text: key),
        valCtrl = TextEditingController(text: value);

  final TextEditingController keyCtrl;
  final TextEditingController valCtrl;
  bool enabled;

  ApiKeyValue toModel() => ApiKeyValue(
        key: keyCtrl.text,
        value: valCtrl.text,
        enabled: enabled,
      );

  void dispose() {
    keyCtrl.dispose();
    valCtrl.dispose();
  }
}

class ApiDebugPage extends StatefulWidget {
  const ApiDebugPage({super.key});

  @override
  State<ApiDebugPage> createState() => _ApiDebugPageState();
}

class _ApiDebugPageState extends State<ApiDebugPage> {
  static const _methods = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS'];

  String _activeId = kDefaultApiCollection.first.id;
  String _name = kDefaultApiCollection.first.name;
  String _method = kDefaultApiCollection.first.method;
  final _urlCtrl = TextEditingController(text: kDefaultApiCollection.first.url);
  final _bodyCtrl = TextEditingController(text: kDefaultApiCollection.first.body);
  String _bodyType = kDefaultApiCollection.first.bodyType;
  ApiAuthType _authType = ApiAuthType.none;
  final _authTokenCtrl = TextEditingController();
  final _authKeyNameCtrl = TextEditingController(text: 'X-API-Key');
  final _authUserCtrl = TextEditingController();
  final _authPassCtrl = TextEditingController();

  final List<_KvDraft> _params = [];
  final List<_KvDraft> _headers = [];
  final List<_MultipartDraft> _multipart = [];

  String _proxyMode = 'system'; // system | direct | http
  final _proxyHostCtrl = TextEditingController(text: '127.0.0.1');
  final _proxyPortCtrl = TextEditingController(text: '7890');
  bool _allowInsecureTls = false;

  bool _showSidebar = true;
  bool _sideBySide = true;
  String _sidebarTab = 'collection'; // collection | history
  String _reqTab = 'params'; // params | body | headers | auth
  String _resTab = 'body'; // body | headers
  bool _sending = false;
  ApiResponseResult? _response;
  bool _loadedInitial = false;

  @override
  void initState() {
    super.initState();
    _loadItem(kDefaultApiCollection.first, notify: false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    if (!_loadedInitial && ctrl.apiCollection.isNotEmpty) {
      _loadedInitial = true;
      _loadItem(ctrl.apiCollection.first, notify: false);
    }
    final pending = ctrl.pending;
    if (pending?.apiDraft != null) {
      final consumed = ctrl.consumePending()!;
      _loadItem(consumed.apiDraft!, notify: false);
      _response = consumed.apiPreviewResponse;
    }
  }

  void _clearMultipartList(List<_MultipartDraft> list) {
    for (final d in list) {
      d.dispose();
    }
    list.clear();
  }

  void _clearDraftList(List<_KvDraft> list) {
    for (final d in list) {
      d.dispose();
    }
    list.clear();
  }

  void _loadItem(ApiRequestItem item, {bool notify = true}) {
    _activeId = item.id;
    _name = item.name;
    _method = _methods.contains(item.method) ? item.method : 'GET';
    _urlCtrl.text = item.url;
    _bodyCtrl.text = item.body;
    _bodyType = item.bodyType;
    _authType = item.authType;
    _authTokenCtrl.text = item.authToken;
    _authKeyNameCtrl.text = item.authKeyName.isEmpty ? 'X-API-Key' : item.authKeyName;
    _authUserCtrl.text = item.authUsername;
    _authPassCtrl.text = item.authPassword;

    _clearDraftList(_params);
    for (final p in item.params) {
      _params.add(_KvDraft(key: p.key, value: p.value, enabled: p.enabled));
    }
    if (_params.isEmpty) _params.add(_KvDraft());

    _clearDraftList(_headers);
    for (final h in item.headers) {
      _headers.add(_KvDraft(key: h.key, value: h.value, enabled: h.enabled));
    }
    if (_headers.isEmpty) _headers.add(_KvDraft(key: 'Accept', value: 'application/json'));
    if (_multipart.isEmpty) _multipart.add(_MultipartDraft());

    if (_method != 'GET' && _method != 'HEAD' && _bodyCtrl.text.isNotEmpty) {
      _reqTab = 'body';
    }
    if (notify) setState(() {});
  }

  ApiRequestItem _currentRequest() {
    return ApiRequestItem(
      id: _activeId,
      name: _name,
      method: _method,
      url: _urlCtrl.text.trim(),
      params: _params.map((e) => e.toModel()).where((e) => e.key.isNotEmpty || e.value.isNotEmpty).toList(),
      headers: _headers.map((e) => e.toModel()).where((e) => e.key.isNotEmpty || e.value.isNotEmpty).toList(),
      body: _bodyCtrl.text,
      bodyType: _bodyType,
      authType: _authType,
      authToken: _authTokenCtrl.text,
      authKeyName: _authKeyNameCtrl.text.trim().isEmpty ? 'X-API-Key' : _authKeyNameCtrl.text.trim(),
      authUsername: _authUserCtrl.text,
      authPassword: _authPassCtrl.text,
    );
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _bodyCtrl.dispose();
    _authTokenCtrl.dispose();
    _authKeyNameCtrl.dispose();
    _authUserCtrl.dispose();
    _authPassCtrl.dispose();
    _proxyHostCtrl.dispose();
    _proxyPortCtrl.dispose();
    _clearDraftList(_params);
    _clearDraftList(_headers);
    _clearMultipartList(_multipart);
    super.dispose();
  }

  Color _methodColor(NetPulseTokens t, String method) => switch (method) {
        'GET' => t.ok,
        'POST' => t.warn,
        'PUT' => t.accent,
        'PATCH' => t.violet,
        'DELETE' => t.err,
        _ => t.muted,
      };

  Future<void> _send(AppController ctrl) async {
    if (_sending) return;
    if (ctrl.offlineMode) {
      showNotice(context, '当前处于纯离线模式，请先在设置中关闭后再发送网络请求');
      return;
    }
    final req = _currentRequest();
    setState(() => _sending = true);
    final res = await ApiDebugService.send(
      req,
      env: ctrl.apiEnvVars,
      proxyMode: _proxyMode,
      proxyHost: _proxyHostCtrl.text.trim(),
      proxyPort: int.tryParse(_proxyPortCtrl.text.trim()) ?? 7890,
      allowInsecureTls: _allowInsecureTls,
      multipartFields: _multipart.map((e) => e.toModel()).toList(),
    );
    if (!mounted) return;
    ctrl.addApiHistory(req);
    setState(() {
      _sending = false;
      _response = res;
    });
  }

  Future<void> _importCurlDialog() async {
    final inputCtrl = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导入 cURL 命令'),
        content: SizedBox(
          width: 480,
          child: TextField(
            controller: inputCtrl,
            maxLines: 8,
            autofocus: true,
            style: monoText(ctx, size: 12),
            decoration: const InputDecoration(
              hintText: "粘贴 curl -X POST 'https://api.example.com' -H 'Authorization: Bearer ...' -d '{\"a\":1}'",
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          NpCtaButton(label: '解析并载入', height: 36, onPressed: () => Navigator.pop(ctx, inputCtrl.text)),
        ],
      ),
    );
    inputCtrl.dispose();
    if (raw == null || raw.trim().isEmpty || !mounted) return;
    final parsed = ApiDebugService.parseCurl(raw);
    if (parsed.error != null || parsed.request == null) {
      showNotice(context, parsed.error ?? '解析 cURL 失败');
      return;
    }
    _clearMultipartList(_multipart);
    for (final mf in parsed.multipartFields) {
      _multipart.add(_MultipartDraft(
        name: mf.name,
        value: mf.value,
        isFile: mf.isFile,
        filePath: mf.filePath,
        fileName: mf.fileName,
      ));
    }
    if (_multipart.isEmpty) _multipart.add(_MultipartDraft());
    _allowInsecureTls = parsed.insecure;
    _loadItem(parsed.request!);
    showNotice(context, '已从 cURL 载入 ${parsed.request!.method} 请求');
  }

  Future<void> _pickMultipartFile(_MultipartDraft row) async {
    try {
      final picked = await openFile();
      if (picked == null || !mounted) return;
      final bytes = await picked.readAsBytes();
      if (bytes.length > ApiDebugService.maxMultipartFileBytes) {
        if (mounted) showNotice(context, '单个附件大小不能超过 20 MB');
        return;
      }
      setState(() {
        row.fileName = picked.name;
        row.filePath = picked.path;
        row.fileBytes = bytes;
      });
    } catch (e) {
      if (mounted) showNotice(context, '选择文件失败：$e');
    }
  }

  Future<void> _saveToCollection(AppController ctrl) async {
    final nameCtrl = TextEditingController(text: _name.isEmpty ? '新建请求' : _name);
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('保存到集合'),
        content: SizedBox(
          width: 360,
          child: TextField(
            controller: nameCtrl,
            autofocus: true,
            decoration: const InputDecoration(hintText: '输入请求名称'),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          NpCtaButton(label: '保存', height: 36, onPressed: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    if (saved == true && mounted) {
      final name = nameCtrl.text.trim().isEmpty ? '未命名请求' : nameCtrl.text.trim();
      setState(() {
        _name = name;
        if (_activeId.startsWith('hist_') || _activeId.startsWith('draft_')) {
          _activeId = 'req_${DateTime.now().microsecondsSinceEpoch}';
        }
      });
      ctrl.saveApiRequest(_currentRequest());
      showNotice(context, '已保存「$name」到集合');
    }
    nameCtrl.dispose();
  }

  Future<void> _openEnvDialog(AppController ctrl) async {
    final drafts = ctrl.apiEnvVars.entries
        .map((e) => _KvDraft(key: e.key, value: e.value))
        .toList();
    if (drafts.isEmpty) drafts.add(_KvDraft(key: 'baseUrl', value: 'https://api.example.com'));

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('环境变量（支持 {{变量名}} 替换）'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text(
                        '含 token / key / secret / password 等敏感变量默认仅存当前会话内存；解锁加密凭据库后才会 AES-256-GCM 加密持久化。',
                        style: TextStyle(fontSize: 11.5, color: NetPulseTokens.of(ctx).muted),
                      ),
                    ),
                  ),
                  for (var i = 0; i < drafts.length; i++) ...[
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: drafts[i].keyCtrl,
                            style: monoText(ctx, size: 12),
                            decoration: const InputDecoration(hintText: '变量名'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: drafts[i].valCtrl,
                            style: monoText(ctx, size: 12),
                            decoration: const InputDecoration(hintText: '值'),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline_rounded, size: 16),
                          onPressed: () {
                            setLocal(() {
                              drafts[i].dispose();
                              drafts.removeAt(i);
                            });
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                  ],
                  Align(
                    alignment: Alignment.centerLeft,
                    child: NpGhostButton(
                      label: '添加变量',
                      height: 30,
                      icon: Icons.add_rounded,
                      onPressed: () => setLocal(() => drafts.add(_KvDraft())),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            NpCtaButton(label: '保存', height: 36, onPressed: () => Navigator.pop(ctx, true)),
          ],
        ),
      ),
    );
    if (ok == true && mounted) {
      final map = <String, String>{};
      for (final d in drafts) {
        final k = d.keyCtrl.text.trim();
        if (k.isNotEmpty) map[k] = d.valCtrl.text;
      }
      ctrl.saveApiEnvVars(map);
      showNotice(context, '已保存 ${map.length} 个环境变量');
    }
    _clearDraftList(drafts);
  }

  void _newRequest() {
    _loadItem(ApiRequestItem(
      id: 'req_${DateTime.now().microsecondsSinceEpoch}',
      name: '新建请求',
      method: 'GET',
      url: 'https://',
      headers: const [ApiKeyValue(key: 'Accept', value: 'application/json')],
      bodyType: 'none',
    ));
    setState(() => _response = null);
  }

  void _formatBodyJson() {
    try {
      final obj = jsonDecode(_bodyCtrl.text);
      _bodyCtrl.text = const JsonEncoder.withIndent('  ').convert(obj);
      showNotice(context, '已格式化 JSON');
    } catch (_) {
      showNotice(context, '当前请求体不是有效的 JSON');
    }
  }

  void _openMobileCollectionSheet(AppController ctrl) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.72),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('集合与历史', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                      IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      child: _buildSidebarContent(
                        ctx,
                        ctrl,
                        onSelect: (it) {
                          _loadItem(it);
                          Navigator.pop(ctx);
                        },
                        onChanged: () => setLocal(() {}),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSidebarContent(
    BuildContext context,
    AppController ctrl, {
    required ValueChanged<ApiRequestItem> onSelect,
    VoidCallback? onChanged,
  }) {
    final t = NetPulseTokens.of(context);
    final items = _sidebarTab == 'collection' ? ctrl.apiCollection : ctrl.apiHistory;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: () {
                  setState(() => _sidebarTab = 'collection');
                  onChanged?.call();
                },
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _sidebarTab == 'collection' ? t.accentSoft : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '集合 (${ctrl.apiCollection.length})',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: _sidebarTab == 'collection' ? t.accent : t.muted,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: InkWell(
                onTap: () {
                  setState(() => _sidebarTab = 'history');
                  onChanged?.call();
                },
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _sidebarTab == 'history' ? t.accentSoft : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '历史 (${ctrl.apiHistory.length})',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: _sidebarTab == 'history' ? t.accent : t.muted,
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: _sidebarTab == 'history' ? '清空历史记录' : '新建请求',
              visualDensity: VisualDensity.compact,
              icon: Icon(
                _sidebarTab == 'history' ? Icons.delete_sweep_outlined : Icons.add_rounded,
                size: 18,
              ),
              onPressed: () {
                if (_sidebarTab == 'history') {
                  if (ctrl.apiHistory.isEmpty) {
                    showNotice(context, '暂无历史记录');
                    return;
                  }
                  ctrl.clearApiHistory();
                  onChanged?.call();
                  showNotice(context, '已彻底清空 API 请求历史');
                } else {
                  _newRequest();
                  onChanged?.call();
                }
              },
            ),
          ],
        ),
        if (_sidebarTab == 'history')
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '历史记录已自动脱敏，不持久化 Token / 密码 / Cookie',
              style: TextStyle(fontSize: 11, color: t.muted),
            ),
          ),
        const SizedBox(height: 8),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              _sidebarTab == 'collection' ? '暂无收藏请求' : '发送请求后将记录在此',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: t.muted),
            ),
          )
        else
          for (final it in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Material(
                color: it.id == _activeId ? t.accentSoft : Colors.transparent,
                borderRadius: BorderRadius.circular(9),
                child: InkWell(
                  onTap: () => onSelect(it),
                  borderRadius: BorderRadius.circular(9),
                  hoverColor: t.surfaceHover,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 40,
                          child: Text(
                            switch (it.method) {
                              'DELETE' => 'DEL',
                              'OPTIONS' => 'OPT',
                              'PATCH' => 'PAT',
                              _ => it.method,
                            },
                            style: monoText(
                              context,
                              size: 11,
                              weight: FontWeight.w700,
                              color: _methodColor(t, it.method),
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            it.name.isEmpty ? it.url : it.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: it.id == _activeId ? FontWeight.w600 : FontWeight.w500,
                              color: t.ink,
                            ),
                          ),
                        ),
                        if (_sidebarTab == 'collection')
                          InkWell(
                            onTap: () {
                              ctrl.deleteApiRequest(it.id);
                              onChanged?.call();
                            },
                            child: Icon(Icons.close_rounded, size: 14, color: t.muted.withValues(alpha: 0.7)),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
      ],
    );
  }

  Widget _buildKvEditor(BuildContext context, List<_KvDraft> list, String keyHint) {
    final t = NetPulseTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < list.length; i++) ...[
          Row(
            children: [
              Checkbox(
                value: list[i].enabled,
                visualDensity: VisualDensity.compact,
                onChanged: (v) => setState(() => list[i].enabled = v ?? true),
              ),
              Expanded(
                flex: 4,
                child: TextField(
                  controller: list[i].keyCtrl,
                  style: monoText(context, size: 12),
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(hintText: keyHint),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 5,
                child: TextField(
                  controller: list[i].valCtrl,
                  style: monoText(context, size: 12),
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(hintText: '值'),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.delete_outline_rounded, size: 16, color: t.muted),
                onPressed: list.length <= 1
                    ? () => setState(() {
                          list[0].keyCtrl.clear();
                          list[0].valCtrl.clear();
                        })
                    : () => setState(() {
                          list[i].dispose();
                          list.removeAt(i);
                        }),
              ),
            ],
          ),
          const SizedBox(height: 6),
        ],
        NpGhostButton(
          label: '新增一行',
          height: 30,
          icon: Icons.add_rounded,
          onPressed: () => setState(() => list.add(_KvDraft())),
        ),
      ],
    );
  }

  Widget _buildRequestPane(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final paramCount = _params.where((e) => e.enabled && e.keyCtrl.text.trim().isNotEmpty).length;
    final headerCount = _headers.where((e) => e.enabled && e.keyCtrl.text.trim().isNotEmpty).length;
    final tabs = <(String, String)>[
      ('params', paramCount > 0 ? 'Params $paramCount' : 'Params'),
      ('body', 'Body'),
      ('headers', headerCount > 0 ? 'Headers $headerCount' : 'Headers'),
      ('auth', 'Auth'),
    ];

    Widget content;
    if (_reqTab == 'params') {
      content = _buildKvEditor(context, _params, '参数名');
    } else if (_reqTab == 'headers') {
      content = _buildKvEditor(context, _headers, 'Header 名称');
    } else if (_reqTab == 'body') {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: NpSegmented<String>(
                  value: _bodyType,
                  items: const [
                    ('none', 'None'),
                    ('json', 'JSON'),
                    ('text', 'Text'),
                    ('form', 'Form'),
                    ('multipart', 'Multipart'),
                  ],
                  onChanged: (v) => setState(() => _bodyType = v),
                ),
              ),
              if (_bodyType == 'json')
                NpGhostButton(
                  label: '格式化',
                  height: 30,
                  icon: Icons.auto_fix_high_rounded,
                  onPressed: _formatBodyJson,
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (_bodyType == 'none')
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Text('当前请求不包含 Body', style: TextStyle(fontSize: 12, color: t.muted)),
            )
          else if (_bodyType == 'multipart')
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < _multipart.length; i++) ...[
                  Row(
                    children: [
                      Checkbox(
                        value: _multipart[i].enabled,
                        visualDensity: VisualDensity.compact,
                        onChanged: (v) => setState(() => _multipart[i].enabled = v ?? true),
                      ),
                      Expanded(
                        flex: 3,
                        child: TextField(
                          controller: _multipart[i].nameCtrl,
                          style: monoText(context, size: 12),
                          decoration: const InputDecoration(hintText: '字段名'),
                        ),
                      ),
                      const SizedBox(width: 6),
                      NpDropdown<bool>(
                        value: _multipart[i].isFile,
                        height: 36,
                        items: const [(false, '文本'), (true, '文件')],
                        onChanged: (v) => setState(() => _multipart[i].isFile = v),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        flex: 4,
                        child: _multipart[i].isFile
                            ? NpGhostButton(
                                label: _multipart[i].fileName.isEmpty
                                    ? '选择附件 (≤20MB)'
                                    : '${_multipart[i].fileName}${_multipart[i].fileBytes != null ? " (${formatBytes(_multipart[i].fileBytes!.length)})" : ""}',
                                icon: Icons.attach_file_rounded,
                                height: 36,
                                onPressed: () => _pickMultipartFile(_multipart[i]),
                              )
                            : TextField(
                                controller: _multipart[i].valCtrl,
                                style: monoText(context, size: 12),
                                decoration: const InputDecoration(hintText: '字段值'),
                              ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: Icon(Icons.delete_outline_rounded, size: 16, color: t.muted),
                        onPressed: _multipart.length <= 1
                            ? () => setState(() {
                                  _multipart[0].nameCtrl.clear();
                                  _multipart[0].valCtrl.clear();
                                  _multipart[0].filePath = '';
                                  _multipart[0].fileName = '';
                                  _multipart[0].fileBytes = null;
                                })
                            : () => setState(() {
                                  _multipart[i].dispose();
                                  _multipart.removeAt(i);
                                }),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                ],
                NpGhostButton(
                  label: '新增表单项',
                  height: 30,
                  icon: Icons.add_rounded,
                  onPressed: () => setState(() => _multipart.add(_MultipartDraft())),
                ),
              ],
            )
          else
            TextField(
              controller: _bodyCtrl,
              maxLines: 9,
              style: monoText(context, size: 12),
              decoration: InputDecoration(
                hintText: _bodyType == 'json' ? '{\n  "key": "value"\n}' : '输入请求体内容...',
              ),
            ),
        ],
      );
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          NpDropdown<ApiAuthType>(
            value: _authType,
            items: const [
              (ApiAuthType.none, 'None（无认证）'),
              (ApiAuthType.bearer, 'Bearer Token'),
              (ApiAuthType.apiKey, 'API Key'),
              (ApiAuthType.basic, 'Basic Auth'),
            ],
            onChanged: (v) => setState(() => _authType = v),
          ),
          const SizedBox(height: 10),
          if (_authType == ApiAuthType.none)
            Text('当前请求不附带认证头。', style: TextStyle(fontSize: 12, color: t.muted))
          else if (_authType == ApiAuthType.bearer)
            TextField(
              controller: _authTokenCtrl,
              style: monoText(context, size: 12),
              decoration: const InputDecoration(hintText: '粘贴 Token（支持 {{apiToken}}）'),
            )
          else if (_authType == ApiAuthType.apiKey) ...[
            TextField(
              controller: _authKeyNameCtrl,
              style: monoText(context, size: 12),
              decoration: const InputDecoration(hintText: 'Header 名称，如 X-API-Key'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _authTokenCtrl,
              style: monoText(context, size: 12),
              decoration: const InputDecoration(hintText: 'API Key 值'),
            ),
          ] else ...[
            TextField(
              controller: _authUserCtrl,
              style: monoText(context, size: 12),
              decoration: const InputDecoration(hintText: '用户名'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _authPassCtrl,
              obscureText: true,
              style: monoText(context, size: 12),
              decoration: const InputDecoration(hintText: '密码'),
            ),
          ],
        ],
      );
    }

    return NpCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.only(bottom: 8),
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final tab in tabs)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: InkWell(
                        onTap: () => setState(() => _reqTab = tab.$1),
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: _reqTab == tab.$1 ? t.accentSoft : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            tab.$2,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: _reqTab == tab.$1 ? FontWeight.w600 : FontWeight.w500,
                              color: _reqTab == tab.$1 ? t.accent : t.muted,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          content,
        ],
      ),
    );
  }

  Widget _buildResponsePane(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final res = _response;
    final statusColor = res == null
        ? t.muted
        : (res.isOk ? t.ok : (res.isRedirect ? t.accent : t.err));

    return NpCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.only(bottom: 8),
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
            child: Wrap(
              spacing: 10,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final tab in [
                      ('body', res?.prettyBody != null ? 'JSON' : 'Body'),
                      ('headers', 'Headers${res != null ? ' ${res.headers.length}' : ''}'),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: InkWell(
                          onTap: () => setState(() => _resTab = tab.$1),
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: _resTab == tab.$1 ? t.accentSoft : Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              tab.$2,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: _resTab == tab.$1 ? FontWeight.w600 : FontWeight.w500,
                                color: _resTab == tab.$1 ? t.accent : t.muted,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                if (res != null && res.error == null)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${res.statusCode} ${res.statusReason}'.trim(),
                        style: monoText(context, size: 12, weight: FontWeight.w700, color: statusColor),
                      ),
                      const SizedBox(width: 8),
                      Text('${res.elapsedMs} ms', style: monoText(context, size: 12, color: t.muted)),
                      const SizedBox(width: 8),
                      Text(formatBytes(res.sizeBytes), style: monoText(context, size: 12, color: t.muted)),
                    ],
                  ),
              ],
            ),
          ),
          if (_sending)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 48),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2.2)),
            )
          else if (res == null)
            const NpEmptyState(
              icon: Icons.send_outlined,
              message: '点击「发送」查看 HTTP 响应内容、状态码与耗时',
            )
          else if (res.error != null)
            NpBanner(message: res.error!, tone: NpTone.err)
          else if (_resTab == 'headers')
            res.headers.isEmpty
                ? const NpEmptyState(message: '无响应头')
                : Column(
                    children: [
                      for (final e in res.headers.entries)
                        NpKeyValueRow(label: e.key, value: e.value, copyValue: e.value),
                    ],
                  )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: InkWell(
                    onTap: () => copyWithToast(
                      context,
                      res.prettyBody ?? res.body,
                      label: '已复制响应体',
                    ),
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text('复制响应', style: TextStyle(fontSize: 12, color: t.accent)),
                    ),
                  ),
                ),
                Container(
                  constraints: const BoxConstraints(maxHeight: 380, minHeight: 160),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: t.logBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: t.border),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      (res.prettyBody ?? res.body).isEmpty ? '（空响应体）' : (res.prettyBody ?? res.body),
                      style: monoText(context, size: 12, color: t.ink, height: 1.55),
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);

    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 900;
        final canSplit = c.maxWidth >= 780;
        final useSplit = canSplit && _sideBySide && !(wide && _showSidebar && c.maxWidth < 980);

        final reqPane = _buildRequestPane(context);
        final resPane = _buildResponsePane(context);

        return ListView(
          padding: npPagePadding(c.maxWidth, maxContentWidth: 1160),
          children: [
            NpPageHeader(
              title: 'API 调试台',
              subtitle: '参考 Hoppscotch：极简双栏请求/响应、环境变量、集合与 cURL 导出',
              onBack: ctrl.closeActiveTool,
              trailing: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  NpGhostButton(
                    label: '集合',
                    height: 32,
                    icon: Icons.folder_outlined,
                    active: wide && _showSidebar,
                    onPressed: () {
                      if (wide) {
                        setState(() => _showSidebar = !_showSidebar);
                      } else {
                        _openMobileCollectionSheet(ctrl);
                      }
                    },
                  ),
                  if (canSplit)
                    NpGhostButton(
                      label: _sideBySide ? '上下分栏' : '左右分栏',
                      height: 32,
                      icon: _sideBySide ? Icons.view_stream_outlined : Icons.view_column_outlined,
                      onPressed: () => setState(() => _sideBySide = !_sideBySide),
                    ),
                  NpGhostButton(
                    label: '变量 (${ctrl.apiEnvVars.length})',
                    height: 32,
                    icon: Icons.data_object_rounded,
                    onPressed: () => _openEnvDialog(ctrl),
                  ),
                  NpGhostButton(
                    label: '导入 cURL',
                    height: 32,
                    icon: Icons.file_download_outlined,
                    onPressed: _importCurlDialog,
                  ),
                  NpGhostButton(
                    label: '复制 cURL',
                    height: 32,
                    icon: Icons.code_rounded,
                    onPressed: () => copyWithToast(
                      context,
                      ApiDebugService.toCurl(
                        _currentRequest(),
                        env: ctrl.apiEnvVars,
                        allowInsecureTls: _allowInsecureTls,
                        multipartFields: _multipart.map((e) => e.toModel()).toList(),
                      ),
                      label: '已复制 cURL 命令',
                    ),
                  ),
                  NpGhostButton(
                    label: '保存',
                    height: 32,
                    icon: Icons.bookmark_border_rounded,
                    onPressed: () => _saveToCollection(ctrl),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (wide && _showSidebar) ...[
                  SizedBox(
                    width: 224,
                    child: NpCard(
                      padding: const EdgeInsets.all(10),
                      child: _buildSidebarContent(context, ctrl, onSelect: _loadItem),
                    ),
                  ),
                  const SizedBox(width: 14),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // URL bar + network/TLS options
                      NpCard(
                        padding: const EdgeInsets.all(10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Container(
                                  height: 38,
                                  padding: const EdgeInsets.symmetric(horizontal: 10),
                                  decoration: BoxDecoration(
                                    color: t.surface2,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: t.border),
                                  ),
                                  child: DropdownButtonHideUnderline(
                                    child: DropdownButton<String>(
                                      value: _method,
                                      isDense: true,
                                      dropdownColor: t.surface,
                                      style: monoText(
                                        context,
                                        size: 12.5,
                                        weight: FontWeight.w700,
                                        color: _methodColor(t, _method),
                                      ),
                                      items: _methods
                                          .map((m) => DropdownMenuItem(
                                                value: m,
                                                child: Text(
                                                  m,
                                                  style: monoText(
                                                    context,
                                                    size: 12.5,
                                                    weight: FontWeight.w700,
                                                    color: _methodColor(t, m),
                                                  ),
                                                ),
                                              ))
                                          .toList(),
                                      onChanged: (v) {
                                        if (v != null) setState(() => _method = v);
                                      },
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TextField(
                                    controller: _urlCtrl,
                                    style: monoText(context, size: 12.5),
                                    onSubmitted: (_) => _send(ctrl),
                                    decoration: const InputDecoration(
                                      hintText: 'https://api.example.com/v1/...',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                NpCtaButton(
                                  label: '发送',
                                  height: 38,
                                  loading: _sending,
                                  onPressed: () => _send(ctrl),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                NpDropdown<String>(
                                  value: _proxyMode,
                                  height: 30,
                                  items: const [
                                    ('system', '系统代理'),
                                    ('direct', '直连'),
                                    ('http', '手动 HTTP 代理'),
                                  ],
                                  onChanged: (v) => setState(() => _proxyMode = v),
                                ),
                                if (_proxyMode == 'http') ...[
                                  SizedBox(
                                    width: 132,
                                    height: 30,
                                    child: TextField(
                                      controller: _proxyHostCtrl,
                                      style: monoText(context, size: 11.5),
                                      decoration: const InputDecoration(
                                        hintText: '127.0.0.1',
                                        contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                      ),
                                    ),
                                  ),
                                  SizedBox(
                                    width: 68,
                                    height: 30,
                                    child: TextField(
                                      controller: _proxyPortCtrl,
                                      keyboardType: TextInputType.number,
                                      style: monoText(context, size: 11.5),
                                      decoration: const InputDecoration(
                                        hintText: '7890',
                                        contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                      ),
                                    ),
                                  ),
                                ],
                                NpFilterChip(
                                  label: _allowInsecureTls ? '忽略自签 TLS（已开启）' : '严格校验 TLS',
                                  selected: _allowInsecureTls,
                                  onTap: () => setState(() => _allowInsecureTls = !_allowInsecureTls),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (useSplit)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: reqPane),
                            const SizedBox(width: 12),
                            Expanded(child: resPane),
                          ],
                        )
                      else ...[
                        reqPane,
                        const SizedBox(height: 12),
                        resPane,
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

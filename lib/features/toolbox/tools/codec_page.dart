import 'package:material_ui/material_ui.dart';

import '../../../core/data/tool_registry.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/codec_utils.dart';
import '../../../core/utils/crypto_codec_utils.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/platform_info.dart';
import '../../../core/widgets/np_components.dart';
import 'codec_recipe_view.dart';

class CodecPage extends StatefulWidget {
  const CodecPage({super.key});

  @override
  State<CodecPage> createState() => _CodecPageState();
}

class _CodecPageState extends State<CodecPage> {
  String _tab = 'hash';

  // Hash / HMAC
  final _hashCtrl = TextEditingController(text: 'NetPulse v2');
  final _hmacKeyCtrl = TextEditingController();
  bool _hashUpper = false;

  // AES
  AesMode _aesMode = AesMode.aes256Gcm;
  final _aesKeyCtrl = TextEditingController(text: 'my-secret-passphrase-2026');
  final _aesIvCtrl = TextEditingController(text: AesMode.aes256Gcm.defaultIvHex);
  final _aesPlainCtrl = TextEditingController(
    text: '{"service":"NetPulse","secret":"hello-world"}',
  );
  final _aesCipherCtrl = TextEditingController();
  String? _aesError;

  // Timestamp
  final _tsCtrl = TextEditingController(
    text: '${DateTime.now().millisecondsSinceEpoch ~/ 1000}',
  );
  DateTime _nowSnapshot = DateTime.now();

  // UUID & random
  int _uuidCount = 5;
  bool _uuidUpper = false;
  bool _uuidNoDash = false;
  List<String> _uuids = const [];
  double _randLen = 24;
  bool _randSymbols = true;
  String _randSecret = '';

  // Base64 / URL / Unicode / HTML / Radix / JWT & Punycode
  final _b64Ctrl = TextEditingController(text: 'NetPulse 网络诊断工具');
  bool _b64UrlSafe = false;
  final _urlCtrl = TextEditingController(
    text: 'https://example.com:8443/search?q=%E7%BD%91%E7%BB%9C%E5%B7%A5%E5%85%B7&page=1#top',
  );
  final _uniCtrl = TextEditingController(text: '网络工具 NetPulse');
  final _htmlCtrl = TextEditingController(text: '<div class="net">A & B</div>');
  int _radixBase = 10;
  final _radixCtrl = TextEditingController(text: '25565');
  final _jwtCtrl = TextEditingController(
    text:
        'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6Ik5ldFB1bHNlIiwiaWF0IjoxNzAwMDAwMDAwfQ.signature',
  );
  final _punyCtrl = TextEditingController(text: '中国.cn');
  String? _recipeInitialInput;

  @override
  void initState() {
    super.initState();
    _regenerateUuids(notify: false);
    _regenerateRandom(notify: false);
    _runAes(encrypt: true, notify: false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    final p = ctrl.pending;
    if (p != null && (p.codecTab != null || (p.toolInput != null && ctrl.activeToolId == 'codec'))) {
      final consumed = ctrl.consumePending();
      if (consumed?.codecTab != null &&
          kCodecSubItems.any((e) => e.id == consumed!.codecTab)) {
        _tab = consumed!.codecTab!;
      }
      final input = consumed?.toolInput;
      if (input != null && input.isNotEmpty) {
        switch (_tab) {
          case 'time':
            _tsCtrl.text = input;
          case 'url':
            _urlCtrl.text = input;
          case 'base64':
            _b64Ctrl.text = input;
          case 'unicode':
            _uniCtrl.text = input;
          case 'html':
            _htmlCtrl.text = input;
          case 'radix':
            _radixCtrl.text = input;
          case 'jwt':
            _jwtCtrl.text = input;
          case 'aes':
            _aesPlainCtrl.text = input;
          case 'recipe':
            _recipeInitialInput = input;
          default:
            _hashCtrl.text = input;
        }
      }
    }
  }

  @override
  void dispose() {
    _hashCtrl.dispose();
    _hmacKeyCtrl.dispose();
    _aesKeyCtrl.dispose();
    _aesIvCtrl.dispose();
    _aesPlainCtrl.dispose();
    _aesCipherCtrl.dispose();
    _tsCtrl.dispose();
    _b64Ctrl.dispose();
    _urlCtrl.dispose();
    _uniCtrl.dispose();
    _htmlCtrl.dispose();
    _radixCtrl.dispose();
    _jwtCtrl.dispose();
    _punyCtrl.dispose();
    super.dispose();
  }

  void _regenerateUuids({bool notify = true}) {
    _uuids = List.generate(
      _uuidCount,
      (_) => CryptoCodecUtils.generateUuidV4(uppercase: _uuidUpper, noDash: _uuidNoDash),
    );
    if (notify) setState(() {});
  }

  void _regenerateRandom({bool notify = true}) {
    _randSecret = CryptoCodecUtils.generateRandomString(
      length: _randLen.round(),
      symbols: _randSymbols,
    );
    if (notify) setState(() {});
  }

  void _runAes({required bool encrypt, bool notify = true}) {
    if (encrypt) {
      final res = CryptoCodecUtils.aesEncrypt(
        plaintext: _aesPlainCtrl.text,
        passphrase: _aesKeyCtrl.text,
        ivHex: _aesIvCtrl.text,
        mode: _aesMode,
      );
      _aesError = res.error;
      if (res.base64Cipher != null) _aesCipherCtrl.text = res.base64Cipher!;
    } else {
      final res = CryptoCodecUtils.aesDecrypt(
        cipherBase64: _aesCipherCtrl.text,
        passphrase: _aesKeyCtrl.text,
        ivHex: _aesIvCtrl.text,
        mode: _aesMode,
      );
      _aesError = res.error;
      if (res.plaintext != null) _aesPlainCtrl.text = res.plaintext!;
    }
    if (notify) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);

    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 760;
        final panel = NpCard(
          padding: EdgeInsets.all(wide ? 20 : 14),
          child: switch (_tab) {
            'hash' => _buildHashTab(context),
            'aes' => _buildAesTab(context, wide: wide),
            'time' => _buildTimeTab(context),
            'uuid' => _buildUuidTab(context),
            'base64' => _buildBase64Tab(context),
            'url' => _buildUrlTab(context),
            'unicode' => _buildUnicodeTab(context),
            'html' => _buildHtmlTab(context),
            'radix' => _buildRadixTab(context),
            'recipe' => CodecRecipeView(initialInput: _recipeInitialInput),
            _ => _buildJwtPunyTab(context),
          },
        );

        return ListView(
          padding: npPagePadding(c.maxWidth, maxContentWidth: 1120),
          children: [
            NpPageHeader(
              title: '编码与加密工作台',
              subtitle: '纯本地离线：哈希 / HMAC、AES-GCM/CBC、时间戳、UUID、Base64、URL、Unicode、HTML、进制、JWT 与配方管道',
              onBack: ctrl.closeActiveTool,
              trailing: const NpPill('纯离线 · 11 合一', tone: NpTone.ok),
            ),
            const SizedBox(height: 18),
            if (wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 188,
                    child: NpCard(
                      padding: const EdgeInsets.all(8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final item in kCodecSubItems)
                            _RailItem(
                              label: item.label,
                              icon: item.icon,
                              active: _tab == item.id,
                              onTap: () => setState(() => _tab = item.id),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(child: panel),
                ],
              )
            else ...[
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (var i = 0; i < kCodecSubItems.length; i++) ...[
                      NpFilterChip(
                        label: kCodecSubItems[i].label,
                        selected: _tab == kCodecSubItems[i].id,
                        onTap: () => setState(() => _tab = kCodecSubItems[i].id),
                      ),
                      if (i < kCodecSubItems.length - 1) const SizedBox(width: 8),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              panel,
            ],
            const SizedBox(height: 8),
            Text.rich(
              TextSpan(
                style: TextStyle(fontSize: 12, color: t.muted),
                children: [
                  const TextSpan(text: '提示：按 '),
                  TextSpan(
                    text: PlatformInfo.shortcutHint,
                    style: monoText(context, size: 12, color: t.ink2, weight: FontWeight.w500),
                  ),
                  const TextSpan(text: ' 可直接搜索 md5 / sha256 / hmac / aes / timestamp / uuid / unicode / 进制 跳转到对应子页签。'),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildHashTab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final results = CryptoCodecUtils.hashAll(
      _hashCtrl.text,
      hmacKey: _hmacKeyCtrl.text,
      uppercase: _hashUpper,
    );
    final entries = results.entries.toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('输入待计算摘要的文本（一屏同步输出全部算法）', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink)),
        const SizedBox(height: 8),
        TextField(
          controller: _hashCtrl,
          maxLines: 3,
          style: monoText(context, size: 12.5),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 280),
              child: TextField(
                controller: _hmacKeyCtrl,
                style: monoText(context, size: 12),
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(hintText: '可选：HMAC 密钥（留空为普通哈希）'),
              ),
            ),
            InkWell(
              onTap: () => setState(() => _hashUpper = !_hashUpper),
              borderRadius: BorderRadius.circular(8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Checkbox(
                    value: _hashUpper,
                    visualDensity: VisualDensity.compact,
                    onChanged: (v) => setState(() => _hashUpper = v ?? false),
                  ),
                  Text('大写输出', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                  const SizedBox(width: 6),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        for (var i = 0; i < entries.length; i++)
          NpKeyValueRow(
            label: entries[i].key,
            value: entries[i].value,
            copyValue: entries[i].value,
            showDivider: i < entries.length - 1,
          ),
      ],
    );
  }

  Widget _buildAesTab(BuildContext context, {required bool wide}) {
    final t = NetPulseTokens.of(context);
    final plainBox = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('明文 (UTF-8)', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink)),
            InkWell(
              onTap: () => copyWithToast(context, _aesPlainCtrl.text, label: '已复制明文'),
              child: Text('复制', style: TextStyle(fontSize: 12, color: t.accent)),
            ),
          ],
        ),
        const SizedBox(height: 6),
        TextField(
          controller: _aesPlainCtrl,
          maxLines: 6,
          style: monoText(context, size: 12),
          decoration: const InputDecoration(hintText: '输入待加密明文'),
        ),
      ],
    );

    final cipherBox = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('密文 (Base64)', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink)),
            InkWell(
              onTap: () => copyWithToast(context, _aesCipherCtrl.text, label: '已复制密文'),
              child: Text('复制', style: TextStyle(fontSize: 12, color: t.accent)),
            ),
          ],
        ),
        const SizedBox(height: 6),
        TextField(
          controller: _aesCipherCtrl,
          maxLines: 6,
          style: monoText(context, size: 12),
          decoration: const InputDecoration(hintText: '点击「加密 →」生成 Base64 密文'),
        ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            NpDropdown<AesMode>(
              value: _aesMode,
              mono: true,
              items: AesMode.values.map((m) => (m, m.label)).toList(),
              onChanged: (m) {
                setState(() {
                  _aesMode = m;
                  _aesIvCtrl.text = m.defaultIvHex;
                  _runAes(encrypt: true, notify: false);
                });
              },
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 180, maxWidth: 260),
              child: TextField(
                controller: _aesKeyCtrl,
                style: monoText(context, size: 12),
                decoration: const InputDecoration(hintText: '密钥 / 口令（自动 SHA-256 派生）'),
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 220, maxWidth: 300),
              child: TextField(
                controller: _aesIvCtrl,
                style: monoText(context, size: 12),
                decoration: InputDecoration(
                  hintText: 'IV (${_aesMode.ivBytes * 2} 位 Hex)',
                  suffixIcon: IconButton(
                    tooltip: '随机生成安全 IV',
                    icon: const Icon(Icons.shuffle_rounded, size: 16),
                    onPressed: () {
                      _aesIvCtrl.text = CryptoCodecUtils.randomHex(_aesMode.ivBytes);
                      _runAes(encrypt: true);
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (wide)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: plainBox),
              const SizedBox(width: 14),
              Expanded(child: cipherBox),
            ],
          )
        else ...[
          plainBox,
          const SizedBox(height: 12),
          cipherBox,
        ],
        if (_aesError != null) ...[
          const SizedBox(height: 12),
          NpBanner(message: _aesError!, tone: NpTone.err),
        ],
        const SizedBox(height: 14),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            NpCtaButton(
              label: '加密 →',
              height: 36,
              onPressed: () => _runAes(encrypt: true),
            ),
            NpGhostButton(
              label: '← 解密',
              pill: true,
              onPressed: () => _runAes(encrypt: false),
            ),
            Text(
              '纯本机计算不上传；口令经 SHA-256 派生为 ${_aesMode.keyBytes * 8} 位密钥，需 ${_aesMode.ivBytes} 字节 IV',
              style: TextStyle(fontSize: 12, color: t.muted),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildTimeTab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final nowSec = _nowSnapshot.millisecondsSinceEpoch ~/ 1000;
    final parsed = CryptoCodecUtils.parseTimestamp(_tsCtrl.text);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          soft: true,
          radius: 12,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Wrap(
            spacing: 14,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 14,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('当前 Unix 秒：', style: TextStyle(fontSize: 12, color: t.muted)),
                      NpCopyable(
                        display: '$nowSec',
                        style: monoText(context, size: 13.5, weight: FontWeight.w700),
                      ),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('毫秒：', style: TextStyle(fontSize: 12, color: t.muted)),
                      NpCopyable(
                        display: '${_nowSnapshot.millisecondsSinceEpoch}',
                        style: monoText(context, size: 12, color: t.ink2),
                      ),
                    ],
                  ),
                ],
              ),
              NpGhostButton(
                label: '刷新并填入当前时间',
                height: 32,
                icon: Icons.refresh_rounded,
                onPressed: () {
                  final now = DateTime.now();
                  setState(() {
                    _nowSnapshot = now;
                    _tsCtrl.text = '${now.millisecondsSinceEpoch ~/ 1000}';
                  });
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Text('输入时间戳（自动识别 10 位秒 / 13 位毫秒）或日期时间字符串', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink)),
        const SizedBox(height: 8),
        TextField(
          controller: _tsCtrl,
          style: monoText(context, size: 13),
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(hintText: '例如 1735689600 或 2026-12-17 16:30:00'),
        ),
        const SizedBox(height: 10),
        if (parsed == null)
          const NpBanner(message: '无法解析时间格式，请输入数字时间戳或 YYYY-MM-DD HH:mm:ss / ISO-8601', tone: NpTone.warn)
        else ...[
          NpKeyValueRow(label: '本地时间', value: formatDateTime(parsed), copyValue: formatDateTime(parsed)),
          NpKeyValueRow(label: 'UTC / ISO-8601', value: parsed.toUtc().toIso8601String(), copyValue: parsed.toUtc().toIso8601String()),
          NpKeyValueRow(label: 'Unix 秒 (10 位)', value: '${parsed.millisecondsSinceEpoch ~/ 1000}', copyValue: '${parsed.millisecondsSinceEpoch ~/ 1000}'),
          NpKeyValueRow(label: 'Unix 毫秒 (13 位)', value: '${parsed.millisecondsSinceEpoch}', copyValue: '${parsed.millisecondsSinceEpoch}'),
          NpKeyValueRow(
            label: '相对当前时间',
            value: CryptoCodecUtils.formatRelativeTime(parsed),
            mono: false,
            showDivider: false,
          ),
        ],
      ],
    );
  }

  Widget _buildUuidTab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                NpDropdown<int>(
                  value: _uuidCount,
                  height: 34,
                  items: const [(1, '1 个'), (5, '5 个'), (10, '10 个')],
                  onChanged: (v) {
                    _uuidCount = v;
                    _regenerateUuids();
                  },
                ),
                InkWell(
                  onTap: () {
                    _uuidUpper = !_uuidUpper;
                    _regenerateUuids();
                  },
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Checkbox(
                        value: _uuidUpper,
                        visualDensity: VisualDensity.compact,
                        onChanged: (v) {
                          _uuidUpper = v ?? false;
                          _regenerateUuids();
                        },
                      ),
                      Text('大写', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                    ],
                  ),
                ),
                InkWell(
                  onTap: () {
                    _uuidNoDash = !_uuidNoDash;
                    _regenerateUuids();
                  },
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Checkbox(
                        value: _uuidNoDash,
                        visualDensity: VisualDensity.compact,
                        onChanged: (v) {
                          _uuidNoDash = v ?? false;
                          _regenerateUuids();
                        },
                      ),
                      Text('去掉连字符', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                    ],
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              children: [
                NpGhostButton(
                  label: '复制全部',
                  height: 34,
                  onPressed: () => copyWithToast(context, _uuids.join('\n'), label: '已复制 ${_uuids.length} 个 UUID'),
                ),
                NpCtaButton(
                  label: '重新生成',
                  height: 34,
                  icon: Icons.refresh_rounded,
                  onPressed: _regenerateUuids,
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),
        for (var i = 0; i < _uuids.length; i++)
          NpKeyValueRow(
            label: 'UUID #${i + 1}',
            value: _uuids[i],
            copyValue: _uuids[i],
            showDivider: i < _uuids.length - 1,
          ),
        const SizedBox(height: 18),
        Divider(color: t.border),
        const SizedBox(height: 14),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('随机安全密码 / Token（${_randLen.round()} 位）', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
            NpGhostButton(
              label: '换一个',
              height: 30,
              icon: Icons.shuffle_rounded,
              onPressed: _regenerateRandom,
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: Slider(
                value: _randLen,
                min: 8,
                max: 64,
                divisions: 14,
                onChanged: (v) {
                  _randLen = v;
                  _regenerateRandom();
                },
              ),
            ),
            Text('含符号', style: TextStyle(fontSize: 12, color: t.muted)),
            Checkbox(
              value: _randSymbols,
              visualDensity: VisualDensity.compact,
              onChanged: (v) {
                _randSymbols = v ?? true;
                _regenerateRandom();
              },
            ),
          ],
        ),
        NpKeyValueRow(
          label: '生成结果',
          value: _randSecret,
          copyValue: _randSecret,
          showDivider: false,
        ),
      ],
    );
  }

  Widget _buildBase64Tab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final raw = _b64Ctrl.text;
    final encoded = CodecUtils.base64EncodeUtf8(raw, urlSafe: _b64UrlSafe);
    final decoded = CodecUtils.base64DecodeUtf8(raw);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 10,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('输入明文或 Base64 / Base64URL', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink)),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('URL 安全 (-/_)', style: TextStyle(fontSize: 12, color: t.muted)),
                const SizedBox(width: 4),
                SizedBox(
                  height: 24,
                  child: Switch(value: _b64UrlSafe, onChanged: (v) => setState(() => _b64UrlSafe = v)),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _b64Ctrl,
          maxLines: 3,
          style: monoText(context, size: 12),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 10),
        NpKeyValueRow(label: '编码为 Base64', value: encoded, copyValue: encoded),
        NpKeyValueRow(
          label: '解码为 UTF-8',
          value: decoded.error ?? (decoded.text ?? ''),
          copyValue: decoded.text,
          valueColor: decoded.error != null ? t.muted : null,
          showDivider: false,
        ),
      ],
    );
  }

  Widget _buildUrlTab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final raw = _urlCtrl.text;
    final encoded = Uri.encodeComponent(raw);
    String decoded;
    try {
      decoded = Uri.decodeComponent(raw);
    } catch (_) {
      decoded = '（包含非法 % 百分号编码）';
    }
    final uri = Uri.tryParse(raw.trim());

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('输入 URL 或待编解码文本', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink)),
        const SizedBox(height: 8),
        TextField(
          controller: _urlCtrl,
          maxLines: 3,
          style: monoText(context, size: 12),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 10),
        NpKeyValueRow(label: 'encodeComponent', value: encoded, copyValue: encoded),
        NpKeyValueRow(label: 'decodeComponent', value: decoded, copyValue: decoded, showDivider: uri != null && uri.hasScheme && uri.host.isNotEmpty),
        if (uri != null && uri.hasScheme && uri.host.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text('URL 结构拆解', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink)),
          const SizedBox(height: 6),
          NpKeyValueRow(label: 'Scheme', value: uri.scheme, copyValue: uri.scheme),
          NpKeyValueRow(label: 'Host', value: uri.host, copyValue: uri.host),
          if (uri.hasPort) NpKeyValueRow(label: 'Port', value: '${uri.port}', copyValue: '${uri.port}'),
          NpKeyValueRow(label: 'Path', value: uri.path.isEmpty ? '/' : uri.path, copyValue: uri.path),
          if (uri.fragment.isNotEmpty)
            NpKeyValueRow(label: 'Fragment (#)', value: uri.fragment, copyValue: uri.fragment),
          if (uri.queryParametersAll.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Query 参数 (${uri.queryParametersAll.length})', style: TextStyle(fontSize: 12, color: t.muted)),
            for (final e in uri.queryParametersAll.entries)
              NpKeyValueRow(label: e.key, value: e.value.join(', '), copyValue: e.value.join(', ')),
          ],
        ],
      ],
    );
  }

  Widget _buildUnicodeTab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final raw = _uniCtrl.text;
    final enc = CryptoCodecUtils.unicodeEncode(raw);
    final dec = CryptoCodecUtils.unicodeDecode(raw);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(r'输入中文文本或 \uXXXX 万国码序列', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink)),
        const SizedBox(height: 8),
        TextField(
          controller: _uniCtrl,
          maxLines: 3,
          style: monoText(context, size: 12.5),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 10),
        NpKeyValueRow(label: 'Unicode 编码', value: enc, copyValue: enc),
        NpKeyValueRow(label: 'Unicode 解码', value: dec, copyValue: dec, mono: false, showDivider: false),
      ],
    );
  }

  Widget _buildHtmlTab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final raw = _htmlCtrl.text;
    final escaped = CryptoCodecUtils.htmlEscape(raw);
    final unescaped = CryptoCodecUtils.htmlUnescape(raw);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('HTML 实体字符转义 / 反转义', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink)),
        const SizedBox(height: 8),
        TextField(
          controller: _htmlCtrl,
          maxLines: 3,
          style: monoText(context, size: 12.5),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 10),
        NpKeyValueRow(label: '转义结果', value: escaped, copyValue: escaped),
        NpKeyValueRow(label: '反转义结果', value: unescaped, copyValue: unescaped, showDivider: false),
      ],
    );
  }

  Widget _buildRadixTab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final res = CryptoCodecUtils.convertRadixAll(_radixCtrl.text, _radixBase);
    final labels = const {
      2: '二进制 (2)',
      8: '八进制 (8)',
      10: '十进制 (10)',
      16: '十六进制 (16)',
      36: '三十六进制 (36)',
      62: '六十二进制 (62)',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('选择输入进制并键入任意精度整数（支持 0b / 0o / 0x 前缀）', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink)),
        const SizedBox(height: 8),
        Row(
          children: [
            NpDropdown<int>(
              value: _radixBase,
              items: CryptoCodecUtils.supportedRadices.map((b) => (b, '$b 进制')).toList(),
              onChanged: (v) => setState(() => _radixBase = v),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _radixCtrl,
                style: monoText(context, size: 13),
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(hintText: '输入整数'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (res.error != null)
          NpBanner(message: res.error!, tone: NpTone.warn)
        else
          for (var i = 0; i < CryptoCodecUtils.supportedRadices.length; i++) ...[
            Builder(
              builder: (_) {
                final b = CryptoCodecUtils.supportedRadices[i];
                final v = res.values![b]!;
                return NpKeyValueRow(
                  label: labels[b]!,
                  value: v,
                  copyValue: v,
                  showDivider: i < CryptoCodecUtils.supportedRadices.length - 1,
                );
              },
            ),
          ],
      ],
    );
  }

  Widget _buildJwtPunyTab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final res = CodecUtils.decodeJwt(_jwtCtrl.text);
    final punyRaw = _punyCtrl.text.trim();
    final ascii = punyRaw.isEmpty ? '' : CodecUtils.domainToAscii(punyRaw);
    final unicode = punyRaw.isEmpty ? '' : CodecUtils.domainToUnicode(punyRaw);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('JWT 本地解析', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink)),
        const SizedBox(height: 8),
        const NpBanner(
          message: '仅在本地离线解码 Base64URL，不会验证签名，也不会上传令牌。',
          tone: NpTone.accent,
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _jwtCtrl,
          maxLines: 3,
          style: monoText(context, size: 12),
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(hintText: '粘贴 JWT（支持带 Bearer 前缀）'),
        ),
        const SizedBox(height: 10),
        if (res.error != null)
          NpBanner(message: res.error!, tone: NpTone.warn)
        else ...[
          if (res.expiresAt != null || res.issuedAt != null) ...[
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (res.expiresAt != null)
                  NpPill(
                    res.isExpired
                        ? '已过期 (${formatDateTime(res.expiresAt!)})'
                        : '有效期至 ${formatDateTime(res.expiresAt!)}',
                    tone: res.isExpired ? NpTone.err : NpTone.ok,
                  ),
                if (res.issuedAt != null)
                  NpPill('签发 ${formatDateTime(res.issuedAt!)}', rounded: false),
              ],
            ),
            const SizedBox(height: 10),
          ],
          _JsonBlock(title: 'Header', content: res.headerJson),
          const SizedBox(height: 10),
          _JsonBlock(title: 'Payload', content: res.payloadJson),
          const SizedBox(height: 6),
          NpKeyValueRow(
            label: 'Signature',
            value: res.signature.isEmpty ? '（无）' : res.signature,
            copyValue: res.signature,
            showDivider: false,
          ),
        ],
        const SizedBox(height: 16),
        Divider(color: t.border),
        const SizedBox(height: 14),
        Text('Punycode 中文域名互转 (RFC 3492)', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: t.ink)),
        const SizedBox(height: 8),
        TextField(
          controller: _punyCtrl,
          style: monoText(context, size: 13),
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(hintText: '例子.测试 或 xn--fsqu00a.xn--0zwm56d'),
        ),
        const SizedBox(height: 8),
        NpKeyValueRow(label: 'ASCII / Punycode', value: ascii.isEmpty ? '—' : ascii, copyValue: ascii),
        NpKeyValueRow(label: 'Unicode 可读域名', value: unicode.isEmpty ? '—' : unicode, copyValue: unicode, mono: false, showDivider: false),
      ],
    );
  }
}

class _RailItem extends StatelessWidget {
  const _RailItem({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: active ? t.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          borderRadius: BorderRadius.circular(9),
          hoverColor: active ? t.accentSoft : t.surfaceHover,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                Icon(icon, size: 16, color: active ? t.accent : t.muted),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: active ? t.accent : t.ink2,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _JsonBlock extends StatelessWidget {
  const _JsonBlock({required this.title, required this.content});
  final String title;
  final String content;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Container(
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(title, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.ink)),
                InkWell(
                  onTap: () => copyWithToast(context, content, label: '已复制 $title JSON'),
                  child: Text('复制', style: TextStyle(fontSize: 12, color: t.accent)),
                ),
              ],
            ),
          ),
          Container(
            color: t.logBg,
            padding: const EdgeInsets.all(12),
            child: SelectableText(content, style: monoText(context, size: 12, color: t.ink2)),
          ),
        ],
      ),
    );
  }
}

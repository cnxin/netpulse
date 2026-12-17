import 'package:material_ui/material_ui.dart';

import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/codec_utils.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class CodecPage extends StatefulWidget {
  const CodecPage({super.key});

  @override
  State<CodecPage> createState() => _CodecPageState();
}

class _CodecPageState extends State<CodecPage> {
  String _tab = 'url'; // url | punycode | base64 | jwt

  final _urlCtrl = TextEditingController(
    text: 'https://example.com:8443/search?q=%E7%BD%91%E7%BB%9C%E5%B7%A5%E5%85%B7&page=1#top',
  );
  final _punyCtrl = TextEditingController(text: '中国.cn');
  final _b64Ctrl = TextEditingController(text: 'NetPulse 网络诊断工具');
  bool _b64UrlSafe = false;
  final _jwtCtrl = TextEditingController(
    text: 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6Ik5ldFB1bHNlIiwiaWF0IjoxNzAwMDAwMDAwfQ.signature',
  );

  @override
  void dispose() {
    _urlCtrl.dispose();
    _punyCtrl.dispose();
    _b64Ctrl.dispose();
    _jwtCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = AppScope.of(context);
    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: '网络编解码工具',
              subtitle: '纯本地离线：URL 拆解与编解码、Punycode 中文域名、Base64 与 JWT 解析',
              onBack: ctrl.closeActiveTool,
              trailing: const NpPill('纯离线', tone: NpTone.ok),
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: NpSegmented<String>(
                  value: _tab,
                  items: const [
                    ('url', 'URL 拆解'),
                    ('punycode', 'Punycode'),
                    ('base64', 'Base64'),
                    ('jwt', 'JWT 解析'),
                  ],
                  onChanged: (v) => setState(() => _tab = v),
                ),
              ),
            ),
            const SizedBox(height: 14),
            switch (_tab) {
              'url' => _buildUrlTab(context),
              'punycode' => _buildPunyTab(context),
              'base64' => _buildBase64Tab(context),
              _ => _buildJwtTab(context),
            },
          ],
        );
      },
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
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('输入 URL 或待编解码文本', style: TextStyle(fontSize: 12, color: t.muted)),
              const SizedBox(height: 6),
              TextField(
                controller: _urlCtrl,
                maxLines: 3,
                style: monoText(context, size: 12),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 10),
              NpKeyValueRow(label: 'encodeComponent', value: encoded, copyValue: encoded),
              NpKeyValueRow(label: 'decodeComponent', value: decoded, copyValue: decoded, showDivider: false),
            ],
          ),
        ),
        if (uri != null && uri.hasScheme && uri.host.isNotEmpty) ...[
          const SizedBox(height: 14),
          NpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('URL 结构拆解', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
                const SizedBox(height: 8),
                NpKeyValueRow(label: 'Scheme', value: uri.scheme, copyValue: uri.scheme),
                NpKeyValueRow(label: 'Host', value: uri.host, copyValue: uri.host),
                if (uri.hasPort) NpKeyValueRow(label: 'Port', value: '${uri.port}', copyValue: '${uri.port}'),
                NpKeyValueRow(label: 'Path', value: uri.path.isEmpty ? '/' : uri.path, copyValue: uri.path),
                if (uri.fragment.isNotEmpty)
                  NpKeyValueRow(label: 'Fragment (#)', value: uri.fragment, copyValue: uri.fragment),
                if (uri.queryParametersAll.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text('Query 参数 (${uri.queryParametersAll.length})', style: TextStyle(fontSize: 12, color: t.muted)),
                  const SizedBox(height: 6),
                  for (final e in uri.queryParametersAll.entries)
                    NpKeyValueRow(
                      label: e.key,
                      value: e.value.join(', '),
                      copyValue: e.value.join(', '),
                      showDivider: true,
                    ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPunyTab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final raw = _punyCtrl.text.trim();
    final ascii = raw.isEmpty ? '' : CodecUtils.domainToAscii(raw);
    final unicode = raw.isEmpty ? '' : CodecUtils.domainToUnicode(raw);

    return NpCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('输入国际化域名（中文/Unicode）或 xn-- Punycode 域名', style: TextStyle(fontSize: 12, color: t.muted)),
          const SizedBox(height: 6),
          TextField(
            controller: _punyCtrl,
            style: monoText(context, size: 13),
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(hintText: '例子.测试 或 xn--fsqu00a.xn--0zwm56d'),
          ),
          const SizedBox(height: 12),
          NpKeyValueRow(label: 'ASCII / Punycode (DNS 格式)', value: ascii.isEmpty ? '—' : ascii, copyValue: ascii),
          NpKeyValueRow(label: 'Unicode (可读域名)', value: unicode.isEmpty ? '—' : unicode, copyValue: unicode, mono: false, showDivider: false),
        ],
      ),
    );
  }

  Widget _buildBase64Tab(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final raw = _b64Ctrl.text;
    final encoded = CodecUtils.base64EncodeUtf8(raw, urlSafe: _b64UrlSafe);
    final decoded = CodecUtils.base64DecodeUtf8(raw);

    return NpCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('输入明文或 Base64 / Base64URL', style: TextStyle(fontSize: 12, color: t.muted)),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('URL 安全 (-/_)', style: TextStyle(fontSize: 12, color: t.muted)),
                  const SizedBox(width: 4),
                  SizedBox(height: 24, child: Switch(value: _b64UrlSafe, onChanged: (v) => setState(() => _b64UrlSafe = v))),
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
      ),
    );
  }

  Widget _buildJwtTab(BuildContext context) {
    final res = CodecUtils.decodeJwt(_jwtCtrl.text);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const NpBanner(
          message: '仅在本地离线解码 Base64URL，不会验证签名，也不会将令牌上传到任何服务器。',
          tone: NpTone.accent,
        ),
        const SizedBox(height: 12),
        NpCard(
          child: TextField(
            controller: _jwtCtrl,
            maxLines: 3,
            style: monoText(context, size: 12),
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(hintText: '粘贴 JWT（支持带 Bearer 前缀）'),
          ),
        ),
        const SizedBox(height: 12),
        if (res.error != null)
          NpBanner(message: res.error!, tone: NpTone.warn)
        else ...[
          if (res.expiresAt != null || res.issuedAt != null) ...[
            NpCard(
              soft: true,
              radius: 12,
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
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
            ),
            const SizedBox(height: 10),
          ],
          _JsonBlock(title: 'Header', content: res.headerJson),
          const SizedBox(height: 10),
          _JsonBlock(title: 'Payload', content: res.payloadJson),
          const SizedBox(height: 10),
          NpCard(
            child: NpKeyValueRow(
              label: 'Signature',
              value: res.signature.isEmpty ? '（无）' : res.signature,
              copyValue: res.signature,
              showDivider: false,
            ),
          ),
        ],
      ],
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
    return NpCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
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

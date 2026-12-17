import 'package:material_ui/material_ui.dart';

import '../../../core/models/network_models.dart';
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
  final _hostCtrl = TextEditingController(text: 'github.com');
  final _portCtrl = TextEditingController(text: '443');
  final _ipCtrl = TextEditingController();
  bool _loading = false;
  SslCertInfo? _cert;
  String? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    final pending = ctrl.pending;
    if (pending?.toolInput != null) {
      final raw = ctrl.consumePending()!.toolInput!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _hostCtrl.text = raw);
        _inspect();
      });
    }
  }

  @override
  void dispose() {
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _ipCtrl.dispose();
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

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final c = _cert;

    return LayoutBuilder(
      builder: (context, box) {
        final medium = box.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: 'SSL / TLS 证书检测',
              subtitle: '检查站点证书有效期、剩余天数、信任状态与指纹，支持指定 IP + SNI 预检回源',
              onBack: ctrl.closeActiveTool,
              trailing: const NpPill('联网'),
            ),
            const SizedBox(height: 16),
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
      },
    );
  }
}

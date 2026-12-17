import 'package:material_ui/material_ui.dart';

import '../../../core/models/batch2_models.dart';
import '../../../core/services/proxy_test_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

class ProxyTestPage extends StatefulWidget {
  const ProxyTestPage({super.key});

  @override
  State<ProxyTestPage> createState() => _ProxyTestPageState();
}

class _ProxyTestPageState extends State<ProxyTestPage> {
  String _protocol = 'http';
  final _hostCtrl = TextEditingController(text: '127.0.0.1');
  final _portCtrl = TextEditingController(text: '7890');
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _urlCtrl = TextEditingController(text: 'https://www.gstatic.com/generate_204');
  bool _fetchExit = true;
  bool _loading = false;
  ProxyTestResult? _res;

  @override
  void dispose() {
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    setState(() => _loading = true);
    final r = await ProxyTestService.test(
      protocol: _protocol,
      host: _hostCtrl.text,
      port: int.tryParse(_portCtrl.text.trim()) ?? 0,
      username: _userCtrl.text,
      password: _passCtrl.text,
      testUrl: _urlCtrl.text,
      fetchExitIp: _fetchExit,
    );
    if (!mounted) return;
    setState(() {
      _res = r;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final r = _res;

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: '代理连通性测试',
              subtitle: '支持 HTTP CONNECT 与 SOCKS5（含远程 DNS 与可选认证），检测代理握手延迟、目标状态码与真实出口 IP',
              onBack: ctrl.closeActiveTool,
              trailing: const NpPill('联网'),
            ),
            const SizedBox(height: 16),
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      NpSegmented<String>(
                        value: _protocol,
                        items: const [('http', 'HTTP 代理'), ('socks5', 'SOCKS5')],
                        onChanged: (v) => setState(() => _protocol = v),
                      ),
                      for (final (lbl, proto, port) in [
                        ('7890 (Clash)', 'http', '7890'),
                        ('7897', 'http', '7897'),
                        ('10808 (SOCKS)', 'socks5', '10808'),
                        ('1080', 'socks5', '1080'),
                      ])
                        NpFilterChip(
                          label: lbl,
                          selected: _portCtrl.text == port && _protocol == proto,
                          mono: true,
                          onTap: () => setState(() {
                            _protocol = proto;
                            _hostCtrl.text = '127.0.0.1';
                            _portCtrl.text = port;
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _hostCtrl,
                          style: monoText(context, size: 13),
                          decoration: const InputDecoration(hintText: '代理主机，如 127.0.0.1'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 92,
                        child: TextField(
                          controller: _portCtrl,
                          keyboardType: TextInputType.number,
                          style: monoText(context, size: 13),
                          decoration: const InputDecoration(hintText: '端口'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      NpCtaButton(label: '测试', loading: _loading, onPressed: _run),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _userCtrl,
                          style: TextStyle(fontSize: 12, color: t.ink),
                          decoration: const InputDecoration(hintText: '用户名（可选）'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _passCtrl,
                          obscureText: true,
                          style: TextStyle(fontSize: 12, color: t.ink),
                          decoration: const InputDecoration(hintText: '密码（可选）'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _urlCtrl,
                    style: monoText(context, size: 12),
                    decoration: const InputDecoration(hintText: '目标测试 URL'),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Checkbox(value: _fetchExit, onChanged: (v) => setState(() => _fetchExit = v ?? true)),
                      Expanded(
                        child: Text('同时通过代理探测出口 IP 与归属地', style: TextStyle(fontSize: 12, color: t.ink2)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (r != null) ...[
              const SizedBox(height: 14),
              if (!r.reachable)
                NpBanner(title: '代理不可用', message: r.error ?? '连接失败', tone: NpTone.err)
              else
                NpCard(
                  color: t.okSoft,
                  borderColor: t.okBorder,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          const NpPill('代理连通正常', tone: NpTone.ok, dot: true),
                          NpPill('${r.protocol.toUpperCase()} · ${r.host}:${r.port}', mono: true),
                        ],
                      ),
                      const SizedBox(height: 10),
                      NpKeyValueRow(label: '代理端口 TCP 握手', value: '${r.handshakeMs ?? "—"} ms'),
                      NpKeyValueRow(label: '目标响应状态码', value: 'HTTP ${r.targetStatusCode ?? "—"}'),
                      NpKeyValueRow(label: '经代理访问耗时', value: '${r.targetMs ?? "—"} ms'),
                      NpKeyValueRow(
                        label: '代理出口 IP',
                        value: r.exitIp != null ? maskIpv4(r.exitIp!, ctrl.privacyMode) : '未获取',
                        copyValue: r.exitIp,
                      ),
                      NpKeyValueRow(
                        label: '出口归属地',
                        value: r.exitLocation ?? '—',
                        mono: false,
                        showDivider: false,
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

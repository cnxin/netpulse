import 'dart:io';

import '../models/network_models.dart';
import '../utils/formatters.dart';
import '../utils/platform_info.dart';
import 'local_network_service.dart';
import 'probe_service.dart';

class CheckupService {
  static Stream<List<CheckupItem>> run({
    required bool offlineMode,
    required String v6ProbeUrl,
  }) async* {
    final items = <CheckupItem>[
      const CheckupItem(title: '1. 本机网络接口', detail: '正在枚举活跃网卡...', status: StepStatus.pending),
      const CheckupItem(title: '2. 网关连通性', detail: '等待执行', status: StepStatus.pending),
      const CheckupItem(title: '3. DNS 解析', detail: '等待执行', status: StepStatus.pending),
      const CheckupItem(title: '4. IPv4 公网出口', detail: '等待执行', status: StepStatus.pending),
      const CheckupItem(title: '5. IPv6 连通性', detail: '等待执行', status: StepStatus.pending),
      const CheckupItem(title: '6. HTTPS 握手', detail: '等待执行', status: StepStatus.pending),
    ];
    yield List.of(items);

    // 1. Interfaces
    final sw1 = Stopwatch()..start();
    final ifaces = await LocalNetworkService.listInterfaces();
    sw1.stop();
    final active = ifaces.where((i) => i.isActive).toList();
    final primaries = active.where((i) => i.isPrimary);
    final primary = primaries.isNotEmpty
        ? primaries.first
        : (active.isNotEmpty ? active.first : null);
    final hasVpn = active.any((i) => i.isTunnel);
    items[0] = CheckupItem(
      title: '1. 本机网络接口',
      detail: primary == null
          ? '未检测到活跃网卡'
          : '共 ${active.length} 个活跃 · 主出口 ${primary.name} (${primary.ipv4.isNotEmpty ? primary.ipv4.first : "无 IPv4"})${hasVpn ? " · 含 VPN 隧道" : ""}',
      status: primary != null ? StepStatus.ok : StepStatus.fail,
      durationMs: sw1.elapsedMilliseconds,
    );
    yield List.of(items);

    // 2. Gateway
    final gw = primary?.gateway;
    if (gw != null && gw.isNotEmpty && gw != '直连') {
      items[1] = const CheckupItem(title: '2. 网关连通性', detail: '正在探测网关...', status: StepStatus.pending);
      yield List.of(items);
      final s = PlatformInfo.canRunPingProcess
          ? await ProbeService.pingOnce(seq: 1, host: gw)
          : await ProbeService.tcpingOnce(seq: 1, host: gw, port: 80);
      items[1] = CheckupItem(
        title: '2. 网关连通性',
        detail: (s.status == ProbeStatus.ok || s.status == ProbeStatus.rst)
            ? '网关 $gw 可达 · ${s.rttMs?.toStringAsFixed(1) ?? "—"} ms'
            : '网关 $gw 无响应（${s.message ?? s.status.name}）',
        status: (s.status == ProbeStatus.ok || s.status == ProbeStatus.rst)
            ? StepStatus.ok
            : StepStatus.warn,
        durationMs: s.rttMs?.round(),
      );
    } else {
      items[1] = const CheckupItem(
        title: '2. 网关连通性',
        detail: '未获取到默认网关地址，已跳过',
        status: StepStatus.skipped,
      );
    }
    yield List.of(items);

    if (offlineMode) {
      for (var i = 2; i < items.length; i++) {
        items[i] = CheckupItem(
          title: items[i].title,
          detail: '纯离线模式已跳过外网检测',
          status: StepStatus.skipped,
        );
      }
      yield List.of(items);
      return;
    }

    // 3. DNS
    items[2] = const CheckupItem(title: '3. DNS 解析', detail: '正在解析 alidns.com...', status: StepStatus.pending);
    yield List.of(items);
    final sw3 = Stopwatch()..start();
    try {
      final addrs = await InternetAddress.lookup('alidns.com').timeout(const Duration(seconds: 3));
      sw3.stop();
      items[2] = CheckupItem(
        title: '3. DNS 解析',
        detail: addrs.isNotEmpty
            ? '正常 · alidns.com → ${addrs.first.address}'
            : '解析结果为空',
        status: addrs.isNotEmpty ? StepStatus.ok : StepStatus.fail,
        durationMs: sw3.elapsedMilliseconds,
      );
    } catch (e) {
      sw3.stop();
      items[2] = CheckupItem(
        title: '3. DNS 解析',
        detail: '解析失败：$e',
        status: StepStatus.fail,
        durationMs: sw3.elapsedMilliseconds,
      );
    }
    yield List.of(items);

    // 4. IPv4 egress
    items[3] = const CheckupItem(title: '4. IPv4 公网出口', detail: '正在获取公网出口...', status: StepStatus.pending);
    yield List.of(items);
    final sw4 = Stopwatch()..start();
    final egress = await LocalNetworkService.fetchPublicEgress(v6ProbeUrl: v6ProbeUrl);
    sw4.stop();
    items[3] = CheckupItem(
      title: '4. IPv4 公网出口',
      detail: egress.ipv4 != null
          ? '${egress.ipv4}${egress.isp != null ? " · ${egress.isp}" : ""}${egress.location != null ? " (${egress.location})" : ""}'
          : (egress.error ?? '未获取到公网 IPv4'),
      status: egress.ipv4 != null ? StepStatus.ok : StepStatus.warn,
      durationMs: sw4.elapsedMilliseconds,
    );
    yield List.of(items);

    // 5. IPv6
    items[4] = const CheckupItem(title: '5. IPv6 连通性', detail: '正在执行四步 IPv6 检测...', status: StepStatus.pending);
    yield List.of(items);
    final sw5 = Stopwatch()..start();
    final v6 = await LocalNetworkService.checkIpv6(
      interfaces: ifaces,
      offlineMode: false,
      probeUrl: v6ProbeUrl,
    );
    sw5.stop();
    items[4] = CheckupItem(
      title: '5. IPv6 连通性',
      detail: '${v6.badge} · ${v6.summary}',
      status: v6.verdict == 'full'
          ? StepStatus.ok
          : (v6.verdict == 'none' ? StepStatus.skipped : StepStatus.warn),
      durationMs: sw5.elapsedMilliseconds,
    );
    yield List.of(items);

    // 6. HTTPS
    items[5] = const CheckupItem(title: '6. HTTPS 握手', detail: '正在测试 443 端口 TLS...', status: StepStatus.pending);
    yield List.of(items);
    final sw6 = Stopwatch()..start();
    try {
      final sock = await SecureSocket.connect('www.baidu.com', 443, timeout: const Duration(seconds: 4));
      sw6.stop();
      sock.destroy();
      items[5] = CheckupItem(
        title: '6. HTTPS 握手',
        detail: 'TLS 握手正常 (www.baidu.com:443)',
        status: StepStatus.ok,
        durationMs: sw6.elapsedMilliseconds,
      );
    } catch (e) {
      sw6.stop();
      items[5] = CheckupItem(
        title: '6. HTTPS 握手',
        detail: 'TLS 握手失败：$e',
        status: StepStatus.warn,
        durationMs: sw6.elapsedMilliseconds,
      );
    }
    yield List.of(items);
  }

  static String toMarkdown(List<CheckupItem> items, {bool maskPrivacy = false}) {
    final buf = StringBuffer()
      ..writeln('# NetPulse 一键网络体检报告')
      ..writeln('- 时间：${formatDateTime(DateTime.now())}')
      ..writeln('- 平台：${PlatformInfo.label}')
      ..writeln();
    for (final it in items) {
      final icon = switch (it.status) {
        StepStatus.ok => '✅',
        StepStatus.warn => '⚠️',
        StepStatus.fail => '❌',
        StepStatus.skipped => '⏭️',
        StepStatus.pending => '⏳',
      };
      var detail = it.detail;
      if (maskPrivacy) {
        detail = detail.replaceAllMapped(
          RegExp(r'\b(\d{1,3}\.\d{1,3})\.\d{1,3}\.(\d{1,3})\b'),
          (m) => m.group(0)!.startsWith('192.168.') || m.group(0)!.startsWith('10.')
              ? m.group(0)!
              : '${m.group(1)}.***.${m.group(2)}',
        );
      }
      final ms = it.durationMs != null ? ' (${it.durationMs} ms)' : '';
      buf.writeln('- $icon **${it.title}**$ms：$detail');
    }
    return buf.toString();
  }
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../models/network_models.dart';
import '../utils/address_converter.dart';
import '../utils/platform_info.dart';
import '../utils/system_parsers.dart';
import '../utils/text_encoding.dart';
import 'native_icmp_service.dart';

enum IpStack { auto, ipv4, ipv6 }

class ProbeService {
  /// Executes one single ICMP ping via system `ping` (no shell, safe args).
  static Future<ProbeSample> pingOnce({
    required int seq,
    required String host,
    IpStack stack = IpStack.auto,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final now = DateTime.now();
    final clean = AddressConverter.parseHostPort(host).host;
    if (!AddressConverter.isSafeHostArg(clean)) {
      return ProbeSample(
        seq: seq,
        timestamp: now,
        status: ProbeStatus.error,
        target: host,
        message: '目标主机名或 IP 格式无效',
      );
    }

    if (PlatformInfo.isWeb) {
      return ProbeSample(
        seq: seq,
        timestamp: now,
        status: ProbeStatus.error,
        target: clean,
        message: 'Web 端暂不支持 ICMP Ping，请使用 TCPing 或桌面/移动端',
      );
    }

    if (!PlatformInfo.canRunPingProcess) {
      return pingViaNative(
        seq: seq,
        host: clean,
        stack: stack,
        timeout: timeout,
      );
    }

    final isV6 = stack == IpStack.ipv6 || (stack == IpStack.auto && clean.contains(':'));
    String exe;
    List<String> args;
    final timeoutMs = timeout.inMilliseconds;
    final timeoutSec = (timeoutMs / 1000).ceil().clamp(1, 10);

    if (PlatformInfo.isWindows) {
      exe = 'ping';
      args = [
        if (isV6) '-6' else if (stack == IpStack.ipv4) '-4',
        '-n', '1',
        '-w', '$timeoutMs',
        clean,
      ];
    } else if (PlatformInfo.isMacOS) {
      exe = isV6 ? '/sbin/ping6' : '/sbin/ping';
      args = isV6
          ? ['-c', '1', '-i', '1', clean]
          : ['-c', '1', '-W', '$timeoutMs', clean];
    } else {
      // Linux / Android
      exe = isV6 ? 'ping6' : 'ping';
      if (PlatformInfo.isAndroid && File('/system/bin/$exe').existsSync()) {
        exe = '/system/bin/$exe';
      }
      args = ['-c', '1', '-W', '$timeoutSec', clean];
    }

    try {
      final res = await Process.run(
        exe,
        args,
        stdoutEncoding: null,
        stderrEncoding: null,
      ).timeout(timeout + const Duration(milliseconds: 600));
      final out =
          '${TextEncodingUtils.decodeProcessOutput(res.stdout)}\n${TextEncodingUtils.decodeProcessOutput(res.stderr)}';
      final parsed = SystemParsers.parsePingLine(out);
      if (res.exitCode == 0 && parsed.rttMs != null) {
        return ProbeSample(
          seq: seq,
          timestamp: now,
          status: ProbeStatus.ok,
          target: clean,
          resolvedIp: parsed.resolvedIp ?? clean,
          rttMs: parsed.rttMs,
          ttl: parsed.ttl,
        );
      }
      if (out.toLowerCase().contains('unreachable') || out.contains('无法访问')) {
        return ProbeSample(
          seq: seq,
          timestamp: now,
          status: ProbeStatus.unreachable,
          target: clean,
          resolvedIp: parsed.resolvedIp,
          message: '目标网络不可达',
        );
      }
      if (out.toLowerCase().contains('cannot resolve') ||
          out.toLowerCase().contains('unknown host') ||
          out.contains('找不到主机')) {
        return ProbeSample(
          seq: seq,
          timestamp: now,
          status: ProbeStatus.error,
          target: clean,
          message: 'DNS 解析失败',
        );
      }
      return ProbeSample(
        seq: seq,
        timestamp: now,
        status: ProbeStatus.timeout,
        target: clean,
        resolvedIp: parsed.resolvedIp,
        message: '请求超时',
      );
    } on TimeoutException {
      return ProbeSample(
        seq: seq,
        timestamp: now,
        status: ProbeStatus.timeout,
        target: clean,
        message: '请求超时',
      );
    } catch (e) {
      return ProbeSample(
        seq: seq,
        timestamp: now,
        status: ProbeStatus.error,
        target: clean,
        message: '$e',
      );
    }
  }

  static Future<List<InternetAddress>> _defaultLookup(
    String host,
    InternetAddressType type,
  ) =>
      InternetAddress.lookup(host, type: type);

  /// Executes one single ICMP ping through the unprivileged native channel (used on iOS).
  @visibleForTesting
  static Future<ProbeSample> pingViaNative({
    required int seq,
    required String host,
    IpStack stack = IpStack.auto,
    Duration timeout = const Duration(seconds: 2),
    Future<List<InternetAddress>> Function(String host, InternetAddressType type)? dnsLookup,
  }) async {
    final now = DateTime.now();
    final lookupType = switch (stack) {
      IpStack.ipv4 => InternetAddressType.IPv4,
      IpStack.ipv6 => InternetAddressType.IPv6,
      IpStack.auto => InternetAddressType.any,
    };
    InternetAddress targetAddr;
    double dnsMs = 0;
    final literal = InternetAddress.tryParse(host);
    if (literal != null) {
      targetAddr = literal;
    } else {
      try {
        final sw = Stopwatch()..start();
        final addrs = await (dnsLookup ?? _defaultLookup)(host, lookupType)
            .timeout(timeout);
        sw.stop();
        dnsMs = sw.elapsedMicroseconds / 1000.0;
        if (addrs.isEmpty) {
          return ProbeSample(
            seq: seq,
            timestamp: now,
            status: ProbeStatus.error,
            target: host,
            dnsMs: dnsMs,
            message: 'DNS 解析为空',
          );
        }
        targetAddr = addrs.first;
      } catch (_) {
        return ProbeSample(
          seq: seq,
          timestamp: now,
          status: ProbeStatus.error,
          target: host,
          message: 'DNS 解析失败',
        );
      }
    }

    final res = await NativeIcmpService.probeHop(
      ip: targetAddr.address,
      ttl: 64,
      seq: seq,
      timeoutMs: timeout.inMilliseconds,
      isIpv6: targetAddr.type == InternetAddressType.IPv6,
    );
    return switch (res.status) {
      IcmpProbeStatus.reply => ProbeSample(
          seq: seq,
          timestamp: now,
          status: ProbeStatus.ok,
          target: host,
          resolvedIp: targetAddr.address,
          rttMs: res.rttMs,
          dnsMs: dnsMs,
        ),
      IcmpProbeStatus.destUnreach => ProbeSample(
          seq: seq,
          timestamp: now,
          status: ProbeStatus.unreachable,
          target: host,
          resolvedIp: res.ip ?? targetAddr.address,
          dnsMs: dnsMs,
          message: '目标网络不可达',
        ),
      IcmpProbeStatus.ttlExceeded => ProbeSample(
          seq: seq,
          timestamp: now,
          status: ProbeStatus.unreachable,
          target: host,
          resolvedIp: res.ip ?? targetAddr.address,
          dnsMs: dnsMs,
          message: 'TTL 超时',
        ),
      IcmpProbeStatus.timeout => ProbeSample(
          seq: seq,
          timestamp: now,
          status: ProbeStatus.timeout,
          target: host,
          resolvedIp: targetAddr.address,
          dnsMs: dnsMs,
          message: '请求超时',
        ),
      IcmpProbeStatus.unsupported || IcmpProbeStatus.error => ProbeSample(
          seq: seq,
          timestamp: now,
          status: ProbeStatus.error,
          target: host,
          resolvedIp: targetAddr.address,
          dnsMs: dnsMs,
          message: res.message ?? '原生 ICMP 不可用',
        ),
    };
  }

  /// Executes one single TCPing measuring DNS resolution & TCP handshake separately.
  static Future<ProbeSample> tcpingOnce({
    required int seq,
    required String host,
    required int port,
    IpStack stack = IpStack.auto,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final now = DateTime.now();
    final clean = AddressConverter.parseHostPort(host).host;
    final label = clean.contains(':') ? '[$clean]:$port' : '$clean:$port';
    if (clean.isEmpty || port < 1 || port > 65535) {
      return ProbeSample(
        seq: seq,
        timestamp: now,
        status: ProbeStatus.error,
        target: label,
        message: '主机或端口无效',
      );
    }

    final lookupType = switch (stack) {
      IpStack.ipv4 => InternetAddressType.IPv4,
      IpStack.ipv6 => InternetAddressType.IPv6,
      IpStack.auto => InternetAddressType.any,
    };

    InternetAddress targetAddr;
    double dnsMs = 0;
    final literal = InternetAddress.tryParse(clean);
    if (literal != null) {
      targetAddr = literal;
    } else {
      try {
        final sw = Stopwatch()..start();
        final addrs = await InternetAddress.lookup(clean, type: lookupType)
            .timeout(timeout);
        sw.stop();
        dnsMs = sw.elapsedMicroseconds / 1000.0;
        if (addrs.isEmpty) {
          return ProbeSample(
            seq: seq,
            timestamp: now,
            status: ProbeStatus.error,
            target: label,
            dnsMs: dnsMs,
            message: 'DNS 解析为空',
          );
        }
        targetAddr = addrs.first;
      } catch (e) {
        return ProbeSample(
          seq: seq,
          timestamp: now,
          status: ProbeStatus.error,
          target: label,
          message: 'DNS 解析失败',
        );
      }
    }

    final sw = Stopwatch()..start();
    try {
      final sock = await Socket.connect(targetAddr, port, timeout: timeout);
      sw.stop();
      sock.destroy();
      return ProbeSample(
        seq: seq,
        timestamp: now,
        status: ProbeStatus.ok,
        target: label,
        resolvedIp: targetAddr.address,
        rttMs: sw.elapsedMicroseconds / 1000.0,
        dnsMs: dnsMs,
      );
    } on SocketException catch (e) {
      sw.stop();
      final code = e.osError?.errorCode;
      if (code == 61 || code == 111 || code == 10061) {
        return ProbeSample(
          seq: seq,
          timestamp: now,
          status: ProbeStatus.rst,
          target: label,
          resolvedIp: targetAddr.address,
          rttMs: sw.elapsedMicroseconds / 1000.0,
          dnsMs: dnsMs,
          message: 'RST 拒连（主机可达但端口未开放）',
        );
      }
      if (code == 51 || code == 65 || code == 101 || code == 113 || code == 10051 || code == 10065) {
        return ProbeSample(
          seq: seq,
          timestamp: now,
          status: ProbeStatus.unreachable,
          target: label,
          resolvedIp: targetAddr.address,
          dnsMs: dnsMs,
          message: '目标不可达',
        );
      }
      return ProbeSample(
        seq: seq,
        timestamp: now,
        status: ProbeStatus.timeout,
        target: label,
        resolvedIp: targetAddr.address,
        dnsMs: dnsMs,
        message: '连接超时',
      );
    } on TimeoutException {
      return ProbeSample(
        seq: seq,
        timestamp: now,
        status: ProbeStatus.timeout,
        target: label,
        resolvedIp: targetAddr.address,
        dnsMs: dnsMs,
        message: '连接超时',
      );
    } catch (e) {
      return ProbeSample(
        seq: seq,
        timestamp: now,
        status: ProbeStatus.error,
        target: label,
        resolvedIp: targetAddr.address,
        dnsMs: dnsMs,
        message: '$e',
      );
    }
  }
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/neteng_models.dart';
import '../utils/address_converter.dart';
import '../utils/platform_info.dart';
import '../utils/system_parsers.dart';
import '../utils/text_encoding.dart';

typedef PmtudProbeFn = Future<({bool ok, double? rttMs, String? detail})> Function(
  String host,
  int payloadBytes,
  bool isIpv6,
);

/// Binary-search Path MTU / Jumbo Frame Discovery using OS `ping` with DF (Don't Fragment).
class PmtudService {
  static String? hintForMtu(int mtu, {required bool isIpv6}) {
    if (mtu >= 9000) return '支持 9000 字节巨型帧 (Jumbo Frame)';
    if (mtu == 1500) return '标准以太网 MTU (1500)';
    if (mtu == 1492) return '典型 PPPoE 拨号链路 MTU (1492)';
    if (mtu == 1476) return '可能经过 GRE 隧道 (1476)';
    if (mtu == 1450) return '可能经过 VXLAN 覆盖网 (1450)';
    if (mtu == 1420 || mtu == 1412) return '可能经过 WireGuard 隧道 ($mtu)';
    if (mtu >= 1360 && mtu <= 1440) return '可能经过 IPsec / OpenVPN / 运营商封装隧道';
    if (isIpv6 && mtu == 1280) return 'IPv6 协议最小 MTU (1280)';
    if (mtu < 1280) return '路径 MTU 偏小，建议排查沿途隧道或接口 MTU 配置';
    return null;
  }

  static Future<({bool ok, double? rttMs, String? detail})> _defaultProbe(
    String host,
    int payloadBytes,
    bool isIpv6,
  ) async {
    String exe;
    List<String> args;
    if (PlatformInfo.isWindows) {
      exe = 'ping';
      args = [
        if (isIpv6) '-6' else '-4',
        '-n',
        '1',
        '-f',
        '-l',
        '$payloadBytes',
        '-w',
        '1200',
        host,
      ];
    } else if (PlatformInfo.isMacOS) {
      exe = isIpv6 ? '/sbin/ping6' : '/sbin/ping';
      args = isIpv6
          ? ['-c', '1', '-D', '-s', '$payloadBytes', host]
          : ['-c', '1', '-D', '-s', '$payloadBytes', '-W', '1200', host];
    } else {
      exe = isIpv6 ? 'ping6' : 'ping';
      if (PlatformInfo.isAndroid && File('/system/bin/$exe').existsSync()) {
        exe = '/system/bin/$exe';
      }
      args = ['-c', '1', '-M', 'do', '-s', '$payloadBytes', '-W', '2', host];
    }

    try {
      final res = await Process.run(
        exe,
        args,
        stdoutEncoding: null,
        stderrEncoding: null,
      ).timeout(const Duration(milliseconds: 2200));
      final out =
          '${TextEncodingUtils.decodeProcessOutput(res.stdout)}\n${TextEncodingUtils.decodeProcessOutput(res.stderr)}';
      final parsed = SystemParsers.parsePingLine(out);
      if (res.exitCode == 0 && parsed.rttMs != null) {
        return (ok: true, rttMs: parsed.rttMs, detail: '通过');
      }
      final low = out.toLowerCase();
      if (low.contains('frag') ||
          low.contains('too long') ||
          low.contains('message too long') ||
          out.contains('需要拆分') ||
          out.contains('DF')) {
        return (ok: false, rttMs: null, detail: '需分片 (DF 被拒)');
      }
      if (low.contains('unreachable') || out.contains('无法访问')) {
        return (ok: false, rttMs: null, detail: '不可达');
      }
      return (ok: false, rttMs: null, detail: '超时或被拦截');
    } on TimeoutException {
      return (ok: false, rttMs: null, detail: '超时');
    } catch (e) {
      return (ok: false, rttMs: null, detail: '$e');
    }
  }

  static Stream<PmtudResult> discover({
    required String rawHost,
    bool isIpv6 = false,
    bool includeJumbo = false,
    bool Function()? isCancelled,
    @visibleForTesting PmtudProbeFn? probeFn,
    @visibleForTesting bool? canRunOverride,
  }) async* {
    final host = AddressConverter.parseHostPort(rawHost).host.trim();
    if (!AddressConverter.isSafeHostArg(host)) {
      yield PmtudResult(
        host: rawHost,
        isIpv6: isIpv6,
        steps: const [],
        error: '请输入有效的目标 IP 或域名',
        done: true,
      );
      return;
    }
    final canRun = canRunOverride ?? (PlatformInfo.isDesktop || PlatformInfo.isAndroid);
    if (!canRun) {
      yield PmtudResult(
        host: host,
        isIpv6: isIpv6,
        steps: const [],
        error: '当前平台（iOS / Web）无法调用带 DF 标志的系统 ping，请在桌面端或 Android 上使用路径 MTU 探测。',
        done: true,
      );
      return;
    }

    final probe = probeFn ?? _defaultProbe;
    final actualV6 = isIpv6 || host.contains(':');
    final headerBytes = actualV6 ? 48 : 28; // IPv6(40)+ICMPv6(8) or IPv4(20)+ICMP(8)
    final minMtu = actualV6 ? 1280 : 576;
    final maxMtu = includeJumbo ? 9000 : 1500;
    final minPayload = minMtu - headerBytes;
    final maxPayload = maxMtu - headerBytes;
    final steps = <PmtudStep>[];

    Future<bool> testPayload(int payload) async {
      final r = await probe(host, payload, actualV6);
      steps.add(PmtudStep(
        payloadBytes: payload,
        mtuBytes: payload + headerBytes,
        ok: r.ok,
        rttMs: r.rttMs,
        detail: r.detail,
      ));
      return r.ok;
    }

    // 1. Verify reachability with a tiny packet first.
    final baseOk = await testPayload(64);
    yield PmtudResult(host: host, isIpv6: actualV6, steps: List.unmodifiable(steps));
    if (isCancelled?.call() == true) return;
    if (!baseOk) {
      yield PmtudResult(
        host: host,
        isIpv6: actualV6,
        steps: List.unmodifiable(steps),
        error: '目标 $host 连 64 字节 ICMP 探测包都无响应，可能禁 Ping 或网络不可达。',
        done: true,
      );
      return;
    }

    // 2. Fast-path check upper bound (1500 first when probing jumbo).
    var lo = minPayload;
    var hi = maxPayload;
    if (includeJumbo) {
      final stdPayload = 1500 - headerBytes;
      final stdOk = await testPayload(stdPayload);
      yield PmtudResult(host: host, isIpv6: actualV6, steps: List.unmodifiable(steps));
      if (isCancelled?.call() == true) return;
      if (stdOk) {
        lo = stdPayload;
        final jumboOk = await testPayload(maxPayload);
        yield PmtudResult(host: host, isIpv6: actualV6, steps: List.unmodifiable(steps));
        if (jumboOk) {
          final mtu = maxMtu;
          yield PmtudResult(
            host: host,
            isIpv6: actualV6,
            steps: List.unmodifiable(steps),
            mtu: mtu,
            mss: mtu - (actualV6 ? 60 : 40),
            hint: hintForMtu(mtu, isIpv6: actualV6),
            done: true,
          );
          return;
        }
        hi = maxPayload - 1;
      } else {
        hi = stdPayload - 1;
      }
    } else {
      final topOk = await testPayload(maxPayload);
      yield PmtudResult(host: host, isIpv6: actualV6, steps: List.unmodifiable(steps));
      if (topOk) {
        final mtu = maxMtu;
        yield PmtudResult(
          host: host,
          isIpv6: actualV6,
          steps: List.unmodifiable(steps),
          mtu: mtu,
          mss: mtu - (actualV6 ? 60 : 40),
          hint: hintForMtu(mtu, isIpv6: actualV6),
          done: true,
        );
        return;
      }
      hi = maxPayload - 1;
    }

    // 3. Binary search for exact maximum DF payload.
    var best = 64;
    if (lo > minPayload) {
      best = lo;
    } else {
      final minOk = await testPayload(minPayload);
      yield PmtudResult(host: host, isIpv6: actualV6, steps: List.unmodifiable(steps));
      if (minOk) {
        best = minPayload;
        lo = minPayload + 1;
      } else {
        hi = minPayload - 1;
        lo = 65;
      }
    }

    while (lo <= hi && isCancelled?.call() != true) {
      final mid = lo + ((hi - lo) >> 1);
      final ok = await testPayload(mid);
      yield PmtudResult(host: host, isIpv6: actualV6, steps: List.unmodifiable(steps));
      if (ok) {
        best = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }

    if (isCancelled?.call() == true) return;
    final mtu = best + headerBytes;
    yield PmtudResult(
      host: host,
      isIpv6: actualV6,
      steps: List.unmodifiable(steps),
      mtu: mtu,
      mss: mtu - (actualV6 ? 60 : 40),
      hint: hintForMtu(mtu, isIpv6: actualV6),
      done: true,
    );
  }
}

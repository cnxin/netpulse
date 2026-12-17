import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum IcmpProbeMode {
  icmp('icmp', 'ICMP'),
  udp('udp', 'UDP');

  const IcmpProbeMode(this.wire, this.label);
  final String wire;
  final String label;
}

enum IcmpProbeStatus {
  reply,
  ttlExceeded,
  destUnreach,
  timeout,
  unsupported,
  error,
}

@immutable
class IcmpProbeResult {
  const IcmpProbeResult({
    required this.status,
    this.ip,
    this.rttMs,
    this.code,
    this.message,
  });

  final IcmpProbeStatus status;
  final String? ip;
  final double? rttMs;
  final int? code;
  final String? message;
}

/// Bridge to the unprivileged native ICMP/UDP single-hop probe channel
/// (Android C JNI + IP_RECVERR, iOS/macOS Darwin SOCK_DGRAM, Windows IcmpSendEcho).
class NativeIcmpService {
  static const MethodChannel channel = MethodChannel('com.cnxin.netpulse/icmp');

  static Future<IcmpProbeResult> probeHop({
    required String ip,
    required int ttl,
    required int seq,
    int timeoutMs = 1500,
    bool isIpv6 = false,
    IcmpProbeMode mode = IcmpProbeMode.icmp,
  }) async {
    try {
      final raw = await channel.invokeMethod<dynamic>('probeHop', {
        'ip': ip,
        'ttl': ttl.clamp(1, 255),
        'seq': seq & 0xFFFF,
        'timeoutMs': timeoutMs.clamp(100, 10000),
        'isIpv6': isIpv6,
        'mode': mode.wire,
      });
      if (raw is! Map) {
        return const IcmpProbeResult(
          status: IcmpProbeStatus.error,
          message: '原生探测返回格式无效',
        );
      }
      final statusStr = raw['status']?.toString() ?? 'error';
      final status = switch (statusStr) {
        'reply' => IcmpProbeStatus.reply,
        'ttl_exceeded' => IcmpProbeStatus.ttlExceeded,
        'dest_unreach' => IcmpProbeStatus.destUnreach,
        'timeout' => IcmpProbeStatus.timeout,
        'unsupported' => IcmpProbeStatus.unsupported,
        _ => IcmpProbeStatus.error,
      };
      final rttRaw = raw['rttMs'];
      final rtt = rttRaw is num ? rttRaw.toDouble() : null;
      final codeRaw = raw['code'];
      final code = codeRaw is num ? codeRaw.toInt() : null;
      final replyIp = raw['ip']?.toString();
      return IcmpProbeResult(
        status: status,
        ip: (replyIp != null && replyIp.isNotEmpty) ? replyIp : null,
        rttMs: rtt,
        code: code,
        message: raw['message']?.toString(),
      );
    } on MissingPluginException {
      return const IcmpProbeResult(
        status: IcmpProbeStatus.unsupported,
        message: '当前平台未注册原生 ICMP 通道',
      );
    } on PlatformException catch (e) {
      return IcmpProbeResult(
        status: IcmpProbeStatus.error,
        message: e.message ?? e.code,
      );
    } catch (e) {
      return IcmpProbeResult(
        status: IcmpProbeStatus.error,
        message: '$e',
      );
    }
  }
}

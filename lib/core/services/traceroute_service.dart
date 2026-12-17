import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/batch2_models.dart';
import '../utils/address_converter.dart';
import '../utils/platform_info.dart';
import '../utils/subnet_math.dart';
import '../utils/system_parsers.dart';
import 'ip_geo_service.dart';

class TracerouteService {
  static final Map<String, ({String? geo, String? asn})> _geoCache = {};

  /// Runs one or continuous (MTR) traceroute rounds, emitting updated hop lists.
  static Stream<({List<TraceHop> hops, int round, bool running, String? note})> trace({
    required String rawHost,
    int maxHops = 20,
    bool ipv6 = false,
    bool continuous = false,
    bool lookupGeo = true,
    bool Function()? isCancelled,
  }) async* {
    final host = AddressConverter.parseHostPort(rawHost).host.trim();
    if (!AddressConverter.isSafeHostArg(host)) {
      yield (hops: const [], round: 0, running: false, note: '请输入有效的域名或 IP 地址');
      return;
    }
    if (PlatformInfo.isIOS) {
      yield (
        hops: const [],
        round: 0,
        running: false,
        note: 'iOS 沙盒暂不支持调用系统 traceroute，请在 Windows / macOS / Android 端使用。',
      );
      return;
    }

    final hopsByNum = <int, TraceHop>{};
    var round = 0;

    while (isCancelled?.call() != true) {
      round += 1;
      String exe;
      List<String> args;
      if (PlatformInfo.isWindows) {
        exe = 'tracert';
        args = [if (ipv6) '-6' else '-4', '-d', '-h', '$maxHops', '-w', '1500', host];
      } else if (PlatformInfo.isMacOS) {
        exe = ipv6 ? '/usr/sbin/traceroute6' : '/usr/sbin/traceroute';
        args = ['-n', '-q', '1', '-w', '2', '-m', '$maxHops', host];
      } else {
        exe = ipv6 ? 'traceroute6' : 'traceroute';
        args = ['-n', '-q', '1', '-w', '2', '-m', '$maxHops', host];
      }

      Process? proc;
      try {
        proc = await Process.start(exe, args);
      } catch (e) {
        yield (
          hops: _sorted(hopsByNum),
          round: round,
          running: false,
          note: '无法启动 $exe（部分精简 Android/Linux 设备未预装 traceroute）：$e',
        );
        return;
      }

      final lineStream = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      final seenInRound = <int>{};
      final geoTasks = <Future<void>>[];

      await for (final line in lineStream) {
        if (isCancelled?.call() == true) {
          proc.kill();
          break;
        }
        final parsed = SystemParsers.parseTracerouteLine(line);
        if (parsed == null) continue;
        seenInRound.add(parsed.hop);
        final prev = hopsByNum[parsed.hop] ?? TraceHop(hop: parsed.hop);
        final nextRtts = [...prev.rttsMs, ...parsed.rttsMs];
        if (nextRtts.length > 50) nextRtts.removeRange(0, nextRtts.length - 50);
        final isLost = parsed.isTimeout || parsed.rttsMs.isEmpty;
        final ip = parsed.ip ?? prev.ip;
        final cached = ip != null ? _geoCache[ip] : null;
        hopsByNum[parsed.hop] = prev.copyWith(
          ip: ip,
          rttsMs: nextRtts,
          sent: prev.sent + 1,
          lost: prev.lost + (isLost ? 1 : 0),
          geo: prev.geo ?? cached?.geo,
          asn: prev.asn ?? cached?.asn,
        );

        if (lookupGeo && ip != null && cached == null && _isPublicIp(ip)) {
          _geoCache[ip] = (geo: null, asn: null);
          geoTasks.add(IpGeoService.lookupOne(ip).then((g) {
            if (g.error == null) {
              _geoCache[ip] = (geo: g.locationText, asn: g.asn ?? g.isp);
              final cur = hopsByNum[parsed.hop];
              if (cur != null && cur.ip == ip) {
                hopsByNum[parsed.hop] = cur.copyWith(geo: g.locationText, asn: g.asn ?? g.isp);
              }
            }
          }).catchError((_) {}));
        }

        yield (hops: _sorted(hopsByNum), round: round, running: true, note: null);
      }

      try {
        await proc.exitCode.timeout(const Duration(seconds: 2));
      } catch (_) {
        proc.kill();
      }
      if (geoTasks.isNotEmpty) {
        await Future.wait(geoTasks).timeout(const Duration(seconds: 3), onTimeout: () => const []);
      }

      yield (hops: _sorted(hopsByNum), round: round, running: continuous && isCancelled?.call() != true, note: null);

      if (!continuous || isCancelled?.call() == true) break;
      await Future.delayed(const Duration(milliseconds: 1200));
    }

    yield (hops: _sorted(hopsByNum), round: round, running: false, note: null);
  }

  static List<TraceHop> _sorted(Map<int, TraceHop> map) {
    final list = map.values.toList()..sort((a, b) => a.hop.compareTo(b.hop));
    return list;
  }

  static bool _isPublicIp(String ip) {
    final v4 = SubnetMath.parseIpv4(ip);
    if (v4 != null) return SubnetMath.classifyIpv4(v4).startsWith('公网');
    final v6 = SubnetMath.parseIpv6(ip);
    if (v6 != null) return SubnetMath.classifyIpv6Scope(v6) == 'gua';
    return false;
  }
}

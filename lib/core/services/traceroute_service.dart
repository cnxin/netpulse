import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../models/batch2_models.dart';
import '../utils/address_converter.dart';
import '../utils/platform_info.dart';
import '../utils/subnet_math.dart';
import '../utils/system_parsers.dart';
import 'ip_geo_service.dart';
import 'native_icmp_service.dart';

/// Cooperative cancellation token for traceroute / MTR streams and fallback processes.
class TraceCancellationToken {
  bool _cancelled = false;
  final List<VoidCallback> _listeners = [];

  bool get isCancelled => _cancelled;

  void addListener(VoidCallback cb) {
    if (_cancelled) {
      cb();
    } else {
      _listeners.add(cb);
    }
  }

  void removeListener(VoidCallback cb) {
    _listeners.remove(cb);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final copy = List<VoidCallback>.from(_listeners);
    _listeners.clear();
    for (final cb in copy) {
      try {
        cb();
      } catch (_) {}
    }
  }
}

typedef TraceUpdate = ({
  List<TraceHop> hops,
  int round,
  int? totalRounds,
  bool running,
  bool reachedTarget,
  bool earlyStopped,
  String? resolvedIp,
  String? engineLabel,
  String? note,
});

enum _TraceEngine {
  nativeIcmp('原生 ICMP'),
  nativeUdp('原生 UDP'),
  pingFallback('ping 兜底'),
  tracertFallback('tracert 兜底'),
  tracerouteFallback('traceroute 兜底');

  const _TraceEngine(this.label);
  final String label;
}

class TracerouteService {
  static final Map<String, ({String? geo, String? asn})> _geoCache = {};
  static const int _discoveryWindow = 5;
  static const int _refinementConcurrency = 12;
  static const int _mtrConcurrency = 10;
  static const int _consecutiveTimeoutLimit = 10;
  static const int _defaultSingleShotRounds = 3;
  static const Duration _defaultLaunchStagger = Duration(milliseconds: 25);
  static const Duration _defaultRoundGap = Duration(milliseconds: 200);
  static const int _maxRttSamples = 100;

  @visibleForTesting
  static void clearGeoCacheForTesting() => _geoCache.clear();

  /// Maps standard ICMPv4/ICMPv6 Destination Unreachable codes to traceroute flags.
  @visibleForTesting
  static String formatUnreachableFlag(int? code, {bool isIpv6 = false}) {
    if (isIpv6) {
      return switch (code) {
        0 || 6 => '!N',
        1 || 5 => '!X',
        2 => '!S',
        3 => '!H',
        4 => '!P',
        _ => '!U',
      };
    }
    return switch (code) {
      0 || 6 || 11 => '!N',
      1 || 7 || 12 => '!H',
      2 || 3 => '!P',
      4 => '!F',
      9 || 10 || 13 => '!X',
      _ => '!U',
    };
  }

  static Future<List<InternetAddress>> _defaultLookup(
    String host,
    InternetAddressType type,
  ) =>
      InternetAddress.lookup(host, type: type);

  /// Runs one (traceroute) or continuous (MTR) concurrent rounds with automatic engine negotiation:
  /// native ICMP -> native UDP (Android/Linux) -> OS ping / tracert / traceroute fallback.
  static Stream<TraceUpdate> trace({
    required String rawHost,
    int maxHops = 20,
    bool ipv6 = false,
    bool continuous = false,
    bool lookupGeo = true,
    IcmpProbeMode mode = IcmpProbeMode.icmp,
    int timeoutMs = 1500,
    int singleShotRounds = _defaultSingleShotRounds,
    Duration mtrInterval = const Duration(milliseconds: 900),
    Duration launchStagger = _defaultLaunchStagger,
    Duration roundGap = _defaultRoundGap,
    TraceCancellationToken? cancelToken,
    @visibleForTesting
    Future<List<InternetAddress>> Function(String host, InternetAddressType type)? dnsLookup,
    @visibleForTesting
    Future<({String? geo, String? asn})?> Function(String ip)? geoLookup,
    @visibleForTesting bool? isAndroidOrLinuxOverride,
  }) {
    final controller = StreamController<TraceUpdate>();
    final token = cancelToken ?? TraceCancellationToken();
    controller.onCancel = token.cancel;

    void emit(TraceUpdate update) {
      if (!controller.isClosed) {
        controller.add(update);
      }
    }

    unawaited(
      _run(
        rawHost: rawHost,
        maxHops: maxHops.clamp(1, 64),
        ipv6: ipv6,
        continuous: continuous,
        lookupGeo: lookupGeo,
        mode: mode,
        timeoutMs: timeoutMs.clamp(100, 10000),
        singleShotRounds: singleShotRounds.clamp(1, 10),
        mtrInterval: mtrInterval,
        launchStagger: launchStagger,
        roundGap: roundGap,
        token: token,
        dnsLookup: dnsLookup ?? _defaultLookup,
        geoLookup: geoLookup,
        canUseUdp: isAndroidOrLinuxOverride ?? (PlatformInfo.isAndroid || PlatformInfo.isLinux),
        emit: emit,
      ).whenComplete(() {
        if (!controller.isClosed) {
          controller.close();
        }
      }),
    );

    return controller.stream;
  }

  static bool _isUnsupported(IcmpProbeResult r) {
    if (r.status == IcmpProbeStatus.unsupported) return true;
    return r.status == IcmpProbeStatus.error && (r.code == 1 || r.code == 13);
  }

  static bool _isTargetHit(IcmpProbeResult r, String targetIp, _TraceEngine engine) {
    if (r.status == IcmpProbeStatus.reply) return true;
    if (r.ip != null && r.ip == targetIp) return true;
    if (engine == _TraceEngine.nativeUdp &&
        r.status == IcmpProbeStatus.destUnreach &&
        (r.code == 3 || r.code == 4)) {
      return true;
    }
    return false;
  }

  static Future<void> _run({
    required String rawHost,
    required int maxHops,
    required bool ipv6,
    required bool continuous,
    required bool lookupGeo,
    required IcmpProbeMode mode,
    required int timeoutMs,
    required int singleShotRounds,
    required Duration mtrInterval,
    required Duration launchStagger,
    required Duration roundGap,
    required TraceCancellationToken token,
    required Future<List<InternetAddress>> Function(String host, InternetAddressType type)
        dnsLookup,
    required Future<({String? geo, String? asn})?> Function(String ip)? geoLookup,
    required bool canUseUdp,
    required void Function(TraceUpdate) emit,
  }) async {
    final host = AddressConverter.parseHostPort(rawHost).host.trim();
    if (!AddressConverter.isSafeHostArg(host)) {
      emit((
        hops: const [],
        round: 0,
        totalRounds: null,
        running: false,
        reachedTarget: false,
        earlyStopped: false,
        resolvedIp: null,
        engineLabel: null,
        note: '请输入有效的域名或 IP 地址',
      ));
      return;
    }
    if (PlatformInfo.isWeb) {
      emit((
        hops: const [],
        round: 0,
        totalRounds: null,
        running: false,
        reachedTarget: false,
        earlyStopped: false,
        resolvedIp: null,
        engineLabel: null,
        note: 'Web 端暂不支持路由追踪，请在桌面端或移动端使用。',
      ));
      return;
    }

    // 1. Single upfront DNS resolution
    InternetAddress targetAddr;
    final literal = InternetAddress.tryParse(host);
    if (literal != null) {
      targetAddr = literal;
    } else {
      try {
        final addrs = await dnsLookup(
          host,
          ipv6 ? InternetAddressType.IPv6 : InternetAddressType.IPv4,
        ).timeout(const Duration(seconds: 4));
        if (addrs.isEmpty) {
          emit((
            hops: const [],
            round: 0,
            totalRounds: null,
            running: false,
            reachedTarget: false,
            earlyStopped: false,
            resolvedIp: null,
            engineLabel: null,
            note: 'DNS 解析为空，无法解析 $host',
          ));
          return;
        }
        targetAddr = addrs.first;
      } catch (_) {
        emit((
          hops: const [],
          round: 0,
          totalRounds: null,
          running: false,
          reachedTarget: false,
          earlyStopped: false,
          resolvedIp: null,
          engineLabel: null,
          note: 'DNS 解析失败，请检查域名或 ${ipv6 ? "IPv6" : "IPv4"} 连通性',
        ));
        return;
      }
    }
    if (token.isCancelled) return;

    final targetIp = targetAddr.address;
    final actualV6 = targetAddr.type == InternetAddressType.IPv6;
    emit((
      hops: const [],
      round: 0,
      totalRounds: null,
      running: true,
      reachedTarget: false,
      earlyStopped: false,
      resolvedIp: targetIp,
      engineLabel: null,
      note: null,
    ));

    final activeProcs = <Process>{};
    void killAllProcs() {
      for (final p in List<Process>.from(activeProcs)) {
        try {
          p.kill();
        } catch (_) {}
      }
      activeProcs.clear();
    }

    token.addListener(killAllProcs);

    final hopsByNum = <int, TraceHop>{};
    final pendingGeo = <int, String>{};
    final geoTasks = <Future<void>>[];
    var round = 0;
    int? totalRounds;
    var seqCounter = 0;
    int? targetHop;
    var highestReplied = 0;
    var effectiveMax = maxHops;
    var earlyStopped = false;
    var discoveryDone = false;
    var finished = false;
    String? stickyNote;
    _TraceEngine? engine;

    int nextSeq() {
      seqCounter = (seqCounter + 1) & 0xFFFF;
      if (seqCounter == 0) seqCounter = 1;
      return seqCounter;
    }

    String? computeNote(String? explicit) {
      if (explicit != null) return explicit;
      if (stickyNote != null) return stickyNote;
      if (discoveryDone && targetHop == null) {
        if (highestReplied == 0) {
          return '前 $effectiveMax 跳均无响应，请检查网络连接或防火墙设置';
        }
        if (earlyStopped) {
          return '第 $highestReplied 跳后连续 $_consecutiveTimeoutLimit 跳无响应，已提前截断（未到达目标 $targetIp）。';
        }
        return '已达最大跳数 $maxHops，仍未收到目标 $targetIp 响应，可适当调大最大跳数。';
      }
      return null;
    }

    void pushState({required bool running, String? note}) {
      emit((
        hops: _sorted(hopsByNum),
        round: round,
        totalRounds: totalRounds,
        running: running,
        reachedTarget: targetHop != null,
        earlyStopped: earlyStopped && targetHop == null,
        resolvedIp: targetIp,
        engineLabel: engine?.label,
        note: computeNote(note),
      ));
    }

    void markTarget(int ttl) {
      if (targetHop != null && ttl >= targetHop!) return;
      targetHop = ttl;
      hopsByNum.removeWhere((h, _) => h > ttl);
      final cur = hopsByNum[ttl];
      if (cur != null && (!cur.isTarget || cur.flag != null)) {
        hopsByNum[ttl] = cur.copyWith(isTarget: true, clearFlag: true);
      }
    }

    Future<({String? geo, String? asn})?> resolveGeo(String ip) async {
      if (geoLookup != null) return geoLookup(ip);
      final g = await IpGeoService.lookupOne(ip);
      if (g.error != null) return null;
      return (geo: g.locationText, asn: g.asn ?? g.isp);
    }

    void queueGeo(int hopNum, String? ip) {
      if (!lookupGeo || ip == null || ip.isEmpty || !_isPublicIp(ip)) return;
      if (_geoCache.containsKey(ip)) return;
      pendingGeo[hopNum] = ip;
    }

    void flushPendingGeo() {
      if (pendingGeo.isEmpty || token.isCancelled) return;
      final batch = Map<int, String>.from(pendingGeo);
      pendingGeo.clear();
      for (final ip in batch.values.toSet()) {
        if (_geoCache.containsKey(ip)) continue;
        _geoCache[ip] = (geo: null, asn: null);
        geoTasks.add(
          resolveGeo(ip).then((g) {
            if (g == null) {
              _geoCache.remove(ip);
              return;
            }
            _geoCache[ip] = g;
            var changed = false;
            for (final entry in hopsByNum.entries.toList()) {
              if (entry.value.ip == ip) {
                hopsByNum[entry.key] = entry.value.copyWith(geo: g.geo, asn: g.asn);
                changed = true;
              }
            }
            if (changed && !token.isCancelled && !finished) {
              pushState(running: true);
            }
          }).catchError((_) {
            _geoCache.remove(ip);
          }),
        );
      }
    }

    Future<void> awaitGeo() async {
      if (!token.isCancelled && geoTasks.isNotEmpty) {
        await Future.wait(geoTasks).timeout(const Duration(seconds: 2), onTimeout: () => const []);
      }
    }

    void recordProbe(int ttl, IcmpProbeResult r, {bool isTargetHit = false}) {
      final prev = hopsByNum[ttl] ?? TraceHop(hop: ttl);
      final isLoss = r.status == IcmpProbeStatus.timeout ||
          r.status == IcmpProbeStatus.error ||
          r.status == IcmpProbeStatus.unsupported;
      final nextRtts = List<double>.from(prev.rttsMs);
      final nextSamples = List<double?>.from(prev.recentSamples);
      if (!isLoss) {
        final sample = (r.rttMs ?? 0.1).clamp(0.05, 60000.0);
        nextRtts.add(sample);
        if (nextRtts.length > _maxRttSamples) {
          nextRtts.removeRange(0, nextRtts.length - _maxRttSamples);
        }
        nextSamples.add(sample);
      } else {
        nextSamples.add(null);
      }
      if (nextSamples.length > 30) {
        nextSamples.removeRange(0, nextSamples.length - 30);
      }
      final responderIp = (r.ip != null && r.ip!.isNotEmpty) ? r.ip! : null;
      final primaryIp = (prev.ip != null && prev.ip!.isNotEmpty) ? prev.ip : responderIp;
      final nextAlts = List<String>.from(prev.alternateIps);
      if (responderIp != null &&
          primaryIp != null &&
          responderIp != primaryIp &&
          !nextAlts.contains(responderIp) &&
          nextAlts.length < 8) {
        nextAlts.add(responderIp);
      }
      final cached = primaryIp != null ? _geoCache[primaryIp] : null;
      final clearFlag = r.status == IcmpProbeStatus.reply ||
          r.status == IcmpProbeStatus.ttlExceeded ||
          isTargetHit;
      final flag = (r.status == IcmpProbeStatus.destUnreach && !isTargetHit)
          ? formatUnreachableFlag(r.code, isIpv6: actualV6)
          : null;
      hopsByNum[ttl] = prev.copyWith(
        ip: primaryIp,
        rttsMs: nextRtts,
        recentSamples: nextSamples,
        alternateIps: nextAlts,
        sent: prev.sent + 1,
        lost: prev.lost + (isLoss ? 1 : 0),
        geo: prev.geo ?? cached?.geo,
        asn: prev.asn ?? cached?.asn,
        flag: flag,
        clearFlag: clearFlag,
        isTarget: prev.isTarget || isTargetHit,
      );
      if (!isLoss) {
        queueGeo(ttl, primaryIp);
      }
    }

    try {
      // 2. Engine negotiation via TTL=1 native probe
      final preferredMode = (canUseUdp || mode == IcmpProbeMode.icmp) ? mode : IcmpProbeMode.icmp;
      IcmpProbeResult? firstResult = await NativeIcmpService.probeHop(
        ip: targetIp,
        ttl: 1,
        seq: nextSeq(),
        timeoutMs: timeoutMs,
        isIpv6: actualV6,
        mode: preferredMode,
      );
      if (token.isCancelled) return;

      if (!_isUnsupported(firstResult)) {
        engine = preferredMode == IcmpProbeMode.udp
            ? _TraceEngine.nativeUdp
            : _TraceEngine.nativeIcmp;
      } else if (canUseUdp && preferredMode == IcmpProbeMode.icmp) {
        final udpRes = await NativeIcmpService.probeHop(
          ip: targetIp,
          ttl: 1,
          seq: nextSeq(),
          timeoutMs: timeoutMs,
          isIpv6: actualV6,
          mode: IcmpProbeMode.udp,
        );
        if (token.isCancelled) return;
        if (!_isUnsupported(udpRes)) {
          engine = _TraceEngine.nativeUdp;
          firstResult = udpRes;
          stickyNote = '原生 ICMP 受限，已自动切换为 UDP 探测模式';
        }
      }

      if (engine == null) {
        firstResult = null;
        if (PlatformInfo.isIOS) {
          emit((
            hops: const [],
            round: 0,
            totalRounds: null,
            running: false,
            reachedTarget: false,
            earlyStopped: false,
            resolvedIp: targetIp,
            engineLabel: null,
            note: '当前 iOS 环境不支持非特权 ICMP 探测，请检查系统网络权限。',
          ));
          return;
        }
        if (PlatformInfo.isWindows) {
          engine = _TraceEngine.tracertFallback;
          stickyNote = '原生 ICMP 不可用，已自动切换系统 tracert 兜底';
        } else if (PlatformInfo.isMacOS) {
          engine = _TraceEngine.tracerouteFallback;
          stickyNote = '原生 ICMP 不可用，已自动切换系统 traceroute 兜底';
        } else {
          engine = _TraceEngine.pingFallback;
          stickyNote = '原生套接字受限，已自动切换系统 ping 并发兜底';
        }
      }

      final activeEngine = engine;
      if (activeEngine == _TraceEngine.tracertFallback ||
          activeEngine == _TraceEngine.tracerouteFallback) {
        totalRounds = continuous ? null : 1;
        await _runSubprocessTraceroute(
          engine: activeEngine,
          targetIp: targetIp,
          maxHops: maxHops,
          actualV6: actualV6,
          continuous: continuous,
          mtrInterval: mtrInterval,
          token: token,
          activeProcs: activeProcs,
          hopsByNum: hopsByNum,
          queueGeo: queueGeo,
          onTargetHit: markTarget,
          onRoundStart: (r) => round = r,
          onRoundComplete: () {
            discoveryDone = true;
            highestReplied = hopsByNum.values
                .where((h) => !h.isTimeout)
                .fold<int>(0, (m, h) => math.max(m, h.hop));
            flushPendingGeo();
          },
          onEmit: (running, {String? note}) => pushState(running: running, note: note),
        );
        await awaitGeo();
        finished = true;
        if (!token.isCancelled) {
          pushState(running: false);
        }
        return;
      }

      totalRounds = continuous ? null : singleShotRounds;

      Future<IcmpProbeResult> probeHop(int ttl) {
        if (activeEngine == _TraceEngine.pingFallback) {
          return _probeHopViaPing(
            targetIp: targetIp,
            ttl: ttl,
            timeoutMs: timeoutMs,
            isIpv6: actualV6,
            token: token,
            activeProcs: activeProcs,
          );
        }
        return NativeIcmpService.probeHop(
          ip: targetIp,
          ttl: ttl,
          seq: nextSeq(),
          timeoutMs: timeoutMs,
          isIpv6: actualV6,
          mode: activeEngine == _TraceEngine.nativeUdp ? IcmpProbeMode.udp : IcmpProbeMode.icmp,
        );
      }

      final paceClock = Stopwatch()..start();
      var nextLaunchUs = 0;
      final staggerUs = launchStagger.inMicroseconds;

      Future<IcmpProbeResult?> pacedProbeHop(
        int ttl, {
        bool Function()? shouldSkip,
      }) async {
        if (staggerUs > 0) {
          final nowUs = paceClock.elapsedMicroseconds;
          final scheduledUs = nowUs >= nextLaunchUs ? nowUs : nextLaunchUs;
          nextLaunchUs = scheduledUs + staggerUs;
          final waitUs = scheduledUs - nowUs;
          if (waitUs > 0) {
            await _cancellableDelay(Duration(microseconds: waitUs), token);
          }
        }
        if (token.isCancelled || (shouldSkip != null && shouldSkip())) {
          return null;
        }
        return probeHop(ttl);
      }

      // 3. Round 1 — concurrent discovery with staggered sliding window
      round = 1;
      var pingMissing = false;
      final completedTtls = <int>{};
      final repliedTtls = <int>{};

      void checkEarlyStop() {
        if (targetHop != null) return;
        var consec = 0;
        var k = highestReplied + 1;
        while (completedTtls.contains(k) && !repliedTtls.contains(k)) {
          consec++;
          if (consec >= _consecutiveTimeoutLimit) {
            earlyStopped = true;
            return;
          }
          k++;
        }
      }

      void applyRound1(int ttl, IcmpProbeResult r) {
        if (activeEngine == _TraceEngine.pingFallback && r.status == IcmpProbeStatus.unsupported) {
          pingMissing = true;
          return;
        }
        if (targetHop != null && ttl > targetHop!) return;
        final hit = _isTargetHit(r, targetIp, activeEngine);
        recordProbe(ttl, r, isTargetHit: hit);
        completedTtls.add(ttl);
        final replied = r.status != IcmpProbeStatus.timeout &&
            r.status != IcmpProbeStatus.error &&
            r.status != IcmpProbeStatus.unsupported;
        if (replied) {
          repliedTtls.add(ttl);
          if (ttl > highestReplied) highestReplied = ttl;
        }
        if (hit) {
          markTarget(ttl);
        } else {
          checkEarlyStop();
        }
        pushState(running: true);
      }

      var nextTtl = 1;
      if (firstResult != null) {
        applyRound1(1, firstResult);
        nextTtl = 2;
      }

      Future<void> discoveryWorker() async {
        while (!token.isCancelled && !earlyStopped && !pingMissing) {
          final ttl = nextTtl;
          if (ttl > maxHops) return;
          if (targetHop != null && ttl > targetHop!) return;
          nextTtl++;
          final res = await pacedProbeHop(
            ttl,
            shouldSkip: () => pingMissing || (targetHop != null && ttl > targetHop!),
          );
          if (res == null || token.isCancelled) return;
          applyRound1(ttl, res);
        }
      }

      if (targetHop == null && nextTtl <= maxHops && !token.isCancelled) {
        final workerCount = math.min(_discoveryWindow, maxHops - nextTtl + 1);
        await Future.wait(List.generate(workerCount, (_) => discoveryWorker()));
      }
      if (token.isCancelled) return;

      if (pingMissing) {
        finished = true;
        emit((
          hops: _sorted(hopsByNum),
          round: round,
          totalRounds: totalRounds,
          running: false,
          reachedTarget: targetHop != null,
          earlyStopped: false,
          resolvedIp: targetIp,
          engineLabel: activeEngine.label,
          note: '当前设备既不支持非特权 ICMP/UDP 套接字，也未找到可用的 ping 命令。',
        ));
        return;
      }

      if (targetHop != null) {
        effectiveMax = targetHop!;
      } else if (earlyStopped) {
        effectiveMax = highestReplied > 0
            ? highestReplied
            : math.min(maxHops, _consecutiveTimeoutLimit);
      } else {
        effectiveMax = maxHops;
      }
      hopsByNum.removeWhere((h, _) => h > effectiveMax);
      discoveryDone = true;

      final canRunExtraRounds = highestReplied > 0 || targetHop != null;
      if (!continuous && !canRunExtraRounds) {
        totalRounds = 1;
      }

      if (continuous) {
        flushPendingGeo();
      }

      final hasMoreRounds = continuous || (canRunExtraRounds && round < singleShotRounds);
      pushState(running: (hasMoreRounds || pendingGeo.isNotEmpty) && !token.isCancelled);

      // 4. Round 2..N — concurrent refinement (single-shot) or continuous MTR across 1..effectiveMax
      while (!token.isCancelled &&
          (continuous || (canRunExtraRounds && round < singleShotRounds))) {
        await _cancellableDelay(continuous ? mtrInterval : roundGap, token);
        if (token.isCancelled) break;
        round += 1;
        var cursor = 1;
        final cap = effectiveMax;
        final concurrency = continuous ? _mtrConcurrency : _refinementConcurrency;

        Future<void> roundWorker() async {
          while (!token.isCancelled) {
            final ttl = cursor;
            if (ttl > cap) return;
            cursor++;
            final res = await pacedProbeHop(
              ttl,
              shouldSkip: () => targetHop != null && ttl > targetHop!,
            );
            if (res == null || token.isCancelled) return;
            if (targetHop != null && ttl > targetHop!) return;
            final hit = _isTargetHit(res, targetIp, activeEngine);
            recordProbe(ttl, res, isTargetHit: hit);
            if (hit) {
              markTarget(ttl);
              if (ttl < effectiveMax) {
                effectiveMax = ttl;
                hopsByNum.removeWhere((h, _) => h > effectiveMax);
              }
            }
            pushState(running: true);
          }
        }

        final workers = math.min(concurrency, cap);
        await Future.wait(List.generate(workers, (_) => roundWorker()));
        if (token.isCancelled) break;
        if (continuous) {
          flushPendingGeo();
        }
        pushState(running: true);
      }

      if (!continuous && !token.isCancelled) {
        flushPendingGeo();
      }
      await awaitGeo();
      finished = true;
      if (!token.isCancelled) {
        pushState(running: false);
      }
    } finally {
      token.removeListener(killAllProcs);
      killAllProcs();
    }
  }

  static Future<IcmpProbeResult> _probeHopViaPing({
    required String targetIp,
    required int ttl,
    required int timeoutMs,
    required bool isIpv6,
    required TraceCancellationToken token,
    required Set<Process> activeProcs,
  }) async {
    if (token.isCancelled) {
      return const IcmpProbeResult(status: IcmpProbeStatus.timeout);
    }
    var exe = isIpv6 ? 'ping6' : 'ping';
    if (PlatformInfo.isAndroid && File('/system/bin/$exe').existsSync()) {
      exe = '/system/bin/$exe';
    }
    final timeoutSec = (timeoutMs / 1000).ceil().clamp(1, 10);
    final args = ['-n', '-c', '1', '-t', '$ttl', '-W', '$timeoutSec', targetIp];

    Process proc;
    try {
      proc = await Process.start(exe, args);
    } catch (e) {
      return IcmpProbeResult(status: IcmpProbeStatus.unsupported, message: '$e');
    }
    final sw = Stopwatch()..start();
    if (token.isCancelled) {
      proc.kill();
      return const IcmpProbeResult(status: IcmpProbeStatus.timeout);
    }
    activeProcs.add(proc);
    try {
      final outFuture = const Utf8Decoder(allowMalformed: true).bind(proc.stdout).join();
      final errFuture = const Utf8Decoder(allowMalformed: true).bind(proc.stderr).join();
      final combined = await Future.wait([outFuture, errFuture, proc.exitCode])
          .timeout(Duration(milliseconds: timeoutMs + 500));
      sw.stop();
      final output = '${combined[0]}\n${combined[1]}';
      final parsed = SystemParsers.parsePingHopOutput(output, targetIp);
      final elapsed = math.max(0.5, sw.elapsedMicroseconds / 1000.0);
      return switch (parsed.status) {
        'reply' => IcmpProbeResult(
            status: IcmpProbeStatus.reply,
            ip: parsed.ip ?? targetIp,
            rttMs: parsed.rttMs ?? elapsed,
          ),
        'ttl_exceeded' => IcmpProbeResult(
            status: IcmpProbeStatus.ttlExceeded,
            ip: parsed.ip,
            rttMs: parsed.rttMs ?? elapsed,
          ),
        'dest_unreach' => IcmpProbeResult(
            status: IcmpProbeStatus.destUnreach,
            ip: parsed.ip,
            rttMs: parsed.rttMs ?? elapsed,
          ),
        _ => const IcmpProbeResult(status: IcmpProbeStatus.timeout),
      };
    } on TimeoutException {
      proc.kill();
      return const IcmpProbeResult(status: IcmpProbeStatus.timeout);
    } catch (e) {
      proc.kill();
      return IcmpProbeResult(status: IcmpProbeStatus.error, message: '$e');
    } finally {
      activeProcs.remove(proc);
    }
  }

  static Future<void> _runSubprocessTraceroute({
    required _TraceEngine engine,
    required String targetIp,
    required int maxHops,
    required bool actualV6,
    required bool continuous,
    required Duration mtrInterval,
    required TraceCancellationToken token,
    required Set<Process> activeProcs,
    required Map<int, TraceHop> hopsByNum,
    required void Function(int hopNum, String? ip) queueGeo,
    required void Function(int hopNum) onTargetHit,
    required void Function(int round) onRoundStart,
    required VoidCallback onRoundComplete,
    required void Function(bool running, {String? note}) onEmit,
  }) async {
    var round = 0;
    while (!token.isCancelled) {
      round += 1;
      onRoundStart(round);
      final String exe;
      final List<String> args;
      if (engine == _TraceEngine.tracertFallback) {
        exe = 'tracert';
        args = [if (actualV6) '-6' else '-4', '-d', '-h', '$maxHops', '-w', '1500', targetIp];
      } else {
        exe = actualV6 ? '/usr/sbin/traceroute6' : '/usr/sbin/traceroute';
        args = ['-n', '-q', '1', '-w', '2', '-m', '$maxHops', targetIp];
      }

      Process proc;
      try {
        proc = await Process.start(exe, args);
      } catch (e) {
        onEmit(false, note: '无法启动系统兜底命令 $exe：$e');
        return;
      }
      if (token.isCancelled) {
        proc.kill();
        return;
      }
      activeProcs.add(proc);
      // Always drain stderr so the child subprocess can never block on a full pipe.
      unawaited(proc.stderr.drain<void>().catchError((_) {}));
      try {
        final lines = proc.stdout
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter());
        await for (final line in lines) {
          if (token.isCancelled) {
            proc.kill();
            break;
          }
          final parsed = SystemParsers.parseTracerouteLine(line);
          if (parsed == null) continue;
          final prev = hopsByNum[parsed.hop] ?? TraceHop(hop: parsed.hop);
          final nextRtts = [...prev.rttsMs, ...parsed.rttsMs];
          if (nextRtts.length > _maxRttSamples) {
            nextRtts.removeRange(0, nextRtts.length - _maxRttSamples);
          }
          final isLost = parsed.isTimeout || parsed.rttsMs.isEmpty;
          final nextSamples = List<double?>.from(prev.recentSamples)
            ..add(isLost ? null : parsed.rttsMs.last);
          if (nextSamples.length > 30) {
            nextSamples.removeRange(0, nextSamples.length - 30);
          }
          final responderIp = (parsed.ip != null && parsed.ip!.isNotEmpty) ? parsed.ip! : null;
          final primaryIp = (prev.ip != null && prev.ip!.isNotEmpty) ? prev.ip : responderIp;
          final nextAlts = List<String>.from(prev.alternateIps);
          if (responderIp != null &&
              primaryIp != null &&
              responderIp != primaryIp &&
              !nextAlts.contains(responderIp) &&
              nextAlts.length < 8) {
            nextAlts.add(responderIp);
          }
          final cached = primaryIp != null ? _geoCache[primaryIp] : null;
          final hit = (primaryIp != null && primaryIp == targetIp) ||
              (responderIp != null && responderIp == targetIp);
          hopsByNum[parsed.hop] = prev.copyWith(
            ip: primaryIp,
            rttsMs: nextRtts,
            recentSamples: nextSamples,
            alternateIps: nextAlts,
            sent: prev.sent + 1,
            lost: prev.lost + (isLost ? 1 : 0),
            geo: prev.geo ?? cached?.geo,
            asn: prev.asn ?? cached?.asn,
            isTarget: prev.isTarget || hit,
          );
          if (hit) onTargetHit(parsed.hop);
          if (!isLost) queueGeo(parsed.hop, primaryIp);
          onEmit(true);
        }
        try {
          await proc.exitCode.timeout(const Duration(seconds: 2));
        } catch (_) {
          proc.kill();
        }
      } finally {
        activeProcs.remove(proc);
      }

      onRoundComplete();
      if (!continuous || token.isCancelled) {
        if (!token.isCancelled) onEmit(true);
        break;
      }
      onEmit(true);
      await _cancellableDelay(mtrInterval, token);
    }
  }

  static Future<void> _cancellableDelay(Duration d, TraceCancellationToken token) {
    if (token.isCancelled || d <= Duration.zero) return Future.value();
    final c = Completer<void>();
    Timer? timer;
    void finish() {
      timer?.cancel();
      token.removeListener(finish);
      if (!c.isCompleted) c.complete();
    }

    timer = Timer(d, finish);
    token.addListener(finish);
    return c.future;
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

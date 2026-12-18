import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../models/batch3_models.dart';

class SpeedtestNodePreset {
  const SpeedtestNodePreset({
    required this.id,
    required this.name,
    required this.downUrl,
    required this.upUrl,
    required this.pingUrl,
    this.useHeadForPing = false,
  });

  final String id;
  final String name;
  final String downUrl;
  final String upUrl;
  final String pingUrl;
  final bool useHeadForPing;
}

/// Ad-free HTTP public speedtest (Cloudflare / CacheFly / custom LibreSpeed-compatible URL)
/// + lightweight NetPulse LAN peer-to-peer TCP throughput server/client.
class SpeedtestService {
  static const String defaultDownUrl = 'https://speed.cloudflare.com/__down?bytes=25000000';
  static const String defaultUpUrl = 'https://speed.cloudflare.com/__up';
  static const String defaultPingUrl = 'https://speed.cloudflare.com/__down?bytes=0';

  static const List<SpeedtestNodePreset> presets = [
    SpeedtestNodePreset(
      id: 'cloudflare',
      name: 'Cloudflare 全球',
      downUrl: 'https://speed.cloudflare.com/__down?bytes=25000000',
      upUrl: 'https://speed.cloudflare.com/__up',
      pingUrl: 'https://speed.cloudflare.com/__down?bytes=0',
    ),
    SpeedtestNodePreset(
      id: 'cloudflare_lite',
      name: 'Cloudflare 轻量 (10MB)',
      downUrl: 'https://speed.cloudflare.com/__down?bytes=10000000',
      upUrl: 'https://speed.cloudflare.com/__up',
      pingUrl: 'https://speed.cloudflare.com/__down?bytes=0',
    ),
    SpeedtestNodePreset(
      id: 'cachefly',
      name: 'CacheFly CDN (仅下载)',
      downUrl: 'https://cachefly.cachefly.net/10mb.test',
      upUrl: '',
      pingUrl: 'https://cachefly.cachefly.net/10mb.test',
      useHeadForPing: true,
    ),
    SpeedtestNodePreset(
      id: 'hetzner',
      name: 'Hetzner EU (仅下载)',
      downUrl: 'https://fsn1-speed.hetzner.com/100MB.bin',
      upUrl: '',
      pingUrl: 'https://fsn1-speed.hetzner.com/100MB.bin',
      useHeadForPing: true,
    ),
  ];

  /// Measures a single lightweight HTTP RTT in milliseconds to help pick the fastest node.
  static Future<double?> probeNodeLatency(
    String pingUrl, {
    bool useHead = false,
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final trimmed = pingUrl.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) return null;
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final sw = Stopwatch()..start();
      final req = useHead
          ? await client.headUrl(uri).timeout(timeout)
          : await client.getUrl(uri).timeout(timeout);
      final res = await req.close().timeout(timeout);
      await res.drain<void>().timeout(timeout);
      sw.stop();
      if (res.statusCode >= 500) return null;
      return sw.elapsedMicroseconds / 1000.0;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Runs latency -> concurrent download -> upload public speedtest.
  static Stream<SpeedtestProgress> runPublic({
    String downUrl = defaultDownUrl,
    String upUrl = defaultUpUrl,
    String pingUrl = defaultPingUrl,
    int downloadStreams = 3,
    int durationSeconds = 8,
    int uploadMegabytes = 10,
    bool Function()? isCancelled,
  }) async* {
    final samples = <double>[];
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      // 1. Latency + jitter (4 quick requests)
      yield const SpeedtestProgress(phase: 'latency', progress: 0.05);
      final rtts = <double>[];
      final pingUri = Uri.parse(pingUrl.trim().isEmpty ? defaultPingUrl : pingUrl.trim());
      for (var i = 0; i < 4 && isCancelled?.call() != true; i++) {
        try {
          final sw = Stopwatch()..start();
          final req = await client.getUrl(pingUri).timeout(const Duration(seconds: 4));
          final res = await req.close().timeout(const Duration(seconds: 4));
          await res.drain<void>();
          sw.stop();
          rtts.add(sw.elapsedMicroseconds / 1000.0);
        } catch (_) {}
      }
      if (isCancelled?.call() == true) {
        yield const SpeedtestProgress(phase: 'idle', progress: 0, done: true);
        return;
      }
      final avgLatency = rtts.isEmpty ? null : rtts.reduce((a, b) => a + b) / rtts.length;
      double? jitter;
      if (rtts.length > 1) {
        var diff = 0.0;
        for (var i = 1; i < rtts.length; i++) {
          diff += (rtts[i] - rtts[i - 1]).abs();
        }
        jitter = diff / (rtts.length - 1);
      }

      // 2. Concurrent download
      yield SpeedtestProgress(
        phase: 'download',
        progress: 0.12,
        latencyMs: avgLatency,
        jitterMs: jitter,
      );
      final downUri = Uri.parse(downUrl.trim().isEmpty ? defaultDownUrl : downUrl.trim());
      var totalDown = 0;
      final dlSw = Stopwatch()..start();
      var stopDown = false;
      final maxDur = Duration(seconds: durationSeconds.clamp(3, 20));

      Future<void> dlWorker() async {
        while (!stopDown && isCancelled?.call() != true && dlSw.elapsed < maxDur) {
          try {
            final req = await client.getUrl(downUri).timeout(const Duration(seconds: 6));
            final res = await req.close().timeout(const Duration(seconds: 6));
            await for (final chunk in res) {
              totalDown += chunk.length;
              if (stopDown || isCancelled?.call() == true || dlSw.elapsed >= maxDur) {
                break;
              }
            }
          } catch (_) {
            await Future.delayed(const Duration(milliseconds: 200));
          }
        }
      }

      final workers = Future.wait(List.generate(downloadStreams.clamp(1, 6), (_) => dlWorker()));
      var lastBytes = 0;
      var lastMs = 0;
      while (dlSw.elapsed < maxDur && isCancelled?.call() != true) {
        await Future.delayed(const Duration(milliseconds: 300));
        final curMs = math.max(1, dlSw.elapsedMilliseconds);
        final dt = math.max(1, curMs - lastMs);
        final instMbps = ((totalDown - lastBytes) * 8.0) / (dt * 1000.0);
        lastBytes = totalDown;
        lastMs = curMs;
        samples.add(instMbps);
        final pct = 0.12 + (curMs / maxDur.inMilliseconds).clamp(0.0, 1.0) * 0.48;
        yield SpeedtestProgress(
          phase: 'download',
          progress: pct,
          latencyMs: avgLatency,
          jitterMs: jitter,
          currentMbps: instMbps,
          downloadMbps: (totalDown * 8.0) / (curMs * 1000.0),
          totalBytes: totalDown,
          samplesMbps: List.of(samples),
        );
      }
      stopDown = true;
      await workers.timeout(const Duration(seconds: 2), onTimeout: () => const []);
      dlSw.stop();
      final finalDownMbps = dlSw.elapsedMilliseconds > 0
          ? (totalDown * 8.0) / (dlSw.elapsedMilliseconds * 1000.0)
          : 0.0;

      if (isCancelled?.call() == true) {
        yield SpeedtestProgress(
          phase: 'idle',
          progress: 0,
          latencyMs: avgLatency,
          jitterMs: jitter,
          downloadMbps: finalDownMbps,
          done: true,
        );
        return;
      }

      // 3. Upload (if upload URL provided)
      double? finalUpMbps;
      var totalUp = 0;
      if (upUrl.trim().isNotEmpty) {
        yield SpeedtestProgress(
          phase: 'upload',
          progress: 0.65,
          latencyMs: avgLatency,
          jitterMs: jitter,
          downloadMbps: finalDownMbps,
          totalBytes: totalDown,
          samplesMbps: List.of(samples),
        );
        final upUri = Uri.parse(upUrl.trim());
        final payload = Uint8List(256 * 1024); // 256 KB reusable chunk
        final targetBytes = uploadMegabytes.clamp(1, 50) * 1024 * 1024;
        final upSw = Stopwatch()..start();
        while (totalUp < targetBytes &&
            upSw.elapsed < const Duration(seconds: 8) &&
            isCancelled?.call() != true) {
          try {
            final req = await client.postUrl(upUri).timeout(const Duration(seconds: 6));
            final batch = math.min(2 * 1024 * 1024, targetBytes - totalUp);
            req.contentLength = batch;
            var sent = 0;
            while (sent < batch && isCancelled?.call() != true) {
              final n = math.min(payload.length, batch - sent);
              req.add(n == payload.length ? payload : payload.sublist(0, n));
              sent += n;
            }
            if (isCancelled?.call() == true) {
              req.abort();
              break;
            }
            await req.flush();
            final res = await req.close().timeout(const Duration(seconds: 6));
            await res.drain<void>();
            totalUp += batch;
            final curMs = math.max(1, upSw.elapsedMilliseconds);
            final mbps = (totalUp * 8.0) / (curMs * 1000.0);
            samples.add(mbps);
            final pct = 0.65 + (totalUp / targetBytes).clamp(0.0, 1.0) * 0.33;
            yield SpeedtestProgress(
              phase: 'upload',
              progress: pct,
              latencyMs: avgLatency,
              jitterMs: jitter,
              downloadMbps: finalDownMbps,
              uploadMbps: mbps,
              currentMbps: mbps,
              totalBytes: totalDown + totalUp,
              samplesMbps: List.of(samples),
            );
          } catch (_) {
            break;
          }
        }
        upSw.stop();
        if (totalUp > 0 && upSw.elapsedMilliseconds > 0) {
          finalUpMbps = (totalUp * 8.0) / (upSw.elapsedMilliseconds * 1000.0);
        }
      }

      yield SpeedtestProgress(
        phase: 'done',
        progress: 1.0,
        latencyMs: avgLatency,
        jitterMs: jitter,
        downloadMbps: finalDownMbps,
        uploadMbps: finalUpMbps,
        currentMbps: finalUpMbps ?? finalDownMbps,
        totalBytes: totalDown + totalUp,
        samplesMbps: List.of(samples),
        done: true,
      );
    } catch (e) {
      yield SpeedtestProgress(phase: 'error', progress: 0, error: '测速失败：$e', done: true);
    } finally {
      client.close(force: true);
    }
  }

  // ==================== LAN PEER-TO-PEER TCP SERVER ====================
  // Minimal 1-byte protocol:
  //   0x01 = client uploads data (server discards and counts bytes)
  //   0x02 = client downloads data (server streams 128 KB chunks until client closes)

  static Future<LanSpeedServer> startLanServer({int port = 5209}) async {
    final server = await ServerSocket.bind(InternetAddress.anyIPv4, port, shared: true);
    return LanSpeedServer._(server);
  }

  static Stream<SpeedtestProgress> runLanClient({
    required String host,
    int port = 5209,
    required bool upload,
    int durationSeconds = 8,
    bool Function()? isCancelled,
  }) async* {
    final clean = host.trim();
    if (clean.isEmpty) {
      yield const SpeedtestProgress(phase: 'error', progress: 0, error: '请输入服务端局域网 IP', done: true);
      return;
    }
    Socket? sock;
    final samples = <double>[];
    try {
      sock = await Socket.connect(clean, port, timeout: const Duration(seconds: 4));
      sock.add([upload ? 0x01 : 0x02]);
      await sock.flush();

      final maxDur = Duration(seconds: durationSeconds.clamp(3, 30));
      final sw = Stopwatch()..start();
      var total = 0;

      if (upload) {
        final chunk = Uint8List(128 * 1024);
        var lastReport = 0;
        var lastBytes = 0;
        while (sw.elapsed < maxDur && isCancelled?.call() != true) {
          sock.add(chunk);
          total += chunk.length;
          if (total % (1024 * 1024) == 0) {
            await sock.flush();
          }
          final curMs = sw.elapsedMilliseconds;
          if (curMs - lastReport >= 300) {
            final inst = ((total - lastBytes) * 8.0) / (math.max(1, curMs - lastReport) * 1000.0);
            lastBytes = total;
            lastReport = curMs;
            samples.add(inst);
            yield SpeedtestProgress(
              phase: 'upload',
              progress: (curMs / maxDur.inMilliseconds).clamp(0.0, 1.0),
              currentMbps: inst,
              uploadMbps: (total * 8.0) / (math.max(1, curMs) * 1000.0),
              totalBytes: total,
              samplesMbps: List.of(samples),
            );
          }
        }
        await sock.flush();
      } else {
        var lastReport = 0;
        var lastBytes = 0;
        await for (final data in sock) {
          total += data.length;
          final curMs = sw.elapsedMilliseconds;
          if (curMs - lastReport >= 300) {
            final inst = ((total - lastBytes) * 8.0) / (math.max(1, curMs - lastReport) * 1000.0);
            lastBytes = total;
            lastReport = curMs;
            samples.add(inst);
            yield SpeedtestProgress(
              phase: 'download',
              progress: (curMs / maxDur.inMilliseconds).clamp(0.0, 1.0),
              currentMbps: inst,
              downloadMbps: (total * 8.0) / (math.max(1, curMs) * 1000.0),
              totalBytes: total,
              samplesMbps: List.of(samples),
            );
          }
          if (sw.elapsed >= maxDur || isCancelled?.call() == true) break;
        }
      }

      sw.stop();
      final avgMbps = sw.elapsedMilliseconds > 0
          ? (total * 8.0) / (sw.elapsedMilliseconds * 1000.0)
          : 0.0;
      yield SpeedtestProgress(
        phase: 'done',
        progress: 1.0,
        downloadMbps: upload ? null : avgMbps,
        uploadMbps: upload ? avgMbps : null,
        currentMbps: avgMbps,
        totalBytes: total,
        samplesMbps: List.of(samples),
        done: true,
      );
    } catch (e) {
      yield SpeedtestProgress(phase: 'error', progress: 0, error: '连接或测速失败：$e', done: true);
    } finally {
      sock?.destroy();
    }
  }
}

class LanSpeedServer {
  LanSpeedServer._(this._server) {
    _server.listen(_handleClient);
  }

  final ServerSocket _server;
  final Set<Socket> _clients = <Socket>{};
  int activeClients = 0;
  int totalBytesTransferred = 0;
  void Function()? onStatsChanged;
  bool _closed = false;

  int get port => _server.port;

  void _handleClient(Socket client) {
    _clients.add(client);
    activeClients++;
    onStatsChanged?.call();
    int? mode;
    final chunk = Uint8List(128 * 1024);
    var sending = false;

    Future<void> pumpDownload() async {
      sending = true;
      var sent = 0;
      try {
        while (sending && !_closed) {
          client.add(chunk);
          sent += chunk.length;
          totalBytesTransferred += chunk.length;
          if (sent % (1024 * 1024) == 0) {
            await client.flush();
            onStatsChanged?.call();
          }
        }
      } catch (_) {}
    }

    client.listen(
      (data) {
        if (data.isEmpty) return;
        if (mode == null) {
          mode = data[0];
          if (mode == 0x02) {
            pumpDownload();
            return;
          }
          totalBytesTransferred += data.length - 1;
        } else if (mode == 0x01) {
          totalBytesTransferred += data.length;
        }
        onStatsChanged?.call();
      },
      onError: (_) {},
      onDone: () {
        sending = false;
        _clients.remove(client);
        activeClients = math.max(0, activeClients - 1);
        onStatsChanged?.call();
        client.destroy();
      },
      cancelOnError: true,
    );
  }

  Future<void> close() async {
    _closed = true;
    for (final c in List<Socket>.of(_clients)) {
      c.destroy();
    }
    _clients.clear();
    await _server.close();
  }
}

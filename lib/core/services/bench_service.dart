import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/neteng_models.dart';
import '../utils/address_converter.dart';
import '../utils/formatters.dart';
import '../utils/platform_info.dart';

/// Cooperative cancellation token for benchmark runs and iperf3 subprocesses.
class BenchCancelToken {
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

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final cb in List<VoidCallback>.from(_listeners)) {
      try {
        cb();
      } catch (_) {}
    }
    _listeners.clear();
  }
}

/// UDP packet framing for NetPulse Dual-End Protocol v2 (24-byte header):
///   0..3   magic: 0x4E504232 ("NPB2")
///   4..7   sessionHash (uint32)
///   8..9   streamId (uint16)
///   10..11 flags (uint16): 0x0001 = NAT punch
///   12..15 seq (uint32, 1-based)
///   16..23 sendTsUs (uint64)
const int kBenchUdpMagic = 0x4E504232;
const int kBenchUdpHeaderBytes = 24;
const int kBenchUdpFlagPunch = 0x0001;

int benchSessionHash(String sessionId) {
  var h = 2166136261;
  for (final c in sessionId.codeUnits) {
    h ^= c & 0xFF;
    h = (h * 16777619) & 0xFFFFFFFF;
  }
  return h;
}

bool _constantTimeEquals(String a, String b) {
  final ab = utf8.encode(a);
  final bb = utf8.encode(b);
  if (ab.length != bb.length) return false;
  var diff = 0;
  for (var i = 0; i < ab.length; i++) {
    diff |= ab[i] ^ bb[i];
  }
  return diff == 0;
}

void _applyDscp(dynamic socket, int dscp, {required bool isIpv6}) {
  if (dscp <= 0) return;
  final tos = (dscp & 0x3F) << 2;
  try {
    if (isIpv6) {
      // IPPROTO_IPV6 = 41 on Linux/macOS/Windows; IPV6_TCLASS differs per OS.
      final opt = Platform.isMacOS || Platform.isIOS
          ? 36
          : (Platform.isWindows ? 39 : 67);
      socket.setRawOption(RawSocketOption.fromInt(41, opt, tos));
    } else {
      // IPPROTO_IP = 0; IP_TOS = 1 (Linux/Android), 3 (macOS/iOS/Windows).
      final opt = (Platform.isLinux || Platform.isAndroid) ? 1 : 3;
      socket.setRawOption(RawSocketOption.fromInt(0, opt, tos));
    }
  } catch (_) {
    // Some OS / sandbox profiles ignore IP_TOS/IPV6_TCLASS without failing the socket.
  }
}

/// Tracks per-session UDP receiver statistics (RFC 3550 jitter, loss, out-of-order, duplicates).
class UdpRxTracker {
  int received = 0;
  int bytes = 0;
  int outOfOrder = 0;
  int duplicates = 0;
  int _maxSeq = 0;
  final Set<int> _recentSeqs = <int>{};
  int? _lastTransitUs;
  double _jitterUs = 0;

  int get lost => _maxSeq <= 0 ? 0 : math.max(0, _maxSeq - received);
  double get jitterMs => _jitterUs / 1000.0;

  void record(int seq, int sendTsUs, int recvTsUs, int byteLen) {
    if (seq <= 0) return;
    if (_recentSeqs.contains(seq)) {
      duplicates++;
      return;
    }
    _recentSeqs.add(seq);
    if (_recentSeqs.length > 8192) {
      final cutoff = math.max(0, _maxSeq - 4096);
      _recentSeqs.removeWhere((s) => s < cutoff);
    }
    received++;
    bytes += byteLen;
    if (seq < _maxSeq) {
      outOfOrder++;
    } else {
      _maxSeq = seq;
    }
    final transit = recvTsUs - sendTsUs;
    if (_lastTransitUs != null) {
      final d = (transit - _lastTransitUs!).abs().toDouble();
      _jitterUs += (d - _jitterUs) / 16.0;
    }
    _lastTransitUs = transit;
  }
}

Uint8List encodeBenchUdpPacket({
  required int sessionHash,
  required int streamId,
  required int seq,
  required int sendTsUs,
  required int totalBytes,
  int flags = 0,
}) {
  final size = totalBytes.clamp(kBenchUdpHeaderBytes, 8972);
  final buf = Uint8List(size);
  final bd = ByteData.sublistView(buf);
  bd.setUint32(0, kBenchUdpMagic);
  bd.setUint32(4, sessionHash & 0xFFFFFFFF);
  bd.setUint16(8, streamId & 0xFFFF);
  bd.setUint16(10, flags & 0xFFFF);
  bd.setUint32(12, seq & 0xFFFFFFFF);
  bd.setInt64(16, sendTsUs);
  return buf;
}

({int sessionHash, int streamId, int flags, int seq, int sendTsUs})?
    decodeBenchUdpPacket(Uint8List data) {
  if (data.length < kBenchUdpHeaderBytes) return null;
  final bd = ByteData.sublistView(data);
  if (bd.getUint32(0) != kBenchUdpMagic) return null;
  return (
    sessionHash: bd.getUint32(4),
    streamId: bd.getUint16(8),
    flags: bd.getUint16(10),
    seq: bd.getUint32(12),
    sendTsUs: bd.getInt64(16),
  );
}

class _ServerSession {
  _ServerSession({
    required this.id,
    required this.hash,
    required this.proto,
    required this.direction,
    required this.blockBytes,
    required this.targetMbps,
    required this.packetBytes,
    required this.dscp,
    required this.control,
  });

  final String id;
  final int hash;
  final String proto;
  final String direction;
  final int blockBytes;
  final double targetMbps;
  final int packetBytes;
  final int dscp;
  final Socket control;

  final Stopwatch clock = Stopwatch()..start();
  final UdpRxTracker udpRx = UdpRxTracker();
  final Set<Socket> dataSockets = <Socket>{};
  int tcpUpBytes = 0;
  int tcpDownBytes = 0;
  int udpDownBytes = 0;
  int udpDownSeq = 0;
  InternetAddress? clientUdpAddr;
  int? clientUdpPort;
  Timer? statsTimer;
  Timer? udpDownTimer;
  bool closed = false;
  int sec = 0;

  void sendStats({bool isFinal = false}) {
    if (closed) return;
    sec++;
    final payload = <String, dynamic>{
      'op': isFinal ? 'final' : 'stats',
      'sec': sec,
      'upBytes': proto == 'udp' ? udpRx.bytes : tcpUpBytes,
      'downBytes': proto == 'udp' ? udpDownBytes : tcpDownBytes,
      'udpRx': udpRx.received,
      'udpLost': udpRx.lost,
      'udpOoo': udpRx.outOfOrder,
      'udpDup': udpRx.duplicates,
      'jitterMs': double.parse(udpRx.jitterMs.toStringAsFixed(3)),
    };
    try {
      control.add(utf8.encode('${jsonEncode(payload)}\n'));
    } catch (_) {}
  }

  void close() {
    if (closed) return;
    closed = true;
    statsTimer?.cancel();
    udpDownTimer?.cancel();
    for (final s in List<Socket>.from(dataSockets)) {
      try {
        s.destroy();
      } catch (_) {}
    }
    dataSockets.clear();
    try {
      control.destroy();
    } catch (_) {}
  }
}

/// NetPulse Dual-End Protocol v2 server (TCP control/data + UDP data on same port, IPv4/IPv6 dual-stack).
class BenchServer {
  BenchServer._({
    required this.tcpServer,
    required this.udpSocket,
    required this.token,
    required this.dualStack,
  }) {
    tcpServer.listen(_onTcpClient);
    udpSocket.listen(_onUdpEvent);
  }

  final ServerSocket tcpServer;
  final RawDatagramSocket udpSocket;
  final String token;
  final bool dualStack;
  final Map<String, _ServerSession> _sessions = {};
  final Map<int, _ServerSession> _sessionsByHash = {};
  int totalBytes = 0;
  bool _closed = false;
  VoidCallback? onChanged;

  int get port => tcpServer.port;
  int get activeSessions => _sessions.length;
  int get activeStreams =>
      _sessions.values.fold<int>(0, (sum, s) => sum + s.dataSockets.length);

  static Future<BenchServer> start({
    int port = 5209,
    String token = '',
    bool ipv6 = true,
  }) async {
    ServerSocket tcp;
    RawDatagramSocket udp;
    var isDual = false;
    if (ipv6) {
      try {
        tcp = await ServerSocket.bind(InternetAddress.anyIPv6, port,
            v6Only: false, shared: true);
        udp = await RawDatagramSocket.bind(InternetAddress.anyIPv6, tcp.port,
            reuseAddress: true);
        isDual = true;
      } catch (_) {
        tcp = await ServerSocket.bind(InternetAddress.anyIPv4, port,
            shared: true);
        udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, tcp.port,
            reuseAddress: true);
      }
    } else {
      tcp = await ServerSocket.bind(InternetAddress.anyIPv4, port, shared: true);
      udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, tcp.port,
          reuseAddress: true);
    }
    return BenchServer._(
      tcpServer: tcp,
      udpSocket: udp,
      token: token.trim(),
      dualStack: isDual,
    );
  }

  void _onTcpClient(Socket sock) {
    final buf = BytesBuilder(copy: false);
    var handshakeDone = false;
    _ServerSession? dataSession;
    _ServerSession? ctrlSession;
    String? dataRole;
    var sending = false;

    void pumpDown(_ServerSession session) async {
      sending = true;
      final chunk = Uint8List(session.blockBytes.clamp(4096, 1024 * 1024));
      var sentSinceFlush = 0;
      try {
        while (sending && !session.closed && !_closed) {
          sock.add(chunk);
          session.tcpDownBytes += chunk.length;
          totalBytes += chunk.length;
          sentSinceFlush += chunk.length;
          if (sentSinceFlush >= 512 * 1024) {
            await sock.flush();
            sentSinceFlush = 0;
          }
        }
      } catch (_) {}
    }

    void handleLine(String line) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) return;
      Map<String, dynamic> msg;
      try {
        msg = jsonDecode(trimmed) as Map<String, dynamic>;
      } catch (_) {
        sock.destroy();
        return;
      }
      final op = msg['op']?.toString();
      if (op == 'hello') {
        final supplied = msg['token']?.toString() ?? '';
        if (token.isNotEmpty && !_constantTimeEquals(supplied, token)) {
          sock.add(utf8.encode('${jsonEncode({'ok': false, 'error': '配对码错误'})}\n'));
          sock.flush().then((_) => sock.destroy()).catchError((_) {});
          return;
        }
        final sid = msg['sessionId']?.toString() ??
            's_${DateTime.now().microsecondsSinceEpoch}';
        final proto = msg['proto'] == 'udp' ? 'udp' : 'tcp';
        final dir = switch (msg['dir']?.toString()) {
          'down' => 'down',
          'bidir' => 'bidir',
          _ => 'up',
        };
        final session = _ServerSession(
          id: sid,
          hash: benchSessionHash(sid),
          proto: proto,
          direction: dir,
          blockBytes: ((msg['blockBytes'] as num?)?.toInt() ?? 131072)
              .clamp(4096, 1024 * 1024),
          targetMbps: ((msg['targetMbps'] as num?)?.toDouble() ?? 50.0)
              .clamp(0.1, 10000.0),
          packetBytes: ((msg['packetBytes'] as num?)?.toInt() ?? 1400)
              .clamp(kBenchUdpHeaderBytes, 8972),
          dscp: ((msg['dscp'] as num?)?.toInt() ?? 0).clamp(0, 63),
          control: sock,
        );
        _sessions[sid]?.close();
        _sessions[sid] = session;
        _sessionsByHash[session.hash] = session;
        ctrlSession = session;
        sock.add(utf8.encode(
          '${jsonEncode({'ok': true, 'ver': 2, 'udpPort': udpSocket.port, 'server': 'netpulse-2.1'})}\n',
        ));
        session.statsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          session.sendStats();
          onChanged?.call();
        });
        onChanged?.call();
      } else if (op == 'data') {
        final sid = msg['sessionId']?.toString() ?? '';
        final session = _sessions[sid];
        if (session == null || session.closed) {
          sock.destroy();
          return;
        }
        handshakeDone = true;
        dataSession = session;
        dataRole = msg['role'] == 'down' ? 'down' : 'up';
        session.dataSockets.add(sock);
        try {
          sock.setOption(SocketOption.tcpNoDelay, true);
        } catch (_) {}
        _applyDscp(sock, session.dscp,
            isIpv6: sock.remoteAddress.type == InternetAddressType.IPv6);
        sock.add(utf8.encode('OK\n'));
        onChanged?.call();
        if (dataRole == 'down') {
          pumpDown(session);
        }
      } else if (op == 'finish' && ctrlSession != null) {
        ctrlSession!.sendStats(isFinal: true);
        Future.delayed(const Duration(milliseconds: 50), () {
          _removeSession(ctrlSession!);
        });
      }
    }

    sock.listen(
      (chunk) {
        if (handshakeDone) {
          if (dataRole == 'up' && dataSession != null && !dataSession!.closed) {
            dataSession!.tcpUpBytes += chunk.length;
            totalBytes += chunk.length;
          }
          return;
        }
        buf.add(chunk);
        final bytes = buf.toBytes();
        if (ctrlSession == null && bytes.length > 4096) {
          sock.destroy();
          return;
        }
        var start = 0;
        for (var i = 0; i < bytes.length; i++) {
          if (bytes[i] == 0x0A) {
            final line = utf8.decode(bytes.sublist(start, i), allowMalformed: true);
            start = i + 1;
            handleLine(line);
            if (handshakeDone) {
              if (dataRole == 'up' &&
                  dataSession != null &&
                  start < bytes.length) {
                final rem = bytes.length - start;
                dataSession!.tcpUpBytes += rem;
                totalBytes += rem;
              }
              buf.clear();
              return;
            }
          }
        }
        buf.clear();
        if (start < bytes.length) buf.add(bytes.sublist(start));
      },
      onError: (_) {},
      onDone: () {
        sending = false;
        if (dataSession != null) {
          dataSession!.dataSockets.remove(sock);
          onChanged?.call();
        }
        if (ctrlSession != null) {
          _removeSession(ctrlSession!);
        }
      },
      cancelOnError: true,
    );
  }

  void _onUdpEvent(RawSocketEvent ev) {
    if (ev != RawSocketEvent.read || _closed) return;
    while (true) {
      final dg = udpSocket.receive();
      if (dg == null) break;
      final hdr = decodeBenchUdpPacket(dg.data);
      if (hdr == null) continue;
      final session = _sessionsByHash[hdr.sessionHash];
      if (session == null || session.closed || session.proto != 'udp') continue;
      if ((hdr.flags & kBenchUdpFlagPunch) != 0) {
        session.clientUdpAddr = dg.address;
        session.clientUdpPort = dg.port;
        if ((session.direction == 'down' || session.direction == 'bidir') &&
            session.udpDownTimer == null) {
          _startServerUdpDownload(session);
        }
        continue;
      }
      if (session.direction == 'up' || session.direction == 'bidir') {
        session.udpRx.record(
          hdr.seq,
          hdr.sendTsUs,
          session.clock.elapsedMicroseconds,
          dg.data.length,
        );
        totalBytes += dg.data.length;
      }
    }
  }

  void _startServerUdpDownload(_ServerSession session) {
    final addr = session.clientUdpAddr;
    final port = session.clientUdpPort;
    if (addr == null || port == null) return;
    _applyDscp(udpSocket, session.dscp,
        isIpv6: addr.type == InternetAddressType.IPv6);
    final bytesPerSec = (session.targetMbps * 1_000_000) / 8.0;
    final pktSize = session.packetBytes;
    final paceSw = Stopwatch()..start();
    var sentBytes = 0;

    session.udpDownTimer = Timer.periodic(const Duration(milliseconds: 2), (t) {
      if (session.closed || _closed) {
        t.cancel();
        return;
      }
      final allowed = (paceSw.elapsedMicroseconds / 1_000_000.0) * bytesPerSec;
      var burst = 0;
      while (sentBytes + pktSize <= allowed && burst < 64) {
        session.udpDownSeq++;
        final pkt = encodeBenchUdpPacket(
          sessionHash: session.hash,
          streamId: 0,
          seq: session.udpDownSeq,
          sendTsUs: session.clock.elapsedMicroseconds,
          totalBytes: pktSize,
        );
        final n = udpSocket.send(pkt, addr, port);
        if (n <= 0) break;
        sentBytes += n;
        session.udpDownBytes += n;
        totalBytes += n;
        burst++;
      }
    });
  }

  void _removeSession(_ServerSession session) {
    session.close();
    _sessions.remove(session.id);
    if (_sessionsByHash[session.hash] == session) {
      _sessionsByHash.remove(session.hash);
    }
    onChanged?.call();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final s in List<_ServerSession>.from(_sessions.values)) {
      s.close();
    }
    _sessions.clear();
    _sessionsByHash.clear();
    udpSocket.close();
    await tcpServer.close();
    onChanged?.call();
  }
}

class BenchService {
  static const String _historyKey = 'np_bench_history_v1';

  static String generatePairingCode() {
    final rng = math.Random.secure();
    return (100000 + rng.nextInt(900000)).toString();
  }

  static Future<List<BenchHistoryItem>> loadHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_historyKey);
      if (raw == null || raw.isEmpty) return const [];
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map<String, dynamic>>()
          .map(BenchHistoryItem.fromJson)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<void> saveHistory(List<BenchHistoryItem> items) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _historyKey,
        jsonEncode(items.take(20).map((e) => e.toJson()).toList()),
      );
    } catch (_) {}
  }

  /// Runs a NetPulse Protocol v2 benchmark stream against [config.host]:[config.port].
  static Stream<BenchSnapshot> runNetPulseClient(
    BenchConfig config, {
    BenchCancelToken? cancelToken,
  }) async* {
    if (PlatformInfo.isWeb) {
      yield const BenchSnapshot(
        phase: 'error',
        error: 'Web 端不支持原始 TCP/UDP 打流，请使用桌面或移动端 NetPulse。',
        done: true,
      );
      return;
    }
    final cleanHost = AddressConverter.parseHostPort(config.host).host.trim();
    if (!AddressConverter.isSafeHostArg(cleanHost)) {
      yield const BenchSnapshot(
        phase: 'error',
        error: '请输入有效的服务端 IP 或域名',
        done: true,
      );
      return;
    }
    final token = cancelToken ?? BenchCancelToken();
    final port = config.port.clamp(1, 65535);
    final streams = config.streams.clamp(1, 16);
    final continuous = config.durationSeconds <= 0;
    final durSec = continuous ? 0 : config.durationSeconds.clamp(1, 3600);
    final blockBytes = config.blockBytes.clamp(4096, 1024 * 1024);
    final pktBytes = config.packetBytes.clamp(kBenchUdpHeaderBytes, 8972);
    final sessionId =
        'np_${DateTime.now().microsecondsSinceEpoch}_${math.Random().nextInt(99999)}';
    final sHash = benchSessionHash(sessionId);

    yield BenchSnapshot(phase: 'connecting', message: '正在连接 $cleanHost:$port ...');

    Socket? ctrl;
    final dataSockets = <Socket>[];
    RawDatagramSocket? udpSock;
    Timer? udpTimer;

    void cleanup() {
      udpTimer?.cancel();
      udpTimer = null;
      udpSock?.close();
      udpSock = null;
      for (final s in List<Socket>.from(dataSockets)) {
        try {
          s.destroy();
        } catch (_) {}
      }
      dataSockets.clear();
      try {
        ctrl?.destroy();
      } catch (_) {}
      ctrl = null;
    }

    token.addListener(cleanup);

    try {
      ctrl = await Socket.connect(cleanHost, port,
          timeout: const Duration(seconds: 5));
      if (token.isCancelled) return;
      final peerAddr = ctrl!.remoteAddress;
      final isV6 = peerAddr.type == InternetAddressType.IPv6;
      try {
        ctrl!.setOption(SocketOption.tcpNoDelay, true);
      } catch (_) {}

      final hello = {
        'op': 'hello',
        'ver': 2,
        'token': config.token.trim(),
        'proto': config.proto.wire,
        'dir': config.direction.wire,
        'streams': streams,
        'duration': durSec,
        'blockBytes': blockBytes,
        'targetMbps': config.targetMbps,
        'packetBytes': pktBytes,
        'dscp': config.dscp,
        'sessionId': sessionId,
      };
      ctrl!.add(utf8.encode('${jsonEncode(hello)}\n'));

      final ctrlLines = const Utf8Decoder(allowMalformed: true)
          .bind(ctrl!)
          .transform(const LineSplitter());
      final helloCompleter = Completer<Map<String, dynamic>>();
      final finalStatsCompleter = Completer<Map<String, dynamic>>();
      Map<String, dynamic>? latestServerStats;

      final ctrlSub = ctrlLines.listen(
        (line) {
          if (line.trim().isEmpty) return;
          try {
            final m = jsonDecode(line) as Map<String, dynamic>;
            if (!helloCompleter.isCompleted) {
              helloCompleter.complete(m);
              return;
            }
            if (m['op'] == 'stats') {
              latestServerStats = m;
            } else if (m['op'] == 'final') {
              latestServerStats = m;
              if (!finalStatsCompleter.isCompleted) {
                finalStatsCompleter.complete(m);
              }
            }
          } catch (_) {}
        },
        onError: (Object e) {
          if (!helloCompleter.isCompleted) helloCompleter.completeError(e);
        },
        onDone: () {
          if (!helloCompleter.isCompleted) {
            helloCompleter.completeError(const SocketException('服务端提前断开连接'));
          }
        },
      );

      final reply = await helloCompleter.future
          .timeout(const Duration(seconds: 4));
      if (reply['ok'] != true) {
        await ctrlSub.cancel();
        cleanup();
        yield BenchSnapshot(
          phase: 'error',
          error: reply['error']?.toString() ?? '服务端握手被拒绝',
          done: true,
        );
        return;
      }
      final udpPort = (reply['udpPort'] as num?)?.toInt() ?? port;

      var localUpBytes = 0;
      var localDownBytes = 0;
      final clientUdpRx = UdpRxTracker();
      final sw = Stopwatch()..start();

      if (config.proto == BenchProto.tcp) {
        Future<void> openStream(int idx, String role) async {
          final s = await Socket.connect(peerAddr, port,
              timeout: const Duration(seconds: 4));
          if (token.isCancelled) {
            s.destroy();
            return;
          }
          dataSockets.add(s);
          try {
            s.setOption(SocketOption.tcpNoDelay, config.tcpNoDelay);
          } catch (_) {}
          _applyDscp(s, config.dscp, isIpv6: isV6);
          s.add(utf8.encode(
            '${jsonEncode({'op': 'data', 'sessionId': sessionId, 'streamId': idx, 'role': role})}\n',
          ));
          final okCompleter = Completer<void>();
          var ready = false;
          final headerBuf = <int>[];
          s.listen(
            (chunk) {
              if (ready) {
                if (role == 'down') localDownBytes += chunk.length;
                return;
              }
              headerBuf.addAll(chunk);
              final nl = headerBuf.indexOf(0x0A);
              if (nl >= 0) {
                ready = true;
                if (role == 'down' && nl + 1 < headerBuf.length) {
                  localDownBytes += headerBuf.length - nl - 1;
                }
                if (!okCompleter.isCompleted) okCompleter.complete();
              }
            },
            onError: (_) {
              if (!okCompleter.isCompleted) okCompleter.complete();
            },
            onDone: () {
              if (!okCompleter.isCompleted) okCompleter.complete();
            },
          );
          await okCompleter.future.timeout(const Duration(seconds: 3));
          if (role == 'up') {
            final chunk = Uint8List(blockBytes);
            var sinceFlush = 0;
            unawaited(() async {
              try {
                while (!token.isCancelled &&
                    (continuous || sw.elapsed.inSeconds < durSec)) {
                  s.add(chunk);
                  localUpBytes += chunk.length;
                  sinceFlush += chunk.length;
                  if (sinceFlush >= 512 * 1024) {
                    await s.flush();
                    sinceFlush = 0;
                  }
                }
              } catch (_) {}
            }());
          }
        }

        final openers = <Future<void>>[];
        for (var i = 0; i < streams; i++) {
          if (config.direction == BenchDirection.up ||
              config.direction == BenchDirection.bidir) {
            openers.add(openStream(i, 'up'));
          }
          if (config.direction == BenchDirection.down ||
              config.direction == BenchDirection.bidir) {
            openers.add(openStream(i, 'down'));
          }
        }
        await Future.wait(openers);
      } else {
        udpSock = await RawDatagramSocket.bind(
          isV6 ? InternetAddress.anyIPv6 : InternetAddress.anyIPv4,
          0,
        );
        _applyDscp(udpSock, config.dscp, isIpv6: isV6);
        udpSock!.listen((ev) {
          if (ev != RawSocketEvent.read) return;
          while (true) {
            final dg = udpSock?.receive();
            if (dg == null) break;
            final hdr = decodeBenchUdpPacket(dg.data);
            if (hdr == null || hdr.sessionHash != sHash) continue;
            if ((hdr.flags & kBenchUdpFlagPunch) != 0) continue;
            clientUdpRx.record(
              hdr.seq,
              hdr.sendTsUs,
              sw.elapsedMicroseconds,
              dg.data.length,
            );
            localDownBytes += dg.data.length;
          }
        });
        // Send NAT punch packets so server learns client UDP tuple.
        final punch = encodeBenchUdpPacket(
          sessionHash: sHash,
          streamId: 0,
          seq: 0,
          sendTsUs: sw.elapsedMicroseconds,
          totalBytes: kBenchUdpHeaderBytes,
          flags: kBenchUdpFlagPunch,
        );
        for (var k = 0; k < 3; k++) {
          udpSock!.send(punch, peerAddr, udpPort);
        }

        if (config.direction == BenchDirection.up ||
            config.direction == BenchDirection.bidir) {
          final bytesPerSec =
              (config.targetMbps.clamp(0.1, 10000.0) * 1_000_000) / 8.0;
          final paceSw = Stopwatch()..start();
          var seq = 0;
          udpTimer = Timer.periodic(const Duration(milliseconds: 2), (t) {
            if (token.isCancelled ||
                udpSock == null ||
                (!continuous && sw.elapsed.inSeconds >= durSec)) {
              t.cancel();
              return;
            }
            final allowed =
                (paceSw.elapsedMicroseconds / 1_000_000.0) * bytesPerSec;
            var burst = 0;
            while (localUpBytes + pktBytes <= allowed && burst < 64) {
              seq++;
              final pkt = encodeBenchUdpPacket(
                sessionHash: sHash,
                streamId: seq % streams,
                seq: seq,
                sendTsUs: sw.elapsedMicroseconds,
                totalBytes: pktBytes,
              );
              final n = udpSock!.send(pkt, peerAddr, udpPort);
              if (n <= 0) break;
              localUpBytes += n;
              burst++;
            }
          });
        }
      }

      sw
        ..reset()
        ..start();
      final intervals = <BenchInterval>[];
      var prevUp = 0;
      var prevDown = 0;
      var prevMs = 0;
      var secIdx = 0;

      while (!token.isCancelled &&
          (continuous || sw.elapsedMilliseconds < durSec * 1000)) {
        final stepMs = continuous
            ? 1000
            : math.min(1000, math.max(50, durSec * 1000 - sw.elapsedMilliseconds));
        await Future.delayed(Duration(milliseconds: stepMs));
        if (token.isCancelled) break;
        final curMs = math.max(1, sw.elapsedMilliseconds);
        final dt = math.max(1, curMs - prevMs);
        final curUp = config.proto == BenchProto.udp &&
                config.direction == BenchDirection.up
            ? ((latestServerStats?['upBytes'] as num?)?.toInt() ?? localUpBytes)
            : localUpBytes;
        final curDown = localDownBytes;
        final dUp = math.max(0, curUp - prevUp);
        final dDown = math.max(0, curDown - prevDown);
        prevUp = curUp;
        prevDown = curDown;
        prevMs = curMs;
        secIdx++;

        final upRx = (latestServerStats?['udpRx'] as num?)?.toInt() ?? 0;
        final upLost = (latestServerStats?['udpLost'] as num?)?.toInt() ?? 0;
        final upOoo = (latestServerStats?['udpOoo'] as num?)?.toInt() ?? 0;
        final upDup = (latestServerStats?['udpDup'] as num?)?.toInt() ?? 0;
        final upJitter = (latestServerStats?['jitterMs'] as num?)?.toDouble();

        final totalRx = config.direction == BenchDirection.down
            ? clientUdpRx.received
            : upRx + clientUdpRx.received;
        final totalLost = config.direction == BenchDirection.down
            ? clientUdpRx.lost
            : upLost + clientUdpRx.lost;
        final totalOoo = config.direction == BenchDirection.down
            ? clientUdpRx.outOfOrder
            : upOoo + clientUdpRx.outOfOrder;
        final totalDup = config.direction == BenchDirection.down
            ? clientUdpRx.duplicates
            : upDup + clientUdpRx.duplicates;
        final jitter = config.proto == BenchProto.udp
            ? (config.direction == BenchDirection.down
                ? clientUdpRx.jitterMs
                : (upJitter ?? clientUdpRx.jitterMs))
            : null;

        intervals.add(BenchInterval(
          second: secIdx,
          upMbps: (dUp * 8.0) / (dt * 1000.0),
          downMbps: (dDown * 8.0) / (dt * 1000.0),
          upBytes: dUp,
          downBytes: dDown,
          udpReceived: totalRx,
          udpLost: totalLost,
          udpOutOfOrder: totalOoo,
          udpDuplicates: totalDup,
          jitterMs: jitter,
        ));
        yield BenchSnapshot(
          phase: 'running',
          progress: continuous ? 0.5 : (curMs / (durSec * 1000)).clamp(0.0, 1.0),
          intervals: List.unmodifiable(intervals),
        );
      }

      udpTimer?.cancel();
      for (final s in List<Socket>.from(dataSockets)) {
        try {
          s.destroy();
        } catch (_) {}
      }
      dataSockets.clear();
      try {
        ctrl?.add(utf8.encode('${jsonEncode({'op': 'finish'})}\n'));
        await ctrl?.flush();
      } catch (_) {}
      if (!token.isCancelled) {
        try {
          latestServerStats = await finalStatsCompleter.future
              .timeout(const Duration(milliseconds: 500));
        } catch (_) {}
      }
      sw.stop();
      await ctrlSub.cancel();
      cleanup();

      final elapsed = math.max(0.05, sw.elapsedMilliseconds / 1000.0);
      final finalUpBytes = config.proto == BenchProto.udp &&
              latestServerStats != null
          ? ((latestServerStats!['upBytes'] as num?)?.toInt() ?? localUpBytes)
          : localUpBytes;
      final finalDownBytes = localDownBytes;

      final totals = intervals.map((e) => e.totalMbps).toList()..sort();
      final p95 = totals.isEmpty
          ? 0.0
          : totals[((totals.length - 1) * 0.95).round()];
      final upRx = (latestServerStats?['udpRx'] as num?)?.toInt() ?? 0;
      final upLost = (latestServerStats?['udpLost'] as num?)?.toInt() ?? 0;
      final upOoo = (latestServerStats?['udpOoo'] as num?)?.toInt() ?? 0;
      final upDup = (latestServerStats?['udpDup'] as num?)?.toInt() ?? 0;
      final upJitter = (latestServerStats?['jitterMs'] as num?)?.toDouble();

      final summary = BenchSummary(
        avgUpMbps: (finalUpBytes * 8.0) / (elapsed * 1_000_000.0),
        avgDownMbps: (finalDownBytes * 8.0) / (elapsed * 1_000_000.0),
        minMbps: totals.isEmpty ? 0 : totals.first,
        maxMbps: totals.isEmpty ? 0 : totals.last,
        p95Mbps: p95,
        totalUpBytes: finalUpBytes,
        totalDownBytes: finalDownBytes,
        elapsedSeconds: elapsed,
        udpReceived: config.direction == BenchDirection.down
            ? clientUdpRx.received
            : upRx + clientUdpRx.received,
        udpLost: config.direction == BenchDirection.down
            ? clientUdpRx.lost
            : upLost + clientUdpRx.lost,
        udpOutOfOrder: config.direction == BenchDirection.down
            ? clientUdpRx.outOfOrder
            : upOoo + clientUdpRx.outOfOrder,
        udpDuplicates: config.direction == BenchDirection.down
            ? clientUdpRx.duplicates
            : upDup + clientUdpRx.duplicates,
        jitterMs: config.proto == BenchProto.udp
            ? (config.direction == BenchDirection.down
                ? clientUdpRx.jitterMs
                : (upJitter ?? clientUdpRx.jitterMs))
            : null,
      );

      yield BenchSnapshot(
        phase: 'done',
        progress: 1.0,
        intervals: List.unmodifiable(intervals),
        summary: summary,
        done: true,
      );
    } on TimeoutException {
      cleanup();
      yield const BenchSnapshot(
        phase: 'error',
        error: '连接或握手超时，请检查服务端是否已启动及防火墙端口',
        done: true,
      );
    } catch (e) {
      cleanup();
      yield BenchSnapshot(
        phase: 'error',
        error: '打流失败：$e',
        done: true,
      );
    }
  }

  /// Simplified RFC 2544 stepped UDP/TCP rate scan (binary search for NDR when [binarySearch] is true).
  static Stream<({List<BenchStepResult> steps, double? ndrMbps, double? currentTarget, bool done, String? error})>
      runSteppedScan({
    required BenchConfig baseConfig,
    required double startMbps,
    required double maxMbps,
    double stepMbps = 100,
    int stepSeconds = 3,
    double maxLossPct = 0.5,
    bool binarySearch = true,
    BenchCancelToken? cancelToken,
  }) async* {
    final token = cancelToken ?? BenchCancelToken();
    final results = <BenchStepResult>[];
    double? bestPass;

    Future<BenchStepResult?> probeRate(double rate) async {
      final cfg = BenchConfig(
        host: baseConfig.host,
        port: baseConfig.port,
        token: baseConfig.token,
        proto: BenchProto.udp,
        direction: baseConfig.direction == BenchDirection.bidir
            ? BenchDirection.up
            : baseConfig.direction,
        streams: baseConfig.streams,
        durationSeconds: stepSeconds.clamp(1, 15),
        targetMbps: rate,
        packetBytes: baseConfig.packetBytes,
        dscp: baseConfig.dscp,
      );
      BenchSnapshot? last;
      await for (final snap in runNetPulseClient(cfg, cancelToken: token)) {
        last = snap;
      }
      if (token.isCancelled || last == null || last.error != null || last.summary == null) {
        return null;
      }
      final s = last.summary!;
      final achieved = cfg.direction == BenchDirection.down
          ? s.avgDownMbps
          : s.avgUpMbps;
      final passed = s.lossPercent <= maxLossPct && achieved >= rate * 0.85;
      return BenchStepResult(
        targetMbps: rate,
        achievedMbps: achieved,
        lossPercent: s.lossPercent,
        jitterMs: s.jitterMs,
        passed: passed,
      );
    }

    if (binarySearch) {
      var lo = math.max(1.0, startMbps);
      var hi = math.max(lo, maxMbps);
      for (var iter = 0; iter < 6 && !token.isCancelled; iter++) {
        final mid = double.parse(((lo + hi) / 2.0).toStringAsFixed(1));
        yield (steps: List.unmodifiable(results), ndrMbps: bestPass, currentTarget: mid, done: false, error: null);
        final r = await probeRate(mid);
        if (r == null) {
          yield (steps: List.unmodifiable(results), ndrMbps: bestPass, currentTarget: null, done: true, error: token.isCancelled ? null : '探测 $mid Mbps 失败');
          return;
        }
        results.add(r);
        if (r.passed) {
          bestPass = r.targetMbps;
          lo = mid;
        } else {
          hi = mid;
        }
        if ((hi - lo) < math.max(2.0, maxMbps * 0.03)) break;
      }
    } else {
      var rate = math.max(1.0, startMbps);
      final inc = math.max(1.0, stepMbps);
      while (rate <= maxMbps && !token.isCancelled && results.length < 15) {
        yield (steps: List.unmodifiable(results), ndrMbps: bestPass, currentTarget: rate, done: false, error: null);
        final r = await probeRate(rate);
        if (r == null) {
          yield (steps: List.unmodifiable(results), ndrMbps: bestPass, currentTarget: null, done: true, error: token.isCancelled ? null : '探测 $rate Mbps 失败');
          return;
        }
        results.add(r);
        if (r.passed) bestPass = r.targetMbps;
        rate += inc;
      }
    }
    yield (steps: List.unmodifiable(results), ndrMbps: bestPass, currentTarget: null, done: true, error: null);
  }

  // ==================== ENGINE 2: iperf3 NATIVE WRAPPER ====================

  static Future<Iperf3Info> detectIperf3({String? customPath}) async {
    if (!PlatformInfo.isDesktop) {
      return const Iperf3Info(
        available: false,
        executable: 'iperf3',
        error: '移动端不支持直接调用外部 iperf3 二进制，请使用「双端打流」引擎或配套 CLI 服务端。',
      );
    }
    final candidates = <String>[
      if (customPath != null && customPath.trim().isNotEmpty) customPath.trim(),
      'iperf3',
      if (PlatformInfo.isMacOS) '/opt/homebrew/bin/iperf3',
      if (PlatformInfo.isMacOS) '/usr/local/bin/iperf3',
      if (PlatformInfo.isWindows) 'iperf3.exe',
    ];
    for (final exe in candidates) {
      try {
        final res = await Process.run(exe, const ['--version'])
            .timeout(const Duration(seconds: 3));
        final out = '${res.stdout}\n${res.stderr}'.trim();
        if (res.exitCode == 0 && out.toLowerCase().contains('iperf')) {
          final firstLine = out.split(RegExp(r'\r?\n')).first.trim();
          final m = RegExp(r'iperf\s+([0-9]+(?:\.[0-9]+)+)', caseSensitive: false)
              .firstMatch(firstLine);
          return Iperf3Info(
            available: true,
            executable: exe,
            version: m?.group(1),
            rawHeader: firstLine,
          );
        }
      } catch (_) {}
    }
    return const Iperf3Info(
      available: false,
      executable: 'iperf3',
      error: '未检测到 iperf3：macOS 可运行 brew install iperf3，Windows 可下载 iperf3.exe 并指定路径。',
    );
  }

  static List<String> buildIperf3ClientArgs(Iperf3Config cfg) {
    final host = AddressConverter.parseHostPort(cfg.host).host.trim();
    final args = <String>[
      '-c',
      host,
      '-p',
      '${cfg.port.clamp(1, 65535)}',
      '-P',
      '${cfg.streams.clamp(1, 64)}',
      '-t',
      '${cfg.durationSeconds.clamp(1, 3600)}',
      '-i',
      '1',
      '-f',
      'm',
      '--forceflush',
    ];
    if (cfg.omitSeconds > 0) {
      args.addAll(['-O', '${cfg.omitSeconds.clamp(0, 10)}']);
    }
    if (cfg.proto == BenchProto.udp) {
      args.add('-u');
      final bw = cfg.targetBandwidth.trim();
      if (bw.isNotEmpty && RegExp(r'^[0-9]+(?:\.[0-9]+)?[kKmMgG]?$').hasMatch(bw)) {
        args.addAll(['-b', bw]);
      }
    }
    if (cfg.direction == BenchDirection.down) {
      args.add('-R');
    } else if (cfg.direction == BenchDirection.bidir) {
      args.add('--bidir');
    }
    if (cfg.lengthBytes != null && cfg.lengthBytes! > 0) {
      args.addAll(['-l', '${cfg.lengthBytes!.clamp(64, 1048576)}']);
    }
    if (cfg.windowSize != null &&
        RegExp(r'^[0-9]+[kKmM]?$').hasMatch(cfg.windowSize!.trim())) {
      args.addAll(['-w', cfg.windowSize!.trim()]);
    }
    if (cfg.dscp > 0) {
      args.addAll(['-S', '${(cfg.dscp & 0x3F) << 2}']);
    }
    if (cfg.ipv6) args.add('-6');
    if (cfg.cport != null && cfg.cport! >= 1 && cfg.cport! <= 65535) {
      args.addAll(['--cport', '${cfg.cport}']);
    }
    return args;
  }

  static String buildIperf3CommandPreview(Iperf3Config cfg) {
    final exe = cfg.executable.trim().isEmpty ? 'iperf3' : cfg.executable.trim();
    return '$exe ${buildIperf3ClientArgs(cfg).join(' ')}';
  }

  /// Parses one text interval line emitted by `iperf3 -f m --forceflush`.
  ///
  /// Returns `null` for non-interval lines, headers, or `(omitted)` warmup rows.
  @visibleForTesting
  static ({
    String streamTag,
    bool isSum,
    bool isSummary,
    String? bidirRole, // 'tx' | 'rx'
    double startSec,
    double endSec,
    int transferBytes,
    double mbps,
    int? retransmits,
    String? cwndText,
    double? jitterMs,
    int? udpLost,
    int? udpTotal,
  })? parseIperf3Line(String line) {
    if (line.contains('(omitted)')) return null;
    final m = RegExp(
      r'^\[\s*(SUM|\d+)\s*\](?:\[(TX|RX)-C\])?\s+'
      r'([0-9.]+)-\s*([0-9.]+)\s+sec\s+'
      r'([0-9.]+)\s+(Bytes|KBytes|MBytes|GBytes|TBytes)\s+'
      r'([0-9.]+)\s+(bits|Kbits|Mbits|Gbits)/sec'
      r'(.*)$',
    ).firstMatch(line.trim());
    if (m == null) return null;

    final tag = m.group(1)!;
    final bidir = m.group(2)?.toLowerCase();
    final startSec = double.tryParse(m.group(3)!) ?? 0;
    final endSec = double.tryParse(m.group(4)!) ?? 0;
    final xferVal = double.tryParse(m.group(5)!) ?? 0;
    final xferMult = switch (m.group(6)!) {
      'KBytes' => 1024.0,
      'MBytes' => 1024.0 * 1024.0,
      'GBytes' => 1024.0 * 1024.0 * 1024.0,
      'TBytes' => 1024.0 * 1024.0 * 1024.0 * 1024.0,
      _ => 1.0,
    };
    final bwVal = double.tryParse(m.group(7)!) ?? 0;
    final bwMbps = switch (m.group(8)!) {
      'bits' => bwVal / 1_000_000.0,
      'Kbits' => bwVal / 1_000.0,
      'Gbits' => bwVal * 1_000.0,
      _ => bwVal,
    };
    final tail = (m.group(9) ?? '').trim();
    final isSummary =
        tail.endsWith('sender') || tail.endsWith('receiver');

    double? jitterMs;
    int? udpLost;
    int? udpTotal;
    final udpMatch = RegExp(
      r'([0-9.]+)\s+ms\s+(\d+)/(\d+)\s+\(',
    ).firstMatch(tail);
    if (udpMatch != null) {
      jitterMs = double.tryParse(udpMatch.group(1)!);
      udpLost = int.tryParse(udpMatch.group(2)!);
      udpTotal = int.tryParse(udpMatch.group(3)!);
    }

    int? retr;
    String? cwnd;
    if (udpMatch == null && tail.isNotEmpty) {
      final tcpMatch = RegExp(
        r'^(\d+)(?:\s+([0-9.]+\s+(?:Bytes|KBytes|MBytes|GBytes)))?',
      ).firstMatch(tail);
      if (tcpMatch != null) {
        retr = int.tryParse(tcpMatch.group(1)!);
        cwnd = tcpMatch.group(2);
      }
    }

    return (
      streamTag: tag,
      isSum: tag == 'SUM',
      isSummary: isSummary,
      bidirRole: bidir,
      startSec: startSec,
      endSec: endSec,
      transferBytes: (xferVal * xferMult).round(),
      mbps: bwMbps,
      retransmits: retr,
      cwndText: cwnd,
      jitterMs: jitterMs,
      udpLost: udpLost,
      udpTotal: udpTotal,
    );
  }

  static Stream<({BenchSnapshot snapshot, List<String> rawLogs})> runIperf3Client(
    Iperf3Config cfg, {
    BenchCancelToken? cancelToken,
  }) async* {
    final host = AddressConverter.parseHostPort(cfg.host).host.trim();
    if (!AddressConverter.isSafeHostArg(host)) {
      yield (
        snapshot: const BenchSnapshot(
            phase: 'error', error: '请输入有效的 iperf3 服务端 IP 或域名', done: true),
        rawLogs: const [],
      );
      return;
    }
    final token = cancelToken ?? BenchCancelToken();
    final exe = cfg.executable.trim().isEmpty ? 'iperf3' : cfg.executable.trim();
    final args = buildIperf3ClientArgs(cfg);
    final logs = <String>[];
    final bySec = <int, BenchInterval>{};
    final multiStream = cfg.streams > 1;
    Process? proc;
    token.addListener(() {
      try {
        proc?.kill();
      } catch (_) {}
    });

    yield (
      snapshot: BenchSnapshot(phase: 'connecting', message: '正在启动 $exe ...'),
      rawLogs: const [],
    );

    try {
      proc = await Process.start(exe, args);
      if (token.isCancelled) {
        proc.kill();
        return;
      }
      final errLines = <String>[];
      unawaited(const Utf8Decoder(allowMalformed: true)
          .bind(proc.stderr)
          .transform(const LineSplitter())
          .forEach((l) {
        errLines.add(l);
        if (logs.length < 400) logs.add('[ERR] $l');
      }));

      double? sumUp;
      double? sumDown;
      int sumUpBytes = 0;
      int sumDownBytes = 0;
      int? sumRetr;
      double? sumJitter;
      int sumLost = 0;
      int sumRx = 0;

      final lines = const Utf8Decoder(allowMalformed: true)
          .bind(proc.stdout)
          .transform(const LineSplitter());
      await for (final line in lines) {
        if (token.isCancelled) break;
        if (logs.length < 400) logs.add(line);
        final p = parseIperf3Line(line);
        if (p == null) continue;
        if (multiStream && !p.isSum) continue;

        final isDown = cfg.direction == BenchDirection.down || p.bidirRole == 'rx';
        if (p.isSummary) {
          if (isDown && line.trim().endsWith('receiver')) {
            sumDown = p.mbps;
            sumDownBytes = p.transferBytes;
          } else if (!isDown && line.trim().endsWith('sender')) {
            sumUp = p.mbps;
            sumUpBytes = p.transferBytes;
            sumRetr = p.retransmits;
          }
          if (p.jitterMs != null) sumJitter = p.jitterMs;
          if (p.udpLost != null && p.udpTotal != null) {
            sumLost = p.udpLost!;
            sumRx = math.max(0, p.udpTotal! - p.udpLost!);
          }
          continue;
        }

        final sec = math.max(1, p.endSec.round());
        final prev = bySec[sec] ?? BenchInterval(second: sec);
        bySec[sec] = BenchInterval(
          second: sec,
          upMbps: isDown ? prev.upMbps : p.mbps,
          downMbps: isDown ? p.mbps : prev.downMbps,
          upBytes: isDown ? prev.upBytes : p.transferBytes,
          downBytes: isDown ? p.transferBytes : prev.downBytes,
          retransmits: p.retransmits ?? prev.retransmits,
          cwndText: p.cwndText ?? prev.cwndText,
          jitterMs: p.jitterMs ?? prev.jitterMs,
          udpLost: p.udpLost ?? prev.udpLost,
          udpReceived: p.udpTotal != null
              ? math.max(0, p.udpTotal! - (p.udpLost ?? 0))
              : prev.udpReceived,
        );
        final sorted = bySec.values.toList()
          ..sort((a, b) => a.second.compareTo(b.second));
        yield (
          snapshot: BenchSnapshot(
            phase: 'running',
            progress: (sec / cfg.durationSeconds.clamp(1, 3600)).clamp(0.0, 1.0),
            intervals: sorted,
          ),
          rawLogs: List.unmodifiable(logs),
        );
      }

      final code = await proc.exitCode.timeout(const Duration(seconds: 3));
      final sorted = bySec.values.toList()
        ..sort((a, b) => a.second.compareTo(b.second));
      if (token.isCancelled) {
        yield (
          snapshot: BenchSnapshot(phase: 'done', progress: 1, intervals: sorted, done: true),
          rawLogs: List.unmodifiable(logs),
        );
        return;
      }
      if (code != 0 && sorted.isEmpty) {
        final msg = errLines.isNotEmpty
            ? errLines.join(' ')
            : (logs.isNotEmpty ? logs.last : 'iperf3 退出码 $code');
        yield (
          snapshot: BenchSnapshot(phase: 'error', error: msg, done: true),
          rawLogs: List.unmodifiable(logs),
        );
        return;
      }
      final totals = sorted.map((e) => e.totalMbps).toList()..sort();
      final p95 = totals.isEmpty
          ? 0.0
          : totals[((totals.length - 1) * 0.95).round()];
      final avgUp = sumUp ??
          (sorted.isEmpty
              ? 0.0
              : sorted.fold<double>(0, (s, e) => s + e.upMbps) / sorted.length);
      final avgDown = sumDown ??
          (sorted.isEmpty
              ? 0.0
              : sorted.fold<double>(0, (s, e) => s + e.downMbps) / sorted.length);
      yield (
        snapshot: BenchSnapshot(
          phase: 'done',
          progress: 1.0,
          intervals: sorted,
          summary: BenchSummary(
            avgUpMbps: avgUp,
            avgDownMbps: avgDown,
            minMbps: totals.isEmpty ? 0 : totals.first,
            maxMbps: totals.isEmpty ? 0 : totals.last,
            p95Mbps: p95,
            totalUpBytes: sumUpBytes > 0
                ? sumUpBytes
                : sorted.fold<int>(0, (s, e) => s + e.upBytes),
            totalDownBytes: sumDownBytes > 0
                ? sumDownBytes
                : sorted.fold<int>(0, (s, e) => s + e.downBytes),
            elapsedSeconds: sorted.isEmpty
                ? cfg.durationSeconds.toDouble()
                : sorted.last.second.toDouble(),
            retransmits: sumRetr,
            jitterMs: sumJitter,
            udpLost: sumLost,
            udpReceived: sumRx,
          ),
          done: true,
        ),
        rawLogs: List.unmodifiable(logs),
      );
    } catch (e) {
      yield (
        snapshot: BenchSnapshot(phase: 'error', error: '启动 iperf3 失败：$e', done: true),
        rawLogs: List.unmodifiable(logs),
      );
    }
  }

  static Future<Process> startIperf3Server({
    String executable = 'iperf3',
    int port = 5201,
    bool oneOff = false,
  }) {
    final args = <String>['-s', '-p', '${port.clamp(1, 65535)}', '-f', 'm', '--forceflush'];
    if (oneOff) args.add('-1');
    return Process.start(executable.trim().isEmpty ? 'iperf3' : executable.trim(), args);
  }

  // ==================== EXPORT HELPERS ====================

  static String exportCsv(List<BenchInterval> intervals) {
    final buf = StringBuffer('sec,up_mbps,down_mbps,total_mbps,up_bytes,down_bytes,loss_pct,jitter_ms,retransmits\n');
    for (final e in intervals) {
      buf.writeln(
        '${e.second},${e.upMbps.toStringAsFixed(2)},${e.downMbps.toStringAsFixed(2)},'
        '${e.totalMbps.toStringAsFixed(2)},${e.upBytes},${e.downBytes},'
        '${e.lossPercent.toStringAsFixed(2)},${e.jitterMs?.toStringAsFixed(2) ?? ""},'
        '${e.retransmits ?? ""}',
      );
    }
    return buf.toString();
  }

  static String exportMarkdownReport({
    required String engine,
    required String target,
    required String proto,
    required String direction,
    required int streams,
    required BenchSummary summary,
    required List<BenchInterval> intervals,
  }) {
    final buf = StringBuffer()
      ..writeln('# NetPulse 打流测试报告')
      ..writeln()
      ..writeln('- **时间**：${formatDateTime(DateTime.now())}')
      ..writeln('- **引擎**：$engine')
      ..writeln('- **目标**：`$target`')
      ..writeln('- **参数**：$proto · $direction · $streams 并发流 · ${summary.elapsedSeconds.toStringAsFixed(1)} s')
      ..writeln('- **平均上行 / 下行**：${summary.avgUpMbps.toStringAsFixed(2)} / ${summary.avgDownMbps.toStringAsFixed(2)} Mbps')
      ..writeln('- **最小 / 最大 / P95**：${summary.minMbps.toStringAsFixed(2)} / ${summary.maxMbps.toStringAsFixed(2)} / ${summary.p95Mbps.toStringAsFixed(2)} Mbps')
      ..writeln('- **总传输量**：${formatBytes(summary.totalBytes)}');
    if (proto == 'UDP') {
      buf.writeln('- **UDP 统计**：丢包 ${summary.udpLost}（${summary.lossPercent.toStringAsFixed(2)}%）、乱序 ${summary.udpOutOfOrder}、抖动 ${summary.jitterMs?.toStringAsFixed(2) ?? "—"} ms');
    } else if (summary.retransmits != null) {
      buf.writeln('- **TCP 重传**：${summary.retransmits}');
    }
    buf
      ..writeln()
      ..writeln('| 秒 | 上行 (Mbps) | 下行 (Mbps) | 丢包 (%) | 抖动 (ms) | 重传 |')
      ..writeln('| ---: | ---: | ---: | ---: | ---: | ---: |');
    for (final e in intervals) {
      buf.writeln(
        '| ${e.second} | ${e.upMbps.toStringAsFixed(1)} | ${e.downMbps.toStringAsFixed(1)} | '
        '${proto == "UDP" ? e.lossPercent.toStringAsFixed(2) : "—"} | '
        '${e.jitterMs?.toStringAsFixed(2) ?? "—"} | ${e.retransmits?.toString() ?? "—"} |',
      );
    }
    return buf.toString();
  }
}

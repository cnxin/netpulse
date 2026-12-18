import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../models/ops_models.dart';
import '../utils/address_converter.dart';
import '../utils/platform_info.dart';

/// RFC 5357 Appendix I (TWAMP-Light) unauthenticated UDP test packet codec.
class TwampCodec {
  static const int ntpEpochOffsetSec = 2208988800; // 1900-01-01 -> 1970-01-01
  static const int senderPacketBytes = 48;
  static const int reflectorMinBytes = 41;
  static const int defaultErrEstimate = 0x3FFF; // unsynchronized, low precision

  static ({int sec, int frac}) dateTimeToNtp(DateTime dt) {
    final us = dt.toUtc().microsecondsSinceEpoch;
    final unixSec = us ~/ 1000000;
    final remUs = us % 1000000;
    final ntpSec = (unixSec + ntpEpochOffsetSec) & 0xFFFFFFFF;
    final frac = ((remUs * 4294967296) ~/ 1000000) & 0xFFFFFFFF;
    return (sec: ntpSec, frac: frac);
  }

  static double ntpToEpochMs(int sec, int frac) {
    final unixSec = sec - ntpEpochOffsetSec;
    return unixSec * 1000.0 + (frac / 4294967296.0) * 1000.0;
  }

  /// Unauthenticated sender packet (14-byte header + zero padding to [totalBytes]).
  static Uint8List encodeSenderPacket({
    required int seq,
    required DateTime sendTime,
    int errEstimate = defaultErrEstimate,
    int totalBytes = senderPacketBytes,
  }) {
    final size = math.max(14, totalBytes);
    final buf = Uint8List(size);
    final bd = ByteData.sublistView(buf);
    final ts = dateTimeToNtp(sendTime);
    bd.setUint32(0, seq & 0xFFFFFFFF);
    bd.setUint32(4, ts.sec);
    bd.setUint32(8, ts.frac);
    bd.setUint16(12, errEstimate & 0xFFFF);
    return buf;
  }

  static ({int seq, int txSec, int txFrac, int errEstimate})? decodeSenderPacket(Uint8List data) {
    if (data.length < 14) return null;
    final bd = ByteData.sublistView(data);
    return (
      seq: bd.getUint32(0),
      txSec: bd.getUint32(4),
      txFrac: bd.getUint32(8),
      errEstimate: bd.getUint16(12),
    );
  }

  /// Unauthenticated reflector packet (41-byte RFC 5357 header + optional padding).
  static Uint8List encodeReflectedPacket({
    required int reflectorSeq,
    required DateTime rxTime,
    required DateTime txTime,
    required int senderSeq,
    required int senderTxSec,
    required int senderTxFrac,
    required int senderErrEstimate,
    int senderTtl = 64,
    int totalBytes = senderPacketBytes,
  }) {
    final size = math.max(reflectorMinBytes, totalBytes);
    final buf = Uint8List(size);
    final bd = ByteData.sublistView(buf);
    final rx = dateTimeToNtp(rxTime);
    final tx = dateTimeToNtp(txTime);
    bd.setUint32(0, reflectorSeq & 0xFFFFFFFF);
    bd.setUint32(4, tx.sec);
    bd.setUint32(8, tx.frac);
    bd.setUint16(12, defaultErrEstimate);
    bd.setUint16(14, 0); // MBZ
    bd.setUint32(16, rx.sec);
    bd.setUint32(20, rx.frac);
    bd.setUint32(24, senderSeq & 0xFFFFFFFF);
    bd.setUint32(28, senderTxSec);
    bd.setUint32(32, senderTxFrac);
    bd.setUint16(36, senderErrEstimate & 0xFFFF);
    bd.setUint16(38, 0); // MBZ
    bd.setUint8(40, senderTtl & 0xFF);
    return buf;
  }

  static ({
    int reflectorSeq,
    double reflectorTxMs,
    double reflectorRxMs,
    int senderSeq,
    double senderTxMs,
    int senderTtl,
  })? decodeReflectedPacket(Uint8List data) {
    if (data.length < reflectorMinBytes) return null;
    final bd = ByteData.sublistView(data);
    return (
      reflectorSeq: bd.getUint32(0),
      reflectorTxMs: ntpToEpochMs(bd.getUint32(4), bd.getUint32(8)),
      reflectorRxMs: ntpToEpochMs(bd.getUint32(16), bd.getUint32(20)),
      senderSeq: bd.getUint32(24),
      senderTxMs: ntpToEpochMs(bd.getUint32(28), bd.getUint32(32)),
      senderTtl: bd.getUint8(40),
    );
  }
}

/// Explicit user-started TWAMP-Light reflector (for controlled peer-to-peer tests).
class TwampReflector {
  TwampReflector._(this.socket, this.dualStack) {
    socket.listen(_onEvent);
  }

  final RawDatagramSocket socket;
  final bool dualStack;
  int reflectedCount = 0;
  bool _closed = false;

  int get port => socket.port;

  static Future<TwampReflector> start({int port = 862, bool ipv6 = true}) async {
    if (PlatformInfo.isWeb) throw UnsupportedError('Web 端不支持 TWAMP-Light 反射端');
    RawDatagramSocket sock;
    var dual = false;
    if (ipv6) {
      try {
        sock = await RawDatagramSocket.bind(InternetAddress.anyIPv6, port, reuseAddress: true);
        dual = true;
      } catch (_) {
        sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, port, reuseAddress: true);
      }
    } else {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, port, reuseAddress: true);
    }
    return TwampReflector._(sock, dual);
  }

  void _onEvent(RawSocketEvent ev) {
    if (ev != RawSocketEvent.read || _closed) return;
    while (true) {
      final dg = socket.receive();
      if (dg == null) break;
      final rxTime = DateTime.now().toUtc();
      final parsed = TwampCodec.decodeSenderPacket(dg.data);
      if (parsed == null) continue;
      final seq = reflectedCount++;
      final reply = TwampCodec.encodeReflectedPacket(
        reflectorSeq: seq,
        rxTime: rxTime,
        txTime: DateTime.now().toUtc(),
        senderSeq: parsed.seq,
        senderTxSec: parsed.txSec,
        senderTxFrac: parsed.txFrac,
        senderErrEstimate: parsed.errEstimate,
      );
      socket.send(reply, dg.address, dg.port);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    socket.close();
  }
}

/// TWAMP-Light probe client targeting an explicitly configured reflector (e.g. switch or peer NetPulse).
class TwampService {
  static Stream<({List<TwampSample> samples, TwampSummary summary, bool done, String? error})> runProbe({
    required String rawHost,
    int port = 862,
    int count = 20,
    Duration interval = const Duration(milliseconds: 250),
    Duration timeout = const Duration(seconds: 2),
    bool Function()? isCancelled,
  }) async* {
    if (PlatformInfo.isWeb) {
      yield (
        samples: const [],
        summary: const TwampSummary(sent: 0, received: 0, lossPercent: 0),
        done: true,
        error: 'Web 端不支持 UDP TWAMP-Light 探测',
      );
      return;
    }
    final host = AddressConverter.parseHostPort(rawHost).host.trim();
    if (!AddressConverter.isSafeHostArg(host)) {
      yield (
        samples: const [],
        summary: const TwampSummary(sent: 0, received: 0, lossPercent: 0),
        done: true,
        error: '请输入有效的反射端 IP 或域名',
      );
      return;
    }

    InternetAddress addr;
    try {
      final lit = InternetAddress.tryParse(host);
      if (lit != null) {
        addr = lit;
      } else {
        final list = await InternetAddress.lookup(host);
        if (list.isEmpty) throw const SocketException('域名解析为空');
        addr = list.first;
      }
    } catch (e) {
      yield (
        samples: const [],
        summary: const TwampSummary(sent: 0, received: 0, lossPercent: 0),
        done: true,
        error: '解析目标失败：$e',
      );
      return;
    }

    final bindAddr = addr.type == InternetAddressType.IPv6
        ? InternetAddress.anyIPv6
        : InternetAddress.anyIPv4;
    final sock = await RawDatagramSocket.bind(bindAddr, 0);
    final pending = <int, Completer<(Uint8List, DateTime)>>{};
    final sub = sock.listen((ev) {
      if (ev != RawSocketEvent.read) return;
      while (true) {
        final dg = sock.receive();
        if (dg == null) break;
        final rxAt = DateTime.now().toUtc();
        final dec = TwampCodec.decodeReflectedPacket(dg.data);
        if (dec == null) continue;
        final c = pending.remove(dec.senderSeq);
        if (c != null && !c.isCompleted) {
          c.complete((dg.data, rxAt));
        }
      }
    });

    final samples = <TwampSample>[];
    final rtts = <double>[];
    final procs = <double>[];
    double? lastRtt;
    var jitter = 0.0;

    TwampSummary buildSummary() {
      final sent = samples.length;
      final rx = rtts.length;
      final loss = sent == 0 ? 0.0 : ((sent - rx) / sent) * 100.0;
      return TwampSummary(
        sent: sent,
        received: rx,
        lossPercent: loss,
        minRttMs: rx == 0 ? null : rtts.reduce(math.min),
        avgRttMs: rx == 0 ? null : rtts.reduce((a, b) => a + b) / rx,
        maxRttMs: rx == 0 ? null : rtts.reduce(math.max),
        jitterMs: rx < 2 ? 0.0 : jitter,
        avgReflectorProcMs: procs.isEmpty ? null : procs.reduce((a, b) => a + b) / procs.length,
      );
    }

    try {
      for (var seq = 1; seq <= count; seq++) {
        if (isCancelled != null && isCancelled()) break;
        final t1 = DateTime.now().toUtc();
        final pkt = TwampCodec.encodeSenderPacket(seq: seq, sendTime: t1);
        final comp = Completer<(Uint8List, DateTime)>();
        pending[seq] = comp;
        sock.send(pkt, addr, port.clamp(1, 65535));

        try {
          final (raw, t4) = await comp.future.timeout(timeout);
          final dec = TwampCodec.decodeReflectedPacket(raw)!;
          final t1Ms = t1.microsecondsSinceEpoch / 1000.0;
          final t4Ms = t4.microsecondsSinceEpoch / 1000.0;
          final procMs = math.max(0.0, dec.reflectorTxMs - dec.reflectorRxMs);
          final rttMs = math.max(0.0, (t4Ms - t1Ms) - procMs);
          final fwd = dec.reflectorRxMs - t1Ms;
          final rev = t4Ms - dec.reflectorTxMs;
          rtts.add(rttMs);
          procs.add(procMs);
          if (lastRtt != null) {
            jitter += ((rttMs - lastRtt).abs() - jitter) / 16.0;
          }
          lastRtt = rttMs;
          samples.add(TwampSample(
            seq: seq,
            ok: true,
            rttMs: rttMs,
            reflectorProcMs: procMs,
            forwardEstMs: fwd,
            reverseEstMs: rev,
            senderTtl: dec.senderTtl,
          ));
        } on TimeoutException {
          pending.remove(seq);
          samples.add(TwampSample(seq: seq, ok: false, message: '超时'));
        }

        yield (samples: List<TwampSample>.from(samples), summary: buildSummary(), done: false, error: null);
        if (seq < count && !(isCancelled != null && isCancelled())) {
          await Future<void>.delayed(interval);
        }
      }
    } finally {
      pending.clear();
      await sub.cancel();
      sock.close();
    }

    yield (samples: List<TwampSample>.from(samples), summary: buildSummary(), done: true, error: null);
  }
}

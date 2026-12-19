import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show immutable;

/// Pure-Dart Xmodem (Checksum / CRC-16 / 1K) and Ymodem-Batch sender (v2.7.0).
///
/// Designed for BootROM / serial rescue scenarios without network access.
/// Operates directly on a raw byte sink + broadcast byte stream (e.g. [TerminalTransport]).

enum XmodemMode {
  xmodemAuto('Xmodem (自动 CRC / 校验和)', 128, false),
  xmodemCrc('Xmodem-CRC16 (128B)', 128, false),
  xmodemChecksum('Xmodem-Checksum (128B)', 128, false),
  xmodem1k('Xmodem-1K (1024B)', 1024, false),
  ymodem('Ymodem (含文件名/大小, 1024B)', 1024, true);

  const XmodemMode(this.label, this.maxBlockSize, this.isYmodem);
  final String label;
  final int maxBlockSize;
  final bool isYmodem;
}

@immutable
class XmodemProgress {
  const XmodemProgress({
    required this.stage,
    required this.bytesSent,
    required this.totalBytes,
    required this.blockNumber,
    required this.totalBlocks,
    required this.retries,
  });

  final String stage;
  final int bytesSent;
  final int totalBytes;
  final int blockNumber;
  final int totalBlocks;
  final int retries;

  double get fraction => totalBytes <= 0 ? 0.0 : (bytesSent / totalBytes).clamp(0.0, 1.0);
}

@immutable
class XmodemResult {
  const XmodemResult({
    required this.success,
    required this.bytesSent,
    required this.totalBlocks,
    required this.retries,
    required this.usedCrc,
    this.cancelled = false,
    this.error,
  });

  final bool success;
  final int bytesSent;
  final int totalBlocks;
  final int retries;
  final bool usedCrc;
  final bool cancelled;
  final String? error;
}

class _XmodemAbort implements Exception {
  _XmodemAbort(this.message, {this.cancelled = false});
  final String message;
  final bool cancelled;
}

class _ByteQueue {
  _ByteQueue(Stream<Uint8List> stream) {
    _sub = stream.listen(
      (chunk) {
        if (_closed || chunk.isEmpty) return;
        for (final b in chunk) {
          if (_waiter != null && !_waiter!.isCompleted) {
            final w = _waiter!;
            _waiter = null;
            w.complete(b);
          } else {
            _buf.addLast(b);
          }
        }
      },
      onError: (Object err) {
        if (_waiter != null && !_waiter!.isCompleted) {
          final w = _waiter!;
          _waiter = null;
          w.completeError(err);
        }
      },
      onDone: () {
        _closed = true;
        if (_waiter != null && !_waiter!.isCompleted) {
          final w = _waiter!;
          _waiter = null;
          w.complete(null);
        }
      },
    );
  }

  final Queue<int> _buf = Queue<int>();
  StreamSubscription<Uint8List>? _sub;
  Completer<int?>? _waiter;
  bool _closed = false;

  void drain() => _buf.clear();

  /// Returns the next byte, `null` on EOF, or `-1` on timeout.
  Future<int?> readByte(Duration timeout) async {
    if (_buf.isNotEmpty) return _buf.removeFirst();
    if (_closed) return null;
    final c = Completer<int?>();
    _waiter = c;
    try {
      return await c.future.timeout(timeout);
    } on TimeoutException {
      if (identical(_waiter, c)) _waiter = null;
      return -1;
    }
  }

  Future<void> close() async {
    _closed = true;
    final w = _waiter;
    _waiter = null;
    if (w != null && !w.isCompleted) w.complete(null);
    await _sub?.cancel();
    _sub = null;
    _buf.clear();
  }
}

class XmodemService {
  static const int soh = 0x01; // 128-byte packet
  static const int stx = 0x02; // 1024-byte packet
  static const int eot = 0x04;
  static const int ack = 0x06;
  static const int nak = 0x15;
  static const int can = 0x18;
  static const int crcC = 0x43; // 'C'
  static const int sub = 0x1A; // Xmodem padding byte

  /// CRC-16/XMODEM (polynomial 0x1021, initial value 0x0000, no reflection, no final XOR).
  static int crc16Xmodem(List<int> data) {
    var crc = 0x0000;
    for (final b in data) {
      crc ^= (b & 0xFF) << 8;
      for (var i = 0; i < 8; i++) {
        if ((crc & 0x8000) != 0) {
          crc = ((crc << 1) ^ 0x1021) & 0xFFFF;
        } else {
          crc = (crc << 1) & 0xFFFF;
        }
      }
    }
    return crc;
  }

  static int checksum8(List<int> data) {
    var sum = 0;
    for (final b in data) {
      sum = (sum + (b & 0xFF)) & 0xFF;
    }
    return sum;
  }

  /// Builds a framed Xmodem/Ymodem block packet.
  static Uint8List buildPacket({
    required int blockNum,
    required List<int> payload,
    required int blockSize,
    required bool useCrc,
    int padByte = sub,
  }) {
    final header = blockSize == 1024 ? stx : soh;
    final seq = blockNum & 0xFF;
    final checkLen = useCrc ? 2 : 1;
    final packet = Uint8List(3 + blockSize + checkLen);
    packet[0] = header;
    packet[1] = seq;
    packet[2] = 0xFF - seq;
    final copyLen = math.min(payload.length, blockSize);
    for (var i = 0; i < copyLen; i++) {
      packet[3 + i] = payload[i] & 0xFF;
    }
    for (var i = copyLen; i < blockSize; i++) {
      packet[3 + i] = padByte & 0xFF;
    }
    final dataView = Uint8List.sublistView(packet, 3, 3 + blockSize);
    if (useCrc) {
      final crc = crc16Xmodem(dataView);
      packet[3 + blockSize] = (crc >> 8) & 0xFF;
      packet[3 + blockSize + 1] = crc & 0xFF;
    } else {
      packet[3 + blockSize] = checksum8(dataView);
    }
    return packet;
  }

  /// Sanitizes a filename to an ASCII basename for Ymodem block 0 headers.
  static String sanitizeFilename(String raw) {
    final base = raw.split(RegExp(r'[/\\]')).last.trim();
    final safe = base.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (safe.isEmpty) return 'firmware.bin';
    return safe.length > 96 ? safe.substring(0, 96) : safe;
  }

  /// Rough transfer duration estimate in seconds at 8N1 (10 wire bits/byte, ~85% efficiency).
  static int estimateSeconds(int bytes, int baudRate) {
    if (bytes <= 0 || baudRate <= 0) return 0;
    final bytesPerSec = (baudRate / 10.0) * 0.85;
    return math.max(1, (bytes / bytesPerSec).ceil());
  }

  static Future<XmodemResult> send({
    required Uint8List bytes,
    required String fileName,
    required XmodemMode mode,
    required void Function(Uint8List data) write,
    required Stream<Uint8List> input,
    required bool Function() isCancelled,
    void Function(XmodemProgress progress)? onProgress,
    Duration handshakeTimeout = const Duration(seconds: 60),
    Duration blockTimeout = const Duration(seconds: 10),
    int maxRetries = 10,
  }) async {
    if (bytes.isEmpty) {
      return const XmodemResult(
        success: false,
        bytesSent: 0,
        totalBlocks: 0,
        retries: 0,
        usedCrc: false,
        error: '待发送文件为空。',
      );
    }

    final totalBlocks = (bytes.length + mode.maxBlockSize - 1) ~/ mode.maxBlockSize;
    final queue = _ByteQueue(input);
    var bytesSent = 0;
    var retries = 0;
    var usedCrc = mode != XmodemMode.xmodemChecksum;
    var sentBlocks = 0;

    void emit(String stage, {int? block}) {
      onProgress?.call(XmodemProgress(
        stage: stage,
        bytesSent: bytesSent,
        totalBytes: bytes.length,
        blockNumber: block ?? sentBlocks,
        totalBlocks: totalBlocks,
        retries: retries,
      ));
    }

    void sendCancel() {
      try {
        write(Uint8List.fromList(const [can, can, can, can, can]));
      } catch (_) {}
    }

    var consecutiveCan = 0;
    Future<int> nextByteUntil(DateTime deadline) async {
      while (true) {
        if (isCancelled()) {
          sendCancel();
          throw _XmodemAbort('已手动中止传输', cancelled: true);
        }
        final rem = deadline.difference(DateTime.now());
        if (rem <= Duration.zero) return -1;
        final slice = rem < const Duration(milliseconds: 250) ? rem : const Duration(milliseconds: 250);
        final b = await queue.readByte(slice);
        if (b == null) {
          throw _XmodemAbort('串口连接已断开');
        }
        if (b == -1) continue;
        if (b == can) {
          consecutiveCan++;
          if (consecutiveCan >= 2) {
            throw _XmodemAbort('对端设备取消了传输 (CAN)', cancelled: true);
          }
          continue;
        }
        consecutiveCan = 0;
        return b;
      }
    }

    Future<void> sendPacketWithRetry(Uint8List packet, String label) async {
      for (var attempt = 0; attempt <= maxRetries; attempt++) {
        if (isCancelled()) {
          sendCancel();
          throw _XmodemAbort('已手动中止传输', cancelled: true);
        }
        queue.drain();
        write(packet);
        final deadline = DateTime.now().add(blockTimeout);
        while (true) {
          final b = await nextByteUntil(deadline);
          if (b == ack) return;
          if (b == nak || b == -1) {
            if (attempt >= maxRetries) {
              sendCancel();
              throw _XmodemAbort('$label 重试超过 $maxRetries 次（${b == -1 ? "响应超时" : "收到 NAK"}）');
            }
            retries++;
            emit('$label 重试中（第 $retries 次）…');
            break;
          }
          // Ignore stray bytes while waiting for ACK/NAK before deadline.
        }
      }
    }

    try {
      // 1. Wait for receiver handshake ('C' or NAK)
      emit(mode.isYmodem ? "等待对端发起 Ymodem 握手 ('C')…" : "等待对端发起握手 ('C' / NAK)…");
      final hsDeadline = DateTime.now().add(handshakeTimeout);
      var handshaked = false;
      while (!handshaked) {
        final b = await nextByteUntil(hsDeadline);
        if (b == -1) {
          throw _XmodemAbort('等待对端握手超时（${handshakeTimeout.inSeconds}s），请确认设备已进入 Xmodem/Ymodem 接收状态');
        }
        if (b == crcC && mode != XmodemMode.xmodemChecksum) {
          usedCrc = true;
          handshaked = true;
        } else if (b == nak && (mode == XmodemMode.xmodemAuto || mode == XmodemMode.xmodemChecksum)) {
          usedCrc = false;
          handshaked = true;
        }
      }

      // 2. Ymodem block 0 header (filename\0size\0, zero-padded)
      if (mode.isYmodem) {
        emit('发送 Ymodem 文件头（Block 0）…', block: 0);
        final safeName = sanitizeFilename(fileName);
        final headerPayload = <int>[
          ...ascii.encode(safeName),
          0x00,
          ...ascii.encode('${bytes.length}'),
          0x00,
        ];
        final pkt0 = buildPacket(
          blockNum: 0,
          payload: headerPayload,
          blockSize: 128,
          useCrc: true,
          padByte: 0x00,
        );
        await sendPacketWithRetry(pkt0, 'Ymodem 文件头');

        // Wait for receiver's second 'C' starting the data stream.
        emit("等待对端请求数据块 ('C')…", block: 0);
        final cDeadline = DateTime.now().add(blockTimeout);
        while (true) {
          final b = await nextByteUntil(cDeadline);
          if (b == crcC) break;
          if (b == -1) {
            throw _XmodemAbort('对端确认文件头后未发送数据请求 (C)');
          }
        }
      }

      // 3. Data blocks
      var offset = 0;
      var blockNum = 1;
      while (offset < bytes.length) {
        final remaining = bytes.length - offset;
        final blockSize = (mode.isYmodem && remaining <= 128)
            ? 128
            : (mode.maxBlockSize == 1024 ? 1024 : 128);
        final chunkLen = math.min(remaining, blockSize);
        final chunk = Uint8List.sublistView(bytes, offset, offset + chunkLen);
        final pkt = buildPacket(
          blockNum: blockNum,
          payload: chunk,
          blockSize: blockSize,
          useCrc: usedCrc,
          padByte: sub,
        );
        sentBlocks++;
        emit('正在发送第 $sentBlocks / $totalBlocks 块（${usedCrc ? "CRC-16" : "校验和"}）');
        await sendPacketWithRetry(pkt, '第 $sentBlocks 块');
        offset += chunkLen;
        bytesSent = offset;
        blockNum = (blockNum + 1) & 0xFF;
      }

      // 4. EOT handshake (Ymodem typically NAKs the 1st EOT and ACKs the 2nd)
      emit('发送结束标志 (EOT)…');
      var eotAcked = false;
      for (var attempt = 0; attempt <= maxRetries; attempt++) {
        if (isCancelled()) {
          sendCancel();
          throw _XmodemAbort('已手动中止传输', cancelled: true);
        }
        queue.drain();
        write(Uint8List.fromList(const [eot]));
        final deadline = DateTime.now().add(blockTimeout);
        while (true) {
          final b = await nextByteUntil(deadline);
          if (b == ack) {
            eotAcked = true;
            break;
          }
          if (b == nak || b == -1) break;
        }
        if (eotAcked) break;
      }
      if (!eotAcked) {
        sendCancel();
        throw _XmodemAbort('对端未确认结束标志 (EOT)');
      }

      // 5. Ymodem empty block 0 batch terminator
      if (mode.isYmodem) {
        emit('结束 Ymodem 批次…');
        final tailDeadline = DateTime.now().add(const Duration(seconds: 5));
        while (true) {
          final b = await nextByteUntil(tailDeadline);
          if (b == crcC || b == -1) break;
        }
        final emptyPkt = buildPacket(
          blockNum: 0,
          payload: const [],
          blockSize: 128,
          useCrc: true,
          padByte: 0x00,
        );
        await sendPacketWithRetry(emptyPkt, 'Ymodem 结束块');
      }

      emit('传输完成');
      return XmodemResult(
        success: true,
        bytesSent: bytesSent,
        totalBlocks: sentBlocks,
        retries: retries,
        usedCrc: usedCrc,
      );
    } on _XmodemAbort catch (e) {
      return XmodemResult(
        success: false,
        bytesSent: bytesSent,
        totalBlocks: sentBlocks,
        retries: retries,
        usedCrc: usedCrc,
        cancelled: e.cancelled,
        error: e.message,
      );
    } catch (e) {
      return XmodemResult(
        success: false,
        bytesSent: bytesSent,
        totalBlocks: sentBlocks,
        retries: retries,
        usedCrc: usedCrc,
        error: '传输异常：$e',
      );
    } finally {
      await queue.close();
    }
  }
}

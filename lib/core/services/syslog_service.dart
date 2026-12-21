import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/ops_models.dart';
import '../utils/formatters.dart';
import '../utils/platform_info.dart';
import '../utils/text_encoding.dart';

/// RFC 5424 & RFC 3164 (plus lenient Cisco/Huawei/H3C vendor) Syslog parser.
class SyslogParser {
  static final _priRe = RegExp(r'^<(\d{1,3})>(.*)$', dotAll: true);
  static final _rfc5424Re = RegExp(
    r'^1\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+(-|(?:\[[^\]]*\])+)\s*(.*)$',
    dotAll: true,
  );
  static final _rfc3164TsRe = RegExp(
    r'^(?:[*.])?(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\s+\d{1,2}\s+\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:\s+\d{4})?:\s*|'
    r'^(?:[*.])?(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\s+\d{1,2}\s+\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:\s+\d{4})?\s+',
  );
  static final _ciscoSeqRe = RegExp(r'^\d+:\s*');
  static final _tagRe = RegExp(r'^([A-Za-z0-9._/%-]+?)(?:\[([^\]]+)\])?:\s*(.*)$', dotAll: true);

  static String? _nil(String s) => s == '-' ? null : s;

  static SyslogEntry parse({
    required String raw,
    required String sourceIp,
    required int sourcePort,
    required String transport,
    int id = 0,
    DateTime? receivedAt,
  }) {
    final now = receivedAt ?? DateTime.now();
    final trimmed = raw.replaceAll(RegExp(r'[\r\n]+$'), '');
    var facility = 1; // user default
    var severity = 6; // info default
    var body = trimmed;

    final pm = _priRe.firstMatch(trimmed);
    if (pm != null) {
      final pri = int.tryParse(pm.group(1)!) ?? 14;
      facility = (pri >> 3).clamp(0, 23);
      severity = (pri & 7).clamp(0, 7);
      body = pm.group(2)!;
    }

    // 1. RFC 5424
    final m5424 = _rfc5424Re.firstMatch(body);
    if (m5424 != null) {
      final msg = m5424.group(7)!.replaceFirst('\uFEFF', '');
      return SyslogEntry(
        id: id,
        receivedAt: now,
        transport: transport,
        sourceIp: sourceIp,
        sourcePort: sourcePort,
        raw: trimmed,
        format: 'RFC5424',
        facility: facility,
        severity: severity,
        timestampText: _nil(m5424.group(1)!),
        hostname: _nil(m5424.group(2)!),
        appName: _nil(m5424.group(3)!),
        procId: _nil(m5424.group(4)!),
        msgId: _nil(m5424.group(5)!),
        structuredData: _nil(m5424.group(6)!),
        message: msg,
      );
    }

    // 2. RFC 3164 (BSD) + Cisco optional leading seq number
    var rest = body.replaceFirst(_ciscoSeqRe, '');
    final tm = _rfc3164TsRe.firstMatch(rest);
    if (tm != null) {
      final ts = tm.group(0)!.trim().replaceAll(RegExp(r':$'), '');
      rest = rest.substring(tm.end).trimLeft();
      String? host;
      String? app;
      String? pid;
      String msg = rest;

      // If rest immediately starts with Cisco `%FACILITY-SEV-MNEMONIC:` or Huawei `%%`, there is no hostname field.
      if (rest.startsWith('%')) {
        final colon = rest.indexOf(':');
        if (colon > 0 && colon < 64) {
          app = rest.substring(0, colon);
          msg = rest.substring(colon + 1).trimLeft();
        }
      } else {
        final sp = rest.indexOf(' ');
        if (sp > 0) {
          final firstTok = rest.substring(0, sp);
          final afterHost = rest.substring(sp + 1).trimLeft();
          if (firstTok.endsWith(':') && !firstTok.contains('.')) {
            // Host omitted; first token is actually tag:
            final tg = _tagRe.firstMatch(rest);
            if (tg != null) {
              app = tg.group(1);
              pid = tg.group(2);
              msg = tg.group(3)!;
            }
          } else {
            host = firstTok;
            final tg = _tagRe.firstMatch(afterHost);
            if (tg != null) {
              app = tg.group(1);
              pid = tg.group(2);
              msg = tg.group(3)!;
            } else {
              msg = afterHost;
            }
          }
        }
      }
      return SyslogEntry(
        id: id,
        receivedAt: now,
        transport: transport,
        sourceIp: sourceIp,
        sourcePort: sourcePort,
        raw: trimmed,
        format: 'RFC3164',
        facility: facility,
        severity: severity,
        timestampText: ts,
        hostname: host,
        appName: app,
        procId: pid,
        message: msg,
      );
    }

    // 3. Lenient raw fallback
    return SyslogEntry(
      id: id,
      receivedAt: now,
      transport: transport,
      sourceIp: sourceIp,
      sourcePort: sourcePort,
      raw: trimmed,
      format: 'RAW',
      facility: facility,
      severity: severity,
      message: body.trim(),
    );
  }
}

/// Lightweight local Syslog receiver supporting UDP & TCP (newline + RFC 6587 octet-counting).
class SyslogServer {
  SyslogServer._({
    required this.udpSocket,
    required this.tcpServer,
    required this.dualStack,
  }) {
    udpSocket?.listen(_onUdpEvent);
    tcpServer?.listen(_onTcpClient);
  }

  final RawDatagramSocket? udpSocket;
  final ServerSocket? tcpServer;
  final bool dualStack;

  final _entriesCtrl = StreamController<SyslogEntry>.broadcast();
  final Set<Socket> _clients = <Socket>{};
  int _nextId = 1;
  int totalReceived = 0;
  bool _closed = false;

  Stream<SyslogEntry> get onEntry => _entriesCtrl.stream;
  int? get udpPort => udpSocket?.port;
  int? get tcpPort => tcpServer?.port;
  int get activeTcpClients => _clients.length;

  static Future<SyslogServer> start({
    int port = 5140,
    bool enableUdp = true,
    bool enableTcp = true,
    bool ipv6 = true,
    bool loopbackOnly = false,
  }) async {
    if (PlatformInfo.isWeb) {
      throw UnsupportedError('Web 端不支持监听本地 Syslog 端口');
    }
    if (!enableUdp && !enableTcp) {
      throw ArgumentError('请至少启用 UDP 或 TCP 之一');
    }
    RawDatagramSocket? udp;
    ServerSocket? tcp;
    var isDual = false;

    final bindV6 = loopbackOnly ? InternetAddress.loopbackIPv6 : InternetAddress.anyIPv6;
    final bindV4 = loopbackOnly ? InternetAddress.loopbackIPv4 : InternetAddress.anyIPv4;

    try {
      if (ipv6 && !loopbackOnly) {
        try {
          if (enableTcp) {
            tcp = await ServerSocket.bind(bindV6, port, v6Only: false, shared: true);
          }
          if (enableUdp) {
            udp = await RawDatagramSocket.bind(bindV6, tcp?.port ?? port, reuseAddress: true);
          }
          isDual = true;
        } catch (_) {
          await tcp?.close();
          udp?.close();
          tcp = null;
          udp = null;
          if (enableTcp) {
            tcp = await ServerSocket.bind(bindV4, port, shared: true);
          }
          if (enableUdp) {
            udp = await RawDatagramSocket.bind(bindV4, tcp?.port ?? port, reuseAddress: true);
          }
        }
      } else {
        if (enableTcp) {
          tcp = await ServerSocket.bind(bindV4, port, shared: true);
        }
        if (enableUdp) {
          udp = await RawDatagramSocket.bind(bindV4, tcp?.port ?? port, reuseAddress: true);
        }
      }
    } catch (e) {
      await tcp?.close();
      udp?.close();
      rethrow;
    }

    return SyslogServer._(udpSocket: udp, tcpServer: tcp, dualStack: isDual);
  }

  void _emit(String raw, String ip, int port, String transport) {
    if (_closed || raw.trim().isEmpty) return;
    totalReceived++;
    final entry = SyslogParser.parse(
      raw: raw,
      sourceIp: ip,
      sourcePort: port,
      transport: transport,
      id: _nextId++,
    );
    _entriesCtrl.add(entry);
  }

  void _onUdpEvent(RawSocketEvent ev) {
    if (ev != RawSocketEvent.read || _closed) return;
    while (true) {
      final dg = udpSocket?.receive();
      if (dg == null) break;
      final text = TextEncodingUtils.decodeNetworkText(dg.data);
      _emit(text, dg.address.address, dg.port, 'UDP');
    }
  }

  static const int _maxTcpBuffer = 65536;

  void _onTcpClient(Socket sock) {
    if (_closed) {
      sock.destroy();
      return;
    }
    _clients.add(sock);
    final ip = sock.remoteAddress.address;
    final port = sock.remotePort;
    final buf = <int>[];

    void drainFrames() {
      while (buf.isNotEmpty) {
        // Check RFC 6587 octet counting: `<digits> <payload>`
        if (buf[0] >= 0x31 && buf[0] <= 0x39) {
          final spIdx = buf.indexOf(0x20);
          if (spIdx > 0 && spIdx <= 6) {
            var allDigits = true;
            for (var i = 0; i < spIdx; i++) {
              if (buf[i] < 0x30 || buf[i] > 0x39) {
                allDigits = false;
                break;
              }
            }
            if (allDigits) {
              final len = int.parse(ascii.decode(buf.sublist(0, spIdx)));
              if (len > 0 && len <= _maxTcpBuffer) {
                if (buf.length < spIdx + 1 + len) return; // wait for rest of frame
                final frame = TextEncodingUtils.decodeNetworkText(buf.sublist(spIdx + 1, spIdx + 1 + len));
                buf.removeRange(0, spIdx + 1 + len);
                _emit(frame, ip, port, 'TCP');
                continue;
              }
            }
          }
        }

        final nl = buf.indexOf(0x0A);
        if (nl < 0) return;
        final line = TextEncodingUtils.decodeNetworkText(buf.sublist(0, nl));
        buf.removeRange(0, nl + 1);
        _emit(line, ip, port, 'TCP');
      }
    }

    sock.listen(
      (chunk) {
        buf.addAll(chunk);
        drainFrames();
        if (buf.length > _maxTcpBuffer) {
          // Guard against unbounded line growth without LF.
          final flushed = TextEncodingUtils.decodeNetworkText(buf);
          buf.clear();
          _emit(flushed, ip, port, 'TCP');
        }
      },
      onDone: () {
        if (buf.isNotEmpty) {
          _emit(TextEncodingUtils.decodeNetworkText(buf), ip, port, 'TCP');
          buf.clear();
        }
        _clients.remove(sock);
      },
      onError: (_) => _clients.remove(sock),
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final c in List<Socket>.from(_clients)) {
      try {
        c.destroy();
      } catch (_) {}
    }
    _clients.clear();
    udpSocket?.close();
    await tcpServer?.close();
    await _entriesCtrl.close();
  }
}

class SyslogService {
  static String exportCsv(List<SyslogEntry> entries, {bool privacyMode = false}) {
    final buf = StringBuffer('id,received_at,transport,source,severity,facility,format,hostname,app,message\n');
    for (final e in entries) {
      buf.writeln([
        '${e.id}',
        csvEscape(formatDateTime(e.receivedAt)),
        e.transport,
        csvEscape('${maskIp(e.sourceIp, privacyMode)}:${e.sourcePort}'),
        e.severityLabel,
        e.facilityLabel,
        e.format,
        csvEscape(e.hostname ?? ''),
        csvEscape(e.appName ?? ''),
        csvEscape(e.message),
      ].join(','));
    }
    return buf.toString();
  }

  static String exportText(List<SyslogEntry> entries) {
    return entries
        .map((e) => '[${formatDateTime(e.receivedAt)}] [${e.transport} ${e.sourceIp}] '
            '[${e.facilityLabel}.${e.severityLabel}] ${e.raw}')
        .join('\n');
  }
}

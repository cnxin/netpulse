import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../models/ops_models.dart';
import '../utils/address_converter.dart';
import '../utils/formatters.dart';
import '../utils/platform_info.dart';
import '../utils/text_encoding.dart';
import 'snmp_v3_usm.dart';

/// Pure-Dart ASN.1/BER codec for SNMP v1 / v2c messages (zero external dependencies).
class SnmpCodec {
  static const int tagInteger = 0x02;
  static const int tagOctetString = 0x04;
  static const int tagNull = 0x05;
  static const int tagOid = 0x06;
  static const int tagSequence = 0x30;
  static const int tagIpAddress = 0x40;
  static const int tagCounter32 = 0x41;
  static const int tagGauge32 = 0x42;
  static const int tagTimeTicks = 0x43;
  static const int tagOpaque = 0x44;
  static const int tagCounter64 = 0x46;

  static const int tagNoSuchObject = 0x80;
  static const int tagNoSuchInstance = 0x81;
  static const int tagEndOfMibView = 0x82;

  static const int pduGetRequest = 0xA0;
  static const int pduGetNextRequest = 0xA1;
  static const int pduGetResponse = 0xA2;
  static const int pduGetBulkRequest = 0xA5;

  static Uint8List encodeLength(int len) {
    if (len < 0x80) return Uint8List.fromList([len]);
    final bytes = <int>[];
    var v = len;
    while (v > 0) {
      bytes.insert(0, v & 0xFF);
      v >>= 8;
    }
    return Uint8List.fromList([0x80 | bytes.length, ...bytes]);
  }

  static ({int length, int nextOffset}) decodeLength(Uint8List data, int offset) {
    if (offset >= data.length) throw const FormatException('ASN.1 长度越界');
    final first = data[offset++];
    if ((first & 0x80) == 0) return (length: first, nextOffset: offset);
    final count = first & 0x7F;
    if (count == 0 || count > 4 || offset + count > data.length) {
      throw const FormatException('不支持的 ASN.1 长度编码');
    }
    var len = 0;
    for (var i = 0; i < count; i++) {
      len = (len << 8) | data[offset++];
    }
    return (length: len, nextOffset: offset);
  }

  static Uint8List encodeTlv(int tag, List<int> value) {
    final lenBytes = encodeLength(value.length);
    final out = Uint8List(1 + lenBytes.length + value.length);
    out[0] = tag;
    out.setAll(1, lenBytes);
    out.setAll(1 + lenBytes.length, value);
    return out;
  }

  static ({int tag, Uint8List value, int nextOffset}) readTlv(Uint8List data, int offset) {
    if (offset >= data.length) throw const FormatException('ASN.1 TLV 截断');
    final tag = data[offset++];
    final len = decodeLength(data, offset);
    final end = len.nextOffset + len.length;
    if (end > data.length) throw const FormatException('ASN.1 TLV 内容越界');
    return (
      tag: tag,
      value: Uint8List.sublistView(data, len.nextOffset, end),
      nextOffset: end,
    );
  }

  static Uint8List encodeInteger(int value) {
    if (value == 0) return encodeTlv(tagInteger, const [0]);
    final bytes = <int>[];
    var v = value;
    if (value > 0) {
      while (v > 0) {
        bytes.insert(0, v & 0xFF);
        v >>= 8;
      }
      if ((bytes.first & 0x80) != 0) bytes.insert(0, 0);
    } else {
      while (v < -1 || (bytes.isEmpty || (bytes.first & 0x80) == 0)) {
        bytes.insert(0, v & 0xFF);
        v >>= 8;
        if (bytes.length >= 8) break;
      }
    }
    return encodeTlv(tagInteger, bytes);
  }

  static Uint8List encodeUnsigned(int tag, BigInt value) {
    if (value <= BigInt.zero) return encodeTlv(tag, const [0]);
    final bytes = <int>[];
    var v = value;
    while (v > BigInt.zero) {
      bytes.insert(0, (v & BigInt.from(0xFF)).toInt());
      v >>= 8;
    }
    if ((bytes.first & 0x80) != 0) bytes.insert(0, 0);
    return encodeTlv(tag, bytes);
  }

  static int decodeSignedInt(Uint8List bytes) {
    if (bytes.isEmpty) return 0;
    var v = (bytes[0] & 0x80) != 0 ? -1 : 0;
    for (final b in bytes) {
      v = (v << 8) | b;
    }
    return v;
  }

  static BigInt decodeUnsignedBigInt(Uint8List bytes) {
    var v = BigInt.zero;
    for (final b in bytes) {
      v = (v << 8) | BigInt.from(b);
    }
    return v;
  }

  static List<int> parseOidParts(String oid) {
    final cleaned = oid.trim().replaceFirst(RegExp(r'^\.'), '');
    if (cleaned.isEmpty) throw const FormatException('OID 为空');
    final parts = cleaned.split('.').map((s) {
      final n = int.tryParse(s);
      if (n == null || n < 0) throw FormatException('无效 OID 段：$s');
      return n;
    }).toList();
    if (parts.length < 2 || parts[0] > 2 || (parts[0] < 2 && parts[1] > 39)) {
      throw FormatException('OID 前两段不合法：$oid');
    }
    return parts;
  }

  static Uint8List encodeOid(String oid) {
    final parts = parseOidParts(oid);
    final body = <int>[parts[0] * 40 + parts[1]];
    for (var i = 2; i < parts.length; i++) {
      var v = parts[i];
      if (v < 0x80) {
        body.add(v);
      } else {
        final stack = <int>[v & 0x7F];
        v >>= 7;
        while (v > 0) {
          stack.insert(0, 0x80 | (v & 0x7F));
          v >>= 7;
        }
        body.addAll(stack);
      }
    }
    return encodeTlv(tagOid, body);
  }

  static String decodeOid(Uint8List bytes) {
    if (bytes.isEmpty) return '';
    final first = bytes[0];
    final a = first ~/ 40 > 2 ? 2 : first ~/ 40;
    final b = first - a * 40;
    final out = <int>[a, b];
    var acc = 0;
    var inMulti = false;
    for (var i = 1; i < bytes.length; i++) {
      final byte = bytes[i];
      acc = (acc << 7) | (byte & 0x7F);
      inMulti = true;
      if ((byte & 0x80) == 0) {
        out.add(acc);
        acc = 0;
        inMulti = false;
      }
    }
    if (inMulti) throw const FormatException('OID base-128 截断');
    return out.join('.');
  }

  static int compareOid(String a, String b) {
    final pa = parseOidParts(a);
    final pb = parseOidParts(b);
    final n = math.min(pa.length, pb.length);
    for (var i = 0; i < n; i++) {
      if (pa[i] != pb[i]) return pa[i].compareTo(pb[i]);
    }
    return pa.length.compareTo(pb.length);
  }

  static bool isSubtreeOf(String oid, String root) {
    final cleanRoot = root.trim().replaceFirst(RegExp(r'^\.'), '');
    final cleanOid = oid.trim().replaceFirst(RegExp(r'^\.'), '');
    return cleanOid == cleanRoot || cleanOid.startsWith('$cleanRoot.');
  }

  static String formatTimeTicks(int ticks) {
    final totalSec = math.max(0, ticks ~/ 100);
    final days = totalSec ~/ 86400;
    final hours = (totalSec % 86400) ~/ 3600;
    final mins = (totalSec % 3600) ~/ 60;
    final secs = totalSec % 60;
    if (days > 0) return '${days}d ${hours}h ${mins}m ${secs}s';
    if (hours > 0) return '${hours}h ${mins}m ${secs}s';
    return '${mins}m ${secs}s';
  }

  static String formatOctetString(Uint8List bytes) {
    if (bytes.isEmpty) return '';
    // Treat 6-byte non-printable payloads as MAC address (e.g. ifPhysAddress).
    var printable = true;
    for (final b in bytes) {
      if (b < 0x20 && b != 0x09 && b != 0x0A && b != 0x0D) {
        printable = false;
        break;
      }
      if (b == 0x7F) {
        printable = false;
        break;
      }
    }
    if (printable) {
      final decoded = TextEncodingUtils.tryDecodeStrictText(bytes);
      if (decoded != null) {
        return decoded.trim();
      }
    }
    if (bytes.length == 6) {
      return bytes.map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join(':');
    }
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join(' ');
    return '0x $hex';
  }

  static Uint8List _concat(List<Uint8List> chunks) {
    final total = chunks.fold<int>(0, (s, c) => s + c.length);
    final out = Uint8List(total);
    var pos = 0;
    for (final c in chunks) {
      out.setAll(pos, c);
      pos += c.length;
    }
    return out;
  }

  static Uint8List encodeRequest({
    required SnmpVersion version,
    required String community,
    required int pduTag,
    required int requestId,
    required List<String> oids,
    int nonRepeaters = 0,
    int maxRepetitions = 0,
  }) {
    final vbs = oids.map((oid) {
      return encodeTlv(
        tagSequence,
        _concat([encodeOid(oid), encodeTlv(tagNull, const [])]),
      );
    }).toList();
    final vbList = encodeTlv(tagSequence, _concat(vbs));
    final pduBody = _concat([
      encodeInteger(requestId),
      encodeInteger(nonRepeaters),
      encodeInteger(maxRepetitions),
      vbList,
    ]);
    final pdu = encodeTlv(pduTag, pduBody);
    final msgBody = _concat([
      encodeInteger(version.wire),
      encodeTlv(tagOctetString, utf8.encode(community)),
      pdu,
    ]);
    return encodeTlv(tagSequence, msgBody);
  }

  static Uint8List encodeVarBindValue(SnmpVarBind vb) {
    return switch (vb.type) {
      SnmpValueType.integer => encodeInteger(vb.intValue ?? 0),
      SnmpValueType.octetString => encodeTlv(
          tagOctetString,
          vb.bytesValue ?? utf8.encode(vb.stringValue ?? vb.displayValue),
        ),
      SnmpValueType.nullValue => encodeTlv(tagNull, const []),
      SnmpValueType.oid => encodeOid(vb.stringValue ?? vb.displayValue),
      SnmpValueType.ipAddress => encodeTlv(tagIpAddress, vb.bytesValue ?? const [0, 0, 0, 0]),
      SnmpValueType.counter32 => encodeUnsigned(tagCounter32, vb.bigIntValue ?? BigInt.from(vb.intValue ?? 0)),
      SnmpValueType.gauge32 => encodeUnsigned(tagGauge32, vb.bigIntValue ?? BigInt.from(vb.intValue ?? 0)),
      SnmpValueType.timeTicks => encodeUnsigned(tagTimeTicks, BigInt.from(vb.intValue ?? 0)),
      SnmpValueType.opaque => encodeTlv(tagOpaque, vb.bytesValue ?? const []),
      SnmpValueType.counter64 => encodeUnsigned(tagCounter64, vb.bigIntValue ?? BigInt.zero),
      SnmpValueType.noSuchObject => encodeTlv(tagNoSuchObject, const []),
      SnmpValueType.noSuchInstance => encodeTlv(tagNoSuchInstance, const []),
      SnmpValueType.endOfMibView => encodeTlv(tagEndOfMibView, const []),
      SnmpValueType.unknown => encodeTlv(tagNull, const []),
    };
  }

  static Uint8List encodeResponse({
    required SnmpVersion version,
    required String community,
    required int requestId,
    required List<SnmpVarBind> varBinds,
    int errorStatus = 0,
    int errorIndex = 0,
  }) {
    final vbs = varBinds.map((vb) {
      return encodeTlv(tagSequence, _concat([encodeOid(vb.oid), encodeVarBindValue(vb)]));
    }).toList();
    final pduBody = _concat([
      encodeInteger(requestId),
      encodeInteger(errorStatus),
      encodeInteger(errorIndex),
      encodeTlv(tagSequence, _concat(vbs)),
    ]);
    return encodeTlv(
      tagSequence,
      _concat([
        encodeInteger(version.wire),
        encodeTlv(tagOctetString, utf8.encode(community)),
        encodeTlv(pduGetResponse, pduBody),
      ]),
    );
  }

  static ({
    int version,
    String community,
    int pduTag,
    int requestId,
    int errorStatus,
    int errorIndex,
    List<SnmpVarBind> varBinds,
  }) decodeMessage(Uint8List data) {
    final seq = readTlv(data, 0);
    if (seq.tag != tagSequence) throw const FormatException('SNMP 报文根不是 SEQUENCE');
    var pos = 0;
    final verTlv = readTlv(seq.value, pos);
    pos = verTlv.nextOffset;
    final version = decodeSignedInt(verTlv.value);

    final commTlv = readTlv(seq.value, pos);
    pos = commTlv.nextOffset;
    final community = utf8.decode(commTlv.value, allowMalformed: true);

    final pdu = readTlv(seq.value, pos);
    final decodedPdu = decodePdu(pdu.tag, pdu.value);

    return (
      version: version,
      community: community,
      pduTag: pdu.tag,
      requestId: decodedPdu.requestId,
      errorStatus: decodedPdu.errorStatus,
      errorIndex: decodedPdu.errorIndex,
      varBinds: decodedPdu.varBinds,
    );
  }

  static ({
    int requestId,
    int errorStatus,
    int errorIndex,
    List<SnmpVarBind> varBinds,
  }) decodePdu(int pduTag, Uint8List pduValue) {
    var pPos = 0;
    final reqTlv = readTlv(pduValue, pPos);
    pPos = reqTlv.nextOffset;
    final errStatusTlv = readTlv(pduValue, pPos);
    pPos = errStatusTlv.nextOffset;
    final errIndexTlv = readTlv(pduValue, pPos);
    pPos = errIndexTlv.nextOffset;
    final vbListTlv = readTlv(pduValue, pPos);

    final varBinds = <SnmpVarBind>[];
    var vPos = 0;
    while (vPos < vbListTlv.value.length) {
      final vbSeq = readTlv(vbListTlv.value, vPos);
      vPos = vbSeq.nextOffset;
      final oidTlv = readTlv(vbSeq.value, 0);
      final valTlv = readTlv(vbSeq.value, oidTlv.nextOffset);
      final oid = decodeOid(oidTlv.value);
      varBinds.add(_decodeVarBind(oid, valTlv.tag, valTlv.value));
    }

    return (
      requestId: decodeSignedInt(reqTlv.value),
      errorStatus: decodeSignedInt(errStatusTlv.value),
      errorIndex: decodeSignedInt(errIndexTlv.value),
      varBinds: varBinds,
    );
  }

  static SnmpVarBind _decodeVarBind(String oid, int tag, Uint8List val) {
    switch (tag) {
      case tagInteger:
        final n = decodeSignedInt(val);
        return SnmpVarBind(oid: oid, type: SnmpValueType.integer, intValue: n, displayValue: '$n');
      case tagOctetString:
        final s = formatOctetString(val);
        return SnmpVarBind(
          oid: oid,
          type: SnmpValueType.octetString,
          bytesValue: Uint8List.fromList(val),
          stringValue: s,
          displayValue: s,
        );
      case tagNull:
        return SnmpVarBind(oid: oid, type: SnmpValueType.nullValue, displayValue: 'NULL');
      case tagOid:
        final s = decodeOid(val);
        return SnmpVarBind(oid: oid, type: SnmpValueType.oid, stringValue: s, displayValue: s);
      case tagIpAddress:
        final s = val.length == 4 ? val.join('.') : formatOctetString(val);
        return SnmpVarBind(
          oid: oid,
          type: SnmpValueType.ipAddress,
          bytesValue: Uint8List.fromList(val),
          stringValue: s,
          displayValue: s,
        );
      case tagCounter32:
        final b = decodeUnsignedBigInt(val);
        return SnmpVarBind(oid: oid, type: SnmpValueType.counter32, bigIntValue: b, intValue: b.toInt(), displayValue: b.toString());
      case tagGauge32:
        final b = decodeUnsignedBigInt(val);
        return SnmpVarBind(oid: oid, type: SnmpValueType.gauge32, bigIntValue: b, intValue: b.toInt(), displayValue: b.toString());
      case tagTimeTicks:
        final n = decodeUnsignedBigInt(val).toInt();
        return SnmpVarBind(oid: oid, type: SnmpValueType.timeTicks, intValue: n, displayValue: formatTimeTicks(n));
      case tagOpaque:
        return SnmpVarBind(
          oid: oid,
          type: SnmpValueType.opaque,
          bytesValue: Uint8List.fromList(val),
          displayValue: formatOctetString(val),
        );
      case tagCounter64:
        final b = decodeUnsignedBigInt(val);
        return SnmpVarBind(oid: oid, type: SnmpValueType.counter64, bigIntValue: b, displayValue: b.toString());
      case tagNoSuchObject:
        return SnmpVarBind(oid: oid, type: SnmpValueType.noSuchObject, displayValue: 'noSuchObject');
      case tagNoSuchInstance:
        return SnmpVarBind(oid: oid, type: SnmpValueType.noSuchInstance, displayValue: 'noSuchInstance');
      case tagEndOfMibView:
        return SnmpVarBind(oid: oid, type: SnmpValueType.endOfMibView, displayValue: 'endOfMibView');
      default:
        return SnmpVarBind(oid: oid, type: SnmpValueType.unknown, bytesValue: Uint8List.fromList(val), displayValue: formatOctetString(val));
    }
  }
}

class SnmpException implements Exception {
  const SnmpException(this.message, {this.errorStatus});
  final String message;
  final int? errorStatus;

  @override
  String toString() => message;
}

/// Pure-Dart SNMP v1/v2c client (zero root, works on desktop & mobile).
class SnmpService {
  static final _rng = math.Random();
  static final BigInt _wrap32 = BigInt.one << 32;
  static final BigInt _wrap64 = BigInt.one << 64;

  static int _nextReqId() => 1 + _rng.nextInt(0x7FFFFFFE);

  static String _errorStatusName(int code) => switch (code) {
        1 => 'tooBig',
        2 => 'noSuchName',
        3 => 'badValue',
        4 => 'readOnly',
        5 => 'genErr',
        6 => 'noAccess',
        16 => 'authorizationError',
        _ => 'error($code)',
      };

  static Future<InternetAddress> _resolve(String rawHost) async {
    final host = AddressConverter.parseHostPort(rawHost).host.trim();
    if (!AddressConverter.isSafeHostArg(host)) {
      throw const SnmpException('请输入有效的设备 IP 或域名');
    }
    final literal = InternetAddress.tryParse(host);
    if (literal != null) return literal;
    final list = await InternetAddress.lookup(host);
    if (list.isEmpty) throw SnmpException('无法解析域名：$host');
    return list.first;
  }

  static Future<SnmpV3EngineParams> _discoverV3Engine({
    required RawDatagramSocket socket,
    required InternetAddress addr,
    required int port,
    required Stream<Uint8List> rxStream,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final msgId = _nextReqId();
    final reqId = _nextReqId();
    final packet = SnmpV3Usm.encodeDiscoveryRequest(msgId: msgId, requestId: reqId);

    for (var attempt = 0; attempt <= 1; attempt++) {
      final completer = Completer<SnmpV3EngineParams>();
      late StreamSubscription<Uint8List> sub;
      sub = rxStream.listen((bytes) {
        if (completer.isCompleted) return;
        try {
          final msg = SnmpV3Usm.decodeMessage(bytes);
          if (msg.msgId != msgId && msg.requestId != reqId) return;
          if (msg.authoritativeEngineId.isNotEmpty) {
            completer.complete(SnmpV3EngineParams(
              engineId: msg.authoritativeEngineId,
              engineBoots: msg.authoritativeEngineBoots,
              engineTime: msg.authoritativeEngineTime,
            ));
          }
        } catch (_) {}
      });
      try {
        socket.send(packet, addr, port);
        return await completer.future.timeout(timeout);
      } on TimeoutException {
        if (attempt == 1) {
          throw const SnmpException('SNMPv3 引擎发现超时（请确认设备已开启 SNMPv3 且允许访问）');
        }
      } finally {
        await sub.cancel();
      }
    }
    throw const SnmpException('SNMPv3 引擎发现失败');
  }

  static Future<List<SnmpVarBind>> _exchangeV3({
    required RawDatagramSocket socket,
    required InternetAddress addr,
    required int port,
    required SnmpV3Credentials credentials,
    required SnmpV3EngineParams engine,
    required int pduTag,
    required List<String> oids,
    int nonRepeaters = 0,
    int maxRepetitions = 0,
    Duration timeout = const Duration(seconds: 2),
    int retries = 1,
    required Stream<Uint8List> rxStream,
  }) async {
    Object? lastErr;
    for (var attempt = 0; attempt <= retries; attempt++) {
      final msgId = _nextReqId();
      final reqId = _nextReqId();
      final packet = SnmpV3Usm.encodeMessage(
        msgId: msgId,
        requestId: reqId,
        pduTag: pduTag,
        oids: oids,
        nonRepeaters: nonRepeaters,
        maxRepetitions: maxRepetitions,
        credentials: credentials,
        engine: engine,
      );

      final completer = Completer<SnmpV3DecodedMessage>();
      late StreamSubscription<Uint8List> sub;
      sub = rxStream.listen((bytes) {
        if (completer.isCompleted) return;
        try {
          final msg = SnmpV3Usm.decodeMessage(bytes, credentials: credentials);
          if (msg.msgId != msgId && msg.requestId != reqId) return;
          completer.complete(msg);
        } on SnmpException catch (e) {
          if (!completer.isCompleted) completer.completeError(e);
        } catch (_) {}
      });

      try {
        socket.send(packet, addr, port);
        final msg = await completer.future.timeout(timeout);
        if (msg.pduTag == SnmpV3Usm.pduReport) {
          // Resync boots/time once if agent reported NotInTimeWindows
          if (SnmpV3Usm.isNotInTimeWindowsReport(msg.varBinds) && attempt == 0) {
            engine.engineBoots = msg.authoritativeEngineBoots;
            engine.engineTime = msg.authoritativeEngineTime;
            engine.syncedAt = DateTime.now();
            continue;
          }
          final reason = SnmpV3Usm.describeUsmReportOid(msg.varBinds) ??
              'SNMPv3 返回 Report 异常（请检查用户名、安全级别与口令）';
          throw SnmpException(reason);
        }
        if (msg.errorStatus != 0) {
          throw SnmpException(
            'SNMPv3 返回错误：${_errorStatusName(msg.errorStatus)} (index=${msg.errorIndex})',
            errorStatus: msg.errorStatus,
          );
        }
        return msg.varBinds;
      } on TimeoutException {
        lastErr = const SnmpException('SNMPv3 请求超时（请检查设备 IP、端口、用户名与 ACL）');
      } finally {
        await sub.cancel();
      }
    }
    throw lastErr ?? const SnmpException('SNMPv3 请求失败');
  }

  static Future<List<SnmpVarBind>> _exchange({
    required RawDatagramSocket socket,
    required InternetAddress addr,
    required int port,
    required SnmpVersion version,
    required String community,
    required int pduTag,
    required List<String> oids,
    int nonRepeaters = 0,
    int maxRepetitions = 0,
    Duration timeout = const Duration(seconds: 2),
    int retries = 1,
    required Stream<Uint8List> rxStream,
    SnmpV3Credentials? v3,
    SnmpV3EngineParams? v3Engine,
  }) async {
    if (version == SnmpVersion.v3) {
      if (v3 == null || v3.username.trim().isEmpty) {
        throw const SnmpException('SNMPv3 请填写用户名 (Security Name)');
      }
      final engine = v3Engine ??
          await _discoverV3Engine(
            socket: socket,
            addr: addr,
            port: port,
            rxStream: rxStream,
            timeout: timeout,
          );
      return _exchangeV3(
        socket: socket,
        addr: addr,
        port: port,
        credentials: v3,
        engine: engine,
        pduTag: pduTag,
        oids: oids,
        nonRepeaters: nonRepeaters,
        maxRepetitions: maxRepetitions,
        timeout: timeout,
        retries: retries,
        rxStream: rxStream,
      );
    }

    final reqId = _nextReqId();
    final packet = SnmpCodec.encodeRequest(
      version: version,
      community: community,
      pduTag: pduTag,
      requestId: reqId,
      oids: oids,
      nonRepeaters: nonRepeaters,
      maxRepetitions: maxRepetitions,
    );

    Object? lastErr;
    for (var attempt = 0; attempt <= retries; attempt++) {
      final completer = Completer<List<SnmpVarBind>>();
      late StreamSubscription<Uint8List> sub;
      sub = rxStream.listen((bytes) {
        if (completer.isCompleted) return;
        try {
          final msg = SnmpCodec.decodeMessage(bytes);
          if (msg.requestId != reqId || msg.pduTag != SnmpCodec.pduGetResponse) return;
          if (msg.errorStatus != 0) {
            completer.completeError(
              SnmpException(
                'SNMP 返回错误：${_errorStatusName(msg.errorStatus)} (index=${msg.errorIndex})',
                errorStatus: msg.errorStatus,
              ),
            );
          } else {
            completer.complete(msg.varBinds);
          }
        } catch (_) {}
      });

      try {
        socket.send(packet, addr, port);
        return await completer.future.timeout(timeout);
      } on TimeoutException {
        lastErr = const SnmpException('SNMP 请求超时（请检查设备 IP、端口、团体字与 ACL）');
      } finally {
        await sub.cancel();
      }
    }
    throw lastErr ?? const SnmpException('SNMP 请求失败');
  }

  static Future<T> _withSocket<T>(
    String host,
    Future<T> Function(RawDatagramSocket sock, InternetAddress addr, Stream<Uint8List> rx) fn,
  ) async {
    if (PlatformInfo.isWeb) {
      throw const SnmpException('Web 端不支持 UDP SNMP，请使用桌面或移动端 NetPulse');
    }
    final addr = await _resolve(host);
    final bindAddr = addr.type == InternetAddressType.IPv6
        ? InternetAddress.anyIPv6
        : InternetAddress.anyIPv4;
    final sock = await RawDatagramSocket.bind(bindAddr, 0);
    final ctrl = StreamController<Uint8List>.broadcast();
    final sub = sock.listen((ev) {
      if (ev == RawSocketEvent.read) {
        while (true) {
          final dg = sock.receive();
          if (dg == null) break;
          ctrl.add(dg.data);
        }
      }
    });
    try {
      return await fn(sock, addr, ctrl.stream);
    } finally {
      await sub.cancel();
      await ctrl.close();
      sock.close();
    }
  }

  static Future<List<SnmpVarBind>> get({
    required String host,
    required String community,
    required List<String> oids,
    int port = 161,
    SnmpVersion version = SnmpVersion.v2c,
    SnmpV3Credentials? v3,
    Duration timeout = const Duration(seconds: 2),
  }) {
    if (oids.isEmpty) return Future.value(const []);
    return _withSocket(host, (sock, addr, rx) async {
      return _exchange(
        socket: sock,
        addr: addr,
        port: port,
        version: version,
        community: community,
        pduTag: SnmpCodec.pduGetRequest,
        oids: oids,
        timeout: timeout,
        rxStream: rx,
        v3: v3,
      );
    });
  }

  static Future<List<SnmpVarBind>> walk({
    required String host,
    required String community,
    required String rootOid,
    int port = 161,
    SnmpVersion version = SnmpVersion.v2c,
    SnmpV3Credentials? v3,
    Duration timeout = const Duration(seconds: 2),
    int maxRepetitions = 20,
    int maxRows = 2000,
    bool Function()? isCancelled,
  }) {
    final cleanRoot = rootOid.trim().replaceFirst(RegExp(r'^\.'), '');
    SnmpCodec.parseOidParts(cleanRoot); // validate early
    return _withSocket(
      host,
      (sock, addr, rx) async {
        SnmpV3EngineParams? engine;
        if (version == SnmpVersion.v3) {
          if (v3 == null || v3.username.trim().isEmpty) {
            throw const SnmpException('SNMPv3 请填写用户名 (Security Name)');
          }
          engine = await _discoverV3Engine(
            socket: sock,
            addr: addr,
            port: port,
            rxStream: rx,
            timeout: timeout,
          );
        }
        return _walkOnSocket(
          sock: sock,
          addr: addr,
          rx: rx,
          port: port,
          version: version,
          community: community,
          rootOid: cleanRoot,
          timeout: timeout,
          maxRepetitions: maxRepetitions,
          maxRows: maxRows,
          isCancelled: isCancelled,
          v3: v3,
          v3Engine: engine,
        );
      },
    );
  }

  static Future<List<SnmpVarBind>> _walkOnSocket({
    required RawDatagramSocket sock,
    required InternetAddress addr,
    required Stream<Uint8List> rx,
    required int port,
    required SnmpVersion version,
    required String community,
    required String rootOid,
    required Duration timeout,
    int maxRepetitions = 20,
    int maxRows = 2000,
    bool Function()? isCancelled,
    SnmpV3Credentials? v3,
    SnmpV3EngineParams? v3Engine,
  }) async {
    final results = <SnmpVarBind>[];
    var current = rootOid;
    var useBulk = (version == SnmpVersion.v2c || version == SnmpVersion.v3) && maxRepetitions > 1;

    while (results.length < maxRows) {
      if (isCancelled != null && isCancelled()) break;
      List<SnmpVarBind> vbs;
      try {
        vbs = await _exchange(
          socket: sock,
          addr: addr,
          port: port,
          version: version,
          community: community,
          pduTag: useBulk ? SnmpCodec.pduGetBulkRequest : SnmpCodec.pduGetNextRequest,
          oids: [current],
          nonRepeaters: 0,
          maxRepetitions: useBulk ? maxRepetitions : 0,
          timeout: timeout,
          rxStream: rx,
          v3: v3,
          v3Engine: v3Engine,
        );
      } on SnmpException catch (e) {
        if (useBulk && e.errorStatus == 1) {
          useBulk = false; // tooBig -> downgrade cleanly to GetNext
          continue;
        }
        if (e.errorStatus == 2) break; // SNMPv1 noSuchName = end of MIB
        rethrow;
      }

      if (vbs.isEmpty) break;
      var advanced = false;
      var done = false;
      for (final vb in vbs) {
        if (vb.type == SnmpValueType.endOfMibView) {
          done = true;
          break;
        }
        if (!SnmpCodec.isSubtreeOf(vb.oid, rootOid)) {
          done = true;
          break;
        }
        // Strict lexicographical check guards against broken agents looping forever.
        if (SnmpCodec.compareOid(vb.oid, current) <= 0) {
          done = true;
          break;
        }
        current = vb.oid;
        advanced = true;
        results.add(vb);
        if (results.length >= maxRows) {
          done = true;
          break;
        }
      }
      if (done || !advanced) break;
    }
    return results;
  }

  /// Polls system group + IF-MIB `ifTable` (+ `ifXTable` on v2c/v3) and computes real-time Mbps deltas.
  static Future<SnmpPollResult> pollDevice({
    required String host,
    required String community,
    int port = 161,
    SnmpVersion version = SnmpVersion.v2c,
    SnmpV3Credentials? v3,
    Duration timeout = const Duration(seconds: 2),
    SnmpPollResult? previous,
    bool includeIfX = true,
    bool Function()? isCancelled,
  }) {
    return _withSocket(host, (sock, addr, rx) async {
      final sw = Stopwatch()..start();
      SnmpV3EngineParams? v3Engine;
      if (version == SnmpVersion.v3) {
        if (v3 == null || v3.username.trim().isEmpty) {
          throw const SnmpException('SNMPv3 请填写用户名 (Security Name)');
        }
        v3Engine = await _discoverV3Engine(
          socket: sock,
          addr: addr,
          port: port,
          rxStream: rx,
          timeout: timeout,
        );
      }
      const sysOids = [
        '1.3.6.1.2.1.1.1.0', // sysDescr
        '1.3.6.1.2.1.1.2.0', // sysObjectID
        '1.3.6.1.2.1.1.3.0', // sysUpTime
        '1.3.6.1.2.1.1.4.0', // sysContact
        '1.3.6.1.2.1.1.5.0', // sysName
        '1.3.6.1.2.1.1.6.0', // sysLocation
      ];

      final sysMap = <String, SnmpVarBind>{};
      try {
        final sysVbs = await _exchange(
          socket: sock,
          addr: addr,
          port: port,
          version: version,
          community: community,
          pduTag: SnmpCodec.pduGetRequest,
          oids: sysOids,
          timeout: timeout,
          rxStream: rx,
          v3: v3,
          v3Engine: v3Engine,
        );
        for (final vb in sysVbs) {
          if (!vb.isException) sysMap[vb.oid] = vb;
        }
      } on SnmpException catch (e) {
        if (e.errorStatus != 2) rethrow;
        // SNMPv1 returns noSuchName for entire PDU if any single sys OID is absent.
        for (final oid in sysOids) {
          try {
            final one = await _exchange(
              socket: sock,
              addr: addr,
              port: port,
              version: version,
              community: community,
              pduTag: SnmpCodec.pduGetRequest,
              oids: [oid],
              timeout: timeout,
              retries: 0,
              rxStream: rx,
              v3: v3,
              v3Engine: v3Engine,
            );
            if (one.isNotEmpty && !one.first.isException) sysMap[oid] = one.first;
          } catch (_) {}
        }
      }

      final system = SnmpSystemInfo(
        descr: sysMap['1.3.6.1.2.1.1.1.0']?.displayValue,
        objectId: sysMap['1.3.6.1.2.1.1.2.0']?.displayValue,
        upTimeTicks: sysMap['1.3.6.1.2.1.1.3.0']?.intValue,
        upTimeText: sysMap['1.3.6.1.2.1.1.3.0']?.displayValue,
        contact: sysMap['1.3.6.1.2.1.1.4.0']?.displayValue,
        name: sysMap['1.3.6.1.2.1.1.5.0']?.displayValue,
        location: sysMap['1.3.6.1.2.1.1.6.0']?.displayValue,
      );

      Future<Map<int, SnmpVarBind>> walkCol(String prefix) async {
        final out = <int, SnmpVarBind>{};
        try {
          final rows = await _walkOnSocket(
            sock: sock,
            addr: addr,
            rx: rx,
            port: port,
            version: version,
            community: community,
            rootOid: prefix,
            timeout: timeout,
            maxRows: 1024,
            isCancelled: isCancelled,
            v3: v3,
            v3Engine: v3Engine,
          );
          for (final vb in rows) {
            final idx = int.tryParse(vb.oid.split('.').last);
            if (idx != null) out[idx] = vb;
          }
        } catch (_) {}
        return out;
      }

      final descrCol = await walkCol('1.3.6.1.2.1.2.2.1.2');
      final mtuCol = await walkCol('1.3.6.1.2.1.2.2.1.4');
      final speedCol = await walkCol('1.3.6.1.2.1.2.2.1.5');
      final macCol = await walkCol('1.3.6.1.2.1.2.2.1.6');
      final adminCol = await walkCol('1.3.6.1.2.1.2.2.1.7');
      final operCol = await walkCol('1.3.6.1.2.1.2.2.1.8');
      final inOct32 = await walkCol('1.3.6.1.2.1.2.2.1.10');
      final inDisc = await walkCol('1.3.6.1.2.1.2.2.1.13');
      final inErr = await walkCol('1.3.6.1.2.1.2.2.1.14');
      final outOct32 = await walkCol('1.3.6.1.2.1.2.2.1.16');
      final outDisc = await walkCol('1.3.6.1.2.1.2.2.1.19');
      final outErr = await walkCol('1.3.6.1.2.1.2.2.1.20');

      Map<int, SnmpVarBind> nameCol = const {};
      Map<int, SnmpVarBind> hcIn = const {};
      Map<int, SnmpVarBind> hcOut = const {};
      Map<int, SnmpVarBind> highSpeed = const {};
      Map<int, SnmpVarBind> aliasCol = const {};
      if (includeIfX && (version == SnmpVersion.v2c || version == SnmpVersion.v3)) {
        nameCol = await walkCol('1.3.6.1.2.1.31.1.1.1.1');
        hcIn = await walkCol('1.3.6.1.2.1.31.1.1.1.6');
        hcOut = await walkCol('1.3.6.1.2.1.31.1.1.1.10');
        highSpeed = await walkCol('1.3.6.1.2.1.31.1.1.1.15');
        aliasCol = await walkCol('1.3.6.1.2.1.31.1.1.1.18');
      }

      final indices = <int>{...descrCol.keys, ...nameCol.keys}.toList()..sort();
      final now = DateTime.now();
      final prevByIdx = <int, SnmpInterface>{
        if (previous != null && previous.host == host && previous.port == port)
          for (final i in previous.interfaces) i.index: i,
      };
      final dtSec = previous != null
          ? now.difference(previous.timestamp).inMicroseconds / 1e6
          : 0.0;
      var any64 = false;

      BigInt? counterDelta(BigInt? prev, BigInt? curr, bool is64) {
        if (prev == null || curr == null) return null;
        if (curr >= prev) return curr - prev;
        return (is64 ? _wrap64 : _wrap32) - prev + curr;
      }

      final interfaces = <SnmpInterface>[];
      for (final idx in indices) {
        final has64 = hcIn[idx]?.bigIntValue != null && hcOut[idx]?.bigIntValue != null;
        if (has64) any64 = true;
        final inVal = has64 ? hcIn[idx]!.bigIntValue : inOct32[idx]?.bigIntValue;
        final outVal = has64 ? hcOut[idx]!.bigIntValue : outOct32[idx]?.bigIntValue;
        final iface = SnmpInterface(
          index: idx,
          descr: descrCol[idx]?.displayValue ?? '',
          name: nameCol[idx]?.displayValue,
          alias: aliasCol[idx]?.displayValue,
          mtu: mtuCol[idx]?.intValue,
          speedBps: speedCol[idx]?.intValue ?? 0,
          highSpeedMbps: highSpeed[idx]?.intValue,
          mac: macCol[idx]?.displayValue,
          adminStatus: adminCol[idx]?.intValue ?? 0,
          operStatus: operCol[idx]?.intValue ?? 0,
          inOctets: inVal,
          outOctets: outVal,
          inErrors: inErr[idx]?.intValue ?? 0,
          inDiscards: inDisc[idx]?.intValue ?? 0,
          outErrors: outErr[idx]?.intValue ?? 0,
          outDiscards: outDisc[idx]?.intValue ?? 0,
          is64Bit: has64,
        );

        final prev = prevByIdx[idx];
        if (prev != null && dtSec > 0.2 && prev.is64Bit == iface.is64Bit) {
          final dIn = counterDelta(prev.inOctets, iface.inOctets, iface.is64Bit);
          final dOut = counterDelta(prev.outOctets, iface.outOctets, iface.is64Bit);
          final dErr = iface.totalErrors >= prev.totalErrors ? iface.totalErrors - prev.totalErrors : 0;
          final dDrop = iface.totalDiscards >= prev.totalDiscards ? iface.totalDiscards - prev.totalDiscards : 0;
          interfaces.add(iface.copyWithRates(
            rxMbps: dIn != null ? (dIn.toDouble() * 8.0) / (dtSec * 1e6) : null,
            txMbps: dOut != null ? (dOut.toDouble() * 8.0) / (dtSec * 1e6) : null,
            deltaErrors: dErr,
            deltaDiscards: dDrop,
          ));
        } else {
          interfaces.add(iface);
        }
      }

      sw.stop();
      return SnmpPollResult(
        host: host,
        port: port,
        version: version,
        timestamp: now,
        elapsedMs: sw.elapsedMilliseconds,
        system: system,
        interfaces: interfaces,
        used64Bit: any64,
      );
    });
  }

  static String exportInterfacesCsv(List<SnmpInterface> interfaces) {
    final buf = StringBuffer('index,name,alias,status,speed,mtu,rx_mbps,tx_mbps,in_err,out_err,in_drop,out_drop,mac\n');
    for (final i in interfaces) {
      buf.writeln([
        '${i.index}',
        csvEscape(i.displayName),
        csvEscape(i.alias ?? ''),
        i.operLabel,
        i.speedLabel,
        '${i.mtu ?? ""}',
        i.rxMbps?.toStringAsFixed(3) ?? '',
        i.txMbps?.toStringAsFixed(3) ?? '',
        '${i.inErrors}',
        '${i.outErrors}',
        '${i.inDiscards}',
        '${i.outDiscards}',
        csvEscape(i.mac ?? ''),
      ].join(','));
    }
    return buf.toString();
  }

  static String exportVarBindsTsv(List<SnmpVarBind> items) {
    final buf = StringBuffer('OID\tType\tValue\n');
    for (final vb in items) {
      buf.writeln('${vb.oid}\t${vb.typeLabel}\t${vb.displayValue.replaceAll('\n', ' ')}');
    }
    return buf.toString();
  }
}

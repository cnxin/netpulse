import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/export.dart' as pc;

import '../models/ops_models.dart';
import 'snmp_service.dart';

/// Discovered authoritative SNMPv3 engine state for USM time-window & key localization.
class SnmpV3EngineParams {
  SnmpV3EngineParams({
    required this.engineId,
    required this.engineBoots,
    required this.engineTime,
    DateTime? syncedAt,
  }) : syncedAt = syncedAt ?? DateTime.now();

  final Uint8List engineId;
  int engineBoots;
  int engineTime;
  DateTime syncedAt;

  /// Current estimated authoritative engineTime adjusted for local elapsed seconds.
  int get currentEngineTime {
    final elapsed = DateTime.now().difference(syncedAt).inSeconds;
    return engineTime + math.max(0, elapsed);
  }
}

/// Decoded SNMPv3 message (RFC 3412 + RFC 3414 USM).
class SnmpV3DecodedMessage {
  const SnmpV3DecodedMessage({
    required this.msgId,
    required this.msgFlags,
    required this.authoritativeEngineId,
    required this.authoritativeEngineBoots,
    required this.authoritativeEngineTime,
    required this.userName,
    required this.contextEngineId,
    required this.contextName,
    required this.pduTag,
    required this.requestId,
    required this.errorStatus,
    required this.errorIndex,
    required this.varBinds,
    required this.authenticated,
  });

  final int msgId;
  final int msgFlags;
  final Uint8List authoritativeEngineId;
  final int authoritativeEngineBoots;
  final int authoritativeEngineTime;
  final String userName;
  final Uint8List contextEngineId;
  final String contextName;
  final int pduTag;
  final int requestId;
  final int errorStatus;
  final int errorIndex;
  final List<SnmpVarBind> varBinds;
  final bool authenticated;
}

/// Pure-Dart SNMPv3 USM crypto & ASN.1/BER codec (RFC 3412 / RFC 3414 / RFC 3826 / RFC 7860).
class SnmpV3Usm {
  static const int securityModelUsm = 3;
  static const int pduReport = 0xA8;

  static final math.Random _rng = math.Random.secure();
  static int _localSaltCounter = _rng.nextInt(0x7FFFFFFF);

  static crypto.Hash _hashFor(SnmpV3AuthProtocol proto) => switch (proto) {
        SnmpV3AuthProtocol.md5 => crypto.md5,
        SnmpV3AuthProtocol.sha1 => crypto.sha1,
        SnmpV3AuthProtocol.sha256 => crypto.sha256,
      };

  /// RFC 3414 (MD5/SHA-1 = 12B) & RFC 7860 (HMAC-SHA-256-192 = 24B) auth parameter lengths.
  static int authTagLength(SnmpV3AuthProtocol proto) => switch (proto) {
        SnmpV3AuthProtocol.md5 => 12,
        SnmpV3AuthProtocol.sha1 => 12,
        SnmpV3AuthProtocol.sha256 => 24,
      };

  /// Derives 1 MiB password master key `Ku` per RFC 3414 Appendix A.2 & RFC 7860 §2.1.
  static Uint8List passwordToMasterKey(String passphrase, SnmpV3AuthProtocol proto) {
    final passBytes = utf8.encode(passphrase);
    if (passBytes.isEmpty) return Uint8List(0);
    final hash = _hashFor(proto);
    late crypto.Digest digest;
    final outSink = ChunkedConversionSink<crypto.Digest>.withCallback((chunks) {
      digest = chunks.single;
    });
    final inSink = hash.startChunkedConversion(outSink);

    const totalLen = 1048576; // 1 MiB
    const chunkLen = 64;
    final buf = Uint8List(chunkLen);
    var pIdx = 0;
    var remaining = totalLen;
    while (remaining > 0) {
      final n = remaining < chunkLen ? remaining : chunkLen;
      for (var i = 0; i < n; i++) {
        buf[i] = passBytes[pIdx];
        pIdx++;
        if (pIdx == passBytes.length) pIdx = 0;
      }
      inSink.add(n == chunkLen ? buf : Uint8List.sublistView(buf, 0, n));
      remaining -= n;
    }
    inSink.close();
    return Uint8List.fromList(digest.bytes);
  }

  /// Localizes master key `Ku` to authoritative [engineId]: `Kul = Hash(Ku || engineId || Ku)`.
  static Uint8List localizeKey(
    Uint8List ku,
    Uint8List engineId,
    SnmpV3AuthProtocol proto,
  ) {
    final hash = _hashFor(proto);
    final input = Uint8List(ku.length * 2 + engineId.length);
    input.setAll(0, ku);
    input.setAll(ku.length, engineId);
    input.setAll(ku.length + engineId.length, ku);
    return Uint8List.fromList(hash.convert(input).bytes);
  }

  static Uint8List computeAuthTag({
    required Uint8List authKul,
    required Uint8List wholeMessageZeroed,
    required SnmpV3AuthProtocol proto,
  }) {
    final hmac = crypto.Hmac(_hashFor(proto), authKul);
    final full = hmac.convert(wholeMessageZeroed).bytes;
    return Uint8List.fromList(full.sublist(0, authTagLength(proto)));
  }

  static bool constantTimeEquals(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  /// Generates 8-byte RFC 3826 AES privacy salt (monotonic counter + random 32-bit prefix).
  static Uint8List nextAesSalt() {
    _localSaltCounter = (_localSaltCounter + 1) & 0xFFFFFFFF;
    final salt = Uint8List(8);
    final bd = ByteData.sublistView(salt);
    bd.setUint32(0, _rng.nextInt(0x100000000));
    bd.setUint32(4, _localSaltCounter);
    return salt;
  }

  /// Builds 16-byte RFC 3826 IV: `engineBoots(4B BE) || engineTime(4B BE) || salt(8B)`.
  static Uint8List buildAesIv(int engineBoots, int engineTime, Uint8List salt) {
    if (salt.length != 8) {
      throw const FormatException('SNMPv3 AES privParameters 长度必须为 8 字节');
    }
    final iv = Uint8List(16);
    final bd = ByteData.sublistView(iv);
    bd.setUint32(0, engineBoots & 0xFFFFFFFF);
    bd.setUint32(4, engineTime & 0xFFFFFFFF);
    iv.setAll(8, salt);
    return iv;
  }

  /// RFC 3826 CFB-128 over AES-128 handling arbitrary plaintext/ciphertext byte lengths.
  static Uint8List aes128Cfb({
    required Uint8List privKul,
    required Uint8List iv16,
    required Uint8List input,
    required bool encrypt,
  }) {
    if (privKul.length < 16) {
      throw const FormatException('SNMPv3 AES-128 密钥长度不足 16 字节');
    }
    final key16 = Uint8List.sublistView(privKul, 0, 16);
    final aes = pc.AESEngine()..init(true, pc.KeyParameter(key16));
    final feedback = Uint8List.fromList(iv16);
    final ks = Uint8List(16);
    final out = Uint8List(input.length);
    for (var off = 0; off < input.length; off += 16) {
      aes.processBlock(feedback, 0, ks, 0);
      final n = math.min(16, input.length - off);
      for (var i = 0; i < n; i++) {
        final v = input[off + i] ^ ks[i];
        out[off + i] = v;
        feedback[i] = encrypt ? v : input[off + i];
      }
    }
    return out;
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

  /// Encodes an unauthenticated SNMPv3 Engine Discovery request (RFC 3414 §4).
  static Uint8List encodeDiscoveryRequest({
    required int msgId,
    required int requestId,
  }) {
    return encodeMessage(
      msgId: msgId,
      requestId: requestId,
      pduTag: SnmpCodec.pduGetRequest,
      oids: const [],
      credentials: const SnmpV3Credentials(
        username: '',
        securityLevel: SnmpV3SecurityLevel.noAuthNoPriv,
      ),
      engine: SnmpV3EngineParams(engineId: Uint8List(0), engineBoots: 0, engineTime: 0),
      reportable: true,
    );
  }

  /// Encodes an SNMPv3 request or response message with optional USM auth & AES-128 priv.
  static Uint8List encodeMessage({
    required int msgId,
    required int requestId,
    required int pduTag,
    List<String> oids = const [],
    List<SnmpVarBind>? responseVarBinds,
    int nonRepeaters = 0,
    int maxRepetitions = 0,
    int errorStatus = 0,
    int errorIndex = 0,
    required SnmpV3Credentials credentials,
    required SnmpV3EngineParams engine,
    bool reportable = true,
    Uint8List? explicitSalt,
  }) {
    final useAuth = credentials.securityLevel.usesAuth;
    final usePriv = credentials.securityLevel.usesPriv;
    final flags = (useAuth ? 0x01 : 0) | (usePriv ? 0x02 : 0) | (reportable ? 0x04 : 0);

    // Build inner PDU
    final Uint8List pdu;
    if (responseVarBinds != null) {
      final vbs = responseVarBinds
          .map((vb) => SnmpCodec.encodeTlv(
                SnmpCodec.tagSequence,
                _concat([SnmpCodec.encodeOid(vb.oid), SnmpCodec.encodeVarBindValue(vb)]),
              ))
          .toList();
      pdu = SnmpCodec.encodeTlv(
        pduTag,
        _concat([
          SnmpCodec.encodeInteger(requestId),
          SnmpCodec.encodeInteger(errorStatus),
          SnmpCodec.encodeInteger(errorIndex),
          SnmpCodec.encodeTlv(SnmpCodec.tagSequence, _concat(vbs)),
        ]),
      );
    } else {
      final vbs = oids
          .map((oid) => SnmpCodec.encodeTlv(
                SnmpCodec.tagSequence,
                _concat([SnmpCodec.encodeOid(oid), SnmpCodec.encodeTlv(SnmpCodec.tagNull, const [])]),
              ))
          .toList();
      pdu = SnmpCodec.encodeTlv(
        pduTag,
        _concat([
          SnmpCodec.encodeInteger(requestId),
          SnmpCodec.encodeInteger(nonRepeaters),
          SnmpCodec.encodeInteger(maxRepetitions),
          SnmpCodec.encodeTlv(SnmpCodec.tagSequence, _concat(vbs)),
        ]),
      );
    }

    final scopedPdu = SnmpCodec.encodeTlv(
      SnmpCodec.tagSequence,
      _concat([
        SnmpCodec.encodeTlv(SnmpCodec.tagOctetString, engine.engineId),
        SnmpCodec.encodeTlv(SnmpCodec.tagOctetString, utf8.encode(credentials.contextName)),
        pdu,
      ]),
    );

    final boots = engine.engineBoots;
    final time = engine.currentEngineTime;
    Uint8List privParams = Uint8List(0);
    Uint8List msgData = scopedPdu;

    Uint8List? authKul;
    if (useAuth) {
      final authKu = passwordToMasterKey(credentials.authPassphrase, credentials.authProtocol);
      authKul = localizeKey(authKu, engine.engineId, credentials.authProtocol);
    }
    if (usePriv) {
      final privPass = credentials.privPassphrase.isNotEmpty
          ? credentials.privPassphrase
          : credentials.authPassphrase;
      final privKu = passwordToMasterKey(privPass, credentials.authProtocol);
      final privKul = localizeKey(privKu, engine.engineId, credentials.authProtocol);
      privParams = explicitSalt ?? nextAesSalt();
      final iv = buildAesIv(boots, time, privParams);
      final encrypted = aes128Cfb(privKul: privKul, iv16: iv, input: scopedPdu, encrypt: true);
      msgData = SnmpCodec.encodeTlv(SnmpCodec.tagOctetString, encrypted);
    }

    final authTagLen = useAuth ? authTagLength(credentials.authProtocol) : 0;
    final zeroAuthParams = Uint8List(authTagLen);

    // Encode USM security parameters while tracking exact authParams offset inside USM TLV.
    final usmPrefix = _concat([
      SnmpCodec.encodeTlv(SnmpCodec.tagOctetString, engine.engineId),
      SnmpCodec.encodeInteger(boots),
      SnmpCodec.encodeInteger(time),
      SnmpCodec.encodeTlv(SnmpCodec.tagOctetString, utf8.encode(credentials.username)),
    ]);
    final authParamLenBytes = SnmpCodec.encodeLength(zeroAuthParams.length);
    final authParamTlv = SnmpCodec.encodeTlv(SnmpCodec.tagOctetString, zeroAuthParams);
    final privParamTlv = SnmpCodec.encodeTlv(SnmpCodec.tagOctetString, privParams);
    final usmSeqContent = _concat([usmPrefix, authParamTlv, privParamTlv]);
    final usmSeqLenBytes = SnmpCodec.encodeLength(usmSeqContent.length);
    final usmSeq = SnmpCodec.encodeTlv(SnmpCodec.tagSequence, usmSeqContent);
    final secParamsLenBytes = SnmpCodec.encodeLength(usmSeq.length);
    final secParamsOctet = SnmpCodec.encodeTlv(SnmpCodec.tagOctetString, usmSeq);

    final versionTlv = SnmpCodec.encodeInteger(SnmpVersion.v3.wire);
    final headerData = SnmpCodec.encodeTlv(
      SnmpCodec.tagSequence,
      _concat([
        SnmpCodec.encodeInteger(msgId),
        SnmpCodec.encodeInteger(65507),
        SnmpCodec.encodeTlv(SnmpCodec.tagOctetString, [flags]),
        SnmpCodec.encodeInteger(securityModelUsm),
      ]),
    );

    final outerContent = _concat([versionTlv, headerData, secParamsOctet, msgData]);
    final outerLenBytes = SnmpCodec.encodeLength(outerContent.length);
    final wholeMsg = SnmpCodec.encodeTlv(SnmpCodec.tagSequence, outerContent);

    if (useAuth && authKul != null) {
      // Exact byte offset of zeroAuthParams value inside wholeMsg:
      // outer(1 + outerLen) + versionTlv + headerData + secParamsOctetHdr(1 + secParamsLen)
      // + usmSeqHdr(1 + usmSeqLen) + usmPrefix + authParamHdr(1 + authParamLen)
      final authOffset = (1 + outerLenBytes.length) +
          versionTlv.length +
          headerData.length +
          (1 + secParamsLenBytes.length) +
          (1 + usmSeqLenBytes.length) +
          usmPrefix.length +
          (1 + authParamLenBytes.length);
      final tag = computeAuthTag(
        authKul: authKul,
        wholeMessageZeroed: wholeMsg,
        proto: credentials.authProtocol,
      );
      wholeMsg.setAll(authOffset, tag);
    }

    return wholeMsg;
  }

  /// Decodes an SNMPv3 message, optionally verifying USM authentication & decrypting AES-128 priv.
  static SnmpV3DecodedMessage decodeMessage(
    Uint8List data, {
    SnmpV3Credentials? credentials,
  }) {
    final outer = SnmpCodec.readTlv(data, 0);
    if (outer.tag != SnmpCodec.tagSequence) {
      throw const FormatException('SNMPv3 报文根不是 SEQUENCE');
    }
    final outerValOffset = data.length - outer.value.length - (data.length - outer.nextOffset);
    var pos = 0;

    final verTlv = SnmpCodec.readTlv(outer.value, pos);
    pos = verTlv.nextOffset;
    final version = SnmpCodec.decodeSignedInt(verTlv.value);
    if (version != SnmpVersion.v3.wire) {
      throw FormatException('非 SNMPv3 报文（version=$version）');
    }

    // msgGlobalData
    final hdrTlv = SnmpCodec.readTlv(outer.value, pos);
    pos = hdrTlv.nextOffset;
    var hPos = 0;
    final msgIdTlv = SnmpCodec.readTlv(hdrTlv.value, hPos);
    hPos = msgIdTlv.nextOffset;
    final maxSizeTlv = SnmpCodec.readTlv(hdrTlv.value, hPos);
    hPos = maxSizeTlv.nextOffset;
    final flagsTlv = SnmpCodec.readTlv(hdrTlv.value, hPos);
    hPos = flagsTlv.nextOffset;
    final secModelTlv = SnmpCodec.readTlv(hdrTlv.value, hPos);
    final msgId = SnmpCodec.decodeSignedInt(msgIdTlv.value);
    final msgFlags = flagsTlv.value.isNotEmpty ? flagsTlv.value[0] : 0;
    final secModel = SnmpCodec.decodeSignedInt(secModelTlv.value);
    if (secModel != securityModelUsm) {
      throw FormatException('仅支持 USM 安全模型 (3)，收到 $secModel');
    }

    // msgSecurityParameters (OCTET STRING wrapping UsmSecurityParameters SEQUENCE)
    final secParamsStartInOuter = pos;
    final secParamsTlv = SnmpCodec.readTlv(outer.value, pos);
    pos = secParamsTlv.nextOffset;
    final secParamsValOffsetInData =
        outerValOffset + secParamsStartInOuter + (secParamsTlv.nextOffset - secParamsStartInOuter - secParamsTlv.value.length);

    final usmSeq = SnmpCodec.readTlv(secParamsTlv.value, 0);
    final usmValOffsetInData = secParamsValOffsetInData + (usmSeq.nextOffset - usmSeq.value.length);

    var uPos = 0;
    final engineIdTlv = SnmpCodec.readTlv(usmSeq.value, uPos);
    uPos = engineIdTlv.nextOffset;
    final bootsTlv = SnmpCodec.readTlv(usmSeq.value, uPos);
    uPos = bootsTlv.nextOffset;
    final timeTlv = SnmpCodec.readTlv(usmSeq.value, uPos);
    uPos = timeTlv.nextOffset;
    final userTlv = SnmpCodec.readTlv(usmSeq.value, uPos);
    uPos = userTlv.nextOffset;

    final authParamStartInUsm = uPos;
    final authParamTlv = SnmpCodec.readTlv(usmSeq.value, uPos);
    uPos = authParamTlv.nextOffset;
    final authParamValOffsetInData =
        usmValOffsetInData + authParamStartInUsm + (authParamTlv.nextOffset - authParamStartInUsm - authParamTlv.value.length);

    final privParamTlv = SnmpCodec.readTlv(usmSeq.value, uPos);

    final engineId = Uint8List.fromList(engineIdTlv.value);
    final engineBoots = SnmpCodec.decodeSignedInt(bootsTlv.value);
    final engineTime = SnmpCodec.decodeSignedInt(timeTlv.value);
    final userName = utf8.decode(userTlv.value, allowMalformed: true);
    final authParam = Uint8List.fromList(authParamTlv.value);
    final privParam = Uint8List.fromList(privParamTlv.value);

    final hasAuthFlag = (msgFlags & 0x01) != 0;
    final hasPrivFlag = (msgFlags & 0x02) != 0;

    var authenticated = false;
    if (hasAuthFlag && credentials != null && credentials.securityLevel.usesAuth) {
      final expectedLen = authTagLength(credentials.authProtocol);
      if (authParam.length != expectedLen) {
        throw const SnmpException('SNMPv3 响应认证摘要长度不匹配，请检查认证算法设置');
      }
      final copy = Uint8List.fromList(data);
      copy.fillRange(authParamValOffsetInData, authParamValOffsetInData + authParam.length, 0);
      final ku = passwordToMasterKey(credentials.authPassphrase, credentials.authProtocol);
      final kul = localizeKey(ku, engineId, credentials.authProtocol);
      final expected = computeAuthTag(
        authKul: kul,
        wholeMessageZeroed: copy,
        proto: credentials.authProtocol,
      );
      if (!constantTimeEquals(authParam, expected)) {
        throw const SnmpException('SNMPv3 响应认证摘要校验失败（请检查认证口令或算法）');
      }
      authenticated = true;
    }

    // msgData: either plaintext ScopedPDU SEQUENCE or encrypted OCTET STRING
    final msgDataTlv = SnmpCodec.readTlv(outer.value, pos);
    Uint8List scopedPduBytes;
    if (hasPrivFlag) {
      if (credentials == null || !credentials.securityLevel.usesPriv) {
        throw const SnmpException('收到 SNMPv3 加密报文，但未提供加密凭据');
      }
      if (msgDataTlv.tag != SnmpCodec.tagOctetString) {
        throw const FormatException('SNMPv3 加密 msgData 不是 OCTET STRING');
      }
      final privPass = credentials.privPassphrase.isNotEmpty
          ? credentials.privPassphrase
          : credentials.authPassphrase;
      final privKu = passwordToMasterKey(privPass, credentials.authProtocol);
      final privKul = localizeKey(privKu, engineId, credentials.authProtocol);
      final iv = buildAesIv(engineBoots, engineTime, privParam);
      scopedPduBytes = aes128Cfb(
        privKul: privKul,
        iv16: iv,
        input: msgDataTlv.value,
        encrypt: false,
      );
    } else {
      scopedPduBytes = Uint8List.sublistView(outer.value, pos, msgDataTlv.nextOffset);
    }

    final scopedSeq = SnmpCodec.readTlv(scopedPduBytes, 0);
    if (scopedSeq.tag != SnmpCodec.tagSequence) {
      throw const SnmpException('SNMPv3 ScopedPDU 解码失败（如启用加密请核对 AES 加密口令）');
    }
    var sPos = 0;
    final ctxEngineTlv = SnmpCodec.readTlv(scopedSeq.value, sPos);
    sPos = ctxEngineTlv.nextOffset;
    final ctxNameTlv = SnmpCodec.readTlv(scopedSeq.value, sPos);
    sPos = ctxNameTlv.nextOffset;
    final pduTlv = SnmpCodec.readTlv(scopedSeq.value, sPos);

    final decodedPdu = SnmpCodec.decodePdu(pduTlv.tag, pduTlv.value);

    return SnmpV3DecodedMessage(
      msgId: msgId,
      msgFlags: msgFlags,
      authoritativeEngineId: engineId,
      authoritativeEngineBoots: engineBoots,
      authoritativeEngineTime: engineTime,
      userName: userName,
      contextEngineId: Uint8List.fromList(ctxEngineTlv.value),
      contextName: utf8.decode(ctxNameTlv.value, allowMalformed: true),
      pduTag: pduTlv.tag,
      requestId: decodedPdu.requestId,
      errorStatus: decodedPdu.errorStatus,
      errorIndex: decodedPdu.errorIndex,
      varBinds: decodedPdu.varBinds,
      authenticated: authenticated,
    );
  }

  /// Translates standard USM Report-PDU OIDs into clear Chinese error hints.
  static String? describeUsmReportOid(List<SnmpVarBind> varBinds) {
    for (final vb in varBinds) {
      if (vb.oid.startsWith('1.3.6.1.6.3.15.1.1.1')) return 'SNMPv3 安全级别不被设备支持 (usmStatsUnsupportedSecLevels)';
      if (vb.oid.startsWith('1.3.6.1.6.3.15.1.1.2')) return 'SNMPv3 时间窗不同步 (usmStatsNotInTimeWindows)';
      if (vb.oid.startsWith('1.3.6.1.6.3.15.1.1.3')) return 'SNMPv3 用户名不存在 (usmStatsUnknownUserNames)';
      if (vb.oid.startsWith('1.3.6.1.6.3.15.1.1.4')) return 'SNMPv3 引擎 ID 未知 (usmStatsUnknownEngineIDs)';
      if (vb.oid.startsWith('1.3.6.1.6.3.15.1.1.5')) return 'SNMPv3 认证口令或认证算法错误 (usmStatsWrongDigests)';
      if (vb.oid.startsWith('1.3.6.1.6.3.15.1.1.6')) return 'SNMPv3 加密口令或加密算法错误 (usmStatsDecryptionErrors)';
    }
    return null;
  }

  static bool isNotInTimeWindowsReport(List<SnmpVarBind> varBinds) =>
      varBinds.any((vb) => vb.oid.startsWith('1.3.6.1.6.3.15.1.1.2'));
}

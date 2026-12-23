use std::collections::HashMap;
use std::net::{IpAddr, SocketAddr};
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use aes::cipher::{AsyncStreamCipher, KeyIvInit};
use aes::Aes128;
use cfb_mode::{Decryptor as CfbDecryptor, Encryptor as CfbEncryptor};
use hmac::{Hmac, Mac};
use md5::{Digest, Md5};
use serde::{Deserialize, Serialize};
use sha1::Sha1;
use sha2::Sha256;
use tokio::net::{lookup_host, UdpSocket};

use super::validate_host;

type HmacMd5 = Hmac<Md5>;
type HmacSha1 = Hmac<Sha1>;
type HmacSha256 = Hmac<Sha256>;
type Aes128CfbEnc = CfbEncryptor<Aes128>;
type Aes128CfbDec = CfbDecryptor<Aes128>;

const TAG_INTEGER: u8 = 0x02;
const TAG_OCTET_STRING: u8 = 0x04;
const TAG_NULL: u8 = 0x05;
const TAG_OID: u8 = 0x06;
const TAG_SEQUENCE: u8 = 0x30;
const TAG_IP_ADDRESS: u8 = 0x40;
const TAG_COUNTER32: u8 = 0x41;
const TAG_GAUGE32: u8 = 0x42;
const TAG_TIMETICKS: u8 = 0x43;
const TAG_OPAQUE: u8 = 0x44;
const TAG_COUNTER64: u8 = 0x46;

const TAG_NO_SUCH_OBJECT: u8 = 0x80;
const TAG_NO_SUCH_INSTANCE: u8 = 0x81;
const TAG_END_OF_MIB_VIEW: u8 = 0x82;

const PDU_GET_REQUEST: u8 = 0xA0;
const PDU_GET_NEXT_REQUEST: u8 = 0xA1;
const PDU_GET_RESPONSE: u8 = 0xA2;
const PDU_REPORT: u8 = 0xA8;

const SECURITY_MODEL_USM: i64 = 3;

static REQ_SEQ: AtomicU32 = AtomicU32::new(1000);
static PRIV_SALT_SEQ: AtomicU32 = AtomicU32::new(1);

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SnmpTargetConfig {
    pub host: String,
    pub port: Option<u16>,
    /// `"v1"` | `"v2c"` | `"v3"`
    pub version: Option<String>,
    /// Community string for v1/v2c (in-memory only)
    pub community: Option<String>,
    /// SNMPv3 USM username
    pub v3_username: Option<String>,
    /// `"noAuthNoPriv"` | `"authNoPriv"` | `"authPriv"`
    pub v3_sec_level: Option<String>,
    /// `"md5"` | `"sha1"` | `"sha256"`
    pub v3_auth_proto: Option<String>,
    pub v3_auth_password: Option<String>,
    /// `"aes128"`
    pub v3_priv_proto: Option<String>,
    pub v3_priv_password: Option<String>,
    pub v3_context_name: Option<String>,
    pub timeout_ms: Option<u64>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SnmpVarBind {
    pub oid: String,
    pub value_type: String,
    pub value: String,
    pub raw_u64: Option<u64>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SnmpQueryResult {
    pub host: String,
    pub resolved_ip: String,
    pub port: u16,
    pub version: String,
    pub elapsed_ms: u64,
    pub var_binds: Vec<SnmpVarBind>,
    pub truncated: bool,
    pub note: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SnmpInterfaceRow {
    pub index: u32,
    pub name: String,
    pub alias: String,
    pub admin_status: String,
    pub oper_status: String,
    pub speed_mbps: u64,
    pub mtu: Option<u64>,
    pub mac: Option<String>,
    pub in_octets: u64,
    pub out_octets: u64,
    pub in_errors: u64,
    pub out_errors: u64,
    pub uses_64bit: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SnmpDeviceSummary {
    pub host: String,
    pub resolved_ip: String,
    pub port: u16,
    pub version: String,
    pub sys_name: Option<String>,
    pub sys_descr: Option<String>,
    pub sys_uptime: Option<String>,
    pub sys_contact: Option<String>,
    pub sys_location: Option<String>,
    pub sys_object_id: Option<String>,
    pub interfaces: Vec<SnmpInterfaceRow>,
    pub elapsed_ms: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SnmpVer {
    V1,
    V2c,
    V3,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AuthProto {
    Md5,
    Sha1,
    Sha256,
}

impl AuthProto {
    fn mac_len(self) -> usize {
        match self {
            AuthProto::Md5 | AuthProto::Sha1 => 12,
            AuthProto::Sha256 => 24,
        }
    }
}

#[derive(Debug, Clone)]
struct V3Engine {
    engine_id: Vec<u8>,
    boots: i64,
    time: i64,
    synced_at: Instant,
}

impl V3Engine {
    fn current_time(&self) -> i64 {
        self.time + self.synced_at.elapsed().as_secs() as i64
    }
}

// =============================================================================
// ASN.1 BER Codec
// =============================================================================

fn encode_length(len: usize) -> Vec<u8> {
    if len < 0x80 {
        return vec![len as u8];
    }
    let mut bytes = Vec::new();
    let mut v = len;
    while v > 0 {
        bytes.push((v & 0xFF) as u8);
        v >>= 8;
    }
    bytes.reverse();
    let mut out = Vec::with_capacity(1 + bytes.len());
    out.push(0x80 | (bytes.len() as u8));
    out.extend_from_slice(&bytes);
    out
}

fn decode_length(data: &[u8], offset: usize) -> Result<(usize, usize), String> {
    if offset >= data.len() {
        return Err("ASN.1 长度字段越界".to_string());
    }
    let first = data[offset];
    if (first & 0x80) == 0 {
        return Ok((first as usize, offset + 1));
    }
    let count = (first & 0x7F) as usize;
    if count == 0 || count > 4 || offset + 1 + count > data.len() {
        return Err("不支持的 ASN.1 长度编码".to_string());
    }
    let mut len = 0usize;
    for i in 0..count {
        len = (len << 8) | (data[offset + 1 + i] as usize);
    }
    Ok((len, offset + 1 + count))
}

fn encode_tlv(tag: u8, val: &[u8]) -> Vec<u8> {
    let len = encode_length(val.len());
    let mut out = Vec::with_capacity(1 + len.len() + val.len());
    out.push(tag);
    out.extend_from_slice(&len);
    out.extend_from_slice(val);
    out
}

fn read_tlv(data: &[u8], offset: usize) -> Result<(u8, &[u8], usize), String> {
    if offset >= data.len() {
        return Err("ASN.1 TLV 截断".to_string());
    }
    let tag = data[offset];
    let (len, val_start) = decode_length(data, offset + 1)?;
    let end = val_start
        .checked_add(len)
        .ok_or_else(|| "ASN.1 长度溢出".to_string())?;
    if end > data.len() {
        return Err("ASN.1 TLV 载荷越界".to_string());
    }
    Ok((tag, &data[val_start..end], end))
}

fn encode_integer(val: i64) -> Vec<u8> {
    if val == 0 {
        return encode_tlv(TAG_INTEGER, &[0]);
    }
    let be = val.to_be_bytes();
    let mut start = 0usize;
    if val > 0 {
        while start < 7 && be[start] == 0 && (be[start + 1] & 0x80) == 0 {
            start += 1;
        }
    } else {
        while start < 7 && be[start] == 0xFF && (be[start + 1] & 0x80) != 0 {
            start += 1;
        }
    }
    encode_tlv(TAG_INTEGER, &be[start..])
}

fn decode_signed_int(bytes: &[u8]) -> i64 {
    if bytes.is_empty() {
        return 0;
    }
    let mut val: i64 = if (bytes[0] & 0x80) != 0 { -1 } else { 0 };
    for &b in bytes {
        val = (val << 8) | (b as i64);
    }
    val
}

fn decode_unsigned_int(bytes: &[u8]) -> u64 {
    let mut val: u64 = 0;
    for &b in bytes {
        val = (val << 8) | (b as u64);
    }
    val
}

pub fn encode_oid(oid_str: &str) -> Result<Vec<u8>, String> {
    let clean = oid_str.trim().trim_start_matches('.');
    let arcs: Vec<u64> = clean
        .split('.')
        .map(|s| s.parse::<u64>().map_err(|_| format!("非法 OID 分段：{s}")))
        .collect::<Result<Vec<_>, _>>()?;
    if arcs.len() < 2 || arcs[0] > 2 || (arcs[0] < 2 && arcs[1] >= 40) {
        return Err(format!("无效 OID：{oid_str}"));
    }
    let mut body = Vec::new();
    let first = arcs[0] * 40 + arcs[1];
    encode_base128(first, &mut body);
    for &arc in &arcs[2..] {
        encode_base128(arc, &mut body);
    }
    Ok(encode_tlv(TAG_OID, &body))
}

fn encode_base128(mut v: u64, out: &mut Vec<u8>) {
    let mut tmp = [0u8; 10];
    let mut idx = 0usize;
    tmp[idx] = (v & 0x7F) as u8;
    v >>= 7;
    idx += 1;
    while v > 0 {
        tmp[idx] = ((v & 0x7F) as u8) | 0x80;
        v >>= 7;
        idx += 1;
    }
    for i in (0..idx).rev() {
        out.push(tmp[i]);
    }
}

pub fn decode_oid(bytes: &[u8]) -> Result<String, String> {
    if bytes.is_empty() {
        return Err("空 OID".to_string());
    }
    let mut arcs = Vec::new();
    let mut idx = 0usize;
    let first = decode_base128(bytes, &mut idx)?;
    if first < 40 {
        arcs.push(0u64);
        arcs.push(first);
    } else if first < 80 {
        arcs.push(1u64);
        arcs.push(first - 40);
    } else {
        arcs.push(2u64);
        arcs.push(first - 80);
    }
    while idx < bytes.len() {
        arcs.push(decode_base128(bytes, &mut idx)?);
    }
    Ok(arcs
        .iter()
        .map(u64::to_string)
        .collect::<Vec<_>>()
        .join("."))
}

fn decode_base128(bytes: &[u8], idx: &mut usize) -> Result<u64, String> {
    let mut val = 0u64;
    loop {
        if *idx >= bytes.len() {
            return Err("OID 变长编码截断".to_string());
        }
        let b = bytes[*idx];
        *idx += 1;
        val = (val << 7) | ((b & 0x7F) as u64);
        if (b & 0x80) == 0 {
            return Ok(val);
        }
    }
}

fn format_timeticks(ticks: u64) -> String {
    let total_sec = ticks / 100;
    let days = total_sec / 86400;
    let hours = (total_sec % 86400) / 3600;
    let mins = (total_sec % 3600) / 60;
    let secs = total_sec % 60;
    if days > 0 {
        format!("{days}天 {hours:02}:{mins:02}:{secs:02}")
    } else {
        format!("{hours:02}:{mins:02}:{secs:02}")
    }
}

fn format_octet_string(bytes: &[u8]) -> String {
    if bytes.is_empty() {
        return String::new();
    }
    // Check if binary MAC address (6 bytes with non-printable)
    let printable = bytes
        .iter()
        .all(|&b| b == b'\t' || b == b'\n' || b == b'\r' || (0x20..=0x7E).contains(&b));
    if printable {
        return String::from_utf8_lossy(bytes).trim().to_string();
    }
    if let Ok(s) = std::str::from_utf8(bytes) {
        if !s.chars().any(|c| c.is_control() && !matches!(c, '\t' | '\n' | '\r')) {
            return s.trim().to_string();
        }
    }
    bytes
        .iter()
        .map(|b| format!("{b:02X}"))
        .collect::<Vec<_>>()
        .join(":")
}

fn decode_varbind_list(data: &[u8]) -> Result<Vec<SnmpVarBind>, String> {
    let mut out = Vec::new();
    let mut off = 0usize;
    while off < data.len() {
        let (tag, vb_body, next) = read_tlv(data, off)?;
        off = next;
        if tag != TAG_SEQUENCE {
            continue;
        }
        let (oid_tag, oid_bytes, v_off) = read_tlv(vb_body, 0)?;
        if oid_tag != TAG_OID {
            continue;
        }
        let oid = decode_oid(oid_bytes)?;
        let (v_tag, v_bytes, _) = read_tlv(vb_body, v_off)?;
        let (vtype, val_str, raw_u64) = match v_tag {
            TAG_INTEGER => {
                let v = decode_signed_int(v_bytes);
                ("INTEGER", v.to_string(), if v >= 0 { Some(v as u64) } else { None })
            }
            TAG_OCTET_STRING => ("OCTET STRING", format_octet_string(v_bytes), None),
            TAG_NULL => ("NULL", "null".to_string(), None),
            TAG_OID => ("OID", decode_oid(v_bytes).unwrap_or_default(), None),
            TAG_IP_ADDRESS => {
                let s = if v_bytes.len() == 4 {
                    format!("{}.{}.{}.{}", v_bytes[0], v_bytes[1], v_bytes[2], v_bytes[3])
                } else {
                    hex::encode(v_bytes)
                };
                ("IpAddress", s, None)
            }
            TAG_COUNTER32 => {
                let v = decode_unsigned_int(v_bytes);
                ("Counter32", v.to_string(), Some(v))
            }
            TAG_GAUGE32 => {
                let v = decode_unsigned_int(v_bytes);
                ("Gauge32", v.to_string(), Some(v))
            }
            TAG_TIMETICKS => {
                let v = decode_unsigned_int(v_bytes);
                ("TimeTicks", format_timeticks(v), Some(v))
            }
            TAG_COUNTER64 => {
                let v = decode_unsigned_int(v_bytes);
                ("Counter64", v.to_string(), Some(v))
            }
            TAG_OPAQUE => ("Opaque", hex::encode(v_bytes), None),
            TAG_NO_SUCH_OBJECT => ("noSuchObject", "noSuchObject".to_string(), None),
            TAG_NO_SUCH_INSTANCE => ("noSuchInstance", "noSuchInstance".to_string(), None),
            TAG_END_OF_MIB_VIEW => ("endOfMibView", "endOfMibView".to_string(), None),
            other => ("Unknown", format!("0x{other:02X}:{}", hex::encode(v_bytes)), None),
        };
        out.push(SnmpVarBind {
            oid,
            value_type: vtype.to_string(),
            value: val_str,
            raw_u64,
        });
    }
    Ok(out)
}

fn encode_pdu(pdu_tag: u8, req_id: i64, oids: &[&str]) -> Result<Vec<u8>, String> {
    let mut vbs = Vec::new();
    for oid in oids {
        let mut vb = encode_oid(oid)?;
        vb.extend_from_slice(&encode_tlv(TAG_NULL, &[]));
        vbs.extend_from_slice(&encode_tlv(TAG_SEQUENCE, &vb));
    }
    let mut body = Vec::new();
    body.extend_from_slice(&encode_integer(req_id));
    body.extend_from_slice(&encode_integer(0)); // error-status
    body.extend_from_slice(&encode_integer(0)); // error-index
    body.extend_from_slice(&encode_tlv(TAG_SEQUENCE, &vbs));
    Ok(encode_tlv(pdu_tag, &body))
}

fn decode_pdu(pdu_bytes: &[u8]) -> Result<(u8, i64, i64, Vec<SnmpVarBind>), String> {
    let (tag, body, _) = read_tlv(pdu_bytes, 0)?;
    if tag != PDU_GET_RESPONSE && tag != PDU_REPORT {
        return Err(format!("非预期的 SNMP PDU 类型 0x{tag:02X}"));
    }
    let (_, req_b, off) = read_tlv(body, 0)?;
    let req_id = decode_signed_int(req_b);
    let (_, err_b, off) = read_tlv(body, off)?;
    let err_status = decode_signed_int(err_b);
    let (_, _, off) = read_tlv(body, off)?; // error-index
    let (_, vbs_b, _) = read_tlv(body, off)?;
    let vbs = decode_varbind_list(vbs_b)?;
    Ok((tag, req_id, err_status, vbs))
}

// =============================================================================
// SNMP v1 / v2c Framing
// =============================================================================

fn encode_v1v2_packet(ver: SnmpVer, community: &str, pdu: &[u8]) -> Vec<u8> {
    let ver_num = if ver == SnmpVer::V1 { 0 } else { 1 };
    let mut body = Vec::new();
    body.extend_from_slice(&encode_integer(ver_num));
    body.extend_from_slice(&encode_tlv(TAG_OCTET_STRING, community.as_bytes()));
    body.extend_from_slice(pdu);
    encode_tlv(TAG_SEQUENCE, &body)
}

fn decode_v1v2_packet(pkt: &[u8]) -> Result<(i64, i64, Vec<SnmpVarBind>), String> {
    let (tag, body, _) = read_tlv(pkt, 0)?;
    if tag != TAG_SEQUENCE {
        return Err("无效的 SNMP 响应报文".to_string());
    }
    let (_, _, off) = read_tlv(body, 0)?; // version
    let (_, _, off) = read_tlv(body, off)?; // community
    let (_, req_id, err_status, vbs) = decode_pdu(&body[off..])?;
    Ok((req_id, err_status, vbs))
}

// =============================================================================
// SNMP v3 USM Crypto (RFC 3414 / RFC 3826 / RFC 7860)
// =============================================================================

/// RFC 3414 Appendix A.2 password-to-key + engineID localization (`Kul`).
pub fn snmpv3_localize_key(proto: AuthProto, password: &str, engine_id: &[u8]) -> Vec<u8> {
    let pw = password.as_bytes();
    if pw.is_empty() {
        return Vec::new();
    }
    const TARGET_LEN: usize = 1_048_576;
    match proto {
        AuthProto::Md5 => {
            let mut hasher = Md5::new();
            let mut rem = TARGET_LEN;
            while rem > 0 {
                let take = rem.min(pw.len());
                hasher.update(&pw[..take]);
                rem -= take;
            }
            let ku = hasher.finalize();
            let mut loc = Md5::new();
            loc.update(ku);
            loc.update(engine_id);
            loc.update(ku);
            loc.finalize().to_vec()
        }
        AuthProto::Sha1 => {
            let mut hasher = Sha1::new();
            let mut rem = TARGET_LEN;
            while rem > 0 {
                let take = rem.min(pw.len());
                hasher.update(&pw[..take]);
                rem -= take;
            }
            let ku = hasher.finalize();
            let mut loc = Sha1::new();
            loc.update(ku);
            loc.update(engine_id);
            loc.update(ku);
            loc.finalize().to_vec()
        }
        AuthProto::Sha256 => {
            let mut hasher = Sha256::new();
            let mut rem = TARGET_LEN;
            while rem > 0 {
                let take = rem.min(pw.len());
                hasher.update(&pw[..take]);
                rem -= take;
            }
            let ku = hasher.finalize();
            let mut loc = Sha256::new();
            loc.update(ku);
            loc.update(engine_id);
            loc.update(ku);
            loc.finalize().to_vec()
        }
    }
}

fn snmpv3_hmac_tag(proto: AuthProto, key: &[u8], msg: &[u8]) -> Vec<u8> {
    let out_len = proto.mac_len();
    match proto {
        AuthProto::Md5 => {
            let mut mac = <HmacMd5 as Mac>::new_from_slice(key).expect("HMAC key");
            mac.update(msg);
            mac.finalize().into_bytes()[..out_len].to_vec()
        }
        AuthProto::Sha1 => {
            let mut mac = <HmacSha1 as Mac>::new_from_slice(key).expect("HMAC key");
            mac.update(msg);
            mac.finalize().into_bytes()[..out_len].to_vec()
        }
        AuthProto::Sha256 => {
            let mut mac = <HmacSha256 as Mac>::new_from_slice(key).expect("HMAC key");
            mac.update(msg);
            mac.finalize().into_bytes()[..out_len].to_vec()
        }
    }
}

fn build_aes128_iv(boots: i64, time: i64, salt: &[u8; 8]) -> [u8; 16] {
    let mut iv = [0u8; 16];
    iv[0..4].copy_from_slice(&(boots as u32).to_be_bytes());
    iv[4..8].copy_from_slice(&(time as u32).to_be_bytes());
    iv[8..16].copy_from_slice(salt);
    iv
}

fn aes128_cfb_encrypt(key16: &[u8], iv: &[u8; 16], plain: &[u8]) -> Vec<u8> {
    let mut buf = plain.to_vec();
    let enc = Aes128CfbEnc::new_from_slices(key16, iv).expect("AES-128 key/iv");
    enc.encrypt(&mut buf);
    buf
}

fn aes128_cfb_decrypt(key16: &[u8], iv: &[u8; 16], cipher: &[u8]) -> Vec<u8> {
    let mut buf = cipher.to_vec();
    let dec = Aes128CfbDec::new_from_slices(key16, iv).expect("AES-128 key/iv");
    dec.decrypt(&mut buf);
    buf
}

#[allow(clippy::too_many_arguments)]
fn encode_v3_packet(
    msg_id: i64,
    engine: Option<&V3Engine>,
    username: &str,
    auth: Option<(AuthProto, &str)>,
    priv_pw: Option<&str>,
    context_name: &str,
    pdu: &[u8],
) -> Result<Vec<u8>, String> {
    let mut flags: u8 = 0x04; // reportable
    if auth.is_some() {
        flags |= 0x01;
    }
    if priv_pw.is_some() && auth.is_some() {
        flags |= 0x02;
    }

    let engine_id = engine.map(|e| e.engine_id.as_slice()).unwrap_or(&[]);
    let boots = engine.map(|e| e.boots).unwrap_or(0);
    let etime = engine.map(|e| e.current_time()).unwrap_or(0);

    // ScopedPDU = SEQUENCE { contextEngineID, contextName, PDU }
    let mut scoped_body = Vec::new();
    scoped_body.extend_from_slice(&encode_tlv(TAG_OCTET_STRING, engine_id));
    scoped_body.extend_from_slice(&encode_tlv(TAG_OCTET_STRING, context_name.as_bytes()));
    scoped_body.extend_from_slice(pdu);
    let scoped_pdu = encode_tlv(TAG_SEQUENCE, &scoped_body);

    let (msg_data, priv_params) = if let (Some((proto, _)), Some(ppw)) = (auth, priv_pw) {
        if engine_id.is_empty() {
            return Err("SNMPv3 加密需要先完成 EngineID 发现".to_string());
        }
        let kul_priv = snmpv3_localize_key(proto, ppw, engine_id);
        if kul_priv.len() < 16 {
            return Err("SNMPv3 加密口令不能为空".to_string());
        }
        let mut salt = [0u8; 8];
        let now_ns = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.subsec_nanos())
            .unwrap_or(1);
        let ctr = PRIV_SALT_SEQ.fetch_add(1, Ordering::Relaxed);
        salt[0..4].copy_from_slice(&now_ns.to_be_bytes());
        salt[4..8].copy_from_slice(&ctr.to_be_bytes());
        let iv = build_aes128_iv(boots, etime, &salt);
        let encrypted = aes128_cfb_encrypt(&kul_priv[..16], &iv, &scoped_pdu);
        (encode_tlv(TAG_OCTET_STRING, &encrypted), salt.to_vec())
    } else {
        (scoped_pdu, Vec::new())
    };

    let auth_placeholder = auth.map(|(p, _)| vec![0u8; p.mac_len()]).unwrap_or_default();

    let build_full = |auth_param: &[u8]| -> Vec<u8> {
        let mut usm_body = Vec::new();
        usm_body.extend_from_slice(&encode_tlv(TAG_OCTET_STRING, engine_id));
        usm_body.extend_from_slice(&encode_integer(boots));
        usm_body.extend_from_slice(&encode_integer(etime));
        usm_body.extend_from_slice(&encode_tlv(TAG_OCTET_STRING, username.as_bytes()));
        usm_body.extend_from_slice(&encode_tlv(TAG_OCTET_STRING, auth_param));
        usm_body.extend_from_slice(&encode_tlv(TAG_OCTET_STRING, &priv_params));
        let usm_seq = encode_tlv(TAG_SEQUENCE, &usm_body);

        let mut hdr_body = Vec::new();
        hdr_body.extend_from_slice(&encode_integer(msg_id));
        hdr_body.extend_from_slice(&encode_integer(65507));
        hdr_body.extend_from_slice(&encode_tlv(TAG_OCTET_STRING, &[flags]));
        hdr_body.extend_from_slice(&encode_integer(SECURITY_MODEL_USM));
        let hdr_seq = encode_tlv(TAG_SEQUENCE, &hdr_body);

        let mut msg_body = Vec::new();
        msg_body.extend_from_slice(&encode_integer(3));
        msg_body.extend_from_slice(&hdr_seq);
        msg_body.extend_from_slice(&encode_tlv(TAG_OCTET_STRING, &usm_seq));
        msg_body.extend_from_slice(&msg_data);
        encode_tlv(TAG_SEQUENCE, &msg_body)
    };

    let draft = build_full(&auth_placeholder);
    if let Some((proto, apw)) = auth {
        if !engine_id.is_empty() && !apw.is_empty() {
            let kul_auth = snmpv3_localize_key(proto, apw, engine_id);
            let tag = snmpv3_hmac_tag(proto, &kul_auth, &draft);
            return Ok(build_full(&tag));
        }
    }
    Ok(draft)
}

#[derive(Debug)]
struct V3Decoded {
    engine_id: Vec<u8>,
    boots: i64,
    time: i64,
    pdu_tag: u8,
    err_status: i64,
    var_binds: Vec<SnmpVarBind>,
}

fn decode_v3_packet(
    pkt: &[u8],
    auth: Option<(AuthProto, &str)>,
    priv_pw: Option<&str>,
) -> Result<V3Decoded, String> {
    let (tag, body, _) = read_tlv(pkt, 0)?;
    if tag != TAG_SEQUENCE {
        return Err("无效 SNMPv3 报文".to_string());
    }
    let (_, ver_b, off) = read_tlv(body, 0)?;
    if decode_signed_int(ver_b) != 3 {
        return Err("响应版本不是 SNMPv3".to_string());
    }
    let (_, hdr_b, off) = read_tlv(body, off)?;
    let (_, _, h_off) = read_tlv(hdr_b, 0)?; // msgID
    let (_, _, h_off) = read_tlv(hdr_b, h_off)?; // msgMaxSize
    let (_, flags_b, _) = read_tlv(hdr_b, h_off)?;
    let flags = flags_b.first().copied().unwrap_or(0);

    let (_, sec_octets, off) = read_tlv(body, off)?;
    let (_, usm_b, _) = read_tlv(sec_octets, 0)?;
    let (_, eid_b, u_off) = read_tlv(usm_b, 0)?;
    let (_, boots_b, u_off) = read_tlv(usm_b, u_off)?;
    let (_, time_b, u_off) = read_tlv(usm_b, u_off)?;
    let (_, _user_b, u_off) = read_tlv(usm_b, u_off)?;
    let (_, _auth_b, u_off) = read_tlv(usm_b, u_off)?;
    let (_, priv_b, _) = read_tlv(usm_b, u_off)?;

    let engine_id = eid_b.to_vec();
    let boots = decode_signed_int(boots_b);
    let time = decode_signed_int(time_b);

    let (data_tag, data_b, _) = read_tlv(body, off)?;
    let scoped_bytes = if (flags & 0x02) != 0 && data_tag == TAG_OCTET_STRING {
        let Some((proto, _)) = auth else {
            return Err("收到 SNMPv3 加密响应，但未配置认证协议".to_string());
        };
        let Some(ppw) = priv_pw else {
            return Err("收到 SNMPv3 加密响应，但未配置加密口令".to_string());
        };
        if priv_b.len() != 8 {
            return Err("SNMPv3 响应缺少 8 字节 AES Salt".to_string());
        }
        let mut salt = [0u8; 8];
        salt.copy_from_slice(priv_b);
        let kul_priv = snmpv3_localize_key(proto, ppw, &engine_id);
        let iv = build_aes128_iv(boots, time, &salt);
        aes128_cfb_decrypt(&kul_priv[..16], &iv, data_b)
    } else {
        body[off..].to_vec()
    };

    let (sc_tag, sc_body, _) = read_tlv(&scoped_bytes, 0)?;
    if sc_tag != TAG_SEQUENCE {
        return Err("SNMPv3 ScopedPDU 解密或解析失败（请检查认证/加密口令）".to_string());
    }
    let (_, _, s_off) = read_tlv(sc_body, 0)?; // contextEngineID
    let (_, _, s_off) = read_tlv(sc_body, s_off)?; // contextName
    let (pdu_tag, _req_id, err_status, var_binds) = decode_pdu(&sc_body[s_off..])?;

    Ok(V3Decoded {
        engine_id,
        boots,
        time,
        pdu_tag,
        err_status,
        var_binds,
    })
}

// =============================================================================
// Async UDP SNMP Client
// =============================================================================

struct SnmpSession {
    sock: UdpSocket,
    resolved_ip: String,
    port: u16,
    version: SnmpVer,
    version_label: String,
    community: String,
    v3_user: String,
    v3_auth: Option<(AuthProto, String)>,
    v3_priv: Option<String>,
    v3_context: String,
    v3_engine: Option<V3Engine>,
    timeout: Duration,
}

impl SnmpSession {
    async fn connect(cfg: &SnmpTargetConfig) -> Result<Self, String> {
        let clean_host = validate_host(&cfg.host)?;
        let port = cfg.port.unwrap_or(161);
        if port == 0 {
            return Err("SNMP 端口必须在 1–65535 之间".to_string());
        }
        let timeout = Duration::from_millis(cfg.timeout_ms.unwrap_or(2500).clamp(400, 12_000));
        let ver_str = cfg.version.as_deref().unwrap_or("v2c").trim().to_ascii_lowercase();
        let (version, version_label) = match ver_str.as_str() {
            "v1" | "1" => (SnmpVer::V1, "SNMPv1".to_string()),
            "v3" | "3" => (SnmpVer::V3, "SNMPv3 (USM)".to_string()),
            _ => (SnmpVer::V2c, "SNMPv2c".to_string()),
        };

        let community = cfg
            .community
            .as_deref()
            .filter(|s| !s.is_empty())
            .unwrap_or("public")
            .to_string();

        let v3_user = cfg.v3_username.as_deref().unwrap_or("").trim().to_string();
        let sec_level = cfg
            .v3_sec_level
            .as_deref()
            .unwrap_or("noAuthNoPriv")
            .trim()
            .to_ascii_lowercase();
        let auth_proto = match cfg
            .v3_auth_proto
            .as_deref()
            .unwrap_or("sha1")
            .trim()
            .to_ascii_lowercase()
            .as_str()
        {
            "md5" => AuthProto::Md5,
            "sha256" | "sha-256" => AuthProto::Sha256,
            _ => AuthProto::Sha1,
        };
        let v3_auth = if sec_level == "authnopriv" || sec_level == "authpriv" {
            let pw = cfg.v3_auth_password.clone().unwrap_or_default();
            if pw.len() < 8 {
                return Err("SNMPv3 认证口令长度至少需 8 位".to_string());
            }
            Some((auth_proto, pw))
        } else {
            None
        };
        let v3_priv = if sec_level == "authpriv" {
            let pw = cfg.v3_priv_password.clone().unwrap_or_default();
            if pw.len() < 8 {
                return Err("SNMPv3 加密口令长度至少需 8 位".to_string());
            }
            Some(pw)
        } else {
            None
        };
        if version == SnmpVer::V3 && v3_user.is_empty() {
            return Err("SNMPv3 必须填写 USM 用户名".to_string());
        }

        let target = if clean_host.contains(':') && !clean_host.starts_with('[') {
            format!("[{clean_host}]:{port}")
        } else {
            format!("{clean_host}:{port}")
        };
        let remote: SocketAddr = tokio::time::timeout(timeout, lookup_host(&target))
            .await
            .map_err(|_| format!("SNMP 目标 {clean_host} DNS 解析超时"))?
            .map_err(|e| format!("DNS 解析失败：{e}"))?
            .next()
            .ok_or_else(|| "未解析到目标 IP".to_string())?;

        let bind = match remote.ip() {
            IpAddr::V4(_) => "0.0.0.0:0",
            IpAddr::V6(_) => "[::]:0",
        };
        let sock = UdpSocket::bind(bind)
            .await
            .map_err(|e| format!("绑定本地 UDP 失败：{e}"))?;
        sock.connect(remote)
            .await
            .map_err(|e| format!("连接 SNMP 目标失败：{e}"))?;

        let mut sess = Self {
            sock,
            resolved_ip: remote.ip().to_string(),
            port,
            version,
            version_label,
            community,
            v3_user,
            v3_auth,
            v3_priv,
            v3_context: cfg.v3_context_name.clone().unwrap_or_default(),
            v3_engine: None,
            timeout,
        };

        if sess.version == SnmpVer::V3 {
            sess.discover_v3_engine().await?;
        }
        Ok(sess)
    }

    async fn exchange_raw(&self, pkt: &[u8]) -> Result<Vec<u8>, String> {
        self.sock
            .send(pkt)
            .await
            .map_err(|e| format!("发送 SNMP UDP 报文失败：{e}"))?;
        let mut buf = vec![0u8; 65535];
        let n = tokio::time::timeout(self.timeout, self.sock.recv(&mut buf))
            .await
            .map_err(|_| format!("SNMP 响应超时（>{}ms，请检查端口/团体字/防火墙/ACL）", self.timeout.as_millis()))?
            .map_err(|e| format!("接收 SNMP 报文失败：{e}"))?;
        buf.truncate(n);
        Ok(buf)
    }

    async fn discover_v3_engine(&mut self) -> Result<(), String> {
        let msg_id = REQ_SEQ.fetch_add(1, Ordering::Relaxed) as i64;
        let pdu = encode_pdu(PDU_GET_REQUEST, msg_id, &[])?;
        let probe = encode_v3_packet(msg_id, None, "", None, None, "", &pdu)?;
        let resp = self.exchange_raw(&probe).await?;
        let dec = decode_v3_packet(&resp, None, None)?;
        if dec.engine_id.is_empty() {
            return Err("SNMPv3 引擎自动发现失败（设备未返回 EngineID）".to_string());
        }
        self.v3_engine = Some(V3Engine {
            engine_id: dec.engine_id,
            boots: dec.boots,
            time: dec.time,
            synced_at: Instant::now(),
        });
        Ok(())
    }

    async fn request(&mut self, pdu_tag: u8, oids: &[&str]) -> Result<Vec<SnmpVarBind>, String> {
        let req_id = REQ_SEQ.fetch_add(1, Ordering::Relaxed) as i64;
        let pdu = encode_pdu(pdu_tag, req_id, oids)?;

        if self.version != SnmpVer::V3 {
            let pkt = encode_v1v2_packet(self.version, &self.community, &pdu);
            let resp = self.exchange_raw(&pkt).await?;
            let (_, err_status, vbs) = decode_v1v2_packet(&resp)?;
            if err_status != 0 {
                return Err(format!("SNMP 设备返回错误码 error-status={err_status}"));
            }
            return Ok(vbs);
        }

        // SNMPv3 request (with 1 automatic time-window retry on usmStatsNotInTimeWindows report)
        for attempt in 0..2 {
            let msg_id = REQ_SEQ.fetch_add(1, Ordering::Relaxed) as i64;
            let auth_ref = self.v3_auth.as_ref().map(|(p, s)| (*p, s.as_str()));
            let pkt = encode_v3_packet(
                msg_id,
                self.v3_engine.as_ref(),
                &self.v3_user,
                auth_ref,
                self.v3_priv.as_deref(),
                &self.v3_context,
                &pdu,
            )?;
            let resp = self.exchange_raw(&pkt).await?;
            let dec = decode_v3_packet(&resp, auth_ref, self.v3_priv.as_deref())?;
            if dec.pdu_tag == PDU_REPORT && attempt == 0 {
                self.v3_engine = Some(V3Engine {
                    engine_id: dec.engine_id,
                    boots: dec.boots,
                    time: dec.time,
                    synced_at: Instant::now(),
                });
                continue;
            }
            if dec.pdu_tag == PDU_REPORT {
                let first_oid = dec.var_binds.first().map(|v| v.oid.as_str()).unwrap_or("");
                return Err(format!(
                    "SNMPv3 USM 认证/权限被拒绝（Report OID: {first_oid}）"
                ));
            }
            if dec.err_status != 0 {
                return Err(format!("SNMPv3 返回错误码 error-status={}", dec.err_status));
            }
            return Ok(dec.var_binds);
        }
        Err("SNMPv3 时间窗同步重试失败".to_string())
    }

    async fn walk_subtree(&mut self, root_oid: &str, max_rows: usize) -> Result<(Vec<SnmpVarBind>, bool), String> {
        let root_clean = root_oid.trim().trim_start_matches('.');
        let prefix = format!("{root_clean}.");
        let mut current = root_clean.to_string();
        let mut results = Vec::new();
        let mut truncated = false;

        for _ in 0..max_rows {
            let vbs = self.request(PDU_GET_NEXT_REQUEST, &[&current]).await?;
            let Some(vb) = vbs.into_iter().next() else {
                break;
            };
            if vb.value_type == "endOfMibView"
                || (!vb.oid.starts_with(&prefix) && vb.oid != root_clean)
                || vb.oid == current
            {
                break;
            }
            current = vb.oid.clone();
            results.push(vb);
        }
        if results.len() >= max_rows {
            truncated = true;
        }
        Ok((results, truncated))
    }
}

pub async fn native_snmp_get(
    cfg: SnmpTargetConfig,
    oids: Vec<String>,
) -> Result<SnmpQueryResult, String> {
    let clean_oids: Vec<String> = oids
        .into_iter()
        .map(|s| s.trim().trim_start_matches('.').to_string())
        .filter(|s| !s.is_empty())
        .collect();
    if clean_oids.is_empty() {
        return Err("请至少输入一个 OID（如 1.3.6.1.2.1.1.1.0）".to_string());
    }
    let started = Instant::now();
    let mut sess = SnmpSession::connect(&cfg).await?;
    let refs: Vec<&str> = clean_oids.iter().map(String::as_str).collect();
    let vbs = sess.request(PDU_GET_REQUEST, &refs).await?;
    Ok(SnmpQueryResult {
        host: cfg.host,
        resolved_ip: sess.resolved_ip,
        port: sess.port,
        version: sess.version_label,
        elapsed_ms: started.elapsed().as_millis() as u64,
        var_binds: vbs,
        truncated: false,
        note: None,
    })
}

pub async fn native_snmp_walk(
    cfg: SnmpTargetConfig,
    root_oid: String,
    max_rows: Option<usize>,
) -> Result<SnmpQueryResult, String> {
    let cap = max_rows.unwrap_or(200).clamp(1, 1000);
    let started = Instant::now();
    let mut sess = SnmpSession::connect(&cfg).await?;
    let (vbs, truncated) = sess.walk_subtree(&root_oid, cap).await?;
    Ok(SnmpQueryResult {
        host: cfg.host,
        resolved_ip: sess.resolved_ip,
        port: sess.port,
        version: sess.version_label,
        elapsed_ms: started.elapsed().as_millis() as u64,
        var_binds: vbs,
        truncated,
        note: if truncated {
            Some(format!("已达到单次 Walk 上限 {cap} 条"))
        } else {
            None
        },
    })
}

fn oid_tail_index(oid: &str, base: &str) -> Option<u32> {
    oid.strip_prefix(base)?.strip_prefix('.')?.parse::<u32>().ok()
}

fn status_code_label(v: Option<u64>) -> String {
    match v {
        Some(1) => "up".to_string(),
        Some(2) => "down".to_string(),
        Some(3) => "testing".to_string(),
        Some(5) => "dormant".to_string(),
        Some(6) => "notPresent".to_string(),
        _ => "unknown".to_string(),
    }
}

/// One-click Switch / Router SNMP health audit: system scalars + full `ifTable` / 64-bit `ifXTable`.
pub async fn native_snmp_summary(cfg: SnmpTargetConfig) -> Result<SnmpDeviceSummary, String> {
    let started = Instant::now();
    let mut sess = SnmpSession::connect(&cfg).await?;

    let sys_oids = [
        "1.3.6.1.2.1.1.1.0", // sysDescr
        "1.3.6.1.2.1.1.2.0", // sysObjectID
        "1.3.6.1.2.1.1.3.0", // sysUpTime
        "1.3.6.1.2.1.1.4.0", // sysContact
        "1.3.6.1.2.1.1.5.0", // sysName
        "1.3.6.1.2.1.1.6.0", // sysLocation
    ];
    let sys_vbs = sess.request(PDU_GET_REQUEST, &sys_oids).await.unwrap_or_default();
    let find_sys = |oid: &str| -> Option<String> {
        sys_vbs
            .iter()
            .find(|v| v.oid == oid && !v.value_type.starts_with("noSuch"))
            .map(|v| v.value.clone())
            .filter(|s| !s.is_empty())
    };

    // Walk standard IF-MIB columns (up to 128 interfaces)
    let mut map: HashMap<u32, SnmpInterfaceRow> = HashMap::new();
    fn ensure_if(m: &mut HashMap<u32, SnmpInterfaceRow>, idx: u32) -> &mut SnmpInterfaceRow {
        m.entry(idx).or_insert_with(|| SnmpInterfaceRow {
            index: idx,
            name: format!("if#{idx}"),
            alias: String::new(),
            admin_status: "unknown".to_string(),
            oper_status: "unknown".to_string(),
            speed_mbps: 0,
            mtu: None,
            mac: None,
            in_octets: 0,
            out_octets: 0,
            in_errors: 0,
            out_errors: 0,
            uses_64bit: false,
        })
    }

    const IF_DESCR: &str = "1.3.6.1.2.1.2.2.1.2";
    const IF_MTU: &str = "1.3.6.1.2.1.2.2.1.4";
    const IF_SPEED: &str = "1.3.6.1.2.1.2.2.1.5";
    const IF_MAC: &str = "1.3.6.1.2.1.2.2.1.6";
    const IF_ADMIN: &str = "1.3.6.1.2.1.2.2.1.7";
    const IF_OPER: &str = "1.3.6.1.2.1.2.2.1.8";
    const IF_IN_OCT: &str = "1.3.6.1.2.1.2.2.1.10";
    const IF_IN_ERR: &str = "1.3.6.1.2.1.2.2.1.14";
    const IF_OUT_OCT: &str = "1.3.6.1.2.1.2.2.1.16";
    const IF_OUT_ERR: &str = "1.3.6.1.2.1.2.2.1.20";
    const IF_NAME: &str = "1.3.6.1.2.1.31.1.1.1.1";
    const IF_HC_IN: &str = "1.3.6.1.2.1.31.1.1.1.6";
    const IF_HC_OUT: &str = "1.3.6.1.2.1.31.1.1.1.10";
    const IF_HIGH_SPEED: &str = "1.3.6.1.2.1.31.1.1.1.15";
    const IF_ALIAS: &str = "1.3.6.1.2.1.31.1.1.1.18";

    if let Ok((rows, _)) = sess.walk_subtree(IF_DESCR, 128).await {
        for vb in rows {
            if let Some(i) = oid_tail_index(&vb.oid, IF_DESCR) {
                ensure_if(&mut map, i).name = vb.value;
            }
        }
    }
    if let Ok((rows, _)) = sess.walk_subtree(IF_MTU, 128).await {
        for vb in rows {
            if let Some(i) = oid_tail_index(&vb.oid, IF_MTU) {
                ensure_if(&mut map, i).mtu = vb.raw_u64;
            }
        }
    }
    if let Ok((rows, _)) = sess.walk_subtree(IF_SPEED, 128).await {
        for vb in rows {
            if let Some(i) = oid_tail_index(&vb.oid, IF_SPEED) {
                ensure_if(&mut map, i).speed_mbps = vb.raw_u64.unwrap_or(0) / 1_000_000;
            }
        }
    }
    if let Ok((rows, _)) = sess.walk_subtree(IF_MAC, 128).await {
        for vb in rows {
            if let Some(i) = oid_tail_index(&vb.oid, IF_MAC) {
                if !vb.value.is_empty() {
                    ensure_if(&mut map, i).mac = Some(vb.value);
                }
            }
        }
    }
    if let Ok((rows, _)) = sess.walk_subtree(IF_ADMIN, 128).await {
        for vb in rows {
            if let Some(i) = oid_tail_index(&vb.oid, IF_ADMIN) {
                ensure_if(&mut map, i).admin_status = status_code_label(vb.raw_u64);
            }
        }
    }
    if let Ok((rows, _)) = sess.walk_subtree(IF_OPER, 128).await {
        for vb in rows {
            if let Some(i) = oid_tail_index(&vb.oid, IF_OPER) {
                ensure_if(&mut map, i).oper_status = status_code_label(vb.raw_u64);
            }
        }
    }
    if let Ok((rows, _)) = sess.walk_subtree(IF_IN_OCT, 128).await {
        for vb in rows {
            if let Some(i) = oid_tail_index(&vb.oid, IF_IN_OCT) {
                ensure_if(&mut map, i).in_octets = vb.raw_u64.unwrap_or(0);
            }
        }
    }
    if let Ok((rows, _)) = sess.walk_subtree(IF_OUT_OCT, 128).await {
        for vb in rows {
            if let Some(i) = oid_tail_index(&vb.oid, IF_OUT_OCT) {
                ensure_if(&mut map, i).out_octets = vb.raw_u64.unwrap_or(0);
            }
        }
    }
    if let Ok((rows, _)) = sess.walk_subtree(IF_IN_ERR, 128).await {
        for vb in rows {
            if let Some(i) = oid_tail_index(&vb.oid, IF_IN_ERR) {
                ensure_if(&mut map, i).in_errors = vb.raw_u64.unwrap_or(0);
            }
        }
    }
    if let Ok((rows, _)) = sess.walk_subtree(IF_OUT_ERR, 128).await {
        for vb in rows {
            if let Some(i) = oid_tail_index(&vb.oid, IF_OUT_ERR) {
                ensure_if(&mut map, i).out_errors = vb.raw_u64.unwrap_or(0);
            }
        }
    }

    // Upgrade to 64-bit ifXTable counters & ifName/ifAlias when SNMPv2c/v3 is used
    if sess.version != SnmpVer::V1 {
        if let Ok((rows, _)) = sess.walk_subtree(IF_NAME, 128).await {
            for vb in rows {
                if let Some(i) = oid_tail_index(&vb.oid, IF_NAME) {
                    if !vb.value.is_empty() {
                        ensure_if(&mut map, i).name = vb.value;
                    }
                }
            }
        }
        if let Ok((rows, _)) = sess.walk_subtree(IF_ALIAS, 128).await {
            for vb in rows {
                if let Some(i) = oid_tail_index(&vb.oid, IF_ALIAS) {
                    ensure_if(&mut map, i).alias = vb.value;
                }
            }
        }
        if let Ok((rows, _)) = sess.walk_subtree(IF_HIGH_SPEED, 128).await {
            for vb in rows {
                if let Some(i) = oid_tail_index(&vb.oid, IF_HIGH_SPEED) {
                    if let Some(mbps) = vb.raw_u64 {
                        if mbps > 0 {
                            ensure_if(&mut map, i).speed_mbps = mbps;
                        }
                    }
                }
            }
        }
        if let Ok((rows, _)) = sess.walk_subtree(IF_HC_IN, 128).await {
            for vb in rows {
                if let Some(i) = oid_tail_index(&vb.oid, IF_HC_IN) {
                    if let Some(v) = vb.raw_u64 {
                        let r = ensure_if(&mut map, i);
                        r.in_octets = v;
                        r.uses_64bit = true;
                    }
                }
            }
        }
        if let Ok((rows, _)) = sess.walk_subtree(IF_HC_OUT, 128).await {
            for vb in rows {
                if let Some(i) = oid_tail_index(&vb.oid, IF_HC_OUT) {
                    if let Some(v) = vb.raw_u64 {
                        let r = ensure_if(&mut map, i);
                        r.out_octets = v;
                        r.uses_64bit = true;
                    }
                }
            }
        }
    }

    let mut interfaces: Vec<SnmpInterfaceRow> = map.into_values().collect();
    interfaces.sort_by_key(|r| r.index);

    Ok(SnmpDeviceSummary {
        host: cfg.host,
        resolved_ip: sess.resolved_ip,
        port: sess.port,
        version: sess.version_label,
        sys_descr: find_sys("1.3.6.1.2.1.1.1.0"),
        sys_object_id: find_sys("1.3.6.1.2.1.1.2.0"),
        sys_uptime: find_sys("1.3.6.1.2.1.1.3.0"),
        sys_contact: find_sys("1.3.6.1.2.1.1.4.0"),
        sys_name: find_sys("1.3.6.1.2.1.1.5.0"),
        sys_location: find_sys("1.3.6.1.2.1.1.6.0"),
        interfaces,
        elapsed_ms: started.elapsed().as_millis() as u64,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encodes_and_decodes_oid_and_v2c_packet() {
        let encoded = encode_oid("1.3.6.1.2.1.1.5.0").unwrap();
        let (tag, body, _) = read_tlv(&encoded, 0).unwrap();
        assert_eq!(tag, TAG_OID);
        assert_eq!(decode_oid(body).unwrap(), "1.3.6.1.2.1.1.5.0");

        let pdu = encode_pdu(PDU_GET_REQUEST, 42, &["1.3.6.1.2.1.1.1.0"]).unwrap();
        let pkt = encode_v1v2_packet(SnmpVer::V2c, "public", &pdu);
        assert_eq!(pkt[0], TAG_SEQUENCE);
    }

    #[test]
    fn verifies_rfc3414_md5_and_sha1_key_localization_and_aes128_roundtrip() {
        // RFC 3414 Appendix A.3.1 test vector for MD5
        let engine_id = hex::decode("000000000000000000000002").unwrap();
        let kul_md5 = snmpv3_localize_key(AuthProto::Md5, "maplesyrup", &engine_id);
        assert_eq!(hex::encode(&kul_md5), "526f5eed9fcce26f8964c2930787d82b");

        // RFC 3414 Appendix A.3.2 test vector for SHA-1
        let kul_sha1 = snmpv3_localize_key(AuthProto::Sha1, "maplesyrup", &engine_id);
        assert_eq!(
            hex::encode(&kul_sha1),
            "6695febc9288e36282235fc7151f128497b38f3f"
        );

        let salt = [1, 2, 3, 4, 5, 6, 7, 8];
        let iv = build_aes128_iv(12, 3456, &salt);
        let plain = b"NetPulse SNMPv3 USM AES-128-CFB payload";
        let ct = aes128_cfb_encrypt(&kul_md5[..16], &iv, plain);
        assert_ne!(&ct, plain);
        let dec = aes128_cfb_decrypt(&kul_md5[..16], &iv, &ct);
        assert_eq!(&dec, plain);
    }
}

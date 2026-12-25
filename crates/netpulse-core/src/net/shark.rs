//! NetPulse Shark: Wireshark-grade L2–L7 packet dissector, PCAP/PCAPNG reader/writer,
//! dynamic runtime Npcap/libpcap capture (zero link-time DLL dependency), and
//! cross-platform SSH remote `tcpdump` live streaming capture.

use std::collections::{HashMap, HashSet};
use std::fs;
use std::net::{Ipv4Addr, Ipv6Addr};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use russh::ChannelMsg;
use serde::{Deserialize, Serialize};

use super::terminal::{connect_ssh_handle, decode_base64_bytes, encode_base64_bytes, SshConnParams};
use super::validate_host;

const MAX_SHARK_PACKETS: usize = 50_000;
const MAX_TRACKED_FLOWS: usize = 4_096;

// =============================================================================
// Public Data Models
// =============================================================================

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SharkEnvInfo {
    pub os: String,
    pub local_capture_available: bool,
    pub driver_name: String,
    pub driver_version: Option<String>,
    pub install_hint: Option<String>,
    pub install_url: Option<String>,
    pub remote_ssh_supported: bool,
    pub capturing: bool,
    pub source_label: Option<String>,
    pub buffered_count: usize,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SharkInterface {
    pub name: String,
    pub description: String,
    pub addresses: Vec<String>,
    pub is_loopback: bool,
    pub is_up: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SharkPacketSummary {
    pub no: u32,
    pub ts_ms: u64,
    pub rel_sec: f64,
    pub src: String,
    pub dst: String,
    pub src_port: Option<u16>,
    pub dst_port: Option<u16>,
    pub protocol: String,
    pub length: usize,
    pub info: String,
    pub expert: Option<String>,
    pub stream_key: Option<String>,
    pub tls_sni: Option<String>,
    pub dns_query: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SharkField {
    pub label: String,
    pub value: String,
    pub start_byte: usize,
    pub end_byte: usize,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SharkLayer {
    pub name: String,
    pub proto_key: String,
    pub start_byte: usize,
    pub end_byte: usize,
    pub fields: Vec<SharkField>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SharkPacketDetail {
    pub summary: SharkPacketSummary,
    pub link_type: u32,
    pub orig_len: u32,
    pub layers: Vec<SharkLayer>,
    pub raw_hex: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SharkStreamChunk {
    pub packet_no: u32,
    pub ts_ms: u64,
    pub direction: String,
    pub src: String,
    pub dst: String,
    pub bytes_len: usize,
    pub text: String,
    pub hex: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SharkFollowStreamResult {
    pub stream_key: String,
    pub protocol: String,
    pub client_endpoint: String,
    pub server_endpoint: String,
    pub total_packets: usize,
    pub c2s_bytes: usize,
    pub s2c_bytes: usize,
    pub chunks: Vec<SharkStreamChunk>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SharkImportResult {
    pub format: String,
    pub packets: Vec<SharkPacketSummary>,
    pub total_buffered: usize,
    pub truncated: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SharkSaveResult {
    pub saved_path: String,
    pub packet_count: usize,
    pub bytes: usize,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase", tag = "event", content = "data")]
pub enum SharkStreamEvent {
    #[serde(rename_all = "camelCase")]
    Started { source: String, link_type: u32 },
    #[serde(rename_all = "camelCase")]
    Batch {
        packets: Vec<SharkPacketSummary>,
        total_buffered: usize,
        dropped: u64,
    },
    #[serde(rename_all = "camelCase")]
    Status { message: String },
    #[serde(rename_all = "camelCase")]
    Stopped {
        reason: String,
        total_buffered: usize,
    },
    #[serde(rename_all = "camelCase")]
    Error { message: String },
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SharkLocalStartRequest {
    pub interface: String,
    pub bpf_filter: Option<String>,
    pub promiscuous: Option<bool>,
    pub snaplen: Option<u32>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SharkSshStartRequest {
    pub host: String,
    pub port: Option<u16>,
    pub username: String,
    /// In-memory only; never persisted
    pub password: Option<String>,
    pub private_key_pem: Option<String>,
    pub key_passphrase: Option<String>,
    pub jump_host: Option<String>,
    pub jump_port: Option<u16>,
    pub jump_username: Option<String>,
    pub jump_password: Option<String>,
    pub jump_private_key_pem: Option<String>,
    pub jump_key_passphrase: Option<String>,
    pub interface: Option<String>,
    pub bpf_filter: Option<String>,
    pub use_sudo: Option<bool>,
    pub timeout_ms: Option<u64>,
}

// =============================================================================
// Internal Buffer & Flow State
// =============================================================================

#[derive(Debug, Clone)]
struct StoredPacket {
    summary: SharkPacketSummary,
    link_type: u32,
    orig_len: u32,
    raw: Vec<u8>,
    payload_range: Option<(usize, usize)>,
}

#[derive(Debug, Default)]
struct TcpDirState {
    highest_next_seq: Option<u32>,
    last_ack: Option<u32>,
    dup_ack_count: u32,
}

#[derive(Debug, Default)]
pub struct TcpFlowTracker {
    dirs: HashMap<String, TcpDirState>,
}

impl TcpFlowTracker {
    fn clear(&mut self) {
        self.dirs.clear();
    }

    fn inspect(
        &mut self,
        dir_key: &str,
        seq: u32,
        ack: u32,
        flags: u8,
        window: u16,
        payload_len: usize,
    ) -> Option<String> {
        let syn = (flags & 0x02) != 0;
        let rst = (flags & 0x04) != 0;
        let fin = (flags & 0x01) != 0;
        let ack_flag = (flags & 0x10) != 0;

        if rst {
            return Some("rst".to_string());
        }
        if window == 0 && !syn && !fin {
            return Some("zero_window".to_string());
        }

        if self.dirs.len() >= MAX_TRACKED_FLOWS && !self.dirs.contains_key(dir_key) {
            return None;
        }
        let st = self.dirs.entry(dir_key.to_string()).or_default();

        let mut expert: Option<String> = None;
        let seg_len = payload_len as u32 + u32::from(syn) + u32::from(fin);
        let next_seq = seq.wrapping_add(seg_len);

        if payload_len > 0 {
            if let Some(high) = st.highest_next_seq {
                let diff = seq.wrapping_sub(high) as i32;
                if diff < 0 && diff > -1_000_000 {
                    expert = Some("retransmission".to_string());
                } else if (next_seq.wrapping_sub(high) as i32) > 0 {
                    st.highest_next_seq = Some(next_seq);
                }
            } else {
                st.highest_next_seq = Some(next_seq);
            }
        } else if seg_len > 0 {
            match st.highest_next_seq {
                Some(high) if (next_seq.wrapping_sub(high) as i32) > 0 => {
                    st.highest_next_seq = Some(next_seq);
                }
                None => st.highest_next_seq = Some(next_seq),
                _ => {}
            }
        }

        if expert.is_none() && payload_len == 0 && ack_flag && !syn && !fin {
            if st.last_ack == Some(ack) {
                st.dup_ack_count = st.dup_ack_count.saturating_add(1);
                if st.dup_ack_count >= 2 {
                    expert = Some("dup_ack".to_string());
                }
            } else {
                st.last_ack = Some(ack);
                st.dup_ack_count = 0;
            }
        } else if ack_flag {
            st.last_ack = Some(ack);
            st.dup_ack_count = 0;
        }

        expert
    }
}

#[derive(Default)]
struct SharkRuntimeState {
    packets: Vec<StoredPacket>,
    first_ts_ms: Option<u64>,
    dropped: u64,
    capturing: bool,
    source_label: Option<String>,
    stop_flag: Option<Arc<AtomicBool>>,
    tracker: TcpFlowTracker,
}

static SHARK_STATE: OnceLock<Mutex<SharkRuntimeState>> = OnceLock::new();

fn shark_state() -> &'static Mutex<SharkRuntimeState> {
    SHARK_STATE.get_or_init(|| Mutex::new(SharkRuntimeState::default()))
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

fn push_captured_frame(
    link_type: u32,
    ts_ms: u64,
    orig_len: u32,
    raw: Vec<u8>,
) -> Option<(SharkPacketSummary, usize, u64)> {
    let mut guard = shark_state().lock().ok()?;
    if guard.packets.len() >= MAX_SHARK_PACKETS {
        guard.dropped = guard.dropped.saturating_add(1);
        return None;
    }
    let no = (guard.packets.len() as u32) + 1;
    let first_ts = *guard.first_ts_ms.get_or_insert(ts_ms);
    let rel_sec = if ts_ms >= first_ts {
        (ts_ms - first_ts) as f64 / 1000.0
    } else {
        0.0
    };
    let (summary, _layers, payload_range) = dissect_frame(
        no,
        ts_ms,
        rel_sec,
        link_type,
        orig_len,
        &raw,
        Some(&mut guard.tracker),
        false,
    );
    let summary_clone = summary.clone();
    guard.packets.push(StoredPacket {
        summary,
        link_type,
        orig_len,
        raw,
        payload_range,
    });
    let total = guard.packets.len();
    let dropped = guard.dropped;
    Some((summary_clone, total, dropped))
}

fn begin_capture_session(source_label: String) -> Result<Arc<AtomicBool>, String> {
    let mut guard = shark_state()
        .lock()
        .map_err(|_| "抓包状态锁异常".to_string())?;
    if let Some(prev) = guard.stop_flag.take() {
        prev.store(true, Ordering::SeqCst);
    }
    guard.packets.clear();
    guard.first_ts_ms = None;
    guard.dropped = 0;
    guard.tracker.clear();
    guard.capturing = true;
    guard.source_label = Some(source_label);
    let flag = Arc::new(AtomicBool::new(false));
    guard.stop_flag = Some(Arc::clone(&flag));
    Ok(flag)
}

fn finish_capture_session(stop_flag: &Arc<AtomicBool>) -> usize {
    if let Ok(mut guard) = shark_state().lock() {
        let is_current = guard
            .stop_flag
            .as_ref()
            .is_some_and(|cur| Arc::ptr_eq(cur, stop_flag));
        if is_current {
            guard.capturing = false;
            guard.stop_flag = None;
        }
        guard.packets.len()
    } else {
        0
    }
}

// =============================================================================
// Formatting Helpers
// =============================================================================

fn fmt_mac(b: &[u8]) -> String {
    if b.len() < 6 {
        return String::new();
    }
    format!(
        "{:02x}:{:02x}:{:02x}:{:02x}:{:02x}:{:02x}",
        b[0], b[1], b[2], b[3], b[4], b[5]
    )
}

fn read_be_u32(data: &[u8], off: usize) -> Option<u32> {
    let s = data.get(off..off + 4)?;
    Some(u32::from_be_bytes([s[0], s[1], s[2], s[3]]))
}

fn canonical_stream_key(proto: &str, src: &str, sport: u16, dst: &str, dport: u16) -> String {
    let a = format!("{src}:{sport}");
    let b = format!("{dst}:{dport}");
    if a <= b {
        format!("{proto}|{a}|{b}")
    } else {
        format!("{proto}|{b}|{a}")
    }
}

fn format_printable_preview(data: &[u8], max_chars: usize) -> String {
    let mut out = String::new();
    let s = String::from_utf8_lossy(data);
    for ch in s.chars().take(max_chars) {
        if ch == '\r' {
            continue;
        }
        if ch == '\n' || ch == '\t' || (!ch.is_control()) {
            out.push(ch);
        } else {
            out.push('.');
        }
    }
    out
}

// =============================================================================
// Pure Rust L2–L7 Protocol Dissector
// =============================================================================

#[allow(clippy::too_many_arguments)]
pub fn dissect_frame(
    no: u32,
    ts_ms: u64,
    rel_sec: f64,
    link_type: u32,
    orig_len: u32,
    raw: &[u8],
    tracker: Option<&mut TcpFlowTracker>,
    build_layers: bool,
) -> (SharkPacketSummary, Vec<SharkLayer>, Option<(usize, usize)>) {
    let mut layers = Vec::new();
    let total_len = raw.len();
    if build_layers {
        layers.push(SharkLayer {
            name: format!(
                "Frame {no}: {orig_len} bytes on wire, {total_len} bytes captured (DLT={link_type})"
            ),
            proto_key: "frame".to_string(),
            start_byte: 0,
            end_byte: total_len,
            fields: vec![
                SharkField {
                    label: "Frame Number".into(),
                    value: no.to_string(),
                    start_byte: 0,
                    end_byte: total_len,
                },
                SharkField {
                    label: "Capture / Wire Length".into(),
                    value: format!("{total_len} / {orig_len} bytes"),
                    start_byte: 0,
                    end_byte: total_len,
                },
                SharkField {
                    label: "Link-Layer Type (DLT)".into(),
                    value: link_type_name(link_type).to_string(),
                    start_byte: 0,
                    end_byte: total_len.min(14),
                },
            ],
        });
    }

    let mut src = String::from("—");
    let mut dst = String::from("—");
    let mut src_port: Option<u16> = None;
    let mut dst_port: Option<u16> = None;
    let mut protocol = String::from("ETH");
    let mut info = format!("Raw frame ({total_len} bytes)");
    let mut expert: Option<String> = None;
    let mut stream_key: Option<String> = None;
    let mut tls_sni: Option<String> = None;
    let mut dns_query: Option<String> = None;
    let mut payload_range: Option<(usize, usize)> = None;

    // Step 1: Parse L2 header -> (ethertype, l3_offset)
    let mut ethertype: Option<u16> = None;
    let mut offset: usize = 0;

    match link_type {
        1 => {
            // Ethernet II
            if raw.len() >= 14 {
                let dmac = fmt_mac(&raw[0..6]);
                let smac = fmt_mac(&raw[6..12]);
                let et = u16::from_be_bytes([raw[12], raw[13]]);
                src = smac.clone();
                dst = dmac.clone();
                ethertype = Some(et);
                offset = 14;
                if build_layers {
                    layers.push(SharkLayer {
                        name: format!("Ethernet II, Src: {smac}, Dst: {dmac}"),
                        proto_key: "eth".into(),
                        start_byte: 0,
                        end_byte: 14,
                        fields: vec![
                            SharkField {
                                label: "Destination MAC".into(),
                                value: dmac,
                                start_byte: 0,
                                end_byte: 6,
                            },
                            SharkField {
                                label: "Source MAC".into(),
                                value: smac,
                                start_byte: 6,
                                end_byte: 12,
                            },
                            SharkField {
                                label: "EtherType".into(),
                                value: format!("0x{et:04x} ({})", ethertype_name(et)),
                                start_byte: 12,
                                end_byte: 14,
                            },
                        ],
                    });
                }
            }
        }
        0 | 108 => {
            // BSD / macOS Null Loopback (4 bytes)
            if raw.len() >= 4 {
                let af_le = u32::from_le_bytes([raw[0], raw[1], raw[2], raw[3]]);
                let af_be = u32::from_be_bytes([raw[0], raw[1], raw[2], raw[3]]);
                let af = if matches!(af_le, 2 | 24 | 28 | 30) {
                    af_le
                } else {
                    af_be
                };
                ethertype = match af {
                    2 => Some(0x0800),
                    24 | 28 | 30 => Some(0x86DD),
                    _ => None,
                };
                offset = 4;
                if build_layers {
                    layers.push(SharkLayer {
                        name: format!("Null/Loopback, Family: {af}"),
                        proto_key: "eth".into(),
                        start_byte: 0,
                        end_byte: 4,
                        fields: vec![SharkField {
                            label: "Address Family".into(),
                            value: format!("{af}"),
                            start_byte: 0,
                            end_byte: 4,
                        }],
                    });
                }
            }
        }
        101 | 12 => {
            // Raw IP
            if let Some(&first) = raw.first() {
                ethertype = match first >> 4 {
                    4 => Some(0x0800),
                    6 => Some(0x86DD),
                    _ => None,
                };
            }
        }
        113 => {
            // Linux SLL (16 bytes)
            if raw.len() >= 16 {
                let et = u16::from_be_bytes([raw[14], raw[15]]);
                ethertype = Some(et);
                offset = 16;
                if build_layers {
                    layers.push(SharkLayer {
                        name: format!("Linux cooked capture v1 (SLL), Proto: 0x{et:04x}"),
                        proto_key: "eth".into(),
                        start_byte: 0,
                        end_byte: 16,
                        fields: vec![SharkField {
                            label: "Protocol".into(),
                            value: format!("0x{et:04x} ({})", ethertype_name(et)),
                            start_byte: 14,
                            end_byte: 16,
                        }],
                    });
                }
            }
        }
        276 => {
            // Linux SLL2 (20 bytes)
            if raw.len() >= 20 {
                let et = u16::from_be_bytes([raw[0], raw[1]]);
                ethertype = Some(et);
                offset = 20;
                if build_layers {
                    layers.push(SharkLayer {
                        name: format!("Linux cooked capture v2 (SLL2), Proto: 0x{et:04x}"),
                        proto_key: "eth".into(),
                        start_byte: 0,
                        end_byte: 20,
                        fields: vec![SharkField {
                            label: "Protocol".into(),
                            value: format!("0x{et:04x} ({})", ethertype_name(et)),
                            start_byte: 0,
                            end_byte: 2,
                        }],
                    });
                }
            }
        }
        _ => {}
    }

    // Peel 802.1Q / 802.1ad VLAN tags (up to 2 stacked QinQ tags)
    for _ in 0..2 {
        if matches!(ethertype, Some(0x8100 | 0x88A8)) && raw.len() >= offset + 4 {
            let tci = u16::from_be_bytes([raw[offset], raw[offset + 1]]);
            let pcp = (tci >> 13) & 0x07;
            let vid = tci & 0x0FFF;
            let next_et = u16::from_be_bytes([raw[offset + 2], raw[offset + 3]]);
            if build_layers {
                layers.push(SharkLayer {
                    name: format!("802.1Q Virtual LAN, PRI: {pcp}, ID: {vid}"),
                    proto_key: "vlan".into(),
                    start_byte: offset,
                    end_byte: offset + 4,
                    fields: vec![
                        SharkField {
                            label: "VLAN ID".into(),
                            value: vid.to_string(),
                            start_byte: offset,
                            end_byte: offset + 2,
                        },
                        SharkField {
                            label: "Priority (PCP)".into(),
                            value: pcp.to_string(),
                            start_byte: offset,
                            end_byte: offset + 1,
                        },
                        SharkField {
                            label: "Encapsulated Type".into(),
                            value: format!("0x{next_et:04x} ({})", ethertype_name(next_et)),
                            start_byte: offset + 2,
                            end_byte: offset + 4,
                        },
                    ],
                });
            }
            ethertype = Some(next_et);
            offset += 4;
        } else {
            break;
        }
    }

    // Step 2: L2.5 / L3 dispatch
    match ethertype {
        Some(0x0806) => {
            // ARP
            protocol = "ARP".into();
            if raw.len() >= offset + 28 {
                let op = u16::from_be_bytes([raw[offset + 6], raw[offset + 7]]);
                let sha = fmt_mac(&raw[offset + 8..offset + 14]);
                let spa = Ipv4Addr::new(
                    raw[offset + 14],
                    raw[offset + 15],
                    raw[offset + 16],
                    raw[offset + 17],
                );
                let tha = fmt_mac(&raw[offset + 18..offset + 24]);
                let tpa = Ipv4Addr::new(
                    raw[offset + 24],
                    raw[offset + 25],
                    raw[offset + 26],
                    raw[offset + 27],
                );
                src = spa.to_string();
                dst = tpa.to_string();
                info = match op {
                    1 if spa == tpa => format!("Gratuitous ARP for {spa} ({sha})"),
                    1 => format!("Who has {tpa}? Tell {spa}"),
                    2 => format!("{spa} is at {sha}"),
                    _ => format!("ARP op={op} {spa} -> {tpa}"),
                };
                if build_layers {
                    layers.push(SharkLayer {
                        name: format!(
                            "Address Resolution Protocol ({})",
                            if op == 1 {
                                "request"
                            } else if op == 2 {
                                "reply"
                            } else {
                                "other"
                            }
                        ),
                        proto_key: "arp".into(),
                        start_byte: offset,
                        end_byte: offset + 28,
                        fields: vec![
                            SharkField {
                                label: "Opcode".into(),
                                value: format!("{op} ({})", if op == 1 { "Request" } else if op == 2 { "Reply" } else { "Other" }),
                                start_byte: offset + 6,
                                end_byte: offset + 8,
                            },
                            SharkField {
                                label: "Sender MAC".into(),
                                value: sha,
                                start_byte: offset + 8,
                                end_byte: offset + 14,
                            },
                            SharkField {
                                label: "Sender IP".into(),
                                value: spa.to_string(),
                                start_byte: offset + 14,
                                end_byte: offset + 18,
                            },
                            SharkField {
                                label: "Target MAC".into(),
                                value: tha,
                                start_byte: offset + 18,
                                end_byte: offset + 24,
                            },
                            SharkField {
                                label: "Target IP".into(),
                                value: tpa.to_string(),
                                start_byte: offset + 24,
                                end_byte: offset + 28,
                            },
                        ],
                    });
                }
            }
        }
        Some(0x88CC) => {
            // LLDP — critical for NetOps switch port identification!
            protocol = "LLDP".into();
            let (lldp_info, lldp_layer) = dissect_lldp(raw, offset, build_layers);
            info = lldp_info;
            if let Some(layer) = lldp_layer {
                layers.push(layer);
            }
        }
        Some(0x0800) => {
            // IPv4
            if raw.len() >= offset + 20 {
                let ver_ihl = raw[offset];
                let ihl = ((ver_ihl & 0x0F) as usize) * 4;
                if ihl >= 20 && raw.len() >= offset + ihl {
                    let dscp = raw[offset + 1] >> 2;
                    let total_ip_len =
                        u16::from_be_bytes([raw[offset + 2], raw[offset + 3]]) as usize;
                    let ident = u16::from_be_bytes([raw[offset + 4], raw[offset + 5]]);
                    let flags_frag = u16::from_be_bytes([raw[offset + 6], raw[offset + 7]]);
                    let df = (flags_frag & 0x4000) != 0;
                    let ttl = raw[offset + 8];
                    let ip_proto = raw[offset + 9];
                    let sip = Ipv4Addr::new(
                        raw[offset + 12],
                        raw[offset + 13],
                        raw[offset + 14],
                        raw[offset + 15],
                    );
                    let dip = Ipv4Addr::new(
                        raw[offset + 16],
                        raw[offset + 17],
                        raw[offset + 18],
                        raw[offset + 19],
                    );
                    src = sip.to_string();
                    dst = dip.to_string();
                    let l4_start = offset + ihl;
                    let l4_end = if total_ip_len >= ihl {
                        (offset + total_ip_len).min(raw.len())
                    } else {
                        raw.len()
                    };
                    if build_layers {
                        layers.push(SharkLayer {
                            name: format!(
                                "Internet Protocol Version 4, Src: {sip}, Dst: {dip}, TTL: {ttl}"
                            ),
                            proto_key: "ipv4".into(),
                            start_byte: offset,
                            end_byte: l4_start,
                            fields: vec![
                                SharkField {
                                    label: "Version / Header Length".into(),
                                    value: format!("4 / {ihl} bytes"),
                                    start_byte: offset,
                                    end_byte: offset + 1,
                                },
                                SharkField {
                                    label: "DSCP".into(),
                                    value: format!("{dscp}"),
                                    start_byte: offset + 1,
                                    end_byte: offset + 2,
                                },
                                SharkField {
                                    label: "Total Length".into(),
                                    value: format!("{total_ip_len} bytes"),
                                    start_byte: offset + 2,
                                    end_byte: offset + 4,
                                },
                                SharkField {
                                    label: "Identification / DF".into(),
                                    value: format!("0x{ident:04x} (DF={df})"),
                                    start_byte: offset + 4,
                                    end_byte: offset + 8,
                                },
                                SharkField {
                                    label: "TTL".into(),
                                    value: ttl.to_string(),
                                    start_byte: offset + 8,
                                    end_byte: offset + 9,
                                },
                                SharkField {
                                    label: "Protocol".into(),
                                    value: format!("{ip_proto} ({})", ip_proto_name(ip_proto)),
                                    start_byte: offset + 9,
                                    end_byte: offset + 10,
                                },
                                SharkField {
                                    label: "Source Address".into(),
                                    value: sip.to_string(),
                                    start_byte: offset + 12,
                                    end_byte: offset + 16,
                                },
                                SharkField {
                                    label: "Destination Address".into(),
                                    value: dip.to_string(),
                                    start_byte: offset + 16,
                                    end_byte: offset + 20,
                                },
                            ],
                        });
                    }
                    dissect_l4(
                        ip_proto,
                        raw,
                        l4_start,
                        l4_end,
                        &src,
                        &dst,
                        &mut src_port,
                        &mut dst_port,
                        &mut protocol,
                        &mut info,
                        &mut expert,
                        &mut stream_key,
                        &mut tls_sni,
                        &mut dns_query,
                        &mut payload_range,
                        tracker,
                        build_layers,
                        &mut layers,
                    );
                }
            }
        }
        Some(0x86DD) => {
            // IPv6
            if raw.len() >= offset + 40 {
                let payload_len =
                    u16::from_be_bytes([raw[offset + 4], raw[offset + 5]]) as usize;
                let next_hdr = raw[offset + 6];
                let hop_limit = raw[offset + 7];
                let mut sb = [0u8; 16];
                let mut db = [0u8; 16];
                sb.copy_from_slice(&raw[offset + 8..offset + 24]);
                db.copy_from_slice(&raw[offset + 24..offset + 40]);
                let sip = Ipv6Addr::from(sb);
                let dip = Ipv6Addr::from(db);
                src = sip.to_string();
                dst = dip.to_string();
                let l4_start = offset + 40;
                let l4_end = (l4_start + payload_len).min(raw.len());
                if build_layers {
                    layers.push(SharkLayer {
                        name: format!(
                            "Internet Protocol Version 6, Src: {sip}, Dst: {dip}, Hop Limit: {hop_limit}"
                        ),
                        proto_key: "ipv6".into(),
                        start_byte: offset,
                        end_byte: l4_start,
                        fields: vec![
                            SharkField {
                                label: "Payload Length".into(),
                                value: format!("{payload_len} bytes"),
                                start_byte: offset + 4,
                                end_byte: offset + 6,
                            },
                            SharkField {
                                label: "Next Header".into(),
                                value: format!("{next_hdr} ({})", ip_proto_name(next_hdr)),
                                start_byte: offset + 6,
                                end_byte: offset + 7,
                            },
                            SharkField {
                                label: "Hop Limit".into(),
                                value: hop_limit.to_string(),
                                start_byte: offset + 7,
                                end_byte: offset + 8,
                            },
                            SharkField {
                                label: "Source Address".into(),
                                value: sip.to_string(),
                                start_byte: offset + 8,
                                end_byte: offset + 24,
                            },
                            SharkField {
                                label: "Destination Address".into(),
                                value: dip.to_string(),
                                start_byte: offset + 24,
                                end_byte: offset + 40,
                            },
                        ],
                    });
                }
                dissect_l4(
                    next_hdr,
                    raw,
                    l4_start,
                    l4_end,
                    &src,
                    &dst,
                    &mut src_port,
                    &mut dst_port,
                    &mut protocol,
                    &mut info,
                    &mut expert,
                    &mut stream_key,
                    &mut tls_sni,
                    &mut dns_query,
                    &mut payload_range,
                    tracker,
                    build_layers,
                    &mut layers,
                );
            }
        }
        Some(other) => {
            protocol = ethertype_name(other).to_string();
            info = format!("EtherType 0x{other:04x} ({total_len} bytes)");
        }
        None => {}
    }

    let summary = SharkPacketSummary {
        no,
        ts_ms,
        rel_sec,
        src,
        dst,
        src_port,
        dst_port,
        protocol,
        length: orig_len.max(total_len as u32) as usize,
        info,
        expert,
        stream_key,
        tls_sni,
        dns_query,
    };

    (summary, layers, payload_range)
}

#[allow(clippy::too_many_arguments)]
fn dissect_l4(
    ip_proto: u8,
    raw: &[u8],
    l4_start: usize,
    l4_end: usize,
    src_ip: &str,
    dst_ip: &str,
    src_port: &mut Option<u16>,
    dst_port: &mut Option<u16>,
    protocol: &mut String,
    info: &mut String,
    expert: &mut Option<String>,
    stream_key: &mut Option<String>,
    tls_sni: &mut Option<String>,
    dns_query: &mut Option<String>,
    payload_range: &mut Option<(usize, usize)>,
    tracker: Option<&mut TcpFlowTracker>,
    build_layers: bool,
    layers: &mut Vec<SharkLayer>,
) {
    match ip_proto {
        1 => {
            // ICMPv4
            *protocol = "ICMP".into();
            if l4_end >= l4_start + 4 {
                let icmp_type = raw[l4_start];
                let code = raw[l4_start + 1];
                let (tname, is_err) = match icmp_type {
                    0 => ("Echo Reply", false),
                    3 => ("Destination Unreachable", true),
                    5 => ("Redirect", false),
                    8 => ("Echo Request", false),
                    11 => ("Time Exceeded (TTL expired)", true),
                    _ => ("ICMP Message", false),
                };
                if is_err {
                    *expert = Some("icmp_unreach".into());
                }
                let extra = if matches!(icmp_type, 0 | 8) && l4_end >= l4_start + 8 {
                    let id = u16::from_be_bytes([raw[l4_start + 4], raw[l4_start + 5]]);
                    let seq = u16::from_be_bytes([raw[l4_start + 6], raw[l4_start + 7]]);
                    format!(" id=0x{id:04x} seq={seq}")
                } else {
                    format!(" code={code}")
                };
                *info = format!("{tname}{extra}");
                if build_layers {
                    layers.push(SharkLayer {
                        name: format!("Internet Control Message Protocol ({tname})"),
                        proto_key: "icmp".into(),
                        start_byte: l4_start,
                        end_byte: l4_end,
                        fields: vec![
                            SharkField {
                                label: "Type".into(),
                                value: format!("{icmp_type} ({tname})"),
                                start_byte: l4_start,
                                end_byte: l4_start + 1,
                            },
                            SharkField {
                                label: "Code".into(),
                                value: code.to_string(),
                                start_byte: l4_start + 1,
                                end_byte: l4_start + 2,
                            },
                        ],
                    });
                }
            }
        }
        58 => {
            // ICMPv6
            *protocol = "ICMPv6".into();
            if l4_end >= l4_start + 4 {
                let icmp_type = raw[l4_start];
                let code = raw[l4_start + 1];
                let tname = match icmp_type {
                    1 => "Destination Unreachable",
                    3 => "Time Exceeded",
                    128 => "Echo Request",
                    129 => "Echo Reply",
                    133 => "Router Solicitation",
                    134 => "Router Advertisement",
                    135 => "Neighbor Solicitation",
                    136 => "Neighbor Advertisement",
                    _ => "ICMPv6 Message",
                };
                if matches!(icmp_type, 1 | 3) {
                    *expert = Some("icmp_unreach".into());
                }
                *info = format!("{tname} (type={icmp_type}, code={code})");
                if build_layers {
                    layers.push(SharkLayer {
                        name: format!("Internet Control Message Protocol v6 ({tname})"),
                        proto_key: "icmp".into(),
                        start_byte: l4_start,
                        end_byte: l4_end,
                        fields: vec![
                            SharkField {
                                label: "Type".into(),
                                value: format!("{icmp_type} ({tname})"),
                                start_byte: l4_start,
                                end_byte: l4_start + 1,
                            },
                            SharkField {
                                label: "Code".into(),
                                value: code.to_string(),
                                start_byte: l4_start + 1,
                                end_byte: l4_start + 2,
                            },
                        ],
                    });
                }
            }
        }
        6 => {
            // TCP
            *protocol = "TCP".into();
            if l4_end >= l4_start + 20 {
                let sp = u16::from_be_bytes([raw[l4_start], raw[l4_start + 1]]);
                let dp = u16::from_be_bytes([raw[l4_start + 2], raw[l4_start + 3]]);
                let seq = read_be_u32(raw, l4_start + 4).unwrap_or(0);
                let ack = read_be_u32(raw, l4_start + 8).unwrap_or(0);
                let hdr_len = ((raw[l4_start + 12] >> 4) as usize) * 4;
                let flags = raw[l4_start + 13];
                let win = u16::from_be_bytes([raw[l4_start + 14], raw[l4_start + 15]]);
                *src_port = Some(sp);
                *dst_port = Some(dp);
                *stream_key = Some(canonical_stream_key("tcp", src_ip, sp, dst_ip, dp));

                let tcp_hdr_end = (l4_start + hdr_len.max(20)).min(l4_end);
                let payload_len = l4_end.saturating_sub(tcp_hdr_end);
                if payload_len > 0 {
                    *payload_range = Some((tcp_hdr_end, l4_end));
                }

                let flag_str = format_tcp_flags(flags);
                *info = format!("{sp} → {dp} [{flag_str}] Seq={seq} Ack={ack} Win={win} Len={payload_len}");

                if let Some(tr) = tracker {
                    let dir_key = format!("{src_ip}:{sp}>{dst_ip}:{dp}");
                    *expert = tr.inspect(&dir_key, seq, ack, flags, win, payload_len);
                    if let Some(exp) = expert.as_deref() {
                        let tag = match exp {
                            "retransmission" => "[TCP Retransmission] ",
                            "dup_ack" => "[TCP Dup ACK] ",
                            "rst" => "[TCP RST] ",
                            "zero_window" => "[TCP ZeroWindow] ",
                            _ => "",
                        };
                        if !tag.is_empty() {
                            *info = format!("{tag}{info}");
                        }
                    }
                }

                if build_layers {
                    let mut fields = vec![
                        SharkField {
                            label: "Source Port".into(),
                            value: sp.to_string(),
                            start_byte: l4_start,
                            end_byte: l4_start + 2,
                        },
                        SharkField {
                            label: "Destination Port".into(),
                            value: dp.to_string(),
                            start_byte: l4_start + 2,
                            end_byte: l4_start + 4,
                        },
                        SharkField {
                            label: "Sequence Number".into(),
                            value: seq.to_string(),
                            start_byte: l4_start + 4,
                            end_byte: l4_start + 8,
                        },
                        SharkField {
                            label: "Acknowledgment Number".into(),
                            value: ack.to_string(),
                            start_byte: l4_start + 8,
                            end_byte: l4_start + 12,
                        },
                        SharkField {
                            label: "Flags".into(),
                            value: format!("0x{flags:02x} [{flag_str}]"),
                            start_byte: l4_start + 13,
                            end_byte: l4_start + 14,
                        },
                        SharkField {
                            label: "Window Size".into(),
                            value: win.to_string(),
                            start_byte: l4_start + 14,
                            end_byte: l4_start + 16,
                        },
                    ];
                    if tcp_hdr_end > l4_start + 20 {
                        fields.push(SharkField {
                            label: "TCP Options".into(),
                            value: parse_tcp_options_summary(&raw[l4_start + 20..tcp_hdr_end]),
                            start_byte: l4_start + 20,
                            end_byte: tcp_hdr_end,
                        });
                    }
                    layers.push(SharkLayer {
                        name: format!(
                            "Transmission Control Protocol, Src Port: {sp}, Dst Port: {dp}, Len: {payload_len}"
                        ),
                        proto_key: "tcp".into(),
                        start_byte: l4_start,
                        end_byte: tcp_hdr_end,
                        fields,
                    });
                }

                if payload_len > 0 {
                    dissect_tcp_l7(
                        raw,
                        tcp_hdr_end,
                        l4_end,
                        sp,
                        dp,
                        protocol,
                        info,
                        expert,
                        tls_sni,
                        dns_query,
                        build_layers,
                        layers,
                    );
                }
            }
        }
        17 => {
            // UDP
            *protocol = "UDP".into();
            if l4_end >= l4_start + 8 {
                let sp = u16::from_be_bytes([raw[l4_start], raw[l4_start + 1]]);
                let dp = u16::from_be_bytes([raw[l4_start + 2], raw[l4_start + 3]]);
                let udp_len = u16::from_be_bytes([raw[l4_start + 4], raw[l4_start + 5]]) as usize;
                *src_port = Some(sp);
                *dst_port = Some(dp);
                *stream_key = Some(canonical_stream_key("udp", src_ip, sp, dst_ip, dp));
                let l7_start = l4_start + 8;
                let l7_end = (l4_start + udp_len.max(8)).min(l4_end);
                let payload_len = l7_end.saturating_sub(l7_start);
                if payload_len > 0 {
                    *payload_range = Some((l7_start, l7_end));
                }
                *info = format!("{sp} → {dp} Len={payload_len}");
                if build_layers {
                    layers.push(SharkLayer {
                        name: format!(
                            "User Datagram Protocol, Src Port: {sp}, Dst Port: {dp}, Len: {payload_len}"
                        ),
                        proto_key: "udp".into(),
                        start_byte: l4_start,
                        end_byte: l7_start,
                        fields: vec![
                            SharkField {
                                label: "Source Port".into(),
                                value: sp.to_string(),
                                start_byte: l4_start,
                                end_byte: l4_start + 2,
                            },
                            SharkField {
                                label: "Destination Port".into(),
                                value: dp.to_string(),
                                start_byte: l4_start + 2,
                                end_byte: l4_start + 4,
                            },
                            SharkField {
                                label: "Length".into(),
                                value: udp_len.to_string(),
                                start_byte: l4_start + 4,
                                end_byte: l4_start + 6,
                            },
                        ],
                    });
                }
                if payload_len > 0 {
                    dissect_udp_l7(
                        raw,
                        l7_start,
                        l7_end,
                        sp,
                        dp,
                        protocol,
                        info,
                        expert,
                        dns_query,
                        build_layers,
                        layers,
                    );
                }
            }
        }
        other => {
            *protocol = ip_proto_name(other).to_string();
            *info = format!("IP Protocol {other} ({} bytes)", l4_end.saturating_sub(l4_start));
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn dissect_tcp_l7(
    raw: &[u8],
    start: usize,
    end: usize,
    sp: u16,
    dp: u16,
    protocol: &mut String,
    info: &mut String,
    expert: &mut Option<String>,
    tls_sni: &mut Option<String>,
    dns_query: &mut Option<String>,
    build_layers: bool,
    layers: &mut Vec<SharkLayer>,
) {
    let payload = &raw[start..end];
    if payload.is_empty() {
        return;
    }

    // 1. TLS Record detection (Handshake 0x16, Alert 0x15, ChangeCipherSpec 0x14, AppData 0x17)
    if payload.len() >= 5
        && matches!(payload[0], 0x14..=0x17)
        && payload[1] == 0x03
        && payload[2] <= 0x04
    {
        if let Some((tls_proto, tls_info, sni_opt, layer_opt)) =
            dissect_tls(raw, start, end, build_layers)
        {
            *protocol = tls_proto;
            if expert.is_none() {
                *info = tls_info;
            } else {
                *info = format!("{info} | {tls_info}");
            }
            if sni_opt.is_some() {
                *tls_sni = sni_opt;
            }
            if let Some(layer) = layer_opt {
                layers.push(layer);
            }
            return;
        }
    }

    // 2. HTTP/1.x detection
    if is_http_payload(payload) {
        *protocol = "HTTP".into();
        let text = String::from_utf8_lossy(payload);
        let first_line = text.lines().next().unwrap_or("").trim().to_string();
        let host_hdr = text
            .lines()
            .find(|l| l.to_ascii_lowercase().starts_with("host:"))
            .map(|l| l[5..].trim().to_string());
        let http_summary = if let Some(h) = &host_hdr {
            format!("{first_line} (Host: {h})")
        } else {
            first_line.clone()
        };
        if expert.is_none() {
            *info = http_summary;
        }
        if build_layers {
            let mut fields = vec![SharkField {
                label: "Start Line".into(),
                value: first_line,
                start_byte: start,
                end_byte: end.min(start + 128),
            }];
            for line in text.lines().skip(1).take(12) {
                let trimmed = line.trim();
                if trimmed.is_empty() {
                    break;
                }
                if let Some((k, v)) = trimmed.split_once(':') {
                    fields.push(SharkField {
                        label: k.trim().to_string(),
                        value: v.trim().to_string(),
                        start_byte: start,
                        end_byte: end,
                    });
                }
            }
            layers.push(SharkLayer {
                name: "Hypertext Transfer Protocol (HTTP/1.x)".into(),
                proto_key: "http".into(),
                start_byte: start,
                end_byte: end,
                fields,
            });
        }
        return;
    }

    // 3. SSH banner / port 22
    if payload.starts_with(b"SSH-") || sp == 22 || dp == 22 {
        *protocol = "SSH".into();
        if payload.starts_with(b"SSH-") {
            let banner = String::from_utf8_lossy(payload)
                .lines()
                .next()
                .unwrap_or("SSH")
                .trim()
                .to_string();
            if expert.is_none() {
                *info = format!("Protocol: {banner}");
            }
            if build_layers {
                layers.push(SharkLayer {
                    name: format!("SSH Protocol ({banner})"),
                    proto_key: "ssh".into(),
                    start_byte: start,
                    end_byte: end,
                    fields: vec![SharkField {
                        label: "Version Banner".into(),
                        value: banner,
                        start_byte: start,
                        end_byte: end,
                    }],
                });
            }
            return;
        }
    }

    // 4. DNS over TCP (2-byte length prefix)
    if (sp == 53 || dp == 53) && payload.len() > 14 {
        let tcp_dns_len = u16::from_be_bytes([payload[0], payload[1]]) as usize;
        if tcp_dns_len >= 12 && tcp_dns_len <= payload.len() - 2 {
            if let Some((d_info, d_q, d_err, d_layer)) =
                dissect_dns(raw, start + 2, start + 2 + tcp_dns_len, build_layers)
            {
                *protocol = "DNS".into();
                *info = d_info;
                *dns_query = d_q;
                if d_err && expert.is_none() {
                    *expert = Some("dns_error".into());
                }
                if let Some(layer) = d_layer {
                    layers.push(layer);
                }
                return;
            }
        }
    }

    // 5. Telnet (port 23)
    if sp == 23 || dp == 23 {
        *protocol = "TELNET".into();
        let preview = format_printable_preview(payload, 80);
        if expert.is_none() && !preview.trim().is_empty() {
            *info = format!("Telnet Data: {}", preview.trim());
        }
        if build_layers {
            layers.push(SharkLayer {
                name: format!("Telnet ({} bytes)", payload.len()),
                proto_key: "telnet".into(),
                start_byte: start,
                end_byte: end,
                fields: vec![SharkField {
                    label: "Data Preview".into(),
                    value: preview,
                    start_byte: start,
                    end_byte: end,
                }],
            });
        }
        return;
    }

    if build_layers {
        layers.push(SharkLayer {
            name: format!("TCP Payload ({} bytes)", payload.len()),
            proto_key: "payload".into(),
            start_byte: start,
            end_byte: end,
            fields: vec![SharkField {
                label: "Preview".into(),
                value: format_printable_preview(payload, 120),
                start_byte: start,
                end_byte: end,
            }],
        });
    }
}

#[allow(clippy::too_many_arguments)]
fn dissect_udp_l7(
    raw: &[u8],
    start: usize,
    end: usize,
    sp: u16,
    dp: u16,
    protocol: &mut String,
    info: &mut String,
    expert: &mut Option<String>,
    dns_query: &mut Option<String>,
    build_layers: bool,
    layers: &mut Vec<SharkLayer>,
) {
    let payload = &raw[start..end];
    if payload.is_empty() {
        return;
    }

    // 1. DNS / mDNS
    if sp == 53 || dp == 53 || sp == 5353 || dp == 5353 {
        if let Some((d_info, d_q, d_err, d_layer)) = dissect_dns(raw, start, end, build_layers) {
            *protocol = if sp == 5353 || dp == 5353 {
                "MDNS".into()
            } else {
                "DNS".into()
            };
            *info = d_info;
            *dns_query = d_q;
            if d_err && expert.is_none() {
                *expert = Some("dns_error".into());
            }
            if let Some(layer) = d_layer {
                layers.push(layer);
            }
            return;
        }
    }

    // 2. DHCP (ports 67 / 68)
    if (sp == 67 || dp == 67 || sp == 68 || dp == 68) && payload.len() >= 240 {
        if let Some((dhcp_info, dhcp_layer)) = dissect_dhcp(raw, start, end, build_layers) {
            *protocol = "DHCP".into();
            *info = dhcp_info;
            if let Some(layer) = dhcp_layer {
                layers.push(layer);
            }
            return;
        }
    }

    // 3. SNMP (ports 161 / 162)
    if (sp == 161 || dp == 161 || sp == 162 || dp == 162) && payload.first() == Some(&0x30) {
        *protocol = "SNMP".into();
        let (snmp_info, snmp_layer) = dissect_snmp_brief(raw, start, end, build_layers);
        *info = snmp_info;
        if let Some(layer) = snmp_layer {
            layers.push(layer);
        }
        return;
    }

    // 4. Syslog (port 514)
    if sp == 514 || dp == 514 {
        *protocol = "SYSLOG".into();
        let msg = format_printable_preview(payload, 140);
        *info = msg.clone();
        if build_layers {
            layers.push(SharkLayer {
                name: "Syslog Message".into(),
                proto_key: "syslog".into(),
                start_byte: start,
                end_byte: end,
                fields: vec![SharkField {
                    label: "Message".into(),
                    value: msg,
                    start_byte: start,
                    end_byte: end,
                }],
            });
        }
        return;
    }

    // 5. QUIC heuristic (UDP 443)
    if (sp == 443 || dp == 443) && (payload[0] & 0x40) != 0 {
        *protocol = "QUIC".into();
        let is_long = (payload[0] & 0x80) != 0;
        *info = if is_long {
            format!("QUIC Long Header ({} bytes)", payload.len())
        } else {
            format!("QUIC Protected Payload ({} bytes)", payload.len())
        };
    }

    if build_layers {
        layers.push(SharkLayer {
            name: format!("UDP Payload ({} bytes)", payload.len()),
            proto_key: "payload".into(),
            start_byte: start,
            end_byte: end,
            fields: vec![SharkField {
                label: "Preview".into(),
                value: format_printable_preview(payload, 120),
                start_byte: start,
                end_byte: end,
            }],
        });
    }
}

// =============================================================================
// L2/L7 Specific Dissectors (LLDP, TLS SNI, DNS, DHCP, SNMP)
// =============================================================================

fn dissect_lldp(raw: &[u8], start: usize, build_layers: bool) -> (String, Option<SharkLayer>) {
    let mut pos = start;
    let mut sys_name = String::new();
    let mut port_id = String::new();
    let mut mgmt_ip = String::new();
    let mut fields = Vec::new();

    while pos + 2 <= raw.len() {
        let hdr = u16::from_be_bytes([raw[pos], raw[pos + 1]]);
        let tlv_type = hdr >> 9;
        let tlv_len = (hdr & 0x01FF) as usize;
        let val_start = pos + 2;
        let val_end = (val_start + tlv_len).min(raw.len());
        if tlv_type == 0 {
            break;
        }
        let val = &raw[val_start..val_end];
        match tlv_type {
            1 => {
                let s = if val.len() >= 7 && val[0] == 4 {
                    fmt_mac(&val[1..7])
                } else if val.len() > 1 {
                    format_printable_preview(&val[1..], 64)
                } else {
                    String::new()
                };
                if build_layers {
                    fields.push(SharkField {
                        label: "Chassis ID".into(),
                        value: s,
                        start_byte: pos,
                        end_byte: val_end,
                    });
                }
            }
            2 => {
                let s = if val.len() >= 7 && val[0] == 3 {
                    fmt_mac(&val[1..7])
                } else if val.len() > 1 {
                    format_printable_preview(&val[1..], 64)
                } else {
                    String::new()
                };
                port_id = s.clone();
                if build_layers {
                    fields.push(SharkField {
                        label: "Port ID".into(),
                        value: s,
                        start_byte: pos,
                        end_byte: val_end,
                    });
                }
            }
            3 if val.len() >= 2 => {
                let ttl = u16::from_be_bytes([val[0], val[1]]);
                if build_layers {
                    fields.push(SharkField {
                        label: "Time To Live".into(),
                        value: format!("{ttl} sec"),
                        start_byte: pos,
                        end_byte: val_end,
                    });
                }
            }
            4 => {
                let s = format_printable_preview(val, 96);
                if build_layers {
                    fields.push(SharkField {
                        label: "Port Description".into(),
                        value: s,
                        start_byte: pos,
                        end_byte: val_end,
                    });
                }
            }
            5 => {
                let s = format_printable_preview(val, 96);
                sys_name = s.clone();
                if build_layers {
                    fields.push(SharkField {
                        label: "System Name".into(),
                        value: s,
                        start_byte: pos,
                        end_byte: val_end,
                    });
                }
            }
            6 => {
                let s = format_printable_preview(val, 160);
                if build_layers {
                    fields.push(SharkField {
                        label: "System Description".into(),
                        value: s,
                        start_byte: pos,
                        end_byte: val_end,
                    });
                }
            }
            8 if val.len() >= 6 && val[0] == 5 && val[1] == 1 => {
                let ip = Ipv4Addr::new(val[2], val[3], val[4], val[5]);
                mgmt_ip = ip.to_string();
                if build_layers {
                    fields.push(SharkField {
                        label: "Management Address".into(),
                        value: mgmt_ip.clone(),
                        start_byte: pos,
                        end_byte: val_end,
                    });
                }
            }
            _ => {}
        }
        pos = val_end;
    }

    let mut parts = Vec::new();
    if !sys_name.is_empty() {
        parts.push(format!("Switch={sys_name}"));
    }
    if !port_id.is_empty() {
        parts.push(format!("Port={port_id}"));
    }
    if !mgmt_ip.is_empty() {
        parts.push(format!("Mgmt={mgmt_ip}"));
    }
    let info = if parts.is_empty() {
        "LLDP Discovery Frame".to_string()
    } else {
        parts.join("  ")
    };

    let layer = if build_layers {
        Some(SharkLayer {
            name: format!("Link Layer Discovery Protocol ({info})"),
            proto_key: "lldp".into(),
            start_byte: start,
            end_byte: raw.len(),
            fields,
        })
    } else {
        None
    };

    (info, layer)
}

fn dissect_tls(
    raw: &[u8],
    start: usize,
    end: usize,
    build_layers: bool,
) -> Option<(String, String, Option<String>, Option<SharkLayer>)> {
    let p = &raw[start..end];
    if p.len() < 5 {
        return None;
    }
    let content_type = p[0];
    let rec_ver = u16::from_be_bytes([p[1], p[2]]);
    let rec_len = u16::from_be_bytes([p[3], p[4]]) as usize;
    if rec_len == 0 || rec_len > 18_432 {
        return None;
    }
    let rec_ver_str = tls_version_name(rec_ver);
    let mut fields = Vec::new();
    if build_layers {
        fields.push(SharkField {
            label: "Record Layer Version".into(),
            value: rec_ver_str.to_string(),
            start_byte: start + 1,
            end_byte: start + 3,
        });
        fields.push(SharkField {
            label: "Record Length".into(),
            value: format!("{rec_len} bytes"),
            start_byte: start + 3,
            end_byte: start + 5,
        });
    }

    if content_type == 0x16 && p.len() >= 9 {
        let hs_type = p[5];
        let hs_name = match hs_type {
            1 => "Client Hello",
            2 => "Server Hello",
            11 => "Certificate",
            12 => "Server Key Exchange",
            14 => "Server Hello Done",
            16 => "Client Key Exchange",
            20 => "Finished",
            _ => "Handshake",
        };
        let mut sni: Option<String> = None;
        let mut alpn_list: Vec<String> = Vec::new();
        let mut negotiated_ver = rec_ver_str.to_string();

        // Parse ClientHello / ServerHello extensions for SNI (0x0000), ALPN (0x0010), SupportedVersions (0x002b)
        if matches!(hs_type, 1 | 2) && p.len() >= 43 {
            let body_ver = u16::from_be_bytes([p[9], p[10]]);
            negotiated_ver = tls_version_name(body_ver).to_string();
            let mut idx = 5 + 4 + 2 + 32; // record(5) + hs_hdr(4) + ver(2) + random(32)
            if idx < p.len() {
                let sid_len = p[idx] as usize;
                idx += 1 + sid_len;
            }
            if hs_type == 1 {
                if idx + 2 <= p.len() {
                    let cs_len = u16::from_be_bytes([p[idx], p[idx + 1]]) as usize;
                    idx += 2 + cs_len;
                }
                if idx < p.len() {
                    let comp_len = p[idx] as usize;
                    idx += 1 + comp_len;
                }
            } else {
                // ServerHello: 2 bytes cipher suite + 1 byte compression
                idx += 3;
            }
            if idx + 2 <= p.len() {
                let ext_total = u16::from_be_bytes([p[idx], p[idx + 1]]) as usize;
                idx += 2;
                let ext_end = (idx + ext_total).min(p.len());
                while idx + 4 <= ext_end {
                    let ext_type = u16::from_be_bytes([p[idx], p[idx + 1]]);
                    let ext_len = u16::from_be_bytes([p[idx + 2], p[idx + 3]]) as usize;
                    let val_start = idx + 4;
                    let val_end = (val_start + ext_len).min(ext_end);
                    match ext_type {
                        0x0000 => {
                            // Server Name Indication (SNI)
                            if val_start + 5 <= val_end && p[val_start + 2] == 0 {
                                let name_len =
                                    u16::from_be_bytes([p[val_start + 3], p[val_start + 4]])
                                        as usize;
                                let ns = val_start + 5;
                                let ne = (ns + name_len).min(val_end);
                                if let Ok(host) = std::str::from_utf8(&p[ns..ne]) {
                                    sni = Some(host.to_string());
                                    if build_layers {
                                        fields.push(SharkField {
                                            label: "Server Name (SNI)".into(),
                                            value: host.to_string(),
                                            start_byte: start + ns,
                                            end_byte: start + ne,
                                        });
                                    }
                                }
                            }
                        }
                        0x0010 => {
                            // ALPN
                            if val_start + 2 <= val_end {
                                let mut ap = val_start + 2;
                                while ap < val_end {
                                    let l = p[ap] as usize;
                                    ap += 1;
                                    if ap + l <= val_end {
                                        if let Ok(proto_s) = std::str::from_utf8(&p[ap..ap + l]) {
                                            alpn_list.push(proto_s.to_string());
                                        }
                                    }
                                    ap += l;
                                }
                                if build_layers && !alpn_list.is_empty() {
                                    fields.push(SharkField {
                                        label: "ALPN Protocols".into(),
                                        value: alpn_list.join(", "),
                                        start_byte: start + val_start,
                                        end_byte: start + val_end,
                                    });
                                }
                            }
                        }
                        0x002B => {
                            // Supported Versions
                            let ext_slice = &p[val_start..val_end];
                            if ext_slice.windows(2).any(|w| w == [0x03, 0x04]) {
                                negotiated_ver = "TLSv1.3".to_string();
                            }
                        }
                        _ => {}
                    }
                    idx = val_end;
                }
            }
        }

        let mut detail_parts = vec![hs_name.to_string()];
        if let Some(ref host) = sni {
            detail_parts.push(format!("SNI={host}"));
        }
        if !alpn_list.is_empty() {
            detail_parts.push(format!("ALPN={}", alpn_list.join("/")));
        }
        let summary = detail_parts.join("  ");
        let layer = if build_layers {
            fields.insert(
                0,
                SharkField {
                    label: "Handshake Type".into(),
                    value: hs_name.to_string(),
                    start_byte: start + 5,
                    end_byte: start + 6,
                },
            );
            Some(SharkLayer {
                name: format!("Transport Layer Security ({negotiated_ver} · {summary})"),
                proto_key: "tls".into(),
                start_byte: start,
                end_byte: end,
                fields,
            })
        } else {
            None
        };
        return Some((negotiated_ver, summary, sni, layer));
    }

    let ctype_name = match content_type {
        0x14 => "Change Cipher Spec",
        0x15 => "Encrypted Alert",
        0x17 => "Application Data",
        _ => "TLS Record",
    };
    let layer = if build_layers {
        Some(SharkLayer {
            name: format!("Transport Layer Security ({rec_ver_str} · {ctype_name})"),
            proto_key: "tls".into(),
            start_byte: start,
            end_byte: end,
            fields,
        })
    } else {
        None
    };
    Some((
        rec_ver_str.to_string(),
        format!("{ctype_name} ({rec_len} bytes)"),
        None,
        layer,
    ))
}

fn dissect_dns(
    raw: &[u8],
    start: usize,
    end: usize,
    build_layers: bool,
) -> Option<(String, Option<String>, bool, Option<SharkLayer>)> {
    let p = &raw[start..end];
    if p.len() < 12 {
        return None;
    }
    let txid = u16::from_be_bytes([p[0], p[1]]);
    let flags = u16::from_be_bytes([p[2], p[3]]);
    let is_resp = (flags & 0x8000) != 0;
    let rcode = (flags & 0x000F) as u8;
    let qdcount = u16::from_be_bytes([p[4], p[5]]) as usize;
    let ancount = u16::from_be_bytes([p[6], p[7]]) as usize;

    let mut pos = 12usize;
    let mut first_qname: Option<String> = None;
    let mut first_qtype: u16 = 0;
    let mut fields = Vec::new();

    if build_layers {
        fields.push(SharkField {
            label: "Transaction ID".into(),
            value: format!("0x{txid:04x}"),
            start_byte: start,
            end_byte: start + 2,
        });
        fields.push(SharkField {
            label: "Type / RCODE".into(),
            value: format!(
                "{} / {}",
                if is_resp { "Response" } else { "Query" },
                dns_rcode_name(rcode)
            ),
            start_byte: start + 2,
            end_byte: start + 4,
        });
    }

    for _ in 0..qdcount.min(4) {
        let q_start = pos;
        let (name, next_pos) = decode_dns_name(p, pos)?;
        pos = next_pos;
        if pos + 4 > p.len() {
            break;
        }
        let qtype = u16::from_be_bytes([p[pos], p[pos + 1]]);
        pos += 4;
        if first_qname.is_none() {
            first_qname = Some(name.clone());
            first_qtype = qtype;
        }
        if build_layers {
            fields.push(SharkField {
                label: "Query".into(),
                value: format!("{name} ({})", dns_type_name(qtype)),
                start_byte: start + q_start,
                end_byte: start + pos,
            });
        }
    }

    let mut answers_summary = Vec::new();
    for _ in 0..ancount.min(8) {
        let a_start = pos;
        let (aname, next_pos) = match decode_dns_name(p, pos) {
            Some(v) => v,
            None => break,
        };
        pos = next_pos;
        if pos + 10 > p.len() {
            break;
        }
        let atype = u16::from_be_bytes([p[pos], p[pos + 1]]);
        let ttl = read_be_u32(p, pos + 4).unwrap_or(0);
        let rdlen = u16::from_be_bytes([p[pos + 8], p[pos + 9]]) as usize;
        pos += 10;
        if pos + rdlen > p.len() {
            break;
        }
        let rdata = &p[pos..pos + rdlen];
        let val = match atype {
            1 if rdlen == 4 => Ipv4Addr::new(rdata[0], rdata[1], rdata[2], rdata[3]).to_string(),
            28 if rdlen == 16 => {
                let mut b = [0u8; 16];
                b.copy_from_slice(rdata);
                Ipv6Addr::from(b).to_string()
            }
            2 | 5 | 12 => decode_dns_name(p, pos)
                .map(|(n, _)| n)
                .unwrap_or_else(|| format!("{rdlen} bytes")),
            16 if rdlen > 1 => {
                let tlen = (rdata[0] as usize).min(rdlen - 1);
                format_printable_preview(&rdata[1..1 + tlen], 80)
            }
            _ => format!("{} ({rdlen}B)", dns_type_name(atype)),
        };
        if answers_summary.len() < 3 {
            answers_summary.push(format!("{} {val}", dns_type_name(atype)));
        }
        let a_end = pos + rdlen;
        if build_layers {
            fields.push(SharkField {
                label: format!("Answer ({})", dns_type_name(atype)),
                value: format!("{aname} → {val} (TTL {ttl}s)"),
                start_byte: start + a_start,
                end_byte: start + a_end,
            });
        }
        pos = a_end;
    }

    let q_disp = first_qname.as_deref().unwrap_or("<root>");
    let is_err = is_resp && rcode != 0;
    let info = if is_resp {
        if rcode != 0 {
            format!(
                "Response 0x{txid:04x} {} {} {q_disp}",
                dns_rcode_name(rcode),
                dns_type_name(first_qtype)
            )
        } else if answers_summary.is_empty() {
            format!("Response 0x{txid:04x} NOERROR {q_disp} (0 answers)")
        } else {
            format!(
                "Response 0x{txid:04x} {q_disp} → {}",
                answers_summary.join(", ")
            )
        }
    } else {
        format!(
            "Standard query 0x{txid:04x} {} {q_disp}",
            dns_type_name(first_qtype)
        )
    };

    let layer = if build_layers {
        Some(SharkLayer {
            name: format!("Domain Name System ({})", if is_resp { "response" } else { "query" }),
            proto_key: "dns".into(),
            start_byte: start,
            end_byte: end,
            fields,
        })
    } else {
        None
    };

    Some((info, first_qname, is_err, layer))
}

fn decode_dns_name(buf: &[u8], start: usize) -> Option<(String, usize)> {
    let mut labels = Vec::new();
    let mut pos = start;
    let mut end_pos = None;
    let mut jumps = 0u8;

    loop {
        if pos >= buf.len() {
            return None;
        }
        let len = buf[pos];
        if len == 0 {
            if end_pos.is_none() {
                end_pos = Some(pos + 1);
            }
            break;
        }
        if (len & 0xC0) == 0xC0 {
            if pos + 1 >= buf.len() {
                return None;
            }
            if end_pos.is_none() {
                end_pos = Some(pos + 2);
            }
            let ptr = (((len & 0x3F) as usize) << 8) | (buf[pos + 1] as usize);
            jumps += 1;
            if jumps > 16 || ptr >= buf.len() {
                return None;
            }
            pos = ptr;
            continue;
        }
        let l = len as usize;
        pos += 1;
        if pos + l > buf.len() {
            return None;
        }
        labels.push(String::from_utf8_lossy(&buf[pos..pos + l]).into_owned());
        pos += l;
    }

    Some((labels.join("."), end_pos.unwrap_or(pos)))
}

fn dissect_dhcp(
    raw: &[u8],
    start: usize,
    end: usize,
    build_layers: bool,
) -> Option<(String, Option<SharkLayer>)> {
    let p = &raw[start..end];
    if p.len() < 240 || p[236..240] != [99, 130, 83, 99] {
        return None;
    }
    let xid = read_be_u32(p, 4).unwrap_or(0);
    let yiaddr = Ipv4Addr::new(p[16], p[17], p[18], p[19]);
    let chaddr = fmt_mac(&p[28..34]);

    let mut msg_type = "DHCP Message".to_string();
    let mut server_id: Option<String> = None;
    let mut router: Option<String> = None;
    let mut dns_list: Vec<String> = Vec::new();
    let mut hostname: Option<String> = None;
    let mut fields = Vec::new();

    if build_layers {
        fields.push(SharkField {
            label: "Transaction ID".into(),
            value: format!("0x{xid:08x}"),
            start_byte: start + 4,
            end_byte: start + 8,
        });
        fields.push(SharkField {
            label: "Client MAC".into(),
            value: chaddr.clone(),
            start_byte: start + 28,
            end_byte: start + 34,
        });
        if yiaddr != Ipv4Addr::UNSPECIFIED {
            fields.push(SharkField {
                label: "Your (Client) IP".into(),
                value: yiaddr.to_string(),
                start_byte: start + 16,
                end_byte: start + 20,
            });
        }
    }

    let mut idx = 240usize;
    while idx < p.len() {
        let code = p[idx];
        if code == 255 {
            break;
        }
        if code == 0 {
            idx += 1;
            continue;
        }
        if idx + 1 >= p.len() {
            break;
        }
        let olen = p[idx + 1] as usize;
        let vs = idx + 2;
        let ve = (vs + olen).min(p.len());
        let val = &p[vs..ve];
        match code {
            53 if !val.is_empty() => {
                msg_type = match val[0] {
                    1 => "DHCP Discover",
                    2 => "DHCP Offer",
                    3 => "DHCP Request",
                    4 => "DHCP Decline",
                    5 => "DHCP ACK",
                    6 => "DHCP NAK",
                    7 => "DHCP Release",
                    8 => "DHCP Inform",
                    _ => "DHCP Message",
                }
                .to_string();
                if build_layers {
                    fields.push(SharkField {
                        label: "Option 53 (Message Type)".into(),
                        value: msg_type.clone(),
                        start_byte: start + idx,
                        end_byte: start + ve,
                    });
                }
            }
            54 if val.len() == 4 => {
                let ip = Ipv4Addr::new(val[0], val[1], val[2], val[3]).to_string();
                server_id = Some(ip.clone());
                if build_layers {
                    fields.push(SharkField {
                        label: "Option 54 (DHCP Server ID)".into(),
                        value: ip,
                        start_byte: start + idx,
                        end_byte: start + ve,
                    });
                }
            }
            3 if val.len() >= 4 => {
                let ip = Ipv4Addr::new(val[0], val[1], val[2], val[3]).to_string();
                router = Some(ip.clone());
                if build_layers {
                    fields.push(SharkField {
                        label: "Option 3 (Router)".into(),
                        value: ip,
                        start_byte: start + idx,
                        end_byte: start + ve,
                    });
                }
            }
            6 if val.len() >= 4 => {
                for c in val.as_chunks::<4>().0 {
                    dns_list.push(Ipv4Addr::new(c[0], c[1], c[2], c[3]).to_string());
                }
                if build_layers {
                    fields.push(SharkField {
                        label: "Option 6 (DNS Servers)".into(),
                        value: dns_list.join(", "),
                        start_byte: start + idx,
                        end_byte: start + ve,
                    });
                }
            }
            12 if !val.is_empty() => {
                let h = format_printable_preview(val, 64);
                hostname = Some(h.clone());
                if build_layers {
                    fields.push(SharkField {
                        label: "Option 12 (Host Name)".into(),
                        value: h,
                        start_byte: start + idx,
                        end_byte: start + ve,
                    });
                }
            }
            _ => {}
        }
        idx = ve;
    }

    let mut info = format!("{msg_type} - XID 0x{xid:08x}");
    if yiaddr != Ipv4Addr::UNSPECIFIED {
        info.push_str(&format!("  Offer/IP={yiaddr}"));
    }
    if let Some(srv) = server_id {
        info.push_str(&format!("  Server={srv}"));
    }
    if let Some(r) = router {
        info.push_str(&format!("  GW={r}"));
    }
    if let Some(h) = hostname {
        info.push_str(&format!("  Host={h}"));
    }

    let layer = if build_layers {
        Some(SharkLayer {
            name: format!("Dynamic Host Configuration Protocol ({msg_type})"),
            proto_key: "dhcp".into(),
            start_byte: start,
            end_byte: end,
            fields,
        })
    } else {
        None
    };

    Some((info, layer))
}

fn dissect_snmp_brief(
    raw: &[u8],
    start: usize,
    end: usize,
    build_layers: bool,
) -> (String, Option<SharkLayer>) {
    let p = &raw[start..end];
    let mut ver_str = "SNMP".to_string();
    let mut community = String::new();
    let mut pdu_str = "PDU".to_string();

    // Very lightweight ASN.1 BER peek: 0x30 len [0x02 0x01 ver] [0x04 len community] [0xA0..0xA7 PDU]
    if p.len() >= 10 && p[0] == 0x30 {
        let mut idx = if (p[1] & 0x80) != 0 {
            2 + ((p[1] & 0x7F) as usize)
        } else {
            2
        };
        if idx + 3 <= p.len() && p[idx] == 0x02 && p[idx + 1] == 0x01 {
            ver_str = match p[idx + 2] {
                0 => "SNMPv1",
                1 => "SNMPv2c",
                3 => "SNMPv3",
                _ => "SNMP",
            }
            .to_string();
            idx += 3;
        }
        if idx + 2 <= p.len() && p[idx] == 0x04 {
            let clen = p[idx + 1] as usize;
            if idx + 2 + clen <= p.len() {
                community = format_printable_preview(&p[idx + 2..idx + 2 + clen], 32);
                idx += 2 + clen;
            }
        }
        if idx < p.len() {
            pdu_str = match p[idx] {
                0xA0 => "GetRequest",
                0xA1 => "GetNextRequest",
                0xA2 => "GetResponse",
                0xA3 => "SetRequest",
                0xA4 => "Trap(v1)",
                0xA5 => "GetBulkRequest",
                0xA7 => "Trap(v2)",
                _ => "PDU",
            }
            .to_string();
        }
    }

    let info = if community.is_empty() {
        format!("{ver_str} {pdu_str} ({} bytes)", p.len())
    } else {
        format!("{ver_str} {pdu_str} community={community}")
    };

    let layer = if build_layers {
        Some(SharkLayer {
            name: format!("Simple Network Management Protocol ({ver_str})"),
            proto_key: "snmp".into(),
            start_byte: start,
            end_byte: end,
            fields: vec![
                SharkField {
                    label: "Version".into(),
                    value: ver_str,
                    start_byte: start,
                    end_byte: end.min(start + 8),
                },
                SharkField {
                    label: "PDU Type".into(),
                    value: pdu_str,
                    start_byte: start,
                    end_byte: end,
                },
            ],
        })
    } else {
        None
    };
    (info, layer)
}

fn is_http_payload(p: &[u8]) -> bool {
    const PREFIXES: &[&[u8]] = &[
        b"GET ",
        b"POST ",
        b"PUT ",
        b"DELETE ",
        b"HEAD ",
        b"OPTIONS ",
        b"PATCH ",
        b"CONNECT ",
        b"HTTP/1.",
    ];
    PREFIXES.iter().any(|pfx| p.starts_with(pfx))
}

fn format_tcp_flags(flags: u8) -> String {
    let mut parts = Vec::new();
    if (flags & 0x02) != 0 {
        parts.push("SYN");
    }
    if (flags & 0x10) != 0 {
        parts.push("ACK");
    }
    if (flags & 0x08) != 0 {
        parts.push("PSH");
    }
    if (flags & 0x01) != 0 {
        parts.push("FIN");
    }
    if (flags & 0x04) != 0 {
        parts.push("RST");
    }
    if (flags & 0x20) != 0 {
        parts.push("URG");
    }
    if (flags & 0x40) != 0 {
        parts.push("ECE");
    }
    if (flags & 0x80) != 0 {
        parts.push("CWR");
    }
    if parts.is_empty() {
        "NONE".to_string()
    } else {
        parts.join(", ")
    }
}

fn parse_tcp_options_summary(opts: &[u8]) -> String {
    let mut out = Vec::new();
    let mut i = 0;
    while i < opts.len() {
        match opts[i] {
            0 => break,
            1 => {
                i += 1;
            }
            kind => {
                if i + 1 >= opts.len() {
                    break;
                }
                let len = opts[i + 1] as usize;
                if len < 2 || i + len > opts.len() {
                    break;
                }
                match kind {
                    2 if len == 4 => {
                        let mss = u16::from_be_bytes([opts[i + 2], opts[i + 3]]);
                        out.push(format!("MSS={mss}"));
                    }
                    3 if len == 3 => {
                        out.push(format!("WS={}", 1u32 << opts[i + 2].min(14)));
                    }
                    4 => out.push("SACK_PERM".into()),
                    8 if len == 10 => out.push("TS".into()),
                    _ => {}
                }
                i += len;
            }
        }
    }
    if out.is_empty() {
        format!("{} bytes", opts.len())
    } else {
        out.join(", ")
    }
}

fn link_type_name(dlt: u32) -> &'static str {
    match dlt {
        0 => "BSD/macOS Null Loopback (0)",
        1 => "Ethernet II (1)",
        12 | 101 => "Raw IP (101)",
        108 => "OpenBSD Loopback (108)",
        113 => "Linux Cooked SLL (113)",
        276 => "Linux Cooked SLL2 (276)",
        _ => "Unknown DLT",
    }
}

fn ethertype_name(et: u16) -> &'static str {
    match et {
        0x0800 => "IPv4",
        0x0806 => "ARP",
        0x8100 => "802.1Q VLAN",
        0x86DD => "IPv6",
        0x88A8 => "802.1ad QinQ",
        0x88CC => "LLDP",
        0x888E => "802.1X EAPOL",
        0x8863 | 0x8864 => "PPPoE",
        _ => "ETH",
    }
}

fn ip_proto_name(p: u8) -> &'static str {
    match p {
        1 => "ICMP",
        2 => "IGMP",
        6 => "TCP",
        17 => "UDP",
        41 => "IPv6-in-IPv4",
        47 => "GRE",
        50 => "ESP",
        58 => "ICMPv6",
        89 => "OSPF",
        112 => "VRRP",
        _ => "IP",
    }
}

fn tls_version_name(v: u16) -> &'static str {
    match v {
        0x0300 => "SSLv3",
        0x0301 => "TLSv1.0",
        0x0302 => "TLSv1.1",
        0x0303 => "TLSv1.2",
        0x0304 => "TLSv1.3",
        _ => "TLS",
    }
}

fn dns_type_name(t: u16) -> &'static str {
    match t {
        1 => "A",
        2 => "NS",
        5 => "CNAME",
        6 => "SOA",
        12 => "PTR",
        15 => "MX",
        16 => "TXT",
        28 => "AAAA",
        33 => "SRV",
        65 => "HTTPS",
        255 => "ANY",
        _ => "TYPE",
    }
}

fn dns_rcode_name(r: u8) -> &'static str {
    match r {
        0 => "NOERROR",
        1 => "FORMERR",
        2 => "SERVFAIL",
        3 => "NXDOMAIN",
        4 => "NOTIMP",
        5 => "REFUSED",
        _ => "ERR",
    }
}

// =============================================================================
// Pure Rust PCAP & PCAPNG Reader / Writer / Incremental Stream Parser
// =============================================================================

#[derive(Debug, Clone)]
pub struct RawCapturedFrame {
    pub link_type: u32,
    pub ts_ms: u64,
    pub orig_len: u32,
    pub data: Vec<u8>,
}

pub fn parse_capture_bytes(bytes: &[u8]) -> Result<(String, Vec<RawCapturedFrame>), String> {
    if bytes.len() < 24 {
        return Err("文件过短，不是有效的 .pcap 或 .pcapng 抓包文件".to_string());
    }
    let magic_be = u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]);
    if magic_be == 0x0A0D_0D0A {
        let frames = parse_pcapng(bytes)?;
        return Ok(("pcapng".to_string(), frames));
    }
    let frames = parse_classic_pcap(bytes)?;
    Ok(("pcap".to_string(), frames))
}

fn parse_classic_pcap(bytes: &[u8]) -> Result<Vec<RawCapturedFrame>, String> {
    if bytes.len() < 24 {
        return Err("PCAP 全局头部不完整".to_string());
    }
    let magic = [bytes[0], bytes[1], bytes[2], bytes[3]];
    let (little_endian, nano) = match magic {
        [0xD4, 0xC3, 0xB2, 0xA1] => (true, false),
        [0xA1, 0xB2, 0xC3, 0xD4] => (false, false),
        [0x4D, 0x3C, 0xB2, 0xA1] => (true, true),
        [0xA1, 0xB2, 0x3C, 0x4D] => (false, true),
        _ => {
            return Err("无法识别抓包文件魔数（仅支持标准 .pcap 与 .pcapng）".to_string());
        }
    };
    let read_u32 = |off: usize| -> u32 {
        let b = [bytes[off], bytes[off + 1], bytes[off + 2], bytes[off + 3]];
        if little_endian {
            u32::from_le_bytes(b)
        } else {
            u32::from_be_bytes(b)
        }
    };
    let link_type = read_u32(20) & 0x0FFF_FFFF;
    let mut pos = 24usize;
    let mut frames = Vec::new();
    while pos + 16 <= bytes.len() && frames.len() < MAX_SHARK_PACKETS {
        let ts_sec = read_u32(pos) as u64;
        let ts_sub = read_u32(pos + 4) as u64;
        let incl_len = read_u32(pos + 8) as usize;
        let orig_len = read_u32(pos + 12);
        pos += 16;
        if pos + incl_len > bytes.len() {
            break;
        }
        let ts_ms = ts_sec
            .saturating_mul(1000)
            .saturating_add(if nano { ts_sub / 1_000_000 } else { ts_sub / 1_000 });
        frames.push(RawCapturedFrame {
            link_type,
            ts_ms,
            orig_len,
            data: bytes[pos..pos + incl_len].to_vec(),
        });
        pos += incl_len;
    }
    Ok(frames)
}

fn parse_pcapng(bytes: &[u8]) -> Result<Vec<RawCapturedFrame>, String> {
    let mut pos = 0usize;
    let mut little_endian = true;
    // (link_type, ts_divisor_to_ms)
    let mut ifaces: Vec<(u32, f64)> = Vec::new();
    let mut frames = Vec::new();

    while pos + 12 <= bytes.len() && frames.len() < MAX_SHARK_PACKETS {
        let btype = u32::from_le_bytes([bytes[pos], bytes[pos + 1], bytes[pos + 2], bytes[pos + 3]]);
        if btype == 0x0A0D_0D0A {
            if pos + 16 > bytes.len() {
                break;
            }
            let bom =
                u32::from_le_bytes([bytes[pos + 8], bytes[pos + 9], bytes[pos + 10], bytes[pos + 11]]);
            little_endian = bom == 0x1A2B_3C4D;
            ifaces.clear();
        }
        let read_u32 = |off: usize| -> u32 {
            let b = [bytes[off], bytes[off + 1], bytes[off + 2], bytes[off + 3]];
            if little_endian {
                u32::from_le_bytes(b)
            } else {
                u32::from_be_bytes(b)
            }
        };
        let read_u16 = |off: usize| -> u16 {
            let b = [bytes[off], bytes[off + 1]];
            if little_endian {
                u16::from_le_bytes(b)
            } else {
                u16::from_be_bytes(b)
            }
        };

        let block_type = read_u32(pos);
        let block_len = read_u32(pos + 4) as usize;
        if block_len < 12 || pos + block_len > bytes.len() {
            break;
        }
        let body_start = pos + 8;
        let body_end = pos + block_len - 4;

        match block_type {
            0x0000_0001 => {
                // Interface Description Block (IDB)
                if body_start + 8 <= body_end {
                    let link_type = read_u16(body_start) as u32;
                    let mut ts_div = 1_000.0f64; // default 10^-6 s => divide by 1000 for ms
                    let mut opt_pos = body_start + 8;
                    while opt_pos + 4 <= body_end {
                        let ocode = read_u16(opt_pos);
                        let olen = read_u16(opt_pos + 2) as usize;
                        opt_pos += 4;
                        if ocode == 0 {
                            break;
                        }
                        if ocode == 9 && olen >= 1 && opt_pos < body_end {
                            let v = bytes[opt_pos];
                            if (v & 0x80) == 0 {
                                let pow10 = 10f64.powi(v as i32);
                                ts_div = pow10 / 1000.0;
                            } else {
                                let pow2 = 2f64.powi((v & 0x7F) as i32);
                                ts_div = pow2 / 1000.0;
                            }
                        }
                        let padded = (olen + 3) & !3;
                        opt_pos = opt_pos.saturating_add(padded);
                    }
                    ifaces.push((link_type, ts_div.max(1e-6)));
                }
            }
            0x0000_0006 => {
                // Enhanced Packet Block (EPB)
                if body_start + 20 <= body_end {
                    let iface_id = read_u32(body_start) as usize;
                    let ts_hi = read_u32(body_start + 4) as u64;
                    let ts_lo = read_u32(body_start + 8) as u64;
                    let cap_len = read_u32(body_start + 12) as usize;
                    let orig_len = read_u32(body_start + 16);
                    let data_start = body_start + 20;
                    if data_start + cap_len <= body_end {
                        let (link_type, ts_div) =
                            ifaces.get(iface_id).copied().unwrap_or((1, 1000.0));
                        let ts_ticks = (ts_hi << 32) | ts_lo;
                        let ts_ms = (ts_ticks as f64 / ts_div) as u64;
                        frames.push(RawCapturedFrame {
                            link_type,
                            ts_ms,
                            orig_len,
                            data: bytes[data_start..data_start + cap_len].to_vec(),
                        });
                    }
                }
            }
            0x0000_0003 => {
                // Simple Packet Block (SPB)
                if body_start + 4 <= body_end {
                    let orig_len = read_u32(body_start);
                    let data_start = body_start + 4;
                    let cap_len = (orig_len as usize).min(body_end - data_start);
                    let (link_type, _) = ifaces.first().copied().unwrap_or((1, 1000.0));
                    frames.push(RawCapturedFrame {
                        link_type,
                        ts_ms: now_ms(),
                        orig_len,
                        data: bytes[data_start..data_start + cap_len].to_vec(),
                    });
                }
            }
            _ => {}
        }

        pos += block_len;
    }

    Ok(frames)
}

pub fn encode_pcapng(frames: &[RawCapturedFrame]) -> Vec<u8> {
    let mut out = Vec::new();
    let link_type = frames.first().map(|f| f.link_type).unwrap_or(1) as u16;

    // 1. Section Header Block (SHB) — 28 bytes
    let shb_len: u32 = 28;
    out.extend_from_slice(&0x0A0D_0D0Au32.to_le_bytes());
    out.extend_from_slice(&shb_len.to_le_bytes());
    out.extend_from_slice(&0x1A2B_3C4Du32.to_le_bytes());
    out.extend_from_slice(&1u16.to_le_bytes()); // major
    out.extend_from_slice(&0u16.to_le_bytes()); // minor
    out.extend_from_slice(&(-1i64).to_le_bytes()); // section length unspecified
    out.extend_from_slice(&shb_len.to_le_bytes());

    // 2. Interface Description Block (IDB) — 20 bytes (default tsresol = 10^-6 s)
    let idb_len: u32 = 20;
    out.extend_from_slice(&0x0000_0001u32.to_le_bytes());
    out.extend_from_slice(&idb_len.to_le_bytes());
    out.extend_from_slice(&link_type.to_le_bytes());
    out.extend_from_slice(&0u16.to_le_bytes()); // reserved
    out.extend_from_slice(&65535u32.to_le_bytes()); // snaplen
    out.extend_from_slice(&idb_len.to_le_bytes());

    // 3. Enhanced Packet Blocks (EPB)
    for f in frames {
        let cap_len = f.data.len();
        let padded_len = (cap_len + 3) & !3;
        let block_len = (32 + padded_len) as u32;
        let ts_us = f.ts_ms.saturating_mul(1000);
        let ts_hi = (ts_us >> 32) as u32;
        let ts_lo = (ts_us & 0xFFFF_FFFF) as u32;

        out.extend_from_slice(&0x0000_0006u32.to_le_bytes());
        out.extend_from_slice(&block_len.to_le_bytes());
        out.extend_from_slice(&0u32.to_le_bytes()); // interface_id = 0
        out.extend_from_slice(&ts_hi.to_le_bytes());
        out.extend_from_slice(&ts_lo.to_le_bytes());
        out.extend_from_slice(&(cap_len as u32).to_le_bytes());
        out.extend_from_slice(&f.orig_len.to_le_bytes());
        out.extend_from_slice(&f.data);
        out.resize(out.len() + (padded_len - cap_len), 0);
        out.extend_from_slice(&block_len.to_le_bytes());
    }

    out
}

/// Incremental streaming parser for classic PCAP piped from remote `tcpdump -U -w -`.
struct PcapStreamReader {
    buf: Vec<u8>,
    header_parsed: bool,
    little_endian: bool,
    nano: bool,
    link_type: u32,
}

impl PcapStreamReader {
    fn new() -> Self {
        Self {
            buf: Vec::new(),
            header_parsed: false,
            little_endian: true,
            nano: false,
            link_type: 1,
        }
    }

    fn feed(&mut self, chunk: &[u8]) -> Result<Vec<RawCapturedFrame>, String> {
        self.buf.extend_from_slice(chunk);
        if !self.header_parsed {
            if self.buf.len() < 24 {
                return Ok(Vec::new());
            }
            let magic = [self.buf[0], self.buf[1], self.buf[2], self.buf[3]];
            let (le, nano) = match magic {
                [0xD4, 0xC3, 0xB2, 0xA1] => (true, false),
                [0xA1, 0xB2, 0xC3, 0xD4] => (false, false),
                [0x4D, 0x3C, 0xB2, 0xA1] => (true, true),
                [0xA1, 0xB2, 0x3C, 0x4D] => (false, true),
                _ => {
                    let preview = format_printable_preview(&self.buf, 120);
                    return Err(format!(
                        "远端 tcpdump 输出不是有效 PCAP 流（可能缺少权限或命令报错）：{preview}"
                    ));
                }
            };
            self.little_endian = le;
            self.nano = nano;
            let lt_bytes = [self.buf[20], self.buf[21], self.buf[22], self.buf[23]];
            self.link_type = (if le {
                u32::from_le_bytes(lt_bytes)
            } else {
                u32::from_be_bytes(lt_bytes)
            }) & 0x0FFF_FFFF;
            self.buf.drain(..24);
            self.header_parsed = true;
        }

        let mut frames = Vec::new();
        loop {
            if self.buf.len() < 16 {
                break;
            }
            let r32 = |b: &[u8], off: usize, le: bool| -> u32 {
                let a = [b[off], b[off + 1], b[off + 2], b[off + 3]];
                if le {
                    u32::from_le_bytes(a)
                } else {
                    u32::from_be_bytes(a)
                }
            };
            let ts_sec = r32(&self.buf, 0, self.little_endian) as u64;
            let ts_sub = r32(&self.buf, 4, self.little_endian) as u64;
            let incl_len = r32(&self.buf, 8, self.little_endian) as usize;
            let orig_len = r32(&self.buf, 12, self.little_endian);
            if incl_len > 262_144 {
                return Err(format!("PCAP 流单包长度异常 ({incl_len} bytes)"));
            }
            if self.buf.len() < 16 + incl_len {
                break;
            }
            let ts_ms = ts_sec.saturating_mul(1000).saturating_add(if self.nano {
                ts_sub / 1_000_000
            } else {
                ts_sub / 1_000
            });
            let data = self.buf[16..16 + incl_len].to_vec();
            self.buf.drain(..16 + incl_len);
            frames.push(RawCapturedFrame {
                link_type: self.link_type,
                ts_ms,
                orig_len,
                data,
            });
        }
        Ok(frames)
    }
}

// =============================================================================
// Dynamic Runtime Npcap / libpcap Loader (Desktop Only, Zero Link-Time Deps)
// =============================================================================

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
mod dyn_pcap {
    use super::*;
    use std::ffi::{c_char, c_int, c_uchar, c_uint, c_void, CStr, CString};

    const PCAP_ERRBUF_SIZE: usize = 256;
    const PCAP_IF_LOOPBACK: u32 = 0x0000_0001;
    const PCAP_IF_UP: u32 = 0x0000_0002;

    #[repr(C)]
    struct PcapAddr {
        next: *mut PcapAddr,
        addr: *mut c_void,
        netmask: *mut c_void,
        broadaddr: *mut c_void,
        dstaddr: *mut c_void,
    }

    #[repr(C)]
    struct PcapIf {
        next: *mut PcapIf,
        name: *mut c_char,
        description: *mut c_char,
        addresses: *mut PcapAddr,
        flags: u32,
    }

    #[cfg(target_os = "windows")]
    #[repr(C)]
    struct PcapTimeval {
        tv_sec: i32,
        tv_usec: i32,
    }

    #[cfg(target_os = "macos")]
    #[repr(C)]
    struct PcapTimeval {
        tv_sec: i64,
        tv_usec: i32,
    }

    #[cfg(target_os = "linux")]
    #[repr(C)]
    struct PcapTimeval {
        tv_sec: i64,
        tv_usec: i64,
    }

    #[repr(C)]
    struct PcapPkthdr {
        ts: PcapTimeval,
        caplen: u32,
        len: u32,
    }

    #[repr(C)]
    struct BpfProgram {
        bf_len: c_uint,
        bf_insns: *mut c_void,
    }

    type FnFindAllDevs =
        unsafe extern "C" fn(*mut *mut PcapIf, *mut c_char) -> c_int;
    type FnFreeAllDevs = unsafe extern "C" fn(*mut PcapIf);
    type FnLibVersion = unsafe extern "C" fn() -> *const c_char;
    type FnOpenLive = unsafe extern "C" fn(
        *const c_char,
        c_int,
        c_int,
        c_int,
        *mut c_char,
    ) -> *mut c_void;
    type FnDatalink = unsafe extern "C" fn(*mut c_void) -> c_int;
    type FnCompile = unsafe extern "C" fn(
        *mut c_void,
        *mut BpfProgram,
        *const c_char,
        c_int,
        u32,
    ) -> c_int;
    type FnSetFilter = unsafe extern "C" fn(*mut c_void, *mut BpfProgram) -> c_int;
    type FnFreeCode = unsafe extern "C" fn(*mut BpfProgram);
    type FnNextEx = unsafe extern "C" fn(
        *mut c_void,
        *mut *mut PcapPkthdr,
        *mut *const c_uchar,
    ) -> c_int;
    type FnClose = unsafe extern "C" fn(*mut c_void);
    type FnGetErr = unsafe extern "C" fn(*mut c_void) -> *const c_char;
    type FnSendPacket = unsafe extern "C" fn(*mut c_void, *const c_uchar, c_int) -> c_int;

    struct LoadedPcap {
        _lib: libloading::Library,
        #[cfg(target_os = "windows")]
        _dep_lib: Option<libloading::Library>,
        driver_name: String,
        version: Option<String>,
        findalldevs: FnFindAllDevs,
        freealldevs: FnFreeAllDevs,
        open_live: FnOpenLive,
        datalink: FnDatalink,
        compile: FnCompile,
        setfilter: FnSetFilter,
        freecode: FnFreeCode,
        next_ex: FnNextEx,
        close: FnClose,
        geterr: FnGetErr,
        sendpacket: Option<FnSendPacket>,
    }

    unsafe impl Send for LoadedPcap {}
    unsafe impl Sync for LoadedPcap {}

    static PCAP_LIB: OnceLock<Option<LoadedPcap>> = OnceLock::new();

    fn load_pcap() -> Option<&'static LoadedPcap> {
        PCAP_LIB
            .get_or_init(|| {
                #[cfg(target_os = "windows")]
                let loaded_candidates: Vec<(libloading::Library, Option<libloading::Library>, String)> = {
                    // LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR (0x100) | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS (0x1000)
                    // Ensures Npcap\wpcap.dll resolves Npcap\Packet.dll FIRST instead of an older
                    // WinPcap C:\Windows\System32\Packet.dll (which lacks PacketGetMonitorMode).
                    const WIN_DLL_LOAD_FLAGS: u32 =
                        libloading::os::windows::LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR
                            | libloading::os::windows::LOAD_LIBRARY_SEARCH_DEFAULT_DIRS;
                    const WIN_DEFAULT_DIRS_FLAGS: u32 =
                        libloading::os::windows::LOAD_LIBRARY_SEARCH_DEFAULT_DIRS;

                    let sys_root = std::env::var_os("SystemRoot")
                        .map(PathBuf::from)
                        .unwrap_or_else(|| PathBuf::from(r"C:\Windows"));
                    let npcap_dir = sys_root.join("System32").join("Npcap");
                    let npcap_wpcap = npcap_dir.join("wpcap.dll");
                    let npcap_packet = npcap_dir.join("Packet.dll");

                    let mut out = Vec::new();
                    if npcap_wpcap.is_file() && npcap_packet.is_file() {
                        // SAFETY: Pre-loading Npcap's own Packet.dll with DLL_LOAD_DIR prevents
                        // Windows from pairing Npcap's wpcap.dll with a stale System32\Packet.dll.
                        let packet_lib = unsafe {
                            libloading::os::windows::Library::load_with_flags(
                                &npcap_packet,
                                WIN_DLL_LOAD_FLAGS,
                            )
                        }
                        .ok()
                        .map(libloading::Library::from);

                        if packet_lib.is_some() {
                            if let Ok(wlib) = unsafe {
                                libloading::os::windows::Library::load_with_flags(
                                    &npcap_wpcap,
                                    WIN_DLL_LOAD_FLAGS,
                                )
                            } {
                                out.push((
                                    libloading::Library::from(wlib),
                                    packet_lib,
                                    "Npcap (wpcap.dll)".to_string(),
                                ));
                            }
                        }
                    }

                    // Fallback only if Npcap directory load did not succeed (e.g. WinPcap-only host)
                    if out.is_empty() {
                        if let Ok(wlib) = unsafe {
                            libloading::os::windows::Library::load_with_flags(
                                "wpcap.dll",
                                WIN_DEFAULT_DIRS_FLAGS,
                            )
                        } {
                            out.push((
                                libloading::Library::from(wlib),
                                None,
                                "WinPcap / Npcap (wpcap.dll)".to_string(),
                            ));
                        }
                    }
                    out
                };

                #[cfg(not(target_os = "windows"))]
                let loaded_candidates: Vec<(libloading::Library, String)> = {
                    #[cfg(target_os = "macos")]
                    let candidates: &[(&str, &str)] = &[
                        ("/usr/lib/libpcap.dylib", "macOS libpcap (BPF)"),
                        ("libpcap.A.dylib", "macOS libpcap (BPF)"),
                    ];
                    #[cfg(target_os = "linux")]
                    let candidates: &[(&str, &str)] = &[
                        ("libpcap.so.0.8", "Linux libpcap"),
                        ("libpcap.so.1", "Linux libpcap"),
                        ("libpcap.so", "Linux libpcap"),
                    ];
                    let mut out = Vec::new();
                    for (path, label) in candidates {
                        // SAFETY: Dynamic probe of standard system libpcap library.
                        if let Ok(lib) = unsafe { libloading::Library::new(path) } {
                            out.push((lib, (*label).to_string()));
                            break;
                        }
                    }
                    out
                };

                for cand in loaded_candidates {
                    #[cfg(target_os = "windows")]
                    let (lib, dep_lib, label) = cand;
                    #[cfg(not(target_os = "windows"))]
                    let (lib, label) = cand;

                    unsafe {
                        let Ok(findalldevs) = lib.get::<FnFindAllDevs>(b"pcap_findalldevs\0") else {
                            continue;
                        };
                        let Ok(freealldevs) = lib.get::<FnFreeAllDevs>(b"pcap_freealldevs\0") else {
                            continue;
                        };
                        let Ok(open_live) = lib.get::<FnOpenLive>(b"pcap_open_live\0") else {
                            continue;
                        };
                        let Ok(datalink) = lib.get::<FnDatalink>(b"pcap_datalink\0") else {
                            continue;
                        };
                        let Ok(compile) = lib.get::<FnCompile>(b"pcap_compile\0") else {
                            continue;
                        };
                        let Ok(setfilter) = lib.get::<FnSetFilter>(b"pcap_setfilter\0") else {
                            continue;
                        };
                        let Ok(freecode) = lib.get::<FnFreeCode>(b"pcap_freecode\0") else {
                            continue;
                        };
                        let Ok(next_ex) = lib.get::<FnNextEx>(b"pcap_next_ex\0") else {
                            continue;
                        };
                        let Ok(close) = lib.get::<FnClose>(b"pcap_close\0") else {
                            continue;
                        };
                        let Ok(geterr) = lib.get::<FnGetErr>(b"pcap_geterr\0") else {
                            continue;
                        };
                        let version = lib.get::<FnLibVersion>(b"pcap_lib_version\0").ok().and_then(
                            |f| {
                                let ptr = f();
                                if ptr.is_null() {
                                    None
                                } else {
                                    Some(CStr::from_ptr(ptr).to_string_lossy().into_owned())
                                }
                            },
                        );

                        let f_findalldevs = *findalldevs;
                        let f_freealldevs = *freealldevs;
                        let f_open_live = *open_live;
                        let f_datalink = *datalink;
                        let f_compile = *compile;
                        let f_setfilter = *setfilter;
                        let f_freecode = *freecode;
                        let f_next_ex = *next_ex;
                        let f_close = *close;
                        let f_geterr = *geterr;
                        let f_sendpacket = lib
                            .get::<FnSendPacket>(b"pcap_sendpacket\0")
                            .ok()
                            .map(|f| *f);

                        return Some(LoadedPcap {
                            _lib: lib,
                            #[cfg(target_os = "windows")]
                            _dep_lib: dep_lib,
                            driver_name: label,
                            version,
                            findalldevs: f_findalldevs,
                            freealldevs: f_freealldevs,
                            open_live: f_open_live,
                            datalink: f_datalink,
                            compile: f_compile,
                            setfilter: f_setfilter,
                            freecode: f_freecode,
                            next_ex: f_next_ex,
                            close: f_close,
                            geterr: f_geterr,
                            sendpacket: f_sendpacket,
                        });
                    }
                }
                None
            })
            .as_ref()
    }

    pub fn probe_driver() -> (bool, String, Option<String>) {
        if let Some(p) = load_pcap() {
            (true, p.driver_name.clone(), p.version.clone())
        } else {
            #[cfg(target_os = "windows")]
            let name = "未检测到 Npcap (wpcap.dll)".to_string();
            #[cfg(target_os = "macos")]
            let name = "未检测到 libpcap.dylib".to_string();
            #[cfg(target_os = "linux")]
            let name = "未检测到 libpcap.so".to_string();
            (false, name, None)
        }
    }

    unsafe fn decode_sockaddr_ip(sa: *mut c_void) -> Option<String> {
        if sa.is_null() {
            return None;
        }
        let bytes = std::slice::from_raw_parts(sa as *const u8, 24);
        #[cfg(target_os = "macos")]
        let family = bytes[1] as u16;
        #[cfg(not(target_os = "macos"))]
        let family = u16::from_ne_bytes([bytes[0], bytes[1]]);

        #[cfg(target_os = "windows")]
        const AF_INET6_VAL: u16 = 23;
        #[cfg(target_os = "macos")]
        const AF_INET6_VAL: u16 = 30;
        #[cfg(target_os = "linux")]
        const AF_INET6_VAL: u16 = 10;

        match family {
            2 => Some(Ipv4Addr::new(bytes[4], bytes[5], bytes[6], bytes[7]).to_string()),
            AF_INET6_VAL => {
                let mut b = [0u8; 16];
                b.copy_from_slice(&bytes[8..24]);
                Some(Ipv6Addr::from(b).to_string())
            }
            _ => None,
        }
    }

    pub fn list_interfaces() -> Result<Vec<SharkInterface>, String> {
        let Some(p) = load_pcap() else {
            return Err("未检测到本机 Npcap / libpcap 驱动，请先安装驱动或使用 SSH 远端 tcpdump".to_string());
        };
        let mut alldevs: *mut PcapIf = std::ptr::null_mut();
        let mut errbuf = [0 as c_char; PCAP_ERRBUF_SIZE];
        let rc = unsafe { (p.findalldevs)(&mut alldevs, errbuf.as_mut_ptr()) };
        if rc != 0 {
            let msg = unsafe { CStr::from_ptr(errbuf.as_ptr()).to_string_lossy().into_owned() };
            return Err(format!("枚举网卡失败：{msg}"));
        }

        let mut list = Vec::new();
        let mut cur = alldevs;
        while !cur.is_null() {
            unsafe {
                let dev = &*cur;
                let name = if dev.name.is_null() {
                    String::new()
                } else {
                    CStr::from_ptr(dev.name).to_string_lossy().into_owned()
                };
                let description = if dev.description.is_null() {
                    name.clone()
                } else {
                    CStr::from_ptr(dev.description).to_string_lossy().into_owned()
                };
                let mut addresses = Vec::new();
                let mut acur = dev.addresses;
                while !acur.is_null() {
                    let a = &*acur;
                    if let Some(ip) = decode_sockaddr_ip(a.addr) {
                        if !addresses.contains(&ip) {
                            addresses.push(ip);
                        }
                    }
                    acur = a.next;
                }
                if !name.is_empty() {
                    list.push(SharkInterface {
                        name,
                        description,
                        addresses,
                        is_loopback: (dev.flags & PCAP_IF_LOOPBACK) != 0,
                        is_up: (dev.flags & PCAP_IF_UP) != 0,
                    });
                }
                cur = dev.next;
            }
        }
        unsafe { (p.freealldevs)(alldevs) };

        // Put interfaces with IPv4 addresses and non-loopback first for quick operator selection
        list.sort_by(|a, b| {
            let score = |x: &SharkInterface| {
                let has_v4 = x.addresses.iter().any(|ip| ip.contains('.'));
                (!x.is_loopback as u8) * 4 + (has_v4 as u8) * 2 + (x.is_up as u8)
            };
            score(b).cmp(&score(a)).then_with(|| a.name.cmp(&b.name))
        });
        Ok(list)
    }

    pub fn spawn_capture<F>(
        req: SharkLocalStartRequest,
        stop_flag: Arc<AtomicBool>,
        on_event: F,
    ) -> Result<(), String>
    where
        F: Fn(SharkStreamEvent) + Send + Sync + 'static,
    {
        let Some(p) = load_pcap() else {
            return Err("未检测到本机 Npcap / libpcap 驱动".to_string());
        };
        let iface = req.interface.trim().to_string();
        if iface.is_empty() {
            return Err("请先选择要抓包的网卡".to_string());
        }
        let c_iface = CString::new(iface.clone()).map_err(|_| "网卡名称包含非法字符".to_string())?;
        let bpf_str = req.bpf_filter.unwrap_or_default().trim().to_string();
        let c_bpf = if bpf_str.is_empty() {
            None
        } else {
            Some(CString::new(bpf_str.clone()).map_err(|_| "BPF 过滤表达式包含非法字符".to_string())?)
        };
        let promisc = if req.promiscuous.unwrap_or(true) { 1 } else { 0 };
        let snaplen = req.snaplen.unwrap_or(65535).clamp(256, 65535) as c_int;

        let mut errbuf = [0 as c_char; PCAP_ERRBUF_SIZE];
        let handle = unsafe { (p.open_live)(c_iface.as_ptr(), snaplen, promisc, 100, errbuf.as_mut_ptr()) };
        if handle.is_null() {
            let msg = unsafe { CStr::from_ptr(errbuf.as_ptr()).to_string_lossy().into_owned() };
            #[cfg(target_os = "macos")]
            let hint = "（macOS 本机抓包需赋予 /dev/bpf* 读权限或使用 sudo / Wireshark ChmodBPF，也可直接改用「SSH 远端 tcpdump」）";
            #[cfg(target_os = "linux")]
            let hint = "（Linux 本机抓包需 CAP_NET_RAW 权限，或改用「SSH 远端 tcpdump」）";
            #[cfg(target_os = "windows")]
            let hint = "（请确认已安装 Npcap 驱动且具备抓包权限）";
            return Err(format!("打开网卡 {iface} 失败：{msg} {hint}"));
        }

        if let Some(bpf_cstr) = c_bpf {
            let mut prog = BpfProgram {
                bf_len: 0,
                bf_insns: std::ptr::null_mut(),
            };
            let rc = unsafe { (p.compile)(handle, &mut prog, bpf_cstr.as_ptr(), 1, 0xFFFF_FFFF) };
            if rc != 0 {
                let err = unsafe { CStr::from_ptr((p.geterr)(handle)).to_string_lossy().into_owned() };
                unsafe { (p.close)(handle) };
                return Err(format!("BPF 过滤表达式语法错误 ({bpf_str})：{err}"));
            }
            let set_rc = unsafe { (p.setfilter)(handle, &mut prog) };
            unsafe { (p.freecode)(&mut prog) };
            if set_rc != 0 {
                let err = unsafe { CStr::from_ptr((p.geterr)(handle)).to_string_lossy().into_owned() };
                unsafe { (p.close)(handle) };
                return Err(format!("应用 BPF 过滤失败：{err}"));
            }
        }

        let dlt = unsafe { (p.datalink)(handle) }.max(0) as u32;
        let handle_addr = handle as usize;
        on_event(SharkStreamEvent::Started {
            source: format!("本机网卡: {iface}"),
            link_type: dlt,
        });

        std::thread::spawn(move || {
            let h = handle_addr as *mut c_void;
            let mut batch: Vec<SharkPacketSummary> = Vec::with_capacity(64);
            let mut last_flush = Instant::now();
            let mut last_total = 0usize;
            let mut last_dropped = 0u64;
            let mut stop_reason = "已停止抓包".to_string();

            while !stop_flag.load(Ordering::Relaxed) {
                let mut hdr_ptr: *mut PcapPkthdr = std::ptr::null_mut();
                let mut data_ptr: *const c_uchar = std::ptr::null();
                let rc = unsafe { (p.next_ex)(h, &mut hdr_ptr, &mut data_ptr) };
                if rc == 1 && !hdr_ptr.is_null() && !data_ptr.is_null() {
                    let (ts_ms, orig_len, raw) = unsafe {
                        let hdr = &*hdr_ptr;
                        let cap = (hdr.caplen as usize).min(65535);
                        let slice = std::slice::from_raw_parts(data_ptr, cap);
                        let ts_ms = (hdr.ts.tv_sec as u64)
                            .saturating_mul(1000)
                            .saturating_add((hdr.ts.tv_usec as u64) / 1000);
                        (ts_ms, hdr.len, slice.to_vec())
                    };
                    if let Some((summary, total, dropped)) =
                        push_captured_frame(dlt, ts_ms, orig_len, raw)
                    {
                        batch.push(summary);
                        last_total = total;
                        last_dropped = dropped;
                    }
                } else if rc == -1 {
                    let err = unsafe { CStr::from_ptr((p.geterr)(h)).to_string_lossy().into_owned() };
                    stop_reason = format!("抓包读取中断：{err}");
                    break;
                } else if rc == -2 {
                    stop_reason = "网卡捕获流已结束".to_string();
                    break;
                }

                if !batch.is_empty()
                    && (batch.len() >= 64 || last_flush.elapsed() >= Duration::from_millis(80))
                {
                    let to_send = std::mem::take(&mut batch);
                    on_event(SharkStreamEvent::Batch {
                        packets: to_send,
                        total_buffered: last_total,
                        dropped: last_dropped,
                    });
                    last_flush = Instant::now();
                }
            }

            if !batch.is_empty() {
                on_event(SharkStreamEvent::Batch {
                    packets: batch,
                    total_buffered: last_total,
                    dropped: last_dropped,
                });
            }

            unsafe { (p.close)(h) };
            let total_buffered = finish_capture_session(&stop_flag);
            on_event(SharkStreamEvent::Stopped {
                reason: stop_reason,
                total_buffered,
            });
        });

        Ok(())
    }

    pub(super) fn send_frames(
        iface: &str,
        frames: &[(Vec<u8>, u64)],
        cancel: &AtomicBool,
    ) -> Result<(usize, u64, bool), String> {
        let p = load_pcap().ok_or_else(|| {
            "未检测到 Npcap / libpcap 驱动，无法向底层网卡注入数据包".to_string()
        })?;
        let send_fn = p.sendpacket.ok_or_else(|| {
            "当前加载的 libpcap 库未导出 pcap_sendpacket 符号，无法发包".to_string()
        })?;
        let c_iface = CString::new(iface).map_err(|_| "网卡名称包含非法空字节".to_string())?;
        let mut errbuf = [0 as c_char; 512];
        let handle = unsafe { (p.open_live)(c_iface.as_ptr(), 65535, 0, 100, errbuf.as_mut_ptr()) };
        if handle.is_null() {
            let msg = unsafe { CStr::from_ptr(errbuf.as_ptr()).to_string_lossy().into_owned() };
            return Err(format!("打开网卡 {iface} 进行发包失败：{msg}（需管理员 / BPF 写权限 / CAP_NET_RAW）"));
        }

        let mut sent_count = 0usize;
        let mut sent_bytes = 0u64;
        let mut cancelled = false;

        for (raw, delay_ms) in frames {
            if cancel.load(Ordering::Relaxed) {
                cancelled = true;
                break;
            }
            if *delay_ms > 0 {
                let mut remain = *delay_ms;
                while remain > 0 {
                    if cancel.load(Ordering::Relaxed) {
                        cancelled = true;
                        break;
                    }
                    let step = remain.min(25);
                    std::thread::sleep(Duration::from_millis(step));
                    remain -= step;
                }
                if cancelled {
                    break;
                }
            }
            let rc = unsafe { send_fn(handle, raw.as_ptr(), raw.len() as c_int) };
            if rc != 0 {
                let err = unsafe { CStr::from_ptr((p.geterr)(handle)).to_string_lossy().into_owned() };
                unsafe { (p.close)(handle) };
                return Err(format!("第 {} 帧发包失败：{err}", sent_count + 1));
            }
            sent_count += 1;
            sent_bytes += raw.len() as u64;
        }

        unsafe { (p.close)(handle) };
        Ok((sent_count, sent_bytes, cancelled))
    }
}

// =============================================================================
// Public Commands
// =============================================================================

pub fn native_shark_env_info() -> Result<SharkEnvInfo, String> {
    let os = std::env::consts::OS.to_string();
    #[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
    let (local_capture_available, driver_name, driver_version) = dyn_pcap::probe_driver();
    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    let (local_capture_available, driver_name, driver_version) = (
        false,
        "移动端免驱模式（支持 SSH 远端 tcpdump 与离线 PCAP）".to_string(),
        None,
    );

    let (install_hint, install_url) = if !local_capture_available && os == "windows" {
        (
            Some("未检测到 Npcap 驱动。请安装 Npcap（勾选 WinPcap API-compatible Mode）以启用本机网卡抓包，或直接使用「SSH 远端 tcpdump」免驱动抓包。".to_string()),
            Some("https://npcap.com/#download".to_string()),
        )
    } else if !local_capture_available && os == "linux" {
        (
            Some("未检测到 libpcap 动态库（可安装 libpcap0.8 / libpcap），或直接使用「SSH 远端 tcpdump」。".to_string()),
            None,
        )
    } else {
        (None, None)
    };

    let (capturing, source_label, buffered_count) = shark_state()
        .lock()
        .map(|g| (g.capturing, g.source_label.clone(), g.packets.len()))
        .unwrap_or((false, None, 0));

    Ok(SharkEnvInfo {
        os,
        local_capture_available,
        driver_name,
        driver_version,
        install_hint,
        install_url,
        remote_ssh_supported: true,
        capturing,
        source_label,
        buffered_count,
    })
}

pub fn native_shark_list_interfaces() -> Result<Vec<SharkInterface>, String> {
    #[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
    {
        dyn_pcap::list_interfaces()
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    {
        Ok(Vec::new())
    }
}

pub fn native_shark_start_local_stream<F>(
    req: SharkLocalStartRequest,
    on_event: F,
) -> Result<(), String>
where
    F: Fn(SharkStreamEvent) + Send + Sync + 'static,
{
    #[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
    {
        let label = format!("本机网卡: {}", req.interface.trim());
        let stop_flag = begin_capture_session(label)?;
        if let Err(e) = dyn_pcap::spawn_capture(req, Arc::clone(&stop_flag), on_event) {
            finish_capture_session(&stop_flag);
            return Err(e);
        }
        Ok(())
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    {
        let _ = (req, on_event);
        Err("当前移动平台不支持本机原始网卡抓包，请使用「SSH 远端 tcpdump」或导入 .pcap/.pcapng 文件".to_string())
    }
}

fn validate_remote_iface(raw: &str) -> Result<String, String> {
    let s = raw.trim();
    if s.is_empty() {
        return Ok("any".to_string());
    }
    if s.len() > 64
        || !s
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-' | ':' | '@'))
    {
        return Err(format!("远端网卡名包含非法字符：{s}"));
    }
    Ok(s.to_string())
}

fn validate_remote_bpf(raw: &str) -> Result<String, String> {
    let s = raw.trim();
    if s.len() > 256 {
        return Err("BPF 过滤表达式过长（上限 256 字符）".to_string());
    }
    if s.chars()
        .any(|c| matches!(c, ';' | '|' | '&' | '$' | '`' | '\n' | '\r' | '>' | '<' | '\'' | '"'))
    {
        return Err("BPF 过滤表达式包含不允许的 Shell 元字符（请使用标准 tcpdump BPF 语法，如 `port 443 and not host 127.0.0.1`）".to_string());
    }
    Ok(s.to_string())
}

pub async fn native_shark_start_ssh_stream<F>(
    req: SharkSshStartRequest,
    on_event: F,
) -> Result<(), String>
where
    F: Fn(SharkStreamEvent) + Send + Sync + 'static,
{
    let host = validate_host(&req.host)?;
    let port = req.port.unwrap_or(22);
    let iface = validate_remote_iface(req.interface.as_deref().unwrap_or("any"))?;
    let bpf = validate_remote_bpf(req.bpf_filter.as_deref().unwrap_or(""))?;
    let timeout = Duration::from_millis(req.timeout_ms.unwrap_or(10_000).clamp(2000, 30_000));

    let source_label = format!("SSH tcpdump: {}@{host}:{port} ({iface})", req.username.trim());
    let stop_flag = begin_capture_session(source_label.clone())?;

    let connected = match connect_ssh_handle(&SshConnParams {
        host: host.clone(),
        port,
        username: req.username.clone(),
        password: req.password.clone(),
        private_key_pem: req.private_key_pem.clone(),
        key_passphrase: req.key_passphrase.clone(),
        timeout,
        keepalive_sec: 15,
        known_fingerprint: None,
        trust_new_host: Some(true),
        jump_host: req.jump_host.clone(),
        jump_port: req.jump_port,
        jump_username: req.jump_username.clone(),
        jump_password: req.jump_password.clone(),
        jump_private_key_pem: req.jump_private_key_pem.clone(),
        jump_key_passphrase: req.jump_key_passphrase.clone(),
    })
    .await
    {
        Ok(c) => c,
        Err(e) => {
            finish_capture_session(&stop_flag);
            return Err(e);
        }
    };

    let mut channel = match connected.handle.channel_open_session().await {
        Ok(ch) => ch,
        Err(e) => {
            finish_capture_session(&stop_flag);
            return Err(format!("打开 SSH 抓包通道失败：{e}"));
        }
    };

    let prefix = if req.use_sudo.unwrap_or(false) {
        "sudo -n tcpdump"
    } else {
        "tcpdump"
    };
    // Avoid recursive self-capture of the SSH stream itself when no custom BPF filter is given
    let effective_bpf = if bpf.is_empty() {
        format!("not port {port}")
    } else {
        format!("({bpf}) and not port {port}")
    };
    let cmd = format!("{prefix} -i {iface} -U -s 0 -w - '{effective_bpf}'");
    if let Err(e) = channel.exec(true, cmd.as_str()).await {
        finish_capture_session(&stop_flag);
        return Err(format!("启动远端 tcpdump 失败：{e}"));
    }

    on_event(SharkStreamEvent::Started {
        source: source_label,
        link_type: 113,
    });
    on_event(SharkStreamEvent::Status {
        message: format!("已在 {host} 启动：{cmd}"),
    });

    tokio::spawn(async move {
        let _keep_handle = connected.handle;
        let _keep_jump = connected.jump_handle;
        let mut reader = PcapStreamReader::new();
        let mut stderr_buf = String::new();
        let mut batch: Vec<SharkPacketSummary> = Vec::with_capacity(64);
        let mut last_flush = Instant::now();
        let mut last_total = 0usize;
        let mut last_dropped = 0u64;
        let mut stop_reason = "SSH 远端抓包已停止".to_string();

        let mut poll_tick = tokio::time::interval(Duration::from_millis(80));
        loop {
            if stop_flag.load(Ordering::Relaxed) {
                let _ = channel.eof().await;
                let _ = channel.close().await;
                break;
            }
            tokio::select! {
                _ = poll_tick.tick() => {
                    if !batch.is_empty() {
                        let to_send = std::mem::take(&mut batch);
                        on_event(SharkStreamEvent::Batch {
                            packets: to_send,
                            total_buffered: last_total,
                            dropped: last_dropped,
                        });
                        last_flush = Instant::now();
                    }
                }
                msg = channel.wait() => {
                    match msg {
                        Some(ChannelMsg::Data { data }) => {
                            match reader.feed(&data) {
                                Ok(frames) => {
                                    for f in frames {
                                        if let Some((summary, total, dropped)) =
                                            push_captured_frame(f.link_type, f.ts_ms, f.orig_len, f.data)
                                        {
                                            batch.push(summary);
                                            last_total = total;
                                            last_dropped = dropped;
                                        }
                                    }
                                    if !batch.is_empty() && (batch.len() >= 64 || last_flush.elapsed() >= Duration::from_millis(80)) {
                                        let to_send = std::mem::take(&mut batch);
                                        on_event(SharkStreamEvent::Batch {
                                            packets: to_send,
                                            total_buffered: last_total,
                                            dropped: last_dropped,
                                        });
                                        last_flush = Instant::now();
                                    }
                                }
                                Err(err) => {
                                    on_event(SharkStreamEvent::Error { message: err.clone() });
                                    stop_reason = err;
                                    break;
                                }
                            }
                        }
                        Some(ChannelMsg::ExtendedData { data, .. }) => {
                            let s = String::from_utf8_lossy(&data);
                            if stderr_buf.len() < 1024 {
                                stderr_buf.push_str(&s);
                            }
                            let trimmed = s.trim();
                            if !trimmed.is_empty() {
                                on_event(SharkStreamEvent::Status {
                                    message: trimmed.to_string(),
                                });
                            }
                        }
                        Some(ChannelMsg::ExitStatus { exit_status }) if exit_status != 0 => {
                            let detail = stderr_buf.trim();
                            stop_reason = if detail.is_empty() {
                                format!("远端 tcpdump 退出 (code={exit_status})")
                            } else {
                                format!("远端 tcpdump 退出 (code={exit_status})：{detail}")
                            };
                        }
                        Some(ChannelMsg::Eof) | Some(ChannelMsg::Close) | None => {
                            break;
                        }
                        _ => {}
                    }
                }
            }
        }

        if !batch.is_empty() {
            on_event(SharkStreamEvent::Batch {
                packets: batch,
                total_buffered: last_total,
                dropped: last_dropped,
            });
        }
        let total_buffered = finish_capture_session(&stop_flag);
        on_event(SharkStreamEvent::Stopped {
            reason: stop_reason,
            total_buffered,
        });
    });

    Ok(())
}

pub fn native_shark_stop() -> Result<usize, String> {
    let mut guard = shark_state()
        .lock()
        .map_err(|_| "抓包状态锁异常".to_string())?;
    if let Some(flag) = guard.stop_flag.take() {
        flag.store(true, Ordering::SeqCst);
    }
    guard.capturing = false;
    Ok(guard.packets.len())
}

pub fn native_shark_clear() -> Result<(), String> {
    let mut guard = shark_state()
        .lock()
        .map_err(|_| "抓包状态锁异常".to_string())?;
    guard.packets.clear();
    guard.first_ts_ms = None;
    guard.dropped = 0;
    guard.tracker.clear();
    Ok(())
}

pub fn native_shark_packet_detail(packet_no: u32) -> Result<SharkPacketDetail, String> {
    let guard = shark_state()
        .lock()
        .map_err(|_| "抓包状态锁异常".to_string())?;
    let idx = packet_no
        .checked_sub(1)
        .ok_or_else(|| "无效的数据包编号".to_string())? as usize;
    let pkt = guard
        .packets
        .get(idx)
        .ok_or_else(|| format!("未找到第 #{packet_no} 号数据包"))?;

    let (_, layers, _) = dissect_frame(
        pkt.summary.no,
        pkt.summary.ts_ms,
        pkt.summary.rel_sec,
        pkt.link_type,
        pkt.orig_len,
        &pkt.raw,
        None,
        true,
    );

    Ok(SharkPacketDetail {
        summary: pkt.summary.clone(),
        link_type: pkt.link_type,
        orig_len: pkt.orig_len,
        layers,
        raw_hex: hex::encode(&pkt.raw),
    })
}

pub fn native_shark_follow_stream(stream_key: String) -> Result<SharkFollowStreamResult, String> {
    let key = stream_key.trim();
    if key.is_empty() {
        return Err("流标识不能为空".to_string());
    }
    let guard = shark_state()
        .lock()
        .map_err(|_| "抓包状态锁异常".to_string())?;

    let mut protocol = String::from("TCP");
    let mut client_endpoint = String::new();
    let mut server_endpoint = String::new();
    let mut total_packets = 0usize;
    let mut c2s_bytes = 0usize;
    let mut s2c_bytes = 0usize;
    let mut chunks = Vec::new();
    let mut total_captured_payload = 0usize;
    const MAX_STREAM_BYTES: usize = 512 * 1024;

    for pkt in &guard.packets {
        if pkt.summary.stream_key.as_deref() != Some(key) {
            continue;
        }
        total_packets += 1;
        let src_ep = match pkt.summary.src_port {
            Some(sp) => format!("{}:{sp}", pkt.summary.src),
            None => pkt.summary.src.clone(),
        };
        let dst_ep = match pkt.summary.dst_port {
            Some(dp) => format!("{}:{dp}", pkt.summary.dst),
            None => pkt.summary.dst.clone(),
        };
        if client_endpoint.is_empty() {
            client_endpoint = src_ep.clone();
            server_endpoint = dst_ep.clone();
            if key.starts_with("udp|") {
                protocol = "UDP".to_string();
            }
        }
        let Some((ps, pe)) = pkt.payload_range else {
            continue;
        };
        if pe <= ps || pe > pkt.raw.len() {
            continue;
        }
        let data = &pkt.raw[ps..pe];
        let dir = if src_ep == client_endpoint { "c2s" } else { "s2c" };
        if dir == "c2s" {
            c2s_bytes += data.len();
        } else {
            s2c_bytes += data.len();
        }
        if total_captured_payload < MAX_STREAM_BYTES {
            let take = data.len().min(MAX_STREAM_BYTES - total_captured_payload);
            let slice = &data[..take];
            total_captured_payload += take;
            chunks.push(SharkStreamChunk {
                packet_no: pkt.summary.no,
                ts_ms: pkt.summary.ts_ms,
                direction: dir.to_string(),
                src: src_ep,
                dst: dst_ep,
                bytes_len: data.len(),
                text: format_printable_preview(slice, slice.len()),
                hex: hex::encode(slice),
            });
        }
    }

    if total_packets == 0 {
        return Err("当前缓冲区未找到该会话流的数据包".to_string());
    }

    Ok(SharkFollowStreamResult {
        stream_key: key.to_string(),
        protocol,
        client_endpoint,
        server_endpoint,
        total_packets,
        c2s_bytes,
        s2c_bytes,
        chunks,
    })
}

pub fn native_shark_inspect_file(path: String) -> Result<SharkImportResult, String> {
    let pb = std::path::PathBuf::from(path.trim());
    let bytes = std::fs::read(&pb).map_err(|e| format!("读取抓包文件失败: {e}"))?;
    let (format, frames) = parse_capture_bytes(&bytes)?;
    let truncated = frames.len() >= MAX_SHARK_PACKETS;
    let mut tracker = TcpFlowTracker::default();
    let mut first_ts_ms: Option<u64> = None;
    let mut summaries = Vec::with_capacity(frames.len());
    for (idx, f) in frames.into_iter().enumerate() {
        let no = (idx as u32) + 1;
        let first_ts = *first_ts_ms.get_or_insert(f.ts_ms);
        let rel_sec = if f.ts_ms >= first_ts {
            (f.ts_ms - first_ts) as f64 / 1000.0
        } else {
            0.0
        };
        let (summary, _, _) = dissect_frame(
            no,
            f.ts_ms,
            rel_sec,
            f.link_type,
            f.orig_len,
            &f.data,
            Some(&mut tracker),
            false,
        );
        summaries.push(summary);
    }
    let total_buffered = summaries.len();
    Ok(SharkImportResult {
        format,
        packets: summaries,
        total_buffered,
        truncated,
    })
}

pub fn native_shark_import_base64(
    content_base64: String,
    source_name: Option<String>,
) -> Result<SharkImportResult, String> {
    let bytes = decode_base64_bytes(&content_base64)?;
    let (format, frames) = parse_capture_bytes(&bytes)?;
    let truncated = frames.len() >= MAX_SHARK_PACKETS;

    let mut guard = shark_state()
        .lock()
        .map_err(|_| "抓包状态锁异常".to_string())?;
    if let Some(prev) = guard.stop_flag.take() {
        prev.store(true, Ordering::SeqCst);
    }
    guard.capturing = false;
    guard.packets.clear();
    guard.first_ts_ms = None;
    guard.dropped = 0;
    guard.tracker.clear();
    guard.source_label = Some(format!(
        "离线文件: {}",
        source_name.unwrap_or_else(|| format!("import.{format}"))
    ));

    let mut summaries = Vec::with_capacity(frames.len());
    for f in frames {
        let no = (guard.packets.len() as u32) + 1;
        let first_ts = *guard.first_ts_ms.get_or_insert(f.ts_ms);
        let rel_sec = if f.ts_ms >= first_ts {
            (f.ts_ms - first_ts) as f64 / 1000.0
        } else {
            0.0
        };
        let (summary, _, payload_range) = dissect_frame(
            no,
            f.ts_ms,
            rel_sec,
            f.link_type,
            f.orig_len,
            &f.data,
            Some(&mut guard.tracker),
            false,
        );
        summaries.push(summary.clone());
        guard.packets.push(StoredPacket {
            summary,
            link_type: f.link_type,
            orig_len: f.orig_len,
            raw: f.data,
            payload_range,
        });
    }

    Ok(SharkImportResult {
        format,
        total_buffered: guard.packets.len(),
        packets: summaries,
        truncated,
    })
}

fn collect_export_frames(packet_nos: Option<Vec<u32>>) -> Result<Vec<RawCapturedFrame>, String> {
    let guard = shark_state()
        .lock()
        .map_err(|_| "抓包状态锁异常".to_string())?;
    if guard.packets.is_empty() {
        return Err("当前缓冲区没有可导出的数据包".to_string());
    }
    let filter_set: Option<HashSet<u32>> = packet_nos.map(|v| v.into_iter().collect());
    let mut frames = Vec::new();
    for pkt in &guard.packets {
        if let Some(ref set) = filter_set {
            if !set.contains(&pkt.summary.no) {
                continue;
            }
        }
        frames.push(RawCapturedFrame {
            link_type: pkt.link_type,
            ts_ms: pkt.summary.ts_ms,
            orig_len: pkt.orig_len,
            data: pkt.raw.clone(),
        });
    }
    if frames.is_empty() {
        return Err("筛选范围内没有匹配的数据包可导出".to_string());
    }
    Ok(frames)
}

pub fn native_shark_export_pcapng_base64(packet_nos: Option<Vec<u32>>) -> Result<String, String> {
    let frames = collect_export_frames(packet_nos)?;
    let bytes = encode_pcapng(&frames);
    Ok(encode_base64_bytes(&bytes))
}

fn default_captures_dir() -> PathBuf {
    #[cfg(target_os = "windows")]
    if let Ok(profile) = std::env::var("USERPROFILE") {
        let dl = PathBuf::from(&profile).join("Downloads");
        if dl.exists() {
            return dl;
        }
        return PathBuf::from(profile).join("NetPulseCaptures");
    }
    #[cfg(not(target_os = "windows"))]
    if let Ok(home) = std::env::var("HOME") {
        let dl = PathBuf::from(&home).join("Downloads");
        if dl.exists() {
            return dl;
        }
        return PathBuf::from(home).join("NetPulseCaptures");
    }
    std::env::temp_dir().join("NetPulseCaptures")
}

pub fn native_shark_save_pcapng_file(
    suggested_name: String,
    packet_nos: Option<Vec<u32>>,
) -> Result<SharkSaveResult, String> {
    let frames = collect_export_frames(packet_nos)?;
    let packet_count = frames.len();
    let bytes = encode_pcapng(&frames);
    let dir = default_captures_dir();
    fs::create_dir_all(&dir).map_err(|e| format!("创建导出目录失败：{e}"))?;

    let mut clean: String = suggested_name
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_'))
        .collect();
    if clean.is_empty() {
        clean = format!("netpulse-shark-{}.pcapng", now_ms());
    }
    if !clean.ends_with(".pcapng") {
        clean.push_str(".pcapng");
    }

    let mut target = dir.join(&clean);
    if target.exists() {
        let stem = clean.trim_end_matches(".pcapng");
        for idx in 1..=999 {
            let cand = dir.join(format!("{stem}_{idx}.pcapng"));
            if !cand.exists() {
                target = cand;
                break;
            }
        }
    }
    fs::write(&target, &bytes).map_err(|e| format!("写入 .pcapng 文件失败：{e}"))?;

    Ok(SharkSaveResult {
        saved_path: target.to_string_lossy().into_owned(),
        packet_count,
        bytes: bytes.len(),
    })
}

pub fn native_shark_open_export_dir() -> Result<String, String> {
    let dir = default_captures_dir();
    fs::create_dir_all(&dir).map_err(|e| format!("创建导出目录失败：{e}"))?;
    let path_str = dir.to_string_lossy().into_owned();
    #[cfg(target_os = "windows")]
    {
        let _ = std::process::Command::new("explorer.exe").arg(&dir).spawn();
    }
    #[cfg(target_os = "macos")]
    {
        let _ = std::process::Command::new("open").arg(&dir).spawn();
    }
    #[cfg(target_os = "linux")]
    {
        let _ = std::process::Command::new("xdg-open").arg(&dir).spawn();
    }
    Ok(path_str)
}

// =============================================================================
// Colasoft Packet Builder Injection & Packet Player (PCAP Replay)
// =============================================================================

static SHARK_REPLAY_CANCEL: AtomicBool = AtomicBool::new(false);

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SharkSendPacketRequest {
    pub interface: String,
    pub raw_hex: String,
    pub count: Option<u32>,
    pub interval_ms: Option<u64>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SharkReplayRequest {
    pub interface: String,
    pub packet_nos: Option<Vec<u64>>,
    pub speed_multiplier: Option<f64>,
    pub loop_count: Option<u32>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SharkInjectResult {
    pub sent_packets: usize,
    pub sent_bytes: u64,
    pub elapsed_ms: u64,
    pub cancelled: bool,
    pub message: String,
}

pub fn parse_raw_hex_frame(raw_hex: &str) -> Result<Vec<u8>, String> {
    let clean: String = raw_hex
        .chars()
        .filter(|c| !c.is_whitespace() && *c != ':' && *c != '-')
        .collect();
    if clean.is_empty() || !clean.len().is_multiple_of(2) {
        return Err("原始报文 Hex 长度必须为偶数且非空".to_string());
    }
    let bytes = hex::decode(&clean).map_err(|_| "原始报文包含非法十六进制字符".to_string())?;
    if bytes.len() < 14 {
        return Err(format!("以太网帧长度至少 14 字节（当前 {} 字节）", bytes.len()));
    }
    if bytes.len() > 1518 {
        return Err(format!("单帧长度超出标准以太网上限 1518 字节（当前 {} 字节）", bytes.len()));
    }
    Ok(bytes)
}

pub fn native_shark_replay_cancel() {
    SHARK_REPLAY_CANCEL.store(true, Ordering::Relaxed);
}

pub fn native_shark_send_packet(req: SharkSendPacketRequest) -> Result<SharkInjectResult, String> {
    let iface = req.interface.trim();
    if iface.is_empty() {
        return Err("请选择目标发包网卡".to_string());
    }
    let frame = parse_raw_hex_frame(&req.raw_hex)?;
    let count = req.count.unwrap_or(1).clamp(1, 500) as usize;
    let interval_ms = req.interval_ms.unwrap_or(100).min(5_000);
    SHARK_REPLAY_CANCEL.store(false, Ordering::Relaxed);

    #[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
    {
        let t0 = Instant::now();
        let mut plan = Vec::with_capacity(count);
        for i in 0..count {
            plan.push((frame.clone(), if i == 0 { 0 } else { interval_ms }));
        }
        let (sent_packets, sent_bytes, cancelled) =
            dyn_pcap::send_frames(iface, &plan, &SHARK_REPLAY_CANCEL)?;
        let elapsed_ms = t0.elapsed().as_millis() as u64;
        Ok(SharkInjectResult {
            sent_packets,
            sent_bytes,
            elapsed_ms,
            cancelled,
            message: if cancelled {
                format!("已取消发包：成功发送 {sent_packets}/{count} 帧 ({sent_bytes} B)")
            } else {
                format!("已通过 {iface} 发送 {sent_packets} 帧 ({sent_bytes} B，耗时 {elapsed_ms} ms)")
            },
        })
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    {
        let _ = (frame, count, interval_ms);
        Err("当前移动平台不支持底层 L2 网卡发包，请使用桌面端（Windows Npcap / macOS BPF / Linux libpcap）".to_string())
    }
}

pub fn native_shark_replay_pcap(req: SharkReplayRequest) -> Result<SharkInjectResult, String> {
    let iface = req.interface.trim();
    if iface.is_empty() {
        return Err("请选择目标回放网卡".to_string());
    }
    let speed = req.speed_multiplier.unwrap_or(1.0);
    let loops = req.loop_count.unwrap_or(1).clamp(1, 10) as usize;
    SHARK_REPLAY_CANCEL.store(false, Ordering::Relaxed);

    let selected: Vec<(Vec<u8>, f64)> = {
        let guard = shark_state()
            .lock()
            .map_err(|_| "抓包缓冲区锁异常".to_string())?;
        let filter_set: Option<HashSet<u64>> = req
            .packet_nos
            .as_ref()
            .filter(|v| !v.is_empty())
            .map(|v| v.iter().copied().collect());
        guard
            .packets
            .iter()
            .filter(|p| {
                filter_set
                    .as_ref()
                    .map(|s| s.contains(&(p.summary.no as u64)))
                    .unwrap_or(true)
            })
            .filter(|p| p.raw.len() >= 14 && p.raw.len() <= 1518)
            .take(10_000)
            .map(|p| (p.raw.clone(), p.summary.rel_sec))
            .collect()
    };

    if selected.is_empty() {
        return Err("当前抓包缓冲区无符合标准以太网长度 (14–1518 B) 的可回放数据包".to_string());
    }

    #[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
    {
        let t0 = Instant::now();
        let mut plan: Vec<(Vec<u8>, u64)> = Vec::with_capacity(selected.len() * loops);
        for l_idx in 0..loops {
            let mut prev_sec: Option<f64> = None;
            for (raw, rel_sec) in &selected {
                let delay_ms = if speed <= 0.0 {
                    0
                } else if let Some(prev) = prev_sec {
                    let raw_gap = ((*rel_sec - prev).max(0.0) * 1000.0) / speed.clamp(0.1, 100.0);
                    (raw_gap.round() as u64).min(2_000)
                } else if l_idx > 0 {
                    100
                } else {
                    0
                };
                prev_sec = Some(*rel_sec);
                plan.push((raw.clone(), delay_ms));
            }
        }
        let total_planned = plan.len();
        let (sent_packets, sent_bytes, cancelled) =
            dyn_pcap::send_frames(iface, &plan, &SHARK_REPLAY_CANCEL)?;
        let elapsed_ms = t0.elapsed().as_millis() as u64;
        Ok(SharkInjectResult {
            sent_packets,
            sent_bytes,
            elapsed_ms,
            cancelled,
            message: if cancelled {
                format!("回放已中止：已发送 {sent_packets}/{total_planned} 帧 ({sent_bytes} B)")
            } else {
                format!("PCAP 回放完成：共经 {iface} 重放 {sent_packets} 帧 ({sent_bytes} B，{loops} 轮，耗时 {elapsed_ms} ms)")
            },
        })
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    {
        let _ = (speed, loops, selected);
        Err("当前移动平台不支持底层 PCAP 流量回放，请使用桌面客户端".to_string())
    }
}

// =============================================================================
// Unit Tests
// =============================================================================

#[cfg(test)]
mod tests {
    use super::*;

    fn build_eth_ipv4(proto: u8, src: [u8; 4], dst: [u8; 4], l4: &[u8]) -> Vec<u8> {
        let mut frame = Vec::new();
        frame.extend_from_slice(&[0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff]); // dst mac
        frame.extend_from_slice(&[0x08, 0x35, 0x71, 0x2e, 0x49, 0x13]); // src mac
        frame.extend_from_slice(&0x0800u16.to_be_bytes());
        let total_len = (20 + l4.len()) as u16;
        frame.push(0x45);
        frame.push(0x00);
        frame.extend_from_slice(&total_len.to_be_bytes());
        frame.extend_from_slice(&[0x12, 0x34, 0x40, 0x00]); // id + DF
        frame.push(64); // ttl
        frame.push(proto);
        frame.extend_from_slice(&[0x00, 0x00]); // checksum
        frame.extend_from_slice(&src);
        frame.extend_from_slice(&dst);
        frame.extend_from_slice(l4);
        frame
    }

    fn build_tcp(sport: u16, dport: u16, seq: u32, ack: u32, flags: u8, win: u16, payload: &[u8]) -> Vec<u8> {
        let mut seg = Vec::new();
        seg.extend_from_slice(&sport.to_be_bytes());
        seg.extend_from_slice(&dport.to_be_bytes());
        seg.extend_from_slice(&seq.to_be_bytes());
        seg.extend_from_slice(&ack.to_be_bytes());
        seg.push(0x50); // header len 20 bytes
        seg.push(flags);
        seg.extend_from_slice(&win.to_be_bytes());
        seg.extend_from_slice(&[0, 0, 0, 0]); // csum + urg
        seg.extend_from_slice(payload);
        seg
    }

    fn build_tls_client_hello(sni: &str) -> Vec<u8> {
        let sni_bytes = sni.as_bytes();
        // SNI extension body
        let mut sni_ext = Vec::new();
        let list_len = (1 + 2 + sni_bytes.len()) as u16;
        sni_ext.extend_from_slice(&list_len.to_be_bytes());
        sni_ext.push(0); // host_name
        sni_ext.extend_from_slice(&(sni_bytes.len() as u16).to_be_bytes());
        sni_ext.extend_from_slice(sni_bytes);

        let mut exts = Vec::new();
        // SNI ext (0x0000)
        exts.extend_from_slice(&0x0000u16.to_be_bytes());
        exts.extend_from_slice(&(sni_ext.len() as u16).to_be_bytes());
        exts.extend_from_slice(&sni_ext);
        // Supported Versions ext (0x002b) -> TLS 1.3 (0x0304)
        exts.extend_from_slice(&0x002Bu16.to_be_bytes());
        exts.extend_from_slice(&3u16.to_be_bytes());
        exts.extend_from_slice(&[2, 0x03, 0x04]);

        let mut body = Vec::new();
        body.extend_from_slice(&[0x03, 0x03]); // TLS 1.2 legacy version
        body.extend_from_slice(&[0u8; 32]); // random
        body.push(0); // session id len
        body.extend_from_slice(&2u16.to_be_bytes()); // cipher suites len
        body.extend_from_slice(&[0x13, 0x01]);
        body.extend_from_slice(&[1, 0]); // compression
        body.extend_from_slice(&(exts.len() as u16).to_be_bytes());
        body.extend_from_slice(&exts);

        let mut hs = Vec::new();
        hs.push(1); // ClientHello
        let bl = body.len();
        hs.push(((bl >> 16) & 0xFF) as u8);
        hs.push(((bl >> 8) & 0xFF) as u8);
        hs.push((bl & 0xFF) as u8);
        hs.extend_from_slice(&body);

        let mut rec = Vec::new();
        rec.push(0x16); // Handshake
        rec.extend_from_slice(&[0x03, 0x01]);
        rec.extend_from_slice(&(hs.len() as u16).to_be_bytes());
        rec.extend_from_slice(&hs);
        rec
    }

    #[test]
    fn dissects_tls_client_hello_with_sni_and_tls13() {
        let ch = build_tls_client_hello("api.github.com");
        let tcp = build_tcp(54321, 443, 100, 1, 0x18, 65535, &ch);
        let frame = build_eth_ipv4(6, [10, 0, 0, 5], [140, 82, 114, 6], &tcp);
        let (summary, layers, range) =
            dissect_frame(1, 1_700_000_000_000, 0.0, 1, frame.len() as u32, &frame, None, true);
        assert_eq!(summary.protocol, "TLSv1.3");
        assert_eq!(summary.tls_sni.as_deref(), Some("api.github.com"));
        assert!(summary.info.contains("SNI=api.github.com"));
        assert!(range.is_some());
        assert!(layers.iter().any(|l| l.proto_key == "tls"));
    }

    #[test]
    fn detects_tcp_retransmission_and_rst_expert_flags() {
        let mut tracker = TcpFlowTracker::default();
        let tcp1 = build_tcp(50000, 80, 1000, 1, 0x18, 64240, b"GET / HTTP/1.1\r\n\r\n");
        let f1 = build_eth_ipv4(6, [192, 168, 1, 10], [192, 168, 1, 1], &tcp1);
        let (s1, _, _) = dissect_frame(1, 1000, 0.0, 1, f1.len() as u32, &f1, Some(&mut tracker), false);
        assert_eq!(s1.protocol, "HTTP");
        assert_eq!(s1.expert, None);

        // Exact retransmission of same seq
        let (s2, _, _) = dissect_frame(2, 1200, 0.2, 1, f1.len() as u32, &f1, Some(&mut tracker), false);
        assert_eq!(s2.expert.as_deref(), Some("retransmission"));

        // RST
        let tcp_rst = build_tcp(80, 50000, 1, 1018, 0x14, 0, &[]);
        let f3 = build_eth_ipv4(6, [192, 168, 1, 1], [192, 168, 1, 10], &tcp_rst);
        let (s3, _, _) = dissect_frame(3, 1250, 0.25, 1, f3.len() as u32, &f3, Some(&mut tracker), false);
        assert_eq!(s3.expert.as_deref(), Some("rst"));
    }

    #[test]
    fn dissects_lldp_switch_port_and_mgmt_ip() {
        let mut frame = vec![
            0x01, 0x80, 0xc2, 0x00, 0x00, 0x0e, // LLDP multicast dst
            0x08, 0x35, 0x71, 0x2e, 0x49, 0x13, // src mac
            0x88, 0xcc, // LLDP EtherType
        ];
        // TLV 2: Port ID (subtype 5 = interface name "GE1/0/24")
        let port_val = b"\x05GE1/0/24";
        let hdr2 = (2u16 << 9) | (port_val.len() as u16);
        frame.extend_from_slice(&hdr2.to_be_bytes());
        frame.extend_from_slice(port_val);
        // TLV 5: System Name ("CORE-SW-01")
        let sys_val = b"CORE-SW-01";
        let hdr5 = (5u16 << 9) | (sys_val.len() as u16);
        frame.extend_from_slice(&hdr5.to_be_bytes());
        frame.extend_from_slice(sys_val);
        // TLV 8: Management Address (IPv4 10.10.0.1)
        let mgmt_val: &[u8] = &[5, 1, 10, 10, 0, 1, 2, 0, 0, 0, 1, 0];
        let hdr8 = (8u16 << 9) | (mgmt_val.len() as u16);
        frame.extend_from_slice(&hdr8.to_be_bytes());
        frame.extend_from_slice(mgmt_val);
        // End TLV
        frame.extend_from_slice(&[0, 0]);

        let (summary, layers, _) =
            dissect_frame(1, 1000, 0.0, 1, frame.len() as u32, &frame, None, true);
        assert_eq!(summary.protocol, "LLDP");
        assert!(summary.info.contains("Switch=CORE-SW-01"));
        assert!(summary.info.contains("Port=GE1/0/24"));
        assert!(summary.info.contains("Mgmt=10.10.0.1"));
        assert!(layers.iter().any(|l| l.proto_key == "lldp"));
    }

    #[test]
    fn dissects_dns_query_and_pcapng_roundtrip() {
        let mut dns = vec![
            0xab, 0xcd, // txid
            0x01, 0x00, // standard query
            0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        ];
        // example.com
        dns.extend_from_slice(&[7]);
        dns.extend_from_slice(b"example");
        dns.extend_from_slice(&[3]);
        dns.extend_from_slice(b"com");
        dns.push(0);
        dns.extend_from_slice(&[0, 1, 0, 1]); // A IN

        let mut udp = Vec::new();
        udp.extend_from_slice(&55555u16.to_be_bytes());
        udp.extend_from_slice(&53u16.to_be_bytes());
        udp.extend_from_slice(&((8 + dns.len()) as u16).to_be_bytes());
        udp.extend_from_slice(&[0, 0]);
        udp.extend_from_slice(&dns);

        let frame = build_eth_ipv4(17, [10, 0, 0, 2], [223, 5, 5, 5], &udp);
        let raw_frames = vec![RawCapturedFrame {
            link_type: 1,
            ts_ms: 1_750_000_000_123,
            orig_len: frame.len() as u32,
            data: frame,
        }];
        let encoded = encode_pcapng(&raw_frames);
        let (fmt, decoded) = parse_capture_bytes(&encoded).unwrap();
        assert_eq!(fmt, "pcapng");
        assert_eq!(decoded.len(), 1);
        assert_eq!(decoded[0].ts_ms, 1_750_000_000_123);

        let (summary, _, _) = dissect_frame(
            1,
            decoded[0].ts_ms,
            0.0,
            decoded[0].link_type,
            decoded[0].orig_len,
            &decoded[0].data,
            None,
            true,
        );
        assert_eq!(summary.protocol, "DNS");
        assert_eq!(summary.dns_query.as_deref(), Some("example.com"));
        assert!(summary.info.contains("example.com"));
    }

    #[test]
    fn validates_remote_bpf_against_shell_injection() {
        assert!(validate_remote_bpf("tcp port 443 and host 10.0.0.1").is_ok());
        assert!(validate_remote_bpf("port 80; rm -rf /").is_err());
        assert!(validate_remote_bpf("port 80 $(whoami)").is_err());
        assert!(validate_remote_bpf("port 80 ' && id").is_err());
    }

    #[test]
    fn validates_raw_hex_frame_for_packet_injection() {
        let valid_60 = "ff:ff:ff:ff:ff:ff 08:35:71:2e:49:13 08 06 ".to_string() + &"00".repeat(46);
        let parsed = parse_raw_hex_frame(&valid_60).unwrap();
        assert_eq!(parsed.len(), 60);
        assert!(parse_raw_hex_frame("00112233").is_err());
        assert!(parse_raw_hex_frame("zz1122334455667788990011223344").is_err());
        assert!(parse_raw_hex_frame(&"aa".repeat(1519)).is_err());
    }
}

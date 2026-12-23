use std::net::{Ipv4Addr, SocketAddrV4};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde::Serialize;
use tauri::ipc::Channel;
use tokio::net::{lookup_host, UdpSocket};
use tokio::task::JoinHandle;

use super::validate_host;

const NTP_EPOCH_OFFSET_SEC: u64 = 2_208_988_800; // 1900-01-01 -> 1970-01-01
const SENDER_PACKET_BYTES: usize = 48;
const REFLECTOR_MIN_BYTES: usize = 41;
const DEFAULT_ERR_ESTIMATE: u16 = 0x3FFF;

static TWAMP_PROBE_SEQ: AtomicU64 = AtomicU64::new(0);
static TWAMP_PROBE_CANCEL: AtomicBool = AtomicBool::new(false);

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TwampSample {
    pub seq: u32,
    pub ok: bool,
    pub rtt_ms: Option<f64>,
    pub reflector_proc_ms: Option<f64>,
    pub net_rtt_ms: Option<f64>,
    pub jitter_ms: Option<f64>,
    pub ttl: Option<u8>,
    pub note: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TwampProbeSummary {
    pub host: String,
    pub resolved_ip: String,
    pub port: u16,
    pub sent: u32,
    pub received: u32,
    pub loss_pct: f64,
    pub avg_rtt_ms: Option<f64>,
    pub min_rtt_ms: Option<f64>,
    pub max_rtt_ms: Option<f64>,
    pub avg_proc_ms: Option<f64>,
    pub jitter_ms: Option<f64>,
    pub cancelled: bool,
    pub samples: Vec<TwampSample>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "event", content = "data", rename_all = "camelCase")]
pub enum TwampStreamEvent {
    Sample(TwampSample),
    Done(TwampProbeSummary),
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TwampReflectorStatus {
    pub running: bool,
    pub port: u16,
    pub reflected_count: u64,
}

struct ReflectorRuntime {
    running: bool,
    port: u16,
    reflected: Arc<AtomicU64>,
    task: Option<JoinHandle<()>>,
}

impl Default for ReflectorRuntime {
    fn default() -> Self {
        Self {
            running: false,
            port: 8620,
            reflected: Arc::new(AtomicU64::new(0)),
            task: None,
        }
    }
}

fn reflector_state() -> &'static Mutex<ReflectorRuntime> {
    static STATE: OnceLock<Mutex<ReflectorRuntime>> = OnceLock::new();
    STATE.get_or_init(|| Mutex::new(ReflectorRuntime::default()))
}

pub fn system_time_to_ntp(t: SystemTime) -> (u32, u32) {
    let dur = t.duration_since(UNIX_EPOCH).unwrap_or_default();
    let ntp_sec = (dur.as_secs().wrapping_add(NTP_EPOCH_OFFSET_SEC)) as u32;
    let frac = ((dur.subsec_nanos() as u64 * (1u64 << 32)) / 1_000_000_000) as u32;
    (ntp_sec, frac)
}

pub fn ntp_to_epoch_ms(sec: u32, frac: u32) -> f64 {
    let unix_sec = (sec as i64) - (NTP_EPOCH_OFFSET_SEC as i64);
    (unix_sec as f64) * 1000.0 + ((frac as f64) / 4_294_967_296.0) * 1000.0
}

/// Encodes an RFC 5357 Appendix I unauthenticated TWAMP-Light sender packet.
pub fn encode_sender_packet(seq: u32, send_time: SystemTime) -> Vec<u8> {
    let mut buf = vec![0u8; SENDER_PACKET_BYTES];
    let (sec, frac) = system_time_to_ntp(send_time);
    buf[0..4].copy_from_slice(&seq.to_be_bytes());
    buf[4..8].copy_from_slice(&sec.to_be_bytes());
    buf[8..12].copy_from_slice(&frac.to_be_bytes());
    buf[12..14].copy_from_slice(&DEFAULT_ERR_ESTIMATE.to_be_bytes());
    buf
}

pub fn decode_sender_packet(data: &[u8]) -> Option<(u32, u32, u32, u16)> {
    if data.len() < 14 {
        return None;
    }
    let seq = u32::from_be_bytes([data[0], data[1], data[2], data[3]]);
    let sec = u32::from_be_bytes([data[4], data[5], data[6], data[7]]);
    let frac = u32::from_be_bytes([data[8], data[9], data[10], data[11]]);
    let err = u16::from_be_bytes([data[12], data[13]]);
    Some((seq, sec, frac, err))
}

/// Encodes an RFC 5357 Appendix I unauthenticated TWAMP-Light reflected packet.
#[allow(clippy::too_many_arguments)]
pub fn encode_reflected_packet(
    reflector_seq: u32,
    rx_time: SystemTime,
    tx_time: SystemTime,
    sender_seq: u32,
    sender_tx_sec: u32,
    sender_tx_frac: u32,
    sender_err: u16,
    sender_ttl: u8,
) -> Vec<u8> {
    let mut buf = vec![0u8; SENDER_PACKET_BYTES.max(REFLECTOR_MIN_BYTES)];
    let (rx_sec, rx_frac) = system_time_to_ntp(rx_time);
    let (tx_sec, tx_frac) = system_time_to_ntp(tx_time);

    buf[0..4].copy_from_slice(&reflector_seq.to_be_bytes());
    buf[4..8].copy_from_slice(&tx_sec.to_be_bytes());
    buf[8..12].copy_from_slice(&tx_frac.to_be_bytes());
    buf[12..14].copy_from_slice(&DEFAULT_ERR_ESTIMATE.to_be_bytes());
    // 14..16 MBZ
    buf[16..20].copy_from_slice(&rx_sec.to_be_bytes());
    buf[20..24].copy_from_slice(&rx_frac.to_be_bytes());
    buf[24..28].copy_from_slice(&sender_seq.to_be_bytes());
    buf[28..32].copy_from_slice(&sender_tx_sec.to_be_bytes());
    buf[32..36].copy_from_slice(&sender_tx_frac.to_be_bytes());
    buf[36..38].copy_from_slice(&sender_err.to_be_bytes());
    // 38..40 MBZ
    buf[40] = sender_ttl;
    buf
}

#[derive(Debug, Clone)]
pub struct DecodedReflected {
    pub reflector_seq: u32,
    pub reflector_tx_ms: f64,
    pub reflector_rx_ms: f64,
    pub sender_seq: u32,
    pub sender_tx_ms: f64,
    pub sender_ttl: u8,
}

pub fn decode_reflected_packet(data: &[u8]) -> Option<DecodedReflected> {
    if data.len() < REFLECTOR_MIN_BYTES {
        return None;
    }
    let u32_at = |o: usize| u32::from_be_bytes([data[o], data[o + 1], data[o + 2], data[o + 3]]);
    Some(DecodedReflected {
        reflector_seq: u32_at(0),
        reflector_tx_ms: ntp_to_epoch_ms(u32_at(4), u32_at(8)),
        reflector_rx_ms: ntp_to_epoch_ms(u32_at(16), u32_at(20)),
        sender_seq: u32_at(24),
        sender_tx_ms: ntp_to_epoch_ms(u32_at(28), u32_at(32)),
        sender_ttl: data[40],
    })
}

fn reflector_status_from(rt: &ReflectorRuntime) -> TwampReflectorStatus {
    TwampReflectorStatus {
        running: rt.running,
        port: rt.port,
        reflected_count: rt.reflected.load(Ordering::Relaxed),
    }
}

#[tauri::command]
pub async fn native_twamp_reflector_start(port: Option<u16>) -> Result<TwampReflectorStatus, String> {
    let bind_port = port.unwrap_or(8620);
    if let Ok(mut rt) = reflector_state().lock() {
        if let Some(h) = rt.task.take() {
            h.abort();
        }
        rt.running = false;
    }

    let sock = UdpSocket::bind(SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, bind_port))
        .await
        .map_err(|e| {
            if bind_port > 0 && bind_port < 1024 {
                format!("绑定 UDP {bind_port} 失败（标准 862 端口在非 root 下需权限，可改用 8620）：{e}")
            } else {
                format!("TWAMP 反射端绑定端口 {bind_port} 失败：{e}")
            }
        })?;
    let actual_port = sock.local_addr().map(|a| a.port()).unwrap_or(bind_port);
    let counter = Arc::new(AtomicU64::new(0));
    let counter_bg = Arc::clone(&counter);

    let handle = tokio::spawn(async move {
        let mut buf = [0u8; 2048];
        while let Ok((n, peer)) = sock.recv_from(&mut buf).await {
            let rx_time = SystemTime::now();
            if let Some((s_seq, s_sec, s_frac, s_err)) = decode_sender_packet(&buf[..n]) {
                let r_seq = counter_bg.fetch_add(1, Ordering::Relaxed) as u32;
                let reply = encode_reflected_packet(
                    r_seq,
                    rx_time,
                    SystemTime::now(),
                    s_seq,
                    s_sec,
                    s_frac,
                    s_err,
                    64,
                );
                let _ = sock.send_to(&reply, peer).await;
            }
        }
    });

    let mut rt = reflector_state()
        .lock()
        .map_err(|_| "反射端状态锁异常".to_string())?;
    rt.running = true;
    rt.port = actual_port;
    rt.reflected = counter;
    rt.task = Some(handle);
    Ok(reflector_status_from(&rt))
}

#[tauri::command]
pub fn native_twamp_reflector_stop() -> Result<TwampReflectorStatus, String> {
    let mut rt = reflector_state()
        .lock()
        .map_err(|_| "反射端状态锁异常".to_string())?;
    if let Some(h) = rt.task.take() {
        h.abort();
    }
    rt.running = false;
    Ok(reflector_status_from(&rt))
}

#[tauri::command]
pub fn native_twamp_reflector_status() -> Result<TwampReflectorStatus, String> {
    let rt = reflector_state()
        .lock()
        .map_err(|_| "反射端状态锁异常".to_string())?;
    Ok(reflector_status_from(&rt))
}

#[tauri::command]
pub fn native_twamp_probe_cancel() {
    TWAMP_PROBE_CANCEL.store(true, Ordering::SeqCst);
}

fn is_probe_cancelled(session_id: u64) -> bool {
    TWAMP_PROBE_CANCEL.load(Ordering::SeqCst)
        || TWAMP_PROBE_SEQ.load(Ordering::SeqCst) != session_id
}

#[tauri::command]
pub async fn native_twamp_probe_stream(
    host: String,
    port: u16,
    count: Option<u16>,
    interval_ms: Option<u64>,
    timeout_ms: Option<u64>,
    on_event: Channel<TwampStreamEvent>,
) -> Result<TwampProbeSummary, String> {
    let clean_host = validate_host(&host)?;
    if port == 0 {
        return Err("反射端端口必须在 1–65535 之间".to_string());
    }
    let total = count.unwrap_or(15).clamp(1, 200) as u32;
    let interval = Duration::from_millis(interval_ms.unwrap_or(250).clamp(50, 5000));
    let timeout = Duration::from_millis(timeout_ms.unwrap_or(1500).clamp(200, 10_000));

    let session_id = TWAMP_PROBE_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
    TWAMP_PROBE_CANCEL.store(false, Ordering::SeqCst);

    let addr_target = if clean_host.contains(':') && !clean_host.starts_with('[') {
        format!("[{clean_host}]:{port}")
    } else {
        format!("{clean_host}:{port}")
    };
    let remote = tokio::time::timeout(Duration::from_secs(4), lookup_host(addr_target))
        .await
        .map_err(|_| "DNS 解析超时".to_string())?
        .map_err(|e| format!("DNS 解析失败：{e}"))?
        .next()
        .ok_or_else(|| "未解析到目标 IP".to_string())?;

    let bind_addr = if remote.is_ipv6() { "[::]:0" } else { "0.0.0.0:0" };
    let sock = UdpSocket::bind(bind_addr)
        .await
        .map_err(|e| format!("无法绑定本地 UDP 探测套接字：{e}"))?;
    sock.connect(remote)
        .await
        .map_err(|e| format!("连接反射端失败：{e}"))?;

    let mut samples: Vec<TwampSample> = Vec::with_capacity(total as usize);
    let mut rtts: Vec<f64> = Vec::new();
    let mut procs: Vec<f64> = Vec::new();
    let mut last_rtt: Option<f64> = None;
    let mut jitter = 0.0f64;
    let mut recv_buf = [0u8; 512];
    let mut cancelled = false;

    for seq in 0..total {
        if is_probe_cancelled(session_id) {
            cancelled = true;
            break;
        }
        let t0 = Instant::now();
        let pkt = encode_sender_packet(seq, SystemTime::now());
        if let Err(e) = sock.send(&pkt).await {
            let sample = TwampSample {
                seq: seq + 1,
                ok: false,
                rtt_ms: None,
                reflector_proc_ms: None,
                net_rtt_ms: None,
                jitter_ms: None,
                ttl: None,
                note: format!("发送失败：{e}"),
            };
            let _ = on_event.send(TwampStreamEvent::Sample(sample.clone()));
            samples.push(sample);
            continue;
        }

        let deadline = tokio::time::Instant::now() + timeout;
        let mut matched: Option<(DecodedReflected, f64)> = None;

        while tokio::time::Instant::now() < deadline {
            let rem = deadline.saturating_duration_since(tokio::time::Instant::now());
            match tokio::time::timeout(rem, sock.recv(&mut recv_buf)).await {
                Ok(Ok(n)) => {
                    let rtt = (t0.elapsed().as_secs_f64() * 1000.0 * 100.0).round() / 100.0;
                    if let Some(dec) = decode_reflected_packet(&recv_buf[..n]) {
                        if dec.sender_seq == seq {
                            matched = Some((dec, rtt));
                            break;
                        }
                    }
                }
                _ => break,
            }
        }

        let sample = if let Some((dec, rtt_ms)) = matched {
            let raw_proc = (dec.reflector_tx_ms - dec.reflector_rx_ms).max(0.0);
            let proc_ms = (raw_proc * 100.0).round() / 100.0;
            let net_rtt = ((rtt_ms - proc_ms).max(0.0) * 100.0).round() / 100.0;

            if let Some(prev) = last_rtt {
                let diff = (net_rtt - prev).abs();
                // RFC 3550 exponential smoothing jitter
                jitter += (diff - jitter) / 16.0;
            }
            last_rtt = Some(net_rtt);
            rtts.push(net_rtt);
            procs.push(proc_ms);

            TwampSample {
                seq: seq + 1,
                ok: true,
                rtt_ms: Some(rtt_ms),
                reflector_proc_ms: Some(proc_ms),
                net_rtt_ms: Some(net_rtt),
                jitter_ms: Some((jitter * 100.0).round() / 100.0),
                ttl: Some(dec.sender_ttl),
                note: format!("反射序号 #{} · 扣除反射耗时 {:.2}ms", dec.reflector_seq, proc_ms),
            }
        } else {
            TwampSample {
                seq: seq + 1,
                ok: false,
                rtt_ms: None,
                reflector_proc_ms: None,
                net_rtt_ms: None,
                jitter_ms: None,
                ttl: None,
                note: format!("超时（>{}ms 无反射回包）", timeout.as_millis()),
            }
        };

        let _ = on_event.send(TwampStreamEvent::Sample(sample.clone()));
        samples.push(sample);

        if seq + 1 < total {
            let spent = t0.elapsed();
            if spent < interval {
                tokio::time::sleep(interval - spent).await;
            }
        }
    }

    let sent = samples.len() as u32;
    let received = rtts.len() as u32;
    let loss_pct = if sent == 0 {
        0.0
    } else {
        (((sent - received) as f64 / sent as f64) * 1000.0).round() / 10.0
    };
    let avg_rtt_ms = if rtts.is_empty() {
        None
    } else {
        Some(((rtts.iter().sum::<f64>() / rtts.len() as f64) * 100.0).round() / 100.0)
    };
    let min_rtt_ms = rtts.iter().copied().reduce(f64::min);
    let max_rtt_ms = rtts.iter().copied().reduce(f64::max);
    let avg_proc_ms = if procs.is_empty() {
        None
    } else {
        Some(((procs.iter().sum::<f64>() / procs.len() as f64) * 100.0).round() / 100.0)
    };
    let jitter_ms = if rtts.len() >= 2 {
        Some((jitter * 100.0).round() / 100.0)
    } else {
        None
    };

    let summary = TwampProbeSummary {
        host: clean_host,
        resolved_ip: remote.ip().to_string(),
        port,
        sent,
        received,
        loss_pct,
        avg_rtt_ms,
        min_rtt_ms,
        max_rtt_ms,
        avg_proc_ms,
        jitter_ms,
        cancelled,
        samples,
    };

    let _ = on_event.send(TwampStreamEvent::Done(summary.clone()));
    Ok(summary)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encodes_and_decodes_rfc5357_packets() {
        let t1 = SystemTime::now();
        let pkt = encode_sender_packet(42, t1);
        assert_eq!(pkt.len(), SENDER_PACKET_BYTES);
        let (seq, sec, frac, err) = decode_sender_packet(&pkt).unwrap();
        assert_eq!(seq, 42);
        assert_eq!(err, DEFAULT_ERR_ESTIMATE);

        let rx = SystemTime::now();
        let tx = rx + Duration::from_millis(2);
        let refl = encode_reflected_packet(7, rx, tx, seq, sec, frac, err, 63);
        let dec = decode_reflected_packet(&refl).unwrap();
        assert_eq!(dec.reflector_seq, 7);
        assert_eq!(dec.sender_seq, 42);
        assert_eq!(dec.sender_ttl, 63);
        let proc = dec.reflector_tx_ms - dec.reflector_rx_ms;
        assert!((proc - 2.0).abs() < 0.25);
    }
}

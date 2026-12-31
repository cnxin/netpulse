use std::collections::HashMap;
use std::fs::{self, File};
use std::io::Write;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, SocketAddrV4};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use futures_util::StreamExt;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::{lookup_host, TcpListener, TcpStream, UdpSocket};
use tokio::task::JoinHandle;

use super::http_proxy::build_configured_client;
use super::{configure_hidden_command, decode_os_bytes, validate_host};
use crate::updater::{
    build_mirrored_url, compute_file_sha256, parse_api_digest_sha256, resolve_updates_dir,
    DownloadProgressEvent,
};

const MAGIC_UPLOAD: &[u8; 4] = b"NPBU";
const MAGIC_DOWNLOAD: &[u8; 4] = b"NPBD";
const MAGIC_UDP_DATA: &[u8; 4] = b"NPB2";
const MAGIC_UDP_STAT: &[u8; 4] = b"NPBS";
const CHUNK_SIZE: usize = 64 * 1024;

static BENCH_RUN_SEQ: AtomicU64 = AtomicU64::new(0);
static BENCH_CANCEL_FLAG: AtomicBool = AtomicBool::new(false);

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BenchServerStatus {
    pub running: bool,
    pub port: u16,
    pub auth_enabled: bool,
    pub total_sessions: u64,
    pub total_bytes_rx: u64,
    pub total_bytes_tx: u64,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BenchRunRequest {
    pub host: String,
    pub port: Option<u16>,
    /// `"tcp"` | `"udp"`
    pub protocol: Option<String>,
    /// `"upload"` | `"download"` | `"bidir"`
    pub direction: Option<String>,
    /// `1..=16` parallel TCP streams
    pub streams: Option<usize>,
    /// Test duration in seconds (`1..=60`)
    pub duration_sec: Option<u64>,
    /// Target UDP bitrate in Mbps (`1..=1000`)
    pub udp_bitrate_mbps: Option<f64>,
    /// UDP packet size (`64..=1450`)
    pub udp_packet_bytes: Option<usize>,
    /// Optional shared secret token (in-memory only)
    pub token: Option<String>,
    /// Optional DSCP / TOS byte (0..=255) for iperf3 `-S`
    #[serde(default)]
    pub dscp: Option<u8>,
    /// Optional TCP window size in KB for iperf3 `-w`
    #[serde(default)]
    pub window_kb: Option<u32>,
    /// Optional TCP MSS in bytes for iperf3 `-M`
    #[serde(default)]
    pub mss: Option<u16>,
    /// Optional user-specified iperf3 binary path
    #[serde(default)]
    pub custom_iperf3_path: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BenchIntervalSample {
    pub second: u32,
    pub upload_mbps: f64,
    pub download_mbps: f64,
    pub total_mbps: f64,
    pub bytes_interval: u64,
    pub udp_loss_pct: Option<f64>,
    pub udp_jitter_ms: Option<f64>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BenchSummary {
    pub engine: String,
    pub host: String,
    pub resolved_ip: String,
    pub port: u16,
    pub protocol: String,
    pub direction: String,
    pub streams: usize,
    pub duration_ms: u64,
    pub total_bytes: u64,
    pub upload_mbps: f64,
    pub download_mbps: f64,
    pub avg_mbps: f64,
    pub peak_mbps: f64,
    pub udp_sent: Option<u64>,
    pub udp_received: Option<u64>,
    pub udp_lost: Option<u64>,
    pub udp_out_of_order: Option<u64>,
    pub udp_loss_pct: Option<f64>,
    pub udp_jitter_ms: Option<f64>,
    pub cancelled: bool,
    pub intervals: Vec<BenchIntervalSample>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase", tag = "event", content = "data")]
pub enum BenchStreamEvent {
    Interval(BenchIntervalSample),
    Done(Box<BenchSummary>),
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Iperf3CheckResult {
    pub available: bool,
    pub version_line: Option<String>,
    pub binary_path: Option<String>,
    /// `"custom"` | `"managed"` | `"system"` | `"missing"`
    pub source: String,
    pub tools_dir: String,
    pub can_auto_install: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Iperf3ServerStatus {
    pub running: bool,
    pub port: u16,
    pub pid: Option<u32>,
    pub binary_path: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NdrRunRequest {
    pub host: String,
    pub port: Option<u16>,
    pub min_mbps: Option<f64>,
    pub max_mbps: Option<f64>,
    pub steps: Option<usize>,
    pub step_duration_sec: Option<u64>,
    pub max_loss_pct: Option<f64>,
    pub udp_packet_bytes: Option<usize>,
    pub token: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NdrStepResult {
    pub step: usize,
    pub target_mbps: f64,
    pub achieved_mbps: f64,
    pub loss_pct: f64,
    pub jitter_ms: Option<f64>,
    pub passed: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NdrSummary {
    pub host: String,
    pub resolved_ip: String,
    pub port: u16,
    pub max_loss_pct_threshold: f64,
    pub ndr_mbps: f64,
    pub cancelled: bool,
    pub steps: Vec<NdrStepResult>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase", tag = "event", content = "data")]
pub enum NdrStreamEvent {
    Step(NdrStepResult),
    Done(NdrSummary),
}

struct ServerRuntime {
    running: bool,
    port: u16,
    auth_enabled: bool,
    sessions: Arc<AtomicU64>,
    bytes_rx: Arc<AtomicU64>,
    bytes_tx: Arc<AtomicU64>,
    tcp_task: Option<JoinHandle<()>>,
    udp_task: Option<JoinHandle<()>>,
}

static BENCH_SERVER: OnceLock<Mutex<ServerRuntime>> = OnceLock::new();

fn server_state() -> &'static Mutex<ServerRuntime> {
    BENCH_SERVER.get_or_init(|| {
        Mutex::new(ServerRuntime {
            running: false,
            port: 5209,
            auth_enabled: false,
            sessions: Arc::new(AtomicU64::new(0)),
            bytes_rx: Arc::new(AtomicU64::new(0)),
            bytes_tx: Arc::new(AtomicU64::new(0)),
            tcp_task: None,
            udp_task: None,
        })
    })
}

fn token_digest_u64(token: Option<&str>) -> u64 {
    let clean = token.unwrap_or("").trim();
    if clean.is_empty() {
        return 0;
    }
    let hash = Sha256::digest(clean.as_bytes());
    u64::from_be_bytes([
        hash[0], hash[1], hash[2], hash[3], hash[4], hash[5], hash[6], hash[7],
    ])
}

fn status_from(rt: &ServerRuntime) -> BenchServerStatus {
    BenchServerStatus {
        running: rt.running,
        port: rt.port,
        auth_enabled: rt.auth_enabled,
        total_sessions: rt.sessions.load(Ordering::Relaxed),
        total_bytes_rx: rt.bytes_rx.load(Ordering::Relaxed),
        total_bytes_tx: rt.bytes_tx.load(Ordering::Relaxed),
    }
}

struct UdpSessionTrack {
    received: u64,
    highest_seq: u32,
    out_of_order: u64,
    total_bytes: u64,
    last_transit_us: Option<i64>,
    jitter_us: f64,
    last_seen: Instant,
}

pub async fn native_bench_server_start(
    port: Option<u16>,
    token: Option<String>,
) -> Result<BenchServerStatus, String> {
    let bind_port = port.unwrap_or(5209);
    let _ = native_bench_server_stop();

    let addr = SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, bind_port);
    let tcp_listener = TcpListener::bind(addr)
        .await
        .map_err(|e| format!("绑定打流 TCP 端口 {bind_port} 失败：{e}"))?;
    let actual_port = tcp_listener.local_addr().map(|a| a.port()).unwrap_or(bind_port);
    let udp_sock = UdpSocket::bind(SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, actual_port))
        .await
        .map_err(|e| format!("绑定打流 UDP 端口 {actual_port} 失败：{e}"))?;

    let expected_tok = token_digest_u64(token.as_deref());
    let auth_enabled = expected_tok != 0;
    let sessions = Arc::new(AtomicU64::new(0));
    let bytes_rx = Arc::new(AtomicU64::new(0));
    let bytes_tx = Arc::new(AtomicU64::new(0));

    // TCP multi-stream server loop
    let s_tcp = Arc::clone(&sessions);
    let rx_tcp = Arc::clone(&bytes_rx);
    let tx_tcp = Arc::clone(&bytes_tx);
    let tcp_task = tokio::spawn(async move {
        while let Ok((mut stream, _peer)) = tcp_listener.accept().await {
            let _ = stream.set_nodelay(true);
            let s_c = Arc::clone(&s_tcp);
            let rx_c = Arc::clone(&rx_tcp);
            let tx_c = Arc::clone(&tx_tcp);
            tokio::spawn(async move {
                let mut hdr = [0u8; 16];
                if tokio::time::timeout(Duration::from_secs(5), stream.read_exact(&mut hdr))
                    .await
                    .is_err()
                {
                    return;
                }
                let tok = u64::from_be_bytes([
                    hdr[4], hdr[5], hdr[6], hdr[7], hdr[8], hdr[9], hdr[10], hdr[11],
                ]);
                if expected_tok != 0 && tok != expected_tok {
                    let _ = stream.write_all(b"AUTH").await;
                    return;
                }
                let dur_ms = u32::from_be_bytes([hdr[12], hdr[13], hdr[14], hdr[15]]).clamp(500, 65_000);
                s_c.fetch_add(1, Ordering::Relaxed);

                if &hdr[0..4] == MAGIC_UPLOAD {
                    if stream.write_all(b"OKAY").await.is_err() {
                        return;
                    }
                    let mut buf = vec![0u8; CHUNK_SIZE];
                    let deadline = tokio::time::Instant::now() + Duration::from_millis(dur_ms as u64 + 4000);
                    while tokio::time::Instant::now() < deadline {
                        match tokio::time::timeout(Duration::from_secs(3), stream.read(&mut buf)).await {
                            Ok(Ok(0)) | Err(_) => break,
                            Ok(Ok(n)) => {
                                rx_c.fetch_add(n as u64, Ordering::Relaxed);
                            }
                            Ok(Err(_)) => break,
                        }
                    }
                } else if &hdr[0..4] == MAGIC_DOWNLOAD {
                    if stream.write_all(b"OKAY").await.is_err() {
                        return;
                    }
                    let payload = vec![0x5Au8; CHUNK_SIZE];
                    let deadline = tokio::time::Instant::now() + Duration::from_millis(dur_ms as u64);
                    while tokio::time::Instant::now() < deadline {
                        match tokio::time::timeout(Duration::from_secs(3), stream.write(&payload)).await {
                            Ok(Ok(0)) | Ok(Err(_)) | Err(_) => break,
                            Ok(Ok(n)) => {
                                tx_c.fetch_add(n as u64, Ordering::Relaxed);
                            }
                        }
                    }
                    let _ = stream.shutdown().await;
                }
            });
        }
    });

    // UDP paced packet sink + RFC 3550 jitter & loss tracker
    let rx_udp = Arc::clone(&bytes_rx);
    let s_udp = Arc::clone(&sessions);
    let udp_task = tokio::spawn(async move {
        let mut buf = vec![0u8; 4096];
        let mut tracks: HashMap<u64, UdpSessionTrack> = HashMap::new();
        while let Ok((n, peer)) = udp_sock.recv_from(&mut buf).await {
            if n < 24 {
                continue;
            }
            let magic = &buf[0..4];
            let sid = u64::from_be_bytes([
                buf[4], buf[5], buf[6], buf[7], buf[8], buf[9], buf[10], buf[11],
            ]);
            let tok_low = u32::from_be_bytes([buf[12], buf[13], buf[14], buf[15]]);
            if expected_tok != 0 && tok_low != (expected_tok as u32) {
                continue;
            }

            if magic == MAGIC_UDP_DATA {
                let seq = u32::from_be_bytes([buf[16], buf[17], buf[18], buf[19]]);
                let send_us = u32::from_be_bytes([buf[20], buf[21], buf[22], buf[23]]) as i64;
                let now_us = (SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .map(|d| d.as_micros())
                    .unwrap_or(0)
                    & 0xFFFF_FFFF) as i64;

                rx_udp.fetch_add(n as u64, Ordering::Relaxed);
                let is_new = !tracks.contains_key(&sid);
                if is_new {
                    s_udp.fetch_add(1, Ordering::Relaxed);
                    // Prune stale sessions older than 90s
                    tracks.retain(|_, v| v.last_seen.elapsed() < Duration::from_secs(90));
                }
                let tr = tracks.entry(sid).or_insert_with(|| UdpSessionTrack {
                    received: 0,
                    highest_seq: 0,
                    out_of_order: 0,
                    total_bytes: 0,
                    last_transit_us: None,
                    jitter_us: 0.0,
                    last_seen: Instant::now(),
                });
                tr.received += 1;
                tr.total_bytes += n as u64;
                tr.last_seen = Instant::now();
                if seq < tr.highest_seq {
                    tr.out_of_order += 1;
                } else {
                    tr.highest_seq = seq;
                }
                let transit = now_us.wrapping_sub(send_us);
                if let Some(prev) = tr.last_transit_us {
                    let d = (transit - prev).abs() as f64;
                    if d < 5_000_000.0 {
                        tr.jitter_us += (d - tr.jitter_us) / 16.0;
                    }
                }
                tr.last_transit_us = Some(transit);
            } else if magic == MAGIC_UDP_STAT {
                if let Some(tr) = tracks.get(&sid) {
                    let mut reply = [0u8; 36];
                    reply[0..4].copy_from_slice(MAGIC_UDP_STAT);
                    reply[4..12].copy_from_slice(&tr.received.to_be_bytes());
                    reply[12..20].copy_from_slice(&tr.out_of_order.to_be_bytes());
                    reply[20..28].copy_from_slice(&tr.total_bytes.to_be_bytes());
                    reply[28..36].copy_from_slice(&(tr.jitter_us.round() as u64).to_be_bytes());
                    let _ = udp_sock.send_to(&reply, peer).await;
                }
            }
        }
    });

    let mut rt = server_state().lock().map_err(|_| "打流服务端锁异常".to_string())?;
    rt.running = true;
    rt.port = actual_port;
    rt.auth_enabled = auth_enabled;
    rt.sessions = sessions;
    rt.bytes_rx = bytes_rx;
    rt.bytes_tx = bytes_tx;
    rt.tcp_task = Some(tcp_task);
    rt.udp_task = Some(udp_task);
    Ok(status_from(&rt))
}

pub fn native_bench_server_stop() -> Result<BenchServerStatus, String> {
    let mut rt = server_state().lock().map_err(|_| "打流服务端锁异常".to_string())?;
    if let Some(h) = rt.tcp_task.take() {
        h.abort();
    }
    if let Some(h) = rt.udp_task.take() {
        h.abort();
    }
    rt.running = false;
    Ok(status_from(&rt))
}

pub fn native_bench_server_status() -> Result<BenchServerStatus, String> {
    let rt = server_state().lock().map_err(|_| "打流服务端锁异常".to_string())?;
    Ok(status_from(&rt))
}

pub fn native_bench_cancel() {
    BENCH_CANCEL_FLAG.store(true, Ordering::SeqCst);
}

fn is_bench_cancelled(session_id: u64) -> bool {
    BENCH_CANCEL_FLAG.load(Ordering::SeqCst) || BENCH_RUN_SEQ.load(Ordering::SeqCst) != session_id
}

pub async fn native_bench_run_stream<F>(
    req: BenchRunRequest,
    on_event: F,
) -> Result<BenchSummary, String>
where
    F: Fn(BenchStreamEvent) + Send + Sync,
{
    let clean_host = validate_host(&req.host)?;
    let port = req.port.unwrap_or(5209);
    if port == 0 {
        return Err("目标端口必须在 1–65535 之间".to_string());
    }
    let protocol = req
        .protocol
        .as_deref()
        .unwrap_or("tcp")
        .trim()
        .to_ascii_lowercase();
    let direction = req
        .direction
        .as_deref()
        .unwrap_or("upload")
        .trim()
        .to_ascii_lowercase();
    let streams = req.streams.unwrap_or(4).clamp(1, 16);
    let duration_sec = req.duration_sec.unwrap_or(10).clamp(1, 60);
    let tok = token_digest_u64(req.token.as_deref());

    let session_id = BENCH_RUN_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
    BENCH_CANCEL_FLAG.store(false, Ordering::SeqCst);

    let lookup_target = if clean_host.contains(':') && !clean_host.starts_with('[') {
        format!("[{clean_host}]:{port}")
    } else {
        format!("{clean_host}:{port}")
    };
    let remote: SocketAddr = tokio::time::timeout(Duration::from_secs(4), lookup_host(&lookup_target))
        .await
        .map_err(|_| "目标 DNS 解析超时".to_string())?
        .map_err(|e| format!("目标 DNS 解析失败：{e}"))?
        .next()
        .ok_or_else(|| "未解析到目标 IP".to_string())?;

    if protocol == "udp" {
        return run_udp_bench(
            clean_host,
            remote,
            duration_sec,
            req.udp_bitrate_mbps.unwrap_or(50.0).clamp(1.0, 1000.0),
            req.udp_packet_bytes.unwrap_or(1200).clamp(64, 1450),
            tok,
            session_id,
            &on_event,
        )
        .await;
    }

    // TCP multi-stream Upload / Download / Bidirectional benchmark
    let up_bytes = Arc::new(AtomicU64::new(0));
    let dn_bytes = Arc::new(AtomicU64::new(0));
    let dur_ms = (duration_sec * 1000) as u32;
    let started = Instant::now();
    let deadline = tokio::time::Instant::now() + Duration::from_secs(duration_sec);

    let do_up = direction == "upload" || direction == "bidir";
    let do_dn = direction == "download" || direction == "bidir";

    let mut workers = Vec::new();
    let spawn_stream = |is_upload: bool| -> JoinHandle<Result<(), String>> {
        let up_c = Arc::clone(&up_bytes);
        let dn_c = Arc::clone(&dn_bytes);
        tokio::spawn(async move {
            let mut stream = tokio::time::timeout(Duration::from_secs(4), TcpStream::connect(remote))
                .await
                .map_err(|_| format!("连接打流服务端 {remote} 超时"))?
                .map_err(|e| format!("连接打流服务端 {remote} 失败：{e}"))?;
            let _ = stream.set_nodelay(true);

            let mut hdr = [0u8; 16];
            hdr[0..4].copy_from_slice(if is_upload { MAGIC_UPLOAD } else { MAGIC_DOWNLOAD });
            hdr[4..12].copy_from_slice(&tok.to_be_bytes());
            hdr[12..16].copy_from_slice(&dur_ms.to_be_bytes());
            stream
                .write_all(&hdr)
                .await
                .map_err(|e| format!("发送打流握手失败：{e}"))?;

            let mut ack = [0u8; 4];
            tokio::time::timeout(Duration::from_secs(4), stream.read_exact(&mut ack))
                .await
                .map_err(|_| "等待打流服务端握手响应超时".to_string())?
                .map_err(|e| format!("读取打流握手响应失败：{e}"))?;
            if &ack == b"AUTH" {
                return Err("服务端鉴权失败：Token 不匹配".to_string());
            }
            if &ack != b"OKAY" {
                return Err("服务端返回非预期握手协议".to_string());
            }

            if is_upload {
                let payload = vec![0xA5u8; CHUNK_SIZE];
                while tokio::time::Instant::now() < deadline && !is_bench_cancelled(session_id) {
                    match tokio::time::timeout(Duration::from_secs(2), stream.write(&payload)).await {
                        Ok(Ok(0)) | Ok(Err(_)) | Err(_) => break,
                        Ok(Ok(n)) => {
                            up_c.fetch_add(n as u64, Ordering::Relaxed);
                        }
                    }
                }
                let _ = stream.shutdown().await;
            } else {
                let mut buf = vec![0u8; CHUNK_SIZE];
                while tokio::time::Instant::now() < deadline + Duration::from_secs(1)
                    && !is_bench_cancelled(session_id)
                {
                    match tokio::time::timeout(Duration::from_secs(2), stream.read(&mut buf)).await {
                        Ok(Ok(0)) | Ok(Err(_)) | Err(_) => break,
                        Ok(Ok(n)) => {
                            dn_c.fetch_add(n as u64, Ordering::Relaxed);
                        }
                    }
                }
            }
            Ok(())
        })
    };

    for _ in 0..streams {
        if do_up {
            workers.push(spawn_stream(true));
        }
        if do_dn {
            workers.push(spawn_stream(false));
        }
    }

    let mut intervals = Vec::new();
    let mut prev_up = 0u64;
    let mut prev_dn = 0u64;
    let mut peak_mbps = 0.0f64;

    for sec in 1..=duration_sec as u32 {
        tokio::time::sleep(Duration::from_secs(1)).await;
        let cur_up = up_bytes.load(Ordering::Relaxed);
        let cur_dn = dn_bytes.load(Ordering::Relaxed);
        let d_up = cur_up.saturating_sub(prev_up);
        let d_dn = cur_dn.saturating_sub(prev_dn);
        prev_up = cur_up;
        prev_dn = cur_dn;

        let up_mbps = ((d_up as f64 * 8.0 / 1_000_000.0) * 100.0).round() / 100.0;
        let dn_mbps = ((d_dn as f64 * 8.0 / 1_000_000.0) * 100.0).round() / 100.0;
        let tot_mbps = ((up_mbps + dn_mbps) * 100.0).round() / 100.0;
        peak_mbps = peak_mbps.max(tot_mbps);

        let sample = BenchIntervalSample {
            second: sec,
            upload_mbps: up_mbps,
            download_mbps: dn_mbps,
            total_mbps: tot_mbps,
            bytes_interval: d_up + d_dn,
            udp_loss_pct: None,
            udp_jitter_ms: None,
        };
        on_event(BenchStreamEvent::Interval(sample.clone()));
        intervals.push(sample);

        if is_bench_cancelled(session_id) {
            break;
        }
    }

    let mut first_err: Option<String> = None;
    for w in workers {
        if let Ok(Err(e)) = w.await {
            if first_err.is_none() {
                first_err = Some(e);
            }
        }
    }

    let total_up = up_bytes.load(Ordering::Relaxed);
    let total_dn = dn_bytes.load(Ordering::Relaxed);
    let total_bytes = total_up + total_dn;
    if total_bytes == 0 {
        if let Some(e) = first_err {
            return Err(e);
        }
    }

    let elapsed_ms = started.elapsed().as_millis().max(1) as u64;
    let secs_f = elapsed_ms as f64 / 1000.0;
    let upload_mbps = ((total_up as f64 * 8.0 / 1_000_000.0 / secs_f) * 100.0).round() / 100.0;
    let download_mbps = ((total_dn as f64 * 8.0 / 1_000_000.0 / secs_f) * 100.0).round() / 100.0;
    let avg_mbps = ((upload_mbps + download_mbps) * 100.0).round() / 100.0;

    let summary = BenchSummary {
        engine: "NetPulse Rust Native".to_string(),
        host: clean_host,
        resolved_ip: remote.ip().to_string(),
        port,
        protocol: "tcp".to_string(),
        direction,
        streams,
        duration_ms: elapsed_ms,
        total_bytes,
        upload_mbps,
        download_mbps,
        avg_mbps,
        peak_mbps: peak_mbps.max(avg_mbps),
        udp_sent: None,
        udp_received: None,
        udp_lost: None,
        udp_out_of_order: None,
        udp_loss_pct: None,
        udp_jitter_ms: None,
        cancelled: is_bench_cancelled(session_id),
        intervals,
    };
    on_event(BenchStreamEvent::Done(Box::new(summary.clone())));
    Ok(summary)
}

#[allow(clippy::too_many_arguments)]
async fn run_udp_bench<F>(
    clean_host: String,
    remote: SocketAddr,
    duration_sec: u64,
    bitrate_mbps: f64,
    pkt_size: usize,
    tok: u64,
    session_id: u64,
    on_event: &F,
) -> Result<BenchSummary, String>
where
    F: Fn(BenchStreamEvent) + Send + Sync,
{
    let bind = match remote.ip() {
        IpAddr::V4(_) => "0.0.0.0:0",
        IpAddr::V6(_) => "[::]:0",
    };
    let sock = UdpSocket::bind(bind)
        .await
        .map_err(|e| format!("绑定 UDP 套接字失败：{e}"))?;
    sock.connect(remote)
        .await
        .map_err(|e| format!("连接 UDP 打流服务端失败：{e}"))?;

    let sid: u64 = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos() as u64)
        .unwrap_or(session_id)
        ^ (session_id << 32);

    let target_bps = bitrate_mbps * 1_000_000.0 / 8.0;
    let pkt_per_sec = (target_bps / pkt_size as f64).max(1.0);
    let mut pkt = vec![0x33u8; pkt_size];
    pkt[0..4].copy_from_slice(MAGIC_UDP_DATA);
    pkt[4..12].copy_from_slice(&sid.to_be_bytes());
    pkt[12..16].copy_from_slice(&(tok as u32).to_be_bytes());

    let started = Instant::now();
    let mut sent_pkts: u64 = 0;
    let mut sent_bytes: u64 = 0;
    let mut intervals = Vec::new();
    let mut peak_mbps = 0.0f64;

    for sec in 1..=duration_sec as u32 {
        if is_bench_cancelled(session_id) {
            break;
        }
        let sec_start = Instant::now();
        let pkts_this_sec = pkt_per_sec.round() as u64;
        let batch_size = (pkts_this_sec / 20).max(1);
        let mut sec_bytes: u64 = 0;

        for i in 0..pkts_this_sec {
            if is_bench_cancelled(session_id) {
                break;
            }
            sent_pkts += 1;
            let now_us = (SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_micros())
                .unwrap_or(0)
                & 0xFFFF_FFFF) as u32;
            pkt[16..20].copy_from_slice(&(sent_pkts as u32).to_be_bytes());
            pkt[20..24].copy_from_slice(&now_us.to_be_bytes());
            if let Ok(n) = sock.send(&pkt).await {
                sent_bytes += n as u64;
                sec_bytes += n as u64;
            }
            if (i + 1) % batch_size == 0 {
                let target_elapsed =
                    Duration::from_secs_f64((i + 1) as f64 / pkts_this_sec.max(1) as f64);
                let actual = sec_start.elapsed();
                if target_elapsed > actual {
                    tokio::time::sleep(target_elapsed - actual).await;
                }
            }
        }
        let rem = Duration::from_secs(1).saturating_sub(sec_start.elapsed());
        if !rem.is_zero() {
            tokio::time::sleep(rem).await;
        }
        let mbps = ((sec_bytes as f64 * 8.0 / 1_000_000.0) * 100.0).round() / 100.0;
        peak_mbps = peak_mbps.max(mbps);
        let sample = BenchIntervalSample {
            second: sec,
            upload_mbps: mbps,
            download_mbps: 0.0,
            total_mbps: mbps,
            bytes_interval: sec_bytes,
            udp_loss_pct: None,
            udp_jitter_ms: None,
        };
        on_event(BenchStreamEvent::Interval(sample.clone()));
        intervals.push(sample);
    }

    // Query server for UDP received/loss/jitter stats (3 quick retries)
    let mut stat_req = [0u8; 24];
    stat_req[0..4].copy_from_slice(MAGIC_UDP_STAT);
    stat_req[4..12].copy_from_slice(&sid.to_be_bytes());
    stat_req[12..16].copy_from_slice(&(tok as u32).to_be_bytes());

    let mut srv_stats: Option<(u64, u64, u64, u64)> = None;
    let mut reply_buf = [0u8; 64];
    for _ in 0..3 {
        let _ = sock.send(&stat_req).await;
        if let Ok(Ok(n)) = tokio::time::timeout(Duration::from_millis(600), sock.recv(&mut reply_buf)).await {
            if n >= 36 && &reply_buf[0..4] == MAGIC_UDP_STAT {
                let rcv = u64::from_be_bytes(reply_buf[4..12].try_into().unwrap());
                let ooo = u64::from_be_bytes(reply_buf[12..20].try_into().unwrap());
                let bytes = u64::from_be_bytes(reply_buf[20..28].try_into().unwrap());
                let jitter_us = u64::from_be_bytes(reply_buf[28..36].try_into().unwrap());
                srv_stats = Some((rcv, ooo, bytes, jitter_us));
                break;
            }
        }
    }

    let elapsed_ms = started.elapsed().as_millis().max(1) as u64;
    let secs_f = elapsed_ms as f64 / 1000.0;
    let (rcv, lost, ooo, loss_pct, jitter_ms, eff_bytes) = if let Some((r, o, b, jus)) = srv_stats {
        let l = sent_pkts.saturating_sub(r);
        let pct = if sent_pkts == 0 {
            0.0
        } else {
            (((l as f64 / sent_pkts as f64) * 1000.0).round()) / 10.0
        };
        let jms = ((jus as f64 / 1000.0) * 100.0).round() / 100.0;
        (Some(r), Some(l), Some(o), Some(pct), Some(jms), b)
    } else {
        (None, None, None, None, None, sent_bytes)
    };

    let avg_mbps = ((eff_bytes as f64 * 8.0 / 1_000_000.0 / secs_f) * 100.0).round() / 100.0;
    let summary = BenchSummary {
        engine: "NetPulse Rust Native UDP".to_string(),
        host: clean_host,
        resolved_ip: remote.ip().to_string(),
        port: remote.port(),
        protocol: "udp".to_string(),
        direction: "upload".to_string(),
        streams: 1,
        duration_ms: elapsed_ms,
        total_bytes: eff_bytes,
        upload_mbps: avg_mbps,
        download_mbps: 0.0,
        avg_mbps,
        peak_mbps: peak_mbps.max(avg_mbps),
        udp_sent: Some(sent_pkts),
        udp_received: rcv,
        udp_lost: lost,
        udp_out_of_order: ooo,
        udp_loss_pct: loss_pct,
        udp_jitter_ms: jitter_ms,
        cancelled: is_bench_cancelled(session_id),
        intervals,
    };
    on_event(BenchStreamEvent::Done(Box::new(summary.clone())));
    Ok(summary)
}

const IPERF3_WIN_RELEASES_API: &str =
    "https://api.github.com/repos/ar51an/iperf3-win-builds/releases/latest";

struct ManagedIperf3Server {
    running: bool,
    port: u16,
    pid: Option<u32>,
    binary_path: Option<String>,
    child: Option<std::process::Child>,
}

static IPERF3_SERVER: OnceLock<Mutex<ManagedIperf3Server>> = OnceLock::new();

fn iperf3_server_state() -> &'static Mutex<ManagedIperf3Server> {
    IPERF3_SERVER.get_or_init(|| {
        Mutex::new(ManagedIperf3Server {
            running: false,
            port: 5201,
            pid: None,
            binary_path: None,
            child: None,
        })
    })
}

pub fn resolve_iperf3_tools_dir() -> Result<PathBuf, String> {
    let updates_dir = resolve_updates_dir()?;
    let base = updates_dir
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or(updates_dir);
    let dir = base.join("tools").join("iperf3");
    fs::create_dir_all(&dir).map_err(|e| format!("无法创建 iperf3 工具目录：{e}"))?;
    Ok(dir)
}

fn find_iperf3_in_dir(dir: &Path) -> Option<PathBuf> {
    let target_name = if cfg!(target_os = "windows") {
        "iperf3.exe"
    } else {
        "iperf3"
    };
    let direct = dir.join(target_name);
    if direct.is_file() {
        return Some(direct);
    }
    if let Ok(entries) = fs::read_dir(dir) {
        for ent in entries.flatten() {
            let p = ent.path();
            if p.is_dir() {
                let nested = p.join(target_name);
                if nested.is_file() {
                    return Some(nested);
                }
            }
        }
    }
    None
}

pub fn resolve_iperf3_binary(custom_path: Option<&str>) -> Option<(PathBuf, &'static str)> {
    // 1. User-specified custom path
    if let Some(raw) = custom_path.map(str::trim).filter(|s| !s.is_empty()) {
        let p = PathBuf::from(raw);
        if p.is_file() {
            return Some((p, "custom"));
        }
        if p.is_dir() {
            if let Some(found) = find_iperf3_in_dir(&p) {
                return Some((found, "custom"));
            }
        }
    }
    // 2. NetPulse managed private tools directory
    if let Ok(dir) = resolve_iperf3_tools_dir() {
        if let Some(found) = find_iperf3_in_dir(&dir) {
            return Some((found, "managed"));
        }
    }
    // 3. Common macOS / Linux installation locations (GUI apps may not inherit Homebrew PATH)
    #[cfg(not(target_os = "windows"))]
    {
        for candidate in [
            "/opt/homebrew/bin/iperf3",
            "/usr/local/bin/iperf3",
            "/usr/bin/iperf3",
        ] {
            let p = PathBuf::from(candidate);
            if p.is_file() {
                return Some((p, "system"));
            }
        }
    }
    // 4. Fallback to OS PATH lookup
    Some((
        PathBuf::from(if cfg!(target_os = "windows") {
            "iperf3.exe"
        } else {
            "iperf3"
        }),
        "system",
    ))
}

async fn probe_iperf3_version(bin: &Path) -> Option<String> {
    let mut cmd = tokio::process::Command::new(bin);
    cmd.arg("--version");
    configure_hidden_command(&mut cmd);
    match tokio::time::timeout(Duration::from_secs(3), cmd.output()).await {
        Ok(Ok(out)) if out.status.success() => decode_os_bytes(&out.stdout)
            .lines()
            .next()
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty()),
        _ => None,
    }
}

/// Checks custom path, NetPulse managed dir, and system PATH for `iperf3`.
pub async fn native_bench_iperf3_check(custom_path: Option<String>) -> Iperf3CheckResult {
    let tools_dir = resolve_iperf3_tools_dir()
        .map(|p| p.display().to_string())
        .unwrap_or_default();
    let can_auto_install = cfg!(target_os = "windows") || cfg!(target_os = "macos");

    if let Some((bin, source)) = resolve_iperf3_binary(custom_path.as_deref()) {
        if let Some(ver) = probe_iperf3_version(&bin).await {
            return Iperf3CheckResult {
                available: true,
                version_line: Some(ver),
                binary_path: Some(bin.display().to_string()),
                source: source.to_string(),
                tools_dir,
                can_auto_install,
            };
        }
    }
    Iperf3CheckResult {
        available: false,
        version_line: None,
        binary_path: None,
        source: "missing".to_string(),
        tools_dir,
        can_auto_install,
    }
}

/// Opens the managed `tools/iperf3` directory in OS file manager for offline manual drop-in.
pub fn native_bench_iperf3_open_dir() -> Result<String, String> {
    let dir = resolve_iperf3_tools_dir()?;
    let dir_str = dir.display().to_string();
    #[cfg(target_os = "windows")]
    {
        let _ = std::process::Command::new("explorer").arg(&dir).spawn();
    }
    #[cfg(target_os = "macos")]
    {
        let _ = std::process::Command::new("open").arg(&dir).spawn();
    }
    #[cfg(target_os = "linux")]
    {
        let _ = std::process::Command::new("xdg-open").arg(&dir).spawn();
    }
    Ok(dir_str)
}

fn select_win_iperf3_asset(json: &serde_json::Value) -> Option<(String, String, u64, Option<String>)> {
    let assets = json.get("assets")?.as_array()?;
    let mut best: Option<(i32, String, String, u64, Option<String>)> = None;
    for a in assets {
        let name = a.get("name").and_then(|v| v.as_str()).unwrap_or("");
        let url = a
            .get("browser_download_url")
            .and_then(|v| v.as_str())
            .unwrap_or("");
        let size = a.get("size").and_then(|v| v.as_u64()).unwrap_or(0);
        let digest = parse_api_digest_sha256(a.get("digest").and_then(|v| v.as_str()));
        let low = name.to_ascii_lowercase();
        if !low.ends_with(".zip") || url.is_empty() {
            continue;
        }
        let score = if low.contains("win64.zip") && !low.contains("win7") && !low.contains("auth") {
            100
        } else if low.contains("win64-static") {
            85
        } else if low.contains("win64") && !low.contains("win7") {
            70
        } else {
            10
        };
        if best.as_ref().is_none_or(|b| score > b.0) {
            best = Some((score, name.to_string(), url.to_string(), size, digest));
        }
    }
    best.map(|(_, n, u, s, d)| (n, u, s, d))
}

fn extract_iperf3_zip(zip_path: &Path, dest_dir: &Path) -> Result<PathBuf, String> {
    let file = File::open(zip_path).map_err(|e| format!("打开 iperf3 压缩包失败：{e}"))?;
    let mut archive = zip::ZipArchive::new(file).map_err(|e| format!("解析 iperf3 ZIP 失败：{e}"))?;
    let mut exe_found: Option<PathBuf> = None;

    for i in 0..archive.len() {
        let mut entry = archive
            .by_index(i)
            .map_err(|e| format!("读取压缩包条目失败：{e}"))?;
        if entry.is_dir() {
            continue;
        }
        let raw_name = entry.name().replace('\\', "/");
        if raw_name.contains("..") {
            continue;
        }
        let base_name = raw_name.rsplit('/').next().unwrap_or("");
        let low = base_name.to_ascii_lowercase();
        if !low.ends_with(".exe") && !low.ends_with(".dll") {
            continue;
        }
        if entry.size() > 30 * 1024 * 1024 {
            return Err(format!("压缩包文件体积异常：{base_name}"));
        }
        let out_path = dest_dir.join(base_name);
        let mut out_file =
            File::create(&out_path).map_err(|e| format!("写出 {base_name} 失败：{e}"))?;
        std::io::copy(&mut entry, &mut out_file)
            .map_err(|e| format!("解压 {base_name} 失败：{e}"))?;
        if low == "iperf3.exe" {
            exe_found = Some(out_path);
        }
    }
    exe_found.ok_or_else(|| "下载的压缩包中未找到 iperf3.exe".to_string())
}

/// Downloads and verifies official `iperf3` into NetPulse's private tools directory.
pub async fn native_bench_iperf3_install<F>(
    proxy_mode: Option<String>,
    proxy_url: Option<String>,
    mirror_prefix: Option<String>,
    on_progress: F,
) -> Result<Iperf3CheckResult, String>
where
    F: Fn(DownloadProgressEvent) + Send + Sync,
{
    if cfg!(target_os = "macos") {
        // Prefer Homebrew if installed
        on_progress(DownloadProgressEvent {
            stage: "downloading".to_string(),
            downloaded_bytes: 0,
            total_bytes: 0,
            percent: 15.0,
            speed_bytes_per_sec: 0,
            active_route: "Homebrew".to_string(),
        });
        let brew_path = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
            .into_iter()
            .find(|p| Path::new(p).is_file())
            .unwrap_or("brew");
        let mut cmd = tokio::process::Command::new(brew_path);
        cmd.args(["install", "iperf3"]);
        configure_hidden_command(&mut cmd);
        let out = tokio::time::timeout(Duration::from_secs(180), cmd.output())
            .await
            .map_err(|_| "Homebrew 安装 iperf3 超时，请在终端手动执行 brew install iperf3".to_string())?
            .map_err(|_| "未检测到 Homebrew，请在终端执行 brew install iperf3 或手动指定 iperf3 路径".to_string())?;
        if !out.status.success() {
            let err = decode_os_bytes(&out.stderr);
            return Err(format!("brew install iperf3 失败：{}", err.trim()));
        }
        let res = native_bench_iperf3_check(None).await;
        if res.available {
            return Ok(res);
        }
        return Err("安装完成但未检测到 iperf3，请点击重新检测或手动指定路径".to_string());
    }

    if !cfg!(target_os = "windows") {
        return Err(
            "Linux 请在终端执行 `sudo apt install -y iperf3` 或 `sudo dnf install -y iperf3`，安装后点击「重新检测」即可。".to_string(),
        );
    }

    let tools_dir = resolve_iperf3_tools_dir()?;
    let mode = proxy_mode.as_deref().unwrap_or("system");
    let (client, _route) =
        build_configured_client(mode, proxy_url.as_deref(), Duration::from_secs(20), false, true)
            .await?;

    on_progress(DownloadProgressEvent {
        stage: "checksum".to_string(),
        downloaded_bytes: 0,
        total_bytes: 0,
        percent: 0.0,
        speed_bytes_per_sec: 0,
        active_route: _route.clone(),
    });

    let meta_resp = client
        .get(IPERF3_WIN_RELEASES_API)
        .header("Accept", "application/vnd.github+json")
        .header("User-Agent", "NetPulse-v3")
        .send()
        .await
        .map_err(|e| format!("查询 iperf3 官方发布信息失败：{e}"))?;
    if !meta_resp.status().is_success() {
        return Err(format!("GitHub API 返回 HTTP {}", meta_resp.status()));
    }
    let json: serde_json::Value = meta_resp
        .json()
        .await
        .map_err(|e| format!("解析 iperf3 发布元数据失败：{e}"))?;

    let (asset_name, official_url, asset_size, expected_sha256) = select_win_iperf3_asset(&json)
        .ok_or_else(|| "未在最新 Release 中找到适配的 Windows x64 iperf3 压缩包".to_string())?;

    let dl_url = build_mirrored_url(&official_url, mirror_prefix.as_deref().unwrap_or(""))?;
    let (dl_client, _dl_route) =
        build_configured_client(mode, proxy_url.as_deref(), Duration::from_secs(60), false, true)
            .await?;
    let resp = dl_client
        .get(&dl_url)
        .header("User-Agent", "NetPulse-v3")
        .send()
        .await
        .map_err(|e| format!("下载 {asset_name} 失败：{e}"))?;
    if !resp.status().is_success() {
        return Err(format!("下载 {asset_name} 返回 HTTP {}", resp.status()));
    }

    let total_bytes = resp.content_length().unwrap_or(asset_size);
    let tmp_zip = tools_dir.join(format!("{asset_name}.part"));
    let mut out_file =
        File::create(&tmp_zip).map_err(|e| format!("创建临时下载文件失败：{e}"))?;
    let mut stream = resp.bytes_stream();
    let mut downloaded: u64 = 0;
    let t_start = Instant::now();
    let mut last_emit = Instant::now();

    while let Some(chunk_res) = stream.next().await {
        let chunk = chunk_res.map_err(|e| {
            let _ = fs::remove_file(&tmp_zip);
            format!("下载流中断：{e}")
        })?;
        out_file.write_all(&chunk).map_err(|e| {
            let _ = fs::remove_file(&tmp_zip);
            format!("写入临时文件失败：{e}")
        })?;
        downloaded += chunk.len() as u64;
        if downloaded > 40 * 1024 * 1024 {
            let _ = fs::remove_file(&tmp_zip);
            return Err("下载文件超过 40 MB 安全上限，已中止".to_string());
        }
        if last_emit.elapsed() >= Duration::from_millis(80) || downloaded == total_bytes {
            let secs = t_start.elapsed().as_secs_f64().max(0.05);
            let pct = if total_bytes > 0 {
                ((downloaded as f64 / total_bytes as f64) * 100.0).min(100.0)
            } else {
                0.0
            };
            on_progress(DownloadProgressEvent {
                stage: "downloading".to_string(),
                downloaded_bytes: downloaded,
                total_bytes,
                percent: (pct * 10.0).round() / 10.0,
                speed_bytes_per_sec: (downloaded as f64 / secs) as u64,
                active_route: _dl_route.clone(),
            });
            last_emit = Instant::now();
        }
    }
    drop(out_file);

    on_progress(DownloadProgressEvent {
        stage: "verifying".to_string(),
        downloaded_bytes: downloaded,
        total_bytes: total_bytes.max(downloaded),
        percent: 100.0,
        speed_bytes_per_sec: 0,
        active_route: _dl_route.clone(),
    });

    if let Some(expected) = expected_sha256 {
        let actual = compute_file_sha256(&tmp_zip)?;
        if !actual.eq_ignore_ascii_case(&expected) {
            let _ = fs::remove_file(&tmp_zip);
            return Err(format!(
                "SHA-256 校验失败（已自动删除受损包）：期望 {expected}，实际 {actual}"
            ));
        }
    }

    let extracted_exe = extract_iperf3_zip(&tmp_zip, &tools_dir);
    let _ = fs::remove_file(&tmp_zip);
    let exe_path = extracted_exe?;

    let ver = probe_iperf3_version(&exe_path)
        .await
        .ok_or_else(|| "iperf3.exe 解压成功但无法执行自检（可能被安全软件拦截）".to_string())?;

    Ok(Iperf3CheckResult {
        available: true,
        version_line: Some(ver),
        binary_path: Some(exe_path.display().to_string()),
        source: "managed".to_string(),
        tools_dir: tools_dir.display().to_string(),
        can_auto_install: true,
    })
}

fn parse_rate_to_mbps(val: f64, unit: &str) -> Option<f64> {
    let u = unit.to_ascii_lowercase();
    if u.starts_with("gbits") {
        Some(val * 1000.0)
    } else if u.starts_with("mbits") {
        Some(val)
    } else if u.starts_with("kbits") {
        Some(val / 1000.0)
    } else if u.starts_with("bits") {
        Some(val / 1_000_000.0)
    } else {
        None
    }
}

fn parse_size_to_bytes(val: f64, unit: &str) -> u64 {
    let u = unit.to_ascii_lowercase();
    if u.starts_with("gbytes") {
        (val * 1_000_000_000.0) as u64
    } else if u.starts_with("mbytes") {
        (val * 1_000_000.0) as u64
    } else if u.starts_with("kbytes") {
        (val * 1_000.0) as u64
    } else {
        val as u64
    }
}

/// Parses a single real-time interval line emitted by `iperf3 --forceflush -i 1 -f m`.
pub fn parse_iperf3_interval_line(
    line: &str,
    multi_stream: bool,
    direction: &str,
    seq_hint: u32,
) -> Option<BenchIntervalSample> {
    let trimmed = line.trim();
    if !trimmed.starts_with('[') {
        return None;
    }
    let low = trimmed.to_ascii_lowercase();
    if low.contains("sender") || low.contains("receiver") || low.contains("interval") {
        return None;
    }
    let is_sum = trimmed.starts_with("[SUM]");
    if multi_stream && !is_sum {
        return None;
    }
    // Skip header/separator or non-interval lines
    if !low.contains("sec") || !low.contains("bits/sec") {
        return None;
    }

    let is_rx_bidir = trimmed.contains("[RX-C]") || trimmed.contains("[RX-S]");
    let is_tx_bidir = trimmed.contains("[TX-C]") || trimmed.contains("[TX-S]");

    // Strip leading bracket tags like `[  5]` or `[SUM][TX-C]`
    let mut rest = trimmed;
    while rest.starts_with('[') {
        if let Some(end) = rest.find(']') {
            rest = rest[end + 1..].trim_start();
        } else {
            break;
        }
    }

    let tokens: Vec<&str> = rest.split_whitespace().collect();
    // Typical tokens: ["0.00-1.00", "sec", "112", "MBytes", "941", "Mbits/sec", ...]
    let sec_pos = tokens.iter().position(|t| t.eq_ignore_ascii_case("sec"))?;
    let range_tok = tokens.get(sec_pos.checked_sub(1)?)?;
    let (start_s, end_s) = range_tok.split_once('-')?;
    let s0: f64 = start_s.parse().ok()?;
    let s1: f64 = end_s.parse().ok()?;
    if s1 - s0 > 2.5 && seq_hint > 1 {
        // Likely a multi-second total summary line rather than a 1s interval
        return None;
    }

    let bytes_val: f64 = tokens.get(sec_pos + 1)?.parse().ok()?;
    let bytes_unit = *tokens.get(sec_pos + 2)?;
    let rate_val: f64 = tokens.get(sec_pos + 3)?.parse().ok()?;
    let rate_unit = *tokens.get(sec_pos + 4)?;

    let mbps_raw = parse_rate_to_mbps(rate_val, rate_unit)?;
    let mbps = (mbps_raw * 100.0).round() / 100.0;
    let bytes_interval = parse_size_to_bytes(bytes_val, bytes_unit);

    let mut udp_jitter_ms: Option<f64> = None;
    let mut udp_loss_pct: Option<f64> = None;
    for i in (sec_pos + 5)..tokens.len() {
        if tokens[i].eq_ignore_ascii_case("ms") && i > 0 {
            if let Ok(j) = tokens[i - 1].parse::<f64>() {
                udp_jitter_ms = Some((j * 100.0).round() / 100.0);
            }
        }
        if tokens[i].starts_with('(') && tokens[i].ends_with("%)") {
            let inner = tokens[i].trim_start_matches('(').trim_end_matches("%)");
            if let Ok(pct) = inner.parse::<f64>() {
                udp_loss_pct = Some((pct * 10.0).round() / 10.0);
            }
        }
    }

    let sec_num = (s1.round() as u32).max(seq_hint.max(1));
    let (upload_mbps, download_mbps) = if is_rx_bidir || (direction == "download" && !is_tx_bidir) {
        (0.0, mbps)
    } else {
        (mbps, 0.0)
    };

    Some(BenchIntervalSample {
        second: sec_num,
        upload_mbps,
        download_mbps,
        total_mbps: mbps,
        bytes_interval,
        udp_loss_pct,
        udp_jitter_ms,
    })
}

/// Runs `iperf3` with real-time per-second streaming output and instant cancellation support.
pub async fn native_bench_iperf3_run_stream<F>(
    req: BenchRunRequest,
    on_event: F,
) -> Result<BenchSummary, String>
where
    F: Fn(BenchStreamEvent) + Send + Sync,
{
    let clean_host = validate_host(&req.host)?;
    let port = req.port.unwrap_or(5201);
    let streams = req.streams.unwrap_or(4).clamp(1, 16);
    let duration = req.duration_sec.unwrap_or(10).clamp(1, 60);
    let is_udp = req
        .protocol
        .as_deref()
        .is_some_and(|p| p.eq_ignore_ascii_case("udp"));
    let direction = req.direction.unwrap_or_else(|| "upload".to_string());

    let (bin, _src) = resolve_iperf3_binary(req.custom_iperf3_path.as_deref())
        .ok_or_else(|| "未检测到可用的 iperf3，请点击「获取 / 配置 iperf3」一键安装或指定路径".to_string())?;

    let session_id = BENCH_RUN_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
    BENCH_CANCEL_FLAG.store(false, Ordering::SeqCst);

    let mut cmd = tokio::process::Command::new(&bin);
    cmd.args([
        "-c",
        &clean_host,
        "-p",
        &port.to_string(),
        "-t",
        &duration.to_string(),
        "-P",
        &streams.to_string(),
        "-i",
        "1",
        "-f",
        "m",
        "--forceflush",
    ]);
    if is_udp {
        let mbps = req.udp_bitrate_mbps.unwrap_or(50.0).clamp(1.0, 1000.0);
        cmd.args(["-u", "-b", &format!("{mbps:.0}M")]);
    }
    if direction == "download" {
        cmd.arg("-R");
    } else if direction == "bidir" {
        cmd.arg("--bidir");
    }
    if let Some(dscp) = req.dscp {
        cmd.args(["-S", &dscp.to_string()]);
    }
    if let Some(win_kb) = req.window_kb.filter(|&w| w > 0) {
        cmd.args(["-w", &format!("{win_kb}K")]);
    }
    if let Some(mss) = req.mss.filter(|&m| (536..=9000).contains(&m)) {
        cmd.args(["-M", &mss.to_string()]);
    }
    cmd.stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);
    configure_hidden_command(&mut cmd);

    let started = Instant::now();
    let mut child = cmd
        .spawn()
        .map_err(|e| format!("无法启动 iperf3（{}）：{e}", bin.display()))?;
    let stdout = child
        .stdout
        .take()
        .ok_or_else(|| "无法读取 iperf3 输出流".to_string())?;
    let stderr = child.stderr.take();

    let stderr_task = tokio::spawn(async move {
        if let Some(mut se) = stderr {
            let mut buf = Vec::new();
            let _ = se.read_to_end(&mut buf).await;
            decode_os_bytes(&buf)
        } else {
            String::new()
        }
    });

    let mut reader = BufReader::new(stdout);
    let mut line_buf = Vec::with_capacity(256);
    let mut intervals: Vec<BenchIntervalSample> = Vec::new();
    let mut all_stdout_lines: Vec<String> = Vec::new();
    let mut cancelled = false;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(duration + 18);

    loop {
        line_buf.clear();
        let read_fut = reader.read_until(b'\n', &mut line_buf);
        let cancel_fut = async {
            loop {
                tokio::time::sleep(Duration::from_millis(100)).await;
                if is_bench_cancelled(session_id) {
                    return;
                }
            }
        };
        tokio::select! {
            _ = tokio::time::sleep_until(deadline) => {
                let _ = child.kill().await;
                break;
            }
            _ = cancel_fut => {
                cancelled = true;
                let _ = child.kill().await;
                break;
            }
            res = read_fut => {
                match res {
                    Ok(0) => break,
                    Ok(_) => {
                        let line = decode_os_bytes(&line_buf);
                        let trimmed = line.trim().to_string();
                        if !trimmed.is_empty() {
                            all_stdout_lines.push(trimmed.clone());
                        }
                        if let Some(sample) = parse_iperf3_interval_line(
                            &trimmed,
                            streams > 1,
                            &direction,
                            (intervals.len() + 1) as u32,
                        ) {
                            // Merge bidir TX+RX lines for the same second cleanly
                            if direction == "bidir" {
                                if let Some(last) = intervals.last_mut().filter(|l| l.second == sample.second) {
                                    last.upload_mbps = ((last.upload_mbps + sample.upload_mbps) * 100.0).round() / 100.0;
                                    last.download_mbps = ((last.download_mbps + sample.download_mbps) * 100.0).round() / 100.0;
                                    last.total_mbps = ((last.upload_mbps + last.download_mbps) * 100.0).round() / 100.0;
                                    last.bytes_interval += sample.bytes_interval;
                                    on_event(BenchStreamEvent::Interval(last.clone()));
                                    continue;
                                }
                            }
                            on_event(BenchStreamEvent::Interval(sample.clone()));
                            intervals.push(sample);
                        }
                    }
                    Err(_) => break,
                }
            }
        }
    }

    let status = child.wait().await.ok();
    let stderr_text = stderr_task.await.unwrap_or_default();

    if !cancelled && intervals.is_empty() {
        let err_msg = stderr_text.trim();
        let tail = all_stdout_lines
            .iter()
            .rev()
            .find(|l| l.to_ascii_lowercase().contains("error") || l.to_ascii_lowercase().contains("unable"))
            .cloned()
            .unwrap_or_default();
        let detail = if !err_msg.is_empty() {
            err_msg.to_string()
        } else if !tail.is_empty() {
            tail
        } else if let Some(st) = status {
            format!("进程退出码 {st}")
        } else {
            "未收到任何间隔统计数据（请确认远端 iperf3 -s 正在监听目标端口）".to_string()
        };
        return Err(format!("iperf3 执行失败：{detail}"));
    }

    let elapsed_ms = started.elapsed().as_millis().max(1) as u64;
    let total_bytes: u64 = intervals.iter().map(|i| i.bytes_interval).sum();
    let n = intervals.len().max(1) as f64;
    let avg_up = ((intervals.iter().map(|i| i.upload_mbps).sum::<f64>() / n) * 100.0).round() / 100.0;
    let avg_dn = ((intervals.iter().map(|i| i.download_mbps).sum::<f64>() / n) * 100.0).round() / 100.0;
    let avg_mbps = ((intervals.iter().map(|i| i.total_mbps).sum::<f64>() / n) * 100.0).round() / 100.0;
    let peak_mbps = intervals
        .iter()
        .map(|i| i.total_mbps)
        .fold(avg_mbps, f64::max);
    let loss_vals: Vec<f64> = intervals.iter().filter_map(|i| i.udp_loss_pct).collect();
    let jit_vals: Vec<f64> = intervals.iter().filter_map(|i| i.udp_jitter_ms).collect();
    let avg_loss = if loss_vals.is_empty() {
        None
    } else {
        Some(((loss_vals.iter().sum::<f64>() / loss_vals.len() as f64) * 10.0).round() / 10.0)
    };
    let avg_jit = if jit_vals.is_empty() {
        None
    } else {
        Some(((jit_vals.iter().sum::<f64>() / jit_vals.len() as f64) * 100.0).round() / 100.0)
    };

    let summary = BenchSummary {
        engine: "iperf3 (实时流式)".to_string(),
        host: clean_host.clone(),
        resolved_ip: clean_host,
        port,
        protocol: if is_udp { "udp" } else { "tcp" }.to_string(),
        direction,
        streams,
        duration_ms: elapsed_ms,
        total_bytes,
        upload_mbps: avg_up,
        download_mbps: avg_dn,
        avg_mbps,
        peak_mbps,
        udp_sent: None,
        udp_received: None,
        udp_lost: None,
        udp_out_of_order: None,
        udp_loss_pct: avg_loss,
        udp_jitter_ms: avg_jit,
        cancelled,
        intervals,
    };
    on_event(BenchStreamEvent::Done(Box::new(summary.clone())));
    Ok(summary)
}

/// Starts a local managed `iperf3 -s` daemon process.
pub fn native_bench_iperf3_server_start(
    port: Option<u16>,
    custom_path: Option<String>,
) -> Result<Iperf3ServerStatus, String> {
    let _ = native_bench_iperf3_server_stop();
    let bind_port = port.unwrap_or(5201);
    let (bin, _) = resolve_iperf3_binary(custom_path.as_deref())
        .ok_or_else(|| "未检测到 iperf3，请先安装或配置路径".to_string())?;

    let mut cmd = std::process::Command::new(&bin);
    cmd.args(["-s", "-p", &bind_port.to_string()])
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(super::CREATE_NO_WINDOW);
    }
    let child = cmd
        .spawn()
        .map_err(|e| format!("启动本机 iperf3 -s 失败：{e}"))?;
    let pid = child.id();

    let mut guard = iperf3_server_state()
        .lock()
        .map_err(|_| "iperf3 服务端锁异常".to_string())?;
    guard.running = true;
    guard.port = bind_port;
    guard.pid = Some(pid);
    guard.binary_path = Some(bin.display().to_string());
    guard.child = Some(child);

    Ok(Iperf3ServerStatus {
        running: true,
        port: bind_port,
        pid: Some(pid),
        binary_path: guard.binary_path.clone(),
    })
}

pub fn native_bench_iperf3_server_stop() -> Result<Iperf3ServerStatus, String> {
    let mut guard = iperf3_server_state()
        .lock()
        .map_err(|_| "iperf3 服务端锁异常".to_string())?;
    if let Some(mut ch) = guard.child.take() {
        let _ = ch.kill();
        let _ = ch.wait();
    }
    guard.running = false;
    guard.pid = None;
    Ok(Iperf3ServerStatus {
        running: false,
        port: guard.port,
        pid: None,
        binary_path: guard.binary_path.clone(),
    })
}

pub fn native_bench_iperf3_server_status() -> Result<Iperf3ServerStatus, String> {
    let mut guard = iperf3_server_state()
        .lock()
        .map_err(|_| "iperf3 服务端锁异常".to_string())?;
    if let Some(ch) = guard.child.as_mut() {
        if let Ok(Some(_)) = ch.try_wait() {
            guard.running = false;
            guard.pid = None;
            guard.child = None;
        }
    }
    Ok(Iperf3ServerStatus {
        running: guard.running,
        port: guard.port,
        pid: guard.pid,
        binary_path: guard.binary_path.clone(),
    })
}

/// Built-in Rust UDP binary-search NDR (Non-Drop Rate) auto-probe against NetPulse Bench Server.
pub async fn native_bench_ndr_stream<F>(
    req: NdrRunRequest,
    on_event: F,
) -> Result<NdrSummary, String>
where
    F: Fn(NdrStreamEvent) + Send + Sync,
{
    let clean_host = validate_host(&req.host)?;
    let port = req.port.unwrap_or(5209);
    let min_mbps = req.min_mbps.unwrap_or(10.0).clamp(1.0, 900.0);
    let max_mbps = req.max_mbps.unwrap_or(500.0).clamp(min_mbps + 1.0, 1000.0);
    let total_steps = req.steps.unwrap_or(5).clamp(2, 10);
    let step_dur = req.step_duration_sec.unwrap_or(2).clamp(1, 5);
    let max_loss = req.max_loss_pct.unwrap_or(0.5).clamp(0.0, 10.0);
    let pkt_size = req.udp_packet_bytes.unwrap_or(1200).clamp(64, 1450);
    let tok = token_digest_u64(req.token.as_deref());

    let remote = lookup_host((clean_host.as_str(), port))
        .await
        .map_err(|e| format!("无法解析目标主机：{e}"))?
        .next()
        .ok_or_else(|| "DNS 未返回可用 IP 地址".to_string())?;

    let session_id = BENCH_RUN_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
    BENCH_CANCEL_FLAG.store(false, Ordering::SeqCst);

    let mut low = min_mbps;
    let mut high = max_mbps;
    let mut best_passed = 0.0f64;
    let mut step_results = Vec::with_capacity(total_steps);

    for step_idx in 1..=total_steps {
        if is_bench_cancelled(session_id) {
            break;
        }
        let target = ((low + high) / 2.0 * 10.0).round() / 10.0;
        let summary = run_udp_bench(
            clean_host.clone(),
            remote,
            step_dur,
            target,
            pkt_size,
            tok,
            session_id,
            &|_| {},
        )
        .await?;

        let loss = summary.udp_loss_pct.unwrap_or(100.0);
        let achieved = summary.avg_mbps;
        let passed = summary.udp_received.is_some() && loss <= max_loss && achieved >= target * 0.7;
        if passed {
            best_passed = best_passed.max(achieved);
            low = target;
        } else {
            high = target;
        }
        let row = NdrStepResult {
            step: step_idx,
            target_mbps: target,
            achieved_mbps: achieved,
            loss_pct: loss,
            jitter_ms: summary.udp_jitter_ms,
            passed,
        };
        on_event(NdrStreamEvent::Step(row.clone()));
        step_results.push(row);
    }

    let summary = NdrSummary {
        host: clean_host,
        resolved_ip: remote.ip().to_string(),
        port,
        max_loss_pct_threshold: max_loss,
        ndr_mbps: (best_passed * 100.0).round() / 100.0,
        cancelled: is_bench_cancelled(session_id),
        steps: step_results,
    };
    on_event(NdrStreamEvent::Done(summary.clone()));
    Ok(summary)
}

/// Legacy one-shot JSON runner kept for CLI compatibility.
pub async fn native_bench_iperf3_run(req: BenchRunRequest) -> Result<BenchSummary, String> {
    let clean_host = validate_host(&req.host)?;
    let port = req.port.unwrap_or(5201);
    let streams = req.streams.unwrap_or(4).clamp(1, 16);
    let duration = req.duration_sec.unwrap_or(10).clamp(1, 60);
    let is_udp = req
        .protocol
        .as_deref()
        .is_some_and(|p| p.eq_ignore_ascii_case("udp"));
    let direction = req.direction.unwrap_or_else(|| "upload".to_string());

    let (bin, _) = resolve_iperf3_binary(req.custom_iperf3_path.as_deref())
        .ok_or_else(|| "未检测到可用的 iperf3".to_string())?;
    let mut cmd = tokio::process::Command::new(bin);
    cmd.args([
        "-c",
        &clean_host,
        "-p",
        &port.to_string(),
        "-t",
        &duration.to_string(),
        "-P",
        &streams.to_string(),
        "-J",
    ]);
    if is_udp {
        let mbps = req.udp_bitrate_mbps.unwrap_or(50.0).clamp(1.0, 1000.0);
        cmd.args(["-u", "-b", &format!("{mbps:.0}M")]);
    }
    if direction == "download" {
        cmd.arg("-R");
    } else if direction == "bidir" {
        cmd.arg("--bidir");
    }
    configure_hidden_command(&mut cmd);

    let out = tokio::time::timeout(Duration::from_secs(duration + 15), cmd.output())
        .await
        .map_err(|_| "iperf3 运行超时".to_string())?
        .map_err(|e| format!("无法执行系统 iperf3：{e}"))?;

    let text = String::from_utf8_lossy(&out.stdout);
    let json: serde_json::Value = serde_json::from_str(&text)
        .map_err(|_| {
            let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
            if err.is_empty() {
                "iperf3 输出不是有效 JSON".to_string()
            } else {
                format!("iperf3 错误：{err}")
            }
        })?;

    if let Some(err) = json["error"].as_str() {
        return Err(format!("iperf3 报错：{err}"));
    }

    let mut intervals = Vec::new();
    let mut peak = 0.0f64;
    if let Some(arr) = json["intervals"].as_array() {
        for (i, item) in arr.iter().enumerate() {
            let bps = item["sum"]["bits_per_second"].as_f64().unwrap_or(0.0);
            let mbps = ((bps / 1_000_000.0) * 100.0).round() / 100.0;
            peak = peak.max(mbps);
            intervals.push(BenchIntervalSample {
                second: (i + 1) as u32,
                upload_mbps: if direction == "download" { 0.0 } else { mbps },
                download_mbps: if direction == "download" { mbps } else { 0.0 },
                total_mbps: mbps,
                bytes_interval: item["sum"]["bytes"].as_u64().unwrap_or(0),
                udp_loss_pct: item["sum"]["lost_percent"].as_f64(),
                udp_jitter_ms: item["sum"]["jitter_ms"].as_f64(),
            });
        }
    }

    let end = &json["end"];
    let sum_sent = &end["sum_sent"];
    let sum_recv = &end["sum_received"];
    let sum_udp = &end["sum"];

    let (avg_bps, total_bytes, loss_pct, jitter_ms) = if is_udp {
        (
            sum_udp["bits_per_second"].as_f64().unwrap_or(0.0),
            sum_udp["bytes"].as_u64().unwrap_or(0),
            sum_udp["lost_percent"].as_f64(),
            sum_udp["jitter_ms"].as_f64(),
        )
    } else {
        let bps = sum_recv["bits_per_second"]
            .as_f64()
            .or_else(|| sum_sent["bits_per_second"].as_f64())
            .unwrap_or(0.0);
        let bytes = sum_recv["bytes"]
            .as_u64()
            .or_else(|| sum_sent["bytes"].as_u64())
            .unwrap_or(0);
        (bps, bytes, None, None)
    };
    let avg_mbps = ((avg_bps / 1_000_000.0) * 100.0).round() / 100.0;

    Ok(BenchSummary {
        engine: "system iperf3".to_string(),
        host: clean_host.clone(),
        resolved_ip: json["start"]["connected"][0]["remote_host"]
            .as_str()
            .unwrap_or(&clean_host)
            .to_string(),
        port,
        protocol: if is_udp { "udp" } else { "tcp" }.to_string(),
        direction: direction.clone(),
        streams,
        duration_ms: duration * 1000,
        total_bytes,
        upload_mbps: if direction == "download" { 0.0 } else { avg_mbps },
        download_mbps: if direction == "download" { avg_mbps } else { 0.0 },
        avg_mbps,
        peak_mbps: peak.max(avg_mbps),
        udp_sent: sum_udp["packets"].as_u64(),
        udp_received: None,
        udp_lost: sum_udp["lost_packets"].as_u64(),
        udp_out_of_order: None,
        udp_loss_pct: loss_pct,
        udp_jitter_ms: jitter_ms,
        cancelled: false,
        intervals,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn runs_real_loopback_tcp_bench_end_to_end() {
        let st = native_bench_server_start(Some(0), Some("bench-secret".to_string()))
            .await
            .unwrap();
        assert!(st.running);
        assert!(st.auth_enabled);
        let port = st.port;

        // Wrong token rejected
        let bad = native_bench_run_stream(
            BenchRunRequest {
                host: "127.0.0.1".to_string(),
                port: Some(port),
                protocol: Some("tcp".to_string()),
                direction: Some("upload".to_string()),
                streams: Some(2),
                duration_sec: Some(1),
                token: Some("wrong".to_string()),
                ..Default::default()
            },
            |_| {},
        )
        .await;
        assert!(bad.is_err());

        // Valid token succeeds with positive throughput
        let ok = native_bench_run_stream(
            BenchRunRequest {
                host: "127.0.0.1".to_string(),
                port: Some(port),
                protocol: Some("tcp".to_string()),
                direction: Some("upload".to_string()),
                streams: Some(2),
                duration_sec: Some(1),
                token: Some("bench-secret".to_string()),
                ..Default::default()
            },
            |_| {},
        )
        .await
        .unwrap();
        assert!(ok.total_bytes > 0);
        assert!(ok.avg_mbps > 0.0);
        assert_eq!(ok.intervals.len(), 1);

        // Staircase NDR auto-probe succeeds on loopback UDP
        let ndr = native_bench_ndr_stream(
            NdrRunRequest {
                host: "127.0.0.1".to_string(),
                port: Some(port),
                min_mbps: Some(2.0),
                max_mbps: Some(20.0),
                steps: Some(2),
                step_duration_sec: Some(1),
                max_loss_pct: Some(5.0),
                udp_packet_bytes: Some(1000),
                token: Some("bench-secret".to_string()),
            },
            |_| {},
        )
        .await
        .unwrap();
        assert_eq!(ndr.steps.len(), 2);

        let stopped = native_bench_server_stop().unwrap();
        assert!(!stopped.running);
    }

    #[test]
    fn parses_iperf3_streaming_tcp_and_udp_lines() {
        let tcp = parse_iperf3_interval_line(
            "[  5]   0.00-1.00   sec   112 MBytes   941 Mbits/sec",
            false,
            "upload",
            1,
        )
        .unwrap();
        assert_eq!(tcp.second, 1);
        assert_eq!(tcp.upload_mbps, 941.0);
        assert_eq!(tcp.bytes_interval, 112_000_000);

        // Multi-stream ignores individual stream lines and accepts [SUM]
        assert!(parse_iperf3_interval_line(
            "[  5]   0.00-1.00   sec   30.0 MBytes   250 Mbits/sec",
            true,
            "upload",
            1
        )
        .is_none());
        let sum = parse_iperf3_interval_line(
            "[SUM]   1.00-2.00   sec   120 MBytes  1006 Mbits/sec",
            true,
            "download",
            2,
        )
        .unwrap();
        assert_eq!(sum.second, 2);
        assert_eq!(sum.download_mbps, 1006.0);

        let udp = parse_iperf3_interval_line(
            "[  5]   0.00-1.00   sec  11.9 MBytes  99.9 Mbits/sec  0.042 ms  2/8500 (0.024%)",
            false,
            "upload",
            1,
        )
        .unwrap();
        assert_eq!(udp.udp_jitter_ms, Some(0.04));
        assert_eq!(udp.udp_loss_pct, Some(0.0));
    }
}

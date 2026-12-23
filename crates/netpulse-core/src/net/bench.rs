use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, SocketAddrV4};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{lookup_host, TcpListener, TcpStream, UdpSocket};
use tokio::task::JoinHandle;

use super::{configure_hidden_command, validate_host};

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

#[derive(Debug, Clone, Deserialize)]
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

/// Checks if system `iperf3` binary is available on PATH.
pub async fn native_bench_iperf3_check() -> Iperf3CheckResult {
    let mut cmd = tokio::process::Command::new("iperf3");
    cmd.arg("--version");
    configure_hidden_command(&mut cmd);
    match tokio::time::timeout(Duration::from_secs(3), cmd.output()).await {
        Ok(Ok(out)) if out.status.success() => {
            let line = String::from_utf8_lossy(&out.stdout)
                .lines()
                .next()
                .map(|s| s.trim().to_string());
            Iperf3CheckResult {
                available: true,
                version_line: line,
            }
        }
        _ => Iperf3CheckResult {
            available: false,
            version_line: None,
        },
    }
}

/// Runs system `iperf3 -J` against an existing iperf3 server and normalizes into `BenchSummary`.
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

    let mut cmd = tokio::process::Command::new("iperf3");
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
                udp_bitrate_mbps: None,
                udp_packet_bytes: None,
                token: Some("wrong".to_string()),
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
                udp_bitrate_mbps: None,
                udp_packet_bytes: None,
                token: Some("bench-secret".to_string()),
            },
            |_| {},
        )
        .await
        .unwrap();
        assert!(ok.total_bytes > 0);
        assert!(ok.avg_mbps > 0.0);
        assert_eq!(ok.intervals.len(), 1);

        let stopped = native_bench_server_stop().unwrap();
        assert!(!stopped.running);
    }
}

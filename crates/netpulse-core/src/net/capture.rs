use std::collections::{HashMap, VecDeque};
use std::net::{Ipv4Addr, SocketAddrV4};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde::Serialize;
use serde_json::json;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::process::Command;
use tokio::task::JoinHandle;

use super::configure_hidden_command;

const MAX_CAPTURE_BUFFER: usize = 500;
const MAX_HEADER_BYTES: usize = 64 * 1024;
const MAX_PREVIEW_BYTES: usize = 64 * 1024;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CaptureEntry {
    pub id: u64,
    pub timestamp_ms: u64,
    pub method: String,
    pub scheme: String, // "http" | "https-tunnel"
    pub host: String,
    pub url: String,
    pub status: Option<u16>,
    pub status_text: String,
    pub duration_ms: u64,
    pub tx_bytes: u64,
    pub rx_bytes: u64,
    pub req_headers: HashMap<String, String>,
    pub resp_headers: HashMap<String, String>,
    pub resp_preview: String,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CaptureStatus {
    pub running: bool,
    pub bind_addr: String,
    pub port: u16,
    pub allow_lan: bool,
    pub total_captured: u64,
    pub buffered_count: usize,
    pub latest_id: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CapturePollResult {
    pub status: CaptureStatus,
    pub entries: Vec<CaptureEntry>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ActiveConnectionRow {
    pub proto: String,
    pub local_addr: String,
    pub remote_addr: String,
    pub state: String,
    pub pid: Option<u32>,
    pub process: String,
}

struct CaptureRuntime {
    running: bool,
    bind_addr: String,
    port: u16,
    allow_lan: bool,
    seq: Arc<AtomicU64>,
    entries: Arc<Mutex<VecDeque<CaptureEntry>>>,
    task: Option<JoinHandle<()>>,
}

static CAPTURE_STATE: OnceLock<Mutex<CaptureRuntime>> = OnceLock::new();

fn state() -> &'static Mutex<CaptureRuntime> {
    CAPTURE_STATE.get_or_init(|| {
        Mutex::new(CaptureRuntime {
            running: false,
            bind_addr: "127.0.0.1".to_string(),
            port: 8888,
            allow_lan: false,
            seq: Arc::new(AtomicU64::new(0)),
            entries: Arc::new(Mutex::new(VecDeque::with_capacity(MAX_CAPTURE_BUFFER))),
            task: None,
        })
    })
}

fn now_epoch_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

fn status_from(rt: &CaptureRuntime) -> CaptureStatus {
    let buffered_count = rt.entries.lock().map(|q| q.len()).unwrap_or(0);
    let latest_id = rt.seq.load(Ordering::Relaxed);
    CaptureStatus {
        running: rt.running,
        bind_addr: rt.bind_addr.clone(),
        port: rt.port,
        allow_lan: rt.allow_lan,
        total_captured: latest_id,
        buffered_count,
        latest_id,
    }
}

fn push_entry(entries: &Arc<Mutex<VecDeque<CaptureEntry>>>, entry: CaptureEntry) {
    if let Ok(mut q) = entries.lock() {
        if q.len() >= MAX_CAPTURE_BUFFER {
            q.pop_front();
        }
        q.push_back(entry);
    }
}

fn find_header_end(buf: &[u8]) -> Option<usize> {
    buf.windows(4).position(|w| w == b"\r\n\r\n").map(|i| i + 4)
}

fn parse_headers(lines: &[&str]) -> HashMap<String, String> {
    let mut map = HashMap::new();
    for line in lines {
        if let Some((k, v)) = line.split_once(':') {
            let key = k.trim().to_ascii_lowercase();
            if !key.is_empty() {
                map.insert(key, v.trim().to_string());
            }
        }
    }
    map
}

async fn handle_proxy_client(
    mut client: TcpStream,
    seq: Arc<AtomicU64>,
    entries: Arc<Mutex<VecDeque<CaptureEntry>>>,
) {
    let started = Instant::now();
    let ts_ms = now_epoch_ms();

    let mut head_buf = Vec::with_capacity(4096);
    let mut chunk = [0u8; 4096];
    let header_end = loop {
        match tokio::time::timeout(Duration::from_secs(10), client.read(&mut chunk)).await {
            Ok(Ok(0)) | Ok(Err(_)) | Err(_) => return,
            Ok(Ok(n)) => {
                head_buf.extend_from_slice(&chunk[..n]);
                if let Some(pos) = find_header_end(&head_buf) {
                    break pos;
                }
                if head_buf.len() > MAX_HEADER_BYTES {
                    return;
                }
            }
        }
    };

    let head_str = String::from_utf8_lossy(&head_buf[..header_end]);
    let mut lines = head_str.split("\r\n");
    let req_line = lines.next().unwrap_or("");
    let parts: Vec<&str> = req_line.split_whitespace().collect();
    if parts.len() < 3 {
        return;
    }
    let method = parts[0].to_string();
    let target = parts[1].to_string();
    let version = parts[2].to_string();
    let header_lines: Vec<&str> = lines.filter(|l| !l.is_empty()).collect();
    let req_headers = parse_headers(&header_lines);
    let id = seq.fetch_add(1, Ordering::Relaxed) + 1;

    // 1. HTTPS CONNECT opaque TCP tunnel (zero cert / zero MITM)
    if method.eq_ignore_ascii_case("CONNECT") {
        let host_port = if target.contains(':') {
            target.clone()
        } else {
            format!("{target}:443")
        };
        let upstream = tokio::time::timeout(Duration::from_secs(8), TcpStream::connect(&host_port)).await;
        match upstream {
            Ok(Ok(mut server)) => {
                if client
                    .write_all(b"HTTP/1.1 200 Connection Established\r\nProxy-Agent: NetPulse/3.0\r\n\r\n")
                    .await
                    .is_err()
                {
                    return;
                }
                let (tx, rx) = tokio::io::copy_bidirectional(&mut client, &mut server)
                    .await
                    .unwrap_or((0, 0));
                push_entry(
                    &entries,
                    CaptureEntry {
                        id,
                        timestamp_ms: ts_ms,
                        method: "CONNECT".to_string(),
                        scheme: "https-tunnel".to_string(),
                        host: host_port.clone(),
                        url: format!("https://{host_port}"),
                        status: Some(200),
                        status_text: "Tunnel".to_string(),
                        duration_ms: started.elapsed().as_millis() as u64,
                        tx_bytes: tx,
                        rx_bytes: rx,
                        req_headers,
                        resp_headers: HashMap::new(),
                        resp_preview: "[HTTPS 透明隧道转发，未解密载荷]".to_string(),
                        error: None,
                    },
                );
            }
            Ok(Err(e)) => {
                let _ = client.write_all(b"HTTP/1.1 502 Bad Gateway\r\n\r\n").await;
                push_entry(
                    &entries,
                    CaptureEntry {
                        id,
                        timestamp_ms: ts_ms,
                        method: "CONNECT".to_string(),
                        scheme: "https-tunnel".to_string(),
                        host: host_port.clone(),
                        url: format!("https://{host_port}"),
                        status: Some(502),
                        status_text: "Bad Gateway".to_string(),
                        duration_ms: started.elapsed().as_millis() as u64,
                        tx_bytes: 0,
                        rx_bytes: 0,
                        req_headers,
                        resp_headers: HashMap::new(),
                        resp_preview: String::new(),
                        error: Some(format!("连接上游失败：{e}")),
                    },
                );
            }
            Err(_) => {
                let _ = client.write_all(b"HTTP/1.1 504 Gateway Timeout\r\n\r\n").await;
            }
        }
        return;
    }

    // 2. Plain HTTP forward proxy
    let (host_header, path_and_query, full_url) = if let Ok(parsed) = reqwest::Url::parse(&target) {
        let host_only = parsed.host_str().unwrap_or("").to_string();
        let port = parsed.port().unwrap_or(80);
        let hp = if port == 80 {
            host_only.clone()
        } else {
            format!("{host_only}:{port}")
        };
        let pq = match parsed.query() {
            Some(q) => format!("{}?{q}", parsed.path()),
            None => parsed.path().to_string(),
        };
        (hp, pq, target.clone())
    } else {
        let h = req_headers.get("host").cloned().unwrap_or_default();
        let full = format!("http://{h}{target}");
        (h, target.clone(), full)
    };

    if host_header.is_empty() {
        let _ = client.write_all(b"HTTP/1.1 400 Bad Request\r\n\r\n").await;
        return;
    }
    let upstream_addr = if host_header.contains(':') {
        host_header.clone()
    } else {
        format!("{host_header}:80")
    };

    // Rebuild origin-form request stripping hop-by-hop headers
    let mut forwarded = format!("{method} {path_and_query} {version}\r\n");
    for line in &header_lines {
        if let Some((k, _)) = line.split_once(':') {
            let low = k.trim().to_ascii_lowercase();
            if matches!(
                low.as_str(),
                "proxy-connection" | "proxy-authenticate" | "proxy-authorization" | "connection" | "keep-alive"
            ) {
                continue;
            }
        }
        forwarded.push_str(line);
        forwarded.push_str("\r\n");
    }
    forwarded.push_str("Connection: close\r\n\r\n");

    let mut req_bytes = forwarded.into_bytes();
    if header_end < head_buf.len() {
        req_bytes.extend_from_slice(&head_buf[header_end..]);
    }
    let tx_bytes = req_bytes.len() as u64;

    let mut upstream = match tokio::time::timeout(Duration::from_secs(8), TcpStream::connect(&upstream_addr)).await {
        Ok(Ok(s)) => s,
        Ok(Err(e)) => {
            let _ = client.write_all(b"HTTP/1.1 502 Bad Gateway\r\n\r\n").await;
            push_entry(
                &entries,
                CaptureEntry {
                    id,
                    timestamp_ms: ts_ms,
                    method,
                    scheme: "http".to_string(),
                    host: host_header,
                    url: full_url,
                    status: Some(502),
                    status_text: "Bad Gateway".to_string(),
                    duration_ms: started.elapsed().as_millis() as u64,
                    tx_bytes,
                    rx_bytes: 0,
                    req_headers,
                    resp_headers: HashMap::new(),
                    resp_preview: String::new(),
                    error: Some(format!("连接上游 {upstream_addr} 失败：{e}")),
                },
            );
            return;
        }
        Err(_) => {
            let _ = client.write_all(b"HTTP/1.1 504 Gateway Timeout\r\n\r\n").await;
            return;
        }
    };

    if upstream.write_all(&req_bytes).await.is_err() {
        return;
    }

    let mut resp_sample = Vec::with_capacity(8192);
    let mut rx_bytes: u64 = 0;
    let mut rbuf = [0u8; 8192];
    loop {
        match tokio::time::timeout(Duration::from_secs(12), upstream.read(&mut rbuf)).await {
            Ok(Ok(0)) | Err(_) => break,
            Ok(Ok(n)) => {
                rx_bytes += n as u64;
                if resp_sample.len() < MAX_PREVIEW_BYTES {
                    let take = n.min(MAX_PREVIEW_BYTES - resp_sample.len());
                    resp_sample.extend_from_slice(&rbuf[..take]);
                }
                if client.write_all(&rbuf[..n]).await.is_err() {
                    break;
                }
            }
            Ok(Err(_)) => break,
        }
    }

    let (status, status_text, resp_headers, resp_preview) =
        if let Some(rend) = find_header_end(&resp_sample) {
            let rhead = String::from_utf8_lossy(&resp_sample[..rend]);
            let mut rlines = rhead.split("\r\n");
            let first = rlines.next().unwrap_or("");
            let mut sp = first.splitn(3, ' ');
            let _ver = sp.next();
            let code = sp.next().and_then(|s| s.parse::<u16>().ok());
            let reason = sp.next().unwrap_or("").trim().to_string();
            let hdrs = parse_headers(&rlines.filter(|l| !l.is_empty()).collect::<Vec<_>>());
            let body_slice = &resp_sample[rend..];
            let preview = String::from_utf8_lossy(body_slice)
                .chars()
                .take(4096)
                .collect::<String>();
            (code, reason, hdrs, preview)
        } else {
            (None, String::new(), HashMap::new(), String::new())
        };

    push_entry(
        &entries,
        CaptureEntry {
            id,
            timestamp_ms: ts_ms,
            method,
            scheme: "http".to_string(),
            host: host_header,
            url: full_url,
            status,
            status_text,
            duration_ms: started.elapsed().as_millis() as u64,
            tx_bytes,
            rx_bytes,
            req_headers,
            resp_headers,
            resp_preview,
            error: None,
        },
    );
}

pub async fn native_capture_start(
    port: Option<u16>,
    allow_lan: Option<bool>,
) -> Result<CaptureStatus, String> {
    let bind_port = port.unwrap_or(8888);
    let lan = allow_lan.unwrap_or(false);
    let _ = native_capture_stop();

    let ip = if lan {
        Ipv4Addr::UNSPECIFIED
    } else {
        Ipv4Addr::LOCALHOST
    };
    let listener = TcpListener::bind(SocketAddrV4::new(ip, bind_port))
        .await
        .map_err(|e| format!("绑定本地抓包代理端口 {bind_port} 失败：{e}"))?;
    let actual_port = listener.local_addr().map(|a| a.port()).unwrap_or(bind_port);

    let (seq, entries) = {
        let rt = state().lock().map_err(|_| "抓包代理锁异常".to_string())?;
        (Arc::clone(&rt.seq), Arc::clone(&rt.entries))
    };

    let seq_bg = Arc::clone(&seq);
    let entries_bg = Arc::clone(&entries);
    let task = tokio::spawn(async move {
        while let Ok((stream, _peer)) = listener.accept().await {
            let s = Arc::clone(&seq_bg);
            let e = Arc::clone(&entries_bg);
            tokio::spawn(async move {
                handle_proxy_client(stream, s, e).await;
            });
        }
    });

    let mut rt = state().lock().map_err(|_| "抓包代理锁异常".to_string())?;
    rt.running = true;
    rt.bind_addr = ip.to_string();
    rt.port = actual_port;
    rt.allow_lan = lan;
    rt.task = Some(task);
    Ok(status_from(&rt))
}

pub fn native_capture_stop() -> Result<CaptureStatus, String> {
    let mut rt = state().lock().map_err(|_| "抓包代理锁异常".to_string())?;
    if let Some(h) = rt.task.take() {
        h.abort();
    }
    rt.running = false;
    Ok(status_from(&rt))
}

pub fn native_capture_clear() -> Result<CaptureStatus, String> {
    let rt = state().lock().map_err(|_| "抓包代理锁异常".to_string())?;
    if let Ok(mut q) = rt.entries.lock() {
        q.clear();
    }
    Ok(status_from(&rt))
}

pub fn native_capture_poll(since_id: Option<u64>) -> Result<CapturePollResult, String> {
    let rt = state().lock().map_err(|_| "抓包代理锁异常".to_string())?;
    let after = since_id.unwrap_or(0);
    let entries = rt
        .entries
        .lock()
        .map(|q| q.iter().filter(|e| e.id > after).cloned().collect())
        .unwrap_or_default();
    Ok(CapturePollResult {
        status: status_from(&rt),
        entries,
    })
}

/// Exports current captured sessions into standard HAR 1.2 JSON format.
pub fn native_capture_export_har() -> Result<String, String> {
    let rt = state().lock().map_err(|_| "抓包代理锁异常".to_string())?;
    let items: Vec<CaptureEntry> = rt
        .entries
        .lock()
        .map(|q| q.iter().cloned().collect())
        .unwrap_or_default();

    let har_entries: Vec<serde_json::Value> = items
        .iter()
        .map(|e| {
            let req_hdrs: Vec<serde_json::Value> = e
                .req_headers
                .iter()
                .map(|(k, v)| json!({ "name": k, "value": v }))
                .collect();
            let resp_hdrs: Vec<serde_json::Value> = e
                .resp_headers
                .iter()
                .map(|(k, v)| json!({ "name": k, "value": v }))
                .collect();
            let iso = jiff::Timestamp::from_millisecond(e.timestamp_ms as i64)
                .map(|t| t.to_string())
                .unwrap_or_else(|_| "1970-01-01T00:00:00Z".to_string());
            json!({
                "startedDateTime": iso,
                "time": e.duration_ms,
                "request": {
                    "method": e.method,
                    "url": e.url,
                    "httpVersion": "HTTP/1.1",
                    "cookies": [],
                    "headers": req_hdrs,
                    "queryString": [],
                    "headersSize": -1,
                    "bodySize": e.tx_bytes,
                },
                "response": {
                    "status": e.status.unwrap_or(0),
                    "statusText": e.status_text,
                    "httpVersion": "HTTP/1.1",
                    "cookies": [],
                    "headers": resp_hdrs,
                    "content": {
                        "size": e.rx_bytes,
                        "mimeType": e.resp_headers.get("content-type").cloned().unwrap_or_default(),
                        "text": e.resp_preview,
                    },
                    "redirectURL": "",
                    "headersSize": -1,
                    "bodySize": e.rx_bytes,
                },
                "cache": {},
                "timings": { "send": 0, "wait": e.duration_ms, "receive": 0 },
            })
        })
        .collect();

    let har = json!({
        "log": {
            "version": "1.2",
            "creator": { "name": "NetPulse", "version": env!("CARGO_PKG_VERSION") },
            "entries": har_entries,
        }
    });
    serde_json::to_string_pretty(&har).map_err(|e| format!("序列化 HAR 1.2 失败：{e}"))
}

/// Lists active OS TCP/UDP connections (`ESTABLISHED`, `TIME_WAIT`, `SYN_SENT`, etc.).
pub async fn native_active_connections() -> Result<Vec<ActiveConnectionRow>, String> {
    if cfg!(target_os = "ios") {
        return Ok(Vec::new());
    }

    let mut rows = Vec::new();
    #[cfg(target_os = "macos")]
    {
        let mut cmd = Command::new("/usr/sbin/lsof");
        cmd.args(["-i", "-n", "-P"]);
        if let Ok(Ok(out)) = tokio::time::timeout(Duration::from_secs(4), cmd.output()).await {
            let txt = String::from_utf8_lossy(&out.stdout);
            for line in txt.lines().skip(1) {
                let cols: Vec<&str> = line.split_whitespace().collect();
                if cols.len() < 9 {
                    continue;
                }
                let process = cols[0].to_string();
                let pid = cols[1].parse::<u32>().ok();
                let proto = cols[7].to_string();
                let name = cols[8];
                let state = cols
                    .get(9)
                    .map(|s| s.trim_matches(['(', ')']).to_string())
                    .unwrap_or_else(|| "ACTIVE".to_string());
                if let Some((local, remote)) = name.split_once("->") {
                    rows.push(ActiveConnectionRow {
                        proto,
                        local_addr: local.to_string(),
                        remote_addr: remote.to_string(),
                        state,
                        pid,
                        process,
                    });
                }
                if rows.len() >= 200 {
                    break;
                }
            }
        }
    }

    #[cfg(target_os = "windows")]
    {
        let mut cmd = Command::new("netstat");
        cmd.args(["-ano"]);
        configure_hidden_command(&mut cmd);
        if let Ok(Ok(out)) = tokio::time::timeout(Duration::from_secs(4), cmd.output()).await {
            let txt = String::from_utf8_lossy(&out.stdout);
            for line in txt.lines() {
                let cols: Vec<&str> = line.split_whitespace().collect();
                if cols.len() >= 5 && cols[0].eq_ignore_ascii_case("TCP") && !cols[3].eq_ignore_ascii_case("LISTENING") {
                    rows.push(ActiveConnectionRow {
                        proto: "TCP".to_string(),
                        local_addr: cols[1].to_string(),
                        remote_addr: cols[2].to_string(),
                        state: cols[3].to_string(),
                        pid: cols[4].parse::<u32>().ok(),
                        process: String::new(),
                    });
                    if rows.len() >= 200 {
                        break;
                    }
                }
            }
        }
    }

    #[cfg(any(target_os = "linux", target_os = "android"))]
    {
        let mut cmd = Command::new("ss");
        cmd.args(["-tunp", "state", "established"]);
        configure_hidden_command(&mut cmd);
        if let Ok(Ok(out)) = tokio::time::timeout(Duration::from_secs(4), cmd.output()).await {
            let txt = String::from_utf8_lossy(&out.stdout);
            for line in txt.lines().skip(1) {
                let cols: Vec<&str> = line.split_whitespace().collect();
                if cols.len() >= 5 {
                    let proc_col = cols.get(5).copied().unwrap_or("");
                    let process = proc_col
                        .split('"')
                        .nth(1)
                        .unwrap_or("")
                        .to_string();
                    rows.push(ActiveConnectionRow {
                        proto: cols[0].to_ascii_uppercase(),
                        local_addr: cols[3].to_string(),
                        remote_addr: cols[4].to_string(),
                        state: "ESTABLISHED".to_string(),
                        pid: None,
                        process,
                    });
                    if rows.len() >= 200 {
                        break;
                    }
                }
            }
        }
    }

    let _ = configure_hidden_command;
    Ok(rows)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn proxies_plain_http_on_loopback_and_exports_har() {
        // Start tiny loopback HTTP origin server
        let origin = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let origin_port = origin.local_addr().unwrap().port();
        tokio::spawn(async move {
            if let Ok((mut s, _)) = origin.accept().await {
                let mut buf = [0u8; 1024];
                let _ = s.read(&mut buf).await;
                let _ = s
                    .write_all(b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nhello")
                    .await;
            }
        });

        let st = native_capture_start(Some(0), Some(false)).await.unwrap();
        assert!(st.running);
        let proxy_port = st.port;

        // Send HTTP proxy request through capture proxy
        let mut client = TcpStream::connect(format!("127.0.0.1:{proxy_port}"))
            .await
            .unwrap();
        let req = format!(
            "GET http://127.0.0.1:{origin_port}/test HTTP/1.1\r\nHost: 127.0.0.1:{origin_port}\r\n\r\n"
        );
        client.write_all(req.as_bytes()).await.unwrap();
        let mut resp = Vec::new();
        client.read_to_end(&mut resp).await.unwrap();
        assert!(String::from_utf8_lossy(&resp).contains("hello"));

        tokio::time::sleep(Duration::from_millis(60)).await;
        let polled = native_capture_poll(Some(0)).unwrap();
        assert!(polled.entries.iter().any(|e| e.status == Some(200) && e.resp_preview.contains("hello")));

        let har = native_capture_export_har().unwrap();
        assert!(har.contains("\"version\": \"1.2\""));
        assert!(har.contains("/test"));

        let _ = native_capture_stop();
    }
}

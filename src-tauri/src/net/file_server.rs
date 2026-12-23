use std::collections::VecDeque;
use std::net::{Ipv4Addr, SocketAddr, SocketAddrV4};
use std::path::{Component, Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde::Serialize;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream, UdpSocket};
use tokio::task::JoinHandle;

const MAX_LOGS: usize = 200;
const MAX_UPLOAD_BYTES: u64 = 512 * 1024 * 1024; // 512 MiB safety cap

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FileTransferLog {
    pub id: u64,
    pub timestamp_ms: u64,
    pub protocol: String, // "HTTP" | "TFTP" | "SYS"
    pub client_ip: String,
    pub method: String, // "GET" | "PUT" | "RRQ" | "WRQ" | "START" | "STOP"
    pub path: String,
    pub status: String,
    pub bytes: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SharedFileEntry {
    pub name: String,
    pub is_dir: bool,
    pub size_bytes: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FileServerStatus {
    pub http_running: bool,
    pub tftp_running: bool,
    pub http_port: u16,
    pub tftp_port: u16,
    pub root_dir: String,
    pub allow_upload: bool,
    pub remaining_secs: Option<u64>,
    pub files: Vec<SharedFileEntry>,
    pub logs: Vec<FileTransferLog>,
}

struct FileServerState {
    http_running: bool,
    tftp_running: bool,
    http_port: u16,
    tftp_port: u16,
    root_dir: String,
    allow_upload: bool,
    auto_stop_at: Option<Instant>,
    next_log_id: u64,
    logs: VecDeque<FileTransferLog>,
    tasks: Vec<JoinHandle<()>>,
}

impl Default for FileServerState {
    fn default() -> Self {
        Self {
            http_running: false,
            tftp_running: false,
            http_port: 8080,
            tftp_port: if cfg!(target_os = "windows") { 69 } else { 6969 },
            root_dir: default_share_dir(),
            allow_upload: false,
            auto_stop_at: None,
            next_log_id: 1,
            logs: VecDeque::with_capacity(64),
            tasks: Vec::new(),
        }
    }
}

fn server_state() -> &'static Mutex<FileServerState> {
    static STATE: OnceLock<Mutex<FileServerState>> = OnceLock::new();
    STATE.get_or_init(|| Mutex::new(FileServerState::default()))
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

fn default_share_dir() -> String {
    if let Ok(home) = std::env::var("HOME").or_else(|_| std::env::var("USERPROFILE")) {
        let dl = PathBuf::from(&home).join("Downloads");
        if dl.is_dir() {
            return dl.display().to_string();
        }
        let hb = PathBuf::from(&home);
        if hb.is_dir() {
            return hb.display().to_string();
        }
    }
    std::env::temp_dir().display().to_string()
}

fn push_log(protocol: &str, client_ip: &str, method: &str, path: &str, status: &str, bytes: u64) {
    if let Ok(mut st) = server_state().lock() {
        let id = st.next_log_id;
        st.next_log_id += 1;
        st.logs.push_front(FileTransferLog {
            id,
            timestamp_ms: now_ms(),
            protocol: protocol.to_string(),
            client_ip: client_ip.to_string(),
            method: method.to_string(),
            path: path.to_string(),
            status: status.to_string(),
            bytes,
        });
        while st.logs.len() > MAX_LOGS {
            st.logs.pop_back();
        }
    }
}

/// Strictly confines `request_path` inside `root_dir`, rejecting `..`, NUL bytes,
/// absolute escapes, and symbolic links pointing outside `root_dir`.
pub fn resolve_safe_path(root_dir: &Path, request_path: &str, must_exist: bool) -> Option<PathBuf> {
    if request_path.contains('\0') {
        return None;
    }
    let canonical_root = std::fs::canonicalize(root_dir).ok()?;
    let decoded = percent_decode(request_path)?;
    if decoded.contains('\0') {
        return None;
    }

    let normalized = decoded.replace('\\', "/");
    let mut rel = PathBuf::new();
    for seg in normalized.split('/') {
        if seg.is_empty() || seg == "." {
            continue;
        }
        if seg == ".." {
            return None;
        }
        rel.push(seg);
    }

    if rel.as_os_str().is_empty() {
        return Some(canonical_root);
    }

    // Verify no sneaky root/prefix components
    for comp in rel.components() {
        match comp {
            Component::Normal(_) => {}
            _ => return None,
        }
    }

    let candidate = canonical_root.join(&rel);
    if candidate.exists() {
        let resolved = std::fs::canonicalize(&candidate).ok()?;
        if !resolved.starts_with(&canonical_root) {
            return None;
        }
        return Some(resolved);
    }

    if must_exist {
        return None;
    }

    let parent = candidate.parent()?;
    let resolved_parent = std::fs::canonicalize(parent).ok()?;
    if !resolved_parent.starts_with(&canonical_root) {
        return None;
    }
    let file_name = candidate.file_name()?;
    Some(resolved_parent.join(file_name))
}

fn percent_decode(input: &str) -> Option<String> {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            if i + 2 >= bytes.len() {
                return None;
            }
            let h1 = (bytes[i + 1] as char).to_digit(16)?;
            let h2 = (bytes[i + 2] as char).to_digit(16)?;
            out.push(((h1 << 4) | h2) as u8);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

fn html_escape(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

fn list_dir_entries(dir: &Path) -> Vec<SharedFileEntry> {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for entry in rd.flatten().take(200) {
        let name = entry.file_name().to_string_lossy().to_string();
        if name.starts_with('.') {
            continue;
        }
        let meta = entry.metadata().ok();
        let is_dir = meta.as_ref().is_some_and(|m| m.is_dir());
        let size_bytes = if is_dir {
            0
        } else {
            meta.as_ref().map(|m| m.len()).unwrap_or(0)
        };
        out.push(SharedFileEntry {
            name,
            is_dir,
            size_bytes,
        });
    }
    out.sort_by(|a, b| {
        b.is_dir
            .cmp(&a.is_dir)
            .then_with(|| a.name.to_ascii_lowercase().cmp(&b.name.to_ascii_lowercase()))
    });
    out
}

fn build_status_locked(st: &FileServerState) -> FileServerStatus {
    let remaining_secs = if st.http_running || st.tftp_running {
        st.auto_stop_at
            .map(|at| at.saturating_duration_since(Instant::now()).as_secs())
    } else {
        None
    };
    let files = list_dir_entries(Path::new(&st.root_dir));
    FileServerStatus {
        http_running: st.http_running,
        tftp_running: st.tftp_running,
        http_port: st.http_port,
        tftp_port: st.tftp_port,
        root_dir: st.root_dir.clone(),
        allow_upload: st.allow_upload,
        remaining_secs,
        files,
        logs: st.logs.iter().cloned().collect(),
    }
}

fn stop_all_locked(st: &mut FileServerState) {
    for h in st.tasks.drain(..) {
        h.abort();
    }
    st.http_running = false;
    st.tftp_running = false;
    st.auto_stop_at = None;
}

async fn handle_http_client(
    stream: TcpStream,
    peer_ip: String,
    root: PathBuf,
    allow_upload: bool,
) {
    let mut reader = BufReader::new(stream);
    let mut req_line = String::new();
    let Ok(Ok(n)) = tokio::time::timeout(Duration::from_secs(10), reader.read_line(&mut req_line)).await else {
        return;
    };
    if n == 0 {
        return;
    }
    let parts: Vec<&str> = req_line.split_whitespace().collect();
    if parts.len() < 2 {
        return;
    }
    let method = parts[0].to_ascii_uppercase();
    let raw_target = parts[1].split('?').next().unwrap_or("/");

    let mut content_length: u64 = 0;
    loop {
        let mut hline = String::new();
        match tokio::time::timeout(Duration::from_secs(5), reader.read_line(&mut hline)).await {
            Ok(Ok(0)) | Err(_) | Ok(Err(_)) => break,
            Ok(Ok(_)) => {
                let t = hline.trim();
                if t.is_empty() {
                    break;
                }
                if let Some((k, v)) = t.split_once(':') {
                    if k.trim().eq_ignore_ascii_case("content-length") {
                        content_length = v.trim().parse::<u64>().unwrap_or(0);
                    }
                }
            }
        }
    }

    if method == "GET" || method == "HEAD" {
        let Some(resolved) = resolve_safe_path(&root, raw_target, true) else {
            let mut sock = reader.into_inner();
            let _ = sock
                .write_all(b"HTTP/1.1 404 Not Found\r\nContent-Type: text/plain\r\nContent-Length: 9\r\nConnection: close\r\n\r\nNot Found")
                .await;
            push_log("HTTP", &peer_ip, &method, raw_target, "404", 0);
            return;
        };

        let mut sock = reader.into_inner();
        if resolved.is_dir() {
            let entries = list_dir_entries(&resolved);
            let mut html = format!(
                "<!doctype html><meta charset=\"utf-8\"><title>NetPulse HTTP: {}</title>\
                 <style>body{{font-family:system-ui,sans-serif;max-width:760px;margin:28px auto;padding:0 16px;color:#0f172a}}\
                 table{{width:100%;border-collapse:collapse}}th,td{{text-align:left;padding:8px 10px;border-bottom:1px solid #e2e8f0}}\
                 a{{color:#2563eb;text-decoration:none}}code{{font-family:ui-monospace,monospace}}</style>\
                 <h2>NetPulse 临时文件服务 · {}</h2><table><thead><tr><th>文件名</th><th>大小</th></tr></thead><tbody>",
                html_escape(raw_target),
                html_escape(raw_target)
            );
            let prefix = if raw_target.ends_with('/') {
                raw_target.to_string()
            } else {
                format!("{raw_target}/")
            };
            for e in entries {
                let display = if e.is_dir {
                    format!("{}/", e.name)
                } else {
                    e.name.clone()
                };
                let href = format!("{prefix}{display}");
                html.push_str(&format!(
                    "<tr><td><a href=\"{}\">{}</a></td><td><code>{}</code></td></tr>",
                    html_escape(&href),
                    html_escape(&display),
                    if e.is_dir { "目录".to_string() } else { format!("{} B", e.size_bytes) }
                ));
            }
            html.push_str("</tbody></table>");
            let body = html.into_bytes();
            let header = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nX-Content-Type-Options: nosniff\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            let _ = sock.write_all(header.as_bytes()).await;
            if method == "GET" {
                let _ = sock.write_all(&body).await;
            }
            push_log("HTTP", &peer_ip, &method, raw_target, "200 目录", body.len() as u64);
            return;
        }

        match tokio::fs::File::open(&resolved).await {
            Ok(mut file) => {
                let size = file.metadata().await.map(|m| m.len()).unwrap_or(0);
                let header = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nX-Content-Type-Options: nosniff\r\nContent-Length: {size}\r\nConnection: close\r\n\r\n"
                );
                let _ = sock.write_all(header.as_bytes()).await;
                let mut sent = 0u64;
                if method == "GET" {
                    let mut chunk = [0u8; 32 * 1024];
                    while let Ok(r) = file.read(&mut chunk).await {
                        if r == 0 {
                            break;
                        }
                        if sock.write_all(&chunk[..r]).await.is_err() {
                            break;
                        }
                        sent += r as u64;
                    }
                }
                push_log("HTTP", &peer_ip, &method, raw_target, "200 OK", sent);
            }
            Err(_) => {
                let _ = sock
                    .write_all(b"HTTP/1.1 500 Internal Server Error\r\nContent-Length: 5\r\nConnection: close\r\n\r\nError")
                    .await;
                push_log("HTTP", &peer_ip, &method, raw_target, "500", 0);
            }
        }
    } else if method == "PUT" {
        if !allow_upload {
            let mut sock = reader.into_inner();
            let _ = sock
                .write_all(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 15\r\nConnection: close\r\n\r\nUpload disabled")
                .await;
            push_log("HTTP", &peer_ip, "PUT", raw_target, "403 禁止上传", 0);
            return;
        }
        if content_length > MAX_UPLOAD_BYTES {
            let mut sock = reader.into_inner();
            let _ = sock
                .write_all(b"HTTP/1.1 413 Payload Too Large\r\nContent-Length: 9\r\nConnection: close\r\n\r\nToo Large")
                .await;
            push_log("HTTP", &peer_ip, "PUT", raw_target, "413 过大", content_length);
            return;
        }
        let Some(dst) = resolve_safe_path(&root, raw_target, false) else {
            let mut sock = reader.into_inner();
            let _ = sock
                .write_all(b"HTTP/1.1 400 Bad Request\r\nContent-Length: 12\r\nConnection: close\r\n\r\nInvalid path")
                .await;
            push_log("HTTP", &peer_ip, "PUT", raw_target, "400 非法路径", 0);
            return;
        };

        let mut written = 0u64;
        if let Ok(mut file) = tokio::fs::File::create(&dst).await {
            let mut remaining = content_length;
            let mut buf = [0u8; 32 * 1024];
            while remaining > 0 {
                let to_read = (remaining as usize).min(buf.len());
                match reader.read(&mut buf[..to_read]).await {
                    Ok(0) | Err(_) => break,
                    Ok(r) => {
                        if file.write_all(&buf[..r]).await.is_err() {
                            break;
                        }
                        remaining -= r as u64;
                        written += r as u64;
                    }
                }
            }
            let _ = file.flush().await;
            let mut sock = reader.into_inner();
            let _ = sock
                .write_all(b"HTTP/1.1 201 Created\r\nContent-Length: 7\r\nConnection: close\r\n\r\nCreated")
                .await;
            push_log("HTTP", &peer_ip, "PUT", raw_target, "201 已保存", written);
        } else {
            let mut sock = reader.into_inner();
            let _ = sock
                .write_all(b"HTTP/1.1 500 Internal Server Error\r\nContent-Length: 5\r\nConnection: close\r\n\r\nError")
                .await;
            push_log("HTTP", &peer_ip, "PUT", raw_target, "500 写入失败", 0);
        }
    } else {
        let mut sock = reader.into_inner();
        let _ = sock
            .write_all(b"HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 18\r\nConnection: close\r\n\r\nMethod Not Allowed")
            .await;
    }
}

fn build_tftp_error(code: u16, msg: &str) -> Vec<u8> {
    let mut pkt = Vec::with_capacity(5 + msg.len());
    pkt.extend_from_slice(&5u16.to_be_bytes()); // ERROR opcode
    pkt.extend_from_slice(&code.to_be_bytes());
    pkt.extend_from_slice(msg.as_bytes());
    pkt.push(0);
    pkt
}

/// Parses RFC 1350 / RFC 2347 RRQ/WRQ packet fields: `(opcode, filename, blksize)`.
pub fn parse_tftp_request(pkt: &[u8]) -> Option<(u16, String, usize)> {
    if pkt.len() < 6 {
        return None;
    }
    let opcode = u16::from_be_bytes([pkt[0], pkt[1]]);
    if opcode != 1 && opcode != 2 {
        return None;
    }
    let fields: Vec<String> = pkt[2..]
        .split(|&b| b == 0)
        .filter(|s| !s.is_empty())
        .map(|s| String::from_utf8_lossy(s).into_owned())
        .collect();
    if fields.len() < 2 {
        return None;
    }
    let filename = fields[0].clone();
    let mut blksize = 512usize;
    let mut i = 2;
    while i + 1 < fields.len() {
        if fields[i].eq_ignore_ascii_case("blksize") {
            if let Ok(v) = fields[i + 1].parse::<usize>() {
                blksize = v.clamp(64, 1468);
            }
        }
        i += 2;
    }
    Some((opcode, filename, blksize))
}

async fn handle_tftp_rrq(peer: SocketAddr, root: PathBuf, filename: String, blksize: usize, has_opt: bool) {
    let peer_ip = peer.ip().to_string();
    let Ok(sock) = UdpSocket::bind(SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, 0)).await else {
        return;
    };
    let Some(resolved) = resolve_safe_path(&root, &filename, true) else {
        let _ = sock.send_to(&build_tftp_error(1, "File not found"), peer).await;
        push_log("TFTP", &peer_ip, "RRQ", &filename, "ERR 未找到", 0);
        return;
    };
    let Ok(data) = tokio::fs::read(&resolved).await else {
        let _ = sock.send_to(&build_tftp_error(2, "Access violation"), peer).await;
        push_log("TFTP", &peer_ip, "RRQ", &filename, "ERR 读取失败", 0);
        return;
    };

    let mut ack_buf = [0u8; 64];
    if has_opt {
        // Send OACK for blksize
        let mut oack = vec![0x00, 0x06];
        oack.extend_from_slice(b"blksize\0");
        oack.extend_from_slice(blksize.to_string().as_bytes());
        oack.push(0);
        let _ = sock.send_to(&oack, peer).await;
        let Ok(Ok((n, _))) = tokio::time::timeout(Duration::from_secs(4), sock.recv_from(&mut ack_buf)).await else {
            return;
        };
        if n < 4 || u16::from_be_bytes([ack_buf[0], ack_buf[1]]) != 4 {
            return;
        }
    }

    let mut block: u16 = 1;
    let mut offset = 0usize;
    let mut sent_total = 0u64;

    loop {
        let end = (offset + blksize).min(data.len());
        let chunk = &data[offset..end];
        let mut pkt = Vec::with_capacity(4 + chunk.len());
        pkt.extend_from_slice(&3u16.to_be_bytes()); // DATA
        pkt.extend_from_slice(&block.to_be_bytes());
        pkt.extend_from_slice(chunk);

        let mut acked = false;
        for _ in 0..4 {
            if sock.send_to(&pkt, peer).await.is_err() {
                break;
            }
            if let Ok(Ok((n, src))) =
                tokio::time::timeout(Duration::from_secs(3), sock.recv_from(&mut ack_buf)).await
            {
                if src == peer
                    && n >= 4
                    && u16::from_be_bytes([ack_buf[0], ack_buf[1]]) == 4
                    && u16::from_be_bytes([ack_buf[2], ack_buf[3]]) == block
                {
                    acked = true;
                    break;
                }
            }
        }
        if !acked {
            push_log("TFTP", &peer_ip, "RRQ", &filename, "超时中断", sent_total);
            return;
        }
        sent_total += chunk.len() as u64;
        if chunk.len() < blksize {
            break;
        }
        offset = end;
        block = block.wrapping_add(1);
    }

    push_log("TFTP", &peer_ip, "RRQ", &filename, "OK 完成", sent_total);
}

async fn handle_tftp_wrq(peer: SocketAddr, root: PathBuf, filename: String, blksize: usize, allow_upload: bool) {
    let peer_ip = peer.ip().to_string();
    let Ok(sock) = UdpSocket::bind(SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, 0)).await else {
        return;
    };
    if !allow_upload {
        let _ = sock.send_to(&build_tftp_error(2, "Upload disabled"), peer).await;
        push_log("TFTP", &peer_ip, "WRQ", &filename, "禁止上传", 0);
        return;
    }
    let Some(dst) = resolve_safe_path(&root, &filename, false) else {
        let _ = sock.send_to(&build_tftp_error(2, "Invalid path"), peer).await;
        push_log("TFTP", &peer_ip, "WRQ", &filename, "非法路径", 0);
        return;
    };
    let Ok(mut file) = tokio::fs::File::create(&dst).await else {
        let _ = sock.send_to(&build_tftp_error(2, "Cannot create file"), peer).await;
        return;
    };

    // ACK block 0 to start upload
    let _ = sock.send_to(&[0x00, 0x04, 0x00, 0x00], peer).await;
    let mut expected_block: u16 = 1;
    let mut received = 0u64;
    let mut buf = vec![0u8; 4 + blksize + 16];

    loop {
        let Ok(Ok((n, src))) =
            tokio::time::timeout(Duration::from_secs(5), sock.recv_from(&mut buf)).await
        else {
            push_log("TFTP", &peer_ip, "WRQ", &filename, "超时中断", received);
            return;
        };
        if src != peer || n < 4 {
            continue;
        }
        let op = u16::from_be_bytes([buf[0], buf[1]]);
        let blk = u16::from_be_bytes([buf[2], buf[3]]);
        if op != 3 {
            break;
        }
        if blk == expected_block {
            let payload = &buf[4..n];
            if received + payload.len() as u64 > MAX_UPLOAD_BYTES {
                let _ = sock.send_to(&build_tftp_error(3, "Disk full / limit"), peer).await;
                return;
            }
            if file.write_all(payload).await.is_err() {
                return;
            }
            received += payload.len() as u64;
            let ack = [0x00, 0x04, buf[2], buf[3]];
            let _ = sock.send_to(&ack, peer).await;
            if payload.len() < blksize {
                break;
            }
            expected_block = expected_block.wrapping_add(1);
        } else if blk == expected_block.wrapping_sub(1) {
            let ack = [0x00, 0x04, buf[2], buf[3]];
            let _ = sock.send_to(&ack, peer).await;
        }
    }
    let _ = file.flush().await;
    push_log("TFTP", &peer_ip, "WRQ", &filename, "OK 已接收", received);
}

#[tauri::command]
pub fn native_fileserver_default_dir() -> String {
    default_share_dir()
}

#[tauri::command]
pub async fn native_fileserver_start(
    root_dir: String,
    enable_http: bool,
    http_port: u16,
    enable_tftp: bool,
    tftp_port: u16,
    allow_upload: bool,
    auto_stop_mins: Option<u64>,
) -> Result<FileServerStatus, String> {
    if !enable_http && !enable_tftp {
        return Err("请至少启用 HTTP 或 TFTP 服务之一".to_string());
    }
    let root_path = PathBuf::from(root_dir.trim());
    if !root_path.is_dir() {
        return Err(format!("共享目录不存在或不可访问：{}", root_dir.trim()));
    }

    if let Ok(mut st) = server_state().lock() {
        stop_all_locked(&mut st);
    }

    let mut handles = Vec::new();
    let mut final_http_port = http_port;
    let mut final_tftp_port = tftp_port;

    if enable_http {
        let listener = TcpListener::bind(SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, http_port))
            .await
            .map_err(|e| {
                if http_port > 0 && http_port < 1024 {
                    format!("HTTP 绑定端口 {http_port} 失败（非 root 请使用 ≥ 1024 端口如 8080）：{e}")
                } else {
                    format!("HTTP 启动失败：{e}")
                }
            })?;
        final_http_port = listener.local_addr().map(|a| a.port()).unwrap_or(http_port);
        let root_c = root_path.clone();
        handles.push(tokio::spawn(async move {
            loop {
                let Ok((stream, peer)) = listener.accept().await else {
                    break;
                };
                let r = root_c.clone();
                tokio::spawn(handle_http_client(stream, peer.ip().to_string(), r, allow_upload));
            }
        }));
    }

    if enable_tftp {
        let sock = UdpSocket::bind(SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, tftp_port))
            .await
            .map_err(|e| {
                if tftp_port > 0 && tftp_port < 1024 {
                    format!("TFTP 绑定 UDP {tftp_port} 失败（macOS/Linux 非 root 请改用 6969 或提权运行）：{e}")
                } else {
                    format!("TFTP 启动失败：{e}")
                }
            })?;
        final_tftp_port = sock.local_addr().map(|a| a.port()).unwrap_or(tftp_port);
        let root_c = root_path.clone();
        handles.push(tokio::spawn(async move {
            let mut buf = [0u8; 1024];
            loop {
                let Ok((n, peer)) = sock.recv_from(&mut buf).await else {
                    break;
                };
                let pkt = &buf[..n];
                if let Some((opcode, filename, blksize)) = parse_tftp_request(pkt) {
                    let has_opt = blksize != 512;
                    let r = root_c.clone();
                    if opcode == 1 {
                        tokio::spawn(handle_tftp_rrq(peer, r, filename, blksize, has_opt));
                    } else if opcode == 2 {
                        tokio::spawn(handle_tftp_wrq(peer, r, filename, blksize, allow_upload));
                    }
                }
            }
        }));
    }

    let mins = auto_stop_mins.unwrap_or(30).clamp(5, 180);
    let stop_at = Instant::now() + Duration::from_secs(mins * 60);

    // Auto-shutdown guard task
    handles.push(tokio::spawn(async move {
        loop {
            tokio::time::sleep(Duration::from_secs(5)).await;
            let should_stop = server_state()
                .lock()
                .ok()
                .and_then(|st| st.auto_stop_at)
                .is_some_and(|at| Instant::now() >= at);
            if should_stop {
                if let Ok(mut st) = server_state().lock() {
                    stop_all_locked(&mut st);
                }
                push_log("SYS", "local", "AUTO-STOP", "", "已到自动关闭时限，服务已停止", 0);
                break;
            }
        }
    }));

    let status = {
        let mut st = server_state()
            .lock()
            .map_err(|_| "文件服务状态锁异常".to_string())?;
        st.http_running = enable_http;
        st.tftp_running = enable_tftp;
        st.http_port = final_http_port;
        st.tftp_port = final_tftp_port;
        st.root_dir = root_path.display().to_string();
        st.allow_upload = allow_upload;
        st.auto_stop_at = Some(stop_at);
        st.tasks = handles;
        build_status_locked(&st)
    };

    if enable_http {
        push_log("HTTP", "0.0.0.0", "START", &status.root_dir, &format!("监听 :{final_http_port}"), 0);
    }
    if enable_tftp {
        push_log("TFTP", "0.0.0.0", "START", &status.root_dir, &format!("监听 UDP :{final_tftp_port}"), 0);
    }

    let st = server_state()
        .lock()
        .map_err(|_| "文件服务状态锁异常".to_string())?;
    Ok(build_status_locked(&st))
}

#[tauri::command]
pub fn native_fileserver_stop() -> Result<FileServerStatus, String> {
    {
        let mut st = server_state()
            .lock()
            .map_err(|_| "文件服务状态锁异常".to_string())?;
        stop_all_locked(&mut st);
    }
    push_log("SYS", "local", "STOP", "", "服务已手动停止", 0);
    let st = server_state()
        .lock()
        .map_err(|_| "文件服务状态锁异常".to_string())?;
    Ok(build_status_locked(&st))
}

#[tauri::command]
pub fn native_fileserver_extend(mins: Option<u64>) -> Result<FileServerStatus, String> {
    let extra = mins.unwrap_or(30).clamp(5, 180);
    let mut st = server_state()
        .lock()
        .map_err(|_| "文件服务状态锁异常".to_string())?;
    if st.http_running || st.tftp_running {
        st.auto_stop_at = Some(Instant::now() + Duration::from_secs(extra * 60));
    }
    Ok(build_status_locked(&st))
}

#[tauri::command]
pub fn native_fileserver_status() -> Result<FileServerStatus, String> {
    let st = server_state()
        .lock()
        .map_err(|_| "文件服务状态锁异常".to_string())?;
    Ok(build_status_locked(&st))
}

#[tauri::command]
pub fn native_fileserver_clear_logs() -> Result<FileServerStatus, String> {
    let mut st = server_state()
        .lock()
        .map_err(|_| "文件服务状态锁异常".to_string())?;
    st.logs.clear();
    Ok(build_status_locked(&st))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn enforces_safe_root_path_confinement() {
        let dir = std::env::temp_dir().join("netpulse_fs_test_safe");
        let _ = std::fs::create_dir_all(&dir);
        let f = dir.join("firmware.bin");
        let _ = std::fs::write(&f, b"hello");

        assert!(resolve_safe_path(&dir, "/firmware.bin", true).is_some());
        assert!(resolve_safe_path(&dir, "/../../etc/passwd", false).is_none());
        assert!(resolve_safe_path(&dir, "/%2e%2e/secret", false).is_none());
        assert!(resolve_safe_path(&dir, "/bad\0file", false).is_none());
        assert!(resolve_safe_path(&dir, "/new-upload.cfg", false).is_some());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn parses_tftp_rrq_and_blksize_option() {
        let mut pkt = vec![0x00, 0x01];
        pkt.extend_from_slice(b"switch.bin\0octet\0blksize\x001428\0");
        let (op, name, blk) = parse_tftp_request(&pkt).unwrap();
        assert_eq!(op, 1);
        assert_eq!(name, "switch.bin");
        assert_eq!(blk, 1428);
    }
}

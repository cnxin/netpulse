use std::collections::VecDeque;
use std::net::{Ipv4Addr, SocketAddrV4};
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::Serialize;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, BufReader};
use tokio::net::{TcpListener, UdpSocket};
use tokio::task::JoinHandle;

const MAX_LOG_RING: usize = 2000;

const MONTHS: &[&str] = &[
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
];

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SyslogEntry {
    pub id: u64,
    pub received_ms: u64,
    pub transport: String, // "UDP" | "TCP"
    pub source_ip: String,
    pub source_port: u16,
    pub format: String, // "RFC5424" | "RFC3164" | "RAW"
    pub facility: u8,
    pub severity: u8, // 0=Emerg .. 7=Debug
    pub timestamp_text: Option<String>,
    pub hostname: Option<String>,
    pub app_name: Option<String>,
    pub proc_id: Option<String>,
    pub message: String,
    pub raw: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SyslogStatus {
    pub running: bool,
    pub port: u16,
    pub udp_enabled: bool,
    pub tcp_enabled: bool,
    pub loopback_only: bool,
    pub total_received: u64,
    pub buffered_count: usize,
    pub latest_id: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SyslogPollResult {
    pub status: SyslogStatus,
    pub entries: Vec<SyslogEntry>,
}

struct SyslogState {
    running: bool,
    port: u16,
    udp_enabled: bool,
    tcp_enabled: bool,
    loopback_only: bool,
    next_id: u64,
    total_received: u64,
    entries: VecDeque<SyslogEntry>,
    tasks: Vec<JoinHandle<()>>,
}

impl Default for SyslogState {
    fn default() -> Self {
        Self {
            running: false,
            port: 5140,
            udp_enabled: true,
            tcp_enabled: true,
            loopback_only: false,
            next_id: 1,
            total_received: 0,
            entries: VecDeque::with_capacity(256),
            tasks: Vec::new(),
        }
    }
}

fn runtime() -> &'static Mutex<SyslogState> {
    static STATE: OnceLock<Mutex<SyslogState>> = OnceLock::new();
    STATE.get_or_init(|| Mutex::new(SyslogState::default()))
}

fn now_epoch_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

fn nil_opt(s: &str) -> Option<String> {
    if s == "-" || s.is_empty() {
        None
    } else {
        Some(s.to_string())
    }
}

fn split_tag_and_msg(s: &str) -> Option<(String, Option<String>, String)> {
    let colon = s.find(':')?;
    if colon == 0 || colon > 64 {
        return None;
    }
    let head = &s[..colon];
    if head.contains(' ') {
        return None;
    }
    let msg = s[colon + 1..].trim_start().to_string();
    if let Some(open) = head.find('[') {
        if let Some(close) = head[open + 1..].find(']') {
            let app = head[..open].to_string();
            let pid = head[open + 1..open + 1 + close].to_string();
            return Some((app, Some(pid), msg));
        }
    }
    Some((head.to_string(), None, msg))
}

/// Parses RFC 5424, RFC 3164 (BSD), and Cisco/Huawei/H3C vendor syslog lines cleanly.
pub fn parse_syslog_line(
    raw: &str,
    source_ip: &str,
    source_port: u16,
    transport: &str,
    id: u64,
) -> SyslogEntry {
    let trimmed = raw.trim_end_matches(['\r', '\n']);
    let mut facility: u8 = 1;
    let mut severity: u8 = 6;
    let mut body = trimmed;

    if let Some(after_lt) = trimmed.strip_prefix('<') {
        if let Some(gt) = after_lt.find('>') {
            if gt > 0 && gt <= 3 {
                if let Ok(pri) = after_lt[..gt].parse::<u16>() {
                    facility = ((pri >> 3).min(23)) as u8;
                    severity = (pri & 7) as u8;
                    body = &after_lt[gt + 1..];
                }
            }
        }
    }

    // 1. RFC 5424: `1 <ts> <host> <app> <pid> <msgid> <sd> [msg]`
    if let Some(after_ver) = body.strip_prefix("1 ") {
        let mut parts = after_ver.splitn(6, ' ');
        if let (Some(ts), Some(host), Some(app), Some(pid), Some(_msgid), Some(rest)) = (
            parts.next(),
            parts.next(),
            parts.next(),
            parts.next(),
            parts.next(),
            parts.next(),
        ) {
            let msg = if let Some(after_nil) = rest.strip_prefix('-') {
                after_nil.trim_start()
            } else if rest.starts_with('[') {
                // Skip one or more `[...]` structured-data blocks
                let mut idx = 0usize;
                let bytes = rest.as_bytes();
                while idx < bytes.len() && bytes[idx] == b'[' {
                    if let Some(rel) = rest[idx..].find(']') {
                        idx += rel + 1;
                    } else {
                        break;
                    }
                }
                rest[idx..].trim_start()
            } else {
                rest
            };
            return SyslogEntry {
                id,
                received_ms: now_epoch_ms(),
                transport: transport.to_string(),
                source_ip: source_ip.to_string(),
                source_port,
                format: "RFC5424".to_string(),
                facility,
                severity,
                timestamp_text: nil_opt(ts),
                hostname: nil_opt(host),
                app_name: nil_opt(app),
                proc_id: nil_opt(pid),
                message: msg.trim_start_matches('\u{FEFF}').to_string(),
                raw: trimmed.to_string(),
            };
        }
    }

    // 2. RFC 3164 (BSD) + Cisco/Huawei optional leading sequence number `123: `
    let mut rest = body.trim_start();
    if let Some(colon) = rest.find(':') {
        if colon > 0 && colon <= 8 && rest[..colon].chars().all(|c| c.is_ascii_digit()) {
            rest = rest[colon + 1..].trim_start();
        }
    }
    let clean_start = rest.trim_start_matches(['*', '.']);
    let starts_with_month = MONTHS.iter().any(|m| {
        clean_start.starts_with(m) && clean_start.as_bytes().get(3) == Some(&b' ')
    });

    if starts_with_month {
        // Expect `Mon DD HH:MM:SS` (optionally followed by year or `:`)
        let toks: Vec<&str> = clean_start.split_whitespace().collect();
        if toks.len() >= 3 && toks[2].contains(':') {
            let ts_end_tok = if toks.len() >= 4
                && toks[3].len() == 4
                && toks[3].chars().all(|c| c.is_ascii_digit())
            {
                4
            } else {
                3
            };
            let ts_text = toks[..ts_end_tok].join(" ").trim_end_matches(':').to_string();
            let after_ts = toks[ts_end_tok..].join(" ");
            let after_ts = after_ts.trim_start();

            let mut host: Option<String> = None;
            let mut app: Option<String> = None;
            let mut pid: Option<String> = None;
            let mut msg = after_ts.to_string();

            if after_ts.starts_with('%') {
                // Cisco `%FACILITY-SEV-MNEMONIC:` or Huawei `%%01MODULE/4/NAME:`
                if let Some(colon) = after_ts.find(':') {
                    if colon > 0 && colon < 72 {
                        app = Some(after_ts[..colon].to_string());
                        msg = after_ts[colon + 1..].trim_start().to_string();
                    }
                }
            } else if let Some((first_tok, tail)) = after_ts.split_once(' ') {
                let tail = tail.trim_start();
                if first_tok.ends_with(':') && !first_tok.contains('.') {
                    if let Some((a, p, m)) = split_tag_and_msg(after_ts) {
                        app = Some(a);
                        pid = p;
                        msg = m;
                    }
                } else {
                    host = Some(first_tok.to_string());
                    if tail.starts_with('%') {
                        if let Some(colon) = tail.find(':') {
                            if colon > 0 && colon < 72 {
                                app = Some(tail[..colon].to_string());
                                msg = tail[colon + 1..].trim_start().to_string();
                            }
                        }
                    } else if let Some((a, p, m)) = split_tag_and_msg(tail) {
                        app = Some(a);
                        pid = p;
                        msg = m;
                    } else {
                        msg = tail.to_string();
                    }
                }
            }

            return SyslogEntry {
                id,
                received_ms: now_epoch_ms(),
                transport: transport.to_string(),
                source_ip: source_ip.to_string(),
                source_port,
                format: "RFC3164".to_string(),
                facility,
                severity,
                timestamp_text: Some(ts_text),
                hostname: host,
                app_name: app,
                proc_id: pid,
                message: msg,
                raw: trimmed.to_string(),
            };
        }
    }

    // 3. Lenient vendor / raw fallback
    SyslogEntry {
        id,
        received_ms: now_epoch_ms(),
        transport: transport.to_string(),
        source_ip: source_ip.to_string(),
        source_port,
        format: "RAW".to_string(),
        facility,
        severity,
        timestamp_text: None,
        hostname: None,
        app_name: None,
        proc_id: None,
        message: body.trim().to_string(),
        raw: trimmed.to_string(),
    }
}

fn push_entry(raw: &str, src_ip: String, src_port: u16, transport: &str) {
    if raw.trim().is_empty() {
        return;
    }
    if let Ok(mut st) = runtime().lock() {
        let id = st.next_id;
        st.next_id += 1;
        st.total_received += 1;
        let entry = parse_syslog_line(raw, &src_ip, src_port, transport, id);
        st.entries.push_back(entry);
        while st.entries.len() > MAX_LOG_RING {
            st.entries.pop_front();
        }
    }
}

fn snapshot_status(st: &SyslogState) -> SyslogStatus {
    SyslogStatus {
        running: st.running,
        port: st.port,
        udp_enabled: st.udp_enabled,
        tcp_enabled: st.tcp_enabled,
        loopback_only: st.loopback_only,
        total_received: st.total_received,
        buffered_count: st.entries.len(),
        latest_id: st.entries.back().map(|e| e.id).unwrap_or(0),
    }
}

fn stop_tasks_locked(st: &mut SyslogState) {
    for h in st.tasks.drain(..) {
        h.abort();
    }
    st.running = false;
}

#[tauri::command]
pub async fn native_syslog_start(
    port: Option<u16>,
    enable_udp: Option<bool>,
    enable_tcp: Option<bool>,
    loopback_only: Option<bool>,
) -> Result<SyslogStatus, String> {
    let bind_port = port.unwrap_or(5140);
    let udp_on = enable_udp.unwrap_or(true);
    let tcp_on = enable_tcp.unwrap_or(true);
    let lo_only = loopback_only.unwrap_or(false);

    if !udp_on && !tcp_on {
        return Err("请至少启用 UDP 或 TCP 监听之一".to_string());
    }

    // Stop any previous listener cleanly before rebinding.
    if let Ok(mut st) = runtime().lock() {
        stop_tasks_locked(&mut st);
    }

    let ip = if lo_only {
        Ipv4Addr::LOCALHOST
    } else {
        Ipv4Addr::UNSPECIFIED
    };
    let bind_addr = SocketAddrV4::new(ip, bind_port);

    let udp_sock = if udp_on {
        Some(UdpSocket::bind(bind_addr).await.map_err(|e| {
            if bind_port > 0 && bind_port < 1024 {
                format!("UDP 绑定端口 {bind_port} 失败（非 root 请使用 ≥ 1024 端口如 5140）：{e}")
            } else {
                format!("UDP 绑定端口 {bind_port} 失败：{e}")
            }
        })?)
    } else {
        None
    };

    let actual_port = udp_sock
        .as_ref()
        .and_then(|s| s.local_addr().ok())
        .map(|a| a.port())
        .unwrap_or(bind_port);

    let tcp_listener = if tcp_on {
        Some(
            TcpListener::bind(SocketAddrV4::new(ip, actual_port))
                .await
                .map_err(|e| {
                    if actual_port > 0 && actual_port < 1024 {
                        format!("TCP 绑定端口 {actual_port} 失败（非 root 请使用 ≥ 1024 端口如 5140）：{e}")
                    } else {
                        format!("TCP 绑定端口 {actual_port} 失败：{e}")
                    }
                })?,
        )
    } else {
        None
    };

    let final_port = tcp_listener
        .as_ref()
        .and_then(|l| l.local_addr().ok())
        .map(|a| a.port())
        .unwrap_or(actual_port);

    let mut handles = Vec::new();

    if let Some(sock) = udp_sock {
        handles.push(tokio::spawn(async move {
            let mut buf = [0u8; 8192];
            loop {
                match sock.recv_from(&mut buf).await {
                    Ok((n, src)) if n > 0 => {
                        let text = String::from_utf8_lossy(&buf[..n]);
                        for line in text.lines() {
                            push_entry(line, src.ip().to_string(), src.port(), "UDP");
                        }
                    }
                    Ok(_) => {}
                    Err(_) => break,
                }
            }
        }));
    }

    if let Some(listener) = tcp_listener {
        handles.push(tokio::spawn(async move {
            loop {
                let Ok((stream, peer)) = listener.accept().await else {
                    break;
                };
                tokio::spawn(async move {
                    let mut reader = BufReader::new(stream);
                    let mut line_buf = Vec::with_capacity(512);
                    loop {
                        line_buf.clear();
                        match reader.read_until(b'\n', &mut line_buf).await {
                            Ok(0) => break,
                            Ok(_) => {
                                let raw = String::from_utf8_lossy(&line_buf);
                                let trimmed = raw.trim();
                                // Support RFC 6587 octet-counting `<len> <msg>` as well as newline framing
                                if let Some((len_str, rest)) = trimmed.split_once(' ') {
                                    if !len_str.is_empty()
                                        && len_str.chars().all(|c| c.is_ascii_digit())
                                        && rest.starts_with('<')
                                    {
                                        push_entry(rest, peer.ip().to_string(), peer.port(), "TCP");
                                        continue;
                                    }
                                }
                                push_entry(trimmed, peer.ip().to_string(), peer.port(), "TCP");
                            }
                            Err(_) => break,
                        }
                    }
                    let mut _s = reader.into_inner();
                    let _ = _s.read(&mut [0u8; 1]).await;
                });
            }
        }));
    }

    let mut st = runtime().lock().map_err(|_| "Syslog 状态锁异常".to_string())?;
    st.running = true;
    st.port = final_port;
    st.udp_enabled = udp_on;
    st.tcp_enabled = tcp_on;
    st.loopback_only = lo_only;
    st.tasks = handles;
    Ok(snapshot_status(&st))
}

#[tauri::command]
pub fn native_syslog_stop() -> Result<SyslogStatus, String> {
    let mut st = runtime().lock().map_err(|_| "Syslog 状态锁异常".to_string())?;
    stop_tasks_locked(&mut st);
    Ok(snapshot_status(&st))
}

#[tauri::command]
pub fn native_syslog_clear() -> Result<SyslogStatus, String> {
    let mut st = runtime().lock().map_err(|_| "Syslog 状态锁异常".to_string())?;
    st.entries.clear();
    st.total_received = 0;
    Ok(snapshot_status(&st))
}

#[tauri::command]
pub fn native_syslog_poll(since_id: Option<u64>) -> Result<SyslogPollResult, String> {
    let st = runtime().lock().map_err(|_| "Syslog 状态锁异常".to_string())?;
    let status = snapshot_status(&st);
    let entries = match since_id {
        Some(after) if after > 0 => st
            .entries
            .iter()
            .filter(|e| e.id > after)
            .cloned()
            .collect(),
        _ => st.entries.iter().cloned().collect(),
    };
    Ok(SyslogPollResult { status, entries })
}

#[tauri::command]
pub async fn native_syslog_send_test(port: Option<u16>) -> Result<String, String> {
    let target_port = port.unwrap_or_else(|| {
        runtime()
            .lock()
            .map(|st| st.port)
            .unwrap_or(5140)
    });
    let sock = UdpSocket::bind(SocketAddrV4::new(Ipv4Addr::LOCALHOST, 0))
        .await
        .map_err(|e| format!("无法创建测试 UDP 套接字：{e}"))?;
    let dst = SocketAddrV4::new(Ipv4Addr::LOCALHOST, target_port);

    let samples = [
        "<131>1 2026-12-23T12:15:00Z core-sw-01 bgpd 4120 ID47 [meta site=\"dc-a\"] Peer 10.20.0.1 session down (Hold Timer Expired)",
        "<188>Dec 23 12:15:01 edge-fw-02 %LINK-4-UPDOWN: Interface GigabitEthernet0/0/1 changed state to down",
        "<134>Dec 23 12:15:02 huawei-agg %%01IFNET/6/LINK_UPDOWN(l): Eth-Trunk10 protocol state turned UP",
    ];
    for s in samples {
        sock.send_to(s.as_bytes(), dst)
            .await
            .map_err(|e| format!("发送测试日志失败：{e}"))?;
    }
    Ok(format!("已向 127.0.0.1:{target_port} 发送 3 条测试日志（RFC 5424 / 思科 / 华为）"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_rfc5424_rfc3164_and_vendor_syslog() {
        let e1 = parse_syslog_line(
            "<131>1 2026-12-23T12:00:00Z core-sw bgpd 4120 - [meta a=\"1\"] BGP peer down",
            "10.0.0.1",
            514,
            "UDP",
            1,
        );
        assert_eq!(e1.format, "RFC5424");
        assert_eq!(e1.facility, 16);
        assert_eq!(e1.severity, 3);
        assert_eq!(e1.hostname.as_deref(), Some("core-sw"));
        assert_eq!(e1.app_name.as_deref(), Some("bgpd"));
        assert_eq!(e1.message, "BGP peer down");

        let e2 = parse_syslog_line(
            "<188>124: Dec 23 12:15:01 %LINK-4-UPDOWN: Interface Gi0/1 changed state to down",
            "10.0.0.2",
            514,
            "UDP",
            2,
        );
        assert_eq!(e2.format, "RFC3164");
        assert_eq!(e2.severity, 4);
        assert_eq!(e2.app_name.as_deref(), Some("%LINK-4-UPDOWN"));
        assert!(e2.message.contains("Gi0/1"));

        let e3 = parse_syslog_line(
            "<134>Dec 23 12:15:02 hw-sw %%01IFNET/6/UP: Eth-Trunk1 UP",
            "10.0.0.3",
            514,
            "TCP",
            3,
        );
        assert_eq!(e3.format, "RFC3164");
        assert_eq!(e3.hostname.as_deref(), Some("hw-sw"));
        assert_eq!(e3.app_name.as_deref(), Some("%%01IFNET/6/UP"));
    }
}

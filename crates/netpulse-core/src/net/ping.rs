use std::process::Stdio;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::time::{Duration, Instant};

use serde::Serialize;
use tokio::io::{AsyncBufReadExt, BufReader};
use tokio::net::{lookup_host, TcpStream};
use tokio::process::Command;

use super::{configure_hidden_command, decode_os_bytes, validate_host};

static TRACE_SESSION_SEQ: AtomicU64 = AtomicU64::new(0);
static TRACE_CANCEL_FLAG: AtomicBool = AtomicBool::new(false);

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PingResult {
    pub ok: bool,
    pub status: String, // ok | timeout | unreachable | error
    pub host: String,
    pub ip: Option<String>,
    pub rtt_ms: Option<f64>,
    pub ttl: Option<u32>,
    pub message: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TcpingResult {
    pub ok: bool,
    pub status: String, // open | refused | timeout | error
    pub host: String,
    pub ip: Option<String>,
    pub port: u16,
    pub rtt_ms: Option<f64>,
    pub message: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TraceHop {
    pub hop: u8,
    pub ip: Option<String>,
    pub rtts_ms: Vec<f64>,
    pub avg_ms: Option<f64>,
    pub timed_out: bool,
    pub reached: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TracerouteResult {
    pub host: String,
    pub hops: Vec<TraceHop>,
    pub elapsed_ms: u64,
    pub raw_note: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "event", content = "data", rename_all = "camelCase")]
pub enum TraceStreamEvent {
    #[serde(rename_all = "camelCase")]
    Started {
        host: String,
        target_ip: Option<String>,
        max_hops: u8,
    },
    #[serde(rename_all = "camelCase")]
    Probing { hop: u8 },
    Hop(TraceHop),
    #[serde(rename_all = "camelCase")]
    Done {
        host: String,
        elapsed_ms: u64,
        cancelled: bool,
        reached: bool,
        raw_note: Option<String>,
    },
}

fn is_trace_cancelled(session_id: u64) -> bool {
    TRACE_CANCEL_FLAG.load(Ordering::SeqCst) || TRACE_SESSION_SEQ.load(Ordering::SeqCst) != session_id
}

pub fn native_traceroute_cancel() {
    TRACE_CANCEL_FLAG.store(true, Ordering::SeqCst);
}

/// Parses ICMP ping stdout across English/Chinese Windows, macOS, and Linux locales.
pub fn parse_ping_output(stdout: &str, ok_exit: bool) -> (Option<String>, Option<f64>, Option<u32>) {
    let mut ip: Option<String> = None;
    let mut rtt_ms: Option<f64> = None;
    let mut ttl: Option<u32> = None;

    for line in stdout.lines() {
        let trimmed = line.trim();
        if ip.is_none() {
            for (open, close) in [('(', ')'), ('[', ']')] {
                if let Some(s) = trimmed.find(open) {
                    if let Some(e) = trimmed[s + 1..].find(close) {
                        let cand = trimmed[s + 1..s + 1 + e].trim();
                        if cand.parse::<std::net::IpAddr>().is_ok() {
                            ip = Some(cand.to_string());
                            break;
                        }
                    }
                }
            }
        }
        if ip.is_none() {
            for tok in trimmed.split_whitespace() {
                let cand = tok.trim_matches(|c| matches!(c, '(' | ')' | '[' | ']' | ':' | ','));
                if cand.parse::<std::net::IpAddr>().is_ok() {
                    ip = Some(cand.to_string());
                    break;
                }
            }
        }
        if rtt_ms.is_none() {
            let lower = trimmed.to_ascii_lowercase();
            for marker in ["time=", "time<", "时间=", "时间<"] {
                let target_src = if marker.is_ascii() { &lower } else { trimmed };
                if let Some(idx) = target_src.find(marker) {
                    let rest = &target_src[idx + marker.len()..];
                    let num_str: String = rest
                        .chars()
                        .skip_while(|c| c.is_whitespace())
                        .take_while(|c| c.is_ascii_digit() || *c == '.')
                        .collect();
                    if let Ok(v) = num_str.parse::<f64>() {
                        rtt_ms = Some(if marker.ends_with('<') { v.min(0.5) } else { v });
                        break;
                    }
                }
            }
        }
        if ttl.is_none() {
            let lower = trimmed.to_ascii_lowercase();
            if let Some(idx) = lower.find("ttl=") {
                let rest = &lower[idx + 4..];
                let num_str: String = rest
                    .chars()
                    .take_while(|c| c.is_ascii_digit())
                    .collect();
                if let Ok(v) = num_str.parse::<u32>() {
                    ttl = Some(v);
                }
            }
        }
    }

    if !ok_exit && rtt_ms.is_none() {
        return (ip, None, ttl);
    }
    (ip, rtt_ms, ttl)
}

/// Builds platform-appropriate ICMP ping command binary + argument vector.
/// Clamps `payload_bytes` to `0..=8972` and `ttl` to `1..=255` to prevent invalid OS flags.
pub fn build_ping_command_spec(
    target_os: &str,
    clean_host: &str,
    timeout_ms: u64,
    payload_bytes: Option<u16>,
    ttl: Option<u8>,
) -> (&'static str, Vec<String>) {
    let payload = payload_bytes.map(|b| b.min(8972));
    let clamped_ttl = ttl.map(|t| t.max(1));

    match target_os {
        "windows" => {
            let mut args = vec![
                "-n".to_string(),
                "1".to_string(),
                "-w".to_string(),
                timeout_ms.to_string(),
            ];
            if let Some(sz) = payload {
                args.push("-l".to_string());
                args.push(sz.to_string());
            }
            if let Some(t) = clamped_ttl {
                args.push("-i".to_string());
                args.push(t.to_string());
            }
            args.push(clean_host.to_string());
            ("ping", args)
        }
        "macos" => {
            let mut args = vec![
                "-c".to_string(),
                "1".to_string(),
                "-W".to_string(),
                timeout_ms.to_string(),
            ];
            if let Some(sz) = payload {
                args.push("-s".to_string());
                args.push(sz.to_string());
            }
            if let Some(t) = clamped_ttl {
                args.push("-m".to_string());
                args.push(t.to_string());
            }
            args.push(clean_host.to_string());
            ("/sbin/ping", args)
        }
        "android" => {
            let sec = timeout_ms.div_ceil(1000).max(1);
            let mut args = vec![
                "-c".to_string(),
                "1".to_string(),
                "-W".to_string(),
                sec.to_string(),
            ];
            if let Some(sz) = payload {
                args.push("-s".to_string());
                args.push(sz.to_string());
            }
            if let Some(t) = clamped_ttl {
                args.push("-t".to_string());
                args.push(t.to_string());
            }
            args.push(clean_host.to_string());
            ("/system/bin/ping", args)
        }
        _ => {
            let sec = timeout_ms.div_ceil(1000).max(1);
            let mut args = vec![
                "-c".to_string(),
                "1".to_string(),
                "-W".to_string(),
                sec.to_string(),
            ];
            if let Some(sz) = payload {
                args.push("-s".to_string());
                args.push(sz.to_string());
            }
            if let Some(t) = clamped_ttl {
                args.push("-t".to_string());
                args.push(t.to_string());
            }
            args.push(clean_host.to_string());
            ("ping", args)
        }
    }
}

pub async fn native_ping(host: String, timeout_ms: Option<u64>) -> Result<PingResult, String> {
    native_ping_with_options(host, timeout_ms, None, None).await
}

pub async fn native_ping_with_options(
    host: String,
    timeout_ms: Option<u64>,
    payload_bytes: Option<u16>,
    ttl: Option<u8>,
) -> Result<PingResult, String> {
    let clean_host = validate_host(&host)?;
    if cfg!(target_os = "ios") {
        return Err("iOS 系统沙盒禁止调用系统 ping 子进程，请切换至「TCPing（任意端口）」探测 443 / 80 / 22 等端口".to_string());
    }
    let timeout = timeout_ms.unwrap_or(2500).clamp(300, 10_000);
    let started = Instant::now();

    let os_tag = if cfg!(target_os = "windows") {
        "windows"
    } else if cfg!(target_os = "macos") {
        "macos"
    } else if cfg!(target_os = "android") {
        "android"
    } else {
        "linux"
    };
    let (bin, args) = build_ping_command_spec(os_tag, &clean_host, timeout, payload_bytes, ttl);
    let mut cmd = Command::new(bin);
    cmd.args(&args);
    configure_hidden_command(&mut cmd);

    let output = tokio::time::timeout(Duration::from_millis(timeout + 1500), cmd.output())
        .await
        .map_err(|_| "ICMP Ping 执行超时".to_string())?
        .map_err(|e| format!("无法调用系统 ping：{e}"))?;

    let stdout = decode_os_bytes(&output.stdout);
    let stderr = decode_os_bytes(&output.stderr);
    let ok_exit = output.status.success();
    let (ip, rtt_ms, ttl) = parse_ping_output(&stdout, ok_exit);

    if ok_exit || rtt_ms.is_some() {
        let final_rtt = rtt_ms.unwrap_or_else(|| started.elapsed().as_secs_f64() * 1000.0);
        return Ok(PingResult {
            ok: true,
            status: "ok".to_string(),
            host: clean_host,
            ip,
            rtt_ms: Some((final_rtt * 100.0).round() / 100.0),
            ttl,
            message: ttl
                .map(|v| format!("ICMP 回复 · TTL={v}"))
                .unwrap_or_else(|| "ICMP 回复".to_string()),
        });
    }

    let combined = format!("{stdout}\n{stderr}").to_ascii_lowercase();
    let status = if combined.contains("unreachable") || combined.contains("无法访问") {
        "unreachable"
    } else if combined.contains("timed out")
        || combined.contains("timeout")
        || combined.contains("100% packet loss")
        || combined.contains("100.0% packet loss")
        || combined.contains("请求超时")
    {
        "timeout"
    } else {
        "error"
    };
    let msg = if status == "timeout" {
        "请求超时（无 ICMP 回复）".to_string()
    } else if status == "unreachable" {
        "目标主机或网络不可达".to_string()
    } else {
        stderr
            .lines()
            .next()
            .or_else(|| stdout.lines().last())
            .unwrap_or("ICMP Ping 失败")
            .trim()
            .to_string()
    };

    Ok(PingResult {
        ok: false,
        status: status.to_string(),
        host: clean_host,
        ip,
        rtt_ms: None,
        ttl: None,
        message: msg,
    })
}

pub async fn native_tcping(
    host: String,
    port: u16,
    timeout_ms: Option<u64>,
) -> Result<TcpingResult, String> {
    let clean_host = validate_host(&host)?;
    if port == 0 {
        return Err("端口必须在 1–65535 之间".to_string());
    }
    let timeout = Duration::from_millis(timeout_ms.unwrap_or(2500).clamp(200, 10_000));

    let addr_target = if clean_host.contains(':') && !clean_host.starts_with('[') {
        format!("[{clean_host}]:{port}")
    } else {
        format!("{clean_host}:{port}")
    };

    let resolved = tokio::time::timeout(timeout, lookup_host(&addr_target))
        .await
        .map_err(|_| "DNS 解析超时".to_string())?
        .map_err(|e| format!("DNS 解析失败：{e}"))?
        .next()
        .ok_or_else(|| "未解析到目标 IP 地址".to_string())?;

    let ip_str = resolved.ip().to_string();
    let started = Instant::now();
    match tokio::time::timeout(timeout, TcpStream::connect(resolved)).await {
        Ok(Ok(_stream)) => {
            let ms = (started.elapsed().as_secs_f64() * 1000.0 * 100.0).round() / 100.0;
            Ok(TcpingResult {
                ok: true,
                status: "open".to_string(),
                host: clean_host,
                ip: Some(ip_str),
                port,
                rtt_ms: Some(ms),
                message: "TCP 三次握手成功".to_string(),
            })
        }
        Ok(Err(e)) => {
            let refused = e.kind() == std::io::ErrorKind::ConnectionRefused;
            Ok(TcpingResult {
                ok: false,
                status: if refused { "refused" } else { "error" }.to_string(),
                host: clean_host,
                ip: Some(ip_str),
                port,
                rtt_ms: None,
                message: if refused {
                    "目标拒绝连接（端口未开放或被防火墙 RST）".to_string()
                } else {
                    format!("TCP 连接失败：{e}")
                },
            })
        }
        Err(_) => Ok(TcpingResult {
            ok: false,
            status: "timeout".to_string(),
            host: clean_host,
            ip: Some(ip_str),
            port,
            rtt_ms: None,
            message: format!("TCP 连接超时（>{}ms）", timeout.as_millis()),
        }),
    }
}

fn is_ms_unit_token(tok: &str) -> bool {
    tok.eq_ignore_ascii_case("ms") || tok == "毫秒" || tok.contains('\u{FFFD}')
}

/// Parses a single traceroute / tracert output line into a `TraceHop` (handles EN/ZH/GBK-lossy).
pub fn parse_traceroute_line(raw_line: &str, target_ip: Option<&str>) -> Option<TraceHop> {
    let line = raw_line.trim();
    if line.is_empty() {
        return None;
    }
    let mut tokens = line.split_whitespace();
    let first = tokens.next()?;
    let hop_num = first.parse::<u8>().ok()?;
    if hop_num == 0 || hop_num > 64 {
        return None;
    }

    let rest: Vec<&str> = tokens.collect();
    if rest.is_empty() {
        return None;
    }

    let mut hop_ip: Option<String> = None;
    let mut rtts: Vec<f64> = Vec::new();
    let mut saw_star = false;

    let mut i = 0;
    while i < rest.len() {
        let tok = rest[i].trim_matches(|c| matches!(c, '(' | ')' | '[' | ']' | ','));
        if tok == "*" {
            saw_star = true;
            i += 1;
            continue;
        }
        if hop_ip.is_none() && tok.parse::<std::net::IpAddr>().is_ok() {
            hop_ip = Some(tok.to_string());
            i += 1;
            continue;
        }
        if tok == "<1" && i + 1 < rest.len() && is_ms_unit_token(rest[i + 1]) {
            rtts.push(0.5);
            i += 2;
            continue;
        }
        if let Ok(v) = tok.parse::<f64>() {
            if i + 1 < rest.len() && is_ms_unit_token(rest[i + 1]) {
                rtts.push((v * 100.0).round() / 100.0);
                i += 2;
                continue;
            }
        }
        if let Some(num_part) = tok
            .strip_suffix("ms")
            .or_else(|| tok.strip_suffix("MS"))
            .or_else(|| tok.strip_suffix("毫秒"))
        {
            let clean = num_part.trim_start_matches('<');
            if let Ok(v) = clean.parse::<f64>() {
                rtts.push(if num_part.starts_with('<') { 0.5 } else { v });
            }
        }
        i += 1;
    }

    if hop_ip.is_none() && rtts.is_empty() && !saw_star {
        return None;
    }

    let avg_ms = if rtts.is_empty() {
        None
    } else {
        let sum: f64 = rtts.iter().sum();
        Some(((sum / rtts.len() as f64) * 100.0).round() / 100.0)
    };
    let timed_out = hop_ip.is_none() && rtts.is_empty();
    let reached = match (hop_ip.as_deref(), target_ip) {
        (Some(h), Some(t)) => h == t,
        _ => false,
    };

    Some(TraceHop {
        hop: hop_num,
        ip: hop_ip,
        rtts_ms: rtts,
        avg_ms,
        timed_out,
        reached,
    })
}

/// Parses full traceroute/tracert output lines into structured hops.
pub fn parse_traceroute_output(stdout: &str) -> Vec<TraceHop> {
    stdout
        .lines()
        .filter_map(|l| parse_traceroute_line(l, None))
        .collect()
}

/// Parses a single `/system/bin/ping -c 1 -t <ttl>` reply (used for rootless Android traceroute).
/// Returns `(hop_ip, rtt_ms, reached_destination)`.
pub fn parse_ttl_ping_reply(stdout: &str, ok_exit: bool) -> (Option<String>, Option<f64>, bool) {
    let (ip, rtt, _ttl) = parse_ping_output(stdout, ok_exit);
    if ok_exit || rtt.is_some() {
        return (ip, rtt, true);
    }
    for line in stdout.lines() {
        let lower = line.to_ascii_lowercase();
        if lower.contains("time to live exceeded")
            || lower.contains("time exceeded")
            || lower.contains("ttl exceeded")
        {
            for tok in line.split_whitespace() {
                let clean = tok.trim_matches(|c| matches!(c, '(' | ')' | '[' | ']' | ':' | ','));
                if clean.parse::<std::net::IpAddr>().is_ok() {
                    return (Some(clean.to_string()), None, false);
                }
            }
        }
    }
    (None, None, false)
}

async fn resolve_target_ip_hint(clean_host: &str) -> Option<String> {
    if clean_host.parse::<std::net::IpAddr>().is_ok() {
        return Some(clean_host.to_string());
    }
    let addr_target = if clean_host.contains(':') && !clean_host.starts_with('[') {
        format!("[{clean_host}]:80")
    } else {
        format!("{clean_host}:80")
    };
    let resolved = tokio::time::timeout(Duration::from_secs(3), lookup_host(addr_target))
        .await
        .ok()?
        .ok()?
        .next()
        .map(|sa| sa.ip().to_string());
    resolved
}

#[allow(dead_code)]
async fn probe_single_android_hop(
    clean_host: &str,
    ttl: u8,
    per_hop_ms: u64,
    target_ip: Option<&str>,
) -> TraceHop {
    let sec = per_hop_ms.div_ceil(1000).max(1).to_string();
    // Run 2 probes for the same TTL in parallel so each hop resolves in ~1x timeout instead of 2x.
    let mut handles = Vec::with_capacity(2);
    for _ in 0..2 {
        let host_c = clean_host.to_string();
        let sec_c = sec.clone();
        handles.push(tokio::spawn(async move {
            let t0 = Instant::now();
            let mut cmd = Command::new("/system/bin/ping");
            cmd.args(["-c", "1", "-t", &ttl.to_string(), "-W", &sec_c, &host_c]);
            configure_hidden_command(&mut cmd);
            let out = tokio::time::timeout(Duration::from_millis(per_hop_ms + 1200), cmd.output())
                .await
                .ok()?
                .ok()?;
            let stdout = String::from_utf8_lossy(&out.stdout);
            let stderr = String::from_utf8_lossy(&out.stderr);
            let combined = format!("{stdout}\n{stderr}");
            let (ip_opt, rtt_opt, is_dest) = parse_ttl_ping_reply(&combined, out.status.success());
            ip_opt.map(|ip| {
                let measured = rtt_opt.unwrap_or_else(|| {
                    (t0.elapsed().as_secs_f64() * 1000.0 * 100.0).round() / 100.0
                });
                (ip, measured, is_dest)
            })
        }));
    }

    let mut hop_ip: Option<String> = None;
    let mut rtts: Vec<f64> = Vec::new();
    let mut reached = false;

    for h in handles {
        if let Ok(Some((ip, measured, is_dest))) = h.await {
            if is_dest || target_ip == Some(ip.as_str()) {
                reached = true;
            }
            hop_ip = Some(ip);
            rtts.push(measured);
        }
    }

    let avg_ms = if rtts.is_empty() {
        None
    } else {
        let sum: f64 = rtts.iter().sum();
        Some(((sum / rtts.len() as f64) * 100.0).round() / 100.0)
    };
    let timed_out = hop_ip.is_none() && rtts.is_empty();
    TraceHop {
        hop: ttl,
        ip: hop_ip,
        rtts_ms: rtts,
        avg_ms,
        timed_out,
        reached,
    }
}

#[allow(dead_code)]
async fn run_android_ttl_traceroute_stream<F>(
    clean_host: String,
    target_ip: Option<String>,
    hops_limit: u8,
    per_hop_ms: u64,
    session_id: u64,
    on_event: &F,
) -> Result<TracerouteResult, String>
where
    F: Fn(TraceStreamEvent) + Send + Sync,
{
    let started = Instant::now();
    let mut hops: Vec<TraceHop> = Vec::new();
    let mut consecutive_timeouts: u8 = 0;
    let mut reached_dest = false;
    let mut cancelled = false;

    on_event(TraceStreamEvent::Started {
        host: clean_host.clone(),
        target_ip: target_ip.clone(),
        max_hops: hops_limit,
    });

    for ttl in 1..=hops_limit {
        if is_trace_cancelled(session_id) {
            cancelled = true;
            break;
        }
        on_event(TraceStreamEvent::Probing { hop: ttl });

        let hop = probe_single_android_hop(&clean_host, ttl, per_hop_ms, target_ip.as_deref()).await;

        if is_trace_cancelled(session_id) {
            cancelled = true;
            break;
        }

        if hop.timed_out {
            consecutive_timeouts = consecutive_timeouts.saturating_add(1);
        } else {
            consecutive_timeouts = 0;
        }
        let is_reached = hop.reached;
        on_event(TraceStreamEvent::Hop(hop.clone()));
        hops.push(hop);

        if is_reached {
            reached_dest = true;
            break;
        }
        if hops.len() >= 6 && consecutive_timeouts >= 5 {
            break;
        }
    }

    let elapsed_ms = started.elapsed().as_millis() as u64;
    on_event(TraceStreamEvent::Done {
        host: clean_host.clone(),
        elapsed_ms,
        cancelled,
        reached: reached_dest,
        raw_note: None,
    });

    Ok(TracerouteResult {
        host: clean_host,
        hops,
        elapsed_ms,
        raw_note: None,
    })
}

fn build_desktop_traceroute_cmd(clean_host: &str, hops_limit: u8, per_hop_ms: u64) -> Command {
    let mut cmd = if cfg!(target_os = "windows") {
        let mut c = Command::new("tracert");
        c.args([
            "-d",
            "-h",
            &hops_limit.to_string(),
            "-w",
            &per_hop_ms.to_string(),
            clean_host,
        ]);
        c
    } else if cfg!(target_os = "macos") {
        let sec = per_hop_ms.div_ceil(1000).max(1);
        let mut c = Command::new("/usr/sbin/traceroute");
        c.args([
            "-n",
            "-q",
            "2",
            "-m",
            &hops_limit.to_string(),
            "-w",
            &sec.to_string(),
            clean_host,
        ]);
        c
    } else {
        let sec = per_hop_ms.div_ceil(1000).max(1);
        let mut c = Command::new("traceroute");
        c.args([
            "-n",
            "-q",
            "2",
            "-m",
            &hops_limit.to_string(),
            "-w",
            &sec.to_string(),
            clean_host,
        ]);
        c
    };
    configure_hidden_command(&mut cmd);
    cmd
}

/// Streams traceroute hops live via callback as each hop finishes.
pub async fn native_traceroute_stream<F>(
    host: String,
    max_hops: Option<u8>,
    timeout_ms: Option<u64>,
    on_event: F,
) -> Result<TracerouteResult, String>
where
    F: Fn(TraceStreamEvent) + Send + Sync,
{
    let clean_host = validate_host(&host)?;
    let hops_limit = max_hops.unwrap_or(20).clamp(1, 30);
    let per_hop_ms = timeout_ms.unwrap_or(1500).clamp(500, 5000);

    if cfg!(target_os = "ios") {
        return Err("iOS 系统沙盒限制调用系统 ICMP 探测子进程，请在桌面端或 Android 端使用路由追踪".to_string());
    }

    let session_id = TRACE_SESSION_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
    TRACE_CANCEL_FLAG.store(false, Ordering::SeqCst);

    let target_ip = resolve_target_ip_hint(&clean_host).await;

    if cfg!(target_os = "android") {
        return run_android_ttl_traceroute_stream(
            clean_host,
            target_ip,
            hops_limit,
            per_hop_ms,
            session_id,
            &on_event,
        )
        .await;
    }

    let started = Instant::now();
    let mut cmd = build_desktop_traceroute_cmd(&clean_host, hops_limit, per_hop_ms);
    cmd.stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);

    let mut child = cmd
        .spawn()
        .map_err(|e| format!("无法调用系统 traceroute/tracert：{e}"))?;

    on_event(TraceStreamEvent::Started {
        host: clean_host.clone(),
        target_ip: target_ip.clone(),
        max_hops: hops_limit,
    });
    on_event(TraceStreamEvent::Probing { hop: 1 });

    let stdout = child
        .stdout
        .take()
        .ok_or_else(|| "无法捕获 traceroute 输出流".to_string())?;
    let mut reader = BufReader::new(stdout);
    let mut buf = Vec::with_capacity(256);
    let mut hops: Vec<TraceHop> = Vec::new();
    let mut reached_dest = false;
    let mut cancelled = false;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(60);

    loop {
        buf.clear();
        let read_fut = reader.read_until(b'\n', &mut buf);
        let cancel_poll = async {
            loop {
                tokio::time::sleep(Duration::from_millis(120)).await;
                if is_trace_cancelled(session_id) {
                    return;
                }
            }
        };

        tokio::select! {
            _ = tokio::time::sleep_until(deadline) => {
                let _ = child.kill().await;
                break;
            }
            _ = cancel_poll => {
                cancelled = true;
                let _ = child.kill().await;
                break;
            }
            res = read_fut => {
                match res {
                    Ok(0) => break,
                    Ok(_) => {
                        let line = decode_os_bytes(&buf);
                        if let Some(hop) = parse_traceroute_line(&line, target_ip.as_deref()) {
                            let hop_num = hop.hop;
                            if hop.reached {
                                reached_dest = true;
                            }
                            on_event(TraceStreamEvent::Hop(hop.clone()));
                            hops.push(hop);
                            if !reached_dest && hop_num < hops_limit {
                                on_event(TraceStreamEvent::Probing { hop: hop_num + 1 });
                            }
                        }
                    }
                    Err(_) => break,
                }
            }
        }
    }

    let _ = child.wait().await;
    let mut stderr_note = None;
    if hops.is_empty() && !cancelled {
        if let Some(mut se) = child.stderr.take() {
            use tokio::io::AsyncReadExt;
            let mut sb = Vec::new();
            if se.read_to_end(&mut sb).await.is_ok() {
                let txt = decode_os_bytes(&sb).trim().to_string();
                if !txt.is_empty() {
                    stderr_note = Some(txt);
                }
            }
        }
    }

    let elapsed_ms = started.elapsed().as_millis() as u64;
    on_event(TraceStreamEvent::Done {
        host: clean_host.clone(),
        elapsed_ms,
        cancelled,
        reached: reached_dest,
        raw_note: stderr_note.clone(),
    });

    Ok(TracerouteResult {
        host: clean_host,
        hops,
        elapsed_ms,
        raw_note: stderr_note,
    })
}

/// Legacy one-shot traceroute command kept for compatibility.
pub async fn native_traceroute(
    host: String,
    max_hops: Option<u8>,
    timeout_ms: Option<u64>,
) -> Result<TracerouteResult, String> {
    let clean_host = validate_host(&host)?;
    let hops_limit = max_hops.unwrap_or(20).clamp(1, 30);
    let per_hop_ms = timeout_ms.unwrap_or(1500).clamp(500, 5000);

    if cfg!(target_os = "ios") {
        return Err("iOS 系统沙盒限制调用系统 ICMP 探测子进程，请在桌面端或 Android 端使用路由追踪".to_string());
    }
    let started = Instant::now();
    let target_ip = resolve_target_ip_hint(&clean_host).await;

    if cfg!(target_os = "android") {
        let mut hops = Vec::new();
        let mut consecutive_timeouts = 0u8;
        for ttl in 1..=hops_limit {
            let hop = probe_single_android_hop(&clean_host, ttl, per_hop_ms, target_ip.as_deref()).await;
            if hop.timed_out {
                consecutive_timeouts = consecutive_timeouts.saturating_add(1);
            } else {
                consecutive_timeouts = 0;
            }
            let reached = hop.reached;
            hops.push(hop);
            if reached || (hops.len() >= 6 && consecutive_timeouts >= 5) {
                break;
            }
        }
        return Ok(TracerouteResult {
            host: clean_host,
            hops,
            elapsed_ms: started.elapsed().as_millis() as u64,
            raw_note: None,
        });
    }

    let mut cmd = build_desktop_traceroute_cmd(&clean_host, hops_limit, per_hop_ms);
    let output = tokio::time::timeout(Duration::from_secs(45), cmd.output())
        .await
        .map_err(|_| "路由追踪总耗时超过 45 秒上限".to_string())?
        .map_err(|e| format!("无法调用系统 traceroute/tracert：{e}"))?;

    let stdout = decode_os_bytes(&output.stdout);
    let hops: Vec<TraceHop> = stdout
        .lines()
        .filter_map(|l| parse_traceroute_line(l, target_ip.as_deref()))
        .collect();
    let raw_note = if hops.is_empty() {
        Some(decode_os_bytes(&output.stderr).trim().to_string())
            .filter(|s| !s.is_empty())
    } else {
        None
    };

    Ok(TracerouteResult {
        host: clean_host,
        hops,
        elapsed_ms: started.elapsed().as_millis() as u64,
        raw_note,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_ping_output_across_locales() {
        let mac = "PING 223.5.5.5 (223.5.5.5): 56 data bytes\n64 bytes from 223.5.5.5: icmp_seq=0 ttl=117 time=14.321 ms";
        let (ip, rtt, ttl) = parse_ping_output(mac, true);
        assert_eq!(ip.as_deref(), Some("223.5.5.5"));
        assert_eq!(rtt, Some(14.321));
        assert_eq!(ttl, Some(117));

        let win_zh = "正在 Ping baidu.com [39.156.66.10] 具有 32 字节的数据:\n来自 39.156.66.10 的回复: 字节=32 时间=23ms TTL=52";
        let (ip2, rtt2, ttl2) = parse_ping_output(win_zh, true);
        assert_eq!(ip2.as_deref(), Some("39.156.66.10"));
        assert_eq!(rtt2, Some(23.0));
        assert_eq!(ttl2, Some(52));
    }

    #[test]
    fn parses_traceroute_hops_cleanly() {
        let sample = "\
 1  192.168.1.1  1.214 ms  1.095 ms
 2  * *
 3  <1 ms  1 ms  2 ms  10.0.0.1
 4  <1 毫秒  2 毫秒  223.5.5.5
";
        let hops: Vec<TraceHop> = sample
            .lines()
            .filter_map(|l| parse_traceroute_line(l, Some("223.5.5.5")))
            .collect();
        assert_eq!(hops.len(), 4);
        assert_eq!(hops[0].ip.as_deref(), Some("192.168.1.1"));
        assert_eq!(hops[0].rtts_ms.len(), 2);
        assert!(!hops[0].reached);
        assert!(hops[1].timed_out);
        assert_eq!(hops[2].ip.as_deref(), Some("10.0.0.1"));
        assert_eq!(hops[2].rtts_ms, vec![0.5, 1.0, 2.0]);
        assert_eq!(hops[3].ip.as_deref(), Some("223.5.5.5"));
        assert_eq!(hops[3].rtts_ms, vec![0.5, 2.0]);
        assert!(hops[3].reached);

        let android_ttl = "PING 223.5.5.5 (223.5.5.5) 56(84) bytes of data.\nFrom 10.20.0.1 icmp_seq=1 Time to live exceeded\n";
        let (hip, _, reached) = parse_ttl_ping_reply(android_ttl, false);
        assert_eq!(hip.as_deref(), Some("10.20.0.1"));
        assert!(!reached);

        let android_dest = "64 bytes from 223.5.5.5: icmp_seq=1 ttl=50 time=24.4 ms";
        let (dip, drtt, reached2) = parse_ttl_ping_reply(android_dest, true);
        assert_eq!(dip.as_deref(), Some("223.5.5.5"));
        assert_eq!(drtt, Some(24.4));
        assert!(reached2);
    }

    #[test]
    fn builds_cross_platform_ping_args_with_size_and_ttl() {
        let (w_bin, w_args) = build_ping_command_spec("windows", "223.5.5.5", 2000, Some(1400), Some(64));
        assert_eq!(w_bin, "ping");
        assert_eq!(w_args, vec!["-n", "1", "-w", "2000", "-l", "1400", "-i", "64", "223.5.5.5"]);

        let (m_bin, m_args) = build_ping_command_spec("macos", "1.1.1.1", 1500, Some(512), Some(30));
        assert_eq!(m_bin, "/sbin/ping");
        assert_eq!(m_args, vec!["-c", "1", "-W", "1500", "-s", "512", "-m", "30", "1.1.1.1"]);

        let (l_bin, l_args) = build_ping_command_spec("linux", "8.8.8.8", 2500, Some(9999), Some(0));
        assert_eq!(l_bin, "ping");
        assert_eq!(l_args, vec!["-c", "1", "-W", "3", "-s", "8972", "-t", "1", "8.8.8.8"]);
    }
}

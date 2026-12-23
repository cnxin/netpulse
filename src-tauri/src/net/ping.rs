use std::time::{Duration, Instant};

use serde::Serialize;
use tokio::net::{lookup_host, TcpStream};
use tokio::process::Command;

use super::{configure_hidden_command, validate_host};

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
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TracerouteResult {
    pub host: String,
    pub hops: Vec<TraceHop>,
    pub elapsed_ms: u64,
    pub raw_note: Option<String>,
}

/// Parses ICMP ping stdout across English/Chinese Windows, macOS, and Linux locales.
pub fn parse_ping_output(stdout: &str, ok_exit: bool) -> (Option<String>, Option<f64>, Option<u32>) {
    let mut ip: Option<String> = None;
    let mut rtt_ms: Option<f64> = None;
    let mut ttl: Option<u32> = None;

    for line in stdout.lines() {
        let trimmed = line.trim();
        // Extract IP inside `(...)` or `[...]` on header/reply lines, or `from <ip>:`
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
        // Extract RTT: `time=12.4 ms`, `time<1ms`, `时间=12ms`, `时间<1ms`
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
        // Extract TTL: `ttl=54` / `TTL=54`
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

#[tauri::command]
pub async fn native_ping(host: String, timeout_ms: Option<u64>) -> Result<PingResult, String> {
    let clean_host = validate_host(&host)?;
    if cfg!(target_os = "ios") {
        return Err("iOS 系统沙盒禁止调用系统 ping 子进程，请切换至「TCPing（任意端口）」探测 443 / 80 / 22 等端口".to_string());
    }
    let timeout = timeout_ms.unwrap_or(2500).clamp(300, 10_000);
    let started = Instant::now();

    let mut cmd = if cfg!(target_os = "windows") {
        let mut c = Command::new("ping");
        c.args(["-n", "1", "-w", &timeout.to_string(), &clean_host]);
        c
    } else if cfg!(target_os = "macos") {
        let mut c = Command::new("/sbin/ping");
        c.args(["-c", "1", "-W", &timeout.to_string(), &clean_host]);
        c
    } else if cfg!(target_os = "android") {
        let sec = timeout.div_ceil(1000).max(1);
        let mut c = Command::new("/system/bin/ping");
        c.args(["-c", "1", "-W", &sec.to_string(), &clean_host]);
        c
    } else {
        let sec = timeout.div_ceil(1000).max(1);
        let mut c = Command::new("ping");
        c.args(["-c", "1", "-W", &sec.to_string(), &clean_host]);
        c
    };
    configure_hidden_command(&mut cmd);

    let output = tokio::time::timeout(Duration::from_millis(timeout + 1500), cmd.output())
        .await
        .map_err(|_| "ICMP Ping 执行超时".to_string())?
        .map_err(|e| format!("无法调用系统 ping：{e}"))?;

    let stdout = String::from_utf8_lossy(&output.stdout).to_string();
    let stderr = String::from_utf8_lossy(&output.stderr).to_string();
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

#[tauri::command]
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

/// Parses traceroute/tracert output lines into structured hops.
pub fn parse_traceroute_output(stdout: &str) -> Vec<TraceHop> {
    let mut hops = Vec::new();
    for raw_line in stdout.lines() {
        let line = raw_line.trim();
        if line.is_empty() {
            continue;
        }
        let mut tokens = line.split_whitespace();
        let Some(first) = tokens.next() else {
            continue;
        };
        let Ok(hop_num) = first.parse::<u8>() else {
            continue;
        };
        if hop_num == 0 || hop_num > 64 {
            continue;
        }

        let rest: Vec<&str> = tokens.collect();
        let mut hop_ip: Option<String> = None;
        let mut rtts: Vec<f64> = Vec::new();

        let mut i = 0;
        while i < rest.len() {
            let tok = rest[i].trim_matches(|c| matches!(c, '(' | ')' | '[' | ']' | ','));
            if hop_ip.is_none() && tok.parse::<std::net::IpAddr>().is_ok() {
                hop_ip = Some(tok.to_string());
                i += 1;
                continue;
            }
            if tok == "<1" && i + 1 < rest.len() && rest[i + 1].eq_ignore_ascii_case("ms") {
                rtts.push(0.5);
                i += 2;
                continue;
            }
            if let Ok(v) = tok.parse::<f64>() {
                if i + 1 < rest.len() && rest[i + 1].eq_ignore_ascii_case("ms") {
                    rtts.push((v * 100.0).round() / 100.0);
                    i += 2;
                    continue;
                }
            }
            if let Some(num_part) = tok.strip_suffix("ms") {
                let clean = num_part.trim_start_matches('<');
                if let Ok(v) = clean.parse::<f64>() {
                    rtts.push(if num_part.starts_with('<') { 0.5 } else { v });
                }
            }
            i += 1;
        }

        let avg_ms = if rtts.is_empty() {
            None
        } else {
            let sum: f64 = rtts.iter().sum();
            Some(((sum / rtts.len() as f64) * 100.0).round() / 100.0)
        };
        let timed_out = hop_ip.is_none() && rtts.is_empty();
        hops.push(TraceHop {
            hop: hop_num,
            ip: hop_ip,
            rtts_ms: rtts,
            avg_ms,
            timed_out,
        });
    }
    hops
}

/// Parses a single `/system/bin/ping -c 1 -t <ttl>` reply (used for rootless Android traceroute).
/// Returns `(hop_ip, rtt_ms, reached_destination)`.
pub fn parse_ttl_ping_reply(stdout: &str, ok_exit: bool) -> (Option<String>, Option<f64>, bool) {
    let (ip, rtt, _ttl) = parse_ping_output(stdout, ok_exit);
    if ok_exit || rtt.is_some() {
        return (ip, rtt, true);
    }
    // Parse intermediate router `From 10.0.0.1 icmp_seq=1 Time to live exceeded`
    // or `From gw.isp.net (202.97.1.1) icmp_seq=1 Time to live exceeded`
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

#[allow(dead_code)]
async fn run_android_ttl_traceroute(
    clean_host: String,
    hops_limit: u8,
    per_hop_ms: u64,
) -> Result<TracerouteResult, String> {
    let started = Instant::now();
    let sec = per_hop_ms.div_ceil(1000).max(1).to_string();
    let mut hops: Vec<TraceHop> = Vec::new();
    let mut consecutive_timeouts: u8 = 0;

    // Probe in concurrent waves of 4 TTLs so a 16-hop Android trace finishes in ~3-5s!
    let mut ttl_start: u8 = 1;
    while ttl_start <= hops_limit {
        let ttl_end = (ttl_start.saturating_add(3)).min(hops_limit);
        let mut wave_handles = Vec::new();
        for ttl in ttl_start..=ttl_end {
            let host_c = clean_host.clone();
            let sec_c = sec.clone();
            wave_handles.push(tokio::spawn(async move {
                let mut hop_ip: Option<String> = None;
                let mut rtts: Vec<f64> = Vec::new();
                let mut reached = false;

                // 2 quick probes per hop
                for _ in 0..2 {
                    let t0 = Instant::now();
                    let mut cmd = Command::new("/system/bin/ping");
                    cmd.args([
                        "-c",
                        "1",
                        "-t",
                        &ttl.to_string(),
                        "-W",
                        &sec_c,
                        &host_c,
                    ]);
                    configure_hidden_command(&mut cmd);
                    let out = match tokio::time::timeout(
                        Duration::from_millis(per_hop_ms + 1200),
                        cmd.output(),
                    )
                    .await
                    {
                        Ok(Ok(o)) => o,
                        _ => continue,
                    };
                    let stdout = String::from_utf8_lossy(&out.stdout);
                    let stderr = String::from_utf8_lossy(&out.stderr);
                    let combined = format!("{stdout}\n{stderr}");
                    let (ip_opt, rtt_opt, is_dest) =
                        parse_ttl_ping_reply(&combined, out.status.success());
                    if let Some(ip) = ip_opt {
                        let measured = rtt_opt
                            .unwrap_or_else(|| (t0.elapsed().as_secs_f64() * 1000.0 * 100.0).round() / 100.0);
                        hop_ip = Some(ip);
                        rtts.push(measured);
                        if is_dest {
                            reached = true;
                        }
                    }
                }

                let avg_ms = if rtts.is_empty() {
                    None
                } else {
                    let sum: f64 = rtts.iter().sum();
                    Some(((sum / rtts.len() as f64) * 100.0).round() / 100.0)
                };
                let timed_out = hop_ip.is_none() && rtts.is_empty();
                (
                    TraceHop {
                        hop: ttl,
                        ip: hop_ip,
                        rtts_ms: rtts,
                        avg_ms,
                        timed_out,
                    },
                    reached,
                )
            }));
        }

        let mut wave_results = Vec::new();
        for h in wave_handles {
            if let Ok(item) = h.await {
                wave_results.push(item);
            }
        }
        wave_results.sort_by_key(|(hop, _)| hop.hop);

        let mut done = false;
        for (hop, reached) in wave_results {
            if hop.timed_out {
                consecutive_timeouts = consecutive_timeouts.saturating_add(1);
            } else {
                consecutive_timeouts = 0;
            }
            hops.push(hop);
            if reached {
                done = true;
                break;
            }
            if hops.len() >= 6 && consecutive_timeouts >= 5 {
                done = true;
                break;
            }
        }
        if done {
            break;
        }
        ttl_start = ttl_end.saturating_add(1);
    }

    Ok(TracerouteResult {
        host: clean_host,
        hops,
        elapsed_ms: started.elapsed().as_millis() as u64,
        raw_note: None,
    })
}

#[tauri::command]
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
    if cfg!(target_os = "android") {
        return run_android_ttl_traceroute(clean_host, hops_limit, per_hop_ms).await;
    }

    let started = Instant::now();

    let mut cmd = if cfg!(target_os = "windows") {
        let mut c = Command::new("tracert");
        c.args([
            "-d",
            "-h",
            &hops_limit.to_string(),
            "-w",
            &per_hop_ms.to_string(),
            &clean_host,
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
            &clean_host,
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
            &clean_host,
        ]);
        c
    };
    configure_hidden_command(&mut cmd);

    let output = tokio::time::timeout(Duration::from_secs(45), cmd.output())
        .await
        .map_err(|_| "路由追踪总耗时超过 45 秒上限".to_string())?
        .map_err(|e| format!("无法调用系统 traceroute/tracert：{e}"))?;

    let stdout = String::from_utf8_lossy(&output.stdout).to_string();
    let hops = parse_traceroute_output(&stdout);
    let raw_note = if hops.is_empty() {
        Some(
            String::from_utf8_lossy(&output.stderr)
                .trim()
                .to_string(),
        )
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
";
        let hops = parse_traceroute_output(sample);
        assert_eq!(hops.len(), 3);
        assert_eq!(hops[0].ip.as_deref(), Some("192.168.1.1"));
        assert_eq!(hops[0].rtts_ms.len(), 2);
        assert!(hops[1].timed_out);
        assert_eq!(hops[2].ip.as_deref(), Some("10.0.0.1"));
        assert_eq!(hops[2].rtts_ms, vec![0.5, 1.0, 2.0]);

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
}

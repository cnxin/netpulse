use std::io::{self, Write};
use std::time::{Duration, Instant};

use crossterm::event::{self, Event, KeyCode, KeyModifiers};
use crossterm::terminal;
use serde::Serialize;

use netpulse_core::clock::{
    self, detect_local_timezone_name, format_hms, format_stopwatch_ms, format_world_clock,
    parse_duration_secs, parse_target_datetime_ms, ClockEngine,
};
use netpulse_core::config_lint;
use netpulse_core::log_reader::{self, LogConvertRequest, LogExportRequest, LogFilterRequest};
use netpulse_core::net::{
    bench, capture, discovery, file_server, http_timing, icp, ip_matrix, ping, proxy_check,
    routes_ports, scanner, shark, snmp, socket_debug, sysinfo, syslog, terminal as net_term,
    tls_cert, twamp, wifi, wol_pmtud,
};
use netpulse_core::offline;
use netpulse_core::updater;

use crate::output::{OutputMode, Printer, EXIT_BAD_ARGS, EXIT_DIAG_FAIL, EXIT_NET_ERR, EXIT_OK};

pub fn parse_ports_spec(spec: &str) -> Result<Vec<u16>, String> {
    let s = spec.trim().to_ascii_lowercase();
    if s.is_empty() || s == "top" {
        return Ok(vec![
            21, 22, 23, 25, 53, 80, 110, 123, 135, 139, 143, 161, 389, 443, 445, 514, 587, 636,
            853, 1433, 1521, 1883, 2375, 3306, 3389, 5432, 5900, 6379, 6443, 7890, 8000, 8080,
            8443, 8888, 9000, 9090, 9200, 27017,
        ]);
    }
    if s == "web" {
        return Ok(vec![80, 443, 8000, 8080, 8443, 8888, 9000]);
    }
    if s == "db" {
        return Ok(vec![1433, 1521, 3306, 5432, 6379, 9200, 27017]);
    }
    let mut out = Vec::new();
    for part in s.split(',') {
        let p = part.trim();
        if p.is_empty() {
            continue;
        }
        if let Some((a, b)) = p.split_once('-') {
            let start: u16 = a
                .trim()
                .parse()
                .map_err(|_| format!("无效端口范围起点：{a}"))?;
            let end: u16 = b
                .trim()
                .parse()
                .map_err(|_| format!("无效端口范围终点：{b}"))?;
            if start == 0 || end < start {
                return Err(format!("无效端口范围：{p}"));
            }
            for port in start..=end {
                out.push(port);
                if out.len() > 2048 {
                    return Err("单次扫描端口数超过 2048 上限".to_string());
                }
            }
        } else {
            let port: u16 = p.parse().map_err(|_| format!("无效端口号：{p}"))?;
            if port == 0 {
                return Err("端口号必须在 1–65535 之间".to_string());
            }
            out.push(port);
        }
    }
    out.sort_unstable();
    out.dedup();
    if out.is_empty() {
        return Err("未解析出有效端口".to_string());
    }
    Ok(out)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PingSummary {
    host: String,
    sent: u32,
    received: u32,
    loss_pct: f64,
    min_ms: Option<f64>,
    avg_ms: Option<f64>,
    max_ms: Option<f64>,
    samples: Vec<ping::PingResult>,
}

pub async fn cmd_ping(
    p: Printer,
    host: String,
    count: u32,
    interval_ms: u64,
    timeout_ms: u64,
    payload_bytes: Option<u16>,
    ttl: Option<u8>,
) -> i32 {
    let mut extras = Vec::new();
    if let Some(sz) = payload_bytes {
        extras.push(format!("size={}B", sz.min(8972)));
    }
    if let Some(t) = ttl {
        extras.push(format!("ttl={}", t.max(1)));
    }
    let extra_str = if extras.is_empty() {
        String::new()
    } else {
        format!(", {}", extras.join(", "))
    };
    p.header(&format!(
        "ICMP Ping -> {} (count={}, timeout={}ms{})",
        host,
        if count == 0 {
            "∞".to_string()
        } else {
            count.to_string()
        },
        timeout_ms,
        extra_str
    ));
    let mut samples = Vec::new();
    let mut rtts = Vec::new();
    let mut seq = 0u32;

    loop {
        if count > 0 && seq >= count {
            break;
        }
        seq += 1;
        let t0 = Instant::now();
        match ping::native_ping_with_options(host.clone(), Some(timeout_ms), payload_bytes, ttl).await {
            Ok(res) => {
                if let Some(ms) = res.rtt_ms {
                    rtts.push(ms);
                }
                if p.mode == OutputMode::Jsonl {
                    p.print_json(&res);
                } else if !p.is_machine() {
                    let badge = if res.ok {
                        p.green("OK  ")
                    } else {
                        p.red("FAIL")
                    };
                    let rtt = res
                        .rtt_ms
                        .map(|v| format!("{v:.2} ms"))
                        .unwrap_or_else(|| "-".to_string());
                    let ttl = res
                        .ttl
                        .map(|v| format!("ttl={v}"))
                        .unwrap_or_else(|| "ttl=-".to_string());
                    let ip = res.ip.as_deref().unwrap_or("-");
                    println!("  #{seq:<3} [{badge}] ip={ip:<15} {ttl:<8} rtt={rtt:<10} {}", p.dim(&res.message));
                }
                samples.push(res);
            }
            Err(e) => {
                eprintln!("错误：{e}");
                return EXIT_BAD_ARGS;
            }
        }
        if count == 0 || seq < count {
            let rem = Duration::from_millis(interval_ms).saturating_sub(t0.elapsed());
            tokio::select! {
                _ = tokio::signal::ctrl_c() => break,
                _ = tokio::time::sleep(rem) => {}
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
    let min_ms = rtts.iter().copied().reduce(f64::min);
    let max_ms = rtts.iter().copied().reduce(f64::max);
    let avg_ms = if rtts.is_empty() {
        None
    } else {
        Some(((rtts.iter().sum::<f64>() / rtts.len() as f64) * 100.0).round() / 100.0)
    };

    let summary = PingSummary {
        host,
        sent,
        received,
        loss_pct,
        min_ms,
        avg_ms,
        max_ms,
        samples,
    };

    if p.mode == OutputMode::Json {
        p.print_json(&summary);
    } else if !p.is_machine() && !p.quiet {
        println!(
            "\n  统计：已发 {sent} / 收到 {received} / 丢包 {loss_pct:.1}% | min={} avg={} max={}",
            min_ms.map(|v| format!("{v:.2}ms")).unwrap_or_else(|| "-".into()),
            avg_ms.map(|v| format!("{v:.2}ms")).unwrap_or_else(|| "-".into()),
            max_ms.map(|v| format!("{v:.2}ms")).unwrap_or_else(|| "-".into()),
        );
    }

    if received == 0 {
        EXIT_DIAG_FAIL
    } else {
        EXIT_OK
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct TcpingSummary {
    host: String,
    port: u16,
    sent: u32,
    open: u32,
    loss_pct: f64,
    min_ms: Option<f64>,
    avg_ms: Option<f64>,
    max_ms: Option<f64>,
    samples: Vec<ping::TcpingResult>,
}

pub async fn cmd_tcping(
    p: Printer,
    host: String,
    port: u16,
    count: u32,
    interval_ms: u64,
    timeout_ms: u64,
) -> i32 {
    p.header(&format!("TCPing -> {host}:{port} (timeout={timeout_ms}ms)"));
    let mut samples = Vec::new();
    let mut rtts = Vec::new();
    let mut seq = 0u32;

    loop {
        if count > 0 && seq >= count {
            break;
        }
        seq += 1;
        let t0 = Instant::now();
        match ping::native_tcping(host.clone(), port, Some(timeout_ms)).await {
            Ok(res) => {
                if res.ok {
                    if let Some(ms) = res.rtt_ms {
                        rtts.push(ms);
                    }
                }
                if p.mode == OutputMode::Jsonl {
                    p.print_json(&res);
                } else if !p.is_machine() {
                    let badge = match res.status.as_str() {
                        "open" => p.green("OPEN   "),
                        "refused" => p.yellow("REFUSED"),
                        _ => p.red("TIMEOUT"),
                    };
                    let rtt = res
                        .rtt_ms
                        .map(|v| format!("{v:.2} ms"))
                        .unwrap_or_else(|| "-".to_string());
                    let ip = res.ip.as_deref().unwrap_or("-");
                    println!("  #{seq:<3} [{badge}] {ip}:{port:<5} rtt={rtt:<10} {}", p.dim(&res.message));
                }
                samples.push(res);
            }
            Err(e) => {
                eprintln!("错误：{e}");
                return EXIT_BAD_ARGS;
            }
        }
        if count == 0 || seq < count {
            let rem = Duration::from_millis(interval_ms).saturating_sub(t0.elapsed());
            tokio::select! {
                _ = tokio::signal::ctrl_c() => break,
                _ = tokio::time::sleep(rem) => {}
            }
        }
    }

    let sent = samples.len() as u32;
    let open = samples.iter().filter(|s| s.ok).count() as u32;
    let loss_pct = if sent == 0 {
        0.0
    } else {
        (((sent - open) as f64 / sent as f64) * 1000.0).round() / 10.0
    };
    let min_ms = rtts.iter().copied().reduce(f64::min);
    let max_ms = rtts.iter().copied().reduce(f64::max);
    let avg_ms = if rtts.is_empty() {
        None
    } else {
        Some(((rtts.iter().sum::<f64>() / rtts.len() as f64) * 100.0).round() / 100.0)
    };

    let summary = TcpingSummary {
        host,
        port,
        sent,
        open,
        loss_pct,
        min_ms,
        avg_ms,
        max_ms,
        samples,
    };
    if p.mode == OutputMode::Json {
        p.print_json(&summary);
    } else if !p.is_machine() && !p.quiet {
        println!(
            "\n  统计：已测 {sent} / 开放 {open} / 失败率 {loss_pct:.1}% | min={} avg={} max={}",
            min_ms.map(|v| format!("{v:.2}ms")).unwrap_or_else(|| "-".into()),
            avg_ms.map(|v| format!("{v:.2}ms")).unwrap_or_else(|| "-".into()),
            max_ms.map(|v| format!("{v:.2}ms")).unwrap_or_else(|| "-".into()),
        );
    }
    if open == 0 {
        EXIT_DIAG_FAIL
    } else {
        EXIT_OK
    }
}

pub async fn cmd_trace(p: Printer, host: String, max_hops: u8, timeout_ms: u64) -> i32 {
    p.header(&format!("Traceroute -> {host} (max_hops={max_hops}, timeout={timeout_ms}ms)"));
    let printer = p;
    let res = ping::native_traceroute_stream(host, Some(max_hops), Some(timeout_ms), move |ev| {
        match ev {
            ping::TraceStreamEvent::Hop(h) => {
                if printer.mode == OutputMode::Jsonl {
                    printer.print_json(&h);
                } else if !printer.is_machine() {
                    let ip = h.ip.as_deref().unwrap_or("* * *");
                    let avg = h
                        .avg_ms
                        .map(|v| format!("{v:.2} ms"))
                        .unwrap_or_else(|| "超时".to_string());
                    let rtts = if h.rtts_ms.is_empty() {
                        "*".to_string()
                    } else {
                        h.rtts_ms
                            .iter()
                            .map(|v| format!("{v:.1}ms"))
                            .collect::<Vec<_>>()
                            .join(" / ")
                    };
                    let tag = if h.reached {
                        printer.green(" [目标]")
                    } else if h.timed_out {
                        printer.yellow(" [超时]")
                    } else {
                        String::new()
                    };
                    println!("  {:>2}  {:<18}  avg={:<10}  ({}){tag}", h.hop, ip, avg, printer.dim(&rtts));
                }
            }
            ping::TraceStreamEvent::Started {
                target_ip: Some(ip),
                ..
            } if !printer.is_machine() && !printer.quiet => {
                println!("  目标解析 IP：{ip}");
            }
            _ => {}
        }
    })
    .await;

    match res {
        Ok(tr) => {
            if p.mode == OutputMode::Json {
                p.print_json(&tr);
            } else if p.mode == OutputMode::Csv {
                let rows: Vec<Vec<String>> = tr
                    .hops
                    .iter()
                    .map(|h| {
                        vec![
                            h.hop.to_string(),
                            h.ip.clone().unwrap_or_else(|| "*".to_string()),
                            h.avg_ms.map(|v| format!("{v:.2}")).unwrap_or_default(),
                            h.reached.to_string(),
                        ]
                    })
                    .collect();
                p.print_table(&["hop", "ip", "avg_ms", "reached"], &rows);
            } else if !p.quiet {
                println!("  完成：共 {} 跳，总耗时 {} ms", tr.hops.len(), tr.elapsed_ms);
            }
            if tr.hops.iter().any(|h| h.reached) {
                EXIT_OK
            } else {
                EXIT_DIAG_FAIL
            }
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub fn syslog_sev_label(sev: u8) -> &'static str {
    match sev {
        0 => "EMERG",
        1 => "ALERT",
        2 => "CRIT",
        3 => "ERR",
        4 => "WARN",
        5 => "NOTICE",
        6 => "INFO",
        _ => "DEBUG",
    }
}

pub async fn cmd_pmtud(p: Printer, host: String, max_mtu: u16, timeout_ms: u64) -> i32 {
    p.header(&format!("Path MTU 探测 -> {host} (max_mtu={max_mtu})"));
    match wol_pmtud::native_pmtud(host, Some(max_mtu), Some(timeout_ms)).await {
        Ok(res) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&res);
            } else {
                p.print_kv(&[
                    ("目标主机", res.host.clone()),
                    ("最佳路径 MTU", p.green(&format!("{} bytes", res.discovered_mtu))),
                    ("推荐 TCP MSS", format!("{} bytes", res.recommended_mss)),
                    (
                        "标准 MTU 1500",
                        if res.discovered_mtu >= 1500 {
                            p.green("通过")
                        } else {
                            p.yellow("需调小 MTU/MSS")
                        },
                    ),
                    ("总耗时", format!("{} ms", res.elapsed_ms)),
                ]);
                let rows: Vec<Vec<String>> = res
                    .steps
                    .iter()
                    .map(|s| {
                        vec![
                            s.mtu_bytes.to_string(),
                            s.payload_bytes.to_string(),
                            if s.ok { p.green("通过") } else { p.red("分片/失败") },
                            s.rtt_ms.map(|v| format!("{v:.2} ms")).unwrap_or_else(|| "-".into()),
                        ]
                    })
                    .collect();
                p.print_table(&["MTU", "Payload", "结果", "RTT"], &rows);
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_lan(p: Printer, cidr: Option<String>, timeout_ms: u64, concurrency: usize) -> i32 {
    let target_cidr = match cidr {
        Some(c) if !c.trim().is_empty() => c,
        _ => match sysinfo::native_system_info().await {
            Ok(info) => info
                .primary_cidr
                .unwrap_or_else(|| "192.168.1.0/24".to_string()),
            Err(_) => "192.168.1.0/24".to_string(),
        },
    };
    p.header(&format!("局域网设备扫描 -> {target_cidr} (concurrency={concurrency})"));
    match scanner::native_lan_scan(target_cidr, Some(timeout_ms), Some(concurrency)).await {
        Ok(res) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&res);
            } else {
                let rows: Vec<Vec<String>> = res
                    .hosts
                    .iter()
                    .map(|h| {
                        let vendor = h
                            .mac
                            .as_deref()
                            .and_then(offline::lookup_oui_vendor)
                            .unwrap_or_else(|| "-".to_string());
                        let ports = if h.open_ports.is_empty() {
                            "-".to_string()
                        } else {
                            h.open_ports
                                .iter()
                                .map(u16::to_string)
                                .collect::<Vec<_>>()
                                .join(",")
                        };
                        vec![
                            h.ip.clone(),
                            h.mac.clone().unwrap_or_else(|| "-".to_string()),
                            vendor,
                            h.rtt_ms.map(|v| format!("{v:.1}ms")).unwrap_or_else(|| "-".into()),
                            ports,
                            h.source.clone(),
                        ]
                    })
                    .collect();
                p.print_table(&["IP 地址", "MAC 地址", "厂商 (OUI)", "RTT", "开放端口", "发现来源"], &rows);
                if p.mode == OutputMode::Human && !p.quiet {
                    println!(
                        "\n  共扫描 {} 个地址，发现 {} 台在线设备，耗时 {} ms",
                        res.scanned_count,
                        res.hosts.len(),
                        res.elapsed_ms
                    );
                }
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_scan(
    p: Printer,
    host: String,
    ports_spec: String,
    timeout_ms: u64,
    concurrency: usize,
) -> i32 {
    let ports = match parse_ports_spec(&ports_spec) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("错误：{e}");
            return EXIT_BAD_ARGS;
        }
    };
    p.header(&format!("TCP 端口扫描 -> {host} ({} 个端口)", ports.len()));
    match scanner::native_port_scan(host, ports, Some(timeout_ms), Some(concurrency)).await {
        Ok(res) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&res);
            } else {
                let rows: Vec<Vec<String>> = res
                    .open_ports
                    .iter()
                    .map(|o| {
                        vec![
                            o.port.to_string(),
                            o.service.clone(),
                            format!("{:.2} ms", o.rtt_ms),
                            o.banner.clone().unwrap_or_else(|| "-".to_string()),
                        ]
                    })
                    .collect();
                p.print_table(&["端口", "服务", "RTT", "Banner"], &rows);
                if p.mode == OutputMode::Human && !p.quiet {
                    println!(
                        "\n  目标 {} ({})：扫描 {} 端口，开放 {} 个，耗时 {} ms",
                        res.host,
                        res.resolved_ip,
                        res.scanned_count,
                        res.open_ports.len(),
                        res.elapsed_ms
                    );
                }
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_matrix(
    p: Printer,
    spec: String,
    ports_spec: String,
    timeout_ms: u64,
    concurrency: usize,
) -> i32 {
    let raw_spec = if let Some(path) = spec.strip_prefix('@') {
        match std::fs::read_to_string(path) {
            Ok(s) => s,
            Err(e) => {
                eprintln!("读取文件 {path} 失败：{e}");
                return EXIT_BAD_ARGS;
            }
        }
    } else {
        spec
    };
    let ports = match parse_ports_spec(&ports_spec) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("错误：{e}");
            return EXIT_BAD_ARGS;
        }
    };
    p.header("IP 资产矩阵扫描");
    let res = ip_matrix::native_ip_matrix_scan(
        raw_spec,
        ports,
        Some(timeout_ms),
        Some(concurrency),
        move |ev| {
            if p.mode == OutputMode::Human && !p.quiet {
                if let ip_matrix::IpMatrixEvent::Progress {
                    completed,
                    total,
                    online_count,
                } = ev
                {
                    eprint!("\r  扫描进度：{completed}/{total}（在线 {online_count}）   ");
                    let _ = io::stderr().flush();
                }
            }
        },
    )
    .await;
    if p.mode == OutputMode::Human && !p.quiet {
        eprintln!();
    }
    match res {
        Ok(r) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&r);
            } else {
                let rows: Vec<Vec<String>> = r
                    .entries
                    .iter()
                    .filter(|e| e.online || p.mode == OutputMode::Csv)
                    .map(|e| {
                        vec![
                            e.ip.clone(),
                            if e.online { p.green("在线") } else { p.dim("离线") },
                            e.label.clone(),
                            e.group.clone(),
                            e.rtt_ms.map(|v| format!("{v:.1}ms")).unwrap_or_else(|| "-".into()),
                            e.mac.clone().unwrap_or_else(|| "-".into()),
                            e.open_ports
                                .iter()
                                .map(u16::to_string)
                                .collect::<Vec<_>>()
                                .join(","),
                        ]
                    })
                    .collect();
                p.print_table(&["IP", "状态", "名称", "分组", "RTT", "MAC", "开放端口"], &rows);
                if p.mode == OutputMode::Human && !p.quiet {
                    println!(
                        "\n  总计 {} 台，在线 {} 台，耗时 {} ms",
                        r.total, r.online_count, r.elapsed_ms
                    );
                }
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_discover(p: Printer, duration_ms: u64, custom_service: Option<String>) -> i32 {
    p.header(&format!("mDNS / SSDP 局域网服务发现 ({duration_ms}ms)"));
    match discovery::native_discover_services(Some(duration_ms), custom_service).await {
        Ok(res) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&res);
            } else {
                let rows: Vec<Vec<String>> = res
                    .services
                    .iter()
                    .map(|s| {
                        vec![
                            s.protocol.clone(),
                            s.name.clone(),
                            s.ip.clone(),
                            s.port.map(|v| v.to_string()).unwrap_or_else(|| "-".into()),
                            s.service_type.clone(),
                        ]
                    })
                    .collect();
                p.print_table(&["协议", "设备/服务名", "IP", "端口", "类型"], &rows);
                if p.mode == OutputMode::Human && !p.quiet {
                    println!("\n  发现 {} 项服务，耗时 {} ms", res.services.len(), res.elapsed_ms);
                }
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_wol(p: Printer, mac: String, broadcast_ip: Option<String>, port: u16) -> i32 {
    match wol_pmtud::native_wol(mac, broadcast_ip, Some(port)).await {
        Ok(res) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&res);
            } else {
                p.header("WOL 魔术包发送成功");
                p.print_kv(&[
                    ("目标 MAC", res.mac_normalized),
                    ("广播目标", res.target_addr),
                    ("发送字节", format!("{} bytes", res.bytes_sent)),
                    ("说明", res.message),
                ]);
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_tls(
    p: Printer,
    host: String,
    port: u16,
    sni: Option<String>,
    origin_ip: Option<String>,
    timeout_ms: u64,
    warn_days: Option<i64>,
) -> i32 {
    p.header(&format!("TLS 证书链检测 -> {host}:{port}"));
    match tls_cert::native_tls_inspect(host, Some(port), sni, origin_ip, Some(timeout_ms)).await {
        Ok(res) => {
            let leaf = res.chain.first();
            let days = leaf.map(|c| c.days_remaining).unwrap_or(-1);
            let failing = !res.chain_trusted || warn_days.is_some_and(|w| days < w);

            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&res);
            } else {
                let status = if res.chain_trusted {
                    p.green("可信")
                } else {
                    p.red(&format!(
                        "校验失败 ({})",
                        res.verify_error.as_deref().unwrap_or("untrusted")
                    ))
                };
                p.print_kv(&[
                    ("目标地址", format!("{} ({}:{})", res.host, res.resolved_ip, res.port)),
                    ("SNI", res.sni.clone()),
                    ("协议与套件", format!("{} / {}", res.protocol_version, res.cipher_suite)),
                    ("耗时", format!("TCP {:.2} ms / TLS {:.2} ms", res.tcp_ms, res.tls_ms)),
                    ("证书链状态", status),
                ]);
                if let Some(leaf) = leaf {
                    let days_str = if leaf.days_remaining < 0 {
                        p.red(&format!("已过期 {} 天", -leaf.days_remaining))
                    } else if leaf.days_remaining <= 15 {
                        p.yellow(&format!("剩余 {} 天", leaf.days_remaining))
                    } else {
                        p.green(&format!("剩余 {} 天", leaf.days_remaining))
                    };
                    p.print_kv(&[
                        ("主体 CN", leaf.subject.clone()),
                        ("颁发者", leaf.issuer.clone()),
                        ("有效期", format!("{} → {} ({})", leaf.not_before, leaf.not_after, days_str)),
                        ("SAN 列表", leaf.sans.join(", ")),
                        ("SHA-256 指纹", leaf.sha256_fingerprint.clone()),
                    ]);
                }
            }
            if failing { EXIT_DIAG_FAIL } else { EXIT_OK }
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_http(
    p: Printer,
    url: String,
    method: String,
    follow_redirects: bool,
    resolve_ip: Option<String>,
    timeout_ms: u64,
) -> i32 {
    p.header(&format!("HTTP 细分耗时诊断 -> {method} {url}"));
    match http_timing::native_http_timing(
        url,
        Some(method),
        Some(follow_redirects),
        resolve_ip,
        Some(timeout_ms),
    )
    .await
    {
        Ok(res) => {
            let last_hop = res.hops.last();
            let status_code = last_hop.map(|h| h.status).unwrap_or(0);
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&res);
            } else {
                let status_str = if status_code > 0 && status_code < 400 {
                    p.green(&format!("HTTP {status_code}"))
                } else {
                    p.red(&format!("HTTP {status_code}"))
                };
                if let Some(h) = last_hop {
                    p.print_kv(&[
                        ("最终 URL", res.final_url.clone()),
                        ("状态码", format!("{status_str} ({})", h.status_text)),
                        ("协议 / IP", format!("{} · {}", h.protocol, h.resolved_ip)),
                        ("响应大小", format!("{} bytes", h.body_bytes)),
                        ("重定向跳数", format!("{} 跳", res.hops.len())),
                        ("DNS 耗时", format!("{:.2} ms", h.dns_ms)),
                        ("TCP 建连", format!("{:.2} ms", h.tcp_ms)),
                        ("TLS 握手", format!("{:.2} ms", h.tls_ms)),
                        ("首字节 TTFB", format!("{:.2} ms", h.ttfb_ms)),
                        ("内容下载", format!("{:.2} ms", h.download_ms)),
                        ("全链路总耗时", p.bold(&format!("{:.2} ms", res.total_ms))),
                    ]);
                }
            }
            if status_code == 0 || status_code >= 400 {
                EXIT_DIAG_FAIL
            } else {
                EXIT_OK
            }
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

fn parse_proxy_spec(raw: &str) -> Result<(String, Option<String>, Option<u16>), String> {
    let s = raw.trim();
    if s.eq_ignore_ascii_case("system") || s.is_empty() {
        return Ok(("system".to_string(), None, None));
    }
    let (scheme, rest) = s
        .split_once("://")
        .ok_or_else(|| format!("代理地址需带协议前缀（如 socks5://127.0.0.1:7890 或 http://127.0.0.1:7890）：{s}"))?;
    let host_port = rest.split('/').next().unwrap_or(rest);
    let (host, port) = host_port
        .rsplit_once(':')
        .ok_or_else(|| format!("代理地址缺少端口：{s}"))?;
    let port_num: u16 = port.parse().map_err(|_| format!("无效代理端口：{port}"))?;
    Ok((
        scheme.to_ascii_lowercase(),
        Some(host.trim_matches(['[', ']']).to_string()),
        Some(port_num),
    ))
}

pub async fn cmd_proxy(p: Printer, proxy_url: String, targets: Vec<String>, timeout_ms: u64) -> i32 {
    let (scheme, host, port) = match parse_proxy_spec(&proxy_url) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("错误：{e}");
            return EXIT_BAD_ARGS;
        }
    };
    let target_list = if targets.is_empty() {
        vec![
            "https://www.google.com/generate_204".to_string(),
            "https://api.github.com".to_string(),
        ]
    } else {
        targets
    };
    p.header(&format!("代理连通测试 -> {proxy_url}"));

    let mut results = Vec::new();
    for (idx, target_url) in target_list.into_iter().enumerate() {
        let req = proxy_check::ProxyTestRequest {
            scheme: scheme.clone(),
            host: host.clone(),
            port,
            username: None,
            password: None,
            target_url,
            timeout_ms: Some(timeout_ms),
            fetch_exit_ip: idx == 0,
        };
        match proxy_check::native_proxy_test(req).await {
            Ok(r) => results.push(r),
            Err(e) => {
                eprintln!("错误：{e}");
                return EXIT_NET_ERR;
            }
        }
    }

    if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
        p.print_json(&results);
    } else {
        if let Some(first) = results.first() {
            p.print_kv(&[
                ("代理节点", first.proxy_label.clone()),
                (
                    "代理 TCP 握手",
                    first
                        .proxy_tcp_ms
                        .map(|v| format!("{v:.2} ms"))
                        .unwrap_or_else(|| "-".into()),
                ),
                ("出口公网 IP", first.exit_ip.clone().unwrap_or_else(|| "-".into())),
            ]);
        }
        let rows: Vec<Vec<String>> = results
            .iter()
            .map(|pr| {
                vec![
                    pr.target_url.clone(),
                    if pr.ok { p.green("OK") } else { p.red("FAIL") },
                    pr.http_status.map(|c| c.to_string()).unwrap_or_else(|| "-".into()),
                    format!("{} ms", pr.total_ms),
                    pr.message.clone(),
                ]
            })
            .collect();
        p.print_table(&["测试站点", "状态", "HTTP", "耗时", "说明"], &rows);
    }
    if results.iter().any(|x| x.ok) {
        EXIT_OK
    } else {
        EXIT_DIAG_FAIL
    }
}

#[allow(clippy::too_many_arguments)]
pub async fn cmd_sock(
    p: Printer,
    protocol: String,
    host: String,
    port: u16,
    payload: String,
    is_hex: bool,
    newline: String,
    timeout_ms: u64,
) -> i32 {
    let req = socket_debug::SocketExchangeRequest {
        protocol,
        host,
        port,
        payload,
        payload_is_hex: is_hex,
        line_ending: Some(newline),
        timeout_ms: Some(timeout_ms),
        sni: None,
    };
    match socket_debug::native_socket_exchange(req).await {
        Ok(res) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&res);
            } else {
                p.header(&format!(
                    "Socket 响应 ({}, 收到 {} bytes, 建连 {:.2} ms, RTT {:.2} ms)",
                    res.remote_addr, res.bytes_received, res.connect_ms, res.rtt_ms
                ));
                if !res.text.is_empty() {
                    println!("{}", res.text);
                }
                if !res.hex.is_empty() && p.mode == OutputMode::Human {
                    println!("\nHEX: {}", p.dim(&res.hex));
                }
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_sysinfo(p: Printer, show_routes: bool, show_ports: bool, show_arp: bool) -> i32 {
    let info = match sysinfo::native_system_info().await {
        Ok(v) => v,
        Err(e) => {
            eprintln!("错误：{e}");
            return EXIT_NET_ERR;
        }
    };
    let rp = if show_routes || show_ports {
        routes_ports::native_routes_and_ports().await.ok()
    } else {
        None
    };

    if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
        #[derive(Serialize)]
        #[serde(rename_all = "camelCase")]
        struct Combined<'a> {
            system: &'a sysinfo::SystemNetInfo,
            routes_and_ports: Option<&'a routes_ports::RoutesAndPortsResult>,
        }
        p.print_json(&Combined {
            system: &info,
            routes_and_ports: rp.as_ref(),
        });
        return EXIT_OK;
    }

    p.header(&format!("本机网络信息 ({}/{})", info.os, info.arch));
    p.print_kv(&[
        ("主机名", info.hostname.clone()),
        ("主网卡 IPv4", info.primary_ipv4.clone().unwrap_or_else(|| "-".into())),
        ("主网段 CIDR", info.primary_cidr.clone().unwrap_or_else(|| "-".into())),
        ("默认网关", info.default_gateway.clone().unwrap_or_else(|| "-".into())),
        (
            "系统代理",
            if info.proxy.http_enabled || info.proxy.https_enabled {
                info.proxy
                    .http_proxy
                    .clone()
                    .or(info.proxy.https_proxy.clone())
                    .unwrap_or_else(|| "已开启".into())
            } else {
                "直连".into()
            },
        ),
    ]);

    println!();
    let nic_rows: Vec<Vec<String>> = info
        .interfaces
        .iter()
        .filter(|n| !n.is_loopback)
        .map(|n| {
            vec![
                n.name.clone(),
                n.ipv4.clone().unwrap_or_else(|| "-".into()),
                n.ipv4_cidr.clone().unwrap_or_else(|| "-".into()),
                n.mac.clone().unwrap_or_else(|| "-".into()),
                n.ipv6.clone().unwrap_or_else(|| "-".into()),
            ]
        })
        .collect();
    p.print_table(&["网卡", "IPv4", "网段 CIDR", "MAC", "IPv6"], &nic_rows);

    if show_arp && !info.arp_entries.is_empty() {
        println!();
        p.header(&format!("ARP 邻居表 ({} 条)", info.arp_entries.len()));
        let rows: Vec<Vec<String>> = info
            .arp_entries
            .iter()
            .map(|a| {
                vec![
                    a.ip.clone(),
                    a.mac.clone(),
                    offline::lookup_oui_vendor(&a.mac).unwrap_or_else(|| "-".into()),
                ]
            })
            .collect();
        p.print_table(&["IP", "MAC", "厂商"], &rows);
    }

    if let Some(ref r) = rp {
        if show_routes {
            println!();
            p.header(&format!("系统路由表 ({} 条)", r.routes.len()));
            let rows: Vec<Vec<String>> = r
                .routes
                .iter()
                .take(40)
                .map(|rt| {
                    vec![
                        rt.destination.clone(),
                        rt.gateway.clone(),
                        rt.interface.clone(),
                        rt.flags_or_metric.clone(),
                    ]
                })
                .collect();
            p.print_table(&["目标网段", "下一跳/网关", "出口网卡", "标志/跃点"], &rows);
        }
        if show_ports {
            println!();
            p.header(&format!("本机监听端口 ({} 条)", r.listening_ports.len()));
            let rows: Vec<Vec<String>> = r
                .listening_ports
                .iter()
                .take(50)
                .map(|lp| {
                    vec![
                        lp.proto.clone(),
                        lp.local_addr.clone(),
                        lp.port.to_string(),
                        lp.pid.map(|v| v.to_string()).unwrap_or_else(|| "-".into()),
                        lp.process_name.clone(),
                    ]
                })
                .collect();
            p.print_table(&["协议", "监听地址", "端口", "PID", "进程"], &rows);
        }
    }
    EXIT_OK
}

pub async fn cmd_twamp_probe(
    p: Printer,
    host: String,
    port: u16,
    count: u16,
    interval_ms: u64,
    timeout_ms: u64,
) -> i32 {
    p.header(&format!("TWAMP-Light RFC 5357 探测 -> {host}:{port} (count={count})"));
    let printer = p;
    let res = twamp::native_twamp_probe_stream(
        host,
        port,
        Some(count),
        Some(interval_ms),
        Some(timeout_ms),
        move |ev| {
            if let twamp::TwampStreamEvent::Sample(s) = ev {
                if printer.mode == OutputMode::Jsonl {
                    printer.print_json(&s);
                } else if !printer.is_machine() {
                    let badge = if s.ok {
                        printer.green("OK  ")
                    } else {
                        printer.red("LOST")
                    };
                    println!(
                        "  #{:<3} [{}] net_rtt={} proc={} jitter={} {}",
                        s.seq,
                        badge,
                        s.net_rtt_ms.map(|v| format!("{v:.2}ms")).unwrap_or_else(|| "-".into()),
                        s.reflector_proc_ms.map(|v| format!("{v:.2}ms")).unwrap_or_else(|| "-".into()),
                        s.jitter_ms.map(|v| format!("{v:.2}ms")).unwrap_or_else(|| "-".into()),
                        printer.dim(&s.note)
                    );
                }
            }
        },
    )
    .await;

    match res {
        Ok(sum) => {
            if p.mode == OutputMode::Json {
                p.print_json(&sum);
            } else if !p.is_machine() && !p.quiet {
                println!(
                    "\n  汇总：发送 {} / 收到 {} / 丢包 {:.1}% | avg_net_rtt={} jitter={}",
                    sum.sent,
                    sum.received,
                    sum.loss_pct,
                    sum.avg_rtt_ms.map(|v| format!("{v:.2}ms")).unwrap_or_else(|| "-".into()),
                    sum.jitter_ms.map(|v| format!("{v:.2}ms")).unwrap_or_else(|| "-".into()),
                );
            }
            if sum.received == 0 { EXIT_DIAG_FAIL } else { EXIT_OK }
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_twamp_reflector(p: Printer, port: u16) -> i32 {
    match twamp::native_twamp_reflector_start(Some(port)).await {
        Ok(st) => {
            p.header(&format!("TWAMP-Light 反射端已启动：UDP 0.0.0.0:{}（按 Ctrl+C 停止）", st.port));
            let _ = tokio::signal::ctrl_c().await;
            let final_st = twamp::native_twamp_reflector_stop().ok();
            if let Some(fs) = final_st {
                println!("\n  反射端已停止，累计反射 {} 个探测报文。", fs.reflected_count);
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_syslog(
    p: Printer,
    port: u16,
    enable_udp: bool,
    enable_tcp: bool,
    loopback_only: bool,
    filter: Option<String>,
    max_sev: u8,
) -> i32 {
    match syslog::native_syslog_start(Some(port), Some(enable_udp), Some(enable_tcp), Some(loopback_only)).await {
        Ok(st) => {
            p.header(&format!(
                "Syslog 日志接收器已启动：{} 端口 {}（UDP={} TCP={}，按 Ctrl+C 停止）",
                if st.loopback_only { "127.0.0.1" } else { "0.0.0.0" },
                st.port,
                st.udp_enabled,
                st.tcp_enabled
            ));
            let mut cursor = 0u64;
            let kw = filter.map(|s| s.to_ascii_lowercase());
            loop {
                tokio::select! {
                    _ = tokio::signal::ctrl_c() => break,
                    _ = tokio::time::sleep(Duration::from_millis(250)) => {
                        if let Ok(polled) = syslog::native_syslog_poll(Some(cursor)) {
                            for entry in polled.entries {
                                cursor = cursor.max(entry.id);
                                if entry.severity > max_sev {
                                    continue;
                                }
                                if let Some(ref f) = kw {
                                    if !entry.raw.to_ascii_lowercase().contains(f)
                                        && !entry.source_ip.to_ascii_lowercase().contains(f)
                                    {
                                        continue;
                                    }
                                }
                                if p.mode == OutputMode::Jsonl || p.mode == OutputMode::Json {
                                    p.print_json(&entry);
                                } else {
                                    let sev_lbl = syslog_sev_label(entry.severity);
                                    let sev = match entry.severity {
                                        0..=3 => p.red(&format!("{sev_lbl:<6}")),
                                        4 => p.yellow(&format!("{sev_lbl:<6}")),
                                        _ => p.cyan(&format!("{sev_lbl:<6}")),
                                    };
                                    let ts_txt = entry.timestamp_text.as_deref().unwrap_or("-");
                                    let app_txt = entry.app_name.as_deref().unwrap_or("-");
                                    println!(
                                        "[{}] {} {} {} {}",
                                        ts_txt,
                                        sev,
                                        entry.source_ip,
                                        p.dim(app_txt),
                                        entry.message
                                    );
                                }
                            }
                        }
                    }
                }
            }
            let _ = syslog::native_syslog_stop();
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

#[allow(clippy::too_many_arguments)]
pub async fn cmd_serve(
    p: Printer,
    root_dir: Option<String>,
    http_port: u16,
    tftp_port: u16,
    enable_http: bool,
    enable_tftp: bool,
    allow_upload: bool,
    auto_stop_mins: u64,
) -> i32 {
    let dir = root_dir.unwrap_or_else(file_server::native_fileserver_default_dir);
    match file_server::native_fileserver_start(
        dir,
        enable_http,
        http_port,
        enable_tftp,
        tftp_port,
        allow_upload,
        Some(auto_stop_mins),
    )
    .await
    {
        Ok(st) => {
            let local_ip = sysinfo::native_system_info()
                .await
                .ok()
                .and_then(|s| s.primary_ipv4)
                .unwrap_or_else(|| "127.0.0.1".to_string());
            p.header("临时 TFTP / HTTP 文件服务已启动（按 Ctrl+C 停止）");
            p.print_kv(&[
                ("根目录（沙盒）", st.root_dir.clone()),
                ("HTTP 状态", if st.http_running { p.green(&format!("http://{local_ip}:{}", st.http_port)) } else { "关闭".into() }),
                ("TFTP 状态", if st.tftp_running { p.green(&format!("tftp://{local_ip}:{}", st.tftp_port)) } else { "关闭".into() }),
                ("允许上传", if st.allow_upload { p.yellow("开启") } else { "仅只读下载".into() }),
                ("自动停止", format!("{} 分钟后自动关闭", auto_stop_mins)),
            ]);
            let _ = tokio::signal::ctrl_c().await;
            let _ = file_server::native_fileserver_stop();
            println!("\n  文件服务已安全停止。");
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub fn cmd_calc(p: Printer, cidr: String) -> i32 {
    match offline::calc_ipv4_subnet(&cidr) {
        Ok(r) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&r);
            } else {
                p.header(&format!("IPv4 子网计算 -> {}", r.cidr));
                p.print_kv(&[
                    ("规范网段", r.cidr.clone()),
                    ("子网掩码", format!("{} (/{})", r.netmask, r.prefix)),
                    ("通配符掩码", r.wildcard.clone()),
                    ("网络地址", r.network.clone()),
                    ("广播地址", r.broadcast.clone()),
                    ("可用主机范围", format!("{} – {}", r.first_host, r.last_host)),
                    ("可用主机数", format!("{} (总计 {})", r.usable_hosts, r.total_addresses)),
                    ("地址类别", format!("Class {} ({})", r.ip_class, if r.is_private { "内网/保留" } else { "公网" })),
                    ("二进制 IP", r.binary_ip.clone()),
                    ("二进制掩码", r.binary_mask.clone()),
                ]);
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_BAD_ARGS
        }
    }
}

pub fn cmd_mac(p: Printer, mac: String) -> i32 {
    match offline::convert_mac_address(&mac) {
        Ok(m) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&m);
            } else {
                p.header(&format!("MAC 格式换算 -> {}", m.colon_upper));
                p.print_kv(&[
                    ("标准冒号 (大写)", m.colon_upper.clone()),
                    ("标准冒号 (小写)", m.colon_lower.clone()),
                    ("Windows 横杠", m.dash_upper.clone()),
                    ("华为/华三 4位横杠", p.green(&m.huawei_dash4)),
                    ("思科点分", m.cisco_dot.clone()),
                    ("纯十六进制", m.bare_upper.clone()),
                    ("OUI 厂商", m.vendor.clone().unwrap_or_else(|| format!("未知 ({})", m.oui))),
                    ("类型", format!("{} / {}", if m.is_unicast { "单播" } else { "组播" }, if m.is_locally_administered { "本地随机 LAA" } else { "全局烧录 UAA" })),
                    ("IPv6 EUI-64", m.eui64_ipv6_suffix.clone()),
                ]);
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_BAD_ARGS
        }
    }
}

pub async fn cmd_clock_ntp(p: Printer, server: Option<String>, timeout_ms: u64) -> i32 {
    let srv_name = server.clone().unwrap_or_else(|| "ntp.aliyun.com".to_string());
    p.header(&format!("SNTP 只读校时探测 (RFC 4330) -> {srv_name}"));
    match clock::native_ntp_probe(server, Some(timeout_ms)).await {
        Ok(res) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&res);
            } else {
                let drift = if res.offset_ms.abs() < 50.0 {
                    p.green(&format!("{:+.2} ms（时钟精准）", res.offset_ms))
                } else {
                    p.yellow(&format!(
                        "{:+.2} ms（本机{}）",
                        res.offset_ms,
                        if res.offset_ms > 0.0 { "偏慢" } else { "偏快" }
                    ))
                };
                p.print_kv(&[
                    ("NTP 服务器", format!("{} ({}:{})", res.server, res.resolved_ip, res.port)),
                    ("Stratum 层级", format!("Stratum {} (Ref {})", res.stratum, res.reference_id)),
                    ("时钟偏差 (Δ)", drift),
                    ("往返延迟 (RTT)", format!("{:.2} ms", res.rtt_ms)),
                    ("服务器标准 UTC", res.server_iso.clone()),
                ]);
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

#[allow(clippy::too_many_arguments)]
pub async fn cmd_clock_world(
    p: Printer,
    zones: Vec<String>,
    primary_tz: Option<String>,
    ntp_server: Option<String>,
    set_time: Option<String>,
    use_12h: bool,
    show_ms: bool,
    once: bool,
) -> i32 {
    let mut engine = ClockEngine::new_system();
    let pri_tz = primary_tz.unwrap_or_else(detect_local_timezone_name);

    if let Some(ref srv) = ntp_server {
        match clock::native_ntp_probe(Some(srv.clone()), Some(3000)).await {
            Ok(r) => engine.apply_ntp(&r),
            Err(e) => {
                eprintln!("NTP 校时失败：{e}");
                return EXIT_NET_ERR;
            }
        }
    }
    if let Some(ref custom) = set_time {
        match parse_target_datetime_ms(custom, engine.now_utc_ms(), &pri_tz, false) {
            Ok(ms) => engine.set_custom_utc_ms(ms),
            Err(e) => {
                eprintln!("自定义时间解析失败：{e}");
                return EXIT_BAD_ARGS;
            }
        }
    }

    let tz_list: Vec<String> = if zones.is_empty() {
        vec![
            pri_tz.clone(),
            "UTC".to_string(),
            "Asia/Shanghai".to_string(),
            "Asia/Tokyo".to_string(),
            "Europe/London".to_string(),
            "America/New_York".to_string(),
        ]
    } else {
        zones
            .into_iter()
            .flat_map(|z| z.split(',').map(|s| s.trim().to_string()).collect::<Vec<_>>())
            .filter(|s| !s.is_empty())
            .collect()
    };

    // Deduplicate preserving order
    let mut unique_tzs = Vec::new();
    for tz in tz_list {
        if !unique_tzs.iter().any(|x: &String| x.eq_ignore_ascii_case(&tz)) {
            unique_tzs.push(tz);
        }
    }

    let snapshot = |eng: &ClockEngine| -> Result<Vec<clock::WorldClockEntry>, String> {
        let now_ms = eng.now_utc_ms();
        unique_tzs
            .iter()
            .map(|tz| format_world_clock(now_ms, tz, None, Some(&pri_tz), use_12h))
            .collect()
    };

    if once || p.is_machine() {
        match snapshot(&engine) {
            Ok(entries) => {
                if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                    p.print_json(&entries);
                } else {
                    p.header(&format!("世界时钟（时间源：{}）", engine.source_badge()));
                    let rows: Vec<Vec<String>> = entries
                        .iter()
                        .map(|e| {
                            vec![
                                e.tz.clone(),
                                if show_ms { e.time_ms.clone() } else { e.time.clone() },
                                format!("{} {}", e.date, e.weekday),
                                e.offset_label.clone(),
                                format!("{} ({})", e.day_relation, e.diff_label),
                                if e.is_night { "夜间".into() } else { "白天".into() },
                            ]
                        })
                        .collect();
                    p.print_table(&["时区", "当前时间", "日期", "UTC 偏移", "相对主时钟", "时段"], &rows);
                }
                return EXIT_OK;
            }
            Err(e) => {
                eprintln!("错误：{e}");
                return EXIT_BAD_ARGS;
            }
        }
    }

    // Live interactive ticking stdout display (Ctrl+C to exit)
    loop {
        let entries = match snapshot(&engine) {
            Ok(v) => v,
            Err(e) => {
                eprintln!("错误：{e}");
                return EXIT_BAD_ARGS;
            }
        };
        print!("\x1b[2J\x1b[H");
        p.header(&format!(
            "NetPulse 精准世界时钟  ·  时间源：{}  （按 Ctrl+C 退出）",
            engine.source_badge()
        ));
        println!();
        let rows: Vec<Vec<String>> = entries
            .iter()
            .map(|e| {
                vec![
                    e.tz.clone(),
                    p.bold(if show_ms { &e.time_ms } else { &e.time }),
                    format!("{} {}", e.date, e.weekday),
                    e.offset_label.clone(),
                    format!("{} ({})", e.day_relation, e.diff_label),
                    if e.is_night { p.cyan("夜间") } else { p.yellow("白天") },
                ]
            })
            .collect();
        p.print_table(&["时区", "当前时间", "日期", "UTC 偏移", "相对主时钟", "时段"], &rows);
        let _ = io::stdout().flush();

        tokio::select! {
            _ = tokio::signal::ctrl_c() => break,
            _ = tokio::time::sleep(Duration::from_millis(if show_ms { 80 } else { 250 })) => {}
        }
    }
    println!();
    EXIT_OK
}

#[allow(clippy::too_many_arguments)]
pub async fn cmd_clock_countdown(
    p: Printer,
    at: Option<String>,
    duration: Option<String>,
    tz: Option<String>,
    rollback: Option<String>,
    window_end: Option<String>,
    label: Option<String>,
    beep: bool,
    ntp_server: Option<String>,
    set_time: Option<String>,
) -> i32 {
    let mut engine = ClockEngine::new_system();
    let tz_spec = tz.unwrap_or_else(detect_local_timezone_name);

    if let Some(ref srv) = ntp_server {
        match clock::native_ntp_probe(Some(srv.clone()), Some(3000)).await {
            Ok(r) => engine.apply_ntp(&r),
            Err(e) => {
                eprintln!("NTP 校时失败：{e}");
                return EXIT_NET_ERR;
            }
        }
    }
    if let Some(ref custom) = set_time {
        match parse_target_datetime_ms(custom, engine.now_utc_ms(), &tz_spec, false) {
            Ok(ms) => engine.set_custom_utc_ms(ms),
            Err(e) => {
                eprintln!("自定义时间解析失败：{e}");
                return EXIT_BAD_ARGS;
            }
        }
    }

    let now_ms = engine.now_utc_ms();
    let target_ms = if let Some(ref at_spec) = at {
        match parse_target_datetime_ms(at_spec, now_ms, &tz_spec, true) {
            Ok(ms) => ms,
            Err(e) => {
                eprintln!("目标时间解析失败：{e}");
                return EXIT_BAD_ARGS;
            }
        }
    } else if let Some(ref dur_spec) = duration {
        match parse_duration_secs(dur_spec) {
            Ok(sec) => now_ms + (sec as i64) * 1000,
            Err(e) => {
                eprintln!("倒计时时长解析失败：{e}");
                return EXIT_BAD_ARGS;
            }
        }
    } else {
        eprintln!("请指定 --at <HH:MM:SS> 或 --for <时长，如 15m>");
        return EXIT_BAD_ARGS;
    };

    let rollback_ms = match rollback {
        Some(ref r) => match parse_target_datetime_ms(r, target_ms, &tz_spec, true) {
            Ok(ms) => Some(ms),
            Err(e) => {
                eprintln!("回退红线时间错误：{e}");
                return EXIT_BAD_ARGS;
            }
        },
        None => None,
    };
    let end_ms = match window_end {
        Some(ref w) => match parse_target_datetime_ms(w, target_ms, &tz_spec, true) {
            Ok(ms) => Some(ms),
            Err(e) => {
                eprintln!("窗口结束时间错误：{e}");
                return EXIT_BAD_ARGS;
            }
        },
        None => None,
    };

    let title = label.unwrap_or_else(|| "网络割接倒计时".to_string());
    let target_fmt = format_world_clock(target_ms, &tz_spec, None, Some(&tz_spec), false).ok();
    let mut last_sec: Option<i64> = None;

    loop {
        let cur_ms = engine.now_utc_ms();
        let delta_ms = target_ms - cur_ms;
        let cur_sec = if delta_ms >= 0 {
            (delta_ms + 999) / 1000
        } else {
            delta_ms / 1000
        };

        if beep
            && last_sec.is_some()
            && last_sec != Some(cur_sec)
            && ((1..=10).contains(&cur_sec) || cur_sec == 0)
        {
            print!("\x07");
        }
        last_sec = Some(cur_sec);

        let now_fmt = format_world_clock(cur_ms, &tz_spec, None, Some(&tz_spec), false);
        let utc_fmt = format_world_clock(cur_ms, "UTC", None, Some(&tz_spec), false);

        let (disp, phase) = if delta_ms > 0 {
            let ceil_secs = ((delta_ms + 999) / 1000) as u64;
            let text = format!("T - {}", format_hms(ceil_secs));
            if ceil_secs <= 60 {
                (p.red(&p.bold(&text)), p.red("临近割接 (<1m)"))
            } else if ceil_secs <= 600 {
                (p.yellow(&p.bold(&text)), p.yellow("预备阶段 (<10m)"))
            } else {
                (p.cyan(&p.bold(&text)), p.cyan("等待割接窗口"))
            }
        } else {
            let elapsed_secs = (delta_ms.unsigned_abs()) / 1000;
            let text = format!("T + {}", format_hms(elapsed_secs));
            if end_ms.is_some_and(|e| cur_ms >= e) {
                (p.red(&p.bold(&text)), p.red("已超出变更窗口！"))
            } else if rollback_ms.is_some_and(|r| cur_ms >= r) {
                (p.yellow(&p.bold(&text)), p.yellow("已达回退红线！"))
            } else {
                (p.green(&p.bold(&text)), p.green("割接进行中 (T+)"))
            }
        };

        let now_str = now_fmt
            .map(|x| format!("{} {} ({})", x.date, x.time, x.offset_label))
            .unwrap_or_default();
        let utc_str = utc_fmt.map(|x| x.time).unwrap_or_default();
        let tgt_str = target_fmt
            .as_ref()
            .map(|x| format!("{} {} ({})", x.date, x.time, x.tz))
            .unwrap_or_default();

        print!(
            "\r\x1b[2K  [{}]  {}  |  {}  |  当前 {} · UTC {}  |  目标 {}  ",
            title, disp, phase, now_str, utc_str, tgt_str
        );
        let _ = io::stdout().flush();

        tokio::select! {
            _ = tokio::signal::ctrl_c() => break,
            _ = tokio::time::sleep(Duration::from_millis(200)) => {}
        }
    }
    println!();
    EXIT_OK
}

pub fn cmd_clock_stopwatch(p: Printer, tz: Option<String>) -> i32 {
    let tz_spec = tz.unwrap_or_else(detect_local_timezone_name);
    let mut running = true;
    let mut accum_ms: u64 = 0;
    let mut started = Some(Instant::now());
    let mut laps: Vec<(usize, String, u64, u64)> = Vec::new();

    if terminal::enable_raw_mode().is_err() {
        eprintln!("错误：当前终端不支持交互式秒表（需要 TTY）");
        return EXIT_BAD_ARGS;
    }

    let _ = write!(
        io::stdout(),
        "NetPulse 割接秒表（时区：{tz_spec}）  [Space]暂停/继续  [L]打点  [R]归零  [Q]退出并汇总\r\n"
    );
    let _ = io::stdout().flush();

    loop {
        let elapsed = accum_ms
            + started
                .filter(|_| running)
                .map(|t| t.elapsed().as_millis() as u64)
                .unwrap_or(0);
        let state = if running { "运行中" } else { "已暂停" };
        let _ = write!(
            io::stdout(),
            "\r\x1b[2K  ⏱  {}  [{}]  已打点 {} 条  ",
            format_stopwatch_ms(elapsed),
            state,
            laps.len()
        );
        let _ = io::stdout().flush();

        if event::poll(Duration::from_millis(50)).unwrap_or(false) {
            if let Ok(Event::Key(k)) = event::read() {
                if k.code == KeyCode::Char('c') && k.modifiers.contains(KeyModifiers::CONTROL) {
                    break;
                }
                match k.code {
                    KeyCode::Char('q') | KeyCode::Char('Q') | KeyCode::Esc => break,
                    KeyCode::Char(' ') => {
                        if running {
                            accum_ms = elapsed;
                            started = None;
                            running = false;
                        } else {
                            started = Some(Instant::now());
                            running = true;
                        }
                    }
                    KeyCode::Char('r') | KeyCode::Char('R') => {
                        accum_ms = 0;
                        started = if running { Some(Instant::now()) } else { None };
                    }
                    KeyCode::Char('l') | KeyCode::Char('L') | KeyCode::Enter => {
                        let prev = laps.last().map(|x| x.2).unwrap_or(0);
                        let delta = elapsed.saturating_sub(prev);
                        let now_str = format_world_clock(
                            clock::system_now_utc_ms(),
                            &tz_spec,
                            None,
                            Some(&tz_spec),
                            false,
                        )
                        .map(|w| format!("{} {}", w.date, w.time))
                        .unwrap_or_default();
                        let idx = laps.len() + 1;
                        laps.push((idx, now_str.clone(), elapsed, delta));
                        let _ = write!(
                            io::stdout(),
                            "\r\x1b[2K  #{idx:<2}  {now_str}  T+{}  (+{})\r\n",
                            format_stopwatch_ms(elapsed),
                            format_stopwatch_ms(delta)
                        );
                    }
                    _ => {}
                }
            }
        }
    }

    let _ = terminal::disable_raw_mode();
    println!();
    if !laps.is_empty() {
        p.header("割接打点汇总 (Markdown)");
        println!("| # | 时间 ({tz_spec}) | 累计耗时 (T+) | 阶段间隔 (Δ) |");
        println!("|---:|---|---|---|");
        for (idx, wall, el, dl) in laps {
            println!("| {idx} | {wall} | {} | +{} |", format_stopwatch_ms(el), format_stopwatch_ms(dl));
        }
    }
    EXIT_OK
}

pub async fn cmd_self_update(
    p: Printer,
    check_only: bool,
    channel: String,
    mirror: Option<String>,
    proxy_url: Option<String>,
) -> i32 {
    let proxy_mode = if proxy_url.is_some() {
        Some("custom".to_string())
    } else {
        Some("system".to_string())
    };
    p.header("NetPulse CLI 自更新检查");
    let info = match updater::updater_check_cli(proxy_mode.clone(), proxy_url.clone(), Some(channel)).await {
        Ok(i) => i,
        Err(e) => {
            eprintln!("检查更新失败：{e}");
            return EXIT_NET_ERR;
        }
    };

    if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
        p.print_json(&info);
        if check_only || !info.has_update {
            return EXIT_OK;
        }
    } else {
        p.print_kv(&[
            ("当前版本", format!("v{}", info.current_version)),
            ("最新版本", info.latest_version.as_deref().map(|v| format!("v{v}")).unwrap_or_else(|| "-".into())),
            ("通道", info.channel_used.clone()),
            ("检测链路", info.route_label.clone()),
        ]);
        if let Some(ref note) = info.missing_asset_note {
            println!("  提示：{}", p.yellow(note));
        }
    }

    if !info.has_update {
        if !p.is_machine() {
            println!("  {}", p.green("当前已是最新版本，无需更新。"));
        }
        return EXIT_OK;
    }
    if check_only {
        return EXIT_OK;
    }

    let Some(asset) = info.asset else {
        eprintln!("未找到当前平台的 CLI 安装包，请手动前往：{}", info.release_url);
        return EXIT_NET_ERR;
    };
    let latest_ver = info.latest_version.unwrap_or_else(|| "latest".to_string());
    if !p.is_machine() {
        println!("  正在下载并校验 {} ({:.2} MB)...", asset.name, asset.size_bytes as f64 / (1024.0 * 1024.0));
    }

    let dl = match updater::updater_download_and_verify(
        latest_ver,
        asset,
        info.checksums_url,
        proxy_mode,
        proxy_url,
        mirror,
    )
    .await
    {
        Ok(d) => d,
        Err(e) => {
            eprintln!("下载或 SHA-256 校验失败：{e}");
            return EXIT_NET_ERR;
        }
    };

    match updater::updater_apply_cli_self_update(&dl.file_path, &dl.sha256_hex) {
        Ok(applied) => {
            if !p.is_machine() {
                println!("  {}", p.green(&applied.message));
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("原地替换失败：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_icp(
    p: Printer,
    domains: Vec<String>,
    api_template: Option<String>,
    auth_header: Option<String>,
) -> i32 {
    if domains.is_empty() {
        eprintln!("错误：请提供至少一个域名（如 netpulse icp baidu.com）");
        return EXIT_BAD_ARGS;
    }
    p.header(&format!("ICP 备案查询（共 {} 个域名）", domains.len()));
    let mut records = Vec::new();
    for dom in domains {
        match icp::native_icp_lookup(icp::IcpLookupRequest {
            query: dom.clone(),
            api_url_template: api_template.clone(),
            api_key: None,
            auth_header: auth_header.clone(),
            timeout_ms: Some(10_000),
        })
        .await
        {
            Ok(rec) => {
                if p.mode == OutputMode::Jsonl {
                    p.print_json(&rec);
                }
                records.push(rec);
            }
            Err(e) => {
                eprintln!("查询 {dom} 失败：{e}");
                return EXIT_NET_ERR;
            }
        }
    }

    if p.mode == OutputMode::Json {
        p.print_json(&records);
    } else if p.mode != OutputMode::Jsonl {
        let rows: Vec<Vec<String>> = records
            .iter()
            .map(|r| {
                vec![
                    r.domain.clone(),
                    if r.found { p.green("已备案") } else { p.yellow("未查到") },
                    r.service_licence
                        .clone()
                        .or_else(|| r.main_licence.clone())
                        .unwrap_or_else(|| "-".into()),
                    r.unit_name.clone().unwrap_or_else(|| "-".into()),
                    r.nature_name.clone().unwrap_or_else(|| "-".into()),
                    r.error.clone().or_else(|| r.service_name.clone()).unwrap_or_else(|| "-".into()),
                ]
            })
            .collect();
        p.print_table(&["域名", "状态", "备案号", "主办单位", "性质", "说明"], &rows);
    }

    if records.iter().any(|r| r.found) {
        EXIT_OK
    } else {
        EXIT_DIAG_FAIL
    }
}

pub async fn cmd_snmp_summary(p: Printer, cfg: snmp::SnmpTargetConfig) -> i32 {
    p.header(&format!("SNMP 设备一键体检 -> {}", cfg.host));
    match snmp::native_snmp_summary(cfg).await {
        Ok(res) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&res);
            } else {
                p.print_kv(&[
                    ("设备名 (sysName)", res.sys_name.clone().unwrap_or_else(|| "-".into())),
                    ("目标地址", format!("{} ({}:{})", res.host, res.resolved_ip, res.port)),
                    ("SNMP 版本", res.version.clone()),
                    ("系统描述", res.sys_descr.clone().unwrap_or_else(|| "-".into())),
                    ("运行时长", res.sys_uptime.clone().unwrap_or_else(|| "-".into())),
                    ("位置", res.sys_location.clone().unwrap_or_else(|| "-".into())),
                    ("采集耗时", format!("{} ms", res.elapsed_ms)),
                ]);
                if !res.interfaces.is_empty() {
                    println!();
                    let rows: Vec<Vec<String>> = res
                        .interfaces
                        .iter()
                        .map(|i| {
                            vec![
                                i.index.to_string(),
                                i.name.clone(),
                                format!("{}/{}", i.admin_status, i.oper_status),
                                format!("{}M", i.speed_mbps),
                                i.in_octets.to_string(),
                                i.out_octets.to_string(),
                                format!("{}/{}", i.in_errors, i.out_errors),
                            ]
                        })
                        .collect();
                    p.print_table(&["#", "接口", "Admin/Oper", "速率", "InBytes", "OutBytes", "Err"], &rows);
                }
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_snmp_walk(p: Printer, cfg: snmp::SnmpTargetConfig, oid: String, max_rows: usize) -> i32 {
    p.header(&format!("SNMP Walk -> {} (OID {})", cfg.host, oid));
    match snmp::native_snmp_walk(cfg, oid, Some(max_rows)).await {
        Ok(res) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&res);
            } else {
                let rows: Vec<Vec<String>> = res
                    .var_binds
                    .iter()
                    .map(|v| vec![v.oid.clone(), v.value_type.clone(), v.value.clone()])
                    .collect();
                p.print_table(&["OID", "类型", "值"], &rows);
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_snmp_get(p: Printer, cfg: snmp::SnmpTargetConfig, oids: Vec<String>) -> i32 {
    p.header(&format!("SNMP GET -> {} ({} OIDs)", cfg.host, oids.len()));
    match snmp::native_snmp_get(cfg, oids).await {
        Ok(res) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&res);
            } else {
                let rows: Vec<Vec<String>> = res
                    .var_binds
                    .iter()
                    .map(|v| vec![v.oid.clone(), v.value_type.clone(), v.value.clone()])
                    .collect();
                p.print_table(&["OID", "类型", "值"], &rows);
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_bench_server(p: Printer, port: u16, token: Option<String>) -> i32 {
    match bench::native_bench_server_start(Some(port), token).await {
        Ok(st) => {
            p.header(&format!(
                "NetPulse 双端打流服务端已启动：TCP+UDP 0.0.0.0:{} (鉴权={})（按 Ctrl+C 停止）",
                st.port,
                if st.auth_enabled { "开启" } else { "免鉴权" }
            ));
            let _ = tokio::signal::ctrl_c().await;
            if let Ok(fin) = bench::native_bench_server_stop() {
                println!(
                    "\n  服务端已停止：累计会话 {} · Rx {} bytes · Tx {} bytes",
                    fin.total_sessions, fin.total_bytes_rx, fin.total_bytes_tx
                );
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_bench_client(p: Printer, req: bench::BenchRunRequest, use_iperf3: bool) -> i32 {
    p.header(&format!(
        "专业双端打流 -> {}:{} (engine={})",
        req.host,
        req.port.unwrap_or(if use_iperf3 { 5201 } else { 5209 }),
        if use_iperf3 { "iperf3" } else { "NetPulse Rust" }
    ));
    let res = if use_iperf3 {
        bench::native_bench_iperf3_run(req).await
    } else {
        let printer = p;
        bench::native_bench_run_stream(req, move |ev| {
            if let bench::BenchStreamEvent::Interval(iv) = ev {
                if printer.mode == OutputMode::Jsonl {
                    printer.print_json(&iv);
                } else if !printer.is_machine() {
                    println!(
                        "  [{:>2}s]  上行 {:>8.2} Mbps  |  下行 {:>8.2} Mbps  |  合计 {}",
                        iv.second,
                        iv.upload_mbps,
                        iv.download_mbps,
                        printer.green(&format!("{:.2} Mbps", iv.total_mbps))
                    );
                }
            }
        })
        .await
    };

    match res {
        Ok(sum) => {
            if p.mode == OutputMode::Json {
                p.print_json(&sum);
            } else if !p.is_machine() && !p.quiet {
                println!();
                p.print_kv(&[
                    ("引擎 / 协议", format!("{} · {} ({})", sum.engine, sum.protocol.to_uppercase(), sum.direction)),
                    ("平均吞吐", p.green(&format!("{:.2} Mbps", sum.avg_mbps))),
                    ("峰值吞吐", format!("{:.2} Mbps", sum.peak_mbps)),
                    ("总传输量", format!("{} bytes ({:.2} MB)", sum.total_bytes, sum.total_bytes as f64 / 1e6)),
                ]);
                if let Some(loss) = sum.udp_loss_pct {
                    p.print_kv(&[
                        ("UDP 丢包率", format!("{loss:.1}%")),
                        ("UDP 抖动", format!("{:.2} ms", sum.udp_jitter_ms.unwrap_or(0.0))),
                    ]);
                }
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_capture_proxy(
    p: Printer,
    port: u16,
    allow_lan: bool,
    har_out: Option<String>,
) -> i32 {
    match capture::native_capture_start(Some(port), Some(allow_lan)).await {
        Ok(st) => {
            p.header(&format!(
                "本地 HTTP/CONNECT 抓包代理已启动：{}:{}（按 Ctrl+C 停止）",
                st.bind_addr, st.port
            ));
            let mut cursor = 0u64;
            loop {
                tokio::select! {
                    _ = tokio::signal::ctrl_c() => break,
                    _ = tokio::time::sleep(Duration::from_millis(300)) => {
                        if let Ok(polled) = capture::native_capture_poll(Some(cursor)) {
                            for e in polled.entries {
                                cursor = cursor.max(e.id);
                                if p.mode == OutputMode::Jsonl || p.mode == OutputMode::Json {
                                    p.print_json(&e);
                                } else {
                                    let st_str = e.status.map(|c| c.to_string()).unwrap_or_else(|| "ERR".into());
                                    println!(
                                        "  #{:<4} {:<7} {:<4} {:>5}ms  ↑{:<7} ↓{:<7}  {}",
                                        e.id, e.method, st_str, e.duration_ms, e.tx_bytes, e.rx_bytes, e.url
                                    );
                                }
                            }
                        }
                    }
                }
            }
            if let Some(ref path) = har_out {
                if let Ok(har) = capture::native_capture_export_har() {
                    match std::fs::write(path, har) {
                        Ok(_) => println!("\n  已导出 HAR 1.2 至：{path}"),
                        Err(e) => eprintln!("\n  写入 HAR 文件失败：{e}"),
                    }
                }
            }
            let _ = capture::native_capture_stop();
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_capture_conns(p: Printer) -> i32 {
    p.header("本机活跃网络连接");
    match capture::native_active_connections().await {
        Ok(rows) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&rows);
            } else {
                let table_rows: Vec<Vec<String>> = rows
                    .iter()
                    .map(|c| {
                        vec![
                            c.proto.clone(),
                            c.local_addr.clone(),
                            c.remote_addr.clone(),
                            c.state.clone(),
                            c.pid.map(|v| v.to_string()).unwrap_or_else(|| "-".into()),
                            if c.process.is_empty() { "-".into() } else { c.process.clone() },
                        ]
                    })
                    .collect();
                p.print_table(&["协议", "本地地址", "远端地址", "状态", "PID", "进程"], &table_rows);
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

pub async fn cmd_wifi(p: Printer) -> i32 {
    p.header("Wi-Fi 无线链路与信道拥挤度分析");
    match wifi::native_wifi_scan().await {
        Ok(res) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&res);
                return EXIT_OK;
            }
            let c = &res.current;
            let mut kv_rows: Vec<(&str, String)> = Vec::new();
            if c.connected {
                kv_rows.push((
                    "当前连接",
                    format!(
                        "{} | 接口 {} | {} | 信道 {} ({}) | RSSI {} dBm | 速率 {} Mbps",
                        c.ssid.as_deref().unwrap_or("<redacted>"),
                        c.interface.as_deref().unwrap_or("-"),
                        c.phy_mode.as_deref().unwrap_or("-"),
                        c.channel.map(|v| v.to_string()).unwrap_or_else(|| "-".into()),
                        c.band.as_deref().unwrap_or("-"),
                        c.rssi_dbm.map(|v| v.to_string()).unwrap_or_else(|| "-".into()),
                        c.tx_rate_mbps.map(|v| format!("{v:.0}")).unwrap_or_else(|| "-".into()),
                    ),
                ));
            } else {
                kv_rows.push(("当前连接", "未连接 Wi-Fi 或无无线网卡".to_string()));
            }
            if !res.recommended_2g.is_empty() {
                let r2: Vec<String> = res.recommended_2g.iter().map(|v| format!("CH {v}")).collect();
                kv_rows.push(("2.4 GHz 推荐信道", r2.join(", ")));
            }
            if !res.recommended_5g.is_empty() {
                let r5: Vec<String> = res.recommended_5g.iter().map(|v| format!("CH {v}")).collect();
                kv_rows.push(("5 GHz 推荐信道", r5.join(", ")));
            }
            if let Some(note) = &res.note {
                kv_rows.push(("提示", note.clone()));
            }
            p.print_kv(&kv_rows);
            if !res.networks.is_empty() {
                let rows: Vec<Vec<String>> = res
                    .networks
                    .iter()
                    .map(|n| {
                        vec![
                            if n.is_current {
                                format!("* {}", n.ssid)
                            } else {
                                n.ssid.clone()
                            },
                            n.band.clone(),
                            n.width_mhz
                                .map(|w| format!("CH {} ({w}MHz)", n.channel))
                                .unwrap_or_else(|| format!("CH {}", n.channel)),
                            format!("{} dBm ({}%)", n.rssi_dbm, n.signal_pct),
                            n.security.clone(),
                            n.bssid.clone().unwrap_or_else(|| "-".into()),
                        ]
                    })
                    .collect();
                p.print_table(&["SSID", "频段", "信道", "信号强度", "加密", "BSSID"], &rows);
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_NET_ERR
        }
    }
}

fn prompt_secret(prompt: &str) -> Result<String, String> {
    eprint!("{prompt}");
    let _ = io::stderr().flush();
    terminal::enable_raw_mode().map_err(|e| format!("无法切换终端静默输入模式：{e}"))?;
    let mut buf = String::new();
    let res = loop {
        match event::read() {
            Ok(Event::Key(k)) => match k.code {
                KeyCode::Enter => {
                    eprintln!();
                    break Ok(buf);
                }
                KeyCode::Char('c') if k.modifiers.contains(KeyModifiers::CONTROL) => {
                    eprintln!();
                    break Err("已取消输入".to_string());
                }
                KeyCode::Backspace => {
                    buf.pop();
                }
                KeyCode::Char(c) => {
                    buf.push(c);
                }
                _ => {}
            },
            Ok(_) => {}
            Err(e) => break Err(format!("读取输入失败：{e}")),
        }
    };
    let _ = terminal::disable_raw_mode();
    res
}

fn key_event_to_bytes(k: crossterm::event::KeyEvent) -> Option<String> {
    if k.modifiers.contains(KeyModifiers::CONTROL) {
        if let KeyCode::Char(c) = k.code {
            let low = c.to_ascii_lowercase() as u8;
            if low.is_ascii_lowercase() {
                return Some(((low - b'a' + 1) as char).to_string());
            }
        }
    }
    match k.code {
        KeyCode::Enter => Some("\r".to_string()),
        KeyCode::Backspace => Some("\x7f".to_string()),
        KeyCode::Tab => Some("\t".to_string()),
        KeyCode::Esc => Some("\x1b".to_string()),
        KeyCode::Up => Some("\x1b[A".to_string()),
        KeyCode::Down => Some("\x1b[B".to_string()),
        KeyCode::Right => Some("\x1b[C".to_string()),
        KeyCode::Left => Some("\x1b[D".to_string()),
        KeyCode::Home => Some("\x1b[H".to_string()),
        KeyCode::End => Some("\x1b[F".to_string()),
        KeyCode::Delete => Some("\x1b[3~".to_string()),
        KeyCode::Char(c) => Some(c.to_string()),
        _ => None,
    }
}

async fn run_interactive_term(mut req: net_term::TermOpenRequest) -> i32 {
    let (cols, rows) = terminal::size().unwrap_or((100, 30));
    req.cols = Some(cols);
    req.rows = Some(rows);

    let closed = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let closed_reason = std::sync::Arc::new(std::sync::Mutex::new(String::new()));
    let c_flag = std::sync::Arc::clone(&closed);
    let c_reason = std::sync::Arc::clone(&closed_reason);

    let info = match net_term::native_term_open(req, move |ev| match ev {
        net_term::TermStreamEvent::Data { text, .. } => {
            let mut out = io::stdout().lock();
            let _ = out.write_all(text.as_bytes());
            let _ = out.flush();
        }
        net_term::TermStreamEvent::Closed { reason, .. } => {
            if let Ok(mut g) = c_reason.lock() {
                *g = reason;
            }
            c_flag.store(true, std::sync::atomic::Ordering::Relaxed);
        }
    })
    .await
    {
        Ok(i) => i,
        Err(e) => {
            eprintln!("连接失败：{e}");
            return EXIT_NET_ERR;
        }
    };

    eprintln!(
        "已连接 {}（按 Ctrl+] 可随时强制断开）{}",
        info.title,
        info.host_fingerprint
            .as_deref()
            .map(|fp| format!(" · 指纹 {fp}"))
            .unwrap_or_default()
    );

    if let Err(e) = terminal::enable_raw_mode() {
        eprintln!("无法进入终端 Raw 模式：{e}");
        let _ = net_term::native_term_close(info.session_id);
        return EXIT_NET_ERR;
    }

    while !closed.load(std::sync::atomic::Ordering::Relaxed) {
        match event::poll(Duration::from_millis(30)) {
            Ok(true) => match event::read() {
                Ok(Event::Key(k)) => {
                    if k.modifiers.contains(KeyModifiers::CONTROL)
                        && matches!(k.code, KeyCode::Char(']'))
                    {
                        let _ = net_term::native_term_close(info.session_id.clone());
                        break;
                    }
                    if let Some(s) = key_event_to_bytes(k) {
                        if net_term::native_term_write(info.session_id.clone(), s).is_err() {
                            break;
                        }
                    }
                }
                Ok(Event::Resize(c, r)) => {
                    let _ = net_term::native_term_resize(info.session_id.clone(), c, r);
                }
                Ok(_) => {}
                Err(_) => break,
            },
            Ok(false) => {}
            Err(_) => break,
        }
    }

    let _ = terminal::disable_raw_mode();
    let _ = net_term::native_term_close(info.session_id);
    if let Ok(r) = closed_reason.lock() {
        if !r.is_empty() {
            eprintln!("\n[{r}]");
        } else {
            eprintln!("\n[连接已断开]");
        }
    }
    EXIT_OK
}

pub async fn cmd_ssh(
    _p: Printer,
    target: String,
    port: u16,
    user_opt: Option<String>,
    identity: Option<String>,
    timeout_ms: u64,
) -> i32 {
    let (username, host) = if let Some((u, h)) = target.split_once('@') {
        (u.trim().to_string(), h.trim().to_string())
    } else {
        let u = user_opt.unwrap_or_else(|| {
            std::env::var("USER")
                .or_else(|_| std::env::var("USERNAME"))
                .unwrap_or_else(|_| "root".to_string())
        });
        (u, target.trim().to_string())
    };
    if host.is_empty() || username.is_empty() {
        eprintln!("错误：请指定有效的 SSH 目标（如 netpulse ssh admin@192.168.1.1）");
        return EXIT_BAD_ARGS;
    }

    let (private_key_pem, key_passphrase, password) = if let Some(path) = identity {
        match std::fs::read_to_string(&path) {
            Ok(pem) => {
                let needs_pass = pem.contains("ENCRYPTED")
                    || pem.contains("Encryption: aes")
                    || pem.contains("bcrypt");
                let pass = if needs_pass {
                    match prompt_secret("私钥保护口令: ") {
                        Ok(s) if !s.is_empty() => Some(s),
                        Ok(_) => None,
                        Err(e) => {
                            eprintln!("{e}");
                            return EXIT_BAD_ARGS;
                        }
                    }
                } else {
                    None
                };
                (Some(pem), pass, None)
            }
            Err(e) => {
                eprintln!("读取私钥文件 {path} 失败：{e}");
                return EXIT_BAD_ARGS;
            }
        }
    } else {
        match prompt_secret(&format!("{username}@{host} 密码: ")) {
            Ok(pw) => (None, None, Some(pw)),
            Err(e) => {
                eprintln!("{e}");
                return EXIT_BAD_ARGS;
            }
        }
    };

    run_interactive_term(net_term::TermOpenRequest {
        protocol: "ssh".to_string(),
        host: Some(host),
        port: Some(port),
        username: Some(username),
        password,
        private_key_pem,
        key_passphrase,
        timeout_ms: Some(timeout_ms),
        ..Default::default()
    })
    .await
}

pub async fn cmd_telnet(host: String, port: u16, timeout_ms: u64) -> i32 {
    run_interactive_term(net_term::TermOpenRequest {
        protocol: "telnet".to_string(),
        host: Some(host),
        port: Some(port),
        timeout_ms: Some(timeout_ms),
        ..Default::default()
    })
    .await
}

pub async fn cmd_serial(p: Printer, device: Option<String>, baud: u32, list_only: bool) -> i32 {
    if list_only || device.is_none() {
        p.header("本机串口设备列表");
        match net_term::native_term_list_serial_ports() {
            Ok(ports) => {
                if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                    p.print_json(&ports);
                } else if ports.is_empty() {
                    println!("未检测到可用串口设备（请插入 USB-to-Serial 线缆后重试）");
                } else {
                    let rows: Vec<Vec<String>> = ports
                        .iter()
                        .map(|sp| vec![sp.name.clone(), sp.port_type.clone(), sp.description.clone()])
                        .collect();
                    p.print_table(&["设备名", "类型", "描述"], &rows);
                }
                return EXIT_OK;
            }
            Err(e) => {
                eprintln!("错误：{e}");
                return EXIT_NET_ERR;
            }
        }
    }
    run_interactive_term(net_term::TermOpenRequest {
        protocol: "serial".to_string(),
        serial_port: device,
        baud_rate: Some(baud),
        ..Default::default()
    })
    .await
}

pub fn cmd_log_open(p: Printer, path: String, charset: Option<String>) -> i32 {
    match log_reader::native_log_open(path, charset) {
        Ok(meta) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&meta);
            } else {
                p.header(&format!("大日志索引 -> {}", meta.file_name));
                p.print_kv(&[
                    ("路径", meta.path.clone()),
                    ("文件大小", format!("{} bytes", meta.size_bytes)),
                    ("总行数", meta.total_lines.to_string()),
                    ("检测编码", format!("{} ({})", meta.charset_label, meta.charset)),
                    ("二进制提示", if meta.is_binary_hint { "是（含 NUL 字节）".into() } else { "否".into() }),
                    ("扫描耗时", format!("{} ms", meta.scan_ms)),
                ]);
                if !p.quiet && !meta.preview_lines.is_empty() {
                    println!("\n前 {} 行预览：", meta.preview_lines.len().min(10));
                    for row in meta.preview_lines.iter().take(10) {
                        println!("  {:>6} | {}", row.line_no, row.text);
                    }
                }
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_BAD_ARGS
        }
    }
}

pub fn cmd_log_lines(
    p: Printer,
    path: String,
    start_line: usize,
    line_count: usize,
    charset: Option<String>,
) -> i32 {
    match log_reader::native_log_read_lines(path, start_line, line_count, charset) {
        Ok(page) => {
            if p.mode == OutputMode::Json {
                p.print_json(&page);
            } else if p.mode == OutputMode::Jsonl {
                for row in &page.lines {
                    p.print_json(row);
                }
            } else {
                p.header(&format!(
                    "按行读取 -> {} (L{} 起，共 {} 行 / 文件总 {} 行)",
                    page.path,
                    page.start_line,
                    page.lines.len(),
                    page.total_lines
                ));
                for row in &page.lines {
                    if p.quiet {
                        println!("{}", row.text);
                    } else {
                        println!("{:>6} | {}", row.line_no, row.text);
                    }
                }
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_BAD_ARGS
        }
    }
}

#[allow(clippy::too_many_arguments)]
pub fn cmd_log_filter(
    p: Printer,
    path: String,
    query: String,
    match_mode: String,
    context_lines: usize,
    case_sensitive: bool,
    invert_match: bool,
    limit: usize,
    output: Option<String>,
    charset: Option<String>,
) -> i32 {
    if let Some(out_path) = output {
        let req = LogExportRequest {
            path,
            output_path: Some(out_path),
            query,
            forced_charset: charset,
            case_sensitive: Some(case_sensitive),
            invert_match: Some(invert_match),
            include_line_numbers: Some(!p.quiet),
            match_mode: Some(match_mode),
            context_lines: Some(context_lines),
        };
        return match log_reader::native_log_export_filtered(req) {
            Ok(res) => {
                if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                    p.print_json(&res);
                } else {
                    p.header("大日志流式过滤导出完成");
                    p.print_kv(&[
                        ("输出文件", res.output_path.clone()),
                        ("命中行数", res.matched_lines.to_string()),
                        ("写入字节", format!("{} bytes", res.bytes_written)),
                        ("耗时", format!("{} ms", res.elapsed_ms)),
                    ]);
                }
                EXIT_OK
            }
            Err(e) => {
                eprintln!("错误：{e}");
                EXIT_BAD_ARGS
            }
        };
    }

    let req = LogFilterRequest {
        path,
        query,
        forced_charset: charset,
        case_sensitive: Some(case_sensitive),
        invert_match: Some(invert_match),
        max_preview: Some(limit.clamp(1, 2000)),
        match_mode: Some(match_mode.clone()),
        context_lines: Some(context_lines),
    };
    match log_reader::native_log_filter(req) {
        Ok(res) => {
            if p.mode == OutputMode::Json {
                p.print_json(&res);
            } else if p.mode == OutputMode::Jsonl {
                for row in &res.matches {
                    p.print_json(row);
                }
            } else {
                p.header(&format!(
                    "流式检索 -> {} (模式={}, 上下文=±{}, 命中 {}/{} 行, {}ms)",
                    res.path,
                    match_mode,
                    context_lines,
                    res.total_matched,
                    res.total_scanned,
                    res.elapsed_ms
                ));
                for row in &res.matches {
                    if p.quiet {
                        println!("{}", row.text);
                    } else {
                        println!("{:>6} | {}", row.line_no, row.text);
                    }
                }
                if res.truncated && !p.quiet {
                    println!(
                        "{}",
                        p.dim(&format!(
                            "… 仅展示前 {} 行，传入 -o <输出路径> 可流式导出全部命中结果",
                            res.matches.len()
                        ))
                    );
                }
            }
            if res.total_matched == 0 {
                EXIT_DIAG_FAIL
            } else {
                EXIT_OK
            }
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_BAD_ARGS
        }
    }
}

pub fn cmd_log_hex(p: Printer, path: String, offset: u64, length: usize) -> i32 {
    match log_reader::native_log_read_hex(path, offset, length) {
        Ok(slice) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&slice);
            } else {
                p.header(&format!(
                    "Hex 切片 -> {} (偏移 0x{:06X}, {} / {} bytes)",
                    slice.path, slice.offset, slice.length, slice.file_size
                ));
                let raw_bytes: Vec<u8> = (0..slice.raw_hex.len())
                    .step_by(2)
                    .filter_map(|i| u8::from_str_radix(&slice.raw_hex[i..i + 2], 16).ok())
                    .collect();
                for (row_idx, chunk) in raw_bytes.chunks(16).enumerate() {
                    let addr = slice.offset + (row_idx as u64) * 16;
                    let mut hex_col = String::with_capacity(49);
                    let mut ascii_col = String::with_capacity(16);
                    for i in 0..16 {
                        if i == 8 {
                            hex_col.push(' ');
                        }
                        if let Some(&b) = chunk.get(i) {
                            hex_col.push_str(&format!("{:02X} ", b));
                            ascii_col.push(if (0x20..=0x7E).contains(&b) { b as char } else { '.' });
                        } else {
                            hex_col.push_str("   ");
                        }
                    }
                    println!("  {:06X}  {} |{}|", addr, hex_col, ascii_col);
                }
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_BAD_ARGS
        }
    }
}

pub fn cmd_log_convert(
    p: Printer,
    path: String,
    target_charset: String,
    line_ending: String,
    output: Option<String>,
    source_charset: Option<String>,
) -> i32 {
    let req = LogConvertRequest {
        path,
        output_path: output,
        source_charset,
        target_charset,
        line_ending: Some(line_ending),
    };
    match log_reader::native_log_convert_encoding(req) {
        Ok(res) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&res);
            } else {
                p.header("大文件流式转码完成");
                p.print_kv(&[
                    ("输出文件", res.output_path.clone()),
                    ("编码转换", format!("{} → {}", res.source_charset, res.target_charset)),
                    ("转换行数", res.lines_converted.to_string()),
                    ("写入字节", format!("{} bytes", res.bytes_written)),
                    ("耗时", format!("{} ms", res.elapsed_ms)),
                ]);
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_BAD_ARGS
        }
    }
}

pub fn cmd_lint(
    p: Printer,
    path: String,
    vendor: Option<String>,
    rules_file: Option<String>,
    no_plugins: bool,
    fail_below: Option<u8>,
) -> i32 {
    let mut extra_rules = if no_plugins {
        Vec::new()
    } else {
        config_lint::load_enabled_plugin_lint_rules()
    };
    if let Some(rf) = rules_file.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        match std::fs::read_to_string(rf)
            .map_err(|e| format!("读取规则包失败 `{rf}`: {e}"))
            .and_then(|raw| config_lint::parse_custom_rules_json(&raw))
        {
            Ok(parsed) => extra_rules.extend(parsed),
            Err(e) => {
                eprintln!("错误：{e}");
                return EXIT_BAD_ARGS;
            }
        }
    }
    let extra_count = extra_rules.len();
    match config_lint::analyze_config_file_with_rules(&path, vendor.as_deref(), &extra_rules) {
        Ok(rep) => {
            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                p.print_json(&rep);
            } else {
                p.header(&format!("配置安全基线体检 -> {path}"));
                let score_str = if rep.score >= 85 {
                    p.green(&format!("{}/100", rep.score))
                } else if rep.score >= 60 {
                    p.yellow(&format!("{}/100", rep.score))
                } else {
                    p.red(&format!("{}/100", rep.score))
                };
                p.print_kv(&[
                    ("识别厂商", rep.vendor.clone()),
                    ("总行数", rep.total_lines.to_string()),
                    ("扩展规则", format!("{extra_count} 条")),
                    ("安全评分", score_str),
                    (
                        "风险分布",
                        format!(
                            "严重 {} / 高危 {} / 中危 {} / 低危 {}",
                            rep.critical, rep.high, rep.medium, rep.low
                        ),
                    ),
                ]);
                if rep.findings.is_empty() {
                    println!("\n  {}", p.green("✓ 未发现明显基线风险"));
                } else {
                    let rows: Vec<Vec<String>> = rep
                        .findings
                        .iter()
                        .map(|f| {
                            vec![
                                f.id.clone(),
                                f.severity.to_uppercase(),
                                f.line_no.map(|l| format!("L{l}")).unwrap_or_else(|| "-".into()),
                                f.title.clone(),
                                f.remediation.clone(),
                            ]
                        })
                        .collect();
                    println!();
                    p.print_table(&["规则", "级别", "行号", "风险说明", "加固建议"], &rows);
                }
            }
            if fail_below.is_some_and(|min| rep.score < min) {
                EXIT_DIAG_FAIL
            } else {
                EXIT_OK
            }
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_BAD_ARGS
        }
    }
}

pub fn cmd_shark_inspect(p: Printer, path: String) -> i32 {
    match shark::native_shark_inspect_file(path.clone()) {
        Ok(res) => {
            let mut proto_counts: std::collections::BTreeMap<String, (usize, usize)> =
                std::collections::BTreeMap::new();
            let mut talkers: std::collections::BTreeMap<String, (usize, usize)> =
                std::collections::BTreeMap::new();
            let mut anomalies: std::collections::BTreeMap<String, usize> =
                std::collections::BTreeMap::new();
            let mut snis: std::collections::BTreeSet<String> = std::collections::BTreeSet::new();
            let mut total_bytes: usize = 0;

            for pkt in &res.packets {
                total_bytes += pkt.length;
                let e = proto_counts.entry(pkt.protocol.clone()).or_insert((0, 0));
                e.0 += 1;
                e.1 += pkt.length;
                for ep in [&pkt.src, &pkt.dst] {
                    if !ep.is_empty() && ep != "—" {
                        let t = talkers.entry(ep.clone()).or_insert((0, 0));
                        t.0 += 1;
                        t.1 += pkt.length;
                    }
                }
                if let Some(ref ex) = pkt.expert {
                    *anomalies.entry(ex.clone()).or_insert(0) += 1;
                }
                if let Some(ref sni) = pkt.tls_sni {
                    snis.insert(sni.clone());
                }
            }

            if p.mode == OutputMode::Json || p.mode == OutputMode::Jsonl {
                #[derive(Serialize)]
                #[serde(rename_all = "camelCase")]
                struct InspectSummary {
                    source: String,
                    format: String,
                    total_packets: usize,
                    total_bytes: usize,
                    truncated: bool,
                    anomalies: std::collections::BTreeMap<String, usize>,
                    protocols: std::collections::BTreeMap<String, (usize, usize)>,
                    tls_snis: Vec<String>,
                }
                let out = InspectSummary {
                    source: path.clone(),
                    format: res.format,
                    total_packets: res.total_buffered,
                    total_bytes,
                    truncated: res.truncated,
                    anomalies,
                    protocols: proto_counts,
                    tls_snis: snis.into_iter().take(20).collect(),
                };
                p.print_json(&out);
            } else {
                p.header(&format!("离线抓包专家体检 -> {path}"));
                let anom_total: usize = anomalies.values().sum();
                p.print_kv(&[
                    ("格式", res.format.to_uppercase()),
                    ("总数据包", format!("{} 包 ({} bytes)", res.total_buffered, total_bytes)),
                    (
                        "异常包统计",
                        if anom_total == 0 {
                            p.green("0 异常（链路健康）")
                        } else {
                            let detail: Vec<String> = anomalies
                                .iter()
                                .map(|(k, v)| format!("{k}={v}"))
                                .collect();
                            p.red(&format!("{anom_total} 包 ({})", detail.join(", ")))
                        },
                    ),
                    (
                        "TLS SNI 域名",
                        if snis.is_empty() {
                            "-".into()
                        } else {
                            snis.iter().take(8).cloned().collect::<Vec<_>>().join(", ")
                        },
                    ),
                ]);

                let mut proto_vec: Vec<(String, usize, usize)> = proto_counts
                    .into_iter()
                    .map(|(k, (c, b))| (k, c, b))
                    .collect();
                proto_vec.sort_by_key(|item| std::cmp::Reverse(item.1));
                let p_rows: Vec<Vec<String>> = proto_vec
                    .into_iter()
                    .take(10)
                    .map(|(k, c, b)| {
                        let pct = if res.total_buffered > 0 {
                            (c as f64 / res.total_buffered as f64) * 100.0
                        } else {
                            0.0
                        };
                        vec![k, c.to_string(), format!("{pct:.1}%"), format!("{b} B")]
                    })
                    .collect();
                println!("\n协议分布 Top 10：");
                p.print_table(&["协议", "包数", "占比", "字节"], &p_rows);

                let mut talker_vec: Vec<(String, usize, usize)> = talkers
                    .into_iter()
                    .map(|(k, (c, b))| (k, c, b))
                    .collect();
                talker_vec.sort_by_key(|item| std::cmp::Reverse(item.2));
                let t_rows: Vec<Vec<String>> = talker_vec
                    .into_iter()
                    .take(8)
                    .map(|(k, c, b)| vec![k, c.to_string(), format!("{b} B")])
                    .collect();
                println!("\nTop 通信端点：");
                p.print_table(&["端点 IP / MAC", "参与包数", "累计字节"], &t_rows);
            }
            EXIT_OK
        }
        Err(e) => {
            eprintln!("错误：{e}");
            EXIT_BAD_ARGS
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_port_ranges_lists_and_presets() {
        let p = parse_ports_spec("80,443,8000-8002,80").unwrap();
        assert_eq!(p, vec![80, 443, 8000, 8001, 8002]);
        assert!(parse_ports_spec("top").unwrap().len() >= 30);
        assert_eq!(parse_ports_spec("web").unwrap(), vec![80, 443, 8000, 8080, 8443, 8888, 9000]);
        assert!(parse_ports_spec("0").is_err());
        assert!(parse_ports_spec("100-50").is_err());
    }

    #[test]
    fn parses_proxy_specs_cleanly() {
        assert_eq!(
            parse_proxy_spec("socks5://127.0.0.1:7890").unwrap(),
            ("socks5".to_string(), Some("127.0.0.1".to_string()), Some(7890))
        );
        assert_eq!(
            parse_proxy_spec("system").unwrap(),
            ("system".to_string(), None, None)
        );
        assert!(parse_proxy_spec("127.0.0.1:7890").is_err());
    }
}

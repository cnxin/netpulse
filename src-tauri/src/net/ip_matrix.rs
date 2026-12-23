use std::collections::{HashMap, HashSet};
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use serde::Serialize;
use tauri::ipc::Channel;
use tokio::net::TcpStream;
use tokio::sync::Semaphore;

use super::parse_ipv4_cidr;
use super::sysinfo::read_arp_table_map;

static MATRIX_SESSION_SEQ: AtomicU64 = AtomicU64::new(0);
static MATRIX_CANCEL_FLAG: AtomicBool = AtomicBool::new(false);

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct IpMatrixTarget {
    pub ip: String,
    pub label: String,
    pub group: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct IpMatrixEntry {
    pub ip: String,
    pub label: String,
    pub group: String,
    pub online: bool,
    pub rtt_ms: Option<f64>,
    pub mac: Option<String>,
    pub open_ports: Vec<u16>,
    pub source: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct IpMatrixResult {
    pub total: usize,
    pub online_count: usize,
    pub truncated: bool,
    pub cancelled: bool,
    pub cidr24_prefix: Option<String>,
    pub elapsed_ms: u64,
    pub entries: Vec<IpMatrixEntry>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "event", content = "data", rename_all = "camelCase")]
pub enum IpMatrixEvent {
    #[serde(rename_all = "camelCase")]
    Progress {
        completed: usize,
        total: usize,
        online_count: usize,
    },
    #[serde(rename_all = "camelCase")]
    Done {
        completed: usize,
        total: usize,
        online_count: usize,
        cancelled: bool,
        elapsed_ms: u64,
    },
}

#[derive(Debug, Clone)]
pub struct ParsedMatrixTargets {
    pub targets: Vec<IpMatrixTarget>,
    pub truncated: bool,
    pub cidr24_prefix: Option<String>,
}

fn is_matrix_cancelled(session_id: u64) -> bool {
    MATRIX_CANCEL_FLAG.load(Ordering::SeqCst)
        || MATRIX_SESSION_SEQ.load(Ordering::SeqCst) != session_id
}

#[tauri::command]
pub fn native_ip_matrix_cancel() {
    MATRIX_CANCEL_FLAG.store(true, Ordering::SeqCst);
}

/// Parses CIDR (`192.168.1.0/24`), IP range (`10.0.0.1-50` or `10.0.0.1-10.0.0.50`),
/// single IPv4, or CSV lines (`ip,label,group`, skipping `#` comments & headers).
pub fn parse_matrix_targets(raw: &str, max_hosts: usize) -> Result<ParsedMatrixTargets, String> {
    let text = raw.trim();
    if text.is_empty() {
        return Err("请输入 CIDR、IP 段或 CSV 资产列表".to_string());
    }

    let mut seen: HashSet<Ipv4Addr> = HashSet::new();
    let mut targets: Vec<IpMatrixTarget> = Vec::new();
    let mut truncated = false;
    let mut cidr24_prefix: Option<String> = None;

    let lines: Vec<&str> = text
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
        .collect();

    let mut push_ip = |ip: Ipv4Addr, label: &str, group: &str| -> bool {
        if targets.len() >= max_hosts {
            truncated = true;
            return false;
        }
        if seen.insert(ip) {
            targets.push(IpMatrixTarget {
                ip: ip.to_string(),
                label: label.trim().to_string(),
                group: group.trim().to_string(),
            });
        }
        true
    };

    for (idx, line) in lines.iter().enumerate() {
        let cols: Vec<&str> = line.split([',', '\t', ';']).collect();
        let head = cols.first().copied().unwrap_or("").trim();
        let label = cols.get(1).copied().unwrap_or("").trim();
        let group = cols.get(2).copied().unwrap_or("").trim();

        // Skip common CSV headers on line 0
        if idx == 0 {
            let hl = head.to_ascii_lowercase();
            if (hl == "ip" || hl == "address" || hl == "host" || head == "主机" || head == "地址")
                && head.parse::<Ipv4Addr>().is_err()
            {
                continue;
            }
        }

        let mut hit_cap = false;
        if head.contains('/') {
            if let Ok((net, prefix, hosts)) = parse_ipv4_cidr(head, max_hosts) {
                if prefix == 24 && lines.len() == 1 {
                    let o = net.octets();
                    cidr24_prefix = Some(format!("{}.{}.{}", o[0], o[1], o[2]));
                }
                for ip in hosts {
                    if !push_ip(ip, label, group) {
                        hit_cap = true;
                        break;
                    }
                }
            }
        } else if let Some((a_str, b_str)) = head.split_once('-') {
            if let Ok(start_ip) = a_str.trim().parse::<Ipv4Addr>() {
                let end_ip = b_str.trim().parse::<Ipv4Addr>().ok().or_else(|| {
                    b_str.trim().parse::<u8>().ok().map(|last_oct| {
                        let o = start_ip.octets();
                        Ipv4Addr::new(o[0], o[1], o[2], last_oct)
                    })
                });
                if let Some(end_ip) = end_ip {
                    let s = u32::from(start_ip);
                    let e = u32::from(end_ip);
                    if e >= s {
                        for addr in s..=e {
                            if !push_ip(Ipv4Addr::from(addr), label, group) {
                                hit_cap = true;
                                break;
                            }
                        }
                    }
                }
            }
        } else if let Ok(ip) = head.parse::<Ipv4Addr>() {
            if !push_ip(ip, label, group) {
                hit_cap = true;
            }
        }

        if hit_cap {
            break;
        }
    }

    if targets.is_empty() {
        return Err(
            "未能解析出有效 IPv4 地址（支持如 192.168.1.0/24、10.0.0.1-50 或 CSV 行 ip,名称,分组）"
                .to_string(),
        );
    }

    Ok(ParsedMatrixTargets {
        targets,
        truncated,
        cidr24_prefix,
    })
}

#[tauri::command]
pub async fn native_ip_matrix_scan(
    raw_spec: String,
    ports: Vec<u16>,
    timeout_ms: Option<u64>,
    concurrency: Option<usize>,
    on_event: Channel<IpMatrixEvent>,
) -> Result<IpMatrixResult, String> {
    let parsed = parse_matrix_targets(&raw_spec, 1024)?;
    let mut clean_ports: Vec<u16> = ports.into_iter().filter(|&p| p > 0).collect();
    clean_ports.sort_unstable();
    clean_ports.dedup();
    if clean_ports.is_empty() {
        clean_ports = vec![22, 80, 443, 445, 3389];
    }
    if clean_ports.len() > 24 {
        clean_ports.truncate(24);
    }

    let timeout = Duration::from_millis(timeout_ms.unwrap_or(500).clamp(150, 3000));
    let conc = concurrency.unwrap_or(64).clamp(1, 192);
    let started = Instant::now();

    let session_id = MATRIX_SESSION_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
    MATRIX_CANCEL_FLAG.store(false, Ordering::SeqCst);

    let total = parsed.targets.len();
    let _ = on_event.send(IpMatrixEvent::Progress {
        completed: 0,
        total,
        online_count: 0,
    });

    let sem = Arc::new(Semaphore::new(conc));
    let ports_arc = Arc::new(clean_ports);
    let completed_ctr = Arc::new(AtomicU64::new(0));
    let online_ctr = Arc::new(AtomicU64::new(0));

    let mut handles = Vec::with_capacity(total);
    for (idx, target) in parsed.targets.iter().enumerate() {
        let ip: Ipv4Addr = target
            .ip
            .parse()
            .map_err(|_| format!("无效 IP：{}", target.ip))?;
        let sem = Arc::clone(&sem);
        let ports_c = Arc::clone(&ports_arc);
        let completed_c = Arc::clone(&completed_ctr);
        let online_c = Arc::clone(&online_ctr);
        let event_ch = on_event.clone();

        handles.push(tokio::spawn(async move {
            let Ok(_permit) = sem.acquire_owned().await else {
                return (idx, false, None, Vec::new(), false);
            };
            if is_matrix_cancelled(session_id) {
                return (idx, false, None, Vec::new(), false);
            }

            let mut open = Vec::new();
            let mut best_rtt: Option<f64> = None;
            let mut rst_alive = false;

            for &port in ports_c.iter() {
                if is_matrix_cancelled(session_id) {
                    break;
                }
                let addr = SocketAddr::new(IpAddr::V4(ip), port);
                let t0 = Instant::now();
                match tokio::time::timeout(timeout, TcpStream::connect(addr)).await {
                    Ok(Ok(_)) => {
                        let ms = (t0.elapsed().as_secs_f64() * 1000.0 * 100.0).round() / 100.0;
                        best_rtt = Some(best_rtt.map_or(ms, |b| b.min(ms)));
                        open.push(port);
                    }
                    Ok(Err(e)) if e.kind() == std::io::ErrorKind::ConnectionRefused => {
                        let ms = (t0.elapsed().as_secs_f64() * 1000.0 * 100.0).round() / 100.0;
                        best_rtt = Some(best_rtt.map_or(ms, |b| b.min(ms)));
                        rst_alive = true;
                    }
                    _ => {}
                }
            }

            let alive = !open.is_empty() || rst_alive;
            if alive {
                online_c.fetch_add(1, Ordering::Relaxed);
            }
            let done_now = completed_c.fetch_add(1, Ordering::Relaxed) as usize + 1;
            if done_now == total || done_now % 8 == 0 {
                let _ = event_ch.send(IpMatrixEvent::Progress {
                    completed: done_now,
                    total,
                    online_count: online_c.load(Ordering::Relaxed) as usize,
                });
            }
            (idx, alive, best_rtt, open, rst_alive)
        }));
    }

    let mut probed: HashMap<usize, (bool, Option<f64>, Vec<u16>)> = HashMap::with_capacity(total);
    for h in handles {
        if let Ok((idx, alive, rtt, open, _)) = h.await {
            probed.insert(idx, (alive, rtt, open));
        }
    }

    let cancelled = is_matrix_cancelled(session_id);
    let arp_map = read_arp_table_map().await;

    let mut entries = Vec::with_capacity(total);
    let mut online_count = 0usize;

    for (idx, t) in parsed.targets.into_iter().enumerate() {
        let arp_mac = arp_map.get(&t.ip).cloned();
        let (tcp_alive, rtt_ms, open_ports) = probed
            .remove(&idx)
            .unwrap_or((false, None, Vec::new()));
        let online = tcp_alive || arp_mac.is_some();
        if online {
            online_count += 1;
        }
        let source = match (tcp_alive, arp_mac.is_some()) {
            (true, true) => "TCP + ARP",
            (true, false) => "TCP 探测",
            (false, true) => "ARP 邻居表",
            (false, false) => "离线",
        }
        .to_string();

        entries.push(IpMatrixEntry {
            ip: t.ip,
            label: t.label,
            group: t.group,
            online,
            rtt_ms,
            mac: arp_mac,
            open_ports,
            source,
        });
    }

    let elapsed_ms = started.elapsed().as_millis() as u64;
    let _ = on_event.send(IpMatrixEvent::Done {
        completed: total,
        total,
        online_count,
        cancelled,
        elapsed_ms,
    });

    Ok(IpMatrixResult {
        total,
        online_count,
        truncated: parsed.truncated,
        cancelled,
        cidr24_prefix: parsed.cidr24_prefix,
        elapsed_ms,
        entries,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_cidr_range_and_csv_targets() {
        let r1 = parse_matrix_targets("192.168.10.0/24", 1024).unwrap();
        assert_eq!(r1.targets.len(), 254);
        assert_eq!(r1.cidr24_prefix.as_deref(), Some("192.168.10"));

        let r2 = parse_matrix_targets("10.0.0.1-5", 1024).unwrap();
        assert_eq!(r2.targets.len(), 5);
        assert_eq!(r2.targets[0].ip, "10.0.0.1");
        assert_eq!(r2.targets[4].ip, "10.0.0.5");

        let csv = "# comment\nip,label,group\n10.0.0.1,核心交换机,机房A\n10.0.0.2,防火墙,边界\n";
        let r3 = parse_matrix_targets(csv, 1024).unwrap();
        assert_eq!(r3.targets.len(), 2);
        assert_eq!(r3.targets[0].label, "核心交换机");
        assert_eq!(r3.targets[1].group, "边界");
    }
}

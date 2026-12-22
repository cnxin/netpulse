use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::Arc;
use std::time::{Duration, Instant};

use serde::Serialize;
use tokio::io::AsyncReadExt;
use tokio::net::{lookup_host, TcpStream};
use tokio::sync::Semaphore;

use super::sysinfo::read_arp_table_map;
use super::{parse_ipv4_cidr, validate_host};

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OpenPortEntry {
    pub port: u16,
    pub service: String,
    pub rtt_ms: f64,
    pub banner: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PortScanResult {
    pub host: String,
    pub resolved_ip: String,
    pub scanned_count: usize,
    pub open_ports: Vec<OpenPortEntry>,
    pub elapsed_ms: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LanHostEntry {
    pub ip: String,
    pub mac: Option<String>,
    pub rtt_ms: Option<f64>,
    pub open_ports: Vec<u16>,
    pub source: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LanScanResult {
    pub cidr: String,
    pub scanned_count: usize,
    pub hosts: Vec<LanHostEntry>,
    pub elapsed_ms: u64,
}

pub fn well_known_service(port: u16) -> &'static str {
    match port {
        21 => "FTP",
        22 => "SSH",
        23 => "Telnet",
        25 => "SMTP",
        53 => "DNS",
        80 => "HTTP",
        110 => "POP3",
        123 => "NTP",
        135 => "MSRPC",
        139 => "NetBIOS",
        143 => "IMAP",
        161 => "SNMP",
        389 => "LDAP",
        443 => "HTTPS",
        445 => "SMB",
        465 => "SMTPS",
        514 => "Syslog",
        587 => "Submission",
        636 => "LDAPS",
        853 => "DoT",
        1433 => "MSSQL",
        1521 => "Oracle",
        1883 => "MQTT",
        2375 => "Docker",
        3306 => "MySQL",
        3389 => "RDP",
        5432 => "PostgreSQL",
        5900 => "VNC",
        6379 => "Redis",
        6443 => "Kubernetes",
        7890 => "Proxy",
        8000 | 8080 | 8888 => "HTTP-Alt",
        8443 => "HTTPS-Alt",
        9000 => "App/MinIO",
        9090 => "Prometheus",
        9200 => "Elasticsearch",
        27017 => "MongoDB",
        _ => "Unknown",
    }
}

fn sanitize_banner(raw: &[u8]) -> Option<String> {
    let text: String = raw
        .iter()
        .take(120)
        .filter(|&&b| b == b'\t' || (0x20..=0x7E).contains(&b))
        .map(|&b| b as char)
        .collect();
    let trimmed = text.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed.to_string())
    }
}

#[tauri::command]
pub async fn native_port_scan(
    host: String,
    ports: Vec<u16>,
    timeout_ms: Option<u64>,
    concurrency: Option<usize>,
) -> Result<PortScanResult, String> {
    let clean_host = validate_host(&host)?;
    let mut unique_ports: Vec<u16> = ports.into_iter().filter(|&p| p > 0).collect();
    unique_ports.sort_unstable();
    unique_ports.dedup();
    if unique_ports.is_empty() {
        return Err("请至少提供一个有效端口（1–65535）".to_string());
    }
    if unique_ports.len() > 2048 {
        return Err("单次端口扫描上限为 2048 个端口".to_string());
    }

    let timeout = Duration::from_millis(timeout_ms.unwrap_or(800).clamp(150, 5000));
    let conc = concurrency.unwrap_or(96).clamp(1, 256);
    let started = Instant::now();

    let lookup_target = if clean_host.contains(':') && !clean_host.starts_with('[') {
        format!("[{clean_host}]:80")
    } else {
        format!("{clean_host}:80")
    };
    let resolved_ip: IpAddr = tokio::time::timeout(Duration::from_secs(5), lookup_host(&lookup_target))
        .await
        .map_err(|_| "DNS 解析超时".to_string())?
        .map_err(|e| format!("DNS 解析失败：{e}"))?
        .next()
        .ok_or_else(|| "未解析到目标 IP".to_string())?
        .ip();

    let sem = Arc::new(Semaphore::new(conc));
    let mut handles = Vec::with_capacity(unique_ports.len());
    for port in &unique_ports {
        let port = *port;
        let sem = Arc::clone(&sem);
        handles.push(tokio::spawn(async move {
            let _permit = sem.acquire_owned().await.ok()?;
            let addr = SocketAddr::new(resolved_ip, port);
            let t0 = Instant::now();
            let mut stream = tokio::time::timeout(timeout, TcpStream::connect(addr))
                .await
                .ok()?
                .ok()?;
            let rtt_ms = (t0.elapsed().as_secs_f64() * 1000.0 * 100.0).round() / 100.0;

            // Lightweight passive banner grab (SSH, FTP, SMTP, MySQL, etc.)
            let mut buf = [0u8; 128];
            let banner = match tokio::time::timeout(Duration::from_millis(260), stream.read(&mut buf)).await {
                Ok(Ok(n)) if n > 0 => sanitize_banner(&buf[..n]),
                _ => None,
            };
            Some(OpenPortEntry {
                port,
                service: well_known_service(port).to_string(),
                rtt_ms,
                banner,
            })
        }));
    }

    let mut open_ports = Vec::new();
    for h in handles {
        if let Ok(Some(entry)) = h.await {
            open_ports.push(entry);
        }
    }
    open_ports.sort_by_key(|e| e.port);

    Ok(PortScanResult {
        host: clean_host,
        resolved_ip: resolved_ip.to_string(),
        scanned_count: unique_ports.len(),
        open_ports,
        elapsed_ms: started.elapsed().as_millis() as u64,
    })
}

#[tauri::command]
pub async fn native_lan_scan(
    cidr: String,
    timeout_ms: Option<u64>,
    concurrency: Option<usize>,
) -> Result<LanScanResult, String> {
    let (net, prefix, hosts) = parse_ipv4_cidr(&cidr, 1024)?;
    let timeout = Duration::from_millis(timeout_ms.unwrap_or(350).clamp(120, 2000));
    let conc = concurrency.unwrap_or(96).clamp(1, 256);
    let started = Instant::now();

    let probe_ports: &[u16] = &[80, 443, 22, 445, 135, 53, 3389, 8080];
    let sem = Arc::new(Semaphore::new(conc));
    let mut handles = Vec::with_capacity(hosts.len());

    for ip in &hosts {
        let ip = *ip;
        let sem = Arc::clone(&sem);
        handles.push(tokio::spawn(async move {
            let _permit = sem.acquire_owned().await.ok()?;
            let mut open = Vec::new();
            let mut best_rtt: Option<f64> = None;
            let mut refused_alive = false;

            for &port in probe_ports {
                let addr = SocketAddr::new(IpAddr::V4(ip), port);
                let t0 = Instant::now();
                match tokio::time::timeout(timeout, TcpStream::connect(addr)).await {
                    Ok(Ok(_)) => {
                        let ms = (t0.elapsed().as_secs_f64() * 1000.0 * 100.0).round() / 100.0;
                        best_rtt = Some(best_rtt.map_or(ms, |b| b.min(ms)));
                        open.push(port);
                    }
                    Ok(Err(e)) if e.kind() == std::io::ErrorKind::ConnectionRefused => {
                        // TCP RST proves host stack is alive on the LAN!
                        let ms = (t0.elapsed().as_secs_f64() * 1000.0 * 100.0).round() / 100.0;
                        best_rtt = Some(best_rtt.map_or(ms, |b| b.min(ms)));
                        refused_alive = true;
                    }
                    _ => {}
                }
            }
            if !open.is_empty() || refused_alive {
                Some((ip, best_rtt, open))
            } else {
                None
            }
        }));
    }

    let mut probed: HashMap<Ipv4Addr, (Option<f64>, Vec<u16>)> = HashMap::new();
    for h in handles {
        if let Ok(Some((ip, rtt, ports))) = h.await {
            probed.insert(ip, (rtt, ports));
        }
    }

    // Merge OS ARP neighbor table (which was also refreshed by our TCP probes!)
    let arp_map = read_arp_table_map().await;
    let mut results = Vec::new();
    for ip in &hosts {
        let ip_str = ip.to_string();
        let arp_mac = arp_map.get(&ip_str).cloned();
        let probe = probed.remove(ip);
        if arp_mac.is_some() || probe.is_some() {
            let (rtt_ms, open_ports, source) = match (probe, &arp_mac) {
                (Some((r, p)), Some(_)) => (r, p, "TCP + ARP".to_string()),
                (Some((r, p)), None) => (r, p, "TCP 探测".to_string()),
                (None, Some(_)) => (None, Vec::new(), "ARP 邻居表".to_string()),
                (None, None) => unreachable!(),
            };
            results.push(LanHostEntry {
                ip: ip_str,
                mac: arp_mac,
                rtt_ms,
                open_ports,
                source,
            });
        }
    }

    Ok(LanScanResult {
        cidr: format!("{net}/{prefix}"),
        scanned_count: hosts.len(),
        hosts: results,
        elapsed_ms: started.elapsed().as_millis() as u64,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::net::TcpListener;

    #[tokio::test]
    async fn scans_loopback_open_port_cleanly() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let open_port = listener.local_addr().unwrap().port();
        let server = tokio::spawn(async move {
            let _ = listener.accept().await;
        });

        let res = native_port_scan(
            "127.0.0.1".to_string(),
            vec![open_port],
            Some(1000),
            Some(8),
        )
        .await
        .unwrap();
        assert_eq!(res.resolved_ip, "127.0.0.1");
        assert_eq!(res.open_ports.len(), 1);
        assert_eq!(res.open_ports[0].port, open_port);
        server.abort();
    }
}

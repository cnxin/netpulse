use std::collections::HashMap;
use std::time::Duration;

use serde::Serialize;
use tokio::process::Command;

use super::{configure_hidden_command, decode_os_bytes};

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RouteRow {
    pub destination: String,
    pub gateway: String,
    pub netmask: String,
    pub interface: String,
    pub flags_or_metric: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ListeningPortRow {
    pub proto: String,
    pub local_addr: String,
    pub port: u16,
    pub state: String,
    pub pid: Option<u32>,
    pub process_name: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ActiveConnectionRow {
    pub proto: String,
    pub local_addr: String,
    pub local_port: u16,
    pub remote_addr: String,
    pub remote_port: u16,
    pub state: String,
    pub pid: Option<u32>,
    pub process_name: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RoutesAndPortsResult {
    pub os: String,
    pub routes: Vec<RouteRow>,
    pub listening_ports: Vec<ListeningPortRow>,
    pub active_connections: Vec<ActiveConnectionRow>,
}

#[allow(dead_code)]
async fn run_cmd(program: &str, args: &[&str]) -> Option<String> {
    let mut cmd = Command::new(program);
    cmd.args(args);
    configure_hidden_command(&mut cmd);
    let out = tokio::time::timeout(Duration::from_secs(5), cmd.output())
        .await
        .ok()?
        .ok()?;
    Some(decode_os_bytes(&out.stdout))
}

/// Parses `netstat -rn -f inet` (macOS) routing table output.
pub fn parse_macos_routes(raw: &str) -> Vec<RouteRow> {
    let mut rows = Vec::new();
    let mut in_table = false;
    for line in raw.lines() {
        let t = line.trim();
        if t.starts_with("Destination") {
            in_table = true;
            continue;
        }
        if !in_table || t.is_empty() {
            continue;
        }
        if t.starts_with("Internet6") {
            break;
        }
        let cols: Vec<&str> = t.split_whitespace().collect();
        if cols.len() >= 4 {
            rows.push(RouteRow {
                destination: cols[0].to_string(),
                gateway: cols[1].to_string(),
                netmask: "—".to_string(),
                interface: cols[3].to_string(),
                flags_or_metric: cols[2].to_string(),
            });
        }
    }
    rows
}

/// Parses Windows `route print -4` active IPv4 routes.
pub fn parse_windows_routes(raw: &str) -> Vec<RouteRow> {
    let mut rows = Vec::new();
    for line in raw.lines() {
        let cols: Vec<&str> = line.split_whitespace().collect();
        if cols.len() >= 5
            && cols[0].parse::<std::net::Ipv4Addr>().is_ok()
            && cols[1].parse::<std::net::Ipv4Addr>().is_ok()
        {
            let raw_gw = cols[2];
            let gateway = if raw_gw == "在链路上"
                || raw_gw.eq_ignore_ascii_case("On-link")
                || raw_gw.contains('\u{FFFD}')
            {
                "在链路上 (直连)".to_string()
            } else {
                raw_gw.to_string()
            };
            rows.push(RouteRow {
                destination: cols[0].to_string(),
                netmask: cols[1].to_string(),
                gateway,
                interface: cols[3].to_string(),
                flags_or_metric: cols[4].to_string(),
            });
        }
    }
    rows
}

/// Parses Linux `ip route show` lines.
pub fn parse_linux_routes(raw: &str) -> Vec<RouteRow> {
    let mut rows = Vec::new();
    for line in raw.lines() {
        let cols: Vec<&str> = line.split_whitespace().collect();
        if cols.is_empty() {
            continue;
        }
        let destination = cols[0].to_string();
        let mut gateway = "直连 (on-link)".to_string();
        let mut iface = "—".to_string();
        let mut metric = "—".to_string();
        let mut i = 1;
        while i + 1 < cols.len() {
            match cols[i] {
                "via" => {
                    gateway = cols[i + 1].to_string();
                    i += 2;
                }
                "dev" => {
                    iface = cols[i + 1].to_string();
                    i += 2;
                }
                "metric" => {
                    metric = cols[i + 1].to_string();
                    i += 2;
                }
                _ => i += 1,
            }
        }
        rows.push(RouteRow {
            destination,
            gateway,
            netmask: "CIDR".to_string(),
            interface: iface,
            flags_or_metric: metric,
        });
    }
    rows
}

fn split_host_port(addr: &str) -> Option<(String, u16)> {
    let idx = addr.rfind(':')?;
    let port = addr[idx + 1..].parse::<u16>().ok()?;
    let host = addr[..idx].trim_matches(['[', ']']).to_string();
    Some((host, port))
}

/// Parses Windows `tasklist /FO CSV /NH` into `PID -> Image Name`.
pub fn parse_windows_tasklist(raw: &str) -> HashMap<u32, String> {
    let mut map = HashMap::new();
    for line in raw.lines() {
        let trimmed = line.trim();
        if !trimmed.starts_with('"') {
            continue;
        }
        let fields: Vec<&str> = trimmed.split("\",\"").collect();
        if fields.len() >= 2 {
            let name = fields[0].trim_matches('"').to_string();
            if let Ok(pid) = fields[1].trim_matches('"').parse::<u32>() {
                map.insert(pid, name);
            }
        }
    }
    map
}

/// Parses Windows `netstat -ano` listening TCP/UDP rows.
pub fn parse_windows_netstat(raw: &str, pid_map: &HashMap<u32, String>) -> Vec<ListeningPortRow> {
    let mut rows = Vec::new();
    for line in raw.lines() {
        let cols: Vec<&str> = line.split_whitespace().collect();
        if cols.len() < 4 {
            continue;
        }
        let proto = cols[0].to_ascii_uppercase();
        if proto == "TCP" && cols.len() >= 5 {
            let state = cols[3].to_ascii_uppercase();
            if state != "LISTENING" {
                continue;
            }
            if let Some((local_addr, port)) = split_host_port(cols[1]) {
                let pid = cols[4].parse::<u32>().ok();
                let process_name = pid
                    .and_then(|p| pid_map.get(&p).cloned())
                    .unwrap_or_else(|| "—".to_string());
                rows.push(ListeningPortRow {
                    proto,
                    local_addr,
                    port,
                    state,
                    pid,
                    process_name,
                });
            }
        } else if proto == "UDP" {
            if let Some((local_addr, port)) = split_host_port(cols[1]) {
                let pid = cols[3].parse::<u32>().ok();
                let process_name = pid
                    .and_then(|p| pid_map.get(&p).cloned())
                    .unwrap_or_else(|| "—".to_string());
                rows.push(ListeningPortRow {
                    proto,
                    local_addr,
                    port,
                    state: "BOUND".to_string(),
                    pid,
                    process_name,
                });
            }
        }
    }
    rows.sort_by_key(|r| (r.port, r.proto.clone()));
    rows
}

/// Parses macOS `lsof -nP -iTCP -sTCP:LISTEN` output.
pub fn parse_macos_lsof(raw: &str) -> Vec<ListeningPortRow> {
    let mut rows = Vec::new();
    for line in raw.lines().skip(1) {
        let cols: Vec<&str> = line.split_whitespace().collect();
        if cols.len() < 9 {
            continue;
        }
        let proc_name = cols[0].to_string();
        let pid = cols[1].parse::<u32>().ok();
        let proto = cols[7].to_ascii_uppercase();
        let name_field = cols[8];
        if let Some((local_addr, port)) = split_host_port(name_field) {
            rows.push(ListeningPortRow {
                proto,
                local_addr,
                port,
                state: "LISTEN".to_string(),
                pid,
                process_name: proc_name,
            });
        }
    }
    rows.sort_by_key(|r| (r.port, r.pid.unwrap_or(0)));
    rows.dedup_by(|a, b| a.proto == b.proto && a.port == b.port && a.local_addr == b.local_addr && a.pid == b.pid);
    rows
}

/// Parses Linux `ss -tulnp` output.
pub fn parse_linux_ss(raw: &str) -> Vec<ListeningPortRow> {
    let mut rows = Vec::new();
    for line in raw.lines().skip(1) {
        let cols: Vec<&str> = line.split_whitespace().collect();
        if cols.len() < 5 {
            continue;
        }
        let proto = cols[0].to_ascii_uppercase();
        let state = cols[1].to_ascii_uppercase();
        if let Some((local_addr, port)) = split_host_port(cols[4]) {
            let proc_col = cols.get(6).copied().unwrap_or("");
            let process_name = proc_col
                .split('"')
                .nth(1)
                .unwrap_or("—")
                .to_string();
            let pid = proc_col
                .find("pid=")
                .and_then(|i| {
                    let s: String = proc_col[i + 4..]
                        .chars()
                        .take_while(|c| c.is_ascii_digit())
                        .collect();
                    s.parse::<u32>().ok()
                });
            rows.push(ListeningPortRow {
                proto,
                local_addr,
                port,
                state,
                pid,
                process_name,
            });
        }
    }
    rows.sort_by_key(|r| (r.port, r.proto.clone()));
    rows
}

async fn read_routes() -> Vec<RouteRow> {
    #[cfg(target_os = "macos")]
    {
        return run_cmd("/usr/sbin/netstat", &["-rn", "-f", "inet"])
            .await
            .map(|s| parse_macos_routes(&s))
            .unwrap_or_default();
    }
    #[cfg(target_os = "windows")]
    {
        return run_cmd("route", &["print", "-4"])
            .await
            .map(|s| parse_windows_routes(&s))
            .unwrap_or_default();
    }
    #[cfg(target_os = "linux")]
    {
        return run_cmd("ip", &["route", "show"])
            .await
            .map(|s| parse_linux_routes(&s))
            .unwrap_or_default();
    }
    #[allow(unreachable_code)]
    Vec::new()
}

fn state_sort_rank(state: &str) -> u8 {
    match state {
        "ESTABLISHED" | "ESTAB" => 0,
        "CLOSE_WAIT" | "CLOSE-WAIT" => 1,
        "SYN_SENT" | "SYN-SENT" | "SYN_RECV" | "SYN-RECV" => 2,
        "FIN_WAIT_1" | "FIN-WAIT-1" | "FIN_WAIT_2" | "FIN-WAIT-2" | "LAST_ACK" | "LAST-ACK" => 3,
        "TIME_WAIT" | "TIME-WAIT" => 4,
        _ => 5,
    }
}

fn normalize_tcp_state(raw: &str) -> String {
    match raw.trim().trim_matches(['(', ')']).to_ascii_uppercase().as_str() {
        "ESTAB" => "ESTABLISHED".to_string(),
        "TIME-WAIT" => "TIME_WAIT".to_string(),
        "CLOSE-WAIT" => "CLOSE_WAIT".to_string(),
        "SYN-SENT" => "SYN_SENT".to_string(),
        "SYN-RECV" => "SYN_RECV".to_string(),
        "FIN-WAIT-1" => "FIN_WAIT_1".to_string(),
        "FIN-WAIT-2" => "FIN_WAIT_2".to_string(),
        "LAST-ACK" => "LAST_ACK".to_string(),
        other => other.to_string(),
    }
}

/// Parses active (non-listening) TCP connections from Windows `netstat -ano`.
pub fn parse_windows_active_connections(
    raw: &str,
    pid_map: &HashMap<u32, String>,
) -> Vec<ActiveConnectionRow> {
    let mut rows = Vec::new();
    for line in raw.lines() {
        let cols: Vec<&str> = line.split_whitespace().collect();
        if cols.len() < 5 {
            continue;
        }
        let proto = cols[0].to_ascii_uppercase();
        if proto != "TCP" {
            continue;
        }
        let state = normalize_tcp_state(cols[3]);
        if state == "LISTENING" || state == "LISTEN" {
            continue;
        }
        let (Some((local_addr, local_port)), Some((remote_addr, remote_port))) =
            (split_host_port(cols[1]), split_host_port(cols[2]))
        else {
            continue;
        };
        let pid = cols[4].parse::<u32>().ok();
        let process_name = pid
            .and_then(|p| pid_map.get(&p).cloned())
            .unwrap_or_else(|| "—".to_string());
        rows.push(ActiveConnectionRow {
            proto,
            local_addr,
            local_port,
            remote_addr,
            remote_port,
            state,
            pid,
            process_name,
        });
    }
    rows.sort_by(|a, b| {
        state_sort_rank(&a.state)
            .cmp(&state_sort_rank(&b.state))
            .then_with(|| a.process_name.cmp(&b.process_name))
            .then_with(|| a.remote_port.cmp(&b.remote_port))
    });
    rows.truncate(1000);
    rows
}

/// Parses active (non-LISTEN) TCP connections from macOS `lsof -nP -iTCP`.
pub fn parse_macos_lsof_connections(raw: &str) -> Vec<ActiveConnectionRow> {
    let mut rows = Vec::new();
    for line in raw.lines().skip(1) {
        let cols: Vec<&str> = line.split_whitespace().collect();
        if cols.len() < 9 {
            continue;
        }
        let proc_name = cols[0].to_string();
        let pid = cols[1].parse::<u32>().ok();
        let proto = cols[7].to_ascii_uppercase();
        let name_field = cols[8];
        let Some((left, right)) = name_field.split_once("->") else {
            continue;
        };
        let (Some((local_addr, local_port)), Some((remote_addr, remote_port))) =
            (split_host_port(left), split_host_port(right))
        else {
            continue;
        };
        let state = cols
            .get(9)
            .map(|s| normalize_tcp_state(s))
            .unwrap_or_else(|| "ESTABLISHED".to_string());
        if state == "LISTEN" {
            continue;
        }
        rows.push(ActiveConnectionRow {
            proto,
            local_addr,
            local_port,
            remote_addr,
            remote_port,
            state,
            pid,
            process_name: proc_name,
        });
    }
    rows.sort_by(|a, b| {
        state_sort_rank(&a.state)
            .cmp(&state_sort_rank(&b.state))
            .then_with(|| a.process_name.cmp(&b.process_name))
            .then_with(|| a.remote_port.cmp(&b.remote_port))
    });
    rows.dedup_by(|a, b| {
        a.proto == b.proto
            && a.local_addr == b.local_addr
            && a.local_port == b.local_port
            && a.remote_addr == b.remote_addr
            && a.remote_port == b.remote_port
            && a.pid == b.pid
    });
    rows.truncate(1000);
    rows
}

/// Parses active (non-LISTEN) TCP connections from Linux `ss -tunap`.
pub fn parse_linux_ss_connections(raw: &str) -> Vec<ActiveConnectionRow> {
    let mut rows = Vec::new();
    for line in raw.lines().skip(1) {
        let cols: Vec<&str> = line.split_whitespace().collect();
        if cols.len() < 6 {
            continue;
        }
        let proto = cols[0].to_ascii_uppercase();
        if proto != "TCP" {
            continue;
        }
        let state = normalize_tcp_state(cols[1]);
        if state == "LISTEN" || state == "UNCONN" {
            continue;
        }
        let (Some((local_addr, local_port)), Some((remote_addr, remote_port))) =
            (split_host_port(cols[4]), split_host_port(cols[5]))
        else {
            continue;
        };
        let proc_col = cols.get(6).copied().unwrap_or("");
        let process_name = proc_col.split('"').nth(1).unwrap_or("—").to_string();
        let pid = proc_col.find("pid=").and_then(|i| {
            let s: String = proc_col[i + 4..]
                .chars()
                .take_while(|c| c.is_ascii_digit())
                .collect();
            s.parse::<u32>().ok()
        });
        rows.push(ActiveConnectionRow {
            proto,
            local_addr,
            local_port,
            remote_addr,
            remote_port,
            state,
            pid,
            process_name,
        });
    }
    rows.sort_by(|a, b| {
        state_sort_rank(&a.state)
            .cmp(&state_sort_rank(&b.state))
            .then_with(|| a.process_name.cmp(&b.process_name))
            .then_with(|| a.remote_port.cmp(&b.remote_port))
    });
    rows.truncate(1000);
    rows
}

async fn read_ports_and_connections() -> (Vec<ListeningPortRow>, Vec<ActiveConnectionRow>) {
    #[cfg(target_os = "macos")]
    {
        if let Some(raw) = run_cmd("/usr/sbin/lsof", &["-nP", "-iTCP"]).await {
            let listen_lines: String = raw
                .lines()
                .enumerate()
                .filter(|(i, l)| *i == 0 || l.contains("(LISTEN)"))
                .map(|(_, l)| l)
                .collect::<Vec<_>>()
                .join("\n");
            return (
                parse_macos_lsof(&listen_lines),
                parse_macos_lsof_connections(&raw),
            );
        }
        return (Vec::new(), Vec::new());
    }
    #[cfg(target_os = "windows")]
    {
        let (ns, tl) = tokio::join!(
            run_cmd("netstat", &["-ano"]),
            run_cmd("tasklist", &["/FO", "CSV", "/NH"]),
        );
        let pid_map = tl.map(|s| parse_windows_tasklist(&s)).unwrap_or_default();
        if let Some(s) = ns {
            return (
                parse_windows_netstat(&s, &pid_map),
                parse_windows_active_connections(&s, &pid_map),
            );
        }
        return (Vec::new(), Vec::new());
    }
    #[cfg(target_os = "linux")]
    {
        let (listen_raw, all_raw) = tokio::join!(
            run_cmd("ss", &["-tulnp"]),
            run_cmd("ss", &["-tunap"]),
        );
        let listening = listen_raw.map(|s| parse_linux_ss(&s)).unwrap_or_default();
        let active = all_raw
            .map(|s| parse_linux_ss_connections(&s))
            .unwrap_or_default();
        return (listening, active);
    }
    #[allow(unreachable_code)]
    (Vec::new(), Vec::new())
}

pub async fn native_routes_and_ports() -> Result<RoutesAndPortsResult, String> {
    let (routes, (listening_ports, active_connections)) =
        tokio::join!(read_routes(), read_ports_and_connections());
    Ok(RoutesAndPortsResult {
        os: std::env::consts::OS.to_string(),
        routes,
        listening_ports,
        active_connections,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_cross_platform_routes_and_ports() {
        let mac_r = "Routing tables\n\nInternet:\nDestination        Gateway            Flags               Netif Expire\ndefault            192.168.1.1        UGScg                 en0       \n192.168.1/24       link#12            UCS                   en0      !\n";
        let mr = parse_macos_routes(mac_r);
        assert_eq!(mr.len(), 2);
        assert_eq!(mr[0].gateway, "192.168.1.1");

        let win_r = "          0.0.0.0          0.0.0.0      192.168.1.1     192.168.1.22     25\n        127.0.0.0        255.0.0.0            On-link         127.0.0.1    331\n";
        let wr = parse_windows_routes(win_r);
        assert_eq!(wr.len(), 2);
        assert_eq!(wr[0].gateway, "192.168.1.1");
        assert_eq!(wr[1].gateway, "在链路上 (直连)");

        let mut gbk_route = Vec::new();
        gbk_route.extend_from_slice(b"        172.31.44.0    255.255.252.0        ");
        gbk_route.extend_from_slice(b"\xd4\xda\xc1\xb4\xc2\xb7\xc9\xcf");
        gbk_route.extend_from_slice(b"     172.31.44.209    301\r\n");
        let decoded_gbk = decode_os_bytes(&gbk_route);
        let wr_cn = parse_windows_routes(&decoded_gbk);
        assert_eq!(wr_cn.len(), 1);
        assert_eq!(wr_cn[0].gateway, "在链路上 (直连)");

        let tl = "\"netpulse.exe\",\"4120\",\"Console\",\"1\",\"28,000 K\"\n";
        let pmap = parse_windows_tasklist(tl);
        assert_eq!(pmap.get(&4120).map(String::as_str), Some("netpulse.exe"));

        let ns = "  TCP    127.0.0.1:4173         0.0.0.0:0              LISTENING       4120\n";
        let wp = parse_windows_netstat(ns, &pmap);
        assert_eq!(wp.len(), 1);
        assert_eq!(wp[0].port, 4173);
        assert_eq!(wp[0].process_name, "netpulse.exe");

        let ss = "Netid State Recv-Q Send-Q Local Address:Port Peer Address:Port Process\ntcp LISTEN 0 128 0.0.0.0:22 0.0.0.0:* users:((\"sshd\",pid=812,fd=3))\ntcp ESTAB 0 0 10.0.0.5:51234 1.1.1.1:443 users:((\"curl\",pid=901,fd=4))\n";
        let lp = parse_linux_ss(ss);
        assert_eq!(lp.len(), 2);
        assert_eq!(lp[0].port, 22);
        let lc = parse_linux_ss_connections(ss);
        assert_eq!(lc.len(), 1);
        assert_eq!(lc[0].remote_addr, "1.1.1.1");
        assert_eq!(lc[0].remote_port, 443);
        assert_eq!(lc[0].state, "ESTABLISHED");
        assert_eq!(lc[0].process_name, "curl");

        let win_all = "  TCP    127.0.0.1:4173         0.0.0.0:0              LISTENING       4120\n  TCP    192.168.1.22:55100     140.82.114.4:443       ESTABLISHED     4120\n";
        let wc = parse_windows_active_connections(win_all, &pmap);
        assert_eq!(wc.len(), 1);
        assert_eq!(wc[0].remote_addr, "140.82.114.4");
        assert_eq!(wc[0].remote_port, 443);
        assert_eq!(wc[0].process_name, "netpulse.exe");

        let mac_lsof = "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\nssh 3210 user 3u IPv4 0x1 0t0 TCP 192.168.1.5:50120->10.0.0.1:22 (ESTABLISHED)\n";
        let mc = parse_macos_lsof_connections(mac_lsof);
        assert_eq!(mc.len(), 1);
        assert_eq!(mc[0].remote_addr, "10.0.0.1");
        assert_eq!(mc[0].remote_port, 22);
        assert_eq!(mc[0].process_name, "ssh");
    }
}

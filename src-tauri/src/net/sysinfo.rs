use std::collections::HashMap;
use std::time::Duration;

use serde::Serialize;
use tokio::process::Command;

use super::configure_hidden_command;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SystemProxyInfo {
    pub http_enabled: bool,
    pub http_proxy: Option<String>,
    pub https_enabled: bool,
    pub https_proxy: Option<String>,
    pub pac_enabled: bool,
    pub pac_url: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ArpRow {
    pub ip: String,
    pub mac: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalInterfaceRow {
    pub name: String,
    pub ipv4: Option<String>,
    pub ipv6: Option<String>,
    pub mac: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SystemNetInfo {
    pub os: String,
    pub arch: String,
    pub hostname: String,
    pub primary_ipv4: Option<String>,
    pub default_gateway: Option<String>,
    pub proxy: SystemProxyInfo,
    pub interfaces: Vec<LocalInterfaceRow>,
    pub arp_entries: Vec<ArpRow>,
}

#[allow(dead_code)]
async fn run_quick_cmd(program: &str, args: &[&str]) -> Option<String> {
    let mut cmd = Command::new(program);
    cmd.args(args);
    configure_hidden_command(&mut cmd);
    let out = tokio::time::timeout(Duration::from_secs(3), cmd.output())
        .await
        .ok()?
        .ok()?;
    Some(String::from_utf8_lossy(&out.stdout).to_string())
}

fn normalize_mac_str(raw: &str) -> Option<String> {
    let clean = raw.trim().replace('-', ":");
    let parts: Vec<&str> = clean.split(':').collect();
    if parts.len() != 6 {
        return None;
    }
    let mut out = Vec::with_capacity(6);
    for p in parts {
        if p.is_empty() || p.len() > 2 || !p.chars().all(|c| c.is_ascii_hexdigit()) {
            return None;
        }
        out.push(format!("{:0>2}", p.to_ascii_uppercase()));
    }
    let joined = out.join(":");
    if joined == "FF:FF:FF:FF:FF:FF" || joined == "00:00:00:00:00:00" {
        return None;
    }
    Some(joined)
}

/// Parses `arp -a` output across Windows, macOS, and Linux into `IP -> MAC`.
pub fn parse_arp_output(raw: &str) -> HashMap<String, String> {
    let mut map = HashMap::new();
    for line in raw.lines() {
        let mut found_ip: Option<String> = None;
        let mut found_mac: Option<String> = None;
        for tok in line.split_whitespace() {
            let clean = tok.trim_matches(|c| matches!(c, '(' | ')' | '[' | ']' | ','));
            if found_ip.is_none() && clean.parse::<std::net::Ipv4Addr>().is_ok() {
                found_ip = Some(clean.to_string());
            } else if found_mac.is_none() {
                if let Some(m) = normalize_mac_str(clean) {
                    found_mac = Some(m);
                }
            }
        }
        if let (Some(ip), Some(mac)) = (found_ip, found_mac) {
            map.insert(ip, mac);
        }
    }
    map
}

pub async fn read_arp_table_map() -> HashMap<String, String> {
    if cfg!(any(target_os = "ios", target_os = "android")) {
        return HashMap::new();
    }
    let out = if cfg!(target_os = "windows") {
        run_quick_cmd("arp", &["-a"]).await
    } else if cfg!(target_os = "macos") {
        run_quick_cmd("/usr/sbin/arp", &["-a"]).await
    } else {
        run_quick_cmd("arp", &["-a"]).await
    };
    out.map(|s| parse_arp_output(&s)).unwrap_or_default()
}

pub async fn read_system_proxy() -> SystemProxyInfo {
    #[cfg(target_os = "macos")]
    {
        if let Some(out) = run_quick_cmd("/usr/sbin/scutil", &["--proxy"]).await {
            let field = |k: &str| -> Option<String> {
                out.lines().find_map(|l| {
                    let (lhs, rhs) = l.split_once(':')?;
                    if lhs.trim() == k {
                        Some(rhs.trim().to_string())
                    } else {
                        None
                    }
                })
            };
            let http_on = field("HTTPEnable").as_deref() == Some("1");
            let https_on = field("HTTPSEnable").as_deref() == Some("1");
            let pac_on = field("ProxyAutoConfigEnable").as_deref() == Some("1");
            let http_p = field("HTTPProxy").map(|h| {
                format!("{h}:{}", field("HTTPPort").unwrap_or_default())
            });
            let https_p = field("HTTPSProxy").map(|h| {
                format!("{h}:{}", field("HTTPSPort").unwrap_or_default())
            });
            return SystemProxyInfo {
                http_enabled: http_on,
                http_proxy: if http_on { http_p } else { None },
                https_enabled: https_on,
                https_proxy: if https_on { https_p } else { None },
                pac_enabled: pac_on,
                pac_url: if pac_on {
                    field("ProxyAutoConfigURLString")
                } else {
                    None
                },
            };
        }
    }

    #[cfg(target_os = "windows")]
    {
        if let Some(out) = run_quick_cmd(
            "reg",
            &[
                "query",
                r"HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings",
            ],
        )
        .await
        {
            let reg_val = |key: &str| -> Option<String> {
                out.lines().find_map(|l| {
                    let parts: Vec<&str> = l.split_whitespace().collect();
                    if parts.len() >= 3 && parts[0].eq_ignore_ascii_case(key) {
                        Some(parts[2..].join(" "))
                    } else {
                        None
                    }
                })
            };
            let enabled = reg_val("ProxyEnable").as_deref() == Some("0x1");
            let server = reg_val("ProxyServer");
            let pac = reg_val("AutoConfigURL");
            return SystemProxyInfo {
                http_enabled: enabled && server.is_some(),
                http_proxy: if enabled { server.clone() } else { None },
                https_enabled: enabled && server.is_some(),
                https_proxy: if enabled { server } else { None },
                pac_enabled: pac.as_ref().is_some_and(|s| !s.is_empty()),
                pac_url: pac,
            };
        }
    }

    // Fallback: standard HTTP(S)_PROXY environment variables (Linux & generic).
    let hp = std::env::var("HTTP_PROXY")
        .or_else(|_| std::env::var("http_proxy"))
        .ok()
        .filter(|s| !s.trim().is_empty());
    let hsp = std::env::var("HTTPS_PROXY")
        .or_else(|_| std::env::var("https_proxy"))
        .ok()
        .filter(|s| !s.trim().is_empty());
    SystemProxyInfo {
        http_enabled: hp.is_some(),
        http_proxy: hp,
        https_enabled: hsp.is_some(),
        https_proxy: hsp,
        pac_enabled: false,
        pac_url: None,
    }
}

fn detect_primary_ipv4_via_udp() -> Option<String> {
    let sock = std::net::UdpSocket::bind("0.0.0.0:0").ok()?;
    sock.connect("223.5.5.5:53").ok()?;
    match sock.local_addr().ok()?.ip() {
        std::net::IpAddr::V4(v4) if !v4.is_loopback() => Some(v4.to_string()),
        _ => None,
    }
}

async fn read_default_gateway() -> Option<String> {
    #[cfg(target_os = "macos")]
    {
        let out = run_quick_cmd("/sbin/route", &["-n", "get", "default"]).await?;
        for line in out.lines() {
            if let Some((k, v)) = line.split_once(':') {
                if k.trim() == "gateway" {
                    return Some(v.trim().to_string());
                }
            }
        }
    }
    #[cfg(target_os = "windows")]
    {
        let out = run_quick_cmd("route", &["print", "-4", "0.0.0.0"]).await?;
        for line in out.lines() {
            let cols: Vec<&str> = line.split_whitespace().collect();
            if cols.len() >= 4
                && cols[0] == "0.0.0.0"
                && cols[1] == "0.0.0.0"
                && cols[2].parse::<std::net::Ipv4Addr>().is_ok()
            {
                return Some(cols[2].to_string());
            }
        }
    }
    #[cfg(target_os = "linux")]
    {
        let out = run_quick_cmd("ip", &["route", "show", "default"]).await?;
        let parts: Vec<&str> = out.split_whitespace().collect();
        if let Some(pos) = parts.iter().position(|&p| p == "via") {
            return parts.get(pos + 1).map(|s| s.to_string());
        }
    }
    None
}

async fn read_local_interfaces() -> Vec<LocalInterfaceRow> {
    #[allow(unused_mut)]
    let mut rows = Vec::new();
    #[cfg(any(target_os = "macos", target_os = "linux"))]
    {
        let cmd_out = if cfg!(target_os = "macos") {
            run_quick_cmd("/sbin/ifconfig", &[]).await
        } else {
            run_quick_cmd("ip", &["addr"]).await
        };
        if let Some(out) = cmd_out {
            let mut cur: Option<LocalInterfaceRow> = None;
            for line in out.lines() {
                if !line.starts_with(' ') && !line.starts_with('\t') {
                    if let Some(prev) = cur.take() {
                        if prev.ipv4.is_some() || prev.ipv6.is_some() || prev.mac.is_some() {
                            rows.push(prev);
                        }
                    }
                    let name = line
                        .split(':')
                        .nth(if cfg!(target_os = "linux") { 1 } else { 0 })
                        .unwrap_or("")
                        .trim()
                        .to_string();
                    if !name.is_empty() {
                        cur = Some(LocalInterfaceRow {
                            name,
                            ipv4: None,
                            ipv6: None,
                            mac: None,
                        });
                    }
                } else if let Some(iface) = cur.as_mut() {
                    let t = line.trim();
                    if t.starts_with("inet ") {
                        if let Some(ip) = t.split_whitespace().nth(1) {
                            let clean = ip.split('/').next().unwrap_or(ip);
                            if iface.ipv4.is_none() {
                                iface.ipv4 = Some(clean.to_string());
                            }
                        }
                    } else if t.starts_with("inet6 ") {
                        if let Some(ip) = t.split_whitespace().nth(1) {
                            let clean = ip.split('/').next().unwrap_or(ip);
                            if iface.ipv6.is_none() && !clean.starts_with("fe80") {
                                iface.ipv6 = Some(clean.to_string());
                            }
                        }
                    } else if t.starts_with("ether ") || t.starts_with("link/ether ") {
                        if let Some(m) = t.split_whitespace().nth(1).and_then(normalize_mac_str) {
                            iface.mac = Some(m);
                        }
                    }
                }
            }
            if let Some(prev) = cur.take() {
                if prev.ipv4.is_some() || prev.ipv6.is_some() || prev.mac.is_some() {
                    rows.push(prev);
                }
            }
        }
    }
    #[cfg(target_os = "windows")]
    {
        if let Some(out) = run_quick_cmd("ipconfig", &["/all"]).await {
            let mut cur: Option<LocalInterfaceRow> = None;
            for line in out.lines() {
                if !line.starts_with(' ') && line.trim_end().ends_with(':') {
                    if let Some(prev) = cur.take() {
                        if prev.ipv4.is_some() || prev.ipv6.is_some() || prev.mac.is_some() {
                            rows.push(prev);
                        }
                    }
                    cur = Some(LocalInterfaceRow {
                        name: line.trim().trim_end_matches(':').to_string(),
                        ipv4: None,
                        ipv6: None,
                        mac: None,
                    });
                } else if let Some(iface) = cur.as_mut() {
                    if let Some((k, v)) = line.split_once(':') {
                        let kl = k.to_ascii_lowercase();
                        let val = v.trim().split('(').next().unwrap_or("").trim();
                        if kl.contains("ipv4")
                            && val.parse::<std::net::Ipv4Addr>().is_ok()
                            && iface.ipv4.is_none()
                        {
                            iface.ipv4 = Some(val.to_string());
                        } else if (kl.contains("physical address") || k.contains("物理地址"))
                            && iface.mac.is_none()
                        {
                            iface.mac = normalize_mac_str(val);
                        }
                    }
                }
            }
            if let Some(prev) = cur.take() {
                if prev.ipv4.is_some() || prev.ipv6.is_some() || prev.mac.is_some() {
                    rows.push(prev);
                }
            }
        }
    }
    rows
}

#[tauri::command]
pub async fn native_system_info() -> Result<SystemNetInfo, String> {
    let hostname = if cfg!(target_os = "ios") {
        "iOS Device".to_string()
    } else if cfg!(target_os = "android") {
        "Android Device".to_string()
    } else {
        run_quick_cmd("hostname", &[])
            .await
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "localhost".to_string())
    };
    let primary_ipv4 = detect_primary_ipv4_via_udp();
    let (default_gateway, proxy, interfaces, arp_map) = tokio::join!(
        read_default_gateway(),
        read_system_proxy(),
        read_local_interfaces(),
        read_arp_table_map(),
    );

    let mut arp_entries: Vec<ArpRow> = arp_map
        .into_iter()
        .map(|(ip, mac)| ArpRow { ip, mac })
        .collect();
    arp_entries.sort_by(|a, b| a.ip.cmp(&b.ip));

    Ok(SystemNetInfo {
        os: std::env::consts::OS.to_string(),
        arch: std::env::consts::ARCH.to_string(),
        hostname,
        primary_ipv4,
        default_gateway,
        proxy,
        interfaces,
        arp_entries,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_cross_platform_arp_output() {
        let sample = "\
? (192.168.1.1) at a4:83:e7:4b:19:c2 on en0 ifscope [ethernet]
  192.168.1.25          08-35-71-2e-49-13     dynamic
? (192.168.1.255) at ff:ff:ff:ff:ff:ff on en0
";
        let m = parse_arp_output(sample);
        assert_eq!(m.get("192.168.1.1").map(String::as_str), Some("A4:83:E7:4B:19:C2"));
        assert_eq!(m.get("192.168.1.25").map(String::as_str), Some("08:35:71:2E:49:13"));
        assert!(!m.contains_key("192.168.1.255"));
    }
}

use std::collections::HashMap;
use std::net::Ipv4Addr;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use tokio::process::Command;

use super::{configure_hidden_command, decode_os_bytes};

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
    pub ipv4_mask: Option<String>,
    pub ipv4_cidr: Option<String>,
    pub ipv4_prefix: Option<u8>,
    pub ipv6: Option<String>,
    pub mac: Option<String>,
    pub is_loopback: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SystemNetInfo {
    pub os: String,
    pub arch: String,
    pub hostname: String,
    pub primary_ipv4: Option<String>,
    pub primary_mask: Option<String>,
    pub primary_cidr: Option<String>,
    pub default_gateway: Option<String>,
    pub proxy: SystemProxyInfo,
    pub interfaces: Vec<LocalInterfaceRow>,
    pub arp_entries: Vec<ArpRow>,
}

/// Converts a dotted IPv4 netmask (e.g. `255.255.252.0`) into its CIDR prefix length (`22`).
pub fn ipv4_mask_to_prefix(mask: Ipv4Addr) -> Option<u8> {
    let bits = u32::from(mask);
    if bits.leading_ones() + bits.trailing_zeros() == 32 {
        Some(bits.leading_ones() as u8)
    } else {
        None
    }
}

/// Converts a hex netmask token (e.g. macOS `0xfffffc00`) into its CIDR prefix length (`22`).
pub fn hex_netmask_to_prefix(raw: &str) -> Option<u8> {
    let hex = raw.trim().strip_prefix("0x").or_else(|| raw.trim().strip_prefix("0X"))?;
    let val = u32::from_str_radix(hex, 16).ok()?;
    ipv4_mask_to_prefix(Ipv4Addr::from(val))
}

/// Computes the exact network CIDR (e.g. `172.31.44.0/22`) and dotted mask from an IPv4 + prefix.
pub fn compute_ipv4_network(ip: Ipv4Addr, prefix: u8) -> (String, String) {
    let p = prefix.min(32);
    let mask_u32 = if p == 0 { 0u32 } else { !0u32 << (32 - p) };
    let net = Ipv4Addr::from(u32::from(ip) & mask_u32);
    let mask = Ipv4Addr::from(mask_u32);
    (format!("{net}/{p}"), mask.to_string())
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
    Some(decode_os_bytes(&out.stdout))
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
            if found_ip.is_none() && clean.parse::<Ipv4Addr>().is_ok() {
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
            let http_p = field("HTTPProxy")
                .map(|h| format!("{h}:{}", field("HTTPPort").unwrap_or_default()));
            let https_p = field("HTTPSProxy")
                .map(|h| format!("{h}:{}", field("HTTPSPort").unwrap_or_default()));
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
                && cols[2].parse::<Ipv4Addr>().is_ok()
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
    #[cfg(target_os = "android")]
    {
        let out = run_quick_cmd("/system/bin/ip", &["route", "show"]).await?;
        for line in out.lines() {
            let parts: Vec<&str> = line.split_whitespace().collect();
            if parts.first().copied() == Some("default") {
                if let Some(pos) = parts.iter().position(|&p| p == "via") {
                    return parts.get(pos + 1).map(|s| s.to_string());
                }
            }
        }
    }
    None
}

/// Parses macOS `ifconfig` output (with hex netmasks like `0xfffffc00`) as fallback / test helper.
#[allow(dead_code)]
pub fn parse_macos_ifconfig(out: &str) -> Vec<LocalInterfaceRow> {
    let mut rows = Vec::new();
    let mut cur: Option<LocalInterfaceRow> = None;
    for line in out.lines() {
        if !line.starts_with(' ') && !line.starts_with('\t') {
            if let Some(prev) = cur.take() {
                if prev.ipv4.is_some() || prev.ipv6.is_some() || prev.mac.is_some() {
                    rows.push(prev);
                }
            }
            let name = line.split(':').next().unwrap_or("").trim().to_string();
            if !name.is_empty() {
                let is_lo = name.starts_with("lo");
                cur = Some(LocalInterfaceRow {
                    name,
                    ipv4: None,
                    ipv4_mask: None,
                    ipv4_cidr: None,
                    ipv4_prefix: None,
                    ipv6: None,
                    mac: None,
                    is_loopback: is_lo,
                });
            }
        } else if let Some(iface) = cur.as_mut() {
            let t = line.trim();
            if t.starts_with("inet ") {
                let toks: Vec<&str> = t.split_whitespace().collect();
                if let Some(ip_str) = toks.get(1) {
                    if let Ok(ip) = ip_str.parse::<Ipv4Addr>() {
                        if iface.ipv4.is_none() {
                            iface.ipv4 = Some(ip.to_string());
                            iface.is_loopback = ip.is_loopback();
                            if let Some(pos) = toks.iter().position(|&k| k == "netmask") {
                                if let Some(mask_tok) = toks.get(pos + 1) {
                                    let prefix = hex_netmask_to_prefix(mask_tok).or_else(|| {
                                        mask_tok.parse::<Ipv4Addr>().ok().and_then(ipv4_mask_to_prefix)
                                    });
                                    if let Some(p) = prefix {
                                        let (cidr, mask_s) = compute_ipv4_network(ip, p);
                                        iface.ipv4_prefix = Some(p);
                                        iface.ipv4_mask = Some(mask_s);
                                        iface.ipv4_cidr = Some(cidr);
                                    }
                                }
                            }
                        }
                    }
                }
            } else if t.starts_with("inet6 ") {
                if let Some(ip) = t.split_whitespace().nth(1) {
                    let clean = ip.split('%').next().unwrap_or(ip);
                    if iface.ipv6.is_none() && !clean.starts_with("fe80") {
                        iface.ipv6 = Some(clean.to_string());
                    }
                }
            } else if t.starts_with("ether ") {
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
    rows
}

/// Parses Linux / Android `ip addr` output (`inet 172.31.46.15/22`) as fallback / test helper.
#[allow(dead_code)]
pub fn parse_linux_ip_addr(out: &str) -> Vec<LocalInterfaceRow> {
    let mut rows = Vec::new();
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
                .nth(1)
                .unwrap_or("")
                .split('@')
                .next()
                .unwrap_or("")
                .trim()
                .to_string();
            if !name.is_empty() {
                let is_lo = name == "lo";
                cur = Some(LocalInterfaceRow {
                    name,
                    ipv4: None,
                    ipv4_mask: None,
                    ipv4_cidr: None,
                    ipv4_prefix: None,
                    ipv6: None,
                    mac: None,
                    is_loopback: is_lo,
                });
            }
        } else if let Some(iface) = cur.as_mut() {
            let t = line.trim();
            if t.starts_with("inet ") {
                if let Some(tok) = t.split_whitespace().nth(1) {
                    let (ip_str, prefix_opt) = match tok.split_once('/') {
                        Some((a, b)) => (a, b.parse::<u8>().ok()),
                        None => (tok, None),
                    };
                    if let Ok(ip) = ip_str.parse::<Ipv4Addr>() {
                        if iface.ipv4.is_none() {
                            iface.ipv4 = Some(ip.to_string());
                            iface.is_loopback = ip.is_loopback();
                            if let Some(p) = prefix_opt.filter(|&p| p <= 32) {
                                let (cidr, mask_s) = compute_ipv4_network(ip, p);
                                iface.ipv4_prefix = Some(p);
                                iface.ipv4_mask = Some(mask_s);
                                iface.ipv4_cidr = Some(cidr);
                            }
                        }
                    }
                }
            } else if t.starts_with("inet6 ") {
                if let Some(ip) = t.split_whitespace().nth(1) {
                    let clean = ip.split('/').next().unwrap_or(ip);
                    if iface.ipv6.is_none() && !clean.starts_with("fe80") {
                        iface.ipv6 = Some(clean.to_string());
                    }
                }
            } else if t.starts_with("link/ether ") {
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
    rows
}

/// Parses Windows `ipconfig /all` output (English & Chinese) as fallback / test helper.
#[allow(dead_code)]
pub fn parse_windows_ipconfig(out: &str) -> Vec<LocalInterfaceRow> {
    let mut rows = Vec::new();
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
                ipv4_mask: None,
                ipv4_cidr: None,
                ipv4_prefix: None,
                ipv6: None,
                mac: None,
                is_loopback: false,
            });
        } else if let Some(iface) = cur.as_mut() {
            if let Some((k, v)) = line.split_once(':') {
                let kl = k.to_ascii_lowercase();
                let val = v.trim().split('(').next().unwrap_or("").trim();
                if kl.contains("ipv4")
                    && val.parse::<Ipv4Addr>().is_ok()
                    && iface.ipv4.is_none()
                {
                    iface.ipv4 = Some(val.to_string());
                } else if (kl.contains("subnet mask") || k.contains("子网掩码"))
                    && iface.ipv4_mask.is_none()
                {
                    if let Ok(mask_ip) = val.parse::<Ipv4Addr>() {
                        if let Some(p) = ipv4_mask_to_prefix(mask_ip) {
                            iface.ipv4_prefix = Some(p);
                            iface.ipv4_mask = Some(mask_ip.to_string());
                            if let Some(ip) = iface.ipv4.as_deref().and_then(|s| s.parse::<Ipv4Addr>().ok()) {
                                let (cidr, _) = compute_ipv4_network(ip, p);
                                iface.ipv4_cidr = Some(cidr);
                            }
                        }
                    }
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
    rows
}

/// Reads local interfaces natively via OS APIs (`getifaddrs` on macOS/Linux/Android/iOS,
/// `GetAdaptersAddresses` on Windows) so real subnet masks and CIDRs work on all 5 platforms
/// without spawning subprocesses or hitting locale/encoding issues.
fn read_interfaces_via_os_api() -> Vec<LocalInterfaceRow> {
    let Ok(ifaces) = if_addrs::get_if_addrs() else {
        return Vec::new();
    };

    let mut order: Vec<String> = Vec::new();
    let mut map: HashMap<String, LocalInterfaceRow> = HashMap::new();

    for iface in ifaces {
        let entry = map.entry(iface.name.clone()).or_insert_with(|| {
            order.push(iface.name.clone());
            LocalInterfaceRow {
                name: iface.name.clone(),
                ipv4: None,
                ipv4_mask: None,
                ipv4_cidr: None,
                ipv4_prefix: None,
                ipv6: None,
                mac: None,
                is_loopback: iface.is_loopback(),
            }
        });

        if entry.mac.is_none() {
            if let Some(m) = iface.mac_addr() {
                if !m.is_zero() {
                    entry.mac = normalize_mac_str(&m.to_string());
                }
            }
        }

        match iface.addr {
            if_addrs::IfAddr::V4(v4) => {
                // Prefer non-link-local IPv4 if an interface has multiple IPv4 addresses.
                let replace = entry.ipv4.is_none()
                    || (entry
                        .ipv4
                        .as_deref()
                        .and_then(|s| s.parse::<Ipv4Addr>().ok())
                        .is_some_and(|old| old.is_link_local())
                        && !v4.ip.is_link_local());
                if replace {
                    let prefix = ipv4_mask_to_prefix(v4.netmask).unwrap_or(v4.prefixlen);
                    let (cidr, mask_s) = compute_ipv4_network(v4.ip, prefix);
                    entry.ipv4 = Some(v4.ip.to_string());
                    entry.ipv4_prefix = Some(prefix);
                    entry.ipv4_mask = Some(mask_s);
                    entry.ipv4_cidr = Some(cidr);
                    entry.is_loopback = v4.ip.is_loopback();
                }
            }
            if_addrs::IfAddr::V6(v6) => {
                let s = v6.ip.to_string();
                if entry.ipv6.is_none() && !v6.ip.is_loopback() && !s.starts_with("fe80") {
                    entry.ipv6 = Some(s);
                }
            }
        }
    }

    let mut rows: Vec<LocalInterfaceRow> = order
        .into_iter()
        .filter_map(|name| map.remove(&name))
        .filter(|r| r.ipv4.is_some() || r.ipv6.is_some() || r.mac.is_some())
        .collect();

    // Sort active non-loopback IPv4 interfaces first for cleaner display.
    rows.sort_by_key(|r| {
        let is_apipa = r
            .ipv4
            .as_deref()
            .is_some_and(|ip| ip.starts_with("169.254."));
        (
            r.is_loopback,
            r.ipv4.is_none(),
            is_apipa,
            r.name.clone(),
        )
    });
    rows
}

async fn read_local_interfaces() -> Vec<LocalInterfaceRow> {
    let native_rows = tokio::task::spawn_blocking(read_interfaces_via_os_api)
        .await
        .unwrap_or_default();
    if !native_rows.is_empty() {
        return native_rows;
    }

    // Fallback to OS commands if native API ever returned empty.
    #[cfg(target_os = "macos")]
    if let Some(out) = run_quick_cmd("/sbin/ifconfig", &[]).await {
        return parse_macos_ifconfig(&out);
    }
    #[cfg(target_os = "linux")]
    if let Some(out) = run_quick_cmd("ip", &["addr"]).await {
        return parse_linux_ip_addr(&out);
    }
    #[cfg(target_os = "android")]
    if let Some(out) = run_quick_cmd("/system/bin/ip", &["addr"]).await {
        return parse_linux_ip_addr(&out);
    }
    #[cfg(target_os = "windows")]
    if let Some(out) = run_quick_cmd("ipconfig", &["/all"]).await {
        return parse_windows_ipconfig(&out);
    }
    Vec::new()
}

/// Resolves the primary IPv4's real CIDR & netmask from detected interfaces.
pub fn resolve_primary_subnet(
    primary_ipv4: Option<&str>,
    interfaces: &[LocalInterfaceRow],
) -> (Option<String>, Option<String>) {
    if let Some(pip) = primary_ipv4 {
        if let Some(matched) = interfaces
            .iter()
            .find(|i| i.ipv4.as_deref() == Some(pip) && i.ipv4_cidr.is_some())
        {
            return (matched.ipv4_cidr.clone(), matched.ipv4_mask.clone());
        }
    }
    if let Some(first_lan) = interfaces.iter().find(|i| {
        !i.is_loopback
            && i.ipv4_cidr.is_some()
            && i.ipv4
                .as_deref()
                .is_some_and(|ip| !ip.starts_with("169.254.") && !ip.starts_with("198.18."))
    }) {
        return (first_lan.ipv4_cidr.clone(), first_lan.ipv4_mask.clone());
    }
    (None, None)
}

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

    let (primary_cidr, primary_mask) =
        resolve_primary_subnet(primary_ipv4.as_deref(), &interfaces);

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
        primary_mask,
        primary_cidr,
        default_gateway,
        proxy,
        interfaces,
        arp_entries,
    })
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ApplyIpProfileRequest {
    pub interface_name: String,
    pub mode: String, // "static" | "dhcp"
    pub ip: Option<String>,
    pub mask: Option<String>,
    pub gateway: Option<String>,
    pub dns1: Option<String>,
    pub dns2: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ApplyIpProfileResult {
    pub ok: bool,
    pub message: String,
    pub command_summary: String,
    pub requires_elevation: bool,
}

pub fn validate_ip_profile_request(req: &ApplyIpProfileRequest) -> Result<(), String> {
    let iface = req.interface_name.trim();
    if iface.is_empty() || iface.len() > 64 || iface.starts_with('-') {
        return Err("网卡/服务名称无效".to_string());
    }
    if iface
        .chars()
        .any(|c| c.is_control() || matches!(c, '"' | '\'' | '`' | '$' | ';' | '|' | '&' | '<' | '>' | '\\'))
    {
        return Err("网卡/服务名称包含非法字符".to_string());
    }
    match req.mode.as_str() {
        "dhcp" => Ok(()),
        "static" => {
            let ip_s = req.ip.as_deref().unwrap_or("").trim();
            let mask_s = req.mask.as_deref().unwrap_or("").trim();
            ip_s.parse::<Ipv4Addr>()
                .map_err(|_| format!("静态 IPv4 无效: {}", ip_s))?;
            let mask_addr = mask_s
                .parse::<Ipv4Addr>()
                .map_err(|_| format!("子网掩码无效: {}", mask_s))?;
            if ipv4_mask_to_prefix(mask_addr).is_none() {
                return Err(format!("子网掩码不是连续有效掩码: {}", mask_s));
            }
            if let Some(gw) = req.gateway.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                gw.parse::<Ipv4Addr>()
                    .map_err(|_| format!("默认网关无效: {}", gw))?;
            }
            for dns_opt in [&req.dns1, &req.dns2] {
                if let Some(d) = dns_opt.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                    d.parse::<Ipv4Addr>()
                        .map_err(|_| format!("DNS 地址无效: {}", d))?;
                }
            }
            Ok(())
        }
        other => Err(format!("不支持的 IP 模式: {}", other)),
    }
}

async fn run_sys_step(program: &str, args: &[String]) -> Result<(bool, String), String> {
    let mut cmd = Command::new(program);
    cmd.args(args);
    configure_hidden_command(&mut cmd);
    let out = tokio::time::timeout(Duration::from_secs(8), cmd.output())
        .await
        .map_err(|_| format!("执行 {} 超时", program))?
        .map_err(|e| format!("无法调用 {}: {}", program, e))?;
    let stdout = decode_os_bytes(&out.stdout).trim().to_string();
    let stderr = decode_os_bytes(&out.stderr).trim().to_string();
    let msg = [stdout, stderr]
        .into_iter()
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join(" | ");
    Ok((out.status.success(), msg))
}

pub async fn native_apply_ip_profile(req: ApplyIpProfileRequest) -> Result<ApplyIpProfileResult, String> {
    validate_ip_profile_request(&req)?;
    let iface = req.interface_name.trim().to_string();
    let is_dhcp = req.mode == "dhcp";
    let ip = req.ip.unwrap_or_default().trim().to_string();
    let mask = req.mask.unwrap_or_default().trim().to_string();
    let gw = req.gateway.unwrap_or_default().trim().to_string();
    let dns1 = req.dns1.unwrap_or_default().trim().to_string();
    let dns2 = req.dns2.unwrap_or_default().trim().to_string();

    #[cfg(target_os = "windows")]
    let steps: Vec<(&str, Vec<String>)> = {
        let mut s = Vec::new();
        if is_dhcp {
            s.push((
                "netsh",
                vec![
                    "interface".into(),
                    "ip".into(),
                    "set".into(),
                    "address".into(),
                    format!("name={}", iface),
                    "source=dhcp".into(),
                ],
            ));
            s.push((
                "netsh",
                vec![
                    "interface".into(),
                    "ip".into(),
                    "set".into(),
                    "dns".into(),
                    format!("name={}", iface),
                    "source=dhcp".into(),
                ],
            ));
        } else {
            let mut addr_args = vec![
                "interface".into(),
                "ip".into(),
                "set".into(),
                "address".into(),
                format!("name={}", iface),
                "static".into(),
                ip.clone(),
                mask.clone(),
            ];
            if !gw.is_empty() {
                addr_args.push(gw.clone());
            }
            s.push(("netsh", addr_args));
            if !dns1.is_empty() {
                s.push((
                    "netsh",
                    vec![
                        "interface".into(),
                        "ip".into(),
                        "set".into(),
                        "dns".into(),
                        format!("name={}", iface),
                        "static".into(),
                        dns1.clone(),
                    ],
                ));
            }
            if !dns2.is_empty() {
                s.push((
                    "netsh",
                    vec![
                        "interface".into(),
                        "ip".into(),
                        "add".into(),
                        "dns".into(),
                        format!("name={}", iface),
                        dns2.clone(),
                        "index=2".into(),
                    ],
                ));
            }
        }
        s
    };

    #[cfg(target_os = "macos")]
    let steps: Vec<(&str, Vec<String>)> = {
        let svc = if iface == "en0" {
            "Wi-Fi".to_string()
        } else {
            iface.clone()
        };
        let mut s = Vec::new();
        if is_dhcp {
            s.push(("networksetup", vec!["-setdhcp".into(), svc.clone()]));
            s.push((
                "networksetup",
                vec!["-setdnsservers".into(), svc, "Empty".into()],
            ));
        } else {
            let mut man = vec!["-setmanual".into(), svc.clone(), ip.clone(), mask.clone()];
            if !gw.is_empty() {
                man.push(gw.clone());
            }
            s.push(("networksetup", man));
            let mut dns_args = vec!["-setdnsservers".into(), svc];
            if !dns1.is_empty() {
                dns_args.push(dns1.clone());
            }
            if !dns2.is_empty() {
                dns_args.push(dns2.clone());
            }
            if dns_args.len() > 2 {
                s.push(("networksetup", dns_args));
            }
        }
        s
    };

    #[cfg(target_os = "linux")]
    let steps: Vec<(&str, Vec<String>)> = {
        let mut s = Vec::new();
        if is_dhcp {
            s.push((
                "nmcli",
                vec![
                    "con".into(),
                    "mod".into(),
                    iface.clone(),
                    "ipv4.method".into(),
                    "auto".into(),
                    "ipv4.addresses".into(),
                    "".into(),
                    "ipv4.gateway".into(),
                    "".into(),
                    "ipv4.dns".into(),
                    "".into(),
                ],
            ));
        } else {
            let prefix = mask
                .parse::<Ipv4Addr>()
                .ok()
                .and_then(ipv4_mask_to_prefix)
                .unwrap_or(24);
            let mut mod_args = vec![
                "con".into(),
                "mod".into(),
                iface.clone(),
                "ipv4.method".into(),
                "manual".into(),
                "ipv4.addresses".into(),
                format!("{}/{}", ip, prefix),
            ];
            if !gw.is_empty() {
                mod_args.push("ipv4.gateway".into());
                mod_args.push(gw.clone());
            }
            let dns_joined = [dns1, dns2]
                .into_iter()
                .filter(|d| !d.is_empty())
                .collect::<Vec<_>>()
                .join(" ");
            if !dns_joined.is_empty() {
                mod_args.push("ipv4.dns".into());
                mod_args.push(dns_joined);
            }
            s.push(("nmcli", mod_args));
        }
        s.push(("nmcli", vec!["con".into(), "up".into(), iface.clone()]));
        s
    };

    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    let steps: Vec<(&str, Vec<String>)> = Vec::new();

    if steps.is_empty() {
        return Ok(ApplyIpProfileResult {
            ok: false,
            message: "当前移动平台不支持直接修改系统网卡 IP，请使用系统网络设置。".to_string(),
            command_summary: String::new(),
            requires_elevation: false,
        });
    }

    let command_summary = steps
        .iter()
        .map(|(bin, args)| format!("{} {}", bin, args.join(" ")))
        .collect::<Vec<_>>()
        .join(" && ");

    let mut notes = Vec::new();
    for (bin, args) in &steps {
        let (ok, msg) = run_sys_step(bin, args).await?;
        if !msg.is_empty() {
            notes.push(msg.clone());
        }
        if !ok {
            let low = msg.to_lowercase();
            let requires_elevation = low.contains("elevation")
                || low.contains("administrator")
                || low.contains("permission")
                || low.contains("privilege")
                || low.contains("denied")
                || low.contains("requires root")
                || msg.contains("提升")
                || msg.contains("管理员")
                || msg.contains("权限");
            return Ok(ApplyIpProfileResult {
                ok: false,
                message: if msg.is_empty() {
                    "系统拒绝修改网卡配置，请尝试以管理员/sudo 权限执行等价命令。".to_string()
                } else {
                    msg
                },
                command_summary,
                requires_elevation,
            });
        }
    }

    Ok(ApplyIpProfileResult {
        ok: true,
        message: if notes.is_empty() {
            format!(
                "已成功对「{}」应用 {} 配置",
                iface,
                if is_dhcp { "DHCP 自动获取" } else { &ip }
            )
        } else {
            notes.join(" | ")
        },
        command_summary,
        requires_elevation: false,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn computes_real_subnet_masks_and_cidrs() {
        assert_eq!(ipv4_mask_to_prefix(Ipv4Addr::new(255, 255, 252, 0)), Some(22));
        assert_eq!(ipv4_mask_to_prefix(Ipv4Addr::new(255, 255, 255, 128)), Some(25));
        assert_eq!(ipv4_mask_to_prefix(Ipv4Addr::new(255, 0, 255, 0)), None);
        assert_eq!(hex_netmask_to_prefix("0xfffffc00"), Some(22));
        assert_eq!(hex_netmask_to_prefix("0xffffff80"), Some(25));

        let (cidr, mask) = compute_ipv4_network(Ipv4Addr::new(172, 31, 46, 15), 22);
        assert_eq!(cidr, "172.31.44.0/22");
        assert_eq!(mask, "255.255.252.0");

        let (cidr2, mask2) = compute_ipv4_network(Ipv4Addr::new(192, 168, 10, 142), 25);
        assert_eq!(cidr2, "192.168.10.128/25");
        assert_eq!(mask2, "255.255.255.128");
    }

    #[test]
    fn parses_cross_platform_interface_subnets() {
        let mac_sample = "\
en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
\tether 08:35:71:2e:49:13
\tinet 172.31.46.15 netmask 0xfffffc00 broadcast 172.31.47.255
";
        let mac_rows = parse_macos_ifconfig(mac_sample);
        assert_eq!(mac_rows.len(), 1);
        assert_eq!(mac_rows[0].ipv4_cidr.as_deref(), Some("172.31.44.0/22"));
        assert_eq!(mac_rows[0].ipv4_mask.as_deref(), Some("255.255.252.0"));

        let linux_sample = "\
2: wlan0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500
    link/ether a4:83:e7:4b:19:c2 brd ff:ff:ff:ff:ff:ff
    inet 192.168.10.142/25 brd 192.168.10.255 scope global wlan0
";
        let linux_rows = parse_linux_ip_addr(linux_sample);
        assert_eq!(linux_rows.len(), 1);
        assert_eq!(linux_rows[0].ipv4_cidr.as_deref(), Some("192.168.10.128/25"));
        assert_eq!(linux_rows[0].ipv4_mask.as_deref(), Some("255.255.255.128"));

        let win_sample = "\
无线局域网适配器 WLAN:
   物理地址. . . . . . . . . . . . . : 08-35-71-2E-49-13
   IPv4 地址 . . . . . . . . . . . . : 172.31.46.15(首选)
   子网掩码  . . . . . . . . . . . . : 255.255.252.0
";
        let win_rows = parse_windows_ipconfig(win_sample);
        assert_eq!(win_rows.len(), 1);
        assert_eq!(win_rows[0].ipv4_cidr.as_deref(), Some("172.31.44.0/22"));
        assert_eq!(win_rows[0].ipv4_mask.as_deref(), Some("255.255.252.0"));

        let (pcidr, pmask) = resolve_primary_subnet(Some("172.31.46.15"), &win_rows);
        assert_eq!(pcidr.as_deref(), Some("172.31.44.0/22"));
        assert_eq!(pmask.as_deref(), Some("255.255.252.0"));
    }

    #[test]
    fn reads_real_host_interfaces_with_os_api() {
        let rows = read_interfaces_via_os_api();
        assert!(!rows.is_empty(), "OS getifaddrs / GetAdaptersAddresses should find at least loopback");
    }

    #[test]
    fn parses_cross_platform_arp_output() {
        let sample = "\
? (192.168.1.1) at a4:83:e7:4b:19:c2 on en0 ifscope [ethernet]
  192.168.1.25          08-35-71-2e-49-13     dynamic
? (192.168.1.255) at ff:ff:ff:ff:ff:ff on en0
";
        let m = parse_arp_output(sample);
        assert_eq!(
            m.get("192.168.1.1").map(String::as_str),
            Some("A4:83:E7:4B:19:C2")
        );
        assert_eq!(
            m.get("192.168.1.25").map(String::as_str),
            Some("08:35:71:2E:49:13")
        );
        assert!(!m.contains_key("192.168.1.255"));
    }

    #[test]
    fn validates_ip_profile_inputs_strictly() {
        let ok_static = ApplyIpProfileRequest {
            interface_name: "Ethernet".into(),
            mode: "static".into(),
            ip: Some("192.168.0.100".into()),
            mask: Some("255.255.255.0".into()),
            gateway: Some("192.168.0.1".into()),
            dns1: Some("223.5.5.5".into()),
            dns2: None,
        };
        assert!(validate_ip_profile_request(&ok_static).is_ok());

        let bad_iface = ApplyIpProfileRequest {
            interface_name: "eth0; rm -rf /".into(),
            mode: "dhcp".into(),
            ip: None,
            mask: None,
            gateway: None,
            dns1: None,
            dns2: None,
        };
        assert!(validate_ip_profile_request(&bad_iface).is_err());

        let bad_mask = ApplyIpProfileRequest {
            interface_name: "Wi-Fi".into(),
            mode: "static".into(),
            ip: Some("192.168.1.10".into()),
            mask: Some("255.0.255.0".into()),
            gateway: None,
            dns1: None,
            dns2: None,
        };
        assert!(validate_ip_profile_request(&bad_mask).is_err());
    }
}

use std::collections::HashMap;
use std::net::{Ipv4Addr, SocketAddrV4};
use std::time::{Duration, Instant};

use serde::Serialize;
use tokio::net::UdpSocket;

pub const MDNS_SERVICE_TYPES: &[&str] = &[
    "_services._dns-sd._udp.local",
    "_http._tcp.local",
    "_https._tcp.local",
    "_ssh._tcp.local",
    "_smb._tcp.local",
    "_sftp-ssh._tcp.local",
    "_airplay._tcp.local",
    "_raop._tcp.local",
    "_printer._tcp.local",
    "_ipp._tcp.local",
    "_hap._tcp.local",
    "_googlecast._tcp.local",
];

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoveredService {
    pub protocol: String, // "mDNS" | "SSDP"
    pub name: String,
    pub service_type: String,
    pub ip: String,
    pub host: Option<String>,
    pub port: Option<u16>,
    pub detail: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoveryResult {
    pub services: Vec<DiscoveredService>,
    pub elapsed_ms: u64,
    pub note: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DhcpServerOffer {
    pub server_id: String,
    pub source_ip: String,
    pub offered_ip: String,
    pub subnet_mask: Option<String>,
    pub router: Option<String>,
    pub dns_servers: Vec<String>,
    pub lease_sec: Option<u32>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RogueDhcpResult {
    pub supported: bool,
    pub rogue_detected: bool,
    pub servers: Vec<DhcpServerOffer>,
    pub elapsed_ms: u64,
    pub note: Option<String>,
}

/// Builds a DNS-SD PTR query packet with the QU (unicast response) bit (`0x8001`) set
/// so Bonjour/Avahi responders reply directly to our unprivileged ephemeral UDP port.
pub fn build_mdns_ptr_query(name: &str) -> Vec<u8> {
    let mut pkt = Vec::with_capacity(64);
    // DNS header: ID=0, Flags=0, QDCOUNT=1, AN/NS/AR=0
    pkt.extend_from_slice(&[0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
    for label in name.trim_matches('.').split('.') {
        let bytes = label.as_bytes();
        if bytes.is_empty() || bytes.len() > 63 {
            continue;
        }
        pkt.push(bytes.len() as u8);
        pkt.extend_from_slice(bytes);
    }
    pkt.push(0); // root label terminator
    // QTYPE = PTR (12), QCLASS = IN with QU bit (0x8001)
    pkt.extend_from_slice(&[0x00, 0x0c, 0x80, 0x01]);
    pkt
}

fn read_dns_name(data: &[u8], offset: usize) -> (String, usize) {
    let mut labels: Vec<String> = Vec::new();
    let mut pos = offset;
    let mut jumped = false;
    let mut return_pos = offset;
    let mut hops = 0usize;

    while pos < data.len() && hops < 24 {
        let len = data[pos] as usize;
        if len == 0 {
            if !jumped {
                return_pos = pos + 1;
            }
            break;
        }
        if (len & 0xC0) == 0xC0 {
            if pos + 1 >= data.len() {
                break;
            }
            let ptr = ((len & 0x3F) << 8) | (data[pos + 1] as usize);
            if !jumped {
                return_pos = pos + 2;
            }
            pos = ptr;
            jumped = true;
            hops += 1;
            continue;
        }
        pos += 1;
        if pos + len > data.len() {
            break;
        }
        labels.push(String::from_utf8_lossy(&data[pos..pos + len]).into_owned());
        pos += len;
    }

    let next = if jumped {
        return_pos
    } else {
        (pos + 1).min(data.len())
    };
    (labels.join("."), next)
}

fn read_u16_be(data: &[u8], off: usize) -> Option<u16> {
    if off + 2 > data.len() {
        return None;
    }
    Some(u16::from_be_bytes([data[off], data[off + 1]]))
}

#[derive(Debug, Default)]
pub struct MdnsAccum {
    pub ptrs: Vec<(String, String, String)>, // (service_type, instance, sender_ip)
    pub srvs: HashMap<String, (String, u16)>, // instance -> (target_host, port)
    pub ips: HashMap<String, String>,         // host -> ipv4
    pub txts: HashMap<String, String>,        // instance -> txt summary
}

pub fn parse_mdns_packet(data: &[u8], sender_ip: &str, acc: &mut MdnsAccum) {
    if data.len() < 12 {
        return;
    }
    let Some(qd) = read_u16_be(data, 4) else { return };
    let Some(an) = read_u16_be(data, 6) else { return };
    let Some(ns) = read_u16_be(data, 8) else { return };
    let Some(ar) = read_u16_be(data, 10) else { return };

    let mut off = 12usize;
    for _ in 0..qd {
        if off >= data.len() {
            return;
        }
        let (_, next) = read_dns_name(data, off);
        off = next.saturating_add(4);
    }

    let total_rr = an as usize + ns as usize + ar as usize;
    for _ in 0..total_rr {
        if off >= data.len() {
            break;
        }
        let (name, next_off) = read_dns_name(data, off);
        off = next_off;
        if off + 10 > data.len() {
            break;
        }
        let Some(rtype) = read_u16_be(data, off) else { break };
        let Some(rdlen) = read_u16_be(data, off + 8) else { break };
        off += 10;
        let rdlen = rdlen as usize;
        if off + rdlen > data.len() {
            break;
        }

        match rtype {
            12 => {
                // PTR
                let (target, _) = read_dns_name(data, off);
                if !target.is_empty() {
                    acc.ptrs.push((name, target, sender_ip.to_string()));
                }
            }
            33 if rdlen >= 6 => {
                // SRV
                if let Some(port) = read_u16_be(data, off + 4) {
                    let (target, _) = read_dns_name(data, off + 6);
                    acc.srvs.insert(name, (target, port));
                }
            }
            1 if rdlen == 4 => {
                // A
                let ip = Ipv4Addr::new(data[off], data[off + 1], data[off + 2], data[off + 3]);
                acc.ips.insert(name, ip.to_string());
            }
            16 => {
                // TXT (sequence of length-prefixed strings)
                let mut pos = off;
                let end = off + rdlen;
                let mut kvs = Vec::new();
                while pos < end {
                    let slen = data[pos] as usize;
                    pos += 1;
                    if slen == 0 || pos + slen > end {
                        break;
                    }
                    let txt = String::from_utf8_lossy(&data[pos..pos + slen]).trim().to_string();
                    if !txt.is_empty() && kvs.len() < 4 {
                        kvs.push(txt);
                    }
                    pos += slen;
                }
                if !kvs.is_empty() {
                    acc.txts.insert(name, kvs.join(" · "));
                }
            }
            _ => {}
        }

        off += rdlen;
    }
}

pub fn parse_ssdp_response(raw: &str, sender_ip: &str) -> Option<DiscoveredService> {
    let mut headers: HashMap<String, String> = HashMap::new();
    for line in raw.lines() {
        if let Some((k, v)) = line.split_once(':') {
            let key = k.trim().to_ascii_lowercase();
            let val = v.trim().to_string();
            if !key.is_empty() && !val.is_empty() {
                headers.insert(key, val);
            }
        }
    }
    if headers.is_empty() {
        return None;
    }
    let st = headers
        .get("st")
        .or_else(|| headers.get("nt"))
        .cloned()
        .unwrap_or_else(|| "upnp:rootdevice".to_string());
    let server = headers.get("server").cloned().unwrap_or_default();
    let location = headers.get("location").cloned().unwrap_or_default();

    let port = extract_url_port(&location);
    let name = if !server.is_empty() {
        server
            .split_whitespace()
            .next()
            .unwrap_or(&server)
            .to_string()
    } else {
        let parts: Vec<&str> = st.split(':').collect();
        if parts.len() > 2 {
            parts[parts.len() - 2].to_string()
        } else {
            st.clone()
        }
    };

    let detail = if !location.is_empty() {
        Some(location)
    } else if !server.is_empty() {
        Some(server)
    } else {
        headers.get("usn").cloned()
    };

    Some(DiscoveredService {
        protocol: "SSDP".to_string(),
        name,
        service_type: st,
        ip: sender_ip.to_string(),
        host: None,
        port,
        detail,
    })
}

fn extract_url_port(url: &str) -> Option<u16> {
    let rest = url
        .strip_prefix("http://")
        .or_else(|| url.strip_prefix("https://"))?;
    let authority = rest.split('/').next()?;
    let (_, p) = authority.rsplit_once(':')?;
    p.parse::<u16>().ok()
}

async fn discover_ssdp(duration: Duration) -> Vec<DiscoveredService> {
    let Ok(sock) = UdpSocket::bind(SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, 0)).await else {
        return Vec::new();
    };
    let _ = sock.set_broadcast(true);
    let target = SocketAddrV4::new(Ipv4Addr::new(239, 255, 255, 250), 1900);
    let payload = b"M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: ssdp:all\r\n\r\n";
    let _ = sock.send_to(payload, target).await;

    let mut found: HashMap<String, DiscoveredService> = HashMap::new();
    let deadline = tokio::time::Instant::now() + duration;
    let mut buf = [0u8; 4096];

    loop {
        let rem = deadline.saturating_duration_since(tokio::time::Instant::now());
        if rem.is_zero() {
            break;
        }
        match tokio::time::timeout(rem, sock.recv_from(&mut buf)).await {
            Ok(Ok((n, src))) => {
                let text = String::from_utf8_lossy(&buf[..n]);
                if let Some(svc) = parse_ssdp_response(&text, &src.ip().to_string()) {
                    let key = format!("SSDP|{}|{}|{}", svc.ip, svc.service_type, svc.detail.as_deref().unwrap_or(""));
                    found.insert(key, svc);
                }
            }
            _ => break,
        }
    }
    found.into_values().collect()
}

async fn discover_mdns(duration: Duration, custom_service: Option<String>) -> Vec<DiscoveredService> {
    let Ok(sock) = UdpSocket::bind(SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, 0)).await else {
        return Vec::new();
    };
    let _ = sock.set_multicast_ttl_v4(255);
    let group = SocketAddrV4::new(Ipv4Addr::new(224, 0, 0, 251), 5353);

    for &st in MDNS_SERVICE_TYPES {
        let q = build_mdns_ptr_query(st);
        let _ = sock.send_to(&q, group).await;
    }
    if let Some(custom) = custom_service.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        let full = if custom.ends_with(".local") {
            custom.to_string()
        } else {
            format!("{custom}.local")
        };
        let q = build_mdns_ptr_query(&full);
        let _ = sock.send_to(&q, group).await;
    }

    let mut acc = MdnsAccum::default();
    let deadline = tokio::time::Instant::now() + duration;
    let mut buf = [0u8; 4096];

    loop {
        let rem = deadline.saturating_duration_since(tokio::time::Instant::now());
        if rem.is_zero() {
            break;
        }
        match tokio::time::timeout(rem, sock.recv_from(&mut buf)).await {
            Ok(Ok((n, src))) => {
                parse_mdns_packet(&buf[..n], &src.ip().to_string(), &mut acc);
            }
            _ => break,
        }
    }

    let mut map: HashMap<String, DiscoveredService> = HashMap::new();
    for (stype, instance, sender_ip) in &acc.ptrs {
        if stype == "_services._dns-sd._udp.local" {
            continue;
        }
        let srv = acc.srvs.get(instance);
        let ip = srv
            .and_then(|(host, _)| acc.ips.get(host).cloned())
            .unwrap_or_else(|| sender_ip.clone());
        let suffix = format!(".{stype}");
        let clean_name = instance
            .strip_suffix(&suffix)
            .unwrap_or(instance)
            .to_string();
        let short_type = stype.strip_suffix(".local").unwrap_or(stype).to_string();
        let txt = acc.txts.get(instance).cloned();
        let detail = match (srv.map(|(h, _)| h.as_str()), txt.as_deref()) {
            (Some(h), Some(t)) => Some(format!("{h} · {t}")),
            (Some(h), None) => Some(h.to_string()),
            (None, Some(t)) => Some(t.to_string()),
            (None, None) => None,
        };
        let key = format!("mDNS|{ip}|{short_type}|{clean_name}");
        map.insert(
            key,
            DiscoveredService {
                protocol: "mDNS".to_string(),
                name: if clean_name.is_empty() {
                    instance.clone()
                } else {
                    clean_name
                },
                service_type: short_type,
                ip,
                host: srv.map(|(h, _)| h.clone()),
                port: srv.map(|(_, p)| *p),
                detail,
            },
        );
    }
    map.into_values().collect()
}

pub async fn native_discover_services(
    duration_ms: Option<u64>,
    custom_service: Option<String>,
) -> Result<DiscoveryResult, String> {
    let dur = Duration::from_millis(duration_ms.unwrap_or(2400).clamp(800, 8000));
    let started = Instant::now();

    let (ssdp, mdns) = tokio::join!(discover_ssdp(dur), discover_mdns(dur, custom_service));
    let mut services = Vec::with_capacity(ssdp.len() + mdns.len());
    services.extend(mdns);
    services.extend(ssdp);

    services.sort_by(|a, b| {
        a.protocol
            .cmp(&b.protocol)
            .then_with(|| a.ip.cmp(&b.ip))
            .then_with(|| a.name.to_ascii_lowercase().cmp(&b.name.to_ascii_lowercase()))
    });

    let note = if services.is_empty() {
        Some("未收到局域网组播响应（部分企业/访客 Wi-Fi 会隔离组播流量或禁用 mDNS/UPnP）".to_string())
    } else {
        None
    };

    Ok(DiscoveryResult {
        services,
        elapsed_ms: started.elapsed().as_millis() as u64,
        note,
    })
}

// =============================================================================
// Rogue DHCP Broadcast Probe (UDP 68 -> 255.255.255.255:67)
// =============================================================================

pub fn build_dhcp_discover(xid: u32, mac: [u8; 6]) -> Vec<u8> {
    let mut pkt = vec![0u8; 240];
    pkt[0] = 1; // BOOTREQUEST
    pkt[1] = 1; // Ethernet
    pkt[2] = 6; // MAC length
    pkt[4..8].copy_from_slice(&xid.to_be_bytes());
    pkt[10..12].copy_from_slice(&0x8000u16.to_be_bytes()); // BROADCAST flag so replies broadcast back
    pkt[28..34].copy_from_slice(&mac);
    pkt[236..240].copy_from_slice(&[99, 130, 83, 99]); // DHCP magic cookie
    // Option 53: DHCP Discover (1)
    pkt.extend_from_slice(&[53, 1, 1]);
    // Option 55: Parameter Request List (Mask, Router, DNS, Lease)
    pkt.extend_from_slice(&[55, 4, 1, 3, 6, 51]);
    // Option 255: End
    pkt.push(255);
    pkt
}

pub fn parse_dhcp_offer(
    pkt: &[u8],
    expected_xid: u32,
    source_ip: &str,
) -> Option<DhcpServerOffer> {
    if pkt.len() < 244 || pkt[0] != 2 || pkt[236..240] != [99, 130, 83, 99] {
        return None;
    }
    let xid = u32::from_be_bytes([pkt[4], pkt[5], pkt[6], pkt[7]]);
    if xid != expected_xid {
        return None;
    }
    let offered_ip = Ipv4Addr::new(pkt[16], pkt[17], pkt[18], pkt[19]).to_string();
    let mut is_offer = false;
    let mut server_id: Option<String> = None;
    let mut subnet_mask: Option<String> = None;
    let mut router: Option<String> = None;
    let mut dns_servers = Vec::new();
    let mut lease_sec: Option<u32> = None;

    let mut idx = 240usize;
    while idx < pkt.len() {
        let code = pkt[idx];
        if code == 255 {
            break;
        }
        if code == 0 {
            idx += 1;
            continue;
        }
        if idx + 1 >= pkt.len() {
            break;
        }
        let olen = pkt[idx + 1] as usize;
        let vs = idx + 2;
        let ve = (vs + olen).min(pkt.len());
        let val = &pkt[vs..ve];
        match code {
            53 if val.first() == Some(&2) => is_offer = true,
            54 if val.len() == 4 => {
                server_id = Some(Ipv4Addr::new(val[0], val[1], val[2], val[3]).to_string());
            }
            1 if val.len() == 4 => {
                subnet_mask = Some(Ipv4Addr::new(val[0], val[1], val[2], val[3]).to_string());
            }
            3 if val.len() >= 4 => {
                router = Some(Ipv4Addr::new(val[0], val[1], val[2], val[3]).to_string());
            }
            6 if val.len() >= 4 => {
                for c in val.as_chunks::<4>().0 {
                    dns_servers.push(Ipv4Addr::new(c[0], c[1], c[2], c[3]).to_string());
                }
            }
            51 if val.len() == 4 => {
                lease_sec = Some(u32::from_be_bytes([val[0], val[1], val[2], val[3]]));
            }
            _ => {}
        }
        idx = ve;
    }

    if !is_offer {
        return None;
    }

    Some(DhcpServerOffer {
        server_id: server_id.unwrap_or_else(|| source_ip.to_string()),
        source_ip: source_ip.to_string(),
        offered_ip,
        subnet_mask,
        router,
        dns_servers,
        lease_sec,
    })
}

pub async fn native_rogue_dhcp_probe(timeout_ms: Option<u64>) -> Result<RogueDhcpResult, String> {
    let dur = Duration::from_millis(timeout_ms.unwrap_or(2400).clamp(1000, 6000));
    let started = Instant::now();

    let sock_res = (|| -> Result<UdpSocket, String> {
        let s = socket2::Socket::new(
            socket2::Domain::IPV4,
            socket2::Type::DGRAM,
            Some(socket2::Protocol::UDP),
        )
        .map_err(|e| format!("创建 UDP 套接字失败：{e}"))?;
        let _ = s.set_reuse_address(true);
        let _ = s.set_broadcast(true);
        let _ = s.set_nonblocking(true);
        let bind_addr = std::net::SocketAddr::from(SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, 68));
        s.bind(&bind_addr.into())
            .map_err(|e| format!("绑定 UDP 68 端口受限（需管理员/root 权限或已被系统 DHCP 客户端占用）：{e}"))?;
        let std_udp: std::net::UdpSocket = s.into();
        UdpSocket::from_std(std_udp).map_err(|e| format!("转换异步 UDP 套接字失败：{e}"))
    })();

    let sock = match sock_res {
        Ok(s) => s,
        Err(reason) => {
            return Ok(RogueDhcpResult {
                supported: false,
                rogue_detected: false,
                servers: Vec::new(),
                elapsed_ms: started.elapsed().as_millis() as u64,
                note: Some(reason),
            });
        }
    };

    let seed = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos() as u64)
        .unwrap_or(0x4E50_1234);
    let xid = (seed as u32) ^ 0x4E50_5333;
    // Locally administered unicast synthetic MAC (02:4E:50:xx:xx:xx) so we never disturb host's real lease
    let mac = [
        0x02,
        0x4E,
        0x50,
        ((seed >> 16) & 0xFF) as u8,
        ((seed >> 8) & 0xFF) as u8,
        (seed & 0xFF) as u8,
    ];
    let discover = build_dhcp_discover(xid, mac);
    let bcast = SocketAddrV4::new(Ipv4Addr::BROADCAST, 67);
    if let Err(e) = sock.send_to(&discover, bcast).await {
        return Ok(RogueDhcpResult {
            supported: false,
            rogue_detected: false,
            servers: Vec::new(),
            elapsed_ms: started.elapsed().as_millis() as u64,
            note: Some(format!("发送 DHCPDISCOVER 广播失败：{e}")),
        });
    }

    let mut offers: HashMap<String, DhcpServerOffer> = HashMap::new();
    let deadline = tokio::time::Instant::now() + dur;
    let mut buf = [0u8; 1500];

    loop {
        let rem = deadline.saturating_duration_since(tokio::time::Instant::now());
        if rem.is_zero() {
            break;
        }
        match tokio::time::timeout(rem, sock.recv_from(&mut buf)).await {
            Ok(Ok((n, src))) => {
                if let Some(offer) = parse_dhcp_offer(&buf[..n], xid, &src.ip().to_string()) {
                    offers.insert(offer.server_id.clone(), offer);
                }
            }
            _ => break,
        }
    }

    let mut servers: Vec<DhcpServerOffer> = offers.into_values().collect();
    servers.sort_by(|a, b| a.server_id.cmp(&b.server_id));
    let rogue_detected = servers.len() > 1;
    let note = if rogue_detected {
        Some(format!(
            "警告：同一广播域发现 {} 台 DHCP 服务器同时响应，疑似存在私接小路由器或冲突 DHCP！",
            servers.len()
        ))
    } else if servers.is_empty() {
        Some("广播域内未收到 DHCP Offer（可能采用静态 IP、DHCP Snooping 限速或防火墙拦截 UDP 68）".to_string())
    } else {
        None
    };

    Ok(RogueDhcpResult {
        supported: true,
        rogue_detected,
        servers,
        elapsed_ms: started.elapsed().as_millis() as u64,
        note,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_mdns_ptr_query_with_qu_bit() {
        let pkt = build_mdns_ptr_query("_http._tcp.local");
        assert!(pkt.len() > 16);
        assert_eq!(&pkt[4..6], &[0x00, 0x01]); // QDCOUNT = 1
        assert_eq!(&pkt[pkt.len() - 4..], &[0x00, 0x0c, 0x80, 0x01]); // PTR + QU
    }

    #[test]
    fn parses_ssdp_and_mdns_packets() {
        let ssdp_raw = "HTTP/1.1 200 OK\r\nLOCATION: http://192.168.1.1:1900/rootDesc.xml\r\nSERVER: OpenWrt/23.05 UPnP/1.1 MiniUPnPd/2.3\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n";
        let svc = parse_ssdp_response(ssdp_raw, "192.168.1.1").unwrap();
        assert_eq!(svc.protocol, "SSDP");
        assert_eq!(svc.port, Some(1900));
        assert_eq!(svc.name, "OpenWrt/23.05");

        // Synthetic mDNS response with 1 PTR record: _ssh._tcp.local -> nas._ssh._tcp.local
        let mut resp = vec![0x00, 0x00, 0x84, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00];
        let name_off = resp.len(); // 12
        for lbl in ["_ssh", "_tcp", "local"] {
            resp.push(lbl.len() as u8);
            resp.extend_from_slice(lbl.as_bytes());
        }
        resp.push(0);
        resp.extend_from_slice(&[0x00, 0x0c, 0x00, 0x01, 0x00, 0x00, 0x00, 0x78]);
        // RDATA: "nas" + pointer to name_off (12 -> 0xC00C)
        let rdata = [3u8, b'n', b'a', b's', 0xC0, name_off as u8];
        resp.extend_from_slice(&(rdata.len() as u16).to_be_bytes());
        resp.extend_from_slice(&rdata);

        let mut acc = MdnsAccum::default();
        parse_mdns_packet(&resp, "192.168.1.88", &mut acc);
        assert_eq!(acc.ptrs.len(), 1);
        assert_eq!(acc.ptrs[0].0, "_ssh._tcp.local");
        assert_eq!(acc.ptrs[0].1, "nas._ssh._tcp.local");
    }

    #[test]
    fn builds_dhcp_discover_and_parses_offer() {
        let xid = 0x1122_3344;
        let disc = build_dhcp_discover(xid, [0x02, 0x4e, 0x50, 0x01, 0x02, 0x03]);
        assert!(disc.len() > 245);
        assert_eq!(&disc[236..240], &[99, 130, 83, 99]);

        let mut offer = vec![0u8; 240];
        offer[0] = 2;
        offer[4..8].copy_from_slice(&xid.to_be_bytes());
        offer[16..20].copy_from_slice(&[192, 168, 1, 128]);
        offer[236..240].copy_from_slice(&[99, 130, 83, 99]);
        offer.extend_from_slice(&[53, 1, 2]); // DHCPOFFER
        offer.extend_from_slice(&[54, 4, 192, 168, 1, 1]); // Server ID
        offer.extend_from_slice(&[1, 4, 255, 255, 255, 0]); // Mask
        offer.extend_from_slice(&[3, 4, 192, 168, 1, 1]); // Router
        offer.extend_from_slice(&[6, 8, 223, 5, 5, 5, 119, 29, 29, 29]); // DNS
        offer.extend_from_slice(&[51, 4, 0, 0, 0x0e, 0x10]); // 3600s
        offer.push(255);

        let parsed = parse_dhcp_offer(&offer, xid, "192.168.1.1").unwrap();
        assert_eq!(parsed.server_id, "192.168.1.1");
        assert_eq!(parsed.offered_ip, "192.168.1.128");
        assert_eq!(parsed.subnet_mask.as_deref(), Some("255.255.255.0"));
        assert_eq!(parsed.router.as_deref(), Some("192.168.1.1"));
        assert_eq!(parsed.dns_servers, vec!["223.5.5.5", "119.29.29.29"]);
        assert_eq!(parsed.lease_sec, Some(3600));
    }
}

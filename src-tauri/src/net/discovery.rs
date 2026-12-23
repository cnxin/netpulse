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

#[tauri::command]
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
}

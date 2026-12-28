pub mod batch_ops;
pub mod bench;
pub mod capture;
pub mod discovery;
pub mod file_server;
pub mod http_proxy;
pub mod http_timing;
pub mod icp;
pub mod ip_matrix;
pub mod monitor;
pub mod mtr;
pub mod ping;
pub mod proxy_check;
pub mod routes_ports;
pub mod scanner;
pub mod shark;
pub mod snmp;
pub mod socket_debug;
pub mod sysinfo;
pub mod syslog;
pub mod terminal;
pub mod tls_cert;
pub mod topology;
pub mod twamp;
pub mod wifi;
pub mod wol_pmtud;

use std::net::Ipv4Addr;

#[cfg(target_os = "windows")]
pub const CREATE_NO_WINDOW: u32 = 0x0800_0000;

/// Strict allowlist validator before passing a hostname/IP to OS commands or sockets.
pub fn validate_host(raw: &str) -> Result<String, String> {
    let s = raw.trim();
    if s.is_empty() {
        return Err("目标主机不能为空".to_string());
    }
    if s.len() > 253 {
        return Err("目标主机长度超过 253 字符上限".to_string());
    }
    if s.starts_with('-') {
        return Err("目标主机不能以 '-' 开头".to_string());
    }
    if !s
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_' | ':' | '%'))
    {
        return Err(format!("目标主机包含非法字符：{s}"));
    }
    Ok(s.to_string())
}

/// Parses an IPv4 CIDR (e.g. `192.168.1.0/24`) and returns `(network, prefix, hosts)`.
/// Enforces a safety cap of `/20` (4094 hosts) for interactive LAN scanning.
pub fn parse_ipv4_cidr(raw: &str, max_hosts: usize) -> Result<(Ipv4Addr, u8, Vec<Ipv4Addr>), String> {
    let s = raw.trim();
    let (ip_str, prefix_str) = s
        .split_once('/')
        .ok_or_else(|| "请输入合法的 IPv4 CIDR（例如 192.168.1.0/24）".to_string())?;
    let ip: Ipv4Addr = ip_str
        .trim()
        .parse()
        .map_err(|_| format!("无效的 IPv4 地址：{ip_str}"))?;
    let prefix: u8 = prefix_str
        .trim()
        .parse()
        .map_err(|_| format!("无效的子网前缀：/{prefix_str}"))?;
    if prefix > 32 {
        return Err("IPv4 子网前缀必须在 0–32 之间".to_string());
    }
    if prefix < 20 {
        return Err("为避免扫描风暴，局域网扫描网段最大支持 /20（最多 4094 台主机）".to_string());
    }
    let ip_u32 = u32::from(ip);
    let mask = if prefix == 0 {
        0u32
    } else {
        !0u32 << (32 - prefix)
    };
    let net_u32 = ip_u32 & mask;
    let bcast_u32 = net_u32 | !mask;

    let mut hosts = Vec::new();
    if prefix == 32 {
        hosts.push(Ipv4Addr::from(net_u32));
    } else if prefix == 31 {
        hosts.push(Ipv4Addr::from(net_u32));
        hosts.push(Ipv4Addr::from(bcast_u32));
    } else {
        let count = (bcast_u32 - net_u32).saturating_sub(1) as usize;
        if count > max_hosts {
            return Err(format!(
                "目标网段包含 {count} 台主机，超过单次扫描上限 {max_hosts}，请缩小掩码范围"
            ));
        }
        hosts.reserve(count);
        for addr in (net_u32 + 1)..bcast_u32 {
            hosts.push(Ipv4Addr::from(addr));
        }
    }
    Ok((Ipv4Addr::from(net_u32), prefix, hosts))
}

/// Applies `CREATE_NO_WINDOW` on Windows so spawned system utilities never flash a console.
#[allow(unused_variables)]
pub fn configure_hidden_command(cmd: &mut tokio::process::Command) {
    #[cfg(target_os = "windows")]
    {
        cmd.creation_flags(CREATE_NO_WINDOW);
    }
}

/// Decodes raw stdout/stderr bytes from OS CLI tools (`route`, `netsh`, `ping`, `tracert`, `tasklist`).
/// Tries strict UTF-8 first; if invalid UTF-8 is encountered (such as Simplified Chinese Windows CP936/GBK),
/// decodes using GB18030 (a full superset of GBK) instead of producing `U+FFFD` replacement mojibake.
pub fn decode_os_bytes(bytes: &[u8]) -> String {
    if let Ok(s) = std::str::from_utf8(bytes) {
        return s.to_string();
    }
    let (decoded, _, had_errors) = encoding_rs::GB18030.decode(bytes);
    if !had_errors {
        return decoded.into_owned();
    }
    #[cfg(target_os = "windows")]
    {
        decoded.into_owned()
    }
    #[cfg(not(target_os = "windows"))]
    {
        String::from_utf8_lossy(bytes).into_owned()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decodes_utf8_and_chinese_windows_gbk_bytes() {
        assert_eq!(decode_os_bytes("在链路上".as_bytes()), "在链路上");
        // Exact GBK bytes for "在链路上" emitted by Simplified Chinese Windows `route print -4`.
        // Note 0xC2 0xB7 ("路" in GBK) is U+00B7 ('·') in UTF-8, which caused `·` under lossy UTF-8.
        let gbk_on_link = b"\xd4\xda\xc1\xb4\xc2\xb7\xc9\xcf";
        assert_eq!(decode_os_bytes(gbk_on_link), "在链路上");
    }

    #[test]
    fn validates_hosts_strictly() {
        assert_eq!(validate_host("223.5.5.5").unwrap(), "223.5.5.5");
        assert_eq!(validate_host("github.com").unwrap(), "github.com");
        assert_eq!(validate_host("2400:3200::1").unwrap(), "2400:3200::1");
        assert!(validate_host("").is_err());
        assert!(validate_host("-c 1 1.1.1.1").is_err());
        assert!(validate_host("1.1.1.1; rm -rf /").is_err());
        assert!(validate_host("a b.com").is_err());
    }

    #[test]
    fn parses_ipv4_cidr_and_enforces_limits() {
        let (net, prefix, hosts) = parse_ipv4_cidr("192.168.1.42/24", 1024).unwrap();
        assert_eq!(net, Ipv4Addr::new(192, 168, 1, 0));
        assert_eq!(prefix, 24);
        assert_eq!(hosts.len(), 254);
        assert_eq!(hosts[0], Ipv4Addr::new(192, 168, 1, 1));
        assert_eq!(*hosts.last().unwrap(), Ipv4Addr::new(192, 168, 1, 254));

        assert!(parse_ipv4_cidr("10.0.0.0/8", 1024).is_err());
        assert!(parse_ipv4_cidr("192.168.0.0/21", 1024).is_err());
    }
}

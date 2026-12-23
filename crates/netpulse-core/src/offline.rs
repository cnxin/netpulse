use serde::Serialize;
use std::net::Ipv4Addr;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SubnetCalcResult {
    pub input: String,
    pub ip: String,
    pub prefix: u8,
    pub netmask: String,
    pub wildcard: String,
    pub network: String,
    pub broadcast: String,
    pub first_host: String,
    pub last_host: String,
    pub total_addresses: u64,
    pub usable_hosts: u64,
    pub ip_class: String,
    pub is_private: bool,
    pub cidr: String,
    pub binary_ip: String,
    pub binary_mask: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MacConvertResult {
    pub input: String,
    pub oui: String,
    pub vendor: Option<String>,
    pub colon_upper: String,
    pub colon_lower: String,
    pub dash_upper: String,
    pub dash_lower: String,
    pub cisco_dot: String,
    pub huawei_dash4: String,
    pub bare_upper: String,
    pub bare_lower: String,
    pub is_unicast: bool,
    pub is_locally_administered: bool,
    pub eui64_ipv6_suffix: String,
}

pub fn calc_ipv4_subnet(input: &str) -> Result<SubnetCalcResult, String> {
    let raw = input.trim();
    let (ip_part, mask_part) = raw
        .split_once('/')
        .ok_or_else(|| "请输入合法 IPv4 CIDR，例如 192.168.10.25/24 或 10.0.0.1/255.255.255.0".to_string())?;

    let ip: Ipv4Addr = ip_part
        .trim()
        .parse()
        .map_err(|_| format!("无效 IPv4 地址：{ip_part}"))?;

    let prefix: u8 = if let Ok(p) = mask_part.trim().parse::<u8>() {
        if p > 32 {
            return Err("子网前缀长度必须在 0–32 之间".to_string());
        }
        p
    } else if let Ok(mask_ip) = mask_part.trim().parse::<Ipv4Addr>() {
        let bits = u32::from(mask_ip);
        let leading = bits.leading_ones() as u8;
        let expected = if leading == 0 {
            0u32
        } else {
            !0u32 << (32 - leading)
        };
        if bits != expected {
            return Err(format!("非法非连续子网掩码：{mask_part}"));
        }
        leading
    } else {
        return Err(format!("无效子网掩码或前缀：/{mask_part}"));
    };

    let ip_u32 = u32::from(ip);
    let mask_u32 = if prefix == 0 {
        0u32
    } else {
        !0u32 << (32 - prefix)
    };
    let wildcard_u32 = !mask_u32;
    let net_u32 = ip_u32 & mask_u32;
    let bcast_u32 = net_u32 | wildcard_u32;

    let total_addresses = 1u64 << (32 - prefix);
    let (first_u32, last_u32, usable_hosts) = match prefix {
        32 => (net_u32, net_u32, 1),
        31 => (net_u32, bcast_u32, 2),
        _ => (
            net_u32.saturating_add(1),
            bcast_u32.saturating_sub(1),
            total_addresses.saturating_sub(2),
        ),
    };

    let oct0 = ip.octets()[0];
    let ip_class = match oct0 {
        0..=127 => "A",
        128..=191 => "B",
        192..=223 => "C",
        224..=239 => "D (组播)",
        _ => "E (保留)",
    }
    .to_string();

    let is_private = ip.is_private() || ip.is_loopback() || ip.is_link_local();
    let net_addr = Ipv4Addr::from(net_u32);

    Ok(SubnetCalcResult {
        input: raw.to_string(),
        ip: ip.to_string(),
        prefix,
        netmask: Ipv4Addr::from(mask_u32).to_string(),
        wildcard: Ipv4Addr::from(wildcard_u32).to_string(),
        network: net_addr.to_string(),
        broadcast: Ipv4Addr::from(bcast_u32).to_string(),
        first_host: Ipv4Addr::from(first_u32).to_string(),
        last_host: Ipv4Addr::from(last_u32).to_string(),
        total_addresses,
        usable_hosts,
        ip_class,
        is_private,
        cidr: format!("{net_addr}/{prefix}"),
        binary_ip: format_u32_binary(ip_u32),
        binary_mask: format_u32_binary(mask_u32),
    })
}

fn format_u32_binary(v: u32) -> String {
    let b = v.to_be_bytes();
    format!("{:08b}.{:08b}.{:08b}.{:08b}", b[0], b[1], b[2], b[3])
}

pub fn convert_mac_address(input: &str) -> Result<MacConvertResult, String> {
    let hex_only: String = input
        .chars()
        .filter(|c| c.is_ascii_hexdigit())
        .collect();
    if hex_only.len() != 12 {
        return Err(format!(
            "无效 MAC 地址（需要 12 位十六进制字符，当前识别到 {} 位）：{}",
            hex_only.len(),
            input.trim()
        ));
    }
    let lower = hex_only.to_ascii_lowercase();
    let upper = hex_only.to_ascii_uppercase();

    let mut bytes = [0u8; 6];
    for i in 0..6 {
        bytes[i] = u8::from_str_radix(&lower[i * 2..i * 2 + 2], 16)
            .map_err(|_| "解析 MAC 十六进制字节失败".to_string())?;
    }

    let colon_upper = format!(
        "{:02X}:{:02X}:{:02X}:{:02X}:{:02X}:{:02X}",
        bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5]
    );
    let colon_lower = colon_upper.to_ascii_lowercase();
    let dash_upper = colon_upper.replace(':', "-");
    let dash_lower = colon_lower.replace(':', "-");
    let cisco_dot = format!("{}.{}.{}", &lower[0..4], &lower[4..8], &lower[8..12]);
    let huawei_dash4 = format!("{}-{}-{}", &lower[0..4], &lower[4..8], &lower[8..12]);
    let oui = format!("{:02X}:{:02X}:{:02X}", bytes[0], bytes[1], bytes[2]);
    let vendor = lookup_oui_vendor(&oui);

    let is_unicast = (bytes[0] & 0x01) == 0;
    let is_locally_administered = (bytes[0] & 0x02) != 0;

    // RFC 4291 Modified EUI-64 interface identifier
    let b0_flipped = bytes[0] ^ 0x02;
    let eui64_ipv6_suffix = format!(
        "fe80::{:02x}{:02x}:{:02x}ff:fe{:02x}:{:02x}{:02x}",
        b0_flipped, bytes[1], bytes[2], bytes[3], bytes[4], bytes[5]
    );

    Ok(MacConvertResult {
        input: input.trim().to_string(),
        oui,
        vendor,
        colon_upper,
        colon_lower,
        dash_upper,
        dash_lower,
        cisco_dot,
        huawei_dash4,
        bare_upper: upper,
        bare_lower: lower,
        is_unicast,
        is_locally_administered,
        eui64_ipv6_suffix,
    })
}

/// Built-in offline OUI vendor prefix table covering common network gear & servers.
pub fn lookup_oui_vendor(mac_or_oui: &str) -> Option<String> {
    let hex: String = mac_or_oui
        .chars()
        .filter(|c| c.is_ascii_hexdigit())
        .take(6)
        .collect::<String>()
        .to_ascii_uppercase();
    if hex.len() < 6 {
        return None;
    }
    let vendor = match hex.as_str() {
        "00000C" | "000142" | "001B54" | "002699" | "3C08F6" | "F4CFE2" => "Cisco Systems",
        "00E0FC" | "001882" | "00259E" | "083571" | "286ED4" | "4846FB" | "70723C" | "8828B3" | "D46AA8" => "Huawei Technologies",
        "000FE2" | "3822D6" | "3CE5A6" | "58696C" | "70F96D" | "C4CAD9" => "H3C (New H3C)",
        "000585" | "0010DB" | "28C0DA" | "54E032" | "841888" => "Juniper Networks",
        "001A4D" | "00D0F8" | "58696E" | "800588" | "C470AB" => "Ruijie Networks",
        "48A98A" | "64D154" | "B869F4" | "CC2DE0" | "D401C3" | "E48D8C" => "MikroTik",
        "0418D6" | "18E829" | "24A43C" | "44D9E7" | "7483C2" | "F09FC2" => "Ubiquiti",
        "001D0F" | "14CC20" | "50C7BF" | "6032B1" | "B0BE76" | "C025E9" => "TP-Link",
        "001132" | "9009D0" => "Synology",
        "00089B" | "245EBE" => "QNAP",
        "005056" | "000C29" | "000569" => "VMware",
        "080027" => "Oracle VirtualBox",
        "525400" => "QEMU / KVM",
        "00155D" => "Microsoft Hyper-V",
        "B827EB" | "DCA632" | "E45F01" | "2CCF67" => "Raspberry Pi",
        "0017F2" | "3C15C2" | "ACDE48" | "F01898" => "Apple",
        "001B21" | "3C970E" | "A4BF01" | "F46D04" => "Intel",
        "00E04C" | "52544C" => "Realtek",
        "001422" | "180373" | "B8CA3A" | "F01FAF" => "Dell",
        "001CC4" | "3CA82A" | "9C8E99" => "HPE / Aruba",
        "286C07" | "34CE00" | "640980" | "7C49EB" => "Xiaomi",
        _ => return None,
    };
    Some(vendor.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn calculates_subnet_with_prefix_and_mask() {
        let r = calc_ipv4_subnet("192.168.10.42/24").unwrap();
        assert_eq!(r.network, "192.168.10.0");
        assert_eq!(r.broadcast, "192.168.10.255");
        assert_eq!(r.first_host, "192.168.10.1");
        assert_eq!(r.last_host, "192.168.10.254");
        assert_eq!(r.usable_hosts, 254);
        assert_eq!(r.netmask, "255.255.255.0");
        assert_eq!(r.wildcard, "0.0.0.255");
        assert!(r.is_private);

        let r2 = calc_ipv4_subnet("10.1.2.3/255.255.252.0").unwrap();
        assert_eq!(r2.prefix, 22);
        assert_eq!(r2.cidr, "10.1.0.0/22");
        assert_eq!(r2.usable_hosts, 1022);

        assert!(calc_ipv4_subnet("10.0.0.1/255.0.255.0").is_err());
    }

    #[test]
    fn converts_mac_including_huawei_dash4_format() {
        let m = convert_mac_address("0835-712e-4913").unwrap();
        assert_eq!(m.colon_upper, "08:35:71:2E:49:13");
        assert_eq!(m.dash_lower, "08-35-71-2e-49-13");
        assert_eq!(m.cisco_dot, "0835.712e.4913");
        assert_eq!(m.huawei_dash4, "0835-712e-4913");
        assert_eq!(m.bare_upper, "0835712E4913");
        assert_eq!(m.eui64_ipv6_suffix, "fe80::0a35:71ff:fe2e:4913");
        assert!(m.is_unicast);
        assert!(!m.is_locally_administered);
    }
}

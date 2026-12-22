use std::net::{Ipv4Addr, SocketAddr};
use std::time::{Duration, Instant};

use serde::Serialize;
use tokio::net::UdpSocket;
use tokio::process::Command;

use super::{configure_hidden_command, validate_host};

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WolResult {
    pub mac_normalized: String,
    pub target_addr: String,
    pub bytes_sent: usize,
    pub packet_preview_hex: String,
    pub message: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PmtudStep {
    pub payload_bytes: u16,
    pub mtu_bytes: u16,
    pub ok: bool,
    pub rtt_ms: Option<f64>,
    pub note: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PmtudResult {
    pub host: String,
    pub discovered_mtu: u16,
    pub recommended_mss: u16,
    pub max_tested_mtu: u16,
    pub elapsed_ms: u64,
    pub steps: Vec<PmtudStep>,
}

/// Parses any MAC format (`AA:BB:CC:DD:EE:FF`, `AA-BB-CC-DD-EE-FF`, `0835-712e-4913`, `0835.712e.4913`, `0835712e4913`).
pub fn parse_mac_bytes(raw: &str) -> Result<[u8; 6], String> {
    let hex_only: String = raw
        .chars()
        .filter(|c| c.is_ascii_hexdigit())
        .collect();
    if hex_only.len() != 12 {
        return Err("MAC 地址格式无效（需要 12 位十六进制字符，如 08:35:71:2E:49:13 或 0835-712e-4913）".to_string());
    }
    let mut bytes = [0u8; 6];
    for i in 0..6 {
        bytes[i] = u8::from_str_radix(&hex_only[i * 2..i * 2 + 2], 16)
            .map_err(|_| "MAC 地址解析失败".to_string())?;
    }
    Ok(bytes)
}

pub fn build_wol_magic_packet(mac: [u8; 6]) -> [u8; 102] {
    let mut pkt = [0u8; 102];
    pkt[..6].fill(0xFF);
    for i in 0..16 {
        let start = 6 + i * 6;
        pkt[start..start + 6].copy_from_slice(&mac);
    }
    pkt
}

#[tauri::command]
pub async fn native_wol(
    mac: String,
    broadcast_ip: Option<String>,
    port: Option<u16>,
) -> Result<WolResult, String> {
    let mac_bytes = parse_mac_bytes(&mac)?;
    let mac_normalized = mac_bytes
        .iter()
        .map(|b| format!("{b:02X}"))
        .collect::<Vec<_>>()
        .join(":");

    let bcast_str = broadcast_ip
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("255.255.255.255");
    let bcast_ip: Ipv4Addr = bcast_str
        .parse()
        .map_err(|_| format!("无效的广播 IPv4 地址：{bcast_str}"))?;
    let udp_port = port.unwrap_or(9);
    if udp_port == 0 {
        return Err("UDP 端口必须在 1–65535 之间".to_string());
    }

    let packet = build_wol_magic_packet(mac_bytes);
    let sock = UdpSocket::bind("0.0.0.0:0")
        .await
        .map_err(|e| format!("创建 UDP 套接字失败：{e}"))?;
    sock.set_broadcast(true)
        .map_err(|e| format!("启用 UDP 广播权限失败：{e}"))?;

    let target = SocketAddr::from((bcast_ip, udp_port));
    let sent = sock
        .send_to(&packet, target)
        .await
        .map_err(|e| format!("发送 WOL 魔术包失败：{e}"))?;

    let preview = packet[..18]
        .iter()
        .map(|b| format!("{b:02X}"))
        .collect::<Vec<_>>()
        .join(" ");

    Ok(WolResult {
        mac_normalized,
        target_addr: target.to_string(),
        bytes_sent: sent,
        packet_preview_hex: format!("{preview} ... (共 {sent} 字节)"),
        message: format!("已向 {target} 发送标准 102 字节 WOL 魔术包"),
    })
}

async fn probe_df_payload(host: &str, payload: u16, timeout_ms: u64) -> (bool, Option<f64>, String) {
    let started = Instant::now();
    let payload_str = payload.to_string();
    let mut cmd = if cfg!(target_os = "windows") {
        let mut c = Command::new("ping");
        c.args(["-n", "1", "-f", "-l", &payload_str, "-w", &timeout_ms.to_string(), host]);
        c
    } else if cfg!(target_os = "macos") {
        let mut c = Command::new("/sbin/ping");
        c.args(["-c", "1", "-D", "-s", &payload_str, "-W", &timeout_ms.to_string(), host]);
        c
    } else if cfg!(target_os = "android") {
        let sec = timeout_ms.div_ceil(1000).max(1).to_string();
        let mut c = Command::new("/system/bin/ping");
        c.args(["-c", "1", "-M", "do", "-s", &payload_str, "-W", &sec, host]);
        c
    } else {
        let sec = timeout_ms.div_ceil(1000).max(1).to_string();
        let mut c = Command::new("ping");
        c.args(["-c", "1", "-M", "do", "-s", &payload_str, "-W", &sec, host]);
        c
    };
    configure_hidden_command(&mut cmd);

    let out = match tokio::time::timeout(Duration::from_millis(timeout_ms + 1200), cmd.output()).await {
        Ok(Ok(o)) => o,
        Ok(Err(e)) => return (false, None, format!("执行系统 ping 失败：{e}")),
        Err(_) => return (false, None, "探测超时".to_string()),
    };
    let stdout = String::from_utf8_lossy(&out.stdout).to_string();
    let stderr = String::from_utf8_lossy(&out.stderr).to_string();
    let combined = format!("{stdout}\n{stderr}").to_ascii_lowercase();
    let rtt = (started.elapsed().as_secs_f64() * 1000.0 * 100.0).round() / 100.0;

    if out.status.success() {
        return (true, Some(rtt), "不分片通过".to_string());
    }
    let note = if combined.contains("fragment")
        || combined.contains("message too long")
        || combined.contains("需要拆分")
        || combined.contains("mtu")
    {
        "需要分片（超出路径 MTU）".to_string()
    } else {
        "丢包或不可达".to_string()
    };
    (false, None, note)
}

#[tauri::command]
pub async fn native_pmtud(
    host: String,
    max_mtu: Option<u16>,
    timeout_ms: Option<u64>,
) -> Result<PmtudResult, String> {
    let clean_host = validate_host(&host)?;
    if cfg!(target_os = "ios") {
        return Err("iOS 系统沙盒限制调用系统 DF Ping 探测，请在桌面端或 Android 端使用".to_string());
    }
    let max_m = max_mtu.unwrap_or(1500).clamp(576, 9200);
    let per_probe_ms = timeout_ms.unwrap_or(1500).clamp(500, 4000);
    let started = Instant::now();

    let mut steps = Vec::new();
    let mut low: u16 = 68 - 28; // minimum payload (MTU 68)
    let mut high: u16 = max_m.saturating_sub(28);

    // Quick upper-bound check first (1500 or 9000 often passes immediately!)
    let (top_ok, top_rtt, top_note) = probe_df_payload(&clean_host, high, per_probe_ms).await;
    steps.push(PmtudStep {
        payload_bytes: high,
        mtu_bytes: high + 28,
        ok: top_ok,
        rtt_ms: top_rtt,
        note: top_note,
    });
    if top_ok {
        let mtu = high + 28;
        return Ok(PmtudResult {
            host: clean_host,
            discovered_mtu: mtu,
            recommended_mss: mtu.saturating_sub(40),
            max_tested_mtu: max_m,
            elapsed_ms: started.elapsed().as_millis() as u64,
            steps,
        });
    }

    // Verify base connectivity with small packet before binary search
    let (base_ok, base_rtt, base_note) = probe_df_payload(&clean_host, low, per_probe_ms).await;
    steps.push(PmtudStep {
        payload_bytes: low,
        mtu_bytes: low + 28,
        ok: base_ok,
        rtt_ms: base_rtt,
        note: base_note,
    });
    if !base_ok {
        return Err("目标主机对基础 ICMP 包无响应，无法完成路径 MTU 探测（可能禁 Ping 或网络不可达）".to_string());
    }

    // Binary search for exact maximum non-fragmenting payload
    high = high.saturating_sub(1);
    while low < high {
        let mid = low + (high - low).div_ceil(2);
        let (ok, rtt, note) = probe_df_payload(&clean_host, mid, per_probe_ms).await;
        steps.push(PmtudStep {
            payload_bytes: mid,
            mtu_bytes: mid + 28,
            ok,
            rtt_ms: rtt,
            note,
        });
        if ok {
            low = mid;
        } else {
            high = mid.saturating_sub(1);
        }
    }

    let discovered_mtu = low + 28;
    Ok(PmtudResult {
        host: clean_host,
        discovered_mtu,
        recommended_mss: discovered_mtu.saturating_sub(40),
        max_tested_mtu: max_m,
        elapsed_ms: started.elapsed().as_millis() as u64,
        steps,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_all_mac_formats_and_builds_magic_packet() {
        let m1 = parse_mac_bytes("08:35:71:2e:49:13").unwrap();
        let m2 = parse_mac_bytes("0835-712e-4913").unwrap();
        let m3 = parse_mac_bytes("0835.712E.4913").unwrap();
        assert_eq!(m1, m2);
        assert_eq!(m2, m3);
        assert!(parse_mac_bytes("1234").is_err());

        let pkt = build_wol_magic_packet(m1);
        assert_eq!(pkt.len(), 102);
        assert_eq!(&pkt[..6], &[0xFF; 6]);
        assert_eq!(&pkt[6..12], &m1);
        assert_eq!(&pkt[96..102], &m1);
    }
}

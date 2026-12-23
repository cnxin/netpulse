use std::collections::HashMap;
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
use std::time::Duration;
use std::time::Instant;

use serde::Serialize;
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
use tokio::process::Command;

#[cfg(any(target_os = "windows", target_os = "linux"))]
use super::configure_hidden_command;
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
use super::decode_os_bytes;
use crate::offline::lookup_oui_vendor;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WifiCurrentLink {
    pub interface: Option<String>,
    pub mac_address: Option<String>,
    pub country_code: Option<String>,
    pub ssid: Option<String>,
    pub bssid: Option<String>,
    pub phy_mode: Option<String>,
    pub security: Option<String>,
    pub channel: Option<u16>,
    pub band: Option<String>, // "2.4 GHz" | "5 GHz" | "6 GHz"
    pub width_mhz: Option<u16>,
    pub rssi_dbm: Option<i32>,
    pub noise_dbm: Option<i32>,
    pub snr_db: Option<i32>,
    pub signal_pct: Option<u8>,
    pub tx_rate_mbps: Option<f64>,
    pub mcs_index: Option<u8>,
    pub connected: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WifiNetworkEntry {
    pub ssid: String,
    pub bssid: Option<String>,
    pub vendor: Option<String>,
    pub channel: u16,
    pub band: String,
    pub width_mhz: Option<u16>,
    pub rssi_dbm: i32,
    pub noise_dbm: Option<i32>,
    pub signal_pct: u8,
    pub security: String,
    pub phy_mode: String,
    pub is_current: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ChannelCongestionRow {
    pub channel: u16,
    pub band: String,
    pub ap_count: usize,
    pub overlap_count: usize,
    pub interference_score: u32, // 0 (clean) .. 100 (congested)
    pub rating: String,          // "优质" | "良好" | "拥挤"
    pub recommended: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WifiAnalysisResult {
    pub os: String,
    pub supported: bool,
    pub current: WifiCurrentLink,
    pub networks: Vec<WifiNetworkEntry>,
    pub channels_2g: Vec<ChannelCongestionRow>,
    pub channels_5g: Vec<ChannelCongestionRow>,
    pub recommended_2g: Vec<u16>,
    pub recommended_5g: Vec<u16>,
    pub elapsed_ms: u64,
    pub note: Option<String>,
}

pub fn rssi_to_percent(rssi: i32) -> u8 {
    if rssi >= -50 {
        100
    } else if rssi <= -100 {
        0
    } else {
        ((rssi + 100) * 2).clamp(0, 100) as u8
    }
}

pub fn percent_to_rssi(pct: u8) -> i32 {
    -100 + (pct.min(100) as i32) / 2
}

pub fn band_from_channel(ch: u16, hint: Option<&str>) -> String {
    if let Some(h) = hint {
        let low = h.to_ascii_lowercase();
        if low.contains("6ghz") || low.contains("6 ghz") {
            return "6 GHz".to_string();
        }
        if low.contains("5ghz") || low.contains("5 ghz") {
            return "5 GHz".to_string();
        }
        if low.contains("2ghz") || low.contains("2.4") {
            return "2.4 GHz".to_string();
        }
    }
    if ch <= 14 {
        "2.4 GHz".to_string()
    } else {
        "5 GHz".to_string()
    }
}

/// Computes overlapping-channel congestion scores for 2.4 GHz (ch 1–13) and 5 GHz standard channels.
pub fn analyze_channels(
    networks: &[WifiNetworkEntry],
) -> (Vec<ChannelCongestionRow>, Vec<ChannelCongestionRow>, Vec<u16>, Vec<u16>) {
    // 2.4 GHz: 20 MHz channel spans ±2 channels (±10 MHz) with adjacent overlap out to ±4
    let mut rows_2g = Vec::with_capacity(13);
    for ch in 1u16..=13 {
        let mut ap_count = 0usize;
        let mut overlap_count = 0usize;
        let mut load = 0.0f64;
        for net in networks.iter().filter(|n| n.band == "2.4 GHz" && n.channel > 0) {
            let dist = ch.abs_diff(net.channel);
            if dist == 0 {
                ap_count += 1;
            }
            let weight = match dist {
                0 => 1.0,
                1 => 0.80,
                2 => 0.55,
                3 => 0.30,
                4 => 0.12,
                _ => 0.0,
            };
            if weight > 0.0 {
                if dist > 0 {
                    overlap_count += 1;
                }
                let sig_factor = ((net.rssi_dbm + 100).clamp(5, 65) as f64) / 50.0;
                load += weight * sig_factor * 24.0;
            }
        }
        let score = load.round().clamp(0.0, 100.0) as u32;
        let rating = if score <= 25 {
            "优质"
        } else if score <= 60 {
            "良好"
        } else {
            "拥挤"
        }
        .to_string();
        rows_2g.push(ChannelCongestionRow {
            channel: ch,
            band: "2.4 GHz".to_string(),
            ap_count,
            overlap_count,
            interference_score: score,
            rating,
            recommended: false,
        });
    }

    // Prefer non-overlapping 1 / 6 / 11 for 2.4 GHz recommendations
    let mut cand_2g: Vec<(u16, u32)> = [1u16, 6, 11]
        .iter()
        .filter_map(|&ch| {
            rows_2g
                .iter()
                .find(|r| r.channel == ch)
                .map(|r| (ch, r.interference_score))
        })
        .collect();
    cand_2g.sort_by_key(|&(_, score)| score);
    let recommended_2g: Vec<u16> = cand_2g.iter().take(2).map(|&(ch, _)| ch).collect();
    for r in &mut rows_2g {
        if recommended_2g.contains(&r.channel) {
            r.recommended = true;
        }
    }

    // 5 GHz standard channels (UNII-1 + UNII-2A + UNII-3)
    const CHANNELS_5G: [u16; 13] = [36, 40, 44, 48, 52, 56, 60, 64, 149, 153, 157, 161, 165];
    let mut rows_5g = Vec::with_capacity(CHANNELS_5G.len());
    for &ch in &CHANNELS_5G {
        let mut ap_count = 0usize;
        let mut overlap_count = 0usize;
        let mut load = 0.0f64;
        for net in networks.iter().filter(|n| n.band == "5 GHz" && n.channel > 0) {
            let dist = ch.abs_diff(net.channel);
            let half_span = match net.width_mhz.unwrap_or(40) {
                160 => 14,
                80 => 6,
                40 => 4,
                _ => 0,
            };
            if dist == 0 {
                ap_count += 1;
                let sig_factor = ((net.rssi_dbm + 100).clamp(5, 65) as f64) / 50.0;
                load += sig_factor * 26.0;
            } else if dist <= half_span {
                overlap_count += 1;
                let sig_factor = ((net.rssi_dbm + 100).clamp(5, 65) as f64) / 50.0;
                load += sig_factor * 14.0;
            }
        }
        let score = load.round().clamp(0.0, 100.0) as u32;
        let rating = if score <= 25 {
            "优质"
        } else if score <= 60 {
            "良好"
        } else {
            "拥挤"
        }
        .to_string();
        rows_5g.push(ChannelCongestionRow {
            channel: ch,
            band: "5 GHz".to_string(),
            ap_count,
            overlap_count,
            interference_score: score,
            rating,
            recommended: false,
        });
    }

    // Prefer non-DFS UNII-1 & UNII-3 channels (36-48, 149-165)
    let mut cand_5g: Vec<(u16, u32)> = rows_5g
        .iter()
        .filter(|r| matches!(r.channel, 36 | 40 | 44 | 48 | 149 | 153 | 157 | 161 | 165))
        .map(|r| (r.channel, r.interference_score))
        .collect();
    cand_5g.sort_by_key(|&(_, score)| score);
    let recommended_5g: Vec<u16> = cand_5g.iter().take(3).map(|&(ch, _)| ch).collect();
    for r in &mut rows_5g {
        if recommended_5g.contains(&r.channel) {
            r.recommended = true;
        }
    }

    (rows_2g, rows_5g, recommended_2g, recommended_5g)
}

fn parse_channel_detail(raw: &str) -> (Option<u16>, Option<String>, Option<u16>) {
    // e.g. `40 (5GHz, 160MHz)` or `10 (2GHz, 20MHz)` or `149`
    let ch = raw
        .split(|c: char| !c.is_ascii_digit())
        .find(|s| !s.is_empty())
        .and_then(|s| s.parse::<u16>().ok());
    let band = ch.map(|c| band_from_channel(c, Some(raw)));
    let width = raw
        .split(|c: char| !c.is_ascii_alphanumeric())
        .find_map(|tok| {
            let low = tok.to_ascii_lowercase();
            low.strip_suffix("mhz").and_then(|n| n.parse::<u16>().ok())
        });
    (ch, band, width)
}

/// Parses macOS `system_profiler SPAirPortDataType` output.
pub fn parse_macos_airport_profiler(text: &str) -> (WifiCurrentLink, Vec<WifiNetworkEntry>) {
    let mut cur = WifiCurrentLink {
        interface: None,
        mac_address: None,
        country_code: None,
        ssid: None,
        bssid: None,
        phy_mode: None,
        security: None,
        channel: None,
        band: None,
        width_mhz: None,
        rssi_dbm: None,
        noise_dbm: None,
        snr_db: None,
        signal_pct: None,
        tx_rate_mbps: None,
        mcs_index: None,
        connected: false,
    };

    #[derive(Clone, Copy, PartialEq, Eq)]
    enum Section {
        Top,
        Interface,
        CurrentNet,
        OtherNets,
    }
    let mut section = Section::Top;
    let mut networks: Vec<WifiNetworkEntry> = Vec::new();
    let mut pending: Option<WifiNetworkEntry> = None;

    let flush_pending = |pend: &mut Option<WifiNetworkEntry>, list: &mut Vec<WifiNetworkEntry>| {
        if let Some(n) = pend.take() {
            if n.channel > 0 {
                list.push(n);
            }
        }
    };

    for raw_line in text.lines() {
        let indent = raw_line.len() - raw_line.trim_start().len();
        let line = raw_line.trim();
        if line.is_empty() {
            continue;
        }
        if line == "Interfaces:" {
            section = Section::Interface;
            continue;
        }
        if line == "Current Network Information:" {
            flush_pending(&mut pending, &mut networks);
            section = Section::CurrentNet;
            continue;
        }
        if line == "Other Local Wi-Fi Networks:" {
            flush_pending(&mut pending, &mut networks);
            section = Section::OtherNets;
            continue;
        }

        match section {
            Section::Interface => {
                if indent == 8 && line.ends_with(':') {
                    cur.interface = Some(line.trim_end_matches(':').to_string());
                } else if let Some((k, v)) = line.split_once(':') {
                    let val = v.trim();
                    match k.trim() {
                        "MAC Address" => cur.mac_address = Some(val.to_string()),
                        "Country Code" => cur.country_code = Some(val.to_string()),
                        "Status" => cur.connected = val.eq_ignore_ascii_case("Connected"),
                        _ => {}
                    }
                }
            }
            Section::CurrentNet => {
                if indent <= 12 && line.ends_with(':') {
                    cur.ssid = Some(line.trim_end_matches(':').to_string());
                } else if let Some((k, v)) = line.split_once(':') {
                    let val = v.trim();
                    match k.trim() {
                        "PHY Mode" => cur.phy_mode = Some(val.to_string()),
                        "BSSID" => cur.bssid = Some(val.to_string()),
                        "Security" => cur.security = Some(val.to_string()),
                        "Country Code" => cur.country_code = Some(val.to_string()),
                        "Channel" => {
                            let (ch, band, w) = parse_channel_detail(val);
                            cur.channel = ch;
                            cur.band = band;
                            cur.width_mhz = w;
                        }
                        "Signal / Noise" => {
                            let parts: Vec<&str> = val.split('/').collect();
                            let rssi = parts
                                .first()
                                .and_then(|s| s.split_whitespace().next())
                                .and_then(|s| s.parse::<i32>().ok());
                            let noise = parts
                                .get(1)
                                .and_then(|s| s.split_whitespace().next())
                                .and_then(|s| s.parse::<i32>().ok());
                            cur.rssi_dbm = rssi;
                            cur.noise_dbm = noise;
                            if let (Some(r), Some(n)) = (rssi, noise) {
                                cur.snr_db = Some(r - n);
                            }
                            if let Some(r) = rssi {
                                cur.signal_pct = Some(rssi_to_percent(r));
                            }
                        }
                        "Transmit Rate" => {
                            cur.tx_rate_mbps = val
                                .split_whitespace()
                                .next()
                                .and_then(|s| s.parse::<f64>().ok());
                        }
                        "MCS Index" => {
                            cur.mcs_index = val.parse::<u8>().ok();
                        }
                        _ => {}
                    }
                }
            }
            Section::OtherNets => {
                if indent <= 12 && line.ends_with(':') {
                    flush_pending(&mut pending, &mut networks);
                    pending = Some(WifiNetworkEntry {
                        ssid: line.trim_end_matches(':').to_string(),
                        bssid: None,
                        vendor: None,
                        channel: 0,
                        band: "2.4 GHz".to_string(),
                        width_mhz: None,
                        rssi_dbm: -80,
                        noise_dbm: None,
                        signal_pct: rssi_to_percent(-80),
                        security: String::new(),
                        phy_mode: String::new(),
                        is_current: false,
                    });
                } else if let (Some(ref mut item), Some((k, v))) = (&mut pending, line.split_once(':')) {
                    let val = v.trim();
                    match k.trim() {
                        "PHY Mode" => item.phy_mode = val.to_string(),
                        "Security" => item.security = val.to_string(),
                        "BSSID" => {
                            item.vendor = lookup_oui_vendor(val);
                            item.bssid = Some(val.to_string());
                        }
                        "Channel" => {
                            let (ch, band, w) = parse_channel_detail(val);
                            if let Some(c) = ch {
                                item.channel = c;
                            }
                            if let Some(b) = band {
                                item.band = b;
                            }
                            item.width_mhz = w;
                        }
                        "Signal / Noise" => {
                            let parts: Vec<&str> = val.split('/').collect();
                            if let Some(r) = parts
                                .first()
                                .and_then(|s| s.split_whitespace().next())
                                .and_then(|s| s.parse::<i32>().ok())
                            {
                                item.rssi_dbm = r;
                                item.signal_pct = rssi_to_percent(r);
                            }
                            item.noise_dbm = parts
                                .get(1)
                                .and_then(|s| s.split_whitespace().next())
                                .and_then(|s| s.parse::<i32>().ok());
                        }
                        _ => {}
                    }
                }
            }
            Section::Top => {}
        }
    }
    flush_pending(&mut pending, &mut networks);

    // Include current connected network at the top if channel is known
    if cur.connected {
        if let Some(ch) = cur.channel {
            let rssi = cur.rssi_dbm.unwrap_or(-55);
            networks.insert(
                0,
                WifiNetworkEntry {
                    ssid: cur.ssid.clone().unwrap_or_else(|| "<当前网络>".to_string()),
                    bssid: cur.bssid.clone(),
                    vendor: cur.bssid.as_deref().and_then(lookup_oui_vendor),
                    channel: ch,
                    band: cur.band.clone().unwrap_or_else(|| band_from_channel(ch, None)),
                    width_mhz: cur.width_mhz,
                    rssi_dbm: rssi,
                    noise_dbm: cur.noise_dbm,
                    signal_pct: cur.signal_pct.unwrap_or_else(|| rssi_to_percent(rssi)),
                    security: cur.security.clone().unwrap_or_default(),
                    phy_mode: cur.phy_mode.clone().unwrap_or_default(),
                    is_current: true,
                },
            );
        }
    }

    (cur, networks)
}

/// Parses Windows `netsh wlan show interfaces` and `netsh wlan show networks mode=bssid` (CN + EN).
pub fn parse_windows_netsh(iface_txt: &str, scan_txt: &str) -> (WifiCurrentLink, Vec<WifiNetworkEntry>) {
    let mut cur = WifiCurrentLink {
        interface: None,
        mac_address: None,
        country_code: None,
        ssid: None,
        bssid: None,
        phy_mode: None,
        security: None,
        channel: None,
        band: None,
        width_mhz: None,
        rssi_dbm: None,
        noise_dbm: None,
        snr_db: None,
        signal_pct: None,
        tx_rate_mbps: None,
        mcs_index: None,
        connected: false,
    };

    for line in iface_txt.lines() {
        let Some((k, v)) = line.split_once(':') else {
            continue;
        };
        let key = k.trim().to_ascii_lowercase();
        let val = v.trim();
        if val.is_empty() {
            continue;
        }
        if key == "name" || key == "名称" {
            cur.interface = Some(val.to_string());
        } else if key == "physical address" || key == "物理地址" {
            cur.mac_address = Some(val.to_string());
        } else if key == "state" || key == "状态" {
            cur.connected = val.to_ascii_lowercase().contains("connected") || val.contains("已连接");
        } else if key == "ssid" {
            cur.ssid = Some(val.to_string());
        } else if key == "bssid" || key == "ap bssid" {
            cur.bssid = Some(val.to_string());
        } else if key == "radio type" || key == "无线电类型" {
            cur.phy_mode = Some(val.to_string());
        } else if key == "authentication" || key == "身份验证" {
            cur.security = Some(val.to_string());
        } else if key == "channel" || key == "信道" {
            if let Ok(ch) = val.parse::<u16>() {
                cur.channel = Some(ch);
                cur.band = Some(band_from_channel(ch, None));
            }
        } else if key == "signal" || key == "信号" {
            if let Ok(pct) = val.trim_end_matches('%').trim().parse::<u8>() {
                cur.signal_pct = Some(pct);
                cur.rssi_dbm = Some(percent_to_rssi(pct));
            }
        } else if key.contains("transmit rate") || key.contains("传输速率") {
            cur.tx_rate_mbps = val
                .split_whitespace()
                .next()
                .and_then(|s| s.parse::<f64>().ok());
        }
    }

    let mut networks = Vec::new();
    let mut cur_ssid = String::new();
    let mut cur_auth = String::new();
    let mut pending: Option<WifiNetworkEntry> = None;

    for line in scan_txt.lines() {
        let Some((k, v)) = line.split_once(':') else {
            continue;
        };
        let key = k.trim();
        let key_low = key.to_ascii_lowercase();
        let val = v.trim();

        if key_low.starts_with("ssid ") {
            if let Some(n) = pending.take() {
                if n.channel > 0 {
                    networks.push(n);
                }
            }
            cur_ssid = if val.is_empty() { "<隐藏网络>".to_string() } else { val.to_string() };
            cur_auth.clear();
        } else if key_low == "authentication" || key == "身份验证" {
            cur_auth = val.to_string();
        } else if key_low.starts_with("bssid ") {
            if let Some(n) = pending.take() {
                if n.channel > 0 {
                    networks.push(n);
                }
            }
            let is_cur = cur
                .bssid
                .as_deref()
                .is_some_and(|b| b.eq_ignore_ascii_case(val));
            pending = Some(WifiNetworkEntry {
                ssid: cur_ssid.clone(),
                bssid: Some(val.to_string()),
                vendor: lookup_oui_vendor(val),
                channel: 0,
                band: "2.4 GHz".to_string(),
                width_mhz: None,
                rssi_dbm: -80,
                noise_dbm: None,
                signal_pct: 40,
                security: cur_auth.clone(),
                phy_mode: String::new(),
                is_current: is_cur,
            });
        } else if let Some(ref mut item) = pending {
            if key_low == "signal" || key == "信号" {
                if let Ok(pct) = val.trim_end_matches('%').trim().parse::<u8>() {
                    item.signal_pct = pct;
                    item.rssi_dbm = percent_to_rssi(pct);
                }
            } else if key_low == "radio type" || key == "无线电类型" {
                item.phy_mode = val.to_string();
            } else if key_low == "channel" || key == "信道" {
                if let Ok(ch) = val.parse::<u16>() {
                    item.channel = ch;
                    item.band = band_from_channel(ch, None);
                }
            }
        }
    }
    if let Some(n) = pending.take() {
        if n.channel > 0 {
            networks.push(n);
        }
    }

    (cur, networks)
}

/// Parses Linux `nmcli -t -f IN-USE,SSID,BSSID,CHAN,RATE,SIGNAL,SECURITY dev wifi list`.
pub fn parse_linux_nmcli(text: &str) -> (WifiCurrentLink, Vec<WifiNetworkEntry>) {
    let mut cur = WifiCurrentLink {
        interface: None,
        mac_address: None,
        country_code: None,
        ssid: None,
        bssid: None,
        phy_mode: None,
        security: None,
        channel: None,
        band: None,
        width_mhz: None,
        rssi_dbm: None,
        noise_dbm: None,
        snr_db: None,
        signal_pct: None,
        tx_rate_mbps: None,
        mcs_index: None,
        connected: false,
    };
    let mut networks = Vec::new();
    let mut seen: HashMap<String, usize> = HashMap::new();

    for line in text.lines() {
        if line.trim().is_empty() {
            continue;
        }
        // Unescape nmcli `\:` inside BSSID
        let mut fields = Vec::new();
        let mut buf = String::new();
        let mut chars = line.chars().peekable();
        while let Some(c) = chars.next() {
            if c == '\\' && chars.peek() == Some(&':') {
                buf.push(':');
                chars.next();
            } else if c == ':' {
                fields.push(std::mem::take(&mut buf));
            } else {
                buf.push(c);
            }
        }
        fields.push(buf);
        if fields.len() < 7 {
            continue;
        }
        let in_use = fields[0].trim() == "*";
        let ssid = if fields[1].trim().is_empty() {
            "<隐藏网络>".to_string()
        } else {
            fields[1].trim().to_string()
        };
        let bssid = fields[2].trim().to_string();
        let chan = fields[3].trim().parse::<u16>().unwrap_or(0);
        if chan == 0 {
            continue;
        }
        let rate_mbps = fields[4]
            .split_whitespace()
            .next()
            .and_then(|s| s.parse::<f64>().ok());
        let sig_pct = fields[5].trim().parse::<u8>().unwrap_or(0);
        let rssi = percent_to_rssi(sig_pct);
        let security = fields[6].trim().to_string();
        let band = band_from_channel(chan, None);

        if in_use {
            cur.connected = true;
            cur.ssid = Some(ssid.clone());
            cur.bssid = Some(bssid.clone());
            cur.channel = Some(chan);
            cur.band = Some(band.clone());
            cur.signal_pct = Some(sig_pct);
            cur.rssi_dbm = Some(rssi);
            cur.tx_rate_mbps = rate_mbps;
            cur.security = Some(security.clone());
        }

        let key = format!("{bssid}:{chan}");
        if seen.contains_key(&key) {
            continue;
        }
        seen.insert(key, networks.len());
        networks.push(WifiNetworkEntry {
            ssid,
            vendor: lookup_oui_vendor(&bssid),
            bssid: Some(bssid),
            channel: chan,
            band,
            width_mhz: None,
            rssi_dbm: rssi,
            noise_dbm: None,
            signal_pct: sig_pct,
            security,
            phy_mode: String::new(),
            is_current: in_use,
        });
    }

    (cur, networks)
}

pub async fn native_wifi_scan() -> Result<WifiAnalysisResult, String> {
    let started = Instant::now();
    let os = std::env::consts::OS.to_string();

    if cfg!(any(target_os = "ios", target_os = "android")) {
        let note = if cfg!(target_os = "ios") {
            "iOS 系统沙盒限制：苹果未向普通应用开放周边 Wi-Fi 扫描、信道与 RSSI 接口，请在 Windows / macOS / Linux 桌面或 CLI 端使用。".to_string()
        } else {
            "Android 端需系统定位权限调用原生 WifiManager 扫描周边 AP；当前可在 Windows / macOS / Linux 桌面及 CLI 端进行完整信道频谱分析。".to_string()
        };
        let (c2, c5, r2, r5) = analyze_channels(&[]);
        return Ok(WifiAnalysisResult {
            os,
            supported: false,
            current: WifiCurrentLink {
                interface: None,
                mac_address: None,
                country_code: None,
                ssid: None,
                bssid: None,
                phy_mode: None,
                security: None,
                channel: None,
                band: None,
                width_mhz: None,
                rssi_dbm: None,
                noise_dbm: None,
                snr_db: None,
                signal_pct: None,
                tx_rate_mbps: None,
                mcs_index: None,
                connected: false,
            },
            networks: Vec::new(),
            channels_2g: c2,
            channels_5g: c5,
            recommended_2g: r2,
            recommended_5g: r5,
            elapsed_ms: started.elapsed().as_millis() as u64,
            note: Some(note),
        });
    }

    let (current, mut networks, note): (WifiCurrentLink, Vec<WifiNetworkEntry>, Option<String>) = {
        #[cfg(target_os = "macos")]
        {
            let mut cmd = Command::new("/usr/sbin/system_profiler");
            cmd.arg("SPAirPortDataType");
            let out = tokio::time::timeout(Duration::from_secs(10), cmd.output())
                .await
                .map_err(|_| "采集 macOS Wi-Fi 信息超时".to_string())?
                .map_err(|e| format!("调用 system_profiler 失败：{e}"))?;
            let text = decode_os_bytes(&out.stdout);
            let (cur, nets) = parse_macos_airport_profiler(&text);
            let redacted_note = if cur.ssid.as_deref() == Some("<redacted>")
                || nets.iter().any(|n| n.ssid == "<redacted>")
            {
                Some("macOS 14+ 隐私策略默认将未授予定位权限应用的 SSID 脱敏为 <redacted>，但信道、频宽、RSSI、底噪、SNR 与拥挤度分析均完全准确。".to_string())
            } else {
                None
            };
            (cur, nets, redacted_note)
        }
        #[cfg(target_os = "windows")]
        {
            let mut c1 = Command::new("netsh");
            c1.args(["wlan", "show", "interfaces"]);
            configure_hidden_command(&mut c1);
            let o1 = tokio::time::timeout(Duration::from_secs(6), c1.output())
                .await
                .ok()
                .and_then(|r| r.ok())
                .map(|o| decode_os_bytes(&o.stdout))
                .unwrap_or_default();

            let mut c2 = Command::new("netsh");
            c2.args(["wlan", "show", "networks", "mode=bssid"]);
            configure_hidden_command(&mut c2);
            let o2 = tokio::time::timeout(Duration::from_secs(6), c2.output())
                .await
                .ok()
                .and_then(|r| r.ok())
                .map(|o| decode_os_bytes(&o.stdout))
                .unwrap_or_default();

            let (cur, nets) = parse_windows_netsh(&o1, &o2);
            let note = if nets.is_empty() && !cur.connected {
                Some("未检测到无线网卡或 Windows 位置权限未开启，请确认 WLAN AutoConfig 服务运行中。".to_string())
            } else {
                None
            };
            (cur, nets, note)
        }
        #[cfg(target_os = "linux")]
        {
            let mut cmd = Command::new("nmcli");
            cmd.args([
                "-t",
                "-f",
                "IN-USE,SSID,BSSID,CHAN,RATE,SIGNAL,SECURITY",
                "dev",
                "wifi",
                "list",
            ]);
            configure_hidden_command(&mut cmd);
            let out = tokio::time::timeout(Duration::from_secs(8), cmd.output())
                .await
                .ok()
                .and_then(|r| r.ok());
            if let Some(o) = out {
                let text = decode_os_bytes(&o.stdout);
                let (cur, nets) = parse_linux_nmcli(&text);
                (cur, nets, None)
            } else {
                let empty = WifiCurrentLink {
                    interface: None,
                    mac_address: None,
                    country_code: None,
                    ssid: None,
                    bssid: None,
                    phy_mode: None,
                    security: None,
                    channel: None,
                    band: None,
                    width_mhz: None,
                    rssi_dbm: None,
                    noise_dbm: None,
                    snr_db: None,
                    signal_pct: None,
                    tx_rate_mbps: None,
                    mcs_index: None,
                    connected: false,
                };
                (
                    empty,
                    Vec::new(),
                    Some("Linux 端未检测到 nmcli (NetworkManager)，无法扫描周边 Wi-Fi。".to_string()),
                )
            }
        }
        #[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
        {
            let empty = WifiCurrentLink {
                interface: None,
                mac_address: None,
                country_code: None,
                ssid: None,
                bssid: None,
                phy_mode: None,
                security: None,
                channel: None,
                band: None,
                width_mhz: None,
                rssi_dbm: None,
                noise_dbm: None,
                snr_db: None,
                signal_pct: None,
                tx_rate_mbps: None,
                mcs_index: None,
                connected: false,
            };
            (empty, Vec::new(), None)
        }
    };

    networks.sort_by(|a, b| b.is_current.cmp(&a.is_current).then_with(|| b.rssi_dbm.cmp(&a.rssi_dbm)));
    let (channels_2g, channels_5g, recommended_2g, recommended_5g) = analyze_channels(&networks);

    Ok(WifiAnalysisResult {
        os,
        supported: true,
        current,
        networks,
        channels_2g,
        channels_5g,
        recommended_2g,
        recommended_5g,
        elapsed_ms: started.elapsed().as_millis() as u64,
        note,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_macos_profiler_and_recommends_clean_channels() {
        let sample = r#"Wi-Fi:
      Interfaces:
        en1:
          MAC Address: 5e:be:31:2d:72:80
          Country Code: CN
          Status: Connected
          Current Network Information:
            Office-5G:
              PHY Mode: 802.11ax
              Channel: 40 (5GHz, 160MHz)
              Security: WPA2/WPA3 Personal
              Signal / Noise: -52 dBm / -92 dBm
              Transmit Rate: 1921
              MCS Index: 9
          Other Local Wi-Fi Networks:
            Guest-2G:
              PHY Mode: 802.11n
              Channel: 1 (2GHz, 20MHz)
              Signal / Noise: -48 dBm / -90 dBm
            Neighbor-2G:
              PHY Mode: 802.11n
              Channel: 6 (2GHz, 20MHz)
              Signal / Noise: -50 dBm / -90 dBm
"#;
        let (cur, nets) = parse_macos_airport_profiler(sample);
        assert!(cur.connected);
        assert_eq!(cur.ssid.as_deref(), Some("Office-5G"));
        assert_eq!(cur.channel, Some(40));
        assert_eq!(cur.width_mhz, Some(160));
        assert_eq!(cur.snr_db, Some(40));
        assert_eq!(nets.len(), 3);

        let (_c2, _c5, r2, r5) = analyze_channels(&nets);
        // Channel 1 and 6 are busy, so 11 should be recommended first!
        assert_eq!(r2[0], 11);
        assert!(!r5.is_empty());
    }

    #[test]
    fn parses_windows_cn_and_linux_nmcli() {
        let iface = "    名称                   : WLAN\n    状态                   : 已连接\n    SSID                   : CorpWiFi\n    BSSID                  : 08:35:71:2e:49:13\n    信道                   : 149\n    信号                   : 86%\n    传输速率 (Mbps)        : 866.7\n";
        let scan = "SSID 1 : CorpWiFi\n    身份验证 : WPA2-个人\n    BSSID 1 : 08:35:71:2e:49:13\n        信号 : 86%\n        无线电类型 : 802.11ac\n        信道 : 149\n";
        let (cur, nets) = parse_windows_netsh(iface, scan);
        assert!(cur.connected);
        assert_eq!(cur.channel, Some(149));
        assert_eq!(nets.len(), 1);
        assert_eq!(nets[0].vendor.as_deref(), Some("Huawei Technologies"));

        let nm = "*:Home5G:08\\:35\\:71\\:2E\\:49\\:13:36:1200 Mbit/s:82:WPA2\n :Guest2G:00\\:11\\:22\\:33\\:44\\:55:6:130 Mbit/s:55:WPA2\n";
        let (lc, ln) = parse_linux_nmcli(nm);
        assert!(lc.connected);
        assert_eq!(lc.ssid.as_deref(), Some("Home5G"));
        assert_eq!(ln.len(), 2);
    }
}

use std::net::{IpAddr, SocketAddr};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use jiff::tz::{Offset, TimeZone};
use jiff::Timestamp;
use serde::{Deserialize, Serialize};
use tokio::net::{lookup_host, UdpSocket};

use crate::net::validate_host;

/// Seconds between NTP epoch (1900-01-01) and Unix epoch (1970-01-01).
const NTP_UNIX_EPOCH_DELTA: u64 = 2_208_988_800;
const NTP_PACKET_SIZE: usize = 48;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NtpProbeResult {
    pub server: String,
    pub resolved_ip: String,
    pub port: u16,
    pub stratum: u8,
    pub reference_id: String,
    /// Estimated clock offset in milliseconds: `server_time - local_time`.
    /// Positive means local clock is behind (slow); negative means local clock is ahead (fast).
    pub offset_ms: f64,
    pub rtt_ms: f64,
    pub server_utc_ms: i64,
    pub local_utc_ms: i64,
    pub server_iso: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorldClockEntry {
    pub tz: String,
    pub label: String,
    pub time: String,
    pub time_ms: String,
    pub date: String,
    pub weekday: String,
    pub offset_label: String,
    pub offset_seconds: i32,
    pub diff_label: String,
    pub day_relation: String,
    pub is_night: bool,
    pub iso8601: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ClockSourceKind {
    System,
    Ntp,
    Custom,
}

#[derive(Debug, Clone)]
pub struct ClockEngine {
    pub kind: ClockSourceKind,
    pub ntp_server: Option<String>,
    pub ntp_offset_ms: f64,
    pub ntp_rtt_ms: Option<f64>,
    anchor_utc_ms: i64,
    anchor_instant: Instant,
}

impl Default for ClockEngine {
    fn default() -> Self {
        Self::new_system()
    }
}

impl ClockEngine {
    pub fn new_system() -> Self {
        Self {
            kind: ClockSourceKind::System,
            ntp_server: None,
            ntp_offset_ms: 0.0,
            ntp_rtt_ms: None,
            anchor_utc_ms: system_now_utc_ms(),
            anchor_instant: Instant::now(),
        }
    }

    pub fn set_system(&mut self) {
        self.kind = ClockSourceKind::System;
        self.ntp_server = None;
        self.ntp_offset_ms = 0.0;
        self.ntp_rtt_ms = None;
    }

    pub fn apply_ntp(&mut self, res: &NtpProbeResult) {
        self.kind = ClockSourceKind::Ntp;
        self.ntp_server = Some(res.server.clone());
        self.ntp_offset_ms = res.offset_ms;
        self.ntp_rtt_ms = Some(res.rtt_ms);
    }

    pub fn set_custom_utc_ms(&mut self, utc_ms: i64) {
        self.kind = ClockSourceKind::Custom;
        self.anchor_utc_ms = utc_ms;
        self.anchor_instant = Instant::now();
    }

    pub fn adjust_offset_secs(&mut self, delta_secs: i64) {
        let current = self.now_utc_ms();
        self.set_custom_utc_ms(current + delta_secs * 1000);
    }

    pub fn now_utc_ms(&self) -> i64 {
        match self.kind {
            ClockSourceKind::System => system_now_utc_ms(),
            ClockSourceKind::Ntp => system_now_utc_ms() + self.ntp_offset_ms.round() as i64,
            ClockSourceKind::Custom => {
                self.anchor_utc_ms + self.anchor_instant.elapsed().as_millis() as i64
            }
        }
    }

    pub fn source_badge(&self) -> String {
        match self.kind {
            ClockSourceKind::System => "系统时间".to_string(),
            ClockSourceKind::Ntp => {
                let sign = if self.ntp_offset_ms >= 0.0 { "+" } else { "" };
                let srv = self.ntp_server.as_deref().unwrap_or("NTP");
                format!("NTP {srv} ({sign}{:.0}ms)", self.ntp_offset_ms)
            }
            ClockSourceKind::Custom => "自定义基准时间".to_string(),
        }
    }
}

pub fn system_now_utc_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

pub fn detect_local_timezone_name() -> String {
    let tz = TimeZone::system();
    tz.iana_name()
        .map(|s| s.to_string())
        .unwrap_or_else(|| {
            let now = Timestamp::now().to_zoned(tz);
            format_offset_label(now.offset().seconds())
        })
}

pub fn parse_timezone(spec: &str) -> Result<(TimeZone, String), String> {
    let s = spec.trim();
    if s.is_empty() || s.eq_ignore_ascii_case("local") {
        let tz = TimeZone::system();
        let name = tz
            .iana_name()
            .map(|n| n.to_string())
            .unwrap_or_else(|| "Local".to_string());
        return Ok((tz, name));
    }
    if s.eq_ignore_ascii_case("utc") || s.eq_ignore_ascii_case("gmt") || s == "Z" {
        return Ok((TimeZone::UTC, "UTC".to_string()));
    }

    // Try fixed offset forms like `UTC+8`, `UTC+08:00`, `+08:00`, `-0430`, `GMT+5:30`
    let stripped = s
        .strip_prefix("UTC")
        .or_else(|| s.strip_prefix("utc"))
        .or_else(|| s.strip_prefix("GMT"))
        .or_else(|| s.strip_prefix("gmt"))
        .unwrap_or(s)
        .trim();
    if stripped.starts_with('+') || stripped.starts_with('-') {
        if let Some(secs) = parse_fixed_offset_secs(stripped) {
            let offset = Offset::from_seconds(secs)
                .map_err(|e| format!("UTC 偏移超范围（需在 -25:59 到 +25:59 之间）：{e}"))?;
            let label = format_offset_label(secs);
            return Ok((TimeZone::fixed(offset), label));
        }
    }

    // Standard IANA timezone database lookup (supports DST automatically)
    if let Ok(tz) = TimeZone::get(s) {
        let canonical = tz.iana_name().unwrap_or(s).to_string();
        return Ok((tz, canonical));
    }

    // Friendly city aliases
    let alias = match s.to_ascii_lowercase().as_str() {
        "beijing" | "shanghai" | "china" | "cst" | "bj" | "sh" => Some("Asia/Shanghai"),
        "hongkong" | "hk" => Some("Asia/Hong_Kong"),
        "singapore" | "sg" => Some("Asia/Singapore"),
        "tokyo" | "jp" | "jst" => Some("Asia/Tokyo"),
        "seoul" | "kr" => Some("Asia/Seoul"),
        "sydney" | "au" => Some("Australia/Sydney"),
        "dubai" => Some("Asia/Dubai"),
        "london" | "uk" => Some("Europe/London"),
        "frankfurt" | "berlin" | "de" | "cet" => Some("Europe/Berlin"),
        "paris" | "fr" => Some("Europe/Paris"),
        "newyork" | "ny" | "est" | "edt" => Some("America/New_York"),
        "chicago" => Some("America/Chicago"),
        "losangeles" | "la" | "sf" | "pst" | "pdt" => Some("America/Los_Angeles"),
        _ => None,
    };
    if let Some(iana) = alias {
        if let Ok(tz) = TimeZone::get(iana) {
            return Ok((tz, iana.to_string()));
        }
    }

    Err(format!(
        "无法识别的时区 '{s}'（支持 IANA 名称如 Asia/Shanghai、America/New_York、UTC，或固定偏移如 UTC+08:00）"
    ))
}

fn parse_fixed_offset_secs(s: &str) -> Option<i32> {
    let sign = if s.starts_with('-') { -1 } else { 1 };
    let rest = &s[1..];
    let (h, m): (i32, i32) = if let Some((hs, ms)) = rest.split_once(':') {
        (hs.parse().ok()?, ms.parse().ok()?)
    } else if rest.len() == 4 && rest.chars().all(|c| c.is_ascii_digit()) {
        (rest[..2].parse().ok()?, rest[2..].parse().ok()?)
    } else if !rest.is_empty() && rest.len() <= 2 && rest.chars().all(|c| c.is_ascii_digit()) {
        (rest.parse().ok()?, 0)
    } else {
        return None;
    };
    if !(0..=18).contains(&h) || !(0..=59).contains(&m) {
        return None;
    }
    Some(sign * (h * 3600 + m * 60))
}

pub fn format_offset_label(offset_seconds: i32) -> String {
    let sign = if offset_seconds < 0 { '-' } else { '+' };
    let abs = offset_seconds.unsigned_abs();
    let h = abs / 3600;
    let m = (abs % 3600) / 60;
    format!("UTC{sign}{h:02}:{m:02}")
}

fn weekday_cn(wd: jiff::civil::Weekday) -> &'static str {
    match wd {
        jiff::civil::Weekday::Monday => "周一",
        jiff::civil::Weekday::Tuesday => "周二",
        jiff::civil::Weekday::Wednesday => "周三",
        jiff::civil::Weekday::Thursday => "周四",
        jiff::civil::Weekday::Friday => "周五",
        jiff::civil::Weekday::Saturday => "周六",
        jiff::civil::Weekday::Sunday => "周日",
    }
}

pub fn format_world_clock(
    utc_ms: i64,
    tz_spec: &str,
    custom_label: Option<&str>,
    primary_tz_spec: Option<&str>,
    use_12h: bool,
) -> Result<WorldClockEntry, String> {
    let (tz, canonical) = parse_timezone(tz_spec)?;
    let (primary_tz, _) = parse_timezone(primary_tz_spec.unwrap_or("local"))?;

    let ts = Timestamp::from_millisecond(utc_ms)
        .map_err(|e| format!("无效时间戳 {utc_ms}：{e}"))?;
    let zoned = ts.to_zoned(tz);
    let primary_zoned = ts.to_zoned(primary_tz);

    let dt = zoned.datetime();
    let hour = dt.hour();
    let min = dt.minute();
    let sec = dt.second();
    let ms = dt.subsec_nanosecond() / 1_000_000;

    let (time, time_ms) = if use_12h {
        let suffix = if hour < 12 { "AM" } else { "PM" };
        let h12 = match hour % 12 {
            0 => 12,
            v => v,
        };
        (
            format!("{h12:02}:{min:02}:{sec:02} {suffix}"),
            format!("{h12:02}:{min:02}:{sec:02}.{ms:03} {suffix}"),
        )
    } else {
        (
            format!("{hour:02}:{min:02}:{sec:02}"),
            format!("{hour:02}:{min:02}:{sec:02}.{ms:03}"),
        )
    };

    let offset_seconds = zoned.offset().seconds();
    let primary_offset = primary_zoned.offset().seconds();
    let diff_secs = offset_seconds - primary_offset;
    let diff_label = if diff_secs == 0 {
        "同步".to_string()
    } else {
        let sign = if diff_secs > 0 { "+" } else { "-" };
        let abs = diff_secs.unsigned_abs();
        let dh = abs / 3600;
        let dm = (abs % 3600) / 60;
        if dm == 0 {
            format!("{sign}{dh}h")
        } else {
            format!("{sign}{dh}h{dm:02}m")
        }
    };

    let day_relation = match zoned.date().cmp(&primary_zoned.date()) {
        std::cmp::Ordering::Equal => "今日",
        std::cmp::Ordering::Greater => "次日",
        std::cmp::Ordering::Less => "昨日",
    }
    .to_string();

    let is_night = !(6..22).contains(&hour);
    let label = custom_label
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|s| s.to_string())
        .unwrap_or_else(|| canonical.clone());

    Ok(WorldClockEntry {
        tz: canonical,
        label,
        time,
        time_ms,
        date: format!("{:04}-{:02}-{:02}", dt.year(), dt.month(), dt.day()),
        weekday: weekday_cn(dt.weekday()).to_string(),
        offset_label: format_offset_label(offset_seconds),
        offset_seconds,
        diff_label,
        day_relation,
        is_night,
        iso8601: zoned.timestamp().to_string(),
    })
}

/// Parses a human target datetime/time in `tz_spec` into UTC milliseconds:
/// - `HH:MM` or `HH:MM:SS`: today in `tz_spec`, or tomorrow if already passed relative to `now_utc_ms`.
/// - `YYYY-MM-DD HH:MM[:SS]` or `YYYY-MM-DDTHH:MM[:SS]`: exact civil datetime in `tz_spec`.
/// - RFC 3339 (`2026-12-23T16:00:00Z` / `+08:00`): exact instant.
pub fn parse_target_datetime_ms(
    spec: &str,
    now_utc_ms: i64,
    tz_spec: &str,
    roll_next_day_if_past: bool,
) -> Result<i64, String> {
    let s = spec.trim();
    if s.is_empty() {
        return Err("目标时间不能为空".to_string());
    }

    // 1. Try RFC 3339 timestamp with offset/Z directly
    if let Ok(ts) = s.parse::<Timestamp>() {
        return Ok(ts.as_millisecond());
    }

    let (tz, _) = parse_timezone(tz_spec)?;
    let now_ts = Timestamp::from_millisecond(now_utc_ms)
        .map_err(|e| format!("无效当前时间戳：{e}"))?;
    let now_zoned = now_ts.to_zoned(tz.clone());

    // 2. Full civil datetime `YYYY-MM-DD HH:MM[:SS]` or `YYYY-MM-DDTHH:MM[:SS]`
    if s.contains('-') && (s.contains(' ') || s.contains('T')) {
        let normalized = s.replace(' ', "T");
        let civil: jiff::civil::DateTime = normalized
            .parse()
            .map_err(|e| format!("日期时间格式错误（示例 2026-12-23 23:55:00）：{e}"))?;
        let z = tz
            .to_ambiguous_zoned(civil)
            .compatible()
            .map_err(|e| format!("转换时区时间失败：{e}"))?;
        return Ok(z.timestamp().as_millisecond());
    }

    // 3. Time-only `HH:MM` or `HH:MM:SS`
    let time: jiff::civil::Time = s
        .parse()
        .map_err(|e| format!("时间格式错误（支持 HH:MM、HH:MM:SS 或 YYYY-MM-DD HH:MM:SS）：{e}"))?;
    let mut target_date = now_zoned.date();
    let candidate = tz
        .to_ambiguous_zoned(target_date.to_datetime(time))
        .compatible()
        .map_err(|e| format!("构造目标时间失败：{e}"))?;
    let mut target_ms = candidate.timestamp().as_millisecond();
    if roll_next_day_if_past && target_ms <= now_utc_ms {
        target_date = target_date
            .tomorrow()
            .map_err(|e| format!("计算次日日期失败：{e}"))?;
        let next = tz
            .to_ambiguous_zoned(target_date.to_datetime(time))
            .compatible()
            .map_err(|e| format!("构造次日目标时间失败：{e}"))?;
        target_ms = next.timestamp().as_millisecond();
    }
    Ok(target_ms)
}

/// Parses duration strings like `30s`, `15m`, `1h30m`, `90`, `00:15:00` into total seconds.
pub fn parse_duration_secs(spec: &str) -> Result<u64, String> {
    let s = spec.trim();
    if s.is_empty() {
        return Err("倒计时时长不能为空".to_string());
    }
    if let Ok(plain_secs) = s.parse::<u64>() {
        return Ok(plain_secs);
    }
    // HH:MM:SS or MM:SS
    if s.contains(':') {
        let parts: Vec<&str> = s.split(':').collect();
        if parts.len() == 2 {
            let m: u64 = parts[0].parse().map_err(|_| format!("无效时长：{s}"))?;
            let sec: u64 = parts[1].parse().map_err(|_| format!("无效时长：{s}"))?;
            return Ok(m * 60 + sec);
        } else if parts.len() == 3 {
            let h: u64 = parts[0].parse().map_err(|_| format!("无效时长：{s}"))?;
            let m: u64 = parts[1].parse().map_err(|_| format!("无效时长：{s}"))?;
            let sec: u64 = parts[2].parse().map_err(|_| format!("无效时长：{s}"))?;
            return Ok(h * 3600 + m * 60 + sec);
        }
    }

    let mut total: u64 = 0;
    let mut num_buf = String::new();
    for ch in s.chars() {
        if ch.is_ascii_digit() {
            num_buf.push(ch);
        } else if !ch.is_whitespace() {
            let val: u64 = num_buf
                .parse()
                .map_err(|_| format!("无效时长表达式（示例 15m、1h30m、90s）：{s}"))?;
            num_buf.clear();
            let mult = match ch.to_ascii_lowercase() {
                'd' => 86400,
                'h' => 3600,
                'm' => 60,
                's' => 1,
                _ => return Err(format!("不支持的时长单位 '{ch}'（支持 d/h/m/s）")),
            };
            total = total.saturating_add(val.saturating_mul(mult));
        }
    }
    if !num_buf.is_empty() {
        let val: u64 = num_buf.parse().map_err(|_| format!("无效时长：{s}"))?;
        total = total.saturating_add(val);
    }
    if total == 0 {
        return Err("倒计时时长必须大于 0 秒".to_string());
    }
    Ok(total)
}

pub fn format_hms(total_secs: u64) -> String {
    let h = total_secs / 3600;
    let m = (total_secs % 3600) / 60;
    let s = total_secs % 60;
    format!("{h:02}:{m:02}:{s:02}")
}

pub fn format_stopwatch_ms(elapsed_ms: u64) -> String {
    let total_secs = elapsed_ms / 1000;
    let cs = (elapsed_ms % 1000) / 10;
    format!("{}.{:02}", format_hms(total_secs), cs)
}

/// Encodes Unix epoch seconds + nanoseconds into NTP 64-bit fixed-point timestamp (sec, frac).
fn unix_to_ntp_ts(dur: Duration) -> (u32, u32) {
    let ntp_secs = dur.as_secs().wrapping_add(NTP_UNIX_EPOCH_DELTA) as u32;
    let frac = (((dur.subsec_nanos() as u64) << 32) / 1_000_000_000) as u32;
    (ntp_secs, frac)
}

/// Converts NTP 64-bit timestamp (sec, frac) to Unix epoch milliseconds as f64.
fn ntp_ts_to_unix_ms(ntp_secs: u32, ntp_frac: u32) -> f64 {
    let unix_secs = (ntp_secs as i64) - (NTP_UNIX_EPOCH_DELTA as i64);
    let frac_ms = ((ntp_frac as f64) / (u32::MAX as f64 + 1.0)) * 1000.0;
    (unix_secs as f64) * 1000.0 + frac_ms
}

fn encode_sntp_request(t1: Duration) -> [u8; NTP_PACKET_SIZE] {
    let mut pkt = [0u8; NTP_PACKET_SIZE];
    // LI = 0, VN = 4, Mode = 3 (client) => 0b00_100_011 = 0x23
    pkt[0] = 0x23;
    let (sec, frac) = unix_to_ntp_ts(t1);
    pkt[40..44].copy_from_slice(&sec.to_be_bytes());
    pkt[44..48].copy_from_slice(&frac.to_be_bytes());
    pkt
}

#[derive(Debug, Clone)]
struct DecodedSntp {
    stratum: u8,
    reference_id: String,
    t2_ms: f64,
    t3_ms: f64,
}

fn decode_sntp_reply(pkt: &[u8]) -> Result<DecodedSntp, String> {
    if pkt.len() < NTP_PACKET_SIZE {
        return Err(format!("SNTP 响应报文长度不足（仅 {} 字节）", pkt.len()));
    }
    let mode = pkt[0] & 0x07;
    if mode != 4 && mode != 5 {
        return Err(format!("SNTP 响应模式异常（mode={mode}）"));
    }
    let stratum = pkt[1];
    let ref_bytes = &pkt[12..16];
    let reference_id = if stratum <= 1 {
        String::from_utf8_lossy(ref_bytes)
            .trim_matches('\0')
            .to_string()
    } else {
        format!(
            "{}.{}.{}.{}",
            ref_bytes[0], ref_bytes[1], ref_bytes[2], ref_bytes[3]
        )
    };
    let rx_sec = u32::from_be_bytes([pkt[32], pkt[33], pkt[34], pkt[35]]);
    let rx_frac = u32::from_be_bytes([pkt[36], pkt[37], pkt[38], pkt[39]]);
    let tx_sec = u32::from_be_bytes([pkt[40], pkt[41], pkt[42], pkt[43]]);
    let tx_frac = u32::from_be_bytes([pkt[44], pkt[45], pkt[46], pkt[47]]);
    if tx_sec == 0 {
        return Err("NTP 服务器返回空时间戳（未同步）".to_string());
    }
    Ok(DecodedSntp {
        stratum,
        reference_id,
        t2_ms: ntp_ts_to_unix_ms(rx_sec, rx_frac),
        t3_ms: ntp_ts_to_unix_ms(tx_sec, tx_frac),
    })
}

/// Pure Rust RFC 4330 SNTP read-only calibration probe. Never modifies OS system clock.
pub async fn native_ntp_probe(
    server: Option<String>,
    timeout_ms: Option<u64>,
) -> Result<NtpProbeResult, String> {
    let raw = server
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("ntp.aliyun.com");

    // Allow optional `host:port` (default UDP 123)
    let (host_str, port) = if let Some((h, p)) = raw.rsplit_once(':') {
        if !h.contains(':') {
            if let Ok(parsed_port) = p.parse::<u16>() {
                (h, parsed_port)
            } else {
                (raw, 123)
            }
        } else {
            (raw, 123)
        }
    } else {
        (raw, 123)
    };

    let clean_host = validate_host(host_str)?;
    let timeout = Duration::from_millis(timeout_ms.unwrap_or(3000).clamp(500, 10_000));

    let lookup_target = if clean_host.contains(':') && !clean_host.starts_with('[') {
        format!("[{clean_host}]:{port}")
    } else {
        format!("{clean_host}:{port}")
    };

    let remote: SocketAddr = tokio::time::timeout(timeout, lookup_host(&lookup_target))
        .await
        .map_err(|_| format!("NTP 服务器 {clean_host} DNS 解析超时"))?
        .map_err(|e| format!("NTP 服务器 {clean_host} DNS 解析失败：{e}"))?
        .next()
        .ok_or_else(|| format!("未解析到 {clean_host} 的 IP 地址"))?;

    let bind_addr = match remote.ip() {
        IpAddr::V4(_) => "0.0.0.0:0",
        IpAddr::V6(_) => "[::]:0",
    };
    let sock = UdpSocket::bind(bind_addr)
        .await
        .map_err(|e| format!("绑定本地 UDP 套接字失败：{e}"))?;
    sock.connect(remote)
        .await
        .map_err(|e| format!("连接 NTP 服务器失败：{e}"))?;

    let t1_dur = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|e| format!("读取本地时钟失败：{e}"))?;
    let t1_ms = t1_dur.as_secs_f64() * 1000.0;
    let mono_start = Instant::now();
    let req = encode_sntp_request(t1_dur);

    sock.send(&req)
        .await
        .map_err(|e| format!("发送 SNTP 探测包失败：{e}"))?;

    let mut buf = [0u8; 96];
    let n = tokio::time::timeout(timeout, sock.recv(&mut buf))
        .await
        .map_err(|_| format!("NTP 服务器 {clean_host}（UDP {port}）响应超时"))?
        .map_err(|e| format!("接收 SNTP 响应失败：{e}"))?;

    let elapsed_ms = mono_start.elapsed().as_secs_f64() * 1000.0;
    let t4_ms = t1_ms + elapsed_ms;

    let dec = decode_sntp_reply(&buf[..n])?;
    let raw_offset = ((dec.t2_ms - t1_ms) + (dec.t3_ms - t4_ms)) / 2.0;
    let raw_rtt = ((t4_ms - t1_ms) - (dec.t3_ms - dec.t2_ms)).max(0.0);
    let offset_ms = (raw_offset * 100.0).round() / 100.0;
    let rtt_ms = (raw_rtt * 100.0).round() / 100.0;

    let local_utc_ms = t4_ms.round() as i64;
    let server_utc_ms = (t4_ms + raw_offset).round() as i64;
    let server_iso = Timestamp::from_millisecond(server_utc_ms)
        .map(|t| t.to_string())
        .unwrap_or_default();

    Ok(NtpProbeResult {
        server: clean_host,
        resolved_ip: remote.ip().to_string(),
        port,
        stratum: dec.stratum,
        reference_id: dec.reference_id,
        offset_ms,
        rtt_ms,
        server_utc_ms,
        local_utc_ms,
        server_iso,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encodes_and_decodes_sntp_packet_accurately() {
        let t1 = Duration::from_millis(1_766_467_200_500);
        let req = encode_sntp_request(t1);
        assert_eq!(req[0], 0x23);

        let mut reply = [0u8; 48];
        reply[0] = 0x24; // VN=4, Mode=4 (server)
        reply[1] = 2; // stratum 2
        reply[12..16].copy_from_slice(&[10, 0, 0, 1]);
        let (rx_s, rx_f) = unix_to_ntp_ts(Duration::from_millis(1_766_467_200_600));
        let (tx_s, tx_f) = unix_to_ntp_ts(Duration::from_millis(1_766_467_200_610));
        reply[32..36].copy_from_slice(&rx_s.to_be_bytes());
        reply[36..40].copy_from_slice(&rx_f.to_be_bytes());
        reply[40..44].copy_from_slice(&tx_s.to_be_bytes());
        reply[44..48].copy_from_slice(&tx_f.to_be_bytes());

        let dec = decode_sntp_reply(&reply).unwrap();
        assert_eq!(dec.stratum, 2);
        assert_eq!(dec.reference_id, "10.0.0.1");
        assert!((dec.t2_ms - 1_766_467_200_600.0).abs() < 1.0);
        assert!((dec.t3_ms - 1_766_467_200_610.0).abs() < 1.0);
    }

    #[test]
    fn parses_iana_and_fixed_offset_timezones() {
        let (tz_sh, name_sh) = parse_timezone("Asia/Shanghai").unwrap();
        assert_eq!(name_sh, "Asia/Shanghai");
        let (tz_ny, name_ny) = parse_timezone("America/New_York").unwrap();
        assert_eq!(name_ny, "America/New_York");
        let (tz_fix, name_fix) = parse_timezone("UTC+05:30").unwrap();
        assert_eq!(name_fix, "UTC+05:30");

        let utc_ms = 1_766_448_000_000; // 2025-12-23T00:00:00Z
        let e_sh = format_world_clock(utc_ms, "Asia/Shanghai", Some("上海"), Some("UTC"), false).unwrap();
        assert_eq!(e_sh.time, "08:00:00");
        assert_eq!(e_sh.diff_label, "+8h");
        assert_eq!(e_sh.day_relation, "今日");

        let e_ny = format_world_clock(utc_ms, "America/New_York", None, Some("UTC"), false).unwrap();
        assert_eq!(e_ny.time, "19:00:00");
        assert_eq!(e_ny.diff_label, "-5h");
        assert_eq!(e_ny.day_relation, "昨日");

        let _ = (tz_sh, tz_ny, tz_fix);
    }

    #[test]
    fn parses_cutover_target_times_and_durations() {
        // 2025-12-23T15:30:00Z = 2025-12-23 23:30:00 +08:00
        let now_ms = 1_766_503_800_000;
        let target_ms = parse_target_datetime_ms("00:00:00", now_ms, "Asia/Shanghai", true).unwrap();
        // Should automatically roll to next day 00:00:00 (+30 min = +1_800_000 ms)
        assert_eq!(target_ms - now_ms, 1_800_000);

        assert_eq!(parse_duration_secs("15m").unwrap(), 900);
        assert_eq!(parse_duration_secs("1h30m10s").unwrap(), 5410);
        assert_eq!(parse_duration_secs("00:05:30").unwrap(), 330);
    }
}

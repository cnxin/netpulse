//! Concurrent rootless real-time MTR & Fast Traceroute engine.
//!
//! - Windows IPv4: Win32 `IcmpSendEcho` (`Iphlpapi.dll`, zero admin privileges, zero child processes).
//! - macOS / Linux / Android: Concurrent rootless per-TTL system `ping` probes (`-m` on macOS, `-t` on Linux/Android).
//! - Supports continuous real-time MTR and fast multi-round tracing, ECMP multi-path tracking,
//!   P95 / StDev (jitter), recent-RTT sparkline history, asynchronous GeoIP / ASN / rDNS enrichment,
//!   and offline RFC1918 / CGNAT / TUN / Chinese backbone tagging.

use std::collections::{HashMap, HashSet};
use std::net::IpAddr;
#[cfg(target_os = "windows")]
use std::net::Ipv4Addr;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use futures_util::future::join_all;
use serde::{Deserialize, Serialize};
use tokio::net::lookup_host;
use tokio::process::Command;
use tokio::sync::Semaphore;

use super::http_proxy::build_configured_client;
use super::ping::parse_ttl_ping_reply;
use super::{configure_hidden_command, decode_os_bytes, validate_host};

static MTR_SESSION_SEQ: AtomicU64 = AtomicU64::new(0);
static MTR_CANCEL_FLAG: AtomicBool = AtomicBool::new(false);

const MAX_STORED_SAMPLES: usize = 200;
const RECENT_SPARK_LEN: usize = 24;

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MtrRunRequest {
    pub host: String,
    pub max_hops: Option<u8>,
    pub interval_ms: Option<u64>,
    pub timeout_ms: Option<u64>,
    pub payload_bytes: Option<u16>,
    /// `0` = continuous real-time MTR; `1..=100` = fixed rounds (e.g. Fast Trace = 3).
    pub rounds: Option<u32>,
    pub prefer_ipv6: Option<bool>,
    pub lookup_geo: Option<bool>,
    pub lookup_rdns: Option<bool>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MtrHopSnapshot {
    pub hop: u8,
    pub ip: Option<String>,
    pub alternate_ips: Vec<String>,
    pub hostname: Option<String>,
    pub geo: Option<String>,
    pub asn: Option<String>,
    pub isp: Option<String>,
    pub backbone_tag: Option<String>,
    pub sent: u32,
    pub recv: u32,
    pub loss_pct: f64,
    pub last_ms: Option<f64>,
    pub avg_ms: Option<f64>,
    pub best_ms: Option<f64>,
    pub worst_ms: Option<f64>,
    pub p95_ms: Option<f64>,
    pub stdev_ms: Option<f64>,
    pub recent_rtts: Vec<Option<f64>>,
    pub reached: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "event", content = "data", rename_all = "camelCase")]
pub enum MtrStreamEvent {
    #[serde(rename_all = "camelCase")]
    Started {
        host: String,
        target_ip: String,
        is_ipv6: bool,
        engine: String,
        max_hops: u8,
        continuous: bool,
    },
    #[serde(rename_all = "camelCase")]
    Round {
        round: u32,
        total_rounds: Option<u32>,
        reached: bool,
        discovered_hops: u8,
        elapsed_ms: u64,
        hops: Vec<MtrHopSnapshot>,
    },
    #[serde(rename_all = "camelCase")]
    Done {
        host: String,
        target_ip: String,
        rounds: u32,
        reached: bool,
        cancelled: bool,
        elapsed_ms: u64,
        hops: Vec<MtrHopSnapshot>,
    },
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MtrFinalResult {
    pub host: String,
    pub target_ip: String,
    pub engine: String,
    pub rounds: u32,
    pub reached: bool,
    pub cancelled: bool,
    pub elapsed_ms: u64,
    pub hops: Vec<MtrHopSnapshot>,
}

#[derive(Debug, Clone, Default)]
struct IpMeta {
    hostname: Option<String>,
    geo: Option<String>,
    asn: Option<String>,
    isp: Option<String>,
    backbone_tag: Option<String>,
    geo_fetched: bool,
    rdns_fetched: bool,
}

static IP_META_CACHE: OnceLock<Mutex<HashMap<String, IpMeta>>> = OnceLock::new();
static IP_META_INFLIGHT: OnceLock<Mutex<HashSet<String>>> = OnceLock::new();

fn meta_cache() -> &'static Mutex<HashMap<String, IpMeta>> {
    IP_META_CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

fn meta_inflight() -> &'static Mutex<HashSet<String>> {
    IP_META_INFLIGHT.get_or_init(|| Mutex::new(HashSet::new()))
}

fn is_mtr_cancelled(session_id: u64) -> bool {
    MTR_CANCEL_FLAG.load(Ordering::SeqCst) || MTR_SESSION_SEQ.load(Ordering::SeqCst) != session_id
}

pub fn native_mtr_cancel() {
    MTR_CANCEL_FLAG.store(true, Ordering::SeqCst);
}

#[derive(Debug, Clone)]
struct ProbeReply {
    ttl: u8,
    ip: Option<String>,
    rtt_ms: Option<f64>,
    reached: bool,
}

#[derive(Debug, Clone)]
struct HopAccumulator {
    hop: u8,
    primary_ip: Option<String>,
    ip_counts: HashMap<String, u32>,
    sent: u32,
    recv: u32,
    last_ms: Option<f64>,
    samples: Vec<f64>,
    recent_rtts: Vec<Option<f64>>,
    reached: bool,
}

impl HopAccumulator {
    fn new(hop: u8) -> Self {
        Self {
            hop,
            primary_ip: None,
            ip_counts: HashMap::new(),
            sent: 0,
            recv: 0,
            last_ms: None,
            samples: Vec::new(),
            recent_rtts: Vec::new(),
            reached: false,
        }
    }

    fn record(&mut self, reply: &ProbeReply) {
        self.sent = self.sent.saturating_add(1);
        if let Some(ip) = &reply.ip {
            self.recv = self.recv.saturating_add(1);
            let new_cnt = {
                let cnt = self.ip_counts.entry(ip.clone()).or_insert(0);
                *cnt = cnt.saturating_add(1);
                *cnt
            };

            // Sticky primary IP under ECMP: keep existing primary_ip unless another IP strictly
            // exceeds its hit count (prevents HashMap tie-breaking from flapping IP/Geo every round).
            let cur_count = self
                .primary_ip
                .as_deref()
                .and_then(|cur| self.ip_counts.get(cur).copied())
                .unwrap_or(0);
            if new_cnt > cur_count || self.primary_ip.is_none() {
                self.primary_ip = Some(ip.clone());
            }

            if reply.reached {
                self.reached = true;
            }
            if let Some(rtt) = reply.rtt_ms {
                let rounded = (rtt * 100.0).round() / 100.0;
                self.last_ms = Some(rounded);
                self.samples.push(rounded);
                if self.samples.len() > MAX_STORED_SAMPLES {
                    self.samples.remove(0);
                }
                self.recent_rtts.push(Some(rounded));
            } else {
                self.recent_rtts.push(None);
            }
        } else {
            self.recent_rtts.push(None);
        }
        if self.recent_rtts.len() > RECENT_SPARK_LEN {
            self.recent_rtts.remove(0);
        }
    }

    fn snapshot(&self) -> MtrHopSnapshot {
        let loss_pct = if self.sent == 0 {
            0.0
        } else {
            let lost = self.sent.saturating_sub(self.recv);
            (((lost as f64) * 100.0 / (self.sent as f64)) * 10.0).round() / 10.0
        };

        let stats = compute_hop_stats(&self.samples);

        let mut alternate_ips: Vec<String> = self
            .ip_counts
            .keys()
            .filter(|k| self.primary_ip.as_ref() != Some(*k))
            .cloned()
            .collect();
        alternate_ips.sort();

        let meta = self
            .primary_ip
            .as_deref()
            .map(get_cached_or_offline_meta)
            .unwrap_or_default();

        MtrHopSnapshot {
            hop: self.hop,
            ip: self.primary_ip.clone(),
            alternate_ips,
            hostname: meta.hostname,
            geo: meta.geo,
            asn: meta.asn,
            isp: meta.isp,
            backbone_tag: meta.backbone_tag,
            sent: self.sent,
            recv: self.recv,
            loss_pct,
            last_ms: self.last_ms,
            avg_ms: stats.avg,
            best_ms: stats.best,
            worst_ms: stats.worst,
            p95_ms: stats.p95,
            stdev_ms: stats.stdev,
            recent_rtts: self.recent_rtts.clone(),
            reached: self.reached,
        }
    }
}

#[derive(Debug, Clone, Copy, Default)]
pub struct HopRttStats {
    pub avg: Option<f64>,
    pub best: Option<f64>,
    pub worst: Option<f64>,
    pub p95: Option<f64>,
    pub stdev: Option<f64>,
}

pub fn compute_hop_stats(samples: &[f64]) -> HopRttStats {
    if samples.is_empty() {
        return HopRttStats::default();
    }
    let n = samples.len() as f64;
    let sum: f64 = samples.iter().sum();
    let avg = sum / n;

    let mut sorted = samples.to_vec();
    sorted.sort_by(|a, b| a.total_cmp(b));
    let best = sorted[0];
    let worst = sorted[sorted.len() - 1];
    let p95_idx = ((sorted.len() as f64 * 0.95).ceil() as usize)
        .saturating_sub(1)
        .min(sorted.len() - 1);
    let p95 = sorted[p95_idx];

    let variance = if samples.len() <= 1 {
        0.0
    } else {
        samples.iter().map(|v| (v - avg).powi(2)).sum::<f64>() / n
    };
    let stdev = variance.sqrt();

    let r2 = |v: f64| (v * 100.0).round() / 100.0;
    HopRttStats {
        avg: Some(r2(avg)),
        best: Some(r2(best)),
        worst: Some(r2(worst)),
        p95: Some(r2(p95)),
        stdev: Some(r2(stdev)),
    }
}

/// Classifies non-routable / private / CGNAT / proxy TUN IP addresses completely offline.
pub fn classify_special_ip(ip_str: &str) -> Option<(&'static str, Option<&'static str>)> {
    let ip: IpAddr = ip_str.parse().ok()?;
    match ip {
        IpAddr::V4(v4) => {
            let [a, b, _, _] = v4.octets();
            if v4.is_loopback() {
                return Some(("本机回环 (Loopback)", Some("Loopback")));
            }
            if a == 10 || (a == 172 && (16..=31).contains(&b)) || (a == 192 && b == 168) {
                return Some(("局域网内网 (RFC1918)", Some("LAN")));
            }
            if a == 100 && (64..=127).contains(&b) {
                return Some(("运营商内网 (CGNAT)", Some("CGNAT")));
            }
            if a == 198 && (b == 18 || b == 19) {
                return Some(("本地代理 / 虚拟网卡 (TUN)", Some("TUN")));
            }
            if a == 169 && b == 254 {
                return Some(("链路本地地址 (APIPA)", Some("Link-Local")));
            }
            None
        }
        IpAddr::V6(v6) => {
            if v6.is_loopback() {
                return Some(("本机回环 (IPv6)", Some("Loopback")));
            }
            let seg0 = v6.segments()[0];
            if (seg0 & 0xfe00) == 0xfc00 {
                return Some(("IPv6 唯一本地地址 (ULA)", Some("ULA")));
            }
            if (seg0 & 0xffc0) == 0xfe80 {
                return Some(("IPv6 链路本地地址", Some("Link-Local")));
            }
            None
        }
    }
}

/// Recognizes prominent Chinese & global backbone networks by ASN, ISP string, or well-known prefix.
pub fn recognize_backbone(
    asn: Option<&str>,
    isp: Option<&str>,
    ip_str: &str,
) -> Option<String> {
    if ip_str.starts_with("59.43.") {
        return Some("电信 CN2".to_string());
    }
    if ip_str.starts_with("202.97.") {
        return Some("电信 163".to_string());
    }
    if ip_str.starts_with("218.105.") || ip_str.starts_with("210.51.") {
        return Some("联通 9929".to_string());
    }
    if let Some(a) = asn {
        let up = a.trim().to_ascii_uppercase();
        let num = up.strip_prefix("AS").unwrap_or(&up);
        let tag = match num {
            "4809" => Some("电信 CN2"),
            "4134" => Some("电信 163"),
            "9929" => Some("联通 9929"),
            "4837" => Some("联通 169"),
            "58807" => Some("移动 CMIN2"),
            "58453" => Some("移动 CMI"),
            "9808" => Some("移动 CMNET"),
            "4538" => Some("教育网 CERNET"),
            "45102" | "37963" => Some("阿里云"),
            "45090" | "132203" => Some("腾讯云"),
            "13335" => Some("Cloudflare"),
            "15169" => Some("Google"),
            "16509" => Some("AWS"),
            "8075" => Some("Microsoft"),
            _ => None,
        };
        if let Some(t) = tag {
            return Some(t.to_string());
        }
    }
    if let Some(org) = isp {
        let low = org.to_ascii_lowercase();
        if low.contains("cn2") || low.contains("chinatelecom next") {
            return Some("电信 CN2".to_string());
        }
        if low.contains("cmin2") {
            return Some("移动 CMIN2".to_string());
        }
    }
    None
}

fn get_cached_or_offline_meta(ip: &str) -> IpMeta {
    if let Ok(guard) = meta_cache().lock() {
        if let Some(m) = guard.get(ip) {
            return m.clone();
        }
    }
    if let Some((geo, tag)) = classify_special_ip(ip) {
        return IpMeta {
            geo: Some(geo.to_string()),
            backbone_tag: tag.map(|s| s.to_string()),
            geo_fetched: true,
            rdns_fetched: true,
            ..Default::default()
        };
    }
    IpMeta {
        backbone_tag: recognize_backbone(None, None, ip),
        ..Default::default()
    }
}

fn build_ptr_domain(ip: IpAddr) -> String {
    match ip {
        IpAddr::V4(v4) => {
            let [a, b, c, d] = v4.octets();
            format!("{d}.{c}.{b}.{a}.in-addr.arpa")
        }
        IpAddr::V6(v6) => {
            let mut nibbles = Vec::with_capacity(32);
            for byte in v6.octets().iter().rev() {
                nibbles.push(format!("{:x}", byte & 0x0f));
                nibbles.push(format!("{:x}", byte >> 4));
            }
            format!("{}.ip6.arpa", nibbles.join("."))
        }
    }
}

async fn fetch_rdns_doh(client: &reqwest::Client, ip_str: &str) -> Option<String> {
    let ip: IpAddr = ip_str.parse().ok()?;
    let ptr = build_ptr_domain(ip);
    let url = format!("https://dns.alidns.com/resolve?name={ptr}&type=PTR");
    let resp = tokio::time::timeout(Duration::from_millis(2400), client.get(&url).send())
        .await
        .ok()?
        .ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let val: serde_json::Value = resp.json().await.ok()?;
    let ans = val.get("Answer")?.as_array()?;
    for item in ans {
        if let Some(data) = item.get("data").and_then(|v| v.as_str()) {
            let clean = data.trim().trim_end_matches('.');
            if !clean.is_empty() {
                return Some(clean.to_string());
            }
        }
    }
    None
}

async fn fetch_geo_ip(client: &reqwest::Client, ip_str: &str) -> (Option<String>, Option<String>, Option<String>) {
    // 1. Primary: ipwho.is (supports zh-CN directly + ASN + ISP)
    let url1 = format!("https://ipwho.is/{ip_str}?lang=zh-CN");
    if let Ok(Ok(resp)) = tokio::time::timeout(Duration::from_millis(3200), client.get(&url1).send()).await {
        if resp.status().is_success() {
            if let Ok(v) = resp.json::<serde_json::Value>().await {
                if v.get("success").and_then(|b| b.as_bool()) == Some(true) {
                    let country = v.get("country").and_then(|s| s.as_str()).unwrap_or("");
                    let region = v.get("region").and_then(|s| s.as_str()).unwrap_or("");
                    let city = v.get("city").and_then(|s| s.as_str()).unwrap_or("");
                    let mut parts: Vec<&str> = Vec::new();
                    for p in [country, region, city] {
                        let t = p.trim();
                        if !t.is_empty() && !parts.contains(&t) {
                            parts.push(t);
                        }
                    }
                    let geo = if parts.is_empty() { None } else { Some(parts.join(" · ")) };
                    let conn = v.get("connection");
                    let asn = conn
                        .and_then(|c| c.get("asn"))
                        .and_then(|a| a.as_u64())
                        .filter(|&n| n > 0)
                        .map(|n| format!("AS{n}"));
                    let isp = conn
                        .and_then(|c| c.get("isp").or_else(|| c.get("org")))
                        .and_then(|s| s.as_str())
                        .map(|s| s.trim().to_string())
                        .filter(|s| !s.is_empty());
                    return (geo, asn, isp);
                }
            }
        }
    }

    // 2. Fallback: api.ip.sb
    let url2 = format!("https://api.ip.sb/geoip/{ip_str}");
    if let Ok(Ok(resp)) = tokio::time::timeout(Duration::from_millis(3000), client.get(&url2).send()).await {
        if resp.status().is_success() {
            if let Ok(v) = resp.json::<serde_json::Value>().await {
                let country = v.get("country").and_then(|s| s.as_str()).unwrap_or("");
                let region = v.get("region").and_then(|s| s.as_str()).unwrap_or("");
                let city = v.get("city").and_then(|s| s.as_str()).unwrap_or("");
                let mut parts: Vec<&str> = Vec::new();
                for p in [country, region, city] {
                    let t = p.trim();
                    if !t.is_empty() && !parts.contains(&t) {
                        parts.push(t);
                    }
                }
                let geo = if parts.is_empty() { None } else { Some(parts.join(" · ")) };
                let asn = v
                    .get("asn")
                    .and_then(|a| a.as_u64())
                    .filter(|&n| n > 0)
                    .map(|n| format!("AS{n}"));
                let isp = v
                    .get("isp")
                    .or_else(|| v.get("organization"))
                    .and_then(|s| s.as_str())
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty());
                if geo.is_some() || asn.is_some() {
                    return (geo, asn, isp);
                }
            }
        }
    }

    (None, None, None)
}

fn spawn_enrichment_for_ips(ips: Vec<String>, need_geo: bool, need_rdns: bool) {
    if !need_geo && !need_rdns {
        return;
    }
    let mut to_fetch: Vec<(String, bool, bool)> = Vec::new();
    for ip in ips {
        if classify_special_ip(&ip).is_some() {
            continue;
        }
        let existing = meta_cache()
            .lock()
            .ok()
            .and_then(|m| m.get(&ip).cloned());
        let do_geo = need_geo && !existing.as_ref().is_some_and(|e| e.geo_fetched);
        let do_rdns = need_rdns && !existing.as_ref().is_some_and(|e| e.rdns_fetched);
        if !do_geo && !do_rdns {
            continue;
        }
        let added = meta_inflight()
            .lock()
            .ok()
            .map(|mut s| s.insert(ip.clone()))
            .unwrap_or(false);
        if added {
            to_fetch.push((ip, do_geo, do_rdns));
        }
    }
    if to_fetch.is_empty() {
        return;
    }

    tokio::spawn(async move {
        let Ok((client, _route)) =
            build_configured_client("system", None, Duration::from_secs(4), false, true).await
        else {
            if let Ok(mut inf) = meta_inflight().lock() {
                for (ip, _, _) in &to_fetch {
                    inf.remove(ip);
                }
            }
            return;
        };
        let sem = Arc::new(Semaphore::new(6));
        let mut futs = Vec::with_capacity(to_fetch.len());
        for (ip, do_geo, do_rdns) in to_fetch {
            let client_c = client.clone();
            let sem_c = Arc::clone(&sem);
            futs.push(tokio::spawn(async move {
                let _permit = sem_c.acquire().await.ok();
                let mut entry = meta_cache()
                    .lock()
                    .ok()
                    .and_then(|m| m.get(&ip).cloned())
                    .unwrap_or_default();
                if do_geo {
                    let (geo, asn, isp) = fetch_geo_ip(&client_c, &ip).await;
                    if geo.is_some() {
                        entry.geo = geo;
                    }
                    if asn.is_some() {
                        entry.asn = asn;
                    }
                    if isp.is_some() {
                        entry.isp = isp;
                    }
                    entry.backbone_tag =
                        recognize_backbone(entry.asn.as_deref(), entry.isp.as_deref(), &ip);
                    entry.geo_fetched = true;
                }
                if do_rdns {
                    if let Some(host) = fetch_rdns_doh(&client_c, &ip).await {
                        entry.hostname = Some(host);
                    }
                    entry.rdns_fetched = true;
                }
                if let Ok(mut guard) = meta_cache().lock() {
                    if guard.len() > 1024 {
                        guard.clear();
                    }
                    guard.insert(ip.clone(), entry);
                }
                if let Ok(mut inf) = meta_inflight().lock() {
                    inf.remove(&ip);
                }
            }));
        }
        let _ = join_all(futs).await;
    });
}

async fn resolve_target_ip(clean_host: &str, prefer_ipv6: bool) -> Result<IpAddr, String> {
    if let Ok(ip) = clean_host.parse::<IpAddr>() {
        return Ok(ip);
    }
    let lookup_target = if clean_host.contains(':') && !clean_host.starts_with('[') {
        format!("[{clean_host}]:80")
    } else {
        format!("{clean_host}:80")
    };
    let addrs: Vec<IpAddr> = tokio::time::timeout(Duration::from_secs(4), lookup_host(lookup_target))
        .await
        .map_err(|_| format!("DNS 解析超时：{clean_host}"))?
        .map_err(|e| format!("DNS 解析失败（{clean_host}）：{e}"))?
        .map(|sa| sa.ip())
        .collect();
    if addrs.is_empty() {
        return Err(format!("未解析到目标 IP：{clean_host}"));
    }
    if prefer_ipv6 {
        if let Some(v6) = addrs.iter().copied().find(|a| a.is_ipv6()) {
            return Ok(v6);
        }
    } else if let Some(v4) = addrs.iter().copied().find(|a| a.is_ipv4()) {
        return Ok(v4);
    }
    Ok(addrs[0])
}

#[cfg(target_os = "windows")]
async fn probe_ttl_windows_v4(
    dest: Ipv4Addr,
    ttl: u8,
    timeout_ms: u64,
    payload_bytes: u16,
) -> ProbeReply {
    let dest_str = dest.to_string();
    let res = tokio::task::spawn_blocking(move || {
        use windows_sys::Win32::Foundation::INVALID_HANDLE_VALUE;
        use windows_sys::Win32::NetworkManagement::IpHelper::{
            IcmpCloseHandle, IcmpCreateFile, IcmpSendEcho, ICMP_ECHO_REPLY, ICMP_ECHO_REPLY32,
            IP_DEST_HOST_UNREACHABLE, IP_DEST_NET_UNREACHABLE, IP_DEST_PORT_UNREACHABLE,
            IP_OPTION_INFORMATION, IP_SUCCESS, IP_TTL_EXPIRED_REASSEM, IP_TTL_EXPIRED_TRANSIT,
        };

        let handle = unsafe { IcmpCreateFile() };
        if handle.is_null() || handle == INVALID_HANDLE_VALUE {
            return None;
        }
        struct HandleGuard(windows_sys::Win32::Foundation::HANDLE);
        impl Drop for HandleGuard {
            fn drop(&mut self) {
                unsafe {
                    IcmpCloseHandle(self.0);
                }
            }
        }
        let _guard = HandleGuard(handle);

        let dest_u32 = u32::from_ne_bytes(dest.octets());
        let payload = vec![0x4Eu8; payload_bytes.clamp(16, 1400) as usize];
        let opts = IP_OPTION_INFORMATION {
            Ttl: ttl,
            Tos: 0,
            Flags: 0,
            OptionsSize: 0,
            OptionsData: std::ptr::null_mut(),
        };
        let hdr_sz = std::mem::size_of::<ICMP_ECHO_REPLY>()
            .max(std::mem::size_of::<ICMP_ECHO_REPLY32>());
        let mut reply_buf = vec![0u8; hdr_sz + payload.len() + 64];

        let t0 = Instant::now();
        let count = unsafe {
            IcmpSendEcho(
                handle,
                dest_u32,
                payload.as_ptr() as *const core::ffi::c_void,
                payload.len() as u16,
                &opts,
                reply_buf.as_mut_ptr() as *mut core::ffi::c_void,
                reply_buf.len() as u32,
                timeout_ms.clamp(250, 5000) as u32,
            )
        };
        let wall_ms = t0.elapsed().as_secs_f64() * 1000.0;
        if count == 0 || reply_buf.len() < 12 {
            return None;
        }

        // First 12 bytes (Address, Status, RoundTripTime) have identical layout on both 32-bit and 64-bit Windows.
        let addr_raw = u32::from_ne_bytes([reply_buf[0], reply_buf[1], reply_buf[2], reply_buf[3]]);
        let status = u32::from_ne_bytes([reply_buf[4], reply_buf[5], reply_buf[6], reply_buf[7]]);
        let rtt_u32 = u32::from_ne_bytes([reply_buf[8], reply_buf[9], reply_buf[10], reply_buf[11]]);

        let valid_reply = matches!(
            status,
            IP_SUCCESS
                | IP_TTL_EXPIRED_TRANSIT
                | IP_TTL_EXPIRED_REASSEM
                | IP_DEST_NET_UNREACHABLE
                | IP_DEST_HOST_UNREACHABLE
                | IP_DEST_PORT_UNREACHABLE
        );
        if !valid_reply || addr_raw == 0 {
            return None;
        }
        let hop_ip = Ipv4Addr::from(addr_raw.to_ne_bytes()).to_string();
        let reached = status == IP_SUCCESS || hop_ip == dest_str;
        // Prefer sub-millisecond wall measurement when kernel reports 0ms, or kernel RTT when plausible.
        let rtt = if rtt_u32 == 0 {
            wall_ms.max(0.1)
        } else if (wall_ms - rtt_u32 as f64).abs() <= 2.0 {
            wall_ms
        } else {
            rtt_u32 as f64
        };
        Some((hop_ip, rtt, reached))
    })
    .await
    .ok()
    .flatten();

    match res {
        Some((ip, rtt, reached)) => ProbeReply {
            ttl,
            ip: Some(ip),
            rtt_ms: Some(rtt),
            reached,
        },
        None => ProbeReply {
            ttl,
            ip: None,
            rtt_ms: None,
            reached: false,
        },
    }
}

async fn probe_ttl_via_ping(
    target_ip: IpAddr,
    ttl: u8,
    timeout_ms: u64,
    payload_bytes: u16,
) -> ProbeReply {
    let ip_str = target_ip.to_string();
    let is_v6 = target_ip.is_ipv6();
    let size = payload_bytes.clamp(16, 1400).to_string();
    let ttl_str = ttl.to_string();

    let mut cmd = if cfg!(target_os = "macos") {
        if is_v6 {
            let mut c = Command::new("/sbin/ping6");
            c.args(["-n", "-c", "1", "-h", &ttl_str, "-s", &size, &ip_str]);
            c
        } else {
            let mut c = Command::new("/sbin/ping");
            c.args([
                "-n",
                "-c",
                "1",
                "-m",
                &ttl_str,
                "-s",
                &size,
                "-W",
                &timeout_ms.to_string(),
                &ip_str,
            ]);
            c
        }
    } else if cfg!(target_os = "android") {
        let sec = timeout_ms.div_ceil(1000).max(1).to_string();
        let bin = if is_v6 { "/system/bin/ping6" } else { "/system/bin/ping" };
        let mut c = Command::new(bin);
        c.args(["-n", "-c", "1", "-t", &ttl_str, "-s", &size, "-W", &sec, &ip_str]);
        c
    } else if cfg!(target_os = "windows") {
        let mut c = Command::new("ping");
        if is_v6 {
            c.args(["-6", "-n", "1", "-w", &timeout_ms.to_string(), &ip_str]);
        } else {
            c.args([
                "-4",
                "-n",
                "1",
                "-i",
                &ttl_str,
                "-l",
                &size,
                "-w",
                &timeout_ms.to_string(),
                &ip_str,
            ]);
        }
        c
    } else {
        let sec = timeout_ms.div_ceil(1000).max(1).to_string();
        let mut c = Command::new("ping");
        if is_v6 {
            c.arg("-6");
        }
        c.args(["-n", "-c", "1", "-t", &ttl_str, "-s", &size, "-W", &sec, &ip_str]);
        c
    };
    configure_hidden_command(&mut cmd);

    let t0 = Instant::now();
    let out = match tokio::time::timeout(Duration::from_millis(timeout_ms + 900), cmd.output()).await {
        Ok(Ok(o)) => o,
        _ => {
            return ProbeReply {
                ttl,
                ip: None,
                rtt_ms: None,
                reached: false,
            };
        }
    };
    let wall_ms = t0.elapsed().as_secs_f64() * 1000.0;
    let combined = format!(
        "{}\n{}",
        decode_os_bytes(&out.stdout),
        decode_os_bytes(&out.stderr)
    );
    let (ip_opt, rtt_opt, is_dest) = parse_ttl_ping_reply(&combined, out.status.success());
    let reached = is_dest || ip_opt.as_deref() == Some(ip_str.as_str());
    let rtt_ms = ip_opt.as_ref().map(|_| rtt_opt.unwrap_or(wall_ms));
    ProbeReply {
        ttl,
        ip: ip_opt,
        rtt_ms,
        reached,
    }
}

async fn probe_single_ttl(
    target_ip: IpAddr,
    ttl: u8,
    timeout_ms: u64,
    payload_bytes: u16,
) -> ProbeReply {
    #[cfg(target_os = "windows")]
    {
        if let IpAddr::V4(v4) = target_ip {
            return probe_ttl_windows_v4(v4, ttl, timeout_ms, payload_bytes).await;
        }
    }
    probe_ttl_via_ping(target_ip, ttl, timeout_ms, payload_bytes).await
}

async fn probe_round_concurrent(
    target_ip: IpAddr,
    max_ttl: u8,
    timeout_ms: u64,
    payload_bytes: u16,
) -> Vec<ProbeReply> {
    let sem = Arc::new(Semaphore::new(20));
    let mut futs = Vec::with_capacity(max_ttl as usize);
    for ttl in 1..=max_ttl {
        let sem_c = Arc::clone(&sem);
        futs.push(async move {
            let _permit = sem_c.acquire().await.ok();
            probe_single_ttl(target_ip, ttl, timeout_ms, payload_bytes).await
        });
    }
    let mut replies = join_all(futs).await;
    replies.sort_by_key(|r| r.ttl);
    replies
}

/// Runs concurrent real-time MTR (continuous when `rounds == 0`, or fast multi-round when `rounds > 0`).
pub async fn native_mtr_stream<F>(
    req: MtrRunRequest,
    on_event: F,
) -> Result<MtrFinalResult, String>
where
    F: Fn(MtrStreamEvent) + Send + Sync,
{
    let clean_host = validate_host(&req.host)?;
    if cfg!(target_os = "ios") {
        return Err("iOS 系统沙盒限制调用底层 ICMP 路由探测，请在桌面端或 Android 端使用 MTR".to_string());
    }

    let max_hops = req.max_hops.unwrap_or(20).clamp(1, 30);
    let interval_ms = req.interval_ms.unwrap_or(1000).clamp(400, 5000);
    let timeout_ms = req.timeout_ms.unwrap_or(1500).clamp(400, 4000);
    let payload_bytes = req.payload_bytes.unwrap_or(56).clamp(16, 1400);
    let target_rounds = req.rounds.unwrap_or(0);
    let continuous = target_rounds == 0;
    let total_rounds_opt = if continuous { None } else { Some(target_rounds.min(100)) };
    let prefer_ipv6 = req.prefer_ipv6.unwrap_or(false);
    let lookup_geo = req.lookup_geo.unwrap_or(true);
    let lookup_rdns = req.lookup_rdns.unwrap_or(false);

    let session_id = MTR_SESSION_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
    MTR_CANCEL_FLAG.store(false, Ordering::SeqCst);

    let target_ip = resolve_target_ip(&clean_host, prefer_ipv6).await?;
    let target_ip_str = target_ip.to_string();
    let engine = if cfg!(target_os = "windows") && target_ip.is_ipv4() {
        "ICMP 并发探测".to_string()
    } else {
        "ICMP TTL 并发探测".to_string()
    };

    on_event(MtrStreamEvent::Started {
        host: clean_host.clone(),
        target_ip: target_ip_str.clone(),
        is_ipv6: target_ip.is_ipv6(),
        engine: engine.clone(),
        max_hops,
        continuous,
    });

    let started = Instant::now();
    let mut accumulators: Vec<HopAccumulator> = (1..=max_hops).map(HopAccumulator::new).collect();
    let mut discovered_end: Option<u8> = None;
    let mut active_limit = max_hops;
    let mut round: u32 = 0;
    let mut cancelled = false;

    loop {
        if is_mtr_cancelled(session_id) {
            cancelled = true;
            break;
        }
        if let Some(limit) = total_rounds_opt {
            if round >= limit {
                break;
            }
        }

        let round_start = Instant::now();
        round += 1;

        let probe_limit = discovered_end.unwrap_or(active_limit);
        let replies = probe_round_concurrent(target_ip, probe_limit, timeout_ms, payload_bytes).await;

        if is_mtr_cancelled(session_id) {
            cancelled = true;
            break;
        }

        // Find earliest TTL that reached destination in this round
        let mut round_dest_ttl: Option<u8> = None;
        for r in &replies {
            if r.reached {
                round_dest_ttl = Some(r.ttl);
                break;
            }
        }
        if let Some(dt) = round_dest_ttl {
            discovered_end = Some(match discovered_end {
                Some(prev) => prev.min(dt),
                None => dt,
            });
        }

        // Record all replies up to current probe_limit first so historical responders are preserved.
        let mut newly_seen_ips = Vec::new();
        for r in &replies {
            if r.ttl <= probe_limit {
                if let Some(acc) = accumulators.get_mut((r.ttl - 1) as usize) {
                    acc.record(r);
                    if let Some(ip) = &r.ip {
                        newly_seen_ips.push(ip.clone());
                    }
                }
            }
        }

        let effective_end = discovered_end.unwrap_or_else(|| {
            // Use cumulative responders across rounds (not just this single round) so an intermittent
            // packet drop at the furthest hop never shrinks/bounces the hop row count.
            let last_seen = accumulators
                .iter()
                .rev()
                .find(|a| a.primary_ip.is_some())
                .map(|a| a.hop)
                .unwrap_or(0);
            if round >= 2 && last_seen > 0 {
                (last_seen + 1).min(max_hops)
            } else {
                max_hops
            }
        });
        active_limit = effective_end;

        spawn_enrichment_for_ips(newly_seen_ips, lookup_geo, lookup_rdns);

        // On final round of a short non-continuous trace, give background GeoIP/rDNS a brief window to settle.
        if let Some(limit) = total_rounds_opt {
            if round >= limit && (lookup_geo || lookup_rdns) {
                let wait_deadline = tokio::time::Instant::now() + Duration::from_millis(900);
                while tokio::time::Instant::now() < wait_deadline {
                    if is_mtr_cancelled(session_id) {
                        cancelled = true;
                        break;
                    }
                    let pending = meta_inflight().lock().map(|s| !s.is_empty()).unwrap_or(false);
                    if !pending {
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(80)).await;
                }
            }
        }

        let hops: Vec<MtrHopSnapshot> = accumulators
            .iter()
            .take(effective_end as usize)
            .map(HopAccumulator::snapshot)
            .collect();

        on_event(MtrStreamEvent::Round {
            round,
            total_rounds: total_rounds_opt,
            reached: discovered_end.is_some(),
            discovered_hops: effective_end,
            elapsed_ms: started.elapsed().as_millis() as u64,
            hops,
        });

        if let Some(limit) = total_rounds_opt {
            if round >= limit {
                break;
            }
        }

        // Wait remaining interval while polling cancel every 80ms
        let spent = round_start.elapsed().as_millis() as u64;
        if spent < interval_ms {
            let mut rem = interval_ms - spent;
            while rem > 0 {
                if is_mtr_cancelled(session_id) {
                    cancelled = true;
                    break;
                }
                let step = rem.min(80);
                tokio::time::sleep(Duration::from_millis(step)).await;
                rem -= step;
            }
            if cancelled {
                break;
            }
        }
    }

    let final_end = discovered_end.unwrap_or(active_limit);
    let final_hops: Vec<MtrHopSnapshot> = accumulators
        .iter()
        .take(final_end as usize)
        .map(HopAccumulator::snapshot)
        .collect();
    let elapsed_ms = started.elapsed().as_millis() as u64;

    on_event(MtrStreamEvent::Done {
        host: clean_host.clone(),
        target_ip: target_ip_str.clone(),
        rounds: round,
        reached: discovered_end.is_some(),
        cancelled,
        elapsed_ms,
        hops: final_hops.clone(),
    });

    Ok(MtrFinalResult {
        host: clean_host,
        target_ip: target_ip_str,
        engine,
        rounds: round,
        reached: discovered_end.is_some(),
        cancelled,
        elapsed_ms,
        hops: final_hops,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn computes_accurate_hop_stats_and_p95_stdev() {
        let stats = compute_hop_stats(&[10.0, 20.0, 30.0, 40.0, 100.0]);
        assert_eq!(stats.avg, Some(40.0));
        assert_eq!(stats.best, Some(10.0));
        assert_eq!(stats.worst, Some(100.0));
        assert_eq!(stats.p95, Some(100.0));
        assert!(stats.stdev.unwrap() > 30.0 && stats.stdev.unwrap() < 33.0);
    }

    #[test]
    fn tracks_ecmp_alternates_and_loss_rate() {
        let mut acc = HopAccumulator::new(3);
        acc.record(&ProbeReply { ttl: 3, ip: Some("10.0.0.1".into()), rtt_ms: Some(12.4), reached: false });
        acc.record(&ProbeReply { ttl: 3, ip: Some("10.0.0.2".into()), rtt_ms: Some(15.2), reached: false });
        acc.record(&ProbeReply { ttl: 3, ip: Some("10.0.0.1".into()), rtt_ms: Some(11.8), reached: false });
        acc.record(&ProbeReply { ttl: 3, ip: None, rtt_ms: None, reached: false });

        let snap = acc.snapshot();
        assert_eq!(snap.ip.as_deref(), Some("10.0.0.1"));
        assert_eq!(snap.alternate_ips, vec!["10.0.0.2".to_string()]);
        assert_eq!(snap.sent, 4);
        assert_eq!(snap.recv, 3);
        assert_eq!(snap.loss_pct, 25.0);
        assert_eq!(snap.recent_rtts.len(), 4);
        assert_eq!(snap.geo.as_deref(), Some("局域网内网 (RFC1918)"));
        assert_eq!(snap.backbone_tag.as_deref(), Some("LAN"));

        // Tie on ECMP hit counts (2 vs 2) must stay sticky on 10.0.0.1 instead of flapping
        acc.record(&ProbeReply { ttl: 3, ip: Some("10.0.0.2".into()), rtt_ms: Some(14.1), reached: false });
        assert_eq!(acc.snapshot().ip.as_deref(), Some("10.0.0.1"));
        // Only switch primary_ip when challenger strictly exceeds hit count (3 > 2)
        acc.record(&ProbeReply { ttl: 3, ip: Some("10.0.0.2".into()), rtt_ms: Some(13.9), reached: false });
        assert_eq!(acc.snapshot().ip.as_deref(), Some("10.0.0.2"));
    }

    #[test]
    fn classifies_special_ips_and_chinese_backbones() {
        assert_eq!(classify_special_ip("198.18.0.1").unwrap().1, Some("TUN"));
        assert_eq!(classify_special_ip("100.64.12.3").unwrap().1, Some("CGNAT"));
        assert_eq!(classify_special_ip("192.168.1.1").unwrap().1, Some("LAN"));
        assert!(classify_special_ip("223.5.5.5").is_none());

        assert_eq!(recognize_backbone(Some("AS4809"), None, "59.43.1.1").as_deref(), Some("电信 CN2"));
        assert_eq!(recognize_backbone(Some("AS9929"), None, "218.105.1.1").as_deref(), Some("联通 9929"));
        assert_eq!(recognize_backbone(Some("AS58807"), None, "223.120.1.1").as_deref(), Some("移动 CMIN2"));
        assert_eq!(build_ptr_domain("223.5.5.5".parse().unwrap()), "5.5.5.223.in-addr.arpa");
    }
}

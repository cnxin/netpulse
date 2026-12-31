use std::borrow::Cow;
use std::collections::{HashMap, VecDeque};
use std::fs::{self, File, OpenOptions};
use std::io::{BufWriter, Write};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, UNIX_EPOCH};

use jiff::Zoned;
use russh::client::{self, Handle, KeyboardInteractiveAuthResponse};
use russh::keys::{decode_secret_key, HashAlg, PrivateKeyWithHashAlg, PublicKeyOrCertificate};
use russh::{cipher, kex, mac, ChannelMsg, Preferred, Pty};
use russh_sftp::client::SftpSession;
use russh_sftp::protocol::FileAttributes;
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::{mpsc, Mutex as AsyncMutex};

use super::validate_host;

static TERM_SEQ: AtomicU64 = AtomicU64::new(0);
static SUB_SEQ: AtomicU64 = AtomicU64::new(0);
const TERM_RING_MAX_BYTES: usize = 512 * 1024;

// =============================================================================
// Public Data Models
// =============================================================================

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SerialPortRow {
    pub name: String,
    pub port_type: String,
    pub description: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SshConfigHost {
    pub alias: String,
    pub host_name: String,
    pub port: u16,
    pub user: Option<String>,
    pub identity_file: Option<String>,
    pub proxy_jump: Option<String>,
    pub source_file: String,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TermOpenRequest {
    /// `"ssh"` | `"telnet"` | `"serial"` | `"local"`
    pub protocol: String,
    pub host: Option<String>,
    pub port: Option<u16>,
    pub username: Option<String>,
    /// In-memory only; never persisted
    pub password: Option<String>,
    /// Optional PEM / OpenSSH / PuTTY PPK private key content (in-memory only)
    pub private_key_pem: Option<String>,
    pub key_passphrase: Option<String>,
    /// Serial device path (e.g. `COM3`, `/dev/cu.usbserial-0001`, `/dev/ttyUSB0`)
    pub serial_port: Option<String>,
    pub baud_rate: Option<u32>,
    /// Serial data bits: `5` | `6` | `7` | `8` (default `8`)
    pub data_bits: Option<u8>,
    /// Serial parity: `"none"` | `"odd"` | `"even"` (default `"none"`)
    pub parity: Option<String>,
    /// Serial stop bits: `1` | `2` (default `1`)
    pub stop_bits: Option<u8>,
    /// Serial flow control: `"none"` | `"software"` | `"hardware"` (default `"none"`)
    pub flow_control: Option<String>,
    /// Optional local shell command override (e.g. `/bin/zsh`, `powershell.exe`)
    pub shell: Option<String>,
    /// Character encoding: `"auto"` | `"utf8"` | `"gbk"` | `"latin1"` (default `"auto"`)
    pub charset: Option<String>,
    /// Periodic anti-idle keepalive interval in seconds (`0` disables; default `30`)
    pub anti_idle_sec: Option<u64>,
    /// Known SSH host key SHA-256 fingerprint for TOFU verification
    pub known_fingerprint: Option<String>,
    /// When `Some(false)`, unknown/changed SSH host keys abort BEFORE auth and return `TOFU_UNKNOWN|...` / `TOFU_MISMATCH|...`
    pub trust_new_host: Option<bool>,
    /// Optional SSH ProxyJump bastion host (all credentials in-memory only)
    pub jump_host: Option<String>,
    pub jump_port: Option<u16>,
    pub jump_username: Option<String>,
    pub jump_password: Option<String>,
    pub jump_private_key_pem: Option<String>,
    pub jump_key_passphrase: Option<String>,
    pub cols: Option<u16>,
    pub rows: Option<u16>,
    pub timeout_ms: Option<u64>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TermSessionInfo {
    pub session_id: String,
    pub protocol: String,
    pub title: String,
    pub sftp_supported: bool,
    pub host_fingerprint: Option<String>,
    pub host_key_type: Option<String>,
    pub subscriber_id: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TermSessionSummary {
    pub session_id: String,
    pub protocol: String,
    pub title: String,
    pub host_label: String,
    pub sftp_supported: bool,
    pub host_fingerprint: Option<String>,
    pub host_key_type: Option<String>,
    pub cols: u16,
    pub rows: u16,
    pub charset: String,
    pub subscriber_count: usize,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TermAttachResult {
    pub session: TermSessionSummary,
    pub backlog: String,
    pub subscriber_id: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase", tag = "event", content = "data")]
pub enum TermStreamEvent {
    #[serde(rename_all = "camelCase")]
    Data { session_id: String, text: String },
    #[serde(rename_all = "camelCase")]
    Closed { session_id: String, reason: String },
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SftpFileEntry {
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub size: u64,
    pub modified_ms: Option<u64>,
    pub permissions: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SftpDownloadResult {
    pub saved_path: String,
    pub bytes: usize,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SshTunnelStartRequest {
    pub session_id: String,
    /// `"local"` (-L) | `"socks5"` (-D)
    pub kind: String,
    pub local_bind: Option<String>,
    pub local_port: u16,
    pub remote_host: Option<String>,
    pub remote_port: Option<u16>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SshTunnelInfo {
    pub tunnel_id: String,
    pub session_id: String,
    pub kind: String,
    pub local_addr: String,
    pub remote_addr: Option<String>,
    pub active_connections: usize,
    pub tx_bytes: u64,
    pub rx_bytes: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LinuxNicCounters {
    pub name: String,
    pub rx_bytes: u64,
    pub tx_bytes: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LinuxStatsSnapshot {
    pub kernel: String,
    pub uptime_sec: u64,
    pub load1: f64,
    pub load5: f64,
    pub load15: f64,
    pub cpu_total_ticks: u64,
    pub cpu_idle_ticks: u64,
    pub mem_total_kb: u64,
    pub mem_avail_kb: u64,
    pub mem_used_pct: f64,
    pub disk_total_kb: u64,
    pub disk_used_kb: u64,
    pub disk_used_pct: f64,
    pub nics: Vec<LinuxNicCounters>,
    pub sampled_at_ms: u64,
}

// =============================================================================
// Stateful Streaming Charset Codec (Auto UTF-8/GBK / UTF-8 / GBK / Latin-1)
// =============================================================================

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TermCharset {
    Auto,
    Utf8,
    Gbk,
    Latin1,
}

impl TermCharset {
    pub fn parse(raw: Option<&str>) -> Self {
        match raw.map(str::trim).unwrap_or("auto").to_ascii_lowercase().as_str() {
            "utf8" | "utf-8" => Self::Utf8,
            "gbk" | "gb18030" | "gb2312" => Self::Gbk,
            "latin1" | "iso-8859-1" => Self::Latin1,
            _ => Self::Auto,
        }
    }
}

/// Stateful streaming decoder/encoder supporting Auto (UTF-8/GBK), UTF-8, GBK, and Latin-1
/// across arbitrary TCP/serial chunk boundaries without tearing multi-byte CJK glyphs or
/// turning stray/reflected Telnet high bytes into `U+FFFD` or mojibake.
#[derive(Debug)]
pub struct TerminalStreamCodec {
    charset: TermCharset,
    carry: Vec<u8>,
    auto_detected_gbk: bool,
}

impl TerminalStreamCodec {
    pub fn new(charset: TermCharset) -> Self {
        Self {
            charset,
            carry: Vec::new(),
            auto_detected_gbk: false,
        }
    }

    pub fn charset(&self) -> TermCharset {
        self.charset
    }

    pub fn auto_detected_gbk(&self) -> bool {
        self.auto_detected_gbk
    }

    pub fn set_charset(&mut self, next: TermCharset) {
        if self.charset == next {
            return;
        }
        self.charset = next;
        self.carry.clear();
        self.auto_detected_gbk = false;
    }

    /// Standard GB2312 CJK & punctuation range (`0xA1..=0xEE`, `0xA1..=0xFE`), covering all 3,755
    /// Level-1 everyday Simplified Chinese characters + fullwidth punctuation while strictly
    /// excluding the entire RFC 854 Telnet command range (`0xF0..=0xFF`, e.g. `0xF2` DM -> `蝌`)
    /// and ASCII-swallowing trail bytes (`0x40..=0x7E`).
    #[inline]
    fn is_gb2312_common_pair(b1: u8, b2: u8) -> bool {
        (0xA1..=0xEE).contains(&b1) && (0xA1..=0xFE).contains(&b2)
    }

    /// Auto-mode GBK pair check: requires GB2312 common range to *trigger* initial GBK detection
    /// (preventing leaked Telnet `0xF2` DM bytes from ever decoding as `蝌蝌蝌`), and continues
    /// excluding `0xF0..=0xFF` (Telnet SE..IAC) in Auto mode. Explicit `TermCharset::Gbk` decodes full GBK.
    #[inline]
    fn is_safe_auto_gbk_pair(&self, b1: u8, b2: u8) -> bool {
        if self.auto_detected_gbk {
            (0x81..=0xEF).contains(&b1) && (0x40..=0xFE).contains(&b2) && b2 != 0x7F
        } else {
            Self::is_gb2312_common_pair(b1, b2)
        }
    }

    #[inline]
    fn is_safe_auto_gbk_lead(&self, b: u8) -> bool {
        if self.auto_detected_gbk {
            (0x81..=0xEF).contains(&b)
        } else {
            (0xA1..=0xEE).contains(&b)
        }
    }

    fn trailing_incomplete_utf8_len(data: &[u8]) -> usize {
        let len = data.len();
        if len == 0 {
            return 0;
        }
        let max_back = len.min(3);
        for back in 1..=max_back {
            let idx = len - back;
            let b = data[idx];
            let expected = match b {
                0xC2..=0xDF => 2,
                0xE0..=0xEF => 3,
                0xF0..=0xF4 => 4,
                _ => continue,
            };
            if back < expected {
                let valid_cont = data[idx + 1..].iter().all(|&c| (c & 0xC0) == 0x80);
                if valid_cont {
                    return back;
                }
            }
        }
        0
    }

    fn try_whole_utf8(&mut self, merged: &[u8]) -> Option<String> {
        let tail = Self::trailing_incomplete_utf8_len(merged);
        let usable = merged.len() - tail;
        if usable > 0 {
            let s = std::str::from_utf8(&merged[..usable]).ok()?;
            if tail > 0 {
                self.carry.extend_from_slice(&merged[usable..]);
            }
            Some(s.to_string())
        } else if tail > 0 {
            self.carry.extend_from_slice(merged);
            Some(String::new())
        } else {
            None
        }
    }

    fn try_whole_gbk(&mut self, merged: &[u8]) -> Option<String> {
        let mut i = 0;
        let mut usable = merged.len();
        let mut has_pair = false;
        while i < merged.len() {
            let b = merged[i];
            if b < 0x80 {
                i += 1;
            } else if i + 1 < merged.len() && self.is_safe_auto_gbk_pair(b, merged[i + 1]) {
                has_pair = true;
                i += 2;
            } else if i == merged.len() - 1 && self.is_safe_auto_gbk_lead(b) {
                usable = i;
                break;
            } else {
                return None;
            }
        }
        if !has_pair {
            return None;
        }
        let decoded = encoding_rs::GBK
            .decode_without_bom_handling_and_without_replacement(&merged[..usable])?;
        if decoded.contains('\u{FFFD}') {
            return None;
        }
        if usable < merged.len() {
            self.carry.push(merged[usable]);
        }
        self.auto_detected_gbk = true;
        Some(decoded.into_owned())
    }

    fn decode_auto(&mut self, bytes: &[u8]) -> String {
        let merged_vec: Vec<u8>;
        let merged: &[u8] = if self.carry.is_empty() {
            bytes
        } else {
            let mut v = std::mem::take(&mut self.carry);
            v.extend_from_slice(bytes);
            merged_vec = v;
            &merged_vec
        };
        if merged.is_empty() {
            return String::new();
        }

        // 1. Fast path: pure ASCII
        if merged.iter().all(|&b| b < 0x80) {
            return merged.iter().map(|&b| b as char).collect();
        }

        // 2. Whole-chunk strict decode: prefer GBK once detected, otherwise UTF-8 first then GBK.
        if self.auto_detected_gbk {
            if let Some(s) = self.try_whole_gbk(merged) {
                return s;
            }
            if let Some(s) = self.try_whole_utf8(merged) {
                return s;
            }
        } else {
            if let Some(s) = self.try_whole_utf8(merged) {
                return s;
            }
            if let Some(s) = self.try_whole_gbk(merged) {
                return s;
            }
        }

        // 3. Mixed fallback for legacy network gear (H3C / Huawei / Ruijie) with stray high bytes:
        //    - Valid 3/4-byte UTF-8 -> UTF-8 (unless already in GBK mode)
        //    - Valid GBK double-byte pairs (0x81..=0xF7) -> GBK
        //    - Valid 2-byte UTF-8 -> UTF-8
        //    - Orphan Telnet/control high bytes (0x80..0x9F, 0xF8..0xFF, stray invalid bytes) ->
        //      silently dropped so they NEVER produce U+FFFD diamonds or mojibake.
        let mut out = String::with_capacity(merged.len());
        let mut i = 0;
        while i < merged.len() {
            let b = merged[i];
            if b < 0x80 {
                out.push(b as char);
                i += 1;
                continue;
            }

            // Prefer 3/4-byte UTF-8 when not already in GBK mode.
            if !self.auto_detected_gbk {
                let utf_len = if (0xE0..=0xEF).contains(&b)
                    && i + 2 < merged.len()
                    && (merged[i + 1] & 0xC0) == 0x80
                    && (merged[i + 2] & 0xC0) == 0x80
                {
                    3
                } else if (0xF0..=0xF4).contains(&b)
                    && i + 3 < merged.len()
                    && (merged[i + 1] & 0xC0) == 0x80
                    && (merged[i + 2] & 0xC0) == 0x80
                    && (merged[i + 3] & 0xC0) == 0x80
                {
                    4
                } else {
                    0
                };
                if utf_len > 0 {
                    if let Ok(s) = std::str::from_utf8(&merged[i..i + utf_len]) {
                        out.push_str(s);
                        i += utf_len;
                        continue;
                    }
                }
            }

            // Trailing lone lead byte at end of chunk: hold for next chunk (excluding 0xF0..=0xFF Telnet cmds).
            if i == merged.len() - 1 && self.is_safe_auto_gbk_lead(b) {
                self.carry.push(b);
                break;
            }

            // Valid GBK double-byte pair (strictly excluding 0xF0..=0xFF Telnet command range).
            if i + 1 < merged.len() && self.is_safe_auto_gbk_pair(b, merged[i + 1]) {
                if let Some(ch) = encoding_rs::GBK
                    .decode_without_bom_handling_and_without_replacement(&merged[i..i + 2])
                {
                    if !ch.is_empty() && !ch.contains('\u{FFFD}') {
                        self.auto_detected_gbk = true;
                        out.push_str(&ch);
                        i += 2;
                        continue;
                    }
                }
            }

            // Fallback to 2-byte UTF-8 only if not valid GBK.
            if (0xC2..=0xDF).contains(&b)
                && i + 1 < merged.len()
                && (merged[i + 1] & 0xC0) == 0x80
            {
                if let Ok(s) = std::str::from_utf8(&merged[i..i + 2]) {
                    out.push_str(s);
                    i += 2;
                    continue;
                }
            }

            // Drop orphan invalid/reflected high byte cleanly (no U+FFFD).
            i += 1;
        }
        out
    }

    pub fn decode(&mut self, bytes: &[u8]) -> String {
        if bytes.is_empty() {
            return String::new();
        }
        match self.charset {
            TermCharset::Auto => self.decode_auto(bytes),
            TermCharset::Latin1 => bytes.iter().map(|&b| b as char).collect(),
            TermCharset::Utf8 => {
                let merged_vec: Vec<u8>;
                let merged: &[u8] = if self.carry.is_empty() {
                    bytes
                } else {
                    let mut v = std::mem::take(&mut self.carry);
                    v.extend_from_slice(bytes);
                    merged_vec = v;
                    &merged_vec
                };
                let tail = Self::trailing_incomplete_utf8_len(merged);
                let usable = merged.len() - tail;
                if tail > 0 {
                    self.carry.extend_from_slice(&merged[usable..]);
                }
                if usable == 0 {
                    return String::new();
                }
                String::from_utf8_lossy(&merged[..usable]).into_owned()
            }
            TermCharset::Gbk => {
                let merged_vec: Vec<u8>;
                let merged: &[u8] = if self.carry.is_empty() {
                    bytes
                } else {
                    let mut v = std::mem::take(&mut self.carry);
                    v.extend_from_slice(bytes);
                    merged_vec = v;
                    &merged_vec
                };
                let mut i = 0;
                let mut usable = merged.len();
                while i < merged.len() {
                    let b = merged[i];
                    if b < 0x80 {
                        i += 1;
                    } else if i + 1 < merged.len() {
                        i += 2;
                    } else {
                        self.carry.push(b);
                        usable = i;
                        break;
                    }
                }
                if usable == 0 {
                    return String::new();
                }
                let (decoded, _) = encoding_rs::GBK.decode_without_bom_handling(&merged[..usable]);
                decoded.into_owned()
            }
        }
    }

    pub fn encode(&self, text: &str) -> Vec<u8> {
        if text.is_empty() {
            return Vec::new();
        }
        match self.charset {
            TermCharset::Auto => {
                if self.auto_detected_gbk {
                    encoding_rs::GBK.encode(text).0.into_owned()
                } else {
                    text.as_bytes().to_vec()
                }
            }
            TermCharset::Utf8 => text.as_bytes().to_vec(),
            TermCharset::Gbk => encoding_rs::GBK.encode(text).0.into_owned(),
            TermCharset::Latin1 => text.chars().map(|c| (c as u32 & 0xFF) as u8).collect(),
        }
    }
}

// =============================================================================
// ANSI Strip & Session Log Recorder / Export
// =============================================================================

/// Removes ANSI CSI, OSC, and 2-byte ESC control sequences for clean plain-text logs.
pub fn strip_ansi_codes(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = String::with_capacity(input.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == 0x1B && i + 1 < bytes.len() {
            let next = bytes[i + 1];
            if next == b'[' {
                // CSI: ESC [ ... final byte 0x40..=0x7E
                i += 2;
                while i < bytes.len() {
                    let b = bytes[i];
                    i += 1;
                    if (0x40..=0x7E).contains(&b) {
                        break;
                    }
                }
                continue;
            } else if next == b']' {
                // OSC: ESC ] ... BEL (0x07) or ST (ESC \)
                i += 2;
                while i < bytes.len() {
                    if bytes[i] == 0x07 {
                        i += 1;
                        break;
                    }
                    if bytes[i] == 0x1B && i + 1 < bytes.len() && bytes[i + 1] == b'\\' {
                        i += 2;
                        break;
                    }
                    i += 1;
                }
                continue;
            } else if (0x40..=0x5F).contains(&next) {
                i += 2;
                continue;
            }
        }
        // Copy next full UTF-8 character
        if let Some(ch) = input[i..].chars().next() {
            out.push(ch);
            i += ch.len_utf8();
        } else {
            i += 1;
        }
    }
    out
}

pub fn expand_log_template(template: &str, host: &str) -> String {
    let now = Zoned::now();
    let safe_host: String = host
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_') {
                c
            } else {
                '_'
            }
        })
        .collect();
    let safe_host = if safe_host.trim_matches('_').is_empty() {
        "session".to_string()
    } else {
        safe_host
    };
    template
        .replace("%Y", &format!("{:04}", now.year()))
        .replace("%M", &format!("{:02}", now.month()))
        .replace("%D", &format!("{:02}", now.day()))
        .replace("%h", &format!("{:02}", now.hour()))
        .replace("%m", &format!("{:02}", now.minute()))
        .replace("%s", &format!("{:02}", now.second()))
        .replace("%H", &safe_host)
}

fn default_logs_dir() -> PathBuf {
    #[cfg(target_os = "windows")]
    let base = std::env::var_os("USERPROFILE")
        .map(PathBuf::from)
        .map(|p| p.join("Downloads"))
        .unwrap_or_else(std::env::temp_dir);
    #[cfg(not(target_os = "windows"))]
    let base = std::env::var_os("HOME")
        .map(PathBuf::from)
        .map(|p| p.join("Downloads"))
        .unwrap_or_else(std::env::temp_dir);
    base.join("NetPulse-Logs")
}

fn default_sftp_downloads_dir() -> PathBuf {
    #[cfg(target_os = "windows")]
    let base = std::env::var_os("USERPROFILE")
        .map(PathBuf::from)
        .map(|p| p.join("Downloads"))
        .unwrap_or_else(std::env::temp_dir);
    #[cfg(not(target_os = "windows"))]
    let base = std::env::var_os("HOME")
        .map(PathBuf::from)
        .map(|p| p.join("Downloads"))
        .unwrap_or_else(std::env::temp_dir);
    base.join("NetPulse-SFTP")
}

fn sanitize_filename(raw: &str, fallback: &str) -> String {
    let base = raw
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or(fallback)
        .trim();
    let cleaned: String = base
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_' | ' ') {
                c
            } else {
                '_'
            }
        })
        .collect();
    let trimmed = cleaned.trim().trim_start_matches('.');
    if trimmed.is_empty() {
        fallback.to_string()
    } else {
        trimmed.to_string()
    }
}

struct TermLogRecorder {
    path: String,
    writer: BufWriter<File>,
    strip_ansi: bool,
    timestamp_lines: bool,
    at_line_start: bool,
}

impl TermLogRecorder {
    fn open(path: PathBuf, strip_ansi: bool, timestamp_lines: bool) -> Result<Self, String> {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(|e| format!("创建日志目录失败：{e}"))?;
        }
        let file = OpenOptions::new()
            .create(true)
            .append(true)
            .open(&path)
            .map_err(|e| format!("打开日志文件失败：{e}"))?;
        Ok(Self {
            path: path.to_string_lossy().into_owned(),
            writer: BufWriter::new(file),
            strip_ansi,
            timestamp_lines,
            at_line_start: true,
        })
    }

    fn write_chunk(&mut self, chunk: &str) {
        if chunk.is_empty() {
            return;
        }
        let cleaned = if self.strip_ansi {
            strip_ansi_codes(chunk).replace('\r', "")
        } else {
            chunk.to_string()
        };
        if !self.timestamp_lines {
            let _ = self.writer.write_all(cleaned.as_bytes());
            let _ = self.writer.flush();
            return;
        }
        let now = Zoned::now();
        let stamp = format!(
            "[{:04}-{:02}-{:02} {:02}:{:02}:{:02}] ",
            now.year(),
            now.month(),
            now.day(),
            now.hour(),
            now.minute(),
            now.second()
        );
        let parts: Vec<&str> = cleaned.split('\n').collect();
        for (idx, part) in parts.iter().enumerate() {
            if self.at_line_start && (!part.is_empty() || idx + 1 < parts.len()) {
                let _ = self.writer.write_all(stamp.as_bytes());
                self.at_line_start = false;
            }
            let _ = self.writer.write_all(part.as_bytes());
            if idx + 1 < parts.len() {
                let _ = self.writer.write_all(b"\n");
                self.at_line_start = true;
            }
        }
        let _ = self.writer.flush();
    }
}

fn format_hex_dump(bytes: &[u8]) -> String {
    let hex_str: Vec<String> = bytes.iter().map(|b| format!("{b:02X}")).collect();
    format!("\x1b[90m[RX {}B]\x1b[0m {}\r\n", bytes.len(), hex_str.join(" "))
}

pub fn native_term_save_log_file(suggested_name: String, content: String) -> Result<String, String> {
    let dir = default_logs_dir();
    fs::create_dir_all(&dir).map_err(|e| format!("创建日志目录失败：{e}"))?;
    let safe_name = sanitize_filename(&suggested_name, "netpulse-session.log");
    let mut target = dir.join(&safe_name);
    if target.exists() {
        let stem = target
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("netpulse-session")
            .to_string();
        let ext = target
            .extension()
            .and_then(|s| s.to_str())
            .unwrap_or("log")
            .to_string();
        for idx in 1..=999 {
            let candidate = dir.join(format!("{stem}_{idx}.{ext}"));
            if !candidate.exists() {
                target = candidate;
                break;
            }
        }
    }
    fs::write(&target, content.as_bytes()).map_err(|e| format!("导出日志文件失败：{e}"))?;
    Ok(target.to_string_lossy().into_owned())
}

pub fn native_term_open_log_dir() -> Result<String, String> {
    let dir = default_logs_dir();
    fs::create_dir_all(&dir).map_err(|e| format!("创建日志目录失败：{e}"))?;
    let path_str = dir.to_string_lossy().into_owned();
    #[cfg(target_os = "windows")]
    {
        let _ = std::process::Command::new("explorer.exe").arg(&dir).spawn();
    }
    #[cfg(target_os = "macos")]
    {
        let _ = std::process::Command::new("open").arg(&dir).spawn();
    }
    #[cfg(target_os = "linux")]
    {
        let _ = std::process::Command::new("xdg-open").arg(&dir).spawn();
    }
    Ok(path_str)
}

// =============================================================================
// Session Registry & Commands
// =============================================================================

enum TermCmd {
    WriteText(String),
    Resize(u16, u16),
    SetCharset(TermCharset),
    SetHexMode(bool),
    SendBreak,
    KeepAlive,
    Close,
}

#[derive(Debug, Clone)]
enum TofuOutcome {
    Accepted { key_type: String, fingerprint: String },
    Unknown { key_type: String, fingerprint: String },
    Mismatch { key_type: String, fingerprint: String, expected: String },
}

pub(crate) struct SshClientHandler {
    known_fingerprint: Option<String>,
    trust_new_host: Option<bool>,
    tofu_slot: Arc<Mutex<Option<TofuOutcome>>>,
}

impl client::Handler for SshClientHandler {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        server_public_key: &PublicKeyOrCertificate,
    ) -> Result<bool, Self::Error> {
        let (key_type, fp) = match server_public_key {
            PublicKeyOrCertificate::PublicKey { key, .. } => (
                key.algorithm().as_str().to_string(),
                key.fingerprint(HashAlg::Sha256).to_string(),
            ),
            PublicKeyOrCertificate::Certificate(cert) => (
                cert.public_key().algorithm().as_str().to_string(),
                cert.public_key().fingerprint(HashAlg::Sha256).to_string(),
            ),
        };

        let (allow, outcome) = if self.trust_new_host == Some(true) {
            (
                true,
                TofuOutcome::Accepted {
                    key_type,
                    fingerprint: fp,
                },
            )
        } else if let Some(expected) = self.known_fingerprint.as_deref() {
            if expected == fp {
                (
                    true,
                    TofuOutcome::Accepted {
                        key_type,
                        fingerprint: fp,
                    },
                )
            } else {
                (
                    false,
                    TofuOutcome::Mismatch {
                        key_type,
                        fingerprint: fp,
                        expected: expected.to_string(),
                    },
                )
            }
        } else if self.trust_new_host == Some(false) {
            (
                false,
                TofuOutcome::Unknown {
                    key_type,
                    fingerprint: fp,
                },
            )
        } else {
            (
                true,
                TofuOutcome::Accepted {
                    key_type,
                    fingerprint: fp,
                },
            )
        };

        if let Ok(mut guard) = self.tofu_slot.lock() {
            *guard = Some(outcome);
        }
        Ok(allow)
    }
}

type TermEventCallback = Arc<dyn Fn(TermStreamEvent) + Send + Sync>;

struct TermSessionHub {
    ring: Mutex<VecDeque<String>>,
    ring_bytes: AtomicUsize,
    subscribers: Mutex<HashMap<u64, TermEventCallback>>,
}

impl TermSessionHub {
    fn new(initial_cb: TermEventCallback) -> (Arc<Self>, u64) {
        let sub_id = SUB_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
        let mut map = HashMap::new();
        map.insert(sub_id, initial_cb);
        (
            Arc::new(Self {
                ring: Mutex::new(VecDeque::new()),
                ring_bytes: AtomicUsize::new(0),
                subscribers: Mutex::new(map),
            }),
            sub_id,
        )
    }

    fn emit_data(&self, session_id: &str, text: String) {
        if text.is_empty() {
            return;
        }
        if let Ok(mut ring) = self.ring.lock() {
            let added = text.len();
            ring.push_back(text.clone());
            let mut total = self.ring_bytes.fetch_add(added, Ordering::Relaxed) + added;
            while total > TERM_RING_MAX_BYTES && ring.len() > 1 {
                if let Some(old) = ring.pop_front() {
                    total = total.saturating_sub(old.len());
                    self.ring_bytes.store(total, Ordering::Relaxed);
                } else {
                    break;
                }
            }
        }
        let listeners: Vec<TermEventCallback> = self
            .subscribers
            .lock()
            .map(|m| m.values().cloned().collect())
            .unwrap_or_default();
        for cb in listeners {
            cb(TermStreamEvent::Data {
                session_id: session_id.to_string(),
                text: text.clone(),
            });
        }
    }

    fn emit_closed(&self, session_id: &str, reason: String) {
        let listeners: Vec<TermEventCallback> = self
            .subscribers
            .lock()
            .map(|mut m| m.drain().map(|(_, v)| v).collect())
            .unwrap_or_default();
        for cb in listeners {
            cb(TermStreamEvent::Closed {
                session_id: session_id.to_string(),
                reason: reason.clone(),
            });
        }
    }

    fn subscribe(&self, cb: TermEventCallback) -> (u64, String) {
        let sub_id = SUB_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
        let backlog = self
            .ring
            .lock()
            .map(|r| {
                let mut joined = String::with_capacity(self.ring_bytes.load(Ordering::Relaxed));
                for chunk in r.iter() {
                    joined.push_str(chunk);
                }
                joined
            })
            .unwrap_or_default();
        if let Ok(mut subs) = self.subscribers.lock() {
            subs.insert(sub_id, cb);
        }
        (sub_id, backlog)
    }

    fn unsubscribe(&self, sub_id: u64) -> usize {
        if let Ok(mut subs) = self.subscribers.lock() {
            subs.remove(&sub_id);
            subs.len()
        } else {
            0
        }
    }

    fn subscriber_count(&self) -> usize {
        self.subscribers.lock().map(|m| m.len()).unwrap_or(0)
    }
}

struct TermSessionEntry {
    cmd_tx: mpsc::UnboundedSender<TermCmd>,
    ssh_handle: Option<Arc<AsyncMutex<Handle<SshClientHandler>>>>,
    /// Keeps bastion SSH handle alive for the lifetime of a ProxyJump session.
    _jump_handle: Option<Arc<AsyncMutex<Handle<SshClientHandler>>>>,
    recorder: Arc<Mutex<Option<TermLogRecorder>>>,
    hub: Arc<TermSessionHub>,
    summary: TermSessionSummary,
}

static SESSIONS: OnceLock<Mutex<HashMap<String, TermSessionEntry>>> = OnceLock::new();

fn sessions_map() -> &'static Mutex<HashMap<String, TermSessionEntry>> {
    SESSIONS.get_or_init(|| Mutex::new(HashMap::new()))
}

fn next_session_id() -> String {
    let n = TERM_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
    format!("term-{n}")
}

fn remove_session(id: &str) {
    if let Ok(mut m) = sessions_map().lock() {
        m.remove(id);
    }
    stop_tunnels_for_session(id);
}

fn record_session_text(recorder: &Arc<Mutex<Option<TermLogRecorder>>>, text: &str) {
    if let Ok(mut guard) = recorder.lock() {
        if let Some(rec) = guard.as_mut() {
            rec.write_chunk(text);
        }
    }
}

// =============================================================================
// Serial Port Enumeration (Desktop Pure Rust, Zero libudev)
// =============================================================================

fn resolve_user_ssh_dir() -> Option<PathBuf> {
    #[cfg(target_os = "windows")]
    if let Ok(profile) = std::env::var("USERPROFILE") {
        if !profile.trim().is_empty() {
            return Some(PathBuf::from(profile.trim()).join(".ssh"));
        }
    }
    if let Ok(home) = std::env::var("HOME") {
        if !home.trim().is_empty() {
            return Some(PathBuf::from(home.trim()).join(".ssh"));
        }
    }
    None
}

fn strip_ssh_config_comment(line: &str) -> &str {
    let mut in_quotes = false;
    for (idx, ch) in line.char_indices() {
        match ch {
            '"' => in_quotes = !in_quotes,
            '#' if !in_quotes => return &line[..idx],
            _ => {}
        }
    }
    line
}

fn parse_ssh_directive(line: &str) -> Option<(String, String)> {
    let clean = strip_ssh_config_comment(line).trim();
    if clean.is_empty() {
        return None;
    }
    let split_pos = clean.find(|c: char| c.is_whitespace() || c == '=')?;
    let key = clean[..split_pos].trim().to_ascii_lowercase();
    let rest = clean[split_pos..]
        .trim_start_matches(|c: char| c.is_whitespace() || c == '=')
        .trim();
    if key.is_empty() || rest.is_empty() {
        return None;
    }
    let val = rest
        .strip_prefix('"')
        .and_then(|s| s.strip_suffix('"'))
        .unwrap_or(rest)
        .to_string();
    Some((key, val))
}

#[derive(Default, Clone)]
struct SshBlockOpts {
    host_name: Option<String>,
    port: Option<u16>,
    user: Option<String>,
    identity_file: Option<String>,
    proxy_jump: Option<String>,
}

/// Parses an OpenSSH `~/.ssh/config` string into concrete host entries, applying global `Host *`
/// defaults and skipping wildcard/negated pattern-only blocks.
pub fn parse_ssh_config_str(raw: &str, source_file: &str) -> Vec<SshConfigHost> {
    let mut blocks: Vec<(Vec<String>, SshBlockOpts)> = Vec::new();
    let mut cur_patterns: Vec<String> = Vec::new();
    let mut cur_opts = SshBlockOpts::default();
    let mut global_defaults = SshBlockOpts::default();

    let flush = |patterns: &mut Vec<String>,
                 opts: &mut SshBlockOpts,
                 blocks: &mut Vec<(Vec<String>, SshBlockOpts)>,
                 defaults: &mut SshBlockOpts| {
        if patterns.is_empty() {
            return;
        }
        if patterns.iter().any(|p| p == "*") {
            if defaults.user.is_none() {
                defaults.user = opts.user.clone();
            }
            if defaults.port.is_none() {
                defaults.port = opts.port;
            }
            if defaults.identity_file.is_none() {
                defaults.identity_file = opts.identity_file.clone();
            }
            if defaults.proxy_jump.is_none() {
                defaults.proxy_jump = opts.proxy_jump.clone();
            }
        }
        blocks.push((std::mem::take(patterns), std::mem::take(opts)));
    };

    for line in raw.lines() {
        let Some((key, val)) = parse_ssh_directive(line) else {
            continue;
        };
        match key.as_str() {
            "host" => {
                flush(&mut cur_patterns, &mut cur_opts, &mut blocks, &mut global_defaults);
                cur_patterns = val
                    .split_whitespace()
                    .map(|s| s.trim_matches('"').to_string())
                    .filter(|s| !s.is_empty())
                    .collect();
            }
            "match" => {
                flush(&mut cur_patterns, &mut cur_opts, &mut blocks, &mut global_defaults);
            }
            "hostname" if cur_opts.host_name.is_none() => {
                cur_opts.host_name = Some(val);
            }
            "port" if cur_opts.port.is_none() => {
                if let Ok(p) = val.parse::<u16>() {
                    if p > 0 {
                        cur_opts.port = Some(p);
                    }
                }
            }
            "user" if cur_opts.user.is_none() => {
                cur_opts.user = Some(val);
            }
            "identityfile" if cur_opts.identity_file.is_none() => {
                cur_opts.identity_file = Some(val);
            }
            "proxyjump" if cur_opts.proxy_jump.is_none() && !val.eq_ignore_ascii_case("none") => {
                cur_opts.proxy_jump = Some(val);
            }
            _ => {}
        }
    }
    flush(&mut cur_patterns, &mut cur_opts, &mut blocks, &mut global_defaults);

    let mut out: Vec<SshConfigHost> = Vec::new();
    let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
    for (patterns, opts) in blocks {
        for alias in patterns {
            if alias.contains('*') || alias.contains('?') || alias.starts_with('!') {
                continue;
            }
            let key_lower = alias.to_ascii_lowercase();
            if !seen.insert(key_lower) {
                continue;
            }
            let host_name = opts
                .host_name
                .clone()
                .unwrap_or_else(|| alias.clone())
                .replace("%h", &alias);
            out.push(SshConfigHost {
                alias,
                host_name,
                port: opts.port.or(global_defaults.port).unwrap_or(22),
                user: opts.user.clone().or_else(|| global_defaults.user.clone()),
                identity_file: opts
                    .identity_file
                    .clone()
                    .or_else(|| global_defaults.identity_file.clone()),
                proxy_jump: opts
                    .proxy_jump
                    .clone()
                    .or_else(|| global_defaults.proxy_jump.clone()),
                source_file: source_file.to_string(),
            });
        }
    }
    out
}

fn collect_ssh_config_files(
    file: &PathBuf,
    ssh_root: &PathBuf,
    depth: u8,
    visited: &mut std::collections::HashSet<PathBuf>,
    out: &mut Vec<SshConfigHost>,
) {
    if depth > 3 {
        return;
    }
    let Ok(canon) = fs::canonicalize(file) else {
        return;
    };
    if !canon.starts_with(ssh_root) || !visited.insert(canon.clone()) {
        return;
    }
    let Ok(raw) = fs::read_to_string(&canon) else {
        return;
    };
    let label = canon
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("config")
        .to_string();

    // Parse Include directives confined strictly inside ~/.ssh/
    for line in raw.lines() {
        let Some((key, val)) = parse_ssh_directive(line) else {
            continue;
        };
        if key != "include" {
            continue;
        }
        for pattern in val.split_whitespace() {
            let trimmed = pattern.trim_matches('"');
            let rel = if let Some(after_tilde) = trimmed.strip_prefix("~/.ssh/") {
                ssh_root.join(after_tilde)
            } else if !trimmed.starts_with('/') && !trimmed.starts_with('~') {
                ssh_root.join(trimmed)
            } else {
                PathBuf::from(trimmed)
            };
            if let Some(dir_pat) = trimmed.strip_suffix("/*") {
                let dir = if let Some(a) = dir_pat.strip_prefix("~/.ssh/") {
                    ssh_root.join(a)
                } else {
                    ssh_root.join(dir_pat)
                };
                if let Ok(rd) = fs::read_dir(&dir) {
                    let mut paths: Vec<PathBuf> = rd.flatten().map(|e| e.path()).collect();
                    paths.sort();
                    for p in paths {
                        if p.is_file() {
                            collect_ssh_config_files(&p, ssh_root, depth + 1, visited, out);
                        }
                    }
                }
            } else if rel.is_file() {
                collect_ssh_config_files(&rel, ssh_root, depth + 1, visited, out);
            }
        }
    }

    for entry in parse_ssh_config_str(&raw, &label) {
        if !out
            .iter()
            .any(|e| e.alias.eq_ignore_ascii_case(&entry.alias))
        {
            out.push(entry);
        }
    }
}

/// Reads concrete host metadata from `~/.ssh/config` (and confined `Include` files inside `~/.ssh/`).
/// Never reads private key file contents.
pub fn native_term_list_ssh_config() -> Result<Vec<SshConfigHost>, String> {
    let Some(ssh_dir) = resolve_user_ssh_dir() else {
        return Ok(Vec::new());
    };
    let Ok(ssh_root) = fs::canonicalize(&ssh_dir) else {
        return Ok(Vec::new());
    };
    let config_file = ssh_root.join("config");
    if !config_file.is_file() {
        return Ok(Vec::new());
    }
    let mut visited = std::collections::HashSet::new();
    let mut out = Vec::new();
    collect_ssh_config_files(&config_file, &ssh_root, 0, &mut visited, &mut out);
    Ok(out)
}

/// Reads an explicit SSH identity key file strictly confined within `~/.ssh/` (max 256 KB)
/// when requested interactively by the user.
pub fn native_term_read_identity_file(raw_path: String) -> Result<String, String> {
    let trimmed = raw_path.trim();
    if trimmed.is_empty() {
        return Err("私钥路径为空".to_string());
    }
    let ssh_dir = resolve_user_ssh_dir().ok_or_else(|| "无法定位用户 ~/.ssh 目录".to_string())?;
    let ssh_root =
        fs::canonicalize(&ssh_dir).map_err(|_| "本机未找到 ~/.ssh 目录".to_string())?;

    let candidate = if let Some(rest) = trimmed
        .strip_prefix("~/")
        .or_else(|| trimmed.strip_prefix("~\\"))
    {
        ssh_dir
            .parent()
            .map(|h| h.join(rest))
            .unwrap_or_else(|| PathBuf::from(trimmed))
    } else {
        PathBuf::from(trimmed)
    };

    let canon = fs::canonicalize(&candidate)
        .map_err(|e| format!("无法访问私钥文件 {}：{e}", candidate.display()))?;
    if !canon.starts_with(&ssh_root) {
        return Err("出于安全策略，仅允许直接读取 ~/.ssh/ 目录下的私钥文件".to_string());
    }
    let meta = fs::metadata(&canon).map_err(|e| format!("读取私钥元信息失败：{e}"))?;
    if !meta.is_file() || meta.len() > 256 * 1024 {
        return Err("私钥文件无效或超过 256 KB 上限".to_string());
    }
    fs::read_to_string(&canon).map_err(|e| format!("读取私钥内容失败：{e}"))
}

pub fn native_term_list_serial_ports() -> Result<Vec<SerialPortRow>, String> {
    #[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
    {
        let ports = serialport::available_ports()
            .map_err(|e| format!("枚举系统串口失败：{e}"))?;
        let mut out = Vec::with_capacity(ports.len());
        for p in ports {
            let (port_type, description) = match p.port_type {
                serialport::SerialPortType::UsbPort(u) => {
                    let prod = u.product.unwrap_or_default();
                    let mfg = u.manufacturer.unwrap_or_default();
                    let desc = format!("{mfg} {prod} (VID:{:04X} PID:{:04X})", u.vid, u.pid)
                        .trim()
                        .to_string();
                    ("USB-Serial".to_string(), desc)
                }
                serialport::SerialPortType::BluetoothPort => {
                    ("Bluetooth".to_string(), "蓝牙虚拟串口".to_string())
                }
                serialport::SerialPortType::PciPort => ("PCI".to_string(), "PCI 串口".to_string()),
                serialport::SerialPortType::Unknown => ("Native".to_string(), "系统串口".to_string()),
            };
            out.push(SerialPortRow {
                name: p.port_name,
                port_type,
                description,
            });
        }
        out.sort_by(|a, b| a.name.cmp(&b.name));
        Ok(out)
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    {
        Ok(Vec::new())
    }
}

// =============================================================================
// Telnet RFC 854 + RFC 1143 (Q-Method) IAC / NAWS / TTYPE Processor
// =============================================================================

const IAC: u8 = 255;
const DONT: u8 = 254;
const DO: u8 = 253;
const WONT: u8 = 252;
const WILL: u8 = 251;
const SB: u8 = 250;
const BRK: u8 = 243;
const NOP: u8 = 241;
const SE: u8 = 240;

const OPT_BINARY: u8 = 0;
const OPT_ECHO: u8 = 1;
const OPT_SGA: u8 = 3;
const OPT_TTYPE: u8 = 24;
const OPT_NAWS: u8 = 31;

const TTYPE_IS: u8 = 0;
const TTYPE_SEND: u8 = 1;
const TTYPE_CYCLE: [&[u8]; 3] = [b"xterm-256color", b"xterm", b"vt100"];

pub fn build_telnet_naws(cols: u16, rows: u16) -> Vec<u8> {
    let c = cols.clamp(20, 500);
    let r = rows.clamp(5, 200);
    let mut out = vec![IAC, SB, OPT_NAWS];
    for b in c.to_be_bytes().into_iter().chain(r.to_be_bytes()) {
        out.push(b);
        if b == IAC {
            out.push(IAC);
        }
    }
    out.extend_from_slice(&[IAC, SE]);
    out
}

/// Prepares client outbound bytes for RFC 854 Telnet:
/// ONLY escapes literal `0xFF` (`IAC`) as `0xFF 0xFF`.
/// Intentionally does NOT expand bare `\r` into `\r\n`, because character-mode network switches
/// (H3C Comware / Huawei VRP / Cisco IOS) interpret `\r\n` as TWO Enter keystrokes (causing
/// empty-password submission after username).
pub fn encode_telnet_outbound(input: &[u8]) -> Vec<u8> {
    if !input.contains(&IAC) {
        return input.to_vec();
    }
    let mut out = Vec::with_capacity(input.len() + 4);
    for &b in input {
        out.push(b);
        if b == IAC {
            out.push(IAC);
        }
    }
    out
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TelnetState {
    Normal,
    Iac,
    Option(u8),
    Subneg,
    SubnegIac,
}

/// Stateful RFC 854 + RFC 1143 (Q-Method) Telnet processor:
/// - Tracks per-option local/remote negotiation state (never ping-pongs on `WONT`/`DONT` or duplicates `DO`/`WILL`).
/// - Gates `SB NAWS` resize frames behind `naws_enabled` (never blasts unsolicited NAWS to H3C/Cisco switches).
/// - Strips RFC 854 NVT `CR NUL` (`\r\x00`) and stray `0x00` padding bytes.
/// - Cycles RFC 1091 `TTYPE` through `xterm-256color -> xterm -> vt100`.
/// - Safely recovers from embedded IAC commands inside malformed subnegotiations.
#[derive(Debug)]
pub struct TelnetParser {
    state: TelnetState,
    subneg_buf: Vec<u8>,
    local_opt: HashMap<u8, bool>,
    remote_opt: HashMap<u8, bool>,
    naws_enabled: bool,
    ttype_index: usize,
    pending_cr: bool,
}

impl TelnetParser {
    pub fn new() -> Self {
        Self {
            state: TelnetState::Normal,
            subneg_buf: Vec::new(),
            local_opt: HashMap::new(),
            remote_opt: HashMap::new(),
            naws_enabled: false,
            ttype_index: 0,
            pending_cr: false,
        }
    }

    pub fn naws_enabled(&self) -> bool {
        self.naws_enabled
    }

    fn emit_byte(&mut self, b: u8, display: &mut Vec<u8>) {
        if self.pending_cr {
            self.pending_cr = false;
            // RFC 854 NVT: CR followed by NUL represents bare CR; strip the NUL.
            if b == 0x00 {
                return;
            }
        }
        if b == 0x00 {
            return;
        }
        if b == b'\r' {
            self.pending_cr = true;
        }
        display.push(b);
    }

    fn handle_negotiation(&mut self, cmd: u8, opt: u8, cols: u16, rows: u16, reply: &mut Vec<u8>) {
        match cmd {
            DO => {
                let supported_local = matches!(opt, OPT_BINARY | OPT_TTYPE | OPT_SGA | OPT_NAWS);
                if supported_local {
                    if self.local_opt.get(&opt).copied() != Some(true) {
                        self.local_opt.insert(opt, true);
                        reply.extend_from_slice(&[IAC, WILL, opt]);
                        if opt == OPT_NAWS {
                            self.naws_enabled = true;
                            reply.extend_from_slice(&build_telnet_naws(cols, rows));
                        }
                    }
                } else if self.local_opt.get(&opt).copied() != Some(false) {
                    self.local_opt.insert(opt, false);
                    reply.extend_from_slice(&[IAC, WONT, opt]);
                }
            }
            DONT => {
                // RFC 1143: ONLY reply WONT when transitioning YES -> NO.
                if self.local_opt.get(&opt).copied() == Some(true) {
                    self.local_opt.insert(opt, false);
                    if opt == OPT_NAWS {
                        self.naws_enabled = false;
                    }
                    reply.extend_from_slice(&[IAC, WONT, opt]);
                } else {
                    self.local_opt.insert(opt, false);
                    if opt == OPT_NAWS {
                        self.naws_enabled = false;
                    }
                }
            }
            WILL => {
                let supported_remote = matches!(opt, OPT_BINARY | OPT_ECHO | OPT_SGA);
                if supported_remote {
                    if self.remote_opt.get(&opt).copied() != Some(true) {
                        self.remote_opt.insert(opt, true);
                        reply.extend_from_slice(&[IAC, DO, opt]);
                    }
                } else if self.remote_opt.get(&opt).copied() != Some(false) {
                    self.remote_opt.insert(opt, false);
                    reply.extend_from_slice(&[IAC, DONT, opt]);
                }
            }
            WONT => {
                // RFC 1143: ONLY reply DONT when transitioning YES -> NO.
                if self.remote_opt.get(&opt).copied() == Some(true) {
                    self.remote_opt.insert(opt, false);
                    reply.extend_from_slice(&[IAC, DONT, opt]);
                } else {
                    self.remote_opt.insert(opt, false);
                }
            }
            _ => {}
        }
    }

    fn handle_subnegotiation(&mut self, reply: &mut Vec<u8>) {
        if self.subneg_buf.len() >= 2
            && self.subneg_buf[0] == OPT_TTYPE
            && self.subneg_buf[1] == TTYPE_SEND
        {
            let name = TTYPE_CYCLE[self.ttype_index.min(TTYPE_CYCLE.len() - 1)];
            if self.ttype_index + 1 < TTYPE_CYCLE.len() {
                self.ttype_index += 1;
            }
            reply.extend_from_slice(&[IAC, SB, OPT_TTYPE, TTYPE_IS]);
            reply.extend_from_slice(name);
            reply.extend_from_slice(&[IAC, SE]);
        }
    }

    pub fn feed(&mut self, input: &[u8], cols: u16, rows: u16) -> (Vec<u8>, Vec<u8>) {
        let mut display = Vec::with_capacity(input.len());
        let mut reply = Vec::new();
        for &b in input {
            match self.state {
                TelnetState::Normal => {
                    if b == IAC {
                        self.state = TelnetState::Iac;
                    } else {
                        self.emit_byte(b, &mut display);
                    }
                }
                TelnetState::Iac => match b {
                    IAC => {
                        self.emit_byte(IAC, &mut display);
                        self.state = TelnetState::Normal;
                    }
                    DO | DONT | WILL | WONT => {
                        self.state = TelnetState::Option(b);
                    }
                    SB => {
                        self.subneg_buf.clear();
                        self.state = TelnetState::Subneg;
                    }
                    _ => {
                        self.state = TelnetState::Normal;
                    }
                },
                TelnetState::Option(cmd) => {
                    self.handle_negotiation(cmd, b, cols, rows, &mut reply);
                    self.state = TelnetState::Normal;
                }
                TelnetState::Subneg => {
                    if b == IAC {
                        self.state = TelnetState::SubnegIac;
                    } else if self.subneg_buf.len() < 512 {
                        self.subneg_buf.push(b);
                    }
                }
                TelnetState::SubnegIac => match b {
                    SE => {
                        self.handle_subnegotiation(&mut reply);
                        self.subneg_buf.clear();
                        self.state = TelnetState::Normal;
                    }
                    IAC => {
                        if self.subneg_buf.len() < 512 {
                            self.subneg_buf.push(IAC);
                        }
                        self.state = TelnetState::Subneg;
                    }
                    DO | DONT | WILL | WONT => {
                        // Embedded negotiation inside broken subnegotiation: recover cleanly without leaking bytes.
                        self.subneg_buf.clear();
                        self.state = TelnetState::Option(b);
                    }
                    _ => {
                        // Ignore embedded 2-byte IAC command inside SB and wait for IAC SE.
                        self.state = TelnetState::Subneg;
                    }
                },
            }
        }
        (display, reply)
    }
}

impl Default for TelnetParser {
    fn default() -> Self {
        Self::new()
    }
}

/// Stateless helper kept for convenience & unit tests.
pub fn process_telnet_bytes(input: &[u8], cols: u16, rows: u16) -> (Vec<u8>, Vec<u8>) {
    let mut parser = TelnetParser::new();
    parser.feed(input, cols, rows)
}

/// Standard RFC 4254 POSIX PTY terminal modes advertised during SSH `pty-req`,
/// ensuring consistent Backspace (`VERASE = 0x7F`), interrupt (`Ctrl+C`), word erase (`Ctrl+W`),
/// line kill (`Ctrl+U`), and UTF-8 handling across Linux, BSD, and embedded network switch SSH daemons.
pub fn default_ssh_pty_modes() -> &'static [(Pty, u32)] {
    &[
        (Pty::VINTR, 0x03),
        (Pty::VEOF, 0x04),
        (Pty::VERASE, 0x7f),
        (Pty::VKILL, 0x15),
        (Pty::VWERASE, 0x17),
        (Pty::VSUSP, 0x1a),
        (Pty::ICRNL, 1),
        (Pty::ONLCR, 1),
        (Pty::ECHO, 1),
        (Pty::ECHOE, 1),
        (Pty::ECHOK, 1),
        (Pty::ICANON, 1),
        (Pty::ISIG, 1),
        (Pty::IUTF8, 1),
    ]
}

pub async fn native_term_open<F>(
    req: TermOpenRequest,
    on_event: F,
) -> Result<TermSessionInfo, String>
where
    F: Fn(TermStreamEvent) + Send + Sync + 'static,
{
    let proto = req.protocol.trim().to_ascii_lowercase();
    let cols = req.cols.unwrap_or(100).clamp(20, 400);
    let rows = req.rows.unwrap_or(30).clamp(8, 200);
    let on_event: Arc<dyn Fn(TermStreamEvent) + Send + Sync> = Arc::new(on_event);

    match proto.as_str() {
        "ssh" => open_ssh_session(req, cols, rows, on_event).await,
        "telnet" => open_telnet_session(req, cols, rows, on_event).await,
        "serial" => open_serial_session(req, on_event),
        "local" => open_local_shell_session(req, cols, rows, on_event),
        other => Err(format!(
            "不支持的终端协议：{other}（支持 ssh / telnet / serial / local）"
        )),
    }
}

#[derive(Debug, Clone, Default)]
pub(crate) struct SshConnParams {
    pub host: String,
    pub port: u16,
    pub username: String,
    pub password: Option<String>,
    pub private_key_pem: Option<String>,
    pub key_passphrase: Option<String>,
    pub timeout: Duration,
    pub keepalive_sec: u64,
    pub known_fingerprint: Option<String>,
    pub trust_new_host: Option<bool>,
    pub jump_host: Option<String>,
    pub jump_port: Option<u16>,
    pub jump_username: Option<String>,
    pub jump_password: Option<String>,
    pub jump_private_key_pem: Option<String>,
    pub jump_key_passphrase: Option<String>,
}

pub(crate) struct ConnectedSsh {
    pub handle: Handle<SshClientHandler>,
    pub jump_handle: Option<Handle<SshClientHandler>>,
    pub host_key_type: Option<String>,
    pub host_fingerprint: Option<String>,
}

fn build_legacy_ssh_config(keepalive_sec: u64) -> Arc<client::Config> {
    let mut kex_list = Preferred::DEFAULT.kex.to_vec();
    for alg in [kex::DH_GEX_SHA1, kex::DH_G14_SHA1, kex::DH_G1_SHA1] {
        if !kex_list.contains(&alg) {
            kex_list.push(alg);
        }
    }
    let mut cipher_list = Preferred::DEFAULT.cipher.to_vec();
    for alg in [cipher::AES_256_CBC, cipher::AES_192_CBC, cipher::AES_128_CBC] {
        if !cipher_list.contains(&alg) {
            cipher_list.push(alg);
        }
    }
    let mut mac_list = Preferred::DEFAULT.mac.to_vec();
    for alg in [mac::HMAC_SHA1_ETM, mac::HMAC_SHA1] {
        if !mac_list.contains(&alg) {
            mac_list.push(alg);
        }
    }

    let mut cfg = client::Config::default();
    cfg.inactivity_timeout = Some(Duration::from_secs(3600));
    cfg.keepalive_interval = if keepalive_sec > 0 {
        Some(Duration::from_secs(keepalive_sec.clamp(5, 300)))
    } else {
        None
    };
    cfg.keepalive_max = 3;
    cfg.preferred = Preferred {
        kex: Cow::Owned(kex_list),
        cipher: Cow::Owned(cipher_list),
        mac: Cow::Owned(mac_list),
        ..Preferred::DEFAULT
    };
    Arc::new(cfg)
}

async fn authenticate_ssh_handle(
    handle: &mut Handle<SshClientHandler>,
    username: &str,
    password: Option<&str>,
    private_key_pem: Option<&str>,
    key_passphrase: Option<&str>,
    label: &str,
) -> Result<(), String> {
    let authed = if let Some(pem) = private_key_pem.map(str::trim).filter(|s| !s.is_empty()) {
        let pass = key_passphrase.filter(|s| !s.is_empty());
        let key = decode_secret_key(pem, pass)
            .map_err(|e| format!("解析{label} SSH 私钥失败（请检查 PEM/PPK 格式与私钥口令）：{e}"))?;
        let hash_alg = if key.algorithm().is_rsa() {
            handle
                .best_supported_rsa_hash()
                .await
                .ok()
                .flatten()
                .flatten()
        } else {
            None
        };
        let key_with_alg = PrivateKeyWithHashAlg::new(Arc::new(key), hash_alg);
        handle
            .authenticate_publickey(username.to_string(), key_with_alg)
            .await
            .map_err(|e| format!("{label} SSH 公钥认证失败：{e}"))?
            .success()
    } else if let Some(pw) = password {
        let pw_ok = handle
            .authenticate_password(username.to_string(), pw)
            .await
            .map(|r| r.success())
            .unwrap_or(false);
        if pw_ok {
            true
        } else {
            let mut kbi_ok = false;
            if let Ok(mut resp) = handle
                .authenticate_keyboard_interactive_start(username.to_string(), None)
                .await
            {
                for _ in 0..4 {
                    match resp {
                        KeyboardInteractiveAuthResponse::Success => {
                            kbi_ok = true;
                            break;
                        }
                        KeyboardInteractiveAuthResponse::InfoRequest { prompts, .. } => {
                            let answers: Vec<String> =
                                prompts.iter().map(|_| pw.to_string()).collect();
                            match handle.authenticate_keyboard_interactive_respond(answers).await {
                                Ok(next) => resp = next,
                                Err(_) => break,
                            }
                        }
                        KeyboardInteractiveAuthResponse::Failure { .. } => break,
                    }
                }
            }
            kbi_ok
        }
    } else {
        handle
            .authenticate_none(username.to_string())
            .await
            .map_err(|e| format!("{label} SSH 无密码认证失败：{e}"))?
            .success()
    };

    if !authed {
        return Err(format!(
            "{label} SSH 认证被远端主机拒绝（请检查用户名、密码或私钥）"
        ));
    }
    Ok(())
}

pub(crate) async fn connect_ssh_handle(params: &SshConnParams) -> Result<ConnectedSsh, String> {
    let host = validate_host(&params.host)?;
    let port = params.port;
    let username = params.username.trim();
    if username.is_empty() {
        return Err("SSH 用户名不能为空".to_string());
    }
    let config = build_legacy_ssh_config(params.keepalive_sec);

    let mut jump_handle_opt: Option<Handle<SshClientHandler>> = None;
    let tofu_slot = Arc::new(Mutex::new(None::<TofuOutcome>));
    let target_handler = SshClientHandler {
        known_fingerprint: params.known_fingerprint.clone(),
        trust_new_host: params.trust_new_host,
        tofu_slot: Arc::clone(&tofu_slot),
    };

    let connect_res = if let Some(raw_jump) = params
        .jump_host
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        let j_host = validate_host(raw_jump)?;
        let j_port = params.jump_port.unwrap_or(22);
        let j_user = params
            .jump_username
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or(username);
        let j_addr = if j_host.contains(':') && !j_host.starts_with('[') {
            format!("[{j_host}]:{j_port}")
        } else {
            format!("{j_host}:{j_port}")
        };
        let j_handler = SshClientHandler {
            known_fingerprint: None,
            trust_new_host: Some(true),
            tofu_slot: Arc::new(Mutex::new(None)),
        };
        let mut j_handle = tokio::time::timeout(
            params.timeout,
            client::connect(Arc::clone(&config), j_addr.as_str(), j_handler),
        )
        .await
        .map_err(|_| format!("连接跳板机 {j_host}:{j_port} 超时"))?
        .map_err(|e| format!("连接跳板机 {j_host}:{j_port} 失败：{e}"))?;

        authenticate_ssh_handle(
            &mut j_handle,
            j_user,
            params.jump_password.as_deref().or(params.password.as_deref()),
            params
                .jump_private_key_pem
                .as_deref()
                .or(params.private_key_pem.as_deref()),
            params
                .jump_key_passphrase
                .as_deref()
                .or(params.key_passphrase.as_deref()),
            "跳板机",
        )
        .await?;

        let tunnel_ch = tokio::time::timeout(
            params.timeout,
            j_handle.channel_open_direct_tcpip(&host, port as u32, "127.0.0.1", 0),
        )
        .await
        .map_err(|_| format!("通过跳板机转发至 {host}:{port} 超时"))?
        .map_err(|e| format!("通过跳板机建立 direct-tcpip 至 {host}:{port} 失败：{e}"))?;

        jump_handle_opt = Some(j_handle);
        tokio::time::timeout(
            params.timeout,
            client::connect_stream(config, tunnel_ch.into_stream(), target_handler),
        )
        .await
        .map_err(|_| format!("经跳板机连接目标 SSH {host}:{port} 超时"))?
    } else {
        let addr = if host.contains(':') && !host.starts_with('[') {
            format!("[{host}]:{port}")
        } else {
            format!("{host}:{port}")
        };
        tokio::time::timeout(
            params.timeout,
            client::connect(config, addr.as_str(), target_handler),
        )
        .await
        .map_err(|_| format!("连接 SSH {host}:{port} 超时"))?
    };

    let mut handle = match connect_res {
        Ok(h) => h,
        Err(e) => {
            if let Ok(guard) = tofu_slot.lock() {
                match guard.as_ref() {
                    Some(TofuOutcome::Unknown {
                        key_type,
                        fingerprint,
                    }) => {
                        return Err(format!("TOFU_UNKNOWN|{key_type}|{fingerprint}"));
                    }
                    Some(TofuOutcome::Mismatch {
                        key_type,
                        fingerprint,
                        expected,
                    }) => {
                        return Err(format!("TOFU_MISMATCH|{key_type}|{fingerprint}|{expected}"));
                    }
                    _ => {}
                }
            }
            return Err(format!("SSH 握手失败：{e}"));
        }
    };

    authenticate_ssh_handle(
        &mut handle,
        username,
        params.password.as_deref(),
        params.private_key_pem.as_deref(),
        params.key_passphrase.as_deref(),
        "目标主机",
    )
    .await?;

    let (host_key_type, host_fingerprint) = tofu_slot
        .lock()
        .ok()
        .and_then(|g| match g.as_ref() {
            Some(TofuOutcome::Accepted {
                key_type,
                fingerprint,
            }) => Some((Some(key_type.clone()), Some(fingerprint.clone()))),
            _ => None,
        })
        .unwrap_or((None, None));

    Ok(ConnectedSsh {
        handle,
        jump_handle: jump_handle_opt,
        host_key_type,
        host_fingerprint,
    })
}

async fn open_ssh_session(
    req: TermOpenRequest,
    cols: u16,
    rows: u16,
    on_event: Arc<dyn Fn(TermStreamEvent) + Send + Sync>,
) -> Result<TermSessionInfo, String> {
    let raw_host = req
        .host
        .as_deref()
        .ok_or_else(|| "SSH 主机地址不能为空".to_string())?;
    let host = validate_host(raw_host)?;
    let port = req.port.unwrap_or(22);
    let username = req
        .username
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "SSH 用户名不能为空".to_string())?
        .to_string();
    let timeout = Duration::from_millis(req.timeout_ms.unwrap_or(10_000).clamp(2000, 30_000));
    let keepalive_sec = req.anti_idle_sec.unwrap_or(20);
    let initial_charset = TermCharset::parse(req.charset.as_deref());

    let connected = connect_ssh_handle(&SshConnParams {
        host: host.clone(),
        port,
        username: username.clone(),
        password: req.password.clone(),
        private_key_pem: req.private_key_pem.clone(),
        key_passphrase: req.key_passphrase.clone(),
        timeout,
        keepalive_sec,
        known_fingerprint: req.known_fingerprint.clone(),
        trust_new_host: req.trust_new_host,
        jump_host: req.jump_host.clone(),
        jump_port: req.jump_port,
        jump_username: req.jump_username.clone(),
        jump_password: req.jump_password.clone(),
        jump_private_key_pem: req.jump_private_key_pem.clone(),
        jump_key_passphrase: req.jump_key_passphrase.clone(),
    })
    .await?;

    let handle = connected.handle;
    let jump_handle_arc = connected.jump_handle.map(|jh| Arc::new(AsyncMutex::new(jh)));
    let host_key_type = connected.host_key_type;
    let host_fingerprint = connected.host_fingerprint;

    let mut channel = handle
        .channel_open_session()
        .await
        .map_err(|e| format!("打开 SSH 会话通道失败：{e}"))?;
    channel
        .request_pty(
            false,
            "xterm-256color",
            cols as u32,
            rows as u32,
            0,
            0,
            default_ssh_pty_modes(),
        )
        .await
        .map_err(|e| format!("申请远端 PTY 失败：{e}"))?;
    channel
        .request_shell(false)
        .await
        .map_err(|e| format!("启动远端交互 Shell 失败：{e}"))?;

    let session_id = next_session_id();
    let (cmd_tx, mut cmd_rx) = mpsc::unbounded_channel::<TermCmd>();
    let handle_arc = Arc::new(AsyncMutex::new(handle));
    let recorder: Arc<Mutex<Option<TermLogRecorder>>> = Arc::new(Mutex::new(None));
    let (hub, subscriber_id) = TermSessionHub::new(on_event);
    let title = if let Some(jh) = req.jump_host.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        format!("{username}@{host}:{port} (经 {jh})")
    } else {
        format!("{username}@{host}:{port}")
    };
    let charset_name = req.charset.clone().unwrap_or_else(|| "auto".to_string());

    if let Ok(mut m) = sessions_map().lock() {
        m.insert(
            session_id.clone(),
            TermSessionEntry {
                cmd_tx,
                ssh_handle: Some(Arc::clone(&handle_arc)),
                _jump_handle: jump_handle_arc,
                recorder: Arc::clone(&recorder),
                hub: Arc::clone(&hub),
                summary: TermSessionSummary {
                    session_id: session_id.clone(),
                    protocol: "ssh".to_string(),
                    title: title.clone(),
                    host_label: host.clone(),
                    sftp_supported: true,
                    host_fingerprint: host_fingerprint.clone(),
                    host_key_type: host_key_type.clone(),
                    cols,
                    rows,
                    charset: charset_name,
                    subscriber_count: 1,
                },
            },
        );
    }

    let sid = session_id.clone();
    let hub_task = Arc::clone(&hub);
    tokio::spawn(async move {
        let mut codec = TerminalStreamCodec::new(initial_charset);
        let mut hex_mode = false;
        let mut reason = "远端已关闭 SSH 会话".to_string();
        loop {
            tokio::select! {
                cmd = cmd_rx.recv() => {
                    match cmd {
                        Some(TermCmd::WriteText(text)) => {
                            let bytes = codec.encode(&text);
                            if !bytes.is_empty() && channel.data(&bytes[..]).await.is_err() {
                                reason = "写入 SSH 通道失败".to_string();
                                break;
                            }
                        }
                        Some(TermCmd::Resize(c, r)) => {
                            let _ = channel.window_change(c as u32, r as u32, 0, 0).await;
                        }
                        Some(TermCmd::SetCharset(cs)) => {
                            codec.set_charset(cs);
                        }
                        Some(TermCmd::SetHexMode(en)) => {
                            hex_mode = en;
                        }
                        Some(TermCmd::SendBreak) => {
                            let _ = channel.data(&[0x03][..]).await;
                        }
                        Some(TermCmd::KeepAlive) => {}
                        Some(TermCmd::Close) | None => {
                            let _ = channel.eof().await;
                            let _ = channel.close().await;
                            reason = "本地已断开 SSH 会话".to_string();
                            break;
                        }
                    }
                }
                msg = channel.wait() => {
                    match msg {
                        Some(ChannelMsg::Data { data }) | Some(ChannelMsg::ExtendedData { data, .. }) => {
                            let text = if hex_mode {
                                format_hex_dump(&data)
                            } else {
                                codec.decode(&data)
                            };
                            if !text.is_empty() {
                                record_session_text(&recorder, &text);
                                hub_task.emit_data(&sid, text);
                            }
                        }
                        Some(ChannelMsg::ExitStatus { exit_status }) => {
                            reason = format!("远端 Shell 退出 (code={exit_status})");
                        }
                        Some(ChannelMsg::Eof) | Some(ChannelMsg::Close) | None => {
                            break;
                        }
                        _ => {}
                    }
                }
            }
        }
        remove_session(&sid);
        hub_task.emit_closed(&sid, reason);
    });

    Ok(TermSessionInfo {
        session_id,
        protocol: "ssh".to_string(),
        title,
        sftp_supported: true,
        host_fingerprint,
        host_key_type,
        subscriber_id,
    })
}

async fn open_telnet_session(
    req: TermOpenRequest,
    cols: u16,
    rows: u16,
    on_event: Arc<dyn Fn(TermStreamEvent) + Send + Sync>,
) -> Result<TermSessionInfo, String> {
    let raw_host = req
        .host
        .as_deref()
        .ok_or_else(|| "Telnet 目标主机不能为空".to_string())?;
    let host = validate_host(raw_host)?;
    let port = req.port.unwrap_or(23);
    let timeout = Duration::from_millis(req.timeout_ms.unwrap_or(6000).clamp(1000, 20_000));
    let initial_charset = TermCharset::parse(req.charset.as_deref());
    let keepalive_sec = req.anti_idle_sec.unwrap_or(30);
    let addr = if host.contains(':') && !host.starts_with('[') {
        format!("[{host}]:{port}")
    } else {
        format!("{host}:{port}")
    };

    let stream = tokio::time::timeout(timeout, TcpStream::connect(&addr))
        .await
        .map_err(|_| format!("连接 Telnet {host}:{port} 超时"))?
        .map_err(|e| format!("连接 Telnet {host}:{port} 失败：{e}"))?;
    let _ = stream.set_nodelay(true);
    // CRITICAL (RFC 854 Telnet Synch / H3C Comware): keep TCP Urgent `IAC DM` (0xFF 0xF2)
    // inline in the normal byte stream instead of letting Winsock strip 0xFF into OOB and
    // leave bare 0xF2 (which decoded as `蝌蝌蝌` under GBK).
    let _ = socket2::SockRef::from(&stream).set_out_of_band_inline(true);

    let session_id = next_session_id();
    let (cmd_tx, mut cmd_rx) = mpsc::unbounded_channel::<TermCmd>();
    let recorder: Arc<Mutex<Option<TermLogRecorder>>> = Arc::new(Mutex::new(None));
    let (hub, subscriber_id) = TermSessionHub::new(on_event);
    let title = format!("telnet://{host}:{port}");
    let charset_name = req.charset.clone().unwrap_or_else(|| "auto".to_string());

    if let Ok(mut m) = sessions_map().lock() {
        m.insert(
            session_id.clone(),
            TermSessionEntry {
                cmd_tx,
                ssh_handle: None,
                _jump_handle: None,
                recorder: Arc::clone(&recorder),
                hub: Arc::clone(&hub),
                summary: TermSessionSummary {
                    session_id: session_id.clone(),
                    protocol: "telnet".to_string(),
                    title: title.clone(),
                    host_label: host.clone(),
                    sftp_supported: false,
                    host_fingerprint: None,
                    host_key_type: None,
                    cols,
                    rows,
                    charset: charset_name,
                    subscriber_count: 1,
                },
            },
        );
    }

    let sid = session_id.clone();
    let hub_task = Arc::clone(&hub);
    tokio::spawn(async move {
        let (mut rd, mut wr) = stream.into_split();
        let mut cur_cols = cols;
        let mut cur_rows = rows;
        let mut buf = [0u8; 4096];
        let mut parser = TelnetParser::new();
        let mut codec = TerminalStreamCodec::new(initial_charset);
        let mut hex_mode = false;
        let mut reason = "远端已断开 Telnet 连接".to_string();
        let mut keepalive_interval = if keepalive_sec > 0 {
            let mut iv = tokio::time::interval(Duration::from_secs(keepalive_sec.clamp(10, 300)));
            iv.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
            Some(iv)
        } else {
            None
        };
        if let Some(iv) = keepalive_interval.as_mut() {
            iv.tick().await; // consume immediate initial tick
        }

        loop {
            tokio::select! {
                cmd = cmd_rx.recv() => {
                    match cmd {
                        Some(TermCmd::WriteText(text)) => {
                            let encoded = codec.encode(&text);
                            let wire = encode_telnet_outbound(&encoded);
                            if !wire.is_empty() {
                                if wr.write_all(&wire).await.is_err() {
                                    reason = "写入 Telnet 失败".to_string();
                                    break;
                                }
                                let _ = wr.flush().await;
                            }
                        }
                        Some(TermCmd::Resize(c, r)) => {
                            cur_cols = c;
                            cur_rows = r;
                            // CRITICAL: Only send NAWS subnegotiation after remote peer negotiated DO NAWS.
                            if parser.naws_enabled() {
                                let _ = wr.write_all(&build_telnet_naws(c, r)).await;
                                let _ = wr.flush().await;
                            }
                        }
                        Some(TermCmd::SetCharset(cs)) => {
                            codec.set_charset(cs);
                        }
                        Some(TermCmd::SetHexMode(en)) => {
                            hex_mode = en;
                        }
                        Some(TermCmd::SendBreak) => {
                            let _ = wr.write_all(&[IAC, BRK]).await;
                            let _ = wr.flush().await;
                        }
                        Some(TermCmd::KeepAlive) => {
                            let _ = wr.write_all(&[IAC, NOP]).await;
                            let _ = wr.flush().await;
                        }
                        Some(TermCmd::Close) | None => {
                            let _ = wr.shutdown().await;
                            reason = "本地已断开 Telnet 连接".to_string();
                            break;
                        }
                    }
                }
                _ = async {
                    if let Some(iv) = keepalive_interval.as_mut() {
                        iv.tick().await;
                    } else {
                        std::future::pending::<()>().await;
                    }
                } => {
                    let _ = wr.write_all(&[IAC, NOP]).await;
                    let _ = wr.flush().await;
                }
                res = rd.read(&mut buf) => {
                    match res {
                        Ok(0) | Err(_) => break,
                        Ok(n) => {
                            let (display, reply) = parser.feed(&buf[..n], cur_cols, cur_rows);
                            if !reply.is_empty() {
                                let _ = wr.write_all(&reply).await;
                                let _ = wr.flush().await;
                            }
                            if !display.is_empty() {
                                let text = if hex_mode {
                                    format_hex_dump(&display)
                                } else {
                                    codec.decode(&display)
                                };
                                if !text.is_empty() {
                                    record_session_text(&recorder, &text);
                                    hub_task.emit_data(&sid, text);
                                }
                            }
                        }
                    }
                }
            }
        }
        remove_session(&sid);
        hub_task.emit_closed(&sid, reason);
    });

    Ok(TermSessionInfo {
        session_id,
        protocol: "telnet".to_string(),
        title,
        sftp_supported: false,
        host_fingerprint: None,
        host_key_type: None,
        subscriber_id,
    })
}

fn open_serial_session(
    req: TermOpenRequest,
    on_event: Arc<dyn Fn(TermStreamEvent) + Send + Sync>,
) -> Result<TermSessionInfo, String> {
    #[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
    {
        use std::io::{Read, Write};
        let dev = req
            .serial_port
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .ok_or_else(|| "请选择或输入串口设备名（如 COM3 或 /dev/cu.usbserial-*）".to_string())?
            .to_string();
        let baud = req.baud_rate.unwrap_or(9600).clamp(1200, 921_600);
        let initial_charset = TermCharset::parse(req.charset.as_deref());

        let data_bits = match req.data_bits.unwrap_or(8) {
            5 => serialport::DataBits::Five,
            6 => serialport::DataBits::Six,
            7 => serialport::DataBits::Seven,
            _ => serialport::DataBits::Eight,
        };
        let parity = match req.parity.as_deref().unwrap_or("none").to_ascii_lowercase().as_str() {
            "odd" => serialport::Parity::Odd,
            "even" => serialport::Parity::Even,
            _ => serialport::Parity::None,
        };
        let stop_bits = match req.stop_bits.unwrap_or(1) {
            2 => serialport::StopBits::Two,
            _ => serialport::StopBits::One,
        };
        let flow_control = match req
            .flow_control
            .as_deref()
            .unwrap_or("none")
            .to_ascii_lowercase()
            .as_str()
        {
            "software" | "xonxoff" => serialport::FlowControl::Software,
            "hardware" | "rtscts" => serialport::FlowControl::Hardware,
            _ => serialport::FlowControl::None,
        };

        let mut port = serialport::new(&dev, baud)
            .data_bits(data_bits)
            .parity(parity)
            .stop_bits(stop_bits)
            .flow_control(flow_control)
            .timeout(Duration::from_millis(80))
            .open()
            .map_err(|e| format!("打开串口 {dev} ({baud} bps) 失败：{e}"))?;

        let session_id = next_session_id();
        let (cmd_tx, mut cmd_rx) = mpsc::unbounded_channel::<TermCmd>();
        let recorder: Arc<Mutex<Option<TermLogRecorder>>> = Arc::new(Mutex::new(None));
        let (hub, subscriber_id) = TermSessionHub::new(on_event);
        let parity_ch = match req.parity.as_deref().unwrap_or("none") {
            "odd" => 'O',
            "even" => 'E',
            _ => 'N',
        };
        let title = format!(
            "{dev} @ {baud}-{}-{parity_ch}-{}",
            req.data_bits.unwrap_or(8),
            req.stop_bits.unwrap_or(1)
        );
        let charset_name = req.charset.clone().unwrap_or_else(|| "auto".to_string());
        if let Ok(mut m) = sessions_map().lock() {
            m.insert(
                session_id.clone(),
                TermSessionEntry {
                    cmd_tx,
                    ssh_handle: None,
                    _jump_handle: None,
                    recorder: Arc::clone(&recorder),
                    hub: Arc::clone(&hub),
                    summary: TermSessionSummary {
                        session_id: session_id.clone(),
                        protocol: "serial".to_string(),
                        title: title.clone(),
                        host_label: dev.clone(),
                        sftp_supported: false,
                        host_fingerprint: None,
                        host_key_type: None,
                        cols: 110,
                        rows: 30,
                        charset: charset_name,
                        subscriber_count: 1,
                    },
                },
            );
        }

        let sid = session_id.clone();
        let hub_task = Arc::clone(&hub);
        std::thread::spawn(move || {
            let mut buf = [0u8; 2048];
            let mut codec = TerminalStreamCodec::new(initial_charset);
            let mut hex_mode = false;
            let reason;
            loop {
                while let Ok(cmd) = cmd_rx.try_recv() {
                    match cmd {
                        TermCmd::WriteText(text) => {
                            let bytes = codec.encode(&text);
                            if !bytes.is_empty() {
                                if port.write_all(&bytes).is_err() {
                                    remove_session(&sid);
                                    hub_task.emit_closed(&sid, "写入串口失败".to_string());
                                    return;
                                }
                                let _ = port.flush();
                            }
                        }
                        TermCmd::SetCharset(cs) => codec.set_charset(cs),
                        TermCmd::SetHexMode(en) => hex_mode = en,
                        TermCmd::SendBreak => {
                            let _ = port.set_break();
                            std::thread::sleep(Duration::from_millis(250));
                            let _ = port.clear_break();
                        }
                        TermCmd::Resize(_, _) | TermCmd::KeepAlive => {}
                        TermCmd::Close => {
                            remove_session(&sid);
                            hub_task.emit_closed(&sid, "本地已关闭串口".to_string());
                            return;
                        }
                    }
                }
                match port.read(&mut buf) {
                    Ok(n) if n > 0 => {
                        let text = if hex_mode {
                            format_hex_dump(&buf[..n])
                        } else {
                            codec.decode(&buf[..n])
                        };
                        if !text.is_empty() {
                            record_session_text(&recorder, &text);
                            hub_task.emit_data(&sid, text);
                        }
                    }
                    Ok(_) => {}
                    Err(e) if e.kind() == std::io::ErrorKind::TimedOut => {}
                    Err(e) => {
                        reason = format!("串口读取中断：{e}");
                        break;
                    }
                }
            }
            remove_session(&sid);
            hub_task.emit_closed(&sid, reason);
        });

        Ok(TermSessionInfo {
            session_id,
            protocol: "serial".to_string(),
            title,
            sftp_supported: false,
            host_fingerprint: None,
            host_key_type: None,
            subscriber_id,
        })
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    {
        let _ = (req, on_event);
        Err("移动端系统沙盒不支持直接访问 RS-232 / USB 串口设备，请在 Windows / macOS / Linux 桌面端使用。".to_string())
    }
}

fn open_local_shell_session(
    req: TermOpenRequest,
    cols: u16,
    rows: u16,
    on_event: Arc<dyn Fn(TermStreamEvent) + Send + Sync>,
) -> Result<TermSessionInfo, String> {
    #[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
    {
        use portable_pty::{native_pty_system, CommandBuilder, PtySize};
        use std::io::{Read, Write};

        let initial_charset = TermCharset::parse(req.charset.as_deref());
        let pty_system = native_pty_system();
        let pair = pty_system
            .openpty(PtySize {
                rows,
                cols,
                pixel_width: 0,
                pixel_height: 0,
            })
            .map_err(|e| format!("分配本机 PTY 终端失败：{e}"))?;

        let default_shell = {
            #[cfg(target_os = "windows")]
            {
                "powershell.exe".to_string()
            }
            #[cfg(not(target_os = "windows"))]
            {
                std::env::var("SHELL").unwrap_or_else(|_| "/bin/sh".to_string())
            }
        };
        let shell_cmd = req
            .shell
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or(&default_shell)
            .to_string();

        let mut cmd = CommandBuilder::new(&shell_cmd);
        cmd.env("TERM", "xterm-256color");
        let mut child = pair
            .slave
            .spawn_command(cmd)
            .map_err(|e| format!("启动本地 Shell ({shell_cmd}) 失败：{e}"))?;
        drop(pair.slave);

        let mut reader = pair
            .master
            .try_clone_reader()
            .map_err(|e| format!("获取 PTY 读取流失败：{e}"))?;
        let mut writer = pair
            .master
            .take_writer()
            .map_err(|e| format!("获取 PTY 写入流失败：{e}"))?;
        let master = pair.master;

        let session_id = next_session_id();
        let (cmd_tx, mut cmd_rx) = mpsc::unbounded_channel::<TermCmd>();
        let recorder: Arc<Mutex<Option<TermLogRecorder>>> = Arc::new(Mutex::new(None));
        let (hub, subscriber_id) = TermSessionHub::new(on_event);
        let title = format!("Local ({shell_cmd})");
        let charset_name = req.charset.clone().unwrap_or_else(|| "auto".to_string());
        let shared_codec = Arc::new(Mutex::new(TerminalStreamCodec::new(initial_charset)));
        let shared_hex = Arc::new(std::sync::atomic::AtomicBool::new(false));
        if let Ok(mut m) = sessions_map().lock() {
            m.insert(
                session_id.clone(),
                TermSessionEntry {
                    cmd_tx,
                    ssh_handle: None,
                    _jump_handle: None,
                    recorder: Arc::clone(&recorder),
                    hub: Arc::clone(&hub),
                    summary: TermSessionSummary {
                        session_id: session_id.clone(),
                        protocol: "local".to_string(),
                        title: title.clone(),
                        host_label: "local".to_string(),
                        sftp_supported: false,
                        host_fingerprint: None,
                        host_key_type: None,
                        cols,
                        rows,
                        charset: charset_name,
                        subscriber_count: 1,
                    },
                },
            );
        }

        let sid_wr = session_id.clone();
        let codec_wr = Arc::clone(&shared_codec);
        let hex_wr = Arc::clone(&shared_hex);
        std::thread::spawn(move || {
            while let Some(c) = cmd_rx.blocking_recv() {
                match c {
                    TermCmd::WriteText(text) => {
                        let bytes = codec_wr
                            .lock()
                            .map(|c| c.encode(&text))
                            .unwrap_or_else(|_| text.into_bytes());
                        if !bytes.is_empty() {
                            if writer.write_all(&bytes).is_err() {
                                break;
                            }
                            let _ = writer.flush();
                        }
                    }
                    TermCmd::Resize(cols, rows) => {
                        let _ = master.resize(PtySize {
                            rows,
                            cols,
                            pixel_width: 0,
                            pixel_height: 0,
                        });
                    }
                    TermCmd::SetCharset(cs) => {
                        if let Ok(mut g) = codec_wr.lock() {
                            g.set_charset(cs);
                        }
                    }
                    TermCmd::SetHexMode(en) => {
                        hex_wr.store(en, Ordering::Relaxed);
                    }
                    TermCmd::SendBreak => {
                        let _ = writer.write_all(&[0x03]);
                        let _ = writer.flush();
                    }
                    TermCmd::KeepAlive => {}
                    TermCmd::Close => {
                        let _ = child.kill();
                        break;
                    }
                }
            }
            let _ = child.kill();
            remove_session(&sid_wr);
        });

        let sid_rd = session_id.clone();
        let hub_rd = Arc::clone(&hub);
        std::thread::spawn(move || {
            let mut buf = [0u8; 4096];
            loop {
                match reader.read(&mut buf) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => {
                        let text = if shared_hex.load(Ordering::Relaxed) {
                            format_hex_dump(&buf[..n])
                        } else if let Ok(mut g) = shared_codec.lock() {
                            g.decode(&buf[..n])
                        } else {
                            String::from_utf8_lossy(&buf[..n]).into_owned()
                        };
                        if !text.is_empty() {
                            record_session_text(&recorder, &text);
                            hub_rd.emit_data(&sid_rd, text);
                        }
                    }
                }
            }
            remove_session(&sid_rd);
            hub_rd.emit_closed(&sid_rd, "本地 Shell 进程已退出".to_string());
        });

        Ok(TermSessionInfo {
            session_id,
            protocol: "local".to_string(),
            title,
            sftp_supported: false,
            host_fingerprint: None,
            host_key_type: None,
            subscriber_id,
        })
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    {
        let _ = (req, cols, rows, on_event);
        Err("移动端系统沙盒不支持本地交互 Shell，请使用 SSH 或 Telnet 连接远端设备。".to_string())
    }
}

pub fn native_term_write(session_id: String, data: String) -> Result<(), String> {
    let m = sessions_map()
        .lock()
        .map_err(|_| "终端会话锁异常".to_string())?;
    let entry = m
        .get(&session_id)
        .ok_or_else(|| "终端会话不存在或已关闭".to_string())?;
    entry
        .cmd_tx
        .send(TermCmd::WriteText(data))
        .map_err(|_| "终端写入通道已关闭".to_string())
}

pub fn native_term_resize(session_id: String, cols: u16, rows: u16) -> Result<(), String> {
    let m = sessions_map()
        .lock()
        .map_err(|_| "终端会话锁异常".to_string())?;
    if let Some(entry) = m.get(&session_id) {
        let _ = entry
            .cmd_tx
            .send(TermCmd::Resize(cols.clamp(20, 400), rows.clamp(8, 200)));
    }
    Ok(())
}

pub fn native_term_set_charset(session_id: String, charset: String) -> Result<(), String> {
    let m = sessions_map()
        .lock()
        .map_err(|_| "终端会话锁异常".to_string())?;
    if let Some(entry) = m.get(&session_id) {
        let _ = entry
            .cmd_tx
            .send(TermCmd::SetCharset(TermCharset::parse(Some(&charset))));
    }
    Ok(())
}

pub fn native_term_set_hex_mode(session_id: String, enabled: bool) -> Result<(), String> {
    let m = sessions_map()
        .lock()
        .map_err(|_| "终端会话锁异常".to_string())?;
    if let Some(entry) = m.get(&session_id) {
        let _ = entry.cmd_tx.send(TermCmd::SetHexMode(enabled));
    }
    Ok(())
}

pub fn native_term_send_break(session_id: String) -> Result<(), String> {
    let m = sessions_map()
        .lock()
        .map_err(|_| "终端会话锁异常".to_string())?;
    let entry = m
        .get(&session_id)
        .ok_or_else(|| "终端会话不存在或已关闭".to_string())?;
    entry
        .cmd_tx
        .send(TermCmd::SendBreak)
        .map_err(|_| "发送 BREAK 失败".to_string())
}

pub fn native_term_keepalive(session_id: String) -> Result<(), String> {
    let m = sessions_map()
        .lock()
        .map_err(|_| "终端会话锁异常".to_string())?;
    if let Some(entry) = m.get(&session_id) {
        let _ = entry.cmd_tx.send(TermCmd::KeepAlive);
    }
    Ok(())
}

pub fn native_term_log_start(
    session_id: String,
    template: String,
    host: String,
    strip_ansi: bool,
    timestamp_lines: bool,
) -> Result<String, String> {
    let recorder_arc = {
        let m = sessions_map()
            .lock()
            .map_err(|_| "终端会话锁异常".to_string())?;
        m.get(&session_id)
            .map(|e| Arc::clone(&e.recorder))
            .ok_or_else(|| "终端会话不存在或已关闭".to_string())?
    };
    let expanded = expand_log_template(&template, &host);
    let filename = sanitize_filename(&expanded, "netpulse-session.log");
    let path = default_logs_dir().join(filename);
    let rec = TermLogRecorder::open(path, strip_ansi, timestamp_lines)?;
    let saved_path = rec.path.clone();
    if let Ok(mut guard) = recorder_arc.lock() {
        *guard = Some(rec);
    }
    Ok(saved_path)
}

pub fn native_term_log_stop(session_id: String) -> Result<Option<String>, String> {
    let recorder_arc = {
        let m = sessions_map()
            .lock()
            .map_err(|_| "终端会话锁异常".to_string())?;
        match m.get(&session_id) {
            Some(e) => Arc::clone(&e.recorder),
            None => return Ok(None),
        }
    };
    let prev = recorder_arc.lock().ok().and_then(|mut g| g.take());
    Ok(prev.map(|mut r| {
        let _ = r.writer.flush();
        r.path
    }))
}

pub fn native_term_list_sessions() -> Result<Vec<TermSessionSummary>, String> {
    let m = sessions_map()
        .lock()
        .map_err(|_| "终端会话锁异常".to_string())?;
    let mut list: Vec<TermSessionSummary> = m
        .values()
        .map(|entry| {
            let mut s = entry.summary.clone();
            s.subscriber_count = entry.hub.subscriber_count();
            s
        })
        .collect();
    list.sort_by(|a, b| a.session_id.cmp(&b.session_id));
    Ok(list)
}

pub fn native_term_attach<F>(session_id: String, on_event: F) -> Result<TermAttachResult, String>
where
    F: Fn(TermStreamEvent) + Send + Sync + 'static,
{
    let (hub, mut summary) = {
        let m = sessions_map()
            .lock()
            .map_err(|_| "终端会话锁异常".to_string())?;
        let entry = m
            .get(&session_id)
            .ok_or_else(|| "终端会话不存在或已关闭".to_string())?;
        (Arc::clone(&entry.hub), entry.summary.clone())
    };
    let (subscriber_id, backlog) = hub.subscribe(Arc::new(on_event));
    summary.subscriber_count = hub.subscriber_count();
    Ok(TermAttachResult {
        session: summary,
        backlog,
        subscriber_id,
    })
}

pub fn native_term_detach(session_id: String, subscriber_id: u64) -> Result<usize, String> {
    let hub = {
        let m = sessions_map()
            .lock()
            .map_err(|_| "终端会话锁异常".to_string())?;
        match m.get(&session_id) {
            Some(entry) => Arc::clone(&entry.hub),
            None => return Ok(0),
        }
    };
    Ok(hub.unsubscribe(subscriber_id))
}

pub fn native_term_close(session_id: String) -> Result<(), String> {
    let entry = sessions_map()
        .lock()
        .map_err(|_| "终端会话锁异常".to_string())?
        .remove(&session_id);
    stop_tunnels_for_session(&session_id);
    if let Some(e) = entry {
        if let Ok(mut g) = e.recorder.lock() {
            if let Some(mut rec) = g.take() {
                let _ = rec.writer.flush();
            }
        }
        let _ = e.cmd_tx.send(TermCmd::Close);
    }
    Ok(())
}

// =============================================================================
// SFTP over Existing Live SSH Session
// =============================================================================

pub fn encode_base64_bytes(bytes: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = if chunk.len() > 1 { chunk[1] as u32 } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] as u32 } else { 0 };
        let triple = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((triple >> 18) & 0x3F) as usize] as char);
        out.push(TABLE[((triple >> 12) & 0x3F) as usize] as char);
        if chunk.len() > 1 {
            out.push(TABLE[((triple >> 6) & 0x3F) as usize] as char);
        } else {
            out.push('=');
        }
        if chunk.len() > 2 {
            out.push(TABLE[(triple & 0x3F) as usize] as char);
        } else {
            out.push('=');
        }
    }
    out
}

pub fn decode_base64_bytes(input: &str) -> Result<Vec<u8>, String> {
    let mut out = Vec::with_capacity(input.len() * 3 / 4);
    let mut buf: u32 = 0;
    let mut bits: u8 = 0;
    for b in input.bytes() {
        if b.is_ascii_whitespace() || b == b'=' {
            continue;
        }
        let val = match b {
            b'A'..=b'Z' => b - b'A',
            b'a'..=b'z' => b - b'a' + 26,
            b'0'..=b'9' => b - b'0' + 52,
            b'+' | b'-' => 62,
            b'/' | b'_' => 63,
            _ => return Err(format!("Base64 包含非法字符：0x{b:02X}")),
        };
        buf = (buf << 6) | (val as u32);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push(((buf >> bits) & 0xFF) as u8);
        }
    }
    Ok(out)
}

async fn open_sftp_on_session(session_id: &str) -> Result<SftpSession, String> {
    let handle_arc = {
        let m = sessions_map()
            .lock()
            .map_err(|_| "终端会话锁异常".to_string())?;
        m.get(session_id)
            .and_then(|e| e.ssh_handle.clone())
            .ok_or_else(|| "当前会话不是活跃的 SSH 连接，无法打开 SFTP".to_string())?
    };

    let channel = {
        let h = handle_arc.lock().await;
        h.channel_open_session()
            .await
            .map_err(|e| format!("打开 SFTP 通道失败：{e}"))?
    };
    channel
        .request_subsystem(true, "sftp")
        .await
        .map_err(|e| format!("请求远端 SFTP 子系统失败：{e}"))?;

    SftpSession::new(channel.into_stream())
        .await
        .map_err(|e| format!("初始化 SFTP 会话失败：{e}"))
}

pub async fn native_term_sftp_list(
    session_id: String,
    path: Option<String>,
) -> Result<Vec<SftpFileEntry>, String> {
    let dir_path = path
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or(".")
        .to_string();
    let sftp = open_sftp_on_session(&session_id).await?;
    let rd = sftp
        .read_dir(dir_path.clone())
        .await
        .map_err(|e| format!("读取远端目录 {dir_path} 失败：{e}"))?;

    let mut entries = Vec::new();
    for item in rd {
        let name = item.file_name();
        if name == "." || name == ".." {
            continue;
        }
        let meta = item.metadata();
        let full = if dir_path == "/" {
            format!("/{name}")
        } else if dir_path == "." {
            name.clone()
        } else {
            format!("{}/{name}", dir_path.trim_end_matches('/'))
        };
        let modified_ms = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_millis() as u64);
        entries.push(SftpFileEntry {
            name,
            path: full,
            is_dir: meta.is_dir(),
            size: meta.len(),
            modified_ms,
            permissions: format!("{}", meta.permissions()),
        });
    }
    entries.sort_by(|a, b| b.is_dir.cmp(&a.is_dir).then_with(|| a.name.cmp(&b.name)));
    Ok(entries)
}

pub async fn native_term_sftp_read_text(
    session_id: String,
    path: String,
) -> Result<String, String> {
    let sftp = open_sftp_on_session(&session_id).await?;
    let data = sftp
        .read(path.trim().to_string())
        .await
        .map_err(|e| format!("读取远端文件失败：{e}"))?;
    if data.len() > 2 * 1024 * 1024 {
        return Err("文件超过 2 MB 在线预览上限，请使用下载到本地功能".to_string());
    }
    Ok(String::from_utf8_lossy(&data).into_owned())
}

pub async fn native_term_sftp_write_text(
    session_id: String,
    path: String,
    content: String,
    backup_bak: Option<bool>,
) -> Result<usize, String> {
    let remote = path.trim().to_string();
    let bytes = content.into_bytes();
    let len = bytes.len();
    let sftp = open_sftp_on_session(&session_id).await?;
    if backup_bak == Some(true) {
        if let Ok(existing) = sftp.read(remote.clone()).await {
            let bak_path = format!("{remote}.bak");
            let _ = sftp.write(bak_path, &existing).await;
        }
    }
    sftp.write(remote, &bytes)
        .await
        .map_err(|e| format!("写入远端文件失败：{e}"))?;
    Ok(len)
}

pub async fn native_term_sftp_mkdir(session_id: String, path: String) -> Result<(), String> {
    let sftp = open_sftp_on_session(&session_id).await?;
    sftp.create_dir(path.trim().to_string())
        .await
        .map_err(|e| format!("创建远端目录失败：{e}"))
}

pub async fn native_term_sftp_remove(
    session_id: String,
    path: String,
    is_dir: bool,
) -> Result<(), String> {
    let sftp = open_sftp_on_session(&session_id).await?;
    if is_dir {
        sftp.remove_dir(path.trim().to_string())
            .await
            .map_err(|e| format!("删除远端目录失败：{e}"))
    } else {
        sftp.remove_file(path.trim().to_string())
            .await
            .map_err(|e| format!("删除远端文件失败：{e}"))
    }
}

pub async fn native_term_sftp_rename(
    session_id: String,
    old_path: String,
    new_path: String,
) -> Result<(), String> {
    let sftp = open_sftp_on_session(&session_id).await?;
    sftp.rename(old_path.trim().to_string(), new_path.trim().to_string())
        .await
        .map_err(|e| format!("重命名远端文件失败：{e}"))
}

pub async fn native_term_sftp_chmod(
    session_id: String,
    path: String,
    mode_octal: String,
) -> Result<(), String> {
    let cleaned = mode_octal.trim().trim_start_matches('0');
    let parsed = u32::from_str_radix(if cleaned.is_empty() { "0" } else { cleaned }, 8)
        .map_err(|_| format!("无效的八进制权限：{mode_octal}（示例：644 或 755）"))?;
    if parsed > 0o7777 {
        return Err("八进制权限范围必须为 0000–7777".to_string());
    }
    let sftp = open_sftp_on_session(&session_id).await?;
    let attrs = FileAttributes {
        permissions: Some(parsed),
        ..Default::default()
    };
    sftp.set_metadata(path.trim().to_string(), attrs)
        .await
        .map_err(|e| format!("修改远端文件权限失败：{e}"))
}

pub async fn native_term_sftp_upload_base64(
    session_id: String,
    remote_path: String,
    content_base64: String,
) -> Result<usize, String> {
    let bytes = decode_base64_bytes(&content_base64)?;
    if bytes.len() > 64 * 1024 * 1024 {
        return Err("单文件上传超过 64 MB 上限".to_string());
    }
    let len = bytes.len();
    let sftp = open_sftp_on_session(&session_id).await?;
    sftp.write(remote_path.trim().to_string(), &bytes)
        .await
        .map_err(|e| format!("上传远端文件失败：{e}"))?;
    Ok(len)
}

pub async fn native_term_sftp_download_to_local(
    session_id: String,
    remote_path: String,
) -> Result<SftpDownloadResult, String> {
    let sftp = open_sftp_on_session(&session_id).await?;
    let data = sftp
        .read(remote_path.trim().to_string())
        .await
        .map_err(|e| format!("下载远端文件失败：{e}"))?;
    let dir = default_sftp_downloads_dir();
    fs::create_dir_all(&dir).map_err(|e| format!("创建下载目录失败：{e}"))?;
    let safe_name = sanitize_filename(&remote_path, "downloaded.bin");
    let mut target = dir.join(&safe_name);
    if target.exists() {
        let stem = target
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("downloaded")
            .to_string();
        let ext = target
            .extension()
            .and_then(|s| s.to_str())
            .map(|e| format!(".{e}"))
            .unwrap_or_default();
        for idx in 1..=999 {
            let candidate = dir.join(format!("{stem}_{idx}{ext}"));
            if !candidate.exists() {
                target = candidate;
                break;
            }
        }
    }
    fs::write(&target, &data).map_err(|e| format!("保存本地文件失败：{e}"))?;
    Ok(SftpDownloadResult {
        saved_path: target.to_string_lossy().into_owned(),
        bytes: data.len(),
    })
}

// =============================================================================
// SSH Port Forwarding Tunnels (-L Local & -D Dynamic SOCKS5 RFC 1928)
// =============================================================================

static TUNNEL_SEQ: AtomicU64 = AtomicU64::new(0);

struct TunnelEntry {
    tunnel_id: String,
    session_id: String,
    kind: String,
    local_addr: String,
    remote_addr: Option<String>,
    stop_flag: Arc<AtomicBool>,
    stop_notify: Arc<tokio::sync::Notify>,
    active_conns: Arc<AtomicUsize>,
    tx_bytes: Arc<AtomicU64>,
    rx_bytes: Arc<AtomicU64>,
}

static TUNNELS: OnceLock<Mutex<HashMap<String, TunnelEntry>>> = OnceLock::new();

fn tunnels_map() -> &'static Mutex<HashMap<String, TunnelEntry>> {
    TUNNELS.get_or_init(|| Mutex::new(HashMap::new()))
}

fn stop_tunnels_for_session(session_id: &str) {
    if let Ok(mut m) = tunnels_map().lock() {
        let ids: Vec<String> = m
            .values()
            .filter(|t| t.session_id == session_id)
            .map(|t| t.tunnel_id.clone())
            .collect();
        for tid in ids {
            if let Some(t) = m.remove(&tid) {
                t.stop_flag.store(true, Ordering::SeqCst);
                t.stop_notify.notify_waiters();
            }
        }
    }
}

async fn socks5_handshake(stream: &mut TcpStream) -> Result<(String, u16), String> {
    let mut hdr = [0u8; 2];
    stream
        .read_exact(&mut hdr)
        .await
        .map_err(|e| format!("SOCKS5 读取握手头失败：{e}"))?;
    if hdr[0] != 0x05 {
        return Err("仅支持 SOCKS5 协议".to_string());
    }
    let nmethods = hdr[1] as usize;
    let mut methods = vec![0u8; nmethods];
    stream
        .read_exact(&mut methods)
        .await
        .map_err(|e| format!("SOCKS5 读取认证方式失败：{e}"))?;
    // Respond: Version 5, No Auth (0x00)
    stream
        .write_all(&[0x05, 0x00])
        .await
        .map_err(|e| format!("SOCKS5 写入握手响应失败：{e}"))?;

    let mut req_hdr = [0u8; 4];
    stream
        .read_exact(&mut req_hdr)
        .await
        .map_err(|e| format!("SOCKS5 读取请求头失败：{e}"))?;
    if req_hdr[0] != 0x05 || req_hdr[1] != 0x01 {
        let _ = stream
            .write_all(&[0x05, 0x07, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
            .await;
        return Err("SOCKS5 仅支持 CONNECT 命令".to_string());
    }

    let host = match req_hdr[3] {
        0x01 => {
            let mut ip = [0u8; 4];
            stream
                .read_exact(&mut ip)
                .await
                .map_err(|e| format!("SOCKS5 IPv4 失败：{e}"))?;
            std::net::Ipv4Addr::from(ip).to_string()
        }
        0x03 => {
            let mut l = [0u8; 1];
            stream
                .read_exact(&mut l)
                .await
                .map_err(|e| format!("SOCKS5 域名长度失败：{e}"))?;
            let mut name = vec![0u8; l[0] as usize];
            stream
                .read_exact(&mut name)
                .await
                .map_err(|e| format!("SOCKS5 域名读取失败：{e}"))?;
            String::from_utf8_lossy(&name).into_owned()
        }
        0x04 => {
            let mut ip6 = [0u8; 16];
            stream
                .read_exact(&mut ip6)
                .await
                .map_err(|e| format!("SOCKS5 IPv6 失败：{e}"))?;
            std::net::Ipv6Addr::from(ip6).to_string()
        }
        _ => {
            let _ = stream
                .write_all(&[0x05, 0x08, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
                .await;
            return Err("SOCKS5 不支持的地址类型".to_string());
        }
    };

    let mut pb = [0u8; 2];
    stream
        .read_exact(&mut pb)
        .await
        .map_err(|e| format!("SOCKS5 端口读取失败：{e}"))?;
    let port = u16::from_be_bytes(pb);
    Ok((host, port))
}

pub async fn native_term_tunnel_start(req: SshTunnelStartRequest) -> Result<SshTunnelInfo, String> {
    let handle_arc = {
        let m = sessions_map()
            .lock()
            .map_err(|_| "终端会话锁异常".to_string())?;
        m.get(&req.session_id)
            .and_then(|e| e.ssh_handle.clone())
            .ok_or_else(|| "当前会话不是活跃的 SSH 连接，无法创建端口转发隧道".to_string())?
    };

    let kind = req.kind.trim().to_ascii_lowercase();
    if kind != "local" && kind != "socks5" {
        return Err("仅支持 local (-L) 或 socks5 (-D) 隧道类型".to_string());
    }
    let bind_host = req
        .local_bind
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("127.0.0.1")
        .to_string();
    let bind_host_clean = validate_host(&bind_host)?;

    let (remote_host, remote_port, remote_addr) = if kind == "local" {
        let rh_raw = req
            .remote_host
            .as_deref()
            .ok_or_else(|| "本地转发 (-L) 必须填写目标主机".to_string())?;
        let rh = validate_host(rh_raw)?;
        let rp = req
            .remote_port
            .filter(|&p| p > 0)
            .ok_or_else(|| "本地转发 (-L) 必须填写有效目标端口".to_string())?;
        let display = format!("{rh}:{rp}");
        (Some(rh), Some(rp), Some(display))
    } else {
        (None, None, None)
    };

    let listen_addr = if bind_host_clean.contains(':') && !bind_host_clean.starts_with('[') {
        format!("[{bind_host_clean}]:{}", req.local_port)
    } else {
        format!("{bind_host_clean}:{}", req.local_port)
    };

    let listener = tokio::net::TcpListener::bind(&listen_addr)
        .await
        .map_err(|e| format!("绑定本地监听端口 {listen_addr} 失败：{e}"))?;
    let actual_local = listener
        .local_addr()
        .map(|a| a.to_string())
        .unwrap_or(listen_addr);

    let tid = format!("tun-{}", TUNNEL_SEQ.fetch_add(1, Ordering::SeqCst) + 1);
    let stop_flag = Arc::new(AtomicBool::new(false));
    let stop_notify = Arc::new(tokio::sync::Notify::new());
    let active_conns = Arc::new(AtomicUsize::new(0));
    let tx_bytes = Arc::new(AtomicU64::new(0));
    let rx_bytes = Arc::new(AtomicU64::new(0));

    let info = SshTunnelInfo {
        tunnel_id: tid.clone(),
        session_id: req.session_id.clone(),
        kind: kind.clone(),
        local_addr: actual_local.clone(),
        remote_addr: remote_addr.clone(),
        active_connections: 0,
        tx_bytes: 0,
        rx_bytes: 0,
    };

    if let Ok(mut m) = tunnels_map().lock() {
        m.insert(
            tid.clone(),
            TunnelEntry {
                tunnel_id: tid.clone(),
                session_id: req.session_id.clone(),
                kind: kind.clone(),
                local_addr: actual_local,
                remote_addr,
                stop_flag: Arc::clone(&stop_flag),
                stop_notify: Arc::clone(&stop_notify),
                active_conns: Arc::clone(&active_conns),
                tx_bytes: Arc::clone(&tx_bytes),
                rx_bytes: Arc::clone(&rx_bytes),
            },
        );
    }

    tokio::spawn(async move {
        loop {
            tokio::select! {
                _ = stop_notify.notified() => break,
                acc = listener.accept() => {
                    let Ok((mut client_sock, peer_addr)) = acc else {
                        break;
                    };
                    if stop_flag.load(Ordering::Relaxed) {
                        break;
                    }
                    let h_arc = Arc::clone(&handle_arc);
                    let k = kind.clone();
                    let rh_opt = remote_host.clone();
                    let rp_opt = remote_port;
                    let ac = Arc::clone(&active_conns);
                    let tx = Arc::clone(&tx_bytes);
                    let rx = Arc::clone(&rx_bytes);

                    tokio::spawn(async move {
                        ac.fetch_add(1, Ordering::Relaxed);
                        let target = if k == "socks5" {
                            socks5_handshake(&mut client_sock).await.ok()
                        } else {
                            rh_opt.zip(rp_opt)
                        };

                        if let Some((dst_h, dst_p)) = target {
                            let ch_res = {
                                let h = h_arc.lock().await;
                                h.channel_open_direct_tcpip(
                                    dst_h,
                                    dst_p as u32,
                                    peer_addr.ip().to_string(),
                                    peer_addr.port() as u32,
                                )
                                .await
                            };
                            match ch_res {
                                Ok(ch) => {
                                    if k == "socks5" {
                                        let _ = client_sock
                                            .write_all(&[0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
                                            .await;
                                    }
                                    let mut ssh_stream = ch.into_stream();
                                    if let Ok((up, down)) =
                                        tokio::io::copy_bidirectional(&mut client_sock, &mut ssh_stream)
                                            .await
                                    {
                                        tx.fetch_add(up, Ordering::Relaxed);
                                        rx.fetch_add(down, Ordering::Relaxed);
                                    }
                                }
                                Err(_) => {
                                    if k == "socks5" {
                                        let _ = client_sock
                                            .write_all(&[0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
                                            .await;
                                    }
                                }
                            }
                        }
                        ac.fetch_sub(1, Ordering::Relaxed);
                    });
                }
            }
        }
    });

    Ok(info)
}

pub fn native_term_tunnel_stop(tunnel_id: String) -> Result<(), String> {
    let removed = tunnels_map()
        .lock()
        .map_err(|_| "隧道锁异常".to_string())?
        .remove(&tunnel_id);
    if let Some(t) = removed {
        t.stop_flag.store(true, Ordering::SeqCst);
        t.stop_notify.notify_waiters();
    }
    Ok(())
}

pub fn native_term_tunnel_list(session_id: Option<String>) -> Result<Vec<SshTunnelInfo>, String> {
    let m = tunnels_map()
        .lock()
        .map_err(|_| "隧道锁异常".to_string())?;
    let mut out: Vec<SshTunnelInfo> = m
        .values()
        .filter(|t| session_id.as_deref().is_none_or(|sid| t.session_id == sid))
        .map(|t| SshTunnelInfo {
            tunnel_id: t.tunnel_id.clone(),
            session_id: t.session_id.clone(),
            kind: t.kind.clone(),
            local_addr: t.local_addr.clone(),
            remote_addr: t.remote_addr.clone(),
            active_connections: t.active_conns.load(Ordering::Relaxed),
            tx_bytes: t.tx_bytes.load(Ordering::Relaxed),
            rx_bytes: t.rx_bytes.load(Ordering::Relaxed),
        })
        .collect();
    out.sort_by(|a, b| a.tunnel_id.cmp(&b.tunnel_id));
    Ok(out)
}

// =============================================================================
// Linux Real-Time Resource Monitor over Active SSH Session
// =============================================================================

pub fn parse_linux_stats_output(raw: &str, sampled_at_ms: u64) -> Result<LinuxStatsSnapshot, String> {
    let mut section = "";
    let mut kernel = String::new();
    let mut uptime_sec = 0u64;
    let mut load1 = 0.0f64;
    let mut load5 = 0.0f64;
    let mut load15 = 0.0f64;
    let mut cpu_total_ticks = 0u64;
    let mut cpu_idle_ticks = 0u64;
    let mut mem_total_kb = 0u64;
    let mut mem_avail_kb = 0u64;
    let mut mem_free_kb = 0u64;
    let mut mem_buffers_kb = 0u64;
    let mut mem_cached_kb = 0u64;
    let mut disk_total_kb = 0u64;
    let mut disk_used_kb = 0u64;
    let mut nics = Vec::new();

    for line in raw.lines() {
        let t = line.trim();
        if t.starts_with("@@") && t.ends_with("@@") {
            section = t;
            continue;
        }
        if t.is_empty() {
            continue;
        }
        match section {
            "@@UNAME@@" => {
                if kernel.is_empty() {
                    kernel = t.to_string();
                }
            }
            "@@UPTIME@@" => {
                if let Some(first) = t.split_whitespace().next() {
                    uptime_sec = first.parse::<f64>().unwrap_or(0.0) as u64;
                }
            }
            "@@LOAD@@" => {
                let mut it = t.split_whitespace();
                load1 = it.next().and_then(|s| s.parse().ok()).unwrap_or(0.0);
                load5 = it.next().and_then(|s| s.parse().ok()).unwrap_or(0.0);
                load15 = it.next().and_then(|s| s.parse().ok()).unwrap_or(0.0);
            }
            "@@CPU@@" => {
                if t.starts_with("cpu ") {
                    let nums: Vec<u64> = t
                        .split_whitespace()
                        .skip(1)
                        .filter_map(|s| s.parse::<u64>().ok())
                        .collect();
                    if nums.len() >= 4 {
                        cpu_total_ticks = nums.iter().sum();
                        cpu_idle_ticks = nums[3].saturating_add(nums.get(4).copied().unwrap_or(0));
                    }
                }
            }
            "@@MEM@@" => {
                let mut parts = t.split_whitespace();
                let key = parts.next().unwrap_or("");
                let val = parts.next().and_then(|s| s.parse::<u64>().ok()).unwrap_or(0);
                match key {
                    "MemTotal:" => mem_total_kb = val,
                    "MemAvailable:" => mem_avail_kb = val,
                    "MemFree:" => mem_free_kb = val,
                    "Buffers:" => mem_buffers_kb = val,
                    "Cached:" => mem_cached_kb = val,
                    _ => {}
                }
            }
            "@@DISK@@" => {
                let cols: Vec<&str> = t.split_whitespace().collect();
                if cols.len() >= 5 {
                    if let (Ok(tot), Ok(used)) = (cols[1].parse::<u64>(), cols[2].parse::<u64>()) {
                        disk_total_kb = tot;
                        disk_used_kb = used;
                    }
                }
            }
            "@@NET@@" => {
                if let Some((iface, rest)) = t.split_once(':') {
                    let name = iface.trim();
                    if name == "lo" || name.is_empty() {
                        continue;
                    }
                    let cols: Vec<&str> = rest.split_whitespace().collect();
                    if cols.len() >= 9 {
                        let rx = cols[0].parse::<u64>().unwrap_or(0);
                        let tx = cols[8].parse::<u64>().unwrap_or(0);
                        nics.push(LinuxNicCounters {
                            name: name.to_string(),
                            rx_bytes: rx,
                            tx_bytes: tx,
                        });
                    }
                }
            }
            _ => {}
        }
    }

    if mem_total_kb == 0 && cpu_total_ticks == 0 {
        return Err("远端设备似乎不是标准 Linux 系统（未读取到 /proc/stat 与 /proc/meminfo）".to_string());
    }
    if mem_avail_kb == 0 && mem_total_kb > 0 {
        mem_avail_kb = mem_free_kb
            .saturating_add(mem_buffers_kb)
            .saturating_add(mem_cached_kb)
            .min(mem_total_kb);
    }
    let mem_used_pct = if mem_total_kb > 0 {
        ((mem_total_kb.saturating_sub(mem_avail_kb)) as f64 / mem_total_kb as f64) * 100.0
    } else {
        0.0
    };
    let disk_used_pct = if disk_total_kb > 0 {
        (disk_used_kb as f64 / disk_total_kb as f64) * 100.0
    } else {
        0.0
    };

    Ok(LinuxStatsSnapshot {
        kernel: if kernel.is_empty() { "Linux".into() } else { kernel },
        uptime_sec,
        load1,
        load5,
        load15,
        cpu_total_ticks,
        cpu_idle_ticks,
        mem_total_kb,
        mem_avail_kb,
        mem_used_pct: (mem_used_pct * 10.0).round() / 10.0,
        disk_total_kb,
        disk_used_kb,
        disk_used_pct: (disk_used_pct * 10.0).round() / 10.0,
        nics,
        sampled_at_ms,
    })
}

pub async fn native_term_linux_stats(session_id: String) -> Result<LinuxStatsSnapshot, String> {
    let handle_arc = {
        let m = sessions_map()
            .lock()
            .map_err(|_| "终端会话锁异常".to_string())?;
        m.get(&session_id)
            .and_then(|e| e.ssh_handle.clone())
            .ok_or_else(|| "当前会话不是活跃的 SSH 连接".to_string())?
    };

    let mut ch = {
        let h = handle_arc.lock().await;
        h.channel_open_session()
            .await
            .map_err(|e| format!("打开监控通道失败：{e}"))?
    };

    const PROBE_CMD: &str = "sh -c 'echo @@UNAME@@; uname -sr 2>/dev/null; echo @@UPTIME@@; cat /proc/uptime 2>/dev/null; echo @@LOAD@@; cat /proc/loadavg 2>/dev/null; echo @@CPU@@; head -n 1 /proc/stat 2>/dev/null; echo @@MEM@@; head -n 6 /proc/meminfo 2>/dev/null; echo @@DISK@@; df -k / 2>/dev/null | tail -n 1; echo @@NET@@; cat /proc/net/dev 2>/dev/null'";
    ch.exec(true, PROBE_CMD)
        .await
        .map_err(|e| format!("采集远端 Linux 指标失败：{e}"))?;

    let mut buf = Vec::new();
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    loop {
        let rem = deadline.saturating_duration_since(tokio::time::Instant::now());
        if rem.is_zero() {
            break;
        }
        match tokio::time::timeout(rem, ch.wait()).await {
            Ok(Some(ChannelMsg::Data { data })) => {
                if buf.len() < 65_536 {
                    buf.extend_from_slice(&data);
                }
            }
            Ok(Some(ChannelMsg::Eof)) | Ok(Some(ChannelMsg::Close)) | Ok(None) => break,
            Ok(_) => {}
            Err(_) => break,
        }
    }

    let now_ms = std::time::SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0);
    let raw = String::from_utf8_lossy(&buf);
    parse_linux_stats_output(&raw, now_ms)
}

// =============================================================================
// Unit Tests
// =============================================================================

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::net::TcpListener;

    #[test]
    fn serializes_term_stream_event_with_camel_case_session_id() {
        let ev = TermStreamEvent::Data {
            session_id: "term-1".to_string(),
            text: "Username:".to_string(),
        };
        let v = serde_json::to_value(&ev).unwrap();
        assert_eq!(v["event"], "data");
        assert_eq!(v["data"]["sessionId"], "term-1");
        assert!(v["data"].get("session_id").is_none());

        let closed = TermStreamEvent::Closed {
            session_id: "term-1".to_string(),
            reason: "eof".to_string(),
        };
        let vc = serde_json::to_value(&closed).unwrap();
        assert_eq!(vc["event"], "closed");
        assert_eq!(vc["data"]["sessionId"], "term-1");
    }

    #[test]
    fn telnet_parser_implements_rfc1143_q_method_strips_nul_and_cycles_ttype() {
        let mut p = TelnetParser::new();
        assert!(!p.naws_enabled());

        // WONT/DONT for already-disabled options must NEVER trigger reply ping-pong.
        let (d0, r0) = p.feed(&[IAC, WONT, 37, IAC, DONT, 38, IAC, WONT, 0, IAC, DONT, 0], 120, 36);
        assert!(d0.is_empty());
        assert!(r0.is_empty());

        // WILL ECHO & WILL SGA acknowledged only once each.
        let (_, r1) = p.feed(&[IAC, WILL, OPT_ECHO, IAC, WILL, OPT_SGA], 120, 36);
        assert_eq!(r1, vec![IAC, DO, OPT_ECHO, IAC, DO, OPT_SGA]);
        let (_, r1_dup) = p.feed(&[IAC, WILL, OPT_ECHO, IAC, WILL, OPT_SGA], 120, 36);
        assert!(r1_dup.is_empty());

        // DO NAWS enables naws_enabled and sends WILL NAWS + SB NAWS only once.
        let (_, r2) = p.feed(&[IAC, DO, OPT_NAWS], 120, 36);
        assert!(p.naws_enabled());
        assert!(r2.starts_with(&[IAC, WILL, OPT_NAWS, IAC, SB, OPT_NAWS]));
        let (_, r2_dup) = p.feed(&[IAC, DO, OPT_NAWS], 120, 36);
        assert!(r2_dup.is_empty());

        // DO/WILL BINARY (Option 0) accepted once for clean 8-bit UTF-8/GBK streams.
        let (_, r_bin) = p.feed(&[IAC, DO, OPT_BINARY, IAC, WILL, OPT_BINARY], 120, 36);
        assert_eq!(r_bin, vec![IAC, WILL, OPT_BINARY, IAC, DO, OPT_BINARY]);
        let (_, r_bin_dup) = p.feed(&[IAC, DO, OPT_BINARY, IAC, WILL, OPT_BINARY], 120, 36);
        assert!(r_bin_dup.is_empty());

        // NVT CR-NUL, stray NUL, TTYPE cycle (xterm-256color -> xterm -> vt100), and broken SB recovery.
        let mut payload = Vec::new();
        payload.extend_from_slice(b"Password:\r");
        payload.push(0x00); // CR NUL
        payload.push(0x00); // stray NUL
        for _ in 0..4 {
            payload.extend_from_slice(&[IAC, SB, OPT_TTYPE, TTYPE_SEND, IAC, SE]);
        }
        // Embedded IAC WILL ECHO inside broken SB must recover cleanly without leaking bytes
        payload.extend_from_slice(&[IAC, SB, 39, 1, IAC, WILL, OPT_ECHO]);
        payload.extend_from_slice(b"<SW-CORE-01>");

        let (disp, r3) = p.feed(&payload, 120, 36);
        assert_eq!(String::from_utf8(disp).unwrap(), "Password:\r<SW-CORE-01>");
        let r3_str = String::from_utf8_lossy(&r3);
        assert!(r3_str.contains("xterm-256color"));
        assert!(r3_str.contains("xterm"));
        assert!(r3_str.contains("vt100"));

        // Outbound must NOT double bare CR into CRLF (fixes H3C triple-login bug), only escape 0xFF.
        assert_eq!(encode_telnet_outbound(b"admin\r"), b"admin\r");
        assert_eq!(encode_telnet_outbound(&[IAC]), &[IAC, IAC]);

        // SSH PTY modes explicitly advertise VERASE=0x7F and IUTF8=1
        let modes = default_ssh_pty_modes();
        assert!(modes.iter().any(|&(m, v)| m == Pty::VERASE && v == 0x7f));
        assert!(modes.iter().any(|&(m, v)| m == Pty::IUTF8 && v == 1));
    }

    #[test]
    fn stream_codec_handles_split_utf8_gbk_and_sanitizes_reflected_high_bytes() {
        // 1. Split UTF-8 across chunk boundary
        let mut c1 = TerminalStreamCodec::new(TermCharset::Auto);
        let utf8_bytes = "接口状态：正常".as_bytes();
        let p1 = c1.decode(&utf8_bytes[..4]);
        let p2 = c1.decode(&utf8_bytes[4..]);
        assert_eq!(format!("{p1}{p2}"), "接口状态：正常");
        assert_eq!(c1.encode("配置"), "配置".as_bytes());

        // 2. Split GBK across chunk boundary + auto-adapt outgoing encode
        let mut c2 = TerminalStreamCodec::new(TermCharset::Auto);
        let gbk_bytes = encoding_rs::GBK.encode("华为交换机状态正常").0.into_owned();
        let g1 = c2.decode(&gbk_bytes[..3]);
        let g2 = c2.decode(&gbk_bytes[3..]);
        assert_eq!(format!("{g1}{g2}"), "华为交换机状态正常");
        assert!(c2.auto_detected_gbk());
        assert_eq!(c2.encode("保存"), encoding_rs::GBK.encode("保存").0.as_ref());

        // 3. Orphan reflected Telnet/control high bytes right before switch prompt -> zero U+FFFD & zero PUA mojibake
        let mut c3 = TerminalStreamCodec::new(TermCharset::Auto);
        let mut raw = vec![0xFF, 0xFB, 0x01, 0xFF, 0xFD, 0x18, 0xFA, 0xFE];
        raw.extend_from_slice(b"<SW-CORE-01>dis this");
        let decoded = c3.decode(&raw);
        assert!(!decoded.contains('\u{FFFD}'), "got U+FFFD in: {decoded:?}");
        assert!(decoded.ends_with("<SW-CORE-01>dis this"));

        // 4. H3C Comware Telnet Synch leaked 0xF2 (DM) bytes before prompt -> must NEVER decode as `蝌蝌蝌`
        let mut c4 = TerminalStreamCodec::new(TermCharset::Auto);
        let mut h3c = vec![0xF2, 0xF2, 0xF2, 0xF2, 0xF2, 0xF2];
        h3c.extend_from_slice(b"<SW-CORE-01>");
        assert_eq!(c4.decode(&h3c), "<SW-CORE-01>");
        assert!(!c4.auto_detected_gbk());
        // Split lone 0xF2 across TCP chunks must also be dropped cleanly without corrupting next ASCII char
        assert_eq!(c4.decode(&[0xF2]), "");
        assert_eq!(c4.decode(b"login:"), "login:");
    }

    #[test]
    fn parses_linux_proc_stats_snapshot() {
        let sample = "\
@@UNAME@@
Linux 6.6.12-generic
@@UPTIME@@
86400.50 172000.00
@@LOAD@@
0.42 0.35 0.28 1/210 12345
@@CPU@@
cpu  1000 50 500 8450 100 0 0 0 0 0
@@MEM@@
MemTotal:        8000000 kB
MemFree:         2000000 kB
MemAvailable:    6000000 kB
@@DISK@@
/dev/sda1       100000000  25000000  75000000  25% /
@@NET@@
Inter-|   Receive | Transmit
    lo: 1000 10 0 0 0 0 0 0 1000 10 0 0 0 0 0 0
  eth0: 12345678 100 0 0 0 0 0 0 87654321 200 0 0 0 0 0 0
";
        let snap = parse_linux_stats_output(sample, 1_750_000_000_000).unwrap();
        assert_eq!(snap.kernel, "Linux 6.6.12-generic");
        assert_eq!(snap.uptime_sec, 86400);
        assert!((snap.load1 - 0.42).abs() < 1e-6);
        assert_eq!(snap.cpu_total_ticks, 10100);
        assert_eq!(snap.cpu_idle_ticks, 8550);
        assert!((snap.mem_used_pct - 25.0).abs() < 0.2);
        assert!((snap.disk_used_pct - 25.0).abs() < 0.2);
        assert_eq!(snap.nics.len(), 1);
        assert_eq!(snap.nics[0].name, "eth0");
        assert_eq!(snap.nics[0].rx_bytes, 12345678);
        assert_eq!(snap.nics[0].tx_bytes, 87654321);
    }

    #[test]
    fn strips_ansi_and_decodes_base64() {
        let s = "\x1b[1;32mUP\x1b[0m \x1b]0;title\x07<SW-CORE-01>";
        assert_eq!(strip_ansi_codes(s), "UP <SW-CORE-01>");
        assert_eq!(decode_base64_bytes("SGVsbG8gV29ybGQ=").unwrap(), b"Hello World");
    }

    #[tokio::test]
    async fn runs_loopback_telnet_terminal_session_end_to_end() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        tokio::spawn(async move {
            if let Ok((mut s, _)) = listener.accept().await {
                let _ = s.write_all(&[IAC, DO, OPT_NAWS, b'H', b'i', b'\r', 0x00, b'\n']).await;
                let mut buf = [0u8; 128];
                while let Ok(n) = s.read(&mut buf).await {
                    if n == 0 {
                        break;
                    }
                    if s.write_all(&buf[..n]).await.is_err() {
                        break;
                    }
                }
            }
        });

        let collected = Arc::new(Mutex::new(String::new()));
        let col_cb = Arc::clone(&collected);
        let info = native_term_open(
            TermOpenRequest {
                protocol: "telnet".to_string(),
                host: Some("127.0.0.1".to_string()),
                port: Some(port),
                cols: Some(80),
                rows: Some(24),
                timeout_ms: Some(3000),
                ..Default::default()
            },
            move |ev| {
                if let TermStreamEvent::Data { text, .. } = ev {
                    if let Ok(mut g) = col_cb.lock() {
                        g.push_str(&text);
                    }
                }
            },
        )
        .await
        .unwrap();

        tokio::time::sleep(Duration::from_millis(80)).await;
        native_term_write(info.session_id.clone(), "ping\r".to_string()).unwrap();
        tokio::time::sleep(Duration::from_millis(80)).await;
        native_term_close(info.session_id).unwrap();

        let out = collected.lock().unwrap().clone();
        assert!(out.contains("Hi"), "expected Hi in output: {out:?}");
        assert!(!out.contains('\0'), "NUL bytes must be stripped");
        assert!(out.contains("ping"), "expected echoed ping in output: {out:?}");
    }

    #[tokio::test]
    async fn term_session_hub_replays_backlog_and_supports_detach_without_closing() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        tokio::spawn(async move {
            if let Ok((mut s, _)) = listener.accept().await {
                let _ = s.write_all(b"Welcome-Router>\r\n").await;
                let mut buf = [0u8; 256];
                while let Ok(n) = s.read(&mut buf).await {
                    if n == 0 {
                        break;
                    }
                    if s.write_all(&buf[..n]).await.is_err() {
                        break;
                    }
                }
            }
        });

        let primary = Arc::new(Mutex::new(String::new()));
        let p_cb = Arc::clone(&primary);
        let info = native_term_open(
            TermOpenRequest {
                protocol: "telnet".to_string(),
                host: Some("127.0.0.1".to_string()),
                port: Some(port),
                cols: Some(80),
                rows: Some(24),
                timeout_ms: Some(3000),
                ..Default::default()
            },
            move |ev| {
                if let TermStreamEvent::Data { text, .. } = ev {
                    if let Ok(mut g) = p_cb.lock() {
                        g.push_str(&text);
                    }
                }
            },
        )
        .await
        .unwrap();

        tokio::time::sleep(Duration::from_millis(80)).await;
        let listed = native_term_list_sessions().unwrap();
        assert!(listed.iter().any(|s| s.session_id == info.session_id));

        // Attach a standalone window subscriber and verify backlog replay + live stream
        let popped = Arc::new(Mutex::new(String::new()));
        let pop_cb = Arc::clone(&popped);
        let attached = native_term_attach(info.session_id.clone(), move |ev| {
            if let TermStreamEvent::Data { text, .. } = ev {
                if let Ok(mut g) = pop_cb.lock() {
                    g.push_str(&text);
                }
            }
        })
        .unwrap();
        assert!(attached.backlog.contains("Welcome-Router>"));
        assert_eq!(attached.session.subscriber_count, 2);

        // Detach primary window — underlying session MUST remain alive!
        let remaining = native_term_detach(info.session_id.clone(), info.subscriber_id).unwrap();
        assert_eq!(remaining, 1);

        native_term_write(info.session_id.clone(), "show lldp\r".to_string()).unwrap();
        tokio::time::sleep(Duration::from_millis(80)).await;
        assert!(popped.lock().unwrap().contains("show lldp"));

        native_term_close(info.session_id).unwrap();
    }

    #[test]
    fn parses_openssh_config_with_defaults_jump_hosts_and_wildcards() {
        let sample = r#"
# Global defaults
Host *
  User opsadmin
  Port 2222
  IdentityFile ~/.ssh/id_ed25519

Host core-sw-01 core-sw-02
  HostName 10.10.0.1
  Port 22
  User netops
  ProxyJump bastion-hz

Host app-prod
  HostName=10.20.30.40
  IdentityFile "~/.ssh/prod_rsa"

Host *.internal !excluded
  User ignored
"#;
        let hosts = parse_ssh_config_str(sample, "config");
        assert_eq!(hosts.len(), 3);
        assert_eq!(hosts[0].alias, "core-sw-01");
        assert_eq!(hosts[0].host_name, "10.10.0.1");
        assert_eq!(hosts[0].port, 22);
        assert_eq!(hosts[0].user.as_deref(), Some("netops"));
        assert_eq!(hosts[0].proxy_jump.as_deref(), Some("bastion-hz"));
        assert_eq!(hosts[0].identity_file.as_deref(), Some("~/.ssh/id_ed25519"));

        assert_eq!(hosts[1].alias, "core-sw-02");
        assert_eq!(hosts[2].alias, "app-prod");
        assert_eq!(hosts[2].host_name, "10.20.30.40");
        assert_eq!(hosts[2].port, 2222); // inherited from Host *
        assert_eq!(hosts[2].user.as_deref(), Some("opsadmin")); // inherited from Host *
        assert_eq!(hosts[2].identity_file.as_deref(), Some("~/.ssh/prod_rsa"));
    }
}

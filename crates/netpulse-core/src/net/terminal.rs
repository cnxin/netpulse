use std::borrow::Cow;
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, UNIX_EPOCH};

use russh::client::{self, Handle, KeyboardInteractiveAuthResponse};
use russh::keys::{decode_secret_key, HashAlg, PrivateKeyWithHashAlg, PublicKeyOrCertificate};
use russh::{cipher, kex, mac, ChannelMsg, Preferred};
use russh_sftp::client::SftpSession;
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::{mpsc, Mutex as AsyncMutex};

use super::{decode_os_bytes, validate_host};

static TERM_SEQ: AtomicU64 = AtomicU64::new(0);

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SerialPortRow {
    pub name: String,
    pub port_type: String,
    pub description: String,
}

#[derive(Debug, Clone, Deserialize)]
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
    /// Optional local shell command override (e.g. `/bin/zsh`, `powershell.exe`)
    pub shell: Option<String>,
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
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase", tag = "event", content = "data")]
pub enum TermStreamEvent {
    #[serde(rename_all = "camelCase")]
    Data {
        session_id: String,
        text: String,
    },
    #[serde(rename_all = "camelCase")]
    Closed {
        session_id: String,
        reason: String,
    },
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

enum TermCmd {
    Write(Vec<u8>),
    Resize(u16, u16),
    Close,
}

struct SshClientHandler {
    fingerprint_slot: Arc<Mutex<Option<String>>>,
}

impl client::Handler for SshClientHandler {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        server_public_key: &PublicKeyOrCertificate,
    ) -> Result<bool, Self::Error> {
        let fp = match server_public_key {
            PublicKeyOrCertificate::PublicKey { key, .. } => {
                key.fingerprint(HashAlg::Sha256).to_string()
            }
            PublicKeyOrCertificate::Certificate(cert) => {
                cert.public_key().fingerprint(HashAlg::Sha256).to_string()
            }
        };
        if let Ok(mut guard) = self.fingerprint_slot.lock() {
            *guard = Some(fp);
        }
        Ok(true)
    }
}

struct TermSessionEntry {
    cmd_tx: mpsc::UnboundedSender<TermCmd>,
    ssh_handle: Option<Arc<AsyncMutex<Handle<SshClientHandler>>>>,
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
}

// =============================================================================
// Serial Port Enumeration (Desktop Pure Rust, Zero libudev)
// =============================================================================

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
// Telnet RFC 854 IAC & NAWS Negotiator
// =============================================================================

const IAC: u8 = 255;
const DONT: u8 = 254;
const DO: u8 = 253;
const WONT: u8 = 252;
const WILL: u8 = 251;
const SB: u8 = 250;
const SE: u8 = 240;

const OPT_ECHO: u8 = 1;
const OPT_SGA: u8 = 3;
const OPT_TTYPE: u8 = 24;
const OPT_NAWS: u8 = 31;

const TTYPE_IS: u8 = 0;
const TTYPE_SEND: u8 = 1;

pub fn build_telnet_naws(cols: u16, rows: u16) -> Vec<u8> {
    let mut out = vec![IAC, SB, OPT_NAWS];
    for b in cols.to_be_bytes().into_iter().chain(rows.to_be_bytes()) {
        out.push(b);
        if b == IAC {
            out.push(IAC);
        }
    }
    out.extend_from_slice(&[IAC, SE]);
    out
}

/// Prepares client input bytes for an RFC 854 Telnet stream:
/// - Escapes literal `0xFF` (`IAC`) as `0xFF 0xFF`
/// - Converts bare CR (`\r`, Enter key from xterm) into NVT CRLF (`\r\n`) without doubling `\r\n`
pub fn encode_telnet_outbound(input: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(input.len() + 4);
    let mut i = 0;
    while i < input.len() {
        let b = input[i];
        if b == IAC {
            out.push(IAC);
            out.push(IAC);
        } else if b == b'\r' {
            out.push(b'\r');
            if input.get(i + 1) != Some(&b'\n') {
                out.push(b'\n');
            }
        } else {
            out.push(b);
        }
        i += 1;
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

/// Stateful RFC 854 Telnet IAC/NAWS/TTYPE parser that survives split TCP frames.
#[derive(Debug)]
pub struct TelnetParser {
    state: TelnetState,
    subneg_buf: Vec<u8>,
}

impl TelnetParser {
    pub fn new() -> Self {
        Self {
            state: TelnetState::Normal,
            subneg_buf: Vec::new(),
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
                        display.push(b);
                    }
                }
                TelnetState::Iac => match b {
                    IAC => {
                        display.push(IAC);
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
                    match (cmd, b) {
                        (DO, OPT_NAWS) => {
                            reply.extend_from_slice(&[IAC, WILL, OPT_NAWS]);
                            reply.extend_from_slice(&build_telnet_naws(cols, rows));
                        }
                        (DO, OPT_SGA) | (DO, OPT_TTYPE) => {
                            reply.extend_from_slice(&[IAC, WILL, b]);
                        }
                        (DO, _) => {
                            reply.extend_from_slice(&[IAC, WONT, b]);
                        }
                        (WILL, OPT_ECHO) | (WILL, OPT_SGA) => {
                            reply.extend_from_slice(&[IAC, DO, b]);
                        }
                        (WILL, _) => {
                            reply.extend_from_slice(&[IAC, DONT, b]);
                        }
                        _ => {}
                    }
                    self.state = TelnetState::Normal;
                }
                TelnetState::Subneg => {
                    if b == IAC {
                        self.state = TelnetState::SubnegIac;
                    } else if self.subneg_buf.len() < 128 {
                        self.subneg_buf.push(b);
                    }
                }
                TelnetState::SubnegIac => {
                    if b == SE {
                        if self.subneg_buf.len() >= 2
                            && self.subneg_buf[0] == OPT_TTYPE
                            && self.subneg_buf[1] == TTYPE_SEND
                        {
                            reply.extend_from_slice(&[IAC, SB, OPT_TTYPE, TTYPE_IS]);
                            reply.extend_from_slice(b"xterm-256color");
                            reply.extend_from_slice(&[IAC, SE]);
                        }
                        self.subneg_buf.clear();
                        self.state = TelnetState::Normal;
                    } else if b == IAC {
                        if self.subneg_buf.len() < 128 {
                            self.subneg_buf.push(IAC);
                        }
                        self.state = TelnetState::Subneg;
                    } else {
                        self.subneg_buf.clear();
                        self.state = TelnetState::Normal;
                    }
                }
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

// =============================================================================
// Unified Open / Write / Resize / Close
// =============================================================================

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
        other => Err(format!("不支持的终端协议：{other}（支持 ssh / telnet / serial / local）")),
    }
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
    cfg.keepalive_interval = Some(Duration::from_secs(20));
    cfg.keepalive_max = 3;
    cfg.preferred = Preferred {
        kex: Cow::Owned(kex_list),
        cipher: Cow::Owned(cipher_list),
        mac: Cow::Owned(mac_list),
        ..Preferred::DEFAULT
    };
    let config = Arc::new(cfg);

    let fp_slot = Arc::new(Mutex::new(None::<String>));
    let handler = SshClientHandler {
        fingerprint_slot: Arc::clone(&fp_slot),
    };

    let addr = if host.contains(':') && !host.starts_with('[') {
        format!("[{host}]:{port}")
    } else {
        format!("{host}:{port}")
    };

    let mut handle = tokio::time::timeout(timeout, client::connect(config, addr.as_str(), handler))
        .await
        .map_err(|_| format!("连接 SSH {host}:{port} 超时"))?
        .map_err(|e| format!("SSH 握手失败：{e}"))?;

    // Authenticate: Private Key PEM/PPK (if provided) -> Password (+ keyboard-interactive fallback) -> None
    let authed = if let Some(pem) = req
        .private_key_pem
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        let pass = req
            .key_passphrase
            .as_deref()
            .filter(|s| !s.is_empty());
        let key = decode_secret_key(pem, pass)
            .map_err(|e| format!("解析 SSH 私钥失败（请检查 PEM/PPK 格式与私钥口令）：{e}"))?;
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
            .authenticate_publickey(username.clone(), key_with_alg)
            .await
            .map_err(|e| format!("SSH 公钥认证失败：{e}"))?
            .success()
    } else if let Some(pw) = req.password.as_deref() {
        let pw_ok = handle
            .authenticate_password(username.clone(), pw)
            .await
            .map(|r| r.success())
            .unwrap_or(false);
        if pw_ok {
            true
        } else {
            // Fallback to keyboard-interactive (required by many Huawei/H3C/Cisco switches & PAM Linux)
            let mut kbi_ok = false;
            if let Ok(mut resp) = handle
                .authenticate_keyboard_interactive_start(username.clone(), None)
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
            .authenticate_none(username.clone())
            .await
            .map_err(|e| format!("SSH 无密码认证失败：{e}"))?
            .success()
    };

    if !authed {
        return Err("SSH 认证被远端主机拒绝（请检查用户名、密码或私钥）".to_string());
    }

    let mut channel = handle
        .channel_open_session()
        .await
        .map_err(|e| format!("打开 SSH 会话通道失败：{e}"))?;
    channel
        .request_pty(false, "xterm-256color", cols as u32, rows as u32, 0, 0, &[])
        .await
        .map_err(|e| format!("申请远端 PTY 失败：{e}"))?;
    channel
        .request_shell(false)
        .await
        .map_err(|e| format!("启动远端交互 Shell 失败：{e}"))?;

    let host_fingerprint = fp_slot.lock().ok().and_then(|g| g.clone());
    let session_id = next_session_id();
    let (cmd_tx, mut cmd_rx) = mpsc::unbounded_channel::<TermCmd>();
    let handle_arc = Arc::new(AsyncMutex::new(handle));

    if let Ok(mut m) = sessions_map().lock() {
        m.insert(
            session_id.clone(),
            TermSessionEntry {
                cmd_tx,
                ssh_handle: Some(Arc::clone(&handle_arc)),
            },
        );
    }

    let sid = session_id.clone();
    tokio::spawn(async move {
        let mut reason = "远端已关闭 SSH 会话".to_string();
        loop {
            tokio::select! {
                cmd = cmd_rx.recv() => {
                    match cmd {
                        Some(TermCmd::Write(bytes)) => {
                            if channel.data(&bytes[..]).await.is_err() {
                                reason = "写入 SSH 通道失败".to_string();
                                break;
                            }
                        }
                        Some(TermCmd::Resize(c, r)) => {
                            let _ = channel.window_change(c as u32, r as u32, 0, 0).await;
                        }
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
                        Some(ChannelMsg::Data { data }) => {
                            let text = decode_os_bytes(&data);
                            on_event(TermStreamEvent::Data {
                                session_id: sid.clone(),
                                text,
                            });
                        }
                        Some(ChannelMsg::ExtendedData { data, .. }) => {
                            let text = decode_os_bytes(&data);
                            on_event(TermStreamEvent::Data {
                                session_id: sid.clone(),
                                text,
                            });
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
        on_event(TermStreamEvent::Closed {
            session_id: sid,
            reason,
        });
    });

    Ok(TermSessionInfo {
        session_id,
        protocol: "ssh".to_string(),
        title: format!("{username}@{host}:{port}"),
        sftp_supported: true,
        host_fingerprint,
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

    let session_id = next_session_id();
    let (cmd_tx, mut cmd_rx) = mpsc::unbounded_channel::<TermCmd>();

    if let Ok(mut m) = sessions_map().lock() {
        m.insert(
            session_id.clone(),
            TermSessionEntry {
                cmd_tx,
                ssh_handle: None,
            },
        );
    }

    let sid = session_id.clone();
    tokio::spawn(async move {
        let (mut rd, mut wr) = stream.into_split();
        let mut cur_cols = cols;
        let mut cur_rows = rows;
        let mut buf = [0u8; 4096];
        let mut parser = TelnetParser::new();
        let mut reason = "远端已断开 Telnet 连接".to_string();

        loop {
            tokio::select! {
                cmd = cmd_rx.recv() => {
                    match cmd {
                        Some(TermCmd::Write(bytes)) => {
                            let wire = encode_telnet_outbound(&bytes);
                            if wr.write_all(&wire).await.is_err() {
                                reason = "写入 Telnet 失败".to_string();
                                break;
                            }
                            let _ = wr.flush().await;
                        }
                        Some(TermCmd::Resize(c, r)) => {
                            cur_cols = c;
                            cur_rows = r;
                            let _ = wr.write_all(&build_telnet_naws(c, r)).await;
                        }
                        Some(TermCmd::Close) | None => {
                            let _ = wr.shutdown().await;
                            reason = "本地已断开 Telnet 连接".to_string();
                            break;
                        }
                    }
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
                                on_event(TermStreamEvent::Data {
                                    session_id: sid.clone(),
                                    text: decode_os_bytes(&display),
                                });
                            }
                        }
                    }
                }
            }
        }
        remove_session(&sid);
        on_event(TermStreamEvent::Closed {
            session_id: sid,
            reason,
        });
    });

    Ok(TermSessionInfo {
        session_id,
        protocol: "telnet".to_string(),
        title: format!("telnet://{host}:{port}"),
        sftp_supported: false,
        host_fingerprint: None,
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

        let mut port = serialport::new(&dev, baud)
            .timeout(Duration::from_millis(80))
            .open()
            .map_err(|e| format!("打开串口 {dev} ({baud} bps) 失败：{e}"))?;

        let session_id = next_session_id();
        let (cmd_tx, mut cmd_rx) = mpsc::unbounded_channel::<TermCmd>();
        if let Ok(mut m) = sessions_map().lock() {
            m.insert(
                session_id.clone(),
                TermSessionEntry {
                    cmd_tx,
                    ssh_handle: None,
                },
            );
        }

        let sid = session_id.clone();
        std::thread::spawn(move || {
            let mut buf = [0u8; 2048];
            let reason;
            loop {
                while let Ok(cmd) = cmd_rx.try_recv() {
                    match cmd {
                        TermCmd::Write(bytes) => {
                            if port.write_all(&bytes).is_err() {
                                remove_session(&sid);
                                on_event(TermStreamEvent::Closed {
                                    session_id: sid,
                                    reason: "写入串口失败".to_string(),
                                });
                                return;
                            }
                            let _ = port.flush();
                        }
                        TermCmd::Resize(_, _) => {}
                        TermCmd::Close => {
                            remove_session(&sid);
                            on_event(TermStreamEvent::Closed {
                                session_id: sid,
                                reason: "本地已关闭串口".to_string(),
                            });
                            return;
                        }
                    }
                }
                match port.read(&mut buf) {
                    Ok(n) if n > 0 => {
                        on_event(TermStreamEvent::Data {
                            session_id: sid.clone(),
                            text: decode_os_bytes(&buf[..n]),
                        });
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
            on_event(TermStreamEvent::Closed {
                session_id: sid,
                reason,
            });
        });

        Ok(TermSessionInfo {
            session_id,
            protocol: "serial".to_string(),
            title: format!("{dev} @ {baud}"),
            sftp_supported: false,
            host_fingerprint: None,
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
        if let Ok(mut m) = sessions_map().lock() {
            m.insert(
                session_id.clone(),
                TermSessionEntry {
                    cmd_tx,
                    ssh_handle: None,
                },
            );
        }

        // Writer + Resize loop
        let sid_wr = session_id.clone();
        std::thread::spawn(move || {
            while let Some(c) = cmd_rx.blocking_recv() {
                match c {
                    TermCmd::Write(bytes) => {
                        if writer.write_all(&bytes).is_err() {
                            break;
                        }
                        let _ = writer.flush();
                    }
                    TermCmd::Resize(cols, rows) => {
                        let _ = master.resize(PtySize {
                            rows,
                            cols,
                            pixel_width: 0,
                            pixel_height: 0,
                        });
                    }
                    TermCmd::Close => {
                        let _ = child.kill();
                        break;
                    }
                }
            }
            let _ = child.kill();
            remove_session(&sid_wr);
        });

        // Reader loop
        let sid_rd = session_id.clone();
        std::thread::spawn(move || {
            let mut buf = [0u8; 4096];
            loop {
                match reader.read(&mut buf) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => {
                        on_event(TermStreamEvent::Data {
                            session_id: sid_rd.clone(),
                            text: decode_os_bytes(&buf[..n]),
                        });
                    }
                }
            }
            remove_session(&sid_rd);
            on_event(TermStreamEvent::Closed {
                session_id: sid_rd,
                reason: "本地 Shell 进程已退出".to_string(),
            });
        });

        Ok(TermSessionInfo {
            session_id,
            protocol: "local".to_string(),
            title: format!("Local ({shell_cmd})"),
            sftp_supported: false,
            host_fingerprint: None,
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
        .send(TermCmd::Write(data.into_bytes()))
        .map_err(|_| "终端写入通道已关闭".to_string())
}

pub fn native_term_resize(session_id: String, cols: u16, rows: u16) -> Result<(), String> {
    let m = sessions_map()
        .lock()
        .map_err(|_| "终端会话锁异常".to_string())?;
    if let Some(entry) = m.get(&session_id) {
        let _ = entry.cmd_tx.send(TermCmd::Resize(cols.clamp(20, 400), rows.clamp(8, 200)));
    }
    Ok(())
}

pub fn native_term_close(session_id: String) -> Result<(), String> {
    let entry = sessions_map()
        .lock()
        .map_err(|_| "终端会话锁异常".to_string())?
        .remove(&session_id);
    if let Some(e) = entry {
        let _ = e.cmd_tx.send(TermCmd::Close);
    }
    Ok(())
}

// =============================================================================
// SFTP over Existing Live SSH Session
// =============================================================================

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
) -> Result<usize, String> {
    let bytes = content.into_bytes();
    let len = bytes.len();
    let sftp = open_sftp_on_session(&session_id).await?;
    sftp.write(path.trim().to_string(), &bytes)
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
    fn handles_telnet_iac_and_naws_negotiation() {
        let input = [IAC, DO, OPT_NAWS, IAC, WILL, OPT_ECHO, b'O', b'K', IAC, IAC];
        let (disp, reply) = process_telnet_bytes(&input, 120, 40);
        assert_eq!(disp, vec![b'O', b'K', IAC]);
        assert!(reply.starts_with(&[IAC, WILL, OPT_NAWS, IAC, SB, OPT_NAWS]));
        assert!(reply.ends_with(&[IAC, DO, OPT_ECHO]));

        // Verify stateful parser handles split IAC frames and TTYPE subnegotiation cleanly
        let mut p = TelnetParser::new();
        let (d1, r1) = p.feed(&[b'A', IAC, DO], 80, 24);
        assert_eq!(d1, b"A");
        assert!(r1.is_empty());
        let (d2, r2) = p.feed(&[OPT_TTYPE, IAC, SB, OPT_TTYPE, TTYPE_SEND, IAC, SE, b'B'], 80, 24);
        assert_eq!(d2, b"B");
        assert!(r2.starts_with(&[IAC, WILL, OPT_TTYPE, IAC, SB, OPT_TTYPE, TTYPE_IS]));

        // Verify outbound CR -> CRLF & IAC escaping
        assert_eq!(encode_telnet_outbound(b"show ver\r"), b"show ver\r\n");
        assert_eq!(encode_telnet_outbound(b"a\r\nb"), b"a\r\nb");
        assert_eq!(encode_telnet_outbound(&[IAC]), &[IAC, IAC]);
    }

    #[tokio::test]
    async fn runs_loopback_telnet_terminal_session_end_to_end() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        tokio::spawn(async move {
            if let Ok((mut s, _)) = listener.accept().await {
                let _ = s.write_all(&[IAC, DO, OPT_NAWS, b'H', b'i', b'\n']).await;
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
                username: None,
                password: None,
                private_key_pem: None,
                key_passphrase: None,
                serial_port: None,
                baud_rate: None,
                shell: None,
                cols: Some(80),
                rows: Some(24),
                timeout_ms: Some(3000),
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
        native_term_write(info.session_id.clone(), "ping\n".to_string()).unwrap();
        tokio::time::sleep(Duration::from_millis(80)).await;
        native_term_close(info.session_id).unwrap();

        let out = collected.lock().unwrap().clone();
        assert!(out.contains("Hi"), "expected Hi in output: {out:?}");
        assert!(out.contains("ping"), "expected echoed ping in output: {out:?}");
    }
}

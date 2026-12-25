//! Parallel Multi-Host SSH & Telnet Batch Execution Engine for Cutover Checkbooks
//! and Network Device Bulk Inspection.
//!
//! Security: All credentials live strictly in memory for the duration of the batch
//! call and are never written to disk or echoed into returned command logs.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use russh::ChannelMsg;
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::Semaphore;

use super::terminal::{
    connect_ssh_handle, encode_telnet_outbound, strip_ansi_codes, SshConnParams, TelnetParser,
    TermCharset, TerminalStreamCodec,
};
use super::validate_host;

static BATCH_CANCEL: AtomicBool = AtomicBool::new(false);

// =============================================================================
// Public Data Models
// =============================================================================

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BatchTargetInput {
    pub id: String,
    pub name: String,
    pub host: String,
    pub port: Option<u16>,
    /// `"ssh"` | `"telnet"` (default `"ssh"`)
    pub protocol: Option<String>,
    /// `"huawei"` | `"h3c"` | `"cisco"` | `"ruijie"` | `"juniper"` | `"linux"` | `"auto"`
    pub vendor: Option<String>,
    pub username: Option<String>,
    /// Per-host override; falls back to request default (in-memory only)
    pub password: Option<String>,
    pub private_key_pem: Option<String>,
    pub key_passphrase: Option<String>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BatchExecRequest {
    pub targets: Vec<BatchTargetInput>,
    pub commands: Vec<String>,
    pub default_username: Option<String>,
    /// In-memory only; never persisted
    pub default_password: Option<String>,
    pub default_private_key_pem: Option<String>,
    pub default_key_passphrase: Option<String>,
    /// Optional shared ProxyJump bastion for SSH targets
    pub jump_host: Option<String>,
    pub jump_port: Option<u16>,
    pub jump_username: Option<String>,
    pub jump_password: Option<String>,
    pub jump_private_key_pem: Option<String>,
    pub jump_key_passphrase: Option<String>,
    pub concurrency: Option<usize>,
    pub connect_timeout_ms: Option<u64>,
    pub command_timeout_ms: Option<u64>,
    /// Auto-send vendor disable-paging command (`screen-length 0 temporary` / `terminal length 0`)
    pub disable_paging: Option<bool>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BatchCommandOutput {
    pub command: String,
    pub output: String,
    pub duration_ms: u64,
    pub ok: bool,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BatchHostResult {
    pub target_id: String,
    pub name: String,
    pub host: String,
    pub port: u16,
    pub protocol: String,
    pub vendor: String,
    pub ok: bool,
    pub duration_ms: u64,
    pub error: Option<String>,
    pub commands: Vec<BatchCommandOutput>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BatchExecSummary {
    pub total_hosts: usize,
    pub succeeded_hosts: usize,
    pub failed_hosts: usize,
    pub cancelled: bool,
    pub total_duration_ms: u64,
    pub results: Vec<BatchHostResult>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase", tag = "event", content = "data")]
pub enum BatchExecEvent {
    #[serde(rename_all = "camelCase")]
    Started {
        total_hosts: usize,
        total_commands: usize,
    },
    #[serde(rename_all = "camelCase")]
    HostStarted {
        target_id: String,
        name: String,
        host: String,
    },
    #[serde(rename_all = "camelCase")]
    HostDone { result: BatchHostResult },
    #[serde(rename_all = "camelCase")]
    Finished { summary: BatchExecSummary },
}

// =============================================================================
// Vendor Helpers & Output Cleaners
// =============================================================================

pub fn disable_paging_command(vendor: &str) -> Option<&'static str> {
    match vendor.trim().to_ascii_lowercase().as_str() {
        "huawei" | "h3c" | "vrp" | "comware" => Some("screen-length 0 temporary"),
        "cisco" | "ruijie" | "ios" | "nxos" => Some("terminal length 0"),
        "juniper" | "junos" => Some("set cli screen-length 0"),
        _ => None,
    }
}

fn contains_more_pager(chunk: &str) -> bool {
    let low = chunk.to_ascii_lowercase();
    low.contains("---- more ----")
        || low.contains("--more--")
        || low.contains("-- more --")
        || low.contains("---(more")
}

pub fn clean_device_output(raw: &str, sent_cmd: &str) -> String {
    let stripped = strip_ansi_codes(raw).replace('\r', "");
    let mut lines: Vec<&str> = stripped.lines().collect();

    // Trim leading echoed command line if device echoed it verbatim
    if let Some(first) = lines.first() {
        let f = first.trim();
        let c = sent_cmd.trim();
        if !c.is_empty() && (f == c || f.ends_with(c)) {
            lines.remove(0);
        }
    }

    // Remove residual paging marker lines
    lines.retain(|l| {
        let low = l.trim().to_ascii_lowercase();
        !(low == "---- more ----" || low == "--more--" || low == "-- more --")
    });

    // Drop trailing blank lines
    while lines.last().is_some_and(|l| l.trim().is_empty()) {
        lines.pop();
    }

    lines.join("\n")
}

// =============================================================================
// SSH Exec (Linux) & Interactive SSH Shell (Network Switches)
// =============================================================================

async fn run_ssh_target(
    target: &BatchTargetInput,
    req: &BatchExecRequest,
    commands: &[String],
    connect_timeout: Duration,
    cmd_timeout: Duration,
) -> BatchHostResult {
    let started = Instant::now();
    let vendor = target
        .vendor
        .as_deref()
        .unwrap_or("auto")
        .trim()
        .to_ascii_lowercase();
    let port = target.port.unwrap_or(22);

    let host = match validate_host(&target.host) {
        Ok(h) => h,
        Err(e) => {
            return BatchHostResult {
                target_id: target.id.clone(),
                name: target.name.clone(),
                host: target.host.clone(),
                port,
                protocol: "ssh".into(),
                vendor,
                ok: false,
                duration_ms: started.elapsed().as_millis() as u64,
                error: Some(e),
                commands: Vec::new(),
            };
        }
    };

    let username = target
        .username
        .as_deref()
        .or(req.default_username.as_deref())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("")
        .to_string();
    if username.is_empty() {
        return BatchHostResult {
            target_id: target.id.clone(),
            name: target.name.clone(),
            host,
            port,
            protocol: "ssh".into(),
            vendor,
            ok: false,
            duration_ms: started.elapsed().as_millis() as u64,
            error: Some("SSH 用户名不能为空".into()),
            commands: Vec::new(),
        };
    }

    let password = target
        .password
        .clone()
        .filter(|s| !s.is_empty())
        .or_else(|| req.default_password.clone().filter(|s| !s.is_empty()));
    let private_key_pem = target
        .private_key_pem
        .clone()
        .filter(|s| !s.trim().is_empty())
        .or_else(|| req.default_private_key_pem.clone().filter(|s| !s.trim().is_empty()));
    let key_passphrase = target
        .key_passphrase
        .clone()
        .filter(|s| !s.is_empty())
        .or_else(|| req.default_key_passphrase.clone().filter(|s| !s.is_empty()));

    let connected = match connect_ssh_handle(&SshConnParams {
        host: host.clone(),
        port,
        username,
        password,
        private_key_pem,
        key_passphrase,
        timeout: connect_timeout,
        keepalive_sec: 0,
        known_fingerprint: None,
        trust_new_host: Some(true),
        jump_host: req.jump_host.clone(),
        jump_port: req.jump_port,
        jump_username: req.jump_username.clone(),
        jump_password: req.jump_password.clone(),
        jump_private_key_pem: req.jump_private_key_pem.clone(),
        jump_key_passphrase: req.jump_key_passphrase.clone(),
    })
    .await
    {
        Ok(c) => c,
        Err(e) => {
            return BatchHostResult {
                target_id: target.id.clone(),
                name: target.name.clone(),
                host,
                port,
                protocol: "ssh".into(),
                vendor,
                ok: false,
                duration_ms: started.elapsed().as_millis() as u64,
                error: Some(e),
                commands: Vec::new(),
            };
        }
    };

    let _keep_jump = connected.jump_handle;
    let handle = connected.handle;

    // Linux targets use non-interactive SSH exec channels (clean, deterministic exit code).
    if vendor == "linux" {
        let mut cmd_results = Vec::with_capacity(commands.len());
        let mut all_ok = true;
        for cmd in commands {
            if BATCH_CANCEL.load(Ordering::Relaxed) {
                break;
            }
            let cs = Instant::now();
            let res = run_single_ssh_exec(&handle, cmd, cmd_timeout).await;
            match res {
                Ok(out) => cmd_results.push(BatchCommandOutput {
                    command: cmd.clone(),
                    output: out,
                    duration_ms: cs.elapsed().as_millis() as u64,
                    ok: true,
                    error: None,
                }),
                Err(err) => {
                    all_ok = false;
                    cmd_results.push(BatchCommandOutput {
                        command: cmd.clone(),
                        output: String::new(),
                        duration_ms: cs.elapsed().as_millis() as u64,
                        ok: false,
                        error: Some(err),
                    });
                }
            }
        }
        return BatchHostResult {
            target_id: target.id.clone(),
            name: target.name.clone(),
            host,
            port,
            protocol: "ssh".into(),
            vendor,
            ok: all_ok && !cmd_results.is_empty(),
            duration_ms: started.elapsed().as_millis() as u64,
            error: if all_ok { None } else { Some("部分命令执行失败".into()) },
            commands: cmd_results,
        };
    }

    // Network switch / router targets use interactive PTY shell with auto pagination disable
    let mut channel = match handle.channel_open_session().await {
        Ok(ch) => ch,
        Err(e) => {
            return BatchHostResult {
                target_id: target.id.clone(),
                name: target.name.clone(),
                host,
                port,
                protocol: "ssh".into(),
                vendor,
                ok: false,
                duration_ms: started.elapsed().as_millis() as u64,
                error: Some(format!("打开 SSH 会话通道失败：{e}")),
                commands: Vec::new(),
            };
        }
    };

    if let Err(e) = channel
        .request_pty(false, "vt100", 200, 48, 0, 0, &[])
        .await
    {
        return BatchHostResult {
            target_id: target.id.clone(),
            name: target.name.clone(),
            host,
            port,
            protocol: "ssh".into(),
            vendor,
            ok: false,
            duration_ms: started.elapsed().as_millis() as u64,
            error: Some(format!("申请 PTY 失败：{e}")),
            commands: Vec::new(),
        };
    }
    if let Err(e) = channel.request_shell(false).await {
        return BatchHostResult {
            target_id: target.id.clone(),
            name: target.name.clone(),
            host,
            port,
            protocol: "ssh".into(),
            vendor,
            ok: false,
            duration_ms: started.elapsed().as_millis() as u64,
            error: Some(format!("启动交互 Shell 失败：{e}")),
            commands: Vec::new(),
        };
    }

    let mut codec = TerminalStreamCodec::new(TermCharset::Auto);
    // Drain initial MOTD / login banner
    let _ = drain_ssh_shell_until_quiet(
        &mut channel,
        &mut codec,
        Duration::from_millis(2200),
        Duration::from_millis(450),
    )
    .await;

    // Optional disable-paging command
    if req.disable_paging.unwrap_or(true) {
        if let Some(dp_cmd) = disable_paging_command(&vendor) {
            let line = format!("{dp_cmd}\n");
            let _ = channel.data(line.as_bytes()).await;
            let _ = drain_ssh_shell_until_quiet(
                &mut channel,
                &mut codec,
                Duration::from_millis(1800),
                Duration::from_millis(350),
            )
            .await;
        }
    }

    let mut cmd_results = Vec::with_capacity(commands.len());
    let mut all_ok = true;

    for cmd in commands {
        if BATCH_CANCEL.load(Ordering::Relaxed) {
            break;
        }
        let cs = Instant::now();
        let wire = format!("{cmd}\n");
        if let Err(e) = channel.data(wire.as_bytes()).await {
            all_ok = false;
            cmd_results.push(BatchCommandOutput {
                command: cmd.clone(),
                output: String::new(),
                duration_ms: cs.elapsed().as_millis() as u64,
                ok: false,
                error: Some(format!("写入命令失败：{e}")),
            });
            break;
        }
        let raw_out = drain_ssh_shell_until_quiet(
            &mut channel,
            &mut codec,
            cmd_timeout,
            Duration::from_millis(600),
        )
        .await;
        let cleaned = clean_device_output(&raw_out, cmd);
        cmd_results.push(BatchCommandOutput {
            command: cmd.clone(),
            output: cleaned,
            duration_ms: cs.elapsed().as_millis() as u64,
            ok: true,
            error: None,
        });
    }

    let _ = channel.eof().await;
    let _ = channel.close().await;

    BatchHostResult {
        target_id: target.id.clone(),
        name: target.name.clone(),
        host,
        port,
        protocol: "ssh".into(),
        vendor,
        ok: all_ok,
        duration_ms: started.elapsed().as_millis() as u64,
        error: None,
        commands: cmd_results,
    }
}

async fn run_single_ssh_exec(
    handle: &russh::client::Handle<super::terminal::SshClientHandler>,
    cmd: &str,
    timeout: Duration,
) -> Result<String, String> {
    let mut ch = handle
        .channel_open_session()
        .await
        .map_err(|e| format!("打开 exec 通道失败：{e}"))?;
    ch.exec(true, cmd)
        .await
        .map_err(|e| format!("下发远端命令失败：{e}"))?;

    let mut codec = TerminalStreamCodec::new(TermCharset::Auto);
    let mut out = String::new();
    let deadline = Instant::now() + timeout;

    loop {
        if BATCH_CANCEL.load(Ordering::Relaxed) {
            let _ = ch.close().await;
            return Err("用户已取消执行".to_string());
        }
        let rem = deadline.saturating_duration_since(Instant::now());
        if rem.is_zero() {
            let _ = ch.close().await;
            return Err(format!("命令执行超时（>{}s）", timeout.as_secs()));
        }
        match tokio::time::timeout(rem, ch.wait()).await {
            Ok(Some(ChannelMsg::Data { data }))
            | Ok(Some(ChannelMsg::ExtendedData { data, .. })) => {
                if out.len() < 1_048_576 {
                    out.push_str(&codec.decode(&data));
                }
            }
            Ok(Some(ChannelMsg::Eof)) | Ok(Some(ChannelMsg::Close)) | Ok(None) => break,
            Ok(_) => {}
            Err(_) => {
                let _ = ch.close().await;
                return Err(format!("命令执行超时（>{}s）", timeout.as_secs()));
            }
        }
    }

    Ok(strip_ansi_codes(&out).replace('\r', "").trim_end().to_string())
}

async fn drain_ssh_shell_until_quiet(
    channel: &mut russh::Channel<russh::client::Msg>,
    codec: &mut TerminalStreamCodec,
    max_wait: Duration,
    quiet_gap: Duration,
) -> String {
    let mut acc = String::new();
    let deadline = Instant::now() + max_wait;
    let mut got_any = false;
    let mut more_presses = 0u8;

    loop {
        if BATCH_CANCEL.load(Ordering::Relaxed) {
            break;
        }
        let rem = deadline.saturating_duration_since(Instant::now());
        if rem.is_zero() {
            break;
        }
        let step = if got_any {
            rem.min(quiet_gap)
        } else {
            rem.min(Duration::from_millis(1400))
        };
        match tokio::time::timeout(step, channel.wait()).await {
            Ok(Some(ChannelMsg::Data { data }))
            | Ok(Some(ChannelMsg::ExtendedData { data, .. })) => {
                got_any = true;
                let text = codec.decode(&data);
                if contains_more_pager(&text) && more_presses < 60 {
                    more_presses += 1;
                    let _ = channel.data(&b" "[..]).await;
                }
                if acc.len() < 1_048_576 {
                    acc.push_str(&text);
                }
            }
            Ok(Some(ChannelMsg::Eof)) | Ok(Some(ChannelMsg::Close)) | Ok(None) => break,
            Ok(_) => {}
            Err(_) => {
                // Quiet timeout reached — device finished printing prompt
                break;
            }
        }
    }
    acc
}

// =============================================================================
// Telnet Target Runner (RFC 854 + OOB Inline + Auto Login + Auto Paging)
// =============================================================================

async fn run_telnet_target(
    target: &BatchTargetInput,
    req: &BatchExecRequest,
    commands: &[String],
    connect_timeout: Duration,
    cmd_timeout: Duration,
) -> BatchHostResult {
    let started = Instant::now();
    let vendor = target
        .vendor
        .as_deref()
        .unwrap_or("auto")
        .trim()
        .to_ascii_lowercase();
    let port = target.port.unwrap_or(23);

    let host = match validate_host(&target.host) {
        Ok(h) => h,
        Err(e) => {
            return BatchHostResult {
                target_id: target.id.clone(),
                name: target.name.clone(),
                host: target.host.clone(),
                port,
                protocol: "telnet".into(),
                vendor,
                ok: false,
                duration_ms: started.elapsed().as_millis() as u64,
                error: Some(e),
                commands: Vec::new(),
            };
        }
    };

    let addr = if host.contains(':') && !host.starts_with('[') {
        format!("[{host}]:{port}")
    } else {
        format!("{host}:{port}")
    };

    let mut stream = match tokio::time::timeout(connect_timeout, TcpStream::connect(&addr)).await {
        Ok(Ok(s)) => s,
        Ok(Err(e)) => {
            return BatchHostResult {
                target_id: target.id.clone(),
                name: target.name.clone(),
                host,
                port,
                protocol: "telnet".into(),
                vendor,
                ok: false,
                duration_ms: started.elapsed().as_millis() as u64,
                error: Some(format!("连接 Telnet 失败：{e}")),
                commands: Vec::new(),
            };
        }
        Err(_) => {
            let err_msg = format!("连接 Telnet {host}:{port} 超时");
            return BatchHostResult {
                target_id: target.id.clone(),
                name: target.name.clone(),
                host,
                port,
                protocol: "telnet".into(),
                vendor,
                ok: false,
                duration_ms: started.elapsed().as_millis() as u64,
                error: Some(err_msg),
                commands: Vec::new(),
            };
        }
    };

    let _ = stream.set_nodelay(true);
    let _ = socket2::SockRef::from(&stream).set_out_of_band_inline(true);

    let mut parser = TelnetParser::new();
    let mut codec = TerminalStreamCodec::new(TermCharset::Auto);
    let username = target
        .username
        .as_deref()
        .or(req.default_username.as_deref())
        .map(str::trim)
        .unwrap_or("");
    let password = target
        .password
        .as_deref()
        .filter(|s| !s.is_empty())
        .or_else(|| req.default_password.as_deref().filter(|s| !s.is_empty()));

    // Login prompt handshake (up to 3 steps: username -> password -> shell prompt)
    let mut sent_user = false;
    let mut sent_pass = false;
    for _ in 0..4 {
        let banner = drain_telnet_until_quiet(
            &mut stream,
            &mut parser,
            &mut codec,
            Duration::from_millis(2200),
            Duration::from_millis(400),
        )
        .await;
        let low = strip_ansi_codes(&banner).to_ascii_lowercase();
        if !sent_user
            && !username.is_empty()
            && (low.contains("login:") || low.contains("username:") || low.contains("user:"))
        {
            sent_user = true;
            let wire = encode_telnet_outbound(format!("{username}\r\n").as_bytes());
            let _ = stream.write_all(&wire).await;
            continue;
        }
        if !sent_pass && password.is_some() && low.contains("password:") {
            sent_pass = true;
            let pw = password.unwrap_or("");
            let wire = encode_telnet_outbound(format!("{pw}\r\n").as_bytes());
            let _ = stream.write_all(&wire).await;
            continue;
        }
        break;
    }

    if req.disable_paging.unwrap_or(true) {
        if let Some(dp_cmd) = disable_paging_command(&vendor) {
            let wire = encode_telnet_outbound(format!("{dp_cmd}\r\n").as_bytes());
            let _ = stream.write_all(&wire).await;
            let _ = drain_telnet_until_quiet(
                &mut stream,
                &mut parser,
                &mut codec,
                Duration::from_millis(1600),
                Duration::from_millis(350),
            )
            .await;
        }
    }

    let mut cmd_results = Vec::with_capacity(commands.len());
    let mut all_ok = true;

    for cmd in commands {
        if BATCH_CANCEL.load(Ordering::Relaxed) {
            break;
        }
        let cs = Instant::now();
        let wire = encode_telnet_outbound(format!("{cmd}\r\n").as_bytes());
        if let Err(e) = stream.write_all(&wire).await {
            all_ok = false;
            cmd_results.push(BatchCommandOutput {
                command: cmd.clone(),
                output: String::new(),
                duration_ms: cs.elapsed().as_millis() as u64,
                ok: false,
                error: Some(format!("发送命令失败：{e}")),
            });
            break;
        }
        let raw_out = drain_telnet_until_quiet(
            &mut stream,
            &mut parser,
            &mut codec,
            cmd_timeout,
            Duration::from_millis(600),
        )
        .await;
        cmd_results.push(BatchCommandOutput {
            command: cmd.clone(),
            output: clean_device_output(&raw_out, cmd),
            duration_ms: cs.elapsed().as_millis() as u64,
            ok: true,
            error: None,
        });
    }

    BatchHostResult {
        target_id: target.id.clone(),
        name: target.name.clone(),
        host,
        port,
        protocol: "telnet".into(),
        vendor,
        ok: all_ok,
        duration_ms: started.elapsed().as_millis() as u64,
        error: None,
        commands: cmd_results,
    }
}

async fn drain_telnet_until_quiet(
    stream: &mut TcpStream,
    parser: &mut TelnetParser,
    codec: &mut TerminalStreamCodec,
    max_wait: Duration,
    quiet_gap: Duration,
) -> String {
    let mut acc = String::new();
    let mut buf = [0u8; 4096];
    let deadline = Instant::now() + max_wait;
    let mut got_any = false;
    let mut more_presses = 0u8;

    loop {
        if BATCH_CANCEL.load(Ordering::Relaxed) {
            break;
        }
        let rem = deadline.saturating_duration_since(Instant::now());
        if rem.is_zero() {
            break;
        }
        let step = if got_any {
            rem.min(quiet_gap)
        } else {
            rem.min(Duration::from_millis(1400))
        };
        match tokio::time::timeout(step, stream.read(&mut buf)).await {
            Ok(Ok(0)) | Ok(Err(_)) => break,
            Ok(Ok(n)) => {
                got_any = true;
                let (clean_bytes, reply) = parser.feed(&buf[..n], 200, 48);
                if !reply.is_empty() {
                    let _ = stream.write_all(&reply).await;
                }
                let text = codec.decode(&clean_bytes);
                if contains_more_pager(&text) && more_presses < 60 {
                    more_presses += 1;
                    let _ = stream.write_all(b" ").await;
                }
                if acc.len() < 1_048_576 {
                    acc.push_str(&text);
                }
            }
            Err(_) => break,
        }
    }
    acc
}

// =============================================================================
// Public Entrypoints
// =============================================================================

pub fn native_batch_cancel() {
    BATCH_CANCEL.store(true, Ordering::SeqCst);
}

pub async fn native_batch_exec_stream<F>(
    req: BatchExecRequest,
    on_event: F,
) -> Result<BatchExecSummary, String>
where
    F: Fn(BatchExecEvent) + Send + Sync + 'static,
{
    if req.targets.is_empty() {
        return Err("请至少选择一台目标设备".to_string());
    }
    if req.targets.len() > 64 {
        return Err("单次并发批量任务最多支持 64 台设备，请分批执行".to_string());
    }
    let commands: Vec<String> = req
        .commands
        .iter()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .collect();
    if commands.is_empty() {
        return Err("请至少输入一条巡检或执行命令".to_string());
    }

    BATCH_CANCEL.store(false, Ordering::SeqCst);
    let total_started = Instant::now();
    let concurrency = req.concurrency.unwrap_or(4).clamp(1, 12);
    let connect_timeout = Duration::from_millis(req.connect_timeout_ms.unwrap_or(8_000).clamp(2000, 30_000));
    let cmd_timeout = Duration::from_millis(req.command_timeout_ms.unwrap_or(10_000).clamp(2000, 60_000));

    let on_event: Arc<dyn Fn(BatchExecEvent) + Send + Sync> = Arc::new(on_event);
    on_event(BatchExecEvent::Started {
        total_hosts: req.targets.len(),
        total_commands: commands.len(),
    });

    let sem = Arc::new(Semaphore::new(concurrency));
    let req_arc = Arc::new(req);
    let cmds_arc = Arc::new(commands);
    let mut handles = Vec::with_capacity(req_arc.targets.len());

    for (idx, target) in req_arc.targets.iter().cloned().enumerate() {
        let permit_sem = Arc::clone(&sem);
        let req_ref = Arc::clone(&req_arc);
        let cmds_ref = Arc::clone(&cmds_arc);
        let ev_cb = Arc::clone(&on_event);
        handles.push(tokio::spawn(async move {
            let Ok(_permit) = permit_sem.acquire_owned().await else {
                return (
                    idx,
                    BatchHostResult {
                        target_id: target.id,
                        name: target.name,
                        host: target.host,
                        port: target.port.unwrap_or(22),
                        protocol: target.protocol.unwrap_or_else(|| "ssh".into()),
                        vendor: target.vendor.unwrap_or_else(|| "auto".into()),
                        ok: false,
                        duration_ms: 0,
                        error: Some("并发调度异常".into()),
                        commands: Vec::new(),
                    },
                );
            };
            if BATCH_CANCEL.load(Ordering::Relaxed) {
                let res = BatchHostResult {
                    target_id: target.id,
                    name: target.name,
                    host: target.host,
                    port: target.port.unwrap_or(22),
                    protocol: target.protocol.unwrap_or_else(|| "ssh".into()),
                    vendor: target.vendor.unwrap_or_else(|| "auto".into()),
                    ok: false,
                    duration_ms: 0,
                    error: Some("任务已取消".into()),
                    commands: Vec::new(),
                };
                ev_cb(BatchExecEvent::HostDone {
                    result: res.clone(),
                });
                return (idx, res);
            }

            ev_cb(BatchExecEvent::HostStarted {
                target_id: target.id.clone(),
                name: target.name.clone(),
                host: target.host.clone(),
            });

            let proto = target
                .protocol
                .as_deref()
                .unwrap_or("ssh")
                .trim()
                .to_ascii_lowercase();
            let res = if proto == "telnet" {
                run_telnet_target(&target, &req_ref, &cmds_ref, connect_timeout, cmd_timeout).await
            } else {
                run_ssh_target(&target, &req_ref, &cmds_ref, connect_timeout, cmd_timeout).await
            };
            ev_cb(BatchExecEvent::HostDone {
                result: res.clone(),
            });
            (idx, res)
        }));
    }

    let mut indexed_results = Vec::with_capacity(handles.len());
    for h in handles {
        if let Ok(item) = h.await {
            indexed_results.push(item);
        }
    }
    indexed_results.sort_by_key(|(idx, _)| *idx);
    let results: Vec<BatchHostResult> = indexed_results.into_iter().map(|(_, r)| r).collect();
    let succeeded_hosts = results.iter().filter(|r| r.ok).count();
    let failed_hosts = results.len().saturating_sub(succeeded_hosts);

    let summary = BatchExecSummary {
        total_hosts: results.len(),
        succeeded_hosts,
        failed_hosts,
        cancelled: BATCH_CANCEL.load(Ordering::Relaxed),
        total_duration_ms: total_started.elapsed().as_millis() as u64,
        results,
    };
    on_event(BatchExecEvent::Finished {
        summary: summary.clone(),
    });
    Ok(summary)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maps_vendor_disable_paging_commands() {
        assert_eq!(disable_paging_command("huawei"), Some("screen-length 0 temporary"));
        assert_eq!(disable_paging_command("H3C"), Some("screen-length 0 temporary"));
        assert_eq!(disable_paging_command("cisco"), Some("terminal length 0"));
        assert_eq!(disable_paging_command("ruijie"), Some("terminal length 0"));
        assert_eq!(disable_paging_command("juniper"), Some("set cli screen-length 0"));
        assert_eq!(disable_paging_command("linux"), None);
    }

    #[test]
    fn cleans_ansi_echo_and_more_markers_from_device_output() {
        let raw = "display bgp peer\r\n\x1b[32mPeer 10.0.0.2 Established\x1b[0m\r\n---- More ----\r\nPeer 10.0.0.3 Established\r\n\r\n";
        let cleaned = clean_device_output(raw, "display bgp peer");
        assert_eq!(
            cleaned,
            "Peer 10.0.0.2 Established\nPeer 10.0.0.3 Established"
        );
    }
}

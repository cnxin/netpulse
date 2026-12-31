use std::sync::atomic::{AtomicBool, Ordering};
use netpulse_core::clock::{self, NtpProbeResult};
use netpulse_core::log_reader::{
    self, LogConvertRequest, LogConvertResult, LogExportRequest, LogExportResult, LogFileMeta,
    LogFilterRequest, LogFilterResult, LogHexSlice, LogLinesPage, RecentLogFileEntry,
    TextFileContent, TextWriteRequest, TextWriteResult,
};
use netpulse_core::plugins::{
    self, InstalledPlugin, PluginEntryBundle, RemoteRegistryCatalog,
};
use netpulse_core::vault::{self, VaultEntry, VaultEntrySummary, VaultStatus};
use netpulse_core::net::{
    batch_ops::{self, BatchExecEvent, BatchExecRequest, BatchExecSummary},
    bench::{
        self, BenchRunRequest, BenchServerStatus, BenchStreamEvent, BenchSummary,
        Iperf3CheckResult, Iperf3ServerStatus, NdrRunRequest, NdrStreamEvent, NdrSummary,
    },
    capture::{self, ActiveConnectionRow, CapturePollResult, CaptureStatus},
    discovery::{self, DiscoveryResult, RogueDhcpResult},
    file_server::{self, FileServerStatus},
    http_proxy::{self, NativeHttpRequest, NativeHttpResponse},
    http_timing::{self, HttpTimingResult},
    icp::{self, IcpLookupRequest, IcpRecord},
    ip_matrix::{self, IpMatrixEvent, IpMatrixResult},
    monitor::{self, MonitorSampleResult, MonitorTargetInput, WebhookAlertRequest, WebhookAlertResult},
    mtr::{self, MtrFinalResult, MtrRunRequest, MtrStreamEvent},
    ping::{self, PingResult, TcpingResult, TraceStreamEvent, TracerouteResult},
    proxy_check::{self, ProxyTestRequest, ProxyTestResult},
    routes_ports::{self, RoutesAndPortsResult},
    scanner::{self, LanScanResult, PortScanResult},
    shark::{
        self, SharkEnvInfo, SharkFollowStreamResult, SharkImportResult, SharkInjectResult,
        SharkInterface, SharkLocalStartRequest, SharkPacketDetail, SharkReplayRequest,
        SharkSaveResult, SharkSendPacketRequest, SharkSshStartRequest, SharkStreamEvent,
    },
    snmp::{self, SnmpDeviceSummary, SnmpQueryResult, SnmpTargetConfig},
    socket_debug::{self, SocketExchangeRequest, SocketExchangeResult},
    sysinfo::{self, ApplyIpProfileRequest, ApplyIpProfileResult, SystemNetInfo},
    syslog::{self, SyslogPollResult, SyslogStatus},
    terminal::{
        self, LinuxStatsSnapshot, SerialPortRow, SftpDownloadResult, SftpFileEntry, SshConfigHost,
        SshTunnelInfo, SshTunnelStartRequest, TermAttachResult, TermOpenRequest, TermSessionInfo,
        TermSessionSummary, TermStreamEvent,
    },
    tls_cert::{self, TlsInspectResult},
    topology::{
        self, TopologyDiscoveryResult, TopologyProgressEvent, TopologySnmpRequest,
        TopologySshRequest,
    },
    twamp::{self, TwampProbeSummary, TwampReflectorStatus, TwampStreamEvent},
    wifi::{self, WifiAnalysisResult},
    wol_pmtud::{self, PmtudResult, WolResult},
};
use netpulse_core::updater::{
    self, ApplyResult, DownloadProgressEvent, UpdateAsset, UpdateCheckInfo, VerifiedDownload,
};
use serde::Serialize;
use tauri::ipc::Channel;
use tauri::Manager;
#[cfg(not(any(target_os = "android", target_os = "ios")))]
use tauri::{
    menu::{Menu, MenuItem},
    tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent},
    Emitter, UserAttentionType, WebviewUrl, WebviewWindowBuilder, WindowEvent,
};

static CLOSE_TO_TRAY: AtomicBool = AtomicBool::new(false);
static FORCE_QUIT: AtomicBool = AtomicBool::new(false);
#[cfg(not(any(target_os = "android", target_os = "ios")))]
static TERM_WIN_SEQ: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

#[cfg(not(any(target_os = "android", target_os = "ios")))]
struct TrayUiState {
    status_item: MenuItem<tauri::Wry>,
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn show_and_focus_main_window(app: &tauri::AppHandle) {
    if let Some(win) = app.get_webview_window("main") {
        let _ = win.unminimize();
        let _ = win.show();
        let _ = win.set_focus();
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RuntimeInfo {
    pub app_version: String,
    pub os: String,
    pub arch: String,
    pub is_native: bool,
    pub updater_cache_dir: String,
}

#[tauri::command]
fn get_runtime_info() -> RuntimeInfo {
    RuntimeInfo {
        app_version: env!("CARGO_PKG_VERSION").to_string(),
        os: std::env::consts::OS.to_string(),
        arch: std::env::consts::ARCH.to_string(),
        is_native: true,
        updater_cache_dir: updater::resolve_updates_dir()
            .map(|p| p.display().to_string())
            .unwrap_or_default(),
    }
}

#[tauri::command]
async fn native_ntp_probe(
    server: Option<String>,
    timeout_ms: Option<u64>,
) -> Result<NtpProbeResult, String> {
    clock::native_ntp_probe(server, timeout_ms).await
}

#[tauri::command]
async fn native_icp_lookup(req: IcpLookupRequest) -> Result<IcpRecord, String> {
    icp::native_icp_lookup(req).await
}

#[tauri::command]
async fn native_snmp_get(
    cfg: SnmpTargetConfig,
    oids: Vec<String>,
) -> Result<SnmpQueryResult, String> {
    snmp::native_snmp_get(cfg, oids).await
}

#[tauri::command]
async fn native_snmp_walk(
    cfg: SnmpTargetConfig,
    root_oid: String,
    max_rows: Option<usize>,
) -> Result<SnmpQueryResult, String> {
    snmp::native_snmp_walk(cfg, root_oid, max_rows).await
}

#[tauri::command]
async fn native_snmp_summary(cfg: SnmpTargetConfig) -> Result<SnmpDeviceSummary, String> {
    snmp::native_snmp_summary(cfg).await
}

#[tauri::command]
async fn native_topology_discover_snmp(
    req: TopologySnmpRequest,
    on_event: Channel<TopologyProgressEvent>,
) -> Result<TopologyDiscoveryResult, String> {
    topology::native_topology_discover_snmp(req, move |ev| {
        let _ = on_event.send(ev);
    })
    .await
}

#[tauri::command]
async fn native_topology_discover_ssh(
    req: TopologySshRequest,
    on_event: Channel<TopologyProgressEvent>,
) -> Result<TopologyDiscoveryResult, String> {
    topology::native_topology_discover_ssh(req, move |ev| {
        let _ = on_event.send(ev);
    })
    .await
}

#[tauri::command]
fn native_topology_cancel() {
    topology::native_topology_cancel();
}

#[tauri::command]
async fn native_bench_server_start(
    port: Option<u16>,
    token: Option<String>,
) -> Result<BenchServerStatus, String> {
    bench::native_bench_server_start(port, token).await
}

#[tauri::command]
fn native_bench_server_stop() -> Result<BenchServerStatus, String> {
    bench::native_bench_server_stop()
}

#[tauri::command]
fn native_bench_server_status() -> Result<BenchServerStatus, String> {
    bench::native_bench_server_status()
}

#[tauri::command]
fn native_bench_cancel() {
    bench::native_bench_cancel();
}

#[tauri::command]
async fn native_bench_run_stream(
    req: BenchRunRequest,
    on_event: Channel<BenchStreamEvent>,
) -> Result<BenchSummary, String> {
    bench::native_bench_run_stream(req, move |ev| {
        let _ = on_event.send(ev);
    })
    .await
}

#[tauri::command]
async fn native_bench_iperf3_check(custom_path: Option<String>) -> Iperf3CheckResult {
    bench::native_bench_iperf3_check(custom_path).await
}

#[tauri::command]
fn native_bench_iperf3_open_dir() -> Result<String, String> {
    bench::native_bench_iperf3_open_dir()
}

#[tauri::command]
async fn native_bench_iperf3_install(
    proxy_mode: Option<String>,
    proxy_url: Option<String>,
    mirror_prefix: Option<String>,
    on_event: Channel<DownloadProgressEvent>,
) -> Result<Iperf3CheckResult, String> {
    bench::native_bench_iperf3_install(proxy_mode, proxy_url, mirror_prefix, move |ev| {
        let _ = on_event.send(ev);
    })
    .await
}

#[tauri::command]
async fn native_bench_iperf3_run(req: BenchRunRequest) -> Result<BenchSummary, String> {
    bench::native_bench_iperf3_run(req).await
}

#[tauri::command]
async fn native_bench_iperf3_run_stream(
    req: BenchRunRequest,
    on_event: Channel<BenchStreamEvent>,
) -> Result<BenchSummary, String> {
    bench::native_bench_iperf3_run_stream(req, move |ev| {
        let _ = on_event.send(ev);
    })
    .await
}

#[tauri::command]
fn native_bench_iperf3_server_start(
    port: Option<u16>,
    custom_path: Option<String>,
) -> Result<Iperf3ServerStatus, String> {
    bench::native_bench_iperf3_server_start(port, custom_path)
}

#[tauri::command]
fn native_bench_iperf3_server_stop() -> Result<Iperf3ServerStatus, String> {
    bench::native_bench_iperf3_server_stop()
}

#[tauri::command]
fn native_bench_iperf3_server_status() -> Result<Iperf3ServerStatus, String> {
    bench::native_bench_iperf3_server_status()
}

#[tauri::command]
async fn native_bench_ndr_stream(
    req: NdrRunRequest,
    on_event: Channel<NdrStreamEvent>,
) -> Result<NdrSummary, String> {
    bench::native_bench_ndr_stream(req, move |ev| {
        let _ = on_event.send(ev);
    })
    .await
}

#[tauri::command]
async fn native_capture_start(
    port: Option<u16>,
    allow_lan: Option<bool>,
) -> Result<CaptureStatus, String> {
    capture::native_capture_start(port, allow_lan).await
}

#[tauri::command]
fn native_capture_stop() -> Result<CaptureStatus, String> {
    capture::native_capture_stop()
}

#[tauri::command]
fn native_capture_clear() -> Result<CaptureStatus, String> {
    capture::native_capture_clear()
}

#[tauri::command]
fn native_capture_poll(since_id: Option<u64>) -> Result<CapturePollResult, String> {
    capture::native_capture_poll(since_id)
}

#[tauri::command]
fn native_capture_export_har() -> Result<String, String> {
    capture::native_capture_export_har()
}

#[tauri::command]
async fn native_active_connections() -> Result<Vec<ActiveConnectionRow>, String> {
    capture::native_active_connections().await
}

#[tauri::command]
async fn native_wifi_scan() -> Result<WifiAnalysisResult, String> {
    wifi::native_wifi_scan().await
}

#[tauri::command]
fn native_term_list_serial_ports() -> Result<Vec<SerialPortRow>, String> {
    terminal::native_term_list_serial_ports()
}

#[tauri::command]
fn native_term_list_ssh_config() -> Result<Vec<SshConfigHost>, String> {
    terminal::native_term_list_ssh_config()
}

#[tauri::command]
fn native_term_read_identity_file(path: String) -> Result<String, String> {
    terminal::native_term_read_identity_file(path)
}

#[tauri::command]
async fn native_term_open(
    req: TermOpenRequest,
    on_event: Channel<TermStreamEvent>,
) -> Result<TermSessionInfo, String> {
    terminal::native_term_open(req, move |ev| {
        let _ = on_event.send(ev);
    })
    .await
}

#[tauri::command]
fn native_term_write(session_id: String, data: String) -> Result<(), String> {
    terminal::native_term_write(session_id, data)
}

#[tauri::command]
fn native_term_resize(session_id: String, cols: u16, rows: u16) -> Result<(), String> {
    terminal::native_term_resize(session_id, cols, rows)
}

#[tauri::command]
fn native_term_close(session_id: String) -> Result<(), String> {
    terminal::native_term_close(session_id)
}

#[tauri::command]
fn native_term_list_sessions() -> Result<Vec<TermSessionSummary>, String> {
    terminal::native_term_list_sessions()
}

#[tauri::command]
fn native_term_attach(
    session_id: String,
    on_event: Channel<TermStreamEvent>,
) -> Result<TermAttachResult, String> {
    terminal::native_term_attach(session_id, move |ev| {
        let _ = on_event.send(ev);
    })
}

#[tauri::command]
fn native_term_detach(session_id: String, subscriber_id: u64) -> Result<usize, String> {
    terminal::native_term_detach(session_id, subscriber_id)
}

#[tauri::command]
#[allow(unused_variables)]
async fn native_open_terminal_window(
    app: tauri::AppHandle,
    session_id: Option<String>,
    title: Option<String>,
) -> Result<String, String> {
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        let clean_sid = session_id
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty() && s.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_'))
            .map(str::to_string);

        let label = if let Some(ref sid) = clean_sid {
            let existing_label = format!("term-{sid}");
            if let Some(win) = app.get_webview_window(&existing_label) {
                let _ = win.unminimize();
                let _ = win.show();
                let _ = win.set_focus();
                return Ok(existing_label);
            }
            existing_label
        } else {
            let n = TERM_WIN_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
            format!("term-win-{n}")
        };

        let url_str = match &clean_sid {
            Some(sid) => format!("index.html?standalone=terminal&sid={sid}"),
            None => "index.html?standalone=terminal".to_string(),
        };
        let win_title = match title.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            Some(t) => format!("NetPulse 独立终端 — {t}"),
            None => "NetPulse 独立终端".to_string(),
        };

        WebviewWindowBuilder::new(&app, &label, WebviewUrl::App(url_str.into()))
            .title(win_title)
            .inner_size(1160.0, 760.0)
            .min_inner_size(720.0, 500.0)
            .resizable(true)
            .center()
            .build()
            .map_err(|e| format!("打开独立终端窗口失败：{e}"))?;

        Ok(label)
    }
    #[cfg(any(target_os = "android", target_os = "ios"))]
    {
        Err("移动端不支持独立多窗口，已在主界面自动启用常驻终端保活".to_string())
    }
}

#[tauri::command]
#[allow(unused_variables)]
fn native_focus_main_window(app: tauri::AppHandle, route_path: Option<String>) -> Result<(), String> {
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        show_and_focus_main_window(&app);
        if let Some(path) = route_path.as_deref().map(str::trim).filter(|s| s.starts_with('/')) {
            let _ = app.emit_to("main", "netpulse-navigate", path.to_string());
        }
        Ok(())
    }
    #[cfg(any(target_os = "android", target_os = "ios"))]
    {
        Ok(())
    }
}

#[tauri::command]
fn native_term_set_charset(session_id: String, charset: String) -> Result<(), String> {
    terminal::native_term_set_charset(session_id, charset)
}

#[tauri::command]
fn native_term_set_hex_mode(session_id: String, enabled: bool) -> Result<(), String> {
    terminal::native_term_set_hex_mode(session_id, enabled)
}

#[tauri::command]
fn native_term_send_break(session_id: String) -> Result<(), String> {
    terminal::native_term_send_break(session_id)
}

#[tauri::command]
fn native_term_keepalive(session_id: String) -> Result<(), String> {
    terminal::native_term_keepalive(session_id)
}

#[tauri::command]
fn native_term_log_start(
    session_id: String,
    template: String,
    host: String,
    strip_ansi: bool,
    timestamp_lines: bool,
) -> Result<String, String> {
    terminal::native_term_log_start(session_id, template, host, strip_ansi, timestamp_lines)
}

#[tauri::command]
fn native_term_log_stop(session_id: String) -> Result<Option<String>, String> {
    terminal::native_term_log_stop(session_id)
}

#[tauri::command]
fn native_term_save_log_file(suggested_name: String, content: String) -> Result<String, String> {
    terminal::native_term_save_log_file(suggested_name, content)
}

#[tauri::command]
fn native_term_open_log_dir() -> Result<String, String> {
    terminal::native_term_open_log_dir()
}

#[tauri::command]
async fn native_term_sftp_list(
    session_id: String,
    path: Option<String>,
) -> Result<Vec<SftpFileEntry>, String> {
    terminal::native_term_sftp_list(session_id, path).await
}

#[tauri::command]
async fn native_term_sftp_read_text(session_id: String, path: String) -> Result<String, String> {
    terminal::native_term_sftp_read_text(session_id, path).await
}

#[tauri::command]
async fn native_term_sftp_write_text(
    session_id: String,
    path: String,
    content: String,
    backup_bak: Option<bool>,
) -> Result<usize, String> {
    terminal::native_term_sftp_write_text(session_id, path, content, backup_bak).await
}

#[tauri::command]
async fn native_term_sftp_mkdir(session_id: String, path: String) -> Result<(), String> {
    terminal::native_term_sftp_mkdir(session_id, path).await
}

#[tauri::command]
async fn native_term_sftp_remove(
    session_id: String,
    path: String,
    is_dir: bool,
) -> Result<(), String> {
    terminal::native_term_sftp_remove(session_id, path, is_dir).await
}

#[tauri::command]
async fn native_term_sftp_rename(
    session_id: String,
    old_path: String,
    new_path: String,
) -> Result<(), String> {
    terminal::native_term_sftp_rename(session_id, old_path, new_path).await
}

#[tauri::command]
async fn native_term_sftp_chmod(
    session_id: String,
    path: String,
    mode_octal: String,
) -> Result<(), String> {
    terminal::native_term_sftp_chmod(session_id, path, mode_octal).await
}

#[tauri::command]
async fn native_term_sftp_upload_base64(
    session_id: String,
    remote_path: String,
    content_base64: String,
) -> Result<usize, String> {
    terminal::native_term_sftp_upload_base64(session_id, remote_path, content_base64).await
}

#[tauri::command]
async fn native_term_sftp_download_to_local(
    session_id: String,
    remote_path: String,
) -> Result<SftpDownloadResult, String> {
    terminal::native_term_sftp_download_to_local(session_id, remote_path).await
}

#[tauri::command]
async fn native_ping(
    host: String,
    timeout_ms: Option<u64>,
    payload_bytes: Option<u16>,
    ttl: Option<u8>,
) -> Result<PingResult, String> {
    ping::native_ping_with_options(host, timeout_ms, payload_bytes, ttl).await
}

#[tauri::command]
async fn native_tcping(
    host: String,
    port: u16,
    timeout_ms: Option<u64>,
) -> Result<TcpingResult, String> {
    ping::native_tcping(host, port, timeout_ms).await
}

#[tauri::command]
async fn native_traceroute(
    host: String,
    max_hops: Option<u8>,
    timeout_ms: Option<u64>,
) -> Result<TracerouteResult, String> {
    ping::native_traceroute(host, max_hops, timeout_ms).await
}

#[tauri::command]
async fn native_traceroute_stream(
    host: String,
    max_hops: Option<u8>,
    timeout_ms: Option<u64>,
    on_event: Channel<TraceStreamEvent>,
) -> Result<TracerouteResult, String> {
    ping::native_traceroute_stream(host, max_hops, timeout_ms, move |ev| {
        let _ = on_event.send(ev);
    })
    .await
}

#[tauri::command]
fn native_traceroute_cancel() {
    ping::native_traceroute_cancel();
}

#[tauri::command]
async fn native_mtr_stream(
    req: MtrRunRequest,
    on_event: Channel<MtrStreamEvent>,
) -> Result<MtrFinalResult, String> {
    mtr::native_mtr_stream(req, move |ev| {
        let _ = on_event.send(ev);
    })
    .await
}

#[tauri::command]
fn native_mtr_cancel() {
    mtr::native_mtr_cancel();
}

#[tauri::command]
async fn native_port_scan(
    host: String,
    ports: Vec<u16>,
    timeout_ms: Option<u64>,
    concurrency: Option<usize>,
) -> Result<PortScanResult, String> {
    scanner::native_port_scan(host, ports, timeout_ms, concurrency).await
}

#[tauri::command]
async fn native_lan_scan(
    cidr: String,
    timeout_ms: Option<u64>,
    concurrency: Option<usize>,
) -> Result<LanScanResult, String> {
    scanner::native_lan_scan(cidr, timeout_ms, concurrency).await
}

#[tauri::command]
async fn native_system_info() -> Result<SystemNetInfo, String> {
    sysinfo::native_system_info().await
}

#[tauri::command]
async fn native_routes_and_ports() -> Result<RoutesAndPortsResult, String> {
    routes_ports::native_routes_and_ports().await
}

#[tauri::command]
async fn native_http_request(req: NativeHttpRequest) -> Result<NativeHttpResponse, String> {
    http_proxy::native_http_request(req).await
}

#[tauri::command]
async fn native_tls_inspect(
    host: String,
    port: Option<u16>,
    sni: Option<String>,
    origin_ip: Option<String>,
    timeout_ms: Option<u64>,
) -> Result<TlsInspectResult, String> {
    tls_cert::native_tls_inspect(host, port, sni, origin_ip, timeout_ms).await
}

#[tauri::command]
async fn native_http_timing(
    url: String,
    method: Option<String>,
    follow_redirects: Option<bool>,
    resolve_ip: Option<String>,
    timeout_ms: Option<u64>,
) -> Result<HttpTimingResult, String> {
    http_timing::native_http_timing(url, method, follow_redirects, resolve_ip, timeout_ms).await
}

#[tauri::command]
async fn native_proxy_test(req: ProxyTestRequest) -> Result<ProxyTestResult, String> {
    proxy_check::native_proxy_test(req).await
}

#[tauri::command]
async fn native_wol(
    mac: String,
    broadcast_ip: Option<String>,
    port: Option<u16>,
) -> Result<WolResult, String> {
    wol_pmtud::native_wol(mac, broadcast_ip, port).await
}

#[tauri::command]
async fn native_pmtud(
    host: String,
    max_mtu: Option<u16>,
    timeout_ms: Option<u64>,
) -> Result<PmtudResult, String> {
    wol_pmtud::native_pmtud(host, max_mtu, timeout_ms).await
}

#[tauri::command]
async fn native_socket_exchange(req: SocketExchangeRequest) -> Result<SocketExchangeResult, String> {
    socket_debug::native_socket_exchange(req).await
}

#[tauri::command]
async fn native_monitor_tick(
    targets: Vec<MonitorTargetInput>,
) -> Result<Vec<MonitorSampleResult>, String> {
    monitor::native_monitor_tick(targets).await
}

#[tauri::command]
async fn native_send_webhook(req: WebhookAlertRequest) -> Result<WebhookAlertResult, String> {
    monitor::native_send_webhook(req).await
}

#[tauri::command]
async fn native_discover_services(
    duration_ms: Option<u64>,
    custom_service: Option<String>,
) -> Result<DiscoveryResult, String> {
    discovery::native_discover_services(duration_ms, custom_service).await
}

#[tauri::command]
async fn native_ip_matrix_scan(
    raw_spec: String,
    ports: Vec<u16>,
    timeout_ms: Option<u64>,
    concurrency: Option<usize>,
    on_event: Channel<IpMatrixEvent>,
) -> Result<IpMatrixResult, String> {
    ip_matrix::native_ip_matrix_scan(raw_spec, ports, timeout_ms, concurrency, move |ev| {
        let _ = on_event.send(ev);
    })
    .await
}

#[tauri::command]
fn native_ip_matrix_cancel() {
    ip_matrix::native_ip_matrix_cancel();
}

#[tauri::command]
async fn native_syslog_start(
    port: Option<u16>,
    enable_udp: Option<bool>,
    enable_tcp: Option<bool>,
    loopback_only: Option<bool>,
) -> Result<SyslogStatus, String> {
    syslog::native_syslog_start(port, enable_udp, enable_tcp, loopback_only).await
}

#[tauri::command]
fn native_syslog_stop() -> Result<SyslogStatus, String> {
    syslog::native_syslog_stop()
}

#[tauri::command]
fn native_syslog_clear() -> Result<SyslogStatus, String> {
    syslog::native_syslog_clear()
}

#[tauri::command]
fn native_syslog_poll(since_id: Option<u64>) -> Result<SyslogPollResult, String> {
    syslog::native_syslog_poll(since_id)
}

#[tauri::command]
async fn native_syslog_send_test(port: Option<u16>) -> Result<String, String> {
    syslog::native_syslog_send_test(port).await
}

#[tauri::command]
async fn native_twamp_reflector_start(port: Option<u16>) -> Result<TwampReflectorStatus, String> {
    twamp::native_twamp_reflector_start(port).await
}

#[tauri::command]
fn native_twamp_reflector_stop() -> Result<TwampReflectorStatus, String> {
    twamp::native_twamp_reflector_stop()
}

#[tauri::command]
fn native_twamp_reflector_status() -> Result<TwampReflectorStatus, String> {
    twamp::native_twamp_reflector_status()
}

#[tauri::command]
async fn native_twamp_probe_stream(
    host: String,
    port: u16,
    count: Option<u16>,
    interval_ms: Option<u64>,
    timeout_ms: Option<u64>,
    on_event: Channel<TwampStreamEvent>,
) -> Result<TwampProbeSummary, String> {
    twamp::native_twamp_probe_stream(host, port, count, interval_ms, timeout_ms, move |ev| {
        let _ = on_event.send(ev);
    })
    .await
}

#[tauri::command]
fn native_twamp_probe_cancel() {
    twamp::native_twamp_probe_cancel();
}

#[tauri::command]
fn native_fileserver_default_dir() -> String {
    file_server::native_fileserver_default_dir()
}

#[tauri::command]
async fn native_fileserver_start(
    root_dir: String,
    enable_http: bool,
    http_port: u16,
    enable_tftp: bool,
    tftp_port: u16,
    allow_upload: bool,
    auto_stop_mins: Option<u64>,
) -> Result<FileServerStatus, String> {
    file_server::native_fileserver_start(
        root_dir,
        enable_http,
        http_port,
        enable_tftp,
        tftp_port,
        allow_upload,
        auto_stop_mins,
    )
    .await
}

#[tauri::command]
fn native_fileserver_stop() -> Result<FileServerStatus, String> {
    file_server::native_fileserver_stop()
}

#[tauri::command]
fn native_fileserver_extend(mins: Option<u64>) -> Result<FileServerStatus, String> {
    file_server::native_fileserver_extend(mins)
}

#[tauri::command]
fn native_fileserver_status() -> Result<FileServerStatus, String> {
    file_server::native_fileserver_status()
}

#[tauri::command]
fn native_fileserver_clear_logs() -> Result<FileServerStatus, String> {
    file_server::native_fileserver_clear_logs()
}

#[tauri::command]
async fn native_term_tunnel_start(req: SshTunnelStartRequest) -> Result<SshTunnelInfo, String> {
    terminal::native_term_tunnel_start(req).await
}

#[tauri::command]
fn native_term_tunnel_stop(tunnel_id: String) -> Result<(), String> {
    terminal::native_term_tunnel_stop(tunnel_id)
}

#[tauri::command]
fn native_term_tunnel_list(session_id: Option<String>) -> Result<Vec<SshTunnelInfo>, String> {
    terminal::native_term_tunnel_list(session_id)
}

#[tauri::command]
async fn native_term_linux_stats(session_id: String) -> Result<LinuxStatsSnapshot, String> {
    terminal::native_term_linux_stats(session_id).await
}

#[tauri::command]
async fn native_rogue_dhcp_probe(timeout_ms: Option<u64>) -> Result<RogueDhcpResult, String> {
    discovery::native_rogue_dhcp_probe(timeout_ms).await
}

#[tauri::command]
async fn native_batch_exec_stream(
    req: BatchExecRequest,
    on_event: Channel<BatchExecEvent>,
) -> Result<BatchExecSummary, String> {
    batch_ops::native_batch_exec_stream(req, move |ev| {
        let _ = on_event.send(ev);
    })
    .await
}

#[tauri::command]
fn native_batch_cancel() {
    batch_ops::native_batch_cancel();
}

#[tauri::command]
fn native_shark_env_info() -> Result<SharkEnvInfo, String> {
    shark::native_shark_env_info()
}

#[tauri::command]
fn native_shark_list_interfaces() -> Result<Vec<SharkInterface>, String> {
    shark::native_shark_list_interfaces()
}

#[tauri::command]
fn native_shark_start_local_stream(
    req: SharkLocalStartRequest,
    on_event: Channel<SharkStreamEvent>,
) -> Result<(), String> {
    shark::native_shark_start_local_stream(req, move |ev| {
        let _ = on_event.send(ev);
    })
}

#[tauri::command]
async fn native_shark_start_ssh_stream(
    req: SharkSshStartRequest,
    on_event: Channel<SharkStreamEvent>,
) -> Result<(), String> {
    shark::native_shark_start_ssh_stream(req, move |ev| {
        let _ = on_event.send(ev);
    })
    .await
}

#[tauri::command]
fn native_shark_stop() -> Result<usize, String> {
    shark::native_shark_stop()
}

#[tauri::command]
fn native_shark_clear() -> Result<(), String> {
    shark::native_shark_clear()
}

#[tauri::command]
fn native_shark_packet_detail(packet_no: u32) -> Result<SharkPacketDetail, String> {
    shark::native_shark_packet_detail(packet_no)
}

#[tauri::command]
fn native_shark_follow_stream(stream_key: String) -> Result<SharkFollowStreamResult, String> {
    shark::native_shark_follow_stream(stream_key)
}

#[tauri::command]
fn native_shark_import_base64(
    content_base64: String,
    source_name: Option<String>,
) -> Result<SharkImportResult, String> {
    shark::native_shark_import_base64(content_base64, source_name)
}

#[tauri::command]
fn native_shark_export_pcapng_base64(packet_nos: Option<Vec<u32>>) -> Result<String, String> {
    shark::native_shark_export_pcapng_base64(packet_nos)
}

#[tauri::command]
fn native_shark_save_pcapng_file(
    suggested_name: String,
    packet_nos: Option<Vec<u32>>,
) -> Result<SharkSaveResult, String> {
    shark::native_shark_save_pcapng_file(suggested_name, packet_nos)
}

#[tauri::command]
fn native_shark_open_export_dir() -> Result<String, String> {
    shark::native_shark_open_export_dir()
}

#[tauri::command]
async fn native_shark_send_packet(req: SharkSendPacketRequest) -> Result<SharkInjectResult, String> {
    tauri::async_runtime::spawn_blocking(move || shark::native_shark_send_packet(req))
        .await
        .map_err(|e| format!("发包任务异常：{e}"))?
}

#[tauri::command]
async fn native_shark_replay_pcap(req: SharkReplayRequest) -> Result<SharkInjectResult, String> {
    tauri::async_runtime::spawn_blocking(move || shark::native_shark_replay_pcap(req))
        .await
        .map_err(|e| format!("回放任务异常：{e}"))?
}

#[tauri::command]
fn native_shark_replay_cancel() {
    shark::native_shark_replay_cancel();
}

#[tauri::command]
async fn updater_check(
    proxy_mode: Option<String>,
    proxy_url: Option<String>,
    channel: Option<String>,
    route_mode: Option<String>,
    mirror_prefix: Option<String>,
) -> Result<UpdateCheckInfo, String> {
    updater::updater_check_with_route(proxy_mode, proxy_url, channel, route_mode, mirror_prefix).await
}

#[tauri::command]
async fn updater_probe_routes(
    proxy_mode: Option<String>,
    proxy_url: Option<String>,
    mirror_prefix: Option<String>,
) -> Result<updater::UpdateRouteProbeReport, String> {
    updater::updater_probe_routes(proxy_mode, proxy_url, mirror_prefix).await
}

#[tauri::command]
#[allow(clippy::too_many_arguments)]
async fn updater_download_and_verify(
    version: String,
    asset: UpdateAsset,
    checksums_url: Option<String>,
    proxy_mode: Option<String>,
    proxy_url: Option<String>,
    route_mode: Option<String>,
    mirror_prefix: Option<String>,
    on_event: Channel<DownloadProgressEvent>,
) -> Result<VerifiedDownload, String> {
    updater::updater_download_and_verify_with_options(
        version,
        asset,
        checksums_url,
        proxy_mode,
        proxy_url,
        route_mode,
        mirror_prefix,
        move |ev| {
            let _ = on_event.send(ev);
        },
    )
    .await
}

#[tauri::command]
async fn updater_apply_and_restart(
    app: tauri::AppHandle,
    file_path: String,
    expected_sha256: String,
) -> Result<ApplyResult, String> {
    let handle = app.clone();
    updater::updater_apply_and_restart(
        Box::new(move || handle.exit(0)),
        file_path,
        expected_sha256,
    )
    .await
}

#[tauri::command]
fn updater_open_cache_dir() -> Result<String, String> {
    updater::updater_open_cache_dir()
}

#[tauri::command]
fn updater_cancel_download() {
    updater::updater_cancel_download();
}

#[tauri::command]
fn updater_cleanup_cache() -> Result<usize, String> {
    updater::updater_cleanup_cache()
}

#[tauri::command]
async fn native_apply_ip_profile(req: ApplyIpProfileRequest) -> Result<ApplyIpProfileResult, String> {
    sysinfo::native_apply_ip_profile(req).await
}

#[tauri::command]
async fn native_log_open(
    path: String,
    forced_charset: Option<String>,
) -> Result<LogFileMeta, String> {
    tauri::async_runtime::spawn_blocking(move || log_reader::native_log_open(path, forced_charset))
        .await
        .map_err(|e| format!("任务执行失败: {}", e))?
}

#[tauri::command]
async fn native_log_read_lines(
    path: String,
    start_line: usize,
    line_count: usize,
    forced_charset: Option<String>,
) -> Result<LogLinesPage, String> {
    tauri::async_runtime::spawn_blocking(move || {
        log_reader::native_log_read_lines(path, start_line, line_count, forced_charset)
    })
    .await
    .map_err(|e| format!("任务执行失败: {}", e))?
}

#[tauri::command]
async fn native_log_filter(req: LogFilterRequest) -> Result<LogFilterResult, String> {
    tauri::async_runtime::spawn_blocking(move || log_reader::native_log_filter(req))
        .await
        .map_err(|e| format!("任务执行失败: {}", e))?
}

#[tauri::command]
async fn native_log_export_filtered(req: LogExportRequest) -> Result<LogExportResult, String> {
    tauri::async_runtime::spawn_blocking(move || log_reader::native_log_export_filtered(req))
        .await
        .map_err(|e| format!("任务执行失败: {}", e))?
}

#[tauri::command]
async fn native_log_read_hex(
    path: String,
    offset: u64,
    length: usize,
) -> Result<LogHexSlice, String> {
    tauri::async_runtime::spawn_blocking(move || log_reader::native_log_read_hex(path, offset, length))
        .await
        .map_err(|e| format!("任务执行失败: {}", e))?
}

#[tauri::command]
async fn native_log_list_recent_logs() -> Vec<RecentLogFileEntry> {
    tauri::async_runtime::spawn_blocking(log_reader::native_log_list_recent_logs)
        .await
        .unwrap_or_default()
}

#[tauri::command]
async fn native_log_convert_encoding(req: LogConvertRequest) -> Result<LogConvertResult, String> {
    tauri::async_runtime::spawn_blocking(move || log_reader::native_log_convert_encoding(req))
        .await
        .map_err(|e| format!("任务执行失败: {}", e))?
}

#[tauri::command]
async fn native_text_read_file(
    path: String,
    forced_charset: Option<String>,
) -> Result<TextFileContent, String> {
    tauri::async_runtime::spawn_blocking(move || {
        log_reader::native_text_read_file(path, forced_charset)
    })
    .await
    .map_err(|e| format!("读取文件任务失败: {e}"))?
}

#[tauri::command]
async fn native_text_write_file(req: TextWriteRequest) -> Result<TextWriteResult, String> {
    tauri::async_runtime::spawn_blocking(move || log_reader::native_text_write_file(req))
        .await
        .map_err(|e| format!("写入文件任务失败: {e}"))?
}

#[tauri::command]
async fn native_pick_open_file(prompt: Option<String>) -> Result<Option<String>, String> {
    tauri::async_runtime::spawn_blocking(move || log_reader::native_pick_open_file(prompt))
        .await
        .map_err(|e| format!("打开文件对话框失败: {e}"))?
}

#[tauri::command]
async fn native_pick_save_file(
    suggested_name: Option<String>,
    default_dir: Option<String>,
) -> Result<Option<String>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        log_reader::native_pick_save_file(suggested_name, default_dir)
    })
    .await
    .map_err(|e| format!("保存文件对话框失败: {e}"))?
}

// --- Plugin Platform Runtime ---

#[tauri::command]
async fn native_plugins_list() -> Result<Vec<InstalledPlugin>, String> {
    tauri::async_runtime::spawn_blocking(plugins::native_plugins_list)
        .await
        .map_err(|e| format!("读取扩展列表失败: {e}"))?
}

#[tauri::command]
async fn native_plugins_install_base64(
    content_base64: String,
    source_label: Option<String>,
) -> Result<InstalledPlugin, String> {
    tauri::async_runtime::spawn_blocking(move || {
        plugins::native_plugins_install_base64(content_base64, source_label)
    })
    .await
    .map_err(|e| format!("安装扩展失败: {e}"))?
}

#[tauri::command]
async fn native_plugins_install_file(path: String) -> Result<InstalledPlugin, String> {
    tauri::async_runtime::spawn_blocking(move || plugins::native_plugins_install_file(path))
        .await
        .map_err(|e| format!("导入扩展包失败: {e}"))?
}

#[tauri::command]
async fn native_plugins_add_dev_dir(path: String) -> Result<InstalledPlugin, String> {
    tauri::async_runtime::spawn_blocking(move || plugins::native_plugins_add_dev_dir(path))
        .await
        .map_err(|e| format!("加载开发扩展目录失败: {e}"))?
}

#[tauri::command]
async fn native_plugins_set_enabled(
    id: String,
    enabled: bool,
) -> Result<Vec<InstalledPlugin>, String> {
    tauri::async_runtime::spawn_blocking(move || plugins::native_plugins_set_enabled(id, enabled))
        .await
        .map_err(|e| format!("更新扩展状态失败: {e}"))?
}

#[tauri::command]
async fn native_plugins_uninstall(id: String) -> Result<Vec<InstalledPlugin>, String> {
    tauri::async_runtime::spawn_blocking(move || plugins::native_plugins_uninstall(id))
        .await
        .map_err(|e| format!("卸载扩展失败: {e}"))?
}

#[tauri::command]
fn native_plugins_open_dir() -> Result<String, String> {
    plugins::native_plugins_open_dir()
}

#[tauri::command]
async fn native_plugins_read_entry(id: String) -> Result<PluginEntryBundle, String> {
    tauri::async_runtime::spawn_blocking(move || plugins::native_plugins_read_entry(id))
        .await
        .map_err(|e| format!("加载扩展入口失败: {e}"))?
}

#[tauri::command]
async fn native_plugins_storage_get(
    plugin_id: String,
    key: String,
) -> Result<Option<serde_json::Value>, String> {
    tauri::async_runtime::spawn_blocking(move || plugins::native_plugins_storage_get(plugin_id, key))
        .await
        .map_err(|e| format!("读取扩展存储失败: {e}"))?
}

#[tauri::command]
async fn native_plugins_storage_set(
    plugin_id: String,
    key: String,
    value: serde_json::Value,
) -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(move || {
        plugins::native_plugins_storage_set(plugin_id, key, value)
    })
    .await
    .map_err(|e| format!("保存扩展存储失败: {e}"))?
}

#[tauri::command]
async fn native_plugins_storage_delete(plugin_id: String, key: String) -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(move || {
        plugins::native_plugins_storage_delete(plugin_id, key)
    })
    .await
    .map_err(|e| format!("删除扩展存储失败: {e}"))?
}

#[tauri::command]
async fn native_plugins_fetch_registry(
    registry_url: String,
    proxy_mode: Option<String>,
    proxy_url: Option<String>,
) -> Result<RemoteRegistryCatalog, String> {
    plugins::native_plugins_fetch_registry(registry_url, proxy_mode, proxy_url).await
}

#[tauri::command]
async fn native_plugins_install_from_url(
    download_url: String,
    expected_sha256: Option<String>,
    proxy_mode: Option<String>,
    proxy_url: Option<String>,
    mirror_prefix: Option<String>,
) -> Result<InstalledPlugin, String> {
    plugins::native_plugins_install_from_url(
        download_url,
        expected_sha256,
        proxy_mode,
        proxy_url,
        mirror_prefix,
    )
    .await
}

// --- Local Encrypted Credential Vault (Argon2id + AES-256-GCM) ---

#[tauri::command]
async fn native_vault_status() -> VaultStatus {
    tauri::async_runtime::spawn_blocking(vault::native_vault_status)
        .await
        .unwrap_or(VaultStatus {
            initialized: false,
            unlocked: false,
            entry_count: 0,
            auto_lock_mins: 15,
            remaining_idle_secs: None,
            vault_path: String::new(),
        })
}

#[tauri::command]
async fn native_vault_init(
    master_password: String,
    auto_lock_mins: Option<u32>,
) -> Result<VaultStatus, String> {
    tauri::async_runtime::spawn_blocking(move || {
        vault::native_vault_init(master_password, auto_lock_mins)
    })
    .await
    .map_err(|e| format!("凭据库任务异常: {e}"))?
}

#[tauri::command]
async fn native_vault_unlock(master_password: String) -> Result<VaultStatus, String> {
    tauri::async_runtime::spawn_blocking(move || vault::native_vault_unlock(master_password))
        .await
        .map_err(|e| format!("凭据库解锁异常: {e}"))?
}

#[tauri::command]
fn native_vault_lock() -> VaultStatus {
    vault::native_vault_lock()
}

#[tauri::command]
async fn native_vault_set_auto_lock(mins: u32) -> Result<VaultStatus, String> {
    tauri::async_runtime::spawn_blocking(move || vault::native_vault_set_auto_lock(mins))
        .await
        .map_err(|e| format!("更新锁库超时异常: {e}"))?
}

#[tauri::command]
fn native_vault_list_entries() -> Result<Vec<VaultEntrySummary>, String> {
    vault::native_vault_list_entries()
}

#[tauri::command]
fn native_vault_get_entry(id: String) -> Result<VaultEntry, String> {
    vault::native_vault_get_entry(id)
}

#[tauri::command]
async fn native_vault_upsert_entry(entry: VaultEntry) -> Result<VaultEntrySummary, String> {
    tauri::async_runtime::spawn_blocking(move || vault::native_vault_upsert_entry(entry))
        .await
        .map_err(|e| format!("保存凭据异常: {e}"))?
}

#[tauri::command]
async fn native_vault_delete_entry(id: String) -> Result<VaultStatus, String> {
    tauri::async_runtime::spawn_blocking(move || vault::native_vault_delete_entry(id))
        .await
        .map_err(|e| format!("删除凭据异常: {e}"))?
}

#[tauri::command]
async fn native_vault_change_password(
    old_password: String,
    new_password: String,
) -> Result<VaultStatus, String> {
    tauri::async_runtime::spawn_blocking(move || {
        vault::native_vault_change_password(old_password, new_password)
    })
    .await
    .map_err(|e| format!("修改主密码异常: {e}"))?
}

#[tauri::command]
async fn native_vault_export_encrypted() -> Result<String, String> {
    tauri::async_runtime::spawn_blocking(vault::native_vault_export_encrypted)
        .await
        .map_err(|e| format!("导出加密包异常: {e}"))?
}

#[tauri::command]
async fn native_vault_import_encrypted(
    envelope_json: String,
    import_password: String,
    merge: bool,
) -> Result<VaultStatus, String> {
    tauri::async_runtime::spawn_blocking(move || {
        vault::native_vault_import_encrypted(envelope_json, import_password, merge)
    })
    .await
    .map_err(|e| format!("导入加密包异常: {e}"))?
}

// --- Desktop System Tray & Native OS Notifications ---

#[tauri::command]
fn native_tray_set_close_behavior(minimize_to_tray: bool) {
    CLOSE_TO_TRAY.store(minimize_to_tray, Ordering::SeqCst);
}

#[tauri::command]
#[allow(unused_variables)]
fn native_tray_update_status(
    app: tauri::AppHandle,
    tooltip: String,
    monitor_summary: String,
    has_alert: bool,
) {
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        if let Some(tray) = app.tray_by_id("netpulse-tray") {
            let _ = tray.set_tooltip(Some(tooltip));
        }
        if let Some(state) = app.try_state::<TrayUiState>() {
            let _ = state.status_item.set_text(monitor_summary);
        }
    }
}

#[tauri::command]
#[allow(unused_variables)]
async fn native_send_os_notification(
    app: tauri::AppHandle,
    title: String,
    body: String,
    urgent: bool,
) -> Result<(), String> {
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        if let Some(win) = app.get_webview_window("main") {
            let attn = if urgent {
                UserAttentionType::Critical
            } else {
                UserAttentionType::Informational
            };
            let _ = win.request_user_attention(Some(attn));
        }
        #[cfg(target_os = "macos")]
        {
            let t = title.clone();
            let b = body.clone();
            let _ = tauri::async_runtime::spawn_blocking(move || {
                let _ = std::process::Command::new("osascript")
                    .args([
                        "-e",
                        "on run argv",
                        "-e",
                        "display notification (item 2 of argv) with title (item 1 of argv)",
                        "-e",
                        "end run",
                        "--",
                        &t,
                        &b,
                    ])
                    .output();
            })
            .await;
        }
        #[cfg(target_os = "linux")]
        {
            let t = title.clone();
            let b = body.clone();
            let _ = tauri::async_runtime::spawn_blocking(move || {
                let mut cmd = std::process::Command::new("notify-send");
                cmd.arg("--app-name=NetPulse");
                if urgent {
                    cmd.args(["-u", "critical"]);
                }
                cmd.args([&t, &b]);
                let _ = cmd.output();
            })
            .await;
        }
    }
    Ok(())
}

#[tauri::command]
fn native_open_external_url(url: String) -> Result<(), String> {
    let trimmed = url.trim();
    if !updater::is_safe_external_url(trimmed) {
        return Err("仅允许在系统浏览器打开合法的 http/https/mailto 链接".to_string());
    }
    #[cfg(target_os = "windows")]
    {
        std::process::Command::new("explorer.exe")
            .arg(trimmed)
            .spawn()
            .map_err(|e| format!("唤起系统浏览器失败：{e}"))?;
        Ok(())
    }
    #[cfg(target_os = "macos")]
    {
        std::process::Command::new("/usr/bin/open")
            .arg(trimmed)
            .spawn()
            .map_err(|e| format!("唤起系统浏览器失败：{e}"))?;
        Ok(())
    }
    #[cfg(target_os = "linux")]
    {
        std::process::Command::new("xdg-open")
            .arg(trimmed)
            .spawn()
            .map_err(|e| format!("唤起系统浏览器失败：{e}"))?;
        Ok(())
    }
    #[cfg(any(target_os = "android", target_os = "ios"))]
    {
        Err("mobile_external_opener_required".to_string())
    }
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let args: Vec<String> = std::env::args().collect();
    updater::handle_startup_args(&args);

    let builder = tauri::Builder::default().setup(|app| {
        #[cfg(any(target_os = "android", target_os = "ios"))]
        if let Ok(cache_dir) = app.path().app_cache_dir() {
            updater::set_updates_dir_override(cache_dir.join("updates"));
        }
        #[cfg(any(target_os = "android", target_os = "ios"))]
        if let Ok(data_dir) = app.path().app_data_dir() {
            plugins::set_plugins_dir_override(data_dir.join("plugins"));
        }

        std::thread::spawn(|| {
            let _ = updater::cleanup_stale_artifacts(None, env!("CARGO_PKG_VERSION"));
        });

        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        {
            let show_item =
                MenuItem::with_id(app, "tray_show", "显示 NetPulse 主窗口", true, None::<&str>)?;
            let status_item =
                MenuItem::with_id(app, "tray_status", "后台监控：待机", false, None::<&str>)?;
            let quit_item =
                MenuItem::with_id(app, "tray_quit", "退出 NetPulse", true, None::<&str>)?;
            let menu = Menu::with_items(app, &[&show_item, &status_item, &quit_item])?;

            let mut tray_builder = TrayIconBuilder::with_id("netpulse-tray")
                .menu(&menu)
                .tooltip("NetPulse v3.0 — 就绪")
                .show_menu_on_left_click(false)
                .on_menu_event(|app_handle, event| match event.id().as_ref() {
                    "tray_show" => show_and_focus_main_window(app_handle),
                    "tray_quit" => {
                        FORCE_QUIT.store(true, Ordering::SeqCst);
                        app_handle.exit(0);
                    }
                    _ => {}
                })
                .on_tray_icon_event(|tray, event| {
                    if let TrayIconEvent::Click {
                        button: MouseButton::Left,
                        button_state: MouseButtonState::Up,
                        ..
                    } = event
                    {
                        show_and_focus_main_window(tray.app_handle());
                    }
                });
            if let Some(icon) = app.default_window_icon().cloned() {
                tray_builder = tray_builder.icon(icon);
            }
            let _ = tray_builder.build(app);
            app.manage(TrayUiState { status_item });
        }

        #[cfg(any(target_os = "android", target_os = "ios"))]
        let _ = app;

        Ok(())
    });

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    let builder = builder.on_window_event(|window, event| {
        if let WindowEvent::CloseRequested { api, .. } = event {
            if window.label() == "main"
                && CLOSE_TO_TRAY.load(Ordering::SeqCst)
                && !FORCE_QUIT.load(Ordering::SeqCst)
            {
                api.prevent_close();
                let _ = window.hide();
            }
        }
    });

    builder
        .invoke_handler(tauri::generate_handler![
            get_runtime_info,
            native_ntp_probe,
            native_icp_lookup,
            native_snmp_get,
            native_snmp_walk,
            native_snmp_summary,
            native_topology_discover_snmp,
            native_topology_discover_ssh,
            native_topology_cancel,
            native_bench_server_start,
            native_bench_server_stop,
            native_bench_server_status,
            native_bench_cancel,
            native_bench_run_stream,
            native_bench_iperf3_check,
            native_bench_iperf3_open_dir,
            native_bench_iperf3_install,
            native_bench_iperf3_run,
            native_bench_iperf3_run_stream,
            native_bench_iperf3_server_start,
            native_bench_iperf3_server_stop,
            native_bench_iperf3_server_status,
            native_bench_ndr_stream,
            native_capture_start,
            native_capture_stop,
            native_capture_clear,
            native_capture_poll,
            native_capture_export_har,
            native_active_connections,
            native_wifi_scan,
            native_term_list_serial_ports,
            native_term_list_ssh_config,
            native_term_read_identity_file,
            native_term_open,
            native_term_write,
            native_term_resize,
            native_term_close,
            native_term_list_sessions,
            native_term_attach,
            native_term_detach,
            native_open_terminal_window,
            native_focus_main_window,
            native_term_set_charset,
            native_term_set_hex_mode,
            native_term_send_break,
            native_term_keepalive,
            native_term_log_start,
            native_term_log_stop,
            native_term_save_log_file,
            native_term_open_log_dir,
            native_term_sftp_list,
            native_term_sftp_read_text,
            native_term_sftp_write_text,
            native_term_sftp_mkdir,
            native_term_sftp_remove,
            native_term_sftp_rename,
            native_term_sftp_chmod,
            native_term_sftp_upload_base64,
            native_term_sftp_download_to_local,
            native_term_tunnel_start,
            native_term_tunnel_stop,
            native_term_tunnel_list,
            native_term_linux_stats,
            native_ping,
            native_tcping,
            native_traceroute,
            native_traceroute_stream,
            native_traceroute_cancel,
            native_mtr_stream,
            native_mtr_cancel,
            native_port_scan,
            native_lan_scan,
            native_system_info,
            native_apply_ip_profile,
            native_routes_and_ports,
            native_http_request,
            native_tls_inspect,
            native_http_timing,
            native_proxy_test,
            native_wol,
            native_pmtud,
            native_socket_exchange,
            native_monitor_tick,
            native_send_webhook,
            native_discover_services,
            native_rogue_dhcp_probe,
            native_ip_matrix_scan,
            native_ip_matrix_cancel,
            native_syslog_start,
            native_syslog_stop,
            native_syslog_clear,
            native_syslog_poll,
            native_syslog_send_test,
            native_twamp_reflector_start,
            native_twamp_reflector_stop,
            native_twamp_reflector_status,
            native_twamp_probe_stream,
            native_twamp_probe_cancel,
            native_fileserver_default_dir,
            native_fileserver_start,
            native_fileserver_stop,
            native_fileserver_extend,
            native_fileserver_status,
            native_fileserver_clear_logs,
            native_batch_exec_stream,
            native_batch_cancel,
            native_shark_env_info,
            native_shark_list_interfaces,
            native_shark_start_local_stream,
            native_shark_start_ssh_stream,
            native_shark_stop,
            native_shark_clear,
            native_shark_packet_detail,
            native_shark_follow_stream,
            native_shark_import_base64,
            native_shark_export_pcapng_base64,
            native_shark_save_pcapng_file,
            native_shark_open_export_dir,
            native_shark_send_packet,
            native_shark_replay_pcap,
            native_shark_replay_cancel,
            updater_check,
            updater_probe_routes,
            updater_download_and_verify,
            updater_cancel_download,
            updater_apply_and_restart,
            updater_open_cache_dir,
            updater_cleanup_cache,
            native_log_open,
            native_log_read_lines,
            native_log_filter,
            native_log_export_filtered,
            native_log_read_hex,
            native_log_list_recent_logs,
            native_log_convert_encoding,
            native_text_read_file,
            native_text_write_file,
            native_pick_open_file,
            native_pick_save_file,
            native_plugins_list,
            native_plugins_install_base64,
            native_plugins_install_file,
            native_plugins_add_dev_dir,
            native_plugins_set_enabled,
            native_plugins_uninstall,
            native_plugins_open_dir,
            native_plugins_read_entry,
            native_plugins_storage_get,
            native_plugins_storage_set,
            native_plugins_storage_delete,
            native_plugins_fetch_registry,
            native_plugins_install_from_url,
            native_vault_status,
            native_vault_init,
            native_vault_unlock,
            native_vault_lock,
            native_vault_set_auto_lock,
            native_vault_list_entries,
            native_vault_get_entry,
            native_vault_upsert_entry,
            native_vault_delete_entry,
            native_vault_change_password,
            native_vault_export_encrypted,
            native_vault_import_encrypted,
            native_tray_set_close_behavior,
            native_tray_update_status,
            native_send_os_notification,
            native_open_external_url,
        ])
        .run(tauri::generate_context!())
        .expect("error while running NetPulse v3.0 Tauri application");
}

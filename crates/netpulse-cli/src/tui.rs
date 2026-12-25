use std::io::{self, Write};
use std::time::{Duration, Instant};

use crossterm::event::{self, Event, KeyCode, KeyEventKind, KeyModifiers};
use crossterm::execute;
use crossterm::terminal::{
    disable_raw_mode, enable_raw_mode, EnterAlternateScreen, LeaveAlternateScreen,
};
use ratatui::backend::CrosstermBackend;
use ratatui::layout::{Alignment, Constraint, Direction, Layout, Rect};
use ratatui::style::{Color, Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{
    Block, Borders, Cell, Clear, Gauge, List, ListItem, Paragraph, Row, Sparkline, Table, Tabs,
    Wrap,
};
use ratatui::{Frame, Terminal};
use tokio::sync::mpsc;
use tokio::task::JoinHandle;

use netpulse_core::clock::{
    self, detect_local_timezone_name, format_hms, format_stopwatch_ms, format_world_clock,
    parse_duration_secs, parse_target_datetime_ms, ClockEngine, NtpProbeResult,
};
use netpulse_core::log_reader::{self, LogFileMeta, LogFilterRequest, LogLineRow};
use netpulse_core::net::{
    http_timing::{self, HttpTimingResult},
    ping::{self, PingResult, TcpingResult, TraceHop, TraceStreamEvent},
    routes_ports::{self, RoutesAndPortsResult},
    scanner::{self, LanScanResult, PortScanResult},
    sysinfo::{self, SystemNetInfo},
    syslog::{self, SyslogEntry},
    tls_cert::{self, TlsInspectResult},
};
use netpulse_core::offline;

use crate::commands::{parse_ports_spec, syslog_sev_label};
use crate::output::EXIT_OK;

struct TerminalGuard;

impl Drop for TerminalGuard {
    fn drop(&mut self) {
        let _ = disable_raw_mode();
        let mut out = io::stdout();
        let _ = execute!(out, LeaveAlternateScreen);
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Tab {
    Overview = 0,
    Ping = 1,
    Trace = 2,
    Scan = 3,
    TlsHttp = 4,
    Syslog = 5,
    Clock = 6,
    MultiPing = 7,
    LogViewer = 8,
}

impl Tab {
    const ALL: [Tab; 9] = [
        Tab::Overview,
        Tab::Ping,
        Tab::Trace,
        Tab::Scan,
        Tab::TlsHttp,
        Tab::Syslog,
        Tab::Clock,
        Tab::MultiPing,
        Tab::LogViewer,
    ];

    fn title(self) -> &'static str {
        match self {
            Tab::Overview => "[1]概览",
            Tab::Ping => "[2]Ping",
            Tab::Trace => "[3]路由",
            Tab::Scan => "[4]扫描",
            Tab::TlsHttp => "[5]TLS",
            Tab::Syslog => "[6]Syslog",
            Tab::Clock => "[7]时钟",
            Tab::MultiPing => "[8]多Ping",
            Tab::LogViewer => "[9]日志",
        }
    }

    fn from_index(i: usize) -> Self {
        Self::ALL[i % Self::ALL.len()]
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum InputPurpose {
    PingTarget,
    TraceTarget,
    ScanTarget,
    TlsHttpTarget,
    CutoverTarget,
    AddWorldTz,
    CustomBaseTime,
    PrimaryTz,
    NtpServer,
    LapNote,
    MultiPingAdd,
    LogOpenPath,
    LogFilterQuery,
}

#[derive(Debug, Clone)]
struct MultiPingRowTui {
    target: String,
    sent: u32,
    ok: u32,
    last_ok: Option<bool>,
    last_rtt_ms: Option<f64>,
    avg_rtt_ms: Option<f64>,
    note: String,
}

#[derive(Debug)]
enum BgMsg {
    SysInfo(Result<(SystemNetInfo, Option<RoutesAndPortsResult>), String>),
    PingSample(Result<PingResult, String>),
    TcpingSample(Result<TcpingResult, String>),
    TraceEv(TraceStreamEvent),
    TraceErr(String),
    LanDone(Result<LanScanResult, String>),
    PortDone(Result<PortScanResult, String>),
    TlsDone(Result<TlsInspectResult, String>),
    HttpDone(Result<HttpTimingResult, String>),
    NtpDone(Result<NtpProbeResult, String>),
    SyslogStarted(Result<syslog::SyslogStatus, String>),
    MultiPingUpdate {
        idx: usize,
        ok: bool,
        rtt_ms: Option<f64>,
        note: String,
    },
    LogOpened(Result<LogFileMeta, String>),
    LogFiltered(Result<(usize, usize, Vec<LogLineRow>), String>),
    Toast(String),
}

struct CutoverTimer {
    active: bool,
    label: String,
    target_utc_ms: i64,
    target_tz: String,
    rollback_utc_ms: Option<i64>,
    window_end_utc_ms: Option<i64>,
    last_bell_sec: Option<i64>,
}

struct LapRow {
    idx: usize,
    wall: String,
    elapsed_ms: u64,
    delta_ms: u64,
    note: String,
}

struct TuiApp {
    tab: Tab,
    should_quit: bool,
    status_msg: String,

    // Modal input
    input_mode: Option<InputPurpose>,
    input_prompt: String,
    input_buf: String,

    // Tab 1: Overview
    sysinfo: Option<SystemNetInfo>,
    routes_ports: Option<RoutesAndPortsResult>,
    sys_loading: bool,

    // Tab 2: Ping / TCPing
    ping_mode_tcp: bool,
    ping_target: String,
    ping_running: bool,
    ping_task: Option<JoinHandle<()>>,
    ping_rtts: Vec<u64>,
    ping_logs: Vec<String>,
    ping_sent: u32,
    ping_ok: u32,

    // Tab 3: Traceroute
    trace_target: String,
    trace_running: bool,
    trace_probing_hop: Option<u8>,
    trace_hops: Vec<TraceHop>,
    trace_note: Option<String>,
    trace_task: Option<JoinHandle<()>>,

    // Tab 4: LAN / Port Scan
    scan_mode_port: bool,
    lan_cidr: String,
    port_host: String,
    scan_running: bool,
    lan_result: Option<LanScanResult>,
    port_result: Option<PortScanResult>,
    scan_scroll: usize,

    // Tab 5: TLS / HTTP
    inspect_mode_http: bool,
    tls_host: String,
    http_url: String,
    inspect_running: bool,
    tls_result: Option<TlsInspectResult>,
    http_result: Option<HttpTimingResult>,

    // Tab 6: Syslog
    syslog_running: bool,
    syslog_port: u16,
    syslog_cursor: u64,
    syslog_entries: Vec<SyslogEntry>,
    syslog_scroll: usize,

    // Tab 7: Precision Clock, World Time, Cutover Countdown & Stopwatch
    clock: ClockEngine,
    primary_tz: String,
    use_12h: bool,
    bell_enabled: bool,
    ntp_server: String,
    ntp_busy: bool,
    world_zones: Vec<(String, String)>,
    world_selected: usize,
    cutover: CutoverTimer,
    sw_running: bool,
    sw_accum_ms: u64,
    sw_started: Option<Instant>,
    sw_laps: Vec<LapRow>,

    // Tab 8: Multi-Ping traffic-light wall
    mp_rows: Vec<MultiPingRowTui>,
    mp_running: bool,
    mp_task: Option<JoinHandle<()>>,

    // Tab 9: Streaming Large Log Viewer & Filter
    log_path: String,
    log_meta: Option<LogFileMeta>,
    log_query: String,
    log_mode: String,
    log_lines: Vec<LogLineRow>,
    log_total_matched: Option<usize>,
    log_scroll: usize,

    tx: mpsc::UnboundedSender<BgMsg>,
}

impl TuiApp {
    fn new(tx: mpsc::UnboundedSender<BgMsg>, initial_tab: Tab) -> Self {
        let local_tz = detect_local_timezone_name();
        let default_world = vec![
            ("UTC".to_string(), "UTC 协调世界时".to_string()),
            ("Asia/Shanghai".to_string(), "北京 / 上海".to_string()),
            ("Asia/Singapore".to_string(), "新加坡".to_string()),
            ("Asia/Tokyo".to_string(), "东京".to_string()),
            ("Europe/London".to_string(), "伦敦".to_string()),
            ("Europe/Berlin".to_string(), "法兰克福 / 柏林".to_string()),
            ("America/New_York".to_string(), "纽约 (美东)".to_string()),
            ("America/Los_Angeles".to_string(), "洛杉矶 (美西)".to_string()),
        ];

        Self {
            tab: initial_tab,
            should_quit: false,
            status_msg: "按 1-9 切换功能页（含 [8]多Ping 与 [9]大日志），Tab 循环，q 退出".to_string(),
            input_mode: None,
            input_prompt: String::new(),
            input_buf: String::new(),

            sysinfo: None,
            routes_ports: None,
            sys_loading: false,

            ping_mode_tcp: false,
            ping_target: "223.5.5.5".to_string(),
            ping_running: false,
            ping_task: None,
            ping_rtts: Vec::new(),
            ping_logs: Vec::new(),
            ping_sent: 0,
            ping_ok: 0,

            trace_target: "223.5.5.5".to_string(),
            trace_running: false,
            trace_probing_hop: None,
            trace_hops: Vec::new(),
            trace_note: None,
            trace_task: None,

            scan_mode_port: false,
            lan_cidr: "192.168.1.0/24".to_string(),
            port_host: "127.0.0.1".to_string(),
            scan_running: false,
            lan_result: None,
            port_result: None,
            scan_scroll: 0,

            inspect_mode_http: false,
            tls_host: "github.com".to_string(),
            http_url: "https://github.com".to_string(),
            inspect_running: false,
            tls_result: None,
            http_result: None,

            syslog_running: false,
            syslog_port: 5140,
            syslog_cursor: 0,
            syslog_entries: Vec::new(),
            syslog_scroll: 0,

            clock: ClockEngine::new_system(),
            primary_tz: local_tz.clone(),
            use_12h: false,
            bell_enabled: true,
            ntp_server: "ntp.aliyun.com".to_string(),
            ntp_busy: false,
            world_zones: default_world,
            world_selected: 0,
            cutover: CutoverTimer {
                active: false,
                label: "夜间网络割接".to_string(),
                target_utc_ms: 0,
                target_tz: local_tz,
                rollback_utc_ms: None,
                window_end_utc_ms: None,
                last_bell_sec: None,
            },
            sw_running: false,
            sw_accum_ms: 0,
            sw_started: None,
            sw_laps: Vec::new(),

            mp_rows: ["223.5.5.5", "119.29.29.29", "1.1.1.1", "114.114.114.114", "github.com:443"]
                .iter()
                .map(|t| MultiPingRowTui {
                    target: (*t).to_string(),
                    sent: 0,
                    ok: 0,
                    last_ok: None,
                    last_rtt_ms: None,
                    avg_rtt_ms: None,
                    note: "待探测".to_string(),
                })
                .collect(),
            mp_running: false,
            mp_task: None,

            log_path: String::new(),
            log_meta: None,
            log_query: String::new(),
            log_mode: "or".to_string(),
            log_lines: Vec::new(),
            log_total_matched: None,
            log_scroll: 0,
            tx,
        }
    }

    fn toggle_multi_ping(&mut self) {
        if self.mp_running {
            if let Some(h) = self.mp_task.take() {
                h.abort();
            }
            self.mp_running = false;
            self.status_msg = "多 Ping 并发巡检已停止".to_string();
            return;
        }
        if self.mp_rows.is_empty() {
            self.status_msg = "请先按 [a] 添加目标主机".to_string();
            return;
        }
        self.mp_running = true;
        self.status_msg = format!("多 Ping 已启动（{} 台并发探测中）", self.mp_rows.len());
        let targets: Vec<String> = self.mp_rows.iter().map(|r| r.target.clone()).collect();
        let tx = self.tx.clone();
        self.mp_task = Some(tokio::spawn(async move {
            loop {
                let mut futs = Vec::with_capacity(targets.len());
                for (idx, tgt) in targets.iter().enumerate() {
                    let t_clone = tgt.clone();
                    let tx_c = tx.clone();
                    futs.push(tokio::spawn(async move {
                        if let Some((h, p_str)) = t_clone.rsplit_once(':') {
                            if let Ok(port) = p_str.parse::<u16>() {
                                let (ok, rtt, note) = match ping::native_tcping(h.to_string(), port, Some(1800)).await {
                                    Ok(r) => (r.ok, r.rtt_ms, r.message),
                                    Err(e) => (false, None, e),
                                };
                                let _ = tx_c.send(BgMsg::MultiPingUpdate { idx, ok, rtt_ms: rtt, note });
                                return;
                            }
                        }
                        let (ok, rtt, note) = match ping::native_ping(t_clone, Some(1800)).await {
                            Ok(r) => (r.ok, r.rtt_ms, r.message),
                            Err(e) => (false, None, e),
                        };
                        let _ = tx_c.send(BgMsg::MultiPingUpdate { idx, ok, rtt_ms: rtt, note });
                    }));
                }
                for f in futs {
                    let _ = f.await;
                }
                tokio::time::sleep(Duration::from_secs(2)).await;
            }
        }));
    }

    fn open_tui_log(&mut self, path: String) {
        self.log_path = path.clone();
        self.log_query.clear();
        self.log_total_matched = None;
        self.log_scroll = 0;
        self.status_msg = format!("正在索引日志文件：{path}…");
        let tx = self.tx.clone();
        tokio::spawn(async move {
            let res = tokio::task::spawn_blocking(move || log_reader::native_log_open(path, None))
                .await
                .unwrap_or_else(|e| Err(format!("任务失败: {e}")));
            let _ = tx.send(BgMsg::LogOpened(res));
        });
    }

    fn run_tui_log_filter(&mut self, query: String) {
        self.log_query = query.clone();
        self.log_scroll = 0;
        let path = self.log_path.clone();
        if path.is_empty() {
            self.status_msg = "请先按 [o] 打开日志文件".to_string();
            return;
        }
        if query.trim().is_empty() {
            self.log_total_matched = None;
            if let Some(ref m) = self.log_meta {
                self.log_lines = m.preview_lines.clone();
            }
            self.status_msg = "已退出过滤，恢复头部预览".to_string();
            return;
        }
        let mode = self.log_mode.clone();
        self.status_msg = format!("正在流式过滤（{mode}）：{query}…");
        let tx = self.tx.clone();
        tokio::spawn(async move {
            let res = tokio::task::spawn_blocking(move || {
                log_reader::native_log_filter(LogFilterRequest {
                    path,
                    query,
                    forced_charset: None,
                    case_sensitive: Some(false),
                    invert_match: Some(false),
                    max_preview: Some(500),
                    match_mode: Some(mode),
                    context_lines: Some(0),
                })
                .map(|r| (r.total_scanned, r.total_matched, r.matches))
            })
            .await
            .unwrap_or_else(|e| Err(format!("任务失败: {e}")));
            let _ = tx.send(BgMsg::LogFiltered(res));
        });
    }

    fn refresh_sysinfo(&mut self) {
        if self.sys_loading {
            return;
        }
        self.sys_loading = true;
        self.status_msg = "正在采集本机网卡、网关、路由与监听端口…".to_string();
        let tx = self.tx.clone();
        tokio::spawn(async move {
            let sys = sysinfo::native_system_info().await;
            let rp = routes_ports::native_routes_and_ports().await.ok();
            let _ = tx.send(BgMsg::SysInfo(sys.map(|s| (s, rp))));
        });
    }

    fn toggle_ping(&mut self) {
        if self.ping_running {
            if let Some(h) = self.ping_task.take() {
                h.abort();
            }
            self.ping_running = false;
            self.status_msg = "已停止连续探测".to_string();
            return;
        }
        let target = self.ping_target.trim().to_string();
        if target.is_empty() {
            self.status_msg = "请先按 i 输入探测目标".to_string();
            return;
        }
        self.ping_running = true;
        self.ping_sent = 0;
        self.ping_ok = 0;
        self.ping_rtts.clear();
        self.ping_logs.clear();
        let tx = self.tx.clone();
        let is_tcp = self.ping_mode_tcp;
        self.status_msg = if is_tcp {
            format!("正在连续 TCPing {target}…（按 Space 停止）")
        } else {
            format!("正在连续 ICMP Ping {target}…（按 Space 停止）")
        };

        self.ping_task = Some(tokio::spawn(async move {
            let (host, port) = if let Some((h, p)) = target.rsplit_once(':') {
                if let Ok(pn) = p.parse::<u16>() {
                    (h.to_string(), pn)
                } else {
                    (target.clone(), 443)
                }
            } else {
                (target.clone(), 443)
            };
            loop {
                let t0 = Instant::now();
                if is_tcp {
                    let res = ping::native_tcping(host.clone(), port, Some(2000)).await;
                    if tx.send(BgMsg::TcpingSample(res)).is_err() {
                        break;
                    }
                } else {
                    let res = ping::native_ping(host.clone(), Some(2000)).await;
                    if tx.send(BgMsg::PingSample(res)).is_err() {
                        break;
                    }
                }
                let rem = Duration::from_secs(1).saturating_sub(t0.elapsed());
                tokio::time::sleep(rem).await;
            }
        }));
    }

    fn start_trace(&mut self) {
        if self.trace_running {
            return;
        }
        let target = self.trace_target.trim().to_string();
        if target.is_empty() {
            return;
        }
        self.trace_running = true;
        self.trace_hops.clear();
        self.trace_probing_hop = Some(1);
        self.trace_note = None;
        self.status_msg = format!("正在逐跳追踪 {target}…（按 x 取消）");
        let tx = self.tx.clone();
        self.trace_task = Some(tokio::spawn(async move {
            let tx_cb = tx.clone();
            let res = ping::native_traceroute_stream(target, Some(24), Some(1500), move |ev| {
                let _ = tx_cb.send(BgMsg::TraceEv(ev));
            })
            .await;
            if let Err(e) = res {
                let _ = tx.send(BgMsg::TraceErr(e));
            }
        }));
    }

    fn cancel_trace(&mut self) {
        if self.trace_running {
            ping::native_traceroute_cancel();
            if let Some(h) = self.trace_task.take() {
                h.abort();
            }
            self.trace_running = false;
            self.trace_probing_hop = None;
            self.status_msg = "已取消路由追踪".to_string();
        }
    }

    fn start_scan(&mut self) {
        if self.scan_running {
            return;
        }
        self.scan_running = true;
        self.scan_scroll = 0;
        let tx = self.tx.clone();
        if self.scan_mode_port {
            let host = self.port_host.trim().to_string();
            self.status_msg = format!("正在并发扫描 {host} 常用运维端口…");
            let ports = parse_ports_spec("top").unwrap_or_else(|_| vec![22, 80, 443]);
            tokio::spawn(async move {
                let res = scanner::native_port_scan(host, ports, Some(450), Some(96)).await;
                let _ = tx.send(BgMsg::PortDone(res));
            });
        } else {
            let cidr = self.lan_cidr.trim().to_string();
            self.status_msg = format!("正在并发扫描局域网段 {cidr}…");
            tokio::spawn(async move {
                let res = scanner::native_lan_scan(cidr, Some(350), Some(96)).await;
                let _ = tx.send(BgMsg::LanDone(res));
            });
        }
    }

    fn start_inspect(&mut self) {
        if self.inspect_running {
            return;
        }
        self.inspect_running = true;
        let tx = self.tx.clone();
        if self.inspect_mode_http {
            let url = self.http_url.trim().to_string();
            self.status_msg = format!("正在诊断 HTTP 瀑布耗时：{url}…");
            tokio::spawn(async move {
                let res =
                    http_timing::native_http_timing(url, Some("GET".into()), Some(true), None, Some(10_000))
                        .await;
                let _ = tx.send(BgMsg::HttpDone(res));
            });
        } else {
            let raw = self.tls_host.trim().to_string();
            let (host, port) = if let Some((h, p)) = raw.rsplit_once(':') {
                if let Ok(pn) = p.parse::<u16>() {
                    (h.to_string(), pn)
                } else {
                    (raw, 443)
                }
            } else {
                (raw, 443)
            };
            self.status_msg = format!("正在握手检测 TLS 证书链 {host}:{port}…");
            tokio::spawn(async move {
                let res = tls_cert::native_tls_inspect(host, Some(port), None, None, Some(6000)).await;
                let _ = tx.send(BgMsg::TlsDone(res));
            });
        }
    }

    fn toggle_syslog(&mut self) {
        if self.syslog_running {
            let _ = syslog::native_syslog_stop();
            self.syslog_running = false;
            self.status_msg = "Syslog 日志接收器已停止".to_string();
            return;
        }
        let port = self.syslog_port;
        let tx = self.tx.clone();
        self.status_msg = format!("正在启动 Syslog UDP/TCP 监听（端口 {port}）…");
        tokio::spawn(async move {
            let res = syslog::native_syslog_start(Some(port), Some(true), Some(true), Some(false)).await;
            let _ = tx.send(BgMsg::SyslogStarted(res));
        });
    }

    fn trigger_ntp(&mut self) {
        if self.ntp_busy {
            return;
        }
        self.ntp_busy = true;
        let srv = self.ntp_server.clone();
        self.status_msg = format!("正在向 {srv} 发起 SNTP 只读校时…");
        let tx = self.tx.clone();
        tokio::spawn(async move {
            let res = clock::native_ntp_probe(Some(srv), Some(3000)).await;
            let _ = tx.send(BgMsg::NtpDone(res));
        });
    }

    fn sw_elapsed_ms(&self) -> u64 {
        self.sw_accum_ms
            + self
                .sw_started
                .filter(|_| self.sw_running)
                .map(|t| t.elapsed().as_millis() as u64)
                .unwrap_or(0)
    }

    fn toggle_stopwatch(&mut self) {
        if self.sw_running {
            self.sw_accum_ms = self.sw_elapsed_ms();
            self.sw_started = None;
            self.sw_running = false;
            self.status_msg = "割接秒表已暂停".to_string();
        } else {
            self.sw_started = Some(Instant::now());
            self.sw_running = true;
            self.status_msg = "割接秒表运行中（按 L 记录里程碑打点）".to_string();
        }
    }

    fn add_lap(&mut self, note: Option<String>) {
        let elapsed = self.sw_elapsed_ms();
        let prev = self.sw_laps.first().map(|l| l.elapsed_ms).unwrap_or(0);
        let delta = elapsed.saturating_sub(prev);
        let now_ms = self.clock.now_utc_ms();
        let wall = format_world_clock(now_ms, &self.primary_tz, None, Some(&self.primary_tz), false)
            .map(|w| w.time)
            .unwrap_or_default();
        let idx = self.sw_laps.len() + 1;
        let final_note = note
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| format!("割接里程碑 #{idx}"));
        self.sw_laps.insert(
            0,
            LapRow {
                idx,
                wall,
                elapsed_ms: elapsed,
                delta_ms: delta,
                note: final_note,
            },
        );
        self.status_msg = format!("已记录打点 #{idx} (T+{})", format_stopwatch_ms(elapsed));
    }

    fn open_input(&mut self, purpose: InputPurpose, prompt: &str, prefill: String) {
        self.input_mode = Some(purpose);
        self.input_prompt = prompt.to_string();
        self.input_buf = prefill;
    }

    fn commit_input(&mut self) {
        let Some(purpose) = self.input_mode.take() else {
            return;
        };
        let val = self.input_buf.trim().to_string();
        self.input_buf.clear();
        if val.is_empty() && purpose != InputPurpose::LapNote {
            return;
        }
        match purpose {
            InputPurpose::PingTarget => {
                self.ping_target = val;
                if self.ping_running {
                    self.toggle_ping();
                    self.toggle_ping();
                }
            }
            InputPurpose::TraceTarget => {
                self.trace_target = val;
                self.cancel_trace();
                self.start_trace();
            }
            InputPurpose::ScanTarget => {
                if self.scan_mode_port {
                    self.port_host = val;
                } else {
                    self.lan_cidr = val;
                }
                self.start_scan();
            }
            InputPurpose::TlsHttpTarget => {
                if self.inspect_mode_http {
                    self.http_url = if val.starts_with("http://") || val.starts_with("https://") {
                        val
                    } else {
                        format!("https://{val}")
                    };
                } else {
                    self.tls_host = val;
                }
                self.start_inspect();
            }
            InputPurpose::CutoverTarget => {
                let now_ms = self.clock.now_utc_ms();
                // Accept either duration (`15m`, `90s`, `1h`) or target time (`00:00:00`, `2026-12-24 02:00:00`)
                if let Ok(target_ms) = parse_target_datetime_ms(&val, now_ms, &self.primary_tz, true)
                {
                    self.cutover = CutoverTimer {
                        active: true,
                        label: format!("割接目标 {val}"),
                        target_utc_ms: target_ms,
                        target_tz: self.primary_tz.clone(),
                        rollback_utc_ms: Some(target_ms + 3 * 3600 * 1000),
                        window_end_utc_ms: Some(target_ms + 4 * 3600 * 1000),
                        last_bell_sec: None,
                    };
                    self.status_msg = format!("已启动定点割接倒计时：{val} ({})", self.primary_tz);
                } else if let Ok(secs) = parse_duration_secs(&val) {
                    self.cutover = CutoverTimer {
                        active: true,
                        label: format!("倒计时 {val}"),
                        target_utc_ms: now_ms + (secs as i64) * 1000,
                        target_tz: self.primary_tz.clone(),
                        rollback_utc_ms: None,
                        window_end_utc_ms: None,
                        last_bell_sec: None,
                    };
                    self.status_msg = format!("已启动 {val} 倒计时");
                } else {
                    self.status_msg = "无法解析时间（示例：00:00:00、2026-12-24 02:00:00 或 15m）".to_string();
                }
            }
            InputPurpose::AddWorldTz => {
                let (tz_part, label_part) = match val.split_once('=') {
                    Some((a, b)) => (a.trim(), b.trim()),
                    None => (val.as_str(), ""),
                };
                match clock::parse_timezone(tz_part) {
                    Ok((_, canonical)) => {
                        let lbl = if label_part.is_empty() {
                            canonical.clone()
                        } else {
                            label_part.to_string()
                        };
                        self.world_zones.push((canonical.clone(), lbl));
                        self.status_msg = format!("已添加世界时钟：{canonical}");
                    }
                    Err(e) => self.status_msg = e,
                }
            }
            InputPurpose::CustomBaseTime => {
                let now_ms = self.clock.now_utc_ms();
                match parse_target_datetime_ms(&val, now_ms, &self.primary_tz, false) {
                    Ok(ms) => {
                        self.clock.set_custom_utc_ms(ms);
                        self.status_msg = format!("已切换为自定义基准时间：{val}（不改系统时钟）");
                    }
                    Err(e) => self.status_msg = e,
                }
            }
            InputPurpose::PrimaryTz => match clock::parse_timezone(&val) {
                Ok((_, canonical)) => {
                    self.primary_tz = canonical.clone();
                    self.status_msg = format!("主时钟时区已切换为：{canonical}");
                }
                Err(e) => self.status_msg = e,
            },
            InputPurpose::NtpServer => {
                self.ntp_server = val;
                self.trigger_ntp();
            }
            InputPurpose::LapNote => {
                self.add_lap(if val.is_empty() { None } else { Some(val) });
            }
            InputPurpose::MultiPingAdd => {
                if !val.is_empty() {
                    self.mp_rows.push(MultiPingRowTui {
                        target: val.clone(),
                        sent: 0,
                        ok: 0,
                        last_ok: None,
                        last_rtt_ms: None,
                        avg_rtt_ms: None,
                        note: "待探测".to_string(),
                    });
                    self.status_msg = format!("已添加多 Ping 目标：{val}（重启探测生效）");
                }
            }
            InputPurpose::LogOpenPath => {
                if !val.is_empty() {
                    self.open_tui_log(val);
                }
            }
            InputPurpose::LogFilterQuery => {
                self.run_tui_log_filter(val);
            }
        }
    }

    fn handle_bg(&mut self, msg: BgMsg) {
        match msg {
            BgMsg::SysInfo(res) => {
                self.sys_loading = false;
                match res {
                    Ok((sys, rp)) => {
                        if let Some(ref cidr) = sys.primary_cidr {
                            self.lan_cidr = cidr.clone();
                        }
                        self.sysinfo = Some(sys);
                        self.routes_ports = rp;
                        self.status_msg = "本机网络、路由与监听端口已刷新".to_string();
                    }
                    Err(e) => self.status_msg = format!("采集失败：{e}"),
                }
            }
            BgMsg::PingSample(res) => {
                self.ping_sent += 1;
                match res {
                    Ok(r) => {
                        if r.ok {
                            self.ping_ok += 1;
                            if let Some(ms) = r.rtt_ms {
                                self.ping_rtts.push(ms.round().max(1.0) as u64);
                                if self.ping_rtts.len() > 80 {
                                    self.ping_rtts.remove(0);
                                }
                            }
                        } else {
                            self.ping_rtts.push(0);
                            if self.ping_rtts.len() > 80 {
                                self.ping_rtts.remove(0);
                            }
                        }
                        let line = format!(
                            "#{:<3} [{}] {} ttl={} rtt={}",
                            self.ping_sent,
                            if r.ok { "OK " } else { "ERR" },
                            r.ip.as_deref().unwrap_or("-"),
                            r.ttl.map(|v| v.to_string()).unwrap_or_else(|| "-".into()),
                            r.rtt_ms.map(|v| format!("{v:.2}ms")).unwrap_or_else(|| r.status.clone()),
                        );
                        self.ping_logs.insert(0, line);
                        if self.ping_logs.len() > 120 {
                            self.ping_logs.truncate(120);
                        }
                    }
                    Err(e) => {
                        self.ping_logs.insert(0, format!("错误：{e}"));
                        self.toggle_ping();
                    }
                }
            }
            BgMsg::TcpingSample(res) => {
                self.ping_sent += 1;
                match res {
                    Ok(r) => {
                        if r.ok {
                            self.ping_ok += 1;
                            if let Some(ms) = r.rtt_ms {
                                self.ping_rtts.push(ms.round().max(1.0) as u64);
                                if self.ping_rtts.len() > 80 {
                                    self.ping_rtts.remove(0);
                                }
                            }
                        } else {
                            self.ping_rtts.push(0);
                            if self.ping_rtts.len() > 80 {
                                self.ping_rtts.remove(0);
                            }
                        }
                        let line = format!(
                            "#{:<3} [{:<7}] {}:{} rtt={}",
                            self.ping_sent,
                            r.status.to_uppercase(),
                            r.ip.as_deref().unwrap_or(&r.host),
                            r.port,
                            r.rtt_ms.map(|v| format!("{v:.2}ms")).unwrap_or_else(|| "-".into()),
                        );
                        self.ping_logs.insert(0, line);
                        if self.ping_logs.len() > 120 {
                            self.ping_logs.truncate(120);
                        }
                    }
                    Err(e) => {
                        self.ping_logs.insert(0, format!("错误：{e}"));
                        self.toggle_ping();
                    }
                }
            }
            BgMsg::TraceEv(ev) => match ev {
                TraceStreamEvent::Started { target_ip, .. } => {
                    if let Some(ip) = target_ip {
                        self.trace_note = Some(format!("解析目标 IP：{ip}"));
                    }
                }
                TraceStreamEvent::Probing { hop } => {
                    self.trace_probing_hop = Some(hop);
                }
                TraceStreamEvent::Hop(h) => {
                    self.trace_hops.push(h);
                }
                TraceStreamEvent::Done {
                    elapsed_ms,
                    reached,
                    cancelled,
                    raw_note,
                    ..
                } => {
                    self.trace_running = false;
                    self.trace_probing_hop = None;
                    if let Some(n) = raw_note {
                        self.trace_note = Some(n);
                    }
                    self.status_msg = if cancelled {
                        "路由追踪已取消".to_string()
                    } else {
                        format!(
                            "路由追踪完成：共 {} 跳（{}），耗时 {} ms",
                            self.trace_hops.len(),
                            if reached { "已到达目标" } else { "未达目标" },
                            elapsed_ms
                        )
                    };
                }
            },
            BgMsg::TraceErr(e) => {
                self.trace_running = false;
                self.trace_probing_hop = None;
                self.status_msg = format!("路由追踪错误：{e}");
            }
            BgMsg::LanDone(res) => {
                self.scan_running = false;
                match res {
                    Ok(r) => {
                        self.status_msg = format!(
                            "局域网扫描完成：{} 发现 {} 台在线设备（{} ms）",
                            r.cidr,
                            r.hosts.len(),
                            r.elapsed_ms
                        );
                        self.lan_result = Some(r);
                    }
                    Err(e) => self.status_msg = format!("局域网扫描失败：{e}"),
                }
            }
            BgMsg::PortDone(res) => {
                self.scan_running = false;
                match res {
                    Ok(r) => {
                        self.status_msg = format!(
                            "端口扫描完成：{} 开放 {} / {} 端口（{} ms）",
                            r.host,
                            r.open_ports.len(),
                            r.scanned_count,
                            r.elapsed_ms
                        );
                        self.port_result = Some(r);
                    }
                    Err(e) => self.status_msg = format!("端口扫描失败：{e}"),
                }
            }
            BgMsg::TlsDone(res) => {
                self.inspect_running = false;
                match res {
                    Ok(r) => {
                        self.status_msg = format!("TLS 握手检测完成（{:.1} ms）", r.tls_ms);
                        self.tls_result = Some(r);
                    }
                    Err(e) => self.status_msg = format!("TLS 检测失败：{e}"),
                }
            }
            BgMsg::HttpDone(res) => {
                self.inspect_running = false;
                match res {
                    Ok(r) => {
                        let code = r.hops.last().map(|h| h.status).unwrap_or(0);
                        self.status_msg =
                            format!("HTTP {code} 完成（总耗时 {:.1} ms）", r.total_ms);
                        self.http_result = Some(r);
                    }
                    Err(e) => self.status_msg = format!("HTTP 诊断失败：{e}"),
                }
            }
            BgMsg::NtpDone(res) => {
                self.ntp_busy = false;
                match res {
                    Ok(r) => {
                        self.clock.apply_ntp(&r);
                        self.status_msg = format!(
                            "SNTP 校时成功：{} 偏差 {:+.1}ms · RTT {:.1}ms（只读校准）",
                            r.server, r.offset_ms, r.rtt_ms
                        );
                    }
                    Err(e) => self.status_msg = format!("SNTP 校时失败：{e}"),
                }
            }
            BgMsg::SyslogStarted(res) => match res {
                Ok(st) => {
                    self.syslog_running = st.running;
                    self.syslog_port = st.port;
                    let bind = if st.loopback_only { "127.0.0.1" } else { "0.0.0.0" };
                    self.status_msg = format!("Syslog 监听已启动：{bind}:{} (UDP/TCP)", st.port);
                }
                Err(e) => self.status_msg = format!("Syslog 启动失败：{e}"),
            },
            BgMsg::MultiPingUpdate {
                idx,
                ok,
                rtt_ms,
                note,
            } => {
                if let Some(row) = self.mp_rows.get_mut(idx) {
                    row.sent += 1;
                    if ok {
                        row.ok += 1;
                        if let Some(ms) = rtt_ms {
                            row.avg_rtt_ms = Some(match row.avg_rtt_ms {
                                Some(prev) => (prev * (row.ok - 1) as f64 + ms) / row.ok as f64,
                                None => ms,
                            });
                        }
                    }
                    row.last_ok = Some(ok);
                    row.last_rtt_ms = rtt_ms;
                    row.note = note;
                }
            }
            BgMsg::LogOpened(res) => match res {
                Ok(meta) => {
                    self.status_msg = format!(
                        "已索引 {}（{} 行 · {} · {}ms）",
                        meta.file_name, meta.total_lines, meta.charset_label, meta.scan_ms
                    );
                    self.log_lines = meta.preview_lines.clone();
                    self.log_meta = Some(meta);
                }
                Err(e) => self.status_msg = format!("打开日志失败：{e}"),
            },
            BgMsg::LogFiltered(res) => match res {
                Ok((scanned, matched, rows)) => {
                    self.log_total_matched = Some(matched);
                    self.log_lines = rows;
                    self.status_msg = format!("流式扫描 {scanned} 行，命中 {matched} 行");
                }
                Err(e) => self.status_msg = format!("过滤失败：{e}"),
            },
            BgMsg::Toast(msg) => self.status_msg = msg,
        }
    }

    fn poll_periodic(&mut self) {
        // Poll Syslog entries when running
        if self.syslog_running {
            if let Ok(polled) = syslog::native_syslog_poll(Some(self.syslog_cursor)) {
                for entry in polled.entries {
                    self.syslog_cursor = self.syslog_cursor.max(entry.id);
                    self.syslog_entries.insert(0, entry);
                }
                if self.syslog_entries.len() > 500 {
                    self.syslog_entries.truncate(500);
                }
            }
        }

        // Trigger terminal bell on T-10s..T-1s and T=0 when cutover countdown is active
        if self.cutover.active && self.bell_enabled {
            let delta = self.cutover.target_utc_ms - self.clock.now_utc_ms();
            let sec = if delta >= 0 {
                (delta + 999) / 1000
            } else {
                delta / 1000
            };
            if self.cutover.last_bell_sec.is_some()
                && self.cutover.last_bell_sec != Some(sec)
                && (0..=10).contains(&sec)
            {
                let _ = write!(io::stdout(), "\x07");
                let _ = io::stdout().flush();
            }
            self.cutover.last_bell_sec = Some(sec);
        }
    }

    fn handle_key(&mut self, code: KeyCode, mods: KeyModifiers) {
        if code == KeyCode::Char('c') && mods.contains(KeyModifiers::CONTROL) {
            self.should_quit = true;
            return;
        }

        if self.input_mode.is_some() {
            match code {
                KeyCode::Esc => {
                    self.input_mode = None;
                    self.input_buf.clear();
                }
                KeyCode::Enter => self.commit_input(),
                KeyCode::Backspace => {
                    self.input_buf.pop();
                }
                KeyCode::Char(c) => self.input_buf.push(c),
                _ => {}
            }
            return;
        }

        // Global navigation & quit
        match code {
            KeyCode::Char('q') | KeyCode::Char('Q') => {
                self.should_quit = true;
                return;
            }
            KeyCode::Char('1') => {
                self.tab = Tab::Overview;
                return;
            }
            KeyCode::Char('2') => {
                self.tab = Tab::Ping;
                return;
            }
            KeyCode::Char('3') => {
                self.tab = Tab::Trace;
                return;
            }
            KeyCode::Char('4') => {
                self.tab = Tab::Scan;
                return;
            }
            KeyCode::Char('5') => {
                self.tab = Tab::TlsHttp;
                return;
            }
            KeyCode::Char('6') => {
                self.tab = Tab::Syslog;
                return;
            }
            KeyCode::Char('7') => {
                self.tab = Tab::Clock;
                return;
            }
            KeyCode::Char('8') => {
                self.tab = Tab::MultiPing;
                return;
            }
            KeyCode::Char('9') => {
                self.tab = Tab::LogViewer;
                return;
            }
            KeyCode::Tab => {
                self.tab = Tab::from_index(self.tab as usize + 1);
                return;
            }
            KeyCode::BackTab => {
                let idx = (self.tab as usize + Tab::ALL.len() - 1) % Tab::ALL.len();
                self.tab = Tab::from_index(idx);
                return;
            }
            _ => {}
        }

        // Per-tab actions
        match self.tab {
            Tab::Overview => {
                if matches!(code, KeyCode::Char('r') | KeyCode::Char('R')) {
                    self.refresh_sysinfo();
                }
            }
            Tab::Ping => match code {
                KeyCode::Char(' ') | KeyCode::Enter => self.toggle_ping(),
                KeyCode::Char('m') | KeyCode::Char('M') => {
                    self.ping_mode_tcp = !self.ping_mode_tcp;
                    self.status_msg = if self.ping_mode_tcp {
                        "已切换至 TCPing 模式（目标支持 host:port）".to_string()
                    } else {
                        "已切换至 ICMP Ping 模式".to_string()
                    };
                }
                KeyCode::Char('i') | KeyCode::Char('I') => {
                    let hint = if self.ping_mode_tcp {
                        "输入 TCPing 目标（如 github.com:443）"
                    } else {
                        "输入 ICMP Ping 目标（如 223.5.5.5）"
                    };
                    self.open_input(InputPurpose::PingTarget, hint, self.ping_target.clone());
                }
                _ => {}
            },
            Tab::Trace => match code {
                KeyCode::Enter => self.start_trace(),
                KeyCode::Char('x') | KeyCode::Char('X') => self.cancel_trace(),
                KeyCode::Char('i') | KeyCode::Char('I') => {
                    self.open_input(
                        InputPurpose::TraceTarget,
                        "输入路由追踪目标主机或 IP",
                        self.trace_target.clone(),
                    );
                }
                _ => {}
            },
            Tab::Scan => match code {
                KeyCode::Enter => self.start_scan(),
                KeyCode::Char('m') | KeyCode::Char('M') => {
                    self.scan_mode_port = !self.scan_mode_port;
                    self.scan_scroll = 0;
                }
                KeyCode::Char('i') | KeyCode::Char('I') => {
                    if self.scan_mode_port {
                        self.open_input(
                            InputPurpose::ScanTarget,
                            "输入 TCP 端口扫描目标主机/IP",
                            self.port_host.clone(),
                        );
                    } else {
                        self.open_input(
                            InputPurpose::ScanTarget,
                            "输入局域网 IPv4 CIDR（如 192.168.1.0/24）",
                            self.lan_cidr.clone(),
                        );
                    }
                }
                KeyCode::Down | KeyCode::Char('j') => {
                    self.scan_scroll = self.scan_scroll.saturating_add(1);
                }
                KeyCode::Up | KeyCode::Char('k') => {
                    self.scan_scroll = self.scan_scroll.saturating_sub(1);
                }
                _ => {}
            },
            Tab::TlsHttp => match code {
                KeyCode::Enter => self.start_inspect(),
                KeyCode::Char('m') | KeyCode::Char('M') => {
                    self.inspect_mode_http = !self.inspect_mode_http;
                }
                KeyCode::Char('i') | KeyCode::Char('I') => {
                    if self.inspect_mode_http {
                        self.open_input(
                            InputPurpose::TlsHttpTarget,
                            "输入 HTTP/HTTPS 诊断 URL",
                            self.http_url.clone(),
                        );
                    } else {
                        self.open_input(
                            InputPurpose::TlsHttpTarget,
                            "输入 TLS 证书检测域名（可选 :port）",
                            self.tls_host.clone(),
                        );
                    }
                }
                _ => {}
            },
            Tab::Syslog => match code {
                KeyCode::Char('s') | KeyCode::Char('S') | KeyCode::Enter => self.toggle_syslog(),
                KeyCode::Char('c') | KeyCode::Char('C') => {
                    let _ = syslog::native_syslog_clear();
                    self.syslog_entries.clear();
                    self.status_msg = "Syslog 日志已清空".to_string();
                }
                KeyCode::Char('t') | KeyCode::Char('T') => {
                    let port = self.syslog_port;
                    let tx = self.tx.clone();
                    tokio::spawn(async move {
                        let msg = match syslog::native_syslog_send_test(Some(port)).await {
                            Ok(s) => s,
                            Err(e) => format!("发送测试报文失败：{e}"),
                        };
                        let _ = tx.send(BgMsg::Toast(msg));
                    });
                }
                KeyCode::Down | KeyCode::Char('j') => {
                    self.syslog_scroll = self.syslog_scroll.saturating_add(1);
                }
                KeyCode::Up | KeyCode::Char('k') => {
                    self.syslog_scroll = self.syslog_scroll.saturating_sub(1);
                }
                _ => {}
            },
            Tab::Clock => match code {
                KeyCode::Char('n') => self.trigger_ntp(),
                KeyCode::Char('N') => {
                    self.open_input(
                        InputPurpose::NtpServer,
                        "输入 NTP 服务器（如 ntp.aliyun.com 或内网 IP）",
                        self.ntp_server.clone(),
                    );
                }
                KeyCode::Char('t') | KeyCode::Char('T') => {
                    self.clock.set_system();
                    self.status_msg = "已恢复使用本机系统时间".to_string();
                }
                KeyCode::Char('z') | KeyCode::Char('Z') => {
                    self.open_input(
                        InputPurpose::CustomBaseTime,
                        "设置自定义基准时间（YYYY-MM-DD HH:MM:SS 或 HH:MM:SS）",
                        "23:55:00".to_string(),
                    );
                }
                KeyCode::Char('p') | KeyCode::Char('P') => {
                    self.open_input(
                        InputPurpose::PrimaryTz,
                        "切换主时钟时区（如 Asia/Shanghai、UTC、America/New_York、UTC+08:00）",
                        self.primary_tz.clone(),
                    );
                }
                KeyCode::Char('+') | KeyCode::Char('=') => {
                    self.clock.adjust_offset_secs(10);
                    self.status_msg = "自定义时间 +10 秒".to_string();
                }
                KeyCode::Char('-') => {
                    self.clock.adjust_offset_secs(-10);
                    self.status_msg = "自定义时间 -10 秒".to_string();
                }
                KeyCode::Char('h') | KeyCode::Char('H') => {
                    self.use_12h = !self.use_12h;
                }
                KeyCode::Char('b') | KeyCode::Char('B') => {
                    self.bell_enabled = !self.bell_enabled;
                    self.status_msg = if self.bell_enabled {
                        "割接准点终端响铃已开启".to_string()
                    } else {
                        "割接终端响铃已静音".to_string()
                    };
                }
                KeyCode::Char('c') | KeyCode::Char('C') => {
                    self.open_input(
                        InputPurpose::CutoverTarget,
                        "输入割接时间（如 00:00:00、2026-12-24 02:00:00）或时长（如 15m）",
                        "00:00:00".to_string(),
                    );
                }
                KeyCode::Char('x') | KeyCode::Char('X') => {
                    self.cutover.active = false;
                    self.status_msg = "已结束割接倒计时".to_string();
                }
                KeyCode::Char('a') | KeyCode::Char('A') => {
                    self.open_input(
                        InputPurpose::AddWorldTz,
                        "添加世界时钟（IANA 或 UTC±偏移，可用 =备注，如 Europe/Frankfurt=法兰克福POP）",
                        "Europe/Frankfurt=法兰克福POP".to_string(),
                    );
                }
                KeyCode::Char('d') | KeyCode::Char('D') => {
                    if self.world_selected < self.world_zones.len() && self.world_zones.len() > 1 {
                        let removed = self.world_zones.remove(self.world_selected);
                        self.world_selected =
                            self.world_selected.min(self.world_zones.len().saturating_sub(1));
                        self.status_msg = format!("已移除世界时钟：{}", removed.1);
                    }
                }
                KeyCode::Down | KeyCode::Char('j') => {
                    if !self.world_zones.is_empty() {
                        self.world_selected = (self.world_selected + 1) % self.world_zones.len();
                    }
                }
                KeyCode::Up | KeyCode::Char('k') => {
                    if !self.world_zones.is_empty() {
                        self.world_selected =
                            (self.world_selected + self.world_zones.len() - 1) % self.world_zones.len();
                    }
                }
                KeyCode::Char(' ') => self.toggle_stopwatch(),
                KeyCode::Char('l') => self.add_lap(None),
                KeyCode::Char('L') => {
                    self.open_input(
                        InputPurpose::LapNote,
                        "输入里程碑打点备注（留空使用默认序号）",
                        String::new(),
                    );
                }
                KeyCode::Char('r') | KeyCode::Char('R') => {
                    self.sw_running = false;
                    self.sw_accum_ms = 0;
                    self.sw_started = None;
                    self.sw_laps.clear();
                    self.status_msg = "割接秒表与打点已归零".to_string();
                }
                _ => {}
            },
            Tab::MultiPing => match code {
                KeyCode::Char(' ') | KeyCode::Enter => self.toggle_multi_ping(),
                KeyCode::Char('a') | KeyCode::Char('A') => {
                    self.open_input(
                        InputPurpose::MultiPingAdd,
                        "输入新增目标（IP / 域名 / host:port）",
                        String::new(),
                    );
                }
                KeyCode::Char('c') | KeyCode::Char('C') => {
                    for r in &mut self.mp_rows {
                        r.sent = 0;
                        r.ok = 0;
                        r.last_ok = None;
                        r.last_rtt_ms = None;
                        r.avg_rtt_ms = None;
                        r.note = "已归零".to_string();
                    }
                    self.status_msg = "多 Ping 统计已归零".to_string();
                }
                _ => {}
            },
            Tab::LogViewer => match code {
                KeyCode::Char('o') | KeyCode::Char('O') => {
                    self.open_input(
                        InputPurpose::LogOpenPath,
                        "输入本地日志/配置文件路径（支持 GBK / UTF-8 / UTF-16）",
                        self.log_path.clone(),
                    );
                }
                KeyCode::Char('/') => {
                    self.open_input(
                        InputPurpose::LogFilterQuery,
                        "输入流式检索词（空串退出过滤）",
                        self.log_query.clone(),
                    );
                }
                KeyCode::Char('m') | KeyCode::Char('M') => {
                    self.log_mode = match self.log_mode.as_str() {
                        "or" => "and".to_string(),
                        "and" => "regex".to_string(),
                        _ => "or".to_string(),
                    };
                    self.status_msg = format!("日志匹配模式已切换为：{}", self.log_mode.to_uppercase());
                }
                KeyCode::Down | KeyCode::Char('j') => {
                    self.log_scroll = self.log_scroll.saturating_add(1);
                }
                KeyCode::Up | KeyCode::Char('k') => {
                    self.log_scroll = self.log_scroll.saturating_sub(1);
                }
                KeyCode::PageDown => {
                    self.log_scroll = self.log_scroll.saturating_add(20);
                }
                KeyCode::PageUp => {
                    self.log_scroll = self.log_scroll.saturating_sub(20);
                }
                _ => {}
            },
        }
    }
}

pub async fn run_tui(start_clock_tab: bool) -> i32 {
    if enable_raw_mode().is_err() {
        eprintln!("错误：当前环境不是交互式 TTY 终端，无法启动 netpulse tui。请使用子命令模式（运行 netpulse --help 查看）。");
        return crate::output::EXIT_BAD_ARGS;
    }
    let mut stdout = io::stdout();
    if execute!(stdout, EnterAlternateScreen).is_err() {
        let _ = disable_raw_mode();
        return crate::output::EXIT_BAD_ARGS;
    }
    let _guard = TerminalGuard;

    let backend = CrosstermBackend::new(stdout);
    let mut terminal = match Terminal::new(backend) {
        Ok(t) => t,
        Err(e) => {
            eprintln!("初始化终端失败：{e}");
            return crate::output::EXIT_NET_ERR;
        }
    };

    let (tx, mut rx) = mpsc::unbounded_channel();
    let initial_tab = if start_clock_tab { Tab::Clock } else { Tab::Overview };
    let mut app = TuiApp::new(tx, initial_tab);
    app.refresh_sysinfo();

    loop {
        while let Ok(msg) = rx.try_recv() {
            app.handle_bg(msg);
        }
        app.poll_periodic();

        if terminal.draw(|f| draw_ui(f, &app)).is_err() {
            break;
        }

        if event::poll(Duration::from_millis(80)).unwrap_or(false) {
            if let Ok(Event::Key(key)) = event::read() {
                if key.kind == KeyEventKind::Press {
                    app.handle_key(key.code, key.modifiers);
                }
            }
        }

        if app.should_quit {
            break;
        }
    }

    // Cleanly stop any background listeners/probes
    if let Some(h) = app.ping_task.take() {
        h.abort();
    }
    if let Some(h) = app.mp_task.take() {
        h.abort();
    }
    if app.trace_running {
        ping::native_traceroute_cancel();
    }
    if app.syslog_running {
        let _ = syslog::native_syslog_stop();
    }
    EXIT_OK
}

fn draw_ui(f: &mut Frame, app: &TuiApp) {
    let root = Layout::default()
        .direction(Direction::Vertical)
        .constraints([
            Constraint::Length(3), // Global precision clock header + tabs
            Constraint::Min(10),   // Active tab body
            Constraint::Length(2), // Status & keymap footer
        ])
        .split(f.area());

    draw_header(f, app, root[0]);

    match app.tab {
        Tab::Overview => draw_overview(f, app, root[1]),
        Tab::Ping => draw_ping(f, app, root[1]),
        Tab::Trace => draw_trace(f, app, root[1]),
        Tab::Scan => draw_scan(f, app, root[1]),
        Tab::TlsHttp => draw_tls_http(f, app, root[1]),
        Tab::Syslog => draw_syslog(f, app, root[1]),
        Tab::Clock => draw_clock(f, app, root[1]),
        Tab::MultiPing => draw_multi_ping(f, app, root[1]),
        Tab::LogViewer => draw_log_viewer(f, app, root[1]),
    }

    draw_footer(f, app, root[2]);

    if app.input_mode.is_some() {
        draw_input_modal(f, app);
    }
}

fn draw_header(f: &mut Frame, app: &TuiApp, area: Rect) {
    let now_ms = app.clock.now_utc_ms();
    let pri = format_world_clock(now_ms, &app.primary_tz, None, Some(&app.primary_tz), app.use_12h);
    let utc = format_world_clock(now_ms, "UTC", None, Some(&app.primary_tz), false);

    let clock_text = match (pri, utc) {
        (Ok(p), Ok(u)) => format!(
            "{} {} ({}) │ UTC {} ",
            p.date, p.time, p.offset_label, u.time
        ),
        _ => String::new(),
    };

    let mut title_spans = vec![
        Span::styled(
            format!(" NetPulse v{} ", env!("CARGO_PKG_VERSION")),
            Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD),
        ),
        Span::styled(
            format!("[{}] ", app.clock.source_badge()),
            Style::default().fg(Color::DarkGray),
        ),
        Span::styled(
            clock_text,
            Style::default().fg(Color::White).add_modifier(Modifier::BOLD),
        ),
    ];

    if app.cutover.active {
        let delta = app.cutover.target_utc_ms - now_ms;
        let (cd_str, cd_color) = if delta > 0 {
            let secs = ((delta + 999) / 1000) as u64;
            let color = if secs <= 60 {
                Color::Red
            } else if secs <= 600 {
                Color::Yellow
            } else {
                Color::Cyan
            };
            (format!("⏱ 割接 T-{} ", format_hms(secs)), color)
        } else {
            let secs = delta.unsigned_abs() / 1000;
            let color = if app.cutover.window_end_utc_ms.is_some_and(|e| now_ms >= e) {
                Color::Red
            } else if app.cutover.rollback_utc_ms.is_some_and(|r| now_ms >= r) {
                Color::Yellow
            } else {
                Color::Green
            };
            (format!("⏱ 割接 T+{} ", format_hms(secs)), color)
        };
        title_spans.push(Span::styled(
            cd_str,
            Style::default().fg(cd_color).add_modifier(Modifier::BOLD),
        ));
    }

    let titles: Vec<Line> = Tab::ALL.iter().map(|t| Line::from(t.title())).collect();
    let tabs = Tabs::new(titles)
        .block(
            Block::default()
                .borders(Borders::ALL)
                .title(Line::from(title_spans)),
        )
        .select(app.tab as usize)
        .highlight_style(
            Style::default()
                .fg(Color::Black)
                .bg(Color::Cyan)
                .add_modifier(Modifier::BOLD),
        );
    f.render_widget(tabs, area);
}

fn draw_overview(f: &mut Frame, app: &TuiApp, area: Rect) {
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(5), Constraint::Min(6)])
        .split(area);

    if let Some(ref sys) = app.sysinfo {
        let proxy_txt = if sys.proxy.http_enabled || sys.proxy.https_enabled {
            sys.proxy
                .http_proxy
                .clone()
                .or(sys.proxy.https_proxy.clone())
                .unwrap_or_else(|| "已开启".into())
        } else {
            "直连 (无代理)".into()
        };
        let summary = Paragraph::new(vec![
            Line::from(vec![
                Span::styled(" 主机: ", Style::default().fg(Color::DarkGray)),
                Span::styled(&sys.hostname, Style::default().fg(Color::White).add_modifier(Modifier::BOLD)),
                Span::raw("   "),
                Span::styled("主 IPv4: ", Style::default().fg(Color::DarkGray)),
                Span::styled(
                    sys.primary_ipv4.as_deref().unwrap_or("-"),
                    Style::default().fg(Color::Green).add_modifier(Modifier::BOLD),
                ),
                Span::raw("   "),
                Span::styled("网段 CIDR: ", Style::default().fg(Color::DarkGray)),
                Span::styled(
                    sys.primary_cidr.as_deref().unwrap_or("-"),
                    Style::default().fg(Color::Cyan),
                ),
            ]),
            Line::from(vec![
                Span::styled(" 网关: ", Style::default().fg(Color::DarkGray)),
                Span::styled(sys.default_gateway.as_deref().unwrap_or("-"), Style::default().fg(Color::Yellow)),
                Span::raw("   "),
                Span::styled("代理: ", Style::default().fg(Color::DarkGray)),
                Span::raw(proxy_txt),
                Span::raw("   "),
                Span::styled("ARP 邻居: ", Style::default().fg(Color::DarkGray)),
                Span::raw(format!("{} 条", sys.arp_entries.len())),
                Span::raw("   "),
                Span::styled("监听端口: ", Style::default().fg(Color::DarkGray)),
                Span::raw(format!(
                    "{} 条",
                    app.routes_ports
                        .as_ref()
                        .map(|r| r.listening_ports.len())
                        .unwrap_or(0)
                )),
            ]),
        ])
        .block(Block::default().borders(Borders::ALL).title(" 本机网络状态概览 (按 r 刷新) "));
        f.render_widget(summary, chunks[0]);

        let bottom = Layout::default()
            .direction(Direction::Horizontal)
            .constraints([Constraint::Percentage(55), Constraint::Percentage(45)])
            .split(chunks[1]);

        let nic_rows: Vec<Row> = sys
            .interfaces
            .iter()
            .filter(|n| !n.is_loopback)
            .map(|n| {
                Row::new(vec![
                    Cell::from(n.name.clone()),
                    Cell::from(n.ipv4.clone().unwrap_or_else(|| "-".into())),
                    Cell::from(n.ipv4_cidr.clone().unwrap_or_else(|| "-".into())),
                    Cell::from(n.mac.clone().unwrap_or_else(|| "-".into())),
                ])
            })
            .collect();
        let nic_tbl = Table::new(
            nic_rows,
            [
                Constraint::Length(12),
                Constraint::Length(16),
                Constraint::Length(18),
                Constraint::Min(17),
            ],
        )
        .header(
            Row::new(["网卡", "IPv4", "网段 CIDR", "MAC"])
                .style(Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD)),
        )
        .block(Block::default().borders(Borders::ALL).title(" 本地活动网卡 "));
        f.render_widget(nic_tbl, bottom[0]);

        let port_rows: Vec<Row> = app
            .routes_ports
            .as_ref()
            .map(|rp| {
                rp.listening_ports
                    .iter()
                    .take(25)
                    .map(|p| {
                        Row::new(vec![
                            Cell::from(p.proto.clone()),
                            Cell::from(p.port.to_string()),
                            Cell::from(p.local_addr.clone()),
                            Cell::from(if p.process_name.is_empty() { "-".into() } else { p.process_name.clone() }),
                        ])
                    })
                    .collect()
            })
            .unwrap_or_default();
        let port_tbl = Table::new(
            port_rows,
            [
                Constraint::Length(6),
                Constraint::Length(7),
                Constraint::Length(16),
                Constraint::Min(10),
            ],
        )
        .header(
            Row::new(["协议", "端口", "监听地址", "进程"])
                .style(Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD)),
        )
        .block(Block::default().borders(Borders::ALL).title(" 本机监听端口 (前 25) "));
        f.render_widget(port_tbl, bottom[1]);
    } else {
        let p = Paragraph::new("正在采集本机网络环境信息…")
            .block(Block::default().borders(Borders::ALL).title(" 网络概览 "));
        f.render_widget(p, area);
    }
}

fn draw_ping(f: &mut Frame, app: &TuiApp, area: Rect) {
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([
            Constraint::Length(3),
            Constraint::Length(7),
            Constraint::Min(5),
        ])
        .split(area);

    let loss = if app.ping_sent == 0 {
        0.0
    } else {
        ((app.ping_sent - app.ping_ok) as f64 / app.ping_sent as f64) * 100.0
    };
    let valid_rtts: Vec<u64> = app.ping_rtts.iter().copied().filter(|&v| v > 0).collect();
    let avg = if valid_rtts.is_empty() {
        "-".into()
    } else {
        format!(
            "{:.1}ms",
            valid_rtts.iter().sum::<u64>() as f64 / valid_rtts.len() as f64
        )
    };
    let mode_lbl = if app.ping_mode_tcp { "TCPing" } else { "ICMP Ping" };
    let state_lbl = if app.ping_running { "运行中" } else { "已停止" };

    let header = Paragraph::new(Line::from(vec![
        Span::styled(format!(" 模式: {mode_lbl} "), Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD)),
        Span::raw(format!("│ 目标: {} │ 状态: {} │ 已发 {} / 成功 {} / 丢包 {:.1}% │ 平均 RTT {}",
            app.ping_target, state_lbl, app.ping_sent, app.ping_ok, loss, avg)),
    ]))
    .block(Block::default().borders(Borders::ALL).title(" 连通性实时探测 ([Space]启停 [i]改目标 [m]切Ping/TCPing) "));
    f.render_widget(header, chunks[0]);

    let spark = Sparkline::default()
        .block(Block::default().borders(Borders::ALL).title(" RTT 实时波形 (ms) "))
        .data(&app.ping_rtts)
        .style(Style::default().fg(Color::Green));
    f.render_widget(spark, chunks[1]);

    let items: Vec<ListItem> = app
        .ping_logs
        .iter()
        .take(chunks[2].height.saturating_sub(2) as usize)
        .map(|s| {
            let color = if s.contains("OK") || s.contains("OPEN") {
                Color::Green
            } else {
                Color::Red
            };
            ListItem::new(Line::styled(s.as_str(), Style::default().fg(color)))
        })
        .collect();
    let list = List::new(items).block(Block::default().borders(Borders::ALL).title(" 探测日志 "));
    f.render_widget(list, chunks[2]);
}

fn draw_trace(f: &mut Frame, app: &TuiApp, area: Rect) {
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(3), Constraint::Min(6)])
        .split(area);

    let probing_txt = match (app.trace_running, app.trace_probing_hop) {
        (true, Some(h)) => format!("正在探测第 {h} 跳…"),
        (true, None) => "追踪进行中…".to_string(),
        _ => "就绪".to_string(),
    };
    let top = Paragraph::new(format!(
        " 目标: {}   │   状态: {}   │   {}",
        app.trace_target,
        probing_txt,
        app.trace_note.as_deref().unwrap_or("")
    ))
    .block(Block::default().borders(Borders::ALL).title(" 逐跳流式路由追踪 ([Enter]开始 [i]改目标 [x]取消) "));
    f.render_widget(top, chunks[0]);

    let rows: Vec<Row> = app
        .trace_hops
        .iter()
        .map(|h| {
            let style = if h.reached {
                Style::default().fg(Color::Green).add_modifier(Modifier::BOLD)
            } else if h.timed_out {
                Style::default().fg(Color::DarkGray)
            } else {
                Style::default().fg(Color::White)
            };
            let samples = if h.rtts_ms.is_empty() {
                "*".to_string()
            } else {
                h.rtts_ms
                    .iter()
                    .map(|v| format!("{v:.1}ms"))
                    .collect::<Vec<_>>()
                    .join(" / ")
            };
            Row::new(vec![
                Cell::from(format!("{:>2}", h.hop)),
                Cell::from(h.ip.clone().unwrap_or_else(|| "* * *".into())),
                Cell::from(h.avg_ms.map(|v| format!("{v:.2} ms")).unwrap_or_else(|| "超时".into())),
                Cell::from(samples),
                Cell::from(if h.reached {
                    "已达目标"
                } else if h.timed_out {
                    "星号/禁回包"
                } else {
                    "中转"
                }),
            ])
            .style(style)
        })
        .collect();

    let tbl = Table::new(
        rows,
        [
            Constraint::Length(5),
            Constraint::Length(18),
            Constraint::Length(12),
            Constraint::Min(18),
            Constraint::Length(12),
        ],
    )
    .header(
        Row::new(["跳", "节点 IP", "平均延迟", "各次采样", "状态"])
            .style(Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD)),
    )
    .block(Block::default().borders(Borders::ALL).title(" 路径节点 "));
    f.render_widget(tbl, chunks[1]);
}

fn draw_scan(f: &mut Frame, app: &TuiApp, area: Rect) {
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(3), Constraint::Min(6)])
        .split(area);

    let (mode_name, target_str) = if app.scan_mode_port {
        ("TCP 端口扫描", app.port_host.as_str())
    } else {
        ("局域网设备扫描", app.lan_cidr.as_str())
    };
    let hdr = Paragraph::new(format!(
        " 模式: {mode_name}   │   目标: {target_str}   │   状态: {}",
        if app.scan_running { "高并发扫描中…" } else { "就绪" }
    ))
    .block(Block::default().borders(Borders::ALL).title(" 局域网 / 端口扫描 ([Enter]开始 [m]切模式 [i]改目标 [↑/↓]滚动) "));
    f.render_widget(hdr, chunks[0]);

    if app.scan_mode_port {
        let rows: Vec<Row> = app
            .port_result
            .as_ref()
            .map(|r| {
                r.open_ports
                    .iter()
                    .skip(app.scan_scroll)
                    .map(|p| {
                        Row::new(vec![
                            Cell::from(p.port.to_string()),
                            Cell::from(p.service.clone()),
                            Cell::from(format!("{:.2} ms", p.rtt_ms)),
                            Cell::from(p.banner.clone().unwrap_or_else(|| "-".into())),
                        ])
                    })
                    .collect()
            })
            .unwrap_or_default();
        let tbl = Table::new(
            rows,
            [
                Constraint::Length(8),
                Constraint::Length(14),
                Constraint::Length(12),
                Constraint::Min(20),
            ],
        )
        .header(
            Row::new(["端口", "服务", "RTT", "Banner"])
                .style(Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD)),
        )
        .block(Block::default().borders(Borders::ALL).title(" 开放端口列表 "));
        f.render_widget(tbl, chunks[1]);
    } else {
        let rows: Vec<Row> = app
            .lan_result
            .as_ref()
            .map(|r| {
                r.hosts
                    .iter()
                    .skip(app.scan_scroll)
                    .map(|h| {
                        let vendor = h
                            .mac
                            .as_deref()
                            .and_then(offline::lookup_oui_vendor)
                            .unwrap_or_else(|| "-".into());
                        let ports = h
                            .open_ports
                            .iter()
                            .map(u16::to_string)
                            .collect::<Vec<_>>()
                            .join(",");
                        Row::new(vec![
                            Cell::from(h.ip.clone()),
                            Cell::from(h.mac.clone().unwrap_or_else(|| "-".into())),
                            Cell::from(vendor),
                            Cell::from(h.rtt_ms.map(|v| format!("{v:.1}ms")).unwrap_or_else(|| "-".into())),
                            Cell::from(if ports.is_empty() { "-".into() } else { ports }),
                        ])
                    })
                    .collect()
            })
            .unwrap_or_default();
        let tbl = Table::new(
            rows,
            [
                Constraint::Length(16),
                Constraint::Length(18),
                Constraint::Length(18),
                Constraint::Length(10),
                Constraint::Min(14),
            ],
        )
        .header(
            Row::new(["IP 地址", "MAC", "厂商 (OUI)", "RTT", "开放端口"])
                .style(Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD)),
        )
        .block(Block::default().borders(Borders::ALL).title(" 在线局域网设备 "));
        f.render_widget(tbl, chunks[1]);
    }
}

fn draw_tls_http(f: &mut Frame, app: &TuiApp, area: Rect) {
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(3), Constraint::Min(6)])
        .split(area);

    let (mode_name, target_str) = if app.inspect_mode_http {
        ("HTTP 瀑布耗时", app.http_url.as_str())
    } else {
        ("TLS 证书链检测", app.tls_host.as_str())
    };
    let hdr = Paragraph::new(format!(
        " 模式: {mode_name}   │   目标: {target_str}   │   状态: {}",
        if app.inspect_running { "探测中…" } else { "就绪" }
    ))
    .block(Block::default().borders(Borders::ALL).title(" TLS / HTTP 深度诊断 ([Enter]开始 [m]切模式 [i]改目标) "));
    f.render_widget(hdr, chunks[0]);

    if app.inspect_mode_http {
        let body = if let Some(ref res) = app.http_result {
            if let Some(h) = res.hops.last() {
                vec![
                    Line::from(format!(" 最终 URL  : {}", res.final_url)),
                    Line::from(format!(
                        " HTTP 状态 : {} ({})  |  IP: {}  |  体积: {} bytes  |  跳数: {}",
                        h.status, h.status_text, h.resolved_ip, h.body_bytes, res.hops.len()
                    )),
                    Line::from(""),
                    Line::from(format!(" DNS 解析  : {:>7.2} ms", h.dns_ms)),
                    Line::from(format!(" TCP 建连  : {:>7.2} ms", h.tcp_ms)),
                    Line::from(format!(" TLS 握手  : {:>7.2} ms", h.tls_ms)),
                    Line::from(format!(" 首字 TTFB : {:>7.2} ms", h.ttfb_ms)),
                    Line::from(format!(" 内容下载  : {:>7.2} ms", h.download_ms)),
                    Line::from(Span::styled(
                        format!(" 全链路耗时: {:>7.2} ms", res.total_ms),
                        Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD),
                    )),
                ]
            } else {
                vec![Line::from(format!(" 完成：{} (总耗时 {:.2} ms)", res.final_url, res.total_ms))]
            }
        } else {
            vec![Line::from(" 按 Enter 开始探测 HTTP 各阶段耗时")]
        };
        let p = Paragraph::new(body)
            .block(Block::default().borders(Borders::ALL).title(" HTTP 瀑布耗时详情 "))
            .wrap(Wrap { trim: false });
        f.render_widget(p, chunks[1]);
    } else {
        let body = if let Some(ref t) = app.tls_result {
            let mut lines = vec![
                Line::from(format!(" 目标与 IP : {} ({}:{})", t.host, t.resolved_ip, t.port)),
                Line::from(format!(
                    " 协议套件  : {} / {}  |  TCP {:.1}ms / TLS {:.1}ms  |  校验: {}",
                    t.protocol_version,
                    t.cipher_suite,
                    t.tcp_ms,
                    t.tls_ms,
                    if t.chain_trusted { "可信" } else { "异常" }
                )),
            ];
            if let Some(leaf) = t.chain.first() {
                lines.push(Line::from(format!(" 主体 CN   : {}", leaf.subject)));
                lines.push(Line::from(format!(" 颁发机构  : {}", leaf.issuer)));
                lines.push(Line::from(Span::styled(
                    format!(
                        " 有效期    : {} → {} (剩余 {} 天)",
                        leaf.not_before, leaf.not_after, leaf.days_remaining
                    ),
                    Style::default().fg(if leaf.days_remaining <= 15 {
                        Color::Red
                    } else {
                        Color::Green
                    }),
                )));
                lines.push(Line::from(format!(" SAN 域名  : {}", leaf.sans.join(", "))));
                lines.push(Line::from(format!(" SHA-256   : {}", leaf.sha256_fingerprint)));
            }
            lines
        } else {
            vec![Line::from(" 按 Enter 开始握手解析 TLS 证书链")]
        };
        let p = Paragraph::new(body)
            .block(Block::default().borders(Borders::ALL).title(" TLS 证书链详情 "))
            .wrap(Wrap { trim: false });
        f.render_widget(p, chunks[1]);
    }
}

fn draw_syslog(f: &mut Frame, app: &TuiApp, area: Rect) {
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([Constraint::Length(3), Constraint::Min(6)])
        .split(area);

    let top = Paragraph::new(format!(
        " 监听状态: {}   │   端口: UDP/TCP {}   │   已收日志: {} 条",
        if app.syslog_running { "运行中" } else { "未启动" },
        app.syslog_port,
        app.syslog_entries.len()
    ))
    .block(Block::default().borders(Borders::ALL).title(" Syslog 实时接收器 ([s]启停 [t]发测试包 [c]清空 [↑/↓]滚动) "));
    f.render_widget(top, chunks[0]);

    let items: Vec<ListItem> = app
        .syslog_entries
        .iter()
        .skip(app.syslog_scroll)
        .take(chunks[1].height.saturating_sub(2) as usize)
        .map(|e| {
            let color = match e.severity {
                0..=3 => Color::Red,
                4 => Color::Yellow,
                5 => Color::Cyan,
                _ => Color::Gray,
            };
            let ts = e.timestamp_text.as_deref().unwrap_or("-");
            let app_nm = e.app_name.as_deref().unwrap_or("-");
            let line = format!(
                "[{}] {:<6} {:<15} {} {}",
                ts,
                syslog_sev_label(e.severity),
                e.source_ip,
                app_nm,
                e.message
            );
            ListItem::new(Line::styled(line, Style::default().fg(color)))
        })
        .collect();
    let list = List::new(items).block(Block::default().borders(Borders::ALL).title(" 实时日志流 "));
    f.render_widget(list, chunks[1]);
}

fn draw_clock(f: &mut Frame, app: &TuiApp, area: Rect) {
    let vert = Layout::default()
        .direction(Direction::Vertical)
        .constraints([
            Constraint::Min(10),   // Top: Primary clock + World clocks
            Constraint::Length(5), // Middle: Cutover countdown & window progress
            Constraint::Length(8), // Bottom: Stopwatch & Laps
        ])
        .split(area);

    let top = Layout::default()
        .direction(Direction::Horizontal)
        .constraints([Constraint::Percentage(42), Constraint::Percentage(58)])
        .split(vert[0]);

    let now_ms = app.clock.now_utc_ms();
    let pri = format_world_clock(now_ms, &app.primary_tz, None, Some(&app.primary_tz), app.use_12h);
    let utc = format_world_clock(now_ms, "UTC", None, Some(&app.primary_tz), false);

    let mut pri_lines = Vec::new();
    if let Ok(p) = pri {
        pri_lines.push(Line::from(Span::styled(
            format!(" {} ({})", p.tz, p.offset_label),
            Style::default().fg(Color::Cyan),
        )));
        pri_lines.push(Line::from(""));
        pri_lines.push(Line::from(Span::styled(
            format!("    {}", p.time),
            Style::default()
                .fg(Color::White)
                .add_modifier(Modifier::BOLD),
        )));
        pri_lines.push(Line::from(""));
        pri_lines.push(Line::from(format!(" {} {}", p.date, p.weekday)));
    }
    if let Ok(u) = utc {
        pri_lines.push(Line::from(Span::styled(
            format!(" UTC 标准时间: {} ({})", u.time, u.date),
            Style::default().fg(Color::DarkGray),
        )));
    }
    pri_lines.push(Line::from(Span::styled(
        format!(
            " 时间源: {} │ 响铃: {}",
            app.clock.source_badge(),
            if app.bell_enabled { "开" } else { "静音" }
        ),
        Style::default().fg(Color::Yellow),
    )));

    let pri_box = Paragraph::new(pri_lines)
        .block(
            Block::default()
                .borders(Borders::ALL)
                .title(" 主时钟 ([n]NTP校时 [z]自定义 [t]回系统 [p]切时区 [+/-]±10s) "),
        );
    f.render_widget(pri_box, top[0]);

    let world_rows: Vec<Row> = app
        .world_zones
        .iter()
        .enumerate()
        .map(|(i, (tz, lbl))| {
            let entry = format_world_clock(now_ms, tz, Some(lbl), Some(&app.primary_tz), app.use_12h);
            let sel = i == app.world_selected;
            let base_style = if sel {
                Style::default().bg(Color::DarkGray).fg(Color::White)
            } else {
                Style::default()
            };
            match entry {
                Ok(e) => Row::new(vec![
                    Cell::from(e.label),
                    Cell::from(e.time),
                    Cell::from(format!("{} ({})", e.day_relation, e.diff_label)),
                    Cell::from(if e.is_night { "夜间" } else { "白天" }),
                ])
                .style(base_style),
                Err(_) => Row::new(vec![
                    Cell::from(lbl.clone()),
                    Cell::from("-"),
                    Cell::from("-"),
                    Cell::from("-"),
                ])
                .style(base_style),
            }
        })
        .collect();
    let world_tbl = Table::new(
        world_rows,
        [
            Constraint::Min(16),
            Constraint::Length(12),
            Constraint::Length(12),
            Constraint::Length(6),
        ],
    )
    .header(
        Row::new(["城市/时区", "当前时间", "相对主时钟", "时段"])
            .style(Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD)),
    )
    .block(
        Block::default()
            .borders(Borders::ALL)
            .title(" 世界时间 ([a]添加 [d]删除 [↑/↓]选择 [h]12/24H) "),
    );
    f.render_widget(world_tbl, top[1]);

    // Middle: Cutover Countdown & Window Gauge
    if app.cutover.active {
        let delta = app.cutover.target_utc_ms - now_ms;
        let (label, color, ratio) = if delta > 0 {
            let secs = ((delta + 999) / 1000) as u64;
            let c = if secs <= 60 {
                Color::Red
            } else if secs <= 600 {
                Color::Yellow
            } else {
                Color::Cyan
            };
            let r = (1.0 - (secs as f64 / 3600.0).min(1.0)).clamp(0.0, 1.0);
            (
                format!(
                    " {} ({})  >>>  T - {}  <<< ",
                    app.cutover.label,
                    app.cutover.target_tz,
                    format_hms(secs)
                ),
                c,
                r,
            )
        } else {
            let secs = delta.unsigned_abs() / 1000;
            let (c, status) = if app.cutover.window_end_utc_ms.is_some_and(|e| now_ms >= e) {
                (Color::Red, "已超窗口!")
            } else if app.cutover.rollback_utc_ms.is_some_and(|r| now_ms >= r) {
                (Color::Yellow, "已达回退线!")
            } else {
                (Color::Green, "割接进行中")
            };
            let r = if let Some(end) = app.cutover.window_end_utc_ms {
                let total = (end - app.cutover.target_utc_ms).max(1) as f64;
                ((now_ms - app.cutover.target_utc_ms) as f64 / total).clamp(0.0, 1.0)
            } else {
                1.0
            };
            (
                format!(
                    " {}  >>>  T + {}  <<<  [{}] ",
                    app.cutover.label,
                    format_hms(secs),
                    status
                ),
                c,
                r,
            )
        };
        let gauge = Gauge::default()
            .block(
                Block::default()
                    .borders(Borders::ALL)
                    .title(" 割接倒计时 ([c]设定目标/时长 [x]停止 [b]静音/响铃) "),
            )
            .gauge_style(Style::default().fg(color).add_modifier(Modifier::BOLD))
            .ratio(ratio)
            .label(label);
        f.render_widget(gauge, vert[1]);
    } else {
        let idle = Paragraph::new(" 尚未设定割接倒计时 — 按 [c] 输入目标时刻（如 00:00:00）或时长（如 15m），切到 Ping/路由追踪 时顶栏仍持续显示 ")
            .alignment(Alignment::Center)
            .block(
                Block::default()
                    .borders(Borders::ALL)
                    .title(" 割接倒计时 ([c]设定 [b]静音/响铃) "),
            );
        f.render_widget(idle, vert[1]);
    }

    // Bottom: Stopwatch & Laps
    let sw_chunks = Layout::default()
        .direction(Direction::Horizontal)
        .constraints([Constraint::Length(34), Constraint::Min(30)])
        .split(vert[2]);

    let sw_box = Paragraph::new(vec![
        Line::from(""),
        Line::from(Span::styled(
            format!("   {}", format_stopwatch_ms(app.sw_elapsed_ms())),
            Style::default()
                .fg(if app.sw_running { Color::Green } else { Color::White })
                .add_modifier(Modifier::BOLD),
        )),
        Line::from(format!(
            "   状态: {} │ 打点: {} 条",
            if app.sw_running { "运行中" } else { "待机" },
            app.sw_laps.len()
        )),
    ])
    .block(
        Block::default()
            .borders(Borders::ALL)
            .title(" 割接秒表 ([Space]启停 [r]归零) "),
    );
    f.render_widget(sw_box, sw_chunks[0]);

    let lap_items: Vec<ListItem> = if app.sw_laps.is_empty() {
        vec![ListItem::new(" 按 [l] 快速打点，或 [L] 输入备注打点")]
    } else {
        app.sw_laps
            .iter()
            .take(5)
            .map(|l| {
                ListItem::new(format!(
                    " #{:<2} {}  T+{} (+{})  {}",
                    l.idx,
                    l.wall,
                    format_stopwatch_ms(l.elapsed_ms),
                    format_stopwatch_ms(l.delta_ms),
                    l.note
                ))
            })
            .collect()
    };
    let lap_list = List::new(lap_items).block(
        Block::default()
            .borders(Borders::ALL)
            .title(" 里程碑打点 ([l]快打 [L]备注打点) "),
    );
    f.render_widget(lap_list, sw_chunks[1]);
}

fn draw_multi_ping(f: &mut Frame, app: &TuiApp, area: Rect) {
    let online = app.mp_rows.iter().filter(|r| r.last_ok == Some(true)).count();
    let offline = app.mp_rows.iter().filter(|r| r.last_ok == Some(false)).count();
    let title = format!(
        " 多目标红绿灯 Ping 墙 ({}) — 在线:{} 离线:{}  [Space/Enter]启停  [a]添加目标  [c]归零 ",
        if app.mp_running { "运行中" } else { "待机" },
        online,
        offline
    );

    let header = Row::new(["状态", "目标", "通/发", "丢包%", "最近", "均值", "说明"])
        .style(Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD));

    let rows: Vec<Row> = app
        .mp_rows
        .iter()
        .map(|r| {
            let (badge, color) = match r.last_ok {
                Some(true) => ("● 在线", Color::Green),
                Some(false) => ("● 离线", Color::Red),
                None => ("○ 待检", Color::DarkGray),
            };
            let loss = if r.sent > 0 {
                format!("{:.0}%", ((r.sent - r.ok) as f64 / r.sent as f64) * 100.0)
            } else {
                "-".to_string()
            };
            let last_ms = r
                .last_rtt_ms
                .map(|v| format!("{v:.1}ms"))
                .unwrap_or_else(|| "-".to_string());
            let avg_ms = r
                .avg_rtt_ms
                .map(|v| format!("{v:.1}ms"))
                .unwrap_or_else(|| "-".to_string());
            Row::new(vec![
                Cell::from(badge).style(Style::default().fg(color).add_modifier(Modifier::BOLD)),
                Cell::from(r.target.clone()),
                Cell::from(format!("{}/{}", r.ok, r.sent)),
                Cell::from(loss),
                Cell::from(last_ms),
                Cell::from(avg_ms),
                Cell::from(r.note.clone()).style(Style::default().fg(Color::DarkGray)),
            ])
        })
        .collect();

    let table = Table::new(
        rows,
        [
            Constraint::Length(10),
            Constraint::Length(24),
            Constraint::Length(10),
            Constraint::Length(8),
            Constraint::Length(10),
            Constraint::Length(10),
            Constraint::Min(20),
        ],
    )
    .header(header)
    .block(Block::default().borders(Borders::ALL).title(title));
    f.render_widget(table, area);
}

fn draw_log_viewer(f: &mut Frame, app: &TuiApp, area: Rect) {
    let title = match &app.log_meta {
        Some(m) => {
            let filt = if let Some(cnt) = app.log_total_matched {
                format!(" · 筛选[{}]='{}' 命中 {} 行", app.log_mode.to_uppercase(), app.log_query, cnt)
            } else {
                String::new()
            };
            format!(
                " 大日志工作台: {} ({} 行 · {}){}  [o]打开 [/]过滤 [m]模式 [j/k/PgUp/PgDn]滚动 ",
                m.file_name, m.total_lines, m.charset_label, filt
            )
        }
        None => " 大日志工作台（Rust 流式直读，支持 GBK/UTF-8/UTF-16） — 按 [o] 输入文件路径打开 ".to_string(),
    };

    if app.log_lines.is_empty() {
        let p = Paragraph::new(" 尚未打开日志文件或过滤无匹配。\n 按 [o] 输入本地文件路径（如 /var/log/system.log），按 [/] 执行流式检索，按 [m] 切换 OR / AND / REGEX 模式。")
            .wrap(Wrap { trim: false })
            .block(Block::default().borders(Borders::ALL).title(title));
        f.render_widget(p, area);
        return;
    }

    let skip = app.log_scroll.min(app.log_lines.len().saturating_sub(1));
    let items: Vec<ListItem> = app
        .log_lines
        .iter()
        .skip(skip)
        .take(area.height.saturating_sub(2) as usize)
        .map(|row| {
            ListItem::new(Line::from(vec![
                Span::styled(
                    format!("{:>6} │ ", row.line_no),
                    Style::default().fg(Color::DarkGray),
                ),
                Span::raw(row.text.clone()),
            ]))
        })
        .collect();
    let list = List::new(items).block(Block::default().borders(Borders::ALL).title(title));
    f.render_widget(list, area);
}

fn draw_footer(f: &mut Frame, app: &TuiApp, area: Rect) {
    let footer = Paragraph::new(vec![
        Line::from(Span::styled(
            format!(" 状态: {}", app.status_msg),
            Style::default().fg(Color::Yellow),
        )),
        Line::from(Span::styled(
            " 全局键位: [1-9]切页  [Tab]下一页  [q / Ctrl+C]退出交互终端 ",
            Style::default().fg(Color::DarkGray),
        )),
    ]);
    f.render_widget(footer, area);
}

fn draw_input_modal(f: &mut Frame, app: &TuiApp) {
    let area = f.area();
    let w = area.width.saturating_sub(8).min(72);
    let h = 5;
    let x = area.x + (area.width.saturating_sub(w)) / 2;
    let y = area.y + (area.height.saturating_sub(h)) / 2;
    let popup = Rect::new(x, y, w, h);

    f.render_widget(Clear, popup);
    let p = Paragraph::new(format!(" > {}_", app.input_buf))
        .style(Style::default().fg(Color::White))
        .block(
            Block::default()
                .borders(Borders::ALL)
                .border_style(Style::default().fg(Color::Cyan))
                .title(format!(" {} (Enter 确认 / Esc 取消) ", app.input_prompt)),
        );
    f.render_widget(p, popup);
}

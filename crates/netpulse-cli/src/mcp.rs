//! Read-only Model Context Protocol (MCP) stdio JSON-RPC 2.0 server (`netpulse mcp`).
//!
//! Security boundary:
//! - Strictly read-only network diagnostics and offline engineering tools.
//! - Never accesses Vault credentials, never executes SSH/Telnet/Serial commands,
//!   never modifies NIC/system state, and never writes files to disk.
//! - Secrets inside config-lint snippets are redacted before serialization.
//! - stdout is reserved exclusively for JSON-RPC 2.0 frames.

use std::collections::{BTreeMap, BTreeSet};
use std::io::{self, BufRead, Write};
use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use netpulse_core::config_lint;
use netpulse_core::log_reader::{self, LogFilterRequest};
use netpulse_core::net::{http_timing, ping, routes_ports, shark, sysinfo, tls_cert};
use netpulse_core::offline;

use crate::output::EXIT_OK;

const SUPPORTED_VERSIONS: &[&str] = &["2025-03-26", "2024-11-05"];
const DEFAULT_PROTOCOL_VERSION: &str = "2024-11-05";

#[derive(Debug, Deserialize)]
struct JsonRpcRequest {
    #[allow(dead_code)]
    jsonrpc: Option<String>,
    #[serde(default)]
    id: Option<Value>,
    method: String,
    #[serde(default)]
    params: Value,
}

#[derive(Debug, Serialize)]
struct JsonRpcResponse {
    jsonrpc: &'static str,
    id: Value,
    #[serde(skip_serializing_if = "Option::is_none")]
    result: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<JsonRpcError>,
}

#[derive(Debug, Serialize)]
struct JsonRpcError {
    code: i64,
    message: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    data: Option<Value>,
}

impl JsonRpcResponse {
    fn ok(id: Value, result: Value) -> Self {
        Self {
            jsonrpc: "2.0",
            id,
            result: Some(result),
            error: None,
        }
    }

    fn err(id: Value, code: i64, message: impl Into<String>) -> Self {
        Self {
            jsonrpc: "2.0",
            id,
            result: None,
            error: Some(JsonRpcError {
                code,
                message: message.into(),
                data: None,
            }),
        }
    }
}

/// Entrypoint for `netpulse mcp` — reads JSON-RPC 2.0 requests from stdin and writes responses to stdout.
pub async fn run_mcp_server() -> i32 {
    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut reader = io::BufReader::new(stdin.lock());
    let mut writer = io::BufWriter::new(stdout.lock());

    loop {
        let frame = match read_next_jsonrpc_message(&mut reader) {
            Ok(Some(raw)) => raw,
            Ok(None) => break, // clean EOF
            Err(e) => {
                eprintln!("[netpulse mcp] stdin read error: {e}");
                break;
            }
        };

        let trimmed = frame.trim();
        if trimmed.is_empty() {
            continue;
        }

        let response = match serde_json::from_str::<JsonRpcRequest>(trimmed) {
            Ok(req) => handle_request(req).await,
            Err(e) => Some(JsonRpcResponse::err(
                Value::Null,
                -32700,
                format!("Parse error: {e}"),
            )),
        };

        if let Some(resp) = response {
            if let Ok(line) = serde_json::to_string(&resp) {
                if writeln!(writer, "{line}").is_err() || writer.flush().is_err() {
                    break;
                }
            }
        }
    }

    EXIT_OK
}

/// Reads either a standard MCP newline-delimited JSON-RPC line or an optional
/// `Content-Length: N\r\n\r\n<body>` framed message.
fn read_next_jsonrpc_message<R: BufRead>(reader: &mut R) -> io::Result<Option<String>> {
    loop {
        let mut line = String::new();
        let n = reader.read_line(&mut line)?;
        if n == 0 {
            return Ok(None);
        }
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Some(rest) = trimmed.strip_prefix("Content-Length:") {
            let content_len: usize = rest.trim().parse().unwrap_or(0);
            // Consume remaining headers until empty line
            loop {
                let mut hdr = String::new();
                let hn = reader.read_line(&mut hdr)?;
                if hn == 0 || hdr.trim().is_empty() {
                    break;
                }
            }
            if content_len == 0 || content_len > 16 * 1024 * 1024 {
                return Ok(Some(String::new()));
            }
            let mut buf = vec![0u8; content_len];
            reader.read_exact(&mut buf)?;
            return Ok(Some(String::from_utf8_lossy(&buf).into_owned()));
        }
        return Ok(Some(line));
    }
}

async fn handle_request(req: JsonRpcRequest) -> Option<JsonRpcResponse> {
    // Notifications have no `id` and must not emit a response.
    if req.id.is_none() || req.method.starts_with("notifications/") {
        return None;
    }
    let id = req.id.unwrap_or(Value::Null);

    let resp = match req.method.as_str() {
        "initialize" => {
            let requested = req
                .params
                .get("protocolVersion")
                .and_then(Value::as_str)
                .unwrap_or(DEFAULT_PROTOCOL_VERSION);
            let version = if SUPPORTED_VERSIONS.contains(&requested) {
                requested
            } else {
                DEFAULT_PROTOCOL_VERSION
            };
            JsonRpcResponse::ok(
                id,
                json!({
                    "protocolVersion": version,
                    "capabilities": {
                        "tools": {
                            "listChanged": false
                        }
                    },
                    "serverInfo": {
                        "name": "netpulse",
                        "version": env!("CARGO_PKG_VERSION")
                    },
                    "instructions": "NetPulse read-only MCP server: provides local network diagnostics (ping, tcping, trace, TLS, HTTP timing, routes/ports/active connections) and offline engineering tools (subnet calc, MAC/OUI, config baseline lint, PCAP summary, large log search). Strictly read-only: no Vault, SSH, or write access."
                }),
            )
        }
        "ping" => JsonRpcResponse::ok(id, json!({})),
        "tools/list" => JsonRpcResponse::ok(id, json!({ "tools": tool_definitions() })),
        "tools/call" => {
            let tool_name = req
                .params
                .get("name")
                .and_then(Value::as_str)
                .unwrap_or("");
            let args = req
                .params
                .get("arguments")
                .cloned()
                .unwrap_or_else(|| json!({}));

            match dispatch_tool_call(tool_name, &args).await {
                Ok(payload) => {
                    let text = serde_json::to_string_pretty(&payload)
                        .unwrap_or_else(|_| payload.to_string());
                    JsonRpcResponse::ok(
                        id,
                        json!({
                            "content": [{ "type": "text", "text": text }],
                            "isError": false
                        }),
                    )
                }
                Err(err_msg) => JsonRpcResponse::ok(
                    id,
                    json!({
                        "content": [{ "type": "text", "text": err_msg }],
                        "isError": true
                    }),
                ),
            }
        }
        other => JsonRpcResponse::err(id, -32601, format!("Method not found: {other}")),
    };

    Some(resp)
}

fn read_only_annotations(open_world: bool) -> Value {
    json!({
        "readOnlyHint": true,
        "destructiveHint": false,
        "idempotentHint": !open_world,
        "openWorldHint": open_world
    })
}

fn tool_definitions() -> Vec<Value> {
    vec![
        json!({
            "name": "netpulse_ping",
            "description": "Run ICMP Ping connectivity and latency probes to an IP address or hostname (capped at 1-10 probes).",
            "annotations": read_only_annotations(true),
            "inputSchema": {
                "type": "object",
                "properties": {
                    "host": { "type": "string", "description": "Target IP address or hostname (e.g. 223.5.5.5 or github.com)" },
                    "count": { "type": "integer", "minimum": 1, "maximum": 10, "default": 4, "description": "Number of ICMP probes (1-10)" },
                    "timeoutMs": { "type": "integer", "minimum": 200, "maximum": 10000, "default": 2000, "description": "Per-probe timeout in milliseconds" },
                    "payloadBytes": { "type": "integer", "minimum": 0, "maximum": 8972, "description": "Optional ICMP payload size in bytes" },
                    "ttl": { "type": "integer", "minimum": 1, "maximum": 255, "description": "Optional custom IP TTL" }
                },
                "required": ["host"]
            }
        }),
        json!({
            "name": "netpulse_tcping",
            "description": "Test TCP port reachability and three-way handshake RTT to a host and port (capped at 1-10 probes).",
            "annotations": read_only_annotations(true),
            "inputSchema": {
                "type": "object",
                "properties": {
                    "host": { "type": "string", "description": "Target IP address or hostname" },
                    "port": { "type": "integer", "minimum": 1, "maximum": 65535, "description": "Target TCP port" },
                    "count": { "type": "integer", "minimum": 1, "maximum": 10, "default": 3, "description": "Number of probes (1-10)" },
                    "timeoutMs": { "type": "integer", "minimum": 200, "maximum": 10000, "default": 2000, "description": "Per-probe timeout in milliseconds" }
                },
                "required": ["host", "port"]
            }
        }),
        json!({
            "name": "netpulse_trace",
            "description": "Run a traceroute to discover hop-by-hop routing path and RTTs to a destination host.",
            "annotations": read_only_annotations(true),
            "inputSchema": {
                "type": "object",
                "properties": {
                    "host": { "type": "string", "description": "Target IP address or hostname" },
                    "maxHops": { "type": "integer", "minimum": 1, "maximum": 30, "default": 20, "description": "Maximum hop count (1-30)" },
                    "timeoutMs": { "type": "integer", "minimum": 300, "maximum": 5000, "default": 1500, "description": "Per-hop timeout in milliseconds" }
                },
                "required": ["host"]
            }
        }),
        json!({
            "name": "netpulse_tls_inspect",
            "description": "Inspect a remote TLS endpoint: protocol version, cipher suite, certificate chain trust, SANs, fingerprint, and days until expiry.",
            "annotations": read_only_annotations(true),
            "inputSchema": {
                "type": "object",
                "properties": {
                    "host": { "type": "string", "description": "Target domain or IP" },
                    "port": { "type": "integer", "minimum": 1, "maximum": 65535, "default": 443 },
                    "sni": { "type": "string", "description": "Optional custom SNI hostname" },
                    "resolveIp": { "type": "string", "description": "Optional origin IP override" },
                    "timeoutMs": { "type": "integer", "minimum": 500, "maximum": 15000, "default": 6000 }
                },
                "required": ["host"]
            }
        }),
        json!({
            "name": "netpulse_http_timing",
            "description": "Measure read-only HTTP(S) timing waterfall (DNS, TCP, TLS, TTFB, download) using GET or HEAD.",
            "annotations": read_only_annotations(true),
            "inputSchema": {
                "type": "object",
                "properties": {
                    "url": { "type": "string", "description": "Target http:// or https:// URL" },
                    "method": { "type": "string", "enum": ["GET", "HEAD"], "default": "GET", "description": "Read-only HTTP method (GET or HEAD only)" },
                    "followRedirects": { "type": "boolean", "default": true },
                    "resolveIp": { "type": "string", "description": "Optional origin IP override" },
                    "timeoutMs": { "type": "integer", "minimum": 500, "maximum": 20000, "default": 10000 }
                },
                "required": ["url"]
            }
        }),
        json!({
            "name": "netpulse_subnet_calc",
            "description": "Pure offline IPv4 CIDR / subnet mask calculator returning network, broadcast, usable host range, wildcard mask, and binary breakdown.",
            "annotations": read_only_annotations(false),
            "inputSchema": {
                "type": "object",
                "properties": {
                    "cidr": { "type": "string", "description": "IPv4 CIDR or IP/netmask (e.g. 192.168.10.25/24 or 10.0.0.1/255.255.255.0)" }
                },
                "required": ["cidr"]
            }
        }),
        json!({
            "name": "netpulse_mac_convert",
            "description": "Pure offline MAC address converter (IEEE colon/dash, Cisco dot, Huawei 4-hex dash, OUI vendor, EUI-64 IPv6 suffix).",
            "annotations": read_only_annotations(false),
            "inputSchema": {
                "type": "object",
                "properties": {
                    "mac": { "type": "string", "description": "MAC address in any common format (e.g. 0835-712e-4913 or 00:11:22:33:44:55)" }
                },
                "required": ["mac"]
            }
        }),
        json!({
            "name": "netpulse_config_lint",
            "description": "Offline multi-vendor network device configuration security baseline audit (Huawei/H3C/Cisco/Juniper/firewalls). Provide either `path` or inline `configText`. Secrets in snippets are automatically redacted.",
            "annotations": read_only_annotations(false),
            "inputSchema": {
                "type": "object",
                "properties": {
                    "path": { "type": "string", "description": "Local path to a network device configuration file" },
                    "configText": { "type": "string", "description": "Inline device configuration text to audit (used when path is omitted)" },
                    "vendor": { "type": "string", "description": "Optional vendor hint (auto / huawei / h3c / cisco / juniper / huawei-usg)" },
                    "usePlugins": { "type": "boolean", "default": true, "description": "Include enabled local NetPulse declarative rules plugins" }
                }
            }
        }),
        json!({
            "name": "netpulse_shark_inspect",
            "description": "Offline PCAP / PCAPNG packet capture health audit: protocol distribution, top endpoints, TLS SNIs, and TCP/DNS/ICMP anomaly counts.",
            "annotations": read_only_annotations(false),
            "inputSchema": {
                "type": "object",
                "properties": {
                    "path": { "type": "string", "description": "Local path to a .pcap or .pcapng capture file" }
                },
                "required": ["path"]
            }
        }),
        json!({
            "name": "netpulse_log_filter",
            "description": "Streaming search over local log or config files (supports GB-scale files and UTF-8/GB18030/UTF-16) with OR/AND/wildcard/regex matching and context lines.",
            "annotations": read_only_annotations(false),
            "inputSchema": {
                "type": "object",
                "properties": {
                    "path": { "type": "string", "description": "Local file path" },
                    "query": { "type": "string", "description": "Search pattern (multi-term separated by | for or/and, or regular expression for regex mode)" },
                    "mode": { "type": "string", "enum": ["or", "and", "wildcard", "regex"], "default": "or" },
                    "contextLines": { "type": "integer", "minimum": 0, "maximum": 10, "default": 0 },
                    "caseSensitive": { "type": "boolean", "default": false },
                    "invert": { "type": "boolean", "default": false },
                    "limit": { "type": "integer", "minimum": 1, "maximum": 200, "default": 50 },
                    "charset": { "type": "string", "description": "Optional forced charset (utf-8 / gb18030 / utf-16le / utf-16be)" }
                },
                "required": ["path", "query"]
            }
        }),
        json!({
            "name": "netpulse_routes_ports",
            "description": "Read-only snapshot of local host networking: interfaces, default gateway, routing table, listening ports, and active TCP connections.",
            "annotations": read_only_annotations(false),
            "inputSchema": {
                "type": "object",
                "properties": {
                    "includeRoutes": { "type": "boolean", "default": true },
                    "includePorts": { "type": "boolean", "default": true },
                    "includeConnections": { "type": "boolean", "default": true },
                    "stateFilter": { "type": "string", "description": "Optional TCP state filter for active connections (e.g. ESTABLISHED, CLOSE_WAIT, TIME_WAIT)" },
                    "limit": { "type": "integer", "minimum": 1, "maximum": 500, "default": 100, "description": "Maximum rows returned per table" }
                }
            }
        }),
    ]
}

fn req_str<'a>(args: &'a Value, key: &str) -> Result<&'a str, String> {
    args.get(key)
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| format!("Missing or empty required string argument `{key}`"))
}

fn opt_str<'a>(args: &'a Value, key: &str) -> Option<&'a str> {
    args.get(key)
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
}

fn opt_u64(args: &Value, key: &str, default: u64, min: u64, max: u64) -> u64 {
    args.get(key)
        .and_then(Value::as_u64)
        .unwrap_or(default)
        .clamp(min, max)
}

fn opt_bool(args: &Value, key: &str, default: bool) -> bool {
    args.get(key).and_then(Value::as_bool).unwrap_or(default)
}

async fn dispatch_tool_call(name: &str, args: &Value) -> Result<Value, String> {
    match name {
        "netpulse_ping" => {
            let host = req_str(args, "host")?.to_string();
            let count = opt_u64(args, "count", 4, 1, 10) as u32;
            let timeout_ms = opt_u64(args, "timeoutMs", 2000, 200, 10_000);
            let payload_bytes = args
                .get("payloadBytes")
                .and_then(Value::as_u64)
                .map(|v| (v as u16).min(8972));
            let ttl = args
                .get("ttl")
                .and_then(Value::as_u64)
                .map(|v| v.clamp(1, 255) as u8);

            let mut samples = Vec::with_capacity(count as usize);
            let mut rtts = Vec::new();
            for i in 0..count {
                let res = ping::native_ping_with_options(
                    host.clone(),
                    Some(timeout_ms),
                    payload_bytes,
                    ttl,
                )
                .await?;
                if let Some(ms) = res.rtt_ms {
                    rtts.push(ms);
                }
                samples.push(res);
                if i + 1 < count {
                    tokio::time::sleep(Duration::from_millis(200)).await;
                }
            }
            let sent = samples.len() as u32;
            let received = rtts.len() as u32;
            let loss_pct = if sent == 0 {
                0.0
            } else {
                (((sent - received) as f64 / sent as f64) * 1000.0).round() / 10.0
            };
            let min_ms = rtts.iter().copied().reduce(f64::min);
            let max_ms = rtts.iter().copied().reduce(f64::max);
            let avg_ms = if rtts.is_empty() {
                None
            } else {
                Some(((rtts.iter().sum::<f64>() / rtts.len() as f64) * 100.0).round() / 100.0)
            };
            Ok(json!({
                "host": host,
                "sent": sent,
                "received": received,
                "lossPct": loss_pct,
                "minMs": min_ms,
                "avgMs": avg_ms,
                "maxMs": max_ms,
                "samples": samples,
            }))
        }

        "netpulse_tcping" => {
            let host = req_str(args, "host")?.to_string();
            let port_raw = args
                .get("port")
                .and_then(Value::as_u64)
                .ok_or_else(|| "Missing required integer argument `port` (1-65535)".to_string())?;
            if !(1..=65535).contains(&port_raw) {
                return Err(format!("Invalid TCP port: {port_raw} (expected 1-65535)"));
            }
            let port = port_raw as u16;
            let count = opt_u64(args, "count", 3, 1, 10) as u32;
            let timeout_ms = opt_u64(args, "timeoutMs", 2000, 200, 10_000);

            let mut samples = Vec::with_capacity(count as usize);
            let mut rtts = Vec::new();
            for i in 0..count {
                let res = ping::native_tcping(host.clone(), port, Some(timeout_ms)).await?;
                if res.ok {
                    if let Some(ms) = res.rtt_ms {
                        rtts.push(ms);
                    }
                }
                samples.push(res);
                if i + 1 < count {
                    tokio::time::sleep(Duration::from_millis(150)).await;
                }
            }
            let sent = samples.len() as u32;
            let open = samples.iter().filter(|s| s.ok).count() as u32;
            let min_ms = rtts.iter().copied().reduce(f64::min);
            let max_ms = rtts.iter().copied().reduce(f64::max);
            let avg_ms = if rtts.is_empty() {
                None
            } else {
                Some(((rtts.iter().sum::<f64>() / rtts.len() as f64) * 100.0).round() / 100.0)
            };
            Ok(json!({
                "host": host,
                "port": port,
                "sent": sent,
                "open": open,
                "minMs": min_ms,
                "avgMs": avg_ms,
                "maxMs": max_ms,
                "samples": samples,
            }))
        }

        "netpulse_trace" => {
            let host = req_str(args, "host")?.to_string();
            let max_hops = opt_u64(args, "maxHops", 20, 1, 30) as u8;
            let timeout_ms = opt_u64(args, "timeoutMs", 1500, 300, 5000);
            let res =
                ping::native_traceroute_stream(host, Some(max_hops), Some(timeout_ms), |_| {})
                    .await?;
            serde_json::to_value(res).map_err(|e| format!("Serialization error: {e}"))
        }

        "netpulse_tls_inspect" => {
            let host = req_str(args, "host")?.to_string();
            let port = opt_u64(args, "port", 443, 1, 65535) as u16;
            let sni = opt_str(args, "sni").map(str::to_string);
            let resolve_ip = opt_str(args, "resolveIp").map(str::to_string);
            let timeout_ms = opt_u64(args, "timeoutMs", 6000, 500, 15_000);
            let res =
                tls_cert::native_tls_inspect(host, Some(port), sni, resolve_ip, Some(timeout_ms))
                    .await?;
            serde_json::to_value(res).map_err(|e| format!("Serialization error: {e}"))
        }

        "netpulse_http_timing" => {
            let url = req_str(args, "url")?.to_string();
            if !(url.starts_with("http://") || url.starts_with("https://")) {
                return Err("`url` must start with http:// or https://".to_string());
            }
            let method = opt_str(args, "method")
                .unwrap_or("GET")
                .to_ascii_uppercase();
            if method != "GET" && method != "HEAD" {
                return Err(format!(
                    "Read-only MCP boundary: HTTP method `{method}` is not permitted (only GET or HEAD)."
                ));
            }
            let follow_redirects = opt_bool(args, "followRedirects", true);
            let resolve_ip = opt_str(args, "resolveIp").map(str::to_string);
            let timeout_ms = opt_u64(args, "timeoutMs", 10_000, 500, 20_000);
            let res = http_timing::native_http_timing(
                url,
                Some(method),
                Some(follow_redirects),
                resolve_ip,
                Some(timeout_ms),
            )
            .await?;
            serde_json::to_value(res).map_err(|e| format!("Serialization error: {e}"))
        }

        "netpulse_subnet_calc" => {
            let cidr = req_str(args, "cidr")?;
            let res = offline::calc_ipv4_subnet(cidr)?;
            serde_json::to_value(res).map_err(|e| format!("Serialization error: {e}"))
        }

        "netpulse_mac_convert" => {
            let mac = req_str(args, "mac")?;
            let res = offline::convert_mac_address(mac)?;
            serde_json::to_value(res).map_err(|e| format!("Serialization error: {e}"))
        }

        "netpulse_config_lint" => {
            let vendor = opt_str(args, "vendor");
            let use_plugins = opt_bool(args, "usePlugins", true);
            let extra_rules = if use_plugins {
                config_lint::load_enabled_plugin_lint_rules()
            } else {
                Vec::new()
            };
            let report = if let Some(path) = opt_str(args, "path") {
                config_lint::analyze_config_file_with_rules(path, vendor, &extra_rules)?
            } else if let Some(text) = opt_str(args, "configText") {
                config_lint::analyze_config_text_with_rules(text, vendor, &extra_rules)
            } else {
                return Err(
                    "Provide either `path` (local config file) or `configText` (inline config)"
                        .to_string(),
                );
            };
            serde_json::to_value(report).map_err(|e| format!("Serialization error: {e}"))
        }

        "netpulse_shark_inspect" => {
            let path = req_str(args, "path")?.to_string();
            let res = shark::native_shark_inspect_file(path.clone())?;
            let mut proto_counts: BTreeMap<String, (usize, usize)> = BTreeMap::new();
            let mut talkers: BTreeMap<String, (usize, usize)> = BTreeMap::new();
            let mut anomalies: BTreeMap<String, usize> = BTreeMap::new();
            let mut snis: BTreeSet<String> = BTreeSet::new();
            let mut total_bytes: usize = 0;

            for pkt in &res.packets {
                total_bytes += pkt.length;
                let entry = proto_counts.entry(pkt.protocol.clone()).or_insert((0, 0));
                entry.0 += 1;
                entry.1 += pkt.length;
                for ep in [&pkt.src, &pkt.dst] {
                    if !ep.is_empty() && ep != "—" {
                        let t = talkers.entry(ep.clone()).or_insert((0, 0));
                        t.0 += 1;
                        t.1 += pkt.length;
                    }
                }
                if let Some(ref ex) = pkt.expert {
                    *anomalies.entry(ex.clone()).or_insert(0) += 1;
                }
                if let Some(ref sni) = pkt.tls_sni {
                    snis.insert(sni.clone());
                }
            }

            let mut top_talkers: Vec<Value> = talkers
                .into_iter()
                .map(|(endpoint, (packets, bytes))| {
                    json!({ "endpoint": endpoint, "packets": packets, "bytes": bytes })
                })
                .collect();
            top_talkers.sort_by(|a, b| {
                b["bytes"]
                    .as_u64()
                    .unwrap_or(0)
                    .cmp(&a["bytes"].as_u64().unwrap_or(0))
            });
            top_talkers.truncate(15);

            Ok(json!({
                "source": path,
                "format": res.format,
                "totalPackets": res.total_buffered,
                "totalBytes": total_bytes,
                "truncated": res.truncated,
                "anomalies": anomalies,
                "protocols": proto_counts,
                "topTalkers": top_talkers,
                "tlsSnis": snis.into_iter().take(25).collect::<Vec<_>>(),
            }))
        }

        "netpulse_log_filter" => {
            let path = req_str(args, "path")?.to_string();
            let query = req_str(args, "query")?.to_string();
            let mode = opt_str(args, "mode").unwrap_or("or").to_ascii_lowercase();
            if !matches!(mode.as_str(), "or" | "and" | "wildcard" | "regex") {
                return Err(format!(
                    "Invalid `mode`: `{mode}` (expected or / and / wildcard / regex)"
                ));
            }
            let context_lines = opt_u64(args, "contextLines", 0, 0, 10) as usize;
            let case_sensitive = opt_bool(args, "caseSensitive", false);
            let invert_match = opt_bool(args, "invert", false);
            let limit = opt_u64(args, "limit", 50, 1, 200) as usize;
            let forced_charset = opt_str(args, "charset").map(str::to_string);

            let req = LogFilterRequest {
                path,
                query,
                forced_charset,
                case_sensitive: Some(case_sensitive),
                invert_match: Some(invert_match),
                max_preview: Some(limit),
                match_mode: Some(mode),
                context_lines: Some(context_lines),
            };
            let res = log_reader::native_log_filter(req)?;
            serde_json::to_value(res).map_err(|e| format!("Serialization error: {e}"))
        }

        "netpulse_routes_ports" => {
            let include_routes = opt_bool(args, "includeRoutes", true);
            let include_ports = opt_bool(args, "includePorts", true);
            let include_conns = opt_bool(args, "includeConnections", true);
            let state_filter = opt_str(args, "stateFilter").map(str::to_ascii_uppercase);
            let limit = opt_u64(args, "limit", 100, 1, 500) as usize;

            let info = sysinfo::native_system_info().await?;
            let rp = routes_ports::native_routes_and_ports().await?;

            let routes: Vec<_> = if include_routes {
                rp.routes.into_iter().take(limit).collect()
            } else {
                Vec::new()
            };
            let listening_ports: Vec<_> = if include_ports {
                rp.listening_ports.into_iter().take(limit).collect()
            } else {
                Vec::new()
            };
            let active_connections: Vec<_> = if include_conns {
                rp.active_connections
                    .into_iter()
                    .filter(|c| match state_filter.as_deref() {
                        Some(sf) => c.state.eq_ignore_ascii_case(sf),
                        None => true,
                    })
                    .take(limit)
                    .collect()
            } else {
                Vec::new()
            };

            Ok(json!({
                "hostname": info.hostname,
                "os": info.os,
                "arch": info.arch,
                "primaryIpv4": info.primary_ipv4,
                "primaryMask": info.primary_mask,
                "primaryCidr": info.primary_cidr,
                "defaultGateway": info.default_gateway,
                "proxy": info.proxy,
                "interfaces": info.interfaces,
                "routes": routes,
                "listeningPorts": listening_ports,
                "activeConnections": active_connections,
            }))
        }

        unknown => Err(format!(
            "Unknown or disallowed tool `{unknown}`. Call `tools/list` to inspect available read-only NetPulse tools."
        )),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn handles_initialize_and_lists_strictly_readonly_tools() {
        let init_req = JsonRpcRequest {
            jsonrpc: Some("2.0".into()),
            id: Some(json!(1)),
            method: "initialize".into(),
            params: json!({ "protocolVersion": "2025-03-26" }),
        };
        let init_resp = handle_request(init_req).await.expect("initialize response");
        let init_res = init_resp.result.expect("initialize result");
        assert_eq!(init_res["protocolVersion"], "2025-03-26");
        assert_eq!(init_res["serverInfo"]["name"], "netpulse");

        let list_req = JsonRpcRequest {
            jsonrpc: Some("2.0".into()),
            id: Some(json!(2)),
            method: "tools/list".into(),
            params: json!({}),
        };
        let list_resp = handle_request(list_req).await.expect("tools/list response");
        let tools = list_resp.result.unwrap()["tools"]
            .as_array()
            .expect("tools array")
            .clone();
        assert_eq!(tools.len(), 11);
        for t in &tools {
            let name = t["name"].as_str().unwrap();
            assert!(name.starts_with("netpulse_"));
            assert!(!name.contains("vault") && !name.contains("ssh") && !name.contains("write"));
            assert_eq!(t["annotations"]["readOnlyHint"], json!(true));
            assert_eq!(t["annotations"]["destructiveHint"], json!(false));
        }
    }

    #[tokio::test]
    async fn executes_offline_tools_and_redacts_secrets_in_lint() {
        let subnet_resp = handle_request(JsonRpcRequest {
            jsonrpc: Some("2.0".into()),
            id: Some(json!(10)),
            method: "tools/call".into(),
            params: json!({
                "name": "netpulse_subnet_calc",
                "arguments": { "cidr": "192.168.10.25/24" }
            }),
        })
        .await
        .unwrap();
        let subnet_res = subnet_resp.result.unwrap();
        assert_eq!(subnet_res["isError"], json!(false));
        let subnet_json: Value =
            serde_json::from_str(subnet_res["content"][0]["text"].as_str().unwrap()).unwrap();
        assert_eq!(subnet_json["network"], "192.168.10.0");
        assert_eq!(subnet_json["usableHosts"], 254);

        let mac_resp = handle_request(JsonRpcRequest {
            jsonrpc: Some("2.0".into()),
            id: Some(json!(11)),
            method: "tools/call".into(),
            params: json!({
                "name": "netpulse_mac_convert",
                "arguments": { "mac": "0835-712e-4913" }
            }),
        })
        .await
        .unwrap();
        let mac_res = mac_resp.result.unwrap();
        assert_eq!(mac_res["isError"], json!(false));
        let mac_json: Value =
            serde_json::from_str(mac_res["content"][0]["text"].as_str().unwrap()).unwrap();
        assert_eq!(mac_json["colonUpper"], "08:35:71:2E:49:13");

        let lint_resp = handle_request(JsonRpcRequest {
            jsonrpc: Some("2.0".into()),
            id: Some(json!(12)),
            method: "tools/call".into(),
            params: json!({
                "name": "netpulse_config_lint",
                "arguments": {
                    "configText": "sysname SW-CORE\ntelnet server enable\nlocal-user admin password simple SuperSecret999\n",
                    "usePlugins": false
                }
            }),
        })
        .await
        .unwrap();
        let lint_res = lint_resp.result.unwrap();
        assert_eq!(lint_res["isError"], json!(false));
        let text = lint_res["content"][0]["text"].as_str().unwrap();
        assert!(!text.contains("SuperSecret999"), "secret must be redacted");
    }

    #[tokio::test]
    async fn enforces_readonly_boundary_and_rejects_unknown_tools() {
        let post_resp = handle_request(JsonRpcRequest {
            jsonrpc: Some("2.0".into()),
            id: Some(json!(20)),
            method: "tools/call".into(),
            params: json!({
                "name": "netpulse_http_timing",
                "arguments": { "url": "https://example.com", "method": "POST" }
            }),
        })
        .await
        .unwrap();
        assert_eq!(post_resp.result.unwrap()["isError"], json!(true));

        let unknown_resp = handle_request(JsonRpcRequest {
            jsonrpc: Some("2.0".into()),
            id: Some(json!(21)),
            method: "tools/call".into(),
            params: json!({
                "name": "netpulse_vault_dump",
                "arguments": {}
            }),
        })
        .await
        .unwrap();
        assert_eq!(unknown_resp.result.unwrap()["isError"], json!(true));

        // Notifications must produce no response
        let notif = handle_request(JsonRpcRequest {
            jsonrpc: Some("2.0".into()),
            id: None,
            method: "notifications/initialized".into(),
            params: json!({}),
        })
        .await;
        assert!(notif.is_none());
    }

    #[test]
    fn reads_both_newline_and_content_length_frames() {
        let raw = "Content-Length: 42\r\n\r\n{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}  \n{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}\n";
        let mut cursor = io::BufReader::new(raw.as_bytes());
        let first = read_next_jsonrpc_message(&mut cursor).unwrap().unwrap();
        assert!(first.contains("\"id\":1"));
        let second = read_next_jsonrpc_message(&mut cursor).unwrap().unwrap();
        assert!(second.contains("\"id\":2"));
        assert!(read_next_jsonrpc_message(&mut cursor).unwrap().is_none());
    }
}

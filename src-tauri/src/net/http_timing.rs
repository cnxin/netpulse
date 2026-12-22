use std::collections::HashMap;
use std::time::{Duration, Instant};

use serde::Serialize;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio::net::{lookup_host, TcpStream};
use tokio_rustls::TlsConnector;

use super::tls_cert::{build_standard_tls_config, make_server_name};
use super::validate_host;

const MAX_BODY_READ: usize = 4 * 1024 * 1024; // 4 MB safety cap

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HttpTimingHop {
    pub hop_index: usize,
    pub url: String,
    pub resolved_ip: String,
    pub status: u16,
    pub status_text: String,
    pub protocol: String,
    pub tls_version: Option<String>,
    pub dns_ms: f64,
    pub tcp_ms: f64,
    pub tls_ms: f64,
    pub ttfb_ms: f64,
    pub download_ms: f64,
    pub total_ms: f64,
    pub body_bytes: usize,
    pub redirect_location: Option<String>,
    pub headers: HashMap<String, String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HttpTimingResult {
    pub final_url: String,
    pub total_ms: f64,
    pub hops: Vec<HttpTimingHop>,
}

fn round2(ms: f64) -> f64 {
    (ms * 100.0).round() / 100.0
}

fn find_header_end(buf: &[u8]) -> Option<usize> {
    buf.windows(4).position(|w| w == b"\r\n\r\n").map(|p| p + 4)
}

pub fn parse_http_response_head(head: &str) -> Result<(String, u16, String, HashMap<String, String>), String> {
    let mut lines = head.split("\r\n");
    let status_line = lines
        .next()
        .ok_or_else(|| "服务端返回空 HTTP 响应头".to_string())?;
    let mut parts = status_line.splitn(3, ' ');
    let proto = parts.next().unwrap_or("HTTP/1.1").to_string();
    let code_str = parts
        .next()
        .ok_or_else(|| format!("无法解析状态行：{status_line}"))?;
    let status = code_str
        .parse::<u16>()
        .map_err(|_| format!("无效 HTTP 状态码：{code_str}"))?;
    let status_text = parts.next().unwrap_or("").trim().to_string();

    let mut headers = HashMap::new();
    for line in lines {
        if let Some((k, v)) = line.split_once(':') {
            headers.insert(k.trim().to_ascii_lowercase(), v.trim().to_string());
        }
    }
    Ok((proto, status, status_text, headers))
}

async fn exchange_http1<S: AsyncRead + AsyncWrite + Unpin>(
    stream: &mut S,
    method: &str,
    path_and_query: &str,
    host_header: &str,
    timeout: Duration,
) -> Result<(f64, f64, String, u16, String, HashMap<String, String>, usize), String> {
    let req = format!(
        "{method} {path_and_query} HTTP/1.1\r\n\
         Host: {host_header}\r\n\
         User-Agent: NetPulse/{}\r\n\
         Accept: */*\r\n\
         Accept-Encoding: identity\r\n\
         Connection: close\r\n\r\n",
        env!("CARGO_PKG_VERSION")
    );

    let t_req = Instant::now();
    tokio::time::timeout(timeout, stream.write_all(req.as_bytes()))
        .await
        .map_err(|_| "发送 HTTP 请求超时".to_string())?
        .map_err(|e| format!("发送 HTTP 请求失败：{e}"))?;

    let mut raw = Vec::with_capacity(8192);
    let mut chunk = [0u8; 8192];
    let mut first_byte_ms: Option<f64> = None;
    let mut header_end: Option<usize> = None;

    let deadline = Instant::now() + timeout;
    loop {
        let rem = deadline.saturating_duration_since(Instant::now());
        if rem.is_zero() {
            return Err("等待 HTTP 响应超时".to_string());
        }
        let n = tokio::time::timeout(rem, stream.read(&mut chunk))
            .await
            .map_err(|_| "读取 HTTP 响应超时".to_string())?
            .map_err(|e| format!("读取 HTTP 响应失败：{e}"))?;
        if n == 0 {
            break;
        }
        if first_byte_ms.is_none() {
            first_byte_ms = Some(t_req.elapsed().as_secs_f64() * 1000.0);
        }
        raw.extend_from_slice(&chunk[..n]);
        if header_end.is_none() {
            header_end = find_header_end(&raw);
        }
        if let Some(hend) = header_end {
            if raw.len().saturating_sub(hend) >= MAX_BODY_READ {
                break;
            }
        } else if raw.len() > 64 * 1024 {
            return Err("HTTP 响应头超过 64 KB 上限".to_string());
        }
    }

    let total_after_req = t_req.elapsed().as_secs_f64() * 1000.0;
    let ttfb = first_byte_ms.unwrap_or(total_after_req);
    let download = (total_after_req - ttfb).max(0.0);

    let hend = header_end.ok_or_else(|| "未收到完整 HTTP 响应头".to_string())?;
    let head_str = String::from_utf8_lossy(&raw[..hend - 4]);
    let (proto, status, status_text, headers) = parse_http_response_head(&head_str)?;
    let body_bytes = raw.len().saturating_sub(hend);

    Ok((round2(ttfb), round2(download), proto, status, status_text, headers, body_bytes))
}

async fn run_single_hop(
    hop_index: usize,
    url_str: &str,
    method: &str,
    resolve_ip: Option<&str>,
    timeout: Duration,
) -> Result<HttpTimingHop, String> {
    let parsed = reqwest::Url::parse(url_str).map_err(|e| format!("无效 URL：{e}"))?;
    let scheme = parsed.scheme();
    if scheme != "http" && scheme != "https" {
        return Err("仅支持 http:// 或 https:// 地址".to_string());
    }
    let host = parsed
        .host_str()
        .ok_or_else(|| "URL 缺少主机名".to_string())?
        .to_string();
    let port = parsed.port_or_known_default().unwrap_or(80);
    let default_port = if scheme == "https" { 443 } else { 80 };
    let host_header = if port == default_port {
        host.clone()
    } else {
        format!("{host}:{port}")
    };
    let mut path_and_query = parsed.path().to_string();
    if path_and_query.is_empty() {
        path_and_query = "/".to_string();
    }
    if let Some(q) = parsed.query() {
        path_and_query.push('?');
        path_and_query.push_str(q);
    }

    let t_start = Instant::now();

    // 1. DNS lookup (or override IP)
    let t_dns = Instant::now();
    let target_addr = if let Some(ip_raw) = resolve_ip.filter(|s| !s.trim().is_empty()) {
        let clean = validate_host(ip_raw)?;
        let ip: std::net::IpAddr = clean
            .parse()
            .map_err(|_| format!("指定解析 IP 无效：{clean}"))?;
        std::net::SocketAddr::new(ip, port)
    } else {
        let lookup_str = if host.contains(':') && !host.starts_with('[') {
            format!("[{host}]:{port}")
        } else {
            format!("{host}:{port}")
        };
        let addr = tokio::time::timeout(timeout, lookup_host(&lookup_str))
            .await
            .map_err(|_| "DNS 解析超时".to_string())?
            .map_err(|e| format!("DNS 解析失败：{e}"))?
            .next()
            .ok_or_else(|| "未解析到目标 IP".to_string())?;
        addr
    };
    let dns_ms = if resolve_ip.is_some_and(|s| !s.trim().is_empty()) {
        0.0
    } else {
        round2(t_dns.elapsed().as_secs_f64() * 1000.0)
    };
    let resolved_ip = target_addr.ip().to_string();

    // 2. TCP connect
    let t_tcp = Instant::now();
    let mut tcp = tokio::time::timeout(timeout, TcpStream::connect(target_addr))
        .await
        .map_err(|_| format!("TCP 连接超时（{resolved_ip}:{port}）"))?
        .map_err(|e| format!("TCP 连接失败（{resolved_ip}:{port}）：{e}"))?;
    let tcp_ms = round2(t_tcp.elapsed().as_secs_f64() * 1000.0);

    // 3. Optional TLS handshake + 4/5. HTTP exchange
    let (tls_ms, tls_version, ttfb_ms, download_ms, protocol, status, status_text, headers, body_bytes) =
        if scheme == "https" {
            let cfg = build_standard_tls_config(true)?;
            let connector = TlsConnector::from(cfg);
            let sni = make_server_name(host.trim_matches(['[', ']']))?;
            let t_tls = Instant::now();
            let mut tls = tokio::time::timeout(timeout, connector.connect(sni, tcp))
                .await
                .map_err(|_| "TLS 握手超时".to_string())?
                .map_err(|e| format!("TLS 握手失败：{e}"))?;
            let tls_ms = round2(t_tls.elapsed().as_secs_f64() * 1000.0);
            let ver = tls
                .get_ref()
                .1
                .protocol_version()
                .map(|v| format!("{v:?}"));
            let (ttfb, dl, proto, st, st_txt, hdrs, bytes) =
                exchange_http1(&mut tls, method, &path_and_query, &host_header, timeout).await?;
            (tls_ms, ver, ttfb, dl, proto, st, st_txt, hdrs, bytes)
        } else {
            let (ttfb, dl, proto, st, st_txt, hdrs, bytes) =
                exchange_http1(&mut tcp, method, &path_and_query, &host_header, timeout).await?;
            (0.0, None, ttfb, dl, proto, st, st_txt, hdrs, bytes)
        };

    let total_ms = round2(t_start.elapsed().as_secs_f64() * 1000.0);
    let redirect_location = if (300..400).contains(&status) {
        headers.get("location").cloned()
    } else {
        None
    };

    Ok(HttpTimingHop {
        hop_index,
        url: parsed.to_string(),
        resolved_ip,
        status,
        status_text,
        protocol,
        tls_version,
        dns_ms,
        tcp_ms,
        tls_ms,
        ttfb_ms,
        download_ms,
        total_ms,
        body_bytes,
        redirect_location,
        headers,
    })
}

#[tauri::command]
pub async fn native_http_timing(
    url: String,
    method: Option<String>,
    follow_redirects: Option<bool>,
    resolve_ip: Option<String>,
    timeout_ms: Option<u64>,
) -> Result<HttpTimingResult, String> {
    let raw_url = url.trim();
    let initial = if raw_url.starts_with("http://") || raw_url.starts_with("https://") {
        raw_url.to_string()
    } else {
        format!("https://{raw_url}")
    };
    let method_upper = method
        .unwrap_or_else(|| "GET".to_string())
        .trim()
        .to_ascii_uppercase();
    if !matches!(method_upper.as_str(), "GET" | "HEAD") {
        return Err("耗时诊断仅支持 GET 或 HEAD 方法".to_string());
    }
    let follow = follow_redirects.unwrap_or(true);
    let timeout = Duration::from_millis(timeout_ms.unwrap_or(10_000).clamp(1000, 30_000));

    let started = Instant::now();
    let mut hops = Vec::new();
    let mut cur_url = initial;
    let max_hops = if follow { 5 } else { 1 };

    for idx in 1..=max_hops {
        let override_ip = if idx == 1 { resolve_ip.as_deref() } else { None };
        let hop = run_single_hop(idx, &cur_url, &method_upper, override_ip, timeout).await?;
        let next_loc = hop.redirect_location.clone();
        hops.push(hop);

        if let Some(loc) = next_loc {
            if !follow || idx == max_hops {
                break;
            }
            let base = reqwest::Url::parse(&cur_url).map_err(|e| format!("重定向解析失败：{e}"))?;
            let resolved_next = base
                .join(&loc)
                .map_err(|e| format!("重定向目标无效（{loc}）：{e}"))?;
            cur_url = resolved_next.to_string();
        } else {
            break;
        }
    }

    let final_url = hops
        .last()
        .map(|h| h.url.clone())
        .unwrap_or(cur_url);

    Ok(HttpTimingResult {
        final_url,
        total_ms: round2(started.elapsed().as_secs_f64() * 1000.0),
        hops,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::net::TcpListener;

    #[test]
    fn parses_http1_head_cleanly() {
        let head = "HTTP/1.1 301 Moved Permanently\r\nLocation: https://example.com/\r\nServer: nginx";
        let (proto, status, txt, hdrs) = parse_http_response_head(head).unwrap();
        assert_eq!(proto, "HTTP/1.1");
        assert_eq!(status, 301);
        assert_eq!(txt, "Moved Permanently");
        assert_eq!(hdrs.get("location").map(String::as_str), Some("https://example.com/"));
    }

    #[tokio::test]
    async fn measures_loopback_http_timing_end_to_end() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = tokio::spawn(async move {
            if let Ok((mut s, _)) = listener.accept().await {
                let mut req_buf = [0u8; 512];
                let _ = s.read(&mut req_buf).await;
                let resp = b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nhello";
                let _ = s.write_all(resp).await;
            }
        });

        let res = native_http_timing(
            format!("http://127.0.0.1:{port}/health"),
            Some("GET".to_string()),
            Some(false),
            None,
            Some(3000),
        )
        .await
        .unwrap();
        assert_eq!(res.hops.len(), 1);
        assert_eq!(res.hops[0].status, 200);
        assert_eq!(res.hops[0].body_bytes, 5);
        server.abort();
    }
}

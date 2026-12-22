use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use tokio::net::TcpStream;

use super::http_proxy::normalize_proxy_url;
use super::sysinfo::read_system_proxy;

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProxyTestRequest {
    pub scheme: String, // system | http | https | socks5 | socks5h
    pub host: Option<String>,
    pub port: Option<u16>,
    pub username: Option<String>,
    pub password: Option<String>,
    pub target_url: String,
    pub timeout_ms: Option<u64>,
    #[serde(default)]
    pub fetch_exit_ip: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ProxyTestResult {
    pub ok: bool,
    pub proxy_label: String,
    pub target_url: String,
    pub proxy_tcp_ms: Option<f64>,
    pub total_ms: u64,
    pub http_status: Option<u16>,
    pub exit_ip: Option<String>,
    pub message: String,
}

fn build_proxy_endpoint(req: &ProxyTestRequest) -> Result<(String, Option<(String, u16)>), String> {
    let scheme = req.scheme.trim().to_ascii_lowercase();
    if !matches!(scheme.as_str(), "http" | "https" | "socks5" | "socks5h") {
        return Err(format!("不支持的代理协议：{scheme}"));
    }
    let host = req
        .host
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "请输入代理服务器地址（例如 127.0.0.1）".to_string())?;
    let port = req.port.unwrap_or(7890);
    if port == 0 {
        return Err("代理端口必须在 1–65535 之间".to_string());
    }
    let formatted_host = if host.contains(':') && !host.starts_with('[') {
        format!("[{host}]")
    } else {
        host.to_string()
    };
    let url = format!("{scheme}://{formatted_host}:{port}");
    Ok((url, Some((host.to_string(), port))))
}

#[tauri::command]
pub async fn native_proxy_test(req: ProxyTestRequest) -> Result<ProxyTestResult, String> {
    let target = req.target_url.trim();
    if !(target.starts_with("http://") || target.starts_with("https://")) {
        return Err("目标测试 URL 必须以 http:// 或 https:// 开头".to_string());
    }
    let timeout = Duration::from_millis(req.timeout_ms.unwrap_or(8000).clamp(1000, 30_000));

    let (proxy_url, tcp_target, proxy_label) = if req.scheme.eq_ignore_ascii_case("system") {
        let sys = read_system_proxy().await;
        let raw = if sys.https_enabled {
            sys.https_proxy.as_deref()
        } else if sys.http_enabled {
            sys.http_proxy.as_deref()
        } else {
            None
        };
        match raw.and_then(normalize_proxy_url) {
            Some(u) => {
                let parsed = reqwest::Url::parse(&u).ok();
                let tcp_pair = parsed.and_then(|p| {
                    Some((p.host_str()?.to_string(), p.port_or_known_default()?))
                });
                (Some(u.clone()), tcp_pair, format!("系统代理 ({u})"))
            }
            None => (None, None, "系统代理（当前未开启，按直连测试）".to_string()),
        }
    } else {
        let (u, tcp_pair) = build_proxy_endpoint(&req)?;
        (Some(u.clone()), tcp_pair, u)
    };

    // 1. Optional TCP handshake check to proxy server itself
    let mut proxy_tcp_ms = None;
    if let Some((ref ph, pp)) = tcp_target {
        let addr_str = if ph.contains(':') && !ph.starts_with('[') {
            format!("[{ph}]:{pp}")
        } else {
            format!("{ph}:{pp}")
        };
        let t_tcp = Instant::now();
        match tokio::time::timeout(Duration::from_millis(3000), TcpStream::connect(&addr_str)).await {
            Ok(Ok(_)) => {
                proxy_tcp_ms = Some((t_tcp.elapsed().as_secs_f64() * 1000.0 * 100.0).round() / 100.0);
            }
            Ok(Err(e)) => {
                return Ok(ProxyTestResult {
                    ok: false,
                    proxy_label,
                    target_url: target.to_string(),
                    proxy_tcp_ms: None,
                    total_ms: t_tcp.elapsed().as_millis() as u64,
                    http_status: None,
                    exit_ip: None,
                    message: format!("无法连接代理端口 {addr_str}：{e}"),
                });
            }
            Err(_) => {
                return Ok(ProxyTestResult {
                    ok: false,
                    proxy_label,
                    target_url: target.to_string(),
                    proxy_tcp_ms: None,
                    total_ms: 3000,
                    http_status: None,
                    exit_ip: None,
                    message: format!("连接代理端口 {addr_str} 超时"),
                });
            }
        }
    }

    // 2. Build reqwest client with proxy + optional auth (memory only)
    let mut builder = reqwest::Client::builder()
        .timeout(timeout)
        .user_agent(format!("NetPulse/{}", env!("CARGO_PKG_VERSION")));
    if let Some(ref pu) = proxy_url {
        let mut p = reqwest::Proxy::all(pu).map_err(|e| format!("代理配置无效：{e}"))?;
        if let Some(user) = req.username.as_deref().filter(|s| !s.is_empty()) {
            p = p.basic_auth(user, req.password.as_deref().unwrap_or(""));
        }
        builder = builder.proxy(p);
    } else {
        builder = builder.no_proxy();
    }
    let client = builder
        .build()
        .map_err(|e| format!("初始化代理测试客户端失败：{e}"))?;

    let t0 = Instant::now();
    let res = match client.get(target).send().await {
        Ok(r) => r,
        Err(e) => {
            return Ok(ProxyTestResult {
                ok: false,
                proxy_label,
                target_url: target.to_string(),
                proxy_tcp_ms,
                total_ms: t0.elapsed().as_millis() as u64,
                http_status: None,
                exit_ip: None,
                message: format!("经由代理请求失败：{e}"),
            });
        }
    };
    let status = res.status().as_u16();
    let total_ms = t0.elapsed().as_millis() as u64;
    let ok = status < 500;

    // 3. Optional exit IP check through the same proxy client
    let exit_ip = if req.fetch_exit_ip && ok {
        match client
            .get("https://api.ipify.org")
            .timeout(Duration::from_secs(5))
            .send()
            .await
        {
            Ok(r) if r.status().is_success() => r
                .text()
                .await
                .ok()
                .map(|s| s.trim().to_string())
                .filter(|s| s.parse::<std::net::IpAddr>().is_ok()),
            _ => None,
        }
    } else {
        None
    };

    Ok(ProxyTestResult {
        ok,
        proxy_label,
        target_url: target.to_string(),
        proxy_tcp_ms,
        total_ms,
        http_status: Some(status),
        exit_ip,
        message: format!("HTTP {status} · 代理链路畅通"),
    })
}

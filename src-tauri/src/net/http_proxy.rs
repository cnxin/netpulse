use std::collections::HashMap;
use std::time::{Duration, Instant};

use reqwest::header::{HeaderMap, HeaderName, HeaderValue};
use reqwest::Method;
use serde::{Deserialize, Serialize};

use super::sysinfo::read_system_proxy;

const MAX_RESPONSE_BYTES: usize = 2 * 1024 * 1024; // 2 MB cap

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeHttpRequest {
    pub method: String,
    pub url: String,
    #[serde(default)]
    pub headers: HashMap<String, String>,
    pub body: Option<String>,
    pub timeout_ms: Option<u64>,
    pub proxy_mode: Option<String>, // system | direct | http
    pub proxy_url: Option<String>,
    #[serde(default)]
    pub insecure_tls: bool,
    #[serde(default = "default_true")]
    pub follow_redirects: bool,
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeHttpResponse {
    pub ok: bool,
    pub status: u16,
    pub status_text: String,
    pub elapsed_ms: u64,
    pub headers: HashMap<String, String>,
    pub body: String,
    pub body_bytes: usize,
    pub truncated: bool,
    pub final_url: String,
}

pub fn normalize_proxy_url(raw: &str) -> Option<String> {
    let s = raw.trim();
    if s.is_empty() {
        return None;
    }
    // Windows Registry may store `http=127.0.0.1:7890;https=127.0.0.1:7897`
    let picked = if s.contains('=') {
        let mut https_val = None;
        let mut http_val = None;
        for part in s.split(';') {
            if let Some((k, v)) = part.split_once('=') {
                if k.trim().eq_ignore_ascii_case("https") {
                    https_val = Some(v.trim());
                } else if k.trim().eq_ignore_ascii_case("http") {
                    http_val = Some(v.trim());
                }
            }
        }
        https_val.or(http_val)?
    } else {
        s
    };
    if picked.starts_with("http://")
        || picked.starts_with("https://")
        || picked.starts_with("socks5://")
    {
        Some(picked.to_string())
    } else {
        Some(format!("http://{picked}"))
    }
}

pub async fn build_configured_client(
    proxy_mode: &str,
    custom_proxy: Option<&str>,
    timeout: Duration,
    insecure_tls: bool,
    follow_redirects: bool,
) -> Result<(reqwest::Client, String), String> {
    let mut builder = reqwest::Client::builder()
        .timeout(timeout)
        .user_agent(format!("NetPulse/{}", env!("CARGO_PKG_VERSION")))
        .danger_accept_invalid_certs(insecure_tls);

    if !follow_redirects {
        builder = builder.redirect(reqwest::redirect::Policy::none());
    }

    let route_label = match proxy_mode {
        "direct" => {
            builder = builder.no_proxy();
            "直连".to_string()
        }
        "http" => {
            if let Some(p_url) = custom_proxy.and_then(normalize_proxy_url) {
                let p = reqwest::Proxy::all(&p_url)
                    .map_err(|e| format!("代理地址无效（{p_url}）：{e}"))?;
                builder = builder.proxy(p);
                format!("代理 {p_url}")
            } else {
                builder = builder.no_proxy();
                "直连".to_string()
            }
        }
        _ => {
            // `system` mode: inspect real OS proxy settings.
            let sys = read_system_proxy().await;
            let raw = if sys.https_enabled {
                sys.https_proxy.as_deref()
            } else if sys.http_enabled {
                sys.http_proxy.as_deref()
            } else {
                None
            };
            if let Some(p_url) = raw.and_then(normalize_proxy_url) {
                if let Ok(p) = reqwest::Proxy::all(&p_url) {
                    builder = builder.proxy(p);
                    format!("系统代理 {p_url}")
                } else {
                    "直连".to_string()
                }
            } else {
                "直连".to_string()
            }
        }
    };

    let client = builder
        .build()
        .map_err(|e| format!("初始化 HTTP 客户端失败：{e}"))?;
    Ok((client, route_label))
}

#[tauri::command]
pub async fn native_http_request(req: NativeHttpRequest) -> Result<NativeHttpResponse, String> {
    let url = req.url.trim();
    if !(url.starts_with("http://") || url.starts_with("https://")) {
        return Err("仅支持 http:// 或 https:// 请求地址".to_string());
    }
    let method = Method::from_bytes(req.method.trim().to_ascii_uppercase().as_bytes())
        .map_err(|_| format!("不支持的 HTTP 方法：{}", req.method))?;

    let timeout = Duration::from_millis(req.timeout_ms.unwrap_or(15_000).clamp(500, 60_000));
    let (client, _route) = build_configured_client(
        req.proxy_mode.as_deref().unwrap_or("system"),
        req.proxy_url.as_deref(),
        timeout,
        req.insecure_tls,
        req.follow_redirects,
    )
    .await?;

    let mut header_map = HeaderMap::new();
    for (k, v) in &req.headers {
        if let (Ok(hn), Ok(hv)) = (
            HeaderName::from_bytes(k.trim().as_bytes()),
            HeaderValue::from_str(v),
        ) {
            header_map.insert(hn, hv);
        }
    }

    let mut rb = client.request(method, url).headers(header_map);
    if let Some(body) = req.body {
        if !body.is_empty() {
            rb = rb.body(body);
        }
    }

    let started = Instant::now();
    let res = rb.send().await.map_err(|e| format!("HTTP 请求失败：{e}"))?;
    let status = res.status();
    let final_url = res.url().to_string();

    let mut out_headers = HashMap::new();
    for (k, v) in res.headers() {
        out_headers.insert(
            k.as_str().to_string(),
            v.to_str().unwrap_or("<binary>").to_string(),
        );
    }

    let bytes = res
        .bytes()
        .await
        .map_err(|e| format!("读取响应体失败：{e}"))?;
    let elapsed_ms = started.elapsed().as_millis() as u64;
    let total_len = bytes.len();
    let truncated = total_len > MAX_RESPONSE_BYTES;
    let slice = if truncated {
        &bytes[..MAX_RESPONSE_BYTES]
    } else {
        &bytes[..]
    };
    let body = String::from_utf8_lossy(slice).to_string();

    Ok(NativeHttpResponse {
        ok: status.is_success(),
        status: status.as_u16(),
        status_text: status.canonical_reason().unwrap_or("").to_string(),
        elapsed_ms,
        headers: out_headers,
        body,
        body_bytes: total_len,
        truncated,
        final_url,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalizes_windows_and_plain_proxy_strings() {
        assert_eq!(
            normalize_proxy_url("http=127.0.0.1:7890;https=127.0.0.1:7897").as_deref(),
            Some("http://127.0.0.1:7897")
        );
        assert_eq!(
            normalize_proxy_url("127.0.0.1:7890").as_deref(),
            Some("http://127.0.0.1:7890")
        );
        assert_eq!(
            normalize_proxy_url("http://127.0.0.1:8889").as_deref(),
            Some("http://127.0.0.1:8889")
        );
    }
}

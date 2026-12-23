use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::net::http_proxy::build_configured_client;

pub const DEFAULT_ICP_API_URL: &str = "https://uapis.cn/api/v1/network/icp?domain={domain}";

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IcpLookupRequest {
    pub query: String,
    pub api_url_template: Option<String>,
    pub api_key: Option<String>,
    pub auth_header: Option<String>,
    pub timeout_ms: Option<u64>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct IcpRecord {
    pub query: String,
    pub domain: String,
    pub found: bool,
    pub unit_name: Option<String>,
    pub nature_name: Option<String>,
    pub main_licence: Option<String>,
    pub service_licence: Option<String>,
    pub service_name: Option<String>,
    pub update_time: Option<String>,
    pub limit_access: Option<String>,
    pub source: String,
    pub error: Option<String>,
}

pub fn normalize_icp_domain(raw: &str) -> String {
    let mut s = raw.trim().to_string();
    if s.is_empty() {
        return String::new();
    }
    if s.contains('.') && !s.contains('备') {
        let lower = s.to_ascii_lowercase();
        let without_scheme = lower
            .strip_prefix("https://")
            .or_else(|| lower.strip_prefix("http://"))
            .unwrap_or(&lower);
        let host = without_scheme
            .split(['/', '?', '#', ':'])
            .next()
            .unwrap_or("")
            .trim_end_matches('.');
        let stripped = host.strip_prefix("www.").unwrap_or(host);
        s = stripped.to_string();
    }
    s
}

fn url_encode_query(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// Parses an HTTP status code + raw JSON body into a normalized `IcpRecord`.
pub fn parse_icp_response(
    status_code: u16,
    raw_body: &str,
    raw_query: &str,
    normalized: &str,
    using_default: bool,
    source: &str,
) -> IcpRecord {
    let make_err = |msg: String| IcpRecord {
        query: raw_query.to_string(),
        domain: normalized.to_string(),
        found: false,
        unit_name: None,
        nature_name: None,
        main_licence: None,
        service_licence: None,
        service_name: None,
        update_time: None,
        limit_access: None,
        source: source.to_string(),
        error: Some(msg),
    };

    match status_code {
        404 => return make_err("未查询到该域名的 ICP 备案记录".to_string()),
        400 => return make_err("域名格式无效，请检查后重试".to_string()),
        429 => {
            return make_err(if using_default {
                "公开免费接口请求过于频繁（HTTP 429），请稍后再试或使用下方官方网页直达".to_string()
            } else {
                "自定义接口请求过于频繁（HTTP 429）".to_string()
            });
        }
        502..=504 => {
            return make_err(if using_default {
                format!("公开免费接口临时维护或繁忙（HTTP {status_code}），请使用下方直达入口或配置自定义 API")
            } else {
                format!("自定义接口服务暂不可用（HTTP {status_code}）")
            });
        }
        200 => {}
        other => return make_err(format!("接口返回异常状态码 HTTP {other}")),
    }

    let body: Value = match serde_json::from_str(raw_body) {
        Ok(v) => v,
        Err(_) => return make_err("接口返回内容不是有效 JSON".to_string()),
    };

    let Some(root_obj) = body.as_object() else {
        return make_err("响应不是 JSON 对象".to_string());
    };

    // Unwrap common nested containers: `params` / `data` / `result` / `list[0]`
    let mut node = root_obj;
    for key in ["params", "data", "result"] {
        if let Some(child) = node.get(key) {
            if let Some(obj) = child.as_object() {
                node = obj;
                break;
            } else if let Some(first) = child.as_array().and_then(|a| a.first()).and_then(|v| v.as_object()) {
                node = first;
                break;
            }
        }
    }
    if let Some(first) = node
        .get("list")
        .and_then(|v| v.as_array())
        .and_then(|a| a.first())
        .and_then(|v| v.as_object())
    {
        node = first;
    }

    let pick = |keys: &[&str]| -> Option<String> {
        for k in keys {
            if let Some(val) = node.get(*k) {
                let s = match val {
                    Value::String(st) => st.trim().to_string(),
                    Value::Number(n) => n.to_string(),
                    _ => String::new(),
                };
                if !s.is_empty() && s != "null" && s != "-" {
                    return Some(s);
                }
            }
        }
        None
    };

    let service_licence = pick(&[
        "serviceLicence",
        "icp",
        "site_license",
        "licence",
        "license",
        "siteLicense",
    ]);
    let main_licence = pick(&[
        "mainLicence",
        "main_licence",
        "mainLicense",
        "subject_license",
    ]);
    let unit_name = pick(&["unitName", "unit_name", "organizer", "company", "owner", "name"]);
    let nature_name = pick(&["natureName", "nature", "type", "unitType"]);
    let service_name = pick(&["serviceName", "siteName", "site_name", "title", "webName"]);
    let domain = pick(&["domain", "host"]).unwrap_or_else(|| normalized.to_string());
    let update_time = pick(&[
        "updateRecordTime",
        "audit_time",
        "updateTime",
        "verifyTime",
        "time",
    ]);
    let limit_access = pick(&["limitAccess", "limit_access", "status"]);

    let found = service_licence.is_some() || main_licence.is_some() || unit_name.is_some();
    let api_msg = root_obj
        .get("msg")
        .or_else(|| root_obj.get("message"))
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());

    IcpRecord {
        query: raw_query.to_string(),
        domain,
        found,
        unit_name,
        nature_name,
        main_licence,
        service_licence,
        service_name,
        update_time,
        limit_access,
        source: source.to_string(),
        error: if found {
            None
        } else {
            Some(api_msg.unwrap_or_else(|| "未查询到该域名的 ICP 备案记录".to_string()))
        },
    }
}

/// Compliant Rust native ICP lookup (zero CORS restrictions, uses OS proxy cleanly).
/// Does NOT scrape MIIT or bypass CAPTCHAs: queries the documented keyless UApiPro OpenAPI
/// or the user's configured custom API template.
pub async fn native_icp_lookup(req: IcpLookupRequest) -> Result<IcpRecord, String> {
    let raw_query = req.query.trim().to_string();
    let normalized = normalize_icp_domain(&raw_query);
    if normalized.is_empty() {
        return Err("请输入有效域名".to_string());
    }

    let custom_tmpl = req
        .api_url_template
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let using_default = custom_tmpl.is_none();

    let is_domain_like = raw_query.contains('.') && !raw_query.contains('备');
    if using_default && !is_domain_like {
        return Ok(IcpRecord {
            query: raw_query,
            domain: normalized,
            found: false,
            unit_name: None,
            nature_name: None,
            main_licence: None,
            service_licence: None,
            service_name: None,
            update_time: None,
            limit_access: None,
            source: "UApiPro (uapis.cn)".to_string(),
            error: Some(
                "默认公开接口仅支持按域名查询；查主办单位或备案号请点「工信部官网」或配置自定义 API"
                    .to_string(),
            ),
        });
    }

    let tmpl = custom_tmpl.unwrap_or(DEFAULT_ICP_API_URL);
    let encoded_dom = url_encode_query(&normalized);
    let encoded_key = if using_default {
        String::new()
    } else {
        url_encode_query(req.api_key.as_deref().unwrap_or("").trim())
    };
    let resolved_url = if tmpl.contains("{domain}") || tmpl.contains("{query}") {
        tmpl.replace("{domain}", &encoded_dom)
            .replace("{query}", &encoded_dom)
            .replace("{key}", &encoded_key)
    } else {
        format!("{tmpl}{encoded_dom}")
    };

    let parsed_url = reqwest::Url::parse(&resolved_url)
        .map_err(|_| format!("无效的 ICP 接口地址：{resolved_url}"))?;
    if !matches!(parsed_url.scheme(), "http" | "https") {
        return Err("ICP 接口仅支持 http:// 或 https:// 协议".to_string());
    }

    let timeout = Duration::from_millis(req.timeout_ms.unwrap_or(10_000).clamp(2000, 25_000));
    let (client, route_label) = build_configured_client("system", None, timeout, false, true).await?;
    let source = if using_default {
        format!("UApiPro (uapis.cn) · {route_label}")
    } else {
        format!("自定义 API · {route_label}")
    };

    let mut builder = client
        .get(&resolved_url)
        .header("Accept", "application/json")
        .header("User-Agent", "NetPulse/3.0");
    if !using_default {
        if let Some(auth) = req
            .auth_header
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            builder = builder.header("Authorization", auth);
        }
    }

    let res = match builder.send().await {
        Ok(r) => r,
        Err(e) => {
            return Ok(IcpRecord {
                query: raw_query,
                domain: normalized,
                found: false,
                unit_name: None,
                nature_name: None,
                main_licence: None,
                service_licence: None,
                service_name: None,
                update_time: None,
                limit_access: None,
                source,
                error: Some(format!("接口连接失败：{e}")),
            });
        }
    };

    let status = res.status().as_u16();
    let body_text = res.text().await.unwrap_or_default();
    Ok(parse_icp_response(
        status,
        &body_text,
        &raw_query,
        &normalized,
        using_default,
        &source,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalizes_urls_and_parses_uapis_icp_json() {
        assert_eq!(normalize_icp_domain("https://www.Baidu.com/index.html"), "baidu.com");
        assert_eq!(normalize_icp_domain("qq.com:443"), "qq.com");

        let raw = r#"{"code":"200","domain":"baidu.com","serviceLicence":"京ICP证030173号-1","unitName":"北京百度网讯科技有限公司","natureName":"企业/组织","msg":"查询成功"}"#;
        let rec = parse_icp_response(200, raw, "baidu.com", "baidu.com", true, "UApiPro");
        assert!(rec.found);
        assert_eq!(rec.service_licence.as_deref(), Some("京ICP证030173号-1"));
        assert_eq!(rec.unit_name.as_deref(), Some("北京百度网讯科技有限公司"));
        assert_eq!(rec.nature_name.as_deref(), Some("企业/组织"));

        let not_found = parse_icp_response(404, "", "example.invalid", "example.invalid", true, "UApiPro");
        assert!(!not_found.found);
        assert!(not_found.error.is_some());
    }
}

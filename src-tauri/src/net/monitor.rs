use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use serde_json::json;

use super::http_proxy::build_configured_client;
use super::ping::{native_ping, native_tcping};

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MonitorTargetInput {
    pub id: String,
    pub name: String,
    pub kind: String, // ping | tcping | http
    pub target: String,
    pub port: Option<u16>,
    pub timeout_ms: Option<u64>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MonitorSampleResult {
    pub id: String,
    pub ok: bool,
    pub rtt_ms: Option<f64>,
    pub status_label: String,
    pub message: String,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WebhookAlertRequest {
    pub channel: String, // feishu | dingtalk | wecom | generic
    pub url: String,
    pub title: String,
    pub message: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WebhookAlertResult {
    pub ok: bool,
    pub status: u16,
    pub response_snippet: String,
}

async fn check_single_target(item: MonitorTargetInput) -> MonitorSampleResult {
    let timeout_ms = item.timeout_ms.unwrap_or(2500).clamp(500, 10_000);
    match item.kind.to_ascii_lowercase().as_str() {
        "tcping" => {
            let port = item.port.unwrap_or(443);
            match native_tcping(item.target, port, Some(timeout_ms)).await {
                Ok(r) => MonitorSampleResult {
                    id: item.id,
                    ok: r.ok,
                    rtt_ms: r.rtt_ms,
                    status_label: if r.ok { "开放" } else { "异常" }.to_string(),
                    message: r.message,
                },
                Err(e) => MonitorSampleResult {
                    id: item.id,
                    ok: false,
                    rtt_ms: None,
                    status_label: "错误".to_string(),
                    message: e,
                },
            }
        }
        "http" => {
            let url = if item.target.starts_with("http://") || item.target.starts_with("https://") {
                item.target.clone()
            } else {
                format!("https://{}", item.target)
            };
            let t0 = Instant::now();
            match build_configured_client("system", None, Duration::from_millis(timeout_ms), false, true).await {
                Ok((client, _)) => match client.get(&url).send().await {
                    Ok(res) => {
                        let ms = (t0.elapsed().as_secs_f64() * 1000.0 * 100.0).round() / 100.0;
                        let code = res.status().as_u16();
                        let ok = code < 400;
                        MonitorSampleResult {
                            id: item.id,
                            ok,
                            rtt_ms: Some(ms),
                            status_label: format!("HTTP {code}"),
                            message: if ok { "正常响应".to_string() } else { format!("异常状态码 {code}") },
                        }
                    }
                    Err(e) => MonitorSampleResult {
                        id: item.id,
                        ok: false,
                        rtt_ms: None,
                        status_label: "失败".to_string(),
                        message: e.to_string(),
                    },
                },
                Err(e) => MonitorSampleResult {
                    id: item.id,
                    ok: false,
                    rtt_ms: None,
                    status_label: "错误".to_string(),
                    message: e,
                },
            }
        }
        _ => match native_ping(item.target, Some(timeout_ms)).await {
            Ok(r) => MonitorSampleResult {
                id: item.id,
                ok: r.ok,
                rtt_ms: r.rtt_ms,
                status_label: if r.ok { "在线" } else { "掉线" }.to_string(),
                message: r.message,
            },
            Err(e) => MonitorSampleResult {
                id: item.id,
                ok: false,
                rtt_ms: None,
                status_label: "错误".to_string(),
                message: e,
            },
        },
    }
}

#[tauri::command]
pub async fn native_monitor_tick(
    targets: Vec<MonitorTargetInput>,
) -> Result<Vec<MonitorSampleResult>, String> {
    if targets.len() > 32 {
        return Err("单轮监控目标上限为 32 个".to_string());
    }
    let mut handles = Vec::with_capacity(targets.len());
    for t in targets {
        handles.push(tokio::spawn(check_single_target(t)));
    }
    let mut results = Vec::with_capacity(handles.len());
    for h in handles {
        if let Ok(res) = h.await {
            results.push(res);
        }
    }
    Ok(results)
}

pub fn build_webhook_payload(channel: &str, title: &str, message: &str) -> serde_json::Value {
    let full = format!("[NetPulse 监控告警] {title}\n{message}");
    match channel.trim().to_ascii_lowercase().as_str() {
        "feishu" => json!({
            "msg_type": "text",
            "content": { "text": full }
        }),
        "dingtalk" => json!({
            "msgtype": "text",
            "text": { "content": full }
        }),
        "wecom" => json!({
            "msgtype": "text",
            "text": { "content": full }
        }),
        _ => json!({
            "source": "NetPulse",
            "title": title,
            "message": message
        }),
    }
}

#[tauri::command]
pub async fn native_send_webhook(req: WebhookAlertRequest) -> Result<WebhookAlertResult, String> {
    let url = req.url.trim();
    if !(url.starts_with("https://") || url.starts_with("http://")) {
        return Err("Webhook URL 必须以 https:// 或 http:// 开头".to_string());
    }
    let (client, _) = build_configured_client("system", None, Duration::from_secs(10), false, true).await?;
    let payload = build_webhook_payload(&req.channel, &req.title, &req.message);
    let res = client
        .post(url)
        .json(&payload)
        .send()
        .await
        .map_err(|e| format!("Webhook 推送失败：{e}"))?;
    let status = res.status().as_u16();
    let ok = res.status().is_success();
    let body = res.text().await.unwrap_or_default();
    let snippet: String = body.chars().take(180).collect();
    Ok(WebhookAlertResult {
        ok,
        status,
        response_snippet: snippet,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_channel_specific_webhook_json() {
        let f = build_webhook_payload("feishu", "主链路掉线", "223.5.5.5 连续 3 次超时");
        assert_eq!(f["msg_type"], "text");
        assert!(f["content"]["text"].as_str().unwrap().contains("主链路掉线"));

        let d = build_webhook_payload("dingtalk", "恢复", "ok");
        assert_eq!(d["msgtype"], "text");
        assert!(d["text"]["content"].as_str().unwrap().contains("恢复"));

        let w = build_webhook_payload("wecom", "测试", "hi");
        assert_eq!(w["msgtype"], "text");
    }
}

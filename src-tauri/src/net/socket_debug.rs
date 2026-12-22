use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio::net::{lookup_host, TcpStream, UdpSocket};
use tokio_rustls::TlsConnector;

use super::tls_cert::{build_standard_tls_config, make_server_name};
use super::validate_host;

const MAX_RECV_BYTES: usize = 256 * 1024;

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SocketExchangeRequest {
    pub protocol: String, // tcp | tls | udp
    pub host: String,
    pub port: u16,
    pub payload: String,
    #[serde(default)]
    pub payload_is_hex: bool,
    pub line_ending: Option<String>, // none | lf | crlf
    pub timeout_ms: Option<u64>,
    pub sni: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SocketExchangeResult {
    pub protocol: String,
    pub remote_addr: String,
    pub connect_ms: f64,
    pub rtt_ms: f64,
    pub bytes_sent: usize,
    pub bytes_received: usize,
    pub text: String,
    pub hex: String,
    pub truncated: bool,
}

fn round2(ms: f64) -> f64 {
    (ms * 100.0).round() / 100.0
}

pub fn decode_payload_bytes(
    payload: &str,
    is_hex: bool,
    line_ending: Option<&str>,
) -> Result<Vec<u8>, String> {
    if is_hex {
        let clean: String = payload.chars().filter(|c| !c.is_whitespace()).collect();
        if clean.is_empty() {
            return Ok(Vec::new());
        }
        if clean.len() % 2 != 0 {
            return Err("十六进制报文长度必须为偶数".to_string());
        }
        hex::decode(&clean).map_err(|_| "十六进制报文包含非法字符（仅允许 0-9 A-F）".to_string())
    } else {
        let mut s = payload.to_string();
        match line_ending.unwrap_or("none") {
            "lf" => s.push('\n'),
            "crlf" => s.push_str("\r\n"),
            _ => {}
        }
        Ok(s.into_bytes())
    }
}

fn format_hex_dump(bytes: &[u8]) -> String {
    bytes
        .chunks(16)
        .enumerate()
        .map(|(row, chunk)| {
            let hex_part: String = chunk
                .iter()
                .map(|b| format!("{b:02X}"))
                .collect::<Vec<_>>()
                .join(" ");
            let ascii_part: String = chunk
                .iter()
                .map(|&b| if (0x20..=0x7E).contains(&b) { b as char } else { '.' })
                .collect();
            format!("{:04X}  {:<47}  {}", row * 16, hex_part, ascii_part)
        })
        .collect::<Vec<_>>()
        .join("\n")
}

async fn stream_exchange<S: AsyncRead + AsyncWrite + Unpin>(
    stream: &mut S,
    send_bytes: &[u8],
    timeout: Duration,
) -> Result<(Vec<u8>, f64, bool), String> {
    let t0 = Instant::now();
    if !send_bytes.is_empty() {
        tokio::time::timeout(timeout, stream.write_all(send_bytes))
            .await
            .map_err(|_| "发送数据超时".to_string())?
            .map_err(|e| format!("发送数据失败：{e}"))?;
        let _ = stream.flush().await;
    }

    let mut received = Vec::new();
    let mut buf = [0u8; 4096];
    let mut first_rtt: Option<f64> = None;
    let mut truncated = false;

    let deadline = Instant::now() + timeout;
    loop {
        let rem = deadline.saturating_duration_since(Instant::now());
        if rem.is_zero() {
            break;
        }
        // Once we received initial response, stop quickly if idle for 300ms (keep-alive servers!)
        let read_wait = if received.is_empty() {
            rem
        } else {
            rem.min(Duration::from_millis(300))
        };
        match tokio::time::timeout(read_wait, stream.read(&mut buf)).await {
            Ok(Ok(0)) => break,
            Ok(Ok(n)) => {
                if first_rtt.is_none() {
                    first_rtt = Some(t0.elapsed().as_secs_f64() * 1000.0);
                }
                if received.len() + n > MAX_RECV_BYTES {
                    let take = MAX_RECV_BYTES - received.len();
                    received.extend_from_slice(&buf[..take]);
                    truncated = true;
                    break;
                }
                received.extend_from_slice(&buf[..n]);
            }
            Ok(Err(e)) => {
                if received.is_empty() {
                    return Err(format!("读取响应失败：{e}"));
                }
                break;
            }
            Err(_) => break,
        }
    }

    let rtt = first_rtt.unwrap_or_else(|| t0.elapsed().as_secs_f64() * 1000.0);
    Ok((received, round2(rtt), truncated))
}

#[tauri::command]
pub async fn native_socket_exchange(
    req: SocketExchangeRequest,
) -> Result<SocketExchangeResult, String> {
    let proto = req.protocol.trim().to_ascii_lowercase();
    if !matches!(proto.as_str(), "tcp" | "tls" | "udp") {
        return Err("仅支持 tcp / tls / udp 协议".to_string());
    }
    let clean_host = validate_host(&req.host)?;
    if req.port == 0 {
        return Err("端口必须在 1–65535 之间".to_string());
    }
    let send_bytes = decode_payload_bytes(
        &req.payload,
        req.payload_is_hex,
        req.line_ending.as_deref(),
    )?;
    let timeout = Duration::from_millis(req.timeout_ms.unwrap_or(3000).clamp(300, 15_000));

    let lookup_target = if clean_host.contains(':') && !clean_host.starts_with('[') {
        format!("[{clean_host}]:{}", req.port)
    } else {
        format!("{clean_host}:{}", req.port)
    };
    let remote = tokio::time::timeout(timeout, lookup_host(&lookup_target))
        .await
        .map_err(|_| "DNS 解析超时".to_string())?
        .map_err(|e| format!("DNS 解析失败：{e}"))?
        .next()
        .ok_or_else(|| "未解析到目标 IP 地址".to_string())?;

    if proto == "udp" {
        let bind_addr = if remote.is_ipv6() { "[::]:0" } else { "0.0.0.0:0" };
        let t_conn = Instant::now();
        let sock = UdpSocket::bind(bind_addr)
            .await
            .map_err(|e| format!("绑定 UDP 套接字失败：{e}"))?;
        sock.connect(remote)
            .await
            .map_err(|e| format!("UDP 目标关联失败：{e}"))?;
        let connect_ms = round2(t_conn.elapsed().as_secs_f64() * 1000.0);

        let t0 = Instant::now();
        if !send_bytes.is_empty() {
            sock.send(&send_bytes)
                .await
                .map_err(|e| format!("发送 UDP 报文失败：{e}"))?;
        }
        let mut buf = vec![0u8; 65_535];
        let received = match tokio::time::timeout(timeout, sock.recv(&mut buf)).await {
            Ok(Ok(n)) => buf[..n].to_vec(),
            Ok(Err(e)) => return Err(format!("接收 UDP 报文失败：{e}")),
            Err(_) => Vec::new(),
        };
        let rtt_ms = round2(t0.elapsed().as_secs_f64() * 1000.0);
        return Ok(SocketExchangeResult {
            protocol: "UDP".to_string(),
            remote_addr: remote.to_string(),
            connect_ms,
            rtt_ms,
            bytes_sent: send_bytes.len(),
            bytes_received: received.len(),
            text: String::from_utf8_lossy(&received).to_string(),
            hex: format_hex_dump(&received),
            truncated: false,
        });
    }

    let t_conn = Instant::now();
    let mut tcp = tokio::time::timeout(timeout, TcpStream::connect(remote))
        .await
        .map_err(|_| format!("TCP 连接超时（{remote}）"))?
        .map_err(|e| format!("TCP 连接失败（{remote}）：{e}"))?;

    let (received, rtt_ms, truncated, connect_ms) = if proto == "tls" {
        let cfg = build_standard_tls_config(false)?;
        let connector = TlsConnector::from(cfg);
        let sni_host = req
            .sni
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or(&clean_host);
        let server_name = make_server_name(sni_host)?;
        let mut tls = tokio::time::timeout(timeout, connector.connect(server_name, tcp))
            .await
            .map_err(|_| "TLS 握手超时".to_string())?
            .map_err(|e| format!("TLS 握手失败：{e}"))?;
        let conn_ms = round2(t_conn.elapsed().as_secs_f64() * 1000.0);
        let (rx, rtt, trunc) = stream_exchange(&mut tls, &send_bytes, timeout).await?;
        (rx, rtt, trunc, conn_ms)
    } else {
        let conn_ms = round2(t_conn.elapsed().as_secs_f64() * 1000.0);
        let (rx, rtt, trunc) = stream_exchange(&mut tcp, &send_bytes, timeout).await?;
        (rx, rtt, trunc, conn_ms)
    };

    Ok(SocketExchangeResult {
        protocol: proto.to_ascii_uppercase(),
        remote_addr: remote.to_string(),
        connect_ms,
        rtt_ms,
        bytes_sent: send_bytes.len(),
        bytes_received: received.len(),
        text: String::from_utf8_lossy(&received).to_string(),
        hex: format_hex_dump(&received),
        truncated,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::net::TcpListener;

    #[test]
    fn decodes_hex_and_text_payloads() {
        assert_eq!(decode_payload_bytes("48 69", true, None).unwrap(), b"Hi");
        assert_eq!(
            decode_payload_bytes("PING", false, Some("crlf")).unwrap(),
            b"PING\r\n"
        );
        assert!(decode_payload_bytes("ABC", true, None).is_err());
    }

    #[tokio::test]
    async fn exchanges_tcp_and_udp_on_loopback() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let tcp_port = listener.local_addr().unwrap().port();
        let tcp_srv = tokio::spawn(async move {
            if let Ok((mut s, _)) = listener.accept().await {
                let mut b = [0u8; 64];
                if let Ok(n) = s.read(&mut b).await {
                    let _ = s.write_all(&b[..n]).await;
                }
            }
        });

        let res = native_socket_exchange(SocketExchangeRequest {
            protocol: "tcp".to_string(),
            host: "127.0.0.1".to_string(),
            port: tcp_port,
            payload: "PING".to_string(),
            payload_is_hex: false,
            line_ending: Some("crlf".to_string()),
            timeout_ms: Some(1500),
            sni: None,
        })
        .await
        .unwrap();
        assert_eq!(res.text, "PING\r\n");
        assert_eq!(res.bytes_received, 6);
        tcp_srv.abort();
    }
}

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::client::WebPkiServerVerifier;
use rustls::{ClientConfig, DigitallySignedStruct, RootCertStore, SignatureScheme};
use rustls_pki_types::{CertificateDer, ServerName, UnixTime};
use serde::Serialize;
use sha2::{Digest, Sha256};
use tokio::net::{lookup_host, TcpStream};
use tokio_rustls::TlsConnector;
use x509_parser::extensions::GeneralName;
use x509_parser::prelude::*;

use super::validate_host;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CertChainEntry {
    pub index: usize,
    pub subject: String,
    pub common_name: Option<String>,
    pub issuer: String,
    pub issuer_org: Option<String>,
    pub sans: Vec<String>,
    pub not_before: String,
    pub not_after: String,
    pub days_remaining: i64,
    pub is_expired: bool,
    pub is_self_signed: bool,
    pub serial_hex: String,
    pub sig_algorithm: String,
    pub sha256_fingerprint: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TlsInspectResult {
    pub host: String,
    pub sni: String,
    pub port: u16,
    pub resolved_ip: String,
    pub tcp_ms: f64,
    pub tls_ms: f64,
    pub protocol_version: String,
    pub cipher_suite: String,
    pub chain_trusted: bool,
    pub verify_error: Option<String>,
    pub chain: Vec<CertChainEntry>,
}

#[derive(Debug)]
struct CapturingVerifier {
    inner: Arc<WebPkiServerVerifier>,
    captured: Arc<Mutex<Vec<Vec<u8>>>>,
    verify_error: Arc<Mutex<Option<String>>>,
}

impl ServerCertVerifier for CapturingVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
        server_name: &ServerName<'_>,
        ocsp_response: &[u8],
        now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        let mut chain = Vec::with_capacity(1 + intermediates.len());
        chain.push(end_entity.as_ref().to_vec());
        for c in intermediates {
            chain.push(c.as_ref().to_vec());
        }
        if let Ok(mut guard) = self.captured.lock() {
            *guard = chain;
        }
        if let Err(e) =
            self.inner
                .verify_server_cert(end_entity, intermediates, server_name, ocsp_response, now)
        {
            if let Ok(mut guard) = self.verify_error.lock() {
                *guard = Some(e.to_string());
            }
        }
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        self.inner.verify_tls12_signature(message, cert, dss)
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        self.inner.verify_tls13_signature(message, cert, dss)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.inner.supported_verify_schemes()
    }
}

pub fn build_root_store() -> RootCertStore {
    let mut store = RootCertStore::empty();
    store.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    store
}

#[allow(deprecated)]
pub fn build_standard_tls_config(alpn_http1: bool) -> Result<Arc<ClientConfig>, String> {
    #[allow(deprecated)]
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let mut cfg = ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .map_err(|e| format!("初始化 TLS 协议失败：{e}"))?
        .with_root_certificates(build_root_store())
        .with_no_client_auth();
    if alpn_http1 {
        cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
    }
    Ok(Arc::new(cfg))
}

fn format_colon_hex(bytes: &[u8]) -> String {
    bytes
        .iter()
        .map(|b| format!("{b:02X}"))
        .collect::<Vec<_>>()
        .join(":")
}

fn parse_der_cert(der: &[u8], index: usize, now_unix: i64) -> Result<CertChainEntry, String> {
    let (_, cert) =
        parse_x509_certificate(der).map_err(|e| format!("解析 X.509 证书失败：{e}"))?;

    let subject = cert.subject().to_string();
    let issuer = cert.issuer().to_string();
    let common_name = cert
        .subject()
        .iter_common_name()
        .next()
        .and_then(|a| a.as_str().ok())
        .map(|s| s.to_string());
    let issuer_org = cert
        .issuer()
        .iter_organization()
        .next()
        .and_then(|a| a.as_str().ok())
        .or_else(|| {
            cert.issuer()
                .iter_common_name()
                .next()
                .and_then(|a| a.as_str().ok())
        })
        .map(|s| s.to_string());

    let mut sans = Vec::new();
    if let Ok(Some(ext)) = cert.subject_alternative_name() {
        for name in &ext.value.general_names {
            match name {
                GeneralName::DNSName(d) => sans.push((*d).to_string()),
                GeneralName::IPAddress(raw) => {
                    if raw.len() == 4 {
                        let ip = Ipv4Addr::new(raw[0], raw[1], raw[2], raw[3]);
                        sans.push(ip.to_string());
                    } else if raw.len() == 16 {
                        let mut oct = [0u8; 16];
                        oct.copy_from_slice(raw);
                        sans.push(Ipv6Addr::from(oct).to_string());
                    }
                }
                _ => {}
            }
        }
    }

    let nb = cert.validity().not_before;
    let na = cert.validity().not_after;
    let na_ts = na.timestamp();
    let diff_secs = na_ts - now_unix;
    let days_remaining = diff_secs / 86_400;
    let is_expired = diff_secs < 0;
    let is_self_signed = cert.subject() == cert.issuer();

    let not_before = nb
        .to_rfc2822()
        .unwrap_or_else(|_| nb.to_string());
    let not_after = na
        .to_rfc2822()
        .unwrap_or_else(|_| na.to_string());

    let fingerprint = format_colon_hex(&Sha256::digest(der));
    let serial_hex = cert.raw_serial_as_string().to_ascii_uppercase();
    let sig_algorithm = cert.signature_algorithm.algorithm.to_id_string();

    Ok(CertChainEntry {
        index,
        subject,
        common_name,
        issuer,
        issuer_org,
        sans,
        not_before,
        not_after,
        days_remaining,
        is_expired,
        is_self_signed,
        serial_hex,
        sig_algorithm,
        sha256_fingerprint: fingerprint,
    })
}

pub fn make_server_name(sni: &str) -> Result<ServerName<'static>, String> {
    if let Ok(ip) = sni.parse::<IpAddr>() {
        Ok(ServerName::IpAddress(ip.into()))
    } else {
        ServerName::try_from(sni.to_string())
            .map_err(|_| format!("无效的 SNI 主机名：{sni}"))
    }
}

#[tauri::command]
pub async fn native_tls_inspect(
    host: String,
    port: Option<u16>,
    sni: Option<String>,
    origin_ip: Option<String>,
    timeout_ms: Option<u64>,
) -> Result<TlsInspectResult, String> {
    let clean_host = validate_host(&host)?;
    let port = port.unwrap_or(443);
    if port == 0 {
        return Err("端口必须在 1–65535 之间".to_string());
    }
    let clean_sni = match sni.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        Some(s) => validate_host(s)?,
        None => clean_host.clone(),
    };
    let connect_host = match origin_ip.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        Some(ip) => validate_host(ip)?,
        None => clean_host.clone(),
    };
    let timeout = Duration::from_millis(timeout_ms.unwrap_or(8000).clamp(1000, 20_000));

    let lookup_target = if connect_host.contains(':') && !connect_host.starts_with('[') {
        format!("[{connect_host}]:{port}")
    } else {
        format!("{connect_host}:{port}")
    };

    let resolved = tokio::time::timeout(timeout, lookup_host(&lookup_target))
        .await
        .map_err(|_| "DNS 解析超时".to_string())?
        .map_err(|e| format!("DNS 解析失败：{e}"))?
        .next()
        .ok_or_else(|| "未解析到目标 IP 地址".to_string())?;
    let resolved_ip = resolved.ip().to_string();

    let t_tcp = Instant::now();
    let tcp = tokio::time::timeout(timeout, TcpStream::connect(resolved))
        .await
        .map_err(|_| format!("TCP 连接超时（{resolved_ip}:{port}）"))?
        .map_err(|e| format!("TCP 连接失败（{resolved_ip}:{port}）：{e}"))?;
    let tcp_ms = (t_tcp.elapsed().as_secs_f64() * 1000.0 * 100.0).round() / 100.0;

    #[allow(deprecated)]
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let inner_verifier = WebPkiServerVerifier::builder_with_provider(
        Arc::new(build_root_store()),
        Arc::clone(&provider),
    )
    .build()
    .map_err(|e| format!("初始化证书校验器失败：{e}"))?;

    let captured = Arc::new(Mutex::new(Vec::<Vec<u8>>::new()));
    let verify_error = Arc::new(Mutex::new(None::<String>));
    let verifier = Arc::new(CapturingVerifier {
        inner: inner_verifier,
        captured: Arc::clone(&captured),
        verify_error: Arc::clone(&verify_error),
    });

    let cfg = ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .map_err(|e| format!("初始化 TLS 协议失败：{e}"))?
        .dangerous()
        .with_custom_certificate_verifier(verifier)
        .with_no_client_auth();

    let connector = TlsConnector::from(Arc::new(cfg));
    let server_name = make_server_name(&clean_sni)?;

    let t_tls = Instant::now();
    let tls_stream = tokio::time::timeout(timeout, connector.connect(server_name, tcp))
        .await
        .map_err(|_| "TLS 握手超时".to_string())?
        .map_err(|e| format!("TLS 握手失败：{e}"))?;
    let tls_ms = (t_tls.elapsed().as_secs_f64() * 1000.0 * 100.0).round() / 100.0;

    let (_, conn) = tls_stream.get_ref();
    let protocol_version = conn
        .protocol_version()
        .map(|v| format!("{v:?}"))
        .unwrap_or_else(|| "Unknown".to_string());
    let cipher_suite = conn
        .negotiated_cipher_suite()
        .map(|cs| format!("{:?}", cs.suite()))
        .unwrap_or_else(|| "Unknown".to_string());

    let now_unix = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);

    let raw_certs = captured.lock().map(|g| g.clone()).unwrap_or_default();
    let mut chain = Vec::with_capacity(raw_certs.len());
    for (idx, der) in raw_certs.iter().enumerate() {
        chain.push(parse_der_cert(der, idx, now_unix)?);
    }

    let err_opt = verify_error.lock().ok().and_then(|g| g.clone());
    let chain_trusted = err_opt.is_none() && !chain.is_empty();

    Ok(TlsInspectResult {
        host: clean_host,
        sni: clean_sni,
        port,
        resolved_ip,
        tcp_ms,
        tls_ms,
        protocol_version,
        cipher_suite,
        chain_trusted,
        verify_error: err_opt,
        chain,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_server_name_and_colon_hex() {
        assert!(make_server_name("example.com").is_ok());
        assert!(make_server_name("1.1.1.1").is_ok());
        assert!(make_server_name("").is_err());
        assert_eq!(format_colon_hex(&[0x0a, 0xff, 0x00]), "0A:FF:00");
    }
}

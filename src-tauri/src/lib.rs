pub mod net;
pub mod updater;

use serde::Serialize;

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

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    // Handle `--after-update <old_pid>` wait + stale `.old` binary & cache cleanup before UI boots.
    let args: Vec<String> = std::env::args().collect();
    updater::handle_startup_args(&args);
    std::thread::spawn(|| {
        let _ = updater::cleanup_stale_artifacts(None, env!("CARGO_PKG_VERSION"));
    });

    tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![
            get_runtime_info,
            net::ping::native_ping,
            net::ping::native_tcping,
            net::ping::native_traceroute,
            net::ping::native_traceroute_stream,
            net::ping::native_traceroute_cancel,
            net::scanner::native_port_scan,
            net::scanner::native_lan_scan,
            net::sysinfo::native_system_info,
            net::routes_ports::native_routes_and_ports,
            net::http_proxy::native_http_request,
            net::tls_cert::native_tls_inspect,
            net::http_timing::native_http_timing,
            net::proxy_check::native_proxy_test,
            net::wol_pmtud::native_wol,
            net::wol_pmtud::native_pmtud,
            net::socket_debug::native_socket_exchange,
            net::monitor::native_monitor_tick,
            net::monitor::native_send_webhook,
            net::discovery::native_discover_services,
            net::ip_matrix::native_ip_matrix_scan,
            net::ip_matrix::native_ip_matrix_cancel,
            net::syslog::native_syslog_start,
            net::syslog::native_syslog_stop,
            net::syslog::native_syslog_clear,
            net::syslog::native_syslog_poll,
            net::syslog::native_syslog_send_test,
            net::twamp::native_twamp_reflector_start,
            net::twamp::native_twamp_reflector_stop,
            net::twamp::native_twamp_reflector_status,
            net::twamp::native_twamp_probe_stream,
            net::twamp::native_twamp_probe_cancel,
            net::file_server::native_fileserver_default_dir,
            net::file_server::native_fileserver_start,
            net::file_server::native_fileserver_stop,
            net::file_server::native_fileserver_extend,
            net::file_server::native_fileserver_status,
            net::file_server::native_fileserver_clear_logs,
            updater::updater_check,
            updater::updater_download_and_verify,
            updater::updater_apply_and_restart,
            updater::updater_open_cache_dir,
            updater::updater_cleanup_cache,
        ])
        .run(tauri::generate_context!())
        .expect("error while running NetPulse v3.0 Tauri application");
}

//! Arke-inspired native Rust self-updater for NetPulse v3.0 (all 5 platforms).
//!
//! Key security & reliability properties:
//! - Strict official HTTPS host allowlist for metadata & SHA-256 digests (`api.github.com`).
//! - Pre-release aware channel selection (`auto` follows prereleases when running an alpha/beta/rc
//!   build, and follows stable releases on stable builds; users can also override explicitly).
//! - Full SemVer 2.0.0 §11 numeric prerelease ordering (`alpha.10 > alpha.9 > alpha.4`).
//! - Uses GitHub Releases API server-computed `digest: "sha256:..."` (with optional `SHA256SUMS.txt`
//!   cross-check) so HTTPS accelerator mirrors work even when `release-assets.githubusercontent.com`
//!   is DNS-blocked.
//! - True in-place atomic swap + health check + rollback across desktop platforms:
//!   * Windows: single-exe (or portable `.zip`) atomic rename swap + `--after-update <pid>`.
//!   * macOS: `.app` bundle extraction via `ditto`, quarantine removal, atomic `.app` swap + relaunch.
//!   * Linux: portable `.tar.gz` binary atomic rename swap (or `.deb` apt install hint when root-owned).
//!   * Android / iOS: accurate check + SHA-256 verification + OS-appropriate browser/sideload guidance.

use std::cmp::Ordering;
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering as AtomicOrdering};
use std::sync::OnceLock;
use std::time::{Duration, SystemTime};

use futures_util::StreamExt;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::net::http_proxy::build_configured_client;

pub const AFTER_UPDATE_ARG: &str = "--after-update";
pub const RELEASES_LATEST_API_URL: &str = "https://api.github.com/repos/cnxin/netpulse/releases/latest";
pub const RELEASES_LIST_API_URL: &str = "https://api.github.com/repos/cnxin/netpulse/releases?per_page=20";
pub const RELEASES_PAGE_URL: &str = "https://github.com/cnxin/netpulse/releases";
const MAX_ASSET_BYTES: u64 = 250 * 1024 * 1024;
const DOWNLOAD_CONNECT_TIMEOUT_SECS: u64 = 20;
const DOWNLOAD_CHUNK_IDLE_TIMEOUT_SECS: u64 = 20;
const DOWNLOAD_MAX_ATTEMPTS: usize = 3;

static UPDATER_DL_SEQ: AtomicU64 = AtomicU64::new(0);
static UPDATER_DL_CANCEL: AtomicBool = AtomicBool::new(false);
static CUSTOM_UPDATES_DIR: OnceLock<PathBuf> = OnceLock::new();

/// Allows platform hosts (especially Android & iOS where `std::env::temp_dir()` is not writable
/// inside the app sandbox) to inject the OS-provided writable cache directory at startup.
pub fn set_updates_dir_override(dir: PathBuf) {
    let _ = fs::create_dir_all(&dir);
    let _ = CUSTOM_UPDATES_DIR.set(dir);
}

/// Validates external URLs before handing them to OS launchers (`http://`, `https://`, `mailto:`).
pub fn is_safe_external_url(raw: &str) -> bool {
    let s = raw.trim();
    if s.is_empty() || s.len() > 4096 || s.chars().any(|c| c.is_control() || c.is_whitespace()) {
        return false;
    }
    let Ok(url) = reqwest::Url::parse(s) else {
        return false;
    };
    match url.scheme() {
        "https" | "http" => url.host_str().is_some(),
        "mailto" => !url.path().is_empty(),
        _ => false,
    }
}

pub fn updater_cancel_download() {
    UPDATER_DL_CANCEL.store(true, AtomicOrdering::SeqCst);
}

fn is_download_cancelled(gen: u64) -> bool {
    UPDATER_DL_CANCEL.load(AtomicOrdering::SeqCst)
        || UPDATER_DL_SEQ.load(AtomicOrdering::SeqCst) != gen
}

pub fn parse_content_range_total(header_val: &str) -> Option<u64> {
    let (_, total_str) = header_val.trim().rsplit_once('/')?;
    if total_str == "*" {
        return None;
    }
    total_str.trim().parse::<u64>().ok().filter(|&n| n > 0)
}

const ALLOWED_OFFICIAL_HOSTS: &[&str] = &[
    "api.github.com",
    "github.com",
    "objects.githubusercontent.com",
    "release-assets.githubusercontent.com",
    "github-releases.githubusercontent.com",
];

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateAsset {
    pub name: String,
    pub download_url: String,
    pub size_bytes: u64,
    pub sha256_digest: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateCheckInfo {
    pub current_version: String,
    pub latest_version: Option<String>,
    pub tag_name: Option<String>,
    pub is_prerelease: bool,
    pub channel_used: String, // "prerelease" | "stable"
    pub release_url: String,
    pub release_notes: String,
    pub has_update: bool,
    pub asset: Option<UpdateAsset>,
    pub missing_asset_note: Option<String>,
    pub checksums_url: Option<String>,
    pub route_label: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VerifiedDownload {
    pub version: String,
    pub file_name: String,
    pub file_path: String,
    pub sha256_hex: String,
    pub size_bytes: u64,
    pub route_label: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ApplyResult {
    pub status: String, // restarting | opened_folder | error
    pub message: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DownloadProgressEvent {
    pub stage: String, // "checksum" | "downloading" | "verifying"
    pub downloaded_bytes: u64,
    pub total_bytes: u64,
    pub percent: f64,
    pub speed_bytes_per_sec: u64,
}

#[derive(Debug, Clone)]
pub struct ParsedRelease {
    pub version: String,
    pub tag_name: String,
    pub is_prerelease: bool,
    pub is_draft: bool,
    pub html_url: String,
    pub release_notes: String,
    pub assets: Vec<UpdateAsset>,
    pub checksums_url: Option<String>,
}

pub fn is_allowed_official_url(raw: &str) -> bool {
    let Ok(url) = reqwest::Url::parse(raw.trim()) else {
        return false;
    };
    if url.scheme() != "https" {
        return false;
    }
    url.host_str()
        .map(|h| ALLOWED_OFFICIAL_HOSTS.contains(&h.to_ascii_lowercase().as_str()))
        .unwrap_or(false)
}

pub fn is_valid_mirror_prefix(raw: &str) -> bool {
    let s = raw.trim();
    if s.is_empty() {
        return true;
    }
    if s.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return false;
    }
    let probe = s.replace("{url}", "https://github.com/test");
    let Ok(url) = reqwest::Url::parse(&probe) else {
        return false;
    };
    url.scheme() == "https"
        && url.host_str().is_some()
        && url.username().is_empty()
        && url.password().is_none()
}

pub fn build_mirrored_url(official_url: &str, mirror_prefix: &str) -> Result<String, String> {
    if !is_allowed_official_url(official_url) {
        return Err(format!("拦截到非官方更新链接：{official_url}"));
    }
    let prefix = mirror_prefix.trim();
    if prefix.is_empty() {
        return Ok(official_url.to_string());
    }
    if !is_valid_mirror_prefix(prefix) {
        return Err("自定义加速镜像前缀无效（必须为 https:// 且不含凭据）".to_string());
    }
    if prefix.contains("{url}") {
        Ok(prefix.replace("{url}", official_url))
    } else if prefix.ends_with('/') {
        Ok(format!("{prefix}{official_url}"))
    } else {
        Ok(format!("{prefix}/{official_url}"))
    }
}

pub fn parse_api_digest_sha256(raw: Option<&str>) -> Option<String> {
    let s = raw?.trim();
    let hex_part = s.strip_prefix("sha256:")?;
    if hex_part.len() == 64 && hex_part.chars().all(|c| c.is_ascii_hexdigit()) {
        Some(hex_part.to_ascii_lowercase())
    } else {
        None
    }
}

fn parse_semver(raw: &str) -> ([u64; 3], String) {
    let mut s = raw.trim().trim_start_matches(['v', 'V']);
    if let Some((before_plus, _)) = s.split_once('+') {
        s = before_plus;
    }
    let (core_str, pre) = match s.split_once('-') {
        Some((c, p)) => (c, p.to_string()),
        None => (s, String::new()),
    };
    let mut nums = [0u64; 3];
    for (i, part) in core_str.split('.').take(3).enumerate() {
        nums[i] = part.parse::<u64>().unwrap_or(0);
    }
    (nums, pre)
}

/// SemVer 2.0.0 §11 compliant prerelease identifier comparator (`alpha.10 > alpha.9 > alpha.4`).
fn compare_prerelease(a: &str, b: &str) -> Ordering {
    let parts_a: Vec<&str> = a.split('.').collect();
    let parts_b: Vec<&str> = b.split('.').collect();
    for (pa, pb) in parts_a.iter().zip(parts_b.iter()) {
        let ord = match (pa.parse::<u64>(), pb.parse::<u64>()) {
            (Ok(na), Ok(nb)) => na.cmp(&nb),
            (Ok(_), Err(_)) => Ordering::Less,
            (Err(_), Ok(_)) => Ordering::Greater,
            (Err(_), Err(_)) => pa.cmp(pb),
        };
        if ord != Ordering::Equal {
            return ord;
        }
    }
    parts_a.len().cmp(&parts_b.len())
}

pub fn compare_semver(a: &str, b: &str) -> Ordering {
    let (ca, pa) = parse_semver(a);
    let (cb, pb) = parse_semver(b);
    ca.cmp(&cb).then_with(|| match (pa.is_empty(), pb.is_empty()) {
        (true, true) => Ordering::Equal,
        (true, false) => Ordering::Greater,
        (false, true) => Ordering::Less,
        (false, false) => compare_prerelease(&pa, &pb),
    })
}

pub fn should_include_prereleases(current_version: &str, channel: Option<&str>) -> bool {
    match channel.unwrap_or("auto").trim().to_ascii_lowercase().as_str() {
        "prerelease" | "alpha" | "beta" => true,
        "stable" => false,
        _ => current_version.contains('-'),
    }
}

pub fn resolve_updates_dir() -> Result<PathBuf, String> {
    if let Some(custom) = CUSTOM_UPDATES_DIR.get() {
        fs::create_dir_all(custom).map_err(|e| format!("创建更新缓存目录失败：{e}"))?;
        return Ok(custom.clone());
    }
    #[cfg(target_os = "windows")]
    if let Ok(local) = std::env::var("LOCALAPPDATA") {
        if !local.trim().is_empty() {
            let p = PathBuf::from(local.trim()).join("NetPulse").join("updates");
            let _ = fs::create_dir_all(&p);
            return Ok(p);
        }
    }
    #[cfg(target_os = "macos")]
    if let Ok(home) = std::env::var("HOME") {
        if !home.trim().is_empty() {
            let p = PathBuf::from(home.trim())
                .join("Library")
                .join("Caches")
                .join("com.cnxin.netpulse")
                .join("updates");
            let _ = fs::create_dir_all(&p);
            return Ok(p);
        }
    }
    #[cfg(target_os = "linux")]
    if let Ok(home) = std::env::var("HOME") {
        if !home.trim().is_empty() {
            let p = PathBuf::from(home.trim())
                .join(".cache")
                .join("netpulse")
                .join("updates");
            let _ = fs::create_dir_all(&p);
            return Ok(p);
        }
    }
    let p = std::env::temp_dir().join("netpulse_updates");
    fs::create_dir_all(&p).map_err(|e| format!("创建更新缓存目录失败：{e}"))?;
    Ok(p)
}

pub fn compute_file_sha256(path: &Path) -> Result<String, String> {
    let mut f = File::open(path).map_err(|e| format!("打开文件校验失败：{e}"))?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = f.read(&mut buf).map_err(|e| format!("读取文件校验失败：{e}"))?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex::encode(hasher.finalize()))
}

pub fn extract_asset_version(file_name: &str) -> Option<String> {
    let lower = file_name.trim().to_ascii_lowercase();
    let rest = lower
        .strip_prefix("netpulse-cli-v")
        .or_else(|| lower.strip_prefix("netpulse-v"))?;
    for suffix in [
        "-windows-x64-setup.exe",
        "-windows-x64.exe",
        "-windows-x64.zip",
        "-macos-arm64.zip",
        "-macos-arm64.tar.gz",
        "-linux-x86_64-musl.tar.gz",
        "-linux-aarch64-musl.tar.gz",
        "-linux-x86_64.tar.gz",
        "-linux-amd64.deb",
        "-android.apk",
        "-ios-unsigned.ipa",
    ] {
        if let Some(ver) = rest.strip_suffix(suffix) {
            if !ver.is_empty() {
                return Some(ver.to_string());
            }
        }
    }
    None
}

/// Handles `--after-update <old_pid>` at startup and removes lingering `.old*` binaries/bundles.
pub fn handle_startup_args(args: &[String]) {
    let after_update = args.iter().position(|a| a == AFTER_UPDATE_ARG).is_some();
    if after_update {
        // Give the exiting previous process a clean window to close file handles before deleting `.old`.
        std::thread::sleep(Duration::from_millis(650));
    }
    if let Ok(exe) = std::env::current_exe() {
        delete_old_siblings(&exe);
        if after_update {
            // Second pass in background after 2.5s in case antivirus briefly scanned the old binary.
            let exe_bg = exe.clone();
            std::thread::spawn(move || {
                std::thread::sleep(Duration::from_millis(2500));
                delete_old_siblings(&exe_bg);
            });
        }
    }
}

/// Removes `<exe>.old*` / `<exe>.new` (plus versioned `NetPulse-v*.exe.old*` left after
/// canonical rename to `NetPulse.exe`, and macOS `NetPulse.app.old`) left by prior in-place swaps.
pub fn delete_old_siblings(exe: &Path) {
    if let (Some(dir), Some(base_name)) = (exe.parent(), exe.file_name().and_then(|s| s.to_str())) {
        let base_lower = base_name.to_ascii_lowercase();
        if let Ok(entries) = fs::read_dir(dir) {
            for entry in entries.flatten() {
                let name = entry.file_name();
                let Some(name_str) = name.to_str() else {
                    continue;
                };
                let name_lower = name_str.to_ascii_lowercase();
                let is_direct_sibling = name_str.strip_prefix(base_name).is_some_and(|rest| {
                    rest == ".old"
                        || rest
                            .strip_prefix(".old")
                            .is_some_and(|n| !n.is_empty() && n.chars().all(|c| c.is_ascii_digit()))
                        || rest == ".new"
                });
                let is_migrated_versioned_old = base_lower == "netpulse.exe"
                    && name_lower.starts_with("netpulse-v")
                    && (name_lower.ends_with(".exe.old")
                        || name_lower
                            .rsplit_once(".exe.old")
                            .is_some_and(|(_, tail)| {
                                !tail.is_empty() && tail.chars().all(|c| c.is_ascii_digit())
                            }));
                if is_direct_sibling || is_migrated_versioned_old {
                    let _ = fs::remove_file(entry.path());
                }
            }
        }
    }

    // macOS: also clean up lingering `<AppName>.app.old` sibling bundle.
    if let Some(bundle) = find_macos_app_bundle(exe) {
        let mut old_bundle = bundle.as_os_str().to_os_string();
        old_bundle.push(".old");
        let old_path = PathBuf::from(old_bundle);
        if old_path.is_dir() {
            let _ = fs::remove_dir_all(&old_path);
        }
    }
}

/// If `exe` is inside `.../NetPulse.app/Contents/MacOS/<bin>`, returns the `.app` directory path.
pub fn find_macos_app_bundle(exe: &Path) -> Option<PathBuf> {
    let macos_dir = exe.parent()?;
    if macos_dir.file_name()?.to_str()? != "MacOS" {
        return None;
    }
    let contents_dir = macos_dir.parent()?;
    if contents_dir.file_name()?.to_str()? != "Contents" {
        return None;
    }
    let bundle_dir = contents_dir.parent()?;
    if bundle_dir.extension()?.to_str()?.eq_ignore_ascii_case("app") {
        Some(bundle_dir.to_path_buf())
    } else {
        None
    }
}

/// Cleans stale staging dirs (>10m), `.part` chunks (>10m), already-installed installers
/// (`<= current_version`), and expired packages (>7d).
pub fn cleanup_stale_artifacts(dir_override: Option<&Path>, current_version: &str) -> usize {
    let dir = match dir_override {
        Some(p) => p.to_path_buf(),
        None => match resolve_updates_dir() {
            Ok(p) => p,
            Err(_) => return 0,
        },
    };
    let Ok(entries) = fs::read_dir(&dir) else {
        return 0;
    };
    let now = SystemTime::now();
    let mut removed = 0usize;
    for entry in entries.flatten() {
        let path = entry.path();
        let name = entry.file_name().to_string_lossy().to_string();
        let age = entry
            .metadata()
            .ok()
            .and_then(|m| m.modified().ok())
            .and_then(|t| now.duration_since(t).ok())
            .unwrap_or_default();

        if path.is_dir() && name.starts_with("stage_") {
            if age > Duration::from_secs(600) && fs::remove_dir_all(&path).is_ok() {
                removed += 1;
            }
            continue;
        }
        if path.is_file() {
            if name.contains(".part") {
                if age > Duration::from_secs(600) && fs::remove_file(&path).is_ok() {
                    removed += 1;
                }
                continue;
            }
            if let Some(ver) = extract_asset_version(&name) {
                let installed_or_older = compare_semver(&ver, current_version) != Ordering::Greater;
                let expired = age > Duration::from_secs(7 * 24 * 3600);
                if (installed_or_older || expired) && fs::remove_file(&path).is_ok() {
                    removed += 1;
                }
            }
        }
    }
    removed
}

fn is_linux_system_install() -> bool {
    #[cfg(target_os = "linux")]
    {
        if let Ok(exe) = std::env::current_exe() {
            let s = exe.to_string_lossy();
            return s.starts_with("/usr/bin/") || s.starts_with("/usr/local/bin/");
        }
    }
    false
}

pub fn select_platform_asset_for_os(
    assets: &[UpdateAsset],
    os: &str,
    linux_system_pkg: bool,
) -> Option<UpdateAsset> {
    let suffixes: &[&str] = match os {
        "windows" => &["-windows-x64.exe", "-windows-x64.zip", "-windows-x64-setup.exe"],
        "macos" => &["-macos-arm64.zip", "-macos.zip"],
        "android" => &["-android.apk", ".apk"],
        "ios" => &["-ios-unsigned.ipa", ".ipa"],
        "linux" => {
            if linux_system_pkg {
                &["-linux-amd64.deb", "-linux-x86_64.tar.gz"]
            } else {
                &["-linux-x86_64.tar.gz", "-linux-amd64.deb"]
            }
        }
        _ => &["-linux-x86_64.tar.gz"],
    };
    for suffix in suffixes {
        if let Some(found) = assets.iter().find(|a| {
            let lower = a.name.to_ascii_lowercase();
            !lower.starts_with("netpulse-cli-") && lower.ends_with(suffix)
        }) {
            return Some(found.clone());
        }
    }
    None
}

pub fn select_cli_asset_for(assets: &[UpdateAsset], os: &str, arch: &str) -> Option<UpdateAsset> {
    let suffixes: &[&str] = match (os, arch) {
        ("linux", "aarch64") => &["-linux-aarch64-musl.tar.gz"],
        ("linux", _) => &["-linux-x86_64-musl.tar.gz"],
        ("macos", _) => &["-macos-arm64.tar.gz"],
        ("windows", _) => &["-windows-x64.zip"],
        _ => &[],
    };
    for suffix in suffixes {
        if let Some(found) = assets.iter().find(|a| {
            let lower = a.name.to_ascii_lowercase();
            lower.starts_with("netpulse-cli-") && lower.ends_with(suffix)
        }) {
            return Some(found.clone());
        }
    }
    None
}

fn select_platform_asset(assets: &[UpdateAsset]) -> Option<UpdateAsset> {
    select_platform_asset_for_os(assets, std::env::consts::OS, is_linux_system_install())
}

pub fn parse_release_value(json: &serde_json::Value) -> Option<ParsedRelease> {
    let tag = json["tag_name"].as_str()?.trim().to_string();
    if tag.is_empty() {
        return None;
    }
    let version = tag.trim_start_matches(['v', 'V']).to_string();
    let is_prerelease = json["prerelease"].as_bool().unwrap_or(version.contains('-'));
    let is_draft = json["draft"].as_bool().unwrap_or(false);
    let html_url = json["html_url"]
        .as_str()
        .filter(|u| is_allowed_official_url(u))
        .unwrap_or(RELEASES_PAGE_URL)
        .to_string();
    let release_notes = json["body"].as_str().unwrap_or("").trim().to_string();

    let mut assets = Vec::new();
    let mut checksums_url = None;
    if let Some(arr) = json["assets"].as_array() {
        for item in arr {
            let name = item["name"].as_str().unwrap_or("").trim().to_string();
            let dl_url = item["browser_download_url"]
                .as_str()
                .unwrap_or("")
                .trim()
                .to_string();
            let size = item["size"].as_u64().unwrap_or(0);
            if name.is_empty() || !is_allowed_official_url(&dl_url) {
                continue;
            }
            if name.eq_ignore_ascii_case("SHA256SUMS.txt") {
                checksums_url = Some(dl_url);
            } else {
                assets.push(UpdateAsset {
                    name,
                    download_url: dl_url,
                    size_bytes: size,
                    sha256_digest: parse_api_digest_sha256(item["digest"].as_str()),
                });
            }
        }
    }

    Some(ParsedRelease {
        version,
        tag_name: tag,
        is_prerelease,
        is_draft,
        html_url,
        release_notes,
        assets,
        checksums_url,
    })
}

/// Selects the best target release for `(os, include_prereleases)` from a GitHub Releases list.
/// Returns `(chosen_release, matched_asset, optional_missing_asset_note)`.
pub fn pick_best_release(
    releases: &[ParsedRelease],
    os: &str,
    linux_system_pkg: bool,
    include_prereleases: bool,
) -> Option<(ParsedRelease, Option<UpdateAsset>, Option<String>)> {
    let mut eligible: Vec<&ParsedRelease> = releases
        .iter()
        .filter(|r| !r.is_draft && (include_prereleases || !r.is_prerelease))
        .collect();
    if eligible.is_empty() {
        return None;
    }
    // Sort strictly by SemVer descending (so `3.0.0-alpha.10` > `3.0.0-alpha.6` > `2.11.3`).
    eligible.sort_by(|a, b| compare_semver(&b.version, &a.version));

    let newest_overall = eligible[0];
    if let Some(asset) = select_platform_asset_for_os(&newest_overall.assets, os, linux_system_pkg) {
        return Some((newest_overall.clone(), Some(asset), None));
    }

    // If the very newest release does not yet include an asset for this OS (e.g. iOS IPA delayed
    // while macOS runner was busy), look for the highest release that DOES ship an asset for this OS.
    for cand in &eligible[1..] {
        if let Some(asset) = select_platform_asset_for_os(&cand.assets, os, linux_system_pkg) {
            let note = format!(
                "最新发布的 v{} 暂未包含 {} 安装包，已自动匹配最近可用版本 v{}。",
                newest_overall.version, os, cand.version
            );
            return Some(((*cand).clone(), Some(asset), Some(note)));
        }
    }

    let note = format!(
        "发现版本 v{}，但该 Release 暂未附带 {} 平台安装包，请前往 Release 页面查看。",
        newest_overall.version, os
    );
    Some((newest_overall.clone(), None, Some(note)))
}

/// Normalizes versioned portable Windows filenames (such as `NetPulse-v3.0.0-alpha.7-windows-x64.exe`)
/// to a permanent canonical `NetPulse.exe` in the same folder during self-update so future updates
/// never leave stale version tags in the executable filename.
pub fn resolve_canonical_windows_target(current_exe: &Path) -> PathBuf {
    let Some(name) = current_exe.file_name().and_then(|s| s.to_str()) else {
        return current_exe.to_path_buf();
    };
    let lower = name.to_ascii_lowercase();
    if lower.starts_with("netpulse-v") && lower.ends_with(".exe") {
        if let Some(parent) = current_exe.parent() {
            return parent.join("NetPulse.exe");
        }
    }
    current_exe.to_path_buf()
}

/// In-place atomic single-binary swap (Arke technique), optionally normalizing the target filename
/// (e.g. migrating `NetPulse-v3.0.0-alpha.7-windows-x64.exe` -> `NetPulse.exe` in the same folder).
pub fn swap_binary_to_target(
    new_binary: &Path,
    current_exe: &Path,
    target_exe: &Path,
) -> Result<PathBuf, String> {
    let mut new_path = target_exe.as_os_str().to_os_string();
    new_path.push(".new");
    let staged = PathBuf::from(new_path);

    let mut old_path = current_exe.as_os_str().to_os_string();
    old_path.push(".old");
    let old = PathBuf::from(old_path);

    let _ = fs::remove_file(&staged);
    fs::copy(new_binary, &staged).map_err(|e| format!("复制新程序到安装目录失败：{e}"))?;

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&staged, fs::Permissions::from_mode(0o755));
    }

    if old.exists() && fs::remove_file(&old).is_err() {
        for n in 1..100 {
            let mut aside = old.as_os_str().to_os_string();
            aside.push(n.to_string());
            let aside_path = PathBuf::from(aside);
            if !aside_path.exists() && fs::rename(&old, &aside_path).is_ok() {
                break;
            }
        }
    }

    // If normalizing into a different canonical filename that already exists, move it aside first.
    let mut displaced_target: Option<PathBuf> = None;
    if target_exe != current_exe && target_exe.exists() {
        let mut prev_os = target_exe.as_os_str().to_os_string();
        prev_os.push(".old");
        let prev_path = PathBuf::from(prev_os);
        let _ = fs::remove_file(&prev_path);
        fs::rename(target_exe, &prev_path).map_err(|e| {
            let _ = fs::remove_file(&staged);
            format!("移开同名旧程序失败：{e}")
        })?;
        displaced_target = Some(prev_path);
    }

    fs::rename(current_exe, &old).map_err(|e| {
        if let Some(ref prev) = displaced_target {
            let _ = fs::rename(prev, target_exe);
        }
        let _ = fs::remove_file(&staged);
        format!("重命名当前程序失败（可能无目录写权限）：{e}")
    })?;

    if let Err(e) = fs::rename(&staged, target_exe) {
        let _ = fs::rename(&old, current_exe);
        if let Some(ref prev) = displaced_target {
            let _ = fs::rename(prev, target_exe);
        }
        let _ = fs::remove_file(&staged);
        return Err(format!("替换新程序失败，已自动恢复原版本：{e}"));
    }

    Ok(old)
}

/// In-place atomic single-binary swap keeping the same executable path.
pub fn swap_binary_in_place(new_binary: &Path, current_exe: &Path) -> Result<PathBuf, String> {
    swap_binary_to_target(new_binary, current_exe, current_exe)
}

pub fn rollback_binary_swap_target(current_exe: &Path, target_exe: &Path, old_backup: &Path) {
    if !old_backup.exists() {
        return;
    }
    let _ = fs::remove_file(target_exe);
    let _ = fs::rename(old_backup, current_exe);
}

pub fn rollback_binary_swap(current_exe: &Path, old_backup: &Path) {
    rollback_binary_swap_target(current_exe, current_exe, old_backup);
}

/// Extracts `netpulse.exe` from a portable Windows `.zip` into `dest_path` (with Zip-Slip check).
pub fn extract_exe_from_zip(zip_path: &Path, dest_path: &Path) -> Result<(), String> {
    let f = File::open(zip_path).map_err(|e| format!("打开更新压缩包失败：{e}"))?;
    let mut archive =
        zip::ZipArchive::new(f).map_err(|e| format!("解析 ZIP 更新包失败：{e}"))?;
    for i in 0..archive.len() {
        let mut entry = archive
            .by_index(i)
            .map_err(|e| format!("读取 ZIP 条目失败：{e}"))?;
        if entry.is_dir() {
            continue;
        }
        let Some(safe_name) = entry.enclosed_name().map(|p| p.to_path_buf()) else {
            continue;
        };
        if safe_name
            .file_name()
            .and_then(|s| s.to_str())
            .is_some_and(|n| n.eq_ignore_ascii_case("netpulse.exe"))
        {
            if entry.size() > MAX_ASSET_BYTES {
                return Err("压缩包内可执行文件超过安全体积上限".to_string());
            }
            let mut out =
                File::create(dest_path).map_err(|e| format!("写入解压可执行文件失败：{e}"))?;
            std::io::copy(&mut entry, &mut out)
                .map_err(|e| format!("解压 netpulse.exe 失败：{e}"))?;
            out.flush()
                .map_err(|e| format!("刷新解压文件缓存失败：{e}"))?;
            return Ok(());
        }
    }
    Err("更新压缩包内未找到 netpulse.exe".to_string())
}

pub async fn updater_check_cli(
    proxy_mode: Option<String>,
    proxy_url: Option<String>,
    channel: Option<String>,
) -> Result<UpdateCheckInfo, String> {
    let current = env!("CARGO_PKG_VERSION").to_string();
    let include_pre = should_include_prereleases(&current, channel.as_deref());
    let channel_used = if include_pre {
        "prerelease".to_string()
    } else {
        "stable".to_string()
    };

    let (client, route_label) = build_configured_client(
        proxy_mode.as_deref().unwrap_or("system"),
        proxy_url.as_deref(),
        Duration::from_secs(20),
        false,
        true,
    )
    .await?;

    let api_url = if include_pre {
        RELEASES_LIST_API_URL
    } else {
        RELEASES_LATEST_API_URL
    };

    let res = client
        .get(api_url)
        .header("Accept", "application/vnd.github+json")
        .header("X-GitHub-Api-Version", "2022-11-28")
        .send()
        .await
        .map_err(|e| format!("无法连接 GitHub 检查 CLI 更新：{e}"))?;

    if !res.status().is_success() {
        return Err(format!("GitHub API 返回状态码 HTTP {}", res.status().as_u16()));
    }
    let json: serde_json::Value = res
        .json()
        .await
        .map_err(|e| format!("解析 Release JSON 失败：{e}"))?;

    let releases: Vec<ParsedRelease> = if include_pre {
        json.as_array()
            .map(|arr| arr.iter().filter_map(parse_release_value).collect())
            .unwrap_or_default()
    } else {
        parse_release_value(&json).into_iter().collect()
    };

    let mut eligible: Vec<&ParsedRelease> = releases
        .iter()
        .filter(|r| !r.is_draft && (include_pre || !r.is_prerelease))
        .collect();
    if eligible.is_empty() {
        return Err("GitHub Releases 列表为空，未找到可用版本".to_string());
    }
    eligible.sort_by(|a, b| compare_semver(&b.version, &a.version));

    let os = std::env::consts::OS;
    let arch = std::env::consts::ARCH;
    let newest = eligible[0];
    let (chosen, matched_asset, missing_asset_note) =
        if let Some(asset) = select_cli_asset_for(&newest.assets, os, arch) {
            (newest.clone(), Some(asset), None)
        } else if let Some((cand, asset)) = eligible[1..]
            .iter()
            .find_map(|c| select_cli_asset_for(&c.assets, os, arch).map(|a| (*c, a)))
        {
            let note = format!(
                "最新发布的 v{} 暂未包含 {}/{} CLI 包，已匹配最近可用版本 v{}。",
                newest.version, os, arch, cand.version
            );
            (cand.clone(), Some(asset), Some(note))
        } else {
            let note = format!(
                "发现版本 v{}，但暂未附带 {}/{} CLI 安装包。",
                newest.version, os, arch
            );
            (newest.clone(), None, Some(note))
        };

    let has_update = compare_semver(&current, &chosen.version) == Ordering::Less;
    Ok(UpdateCheckInfo {
        current_version: current,
        latest_version: Some(chosen.version),
        tag_name: Some(chosen.tag_name),
        is_prerelease: chosen.is_prerelease,
        channel_used,
        release_url: chosen.html_url,
        release_notes: chosen.release_notes,
        has_update,
        asset: matched_asset,
        missing_asset_note,
        checksums_url: chosen.checksums_url,
        route_label,
    })
}

pub fn updater_apply_cli_self_update(
    file_path: &str,
    expected_sha256: &str,
) -> Result<ApplyResult, String> {
    let pkg_path = PathBuf::from(file_path.trim());
    if !pkg_path.is_file() {
        return Err("已校验的 CLI 更新包不存在".to_string());
    }
    let actual_sha = compute_file_sha256(&pkg_path)?;
    if actual_sha != expected_sha256.trim().to_ascii_lowercase() {
        let _ = fs::remove_file(&pkg_path);
        return Err("安装前二次 SHA-256 校验失败，已自动删除并中止！".to_string());
    }

    let current_exe = std::env::current_exe().map_err(|e| format!("定位当前程序路径失败：{e}"))?;
    let name_lower = pkg_path
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();

    let dir = resolve_updates_dir()?;
    let stage = dir.join(format!("cli_stage_{}", std::process::id()));
    let _ = fs::remove_dir_all(&stage);
    fs::create_dir_all(&stage).map_err(|e| format!("创建临时解压目录失败：{e}"))?;

    let extracted_bin = if name_lower.ends_with(".zip") {
        let dst = stage.join("netpulse.exe");
        extract_exe_from_zip(&pkg_path, &dst)?;
        dst
    } else if name_lower.ends_with(".tar.gz") {
        let status = std::process::Command::new("tar")
            .args(["-xzf"])
            .arg(&pkg_path)
            .arg("-C")
            .arg(&stage)
            .status()
            .map_err(|e| format!("调用 tar 解压失败：{e}"))?;
        if !status.success() {
            let _ = fs::remove_dir_all(&stage);
            return Err("解压 CLI .tar.gz 更新包失败".to_string());
        }
        let bin = stage.join("netpulse");
        if !bin.is_file() {
            let _ = fs::remove_dir_all(&stage);
            return Err("CLI 压缩包内未找到 netpulse 可执行文件".to_string());
        }
        bin
    } else {
        let _ = fs::remove_dir_all(&stage);
        return Err(format!("不支持的 CLI 更新包格式：{name_lower}"));
    };

    let swap_res = swap_binary_in_place(&extracted_bin, &current_exe);
    let _ = fs::remove_dir_all(&stage);
    let _old_backup = swap_res?;
    let _ = fs::remove_file(&pkg_path);

    Ok(ApplyResult {
        status: "updated".to_string(),
        message: format!("已完成 SHA-256 复验并原地替换 {}，下次运行即为新版本。", current_exe.display()),
    })
}

pub async fn updater_check(
    proxy_mode: Option<String>,
    proxy_url: Option<String>,
    channel: Option<String>,
) -> Result<UpdateCheckInfo, String> {
    let current = env!("CARGO_PKG_VERSION").to_string();
    let include_pre = should_include_prereleases(&current, channel.as_deref());
    let channel_used = if include_pre {
        "prerelease".to_string()
    } else {
        "stable".to_string()
    };

    let (client, route_label) = build_configured_client(
        proxy_mode.as_deref().unwrap_or("system"),
        proxy_url.as_deref(),
        Duration::from_secs(20),
        false,
        true,
    )
    .await?;

    let api_url = if include_pre {
        RELEASES_LIST_API_URL
    } else {
        RELEASES_LATEST_API_URL
    };

    let res = client
        .get(api_url)
        .header("Accept", "application/vnd.github+json")
        .header("X-GitHub-Api-Version", "2022-11-28")
        .send()
        .await
        .map_err(|e| format!("无法连接 GitHub 检查更新：{e}"))?;

    if !res.status().is_success() {
        return Err(format!("GitHub API 返回状态码 HTTP {}", res.status().as_u16()));
    }
    let json: serde_json::Value = res
        .json()
        .await
        .map_err(|e| format!("解析 Release JSON 失败：{e}"))?;

    let (chosen, matched_asset, missing_asset_note) = if include_pre {
        let parsed_list: Vec<ParsedRelease> = json
            .as_array()
            .map(|arr| arr.iter().filter_map(parse_release_value).collect())
            .unwrap_or_default();
        pick_best_release(
            &parsed_list,
            std::env::consts::OS,
            is_linux_system_install(),
            true,
        )
        .ok_or_else(|| "GitHub Releases 列表为空，未找到可用版本".to_string())?
    } else {
        let rel = parse_release_value(&json)
            .ok_or_else(|| "未找到 Release 版本标签".to_string())?;
        let asset = select_platform_asset(&rel.assets);
        let note = if asset.is_none() {
            Some(format!(
                "发现正式版 v{}，但未匹配到 {} 平台安装包。",
                rel.version,
                std::env::consts::OS
            ))
        } else {
            None
        };
        (rel, asset, note)
    };

    let has_update = compare_semver(&current, &chosen.version) == Ordering::Less;

    Ok(UpdateCheckInfo {
        current_version: current,
        latest_version: Some(chosen.version),
        tag_name: Some(chosen.tag_name),
        is_prerelease: chosen.is_prerelease,
        channel_used,
        release_url: chosen.html_url,
        release_notes: chosen.release_notes,
        has_update,
        asset: matched_asset,
        missing_asset_note,
        checksums_url: chosen.checksums_url,
        route_label,
    })
}

pub async fn updater_download_and_verify(
    version: String,
    asset: UpdateAsset,
    checksums_url: Option<String>,
    proxy_mode: Option<String>,
    proxy_url: Option<String>,
    mirror_prefix: Option<String>,
) -> Result<VerifiedDownload, String> {
    updater_download_and_verify_with_progress(
        version,
        asset,
        checksums_url,
        proxy_mode,
        proxy_url,
        mirror_prefix,
        |_| {},
    )
    .await
}

pub async fn updater_download_and_verify_with_progress<F>(
    version: String,
    asset: UpdateAsset,
    checksums_url: Option<String>,
    proxy_mode: Option<String>,
    proxy_url: Option<String>,
    mirror_prefix: Option<String>,
    mut on_progress: F,
) -> Result<VerifiedDownload, String>
where
    F: FnMut(DownloadProgressEvent),
{
    if asset.size_bytes > MAX_ASSET_BYTES {
        return Err("安装包体积超过 250 MB 安全上限".to_string());
    }
    let gen = UPDATER_DL_SEQ.fetch_add(1, AtomicOrdering::SeqCst) + 1;
    UPDATER_DL_CANCEL.store(false, AtomicOrdering::SeqCst);

    let mirror = mirror_prefix.unwrap_or_default();
    let using_mirror = !mirror.trim().is_empty();
    let dl_url = build_mirrored_url(&asset.download_url, &mirror)?;

    let (meta_client, base_route) = build_configured_client(
        proxy_mode.as_deref().unwrap_or("system"),
        proxy_url.as_deref(),
        Duration::from_secs(20),
        false,
        true,
    )
    .await?;
    let route_label = if using_mirror {
        format!("加速镜像 · {base_route}")
    } else {
        base_route.clone()
    };

    on_progress(DownloadProgressEvent {
        stage: "checksum".to_string(),
        downloaded_bytes: 0,
        total_bytes: asset.size_bytes,
        percent: 0.0,
        speed_bytes_per_sec: 0,
    });

    let mut expected_sha = asset.sha256_digest.clone();
    if let Some(ref sum_url) = checksums_url {
        if (!using_mirror || expected_sha.is_none()) && is_allowed_official_url(sum_url) {
            let sum_budget = Duration::from_secs(if expected_sha.is_some() { 5 } else { 15 });
            let fetch_sum = async {
                let res = meta_client
                    .get(sum_url)
                    .header("Connection", "close")
                    .send()
                    .await
                    .ok()?;
                if !res.status().is_success() {
                    return None;
                }
                res.text().await.ok()
            };
            if let Ok(Some(text)) = tokio::time::timeout(sum_budget, fetch_sum).await {
                let target_lower = asset.name.to_ascii_lowercase();
                for line in text.lines() {
                    let parts: Vec<&str> = line.split_whitespace().collect();
                    if parts.len() >= 2
                        && parts[0].len() == 64
                        && parts[1]
                            .trim_start_matches('*')
                            .eq_ignore_ascii_case(&target_lower)
                    {
                        let sum_sha = parts[0].to_ascii_lowercase();
                        if let Some(ref api_sha) = expected_sha {
                            if api_sha != &sum_sha {
                                return Err(
                                    "官方 API 摘要与 SHA256SUMS.txt 不一致，已拦截下载！"
                                        .to_string(),
                                );
                            }
                        }
                        expected_sha = Some(sum_sha);
                        break;
                    }
                }
            }
        }
    }
    if is_download_cancelled(gen) {
        return Err("已取消更新下载".to_string());
    }

    let expected_sha = expected_sha
        .ok_or_else(|| "未能获取官方 SHA-256 校验值，为保障安全已拒绝下载".to_string())?;

    let dir = resolve_updates_dir()?;
    let target_file = dir.join(&asset.name);
    let part_file = dir.join(format!("{}.part", asset.name));

    // Fast path: reuse an already downloaded & cryptographically verified installer in cache.
    if target_file.is_file() {
        if let Ok(existing_sha) = compute_file_sha256(&target_file) {
            if existing_sha == expected_sha {
                let existing_size = fs::metadata(&target_file)
                    .map(|m| m.len())
                    .unwrap_or(asset.size_bytes);
                on_progress(DownloadProgressEvent {
                    stage: "verifying".to_string(),
                    downloaded_bytes: existing_size,
                    total_bytes: existing_size.max(asset.size_bytes),
                    percent: 100.0,
                    speed_bytes_per_sec: 0,
                });
                return Ok(VerifiedDownload {
                    version,
                    file_name: asset.name,
                    file_path: target_file.display().to_string(),
                    sha256_hex: existing_sha,
                    size_bytes: existing_size,
                    route_label: format!("{route_label}（复用本地已校验缓存）"),
                });
            }
        }
    }

    let mut received: u64 = 0;
    let mut final_total: u64 = asset.size_bytes;
    let mut last_err = String::new();
    let mut completed = false;

    for attempt in 1..=DOWNLOAD_MAX_ATTEMPTS {
        if is_download_cancelled(gen) {
            return Err("已取消更新下载（已保留断点进度，下次点击可续传）".to_string());
        }

        let mut existing_len = fs::metadata(&part_file).map(|m| m.len()).unwrap_or(0);
        if asset.size_bytes > 0 && existing_len > asset.size_bytes {
            let _ = fs::remove_file(&part_file);
            existing_len = 0;
        }
        // Previous attempt already wrote the full size; jump straight to SHA-256 verification.
        if asset.size_bytes > 0 && existing_len == asset.size_bytes {
            received = existing_len;
            final_total = asset.size_bytes;
            completed = true;
            break;
        }

        let init_pct = if asset.size_bytes > 0 {
            ((existing_len as f64 / asset.size_bytes as f64) * 100.0).min(99.9)
        } else {
            0.0
        };
        on_progress(DownloadProgressEvent {
            stage: "connecting".to_string(),
            downloaded_bytes: existing_len,
            total_bytes: asset.size_bytes,
            percent: (init_pct * 10.0).round() / 10.0,
            speed_bytes_per_sec: 0,
        });

        // Fresh client per attempt avoids reusing a dead/stalled proxy keep-alive socket after interruption.
        let (dl_client, _) = build_configured_client(
            proxy_mode.as_deref().unwrap_or("system"),
            proxy_url.as_deref(),
            Duration::from_secs(300),
            false,
            true,
        )
        .await?;

        let mut req_builder = dl_client
            .get(&dl_url)
            .header("Accept-Encoding", "identity")
            .header("Connection", "close");
        if existing_len > 0 {
            req_builder = req_builder.header("Range", format!("bytes={existing_len}-"));
        }

        let send_res = tokio::time::timeout(
            Duration::from_secs(DOWNLOAD_CONNECT_TIMEOUT_SECS),
            req_builder.send(),
        )
        .await;

        let res = match send_res {
            Ok(Ok(r)) => r,
            Ok(Err(e)) => {
                last_err = format!("连接下载节点失败（第 {attempt}/{DOWNLOAD_MAX_ATTEMPTS} 次，{route_label}）：{e}");
                if attempt < DOWNLOAD_MAX_ATTEMPTS && !is_download_cancelled(gen) {
                    tokio::time::sleep(Duration::from_millis(1000 * attempt as u64)).await;
                    continue;
                }
                break;
            }
            Err(_) => {
                last_err = format!(
                    "连接下载节点超时（>{DOWNLOAD_CONNECT_TIMEOUT_SECS}s，第 {attempt}/{DOWNLOAD_MAX_ATTEMPTS} 次，{route_label}），请检查代理或配置加速镜像"
                );
                if attempt < DOWNLOAD_MAX_ATTEMPTS && !is_download_cancelled(gen) {
                    tokio::time::sleep(Duration::from_millis(1000 * attempt as u64)).await;
                    continue;
                }
                break;
            }
        };

        let status = res.status();
        if status.as_u16() == 416 {
            let _ = fs::remove_file(&part_file);
            last_err = "断点范围已失效，正在从头重新下载".to_string();
            continue;
        }
        if !status.is_success() {
            last_err = format!("下载更新包返回异常状态 HTTP {}", status.as_u16());
            if attempt < DOWNLOAD_MAX_ATTEMPTS && !is_download_cancelled(gen) {
                tokio::time::sleep(Duration::from_millis(1000 * attempt as u64)).await;
                continue;
            }
            break;
        }

        let is_partial = status.as_u16() == 206 && existing_len > 0;
        let total_bytes = if is_partial {
            res.headers()
                .get(reqwest::header::CONTENT_RANGE)
                .and_then(|v| v.to_str().ok())
                .and_then(parse_content_range_total)
                .or_else(|| res.content_length().filter(|&n| n > 0).map(|n| existing_len + n))
                .unwrap_or(asset.size_bytes)
        } else {
            res.content_length()
                .filter(|&n| n > 0)
                .unwrap_or(asset.size_bytes)
        };
        final_total = total_bytes;

        let mut out = if is_partial {
            received = existing_len;
            OpenOptions::new()
                .create(true)
                .append(true)
                .open(&part_file)
                .map_err(|e| format!("续传打开临时文件失败：{e}"))?
        } else {
            received = 0;
            File::create(&part_file).map_err(|e| format!("创建临时文件失败：{e}"))?
        };

        let attempt_start_bytes = received;
        let started = std::time::Instant::now();
        let mut last_emit = std::time::Instant::now();
        on_progress(DownloadProgressEvent {
            stage: "downloading".to_string(),
            downloaded_bytes: received,
            total_bytes,
            percent: if total_bytes > 0 {
                (((received as f64 / total_bytes as f64) * 100.0).min(100.0) * 10.0).round() / 10.0
            } else {
                0.0
            },
            speed_bytes_per_sec: 0,
        });

        let mut stream = res.bytes_stream();
        let mut stream_failed = false;

        loop {
            if is_download_cancelled(gen) {
                let _ = out.flush();
                drop(out);
                return Err("已取消更新下载（已保留断点进度，下次点击可续传）".to_string());
            }

            let next_item = tokio::time::timeout(
                Duration::from_secs(DOWNLOAD_CHUNK_IDLE_TIMEOUT_SECS),
                stream.next(),
            )
            .await;

            match next_item {
                Ok(Some(Ok(bytes))) => {
                    received += bytes.len() as u64;
                    if received > MAX_ASSET_BYTES {
                        drop(out);
                        let _ = fs::remove_file(&part_file);
                        return Err("下载体积超过 250 MB 安全上限，已中止".to_string());
                    }
                    if let Err(e) = out.write_all(&bytes) {
                        drop(out);
                        return Err(format!("写入安装包失败：{e}"));
                    }

                    if last_emit.elapsed() >= Duration::from_millis(90)
                        || (total_bytes > 0 && received >= total_bytes)
                    {
                        let elapsed_sec = started.elapsed().as_secs_f64().max(0.05);
                        let session_delta = received.saturating_sub(attempt_start_bytes);
                        let speed = (session_delta as f64 / elapsed_sec) as u64;
                        let pct = if total_bytes > 0 {
                            ((received as f64 / total_bytes as f64) * 100.0).min(100.0)
                        } else {
                            0.0
                        };
                        on_progress(DownloadProgressEvent {
                            stage: "downloading".to_string(),
                            downloaded_bytes: received,
                            total_bytes,
                            percent: (pct * 10.0).round() / 10.0,
                            speed_bytes_per_sec: speed,
                        });
                        last_emit = std::time::Instant::now();
                    }
                }
                Ok(Some(Err(e))) => {
                    let _ = out.flush();
                    drop(out);
                    last_err = format!("下载流中断（已保留 {} 字节断点，第 {attempt}/{DOWNLOAD_MAX_ATTEMPTS} 次）：{e}", received);
                    stream_failed = true;
                    break;
                }
                Err(_) => {
                    let _ = out.flush();
                    drop(out);
                    last_err = format!(
                        "下载停滞超 {DOWNLOAD_CHUNK_IDLE_TIMEOUT_SECS}s 无数据（已保留 {} 字节断点，第 {attempt}/{DOWNLOAD_MAX_ATTEMPTS} 次）",
                        received
                    );
                    stream_failed = true;
                    break;
                }
                Ok(None) => {
                    let _ = out.flush();
                    drop(out);
                    break;
                }
            }
        }

        if stream_failed {
            if attempt < DOWNLOAD_MAX_ATTEMPTS && !is_download_cancelled(gen) {
                tokio::time::sleep(Duration::from_millis(1200)).await;
                continue;
            }
            break;
        }

        if total_bytes > 0 && received < total_bytes {
            last_err = format!(
                "连接提前结束（已收 {received} / {total_bytes} 字节，第 {attempt}/{DOWNLOAD_MAX_ATTEMPTS} 次）"
            );
            if attempt < DOWNLOAD_MAX_ATTEMPTS && !is_download_cancelled(gen) {
                tokio::time::sleep(Duration::from_millis(1200)).await;
                continue;
            }
            break;
        }

        completed = true;
        break;
    }

    if !completed {
        return Err(if last_err.is_empty() {
            format!("下载更新包失败（{route_label}），请重试或切换直连/镜像")
        } else {
            last_err
        });
    }

    on_progress(DownloadProgressEvent {
        stage: "verifying".to_string(),
        downloaded_bytes: received,
        total_bytes: final_total.max(received),
        percent: 100.0,
        speed_bytes_per_sec: 0,
    });

    let actual_sha = compute_file_sha256(&part_file)?;
    if actual_sha != expected_sha {
        let _ = fs::remove_file(&part_file);
        return Err(format!(
            "SHA-256 校验失败，已自动删除损坏缓存（请重新下载）！（期望 {}…，实际 {}…）",
            &expected_sha[..12],
            &actual_sha[..12]
        ));
    }

    let _ = fs::remove_file(&target_file);
    fs::rename(&part_file, &target_file).map_err(|e| format!("保存安装包失败：{e}"))?;

    Ok(VerifiedDownload {
        version,
        file_name: asset.name,
        file_path: target_file.display().to_string(),
        sha256_hex: actual_sha,
        size_bytes: received,
        route_label,
    })
}

#[cfg(target_os = "macos")]
async fn apply_macos_bundle_update(
    on_exit: Box<dyn FnOnce() + Send>,
    pkg_path: &Path,
    current_exe: &Path,
) -> Result<ApplyResult, String> {
    let dir = resolve_updates_dir()?;
    let stage = dir.join(format!("stage_{}", std::process::id()));
    let _ = fs::remove_dir_all(&stage);
    fs::create_dir_all(&stage).map_err(|e| format!("创建 macOS 解压临时目录失败：{e}"))?;

    let status = std::process::Command::new("/usr/bin/ditto")
        .args(["-x", "-k"])
        .arg(pkg_path)
        .arg(&stage)
        .status()
        .map_err(|e| format!("调用 ditto 解压失败：{e}"))?;
    if !status.success() {
        let _ = fs::remove_dir_all(&stage);
        return Err("解压 macOS .app 更新包失败".to_string());
    }

    let new_app = fs::read_dir(&stage)
        .ok()
        .and_then(|rd| {
            rd.flatten()
                .map(|e| e.path())
                .find(|p| p.is_dir() && p.extension().and_then(|e| e.to_str()) == Some("app"))
        })
        .ok_or_else(|| {
            let _ = fs::remove_dir_all(&stage);
            "更新压缩包内未找到 .app 应用包".to_string()
        })?;

    // Strip macOS Gatekeeper quarantine flag so relaunch doesn't prompt unnecessarily.
    let _ = std::process::Command::new("/usr/bin/xattr")
        .args(["-dr", "com.apple.quarantine"])
        .arg(&new_app)
        .status();

    let bundle_opt = find_macos_app_bundle(current_exe);
    let can_replace = bundle_opt.as_ref().is_some_and(|b| {
        let s = b.to_string_lossy();
        !s.contains("/AppTranslocation/") && !s.starts_with("/Volumes/")
    });

    if let (Some(current_bundle), true) = (bundle_opt, can_replace) {
        let mut old_os = current_bundle.as_os_str().to_os_string();
        old_os.push(".old");
        let old_bundle = PathBuf::from(old_os);
        let _ = fs::remove_dir_all(&old_bundle);

        if fs::rename(&current_bundle, &old_bundle).is_ok() {
            // Move extracted .app into place (ditto across filesystems if rename fails).
            let moved = fs::rename(&new_app, &current_bundle).is_ok()
                || std::process::Command::new("/usr/bin/ditto")
                    .arg(&new_app)
                    .arg(&current_bundle)
                    .status()
                    .is_ok_and(|s| s.success());
            if !moved {
                let _ = fs::rename(&old_bundle, &current_bundle);
                let _ = fs::remove_dir_all(&stage);
                return Err("替换 NetPulse.app 失败（可能缺少应用程序目录权限），已自动回滚".to_string());
            }

            let launch = std::process::Command::new("/usr/bin/open")
                .args(["-n"])
                .arg(&current_bundle)
                .status();
            if launch.is_err() || !launch.as_ref().is_ok_and(|s| s.success()) {
                let _ = fs::remove_dir_all(&current_bundle);
                let _ = fs::rename(&old_bundle, &current_bundle);
                let _ = fs::remove_dir_all(&stage);
                return Err("启动新版 NetPulse.app 失败，已自动回滚到原版本".to_string());
            }

            let _ = fs::remove_file(pkg_path);
            let _ = fs::remove_dir_all(&stage);
            let _ = fs::remove_dir_all(&old_bundle);
            tokio::spawn(async move {
                tokio::time::sleep(Duration::from_millis(350)).await;
                on_exit();
            });
            return Ok(ApplyResult {
                status: "restarting".to_string(),
                message: "已完成 SHA-256 复验并原地替换 NetPulse.app，新版已启动，即将关闭旧窗口…".to_string(),
            });
        }
    }

    // Fallback (running from DMG, dev mode, or AppTranslocation): reveal extracted .app in Finder.
    let _ = std::process::Command::new("/usr/bin/open").arg(&stage).spawn();
    Ok(ApplyResult {
        status: "opened_folder".to_string(),
        message: "已复验 SHA-256 并解压 NetPulse.app（当前运行目录不可直接覆盖，请在打开的访达中将其拖入「应用程序」文件夹）。".to_string(),
    })
}

#[cfg(target_os = "linux")]
async fn apply_linux_tar_update(
    on_exit: Box<dyn FnOnce() + Send>,
    pkg_path: &Path,
    current_exe: &Path,
) -> Result<ApplyResult, String> {
    let dir = resolve_updates_dir()?;
    let stage = dir.join(format!("stage_{}", std::process::id()));
    let _ = fs::remove_dir_all(&stage);
    fs::create_dir_all(&stage).map_err(|e| format!("创建 Linux 解压目录失败：{e}"))?;

    let status = std::process::Command::new("tar")
        .args(["-xzf"])
        .arg(pkg_path)
        .arg("-C")
        .arg(&stage)
        .status()
        .map_err(|e| format!("调用 tar 解压失败：{e}"))?;
    if !status.success() {
        let _ = fs::remove_dir_all(&stage);
        return Err("解压 Linux .tar.gz 更新包失败".to_string());
    }

    let extracted = stage.join("netpulse");
    if !extracted.is_file() {
        let _ = fs::remove_dir_all(&stage);
        return Err("更新压缩包内未找到 netpulse 可执行文件".to_string());
    }

    let old_backup = match swap_binary_in_place(&extracted, current_exe) {
        Ok(b) => b,
        Err(e) => {
            let _ = fs::remove_dir_all(&stage);
            let _ = updater_open_cache_dir();
            return Ok(ApplyResult {
                status: "opened_folder".to_string(),
                message: format!("{e}；已打开更新包目录，请手动替换或使用 .deb 包安装。"),
            });
        }
    };
    let _ = fs::remove_dir_all(&stage);

    let cur_pid = std::process::id().to_string();
    let mut child = match std::process::Command::new(current_exe)
        .args([AFTER_UPDATE_ARG, &cur_pid])
        .spawn()
    {
        Ok(c) => c,
        Err(e) => {
            rollback_binary_swap(current_exe, &old_backup);
            return Err(format!("启动新版失败（已回滚）：{e}"));
        }
    };

    tokio::time::sleep(Duration::from_millis(1200)).await;
    if let Ok(Some(exit_status)) = child.try_wait() {
        rollback_binary_swap(current_exe, &old_backup);
        return Err(format!("新版启动后立即退出（{exit_status}），已自动回滚！"));
    }

    let _ = fs::remove_file(pkg_path);
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_millis(250)).await;
        on_exit();
    });
    Ok(ApplyResult {
        status: "restarting".to_string(),
        message: "已完成 SHA-256 复验并原地替换重启，即将关闭旧窗口…".to_string(),
    })
}

pub async fn updater_apply_and_restart(
    on_exit: Box<dyn FnOnce() + Send>,
    file_path: String,
    expected_sha256: String,
) -> Result<ApplyResult, String> {
    let pkg_path = PathBuf::from(file_path.trim());
    if !pkg_path.is_file() {
        return Err("已校验的安装包文件不存在，请重新下载".to_string());
    }
    let actual_sha = compute_file_sha256(&pkg_path)?;
    if actual_sha != expected_sha256.trim().to_ascii_lowercase() {
        let _ = fs::remove_file(&pkg_path);
        return Err("安装前二次 SHA-256 校验失败（文件被修改或损坏），已自动删除并中止！".to_string());
    }

    let current_exe = std::env::current_exe().map_err(|e| format!("定位当前程序路径失败：{e}"))?;
    let name_lower = pkg_path
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();

    // Windows: standalone single-exe or portable `.zip` atomic swap (or NSIS setup launch)
    #[cfg(target_os = "windows")]
    if name_lower.ends_with("-setup.exe") {
        std::process::Command::new(&pkg_path)
            .spawn()
            .map_err(|e| format!("启动安装向导失败：{e}"))?;
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(400)).await;
            on_exit();
        });
        return Ok(ApplyResult {
            status: "restarting".to_string(),
            message: "已复验 SHA-256 并启动 NSIS 安装程序，即将关闭当前窗口…".to_string(),
        });
    }

    #[cfg(target_os = "windows")]
    if name_lower.ends_with(".exe") || name_lower.ends_with(".zip") {
        let mut temp_extracted: Option<PathBuf> = None;
        let binary_to_swap = if name_lower.ends_with(".zip") {
            let dir = resolve_updates_dir()?;
            let extracted = dir.join(format!("stage_{}_netpulse.exe", std::process::id()));
            extract_exe_from_zip(&pkg_path, &extracted)?;
            temp_extracted = Some(extracted.clone());
            extracted
        } else {
            pkg_path.clone()
        };

        let target_exe = resolve_canonical_windows_target(&current_exe);
        let swap_res = swap_binary_to_target(&binary_to_swap, &current_exe, &target_exe);
        if let Some(ref tmp) = temp_extracted {
            let _ = fs::remove_file(tmp);
        }
        let old_backup = swap_res?;
        let cur_pid = std::process::id().to_string();
        let mut child = match std::process::Command::new(&target_exe)
            .args([AFTER_UPDATE_ARG, &cur_pid])
            .current_dir(target_exe.parent().unwrap_or_else(|| Path::new(".")))
            .spawn()
        {
            Ok(c) => c,
            Err(e) => {
                rollback_binary_swap_target(&current_exe, &target_exe, &old_backup);
                return Err(format!("无法启动新版本（已原地回滚）：{e}"));
            }
        };

        tokio::time::sleep(Duration::from_millis(1500)).await;
        if let Ok(Some(exit_status)) = child.try_wait() {
            rollback_binary_swap_target(&current_exe, &target_exe, &old_backup);
            return Err(format!(
                "新版本启动后立即退出（{exit_status}，可能被安全软件拦截），已原地回滚到当前版本！"
            ));
        }

        let _ = fs::remove_file(&pkg_path);
        let renamed_note = if target_exe != current_exe {
            "并自动规范文件名为 NetPulse.exe，"
        } else {
            ""
        };
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(250)).await;
            on_exit();
        });
        return Ok(ApplyResult {
            status: "restarting".to_string(),
            message: format!("已复验 SHA-256 完成原地替换{renamed_note}新版本已启动，即将关闭旧窗口…"),
        });
    }

    // macOS: atomic `.app` bundle replacement + relaunch
    #[cfg(target_os = "macos")]
    if name_lower.ends_with(".zip") {
        return apply_macos_bundle_update(on_exit, &pkg_path, &current_exe).await;
    }

    // Linux: portable `.tar.gz` atomic swap or `.deb` apt install hint
    #[cfg(target_os = "linux")]
    if name_lower.ends_with(".tar.gz") {
        return apply_linux_tar_update(on_exit, &pkg_path, &current_exe).await;
    }
    #[cfg(target_os = "linux")]
    if name_lower.ends_with(".deb") {
        let _ = updater_open_cache_dir();
        return Ok(ApplyResult {
            status: "opened_folder".to_string(),
            message: format!(
                "已复验 SHA-256 并打开更新目录，请在终端执行：sudo apt install {}",
                pkg_path.display()
            ),
        });
    }

    // Suppress unused variable warnings on mobile/fallback cfg branches.
    let _ = (&on_exit, &current_exe, &name_lower);

    if cfg!(target_os = "android") {
        return Ok(ApplyResult {
            status: "opened_folder".to_string(),
            message: format!(
                "APK 已通过二次 SHA-256 校验（{}）。请点击「在浏览器下载安装 APK」唤起系统安装器直接覆盖升级。",
                &actual_sha[..16]
            ),
        });
    }

    if cfg!(target_os = "ios") {
        return Ok(ApplyResult {
            status: "opened_folder".to_string(),
            message: "iOS 系统沙盒禁止应用内自安装，请前往 Release 页面下载未签名 IPA 并使用 AltStore / SideStore / 巨魔自签安装。".to_string(),
        });
    }

    let _ = updater_open_cache_dir();
    Ok(ApplyResult {
        status: "opened_folder".to_string(),
        message: "已复验 SHA-256，并在文件管理器中打开更新包目录，可直接替换安装。".to_string(),
    })
}

pub fn updater_open_cache_dir() -> Result<String, String> {
    let dir = resolve_updates_dir()?;
    #[cfg(target_os = "windows")]
    let _ = std::process::Command::new("explorer.exe").arg(&dir).spawn();
    #[cfg(target_os = "macos")]
    let _ = std::process::Command::new("/usr/bin/open").arg(&dir).spawn();
    #[cfg(target_os = "linux")]
    let _ = std::process::Command::new("xdg-open").arg(&dir).spawn();
    Ok(dir.display().to_string())
}

pub fn updater_cleanup_cache() -> Result<usize, String> {
    Ok(cleanup_stale_artifacts(None, env!("CARGO_PKG_VERSION")))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mk_release(ver: &str, pre: bool, asset_names: &[&str]) -> ParsedRelease {
        ParsedRelease {
            version: ver.to_string(),
            tag_name: format!("v{ver}"),
            is_prerelease: pre,
            is_draft: false,
            html_url: format!("https://github.com/cnxin/netpulse/releases/tag/v{ver}"),
            release_notes: String::new(),
            assets: asset_names
                .iter()
                .map(|n| UpdateAsset {
                    name: (*n).to_string(),
                    download_url: format!(
                        "https://github.com/cnxin/netpulse/releases/download/v{ver}/{n}"
                    ),
                    size_bytes: 1024,
                    sha256_digest: Some("a".repeat(64)),
                })
                .collect(),
            checksums_url: None,
        }
    }

    #[test]
    fn validates_hosts_mirrors_and_semver_2_0_ordering() {
        assert!(is_allowed_official_url(RELEASES_LATEST_API_URL));
        assert!(is_allowed_official_url(RELEASES_LIST_API_URL));
        assert!(!is_allowed_official_url("http://github.com/cnxin/netpulse"));
        assert!(!is_allowed_official_url("https://evil.example.com/a.exe"));

        assert!(is_valid_mirror_prefix(""));
        assert!(is_valid_mirror_prefix("https://mirror.example.com/"));
        assert!(!is_valid_mirror_prefix("http://mirror.example.com/"));
        assert!(!is_valid_mirror_prefix("https://user:pass@mirror.example.com/"));

        // Numeric prerelease ordering (SemVer 2.0.0 §11)
        assert_eq!(compare_semver("2.11.3", "3.0.0-alpha.4"), Ordering::Less);
        assert_eq!(compare_semver("3.0.0-alpha.4", "3.0.0-alpha.6"), Ordering::Less);
        assert_eq!(compare_semver("3.0.0-alpha.9", "3.0.0-alpha.10"), Ordering::Less);
        assert_eq!(compare_semver("3.0.0-alpha.10", "3.0.0-beta.1"), Ordering::Less);
        assert_eq!(compare_semver("3.0.0-beta.1", "3.0.0"), Ordering::Less);
        assert_eq!(compare_semver("v3.0.0+1", "3.0.0"), Ordering::Equal);

        // Auto channel logic
        assert!(should_include_prereleases("3.0.0-alpha.4", Some("auto")));
        assert!(!should_include_prereleases("3.0.0", Some("auto")));
        assert!(should_include_prereleases("3.0.0", Some("prerelease")));
        assert!(!should_include_prereleases("3.0.0-alpha.4", Some("stable")));
    }

    #[test]
    fn picks_best_release_across_all_five_platforms() {
        let releases = vec![
            mk_release(
                "3.0.0-alpha.6",
                true,
                &[
                    "NetPulse-v3.0.0-alpha.6-windows-x64.exe",
                    "NetPulse-v3.0.0-alpha.6-macos-arm64.zip",
                    "NetPulse-v3.0.0-alpha.6-linux-x86_64.tar.gz",
                    "NetPulse-v3.0.0-alpha.6-linux-amd64.deb",
                    "NetPulse-v3.0.0-alpha.6-android.apk",
                ],
            ),
            mk_release(
                "3.0.0-alpha.5",
                true,
                &[
                    "NetPulse-v3.0.0-alpha.5-windows-x64.exe",
                    "NetPulse-v3.0.0-alpha.5-ios-unsigned.ipa",
                ],
            ),
            mk_release(
                "2.11.3",
                false,
                &["NetPulse-v2.11.3-windows-x64.zip", "NetPulse-v2.11.3-android.apk"],
            ),
        ];

        // Windows alpha.4 -> discovers alpha.6 .exe
        let (r_win, a_win, note_win) = pick_best_release(&releases, "windows", false, true).unwrap();
        assert_eq!(r_win.version, "3.0.0-alpha.6");
        assert_eq!(a_win.unwrap().name, "NetPulse-v3.0.0-alpha.6-windows-x64.exe");
        assert!(note_win.is_none());

        // Android alpha.4 -> discovers alpha.6 .apk
        let (r_and, a_and, _) = pick_best_release(&releases, "android", false, true).unwrap();
        assert_eq!(r_and.version, "3.0.0-alpha.6");
        assert_eq!(a_and.unwrap().name, "NetPulse-v3.0.0-alpha.6-android.apk");

        // macOS -> discovers alpha.6 .zip
        let (r_mac, a_mac, _) = pick_best_release(&releases, "macos", false, true).unwrap();
        assert_eq!(r_mac.version, "3.0.0-alpha.6");
        assert_eq!(a_mac.unwrap().name, "NetPulse-v3.0.0-alpha.6-macos-arm64.zip");

        // Linux portable vs system .deb
        let (_, a_lin_p, _) = pick_best_release(&releases, "linux", false, true).unwrap();
        assert_eq!(a_lin_p.unwrap().name, "NetPulse-v3.0.0-alpha.6-linux-x86_64.tar.gz");
        let (_, a_lin_d, _) = pick_best_release(&releases, "linux", true, true).unwrap();
        assert_eq!(a_lin_d.unwrap().name, "NetPulse-v3.0.0-alpha.6-linux-amd64.deb");

        // iOS: alpha.6 lacks .ipa -> cleanly falls back to alpha.5 with explanatory note!
        let (r_ios, a_ios, note_ios) = pick_best_release(&releases, "ios", false, true).unwrap();
        assert_eq!(r_ios.version, "3.0.0-alpha.5");
        assert_eq!(a_ios.unwrap().name, "NetPulse-v3.0.0-alpha.5-ios-unsigned.ipa");
        assert!(note_ios.unwrap().contains("3.0.0-alpha.6"));

        // Stable channel ignores prereleases and returns 2.11.3
        let (r_st, _, _) = pick_best_release(&releases, "windows", false, false).unwrap();
        assert_eq!(r_st.version, "2.11.3");
    }

    #[test]
    fn detects_macos_app_bundle_path() {
        let p = Path::new("/Applications/NetPulse.app/Contents/MacOS/netpulse");
        assert_eq!(
            find_macos_app_bundle(p).as_deref(),
            Some(Path::new("/Applications/NetPulse.app"))
        );
        assert!(find_macos_app_bundle(Path::new("/usr/local/bin/netpulse")).is_none());
    }

    #[test]
    fn swaps_and_rolls_back_binary_atomically() {
        let tmp = std::env::temp_dir().join(format!("np_v3_swap_{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        fs::create_dir_all(&tmp).unwrap();

        let cur = tmp.join("netpulse.exe");
        let new_bin = tmp.join("downloaded.exe");
        fs::write(&cur, b"OLD_V3_0_0").unwrap();
        fs::write(&new_bin, b"NEW_V3_0_1").unwrap();

        let old = swap_binary_in_place(&new_bin, &cur).unwrap();
        assert_eq!(fs::read(&cur).unwrap(), b"NEW_V3_0_1");
        assert_eq!(fs::read(&old).unwrap(), b"OLD_V3_0_0");

        rollback_binary_swap(&cur, &old);
        assert_eq!(fs::read(&cur).unwrap(), b"OLD_V3_0_0");
        assert!(!old.exists());

        // Verify migrating a versioned portable filename (`NetPulse-v3.0.0-alpha.7-windows-x64.exe`)
        // to canonical `NetPulse.exe` and cleaning the migrated `.old` sibling afterwards.
        let versioned = tmp.join("NetPulse-v3.0.0-alpha.7-windows-x64.exe");
        fs::write(&versioned, b"OLD_ALPHA7").unwrap();
        let canonical = resolve_canonical_windows_target(&versioned);
        assert_eq!(canonical.file_name().and_then(|s| s.to_str()), Some("NetPulse.exe"));
        let migrated_old = swap_binary_to_target(&new_bin, &versioned, &canonical).unwrap();
        assert_eq!(fs::read(&canonical).unwrap(), b"NEW_V3_0_1");
        assert!(!versioned.exists());
        assert!(migrated_old.exists());
        delete_old_siblings(&canonical);
        assert!(!migrated_old.exists());

        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn extracts_exe_from_portable_zip() {
        let tmp = std::env::temp_dir().join(format!("np_v3_zip_{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        fs::create_dir_all(&tmp).unwrap();

        let zip_path = tmp.join("pkg.zip");
        {
            let f = File::create(&zip_path).unwrap();
            let mut zw = zip::ZipWriter::new(f);
            let opts = zip::write::SimpleFileOptions::default();
            zw.start_file("netpulse.exe", opts).unwrap();
            zw.write_all(b"MZ_FAKE_BINARY").unwrap();
            zw.finish().unwrap();
        }
        let dest = tmp.join("out.exe");
        extract_exe_from_zip(&zip_path, &dest).unwrap();
        assert_eq!(fs::read(&dest).unwrap(), b"MZ_FAKE_BINARY");

        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn cleans_already_installed_packages_and_keeps_recent_newer() {
        let tmp = std::env::temp_dir().join(format!("np_v3_clean_{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        fs::create_dir_all(&tmp).unwrap();

        let same_ver = tmp.join("NetPulse-v3.0.0-alpha.6-windows-x64.exe");
        let older_deb = tmp.join("NetPulse-v3.0.0-alpha.4-linux-amd64.deb");
        let older_ipa = tmp.join("NetPulse-v3.0.0-alpha.5-ios-unsigned.ipa");
        let newer_ver = tmp.join("NetPulse-v3.0.0-alpha.10-windows-x64.exe");
        fs::write(&same_ver, b"x").unwrap();
        fs::write(&older_deb, b"x").unwrap();
        fs::write(&older_ipa, b"x").unwrap();
        fs::write(&newer_ver, b"x").unwrap();

        let removed = cleanup_stale_artifacts(Some(&tmp), "3.0.0-alpha.6");
        assert_eq!(removed, 3);
        assert!(!same_ver.exists());
        assert!(!older_deb.exists());
        assert!(!older_ipa.exists());
        assert!(newer_ver.exists());

        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn parses_content_range_and_tracks_download_cancellation_generations() {
        assert_eq!(parse_content_range_total("bytes 1024-9716223/9716224"), Some(9_716_224));
        assert_eq!(parse_content_range_total("bytes 0-0/*"), None);
        assert_eq!(parse_content_range_total("invalid"), None);

        let g1 = UPDATER_DL_SEQ.fetch_add(1, AtomicOrdering::SeqCst) + 1;
        UPDATER_DL_CANCEL.store(false, AtomicOrdering::SeqCst);
        assert!(!is_download_cancelled(g1));

        updater_cancel_download();
        assert!(is_download_cancelled(g1));

        // Starting a new download generation supersedes g1 and clears cancel flag.
        let g2 = UPDATER_DL_SEQ.fetch_add(1, AtomicOrdering::SeqCst) + 1;
        UPDATER_DL_CANCEL.store(false, AtomicOrdering::SeqCst);
        assert!(is_download_cancelled(g1));
        assert!(!is_download_cancelled(g2));
    }

    #[test]
    fn validates_safe_external_urls() {
        assert!(is_safe_external_url("https://github.com/cnxin/netpulse/releases"));
        assert!(is_safe_external_url("http://192.168.1.1/admin"));
        assert!(is_safe_external_url("mailto:ops@example.com"));
        assert!(!is_safe_external_url("javascript:alert(1)"));
        assert!(!is_safe_external_url("file:///etc/passwd"));
        assert!(!is_safe_external_url("https://github.com/cnxin/netpulse\n--flag"));
        assert!(!is_safe_external_url(""));
    }
}

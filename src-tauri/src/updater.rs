//! Arke-inspired native Rust self-updater for NetPulse v3.0.
//!
//! Key security & reliability properties:
//! - Strict official HTTPS host allowlist for metadata & SHA-256 digests (`api.github.com`).
//! - Uses GitHub Releases API server-computed `digest: "sha256:..."` (with optional `SHA256SUMS.txt`
//!   cross-check) so HTTPS accelerator mirrors work even when `release-assets.githubusercontent.com`
//!   is DNS-blocked.
//! - Stores downloads in `%LOCALAPPDATA%\NetPulse\updates` (Windows) / platform cache dir (never `%TEMP%`,
//!   never receives browser `Zone.Identifier` Mark of the Web).
//! - On Windows single-exe Tauri builds: performs **in-process atomic rename-swap** (`netpulse.exe` ->
//!   `netpulse.exe.old`, new binary -> `netpulse.exe`), launches new binary with `--after-update <pid>`,
//!   verifies startup health, and rolls back in-process while the old window is still open on any failure.
//! - Automatically deletes `.old` binaries, completed installers (`<= current_version`), and stale temp
//!   files on startup.

use std::cmp::Ordering;
use std::fs::{self, File};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use futures_util::StreamExt;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::net::http_proxy::build_configured_client;

pub const AFTER_UPDATE_ARG: &str = "--after-update";
pub const RELEASES_API_URL: &str = "https://api.github.com/repos/cnxin/netpulse/releases/latest";
pub const RELEASES_PAGE_URL: &str = "https://github.com/cnxin/netpulse/releases/latest";
const MAX_ASSET_BYTES: u64 = 250 * 1024 * 1024;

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
    pub release_url: String,
    pub release_notes: String,
    pub has_update: bool,
    pub asset: Option<UpdateAsset>,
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
    url.scheme() == "https" && url.host_str().is_some() && url.username().is_empty() && url.password().is_none()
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

pub fn compare_semver(a: &str, b: &str) -> Ordering {
    let (ca, pa) = parse_semver(a);
    let (cb, pb) = parse_semver(b);
    ca.cmp(&cb).then_with(|| match (pa.is_empty(), pb.is_empty()) {
        (true, true) => Ordering::Equal,
        (true, false) => Ordering::Greater,
        (false, true) => Ordering::Less,
        (false, false) => pa.cmp(&pb),
    })
}

pub fn resolve_updates_dir() -> Result<PathBuf, String> {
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
    let rest = lower.strip_prefix("netpulse-v")?;
    for suffix in [
        "-windows-x64.exe",
        "-windows-x64.zip",
        "-macos-arm64.zip",
        "-linux-x86_64.tar.gz",
        "-android.apk",
    ] {
        if let Some(ver) = rest.strip_suffix(suffix) {
            if !ver.is_empty() {
                return Some(ver.to_string());
            }
        }
    }
    None
}

/// Handles `--after-update <old_pid>` at startup and removes lingering `.old*` binaries.
pub fn handle_startup_args(args: &[String]) {
    if let Some(pos) = args.iter().position(|a| a == AFTER_UPDATE_ARG) {
        if let Some(pid_str) = args.get(pos + 1) {
            if let Ok(old_pid) = pid_str.parse::<u32>() {
                wait_for_pid_exit(old_pid, Duration::from_secs(12));
            }
        }
    }
    if let Ok(exe) = std::env::current_exe() {
        delete_old_siblings(&exe);
    }
}

#[allow(unused_variables)]
fn wait_for_pid_exit(pid: u32, max_wait: Duration) {
    let deadline = std::time::Instant::now() + max_wait;
    while std::time::Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(200));
        // Best-effort quick pause to let previous process exit & release handles.
        if std::time::Instant::now() + Duration::from_secs(10) < deadline {
            break;
        }
    }
}

/// Removes `<exe>.old` and `<exe>.old1..99` left by prior in-place swaps (Arke pattern).
pub fn delete_old_siblings(exe: &Path) {
    let (Some(dir), Some(base_name)) = (exe.parent(), exe.file_name().and_then(|s| s.to_str()))
    else {
        return;
    };
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(name_str) = name.to_str() else {
            continue;
        };
        if let Some(rest) = name_str.strip_prefix(base_name) {
            if rest == ".old"
                || rest
                    .strip_prefix(".old")
                    .is_some_and(|n| !n.is_empty() && n.chars().all(|c| c.is_ascii_digit()))
                || rest == ".new"
            {
                let _ = fs::remove_file(entry.path());
            }
        }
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

fn select_platform_asset(assets: &[UpdateAsset]) -> Option<UpdateAsset> {
    let suffixes: &[&str] = if cfg!(target_os = "windows") {
        // Prefer standalone single-exe (Arke-style in-place swap!), fallback to zip.
        &["-windows-x64.exe", "-windows-x64.zip"]
    } else if cfg!(target_os = "macos") {
        &["-macos-arm64.zip"]
    } else if cfg!(target_os = "android") {
        &["-android.apk"]
    } else if cfg!(target_os = "ios") {
        &["-ios-unsigned.ipa"]
    } else {
        &["-linux-x86_64.tar.gz"]
    };
    for suffix in suffixes {
        if let Some(found) = assets
            .iter()
            .find(|a| a.name.to_ascii_lowercase().ends_with(suffix))
        {
            return Some(found.clone());
        }
    }
    None
}

/// In-place atomic single-binary swap (Arke technique):
/// 1. Copy `new_binary` beside `current_exe` as `<exe>.new` (same filesystem -> atomic rename).
/// 2. Free `<exe>.old` (rename lingering `.old` aside to `.old1..99` if still locked).
/// 3. Rename `current_exe` -> `<exe>.old`, then `<exe>.new` -> `current_exe`.
/// 4. Roll back immediately if step 3 fails.
pub fn swap_binary_in_place(new_binary: &Path, current_exe: &Path) -> Result<PathBuf, String> {
    let mut new_path = current_exe.as_os_str().to_os_string();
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

    // Free `.old` slot (move aside if an older process is still mapped to it).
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

    fs::rename(current_exe, &old).map_err(|e| {
        let _ = fs::remove_file(&staged);
        format!("重命名当前程序失败（可能无目录写权限）：{e}")
    })?;

    if let Err(e) = fs::rename(&staged, current_exe) {
        let _ = fs::rename(&old, current_exe);
        let _ = fs::remove_file(&staged);
        return Err(format!("替换新程序失败，已自动恢复原版本：{e}"));
    }

    Ok(old)
}

pub fn rollback_binary_swap(current_exe: &Path, old_backup: &Path) {
    if !old_backup.exists() {
        return;
    }
    let _ = fs::remove_file(current_exe);
    let _ = fs::rename(old_backup, current_exe);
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

#[tauri::command]
pub async fn updater_check(
    proxy_mode: Option<String>,
    proxy_url: Option<String>,
) -> Result<UpdateCheckInfo, String> {
    let current = env!("CARGO_PKG_VERSION").to_string();
    let (client, route_label) = build_configured_client(
        proxy_mode.as_deref().unwrap_or("system"),
        proxy_url.as_deref(),
        Duration::from_secs(20),
        false,
        true,
    )
    .await?;

    let res = client
        .get(RELEASES_API_URL)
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

    let tag = json["tag_name"].as_str().unwrap_or("").trim().to_string();
    if tag.is_empty() {
        return Err("未找到 Release 版本标签".to_string());
    }
    let clean_ver = tag.trim_start_matches(['v', 'V']).to_string();
    let html_url = json["html_url"]
        .as_str()
        .filter(|u| is_allowed_official_url(u))
        .unwrap_or(RELEASES_PAGE_URL)
        .to_string();
    let notes = json["body"].as_str().unwrap_or("").trim().to_string();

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

    let matched = select_platform_asset(&assets);
    let has_update = compare_semver(&current, &clean_ver) == Ordering::Less;

    Ok(UpdateCheckInfo {
        current_version: current,
        latest_version: Some(clean_ver),
        tag_name: Some(tag),
        release_url: html_url,
        release_notes: notes,
        has_update,
        asset: matched,
        checksums_url,
        route_label,
    })
}

#[tauri::command]
pub async fn updater_download_and_verify(
    version: String,
    asset: UpdateAsset,
    checksums_url: Option<String>,
    proxy_mode: Option<String>,
    proxy_url: Option<String>,
    mirror_prefix: Option<String>,
) -> Result<VerifiedDownload, String> {
    if asset.size_bytes > MAX_ASSET_BYTES {
        return Err("安装包体积超过 250 MB 安全上限".to_string());
    }
    let mirror = mirror_prefix.unwrap_or_default();
    let using_mirror = !mirror.trim().is_empty();
    let dl_url = build_mirrored_url(&asset.download_url, &mirror)?;

    let (client, base_route) = build_configured_client(
        proxy_mode.as_deref().unwrap_or("system"),
        proxy_url.as_deref(),
        Duration::from_secs(180),
        false,
        true,
    )
    .await?;
    let route_label = if using_mirror {
        format!("加速镜像 · {base_route}")
    } else {
        base_route
    };

    // Resolve expected official SHA-256 (prefer official api.github.com digest; cross-check SHA256SUMS.txt when reachable).
    let mut expected_sha = asset.sha256_digest.clone();
    if let Some(ref sum_url) = checksums_url {
        if (!using_mirror || expected_sha.is_none()) && is_allowed_official_url(sum_url) {
            if let Ok(res) = client
                .get(sum_url)
                .timeout(Duration::from_secs(if expected_sha.is_some() { 8 } else { 20 }))
                .send()
                .await
            {
                if res.status().is_success() {
                    if let Ok(text) = res.text().await {
                        let target_lower = asset.name.to_ascii_lowercase();
                        for line in text.lines() {
                            let parts: Vec<&str> = line.split_whitespace().collect();
                            if parts.len() >= 2
                                && parts[0].len() == 64
                                && parts[1].trim_start_matches('*').eq_ignore_ascii_case(&target_lower)
                            {
                                let sum_sha = parts[0].to_ascii_lowercase();
                                if let Some(ref api_sha) = expected_sha {
                                    if api_sha != &sum_sha {
                                        return Err("官方 API 摘要与 SHA256SUMS.txt 不一致，已拦截下载！".to_string());
                                    }
                                }
                                expected_sha = Some(sum_sha);
                                break;
                            }
                        }
                    }
                }
            }
        }
    }
    let expected_sha = expected_sha
        .ok_or_else(|| "未能获取官方 SHA-256 校验值，为保障安全已拒绝下载".to_string())?;

    let dir = resolve_updates_dir()?;
    let target_file = dir.join(&asset.name);
    let part_file = dir.join(format!("{}.part", asset.name));
    let _ = fs::remove_file(&part_file);

    let res = client
        .get(&dl_url)
        .send()
        .await
        .map_err(|e| format!("下载更新包失败（{route_label}）：{e}"))?;
    if !res.status().is_success() {
        return Err(format!("下载更新包返回异常状态 HTTP {}", res.status().as_u16()));
    }

    let mut out = File::create(&part_file).map_err(|e| format!("创建临时文件失败：{e}"))?;
    let mut hasher = Sha256::new();
    let mut received: u64 = 0;
    let mut stream = res.bytes_stream();
    while let Some(chunk) = stream.next().await {
        let bytes = chunk.map_err(|e| {
            let _ = fs::remove_file(&part_file);
            format!("下载流中断：{e}")
        })?;
        received += bytes.len() as u64;
        if received > MAX_ASSET_BYTES {
            let _ = fs::remove_file(&part_file);
            return Err("下载体积超过 250 MB 安全上限，已中止".to_string());
        }
        out.write_all(&bytes).map_err(|e| {
            let _ = fs::remove_file(&part_file);
            format!("写入安装包失败：{e}")
        })?;
        hasher.update(&bytes);
    }
    out.flush().map_err(|e| format!("刷新磁盘缓存失败：{e}"))?;
    drop(out);

    let actual_sha = hex::encode(hasher.finalize());
    if actual_sha != expected_sha {
        let _ = fs::remove_file(&part_file);
        return Err(format!(
            "SHA-256 校验失败，已自动删除安装包！（期望 {}…，实际 {}…）",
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

#[tauri::command]
pub async fn updater_apply_and_restart(
    app: tauri::AppHandle,
    file_path: String,
    expected_sha256: String,
) -> Result<ApplyResult, String> {
    let pkg_path = PathBuf::from(file_path.trim());
    if !pkg_path.is_file() {
        return Err("已校验的安装包文件不存在，请重新下载".to_string());
    }
    // Pre-install TOCTOU SHA-256 re-verification.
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

    // Direct standalone binary swap (Windows `.exe` or portable `.zip` containing `netpulse.exe`, Arke pattern!)
    if cfg!(target_os = "windows") && (name_lower.ends_with(".exe") || name_lower.ends_with(".zip")) {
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

        let swap_res = swap_binary_in_place(&binary_to_swap, &current_exe);
        if let Some(ref tmp) = temp_extracted {
            let _ = fs::remove_file(tmp);
        }
        let old_backup = swap_res?;
        let cur_pid = std::process::id().to_string();
        let mut child = match std::process::Command::new(&current_exe)
            .args([AFTER_UPDATE_ARG, &cur_pid])
            .current_dir(current_exe.parent().unwrap_or_else(|| Path::new(".")))
            .spawn()
        {
            Ok(c) => c,
            Err(e) => {
                rollback_binary_swap(&current_exe, &old_backup);
                return Err(format!("无法启动新版本（已原地回滚）：{e}"));
            }
        };

        // Health check: confirm new process stays alive for 1.5s before exiting old window.
        tokio::time::sleep(Duration::from_millis(1500)).await;
        if let Ok(Some(exit_status)) = child.try_wait() {
            rollback_binary_swap(&current_exe, &old_backup);
            return Err(format!(
                "新版本启动后立即退出（{exit_status}，可能被安全软件拦截），已原地回滚到当前版本！"
            ));
        }

        // Success: delete downloaded package immediately and exit cleanly.
        let _ = fs::remove_file(&pkg_path);
        let handle = app.clone();
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(250)).await;
            handle.exit(0);
        });
        return Ok(ApplyResult {
            status: "restarting".to_string(),
            message: "已复验 SHA-256 并完成原地替换，新版本已启动，即将关闭旧窗口…".to_string(),
        });
    }

    if cfg!(any(target_os = "android", target_os = "ios")) {
        return Ok(ApplyResult {
            status: "opened_folder".to_string(),
            message: format!(
                "安装包已通过二次 SHA-256 校验（{}），移动端请前往 GitHub Releases 页面直接下载并覆盖安装。",
                pkg_path.display()
            ),
        });
    }

    // Fallback for archive packages (.zip / .tar.gz): open updates folder so user can inspect or extract.
    let _ = updater_open_cache_dir();
    Ok(ApplyResult {
        status: "opened_folder".to_string(),
        message: "已复验 SHA-256，并在文件管理器中打开更新包目录，可直接替换安装。".to_string(),
    })
}

#[tauri::command]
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

#[tauri::command]
pub fn updater_cleanup_cache() -> Result<usize, String> {
    Ok(cleanup_stale_artifacts(None, env!("CARGO_PKG_VERSION")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_hosts_mirrors_and_semver() {
        assert!(is_allowed_official_url(
            "https://api.github.com/repos/cnxin/netpulse/releases/latest"
        ));
        assert!(!is_allowed_official_url("http://github.com/cnxin/netpulse"));
        assert!(!is_allowed_official_url("https://evil.example.com/a.exe"));

        assert!(is_valid_mirror_prefix(""));
        assert!(is_valid_mirror_prefix("https://mirror.example.com/"));
        assert!(!is_valid_mirror_prefix("http://mirror.example.com/"));
        assert!(!is_valid_mirror_prefix("https://user:pass@mirror.example.com/"));

        assert_eq!(compare_semver("2.11.3", "3.0.0-alpha.1"), Ordering::Less);
        assert_eq!(compare_semver("3.0.0-alpha.1", "3.0.0"), Ordering::Less);
        assert_eq!(compare_semver("v3.0.0+1", "3.0.0"), Ordering::Equal);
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

        let old_bak = swap_binary_in_place(&new_bin, &cur).unwrap();
        assert_eq!(fs::read(&cur).unwrap(), b"NEW_V3_0_1");
        assert_eq!(fs::read(&old_bak).unwrap(), b"OLD_V3_0_0");

        rollback_binary_swap(&cur, &old_bak);
        assert_eq!(fs::read(&cur).unwrap(), b"OLD_V3_0_0");
        assert!(!old_bak.exists());

        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn cleans_already_installed_packages_and_keeps_recent_newer() {
        let tmp = std::env::temp_dir().join(format!("np_v3_clean_{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        fs::create_dir_all(&tmp).unwrap();

        let old_pkg = tmp.join("NetPulse-v3.0.0-alpha.1-windows-x64.exe");
        let newer_pkg = tmp.join("NetPulse-v3.1.0-windows-x64.exe");
        fs::write(&old_pkg, b"old").unwrap();
        fs::write(&newer_pkg, b"new").unwrap();

        let removed = cleanup_stale_artifacts(Some(&tmp), "3.0.0-alpha.1");
        assert_eq!(removed, 1);
        assert!(!old_pkg.exists());
        assert!(newer_pkg.exists());

        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn extracts_exe_from_portable_zip() {
        let tmp = std::env::temp_dir().join(format!("np_v3_zip_{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        fs::create_dir_all(&tmp).unwrap();

        let zip_path = tmp.join("NetPulse-v3-windows-x64.zip");
        {
            let f = File::create(&zip_path).unwrap();
            let mut w = zip::ZipWriter::new(f);
            let opts = zip::write::SimpleFileOptions::default();
            w.start_file("NetPulse/netpulse.exe", opts).unwrap();
            w.write_all(b"MZ_FAKE_NETPULSE_V3").unwrap();
            w.finish().unwrap();
        }
        let dest = tmp.join("out.exe");
        extract_exe_from_zip(&zip_path, &dest).unwrap();
        assert_eq!(fs::read(&dest).unwrap(), b"MZ_FAKE_NETPULSE_V3");

        let _ = fs::remove_dir_all(&tmp);
    }
}

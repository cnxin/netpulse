//! NetPulse v3 Plugin Platform Runtime (`schemaVersion: 1`).
//!
//! Security & cross-platform guarantees:
//! - Strict `manifest.json` schema validation (plugin ID allowlist, valid permission set, safe entry path).
//! - `.nppkg` (ZIP) installer enforces Zip-Slip path rejection, max 512 files, max 64 MB uncompressed size,
//!   and optional SHA-256 verification before atomic extraction.
//! - Sandboxed UI plugins are served via safe self-contained HTML bundles (inlining local relative JS/CSS
//!   assets within the plugin root) so `<iframe sandbox="allow-scripts">` works identically on Windows,
//!   macOS, Linux, Android, and iOS with an opaque `null` origin (zero access to Tauri IPC or Vault).
//! - Per-plugin KV storage is strictly isolated under `plugins/_storage/<plugin_id>.json` (max 2 MB).

use std::collections::HashMap;
use std::fs::{self, File};
use std::io::{Cursor, Read, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::OnceLock;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use base64::Engine as _;
use regex::Regex;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::net::http_proxy::build_configured_client;
use crate::updater::is_valid_mirror_prefix;

const MAX_PACKAGE_BYTES: usize = 32 * 1024 * 1024;
const MAX_UNCOMPRESSED_BYTES: u64 = 64 * 1024 * 1024;
const MAX_PACKAGE_FILES: usize = 512;
const MAX_ENTRY_HTML_BYTES: usize = 8 * 1024 * 1024;
const MAX_PLUGIN_STORAGE_BYTES: usize = 2 * 1024 * 1024;

pub const ALLOWED_PERMISSIONS: &[&str] = &[
    "fs:pick",
    "clipboard",
    "storage:plugin",
    "net:ping",
    "net:tcping",
    "net:tls",
    "net:http",
    "net:snmp",
    "handoff:diff",
    "handoff:lint",
    "handoff:terminal",
    "handoff:topology",
];

pub const ALLOWED_CATEGORIES: &[&str] = &["diag", "scan", "discover", "ops", "debug", "inspect", "domain", "calc"];

static CUSTOM_PLUGINS_DIR: OnceLock<PathBuf> = OnceLock::new();

pub fn set_plugins_dir_override(dir: PathBuf) {
    let _ = fs::create_dir_all(&dir);
    let _ = CUSTOM_PLUGINS_DIR.set(dir);
}

pub fn resolve_plugins_dir() -> Result<PathBuf, String> {
    if let Some(custom) = CUSTOM_PLUGINS_DIR.get() {
        fs::create_dir_all(custom).map_err(|e| format!("创建扩展目录失败: {e}"))?;
        return Ok(custom.clone());
    }
    #[cfg(target_os = "windows")]
    if let Ok(local) = std::env::var("LOCALAPPDATA") {
        if !local.trim().is_empty() {
            let p = PathBuf::from(local.trim()).join("NetPulse").join("plugins");
            fs::create_dir_all(&p).map_err(|e| format!("创建扩展目录失败: {e}"))?;
            return Ok(p);
        }
    }
    #[cfg(target_os = "macos")]
    if let Ok(home) = std::env::var("HOME") {
        if !home.trim().is_empty() {
            let p = PathBuf::from(home.trim())
                .join("Library")
                .join("Application Support")
                .join("com.cnxin.netpulse")
                .join("plugins");
            fs::create_dir_all(&p).map_err(|e| format!("创建扩展目录失败: {e}"))?;
            return Ok(p);
        }
    }
    #[cfg(target_os = "linux")]
    if let Ok(home) = std::env::var("HOME") {
        if !home.trim().is_empty() {
            let p = PathBuf::from(home.trim())
                .join(".local")
                .join("share")
                .join("netpulse")
                .join("plugins");
            fs::create_dir_all(&p).map_err(|e| format!("创建扩展目录失败: {e}"))?;
            return Ok(p);
        }
    }
    let p = std::env::temp_dir().join("netpulse_plugins");
    fs::create_dir_all(&p).map_err(|e| format!("创建扩展目录失败: {e}"))?;
    Ok(p)
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginManifest {
    pub schema_version: u32,
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub short_title: Option<String>,
    pub version: String,
    #[serde(default)]
    pub author: Option<String>,
    pub kind: String, // "ui" | "rules"
    #[serde(default = "default_category")]
    pub category: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub min_app_version: Option<String>,
    pub entry: String,
    #[serde(default)]
    pub permissions: Vec<String>,
    #[serde(default)]
    pub keywords: Vec<String>,
}

fn default_category() -> String {
    "ops".to_string()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InstalledPlugin {
    pub manifest: PluginManifest,
    pub enabled: bool,
    pub source: String, // "market" | "local_pkg" | "dev_dir"
    pub install_dir: String,
    pub installed_at_ms: u64,
    pub sha256_hex: Option<String>,
    pub size_bytes: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct PluginRegistryState {
    plugins: Vec<InstalledPlugin>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteCatalogItem {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub short_title: Option<String>,
    pub version: String,
    #[serde(default)]
    pub author: Option<String>,
    pub kind: String,
    #[serde(default = "default_category")]
    pub category: String,
    #[serde(default)]
    pub description: String,
    pub download_url: String,
    #[serde(default)]
    pub sha256: Option<String>,
    #[serde(default)]
    pub size_bytes: Option<u64>,
    #[serde(default)]
    pub min_app_version: Option<String>,
    #[serde(default)]
    pub permissions: Vec<String>,
    #[serde(default)]
    pub keywords: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteRegistryCatalog {
    pub name: String,
    pub source_url: String,
    #[serde(default)]
    pub updated_at: Option<String>,
    pub plugins: Vec<RemoteCatalogItem>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginEntryBundle {
    pub id: String,
    pub kind: String,
    pub html: Option<String>,
    pub rules_json: Option<String>,
}

pub fn is_valid_plugin_id(id: &str) -> bool {
    let s = id.trim();
    if s.len() < 3 || s.len() > 64 {
        return false;
    }
    let bytes = s.as_bytes();
    if !bytes[0].is_ascii_lowercase() && !bytes[0].is_ascii_digit() {
        return false;
    }
    if s.contains("..") {
        return false;
    }
    s.chars()
        .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || matches!(c, '.' | '-' | '_'))
}

pub fn is_safe_relative_path(raw: &str) -> bool {
    let s = raw.trim().replace('\\', "/");
    if s.is_empty() || s.starts_with('/') || s.contains(':') || s.contains('\0') {
        return false;
    }
    let p = Path::new(&s);
    let mut has_normal = false;
    for comp in p.components() {
        match comp {
            Component::Normal(_) => has_normal = true,
            Component::CurDir => {}
            Component::ParentDir | Component::RootDir | Component::Prefix(_) => return false,
        }
    }
    has_normal
}

pub fn validate_manifest(m: &PluginManifest) -> Result<(), String> {
    if m.schema_version != 1 {
        return Err(format!("不支持的扩展 manifest 版本: {}（需要 1）", m.schema_version));
    }
    if !is_valid_plugin_id(&m.id) {
        return Err(format!("非法扩展 ID「{}」（仅允许小写字母/数字/./-/_，长度 3–64）", m.id));
    }
    if m.name.trim().is_empty() || m.name.len() > 80 {
        return Err("扩展名称不能为空且不超过 80 字符".to_string());
    }
    if m.version.trim().is_empty() || m.version.len() > 32 {
        return Err("扩展版本号无效".to_string());
    }
    if !matches!(m.kind.as_str(), "ui" | "rules") {
        return Err(format!("不支持的扩展类型「{}」（仅支持 ui / rules）", m.kind));
    }
    if !ALLOWED_CATEGORIES.contains(&m.category.as_str()) {
        return Err(format!("不支持的分类「{}」", m.category));
    }
    if !is_safe_relative_path(&m.entry) {
        return Err(format!("非法的入口文件路径「{}」", m.entry));
    }
    for perm in &m.permissions {
        if !ALLOWED_PERMISSIONS.contains(&perm.as_str()) {
            return Err(format!("扩展声明了未知权限「{}」", perm));
        }
    }
    Ok(())
}

fn state_file_path(root: &Path) -> PathBuf {
    root.join("registry_state.json")
}

fn load_state(root: &Path) -> PluginRegistryState {
    let p = state_file_path(root);
    fs::read_to_string(&p)
        .ok()
        .and_then(|s| serde_json::from_str::<PluginRegistryState>(&s).ok())
        .unwrap_or_default()
}

fn save_state(root: &Path, state: &PluginRegistryState) -> Result<(), String> {
    fs::create_dir_all(root).map_err(|e| format!("创建扩展目录失败: {e}"))?;
    let p = state_file_path(root);
    let tmp = root.join(format!(".registry_state_{}.tmp", std::process::id()));
    let json = serde_json::to_string_pretty(state).map_err(|e| format!("序列化扩展状态失败: {e}"))?;
    fs::write(&tmp, json.as_bytes()).map_err(|e| format!("写入扩展状态失败: {e}"))?;
    if fs::rename(&tmp, &p).is_err() {
        fs::write(&p, json.as_bytes()).map_err(|e| format!("更新扩展状态失败: {e}"))?;
        let _ = fs::remove_file(&tmp);
    }
    Ok(())
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

fn dir_size_bytes(dir: &Path) -> u64 {
    let mut total = 0u64;
    let Ok(rd) = fs::read_dir(dir) else {
        return 0;
    };
    for entry in rd.flatten() {
        let p = entry.path();
        if p.is_dir() {
            total = total.saturating_add(dir_size_bytes(&p));
        } else if let Ok(m) = entry.metadata() {
            total = total.saturating_add(m.len());
        }
    }
    total
}

fn read_manifest_from_dir(dir: &Path) -> Result<PluginManifest, String> {
    let mp = dir.join("manifest.json");
    if !mp.is_file() {
        return Err("目录中缺少 manifest.json".to_string());
    }
    let raw = fs::read_to_string(&mp).map_err(|e| format!("读取 manifest.json 失败: {e}"))?;
    let manifest: PluginManifest =
        serde_json::from_str(&raw).map_err(|e| format!("解析 manifest.json 失败: {e}"))?;
    validate_manifest(&manifest)?;
    let entry_path = dir.join(&manifest.entry);
    if !entry_path.is_file() {
        return Err(format!("扩展入口文件不存在: {}", manifest.entry));
    }
    Ok(manifest)
}

/// Lists all installed extensions (reloading live manifests for `dev_dir` plugins).
pub fn native_plugins_list() -> Result<Vec<InstalledPlugin>, String> {
    let root = resolve_plugins_dir()?;
    let mut state = load_state(&root);
    let mut changed = false;

    state.plugins.retain(|p| Path::new(&p.install_dir).is_dir());
    for item in &mut state.plugins {
        if item.source == "dev_dir" {
            if let Ok(fresh) = read_manifest_from_dir(Path::new(&item.install_dir)) {
                item.manifest = fresh;
                changed = true;
            }
        }
    }
    if changed {
        let _ = save_state(&root, &state);
    }
    Ok(state.plugins)
}

/// Installs a `.nppkg` (ZIP archive) from raw bytes after strict Zip-Slip, size, SHA-256, and manifest checks.
pub fn install_nppkg_bytes_in_root(
    root: &Path,
    zip_bytes: &[u8],
    source_label: &str,
    expected_sha256: Option<&str>,
) -> Result<InstalledPlugin, String> {
    if zip_bytes.is_empty() || zip_bytes.len() > MAX_PACKAGE_BYTES {
        return Err("扩展包体积无效或超过 32 MB 限制".to_string());
    }
    let actual_sha = hex::encode(Sha256::digest(zip_bytes));
    if let Some(exp) = expected_sha256.map(str::trim).filter(|s| !s.is_empty()) {
        if !actual_sha.eq_ignore_ascii_case(exp) {
            return Err(format!(
                "扩展包 SHA-256 校验失败（期望 {}…，实际 {}…）",
                &exp[..exp.len().min(12)],
                &actual_sha[..12]
            ));
        }
    }

    let cursor = Cursor::new(zip_bytes);
    let mut archive = zip::ZipArchive::new(cursor).map_err(|e| format!("扩展包不是合法的 .nppkg (ZIP) 文件: {e}"))?;
    if archive.is_empty() || archive.len() > MAX_PACKAGE_FILES {
        return Err(format!("扩展包文件数量异常（{}，上限 {}）", archive.len(), MAX_PACKAGE_FILES));
    }

    // Detect optional single top-level wrapper folder (e.g. `my-plugin/manifest.json`)
    let mut strip_prefix: Option<String> = None;
    let mut has_root_manifest = false;
    for i in 0..archive.len() {
        let entry = archive.by_index(i).map_err(|e| format!("读取压缩条目失败: {e}"))?;
        let name = entry.name().replace('\\', "/");
        if name == "manifest.json" {
            has_root_manifest = true;
            break;
        }
    }
    if !has_root_manifest {
        for i in 0..archive.len() {
            let entry = archive.by_index(i).map_err(|e| format!("读取压缩条目失败: {e}"))?;
            let name = entry.name().replace('\\', "/");
            if let Some(prefix) = name.strip_suffix("/manifest.json") {
                if !prefix.contains('/') && is_safe_relative_path(prefix) {
                    strip_prefix = Some(format!("{prefix}/"));
                    break;
                }
            }
        }
    }

    fs::create_dir_all(root).map_err(|e| format!("创建扩展目录失败: {e}"))?;
    let stage = root.join(format!(".stage_{}_{}", std::process::id(), now_ms()));
    let _ = fs::remove_dir_all(&stage);
    fs::create_dir_all(&stage).map_err(|e| format!("创建解压临时目录失败: {e}"))?;

    let mut total_written = 0u64;
    let mut extract_err: Option<String> = None;

    for i in 0..archive.len() {
        let mut entry = match archive.by_index(i) {
            Ok(e) => e,
            Err(e) => {
                extract_err = Some(format!("读取压缩条目失败: {e}"));
                break;
            }
        };
        if entry.is_symlink() {
            extract_err = Some("安全拦截：扩展包禁止包含符号链接".to_string());
            break;
        }
        let raw_name = entry.name().replace('\\', "/");
        let rel = if let Some(ref pref) = strip_prefix {
            match raw_name.strip_prefix(pref) {
                Some(r) => r.to_string(),
                None => continue,
            }
        } else {
            raw_name
        };
        let rel_trimmed = rel.trim_end_matches('/');
        if rel_trimmed.is_empty() || rel_trimmed.starts_with("__MACOSX") {
            continue;
        }
        if !is_safe_relative_path(rel_trimmed) {
            extract_err = Some(format!("安全拦截：检测到越界路径「{rel}」"));
            break;
        }
        let out_path = stage.join(rel_trimmed);
        if entry.is_dir() {
            if let Err(e) = fs::create_dir_all(&out_path) {
                extract_err = Some(format!("创建子目录失败: {e}"));
                break;
            }
            continue;
        }
        if let Some(parent) = out_path.parent() {
            if let Err(e) = fs::create_dir_all(parent) {
                extract_err = Some(format!("创建父目录失败: {e}"));
                break;
            }
        }
        let mut out_file = match File::create(&out_path) {
            Ok(f) => f,
            Err(e) => {
                extract_err = Some(format!("写出文件失败: {e}"));
                break;
            }
        };
        let mut buf = [0u8; 32 * 1024];
        loop {
            match entry.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => {
                    total_written = total_written.saturating_add(n as u64);
                    if total_written > MAX_UNCOMPRESSED_BYTES {
                        extract_err = Some("安全拦截：扩展包解压后超过 64 MB 限制".to_string());
                        break;
                    }
                    if let Err(e) = out_file.write_all(&buf[..n]) {
                        extract_err = Some(format!("写入文件失败: {e}"));
                        break;
                    }
                }
                Err(e) => {
                    extract_err = Some(format!("解压条目读取失败: {e}"));
                    break;
                }
            }
        }
        if extract_err.is_some() {
            break;
        }
    }

    if let Some(err) = extract_err {
        let _ = fs::remove_dir_all(&stage);
        return Err(err);
    }

    let manifest = match read_manifest_from_dir(&stage) {
        Ok(m) => m,
        Err(e) => {
            let _ = fs::remove_dir_all(&stage);
            return Err(e);
        }
    };

    let target_dir = root.join(&manifest.id);
    if target_dir.exists() {
        let _ = fs::remove_dir_all(&target_dir);
    }
    if let Err(e) = fs::rename(&stage, &target_dir) {
        let _ = fs::remove_dir_all(&stage);
        return Err(format!("安装扩展目录失败: {e}"));
    }

    let record = InstalledPlugin {
        manifest,
        enabled: true,
        source: source_label.to_string(),
        install_dir: target_dir.to_string_lossy().to_string(),
        installed_at_ms: now_ms(),
        sha256_hex: Some(actual_sha),
        size_bytes: total_written,
    };

    let mut state = load_state(root);
    state.plugins.retain(|p| p.manifest.id != record.manifest.id);
    state.plugins.push(record.clone());
    save_state(root, &state)?;
    Ok(record)
}

pub fn native_plugins_install_base64(
    content_base64: String,
    source_label: Option<String>,
) -> Result<InstalledPlugin, String> {
    let bytes = base64::engine::general_purpose::STANDARD
        .decode(content_base64.trim())
        .map_err(|e| format!("Base64 解码扩展包失败: {e}"))?;
    let root = resolve_plugins_dir()?;
    install_nppkg_bytes_in_root(
        &root,
        &bytes,
        source_label.as_deref().unwrap_or("local_pkg"),
        None,
    )
}

pub fn native_plugins_install_file(path: String) -> Result<InstalledPlugin, String> {
    let pb = PathBuf::from(path.trim());
    if !pb.is_file() {
        return Err("指定的 .nppkg 扩展包不存在".to_string());
    }
    let meta = fs::metadata(&pb).map_err(|e| format!("读取扩展包大小失败: {e}"))?;
    if meta.len() as usize > MAX_PACKAGE_BYTES {
        return Err("扩展包体积超过 32 MB 限制".to_string());
    }
    let bytes = fs::read(&pb).map_err(|e| format!("读取扩展包失败: {e}"))?;
    let root = resolve_plugins_dir()?;
    install_nppkg_bytes_in_root(&root, &bytes, "local_pkg", None)
}

pub fn native_plugins_add_dev_dir(dir_or_manifest_path: String) -> Result<InstalledPlugin, String> {
    let raw = PathBuf::from(dir_or_manifest_path.trim());
    let dir = if raw.is_file()
        && raw
            .file_name()
            .and_then(|s| s.to_str())
            .is_some_and(|n| n.eq_ignore_ascii_case("manifest.json"))
    {
        raw.parent()
            .map(Path::to_path_buf)
            .ok_or_else(|| "无法定位 manifest.json 所在目录".to_string())?
    } else {
        raw
    };
    if !dir.is_dir() {
        return Err("指定的开发插件目录不存在".to_string());
    }
    let canonical = dir.canonicalize().unwrap_or(dir);
    let manifest = read_manifest_from_dir(&canonical)?;
    let size = dir_size_bytes(&canonical);

    let root = resolve_plugins_dir()?;
    let record = InstalledPlugin {
        manifest,
        enabled: true,
        source: "dev_dir".to_string(),
        install_dir: canonical.to_string_lossy().to_string(),
        installed_at_ms: now_ms(),
        sha256_hex: None,
        size_bytes: size,
    };
    let mut state = load_state(&root);
    state.plugins.retain(|p| p.manifest.id != record.manifest.id);
    state.plugins.push(record.clone());
    save_state(&root, &state)?;
    Ok(record)
}

pub fn native_plugins_set_enabled(id: String, enabled: bool) -> Result<Vec<InstalledPlugin>, String> {
    let root = resolve_plugins_dir()?;
    let mut state = load_state(&root);
    let mut found = false;
    for item in &mut state.plugins {
        if item.manifest.id == id {
            item.enabled = enabled;
            found = true;
            break;
        }
    }
    if !found {
        return Err(format!("未找到已安装的扩展: {id}"));
    }
    save_state(&root, &state)?;
    Ok(state.plugins)
}

pub fn native_plugins_uninstall(id: String) -> Result<Vec<InstalledPlugin>, String> {
    if !is_valid_plugin_id(&id) {
        return Err("非法扩展 ID".to_string());
    }
    let root = resolve_plugins_dir()?;
    let mut state = load_state(&root);
    let mut removed_item: Option<InstalledPlugin> = None;
    state.plugins.retain(|p| {
        if p.manifest.id == id {
            removed_item = Some(p.clone());
            false
        } else {
            true
        }
    });
    if let Some(item) = removed_item {
        // Never delete a user's external `dev_dir` source folder; only delete managed dirs under `plugins/`.
        if item.source != "dev_dir" {
            let managed = root.join(&id);
            if managed.is_dir() {
                let _ = fs::remove_dir_all(&managed);
            }
        }
    }
    save_state(&root, &state)?;
    Ok(state.plugins)
}

pub fn native_plugins_open_dir() -> Result<String, String> {
    let dir = resolve_plugins_dir()?;
    #[cfg(target_os = "windows")]
    let _ = std::process::Command::new("explorer.exe").arg(&dir).spawn();
    #[cfg(target_os = "macos")]
    let _ = std::process::Command::new("/usr/bin/open").arg(&dir).spawn();
    #[cfg(target_os = "linux")]
    let _ = std::process::Command::new("xdg-open").arg(&dir).spawn();
    Ok(dir.display().to_string())
}

fn resolve_inside_plugin_root(plugin_root: &Path, rel_path: &str) -> Option<PathBuf> {
    if !is_safe_relative_path(rel_path) {
        return None;
    }
    let root_canon = plugin_root.canonicalize().ok()?;
    let target = plugin_root.join(rel_path).canonicalize().ok()?;
    if target.starts_with(&root_canon) && target.is_file() {
        Some(target)
    } else {
        None
    }
}

/// Inlines local relative `<link rel="stylesheet" href="...">` and `<script src="...">` inside a plugin's
/// entry HTML so sandboxed `<iframe sandbox="allow-scripts" srcdoc=...>` works across all platforms.
fn inline_local_assets(html: &str, entry_dir: &Path, plugin_root: &Path) -> String {
    let css_re = Regex::new(
        r#"(?is)<link\b[^>]*rel\s*=\s*["']stylesheet["'][^>]*href\s*=\s*["']([^"']+)["'][^>]*/?>"#,
    )
    .ok();
    let mut out = if let Some(re) = css_re {
        re.replace_all(html, |caps: &regex::Captures| {
            let href = caps.get(1).map(|m| m.as_str().trim()).unwrap_or("");
            if href.starts_with("http://") || href.starts_with("https://") || href.starts_with("data:") {
                return caps[0].to_string();
            }
            let rel_clean = href.trim_start_matches("./");
            let candidate = entry_dir.join(rel_clean);
            let root_canon = plugin_root.canonicalize().ok();
            let cand_canon = candidate.canonicalize().ok();
            if let (Some(rc), Some(cc)) = (root_canon, cand_canon) {
                if cc.starts_with(&rc) && cc.is_file() {
                    if let Ok(css_txt) = fs::read_to_string(&cc) {
                        return format!("<style>\n{css_txt}\n</style>");
                    }
                }
            }
            caps[0].to_string()
        })
        .to_string()
    } else {
        html.to_string()
    };

    let js_re = Regex::new(r#"(?is)<script\b([^>]*)src\s*=\s*["']([^"']+)["']([^>]*)>\s*</script>"#).ok();
    if let Some(re) = js_re {
        out = re
            .replace_all(&out, |caps: &regex::Captures| {
                let before = caps.get(1).map(|m| m.as_str()).unwrap_or("");
                let src = caps.get(2).map(|m| m.as_str().trim()).unwrap_or("");
                let after = caps.get(3).map(|m| m.as_str()).unwrap_or("");
                if src.starts_with("http://") || src.starts_with("https://") || src.starts_with("data:") {
                    return caps[0].to_string();
                }
                let rel_clean = src.trim_start_matches("./");
                let candidate = entry_dir.join(rel_clean);
                let root_canon = plugin_root.canonicalize().ok();
                let cand_canon = candidate.canonicalize().ok();
                if let (Some(rc), Some(cc)) = (root_canon, cand_canon) {
                    if cc.starts_with(&rc) && cc.is_file() {
                        if let Ok(js_txt) = fs::read_to_string(&cc) {
                            let is_module = before.to_ascii_lowercase().contains("module")
                                || after.to_ascii_lowercase().contains("module");
                            let tag_attr = if is_module { " type=\"module\"" } else { "" };
                            let safe_js = js_txt.replace("</script>", "<\\/script>");
                            return format!("<script{tag_attr}>\n{safe_js}\n</script>");
                        }
                    }
                }
                caps[0].to_string()
            })
            .to_string();
    }
    out
}

pub fn native_plugins_read_entry(id: String) -> Result<PluginEntryBundle, String> {
    let root = resolve_plugins_dir()?;
    let state = load_state(&root);
    let item = state
        .plugins
        .into_iter()
        .find(|p| p.manifest.id == id)
        .ok_or_else(|| format!("未找到已安装的扩展: {id}"))?;
    if !item.enabled {
        return Err("该扩展当前已停用，请先在扩展中心启用".to_string());
    }
    let plugin_root = PathBuf::from(&item.install_dir);
    let manifest = if item.source == "dev_dir" {
        read_manifest_from_dir(&plugin_root)?
    } else {
        item.manifest
    };
    let entry_path = resolve_inside_plugin_root(&plugin_root, &manifest.entry)
        .ok_or_else(|| format!("无法读取扩展入口文件: {}", manifest.entry))?;
    let meta = fs::metadata(&entry_path).map_err(|e| format!("读取入口文件大小失败: {e}"))?;
    if meta.len() as usize > MAX_ENTRY_HTML_BYTES {
        return Err("扩展入口文件超过 8 MB 限制".to_string());
    }
    let raw = fs::read_to_string(&entry_path).map_err(|e| format!("读取扩展入口内容失败: {e}"))?;
    if manifest.kind == "rules" {
        Ok(PluginEntryBundle {
            id: manifest.id,
            kind: manifest.kind,
            html: None,
            rules_json: Some(raw),
        })
    } else {
        let entry_dir = entry_path.parent().unwrap_or(&plugin_root);
        let bundled = inline_local_assets(&raw, entry_dir, &plugin_root);
        Ok(PluginEntryBundle {
            id: manifest.id,
            kind: manifest.kind,
            html: Some(bundled),
            rules_json: None,
        })
    }
}

/// Loads all installed and enabled declarative `rules` plugins (`(plugin_id, plugin_name, rules_json)`)
/// so both GUI and `netpulse-cli lint` evaluate the exact same custom compliance rules.
pub fn load_enabled_rules_bundles() -> Vec<(String, String, String)> {
    let Ok(list) = native_plugins_list() else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in list {
        if !item.enabled || item.manifest.kind != "rules" {
            continue;
        }
        if let Ok(bundle) = native_plugins_read_entry(item.manifest.id.clone()) {
            if let Some(json) = bundle.rules_json {
                out.push((item.manifest.id, item.manifest.name, json));
            }
        }
    }
    out
}

fn plugin_storage_path(plugin_id: &str) -> Result<PathBuf, String> {
    if !is_valid_plugin_id(plugin_id) {
        return Err("非法扩展 ID".to_string());
    }
    let root = resolve_plugins_dir()?;
    let dir = root.join("_storage");
    fs::create_dir_all(&dir).map_err(|e| format!("创建扩展存储目录失败: {e}"))?;
    Ok(dir.join(format!("{plugin_id}.json")))
}

fn load_plugin_kv(plugin_id: &str) -> Result<HashMap<String, serde_json::Value>, String> {
    let p = plugin_storage_path(plugin_id)?;
    if !p.is_file() {
        return Ok(HashMap::new());
    }
    let raw = fs::read_to_string(&p).map_err(|e| format!("读取扩展存储失败: {e}"))?;
    Ok(serde_json::from_str(&raw).unwrap_or_default())
}

fn save_plugin_kv(plugin_id: &str, map: &HashMap<String, serde_json::Value>) -> Result<(), String> {
    let p = plugin_storage_path(plugin_id)?;
    let json = serde_json::to_string_pretty(map).map_err(|e| format!("序列化扩展存储失败: {e}"))?;
    if json.len() > MAX_PLUGIN_STORAGE_BYTES {
        return Err("单个扩展本地存储超过 2 MB 上限".to_string());
    }
    fs::write(&p, json.as_bytes()).map_err(|e| format!("保存扩展存储失败: {e}"))
}

pub fn native_plugins_storage_get(
    plugin_id: String,
    key: String,
) -> Result<Option<serde_json::Value>, String> {
    let map = load_plugin_kv(&plugin_id)?;
    Ok(map.get(&key).cloned())
}

pub fn native_plugins_storage_set(
    plugin_id: String,
    key: String,
    value: serde_json::Value,
) -> Result<(), String> {
    if key.trim().is_empty() || key.len() > 128 {
        return Err("存储键名无效".to_string());
    }
    let mut map = load_plugin_kv(&plugin_id)?;
    map.insert(key, value);
    save_plugin_kv(&plugin_id, &map)
}

pub fn native_plugins_storage_delete(plugin_id: String, key: String) -> Result<(), String> {
    let mut map = load_plugin_kv(&plugin_id)?;
    map.remove(&key);
    save_plugin_kv(&plugin_id, &map)
}

/// Fetches a remote static `registry.json` catalog (official GitHub or custom enterprise source).
pub async fn native_plugins_fetch_registry(
    registry_url: String,
    proxy_mode: Option<String>,
    proxy_url: Option<String>,
) -> Result<RemoteRegistryCatalog, String> {
    let url = registry_url.trim();
    let parsed = reqwest::Url::parse(url).map_err(|_| "扩展源 URL 无效".to_string())?;
    if !matches!(parsed.scheme(), "https" | "http") {
        return Err("扩展源仅支持 http:// 或 https:// 协议".to_string());
    }
    let (client, _) = build_configured_client(
        proxy_mode.as_deref().unwrap_or("system"),
        proxy_url.as_deref(),
        Duration::from_secs(20),
        false,
        true,
    )
    .await?;
    let resp = client
        .get(url)
        .header("Accept", "application/json")
        .send()
        .await
        .map_err(|e| format!("拉取扩展源失败: {e}"))?;
    if !resp.status().is_success() {
        return Err(format!("扩展源返回 HTTP {}", resp.status().as_u16()));
    }
    let mut catalog: RemoteRegistryCatalog = resp
        .json()
        .await
        .map_err(|e| format!("解析扩展源 JSON 失败: {e}"))?;
    if catalog.source_url.trim().is_empty() {
        catalog.source_url = url.to_string();
    }
    Ok(catalog)
}

/// Downloads a `.nppkg` package from a remote registry URL, verifies SHA-256 (when provided), and installs it.
pub async fn native_plugins_install_from_url(
    download_url: String,
    expected_sha256: Option<String>,
    proxy_mode: Option<String>,
    proxy_url: Option<String>,
    mirror_prefix: Option<String>,
) -> Result<InstalledPlugin, String> {
    let raw_url = download_url.trim();
    let parsed = reqwest::Url::parse(raw_url).map_err(|_| "扩展包下载地址无效".to_string())?;
    if !matches!(parsed.scheme(), "https" | "http") {
        return Err("扩展包仅支持 http:// 或 https:// 下载".to_string());
    }
    let mirror = mirror_prefix.unwrap_or_default();
    let final_url = if !mirror.trim().is_empty() && raw_url.starts_with("https://github.com/") {
        if !is_valid_mirror_prefix(&mirror) {
            return Err("自定义镜像前缀无效（需为 https:// 且不含凭据）".to_string());
        }
        let m = mirror.trim();
        if m.contains("{url}") {
            m.replace("{url}", raw_url)
        } else if m.ends_with('/') {
            format!("{m}{raw_url}")
        } else {
            format!("{m}/{raw_url}")
        }
    } else {
        raw_url.to_string()
    };

    let (client, _) = build_configured_client(
        proxy_mode.as_deref().unwrap_or("system"),
        proxy_url.as_deref(),
        Duration::from_secs(60),
        false,
        true,
    )
    .await?;
    let resp = client
        .get(&final_url)
        .send()
        .await
        .map_err(|e| format!("下载扩展包失败: {e}"))?;
    if !resp.status().is_success() {
        return Err(format!("下载扩展包返回 HTTP {}", resp.status().as_u16()));
    }
    let bytes = resp
        .bytes()
        .await
        .map_err(|e| format!("读取扩展包响应流失败: {e}"))?;
    if bytes.len() > MAX_PACKAGE_BYTES {
        return Err("扩展包超过 32 MB 体积限制".to_string());
    }
    let root = resolve_plugins_dir()?;
    install_nppkg_bytes_in_root(&root, &bytes, "market", expected_sha256.as_deref())
}

#[cfg(test)]
mod tests {
    use super::*;
    use zip::write::SimpleFileOptions;

    fn build_test_zip(files: &[(&str, &str)]) -> Vec<u8> {
        let mut buf = Cursor::new(Vec::new());
        {
            let mut zw = zip::ZipWriter::new(&mut buf);
            let opts = SimpleFileOptions::default();
            for (name, body) in files {
                zw.start_file(*name, opts).unwrap();
                zw.write_all(body.as_bytes()).unwrap();
            }
            zw.finish().unwrap();
        }
        buf.into_inner()
    }

    #[test]
    fn validates_manifest_blocks_zip_slip_and_installs_clean_nppkg() {
        assert!(is_valid_plugin_id("com.netpulse.text-editor"));
        assert!(!is_valid_plugin_id("../evil"));
        assert!(!is_valid_plugin_id("UPPER"));
        assert!(is_safe_relative_path("dist/index.html"));
        assert!(!is_safe_relative_path("../escape.js"));
        assert!(!is_safe_relative_path("/etc/passwd"));

        let tmp = std::env::temp_dir().join(format!("np_plugin_test_{}", now_ms()));
        let _ = fs::remove_dir_all(&tmp);
        fs::create_dir_all(&tmp).unwrap();

        // 1. Zip-Slip attack must be rejected
        let evil_zip = build_test_zip(&[
            (
                "manifest.json",
                r#"{"schemaVersion":1,"id":"com.evil.pkg","name":"Evil","version":"1.0.0","kind":"ui","category":"ops","entry":"index.html","permissions":[]}"#,
            ),
            ("../pwn.txt", "boom"),
        ]);
        let err = install_nppkg_bytes_in_root(&tmp, &evil_zip, "local_pkg", None).unwrap_err();
        assert!(err.contains("越界路径"));

        // 2. Valid wrapped .nppkg installs cleanly and inlines relative CSS/JS assets
        let manifest = r#"{
            "schemaVersion": 1,
            "id": "com.example.demo-widget",
            "name": "示例网工插件",
            "shortTitle": "示例插件",
            "version": "1.2.0",
            "kind": "ui",
            "category": "diag",
            "description": "测试沙盒扩展",
            "entry": "index.html",
            "permissions": ["net:ping", "storage:plugin"]
        }"#;
        let html = r#"<!doctype html><html><head><link rel="stylesheet" href="./app.css"></head><body><script src="./app.js"></script></body></html>"#;
        let good_zip = build_test_zip(&[
            ("demo-widget/manifest.json", manifest),
            ("demo-widget/index.html", html),
            ("demo-widget/app.css", "body { color: var(--ink); }"),
            ("demo-widget/app.js", "console.log('hello');"),
        ]);
        let expected_sha = hex::encode(Sha256::digest(&good_zip));

        let installed =
            install_nppkg_bytes_in_root(&tmp, &good_zip, "market", Some(&expected_sha)).unwrap();
        assert_eq!(installed.manifest.id, "com.example.demo-widget");
        assert!(installed.enabled);

        let install_dir = PathBuf::from(&installed.install_dir);
        let entry_raw = fs::read_to_string(install_dir.join("index.html")).unwrap();
        let bundled = inline_local_assets(&entry_raw, &install_dir, &install_dir);
        assert!(bundled.contains("<style>\nbody { color: var(--ink); }\n</style>"));
        assert!(bundled.contains("<script>\nconsole.log('hello');\n</script>"));

        let _ = fs::remove_dir_all(&tmp);
    }
}

//! Local encrypted credential vault powered by Argon2id + AES-256-GCM (ring).
//! Secrets are encrypted at rest in a single `.npv` JSON envelope and only held in RAM while
//! unlocked, with automatic idle locking and atomic re-encryption on master password rotation.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use argon2::{Algorithm, Argon2, Params, Version};
use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use ring::aead::{Aad, LessSafeKey, Nonce, UnboundKey, AES_256_GCM};
use ring::rand::{SecureRandom, SystemRandom};
use serde::{Deserialize, Serialize};

const VAULT_AAD: &[u8] = b"netpulse-vault-v1";
const ARGON2_M_COST_KIB: u32 = 19_456;
const ARGON2_T_COST: u32 = 2;
const ARGON2_P_COST: u32 = 1;
const MIN_PASSWORD_LEN: usize = 6;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct VaultEntry {
    pub id: String,
    pub title: String,
    /// ssh | telnet | snmpv3 | webhook | api | generic
    pub kind: String,
    #[serde(default)]
    pub host: String,
    #[serde(default)]
    pub port: Option<u16>,
    #[serde(default)]
    pub username: String,
    #[serde(default)]
    pub secret: String,
    #[serde(default)]
    pub secondary_secret: Option<String>,
    #[serde(default)]
    pub private_key_pem: Option<String>,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub notes: String,
    #[serde(default)]
    pub updated_at: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VaultEntrySummary {
    pub id: String,
    pub title: String,
    pub kind: String,
    pub host: String,
    pub port: Option<u16>,
    pub username: String,
    pub has_secret: bool,
    pub has_secondary_secret: bool,
    pub has_private_key: bool,
    pub tags: Vec<String>,
    pub notes: String,
    pub updated_at: String,
}

impl From<&VaultEntry> for VaultEntrySummary {
    fn from(e: &VaultEntry) -> Self {
        Self {
            id: e.id.clone(),
            title: e.title.clone(),
            kind: e.kind.clone(),
            host: e.host.clone(),
            port: e.port,
            username: e.username.clone(),
            has_secret: !e.secret.is_empty(),
            has_secondary_secret: e
                .secondary_secret
                .as_deref()
                .is_some_and(|s| !s.is_empty()),
            has_private_key: e
                .private_key_pem
                .as_deref()
                .is_some_and(|s| !s.trim().is_empty()),
            tags: e.tags.clone(),
            notes: e.notes.clone(),
            updated_at: e.updated_at.clone(),
        }
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VaultStatus {
    pub initialized: bool,
    pub unlocked: bool,
    pub entry_count: usize,
    pub auto_lock_mins: u32,
    pub remaining_idle_secs: Option<u64>,
    pub vault_path: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct VaultPayload {
    auto_lock_mins: u32,
    entries: Vec<VaultEntry>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct VaultEnvelope {
    version: u8,
    kdf: String,
    m_cost_kib: u32,
    t_cost: u32,
    p_cost: u32,
    salt_b64: String,
    nonce_b64: String,
    ciphertext_b64: String,
    updated_at_ms: u64,
}

struct UnlockedSession {
    key: [u8; 32],
    salt: [u8; 16],
    payload: VaultPayload,
    last_activity: Instant,
}

impl Drop for UnlockedSession {
    fn drop(&mut self) {
        self.wipe();
    }
}

impl UnlockedSession {
    fn wipe(&mut self) {
        self.key.fill(0);
        self.salt.fill(0);
        self.payload.entries.clear();
    }
}

struct VaultRuntime {
    session: Option<UnlockedSession>,
    last_known_auto_lock: u32,
}

fn runtime() -> &'static Mutex<VaultRuntime> {
    static RT: OnceLock<Mutex<VaultRuntime>> = OnceLock::new();
    RT.get_or_init(|| {
        Mutex::new(VaultRuntime {
            session: None,
            last_known_auto_lock: 15,
        })
    })
}

pub fn resolve_vault_path() -> PathBuf {
    #[cfg(target_os = "windows")]
    let base = std::env::var_os("LOCALAPPDATA")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir)
        .join("NetPulse");
    #[cfg(not(target_os = "windows"))]
    let base = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir)
        .join(".netpulse");
    base.join("vault.npv")
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

fn random_bytes<const N: usize>() -> Result<[u8; N], String> {
    let rng = SystemRandom::new();
    let mut out = [0u8; N];
    rng.fill(&mut out)
        .map_err(|_| "系统安全随机数生成失败".to_string())?;
    Ok(out)
}

fn derive_key(
    password: &str,
    salt: &[u8],
    m_cost: u32,
    t_cost: u32,
    p_cost: u32,
) -> Result<[u8; 32], String> {
    let params = Params::new(m_cost, t_cost, p_cost, Some(32))
        .map_err(|e| format!("Argon2id 参数无效：{e}"))?;
    let argon2 = Argon2::new(Algorithm::Argon2id, Version::V0x13, params);
    let mut key = [0u8; 32];
    argon2
        .hash_password_into(password.as_bytes(), salt, &mut key)
        .map_err(|e| format!("密钥派生失败：{e}"))?;
    Ok(key)
}

fn encrypt_payload(
    key: &[u8; 32],
    salt: &[u8; 16],
    payload: &VaultPayload,
) -> Result<VaultEnvelope, String> {
    let mut plaintext =
        serde_json::to_vec(payload).map_err(|e| format!("序列化凭据库失败：{e}"))?;
    let nonce_bytes = random_bytes::<12>()?;
    let unbound = UnboundKey::new(&AES_256_GCM, key).map_err(|_| "初始化 AES-256-GCM 失败")?;
    let aead_key = LessSafeKey::new(unbound);
    let nonce = Nonce::assume_unique_for_key(nonce_bytes);
    aead_key
        .seal_in_place_append_tag(nonce, Aad::from(VAULT_AAD), &mut plaintext)
        .map_err(|_| "AES-256-GCM 加密失败".to_string())?;

    Ok(VaultEnvelope {
        version: 1,
        kdf: "argon2id".to_string(),
        m_cost_kib: ARGON2_M_COST_KIB,
        t_cost: ARGON2_T_COST,
        p_cost: ARGON2_P_COST,
        salt_b64: B64.encode(salt),
        nonce_b64: B64.encode(nonce_bytes),
        ciphertext_b64: B64.encode(&plaintext),
        updated_at_ms: now_ms(),
    })
}

fn decrypt_envelope(
    envelope: &VaultEnvelope,
    password: &str,
) -> Result<([u8; 32], [u8; 16], VaultPayload), String> {
    if envelope.version != 1 || envelope.kdf != "argon2id" {
        return Err("不支持的凭据库版本或加密格式".to_string());
    }
    let salt_vec = B64
        .decode(&envelope.salt_b64)
        .map_err(|_| "凭据库 Salt 损坏".to_string())?;
    let salt: [u8; 16] = salt_vec
        .try_into()
        .map_err(|_| "凭据库 Salt 长度无效".to_string())?;
    let nonce_vec = B64
        .decode(&envelope.nonce_b64)
        .map_err(|_| "凭据库 Nonce 损坏".to_string())?;
    let nonce_arr: [u8; 12] = nonce_vec
        .try_into()
        .map_err(|_| "凭据库 Nonce 长度无效".to_string())?;
    let mut ciphertext = B64
        .decode(&envelope.ciphertext_b64)
        .map_err(|_| "凭据库密文损坏".to_string())?;

    let m_cost = envelope.m_cost_kib.clamp(4_096, 131_072);
    let t_cost = envelope.t_cost.clamp(1, 10);
    let p_cost = envelope.p_cost.clamp(1, 4);
    let key = derive_key(password, &salt, m_cost, t_cost, p_cost)?;

    let unbound = UnboundKey::new(&AES_256_GCM, &key).map_err(|_| "初始化 AES-256-GCM 失败")?;
    let aead_key = LessSafeKey::new(unbound);
    let nonce = Nonce::assume_unique_for_key(nonce_arr);
    let plain = aead_key
        .open_in_place(nonce, Aad::from(VAULT_AAD), &mut ciphertext)
        .map_err(|_| "主密码错误或凭据库已被篡改".to_string())?;

    let payload: VaultPayload =
        serde_json::from_slice(plain).map_err(|e| format!("凭据库数据结构解析失败：{e}"))?;
    Ok((key, salt, payload))
}

fn write_envelope_atomic(path: &Path, envelope: &VaultEnvelope) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| format!("创建凭据库目录失败：{e}"))?;
    }
    let json = serde_json::to_vec_pretty(envelope).map_err(|e| format!("编码凭据库失败：{e}"))?;
    let tmp = path.with_extension("npv.tmp");
    fs::write(&tmp, &json).map_err(|e| format!("写入凭据库临时文件失败：{e}"))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&tmp, fs::Permissions::from_mode(0o600));
    }
    if fs::rename(&tmp, path).is_err() {
        // Windows rename does not overwrite existing files atomically in std::fs::rename
        let bak = path.with_extension("npv.bak");
        let _ = fs::remove_file(&bak);
        if path.exists() {
            let _ = fs::rename(path, &bak);
        }
        if let Err(e) = fs::rename(&tmp, path) {
            if bak.exists() {
                let _ = fs::rename(&bak, path);
            }
            let _ = fs::remove_file(&tmp);
            return Err(format!("落盘替换凭据库失败：{e}"));
        }
        let _ = fs::remove_file(&bak);
    }
    Ok(())
}

fn check_auto_lock(rt: &mut VaultRuntime) {
    if let Some(ref sess) = rt.session {
        let mins = sess.payload.auto_lock_mins;
        if mins > 0 && sess.last_activity.elapsed() >= Duration::from_secs(mins as u64 * 60) {
            if let Some(mut old) = rt.session.take() {
                old.wipe();
            }
        }
    }
}

fn build_status(rt: &mut VaultRuntime, path: &Path) -> VaultStatus {
    check_auto_lock(rt);
    let initialized = path.is_file();
    match &rt.session {
        Some(sess) => {
            let remaining = if sess.payload.auto_lock_mins == 0 {
                None
            } else {
                let limit = sess.payload.auto_lock_mins as u64 * 60;
                Some(limit.saturating_sub(sess.last_activity.elapsed().as_secs()))
            };
            VaultStatus {
                initialized,
                unlocked: true,
                entry_count: sess.payload.entries.len(),
                auto_lock_mins: sess.payload.auto_lock_mins,
                remaining_idle_secs: remaining,
                vault_path: path.to_string_lossy().to_string(),
            }
        }
        None => VaultStatus {
            initialized,
            unlocked: false,
            entry_count: 0,
            auto_lock_mins: rt.last_known_auto_lock,
            remaining_idle_secs: None,
            vault_path: path.to_string_lossy().to_string(),
        },
    }
}

fn status_at(path: &Path) -> VaultStatus {
    let mut rt = runtime().lock().unwrap_or_else(|p| p.into_inner());
    build_status(&mut rt, path)
}

fn init_at(
    path: &Path,
    master_password: &str,
    auto_lock_mins: Option<u32>,
) -> Result<VaultStatus, String> {
    if path.is_file() {
        return Err("本地凭据保险箱已存在，请直接输入主密码解锁".to_string());
    }
    if master_password.chars().count() < MIN_PASSWORD_LEN {
        return Err(format!("主密码至少需要 {} 位字符", MIN_PASSWORD_LEN));
    }
    let lock_mins = auto_lock_mins.unwrap_or(15).min(240);
    let salt = random_bytes::<16>()?;
    let key = derive_key(
        master_password,
        &salt,
        ARGON2_M_COST_KIB,
        ARGON2_T_COST,
        ARGON2_P_COST,
    )?;
    let payload = VaultPayload {
        auto_lock_mins: lock_mins,
        entries: Vec::new(),
    };
    let envelope = encrypt_payload(&key, &salt, &payload)?;
    write_envelope_atomic(path, &envelope)?;

    let mut rt = runtime().lock().unwrap_or_else(|p| p.into_inner());
    rt.last_known_auto_lock = lock_mins;
    rt.session = Some(UnlockedSession {
        key,
        salt,
        payload,
        last_activity: Instant::now(),
    });
    Ok(build_status(&mut rt, path))
}

fn unlock_at(path: &Path, master_password: &str) -> Result<VaultStatus, String> {
    if !path.is_file() {
        return Err("尚未初始化本地凭据保险箱，请先创建主密码".to_string());
    }
    let raw = fs::read_to_string(path).map_err(|e| format!("读取凭据库文件失败：{e}"))?;
    let env: VaultEnvelope =
        serde_json::from_str(&raw).map_err(|e| format!("凭据库 JSON 格式损坏：{e}"))?;
    let (key, salt, payload) = decrypt_envelope(&env, master_password)?;

    let mut rt = runtime().lock().unwrap_or_else(|p| p.into_inner());
    rt.last_known_auto_lock = payload.auto_lock_mins;
    rt.session = Some(UnlockedSession {
        key,
        salt,
        payload,
        last_activity: Instant::now(),
    });
    Ok(build_status(&mut rt, path))
}

fn lock_at(path: &Path) -> VaultStatus {
    let mut rt = runtime().lock().unwrap_or_else(|p| p.into_inner());
    if let Some(mut old) = rt.session.take() {
        old.wipe();
    }
    build_status(&mut rt, path)
}

fn set_auto_lock_at(path: &Path, mins: u32) -> Result<VaultStatus, String> {
    let clamped = mins.min(240);
    let mut rt = runtime().lock().unwrap_or_else(|p| p.into_inner());
    check_auto_lock(&mut rt);
    let sess = rt
        .session
        .as_mut()
        .ok_or_else(|| "凭据保险箱已锁定，请先解锁".to_string())?;
    sess.payload.auto_lock_mins = clamped;
    sess.last_activity = Instant::now();
    let env = encrypt_payload(&sess.key, &sess.salt, &sess.payload)?;
    write_envelope_atomic(path, &env)?;
    rt.last_known_auto_lock = clamped;
    Ok(build_status(&mut rt, path))
}

fn list_entries_at() -> Result<Vec<VaultEntrySummary>, String> {
    let mut rt = runtime().lock().unwrap_or_else(|p| p.into_inner());
    check_auto_lock(&mut rt);
    let sess = rt
        .session
        .as_mut()
        .ok_or_else(|| "凭据保险箱已锁定，请先解锁".to_string())?;
    sess.last_activity = Instant::now();
    Ok(sess
        .payload
        .entries
        .iter()
        .map(VaultEntrySummary::from)
        .collect())
}

fn get_entry_at(id: &str) -> Result<VaultEntry, String> {
    let mut rt = runtime().lock().unwrap_or_else(|p| p.into_inner());
    check_auto_lock(&mut rt);
    let sess = rt
        .session
        .as_mut()
        .ok_or_else(|| "凭据保险箱已锁定，请先解锁".to_string())?;
    sess.last_activity = Instant::now();
    sess.payload
        .entries
        .iter()
        .find(|e| e.id == id)
        .cloned()
        .ok_or_else(|| "未找到对应的凭据条目".to_string())
}

fn upsert_entry_at(path: &Path, mut entry: VaultEntry) -> Result<VaultEntrySummary, String> {
    entry.title = entry.title.trim().to_string();
    if entry.title.is_empty() {
        return Err("凭据名称不能为空".to_string());
    }
    if entry.id.trim().is_empty() {
        let rand_id = random_bytes::<6>()?;
        entry.id = format!("v_{}", hex::encode(rand_id));
    }
    if entry.kind.trim().is_empty() {
        entry.kind = "ssh".to_string();
    }
    if entry.updated_at.trim().is_empty() {
        entry.updated_at = format!("{}", now_ms());
    }

    let mut rt = runtime().lock().unwrap_or_else(|p| p.into_inner());
    check_auto_lock(&mut rt);
    let sess = rt
        .session
        .as_mut()
        .ok_or_else(|| "凭据保险箱已锁定，请先解锁".to_string())?;
    sess.last_activity = Instant::now();

    let mut next_payload = sess.payload.clone();
    if let Some(pos) = next_payload.entries.iter().position(|e| e.id == entry.id) {
        next_payload.entries[pos] = entry.clone();
    } else {
        next_payload.entries.insert(0, entry.clone());
    }
    let env = encrypt_payload(&sess.key, &sess.salt, &next_payload)?;
    write_envelope_atomic(path, &env)?;
    sess.payload = next_payload;
    Ok(VaultEntrySummary::from(&entry))
}

fn delete_entry_at(path: &Path, id: &str) -> Result<VaultStatus, String> {
    let mut rt = runtime().lock().unwrap_or_else(|p| p.into_inner());
    check_auto_lock(&mut rt);
    let sess = rt
        .session
        .as_mut()
        .ok_or_else(|| "凭据保险箱已锁定，请先解锁".to_string())?;
    sess.last_activity = Instant::now();

    let mut next_payload = sess.payload.clone();
    let before = next_payload.entries.len();
    next_payload.entries.retain(|e| e.id != id);
    if next_payload.entries.len() == before {
        return Err("未找到待删除的凭据条目".to_string());
    }
    let env = encrypt_payload(&sess.key, &sess.salt, &next_payload)?;
    write_envelope_atomic(path, &env)?;
    sess.payload = next_payload;
    Ok(build_status(&mut rt, path))
}

fn change_password_at(
    path: &Path,
    old_password: &str,
    new_password: &str,
) -> Result<VaultStatus, String> {
    if new_password.chars().count() < MIN_PASSWORD_LEN {
        return Err(format!("新主密码至少需要 {} 位字符", MIN_PASSWORD_LEN));
    }
    let raw = fs::read_to_string(path).map_err(|e| format!("读取凭据库失败：{e}"))?;
    let cur_env: VaultEnvelope =
        serde_json::from_str(&raw).map_err(|e| format!("凭据库损坏：{e}"))?;
    // Verify old password against persisted ciphertext
    let (_old_key, _old_salt, payload) = decrypt_envelope(&cur_env, old_password)?;

    let new_salt = random_bytes::<16>()?;
    let new_key = derive_key(
        new_password,
        &new_salt,
        ARGON2_M_COST_KIB,
        ARGON2_T_COST,
        ARGON2_P_COST,
    )?;
    let new_env = encrypt_payload(&new_key, &new_salt, &payload)?;
    write_envelope_atomic(path, &new_env)?;

    let mut rt = runtime().lock().unwrap_or_else(|p| p.into_inner());
    rt.last_known_auto_lock = payload.auto_lock_mins;
    rt.session = Some(UnlockedSession {
        key: new_key,
        salt: new_salt,
        payload,
        last_activity: Instant::now(),
    });
    Ok(build_status(&mut rt, path))
}

fn export_encrypted_at(path: &Path) -> Result<String, String> {
    if !path.is_file() {
        return Err("尚未创建本地凭据保险箱".to_string());
    }
    fs::read_to_string(path).map_err(|e| format!("读取加密凭据包失败：{e}"))
}

fn import_encrypted_at(
    path: &Path,
    envelope_json: &str,
    import_password: &str,
    merge: bool,
) -> Result<VaultStatus, String> {
    let incoming_env: VaultEnvelope = serde_json::from_str(envelope_json.trim())
        .map_err(|e| format!("导入的 .npv 加密包 JSON 无效：{e}"))?;
    let (_inc_key, _inc_salt, inc_payload) = decrypt_envelope(&incoming_env, import_password)?;

    let mut rt = runtime().lock().unwrap_or_else(|p| p.into_inner());
    check_auto_lock(&mut rt);

    if let Some(sess) = rt.session.as_mut() {
        sess.last_activity = Instant::now();
        let mut next_payload = sess.payload.clone();
        if merge {
            for item in inc_payload.entries {
                if let Some(pos) = next_payload.entries.iter().position(|e| e.id == item.id) {
                    next_payload.entries[pos] = item;
                } else {
                    next_payload.entries.push(item);
                }
            }
        } else {
            next_payload.entries = inc_payload.entries;
        }
        let env = encrypt_payload(&sess.key, &sess.salt, &next_payload)?;
        write_envelope_atomic(path, &env)?;
        sess.payload = next_payload;
        return Ok(build_status(&mut rt, path));
    }

    // If vault is not initialized yet, directly adopt the verified envelope and unlock it
    if !path.is_file() {
        let new_salt = random_bytes::<16>()?;
        let new_key = derive_key(
            import_password,
            &new_salt,
            ARGON2_M_COST_KIB,
            ARGON2_T_COST,
            ARGON2_P_COST,
        )?;
        let env = encrypt_payload(&new_key, &new_salt, &inc_payload)?;
        write_envelope_atomic(path, &env)?;
        rt.last_known_auto_lock = inc_payload.auto_lock_mins;
        rt.session = Some(UnlockedSession {
            key: new_key,
            salt: new_salt,
            payload: inc_payload,
            last_activity: Instant::now(),
        });
        return Ok(build_status(&mut rt, path));
    }

    Err("请先解锁当前本地保险箱后再导入合并".to_string())
}

// --- Public API (uses default vault path) ---

pub fn native_vault_status() -> VaultStatus {
    status_at(&resolve_vault_path())
}

pub fn native_vault_init(
    master_password: String,
    auto_lock_mins: Option<u32>,
) -> Result<VaultStatus, String> {
    init_at(&resolve_vault_path(), &master_password, auto_lock_mins)
}

pub fn native_vault_unlock(master_password: String) -> Result<VaultStatus, String> {
    unlock_at(&resolve_vault_path(), &master_password)
}

pub fn native_vault_lock() -> VaultStatus {
    lock_at(&resolve_vault_path())
}

pub fn native_vault_set_auto_lock(mins: u32) -> Result<VaultStatus, String> {
    set_auto_lock_at(&resolve_vault_path(), mins)
}

pub fn native_vault_list_entries() -> Result<Vec<VaultEntrySummary>, String> {
    list_entries_at()
}

pub fn native_vault_get_entry(id: String) -> Result<VaultEntry, String> {
    get_entry_at(&id)
}

pub fn native_vault_upsert_entry(entry: VaultEntry) -> Result<VaultEntrySummary, String> {
    upsert_entry_at(&resolve_vault_path(), entry)
}

pub fn native_vault_delete_entry(id: String) -> Result<VaultStatus, String> {
    delete_entry_at(&resolve_vault_path(), &id)
}

pub fn native_vault_change_password(
    old_password: String,
    new_password: String,
) -> Result<VaultStatus, String> {
    change_password_at(&resolve_vault_path(), &old_password, &new_password)
}

pub fn native_vault_export_encrypted() -> Result<String, String> {
    export_encrypted_at(&resolve_vault_path())
}

pub fn native_vault_import_encrypted(
    envelope_json: String,
    import_password: String,
    merge: bool,
) -> Result<VaultStatus, String> {
    import_encrypted_at(&resolve_vault_path(), &envelope_json, &import_password, merge)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_vault(tag: &str) -> PathBuf {
        let ts = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        std::env::temp_dir().join(format!("netpulse_vault_test_{}_{}.npv", tag, ts))
    }

    #[test]
    fn encrypts_unlocks_rotates_password_and_merges_vault_cleanly() {
        let p = temp_vault("main");
        let _ = fs::remove_file(&p);

        // Reject short password
        assert!(init_at(&p, "123", None).is_err());

        let st = init_at(&p, "Master#2026!", Some(30)).unwrap();
        assert!(st.initialized && st.unlocked);
        assert_eq!(st.entry_count, 0);
        assert_eq!(st.auto_lock_mins, 30);

        // Add an SSH credential entry
        let added = upsert_entry_at(
            &p,
            VaultEntry {
                id: "sw-core-1".to_string(),
                title: "核心交换机 SW-01".to_string(),
                kind: "ssh".to_string(),
                host: "10.0.0.1".to_string(),
                port: Some(22),
                username: "netops".to_string(),
                secret: "SuperSecret#99".to_string(),
                secondary_secret: Some("Enable#88".to_string()),
                private_key_pem: None,
                tags: vec!["core".to_string()],
                notes: "DC1".to_string(),
                updated_at: "2026-12-25".to_string(),
            },
        )
        .unwrap();
        assert!(added.has_secret);
        assert!(added.has_secondary_secret);

        // Verify disk file never contains plaintext secret
        let raw_file = fs::read_to_string(&p).unwrap();
        assert!(!raw_file.contains("SuperSecret#99"));
        assert!(!raw_file.contains("Enable#88"));
        assert!(raw_file.contains("\"kdf\": \"argon2id\""));

        // Export encrypted snapshot before rotating password
        let exported = export_encrypted_at(&p).unwrap();

        // Lock and verify entries are inaccessible
        let locked = lock_at(&p);
        assert!(!locked.unlocked);
        assert!(list_entries_at().is_err());

        // Wrong password fails
        assert!(unlock_at(&p, "WrongPass!").is_err());

        // Correct password unlocks
        let unlocked = unlock_at(&p, "Master#2026!").unwrap();
        assert!(unlocked.unlocked);
        assert_eq!(unlocked.entry_count, 1);
        let full = get_entry_at("sw-core-1").unwrap();
        assert_eq!(full.secret, "SuperSecret#99");

        // Rotate master password
        let rotated = change_password_at(&p, "Master#2026!", "NewMaster#2027!").unwrap();
        assert!(rotated.unlocked);
        lock_at(&p);
        assert!(unlock_at(&p, "Master#2026!").is_err());
        assert!(unlock_at(&p, "NewMaster#2027!").is_ok());

        // Delete entry & re-import from earlier encrypted snapshot with old password
        delete_entry_at(&p, "sw-core-1").unwrap();
        assert_eq!(list_entries_at().unwrap().len(), 0);
        let merged = import_encrypted_at(&p, &exported, "Master#2026!", true).unwrap();
        assert_eq!(merged.entry_count, 1);
        assert_eq!(get_entry_at("sw-core-1").unwrap().secret, "SuperSecret#99");

        lock_at(&p);
        let _ = fs::remove_file(&p);
    }
}

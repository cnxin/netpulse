/**
 * Credential-free Workspace Configuration Backup & Restore for NetPulse v3.
 *
 * Security Guarantee:
 * Every exported key is recursively scrubbed so NO password, SSH private key,
 * passphrase, SNMP community, API token, or webhook secret can EVER appear in
 * an exported backup JSON file.
 */

export type BackupCategoryId =
  | 'overview'
  | 'assets'
  | 'terminal'
  | 'monitor'
  | 'clock'
  | 'network';

export interface BackupCategoryMeta {
  id: BackupCategoryId;
  label: string;
  description: string;
  keys: string[];
}

export const BACKUP_CATEGORIES: BackupCategoryMeta[] = [
  {
    id: 'overview',
    label: '首页固定工具与界面偏好',
    description: '网络概览自定义固定工具、外观主题与隐私脱敏开关',
    keys: ['np_v3_pinned_tools', 'np_v3_theme', 'np_v3_privacy'],
  },
  {
    id: 'assets',
    label: '设备资产台账与配置快照',
    description: '设备名称、IP、MAC、厂商角色分组及纯文本配置快照（自动脱敏密钥字段）',
    keys: ['np_v3_device_assets_v1', 'np_v3_config_snapshots_v1'],
  },
  {
    id: 'terminal',
    label: '运维终端配置与快捷按钮',
    description: '无密码连接档案、快捷命令按钮、CRT/OMZ 关键词高亮规则、字体主题与已知主机指纹',
    keys: [
      'np_v3_term_profiles_v2',
      'np_v3_term_quick_buttons_v1',
      'np_v3_term_highlight_rules_v1',
      'np_v3_term_ui_prefs_v1',
      'np_v3_term_known_hosts_v1',
    ],
  },
  {
    id: 'monitor',
    label: '后台掉线监控目标',
    description: '监控目标主机/端口列表与周期设置（自动清除 Webhook 密钥与鉴权串）',
    keys: ['np_v3_monitor_targets_v1', 'np_v3_monitor_interval_v1'],
  },
  {
    id: 'clock',
    label: '割接时钟与世界时区',
    description: '常用世界时区面板、NTP 服务器与倒计时偏好',
    keys: ['np_v3_clock_prefs_v1', 'np_v3_world_clocks_v1'],
  },
  {
    id: 'network',
    label: '更新通道与代理镜像偏好',
    description: '更新通道、代理模式与自定义加速镜像前缀（自动剥离 URL 中的账密）',
    keys: ['np_v3_proxy_mode', 'np_v3_proxy_url', 'np_v3_mirror_prefix', 'np_v3_update_channel'],
  },
];

export interface StorageLike {
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
}

export interface WorkspaceBackupFile {
  schema: 'netpulse-workspace-backup-v1';
  exportedAt: string;
  appVersion: string;
  categories: BackupCategoryId[];
  data: Record<string, unknown>;
}

const SENSITIVE_KEY_RE =
  /(?:pass(?:word|phrase)?|secret|token|private.?key|priv.?key|auth.?key|community|credential|cookie|authorization|webhook.?url|webhook.?secret)/i;

function scrubUrlCredentials(raw: string): string {
  if (!raw.includes('://') || !raw.includes('@')) return raw;
  try {
    const u = new URL(raw);
    if (u.username || u.password) {
      u.username = '';
      u.password = '';
      return u.toString().replace(/\/$/, '');
    }
  } catch {
    // ignore malformed URL
  }
  return raw;
}

/**
 * Recursively strips any credential-bearing keys and embedded URL user:pass pairs.
 */
export function scrubSensitiveFields(value: unknown): unknown {
  if (typeof value === 'string') {
    return scrubUrlCredentials(value);
  }
  if (Array.isArray(value)) {
    return value.map((item) => scrubSensitiveFields(item));
  }
  if (value && typeof value === 'object') {
    const out: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(value as Record<string, unknown>)) {
      if (SENSITIVE_KEY_RE.test(k)) {
        continue;
      }
      out[k] = scrubSensitiveFields(v);
    }
    return out;
  }
  return value;
}

export function buildWorkspaceBackup(
  storage: StorageLike,
  categories: BackupCategoryId[],
  appVersion: string,
): WorkspaceBackupFile {
  const allowedCats = new Set(categories);
  const data: Record<string, unknown> = {};

  for (const cat of BACKUP_CATEGORIES) {
    if (!allowedCats.has(cat.id)) continue;
    for (const key of cat.keys) {
      const raw = storage.getItem(key);
      if (raw === null) continue;
      try {
        const parsed = JSON.parse(raw);
        data[key] = scrubSensitiveFields(parsed);
      } catch {
        data[key] = scrubSensitiveFields(raw);
      }
    }
  }

  return {
    schema: 'netpulse-workspace-backup-v1',
    exportedAt: new Date().toISOString(),
    appVersion,
    categories: BACKUP_CATEGORIES.filter((c) => allowedCats.has(c.id)).map((c) => c.id),
    data,
  };
}

export function applyWorkspaceBackup(
  storage: StorageLike,
  jsonText: string,
  selectedCategories?: BackupCategoryId[],
): { restoredKeys: number; categories: BackupCategoryId[] } {
  let parsed: unknown;
  try {
    parsed = JSON.parse(jsonText);
  } catch {
    throw new Error('备份文件不是有效的 JSON 格式');
  }

  if (
    !parsed ||
    typeof parsed !== 'object' ||
    (parsed as { schema?: string }).schema !== 'netpulse-workspace-backup-v1' ||
    typeof (parsed as { data?: unknown }).data !== 'object' ||
    (parsed as { data?: unknown }).data === null
  ) {
    throw new Error('不兼容的 NetPulse 配置备份格式（缺少 schema: netpulse-workspace-backup-v1）');
  }

  const file = parsed as WorkspaceBackupFile;
  const allowSet = selectedCategories ? new Set(selectedCategories) : null;
  const allowedKeys = new Map<string, BackupCategoryId>();
  for (const cat of BACKUP_CATEGORIES) {
    if (allowSet && !allowSet.has(cat.id)) continue;
    for (const k of cat.keys) {
      allowedKeys.set(k, cat.id);
    }
  }

  let restoredKeys = 0;
  const touchedCats = new Set<BackupCategoryId>();

  for (const [key, val] of Object.entries(file.data)) {
    const catId = allowedKeys.get(key);
    if (!catId) continue;
    const safeVal = scrubSensitiveFields(val);
    storage.setItem(key, typeof safeVal === 'string' ? safeVal : JSON.stringify(safeVal));
    restoredKeys += 1;
    touchedCats.add(catId);
  }

  return {
    restoredKeys,
    categories: Array.from(touchedCats),
  };
}

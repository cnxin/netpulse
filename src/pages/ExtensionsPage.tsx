import React, { useMemo, useRef, useState } from 'react';
import {
  CheckCircle2,
  Code2,
  Download,
  ExternalLink,
  FolderOpen,
  Globe,
  Package,
  Plus,
  Puzzle,
  RefreshCw,
  Shield,
  SlidersHorizontal,
  Sparkles,
  Trash2,
  Upload,
  X,
} from 'lucide-react';
import { usePlugins, type UnifiedExtensionItem } from '../context/PluginContext';
import { useApp } from '../context/AppContext';
import { TOOL_MODULES, WEB_TOOLS } from '../data/tools';
import { localizeModule, localizeTool, tr } from '../utils/i18n';
import { isTauriNative, nativeBridge, type PluginManifest } from '../services/nativeBridge';
import { readStorage } from '../utils/format';
import {
  PLUGIN_PERMISSION_META,
  SAMPLE_SANDBOX_PLUGIN_HTML,
  SAMPLE_SANDBOX_PLUGIN_MANIFEST,
  WORKSPACE_TRIM_PRESETS,
  buildNppkgZipBytes,
  comparePluginSemver,
  inspectPluginPermissions,
  type CustomLintRuleDef,
  type PluginPermission,
  type WorkspacePresetId,
} from '../utils/pluginSdk';
import { Banner, PageHeader, Pill } from '../components/ui';
import { FileDropZone } from '../components/FileDropZone';

type ExtTab = 'installed' | 'market' | 'modules' | 'local' | 'builder';

function fmtSize(bytes?: number): string {
  if (!bytes || bytes <= 0) return '内置';
  if (bytes >= 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
  if (bytes >= 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${bytes} B`;
}

function downloadBlob(bytes: Uint8Array, filename: string) {
  const blob = new Blob([bytes.buffer as ArrayBuffer], { type: 'application/zip' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  a.click();
  window.setTimeout(() => URL.revokeObjectURL(url), 1000);
}

export const ExtensionsPage: React.FC = () => {
  const {
    extensions,
    customLintRules,
    customBatchPresets,
    registryUrls,
    remoteCatalogs,
    loading,
    refreshPlugins,
    toggleExtension,
    uninstallExtension,
    installNppkgFile,
    installNppkgBytes,
    installSampleSandboxPlugin,
    installCustomRulesPlugin,
    addDevPluginDir,
    addRegistryUrl,
    removeRegistryUrl,
    fetchRemoteCatalogs,
    installFromMarketUrl,
    isPermissionGranted,
    setPluginPermission,
    setPluginRevokedPermissions,
    getEffectivePermissions,
    disabledToolIds,
    isToolEnabled,
    toggleToolEnabled,
    applyWorkspacePreset,
    resetDisabledTools,
  } = usePlugins();
  const { locale, navigate, toast } = useApp();
  const native = isTauriNative();

  const [tab, setTab] = useState<ExtTab>('installed');
  const [busyId, setBusyId] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [openPermId, setOpenPermId] = useState<string | null>(null);

  // Pre-install permission review modal state
  const [reviewTarget, setReviewTarget] = useState<{
    item: (typeof remoteCatalogs)[number]['plugins'][number];
    isUpgrade: boolean;
    grantedMap: Record<string, boolean>;
  } | null>(null);

  // Market states
  const [newRegUrl, setNewRegUrl] = useState('');
  const [marketBusy, setMarketBusy] = useState(false);

  // Local / Dev states
  const [devDirInput, setDevDirInput] = useState('');
  const pkgInputRef = useRef<HTMLInputElement | null>(null);

  // Quick zero-code rules builder states
  const [rulePkgId, setRulePkgId] = useState('com.myteam.net-baseline');
  const [rulePkgName, setRulePkgName] = useState('团队定制巡检基线包');
  const [rulePkgDesc, setRulePkgDesc] = useState('自定义配置安全核查与加固规则集合');
  const [draftRules, setDraftRules] = useState<CustomLintRuleDef[]>([
    {
      id: 'TEAM-001',
      severity: 'high',
      title: '禁止开启弱口令测试账号',
      description: '配置中出现 test / guest 默认测试账号，上线前需清理。',
      fix: '执行 undo local-user test / no username test 删除测试账号。',
      pattern: '^\\s*(?:local-user|username)\\s+(?:test|guest)\\b',
      mustContain: false,
    },
  ]);
  const [rId, setRId] = useState('TEAM-002');
  const [rSeverity, setRSeverity] = useState<'high' | 'medium' | 'low'>('medium');
  const [rTitle, setRTitle] = useState('');
  const [rPattern, setRPattern] = useState('');
  const [rMustContain, setRMustContain] = useState(false);
  const [rFix, setRFix] = useState('');

  const installedById = useMemo(() => {
    const m = new Map<string, UnifiedExtensionItem>();
    for (const e of extensions) m.set(e.id, e);
    return m;
  }, [extensions]);
  const installedIds = useMemo(() => new Set(extensions.map((e) => e.id)), [extensions]);

  const remoteLatestById = useMemo(() => {
    const m = new Map<string, (typeof remoteCatalogs)[number]['plugins'][number]>();
    for (const cat of remoteCatalogs) {
      for (const item of cat.plugins) {
        const prev = m.get(item.id);
        if (!prev || comparePluginSemver(item.version, prev.version) > 0) {
          m.set(item.id, item);
        }
      }
    }
    return m;
  }, [remoteCatalogs]);

  const updatableCount = useMemo(() => {
    let n = 0;
    for (const ext of extensions) {
      if (ext.isBuiltin) continue;
      const rem = remoteLatestById.get(ext.id);
      if (rem && comparePluginSemver(rem.version, ext.version) > 0) n++;
    }
    return n;
  }, [extensions, remoteLatestById]);

  const openInstallReview = (
    item: (typeof remoteCatalogs)[number]['plugins'][number],
    isUpgrade: boolean,
  ) => {
    const grantedMap: Record<string, boolean> = {};
    for (const p of item.permissions || []) {
      grantedMap[p] = isPermissionGranted(item.id, p);
    }
    setReviewTarget({ item, isUpgrade, grantedMap });
  };

  const handleConfirmReviewedInstall = async () => {
    if (!reviewTarget) return;
    const { item, isUpgrade, grantedMap } = reviewTarget;
    setReviewTarget(null);
    const revoked = (item.permissions || []).filter((p) => grantedMap[p] === false);
    setPluginRevokedPermissions(item.id, revoked);
    await handleInstallOrUpgradeMarketItem(item, isUpgrade);
  };

  const handleInstallOrUpgradeMarketItem = async (
    item: (typeof remoteCatalogs)[number]['plugins'][number],
    isUpgrade: boolean,
  ) => {
    setBusyId(item.id);
    setError(null);
    try {
      const proxyMode = readStorage<'system' | 'direct' | 'http'>('np_v3_proxy_mode', 'system');
      const proxyUrl = readStorage<string>('np_v3_proxy_url', '');
      const mirrorPrefix = readStorage<string>('np_v3_mirror_prefix', '');
      await installFromMarketUrl(
        item.downloadUrl,
        item.sha256 ?? undefined,
        proxyMode,
        proxyMode === 'http' ? proxyUrl : undefined,
        mirrorPrefix.trim() || undefined,
      );
      toast(`${isUpgrade ? '已升级' : '已安装'}「${item.name}」v${item.version}`);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusyId(null);
    }
  };

  const handleToggle = async (item: UnifiedExtensionItem) => {
    setBusyId(item.id);
    setError(null);
    try {
      await toggleExtension(item.id, !item.enabled);
      toast(`${!item.enabled ? '已启用' : '已停用'}扩展「${item.name}」`);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusyId(null);
    }
  };

  const handleUninstall = async (item: UnifiedExtensionItem) => {
    if (!window.confirm(`确认卸载扩展「${item.name}」？`)) return;
    setBusyId(item.id);
    setError(null);
    try {
      await uninstallExtension(item.id);
      toast(`已卸载扩展「${item.name}」`);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusyId(null);
    }
  };

  const handleInstallSample = async () => {
    setBusyId('__sample');
    setError(null);
    try {
      const rec = await installSampleSandboxPlugin();
      toast(`已安装沙盒示例扩展「${rec.manifest.name}」，可立即打开体验`);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusyId(null);
    }
  };

  const handleExportSamplePkg = () => {
    const zip = buildNppkgZipBytes([
      { name: 'manifest.json', content: JSON.stringify(SAMPLE_SANDBOX_PLUGIN_MANIFEST, null, 2) },
      { name: 'index.html', content: SAMPLE_SANDBOX_PLUGIN_HTML },
    ]);
    downloadBlob(zip, `${SAMPLE_SANDBOX_PLUGIN_MANIFEST.id}-v${SAMPLE_SANDBOX_PLUGIN_MANIFEST.version}.nppkg`);
    toast('已导出标准 .nppkg 示例包（解压即可查看 manifest.json 与 SDK 用法）');
  };

  const handleImportPkgFileObj = async (file: File) => {
    setError(null);
    try {
      const buf = new Uint8Array(await file.arrayBuffer());
      const rec = await installNppkgBytes(buf, 'local_pkg');
      toast(`已安装扩展「${rec.manifest.name}」v${rec.manifest.version}`);
      setTab('installed');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const handlePickNppkgNative = async () => {
    setError(null);
    try {
      const picked = await nativeBridge.pickOpenFile('选择 .nppkg 扩展包');
      if (!picked) return;
      const rec = await installNppkgFile(picked);
      toast(`已安装扩展「${rec.manifest.name}」v${rec.manifest.version}`);
      setTab('installed');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const handlePickDevManifest = async () => {
    setError(null);
    try {
      const picked = await nativeBridge.pickOpenFile('选择本地扩展目录中的 manifest.json');
      if (!picked) return;
      setDevDirInput(picked);
      const rec = await addDevPluginDir(picked);
      toast(`已挂载开发目录扩展「${rec.manifest.name}」`);
      setTab('installed');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const handleMountDevInput = async () => {
    if (!devDirInput.trim()) {
      toast('请输入包含 manifest.json 的本地目录路径');
      return;
    }
    setError(null);
    try {
      const rec = await addDevPluginDir(devDirInput.trim());
      toast(`已挂载开发目录扩展「${rec.manifest.name}」`);
      setTab('installed');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const handleRefreshMarket = async () => {
    setMarketBusy(true);
    setError(null);
    try {
      const proxyMode = readStorage<'system' | 'direct' | 'http'>('np_v3_proxy_mode', 'system');
      const proxyUrl = readStorage<string>('np_v3_proxy_url', '');
      await fetchRemoteCatalogs(proxyMode, proxyMode === 'http' ? proxyUrl : undefined);
      toast('已同步扩展源目录');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setMarketBusy(false);
    }
  };

  const handleAddRuleRow = () => {
    if (!rId.trim() || !rTitle.trim() || !rPattern.trim()) {
      toast('请填写规则编号、名称与正则表达式');
      return;
    }
    try {
      new RegExp(rPattern.trim(), 'im');
    } catch (e) {
      toast(`正则表达式语法错误：${e instanceof Error ? e.message : String(e)}`);
      return;
    }
    setDraftRules((prev) => [
      ...prev,
      {
        id: rId.trim(),
        severity: rSeverity,
        title: rTitle.trim(),
        description: rTitle.trim(),
        fix: rFix.trim() || '请按团队安全基线整改该项配置',
        pattern: rPattern.trim(),
        mustContain: rMustContain,
      },
    ]);
    setRId(`TEAM-${String(draftRules.length + 2).padStart(3, '0')}`);
    setRTitle('');
    setRPattern('');
    setRFix('');
  };

  const buildRulesManifestAndJson = (): { manifest: PluginManifest; rulesJson: string } => ({
    manifest: {
      schemaVersion: 1,
      id: rulePkgId.trim().toLowerCase(),
      name: rulePkgName.trim() || '自定义规则扩展',
      shortTitle: rulePkgName.trim().slice(0, 12) || '自定义规则',
      version: '1.0.0',
      author: '本机自定义',
      kind: 'rules',
      category: 'ops',
      description: rulePkgDesc.trim(),
      entry: 'rules.json',
      permissions: [],
      keywords: ['rules', 'lint', '自定义规则'],
    },
    rulesJson: JSON.stringify({ lintRules: draftRules, batchPresets: [] }, null, 2),
  });

  const handleInstallBuiltRules = async () => {
    if (draftRules.length === 0) {
      toast('请至少添加一条规则');
      return;
    }
    setError(null);
    try {
      const { manifest, rulesJson } = buildRulesManifestAndJson();
      await installCustomRulesPlugin(manifest, rulesJson);
      toast(`已安装规则扩展「${manifest.name}」（共 ${draftRules.length} 条规则，已即时生效于配置体检）`);
      setTab('installed');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const handleExportBuiltRules = () => {
    const { manifest, rulesJson } = buildRulesManifestAndJson();
    const zip = buildNppkgZipBytes([
      { name: 'manifest.json', content: JSON.stringify(manifest, null, 2) },
      { name: 'rules.json', content: rulesJson },
    ]);
    downloadBlob(zip, `${manifest.id}-v${manifest.version}.nppkg`);
    toast('已导出规则扩展包 (.nppkg)，可直接分享给团队离线安装');
  };

  return (
    <div className="stack">
      <PageHeader
        title={tr(locale, '扩展中心', 'Extensions Center')}
        subtitle={tr(
          locale,
          '按需启用官方模块、订阅企业私有扩展源、离线导入 .nppkg 或加载本地自研扩展（沙盒权限隔离）',
          'Enable official modules, subscribe to registries, import offline .nppkg bundles or hot-reload local sandboxed plugins',
        )}
        badge={
          <Pill tone="accent" mono>
            {tr(
              locale,
              `已装 ${extensions.length} · 启用 ${extensions.filter((e) => e.enabled).length}`,
              `${extensions.length} installed · ${extensions.filter((e) => e.enabled).length} enabled`,
            )}
          </Pill>
        }
        actions={
          <div className="row-wrap" style={{ gap: 6 }}>
            <button type="button" className="btn btn-sm" onClick={() => void refreshPlugins()} disabled={loading}>
              <RefreshCw size={13} className={loading ? 'spin' : ''} /> {tr(locale, '刷新列表', 'Refresh')}
            </button>
            {native && (
              <button type="button" className="btn btn-sm" onClick={() => void nativeBridge.pluginsOpenDir()}>
                <FolderOpen size={13} /> {tr(locale, '打开扩展目录', 'Open Folder')}
              </button>
            )}
          </div>
        }
      />

      {error && <Banner tone="err">{error}</Banner>}

      <div className="seg" role="tablist" aria-label="扩展中心分组">
        {(
          [
            ['installed', tr(locale, `已安装与官方扩展 (${extensions.length})`, `Installed & Official (${extensions.length})`)],
            [
              'market',
              updatableCount > 0
                ? tr(locale, `在线扩展源 (${updatableCount} 可更新)`, `Registries (${updatableCount} updates)`)
                : tr(locale, '在线扩展源', 'Online Registries'),
            ],
            [
              'modules',
              disabledToolIds.length > 0
                ? tr(locale, `内置模块裁剪 (隐 ${disabledToolIds.length})`, `Modules (${disabledToolIds.length} hidden)`)
                : tr(locale, '内置模块裁剪', 'Modules'),
            ],
            ['local', tr(locale, '离线导入 / 开发调试', 'Offline / Dev')],
            ['builder', tr(locale, '零代码创建规则包', 'No-Code Rule Builder')],
          ] as const
        ).map(([id, label]) => (
          <button
            key={id}
            type="button"
            className={`seg-btn${tab === id ? ' active' : ''}`}
            onClick={() => setTab(id)}
          >
            {label}
          </button>
        ))}
      </div>

      {/* ==================== TAB 1: INSTALLED & OFFICIAL ==================== */}
      {tab === 'installed' && (
        <div className="stack">
          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 10 }}>
              <div>
                <div className="row-wrap" style={{ gap: 8 }}>
                  <Sparkles size={15} style={{ color: 'var(--accent)' }} />
                  <strong style={{ fontSize: 14 }}>扩展运行时就绪</strong>
                  <Pill tone="ok" sq>已注入 {customLintRules.length} 条扩展体检规则</Pill>
                  <Pill tone="neutral" sq>已注入 {customBatchPresets.length} 套扩展批配模板</Pill>
                </div>
                <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 4 }}>
                  所有第三方 UI 扩展均在独立沙盒内运行，无法读取主程序凭据库；可点击右侧快速安装官方沙盒示例扩展或导出标准 `.nppkg` 模板学习开发。
                </div>
              </div>
              <div className="row-wrap" style={{ gap: 6 }}>
                <button
                  type="button"
                  className="btn btn-sm btn-primary"
                  disabled={busyId === '__sample'}
                  onClick={() => void handleInstallSample()}
                >
                  <Puzzle size={13} /> {installedIds.has(SAMPLE_SANDBOX_PLUGIN_MANIFEST.id) ? '重装沙盒示例' : '安装沙盒示例扩展'}
                </button>
                <button type="button" className="btn btn-sm" onClick={handleExportSamplePkg}>
                  <Download size={13} /> 导出示例 .nppkg
                </button>
              </div>
            </div>
          </div>

          <div className="stack" style={{ gap: 10 }}>
            {extensions.map((ext) => {
              const remoteMatch = !ext.isBuiltin ? remoteLatestById.get(ext.id) : undefined;
              const hasUpdate = Boolean(remoteMatch && comparePluginSemver(remoteMatch.version, ext.version) > 0);
              const effectivePerms = getEffectivePermissions(ext);
              const permPanelOpen = openPermId === ext.id;
              return (
              <div key={ext.id} className="card" style={{ opacity: ext.enabled ? 1 : 0.72 }}>
                <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'flex-start', gap: 12 }}>
                  <div className="stack" style={{ gap: 6, flex: '1 1 320px' }}>
                    <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
                      <strong style={{ fontSize: 15 }}>{ext.name}</strong>
                      <Pill tone="accent" mono sq>v{ext.version}</Pill>
                      {hasUpdate && remoteMatch && (
                        <Pill tone="warn" mono sq>发现新版 v{remoteMatch.version}</Pill>
                      )}
                      <Pill tone={ext.kind === 'rules' ? 'ok' : 'neutral'} sq>
                        {ext.kind === 'rules' ? '声明式规则包' : ext.isBuiltin ? '官方内置扩展' : '沙盒 UI 扩展'}
                      </Pill>
                      {ext.source === 'dev_dir' && <Pill tone="warn" sq>开发热载</Pill>}
                      <span className="mono" style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                        {ext.id} · {ext.author} · {fmtSize(ext.sizeBytes)}
                      </span>
                    </div>
                    <div style={{ fontSize: 12.8, color: 'var(--ink-2)', lineHeight: 1.55 }}>
                      {ext.description}
                    </div>
                    <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
                      <span style={{ fontSize: 11.5, color: 'var(--muted)', display: 'inline-flex', alignItems: 'center', gap: 4 }}>
                        <Shield size={12} /> 权限 ({effectivePerms.length}/{ext.permissions.length})：
                      </span>
                      {ext.permissions.length === 0 ? (
                        <Pill tone="ok" sq>纯数据 · 零权限</Pill>
                      ) : (
                        ext.permissions.map((p) => {
                          const granted = isPermissionGranted(ext.id, p);
                          return (
                            <Pill key={p} tone={granted ? 'neutral' : 'warn'} sq>
                              {granted ? '' : '已禁 · '}
                              {PLUGIN_PERMISSION_META[p as PluginPermission]?.label ?? p}
                            </Pill>
                          );
                        })
                      )}
                    </div>
                  </div>

                  <div className="row-wrap" style={{ gap: 6, flexShrink: 0 }}>
                    {hasUpdate && remoteMatch && native && (
                      <button
                        type="button"
                        className="btn btn-sm btn-primary"
                        disabled={busyId === ext.id}
                        onClick={() => openInstallReview(remoteMatch, true)}
                      >
                        <Download size={13} /> {busyId === ext.id ? '更新中…' : `升级 v${remoteMatch.version}`}
                      </button>
                    )}
                    {ext.enabled && ext.route && (
                      <button
                        type="button"
                        className="btn btn-sm btn-primary"
                        onClick={() => navigate(ext.route!, { newTab: true })}
                      >
                        <ExternalLink size={13} /> 打开
                      </button>
                    )}
                    {!ext.isBuiltin && ext.permissions.length > 0 && (
                      <button
                        type="button"
                        className={`btn btn-sm${permPanelOpen ? ' btn-primary' : ''}`}
                        onClick={() => setOpenPermId(permPanelOpen ? null : ext.id)}
                      >
                        <Shield size={13} /> 权限管控
                      </button>
                    )}
                    <button
                      type="button"
                      className="btn btn-sm"
                      disabled={busyId === ext.id}
                      onClick={() => void handleToggle(ext)}
                    >
                      {ext.enabled ? '停用' : '启用'}
                    </button>
                    {!ext.isBuiltin && (
                      <button
                        type="button"
                        className="btn btn-sm btn-danger"
                        disabled={busyId === ext.id}
                        onClick={() => void handleUninstall(ext)}
                      >
                        <Trash2 size={13} /> 卸载
                      </button>
                    )}
                  </div>
                </div>

                {permPanelOpen && !ext.isBuiltin && ext.permissions.length > 0 && (
                  <div
                    style={{
                      marginTop: 10,
                      paddingTop: 10,
                      borderTop: '1px dashed var(--border)',
                    }}
                  >
                    <div style={{ fontSize: 12, fontWeight: 600, marginBottom: 8 }}>
                      运行时逐项权限开关（取消勾选立即在沙盒网关生效，无需卸载扩展）
                    </div>
                    <div className="stack" style={{ gap: 6 }}>
                      {ext.permissions.map((p) => {
                        const meta = PLUGIN_PERMISSION_META[p as PluginPermission];
                        const granted = isPermissionGranted(ext.id, p);
                        return (
                          <label
                            key={p}
                            style={{
                              display: 'flex',
                              alignItems: 'center',
                              justifyContent: 'space-between',
                              gap: 10,
                              padding: '7px 10px',
                              borderRadius: 8,
                              background: 'var(--surface-2)',
                              cursor: 'pointer',
                            }}
                          >
                            <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
                              <input
                                type="checkbox"
                                checked={granted}
                                onChange={(e) => {
                                  setPluginPermission(ext.id, p, e.target.checked);
                                  toast(`${e.target.checked ? '已授予' : '已禁用'}「${meta?.label ?? p}」权限`);
                                }}
                              />
                              <strong style={{ fontSize: 12.5 }}>{meta?.label ?? p}</strong>
                              <Pill tone={meta?.risk === 'medium' ? 'warn' : 'ok'} sq>
                                {meta?.risk === 'medium' ? '中风险' : '低风险'}
                              </Pill>
                              <span style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                                {meta?.description ?? p}
                              </span>
                            </div>
                          </label>
                        );
                      })}
                    </div>
                  </div>
                )}
              </div>
              );
            })}
          </div>
        </div>
      )}

      {/* ==================== TAB 2: REMOTE MARKET / ENTERPRISE REGISTRIES ==================== */}
      {tab === 'market' && (
        <div className="stack">
          <div className="card stack" style={{ gap: 12 }}>
            <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
              <div>
                <strong style={{ fontSize: 14 }}>订阅扩展源（官方源 / 企业内网静态源）</strong>
                <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 2 }}>
                  支持托管在 GitHub 或公司内网 HTTP/HTTPS 的静态 `registry.json`，复用设置页代理与加速镜像，下载后自动复验 SHA-256。
                </div>
              </div>
              <button
                type="button"
                className="btn btn-sm btn-primary"
                disabled={marketBusy}
                onClick={() => void handleRefreshMarket()}
              >
                <RefreshCw size={13} className={marketBusy ? 'spin' : ''} /> {marketBusy ? '拉取中…' : '拉取扩展目录'}
              </button>
            </div>

            <div className="row-wrap" style={{ gap: 8 }}>
              <input
                className="input mono"
                style={{ flex: '1 1 280px' }}
                value={newRegUrl}
                onChange={(e) => setNewRegUrl(e.target.value)}
                placeholder="输入自定义扩展源 URL（如 https://intranet.corp/netpulse/registry.json）"
              />
              <button
                type="button"
                className="btn"
                onClick={() => {
                  if (!/^https?:\/\//i.test(newRegUrl.trim())) {
                    toast('请输入合法的 http:// 或 https:// 扩展源地址');
                    return;
                  }
                  addRegistryUrl(newRegUrl.trim());
                  setNewRegUrl('');
                  toast('已添加扩展源，点击「拉取扩展目录」同步');
                }}
              >
                <Plus size={14} /> 添加扩展源
              </button>
            </div>

            <div className="stack" style={{ gap: 6 }}>
              {registryUrls.map((u) => (
                <div
                  key={u}
                  className="row-wrap"
                  style={{
                    justifyContent: 'space-between',
                    padding: '7px 10px',
                    borderRadius: 8,
                    background: 'var(--surface-2)',
                    border: '1px solid var(--border)',
                    gap: 8,
                  }}
                >
                  <span className="mono" style={{ fontSize: 12, wordBreak: 'break-all' }}>
                    <Globe size={12} style={{ verticalAlign: -2, marginRight: 6 }} />
                    {u}
                  </span>
                  {registryUrls.length > 1 && (
                    <button type="button" className="btn btn-sm" onClick={() => removeRegistryUrl(u)}>
                      移除
                    </button>
                  )}
                </div>
              ))}
            </div>
          </div>

          {remoteCatalogs.length === 0 ? (
            <div className="card" style={{ textAlign: 'center', padding: 28, color: 'var(--muted)' }}>
              点击上方「拉取扩展目录」获取在线扩展列表；如在内网断网环境，可直接使用「离线导入 / 开发调试」安装 `.nppkg` 离线包。
            </div>
          ) : (
            remoteCatalogs.map((cat) => (
              <div key={cat.sourceUrl} className="card stack" style={{ gap: 10 }}>
                <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
                  <strong>{cat.name}</strong>
                  <span className="mono" style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                    {cat.plugins.length} 个扩展 {cat.updatedAt ? `· 更新于 ${cat.updatedAt}` : ''}
                  </span>
                </div>
                {cat.plugins.map((item) => {
                  const localExt = installedById.get(item.id);
                  const installed = Boolean(localExt);
                  const hasUpdate = Boolean(localExt && comparePluginSemver(item.version, localExt.version) > 0);
                  return (
                    <div
                      key={item.id}
                      className="card"
                      style={{ background: 'var(--surface-2)', padding: 12 }}
                    >
                      <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 10 }}>
                        <div className="stack" style={{ gap: 4, flex: '1 1 280px' }}>
                          <div className="row-wrap" style={{ gap: 8 }}>
                            <strong>{item.name}</strong>
                            <Pill tone="accent" mono sq>v{item.version}</Pill>
                            <Pill sq>{item.kind === 'rules' ? '规则包' : 'UI 扩展'}</Pill>
                            {item.sha256 && <Pill tone="ok" sq>SHA-256 校验</Pill>}
                            {hasUpdate && localExt && (
                              <Pill tone="warn" mono sq>可升级 (当前 v{localExt.version})</Pill>
                            )}
                            {installed && !hasUpdate && <Pill tone="ok" sq>已安装最新</Pill>}
                          </div>
                          <div style={{ fontSize: 12.5, color: 'var(--ink-2)' }}>{item.description}</div>
                        </div>
                        <button
                          type="button"
                          className={`btn btn-sm${!installed || hasUpdate ? ' btn-primary' : ''}`}
                          disabled={!native || busyId === item.id}
                          onClick={() => openInstallReview(item, hasUpdate)}
                        >
                          {installed && !hasUpdate ? <CheckCircle2 size={13} /> : <Download size={13} />}
                          {busyId === item.id
                            ? hasUpdate
                              ? '升级中…'
                              : '安装中…'
                            : hasUpdate
                              ? `升级至 v${item.version}`
                              : installed
                                ? '重新安装'
                                : '安装'}
                        </button>
                      </div>
                    </div>
                  );
                })}
              </div>
            ))
          )}
        </div>
      )}

      {/* ==================== TAB 2.5: BUILT-IN MODULE TRIMMING ==================== */}
      {tab === 'modules' && (
        <div className="stack">
          <div className="card stack" style={{ gap: 12 }}>
            <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 10 }}>
              <div>
                <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
                  <SlidersHorizontal size={15} style={{ color: 'var(--accent)' }} />
                  <strong style={{ fontSize: 14.5 }}>按场景裁剪内置工具模块（轻量化工作台）</strong>
                  <Pill tone="accent" sq mono>
                    已启用 {WEB_TOOLS.length - disabledToolIds.length} / {WEB_TOOLS.length}
                  </Pill>
                </div>
                <div style={{ fontSize: 12.5, color: 'var(--muted)', marginTop: 4 }}>
                  关闭低频内置模块后，它们将从「工具箱」与「Ctrl+K 命令面板」中隐藏，界面更清爽聚焦；随时可在此一键恢复。
                </div>
              </div>
              {disabledToolIds.length > 0 && (
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => {
                    resetDisabledTools();
                    toast('已恢复显示全部内置工具模块');
                  }}
                >
                  全部恢复显示
                </button>
              )}
            </div>

            <div className="grid-4" style={{ gap: 8 }}>
              {WORKSPACE_TRIM_PRESETS.map((preset) => (
                <div
                  key={preset.id}
                  style={{
                    padding: '10px 12px',
                    borderRadius: 10,
                    background: 'var(--surface-2)',
                    border: '1px solid var(--border)',
                    display: 'flex',
                    flexDirection: 'column',
                    justifyContent: 'space-between',
                    gap: 8,
                  }}
                >
                  <div>
                    <strong style={{ fontSize: 13 }}>{preset.label}</strong>
                    <div style={{ fontSize: 11.5, color: 'var(--muted)', marginTop: 3, lineHeight: 1.45 }}>
                      {preset.description}
                    </div>
                  </div>
                  <div>
                    <button
                      type="button"
                      className="btn btn-sm"
                      onClick={() => {
                        applyWorkspacePreset(preset.id as WorkspacePresetId);
                        toast(`已切换至「${preset.label}」模块组合`);
                      }}
                    >
                      一键应用
                    </button>
                  </div>
                </div>
              ))}
            </div>
          </div>

          {TOOL_MODULES.map((rawMod) => {
            const mod = localizeModule(rawMod, locale);
            const modTools = WEB_TOOLS.filter((t) => t.module === rawMod.id);
            const enabledCount = modTools.filter((t) => isToolEnabled(t.id)).length;
            return (
              <div key={rawMod.id} className="card stack" style={{ gap: 10 }}>
                <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center' }}>
                  <div className="row" style={{ gap: 8 }}>
                    <span
                      style={{
                        width: 8,
                        height: 8,
                        borderRadius: 999,
                        background: `var(--${rawMod.tone})`,
                      }}
                    />
                    <strong style={{ fontSize: 14 }}>{mod.title}</strong>
                    <Pill tone="neutral" sq mono>
                      {enabledCount} / {modTools.length}
                    </Pill>
                  </div>
                </div>
                <div
                  style={{
                    display: 'grid',
                    gridTemplateColumns: 'repeat(auto-fill, minmax(220px, 1fr))',
                    gap: 8,
                  }}
                >
                  {modTools.map((rawT) => {
                    const t = localizeTool(rawT, locale);
                    const on = isToolEnabled(rawT.id);
                    return (
                      <label
                        key={rawT.id}
                        style={{
                          display: 'flex',
                          alignItems: 'center',
                          gap: 8,
                          padding: '8px 10px',
                          borderRadius: 9,
                          border: '1px solid var(--border)',
                          background: on ? 'var(--surface-2)' : 'transparent',
                          opacity: on ? 1 : 0.56,
                          cursor: 'pointer',
                        }}
                      >
                        <input
                          type="checkbox"
                          checked={on}
                          onChange={() => toggleToolEnabled(rawT.id)}
                        />
                        <div style={{ minWidth: 0, flex: 1 }}>
                          <div style={{ fontSize: 12.8, fontWeight: 600, whiteSpace: 'nowrap', overflow: 'hidden', textOverflow: 'ellipsis' }}>
                            {t.shortTitle}
                          </div>
                          <div style={{ fontSize: 11, color: 'var(--muted)', whiteSpace: 'nowrap', overflow: 'hidden', textOverflow: 'ellipsis' }}>
                            {t.title}
                          </div>
                        </div>
                      </label>
                    );
                  })}
                </div>
              </div>
            );
          })}
        </div>
      )}

      {/* ==================== TAB 3: OFFLINE .NPPKG & DEV DIR ==================== */}
      {tab === 'local' && (
        <div className="stack">
          <FileDropZone
            className="card"
            accept={{ 'application/zip': ['.nppkg', '.zip'] }}
            maxSize={32 * 1024 * 1024}
            onFiles={(files) => {
              if (files[0]) void handleImportPkgFileObj(files[0]);
            }}
            onNativePaths={(paths) => {
              if (paths[0]) {
                void installNppkgFile(paths[0])
                  .then((rec) => {
                    toast(`已安装扩展「${rec.manifest.name}」v${rec.manifest.version}`);
                    setTab('installed');
                  })
                  .catch((e) => setError(e instanceof Error ? e.message : String(e)));
              }
            }}
            hint="松手安装 .nppkg 扩展包（自动执行 Zip-Slip 路径防护与清单校验）"
          >
            <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 10 }}>
              <div>
                <div className="row-wrap" style={{ gap: 8 }}>
                  <Package size={16} style={{ color: 'var(--accent)' }} />
                  <strong style={{ fontSize: 14.5 }}>离线导入 `.nppkg` 扩展包</strong>
                </div>
                <div style={{ fontSize: 12.5, color: 'var(--muted)', marginTop: 4 }}>
                  适合内网断网机房分发：直接把 `.nppkg` 拖入此处，或点击右侧选择本地文件即可安装生效。
                </div>
              </div>
              <div className="row-wrap" style={{ gap: 6 }}>
                <input
                  ref={pkgInputRef}
                  type="file"
                  accept=".nppkg,.zip"
                  style={{ display: 'none' }}
                  onChange={(e) => {
                    const f = e.target.files?.[0];
                    if (f) void handleImportPkgFileObj(f);
                    e.target.value = '';
                  }}
                />
                <button
                  type="button"
                  className="btn btn-sm btn-primary"
                  onClick={() => (native ? void handlePickNppkgNative() : pkgInputRef.current?.click())}
                >
                  <Upload size={13} /> 选择 .nppkg 文件
                </button>
              </div>
            </div>
          </FileDropZone>

          <div className="card stack" style={{ gap: 10 }}>
            <div className="row-wrap" style={{ gap: 8 }}>
              <Code2 size={16} style={{ color: 'var(--ok)' }} />
              <strong style={{ fontSize: 14.5 }}>开发者模式：挂载本地源码目录（热重载）</strong>
            </div>
            <div style={{ fontSize: 12.5, color: 'var(--muted)' }}>
              开发自己的扩展时无需反复打包：选择目录中的 `manifest.json`（或粘贴目录绝对路径），修改 HTML/JS/CSS 或 `rules.json` 后在扩展页点「重载扩展」即可即时看到变更。
            </div>
            <div className="row-wrap" style={{ gap: 8 }}>
              <input
                className="input mono"
                style={{ flex: '1 1 300px' }}
                value={devDirInput}
                onChange={(e) => setDevDirInput(e.target.value)}
                placeholder="例：/Users/you/my-netpulse-plugin 或 D:\plugins\my-tool\manifest.json"
                disabled={!native}
              />
              <button type="button" className="btn" disabled={!native} onClick={() => void handlePickDevManifest()}>
                <FolderOpen size={14} /> 选择 manifest.json
              </button>
              <button type="button" className="btn btn-primary" disabled={!native} onClick={() => void handleMountDevInput()}>
                挂载目录
              </button>
            </div>
            {!native && (
              <Banner tone="warn">本地目录热重载仅在桌面客户端可用；Web 预览模式可前往「已安装」体验示例沙盒扩展或在「零代码创建规则包」即时试用。</Banner>
            )}
          </div>
        </div>
      )}

      {/* ==================== TAB 4: ZERO-CODE RULES PACK BUILDER ==================== */}
      {tab === 'builder' && (
        <div className="card stack" style={{ gap: 14 }}>
          <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 10 }}>
            <div>
              <strong style={{ fontSize: 14.5 }}>零代码创建自定义巡检规则扩展包</strong>
              <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 2 }}>
                无需写任何代码，配置正则规则后即可一键安装到本机（即时融入「配置规范体检」），或导出 `.nppkg` 发给全团队导入。
              </div>
            </div>
            <div className="row-wrap" style={{ gap: 6 }}>
              <button type="button" className="btn btn-sm" onClick={handleExportBuiltRules}>
                <Download size={13} /> 导出 .nppkg
              </button>
              <button type="button" className="btn btn-sm btn-primary" onClick={() => void handleInstallBuiltRules()}>
                <CheckCircle2 size={13} /> 一键安装到本机
              </button>
            </div>
          </div>

          <div
            style={{
              display: 'grid',
              gridTemplateColumns: 'repeat(auto-fit, minmax(220px, 1fr))',
              gap: 10,
              background: 'var(--surface-2)',
              padding: 12,
              borderRadius: 10,
              border: '1px solid var(--border)',
            }}
          >
            <div>
              <label className="label">扩展 ID（小写字母/数字/点）</label>
              <input className="input input-sm mono" style={{ width: '100%' }} value={rulePkgId} onChange={(e) => setRulePkgId(e.target.value)} />
            </div>
            <div>
              <label className="label">扩展名称</label>
              <input className="input input-sm" style={{ width: '100%' }} value={rulePkgName} onChange={(e) => setRulePkgName(e.target.value)} />
            </div>
            <div>
              <label className="label">扩展说明</label>
              <input className="input input-sm" style={{ width: '100%' }} value={rulePkgDesc} onChange={(e) => setRulePkgDesc(e.target.value)} />
            </div>
          </div>

          <div
            style={{
              display: 'grid',
              gridTemplateColumns: 'repeat(auto-fit, minmax(180px, 1fr))',
              gap: 10,
              alignItems: 'end',
            }}
          >
            <div>
              <label className="label">规则编号</label>
              <input className="input input-sm mono" style={{ width: '100%' }} value={rId} onChange={(e) => setRId(e.target.value)} />
            </div>
            <div>
              <label className="label">风险等级</label>
              <select className="select select-sm" style={{ width: '100%' }} value={rSeverity} onChange={(e) => setRSeverity(e.target.value as 'high' | 'medium' | 'low')}>
                <option value="high">高危 (High)</option>
                <option value="medium">中危 (Medium)</option>
                <option value="low">提示 (Low)</option>
              </select>
            </div>
            <div>
              <label className="label">触发方式</label>
              <select className="select select-sm" style={{ width: '100%' }} value={rMustContain ? 'absent' : 'match'} onChange={(e) => setRMustContain(e.target.value === 'absent')}>
                <option value="match">命中正则即告警</option>
                <option value="absent">全文缺失即告警</option>
              </select>
            </div>
            <div>
              <label className="label">规则标题</label>
              <input className="input input-sm" style={{ width: '100%' }} value={rTitle} onChange={(e) => setRTitle(e.target.value)} placeholder="如：禁止公网暴露 SNMP" />
            </div>
            <div style={{ gridColumn: 'span 2' }}>
              <label className="label">匹配正则（不区分大小写）</label>
              <input className="input input-sm mono" style={{ width: '100%' }} value={rPattern} onChange={(e) => setRPattern(e.target.value)} placeholder="如：snmp-agent community.*public" />
            </div>
            <div style={{ gridColumn: 'span 2' }}>
              <label className="label">整改建议</label>
              <div className="row" style={{ gap: 8 }}>
                <input className="input input-sm" style={{ flex: 1 }} value={rFix} onChange={(e) => setRFix(e.target.value)} placeholder="给出整改命令或操作建议" />
                <button type="button" className="btn btn-sm btn-primary" onClick={handleAddRuleRow}>
                  <Plus size={13} /> 添加规则
                </button>
              </div>
            </div>
          </div>

          <div className="stack" style={{ gap: 6 }}>
            {draftRules.map((r, idx) => (
              <div
                key={`${r.id}_${idx}`}
                className="row-wrap"
                style={{
                  justifyContent: 'space-between',
                  padding: '8px 12px',
                  borderRadius: 8,
                  background: 'var(--surface-2)',
                  border: '1px solid var(--border)',
                  gap: 8,
                }}
              >
                <div style={{ minWidth: 0, flex: '1 1 260px' }}>
                  <div className="row-wrap" style={{ gap: 6 }}>
                    <Pill tone={r.severity === 'high' ? 'err' : r.severity === 'medium' ? 'warn' : 'neutral'} sq mono>
                      {r.id}
                    </Pill>
                    <strong style={{ fontSize: 13 }}>{r.title}</strong>
                    <Pill sq>{r.mustContain ? '缺失告警' : '命中告警'}</Pill>
                  </div>
                  <div className="mono" style={{ fontSize: 11.5, color: 'var(--muted)', marginTop: 3 }}>
                    /{r.pattern}/im → {r.fix}
                  </div>
                </div>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => setDraftRules((prev) => prev.filter((_, i) => i !== idx))}
                >
                  移除
                </button>
              </div>
            ))}
          </div>
        </div>
      )}

      {/* ==================== PRE-INSTALL PERMISSION REVIEW MODAL ==================== */}
      {reviewTarget && (
        <div
          style={{
            position: 'fixed',
            inset: 0,
            zIndex: 95,
            background: 'rgba(15,23,42,0.58)',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            padding: 16,
          }}
          onClick={() => setReviewTarget(null)}
        >
          <div
            className="card"
            style={{ width: 'min(580px, 95vw)', maxHeight: '85vh', overflow: 'auto', margin: 0 }}
            onClick={(e) => e.stopPropagation()}
          >
            {(() => {
              const { item, isUpgrade, grantedMap } = reviewTarget;
              const risk = inspectPluginPermissions(item.permissions || []);
              return (
                <div className="stack" style={{ gap: 12 }}>
                  <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center' }}>
                    <div className="row" style={{ gap: 8 }}>
                      <Shield size={16} style={{ color: 'var(--accent)' }} />
                      <strong style={{ fontSize: 15 }}>
                        {isUpgrade ? '升级前权限审查' : '安装前权限审查'}
                      </strong>
                    </div>
                    <button type="button" className="btn btn-sm" onClick={() => setReviewTarget(null)}>
                      <X size={13} /> 关闭
                    </button>
                  </div>

                  <div style={{ padding: 10, borderRadius: 10, background: 'var(--surface-2)', border: '1px solid var(--border)' }}>
                    <div className="row-wrap" style={{ gap: 8 }}>
                      <strong>{item.name}</strong>
                      <Pill tone="accent" mono sq>v{item.version}</Pill>
                      {item.sha256 && <Pill tone="ok" sq>SHA-256 强制校验</Pill>}
                    </div>
                    <div className="mono" style={{ fontSize: 11.5, color: 'var(--muted)', marginTop: 4 }}>
                      {item.id} · {item.author || '扩展源'}
                    </div>
                    <div style={{ fontSize: 12.5, color: 'var(--ink-2)', marginTop: 6 }}>{item.description}</div>
                  </div>

                  {risk.level === 'medium' ? (
                    <Banner tone="warn">
                      该扩展声明了 {risk.mediumPerms.length} 项中风险权限（所有扩展均运行在沙盒 iframe 内，永远无法读取加密凭据库）。你可以先取消不需要的权限再安装：
                    </Banner>
                  ) : (
                    <Banner tone="ok">
                      该扩展仅声明低风险或零敏感权限，不会接触系统文件或网络敏感通道。
                    </Banner>
                  )}

                  {(item.permissions || []).length > 0 && (
                    <div className="stack" style={{ gap: 6 }}>
                      {(item.permissions || []).map((p) => {
                        const meta = PLUGIN_PERMISSION_META[p as PluginPermission];
                        const checked = grantedMap[p] !== false;
                        return (
                          <label
                            key={p}
                            style={{
                              display: 'flex',
                              alignItems: 'flex-start',
                              gap: 8,
                              padding: '8px 10px',
                              borderRadius: 8,
                              background: 'var(--surface-2)',
                              cursor: 'pointer',
                            }}
                          >
                            <input
                              type="checkbox"
                              style={{ marginTop: 3 }}
                              checked={checked}
                              onChange={(e) =>
                                setReviewTarget((prev) =>
                                  prev
                                    ? { ...prev, grantedMap: { ...prev.grantedMap, [p]: e.target.checked } }
                                    : null,
                                )
                              }
                            />
                            <div style={{ flex: 1 }}>
                              <div className="row-wrap" style={{ gap: 6 }}>
                                <strong style={{ fontSize: 12.8 }}>{meta?.label ?? p}</strong>
                                <Pill tone={meta?.risk === 'medium' ? 'warn' : 'ok'} sq>
                                  {meta?.risk === 'medium' ? '中风险' : '低风险'}
                                </Pill>
                              </div>
                              <div style={{ fontSize: 11.5, color: 'var(--muted)', marginTop: 2 }}>
                                {meta?.description ?? p}
                              </div>
                            </div>
                          </label>
                        );
                      })}
                    </div>
                  )}

                  <div className="row-wrap" style={{ justifyContent: 'flex-end', gap: 8 }}>
                    <button type="button" className="btn btn-sm" onClick={() => setReviewTarget(null)}>
                      取消
                    </button>
                    <button
                      type="button"
                      className="btn btn-sm btn-primary"
                      onClick={() => void handleConfirmReviewedInstall()}
                    >
                      <Download size={13} /> 确认{isUpgrade ? '升级' : '安装'}
                    </button>
                  </div>
                </div>
              );
            })()}
          </div>
        </div>
      )}
    </div>
  );
};

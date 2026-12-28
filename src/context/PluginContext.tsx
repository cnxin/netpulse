import React, { createContext, useCallback, useContext, useEffect, useMemo, useState } from 'react';
import {
  isTauriNative,
  nativeBridge,
  type InstalledPlugin,
  type PluginEntryBundle,
  type PluginManifest,
  type RemoteRegistryCatalog,
} from '../services/nativeBridge';
import { readStorage, writeStorage } from '../utils/format';
import {
  OFFICIAL_BUILTIN_EXTENSIONS,
  SAMPLE_SANDBOX_PLUGIN_HTML,
  SAMPLE_SANDBOX_PLUGIN_MANIFEST,
  buildNppkgZipBytes,
  computeDisabledToolsForPreset,
  parsePluginRulesBundle,
  resolveEffectivePermissions,
  uint8ArrayToBase64,
  type BuiltinExtensionMeta,
  type CustomBatchPresetDef,
  type CustomLintRuleDef,
  type PluginRulesBundle,
  type WorkspacePresetId,
} from '../utils/pluginSdk';
import { WEB_TOOLS } from '../data/tools';

const STORAGE_BUILTIN_ENABLED = 'np_v3_builtin_ext_enabled_v1';
const STORAGE_WEB_PLUGINS = 'np_v3_web_plugins_v1';
const STORAGE_REGISTRY_URLS = 'np_v3_plugin_registries_v1';
const STORAGE_REVOKED_PERMS = 'np_v3_plugin_perm_revoked_v1';
const STORAGE_DISABLED_TOOLS = 'np_v3_disabled_tools_v1';

export const DEFAULT_OFFICIAL_REGISTRY_URL =
  'https://raw.githubusercontent.com/cnxin/netpulse/v3/docs/plugins-registry.json';

interface WebVirtualPlugin {
  record: InstalledPlugin;
  html?: string;
  rulesJson?: string;
}

export interface UnifiedExtensionItem {
  id: string;
  name: string;
  shortTitle: string;
  version: string;
  author: string;
  kind: 'builtin-ui' | 'ui' | 'rules';
  category: 'diag' | 'discover' | 'ops' | 'inspect' | 'domain' | 'calc';
  description: string;
  enabled: boolean;
  isBuiltin: boolean;
  source: 'builtin' | 'market' | 'local_pkg' | 'dev_dir' | string;
  route?: string;
  permissions: string[];
  keywords: string[];
  installDir?: string;
  sizeBytes?: number;
  sha256Hex?: string | null;
}

interface PluginContextValue {
  extensions: UnifiedExtensionItem[];
  enabledUiExtensions: UnifiedExtensionItem[];
  customLintRules: Array<CustomLintRuleDef & { pluginId: string; pluginName: string }>;
  customBatchPresets: Array<CustomBatchPresetDef & { pluginId: string; pluginName: string }>;
  registryUrls: string[];
  remoteCatalogs: RemoteRegistryCatalog[];
  loading: boolean;
  isBuiltinEnabled: (id: string) => boolean;
  refreshPlugins: () => Promise<void>;
  toggleExtension: (id: string, enabled: boolean) => Promise<void>;
  uninstallExtension: (id: string) => Promise<void>;
  installNppkgFile: (path: string) => Promise<InstalledPlugin>;
  installNppkgBytes: (bytes: Uint8Array, sourceLabel?: string) => Promise<InstalledPlugin>;
  installSampleSandboxPlugin: () => Promise<InstalledPlugin>;
  installCustomRulesPlugin: (manifest: PluginManifest, rulesJson: string) => Promise<InstalledPlugin>;
  addDevPluginDir: (path: string) => Promise<InstalledPlugin>;
  readPluginEntry: (id: string) => Promise<PluginEntryBundle>;
  addRegistryUrl: (url: string) => void;
  removeRegistryUrl: (url: string) => void;
  fetchRemoteCatalogs: (proxyMode?: string, proxyUrl?: string) => Promise<void>;
  installFromMarketUrl: (
    downloadUrl: string,
    expectedSha256?: string,
    proxyMode?: string,
    proxyUrl?: string,
    mirrorPrefix?: string,
  ) => Promise<InstalledPlugin>;
  getBuiltinMeta: (id: string) => BuiltinExtensionMeta | undefined;
  // Fine-grained per-plugin runtime permission overrides
  revokedPermsByPlugin: Record<string, string[]>;
  isPermissionGranted: (pluginId: string, perm: string) => boolean;
  setPluginPermission: (pluginId: string, perm: string, granted: boolean) => void;
  setPluginRevokedPermissions: (pluginId: string, revokedPerms: string[]) => void;
  getEffectivePermissions: (ext: Pick<UnifiedExtensionItem, 'id' | 'permissions'>) => string[];
  // Built-in module workspace trimming
  disabledToolIds: string[];
  isToolEnabled: (toolId: string) => boolean;
  toggleToolEnabled: (toolId: string) => void;
  applyWorkspacePreset: (presetId: WorkspacePresetId) => void;
  resetDisabledTools: () => void;
}

const PluginContext = createContext<PluginContextValue | null>(null);

export const PluginProvider: React.FC<{ children: React.ReactNode }> = ({ children }) => {
  const native = isTauriNative();

  const [builtinEnabledMap, setBuiltinEnabledMap] = useState<Record<string, boolean>>(() => {
    const def: Record<string, boolean> = {};
    for (const ext of OFFICIAL_BUILTIN_EXTENSIONS) {
      def[ext.id] = ext.defaultEnabled;
    }
    const saved = readStorage<Record<string, boolean>>(STORAGE_BUILTIN_ENABLED, {});
    return { ...def, ...saved };
  });

  const [nativePlugins, setNativePlugins] = useState<InstalledPlugin[]>([]);
  const [webPlugins, setWebPlugins] = useState<WebVirtualPlugin[]>(() =>
    native ? [] : readStorage<WebVirtualPlugin[]>(STORAGE_WEB_PLUGINS, []),
  );
  const [rulesBundles, setRulesBundles] = useState<PluginRulesBundle[]>([]);
  const [loading, setLoading] = useState(false);

  const [registryUrls, setRegistryUrls] = useState<string[]>(() => {
    const saved = readStorage<string[]>(STORAGE_REGISTRY_URLS, [DEFAULT_OFFICIAL_REGISTRY_URL]);
    return Array.isArray(saved) && saved.length > 0 ? saved : [DEFAULT_OFFICIAL_REGISTRY_URL];
  });
  const [remoteCatalogs, setRemoteCatalogs] = useState<RemoteRegistryCatalog[]>([]);

  // Per-plugin runtime permission revocations (effective perms = declared - revoked)
  const [revokedPermsByPlugin, setRevokedPermsByPlugin] = useState<Record<string, string[]>>(() => {
    const saved = readStorage<Record<string, string[]>>(STORAGE_REVOKED_PERMS, {});
    return saved && typeof saved === 'object' ? saved : {};
  });

  // Built-in workspace tool visibility trimming
  const [disabledToolIds, setDisabledToolIds] = useState<string[]>(() => {
    const saved = readStorage<string[]>(STORAGE_DISABLED_TOOLS, []);
    return Array.isArray(saved) ? saved : [];
  });

  useEffect(() => {
    writeStorage(STORAGE_REVOKED_PERMS, revokedPermsByPlugin);
  }, [revokedPermsByPlugin]);

  useEffect(() => {
    writeStorage(STORAGE_DISABLED_TOOLS, disabledToolIds);
  }, [disabledToolIds]);

  const isPermissionGranted = useCallback(
    (pluginId: string, perm: string) => !(revokedPermsByPlugin[pluginId] ?? []).includes(perm),
    [revokedPermsByPlugin],
  );

  const setPluginPermission = useCallback((pluginId: string, perm: string, granted: boolean) => {
    setRevokedPermsByPlugin((prev) => {
      const cur = new Set(prev[pluginId] ?? []);
      if (granted) cur.delete(perm);
      else cur.add(perm);
      const arr = Array.from(cur);
      if (arr.length === 0) {
        const next = { ...prev };
        delete next[pluginId];
        return next;
      }
      return { ...prev, [pluginId]: arr };
    });
  }, []);

  const setPluginRevokedPermissions = useCallback((pluginId: string, revokedPerms: string[]) => {
    setRevokedPermsByPlugin((prev) => {
      if (revokedPerms.length === 0) {
        const next = { ...prev };
        delete next[pluginId];
        return next;
      }
      return { ...prev, [pluginId]: Array.from(new Set(revokedPerms)) };
    });
  }, []);

  const getEffectivePermissions = useCallback(
    (ext: Pick<UnifiedExtensionItem, 'id' | 'permissions'>) =>
      resolveEffectivePermissions(ext.permissions, revokedPermsByPlugin[ext.id] ?? []),
    [revokedPermsByPlugin],
  );

  const disabledSet = useMemo(() => new Set(disabledToolIds), [disabledToolIds]);
  const isToolEnabled = useCallback((toolId: string) => !disabledSet.has(toolId), [disabledSet]);

  const toggleToolEnabled = useCallback((toolId: string) => {
    setDisabledToolIds((prev) =>
      prev.includes(toolId) ? prev.filter((id) => id !== toolId) : [...prev, toolId],
    );
  }, []);

  const applyWorkspacePreset = useCallback((presetId: WorkspacePresetId) => {
    const nextDisabled = computeDisabledToolsForPreset(
      presetId,
      WEB_TOOLS.map((t) => t.id),
    );
    setDisabledToolIds(nextDisabled);
  }, []);

  const resetDisabledTools = useCallback(() => {
    setDisabledToolIds([]);
  }, []);

  useEffect(() => {
    writeStorage(STORAGE_BUILTIN_ENABLED, builtinEnabledMap);
  }, [builtinEnabledMap]);

  useEffect(() => {
    if (!native) {
      writeStorage(STORAGE_WEB_PLUGINS, webPlugins);
    }
  }, [native, webPlugins]);

  useEffect(() => {
    writeStorage(STORAGE_REGISTRY_URLS, registryUrls);
  }, [registryUrls]);

  const loadRulesForPlugins = useCallback(
    async (installed: InstalledPlugin[], webList: WebVirtualPlugin[], bMap: Record<string, boolean>) => {
      const bundles: PluginRulesBundle[] = [];

      // 1. Built-in declarative rules extensions
      for (const b of OFFICIAL_BUILTIN_EXTENSIONS) {
        if (b.kind === 'rules' && b.rulesJson && bMap[b.id] !== false) {
          try {
            bundles.push(parsePluginRulesBundle(b.id, b.name, b.rulesJson));
          } catch {
            // ignore malformed
          }
        }
      }

      // 2. Installed third-party rules extensions
      if (native) {
        for (const p of installed) {
          if (p.enabled && p.manifest.kind === 'rules') {
            try {
              const entry = await nativeBridge.pluginsReadEntry(p.manifest.id);
              if (entry.rulesJson) {
                bundles.push(parsePluginRulesBundle(p.manifest.id, p.manifest.name, entry.rulesJson));
              }
            } catch {
              // ignore
            }
          }
        }
      } else {
        for (const wp of webList) {
          if (wp.record.enabled && wp.record.manifest.kind === 'rules' && wp.rulesJson) {
            try {
              bundles.push(parsePluginRulesBundle(wp.record.manifest.id, wp.record.manifest.name, wp.rulesJson));
            } catch {
              // ignore
            }
          }
        }
      }

      setRulesBundles(bundles);
    },
    [native],
  );

  const refreshPlugins = useCallback(async () => {
    setLoading(true);
    try {
      if (native) {
        const list = await nativeBridge.pluginsList();
        setNativePlugins(list);
        await loadRulesForPlugins(list, [], builtinEnabledMap);
      } else {
        await loadRulesForPlugins([], webPlugins, builtinEnabledMap);
      }
    } catch {
      await loadRulesForPlugins([], webPlugins, builtinEnabledMap);
    } finally {
      setLoading(false);
    }
  }, [native, webPlugins, builtinEnabledMap, loadRulesForPlugins]);

  useEffect(() => {
    void refreshPlugins();
  }, [refreshPlugins]);

  const isBuiltinEnabled = useCallback(
    (id: string) => builtinEnabledMap[id] !== false,
    [builtinEnabledMap],
  );

  const toggleExtension = useCallback(
    async (id: string, enabled: boolean) => {
      const isBuiltin = OFFICIAL_BUILTIN_EXTENSIONS.some((b) => b.id === id);
      if (isBuiltin) {
        setBuiltinEnabledMap((prev) => ({ ...prev, [id]: enabled }));
        return;
      }
      if (native) {
        const updated = await nativeBridge.pluginsSetEnabled(id, enabled);
        setNativePlugins(updated);
        await loadRulesForPlugins(updated, [], builtinEnabledMap);
      } else {
        const updated = webPlugins.map((w) =>
          w.record.manifest.id === id ? { ...w, record: { ...w.record, enabled } } : w,
        );
        setWebPlugins(updated);
        await loadRulesForPlugins([], updated, builtinEnabledMap);
      }
    },
    [native, webPlugins, builtinEnabledMap, loadRulesForPlugins],
  );

  const uninstallExtension = useCallback(
    async (id: string) => {
      if (native) {
        const updated = await nativeBridge.pluginsUninstall(id);
        setNativePlugins(updated);
        await loadRulesForPlugins(updated, [], builtinEnabledMap);
      } else {
        const updated = webPlugins.filter((w) => w.record.manifest.id !== id);
        setWebPlugins(updated);
        await loadRulesForPlugins([], updated, builtinEnabledMap);
      }
    },
    [native, webPlugins, builtinEnabledMap, loadRulesForPlugins],
  );

  const installNppkgFile = useCallback(
    async (path: string) => {
      const rec = await nativeBridge.pluginsInstallFile(path);
      await refreshPlugins();
      return rec;
    },
    [refreshPlugins],
  );

  const installNppkgBytes = useCallback(
    async (bytes: Uint8Array, sourceLabel = 'local_pkg') => {
      if (!native) {
        throw new Error('纯 Web 预览模式暂不支持解析任意 ZIP；请使用桌面/移动客户端或点击「一键安装示例扩展」体验沙盒扩展');
      }
      const b64 = uint8ArrayToBase64(bytes);
      const rec = await nativeBridge.pluginsInstallBase64(b64, sourceLabel);
      await refreshPlugins();
      return rec;
    },
    [native, refreshPlugins],
  );

  const installSampleSandboxPlugin = useCallback(async () => {
    const manifestJson = JSON.stringify(SAMPLE_SANDBOX_PLUGIN_MANIFEST, null, 2);
    if (native) {
      const zip = buildNppkgZipBytes([
        { name: 'manifest.json', content: manifestJson },
        { name: 'index.html', content: SAMPLE_SANDBOX_PLUGIN_HTML },
      ]);
      return installNppkgBytes(zip, 'local_pkg');
    }
    const rec: InstalledPlugin = {
      manifest: {
        ...SAMPLE_SANDBOX_PLUGIN_MANIFEST,
        permissions: [...SAMPLE_SANDBOX_PLUGIN_MANIFEST.permissions],
        keywords: [...SAMPLE_SANDBOX_PLUGIN_MANIFEST.keywords],
      },
      enabled: true,
      source: 'local_pkg',
      installDir: 'web-virtual://sample',
      installedAtMs: Date.now(),
      sha256Hex: null,
      sizeBytes: SAMPLE_SANDBOX_PLUGIN_HTML.length + manifestJson.length,
    };
    setWebPlugins((prev) => [
      ...prev.filter((w) => w.record.manifest.id !== rec.manifest.id),
      { record: rec, html: SAMPLE_SANDBOX_PLUGIN_HTML },
    ]);
    return rec;
  }, [native, installNppkgBytes]);

  const installCustomRulesPlugin = useCallback(
    async (manifest: PluginManifest, rulesJson: string) => {
      const manifestJson = JSON.stringify(manifest, null, 2);
      if (native) {
        const zip = buildNppkgZipBytes([
          { name: 'manifest.json', content: manifestJson },
          { name: manifest.entry, content: rulesJson },
        ]);
        return installNppkgBytes(zip, 'local_pkg');
      }
      const rec: InstalledPlugin = {
        manifest,
        enabled: true,
        source: 'local_pkg',
        installDir: `web-virtual://${manifest.id}`,
        installedAtMs: Date.now(),
        sha256Hex: null,
        sizeBytes: rulesJson.length + manifestJson.length,
      };
      const next = [
        ...webPlugins.filter((w) => w.record.manifest.id !== rec.manifest.id),
        { record: rec, rulesJson },
      ];
      setWebPlugins(next);
      await loadRulesForPlugins([], next, builtinEnabledMap);
      return rec;
    },
    [native, installNppkgBytes, webPlugins, builtinEnabledMap, loadRulesForPlugins],
  );

  const addDevPluginDir = useCallback(
    async (path: string) => {
      const rec = await nativeBridge.pluginsAddDevDir(path);
      await refreshPlugins();
      return rec;
    },
    [refreshPlugins],
  );

  const readPluginEntry = useCallback(
    async (id: string): Promise<PluginEntryBundle> => {
      if (native) {
        return nativeBridge.pluginsReadEntry(id);
      }
      const hit = webPlugins.find((w) => w.record.manifest.id === id);
      if (!hit) throw new Error(`未找到扩展: ${id}`);
      return {
        id,
        kind: hit.record.manifest.kind,
        html: hit.html ?? null,
        rulesJson: hit.rulesJson ?? null,
      };
    },
    [native, webPlugins],
  );

  const addRegistryUrl = useCallback((url: string) => {
    const clean = url.trim();
    if (!clean) return;
    setRegistryUrls((prev) => (prev.includes(clean) ? prev : [...prev, clean]));
  }, []);

  const removeRegistryUrl = useCallback((url: string) => {
    setRegistryUrls((prev) => prev.filter((u) => u !== url));
  }, []);

  const fetchRemoteCatalogs = useCallback(
    async (proxyMode?: string, proxyUrl?: string) => {
      const out: RemoteRegistryCatalog[] = [];
      for (const u of registryUrls) {
        try {
          if (native) {
            const cat = await nativeBridge.pluginsFetchRegistry(u, proxyMode, proxyUrl);
            out.push(cat);
          } else {
            const resp = await fetch(u);
            if (resp.ok) {
              const cat = (await resp.json()) as RemoteRegistryCatalog;
              out.push({ ...cat, sourceUrl: cat.sourceUrl || u });
            }
          }
        } catch {
          // ignore offline registry silently; surfaced on explicit refresh in page if empty
        }
      }
      setRemoteCatalogs(out);
    },
    [native, registryUrls],
  );

  const installFromMarketUrl = useCallback(
    async (
      downloadUrl: string,
      expectedSha256?: string,
      proxyMode?: string,
      proxyUrl?: string,
      mirrorPrefix?: string,
    ) => {
      const rec = await nativeBridge.pluginsInstallFromUrl(
        downloadUrl,
        expectedSha256,
        proxyMode,
        proxyUrl,
        mirrorPrefix,
      );
      await refreshPlugins();
      return rec;
    },
    [refreshPlugins],
  );

  const extensions = useMemo<UnifiedExtensionItem[]>(() => {
    const builtins: UnifiedExtensionItem[] = OFFICIAL_BUILTIN_EXTENSIONS.map((b) => ({
      id: b.id,
      name: b.name,
      shortTitle: b.shortTitle,
      version: b.version,
      author: b.author,
      kind: b.kind,
      category: b.category,
      description: b.description,
      enabled: builtinEnabledMap[b.id] !== false,
      isBuiltin: true,
      source: 'builtin',
      route: b.route,
      permissions: b.permissions,
      keywords: b.keywords,
    }));

    const installedList = native ? nativePlugins : webPlugins.map((w) => w.record);
    const dynamic: UnifiedExtensionItem[] = installedList.map((p) => ({
      id: p.manifest.id,
      name: p.manifest.name,
      shortTitle: p.manifest.shortTitle || p.manifest.name,
      version: p.manifest.version,
      author: p.manifest.author || '第三方开发者',
      kind: p.manifest.kind,
      category: p.manifest.category,
      description: p.manifest.description,
      enabled: p.enabled,
      isBuiltin: false,
      source: p.source,
      route: p.manifest.kind === 'ui' ? `/plugin/${p.manifest.id}` : undefined,
      permissions: p.manifest.permissions,
      keywords: p.manifest.keywords,
      installDir: p.installDir,
      sizeBytes: p.sizeBytes,
      sha256Hex: p.sha256Hex,
    }));

    return [...builtins, ...dynamic];
  }, [builtinEnabledMap, native, nativePlugins, webPlugins]);

  const enabledUiExtensions = useMemo(
    () => extensions.filter((e) => e.enabled && e.kind === 'ui' && e.route),
    [extensions],
  );

  const customLintRules = useMemo(
    () =>
      rulesBundles.flatMap((b) =>
        b.lintRules.map((r) => ({ ...r, pluginId: b.pluginId, pluginName: b.pluginName })),
      ),
    [rulesBundles],
  );

  const customBatchPresets = useMemo(
    () =>
      rulesBundles.flatMap((b) =>
        b.batchPresets.map((p) => ({ ...p, pluginId: b.pluginId, pluginName: b.pluginName })),
      ),
    [rulesBundles],
  );

  const getBuiltinMeta = useCallback(
    (id: string) => OFFICIAL_BUILTIN_EXTENSIONS.find((b) => b.id === id),
    [],
  );

  const value = useMemo<PluginContextValue>(
    () => ({
      extensions,
      enabledUiExtensions,
      customLintRules,
      customBatchPresets,
      registryUrls,
      remoteCatalogs,
      loading,
      isBuiltinEnabled,
      refreshPlugins,
      toggleExtension,
      uninstallExtension,
      installNppkgFile,
      installNppkgBytes,
      installSampleSandboxPlugin,
      installCustomRulesPlugin,
      addDevPluginDir,
      readPluginEntry,
      addRegistryUrl,
      removeRegistryUrl,
      fetchRemoteCatalogs,
      installFromMarketUrl,
      getBuiltinMeta,
      revokedPermsByPlugin,
      isPermissionGranted,
      setPluginPermission,
      setPluginRevokedPermissions,
      getEffectivePermissions,
      disabledToolIds,
      isToolEnabled,
      toggleToolEnabled,
      applyWorkspacePreset,
      resetDisabledTools,
    }),
    [
      extensions,
      enabledUiExtensions,
      customLintRules,
      customBatchPresets,
      registryUrls,
      remoteCatalogs,
      loading,
      isBuiltinEnabled,
      refreshPlugins,
      toggleExtension,
      uninstallExtension,
      installNppkgFile,
      installNppkgBytes,
      installSampleSandboxPlugin,
      installCustomRulesPlugin,
      addDevPluginDir,
      readPluginEntry,
      addRegistryUrl,
      removeRegistryUrl,
      fetchRemoteCatalogs,
      installFromMarketUrl,
      getBuiltinMeta,
      revokedPermsByPlugin,
      isPermissionGranted,
      setPluginPermission,
      setPluginRevokedPermissions,
      getEffectivePermissions,
      disabledToolIds,
      isToolEnabled,
      toggleToolEnabled,
      applyWorkspacePreset,
      resetDisabledTools,
    ],
  );

  return <PluginContext.Provider value={value}>{children}</PluginContext.Provider>;
};

export function usePlugins(): PluginContextValue {
  const ctx = useContext(PluginContext);
  if (!ctx) throw new Error('usePlugins must be used within PluginProvider');
  return ctx;
}

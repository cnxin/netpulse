import React, { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState } from 'react';
import { arrayMove } from '@dnd-kit/sortable';
import { toast as sonnerToast } from 'sonner';
import { WEB_TOOLS, findModule, findTool, type ModuleId, type WebToolMeta } from '../data/tools';
import { playPingCue, speakPingAnnouncement } from '../utils/audioCue';
import type { Locale, UiDensity } from '../utils/i18n';
import { readStorage, writeStorage } from '../utils/format';
import { isTerminalFocusedElement } from '../utils/terminalHelpers';
import { detectPublicIp, lookupIpGeo, type PublicIpInfo } from '../utils/network';
import {
  isSafeExternalUrl,
  isTauriNative,
  nativeBridge,
  openExternalUrl,
  type MonitorSampleResult,
  type MonitorTargetInput,
  type NativeSystemNetInfo,
} from '../services/nativeBridge';

export interface OverviewSnapshot {
  ipv4: string | null;
  ipv6: string | null;
  geo: PublicIpInfo | null;
  sysInfo: NativeSystemNetInfo | null;
  updatedAt: string | null;
}

const SEEN_TOOL_BADGES_KEY = 'np_web_seen_tool_badges';
const MONITOR_TARGETS_KEY = 'np_v3_monitor_targets';
const MONITOR_CFG_KEY = 'np_v3_monitor_cfg';
const PINNED_TOOLS_KEY = 'np_v3_pinned_tools_v1';

export const DEFAULT_NATIVE_PINNED_IDS = [
  'terminal',
  'lan-scan',
  'port-scan',
  'bench',
  'tls-cert',
  'sys-info',
  'http-timing',
  'config-lint',
];

export const DEFAULT_WEB_PINNED_IDS = [
  'dns',
  'site-check',
  'codec',
  'subnet',
  'ip-geo',
  'regex',
  'api-debug',
  'har',
];

export interface WorkbenchTab {
  id: string;
  key: string;
  path: string;
  query: string;
  moduleFilter?: string;
  title: string;
  iconId?: string;
  pinned?: boolean;
}

export interface TabActivity {
  active: boolean;
  label?: string;
  tone?: 'ok' | 'accent' | 'warn' | 'err';
  confirmCloseMsg?: string;
}

export function tabKeyForPath(path: string): string {
  const norm = path && path.startsWith('/') ? path : `/${path || ''}`;
  if (norm === '' || norm === '/') return '/';
  if (norm.startsWith('/tools/')) {
    const id = norm.split('/')[2];
    return id ? `/tools/${id}` : '/toolbox';
  }
  return norm;
}

function describeRouteTab(path: string, moduleFilter?: string): { title: string; iconId: string; key: string } {
  const key = tabKeyForPath(path);
  if (key === '/new-tab') {
    return { key, title: '新标签页', iconId: 'new-tab' };
  }
  if (key === '/') {
    return { key, title: '网络概览', iconId: 'home' };
  }
  if (key === '/probe') {
    return { key, title: '连通诊断 / MTR', iconId: 'probe' };
  }
  if (key === '/toolbox') {
    const mod = moduleFilter ? findModule(moduleFilter as ModuleId) : undefined;
    return { key, title: mod ? mod.shortTitle : '全部工具', iconId: 'toolbox' };
  }
  if (key === '/settings') {
    return { key, title: '设置与更新', iconId: 'settings' };
  }
  if (key === '/extensions') {
    return { key, title: '扩展中心', iconId: 'extensions' };
  }
  if (key.startsWith('/plugin/')) {
    const pid = decodeURIComponent(key.slice('/plugin/'.length));
    return { key, title: pid.split('.').pop() || pid, iconId: 'extensions' };
  }
  if (key === '/desktop') {
    return {
      key,
      title: isTauriNative() ? '能力与下载' : '客户端专属',
      iconId: 'desktop',
    };
  }
  if (key.startsWith('/tools/')) {
    const id = key.split('/')[2];
    const meta = findTool(id);
    return {
      key,
      title: meta?.shortTitle || meta?.title || id,
      iconId: id,
    };
  }
  return { key, title: key, iconId: 'toolbox' };
}

function createWorkspaceTab(id: string, path: string, query = '', moduleFilter?: string): WorkbenchTab {
  const norm = path && path.startsWith('/') ? path : `/${path || ''}`;
  const meta = describeRouteTab(norm, moduleFilter);
  return {
    id,
    key: meta.key,
    path: norm,
    query,
    moduleFilter,
    title: meta.title,
    iconId: meta.iconId,
  };
}

export interface MonitorConfig {
  intervalSec: number;
  failThreshold: number;
  audioAlert: boolean;
  voiceAlert: boolean;
  desktopNotify: boolean;
  webhookEnabled: boolean;
  webhookChannel: 'feishu' | 'dingtalk' | 'wecom' | 'generic';
  webhookUrl: string;
}

export interface MonitorTargetState {
  target: MonitorTargetInput;
  lastOk: boolean | null;
  lastRttMs: number | null;
  lastStatus: string;
  lastMessage: string;
  lastCheckedAt: string | null;
  totalChecks: number;
  failedChecks: number;
  consecutiveFails: number;
  alerted: boolean;
}

export interface MonitorAlertLog {
  id: string;
  time: string;
  targetName: string;
  level: 'down' | 'recovered';
  message: string;
  webhookStatus?: string;
}

const DEFAULT_MONITOR_TARGETS: MonitorTargetInput[] = [
  { id: 't_alidns', name: '阿里 DNS (ICMP)', kind: 'ping', target: '223.5.5.5', timeoutMs: 2500 },
  { id: 't_baidu', name: '百度 HTTPS (TCP 443)', kind: 'tcping', target: 'www.baidu.com', port: 443, timeoutMs: 2500 },
  { id: 't_github', name: 'GitHub (HTTP)', kind: 'http', target: 'https://api.github.com', timeoutMs: 4000 },
];

const DEFAULT_MONITOR_CFG: MonitorConfig = {
  intervalSec: 15,
  failThreshold: 2,
  audioAlert: true,
  voiceAlert: false,
  desktopNotify: true,
  webhookEnabled: false,
  webhookChannel: 'feishu',
  webhookUrl: '',
};

export type ThemeMode = 'light' | 'dark';
export type ViewMode = 'card' | 'grid' | 'list';
export type LayoutWidthMode = 'adaptive' | 'full' | 'classic';
export type SidebarMode = 'full' | 'rail' | 'hidden';

export interface RouteState {
  path: string; // '/', '/probe', '/toolbox', '/desktop', '/tools/dns', '/tools/codec/aes'
  query: string; // optional prefill query from command palette
  moduleFilter?: string;
}

export interface NavStackEntry {
  path: string;
  moduleFilter?: string;
  scrollY: number;
}

interface AppContextValue {
  theme: ThemeMode;
  toggleTheme: () => void;
  locale: Locale;
  setLocale: (next: Locale) => void;
  toggleLocale: () => void;
  density: UiDensity;
  setDensity: (next: UiDensity) => void;
  toggleDensity: () => void;
  expandPageSubtitle: boolean;
  setExpandPageSubtitle: (next: boolean) => void;
  toggleExpandPageSubtitle: () => void;
  layoutWidthMode: LayoutWidthMode;
  setLayoutWidthMode: (next: LayoutWidthMode) => void;
  sidebarMode: SidebarMode;
  setSidebarMode: (next: SidebarMode) => void;
  cycleSidebarMode: () => void;
  privacy: boolean;
  togglePrivacy: () => void;
  viewMode: ViewMode;
  setViewMode: (m: ViewMode) => void;
  route: RouteState;
  canGoBack: boolean;
  navigate: (path: string, opts?: { query?: string; moduleFilter?: string; root?: boolean; newTab?: boolean }) => void;
  goBack: () => void;
  toolboxKeyword: string;
  setToolboxKeyword: (kw: string) => void;
  toast: (msg: string) => void;
  toastMsg: string | null;
  paletteOpen: boolean;
  setPaletteOpen: (open: boolean) => void;
  hasUnseenToolBadge: (tool: WebToolMeta) => boolean;
  markToolBadgeSeen: (toolId: string) => void;
  monitorRunning: boolean;
  monitorTargets: MonitorTargetInput[];
  monitorStates: Record<string, MonitorTargetState>;
  monitorAlerts: MonitorAlertLog[];
  monitorConfig: MonitorConfig;
  setMonitorTargets: (next: MonitorTargetInput[]) => void;
  setMonitorConfig: (patch: Partial<MonitorConfig>) => void;
  startMonitor: () => void;
  stopMonitor: () => void;
  runMonitorOnce: () => Promise<void>;
  clearMonitorAlerts: () => void;
  overview: OverviewSnapshot;
  overviewLoading: boolean;
  refreshOverview: () => Promise<void>;
  // Multi-tool Free Workspace Tabs (Keep-Alive per tabId instance)
  openTabs: WorkbenchTab[];
  activeTabId: string;
  tabActivities: Record<string, TabActivity>;
  setTabActivity: (tabIdOrPath: string, activity: TabActivity | null) => void;
  /** Persistent global Terminal live-session status (survives any tab close / back navigation). */
  terminalActivity: TabActivity | null;
  setTerminalActivity: (activity: TabActivity | null) => void;
  openNewTab: (path?: string, opts?: { query?: string; moduleFilter?: string }) => void;
  activateTab: (tabId: string) => void;
  closeTab: (tabId: string) => void;
  closeOtherTabs: (keepTabId: string) => void;
  reorderTabs: (fromId: string, toId: string) => void;
  // Home Overview custom pinned tools
  pinnedToolIds: string[];
  isToolPinned: (id: string) => boolean;
  togglePinTool: (id: string) => void;
  setPinnedToolIds: (ids: string[]) => void;
  resetPinnedToolIds: () => void;
}

const AppContext = createContext<AppContextValue | null>(null);

function parseHash(): { path: string; moduleFilter?: string } {
  const raw = window.location.hash.replace(/^#/, '') || '/';
  const [pathPart, qs] = raw.split('?');
  const path = pathPart.startsWith('/') ? pathPart : `/${pathPart}`;
  const params = new URLSearchParams(qs || '');
  const moduleFilter = params.get('m') || undefined;
  return { path, moduleFilter };
}

function routeKeyOf(path: string, moduleFilter?: string): string {
  return moduleFilter ? `${path}?m=${moduleFilter}` : path;
}

function hashOf(path: string, moduleFilter?: string): string {
  return moduleFilter ? `#${path}?m=${encodeURIComponent(moduleFilter)}` : `#${path}`;
}

function isPeerRootRoute(path: string, moduleFilter?: string): boolean {
  if (path === '/' || path === '' || path === '/probe' || path === '/settings') return true;
  if (path === '/toolbox' && !moduleFilter) return true;
  if (path === '/tools/lan-scan') return true;
  return false;
}

function restoreScrollPosition(targetY: number): void {
  const desired = Math.max(0, Math.round(targetY));
  if (desired === 0) {
    window.scrollTo({ top: 0, behavior: 'instant' as ScrollBehavior });
    return;
  }
  let attempts = 0;
  const maxAttempts = 14;
  const step = () => {
    attempts += 1;
    window.scrollTo({ top: desired, behavior: 'instant' as ScrollBehavior });
    const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
    if (Math.abs(window.scrollY - desired) <= 2 || (maxScroll >= desired && attempts >= 2) || attempts >= maxAttempts) {
      return;
    }
    window.requestAnimationFrame(step);
  };
  window.requestAnimationFrame(step);
}

export const AppProvider: React.FC<{ children: React.ReactNode }> = ({ children }) => {
  const [theme, setTheme] = useState<ThemeMode>(() => {
    const saved = readStorage<string | null>('np_web_theme', null);
    if (saved === 'dark' || saved === 'light') return saved;
    return window.matchMedia?.('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
  });
  const [locale, setLocaleState] = useState<Locale>(() => {
    const saved = readStorage<string | null>('np_v3_locale', null);
    return saved === 'en' ? 'en' : 'zh-CN';
  });
  const [density, setDensityState] = useState<UiDensity>(() => {
    const saved = readStorage<string | null>('np_v3_density', null);
    return saved === 'compact' ? 'compact' : 'comfortable';
  });
  const [expandPageSubtitle, setExpandPageSubtitleState] = useState<boolean>(() =>
    readStorage<boolean>('np_v3_expand_page_subtitle', false),
  );
  const [layoutWidthMode, setLayoutWidthModeState] = useState<LayoutWidthMode>(() => {
    const saved = readStorage<string | null>('np_v3_layout_width', null);
    return saved === 'full' || saved === 'classic' ? saved : 'adaptive';
  });
  const [sidebarMode, setSidebarModeState] = useState<SidebarMode>(() => {
    const saved = readStorage<string | null>('np_v3_sidebar_mode', null);
    return saved === 'rail' || saved === 'hidden' ? saved : 'full';
  });
  const [privacy, setPrivacy] = useState<boolean>(() => readStorage('np_web_privacy', false));
  const [viewMode, setViewModeState] = useState<ViewMode>(() => {
    const saved = readStorage<ViewMode | null>('np_web_view', null);
    if (saved === 'card' || saved === 'grid' || saved === 'list') return saved;
    return window.innerWidth < 900 ? 'grid' : 'card';
  });
  const [route, setRoute] = useState<RouteState>(() => {
    const h = parseHash();
    return { path: h.path, query: '', moduleFilter: h.moduleFilter };
  });
  const [navStack, setNavStack] = useState<NavStackEntry[]>([]);
  const navStackRef = useRef<NavStackEntry[]>([]);
  navStackRef.current = navStack;
  const routeRef = useRef<RouteState>(route);
  routeRef.current = route;
  const scrollMapRef = useRef<Map<string, number>>(new Map());
  const pushedDepthRef = useRef<number>(0);
  const ignoreNextPopRef = useRef<boolean>(false);
  const lastBackPressAtRef = useRef<number>(0);
  const [toolboxKeyword, setToolboxKeyword] = useState('');
  const [toastMsg, setToastMsg] = useState<string | null>(null);
  const [paletteOpen, setPaletteOpen] = useState(false);
  const paletteOpenRef = useRef(false);
  paletteOpenRef.current = paletteOpen;
  const [seenToolBadges, setSeenToolBadges] = useState<Record<string, string>>(() =>
    readStorage<Record<string, string>>(SEEN_TOOL_BADGES_KEY, {}),
  );

  // Browser-style free workspace tabs (each tab has its own independent id & route)
  const tabSeqRef = useRef<number>(2);
  const [openTabs, setOpenTabs] = useState<WorkbenchTab[]>(() => {
    const h = parseHash();
    return [createWorkspaceTab('tab-1', h.path, '', h.moduleFilter)];
  });
  const [activeTabId, setActiveTabId] = useState<string>('tab-1');
  const openTabsRef = useRef<WorkbenchTab[]>(openTabs);
  openTabsRef.current = openTabs;
  const activeTabIdRef = useRef<string>(activeTabId);
  activeTabIdRef.current = activeTabId;

  const [tabActivities, setTabActivities] = useState<Record<string, TabActivity>>({});
  const tabActivitiesRef = useRef<Record<string, TabActivity>>(tabActivities);
  tabActivitiesRef.current = tabActivities;

  const [terminalActivity, setTerminalActivityState] = useState<TabActivity | null>(null);
  const terminalActivityRef = useRef<TabActivity | null>(terminalActivity);
  terminalActivityRef.current = terminalActivity;

  const setTerminalActivity = useCallback((activity: TabActivity | null) => {
    const next = activity && activity.active ? activity : null;
    terminalActivityRef.current = next;
    setTerminalActivityState((cur) => {
      if (!next) return cur ? null : cur;
      if (
        cur &&
        cur.active === next.active &&
        cur.label === next.label &&
        cur.tone === next.tone &&
        cur.confirmCloseMsg === next.confirmCloseMsg
      ) {
        return cur;
      }
      return next;
    });
  }, []);

  const setTabActivity = useCallback((tabIdOrPath: string, activity: TabActivity | null) => {
    const key = tabIdOrPath.startsWith('tab-') ? tabIdOrPath : tabKeyForPath(tabIdOrPath);
    setTabActivities((prev) => {
      const cur = prev[key];
      if (!activity || !activity.active) {
        if (!cur) return prev;
        const next = { ...prev };
        delete next[key];
        tabActivitiesRef.current = next;
        return next;
      }
      if (
        cur &&
        cur.active === activity.active &&
        cur.label === activity.label &&
        cur.tone === activity.tone &&
        cur.confirmCloseMsg === activity.confirmCloseMsg
      ) {
        return prev;
      }
      const next = { ...prev, [key]: activity };
      tabActivitiesRef.current = next;
      return next;
    });
  }, []);

  // Custom pinned tools on Home Overview
  const defaultPinnedIds = isTauriNative() ? DEFAULT_NATIVE_PINNED_IDS : DEFAULT_WEB_PINNED_IDS;
  const [pinnedToolIds, setPinnedToolIdsState] = useState<string[]>(() => {
    const saved = readStorage<string[] | null>(PINNED_TOOLS_KEY, null);
    if (Array.isArray(saved) && saved.length > 0) {
      const valid = saved.filter((id) => id === 'probe' || Boolean(findTool(id)));
      if (valid.length > 0) return valid;
    }
    return defaultPinnedIds;
  });

  const setPinnedToolIds = useCallback((ids: string[]) => {
    const deduped: string[] = [];
    for (const id of ids) {
      if ((id === 'probe' || Boolean(findTool(id))) && !deduped.includes(id)) {
        deduped.push(id);
      }
    }
    setPinnedToolIdsState(deduped);
    writeStorage(PINNED_TOOLS_KEY, deduped);
  }, []);

  const isToolPinned = useCallback((id: string) => pinnedToolIds.includes(id), [pinnedToolIds]);

  const togglePinTool = useCallback((id: string) => {
    if (id !== 'probe' && !findTool(id)) return;
    setPinnedToolIdsState((prev) => {
      const next = prev.includes(id) ? prev.filter((x) => x !== id) : [...prev, id];
      writeStorage(PINNED_TOOLS_KEY, next);
      return next;
    });
  }, []);

  const resetPinnedToolIds = useCallback(() => {
    const defaults = isTauriNative() ? DEFAULT_NATIVE_PINNED_IDS : DEFAULT_WEB_PINNED_IDS;
    setPinnedToolIdsState(defaults);
    writeStorage(PINNED_TOOLS_KEY, defaults);
  }, []);

  // Keep active tab's displayed route in sync when route state changes via popstate/goBack
  const syncActiveTabRoute = useCallback((nextPath: string, nextQuery: string, nextMod?: string) => {
    const norm = nextPath && nextPath.startsWith('/') ? nextPath : `/${nextPath || ''}`;
    const curId = activeTabIdRef.current;
    const meta = describeRouteTab(norm, nextMod);
    setOpenTabs((prev) => {
      const next = prev.map((t) =>
        t.id === curId
          ? { ...t, key: meta.key, path: norm, query: nextQuery, moduleFilter: nextMod, title: meta.title, iconId: meta.iconId }
          : t,
      );
      openTabsRef.current = next;
      return next;
    });
  }, []);

  // Global background outage monitor (survives route navigation!)
  const [monitorRunning, setMonitorRunning] = useState(false);
  const [monitorTargets, setMonitorTargetsState] = useState<MonitorTargetInput[]>(() =>
    readStorage<MonitorTargetInput[]>(MONITOR_TARGETS_KEY, DEFAULT_MONITOR_TARGETS),
  );
  const [monitorConfig, setMonitorConfigState] = useState<MonitorConfig>(() => ({
    ...DEFAULT_MONITOR_CFG,
    ...readStorage<Partial<MonitorConfig>>(MONITOR_CFG_KEY, {}),
  }));
  const [monitorStates, setMonitorStates] = useState<Record<string, MonitorTargetState>>({});
  const [monitorAlerts, setMonitorAlerts] = useState<MonitorAlertLog[]>([]);
  const monitorTargetsRef = useRef(monitorTargets);
  const monitorConfigRef = useRef(monitorConfig);
  const monitorStatesRef = useRef(monitorStates);
  monitorTargetsRef.current = monitorTargets;
  monitorConfigRef.current = monitorConfig;
  monitorStatesRef.current = monitorStates;

  const setMonitorTargets = useCallback((next: MonitorTargetInput[]) => {
    setMonitorTargetsState(next);
    writeStorage(MONITOR_TARGETS_KEY, next);
  }, []);

  const setMonitorConfig = useCallback((patch: Partial<MonitorConfig>) => {
    setMonitorConfigState((prev) => {
      const next = { ...prev, ...patch };
      writeStorage(MONITOR_CFG_KEY, next);
      return next;
    });
  }, []);

  const clearMonitorAlerts = useCallback(() => setMonitorAlerts([]), []);

  const runMonitorOnce = useCallback(async () => {
    if (!isTauriNative()) return;
    const list = monitorTargetsRef.current;
    if (list.length === 0) return;
    try {
      const samples: MonitorSampleResult[] = await nativeBridge.monitorTick(list);
      const nowStr = new Date().toLocaleTimeString('zh-CN', { hour12: false });
      const cfg = monitorConfigRef.current;
      const prevMap = monitorStatesRef.current;
      const nextMap: Record<string, MonitorTargetState> = {};
      const newLogs: MonitorAlertLog[] = [];

      for (const target of list) {
        const sample = samples.find((s) => s.id === target.id);
        const prev = prevMap[target.id];
        if (!sample) {
          if (prev) nextMap[target.id] = prev;
          continue;
        }
        const totalChecks = (prev?.totalChecks ?? 0) + 1;
        const failedChecks = (prev?.failedChecks ?? 0) + (sample.ok ? 0 : 1);
        const consecutiveFails = sample.ok ? 0 : (prev?.consecutiveFails ?? 0) + 1;
        let alerted = prev?.alerted ?? false;

        if (!sample.ok && consecutiveFails >= cfg.failThreshold && !alerted) {
          alerted = true;
          const msg = `${target.target}${target.port ? `:${target.port}` : ''} 连续 ${consecutiveFails} 次探测失败（${sample.message}）`;
          let webhookStatus: string | undefined;
          if (cfg.webhookEnabled && cfg.webhookUrl.trim()) {
            try {
              const wr = await nativeBridge.sendWebhook({
                channel: cfg.webhookChannel,
                url: cfg.webhookUrl.trim(),
                title: `掉线告警：${target.name}`,
                message: `${msg}\n时间：${nowStr}`,
              });
              webhookStatus = wr.ok ? `Webhook HTTP ${wr.status}` : `Webhook 失败 (${wr.status})`;
            } catch (e) {
              webhookStatus = `Webhook 异常：${e instanceof Error ? e.message : String(e)}`;
            }
          }
          newLogs.push({
            id: `${Date.now()}_${target.id}`,
            time: nowStr,
            targetName: target.name,
            level: 'down',
            message: msg,
            webhookStatus,
          });
        } else if (sample.ok && alerted) {
          alerted = false;
          const msg = `${target.target}${target.port ? `:${target.port}` : ''} 已恢复在线（${sample.rttMs != null ? `${sample.rttMs} ms` : sample.statusLabel}）`;
          let webhookStatus: string | undefined;
          if (cfg.webhookEnabled && cfg.webhookUrl.trim()) {
            try {
              const wr = await nativeBridge.sendWebhook({
                channel: cfg.webhookChannel,
                url: cfg.webhookUrl.trim(),
                title: `恢复通知：${target.name}`,
                message: `${msg}\n时间：${nowStr}`,
              });
              webhookStatus = wr.ok ? `Webhook HTTP ${wr.status}` : `Webhook 失败 (${wr.status})`;
            } catch {
              webhookStatus = 'Webhook 发送异常';
            }
          }
          newLogs.push({
            id: `${Date.now()}_${target.id}_ok`,
            time: nowStr,
            targetName: target.name,
            level: 'recovered',
            message: msg,
            webhookStatus,
          });
        }

        nextMap[target.id] = {
          target,
          lastOk: sample.ok,
          lastRttMs: sample.rttMs,
          lastStatus: sample.statusLabel,
          lastMessage: sample.message,
          lastCheckedAt: nowStr,
          totalChecks,
          failedChecks,
          consecutiveFails,
          alerted,
        };
      }
      setMonitorStates(nextMap);
      if (newLogs.length > 0) {
        setMonitorAlerts((prev) => [...newLogs, ...prev].slice(0, 100));
        if (cfg.audioAlert) {
          const hasDown = newLogs.some((item) => item.level === 'down');
          playPingCue(hasDown ? 'down' : 'recover');
        }
        if (cfg.voiceAlert) {
          const first = newLogs[0];
          speakPingAnnouncement(
            first.level === 'down' ? `${first.targetName} 已掉线` : `${first.targetName} 已恢复在线`,
          );
        }
        for (const item of newLogs) {
          if (item.level === 'down') {
            sonnerToast.error(`掉线告警：${item.targetName}`, { description: item.message, duration: 6000 });
            if (cfg.desktopNotify) {
              void nativeBridge.sendOsNotification(`NetPulse 掉线告警：${item.targetName}`, item.message, true).catch(() => {});
            }
          } else {
            sonnerToast.success(`恢复在线：${item.targetName}`, { description: item.message });
            if (cfg.desktopNotify) {
              void nativeBridge.sendOsNotification(`NetPulse 恢复通知：${item.targetName}`, item.message, false).catch(() => {});
            }
          }
        }
      }
    } catch {
      // keep loop alive on transient errors
    }
  }, []);

  useEffect(() => {
    if (!monitorRunning) return;
    void runMonitorOnce();
    const id = window.setInterval(() => {
      void runMonitorOnce();
    }, Math.max(5, monitorConfig.intervalSec) * 1000);
    return () => window.clearInterval(id);
  }, [monitorRunning, monitorConfig.intervalSec, runMonitorOnce]);

  // Sync desktop tray close behavior on boot + keep tray status & tooltip live with background monitor
  useEffect(() => {
    if (!isTauriNative()) return;
    const saved = readStorage<boolean>('np_v3_close_to_tray', false);
    void nativeBridge.traySetCloseBehavior(saved).catch(() => {});
  }, []);

  useEffect(() => {
    if (!isTauriNative()) return;
    const okCount = monitorTargets.filter((t) => monitorStates[t.id]?.lastOk === true).length;
    const downCount = monitorTargets.filter((t) => monitorStates[t.id]?.lastOk === false).length;
    const summary = monitorRunning
      ? downCount > 0
        ? `后台监控：告警 (${downCount} 异常 / ${okCount} 在线)`
        : `后台监控：运行中 (${okCount}/${monitorTargets.length} 在线)`
      : '后台监控：待机';
    const tooltip = monitorRunning
      ? `NetPulse v3.0 — ${summary}`
      : 'NetPulse v3.0 — 就绪';
    void nativeBridge.trayUpdateStatus(tooltip, summary, downCount > 0).catch(() => {});
  }, [monitorRunning, monitorTargets, monitorStates]);

  const startMonitor = useCallback(() => setMonitorRunning(true), []);
  const stopMonitor = useCallback(() => setMonitorRunning(false), []);

  // Global cached Overview snapshot (runs once on boot; never re-fetches when returning from tools!)
  const [overview, setOverview] = useState<OverviewSnapshot>({
    ipv4: null,
    ipv6: null,
    geo: null,
    sysInfo: null,
    updatedAt: null,
  });
  const [overviewLoading, setOverviewLoading] = useState<boolean>(true);
  const overviewInFlightRef = useRef(false);
  const overviewBootedRef = useRef(false);

  const refreshOverview = useCallback(async () => {
    if (overviewInFlightRef.current) return;
    overviewInFlightRef.current = true;
    setOverviewLoading(true);
    try {
      const native = isTauriNative();
      const [v4, v6, sys] = await Promise.all([
        detectPublicIp(4),
        detectPublicIp(6),
        native ? nativeBridge.systemInfo().catch(() => null) : Promise.resolve(null),
      ]);
      let geoInfo: PublicIpInfo | null = null;
      if (v4 || v6) {
        const info = await lookupIpGeo((v4 || v6)!);
        geoInfo = info.error ? null : info;
      }
      setOverview({
        ipv4: v4,
        ipv6: v6,
        geo: geoInfo,
        sysInfo: sys,
        updatedAt: new Date().toLocaleTimeString('zh-CN', { hour12: false }),
      });
    } finally {
      overviewInFlightRef.current = false;
      setOverviewLoading(false);
    }
  }, []);

  useEffect(() => {
    if (overviewBootedRef.current) return;
    overviewBootedRef.current = true;
    void refreshOverview();
  }, [refreshOverview]);

  const hasUnseenToolBadge = useCallback(
    (tool: WebToolMeta) => Boolean(tool.badgeRev && seenToolBadges[tool.id] !== tool.badgeRev),
    [seenToolBadges],
  );

  const markToolBadgeSeen = useCallback((toolId: string) => {
    const meta = WEB_TOOLS.find((t) => t.id === toolId);
    if (!meta?.badgeRev) return;
    const rev = meta.badgeRev;
    setSeenToolBadges((prev) => {
      if (prev[toolId] === rev) return prev;
      const next = { ...prev, [toolId]: rev };
      writeStorage(SEEN_TOOL_BADGES_KEY, next);
      return next;
    });
  }, []);

  useEffect(() => {
    if (route.path.startsWith('/tools/')) {
      const toolId = route.path.slice('/tools/'.length).split('/')[0];
      if (toolId) markToolBadgeSeen(toolId);
    }
  }, [route.path, markToolBadgeSeen]);

  useEffect(() => {
    document.documentElement.setAttribute('data-theme', theme);
    writeStorage('np_web_theme', theme);
    const isDark = theme === 'dark';
    const themeColor = isDark ? '#121c31' : '#ffffff';
    let meta = document.querySelector<HTMLMetaElement>('meta[name="theme-color"]');
    if (!meta) {
      meta = document.createElement('meta');
      meta.name = 'theme-color';
      document.head.appendChild(meta);
    }
    meta.content = themeColor;
    try {
      const bridge = (window as unknown as { NetPulseAndroid?: { setSystemBarTheme?: (dark: boolean) => void } }).NetPulseAndroid;
      bridge?.setSystemBarTheme?.(isDark);
    } catch {
      // ignore non-Android platforms
    }
  }, [theme]);

  useEffect(() => {
    document.documentElement.lang = locale;
    writeStorage('np_v3_locale', locale);
  }, [locale]);

  useEffect(() => {
    document.documentElement.setAttribute('data-density', density);
    writeStorage('np_v3_density', density);
  }, [density]);

  useEffect(() => {
    writeStorage('np_web_privacy', privacy);
  }, [privacy]);

  useEffect(() => {
    if ('scrollRestoration' in window.history) {
      window.history.scrollRestoration = 'manual';
    }
    const h = parseHash();
    window.history.replaceState({ npRoot: true, path: h.path, moduleFilter: h.moduleFilter }, '', hashOf(h.path, h.moduleFilter));

    const onPopOrHash = () => {
      if (ignoreNextPopRef.current) {
        ignoreNextPopRef.current = false;
        return;
      }
      const curTabId = activeTabIdRef.current;
      const curAct = tabActivitiesRef.current[curTabId];
      const curIsLiveTerm =
        tabKeyForPath(routeRef.current.path) === '/tools/terminal' &&
        Boolean(terminalActivityRef.current?.active);
      const stack = navStackRef.current;
      if (stack.length > 0) {
        const prev = stack[stack.length - 1];
        const nextStack = stack.slice(0, -1);
        navStackRef.current = nextStack;
        setNavStack(nextStack);
        pushedDepthRef.current = Math.max(0, pushedDepthRef.current - 1);
        if ((curAct?.active || curIsLiveTerm) && tabKeyForPath(routeRef.current.path) !== tabKeyForPath(prev.path)) {
          const existing = openTabsRef.current.find(
            (t) => t.id !== curTabId && t.key === tabKeyForPath(prev.path) && t.moduleFilter === prev.moduleFilter,
          );
          if (existing) {
            activeTabIdRef.current = existing.id;
            setActiveTabId(existing.id);
          } else {
            const id = `tab-${tabSeqRef.current++}`;
            const created = createWorkspaceTab(id, prev.path, '', prev.moduleFilter);
            const nextTabs = [...openTabsRef.current, created];
            openTabsRef.current = nextTabs;
            setOpenTabs(nextTabs);
            activeTabIdRef.current = id;
            setActiveTabId(id);
          }
          setRoute({ path: prev.path, query: '', moduleFilter: prev.moduleFilter });
          restoreScrollPosition(prev.scrollY);
          return;
        }
        setRoute({ path: prev.path, query: '', moduleFilter: prev.moduleFilter });
        syncActiveTabRoute(prev.path, '', prev.moduleFilter);
        restoreScrollPosition(prev.scrollY);
        return;
      }
      const next = parseHash();
      if ((curAct?.active || curIsLiveTerm) && tabKeyForPath(routeRef.current.path) !== tabKeyForPath(next.path)) {
        const existing = openTabsRef.current.find(
          (t) => t.id !== curTabId && t.key === tabKeyForPath(next.path) && t.moduleFilter === next.moduleFilter,
        );
        if (existing) {
          activeTabIdRef.current = existing.id;
          setActiveTabId(existing.id);
        } else {
          const id = `tab-${tabSeqRef.current++}`;
          const created = createWorkspaceTab(id, next.path, '', next.moduleFilter);
          const nextTabs = [...openTabsRef.current, created];
          openTabsRef.current = nextTabs;
          setOpenTabs(nextTabs);
          activeTabIdRef.current = id;
          setActiveTabId(id);
        }
        setRoute((prev) => ({
          path: next.path,
          query: next.path === prev.path ? prev.query : '',
          moduleFilter: next.moduleFilter,
        }));
        const savedY = scrollMapRef.current.get(routeKeyOf(next.path, next.moduleFilter)) ?? 0;
        restoreScrollPosition(savedY);
        return;
      }
      setRoute((prev) => ({
        path: next.path,
        query: next.path === prev.path ? prev.query : '',
        moduleFilter: next.moduleFilter,
      }));
      syncActiveTabRoute(next.path, '', next.moduleFilter);
      const savedY = scrollMapRef.current.get(routeKeyOf(next.path, next.moduleFilter)) ?? 0;
      restoreScrollPosition(savedY);
    };

    window.addEventListener('popstate', onPopOrHash);
    return () => window.removeEventListener('popstate', onPopOrHash);
  }, [syncActiveTabRoute]);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if ((e.metaKey || e.ctrlKey) && !e.altKey && e.key.toLowerCase() === 'k') {
        // Leave plain Ctrl+K free for CLI "kill to end of line" when terminal canvas is focused
        // (macOS Cmd+K still toggles the command palette cleanly).
        if (e.ctrlKey && !e.metaKey && isTerminalFocusedElement(document.activeElement)) return;
        e.preventDefault();
        setPaletteOpen((v) => !v);
      } else if (e.key === 'Escape') {
        setPaletteOpen(false);
      }
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, []);

  const toast = useCallback((msg: string) => {
    setToastMsg(null);
    if (/(失败|超限|超过|错误|无效|异常|禁止|未找到)/.test(msg)) {
      sonnerToast.error(msg);
    } else if (/(警告|告警|请先|请输入|请填写|无法|再按一次)/.test(msg)) {
      sonnerToast.warning(msg);
    } else if (/(已复制|已保存|已导出|已恢复|已连接|已完成|已更新|已添加|已新增|已载入|已清空|已切换|已应用)/.test(msg)) {
      sonnerToast.success(msg);
    } else {
      sonnerToast(msg);
    }
  }, []);

  const setViewMode = useCallback((m: ViewMode) => {
    setViewModeState(m);
    writeStorage('np_web_view', m);
  }, []);

  const activateTab = useCallback((tabId: string) => {
    const target = openTabsRef.current.find((t) => t.id === tabId);
    if (!target) return;
    scrollMapRef.current.set(routeKeyOf(routeRef.current.path, routeRef.current.moduleFilter), window.scrollY);
    activeTabIdRef.current = target.id;
    setActiveTabId(target.id);
    setRoute({ path: target.path, query: target.query, moduleFilter: target.moduleFilter });
    window.history.replaceState(
      { npRoot: true, path: target.path, moduleFilter: target.moduleFilter },
      '',
      hashOf(target.path, target.moduleFilter),
    );
    const savedY = scrollMapRef.current.get(routeKeyOf(target.path, target.moduleFilter)) ?? 0;
    restoreScrollPosition(savedY);
  }, []);

  const openNewTab = useCallback((path = '/new-tab', opts?: { query?: string; moduleFilter?: string }) => {
    const norm = path.startsWith('/') ? path : `/${path}`;
    const id = `tab-${tabSeqRef.current++}`;
    const created = createWorkspaceTab(id, norm, opts?.query ?? '', opts?.moduleFilter);
    const nextTabs = [...openTabsRef.current, created];
    if (nextTabs.length > 14) {
      const evictIdx = nextTabs.findIndex(
        (t) => t.id !== id && !tabActivitiesRef.current[t.id]?.active,
      );
      if (evictIdx >= 0) nextTabs.splice(evictIdx, 1);
    }
    openTabsRef.current = nextTabs;
    setOpenTabs(nextTabs);
    activeTabIdRef.current = id;
    setActiveTabId(id);
    setRoute({ path: created.path, query: created.query, moduleFilter: created.moduleFilter });
    window.history.replaceState(
      { npRoot: true, path: created.path, moduleFilter: created.moduleFilter },
      '',
      hashOf(created.path, created.moduleFilter),
    );
    window.scrollTo({ top: 0, behavior: 'instant' as ScrollBehavior });
  }, []);

  const navigate = useCallback((path: string, opts?: { query?: string; moduleFilter?: string; root?: boolean; newTab?: boolean }) => {
    const norm = path.startsWith('/') ? path : `/${path}`;
    if (opts?.newTab) {
      openNewTab(norm, { query: opts.query, moduleFilter: opts.moduleFilter });
      return;
    }

    const cur = routeRef.current;
    const curKey = routeKeyOf(cur.path, cur.moduleFilter);
    const nextKey = routeKeyOf(norm, opts?.moduleFilter);
    const curScrollY = window.scrollY;
    scrollMapRef.current.set(curKey, curScrollY);

    if (curKey === nextKey) {
      if (opts?.query) {
        setRoute({ path: norm, query: opts.query, moduleFilter: opts?.moduleFilter });
        syncActiveTabRoute(norm, opts.query, opts?.moduleFilter);
      } else if (opts?.root) {
        window.scrollTo({ top: 0, behavior: 'smooth' });
      }
      return;
    }

    // Active-session protection: if the current tab holds live running sessions (e.g. Terminal SSH/Telnet,
    // running MTR or Bench), NEVER overwrite & destroy it when clicking another page! Switch to an existing
    // tab showing the destination or open a new tab cleanly so live sessions stay 100% alive.
    const curTabId = activeTabIdRef.current;
    const curAct = tabActivitiesRef.current[curTabId];
    const curIsLiveTerminal =
      tabKeyForPath(cur.path) === '/tools/terminal' && Boolean(terminalActivityRef.current?.active);
    const normBase = tabKeyForPath(norm);
    if ((curAct?.active || curIsLiveTerminal) && tabKeyForPath(cur.path) !== normBase) {
      const existing = openTabsRef.current.find(
        (t) => t.id !== curTabId && t.key === normBase && t.moduleFilter === opts?.moduleFilter,
      );
      if (existing) {
        activateTab(existing.id);
        return;
      }
      const idleReusable = openTabsRef.current.find(
        (t) => t.id !== curTabId && !tabActivitiesRef.current[t.id]?.active && t.path === '/new-tab',
      );
      if (idleReusable) {
        activeTabIdRef.current = idleReusable.id;
        setActiveTabId(idleReusable.id);
        syncActiveTabRoute(norm, opts?.query ?? '', opts?.moduleFilter);
        setRoute({ path: norm, query: opts?.query ?? '', moduleFilter: opts?.moduleFilter });
        window.history.replaceState({ npRoot: true, path: norm, moduleFilter: opts?.moduleFilter }, '', hashOf(norm, opts?.moduleFilter));
        window.scrollTo({ top: 0, behavior: 'instant' as ScrollBehavior });
        return;
      }
      openNewTab(norm, { query: opts?.query, moduleFilter: opts?.moduleFilter });
      return;
    }

    // Terminal is hosted in a permanent app-level keep-alive layer: always reuse an existing
    // Terminal workspace tab instead of opening a blank duplicate!
    if (normBase === '/tools/terminal') {
      const existingTermTab = openTabsRef.current.find((t) => t.key === '/tools/terminal');
      if (existingTermTab && existingTermTab.id !== curTabId) {
        activateTab(existingTermTab.id);
        return;
      }
    }

    const hashTarget = hashOf(norm, opts?.moduleFilter);
    syncActiveTabRoute(norm, opts?.query ?? '', opts?.moduleFilter);

    if (opts?.root) {
      navStackRef.current = [];
      setNavStack([]);
      pushedDepthRef.current = 0;
      setRoute({ path: norm, query: opts?.query ?? '', moduleFilter: opts?.moduleFilter });
      window.history.replaceState({ npRoot: true, path: norm, moduleFilter: opts?.moduleFilter }, '', hashTarget);
      window.scrollTo({ top: 0, behavior: 'instant' as ScrollBehavior });
      return;
    }

    const entry: NavStackEntry = {
      path: cur.path,
      moduleFilter: cur.moduleFilter,
      scrollY: curScrollY,
    };
    const nextStack = [...navStackRef.current.slice(-24), entry];
    navStackRef.current = nextStack;
    setNavStack(nextStack);
    pushedDepthRef.current += 1;
    setRoute({ path: norm, query: opts?.query ?? '', moduleFilter: opts?.moduleFilter });
    window.history.pushState(
      { npSub: true, depth: pushedDepthRef.current, path: norm, moduleFilter: opts?.moduleFilter },
      '',
      hashTarget,
    );
    window.scrollTo({ top: 0, behavior: 'instant' as ScrollBehavior });
  }, [activateTab, openNewTab, syncActiveTabRoute]);

  // Helper used by goBack & popstate so back navigation NEVER overwrites an active-session tab
  const switchOrSyncBackRoute = useCallback(
    (destPath: string, destMod: string | undefined, scrollY: number, syncHistory: () => void) => {
      const curTabId = activeTabIdRef.current;
      const curAct = tabActivitiesRef.current[curTabId];
      const curIsLiveTerm =
        tabKeyForPath(routeRef.current.path) === '/tools/terminal' &&
        Boolean(terminalActivityRef.current?.active);
      const destBase = tabKeyForPath(destPath);

      if ((curAct?.active || curIsLiveTerm) && tabKeyForPath(routeRef.current.path) !== destBase) {
        const existing = openTabsRef.current.find(
          (t) => t.id !== curTabId && t.key === destBase && t.moduleFilter === destMod,
        );
        if (existing) {
          activateTab(existing.id);
          restoreScrollPosition(scrollY);
          return;
        }
        openNewTab(destPath, { moduleFilter: destMod });
        restoreScrollPosition(scrollY);
        return;
      }

      setRoute({ path: destPath, query: '', moduleFilter: destMod });
      syncActiveTabRoute(destPath, '', destMod);
      syncHistory();
      restoreScrollPosition(scrollY);
    },
    [activateTab, openNewTab, syncActiveTabRoute],
  );

  const goBackInternal = useCallback((): 'handled' | 'top-level' => {
    if (paletteOpenRef.current) {
      setPaletteOpen(false);
      return 'handled';
    }
    const stack = navStackRef.current;
    if (stack.length > 0) {
      const prev = stack[stack.length - 1];
      const nextStack = stack.slice(0, -1);
      navStackRef.current = nextStack;
      setNavStack(nextStack);
      const targetHash = hashOf(prev.path, prev.moduleFilter);
      switchOrSyncBackRoute(prev.path, prev.moduleFilter, prev.scrollY, () => {
        if (pushedDepthRef.current > 0) {
          pushedDepthRef.current -= 1;
          ignoreNextPopRef.current = true;
          window.history.back();
        } else {
          window.history.replaceState(
            { npRoot: true, path: prev.path, moduleFilter: prev.moduleFilter },
            '',
            targetHash,
          );
        }
      });
      return 'handled';
    }
    const cur = routeRef.current;
    if (!isPeerRootRoute(cur.path, cur.moduleFilter)) {
      const fallbackPath = cur.path.startsWith('/tools/') || cur.path === '/toolbox' ? '/toolbox' : '/';
      const savedY = scrollMapRef.current.get(routeKeyOf(fallbackPath)) ?? 0;
      switchOrSyncBackRoute(fallbackPath, undefined, savedY, () => {
        window.history.replaceState({ npRoot: true, path: fallbackPath }, '', hashOf(fallbackPath));
      });
      return 'handled';
    }
    return 'top-level';
  }, [switchOrSyncBackRoute]);

  const goBack = useCallback(() => {
    const res = goBackInternal();
    if (res === 'top-level' && routeRef.current.path !== '/') {
      navigate('/', { root: true });
    }
  }, [goBackInternal, navigate]);

  // Listen to cross-window navigation events from popped-out standalone Terminal windows
  useEffect(() => {
    if (!isTauriNative()) return;
    let unlisten: (() => void) | null = null;
    void import('@tauri-apps/api/event')
      .then(({ listen }) =>
        listen<string>('netpulse-navigate', (ev) => {
          const targetPath = typeof ev.payload === 'string' ? ev.payload.trim() : '';
          if (targetPath.startsWith('/')) {
            navigate(targetPath);
          }
        }),
      )
      .then((fn) => {
        unlisten = fn;
      })
      .catch(() => {});
    return () => {
      if (unlisten) unlisten();
    };
  }, [navigate]);

  // Global native external-link interceptor: prevents Android WebView / desktop Tauri
  // from loading external https:// links inside the app WebView or silently dropping APK downloads.
  useEffect(() => {
    if (!isTauriNative()) return;
    const onDocClick = (ev: MouseEvent) => {
      if (ev.defaultPrevented || ev.button !== 0 || ev.metaKey || ev.ctrlKey || ev.shiftKey || ev.altKey) {
        return;
      }
      const target = ev.target as Element | null;
      const anchor = target?.closest?.('a[href]') as HTMLAnchorElement | null;
      if (!anchor) return;
      const rawHref = anchor.getAttribute('href')?.trim() ?? '';
      if (!isSafeExternalUrl(rawHref)) return;
      ev.preventDefault();
      void openExternalUrl(rawHref).then((opened) => {
        if (!opened) {
          toast('未能拉起系统浏览器，请复制链接后在外部浏览器打开');
        }
      });
    };
    document.addEventListener('click', onDocClick, true);
    return () => document.removeEventListener('click', onDocClick, true);
  }, [toast]);

  // Android native back-gesture hook called by MainActivity.kt OnBackPressedCallback
  useEffect(() => {
    const win = window as unknown as { __netpulseHandleBack?: () => 'handled' | 'exit' };
    win.__netpulseHandleBack = () => {
      const res = goBackInternal();
      if (res === 'handled') {
        lastBackPressAtRef.current = 0;
        return 'handled';
      }
      const now = Date.now();
      if (now - lastBackPressAtRef.current < 2000) {
        lastBackPressAtRef.current = 0;
        return 'exit';
      }
      lastBackPressAtRef.current = now;
      toast('再按一次返回桌面');
      return 'handled';
    };
    return () => {
      delete win.__netpulseHandleBack;
    };
  }, [goBackInternal, toast]);

  const closeTab = useCallback((tabId: string) => {
    const prev = openTabsRef.current;
    const idx = prev.findIndex((t) => t.id === tabId);
    if (idx < 0) return;
    const act = tabActivitiesRef.current[tabId];
    if (act?.active && act.confirmCloseMsg) {
      if (!window.confirm(act.confirmCloseMsg)) return;
    }
    if (prev.length === 1) {
      // Closing the sole remaining tab resets it cleanly to Home Overview
      const homeTab = createWorkspaceTab(tabId, '/');
      openTabsRef.current = [homeTab];
      setOpenTabs([homeTab]);
      setRoute({ path: '/', query: '', moduleFilter: undefined });
      window.history.replaceState({ npRoot: true, path: '/' }, '', '#/');
      return;
    }
    const closedTab = prev[idx];
    const nextTabs = prev.filter((t) => t.id !== tabId);
    openTabsRef.current = nextTabs;
    setOpenTabs(nextTabs);
    setTabActivities((cur) => {
      if (!cur[tabId]) return cur;
      const copy = { ...cur };
      delete copy[tabId];
      return copy;
    });
    if (activeTabIdRef.current === tabId) {
      const fallback = nextTabs[Math.max(0, idx - 1)] || nextTabs[0];
      activateTab(fallback.id);
    }
    if (closedTab && closedTab.path !== '/new-tab') {
      sonnerToast(`已关闭标签「${closedTab.title}」`, {
        duration: 5000,
        action: {
          label: '恢复标签',
          onClick: () => {
            const cur = openTabsRef.current;
            if (cur.some((t) => t.id === closedTab.id)) {
              activateTab(closedTab.id);
              return;
            }
            const restored: WorkbenchTab = { ...closedTab, id: `tab-${tabSeqRef.current++}` };
            const copy = [...cur];
            copy.splice(Math.min(idx, copy.length), 0, restored);
            openTabsRef.current = copy;
            setOpenTabs(copy);
            activateTab(restored.id);
          },
        },
      });
    }
  }, [activateTab]);

  const reorderTabs = useCallback((fromId: string, toId: string) => {
    if (fromId === toId) return;
    setOpenTabs((prev) => {
      const oldIdx = prev.findIndex((t) => t.id === fromId);
      const newIdx = prev.findIndex((t) => t.id === toId);
      if (oldIdx < 0 || newIdx < 0) return prev;
      const moved = arrayMove(prev, oldIdx, newIdx);
      openTabsRef.current = moved;
      return moved;
    });
  }, []);

  const closeOtherTabs = useCallback((keepTabId: string) => {
    const prev = openTabsRef.current;
    const kept = prev.filter(
      (t) =>
        t.id === keepTabId ||
        Boolean(tabActivitiesRef.current[t.id]?.confirmCloseMsg && tabActivitiesRef.current[t.id]?.active),
    );
    const finalKept = kept.length > 0 ? kept : [createWorkspaceTab(`tab-${tabSeqRef.current++}`, '/')];
    openTabsRef.current = finalKept;
    setOpenTabs(finalKept);
    if (!finalKept.some((t) => t.id === activeTabIdRef.current)) {
      activateTab(finalKept[0].id);
    }
  }, [activateTab]);

  const setLayoutWidthMode = useCallback((next: LayoutWidthMode) => {
    writeStorage('np_v3_layout_width', next);
    setLayoutWidthModeState(next);
  }, []);
  const setSidebarMode = useCallback((next: SidebarMode) => {
    writeStorage('np_v3_sidebar_mode', next);
    setSidebarModeState(next);
  }, []);
  const cycleSidebarMode = useCallback(() => {
    setSidebarModeState((cur) => {
      const next: SidebarMode = cur === 'full' ? 'rail' : cur === 'rail' ? 'hidden' : 'full';
      writeStorage('np_v3_sidebar_mode', next);
      return next;
    });
  }, []);

  useEffect(() => {
    const onTabShortcut = (e: KeyboardEvent) => {
      const el = document.activeElement as HTMLElement | null;
      const inTerm = isTerminalFocusedElement(el);

      // Ctrl/Cmd + B cycles desktop sidebar collapse (skip inside terminal so tmux/CLI Ctrl+B works!)
      if ((e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey && e.key.toLowerCase() === 'b') {
        if (inTerm) return;
        const tag = el?.tagName?.toLowerCase();
        if (tag === 'input' || tag === 'textarea' || el?.isContentEditable) return;
        e.preventDefault();
        cycleSidebarMode();
        return;
      }

      // Alt+1..9 switches workspace tabs directly (skip when terminal is focused)
      if (e.altKey && !e.ctrlKey && !e.metaKey && !e.shiftKey && e.key >= '1' && e.key <= '9') {
        if (inTerm) return;
        const idx = Number(e.key) - 1;
        const tab = openTabsRef.current[idx];
        if (tab) {
          e.preventDefault();
          activateTab(tab.id);
        }
        return;
      }
      // Ctrl+Tab / Ctrl+Shift+Tab cycles open workspace tabs (skip if typing inside xterm canvas)
      if (e.ctrlKey && !e.metaKey && !e.altKey && e.key === 'Tab') {
        if (inTerm) return;
        const tabs = openTabsRef.current;
        if (tabs.length > 1) {
          e.preventDefault();
          const curIdx = Math.max(0, tabs.findIndex((t) => t.id === activeTabIdRef.current));
          const delta = e.shiftKey ? -1 : 1;
          const next = tabs[(curIdx + delta + tabs.length) % tabs.length];
          if (next) activateTab(next.id);
        }
        return;
      }
      // Ctrl/Cmd + T opens a fresh free-choice New Tab (skip if typing inside xterm canvas)
      if ((e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey && e.key.toLowerCase() === 't') {
        if (inTerm) return;
        e.preventDefault();
        openNewTab('/new-tab');
      }
    };
    window.addEventListener('keydown', onTabShortcut);
    return () => window.removeEventListener('keydown', onTabShortcut);
  }, [activateTab, openNewTab, cycleSidebarMode]);

  const activeRouteDerived = useMemo<RouteState>(() => {
    const active = openTabs.find((t) => t.id === activeTabId);
    return active ? { path: active.path, query: active.query, moduleFilter: active.moduleFilter } : route;
  }, [openTabs, activeTabId, route]);

  const canGoBack = navStack.length > 0 || !isPeerRootRoute(activeRouteDerived.path, activeRouteDerived.moduleFilter);

  const toggleTheme = useCallback(() => setTheme((t) => {
    const next = t === 'light' ? 'dark' : 'light';
    writeStorage('np_web_theme', next);
    return next;
  }), []);
  const setLocale = useCallback((next: Locale) => {
    writeStorage('np_v3_locale', next);
    setLocaleState(next);
  }, []);
  const toggleLocale = useCallback(() => setLocaleState((cur) => {
    const next: Locale = cur === 'en' ? 'zh-CN' : 'en';
    writeStorage('np_v3_locale', next);
    return next;
  }), []);
  const setDensity = useCallback((next: UiDensity) => {
    writeStorage('np_v3_density', next);
    setDensityState(next);
  }, []);
  const toggleDensity = useCallback(() => setDensityState((cur) => {
    const next: UiDensity = cur === 'compact' ? 'comfortable' : 'compact';
    writeStorage('np_v3_density', next);
    return next;
  }), []);
  const setExpandPageSubtitle = useCallback((next: boolean) => {
    writeStorage('np_v3_expand_page_subtitle', next);
    setExpandPageSubtitleState(next);
  }, []);
  const toggleExpandPageSubtitle = useCallback(() => setExpandPageSubtitleState((cur) => {
    const next = !cur;
    writeStorage('np_v3_expand_page_subtitle', next);
    return next;
  }), []);
  const togglePrivacy = useCallback(() => setPrivacy((p) => {
    const next = !p;
    writeStorage('np_web_privacy', next);
    return next;
  }), []);

  return (
    <AppContext.Provider
      value={{
        theme,
        toggleTheme,
        locale,
        setLocale,
        toggleLocale,
        density,
        setDensity,
        toggleDensity,
        expandPageSubtitle,
        setExpandPageSubtitle,
        toggleExpandPageSubtitle,
        layoutWidthMode,
        setLayoutWidthMode,
        sidebarMode,
        setSidebarMode,
        cycleSidebarMode,
        privacy,
        togglePrivacy,
        viewMode,
        setViewMode,
        route: activeRouteDerived,
        canGoBack,
        navigate,
        goBack,
        toolboxKeyword,
        setToolboxKeyword,
        toast,
        toastMsg,
        paletteOpen,
        setPaletteOpen,
        hasUnseenToolBadge,
        markToolBadgeSeen,
        monitorRunning,
        monitorTargets,
        monitorStates,
        monitorAlerts,
        monitorConfig,
        setMonitorTargets,
        setMonitorConfig,
        startMonitor,
        stopMonitor,
        runMonitorOnce,
        clearMonitorAlerts,
        overview,
        overviewLoading,
        refreshOverview,
        openTabs,
        activeTabId,
        tabActivities,
        setTabActivity,
        terminalActivity,
        setTerminalActivity,
        openNewTab,
        activateTab,
        closeTab,
        closeOtherTabs,
        reorderTabs,
        pinnedToolIds,
        isToolPinned,
        togglePinTool,
        setPinnedToolIds,
        resetPinnedToolIds,
      }}
    >
      {children}
    </AppContext.Provider>
  );
};

export function useApp(): AppContextValue {
  const ctx = useContext(AppContext);
  if (!ctx) throw new Error('useApp must be used inside AppProvider');
  return ctx;
}

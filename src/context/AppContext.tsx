import React, { createContext, useCallback, useContext, useEffect, useRef, useState } from 'react';
import { WEB_TOOLS, type WebToolMeta } from '../data/tools';
import { readStorage, writeStorage } from '../utils/format';
import { detectPublicIp, lookupIpGeo, type PublicIpInfo } from '../utils/network';
import {
  isTauriNative,
  nativeBridge,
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

export interface MonitorConfig {
  intervalSec: number;
  failThreshold: number;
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
  webhookEnabled: false,
  webhookChannel: 'feishu',
  webhookUrl: '',
};

export type ThemeMode = 'light' | 'dark';
export type ViewMode = 'card' | 'grid' | 'list';

export interface RouteState {
  path: string; // '/', '/probe', '/toolbox', '/desktop', '/tools/dns', '/tools/codec/aes'
  query: string; // optional prefill query from command palette
  moduleFilter?: string;
}

interface AppContextValue {
  theme: ThemeMode;
  toggleTheme: () => void;
  privacy: boolean;
  togglePrivacy: () => void;
  viewMode: ViewMode;
  setViewMode: (m: ViewMode) => void;
  route: RouteState;
  navigate: (path: string, opts?: { query?: string; moduleFilter?: string }) => void;
  goBack: () => void;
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

export const AppProvider: React.FC<{ children: React.ReactNode }> = ({ children }) => {
  const [theme, setTheme] = useState<ThemeMode>(() => {
    const saved = readStorage<string | null>('np_web_theme', null);
    if (saved === 'dark' || saved === 'light') return saved;
    return window.matchMedia?.('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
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
  const [historyStack, setHistoryStack] = useState<string[]>([]);
  const [toastMsg, setToastMsg] = useState<string | null>(null);
  const [paletteOpen, setPaletteOpen] = useState(false);
  const [seenToolBadges, setSeenToolBadges] = useState<Record<string, string>>(() =>
    readStorage<Record<string, string>>(SEEN_TOOL_BADGES_KEY, {}),
  );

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
  }, [theme]);

  useEffect(() => {
    writeStorage('np_web_privacy', privacy);
  }, [privacy]);

  useEffect(() => {
    const onHash = () => {
      const h = parseHash();
      setRoute((prev) => ({
        path: h.path,
        query: h.path === prev.path ? prev.query : '',
        moduleFilter: h.moduleFilter,
      }));
      window.scrollTo({ top: 0, behavior: 'instant' as ScrollBehavior });
    };
    window.addEventListener('hashchange', onHash);
    return () => window.removeEventListener('hashchange', onHash);
  }, []);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') {
        e.preventDefault();
        setPaletteOpen((v) => !v);
      } else if (e.key === 'Escape') {
        setPaletteOpen(false);
      }
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, []);

  const toastTimerRef = React.useRef<number | null>(null);
  const toast = useCallback((msg: string) => {
    setToastMsg(msg);
    if (toastTimerRef.current) window.clearTimeout(toastTimerRef.current);
    toastTimerRef.current = window.setTimeout(() => setToastMsg(null), 2000);
  }, []);

  const setViewMode = useCallback((m: ViewMode) => {
    setViewModeState(m);
    writeStorage('np_web_view', m);
  }, []);

  const navigate = useCallback((path: string, opts?: { query?: string; moduleFilter?: string }) => {
    const norm = path.startsWith('/') ? path : `/${path}`;
    setHistoryStack((prev) => {
      const current = `${route.path}${route.moduleFilter ? `?m=${route.moduleFilter}` : ''}`;
      if (current === `${norm}${opts?.moduleFilter ? `?m=${opts.moduleFilter}` : ''}`) return prev;
      return [...prev.slice(-19), current];
    });
    const hashTarget = opts?.moduleFilter ? `#${norm}?m=${encodeURIComponent(opts.moduleFilter)}` : `#${norm}`;
    setRoute({ path: norm, query: opts?.query ?? '', moduleFilter: opts?.moduleFilter });
    if (window.location.hash !== hashTarget) {
      window.location.hash = hashTarget;
    }
    window.scrollTo({ top: 0, behavior: 'instant' as ScrollBehavior });
  }, [route.path, route.moduleFilter]);

  const goBack = useCallback(() => {
    if (historyStack.length > 0) {
      const target = historyStack[historyStack.length - 1];
      setHistoryStack((prev) => prev.slice(0, -1));
      window.location.hash = `#${target}`;
      return;
    }
    if (route.path.startsWith('/tools/')) {
      navigate('/toolbox');
    } else {
      navigate('/');
    }
  }, [historyStack, route.path, navigate]);

  const toggleTheme = useCallback(() => setTheme((t) => {
    const next = t === 'light' ? 'dark' : 'light';
    writeStorage('np_web_theme', next);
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
        privacy,
        togglePrivacy,
        viewMode,
        setViewMode,
        route,
        navigate,
        goBack,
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

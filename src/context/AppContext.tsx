import React, { createContext, useCallback, useContext, useEffect, useState } from 'react';
import { WEB_TOOLS, type WebToolMeta } from '../data/tools';
import { readStorage, writeStorage } from '../utils/format';

const SEEN_TOOL_BADGES_KEY = 'np_web_seen_tool_badges';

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

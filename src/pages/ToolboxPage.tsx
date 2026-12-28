import React, { useMemo, useState } from 'react';
import {
  Activity,
  ArrowLeft,
  Calculator,
  ChevronRight,
  Compass,
  FilePenLine,
  Globe,
  Pin,
  Puzzle,
  Radar,
  Search,
  Wrench,
  X,
} from 'lucide-react';
import { TOOL_MODULES, WEB_TOOLS, findTool, type ModuleId, type WebToolMeta } from '../data/tools';
import { useApp } from '../context/AppContext';
import { usePlugins } from '../context/PluginContext';
import { useTabScope } from '../context/TabScopeContext';
import { isTauriNative } from '../services/nativeBridge';
import { readStorage, writeStorage } from '../utils/format';
import { localizeModule, localizeTool, tr } from '../utils/i18n';
import { PageHeader, Pill, ToolGlyph } from '../components/ui';

const RECENT_TOOLS_KEY = 'np_v3_recent_tools';
const DEFAULT_RECENT_IDS = ['tls-cert', 'port-scan', 'subnet', 'config-lint'];

const ModuleGlyph: React.FC<{ id: ModuleId; size?: number }> = ({ id, size = 20 }) => {
  const p = { size, strokeWidth: 1.9 };
  switch (id) {
    case 'diag': return <Activity {...p} />;
    case 'scan': return <Radar {...p} />;
    case 'ops': return <Wrench {...p} />;
    case 'debug': return <Compass {...p} />;
    case 'domain': return <Globe {...p} />;
    case 'calc': return <Calculator {...p} />;
  }
};

export const ToolboxPage: React.FC = () => {
  const {
    locale,
    route,
    navigate,
    openNewTab,
    toast,
    hasUnseenToolBadge,
    markToolBadgeSeen,
    toolboxKeyword: kw,
    setToolboxKeyword: setKw,
    isToolPinned,
    togglePinTool,
  } = useApp();
  const { extensions, enabledUiExtensions, isBuiltinEnabled, isToolEnabled, disabledToolIds } = usePlugins();
  const enabledExtCount = extensions.filter((e) => e.enabled).length;
  const textEditorEnabled = isBuiltinEnabled('com.netpulse.text-editor');
  const tabScope = useTabScope();
  const effectiveRoute = tabScope?.tabRoute ?? route;
  const [recentIds, setRecentIds] = useState<string[]>(() => {
    const saved = readStorage<string[]>(RECENT_TOOLS_KEY, DEFAULT_RECENT_IDS);
    return Array.isArray(saved) && saved.length > 0 ? saved : DEFAULT_RECENT_IDS;
  });

  const activeModId = (effectiveRoute.moduleFilter as ModuleId | undefined) || null;
  const activeMod = useMemo(
    () => (activeModId ? TOOL_MODULES.find((m) => m.id === activeModId) ?? null : null),
    [activeModId],
  );
  const isNative = isTauriNative();

  const hasDot = (t: WebToolMeta) => hasUnseenToolBadge(t);

  const allTools = useMemo<WebToolMeta[]>(() => {
    const mapCat = (cat: string): ModuleId => {
      if (cat === 'discover') return 'scan';
      if (cat === 'inspect') return 'debug';
      if (cat === 'diag' || cat === 'scan' || cat === 'ops' || cat === 'debug' || cat === 'domain' || cat === 'calc') {
        return cat;
      }
      return 'ops';
    };
    const base = WEB_TOOLS.filter((t) =>
      (t.id === 'text-editor' ? isBuiltinEnabled('com.netpulse.text-editor') : true) && isToolEnabled(t.id),
    ).map((t) => localizeTool(t, locale));
    const dynamic: WebToolMeta[] = enabledUiExtensions.map((ext) => ({
      id: `ext:${ext.id}`,
      title: ext.name,
      shortTitle: ext.shortTitle,
      subtitle: ext.description || `${tr(locale, '扩展模块', 'Extension')} · v${ext.version}`,
      module: mapCat(ext.category),
      tone: 'accent',
      mode: 'hybrid',
      modeLabel: ext.source === 'dev_dir' ? tr(locale, '开发扩展', 'Dev Ext') : tr(locale, '扩展', 'Ext'),
      keywords: [...ext.keywords, ext.id, 'plugin', 'extension', '扩展'],
    }));
    return [...base, ...dynamic];
  }, [enabledUiExtensions, isBuiltinEnabled, isToolEnabled, locale]);

  const openTool = (e: React.MouseEvent, t: WebToolMeta) => {
    e.preventDefault();
    markToolBadgeSeen(t.id);
    const wantNewTab = e.ctrlKey || e.metaKey;
    if (t.id.startsWith('ext:')) {
      navigate(`/plugin/${encodeURIComponent(t.id.slice(4))}`, { newTab: wantNewTab });
      return;
    }
    setRecentIds((prev) => {
      const next = [t.id, ...prev.filter((id) => id !== t.id)].slice(0, 4);
      writeStorage(RECENT_TOOLS_KEY, next);
      return next;
    });
    navigate(`/tools/${t.id}`, { newTab: wantNewTab });
  };

  const recentTools = useMemo(() => {
    const list: WebToolMeta[] = [];
    for (const id of [...recentIds, ...DEFAULT_RECENT_IDS]) {
      const meta = findTool(id);
      if (meta && !list.some((x) => x.id === meta.id)) {
        list.push(meta);
      }
      if (list.length >= 4) break;
    }
    return list;
  }, [recentIds]);

  const searchHits = useMemo(() => {
    const low = kw.trim().toLowerCase();
    if (!low) return [];
    return allTools.filter(
      (t) =>
        t.title.toLowerCase().includes(low) ||
        t.shortTitle.toLowerCase().includes(low) ||
        t.subtitle.toLowerCase().includes(low) ||
        t.keywords.some((k) => k.toLowerCase().includes(low)),
    );
  }, [kw, allTools]);

  const moduleTools = useMemo(
    () => (activeMod ? allTools.filter((t) => t.module === activeMod.id) : []),
    [activeMod, allTools],
  );

  const searchBox = (
    <div className="row" style={{ gap: 6, flexWrap: 'wrap', alignItems: 'center' }}>
      {disabledToolIds.length > 0 && (
        <button
          type="button"
          className="btn btn-sm"
          onClick={() => navigate('/extensions')}
          title="前往扩展中心恢复或调整已隐藏的内置模块"
        >
          已精简 {disabledToolIds.length} 项 · 管理
        </button>
      )}
      <div style={{ position: 'relative', width: 230, maxWidth: '100%' }}>
        <Search size={14} style={{ position: 'absolute', left: 11, top: 10, color: 'var(--muted)', pointerEvents: 'none' }} />
        <input
          className="input input-sm"
          style={{ width: '100%', height: 34, paddingLeft: 32, paddingRight: kw ? 28 : 10, borderRadius: 10 }}
          value={kw}
          onChange={(e) => setKw(e.target.value)}
          placeholder={tr(locale, `搜索已启用工具 (${allTools.length + 1})...`, `Search enabled tools (${allTools.length + 1})...`)}
        />
        {kw && (
          <button
            type="button"
            onClick={() => setKw('')}
            aria-label="清空搜索"
            style={{
            position: 'absolute',
            right: 6,
            top: 6,
            width: 22,
            height: 22,
            border: 0,
            borderRadius: 6,
            background: 'transparent',
            color: 'var(--muted)',
            display: 'inline-flex',
            alignItems: 'center',
            justifyContent: 'center',
          }}
        >
          <X size={13} />
        </button>
      )}
      </div>
    </div>
  );

  const renderToolCard = (t: WebToolMeta) => {
    const pinned = isToolPinned(t.id);
    return (
      <a
        key={t.id}
        href={`#/tools/${t.id}`}
        className="tool-sub-card"
        onClick={(e) => openTool(e, t)}
        onMouseDown={(e) => {
          if (e.button === 1) {
            e.preventDefault();
            openNewTab(`/tools/${t.id}`);
          }
        }}
      >
        {hasDot(t) && <span className="tool-update-dot" title="近期已升级（点击进入后消除）" aria-label="近期已升级" />}
        <div className="row" style={{ justifyContent: 'space-between', gap: 8 }}>
          <span className={`tool-icon ${t.tone}`}>
            <ToolGlyph id={t.id} size={17} />
          </span>
          <div className="row" style={{ gap: 4, flexShrink: 0 }}>
            <Pill tone={t.mode === 'native' ? 'accent' : t.mode === 'offline' ? 'ok' : 'neutral'} sq>
              {t.mode === 'offline' ? '纯离线' : t.mode === 'native' ? '本地直连' : '联网'}
            </Pill>
            <button
              type="button"
              className={`tool-pin-btn${pinned ? ' pinned' : ''}`}
              title={pinned ? '取消固定到首页概览' : '固定到首页概览'}
              aria-label={pinned ? '取消固定到首页概览' : '固定到首页概览'}
              onClick={(e) => {
                e.preventDefault();
                e.stopPropagation();
                togglePinTool(t.id);
                toast(pinned ? `已从首页取消固定：${t.shortTitle}` : `已固定到首页概览：${t.shortTitle}`);
              }}
            >
              <Pin size={12} />
            </button>
          </div>
        </div>
        <div className="tool-sub-title">{t.title}</div>
        <div className="tool-sub-desc">{t.subtitle}</div>
      </a>
    );
  };

  // 1. Cross-module instant search results
  if (kw.trim()) {
    return (
      <div className="stack">
        <PageHeader
          title="搜索工具"
          subtitle={`匹配「${kw.trim()}」共 ${searchHits.length} 个工具`}
          actions={searchBox}
        />
        {searchHits.length === 0 ? (
          <div className="card">
            <div className="empty-state">没有找到匹配「{kw.trim()}」的工具</div>
          </div>
        ) : (
          <div className="tool-sub-grid">{searchHits.map(renderToolCard)}</div>
        )}
      </div>
    );
  }

  // 2. Level 2: Focused single-module workspace (spacious & zero clutter)
  if (activeMod) {
    const locMod = localizeModule(activeMod, locale);
    return (
      <div className="stack">
        <div className="page-header" style={{ marginBottom: 4 }}>
          <div className="page-header-left" style={{ alignItems: 'center' }}>
            <button
              type="button"
              className="btn btn-sm btn-sq"
              onClick={() => navigate('/toolbox')}
            >
              <ArrowLeft size={14} />
              {tr(locale, '全部模块', 'All Modules')}
            </button>
            <div style={{ minWidth: 0 }}>
              <h1 className="page-title" style={{ fontSize: 18 }}>
                <span
                  style={{
                    width: 9,
                    height: 9,
                    borderRadius: 999,
                    background: `var(--${locMod.tone})`,
                    flexShrink: 0,
                  }}
                />
                {locMod.title}
                <span style={{ fontSize: 12.5, fontWeight: 500, color: 'var(--muted)' }}>
                  {activeMod.id === 'diag' ? moduleTools.length + 1 : moduleTools.length} {tr(locale, '项', 'tools')}
                </span>
              </h1>
              <p className="page-subtitle">{locMod.subtitle}</p>
            </div>
          </div>
          <div className="page-header-actions">{searchBox}</div>
        </div>

        <div className="tool-sub-grid">
          {activeMod.id === 'diag' && (
            <a
              href="#/probe"
              className="tool-sub-card"
              onClick={(e) => {
                e.preventDefault();
                navigate('/probe', { newTab: e.ctrlKey || e.metaKey });
              }}
              onMouseDown={(e) => {
                if (e.button === 1) {
                  e.preventDefault();
                  openNewTab('/probe');
                }
              }}
            >
              <div className="row" style={{ justifyContent: 'space-between', gap: 8 }}>
                <span className="tool-icon accent"><Activity size={17} /></span>
                <div className="row" style={{ gap: 4, flexShrink: 0 }}>
                  <Pill tone="accent" sq>核心诊断</Pill>
                  <button
                    type="button"
                    className={`tool-pin-btn${isToolPinned('probe') ? ' pinned' : ''}`}
                    title={isToolPinned('probe') ? '取消固定到首页概览' : '固定到首页概览'}
                    aria-label={isToolPinned('probe') ? '取消固定到首页概览' : '固定到首页概览'}
                    onClick={(e) => {
                      e.preventDefault();
                      e.stopPropagation();
                      const pinned = isToolPinned('probe');
                      togglePinTool('probe');
                      toast(pinned ? '已从首页取消固定：连通诊断 / MTR' : '已固定到首页概览：连通诊断 / MTR');
                    }}
                  >
                    <Pin size={12} />
                  </button>
                </div>
              </div>
              <div className="tool-sub-title">连通诊断 (Ping / TCPing / MTR)</div>
              <div className="tool-sub-desc">真实 ICMP Ping、任意端口 TCPing 与持续实时多跳 MTR 分析</div>
            </a>
          )}
          {moduleTools.map(renderToolCard)}
        </div>
      </div>
    );
  }

  // 3. Level 1: Ultra-clean 6-module directory (ZERO nested pill walls!)
  return (
    <div className="stack" style={{ gap: 18 }}>
      <PageHeader
        title={tr(locale, '工具箱', 'Toolbox')}
        subtitle={
          isNative
            ? tr(
                locale,
                `${TOOL_MODULES.length} 大功能模块 · 共 ${WEB_TOOLS.length + 1} 个网络诊断与运维工具，点击模块进入专注视图`,
                `${TOOL_MODULES.length} categories · ${WEB_TOOLS.length + 1} network diagnostics and NetOps tools`,
              )
            : tr(
                locale,
                `${TOOL_MODULES.length} 大功能模块 · 共 ${WEB_TOOLS.length + 1} 个网络与开发工具，点击模块进入专注视图`,
                `${TOOL_MODULES.length} categories · ${WEB_TOOLS.length + 1} network & developer tools`,
              )
        }
        actions={searchBox}
      />

      <div className="mod-hub-grid">
        {TOOL_MODULES.map((rawMod) => {
          const m = localizeModule(rawMod, locale);
          const baseCount = WEB_TOOLS.filter((t) => t.module === m.id).length;
          const count = m.id === 'diag' ? baseCount + 1 : baseCount;
          return (
            <button
              key={m.id}
              type="button"
              className="mod-hub-card"
              onClick={() => navigate('/toolbox', { moduleFilter: m.id })}
            >
              <span className={`mod-hub-icon tool-icon ${m.tone}`}>
                <ModuleGlyph id={m.id} size={21} />
              </span>
              <div className="mod-hub-body">
                <div className="mod-hub-head">
                  <span className="mod-hub-title">{m.title}</span>
                  <span className="mod-hub-count">
                    {count} {tr(locale, '个工具', 'tools')}
                    <ChevronRight size={14} />
                  </span>
                </div>
                <div className="mod-hub-desc">{m.subtitle}</div>
              </div>
            </button>
          );
        })}
      </div>

      <section className="mobile-quick-strip" aria-label="移动端快捷入口">
        <button
          type="button"
          className="mobile-quick-card"
          onClick={() => navigate('/extensions')}
        >
          <span className="tool-icon violet" style={{ width: 32, height: 32, borderRadius: 9 }}>
            <Puzzle size={16} />
          </span>
          <div style={{ minWidth: 0, flex: 1, textAlign: 'left' }}>
            <div className="recent-card-title">{tr(locale, '扩展中心', 'Extensions')}</div>
            <div className="recent-card-sub">{tr(locale, `已启用 ${enabledExtCount} 项`, `${enabledExtCount} enabled`)}</div>
          </div>
          <ChevronRight size={14} style={{ color: 'var(--muted)', flexShrink: 0 }} />
        </button>
        {textEditorEnabled && (
          <button
            type="button"
            className="mobile-quick-card"
            onClick={() => navigate('/tools/text-editor')}
          >
            <span className="tool-icon accent" style={{ width: 32, height: 32, borderRadius: 9 }}>
              <FilePenLine size={16} />
            </span>
            <div style={{ minWidth: 0, flex: 1, textAlign: 'left' }}>
              <div className="recent-card-title">{tr(locale, '文本编辑器', 'Text Editor')}</div>
              <div className="recent-card-sub">{tr(locale, '官方配置编辑', 'Official Editor')}</div>
            </div>
            <ChevronRight size={14} style={{ color: 'var(--muted)', flexShrink: 0 }} />
          </button>
        )}
      </section>

      <section className="recent-section">
        <div className="recent-label">{tr(locale, '最近 / 常用直达', 'Recent / Quick Launch')}</div>
        <div className="recent-grid">
          {recentTools.map((rawT) => {
            const t = localizeTool(rawT, locale);
            return (
              <a key={t.id} href={`#/tools/${t.id}`} className="recent-card" onClick={(e) => openTool(e, t)}>
                <span className={`tool-icon ${t.tone}`} style={{ width: 32, height: 32, borderRadius: 9 }}>
                  <ToolGlyph id={t.id} size={15} />
                </span>
                <div style={{ minWidth: 0, flex: 1 }}>
                  <div className="recent-card-title" title={t.title}>{t.title}</div>
                  <div className="recent-card-sub">
                    {t.mode === 'offline' ? tr(locale, '纯离线', 'Offline') : t.mode === 'native' ? tr(locale, '本地直连', 'Native') : tr(locale, '联网', 'Online')}
                  </div>
                </div>
              </a>
            );
          })}
        </div>
      </section>
    </div>
  );
};

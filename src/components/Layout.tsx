import React, { Suspense, lazy, useEffect, useState } from 'react';
import {
  DndContext,
  DragOverlay,
  KeyboardSensor,
  PointerSensor,
  closestCenter,
  useSensor,
  useSensors,
  type DragEndEvent,
  type DragStartEvent,
} from '@dnd-kit/core';
import {
  SortableContext,
  horizontalListSortingStrategy,
  sortableKeyboardCoordinates,
  useSortable,
} from '@dnd-kit/sortable';
import { restrictToHorizontalAxis } from '@dnd-kit/modifiers';
import { CSS } from '@dnd-kit/utilities';
import { Toaster } from 'sonner';
import {
  Activity,
  ArrowLeft,
  BellRing,
  Clock,
  Download,
  Eye,
  EyeOff,
  FilePenLine,
  Home,
  LayoutGrid,
  Moon,
  PanelLeft,
  PanelLeftClose,
  PanelLeftOpen,
  Plus,
  Puzzle,
  Radar,
  Search,
  Settings,
  Sparkles,
  Sun,
  Terminal,
  X,
} from 'lucide-react';
import { isTauriNative } from '../services/nativeBridge';
import {
  TOOL_MODULES,
  WEB_TOOLS,
  WEB_VERSION,
  findModule,
  findTool,
} from '../data/tools';
import { useLatestRelease } from '../hooks/useLatestRelease';
import { useApp, type TabActivity, type WorkbenchTab } from '../context/AppContext';
import { formatClockInZone, useClock } from '../context/ClockContext';
import { usePlugins } from '../context/PluginContext';
import { localizeModule, localizeTool, tr } from '../utils/i18n';
import { Tooltip } from './Tooltip';
import { ToolGlyph } from './ui';

const CommandPalette = lazy(() => import('./CommandPalette').then((m) => ({ default: m.CommandPalette })));

const isMac = typeof navigator !== 'undefined' && /Mac|iPhone|iPad/i.test(navigator.platform || navigator.userAgent);

/** Heavy workbench pages that benefit from 100% full-bleed width on wide / fullscreen monitors. */
const FULL_WIDTH_WORKSPACE_TOOLS = new Set([
  'text-editor',
  'terminal',
  'shark',
  'topology',
  'config-diff',
  'config-lint',
  'log-workbench',
  'codec',
  'regex',
  'ops-calc',
  'api-debug',
  'socket-debug',
  'ws-debug',
  'capture',
  'har',
  'sys-info',
  'assets',
  'reference',
  'vendor-cli',
  'syslog',
  'ip-matrix',
]);

function renderTabIcon(iconId?: string) {
  if (iconId === 'home') return <Home size={13} />;
  if (iconId === 'new-tab') return <Sparkles size={13} />;
  if (iconId === 'probe') return <Activity size={13} />;
  if (iconId === 'toolbox') return <LayoutGrid size={13} />;
  if (iconId === 'settings') return <Settings size={13} />;
  if (iconId === 'extensions') return <Puzzle size={13} />;
  if (iconId === 'desktop') return <Download size={13} />;
  if (iconId) return <ToolGlyph id={iconId} size={13} />;
  return <LayoutGrid size={13} />;
}

const SortableWorkbenchTab: React.FC<{
  tab: WorkbenchTab;
  idx: number;
  isActive: boolean;
  act?: TabActivity;
  canClose: boolean;
  onActivate: () => void;
  onClose: () => void;
}> = ({ tab, idx, isActive, act, canClose, onActivate, onClose }) => {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id: tab.id });
  const style: React.CSSProperties = {
    transform: CSS.Translate.toString(transform),
    transition,
  };

  return (
    <Tooltip
      placement="bottom"
      disabled={isDragging}
      content={
        <div style={{ display: 'flex', flexDirection: 'column', gap: 2 }}>
          <div style={{ fontWeight: 700 }}>
            {tab.title}
            {idx < 9 ? <span className="mono" style={{ opacity: 0.75, marginLeft: 5 }}>(Alt+{idx + 1})</span> : null}
          </div>
          {act?.active && <div style={{ fontSize: 11.5, opacity: 0.9 }}>运行中 · {act.label || '后台保持会话'}</div>}
          <div style={{ fontSize: 11, opacity: 0.72 }}>横向拖动调序 · 中键关闭</div>
        </div>
      }
    >
      <div
        ref={setNodeRef}
        style={style}
        {...attributes}
        {...listeners}
        role="tab"
        aria-selected={isActive}
        className={`wb-tab${isActive ? ' active' : ''}${isDragging ? ' dragging' : ''}`}
        onClick={onActivate}
        onMouseDown={(e) => {
          if (e.button === 1 && canClose) {
            e.preventDefault();
            onClose();
          }
        }}
      >
        <span className="wb-tab-icon">{renderTabIcon(tab.iconId)}</span>
        <span className="wb-tab-title">{tab.title}</span>
        {act?.active && (
          <span className={`wb-tab-badge ${act.tone || 'ok'}`}>
            <span className="wb-tab-dot" />
            {act.label && <span>{act.label}</span>}
          </span>
        )}
        {canClose && (
          <button
            type="button"
            className="wb-tab-close"
            aria-label={`关闭 ${tab.title}`}
            onPointerDown={(e) => e.stopPropagation()}
            onClick={(e) => {
              e.stopPropagation();
              onClose();
            }}
          >
            <X size={11} />
          </button>
        )}
      </div>
    </Tooltip>
  );
};

export const Layout: React.FC<{ children: React.ReactNode }> = ({ children }) => {
  const {
    theme,
    toggleTheme,
    locale,
    toggleLocale,
    layoutWidthMode,
    sidebarMode,
    cycleSidebarMode,
    privacy,
    togglePrivacy,
    route,
    canGoBack,
    navigate,
    goBack,
    paletteOpen,
    setPaletteOpen,
    monitorRunning,
    monitorTargets,
    monitorStates,
    openTabs,
    activeTabId,
    tabActivities,
    terminalActivity,
    openNewTab,
    activateTab,
    closeTab,
    reorderTabs,
  } = useApp();
  const clock = useClock();
  const { extensions, isBuiltinEnabled, isToolEnabled } = usePlugins();
  const enabledExtCount = extensions.filter((e) => e.enabled).length;
  const textEditorEnabled = isBuiltinEnabled('com.netpulse.text-editor') && isToolEnabled('text-editor');
  const visibleToolCount = WEB_TOOLS.filter((t) => isToolEnabled(t.id)).length;
  const topClock = formatClockInZone(clock.nowUtcMs, clock.primaryTz, clock.use12h);

  const [draggingTabId, setDraggingTabId] = useState<string | null>(null);
  const [isMobile, setIsMobile] = useState(() => (typeof window !== 'undefined' ? window.innerWidth < 900 : false));

  useEffect(() => {
    const mq = window.matchMedia('(max-width: 899px)');
    const onChange = () => setIsMobile(mq.matches);
    onChange();
    mq.addEventListener('change', onChange);
    return () => mq.removeEventListener('change', onChange);
  }, []);

  const tabSensors = useSensors(
    useSensor(PointerSensor, { activationConstraint: { distance: 6 } }),
    useSensor(KeyboardSensor, { coordinateGetter: sortableKeyboardCoordinates }),
  );

  const onTabDragStart = (e: DragStartEvent) => setDraggingTabId(String(e.active.id));
  const onTabDragEnd = (e: DragEndEvent) => {
    setDraggingTabId(null);
    const { active, over } = e;
    if (over && active.id !== over.id) {
      reorderTabs(String(active.id), String(over.id));
    }
  };

  const draggingTab = draggingTabId ? openTabs.find((t) => t.id === draggingTabId) : null;

  const isTool = route.path.startsWith('/tools/');
  const toolId = isTool ? route.path.split('/')[2] : '';
  const activeTool = toolId ? findTool(toolId) : undefined;
  const activeModule = activeTool
    ? findModule(activeTool.module)
    : route.moduleFilter
      ? findModule(route.moduleFilter as never)
      : undefined;

  const native = isTauriNative();
  const { liveClientVersion, hasNewerRelease, releaseUrl } = useLatestRelease();
  const isHome = route.path === '/' || route.path === '';
  const isNewTab = route.path === '/new-tab';
  const isProbe = route.path === '/probe';
  const isToolbox = route.path === '/toolbox';
  const isDesktop = route.path === '/desktop';
  const isSettings = route.path === '/settings';
  const isExtensions = route.path === '/extensions';
  const isWorkspaceRoute =
    isProbe ||
    (isTool && FULL_WIDTH_WORKSPACE_TOOLS.has(toolId)) ||
    route.path.startsWith('/plugin/');

  const contentWidthClass =
    layoutWidthMode === 'classic'
      ? 'content-classic'
      : layoutWidthMode === 'full' || isWorkspaceRoute
        ? 'content-full'
        : 'content-wide';

  const shellSidebarClass =
    sidebarMode === 'rail'
      ? ' sidebar-rail'
      : sidebarMode === 'hidden'
        ? ' sidebar-hidden'
        : '';

  const monDown = monitorTargets.filter((t) => monitorStates[t.id]?.lastOk === false).length;
  const monOk = monitorTargets.filter((t) => monitorStates[t.id]?.lastOk === true).length;

  const liveTermTab = openTabs.find((t) => t.path === '/tools/terminal');
  const liveTermAct =
    terminalActivity?.active
      ? terminalActivity
      : liveTermTab && tabActivities[liveTermTab.id]?.active
        ? tabActivities[liveTermTab.id]
        : undefined;

  const navClick = (e: React.MouseEvent, path: string, moduleFilter?: string, root = false) => {
    e.preventDefault();
    const wantNewTab = e.ctrlKey || e.metaKey;
    navigate(path, { moduleFilter, root: wantNewTab ? false : root, newTab: wantNewTab });
  };

  const navMiddleClick = (e: React.MouseEvent, path: string, moduleFilter?: string) => {
    if (e.button === 1) {
      e.preventDefault();
      openNewTab(path, { moduleFilter });
    }
  };

  const mobilePageTitle = isHome
    ? tr(locale, '网络概览', 'Overview')
    : isNewTab
      ? tr(locale, '新标签页', 'New Tab')
      : isProbe
        ? tr(locale, '连通诊断 / MTR', 'Probe / MTR')
        : isSettings
          ? tr(locale, '设置与更新', 'Settings')
          : isExtensions
            ? tr(locale, '扩展中心', 'Extensions')
            : isDesktop
              ? native
                ? tr(locale, '本机能力与下载', 'Native & Downloads')
                : tr(locale, '客户端专属', 'Desktop Client')
              : activeTool
                ? localizeTool(activeTool, locale).shortTitle
                : activeModule
                  ? localizeModule(activeModule, locale).title
                  : tr(locale, '工具箱', 'Toolbox');

  return (
    <div className={`app-shell${shellSidebarClass}`}>
      <aside className="sidebar" aria-label="主导航">
        <a href="#/" className="brand" onClick={(e) => navClick(e, '/', undefined, true)} title="NetPulse">
          <img src="./icon.png" alt="NetPulse" />
          <div className="brand-copy" style={{ minWidth: 0 }}>
            <div className="brand-title">
              NetPulse
              <span className="brand-tag">{native ? 'v3' : 'Web'}</span>
            </div>
            <div className="brand-sub">{tr(locale, '网络诊断与运维工作台', 'NetOps & Diagnostics Workbench')}</div>
          </div>
        </a>

        <nav className="sidebar-nav">
          <div className="nav-group-label">{tr(locale, '常用直达', 'Quick Access')}</div>
          <a
            href="#/"
            className={`nav-item${isHome ? ' active' : ''}`}
            onClick={(e) => navClick(e, '/', undefined, true)}
            onMouseDown={(e) => navMiddleClick(e, '/')}
            title={native ? tr(locale, '网络概览', 'Overview') : tr(locale, '概览与 IPv6', 'Overview & IPv6')}
          >
            <Home size={16} />
            <span className="nav-label">{native ? tr(locale, '网络概览', 'Overview') : tr(locale, '概览与 IPv6', 'Overview & IPv6')}</span>
            {!native && <span className="nav-dot" title={tr(locale, '纯静态在线', 'Static Web')} />}
          </a>
          <a
            href="#/probe"
            className={`nav-item${isProbe ? ' active' : ''}`}
            onClick={(e) => navClick(e, '/probe', undefined, true)}
            onMouseDown={(e) => navMiddleClick(e, '/probe')}
            title={tr(locale, '连通诊断 / MTR', 'Probe / MTR')}
          >
            <Activity size={16} />
            <span className="nav-label">{tr(locale, '连通诊断 / MTR', 'Probe / MTR')}</span>
            <span className="nav-count">{native ? 'MTR' : 'Ping'}</span>
          </a>
          {native && (
            <>
              <a
                href="#/tools/terminal"
                className={`nav-item${toolId === 'terminal' ? ' active' : ''}`}
                onClick={(e) => navClick(e, '/tools/terminal')}
                onMouseDown={(e) => navMiddleClick(e, '/tools/terminal')}
                title={tr(locale, '运维终端', 'Ops Terminal')}
              >
                <Terminal size={16} />
                <span className="nav-label">{tr(locale, '运维终端', 'Ops Terminal')}</span>
                <span className="nav-count" style={liveTermAct?.active ? { color: 'var(--ok)', fontWeight: 700 } : undefined}>
                  {liveTermAct?.active ? liveTermAct.label || tr(locale, '在线', 'Live') : 'SSH'}
                </span>
              </a>
              <a
                href="#/tools/monitor"
                className={`nav-item${toolId === 'monitor' ? ' active' : ''}`}
                onClick={(e) => navClick(e, '/tools/monitor')}
                onMouseDown={(e) => navMiddleClick(e, '/tools/monitor')}
                title={tr(locale, '掉线监控', 'Outage Monitor')}
              >
                <BellRing size={16} />
                <span className="nav-label">{tr(locale, '掉线监控', 'Outage Monitor')}</span>
                <span className="nav-count">
                  {monitorRunning
                    ? monDown > 0
                      ? tr(locale, `${monDown}异常`, `${monDown} Down`)
                      : tr(locale, '运行中', 'Running')
                    : tr(locale, '待机', 'Idle')}
                </span>
              </a>
            </>
          )}
          {textEditorEnabled && (
            <a
              href="#/tools/text-editor"
              className={`nav-item${toolId === 'text-editor' ? ' active' : ''}`}
              onClick={(e) => navClick(e, '/tools/text-editor')}
              onMouseDown={(e) => navMiddleClick(e, '/tools/text-editor')}
              title={tr(locale, '文本编辑器', 'Text Editor')}
            >
              <FilePenLine size={16} />
              <span className="nav-label">{tr(locale, '文本编辑器', 'Text Editor')}</span>
              <span className="nav-count">{tr(locale, '扩展', 'Ext')}</span>
            </a>
          )}

          <div className="nav-group-label">{tr(locale, '功能分类 · 6 类', 'Categories · 6')}</div>
          <a
            href="#/toolbox"
            className={`nav-item${isToolbox && !route.moduleFilter ? ' active' : ''}`}
            onClick={(e) => navClick(e, '/toolbox', undefined, true)}
            onMouseDown={(e) => navMiddleClick(e, '/toolbox')}
            title={tr(locale, '全部工具', 'All Tools')}
          >
            <LayoutGrid size={16} />
            <span className="nav-label">{tr(locale, '全部工具', 'All Tools')}</span>
            <span className="nav-count">{visibleToolCount + 1}</span>
          </a>
          {TOOL_MODULES.map((rawMod) => {
            const m = localizeModule(rawMod, locale);
            const baseCount = WEB_TOOLS.filter((t) => t.module === m.id && isToolEnabled(t.id)).length;
            const displayCount = m.id === 'diag' ? baseCount + 1 : baseCount;
            const active = (isToolbox && route.moduleFilter === m.id) || activeTool?.module === m.id || (m.id === 'diag' && isProbe);
            return (
              <a
                key={m.id}
                href={`#/toolbox?m=${m.id}`}
                className={`nav-item${active ? ' active' : ''}`}
                onClick={(e) => navClick(e, '/toolbox', m.id)}
                onMouseDown={(e) => navMiddleClick(e, '/toolbox', m.id)}
                title={m.title}
              >
                <span
                  className="nav-cat-dot"
                  style={{
                    width: 7,
                    height: 7,
                    borderRadius: 999,
                    background: `var(--${m.tone})`,
                    marginLeft: 4,
                    marginRight: 5,
                    flexShrink: 0,
                  }}
                />
                <span className="nav-label">{m.title}</span>
                <span className="nav-count">{displayCount}</span>
              </a>
            );
          })}

          <div className="nav-group-label">{tr(locale, '系统与更多', 'System & More')}</div>
          <a
            href="#/tools/cutover-clock"
            className={`nav-item${toolId === 'cutover-clock' ? ' active' : ''}`}
            onClick={(e) => navClick(e, '/tools/cutover-clock')}
            onMouseDown={(e) => navMiddleClick(e, '/tools/cutover-clock')}
            title={tr(locale, '割接时钟', 'Cutover Clock')}
          >
            <Clock size={16} />
            <span className="nav-label">{tr(locale, '割接时钟', 'Cutover Clock')}</span>
            <span className="nav-count mono" style={{ fontVariantNumeric: 'tabular-nums' }}>
              {clock.countdown.active ? clock.countdownDisplay.replace(' ', '') : topClock.time.slice(0, 8)}
            </span>
          </a>
          <a
            href="#/extensions"
            className={`nav-item${isExtensions ? ' active' : ''}`}
            onClick={(e) => navClick(e, '/extensions', undefined, true)}
            onMouseDown={(e) => navMiddleClick(e, '/extensions')}
            title={tr(locale, '扩展中心', 'Extensions')}
          >
            <Puzzle size={16} />
            <span className="nav-label">{tr(locale, '扩展中心', 'Extensions')}</span>
            <span className="nav-count">{enabledExtCount}</span>
          </a>
          <a
            href="#/settings"
            className={`nav-item${isSettings ? ' active' : ''}`}
            onClick={(e) => navClick(e, '/settings', undefined, true)}
            onMouseDown={(e) => navMiddleClick(e, '/settings')}
            title={tr(locale, '设置与更新', 'Settings')}
          >
            <Settings size={16} />
            <span className="nav-label">{tr(locale, '设置与更新', 'Settings')}</span>
          </a>
          {!native && (
            <a
              href="#/desktop"
              className={`nav-item${isDesktop ? ' active' : ''}`}
              onClick={(e) => navClick(e, '/desktop')}
              title={tr(locale, '客户端专属', 'Desktop Apps')}
            >
              <Download size={16} />
              <span className="nav-label">{tr(locale, '客户端专属', 'Desktop Apps')}</span>
              <span className="nav-count">{liveClientVersion}</span>
            </a>
          )}
        </nav>

        <div className="sidebar-footer">
          {!native && (
            <a href={releaseUrl} target="_blank" rel="noreferrer" className="sidebar-download">
              <Download size={14} />
              {tr(locale, `下载客户端 ${liveClientVersion}`, `Download ${liveClientVersion}`)}
            </a>
          )}
          <div className="sidebar-meta">
            <span>{native ? tr(locale, '本地直连 · 零上传', 'Local · Offline-First') : tr(locale, '纯静态 · 零上传', 'Static · Zero-Upload')}</span>
            <div className="row" style={{ gap: 6 }}>
              <button
                type="button"
                onClick={toggleLocale}
                title={tr(locale, 'Switch UI to English', '切换界面为简体中文')}
                style={{
                  border: '1px solid var(--border)',
                  background: 'var(--surface-2)',
                  color: 'var(--ink-2)',
                  borderRadius: 6,
                  padding: '1px 5px',
                  fontSize: 10.5,
                  fontWeight: 700,
                }}
              >
                {locale === 'en' ? '中' : 'EN'}
              </button>
              <span className="mono" title={hasNewerRelease ? `最新客户端 ${liveClientVersion}` : `NetPulse ${WEB_VERSION}`}>
                {WEB_VERSION}
              </span>
            </div>
          </div>
        </div>
      </aside>

      <div className="main-col">
        <header className="topbar">
          {canGoBack ? (
            <button type="button" className="topbar-back" onClick={goBack} aria-label="返回上一页">
              <ArrowLeft size={16} />
            </button>
          ) : (
            <img
              src="./icon.png"
              alt="NetPulse"
              className="topbar-back"
              style={{ border: 0, padding: 0, width: 26, height: 26, borderRadius: 7 }}
            />
          )}

          <div className="topbar-mobile-title">{mobilePageTitle}</div>

          {/* Desktop 3-state Sidebar Toggle (full -> rail -> hidden) */}
          <Tooltip
            content={
              sidebarMode === 'full'
                ? tr(locale, `折叠侧边栏为窄图标轨 (${isMac ? '⌘B' : 'Ctrl+B'})`, `Collapse sidebar to rail (${isMac ? '⌘B' : 'Ctrl+B'})`)
                : sidebarMode === 'rail'
                  ? tr(locale, `隐藏侧边栏铺满全屏 (${isMac ? '⌘B' : 'Ctrl+B'})`, `Hide sidebar (${isMac ? '⌘B' : 'Ctrl+B'})`)
                  : tr(locale, `展开完整侧边栏 (${isMac ? '⌘B' : 'Ctrl+B'})`, `Expand sidebar (${isMac ? '⌘B' : 'Ctrl+B'})`)
            }
            placement="bottom"
          >
            <button
              type="button"
              className={`icon-btn sidebar-toggle-btn${sidebarMode !== 'full' ? ' active' : ''}`}
              onClick={cycleSidebarMode}
              aria-label={tr(locale, '切换侧边栏显示', 'Toggle sidebar')}
            >
              {sidebarMode === 'full' ? (
                <PanelLeftClose size={16} />
              ) : sidebarMode === 'rail' ? (
                <PanelLeft size={16} />
              ) : (
                <PanelLeftOpen size={16} />
              )}
            </button>
          </Tooltip>

          {/* Desktop Browser/Terminal-Style Free Workspace Tab Strip (dnd-kit horizontal sortable) */}
          <DndContext
            sensors={tabSensors}
            collisionDetection={closestCenter}
            modifiers={[restrictToHorizontalAxis]}
            onDragStart={onTabDragStart}
            onDragEnd={onTabDragEnd}
            onDragCancel={() => setDraggingTabId(null)}
          >
            <SortableContext items={openTabs.map((t) => t.id)} strategy={horizontalListSortingStrategy}>
              <div className="topbar-tabs" role="tablist" aria-label="自由多标签工作台">
                {openTabs.map((tab, idx) => (
                  <SortableWorkbenchTab
                    key={tab.id}
                    tab={tab}
                    idx={idx}
                    isActive={tab.id === activeTabId}
                    act={tab.key === '/tools/terminal' && terminalActivity?.active ? terminalActivity : tabActivities[tab.id]}
                    canClose={openTabs.length > 1 || tab.path !== '/'}
                    onActivate={() => activateTab(tab.id)}
                    onClose={() => closeTab(tab.id)}
                  />
                ))}
                <Tooltip content={`新建自由标签页 (${isMac ? '⌘T' : 'Ctrl+T'})`} placement="bottom">
                  <button
                    type="button"
                    className="wb-tab-plus"
                    onClick={() => openNewTab('/new-tab')}
                    aria-label="新建自由标签页"
                  >
                    <Plus size={14} />
                  </button>
                </Tooltip>
              </div>
            </SortableContext>
            <DragOverlay>
              {draggingTab ? (
                <div className="wb-tab-overlay">
                  <span className="wb-tab-icon">{renderTabIcon(draggingTab.iconId)}</span>
                  <span>{draggingTab.title}</span>
                </div>
              ) : null}
            </DragOverlay>
          </DndContext>

          <div className="topbar-right">
            {native && liveTermAct?.active && toolId !== 'terminal' && (
              <Tooltip content={tr(locale, '点击切回后台常驻终端会话', 'Return to active background terminal')} placement="bottom">
                <button
                  type="button"
                  className="topbar-pill"
                  onClick={() => {
                    if (liveTermTab) activateTab(liveTermTab.id);
                    else navigate('/tools/terminal');
                  }}
                  style={{
                    borderColor: liveTermAct.tone === 'accent' ? 'var(--accent)' : 'var(--ok)',
                    color: liveTermAct.tone === 'accent' ? 'var(--accent)' : 'var(--ok)',
                    fontWeight: 600,
                  }}
                >
                  <Terminal size={12} />
                  <span>{tr(locale, '终端', 'Term')} · {liveTermAct.label || tr(locale, '在线', 'Live')}</span>
                </button>
              </Tooltip>
            )}
            {native && monitorRunning && (
              <Tooltip content="点击查看全局后台监控详情" placement="bottom">
                <button
                  type="button"
                  className="topbar-pill"
                  onClick={() => navigate('/tools/monitor')}
                  style={{
                    borderColor: monDown > 0 ? 'var(--err)' : 'var(--ok)',
                    color: monDown > 0 ? 'var(--err)' : 'var(--ok)',
                    fontWeight: 600,
                  }}
                >
                  <BellRing size={12} />
                  {monDown > 0 ? `告警 ${monDown}` : `监控 ${monOk}/${monitorTargets.length}`}
                </button>
              </Tooltip>
            )}
            <Tooltip content={`${clock.primaryTz} (${topClock.offsetLabel}) · 点击打开割接时钟与世界时间`} placement="bottom">
              <button
                type="button"
                className={`topbar-pill mono topbar-clock-pill${clock.countdown.active ? ' countdown-active' : ''}`}
                onClick={() => navigate('/tools/cutover-clock')}
                style={{
                  fontVariantNumeric: 'tabular-nums',
                  fontWeight: 700,
                  borderColor:
                    clock.countdownPhase === 'imminent' || clock.countdownPhase === 'overtime'
                      ? 'var(--err)'
                      : clock.countdownPhase === 'soon' || clock.countdownPhase === 'rollback_warn'
                        ? 'var(--warn)'
                        : clock.countdown.active
                          ? 'var(--accent)'
                          : undefined,
                  color:
                    clock.countdownPhase === 'imminent' || clock.countdownPhase === 'overtime'
                      ? 'var(--err)'
                      : clock.countdownPhase === 'soon' || clock.countdownPhase === 'rollback_warn'
                        ? 'var(--warn)'
                        : clock.countdown.active
                          ? 'var(--accent)'
                          : undefined,
                }}
              >
                <Clock size={12} />
                <span>{topClock.time}</span>
                {clock.countdown.active && (
                  <span style={{ opacity: 0.9, borderLeft: '1px solid currentColor', paddingLeft: 6, marginLeft: 2 }}>
                    {clock.countdownDisplay}
                  </span>
                )}
              </button>
            </Tooltip>
            <button type="button" className="search-trigger search-trigger-compact" onClick={() => setPaletteOpen(true)} aria-label="搜索工具">
              <Search size={14} />
              <span className="search-text">{tr(locale, '搜索工具...', 'Search tools...')}</span>
              <kbd>{isMac ? '⌘K' : 'Ctrl K'}</kbd>
            </button>
            <Tooltip content={privacy ? '已开启隐私脱敏（点击恢复真实 IP）' : '一键隐私脱敏（隐藏公网 IP）'} placement="bottom">
              <button
                type="button"
                className={`icon-btn${privacy ? ' active' : ''}`}
                onClick={togglePrivacy}
                aria-label="隐私脱敏"
              >
                {privacy ? <EyeOff size={15} /> : <Eye size={15} />}
              </button>
            </Tooltip>
            <Tooltip content={theme === 'light' ? '切换深色监控主题' : '切换浅色极简主题'} placement="bottom">
              <button
                type="button"
                className="icon-btn"
                onClick={toggleTheme}
                aria-label="切换主题"
              >
                {theme === 'light' ? <Moon size={15} /> : <Sun size={15} />}
              </button>
            </Tooltip>
          </div>
        </header>

        <main className={`content-wrap ${contentWidthClass}`}>{children}</main>
      </div>

      <nav className={`mobile-nav${native ? ' mobile-nav-5' : ''}`} aria-label="移动端底部导航">
        <a href="#/" className={`mobile-nav-tile${isHome ? ' active' : ''}`} onClick={(e) => navClick(e, '/', undefined, true)}>
          <Home size={18} />
          <span>{tr(locale, '概览', 'Home')}</span>
        </a>
        {native && (
          <a href="#/tools/lan-scan" className={`mobile-nav-tile${toolId === 'lan-scan' ? ' active' : ''}`} onClick={(e) => navClick(e, '/tools/lan-scan', undefined, true)}>
            <Radar size={18} />
            <span>{tr(locale, '局域网', 'LAN')}</span>
          </a>
        )}
        <a href="#/probe" className={`mobile-nav-tile${isProbe ? ' active' : ''}`} onClick={(e) => navClick(e, '/probe', undefined, true)}>
          <Activity size={18} />
          <span>{tr(locale, '诊断', 'Probe')}</span>
        </a>
        <a
          href="#/toolbox"
          className={`mobile-nav-tile${isToolbox || (isTool && toolId !== 'lan-scan') ? ' active' : ''}`}
          onClick={(e) => navClick(e, '/toolbox', undefined, true)}
        >
          <LayoutGrid size={18} />
          <span>{tr(locale, '工具箱', 'Tools')}</span>
        </a>
        <a href="#/settings" className={`mobile-nav-tile${isSettings ? ' active' : ''}`} onClick={(e) => navClick(e, '/settings', undefined, true)}>
          <Settings size={18} />
          <span>{tr(locale, '设置', 'Settings')}</span>
        </a>
      </nav>

      {paletteOpen && (
        <Suspense fallback={null}>
          <CommandPalette />
        </Suspense>
      )}
      <Toaster
        theme={theme}
        position={isMobile ? 'bottom-center' : 'bottom-right'}
        offset={isMobile ? { bottom: 76 } : 18}
        mobileOffset={{ bottom: 76, left: 12, right: 12 }}
        richColors
        closeButton
        visibleToasts={4}
      />
    </div>
  );
};

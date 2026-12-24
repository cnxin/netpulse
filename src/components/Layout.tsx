import React from 'react';
import {
  Activity,
  ArrowLeft,
  BellRing,
  Clock,
  Download,
  Eye,
  EyeOff,
  Home,
  LayoutGrid,
  Moon,
  Plus,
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
  CLIENT_VERSION,
  RELEASES_URL,
  TOOL_MODULES,
  WEB_TOOLS,
  WEB_VERSION,
  findModule,
  findTool,
} from '../data/tools';
import { useApp } from '../context/AppContext';
import { formatClockInZone, useClock } from '../context/ClockContext';
import { CommandPalette } from './CommandPalette';
import { ToolGlyph } from './ui';

const isMac = typeof navigator !== 'undefined' && /Mac|iPhone|iPad/i.test(navigator.platform || navigator.userAgent);

export const Layout: React.FC<{ children: React.ReactNode }> = ({ children }) => {
  const {
    theme,
    toggleTheme,
    privacy,
    togglePrivacy,
    route,
    canGoBack,
    navigate,
    goBack,
    setPaletteOpen,
    toastMsg,
    monitorRunning,
    monitorTargets,
    monitorStates,
    openTabs,
    activeTabId,
    tabActivities,
    openNewTab,
    activateTab,
    closeTab,
  } = useApp();
  const clock = useClock();
  const topClock = formatClockInZone(clock.nowUtcMs, clock.primaryTz, clock.use12h);

  const isTool = route.path.startsWith('/tools/');
  const toolId = isTool ? route.path.split('/')[2] : '';
  const activeTool = toolId ? findTool(toolId) : undefined;
  const activeModule = activeTool
    ? findModule(activeTool.module)
    : route.moduleFilter
      ? findModule(route.moduleFilter as never)
      : undefined;

  const native = isTauriNative();
  const isHome = route.path === '/' || route.path === '';
  const isNewTab = route.path === '/new-tab';
  const isProbe = route.path === '/probe';
  const isToolbox = route.path === '/toolbox';
  const isDesktop = route.path === '/desktop';
  const isSettings = route.path === '/settings';

  const monDown = monitorTargets.filter((t) => monitorStates[t.id]?.lastOk === false).length;
  const monOk = monitorTargets.filter((t) => monitorStates[t.id]?.lastOk === true).length;

  // Find any active Terminal tab across the workspace for sidebar/topbar quick jump
  const liveTermTab = openTabs.find((t) => t.path === '/tools/terminal' && tabActivities[t.id]?.active);
  const liveTermAct = liveTermTab ? tabActivities[liveTermTab.id] : undefined;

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
    ? '网络概览'
    : isNewTab
      ? '新标签页'
      : isProbe
        ? '连通诊断 / MTR'
        : isSettings
          ? '设置与更新'
          : isDesktop
            ? native
              ? '本机能力与下载'
              : '客户端专属'
            : activeTool
              ? activeTool.shortTitle
              : activeModule
                ? activeModule.title
                : '工具箱';

  const renderTabIcon = (iconId?: string) => {
    if (iconId === 'home') return <Home size={13} />;
    if (iconId === 'new-tab') return <Sparkles size={13} />;
    if (iconId === 'probe') return <Activity size={13} />;
    if (iconId === 'toolbox') return <LayoutGrid size={13} />;
    if (iconId === 'settings') return <Settings size={13} />;
    if (iconId === 'desktop') return <Download size={13} />;
    if (iconId) return <ToolGlyph id={iconId} size={13} />;
    return <LayoutGrid size={13} />;
  };

  return (
    <div className="app-shell">
      <aside className="sidebar" aria-label="主导航">
        <a href="#/" className="brand" onClick={(e) => navClick(e, '/', undefined, true)}>
          <img src="./icon.png" alt="NetPulse" />
          <div style={{ minWidth: 0 }}>
            <div className="brand-title">
              NetPulse
              <span className="brand-tag">{native ? 'v3' : 'Web'}</span>
            </div>
            <div className="brand-sub">网络诊断与运维工作台</div>
          </div>
        </a>

        <nav className="sidebar-nav">
          <div className="nav-group-label">常用直达</div>
          <a
            href="#/"
            className={`nav-item${isHome ? ' active' : ''}`}
            onClick={(e) => navClick(e, '/', undefined, true)}
            onMouseDown={(e) => navMiddleClick(e, '/')}
          >
            <Home size={16} />
            <span>{native ? '网络概览' : '概览与 IPv6'}</span>
            {!native && <span className="nav-dot" title="纯静态在线" />}
          </a>
          <a
            href="#/probe"
            className={`nav-item${isProbe ? ' active' : ''}`}
            onClick={(e) => navClick(e, '/probe', undefined, true)}
            onMouseDown={(e) => navMiddleClick(e, '/probe')}
          >
            <Activity size={16} />
            <span>连通诊断 / MTR</span>
            <span className="nav-count">{native ? 'MTR' : 'Ping'}</span>
          </a>
          {native && (
            <>
              <a
                href="#/tools/terminal"
                className={`nav-item${toolId === 'terminal' ? ' active' : ''}`}
                onClick={(e) => navClick(e, '/tools/terminal')}
                onMouseDown={(e) => navMiddleClick(e, '/tools/terminal')}
              >
                <Terminal size={16} />
                <span>运维终端</span>
                <span className="nav-count" style={liveTermAct?.active ? { color: 'var(--ok)', fontWeight: 700 } : undefined}>
                  {liveTermAct?.active ? liveTermAct.label || '在线' : 'SSH'}
                </span>
              </a>
              <a
                href="#/tools/monitor"
                className={`nav-item${toolId === 'monitor' ? ' active' : ''}`}
                onClick={(e) => navClick(e, '/tools/monitor')}
                onMouseDown={(e) => navMiddleClick(e, '/tools/monitor')}
              >
                <BellRing size={16} />
                <span>掉线监控</span>
                <span className="nav-count">{monitorRunning ? (monDown > 0 ? `${monDown}异常` : '运行中') : '待机'}</span>
              </a>
            </>
          )}

          <div className="nav-group-label">功能分类 · 6 类</div>
          <a
            href="#/toolbox"
            className={`nav-item${isToolbox && !route.moduleFilter ? ' active' : ''}`}
            onClick={(e) => navClick(e, '/toolbox', undefined, true)}
            onMouseDown={(e) => navMiddleClick(e, '/toolbox')}
          >
            <LayoutGrid size={16} />
            <span>全部工具</span>
            <span className="nav-count">{WEB_TOOLS.length + 1}</span>
          </a>
          {TOOL_MODULES.map((m) => {
            const baseCount = WEB_TOOLS.filter((t) => t.module === m.id).length;
            const displayCount = m.id === 'diag' ? baseCount + 1 : baseCount;
            const active = (isToolbox && route.moduleFilter === m.id) || activeTool?.module === m.id || (m.id === 'diag' && isProbe);
            return (
              <a
                key={m.id}
                href={`#/toolbox?m=${m.id}`}
                className={`nav-item${active ? ' active' : ''}`}
                onClick={(e) => navClick(e, '/toolbox', m.id)}
                onMouseDown={(e) => navMiddleClick(e, '/toolbox', m.id)}
                title={`${m.title}（中键或 Ctrl+点击在新标签打开）`}
              >
                <span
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
                <span>{m.title}</span>
                <span className="nav-count">{displayCount}</span>
              </a>
            );
          })}

          <div className="nav-group-label">系统与更多</div>
          <a
            href="#/tools/cutover-clock"
            className={`nav-item${toolId === 'cutover-clock' ? ' active' : ''}`}
            onClick={(e) => navClick(e, '/tools/cutover-clock')}
            onMouseDown={(e) => navMiddleClick(e, '/tools/cutover-clock')}
          >
            <Clock size={16} />
            <span>割接时钟</span>
            <span className="nav-count mono" style={{ fontVariantNumeric: 'tabular-nums' }}>
              {clock.countdown.active ? clock.countdownDisplay.replace(' ', '') : topClock.time.slice(0, 8)}
            </span>
          </a>
          <a
            href="#/settings"
            className={`nav-item${isSettings ? ' active' : ''}`}
            onClick={(e) => navClick(e, '/settings', undefined, true)}
            onMouseDown={(e) => navMiddleClick(e, '/settings')}
          >
            <Settings size={16} />
            <span>设置与更新</span>
          </a>
          {!native && (
            <a href="#/desktop" className={`nav-item${isDesktop ? ' active' : ''}`} onClick={(e) => navClick(e, '/desktop')}>
              <Download size={16} />
              <span>客户端专属</span>
              <span className="nav-count">{CLIENT_VERSION}</span>
            </a>
          )}
        </nav>

        <div className="sidebar-footer">
          {!native && (
            <a href={RELEASES_URL} target="_blank" rel="noreferrer" className="sidebar-download">
              <Download size={14} />
              下载桌面 / 手机客户端
            </a>
          )}
          <div className="sidebar-meta">
            <span>{native ? '本地直连 · 零上传' : '纯静态 · 零上传'}</span>
            <span className="mono">{WEB_VERSION}</span>
          </div>
        </div>
      </aside>

      <div className="main-col">
        {/* SINGLE ULTRA-CLEAN TOP CHROME: Desktop Free Workspace Tabs + "+" | Mobile Title | Right Compact Tools */}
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

          {/* Mobile compact title (hidden on desktop where tabs take the top bar) */}
          <div className="topbar-mobile-title">{mobilePageTitle}</div>

          {/* Desktop Browser/Terminal-Style Free Workspace Tab Strip + "+" Button */}
          <div className="topbar-tabs" role="tablist" aria-label="自由多标签工作台">
            {openTabs.map((tab, idx) => {
              const isActive = tab.id === activeTabId;
              const act = tabActivities[tab.id];
              return (
                <div
                  key={tab.id}
                  role="tab"
                  aria-selected={isActive}
                  className={`wb-tab${isActive ? ' active' : ''}`}
                  title={`${tab.title}${idx < 9 ? ` (Alt+${idx + 1})` : ''} · 中键关闭`}
                  onClick={() => activateTab(tab.id)}
                  onMouseDown={(e) => {
                    if (e.button === 1) {
                      e.preventDefault();
                      closeTab(tab.id);
                    }
                  }}
                >
                  <span className="wb-tab-icon">{renderTabIcon(tab.iconId)}</span>
                  <span className="wb-tab-title">{tab.title}</span>
                  {act?.active && (
                    <span className={`wb-tab-badge ${act.tone || 'ok'}`} title={act.label || '运行中'}>
                      <span className="wb-tab-dot" />
                      {act.label && <span>{act.label}</span>}
                    </span>
                  )}
                  {(openTabs.length > 1 || tab.path !== '/') && (
                    <button
                      type="button"
                      className="wb-tab-close"
                      aria-label={`关闭 ${tab.title}`}
                      onClick={(e) => {
                        e.stopPropagation();
                        closeTab(tab.id);
                      }}
                    >
                      <X size={11} />
                    </button>
                  )}
                </div>
              );
            })}
            <button
              type="button"
              className="wb-tab-plus"
              onClick={() => openNewTab('/new-tab')}
              title={`新建自由标签页 (${isMac ? '⌘T' : 'Ctrl+T'}) — 自由选择要显示的工具`}
              aria-label="新建自由标签页"
            >
              <Plus size={14} />
            </button>
          </div>

          <div className="topbar-right">
            {native && liveTermTab && liveTermTab.id !== activeTabId && (
              <button
                type="button"
                className="topbar-pill"
                onClick={() => activateTab(liveTermTab.id)}
                style={{
                  borderColor: liveTermAct?.tone === 'accent' ? 'var(--accent)' : 'var(--ok)',
                  color: liveTermAct?.tone === 'accent' ? 'var(--accent)' : 'var(--ok)',
                  fontWeight: 600,
                }}
                title="点击切回活跃终端标签"
              >
                <Terminal size={12} />
                <span>终端 · {liveTermAct?.label || '在线'}</span>
              </button>
            )}
            {native && monitorRunning && (
              <button
                type="button"
                className="topbar-pill"
                onClick={() => navigate('/tools/monitor')}
                style={{
                  borderColor: monDown > 0 ? 'var(--err)' : 'var(--ok)',
                  color: monDown > 0 ? 'var(--err)' : 'var(--ok)',
                  fontWeight: 600,
                }}
                title="点击查看全局后台监控详情"
              >
                <BellRing size={12} />
                {monDown > 0 ? `告警 ${monDown}` : `监控 ${monOk}/${monitorTargets.length}`}
              </button>
            )}
            <button
              type="button"
              className="topbar-pill mono"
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
              title={`${clock.primaryTz} (${topClock.offsetLabel}) · 点击打开割接时钟与世界时间`}
            >
              <Clock size={12} />
              <span>{topClock.time}</span>
              {clock.countdown.active && (
                <span style={{ opacity: 0.9, borderLeft: '1px solid currentColor', paddingLeft: 6, marginLeft: 2 }}>
                  {clock.countdownDisplay}
                </span>
              )}
            </button>
            <button type="button" className="search-trigger search-trigger-compact" onClick={() => setPaletteOpen(true)} aria-label="搜索工具">
              <Search size={14} />
              <span className="search-text">搜索工具...</span>
              <kbd>{isMac ? '⌘K' : 'Ctrl K'}</kbd>
            </button>
            <button
              type="button"
              className={`icon-btn${privacy ? ' active' : ''}`}
              onClick={togglePrivacy}
              title={privacy ? '已开启隐私脱敏（点击显示真实 IP）' : '一键隐私脱敏（隐藏公网 IP）'}
              aria-label="隐私脱敏"
            >
              {privacy ? <EyeOff size={15} /> : <Eye size={15} />}
            </button>
            <button
              type="button"
              className="icon-btn"
              onClick={toggleTheme}
              title={theme === 'light' ? '切换深色主题' : '切换浅色主题'}
              aria-label="切换主题"
            >
              {theme === 'light' ? <Moon size={15} /> : <Sun size={15} />}
            </button>
          </div>
        </header>

        <main className="content-wrap">{children}</main>
      </div>

      <nav className={`mobile-nav${native ? ' mobile-nav-5' : ''}`} aria-label="移动端底部导航">
        <a href="#/" className={`mobile-nav-tile${isHome ? ' active' : ''}`} onClick={(e) => navClick(e, '/', undefined, true)}>
          <Home size={18} />
          <span>概览</span>
        </a>
        {native && (
          <a href="#/tools/lan-scan" className={`mobile-nav-tile${toolId === 'lan-scan' ? ' active' : ''}`} onClick={(e) => navClick(e, '/tools/lan-scan', undefined, true)}>
            <Radar size={18} />
            <span>局域网</span>
          </a>
        )}
        <a href="#/probe" className={`mobile-nav-tile${isProbe ? ' active' : ''}`} onClick={(e) => navClick(e, '/probe', undefined, true)}>
          <Activity size={18} />
          <span>诊断</span>
        </a>
        <a
          href="#/toolbox"
          className={`mobile-nav-tile${isToolbox || (isTool && toolId !== 'lan-scan') ? ' active' : ''}`}
          onClick={(e) => navClick(e, '/toolbox', undefined, true)}
        >
          <LayoutGrid size={18} />
          <span>工具箱</span>
        </a>
        <a href="#/settings" className={`mobile-nav-tile${isSettings ? ' active' : ''}`} onClick={(e) => navClick(e, '/settings', undefined, true)}>
          <Settings size={18} />
          <span>设置</span>
        </a>
      </nav>

      <CommandPalette />
      {toastMsg && <div className="toast" role="status">{toastMsg}</div>}
    </div>
  );
};

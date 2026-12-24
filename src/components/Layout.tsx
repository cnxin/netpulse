import React from 'react';
import {
  Activity,
  ArrowLeft,
  BellRing,
  ChevronRight,
  Clock,
  Cpu,
  Download,
  Eye,
  EyeOff,
  Home,
  LayoutGrid,
  Moon,
  Radar,
  Search,
  Settings,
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
import { tabKeyForPath, useApp } from '../context/AppContext';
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
    overview,
    openTabs,
    tabActivities,
    closeTab,
    closeOtherTabs,
  } = useApp();
  const clock = useClock();
  const topClock = formatClockInZone(clock.nowUtcMs, clock.primaryTz, clock.use12h);
  const activeTabKey = tabKeyForPath(route.path);
  const termActivity = tabActivities['/tools/terminal'];

  const isTool = route.path.startsWith('/tools/');
  const toolId = isTool ? route.path.split('/')[2] : '';
  const activeTool = toolId ? findTool(toolId) : undefined;
  const activeModule = activeTool ? findModule(activeTool.module) : route.moduleFilter ? findModule(route.moduleFilter as never) : undefined;

  const native = isTauriNative();
  const isHome = route.path === '/' || route.path === '';
  const isProbe = route.path === '/probe';
  const isToolbox = route.path === '/toolbox';
  const isDesktop = route.path === '/desktop';
  const isSettings = route.path === '/settings';

  const monDown = monitorTargets.filter((t) => monitorStates[t.id]?.lastOk === false).length;
  const monOk = monitorTargets.filter((t) => monitorStates[t.id]?.lastOk === true).length;

  const primaryPrefixTag = overview.sysInfo?.primaryCidr
    ? `/${overview.sysInfo.primaryCidr.split('/')[1] ?? '24'}`
    : 'LAN';

  const navClick = (e: React.MouseEvent, path: string, moduleFilter?: string, root = false) => {
    e.preventDefault();
    navigate(path, { moduleFilter, root });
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
            <div className="brand-sub">网络诊断与开发工具箱</div>
          </div>
        </a>

        <nav className="sidebar-nav">
          <div className="nav-group-label">工作台</div>
          <a href="#/" className={`nav-item${isHome ? ' active' : ''}`} onClick={(e) => navClick(e, '/', undefined, true)}>
            <Home size={16} />
            <span>{native ? '网络概览' : '概览与 IPv6'}</span>
            {!native && <span className="nav-dot" title="纯静态在线" />}
          </a>
          {native && (
            <a href="#/tools/lan-scan" className={`nav-item${toolId === 'lan-scan' ? ' active' : ''}`} onClick={(e) => navClick(e, '/tools/lan-scan', undefined, true)}>
              <Radar size={16} />
              <span>局域网扫描</span>
              <span className="nav-count mono">{primaryPrefixTag}</span>
            </a>
          )}
          <a href="#/probe" className={`nav-item${isProbe ? ' active' : ''}`} onClick={(e) => navClick(e, '/probe', undefined, true)}>
            <Activity size={16} />
            <span>连通诊断</span>
            <span className="nav-count">{native ? 'MTR' : 'Ping'}</span>
          </a>
          {native && (
            <>
              <a href="#/tools/terminal" className={`nav-item${toolId === 'terminal' ? ' active' : ''}`} onClick={(e) => navClick(e, '/tools/terminal')}>
                <Terminal size={16} />
                <span>运维终端</span>
                <span className="nav-count" style={termActivity?.active ? { color: 'var(--ok)', fontWeight: 700 } : undefined}>
                  {termActivity?.active ? `${termActivity.label || '在线'}` : 'SSH'}
                </span>
              </a>
              <a href="#/tools/sys-info" className={`nav-item${toolId === 'sys-info' ? ' active' : ''}`} onClick={(e) => navClick(e, '/tools/sys-info')}>
                <Cpu size={16} />
                <span>本机与路由</span>
                <span className="nav-count">端口</span>
              </a>
              <a href="#/tools/monitor" className={`nav-item${toolId === 'monitor' ? ' active' : ''}`} onClick={(e) => navClick(e, '/tools/monitor')}>
                <BellRing size={16} />
                <span>后台掉线监控</span>
                <span className="nav-count">{monitorRunning ? (monDown > 0 ? `${monDown}异常` : '运行中') : '待机'}</span>
              </a>
            </>
          )}
          <a
            href="#/tools/cutover-clock"
            className={`nav-item${toolId === 'cutover-clock' ? ' active' : ''}`}
            onClick={(e) => navClick(e, '/tools/cutover-clock')}
          >
            <Clock size={16} />
            <span>割接时钟</span>
            <span className="nav-count mono" style={{ fontVariantNumeric: 'tabular-nums' }}>
              {clock.countdown.active ? clock.countdownDisplay.replace(' ', '') : topClock.time.slice(0, 8)}
            </span>
          </a>

          <div className="nav-group-label">工具模块</div>
          <a
            href="#/toolbox"
            className={`nav-item${isToolbox && !route.moduleFilter ? ' active' : ''}`}
            onClick={(e) => navClick(e, '/toolbox', undefined, true)}
          >
            <LayoutGrid size={16} />
            <span>全部模块</span>
            <span className="nav-count">{WEB_TOOLS.length}</span>
          </a>
          {TOOL_MODULES.map((m) => {
            const count = WEB_TOOLS.filter((t) => t.module === m.id).length;
            const active = (isToolbox && route.moduleFilter === m.id) || activeTool?.module === m.id;
            return (
              <a
                key={m.id}
                href={`#/toolbox?m=${m.id}`}
                className={`nav-item${active ? ' active' : ''}`}
                onClick={(e) => navClick(e, '/toolbox', m.id)}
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
                <span className="nav-count">{count}</span>
              </a>
            );
          })}

          <div className="nav-group-label">系统与更多</div>
          <a href="#/settings" className={`nav-item${isSettings ? ' active' : ''}`} onClick={(e) => navClick(e, '/settings', undefined, true)}>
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
            <span>{native ? '本地执行 · 零上传' : '纯静态 · 零上传'}</span>
            <span className="mono">{WEB_VERSION}</span>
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

          <div className="breadcrumb">
            {isHome && <span className="crumb-current">网络概览</span>}
            {isProbe && <span className="crumb-current">连通诊断（Ping / TCPing / MTR）</span>}
            {isSettings && <span className="crumb-current">设置与更新</span>}
            {isDesktop && <span className="crumb-current">{native ? '本机能力清单与下载' : '客户端专属与下载'}</span>}
            {isToolbox && (
              <>
                <button type="button" onClick={() => navigate('/toolbox', { root: true })}>工具箱</button>
                <ChevronRight size={13} />
                <span className="crumb-current">{activeModule ? activeModule.title : '全部模块'}</span>
              </>
            )}
            {activeTool && (
              <>
                <button type="button" onClick={() => navigate('/toolbox', { root: true })}>工具箱</button>
                <ChevronRight size={13} />
                {activeModule && (
                  <>
                    <button type="button" onClick={() => navigate('/toolbox', { moduleFilter: activeModule.id })}>
                      {activeModule.title}
                    </button>
                    <ChevronRight size={13} />
                  </>
                )}
                <span className="crumb-current">{activeTool.title}</span>
              </>
            )}
          </div>

          <div className="topbar-right">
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
            {native && termActivity?.active && (
              <button
                type="button"
                className="topbar-pill"
                onClick={() => navigate('/tools/terminal')}
                style={{
                  borderColor: termActivity.tone === 'accent' ? 'var(--accent)' : 'var(--ok)',
                  color: termActivity.tone === 'accent' ? 'var(--accent)' : 'var(--ok)',
                  fontWeight: 600,
                }}
                title="点击切回活跃终端会话（切页不断线）"
              >
                <Terminal size={12} />
                <span>终端 · {termActivity.label || '在线'}</span>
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
                {monDown > 0 ? `监控告警 ${monDown} 异常` : `监控中 ${monOk}/${monitorTargets.length}`}
              </button>
            )}
            <button type="button" className="search-trigger" onClick={() => setPaletteOpen(true)} aria-label="搜索工具">
              <Search size={15} />
              <span className="search-text">搜索工具、IP 或域名...</span>
              <kbd>{isMac ? '⌘K' : 'Ctrl K'}</kbd>
            </button>
            <button
              type="button"
              className={`icon-btn${privacy ? ' active' : ''}`}
              onClick={togglePrivacy}
              title={privacy ? '已开启隐私脱敏（点击显示真实 IP）' : '一键隐私脱敏（隐藏公网 IP）'}
              aria-label="隐私脱敏"
            >
              {privacy ? <EyeOff size={16} /> : <Eye size={16} />}
            </button>
            <button
              type="button"
              className="icon-btn"
              onClick={toggleTheme}
              title={theme === 'light' ? '切换深色主题' : '切换浅色主题'}
              aria-label="切换主题"
            >
              {theme === 'light' ? <Moon size={16} /> : <Sun size={16} />}
            </button>
          </div>
        </header>

        {openTabs.length > 1 && (
          <div className="workbench-tabs" role="tablist" aria-label="已打开的工具标签（切页保活）">
            <div className="workbench-tabs-scroll">
              {openTabs.map((tab, idx) => {
                const isActive = tab.key === activeTabKey;
                const act = tabActivities[tab.key];
                const renderTabIcon = () => {
                  if (tab.iconId === 'home') return <Home size={13} />;
                  if (tab.iconId === 'probe') return <Activity size={13} />;
                  if (tab.iconId === 'toolbox') return <LayoutGrid size={13} />;
                  if (tab.iconId === 'settings') return <Settings size={13} />;
                  if (tab.iconId === 'desktop') return <Download size={13} />;
                  if (tab.iconId) return <ToolGlyph id={tab.iconId} size={13} />;
                  return null;
                };
                return (
                  <div
                    key={tab.key}
                    role="tab"
                    aria-selected={isActive}
                    className={`wb-tab${isActive ? ' active' : ''}`}
                    title={`${tab.title}${idx < 9 ? ` (Alt+${idx + 1})` : ''} · 中键关闭`}
                    onClick={() => navigate(tab.path, { root: tab.path === '/' })}
                    onMouseDown={(e) => {
                      if (e.button === 1 && !tab.pinned) {
                        e.preventDefault();
                        closeTab(tab.key);
                      }
                    }}
                  >
                    <span className="wb-tab-icon">{renderTabIcon()}</span>
                    <span className="wb-tab-title">{tab.title}</span>
                    {act?.active && (
                      <span
                        className={`wb-tab-badge ${act.tone || 'ok'}`}
                        title={act.label ? `运行中：${act.label}` : '运行中'}
                      >
                        <span className="wb-tab-dot" />
                        {act.label && <span>{act.label}</span>}
                      </span>
                    )}
                    {!tab.pinned && (
                      <button
                        type="button"
                        className="wb-tab-close"
                        aria-label={`关闭 ${tab.title}`}
                        onClick={(e) => {
                          e.stopPropagation();
                          closeTab(tab.key);
                        }}
                      >
                        <X size={11} />
                      </button>
                    )}
                  </div>
                );
              })}
            </div>
            {openTabs.length >= 3 && (
              <button
                type="button"
                className="wb-tab-clear"
                onClick={() => closeOtherTabs(activeTabKey)}
                title="关闭其他空闲标签（保留首页、当前页及活跃终端）"
              >
                关闭其他
              </button>
            )}
          </div>
        )}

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

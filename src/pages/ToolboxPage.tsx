import React, { useMemo, useState } from 'react';
import { ChevronRight, Grid2x2, LayoutGrid, List, Search } from 'lucide-react';
import { TOOL_MODULES, WEB_TOOLS, type ModuleId, type WebToolMeta } from '../data/tools';
import { useApp } from '../context/AppContext';
import { isTauriNative } from '../services/nativeBridge';
import { PageHeader, Pill, ToolGlyph } from '../components/ui';

export const ToolboxPage: React.FC = () => {
  const { route, navigate, viewMode, setViewMode, hasUnseenToolBadge, markToolBadgeSeen } = useApp();
  const [kw, setKw] = useState('');
  const activeMod = (route.moduleFilter as ModuleId | undefined) || 'all';

  const isNative = isTauriNative();

  const hasDot = (t: WebToolMeta) => hasUnseenToolBadge(t);

  const filtered = useMemo(() => {
    const low = kw.trim().toLowerCase();
    return WEB_TOOLS.filter((t) => {
      if (activeMod !== 'all' && t.module !== activeMod) return false;
      if (!low) return true;
      return (
        t.title.toLowerCase().includes(low) ||
        t.subtitle.toLowerCase().includes(low) ||
        t.keywords.some((k) => k.toLowerCase().includes(low))
      );
    });
  }, [activeMod, kw]);

  const groups = useMemo(() => {
    const mods = activeMod === 'all' ? TOOL_MODULES : TOOL_MODULES.filter((m) => m.id === activeMod);
    return mods
      .map((m) => ({ module: m, items: filtered.filter((t) => t.module === m.id) }))
      .filter((g) => g.items.length > 0);
  }, [activeMod, filtered]);

  const openTool = (e: React.MouseEvent, t: WebToolMeta) => {
    e.preventDefault();
    markToolBadgeSeen(t.id);
    navigate(`/tools/${t.id}`);
  };

  return (
    <div className="stack">
      <PageHeader
        title={isNative ? '全部工具箱' : '全部在线工具'}
        subtitle={
          isNative
            ? `共 ${WEB_TOOLS.length} 个离线与 Rust 原生网络工具，所有计算与探测均在本地执行`
            : `共 ${WEB_TOOLS.length} 个网络与开发工具（含桌面端 Rust 原生模块），离线工具数据完全保留在本地浏览器`
        }
        actions={
          <div className="seg" role="group" aria-label="视图切换">
            <button type="button" className={`seg-btn${viewMode === 'card' ? ' active' : ''}`} onClick={() => setViewMode('card')} title="卡片视图">
              <LayoutGrid size={14} /> 卡片
            </button>
            <button type="button" className={`seg-btn${viewMode === 'grid' ? ' active' : ''}`} onClick={() => setViewMode('grid')} title="紧凑宫格">
              <Grid2x2 size={14} /> 宫格
            </button>
            <button type="button" className={`seg-btn${viewMode === 'list' ? ' active' : ''}`} onClick={() => setViewMode('list')} title="列表视图">
              <List size={14} /> 列表
            </button>
          </div>
        }
      />

      <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
        <div className="row-wrap">
          <button
            type="button"
            className={`chip${activeMod === 'all' ? ' active' : ''}`}
            onClick={() => navigate('/toolbox')}
          >
            全部 ({WEB_TOOLS.length})
          </button>
          {TOOL_MODULES.map((m) => (
            <button
              key={m.id}
              type="button"
              className={`chip${activeMod === m.id ? ' active' : ''}`}
              onClick={() => navigate('/toolbox', { moduleFilter: m.id })}
            >
              {m.shortTitle} ({WEB_TOOLS.filter((t) => t.module === m.id).length})
            </button>
          ))}
        </div>
        <div style={{ position: 'relative', width: 220, maxWidth: '100%' }}>
          <Search size={14} style={{ position: 'absolute', left: 10, top: 9, color: 'var(--muted)' }} />
          <input
            className="input input-sm"
            style={{ width: '100%', paddingLeft: 30 }}
            value={kw}
            onChange={(e) => setKw(e.target.value)}
            placeholder="筛选工具名称或关键词..."
          />
        </div>
      </div>

      {groups.length === 0 ? (
        <div className="card">
          <div className="empty-state">没有找到匹配「{kw}」的工具</div>
        </div>
      ) : (
        groups.map(({ module: m, items }) => (
          <section key={m.id}>
            <div className="section-header">
              <div>
                <h2 className="section-title">
                  {m.title} <span style={{ color: 'var(--muted)', fontWeight: 500, fontSize: 13 }}>({items.length})</span>
                </h2>
                <div className="section-sub">{m.subtitle}</div>
              </div>
            </div>

            {viewMode === 'card' && (
              <div className="grid-4">
                {items.map((t) => (
                  <a key={t.id} href={`#/tools/${t.id}`} className="tool-card" onClick={(e) => openTool(e, t)}>
                    {hasDot(t) && <span className="tool-update-dot" title="近期已升级（点击进入后消除）" aria-label="近期已升级" />}
                    <div className="row" style={{ justifyContent: 'space-between' }}>
                      <span className={`tool-icon ${t.tone}`}>
                        <ToolGlyph id={t.id} size={18} />
                      </span>
                      <Pill tone={t.mode === 'native' ? 'accent' : t.mode === 'offline' ? 'ok' : 'neutral'} sq>{t.modeLabel}</Pill>
                    </div>
                    <div className="tool-card-title">{t.title}</div>
                    <div className="tool-card-sub">{t.subtitle}</div>
                  </a>
                ))}
              </div>
            )}

            {viewMode === 'grid' && (
              <div className="tool-grid">
                {items.map((t) => (
                  <a key={t.id} href={`#/tools/${t.id}`} className="tool-grid-tile" onClick={(e) => openTool(e, t)}>
                    {hasDot(t) && <span className="tool-update-dot" title="近期已升级（点击进入后消除）" aria-label="近期已升级" />}
                    <span className={`tool-icon ${t.tone}`} style={{ width: 40, height: 40, borderRadius: 12 }}>
                      <ToolGlyph id={t.id} size={20} />
                    </span>
                    <span>{t.shortTitle}</span>
                  </a>
                ))}
              </div>
            )}

            {viewMode === 'list' && (
              <div className="tool-list">
                {items.map((t) => (
                  <a key={t.id} href={`#/tools/${t.id}`} className="tool-list-row" onClick={(e) => openTool(e, t)}>
                    <span className={`tool-icon ${t.tone}`}>
                      <ToolGlyph id={t.id} size={18} />
                    </span>
                    <div className="flex-1">
                      <div className="tool-card-title">
                        <span>{t.title}</span>
                        {hasDot(t) && <span className="tool-update-dot-inline" title="近期已升级（点击进入后消除）" aria-label="近期已升级" />}
                      </div>
                      <div className="tool-card-sub">{t.subtitle}</div>
                    </div>
                    <Pill tone={t.mode === 'native' ? 'accent' : t.mode === 'offline' ? 'ok' : 'neutral'} sq>{t.modeLabel}</Pill>
                    <ChevronRight size={15} style={{ color: 'var(--muted)' }} />
                  </a>
                ))}
              </div>
            )}
          </section>
        ))
      )}
    </div>
  );
};

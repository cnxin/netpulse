import React, { useEffect, useMemo, useRef, useState } from 'react';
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
  arrayMove,
  rectSortingStrategy,
  sortableKeyboardCoordinates,
  useSortable,
} from '@dnd-kit/sortable';
import { CSS } from '@dnd-kit/utilities';
import {
  Activity,
  Calculator,
  Compass,
  Globe,
  GripVertical,
  Pin,
  Radar,
  Search,
  Sparkles,
  Wrench,
  X,
} from 'lucide-react';
import { TOOL_MODULES, WEB_TOOLS, findTool, type ModuleId, type WebToolMeta } from '../data/tools';
import { useApp } from '../context/AppContext';
import { useTabScope } from '../context/TabScopeContext';
import { Pill, ToolGlyph } from '../components/ui';

interface LaunchOption {
  id: string;
  path: string;
  title: string;
  shortTitle: string;
  subtitle: string;
  module: ModuleId;
  badge: string;
  isProbe?: boolean;
  upcoming?: boolean;
  keywords: string[];
}

const PROBE_OPTION: LaunchOption = {
  id: 'probe',
  path: '/probe',
  title: '连通诊断 (Ping / TCPing / MTR)',
  shortTitle: '连通诊断 / MTR',
  subtitle: '真 ICMP Ping、任意端口 TCPing 与 WinMTR 级持续路由追踪',
  module: 'diag',
  badge: '核心',
  isProbe: true,
  keywords: ['ping', 'tcping', 'mtr', 'traceroute', '连通', '诊断', '路由追踪', '丢包'],
};

function toLaunchOption(t: WebToolMeta): LaunchOption {
  return {
    id: t.id,
    path: `/tools/${t.id}`,
    title: t.title,
    shortTitle: t.shortTitle,
    subtitle: t.subtitle,
    module: t.module,
    badge: t.mode === 'offline' ? '纯离线' : t.mode === 'native' ? '本地直连' : t.modeLabel,
    keywords: t.keywords,
  };
}

const CatIcon: React.FC<{ id: ModuleId; size?: number }> = ({ id, size = 15 }) => {
  const p = { size, strokeWidth: 2 };
  switch (id) {
    case 'diag': return <Activity {...p} />;
    case 'scan': return <Radar {...p} />;
    case 'ops': return <Wrench {...p} />;
    case 'debug': return <Compass {...p} />;
    case 'domain': return <Globe {...p} />;
    case 'calc': return <Calculator {...p} />;
  }
};

const SortableNewTabPin: React.FC<{
  opt: LaunchOption;
  onPick: () => void;
}> = ({ opt, onPick }) => {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id: opt.id });
  return (
    <button
      ref={setNodeRef}
      type="button"
      className={`tool-card np-sortable-card${isDragging ? ' dragging' : ''}`}
      style={{
        textAlign: 'left',
        cursor: 'pointer',
        padding: 13,
        transform: CSS.Transform.toString(transform),
        transition,
        touchAction: 'none',
      }}
      onClick={() => {
        if (!isDragging) onPick();
      }}
      {...attributes}
      {...listeners}
    >
      <div className="row" style={{ justifyContent: 'space-between', gap: 8 }}>
        <span className="row" style={{ gap: 8, minWidth: 0 }}>
          <span className="tool-icon accent" style={{ width: 28, height: 28, borderRadius: 8 }}>
            {opt.isProbe ? <Activity size={15} /> : <ToolGlyph id={opt.id} size={15} />}
          </span>
          <span className="tool-card-title" style={{ fontSize: 13, margin: 0, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }} title={opt.title}>
            {opt.title}
          </span>
        </span>
        <span className="row" style={{ gap: 4, flexShrink: 0 }}>
          <Pill sq>{opt.badge}</Pill>
          <GripVertical size={12} style={{ color: 'var(--muted)', opacity: 0.7 }} />
        </span>
      </div>
      <div className="tool-card-sub" style={{ marginTop: 4 }}>{opt.subtitle}</div>
    </button>
  );
};

export const NewTabPage: React.FC = () => {
  const { navigate, pinnedToolIds, setPinnedToolIds } = useApp();
  const tabScope = useTabScope();
  const [query, setQuery] = useState('');
  const [activeDragPinId, setActiveDragPinId] = useState<string | null>(null);
  const inputRef = useRef<HTMLInputElement | null>(null);

  const pinSensors = useSensors(
    useSensor(PointerSensor, { activationConstraint: { distance: 8 } }),
    useSensor(KeyboardSensor, { coordinateGetter: sortableKeyboardCoordinates }),
  );

  const handlePinDragStart = (ev: DragStartEvent) => setActiveDragPinId(String(ev.active.id));
  const handlePinDragEnd = (ev: DragEndEvent) => {
    const { active, over } = ev;
    setActiveDragPinId(null);
    if (!over || active.id === over.id) return;
    const oldIdx = pinnedToolIds.indexOf(String(active.id));
    const newIdx = pinnedToolIds.indexOf(String(over.id));
    if (oldIdx < 0 || newIdx < 0) return;
    setPinnedToolIds(arrayMove(pinnedToolIds, oldIdx, newIdx));
  };

  useEffect(() => {
    if (tabScope?.isActive !== false) {
      const id = window.requestAnimationFrame(() => inputRef.current?.focus());
      return () => window.cancelAnimationFrame(id);
    }
  }, [tabScope?.isActive]);

  const allOptions = useMemo<LaunchOption[]>(() => {
    return [PROBE_OPTION, ...WEB_TOOLS.map(toLaunchOption)];
  }, []);

  const pinnedOptions = useMemo<LaunchOption[]>(() => {
    const out: LaunchOption[] = [];
    for (const id of pinnedToolIds) {
      if (id === 'probe') {
        out.push(PROBE_OPTION);
      } else {
        const t = findTool(id);
        if (t) out.push(toLaunchOption(t));
      }
    }
    return out;
  }, [pinnedToolIds]);

  const grouped = useMemo(() => {
    const q = query.trim().toLowerCase();
    return TOOL_MODULES.map((mod) => {
      const items = allOptions.filter((opt) => {
        if (opt.module !== mod.id) return false;
        if (!q) return true;
        return (
          opt.title.toLowerCase().includes(q) ||
          opt.shortTitle.toLowerCase().includes(q) ||
          opt.subtitle.toLowerCase().includes(q) ||
          mod.title.toLowerCase().includes(q) ||
          opt.keywords.some((k) => k.toLowerCase().includes(q))
        );
      });
      return { mod, items };
    }).filter((g) => g.items.length > 0);
  }, [allOptions, query]);

  const flatHits = useMemo(() => grouped.flatMap((g) => g.items), [grouped]);

  const pickOption = (opt: LaunchOption) => {
    navigate(opt.path);
  };

  return (
    <div className="stack" style={{ gap: 18 }}>
      <div className="card" style={{ textAlign: 'center', padding: '22px 20px', display: 'flex', flexDirection: 'column', alignItems: 'center', gap: 10 }}>
        <div className="row" style={{ gap: 8, justifyContent: 'center' }}>
          <Sparkles size={17} style={{ color: 'var(--accent)' }} />
          <h1 className="page-title" style={{ fontSize: 19, margin: 0 }}>新标签页 — 自由选择要显示的工具</h1>
        </div>
        <div style={{ fontSize: 12.5, color: 'var(--muted)', maxWidth: 560 }}>
          点选任意工具将立即填充当前标签页；支持同一工具多开多个独立标签（如同时开 2 个 MTR 对比线路，或终端 + 打流并排秒切）。
        </div>
        <div style={{ position: 'relative', width: 460, maxWidth: '100%', marginTop: 4 }}>
          <Search size={15} style={{ position: 'absolute', left: 12, top: 11, color: 'var(--muted)', pointerEvents: 'none' }} />
          <input
            ref={inputRef}
            className="input"
            style={{ width: '100%', paddingLeft: 36, paddingRight: query ? 32 : 12, height: 38 }}
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === 'Enter' && flatHits.length > 0) {
                e.preventDefault();
                pickOption(flatHits[0]);
              }
            }}
            placeholder="输入工具名或关键词筛选，按回车直接打开（如：终端、MTR、打流、抓包、子网）..."
          />
          {query && (
            <button
              type="button"
              onClick={() => setQuery('')}
              aria-label="清空筛选"
              style={{
                position: 'absolute',
                right: 8,
                top: 8,
                width: 22,
                height: 22,
                border: 0,
                background: 'transparent',
                color: 'var(--muted)',
                display: 'inline-flex',
                alignItems: 'center',
                justifyContent: 'center',
                cursor: 'pointer',
              }}
            >
              <X size={14} />
            </button>
          )}
        </div>
      </div>

      {!query.trim() && pinnedOptions.length > 0 && (
        <div className="stack" style={{ gap: 8 }}>
          <div className="row" style={{ gap: 6, fontSize: 12.5, fontWeight: 700, color: 'var(--muted)' }}>
            <Pin size={13} />
            <span>我固定的常用工具（按住拖拽可调整顺序，点击一秒填入此标签）</span>
          </div>
          <DndContext
            sensors={pinSensors}
            collisionDetection={closestCenter}
            onDragStart={handlePinDragStart}
            onDragEnd={handlePinDragEnd}
            onDragCancel={() => setActiveDragPinId(null)}
          >
            <SortableContext items={pinnedOptions.map((o) => o.id)} strategy={rectSortingStrategy}>
              <div className="grid-4">
                {pinnedOptions.map((opt) => (
                  <SortableNewTabPin key={opt.id} opt={opt} onPick={() => pickOption(opt)} />
                ))}
              </div>
            </SortableContext>
            <DragOverlay>
              {activeDragPinId
                ? (() => {
                    const dragged = pinnedOptions.find((x) => x.id === activeDragPinId);
                    if (!dragged) return null;
                    return (
                      <div className="np-sortable-overlay" style={{ width: 220 }}>
                        <strong style={{ fontSize: 13 }}>{dragged.title}</strong>
                      </div>
                    );
                  })()
                : null}
            </DragOverlay>
          </DndContext>
        </div>
      )}

      {grouped.length === 0 ? (
        <div className="card">
          <div className="empty-state">没有找到匹配「{query.trim()}」的工具</div>
        </div>
      ) : (
        <div className="grid-3" style={{ gap: 12 }}>
          {grouped.map(({ mod, items }) => (
            <div key={mod.id} className="card" style={{ padding: 14, display: 'flex', flexDirection: 'column', gap: 10 }}>
              <div className="row" style={{ justifyContent: 'space-between', paddingBottom: 8, borderBottom: '1px solid var(--border)' }}>
                <div className="row" style={{ gap: 8 }}>
                  <span className={`tool-icon ${mod.tone}`} style={{ width: 28, height: 28, borderRadius: 8 }}>
                    <CatIcon id={mod.id} size={14} />
                  </span>
                  <div>
                    <div style={{ fontSize: 13.5, fontWeight: 700 }}>{mod.title}</div>
                  </div>
                </div>
                <span className="mono" style={{ fontSize: 11.5, color: 'var(--muted)' }}>{items.length}</span>
              </div>
              <div style={{ display: 'flex', flexDirection: 'column', gap: 4 }}>
                {items.map((opt) => (
                  <button
                    key={opt.id}
                    type="button"
                    className="newtab-item-btn"
                    onClick={() => pickOption(opt)}
                  >
                    <span className="row" style={{ gap: 8, minWidth: 0, flex: 1 }}>
                      <span style={{ color: 'var(--muted)', display: 'inline-flex', flexShrink: 0 }}>
                        {opt.isProbe ? <Activity size={14} /> : opt.upcoming ? <Sparkles size={14} style={{ color: 'var(--accent)' }} /> : <ToolGlyph id={opt.id} size={14} />}
                      </span>
                      <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap', fontWeight: 500 }} title={opt.title}>
                        {opt.title}
                      </span>
                    </span>
                    <Pill tone={opt.upcoming ? 'accent' : 'neutral'} sq>{opt.upcoming ? 'v3.1' : opt.badge}</Pill>
                  </button>
                ))}
              </div>
            </div>
          ))}
        </div>
      )}
    </div>
  );
};

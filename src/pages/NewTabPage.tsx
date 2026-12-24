import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  Activity,
  Calculator,
  Compass,
  Globe,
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

const SHARK_UPCOMING: LaunchOption = {
  id: 'shark-preview',
  path: '/tools/capture',
  title: '网卡底层抓包仪 (NetPulse Shark)',
  shortTitle: 'Shark 抓包',
  subtitle: 'Wireshark 经典三栏：本机 Npcap/BPF + SSH 远端 tcpdump + PCAPNG 分析（点击先用 HTTP 抓包）',
  module: 'debug',
  badge: 'v3.1 规划',
  upcoming: true,
  keywords: ['shark', 'wireshark', 'pcap', 'pcapng', 'tcpdump', '抓包', '报文'],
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

export const NewTabPage: React.FC = () => {
  const { navigate, pinnedToolIds, toast } = useApp();
  const tabScope = useTabScope();
  const [query, setQuery] = useState('');
  const inputRef = useRef<HTMLInputElement | null>(null);

  useEffect(() => {
    if (tabScope?.isActive !== false) {
      const id = window.requestAnimationFrame(() => inputRef.current?.focus());
      return () => window.cancelAnimationFrame(id);
    }
  }, [tabScope?.isActive]);

  const allOptions = useMemo<LaunchOption[]>(() => {
    return [PROBE_OPTION, ...WEB_TOOLS.map(toLaunchOption), SHARK_UPCOMING];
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
    if (opt.upcoming) {
      toast('NetPulse Shark 底层抓包仪将于 v3.1.0 上线，已先为你打开当前 HTTP 抓包与活跃连接');
    }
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
            <span>我固定的常用工具（一秒填入此标签）</span>
          </div>
          <div className="grid-4">
            {pinnedOptions.map((opt) => (
              <button
                key={opt.id}
                type="button"
                className="tool-card"
                style={{ textAlign: 'left', cursor: 'pointer', padding: 13 }}
                onClick={() => pickOption(opt)}
              >
                <div className="row" style={{ justifyContent: 'space-between', gap: 8 }}>
                  <span className="row" style={{ gap: 8, minWidth: 0 }}>
                    <span className="tool-icon accent" style={{ width: 28, height: 28, borderRadius: 8 }}>
                      {opt.isProbe ? <Activity size={15} /> : <ToolGlyph id={opt.id} size={15} />}
                    </span>
                    <span className="tool-card-title" style={{ fontSize: 13, margin: 0 }}>{opt.shortTitle}</span>
                  </span>
                  <Pill sq>{opt.badge}</Pill>
                </div>
                <div className="tool-card-sub" style={{ marginTop: 4 }}>{opt.subtitle}</div>
              </button>
            ))}
          </div>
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
                      <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap', fontWeight: 500 }}>
                        {opt.shortTitle}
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

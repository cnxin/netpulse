import React, { useMemo, useState } from 'react';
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
  ArrowLeft,
  ArrowRight,
  Check,
  CheckCircle2,
  Download,
  Globe,
  GripVertical,
  Pin,
  RefreshCw,
  RotateCcw,
  Search,
  Shield,
  WifiOff,
  X,
} from 'lucide-react';
import { TOOL_MODULES, WEB_TOOLS, findTool, type WebToolMeta } from '../data/tools';
import { useApp } from '../context/AppContext';
import { useLatestRelease } from '../hooks/useLatestRelease';
import { localizeTool, tr } from '../utils/i18n';
import { locationText } from '../utils/network';
import { isTauriNative } from '../services/nativeBridge';
import { maskSensitive } from '../utils/format';
import { Copyable, Pill, ToolGlyph } from '../components/ui';

interface PinnedCardEntry {
  id: string;
  path: string;
  title: string;
  shortTitle: string;
  subtitle: string;
  tone: WebToolMeta['tone'];
  mode: WebToolMeta['mode'];
  modeLabel: string;
  isProbe?: boolean;
}

const PROBE_ENTRY: PinnedCardEntry = {
  id: 'probe',
  path: '/probe',
  title: '连通诊断 (Ping / TCPing / MTR)',
  shortTitle: '连通诊断 / MTR',
  subtitle: '实时 ICMP Ping、任意端口 TCPing 与 WinMTR 级持续多跳路由分析',
  tone: 'accent',
  mode: 'native',
  modeLabel: '本地直连',
  isProbe: true,
};

function resolvePinnedEntry(id: string): PinnedCardEntry | null {
  if (id === 'probe') return PROBE_ENTRY;
  const t = findTool(id);
  if (!t) return null;
  return {
    id: t.id,
    path: `/tools/${t.id}`,
    title: t.title,
    shortTitle: t.shortTitle,
    subtitle: t.subtitle,
    tone: t.tone,
    mode: t.mode,
    modeLabel: t.modeLabel,
  };
}

const SortableQuickToolCard: React.FC<{
  entry: PinnedCardEntry;
  onOpen: () => void;
}> = ({ entry: t, onOpen }) => {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id: t.id });
  return (
    <a
      ref={setNodeRef}
      href={`#${t.path}`}
      className={`tool-card np-sortable-card${isDragging ? ' dragging' : ''}`}
      style={{
        transform: CSS.Transform.toString(transform),
        transition,
        touchAction: 'none',
      }}
      onClick={(e) => {
        e.preventDefault();
        if (!isDragging) onOpen();
      }}
      {...attributes}
      {...listeners}
    >
      <div className="row" style={{ justifyContent: 'space-between', gap: 6 }}>
        <span className={`tool-icon ${t.tone}`}>
          {t.isProbe ? <Activity size={18} /> : <ToolGlyph id={t.id} size={18} />}
        </span>
        <div className="row" style={{ gap: 4, alignItems: 'center' }}>
          <Pill tone={t.mode === 'native' ? 'accent' : t.mode === 'offline' ? 'ok' : 'neutral'} sq>
            {t.modeLabel}
          </Pill>
          <GripVertical size={13} style={{ color: 'var(--muted)', opacity: 0.7 }} />
        </div>
      </div>
      <div className="tool-card-title">{t.title}</div>
      <div className="tool-card-sub">{t.subtitle}</div>
    </a>
  );
};

export const OverviewPage: React.FC = () => {
  const {
    locale,
    privacy,
    navigate,
    toast,
    overview,
    overviewLoading: loading,
    refreshOverview: refresh,
    pinnedToolIds,
    isToolPinned,
    togglePinTool,
    setPinnedToolIds,
    resetPinnedToolIds,
  } = useApp();
  const native = isTauriNative();
  const { liveClientVersion, releaseUrl } = useLatestRelease();
  const { ipv4, ipv6, geo, sysInfo, updatedAt } = overview;

  const [pinModalOpen, setPinModalOpen] = useState(false);
  const [pinSearch, setPinSearch] = useState('');
  const [activeDragPinId, setActiveDragPinId] = useState<string | null>(null);

  const pinSensors = useSensors(
    useSensor(PointerSensor, { activationConstraint: { distance: 8 } }),
    useSensor(KeyboardSensor, { coordinateGetter: sortableKeyboardCoordinates }),
  );

  const handlePinDragStart = (ev: DragStartEvent) => {
    setActiveDragPinId(String(ev.active.id));
  };

  const handlePinDragEnd = (ev: DragEndEvent) => {
    const { active, over } = ev;
    setActiveDragPinId(null);
    if (!over || active.id === over.id) return;
    const oldIdx = pinnedToolIds.indexOf(String(active.id));
    const newIdx = pinnedToolIds.indexOf(String(over.id));
    if (oldIdx < 0 || newIdx < 0) return;
    setPinnedToolIds(arrayMove(pinnedToolIds, oldIdx, newIdx));
  };

  const dualStack = Boolean(ipv4 && ipv6);
  const online = Boolean(ipv4 || ipv6);

  const quickTools = useMemo(
    () =>
      pinnedToolIds
        .map(resolvePinnedEntry)
        .filter((x): x is PinnedCardEntry => Boolean(x))
        .map((entry) => {
          if (locale !== 'en') return entry;
          if (entry.isProbe) {
            return {
              ...entry,
              title: 'Connectivity Probe (Ping / TCPing / MTR)',
              shortTitle: 'Probe / MTR',
              subtitle: 'Real ICMP Ping, custom-port TCPing, Multi-Ping wall and streaming MTR',
              modeLabel: 'Core Probe',
            };
          }
          const raw = findTool(entry.id);
          if (!raw) return entry;
          const loc = localizeTool(raw, locale);
          return { ...entry, title: loc.title, shortTitle: loc.shortTitle, subtitle: loc.subtitle, modeLabel: loc.modeLabel };
        }),
    [pinnedToolIds, locale],
  );

  const movePinned = (idx: number, delta: -1 | 1) => {
    const target = idx + delta;
    if (target < 0 || target >= pinnedToolIds.length) return;
    const next = [...pinnedToolIds];
    const [item] = next.splice(idx, 1);
    next.splice(target, 0, item);
    setPinnedToolIds(next);
  };

  const filteredModules = useMemo(() => {
    const q = pinSearch.trim().toLowerCase();
    const probeMatches =
      !q ||
      PROBE_ENTRY.title.toLowerCase().includes(q) ||
      PROBE_ENTRY.subtitle.toLowerCase().includes(q) ||
      '连通诊断 ping tcping mtr traceroute 路由追踪 链路诊断与测速'.includes(q);
    return TOOL_MODULES.map((m) => {
      const moduleTools: PinnedCardEntry[] = WEB_TOOLS.filter((t) => {
        if (t.module !== m.id) return false;
        if (!q) return true;
        return (
          t.title.toLowerCase().includes(q) ||
          t.shortTitle.toLowerCase().includes(q) ||
          t.subtitle.toLowerCase().includes(q) ||
          m.title.toLowerCase().includes(q) ||
          t.keywords.some((k) => k.toLowerCase().includes(q))
        );
      }).map((t) => ({
        id: t.id,
        path: `/tools/${t.id}`,
        title: t.title,
        shortTitle: t.shortTitle,
        subtitle: t.subtitle,
        tone: t.tone,
        mode: t.mode,
        modeLabel: t.modeLabel,
      }));
      if (m.id === 'diag' && probeMatches) {
        moduleTools.unshift(PROBE_ENTRY);
      }
      return { module: m, tools: moduleTools };
    }).filter((g) => g.tools.length > 0);
  }, [pinSearch]);

  return (
    <div className="stack">
      <div className={`hero-card${!loading && !online ? ' warn' : ''}`}>
        <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'flex-start', gap: 14 }}>
          <div style={{ flex: 1, minWidth: 220 }}>
            <div className="row-wrap" style={{ marginBottom: 8 }}>
              {loading ? (
                <Pill tone="accent">
                  <RefreshCw size={12} className="spin" />
                  正在检测公网双栈...
                </Pill>
              ) : dualStack ? (
                <Pill tone="ok">
                  <CheckCircle2 size={12} />
                  IPv4 / IPv6 公网双栈就绪
                </Pill>
              ) : online ? (
                <Pill tone="accent">
                  <Globe size={12} />
                  {ipv4 ? '仅检测到公网 IPv4' : '仅检测到公网 IPv6'}
                </Pill>
              ) : (
                <Pill tone="warn">
                  <WifiOff size={12} />
                  未检测到公网出口（离线或接口受限）
                </Pill>
              )}
              <Pill tone={native ? 'ok' : 'neutral'}>
                <Shield size={11} />
                {native ? '本地执行 · 零数据上传' : '纯前端运行 · 离线工具不上传数据'}
              </Pill>
            </div>
            <h1 className="page-title" style={{ fontSize: 23 }}>
              {native
                ? tr(locale, 'NetPulse 网络运维工作台', 'NetPulse NetOps Workbench')
                : tr(locale, 'NetPulse Web 在线网络工具箱', 'NetPulse Web Network Toolkit')}
            </h1>
            <p className="page-subtitle" style={{ marginTop: 4, maxWidth: 680 }}>
              {native
                ? tr(
                    locale,
                    `内置 ${WEB_TOOLS.length + 1} 个网络诊断、安全巡检与网工运维工具（涵盖 ICMP/TCPing/MTR、SSH/Telnet 终端、SNMP、TLS 证书、路由表与后台掉线监控）。`,
                    `${WEB_TOOLS.length + 1} built-in network diagnostics, security audit and NetOps tools including ICMP/MTR, SSH/SFTP terminal, SNMP, TLS, Shark capture & extensions.`,
                  )
                : tr(
                    locale,
                    `面向开发者与运维的轻量在线工具：内置 ${WEB_TOOLS.length + 1} 个免安装工具，支持「访客本机直连」与「可选本机伴侣」本地 Ping / TCPing。`,
                    `Lightweight zero-install toolkit with ${WEB_TOOLS.length + 1} built-in browser and offline utilities plus optional native desktop/mobile apps.`,
                  )}
            </p>
          </div>
          <div className="row-wrap">
            <button type="button" className="btn btn-cta" onClick={() => navigate('/probe')}>
              <Activity size={15} />
              {tr(locale, '打开连通诊断', 'Open Diagnostics')}
            </button>
            <button type="button" className="btn" onClick={() => void refresh()} disabled={loading} title={updatedAt ? `${tr(locale, '上次检测：', 'Last check: ')}${updatedAt}` : undefined}>
              <RefreshCw size={14} className={loading ? 'spin' : ''} />
              {updatedAt ? `${tr(locale, '重新检测', 'Refresh')} (${updatedAt})` : tr(locale, '重新检测', 'Refresh')}
            </button>
          </div>
        </div>

        <div className="grid-3" style={{ marginTop: 18 }}>
          <div className="card" style={{ padding: '12px 14px' }}>
            <div className="row" style={{ justifyContent: 'space-between', marginBottom: 4 }}>
              <span className="stat-label" style={{ margin: 0 }}>公网 IPv4</span>
              <Pill tone={ipv4 ? 'ok' : 'neutral'} sq>{ipv4 ? '可用' : loading ? '检测中' : '未检出'}</Pill>
            </div>
            <div className="mono" style={{ fontSize: 15, fontWeight: 700, minHeight: 24 }}>
              {ipv4 ? (
                <Copyable value={ipv4} display={maskSensitive(ipv4, privacy)} />
              ) : (
                <span style={{ color: 'var(--muted)' }}>{loading ? '...' : '—'}</span>
              )}
            </div>
          </div>

          <div className="card" style={{ padding: '12px 14px' }}>
            <div className="row" style={{ justifyContent: 'space-between', marginBottom: 4 }}>
              <span className="stat-label" style={{ margin: 0 }}>公网 IPv6</span>
              <Pill tone={ipv6 ? 'ok' : 'warn'} sq>{ipv6 ? '可用' : loading ? '检测中' : '无公网 v6'}</Pill>
            </div>
            <div className="mono" style={{ fontSize: 13.5, fontWeight: 700, minHeight: 24, wordBreak: 'break-all' }}>
              {ipv6 ? (
                <Copyable value={ipv6} display={maskSensitive(ipv6, privacy)} />
              ) : (
                <span style={{ color: 'var(--muted)' }}>{loading ? '...' : '未检测到或被代理禁用'}</span>
              )}
            </div>
          </div>

          <div className="card" style={{ padding: '12px 14px' }}>
            <div className="row" style={{ justifyContent: 'space-between', marginBottom: 4 }}>
              <span className="stat-label" style={{ margin: 0 }}>出口归属地 / ASN</span>
              {geo?.asn && <Pill tone="accent" sq mono>{privacy ? 'AS****' : geo.asn}</Pill>}
            </div>
            <div style={{ fontSize: 13, fontWeight: 600, minHeight: 24 }}>
              {geo ? (
                privacy ? '已脱敏（点击右上角眼睛恢复）' : (
                  <>
                    <div>{locationText(geo) || '未知地区'}</div>
                    {geo.isp && <div style={{ fontSize: 11.5, color: 'var(--muted)', fontWeight: 500 }}>{geo.isp}</div>}
                  </>
                )
              ) : (
                <span style={{ color: 'var(--muted)' }}>{loading ? '查询中...' : '—'}</span>
              )}
            </div>
          </div>
        </div>
        {native && sysInfo ? (
          <div className="grid-3" style={{ marginTop: 12 }}>
            <div className="card" style={{ padding: '10px 14px' }}>
              <span className="stat-label" style={{ margin: 0 }}>本机内网 IPv4</span>
              <div className="mono" style={{ fontSize: 14, fontWeight: 700, marginTop: 4 }}>
                {sysInfo.primaryIpv4 ? <Copyable value={sysInfo.primaryIpv4} /> : '—'}
              </div>
            </div>
            <div className="card" style={{ padding: '10px 14px' }}>
              <span className="stat-label" style={{ margin: 0 }}>默认网关</span>
              <div className="mono" style={{ fontSize: 14, fontWeight: 700, marginTop: 4 }}>
                {sysInfo.defaultGateway ? <Copyable value={sysInfo.defaultGateway} /> : '—'}
              </div>
            </div>
            <div className="card" style={{ padding: '10px 14px' }}>
              <span className="stat-label" style={{ margin: 0 }}>系统代理 / 网卡</span>
              <div className="mono" style={{ fontSize: 13, fontWeight: 600, marginTop: 4 }}>
                {sysInfo.proxy.httpsEnabled || sysInfo.proxy.httpEnabled
                  ? (sysInfo.proxy.httpsProxy || sysInfo.proxy.httpProxy)
                  : `直连 · ${sysInfo.interfaces.length} 个网卡`}
              </div>
            </div>
          </div>
        ) : (
          <div style={{ fontSize: 11.5, color: 'var(--muted)', marginTop: 10 }}>
            注：受浏览器沙盒限制，网页仅能检测公网出口 IPv4/IPv6；如需查看私网内网 IP、网关、路由表与局域网扫描，请使用桌面客户端。
          </div>
        )}
      </div>

      <div className="section-header">
        <div>
          <h2 className="section-title">{tr(locale, '常用工具直达', 'Pinned Quick Tools')}</h2>
          <div className="section-sub">
            {native
              ? tr(locale, '支持直接按住卡片拖拽换位 · 按 Ctrl / ⌘ + K 可快速搜工具、IP、域名或端口', 'Drag cards to reorder · Press Ctrl / ⌘ + K for instant command search')
              : tr(locale, '支持直接按住卡片拖拽换位，轻点即可打开', 'Drag cards to reorder or click to launch')}
          </div>
        </div>
        <div className="row-wrap" style={{ gap: 6 }}>
          <button type="button" className="btn btn-sm" onClick={() => setPinModalOpen(true)}>
            <Pin size={13} />
            {tr(locale, `自定义固定 (${quickTools.length})`, `Customize (${quickTools.length})`)}
          </button>
          <button type="button" className="btn btn-sm" onClick={() => navigate('/toolbox')}>
            {tr(locale, `查看全部 ${WEB_TOOLS.length + 1} 个工具`, `All ${WEB_TOOLS.length + 1} Tools`)}
            <ArrowRight size={13} />
          </button>
        </div>
      </div>

      {quickTools.length === 0 ? (
        <div className="card">
          <div className="empty-state">
            尚未固定任何工具，点击右上角「自定义固定」挑选你的高频工具。
          </div>
        </div>
      ) : (
        <DndContext
          sensors={pinSensors}
          collisionDetection={closestCenter}
          onDragStart={handlePinDragStart}
          onDragEnd={handlePinDragEnd}
          onDragCancel={() => setActiveDragPinId(null)}
        >
          <SortableContext items={quickTools.map((t) => t.id)} strategy={rectSortingStrategy}>
            <div className="grid-4">
              {quickTools.map((t) => (
                <SortableQuickToolCard key={t.id} entry={t} onOpen={() => navigate(t.path)} />
              ))}
            </div>
          </SortableContext>
          <DragOverlay>
            {activeDragPinId
              ? (() => {
                  const dragged = quickTools.find((x) => x.id === activeDragPinId);
                  if (!dragged) return null;
                  return (
                    <div className="np-sortable-overlay" style={{ width: 240, display: 'flex', flexDirection: 'column', gap: 6 }}>
                      <div className="row" style={{ gap: 8 }}>
                        <span className={`tool-icon ${dragged.tone}`} style={{ width: 28, height: 28, borderRadius: 8 }}>
                          {dragged.isProbe ? <Activity size={15} /> : <ToolGlyph id={dragged.id} size={15} />}
                        </span>
                        <strong style={{ fontSize: 13 }}>{dragged.title}</strong>
                      </div>
                      <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>{dragged.subtitle}</div>
                    </div>
                  );
                })()
              : null}
          </DragOverlay>
        </DndContext>
      )}

      {pinModalOpen && (
        <div
          style={{
            position: 'fixed',
            inset: 0,
            zIndex: 90,
            background: 'rgba(15, 23, 42, 0.55)',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            padding: 16,
          }}
          onClick={() => setPinModalOpen(false)}
        >
          <div
            className="card"
            style={{
              width: 720,
              maxWidth: '100%',
              maxHeight: '84vh',
              display: 'flex',
              flexDirection: 'column',
              gap: 12,
              overflow: 'hidden',
            }}
            onClick={(e) => e.stopPropagation()}
          >
            <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
              <div>
                <strong style={{ fontSize: 15 }}>自定义首页固定工具</strong>
                <div style={{ fontSize: 12, color: 'var(--muted)' }}>
                  勾选高频工具固定到首页「网络概览」，支持调整展示顺序（自动保存在本机）
                </div>
              </div>
              <div className="row-wrap" style={{ gap: 6 }}>
                <button
                  type="button"
                  className="btn btn-sm btn-ghost"
                  onClick={() => {
                    resetPinnedToolIds();
                    toast('已恢复默认固定工具');
                  }}
                >
                  <RotateCcw size={13} />
                  恢复默认
                </button>
                <button type="button" className="btn btn-sm btn-primary" onClick={() => setPinModalOpen(false)}>
                  <Check size={13} />
                  完成
                </button>
              </div>
            </div>

            {quickTools.length > 0 && (
              <div style={{ background: 'var(--surface-2)', border: '1px solid var(--border)', borderRadius: 10, padding: 10 }}>
                <div className="stat-label" style={{ marginBottom: 6 }}>已固定顺序 ({quickTools.length}) · 点左右箭头调序</div>
                <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
                  {quickTools.map((item, idx) => (
                    <span
                      key={item.id}
                      style={{
                        display: 'inline-flex',
                        alignItems: 'center',
                        gap: 4,
                        padding: '3px 7px',
                        borderRadius: 8,
                        border: '1px solid var(--border-strong)',
                        background: 'var(--surface)',
                        fontSize: 12,
                        fontWeight: 600,
                      }}
                    >
                      <span>{item.title}</span>
                      <button
                        type="button"
                        aria-label="左移"
                        disabled={idx === 0}
                        onClick={() => movePinned(idx, -1)}
                        style={{ border: 0, background: 'transparent', padding: 1, cursor: idx === 0 ? 'default' : 'pointer', opacity: idx === 0 ? 0.3 : 0.8, color: 'var(--ink-2)' }}
                      >
                        <ArrowLeft size={11} />
                      </button>
                      <button
                        type="button"
                        aria-label="右移"
                        disabled={idx === quickTools.length - 1}
                        onClick={() => movePinned(idx, 1)}
                        style={{ border: 0, background: 'transparent', padding: 1, cursor: idx === quickTools.length - 1 ? 'default' : 'pointer', opacity: idx === quickTools.length - 1 ? 0.3 : 0.8, color: 'var(--ink-2)' }}
                      >
                        <ArrowRight size={11} />
                      </button>
                      <button
                        type="button"
                        aria-label="取消固定"
                        onClick={() => togglePinTool(item.id)}
                        style={{ border: 0, background: 'transparent', padding: 1, cursor: 'pointer', color: 'var(--muted)' }}
                      >
                        <X size={11} />
                      </button>
                    </span>
                  ))}
                </div>
              </div>
            )}

            <div style={{ position: 'relative' }}>
              <Search size={14} style={{ position: 'absolute', left: 11, top: 10, color: 'var(--muted)', pointerEvents: 'none' }} />
              <input
                className="input input-sm"
                style={{ width: '100%', paddingLeft: 32 }}
                value={pinSearch}
                onChange={(e) => setPinSearch(e.target.value)}
                placeholder="筛选要固定的工具名称或关键词..."
              />
            </div>

            <div style={{ overflowY: 'auto', display: 'flex', flexDirection: 'column', gap: 12, paddingRight: 4 }}>
              {filteredModules.map(({ module: mod, tools }) => (
                <div key={mod.id}>
                  <div className="stat-label" style={{ marginBottom: 6 }}>{mod.title} ({tools.length})</div>
                  <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(260px, 1fr))', gap: 6 }}>
                    {tools.map((t) => {
                      const pinned = isToolPinned(t.id);
                      return (
                        <button
                          key={t.id}
                          type="button"
                          title={t.title}
                          onClick={() => togglePinTool(t.id)}
                          style={{
                            display: 'flex',
                            alignItems: 'center',
                            justifyContent: 'space-between',
                            gap: 8,
                            padding: '8px 10px',
                            borderRadius: 9,
                            border: `1px solid ${pinned ? 'var(--accent)' : 'var(--border)'}`,
                            background: pinned ? 'var(--accent-soft)' : 'var(--surface)',
                            color: pinned ? 'var(--accent)' : 'var(--ink)',
                            fontSize: 12.5,
                            fontWeight: pinned ? 600 : 500,
                            textAlign: 'left',
                            cursor: 'pointer',
                          }}
                        >
                          <span className="row" style={{ gap: 6, minWidth: 0 }}>
                            {t.isProbe ? <Activity size={14} /> : <ToolGlyph id={t.id} size={14} />}
                            <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{t.title}</span>
                          </span>
                          {pinned ? <Check size={14} style={{ flexShrink: 0 }} /> : <Pin size={12} style={{ opacity: 0.45, flexShrink: 0 }} />}
                        </button>
                      );
                    })}
                  </div>
                </div>
              ))}
            </div>
          </div>
        </div>
      )}

      {!native && (
        <div className="card" style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 14, flexWrap: 'wrap' }}>
          <div>
            <div style={{ fontWeight: 700, fontSize: 14 }}>需要局域网扫描、Wi-Fi 信道分析、原生 MTR 或抓包？</div>
            <div style={{ fontSize: 12.5, color: 'var(--muted)', marginTop: 2 }}>
              NetPulse {liveClientVersion} 提供 Windows / macOS / Linux / Android / iOS 原生客户端与独立 CLI，免 root 即可访问完整底层网络能力。
            </div>
          </div>
          <div className="row-wrap">
            <button type="button" className="btn btn-sm" onClick={() => navigate('/desktop')}>
              查看客户端专属功能
            </button>
            <a href={releaseUrl} target="_blank" rel="noreferrer" className="btn btn-sm btn-cta">
              <Download size={13} />
              前往下载
            </a>
          </div>
        </div>
      )}
    </div>
  );
};

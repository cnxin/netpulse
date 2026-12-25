import React, { useState } from 'react';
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
import { GripVertical, Play, Plus, RefreshCw, RotateCcw, Trash2 } from 'lucide-react';
import { toast as sonnerToast } from 'sonner';
import { browserHttpPing } from '../../utils/network';
import { formatMs, readStorage, writeStorage } from '../../utils/format';
import { isTauriNative, nativeBridge } from '../../services/nativeBridge';
import { Banner, PageHeader, Pill } from '../../components/ui';
import { Tooltip } from '../../components/Tooltip';

interface SiteItem {
  id: string;
  name: string;
  url: string;
  group: string;
  custom?: boolean;
}

const DEFAULT_SITES: SiteItem[] = [
  { id: 'google', name: 'Google', url: 'https://www.google.com/generate_204', group: '海外 / AI' },
  { id: 'youtube', name: 'YouTube', url: 'https://www.youtube.com/generate_204', group: '海外 / AI' },
  { id: 'gemini', name: 'Gemini', url: 'https://gemini.google.com/', group: '海外 / AI' },
  { id: 'chatgpt', name: 'ChatGPT', url: 'https://chatgpt.com/', group: '海外 / AI' },
  { id: 'claude', name: 'Claude', url: 'https://claude.ai/', group: '海外 / AI' },
  { id: 'grok', name: 'Grok', url: 'https://grok.com/', group: '海外 / AI' },
  { id: 'github', name: 'GitHub', url: 'https://github.com/', group: '开发' },
  { id: 'cloudflare', name: 'Cloudflare', url: 'https://www.cloudflare.com/', group: '开发' },
  { id: 'baidu', name: '百度', url: 'https://www.baidu.com/', group: '国内' },
  { id: 'bilibili', name: 'Bilibili', url: 'https://www.bilibili.com/', group: '国内' },
  { id: 'alidns', name: '阿里 DNS', url: 'https://dns.alidns.com/', group: '国内' },
  { id: 'tencent', name: '腾讯 DNSPod', url: 'https://doh.pub/', group: '国内' },
];

const STORAGE_KEY = 'np_web_sites_v1';

interface SiteStatus {
  state: 'idle' | 'testing' | 'ok' | 'fail';
  rttMs: number | null;
  msg?: string;
}

const SortableSiteCard: React.FC<{
  site: SiteItem;
  status?: SiteStatus;
  onTest: () => void;
  onRemove: () => void;
}> = ({ site: s, status: st, onTest, onRemove }) => {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id: s.id });

  return (
    <div
      ref={setNodeRef}
      className={`card np-sortable-card${isDragging ? ' dragging' : ''}`}
      style={{
        padding: '13px 14px',
        display: 'flex',
        flexDirection: 'column',
        gap: 8,
        transform: CSS.Transform.toString(transform),
        transition,
      }}
    >
      <div className="row" style={{ justifyContent: 'space-between', gap: 6 }}>
        <div className="row" style={{ minWidth: 0, gap: 4 }}>
          <Tooltip content="按住拖拽排序">
            <button
              type="button"
              className="np-drag-handle"
              style={{ width: 20, height: 22, marginLeft: -4 }}
              aria-label={`拖拽排序 ${s.name}`}
              {...attributes}
              {...listeners}
            >
              <GripVertical size={13} />
            </button>
          </Tooltip>
          <strong style={{ fontSize: 13.5, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{s.name}</strong>
          <Pill sq>{s.group}</Pill>
        </div>
        {st?.state === 'testing' ? (
          <Pill tone="accent" sq><RefreshCw size={11} className="spin" /> 测速</Pill>
        ) : st?.state === 'ok' ? (
          <Pill tone={(st.rttMs ?? 0) > 600 ? 'warn' : 'ok'} sq mono>{formatMs(st.rttMs, 0)} ms</Pill>
        ) : st?.state === 'fail' ? (
          <Pill tone="err" sq>{st.msg}</Pill>
        ) : (
          <Pill sq>待测</Pill>
        )}
      </div>
      <div className="mono" style={{ fontSize: 11, color: 'var(--muted)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
        {s.url}
      </div>
      <div className="row" style={{ justifyContent: 'space-between', marginTop: 2 }}>
        <button type="button" className="btn btn-sm btn-sq" onClick={onTest}>
          单测
        </button>
        <Tooltip content="移除站点">
          <button
            type="button"
            className="icon-btn"
            style={{ width: 28, height: 28 }}
            onClick={onRemove}
            aria-label={`移除 ${s.name}`}
          >
            <Trash2 size={13} />
          </button>
        </Tooltip>
      </div>
    </div>
  );
};

export const SiteCheckPage: React.FC = () => {
  const native = isTauriNative();
  const [proxyMode, setProxyMode] = useState<'system' | 'direct'>('system');
  const [sites, setSites] = useState<SiteItem[]>(() => readStorage(STORAGE_KEY, DEFAULT_SITES));
  const [statuses, setStatuses] = useState<Record<string, SiteStatus>>({});
  const [newName, setNewName] = useState('');
  const [newUrl, setNewUrl] = useState('');
  const [running, setRunning] = useState(false);
  const [activeDragId, setActiveDragId] = useState<string | null>(null);

  const sensors = useSensors(
    useSensor(PointerSensor, { activationConstraint: { distance: 5 } }),
    useSensor(KeyboardSensor, { coordinateGetter: sortableKeyboardCoordinates }),
  );

  const save = (next: SiteItem[]) => {
    setSites(next);
    writeStorage(STORAGE_KEY, next);
  };

  const removeSite = (site: SiteItem) => {
    const idx = sites.findIndex((x) => x.id === site.id);
    save(sites.filter((x) => x.id !== site.id));
    sonnerToast(`已移除站点「${site.name}」`, {
      duration: 5000,
      action: {
        label: '撤销',
        onClick: () => {
          setSites((prev) => {
            if (prev.some((x) => x.id === site.id)) return prev;
            const copy = [...prev];
            copy.splice(Math.min(idx < 0 ? copy.length : idx, copy.length), 0, site);
            writeStorage(STORAGE_KEY, copy);
            return copy;
          });
        },
      },
    });
  };

  const handleDragStart = (ev: DragStartEvent) => {
    setActiveDragId(String(ev.active.id));
  };

  const handleDragEnd = (ev: DragEndEvent) => {
    const { active, over } = ev;
    setActiveDragId(null);
    if (!over || active.id === over.id) return;
    const oldIndex = sites.findIndex((x) => x.id === String(active.id));
    const newIndex = sites.findIndex((x) => x.id === String(over.id));
    if (oldIndex < 0 || newIndex < 0) return;
    save(arrayMove(sites, oldIndex, newIndex));
  };

  const testOne = async (site: SiteItem) => {
    setStatuses((prev) => ({ ...prev, [site.id]: { state: 'testing', rttMs: null } }));
    if (native) {
      try {
        const res = await nativeBridge.httpRequest({
          method: 'GET',
          url: site.url,
          timeoutMs: 5000,
          proxyMode,
          followRedirects: true,
        });
        const reachable = res.status < 500;
        setStatuses((prev) => ({
          ...prev,
          [site.id]: {
            state: reachable ? 'ok' : 'fail',
            rttMs: res.elapsedMs,
            msg: `HTTP ${res.status}`,
          },
        }));
      } catch {
        setStatuses((prev) => ({
          ...prev,
          [site.id]: { state: 'fail', rttMs: null, msg: '超时/不可达' },
        }));
      }
      return;
    }
    const res = await browserHttpPing(site.url, 4500, true);
    setStatuses((prev) => ({
      ...prev,
      [site.id]: {
        state: res.ok ? 'ok' : 'fail',
        rttMs: res.rttMs,
        msg: res.ok ? '可达' : res.status === 'timeout' ? '超时' : '不可达',
      },
    }));
  };

  const testAll = async () => {
    setRunning(true);
    await Promise.all(sites.map((s) => testOne(s)));
    setRunning(false);
  };

  const addSite = () => {
    const rawUrl = newUrl.trim();
    if (!rawUrl) return;
    const url = /^https?:\/\//i.test(rawUrl) ? rawUrl : `https://${rawUrl}`;
    try {
      const u = new URL(url);
      if (u.protocol !== 'https:' && u.protocol !== 'http:') return;
      const name = newName.trim() || u.hostname;
      save([...sites, { id: `c_${Date.now()}`, name, url: u.toString(), group: '自定义', custom: true }]);
      setNewName('');
      setNewUrl('');
    } catch {
      // Ignore invalid URL
    }
  };

  const okCount = sites.filter((s) => statuses[s.id]?.state === 'ok').length;
  const doneCount = sites.filter((s) => statuses[s.id]?.state === 'ok' || statuses[s.id]?.state === 'fail').length;
  const activeDragSite = activeDragId ? sites.find((x) => x.id === activeDragId) : null;

  return (
    <div className="stack">
      <PageHeader
        title="站点 / AI 连通性测试"
        subtitle={
          native
            ? '并发探测常用站点与 AI 服务，默认自动走系统代理并读取真实 HTTP 状态码，支持拖拽调整卡片顺序'
            : '由访客浏览器直接并发探测常用站点与 AI 服务，支持自由增删与拖拽排序'
        }
        back
        badge={<Pill tone="ok">{native ? '联网 · 真实状态码' : '访客本机网络'}</Pill>}
        actions={
          <div className="row">
            {native && (
              <div className="seg">
                <button type="button" className={`seg-btn${proxyMode === 'system' ? ' active' : ''}`} onClick={() => setProxyMode('system')}>
                  系统代理
                </button>
                <button type="button" className={`seg-btn${proxyMode === 'direct' ? ' active' : ''}`} onClick={() => setProxyMode('direct')}>
                  强制直连
                </button>
              </div>
            )}
            <Tooltip content="恢复默认预设列表">
              <button type="button" className="btn btn-sm btn-sq" onClick={() => save(DEFAULT_SITES)}>
                <RotateCcw size={13} /> 重置
              </button>
            </Tooltip>
            <button type="button" className="btn btn-cta btn-sm" onClick={() => void testAll()} disabled={running}>
              {running ? <RefreshCw size={13} className="spin" /> : <Play size={13} />}
              全部检测{doneCount > 0 ? ` (${okCount}/${doneCount})` : ''}
            </button>
          </div>
        }
      />

      {!native && (
        <Banner tone="accent">
          检测直接通过你当前浏览器的网络与代理发起（<span className="mono">fetch no-cors</span>，不经过任何第三方中转服务器）。可达表示能完成 HTTPS 连接并收到响应，但不读取具体 HTTP 状态码（例如 403/地区提示页在网络层仍算可达）。
        </Banner>
      )}

      <div className="card">
        <div className="row-wrap">
          <input className="input" style={{ width: 160 }} value={newName} onChange={(e) => setNewName(e.target.value)} placeholder="名称（可选）" />
          <input
            className="input mono flex-1"
            value={newUrl}
            onChange={(e) => setNewUrl(e.target.value)}
            onKeyDown={(e) => { if (e.key === 'Enter') addSite(); }}
            placeholder="自定义地址，如 https://openai.com"
          />
          <button type="button" className="btn btn-sq" onClick={addSite}>
            <Plus size={14} /> 添加站点
          </button>
        </div>
      </div>

      <DndContext
        sensors={sensors}
        collisionDetection={closestCenter}
        onDragStart={handleDragStart}
        onDragEnd={handleDragEnd}
        onDragCancel={() => setActiveDragId(null)}
      >
        <SortableContext items={sites.map((s) => s.id)} strategy={rectSortingStrategy}>
          <div className="grid-3">
            {sites.map((s) => (
              <SortableSiteCard
                key={s.id}
                site={s}
                status={statuses[s.id]}
                onTest={() => void testOne(s)}
                onRemove={() => removeSite(s)}
              />
            ))}
          </div>
        </SortableContext>
        <DragOverlay>
          {activeDragSite ? (
            <div className="np-sortable-overlay row" style={{ gap: 8 }}>
              <GripVertical size={13} style={{ color: 'var(--accent)' }} />
              <strong style={{ fontSize: 13.5 }}>{activeDragSite.name}</strong>
              <Pill sq>{activeDragSite.group}</Pill>
            </div>
          ) : null}
        </DragOverlay>
      </DndContext>
    </div>
  );
};

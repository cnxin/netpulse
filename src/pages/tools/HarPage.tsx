import React, { useMemo, useState } from 'react';
import type { ColumnDef } from '@tanstack/react-table';
import { Upload } from 'lucide-react';
import { formatBytes } from '../../utils/format';
import { readFileTextSmart } from '../../utils/textEncoding';
import { Banner, PageHeader, Pill, StatBox } from '../../components/ui';
import { FileDropZone } from '../../components/FileDropZone';
import { NpDataTable } from '../../components/NpDataTable';
import { Tooltip } from '../../components/Tooltip';
import { AnimatedNumber } from '../../components/AnimatedNumber';
import { useApp } from '../../context/AppContext';

interface HarEntry {
  index: number;
  method: string;
  url: string;
  host: string;
  status: number;
  size: number;
  time: number;
  mime: string;
}

type StatusGroup = 'all' | '2xx' | '3xx' | '4xx' | '5xx' | 'err';

const SAMPLE_HAR = JSON.stringify({
  log: {
    version: '1.2',
    entries: [
      { request: { method: 'GET', url: 'https://example.com/' }, response: { status: 200, bodySize: 18420, content: { mimeType: 'text/html' } }, time: 112 },
      { request: { method: 'GET', url: 'https://cdn.example.com/app.js' }, response: { status: 200, bodySize: 146000, content: { mimeType: 'application/javascript' } }, time: 86 },
      { request: { method: 'GET', url: 'https://api.example.com/v1/profile' }, response: { status: 200, bodySize: 2140, content: { mimeType: 'application/json' } }, time: 235 },
      { request: { method: 'POST', url: 'https://api.example.com/v1/events' }, response: { status: 204, bodySize: 0, content: { mimeType: 'text/plain' } }, time: 54 },
      { request: { method: 'GET', url: 'https://api.example.com/v1/legacy' }, response: { status: 404, bodySize: 312, content: { mimeType: 'application/json' } }, time: 48 },
      { request: { method: 'GET', url: 'https://img.example.com/hero.webp' }, response: { status: 200, bodySize: 312400, content: { mimeType: 'image/webp' } }, time: 194 },
    ],
  },
});

export const HarPage: React.FC = () => {
  const { toast } = useApp();
  const [entries, setEntries] = useState<HarEntry[]>([]);
  const [filter, setFilter] = useState('');
  const [statusGroup, setStatusGroup] = useState<StatusGroup>('all');
  const [error, setError] = useState<string | null>(null);

  const parseHar = (text: string, sourceName?: string) => {
    setError(null);
    try {
      const json = JSON.parse(text) as { log?: { entries?: Array<Record<string, unknown>> } };
      const raw = json?.log?.entries;
      if (!Array.isArray(raw)) throw new Error('未找到 log.entries 字段，请确认是有效的 HAR 文件');
      const list: HarEntry[] = raw.map((e, idx) => {
        const req = (e.request ?? {}) as Record<string, unknown>;
        const res = (e.response ?? {}) as Record<string, unknown>;
        const content = (res.content ?? {}) as Record<string, unknown>;
        const url = String(req.url ?? '');
        let host = '—';
        try { host = new URL(url).hostname; } catch { /* ignore */ }
        const size = Math.max(0, Number(res._transferSize ?? res.bodySize ?? content.size ?? 0) || 0);
        return {
          index: idx + 1,
          method: String(req.method ?? 'GET'),
          url,
          host,
          status: Number(res.status ?? 0) || 0,
          size,
          time: Math.max(0, Number(e.time ?? 0) || 0),
          mime: String(content.mimeType ?? '').split(';')[0] || '—',
        };
      });
      setEntries(list);
      if (sourceName) toast(`已解析 ${sourceName}（共 ${list.length} 条请求）`);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'HAR 解析失败');
    }
  };

  const onFile = async (file: File | undefined) => {
    if (!file) return;
    try {
      const decoded = await readFileTextSmart(file);
      parseHar(decoded.text, file.name);
    } catch {
      setError('读取 HAR 文件失败');
    }
  };

  const summary = useMemo(() => {
    const total = entries.length;
    const bytes = entries.reduce((a, e) => a + e.size, 0);
    const avgMs = total ? entries.reduce((a, e) => a + e.time, 0) / total : 0;
    const errs = entries.filter((e) => e.status >= 400 || e.status === 0).length;
    const byHost = new Map<string, { count: number; bytes: number }>();
    for (const e of entries) {
      const cur = byHost.get(e.host) ?? { count: 0, bytes: 0 };
      cur.count++;
      cur.bytes += e.size;
      byHost.set(e.host, cur);
    }
    const topHosts = Array.from(byHost.entries()).sort((a, b) => b[1].bytes - a[1].bytes).slice(0, 6);
    const maxTime = Math.max(10, ...entries.map((e) => e.time));
    return { total, bytes, avgMs, errs, topHosts, maxTime };
  }, [entries]);

  const visible = useMemo(() => {
    const low = filter.trim().toLowerCase();
    return entries.filter((e) => {
      if (statusGroup === '2xx' && !(e.status >= 200 && e.status < 300)) return false;
      if (statusGroup === '3xx' && !(e.status >= 300 && e.status < 400)) return false;
      if (statusGroup === '4xx' && !(e.status >= 400 && e.status < 500)) return false;
      if (statusGroup === '5xx' && !(e.status >= 500)) return false;
      if (statusGroup === 'err' && !(e.status >= 400 || e.status === 0)) return false;
      if (!low) return true;
      return (
        e.url.toLowerCase().includes(low) ||
        String(e.status).includes(low) ||
        e.method.toLowerCase().includes(low) ||
        e.mime.toLowerCase().includes(low)
      );
    });
  }, [entries, filter, statusGroup]);

  const columns = useMemo<ColumnDef<HarEntry>[]>(
    () => [
      {
        accessorKey: 'index',
        header: '#',
        cell: ({ getValue }) => <span className="mono" style={{ color: 'var(--muted)' }}>{getValue<number>()}</span>,
      },
      {
        accessorKey: 'method',
        header: '方法',
        cell: ({ getValue }) => <Pill sq mono>{getValue<string>()}</Pill>,
      },
      {
        accessorKey: 'status',
        header: '状态',
        cell: ({ getValue }) => {
          const st = getValue<number>();
          return (
            <Pill tone={st >= 200 && st < 300 ? 'ok' : st >= 400 || st === 0 ? 'err' : 'warn'} sq mono>
              {st}
            </Pill>
          );
        },
      },
      {
        accessorKey: 'url',
        header: 'URL',
        cell: ({ row }) => (
          <Tooltip content={row.original.url}>
            <div className="mono" style={{ maxWidth: 420, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
              {row.original.url}
            </div>
          </Tooltip>
        ),
      },
      {
        accessorKey: 'size',
        header: '体积',
        cell: ({ getValue }) => <span className="mono">{formatBytes(getValue<number>())}</span>,
      },
      {
        accessorKey: 'time',
        header: '耗时',
        cell: ({ getValue }) => {
          const t = getValue<number>();
          return (
            <div style={{ minWidth: 110 }}>
              <div className="mono" style={{ textAlign: 'right' }}>{t.toFixed(0)} ms</div>
              <div className="bar-track">
                <div
                  className="bar-fill"
                  style={{
                    width: `${Math.max(2, (t / summary.maxTime) * 100)}%`,
                    background: t > 300 ? 'var(--warn)' : 'var(--chart-1)',
                  }}
                />
              </div>
            </div>
          );
        },
      },
    ],
    [summary.maxTime],
  );

  return (
    <div className="stack">
      <PageHeader
        title="HAR 流量分析"
        subtitle="纯本地解析 Chrome DevTools / Charles / Reqable 导出的 .har 文件，支持拖放导入、多列排序与分页浏览"
        back
        badge={<Pill tone="ok">纯离线</Pill>}
      />

      <FileDropZone
        className="card"
        maxSize={50 * 1024 * 1024}
        onFiles={(files) => { if (files[0]) void onFile(files[0]); }}
        hint="松手载入 .har 流量归档文件（纯本地解析，不上传网络）"
      >
        <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
          <label className="btn btn-cta btn-sm" style={{ cursor: 'pointer' }}>
            <Upload size={14} />
            选择 .har 文件
            <input type="file" accept=".har,.json,application/json" style={{ display: 'none' }} onChange={(e) => void onFile(e.target.files?.[0])} />
          </label>
          <div className="row">
            <button type="button" className="btn btn-sm btn-sq" onClick={() => parseHar(SAMPLE_HAR, '示例 HAR')}>载入示例 HAR</button>
            {entries.length > 0 && <button type="button" className="btn btn-sm btn-sq" onClick={() => setEntries([])}>清空</button>}
          </div>
        </div>
        <textarea
          className="textarea mono"
          style={{ marginTop: 10, minHeight: 72 }}
          placeholder="也可将 .har 文件直接拖放到此卡片，或粘贴 .har JSON 内容..."
          onPaste={(e) => {
            const text = e.clipboardData.getData('text');
            if (text.trim().startsWith('{')) {
              e.preventDefault();
              parseHar(text);
            }
          }}
        />
      </FileDropZone>

      {error && <Banner tone="err">{error}</Banner>}

      {entries.length > 0 && (
        <>
          <div className="stat-grid">
            <StatBox label="总请求数" value={<AnimatedNumber value={summary.total} />} />
            <StatBox label="总流量" value={formatBytes(summary.bytes)} tone="accent" />
            <StatBox
              label="平均耗时 (ms)"
              value={<AnimatedNumber value={summary.avgMs} format={{ maximumFractionDigits: 1, minimumFractionDigits: 1 }} />}
            />
            <StatBox
              label="4xx/5xx/失败"
              value={<AnimatedNumber value={summary.errs} />}
              tone={summary.errs > 0 ? 'err' : 'ok'}
            />
          </div>

          <div className="card">
            <strong style={{ fontSize: 13.5 }}>按域名流量占比（Top 6）</strong>
            <div style={{ display: 'flex', flexDirection: 'column', gap: 8, marginTop: 10 }}>
              {summary.topHosts.map(([host, info]) => {
                const pct = summary.bytes ? (info.bytes / summary.bytes) * 100 : 0;
                return (
                  <div key={host}>
                    <div className="row" style={{ justifyContent: 'space-between', fontSize: 12 }}>
                      <span className="mono">{host} <span style={{ color: 'var(--muted)' }}>({info.count} 次)</span></span>
                      <span className="mono">{formatBytes(info.bytes)} ({pct.toFixed(1)}%)</span>
                    </div>
                    <div className="bar-track"><div className="bar-fill" style={{ width: `${Math.max(1, pct)}%` }} /></div>
                  </div>
                );
              })}
            </div>
          </div>

          <div className="card card-tight">
            <div className="row-wrap" style={{ padding: 12, borderBottom: '1px solid var(--border)', justifyContent: 'space-between', gap: 8 }}>
              <input
                className="input input-sm"
                style={{ width: 240 }}
                value={filter}
                onChange={(e) => setFilter(e.target.value)}
                placeholder="筛选 URL / 状态码 / 方法 / MIME..."
              />
              <div className="row-wrap" style={{ gap: 6 }}>
                {(
                  [
                    ['all', '全部'],
                    ['2xx', '2xx'],
                    ['3xx', '3xx'],
                    ['4xx', '4xx'],
                    ['5xx', '5xx'],
                    ['err', '仅异常'],
                  ] as const
                ).map(([id, label]) => (
                  <button
                    key={id}
                    type="button"
                    className={`chip${statusGroup === id ? ' active' : ''}`}
                    onClick={() => setStatusGroup(id)}
                  >
                    {label}
                  </button>
                ))}
              </div>
            </div>
            <NpDataTable
              data={visible}
              columns={columns}
              pageSize={25}
              pageSizeOptions={[15, 25, 50, 100]}
              emptyText="当前筛选条件下无匹配请求。"
            />
          </div>
        </>
      )}
    </div>
  );
};

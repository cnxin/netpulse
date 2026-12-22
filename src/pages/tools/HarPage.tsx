import React, { useMemo, useState } from 'react';
import { Upload } from 'lucide-react';
import { formatBytes } from '../../utils/format';
import { readFileTextSmart } from '../../utils/textEncoding';
import { Banner, PageHeader, Pill, StatBox } from '../../components/ui';

interface HarEntry {
  method: string;
  url: string;
  host: string;
  status: number;
  size: number;
  time: number;
  mime: string;
}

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
  const [entries, setEntries] = useState<HarEntry[]>([]);
  const [filter, setFilter] = useState('');
  const [sortBy, setSortBy] = useState<'order' | 'time' | 'size'>('order');
  const [error, setError] = useState<string | null>(null);

  const parseHar = (text: string) => {
    setError(null);
    try {
      const json = JSON.parse(text) as { log?: { entries?: Array<Record<string, unknown>> } };
      const raw = json?.log?.entries;
      if (!Array.isArray(raw)) throw new Error('未找到 log.entries 字段，请确认是有效的 HAR 文件');
      const list: HarEntry[] = raw.map((e) => {
        const req = (e.request ?? {}) as Record<string, unknown>;
        const res = (e.response ?? {}) as Record<string, unknown>;
        const content = (res.content ?? {}) as Record<string, unknown>;
        const url = String(req.url ?? '');
        let host = '—';
        try { host = new URL(url).hostname; } catch { /* ignore */ }
        const size = Math.max(0, Number(res._transferSize ?? res.bodySize ?? content.size ?? 0) || 0);
        return {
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
    } catch (err) {
      setError(err instanceof Error ? err.message : 'HAR 解析失败');
    }
  };

  const onFile = async (file: File | undefined) => {
    if (!file) return;
    try {
      const decoded = await readFileTextSmart(file);
      parseHar(decoded.text);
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
    const list = low
      ? entries.filter((e) => e.url.toLowerCase().includes(low) || String(e.status).includes(low) || e.method.toLowerCase().includes(low))
      : entries;
    if (sortBy === 'time') return [...list].sort((a, b) => b.time - a.time);
    if (sortBy === 'size') return [...list].sort((a, b) => b.size - a.size);
    return list;
  }, [entries, filter, sortBy]);

  return (
    <div className="stack">
      <PageHeader
        title="HAR 流量分析"
        subtitle="纯本地解析 Chrome DevTools / Charles / Reqable 导出的 .har 文件，数据绝不离开浏览器"
        back
        badge={<Pill tone="ok">纯离线</Pill>}
      />

      <div className="card">
        <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
          <label className="btn btn-cta btn-sm" style={{ cursor: 'pointer' }}>
            <Upload size={14} />
            选择 .har 文件
            <input type="file" accept=".har,.json,application/json" style={{ display: 'none' }} onChange={(e) => onFile(e.target.files?.[0])} />
          </label>
          <div className="row">
            <button type="button" className="btn btn-sm btn-sq" onClick={() => parseHar(SAMPLE_HAR)}>载入示例 HAR</button>
            {entries.length > 0 && <button type="button" className="btn btn-sm btn-sq" onClick={() => setEntries([])}>清空</button>}
          </div>
        </div>
        <textarea
          className="textarea mono"
          style={{ marginTop: 10, minHeight: 72 }}
          placeholder="也可直接粘贴 .har JSON 内容，失去焦点或点击上方「载入示例 HAR」解析..."
          onPaste={(e) => {
            const text = e.clipboardData.getData('text');
            if (text.trim().startsWith('{')) {
              e.preventDefault();
              parseHar(text);
            }
          }}
        />
      </div>

      {error && <Banner tone="err">{error}</Banner>}

      {entries.length > 0 && (
        <>
          <div className="stat-grid">
            <StatBox label="总请求数" value={summary.total} />
            <StatBox label="总流量" value={formatBytes(summary.bytes)} tone="accent" />
            <StatBox label="平均耗时 (ms)" value={summary.avgMs.toFixed(1)} />
            <StatBox label="4xx/5xx/失败" value={summary.errs} tone={summary.errs > 0 ? 'err' : 'ok'} />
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
            <div className="row-wrap" style={{ padding: 12, borderBottom: '1px solid var(--border)', justifyContent: 'space-between' }}>
              <input className="input input-sm" style={{ width: 240 }} value={filter} onChange={(e) => setFilter(e.target.value)} placeholder="筛选 URL / 状态码 / 方法..." />
              <div className="seg">
                <button type="button" className={`seg-btn${sortBy === 'order' ? ' active' : ''}`} onClick={() => setSortBy('order')}>原始顺序</button>
                <button type="button" className={`seg-btn${sortBy === 'time' ? ' active' : ''}`} onClick={() => setSortBy('time')}>耗时降序</button>
                <button type="button" className={`seg-btn${sortBy === 'size' ? ' active' : ''}`} onClick={() => setSortBy('size')}>体积降序</button>
              </div>
            </div>
            <div className="table-wrap">
              <table className="np-table">
                <thead>
                  <tr>
                    <th>方法</th>
                    <th>状态</th>
                    <th>URL</th>
                    <th className="num">体积</th>
                    <th className="num" style={{ minWidth: 110 }}>耗时</th>
                  </tr>
                </thead>
                <tbody>
                  {visible.slice(0, 200).map((e, i) => (
                    <tr key={i}>
                      <td><Pill sq mono>{e.method}</Pill></td>
                      <td><Pill tone={e.status >= 200 && e.status < 300 ? 'ok' : e.status >= 400 || e.status === 0 ? 'err' : 'warn'} sq mono>{e.status}</Pill></td>
                      <td className="mono" style={{ maxWidth: 420, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }} title={e.url}>{e.url}</td>
                      <td className="num">{formatBytes(e.size)}</td>
                      <td className="num">
                        {e.time.toFixed(0)} ms
                        <div className="bar-track"><div className="bar-fill" style={{ width: `${Math.max(2, (e.time / summary.maxTime) * 100)}%`, background: e.time > 300 ? 'var(--warn)' : 'var(--chart-1)' }} /></div>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>
        </>
      )}
    </div>
  );
};

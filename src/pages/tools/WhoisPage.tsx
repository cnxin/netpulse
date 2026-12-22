import React, { useState } from 'react';
import { RefreshCw } from 'lucide-react';
import { EPP_STATUS_ZH } from '../../data/reference';
import { fetchWithTimeout } from '../../utils/network';
import { Banner, Copyable, PageHeader, Pill } from '../../components/ui';

interface RdapSummary {
  domain: string;
  registrar?: string;
  created?: string;
  updated?: string;
  expires?: string;
  daysLeft?: number;
  statuses: string[];
  nameservers: string[];
  raw: string;
}

export const WhoisPage: React.FC = () => {
  const [domain, setDomain] = useState('example.com');
  const [loading, setLoading] = useState(false);
  const [data, setData] = useState<RdapSummary | null>(null);
  const [error, setError] = useState<string | null>(null);

  const run = async () => {
    const clean = domain.trim().toLowerCase().replace(/^https?:\/\//, '').split(/[/?#:]/)[0];
    if (!clean || !clean.includes('.')) return;
    setLoading(true);
    setError(null);
    setData(null);
    try {
      const res = await fetchWithTimeout(`https://rdap.org/domain/${encodeURIComponent(clean)}`, { headers: { Accept: 'application/rdap+json, application/json' } }, 7000);
      if (!res.ok) throw new Error(res.status === 404 ? '未查询到该域名的 RDAP 记录（可能未注册或该后缀暂不支持 RDAP）' : `HTTP ${res.status}`);
      const j = (await res.json()) as Record<string, unknown>;
      const events = (Array.isArray(j.events) ? j.events : []) as Array<{ eventAction?: string; eventDate?: string }>;
      const findEvent = (act: string) => events.find((e) => e.eventAction?.toLowerCase() === act)?.eventDate;
      const created = findEvent('registration');
      const updated = findEvent('last changed');
      const expires = findEvent('expiration');
      const daysLeft = expires ? Math.round((new Date(expires).getTime() - Date.now()) / 86400000) : undefined;
      const entities = (Array.isArray(j.entities) ? j.entities : []) as Array<{ roles?: string[]; vcardArray?: unknown[] }>;
      let registrar: string | undefined;
      for (const ent of entities) {
        if (ent.roles?.includes('registrar') && Array.isArray(ent.vcardArray) && Array.isArray(ent.vcardArray[1])) {
          const fn = (ent.vcardArray[1] as unknown[][]).find((row) => row[0] === 'fn');
          if (fn && typeof fn[3] === 'string') registrar = fn[3];
        }
      }
      const statuses = (Array.isArray(j.status) ? j.status : []).map(String);
      const nameservers = (Array.isArray(j.nameservers) ? j.nameservers : [])
        .map((ns) => String((ns as { ldhName?: string }).ldhName ?? ''))
        .filter(Boolean);
      setData({
        domain: String(j.ldhName ?? clean),
        registrar,
        created,
        updated,
        expires,
        daysLeft,
        statuses,
        nameservers,
        raw: JSON.stringify(j, null, 2),
      });
    } catch (err) {
      setError(err instanceof Error ? err.message : 'RDAP 查询失败（部分国别后缀或注册局未开放 CORS，可改用客户端）');
    } finally {
      setLoading(false);
    }
  };

  const fmtDate = (iso?: string) => (iso ? new Date(iso).toLocaleString('zh-CN', { hour12: false }) : '—');

  return (
    <div className="stack">
      <PageHeader title="RDAP 域名查询" subtitle="基于标准 RDAP 协议查询域名注册商、到期日、NS 与 EPP 状态码中文释义" back />

      <div className="card">
        <div className="row-wrap">
          <input
            className="input mono flex-1"
            value={domain}
            onChange={(e) => setDomain(e.target.value)}
            onKeyDown={(e) => { if (e.key === 'Enter' && !loading) void run(); }}
            placeholder="输入顶级域名，如 example.com / github.com"
          />
          <button type="button" className="btn btn-cta" onClick={() => void run()} disabled={loading}>
            {loading && <RefreshCw size={14} className="spin" />}
            查询 RDAP
          </button>
        </div>
      </div>

      {error && <Banner tone="err">{error}</Banner>}

      {data && (
        <>
          <div className="grid-2">
            <div className="card">
              <div className="stat-label">域名</div>
              <div style={{ fontSize: 16, fontWeight: 700 }}><Copyable value={data.domain} /></div>
              <div className="stat-label" style={{ marginTop: 10 }}>注册商</div>
              <div style={{ fontSize: 13.5, fontWeight: 600 }}>{data.registrar ?? '—'}</div>
            </div>
            <div className="card">
              <div className="row" style={{ justifyContent: 'space-between' }}>
                <span className="stat-label">到期时间</span>
                {data.daysLeft !== undefined && (
                  <Pill tone={data.daysLeft < 30 ? 'err' : data.daysLeft < 90 ? 'warn' : 'ok'} sq>
                    {data.daysLeft >= 0 ? `剩余 ${data.daysLeft} 天` : `已过期 ${-data.daysLeft} 天`}
                  </Pill>
                )}
              </div>
              <div className="mono" style={{ fontSize: 13.5, fontWeight: 700 }}>{fmtDate(data.expires)}</div>
              <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 8 }}>
                注册：{fmtDate(data.created)} · 更新：{fmtDate(data.updated)}
              </div>
            </div>
          </div>

          <div className="grid-2">
            <div className="card">
              <strong style={{ fontSize: 13.5 }}>域名服务器（NS）</strong>
              <div style={{ display: 'flex', flexDirection: 'column', gap: 6, marginTop: 8 }}>
                {data.nameservers.length === 0 ? <span style={{ color: 'var(--muted)', fontSize: 12.5 }}>—</span> : data.nameservers.map((ns) => <Copyable key={ns} value={ns} />)}
              </div>
            </div>
            <div className="card">
              <strong style={{ fontSize: 13.5 }}>状态码（EPP）</strong>
              <div style={{ display: 'flex', flexDirection: 'column', gap: 6, marginTop: 8 }}>
                {data.statuses.map((s) => {
                  const key = s.toLowerCase().replace(/\s+/g, '');
                  return (
                    <div key={s} style={{ fontSize: 12.5 }}>
                      <Pill sq mono>{s}</Pill>
                      {EPP_STATUS_ZH[key] && <span style={{ marginLeft: 6, color: 'var(--muted)' }}>{EPP_STATUS_ZH[key]}</span>}
                    </div>
                  );
                })}
              </div>
            </div>
          </div>
        </>
      )}
    </div>
  );
};

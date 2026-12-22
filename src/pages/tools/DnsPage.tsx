import React, { useEffect, useMemo, useState } from 'react';
import { RefreshCw } from 'lucide-react';
import { useApp } from '../../context/AppContext';
import { DNS_RECORD_TYPES, DOH_RESOLVERS, queryDoh, type DnsResult } from '../../utils/network';
import { Banner, Copyable, PageHeader, Pill } from '../../components/ui';

export const DnsPage: React.FC = () => {
  const { route } = useApp();
  const [domain, setDomain] = useState('example.com');
  const [recordType, setRecordType] = useState<string>('A');
  const [loading, setLoading] = useState(false);
  const [results, setResults] = useState<DnsResult[]>([]);

  const run = async (target = domain, type = recordType) => {
    const clean = target.trim().replace(/^https?:\/\//i, '').split(/[/?#:]/)[0];
    if (!clean) return;
    setLoading(true);
    const list = await Promise.all(DOH_RESOLVERS.map((r) => queryDoh(r, clean, type)));
    setResults(list);
    setLoading(false);
  };

  useEffect(() => {
    if (route.query) {
      setDomain(route.query);
      void run(route.query, recordType);
    }
  }, [route.query]);

  const consistency = useMemo(() => {
    const ok = results.filter((r) => !r.error && r.answers.length > 0);
    if (ok.length < 2) return null;
    const sigs = ok.map((r) => r.answers.map((a) => `${a.type}:${a.data.toLowerCase()}`).sort().join('|'));
    const allSame = sigs.every((s) => s === sigs[0]);
    return allSame ? 'same' : 'diff';
  }, [results]);

  return (
    <div className="stack">
      <PageHeader
        title="DNS 多源解析对比"
        subtitle="由访客浏览器并发查询阿里 / 腾讯 / Cloudflare / Google DoH，快速发现分流与解析差异"
        back
        badge={<Pill tone="ok">访客本机网络</Pill>}
      />

      <div className="card">
        <div className="row-wrap">
          <input
            className="input mono flex-1"
            value={domain}
            onChange={(e) => setDomain(e.target.value)}
            onKeyDown={(e) => { if (e.key === 'Enter' && !loading) void run(); }}
            placeholder="输入域名，如 github.com / example.com"
          />
          <button type="button" className="btn btn-cta" onClick={() => void run()} disabled={loading}>
            {loading && <RefreshCw size={14} className="spin" />}
            并发查询
          </button>
        </div>
        <div className="row-wrap" style={{ marginTop: 10 }}>
          {DNS_RECORD_TYPES.map((t) => (
            <button
              key={t}
              type="button"
              className={`chip mono${recordType === t ? ' active' : ''}`}
              onClick={() => {
                setRecordType(t);
                if (results.length > 0) void run(domain, t);
              }}
            >
              {t}
            </button>
          ))}
        </div>
      </div>

      {consistency === 'same' && (
        <Banner tone="ok">所有成功响应的 DNS 返回结果完全一致。</Banner>
      )}
      {consistency === 'diff' && (
        <Banner tone="warn">不同 DNS 源返回的解析记录存在差异（常见于 CDN 就近调度、ECS 或国内外分流）。</Banner>
      )}

      {results.length === 0 ? (
        <div className="card">
          <div className="empty-state">输入域名并点击「并发查询」，结果将直接从你的浏览器发出（若海外 DoH 超时，表示当前浏览器未走可访问海外的网络/代理）。</div>
        </div>
      ) : (
        <div className="stack">
          {results.map((r) => (
            <div key={r.id} className="card">
              <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 8 }}>
                <div className="row">
                  <strong style={{ fontSize: 14 }}>{r.name}</strong>
                  <Pill sq>{r.region}</Pill>
                </div>
                <Pill tone={r.error ? 'err' : r.rttMs > 300 ? 'warn' : 'ok'} sq mono>
                  {r.rttMs} ms
                </Pill>
              </div>
              {r.error ? (
                <div style={{ fontSize: 12.5, color: 'var(--err)' }}>{r.error}</div>
              ) : r.answers.length === 0 ? (
                <div style={{ fontSize: 12.5, color: 'var(--muted)' }}>无 {recordType} 记录</div>
              ) : (
                <div style={{ display: 'flex', flexDirection: 'column', gap: 6 }}>
                  {r.answers.map((a, i) => (
                    <div key={i} className="row" style={{ justifyContent: 'space-between', gap: 10 }}>
                      <div className="row" style={{ minWidth: 0 }}>
                        <Pill tone="accent" sq mono>{a.type}</Pill>
                        <Copyable value={a.data} />
                      </div>
                      <span className="mono" style={{ fontSize: 11.5, color: 'var(--muted)', flexShrink: 0 }}>
                        TTL {a.ttl}s
                      </span>
                    </div>
                  ))}
                </div>
              )}
            </div>
          ))}
        </div>
      )}
    </div>
  );
};

import React, { useMemo, useState } from 'react';
import { COMMON_PORTS, HTTP_STATUSES, RESERVED_CIDRS } from '../../data/reference';
import { PageHeader, Pill } from '../../components/ui';

export const ReferencePage: React.FC = () => {
  const [tab, setTab] = useState<'ports' | 'http' | 'cidr'>('ports');
  const [q, setQ] = useState('');
  const low = q.trim().toLowerCase();

  const ports = useMemo(() => COMMON_PORTS.filter((p) => !low || `${p.port} ${p.proto} ${p.service} ${p.desc}`.toLowerCase().includes(low)), [low]);
  const statuses = useMemo(() => HTTP_STATUSES.filter((s) => !low || `${s.code} ${s.name} ${s.desc}`.toLowerCase().includes(low)), [low]);
  const cidrs = useMemo(() => RESERVED_CIDRS.filter((c) => !low || `${c.cidr} ${c.rfc} ${c.desc}`.toLowerCase().includes(low)), [low]);

  return (
    <div className="stack">
      <PageHeader title="端口与协议速查" subtitle="离线秒搜常用 TCP/UDP 端口、HTTP 状态码与 RFC 保留网段" back badge={<Pill tone="ok">纯离线</Pill>} />

      <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
        <div className="seg">
          <button type="button" className={`seg-btn${tab === 'ports' ? ' active' : ''}`} onClick={() => setTab('ports')}>常用端口 ({COMMON_PORTS.length})</button>
          <button type="button" className={`seg-btn${tab === 'http' ? ' active' : ''}`} onClick={() => setTab('http')}>HTTP 状态码 ({HTTP_STATUSES.length})</button>
          <button type="button" className={`seg-btn${tab === 'cidr' ? ' active' : ''}`} onClick={() => setTab('cidr')}>保留网段 ({RESERVED_CIDRS.length})</button>
        </div>
        <input className="input input-sm" style={{ width: 240 }} value={q} onChange={(e) => setQ(e.target.value)} placeholder="搜索端口号、协议、状态码..." />
      </div>

      <div className="card card-tight">
        <div className="table-wrap">
          {tab === 'ports' && (
            <table className="np-table">
              <thead><tr><th>端口</th><th>协议</th><th>服务</th><th>说明</th></tr></thead>
              <tbody>
                {ports.map((p) => (
                  <tr key={p.port}><td className="mono" style={{ fontWeight: 700 }}>{p.port}</td><td><Pill sq mono>{p.proto}</Pill></td><td style={{ fontWeight: 600 }}>{p.service}</td><td style={{ color: 'var(--ink-2)' }}>{p.desc}</td></tr>
                ))}
              </tbody>
            </table>
          )}
          {tab === 'http' && (
            <table className="np-table">
              <thead><tr><th>状态码</th><th>名称</th><th>说明</th></tr></thead>
              <tbody>
                {statuses.map((s) => (
                  <tr key={s.code}>
                    <td><Pill tone={s.group === '2xx' ? 'ok' : s.group === '3xx' ? 'accent' : s.group === '4xx' ? 'warn' : s.group === '5xx' ? 'err' : 'neutral'} sq mono>{s.code}</Pill></td>
                    <td className="mono" style={{ fontWeight: 600 }}>{s.name}</td>
                    <td style={{ color: 'var(--ink-2)' }}>{s.desc}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
          {tab === 'cidr' && (
            <table className="np-table">
              <thead><tr><th>网段 (CIDR)</th><th>标准</th><th>用途说明</th></tr></thead>
              <tbody>
                {cidrs.map((c) => (
                  <tr key={c.cidr}><td className="mono" style={{ fontWeight: 700 }}>{c.cidr}</td><td><Pill sq mono>{c.rfc}</Pill></td><td style={{ color: 'var(--ink-2)' }}>{c.desc}</td></tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      </div>
    </div>
  );
};

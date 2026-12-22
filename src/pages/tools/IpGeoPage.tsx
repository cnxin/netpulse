import React, { useEffect, useState } from 'react';
import { RefreshCw } from 'lucide-react';
import { useApp } from '../../context/AppContext';
import { detectPublicIp, locationText, lookupIpGeo, type PublicIpInfo } from '../../utils/network';
import { CopyButton, Copyable, PageHeader, Pill } from '../../components/ui';

export const IpGeoPage: React.FC = () => {
  const { route } = useApp();
  const [input, setInput] = useState('1.1.1.1\n8.8.8.8\n223.5.5.5');
  const [loading, setLoading] = useState(false);
  const [rows, setRows] = useState<PublicIpInfo[]>([]);

  const run = async (raw = input) => {
    const ips = Array.from(new Set(raw.split(/[\r\n,，;\s]+/).map((s) => s.trim()).filter(Boolean))).slice(0, 20);
    if (ips.length === 0) return;
    setLoading(true);
    const out = await Promise.all(ips.map((ip) => lookupIpGeo(ip)));
    setRows(out);
    setLoading(false);
  };

  useEffect(() => {
    if (route.query) {
      setInput(route.query);
      void run(route.query);
    }
  }, [route.query]);

  const querySelf = async () => {
    setLoading(true);
    const [v4, v6] = await Promise.all([detectPublicIp(4), detectPublicIp(6)]);
    const list = [v4, v6].filter((x): x is string => Boolean(x));
    if (list.length > 0) {
      setInput(list.join('\n'));
      await run(list.join('\n'));
    } else {
      setLoading(false);
    }
  };

  const tsv = ['IP\t归属地\tASN\t运营商\t状态', ...rows.map((r) => `${r.ip}\t${locationText(r)}\t${r.asn ?? ''}\t${r.isp ?? ''}\t${r.error ?? '正常'}`)].join('\n');

  return (
    <div className="stack">
      <PageHeader title="IP 归属地与 ASN" subtitle="支持单个或批量查询（每行一个 IPv4/IPv6，最多 20 条）" back />

      <div className="card">
        <label className="label">输入 IP 地址（支持换行 / 逗号 / 空格分隔）</label>
        <textarea className="textarea mono" style={{ minHeight: 88 }} value={input} onChange={(e) => setInput(e.target.value)} />
        <div className="row-wrap" style={{ marginTop: 10, justifyContent: 'space-between' }}>
          <button type="button" className="btn btn-sm btn-sq" onClick={() => void querySelf()} disabled={loading}>
            填入本机公网 IP
          </button>
          <div className="row">
            {rows.length > 0 && <CopyButton text={tsv} label="复制 TSV" />}
            <button type="button" className="btn btn-cta btn-sm" onClick={() => void run()} disabled={loading}>
              {loading && <RefreshCw size={13} className="spin" />}
              批量查询
            </button>
          </div>
        </div>
      </div>

      {rows.length > 0 && (
        <div className="card card-tight">
          <div className="table-wrap">
            <table className="np-table">
              <thead>
                <tr>
                  <th>IP</th>
                  <th>归属地</th>
                  <th>ASN</th>
                  <th>运营商 / 组织</th>
                  <th>数据源</th>
                </tr>
              </thead>
              <tbody>
                {rows.map((r) => (
                  <tr key={r.ip}>
                    <td><Copyable value={r.ip} /></td>
                    <td>{r.error ? <span style={{ color: 'var(--err)' }}>{r.error}</span> : locationText(r) || '—'}</td>
                    <td>{r.asn ? <Pill tone="accent" sq mono>{r.asn}</Pill> : '—'}</td>
                    <td style={{ color: 'var(--ink-2)' }}>{r.isp ?? '—'}</td>
                    <td className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>{r.source ?? '—'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}
    </div>
  );
};

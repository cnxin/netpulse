import React, { useEffect, useMemo, useState } from 'react';
import { useApp } from '../../context/AppContext';
import { calcIpv4Subnet, calcIpv6Subnet, macToEui64, splitVlsm, summarizeIpv4Cidrs } from '../../utils/subnet';
import { Banner, CopyButton, Copyable, PageHeader, Pill } from '../../components/ui';

export const SubnetPage: React.FC = () => {
  const { route } = useApp();
  const [tab, setTab] = useState<'v4' | 'vlsm' | 'agg' | 'v6'>('v4');
  const [v4In, setV4In] = useState('192.168.1.10/24');
  const [vlsmBase, setVlsmBase] = useState('192.168.10.0/24');
  const [vlsmReq, setVlsmReq] = useState('办公区: 100\n服务器: 50\n访客: 20\n管理: 10');
  const [aggIn, setAggIn] = useState('10.0.0.0/24\n10.0.1.0/24\n10.0.2.0/24\n10.0.3.0/24\n10.0.8.0/24');
  const [v6In, setV6In] = useState('2001:db8:85a3::8a2e:370:7334/64');
  const [euiMac, setEuiMac] = useState('A4:83:E7:11:22:33');
  const [euiPrefix, setEuiPrefix] = useState('fe80::');

  useEffect(() => {
    if (route.query) {
      if (route.query.includes(':')) { setTab('v6'); setV6In(route.query); }
      else { setTab('v4'); setV4In(route.query); }
    }
  }, [route.query]);

  const v4 = useMemo(() => calcIpv4Subnet(v4In), [v4In]);
  const vlsm = useMemo(() => {
    const reqs = vlsmReq.split(/\r?\n/).map((line, i) => {
      const s = line.trim();
      if (!s) return null;
      const parts = s.split(/[:：,\s]+/);
      const last = Number(parts[parts.length - 1]);
      const label = parts.length > 1 ? parts.slice(0, -1).join(' ') : `子网 ${i + 1}`;
      return { label, hosts: last };
    }).filter((x): x is { label: string; hosts: number } => Boolean(x));
    return splitVlsm(vlsmBase, reqs);
  }, [vlsmBase, vlsmReq]);
  const agg = useMemo(() => summarizeIpv4Cidrs(aggIn.split(/\r?\n/)), [aggIn]);
  const v6 = useMemo(() => calcIpv6Subnet(v6In), [v6In]);
  const eui = useMemo(() => macToEui64(euiMac, euiPrefix), [euiMac, euiPrefix]);

  return (
    <div className="stack">
      <PageHeader title="子网掩码与 CIDR 计算" subtitle="IPv4/IPv6 CIDR、32 位二进制网络/主机位、VLSM 拆分、CIDR 聚合与 EUI-64" back badge={<Pill tone="ok">纯离线</Pill>} />

      <div className="seg">
        {([['v4', 'IPv4 CIDR'], ['vlsm', 'VLSM 拆分'], ['agg', 'CIDR 聚合'], ['v6', 'IPv6 / EUI-64']] as const).map(([id, label]) => (
          <button key={id} type="button" className={`seg-btn${tab === id ? ' active' : ''}`} onClick={() => setTab(id)}>{label}</button>
        ))}
      </div>

      {tab === 'v4' && (
        <div className="stack">
          <div className="card">
            <label className="label">输入 IPv4 / CIDR 或点分掩码（例如 192.168.1.10/24 或 10.0.0.1/255.255.240.0）</label>
            <input className="input mono" value={v4In} onChange={(e) => setV4In(e.target.value)} />
            {v4 && (
              <div style={{ marginTop: 12 }}>
                <div className="row" style={{ justifyContent: 'space-between', fontSize: 12, marginBottom: 4 }}>
                  <span>快捷调节前缀长度：<strong className="mono">/{v4.prefix}</strong></span>
                  <span style={{ color: 'var(--muted)' }}>蓝 = 网络位 ({v4.prefix}) · 绿 = 主机位 ({32 - v4.prefix})</span>
                </div>
                <input
                  type="range"
                  min={0}
                  max={32}
                  value={v4.prefix}
                  style={{ width: '100%' }}
                  onChange={(e) => setV4In(`${v4.ip}/${e.target.value}`)}
                />
                <div className="bit-bar" style={{ marginTop: 8 }}>
                  {[0, 1, 2, 3].map((oct) => (
                    <span key={oct} className="bit-octet">
                      {v4.binary.slice(oct * 8, oct * 8 + 8).split('').map((b, bi) => {
                        const pos = oct * 8 + bi;
                        return <span key={bi} className={`bit-cell ${pos < v4.prefix ? 'net' : 'host'}`}>{b}</span>;
                      })}
                    </span>
                  ))}
                </div>
              </div>
            )}
          </div>
          {!v4 ? (
            <Banner tone="err">无效的 IPv4 或子网掩码格式</Banner>
          ) : (
            <div className="card card-tight">
              <table className="np-table">
                <tbody>
                  {[
                    ['网络地址 (CIDR)', `${v4.network}/${v4.prefix}`],
                    ['子网掩码', v4.mask],
                    ['反掩码 (Wildcard)', v4.wildcard],
                    ['广播地址', v4.broadcast],
                    ['首个可用 IP', v4.firstUsable],
                    ['末个可用 IP', v4.lastUsable],
                    ['总地址数 / 可用主机数', `${v4.total.toLocaleString()} / ${v4.usable.toLocaleString()}${v4.prefix === 31 ? ' (RFC 3021 点对点)' : ''}`],
                    ['地址类别与范围', `${v4.cls} · ${v4.scope}`],
                  ].map(([k, val]) => (
                    <tr key={k}><td style={{ width: 200, color: 'var(--muted)' }}>{k}</td><td><Copyable value={val} /></td></tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}

      {tab === 'vlsm' && (
        <div className="stack">
          <div className="card">
            <label className="label">基础网段</label>
            <input className="input mono" value={vlsmBase} onChange={(e) => setVlsmBase(e.target.value)} />
            <label className="label" style={{ marginTop: 10 }}>每行一个需求（格式：名称: 主机数，或直接写数字）</label>
            <textarea className="textarea mono" value={vlsmReq} onChange={(e) => setVlsmReq(e.target.value)} />
          </div>
          {vlsm.error ? <Banner tone="err">{vlsm.error}</Banner> : (
            <div className="card card-tight">
              <div className="table-wrap">
                <table className="np-table">
                  <thead><tr><th>分组</th><th className="num">需求</th><th>分配 CIDR</th><th className="num">可用数</th><th>掩码</th><th>可用范围</th></tr></thead>
                  <tbody>
                    {vlsm.rows!.map((r, i) => (
                      <tr key={i}>
                        <td style={{ fontWeight: 600 }}>{r.label}</td>
                        <td className="num">{r.needed}</td>
                        <td><Copyable value={r.cidr} /></td>
                        <td className="num">{r.allocated}</td>
                        <td className="mono">{r.mask}</td>
                        <td className="mono">{r.range}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </div>
          )}
        </div>
      )}

      {tab === 'agg' && (
        <div className="grid-2">
          <div className="card">
            <label className="label">输入待聚合的 IPv4 / CIDR（每行一条）</label>
            <textarea className="textarea mono" style={{ minHeight: 160 }} value={aggIn} onChange={(e) => setAggIn(e.target.value)} />
          </div>
          <div className="card">
            <div className="row" style={{ justifyContent: 'space-between', marginBottom: 8 }}>
              <label className="label" style={{ margin: 0 }}>最小精确汇总结果</label>
              {agg.cidrs && <CopyButton text={agg.cidrs.join('\n')} label="复制" />}
            </div>
            {agg.error ? <Banner tone="err">{agg.error}</Banner> : <pre className="code-block" style={{ minHeight: 160 }}>{agg.cidrs!.join('\n')}</pre>}
          </div>
        </div>
      )}

      {tab === 'v6' && (
        <div className="stack">
          <div className="card">
            <label className="label">IPv6 / 前缀</label>
            <input className="input mono" value={v6In} onChange={(e) => setV6In(e.target.value)} />
            {v6 ? (
              <table className="np-table" style={{ marginTop: 10 }}>
                <tbody>
                  <tr><td style={{ width: 160, color: 'var(--muted)' }}>压缩格式</td><td><Copyable value={v6.compressed} /></td></tr>
                  <tr><td style={{ color: 'var(--muted)' }}>完整展开</td><td><Copyable value={v6.expanded} /></td></tr>
                  <tr><td style={{ color: 'var(--muted)' }}>所属前缀</td><td><Copyable value={`${v6.network}/${v6.prefix}`} /></td></tr>
                  <tr><td style={{ color: 'var(--muted)' }}>末地址</td><td><Copyable value={v6.last} /></td></tr>
                  <tr><td style={{ color: 'var(--muted)' }}>地址作用域</td><td><Pill tone="accent" sq>{v6.scope}</Pill></td></tr>
                </tbody>
              </table>
            ) : <div style={{ color: 'var(--err)', fontSize: 12, marginTop: 8 }}>无效 IPv6 地址</div>}
          </div>
          <div className="card">
            <strong style={{ fontSize: 13.5, display: 'block', marginBottom: 8 }}>MAC → IPv6 EUI-64 生成</strong>
            <div className="grid-2">
              <div><label className="label">MAC 地址</label><input className="input mono" value={euiMac} onChange={(e) => setEuiMac(e.target.value)} /></div>
              <div><label className="label">/64 前缀</label><input className="input mono" value={euiPrefix} onChange={(e) => setEuiPrefix(e.target.value)} /></div>
            </div>
            <div style={{ marginTop: 10 }}>
              {eui ? <Copyable value={eui} /> : <span style={{ color: 'var(--err)', fontSize: 12 }}>请输入有效的 MAC 地址与 IPv6 前缀</span>}
            </div>
          </div>
        </div>
      )}
    </div>
  );
};

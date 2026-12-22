import React, { useMemo, useState } from 'react';
import { formatDurationSec } from '../../utils/format';
import { PageHeader, Pill } from '../../components/ui';

const UNITS = [
  { id: 'bps', label: 'bps', toBps: 1 },
  { id: 'Kbps', label: 'Kbps', toBps: 1e3 },
  { id: 'Mbps', label: 'Mbps', toBps: 1e6 },
  { id: 'Gbps', label: 'Gbps', toBps: 1e9 },
  { id: 'KB/s', label: 'KB/s (1024)', toBps: 1024 * 8 },
  { id: 'MB/s', label: 'MB/s (1024²)', toBps: 1024 * 1024 * 8 },
  { id: 'GB/s', label: 'GB/s (1024³)', toBps: 1024 * 1024 * 1024 * 8 },
];

const MTU_TABLE = [
  { name: '标准以太网 (Ethernet)', overhead: '0 B', mtu: 1500, mss4: 1460, mss6: 1440 },
  { name: '802.1Q VLAN (双层 QinQ)', overhead: '4 / 8 B', mtu: 1496, mss4: 1456, mss6: 1436 },
  { name: 'PPPoE 拨号宽带', overhead: '8 B', mtu: 1492, mss4: 1452, mss6: 1432 },
  { name: 'GRE 隧道', overhead: '24 B', mtu: 1476, mss4: 1436, mss6: 1416 },
  { name: 'VXLAN (IPv4 承载)', overhead: '50 B', mtu: 1450, mss4: 1410, mss6: 1390 },
  { name: 'WireGuard (IPv4 承载)', overhead: '60 B', mtu: 1420, mss4: 1380, mss6: 1360 },
  { name: 'WireGuard (PPPoE + IPv6)', overhead: '88 B', mtu: 1412, mss4: 1372, mss6: 1352 },
  { name: 'IPsec ESP (NAT-T)', overhead: '~62 B', mtu: 1438, mss4: 1398, mss6: 1378 },
  { name: 'OpenVPN (UDP 典型)', overhead: '~60–100 B', mtu: 1400, mss4: 1360, mss6: 1340 },
  { name: '巨型帧 (Jumbo Frame)', overhead: '局域网直连', mtu: 9000, mss4: 8960, mss6: 8940 },
];

export const BandwidthPage: React.FC = () => {
  const [val, setVal] = useState('1000');
  const [unit, setUnit] = useState('Mbps');
  const [fileSize, setFileSize] = useState('10');
  const [fileUnit, setFileUnit] = useState<'MB' | 'GB' | 'TB'>('GB');
  const [overheadPct, setOverheadPct] = useState(10);

  const bps = useMemo(() => {
    const n = Number(val);
    const u = UNITS.find((x) => x.id === unit)!;
    return Number.isFinite(n) && n >= 0 ? n * u.toBps : 0;
  }, [val, unit]);

  const transfer = useMemo(() => {
    const sz = Number(fileSize);
    if (!Number.isFinite(sz) || sz <= 0 || bps <= 0) return null;
    const mult = fileUnit === 'MB' ? 1024 ** 2 : fileUnit === 'GB' ? 1024 ** 3 : 1024 ** 4;
    const bits = sz * mult * 8;
    const ideal = bits / bps;
    const effBps = bps * Math.max(0.1, 1 - overheadPct / 100);
    return { ideal, effective: bits / effBps };
  }, [fileSize, fileUnit, bps, overheadPct]);

  return (
    <div className="stack">
      <PageHeader title="带宽换算与 MTU 对照" subtitle="Mbps / MB/s 实时换算、文件传输耗时估算与常见隧道 MTU/MSS 参考值" back badge={<Pill tone="ok">纯离线</Pill>} />

      <div className="grid-2">
        <div className="card">
          <strong style={{ fontSize: 13.5, display: 'block', marginBottom: 8 }}>带宽单位换算</strong>
          <div className="row">
            <input className="input mono flex-1" value={val} onChange={(e) => setVal(e.target.value)} />
            <select className="select" style={{ width: 140 }} value={unit} onChange={(e) => setUnit(e.target.value)}>
              {UNITS.map((u) => <option key={u.id} value={u.id}>{u.label}</option>)}
            </select>
          </div>
          <table className="np-table" style={{ marginTop: 10 }}>
            <tbody>
              {UNITS.map((u) => (
                <tr key={u.id}>
                  <td style={{ color: 'var(--muted)' }}>{u.label}</td>
                  <td className="num" style={{ fontWeight: u.id === unit ? 700 : 500 }}>
                    {(bps / u.toBps).toLocaleString('en-US', { maximumFractionDigits: 4 })}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>

        <div className="card">
          <strong style={{ fontSize: 13.5, display: 'block', marginBottom: 8 }}>文件传输耗时估算</strong>
          <div className="row">
            <input className="input mono flex-1" value={fileSize} onChange={(e) => setFileSize(e.target.value)} />
            <select className="select" style={{ width: 96 }} value={fileUnit} onChange={(e) => setFileUnit(e.target.value as 'MB' | 'GB' | 'TB')}>
              <option value="MB">MB</option>
              <option value="GB">GB</option>
              <option value="TB">TB</option>
            </select>
          </div>
          <div style={{ marginTop: 10 }}>
            <label className="label">协议开销折损（TCP/IP/TLS 典型 5%–15%）：{overheadPct}%</label>
            <input type="range" min={0} max={30} value={overheadPct} style={{ width: '100%' }} onChange={(e) => setOverheadPct(Number(e.target.value))} />
          </div>
          <div className="stack" style={{ marginTop: 14 }}>
            <div className="stat-box">
              <div className="stat-label">理论满速耗时</div>
              <div className="stat-value" style={{ fontSize: 18 }}>{transfer ? formatDurationSec(transfer.ideal) : '—'}</div>
            </div>
            <div className="stat-box">
              <div className="stat-label">计入 {overheadPct}% 开销后预估</div>
              <div className="stat-value" style={{ fontSize: 18, color: 'var(--accent)' }}>{transfer ? formatDurationSec(transfer.effective) : '—'}</div>
            </div>
          </div>
        </div>
      </div>

      <div className="card card-tight">
        <div style={{ padding: '12px 14px', fontWeight: 700, fontSize: 13.5, borderBottom: '1px solid var(--border)' }}>常见链路与隧道 MTU / MSS 对照表</div>
        <div className="table-wrap">
          <table className="np-table">
            <thead><tr><th>场景 / 协议</th><th>额外开销</th><th className="num">推荐 MTU</th><th className="num">IPv4 MSS</th><th className="num">IPv6 MSS</th></tr></thead>
            <tbody>
              {MTU_TABLE.map((r) => (
                <tr key={r.name}>
                  <td style={{ fontWeight: 600 }}>{r.name}</td>
                  <td className="mono" style={{ color: 'var(--muted)' }}>{r.overhead}</td>
                  <td className="num" style={{ fontWeight: 700 }}>{r.mtu}</td>
                  <td className="num">{r.mss4}</td>
                  <td className="num">{r.mss6}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>
    </div>
  );
};

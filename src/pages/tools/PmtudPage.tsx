import React, { useState } from 'react';
import { CheckCircle2, Play, RefreshCw, XCircle } from 'lucide-react';
import { isTauriNative, nativeBridge, type PmtudResult } from '../../services/nativeBridge';
import { Banner, PageHeader, Pill, StatBox } from '../../components/ui';

export const PmtudPage: React.FC = () => {
  const native = isTauriNative();
  const [host, setHost] = useState('223.5.5.5');
  const [maxMtu, setMaxMtu] = useState<number>(1500);
  const [running, setRunning] = useState(false);
  const [result, setResult] = useState<PmtudResult | null>(null);
  const [error, setError] = useState<string | null>(null);

  const run = async () => {
    if (!native || !host.trim()) return;
    setRunning(true);
    setError(null);
    try {
      const res = await nativeBridge.pmtud(host.trim(), maxMtu, 1500);
      setResult(res);
    } catch (e) {
      setResult(null);
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setRunning(false);
    }
  };

  return (
    <div className="stack">
      <PageHeader
        title="路径 MTU / 巨帧探测 (PMTUD)"
        subtitle="基于系统 ICMP 不分片 (DF) 标志二分探测端到端最大传输单元，快速定位 PPPoE / VPN / GRE / 巨型帧黑洞"
        back
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? 'Rust 原生' : '仅桌面端可用'}</Pill>}
      />

      {!native && <Banner tone="warn">浏览器无法发送携带 IP DF 标志的 ICMP 报文，请在 NetPulse v3.0 桌面端使用。</Banner>}

      <div className="card">
        <div className="row-wrap">
          <input
            className="input mono flex-1"
            value={host}
            onChange={(e) => setHost(e.target.value)}
            onKeyDown={(e) => { if (e.key === 'Enter' && !running) void run(); }}
            placeholder="目标 IP 或域名，如 223.5.5.5 / 192.168.1.1"
          />
          <select className="select" value={maxMtu} onChange={(e) => setMaxMtu(Number(e.target.value))}>
            <option value={1500}>标准以太网 (1500)</option>
            <option value={1492}>PPPoE 上限 (1492)</option>
            <option value={9000}>数据中心巨型帧 (9000)</option>
          </select>
          <button type="button" className="btn btn-cta" disabled={!native || running} onClick={() => void run()}>
            {running ? <RefreshCw size={14} className="spin" /> : <Play size={14} />}
            {running ? '二分探测中...' : '开始探测'}
          </button>
        </div>

        <div className="row-wrap" style={{ marginTop: 10, fontSize: 12 }}>
          <span style={{ color: 'var(--muted)' }}>快捷目标：</span>
          {['223.5.5.5', '119.29.29.29', '1.1.1.1', '192.168.1.1'].map((h) => (
            <button key={h} type="button" className="chip mono" onClick={() => setHost(h)}>{h}</button>
          ))}
        </div>
      </div>

      {error && <Banner tone="err">{error}</Banner>}

      {result && (
        <>
          <div className="grid-4">
            <StatBox label="发现路径 MTU" value={`${result.discoveredMtu} 字节`} tone="ok" />
            <StatBox label="推荐 TCP MSS (IPv4)" value={`${result.recommendedMss} 字节`} tone="accent" />
            <StatBox label="最大 ICMP 净荷" value={`${result.discoveredMtu - 28} 字节`} />
            <StatBox label="二分探测步数 / 耗时" value={`${result.steps.length} 步 · ${(result.elapsedMs / 1000).toFixed(1)}s`} />
          </div>

          <div className="card card-tight">
            <div style={{ padding: '10px 14px', borderBottom: '1px solid var(--border)', fontWeight: 700, fontSize: 13.5 }}>
              二分探测过程明细（IP 头 20B + ICMP 头 8B = 28B）
            </div>
            <div className="table-wrap">
              <table className="np-table">
                <thead>
                  <tr>
                    <th>#</th>
                    <th>ICMP 净荷</th>
                    <th>对应 MTU</th>
                    <th>结果</th>
                    <th className="num">耗时</th>
                    <th>说明</th>
                  </tr>
                </thead>
                <tbody>
                  {result.steps.map((s, idx) => (
                    <tr key={`${s.mtuBytes}-${idx}`}>
                      <td className="mono" style={{ color: 'var(--muted)' }}>{idx + 1}</td>
                      <td className="mono">{s.payloadBytes} B</td>
                      <td className="mono" style={{ fontWeight: 700 }}>{s.mtuBytes} B</td>
                      <td>
                        <Pill tone={s.ok ? 'ok' : 'warn'} sq>
                          {s.ok ? <CheckCircle2 size={11} /> : <XCircle size={11} />}
                          {s.ok ? '通过' : '超限'}
                        </Pill>
                      </td>
                      <td className="num mono">{s.rttMs != null ? `${s.rttMs} ms` : '—'}</td>
                      <td style={{ fontSize: 12, color: 'var(--ink-2)' }}>{s.note}</td>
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

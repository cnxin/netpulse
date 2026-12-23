import React, { useEffect, useMemo, useState } from 'react';
import { RefreshCw, Wifi } from 'lucide-react';
import { isTauriNative, nativeBridge, type WifiAnalysisResult } from '../../services/nativeBridge';
import { Banner, PageHeader, Pill } from '../../components/ui';

export const WifiInfoPage: React.FC = () => {
  const native = isTauriNative();
  const [data, setData] = useState<WifiAnalysisResult | null>(null);
  const [loading, setLoading] = useState(false);
  const [err, setErr] = useState('');
  const [bandFilter, setBandFilter] = useState<'all' | '2.4 GHz' | '5 GHz'>('all');

  const scan = async () => {
    if (!native) {
      setErr('Wi-Fi 扫描与信道分析需要本机系统无线接口权限，请在桌面端或 CLI 中使用。');
      return;
    }
    setLoading(true);
    setErr('');
    try {
      const res = await nativeBridge.wifiScan();
      setData(res);
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    if (native) void scan();
  }, [native]);

  const filteredNetworks = useMemo(() => {
    if (!data) return [];
    if (bandFilter === 'all') return data.networks;
    return data.networks.filter((n) => n.band === bandFilter);
  }, [data, bandFilter]);

  return (
    <div className="stack">
      <PageHeader
        title="Wi-Fi 扫描与信道频谱分析"
        subtitle="实时读取当前无线链路 RSSI / 底噪 / SNR / 频宽 / 协商速率，分析 2.4 GHz 与 5 GHz 重叠信道干扰并推荐干净信道"
        badge={<Pill tone="ok">Rust 原生</Pill>}
        back
        actions={
          <button type="button" className="btn btn-cta btn-sm" onClick={() => void scan()} disabled={loading}>
            <RefreshCw size={14} className={loading ? 'spin' : ''} />
            {loading ? '扫描中...' : '重新扫描'}
          </button>
        }
      />

      {err && <Banner tone="err">{err}</Banner>}
      {data?.note && <Banner tone="warn">{data.note}</Banner>}

      {data && (
        <>
          {/* Current Wi-Fi Link KPIs */}
          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 12 }}>
              <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                <Wifi size={16} style={{ color: data.current.connected ? 'var(--ok)' : 'var(--muted)' }} />
                <strong>{data.current.ssid || '未连接 Wi-Fi'}</strong>
                <Pill tone={data.current.connected ? 'ok' : 'neutral'}>
                  {data.current.connected ? '已连接' : '离线'}
                </Pill>
                {data.current.phyMode && <Pill tone="accent">{data.current.phyMode}</Pill>}
              </div>
              <span className="mono" style={{ fontSize: 12, color: 'var(--muted)' }}>
                {data.current.interface || data.os} · {data.current.macAddress || ''} · {data.elapsedMs} ms
              </span>
            </div>

            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(135px, 1fr))', gap: 10 }}>
              <div style={{ background: 'var(--surface-2)', borderRadius: 10, padding: 10 }}>
                <div className="stat-label">信号强度 (RSSI)</div>
                <div className="mono" style={{ fontSize: 20, fontWeight: 800, color: (data.current.rssiDbm ?? -90) >= -65 ? 'var(--ok)' : 'var(--warn)' }}>
                  {data.current.rssiDbm !== null ? `${data.current.rssiDbm} dBm` : '—'}
                </div>
                <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                  {data.current.signalPct !== null ? `强度 ${data.current.signalPct}%` : ''}
                </div>
              </div>
              <div style={{ background: 'var(--surface-2)', borderRadius: 10, padding: 10 }}>
                <div className="stat-label">底噪 / 信噪比 SNR</div>
                <div className="mono" style={{ fontSize: 18, fontWeight: 700 }}>
                  {data.current.snrDb !== null ? `${data.current.snrDb} dB` : '—'}
                </div>
                <div className="mono" style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                  Noise {data.current.noiseDbm !== null ? `${data.current.noiseDbm} dBm` : '—'}
                </div>
              </div>
              <div style={{ background: 'var(--surface-2)', borderRadius: 10, padding: 10 }}>
                <div className="stat-label">信道与频宽</div>
                <div className="mono" style={{ fontSize: 18, fontWeight: 700 }}>
                  CH {data.current.channel ?? '—'}
                </div>
                <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                  {data.current.band || '—'} {data.current.widthMhz ? `· ${data.current.widthMhz} MHz` : ''}
                </div>
              </div>
              <div style={{ background: 'var(--surface-2)', borderRadius: 10, padding: 10 }}>
                <div className="stat-label">协商速率 / 安全</div>
                <div className="mono" style={{ fontSize: 18, fontWeight: 700 }}>
                  {data.current.txRateMbps !== null ? `${data.current.txRateMbps} Mbps` : '—'}
                </div>
                <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                  {data.current.security || '—'}
                </div>
              </div>
            </div>
          </div>

          {/* 2.4 GHz & 5 GHz Channel Congestion Visualizer */}
          <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(310px, 1fr))', gap: 14 }}>
            <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
              <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
                <strong>2.4 GHz 信道干扰评估 (CH 1–13)</strong>
                <Pill tone="ok">推荐信道：{data.recommended2g.join(' / ')}</Pill>
              </div>
              <div style={{ display: 'flex', alignItems: 'flex-end', gap: 4, height: 110, padding: '8px 6px', background: 'var(--surface-2)', borderRadius: 10, border: '1px solid var(--border)' }}>
                {data.channels2g.map((c) => {
                  const h = Math.max(8, Math.round((c.interferenceScore / 100) * 86));
                  const color = c.interferenceScore <= 25 ? 'var(--ok)' : c.interferenceScore <= 60 ? 'var(--warn)' : 'var(--err)';
                  return (
                    <div
                      key={c.channel}
                      style={{ flex: 1, display: 'flex', flexDirection: 'column', alignItems: 'center', gap: 4 }}
                      title={`CH ${c.channel}: 同频 ${c.apCount} AP, 邻频重叠 ${c.overlapCount}, 干扰分 ${c.interferenceScore}/100`}
                    >
                      <div style={{ width: '100%', height: h, background: color, borderRadius: '4px 4px 0 0', opacity: c.recommended ? 1 : 0.72 }} />
                      <span className="mono" style={{ fontSize: 10.5, fontWeight: c.recommended ? 800 : 500 }}>
                        {c.channel}
                      </span>
                    </div>
                  );
                })}
              </div>
            </div>

            <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
              <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
                <strong>5 GHz 信道干扰评估 (UNII-1/2/3)</strong>
                <Pill tone="ok">推荐信道：{data.recommended5g.join(' / ')}</Pill>
              </div>
              <div style={{ display: 'flex', alignItems: 'flex-end', gap: 4, height: 110, padding: '8px 6px', background: 'var(--surface-2)', borderRadius: 10, border: '1px solid var(--border)' }}>
                {data.channels5g.map((c) => {
                  const h = Math.max(8, Math.round((c.interferenceScore / 100) * 86));
                  const color = c.interferenceScore <= 25 ? 'var(--ok)' : c.interferenceScore <= 60 ? 'var(--warn)' : 'var(--err)';
                  return (
                    <div
                      key={c.channel}
                      style={{ flex: 1, display: 'flex', flexDirection: 'column', alignItems: 'center', gap: 4 }}
                      title={`CH ${c.channel}: 同频 ${c.apCount} AP, 重叠 ${c.overlapCount}, 干扰分 ${c.interferenceScore}/100`}
                    >
                      <div style={{ width: '100%', height: h, background: color, borderRadius: '4px 4px 0 0', opacity: c.recommended ? 1 : 0.72 }} />
                      <span className="mono" style={{ fontSize: 10, fontWeight: c.recommended ? 800 : 500 }}>
                        {c.channel}
                      </span>
                    </div>
                  );
                })}
              </div>
            </div>
          </div>

          {/* Nearby AP List */}
          <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
            <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
              <strong>周边热区 AP 列表（共 {filteredNetworks.length} 个）</strong>
              <div style={{ display: 'flex', gap: 6 }}>
                {(['all', '2.4 GHz', '5 GHz'] as const).map((b) => (
                  <button
                    key={b}
                    type="button"
                    className={`chip${bandFilter === b ? ' active' : ''}`}
                    onClick={() => setBandFilter(b)}
                  >
                    {b === 'all' ? '全部频段' : b}
                  </button>
                ))}
              </div>
            </div>
            <div style={{ overflowX: 'auto' }}>
              <table className="table">
                <thead>
                  <tr>
                    <th>SSID</th>
                    <th>信道 / 频段</th>
                    <th>信号 RSSI</th>
                    <th>制式</th>
                    <th>加密</th>
                    <th>BSSID / 厂商</th>
                  </tr>
                </thead>
                <tbody>
                  {filteredNetworks.map((n, idx) => (
                    <tr key={`${n.ssid}-${n.channel}-${n.bssid ?? idx}`}>
                      <td style={{ fontWeight: n.isCurrent ? 700 : 500 }}>
                        {n.ssid} {n.isCurrent && <Pill tone="ok">当前</Pill>}
                      </td>
                      <td className="mono">
                        CH {n.channel} · {n.band} {n.widthMhz ? `(${n.widthMhz}M)` : ''}
                      </td>
                      <td className="mono" style={{ color: n.rssiDbm >= -65 ? 'var(--ok)' : n.rssiDbm >= -78 ? 'var(--warn)' : 'var(--err)' }}>
                        {n.rssiDbm} dBm ({n.signalPct}%)
                      </td>
                      <td className="mono" style={{ fontSize: 12 }}>{n.phyMode || '—'}</td>
                      <td style={{ fontSize: 12 }}>{n.security || '—'}</td>
                      <td className="mono" style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                        {n.bssid || '—'} {n.vendor ? `· ${n.vendor}` : ''}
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

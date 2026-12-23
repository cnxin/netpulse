import React, { useEffect, useState } from 'react';
import { Copy, Gauge, Play, Server, Square } from 'lucide-react';
import {
  isTauriNative,
  nativeBridge,
  type BenchIntervalSample,
  type BenchServerStatus,
  type BenchSummary,
  type Iperf3CheckResult,
} from '../../services/nativeBridge';
import { Banner, PageHeader, Pill } from '../../components/ui';
import { copyText } from '../../utils/format';
import { useApp } from '../../context/AppContext';

function fmtBytes(b: number): string {
  if (b >= 1e9) return `${(b / 1e9).toFixed(2)} GB`;
  if (b >= 1e6) return `${(b / 1e6).toFixed(1)} MB`;
  if (b >= 1e3) return `${(b / 1e3).toFixed(1)} KB`;
  return `${b} B`;
}

export const BenchPage: React.FC = () => {
  const { toast, overview } = useApp();
  const native = isTauriNative();

  const [role, setRole] = useState<'client' | 'server'>('client');
  const [engine, setEngine] = useState<'native' | 'iperf3'>('native');
  const [iperfCheck, setIperfCheck] = useState<Iperf3CheckResult | null>(null);

  // Client params
  const [host, setHost] = useState('127.0.0.1');
  const [port, setPort] = useState('5209');
  const [protocol, setProtocol] = useState<'tcp' | 'udp'>('tcp');
  const [direction, setDirection] = useState<'upload' | 'download' | 'bidir'>('upload');
  const [streams, setStreams] = useState('4');
  const [durationSec, setDurationSec] = useState('10');
  const [udpBitrate, setUdpBitrate] = useState('100');
  const [token, setToken] = useState('');

  const [running, setRunning] = useState(false);
  const [intervals, setIntervals] = useState<BenchIntervalSample[]>([]);
  const [summary, setSummary] = useState<BenchSummary | null>(null);
  const [err, setErr] = useState('');

  // Server state
  const [srvPort, setSrvPort] = useState('5209');
  const [srvToken, setSrvToken] = useState('');
  const [srvStatus, setSrvStatus] = useState<BenchServerStatus | null>(null);

  useEffect(() => {
    if (!native) return;
    void nativeBridge.benchIperf3Check().then(setIperfCheck).catch(() => {});
    void nativeBridge.benchServerStatus().then(setSrvStatus).catch(() => {});
  }, [native]);

  useEffect(() => {
    if (!native || !srvStatus?.running) return;
    const id = window.setInterval(() => {
      void nativeBridge.benchServerStatus().then(setSrvStatus).catch(() => {});
    }, 1500);
    return () => window.clearInterval(id);
  }, [native, srvStatus?.running]);

  const startClient = async () => {
    if (!native) {
      setErr('双端压测需要原生多流 TCP/UDP 套接字，请在客户端中使用。');
      return;
    }
    setRunning(true);
    setErr('');
    setIntervals([]);
    setSummary(null);
    const req = {
      host: host.trim(),
      port: Number(port) || (engine === 'iperf3' ? 5201 : 5209),
      protocol,
      direction,
      streams: Number(streams) || 4,
      durationSec: Number(durationSec) || 10,
      udpBitrateMbps: Number(udpBitrate) || 100,
      token: token.trim() || undefined,
    };
    try {
      if (engine === 'iperf3') {
        const res = await nativeBridge.benchIperf3Run(req);
        setIntervals(res.intervals);
        setSummary(res);
      } else {
        const res = await nativeBridge.benchRunStream(req, (ev) => {
          if (ev.event === 'interval') {
            setIntervals((prev) => [...prev, ev.data]);
          }
        });
        setSummary(res);
      }
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setRunning(false);
    }
  };

  const stopClient = async () => {
    await nativeBridge.benchCancel();
  };

  const toggleServer = async () => {
    if (!native) return;
    setErr('');
    try {
      if (srvStatus?.running) {
        const st = await nativeBridge.benchServerStop();
        setSrvStatus(st);
        toast('打流服务端已停止');
      } else {
        const st = await nativeBridge.benchServerStart(Number(srvPort) || 5209, srvToken.trim() || undefined);
        setSrvStatus(st);
        toast(`打流服务端已监听 TCP/UDP ${st.port}`);
      }
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    }
  };

  const maxMbps = Math.max(10, ...intervals.map((i) => i.totalMbps));
  const localIp = overview.sysInfo?.primaryIpv4 || '127.0.0.1';

  return (
    <div className="stack">
      <PageHeader
        title="专业双端打流与 iperf3 压测"
        subtitle="纯 Rust 多流 TCP (1–16 并发) / UDP 限速与抖动丢包压测，兼容命令行 `netpulse bench server` 及本机 iperf3"
        badge={<Pill tone="ok">Rust 原生 + iperf3</Pill>}
        back
      />

      <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
        <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
          <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            <button type="button" className={`btn btn-sm${role === 'client' ? ' btn-primary' : ' btn-ghost'}`} onClick={() => setRole('client')}>
              <Gauge size={14} /> 客户端发流压测
            </button>
            <button type="button" className={`btn btn-sm${role === 'server' ? ' btn-primary' : ' btn-ghost'}`} onClick={() => setRole('server')}>
              <Server size={14} /> 本机打流服务端 {srvStatus?.running ? '(运行中)' : ''}
            </button>
          </div>
          {role === 'client' && (
            <div style={{ display: 'flex', gap: 6 }}>
              <button
                type="button"
                className={`btn btn-sm${engine === 'native' ? ' btn-primary' : ' btn-ghost'}`}
                onClick={() => {
                  setEngine('native');
                  setPort('5209');
                }}
              >
                NetPulse 原生协议
              </button>
              <button
                type="button"
                className={`btn btn-sm${engine === 'iperf3' ? ' btn-primary' : ' btn-ghost'}`}
                disabled={!iperfCheck?.available}
                title={iperfCheck?.available ? iperfCheck.versionLine ?? '本机已检测到 iperf3' : '未检测到系统 iperf3'}
                onClick={() => {
                  setEngine('iperf3');
                  setPort('5201');
                }}
              >
                iperf3 {iperfCheck?.available ? '✓' : '(未安装)'}
              </button>
            </div>
          )}
        </div>

        {role === 'client' ? (
          <>
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(145px, 1fr))', gap: 10 }}>
              <div>
                <label className="label">服务端 IP / 主机</label>
                <input className="input input-sm mono" value={host} onChange={(e) => setHost(e.target.value)} />
              </div>
              <div>
                <label className="label">端口</label>
                <input className="input input-sm mono" value={port} onChange={(e) => setPort(e.target.value)} />
              </div>
              <div>
                <label className="label">协议</label>
                <select className="input input-sm" value={protocol} onChange={(e) => setProtocol(e.target.value as 'tcp' | 'udp')}>
                  <option value="tcp">TCP 多流吞吐</option>
                  <option value="udp">UDP 限速/丢包/抖动</option>
                </select>
              </div>
              {protocol === 'tcp' ? (
                <>
                  <div>
                    <label className="label">方向</label>
                    <select className="input input-sm" value={direction} onChange={(e) => setDirection(e.target.value as 'upload' | 'download' | 'bidir')}>
                      <option value="upload">上行 (Client → Server)</option>
                      <option value="download">下行 (Server → Client)</option>
                      <option value="bidir">双向并发 (Bidir)</option>
                    </select>
                  </div>
                  <div>
                    <label className="label">并发流数 (1–16)</label>
                    <input className="input input-sm mono" type="number" min={1} max={16} value={streams} onChange={(e) => setStreams(e.target.value)} />
                  </div>
                </>
              ) : (
                <div>
                  <label className="label">UDP 目标带宽 (Mbps)</label>
                  <input className="input input-sm mono" type="number" min={1} max={1000} value={udpBitrate} onChange={(e) => setUdpBitrate(e.target.value)} />
                </div>
              )}
              <div>
                <label className="label">时长 (秒)</label>
                <input className="input input-sm mono" type="number" min={1} max={60} value={durationSec} onChange={(e) => setDurationSec(e.target.value)} />
              </div>
              {engine === 'native' && (
                <div>
                  <label className="label">鉴权 Token (可选)</label>
                  <input className="input input-sm mono" type="password" value={token} onChange={(e) => setToken(e.target.value)} placeholder="留空免鉴权" />
                </div>
              )}
            </div>

            <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
              <span style={{ fontSize: 12, color: 'var(--muted)' }}>
                远端 Linux 服务端只需运行：<code className="mono">netpulse bench server -p {port}</code>
              </span>
              <div style={{ display: 'flex', gap: 8 }}>
                {running ? (
                  <button type="button" className="btn btn-sm" style={{ background: 'var(--err)', color: '#fff' }} onClick={() => void stopClient()}>
                    <Square size={13} /> 立即中止
                  </button>
                ) : (
                  <button type="button" className="btn btn-cta btn-sm" onClick={() => void startClient()}>
                    <Play size={13} /> 开始打流测试
                  </button>
                )}
              </div>
            </div>
          </>
        ) : (
          <div style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(180px, 1fr))', gap: 10 }}>
              <div>
                <label className="label">监听端口 (TCP + UDP)</label>
                <input className="input input-sm mono" value={srvPort} onChange={(e) => setSrvPort(e.target.value)} disabled={srvStatus?.running} />
              </div>
              <div>
                <label className="label">可选鉴权 Token（仅内存）</label>
                <input className="input input-sm mono" type="password" value={srvToken} onChange={(e) => setSrvToken(e.target.value)} disabled={srvStatus?.running} placeholder="留空不鉴权" />
              </div>
              <div style={{ display: 'flex', alignItems: 'flex-end' }}>
                <button type="button" className={`btn btn-sm${srvStatus?.running ? ' btn-ghost' : ' btn-cta'}`} onClick={() => void toggleServer()}>
                  {srvStatus?.running ? <Square size={13} /> : <Play size={13} />}
                  {srvStatus?.running ? '停止服务端' : '启动打流服务端'}
                </button>
              </div>
            </div>

            {srvStatus && (
              <div style={{ background: 'var(--surface-2)', border: '1px solid var(--border)', borderRadius: 12, padding: 12, display: 'flex', flexDirection: 'column', gap: 8 }}>
                <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
                  <Pill tone={srvStatus.running ? 'ok' : 'neutral'}>{srvStatus.running ? `监听中 0.0.0.0:${srvStatus.port}` : '已停止'}</Pill>
                  <span className="mono" style={{ fontSize: 12 }}>
                    会话 {srvStatus.totalSessions} · 接收 {fmtBytes(srvStatus.totalBytesRx)} · 发送 {fmtBytes(srvStatus.totalBytesTx)}
                  </span>
                </div>
                <div className="row-wrap" style={{ justifyContent: 'space-between', fontSize: 12 }}>
                  <code className="mono">netpulse bench client {localIp} -p {srvStatus.port} -P 4 -t 10</code>
                  <button
                    type="button"
                    className="btn btn-sm btn-ghost"
                    onClick={async () => {
                      const cmd = `netpulse bench client ${localIp} -p ${srvStatus.port} -P 4 -t 10`;
                      toast((await copyText(cmd)) ? '已复制客户端打流命令' : '复制失败');
                    }}
                  >
                    <Copy size={12} /> 复制命令
                  </button>
                </div>
              </div>
            )}
          </div>
        )}
      </div>

      {err && <Banner tone="err">{err}</Banner>}

      {(intervals.length > 0 || summary) && (
        <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
          {summary && (
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(140px, 1fr))', gap: 10 }}>
              <div style={{ background: 'var(--surface-2)', borderRadius: 10, padding: 10 }}>
                <div className="stat-label">平均吞吐</div>
                <div className="mono" style={{ fontSize: 22, fontWeight: 800, color: 'var(--ok)' }}>
                  {summary.avgMbps.toFixed(2)} <span style={{ fontSize: 12 }}>Mbps</span>
                </div>
              </div>
              <div style={{ background: 'var(--surface-2)', borderRadius: 10, padding: 10 }}>
                <div className="stat-label">峰值吞吐</div>
                <div className="mono" style={{ fontSize: 22, fontWeight: 800 }}>
                  {summary.peakMbps.toFixed(2)} <span style={{ fontSize: 12 }}>Mbps</span>
                </div>
              </div>
              <div style={{ background: 'var(--surface-2)', borderRadius: 10, padding: 10 }}>
                <div className="stat-label">总传输量</div>
                <div className="mono" style={{ fontSize: 18, fontWeight: 700 }}>{fmtBytes(summary.totalBytes)}</div>
              </div>
              {summary.udpLossPct !== null && (
                <div style={{ background: 'var(--surface-2)', borderRadius: 10, padding: 10 }}>
                  <div className="stat-label">UDP 丢包 / 抖动</div>
                  <div className="mono" style={{ fontSize: 16, fontWeight: 700, color: summary.udpLossPct > 1 ? 'var(--err)' : 'var(--ok)' }}>
                    {summary.udpLossPct.toFixed(1)}% / {summary.udpJitterMs?.toFixed(2) ?? '-'}ms
                  </div>
                </div>
              )}
            </div>
          )}

          {/* Live Interval Throughput Bar Chart */}
          <div>
            <div className="stat-label" style={{ marginBottom: 6 }}>逐秒实时吞吐波形 (Mbps)</div>
            <div style={{ display: 'flex', alignItems: 'flex-end', gap: 4, height: 110, padding: '8px 6px', background: 'var(--surface-2)', borderRadius: 10, border: '1px solid var(--border)' }}>
              {intervals.map((iv) => {
                const h = Math.max(6, Math.round((iv.totalMbps / maxMbps) * 90));
                return (
                  <div
                    key={iv.second}
                    title={`第 ${iv.second}s: ${iv.totalMbps.toFixed(2)} Mbps (↑${iv.uploadMbps} ↓${iv.downloadMbps})`}
                    style={{
                      flex: 1,
                      height: h,
                      background: 'var(--accent)',
                      borderRadius: '4px 4px 0 0',
                      minWidth: 6,
                    }}
                  />
                );
              })}
            </div>
          </div>

          <div style={{ overflowX: 'auto' }}>
            <table className="table">
              <thead>
                <tr>
                  <th>秒</th>
                  <th>上行 Mbps</th>
                  <th>下行 Mbps</th>
                  <th>总吞吐 Mbps</th>
                  <th>本秒流量</th>
                </tr>
              </thead>
              <tbody>
                {intervals.map((iv) => (
                  <tr key={iv.second}>
                    <td className="mono">#{iv.second}</td>
                    <td className="mono">{iv.uploadMbps.toFixed(2)}</td>
                    <td className="mono">{iv.downloadMbps.toFixed(2)}</td>
                    <td className="mono" style={{ fontWeight: 700 }}>{iv.totalMbps.toFixed(2)}</td>
                    <td className="mono">{fmtBytes(iv.bytesInterval)}</td>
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

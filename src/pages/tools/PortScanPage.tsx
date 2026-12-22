import React, { useState } from 'react';
import { Play, RefreshCw, Shield } from 'lucide-react';
import { isTauriNative, nativeBridge, type NativePortScanResult } from '../../services/nativeBridge';
import { Banner, Copyable, PageHeader, Pill, StatBox } from '../../components/ui';

const PRESETS: Array<{ label: string; spec: string }> = [
  { label: '运维常用', spec: '21,22,23,25,53,80,110,135,139,143,161,389,443,445,514,853,1433,1521,3306,3389,5432,5900,6379,6443,7890,8000,8080,8443,9000,9090,9200,27017' },
  { label: 'Web / 代理', spec: '80,443,3000,4173,5000,5173,7890,7897,8000,8080,8443,8888,9000' },
  { label: '1–1024 知名端口', spec: '1-1024' },
];

function parsePortSpec(spec: string): number[] {
  const out = new Set<number>();
  for (const tok of spec.split(/[,，\s]+/)) {
    const t = tok.trim();
    if (!t) continue;
    if (t.includes('-')) {
      const [aStr, bStr] = t.split('-');
      const a = Number(aStr);
      const b = Number(bStr);
      if (Number.isInteger(a) && Number.isInteger(b)) {
        const start = Math.max(1, Math.min(a, b));
        const end = Math.min(65535, Math.max(a, b));
        for (let p = start; p <= end && out.size < 2048; p++) out.add(p);
      }
    } else {
      const p = Number(t);
      if (Number.isInteger(p) && p >= 1 && p <= 65535 && out.size < 2048) out.add(p);
    }
  }
  return Array.from(out).sort((x, y) => x - y);
}

export const PortScanPage: React.FC = () => {
  const native = isTauriNative();
  const [host, setHost] = useState('127.0.0.1');
  const [portSpec, setPortSpec] = useState(PRESETS[0].spec);
  const [timeoutMs, setTimeoutMs] = useState(600);
  const [scanning, setScanning] = useState(false);
  const [result, setResult] = useState<NativePortScanResult | null>(null);
  const [error, setError] = useState<string | null>(null);

  const runScan = async () => {
    const ports = parsePortSpec(portSpec);
    if (ports.length === 0) {
      setError('请输入有效端口列表或区间（例如 22,80,443,8000-8010）');
      return;
    }
    setScanning(true);
    setError(null);
    try {
      const res = await nativeBridge.portScan(host.trim(), ports, timeoutMs, 96);
      setResult(res);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setScanning(false);
    }
  };

  return (
    <div className="stack">
      <PageHeader
        title="TCP 端口扫描与 Banner 探测"
        subtitle="Rust Tokio 异步并发 TCP Connect 扫描，自动识别常见服务与被动 Banner"
        back
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? 'Rust 原生' : '仅桌面端可用'}</Pill>}
      />

      {!native && (
        <Banner tone="warn">
          浏览器禁止裸 TCP 端口扫描，请在 NetPulse v3.0 桌面客户端中使用本工具。
        </Banner>
      )}

      <div className="card">
        <div className="row-wrap" style={{ gap: 10, alignItems: 'flex-end' }}>
          <div style={{ flex: 1.4, minWidth: 200 }}>
            <label className="label">目标主机 / IP</label>
            <input
              className="input mono"
              value={host}
              onChange={(e) => setHost(e.target.value)}
              placeholder="127.0.0.1 或 example.com"
              disabled={!native || scanning}
            />
          </div>
          <div style={{ width: 120 }}>
            <label className="label">超时 (ms)</label>
            <input
              className="input mono"
              type="number"
              value={timeoutMs}
              onChange={(e) => setTimeoutMs(Number(e.target.value) || 600)}
              disabled={!native || scanning}
            />
          </div>
          <button
            type="button"
            className="btn btn-cta"
            disabled={!native || scanning}
            onClick={() => void runScan()}
          >
            {scanning ? <RefreshCw size={14} className="spin" /> : <Play size={14} />}
            {scanning ? '扫描中…' : '开始扫描'}
          </button>
        </div>

        <div style={{ marginTop: 10 }}>
          <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 6 }}>
            <label className="label" style={{ margin: 0 }}>端口列表 / 区间（最多 2048 端口）</label>
            <div className="row-wrap" style={{ gap: 6 }}>
              {PRESETS.map((p) => (
                <button
                  key={p.label}
                  type="button"
                  className="btn btn-sm"
                  onClick={() => setPortSpec(p.spec)}
                  disabled={scanning}
                >
                  {p.label}
                </button>
              ))}
            </div>
          </div>
          <input
            className="input mono"
            value={portSpec}
            onChange={(e) => setPortSpec(e.target.value)}
            disabled={!native || scanning}
          />
        </div>

        {error && (
          <div style={{ marginTop: 12 }}>
            <Banner tone="err">{error}</Banner>
          </div>
        )}
      </div>

      {result && (
        <>
          <div className="grid-4">
            <StatBox label="解析 IP" value={<Copyable value={result.resolvedIp} />} />
            <StatBox label="扫描端口数" value={result.scannedCount} />
            <StatBox label="开放端口" value={result.openPorts.length} tone="ok" />
            <StatBox label="总耗时" value={`${result.elapsedMs} ms`} tone="accent" />
          </div>

          <div className="card">
            <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 14, marginBottom: 10 }}>
              <Shield size={16} />
              开放端口明细（{result.openPorts.length}）
            </div>
            {result.openPorts.length === 0 ? (
              <div className="empty-state">目标范围未发现开放 TCP 端口。</div>
            ) : (
              <table className="np-table">
                <thead>
                  <tr>
                    <th style={{ width: 90 }}>端口</th>
                    <th style={{ width: 140 }}>常见服务</th>
                    <th style={{ width: 110 }}>握手延迟</th>
                    <th>服务 Banner</th>
                  </tr>
                </thead>
                <tbody>
                  {result.openPorts.map((p) => (
                    <tr key={p.port}>
                      <td className="mono"><strong>{p.port}</strong></td>
                      <td><Pill tone="ok" sq>{p.service}</Pill></td>
                      <td className="mono">{p.rttMs} ms</td>
                      <td className="mono" style={{ wordBreak: 'break-all' }}>
                        {p.banner ? p.banner : <span style={{ color: 'var(--muted)' }}>—</span>}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>
        </>
      )}
    </div>
  );
};

import React, { useState } from 'react';
import { ChevronDown, ChevronUp, Play, RefreshCw, Shield, SlidersHorizontal } from 'lucide-react';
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
  const [concurrency, setConcurrency] = useState(96);
  const [showParams, setShowParams] = useState(false);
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
      const res = await nativeBridge.portScan(host.trim(), ports, timeoutMs, concurrency);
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
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? 'Rust 原生' : '仅客户端可用'}</Pill>}
      />

      {!native && (
        <Banner tone="warn">
          浏览器禁止裸 TCP 端口扫描，请在 NetPulse v3.0 客户端中使用本工具。
        </Banner>
      )}

      <div className="card">
        <div className="cmd-bar">
          <div className="cmd-input-wrap">
            <input
              className="cmd-input mono"
              value={host}
              onChange={(e) => setHost(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter' && native && !scanning) void runScan();
              }}
              placeholder="目标主机或 IP（如 127.0.0.1 / example.com）"
              disabled={!native || scanning}
              aria-label="目标主机"
            />
          </div>

          <button
            type="button"
            className={`cmd-gear${showParams ? ' open' : ''}`}
            onClick={() => setShowParams((v) => !v)}
            title="扫描超时与并发参数"
          >
            <SlidersHorizontal size={14} />
            <span className="cmd-gear-text mono">
              {timeoutMs}ms · {concurrency} 并发
            </span>
            {showParams ? <ChevronUp size={13} /> : <ChevronDown size={13} />}
          </button>

          <button
            type="button"
            className="btn btn-cta cmd-cta"
            disabled={!native || scanning}
            onClick={() => void runScan()}
          >
            {scanning ? <RefreshCw size={14} className="spin" /> : <Play size={14} />}
            {scanning ? '扫描中…' : '开始扫描'}
          </button>
        </div>

        <div className="chip-strip">
          <span className="chip-strip-label">端口预设：</span>
          {PRESETS.map((p) => (
            <button
              key={p.label}
              type="button"
              className={`chip${portSpec === p.spec ? ' active' : ''}`}
              onClick={() => setPortSpec(p.spec)}
              disabled={scanning}
            >
              {p.label}
            </button>
          ))}
        </div>

        <div style={{ marginTop: 10 }}>
          <label className="label">端口列表 / 区间（最多 2048 端口）</label>
          <input
            className="input mono"
            value={portSpec}
            onChange={(e) => setPortSpec(e.target.value)}
            disabled={!native || scanning}
          />
        </div>

        {showParams && (
          <div className="cmd-drawer">
            <div>
              <label className="label">单端口超时 (ms)</label>
              <input
                className="input mono"
                type="number"
                min={150}
                max={5000}
                value={timeoutMs}
                onChange={(e) => setTimeoutMs(Number(e.target.value) || 600)}
                disabled={!native || scanning}
              />
            </div>
            <div>
              <label className="label">并发协程上限</label>
              <input
                className="input mono"
                type="number"
                min={8}
                max={256}
                value={concurrency}
                onChange={(e) => setConcurrency(Number(e.target.value) || 96)}
                disabled={!native || scanning}
              />
            </div>
          </div>
        )}

        {error && (
          <div style={{ marginTop: 12 }}>
            <Banner tone="err">{error}</Banner>
          </div>
        )}
      </div>

      {result && (
        <>
          <div className="kpi-4">
            <StatBox label="解析 IP" value={<Copyable value={result.resolvedIp} />} />
            <StatBox label="扫描端口数" value={result.scannedCount} />
            <StatBox label="开放端口" value={result.openPorts.length} tone="ok" />
            <StatBox label="总耗时" value={`${result.elapsedMs} ms`} tone="accent" />
          </div>

          <div className="card card-tight">
            <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 13.5, padding: '12px 16px', borderBottom: '1px solid var(--border)' }}>
              <Shield size={15} />
              开放端口明细（{result.openPorts.length}）
            </div>
            {result.openPorts.length === 0 ? (
              <div className="empty-state">目标范围未发现开放 TCP 端口。</div>
            ) : (
              <>
                <div className="table-wrap desktop-only-table">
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
                </div>

                <div className="mobile-log-list">
                  {result.openPorts.map((p) => (
                    <div key={p.port} className="mobile-log-row">
                      <div className="mobile-log-top">
                        <div className="mobile-log-meta">
                          <span className="mono" style={{ fontWeight: 700, fontSize: 14 }}>:{p.port}</span>
                          <Pill tone="ok" sq>{p.service}</Pill>
                        </div>
                        <span className="mono mobile-log-rtt" style={{ color: 'var(--ok)' }}>{p.rttMs} ms</span>
                      </div>
                      {p.banner && <div className="mobile-log-sub mono">{p.banner}</div>}
                    </div>
                  ))}
                </div>
              </>
            )}
          </div>
        </>
      )}
    </div>
  );
};

import React, { useState } from 'react';
import { Play, RefreshCw, Timer } from 'lucide-react';
import { isTauriNative, nativeBridge, type HttpTimingHop, type HttpTimingResult } from '../../services/nativeBridge';
import { formatBytes } from '../../utils/format';
import { Banner, CopyButton, PageHeader, Pill, StatBox } from '../../components/ui';

const PHASES: Array<{ key: keyof Pick<HttpTimingHop, 'dnsMs' | 'tcpMs' | 'tlsMs' | 'ttfbMs' | 'downloadMs'>; label: string; color: string }> = [
  { key: 'dnsMs', label: 'DNS 解析', color: '#3b82f6' },
  { key: 'tcpMs', label: 'TCP 握手', color: '#f59e0b' },
  { key: 'tlsMs', label: 'TLS 握手', color: '#8b5cf6' },
  { key: 'ttfbMs', label: '首包 TTFB', color: '#10b981' },
  { key: 'downloadMs', label: '内容下载', color: '#06b6d4' },
];

export const HttpTimingPage: React.FC = () => {
  const native = isTauriNative();
  const [url, setUrl] = useState('https://www.baidu.com/');
  const [method, setMethod] = useState<'GET' | 'HEAD'>('GET');
  const [followRedirects, setFollowRedirects] = useState(true);
  const [resolveIp, setResolveIp] = useState('');
  const [running, setRunning] = useState(false);
  const [result, setResult] = useState<HttpTimingResult | null>(null);
  const [error, setError] = useState<string | null>(null);

  const run = async () => {
    if (!native || !url.trim()) return;
    setRunning(true);
    setError(null);
    try {
      const res = await nativeBridge.httpTiming(
        url.trim(),
        method,
        followRedirects,
        resolveIp.trim() || undefined,
      );
      setResult(res);
    } catch (e) {
      setResult(null);
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setRunning(false);
    }
  };

  const finalHop = result?.hops[result.hops.length - 1];
  const curlCmd = `curl -o /dev/null -s ${followRedirects ? '-L ' : ''}-w "DNS:%{time_namelookup}s TCP:%{time_connect}s TLS:%{time_appconnect}s TTFB:%{time_starttransfer}s Total:%{time_total}s\\n" '${url.trim()}'`;

  return (
    <div className="stack">
      <PageHeader
        title="HTTP 细分耗时诊断"
        subtitle="Rust 原生手动拆解 DNS / TCP / TLS / TTFB / 下载全阶段瀑布条与完整重定向链，支持指定解析 IP"
        back
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? 'Rust 原生' : '仅桌面端可用'}</Pill>}
        actions={<CopyButton text={curlCmd} label="复制 cURL 对比" />}
      />

      {!native && <Banner tone="warn">浏览器受 CORS 与 Timing-Allow-Origin 限制无法读取全阶段耗时，请在 NetPulse v3.0 桌面端使用。</Banner>}

      <div className="card">
        <div className="row-wrap">
          <select className="select mono" style={{ width: 92, fontWeight: 700 }} value={method} onChange={(e) => setMethod(e.target.value as 'GET' | 'HEAD')}>
            <option value="GET">GET</option>
            <option value="HEAD">HEAD</option>
          </select>
          <input
            className="input mono flex-1"
            value={url}
            onChange={(e) => setUrl(e.target.value)}
            onKeyDown={(e) => { if (e.key === 'Enter' && !running) void run(); }}
            placeholder="https://example.com/"
          />
          <button type="button" className="btn btn-cta" disabled={!native || running} onClick={() => void run()}>
            {running ? <RefreshCw size={14} className="spin" /> : <Play size={14} />}
            {running ? '诊断中...' : '开始诊断'}
          </button>
        </div>

        <div className="row-wrap" style={{ marginTop: 10, justifyContent: 'space-between' }}>
          <div className="row-wrap">
            <input
              className="input input-sm mono"
              style={{ width: 230 }}
              value={resolveIp}
              onChange={(e) => setResolveIp(e.target.value)}
              placeholder="强制解析 IP（可选，如 curl --resolve）"
            />
            <label className="row" style={{ fontSize: 12, cursor: 'pointer' }}>
              <input type="checkbox" checked={followRedirects} onChange={(e) => setFollowRedirects(e.target.checked)} />
              追踪 3xx 重定向链（最多 5 跳）
            </label>
          </div>
          <div className="row-wrap" style={{ fontSize: 12 }}>
            {['https://www.baidu.com/', 'https://github.com/', 'https://cloudflare.com/'].map((p) => (
              <button key={p} type="button" className="chip mono" onClick={() => setUrl(p)}>
                {p.replace(/^https:\/\//, '').replace(/\/$/, '')}
              </button>
            ))}
          </div>
        </div>
      </div>

      {error && <Banner tone="err">{error}</Banner>}

      {result && finalHop && (
        <>
          <div className="grid-4">
            <StatBox
              label="最终状态码"
              value={`${finalHop.status} ${finalHop.statusText}`}
              tone={finalHop.status < 300 ? 'ok' : finalHop.status < 400 ? 'accent' : 'err'}
            />
            <StatBox label="总耗时（含重定向）" value={`${result.totalMs} ms`} tone="accent" />
            <StatBox label="重定向跳数" value={`${result.hops.length} 跳`} />
            <StatBox label="最终响应体积" value={formatBytes(finalHop.bodyBytes)} />
          </div>

          {result.hops.map((hop) => {
            const sum = Math.max(hop.dnsMs + hop.tcpMs + hop.tlsMs + hop.ttfbMs + hop.downloadMs, 1);
            return (
              <div key={hop.hopIndex} className="card">
                <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 10 }}>
                  <div className="row-wrap" style={{ gap: 6 }}>
                    <Pill tone="accent" sq mono>#{hop.hopIndex}</Pill>
                    <Pill tone={hop.status < 300 ? 'ok' : hop.status < 400 ? 'warn' : 'err'} sq mono>
                      {hop.status} {hop.statusText}
                    </Pill>
                    <span className="mono" style={{ fontSize: 12.5, fontWeight: 600, wordBreak: 'break-all' }}>{hop.url}</span>
                  </div>
                  <div className="row" style={{ gap: 6 }}>
                    <Pill sq mono>{hop.resolvedIp}</Pill>
                    {hop.tlsVersion && <Pill tone="violet" sq mono>{hop.tlsVersion}</Pill>}
                    <Pill sq mono><Timer size={11} /> {hop.totalMs} ms</Pill>
                  </div>
                </div>

                {/* Stacked multi-phase waterfall bar */}
                <div
                  style={{
                    display: 'flex',
                    height: 16,
                    borderRadius: 8,
                    overflow: 'hidden',
                    background: 'var(--bg-subtle, rgba(128,128,128,0.12))',
                    marginBottom: 12,
                  }}
                >
                  {PHASES.map((p) => {
                    const val = hop[p.key];
                    if (val <= 0) return null;
                    const pct = Math.max(2, (val / sum) * 100);
                    return (
                      <div
                        key={p.key}
                        title={`${p.label}: ${val} ms`}
                        style={{ width: `${pct}%`, background: p.color, transition: 'width .25s ease' }}
                      />
                    );
                  })}
                </div>

                <div className="row-wrap" style={{ gap: 16, fontSize: 12.5 }}>
                  {PHASES.map((p) => (
                    <div key={p.key} className="row" style={{ gap: 6 }}>
                      <span style={{ width: 9, height: 9, borderRadius: 3, background: p.color, display: 'inline-block' }} />
                      <span style={{ color: 'var(--muted)' }}>{p.label}</span>
                      <strong className="mono">{hop[p.key]} ms</strong>
                    </div>
                  ))}
                  <div className="row" style={{ gap: 6 }}>
                    <span style={{ color: 'var(--muted)' }}>响应体</span>
                    <strong className="mono">{formatBytes(hop.bodyBytes)}</strong>
                  </div>
                </div>

                {hop.redirectLocation && (
                  <div style={{ marginTop: 8, fontSize: 12, color: 'var(--muted)' }}>
                    重定向至：<span className="mono" style={{ color: 'var(--ink)' }}>{hop.redirectLocation}</span>
                  </div>
                )}
              </div>
            );
          })}
        </>
      )}
    </div>
  );
};

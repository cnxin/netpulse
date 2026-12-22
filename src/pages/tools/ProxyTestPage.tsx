import React, { useState } from 'react';
import { CheckCircle2, Play, RefreshCw, Waypoints, XCircle } from 'lucide-react';
import { isTauriNative, nativeBridge, type ProxyTestResult } from '../../services/nativeBridge';
import { Banner, Copyable, PageHeader, Pill, StatBox } from '../../components/ui';

const PRESET_TARGETS = [
  { label: 'Google 204', url: 'https://www.google.com/generate_204' },
  { label: 'GitHub API', url: 'https://api.github.com' },
  { label: 'Cloudflare', url: 'https://www.cloudflare.com/' },
  { label: '百度', url: 'https://www.baidu.com/' },
];

export const ProxyTestPage: React.FC = () => {
  const native = isTauriNative();
  const [scheme, setScheme] = useState<'system' | 'http' | 'https' | 'socks5' | 'socks5h'>('socks5');
  const [host, setHost] = useState('127.0.0.1');
  const [port, setPort] = useState('7890');
  const [username, setUsername] = useState('');
  const [password, setPassword] = useState('');
  const [targetUrl, setTargetUrl] = useState('https://www.google.com/generate_204');
  const [fetchExitIp, setFetchExitIp] = useState(true);
  const [running, setRunning] = useState(false);
  const [results, setResults] = useState<ProxyTestResult[]>([]);
  const [error, setError] = useState<string | null>(null);

  const runSingle = async (customUrl?: string) => {
    if (!native) return;
    setRunning(true);
    setError(null);
    try {
      const res = await nativeBridge.proxyTest({
        scheme,
        host: scheme === 'system' ? undefined : host.trim(),
        port: scheme === 'system' ? undefined : Number(port) || 7890,
        username: username.trim() || undefined,
        password: password || undefined,
        targetUrl: customUrl ?? targetUrl.trim(),
        fetchExitIp,
      });
      setResults([res]);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setRunning(false);
    }
  };

  const runBatch = async () => {
    if (!native) return;
    setRunning(true);
    setError(null);
    try {
      const out = await Promise.all(
        PRESET_TARGETS.map((t, idx) =>
          nativeBridge.proxyTest({
            scheme,
            host: scheme === 'system' ? undefined : host.trim(),
            port: scheme === 'system' ? undefined : Number(port) || 7890,
            username: username.trim() || undefined,
            password: password || undefined,
            targetUrl: t.url,
            fetchExitIp: fetchExitIp && idx === 0,
          }),
        ),
      );
      setResults(out);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setRunning(false);
    }
  };

  const first = results[0];

  return (
    <div className="stack">
      <PageHeader
        title="代理连通测试 (HTTP / SOCKS5)"
        subtitle="Rust 原生验证 HTTP / HTTPS / SOCKS5 代理端口握手、端到端可达性与出口 IP，认证口令仅存内存"
        back
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? 'Rust 原生' : '仅桌面端可用'}</Pill>}
      />

      {!native && <Banner tone="warn">浏览器无法指定独立 SOCKS5 / HTTP 代理进行测试，请在 NetPulse v3.0 桌面端使用。</Banner>}

      <div className="card">
        <div className="row-wrap" style={{ marginBottom: 10 }}>
          <div className="seg">
            {([
              ['socks5', 'SOCKS5'],
              ['socks5h', 'SOCKS5h (远程DNS)'],
              ['http', 'HTTP'],
              ['https', 'HTTPS'],
              ['system', '当前系统代理'],
            ] as const).map(([id, label]) => (
              <button key={id} type="button" className={`seg-btn${scheme === id ? ' active' : ''}`} onClick={() => setScheme(id)}>
                {label}
              </button>
            ))}
          </div>
        </div>

        {scheme !== 'system' && (
          <div className="row-wrap" style={{ marginBottom: 10 }}>
            <input className="input mono flex-1" value={host} onChange={(e) => setHost(e.target.value)} placeholder="代理地址，如 127.0.0.1" />
            <input className="input mono" style={{ width: 100 }} value={port} onChange={(e) => setPort(e.target.value.replace(/\D/g, '').slice(0, 5))} placeholder="7890" />
            <input className="input input-sm" style={{ width: 140 }} value={username} onChange={(e) => setUsername(e.target.value)} placeholder="用户名（可选）" />
            <input className="input input-sm" type="password" style={{ width: 140 }} value={password} onChange={(e) => setPassword(e.target.value)} placeholder="密码（仅内存）" />
          </div>
        )}

        <div className="row-wrap">
          <input
            className="input mono flex-1"
            value={targetUrl}
            onChange={(e) => setTargetUrl(e.target.value)}
            onKeyDown={(e) => { if (e.key === 'Enter' && !running) void runSingle(); }}
            placeholder="测试目标 URL"
          />
          <button type="button" className="btn btn-cta" disabled={!native || running} onClick={() => void runSingle()}>
            {running ? <RefreshCw size={14} className="spin" /> : <Play size={14} />}
            测试单目标
          </button>
          <button type="button" className="btn" disabled={!native || running} onClick={() => void runBatch()}>
            <Waypoints size={14} />
            一键测 4 常用站
          </button>
        </div>

        <div className="row-wrap" style={{ marginTop: 10, justifyContent: 'space-between' }}>
          <label className="row" style={{ fontSize: 12, cursor: 'pointer' }}>
            <input type="checkbox" checked={fetchExitIp} onChange={(e) => setFetchExitIp(e.target.checked)} />
            顺带检测代理出口公网 IP（api.ipify.org）
          </label>
          <div className="row-wrap" style={{ fontSize: 12 }}>
            {PRESET_TARGETS.map((t) => (
              <button key={t.url} type="button" className="chip" onClick={() => setTargetUrl(t.url)}>{t.label}</button>
            ))}
          </div>
        </div>
      </div>

      {error && <Banner tone="err">{error}</Banner>}

      {first && (
        <div className="grid-4">
          <StatBox label="代理通道" value={first.proxyLabel} />
          <StatBox label="代理握手延迟" value={first.proxyTcpMs != null ? `${first.proxyTcpMs} ms` : '—'} tone="accent" />
          <StatBox label="总往返耗时" value={`${first.totalMs} ms`} tone={first.ok ? 'ok' : 'err'} />
          <StatBox label="检测出口 IP" value={first.exitIp ? <Copyable value={first.exitIp} /> : '—'} tone={first.exitIp ? 'ok' : undefined} />
        </div>
      )}

      {results.length > 0 && (
        <div className="card card-tight">
          <div className="table-wrap">
            <table className="np-table">
              <thead>
                <tr>
                  <th>测试目标</th>
                  <th>结果</th>
                  <th className="num">总耗时</th>
                  <th>详情说明</th>
                </tr>
              </thead>
              <tbody>
                {results.map((r, i) => (
                  <tr key={`${r.targetUrl}-${i}`}>
                    <td className="mono">{r.targetUrl}</td>
                    <td>
                      <Pill tone={r.ok ? 'ok' : 'err'} sq>
                        {r.ok ? <CheckCircle2 size={11} /> : <XCircle size={11} />}
                        {r.ok ? `HTTP ${r.httpStatus ?? 200}` : '失败'}
                      </Pill>
                    </td>
                    <td className="num mono" style={{ fontWeight: 700 }}>{r.totalMs} ms</td>
                    <td style={{ fontSize: 12, color: 'var(--ink-2)' }}>{r.message}</td>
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

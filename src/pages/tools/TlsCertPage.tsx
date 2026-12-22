import React, { useMemo, useState } from 'react';
import { CheckCircle2, Lock, Play, RefreshCw, ShieldAlert, XCircle } from 'lucide-react';
import { isTauriNative, nativeBridge, type TlsInspectResult } from '../../services/nativeBridge';
import { Banner, CopyButton, Copyable, PageHeader, Pill, StatBox } from '../../components/ui';

interface BatchRow {
  target: string;
  ok: boolean;
  result?: TlsInspectResult;
  error?: string;
}

export const TlsCertPage: React.FC = () => {
  const native = isTauriNative();
  const [mode, setMode] = useState<'single' | 'batch'>('single');
  const [host, setHost] = useState('github.com');
  const [port, setPort] = useState('443');
  const [sni, setSni] = useState('');
  const [originIp, setOriginIp] = useState('');
  const [batchInput, setBatchInput] = useState('github.com\nwww.baidu.com\ndns.alidns.com\ncloudflare.com');
  const [running, setRunning] = useState(false);
  const [result, setResult] = useState<TlsInspectResult | null>(null);
  const [batchRows, setBatchRows] = useState<BatchRow[]>([]);
  const [error, setError] = useState<string | null>(null);

  const runSingle = async () => {
    if (!native) return;
    const cleanHost = host.trim().replace(/^https?:\/\//i, '').split('/')[0];
    if (!cleanHost) return;
    setRunning(true);
    setError(null);
    try {
      const res = await nativeBridge.tlsInspect(
        cleanHost,
        Number(port) || 443,
        sni.trim() || undefined,
        originIp.trim() || undefined,
      );
      setResult(res);
    } catch (e) {
      setResult(null);
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setRunning(false);
    }
  };

  const runBatch = async () => {
    if (!native) return;
    const lines = batchInput
      .split(/\r?\n/)
      .map((l) => l.trim().replace(/^https?:\/\//i, '').split('/')[0])
      .filter(Boolean);
    if (lines.length === 0) return;
    setRunning(true);
    setError(null);
    const out = await Promise.all(
      lines.map(async (entry): Promise<BatchRow> => {
        const [h, pStr] = entry.split(':');
        const p = pStr ? Number(pStr) || 443 : 443;
        try {
          const res = await nativeBridge.tlsInspect(h, p);
          return { target: entry, ok: true, result: res };
        } catch (e) {
          return { target: entry, ok: false, error: e instanceof Error ? e.message : String(e) };
        }
      }),
    );
    setBatchRows(out);
    setRunning(false);
  };

  const leaf = result?.chain[0];

  const markdownReport = useMemo(() => {
    if (mode === 'single' && result && leaf) {
      return [
        `# TLS 证书检测报告：${result.host}:${result.port}`,
        `- 解析 IP：\`${result.resolvedIp}\` · SNI：\`${result.sni}\``,
        `- 协议与套件：\`${result.protocolVersion}\` / \`${result.cipherSuite}\``,
        `- 链信任状态：${result.chainTrusted ? '✅ 受信任' : `⚠️ 异常 (${result.verifyError ?? '未知'})`}`,
        `- 剩余有效期：**${leaf.daysRemaining} 天**（到期：${leaf.notAfter}）`,
        `- 签发机构：${leaf.issuer}`,
        `- SHA-256 指纹：\`${leaf.sha256Fingerprint}\``,
        `- SAN 列表：${leaf.sans.slice(0, 20).join(', ')}`,
      ].join('\n');
    }
    if (mode === 'batch' && batchRows.length > 0) {
      const header = '| 目标 | 信任 | 剩余天数 | 协议 | 签发者 | 到期时间 |';
      const sep = '| :--- | :---: | ---: | :--- | :--- | :--- |';
      const rows = batchRows.map((r) => {
        const c = r.result?.chain[0];
        if (!r.ok || !r.result || !c) return `| ${r.target} | 失败 | — | — | — | ${r.error ?? ''} |`;
        return `| ${r.target} | ${r.result.chainTrusted ? '信任' : '异常'} | ${c.daysRemaining} 天 | ${r.result.protocolVersion} | ${c.issuerOrg ?? c.issuer} | ${c.notAfter} |`;
      });
      return [header, sep, ...rows].join('\n');
    }
    return '';
  }, [mode, result, leaf, batchRows]);

  const expiryTone = (days: number) => (days < 0 ? 'err' : days <= 30 ? 'warn' : 'ok');

  return (
    <div className="stack">
      <PageHeader
        title="SSL / TLS 证书检测"
        subtitle="Rust 原生 TLS 握手读取完整证书链、到期天数、SAN 与 SHA-256 指纹，支持指定 SNI、回源 IP 与批量巡检"
        back
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? 'Rust 原生' : '仅桌面端可用'}</Pill>}
        actions={markdownReport ? <CopyButton text={markdownReport} label="复制 Markdown 报告" /> : undefined}
      />

      {!native && <Banner tone="warn">浏览器无法读取 TLS 握手后的原始证书链，请在 NetPulse v3.0 桌面端使用。</Banner>}

      <div className="card">
        <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 12 }}>
          <div className="seg">
            <button type="button" className={`seg-btn${mode === 'single' ? ' active' : ''}`} onClick={() => setMode('single')}>
              单站点深度检测
            </button>
            <button type="button" className={`seg-btn${mode === 'batch' ? ' active' : ''}`} onClick={() => setMode('batch')}>
              批量证书巡检
            </button>
          </div>
          {mode === 'single' && (
            <div className="row-wrap" style={{ fontSize: 12 }}>
              {['github.com', 'www.baidu.com', 'cloudflare.com', 'dns.alidns.com'].map((p) => (
                <button key={p} type="button" className="chip mono" onClick={() => setHost(p)}>{p}</button>
              ))}
            </div>
          )}
        </div>

        {mode === 'single' ? (
          <div className="stack">
            <div className="row-wrap">
              <input
                className="input mono flex-1"
                value={host}
                onChange={(e) => setHost(e.target.value)}
                onKeyDown={(e) => { if (e.key === 'Enter' && !running) void runSingle(); }}
                placeholder="目标域名或 IP，如 github.com"
              />
              <input
                className="input mono"
                style={{ width: 92 }}
                value={port}
                onChange={(e) => setPort(e.target.value.replace(/\D/g, '').slice(0, 5))}
                placeholder="443"
              />
              <button type="button" className="btn btn-cta" disabled={!native || running} onClick={() => void runSingle()}>
                {running ? <RefreshCw size={14} className="spin" /> : <Play size={14} />}
                {running ? '握手中...' : '检测证书'}
              </button>
            </div>
            <div className="grid-2">
              <input
                className="input input-sm mono"
                value={sni}
                onChange={(e) => setSni(e.target.value)}
                placeholder="自定义 SNI（可选，留空同域名）"
              />
              <input
                className="input input-sm mono"
                value={originIp}
                onChange={(e) => setOriginIp(e.target.value)}
                placeholder="指定回源 IP（可选，用于 CDN 源站直测）"
              />
            </div>
          </div>
        ) : (
          <div className="stack">
            <textarea
              className="textarea mono"
              style={{ minHeight: 110 }}
              value={batchInput}
              onChange={(e) => setBatchInput(e.target.value)}
              placeholder="每行一个域名（可带端口，如 example.com:8443）"
            />
            <div className="row">
              <button type="button" className="btn btn-cta" disabled={!native || running} onClick={() => void runBatch()}>
                {running ? <RefreshCw size={14} className="spin" /> : <Play size={14} />}
                {running ? '批量巡检中...' : '开始批量巡检'}
              </button>
            </div>
          </div>
        )}
      </div>

      {error && <Banner tone="err">{error}</Banner>}

      {mode === 'single' && result && leaf && (
        <>
          <div className="grid-4">
            <StatBox
              label="信任状态"
              value={result.chainTrusted ? '受信任 (WebPKI)' : '校验异常'}
              tone={result.chainTrusted ? 'ok' : 'err'}
            />
            <StatBox
              label="剩余有效期"
              value={leaf.isExpired ? `已过期 ${Math.abs(leaf.daysRemaining)} 天` : `${leaf.daysRemaining} 天`}
              tone={expiryTone(leaf.daysRemaining)}
            />
            <StatBox label="TLS 版本" value={result.protocolVersion} tone="accent" />
            <StatBox label="TCP / TLS 耗时" value={`${result.tcpMs} / ${result.tlsMs} ms`} />
          </div>

          {result.verifyError && (
            <Banner tone="warn">
              <strong>证书链校验提示（仍已捕获完整证书）：</strong>{result.verifyError}
            </Banner>
          )}

          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 10 }}>
              <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 14 }}>
                <Lock size={15} />
                连接与协商摘要
              </div>
              <Pill sq mono>{result.resolvedIp}:{result.port}</Pill>
            </div>
            <table className="np-table">
              <tbody>
                <tr><td style={{ width: 160, color: 'var(--muted)' }}>SNI 主机名</td><td className="mono">{result.sni}</td></tr>
                <tr><td style={{ color: 'var(--muted)' }}>协商加密套件</td><td className="mono">{result.cipherSuite}</td></tr>
                <tr><td style={{ color: 'var(--muted)' }}>SAN 覆盖域名 ({leaf.sans.length})</td><td className="mono" style={{ wordBreak: 'break-all' }}>{leaf.sans.join(', ') || '—'}</td></tr>
              </tbody>
            </table>
          </div>

          {result.chain.map((cert) => (
            <div key={cert.index} className="card">
              <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 8 }}>
                <div className="row" style={{ gap: 6 }}>
                  <Pill tone={cert.index === 0 ? 'accent' : 'neutral'} sq>
                    {cert.index === 0 ? '站点证书 (Leaf)' : `中间/根证书 #${cert.index}`}
                  </Pill>
                  <strong className="mono">{cert.commonName ?? cert.subject}</strong>
                  {cert.isSelfSigned && <Pill tone="warn" sq>自签名</Pill>}
                </div>
                <Pill tone={expiryTone(cert.daysRemaining)} sq>
                  {cert.isExpired ? `已过期` : `剩余 ${cert.daysRemaining} 天`}
                </Pill>
              </div>
              <table className="np-table">
                <tbody>
                  <tr><td style={{ width: 150, color: 'var(--muted)' }}>主体 (Subject)</td><td className="mono">{cert.subject}</td></tr>
                  <tr><td style={{ color: 'var(--muted)' }}>签发者 (Issuer)</td><td className="mono">{cert.issuer}</td></tr>
                  <tr><td style={{ color: 'var(--muted)' }}>生效 / 过期时间</td><td className="mono">{cert.notBefore} → {cert.notAfter}</td></tr>
                  <tr><td style={{ color: 'var(--muted)' }}>序列号</td><td className="mono">{cert.serialHex}</td></tr>
                  <tr><td style={{ color: 'var(--muted)' }}>SHA-256 指纹</td><td className="mono" style={{ wordBreak: 'break-all' }}><Copyable value={cert.sha256Fingerprint} /></td></tr>
                </tbody>
              </table>
            </div>
          ))}
        </>
      )}

      {mode === 'batch' && batchRows.length > 0 && (
        <div className="card card-tight">
          <div className="table-wrap">
            <table className="np-table">
              <thead>
                <tr>
                  <th>目标站点</th>
                  <th>解析 IP</th>
                  <th>状态</th>
                  <th className="num">剩余天数</th>
                  <th>TLS 协议</th>
                  <th>签发机构</th>
                </tr>
              </thead>
              <tbody>
                {batchRows.map((row) => {
                  const c = row.result?.chain[0];
                  return (
                    <tr key={row.target}>
                      <td className="mono" style={{ fontWeight: 600 }}>{row.target}</td>
                      <td className="mono" style={{ color: 'var(--muted)' }}>{row.result?.resolvedIp ?? '—'}</td>
                      <td>
                        {!row.ok ? (
                          <Pill tone="err" sq><XCircle size={11} /> {row.error}</Pill>
                        ) : row.result?.chainTrusted ? (
                          <Pill tone="ok" sq><CheckCircle2 size={11} /> 信任</Pill>
                        ) : (
                          <Pill tone="warn" sq><ShieldAlert size={11} /> 链异常</Pill>
                        )}
                      </td>
                      <td className="num mono" style={{ fontWeight: 700 }}>
                        {c ? <Pill tone={expiryTone(c.daysRemaining)} sq>{c.daysRemaining} 天</Pill> : '—'}
                      </td>
                      <td className="mono">{row.result?.protocolVersion ?? '—'}</td>
                      <td style={{ fontSize: 12 }}>{c?.issuerOrg ?? c?.issuer ?? '—'}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </div>
      )}
    </div>
  );
};

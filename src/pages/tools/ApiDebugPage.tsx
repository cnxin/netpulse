import React, { useMemo, useState } from 'react';
import { Plus, RefreshCw, Send, Trash2 } from 'lucide-react';
import { formatBytes, readStorage, writeStorage } from '../../utils/format';
import { decodeFetchResponseText } from '../../utils/textEncoding';
import { isTauriNative, nativeBridge } from '../../services/nativeBridge';
import { Banner, CopyButton, PageHeader, Pill } from '../../components/ui';

interface KvRow {
  key: string;
  value: string;
  enabled: boolean;
}

interface HistoryItem {
  id: string;
  method: string;
  url: string;
  status: number | null;
  ms: number;
  at: string;
}

interface RespState {
  status: number;
  statusText: string;
  ms: number;
  size: number;
  headers: Array<[string, string]>;
  body: string;
  pretty: string;
}

const METHODS = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS'] as const;
const HIST_KEY = 'np_web_api_history';

export const ApiDebugPage: React.FC = () => {
  const isNative = isTauriNative();
  const [method, setMethod] = useState<string>('GET');
  const [url, setUrl] = useState('https://httpbin.org/get');
  const [tab, setTab] = useState<'params' | 'headers' | 'body' | 'auth'>('params');
  const [params, setParams] = useState<KvRow[]>([{ key: 'from', value: 'netpulse', enabled: true }]);
  const [headers, setHeaders] = useState<KvRow[]>([{ key: 'Accept', value: 'application/json', enabled: true }]);
  const [body, setBody] = useState('{\n  "hello": "netpulse"\n}');
  const [authType, setAuthType] = useState<'none' | 'bearer' | 'basic'>('none');
  const [bearer, setBearer] = useState('');
  const [basicUser, setBasicUser] = useState('');
  const [basicPass, setBasicPass] = useState('');
  const [sending, setSending] = useState(false);
  const [resp, setResp] = useState<RespState | null>(null);
  const [respTab, setRespTab] = useState<'body' | 'headers'>('body');
  const [error, setError] = useState<string | null>(null);
  const [history, setHistory] = useState<HistoryItem[]>(() => readStorage(HIST_KEY, []));

  const builtUrl = useMemo(() => {
    const raw = url.trim();
    if (!raw) return '';
    try {
      const u = new URL(/^https?:\/\//i.test(raw) ? raw : `https://${raw}`);
      for (const p of params) {
        if (p.enabled && p.key.trim()) u.searchParams.set(p.key.trim(), p.value);
      }
      return u.toString();
    } catch {
      return raw;
    }
  }, [url, params]);

  const builtHeaders = useMemo(() => {
    const h: Record<string, string> = {};
    for (const r of headers) if (r.enabled && r.key.trim()) h[r.key.trim()] = r.value;
    if (authType === 'bearer' && bearer.trim()) h.Authorization = `Bearer ${bearer.trim()}`;
    if (authType === 'basic' && (basicUser || basicPass)) {
      h.Authorization = `Basic ${btoa(unescape(encodeURIComponent(`${basicUser}:${basicPass}`)))}`;
    }
    if (!['GET', 'HEAD'].includes(method) && body.trim() && !Object.keys(h).some((k) => k.toLowerCase() === 'content-type')) {
      h['Content-Type'] = 'application/json';
    }
    return h;
  }, [headers, authType, bearer, basicUser, basicPass, method, body]);

  const curlCmd = useMemo(() => {
    const parts = [`curl -X ${method}`];
    for (const [k, v] of Object.entries(builtHeaders)) {
      parts.push(`-H '${k.replace(/'/g, "'\\''")}: ${v.replace(/'/g, "'\\''")}'`);
    }
    if (!['GET', 'HEAD'].includes(method) && body.trim()) {
      parts.push(`-d '${body.replace(/'/g, "'\\''")}'`);
    }
    parts.push(`'${builtUrl.replace(/'/g, "'\\''")}'`);
    return parts.join(' \\\n  ');
  }, [method, builtHeaders, body, builtUrl]);

  const send = async () => {
    if (!builtUrl) return;
    setSending(true);
    setError(null);
    setResp(null);
    const t0 = performance.now();
    try {
      if (isNative) {
        const res = await nativeBridge.httpRequest({
          method,
          url: builtUrl,
          headers: builtHeaders,
          body: ['GET', 'HEAD'].includes(method) || !body.trim() ? undefined : body,
          timeoutMs: 15000,
          proxyMode: 'system',
        });
        let pretty = res.body;
        try {
          pretty = JSON.stringify(JSON.parse(res.body), null, 2);
        } catch {
          // Non-JSON
        }
        const hdrs = Object.entries(res.headers);
        setResp({
          status: res.status,
          statusText: res.statusText,
          ms: res.elapsedMs,
          size: res.bodyBytes,
          headers: hdrs,
          body: res.body,
          pretty: res.truncated ? `${pretty}\n\n... [响应超过 2 MB 已截断]` : pretty,
        });
        const nextHist = [{ id: `${Date.now()}`, method, url: builtUrl, status: res.status, ms: res.elapsedMs, at: new Date().toLocaleTimeString() }, ...history].slice(0, 15);
        setHistory(nextHist);
        writeStorage(HIST_KEY, nextHist);
        return;
      }

      const res = await fetch(builtUrl, {
        method,
        headers: builtHeaders,
        body: ['GET', 'HEAD'].includes(method) || !body.trim() ? undefined : body,
      });
      const decoded = await decodeFetchResponseText(res);
      const text = decoded.text;
      const ms = Math.round(performance.now() - t0);
      let pretty = text;
      try {
        pretty = JSON.stringify(JSON.parse(text), null, 2);
      } catch {
        // Non-JSON
      }
      const hdrs: Array<[string, string]> = [];
      res.headers.forEach((v, k) => hdrs.push([k, v]));
      setResp({
        status: res.status,
        statusText: res.statusText,
        ms,
        size: decoded.byteLength,
        headers: hdrs,
        body: text,
        pretty,
      });
      const nextHist = [{ id: `${Date.now()}`, method, url: builtUrl, status: res.status, ms, at: new Date().toLocaleTimeString() }, ...history].slice(0, 15);
      setHistory(nextHist);
      writeStorage(HIST_KEY, nextHist);
    } catch (err) {
      const ms = Math.round(performance.now() - t0);
      if (isNative) {
        setError(`请求失败（${ms} ms）：${err instanceof Error ? err.message : String(err)}`);
      } else {
        setError(`请求失败（${ms} ms）：目标接口可能未开启浏览器 CORS（Access-Control-Allow-Origin），或网络不可达。你可点击「复制 cURL」在终端运行，或使用无 CORS 限制的 NetPulse 客户端。`);
      }
    } finally {
      setSending(false);
    }
  };

  const renderKv = (rows: KvRow[], setRows: React.Dispatch<React.SetStateAction<KvRow[]>>, kPh: string, vPh: string) => (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 6 }}>
      {rows.map((r, i) => (
        <div key={i} className="row">
          <input type="checkbox" checked={r.enabled} onChange={(e) => setRows(rows.map((x, j) => (j === i ? { ...x, enabled: e.target.checked } : x)))} />
          <input className="input input-sm mono flex-1" value={r.key} placeholder={kPh} onChange={(e) => setRows(rows.map((x, j) => (j === i ? { ...x, key: e.target.value } : x)))} />
          <input className="input input-sm mono flex-1" value={r.value} placeholder={vPh} onChange={(e) => setRows(rows.map((x, j) => (j === i ? { ...x, value: e.target.value } : x)))} />
          <button type="button" className="icon-btn" style={{ width: 30, height: 30 }} onClick={() => setRows(rows.filter((_, j) => j !== i))} aria-label="删除行">
            <Trash2 size={13} />
          </button>
        </div>
      ))}
      <div>
        <button type="button" className="btn btn-sm btn-sq" onClick={() => setRows([...rows, { key: '', value: '', enabled: true }])}>
          <Plus size={13} /> 添加一行
        </button>
      </div>
    </div>
  );

  return (
    <div className="stack">
      <PageHeader
        title="API 调试台"
        subtitle="轻量 REST 调试工作台，支持 Params / Headers / Body / Auth、本地历史与一键导出 cURL"
        back
        badge={<Pill tone={isNative ? 'ok' : 'accent'}>{isNative ? '本地直连 · 无 CORS' : 'CORS 直连'}</Pill>}
        actions={<CopyButton text={curlCmd} label="复制 cURL" toastMsg="已复制 cURL 命令" />}
      />

      <div className="card">
        <div className="row-wrap">
          <select className="select mono" style={{ width: 112, fontWeight: 700 }} value={method} onChange={(e) => setMethod(e.target.value)}>
            {METHODS.map((m) => <option key={m} value={m}>{m}</option>)}
          </select>
          <input className="input mono flex-1" value={url} onChange={(e) => setUrl(e.target.value)} onKeyDown={(e) => { if (e.key === 'Enter' && !sending) void send(); }} placeholder="https://api.example.com/v1/items" />
          <button type="button" className="btn btn-cta" onClick={() => void send()} disabled={sending}>
            {sending ? <RefreshCw size={14} className="spin" /> : <Send size={14} />}
            发送
          </button>
        </div>

        <div className="row-wrap" style={{ marginTop: 12, marginBottom: 10 }}>
          <div className="seg">
            {([['params', 'Params'], ['headers', 'Headers'], ['body', 'Body'], ['auth', 'Auth']] as const).map(([id, label]) => (
              <button key={id} type="button" className={`seg-btn${tab === id ? ' active' : ''}`} onClick={() => setTab(id)}>{label}</button>
            ))}
          </div>
          {tab === 'body' && (
            <button
              type="button"
              className="btn btn-sm btn-sq"
              onClick={() => {
                try { setBody(JSON.stringify(JSON.parse(body), null, 2)); } catch { setError('Body 不是合法 JSON，无法格式化'); }
              }}
            >
              格式化 JSON
            </button>
          )}
        </div>

        {tab === 'params' && renderKv(params, setParams, '参数名', '参数值')}
        {tab === 'headers' && renderKv(headers, setHeaders, 'Header 名称', '值')}
        {tab === 'body' && (
          <textarea
            className="textarea mono"
            style={{ height: 'clamp(190px, 26vh, 360px)' }}
            value={body}
            onChange={(e) => setBody(e.target.value)}
            placeholder="JSON 或文本请求体"
          />
        )}
        {tab === 'auth' && (
          <div className="stack">
            <div className="seg">
              {([['none', '无鉴权'], ['bearer', 'Bearer Token'], ['basic', 'Basic Auth']] as const).map(([id, label]) => (
                <button key={id} type="button" className={`seg-btn${authType === id ? ' active' : ''}`} onClick={() => setAuthType(id)}>{label}</button>
              ))}
            </div>
            {authType === 'bearer' && <input className="input mono" type="password" value={bearer} onChange={(e) => setBearer(e.target.value)} placeholder="输入 Bearer Token（仅内存使用，不写入历史）" />}
            {authType === 'basic' && (
              <div className="grid-2">
                <input className="input" value={basicUser} onChange={(e) => setBasicUser(e.target.value)} placeholder="用户名" />
                <input className="input" type="password" value={basicPass} onChange={(e) => setBasicPass(e.target.value)} placeholder="密码" />
              </div>
            )}
          </div>
        )}
      </div>

      {error && <Banner tone="warn">{error}</Banner>}

      {resp && (
        <div className="card">
          <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 10 }}>
            <div className="row-wrap">
              <Pill tone={resp.status < 300 ? 'ok' : resp.status < 400 ? 'accent' : resp.status < 500 ? 'warn' : 'err'} sq mono>
                {resp.status} {resp.statusText}
              </Pill>
              <Pill sq mono>{resp.ms} ms</Pill>
              <Pill sq mono>{formatBytes(resp.size)}</Pill>
            </div>
            <div className="row">
              <div className="seg">
                <button type="button" className={`seg-btn${respTab === 'body' ? ' active' : ''}`} onClick={() => setRespTab('body')}>响应体</button>
                <button type="button" className={`seg-btn${respTab === 'headers' ? ' active' : ''}`} onClick={() => setRespTab('headers')}>Headers ({resp.headers.length})</button>
              </div>
              <CopyButton text={resp.pretty} label="复制" />
            </div>
          </div>
          {respTab === 'body' ? (
            <pre
              className="code-block"
              style={{ minHeight: 220, maxHeight: 'clamp(360px, calc(100vh - 360px), 720px)' }}
            >
              {resp.pretty || '(空响应体)'}
            </pre>
          ) : (
            <div className="table-wrap">
              <table className="np-table">
                <tbody>
                  {resp.headers.map(([k, v]) => (
                    <tr key={k}><td className="mono" style={{ fontWeight: 600, width: 220 }}>{k}</td><td className="mono" style={{ wordBreak: 'break-all' }}>{v}</td></tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}

      {history.length > 0 && (
        <div className="card">
          <div className="row" style={{ justifyContent: 'space-between', marginBottom: 8 }}>
            <strong style={{ fontSize: 13 }}>最近请求（仅存本地，不含密钥）</strong>
            <button type="button" className="btn btn-sm btn-sq" onClick={() => { setHistory([]); writeStorage(HIST_KEY, []); }}>清空</button>
          </div>
          <div style={{ display: 'flex', flexDirection: 'column', gap: 4 }}>
            {history.map((h) => (
              <button
                key={h.id}
                type="button"
                className="nav-item"
                style={{ padding: '6px 8px' }}
                onClick={() => { setMethod(h.method); setUrl(h.url); setParams([]); }}
              >
                <Pill tone="accent" sq mono>{h.method}</Pill>
                <span className="mono flex-1" style={{ fontSize: 12, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{h.url}</span>
                {h.status && <Pill tone={h.status < 400 ? 'ok' : 'err'} sq mono>{h.status}</Pill>}
                <span className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>{h.ms} ms</span>
              </button>
            ))}
          </div>
        </div>
      )}
    </div>
  );
};

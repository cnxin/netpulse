import React, { useEffect, useMemo, useState } from 'react';
import { Copy, Download, Network, Play, RefreshCw, Square, Trash2 } from 'lucide-react';
import {
  isTauriNative,
  nativeBridge,
  type ActiveConnectionRow,
  type CaptureEntry,
  type CaptureStatus,
} from '../../services/nativeBridge';
import { Banner, PageHeader, Pill } from '../../components/ui';
import { copyText } from '../../utils/format';
import { useApp } from '../../context/AppContext';

function fmtBytes(b: number): string {
  if (b >= 1e6) return `${(b / 1e6).toFixed(2)} MB`;
  if (b >= 1e3) return `${(b / 1e3).toFixed(1)} KB`;
  return `${b} B`;
}

export const CapturePage: React.FC = () => {
  const { toast } = useApp();
  const native = isTauriNative();

  const [tab, setTab] = useState<'proxy' | 'conns'>('proxy');
  const [port, setPort] = useState('8888');
  const [allowLan, setAllowLan] = useState(false);
  const [status, setStatus] = useState<CaptureStatus | null>(null);
  const [entries, setEntries] = useState<CaptureEntry[]>([]);
  const [filter, setFilter] = useState('');
  const [selectedId, setSelectedId] = useState<number | null>(null);
  const [err, setErr] = useState('');

  // Active connections
  const [conns, setConns] = useState<ActiveConnectionRow[]>([]);
  const [connFilter, setConnFilter] = useState('');
  const [connBusy, setConnBusy] = useState(false);

  const pollOnce = async () => {
    if (!native) return;
    try {
      const res = await nativeBridge.capturePoll(0);
      setStatus(res.status);
      setEntries([...res.entries].reverse());
    } catch {
      // ignore
    }
  };

  useEffect(() => {
    if (!native) return;
    void pollOnce();
  }, [native]);

  useEffect(() => {
    if (!native || !status?.running) return;
    const id = window.setInterval(() => {
      void pollOnce();
    }, 900);
    return () => window.clearInterval(id);
  }, [native, status?.running]);

  const toggleProxy = async () => {
    if (!native) {
      setErr('本地抓包代理需要原生 TCP 监听，请在客户端中使用。');
      return;
    }
    setErr('');
    try {
      if (status?.running) {
        const st = await nativeBridge.captureStop();
        setStatus(st);
        toast('抓包代理已停止');
      } else {
        const st = await nativeBridge.captureStart(Number(port) || 8888, allowLan);
        setStatus(st);
        toast(`本地抓包代理已启动：${st.bindAddr}:${st.port}`);
      }
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    }
  };

  const clearLogs = async () => {
    if (!native) return;
    const st = await nativeBridge.captureClear();
    setStatus(st);
    setEntries([]);
    setSelectedId(null);
  };

  const exportHar = async () => {
    if (!native) return;
    try {
      const har = await nativeBridge.captureExportHar();
      const blob = new Blob([har], { type: 'application/json;charset=utf-8' });
      const url = URL.createObjectURL(blob);
      const a = document.createElement('a');
      a.href = url;
      a.download = `netpulse-capture-${Date.now()}.har`;
      a.click();
      URL.revokeObjectURL(url);
      toast('已导出 HAR 1.2 文件（可直接拖入「HAR 流量分析」查看）');
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    }
  };

  const loadConns = async () => {
    if (!native) return;
    setConnBusy(true);
    setErr('');
    try {
      const list = await nativeBridge.activeConnections();
      setConns(list);
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setConnBusy(false);
    }
  };

  useEffect(() => {
    if (tab === 'conns' && native && conns.length === 0) {
      void loadConns();
    }
  }, [tab, native]);

  const filteredEntries = useMemo(() => {
    const q = filter.trim().toLowerCase();
    if (!q) return entries;
    return entries.filter(
      (e) =>
        e.url.toLowerCase().includes(q) ||
        e.host.toLowerCase().includes(q) ||
        e.method.toLowerCase().includes(q) ||
        String(e.status ?? '').includes(q),
    );
  }, [entries, filter]);

  const selectedEntry = useMemo(
    () => entries.find((e) => e.id === selectedId) ?? null,
    [entries, selectedId],
  );

  const filteredConns = useMemo(() => {
    const q = connFilter.trim().toLowerCase();
    if (!q) return conns;
    return conns.filter(
      (c) =>
        c.localAddr.toLowerCase().includes(q) ||
        c.remoteAddr.toLowerCase().includes(q) ||
        c.process.toLowerCase().includes(q) ||
        c.state.toLowerCase().includes(q),
    );
  }, [conns, connFilter]);

  const proxyAddr = `${status?.bindAddr ?? (allowLan ? '0.0.0.0' : '127.0.0.1')}:${status?.port ?? (Number(port) || 8888)}`;

  return (
    <div className="stack">
      <PageHeader
        title="HTTP 本地抓包代理与活跃连接"
        subtitle="零证书零提权 HTTP/1.1 前向抓包代理（HTTP 明文拆包 + HTTPS CONNECT 透明隧道统计），支持导出 HAR 1.2 与查看本机活跃连接"
        badge={<Pill tone={status?.running ? 'ok' : 'neutral'}>{status?.running ? `抓包中 :${status.port}` : '待机'}</Pill>}
        back
      />

      <div className="row-wrap">
        <button type="button" className={`btn btn-sm${tab === 'proxy' ? ' btn-primary' : ' btn-ghost'}`} onClick={() => setTab('proxy')}>
          本地代理抓包 ({entries.length})
        </button>
        <button type="button" className={`btn btn-sm${tab === 'conns' ? ' btn-primary' : ' btn-ghost'}`} onClick={() => setTab('conns')}>
          <Network size={14} /> 本机活跃连接 ({conns.length})
        </button>
      </div>

      {err && <Banner tone="err">{err}</Banner>}

      {tab === 'proxy' ? (
        <div className="stack">
          <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
            <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
              <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
                <label style={{ fontSize: 12.5, color: 'var(--muted)' }}>监听端口</label>
                <input
                  className="input input-sm mono"
                  style={{ width: 90 }}
                  value={port}
                  onChange={(e) => setPort(e.target.value)}
                  disabled={status?.running}
                />
                <label style={{ display: 'inline-flex', alignItems: 'center', gap: 5, fontSize: 12.5 }}>
                  <input
                    type="checkbox"
                    checked={allowLan}
                    onChange={(e) => setAllowLan(e.target.checked)}
                    disabled={status?.running}
                  />
                  允许局域网设备接入 (0.0.0.0)
                </label>
              </div>
              <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                <button type="button" className={`btn btn-sm${status?.running ? ' btn-ghost' : ' btn-cta'}`} onClick={() => void toggleProxy()}>
                  {status?.running ? <Square size={13} /> : <Play size={13} />}
                  {status?.running ? '停止抓包' : '启动本地代理'}
                </button>
                <button type="button" className="btn btn-sm btn-ghost" onClick={() => void exportHar()} disabled={entries.length === 0}>
                  <Download size={13} /> 导出 HAR 1.2
                </button>
                <button type="button" className="btn btn-sm btn-ghost" onClick={() => void clearLogs()} disabled={entries.length === 0}>
                  <Trash2 size={13} /> 清空
                </button>
              </div>
            </div>

            <div style={{ background: 'var(--surface-2)', border: '1px solid var(--border)', borderRadius: 10, padding: '8px 10px', display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8, flexWrap: 'wrap', fontSize: 12 }}>
              <code className="mono">curl -x http://{proxyAddr} http://example.com</code>
              <button
                type="button"
                className="btn btn-sm btn-ghost"
                onClick={async () => {
                  toast((await copyText(`export HTTP_PROXY=http://${proxyAddr} HTTPS_PROXY=http://${proxyAddr}`)) ? '已复制代理环境变量命令' : '复制失败');
                }}
              >
                <Copy size={12} /> 复制环境变量
              </button>
            </div>
          </div>

          <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
            <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
              <input
                className="input input-sm"
                style={{ width: 260, maxWidth: '100%' }}
                value={filter}
                onChange={(e) => setFilter(e.target.value)}
                placeholder="筛选 URL、域名、方法或状态码..."
              />
              <span style={{ fontSize: 12, color: 'var(--muted)' }}>
                点击任意记录查看请求/响应头与正文预览（HTTPS 仅透传隧道，不安装 CA 证书）
              </span>
            </div>

            <div style={{ overflowX: 'auto', maxHeight: 340 }}>
              <table className="table">
                <thead>
                  <tr>
                    <th>#</th>
                    <th>方法</th>
                    <th>状态</th>
                    <th>目标 URL</th>
                    <th>耗时</th>
                    <th>上/下行</th>
                  </tr>
                </thead>
                <tbody>
                  {filteredEntries.length === 0 ? (
                    <tr>
                      <td colSpan={6} style={{ textAlign: 'center', color: 'var(--muted)', padding: 18 }}>
                        暂无抓包记录，启动代理后将浏览器或终端代理指向 http://{proxyAddr}
                      </td>
                    </tr>
                  ) : (
                    filteredEntries.map((e) => (
                      <tr
                        key={e.id}
                        onClick={() => setSelectedId(e.id)}
                        style={{
                          cursor: 'pointer',
                          background: selectedId === e.id ? 'var(--surface-2)' : undefined,
                        }}
                      >
                        <td className="mono">{e.id}</td>
                        <td><Pill tone={e.method === 'CONNECT' ? 'violet' : 'accent'}>{e.method}</Pill></td>
                        <td className="mono">
                          <Pill tone={e.status && e.status < 400 ? 'ok' : 'err'}>
                            {e.status ?? 'ERR'}
                          </Pill>
                        </td>
                        <td className="mono" style={{ maxWidth: 320, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                          {e.url}
                        </td>
                        <td className="mono">{e.durationMs} ms</td>
                        <td className="mono" style={{ fontSize: 12 }}>
                          ↑{fmtBytes(e.txBytes)} / ↓{fmtBytes(e.rxBytes)}
                        </td>
                      </tr>
                    ))
                  )}
                </tbody>
              </table>
            </div>
          </div>

          {selectedEntry && (
            <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
              <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
                <strong className="mono" style={{ fontSize: 13 }}>
                  #{selectedEntry.id} {selectedEntry.method} {selectedEntry.url}
                </strong>
                <Pill tone="neutral">{selectedEntry.durationMs} ms</Pill>
              </div>
              <div className="grid-2" style={{ gap: 10 }}>
                <div>
                  <div className="stat-label" style={{ marginBottom: 4 }}>请求头 ({Object.keys(selectedEntry.reqHeaders).length})</div>
                  <pre className="mono" style={{ fontSize: 11.5, background: 'var(--surface-2)', padding: 10, borderRadius: 8, overflowX: 'auto', maxHeight: 180 }}>
                    {Object.entries(selectedEntry.reqHeaders).map(([k, v]) => `${k}: ${v}`).join('\n') || '—'}
                  </pre>
                </div>
                <div>
                  <div className="stat-label" style={{ marginBottom: 4 }}>响应头 ({Object.keys(selectedEntry.respHeaders).length})</div>
                  <pre className="mono" style={{ fontSize: 11.5, background: 'var(--surface-2)', padding: 10, borderRadius: 8, overflowX: 'auto', maxHeight: 180 }}>
                    {Object.entries(selectedEntry.respHeaders).map(([k, v]) => `${k}: ${v}`).join('\n') || '—'}
                  </pre>
                </div>
              </div>
              {selectedEntry.respPreview && (
                <div>
                  <div className="stat-label" style={{ marginBottom: 4 }}>响应正文预览</div>
                  <pre className="mono" style={{ fontSize: 11.5, background: 'var(--surface-2)', padding: 10, borderRadius: 8, overflowX: 'auto', maxHeight: 220, whiteSpace: 'pre-wrap' }}>
                    {selectedEntry.respPreview}
                  </pre>
                </div>
              )}
            </div>
          )}
        </div>
      ) : (
        <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
          <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
            <input
              className="input input-sm"
              style={{ width: 260, maxWidth: '100%' }}
              value={connFilter}
              onChange={(e) => setConnFilter(e.target.value)}
              placeholder="筛选进程名、本地/远端 IP 或端口..."
            />
            <button type="button" className="btn btn-sm btn-primary" onClick={() => void loadConns()} disabled={connBusy}>
              <RefreshCw size={13} className={connBusy ? 'spin' : ''} /> 刷新活跃连接
            </button>
          </div>
          <div style={{ overflowX: 'auto', maxHeight: 460 }}>
            <table className="table">
              <thead>
                <tr>
                  <th>协议</th>
                  <th>本地地址</th>
                  <th>远端地址</th>
                  <th>状态</th>
                  <th>PID</th>
                  <th>进程</th>
                </tr>
              </thead>
              <tbody>
                {filteredConns.map((c, idx) => (
                  <tr key={`${c.localAddr}-${c.remoteAddr}-${idx}`}>
                    <td className="mono">{c.proto}</td>
                    <td className="mono" style={{ fontSize: 12 }}>{c.localAddr}</td>
                    <td className="mono" style={{ fontSize: 12 }}>{c.remoteAddr}</td>
                    <td><Pill tone={c.state === 'ESTABLISHED' ? 'ok' : 'neutral'}>{c.state}</Pill></td>
                    <td className="mono">{c.pid ?? '—'}</td>
                    <td className="mono">{c.process || '—'}</td>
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

import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  ChevronDown,
  ChevronUp,
  Play,
  Send,
  SlidersHorizontal,
  Square,
  Trash2,
} from 'lucide-react';
import { useApp } from '../../context/AppContext';
import {
  isTauriNative,
  nativeBridge,
  type SyslogEntry,
  type SyslogStatus,
} from '../../services/nativeBridge';
import { Banner, CopyButton, PageHeader, Pill, StatBox } from '../../components/ui';
import { useLiveTablePause } from '../../hooks/useLiveTablePause';

const SEV_META: Record<number, { label: string; tone: 'err' | 'warn' | 'accent' | 'neutral' }> = {
  0: { label: 'EMERG', tone: 'err' },
  1: { label: 'ALERT', tone: 'err' },
  2: { label: 'CRIT', tone: 'err' },
  3: { label: 'ERR', tone: 'err' },
  4: { label: 'WARN', tone: 'warn' },
  5: { label: 'NOTICE', tone: 'accent' },
  6: { label: 'INFO', tone: 'neutral' },
  7: { label: 'DEBUG', tone: 'neutral' },
};

export const SyslogPage: React.FC = () => {
  const native = isTauriNative();
  const { toast } = useApp();
  const [port, setPort] = useState(5140);
  const [enableUdp, setEnableUdp] = useState(true);
  const [enableTcp, setEnableTcp] = useState(true);
  const [loopbackOnly, setLoopbackOnly] = useState(false);
  const [showParams, setShowParams] = useState(false);
  const [status, setStatus] = useState<SyslogStatus | null>(null);
  const [entries, setEntries] = useState<SyslogEntry[]>([]);
  const [displayedEntries, setDisplayedEntries] = useState<SyslogEntry[]>([]);
  const syslogPause = useLiveTablePause();
  const [maxSev, setMaxSev] = useState<number>(7);
  const [kw, setKw] = useState('');
  const [error, setError] = useState<string | null>(null);
  const latestIdRef = useRef<number>(0);

  const poll = useCallback(async (full = false) => {
    if (!native) return;
    try {
      const res = await nativeBridge.syslogPoll(full ? undefined : latestIdRef.current || undefined);
      setStatus(res.status);
      if (full) {
        setEntries(res.entries);
        latestIdRef.current = res.status.latestId;
      } else if (res.entries.length > 0) {
        setEntries((prev) => [...prev, ...res.entries].slice(-2000));
        latestIdRef.current = res.status.latestId;
      }
    } catch {
      // ignore transient poll errors
    }
  }, [native]);

  useEffect(() => {
    void poll(true);
    const id = window.setInterval(() => {
      void poll(false);
    }, 1000);
    return () => window.clearInterval(id);
  }, [poll]);

  useEffect(() => {
    if (status?.running) {
      setPort(status.port);
    }
  }, [status?.running, status?.port]);

  const startServer = async () => {
    setError(null);
    try {
      const st = await nativeBridge.syslogStart(port, enableUdp, enableTcp, loopbackOnly);
      setStatus(st);
      toast(`Syslog 接收器已在 :${st.port} 启动`);
      void poll(true);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const stopServer = async () => {
    setError(null);
    try {
      const st = await nativeBridge.syslogStop();
      setStatus(st);
      toast('Syslog 接收器已停止');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const clearLogs = async () => {
    try {
      const st = await nativeBridge.syslogClear();
      setStatus(st);
      setEntries([]);
      latestIdRef.current = 0;
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const sendTest = async () => {
    try {
      const msg = await nativeBridge.syslogSendTest(status?.running ? status.port : port);
      toast(msg);
      window.setTimeout(() => void poll(false), 180);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const running = Boolean(status?.running);

  useEffect(() => {
    if (!running || !syslogPause.paused) {
      setDisplayedEntries(entries);
    }
  }, [entries, running, syslogPause.paused]);

  const filtered = useMemo(() => {
    const src = running && syslogPause.paused ? displayedEntries : entries;
    const q = kw.trim();
    let re: RegExp | null = null;
    if (q) {
      try {
        re = new RegExp(q, 'i');
      } catch {
        re = null;
      }
    }
    return src
      .filter((e) => {
        if (e.severity > maxSev) return false;
        if (!q) return true;
        const hay = `${e.sourceIp} ${e.hostname ?? ''} ${e.appName ?? ''} ${e.message}`;
        return re ? re.test(hay) : hay.toLowerCase().includes(q.toLowerCase());
      })
      .slice()
      .reverse();
  }, [entries, displayedEntries, running, syslogPause.paused, maxSev, kw]);

  const errCount = useMemo(() => entries.filter((e) => e.severity <= 3).length, [entries]);
  const warnCount = useMemo(() => entries.filter((e) => e.severity === 4).length, [entries]);

  const tsvText = useMemo(() => {
    const head = 'ID\t时间\t协议\t来源IP\t级别\t主机\t模块\t内容';
    const rows = filtered.map((e) => {
      const t = new Date(e.receivedMs).toLocaleTimeString('zh-CN', { hour12: false });
      const sev = SEV_META[e.severity]?.label ?? String(e.severity);
      return `${e.id}\t${t}\t${e.transport}\t${e.sourceIp}\t${sev}\t${e.hostname ?? ''}\t${e.appName ?? ''}\t${e.message}`;
    });
    return [head, ...rows].join('\n');
  }, [filtered]);

  return (
    <div className="stack">
      <PageHeader
        title="Syslog 日志接收器"
        subtitle="本地常驻 UDP / TCP 监听（支持 RFC 5424、RFC 3164 与思科/华为/华三交换机日志），切页持续收包"
        back
        badge={<Pill tone={running ? 'ok' : native ? 'accent' : 'warn'}>{running ? `监听 :${status?.port}` : native ? '本地直连' : '仅客户端可用'}</Pill>}
      />

      {!native && (
        <Banner tone="warn">
          浏览器无法监听本地 UDP/TCP 端口，请在 NetPulse v3.0 客户端中使用 Syslog 日志接收器。
        </Banner>
      )}

      <div className="card">
        <div className="cmd-bar">
          <div className="cmd-input-wrap">
            <input
              className="cmd-input"
              value={kw}
              onChange={(e) => setKw(e.target.value)}
              placeholder="实时关键字或正则过滤（如 BGP|UPDOWN|10.20）..."
              aria-label="日志过滤关键字"
            />
          </div>

          <button
            type="button"
            className={`cmd-gear${showParams ? ' open' : ''}`}
            onClick={() => setShowParams((v) => !v)}
            title="监听端口与协议设置"
          >
            <SlidersHorizontal size={14} />
            <span className="cmd-gear-text mono">
              :{port} {enableUdp && enableTcp ? 'UDP+TCP' : enableUdp ? 'UDP' : 'TCP'}
            </span>
            {showParams ? <ChevronUp size={13} /> : <ChevronDown size={13} />}
          </button>

          <button
            type="button"
            className={`btn cmd-cta${running ? ' btn-danger' : ' btn-cta'}`}
            disabled={!native}
            onClick={() => void (running ? stopServer() : startServer())}
          >
            {running ? <Square size={14} /> : <Play size={14} />}
            {running ? '停止监听' : '启动监听'}
          </button>
        </div>

        <div className="chip-strip">
          <span className="chip-strip-label">最低级别：</span>
          {[
            { v: 7, l: '全部' },
            { v: 6, l: 'Info+' },
            { v: 4, l: 'Warn+' },
            { v: 3, l: 'Err+ (严重)' },
          ].map((opt) => (
            <button
              key={opt.v}
              type="button"
              className={`chip${maxSev === opt.v ? ' active' : ''}`}
              onClick={() => setMaxSev(opt.v)}
            >
              {opt.l}
            </button>
          ))}
          {running && (
            <button
              type="button"
              className="chip"
              onClick={() => void sendTest()}
              style={{ marginLeft: 'auto', borderColor: 'var(--accent-border)', color: 'var(--accent)' }}
            >
              <Send size={12} /> 发送 3 条测试日志
            </button>
          )}
        </div>

        {showParams && (
          <div className="cmd-drawer">
            <div>
              <label className="label">监听端口（非 root 推荐 5140）</label>
              <input
                className="input mono"
                type="number"
                min={1}
                max={65535}
                value={port}
                onChange={(e) => setPort(Number(e.target.value) || 5140)}
                disabled={running}
              />
            </div>
            <div>
              <label className="label">传输协议与绑定范围</label>
              <div className="row-wrap" style={{ paddingTop: 6, gap: 14, fontSize: 12.5 }}>
                <label className="row" style={{ cursor: 'pointer' }}>
                  <input type="checkbox" checked={enableUdp} onChange={(e) => setEnableUdp(e.target.checked)} disabled={running} />
                  UDP
                </label>
                <label className="row" style={{ cursor: 'pointer' }}>
                  <input type="checkbox" checked={enableTcp} onChange={(e) => setEnableTcp(e.target.checked)} disabled={running} />
                  TCP
                </label>
                <label className="row" style={{ cursor: 'pointer' }}>
                  <input type="checkbox" checked={loopbackOnly} onChange={(e) => setLoopbackOnly(e.target.checked)} disabled={running} />
                  仅本机 127.0.0.1
                </label>
              </div>
            </div>
          </div>
        )}

        {error && (
          <div style={{ marginTop: 12 }}>
            <Banner tone="err">{error}</Banner>
          </div>
        )}
      </div>

      <div className="kpi-4">
        <StatBox label="运行状态" value={running ? `监听 :${status?.port}` : '未启动'} tone={running ? 'ok' : undefined} />
        <StatBox label="累计接收" value={status?.totalReceived ?? 0} tone="accent" />
        <StatBox label="错误 (Err+)" value={errCount} tone={errCount > 0 ? 'err' : undefined} />
        <StatBox label="告警 (Warn)" value={warnCount} tone={warnCount > 0 ? 'warn' : undefined} />
      </div>

      <div className="card card-tight">
        <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '12px 16px', borderBottom: '1px solid var(--border)' }}>
          <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
            <strong style={{ fontSize: 13.5 }}>实时日志流（匹配 {filtered.length} / 缓存 {entries.length}）</strong>
            {running && syslogPause.paused && (
              <Pill tone="warn" sq>
                {syslogPause.reason === 'ctrl' ? '按住 Ctrl 冻结列表' : '悬停冻结列表（后台持续收包）'}
              </Pill>
            )}
          </div>
          <div className="row" style={{ gap: 6 }}>
            {filtered.length > 0 && (
              <CopyButton text={tsvText} label="复制 TSV" toastMsg="已复制筛选后的日志" />
            )}
            {entries.length > 0 && (
              <button type="button" className="btn btn-sm btn-sq" onClick={() => void clearLogs()}>
                <Trash2 size={13} /> 清空
              </button>
            )}
          </div>
        </div>

        {filtered.length === 0 ? (
          <div className="empty-state">
            {running
              ? '正在监听，等待设备推送 Syslog 报文（或点击上方「发送 3 条测试日志」验证解析效果）'
              : '点击「启动监听」开启本地 UDP / TCP Syslog 接收器'}
          </div>
        ) : (
          <>
            <div className="table-wrap desktop-only-table" {...syslogPause.freezeProps}>
              <table className="np-table">
                <thead>
                  <tr>
                    <th style={{ width: 82 }}>时间</th>
                    <th style={{ width: 76 }}>级别</th>
                    <th style={{ width: 130 }}>来源 / 主机</th>
                    <th style={{ width: 140 }}>模块 / 标签</th>
                    <th>日志内容</th>
                  </tr>
                </thead>
                <tbody>
                  {filtered.slice(0, 300).map((e) => {
                    const sev = SEV_META[e.severity] ?? { label: `S${e.severity}`, tone: 'neutral' as const };
                    const t = new Date(e.receivedMs).toLocaleTimeString('zh-CN', { hour12: false });
                    return (
                      <tr key={e.id}>
                        <td className="mono" style={{ color: 'var(--muted)' }}>{t}</td>
                        <td><Pill tone={sev.tone} sq mono>{sev.label}</Pill></td>
                        <td>
                          <div className="mono" style={{ fontWeight: 600 }}>{e.hostname ?? e.sourceIp}</div>
                          <div className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>{e.sourceIp} · {e.transport}</div>
                        </td>
                        <td className="mono" style={{ fontSize: 12, color: 'var(--ink-2)' }}>
                          {e.appName ?? e.format}
                        </td>
                        <td className="mono" style={{ fontSize: 12, wordBreak: 'break-word' }}>{e.message}</td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>

            <div className="mobile-log-list">
              {filtered.slice(0, 200).map((e) => {
                const sev = SEV_META[e.severity] ?? { label: `S${e.severity}`, tone: 'neutral' as const };
                const t = new Date(e.receivedMs).toLocaleTimeString('zh-CN', { hour12: false });
                return (
                  <div key={e.id} className="mobile-log-row">
                    <div className="mobile-log-top">
                      <div className="mobile-log-meta">
                        <Pill tone={sev.tone} sq mono>{sev.label}</Pill>
                        <span className="mono" style={{ fontWeight: 700, fontSize: 12.5 }}>{e.hostname ?? e.sourceIp}</span>
                        <span className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>{e.transport}</span>
                      </div>
                      <span className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>{t}</span>
                    </div>
                    <div className="mobile-log-sub mono">
                      {e.appName && <span style={{ color: 'var(--accent)', fontWeight: 600 }}>{e.appName}</span>}
                      <span>{e.message}</span>
                    </div>
                  </div>
                );
              })}
            </div>
          </>
        )}
      </div>
    </div>
  );
};

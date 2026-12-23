import React, { useEffect, useMemo, useState } from 'react';
import {
  ChevronDown,
  ChevronUp,
  Play,
  Radio,
  SlidersHorizontal,
  Square,
  Trash2,
} from 'lucide-react';
import { useApp } from '../../context/AppContext';
import {
  isTauriNative,
  nativeBridge,
  type TwampProbeSummary,
  type TwampReflectorStatus,
  type TwampSample,
  type TwampStreamEvent,
} from '../../services/nativeBridge';
import { formatMs } from '../../utils/format';
import { Banner, CopyButton, LatencyChart, PageHeader, Pill, StatBox } from '../../components/ui';

export const TwampPage: React.FC = () => {
  const native = isTauriNative();
  const { toast } = useApp();
  const [host, setHost] = useState('127.0.0.1');
  const [port, setPort] = useState('8620');
  const [count, setCount] = useState(15);
  const [intervalMs, setIntervalMs] = useState(250);
  const [timeoutMs, setTimeoutMs] = useState(1500);
  const [showParams, setShowParams] = useState(false);

  const [reflPort, setReflPort] = useState(8620);
  const [reflStatus, setReflStatus] = useState<TwampReflectorStatus | null>(null);

  const [running, setRunning] = useState(false);
  const [samples, setSamples] = useState<TwampSample[]>([]);
  const [summary, setSummary] = useState<TwampProbeSummary | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!native) return;
    void nativeBridge.twampReflectorStatus().then(setReflStatus).catch(() => {});
    const id = window.setInterval(() => {
      void nativeBridge.twampReflectorStatus().then(setReflStatus).catch(() => {});
    }, 2500);
    return () => {
      window.clearInterval(id);
      void nativeBridge.twampProbeCancel().catch(() => {});
    };
  }, [native]);

  const toggleReflector = async () => {
    setError(null);
    try {
      if (reflStatus?.running) {
        const st = await nativeBridge.twampReflectorStop();
        setReflStatus(st);
        toast('本地 TWAMP-Light 反射端已停止');
      } else {
        const st = await nativeBridge.twampReflectorStart(reflPort);
        setReflStatus(st);
        setPort(String(st.port));
        toast(`本地 TWAMP-Light 反射端已监听 UDP :${st.port}`);
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const startProbe = async () => {
    const p = Number(port);
    if (!Number.isInteger(p) || p < 1 || p > 65535) {
      setError('请输入有效端口（1–65535，标准为 862 或本机 8620）');
      return;
    }
    setRunning(true);
    setError(null);
    setSamples([]);
    setSummary(null);
    try {
      const res = await nativeBridge.twampProbeStream(
        host.trim(),
        p,
        count,
        intervalMs,
        timeoutMs,
        (ev: TwampStreamEvent) => {
          if (ev.event === 'sample') {
            setSamples((prev) => [...prev, ev.data]);
          } else if (ev.event === 'done') {
            setSummary(ev.data);
          }
        },
      );
      setSummary(res);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setRunning(false);
    }
  };

  const stopProbe = () => {
    void nativeBridge.twampProbeCancel().catch(() => {});
  };

  const chartPoints = useMemo(
    () => samples.map((s) => ({ seq: s.seq, ok: s.ok, rttMs: s.netRttMs ?? s.rttMs })),
    [samples],
  );

  const liveStats = useMemo(() => {
    if (summary) return summary;
    const sent = samples.length;
    const okList = samples.filter((s) => s.ok && s.netRttMs != null);
    const received = okList.length;
    const lossPct = sent === 0 ? 0 : Math.round(((sent - received) / sent) * 1000) / 10;
    const avgRttMs = received ? okList.reduce((a, b) => a + (b.netRttMs ?? 0), 0) / received : null;
    const avgProcMs = received ? okList.reduce((a, b) => a + (b.reflectorProcMs ?? 0), 0) / received : null;
    const lastJitter = okList.length > 0 ? okList[okList.length - 1].jitterMs : null;
    return { sent, received, lossPct, avgRttMs, avgProcMs, jitterMs: lastJitter };
  }, [samples, summary]);

  const tsvText = useMemo(() => {
    const head = '#\t状态\t净往返RTT(ms)\t总RTT(ms)\t反射耗时(ms)\tRFC3550抖动(ms)\t说明';
    const rows = samples.map(
      (s) =>
        `${s.seq}\t${s.ok ? '正常' : '超时'}\t${formatMs(s.netRttMs)}\t${formatMs(s.rttMs)}\t${formatMs(s.reflectorProcMs)}\t${formatMs(s.jitterMs)}\t${s.note}`,
    );
    return [head, ...rows].join('\n');
  }, [samples]);

  return (
    <div className="stack">
      <PageHeader
        title="TWAMP-Light 探测 (RFC 5357)"
        subtitle="原生 UDP 双向 SLA 延迟与 RFC 3550 抖动探测（自动扣除反射端处理耗时），内置可选本机反射端"
        back
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? 'Rust 原生' : '仅客户端可用'}</Pill>}
      />

      {!native && (
        <Banner tone="warn">
          浏览器不支持原始 UDP 套接字，请在 NetPulse v3.0 客户端中使用 TWAMP-Light 探测。
        </Banner>
      )}

      {/* Optional Local Reflector Compact Bar */}
      {native && (
        <div className="card" style={{ padding: '12px 16px' }}>
          <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 10 }}>
            <div className="row" style={{ gap: 10 }}>
              <span className={`tool-icon ${reflStatus?.running ? 'ok' : 'violet'}`} style={{ width: 34, height: 34 }}>
                <Radio size={16} />
              </span>
              <div>
                <div style={{ fontWeight: 700, fontSize: 13 }}>
                  内置 TWAMP-Light 反射端
                  {reflStatus?.running && (
                    <span className="mono" style={{ marginLeft: 8, fontSize: 12, color: 'var(--ok)' }}>
                      ● UDP :{reflStatus.port} · 已反射 {reflStatus.reflectedCount} 包
                    </span>
                  )}
                </div>
                <div style={{ fontSize: 12, color: 'var(--muted)' }}>
                  可在对端设备开启反射端，或在本机开启后填 127.0.0.1 进行闭环自测
                </div>
              </div>
            </div>
            <div className="row" style={{ gap: 8 }}>
              <input
                className="input input-sm mono"
                style={{ width: 82 }}
                type="number"
                value={reflPort}
                onChange={(e) => setReflPort(Number(e.target.value) || 8620)}
                disabled={Boolean(reflStatus?.running)}
                aria-label="反射端监听端口"
              />
              <button
                type="button"
                className={`btn btn-sm btn-sq${reflStatus?.running ? ' btn-danger' : ''}`}
                onClick={() => void toggleReflector()}
              >
                {reflStatus?.running ? '停止反射端' : '启动本地反射端'}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Probe Control Card */}
      <div className="card">
        <div className="cmd-bar">
          <div className="cmd-input-wrap">
            <input
              className="cmd-input mono"
              value={host}
              onChange={(e) => setHost(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter' && native && !running) void startProbe();
              }}
              placeholder="输入反射端 IP 或域名（如交换机管理 IP 或 127.0.0.1）"
              disabled={!native || running}
            />
            <span className="cmd-port-sep">:</span>
            <input
              className="cmd-port-input"
              value={port}
              onChange={(e) => setPort(e.target.value.replace(/\D/g, '').slice(0, 5))}
              placeholder="862"
              disabled={!native || running}
              aria-label="反射端端口"
            />
          </div>

          <button
            type="button"
            className={`cmd-gear${showParams ? ' open' : ''}`}
            onClick={() => setShowParams((v) => !v)}
            title="发包数、间隔与超时"
          >
            <SlidersHorizontal size={14} />
            <span className="cmd-gear-text mono">{count}包 · {intervalMs}ms</span>
            {showParams ? <ChevronUp size={13} /> : <ChevronDown size={13} />}
          </button>

          <button
            type="button"
            className={`btn cmd-cta${running ? ' btn-danger' : ' btn-cta'}`}
            disabled={!native}
            onClick={running ? stopProbe : () => void startProbe()}
          >
            {running ? <Square size={14} /> : <Play size={14} />}
            {running ? '停止' : '开始探测'}
          </button>
        </div>

        <div className="chip-strip">
          <span className="chip-strip-label">快捷端口：</span>
          {[
            { p: '862', l: '862 (RFC 标准)' },
            { p: '8620', l: '8620 (免 root 本地)' },
            { p: '50001', l: '50001 (常用网元)' },
          ].map((x) => (
            <button
              key={x.p}
              type="button"
              className={`chip mono${port === x.p ? ' active' : ''}`}
              onClick={() => setPort(x.p)}
              disabled={running}
            >
              {x.l}
            </button>
          ))}
        </div>

        {showParams && (
          <div className="cmd-drawer cmd-drawer-3">
            <div>
              <label className="label">探测包数</label>
              <select className="select" value={count} onChange={(e) => setCount(Number(e.target.value))} disabled={running}>
                <option value={10}>10 包</option>
                <option value={15}>15 包</option>
                <option value={30}>30 包</option>
                <option value={60}>60 包</option>
              </select>
            </div>
            <div>
              <label className="label">发包间隔</label>
              <select className="select" value={intervalMs} onChange={(e) => setIntervalMs(Number(e.target.value))} disabled={running}>
                <option value={100}>100 ms</option>
                <option value={250}>250 ms</option>
                <option value={500}>500 ms</option>
                <option value={1000}>1000 ms</option>
              </select>
            </div>
            <div>
              <label className="label">单包超时</label>
              <select className="select" value={timeoutMs} onChange={(e) => setTimeoutMs(Number(e.target.value))} disabled={running}>
                <option value={1000}>1.0 秒</option>
                <option value={1500}>1.5 秒</option>
                <option value={3000}>3.0 秒</option>
              </select>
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
        <StatBox label="已发 / 收到" value={`${liveStats.sent} / ${liveStats.received}`} />
        <StatBox
          label="丢包率"
          value={`${liveStats.lossPct.toFixed(1)}%`}
          tone={liveStats.sent === 0 ? undefined : liveStats.lossPct > 0 ? 'warn' : 'ok'}
        />
        <StatBox
          label="平均净 RTT"
          value={liveStats.avgRttMs != null ? `${formatMs(liveStats.avgRttMs)} ms` : '—'}
          tone="accent"
        />
        <StatBox
          label="抖动 / 反射耗时"
          value={
            liveStats.jitterMs != null || liveStats.avgProcMs != null
              ? `${formatMs(liveStats.jitterMs ?? 0)} / ${formatMs(liveStats.avgProcMs ?? 0)} ms`
              : '—'
          }
          tone="ok"
        />
      </div>

      {samples.length > 0 && (
        <div className="card">
          <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 6 }}>
            <strong style={{ fontSize: 13.5 }}>实时净往返延迟趋势（已扣除反射处理耗时）</strong>
            <div className="row" style={{ gap: 6 }}>
              <CopyButton text={tsvText} label="复制 TSV" toastMsg="已复制 TWAMP 探测样本" />
              {!running && (
                <button type="button" className="btn btn-sm btn-sq" onClick={() => { setSamples([]); setSummary(null); }}>
                  <Trash2 size={13} /> 清空
                </button>
              )}
            </div>
          </div>
          <LatencyChart points={chartPoints} />
        </div>
      )}

      <div className="card card-tight">
        {samples.length === 0 ? (
          <div className="empty-state">
            先开启「本地反射端」或填入对端 TWAMP-Light 反射端 IP（如交换机 UDP 862），点击「开始探测」查看实时逐包延迟与抖动。
          </div>
        ) : (
          <>
            <div className="table-wrap desktop-only-table">
              <table className="np-table">
                <thead>
                  <tr>
                    <th style={{ width: 56 }}>#</th>
                    <th style={{ width: 84 }}>状态</th>
                    <th className="num">净 RTT</th>
                    <th className="num">反射处理</th>
                    <th className="num">抖动</th>
                    <th>详情</th>
                  </tr>
                </thead>
                <tbody>
                  {[...samples].reverse().map((s) => (
                    <tr key={s.seq} className="hop-enter">
                      <td className="mono" style={{ color: 'var(--muted)' }}>#{s.seq}</td>
                      <td><Pill tone={s.ok ? 'ok' : 'warn'} sq>{s.ok ? '正常' : '超时'}</Pill></td>
                      <td className="num" style={{ fontWeight: 700 }}>{s.netRttMs != null ? `${formatMs(s.netRttMs)} ms` : '—'}</td>
                      <td className="num">{s.reflectorProcMs != null ? `${formatMs(s.reflectorProcMs)} ms` : '—'}</td>
                      <td className="num">{s.jitterMs != null ? `${formatMs(s.jitterMs)} ms` : '—'}</td>
                      <td style={{ fontSize: 12, color: 'var(--ink-2)' }}>{s.note}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>

            <div className="mobile-log-list">
              {[...samples].reverse().map((s) => (
                <div key={s.seq} className="mobile-log-row hop-enter">
                  <div className="mobile-log-top">
                    <div className="mobile-log-meta">
                      <span className="mono" style={{ color: 'var(--muted)', fontSize: 12 }}>#{s.seq}</span>
                      <Pill tone={s.ok ? 'ok' : 'warn'} sq>{s.ok ? '正常' : '超时'}</Pill>
                    </div>
                    <span className="mono mobile-log-rtt">
                      {s.netRttMs != null ? `${formatMs(s.netRttMs)} ms` : '—'}
                    </span>
                  </div>
                  <div className="mobile-log-sub">
                    <span>{s.note}</span>
                    {s.jitterMs != null && <span className="mono">抖动 {formatMs(s.jitterMs)}ms</span>}
                  </div>
                </div>
              ))}
            </div>
          </>
        )}
      </div>
    </div>
  );
};

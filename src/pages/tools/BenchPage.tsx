import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  FloatingArrow,
  FloatingPortal,
  arrow,
  autoUpdate,
  flip,
  offset,
  shift,
  useFloating,
} from '@floating-ui/react';
import {
  CheckCircle2,
  Copy,
  Download,
  ExternalLink,
  FolderOpen,
  Gauge,
  Play,
  RefreshCw,
  Server,
  Settings2,
  SlidersHorizontal,
  Square,
  TrendingUp,
  X,
} from 'lucide-react';
import {
  isTauriNative,
  nativeBridge,
  type BenchIntervalSample,
  type BenchServerStatus,
  type BenchSummary,
  type DownloadProgressEvent,
  type Iperf3CheckResult,
  type Iperf3ServerStatus,
  type NdrStepResult,
  type NdrSummary,
} from '../../services/nativeBridge';
import { RELEASES_URL } from '../../data/tools';
import { Banner, PageHeader, Pill } from '../../components/ui';
import { AnimatedNumber } from '../../components/AnimatedNumber';
import { copyText, readStorage, writeStorage } from '../../utils/format';
import { NETPULSE_BENCH_PY_SCRIPT, PUBLIC_IPERF3_NODES } from '../../utils/benchCompanion';
import { useApp } from '../../context/AppContext';
import { useTabScope } from '../../context/TabScopeContext';

const CUSTOM_IPERF3_KEY = 'np_v3_custom_iperf3_path';

function fmtBytes(b: number): string {
  if (b >= 1e9) return `${(b / 1e9).toFixed(2)} GB`;
  if (b >= 1e6) return `${(b / 1e6).toFixed(1)} MB`;
  if (b >= 1e3) return `${(b / 1e3).toFixed(1)} KB`;
  return `${b} B`;
}

function fmtSpeed(bps: number): string {
  if (bps >= 1e6) return `${(bps / 1e6).toFixed(1)} MB/s`;
  if (bps >= 1e3) return `${(bps / 1e3).toFixed(0)} KB/s`;
  return `${bps} B/s`;
}

const BenchSvgChart: React.FC<{ intervals: BenchIntervalSample[]; showBidir: boolean }> = ({
  intervals,
  showBidir,
}) => {
  const [hoverIdx, setHoverIdx] = useState<number | null>(null);
  const arrowRef = useRef<SVGSVGElement | null>(null);

  const { refs, floatingStyles, context } = useFloating({
    open: hoverIdx !== null,
    placement: 'top',
    whileElementsMounted: autoUpdate,
    middleware: [offset(10), flip(), shift({ padding: 8 }), arrow({ element: arrowRef })],
  });

  if (intervals.length === 0) return null;
  const width = 680;
  const height = 156;
  const padL = 46;
  const padR = 14;
  const padT = 14;
  const padB = 24;
  const plotW = width - padL - padR;
  const plotH = height - padT - padB;
  const maxVal = Math.max(
    10,
    ...intervals.map((i) => Math.max(i.totalMbps, i.uploadMbps, i.downloadMbps)),
  ) * 1.12;

  const xAt = (idx: number) =>
    intervals.length === 1
      ? padL + plotW / 2
      : padL + (idx / (intervals.length - 1)) * plotW;
  const yAt = (val: number) => padT + plotH - Math.min(1, Math.max(0, val / maxVal)) * plotH;

  const makeLine = (getter: (iv: BenchIntervalSample) => number) =>
    intervals.map((iv, idx) => `${idx === 0 ? 'M' : 'L'} ${xAt(idx).toFixed(1)} ${yAt(getter(iv)).toFixed(1)}`).join(' ');

  const totalLine = makeLine((iv) => iv.totalMbps);
  const totalArea = `${totalLine} L ${xAt(intervals.length - 1).toFixed(1)} ${(padT + plotH).toFixed(1)} L ${xAt(0).toFixed(1)} ${(padT + plotH).toFixed(1)} Z`;
  const upLine = showBidir ? makeLine((iv) => iv.uploadMbps) : '';
  const dnLine = showBidir ? makeLine((iv) => iv.downloadMbps) : '';
  const gridTicks = [0, 0.33, 0.66, 1];
  const hovered = hoverIdx !== null ? intervals[hoverIdx] : null;

  const enterPoint = (idx: number, el: SVGCircleElement) => {
    setHoverIdx(idx);
    refs.setPositionReference({ getBoundingClientRect: () => el.getBoundingClientRect() });
  };

  return (
    <div style={{ background: 'var(--surface-2)', border: '1px solid var(--border)', borderRadius: 12, padding: '8px 10px' }}>
      <svg
        viewBox={`0 0 ${width} ${height}`}
        style={{ width: '100%', height: 'auto', display: 'block' }}
        onMouseLeave={() => setHoverIdx(null)}
      >
        <defs>
          <linearGradient id="npBenchArea" x1="0" y1="0" x2="0" y2="1">
            <stop offset="0%" stopColor="var(--accent)" stopOpacity="0.28" />
            <stop offset="100%" stopColor="var(--accent)" stopOpacity="0.02" />
          </linearGradient>
        </defs>
        {gridTicks.map((t, idx) => {
          const y = padT + plotH * (1 - t);
          const v = maxVal * t;
          return (
            <g key={idx}>
              <line x1={padL} y1={y} x2={width - padR} y2={y} stroke="var(--border)" strokeDasharray="3 3" strokeWidth={1} />
              <text x={padL - 6} y={y + 3.5} textAnchor="end" fontSize="10" fill="var(--muted)" fontFamily="var(--font-mono)">
                {v >= 100 ? v.toFixed(0) : v.toFixed(1)}
              </text>
            </g>
          );
        })}
        {intervals.length > 1 && <path d={totalArea} fill="url(#npBenchArea)" />}
        <path d={totalLine} fill="none" stroke="var(--accent)" strokeWidth={2.4} strokeLinejoin="round" strokeLinecap="round" />
        {showBidir && (
          <>
            <path d={upLine} fill="none" stroke="var(--violet)" strokeWidth={1.6} strokeDasharray="4 2" />
            <path d={dnLine} fill="none" stroke="var(--ok)" strokeWidth={1.6} strokeDasharray="4 2" />
          </>
        )}
        {hoverIdx !== null && hovered && (
          <line
            x1={xAt(hoverIdx)}
            y1={padT}
            x2={xAt(hoverIdx)}
            y2={padT + plotH}
            stroke="var(--accent)"
            strokeWidth={1}
            strokeDasharray="3 3"
            opacity={0.7}
          />
        )}
        {intervals.map((iv, idx) => {
          const cx = xAt(idx);
          const cy = yAt(iv.totalMbps);
          const active = hoverIdx === idx;
          return (
            <g key={iv.second}>
              <circle
                cx={cx}
                cy={cy}
                r={active ? 5 : 3}
                fill={active ? 'var(--surface)' : 'var(--accent)'}
                stroke="var(--accent)"
                strokeWidth={active ? 2.4 : 0}
              />
              <circle
                cx={cx}
                cy={cy}
                r={11}
                fill="transparent"
                style={{ cursor: 'crosshair' }}
                onMouseEnter={(e) => enterPoint(idx, e.currentTarget)}
                onMouseLeave={() => setHoverIdx(null)}
              />
              {(intervals.length <= 12 || idx % Math.ceil(intervals.length / 10) === 0 || idx === intervals.length - 1) && (
                <text x={cx} y={height - 6} textAnchor="middle" fontSize="10" fill="var(--muted)" fontFamily="var(--font-mono)">
                  {iv.second}s
                </text>
              )}
            </g>
          );
        })}
      </svg>

      {hovered && (
        <FloatingPortal>
          <div ref={refs.setFloating} style={floatingStyles} className="np-tooltip-chart">
            <span>
              第 {hovered.second}s · 总计 {hovered.totalMbps.toFixed(2)} Mbps
              {showBidir ? ` (↑${hovered.uploadMbps.toFixed(1)} ↓${hovered.downloadMbps.toFixed(1)})` : ''}
            </span>
            <FloatingArrow ref={arrowRef} context={context} fill="var(--ink)" width={10} height={5} />
          </div>
        </FloatingPortal>
      )}
    </div>
  );
};

export const BenchPage: React.FC = () => {
  const { toast, overview, setTabActivity } = useApp();
  const tabScope = useTabScope();
  const native = isTauriNative();

  const [role, setRole] = useState<'client' | 'ndr' | 'server'>('client');
  const [engine, setEngine] = useState<'native' | 'iperf3'>('native');
  const [customIperf3Path, setCustomIperf3Path] = useState<string>(() =>
    readStorage<string>(CUSTOM_IPERF3_KEY, ''),
  );
  const [iperfCheck, setIperfCheck] = useState<Iperf3CheckResult | null>(null);
  const [iperfModalOpen, setIperfModalOpen] = useState(false);
  const [iperfInstalling, setIperfInstalling] = useState(false);
  const [iperfProgress, setIperfProgress] = useState<DownloadProgressEvent | null>(null);
  const [iperfMirror, setIperfMirror] = useState<string>(() =>
    readStorage<string>('np_v3_updater_mirror', ''),
  );
  const [iperfErr, setIperfErr] = useState('');

  // Client params
  const [host, setHost] = useState('127.0.0.1');
  const [port, setPort] = useState('5209');
  const [protocol, setProtocol] = useState<'tcp' | 'udp'>('tcp');
  const [direction, setDirection] = useState<'upload' | 'download' | 'bidir'>('upload');
  const [streams, setStreams] = useState('4');
  const [durationSec, setDurationSec] = useState('10');
  const [udpBitrate, setUdpBitrate] = useState('100');
  const [token, setToken] = useState('');
  const [showAdvanced, setShowAdvanced] = useState(false);
  const [dscp, setDscp] = useState('');
  const [windowKb, setWindowKb] = useState('');
  const [mss, setMss] = useState('');
  const [udpPacketBytes, setUdpPacketBytes] = useState('1200');

  const [running, setRunning] = useState(false);
  const [intervals, setIntervals] = useState<BenchIntervalSample[]>([]);
  const [summary, setSummary] = useState<BenchSummary | null>(null);
  const [err, setErr] = useState('');

  // Staircase NDR params & state
  const [ndrMinMbps, setNdrMinMbps] = useState('10');
  const [ndrMaxMbps, setNdrMaxMbps] = useState('300');
  const [ndrStepsCount, setNdrStepsCount] = useState('5');
  const [ndrStepDur, setNdrStepDur] = useState('2');
  const [ndrMaxLoss, setNdrMaxLoss] = useState('0.5');
  const [ndrSteps, setNdrSteps] = useState<NdrStepResult[]>([]);
  const [ndrSummary, setNdrSummary] = useState<NdrSummary | null>(null);

  // Server state (both NetPulse native & local iperf3 -s)
  const [srvPort, setSrvPort] = useState('5209');
  const [srvToken, setSrvToken] = useState('');
  const [srvStatus, setSrvStatus] = useState<BenchServerStatus | null>(null);
  const [iperfSrvPort, setIperfSrvPort] = useState('5201');
  const [iperfSrvStatus, setIperfSrvStatus] = useState<Iperf3ServerStatus | null>(null);

  const recheckIperf3 = async (overridePath?: string) => {
    if (!native) return;
    const p = overridePath !== undefined ? overridePath : customIperf3Path;
    try {
      const res = await nativeBridge.benchIperf3Check(p.trim() || undefined);
      setIperfCheck(res);
      return res;
    } catch {
      return null;
    }
  };

  useEffect(() => {
    if (!native) return;
    void recheckIperf3();
    void nativeBridge.benchServerStatus().then(setSrvStatus).catch(() => {});
    void nativeBridge.benchIperf3ServerStatus().then(setIperfSrvStatus).catch(() => {});
  }, [native]);

  useEffect(() => {
    if (!native || (!srvStatus?.running && !iperfSrvStatus?.running)) return;
    const id = window.setInterval(() => {
      if (srvStatus?.running) void nativeBridge.benchServerStatus().then(setSrvStatus).catch(() => {});
      if (iperfSrvStatus?.running) void nativeBridge.benchIperf3ServerStatus().then(setIperfSrvStatus).catch(() => {});
    }, 1500);
    return () => window.clearInterval(id);
  }, [native, srvStatus?.running, iperfSrvStatus?.running]);

  const setTabActivityStable = tabScope?.setActivity;
  useEffect(() => {
    const publish = (act: Parameters<typeof setTabActivity>[1]) => {
      if (setTabActivityStable) setTabActivityStable(act);
      else setTabActivity('/tools/bench', act);
    };
    if (running) {
      publish({ active: true, label: role === 'ndr' ? 'NDR中' : '打流中', tone: 'accent' });
    } else if (srvStatus?.running || iperfSrvStatus?.running) {
      publish({ active: true, label: '服务中', tone: 'ok' });
    } else {
      publish(null);
    }
  }, [running, role, srvStatus?.running, iperfSrvStatus?.running, setTabActivityStable, setTabActivity]);

  const handleInstallIperf3 = async () => {
    if (!native) return;
    setIperfInstalling(true);
    setIperfErr('');
    setIperfProgress(null);
    try {
      const proxyMode = readStorage<string>('np_v3_updater_proxy_mode', 'system');
      const res = await nativeBridge.benchIperf3Install(
        {
          proxyMode,
          mirrorPrefix: iperfMirror.trim() || undefined,
        },
        (ev) => setIperfProgress(ev),
      );
      setIperfCheck(res);
      setEngine('iperf3');
      setPort('5201');
      toast(`iperf3 安装成功：${res.versionLine ?? '已就绪'}`);
    } catch (e) {
      setIperfErr(e instanceof Error ? e.message : String(e));
    } finally {
      setIperfInstalling(false);
    }
  };

  const saveCustomIperf3Path = async () => {
    writeStorage(CUSTOM_IPERF3_KEY, customIperf3Path.trim());
    const res = await recheckIperf3(customIperf3Path);
    if (res?.available) {
      toast(`已验证 iperf3：${res.versionLine ?? res.binaryPath}`);
    } else {
      setIperfErr('未能从该路径检测到可执行的 iperf3，请检查完整文件路径。');
    }
  };

  const startClient = async () => {
    if (!native) {
      setErr('双端压测需要原生多流 TCP/UDP 套接字，请在客户端中使用。');
      return;
    }
    if (engine === 'iperf3' && !iperfCheck?.available) {
      setIperfModalOpen(true);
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
      udpPacketBytes: Number(udpPacketBytes) || 1200,
      token: token.trim() || undefined,
      dscp: dscp.trim() ? Number(dscp) : undefined,
      windowKb: windowKb.trim() ? Number(windowKb) : undefined,
      mss: mss.trim() ? Number(mss) : undefined,
      customIperf3Path: customIperf3Path.trim() || undefined,
    };
    const onInterval = (ev: { event: string; data: unknown }) => {
      if (ev.event === 'interval') {
        const sample = ev.data as BenchIntervalSample;
        setIntervals((prev) => {
          const idx = prev.findIndex((x) => x.second === sample.second);
          if (idx >= 0) {
            const next = [...prev];
            next[idx] = sample;
            return next;
          }
          return [...prev, sample];
        });
      }
    };
    try {
      const res =
        engine === 'iperf3'
          ? await nativeBridge.benchIperf3RunStream(req, onInterval)
          : await nativeBridge.benchRunStream(req, onInterval);
      setSummary(res);
      if (res.intervals.length > 0) setIntervals(res.intervals);
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setRunning(false);
    }
  };

  const startNdr = async () => {
    if (!native) return;
    setRunning(true);
    setErr('');
    setNdrSteps([]);
    setNdrSummary(null);
    try {
      const res = await nativeBridge.benchNdrStream(
        {
          host: host.trim(),
          port: Number(port) || 5209,
          minMbps: Number(ndrMinMbps) || 10,
          maxMbps: Number(ndrMaxMbps) || 300,
          steps: Number(ndrStepsCount) || 5,
          stepDurationSec: Number(ndrStepDur) || 2,
          maxLossPct: Number(ndrMaxLoss) || 0.5,
          udpPacketBytes: Number(udpPacketBytes) || 1200,
          token: token.trim() || undefined,
        },
        (ev) => {
          if (ev.event === 'step') {
            setNdrSteps((prev) => [...prev, ev.data]);
          }
        },
      );
      setNdrSummary(res);
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setRunning(false);
    }
  };

  const stopBench = async () => {
    await nativeBridge.benchCancel();
  };

  const toggleServer = async () => {
    if (!native) return;
    setErr('');
    try {
      if (srvStatus?.running) {
        const st = await nativeBridge.benchServerStop();
        setSrvStatus(st);
        toast('NetPulse 原生打流服务端已停止');
      } else {
        const st = await nativeBridge.benchServerStart(Number(srvPort) || 5209, srvToken.trim() || undefined);
        setSrvStatus(st);
        toast(`原生打流服务端已监听 TCP/UDP ${st.port}`);
      }
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    }
  };

  const toggleIperf3Server = async () => {
    if (!native) return;
    if (!iperfCheck?.available) {
      setIperfModalOpen(true);
      return;
    }
    setErr('');
    try {
      if (iperfSrvStatus?.running) {
        const st = await nativeBridge.benchIperf3ServerStop();
        setIperfSrvStatus(st);
        toast('本机 iperf3 -s 服务端已停止');
      } else {
        const st = await nativeBridge.benchIperf3ServerStart(
          Number(iperfSrvPort) || 5201,
          customIperf3Path.trim() || undefined,
        );
        setIperfSrvStatus(st);
        toast(`本机 iperf3 -s 已启动并监听 :${st.port}`);
      }
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    }
  };

  const downloadCompanionPy = () => {
    const blob = new Blob([NETPULSE_BENCH_PY_SCRIPT], { type: 'text/x-python;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = 'netpulse-bench.py';
    a.click();
    URL.revokeObjectURL(url);
    toast('已导出零依赖服务端脚本 netpulse-bench.py');
  };

  const localIp = overview.sysInfo?.primaryIpv4 || '127.0.0.1';
  const iperfSourceTag = useMemo(() => {
    if (!iperfCheck?.available) return '点击获取/安装';
    if (iperfCheck.source === 'managed') return '托管已就绪';
    if (iperfCheck.source === 'custom') return '自定义路径';
    return '系统已就绪';
  }, [iperfCheck]);

  return (
    <div className="stack">
      <PageHeader
        title="专业双端打流与 iperf3 压测"
        subtitle="内置零依赖多流 TCP (1–16) / UDP 抖动丢包 / 阶梯 NDR 寻优，并支持托管一键下载官方 iperf3 与实时流式压测"
        badge={
          <Pill tone="ok">
            {iperfCheck?.available ? '原生引擎 + iperf3 双引擎就绪' : '原生双端引擎开箱可用'}
          </Pill>
        }
        actions={
          <button type="button" className="btn btn-sm" onClick={() => setIperfModalOpen(true)}>
            <Settings2 size={13} />
            iperf3 引擎管理 ({iperfSourceTag})
          </button>
        }
        back
      />

      <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
        <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8 }}>
          <div className="row-wrap" style={{ gap: 6 }}>
            <button type="button" className={`btn btn-sm${role === 'client' ? ' btn-primary' : ' btn-ghost'}`} onClick={() => setRole('client')}>
              <Gauge size={14} /> 客户端发流压测
            </button>
            <button type="button" className={`btn btn-sm${role === 'ndr' ? ' btn-primary' : ' btn-ghost'}`} onClick={() => setRole('ndr')}>
              <TrendingUp size={14} /> 阶梯 NDR 寻优
            </button>
            <button type="button" className={`btn btn-sm${role === 'server' ? ' btn-primary' : ' btn-ghost'}`} onClick={() => setRole('server')}>
              <Server size={14} /> 本机打流服务端 {srvStatus?.running || iperfSrvStatus?.running ? '(运行中)' : ''}
            </button>
          </div>
          {role === 'client' && (
            <div className="row-wrap" style={{ gap: 6 }}>
              <button
                type="button"
                className={`btn btn-sm${engine === 'native' ? ' btn-primary' : ' btn-ghost'}`}
                onClick={() => {
                  setEngine('native');
                  setPort('5209');
                }}
              >
                NetPulse 原生协议 (内置)
              </button>
              <button
                type="button"
                className={`btn btn-sm${engine === 'iperf3' ? ' btn-primary' : ' btn-ghost'}`}
                title={iperfCheck?.available ? iperfCheck.versionLine ?? 'iperf3 已就绪' : '点击一键下载或配置本机 iperf3'}
                onClick={() => {
                  if (!iperfCheck?.available) {
                    setIperfModalOpen(true);
                    return;
                  }
                  setEngine('iperf3');
                  setPort('5201');
                }}
              >
                {iperfCheck?.available ? 'iperf3 ✓' : 'iperf3 (一键获取)'}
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

            {engine === 'iperf3' && (
              <div className="chip-strip">
                <span className="chip-strip-label">公网测试节点：</span>
                {PUBLIC_IPERF3_NODES.map((n) => (
                  <button
                    key={n.host}
                    type="button"
                    className={`chip mono${host === n.host ? ' active' : ''}`}
                    onClick={() => {
                      setHost(n.host);
                      setPort(String(n.port));
                    }}
                  >
                    {n.region} ({n.host})
                  </button>
                ))}
              </div>
            )}

            {showAdvanced && (
              <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(150px, 1fr))', gap: 10, padding: 10, background: 'var(--surface-2)', borderRadius: 10, border: '1px solid var(--border)' }}>
                <div>
                  <label className="label">UDP 包长 (64–1450 B)</label>
                  <input className="input input-sm mono" type="number" min={64} max={1450} value={udpPacketBytes} onChange={(e) => setUdpPacketBytes(e.target.value)} />
                </div>
                {engine === 'iperf3' && (
                  <>
                    <div>
                      <label className="label">DSCP / TOS (-S, 可选)</label>
                      <input className="input input-sm mono" value={dscp} onChange={(e) => setDscp(e.target.value.replace(/\D/g, '').slice(0, 3))} placeholder="如 184 (EF)" />
                    </div>
                    <div>
                      <label className="label">TCP 窗口 KB (-w, 可选)</label>
                      <input className="input input-sm mono" value={windowKb} onChange={(e) => setWindowKb(e.target.value.replace(/\D/g, '').slice(0, 5))} placeholder="如 512" />
                    </div>
                    <div>
                      <label className="label">TCP MSS (-M, 可选)</label>
                      <input className="input input-sm mono" value={mss} onChange={(e) => setMss(e.target.value.replace(/\D/g, '').slice(0, 4))} placeholder="如 1400" />
                    </div>
                  </>
                )}
              </div>
            )}

            <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8 }}>
              <span style={{ fontSize: 12, color: 'var(--muted)' }}>
                {engine === 'native' ? (
                  <>
                    对端可运行 <code className="mono">netpulse bench server -p {port}</code> 或零依赖脚本 <code className="mono">python3 netpulse-bench.py -p {port}</code>
                  </>
                ) : (
                  <>
                    对端运行 <code className="mono">iperf3 -s -p {port}</code> · 当前二进制：<code className="mono">{iperfCheck?.binaryPath || 'iperf3'}</code>
                  </>
                )}
              </span>
              <div className="row-wrap" style={{ gap: 6 }}>
                <button type="button" className="btn btn-sm btn-ghost" onClick={() => setShowAdvanced((v) => !v)}>
                  <SlidersHorizontal size={13} />
                  {showAdvanced ? '收起高级参数' : '高级参数'}
                </button>
                {running ? (
                  <button type="button" className="btn btn-sm" style={{ background: 'var(--err)', color: '#fff' }} onClick={() => void stopBench()}>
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
        ) : role === 'ndr' ? (
          <>
            <Banner tone="accent">
              <strong>阶梯 NDR（Non-Drop Rate 无丢包最大速率）：</strong>
              基于内置原生 UDP 引擎自动二分探测链路在不超出丢包阈值前提下的真实承载上限（对端需运行本机服务端 / <span className="mono">netpulse bench server</span> / <span className="mono">netpulse-bench.py</span>）。
            </Banner>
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
                <label className="label">下限速率 (Mbps)</label>
                <input className="input input-sm mono" type="number" min={1} max={900} value={ndrMinMbps} onChange={(e) => setNdrMinMbps(e.target.value)} />
              </div>
              <div>
                <label className="label">上限速率 (Mbps)</label>
                <input className="input input-sm mono" type="number" min={5} max={1000} value={ndrMaxMbps} onChange={(e) => setNdrMaxMbps(e.target.value)} />
              </div>
              <div>
                <label className="label">二分步数 (2–10)</label>
                <input className="input input-sm mono" type="number" min={2} max={10} value={ndrStepsCount} onChange={(e) => setNdrStepsCount(e.target.value)} />
              </div>
              <div>
                <label className="label">每步时长 (秒)</label>
                <input className="input input-sm mono" type="number" min={1} max={5} value={ndrStepDur} onChange={(e) => setNdrStepDur(e.target.value)} />
              </div>
              <div>
                <label className="label">允许最大丢包 (%)</label>
                <input className="input input-sm mono" type="number" step="0.1" min={0} max={10} value={ndrMaxLoss} onChange={(e) => setNdrMaxLoss(e.target.value)} />
              </div>
              <div>
                <label className="label">鉴权 Token (可选)</label>
                <input className="input input-sm mono" type="password" value={token} onChange={(e) => setToken(e.target.value)} placeholder="留空免鉴权" />
              </div>
            </div>
            <div className="row-wrap" style={{ justifyContent: 'flex-end', gap: 8 }}>
              {running ? (
                <button type="button" className="btn btn-sm" style={{ background: 'var(--err)', color: '#fff' }} onClick={() => void stopBench()}>
                  <Square size={13} /> 立即中止
                </button>
              ) : (
                <button type="button" className="btn btn-cta btn-sm" onClick={() => void startNdr()}>
                  <TrendingUp size={13} /> 开始阶梯 NDR 寻优
                </button>
              )}
            </div>
          </>
        ) : (
          <div style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
            {/* Native Rust Bench Server */}
            <div style={{ background: 'var(--surface-2)', border: '1px solid var(--border)', borderRadius: 12, padding: 12, display: 'flex', flexDirection: 'column', gap: 10 }}>
              <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
                <strong style={{ fontSize: 13.5 }}>1. NetPulse 内置原生打流服务端（零依赖 · TCP + UDP）</strong>
                <Pill tone={srvStatus?.running ? 'ok' : 'neutral'}>
                  {srvStatus?.running ? `监听中 0.0.0.0:${srvStatus.port}` : '已停止'}
                </Pill>
              </div>
              <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(170px, 1fr))', gap: 10 }}>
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
                    {srvStatus?.running ? '停止原生服务端' : '启动原生服务端'}
                  </button>
                </div>
              </div>
              {srvStatus && (
                <div className="row-wrap" style={{ justifyContent: 'space-between', fontSize: 12 }}>
                  <code className="mono">netpulse bench client {localIp} -p {srvStatus.port} -P 4 -t 10</code>
                  <div className="row-wrap" style={{ gap: 6 }}>
                    <span className="mono" style={{ color: 'var(--muted)' }}>
                      会话 {srvStatus.totalSessions} · RX {fmtBytes(srvStatus.totalBytesRx)} · TX {fmtBytes(srvStatus.totalBytesTx)}
                    </span>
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

            {/* Managed Local iperf3 -s Server */}
            <div style={{ background: 'var(--surface-2)', border: '1px solid var(--border)', borderRadius: 12, padding: 12, display: 'flex', flexDirection: 'column', gap: 10 }}>
              <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
                <strong style={{ fontSize: 13.5 }}>2. 本机 iperf3 服务端 (`iperf3 -s`)</strong>
                <Pill tone={iperfSrvStatus?.running ? 'ok' : 'neutral'}>
                  {iperfSrvStatus?.running ? `运行中 :${iperfSrvStatus.port} (PID ${iperfSrvStatus.pid ?? '-'})` : iperfCheck?.available ? '就绪待机' : '未安装 iperf3'}
                </Pill>
              </div>
              <div className="row-wrap" style={{ gap: 10 }}>
                <div style={{ width: 140 }}>
                  <label className="label">iperf3 端口</label>
                  <input className="input input-sm mono" value={iperfSrvPort} onChange={(e) => setIperfSrvPort(e.target.value)} disabled={iperfSrvStatus?.running} />
                </div>
                <div style={{ display: 'flex', alignItems: 'flex-end', gap: 6 }}>
                  <button type="button" className={`btn btn-sm${iperfSrvStatus?.running ? ' btn-ghost' : ' btn-primary'}`} onClick={() => void toggleIperf3Server()}>
                    {iperfSrvStatus?.running ? <Square size={13} /> : <Play size={13} />}
                    {iperfSrvStatus?.running ? '停止 iperf3 -s' : iperfCheck?.available ? '启动 iperf3 -s' : '获取 iperf3 并启动'}
                  </button>
                  {iperfSrvStatus?.running && (
                    <button
                      type="button"
                      className="btn btn-sm btn-ghost"
                      onClick={async () => {
                        const cmd = `iperf3 -c ${localIp} -p ${iperfSrvStatus.port} -P 4 -t 10`;
                        toast((await copyText(cmd)) ? '已复制对端 iperf3 命令' : '复制失败');
                      }}
                    >
                      <Copy size={12} /> 复制对端命令
                    </button>
                  )}
                </div>
              </div>
            </div>

            {/* Remote Companion Deployment Channels */}
            <div style={{ background: 'var(--surface-2)', border: '1px solid var(--border)', borderRadius: 12, padding: 12, display: 'flex', flexDirection: 'column', gap: 8 }}>
              <strong style={{ fontSize: 13.5 }}>3. 远端 Linux / Windows 服务器快速部署渠道</strong>
              <div style={{ fontSize: 12, color: 'var(--ink-2)' }}>
                对端服务器没有安装 <code className="mono">iperf3</code>？可二选一零门槛拉起对端打流服务：
              </div>
              <div className="row-wrap" style={{ gap: 8 }}>
                <button type="button" className="btn btn-sm btn-primary" onClick={downloadCompanionPy}>
                  <Download size={13} /> 导出零依赖 netpulse-bench.py
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={async () => {
                    toast((await copyText(NETPULSE_BENCH_PY_SCRIPT)) ? '已复制完整 Python 服务端脚本' : '复制失败');
                  }}
                >
                  <Copy size={13} /> 复制 Python 脚本源码
                </button>
                <a href={RELEASES_URL} target="_blank" rel="noreferrer" className="btn btn-sm">
                  <ExternalLink size={13} /> 下载静态 netpulse CLI
                </a>
              </div>
            </div>
          </div>
        )}
      </div>

      {err && <Banner tone="err">{err}</Banner>}

      {/* NDR Results */}
      {role === 'ndr' && (ndrSteps.length > 0 || ndrSummary) && (
        <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
          {ndrSummary && (
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(160px, 1fr))', gap: 10 }}>
              <div style={{ background: 'var(--surface-2)', borderRadius: 10, padding: 10 }}>
                <div className="stat-label">探测无丢包最大速率 (NDR)</div>
                <div className="mono" style={{ fontSize: 22, fontWeight: 800, color: 'var(--ok)' }}>
                  <AnimatedNumber value={ndrSummary.ndrMbps} format={{ minimumFractionDigits: 2, maximumFractionDigits: 2 }} />{' '}
                  <span style={{ fontSize: 12 }}>Mbps</span>
                </div>
              </div>
              <div style={{ background: 'var(--surface-2)', borderRadius: 10, padding: 10 }}>
                <div className="stat-label">丢包合格阈值</div>
                <div className="mono" style={{ fontSize: 18, fontWeight: 700 }}>≤ {ndrSummary.maxLossPctThreshold}%</div>
              </div>
              <div style={{ background: 'var(--surface-2)', borderRadius: 10, padding: 10 }}>
                <div className="stat-label">目标地址</div>
                <div className="mono" style={{ fontSize: 14, fontWeight: 700 }}>{ndrSummary.resolvedIp}:{ndrSummary.port}</div>
              </div>
            </div>
          )}
          <div style={{ overflowX: 'auto' }}>
            <table className="table">
              <thead>
                <tr>
                  <th>步数</th>
                  <th>目标速率</th>
                  <th>实测吞吐</th>
                  <th>UDP 丢包率</th>
                  <th>抖动 (ms)</th>
                  <th>判定</th>
                </tr>
              </thead>
              <tbody>
                {ndrSteps.map((s) => (
                  <tr key={s.step}>
                    <td className="mono">#{s.step}</td>
                    <td className="mono">{s.targetMbps.toFixed(1)} Mbps</td>
                    <td className="mono" style={{ fontWeight: 700 }}>{s.achievedMbps.toFixed(2)} Mbps</td>
                    <td className="mono" style={{ color: s.passed ? 'var(--ok)' : 'var(--err)', fontWeight: 700 }}>{s.lossPct.toFixed(1)}%</td>
                    <td className="mono">{s.jitterMs != null ? s.jitterMs.toFixed(2) : '—'}</td>
                    <td><Pill tone={s.passed ? 'ok' : 'err'} sq>{s.passed ? '✓ 无损通过' : '✕ 超阈降速'}</Pill></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}

      {/* Client Throughput Chart + Summary */}
      {role === 'client' && (intervals.length > 0 || summary) && (
        <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
          {summary && (
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(140px, 1fr))', gap: 10 }}>
              <div style={{ background: 'var(--surface-2)', borderRadius: 10, padding: 10 }}>
                <div className="stat-label">平均吞吐</div>
                <div className="mono" style={{ fontSize: 22, fontWeight: 800, color: 'var(--ok)' }}>
                  <AnimatedNumber value={summary.avgMbps} format={{ minimumFractionDigits: 2, maximumFractionDigits: 2 }} />{' '}
                  <span style={{ fontSize: 12 }}>Mbps</span>
                </div>
              </div>
              <div style={{ background: 'var(--surface-2)', borderRadius: 10, padding: 10 }}>
                <div className="stat-label">峰值吞吐</div>
                <div className="mono" style={{ fontSize: 22, fontWeight: 800 }}>
                  <AnimatedNumber value={summary.peakMbps} format={{ minimumFractionDigits: 2, maximumFractionDigits: 2 }} />{' '}
                  <span style={{ fontSize: 12 }}>Mbps</span>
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

          <div>
            <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 6 }}>
              <span className="stat-label" style={{ margin: 0 }}>逐秒实时吞吐曲线 (Mbps)</span>
              {direction === 'bidir' && (
                <span style={{ fontSize: 11.5, color: 'var(--muted)' }}>实线=总计 · 紫虚线=上行 · 绿虚线=下行</span>
              )}
            </div>
            <BenchSvgChart intervals={intervals} showBidir={direction === 'bidir'} />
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
                  {protocol === 'udp' && <th>丢包 / 抖动</th>}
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
                    {protocol === 'udp' && (
                      <td className="mono">
                        {iv.udpLossPct != null ? `${iv.udpLossPct.toFixed(1)}%` : '—'} / {iv.udpJitterMs != null ? `${iv.udpJitterMs.toFixed(2)}ms` : '—'}
                      </td>
                    )}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}

      {/* Managed iperf3 Download & Configuration Modal */}
      {iperfModalOpen && (
        <div
          style={{
            position: 'fixed',
            inset: 0,
            zIndex: 95,
            background: 'rgba(15, 23, 42, 0.56)',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            padding: 16,
          }}
          onClick={() => !iperfInstalling && setIperfModalOpen(false)}
        >
          <div
            className="card"
            style={{ width: 620, maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: 12 }}
            onClick={(e) => e.stopPropagation()}
          >
            <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
              <div>
                <strong style={{ fontSize: 15 }}>iperf3 引擎托管下载与路径配置</strong>
                <div style={{ fontSize: 12, color: 'var(--muted)' }}>
                  下载至 NetPulse 私有工具目录（不污染系统 PATH），自动执行 SHA-256 完整性校验
                </div>
              </div>
              <button
                type="button"
                className="btn btn-sm btn-ghost"
                disabled={iperfInstalling}
                onClick={() => setIperfModalOpen(false)}
              >
                <X size={14} /> 关闭
              </button>
            </div>

            <div style={{ background: 'var(--surface-2)', border: '1px solid var(--border)', borderRadius: 10, padding: 10, display: 'flex', flexDirection: 'column', gap: 6 }}>
              <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
                <span style={{ fontSize: 12.5, fontWeight: 600 }}>当前检测状态</span>
                {iperfCheck?.available ? (
                  <Pill tone="ok">
                    <CheckCircle2 size={12} /> {iperfSourceTag}
                  </Pill>
                ) : (
                  <Pill tone="warn">未检测到 iperf3</Pill>
                )}
              </div>
              {iperfCheck?.versionLine && (
                <div className="mono" style={{ fontSize: 11.5, color: 'var(--ink-2)' }}>{iperfCheck.versionLine}</div>
              )}
              {iperfCheck?.binaryPath && (
                <div className="mono" style={{ fontSize: 11, color: 'var(--muted)', wordBreak: 'break-all' }}>
                  路径：{iperfCheck.binaryPath}
                </div>
              )}
              {iperfCheck?.toolsDir && (
                <div className="mono" style={{ fontSize: 11, color: 'var(--muted)', wordBreak: 'break-all' }}>
                  托管目录：{iperfCheck.toolsDir}
                </div>
              )}
            </div>

            {iperfErr && <Banner tone="err">{iperfErr}</Banner>}

            {/* Option 1: One-click download */}
            <div style={{ border: '1px solid var(--border)', borderRadius: 10, padding: 12, display: 'flex', flexDirection: 'column', gap: 8 }}>
              <strong style={{ fontSize: 13 }}>方式 1：应用内一键下载官方 iperf3（推荐）</strong>
              <div style={{ fontSize: 12, color: 'var(--ink-2)' }}>
                Windows 自动拉取 <code className="mono">ar51an/iperf3-win-builds</code> 最新 64 位编译包（约 1.2 MB）并核验 GitHub SHA-256 摘要；macOS 自动调用 Homebrew 安装。
              </div>
              <div>
                <label className="label">可选 HTTPS 加速镜像前缀（直连畅通可留空）</label>
                <input
                  className="input input-sm mono"
                  value={iperfMirror}
                  onChange={(e) => setIperfMirror(e.target.value)}
                  placeholder="留空直连 GitHub，或填写 https://your-mirror.example.com/"
                  disabled={iperfInstalling}
                />
              </div>
              {iperfInstalling && iperfProgress && (
                <div style={{ display: 'flex', flexDirection: 'column', gap: 5 }}>
                  <div className="row-wrap" style={{ justifyContent: 'space-between', fontSize: 12 }}>
                    <span>
                      {iperfProgress.stage === 'checksum'
                        ? '正在获取官方发布元数据与 SHA-256…'
                        : iperfProgress.stage === 'verifying'
                          ? '正在校验 SHA-256 与解压…'
                          : `下载中 ${fmtBytes(iperfProgress.downloadedBytes)} / ${iperfProgress.totalBytes > 0 ? fmtBytes(iperfProgress.totalBytes) : '—'}`}
                    </span>
                    <span className="mono">
                      {iperfProgress.percent.toFixed(1)}%{iperfProgress.speedBytesPerSec > 0 ? ` · ${fmtSpeed(iperfProgress.speedBytesPerSec)}` : ''}
                    </span>
                  </div>
                  <div style={{ height: 6, borderRadius: 99, background: 'var(--surface-2)', overflow: 'hidden' }}>
                    <div style={{ height: '100%', width: `${Math.max(6, iperfProgress.percent)}%`, background: 'var(--accent)', transition: 'width 0.15s ease' }} />
                  </div>
                </div>
              )}
              <div className="row-wrap" style={{ gap: 6 }}>
                <button
                  type="button"
                  className="btn btn-cta btn-sm"
                  disabled={iperfInstalling}
                  onClick={() => void handleInstallIperf3()}
                >
                  <Download size={13} />
                  {iperfInstalling ? '正在下载校验…' : iperfCheck?.available ? '重新下载最新版 iperf3' : '一键下载并安装 iperf3'}
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  disabled={iperfInstalling}
                  onClick={async () => {
                    try {
                      const dir = await nativeBridge.benchIperf3OpenDir();
                      toast(`已打开托管目录：${dir}`);
                    } catch (e) {
                      setIperfErr(e instanceof Error ? e.message : String(e));
                    }
                  }}
                >
                  <FolderOpen size={13} /> 打开托管目录（离线拷入）
                </button>
                <button
                  type="button"
                  className="btn btn-sm btn-ghost"
                  disabled={iperfInstalling}
                  onClick={async () => {
                    setIperfErr('');
                    const r = await recheckIperf3();
                    toast(r?.available ? `检测通过：${r.versionLine}` : '仍未检测到 iperf3');
                  }}
                >
                  <RefreshCw size={13} /> 重新检测
                </button>
              </div>
            </div>

            {/* Option 2: Custom path */}
            <div style={{ border: '1px solid var(--border)', borderRadius: 10, padding: 12, display: 'flex', flexDirection: 'column', gap: 8 }}>
              <strong style={{ fontSize: 13 }}>方式 2：指定本机已有 iperf3 路径（离线内网适用）</strong>
              <div className="row" style={{ gap: 6 }}>
                <input
                  className="input input-sm mono flex-1"
                  value={customIperf3Path}
                  onChange={(e) => setCustomIperf3Path(e.target.value)}
                  placeholder="例如 C:\\Tools\\iperf3\\iperf3.exe 或 /usr/local/bin/iperf3"
                />
                <button type="button" className="btn btn-sm btn-primary" onClick={() => void saveCustomIperf3Path()}>
                  验证并保存
                </button>
              </div>
              <div className="row-wrap" style={{ gap: 8, fontSize: 12, color: 'var(--muted)' }}>
                <span>官方下载渠道：</span>
                <a href="https://github.com/ar51an/iperf3-win-builds/releases" target="_blank" rel="noreferrer" style={{ color: 'var(--accent)' }}>
                  iperf3-win-builds (Windows)
                </a>
                <span>·</span>
                <a href="https://iperf.fr/iperf-download.php" target="_blank" rel="noreferrer" style={{ color: 'var(--accent)' }}>
                  iperf.fr 全平台官方页
                </a>
              </div>
            </div>
          </div>
        </div>
      )}
    </div>
  );
};

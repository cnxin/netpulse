import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  BarChart3,
  CheckCircle2,
  ChevronDown,
  ChevronUp,
  Database,
  Download,
  Pause,
  Play,
  RefreshCw,
  SlidersHorizontal,
  Square,
  Trash2,
  TrendingUp,
  Volume2,
  VolumeX,
} from 'lucide-react';
import {
  parseMultiPingTargets,
  playPingCue,
  resolvePingCue,
  speakPingAnnouncement,
  type MultiPingTargetSpec,
  type PingAudioMode,
} from '../utils/audioCue';
import { CLIENT_VERSION, RELEASES_URL } from '../data/tools';
import { useApp } from '../context/AppContext';
import { useTabScope } from '../context/TabScopeContext';
import {
  isTauriNative,
  nativeBridge,
  type MtrHopSnapshot,
  type MtrStreamEvent,
} from '../services/nativeBridge';
import {
  analyzeMtrHealth,
  formatMtrMarkdownReport,
  formatMtrTsv,
} from '../utils/mtrAnalysis';
import {
  checkAgentHealth,
  DEFAULT_AGENT_URL,
  loadAgentConfig,
  runAgentPing,
  runAgentTcping,
  saveAgentConfig,
  type AgentConfig,
  type AgentHealth,
} from '../utils/agent';
import {
  BROWSER_BAD_PORTS,
  browserHttpPing,
  browserWsProbe,
} from '../utils/network';
import {
  computeRttStats,
  formatHostForUrl,
  formatMs,
  isLocalhostName,
  isValidHost,
  maskSensitive,
  parseHostPort,
} from '../utils/format';
import { Banner, CopyButton, LatencyChart, PageHeader, Pill, StatBox } from '../components/ui';
import { STORAGE_ASSETS_KEY } from '../utils/terminalHelpers';
import { AnimatedNumber } from '../components/AnimatedNumber';
import { Tooltip } from '../components/Tooltip';
import { SubTabRail, type SubTabItem } from '../components/SubTabRail';
import { useLiveTablePause } from '../hooks/useLiveTablePause';

type ExecMode = 'native' | 'browser' | 'agent' | 'cli';
type ProbeKind = 'ping' | 'tcping' | 'multiping' | 'traceroute';
type BrowserProto = 'https' | 'http' | 'wss' | 'ws';

interface MultiPingRow {
  spec: MultiPingTargetSpec;
  sent: number;
  okCount: number;
  lastOk: boolean | null;
  lastRttMs: number | null;
  minMs: number | null;
  maxMs: number | null;
  avgMs: number | null;
  lastTime: string;
  lastNote: string;
  recentRtts: Array<number | null>;
}

interface SampleRow {
  seq: number;
  time: string;
  target: string;
  resolvedIp: string | null;
  ok: boolean;
  label: string;
  rttMs: number | null;
  ttl: number | null;
  note: string;
}

interface MtrMeta {
  host: string;
  targetIp: string | null;
  engine: string | null;
  isIpv6: boolean;
  continuous: boolean;
  round: number;
  totalRounds: number | null;
  elapsedMs: number | null;
  reached: boolean;
  cancelled: boolean;
}

const PRESET_PORTS = [443, 80, 8443, 8080, 22, 3306, 6379];

const HopSparkline: React.FC<{ values: Array<number | null>; maxMs: number }> = ({ values, maxMs }) => {
  if (values.length === 0) return <span style={{ color: 'var(--muted)' }}>—</span>;
  const w = 78;
  const h = 20;
  const step = w / Math.max(values.length, 1);
  const ceil = Math.max(20, maxMs);
  return (
    <svg width={w} height={h} viewBox={`0 0 ${w} ${h}`} style={{ display: 'block', overflow: 'visible' }} aria-hidden="true">
      {values.map((v, i) => {
        const x = i * step + 0.6;
        const bw = Math.max(1.8, step - 1.2);
        if (v == null) {
          return <rect key={i} x={x} y={h - 4} width={bw} height={4} rx={1} fill="var(--err)" opacity={0.85} />;
        }
        const bh = Math.max(3, Math.min(h, (v / ceil) * h));
        const color = v >= 150 ? 'var(--warn)' : 'var(--accent)';
        return <rect key={i} x={x} y={h - bh} width={bw} height={bh} rx={1} fill={color} opacity={0.88} />;
      })}
    </svg>
  );
};

const MULTI_SERIES_COLORS = ['#2563eb', '#10b981', '#f59e0b', '#ec4899', '#8b5cf6', '#06b6d4'];

function exportSvgChart(
  svgEl: SVGSVGElement | null,
  filenameBase: string,
  format: 'svg' | 'png',
  onDone?: (msg: string) => void,
) {
  if (!svgEl) return;
  const rootStyle = getComputedStyle(document.documentElement);
  const bg = rootStyle.getPropertyValue('--surface').trim() || '#ffffff';
  const clone = svgEl.cloneNode(true) as SVGSVGElement;
  clone.setAttribute('xmlns', 'http://www.w3.org/2000/svg');
  const vb = svgEl.getAttribute('viewBox') || '0 0 640 160';
  const [, , vbW, vbH] = vb.split(/\s+/).map(Number);
  const width = vbW || 640;
  const height = vbH || 160;
  clone.setAttribute('width', String(width));
  clone.setAttribute('height', String(height));

  let serialized = new XMLSerializer().serializeToString(clone);
  // Resolve CSS var(--token) references so exported SVG/PNG renders identically outside the app
  serialized = serialized.replace(/var\((--[a-zA-Z0-9_-]+)(?:,\s*([^)]+))?\)/g, (_m, varName: string, fb?: string) => {
    const val = rootStyle.getPropertyValue(varName).trim();
    return val || fb?.trim() || '#64748b';
  });

  if (format === 'svg') {
    const withBg = serialized.replace(
      /(<svg[^>]*>)/,
      `$1<rect width="100%" height="100%" fill="${bg}" />`,
    );
    const blob = new Blob([withBg], { type: 'image/svg+xml;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `${filenameBase}.svg`;
    a.click();
    window.setTimeout(() => URL.revokeObjectURL(url), 1000);
    onDone?.(`已导出 ${filenameBase}.svg`);
    return;
  }

  const withBg = serialized.replace(
    /(<svg[^>]*>)/,
    `$1<rect width="100%" height="100%" fill="${bg}" />`,
  );
  const img = new Image();
  const svgBlob = new Blob([withBg], { type: 'image/svg+xml;charset=utf-8' });
  const svgUrl = URL.createObjectURL(svgBlob);
  img.onload = () => {
    const scale = 2;
    const canvas = document.createElement('canvas');
    canvas.width = Math.round(width * scale);
    canvas.height = Math.round(height * scale);
    const ctx = canvas.getContext('2d');
    if (ctx) {
      ctx.fillStyle = bg;
      ctx.fillRect(0, 0, canvas.width, canvas.height);
      ctx.scale(scale, scale);
      ctx.drawImage(img, 0, 0, width, height);
      canvas.toBlob((pngBlob) => {
        if (!pngBlob) return;
        const pUrl = URL.createObjectURL(pngBlob);
        const a = document.createElement('a');
        a.href = pUrl;
        a.download = `${filenameBase}.png`;
        a.click();
        window.setTimeout(() => URL.revokeObjectURL(pUrl), 1000);
        onDone?.(`已导出 ${filenameBase}.png`);
      }, 'image/png');
    }
    URL.revokeObjectURL(svgUrl);
  };
  img.src = svgUrl;
}

const MultiLatencyChart: React.FC<{ rows: MultiPingRow[]; onExported?: (msg: string) => void }> = ({ rows, onExported }) => {
  const svgRef = useRef<SVGSVGElement | null>(null);
  const series = rows.filter((r) => r.recentRtts.length > 0).slice(0, 6);
  if (series.length === 0) return null;
  const maxLen = Math.max(2, ...series.map((s) => s.recentRtts.length));
  const allVals = series.flatMap((s) => s.recentRtts.filter((v): v is number => v !== null));
  const ceilMs = Math.max(20, Math.ceil((allVals.length > 0 ? Math.max(...allVals) : 50) * 1.15));
  const w = 640;
  const h = 152;
  const padL = 44;
  const padR = 14;
  const padT = 12;
  const padB = 22;
  const plotW = w - padL - padR;
  const plotH = h - padT - padB;
  const xFor = (idx: number, len: number) =>
    len <= 1 ? padL + plotW : padL + (idx / Math.max(1, maxLen - 1)) * plotW;
  const yFor = (ms: number) => padT + plotH - Math.min(1, Math.max(0, ms / ceilMs)) * plotH;
  const yTicks = [0, 0.5, 1];

  return (
    <div className="card">
      <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 8 }}>
        <strong style={{ fontSize: 13.5 }}>多目标同屏延迟叠加对比（最近 16 轮，最多显示前 6 台）</strong>
        <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
          <div className="row-wrap" style={{ gap: 10, fontSize: 11.5 }}>
            {series.map((s, si) => (
              <span key={s.spec.id} className="row mono" style={{ gap: 5 }}>
                <span
                  style={{
                    width: 9,
                    height: 9,
                    borderRadius: 99,
                    background: MULTI_SERIES_COLORS[si % MULTI_SERIES_COLORS.length],
                    display: 'inline-block',
                  }}
                />
                <span>{s.spec.label || s.spec.id}</span>
                <span style={{ color: 'var(--muted)' }}>
                  {s.lastOk ? `${formatMs(s.lastRttMs)}ms` : s.lastOk === false ? '超时' : '—'}
                </span>
              </span>
            ))}
          </div>
          <div className="row" style={{ gap: 4 }}>
            <button
              type="button"
              className="btn btn-sm"
              onClick={() => exportSvgChart(svgRef.current, 'netpulse-multiping-chart', 'png', onExported)}
            >
              <Download size={12} /> PNG
            </button>
            <button
              type="button"
              className="btn btn-sm"
              onClick={() => exportSvgChart(svgRef.current, 'netpulse-multiping-chart', 'svg', onExported)}
            >
              SVG
            </button>
          </div>
        </div>
      </div>
      <svg
        ref={svgRef}
        viewBox={`0 0 ${w} ${h}`}
        style={{ width: '100%', height: 156, display: 'block' }}
        role="img"
        aria-label="多目标延迟叠加曲线图"
      >
        {yTicks.map((ratio) => {
          const val = Math.round(ceilMs * (1 - ratio));
          const y = padT + plotH * ratio;
          return (
            <g key={ratio}>
              <line
                x1={padL}
                y1={y}
                x2={w - padR}
                y2={y}
                stroke="var(--border)"
                strokeDasharray={ratio === 1 ? undefined : '3 3'}
              />
              <text
                x={padL - 6}
                y={y + 3.5}
                textAnchor="end"
                fontSize="10"
                fill="var(--muted)"
                fontFamily="var(--font-mono)"
              >
                {val}ms
              </text>
            </g>
          );
        })}

        {series.map((s, si) => {
          const color = MULTI_SERIES_COLORS[si % MULTI_SERIES_COLORS.length];
          const segments: string[] = [];
          let curSeg: string[] = [];
          const failDots: Array<{ x: number; y: number }> = [];
          const offset = maxLen - s.recentRtts.length;
          s.recentRtts.forEach((v, i) => {
            const x = xFor(offset + i, maxLen);
            if (v === null) {
              if (curSeg.length > 0) {
                segments.push(curSeg.join(' '));
                curSeg = [];
              }
              failDots.push({ x, y: padT + plotH - 2 });
            } else {
              curSeg.push(`${x.toFixed(1)},${yFor(v).toFixed(1)}`);
            }
          });
          if (curSeg.length > 0) segments.push(curSeg.join(' '));
          return (
            <g key={s.spec.id}>
              {segments.map((pts, pi) => (
                <polyline
                  key={pi}
                  fill="none"
                  stroke={color}
                  strokeWidth={2}
                  strokeLinejoin="round"
                  strokeLinecap="round"
                  points={pts}
                />
              ))}
              {s.recentRtts.map((v, i) =>
                v !== null ? (
                  <circle
                    key={`ok-${i}`}
                    cx={xFor(offset + i, maxLen)}
                    cy={yFor(v)}
                    r={2.4}
                    fill={color}
                  />
                ) : null,
              )}
              {failDots.map((d, di) => (
                <circle key={`err-${di}`} cx={d.x} cy={d.y} r={3} fill="var(--err)" />
              ))}
            </g>
          );
        })}
      </svg>
    </div>
  );
};

export const ProbePage: React.FC = () => {
  const { route, privacy, setTabActivity, toast } = useApp();
  const tabScope = useTabScope();
  const setTabActivityStable = tabScope?.setActivity;
  const reportTabActivityRef = useRef((act: Parameters<typeof setTabActivity>[1]) => {
    if (setTabActivityStable) setTabActivityStable(act);
    else setTabActivity('/probe', act);
  });
  reportTabActivityRef.current = (act) => {
    if (setTabActivityStable) setTabActivityStable(act);
    else setTabActivity('/probe', act);
  };
  const isNative = isTauriNative();
  const [execMode, setExecMode] = useState<ExecMode>(() => (isNative ? 'native' : 'browser'));
  const [engineMenuOpen, setEngineMenuOpen] = useState(false);
  const [kind, setKind] = useState<ProbeKind>('ping');
  const [target, setTarget] = useState(() => (isNative ? '223.5.5.5' : 'https://www.baidu.com'));
  const [port, setPort] = useState('443');
  const [browserProto, setBrowserProto] = useState<BrowserProto>('https');
  const [count, setCount] = useState<number>(6); // 0 = continuous
  const [intervalMs, setIntervalMs] = useState<number>(1000);
  const [timeoutMs, setTimeoutMs] = useState<number>(1500);
  const [pingPayloadBytes, setPingPayloadBytes] = useState<number | ''>('');
  const [pingTtl, setPingTtl] = useState<number | ''>('');
  const [traceMaxHops, setTraceMaxHops] = useState<number>(20);
  const [mtrContinuous, setMtrContinuous] = useState<boolean>(true);
  const [mtrPayloadBytes, setMtrPayloadBytes] = useState<number>(56);
  const [mtrLookupGeo, setMtrLookupGeo] = useState<boolean>(true);
  const [mtrLookupRdns, setMtrLookupRdns] = useState<boolean>(false);
  const [mtrPreferIpv6, setMtrPreferIpv6] = useState<boolean>(false);
  const [selectedHopNum, setSelectedHopNum] = useState<number | null>(null);
  const [bustCache, setBustCache] = useState<boolean>(true);
  const [showParams, setShowParams] = useState(false);
  const [running, setRunning] = useState(false);

  const [samples, setSamples] = useState<SampleRow[]>([]);
  const [chartVariant, setChartVariant] = useState<'line' | 'bar'>('line');
  const singleChartWrapRef = useRef<HTMLDivElement | null>(null);
  const [audioMode, setAudioMode] = useState<PingAudioMode>('off');
  const audioModeRef = useRef<PingAudioMode>('off');
  audioModeRef.current = audioMode;
  const [voiceTts, setVoiceTts] = useState(false);
  const voiceTtsRef = useRef(false);
  voiceTtsRef.current = voiceTts;
  const prevSingleOkRef = useRef<boolean | null>(null);

  // Qianyue-style Multi-Ping traffic-light state
  const [multiInput, setMultiInput] = useState(
    '223.5.5.5 # 阿里 DNS\n119.29.29.29 # 腾讯 DNS\n1.1.1.1 # Cloudflare\n114.114.114.114 # 114 DNS\ngithub.com:443 # GitHub HTTPS',
  );
  const [multiRows, setMultiRows] = useState<MultiPingRow[]>([]);
  const [multiRound, setMultiRound] = useState(0);
  const [multiFilter, setMultiFilter] = useState<'all' | 'down' | 'ok'>('all');

  // Live concurrent MTR / Fast Trace state
  const [mtrHops, setMtrHops] = useState<MtrHopSnapshot[]>([]);
  const [displayedMtrHops, setDisplayedMtrHops] = useState<MtrHopSnapshot[]>([]);
  const mtrPause = useLiveTablePause();
  const [mtrMeta, setMtrMeta] = useState<MtrMeta | null>(null);
  const [traceError, setTraceError] = useState<string | null>(null);

  useEffect(() => {
    if (!running || !mtrPause.paused) {
      setDisplayedMtrHops(mtrHops);
    }
  }, [mtrHops, running, mtrPause.paused]);

  const [agentCfg, setAgentCfg] = useState<AgentConfig>(() => loadAgentConfig());
  const [agentHealth, setAgentHealth] = useState<AgentHealth | null>(null);
  const [agentStatusMsg, setAgentStatusMsg] = useState<string | null>(null);
  const [agentChecking, setAgentChecking] = useState(false);
  const [showGuide, setShowGuide] = useState(true);

  const stopRef = useRef(false);
  const timerRef = useRef<number | null>(null);
  const menuWrapRef = useRef<HTMLDivElement | null>(null);

  useEffect(() => {
    if (route.query) {
      setTarget(route.query);
    }
  }, [route.query]);

  useEffect(() => {
    const onDocClick = (e: MouseEvent) => {
      if (menuWrapRef.current && !menuWrapRef.current.contains(e.target as Node)) {
        setEngineMenuOpen(false);
      }
    };
    document.addEventListener('mousedown', onDocClick);
    return () => document.removeEventListener('mousedown', onDocClick);
  }, []);

  useEffect(() => {
    return () => {
      stopRef.current = true;
      if (timerRef.current) window.clearTimeout(timerRef.current);
      if (isNative) {
        void nativeBridge.mtrCancel().catch(() => {});
        void nativeBridge.tracerouteCancel().catch(() => {});
      }
      reportTabActivityRef.current(null);
    };
  }, [isNative]);

  // Publish live activity to Workspace Tab while Ping / TCPing / MTR runs in background
  useEffect(() => {
    if (!running) {
      reportTabActivityRef.current(null);
      return;
    }
    const label =
      kind === 'traceroute'
        ? `MTR #${mtrMeta?.round ?? 1}`
        : kind === 'multiping'
          ? `多Ping #${multiRound || 1}`
          : kind === 'tcping'
            ? 'TCPing'
            : 'Ping';
    reportTabActivityRef.current({ active: true, label, tone: 'accent' });
  }, [running, kind, mtrMeta?.round, multiRound]);

  const parsed = useMemo(() => parseHostPort(target), [target]);
  const effectivePort = useMemo(() => {
    const n = Number(port);
    if (Number.isInteger(n) && n >= 1 && n <= 65535) return n;
    return parsed.port ?? (browserProto === 'http' || browserProto === 'ws' ? 80 : 443);
  }, [port, parsed.port, browserProto]);

  const pageIsHttps = typeof window !== 'undefined' && window.location.protocol === 'https:';
  const badPortWarning = execMode === 'browser' && kind === 'tcping' && BROWSER_BAD_PORTS.has(effectivePort);
  const mixedContentWarning = useMemo(() => {
    if (execMode !== 'browser' || !pageIsHttps || !parsed.host || isLocalhostName(parsed.host)) return false;
    if (kind === 'ping') {
      const proto = parsed.protocol ?? browserProto;
      return proto === 'http';
    }
    return browserProto === 'http' || browserProto === 'ws';
  }, [execMode, pageIsHttps, parsed, kind, browserProto]);

  const stats = useMemo(() => computeRttStats(samples), [samples]);

  const updateAgent = (patch: Partial<AgentConfig>) => {
    setAgentCfg((prev) => {
      const next = { ...prev, ...patch };
      saveAgentConfig(next);
      return next;
    });
  };

  const verifyAgent = async () => {
    setAgentChecking(true);
    setAgentStatusMsg(null);
    try {
      const h = await checkAgentHealth(agentCfg);
      setAgentHealth(h);
      setAgentStatusMsg(`已连接本机伴侣 v${h.version}（${h.platform}/${h.arch}）`);
      setShowGuide(false);
    } catch (err) {
      setAgentHealth(null);
      setAgentStatusMsg(err instanceof Error ? err.message : String(err));
    } finally {
      setAgentChecking(false);
    }
  };

  const stop = () => {
    stopRef.current = true;
    if (timerRef.current) {
      window.clearTimeout(timerRef.current);
      timerRef.current = null;
    }
    if (execMode === 'native' && kind === 'traceroute') {
      void nativeBridge.mtrCancel().catch(() => {});
    }
    setRunning(false);
  };

  const sleep = (ms: number) =>
    new Promise<void>((resolve) => {
      timerRef.current = window.setTimeout(resolve, ms);
    });

  const buildBrowserUrl = (): string => {
    const h = formatHostForUrl(parsed.host);
    if (kind === 'ping') {
      const proto = parsed.protocol === 'http' || parsed.protocol === 'https' ? parsed.protocol : 'https';
      const pPart = parsed.port ? `:${parsed.port}` : '';
      const pathPart = parsed.path || '/';
      return `${proto}://${h}${pPart}${pathPart}`;
    }
    const defaultPort = browserProto === 'http' || browserProto === 'ws' ? 80 : 443;
    const pPart = effectivePort === defaultPort ? '' : `:${effectivePort}`;
    return `${browserProto}://${h}${pPart}/`;
  };

  const importAssetsToMultiPing = () => {
    try {
      const raw = localStorage.getItem(STORAGE_ASSETS_KEY);
      if (!raw) {
        toast('设备资产台账暂无记录，请先在「设备资产台账」中添加设备');
        return;
      }
      const list = JSON.parse(raw) as Array<{ name?: string; ip?: string; mgmtPort?: number }>;
      const valid = list.filter((a) => a && typeof a.ip === 'string' && a.ip.trim() && a.ip.trim() !== '0.0.0.0');
      if (valid.length === 0) {
        toast('设备资产台账中未找到有效 IP 地址');
        return;
      }
      const lines = valid.slice(0, 64).map((a) => {
        const ip = a.ip!.trim();
        const label = a.name?.trim();
        return label ? `${ip} # ${label}` : ip;
      });
      setMultiInput(lines.join('\n'));
      toast(`已从设备资产台账导入 ${lines.length} 台主机`);
    } catch {
      toast('读取设备资产台账失败');
    }
  };

  const startMultiPing = async () => {
    const specs = parseMultiPingTargets(multiInput);
    if (specs.length === 0) return;
    if (execMode === 'agent' && !agentCfg.token.trim()) {
      setAgentStatusMsg('请先启动本机伴侣脚本并粘贴终端输出的 Token');
      setShowGuide(true);
      return;
    }

    stopRef.current = false;
    setRunning(true);
    setMultiRound(0);

    const stateMap = new Map<string, MultiPingRow>();
    const prevOkMap = new Map<string, boolean | null>();
    for (const spec of specs) {
      stateMap.set(spec.id, {
        spec,
        sent: 0,
        okCount: 0,
        lastOk: null,
        lastRttMs: null,
        minMs: null,
        maxMs: null,
        avgMs: null,
        lastTime: '—',
        lastNote: '等待首轮探测…',
        recentRtts: [],
      });
      prevOkMap.set(spec.id, null);
    }
    setMultiRows(Array.from(stateMap.values()));

    const probeOne = async (spec: MultiPingTargetSpec): Promise<{ ok: boolean; rttMs: number | null; note: string }> => {
      try {
        if (execMode === 'native') {
          if (spec.port !== null) {
            const r = await nativeBridge.tcping(spec.host, spec.port, timeoutMs);
            return { ok: r.ok, rttMs: r.ok ? r.rttMs : null, note: r.ok ? `TCP:${spec.port} 开放` : r.message || r.status };
          }
          const r = await nativeBridge.ping(
            spec.host,
            timeoutMs,
            pingPayloadBytes === '' ? undefined : pingPayloadBytes,
            pingTtl === '' ? undefined : pingTtl,
          );
          return {
            ok: r.ok,
            rttMs: r.ok ? r.rttMs : null,
            note: r.ok ? (r.ttl ? `TTL=${r.ttl}` : 'ICMP 回复') : r.message || r.status,
          };
        }
        if (execMode === 'agent') {
          if (spec.port !== null) {
            const r = await runAgentTcping(agentCfg, spec.host, spec.port, timeoutMs);
            return { ok: r.ok, rttMs: r.ok ? r.rttMs : null, note: r.ok ? `TCP:${spec.port} 开放` : r.message || r.status };
          }
          const r = await runAgentPing(agentCfg, spec.host, timeoutMs);
          return { ok: r.ok, rttMs: r.ok ? r.rttMs : null, note: r.ok ? 'ICMP 回复' : r.message || r.status };
        }
        const url = `https://${formatHostForUrl(spec.host)}${spec.port && spec.port !== 443 ? `:${spec.port}` : ''}/`;
        const r = await browserHttpPing(url, timeoutMs, true);
        return { ok: r.ok, rttMs: r.ok ? r.rttMs : null, note: r.message };
      } catch (e) {
        return { ok: false, rttMs: null, note: e instanceof Error ? e.message : String(e) };
      }
    };

    const maxRounds = count === 0 ? Number.POSITIVE_INFINITY : Math.max(1, count);
    const concurrency = 8;

    for (let round = 1; round <= maxRounds; round++) {
      if (stopRef.current) break;
      const tStart = performance.now();
      setMultiRound(round);

      let cursor = 0;
      let transitionCue: 'down' | 'recover' | null = null;
      let transitionLabel = '';
      let anyFail = false;

      const worker = async () => {
        while (!stopRef.current) {
          const idx = cursor++;
          if (idx >= specs.length) break;
          const spec = specs[idx];
          const res = await probeOne(spec);
          if (stopRef.current) break;

          const row = stateMap.get(spec.id)!;
          const prevOk = prevOkMap.get(spec.id) ?? null;
          if (prevOk !== null && prevOk !== res.ok) {
            transitionCue = res.ok ? (transitionCue === 'down' ? 'down' : 'recover') : 'down';
            transitionLabel = spec.label || spec.host;
          } else if (prevOk === null && !res.ok) {
            transitionCue = 'down';
            transitionLabel = spec.label || spec.host;
          }
          if (!res.ok) anyFail = true;
          prevOkMap.set(spec.id, res.ok);

          const sent = row.sent + 1;
          const okCount = row.okCount + (res.ok ? 1 : 0);
          let minMs = row.minMs;
          let maxMs = row.maxMs;
          let avgMs = row.avgMs;
          if (res.ok && res.rttMs !== null) {
            minMs = minMs === null ? res.rttMs : Math.min(minMs, res.rttMs);
            maxMs = maxMs === null ? res.rttMs : Math.max(maxMs, res.rttMs);
            avgMs = avgMs === null ? res.rttMs : ((avgMs * (okCount - 1)) + res.rttMs) / okCount;
          }
          stateMap.set(spec.id, {
            ...row,
            sent,
            okCount,
            lastOk: res.ok,
            lastRttMs: res.rttMs,
            minMs,
            maxMs,
            avgMs,
            lastTime: new Date().toLocaleTimeString('zh-CN', { hour12: false }),
            lastNote: res.note,
            recentRtts: [...row.recentRtts.slice(-15), res.ok ? res.rttMs : null],
          });
          setMultiRows(Array.from(stateMap.values()));
        }
      };

      await Promise.all(Array.from({ length: Math.min(concurrency, specs.length) }, () => worker()));
      if (stopRef.current) break;

      if (audioModeRef.current !== 'off') {
        if (transitionCue) {
          playPingCue(transitionCue);
        } else if (audioModeRef.current === 'all') {
          playPingCue(anyFail ? 'fail' : 'ok');
        }
      }
      if (voiceTtsRef.current && transitionCue && transitionLabel) {
        speakPingAnnouncement(transitionCue === 'down' ? `${transitionLabel} 已断开` : `${transitionLabel} 已恢复`);
      }

      if (round < maxRounds) {
        const spent = performance.now() - tStart;
        const wait = Math.max(200, intervalMs - spent);
        await sleep(wait);
      }
    }

    setRunning(false);
  };

  const start = async () => {
    if (kind === 'multiping') {
      await startMultiPing();
      return;
    }
    if (!parsed.host || !isValidHost(parsed.host)) {
      if (kind === 'traceroute') {
        setTraceError('请输入有效的域名或 IP（例如 223.5.5.5 或 github.com）');
      } else {
        setSamples([
          {
            seq: 1,
            time: new Date().toLocaleTimeString(),
            target: target || '—',
            resolvedIp: null,
            ok: false,
            label: '参数错误',
            rttMs: null,
            ttl: null,
            note: '请输入有效的域名、IP 或 URL（例如 223.5.5.5 或 example.com）',
          },
        ]);
      }
      return;
    }
    if (badPortWarning) return;
    if (execMode === 'agent' && !agentCfg.token.trim()) {
      setAgentStatusMsg('请先启动本机伴侣脚本并粘贴终端输出的 Token');
      setShowGuide(true);
      return;
    }

    stopRef.current = false;
    setRunning(true);
    setTraceError(null);

    // True Concurrent Real-Time MTR / Fast Traceroute via Tauri v2 Channel
    if (execMode === 'native' && kind === 'traceroute') {
      setMtrHops([]);
      setSelectedHopNum(null);
      setMtrMeta({
        host: parsed.host,
        targetIp: null,
        engine: null,
        isIpv6: mtrPreferIpv6,
        continuous: mtrContinuous,
        round: 0,
        totalRounds: mtrContinuous ? null : 3,
        elapsedMs: null,
        reached: false,
        cancelled: false,
      });

      const handleMtrEvent = (ev: MtrStreamEvent) => {
        if (ev.event === 'started') {
          setMtrMeta((prev) => ({
            host: ev.data.host,
            targetIp: ev.data.targetIp,
            engine: ev.data.engine,
            isIpv6: ev.data.isIpv6,
            continuous: ev.data.continuous,
            round: prev?.round ?? 0,
            totalRounds: ev.data.continuous ? null : 3,
            elapsedMs: prev?.elapsedMs ?? null,
            reached: false,
            cancelled: false,
          }));
        } else if (ev.event === 'round') {
          setMtrHops(ev.data.hops);
          setMtrMeta((prev) => ({
            host: prev?.host ?? parsed.host,
            targetIp: prev?.targetIp ?? null,
            engine: prev?.engine ?? null,
            isIpv6: prev?.isIpv6 ?? mtrPreferIpv6,
            continuous: prev?.continuous ?? mtrContinuous,
            round: ev.data.round,
            totalRounds: ev.data.totalRounds,
            elapsedMs: ev.data.elapsedMs,
            reached: ev.data.reached,
            cancelled: false,
          }));
        } else if (ev.event === 'done') {
          setMtrHops(ev.data.hops);
          setMtrMeta((prev) => ({
            host: ev.data.host,
            targetIp: ev.data.targetIp,
            engine: prev?.engine ?? null,
            isIpv6: prev?.isIpv6 ?? mtrPreferIpv6,
            continuous: prev?.continuous ?? mtrContinuous,
            round: ev.data.rounds,
            totalRounds: prev?.totalRounds ?? null,
            elapsedMs: ev.data.elapsedMs,
            reached: ev.data.reached,
            cancelled: ev.data.cancelled,
          }));
        }
      };

      try {
        const finalRes = await nativeBridge.mtrStream(
          {
            host: parsed.host,
            maxHops: traceMaxHops,
            intervalMs,
            timeoutMs: Math.min(timeoutMs, 3500),
            payloadBytes: mtrPayloadBytes,
            rounds: mtrContinuous ? 0 : 3,
            preferIpv6: mtrPreferIpv6,
            lookupGeo: mtrLookupGeo,
            lookupRdns: mtrLookupRdns,
          },
          handleMtrEvent,
        );
        setMtrHops(finalRes.hops);
        setMtrMeta((prev) => ({
          host: finalRes.host,
          targetIp: finalRes.targetIp,
          engine: finalRes.engine,
          isIpv6: prev?.isIpv6 ?? mtrPreferIpv6,
          continuous: prev?.continuous ?? mtrContinuous,
          round: finalRes.rounds,
          totalRounds: prev?.totalRounds ?? null,
          elapsedMs: finalRes.elapsedMs,
          reached: finalRes.reached,
          cancelled: finalRes.cancelled,
        }));
      } catch (err) {
        if (!stopRef.current) {
          setTraceError(err instanceof Error ? err.message : String(err));
        }
      } finally {
        setRunning(false);
      }
      return;
    }

    setSamples([]);
    prevSingleOkRef.current = null;

    const maxSeq = count === 0 ? Number.POSITIVE_INFINITY : count;
    for (let seq = 1; seq <= maxSeq; seq++) {
      if (stopRef.current) break;
      const tStart = performance.now();
      const timeStr = new Date().toLocaleTimeString('zh-CN', { hour12: false });
      let row: SampleRow;

      if (execMode === 'native') {
        try {
          if (kind === 'ping') {
            const res = await nativeBridge.ping(
              parsed.host,
              timeoutMs,
              pingPayloadBytes === '' ? undefined : pingPayloadBytes,
              pingTtl === '' ? undefined : pingTtl,
            );
            row = {
              seq,
              time: timeStr,
              target: parsed.host,
              resolvedIp: res.ip,
              ok: res.ok,
              label: res.ok ? 'ICMP 回复' : res.status === 'timeout' ? '超时' : res.status === 'unreachable' ? '不可达' : '失败',
              rttMs: res.rttMs,
              ttl: res.ttl,
              note: res.ok ? (res.ttl ? `TTL=${res.ttl}` : '正常回复') : res.message || '请求失败',
            };
          } else {
            const res = await nativeBridge.tcping(parsed.host, effectivePort, timeoutMs);
            row = {
              seq,
              time: timeStr,
              target: `${parsed.host}:${effectivePort}`,
              resolvedIp: res.ip,
              ok: res.ok,
              label: res.ok ? '端口开放' : res.status === 'refused' ? '拒绝连接' : res.status === 'timeout' ? '超时' : '失败',
              rttMs: res.ok ? res.rttMs : null,
              ttl: null,
              note: res.ok ? 'TCP 三次握手成功' : res.message || '连接失败',
            };
          }
        } catch (err) {
          row = {
            seq,
            time: timeStr,
            target: parsed.host,
            resolvedIp: null,
            ok: false,
            label: '引擎异常',
            rttMs: null,
            ttl: null,
            note: err instanceof Error ? err.message : String(err),
          };
        }
      } else if (execMode === 'browser') {
        const url = buildBrowserUrl();
        const isWs = kind === 'tcping' && (browserProto === 'ws' || browserProto === 'wss');
        const res = isWs ? await browserWsProbe(url, timeoutMs) : await browserHttpPing(url, timeoutMs, bustCache);
        const coldHint = seq === 1 && res.ok ? ' · 首包含握手' : '';
        row = {
          seq,
          time: timeStr,
          target: url,
          resolvedIp: null,
          ok: res.ok,
          label: res.ok ? (isWs ? 'WS 连通' : '可达') : res.status === 'timeout' ? '超时' : '失败',
          rttMs: res.ok ? res.rttMs : null,
          ttl: null,
          note: `${res.message}${coldHint}`,
        };
      } else {
        try {
          if (kind === 'ping') {
            const res = await runAgentPing(agentCfg, parsed.host, timeoutMs);
            row = {
              seq,
              time: timeStr,
              target: parsed.host,
              resolvedIp: res.ip,
              ok: res.ok,
              label: res.ok ? 'ICMP 回复' : res.status === 'timeout' ? '超时' : res.status === 'unreachable' ? '不可达' : '失败',
              rttMs: res.rttMs,
              ttl: res.ttl,
              note: res.ok ? (res.ttl ? `TTL=${res.ttl}` : '正常回复') : res.message || '请求失败',
            };
          } else {
            const res = await runAgentTcping(agentCfg, parsed.host, effectivePort, timeoutMs);
            row = {
              seq,
              time: timeStr,
              target: `${parsed.host}:${effectivePort}`,
              resolvedIp: res.ip,
              ok: res.ok,
              label: res.ok ? '端口开放' : res.status === 'refused' ? '拒绝连接' : res.status === 'timeout' ? '超时' : '失败',
              rttMs: res.ok ? res.rttMs : null,
              ttl: null,
              note: res.ok ? 'TCP 三次握手成功' : res.message || '连接失败',
            };
          }
        } catch (err) {
          row = {
            seq,
            time: timeStr,
            target: parsed.host,
            resolvedIp: null,
            ok: false,
            label: '伴侣异常',
            rttMs: null,
            ttl: null,
            note: err instanceof Error ? err.message : String(err),
          };
          setSamples((prev) => [...prev, row]);
          setAgentHealth(null);
          setAgentStatusMsg(row.note);
          break;
        }
      }

      if (stopRef.current) break;
      const prevOk = prevSingleOkRef.current;
      const cue = resolvePingCue(audioModeRef.current, prevOk, row.ok);
      prevSingleOkRef.current = row.ok;
      if (cue) playPingCue(cue);
      if (voiceTtsRef.current && prevOk !== null && prevOk !== row.ok) {
        speakPingAnnouncement(row.ok ? `${parsed.host} 已恢复` : `${parsed.host} 已断开`);
      }
      setSamples((prev) => [...prev.slice(-199), row]);

      if (seq < maxSeq) {
        const spent = performance.now() - tStart;
        const wait = Math.max(150, intervalMs - spent);
        await sleep(wait);
      }
    }
    setRunning(false);
  };

  const multiTsv = useMemo(() => {
    const header = '目标\t备注\t状态\t已发\t成功\t丢包%\t最近(ms)\t平均(ms)\t最快(ms)\t最慢(ms)\t最近时间\t说明';
    const rows = multiRows.map((r) => {
      const loss = r.sent > 0 ? (((r.sent - r.okCount) / r.sent) * 100).toFixed(1) : '0.0';
      const st = r.lastOk === null ? '等待' : r.lastOk ? '在线' : '离线';
      return `${r.spec.id}\t${r.spec.label}\t${st}\t${r.sent}\t${r.okCount}\t${loss}\t${formatMs(r.lastRttMs)}\t${formatMs(r.avgMs)}\t${formatMs(r.minMs)}\t${formatMs(r.maxMs)}\t${r.lastTime}\t${r.lastNote}`;
    });
    return [header, ...rows].join('\n');
  }, [multiRows]);

  const multiStats = useMemo(() => {
    const total = multiRows.length;
    const online = multiRows.filter((r) => r.lastOk === true).length;
    const offline = multiRows.filter((r) => r.lastOk === false).length;
    const rtts = multiRows.map((r) => r.avgMs).filter((v): v is number => v !== null);
    const avg = rtts.length > 0 ? rtts.reduce((a, b) => a + b, 0) / rtts.length : null;
    return { total, online, offline, avg };
  }, [multiRows]);

  const filteredMultiRows = useMemo(() => {
    if (multiFilter === 'down') return multiRows.filter((r) => r.lastOk === false);
    if (multiFilter === 'ok') return multiRows.filter((r) => r.lastOk === true);
    return multiRows;
  }, [multiRows, multiFilter]);

  const tsv = useMemo(() => {
    const header = '#\t时间\t目标\t解析IP\t状态\t延迟(ms)\tTTL\t说明';
    const rows = samples.map(
      (s) => `${s.seq}\t${s.time}\t${s.target}\t${s.resolvedIp ?? ''}\t${s.label}\t${formatMs(s.rttMs)}\t${s.ttl ?? ''}\t${s.note}`,
    );
    return [header, ...rows].join('\n');
  }, [samples]);

  const mtrDiagnosis = useMemo(() => analyzeMtrHealth(mtrHops), [mtrHops]);
  const traceTsv = useMemo(() => (mtrHops.length > 0 ? formatMtrTsv(mtrHops, privacy) : ''), [mtrHops, privacy]);
  const traceMarkdown = useMemo(
    () =>
      mtrHops.length > 0
        ? formatMtrMarkdownReport({
            host: mtrMeta?.host || parsed.host,
            targetIp: mtrMeta?.targetIp ?? null,
            engine: mtrMeta?.engine ?? null,
            round: mtrMeta?.round ?? 1,
            hops: mtrHops,
            diagnosis: mtrDiagnosis,
            privacy,
          })
        : '',
    [mtrHops, mtrMeta, parsed.host, mtrDiagnosis, privacy],
  );

  const cliHost = parsed.host || '223.5.5.5';
  const cliCount = count === 0 ? 4 : count;
  const winPingFlags = `${pingPayloadBytes !== '' ? ` -l ${pingPayloadBytes}` : ''}${pingTtl !== '' ? ` -i ${pingTtl}` : ''}`;
  const unixPingFlags = `${pingPayloadBytes !== '' ? ` -s ${pingPayloadBytes}` : ''}${pingTtl !== '' ? ` -t ${pingTtl}` : ''}`;
  const cliBlocks = [
    {
      title: 'Windows（CMD / PowerShell）',
      cmd:
        kind === 'ping'
          ? `ping -n ${cliCount}${winPingFlags} ${cliHost}`
          : `powershell -Command "1..${cliCount} | % { (Measure-Command { $r = Test-NetConnection ${cliHost} -Port ${effectivePort} -WarningAction SilentlyContinue }).TotalMilliseconds.ToString('F1') + ' ms -> ' + $r.TcpTestSucceeded }"`,
    },
    {
      title: 'macOS / Linux（终端）',
      cmd:
        kind === 'ping'
          ? `ping -c ${cliCount}${unixPingFlags} ${cliHost}`
          : `for i in $(seq 1 ${cliCount}); do nc -zv -w 2 ${cliHost} ${effectivePort}; done`,
    },
    {
      title: 'NetPulse CLI（跨平台无头命令）',
      cmd:
        kind === 'ping'
          ? `netpulse ping ${cliHost} -c ${cliCount}${pingPayloadBytes !== '' ? ` -s ${pingPayloadBytes}` : ''}${pingTtl !== '' ? ` --ttl ${pingTtl}` : ''}`
          : `netpulse tcping ${cliHost}:${effectivePort} -c ${cliCount}`,
    },
    {
      title: 'curl 详细 HTTP / TCP / TLS 耗时（跨平台）',
      cmd: `curl -o /dev/null -s -w "DNS:%{time_namelookup}s TCP:%{time_connect}s TLS:%{time_appconnect}s TTFB:%{time_starttransfer}s Total:%{time_total}s\\n" https://${formatHostForUrl(cliHost)}/`,
    },
  ];

  const switchMode = (m: ExecMode) => {
    if (running) stop();
    setExecMode(m);
    setEngineMenuOpen(false);
    if (m !== 'native' && kind === 'traceroute') {
      setKind('ping');
    }
    if ((m === 'agent' || m === 'native') && target.startsWith('http')) {
      setTarget(parsed.host || '223.5.5.5');
    } else if (m === 'browser' && target === '223.5.5.5') {
      setTarget('https://www.baidu.com');
    }
  };

  const engineLabel =
    execMode === 'native'
      ? '本机直连引擎'
      : execMode === 'browser'
        ? '浏览器直连'
        : execMode === 'agent'
          ? '本机伴侣桥接'
          : '终端命令生成';

  const pingExtraSummary =
    (kind === 'ping' || kind === 'multiping') && (execMode === 'native' || execMode === 'cli')
      ? `${pingPayloadBytes !== '' ? ` · ${pingPayloadBytes}B` : ''}${pingTtl !== '' ? ` · TTL ${pingTtl}` : ''}`
      : '';

  const paramSummary =
    kind === 'traceroute'
      ? `${mtrContinuous ? '持续MTR' : '快速3轮'} · ${traceMaxHops}跳 · ${mtrPayloadBytes}B`
      : `${count === 0 ? '持续' : `${count}次`} · ${(intervalMs / 1000).toFixed(1)}s${pingExtraSummary}`;

  const engineOptions: Array<{ id: ExecMode; title: string; sub: string; tag: string }> = [
    ...(isNative
      ? [{ id: 'native' as ExecMode, title: '本机直连引擎', sub: '直发真实 ICMP / 任意端口 TCPing / 逐跳流式路由追踪', tag: '推荐' }]
      : []),
    { id: 'browser', title: '浏览器直连', sub: '发起 HTTP(S) / WebSocket 应用层探测', tag: '免配置' },
    ...(!isNative
      ? [{ id: 'agent' as ExecMode, title: '本机伴侣桥接', sub: '通过 127.0.0.1 脚本执行真实 ICMP 与任意端口 TCPing', tag: agentHealth ? '已连' : '真ICMP' }]
      : []),
    { id: 'cli', title: '终端命令生成', sub: '生成 Windows / macOS / Linux 可复制探测命令', tag: 'CLI' },
  ];

  return (
    <div className="stack">
      <PageHeader
        title="连通诊断"
        subtitle={
          execMode === 'native'
            ? '直发真实 ICMP Ping、任意端口 TCPing 与逐跳流式路由追踪'
            : '所有探测均在本机发起，可右上随时切换探测执行引擎'
        }
        actions={
          <div className="engine-menu-wrap" ref={menuWrapRef}>
            <button
              type="button"
              className={`engine-pill${execMode === 'native' ? ' native' : ''}`}
              onClick={() => setEngineMenuOpen((v) => !v)}
              aria-expanded={engineMenuOpen}
            >
              <span className="engine-dot" />
              {engineLabel}
              <ChevronDown size={13} />
            </button>
            {engineMenuOpen && (
              <div className="engine-dropdown" role="menu">
                {engineOptions.map((opt) => (
                  <button
                    key={opt.id}
                    type="button"
                    className={`engine-opt${execMode === opt.id ? ' active' : ''}`}
                    onClick={() => switchMode(opt.id)}
                  >
                    <div className="engine-opt-title">
                      <span>{opt.title}</span>
                      <Pill tone={execMode === opt.id ? 'accent' : 'neutral'} sq>{opt.tag}</Pill>
                    </div>
                    <div className="engine-opt-sub">{opt.sub}</div>
                  </button>
                ))}
              </div>
            )}
          </div>
        }
      />

      {/* Sleek Single-Fold Command Deck */}
      <div className="card">
        {/* Horizontal swipeable mode switcher + auto floating picker on narrow screens */}
        <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8, marginBottom: 12 }}>
          <SubTabRail
            items={(
              [
                {
                  id: 'ping',
                  label: execMode === 'browser' ? 'HTTP Ping' : 'ICMP Ping',
                  description: execMode === 'browser' ? '浏览器直连 HTTP/HTTPS 延迟探测' : '原生免 root ICMP 持续探测与抖动波形',
                  keywords: ['ping', 'icmp', 'http', '延迟'],
                },
                {
                  id: 'tcping',
                  label: 'TCPing',
                  description: '指定端口 TCP 三次握手连通与耗时监测',
                  keywords: ['tcping', 'tcp', 'port', '端口'],
                },
                {
                  id: 'multiping',
                  label: '多 Ping',
                  description: '多目标并发批量探活与同屏延迟曲线叠加',
                  keywords: ['multiping', 'batch', '多目标', '批量'],
                },
                ...(execMode === 'native'
                  ? [
                      {
                        id: 'traceroute' as const,
                        label: '路由追踪 / MTR',
                        description: '逐跳路径追踪、丢包统计与节点归属地/ASN',
                        keywords: ['traceroute', 'mtr', '路由', '追踪'],
                      },
                    ]
                  : []),
              ] satisfies SubTabItem<ProbeKind>[]
            )}
            activeId={kind}
            onSelect={(nextKind) => {
              if (running) stop();
              setKind(nextKind);
            }}
            ariaLabel="连通诊断模式"
            variant="seg"
            pickerMode="auto"
            style={{ flex: '1 1 260px', minWidth: 0 }}
          />

          {kind !== 'traceroute' && execMode !== 'cli' && (
            <div className="row" style={{ gap: 6 }}>
              <Tooltip content="机房声效提醒：通 / 断 / 丢包自动提示，插拔光纤或重启设备无需盯屏">
                <button
                  type="button"
                  className={`btn btn-sm${audioMode !== 'off' ? ' btn-primary' : ''}`}
                  onClick={() => {
                    const next: PingAudioMode =
                      audioMode === 'off' ? 'transition' : audioMode === 'transition' ? 'all' : 'off';
                    setAudioMode(next);
                    if (next !== 'off') playPingCue(next === 'transition' ? 'recover' : 'ok');
                  }}
                >
                  {audioMode === 'off' ? <VolumeX size={13} /> : <Volume2 size={13} />}
                  {audioMode === 'off' ? '声效：静音' : audioMode === 'transition' ? '声效：通断变更' : '声效：每包滴答'}
                </button>
              </Tooltip>
              <button
                type="button"
                className={`btn btn-sm${voiceTts ? ' btn-primary' : ''}`}
                onClick={() => {
                  const next = !voiceTts;
                  setVoiceTts(next);
                  if (next) speakPingAnnouncement('已开启通断语音播报');
                }}
              >
                {voiceTts ? '语音播报：开' : '语音播报：关'}
              </button>
            </div>
          )}
        </div>

        {/* Hero Target Bar + Inline :port + Collapsible Params + Flush-Right Primary CTA */}
        {kind === 'multiping' ? (
          <div className="stack" style={{ gap: 10 }}>
            <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8 }}>
              <label className="label" style={{ margin: 0 }}>
                每行一个目标（支持 <code>IP</code>、<code>域名</code>、<code>IP:端口</code> 自动走 TCPing，以及 <code># 备注</code>）
              </label>
              <div className="row" style={{ gap: 6 }}>
                <button
                  type="button"
                  className="btn btn-sm"
                  disabled={running}
                  onClick={importAssetsToMultiPing}
                >
                  <Database size={13} />
                  从资产台账导入
                </button>
                <button
                  type="button"
                  className={`btn btn-sm${showParams ? ' btn-primary' : ''}`}
                  onClick={() => setShowParams((v) => !v)}
                >
                  <SlidersHorizontal size={13} />
                  {paramSummary}
                </button>
                {execMode !== 'cli' && (
                  <button
                    type="button"
                    className={`btn btn-sm${running ? ' btn-danger' : ' btn-cta'}`}
                    onClick={running ? stop : () => void start()}
                  >
                    {running ? <Square size={13} /> : <Play size={13} />}
                    {running ? '停止多 Ping' : '启动多 Ping'}
                  </button>
                )}
              </div>
            </div>
            <textarea
              className="textarea mono io-h-compact"
              value={multiInput}
              onChange={(e) => setMultiInput(e.target.value)}
              disabled={running}
              placeholder={'223.5.5.5 # 阿里 DNS\n192.168.1.1 # 网关\n10.0.0.10:22 # 核心交换机 SSH'}
            />
          </div>
        ) : (
        <div className="cmd-bar">
          {execMode === 'browser' && kind === 'tcping' && (
            <select
              className="select select-sm"
              style={{ height: 42, fontSize: 12.5, borderRadius: 12, flexShrink: 0 }}
              value={browserProto}
              onChange={(e) => {
                const p = e.target.value as BrowserProto;
                setBrowserProto(p);
                setPort(p === 'http' || p === 'ws' ? '80' : '443');
              }}
              aria-label="探测协议"
            >
              <option value="https">HTTPS</option>
              <option value="wss">WSS</option>
              <option value="http">HTTP</option>
              <option value="ws">WS</option>
            </select>
          )}

          <div className="cmd-input-wrap">
            <input
              className="cmd-input mono"
              value={target}
              onChange={(e) => setTarget(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter' && execMode !== 'cli' && !running) void start();
              }}
              placeholder={execMode === 'browser' ? '输入域名或 URL，如 https://www.baidu.com' : '输入 IP 或域名，如 223.5.5.5'}
              aria-label="目标主机"
            />
            {kind === 'tcping' && (
              <>
                <span className="cmd-port-sep">:</span>
                <input
                  className="cmd-port-input"
                  value={port}
                  onChange={(e) => setPort(e.target.value.replace(/\D/g, '').slice(0, 5))}
                  placeholder="443"
                  aria-label="端口号"
                />
              </>
            )}
          </div>

          <Tooltip content="展开/收起探测次数、间隔与超时参数">
            <button
              type="button"
              className={`cmd-gear${showParams ? ' open' : ''}`}
              onClick={() => setShowParams((v) => !v)}
            >
              <SlidersHorizontal size={14} />
              <span className="cmd-gear-text mono">{paramSummary}</span>
              {showParams ? <ChevronUp size={13} /> : <ChevronDown size={13} />}
            </button>
          </Tooltip>

          {execMode !== 'cli' && (
            <button
              type="button"
              className={`btn cmd-cta${running ? ' btn-danger' : ' btn-cta'}`}
              disabled={badPortWarning}
              onClick={running ? stop : () => void start()}
            >
              {running ? <Square size={14} /> : <Play size={14} />}
              {running ? '停止' : kind === 'traceroute' ? (mtrContinuous ? '启动 MTR' : '快速追踪') : '开始探测'}
            </button>
          )}
        </div>
        )}

        {/* Clean Single-Line Preset Strip */}
        {execMode !== 'cli' && kind !== 'multiping' && (
          <div className="chip-strip">
            <span className="chip-strip-label">快捷目标：</span>
            {(execMode === 'browser'
              ? ['https://www.baidu.com', 'https://dns.alidns.com/resolve', 'https://github.com', 'https://www.cloudflare.com']
              : ['223.5.5.5', '119.29.29.29', '1.1.1.1', 'github.com']
            ).map((preset) => (
              <button
                key={preset}
                type="button"
                className={`chip mono${target === preset ? ' active' : ''}`}
                onClick={() => setTarget(preset)}
              >
                {preset.replace(/^https:\/\//, '').split('/')[0]}
              </button>
            ))}
          </div>
        )}

        {kind === 'tcping' && (
          <div className="chip-strip" style={{ marginTop: 8 }}>
            <span className="chip-strip-label">常用端口：</span>
            {PRESET_PORTS.map((p) => {
              const blocked = execMode === 'browser' && BROWSER_BAD_PORTS.has(p);
              return (
                <Tooltip
                  key={p}
                  content={blocked ? '该端口受浏览器安全策略禁用，请使用原生客户端或本机伴侣' : `一键填入端口 ${p}`}
                >
                  <button
                    type="button"
                    className={`chip mono${effectivePort === p ? ' active' : ''}`}
                    onClick={() => setPort(String(p))}
                  >
                    {p}
                    {blocked ? ' · 需伴侣' : ''}
                  </button>
                </Tooltip>
              );
            })}
          </div>
        )}

        {/* Collapsible Parameter Drawer */}
        {showParams && (
          <div className="cmd-drawer cmd-drawer-3">
            {kind === 'traceroute' ? (
              <>
                <div>
                  <label className="label">探测模式</label>
                  <select
                    className="select"
                    value={mtrContinuous ? 'mtr' : 'fast'}
                    onChange={(e) => setMtrContinuous(e.target.value === 'mtr')}
                  >
                    <option value="mtr">持续实时 MTR（WinMTR 模式）</option>
                    <option value="fast">快速路由追踪（并发 3 轮）</option>
                  </select>
                </div>
                <div>
                  <label className="label">每轮间隔</label>
                  <select className="select" value={intervalMs} onChange={(e) => setIntervalMs(Number(e.target.value))}>
                    <option value={500}>0.5 秒（高频）</option>
                    <option value={1000}>1.0 秒（标准）</option>
                    <option value={2000}>2.0 秒（低负载）</option>
                  </select>
                </div>
                <div>
                  <label className="label">ICMP 包大小</label>
                  <select className="select" value={mtrPayloadBytes} onChange={(e) => setMtrPayloadBytes(Number(e.target.value))}>
                    <option value={56}>56 B（标准 64B 帧）</option>
                    <option value={512}>512 B（中包）</option>
                    <option value={1400}>1400 B（大包查分片丢包）</option>
                  </select>
                </div>
                <div>
                  <label className="label">最大跳数</label>
                  <select className="select" value={traceMaxHops} onChange={(e) => setTraceMaxHops(Number(e.target.value))}>
                    <option value={15}>15 跳</option>
                    <option value={20}>20 跳</option>
                    <option value={30}>30 跳</option>
                  </select>
                </div>
                <div>
                  <label className="label">每跳超时</label>
                  <select className="select" value={timeoutMs} onChange={(e) => setTimeoutMs(Number(e.target.value))}>
                    <option value={1000}>1.0 秒</option>
                    <option value={1500}>1.5 秒</option>
                    <option value={2500}>2.5 秒</option>
                  </select>
                </div>
                <div style={{ display: 'flex', flexDirection: 'column', justifyContent: 'flex-end', gap: 6 }}>
                  <label className="row" style={{ fontSize: 12, color: 'var(--ink-2)', cursor: 'pointer' }}>
                    <input type="checkbox" checked={mtrLookupGeo} onChange={(e) => setMtrLookupGeo(e.target.checked)} />
                    查询归属地与 ASN / 骨干网
                  </label>
                  <div className="row-wrap" style={{ gap: 12 }}>
                    <label className="row" style={{ fontSize: 12, color: 'var(--ink-2)', cursor: 'pointer' }}>
                      <input type="checkbox" checked={mtrLookupRdns} onChange={(e) => setMtrLookupRdns(e.target.checked)} />
                      反查 rDNS
                    </label>
                    <label className="row" style={{ fontSize: 12, color: 'var(--ink-2)', cursor: 'pointer' }}>
                      <input type="checkbox" checked={mtrPreferIpv6} onChange={(e) => setMtrPreferIpv6(e.target.checked)} />
                      优先 IPv6
                    </label>
                  </div>
                </div>
              </>
            ) : (
              <>
                <div>
                  <label className="label">探测次数</label>
                  <select className="select" value={count} onChange={(e) => setCount(Number(e.target.value))}>
                    <option value={4}>4 次</option>
                    <option value={6}>6 次</option>
                    <option value={10}>10 次</option>
                    <option value={20}>20 次</option>
                    {execMode !== 'cli' && <option value={0}>持续探测</option>}
                  </select>
                </div>
                {execMode !== 'cli' && (
                  <>
                    <div>
                      <label className="label">发包间隔</label>
                      <select className="select" value={intervalMs} onChange={(e) => setIntervalMs(Number(e.target.value))}>
                        <option value={500}>0.5 秒</option>
                        <option value={1000}>1.0 秒</option>
                        <option value={2000}>2.0 秒</option>
                      </select>
                    </div>
                    <div>
                      <label className="label">单次超时</label>
                      <select className="select" value={timeoutMs} onChange={(e) => setTimeoutMs(Number(e.target.value))}>
                        <option value={1500}>1.5 秒</option>
                        <option value={2500}>2.5 秒</option>
                        <option value={5000}>5.0 秒</option>
                      </select>
                    </div>
                  </>
                )}
                {(kind === 'ping' || kind === 'multiping') && (execMode === 'native' || execMode === 'cli') && (
                  <>
                    <div>
                      <label className="label">ICMP 包大小（Payload）</label>
                      <select
                        className="select"
                        value={pingPayloadBytes === '' ? '' : String(pingPayloadBytes)}
                        onChange={(e) => setPingPayloadBytes(e.target.value === '' ? '' : Number(e.target.value))}
                      >
                        <option value="">系统默认（32 / 56 B）</option>
                        <option value="64">64 B（标准小包）</option>
                        <option value="512">512 B（中包）</option>
                        <option value="1400">1400 B（大包查分片/隧道）</option>
                        <option value="1472">1472 B（1500 MTU 满载）</option>
                      </select>
                    </div>
                    <div>
                      <label className="label">自定义 TTL（生存时间）</label>
                      <select
                        className="select"
                        value={pingTtl === '' ? '' : String(pingTtl)}
                        onChange={(e) => setPingTtl(e.target.value === '' ? '' : Number(e.target.value))}
                      >
                        <option value="">系统默认</option>
                        <option value="16">TTL = 16</option>
                        <option value="30">TTL = 30</option>
                        <option value="64">TTL = 64</option>
                        <option value="128">TTL = 128</option>
                      </select>
                    </div>
                  </>
                )}
                {execMode === 'browser' && kind === 'ping' && (
                  <label className="row" style={{ fontSize: 12, color: 'var(--ink-2)', cursor: 'pointer', gridColumn: '1 / -1' }}>
                    <input type="checkbox" checked={bustCache} onChange={(e) => setBustCache(e.target.checked)} />
                    附加随机参数防缓存（?_np=）
                  </label>
                )}
              </>
            )}
          </div>
        )}
      </div>

      {execMode === 'browser' && (
        <Banner tone={badPortWarning || mixedContentWarning ? 'warn' : 'accent'}>
          {badPortWarning ? (
            <>
              端口 <strong className="mono">{effectivePort}</strong> 属于浏览器禁用端口，请切换到右上角的 <strong>{isNative ? '本机直连引擎' : '本机伴侣桥接'}</strong> 执行真 TCPing。
            </>
          ) : mixedContentWarning ? (
            <>
              HTTPS 页面禁止直接请求明文 <span className="mono">http://</span> / <span className="mono">ws://</span>，请改用 HTTPS/WSS 或切换引擎。
            </>
          ) : (
            <>
              <strong>浏览器直连提示：</strong>测量的是 HTTP(S) / WebSocket 应用层往返耗时；需要真实 ICMP Ping 或任意端口探测请切换引擎。
            </>
          )}
        </Banner>
      )}

      {execMode === 'agent' && (
        <div className="card">
          <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 10 }}>
            <div className="row-wrap">
              <strong>本机伴侣连接配置</strong>
              {agentHealth ? (
                <Pill tone="ok">
                  <CheckCircle2 size={12} />
                  {agentHealth.platform} · v{agentHealth.version}
                </Pill>
              ) : (
                <Pill tone="warn">未连接</Pill>
              )}
            </div>
            <button type="button" className="btn btn-sm btn-sq" onClick={() => setShowGuide((v) => !v)}>
              {showGuide ? '收起启动说明' : '展开启动说明'}
            </button>
          </div>

          <div className="grid-2">
            <div>
              <label className="label">伴侣地址（仅限本机 127.0.0.1 / localhost）</label>
              <input
                className="input mono"
                value={agentCfg.url}
                onChange={(e) => updateAgent({ url: e.target.value })}
                placeholder={DEFAULT_AGENT_URL}
              />
            </div>
            <div>
              <label className="label">一次性 Bearer Token（从伴侣终端复制）</label>
              <div className="row">
                <input
                  className="input mono flex-1"
                  type="password"
                  value={agentCfg.token}
                  onChange={(e) => updateAgent({ token: e.target.value })}
                  placeholder="粘贴启动后打印的 Token"
                />
                <button type="button" className="btn btn-cta btn-sq" onClick={() => void verifyAgent()} disabled={agentChecking}>
                  {agentChecking ? <RefreshCw size={14} className="spin" /> : '测试连接'}
                </button>
              </div>
            </div>
          </div>

          <div className="row-wrap" style={{ marginTop: 8, justifyContent: 'space-between' }}>
            <label className="row" style={{ fontSize: 12, color: 'var(--muted)', cursor: 'pointer' }}>
              <input type="checkbox" checked={agentCfg.remember} onChange={(e) => updateAgent({ remember: e.target.checked })} />
              记住连接信息到本机浏览器
            </label>
            {agentStatusMsg && (
              <span style={{ fontSize: 12, color: agentHealth ? 'var(--ok)' : 'var(--err)', fontWeight: 600 }}>
                {agentStatusMsg}
              </span>
            )}
          </div>

          {showGuide && (
            <div style={{ marginTop: 12, paddingTop: 12, borderTop: '1px solid var(--border)' }}>
              <div style={{ fontSize: 12.5, color: 'var(--ink-2)', marginBottom: 8 }}>
                <strong>两步开启真 ICMP Ping & 任意端口 TCPing（需 Node.js 18+）：</strong>
                脚本仅监听 <span className="mono">127.0.0.1</span> 并使用一次性随机 Token。
              </div>
              <div className="row-wrap">
                <a href="./downloads/netpulse-agent.mjs" download="netpulse-agent.mjs" className="btn btn-sm btn-sq">
                  <Download size={13} />
                  下载 netpulse-agent.mjs
                </a>
                <code className="pill sq mono" style={{ padding: '6px 10px' }}>node netpulse-agent.mjs</code>
                <CopyButton text="node netpulse-agent.mjs" label="复制启动命令" />
              </div>
            </div>
          )}
        </div>
      )}

      {execMode === 'cli' ? (
        <div className="stack">
          {cliBlocks.map((b) => (
            <div key={b.title} className="card">
              <div className="row" style={{ justifyContent: 'space-between', marginBottom: 8 }}>
                <strong style={{ fontSize: 13 }}>{b.title}</strong>
                <CopyButton text={b.cmd} label="复制命令" />
              </div>
              <pre className="code-block">{b.cmd}</pre>
            </div>
          ))}
          {!isNative && (
            <div className="card" style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap' }}>
              <div>
                <strong>想免命令行直接看实时图表和逐跳流式路由追踪？</strong>
                <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 2 }}>
                  下载 NetPulse {CLIENT_VERSION} 原生客户端。
                </div>
              </div>
              <a href={RELEASES_URL} target="_blank" rel="noreferrer" className="btn btn-cta btn-sm">
                <Download size={13} />
                下载客户端
              </a>
            </div>
          )}
        </div>
      ) : execMode === 'native' && kind === 'traceroute' ? (
        (() => {
          const activeMtrHops = displayedMtrHops.length > 0 ? displayedMtrHops : mtrHops;
          const activeMtrDiagnosis = mtrPause.paused ? analyzeMtrHealth(activeMtrHops) : mtrDiagnosis;
          const activeMaxWorstMs = Math.max(25, ...activeMtrHops.map((h) => h.worstMs ?? h.avgMs ?? 0));
          const activeSelectedHop =
            selectedHopNum != null ? activeMtrHops.find((h) => h.hop === selectedHopNum) ?? null : null;
          const lastRespHop = [...activeMtrHops].reverse().find((h) => h.ip != null);

          return (
        <div className="stack">
          {/* Quick Mode Bar */}
          <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, minHeight: 32 }}>
            <div className="row-wrap" style={{ gap: 6 }}>
              <button
                type="button"
                className={`btn btn-sm${mtrContinuous ? ' btn-primary' : ' btn-ghost'}`}
                disabled={running}
                onClick={() => setMtrContinuous(true)}
              >
                持续实时 MTR
              </button>
              <button
                type="button"
                className={`btn btn-sm${!mtrContinuous ? ' btn-primary' : ' btn-ghost'}`}
                disabled={running}
                onClick={() => setMtrContinuous(false)}
              >
                快速追踪 (3 轮)
              </button>
              <label className="row" style={{ fontSize: 12, color: 'var(--ink-2)', cursor: 'pointer', marginLeft: 4 }}>
                <input type="checkbox" checked={mtrLookupGeo} onChange={(e) => setMtrLookupGeo(e.target.checked)} disabled={running} />
                归属地/ASN
              </label>
              <label className="row" style={{ fontSize: 12, color: 'var(--ink-2)', cursor: 'pointer' }}>
                <input type="checkbox" checked={mtrLookupRdns} onChange={(e) => setMtrLookupRdns(e.target.checked)} disabled={running} />
                rDNS
              </label>
            </div>
            <Pill sq>{mtrMeta?.engine || 'ICMP 并发探测'}</Pill>
          </div>

          {traceError && <Banner tone="err">{traceError}</Banner>}

          {/* Persistent Stable KPI Strip (always rendered to prevent layout jump on start/round updates) */}
          <div className="kpi-4 mtr-kpi-grid">
            <StatBox
              label="目标主机 / 解析 IP"
              value={
                <span className="mtr-kpi-val">
                  {mtrMeta?.targetIp ? maskSensitive(mtrMeta.targetIp, privacy) : mtrMeta?.host || parsed.host || '—'}
                </span>
              }
            />
            <StatBox
              label="已探测轮数"
              value={
                <span className="mtr-kpi-val">
                  {mtrMeta
                    ? mtrMeta.totalRounds
                      ? `${mtrMeta.round} / ${mtrMeta.totalRounds} 轮`
                      : `第 ${mtrMeta.round} 轮`
                    : '待机'}
                </span>
              }
              tone={mtrMeta ? 'accent' : undefined}
            />
            <StatBox
              label="路径跳数 / 有效"
              value={
                <span className="mtr-kpi-val">
                  {activeMtrHops.length > 0
                    ? `${activeMtrHops.length} 跳 (${activeMtrHops.filter((h) => h.ip != null).length} 响应)`
                    : '—'}
                </span>
              }
              tone={activeMtrHops.length > 0 ? 'ok' : undefined}
            />
            <StatBox
              label="终点丢包 / 均值"
              value={
                <span className="mtr-kpi-val">
                  {!lastRespHop
                    ? running
                      ? '探测中…'
                      : '—'
                    : `${lastRespHop.lossPct.toFixed(1)}% · ${lastRespHop.avgMs != null ? `${lastRespHop.avgMs.toFixed(1)} ms` : '—'}`}
                </span>
              }
              tone={
                !lastRespHop
                  ? undefined
                  : lastRespHop.lossPct >= 5
                    ? 'err'
                    : lastRespHop.lossPct > 0
                      ? 'warn'
                      : 'ok'
              }
            />
          </div>

          <div className="card card-tight">
            {/* Fixed-slot header: status pill mutates in-place without wrapping/oscillating on hover */}
            <div className="mtr-card-head">
              <div className="mtr-card-head-left">
                <strong style={{ fontSize: 13.5, whiteSpace: 'nowrap' }}>实时 MTR 逐跳统计表</strong>
                {running ? (
                  mtrPause.paused ? (
                    <Pill tone="warn" sq>
                      {mtrPause.reason === 'ctrl'
                        ? 'Ctrl 冻结'
                        : mtrPause.reason === 'manual'
                          ? '已手动冻结'
                          : '悬停冻结'}
                      {mtrMeta?.round ? ` · #${mtrMeta.round}` : ''}
                    </Pill>
                  ) : (
                    <Pill tone="accent" sq>
                      <span className="pulse-dot" />
                      {mtrMeta?.round ? `刷新中 · #${mtrMeta.round}` : '首轮探测中…'}
                    </Pill>
                  )
                ) : mtrMeta?.reached ? (
                  <Pill tone="ok" sq>✓ 已抵达</Pill>
                ) : mtrMeta?.cancelled ? (
                  <Pill tone="warn" sq>已停止</Pill>
                ) : null}
                {activeMtrHops.length > 0 && (
                  <span className="mtr-head-hint">点击任意跳查看单跳波形与 ECMP</span>
                )}
              </div>
              <div className="row-wrap" style={{ gap: 6, flexShrink: 0 }}>
                {running && (
                  <button
                    type="button"
                    className={`btn btn-sm btn-sq${mtrPause.manualPaused ? ' btn-primary' : ''}`}
                    onClick={mtrPause.toggleManualPause}
                    title="冻结表格便于查看复制（后台继续探测统计）"
                  >
                    {mtrPause.manualPaused ? <Play size={12} /> : <Pause size={12} />}
                    {mtrPause.manualPaused ? '恢复刷新' : '冻结视图'}
                  </button>
                )}
                {activeMtrHops.length > 0 && (
                  <>
                    <CopyButton text={traceMarkdown} label="报告" toastMsg="已复制 MTR Markdown 诊断报告" />
                    <CopyButton text={traceTsv} label="TSV" toastMsg="已复制 MTR 表格 TSV" />
                    {!running && (
                      <button
                        type="button"
                        className="btn btn-sm btn-sq"
                        onClick={() => {
                          setMtrHops([]);
                          setDisplayedMtrHops([]);
                          setMtrMeta(null);
                          setSelectedHopNum(null);
                        }}
                      >
                        <Trash2 size={13} />
                        清空
                      </button>
                    )}
                  </>
                )}
              </div>
            </div>

            {activeMtrHops.length === 0 && !running ? (
              <div className="empty-state">
                输入目标 IP 或域名，点击「{mtrContinuous ? '启动 MTR' : '快速追踪'}」并发探测完整链路、实时丢包率、P95 抖动与归属地 ASN
              </div>
            ) : activeMtrHops.length === 0 && running ? (
              <div className="empty-state">
                <span className="row" style={{ justifyContent: 'center', gap: 8 }}>
                  <span className="pulse-dot" />
                  正在并发探测第 1–{traceMaxHops} 跳（约 1–2 秒出首轮完整路径）…
                </span>
              </div>
            ) : (
              <>
                <div className="table-wrap desktop-only-table" {...mtrPause.freezeProps}>
                  <table className="np-table mtr-table">
                    <colgroup>
                      <col style={{ width: 42 }} />
                      <col style={{ width: '24%' }} />
                      <col style={{ width: '21%' }} />
                      <col style={{ width: 68 }} />
                      <col style={{ width: 46 }} />
                      <col style={{ width: 58 }} />
                      <col style={{ width: 58 }} />
                      <col style={{ width: 58 }} />
                      <col style={{ width: 58 }} />
                      <col style={{ width: 58 }} />
                      <col style={{ width: 58 }} />
                      <col style={{ width: 88 }} />
                    </colgroup>
                    <thead>
                      <tr>
                        <th>#</th>
                        <th>节点 IP / rDNS</th>
                        <th>归属地 / ASN</th>
                        <th className="num">丢包%</th>
                        <th className="num">已发</th>
                        <th className="num">最近</th>
                        <th className="num">平均</th>
                        <th className="num">最快</th>
                        <th className="num">最慢</th>
                        <th className="num">P95</th>
                        <th className="num">抖动</th>
                        <th>趋势</th>
                      </tr>
                    </thead>
                    <tbody>
                      {activeMtrHops.map((h) => {
                        const isCulprit = activeMtrDiagnosis?.culpritHop === h.hop;
                        const isRateLimited = activeMtrDiagnosis?.rateLimitedHops.includes(h.hop) ?? false;
                        const isJump = activeMtrDiagnosis?.latencyJumpHop === h.hop;
                        const isSelected = selectedHopNum === h.hop;
                        const ipText = h.ip ? maskSensitive(h.ip, privacy) : '*';
                        const geoDisplay = h.geo
                          ? privacy && !h.geo.includes('内网') && !h.geo.includes('回环') && !h.geo.includes('代理')
                            ? '已脱敏'
                            : h.geo
                          : '';
                        const lossColor =
                          h.ip == null
                            ? 'var(--muted)'
                            : isCulprit || (h.lossPct >= 5 && !isRateLimited)
                              ? 'var(--err)'
                              : isRateLimited
                                ? 'var(--accent)'
                                : h.lossPct > 0
                                  ? 'var(--warn)'
                                  : 'var(--ok)';
                        return (
                          <tr
                            key={h.hop}
                            onClick={() => setSelectedHopNum((cur) => (cur === h.hop ? null : h.hop))}
                            style={{
                              cursor: 'pointer',
                              background: isSelected
                                ? 'var(--accent-soft)'
                                : isCulprit
                                  ? 'var(--err-soft)'
                                  : isJump
                                    ? 'var(--warn-soft)'
                                    : undefined,
                            }}
                          >
                            <td className="mono" style={{ color: h.reached ? 'var(--ok)' : 'var(--muted)', fontWeight: 700 }}>
                              {h.hop}
                            </td>
                            <td>
                              <div className="mtr-cell-main" title={h.hostname ? `${ipText} (${h.hostname})` : ipText}>
                                <span className="mono mtr-ip-text" style={{ color: h.ip ? 'var(--ink)' : 'var(--muted)' }}>
                                  {ipText}
                                </span>
                                {h.reached && <Pill tone="ok" sq>终点</Pill>}
                                {h.alternateIps.length > 0 && (
                                  <Pill tone="violet" sq>+{h.alternateIps.length}</Pill>
                                )}
                                {isCulprit && <Pill tone="err" sq>瓶颈</Pill>}
                                {isJump && !isCulprit && <Pill tone="warn" sq>跃升</Pill>}
                              </div>
                              {h.hostname && (
                                <div className="mono mtr-cell-sub" title={h.hostname}>
                                  {h.hostname}
                                </div>
                              )}
                            </td>
                            <td>
                              <div className="mtr-cell-main" title={[h.backboneTag, h.asn, geoDisplay].filter(Boolean).join(' · ')}>
                                {h.backboneTag && <Pill tone="accent" sq>{h.backboneTag}</Pill>}
                                {h.asn && <span className="mono mtr-asn-text">{h.asn}</span>}
                                {!h.backboneTag && !h.asn && geoDisplay && (
                                  <span className="mtr-geo-inline">{geoDisplay}</span>
                                )}
                                {!h.backboneTag && !h.asn && !geoDisplay && (
                                  <span style={{ color: 'var(--muted)' }}>—</span>
                                )}
                              </div>
                              {(h.backboneTag || h.asn) && geoDisplay && (
                                <div className="mtr-cell-sub" title={geoDisplay}>
                                  {geoDisplay}
                                </div>
                              )}
                            </td>
                            <td
                              className="num mono"
                              style={{ fontWeight: 700, color: lossColor }}
                              title={isRateLimited ? '中间节点 ICMP 控制面限速（后续节点无丢包）' : undefined}
                            >
                              {h.lossPct.toFixed(1)}%
                              {isRateLimited && <span className="mtr-rl-tag">限</span>}
                            </td>
                            <td className="num mono" style={{ color: 'var(--muted)' }}>{h.sent}</td>
                            <td className="num mono">{formatMs(h.lastMs)}</td>
                            <td className="num mono" style={{ fontWeight: 700 }}>{formatMs(h.avgMs)}</td>
                            <td className="num mono" style={{ color: 'var(--ok)' }}>{formatMs(h.bestMs)}</td>
                            <td className="num mono" style={{ color: (h.worstMs ?? 0) >= 150 ? 'var(--warn)' : undefined }}>
                              {formatMs(h.worstMs)}
                            </td>
                            <td className="num mono">{formatMs(h.p95Ms)}</td>
                            <td className="num mono" style={{ color: (h.stdevMs ?? 0) >= 20 ? 'var(--warn)' : 'var(--muted)' }}>
                              {formatMs(h.stdevMs)}
                            </td>
                            <td>
                              <HopSparkline values={h.recentRtts} maxMs={activeMaxWorstMs} />
                            </td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>

                {activeSelectedHop && (
                  <div
                    style={{
                      padding: '12px 16px',
                      borderTop: '1px solid var(--border)',
                      background: 'var(--surface-2)',
                      display: 'flex',
                      flexDirection: 'column',
                      gap: 8,
                    }}
                  >
                    <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
                      <div className="row-wrap" style={{ gap: 8 }}>
                        <strong className="mono" style={{ fontSize: 13 }}>
                          第 #{activeSelectedHop.hop} 跳详情 · {activeSelectedHop.ip ? maskSensitive(activeSelectedHop.ip, privacy) : '*'}
                        </strong>
                        {activeSelectedHop.backboneTag && <Pill tone="accent" sq>{activeSelectedHop.backboneTag}</Pill>}
                        {activeSelectedHop.asn && <Pill sq mono>{activeSelectedHop.asn}</Pill>}
                        {activeSelectedHop.isp && <span style={{ fontSize: 12, color: 'var(--muted)' }}>{activeSelectedHop.isp}</span>}
                      </div>
                      <button type="button" className="btn btn-sm btn-ghost" onClick={() => setSelectedHopNum(null)}>
                        收起详情
                      </button>
                    </div>
                    {activeSelectedHop.alternateIps.length > 0 && (
                      <div style={{ fontSize: 12, color: 'var(--ink-2)' }}>
                        <strong>ECMP 负载均衡节点：</strong>
                        <span className="mono">
                          {activeSelectedHop.alternateIps.map((ip) => maskSensitive(ip, privacy)).join(' , ')}
                        </span>
                      </div>
                    )}
                    <div style={{ display: 'flex', alignItems: 'flex-end', gap: 4, height: 64, padding: '6px 8px', background: 'var(--surface)', borderRadius: 8, border: '1px solid var(--border)' }}>
                      {activeSelectedHop.recentRtts.map((v, i) => {
                        const ceil = Math.max(20, activeSelectedHop.worstMs ?? 50);
                        if (v == null) {
                          return (
                            <div
                              key={i}
                              title={`样本 #${i + 1}: 丢包超时`}
                              style={{ flex: 1, height: 8, background: 'var(--err)', borderRadius: 3, minWidth: 6 }}
                            />
                          );
                        }
                        const hPx = Math.max(6, Math.round((v / ceil) * 50));
                        return (
                          <div
                            key={i}
                            title={`样本 #${i + 1}: ${v.toFixed(2)} ms`}
                            style={{
                              flex: 1,
                              height: hPx,
                              background: v >= 150 ? 'var(--warn)' : 'var(--accent)',
                              borderRadius: '3px 3px 0 0',
                              minWidth: 6,
                            }}
                          />
                        );
                      })}
                    </div>
                  </div>
                )}

                {/* Fixed-height, zero-wrap mobile MTR list */}
                <div className="mobile-log-list mtr-mobile-list">
                  {activeMtrHops.map((h) => {
                    const isCulprit = activeMtrDiagnosis?.culpritHop === h.hop;
                    const isRateLimited = activeMtrDiagnosis?.rateLimitedHops.includes(h.hop) ?? false;
                    const isJump = activeMtrDiagnosis?.latencyJumpHop === h.hop;
                    const isSelected = selectedHopNum === h.hop;
                    const geoDisplay = h.geo
                      ? privacy && !h.geo.includes('内网') && !h.geo.includes('回环') && !h.geo.includes('代理')
                        ? '已脱敏'
                        : h.geo
                      : '';
                    const geoLine = [
                      h.backboneTag ? `[${h.backboneTag}]` : null,
                      h.asn,
                      geoDisplay,
                    ]
                      .filter(Boolean)
                      .join(' · ');
                    const lossColor =
                      h.ip == null
                        ? 'var(--muted)'
                        : isCulprit || (h.lossPct >= 5 && !isRateLimited)
                          ? 'var(--err)'
                          : isRateLimited
                            ? 'var(--accent)'
                            : h.lossPct > 0
                              ? 'var(--warn)'
                              : 'var(--ok)';
                    return (
                      <div
                        key={h.hop}
                        className={`mtr-mobile-row${isSelected ? ' selected' : ''}`}
                        onClick={() => setSelectedHopNum((cur) => (cur === h.hop ? null : h.hop))}
                      >
                        <div className="mtr-m-top">
                          <span className="mono mtr-m-hop" style={{ color: h.reached ? 'var(--ok)' : 'var(--muted)' }}>
                            #{h.hop}
                          </span>
                          <span className="mono mtr-m-ip" style={{ color: h.ip ? 'var(--ink)' : 'var(--muted)' }}>
                            {h.ip ? maskSensitive(h.ip, privacy) : '*'}
                          </span>
                          {h.reached ? (
                            <Pill tone="ok" sq>终点</Pill>
                          ) : isCulprit ? (
                            <Pill tone="err" sq>瓶颈</Pill>
                          ) : isJump ? (
                            <Pill tone="warn" sq>跃升</Pill>
                          ) : h.alternateIps.length > 0 ? (
                            <Pill tone="violet" sq>+{h.alternateIps.length}</Pill>
                          ) : null}
                          <span className="mono mtr-m-rtt">
                            {h.avgMs != null ? `${formatMs(h.avgMs)} ms` : '—'}
                          </span>
                        </div>
                        <div className="mtr-m-metrics mono">
                          <span style={{ color: lossColor, fontWeight: 700 }}>
                            丢 {h.lossPct.toFixed(0)}%{isRateLimited ? '限' : ''}
                          </span>
                          <span>发 {h.sent}</span>
                          <span>P95 {formatMs(h.p95Ms)}</span>
                          <span>抖 ±{formatMs(h.stdevMs)}</span>
                        </div>
                        <div className="mtr-m-geo">
                          {geoLine || (h.ip ? (h.hostname || '—') : '无 ICMP 响应')}
                        </div>
                      </div>
                    );
                  })}
                </div>
              </>
            )}
          </div>

          {/* Placed BELOW the MTR table so dynamic diagnosis updates NEVER shift the hops above */}
          {activeMtrDiagnosis && (
            <Banner tone={activeMtrDiagnosis.tone}>
              <strong>{activeMtrDiagnosis.headline}</strong>
              <span style={{ marginLeft: 6, opacity: 0.92 }}>{activeMtrDiagnosis.detail}</span>
            </Banner>
          )}
        </div>
          );
        })()
      ) : kind === 'multiping' ? (
        <div className="stack">
          <div className="kpi-4">
            <StatBox label="监控目标 / 轮次" value={`${multiStats.total} 台 · 第 ${multiRound} 轮`} />
            <StatBox label="在线（绿灯）" value={multiStats.online} tone="ok" />
            <StatBox
              label="离线 / 超时（红灯）"
              value={multiStats.offline}
              tone={multiStats.offline > 0 ? 'err' : 'ok'}
            />
            <StatBox
              label="平均延迟"
              value={multiStats.avg !== null ? `${multiStats.avg.toFixed(1)} ms` : '—'}
              tone="accent"
            />
          </div>

          <MultiLatencyChart rows={multiRows} onExported={toast} />

          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 10 }}>
              <div className="row-wrap" style={{ gap: 6 }}>
                <strong style={{ fontSize: 13.5 }}>多目标红绿灯状态墙</strong>
                {running && (
                  <Pill tone="accent">
                    <span className="pulse-dot" /> 并发探测中
                  </Pill>
                )}
                {(['all', 'down', 'ok'] as const).map((f) => (
                  <button
                    key={f}
                    type="button"
                    className={`chip${multiFilter === f ? ' active' : ''}`}
                    onClick={() => setMultiFilter(f)}
                  >
                    {f === 'all'
                      ? `全部 (${multiRows.length})`
                      : f === 'down'
                        ? `仅离线 (${multiStats.offline})`
                        : `仅在线 (${multiStats.online})`}
                  </button>
                ))}
              </div>
              {multiRows.length > 0 && (
                <div className="row" style={{ gap: 6 }}>
                  <CopyButton text={multiTsv} label="复制 TSV" toastMsg="已复制多 Ping 统计表" />
                  {!running && (
                    <button
                      type="button"
                      className="btn btn-sm btn-sq"
                      onClick={() => {
                        setMultiRows([]);
                        setMultiRound(0);
                      }}
                    >
                      <Trash2 size={13} /> 清空
                    </button>
                  )}
                </div>
              )}
            </div>

            {filteredMultiRows.length === 0 ? (
              <div className="empty-state">
                {multiRows.length === 0
                  ? '在上方粘贴多行 IP/域名（支持 :端口 自动走 TCPing），点击「启动多 Ping」一键批量红绿灯巡检'
                  : '当前筛选条件下无匹配目标'}
              </div>
            ) : (
              <div
                style={{
                  display: 'grid',
                  gridTemplateColumns: 'repeat(auto-fill, minmax(230px, 1fr))',
                  gap: 10,
                }}
              >
                {filteredMultiRows.map((r) => {
                  const lossPct = r.sent > 0 ? ((r.sent - r.okCount) / r.sent) * 100 : 0;
                  const stateColor =
                    r.lastOk === null
                      ? 'var(--muted)'
                      : !r.lastOk
                        ? 'var(--err)'
                        : lossPct > 0 || (r.lastRttMs ?? 0) >= 150
                          ? 'var(--warn)'
                          : 'var(--ok)';
                  return (
                    <div
                      key={r.spec.id}
                      style={{
                        border: `1px solid ${r.lastOk === false ? 'var(--err)' : 'var(--border)'}`,
                        borderLeft: `4px solid ${stateColor}`,
                        borderRadius: 10,
                        padding: '10px 12px',
                        background:
                          r.lastOk === false
                            ? 'color-mix(in srgb, var(--err) 7%, var(--surface))'
                            : 'var(--surface)',
                        display: 'flex',
                        flexDirection: 'column',
                        gap: 6,
                      }}
                    >
                      <div className="row" style={{ justifyContent: 'space-between', gap: 6 }}>
                        <div style={{ minWidth: 0 }}>
                          <div className="mono" style={{ fontWeight: 700, fontSize: 13, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                            {r.spec.id}
                          </div>
                          {r.spec.label && (
                            <div style={{ fontSize: 11.5, color: 'var(--muted)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                              {r.spec.label}
                            </div>
                          )}
                        </div>
                        <Pill tone={r.lastOk === null ? 'neutral' : r.lastOk ? 'ok' : 'err'} sq>
                          {r.lastOk === null ? '等待' : r.lastOk ? `${formatMs(r.lastRttMs)} ms` : '离线'}
                        </Pill>
                      </div>

                      <div className="row" style={{ justifyContent: 'space-between', fontSize: 11.5, color: 'var(--muted)' }}>
                        <span className="mono">
                          通 {r.okCount}/{r.sent} · 丢 {lossPct.toFixed(0)}%
                        </span>
                        <span className="mono">
                          均 {formatMs(r.avgMs)} / 最慢 {formatMs(r.maxMs)}
                        </span>
                      </div>

                      <div className="row" style={{ justifyContent: 'space-between', alignItems: 'flex-end', gap: 6 }}>
                        <HopSparkline values={r.recentRtts} maxMs={Math.max(50, r.maxMs ?? 50)} />
                        <span style={{ fontSize: 11, color: 'var(--muted)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                          {r.lastNote}
                        </span>
                      </div>
                    </div>
                  );
                })}
              </div>
            )}
          </div>
        </div>
      ) : (
        <>
          <div className="kpi-4">
            <StatBox
              label="已发 / 成功"
              value={
                <>
                  <AnimatedNumber value={stats.sent} /> / <AnimatedNumber value={stats.ok} />
                </>
              }
            />
            <StatBox
              label="丢包率"
              value={<AnimatedNumber value={stats.lossPct} suffix="%" format={{ maximumFractionDigits: 0 }} />}
              tone={stats.sent === 0 ? undefined : stats.lossPct >= 50 ? 'err' : stats.lossPct > 0 ? 'warn' : 'ok'}
            />
            <StatBox
              label="平均延迟"
              value={
                stats.avg !== null ? (
                  <AnimatedNumber value={stats.avg} suffix=" ms" format={{ maximumFractionDigits: 1 }} />
                ) : (
                  '—'
                )
              }
              tone={stats.avg !== null ? 'accent' : undefined}
            />
            <StatBox
              label="最快 / 抖动"
              value={
                stats.best !== null ? (
                  <>
                    <AnimatedNumber value={stats.best} format={{ maximumFractionDigits: 1 }} /> / ±
                    <AnimatedNumber value={stats.stdev} format={{ maximumFractionDigits: 1 }} />
                  </>
                ) : (
                  '—'
                )
              }
              tone={stats.best !== null ? 'ok' : undefined}
            />
          </div>

          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 6 }}>
              <div className="row" style={{ gap: 8 }}>
                <strong style={{ fontSize: 13.5 }}>实时延迟趋势（最近 40 次）</strong>
                <button
                  type="button"
                  className={`chip${chartVariant === 'line' ? ' active' : ''}`}
                  onClick={() => setChartVariant('line')}
                >
                  <TrendingUp size={12} /> 折线
                </button>
                <button
                  type="button"
                  className={`chip${chartVariant === 'bar' ? ' active' : ''}`}
                  onClick={() => setChartVariant('bar')}
                >
                  <BarChart3 size={12} /> 柱状图
                </button>
              </div>
              <div className="row">
                {samples.length > 0 && (
                  <>
                    <button
                      type="button"
                      className="btn btn-sm"
                      onClick={() =>
                        exportSvgChart(
                          singleChartWrapRef.current?.querySelector('svg') ?? null,
                          `netpulse-ping-${parsed.host || 'chart'}`,
                          'png',
                          toast,
                        )
                      }
                    >
                      <Download size={12} /> 导出 PNG
                    </button>
                    <button
                      type="button"
                      className="btn btn-sm"
                      onClick={() =>
                        exportSvgChart(
                          singleChartWrapRef.current?.querySelector('svg') ?? null,
                          `netpulse-ping-${parsed.host || 'chart'}`,
                          'svg',
                          toast,
                        )
                      }
                    >
                      SVG
                    </button>
                    <CopyButton text={tsv} label="复制 TSV" toastMsg="已复制探测结果" />
                    <button type="button" className="btn btn-sm btn-sq" onClick={() => setSamples([])} disabled={running}>
                      <Trash2 size={13} />
                      清空
                    </button>
                  </>
                )}
              </div>
            </div>
            <div ref={singleChartWrapRef}>
              <LatencyChart points={samples} variant={chartVariant} />
            </div>
          </div>

          <div className="card card-tight">
            {samples.length === 0 ? (
              <div className="empty-state">点击「开始探测」，将在你的本机直接发起{execMode === 'browser' ? '浏览器' : '原生 ICMP/TCP'}探测</div>
            ) : (
              <>
                <div className="table-wrap desktop-only-table">
                  <table className="np-table">
                    <thead>
                      <tr>
                        <th>#</th>
                        <th>时间</th>
                        <th>目标</th>
                        <th>状态</th>
                        <th className="num">延迟 (ms)</th>
                        <th>说明</th>
                      </tr>
                    </thead>
                    <tbody>
                      {[...samples].reverse().map((s) => {
                        const showIp = Boolean(s.resolvedIp && s.resolvedIp !== s.target && !s.target.startsWith(`${s.resolvedIp}:`));
                        return (
                          <tr key={s.seq}>
                            <td className="mono" style={{ color: 'var(--muted)' }}>{s.seq}</td>
                            <td className="mono" style={{ color: 'var(--muted)' }}>{s.time}</td>
                            <td className="mono">
                              {s.target}
                              {showIp && (
                                <span style={{ color: 'var(--muted)', marginLeft: 6 }}>({s.resolvedIp})</span>
                              )}
                            </td>
                            <td>
                              <Pill tone={s.ok ? 'ok' : s.label === '超时' ? 'warn' : 'err'} sq>{s.label}</Pill>
                            </td>
                            <td className="num" style={{ fontWeight: 700 }}>{formatMs(s.rttMs)}</td>
                            <td style={{ color: 'var(--ink-2)', fontSize: 12 }}>{s.note}</td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>

                <div className="mobile-log-list">
                  {[...samples].reverse().map((s) => {
                    const showIp = Boolean(s.resolvedIp && s.resolvedIp !== s.target && !s.target.startsWith(`${s.resolvedIp}:`));
                    return (
                      <div key={s.seq} className="mobile-log-row">
                        <div className="mobile-log-top">
                          <div className="mobile-log-meta">
                            <span className="mono" style={{ color: 'var(--muted)', fontSize: 12 }}>#{s.seq}</span>
                            <span className="mono" style={{ color: 'var(--muted)', fontSize: 11.5 }}>{s.time}</span>
                            <Pill tone={s.ok ? 'ok' : s.label === '超时' ? 'warn' : 'err'} sq>{s.label}</Pill>
                          </div>
                          <span className="mono mobile-log-rtt" style={{ color: s.ok ? 'var(--ink)' : 'var(--err)' }}>
                            {s.rttMs != null ? `${formatMs(s.rttMs)} ms` : '—'}
                          </span>
                        </div>
                        <div className="mobile-log-sub">
                          <span className="mono" style={{ fontWeight: 600, color: 'var(--ink)' }}>
                            {s.target}
                            {showIp && <span style={{ color: 'var(--muted)', fontWeight: 400 }}> ({s.resolvedIp})</span>}
                          </span>
                          <span>{s.note}</span>
                        </div>
                      </div>
                    );
                  })}
                </div>
              </>
            )}
          </div>
        </>
      )}
    </div>
  );
};

import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  CheckCircle2,
  ChevronDown,
  ChevronUp,
  Download,
  Play,
  RefreshCw,
  SlidersHorizontal,
  Square,
  Trash2,
} from 'lucide-react';
import { CLIENT_VERSION, RELEASES_URL } from '../data/tools';
import { useApp } from '../context/AppContext';
import {
  isTauriNative,
  nativeBridge,
  type NativeTraceHop,
  type TraceStreamEvent,
} from '../services/nativeBridge';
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
  parseHostPort,
} from '../utils/format';
import { Banner, CopyButton, LatencyChart, PageHeader, Pill, StatBox } from '../components/ui';

type ExecMode = 'native' | 'browser' | 'agent' | 'cli';
type ProbeKind = 'ping' | 'tcping' | 'traceroute';
type BrowserProto = 'https' | 'http' | 'wss' | 'ws';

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

interface TraceMeta {
  host: string;
  targetIp: string | null;
  elapsedMs: number | null;
  reached: boolean;
  cancelled: boolean;
  rawNote: string | null;
}

const PRESET_PORTS = [443, 80, 8443, 8080, 22, 3306, 6379];

export const ProbePage: React.FC = () => {
  const { route } = useApp();
  const isNative = isTauriNative();
  const [execMode, setExecMode] = useState<ExecMode>(() => (isNative ? 'native' : 'browser'));
  const [engineMenuOpen, setEngineMenuOpen] = useState(false);
  const [kind, setKind] = useState<ProbeKind>('ping');
  const [target, setTarget] = useState(() => (isNative ? '223.5.5.5' : 'https://www.baidu.com'));
  const [port, setPort] = useState('443');
  const [browserProto, setBrowserProto] = useState<BrowserProto>('https');
  const [count, setCount] = useState<number>(6); // 0 = continuous
  const [intervalMs, setIntervalMs] = useState<number>(1000);
  const [timeoutMs, setTimeoutMs] = useState<number>(2500);
  const [traceMaxHops, setTraceMaxHops] = useState<number>(20);
  const [bustCache, setBustCache] = useState<boolean>(true);
  const [showParams, setShowParams] = useState(false);
  const [running, setRunning] = useState(false);

  const [samples, setSamples] = useState<SampleRow[]>([]);

  // Live streaming traceroute state
  const [traceHops, setTraceHops] = useState<NativeTraceHop[]>([]);
  const [traceProbingHop, setTraceProbingHop] = useState<number | null>(null);
  const [traceMeta, setTraceMeta] = useState<TraceMeta | null>(null);
  const [traceError, setTraceError] = useState<string | null>(null);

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
        void nativeBridge.tracerouteCancel().catch(() => {});
      }
    };
  }, [isNative]);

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
      void nativeBridge.tracerouteCancel().catch(() => {});
      setTraceProbingHop(null);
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

  const start = async () => {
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

    // True Hop-by-Hop Streaming Traceroute via Tauri v2 Channel
    if (execMode === 'native' && kind === 'traceroute') {
      setTraceHops([]);
      setTraceProbingHop(1);
      setTraceMeta({
        host: parsed.host,
        targetIp: null,
        elapsedMs: null,
        reached: false,
        cancelled: false,
        rawNote: null,
      });

      const handleEvent = (ev: TraceStreamEvent) => {
        if (ev.event === 'started') {
          setTraceMeta((prev) => ({
            host: ev.data.host,
            targetIp: ev.data.targetIp,
            elapsedMs: prev?.elapsedMs ?? null,
            reached: false,
            cancelled: false,
            rawNote: null,
          }));
        } else if (ev.event === 'probing') {
          setTraceProbingHop(ev.data.hop);
        } else if (ev.event === 'hop') {
          setTraceHops((prev) => {
            const idx = prev.findIndex((h) => h.hop === ev.data.hop);
            if (idx >= 0) {
              const next = [...prev];
              next[idx] = ev.data;
              return next;
            }
            return [...prev, ev.data].sort((a, b) => a.hop - b.hop);
          });
        } else if (ev.event === 'done') {
          setTraceProbingHop(null);
          setTraceMeta((prev) => ({
            host: ev.data.host,
            targetIp: prev?.targetIp ?? null,
            elapsedMs: ev.data.elapsedMs,
            reached: ev.data.reached,
            cancelled: ev.data.cancelled,
            rawNote: ev.data.rawNote,
          }));
        }
      };

      try {
        const finalRes = await nativeBridge.tracerouteStream(
          parsed.host,
          traceMaxHops,
          Math.min(timeoutMs, 3000),
          handleEvent,
        );
        // Ensure final snapshot is reconciled even if last channel frame raced.
        setTraceHops((prev) => (prev.length >= finalRes.hops.length ? prev : finalRes.hops));
        setTraceMeta((prev) => ({
          host: finalRes.host,
          targetIp: prev?.targetIp ?? null,
          elapsedMs: finalRes.elapsedMs,
          reached: prev?.reached || finalRes.hops.some((h) => h.reached),
          cancelled: prev?.cancelled ?? stopRef.current,
          rawNote: prev?.rawNote ?? finalRes.rawNote,
        }));
      } catch (err) {
        if (!stopRef.current) {
          setTraceError(err instanceof Error ? err.message : String(err));
        }
      } finally {
        setTraceProbingHop(null);
        setRunning(false);
      }
      return;
    }

    setSamples([]);

    const maxSeq = count === 0 ? Number.POSITIVE_INFINITY : count;
    for (let seq = 1; seq <= maxSeq; seq++) {
      if (stopRef.current) break;
      const tStart = performance.now();
      const timeStr = new Date().toLocaleTimeString('zh-CN', { hour12: false });
      let row: SampleRow;

      if (execMode === 'native') {
        try {
          if (kind === 'ping') {
            const res = await nativeBridge.ping(parsed.host, timeoutMs);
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
      setSamples((prev) => [...prev.slice(-199), row]);

      if (seq < maxSeq) {
        const spent = performance.now() - tStart;
        const wait = Math.max(150, intervalMs - spent);
        await sleep(wait);
      }
    }
    setRunning(false);
  };

  const tsv = useMemo(() => {
    const header = '#\t时间\t目标\t解析IP\t状态\t延迟(ms)\tTTL\t说明';
    const rows = samples.map(
      (s) => `${s.seq}\t${s.time}\t${s.target}\t${s.resolvedIp ?? ''}\t${s.label}\t${formatMs(s.rttMs)}\t${s.ttl ?? ''}\t${s.note}`,
    );
    return [header, ...rows].join('\n');
  }, [samples]);

  const traceTsv = useMemo(() => {
    if (traceHops.length === 0) return '';
    const header = '跳数\t节点IP\tRTT采样(ms)\t平均(ms)\t状态';
    const rows = traceHops.map(
      (h) =>
        `${h.hop}\t${h.ip ?? '*'}\t${h.rttsMs.map((v) => v.toFixed(1)).join(', ') || '*'}\t${formatMs(h.avgMs)}\t${h.reached ? '抵达终点' : h.timedOut ? '超时' : '正常'}`,
    );
    return [header, ...rows].join('\n');
  }, [traceHops]);

  const cliHost = parsed.host || '223.5.5.5';
  const cliCount = count === 0 ? 4 : count;
  const cliBlocks = [
    {
      title: 'Windows（CMD / PowerShell）',
      cmd:
        kind === 'ping'
          ? `ping -n ${cliCount} ${cliHost}`
          : `powershell -Command "1..${cliCount} | % { (Measure-Command { $r = Test-NetConnection ${cliHost} -Port ${effectivePort} -WarningAction SilentlyContinue }).TotalMilliseconds.ToString('F1') + ' ms -> ' + $r.TcpTestSucceeded }"`,
    },
    {
      title: 'macOS / Linux（终端）',
      cmd:
        kind === 'ping'
          ? `ping -c ${cliCount} ${cliHost}`
          : `for i in $(seq 1 ${cliCount}); do nc -zv -w 2 ${cliHost} ${effectivePort}; done`,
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
      ? 'Rust 原生引擎'
      : execMode === 'browser'
        ? '浏览器直连'
        : execMode === 'agent'
          ? '本机伴侣桥接'
          : '终端命令生成';

  const paramSummary =
    kind === 'traceroute'
      ? `${traceMaxHops} 跳 · ${(timeoutMs / 1000).toFixed(1)}s`
      : `${count === 0 ? '持续' : `${count}次`} · ${(intervalMs / 1000).toFixed(1)}s`;

  const engineOptions: Array<{ id: ExecMode; title: string; sub: string; tag: string }> = [
    ...(isNative
      ? [{ id: 'native' as ExecMode, title: 'Rust 原生引擎', sub: '直发真实 ICMP / 任意端口 TCPing / 逐跳流式路由追踪', tag: '推荐' }]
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
            ? 'Rust 原生引擎直发 ICMP Ping、任意端口 TCPing 与逐跳流式路由追踪'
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
        {/* Equal-width non-wrapping 3-tab (or 2-tab) switcher */}
        <div className={`seg-3${execMode !== 'native' ? ' seg-2' : ''}`} style={{ marginBottom: 12 }}>
          <button
            type="button"
            className={`seg-btn${kind === 'ping' ? ' active' : ''}`}
            onClick={() => {
              if (running) stop();
              setKind('ping');
            }}
          >
            {execMode === 'browser' ? 'HTTP Ping' : 'ICMP Ping'}
          </button>
          <button
            type="button"
            className={`seg-btn${kind === 'tcping' ? ' active' : ''}`}
            onClick={() => {
              if (running) stop();
              setKind('tcping');
            }}
          >
            TCPing
          </button>
          {execMode === 'native' && (
            <button
              type="button"
              className={`seg-btn${kind === 'traceroute' ? ' active' : ''}`}
              onClick={() => {
                if (running) stop();
                setKind('traceroute');
              }}
            >
              路由追踪
            </button>
          )}
        </div>

        {/* Hero Target Bar + Inline :port + Collapsible Params + Flush-Right Primary CTA */}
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

          <button
            type="button"
            className={`cmd-gear${showParams ? ' open' : ''}`}
            onClick={() => setShowParams((v) => !v)}
            title="探测参数配置"
          >
            <SlidersHorizontal size={14} />
            <span className="cmd-gear-text mono">{paramSummary}</span>
            {showParams ? <ChevronUp size={13} /> : <ChevronDown size={13} />}
          </button>

          {execMode !== 'cli' && (
            <button
              type="button"
              className={`btn cmd-cta${running ? ' btn-danger' : ' btn-cta'}`}
              disabled={badPortWarning}
              onClick={running ? stop : () => void start()}
            >
              {running ? <Square size={14} /> : <Play size={14} />}
              {running ? '停止' : kind === 'traceroute' ? '开始追踪' : '开始探测'}
            </button>
          )}
        </div>

        {/* Clean Single-Line Preset Strip */}
        {execMode !== 'cli' && (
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
                <button
                  key={p}
                  type="button"
                  className={`chip mono${effectivePort === p ? ' active' : ''}`}
                  onClick={() => setPort(String(p))}
                  title={blocked ? '该端口受浏览器安全策略禁用，请使用原生客户端或伴侣' : `端口 ${p}`}
                >
                  {p}
                  {blocked ? ' · 需伴侣' : ''}
                </button>
              );
            })}
          </div>
        )}

        {/* Collapsible Parameter Drawer */}
        {showParams && (
          <div className={`cmd-drawer${kind === 'traceroute' ? '' : ' cmd-drawer-3'}`}>
            {kind === 'traceroute' ? (
              <>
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
              端口 <strong className="mono">{effectivePort}</strong> 属于浏览器禁用端口，请切换到右上角的 <strong>{isNative ? 'Rust 原生引擎' : '本机伴侣桥接'}</strong> 执行真 TCPing。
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
        <div className="stack">
          {traceError && <Banner tone="err">{traceError}</Banner>}

          {(traceMeta || traceHops.length > 0) && (
            <div className="kpi-4">
              <StatBox
                label="目标主机"
                value={<span style={{ fontSize: 14 }}>{traceMeta?.host || parsed.host}</span>}
              />
              <StatBox
                label="已捕获跳数"
                value={String(traceHops.length)}
                tone="accent"
              />
              <StatBox
                label="有效响应跳"
                value={String(traceHops.filter((h) => !h.timedOut).length)}
                tone="ok"
              />
              <StatBox
                label="状态 / 耗时"
                value={
                  running
                    ? `探测 #${traceProbingHop ?? traceHops.length + 1}`
                    : traceMeta?.elapsedMs != null
                      ? `${(traceMeta.elapsedMs / 1000).toFixed(1)} s`
                      : '—'
                }
                tone={traceMeta?.reached ? 'ok' : undefined}
              />
            </div>
          )}

          <div className="card card-tight">
            <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '12px 16px', borderBottom: '1px solid var(--border)' }}>
              <div className="row" style={{ gap: 8 }}>
                <strong style={{ fontSize: 13.5 }}>逐跳路由轨迹</strong>
                {running ? (
                  <Pill tone="accent">
                    <span className="pulse-dot" />
                    正在探测第 #{traceProbingHop ?? traceHops.length + 1} 跳…
                  </Pill>
                ) : traceMeta?.reached ? (
                  <Pill tone="ok">✓ 已抵达目标</Pill>
                ) : traceMeta?.cancelled ? (
                  <Pill tone="warn">已手动停止</Pill>
                ) : null}
              </div>
              <div className="row" style={{ gap: 6 }}>
                {traceHops.length > 0 && (
                  <>
                    <CopyButton text={traceTsv} label="复制 TSV" toastMsg="已复制路由追踪结果" />
                    {!running && (
                      <button
                        type="button"
                        className="btn btn-sm btn-sq"
                        onClick={() => {
                          setTraceHops([]);
                          setTraceMeta(null);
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

            {traceHops.length === 0 && !running ? (
              <div className="empty-state">
                {traceMeta?.rawNote
                  ? `未解析到有效跳数：${traceMeta.rawNote}`
                  : '输入目标 IP 或域名，点击「开始追踪」逐跳实时查看路由轨迹'}
              </div>
            ) : (
              <>
                <div className="table-wrap desktop-only-table">
                  <table className="np-table">
                    <thead>
                      <tr>
                        <th style={{ width: 64 }}>跳数</th>
                        <th>节点 IP</th>
                        <th>RTT 采样</th>
                        <th className="num">平均延迟</th>
                        <th>状态</th>
                      </tr>
                    </thead>
                    <tbody>
                      {traceHops.map((h) => (
                        <tr key={h.hop} className="hop-enter">
                          <td className="mono" style={{ color: 'var(--muted)' }}>#{h.hop}</td>
                          <td className="mono" style={{ fontWeight: 700 }}>{h.ip ?? '*'}</td>
                          <td className="mono" style={{ fontSize: 12, color: 'var(--ink-2)' }}>
                            {h.rttsMs.length > 0 ? h.rttsMs.map((v) => `${v.toFixed(1)} ms`).join(' / ') : '* *'}
                          </td>
                          <td className="num" style={{ fontWeight: 700 }}>{h.avgMs != null ? `${formatMs(h.avgMs)} ms` : '—'}</td>
                          <td>
                            {h.reached ? (
                              <Pill tone="ok" sq>✓ 抵达终点</Pill>
                            ) : h.timedOut ? (
                              <Pill tone="warn" sq>超时 / 隐藏</Pill>
                            ) : (
                              <Pill tone="ok" sq>正常</Pill>
                            )}
                          </td>
                        </tr>
                      ))}
                      {running && traceProbingHop != null && (
                        <tr style={{ background: 'var(--surface-2)' }}>
                          <td className="mono" style={{ color: 'var(--accent)', fontWeight: 700 }}>#{traceProbingHop}</td>
                          <td colSpan={4} style={{ color: 'var(--muted)' }}>
                            <span className="row" style={{ gap: 8 }}>
                              <span className="pulse-dot" />
                              等待第 {traceProbingHop} 跳 ICMP 回包…
                            </span>
                          </td>
                        </tr>
                      )}
                    </tbody>
                  </table>
                </div>

                <div className="mobile-log-list">
                  {traceHops.map((h) => (
                    <div key={h.hop} className="mobile-log-row hop-enter">
                      <div className="mobile-log-top">
                        <div className="mobile-log-meta">
                          <span className="mono" style={{ color: 'var(--muted)', fontSize: 12 }}>#{h.hop}</span>
                          <span className="mono" style={{ fontWeight: 700, fontSize: 13 }}>{h.ip ?? '*'}</span>
                          {h.reached ? (
                            <Pill tone="ok" sq>✓ 终点</Pill>
                          ) : (
                            <Pill tone={h.timedOut ? 'warn' : 'ok'} sq>{h.timedOut ? '超时' : '正常'}</Pill>
                          )}
                        </div>
                        <span className="mono mobile-log-rtt">{h.avgMs != null ? `${formatMs(h.avgMs)} ms` : '—'}</span>
                      </div>
                      <div className="mobile-log-sub mono">
                        {h.rttsMs.length > 0 ? `采样：${h.rttsMs.map((v) => `${v.toFixed(1)} ms`).join(' / ')}` : '* * 节点未返回 ICMP 超时报文'}
                      </div>
                    </div>
                  ))}
                  {running && traceProbingHop != null && (
                    <div className="mobile-log-row" style={{ background: 'var(--surface-2)' }}>
                      <div className="mobile-log-top">
                        <div className="mobile-log-meta">
                          <span className="mono" style={{ color: 'var(--accent)', fontWeight: 700, fontSize: 12 }}>#{traceProbingHop}</span>
                          <span className="pulse-dot" />
                          <span style={{ fontSize: 12.5, color: 'var(--muted)' }}>等待第 {traceProbingHop} 跳回包…</span>
                        </div>
                      </div>
                    </div>
                  )}
                </div>
              </>
            )}
          </div>
        </div>
      ) : (
        <>
          <div className="kpi-4">
            <StatBox label="已发 / 成功" value={`${stats.sent} / ${stats.ok}`} />
            <StatBox
              label="丢包率"
              value={`${stats.lossPct.toFixed(0)}%`}
              tone={stats.sent === 0 ? undefined : stats.lossPct >= 50 ? 'err' : stats.lossPct > 0 ? 'warn' : 'ok'}
            />
            <StatBox
              label="平均延迟"
              value={stats.avg !== null ? `${formatMs(stats.avg)} ms` : '—'}
              tone={stats.avg !== null ? 'accent' : undefined}
            />
            <StatBox
              label="最快 / 抖动"
              value={
                stats.best !== null
                  ? `${formatMs(stats.best)} / ±${formatMs(stats.stdev)}`
                  : '—'
              }
              tone={stats.best !== null ? 'ok' : undefined}
            />
          </div>

          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 6 }}>
              <strong style={{ fontSize: 13.5 }}>实时延迟趋势（最近 40 次）</strong>
              <div className="row">
                {samples.length > 0 && (
                  <>
                    <CopyButton text={tsv} label="复制 TSV" toastMsg="已复制探测结果" />
                    <button type="button" className="btn btn-sm btn-sq" onClick={() => setSamples([])} disabled={running}>
                      <Trash2 size={13} />
                      清空
                    </button>
                  </>
                )}
              </div>
            </div>
            <LatencyChart points={samples} />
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

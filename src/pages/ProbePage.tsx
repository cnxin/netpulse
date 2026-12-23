import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  CheckCircle2,
  Cpu,
  Download,
  Globe,
  Laptop,
  Play,
  RefreshCw,
  Route,
  Square,
  Terminal,
  Trash2,
} from 'lucide-react';
import { CLIENT_VERSION, RELEASES_URL } from '../data/tools';
import { useApp } from '../context/AppContext';
import { isTauriNative, nativeBridge, type NativeTracerouteResult } from '../services/nativeBridge';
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

const PRESET_PORTS = [443, 80, 8443, 8080, 22, 3306, 6379];

export const ProbePage: React.FC = () => {
  const { route } = useApp();
  const isNative = isTauriNative();
  const [execMode, setExecMode] = useState<ExecMode>(() => (isNative ? 'native' : 'browser'));
  const [kind, setKind] = useState<ProbeKind>('ping');
  const [target, setTarget] = useState(() => (isNative ? '223.5.5.5' : 'https://www.baidu.com'));
  const [port, setPort] = useState('443');
  const [browserProto, setBrowserProto] = useState<BrowserProto>('https');
  const [count, setCount] = useState<number>(6); // 0 = continuous
  const [intervalMs, setIntervalMs] = useState<number>(1000);
  const [timeoutMs, setTimeoutMs] = useState<number>(2500);
  const [traceMaxHops, setTraceMaxHops] = useState<number>(20);
  const [bustCache, setBustCache] = useState<boolean>(true);
  const [running, setRunning] = useState(false);
  const [samples, setSamples] = useState<SampleRow[]>([]);
  const [traceResult, setTraceResult] = useState<NativeTracerouteResult | null>(null);
  const [traceError, setTraceError] = useState<string | null>(null);

  const [agentCfg, setAgentCfg] = useState<AgentConfig>(() => loadAgentConfig());
  const [agentHealth, setAgentHealth] = useState<AgentHealth | null>(null);
  const [agentStatusMsg, setAgentStatusMsg] = useState<string | null>(null);
  const [agentChecking, setAgentChecking] = useState(false);
  const [showGuide, setShowGuide] = useState(true);

  const stopRef = useRef(false);
  const timerRef = useRef<number | null>(null);

  useEffect(() => {
    if (route.query) {
      setTarget(route.query);
    }
  }, [route.query]);

  useEffect(() => {
    return () => {
      stopRef.current = true;
      if (timerRef.current) window.clearTimeout(timerRef.current);
    };
  }, []);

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

    if (execMode === 'native' && kind === 'traceroute') {
      setTraceResult(null);
      try {
        const res = await nativeBridge.traceroute(parsed.host, traceMaxHops, Math.min(timeoutMs, 3000));
        if (!stopRef.current) {
          setTraceResult(res);
        }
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
        const coldHint = seq === 1 && res.ok ? ' · 首包含 DNS/TCP/TLS 握手' : '';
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
    if (!traceResult) return '';
    const header = '跳数\t节点IP\tRTT采样(ms)\t平均(ms)\t状态';
    const rows = traceResult.hops.map(
      (h) =>
        `${h.hop}\t${h.ip ?? '*'}\t${h.rttsMs.map((v) => v.toFixed(1)).join(', ') || '*'}\t${formatMs(h.avgMs)}\t${h.timedOut ? '超时' : '正常'}`,
    );
    return [header, ...rows].join('\n');
  }, [traceResult]);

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
    if (m !== 'native' && kind === 'traceroute') {
      setKind('ping');
    }
    if ((m === 'agent' || m === 'native') && target.startsWith('http')) {
      setTarget(parsed.host || '223.5.5.5');
    } else if (m === 'browser' && target === '223.5.5.5') {
      setTarget('https://www.baidu.com');
    }
  };

  return (
    <div className="stack">
      <PageHeader
        title={isNative ? '连通诊断（Ping / TCPing / 路由追踪）' : '连通诊断（Ping / TCPing）'}
        subtitle={
          isNative
            ? '内置 Rust 原生网络引擎，免配置直发 ICMP Ping、任意端口 TCPing 与逐跳路由追踪'
            : '所有探测均在访客本机发起（无远程服务器中转）；按需切换浏览器直连或真 ICMP/TCPing 本机伴侣'
        }
        badge={<Pill tone="ok">{isNative ? 'Rust 原生引擎' : '访客本机执行'}</Pill>}
      />

      <div className="mode-grid" role="tablist" aria-label="探测执行方式">
        {isNative && (
          <button
            type="button"
            className={`mode-card${execMode === 'native' ? ' active' : ''}`}
            onClick={() => switchMode('native')}
          >
            <div className="mode-card-title">
              <span className="row" style={{ gap: 6 }}>
                <Cpu size={15} />
                Rust 原生引擎
              </span>
              <Pill tone="ok" sq>免配置</Pill>
            </div>
            <div className="mode-card-desc">
              直接调用桌面端 Rust 异步后端执行真实 ICMP Ping、22/3306 等任意端口 TCPing 与逐跳 Traceroute。
            </div>
          </button>
        )}

        <button
          type="button"
          className={`mode-card${execMode === 'browser' ? ' active' : ''}`}
          onClick={() => switchMode('browser')}
        >
          <div className="mode-card-title">
            <span className="row" style={{ gap: 6 }}>
              <Globe size={15} />
              浏览器直连
            </span>
            <Pill tone="ok" sq>免安装</Pill>
          </div>
          <div className="mode-card-desc">
            由浏览器 / WebView 直接发 HTTP(S) / WebSocket 握手，测量包含 TLS 的应用层往返延迟。
          </div>
        </button>

        {!isNative && (
          <button
            type="button"
            className={`mode-card${execMode === 'agent' ? ' active' : ''}`}
            onClick={() => switchMode('agent')}
          >
            <div className="mode-card-title">
              <span className="row" style={{ gap: 6 }}>
                <Laptop size={15} />
                本机伴侣桥接
              </span>
              <Pill tone={agentHealth ? 'ok' : 'accent'} sq>{agentHealth ? '已连接' : '真 ICMP/TCP'}</Pill>
            </div>
            <div className="mode-card-desc">
              连接运行在你电脑上的零依赖 127.0.0.1 脚本（Token 鉴权），支持真实 ICMP Ping 与 22/3306 等任意端口 TCPing。
            </div>
          </button>
        )}

        <button
          type="button"
          className={`mode-card${execMode === 'cli' ? ' active' : ''}`}
          onClick={() => switchMode('cli')}
        >
          <div className="mode-card-title">
            <span className="row" style={{ gap: 6 }}>
              <Terminal size={15} />
              本机命令 / 客户端
            </span>
            <Pill sq>一键复制</Pill>
          </div>
          <div className="mode-card-desc">
            实时生成 Windows / macOS / Linux 终端命令，方便在服务器或跳板机中直接执行。
          </div>
        </button>
      </div>

      <div className="card">
        <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 12 }}>
          <div className="seg">
            <button
              type="button"
              className={`seg-btn${kind === 'ping' ? ' active' : ''}`}
              onClick={() => {
                if (running) stop();
                setKind('ping');
              }}
            >
              {execMode === 'browser' ? 'HTTP(S) Ping' : 'ICMP Ping'}
            </button>
            <button
              type="button"
              className={`seg-btn${kind === 'tcping' ? ' active' : ''}`}
              onClick={() => {
                if (running) stop();
                setKind('tcping');
              }}
            >
              {execMode === 'browser' ? '端口握手探测 (HTTPS/WS)' : 'TCPing（任意端口）'}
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
                <Route size={13} />
                路由追踪 (Traceroute)
              </button>
            )}
          </div>

          {execMode !== 'cli' && (
            <div className="row-wrap" style={{ fontSize: 12 }}>
              <span style={{ color: 'var(--muted)' }}>快捷目标：</span>
              {(execMode === 'browser'
                ? ['https://www.baidu.com', 'https://dns.alidns.com/resolve', 'https://github.com', 'https://www.cloudflare.com']
                : ['223.5.5.5', '119.29.29.29', '1.1.1.1', 'github.com']
              ).map((preset) => (
                <button key={preset} type="button" className="chip" onClick={() => setTarget(preset)}>
                  {preset.replace(/^https:\/\//, '').split('/')[0]}
                </button>
              ))}
            </div>
          )}
        </div>

        <div className="row-wrap">
          {execMode === 'browser' && kind === 'tcping' && (
            <select
              className="select select-sm"
              style={{ height: 38, fontSize: 13 }}
              value={browserProto}
              onChange={(e) => {
                const p = e.target.value as BrowserProto;
                setBrowserProto(p);
                if (p === 'http' || p === 'ws') setPort('80');
                else setPort('443');
              }}
              aria-label="探测协议"
            >
              <option value="https">HTTPS</option>
              <option value="wss">WSS</option>
              <option value="http">HTTP</option>
              <option value="ws">WS</option>
            </select>
          )}
          <input
            className="input mono flex-1"
            style={{ minWidth: 200 }}
            value={target}
            onChange={(e) => setTarget(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === 'Enter' && execMode !== 'cli' && !running) void start();
            }}
            placeholder={execMode === 'browser' ? '输入域名或 URL，如 https://www.baidu.com' : '输入 IP 或域名，如 223.5.5.5 / github.com'}
          />
          {kind === 'tcping' && (
            <input
              className="input mono"
              style={{ width: 96 }}
              value={port}
              onChange={(e) => setPort(e.target.value.replace(/\D/g, '').slice(0, 5))}
              placeholder="端口"
              aria-label="端口号"
            />
          )}
          {execMode !== 'cli' && (
            <button
              type="button"
              className={`btn${running ? ' btn-danger' : ' btn-cta'}`}
              disabled={badPortWarning}
              onClick={running ? stop : () => void start()}
            >
              {running ? <Square size={14} /> : <Play size={14} />}
              {running ? '停止' : '开始探测'}
            </button>
          )}
        </div>

        {kind === 'tcping' && (
          <div className="row-wrap" style={{ marginTop: 8 }}>
            <span style={{ fontSize: 12, color: 'var(--muted)' }}>常用端口：</span>
            {PRESET_PORTS.map((p) => {
              const blocked = execMode === 'browser' && BROWSER_BAD_PORTS.has(p);
              return (
                <button
                  key={p}
                  type="button"
                  className={`chip mono${effectivePort === p ? ' active' : ''}`}
                  onClick={() => setPort(String(p))}
                  title={blocked ? '该端口受浏览器安全策略禁用，请切换至「本机伴侣桥接」或客户端' : `端口 ${p}`}
                >
                  {p}
                  {blocked ? ' · 需伴侣' : ''}
                </button>
              );
            })}
          </div>
        )}

        <div className="row-wrap" style={{ marginTop: 12 }}>
          {kind === 'traceroute' ? (
            <>
              <label className="row" style={{ fontSize: 12, color: 'var(--ink-2)' }}>
                最大跳数
                <select className="select select-sm" value={traceMaxHops} onChange={(e) => setTraceMaxHops(Number(e.target.value))}>
                  <option value={15}>15 跳</option>
                  <option value={20}>20 跳</option>
                  <option value={30}>30 跳</option>
                </select>
              </label>
              <label className="row" style={{ fontSize: 12, color: 'var(--ink-2)' }}>
                每跳超时
                <select className="select select-sm" value={timeoutMs} onChange={(e) => setTimeoutMs(Number(e.target.value))}>
                  <option value={1000}>1 秒</option>
                  <option value={1500}>1.5 秒</option>
                  <option value={2500}>2.5 秒</option>
                </select>
              </label>
            </>
          ) : (
            <>
              <label className="row" style={{ fontSize: 12, color: 'var(--ink-2)' }}>
                次数
                <select className="select select-sm" value={count} onChange={(e) => setCount(Number(e.target.value))}>
                  <option value={4}>4 次</option>
                  <option value={6}>6 次</option>
                  <option value={10}>10 次</option>
                  <option value={20}>20 次</option>
                  {execMode !== 'cli' && <option value={0}>持续探测</option>}
                </select>
              </label>
              {execMode !== 'cli' && (
                <>
                  <label className="row" style={{ fontSize: 12, color: 'var(--ink-2)' }}>
                    间隔
                    <select className="select select-sm" value={intervalMs} onChange={(e) => setIntervalMs(Number(e.target.value))}>
                      <option value={500}>0.5 秒</option>
                      <option value={1000}>1 秒</option>
                      <option value={2000}>2 秒</option>
                    </select>
                  </label>
                  <label className="row" style={{ fontSize: 12, color: 'var(--ink-2)' }}>
                    超时
                    <select className="select select-sm" value={timeoutMs} onChange={(e) => setTimeoutMs(Number(e.target.value))}>
                      <option value={1500}>1.5 秒</option>
                      <option value={2500}>2.5 秒</option>
                      <option value={5000}>5 秒</option>
                    </select>
                  </label>
                </>
              )}
              {execMode === 'browser' && kind === 'ping' && (
                <label className="row" style={{ fontSize: 12, color: 'var(--ink-2)', cursor: 'pointer' }}>
                  <input type="checkbox" checked={bustCache} onChange={(e) => setBustCache(e.target.checked)} />
                  附加随机参数防缓存（?_np=）
                </label>
              )}
            </>
          )}
        </div>
      </div>

      {execMode === 'browser' && (
        <Banner tone={badPortWarning || mixedContentWarning ? 'warn' : 'accent'}>
          {badPortWarning ? (
            <>
              端口 <strong className="mono">{effectivePort}</strong> 属于 WHATWG 浏览器禁用端口（如 22/23/25/53/110/143 等），任何网页均无法直接发起连接。请切换到上方的 <strong>「本机伴侣桥接」</strong> 或使用客户端执行真 TCPing。
            </>
          ) : mixedContentWarning ? (
            <>
              当前页面通过 <strong>HTTPS</strong> 加载，浏览器安全策略会阻止直接请求远程明文 <span className="mono">http://</span> / <span className="mono">ws://</span>（混合内容限制）。请改用 HTTPS/WSS 协议，或切换至「本机伴侣桥接」。
            </>
          ) : (
            <>
              <strong>能力说明（如实提示）：</strong>浏览器直连模式由你的设备直接发包，但测的是 <strong>HTTP(S) / WebSocket 应用层往返耗时</strong>（首包含 DNS + TCP + TLS 握手，通常会比原生 ICMP Ping 略高；<span className="mono">no-cors</span> 模式下无法读取具体 HTTP 状态码）。需要精确 ICMP Ping 或 22/3306 等端口探测时，请切换到「本机伴侣桥接」或下载客户端。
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
                  placeholder="粘贴启动后打印的 48 位十六进制 Token"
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
              记住连接信息到本机浏览器（默认仅当前标签页有效）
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
                <strong>两步开启真 ICMP Ping & 任意端口 TCPing（需 Node.js 18+，零第三方依赖）：</strong>
                脚本仅监听 <span className="mono">127.0.0.1</span>（不对外暴露），且每次启动都会生成随机密钥，防止任意网页调用你的本机网络。
              </div>
              <div className="row-wrap">
                <a href="./downloads/netpulse-agent.mjs" download="netpulse-agent.mjs" className="btn btn-sm btn-sq">
                  <Download size={13} />
                  下载 netpulse-agent.mjs
                </a>
                <code className="pill sq mono" style={{ padding: '6px 10px' }}>node netpulse-agent.mjs</code>
                <CopyButton text="node netpulse-agent.mjs" label="复制启动命令" />
              </div>
              <div style={{ fontSize: 11.5, color: 'var(--muted)', marginTop: 8 }}>
                提示：Chrome / Edge / Firefox 均允许 HTTPS 网页访问本机 <span className="mono">http://127.0.0.1</span>；若 Safari 在 HTTPS 页面下拦截本地回环请求，建议改用 Chrome/Edge 或直接下载 NetPulse 原生客户端。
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
          <div className="card" style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap' }}>
            <div>
              <strong>想免命令行直接看图表、多目标对比和 MTR 路由追踪？</strong>
              <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 2 }}>
                下载 NetPulse {CLIENT_VERSION}（Windows 绿色免安装 / macOS / Linux）。
              </div>
            </div>
            <a href={RELEASES_URL} target="_blank" rel="noreferrer" className="btn btn-cta btn-sm">
              <Download size={13} />
              下载客户端
            </a>
          </div>
        </div>
      ) : execMode === 'native' && kind === 'traceroute' ? (
        <div className="stack">
          {traceError && <Banner tone="err">{traceError}</Banner>}
          {traceResult && (
            <div className="stat-grid">
              <StatBox label="目标主机" value={traceResult.host} />
              <StatBox label="捕获跳数" value={String(traceResult.hops.length)} tone="accent" />
              <StatBox
                label="有效响应跳"
                value={String(traceResult.hops.filter((h) => !h.timedOut).length)}
                tone="ok"
              />
              <StatBox label="总耗时" value={`${(traceResult.elapsedMs / 1000).toFixed(1)} s`} />
            </div>
          )}
          <div className="card card-tight">
            <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '10px 14px', borderBottom: '1px solid var(--border)' }}>
              <strong style={{ fontSize: 13.5 }}>逐跳路由追踪结果</strong>
              {traceResult && traceResult.hops.length > 0 && (
                <CopyButton text={traceTsv} label="复制 TSV" toastMsg="已复制路由追踪结果" />
              )}
            </div>
            {running ? (
              <div className="empty-state">
                <RefreshCw size={16} className="spin" style={{ marginRight: 8, verticalAlign: 'middle' }} />
                正在执行系统免 root 路由追踪，通常需要 5–20 秒...
              </div>
            ) : !traceResult ? (
              <div className="empty-state">输入目标 IP 或域名，点击「开始探测」运行 Rust 原生路由追踪</div>
            ) : traceResult.hops.length === 0 ? (
              <div className="empty-state">未解析到有效跳数{traceResult.rawNote ? `：${traceResult.rawNote}` : ''}</div>
            ) : (
              <>
                <div className="table-wrap desktop-only-table">
                  <table className="np-table">
                    <thead>
                      <tr>
                        <th>跳数</th>
                        <th>节点 IP</th>
                        <th>RTT 采样 (ms)</th>
                        <th className="num">平均延迟</th>
                        <th>状态</th>
                      </tr>
                    </thead>
                    <tbody>
                      {traceResult.hops.map((h) => (
                        <tr key={h.hop}>
                          <td className="mono" style={{ color: 'var(--muted)' }}>{h.hop}</td>
                          <td className="mono" style={{ fontWeight: 600 }}>{h.ip ?? '*'}</td>
                          <td className="mono" style={{ fontSize: 12, color: 'var(--ink-2)' }}>
                            {h.rttsMs.length > 0 ? h.rttsMs.map((v) => `${v.toFixed(1)} ms`).join(' / ') : '* * *'}
                          </td>
                          <td className="num mono" style={{ fontWeight: 700 }}>{formatMs(h.avgMs)}</td>
                          <td>
                            <Pill tone={h.timedOut ? 'warn' : 'ok'} sq>{h.timedOut ? '超时 / 隐藏' : '正常'}</Pill>
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
                <div className="mobile-log-list">
                  {traceResult.hops.map((h) => (
                    <div key={h.hop} className="mobile-log-row">
                      <div className="mobile-log-top">
                        <div className="mobile-log-meta">
                          <span className="mono" style={{ color: 'var(--muted)', fontSize: 12 }}>#{h.hop}</span>
                          <span className="mono" style={{ fontWeight: 700, fontSize: 13 }}>{h.ip ?? '*'}</span>
                          <Pill tone={h.timedOut ? 'warn' : 'ok'} sq>{h.timedOut ? '超时' : '正常'}</Pill>
                        </div>
                        <span className="mono mobile-log-rtt">{h.avgMs != null ? `${formatMs(h.avgMs)} ms` : '—'}</span>
                      </div>
                      <div className="mobile-log-sub mono">
                        {h.rttsMs.length > 0 ? `采样：${h.rttsMs.map((v) => `${v.toFixed(1)} ms`).join(' / ')}` : '* * * 节点未返回 ICMP 超时报文'}
                      </div>
                    </div>
                  ))}
                </div>
              </>
            )}
          </div>
        </div>
      ) : (
        <>
          <div className="stat-grid">
            <StatBox label="已发 / 成功" value={`${stats.sent} / ${stats.ok}`} />
            <StatBox
              label="丢包率"
              value={`${stats.lossPct.toFixed(0)}%`}
              tone={stats.sent === 0 ? undefined : stats.lossPct >= 50 ? 'err' : stats.lossPct > 0 ? 'warn' : 'ok'}
            />
            <StatBox label="最近 (ms)" value={formatMs(stats.last)} />
            <StatBox label="平均 (ms)" value={formatMs(stats.avg)} tone={stats.avg !== null ? 'accent' : undefined} />
            <StatBox label="最快 (ms)" value={formatMs(stats.best)} tone={stats.best !== null ? 'ok' : undefined} />
            <StatBox label="最慢 (ms)" value={formatMs(stats.worst)} />
            <StatBox label="抖动 (ms)" value={formatMs(stats.stdev)} />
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

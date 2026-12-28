import React, { useRef, useState } from 'react';
import {
  FloatingArrow,
  FloatingPortal,
  arrow,
  autoUpdate,
  flip,
  offset,
  safePolygon,
  shift,
  useClick,
  useDismiss,
  useFloating,
  useHover,
  useInteractions,
  useRole,
} from '@floating-ui/react';
import {
  Activity,
  ArrowLeft,
  ArrowLeftRight,
  BadgeCheck,
  BellRing,
  BookOpen,
  Braces,
  Calculator,
  Check,
  CheckCircle2,
  ClipboardCheck,
  Clock,
  Code2,
  Columns3,
  Copy,
  Cpu,
  FileCode2,
  FileDiff,
  FilePenLine,
  FileSearch,
  FolderUp,
  Gauge,
  GitCompareArrows,
  Globe,
  Grid2x2,
  Info,
  Lock,
  MapPin,
  Network,
  Plug,
  Power,
  Puzzle,
  Radar,
  Radio,
  Regex,
  Rocket,
  Ruler,
  ScrollText,
  Server,
  Shield,
  ShieldAlert,
  ShieldCheck,
  Sparkles,
  Terminal,
  Timer,
  TriangleAlert,
  Waves,
  Waypoints,
  Wifi,
  XCircle,
} from 'lucide-react';
import type { Tone } from '../data/tools';
import { copyText } from '../utils/format';
import { useApp } from '../context/AppContext';

export const ToolGlyph: React.FC<{ id: string; size?: number }> = ({ id, size = 18 }) => {
  const p = { size, strokeWidth: 1.85 };
  switch (id) {
    case 'site-check': return <Globe {...p} />;
    case 'speedtest': return <Gauge {...p} />;
    case 'dns': return <Network {...p} />;
    case 'ip-geo': return <MapPin {...p} />;
    case 'whois': return <BadgeCheck {...p} />;
    case 'icp': return <ShieldCheck {...p} />;
    case 'api-debug': return <Rocket {...p} />;
    case 'har': return <FileSearch {...p} />;
    case 'regex': return <Regex {...p} />;
    case 'ws-debug': return <Radio {...p} />;
    case 'reference': return <BookOpen {...p} />;
    case 'codec': return <Code2 {...p} />;
    case 'subnet': return <Calculator {...p} />;
    case 'converter': return <ArrowLeftRight {...p} />;
    case 'bandwidth': return <Activity {...p} />;
    case 'config-diff': return <FileDiff {...p} />;
    case 'config-lint': return <ShieldAlert {...p} />;
    case 'vendor-cli': return <Columns3 {...p} />;
    case 'ops-calc': return <Braces {...p} />;
    case 'optical': return <Sparkles {...p} />;
    case 'lan-scan': return <Radar {...p} />;
    case 'port-scan': return <Shield {...p} />;
    case 'sys-info': return <Cpu {...p} />;
    case 'tls-cert': return <Lock {...p} />;
    case 'http-timing': return <Timer {...p} />;
    case 'proxy-test': return <Waypoints {...p} />;
    case 'monitor': return <BellRing {...p} />;
    case 'socket-debug': return <Plug {...p} />;
    case 'pmtud': return <Ruler {...p} />;
    case 'wol': return <Power {...p} />;
    case 'service-discovery': return <Radio {...p} />;
    case 'ip-matrix': return <Grid2x2 {...p} />;
    case 'syslog': return <ScrollText {...p} />;
    case 'twamp': return <GitCompareArrows {...p} />;
    case 'file-server': return <FolderUp {...p} />;
    case 'cutover-clock': return <Clock {...p} />;
    case 'snmp': return <Network {...p} />;
    case 'bench': return <Gauge {...p} />;
    case 'capture': return <FileSearch {...p} />;
    case 'assets': return <Server {...p} />;
    case 'wifi-info': return <Wifi {...p} />;
    case 'terminal': return <Terminal {...p} />;
    case 'topology': return <Waypoints {...p} />;
    case 'shark': return <Waves {...p} />;
    case 'cutover-ops': return <ClipboardCheck {...p} />;
    case 'net-checkup': return <ShieldCheck {...p} />;
    case 'log-workbench': return <FileCode2 {...p} />;
    case 'text-editor': return <FilePenLine {...p} />;
    case 'extensions': return <Puzzle {...p} />;
    default: return <Globe {...p} />;
  }
};

export const PageHeader: React.FC<{
  title: string;
  subtitle?: string;
  badge?: React.ReactNode;
  back?: boolean;
  actions?: React.ReactNode;
}> = ({ title, subtitle, badge, back, actions }) => {
  const { goBack, expandPageSubtitle, toggleExpandPageSubtitle, locale } = useApp();
  const [infoOpen, setInfoOpen] = useState(false);
  const arrowRef = useRef<SVGSVGElement | null>(null);

  const { refs, floatingStyles, context } = useFloating({
    open: infoOpen,
    onOpenChange: setInfoOpen,
    placement: 'bottom-start',
    strategy: 'fixed',
    whileElementsMounted: autoUpdate,
    middleware: [
      offset(8),
      flip({ fallbackAxisSideDirection: 'start' }),
      shift({ padding: 10 }),
      arrow({ element: arrowRef }),
    ],
  });

  const hover = useHover(context, {
    mouseOnly: true,
    delay: { open: 140, close: 120 },
    handleClose: safePolygon({ buffer: 2 }),
  });
  const click = useClick(context);
  const dismiss = useDismiss(context);
  const role = useRole(context, { role: 'dialog' });
  const { getReferenceProps, getFloatingProps } = useInteractions([hover, click, dismiss, role]);

  const isEmptyOnMobile = !badge && !subtitle && !actions;

  return (
    <div
      className={`page-header hide-mobile-title${expandPageSubtitle ? ' is-expanded' : ' is-compact'}${isEmptyOnMobile ? ' mobile-empty' : ''}`}
    >
      <div className="page-header-left">
        {back && (
          <button type="button" className="back-chip" onClick={goBack} aria-label="返回">
            <ArrowLeft size={15} />
          </button>
        )}
        <div className="page-header-copy">
          <div className="page-title-row">
            <h1 className="page-title">
              <span className="page-title-text">{title}</span>
            </h1>
            {badge && <span className="page-header-badge">{badge}</span>}
            {subtitle && (
              <>
                <button
                  ref={refs.setReference}
                  type="button"
                  className={`page-info-btn${infoOpen ? ' open' : ''}${expandPageSubtitle ? ' mobile-only-info' : ''}`}
                  aria-label={locale === 'en' ? 'Module description' : '查看功能说明'}
                  aria-expanded={infoOpen}
                  {...getReferenceProps()}
                >
                  <Info size={13} />
                  <span className="page-info-label">{locale === 'en' ? 'Info' : '说明'}</span>
                </button>
                {infoOpen && (
                  <FloatingPortal>
                    <div
                      ref={refs.setFloating}
                      style={floatingStyles}
                      className="np-info-popover"
                      {...getFloatingProps()}
                    >
                      <div className="np-info-popover-title">{title}</div>
                      <div className="np-info-popover-body">{subtitle}</div>
                      <div className="np-info-popover-foot">
                        <span>{locale === 'en' ? 'Compact workspace header' : '紧凑工作区页头'}</span>
                        <button
                          type="button"
                          className="np-info-popover-toggle"
                          onClick={() => {
                            toggleExpandPageSubtitle();
                            setInfoOpen(false);
                          }}
                        >
                          {expandPageSubtitle
                            ? (locale === 'en' ? 'Keep compact' : '保持收起')
                            : (locale === 'en' ? 'Always expand on desktop' : '桌面端常驻展开')}
                        </button>
                      </div>
                      <FloatingArrow
                        ref={arrowRef}
                        context={context}
                        width={10}
                        height={5}
                        fill="var(--surface)"
                        stroke="var(--border-strong)"
                        strokeWidth={1}
                      />
                    </div>
                  </FloatingPortal>
                )}
              </>
            )}
          </div>
          {subtitle && expandPageSubtitle && <p className="page-subtitle">{subtitle}</p>}
        </div>
      </div>
      {actions && <div className="page-header-actions">{actions}</div>}
    </div>
  );
};

export const Pill: React.FC<{
  children: React.ReactNode;
  tone?: Tone | 'neutral';
  sq?: boolean;
  mono?: boolean;
  title?: string;
}> = ({ children, tone = 'neutral', sq, mono, title }) => (
  <span
    title={title}
    className={`pill${tone === 'neutral' ? '' : ` ${tone}`}${sq ? ' sq' : ''}${mono ? ' mono' : ''}`}
  >
    {children}
  </span>
);

export const Banner: React.FC<{
  tone?: 'accent' | 'ok' | 'warn' | 'err';
  children: React.ReactNode;
}> = ({ tone = 'accent', children }) => {
  const Icon = tone === 'ok' ? CheckCircle2 : tone === 'warn' ? TriangleAlert : tone === 'err' ? XCircle : Info;
  return (
    <div className={`banner${tone === 'accent' ? '' : ` ${tone}`}`}>
      <Icon size={16} />
      <div style={{ minWidth: 0, flex: 1 }}>{children}</div>
    </div>
  );
};

export const Copyable: React.FC<{
  value: string;
  display?: string;
  mono?: boolean;
  label?: string;
}> = ({ value, display, mono = true, label = '已复制到剪贴板' }) => {
  const { toast } = useApp();
  const [copied, setCopied] = React.useState(false);
  const onCopy = async () => {
    const ok = await copyText(value);
    if (ok) {
      setCopied(true);
      toast(label);
      window.setTimeout(() => setCopied(false), 1200);
    }
  };
  return (
    <button type="button" className={`copyable${mono ? ' mono' : ''}`} onClick={onCopy} title="点击复制">
      <span>{display ?? value}</span>
      {copied ? <Check size={13} className="copy-ico" style={{ color: 'var(--ok)', opacity: 1 }} /> : <Copy size={13} className="copy-ico" />}
    </button>
  );
};

export const CopyButton: React.FC<{ text: string; label?: string; toastMsg?: string; size?: 'sm' | 'md' }> = ({
  text,
  label = '复制',
  toastMsg = '已复制',
  size = 'sm',
}) => {
  const { toast } = useApp();
  return (
    <button
      type="button"
      className={`btn${size === 'sm' ? ' btn-sm' : ''} btn-sq`}
      onClick={async () => {
        if (await copyText(text)) toast(toastMsg);
      }}
    >
      <Copy size={13} />
      {label}
    </button>
  );
};

export const StatBox: React.FC<{
  label: string;
  value: React.ReactNode;
  sub?: React.ReactNode;
  tone?: Tone;
}> = ({ label, value, sub, tone }) => (
  <div className="stat-box">
    <div className="stat-label">{label}</div>
    <div className="stat-value" style={tone ? { color: `var(--${tone})` } : undefined}>
      {value}
    </div>
    {sub && <div className="stat-sub">{sub}</div>}
  </div>
);

export const LatencyChart: React.FC<{
  points: Array<{ seq: number; ok: boolean; rttMs: number | null }>;
  height?: number;
  variant?: 'line' | 'bar';
}> = ({ points, height = 136, variant = 'line' }) => {
  const [hover, setHover] = useState<number | null>(null);
  const arrowRef = useRef<SVGSVGElement | null>(null);

  const { refs, floatingStyles, context } = useFloating({
    open: hover !== null,
    placement: 'top',
    whileElementsMounted: autoUpdate,
    middleware: [offset(10), flip(), shift({ padding: 8 }), arrow({ element: arrowRef })],
  });

  const w = 720;
  const h = height;
  const padL = 42;
  const padR = 14;
  const padT = 14;
  const padB = 22;
  const innerW = w - padL - padR;
  const innerH = h - padT - padB;
  const recent = points.slice(-40);
  const validRtts = recent.filter((p) => p.ok && p.rttMs !== null).map((p) => p.rttMs as number);
  const maxVal = Math.max(20, ...(validRtts.length ? validRtts : [50])) * 1.15;
  const ticks = [0, 0.5, 1];

  const xOf = (i: number) => (recent.length <= 1 ? padL + innerW / 2 : padL + (i / (recent.length - 1)) * innerW);
  const yOf = (v: number) => padT + innerH - Math.min(1, Math.max(0, v / maxVal)) * innerH;

  let linePath = '';
  recent.forEach((p, i) => {
    if (p.ok && p.rttMs !== null) {
      const cmd = linePath && recent[i - 1]?.ok ? 'L' : 'M';
      linePath += `${cmd}${xOf(i).toFixed(1)},${yOf(p.rttMs).toFixed(1)} `;
    }
  });

  const hovered = hover !== null ? recent[hover] : null;

  const enterPoint = (idx: number, el: SVGGraphicsElement) => {
    refs.setPositionReference({ getBoundingClientRect: () => el.getBoundingClientRect() });
    setHover(idx);
  };

  return (
    <div style={{ position: 'relative', width: '100%' }}>
      <svg viewBox={`0 0 ${w} ${h}`} style={{ width: '100%', height: 'auto', display: 'block' }}>
        {ticks.map((t) => {
          const y = padT + innerH * (1 - t);
          return (
            <g key={t}>
              <line x1={padL} y1={y} x2={w - padR} y2={y} stroke="var(--chart-grid)" strokeWidth="1" />
              <text x={padL - 8} y={y + 4} textAnchor="end" fontSize="10" fill="var(--muted)" fontFamily="var(--font-mono)">
                {Math.round(maxVal * t)}
              </text>
            </g>
          );
        })}
        {variant === 'line' && linePath && (
          <path d={linePath} fill="none" stroke="var(--chart-1)" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" />
        )}
        {recent.map((p, i) => {
          const cx = xOf(i);
          if (variant === 'bar') {
            const slotW = innerW / Math.max(recent.length, 1);
            const bw = Math.min(20, Math.max(4, slotW * 0.68));
            const bx = padL + i * slotW + (slotW - bw) / 2;
            if (!p.ok || p.rttMs === null) {
              return (
                <g
                  key={p.seq}
                  style={{ cursor: 'pointer' }}
                  onMouseEnter={(e) => enterPoint(i, e.currentTarget)}
                  onMouseLeave={() => setHover(null)}
                >
                  <rect
                    x={bx}
                    y={padT + innerH - 10}
                    width={bw}
                    height={10}
                    rx={2}
                    fill="var(--err)"
                    opacity={hover === i ? 1 : 0.85}
                  />
                  <line
                    x1={bx + bw / 2}
                    y1={padT}
                    x2={bx + bw / 2}
                    y2={padT + innerH - 12}
                    stroke="var(--err)"
                    strokeDasharray="2 3"
                    strokeOpacity="0.35"
                  />
                  <rect x={bx - 2} y={padT} width={bw + 4} height={innerH} fill="transparent" />
                </g>
              );
            }
            const cy = yOf(p.rttMs);
            const bh = Math.max(4, padT + innerH - cy);
            const color = p.rttMs > 200 ? 'var(--err)' : p.rttMs > 100 ? 'var(--warn)' : 'var(--ok)';
            return (
              <g
                key={p.seq}
                style={{ cursor: 'pointer' }}
                onMouseEnter={(e) => enterPoint(i, e.currentTarget)}
                onMouseLeave={() => setHover(null)}
              >
                <rect
                  x={bx}
                  y={cy}
                  width={bw}
                  height={bh}
                  rx={3}
                  fill={color}
                  opacity={hover === i ? 1 : 0.86}
                />
                <rect x={bx - 2} y={padT} width={bw + 4} height={innerH} fill="transparent" />
              </g>
            );
          }
          if (!p.ok || p.rttMs === null) {
            return (
              <g
                key={p.seq}
                style={{ cursor: 'pointer' }}
                onMouseEnter={(e) => enterPoint(i, e.currentTarget)}
                onMouseLeave={() => setHover(null)}
              >
                <line x1={cx} y1={padT} x2={cx} y2={padT + innerH} stroke="var(--err)" strokeDasharray="3 3" strokeOpacity="0.45" />
                <circle cx={cx} cy={padT + innerH} r={hover === i ? 5 : 3.5} fill="var(--err)" />
                <rect x={cx - 8} y={padT} width={16} height={innerH} fill="transparent" />
              </g>
            );
          }
          const cy = yOf(p.rttMs);
          const color = p.rttMs > 200 ? 'var(--err)' : p.rttMs > 100 ? 'var(--warn)' : 'var(--chart-1)';
          return (
            <g
              key={p.seq}
              style={{ cursor: 'pointer' }}
              onMouseEnter={(e) => enterPoint(i, e.currentTarget)}
              onMouseLeave={() => setHover(null)}
            >
              {hover === i && (
                <line x1={cx} y1={padT} x2={cx} y2={padT + innerH} stroke="var(--border-strong)" strokeDasharray="2 2" />
              )}
              <circle
                cx={cx}
                cy={cy}
                r={hover === i ? 5.2 : 3.3}
                fill={color}
                stroke="var(--surface)"
                strokeWidth="1.5"
              />
              <circle cx={cx} cy={cy} r={10} fill="transparent" />
            </g>
          );
        })}
        {recent.length > 0 && (
          <>
            <text x={padL} y={h - 5} fontSize="10" fill="var(--muted)" fontFamily="var(--font-mono)">
              #{recent[0].seq}
            </text>
            <text x={w - padR} y={h - 5} textAnchor="end" fontSize="10" fill="var(--muted)" fontFamily="var(--font-mono)">
              #{recent[recent.length - 1].seq} (ms)
            </text>
          </>
        )}
      </svg>
      {hovered && (
        <FloatingPortal>
          <div ref={refs.setFloating} style={floatingStyles} className="np-tooltip-chart">
            #{hovered.seq} · {hovered.ok && hovered.rttMs !== null ? `${hovered.rttMs.toFixed(1)} ms` : '失败 / 超时'}
            <FloatingArrow ref={arrowRef} context={context} width={9} height={5} fill="var(--ink)" />
          </div>
        </FloatingPortal>
      )}
    </div>
  );
};

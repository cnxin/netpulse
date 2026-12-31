import React, { useEffect, useMemo, useRef, useState } from 'react';
import type { ColumnDef } from '@tanstack/react-table';
import {
  Activity,
  AlertTriangle,
  ChevronDown,
  ChevronRight,
  Copy,
  Download,
  ExternalLink,
  Filter,
  FolderOpen,
  Layers,
  MoreHorizontal,
  Play,
  Plus,
  RefreshCw,
  Send,
  Server,
  Sparkles,
  Square,
  Trash2,
  Waves,
  Wrench,
  X,
} from 'lucide-react';
import {
  isMobileNative,
  isTauriNative,
  nativeBridge,
  type SharkEnvInfo,
  type SharkFollowStreamResult,
  type SharkInterface,
  type SharkPacketDetail,
  type SharkPacketSummary,
  type SharkStreamEvent,
} from '../../services/nativeBridge';
import {
  analyzeSharkColasoft,
  analyzeStreamTimeline,
  formatSharkDiagnosisHtml,
  formatSharkDiagnosisMarkdown,
  matchesSharkFilter,
  summarizeSharkPackets,
} from '../../utils/sharkFilter';
import {
  buildColasoftDemoCapture,
  buildPacketFrame,
  buildPcapFileBytes,
  DEFAULT_PACKET_CONFIG,
  PACKET_BUILDER_PRESETS,
  parseRawHexToPacketConfig,
  type PacketBuilderConfig,
  type PacketBuilderKind,
} from '../../utils/packetBuilder';
import { copyText } from '../../utils/format';
import { Banner, PageHeader, Pill } from '../../components/ui';
import { FileDropZone } from '../../components/FileDropZone';
import { NpDataTable } from '../../components/NpDataTable';
import { Tooltip } from '../../components/Tooltip';
import { SubTabRail, type SubTabItem } from '../../components/SubTabRail';
import { useApp } from '../../context/AppContext';
import { useTabScope } from '../../context/TabScopeContext';
import { useLiveTablePause } from '../../hooks/useLiveTablePause';

type CaptureMode = 'local' | 'ssh' | 'offline' | 'builder';

const BPF_PRESETS = [
  { label: '全部流量', bpf: '' },
  { label: 'HTTPS / HTTP', bpf: 'tcp port 443 or tcp port 80' },
  { label: 'DNS 53', bpf: 'port 53' },
  { label: 'ICMP', bpf: 'icmp or icmp6' },
  { label: 'ARP / LLDP', bpf: 'arp or ether proto 0x88cc' },
  { label: 'DHCP', bpf: 'port 67 or port 68' },
];

const QUICK_DISPLAY_FILTERS: ReadonlyArray<{ label: string; expr: string; description: string; keywords: string[]; tone?: 'default' | 'warn' | 'err' }> = [
  { label: '全部', expr: '', description: '清空显示过滤，展示全部已捕获报文', keywords: ['all', '全部', 'reset'] },
  { label: '⚠ 异常 RST/重传', expr: 'expert', description: '聚焦 TCP 重传、重复 ACK、RST 中断与零窗口', keywords: ['expert', 'rst', 'retransmission', '异常', '重传', '丢包'], tone: 'warn' },
  { label: 'TLS / SNI', expr: 'tls', description: 'TLS 握手、证书与 ClientHello SNI 域名', keywords: ['tls', 'ssl', 'https', 'sni'] },
  { label: 'DNS', expr: 'dns', description: '域名解析请求、响应与 NXDOMAIN 异常', keywords: ['dns', 'domain', '域名'] },
  { label: 'HTTP', expr: 'http', description: '明文 HTTP 请求头、状态码与 URL 路径', keywords: ['http', 'rest', 'web'] },
  { label: 'ARP / LLDP', expr: 'arp || lldp', description: '二层地址解析、冲突排查与交换机邻居发现', keywords: ['arp', 'lldp', 'mac', '邻居', '二层'] },
  { label: 'DHCP', expr: 'dhcp', description: 'DORA 交互、租约分配与私接 DHCP 定位', keywords: ['dhcp', 'bootp', 'ip'] },
  { label: 'ICMP', expr: 'icmp || icmpv6', description: 'Ping 往返、TTL 超时与目的不可达报文', keywords: ['icmp', 'icmpv6', 'ping', 'traceroute'] },
];

const SHARK_FILTER_ITEMS: ReadonlyArray<SubTabItem<string>> = QUICK_DISPLAY_FILTERS.map((q) => ({
  id: q.expr === '' ? '__all__' : q.expr,
  label: q.label,
  description: q.description,
  keywords: [...q.keywords, q.expr],
  tone: q.tone,
}));

function protoTone(proto: string, expert: string | null): 'err' | 'warn' | 'ok' | 'violet' | 'accent' | 'neutral' {
  if (expert === 'rst' || expert === 'dns_error' || expert === 'icmp_unreach') return 'err';
  if (expert === 'retransmission' || expert === 'dup_ack' || expert === 'zero_window') return 'warn';
  const p = proto.toUpperCase();
  if (p.startsWith('TLS') || p === 'HTTPS' || p === 'QUIC') return 'violet';
  if (p === 'DNS' || p === 'MDNS' || p === 'DHCP') return 'ok';
  if (p === 'HTTP' || p === 'SSH' || p === 'LLDP') return 'accent';
  if (p === 'ARP' || p === 'ICMP' || p === 'ICMPV6') return 'warn';
  return 'neutral';
}

function expertLabel(expert: string | null): string | null {
  switch (expert) {
    case 'retransmission': return '重传';
    case 'dup_ack': return '重复ACK';
    case 'rst': return 'RST中断';
    case 'zero_window': return '零窗口';
    case 'dns_error': return 'DNS错误';
    case 'icmp_unreach': return '不可达/超时';
    default: return null;
  }
}

function parseHexBytes(rawHex: string): number[] {
  const out: number[] = [];
  for (let i = 0; i + 1 < rawHex.length; i += 2) {
    out.push(Number.parseInt(rawHex.slice(i, i + 2), 16));
  }
  return out;
}

function protoRowTint(proto: string, expert: string | null): string | undefined {
  if (expert === 'rst' || expert === 'dns_error' || expert === 'icmp_unreach') {
    return 'color-mix(in srgb, var(--err) 10%, transparent)';
  }
  if (expert) {
    return 'color-mix(in srgb, var(--warn) 11%, transparent)';
  }
  const p = proto.toUpperCase();
  if (p.startsWith('TLS') || p === 'HTTPS' || p === 'QUIC') {
    return 'color-mix(in srgb, #8b5cf6 6%, transparent)';
  }
  if (p === 'DNS' || p === 'MDNS' || p === 'DHCP') {
    return 'color-mix(in srgb, var(--ok) 6%, transparent)';
  }
  if (p === 'HTTP' || p === 'SSH' || p === 'LLDP') {
    return 'color-mix(in srgb, var(--accent) 6%, transparent)';
  }
  if (p === 'ARP' || p === 'ICMP' || p === 'ICMPV6') {
    return 'color-mix(in srgb, var(--warn) 6%, transparent)';
  }
  if (p === 'UDP') {
    return 'color-mix(in srgb, #0ea5e9 5%, transparent)';
  }
  return undefined;
}

interface SharkConversationRow {
  key: string;
  streamKey: string | null;
  endpointA: string;
  endpointB: string;
  protocol: string;
  packets: number;
  bytes: number;
  anomalies: number;
  firstNo: number;
  firstSec: number;
  lastSec: number;
  summary: string;
}

function fmtBytesShort(n: number): string {
  if (n >= 1024 * 1024) return `${(n / (1024 * 1024)).toFixed(2)} MB`;
  if (n >= 1024) return `${(n / 1024).toFixed(1)} KB`;
  return `${n} B`;
}

export const SharkPage: React.FC = () => {
  const { toast } = useApp();
  const tabScope = useTabScope();
  const native = isTauriNative();
  const mobileNative = isMobileNative();

  const [envInfo, setEnvInfo] = useState<SharkEnvInfo | null>(null);
  const [interfaces, setInterfaces] = useState<SharkInterface[]>([]);
  const [mode, setMode] = useState<CaptureMode>(() => (mobileNative ? 'ssh' : native ? 'local' : 'builder'));
  const [builderCfg, setBuilderCfg] = useState<PacketBuilderConfig>(DEFAULT_PACKET_CONFIG);
  const [injectCount, setInjectCount] = useState(1);
  const [injectIntervalMs, setInjectIntervalMs] = useState(100);
  const [replaySpeed, setReplaySpeed] = useState(1);
  const [replayLoops, setReplayLoops] = useState(1);
  const [replaying, setReplaying] = useState(false);
  const localDetailsRef = useRef<Record<number, SharkPacketDetail>>({});

  // Local capture form
  const [selectedIface, setSelectedIface] = useState('');
  const [localBpf, setLocalBpf] = useState('');
  const [promiscuous, setPromiscuous] = useState(true);

  // Remote SSH tcpdump form (all credentials in-memory only)
  const [sshHost, setSshHost] = useState('');
  const [sshPort, setSshPort] = useState('22');
  const [sshUser, setSshUser] = useState('root');
  const [sshPass, setSshPass] = useState('');
  const [sshKey, setSshKey] = useState('');
  const [sshIface, setSshIface] = useState('any');
  const [sshBpf, setSshBpf] = useState('');
  const [sshUseSudo, setSshUseSudo] = useState(false);
  const [showSshAdv, setShowSshAdv] = useState(false);
  const [jumpHost, setJumpHost] = useState('');
  const [jumpPort, setJumpPort] = useState('22');
  const [jumpUser, setJumpUser] = useState('');
  const [jumpPass, setJumpPass] = useState('');

  // Live capture state
  const [capturing, setCapturing] = useState(false);
  const [sourceLabel, setSourceLabel] = useState<string>('');
  const [statusMsg, setStatusMsg] = useState<string>('');
  const [error, setError] = useState<string | null>(null);
  const [packets, setPackets] = useState<SharkPacketSummary[]>([]);
  const [displayedPackets, setDisplayedPackets] = useState<SharkPacketSummary[]>([]);
  const sharkPause = useLiveTablePause();
  const [dropped, setDropped] = useState(0);
  const [autoScroll, setAutoScroll] = useState(true);
  const [showStats, setShowStats] = useState(false);
  const [moreActionsOpen, setMoreActionsOpen] = useState(false);
  const [statsTab, setStatsTab] = useState<'expert' | 'matrix' | 'proto'>('expert');

  // Display filter & selection
  const [displayFilter, setDisplayFilter] = useState('');
  const [tableView, setTableView] = useState<'packets' | 'conversations'>('packets');
  const [lastExportPath, setLastExportPath] = useState<string | null>(null);
  const [selectedNo, setSelectedNo] = useState<number | null>(null);
  const [detail, setDetail] = useState<SharkPacketDetail | null>(null);
  const [expandedLayers, setExpandedLayers] = useState<Record<number, boolean>>({ 1: true, 2: true, 3: true, 4: true });
  const [highlightRange, setHighlightRange] = useState<[number, number] | null>(null);

  // Follow TCP/UDP stream modal
  const [followStream, setFollowStream] = useState<SharkFollowStreamResult | null>(null);
  const [followStreamKey, setFollowStreamKey] = useState<string>('');
  const [followView, setFollowView] = useState<'utf8' | 'hex' | 'timeline'>('utf8');

  const fileInputRef = useRef<HTMLInputElement | null>(null);
  const listBoxRef = useRef<HTMLDivElement | null>(null);
  const moreMenuRef = useRef<HTMLDivElement | null>(null);
  const capturingRef = useRef(false);
  capturingRef.current = capturing;

  useEffect(() => {
    if (!moreActionsOpen) return;
    const onDown = (ev: MouseEvent) => {
      if (moreMenuRef.current && !moreMenuRef.current.contains(ev.target as Node)) {
        setMoreActionsOpen(false);
      }
    };
    const onKey = (ev: KeyboardEvent) => {
      if (ev.key === 'Escape') setMoreActionsOpen(false);
    };
    document.addEventListener('mousedown', onDown);
    document.addEventListener('keydown', onKey);
    return () => {
      document.removeEventListener('mousedown', onDown);
      document.removeEventListener('keydown', onKey);
    };
  }, [moreActionsOpen]);

  const refreshEnv = async () => {
    if (!native) return;
    try {
      const info = await nativeBridge.sharkEnvInfo();
      setEnvInfo(info);
      setCapturing(info.capturing);
      if (info.sourceLabel) setSourceLabel(info.sourceLabel);
      if (info.localCaptureAvailable) {
        try {
          const list = await nativeBridge.sharkListInterfaces();
          setInterfaces(list);
          if (list.length > 0 && !selectedIface) {
            setSelectedIface(list[0].name);
          }
        } catch {
          setInterfaces([]);
        }
      } else {
        setMode('ssh');
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  useEffect(() => {
    void refreshEnv();
    return () => {
      if (capturingRef.current && native) {
        void nativeBridge.sharkStop().catch(() => {});
      }
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  useEffect(() => {
    if (!tabScope) return;
    if (capturing) {
      tabScope.setActivity({ active: true, tone: 'ok', label: `抓包中 · ${packets.length}` });
    } else if (packets.length > 0) {
      tabScope.setActivity({ active: false, tone: 'accent', label: `${packets.length} 包` });
    } else {
      tabScope.setActivity(null);
    }
  }, [tabScope, capturing, packets.length]);

  useEffect(() => {
    if (!capturing || !sharkPause.paused) {
      setDisplayedPackets(packets);
    }
  }, [packets, capturing, sharkPause.paused]);

  useEffect(() => {
    if (autoScroll && capturing && !sharkPause.paused && listBoxRef.current) {
      listBoxRef.current.scrollTop = listBoxRef.current.scrollHeight;
    }
  }, [displayedPackets.length, autoScroll, capturing, sharkPause.paused]);

  const filteredPackets = useMemo(() => {
    const src = capturing && sharkPause.paused ? displayedPackets : packets;
    if (!displayFilter.trim()) return src;
    return src.filter((p) => matchesSharkFilter(p, displayFilter));
  }, [packets, displayedPackets, capturing, sharkPause.paused, displayFilter]);

  const stats = useMemo(() => summarizeSharkPackets(filteredPackets), [filteredPackets]);
  const colasoft = useMemo(() => analyzeSharkColasoft(filteredPackets), [filteredPackets]);
  const followTimeline = useMemo(
    () => (followStreamKey ? analyzeStreamTimeline(packets, followStreamKey) : null),
    [packets, followStreamKey],
  );

  const conversations = useMemo<SharkConversationRow[]>(() => {
    const map = new Map<string, SharkConversationRow>();
    const protoRank = (p: string) => {
      const u = p.toUpperCase();
      if (u.startsWith('TLS') || u === 'HTTP' || u === 'DNS' || u === 'DHCP' || u === 'SSH' || u === 'LLDP' || u === 'SNMP') return 3;
      if (u === 'QUIC' || u === 'ICMP' || u === 'ICMPV6' || u === 'ARP') return 2;
      return 1;
    };
    for (const p of filteredPackets) {
      const epSrc = p.srcPort !== null ? `${p.src}:${p.srcPort}` : p.src;
      const epDst = p.dstPort !== null ? `${p.dst}:${p.dstPort}` : p.dst;
      const key =
        p.streamKey ??
        `${p.protocol}|${epSrc <= epDst ? `${epSrc}|${epDst}` : `${epDst}|${epSrc}`}`;
      const existing = map.get(key);
      if (!existing) {
        map.set(key, {
          key,
          streamKey: p.streamKey,
          endpointA: epSrc,
          endpointB: epDst,
          protocol: p.protocol,
          packets: 1,
          bytes: p.length,
          anomalies: p.expert ? 1 : 0,
          firstNo: p.no,
          firstSec: p.relSec,
          lastSec: p.relSec,
          summary: p.tlsSni
            ? `SNI: ${p.tlsSni}`
            : p.dnsQuery
              ? `DNS: ${p.dnsQuery}`
              : p.info,
        });
      } else {
        existing.packets += 1;
        existing.bytes += p.length;
        if (p.expert) existing.anomalies += 1;
        if (p.relSec > existing.lastSec) existing.lastSec = p.relSec;
        if (protoRank(p.protocol) > protoRank(existing.protocol)) {
          existing.protocol = p.protocol;
        }
        if (p.tlsSni && !existing.summary.startsWith('SNI:')) {
          existing.summary = `SNI: ${p.tlsSni}`;
        } else if (p.dnsQuery && !existing.summary.startsWith('SNI:') && !existing.summary.startsWith('DNS:')) {
          existing.summary = `DNS: ${p.dnsQuery}`;
        }
      }
    }
    return Array.from(map.values()).sort((a, b) => b.bytes - a.bytes);
  }, [filteredPackets]);

  const packetColumns = useMemo<ColumnDef<SharkPacketSummary>[]>(
    () => [
      {
        accessorKey: 'no',
        header: '#',
        cell: ({ getValue }) => <span className="mono" style={{ color: 'var(--muted)' }}>{getValue<number>()}</span>,
      },
      {
        accessorKey: 'relSec',
        header: '时间(s)',
        cell: ({ getValue }) => <span className="mono" style={{ color: 'var(--muted)' }}>{getValue<number>().toFixed(3)}</span>,
      },
      {
        id: 'src',
        accessorFn: (p) => (p.srcPort !== null ? `${p.src}:${p.srcPort}` : p.src),
        header: '源地址',
        cell: ({ row }) => {
          const p = row.original;
          return (
            <span className="mono">
              <span>{p.src}</span>
              {p.srcPort !== null && <span style={{ color: 'var(--muted)' }}>:{p.srcPort}</span>}
            </span>
          );
        },
      },
      {
        id: 'dst',
        accessorFn: (p) => (p.dstPort !== null ? `${p.dst}:${p.dstPort}` : p.dst),
        header: '目的地址',
        cell: ({ row }) => {
          const p = row.original;
          return (
            <span className="mono">
              <span>{p.dst}</span>
              {p.dstPort !== null && <span style={{ color: 'var(--muted)' }}>:{p.dstPort}</span>}
            </span>
          );
        },
      },
      {
        accessorKey: 'protocol',
        header: '协议',
        cell: ({ row }) => (
          <Pill tone={protoTone(row.original.protocol, row.original.expert)} sq>
            {row.original.protocol}
          </Pill>
        ),
      },
      {
        accessorKey: 'length',
        header: '长度',
        cell: ({ getValue }) => <span className="mono">{getValue<number>()}</span>,
      },
      {
        accessorKey: 'info',
        header: '摘要 / 专家诊断',
        enableSorting: false,
        cell: ({ row }) => {
          const p = row.original;
          const exp = expertLabel(p.expert);
          return (
            <Tooltip content={p.info}>
              <div className="mono" style={{ maxWidth: 460, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                {exp && (
                  <span
                    style={{
                      display: 'inline-block',
                      marginRight: 6,
                      padding: '1px 5px',
                      borderRadius: 4,
                      fontSize: 11,
                      fontWeight: 700,
                      background: p.expert === 'rst' ? 'var(--err)' : 'var(--warn)',
                      color: '#fff',
                    }}
                  >
                    {exp}
                  </span>
                )}
                {p.info}
              </div>
            </Tooltip>
          );
        },
      },
    ],
    [],
  );

  const convColumns = useMemo<ColumnDef<SharkConversationRow>[]>(
    () => [
      {
        accessorKey: 'protocol',
        header: '协议',
        cell: ({ row }) => (
          <Pill tone={protoTone(row.original.protocol, row.original.anomalies > 0 ? 'retransmission' : null)} sq>
            {row.original.protocol}
          </Pill>
        ),
      },
      {
        accessorKey: 'endpointA',
        header: '端点 A',
        cell: ({ getValue }) => <span className="mono">{getValue<string>()}</span>,
      },
      {
        accessorKey: 'endpointB',
        header: '端点 B',
        cell: ({ getValue }) => <span className="mono">{getValue<string>()}</span>,
      },
      {
        accessorKey: 'packets',
        header: '包数',
        cell: ({ getValue }) => <span className="mono" style={{ fontWeight: 700 }}>{getValue<number>()}</span>,
      },
      {
        accessorKey: 'bytes',
        header: '总流量',
        cell: ({ getValue }) => <span className="mono">{fmtBytesShort(getValue<number>())}</span>,
      },
      {
        accessorKey: 'anomalies',
        header: '异常',
        cell: ({ getValue }) => {
          const n = getValue<number>();
          return n > 0 ? <Pill tone="err" sq>{n}</Pill> : <span className="mono" style={{ color: 'var(--muted)' }}>0</span>;
        },
      },
      {
        accessorKey: 'summary',
        header: '摘要 / 操作',
        enableSorting: false,
        cell: ({ row }) => {
          const c = row.original;
          return (
            <div className="row" style={{ justifyContent: 'space-between', gap: 8 }}>
              <span className="mono" style={{ maxWidth: 280, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap', color: 'var(--muted)' }}>
                {c.summary}
              </span>
              <div className="row" style={{ gap: 5, flexShrink: 0 }} onClick={(e) => e.stopPropagation()}>
                {c.streamKey && (
                  <>
                    <button
                      type="button"
                      className="btn btn-sm"
                      onClick={() => {
                        setDisplayFilter(`stream == ${c.streamKey}`);
                        setTableView('packets');
                      }}
                    >
                      查看明细
                    </button>
                    <button
                      type="button"
                      className="btn btn-primary btn-sm"
                      onClick={() => void openFollowStream(c.streamKey!)}
                    >
                      追踪流
                    </button>
                  </>
                )}
              </div>
            </div>
          );
        },
      },
    ],
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [],
  );

  const handleStreamEvent = (ev: SharkStreamEvent) => {
    if (ev.event === 'started') {
      setCapturing(true);
      setSourceLabel(ev.data.source);
      setStatusMsg(`正在抓包：${ev.data.source}`);
    } else if (ev.event === 'batch') {
      setPackets((prev) => {
        const next = prev.length === 0 ? ev.data.packets : prev.concat(ev.data.packets);
        return next.length > 50_000 ? next.slice(next.length - 50_000) : next;
      });
      setDropped(ev.data.dropped);
    } else if (ev.event === 'status') {
      setStatusMsg(ev.data.message);
    } else if (ev.event === 'error') {
      setError(ev.data.message);
    } else if (ev.event === 'stopped') {
      setCapturing(false);
      setStatusMsg(ev.data.reason);
    }
  };

  const startLocal = async () => {
    if (!selectedIface) {
      toast('请先选择抓包网卡');
      return;
    }
    setError(null);
    setPackets([]);
    setSelectedNo(null);
    setDetail(null);
    setHighlightRange(null);
    setDropped(0);
    try {
      await nativeBridge.sharkStartLocalStream(
        {
          interface: selectedIface,
          bpfFilter: localBpf.trim() || undefined,
          promiscuous,
        },
        handleStreamEvent,
      );
    } catch (e) {
      setCapturing(false);
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const startSsh = async () => {
    if (!sshHost.trim() || !sshUser.trim()) {
      toast('请填写远端主机与用户名');
      return;
    }
    setError(null);
    setPackets([]);
    setSelectedNo(null);
    setDetail(null);
    setHighlightRange(null);
    setDropped(0);
    setStatusMsg(`正在连接 SSH ${sshUser}@${sshHost} 启动远端 tcpdump...`);
    try {
      await nativeBridge.sharkStartSshStream(
        {
          host: sshHost.trim(),
          port: Number(sshPort) || 22,
          username: sshUser.trim(),
          password: sshPass || undefined,
          privateKeyPem: sshKey.trim() || undefined,
          jumpHost: jumpHost.trim() || undefined,
          jumpPort: jumpHost.trim() ? Number(jumpPort) || 22 : undefined,
          jumpUsername: jumpUser.trim() || undefined,
          jumpPassword: jumpPass || undefined,
          interface: sshIface.trim() || 'any',
          bpfFilter: sshBpf.trim() || undefined,
          useSudo: sshUseSudo,
        },
        handleStreamEvent,
      );
    } catch (e) {
      setCapturing(false);
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const stopCapture = async () => {
    try {
      await nativeBridge.sharkStop();
      setCapturing(false);
      toast('已停止抓包');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const clearPackets = async () => {
    if (native) {
      await nativeBridge.sharkClear().catch(() => {});
    }
    localDetailsRef.current = {};
    setPackets([]);
    setSelectedNo(null);
    setDetail(null);
    setHighlightRange(null);
    setDropped(0);
    toast('已清空抓包缓冲区');
  };

  const builtPacket = useMemo(() => buildPacketFrame(builderCfg, packets.length + 1, 0), [builderCfg, packets.length]);

  const selectPacket = async (no: number) => {
    setSelectedNo(no);
    setHighlightRange(null);
    const localDetail = localDetailsRef.current[no];
    if (localDetail) {
      setDetail(localDetail);
      const nextExp: Record<number, boolean> = {};
      localDetail.layers.forEach((_, idx) => {
        nextExp[idx] = true;
      });
      setExpandedLayers(nextExp);
      return;
    }
    if (!native) return;
    try {
      const d = await nativeBridge.sharkPacketDetail(no);
      setDetail(d);
      const nextExp: Record<number, boolean> = {};
      d.layers.forEach((_, idx) => {
        nextExp[idx] = idx >= 1; // expand Ethernet/IP/TCP/L7 by default, collapse Frame metadata
      });
      setExpandedLayers(nextExp);
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  const openFollowStream = async (streamKey: string) => {
    const streamPkts = packets.filter((p) => p.streamKey === streamKey);
    if (!native || (streamPkts.length > 0 && localDetailsRef.current[streamPkts[0].no])) {
      if (streamPkts.length === 0) return;
      const first = streamPkts[0];
      const clientEp = first.srcPort !== null ? `${first.src}:${first.srcPort}` : first.src;
      const serverEp = first.dstPort !== null ? `${first.dst}:${first.dstPort}` : first.dst;
      let c2sBytes = 0;
      let s2cBytes = 0;
      const chunks = streamPkts.map((p) => {
        const srcEp = p.srcPort !== null ? `${p.src}:${p.srcPort}` : p.src;
        const dir: 'c2s' | 's2c' = srcEp === clientEp ? 'c2s' : 's2c';
        if (dir === 'c2s') c2sBytes += p.length;
        else s2cBytes += p.length;
        const d = localDetailsRef.current[p.no];
        return {
          packetNo: p.no,
          tsMs: p.tsMs,
          direction: dir,
          src: srcEp,
          dst: p.dstPort !== null ? `${p.dst}:${p.dstPort}` : p.dst,
          bytesLen: p.length,
          text: p.info,
          hex: d?.rawHex ?? '',
        };
      });
      setFollowStream({
        streamKey,
        protocol: first.protocol,
        clientEndpoint: clientEp,
        serverEndpoint: serverEp,
        totalPackets: streamPkts.length,
        c2sBytes,
        s2cBytes,
        chunks,
      });
      setFollowStreamKey(streamKey);
      setFollowView('timeline');
      return;
    }
    try {
      const res = await nativeBridge.sharkFollowStream(streamKey);
      setFollowStream(res);
      setFollowStreamKey(streamKey);
      setFollowView('utf8');
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  const injectBuiltPacket = () => {
    if (builtPacket.error) {
      toast(builtPacket.error);
      return;
    }
    const nextNo = packets.length > 0 ? Math.max(...packets.map((p) => p.no)) + 1 : 1;
    const relSec = packets.length > 0 ? Math.round((packets[packets.length - 1].relSec + 0.05) * 1000) / 1000 : 0;
    const fresh = buildPacketFrame(builderCfg, nextNo, relSec);
    localDetailsRef.current[nextNo] = fresh.detail;
    setPackets((prev) => [...prev, fresh.summary]);
    setSourceLabel((prev) => prev || '报文构造器');
    setSelectedNo(nextNo);
    setDetail(fresh.detail);
    const nextExp: Record<number, boolean> = {};
    fresh.detail.layers.forEach((_, idx) => {
      nextExp[idx] = true;
    });
    setExpandedLayers(nextExp);
    toast(`已构造 #${nextNo} (${fresh.summary.protocol}, ${fresh.bytes.length} B) 并载入三栏视图`);
  };

  const downloadBuiltPcap = () => {
    if (builtPacket.error) {
      toast(builtPacket.error);
      return;
    }
    const pcapBytes = buildPcapFileBytes([{ bytes: builtPacket.bytes }]);
    const blob = new Blob([pcapBytes.buffer as ArrayBuffer], { type: 'application/vnd.tcpdump.pcap' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `netpulse-packet-${builderCfg.kind}.pcap`;
    a.click();
    URL.revokeObjectURL(url);
    toast(`已导出标准 .pcap 文件（${pcapBytes.length} bytes），可直接用 Wireshark 等抓包工具打开`);
  };

  const sendBuiltPacketOnNic = async () => {
    if (!native) {
      toast('底层网卡真发包需要桌面客户端（Npcap / BPF / libpcap）');
      return;
    }
    if (!selectedIface) {
      toast('请先在「本机网卡」中选择或刷新可用发包网卡');
      return;
    }
    if (builtPacket.error) {
      toast(builtPacket.error);
      return;
    }
    setReplaying(true);
    setError(null);
    try {
      const res = await nativeBridge.sharkSendPacket({
        interface: selectedIface,
        rawHex: builtPacket.rawHex,
        count: Math.max(1, Math.min(500, injectCount)),
        intervalMs: Math.max(0, Math.min(5000, injectIntervalMs)),
      });
      toast(res.message);
      setStatusMsg(res.message);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setReplaying(false);
    }
  };

  const startReplayPcap = async (onlyFiltered: boolean) => {
    if (!native) {
      toast('PCAP 真实回放需要桌面客户端（Npcap / BPF / libpcap）');
      return;
    }
    if (!selectedIface) {
      toast('请先在「本机网卡」页签选择目标回放网卡');
      return;
    }
    setReplaying(true);
    setError(null);
    try {
      const nos = onlyFiltered && displayFilter.trim() ? filteredPackets.map((p) => p.no) : undefined;
      const res = await nativeBridge.sharkReplayPcap({
        interface: selectedIface,
        packetNos: nos,
        speedMultiplier: replaySpeed,
        loopCount: Math.max(1, Math.min(10, replayLoops)),
      });
      toast(res.message);
      setStatusMsg(res.message);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setReplaying(false);
    }
  };

  const cancelReplay = async () => {
    try {
      await nativeBridge.sharkReplayCancel();
      toast('已请求中止发包 / 回放');
    } catch {
      // ignore
    }
  };

  const loadDemoCapture = () => {
    const demo = buildColasoftDemoCapture();
    localDetailsRef.current = { ...demo.details };
    setPackets(demo.packets);
    setSourceLabel('多协议故障演示样本 (13 包 · 含重传/零窗口/RST/DNS/ICMP)');
    setStatusMsg('已加载 13 条多协议异常演示包，并自动展开「流量体检」');
    setDisplayFilter('');
    setShowStats(true);
    setStatsTab('expert');
    setSelectedNo(demo.packets[7].no);
    setDetail(demo.details[demo.packets[7].no]);
    const nextExp: Record<number, boolean> = {};
    demo.details[demo.packets[7].no].layers.forEach((_, idx) => {
      nextExp[idx] = true;
    });
    setExpandedLayers(nextExp);
    toast('已载入多协议故障演示抓包样本');
  };

  const handleImportFile = (file: File) => {
    if (file.size > 64 * 1024 * 1024) {
      toast('单次导入抓包文件请控制在 64 MB 以内');
      return;
    }
    const reader = new FileReader();
    reader.onload = async () => {
      try {
        const res = String(reader.result ?? '');
        const b64 = res.includes(',') ? res.split(',')[1] : res;
        setError(null);
        const imported = await nativeBridge.sharkImportBase64(b64, file.name);
        setPackets(imported.packets);
        setSourceLabel(`离线文件: ${file.name} (${imported.format.toUpperCase()})`);
        setStatusMsg(
          `已解析 ${imported.totalBuffered} 个数据包${imported.truncated ? '（已按 50,000 包上限截断）' : ''}`,
        );
        setSelectedNo(null);
        setDetail(null);
        if (imported.packets.length > 0) {
          void selectPacket(imported.packets[0].no);
        }
        toast(`成功导入 ${imported.totalBuffered} 个数据包`);
      } catch (e) {
        setError(e instanceof Error ? e.message : String(e));
      }
    };
    reader.readAsDataURL(file);
  };

  const exportPcapng = async (onlyFiltered: boolean) => {
    if (!native) {
      toast('导出 PCAPNG 需要桌面端；当前 Web 预览可使用「导出 CSV」或报文构造器中的「导出 .pcap」');
      return;
    }
    try {
      const nos = onlyFiltered && displayFilter.trim() ? filteredPackets.map((p) => p.no) : undefined;
      const stamp = new Date().toISOString().slice(0, 19).replace(/[:T]/g, '-');
      const res = await nativeBridge.sharkSavePcapngFile(`netpulse-shark-${stamp}.pcapng`, nos);
      setLastExportPath(res.savedPath);
      toast(`已保存 ${res.packetCount} 个包至 ${res.savedPath}（可直接用 Wireshark 打开）`);
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  const exportCsv = () => {
    if (filteredPackets.length === 0) {
      toast('当前没有可导出的数据包');
      return;
    }
    const esc = (v: unknown) => `"${String(v ?? '').replace(/"/g, '""')}"`;
    const rows = ['序号,相对时间(s),源地址,源端口,目的地址,目的端口,协议,长度,专家告警,TLS_SNI,DNS域名,摘要'];
    for (const p of filteredPackets) {
      rows.push(
        [
          p.no,
          p.relSec.toFixed(6),
          p.src,
          p.srcPort ?? '',
          p.dst,
          p.dstPort ?? '',
          p.protocol,
          p.length,
          expertLabel(p.expert) ?? '',
          p.tlsSni ?? '',
          p.dnsQuery ?? '',
          p.info,
        ]
          .map(esc)
          .join(','),
      );
    }
    const stamp = new Date().toISOString().slice(0, 19).replace(/[:T]/g, '-');
    const blob = new Blob([`\uFEFF${rows.join('\n')}`], { type: 'text/csv;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `netpulse-shark-${stamp}.csv`;
    a.click();
    window.setTimeout(() => URL.revokeObjectURL(url), 1000);
    toast(`已导出 ${filteredPackets.length} 条抓包摘要 CSV`);
  };

  const openExportDir = async () => {
    if (!native) {
      toast('打开本地导出目录仅支持桌面客户端');
      return;
    }
    try {
      await nativeBridge.sharkOpenExportDir();
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  const hexBytes = useMemo(() => (detail ? parseHexBytes(detail.rawHex) : []), [detail]);

  return (
    <div className="stack" style={{ gap: 12 }}>
      <PageHeader
        title="网卡底层抓包仪与报文构造 (NetPulse Shark)"
        subtitle="三栏协议解析、流量诊断体检、通信矩阵、流时序分析与报文构造 / 回放"
        back
        badge={
          capturing ? (
            <Pill tone="ok">抓包中 · {packets.length}</Pill>
          ) : (
            <Pill tone="accent">{native ? (envInfo?.driverName ?? '检测驱动中...') : 'Web 构造与演示模式'}</Pill>
          )
        }
        actions={
          <div className="row-wrap" style={{ gap: 6 }}>
            <input
              ref={fileInputRef}
              type="file"
              accept=".pcap,.pcapng,.cap"
              style={{ display: 'none' }}
              onChange={(e) => {
                const f = e.target.files?.[0];
                if (f) handleImportFile(f);
                e.target.value = '';
              }}
            />
            <button
              type="button"
              className="btn btn-sm"
              onClick={loadDemoCapture}
              disabled={capturing}
            >
              <Sparkles size={13} /> 演示样本
            </button>
            {native && (
              <>
                <button
                  type="button"
                  className="btn btn-sm desktop-only-inline"
                  onClick={() => fileInputRef.current?.click()}
                  disabled={capturing}
                >
                  <FolderOpen size={13} /> 导入 PCAP
                </button>
                <button
                  type="button"
                  className="btn btn-sm desktop-only-inline"
                  onClick={() => void exportPcapng(false)}
                  disabled={packets.length === 0}
                >
                  <Download size={13} /> 导出 PCAPNG
                </button>
              </>
            )}
            {displayFilter.trim() && (
              <button
                type="button"
                className="btn btn-sm desktop-only-inline"
                onClick={() => void exportPcapng(true)}
                disabled={filteredPackets.length === 0}
              >
                <Download size={13} /> 仅导筛选 ({filteredPackets.length})
              </button>
            )}
            <button
              type="button"
              className={`btn btn-sm${showStats ? ' btn-primary' : ''}`}
              onClick={() => setShowStats((v) => !v)}
              disabled={packets.length === 0}
            >
              <Activity size={13} /> {showStats ? '收起体检' : `流量体检${packets.length > 0 ? ` (${colasoft.healthScore})` : ''}`}
            </button>
            <button
              type="button"
              className="btn btn-sm desktop-only-inline"
              onClick={() => void clearPackets()}
              disabled={packets.length === 0}
            >
              <Trash2 size={13} /> 清空
            </button>
            <div ref={moreMenuRef} className="header-more-wrap mobile-only-inline">
              <button
                type="button"
                className="btn btn-sm"
                aria-label="更多操作"
                aria-expanded={moreActionsOpen}
                onClick={() => setMoreActionsOpen((v) => !v)}
              >
                <MoreHorizontal size={14} /> 更多
              </button>
              {moreActionsOpen && (
                <div className="header-more-menu" onClick={() => setMoreActionsOpen(false)}>
                  {native && (
                    <>
                      <button
                        type="button"
                        className="header-more-item"
                        onClick={() => fileInputRef.current?.click()}
                        disabled={capturing}
                      >
                        <FolderOpen size={13} /> 导入 PCAP / PCAPNG
                      </button>
                      <button
                        type="button"
                        className="header-more-item"
                        onClick={() => void exportPcapng(false)}
                        disabled={packets.length === 0}
                      >
                        <Download size={13} /> 导出 PCAPNG
                      </button>
                    </>
                  )}
                  {displayFilter.trim() && (
                    <button
                      type="button"
                      className="header-more-item"
                      onClick={() => void exportPcapng(true)}
                      disabled={filteredPackets.length === 0}
                    >
                      <Download size={13} /> 仅导筛选 ({filteredPackets.length})
                    </button>
                  )}
                  <button
                    type="button"
                    className="header-more-item"
                    onClick={exportCsv}
                    disabled={filteredPackets.length === 0}
                  >
                    <Download size={13} /> 导出摘要 CSV
                  </button>
                  <button
                    type="button"
                    className="header-more-item danger"
                    onClick={() => void clearPackets()}
                    disabled={packets.length === 0}
                  >
                    <Trash2 size={13} /> 清空当前抓包
                  </button>
                </div>
              )}
            </div>
          </div>
        }
      />

      {/* Capture Source Configuration Card */}
      <div className="card" style={{ padding: 14 }}>
        <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 10 }}>
          <div className={`seg-3${mobileNative ? '' : ' seg-4'}`} style={{ maxWidth: mobileNative ? '100%' : 580 }}>
            {!mobileNative && (
              <button
                type="button"
                className={`seg-btn${mode === 'local' ? ' active' : ''}`}
                onClick={() => setMode('local')}
              >
                <Waves size={13} /> 本机网卡
              </button>
            )}
            <button
              type="button"
              className={`seg-btn${mode === 'ssh' ? ' active' : ''}`}
              onClick={() => setMode('ssh')}
            >
              <Server size={13} /> 远端抓包
            </button>
            <button
              type="button"
              className={`seg-btn${mode === 'offline' ? ' active' : ''}`}
              onClick={() => setMode('offline')}
            >
              <FolderOpen size={13} /> 离线分析
            </button>
            <button
              type="button"
              className={`seg-btn${mode === 'builder' ? ' active' : ''}`}
              onClick={() => setMode('builder')}
            >
              <Wrench size={13} /> 报文构造
            </button>
          </div>
          <div className="row" style={{ gap: 6 }}>
            {sourceLabel && <Pill tone="neutral">{sourceLabel}</Pill>}
            {dropped > 0 && <Pill tone="warn">上限丢弃 {dropped}</Pill>}
          </div>
        </div>

        {mode === 'local' && !native && (
          <Banner tone="warn">
            本机网卡实时抓包需要桌面客户端（Npcap / libpcap）；在当前 Web 预览中，你可以直接使用「报文构造与发包」或点击右上角「载入演示样本」体验三栏拆解与流量体检。
          </Banner>
        )}

        {mode === 'local' && native && (
          <div className="stack" style={{ gap: 10 }}>
            {envInfo && !envInfo.localCaptureAvailable && (
              <Banner tone="warn">
                <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8 }}>
                  <span>{envInfo.installHint ?? '本机未检测到 libpcap / Npcap 驱动，可切换至「SSH 远端 tcpdump」远程抓包。'}</span>
                  {envInfo.installUrl && (
                    <a
                      href={envInfo.installUrl}
                      target="_blank"
                      rel="noreferrer"
                      className="btn btn-sm"
                      style={{ textDecoration: 'none' }}
                    >
                      <ExternalLink size={13} /> 获取官方 Npcap
                    </a>
                  )}
                </div>
              </Banner>
            )}

            <div className="row-wrap" style={{ gap: 8 }}>
              <select
                className="select"
                style={{ flex: '1 1 280px' }}
                value={selectedIface}
                onChange={(e) => setSelectedIface(e.target.value)}
                disabled={capturing || interfaces.length === 0}
              >
                {interfaces.length === 0 ? (
                  <option value="">未发现可用抓包网卡</option>
                ) : (
                  interfaces.map((iface) => (
                    <option key={iface.name} value={iface.name}>
                      {iface.description && iface.description !== iface.name
                        ? `${iface.description} (${iface.name})`
                        : iface.name}
                      {iface.addresses.length > 0 ? ` — ${iface.addresses.slice(0, 2).join(', ')}` : ''}
                    </option>
                  ))
                )}
              </select>
              <input
                className="input mono"
                style={{ flex: '1 1 220px' }}
                value={localBpf}
                onChange={(e) => setLocalBpf(e.target.value)}
                disabled={capturing}
                placeholder="捕获 BPF 过滤（可选，如 tcp port 443 or arp）"
              />
              <label className="row" style={{ gap: 5, fontSize: 12.5, color: 'var(--muted)', cursor: 'pointer' }}>
                <input
                  type="checkbox"
                  checked={promiscuous}
                  onChange={(e) => setPromiscuous(e.target.checked)}
                  disabled={capturing}
                />
                混杂模式
              </label>
              <button
                type="button"
                className="btn btn-sm"
                onClick={() => void refreshEnv()}
                disabled={capturing}
                title="重新扫描本机网卡与驱动"
              >
                <RefreshCw size={13} /> 刷新网卡
              </button>
              {!capturing ? (
                <button
                  type="button"
                  className="btn btn-primary btn-sm"
                  onClick={() => void startLocal()}
                  disabled={!envInfo?.localCaptureAvailable || !selectedIface}
                >
                  <Play size={13} /> 开始抓包
                </button>
              ) : (
                <button type="button" className="btn btn-danger btn-sm" onClick={() => void stopCapture()}>
                  <Square size={13} /> 停止抓包
                </button>
              )}
            </div>

            <div className="chip-rail">
              <span className="chip-strip-label">BPF 预设：</span>
              {BPF_PRESETS.map((p) => (
                <button
                  key={p.label}
                  type="button"
                  className="chip"
                  disabled={capturing}
                  onClick={() => setLocalBpf(p.bpf)}
                >
                  {p.label}
                </button>
              ))}
            </div>
          </div>
        )}

        {mode === 'ssh' && !native && (
          <Banner tone="warn">
            SSH 远端 tcpdump 抓包需要桌面客户端支持；当前 Web 预览可直接使用「报文构造与发包」或「载入演示样本」。
          </Banner>
        )}

        {mode === 'ssh' && native && (
          <div className="stack" style={{ gap: 10 }}>
            <div className="shark-ssh-grid">
              <div className="shark-f-host">
                <label className="field-label">主机 IP / 域名</label>
                <input
                  className="input input-sm mono"
                  value={sshHost}
                  onChange={(e) => setSshHost(e.target.value)}
                  disabled={capturing}
                  placeholder="Linux 服务器 / 路由器 IP"
                />
              </div>
              <div className="shark-f-port">
                <label className="field-label">端口</label>
                <input
                  className="input input-sm mono"
                  value={sshPort}
                  onChange={(e) => setSshPort(e.target.value)}
                  disabled={capturing}
                  placeholder="22"
                />
              </div>
              <div className="shark-f-user">
                <label className="field-label">用户名</label>
                <input
                  className="input input-sm mono"
                  value={sshUser}
                  onChange={(e) => setSshUser(e.target.value)}
                  disabled={capturing}
                  placeholder="root"
                />
              </div>
              <div className="shark-f-pass">
                <label className="field-label">密码（仅内存）</label>
                <input
                  className="input input-sm"
                  type="password"
                  value={sshPass}
                  onChange={(e) => setSshPass(e.target.value)}
                  disabled={capturing}
                  placeholder="留空则用私钥"
                />
              </div>
              <div className="shark-f-iface">
                <label className="field-label">抓包网卡</label>
                <input
                  className="input input-sm mono"
                  value={sshIface}
                  onChange={(e) => setSshIface(e.target.value)}
                  disabled={capturing}
                  placeholder="any"
                />
              </div>
              <div className="shark-f-bpf">
                <label className="field-label">BPF 过滤（自动排除本 SSH）</label>
                <input
                  className="input input-sm mono"
                  value={sshBpf}
                  onChange={(e) => setSshBpf(e.target.value)}
                  disabled={capturing}
                  placeholder="如 port 443 or icmp"
                />
              </div>
            </div>

            <div className="shark-ssh-footer">
              <div className="row-wrap" style={{ gap: 10 }}>
                <label className="row" style={{ gap: 5, fontSize: 12.5, color: 'var(--muted)', cursor: 'pointer' }}>
                  <input
                    type="checkbox"
                    checked={sshUseSudo}
                    onChange={(e) => setSshUseSudo(e.target.checked)}
                    disabled={capturing}
                  />
                  sudo -n tcpdump
                </label>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => setShowSshAdv((v) => !v)}
                  disabled={capturing}
                >
                  {showSshAdv ? '收起私钥 / 跳板机' : '私钥 / 跳板机'}
                </button>
              </div>
              <div className="shark-ssh-cta">
                {!capturing ? (
                  <button
                    type="button"
                    className="btn btn-primary btn-sm"
                    onClick={() => void startSsh()}
                  >
                    <Play size={13} /> 启动远端抓包
                  </button>
                ) : (
                  <button type="button" className="btn btn-danger btn-sm" onClick={() => void stopCapture()}>
                    <Square size={13} /> 停止远端抓包
                  </button>
                )}
              </div>
            </div>

            {showSshAdv && (
              <div className="stack" style={{ gap: 8, paddingTop: 6, borderTop: '1px solid var(--border)' }}>
                <div className="row-wrap" style={{ gap: 8 }}>
                  <input
                    className="input mono"
                    style={{ flex: '1 1 160px' }}
                    value={jumpHost}
                    onChange={(e) => setJumpHost(e.target.value)}
                    disabled={capturing}
                    placeholder="跳板机 Host（可选，如 bastion.corp）"
                  />
                  <input
                    className="input mono"
                    style={{ width: 72 }}
                    value={jumpPort}
                    onChange={(e) => setJumpPort(e.target.value)}
                    disabled={capturing}
                    placeholder="22"
                  />
                  <input
                    className="input mono"
                    style={{ width: 120 }}
                    value={jumpUser}
                    onChange={(e) => setJumpUser(e.target.value)}
                    disabled={capturing}
                    placeholder="跳板机用户"
                  />
                  <input
                    className="input"
                    type="password"
                    style={{ flex: '1 1 140px' }}
                    value={jumpPass}
                    onChange={(e) => setJumpPass(e.target.value)}
                    disabled={capturing}
                    placeholder="跳板机密码（仅内存）"
                  />
                </div>
                <textarea
                  className="textarea mono"
                  rows={2}
                  value={sshKey}
                  onChange={(e) => setSshKey(e.target.value)}
                  disabled={capturing}
                  placeholder="可选：粘贴 SSH 私钥 PEM / OpenSSH / PuTTY PPK 内容（留空则使用密码认证，仅本次内存使用）"
                />
              </div>
            )}
          </div>
        )}

        {mode === 'offline' && (
          <div className="stack" style={{ gap: 10 }}>
            <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 10 }}>
              <div style={{ fontSize: 13, color: 'var(--muted)' }}>
                {native
                  ? '直接导入 Wireshark / tcpdump / 交换机镜像导出的标准 .pcap 或 .pcapng 文件，离线拆解字段并支持网卡回放。'
                  : '桌面端支持直接导入任意 .pcap / .pcapng 并网卡回放；当前 Web 预览可一键加载演示样本，体验流量体检、通信矩阵与流时序分析。'}
              </div>
              <div className="row" style={{ gap: 6 }}>
                <button type="button" className="btn btn-sm" onClick={loadDemoCapture} disabled={capturing}>
                  <Sparkles size={14} /> 载入演示样本
                </button>
                {native && (
                  <button
                    type="button"
                    className="btn btn-primary btn-sm"
                    onClick={() => fileInputRef.current?.click()}
                    disabled={capturing}
                  >
                    <FolderOpen size={14} /> 选择 .pcap / .pcapng 文件
                  </button>
                )}
              </div>
            </div>

            {native && packets.length > 0 && (
              <div
                className="row-wrap"
                style={{
                  gap: 8,
                  paddingTop: 10,
                  borderTop: '1px solid var(--border)',
                  alignItems: 'center',
                }}
              >
                <span style={{ fontSize: 12, fontWeight: 700 }}>PCAP 流量回放（Packet Player）：</span>
                <select
                  className="select select-sm"
                  style={{ maxWidth: 230 }}
                  value={selectedIface}
                  onChange={(e) => setSelectedIface(e.target.value)}
                  disabled={replaying || interfaces.length === 0}
                >
                  {interfaces.length === 0 ? (
                    <option value="">无可用网卡</option>
                  ) : (
                    interfaces.map((iface) => (
                      <option key={iface.name} value={iface.name}>
                        {iface.description && iface.description !== iface.name
                          ? `${iface.description} (${iface.name})`
                          : iface.name}
                      </option>
                    ))
                  )}
                </select>
                <select
                  className="select select-sm"
                  value={replaySpeed}
                  onChange={(e) => setReplaySpeed(Number(e.target.value))}
                  disabled={replaying}
                >
                  <option value={0.5}>0.5x 慢速</option>
                  <option value={1}>1x 原速</option>
                  <option value={2}>2x 倍速</option>
                  <option value={5}>5x 加速</option>
                  <option value={0}>极速灌流</option>
                </select>
                <select
                  className="select select-sm"
                  value={replayLoops}
                  onChange={(e) => setReplayLoops(Number(e.target.value))}
                  disabled={replaying}
                >
                  <option value={1}>循环 1 次</option>
                  <option value={2}>循环 2 次</option>
                  <option value={3}>循环 3 次</option>
                  <option value={5}>循环 5 次</option>
                  <option value={10}>循环 10 次</option>
                </select>
                {!replaying ? (
                  <button
                    type="button"
                    className="btn btn-primary btn-sm"
                    disabled={!selectedIface || !envInfo?.localCaptureAvailable}
                    onClick={() => void startReplayPcap(Boolean(displayFilter.trim()))}
                  >
                    <Send size={13} /> {displayFilter.trim() ? `回放筛选包 (${filteredPackets.length})` : `回放全部 (${packets.length})`}
                  </button>
                ) : (
                  <button type="button" className="btn btn-danger btn-sm" onClick={() => void cancelReplay()}>
                    <Square size={13} /> 停止回放
                  </button>
                )}
              </div>
            )}
          </div>
        )}

        {mode === 'builder' && (
          <div className="stack" style={{ gap: 10 }}>
            <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8 }}>
              <div className="row-wrap" style={{ gap: 6 }}>
                <span style={{ fontSize: 12, color: 'var(--muted)' }}>快捷模板：</span>
                {PACKET_BUILDER_PRESETS.map((p) => (
                  <button
                    key={p.id}
                    type="button"
                    className="chip"
                    onClick={() => setBuilderCfg((prev) => ({ ...prev, ...p.patch }))}
                  >
                    {p.label}
                  </button>
                ))}
              </div>
              <div className="row-wrap" style={{ gap: 6 }}>
                {builtPacket.ipv4ChecksumHex && (
                  <Pill tone="ok" mono sq>IPv4 校验和 {builtPacket.ipv4ChecksumHex}</Pill>
                )}
                {builtPacket.l4ChecksumHex && (
                  <Pill tone="accent" mono sq>L4 校验和 {builtPacket.l4ChecksumHex}</Pill>
                )}
                <Pill sq mono>{builtPacket.bytes.length} B</Pill>
              </div>
            </div>

            <div className="row-wrap" style={{ gap: 8 }}>
              <select
                className="select select-sm"
                value={builderCfg.kind}
                onChange={(e) => setBuilderCfg((prev) => ({ ...prev, kind: e.target.value as PacketBuilderKind }))}
              >
                <option value="tcp">TCP 报文</option>
                <option value="udp">UDP 报文</option>
                <option value="icmp">ICMP Echo</option>
                <option value="arp">ARP 帧</option>
                <option value="dns">DNS 查询</option>
              </select>
              <input
                className="input mono"
                style={{ width: 174 }}
                value={builderCfg.srcMac}
                onChange={(e) => setBuilderCfg((prev) => ({ ...prev, srcMac: e.target.value }))}
                placeholder="源 MAC"
                title="源 MAC"
              />
              <input
                className="input mono"
                style={{ width: 174 }}
                value={builderCfg.dstMac}
                onChange={(e) => setBuilderCfg((prev) => ({ ...prev, dstMac: e.target.value }))}
                placeholder="目的 MAC"
                title="目的 MAC"
              />
              <input
                className="input mono"
                style={{ width: 92 }}
                value={builderCfg.vlanId ?? ''}
                onChange={(e) => {
                  const n = Number.parseInt(e.target.value, 10);
                  setBuilderCfg((prev) => ({ ...prev, vlanId: Number.isInteger(n) && n >= 1 && n <= 4094 ? n : null }));
                }}
                placeholder="VLAN(选)"
                title="可选 802.1Q VLAN ID (1-4094)"
              />
              <input
                className="input mono"
                style={{ width: 126 }}
                value={builderCfg.srcIp}
                onChange={(e) => setBuilderCfg((prev) => ({ ...prev, srcIp: e.target.value }))}
                placeholder="源 IPv4"
                title="源 IPv4"
              />
              <input
                className="input mono"
                style={{ width: 126 }}
                value={builderCfg.dstIp}
                onChange={(e) => setBuilderCfg((prev) => ({ ...prev, dstIp: e.target.value }))}
                placeholder="目的 IPv4"
                title="目的 IPv4"
              />
              {builderCfg.kind !== 'arp' && (
                <input
                  className="input mono"
                  type="number"
                  style={{ width: 70 }}
                  value={builderCfg.ttl}
                  onChange={(e) => setBuilderCfg((prev) => ({ ...prev, ttl: Number(e.target.value) || 64 }))}
                  title="IPv4 TTL"
                />
              )}
            </div>

            {builderCfg.kind === 'tcp' && (
              <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
                <input
                  className="input mono"
                  type="number"
                  style={{ width: 88 }}
                  value={builderCfg.srcPort}
                  onChange={(e) => setBuilderCfg((prev) => ({ ...prev, srcPort: Number(e.target.value) || 0 }))}
                  placeholder="源端口"
                  title="TCP 源端口"
                />
                <input
                  className="input mono"
                  type="number"
                  style={{ width: 88 }}
                  value={builderCfg.dstPort}
                  onChange={(e) => setBuilderCfg((prev) => ({ ...prev, dstPort: Number(e.target.value) || 0 }))}
                  placeholder="目的端口"
                  title="TCP 目的端口"
                />
                <input
                  className="input mono"
                  type="number"
                  style={{ width: 96 }}
                  value={builderCfg.tcpWindow}
                  onChange={(e) => setBuilderCfg((prev) => ({ ...prev, tcpWindow: Number(e.target.value) || 0 }))}
                  placeholder="Window"
                  title="TCP Window 大小（设 0 可模拟零窗口）"
                />
                {(['syn', 'ack', 'psh', 'fin', 'rst', 'urg'] as const).map((fl) => (
                  <label key={fl} className="row" style={{ gap: 3, fontSize: 12, cursor: 'pointer' }}>
                    <input
                      type="checkbox"
                      checked={builderCfg.tcpFlags[fl]}
                      onChange={(e) =>
                        setBuilderCfg((prev) => ({
                          ...prev,
                          tcpFlags: { ...prev.tcpFlags, [fl]: e.target.checked },
                        }))
                      }
                    />
                    {fl.toUpperCase()}
                  </label>
                ))}
              </div>
            )}

            {builderCfg.kind === 'udp' && (
              <div className="row-wrap" style={{ gap: 8 }}>
                <input
                  className="input mono"
                  type="number"
                  style={{ width: 96 }}
                  value={builderCfg.srcPort}
                  onChange={(e) => setBuilderCfg((prev) => ({ ...prev, srcPort: Number(e.target.value) || 0 }))}
                  placeholder="源端口"
                />
                <input
                  className="input mono"
                  type="number"
                  style={{ width: 96 }}
                  value={builderCfg.dstPort}
                  onChange={(e) => setBuilderCfg((prev) => ({ ...prev, dstPort: Number(e.target.value) || 0 }))}
                  placeholder="目的端口"
                />
              </div>
            )}

            {builderCfg.kind === 'dns' && (
              <div className="row-wrap" style={{ gap: 8 }}>
                <input
                  className="input mono"
                  style={{ flex: '1 1 220px' }}
                  value={builderCfg.dnsDomain}
                  onChange={(e) => setBuilderCfg((prev) => ({ ...prev, dnsDomain: e.target.value }))}
                  placeholder="待查询域名，如 api.github.com"
                />
                <select
                  className="select select-sm"
                  value={builderCfg.dnsQtype}
                  onChange={(e) => setBuilderCfg((prev) => ({ ...prev, dnsQtype: Number(e.target.value) as 1 | 5 | 15 | 16 | 28 }))}
                >
                  <option value={1}>A</option>
                  <option value={28}>AAAA</option>
                  <option value={5}>CNAME</option>
                  <option value={15}>MX</option>
                  <option value={16}>TXT</option>
                </select>
              </div>
            )}

            {builderCfg.kind === 'arp' && (
              <div className="row-wrap" style={{ gap: 8 }}>
                <select
                  className="select select-sm"
                  value={builderCfg.arpOp}
                  onChange={(e) => setBuilderCfg((prev) => ({ ...prev, arpOp: Number(e.target.value) as 1 | 2 }))}
                >
                  <option value={1}>Opcode 1 (ARP Request)</option>
                  <option value={2}>Opcode 2 (ARP Reply)</option>
                </select>
                <input
                  className="input mono"
                  style={{ width: 165 }}
                  value={builderCfg.arpTargetMac}
                  onChange={(e) => setBuilderCfg((prev) => ({ ...prev, arpTargetMac: e.target.value }))}
                  placeholder="Target MAC"
                />
              </div>
            )}

            {builderCfg.kind !== 'arp' && builderCfg.kind !== 'dns' && (
              <div className="row-wrap" style={{ gap: 8 }}>
                <select
                  className="select select-sm"
                  value={builderCfg.payloadMode}
                  onChange={(e) => setBuilderCfg((prev) => ({ ...prev, payloadMode: e.target.value as 'utf8' | 'hex' }))}
                >
                  <option value="utf8">载荷 UTF-8</option>
                  <option value="hex">载荷 Hex</option>
                </select>
                <input
                  className="input mono"
                  style={{ flex: '1 1 300px' }}
                  value={builderCfg.payloadText}
                  onChange={(e) => setBuilderCfg((prev) => ({ ...prev, payloadText: e.target.value }))}
                  placeholder="可选应用层载荷内容或十六进制字节串"
                />
              </div>
            )}

            {builtPacket.error && <Banner tone="err">{builtPacket.error}</Banner>}

            <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8 }}>
              <span className="mono" style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                摘要预览：{builtPacket.summary.protocol} · {builtPacket.summary.info}
              </span>
              <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
                {native && (
                  <>
                    <select
                      className="select select-sm"
                      style={{ maxWidth: 185 }}
                      value={selectedIface}
                      onChange={(e) => setSelectedIface(e.target.value)}
                      disabled={replaying || interfaces.length === 0}
                    >
                      {interfaces.length === 0 ? (
                        <option value="">无可用发包网卡</option>
                      ) : (
                        interfaces.map((iface) => (
                          <option key={iface.name} value={iface.name}>
                            {iface.description && iface.description !== iface.name
                              ? `${iface.description} (${iface.name})`
                              : iface.name}
                          </option>
                        ))
                      )}
                    </select>
                    <input
                      className="input mono"
                      type="number"
                      style={{ width: 64 }}
                      value={injectCount}
                      onChange={(e) => setInjectCount(Math.max(1, Math.min(500, Number(e.target.value) || 1)))}
                      title="发送帧数 (1-500)"
                    />
                    <input
                      className="input mono"
                      type="number"
                      style={{ width: 72 }}
                      value={injectIntervalMs}
                      onChange={(e) => setInjectIntervalMs(Math.max(0, Math.min(5000, Number(e.target.value) || 0)))}
                      title="帧间隔 (ms)"
                    />
                    {!replaying ? (
                      <button
                        type="button"
                        className="btn btn-sm"
                        disabled={Boolean(builtPacket.error) || !selectedIface || !envInfo?.localCaptureAvailable}
                        onClick={() => void sendBuiltPacketOnNic()}
                      >
                        <Send size={13} /> 真实网卡发包
                      </button>
                    ) : (
                      <button type="button" className="btn btn-danger btn-sm" onClick={() => void cancelReplay()}>
                        <Square size={13} /> 停止发包
                      </button>
                    )}
                  </>
                )}
                <button
                  type="button"
                  className="btn btn-sm"
                  disabled={Boolean(builtPacket.error)}
                  onClick={() => {
                    void copyText(builtPacket.rawHex);
                    toast('已复制完整以太网帧 Hex');
                  }}
                >
                  <Copy size={13} /> 复制帧 Hex
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  disabled={Boolean(builtPacket.error)}
                  onClick={downloadBuiltPcap}
                >
                  <Download size={13} /> 导出 .pcap
                </button>
                <button
                  type="button"
                  className="btn btn-primary btn-sm"
                  disabled={Boolean(builtPacket.error)}
                  onClick={injectBuiltPacket}
                >
                  <Plus size={13} /> 加入抓包列表并拆解
                </button>
              </div>
            </div>
          </div>
        )}

        {statusMsg && (
          <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 8 }}>
            {statusMsg}
          </div>
        )}
      </div>

      {error && <Banner tone="err">{error}</Banner>}

      {/* Display Filter Bar */}
      <div className="card" style={{ padding: 12 }}>
        <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
          <div style={{ position: 'relative', flex: '1 1 320px' }}>
            <Filter size={14} style={{ position: 'absolute', left: 10, top: 10, color: 'var(--muted)' }} />
            <input
              className="input mono"
              style={{ width: '100%', paddingLeft: 32, paddingRight: displayFilter ? 30 : 10, height: 34 }}
              value={displayFilter}
              onChange={(e) => setDisplayFilter(e.target.value)}
              placeholder="Wireshark 显示过滤：tls && sni contains github / ip == 10.0.0.1 / port == 53 / tcp.rst / lldp"
            />
            {displayFilter && (
              <button
                type="button"
                onClick={() => setDisplayFilter('')}
                aria-label="清空过滤"
                style={{
                  position: 'absolute',
                  right: 6,
                  top: 6,
                  width: 22,
                  height: 22,
                  border: 0,
                  background: 'transparent',
                  color: 'var(--muted)',
                  cursor: 'pointer',
                  display: 'inline-flex',
                  alignItems: 'center',
                  justifyContent: 'center',
                }}
              >
                <X size={13} />
              </button>
            )}
          </div>
          <label className="row" style={{ gap: 5, fontSize: 12, color: 'var(--muted)', cursor: 'pointer' }}>
            <input
              type="checkbox"
              checked={autoScroll}
              onChange={(e) => setAutoScroll(e.target.checked)}
            />
            自动滚底
          </label>
          <Pill tone="neutral" mono>
            显示 {filteredPackets.length} / 总计 {packets.length}
          </Pill>
          {stats.anomalyCount > 0 && (
            <button
              type="button"
              className="chip"
              style={{ borderColor: 'var(--err)', color: 'var(--err)' }}
              onClick={() => setDisplayFilter('expert')}
            >
              <AlertTriangle size={12} /> 发现 {stats.anomalyCount} 条异常包
            </button>
          )}
        </div>

        <div style={{ marginTop: 8 }}>
          <SubTabRail
            items={SHARK_FILTER_ITEMS}
            activeId={
              QUICK_DISPLAY_FILTERS.find(
                (q) => q.expr.toLowerCase() === displayFilter.trim().toLowerCase(),
              )
                ? displayFilter.trim() === ''
                  ? '__all__'
                  : QUICK_DISPLAY_FILTERS.find(
                      (q) => q.expr.toLowerCase() === displayFilter.trim().toLowerCase(),
                    )!.expr
                : null
            }
            onSelect={(id) => setDisplayFilter(id === '__all__' ? '' : id)}
            ariaLabel="协议显示快筛"
            variant="chip"
            pickerMode="auto"
            searchPlaceholder="筛选协议（如 tls / dns / arp / dhcp / 异常）..."
          />
        </div>

        {showStats && packets.length > 0 && (
          <div className="stack" style={{ gap: 10, marginTop: 10, paddingTop: 10, borderTop: '1px solid var(--border)' }}>
            <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8 }}>
              <div className="row-wrap" style={{ gap: 6 }}>
                <button
                  type="button"
                  className={`chip${statsTab === 'expert' ? ' active' : ''}`}
                  onClick={() => setStatsTab('expert')}
                >
                  专家体检 ({colasoft.healthScore}分 · {colasoft.grade})
                </button>
                <button
                  type="button"
                  className={`chip${statsTab === 'matrix' ? ' active' : ''}`}
                  onClick={() => setStatsTab('matrix')}
                >
                  通信矩阵 & 会话 ({colasoft.conversations.length})
                </button>
                <button
                  type="button"
                  className={`chip${statsTab === 'proto' ? ' active' : ''}`}
                  onClick={() => setStatsTab('proto')}
                >
                  协议分布 & SNI ({colasoft.protocols.length})
                </button>
              </div>
              <div className="row" style={{ gap: 6 }}>
                <Pill tone={colasoft.gradeTone} sq mono>
                  {colasoft.totalPackets} 包 · {fmtBytesShort(colasoft.totalBytes)} · {colasoft.avgPps.toFixed(1)} pps
                </Pill>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => {
                    const md = formatSharkDiagnosisMarkdown(colasoft, sourceLabel || 'NetPulse Shark 抓包会话');
                    void copyText(md);
                    toast('已复制中文抓包诊断报告（Markdown）');
                  }}
                >
                  <Copy size={12} /> 复制 Markdown 报告
                </button>
                <button
                  type="button"
                  className="btn btn-sm btn-primary"
                  onClick={() => {
                    const html = formatSharkDiagnosisHtml(colasoft, sourceLabel || 'NetPulse Shark 抓包会话');
                    const blob = new Blob([html], { type: 'text/html;charset=utf-8' });
                    const url = URL.createObjectURL(blob);
                    const a = document.createElement('a');
                    a.href = url;
                    a.download = `netpulse-shark-report-${new Date().toISOString().slice(0, 10)}.html`;
                    a.click();
                    window.setTimeout(() => URL.revokeObjectURL(url), 1000);
                    toast('已导出可汇报离线 HTML 图文诊断报告');
                  }}
                >
                  <Download size={12} /> 导出 HTML 报告
                </button>
              </div>
            </div>
            {statsTab === 'expert' && (
              <div className="stack" style={{ gap: 8 }}>
                {colasoft.findings.length === 0 ? (
                  <Banner tone="ok">
                    <strong>抓包体检健康（{colasoft.healthScore}/100）：</strong>
                    当前视图未发现 TCP 重传、零窗口、RST 中断、DNS 报错或 ICMP 不可达等显著异常。
                  </Banner>
                ) : (
                  colasoft.findings.map((f) => (
                    <div
                      key={f.id}
                      style={{
                        border: `1px solid ${f.severity === 'err' ? 'var(--err)' : f.severity === 'warn' ? 'var(--warn)' : 'var(--border)'}`,
                        borderLeft: `4px solid ${f.severity === 'err' ? 'var(--err)' : f.severity === 'warn' ? 'var(--warn)' : 'var(--accent)'}`,
                        borderRadius: 8,
                        padding: '9px 12px',
                        background: 'var(--bg-elev)',
                        display: 'flex',
                        flexDirection: 'column',
                        gap: 4,
                      }}
                    >
                      <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8 }}>
                        <div className="row-wrap" style={{ gap: 6 }}>
                          <Pill tone={f.severity === 'err' ? 'err' : f.severity === 'warn' ? 'warn' : 'accent'} sq>
                            {f.count} 包 · {f.ratioPct}%
                          </Pill>
                          <strong style={{ fontSize: 13 }}>{f.title}</strong>
                        </div>
                        <button
                          type="button"
                          className="btn btn-sm"
                          onClick={() => setDisplayFilter(f.filterExpr)}
                        >
                          <Filter size={12} /> 过滤定位
                        </button>
                      </div>
                      <div style={{ fontSize: 12, color: 'var(--ink-2)' }}>
                        <strong>根因判断：</strong>
                        {f.cause}
                      </div>
                      <div style={{ fontSize: 12, color: 'var(--muted)' }}>
                        <strong>排查建议：</strong>
                        {f.advice}
                      </div>
                    </div>
                  ))
                )}
              </div>
            )}

            {statsTab === 'matrix' && (
              <div className="stack" style={{ gap: 10 }}>
                {colasoft.matrix.nodes.length >= 2 && (
                  <div>
                    <div style={{ fontSize: 12, fontWeight: 700, marginBottom: 6 }}>
                      主机通信热力矩阵（Top {colasoft.matrix.nodes.length} 端点 · 点击单元格按源/目的双向过滤）
                    </div>
                    <div className="table-wrap">
                      <table className="np-table mono" style={{ fontSize: 11.2 }}>
                        <thead>
                          <tr>
                            <th>源 \ 目的</th>
                            {colasoft.matrix.nodes.map((n) => (
                              <th key={n} style={{ maxWidth: 110, overflow: 'hidden', textOverflow: 'ellipsis' }}>
                                {n}
                              </th>
                            ))}
                          </tr>
                        </thead>
                        <tbody>
                          {colasoft.matrix.nodes.map((src) => (
                            <tr key={src}>
                              <td style={{ fontWeight: 700, whiteSpace: 'nowrap' }}>{src}</td>
                              {colasoft.matrix.nodes.map((dst) => {
                                if (src === dst) {
                                  return (
                                    <td key={dst} style={{ color: 'var(--muted)', textAlign: 'center' }}>
                                      —
                                    </td>
                                  );
                                }
                                const cell = colasoft.matrix.cells[`${src}|${dst}`];
                                if (!cell) {
                                  return (
                                    <td key={dst} style={{ color: 'var(--muted)', textAlign: 'center', opacity: 0.4 }}>
                                      ·
                                    </td>
                                  );
                                }
                                const ratio = colasoft.matrix.maxBytes > 0 ? cell.bytes / colasoft.matrix.maxBytes : 0;
                                const alpha = Math.round(12 + ratio * 38);
                                return (
                                  <td
                                    key={dst}
                                    onClick={() => setDisplayFilter(`ip.src == ${src} && ip.dst == ${dst}`)}
                                    title={`${src} → ${dst}：${cell.packets} 包 / ${fmtBytesShort(cell.bytes)}${cell.anomalies ? ` / ${cell.anomalies} 异常` : ''}`}
                                    style={{
                                      cursor: 'pointer',
                                      textAlign: 'center',
                                      background:
                                        cell.anomalies > 0
                                          ? `color-mix(in srgb, var(--err) ${alpha}%, transparent)`
                                          : `color-mix(in srgb, var(--accent) ${alpha}%, transparent)`,
                                      fontWeight: ratio > 0.5 ? 700 : 500,
                                    }}
                                  >
                                    {fmtBytesShort(cell.bytes)}
                                  </td>
                                );
                              })}
                            </tr>
                          ))}
                        </tbody>
                      </table>
                    </div>
                  </div>
                )}

                <div>
                  <div style={{ fontSize: 12, fontWeight: 700, marginBottom: 6 }}>Top 通信会话（点击行聚焦双方流量）</div>
                  <div className="table-wrap">
                    <table className="np-table" style={{ fontSize: 12 }}>
                      <thead>
                        <tr>
                          <th>端点 A</th>
                          <th>端点 B</th>
                          <th>主协议</th>
                          <th className="num">包数</th>
                          <th className="num">流量</th>
                          <th className="num">异常</th>
                        </tr>
                      </thead>
                      <tbody>
                        {colasoft.conversations.map((c) => (
                          <tr
                            key={c.pairKey}
                            style={{ cursor: 'pointer' }}
                            onClick={() => setDisplayFilter(c.filterExpr)}
                          >
                            <td className="mono">{c.endpointA}</td>
                            <td className="mono">{c.endpointB}</td>
                            <td>
                              <Pill tone="accent" sq>{c.topProto}</Pill>
                            </td>
                            <td className="num mono">{c.packets}</td>
                            <td className="num mono" style={{ fontWeight: 700 }}>{fmtBytesShort(c.bytes)}</td>
                            <td className="num mono" style={{ color: c.anomalies > 0 ? 'var(--err)' : 'var(--muted)' }}>
                              {c.anomalies}
                            </td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                </div>
              </div>
            )}

            {statsTab === 'proto' && (
              <div className="grid-3" style={{ gap: 12 }}>
                <div>
                  <div style={{ fontSize: 12, fontWeight: 700, marginBottom: 6 }}>协议分布（按流量与包数）</div>
                  <div className="stack" style={{ gap: 5 }}>
                    {colasoft.protocols.map((p) => (
                      <button
                        key={p.protocol}
                        type="button"
                        onClick={() => setDisplayFilter(p.protocol.toLowerCase())}
                        style={{
                          width: '100%',
                          border: 0,
                          background: 'transparent',
                          padding: '3px 0',
                          cursor: 'pointer',
                          textAlign: 'left',
                          color: 'var(--text)',
                        }}
                      >
                        <div className="row" style={{ justifyContent: 'space-between', gap: 10, fontSize: 11.8, marginBottom: 3 }}>
                          <span className="mono" style={{ fontWeight: 600 }}>{p.protocol}</span>
                          <span className="mono" style={{ color: 'var(--muted)', whiteSpace: 'nowrap' }}>
                            {p.count} ({p.pct}%) · {fmtBytesShort(p.bytes)}
                          </span>
                        </div>
                        <div style={{ height: 5, borderRadius: 3, background: 'var(--border)', overflow: 'hidden' }}>
                          <div style={{ width: `${Math.max(3, p.pct)}%`, height: '100%', background: 'var(--accent)' }} />
                        </div>
                      </button>
                    ))}
                  </div>
                </div>
                <div>
                  <div style={{ fontSize: 12, fontWeight: 700, marginBottom: 6 }}>Top 通信端点（按流量）</div>
                  <div className="stack" style={{ gap: 3 }}>
                    {stats.topTalkers.map((t) => (
                      <button
                        key={t.endpoint}
                        type="button"
                        className="row"
                        style={{
                          justifyContent: 'space-between',
                          background: 'transparent',
                          border: 0,
                          padding: '2px 4px',
                          cursor: 'pointer',
                          fontSize: 12,
                          color: 'var(--text)',
                          textAlign: 'left',
                        }}
                        onClick={() => setDisplayFilter(`ip == ${t.endpoint}`)}
                      >
                        <span className="mono">{t.endpoint}</span>
                        <span className="mono" style={{ color: 'var(--muted)' }}>
                          {t.packets} 包 · {fmtBytesShort(t.bytes)}
                        </span>
                      </button>
                    ))}
                  </div>
                </div>
                <div>
                  <div style={{ fontSize: 12, fontWeight: 700, marginBottom: 6 }}>捕获到的 TLS SNI 主机</div>
                  {stats.uniqueSnis.length === 0 ? (
                    <div style={{ fontSize: 12, color: 'var(--muted)' }}>尚未捕获 TLS ClientHello SNI</div>
                  ) : (
                    <div className="row-wrap" style={{ gap: 5 }}>
                      {stats.uniqueSnis.map((sni) => (
                        <button
                          key={sni}
                          type="button"
                          className="chip mono"
                          onClick={() => setDisplayFilter(`sni == ${sni}`)}
                        >
                          {sni}
                        </button>
                      ))}
                    </div>
                  )}
                </div>
              </div>
            )}
          </div>
        )}
      </div>

      {/* Pane 1: Packet List / Conversations View with Always-Visible Export Toolbar */}
      <FileDropZone
        className="card"
        style={{ padding: 0, overflow: 'hidden' }}
        maxSize={64 * 1024 * 1024}
        onFiles={(files) => {
          if (files[0] && !capturing) handleImportFile(files[0]);
        }}
        hint="松手导入 .pcap / .pcapng 抓包文件进行离线协议拆解（≤ 64 MB）"
      >
        <div
          className="row-wrap"
          style={{
            justifyContent: 'space-between',
            alignItems: 'center',
            gap: 8,
            padding: '10px 12px',
            borderBottom: '1px solid var(--border)',
            background: 'var(--surface)',
          }}
        >
          <div className="seg">
            <button
              type="button"
              className={`seg-btn${tableView === 'packets' ? ' active' : ''}`}
              onClick={() => setTableView('packets')}
            >
              数据包明细 ({filteredPackets.length})
            </button>
            <button
              type="button"
              className={`seg-btn${tableView === 'conversations' ? ' active' : ''}`}
              onClick={() => setTableView('conversations')}
            >
              按会话聚合 ({conversations.length} 条流)
            </button>
          </div>

          <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
            {capturing && sharkPause.paused && (
              <Pill tone="warn" sq>
                {sharkPause.reason === 'ctrl' ? '按住 Ctrl 冻结列表' : '悬停冻结列表（后台持续抓包）'}
              </Pill>
            )}
            <button
              type="button"
              className="btn btn-primary btn-sm"
              onClick={() => void exportPcapng(false)}
              disabled={packets.length === 0}
              title="保存标准 Wireshark .pcapng 文件到下载目录"
            >
              <Download size={13} /> 导出 PCAPNG
            </button>
            {displayFilter.trim() && (
              <button
                type="button"
                className="btn btn-sm"
                onClick={() => void exportPcapng(true)}
                disabled={filteredPackets.length === 0}
              >
                <Download size={13} /> 仅导筛选 ({filteredPackets.length})
              </button>
            )}
            <button
              type="button"
              className="btn btn-sm"
              onClick={exportCsv}
              disabled={filteredPackets.length === 0}
              title="导出当前列表摘要为 CSV 表格（Excel 可直接打开）"
            >
              <Download size={13} /> 导出 CSV
            </button>
            <button
              type="button"
              className="btn btn-sm"
              onClick={() => void openExportDir()}
              title="打开 .pcapng 默认导出目录"
            >
              <FolderOpen size={13} /> 打开导出目录
            </button>
          </div>
        </div>

        {lastExportPath && (
          <div
            className="row-wrap"
            style={{
              justifyContent: 'space-between',
              alignItems: 'center',
              gap: 8,
              padding: '7px 12px',
              background: 'color-mix(in srgb, var(--ok) 10%, transparent)',
              borderBottom: '1px solid var(--border)',
              fontSize: 12,
            }}
          >
            <span className="mono" style={{ color: 'var(--ink)', wordBreak: 'break-all' }}>
              已导出：{lastExportPath}
            </span>
            <div className="row" style={{ gap: 6 }}>
              <button type="button" className="btn btn-sm" onClick={() => void openExportDir()}>
                打开所在文件夹
              </button>
              <button type="button" className="btn btn-sm" onClick={() => setLastExportPath(null)}>
                <X size={12} />
              </button>
            </div>
          </div>
        )}

        <div {...sharkPause.freezeProps}>
        {tableView === 'packets' ? (
          <NpDataTable
            data={filteredPackets}
            columns={packetColumns}
            tableClassName="np-table shark-table"
            scrollRef={listBoxRef}
            maxHeight={340}
            pageSize={50}
            pageSizeOptions={[25, 50, 100, 250]}
            autoResetPageIndex={!capturing}
            onRowClick={(p) => void selectPacket(p.no)}
            getRowStyle={(p) => {
              const isSel = selectedNo === p.no;
              const bg = isSel
                ? 'color-mix(in srgb, var(--accent) 20%, transparent)'
                : protoRowTint(p.protocol, p.expert);
              return bg ? { background: bg, fontSize: 12.2 } : { fontSize: 12.2 };
            }}
            emptyText={
              packets.length === 0
                ? '暂无抓包数据。请选择本机网卡、连接 SSH 远端 tcpdump，或直接将 .pcap / .pcapng 文件拖放到此处。'
                : '当前显示过滤条件下无匹配数据包。'
            }
          />
        ) : (
          <NpDataTable
            data={conversations}
            columns={convColumns}
            tableClassName="np-table shark-table"
            maxHeight={340}
            pageSize={25}
            pageSizeOptions={[25, 50, 100]}
            onRowClick={(c) => void selectPacket(c.firstNo)}
            emptyText="暂无会话流可聚合。"
          />
        )}
        </div>
      </FileDropZone>

      {/* Pane 2 & Pane 3: Protocol Tree + Hex / ASCII Inspector */}
      <div className="grid-2" style={{ gap: 12, alignItems: 'start' }}>
        {/* Pane 2: Protocol Tree */}
        <div className="card" style={{ padding: 12 }}>
          <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 8 }}>
            <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 13 }}>
              <Layers size={14} style={{ color: 'var(--accent)' }} />
              <span>协议分层树 {detail ? `· Frame #${detail.summary.no}` : ''}</span>
            </div>
            <div className="row" style={{ gap: 6 }}>
              {detail?.rawHex && (
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => {
                    const cloned = parseRawHexToPacketConfig(detail.rawHex);
                    if (!cloned) {
                      toast('当前帧非标准以太网 IPv4 / ARP / TCP / UDP / ICMP 报文，无法自动映射至构造器');
                      return;
                    }
                    setBuilderCfg(cloned);
                    setMode('builder');
                    toast(`已将 Frame #${detail.summary.no} 克隆至报文构造器，可修改字段并自动重算校验和`);
                  }}
                >
                  克隆至构造器
                </button>
              )}
              {detail?.summary.streamKey && (
                <>
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => setDisplayFilter(`stream == ${detail.summary.streamKey}`)}
                  >
                    仅看本流
                  </button>
                  <button
                    type="button"
                    className="btn btn-primary btn-sm"
                    onClick={() => void openFollowStream(detail.summary.streamKey!)}
                  >
                    追踪 {detail.summary.streamKey.startsWith('udp|') ? 'UDP' : 'TCP'} 流
                  </button>
                </>
              )}
            </div>
          </div>

          {!detail ? (
            <div style={{ padding: '26px 12px', textAlign: 'center', fontSize: 12.5, color: 'var(--muted)' }}>
              点击上方列表中的任意数据包，展开 Ethernet / VLAN / IP / TCP / TLS SNI / DNS / LLDP 逐层字段，并与右侧十六进制联动高亮。
            </div>
          ) : (
            <div className="stack" style={{ gap: 6, maxHeight: 300, overflowY: 'auto' }}>
              {detail.layers.map((layer, idx) => {
                const open = !!expandedLayers[idx];
                const isSelectedLayer =
                  highlightRange !== null &&
                  highlightRange[0] === layer.startByte &&
                  highlightRange[1] === layer.endByte;
                return (
                  <div
                    key={`${layer.protoKey}-${idx}`}
                    style={{
                      border: `1px solid ${isSelectedLayer ? 'var(--accent)' : 'var(--border)'}`,
                      borderRadius: 8,
                      overflow: 'hidden',
                    }}
                  >
                    <button
                      type="button"
                      onClick={() => {
                        setExpandedLayers((prev) => ({ ...prev, [idx]: !prev[idx] }));
                        setHighlightRange([layer.startByte, layer.endByte]);
                      }}
                      style={{
                        width: '100%',
                        display: 'flex',
                        alignItems: 'center',
                        justifyContent: 'space-between',
                        gap: 8,
                        padding: '6px 10px',
                        border: 0,
                        background: isSelectedLayer
                          ? 'color-mix(in srgb, var(--accent) 12%, transparent)'
                          : 'var(--surface-2)',
                        color: 'var(--ink)',
                        cursor: 'pointer',
                        fontSize: 12.2,
                        fontWeight: 600,
                        textAlign: 'left',
                      }}
                    >
                      <span className="row" style={{ gap: 6, minWidth: 0 }}>
                        {open ? <ChevronDown size={13} /> : <ChevronRight size={13} />}
                        <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                          {layer.name}
                        </span>
                      </span>
                      <span className="mono" style={{ fontSize: 11, color: 'var(--muted)', flexShrink: 0 }}>
                        [{layer.startByte}..{layer.endByte}]
                      </span>
                    </button>
                    {open && layer.fields.length > 0 && (
                      <div style={{ padding: '4px 10px 8px 26px', display: 'flex', flexDirection: 'column', gap: 3 }}>
                        {layer.fields.map((f, fIdx) => {
                          const fSel =
                            highlightRange !== null &&
                            highlightRange[0] === f.startByte &&
                            highlightRange[1] === f.endByte;
                          return (
                            <button
                              key={`${f.label}-${fIdx}`}
                              type="button"
                              onClick={() => setHighlightRange([f.startByte, f.endByte])}
                              style={{
                                display: 'flex',
                                justifyContent: 'space-between',
                                gap: 10,
                                border: 0,
                                borderRadius: 5,
                                padding: '2px 6px',
                                background: fSel
                                  ? 'color-mix(in srgb, var(--accent) 18%, transparent)'
                                  : 'transparent',
                                color: 'var(--ink)',
                                cursor: 'pointer',
                                fontSize: 12,
                                textAlign: 'left',
                              }}
                            >
                              <span style={{ color: 'var(--muted)', flexShrink: 0 }}>{f.label}:</span>
                              <span className="mono" style={{ wordBreak: 'break-all' }}>{f.value}</span>
                            </button>
                          );
                        })}
                      </div>
                    )}
                  </div>
                );
              })}
            </div>
          )}
        </div>

        {/* Pane 3: Hex + ASCII Byte Inspector */}
        <div className="card" style={{ padding: 12 }}>
          <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 8 }}>
            <span style={{ fontWeight: 700, fontSize: 13 }}>
              Hex + ASCII 原始字节 {detail ? `(${hexBytes.length} bytes)` : ''}
            </span>
            {detail && (
              <div className="row" style={{ gap: 6 }}>
                {highlightRange && (
                  <Pill tone="accent" mono>
                    高亮 {highlightRange[0]}..{highlightRange[1]} ({Math.max(0, highlightRange[1] - highlightRange[0])}B)
                  </Pill>
                )}
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => {
                    void copyText(detail.rawHex);
                    toast('已复制原始 Hex 字节串');
                  }}
                >
                  <Copy size={12} /> 复制 Hex
                </button>
              </div>
            )}
          </div>

          {!detail ? (
            <div style={{ padding: '26px 12px', textAlign: 'center', fontSize: 12.5, color: 'var(--muted)' }}>
              选中数据包后显示每行 16 字节的偏移、十六进制与 ASCII 视图。
            </div>
          ) : (
            <div
              className="mono"
              style={{
                maxHeight: 300,
                overflowY: 'auto',
                overflowX: 'auto',
                fontSize: 11.8,
                lineHeight: 1.65,
                background: 'var(--surface-2)',
                borderRadius: 8,
                padding: '8px 10px',
              }}
            >
              {Array.from({ length: Math.ceil(hexBytes.length / 16) }, (_, rowIdx) => {
                const base = rowIdx * 16;
                const slice = hexBytes.slice(base, base + 16);
                return (
                  <div key={base} style={{ display: 'flex', gap: 12, whiteSpace: 'pre' }}>
                    <span style={{ color: 'var(--muted)', userSelect: 'none' }}>
                      {base.toString(16).padStart(4, '0')}
                    </span>
                    <span>
                      {slice.map((b, i) => {
                        const off = base + i;
                        const hl =
                          highlightRange !== null &&
                          off >= highlightRange[0] &&
                          off < highlightRange[1];
                        return (
                          <span
                            key={off}
                            style={{
                              padding: '0 2px',
                              borderRadius: 3,
                              background: hl ? 'var(--accent)' : 'transparent',
                              color: hl ? '#fff' : 'var(--ink)',
                              marginRight: i === 7 ? 6 : 1,
                            }}
                          >
                            {b.toString(16).padStart(2, '0')}
                          </span>
                        );
                      })}
                      {slice.length < 16 ? '   '.repeat(16 - slice.length) : ''}
                    </span>
                    <span style={{ color: 'var(--muted)' }}>
                      {slice.map((b, i) => {
                        const off = base + i;
                        const hl =
                          highlightRange !== null &&
                          off >= highlightRange[0] &&
                          off < highlightRange[1];
                        const ch = b >= 32 && b <= 126 ? String.fromCharCode(b) : '.';
                        return (
                          <span
                            key={off}
                            style={{
                              background: hl ? 'color-mix(in srgb, var(--accent) 28%, transparent)' : 'transparent',
                              color: hl ? 'var(--ink)' : undefined,
                            }}
                          >
                            {ch}
                          </span>
                        );
                      })}
                    </span>
                  </div>
                );
              })}
            </div>
          )}
        </div>
      </div>

      {/* Follow TCP / UDP Stream Modal */}
      {followStream && (
        <div
          className="modal-backdrop"
          onClick={() => setFollowStream(null)}
          style={{
            position: 'fixed',
            inset: 0,
            background: 'rgba(15, 23, 42, 0.55)',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            zIndex: 1000,
            padding: 16,
          }}
        >
          <div
            className="card"
            onClick={(e) => e.stopPropagation()}
            style={{ width: 'min(900px, 96vw)', maxHeight: '86vh', display: 'flex', flexDirection: 'column', gap: 10 }}
          >
            <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8 }}>
              <div>
                <div style={{ fontWeight: 700, fontSize: 15 }}>
                  追踪 {followStream.protocol} 流：{followStream.clientEndpoint} ⇄ {followStream.serverEndpoint}
                </div>
                <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 2 }}>
                  共 {followStream.totalPackets} 个数据包 · 客户端发出 {fmtBytesShort(followStream.c2sBytes)}（红） · 服务端返回 {fmtBytesShort(followStream.s2cBytes)}（蓝）
                </div>
              </div>
              <div className="row" style={{ gap: 6 }}>
                <button
                  type="button"
                  className={`btn btn-sm${followView === 'utf8' ? ' btn-primary' : ''}`}
                  onClick={() => setFollowView('utf8')}
                >
                  ASCII / UTF-8
                </button>
                <button
                  type="button"
                  className={`btn btn-sm${followView === 'hex' ? ' btn-primary' : ''}`}
                  onClick={() => setFollowView('hex')}
                >
                  Hex
                </button>
                <button
                  type="button"
                  className={`btn btn-sm${followView === 'timeline' ? ' btn-primary' : ''}`}
                  onClick={() => setFollowView('timeline')}
                >
                  时序延迟
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => {
                    const txt = followStream.chunks
                      .map((c) => `[#${c.packetNo} ${c.direction === 'c2s' ? 'C→S' : 'S→C'} ${c.bytesLen}B]\n${followView === 'hex' ? c.hex : c.text}`)
                      .join('\n\n');
                    void copyText(txt);
                    toast('已复制整条会话流内容');
                  }}
                >
                  <Copy size={13} /> 复制流
                </button>
                <button type="button" className="btn btn-sm" onClick={() => setFollowStream(null)}>
                  <X size={13} /> 关闭
                </button>
              </div>
            </div>

            <div
              className="mono"
              style={{
                flex: 1,
                overflowY: 'auto',
                background: 'var(--surface-2)',
                borderRadius: 8,
                padding: 12,
                fontSize: 12,
                lineHeight: 1.55,
                whiteSpace: 'pre-wrap',
                wordBreak: 'break-all',
              }}
            >
              {followView === 'timeline' ? (
                !followTimeline || followTimeline.points.length === 0 ? (
                  <div style={{ color: 'var(--muted)' }}>当前缓冲区未匹配到该流的逐帧时间序列。</div>
                ) : (
                  <div className="stack" style={{ gap: 8, whiteSpace: 'normal' }}>
                    <div className="row-wrap" style={{ gap: 8 }}>
                      <Pill tone="accent" sq>总跨度 {followTimeline.durationMs.toFixed(1)} ms</Pill>
                      {followTimeline.handshakeRttMs !== null && (
                        <Pill tone="ok" sq>握手 RTT {followTimeline.handshakeRttMs.toFixed(1)} ms</Pill>
                      )}
                      <Pill sq>网络段均间隔 {followTimeline.avgNetworkGapMs.toFixed(1)} ms</Pill>
                      <Pill tone={followTimeline.avgAppTurnaroundMs >= 100 ? 'warn' : 'accent'} sq>
                        服务端响应均耗时 {followTimeline.avgAppTurnaroundMs.toFixed(1)} ms
                      </Pill>
                      <Pill tone={followTimeline.maxGapMs >= 200 ? 'err' : followTimeline.maxGapMs >= 80 ? 'warn' : 'ok'} sq>
                        最大停顿 {followTimeline.maxGapMs.toFixed(1)} ms
                        {followTimeline.maxGapPacketNo ? ` (#${followTimeline.maxGapPacketNo})` : ''}
                      </Pill>
                      {followTimeline.anomalyCount > 0 && <Pill tone="err" sq>{followTimeline.anomalyCount} 异常包</Pill>}
                    </div>

                    {/* Colasoft-style Client <-> Server SVG Sequence Ladder Diagram */}
                    {(() => {
                      const shown = followTimeline.points.slice(0, 40);
                      const rowH = 34;
                      const padTop = 30;
                      const svgH = padTop + shown.length * rowH + 14;
                      const xLeft = 116;
                      const xRight = 484;
                      const totalAttr = followTimeline.avgNetworkGapMs + followTimeline.avgAppTurnaroundMs;
                      const netPct = totalAttr > 0 ? Math.round((followTimeline.avgNetworkGapMs / totalAttr) * 100) : 50;
                      const appPct = 100 - netPct;
                      return (
                        <div style={{ background: 'var(--surface)', border: '1px solid var(--border)', borderRadius: 8, padding: 10 }}>
                          <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 6, fontSize: 11.5 }}>
                            <strong>TCP / 会话交互时序梯形图（前 {shown.length} 帧）</strong>
                            <span style={{ color: 'var(--muted)' }}>
                              延迟归因参考：网络传输 {netPct}% · 服务端处理 {appPct}%
                            </span>
                          </div>
                          <div style={{ display: 'flex', height: 7, borderRadius: 4, overflow: 'hidden', marginBottom: 8, background: 'var(--border)' }}>
                            <div style={{ width: `${netPct}%`, background: 'var(--accent)' }} title={`网络传输均值 ${followTimeline.avgNetworkGapMs}ms`} />
                            <div style={{ width: `${appPct}%`, background: 'var(--warn)' }} title={`服务端响应均值 ${followTimeline.avgAppTurnaroundMs}ms`} />
                          </div>
                          <svg
                            viewBox={`0 0 600 ${svgH}`}
                            style={{ width: '100%', height: Math.min(360, svgH), display: 'block' }}
                            role="img"
                            aria-label="TCP 交互时序梯形图"
                          >
                            <text x={xLeft} y={16} textAnchor="middle" fontSize="11" fontWeight="700" fill="var(--ink)">
                              {followTimeline.endpointA}
                            </text>
                            <text x={xRight} y={16} textAnchor="middle" fontSize="11" fontWeight="700" fill="var(--ink)">
                              {followTimeline.endpointB}
                            </text>
                            <line x1={xLeft} y1={24} x2={xLeft} y2={svgH - 6} stroke="var(--border)" strokeWidth={1.5} strokeDasharray="4 3" />
                            <line x1={xRight} y1={24} x2={xRight} y2={svgH - 6} stroke="var(--border)" strokeWidth={1.5} strokeDasharray="4 3" />
                            {shown.map((pt, idx) => {
                              const y = padTop + idx * rowH + 18;
                              const isA2B = pt.direction === 'a2b';
                              const x1 = isA2B ? xLeft + 4 : xRight - 4;
                              const x2 = isA2B ? xRight - 6 : xLeft + 6;
                              const stroke = pt.expert
                                ? 'var(--err)'
                                : pt.deltaMs >= 100
                                  ? 'var(--warn)'
                                  : isA2B
                                    ? 'var(--accent)'
                                    : 'var(--ok)';
                              const arrowPts = isA2B
                                ? `${x2},${y} ${x2 - 7},${y - 4} ${x2 - 7},${y + 4}`
                                : `${x2},${y} ${x2 + 7},${y - 4} ${x2 + 7},${y + 4}`;
                              const shortInfo = pt.info.length > 48 ? `${pt.info.slice(0, 46)}…` : pt.info;
                              return (
                                <g key={pt.no}>
                                  <text x={8} y={y + 3} fontSize="10" fill="var(--muted)">
                                    #{pt.no} +{pt.relSec.toFixed(3)}s
                                  </text>
                                  <line x1={x1} y1={y} x2={x2} y2={y} stroke={stroke} strokeWidth={pt.expert ? 2.2 : 1.5} />
                                  <polygon points={arrowPts} fill={stroke} />
                                  <text x={(xLeft + xRight) / 2} y={y - 5} textAnchor="middle" fontSize="10" fill={stroke}>
                                    {shortInfo}
                                  </text>
                                  <text x={592} y={y + 3} textAnchor="end" fontSize="10" fill={pt.deltaMs >= 100 ? 'var(--err)' : 'var(--muted)'}>
                                    Δ{pt.deltaMs.toFixed(1)}ms
                                  </text>
                                </g>
                              );
                            })}
                          </svg>
                        </div>
                      );
                    })()}
                    {followTimeline.points.slice(0, 120).map((pt) => {
                      const barPct =
                        followTimeline.maxGapMs > 0
                          ? Math.min(100, Math.max(2, (pt.deltaMs / followTimeline.maxGapMs) * 100))
                          : 2;
                      const isSlow = pt.deltaMs >= 100;
                      return (
                        <div
                          key={pt.no}
                          style={{
                            padding: '5px 8px',
                            borderRadius: 6,
                            background: pt.expert
                              ? 'color-mix(in srgb, var(--err) 10%, var(--surface))'
                              : 'var(--surface)',
                            border: '1px solid var(--border)',
                            fontSize: 11.5,
                          }}
                        >
                          <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8 }}>
                            <span>
                              <strong>#{pt.no}</strong> · +{pt.relSec.toFixed(3)}s · {pt.src} → {pt.dst} ({pt.length}B)
                            </span>
                            <span style={{ fontWeight: 700, color: isSlow ? 'var(--err)' : 'var(--accent)' }}>
                              Δ {pt.deltaMs.toFixed(2)} ms
                            </span>
                          </div>
                          <div style={{ height: 4, borderRadius: 2, background: 'var(--border)', margin: '4px 0', overflow: 'hidden' }}>
                            <div
                              style={{
                                width: `${barPct}%`,
                                height: '100%',
                                background: pt.expert || isSlow ? 'var(--err)' : 'var(--accent)',
                              }}
                            />
                          </div>
                          <div style={{ color: 'var(--muted)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                            {pt.info}
                          </div>
                        </div>
                      );
                    })}
                  </div>
                )
              ) : followStream.chunks.length === 0 ? (
                <div style={{ color: 'var(--muted)' }}>该会话流仅包含握手/控制包，无应用层载荷数据。</div>
              ) : (
                followStream.chunks.map((c, idx) => (
                  <div
                    key={`${c.packetNo}-${idx}`}
                    style={{
                      marginBottom: 8,
                      padding: '6px 8px',
                      borderRadius: 6,
                      borderLeft: `3px solid ${c.direction === 'c2s' ? 'var(--err)' : 'var(--accent)'}`,
                      background:
                        c.direction === 'c2s'
                          ? 'color-mix(in srgb, var(--err) 7%, transparent)'
                          : 'color-mix(in srgb, var(--accent) 7%, transparent)',
                    }}
                  >
                    <div style={{ fontSize: 11, color: 'var(--muted)', marginBottom: 3 }}>
                      #{c.packetNo} · {c.src} → {c.dst} ({c.bytesLen} B)
                    </div>
                    <div style={{ color: c.direction === 'c2s' ? 'var(--err)' : 'var(--accent)' }}>
                      {followView === 'hex' ? c.hex.replace(/(.{2})/g, '$1 ').trim() : c.text}
                    </div>
                  </div>
                ))
              )}
            </div>
          </div>
        </div>
      )}
    </div>
  );
};

import React, { useEffect, useMemo, useRef, useState } from 'react';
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
  Play,
  RefreshCw,
  Server,
  Square,
  Trash2,
  Waves,
  X,
} from 'lucide-react';
import {
  isTauriNative,
  nativeBridge,
  type SharkEnvInfo,
  type SharkFollowStreamResult,
  type SharkInterface,
  type SharkPacketDetail,
  type SharkPacketSummary,
  type SharkStreamEvent,
} from '../../services/nativeBridge';
import { matchesSharkFilter, summarizeSharkPackets } from '../../utils/sharkFilter';
import { copyText } from '../../utils/format';
import { Banner, PageHeader, Pill } from '../../components/ui';
import { useApp } from '../../context/AppContext';
import { useTabScope } from '../../context/TabScopeContext';

type CaptureMode = 'local' | 'ssh' | 'offline';

const BPF_PRESETS = [
  { label: '全部流量', bpf: '' },
  { label: 'HTTPS / HTTP', bpf: 'tcp port 443 or tcp port 80' },
  { label: 'DNS 53', bpf: 'port 53' },
  { label: 'ICMP', bpf: 'icmp or icmp6' },
  { label: 'ARP / LLDP', bpf: 'arp or ether proto 0x88cc' },
  { label: 'DHCP', bpf: 'port 67 or port 68' },
];

const QUICK_DISPLAY_FILTERS = [
  { label: '全部', expr: '' },
  { label: '⚠ 异常 RST/重传', expr: 'expert' },
  { label: 'TLS / SNI', expr: 'tls' },
  { label: 'DNS', expr: 'dns' },
  { label: 'HTTP', expr: 'http' },
  { label: 'ARP / LLDP', expr: 'arp || lldp' },
  { label: 'DHCP', expr: 'dhcp' },
  { label: 'ICMP', expr: 'icmp || icmpv6' },
];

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

function fmtBytesShort(n: number): string {
  if (n >= 1024 * 1024) return `${(n / (1024 * 1024)).toFixed(2)} MB`;
  if (n >= 1024) return `${(n / 1024).toFixed(1)} KB`;
  return `${n} B`;
}

export const SharkPage: React.FC = () => {
  const { toast } = useApp();
  const tabScope = useTabScope();
  const native = isTauriNative();

  const [envInfo, setEnvInfo] = useState<SharkEnvInfo | null>(null);
  const [interfaces, setInterfaces] = useState<SharkInterface[]>([]);
  const [mode, setMode] = useState<CaptureMode>('local');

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
  const [dropped, setDropped] = useState(0);
  const [autoScroll, setAutoScroll] = useState(true);
  const [showStats, setShowStats] = useState(false);

  // Display filter & selection
  const [displayFilter, setDisplayFilter] = useState('');
  const [selectedNo, setSelectedNo] = useState<number | null>(null);
  const [detail, setDetail] = useState<SharkPacketDetail | null>(null);
  const [expandedLayers, setExpandedLayers] = useState<Record<number, boolean>>({ 1: true, 2: true, 3: true, 4: true });
  const [highlightRange, setHighlightRange] = useState<[number, number] | null>(null);

  // Follow TCP/UDP stream modal
  const [followStream, setFollowStream] = useState<SharkFollowStreamResult | null>(null);
  const [followView, setFollowView] = useState<'utf8' | 'hex'>('utf8');

  const fileInputRef = useRef<HTMLInputElement | null>(null);
  const listBoxRef = useRef<HTMLDivElement | null>(null);
  const capturingRef = useRef(false);
  capturingRef.current = capturing;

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
    if (autoScroll && capturing && listBoxRef.current) {
      listBoxRef.current.scrollTop = listBoxRef.current.scrollHeight;
    }
  }, [packets.length, autoScroll, capturing]);

  const filteredPackets = useMemo(() => {
    if (!displayFilter.trim()) return packets;
    return packets.filter((p) => matchesSharkFilter(p, displayFilter));
  }, [packets, displayFilter]);

  const stats = useMemo(() => summarizeSharkPackets(filteredPackets), [filteredPackets]);

  // Keep DOM table snappy by windowing the visible slice when > 1500 rows
  const MAX_RENDER_ROWS = 1200;
  const visibleRows = useMemo(() => {
    if (filteredPackets.length <= MAX_RENDER_ROWS) return filteredPackets;
    return filteredPackets.slice(filteredPackets.length - MAX_RENDER_ROWS);
  }, [filteredPackets]);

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
    setPackets([]);
    setSelectedNo(null);
    setDetail(null);
    setHighlightRange(null);
    setDropped(0);
    toast('已清空抓包缓冲区');
  };

  const selectPacket = async (no: number) => {
    setSelectedNo(no);
    setHighlightRange(null);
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
    try {
      const res = await nativeBridge.sharkFollowStream(streamKey);
      setFollowStream(res);
      setFollowView('utf8');
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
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
    try {
      const nos = onlyFiltered && displayFilter.trim() ? filteredPackets.map((p) => p.no) : undefined;
      const stamp = new Date().toISOString().slice(0, 19).replace(/[:T]/g, '-');
      const res = await nativeBridge.sharkSavePcapngFile(`netpulse-shark-${stamp}.pcapng`, nos);
      toast(`已保存 ${res.packetCount} 个包至 ${res.savedPath}（可直接用 Wireshark 打开）`);
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  const hexBytes = useMemo(() => (detail ? parseHexBytes(detail.rawHex) : []), [detail]);

  if (!native) {
    return (
      <div className="stack">
        <PageHeader
          title="网卡底层抓包仪 (NetPulse Shark)"
          subtitle="Wireshark 经典三栏视图：L2–L7 协议拆解、TCP 专家异常分析、SSH 远端 tcpdump 与 PCAPNG 导入导出"
          back
        />
        <Banner tone="warn">
          底层抓包与 PCAPNG 原生拆解引擎需要在 NetPulse 桌面端或移动端客户端运行（浏览器沙盒无法访问底层网卡或建立原生 SSH 通道）。
        </Banner>
      </div>
    );
  }

  return (
    <div className="stack" style={{ gap: 12 }}>
      <PageHeader
        title="网卡底层抓包仪 (NetPulse Shark)"
        subtitle="本机 Npcap/libpcap 动态抓包 + SSH 远端 tcpdump 免驱流式抓包 + 离线 .pcap/.pcapng 三栏协议拆解"
        back
        badge={
          capturing ? (
            <Pill tone="ok">抓包中 · {packets.length}</Pill>
          ) : (
            <Pill tone="accent">{envInfo?.driverName ?? '检测驱动中...'}</Pill>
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
              onClick={() => fileInputRef.current?.click()}
              disabled={capturing}
            >
              <FolderOpen size={14} /> 导入 PCAP
            </button>
            <button
              type="button"
              className="btn btn-sm"
              onClick={() => void exportPcapng(false)}
              disabled={packets.length === 0}
            >
              <Download size={14} /> 导出 PCAPNG
            </button>
            {displayFilter.trim() && (
              <button
                type="button"
                className="btn btn-sm"
                onClick={() => void exportPcapng(true)}
                disabled={filteredPackets.length === 0}
              >
                <Download size={14} /> 仅导筛选 ({filteredPackets.length})
              </button>
            )}
            <button
              type="button"
              className="btn btn-sm"
              onClick={() => setShowStats((v) => !v)}
              disabled={packets.length === 0}
            >
              <Activity size={14} /> {showStats ? '收起统计' : '协议统计'}
            </button>
            <button
              type="button"
              className="btn btn-sm"
              onClick={() => void clearPackets()}
              disabled={packets.length === 0}
            >
              <Trash2 size={14} /> 清空
            </button>
          </div>
        }
      />

      {/* Capture Source Configuration Card */}
      <div className="card" style={{ padding: 14 }}>
        <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 10 }}>
          <div className="seg-tabs">
            <button
              type="button"
              className={`seg-tab${mode === 'local' ? ' active' : ''}`}
              onClick={() => setMode('local')}
            >
              <Waves size={13} /> 本机网卡 (Npcap / BPF)
            </button>
            <button
              type="button"
              className={`seg-tab${mode === 'ssh' ? ' active' : ''}`}
              onClick={() => setMode('ssh')}
            >
              <Server size={13} /> SSH 远端 tcpdump（全端免驱）
            </button>
            <button
              type="button"
              className={`seg-tab${mode === 'offline' ? ' active' : ''}`}
              onClick={() => setMode('offline')}
            >
              <FolderOpen size={13} /> 离线分析 (.pcap / .pcapng)
            </button>
          </div>
          <div className="row" style={{ gap: 6 }}>
            {sourceLabel && <Pill tone="neutral">{sourceLabel}</Pill>}
            {dropped > 0 && <Pill tone="warn">上限丢弃 {dropped}</Pill>}
          </div>
        </div>

        {mode === 'local' && (
          <div className="stack" style={{ gap: 10 }}>
            {envInfo && !envInfo.localCaptureAvailable && (
              <Banner tone="warn">
                <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8 }}>
                  <span>{envInfo.installHint ?? '本机未检测到 libpcap / Npcap 驱动，可切换至「SSH 远端 tcpdump」免驱抓包。'}</span>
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

            <div className="row-wrap" style={{ gap: 6 }}>
              <span style={{ fontSize: 12, color: 'var(--muted)' }}>BPF 预设：</span>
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

        {mode === 'ssh' && (
          <div className="stack" style={{ gap: 10 }}>
            <div className="row-wrap" style={{ gap: 8 }}>
              <input
                className="input mono"
                style={{ flex: '1 1 160px' }}
                value={sshHost}
                onChange={(e) => setSshHost(e.target.value)}
                disabled={capturing}
                placeholder="Linux 服务器 / 路由器 IP"
              />
              <input
                className="input mono"
                style={{ width: 72 }}
                value={sshPort}
                onChange={(e) => setSshPort(e.target.value)}
                disabled={capturing}
                placeholder="22"
              />
              <input
                className="input mono"
                style={{ width: 110 }}
                value={sshUser}
                onChange={(e) => setSshUser(e.target.value)}
                disabled={capturing}
                placeholder="用户名"
              />
              <input
                className="input"
                type="password"
                style={{ flex: '1 1 130px' }}
                value={sshPass}
                onChange={(e) => setSshPass(e.target.value)}
                disabled={capturing}
                placeholder="密码（仅内存使用，不落盘）"
              />
              <input
                className="input mono"
                style={{ width: 100 }}
                value={sshIface}
                onChange={(e) => setSshIface(e.target.value)}
                disabled={capturing}
                placeholder="网卡 (any)"
              />
              <input
                className="input mono"
                style={{ flex: '1 1 180px' }}
                value={sshBpf}
                onChange={(e) => setSshBpf(e.target.value)}
                disabled={capturing}
                placeholder="BPF（自动排除本 SSH 流量）"
              />
            </div>

            <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8 }}>
              <div className="row-wrap" style={{ gap: 10 }}>
                <label className="row" style={{ gap: 5, fontSize: 12.5, color: 'var(--muted)', cursor: 'pointer' }}>
                  <input
                    type="checkbox"
                    checked={sshUseSudo}
                    onChange={(e) => setSshUseSudo(e.target.checked)}
                    disabled={capturing}
                  />
                  使用 sudo -n tcpdump
                </label>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => setShowSshAdv((v) => !v)}
                  disabled={capturing}
                >
                  {showSshAdv ? '收起私钥 / 跳板机' : '私钥 / ProxyJump 跳板机'}
                </button>
              </div>
              <div className="row" style={{ gap: 8 }}>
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
          <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 10 }}>
            <div style={{ fontSize: 13, color: 'var(--muted)' }}>
              直接导入 Wireshark / tcpdump / 交换机镜像导出的标准 <code>.pcap</code> 或 <code>.pcapng</code> 文件（支持 Ethernet / VLAN / Linux SLL / Loopback / Raw IP），离线拆解全量字段并追踪 TCP 流。
            </div>
            <button
              type="button"
              className="btn btn-primary btn-sm"
              onClick={() => fileInputRef.current?.click()}
              disabled={capturing}
            >
              <FolderOpen size={14} /> 选择 .pcap / .pcapng 文件
            </button>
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

        <div className="row-wrap" style={{ gap: 6, marginTop: 8 }}>
          {QUICK_DISPLAY_FILTERS.map((q) => {
            const active = displayFilter.trim().toLowerCase() === q.expr.toLowerCase();
            return (
              <button
                key={q.label}
                type="button"
                className={`chip${active ? ' active' : ''}`}
                onClick={() => setDisplayFilter(q.expr)}
              >
                {q.label}
              </button>
            );
          })}
        </div>

        {showStats && packets.length > 0 && (
          <div className="grid-3" style={{ gap: 10, marginTop: 10, paddingTop: 10, borderTop: '1px solid var(--border)' }}>
            <div>
              <div style={{ fontSize: 12, fontWeight: 700, marginBottom: 6 }}>协议分布</div>
              <div className="row-wrap" style={{ gap: 5 }}>
                {stats.protocols.map((p) => (
                  <button
                    key={p.protocol}
                    type="button"
                    className="chip"
                    onClick={() => setDisplayFilter(p.protocol.toLowerCase())}
                  >
                    {p.protocol} {p.count} ({p.pct}%)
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

      {/* Pane 1: Packet List */}
      <div className="card" style={{ padding: 0, overflow: 'hidden' }}>
        <div
          ref={listBoxRef}
          style={{
            maxHeight: 280,
            overflowY: 'auto',
            overflowX: 'auto',
          }}
        >
          <table className="table" style={{ margin: 0, fontSize: 12.2 }}>
            <thead>
              <tr>
                <th style={{ width: 54 }}>#</th>
                <th style={{ width: 78 }}>时间(s)</th>
                <th style={{ width: 165 }}>源地址</th>
                <th style={{ width: 165 }}>目的地址</th>
                <th style={{ width: 84 }}>协议</th>
                <th style={{ width: 64 }}>长度</th>
                <th>摘要 / 专家诊断</th>
              </tr>
            </thead>
            <tbody>
              {visibleRows.length === 0 ? (
                <tr>
                  <td colSpan={7} style={{ textAlign: 'center', padding: 28, color: 'var(--muted)' }}>
                    {packets.length === 0
                      ? '暂无抓包数据。请选择本机网卡、连接 SSH 远端 tcpdump 或导入 .pcap / .pcapng 文件开始分析。'
                      : '当前显示过滤条件下无匹配数据包。'}
                  </td>
                </tr>
              ) : (
                visibleRows.map((p) => {
                  const isSel = selectedNo === p.no;
                  const exp = expertLabel(p.expert);
                  const rowBg = isSel
                    ? 'color-mix(in srgb, var(--accent) 18%, transparent)'
                    : p.expert === 'rst' || p.expert === 'dns_error'
                      ? 'color-mix(in srgb, var(--err) 9%, transparent)'
                      : p.expert
                        ? 'color-mix(in srgb, var(--warn) 10%, transparent)'
                        : undefined;
                  return (
                    <tr
                      key={p.no}
                      onClick={() => void selectPacket(p.no)}
                      style={{ cursor: 'pointer', background: rowBg }}
                    >
                      <td className="mono">{p.no}</td>
                      <td className="mono" style={{ color: 'var(--muted)' }}>{p.relSec.toFixed(3)}</td>
                      <td className="mono">
                        {p.src}
                        {p.srcPort !== null ? `:${p.srcPort}` : ''}
                      </td>
                      <td className="mono">
                        {p.dst}
                        {p.dstPort !== null ? `:${p.dstPort}` : ''}
                      </td>
                      <td>
                        <Pill tone={protoTone(p.protocol, p.expert)} sq>
                          {p.protocol}
                        </Pill>
                      </td>
                      <td className="mono">{p.length}</td>
                      <td className="mono" style={{ maxWidth: 480, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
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
                      </td>
                    </tr>
                  );
                })
              )}
            </tbody>
          </table>
        </div>
        {filteredPackets.length > MAX_RENDER_ROWS && (
          <div style={{ padding: '6px 12px', fontSize: 11.5, color: 'var(--muted)', borderTop: '1px solid var(--border)' }}>
            为保证界面流畅，列表仅渲染最新 {MAX_RENDER_ROWS} 条（共 {filteredPackets.length} 条匹配）；可使用显示过滤精准定位或导出全部 PCAPNG。
          </div>
        )}
      </div>

      {/* Pane 2 & Pane 3: Protocol Tree + Hex / ASCII Inspector */}
      <div className="grid-2" style={{ gap: 12, alignItems: 'start' }}>
        {/* Pane 2: Protocol Tree */}
        <div className="card" style={{ padding: 12 }}>
          <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 8 }}>
            <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 13 }}>
              <Layers size={14} style={{ color: 'var(--accent)' }} />
              <span>协议分层树 {detail ? `· Frame #${detail.summary.no}` : ''}</span>
            </div>
            {detail?.summary.streamKey && (
              <div className="row" style={{ gap: 6 }}>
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
              </div>
            )}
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
                          : 'var(--bg-elev)',
                        color: 'var(--text)',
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
                                color: 'var(--text)',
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
                background: 'var(--bg-elev)',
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
                              color: hl ? '#fff' : 'var(--text)',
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
                              color: hl ? 'var(--text)' : undefined,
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
                background: 'var(--bg-elev)',
                borderRadius: 8,
                padding: 12,
                fontSize: 12,
                lineHeight: 1.55,
                whiteSpace: 'pre-wrap',
                wordBreak: 'break-all',
              }}
            >
              {followStream.chunks.length === 0 ? (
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

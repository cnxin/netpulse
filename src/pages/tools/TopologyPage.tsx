import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  Activity,
  Copy,
  Download,
  FileCode2,
  GitBranch,
  Image as ImageIcon,
  Layers,
  Maximize2,
  Network,
  Play,
  Plus,
  RefreshCw,
  Search,
  Sparkles,
  Square,
  Terminal,
  Trash2,
  Upload,
  Waypoints,
  ZoomIn,
  ZoomOut,
} from 'lucide-react';
import {
  isTauriNative,
  nativeBridge,
  type NativeDiscoveredDevice,
  type NativeDiscoveredNeighbor,
  type TopologyProgressEvent,
} from '../../services/nativeBridge';
import { Banner, PageHeader, Pill } from '../../components/ui';
import { useApp } from '../../context/AppContext';
import { useTabScope } from '../../context/TabScopeContext';
import { copyText, maskSensitive } from '../../utils/format';
import {
  buildDemoEnterpriseTopology,
  buildTopologyGraph,
  classifyNeighborDevice,
  consumeTopologyHandoff,
  DEMO_LLDP_SAMPLE_TEXT,
  exportTopologyDrawioXml,
  exportTopologyMermaid,
  exportTopologySvg,
  layoutTopologyGraph,
  normalizePortName,
  parseNeighborText,
  type NeighborRecord,
  type SeedNodeMeta,
  type TopologyGraph,
  type TopologyNode,
  type TopoProtocol,
  type TopoRole,
  type TopoVendor,
} from '../../utils/topologyEngine';

const SAVED_TOPO_KEY = 'netpulse.topology.saved.v1';

const ROLE_META: Record<TopoRole, { label: string; color: string; short: string }> = {
  router: { label: '路由器', color: '#8b5cf6', short: 'RTR' },
  firewall: { label: '防火墙', color: '#ef4444', short: 'FW' },
  core: { label: '核心交换', color: '#2563eb', short: 'CORE' },
  aggregation: { label: '汇聚交换', color: '#0ea5e9', short: 'AGG' },
  access: { label: '接入交换', color: '#10b981', short: 'ACC' },
  ap: { label: '无线 AP', color: '#f59e0b', short: 'AP' },
  server: { label: '服务器', color: '#64748b', short: 'SRV' },
  unknown: { label: '网络设备', color: '#64748b', short: 'DEV' },
};

const VENDOR_LABELS: Record<TopoVendor, string> = {
  h3c: 'H3C 华三',
  huawei: 'Huawei 华为',
  cisco: 'Cisco 思科',
  ruijie: 'Ruijie 锐捷',
  juniper: 'Juniper',
  linux: 'Linux',
  unknown: '通用',
};

function downloadTextFile(filename: string, content: string, mime: string): void {
  const blob = new Blob([content], { type: mime });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

function loadSavedTopology(): TopologyGraph {
  try {
    const raw = localStorage.getItem(SAVED_TOPO_KEY);
    if (!raw) return { nodes: [], links: [], updatedAt: '' };
    const parsed = JSON.parse(raw) as TopologyGraph;
    if (Array.isArray(parsed?.nodes) && Array.isArray(parsed?.links)) {
      return parsed;
    }
  } catch {
    // ignore
  }
  return { nodes: [], links: [], updatedAt: '' };
}

function saveTopologyDraft(graph: TopologyGraph): void {
  try {
    localStorage.setItem(SAVED_TOPO_KEY, JSON.stringify(graph));
  } catch {
    // ignore quota
  }
}

function splitSeeds(raw: string): string[] {
  return raw
    .split(/[\s,;]+/)
    .map((s) => s.trim())
    .filter(Boolean);
}

function mapNativeNeighbors(list: NativeDiscoveredNeighbor[]): NeighborRecord[] {
  return list.map((n) => ({
    localDevice: n.localDevice,
    localIp: n.localIp ?? undefined,
    localPort: normalizePortName(n.localPort),
    remoteDevice: n.remoteDevice,
    remotePort: normalizePortName(n.remotePort),
    remoteIp: n.remoteIp ?? undefined,
    remotePlatform: n.remotePlatform ?? undefined,
    remoteChassisId: n.remoteChassisId ?? undefined,
    protocol: (n.protocol as TopoProtocol) || 'SNMP-LLDP',
    vendor: (n.vendor as TopoVendor) || 'unknown',
  }));
}

export const TopologyPage: React.FC = () => {
  const native = isTauriNative();
  const { toast, navigate, privacy, theme } = useApp();
  const tabScope = useTabScope();
  const isActive = tabScope ? tabScope.isActive : true;

  const [graph, setGraph] = useState<TopologyGraph>(() => loadSavedTopology());
  const [sourceMode, setSourceMode] = useState<'paste' | 'snmp' | 'ssh'>('paste');
  const [layoutMode, setLayoutMode] = useState<'hierarchical' | 'radial'>('hierarchical');

  // Paste mode state
  const [pasteLocalDevice, setPasteLocalDevice] = useState('');
  const [pasteLocalIp, setPasteLocalIp] = useState('');
  const [pasteVendor, setPasteVendor] = useState<TopoVendor | 'auto'>('auto');
  const [pasteText, setPasteText] = useState('');
  const [filterEndpoints, setFilterEndpoints] = useState(true);
  const [parseWarnings, setParseWarnings] = useState<string[]>([]);

  // SNMP discovery state (credentials kept strictly in memory)
  const [snmpSeeds, setSnmpSeeds] = useState('10.10.0.11');
  const [snmpVersion, setSnmpVersion] = useState<'v2c' | 'v1' | 'v3'>('v2c');
  const [snmpCommunity, setSnmpCommunity] = useState('public');
  const [snmpPort, setSnmpPort] = useState('161');
  const [snmpV3User, setSnmpV3User] = useState('');
  const [snmpV3SecLevel, setSnmpV3SecLevel] = useState<'noAuthNoPriv' | 'authNoPriv' | 'authPriv'>('authPriv');
  const [snmpV3AuthProto, setSnmpV3AuthProto] = useState<'md5' | 'sha1' | 'sha256'>('sha256');
  const [snmpV3AuthPass, setSnmpV3AuthPass] = useState('');
  const [snmpV3PrivPass, setSnmpV3PrivPass] = useState('');
  const [snmpMaxHops, setSnmpMaxHops] = useState(2);
  const [snmpMaxDevices, setSnmpMaxDevices] = useState(24);

  // SSH / Telnet discovery state (credentials kept strictly in memory)
  const [sshSeeds, setSshSeeds] = useState('10.10.0.11');
  const [sshProto, setSshProto] = useState<'ssh' | 'telnet'>('ssh');
  const [sshPort, setSshPort] = useState('22');
  const [sshVendor, setSshVendor] = useState<TopoVendor | 'auto'>('auto');
  const [sshUser, setSshUser] = useState('admin');
  const [sshPass, setSshPass] = useState('');
  const [sshJumpHost, setSshJumpHost] = useState('');
  const [sshMaxHops, setSshMaxHops] = useState(2);
  const [sshMaxDevices, setSshMaxDevices] = useState(16);

  // Discovery runtime status
  const [discovering, setDiscovering] = useState(false);
  const [progressMsg, setProgressMsg] = useState('');
  const [discoveredLog, setDiscoveredLog] = useState<NativeDiscoveredDevice[]>([]);

  // Interactive canvas state
  const [zoom, setZoom] = useState(1);
  const [pan, setPan] = useState({ x: 0, y: 0 });
  const [showPorts, setShowPorts] = useState(true);
  const [showIps, setShowIps] = useState(true);
  const [searchKw, setSearchKw] = useState('');
  const [selectedNodeId, setSelectedNodeId] = useState<string | null>(null);
  const [showManualAdd, setShowManualAdd] = useState(false);
  const [manualSrc, setManualSrc] = useState('');
  const [manualSrcPort, setManualSrcPort] = useState('GE1/0/1');
  const [manualDst, setManualDst] = useState('');
  const [manualDstPort, setManualDstPort] = useState('GE1/0/48');
  const [manualDstIp, setManualDstIp] = useState('');

  // Dragging refs (node drag or background pan)
  const svgRef = useRef<SVGSVGElement | null>(null);
  const dragRef = useRef<
    | { kind: 'node'; nodeId: string; startX: number; startY: number; origX: number; origY: number }
    | { kind: 'pan'; startX: number; startY: number; origPanX: number; origPanY: number }
    | null
  >(null);
  const importFileRef = useRef<HTMLInputElement | null>(null);

  useEffect(() => {
    saveTopologyDraft(graph);
  }, [graph]);

  // Consume handoffs pushed from TerminalPage (main window OR standalone window!)
  const ingestHandoffIfPresent = useCallback(() => {
    const payload = consumeTopologyHandoff();
    if (!payload) return;
    const records =
      payload.neighbors && payload.neighbors.length > 0
        ? payload.neighbors
        : payload.rawText
          ? parseNeighborText(payload.rawText, {
              localDevice: payload.localDevice,
              localIp: payload.localIp,
              vendorHint: payload.vendor,
            }).neighbors
          : [];
    if (records.length === 0) return;

    const seeds: SeedNodeMeta[] = payload.localDevice
      ? [
          {
            label: payload.localDevice,
            mgmtIp: payload.localIp,
            vendor: payload.vendor,
            discoveredVia: 'seed',
            depth: 0,
          },
        ]
      : [];

    setGraph((prev) => {
      const merged = buildTopologyGraph(records, seeds, prev.nodes.length > 0 ? prev : null);
      return layoutTopologyGraph(merged, layoutMode);
    });
    toast(`已从「${payload.sourceLabel}」自动导入 ${records.length} 条邻居链路并刷新拓扑图`);
  }, [layoutMode, toast]);

  useEffect(() => {
    if (isActive) ingestHandoffIfPresent();
  }, [isActive, ingestHandoffIfPresent]);

  useEffect(() => {
    const onEvent = () => ingestHandoffIfPresent();
    window.addEventListener('netpulse-topology-handoff', onEvent);
    window.addEventListener('storage', onEvent);
    return () => {
      window.removeEventListener('netpulse-topology-handoff', onEvent);
      window.removeEventListener('storage', onEvent);
    };
  }, [ingestHandoffIfPresent]);

  // Compute SVG bounding viewBox so graph is always centered & readable
  const viewBox = useMemo(() => {
    if (graph.nodes.length === 0) return { minX: 0, minY: 0, width: 1080, height: 560 };
    const xs = graph.nodes.map((n) => n.x);
    const ys = graph.nodes.map((n) => n.y);
    const minX = Math.min(...xs) - 160;
    const maxX = Math.max(...xs) + 160;
    const minY = Math.min(...ys) - 110;
    const maxY = Math.max(...ys) + 110;
    return {
      minX,
      minY,
      width: Math.max(960, maxX - minX),
      height: Math.max(520, maxY - minY),
    };
  }, [graph.nodes]);

  const nodeById = useMemo(() => new Map(graph.nodes.map((n) => [n.id, n])), [graph.nodes]);

  const selectedNode: TopologyNode | null = selectedNodeId ? (nodeById.get(selectedNodeId) ?? null) : null;
  const selectedNodeLinks = useMemo(() => {
    if (!selectedNodeId) return [];
    return graph.links.filter((l) => l.source === selectedNodeId || l.target === selectedNodeId);
  }, [graph.links, selectedNodeId]);

  const normalizedKw = searchKw.trim().toLowerCase();
  const matchedNodeIds = useMemo(() => {
    if (!normalizedKw) return null;
    const set = new Set<string>();
    for (const n of graph.nodes) {
      if (
        n.label.toLowerCase().includes(normalizedKw) ||
        (n.mgmtIp || '').toLowerCase().includes(normalizedKw) ||
        (n.platform || '').toLowerCase().includes(normalizedKw)
      ) {
        set.add(n.id);
      }
    }
    for (const l of graph.links) {
      if (
        l.sourcePort.toLowerCase().includes(normalizedKw) ||
        l.targetPort.toLowerCase().includes(normalizedKw)
      ) {
        set.add(l.source);
        set.add(l.target);
      }
    }
    return set;
  }, [graph.nodes, graph.links, normalizedKw]);

  const fitView = () => {
    setZoom(1);
    setPan({ x: 0, y: 0 });
  };

  const applyLayout = (mode: 'hierarchical' | 'radial') => {
    setLayoutMode(mode);
    setGraph((prev) => layoutTopologyGraph(prev, mode));
    fitView();
  };

  const handleParsePaste = (replaceExisting: boolean) => {
    if (!pasteText.trim()) {
      toast('请先粘贴交换机 / 路由器的 LLDP 或 CDP 输出文本');
      return;
    }
    const res = parseNeighborText(pasteText, {
      localDevice: pasteLocalDevice.trim() || undefined,
      localIp: pasteLocalIp.trim() || undefined,
      vendorHint: pasteVendor === 'auto' ? 'unknown' : pasteVendor,
    });
    setParseWarnings(res.warnings);
    if (res.neighbors.length === 0) {
      toast('未识别到标准 LLDP / CDP 邻居记录，请检查文本格式');
      return;
    }
    const kept = filterEndpoints
      ? res.neighbors.filter((r) => classifyNeighborDevice(r).isNetworkDevice)
      : res.neighbors;
    const filteredOut = res.neighbors.length - kept.length;
    if (kept.length === 0) {
      toast(`识别到 ${res.neighbors.length} 条记录但全部被判定为疑似 PC/终端，可取消勾选「自动过滤疑似 PC/终端」后重试`);
      return;
    }
    const seeds: SeedNodeMeta[] = [
      {
        label: pasteLocalDevice.trim() || res.detectedLocalDevice || 'LOCAL-DEVICE',
        mgmtIp: pasteLocalIp.trim() || undefined,
        vendor: res.detectedVendor,
        discoveredVia: 'seed',
        depth: 0,
      },
    ];
    setGraph((prev) => {
      const next = buildTopologyGraph(kept, seeds, replaceExisting ? null : prev);
      return layoutTopologyGraph(next, layoutMode);
    });
    fitView();
    toast(
      filteredOut > 0
        ? `已解析 ${kept.length} 条网络设备链路（自动过滤 ${filteredOut} 条疑似 PC/终端 · ${VENDOR_LABELS[res.detectedVendor]}）`
        : `已解析 ${kept.length} 条邻居链路（识别厂商：${VENDOR_LABELS[res.detectedVendor]}）`,
    );
  };

  const handleLoadDemo = () => {
    setGraph(buildDemoEnterpriseTopology());
    setPasteText(DEMO_LLDP_SAMPLE_TEXT);
    setParseWarnings([]);
    setSelectedNodeId(null);
    fitView();
    toast('已载入 11 台设备企业三层园区演示拓扑（支持拖拽节点与多格式导出）');
  };

  const handleRunSnmpDiscovery = async () => {
    if (!native) {
      toast('SNMP 自动发现仅在客户端中可用，网页版请使用「离线文本粘贴解析」');
      return;
    }
    const seeds = splitSeeds(snmpSeeds);
    if (seeds.length === 0) {
      toast('请至少填写 1 个种子设备 IP');
      return;
    }
    setDiscovering(true);
    setDiscoveredLog([]);
    setProgressMsg(`准备 SNMP ${snmpVersion.toUpperCase()} 拓扑发现（${seeds.length} 个种子，最多 ${snmpMaxHops} 跳）...`);

    try {
      const res = await nativeBridge.topologyDiscoverSnmp(
        {
          seedHosts: seeds,
          port: Number(snmpPort) || 161,
          version: snmpVersion,
          community: snmpVersion === 'v3' ? undefined : snmpCommunity,
          v3Username: snmpVersion === 'v3' ? snmpV3User : undefined,
          v3SecLevel: snmpVersion === 'v3' ? snmpV3SecLevel : undefined,
          v3AuthProto: snmpVersion === 'v3' ? snmpV3AuthProto : undefined,
          v3AuthPassword: snmpVersion === 'v3' ? snmpV3AuthPass : undefined,
          v3PrivProto: snmpVersion === 'v3' ? 'aes128' : undefined,
          v3PrivPassword: snmpVersion === 'v3' ? snmpV3PrivPass : undefined,
          maxHops: snmpMaxHops,
          maxDevices: snmpMaxDevices,
          timeoutMs: 3500,
        },
        (ev: TopologyProgressEvent) => {
          if (ev.event === 'deviceProbing') {
            setProgressMsg(`SNMP 正在采集 ${ev.data.host}（第 ${ev.data.depth + 1} 跳 · 已完成 ${ev.data.scanned} 台）...`);
          } else if (ev.event === 'deviceDone') {
            setDiscoveredLog((prev) => [...prev, ev.data.device]);
            if (ev.data.device.ok) {
              const seedMeta: SeedNodeMeta = {
                label: ev.data.device.sysName || ev.data.device.host,
                mgmtIp: ev.data.device.resolvedIp || ev.data.device.host,
                vendor: (ev.data.device.vendor as TopoVendor) || 'unknown',
                platform: ev.data.device.sysDescr ?? undefined,
                discoveredVia: ev.data.device.depth === 0 ? 'seed' : 'snmp',
                depth: ev.data.device.depth,
              };
              const rawRecs = mapNativeNeighbors(ev.data.neighbors);
              const recs = filterEndpoints
                ? rawRecs.filter((r) => classifyNeighborDevice(r).isNetworkDevice)
                : rawRecs;
              setGraph((prev) => layoutTopologyGraph(buildTopologyGraph(recs, [seedMeta], prev), layoutMode));
            }
          }
        },
      );

      const okCount = res.devices.filter((d) => d.ok).length;
      setProgressMsg(
        `SNMP 发现完成：成功 ${okCount}/${res.devices.length} 台，采集 ${res.neighbors.length} 条邻接记录（${res.elapsedMs} ms）`,
      );
      toast(`SNMP 拓扑发现完成：${okCount} 台设备，${res.neighbors.length} 条邻居记录`);
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      setProgressMsg(`SNMP 发现异常：${msg}`);
      toast(`SNMP 发现失败：${msg}`);
    } finally {
      setDiscovering(false);
    }
  };

  const handleRunSshDiscovery = async () => {
    if (!native) {
      toast('SSH / Telnet 自动采集仅在客户端中可用');
      return;
    }
    const seeds = splitSeeds(sshSeeds);
    if (seeds.length === 0) {
      toast('请至少填写 1 个种子设备 IP');
      return;
    }
    setDiscovering(true);
    setDiscoveredLog([]);
    setProgressMsg(`准备 ${sshProto.toUpperCase()} 批量邻居采集（${seeds.length} 个种子，最多 ${sshMaxHops} 跳）...`);

    let totalParsed = 0;
    try {
      const res = await nativeBridge.topologyDiscoverSsh(
        {
          seedHosts: seeds,
          protocol: sshProto,
          port: Number(sshPort) || (sshProto === 'ssh' ? 22 : 23),
          vendor: sshVendor,
          username: sshUser.trim() || undefined,
          password: sshPass || undefined,
          jumpHost: sshJumpHost.trim() || undefined,
          maxHops: sshMaxHops,
          maxDevices: sshMaxDevices,
        },
        (ev: TopologyProgressEvent) => {
          if (ev.event === 'deviceProbing') {
            setProgressMsg(`${sshProto.toUpperCase()} 正在采集 ${ev.data.host}（第 ${ev.data.depth + 1} 跳）...`);
          } else if (ev.event === 'deviceDone') {
            const dev = ev.data.device;
            let parsedCount = 0;
            if (dev.ok && dev.rawOutput) {
              const parsed = parseNeighborText(dev.rawOutput, {
                localDevice: undefined,
                localIp: dev.resolvedIp || dev.host,
                vendorHint: sshVendor === 'auto' ? 'unknown' : sshVendor,
              });
              const keptRecs = filterEndpoints
                ? parsed.neighbors.filter((r) => classifyNeighborDevice(r).isNetworkDevice)
                : parsed.neighbors;
              parsedCount = keptRecs.length;
              totalParsed += parsedCount;
              const localName = parsed.detectedLocalDevice || dev.sysName || dev.host;
              const seedMeta: SeedNodeMeta = {
                label: localName,
                mgmtIp: dev.resolvedIp || dev.host,
                vendor: parsed.detectedVendor,
                discoveredVia: dev.depth === 0 ? 'seed' : 'lldp',
                depth: dev.depth,
              };
              setGraph((prev) =>
                layoutTopologyGraph(buildTopologyGraph(keptRecs, [seedMeta], prev), layoutMode),
              );
            }
            setDiscoveredLog((prev) => [...prev, { ...dev, neighborCount: parsedCount }]);
          }
        },
      );
      const okCount = res.devices.filter((d) => d.ok).length;
      setProgressMsg(
        `${sshProto.toUpperCase()} 采集完成：成功 ${okCount}/${res.devices.length} 台，解析 ${totalParsed} 条邻居（${res.elapsedMs} ms）`,
      );
      toast(`SSH/Telnet 拓扑发现完成：${okCount} 台设备，${totalParsed} 条邻居`);
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      setProgressMsg(`采集异常：${msg}`);
      toast(`采集失败：${msg}`);
    } finally {
      setDiscovering(false);
    }
  };

  const handleManualAddLink = () => {
    const a = manualSrc.trim();
    const b = manualDst.trim();
    if (!a || !b) {
      toast('请填写本端设备名与对端设备名');
      return;
    }
    const rec: NeighborRecord = {
      localDevice: a,
      localPort: normalizePortName(manualSrcPort || 'GE0/0/1'),
      remoteDevice: b,
      remotePort: normalizePortName(manualDstPort || 'GE0/0/1'),
      remoteIp: manualDstIp.trim() || undefined,
      protocol: 'MANUAL',
    };
    setGraph((prev) => layoutTopologyGraph(buildTopologyGraph([rec], [], prev), layoutMode));
    setManualDst('');
    setManualDstIp('');
    toast(`已添加手工链路：${a} ↔ ${b}`);
  };

  const handleDeleteNode = (id: string) => {
    setGraph((prev) => ({
      ...prev,
      nodes: prev.nodes.filter((n) => n.id !== id),
      links: prev.links.filter((l) => l.source !== id && l.target !== id),
    }));
    if (selectedNodeId === id) setSelectedNodeId(null);
    toast('已移除节点及相关连线');
  };

  const handleUpdateNodeRole = (id: string, role: TopoRole) => {
    setGraph((prev) => ({
      ...prev,
      nodes: prev.nodes.map((n) => (n.id === id ? { ...n, role } : n)),
    }));
  };

  const handleExportSvg = () => {
    const svg = exportTopologySvg(graph, { dark: theme === 'dark', showPorts, showIps, privacy });
    downloadTextFile(`netpulse-topology-${Date.now()}.svg`, svg, 'image/svg+xml;charset=utf-8');
    toast('已导出矢量 SVG 拓扑图');
  };

  const handleExportPng = () => {
    const svg = exportTopologySvg(graph, { dark: theme === 'dark', showPorts, showIps, privacy });
    const img = new Image();
    const blob = new Blob([svg], { type: 'image/svg+xml;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    img.onload = () => {
      try {
        const scale = 2;
        const canvas = document.createElement('canvas');
        canvas.width = img.width * scale;
        canvas.height = img.height * scale;
        const ctx = canvas.getContext('2d');
        if (!ctx) return;
        ctx.scale(scale, scale);
        ctx.drawImage(img, 0, 0);
        const pngUrl = canvas.toDataURL('image/png');
        const a = document.createElement('a');
        a.href = pngUrl;
        a.download = `netpulse-topology-${Date.now()}.png`;
        a.click();
        toast('已导出 2x 高清 PNG 拓扑图');
      } finally {
        URL.revokeObjectURL(url);
      }
    };
    img.onerror = () => {
      URL.revokeObjectURL(url);
      toast('PNG 渲染失败，请改用 SVG 导出');
    };
    img.src = url;
  };

  const handleExportDrawio = () => {
    const xml = exportTopologyDrawioXml(graph, privacy);
    downloadTextFile(`netpulse-topology-${Date.now()}.drawio`, xml, 'application/xml;charset=utf-8');
    toast('已导出 Draw.io (.drawio) 文件，可直接拖入 diagrams.net 编辑');
  };

  const handleCopyMermaid = async () => {
    const mm = exportTopologyMermaid(graph, privacy);
    if (await copyText(mm)) toast('已复制 Mermaid 拓扑代码（可粘贴至 Markdown / 飞书文档）');
  };

  const handleExportJson = () => {
    downloadTextFile(
      `netpulse-topology-${Date.now()}.json`,
      JSON.stringify(graph, null, 2),
      'application/json;charset=utf-8',
    );
    toast('已导出拓扑 JSON 快照');
  };

  const handleImportJson = async (file: File) => {
    try {
      const txt = await file.text();
      const parsed = JSON.parse(txt) as TopologyGraph;
      if (!Array.isArray(parsed?.nodes) || !Array.isArray(parsed?.links)) {
        toast('无效的拓扑 JSON 文件');
        return;
      }
      setGraph(parsed);
      setSelectedNodeId(null);
      fitView();
      toast(`已导入拓扑快照（${parsed.nodes.length} 台设备，${parsed.links.length} 条链路）`);
    } catch {
      toast('读取 JSON 快照失败');
    }
  };

  // Pointer drag handlers for nodes & canvas panning
  const toSvgDelta = (dxPx: number, dyPx: number): { dx: number; dy: number } => {
    const svg = svgRef.current;
    if (!svg) return { dx: dxPx / zoom, dy: dyPx / zoom };
    const rect = svg.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0) return { dx: dxPx / zoom, dy: dyPx / zoom };
    const scaleX = viewBox.width / zoom / rect.width;
    const scaleY = viewBox.height / zoom / rect.height;
    return { dx: dxPx * scaleX, dy: dyPx * scaleY };
  };

  const onCanvasPointerMove = (e: React.PointerEvent<SVGSVGElement>) => {
    const d = dragRef.current;
    if (!d) return;
    const delta = toSvgDelta(e.clientX - d.startX, e.clientY - d.startY);
    if (d.kind === 'node') {
      const nextX = Math.round(d.origX + delta.dx);
      const nextY = Math.round(d.origY + delta.dy);
      setGraph((prev) => ({
        ...prev,
        nodes: prev.nodes.map((n) => (n.id === d.nodeId ? { ...n, x: nextX, y: nextY } : n)),
      }));
    } else {
      setPan({ x: d.origPanX - delta.dx, y: d.origPanY - delta.dy });
    }
  };

  const onCanvasPointerUp = () => {
    dragRef.current = null;
  };

  const activeViewBoxStr = `${Math.round(viewBox.minX + pan.x)} ${Math.round(viewBox.minY + pan.y)} ${Math.round(viewBox.width / zoom)} ${Math.round(viewBox.height / zoom)}`;
  const isDark = theme === 'dark';

  return (
    <div className="stack">
      <PageHeader
        title="网络拓扑发现（LLDP / CDP / SNMP）"
        subtitle="支持终端一键导入、多厂商 CLI 离线粘贴、SNMP 与 SSH/Telnet 多跳自动发现，支持自由拖拽与 SVG/PNG/Mermaid/Draw.io 导出"
        back
        badge={<Pill tone={native ? 'ok' : 'accent'}>{native ? '离线 + 原生发现' : '离线文本解析'}</Pill>}
        actions={
          <div className="row-wrap" style={{ gap: 6 }}>
            <button type="button" className="btn btn-sm" onClick={handleLoadDemo}>
              <Sparkles size={13} /> 载入演示拓扑
            </button>
            <button
              type="button"
              className="btn btn-sm"
              onClick={() => importFileRef.current?.click()}
            >
              <Upload size={13} /> 导入快照
            </button>
            <input
              ref={importFileRef}
              type="file"
              accept=".json"
              style={{ display: 'none' }}
              onChange={(e) => {
                const f = e.target.files?.[0];
                if (f) void handleImportJson(f);
                e.target.value = '';
              }}
            />
            {graph.nodes.length > 0 && (
              <button
                type="button"
                className="btn btn-danger btn-sm"
                onClick={() => {
                  setGraph({ nodes: [], links: [], updatedAt: '' });
                  setSelectedNodeId(null);
                  toast('已清空画布');
                }}
              >
                <Trash2 size={13} /> 清空画布
              </button>
            )}
          </div>
        }
      />

      {/* Data Source & Collector Card */}
      <div className="card">
        <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', marginBottom: 12, gap: 8 }}>
          <div className="seg seg-3">
            <button
              type="button"
              className={`seg-btn${sourceMode === 'paste' ? ' active' : ''}`}
              onClick={() => setSourceMode('paste')}
            >
              <FileCode2 size={13} /> 离线文本粘贴
            </button>
            <button
              type="button"
              className={`seg-btn${sourceMode === 'snmp' ? ' active' : ''}`}
              onClick={() => setSourceMode('snmp')}
            >
              <Network size={13} /> SNMP 自动发现
            </button>
            <button
              type="button"
              className={`seg-btn${sourceMode === 'ssh' ? ' active' : ''}`}
              onClick={() => setSourceMode('ssh')}
            >
              <Terminal size={13} /> SSH / Telnet 采集
            </button>
          </div>

          <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
            <label
              className="row"
              style={{ gap: 5, fontSize: 12, color: 'var(--ink-2)', cursor: 'pointer', userSelect: 'none' }}
              title="自动跳过无系统名/裸 MAC 端口/PC 主机名等接入终端，仅保留交换机、路由器、防火墙、AP 等网络设备"
            >
              <input
                type="checkbox"
                checked={filterEndpoints}
                onChange={(e) => setFilterEndpoints(e.target.checked)}
              />
              <span>自动过滤疑似 PC/终端</span>
            </label>
            <Pill tone="accent" sq>设备 {graph.nodes.length}</Pill>
            <Pill tone="ok" sq>链路 {graph.links.length}</Pill>
            {native && (
              <button
                type="button"
                className="btn btn-sm"
                onClick={() => navigate('/tools/terminal')}
                title="打开运维终端并点击「获取邻居」一键回传至本页"
              >
                <Terminal size={12} /> 去终端抓邻居
              </button>
            )}
          </div>
        </div>

        {sourceMode === 'paste' && (
          <div className="stack" style={{ gap: 10 }}>
            <div className="grid-3" style={{ gap: 8 }}>
              <div>
                <label className="field-label">本端设备名（留空则自动识别提示符）</label>
                <input
                  className="input mono"
                  value={pasteLocalDevice}
                  onChange={(e) => setPasteLocalDevice(e.target.value)}
                  placeholder="如 SW-CORE-01（支持自动读 <SW-CORE-01>）"
                />
              </div>
              <div>
                <label className="field-label">本端管理 IP（可选）</label>
                <input
                  className="input mono"
                  value={pasteLocalIp}
                  onChange={(e) => setPasteLocalIp(e.target.value)}
                  placeholder="10.10.0.11"
                />
              </div>
              <div>
                <label className="field-label">厂商格式</label>
                <select
                  className="select"
                  value={pasteVendor}
                  onChange={(e) => setPasteVendor(e.target.value as TopoVendor | 'auto')}
                >
                  <option value="auto">自动识别（华三 / 华为 / 思科 / 锐捷 / Juniper / Linux）</option>
                  <option value="h3c">华三 H3C (list / verbose)</option>
                  <option value="huawei">华为 Huawei (brief / detail)</option>
                  <option value="cisco">思科 Cisco (CDP / LLDP)</option>
                  <option value="ruijie">锐捷 Ruijie (LLDP)</option>
                  <option value="juniper">Juniper Junos (LLDP)</option>
                  <option value="linux">Linux (lldpctl)</option>
                </select>
              </div>
            </div>

            <div>
              <label className="field-label">
                粘贴邻居命令回显（支持多次逐台粘贴自动拼接成全网拓扑，双端互报自动去重合并）
              </label>
              <textarea
                className="textarea mono"
                rows={6}
                value={pasteText}
                onChange={(e) => setPasteText(e.target.value)}
                placeholder={'粘贴 display lldp neighbor-information list / display lldp neighbor brief / show cdp neighbors detail 等输出...'}
              />
            </div>

            {parseWarnings.length > 0 && <Banner tone="warn">{parseWarnings.join(' ')}</Banner>}

            <div className="row-wrap" style={{ gap: 6, justifyContent: 'space-between', alignItems: 'center' }}>
              <div className="row-wrap" style={{ gap: 6 }}>
                <button
                  type="button"
                  className="btn btn-primary btn-sm"
                  onClick={() => handleParsePaste(false)}
                >
                  <Plus size={13} /> 解析并追加到拓扑
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => handleParsePaste(true)}
                >
                  <RefreshCw size={13} /> 覆盖生成拓扑
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => setPasteText(DEMO_LLDP_SAMPLE_TEXT)}
                >
                  填入示例回显
                </button>
              </div>
              <button
                type="button"
                className="btn btn-sm"
                onClick={() => setShowManualAdd((v) => !v)}
              >
                <GitBranch size={13} /> {showManualAdd ? '收起手工补录' : '手工补录一条链路'}
              </button>
            </div>
          </div>
        )}

        {sourceMode === 'snmp' && (
          <div className="stack" style={{ gap: 10 }}>
            {!native && (
              <Banner tone="warn">
                浏览器沙盒无法发送原生 UDP 161 SNMP 报文，请在 NetPulse 桌面或移动端客户端使用 SNMP 自动发现。
              </Banner>
            )}
            <div className="grid-4" style={{ gap: 8 }}>
              <div style={{ gridColumn: 'span 2' }}>
                <label className="field-label">种子设备 IP（支持逗号或换行分隔多台核心设备）</label>
                <input
                  className="input mono"
                  value={snmpSeeds}
                  onChange={(e) => setSnmpSeeds(e.target.value)}
                  placeholder="10.10.0.11, 10.10.0.12"
                />
              </div>
              <div>
                <label className="field-label">SNMP 版本 & 端口</label>
                <div className="row" style={{ gap: 6 }}>
                  <select
                    className="select"
                    style={{ flex: 1 }}
                    value={snmpVersion}
                    onChange={(e) => setSnmpVersion(e.target.value as 'v2c' | 'v1' | 'v3')}
                  >
                    <option value="v2c">SNMPv2c</option>
                    <option value="v1">SNMPv1</option>
                    <option value="v3">SNMPv3 USM</option>
                  </select>
                  <input
                    className="input mono"
                    style={{ width: 68 }}
                    value={snmpPort}
                    onChange={(e) => setSnmpPort(e.target.value)}
                    placeholder="161"
                  />
                </div>
              </div>
              <div>
                <label className="field-label">发现跳数 / 上限设备数</label>
                <div className="row" style={{ gap: 6 }}>
                  <select
                    className="select"
                    style={{ flex: 1 }}
                    value={snmpMaxHops}
                    onChange={(e) => setSnmpMaxHops(Number(e.target.value))}
                  >
                    <option value={1}>1 跳（仅种子直连）</option>
                    <option value={2}>2 跳（核心→汇聚）</option>
                    <option value={3}>3 跳（全园区递归）</option>
                  </select>
                  <input
                    type="number"
                    className="input mono"
                    style={{ width: 68 }}
                    min={1}
                    max={60}
                    value={snmpMaxDevices}
                    onChange={(e) => setSnmpMaxDevices(Math.min(60, Math.max(1, Number(e.target.value) || 24)))}
                  />
                </div>
              </div>
            </div>

            {snmpVersion !== 'v3' ? (
              <div className="grid-3" style={{ gap: 8 }}>
                <div>
                  <label className="field-label">只读团体字 Community（仅存当前内存）</label>
                  <input
                    type="password"
                    className="input mono"
                    value={snmpCommunity}
                    onChange={(e) => setSnmpCommunity(e.target.value)}
                    placeholder="public"
                  />
                </div>
                <div style={{ gridColumn: 'span 2', display: 'flex', alignItems: 'flex-end', gap: 6 }}>
                  <button
                    type="button"
                    className="btn btn-primary btn-sm"
                    disabled={!native || discovering}
                    onClick={() => void handleRunSnmpDiscovery()}
                  >
                    <Play size={13} /> {discovering ? '正在 SNMP 发现...' : '开始 SNMP 拓扑发现'}
                  </button>
                  {discovering && (
                    <button
                      type="button"
                      className="btn btn-danger btn-sm"
                      onClick={() => void nativeBridge.topologyCancel()}
                    >
                      <Square size={12} /> 停止
                    </button>
                  )}
                </div>
              </div>
            ) : (
              <div className="stack" style={{ gap: 8 }}>
                <div className="grid-4" style={{ gap: 8 }}>
                  <div>
                    <label className="field-label">USM 用户名</label>
                    <input className="input mono" value={snmpV3User} onChange={(e) => setSnmpV3User(e.target.value)} />
                  </div>
                  <div>
                    <label className="field-label">安全级别</label>
                    <select
                      className="select"
                      value={snmpV3SecLevel}
                      onChange={(e) => setSnmpV3SecLevel(e.target.value as 'noAuthNoPriv' | 'authNoPriv' | 'authPriv')}
                    >
                      <option value="authPriv">authPriv (认证+加密)</option>
                      <option value="authNoPriv">authNoPriv (仅认证)</option>
                      <option value="noAuthNoPriv">noAuthNoPriv</option>
                    </select>
                  </div>
                  <div>
                    <label className="field-label">认证算法 / 认证口令</label>
                    <div className="row" style={{ gap: 6 }}>
                      <select
                        className="select"
                        style={{ width: 92 }}
                        value={snmpV3AuthProto}
                        onChange={(e) => setSnmpV3AuthProto(e.target.value as 'md5' | 'sha1' | 'sha256')}
                      >
                        <option value="sha256">SHA-256</option>
                        <option value="sha1">SHA-1</option>
                        <option value="md5">MD5</option>
                      </select>
                      <input
                        type="password"
                        className="input mono"
                        style={{ flex: 1 }}
                        value={snmpV3AuthPass}
                        onChange={(e) => setSnmpV3AuthPass(e.target.value)}
                        placeholder="Auth Pass"
                      />
                    </div>
                  </div>
                  <div>
                    <label className="field-label">AES-128 加密口令</label>
                    <input
                      type="password"
                      className="input mono"
                      value={snmpV3PrivPass}
                      onChange={(e) => setSnmpV3PrivPass(e.target.value)}
                      placeholder="Priv Pass"
                    />
                  </div>
                </div>
                <div className="row-wrap" style={{ gap: 6 }}>
                  <button
                    type="button"
                    className="btn btn-primary btn-sm"
                    disabled={!native || discovering}
                    onClick={() => void handleRunSnmpDiscovery()}
                  >
                    <Play size={13} /> {discovering ? '正在 SNMPv3 发现...' : '开始 SNMPv3 拓扑发现'}
                  </button>
                  {discovering && (
                    <button
                      type="button"
                      className="btn btn-danger btn-sm"
                      onClick={() => void nativeBridge.topologyCancel()}
                    >
                      <Square size={12} /> 停止
                    </button>
                  )}
                </div>
              </div>
            )}
          </div>
        )}

        {sourceMode === 'ssh' && (
          <div className="stack" style={{ gap: 10 }}>
            {!native && (
              <Banner tone="warn">
                SSH / Telnet 自动拓扑采集仅在 NetPulse 客户端中可用，网页版请切换到「离线文本粘贴」。
              </Banner>
            )}
            <div className="grid-4" style={{ gap: 8 }}>
              <div style={{ gridColumn: 'span 2' }}>
                <label className="field-label">种子设备 IP（支持逗号分隔多台）</label>
                <input
                  className="input mono"
                  value={sshSeeds}
                  onChange={(e) => setSshSeeds(e.target.value)}
                  placeholder="10.10.0.11, 10.10.0.12"
                />
              </div>
              <div>
                <label className="field-label">协议 & 端口</label>
                <div className="row" style={{ gap: 6 }}>
                  <select
                    className="select"
                    style={{ flex: 1 }}
                    value={sshProto}
                    onChange={(e) => {
                      const p = e.target.value as 'ssh' | 'telnet';
                      setSshProto(p);
                      setSshPort(p === 'ssh' ? '22' : '23');
                    }}
                  >
                    <option value="ssh">SSH</option>
                    <option value="telnet">Telnet</option>
                  </select>
                  <input
                    className="input mono"
                    style={{ width: 68 }}
                    value={sshPort}
                    onChange={(e) => setSshPort(e.target.value)}
                  />
                </div>
              </div>
              <div>
                <label className="field-label">设备厂商</label>
                <select
                  className="select"
                  value={sshVendor}
                  onChange={(e) => setSshVendor(e.target.value as TopoVendor | 'auto')}
                >
                  <option value="auto">自动探测</option>
                  <option value="h3c">华三 H3C</option>
                  <option value="huawei">华为 Huawei</option>
                  <option value="cisco">思科 Cisco</option>
                  <option value="ruijie">锐捷 Ruijie</option>
                  <option value="juniper">Juniper</option>
                  <option value="linux">Linux</option>
                </select>
              </div>
            </div>

            <div className="grid-4" style={{ gap: 8 }}>
              <div>
                <label className="field-label">用户名</label>
                <input className="input mono" value={sshUser} onChange={(e) => setSshUser(e.target.value)} />
              </div>
              <div>
                <label className="field-label">密码（仅存内存，绝不落盘）</label>
                <input
                  type="password"
                  className="input mono"
                  value={sshPass}
                  onChange={(e) => setSshPass(e.target.value)}
                />
              </div>
              <div>
                <label className="field-label">SSH 跳板机（可选）</label>
                <input
                  className="input mono"
                  value={sshJumpHost}
                  onChange={(e) => setSshJumpHost(e.target.value)}
                  placeholder="bastion.corp.local"
                />
              </div>
              <div>
                <label className="field-label">递归跳数 / 上限</label>
                <div className="row" style={{ gap: 6 }}>
                  <select
                    className="select"
                    style={{ flex: 1 }}
                    value={sshMaxHops}
                    onChange={(e) => setSshMaxHops(Number(e.target.value))}
                  >
                    <option value={1}>1 跳</option>
                    <option value={2}>2 跳</option>
                    <option value={3}>3 跳</option>
                  </select>
                  <input
                    type="number"
                    className="input mono"
                    style={{ width: 64 }}
                    min={1}
                    max={40}
                    value={sshMaxDevices}
                    onChange={(e) => setSshMaxDevices(Math.min(40, Math.max(1, Number(e.target.value) || 16)))}
                  />
                </div>
              </div>
            </div>

            <div className="row-wrap" style={{ gap: 6 }}>
              <button
                type="button"
                className="btn btn-primary btn-sm"
                disabled={!native || discovering}
                onClick={() => void handleRunSshDiscovery()}
              >
                <Play size={13} /> {discovering ? '正在采集邻居...' : `开始 ${sshProto.toUpperCase()} 拓扑采集`}
              </button>
              {discovering && (
                <button
                  type="button"
                  className="btn btn-danger btn-sm"
                  onClick={() => void nativeBridge.topologyCancel()}
                >
                  <Square size={12} /> 停止
                </button>
              )}
            </div>
          </div>
        )}

        {showManualAdd && (
          <div
            style={{
              marginTop: 12,
              paddingTop: 12,
              borderTop: '1px dashed var(--border)',
            }}
          >
            <div className="grid-4" style={{ gap: 8 }}>
              <div>
                <label className="field-label">本端设备名</label>
                <input
                  className="input mono"
                  value={manualSrc}
                  onChange={(e) => setManualSrc(e.target.value)}
                  placeholder="SW-CORE-01"
                />
              </div>
              <div>
                <label className="field-label">本端端口 ↔ 对端端口</label>
                <div className="row" style={{ gap: 6 }}>
                  <input
                    className="input mono"
                    style={{ flex: 1 }}
                    value={manualSrcPort}
                    onChange={(e) => setManualSrcPort(e.target.value)}
                    placeholder="XGE1/0/1"
                  />
                  <input
                    className="input mono"
                    style={{ flex: 1 }}
                    value={manualDstPort}
                    onChange={(e) => setManualDstPort(e.target.value)}
                    placeholder="XGE0/0/1"
                  />
                </div>
              </div>
              <div>
                <label className="field-label">对端设备名 & 管理 IP</label>
                <div className="row" style={{ gap: 6 }}>
                  <input
                    className="input mono"
                    style={{ flex: 1 }}
                    value={manualDst}
                    onChange={(e) => setManualDst(e.target.value)}
                    placeholder="SW-AGG-01"
                  />
                  <input
                    className="input mono"
                    style={{ flex: 1 }}
                    value={manualDstIp}
                    onChange={(e) => setManualDstIp(e.target.value)}
                    placeholder="10.10.1.1"
                  />
                </div>
              </div>
              <div style={{ display: 'flex', alignItems: 'flex-end' }}>
                <button type="button" className="btn btn-primary btn-sm" onClick={handleManualAddLink}>
                  <Plus size={13} /> 添加到拓扑
                </button>
              </div>
            </div>
          </div>
        )}

        {(progressMsg || discoveredLog.length > 0) && (
          <div style={{ marginTop: 10, paddingTop: 10, borderTop: '1px solid var(--border)' }}>
            {progressMsg && (
              <div style={{ fontSize: 12.5, color: 'var(--ink-2)', marginBottom: discoveredLog.length ? 6 : 0 }}>
                {progressMsg}
              </div>
            )}
            {discoveredLog.length > 0 && (
              <div className="row-wrap" style={{ gap: 6 }}>
                {discoveredLog.map((d, i) => (
                  <Pill key={`${d.host}-${i}`} tone={d.ok ? 'ok' : 'err'} sq mono title={d.error || d.sysDescr || ''}>
                    {d.sysName || d.host} {d.ok ? `(${d.neighborCount} 邻居)` : '失败'}
                  </Pill>
                ))}
              </div>
            )}
          </div>
        )}
      </div>

      {/* Interactive SVG Topology Canvas */}
      <div className="card card-tight" style={{ padding: 12 }}>
        <div
          className="row-wrap"
          style={{
            justifyContent: 'space-between',
            alignItems: 'center',
            gap: 8,
            marginBottom: 10,
            paddingBottom: 8,
            borderBottom: '1px solid var(--border)',
          }}
        >
          <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
            <div className="seg">
              <button
                type="button"
                className={`seg-btn${layoutMode === 'hierarchical' ? ' active' : ''}`}
                style={{ padding: '4px 9px', fontSize: 12 }}
                onClick={() => applyLayout('hierarchical')}
              >
                <Layers size={12} /> 分层架构
              </button>
              <button
                type="button"
                className={`seg-btn${layoutMode === 'radial' ? ' active' : ''}`}
                style={{ padding: '4px 9px', fontSize: 12 }}
                onClick={() => applyLayout('radial')}
              >
                <Waypoints size={12} /> 环形分布
              </button>
            </div>

            <button
              type="button"
              className={`btn btn-sm${showPorts ? ' btn-primary' : ''}`}
              onClick={() => setShowPorts((v) => !v)}
            >
              端口标注
            </button>
            <button
              type="button"
              className={`btn btn-sm${showIps ? ' btn-primary' : ''}`}
              onClick={() => setShowIps((v) => !v)}
            >
              管理 IP
            </button>

            <div className="row" style={{ gap: 4 }}>
              <button
                type="button"
                className="btn btn-sm"
                aria-label="缩小画布"
                onClick={() => setZoom((z) => Math.max(0.45, Number((z - 0.15).toFixed(2))))}
              >
                <ZoomOut size={13} />
              </button>
              <button type="button" className="btn btn-sm mono" onClick={fitView} title="重置缩放和平移">
                {Math.round(zoom * 100)}%
              </button>
              <button
                type="button"
                className="btn btn-sm"
                aria-label="放大画布"
                onClick={() => setZoom((z) => Math.min(2.4, Number((z + 0.15).toFixed(2))))}
              >
                <ZoomIn size={13} />
              </button>
              <button type="button" className="btn btn-sm" onClick={fitView} title="适应窗口">
                <Maximize2 size={13} />
              </button>
            </div>
          </div>

          <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
            <div style={{ position: 'relative', width: 170 }}>
              <Search
                size={13}
                style={{ position: 'absolute', left: 9, top: '50%', transform: 'translateY(-50%)', color: 'var(--muted)' }}
              />
              <input
                className="input input-sm"
                style={{ paddingLeft: 28, height: 30 }}
                value={searchKw}
                onChange={(e) => setSearchKw(e.target.value)}
                placeholder="高亮设备 / IP / 端口..."
              />
            </div>
            <button type="button" className="btn btn-sm" disabled={graph.nodes.length === 0} onClick={handleExportSvg}>
              <Download size={12} /> SVG
            </button>
            <button type="button" className="btn btn-sm" disabled={graph.nodes.length === 0} onClick={handleExportPng}>
              <ImageIcon size={12} /> PNG
            </button>
            <button type="button" className="btn btn-sm" disabled={graph.nodes.length === 0} onClick={handleExportDrawio}>
              <Download size={12} /> Draw.io
            </button>
            <button type="button" className="btn btn-sm" disabled={graph.nodes.length === 0} onClick={() => void handleCopyMermaid()}>
              <Copy size={12} /> Mermaid
            </button>
            <button type="button" className="btn btn-sm" disabled={graph.nodes.length === 0} onClick={handleExportJson}>
              JSON
            </button>
          </div>
        </div>

        {graph.nodes.length === 0 ? (
          <div
            style={{
              height: 340,
              display: 'flex',
              flexDirection: 'column',
              alignItems: 'center',
              justifyContent: 'center',
              gap: 12,
              borderRadius: 10,
              border: '1px dashed var(--border)',
              background: 'var(--surface-2)',
              padding: 20,
              textAlign: 'center',
            }}
          >
            <Waypoints size={34} style={{ color: 'var(--accent)', opacity: 0.85 }} />
            <div style={{ fontWeight: 700, fontSize: 15 }}>尚未生成网络拓扑图</div>
            <div style={{ fontSize: 12.5, color: 'var(--muted)', maxWidth: 520 }}>
              可在上方粘贴各厂商 <code className="mono">display lldp</code> / <code className="mono">show cdp</code> 回显、
              使用 SNMP / SSH 自动多跳发现，或在「运维终端」连上设备后点击「获取邻居 → 送入拓扑图」。
            </div>
            <div className="row-wrap" style={{ gap: 8, justifyContent: 'center' }}>
              <button type="button" className="btn btn-primary btn-sm" onClick={handleLoadDemo}>
                <Sparkles size={13} /> 载入 11 节点企业园区演示拓扑
              </button>
              {native && (
                <button type="button" className="btn btn-sm" onClick={() => navigate('/tools/terminal')}>
                  <Terminal size={13} /> 前往运维终端抓取邻居
                </button>
              )}
            </div>
          </div>
        ) : (
          <div style={{ position: 'relative' }}>
            <svg
              ref={svgRef}
              viewBox={activeViewBoxStr}
              style={{
                width: '100%',
                height: 520,
                display: 'block',
                borderRadius: 10,
                background: isDark ? '#0b1220' : '#f8fafc',
                border: '1px solid var(--border)',
                cursor: dragRef.current?.kind === 'pan' ? 'grabbing' : 'grab',
                userSelect: 'none',
                touchAction: 'none',
              }}
              onWheel={(e) => {
                if (e.ctrlKey || e.metaKey) {
                  e.preventDefault();
                  setZoom((z) => Math.min(2.4, Math.max(0.45, Number((z + (e.deltaY < 0 ? 0.12 : -0.12)).toFixed(2)))));
                }
              }}
              onPointerDown={(e) => {
                if ((e.target as Element).closest('[data-topo-node]')) return;
                setSelectedNodeId(null);
                dragRef.current = {
                  kind: 'pan',
                  startX: e.clientX,
                  startY: e.clientY,
                  origPanX: pan.x,
                  origPanY: pan.y,
                };
              }}
              onPointerMove={onCanvasPointerMove}
              onPointerUp={onCanvasPointerUp}
              onPointerLeave={onCanvasPointerUp}
            >
              <defs>
                <pattern id="topo-grid" width="32" height="32" patternUnits="userSpaceOnUse">
                  <circle cx="1" cy="1" r="1" fill={isDark ? 'rgba(148,163,184,0.16)' : 'rgba(100,116,139,0.16)'} />
                </pattern>
              </defs>
              <rect
                x={viewBox.minX - 2000}
                y={viewBox.minY - 2000}
                width={viewBox.width + 4000}
                height={viewBox.height + 4000}
                fill="url(#topo-grid)"
              />

              {/* Links */}
              {graph.links.map((l) => {
                const a = nodeById.get(l.source);
                const b = nodeById.get(l.target);
                if (!a || !b) return null;
                const dx = b.x - a.x;
                const dy = b.y - a.y;
                const dist = Math.hypot(dx, dy) || 1;
                const offset = l.parallelTotal > 1 ? (l.parallelIndex - (l.parallelTotal - 1) / 2) * 36 : 0;
                const cx = (a.x + b.x) / 2 + (-dy / dist) * offset;
                const cy = (a.y + b.y) / 2 + (dx / dist) * offset;
                const lx = (a.x + 2 * cx + b.x) / 4;
                const ly = (a.y + 2 * cy + b.y) / 4;

                const isHighlighted =
                  selectedNodeId
                    ? l.source === selectedNodeId || l.target === selectedNodeId
                    : matchedNodeIds
                      ? matchedNodeIds.has(l.source) && matchedNodeIds.has(l.target)
                      : true;

                const stroke =
                  l.speedHint === '100G' || l.speedHint === '40G'
                    ? '#8b5cf6'
                    : l.speedHint === '10G' || l.speedHint === '25G'
                      ? '#2563eb'
                      : l.speedHint === '100M'
                        ? '#f59e0b'
                        : isDark
                          ? '#64748b'
                          : '#94a3b8';
                const sw =
                  l.speedHint === '100G' || l.speedHint === '40G'
                    ? 3.2
                    : l.speedHint === '10G' || l.speedHint === '25G'
                      ? 2.4
                      : 1.8;
                const portText = `${l.sourcePort} ↔ ${l.targetPort}`;
                const pillW = Math.max(60, portText.length * 6.1 + 12);

                return (
                  <g key={l.id} opacity={isHighlighted ? 1 : 0.22}>
                    <path
                      d={`M ${a.x} ${a.y} Q ${cx} ${cy} ${b.x} ${b.y}`}
                      fill="none"
                      stroke={stroke}
                      strokeWidth={sw}
                      strokeDasharray={l.isAggregate ? '7 3' : undefined}
                    />
                    {showPorts && (
                      <g>
                        <rect
                          x={lx - pillW / 2}
                          y={ly - 9}
                          width={pillW}
                          height={18}
                          rx={4}
                          fill={isDark ? '#0f172a' : '#ffffff'}
                          stroke={stroke}
                          strokeWidth={0.9}
                          opacity={0.95}
                        />
                        <text
                          x={lx}
                          y={ly + 3.5}
                          textAnchor="middle"
                          fontSize={10}
                          fontFamily="ui-monospace, SFMono-Regular, Menlo, monospace"
                          fill={isDark ? '#e2e8f0' : '#0f172a'}
                        >
                          {portText}
                        </text>
                      </g>
                    )}
                  </g>
                );
              })}

              {/* Nodes */}
              {graph.nodes.map((n) => {
                const rm = ROLE_META[n.role] || ROLE_META.unknown;
                const isSel = n.id === selectedNodeId;
                const isDimmed = matchedNodeIds ? !matchedNodeIds.has(n.id) : false;
                const ipLabel = showIps && n.mgmtIp ? (privacy ? maskSensitive(n.mgmtIp, true) : n.mgmtIp) : '';

                return (
                  <g
                    key={n.id}
                    data-topo-node={n.id}
                    transform={`translate(${n.x}, ${n.y})`}
                    opacity={isDimmed ? 0.25 : 1}
                    style={{ cursor: 'move' }}
                    onPointerDown={(e) => {
                      e.stopPropagation();
                      setSelectedNodeId(n.id);
                      dragRef.current = {
                        kind: 'node',
                        nodeId: n.id,
                        startX: e.clientX,
                        startY: e.clientY,
                        origX: n.x,
                        origY: n.y,
                      };
                    }}
                  >
                    {isSel && (
                      <rect
                        x={-84}
                        y={-34}
                        width={168}
                        height={68}
                        rx={13}
                        fill="none"
                        stroke={rm.color}
                        strokeWidth={2.5}
                        strokeDasharray="4 3"
                        opacity={0.85}
                      />
                    )}
                    <rect
                      x={-78}
                      y={-28}
                      width={156}
                      height={56}
                      rx={10}
                      fill={isDark ? '#162033' : '#ffffff'}
                      stroke={rm.color}
                      strokeWidth={isSel ? 2.4 : 1.7}
                    />
                    <rect x={-78} y={-28} width={6} height={56} rx={3} fill={rm.color} />
                    {/* Role Badge */}
                    <rect x={-64} y={-21} width={34} height={15} rx={4} fill={rm.color} opacity={0.16} />
                    <text
                      x={-47}
                      y={-10}
                      textAnchor="middle"
                      fontSize={9}
                      fontWeight={700}
                      fontFamily="ui-monospace, SFMono-Regular, Menlo, monospace"
                      fill={rm.color}
                    >
                      {rm.short}
                    </text>
                    <text
                      x={12}
                      y={ipLabel ? -6 : 4}
                      textAnchor="middle"
                      fontSize={11.5}
                      fontWeight={700}
                      fill={isDark ? '#f1f5f9' : '#0f172a'}
                    >
                      {n.label.length > 15 ? `${n.label.slice(0, 14)}…` : n.label}
                    </text>
                    {ipLabel && (
                      <text
                        x={4}
                        y={15}
                        textAnchor="middle"
                        fontSize={10.5}
                        fontFamily="ui-monospace, SFMono-Regular, Menlo, monospace"
                        fill={isDark ? '#94a3b8' : '#475569'}
                      >
                        {ipLabel}
                      </text>
                    )}
                  </g>
                );
              })}
            </svg>

            {/* Legend Strip */}
            <div className="row-wrap" style={{ gap: 10, marginTop: 8, fontSize: 11.5, color: 'var(--muted)', justifyContent: 'space-between' }}>
              <div className="row-wrap" style={{ gap: 10 }}>
                <span>拖动任意节点微调坐标 · 拖空白处平移 · Ctrl+滚轮缩放</span>
                <span style={{ color: '#8b5cf6', fontWeight: 600 }}>━ 40G/100G</span>
                <span style={{ color: '#2563eb', fontWeight: 600 }}>━ 10G/25G</span>
                <span>━ 1G</span>
                <span style={{ color: '#f59e0b' }}>━ 100M</span>
                <span>┅ 链路聚合</span>
              </div>
              {graph.updatedAt && <span className="mono">更新于 {graph.updatedAt}</span>}
            </div>
          </div>
        )}
      </div>

      {/* Selected Node Inspector */}
      {selectedNode && (
        <div className="card">
          <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8, marginBottom: 10 }}>
            <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
              <strong style={{ fontSize: 15 }}>{selectedNode.label}</strong>
              {selectedNode.mgmtIp && (
                <Pill tone="accent" sq mono>
                  {privacy ? maskSensitive(selectedNode.mgmtIp, true) : selectedNode.mgmtIp}
                </Pill>
              )}
              <Pill tone="neutral" sq>{VENDOR_LABELS[selectedNode.vendor]}</Pill>
              <select
                className="select select-sm"
                style={{ width: 116 }}
                value={selectedNode.role}
                aria-label="调整节点角色"
                onChange={(e) => handleUpdateNodeRole(selectedNode.id, e.target.value as TopoRole)}
              >
                {Object.entries(ROLE_META).map(([k, v]) => (
                  <option key={k} value={k}>
                    {v.label}
                  </option>
                ))}
              </select>
            </div>

            <div className="row-wrap" style={{ gap: 6 }}>
              {selectedNode.mgmtIp && (
                <>
                  <button
                    type="button"
                    className="btn btn-primary btn-sm"
                    onClick={() => navigate('/tools/terminal', { query: selectedNode.mgmtIp })}
                  >
                    <Terminal size={12} /> SSH / Telnet 连接
                  </button>
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => navigate('/probe', { query: selectedNode.mgmtIp })}
                  >
                    <Activity size={12} /> Ping / MTR
                  </button>
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => navigate('/tools/snmp', { query: selectedNode.mgmtIp })}
                  >
                    <Network size={12} /> SNMP 巡检
                  </button>
                </>
              )}
              <button
                type="button"
                className="btn btn-danger btn-sm"
                onClick={() => handleDeleteNode(selectedNode.id)}
              >
                <Trash2 size={12} /> 移除节点
              </button>
            </div>
          </div>

          {selectedNode.platform && (
            <div style={{ fontSize: 12, color: 'var(--muted)', marginBottom: 8 }}>
              平台/型号：{selectedNode.platform}
            </div>
          )}

          <div className="row-wrap" style={{ gap: 6 }}>
            {selectedNodeLinks.map((l) => {
              const isSrc = l.source === selectedNode.id;
              const localP = isSrc ? l.sourcePort : l.targetPort;
              const peerId = isSrc ? l.target : l.source;
              const peerP = isSrc ? l.targetPort : l.sourcePort;
              const peer = nodeById.get(peerId);
              return (
                <span key={l.id} className="chip mono" style={{ fontSize: 11.5 }}>
                  {localP} ↔ {peer?.label || peerId} ({peerP})
                </span>
              );
            })}
          </div>
        </div>
      )}

      {/* Structured Neighbor Link Table */}
      {graph.links.length > 0 && (
        <div className="card">
          <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', marginBottom: 10, gap: 8 }}>
            <strong style={{ fontSize: 14 }}>链路明细表 ({graph.links.length} 条互联链路)</strong>
            <button
              type="button"
              className="btn btn-sm"
              onClick={async () => {
                const rows = [
                  '| 节点 A | 端口 A | 速率 | 节点 B | 端口 B | 协议 |',
                  '| :--- | :--- | :--- | :--- | :--- | :--- |',
                  ...graph.links.map((l) => {
                    const a = nodeById.get(l.source)?.label || l.source;
                    const b = nodeById.get(l.target)?.label || l.target;
                    return `| ${a} | ${l.sourcePort} | ${l.speedHint} | ${b} | ${l.targetPort} | ${l.protocol} |`;
                  }),
                ].join('\n');
                if (await copyText(rows)) toast('已复制链路明细 Markdown');
              }}
            >
              <Copy size={12} /> 复制链路表 Markdown
            </button>
          </div>
          <div className="table-wrap">
            <table className="table">
              <thead>
                <tr>
                  <th>设备 A</th>
                  <th>接口 A</th>
                  <th>速率</th>
                  <th>设备 B</th>
                  <th>接口 B</th>
                  <th>来源协议</th>
                </tr>
              </thead>
              <tbody>
                {graph.links.map((l) => {
                  const a = nodeById.get(l.source);
                  const b = nodeById.get(l.target);
                  return (
                    <tr
                      key={l.id}
                      style={{ cursor: 'pointer' }}
                      onClick={() => setSelectedNodeId(l.source)}
                    >
                      <td>
                        <strong>{a?.label || l.source}</strong>
                        {a?.mgmtIp && (
                          <div className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>
                            {privacy ? maskSensitive(a.mgmtIp, true) : a.mgmtIp}
                          </div>
                        )}
                      </td>
                      <td className="mono">{l.sourcePort}</td>
                      <td>
                        <Pill tone={l.speedHint === '10G' || l.speedHint === '40G' || l.speedHint === '100G' ? 'violet' : 'neutral'} sq>
                          {l.speedHint === 'unknown' ? '—' : l.speedHint}
                        </Pill>
                      </td>
                      <td>
                        <strong>{b?.label || l.target}</strong>
                        {b?.mgmtIp && (
                          <div className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>
                            {privacy ? maskSensitive(b.mgmtIp, true) : b.mgmtIp}
                          </div>
                        )}
                      </td>
                      <td className="mono">{l.targetPort}</td>
                      <td>
                        <Pill tone={l.protocol.includes('CDP') ? 'violet' : 'accent'} sq>
                          {l.protocol}
                        </Pill>
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </div>
      )}
    </div>
  );
};

/**
 * Multi-Vendor Network Neighbor (LLDP / CDP) Parser, Topology Graph Engine,
 * Auto-Layout, and SVG / Mermaid / Draw.io Exporters for NetPulse v3.5.0.
 *
 * Pure TypeScript with zero browser/native dependencies so it works identically
 * in Desktop Tauri, Mobile, Web offline paste mode, and Node unit tests.
 */

export type TopoVendor =
  | 'huawei'
  | 'h3c'
  | 'cisco'
  | 'ruijie'
  | 'juniper'
  | 'linux'
  | 'unknown';

export type TopoRole =
  | 'core'
  | 'aggregation'
  | 'access'
  | 'firewall'
  | 'router'
  | 'ap'
  | 'server'
  | 'unknown';

export type TopoProtocol = 'LLDP' | 'CDP' | 'SNMP-LLDP' | 'SNMP-CDP' | 'MANUAL';

export type LinkSpeedHint = '100G' | '40G' | '25G' | '10G' | '2.5G' | '1G' | '100M' | 'unknown';

export interface NeighborRecord {
  localDevice: string;
  localIp?: string;
  localPort: string;
  remoteDevice: string;
  remotePort: string;
  remoteIp?: string;
  remotePlatform?: string;
  remoteChassisId?: string;
  protocol: TopoProtocol;
  vendor?: TopoVendor;
}

export interface TopologyNode {
  id: string;
  label: string;
  mgmtIp?: string;
  vendor: TopoVendor;
  role: TopoRole;
  platform?: string;
  discoveredVia: 'seed' | 'lldp' | 'cdp' | 'snmp' | 'manual';
  depth: number;
  x: number;
  y: number;
}

export interface TopologyLink {
  id: string;
  source: string;
  target: string;
  sourcePort: string;
  targetPort: string;
  protocol: TopoProtocol;
  speedHint: LinkSpeedHint;
  isAggregate: boolean;
  parallelIndex: number;
  parallelTotal: number;
}

export interface TopologyGraph {
  nodes: TopologyNode[];
  links: TopologyLink[];
  updatedAt: string;
}

export interface ParseNeighborsResult {
  detectedVendor: TopoVendor;
  detectedLocalDevice: string | null;
  protocolHint: TopoProtocol;
  neighbors: NeighborRecord[];
  warnings: string[];
}

export interface NeighborClassification {
  isNetworkDevice: boolean;
  category: 'network' | 'endpoint';
  reason: string;
}

export interface TopologyHandoffPayload {
  sourceLabel: string;
  localDevice?: string;
  localIp?: string;
  vendor?: TopoVendor;
  neighbors: NeighborRecord[];
  rawText?: string;
  createdAt: number;
}

const TOPO_HANDOFF_KEY = 'netpulse.topology.handoff.v1';

export function stageTopologyHandoff(payload: TopologyHandoffPayload): void {
  try {
    localStorage.setItem(TOPO_HANDOFF_KEY, JSON.stringify(payload));
    window.dispatchEvent(new CustomEvent('netpulse-topology-handoff'));
  } catch {
    // ignore storage errors
  }
}

export function consumeTopologyHandoff(): TopologyHandoffPayload | null {
  try {
    const raw = localStorage.getItem(TOPO_HANDOFF_KEY);
    if (!raw) return null;
    localStorage.removeItem(TOPO_HANDOFF_KEY);
    const parsed = JSON.parse(raw) as TopologyHandoffPayload;
    if (!parsed || (!Array.isArray(parsed.neighbors) && !parsed.rawText)) return null;
    return parsed;
  } catch {
    return null;
  }
}

// =============================================================================
// Port Normalization, Vendor & Role Inference
// =============================================================================

export function normalizePortName(raw: string): string {
  const s = raw.trim().replace(/\s+/g, '');
  if (!s) return '—';
  return s
    .replace(/^HundredGig(?:abit)?E(?:thernet)?/i, '100GE')
    .replace(/^FortyGig(?:abit)?E(?:thernet)?/i, '40GE')
    .replace(/^TwentyFiveGig(?:abit)?E(?:thernet)?/i, '25GE')
    .replace(/^25GE/i, '25GE')
    .replace(/^Ten-?GigabitEthernet/i, 'XGE')
    .replace(/^XGigabitEthernet/i, 'XGE')
    .replace(/^TenGigE/i, 'XGE')
    .replace(/^TenGig/i, 'XGE')
    .replace(/^Te(?=\d)/i, 'XGE')
    .replace(/^Multi-?GigabitEthernet/i, 'mGE')
    .replace(/^GigabitEthernet/i, 'GE')
    .replace(/^Gig(?=\d)/i, 'Gi')
    .replace(/^FastEthernet/i, 'FE')
    .replace(/^Fas(?=\d)/i, 'Fa')
    .replace(/^Bridge-Aggregation/i, 'BAGG')
    .replace(/^Route-Aggregation/i, 'RAGG')
    .replace(/^Port-channel/i, 'Po')
    .replace(/^Ethernet(?=\d)/i, 'Eth');
}

export function inferLinkSpeed(portA: string, portB: string): { speedHint: LinkSpeedHint; isAggregate: boolean } {
  const combined = `${portA} ${portB}`;
  const isAggregate = /\b(?:Eth-?Trunk|BAGG|RAGG|Bridge-Aggregation|Port-?channel|Po\d|ae\d|bond\d|Lag)/i.test(
    combined,
  );
  if (/(?:100GE|HundredGig|Hu\d)/i.test(combined)) return { speedHint: '100G', isAggregate };
  if (/(?:40GE|FortyGig|Fo\d)/i.test(combined)) return { speedHint: '40G', isAggregate };
  if (/(?:25GE|TwentyFiveGig|Twe\d)/i.test(combined)) return { speedHint: '25G', isAggregate };
  if (/(?:XGE|10GE|Ten-?Gig|XGig|Te\d|xe-\d)/i.test(combined)) return { speedHint: '10G', isAggregate };
  if (/(?:2\.5GE|mGE|TwoGig)/i.test(combined)) return { speedHint: '2.5G', isAggregate };
  if (/(?:GE|Gi|Gigabit|ge-\d|eth\d|ens\d|enp\d|em\d)/i.test(combined)) return { speedHint: '1G', isAggregate };
  if (/(?:FE|Fa\d|FastEth)/i.test(combined)) return { speedHint: '100M', isAggregate };
  return { speedHint: 'unknown', isAggregate };
}

export function detectVendorFromText(text: string): TopoVendor {
  const sample = text.slice(0, 12000);
  if (/Comware|Hangzhou H3C|New H3C|H3C\s+S\d|display\s+lldp\s+neighbor-information/i.test(sample)) {
    return 'h3c';
  }
  if (/Versatile Routing Platform|Huawei|VRP|display\s+lldp\s+neighbor\s+brief|Management address value\s*:/i.test(sample)) {
    return 'huawei';
  }
  if (/Ruijie|RGOS|RG-S\d|RG-N\d/i.test(sample)) {
    return 'ruijie';
  }
  if (/Cisco|IOS|NX-OS|WS-C\d|C9\d{3}|show\s+cdp\s+neighbors/i.test(sample)) {
    return 'cisco';
  }
  if (/Juniper|JUNOS|EX\d{4}|QFX\d{4}|Parent Interface\s+Chassis/i.test(sample)) {
    return 'juniper';
  }
  if (/Interface:\s+\S+,\s+via:\s+LLDP|SysName:|lldpctl/i.test(sample)) {
    return 'linux';
  }
  return 'unknown';
}

export function detectHostnameFromText(text: string): string | null {
  const lines = text.split(/\r?\n/);
  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line) continue;
    // Huawei / H3C user view <SW-CORE-01> or system view [SW-CORE-01]
    const huaweiMatch = line.match(/^[<\[]([A-Za-z0-9_.\-]{2,48})[>\]]\s*(?:display|dis\b|show\b|screen-length|quit|$)/i);
    if (huaweiMatch && !/^(More|Huawei|H3C|info|warn|error|NetPulse)$/i.test(huaweiMatch[1])) {
      return huaweiMatch[1];
    }
    // Cisco / Ruijie / Juniper prompt: SW-CORE-01# or SW-CORE-01>
    const ciscoMatch = line.match(/^([A-Za-z0-9_.\-]{2,48})[#>]\s*(?:show|sh\b|terminal\b|$)/i);
    if (ciscoMatch && !/^(Device|System|Local|Chassis|Port|Interface|Neighbor|Total)$/i.test(ciscoMatch[1])) {
      return ciscoMatch[1];
    }
  }
  return null;
}

export function inferDeviceRole(name: string, platform = '', degree = 1): TopoRole {
  const combined = `${name} ${platform}`.toLowerCase();
  if (/(?:^|[-_\s])(fw|usg|secpath|asa|forti|palo|hillstone|sangfor|af\d|ngfw|firewall)(?:[-_\s\d]|$)/i.test(combined)) {
    return 'firewall';
  }
  if (/(?:^|[-_\s])(core|cr\d|spine|hx|hexin|dc-?core|s125|s105|ce128|ce168|n9k|c95|c96)(?:[-_\s\d]|$)/i.test(combined)) {
    return 'core';
  }
  if (/(?:^|[-_\s])(agg|dist|dis|hj|huiju|leaf|s75|s68|s57|c93|c3850|qfx)(?:[-_\s\d]|$)/i.test(combined)) {
    return 'aggregation';
  }
  if (/(?:^|[-_\s])(rtr|rt\d|ar\d|ne\d|msr|isr|asr|er\d|gw|gateway|router|border|egress)(?:[-_\s\d]|$)/i.test(combined)) {
    return 'router';
  }
  if (/(?:^|[-_\s])(ap\d|wap|ac\d|wlan|wifi|air-|wa\d{4}|ap\d{4}|aruba-ap)(?:[-_\s\d]|$)/i.test(combined)) {
    return 'ap';
  }
  if (/(?:^|[-_\s])(srv|server|esxi|pve|host|node|k8s|linux|ubuntu|centos|debian|vmh|nas|storage)(?:[-_\s\d]|$)/i.test(combined)) {
    return 'server';
  }
  if (/(?:^|[-_\s])(acc|asw|jr|jieru|poe|sw|s51|s55|s31|c2960|c9200|ex23|ex34|floor|\df)(?:[-_\s\d]|$)/i.test(combined)) {
    return 'access';
  }
  if (degree >= 4) return 'core';
  if (degree >= 2) return 'aggregation';
  return 'access';
}

export function canonicalDeviceId(name: string): string {
  const cleaned = name
    .trim()
    .replace(/\.(?:local|lan|corp|internal|home|arpa)$/i, '')
    .replace(/\s+/g, '-');
  return cleaned.toLowerCase();
}

function isPlaceholderToken(raw: string): boolean {
  const s = raw.trim();
  if (!s) return true;
  if (/^[-–—_*]+$/.test(s)) return true;
  return /^(?:n\/a|none|null|unknown|not\s+advertised)$/i.test(s);
}

export function isMacLikeIdentifier(raw: string): boolean {
  const s = raw.trim();
  if (!s) return false;
  return (
    /^(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}$/i.test(s) ||
    /^(?:[0-9a-f]{4}[.-]){2}[0-9a-f]{4}$/i.test(s) ||
    /^[0-9a-f]{12}$/i.test(s)
  );
}

export function classifyNeighborDevice(nb: NeighborRecord): NeighborClassification {
  const dev = nb.remoteDevice.trim();
  const port = nb.remotePort.trim();
  const plat = (nb.remotePlatform || '').trim();
  const hasNetPort = looksLikePortToken(port);
  const hasMgmtIp = Boolean(nb.remoteIp && isIpv4(nb.remoteIp));

  // 1. Authoritative network OS / vendor platform signature
  if (
    plat &&
    /\b(?:Comware|H3C|Huawei|VRP|Cisco|IOS|NX-OS|Ruijie|RGOS|Juniper|Junos|Arista|EOS|Aruba|FortiGate|FortiOS|Hillstone|Sangfor|MikroTik|RouterOS|Ubiquiti|UniFi|ProCurve|ExtremeXOS|ZTE|Maipu|BDCOM|Switch|Router|Firewall|Gateway|WLAN|Access\s+Point)\b/i.test(
      plat,
    )
  ) {
    return { isNetworkDevice: true, category: 'network', reason: '识别到网络设备系统描述' };
  }

  // 2. Explicit endpoint OS / IP phone platform signature
  if (
    plat &&
    /\b(?:Windows|Microsoft|macOS|Darwin|iPhone|Android|Ubuntu\s+Desktop|VoIP|IP\s+Phone|Polycom|Yealink)\b/i.test(
      plat,
    )
  ) {
    return { isNetworkDevice: false, category: 'endpoint', reason: '系统描述为终端主机/话机' };
  }

  // 3. Empty or placeholder system name
  if (isPlaceholderToken(dev)) {
    return { isNetworkDevice: false, category: 'endpoint', reason: '无设备名（占位符）' };
  }

  // 4. Obvious PC / workstation hostname prefixes
  if (
    /^(?:DESKTOP|LAPTOP|WIN|PC|WORKSTATION|NB|MACBOOK|IMAC|IPHONE|IPAD|ANDROID|MININT)[-_][A-Z0-9-]+$/i.test(
      dev,
    ) &&
    !(hasNetPort && hasMgmtIp)
  ) {
    return { isNetworkDevice: false, category: 'endpoint', reason: '疑似 PC / 终端主机名' };
  }

  // 5. Bare MAC address as device name
  if (isMacLikeIdentifier(dev)) {
    if (hasNetPort && hasMgmtIp) {
      return { isNetworkDevice: true, category: 'network', reason: '含标准网络端口与管理 IP' };
    }
    return { isNetworkDevice: false, category: 'endpoint', reason: '无系统名（仅 MAC 地址）' };
  }

  // 6. Bare MAC address as remote port without management IP
  if (isMacLikeIdentifier(port) && !hasMgmtIp && !hasNetPort) {
    return { isNetworkDevice: false, category: 'endpoint', reason: '对端端口为 MAC 且无管理 IP' };
  }

  // 7. Standard network port / CDP / Management IP
  if (hasNetPort) {
    return { isNetworkDevice: true, category: 'network', reason: '标准网络设备端口' };
  }
  if (nb.protocol === 'CDP' || nb.protocol === 'SNMP-CDP') {
    return { isNetworkDevice: true, category: 'network', reason: 'CDP 网络设备邻居' };
  }
  if (hasMgmtIp) {
    return { isNetworkDevice: true, category: 'network', reason: '含对端管理 IP' };
  }

  return { isNetworkDevice: false, category: 'endpoint', reason: '未检测到网络端口或管理 IP' };
}

function cleanDisplayDeviceName(raw: string): string {
  const s = raw
    .trim()
    .replace(/^["']|["']$/g, '')
    .replace(/\s*\([^)]*\)\s*$/, '')
    .trim();
  return isPlaceholderToken(s) ? '' : s;
}

function looksLikePortToken(s: string): boolean {
  return /^(?:100GE|40GE|25GE|10GE|2\.5GE|XGE|GE|FE|Gi|Fa|Te|Fo|Hu|Twe|Eth|Po|BAGG|RAGG|ae|ge-|xe-|et-|eth|ens|enp|em|bond|Vlan|Mgmt|Gig|Ten|Fas|Port|Ethernet|Gigabit|Ten-?Gig|XGig|Forty|Hundred|Bridge|Route)/i.test(
    s.trim(),
  );
}

function isIpv4(s: string): boolean {
  const m = s.trim().match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
  if (!m) return false;
  return [1, 2, 3, 4].every((i) => Number(m[i]) <= 255);
}

function stripAnsiForParse(raw: string): string {
  // eslint-disable-next-line no-control-regex
  return raw.replace(/\x1b\[[0-9;?]*[ -/]*[@-~]/g, '').replace(/\r/g, '');
}

// =============================================================================
// Multi-Vendor LLDP / CDP Text Parsers
// =============================================================================

function parseH3cVerbose(text: string, localDevice: string, localIp?: string): NeighborRecord[] {
  const out: NeighborRecord[] = [];
  const blockRe = /LLDP\s+neighbor-information\s+of\s+port\s+\d+\[([^\]]+)\]\s*:/gi;
  const matches = Array.from(text.matchAll(blockRe));
  if (matches.length === 0) return out;

  for (let i = 0; i < matches.length; i += 1) {
    const start = matches[i].index ?? 0;
    const end = i + 1 < matches.length ? (matches[i + 1].index ?? text.length) : text.length;
    const localPort = normalizePortName(matches[i][1]);
    const block = text.slice(start, end);
    // A port can have multiple "LLDP neighbor index : N" sub-blocks
    const subBlocks = block.split(/(?=LLDP\s+neighbor\s+index\s*:)/i);
    for (const sub of subBlocks) {
      if (!/Port\s+ID|System\s+name|Chassis\s+ID/i.test(sub)) continue;
      const rawSysName = sub.match(/System\s+name\s*:\s*([^\n]+)/i)?.[1]?.trim() || '';
      const sysName = isPlaceholderToken(rawSysName) ? '' : rawSysName;
      const chassisId = sub.match(/Chassis\s+ID\s*:\s*([^\n]+)/i)?.[1]?.trim() || '';
      const portId = sub.match(/Port\s+ID\s*:\s*([^\n]+)/i)?.[1]?.trim() || '';
      const portDesc = sub.match(/Port\s+description\s*:\s*([^\n]+)/i)?.[1]?.trim() || '';
      const mgmtIp = sub.match(/Management\s+address(?:\s+value)?\s*:\s*(\d{1,3}(?:\.\d{1,3}){3})/i)?.[1];
      const sysDesc = sub.match(/System\s+description\s*:\s*([^\n]+)/i)?.[1]?.trim();

      const remoteDevice = cleanDisplayDeviceName(sysName) || (mgmtIp && isIpv4(mgmtIp) ? mgmtIp : '') || cleanDisplayDeviceName(chassisId);
      const rawRemotePort = looksLikePortToken(portId) ? portId : portDesc || portId;
      if (!remoteDevice) continue;
      out.push({
        localDevice,
        localIp,
        localPort,
        remoteDevice,
        remotePort: normalizePortName(rawRemotePort),
        remoteIp: mgmtIp && isIpv4(mgmtIp) ? mgmtIp : undefined,
        remotePlatform: sysDesc?.slice(0, 120),
        remoteChassisId: chassisId || undefined,
        protocol: 'LLDP',
        vendor: 'h3c',
      });
    }
  }
  return out;
}

function parseHuaweiVerbose(text: string, localDevice: string, localIp?: string): NeighborRecord[] {
  const out: NeighborRecord[] = [];
  const blockRe = /^([A-Za-z0-9/\-.:]+)\s+has\s+\d+\s+neighbor\(s\)\s*:/gim;
  const matches = Array.from(text.matchAll(blockRe));
  if (matches.length === 0) return out;

  for (let i = 0; i < matches.length; i += 1) {
    const start = matches[i].index ?? 0;
    const end = i + 1 < matches.length ? (matches[i + 1].index ?? text.length) : text.length;
    const localPort = normalizePortName(matches[i][1]);
    const block = text.slice(start, end);
    const subBlocks = block.split(/(?=Neighbor\s+index\s*:)/i);
    for (const sub of subBlocks) {
      if (!/Port\s+ID|System\s+name|Chassis\s+ID/i.test(sub)) continue;
      const rawSysName = sub.match(/System\s+name\s*:\s*([^\n]+)/i)?.[1]?.trim() || '';
      const sysName = isPlaceholderToken(rawSysName) ? '' : rawSysName;
      const chassisId = sub.match(/Chassis\s+ID\s*:\s*([^\n]+)/i)?.[1]?.trim() || '';
      const portId = sub.match(/Port\s+ID\s*:\s*([^\n]+)/i)?.[1]?.trim() || '';
      const portDesc = sub.match(/Port\s+description\s*:\s*([^\n]+)/i)?.[1]?.trim() || '';
      const mgmtIp = sub.match(/Management\s+address(?:\s+value)?\s*:\s*(\d{1,3}(?:\.\d{1,3}){3})/i)?.[1];
      const sysDesc = sub.match(/System\s+description\s*:\s*([^\n]+)/i)?.[1]?.trim();

      const remoteDevice = cleanDisplayDeviceName(sysName) || (mgmtIp && isIpv4(mgmtIp) ? mgmtIp : '') || cleanDisplayDeviceName(chassisId);
      const rawRemotePort = looksLikePortToken(portId) ? portId : portDesc || portId;
      if (!remoteDevice) continue;
      out.push({
        localDevice,
        localIp,
        localPort,
        remoteDevice,
        remotePort: normalizePortName(rawRemotePort),
        remoteIp: mgmtIp && isIpv4(mgmtIp) ? mgmtIp : undefined,
        remotePlatform: sysDesc?.slice(0, 120),
        remoteChassisId: chassisId || undefined,
        protocol: 'LLDP',
        vendor: 'huawei',
      });
    }
  }
  return out;
}

function parseCiscoCdpDetail(text: string, localDevice: string, localIp?: string): NeighborRecord[] {
  const out: NeighborRecord[] = [];
  if (!/Device\s+ID\s*:/i.test(text) || !/Port\s+ID\s*\(outgoing\s+port\)/i.test(text)) {
    return out;
  }
  const blocks = text.split(/(?=Device\s+ID\s*:)/i);
  for (const b of blocks) {
    const dev = b.match(/Device\s+ID\s*:\s*([^\n]+)/i)?.[1]?.trim();
    const ifaceMatch = b.match(/Interface\s*:\s*([^,\n]+),\s*Port\s+ID\s*\(outgoing\s+port\)\s*:\s*([^\n]+)/i);
    if (!dev || !ifaceMatch) continue;
    const ipMatch = b.match(/(?:IP(?:v4)?\s+address|Address)\s*:\s*(\d{1,3}(?:\.\d{1,3}){3})/i);
    const plat = b.match(/Platform\s*:\s*([^,\n]+)/i)?.[1]?.trim();
    out.push({
      localDevice,
      localIp,
      localPort: normalizePortName(ifaceMatch[1]),
      remoteDevice: cleanDisplayDeviceName(dev),
      remotePort: normalizePortName(ifaceMatch[2]),
      remoteIp: ipMatch && isIpv4(ipMatch[1]) ? ipMatch[1] : undefined,
      remotePlatform: plat,
      protocol: 'CDP',
      vendor: 'cisco',
    });
  }
  return out;
}

function parseCiscoLldpDetail(text: string, localDevice: string, localIp?: string): NeighborRecord[] {
  const out: NeighborRecord[] = [];
  if (!/Local\s+Intf\s*:/i.test(text) || !/Port\s+id\s*:/i.test(text)) {
    return out;
  }
  const blocks = text.split(/(?=Local\s+Intf\s*:)/i);
  for (const b of blocks) {
    const localPort = b.match(/Local\s+Intf\s*:\s*([^\n]+)/i)?.[1]?.trim();
    if (!localPort) continue;
    const sysName = b.match(/System\s+Name\s*:\s*([^\n]+)/i)?.[1]?.trim() || '';
    const chassisId = b.match(/Chassis\s+id\s*:\s*([^\n]+)/i)?.[1]?.trim() || '';
    const portId = b.match(/Port\s+id\s*:\s*([^\n]+)/i)?.[1]?.trim() || '';
    const portDesc = b.match(/Port\s+Description\s*:\s*([^\n]+)/i)?.[1]?.trim() || '';
    const mgmtIp = b.match(/(?:IP|IPv4)\s*:\s*(\d{1,3}(?:\.\d{1,3}){3})/i)?.[1];
    const sysDesc = b.match(/System\s+Description\s*:\s*\n?\s*([^\n]+)/i)?.[1]?.trim();

    const remoteDevice = cleanDisplayDeviceName(sysName || mgmtIp || chassisId);
    if (!remoteDevice || /not\s+advertised/i.test(remoteDevice)) continue;
    const rawRemotePort = looksLikePortToken(portId) ? portId : portDesc || portId;
    out.push({
      localDevice,
      localIp,
      localPort: normalizePortName(localPort),
      remoteDevice,
      remotePort: normalizePortName(rawRemotePort),
      remoteIp: mgmtIp && isIpv4(mgmtIp) ? mgmtIp : undefined,
      remotePlatform: sysDesc?.slice(0, 120),
      remoteChassisId: chassisId || undefined,
      protocol: 'LLDP',
      vendor: 'cisco',
    });
  }
  return out;
}

function parseLinuxLldpctl(text: string, localDevice: string, localIp?: string): NeighborRecord[] {
  const out: NeighborRecord[] = [];
  if (!/Interface:\s+\S+,\s+via:\s+LLDP/i.test(text)) return out;
  const blocks = text.split(/(?=Interface:\s+\S+,\s+via:\s+LLDP)/i);
  for (const b of blocks) {
    const localPort = b.match(/Interface:\s*([^,\s]+)/i)?.[1]?.trim();
    if (!localPort) continue;
    const sysName = b.match(/SysName:\s*([^\n]+)/i)?.[1]?.trim() || '';
    const mgmtIp = b.match(/MgmtIP:\s*(\d{1,3}(?:\.\d{1,3}){3})/i)?.[1];
    const portId = b.match(/PortID:\s*(?:ifname|local|mac)?\s*([^\n]+)/i)?.[1]?.trim() || '';
    const sysDesc = b.match(/SysDescr:\s*([^\n]+)/i)?.[1]?.trim();
    const remoteDevice = cleanDisplayDeviceName(sysName || mgmtIp || '');
    if (!remoteDevice) continue;
    out.push({
      localDevice,
      localIp,
      localPort: normalizePortName(localPort),
      remoteDevice,
      remotePort: normalizePortName(portId),
      remoteIp: mgmtIp && isIpv4(mgmtIp) ? mgmtIp : undefined,
      remotePlatform: sysDesc?.slice(0, 120),
      protocol: 'LLDP',
      vendor: 'linux',
    });
  }
  return out;
}

function parseTabularNeighbors(
  text: string,
  localDevice: string,
  localIp?: string,
  vendorHint: TopoVendor = 'unknown',
): NeighborRecord[] {
  const out: NeighborRecord[] = [];
  const lines = text.split(/\n/);

  type TableMode =
    | 'none'
    | 'h3c-sys-first'
    | 'h3c-local-first'
    | 'huawei-brief'
    | 'huawei-old-brief'
    | 'cisco-lldp'
    | 'cisco-cdp'
    | 'juniper-lldp';

  let mode: TableMode = 'none';
  let pendingWrappedDevice: string | null = null;

  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line || /^[-=]{4,}$/.test(line) || /^Total\s+/i.test(line) || /^Capability\s+codes/i.test(line)) {
      pendingWrappedDevice = null;
      continue;
    }

    // Detect table headers dynamically
    if (/^System\s+Name\s+Local\s+Interface\s+Chassis\s+ID\s+Port\s+ID/i.test(line)) {
      mode = 'h3c-sys-first';
      pendingWrappedDevice = null;
      continue;
    }
    if (/^Local\s+Interface\s+Chassis\s+ID\s+Port\s+ID\s+System\s+Name/i.test(line)) {
      mode = 'h3c-local-first';
      pendingWrappedDevice = null;
      continue;
    }
    if (/^Local\s+Intf\s+Neighbor\s+Dev\s+Neighbor\s+Intf/i.test(line)) {
      mode = 'huawei-brief';
      pendingWrappedDevice = null;
      continue;
    }
    if (/^Local\s+Interface\s+Exptime/i.test(line)) {
      mode = 'huawei-old-brief';
      pendingWrappedDevice = null;
      continue;
    }
    if (/^Local\s+Interface\s+Parent\s+Interface\s+Chassis\s+Id/i.test(line)) {
      mode = 'juniper-lldp';
      pendingWrappedDevice = null;
      continue;
    }
    if (/^Device\s+ID\s+Local\s+Intrfce\s+Holdtme/i.test(line)) {
      mode = 'cisco-cdp';
      pendingWrappedDevice = null;
      continue;
    }
    if (/^Device\s+ID\s+Local\s+Intf\s+Hold/i.test(line)) {
      mode = 'cisco-lldp';
      pendingWrappedDevice = null;
      continue;
    }

    if (mode === 'none') continue;
    // Prompt line terminates current table
    if (/^[<\[]?[A-Za-z0-9_.\-]+[>\]#]\s*$/.test(line)) {
      mode = 'none';
      pendingWrappedDevice = null;
      continue;
    }

    const cols = line.split(/\s+/);

    if (mode === 'h3c-sys-first') {
      // System Name | Local Interface | Chassis ID | Port ID
      if (cols.length >= 4) {
        const [sysName, localPort, chassisId, ...rest] = cols;
        const remoteDevice = cleanDisplayDeviceName(sysName) || cleanDisplayDeviceName(chassisId);
        if (!remoteDevice) continue;
        out.push({
          localDevice,
          localIp,
          localPort: normalizePortName(localPort),
          remoteDevice,
          remotePort: normalizePortName(rest.join(' ')),
          remoteChassisId: chassisId,
          protocol: 'LLDP',
          vendor: 'h3c',
        });
      }
      continue;
    }

    if (mode === 'h3c-local-first') {
      // Local Interface | Chassis ID | Port ID | System Name
      if (cols.length >= 4) {
        const [localPort, chassisId, remotePort, ...rest] = cols;
        const remoteDevice = cleanDisplayDeviceName(rest.join(' ')) || cleanDisplayDeviceName(chassisId);
        if (!remoteDevice) continue;
        out.push({
          localDevice,
          localIp,
          localPort: normalizePortName(localPort),
          remoteDevice,
          remotePort: normalizePortName(remotePort),
          remoteChassisId: chassisId,
          protocol: 'LLDP',
          vendor: 'h3c',
        });
      } else if (cols.length === 3 && looksLikePortToken(cols[0])) {
        const [localPort, chassisId, remotePort] = cols;
        const remoteDevice = cleanDisplayDeviceName(chassisId);
        if (!remoteDevice) continue;
        out.push({
          localDevice,
          localIp,
          localPort: normalizePortName(localPort),
          remoteDevice,
          remotePort: normalizePortName(remotePort),
          remoteChassisId: chassisId,
          protocol: 'LLDP',
          vendor: 'h3c',
        });
      }
      continue;
    }

    if (mode === 'huawei-brief') {
      // Local Intf | Neighbor Dev | Neighbor Intf | Exptime
      if (cols.length >= 3 && looksLikePortToken(cols[0])) {
        const [localPort, remoteDev, remotePort] = cols;
        out.push({
          localDevice,
          localIp,
          localPort: normalizePortName(localPort),
          remoteDevice: cleanDisplayDeviceName(remoteDev),
          remotePort: normalizePortName(remotePort),
          protocol: 'LLDP',
          vendor: 'huawei',
        });
      }
      continue;
    }

    if (mode === 'huawei-old-brief') {
      // Local Interface | Exptime(s) | Neighbor Interface | Neighbor Device
      if (cols.length >= 4 && /^\d+$/.test(cols[1])) {
        const [localPort, , remotePort, ...rest] = cols;
        out.push({
          localDevice,
          localIp,
          localPort: normalizePortName(localPort),
          remoteDevice: cleanDisplayDeviceName(rest.join(' ')),
          remotePort: normalizePortName(remotePort),
          protocol: 'LLDP',
          vendor: 'huawei',
        });
      }
      continue;
    }

    if (mode === 'juniper-lldp') {
      // Local Interface | Parent Interface | Chassis Id | Port info | System Name
      if (cols.length >= 5) {
        const localPort = cols[0];
        const chassisId = cols[2];
        const remotePort = cols[3];
        const sysName = cols.slice(4).join(' ');
        out.push({
          localDevice,
          localIp,
          localPort: normalizePortName(localPort),
          remoteDevice: cleanDisplayDeviceName(sysName),
          remotePort: normalizePortName(remotePort),
          remoteChassisId: chassisId,
          protocol: 'LLDP',
          vendor: 'juniper',
        });
      }
      continue;
    }

    if (mode === 'cisco-cdp') {
      // Wrapped single-token Device ID line
      if (cols.length === 1 && !/^\d+$/.test(cols[0])) {
        pendingWrappedDevice = cols[0];
        continue;
      }
      const effectiveLine = pendingWrappedDevice ? `${pendingWrappedDevice} ${line}` : line;
      pendingWrappedDevice = null;
      // Match: <DevID> <LocalIf (may have space like "Gig 1/0/24")> <Holdtime int> <Cap letters> <Platform> <PortID (may have space like "Gig 1/0/1")>
      const m = effectiveLine.match(
        /^(\S+)\s+((?:Gig|Ten|Fas|Eth|Port|Ser|Mgmt|Gi|Te|Fa|Fo|Hu|Po)[A-Za-z\-]*\s*[\d/.\-:]+)\s+(\d{1,4})\s+((?:[RBTISHPMCr]\s+)*[RBTISHPMCr]?)\s*(\S+)\s+((?:Gig|Ten|Fas|Eth|Port|Ser|Mgmt|Gi|Te|Fa|Fo|Hu|Po)[A-Za-z\-]*\s*[\d/.\-:]+|\S+)$/i,
      );
      if (m) {
        out.push({
          localDevice,
          localIp,
          localPort: normalizePortName(m[2]),
          remoteDevice: cleanDisplayDeviceName(m[1]),
          remotePort: normalizePortName(m[6]),
          remotePlatform: m[5],
          protocol: 'CDP',
          vendor: vendorHint === 'ruijie' ? 'ruijie' : 'cisco',
        });
      }
      continue;
    }

    if (mode === 'cisco-lldp') {
      if (cols.length === 1 && !/^\d+$/.test(cols[0])) {
        pendingWrappedDevice = cols[0];
        continue;
      }
      const effectiveLine = pendingWrappedDevice ? `${pendingWrappedDevice} ${line}` : line;
      pendingWrappedDevice = null;
      // Device ID | Local Intf | Hold-time | Capability | Port ID
      const m = effectiveLine.match(/^(\S+)\s+(\S+)\s+(\d{1,5})\s+([A-Za-z,\s-]*?)\s+(\S+)$/);
      if (m && looksLikePortToken(m[2])) {
        out.push({
          localDevice,
          localIp,
          localPort: normalizePortName(m[2]),
          remoteDevice: cleanDisplayDeviceName(m[1]),
          remotePort: normalizePortName(m[5]),
          protocol: 'LLDP',
          vendor: vendorHint === 'ruijie' ? 'ruijie' : 'cisco',
        });
      }
    }
  }

  return out;
}

/**
 * Parses arbitrary multi-vendor LLDP / CDP CLI outputs (single or multi-section)
 * into deduplicated structured neighbor records.
 */
export function parseNeighborText(
  rawText: string,
  opts?: { localDevice?: string; localIp?: string; vendorHint?: TopoVendor },
): ParseNeighborsResult {
  const cleaned = stripAnsiForParse(rawText);
  const detectedVendor =
    opts?.vendorHint && opts.vendorHint !== 'unknown'
      ? opts.vendorHint
      : detectVendorFromText(cleaned);
  const detectedLocalDevice = detectHostnameFromText(cleaned);
  const localDevice = cleanDisplayDeviceName(opts?.localDevice || detectedLocalDevice || 'LOCAL-DEVICE');
  const localIp = opts?.localIp?.trim() || undefined;
  const warnings: string[] = [];

  // Prefer verbose / detail blocks first because they include Management IP & Platform
  const verboseRecords: NeighborRecord[] = [
    ...parseH3cVerbose(cleaned, localDevice, localIp),
    ...parseHuaweiVerbose(cleaned, localDevice, localIp),
    ...parseCiscoCdpDetail(cleaned, localDevice, localIp),
    ...parseCiscoLldpDetail(cleaned, localDevice, localIp),
    ...parseLinuxLldpctl(cleaned, localDevice, localIp),
  ];

  const tabularRecords = parseTabularNeighbors(cleaned, localDevice, localIp, detectedVendor);

  // Merge: keep verbose records and supplement any missing (localPort, remoteDevice) from tabular.
  // Also deduplicate placeholder/MAC-only tabular rows that share the same (localDevice, localPort)
  // and remoteChassisId or remotePort with a richer verbose record.
  const merged: NeighborRecord[] = [];
  const seen = new Map<string, number>();
  const seenByPortChassis = new Map<string, number>();
  const seenByPortRemotePort = new Map<string, number>();

  const isWeakDeviceName = (name: string): boolean =>
    isPlaceholderToken(name) || isMacLikeIdentifier(name);

  const pushOrEnrich = (rec: NeighborRecord) => {
    if (isPlaceholderToken(rec.remoteDevice)) return;
    const basePrefix = `${canonicalDeviceId(rec.localDevice)}|${rec.localPort.toLowerCase()}`;
    const exactKey = `${basePrefix}|${canonicalDeviceId(rec.remoteDevice)}`;
    const chassisKey = rec.remoteChassisId
      ? `${basePrefix}|chassis:${rec.remoteChassisId.trim().toLowerCase()}`
      : null;
    const rPortKey =
      rec.remotePort && rec.remotePort !== '—'
        ? `${basePrefix}|rport:${rec.remotePort.trim().toLowerCase()}`
        : null;

    let existingIdx = seen.get(exactKey);
    if (existingIdx === undefined && chassisKey) {
      existingIdx = seenByPortChassis.get(chassisKey);
    }
    if (existingIdx === undefined && rPortKey) {
      const candidateIdx = seenByPortRemotePort.get(rPortKey);
      if (candidateIdx !== undefined) {
        const cand = merged[candidateIdx];
        if (isWeakDeviceName(rec.remoteDevice) || isWeakDeviceName(cand.remoteDevice)) {
          existingIdx = candidateIdx;
        }
      }
    }

    if (existingIdx !== undefined) {
      const cur = merged[existingIdx];
      // Upgrade bare MAC / weak name if the new record carries a real hostname
      if (isWeakDeviceName(cur.remoteDevice) && !isWeakDeviceName(rec.remoteDevice)) {
        cur.remoteDevice = rec.remoteDevice;
        seen.set(exactKey, existingIdx);
      }
      if (!cur.remoteIp && rec.remoteIp) cur.remoteIp = rec.remoteIp;
      if (!cur.remotePlatform && rec.remotePlatform) cur.remotePlatform = rec.remotePlatform;
      if (!cur.remoteChassisId && rec.remoteChassisId) {
        cur.remoteChassisId = rec.remoteChassisId;
        if (chassisKey) seenByPortChassis.set(chassisKey, existingIdx);
      }
      if ((cur.remotePort === '—' || !looksLikePortToken(cur.remotePort)) && looksLikePortToken(rec.remotePort)) {
        cur.remotePort = rec.remotePort;
      }
      return;
    }

    const idx = merged.length;
    seen.set(exactKey, idx);
    if (chassisKey) seenByPortChassis.set(chassisKey, idx);
    if (rPortKey) seenByPortRemotePort.set(rPortKey, idx);
    merged.push({ ...rec });
  };

  for (const r of verboseRecords) pushOrEnrich(r);
  for (const r of tabularRecords) pushOrEnrich(r);

  if (merged.length === 0 && cleaned.trim().length > 0) {
    warnings.push(
      '未在文本中识别到标准 LLDP / CDP 邻居记录；请确认命令包含表头（如 display lldp neighbor brief / display lldp neighbor-information list / show cdp neighbors detail）。',
    );
  }

  const protocolHint: TopoProtocol = merged.some((r) => r.protocol === 'CDP')
    ? 'CDP'
    : 'LLDP';

  return {
    detectedVendor,
    detectedLocalDevice,
    protocolHint,
    neighbors: merged,
    warnings,
  };
}

/** Recommended vendor read-only LLDP/CDP query commands for Terminal 1-click capture. */
export function getNeighborQueryCommands(vendor: TopoVendor): {
  disablePaging?: string;
  commands: string[];
  label: string;
} {
  switch (vendor) {
    case 'h3c':
      return {
        disablePaging: 'screen-length disable',
        commands: ['display lldp neighbor-information verbose', 'display lldp neighbor-information list'],
        label: '华三 Comware (LLDP)',
      };
    case 'huawei':
      return {
        disablePaging: 'screen-length 0 temporary',
        commands: ['display lldp neighbor brief', 'display lldp neighbor'],
        label: '华为 VRP (LLDP)',
      };
    case 'cisco':
      return {
        disablePaging: 'terminal length 0',
        commands: ['show cdp neighbors detail', 'show lldp neighbors detail'],
        label: '思科 IOS/NX-OS (CDP + LLDP)',
      };
    case 'ruijie':
      return {
        disablePaging: 'terminal length 0',
        commands: ['show lldp neighbors detail', 'show lldp neighbors'],
        label: '锐捷 RGOS (LLDP)',
      };
    case 'juniper':
      return {
        disablePaging: 'set cli screen-length 0',
        commands: ['show lldp neighbors'],
        label: 'Juniper Junos (LLDP)',
      };
    case 'linux':
      return {
        commands: ['lldpctl'],
        label: 'Linux (lldpctl)',
      };
    default:
      return {
        commands: ['display lldp neighbor-information list', 'display lldp neighbor brief', 'show lldp neighbors'],
        label: '自动探测 (LLDP / CDP)',
      };
  }
}

// =============================================================================
// Topology Graph Builder & Layout Engine
// =============================================================================

export interface SeedNodeMeta {
  label: string;
  mgmtIp?: string;
  vendor?: TopoVendor;
  platform?: string;
  role?: TopoRole;
  discoveredVia?: TopologyNode['discoveredVia'];
  depth?: number;
}

export function buildTopologyGraph(
  records: NeighborRecord[],
  seedNodes: SeedNodeMeta[] = [],
  existingGraph?: TopologyGraph | null,
): TopologyGraph {
  const nodeMap = new Map<string, TopologyNode>();
  const ipToNodeId = new Map<string, string>();

  // Preserve manual coordinates & existing nodes when merging incrementally
  if (existingGraph) {
    for (const n of existingGraph.nodes) {
      nodeMap.set(n.id, { ...n });
      if (n.mgmtIp) ipToNodeId.set(n.mgmtIp, n.id);
    }
  }

  const upsertNode = (
    rawName: string,
    patch: Partial<Omit<TopologyNode, 'id' | 'x' | 'y'>>,
  ): string => {
    const label = cleanDisplayDeviceName(rawName) || patch.mgmtIp || 'UNKNOWN';
    let id = canonicalDeviceId(label);
    // If another node already owns this mgmtIp and the new label IS that IP, merge into the named node!
    if (patch.mgmtIp && ipToNodeId.has(patch.mgmtIp)) {
      const existingByIp = ipToNodeId.get(patch.mgmtIp)!;
      if (isIpv4(label) || existingByIp === id) {
        id = existingByIp;
      }
    } else if (isIpv4(label) && ipToNodeId.has(label)) {
      id = ipToNodeId.get(label)!;
    }

    const prev = nodeMap.get(id);
    if (prev) {
      if (isIpv4(prev.label) && !isIpv4(label)) prev.label = label;
      if (!prev.mgmtIp && patch.mgmtIp) {
        prev.mgmtIp = patch.mgmtIp;
        ipToNodeId.set(patch.mgmtIp, id);
      }
      if (prev.vendor === 'unknown' && patch.vendor && patch.vendor !== 'unknown') {
        prev.vendor = patch.vendor;
      }
      if (!prev.platform && patch.platform) prev.platform = patch.platform;
      if (patch.depth !== undefined && patch.depth < prev.depth) prev.depth = patch.depth;
      if (patch.discoveredVia === 'seed') prev.discoveredVia = 'seed';
      return id;
    }

    const created: TopologyNode = {
      id,
      label,
      mgmtIp: patch.mgmtIp || (isIpv4(label) ? label : undefined),
      vendor: patch.vendor || 'unknown',
      role: patch.role || 'unknown',
      platform: patch.platform,
      discoveredVia: patch.discoveredVia || 'lldp',
      depth: patch.depth ?? 1,
      x: 0,
      y: 0,
    };
    nodeMap.set(id, created);
    if (created.mgmtIp) ipToNodeId.set(created.mgmtIp, id);
    return id;
  };

  for (const s of seedNodes) {
    upsertNode(s.label, {
      mgmtIp: s.mgmtIp,
      vendor: s.vendor,
      platform: s.platform,
      role: s.role,
      discoveredVia: s.discoveredVia || 'seed',
      depth: s.depth ?? 0,
    });
  }

  // Deduplicate reciprocal links (A:p1 -> B:p2 === B:p2 -> A:p1)
  const linkMap = new Map<string, TopologyLink>();

  if (existingGraph) {
    for (const l of existingGraph.links) {
      linkMap.set(l.id, { ...l });
    }
  }

  for (const rec of records) {
    const srcId = upsertNode(rec.localDevice, {
      mgmtIp: rec.localIp,
      vendor: rec.vendor,
      discoveredVia: rec.protocol.startsWith('SNMP') ? 'snmp' : 'seed',
      depth: 0,
    });
    const srcNode = nodeMap.get(srcId)!;
    const dstId = upsertNode(rec.remoteDevice, {
      mgmtIp: rec.remoteIp,
      vendor: rec.remotePlatform ? detectVendorFromText(rec.remotePlatform) : 'unknown',
      platform: rec.remotePlatform,
      discoveredVia: rec.protocol === 'CDP' || rec.protocol === 'SNMP-CDP' ? 'cdp' : 'lldp',
      depth: srcNode.depth + 1,
    });

    if (srcId === dstId) continue;

    const pSrc = normalizePortName(rec.localPort);
    const pDst = normalizePortName(rec.remotePort);

    // Canonical direction: lexicographically smaller nodeId is `source`
    const flip = srcId > dstId;
    const a = flip ? dstId : srcId;
    const b = flip ? srcId : dstId;
    const portA = flip ? pDst : pSrc;
    const portB = flip ? pSrc : pDst;

    const edgeKey = `${a}|${portA.toLowerCase()}<->${b}|${portB.toLowerCase()}`;
    const reverseKeyLoose = Array.from(linkMap.values()).find(
      (l) =>
        l.source === a &&
        l.target === b &&
        ((l.sourcePort.toLowerCase() === portA.toLowerCase() &&
          (l.targetPort === '—' || portB === '—' || l.targetPort.toLowerCase() === portB.toLowerCase())) ||
          (l.targetPort.toLowerCase() === portB.toLowerCase() && (l.sourcePort === '—' || portA === '—'))),
    );

    if (reverseKeyLoose) {
      if (reverseKeyLoose.sourcePort === '—' && portA !== '—') reverseKeyLoose.sourcePort = portA;
      if (reverseKeyLoose.targetPort === '—' && portB !== '—') reverseKeyLoose.targetPort = portB;
      const spd = inferLinkSpeed(reverseKeyLoose.sourcePort, reverseKeyLoose.targetPort);
      reverseKeyLoose.speedHint = spd.speedHint;
      reverseKeyLoose.isAggregate = spd.isAggregate;
      continue;
    }

    if (!linkMap.has(edgeKey)) {
      const { speedHint, isAggregate } = inferLinkSpeed(portA, portB);
      linkMap.set(edgeKey, {
        id: edgeKey,
        source: a,
        target: b,
        sourcePort: portA,
        targetPort: portB,
        protocol: rec.protocol,
        speedHint,
        isAggregate,
        parallelIndex: 0,
        parallelTotal: 1,
      });
    }
  }

  // Compute node degree & infer roles for nodes with `role === 'unknown'`
  const deg = new Map<string, number>();
  const links = Array.from(linkMap.values());
  for (const l of links) {
    deg.set(l.source, (deg.get(l.source) ?? 0) + 1);
    deg.set(l.target, (deg.get(l.target) ?? 0) + 1);
  }

  const nodes = Array.from(nodeMap.values());
  for (const n of nodes) {
    if (n.role === 'unknown') {
      n.role = inferDeviceRole(n.label, n.platform || '', deg.get(n.id) ?? 1);
    }
  }

  // Group parallel links between the same pair of nodes so SVG curves separate cleanly
  const pairGroups = new Map<string, TopologyLink[]>();
  for (const l of links) {
    const pk = `${l.source}::${l.target}`;
    const arr = pairGroups.get(pk) ?? [];
    arr.push(l);
    pairGroups.set(pk, arr);
  }
  for (const arr of pairGroups.values()) {
    arr.forEach((l, idx) => {
      l.parallelIndex = idx;
      l.parallelTotal = arr.length;
    });
  }

  const graph: TopologyGraph = {
    nodes,
    links,
    updatedAt: new Date().toLocaleTimeString('zh-CN', { hour12: false }),
  };

  const needsLayout = nodes.some((n) => n.x === 0 && n.y === 0);
  return needsLayout ? layoutTopologyGraph(graph, 'hierarchical') : graph;
}

const ROLE_TIER: Record<TopoRole, number> = {
  router: 0,
  firewall: 0,
  core: 1,
  aggregation: 2,
  access: 3,
  ap: 4,
  server: 4,
  unknown: 3,
};

export function layoutTopologyGraph(
  graph: TopologyGraph,
  mode: 'hierarchical' | 'radial' = 'hierarchical',
): TopologyGraph {
  const nodes = graph.nodes.map((n) => ({ ...n }));
  if (nodes.length === 0) return { ...graph, nodes };

  if (mode === 'radial') {
    const cx = 560;
    const cy = 360;
    const sorted = [...nodes].sort((a, b) => ROLE_TIER[a.role] - ROLE_TIER[b.role] || a.label.localeCompare(b.label));
    if (sorted.length === 1) {
      sorted[0].x = cx;
      sorted[0].y = cy;
    } else {
      const centerCount = Math.min(2, sorted.filter((n) => ROLE_TIER[n.role] <= 1).length || 1);
      const inner = sorted.slice(0, centerCount);
      const outer = sorted.slice(centerCount);
      inner.forEach((n, idx) => {
        if (inner.length === 1) {
          n.x = cx;
          n.y = cy;
        } else {
          n.x = cx + (idx === 0 ? -110 : 110);
          n.y = cy;
        }
      });
      const radius = Math.max(220, Math.min(340, outer.length * 36));
      outer.forEach((n, idx) => {
        const angle = (2 * Math.PI * idx) / outer.length - Math.PI / 2;
        n.x = Math.round(cx + radius * Math.cos(angle));
        n.y = Math.round(cy + radius * Math.sin(angle));
      });
    }
    const byId = new Map(sorted.map((n) => [n.id, n]));
    return { ...graph, nodes: nodes.map((n) => byId.get(n.id) ?? n) };
  }

  // Hierarchical NOC tier layout (Router/FW -> Core -> Aggregation -> Access -> AP/Server)
  const tiers = new Map<number, TopologyNode[]>();
  for (const n of nodes) {
    const t = ROLE_TIER[n.role] ?? 3;
    const arr = tiers.get(t) ?? [];
    arr.push(n);
    tiers.set(t, arr);
  }

  const activeTiers = Array.from(tiers.keys()).sort((a, b) => a - b);
  const canvasWidth = Math.max(1080, Math.max(...Array.from(tiers.values()).map((a) => a.length)) * 210 + 160);
  const tierSpacing = 175;
  const topMargin = 90;

  activeTiers.forEach((tierKey, rowIdx) => {
    const row = tiers.get(tierKey)!;
    row.sort((a, b) => a.label.localeCompare(b.label));
    const stepX = canvasWidth / (row.length + 1);
    row.forEach((n, colIdx) => {
      n.x = Math.round(stepX * (colIdx + 1));
      n.y = Math.round(topMargin + rowIdx * tierSpacing);
    });
  });

  return { ...graph, nodes };
}

// =============================================================================
// Privacy Masking & Multi-Format Exporters (Mermaid / Draw.io / SVG)
// =============================================================================

function maskTopoIp(ip: string | undefined, privacy: boolean): string {
  if (!ip) return '';
  if (!privacy) return ip;
  const parts = ip.split('.');
  if (parts.length === 4) return `${parts[0]}.${parts[1]}.*.*`;
  return '***';
}

function escapeXml(s: string): string {
  return s
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

export function exportTopologyMermaid(graph: TopologyGraph, privacy = false): string {
  const lines: string[] = ['graph TD'];
  const idMap = new Map<string, string>();
  graph.nodes.forEach((n, idx) => {
    const safeId = `N${idx + 1}`;
    idMap.set(n.id, safeId);
    const ipPart = n.mgmtIp ? `<br/>${maskTopoIp(n.mgmtIp, privacy)}` : '';
    const safeLabel = n.label.replace(/"/g, "'");
    if (n.role === 'firewall') {
      lines.push(`  ${safeId}{{"${safeLabel}${ipPart}"}}`);
    } else if (n.role === 'core' || n.role === 'router') {
      lines.push(`  ${safeId}["${safeLabel}${ipPart}"]`);
    } else {
      lines.push(`  ${safeId}("${safeLabel}${ipPart}")`);
    }
  });
  for (const l of graph.links) {
    const a = idMap.get(l.source);
    const b = idMap.get(l.target);
    if (!a || !b) continue;
    const lbl = `${l.sourcePort} ↔ ${l.targetPort}`.replace(/"/g, "'");
    const connector = l.speedHint === '10G' || l.speedHint === '40G' || l.speedHint === '100G' ? '===' : '---';
    lines.push(`  ${a} ${connector}|"${lbl}"| ${b}`);
  }
  return lines.join('\n');
}

export function exportTopologyDrawioXml(graph: TopologyGraph, privacy = false): string {
  const roleFill: Record<TopoRole, { fill: string; stroke: string }> = {
    router: { fill: '#ede9fe', stroke: '#7c3aed' },
    firewall: { fill: '#fee2e2', stroke: '#dc2626' },
    core: { fill: '#dbeafe', stroke: '#2563eb' },
    aggregation: { fill: '#e0f2fe', stroke: '#0284c7' },
    access: { fill: '#dcfce7', stroke: '#16a34a' },
    ap: { fill: '#fef3c7', stroke: '#d97706' },
    server: { fill: '#f1f5f9', stroke: '#475569' },
    unknown: { fill: '#f8fafc', stroke: '#64748b' },
  };

  const cells: string[] = [
    '<mxCell id="0" />',
    '<mxCell id="1" parent="0" />',
  ];

  const cellIdMap = new Map<string, string>();
  graph.nodes.forEach((n, idx) => {
    const cid = `node_${idx + 2}`;
    cellIdMap.set(n.id, cid);
    const st = roleFill[n.role] || roleFill.unknown;
    const ipStr = n.mgmtIp ? `&#xa;${escapeXml(maskTopoIp(n.mgmtIp, privacy))}` : '';
    const value = `${escapeXml(n.label)}${ipStr}`;
    const style = `rounded=1;whiteSpace=wrap;html=1;fillColor=${st.fill};strokeColor=${st.stroke};strokeWidth=2;fontSize=12;fontStyle=1;`;
    cells.push(
      `<mxCell id="${cid}" value="${value}" style="${style}" vertex="1" parent="1"><mxGeometry x="${Math.round(n.x - 75)}" y="${Math.round(n.y - 28)}" width="150" height="56" as="geometry" /></mxCell>`,
    );
  });

  graph.links.forEach((l, idx) => {
    const src = cellIdMap.get(l.source);
    const dst = cellIdMap.get(l.target);
    if (!src || !dst) return;
    const eid = `edge_${idx + 1000}`;
    const label = escapeXml(`${l.sourcePort} ↔ ${l.targetPort}`);
    const strokeWidth = l.speedHint === '40G' || l.speedHint === '100G' ? 3 : l.speedHint === '10G' || l.speedHint === '25G' ? 2 : 1.5;
    const strokeColor = l.speedHint === '40G' || l.speedHint === '100G' ? '#7c3aed' : l.speedHint === '10G' || l.speedHint === '25G' ? '#2563eb' : '#64748b';
    const style = `endArrow=none;html=1;rounded=1;strokeColor=${strokeColor};strokeWidth=${strokeWidth};fontSize=10;labelBackgroundColor=#ffffff;`;
    cells.push(
      `<mxCell id="${eid}" value="${label}" style="${style}" edge="1" parent="1" source="${src}" target="${dst}"><mxGeometry relative="1" as="geometry" /></mxCell>`,
    );
  });

  return [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<mxfile host="NetPulse" modified="2026-12-28T00:00:00.000Z" agent="NetPulse v3.5.0" version="24.0.0">',
    '  <diagram id="netpulse-topology" name="Network Topology">',
    '    <mxGraphModel dx="1200" dy="800" grid="1" gridSize="10" guides="1" tooltips="1" connect="1" arrows="1" fold="1" page="1" pageScale="1" pageWidth="1600" pageHeight="1000">',
    '      <root>',
    ...cells.map((c) => `        ${c}`),
    '      </root>',
    '    </mxGraphModel>',
    '  </diagram>',
    '</mxfile>',
  ].join('\n');
}

export function exportTopologySvg(
  graph: TopologyGraph,
  opts: { dark?: boolean; showPorts?: boolean; showIps?: boolean; privacy?: boolean } = {},
): string {
  const dark = opts.dark === true;
  const showPorts = opts.showPorts !== false;
  const showIps = opts.showIps !== false;
  const privacy = opts.privacy === true;

  if (graph.nodes.length === 0) {
    return '<svg xmlns="http://www.w3.org/2000/svg" width="800" height="400"></svg>';
  }

  const xs = graph.nodes.map((n) => n.x);
  const ys = graph.nodes.map((n) => n.y);
  const minX = Math.min(...xs) - 130;
  const maxX = Math.max(...xs) + 130;
  const minY = Math.min(...ys) - 90;
  const maxY = Math.max(...ys) + 90;
  const width = Math.max(820, Math.round(maxX - minX));
  const height = Math.max(520, Math.round(maxY - minY));

  const bg = dark ? '#0b1220' : '#f8fafc';
  const cardBg = dark ? '#162033' : '#ffffff';
  const ink = dark ? '#f1f5f9' : '#0f172a';
  const muted = dark ? '#94a3b8' : '#475569';
  const labelBg = dark ? '#0f172a' : '#ffffff';

  const roleColor: Record<TopoRole, string> = {
    router: '#8b5cf6',
    firewall: '#ef4444',
    core: '#2563eb',
    aggregation: '#0ea5e9',
    access: '#10b981',
    ap: '#f59e0b',
    server: '#64748b',
    unknown: '#64748b',
  };

  const nodeById = new Map(graph.nodes.map((n) => [n.id, n]));
  const linkEls: string[] = [];

  for (const l of graph.links) {
    const a = nodeById.get(l.source);
    const b = nodeById.get(l.target);
    if (!a || !b) continue;
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    const dist = Math.hypot(dx, dy) || 1;
    const offset = l.parallelTotal > 1 ? (l.parallelIndex - (l.parallelTotal - 1) / 2) * 34 : 0;
    const nx = (-dy / dist) * offset;
    const ny = (dx / dist) * offset;
    const cx = (a.x + b.x) / 2 + nx;
    const cy = (a.y + b.y) / 2 + ny;

    const stroke =
      l.speedHint === '100G' || l.speedHint === '40G'
        ? '#8b5cf6'
        : l.speedHint === '10G' || l.speedHint === '25G'
          ? '#2563eb'
          : l.speedHint === '100M'
            ? '#f59e0b'
            : dark
              ? '#64748b'
              : '#94a3b8';
    const sw =
      l.speedHint === '100G' || l.speedHint === '40G'
        ? 3.2
        : l.speedHint === '10G' || l.speedHint === '25G'
          ? 2.4
          : 1.8;

    linkEls.push(
      `<path d="M ${a.x} ${a.y} Q ${cx} ${cy} ${b.x} ${b.y}" fill="none" stroke="${stroke}" stroke-width="${sw}" ${l.isAggregate ? 'stroke-dasharray="7 3"' : ''} />`,
    );
    if (showPorts) {
      const txt = escapeXml(`${l.sourcePort} ↔ ${l.targetPort}`);
      const estW = Math.max(54, txt.length * 6.2 + 10);
      const lx = (a.x + 2 * cx + b.x) / 4;
      const ly = (a.y + 2 * cy + b.y) / 4;
      linkEls.push(
        `<rect x="${Math.round(lx - estW / 2)}" y="${Math.round(ly - 9)}" width="${Math.round(estW)}" height="18" rx="4" fill="${labelBg}" stroke="${stroke}" stroke-width="0.8" opacity="0.95" />`,
        `<text x="${Math.round(lx)}" y="${Math.round(ly + 3.5)}" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="10" fill="${ink}">${txt}</text>`,
      );
    }
  }

  const nodeEls: string[] = [];
  for (const n of graph.nodes) {
    const accent = roleColor[n.role] || '#64748b';
    const ipLine = showIps && n.mgmtIp ? maskTopoIp(n.mgmtIp, privacy) : '';
    nodeEls.push(
      `<g transform="translate(${n.x}, ${n.y})">`,
      `  <rect x="-78" y="-28" width="156" height="56" rx="10" fill="${cardBg}" stroke="${accent}" stroke-width="2" />`,
      `  <rect x="-78" y="-28" width="6" height="56" rx="3" fill="${accent}" />`,
      `  <text x="4" y="${ipLine ? -4 : 4}" text-anchor="middle" font-family="-apple-system,BlinkMacSystemFont,Segoe UI,sans-serif" font-size="12" font-weight="700" fill="${ink}">${escapeXml(n.label.slice(0, 20))}</text>`,
      ipLine
        ? `  <text x="4" y="14" text-anchor="middle" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="10.5" fill="${muted}">${escapeXml(ipLine)}</text>`
        : '',
      `</g>`,
    );
  }

  return [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="${minX} ${minY} ${width} ${height}" width="${width}" height="${height}">`,
    `  <rect x="${minX}" y="${minY}" width="${width}" height="${height}" fill="${bg}" />`,
    ...linkEls.map((e) => `  ${e}`),
    ...nodeEls.filter(Boolean).map((e) => `  ${e}`),
    '</svg>',
  ].join('\n');
}

// =============================================================================
// Built-in Demo Enterprise Campus Topology (RFC 1918 Lab Sample)
// =============================================================================

export const DEMO_LLDP_SAMPLE_TEXT = `<SW-CORE-01>display lldp neighbor-information list
System Name          Local Interface        Chassis ID          Port ID
FW-EDGE-01           XGE1/0/49              44a1-9100-0001      XGE1/0/1
FW-EDGE-02           XGE1/0/50              44a1-9100-0002      XGE1/0/1
SW-CORE-02           40GE1/0/51             3891-d500-0002      40GE1/0/51
SW-CORE-02           40GE1/0/52             3891-d500-0002      40GE1/0/52
SW-AGG-01            XGE1/0/1               3891-d500-0101      XGE1/0/49
SW-AGG-02            XGE1/0/2               3891-d500-0102      XGE1/0/49`;

export function buildDemoEnterpriseTopology(): TopologyGraph {
  const seeds: SeedNodeMeta[] = [
    { label: 'FW-EDGE-01', mgmtIp: '10.10.0.1', vendor: 'huawei', role: 'firewall', platform: 'USG6635E', depth: 0 },
    { label: 'FW-EDGE-02', mgmtIp: '10.10.0.2', vendor: 'huawei', role: 'firewall', platform: 'USG6635E', depth: 0 },
    { label: 'SW-CORE-01', mgmtIp: '10.10.0.11', vendor: 'h3c', role: 'core', platform: 'H3C S10508X', depth: 0 },
    { label: 'SW-CORE-02', mgmtIp: '10.10.0.12', vendor: 'h3c', role: 'core', platform: 'H3C S10508X', depth: 0 },
    { label: 'SW-AGG-01', mgmtIp: '10.10.1.1', vendor: 'h3c', role: 'aggregation', platform: 'H3C S6850', depth: 1 },
    { label: 'SW-AGG-02', mgmtIp: '10.10.1.2', vendor: 'huawei', role: 'aggregation', platform: 'Huawei S5735', depth: 1 },
    { label: 'SW-ACC-1F', mgmtIp: '10.10.2.11', vendor: 'h3c', role: 'access', platform: 'H3C S5130S', depth: 2 },
    { label: 'SW-ACC-2F', mgmtIp: '10.10.2.12', vendor: 'cisco', role: 'access', platform: 'Cisco C9200L', depth: 2 },
    { label: 'SW-ACC-3F', mgmtIp: '10.10.2.13', vendor: 'ruijie', role: 'access', platform: 'RG-S2910', depth: 2 },
    { label: 'AP-2F-01', mgmtIp: '10.10.3.21', vendor: 'h3c', role: 'ap', platform: 'WA6520', depth: 3 },
    { label: 'SRV-NOC-01', mgmtIp: '10.10.10.10', vendor: 'linux', role: 'server', platform: 'Ubuntu 24.04', depth: 2 },
  ];

  const records: NeighborRecord[] = [
    { localDevice: 'SW-CORE-01', localIp: '10.10.0.11', localPort: 'XGE1/0/49', remoteDevice: 'FW-EDGE-01', remoteIp: '10.10.0.1', remotePort: 'XGE1/0/1', protocol: 'LLDP', vendor: 'h3c' },
    { localDevice: 'SW-CORE-02', localIp: '10.10.0.12', localPort: 'XGE1/0/49', remoteDevice: 'FW-EDGE-02', remoteIp: '10.10.0.2', remotePort: 'XGE1/0/1', protocol: 'LLDP', vendor: 'h3c' },
    { localDevice: 'SW-CORE-01', localIp: '10.10.0.11', localPort: '40GE1/0/51', remoteDevice: 'SW-CORE-02', remoteIp: '10.10.0.12', remotePort: '40GE1/0/51', protocol: 'LLDP', vendor: 'h3c' },
    { localDevice: 'SW-CORE-01', localIp: '10.10.0.11', localPort: '40GE1/0/52', remoteDevice: 'SW-CORE-02', remoteIp: '10.10.0.12', remotePort: '40GE1/0/52', protocol: 'LLDP', vendor: 'h3c' },
    { localDevice: 'SW-CORE-01', localIp: '10.10.0.11', localPort: 'XGE1/0/1', remoteDevice: 'SW-AGG-01', remoteIp: '10.10.1.1', remotePort: 'XGE1/0/49', protocol: 'LLDP', vendor: 'h3c' },
    { localDevice: 'SW-CORE-02', localIp: '10.10.0.12', localPort: 'XGE1/0/1', remoteDevice: 'SW-AGG-01', remoteIp: '10.10.1.1', remotePort: 'XGE1/0/50', protocol: 'LLDP', vendor: 'h3c' },
    { localDevice: 'SW-CORE-01', localIp: '10.10.0.11', localPort: 'XGE1/0/2', remoteDevice: 'SW-AGG-02', remoteIp: '10.10.1.2', remotePort: 'XGE0/0/1', protocol: 'LLDP', vendor: 'h3c' },
    { localDevice: 'SW-CORE-02', localIp: '10.10.0.12', localPort: 'XGE1/0/2', remoteDevice: 'SW-AGG-02', remoteIp: '10.10.1.2', remotePort: 'XGE0/0/2', protocol: 'LLDP', vendor: 'h3c' },
    { localDevice: 'SW-AGG-01', localIp: '10.10.1.1', localPort: 'XGE1/0/1', remoteDevice: 'SW-ACC-1F', remoteIp: '10.10.2.11', remotePort: 'XGE1/0/49', protocol: 'LLDP', vendor: 'h3c' },
    { localDevice: 'SW-AGG-01', localIp: '10.10.1.1', localPort: 'XGE1/0/2', remoteDevice: 'SW-ACC-2F', remoteIp: '10.10.2.12', remotePort: 'XGE1/1/1', protocol: 'CDP', vendor: 'cisco' },
    { localDevice: 'SW-AGG-02', localIp: '10.10.1.2', localPort: 'XGE0/0/3', remoteDevice: 'SW-ACC-3F', remoteIp: '10.10.2.13', remotePort: 'XGE0/49', protocol: 'LLDP', vendor: 'huawei' },
    { localDevice: 'SW-ACC-2F', localIp: '10.10.2.12', localPort: 'GE1/0/12', remoteDevice: 'AP-2F-01', remoteIp: '10.10.3.21', remotePort: 'GE0/0', protocol: 'LLDP', vendor: 'cisco' },
    { localDevice: 'SW-AGG-02', localIp: '10.10.1.2', localPort: 'GE0/0/24', remoteDevice: 'SRV-NOC-01', remoteIp: '10.10.10.10', remotePort: 'eth0', protocol: 'LLDP', vendor: 'huawei' },
  ];

  return buildTopologyGraph(records, seeds);
}

import type { ModuleId, ToolModule, WebToolMeta } from '../data/tools';

export type Locale = 'zh-CN' | 'en';
export type UiDensity = 'comfortable' | 'compact';

export interface LocalizedTextPair {
  title: string;
  shortTitle?: string;
  subtitle: string;
  modeLabel?: string;
}

export const MODULE_EN_MAP: Record<ModuleId, LocalizedTextPair> = {
  diag: {
    title: 'Connectivity & Speed',
    shortTitle: 'Diagnostics',
    subtitle: 'ICMP/TCPing/MTR, 10s full-link checkup, iperf3 bench, HTTP waterfall, Path MTU & TWAMP',
  },
  scan: {
    title: 'Discovery & Scanning',
    shortTitle: 'Discovery',
    subtitle: 'LAN ARP scan, TCP port scan, IP matrix heatmap, local routes/ports, Wi-Fi channels & mDNS',
  },
  ops: {
    title: 'NetOps & Cutover',
    shortTitle: 'NetOps',
    subtitle: 'Multi-protocol terminal (SSH/SFTP/Telnet/Serial), cutover checklists, SNMP, config Diff/Lint & editor',
  },
  debug: {
    title: 'Capture & Protocol Debug',
    shortTitle: 'Capture',
    subtitle: 'NetPulse Shark live/SSH/PCAP analyzer, local HTTP proxy, HAR viewer, raw Socket & API/WS debug',
  },
  domain: {
    title: 'DNS & Certificates',
    shortTitle: 'DNS / TLS',
    subtitle: 'Multi-resolver DoH diff, SSL/TLS chain audit, IP Geo/ASN batch lookup, RDAP & ICP lookup',
  },
  calc: {
    title: 'Calculators & Reference',
    shortTitle: 'Calculators',
    subtitle: 'CIDR/VLSM subnetting, IP/MAC converter, bandwidth/MTU, optical power, codec pipeline & vendor CLI',
  },
};

export const TOOL_EN_MAP: Record<string, LocalizedTextPair> = {
  'site-check': { title: 'Site / AI Reachability', shortTitle: 'Site Check', subtitle: 'Direct browser reachability probes for Google, GitHub, AI services and custom URLs', modeLabel: 'Local Browser' },
  speedtest: { title: 'Public Speedtest', shortTitle: 'Speedtest', subtitle: 'Measure latency, jitter and download throughput via CORS speed nodes', modeLabel: 'Local Browser' },
  dns: { title: 'Multi-Source DNS Diff', shortTitle: 'DNS Diff', subtitle: 'Query AliDNS, DNSPod, Cloudflare & Google DoH in parallel to spot split-DNS differences', modeLabel: 'Local Browser' },
  'ip-geo': { title: 'IP Geo & ASN Lookup', shortTitle: 'IP Geo', subtitle: 'Single or batch IPv4 / IPv6 geolocation, ISP and ASN lookup', modeLabel: 'Online' },
  whois: { title: 'RDAP Domain Lookup', shortTitle: 'RDAP', subtitle: 'Standards-based RDAP registration, nameservers and expiry lookup', modeLabel: 'Online' },
  icp: { title: 'ICP Filing Lookup', shortTitle: 'ICP Lookup', subtitle: 'Query domain ICP registration records with configurable provider templates', modeLabel: 'Online' },
  'api-debug': { title: 'REST API Debugger', shortTitle: 'API Debug', subtitle: 'REST requests with Params, Headers, Body, Auth, history and cURL export', modeLabel: 'CORS / Native' },
  har: { title: 'HAR Traffic Analyzer', shortTitle: 'HAR Viewer', subtitle: 'Offline analysis of .har captures with status stats and domain waterfalls', modeLabel: 'Offline' },
  'ws-debug': { title: 'WebSocket Debugger', shortTitle: 'WS Debug', subtitle: 'Connect to ws:// and wss:// endpoints, send frames and inspect timelines', modeLabel: 'Local Browser' },
  regex: { title: 'Regex Workbench', shortTitle: 'Regex', subtitle: 'Live multi-color match highlight, capture groups, replacement preview & NetOps presets', modeLabel: 'Offline' },
  codec: { title: 'Codec, Crypto & Pipeline', shortTitle: 'Codec', subtitle: 'Multi-step recipe pipeline + Hash/HMAC, AES-GCM, Timestamp, UUID, Base64, URL & JWT', modeLabel: 'Offline' },
  subnet: { title: 'Subnet & IP Engineering', shortTitle: 'Subnet', subtitle: 'IPv4/IPv6 CIDR, VLSM split, route overlap check, CIDR subtraction & batch ACL generator', modeLabel: 'Offline' },
  converter: { title: 'IP / MAC Converter', shortTitle: 'IP / MAC', subtitle: 'IPv4/IPv6/hex/binary conversions, OUI lookup and Cisco/Huawei MAC formatting', modeLabel: 'Offline' },
  bandwidth: { title: 'Bandwidth, MTU & Transfer', shortTitle: 'Bandwidth', subtitle: 'Transfer time, throughput units and TCP BDP / MSS / MTU calculation', modeLabel: 'Offline' },
  reference: { title: 'Ports, HTTP & Cheat Sheet', shortTitle: 'Reference', subtitle: 'Common TCP/UDP ports, HTTP status codes, CIDR table and DNS record reference', modeLabel: 'Offline' },
  'config-diff': { title: 'Config Diff & Rollback', shortTitle: 'Config Diff', subtitle: 'Vendor-aware block alignment, side-by-side / unified diff, HTML report & rollback draft', modeLabel: 'Offline' },
  'config-lint': { title: 'Config Security Audit', shortTitle: 'Config Lint', subtitle: 'Offline multi-vendor baseline compliance checks with custom extension rule packs', modeLabel: 'Offline' },
  'vendor-cli': { title: 'Multi-Vendor CLI Lookup', shortTitle: 'Vendor CLI', subtitle: 'Side-by-side CLI equivalents across Huawei, H3C, Cisco, Ruijie, Juniper & firewalls', modeLabel: 'Offline' },
  'ops-calc': { title: 'Cron & Config Formatter', shortTitle: 'Cron / YAML', subtitle: 'Cron next-run simulator, JSON / YAML / TOML converter and validation', modeLabel: 'Offline' },
  optical: { title: 'Optical Power & Budget', shortTitle: 'Optical', subtitle: 'dBm ↔ mW conversion, fiber attenuation link budget & transceiver threshold check', modeLabel: 'Offline' },
  'lan-scan': { title: 'LAN Device Scanner', shortTitle: 'LAN Scan', subtitle: 'High-concurrency subnet scan discovering live hosts, open ports, MAC & OUI vendors', modeLabel: 'Native' },
  'port-scan': { title: 'TCP Port Scanner', shortTitle: 'Port Scan', subtitle: 'Concurrent TCP port scanning across presets, ranges and service banners', modeLabel: 'Native' },
  'sys-info': { title: 'Local Network & Routes', shortTitle: 'Local Net', subtitle: 'Host NICs, gateway, DNS, system proxy, routing table, listening ports & IP profiles', modeLabel: 'Native' },
  'tls-cert': { title: 'SSL / TLS Chain Inspector', shortTitle: 'TLS Cert', subtitle: 'Inspect full certificate chain, expiry countdown, SANs, SNI and custom origin IP', modeLabel: 'Native' },
  'http-timing': { title: 'HTTP Waterfall Timing', shortTitle: 'HTTP Timing', subtitle: 'Break down DNS, TCP, TLS, TTFB and download phases with custom origin IP override', modeLabel: 'Native' },
  'proxy-test': { title: 'Proxy Reachability Test', shortTitle: 'Proxy Test', subtitle: 'Verify HTTP, HTTPS and SOCKS5 proxy handshakes, exit IP and latency', modeLabel: 'Native' },
  monitor: { title: 'Background Outage Monitor', shortTitle: 'Monitor', subtitle: 'Continuous background ping/TCP checks with tray alerts, audio cues & Webhooks', modeLabel: 'Native' },
  'socket-debug': { title: 'Raw Socket Debugger', shortTitle: 'Socket', subtitle: 'TCP/UDP client & server with Hex/ASCII payload framing and cyclic transmission', modeLabel: 'Native' },
  pmtud: { title: 'Path MTU Discovery', shortTitle: 'Path MTU', subtitle: 'Binary-search DF-bit probing for 1500/9000 jumbo frames and recommended TCP MSS', modeLabel: 'Native' },
  wol: { title: 'Wake-on-LAN (WoL)', shortTitle: 'WoL', subtitle: 'Send Magic Packets over broadcast or directed subnet addresses', modeLabel: 'Native' },
  'service-discovery': { title: 'mDNS / SSDP / Rogue DHCP', shortTitle: 'Service Scan', subtitle: 'Discover LAN Bonjour/UPnP devices and detect unauthorized DHCP servers', modeLabel: 'Native' },
  'ip-matrix': { title: 'IP Asset Matrix Heatmap', shortTitle: 'IP Matrix', subtitle: '16×16 visual subnet occupancy grid with snapshot comparison and CSV export', modeLabel: 'Native' },
  syslog: { title: 'Local Syslog Receiver', shortTitle: 'Syslog', subtitle: 'Built-in UDP/TCP Syslog collector with severity filters and RFC 3164/5424 parsing', modeLabel: 'Native' },
  twamp: { title: 'TWAMP-Light SLA Probe', shortTitle: 'TWAMP', subtitle: 'RFC 5357 two-way UDP latency, jitter and asymmetric loss measurement + reflector', modeLabel: 'Native' },
  'file-server': { title: 'HTTP / TFTP File Transfer', shortTitle: 'File Server', subtitle: 'Instant LAN HTTP/TFTP server for switch firmware upgrades and config backups', modeLabel: 'Native' },
  'cutover-clock': { title: 'Cutover Clock & World Time', shortTitle: 'Cutover Clock', subtitle: 'NTP-calibrated master clock, cutover countdown, milestone stopwatch & world clocks', modeLabel: 'Hybrid' },
  snmp: { title: 'SNMP v1/v2c/v3 Inspector', shortTitle: 'SNMP', subtitle: 'Query device system info, 64-bit interface counters and custom OIDs with USM authPriv', modeLabel: 'Native' },
  bench: { title: 'Dual-End Bench & iperf3', shortTitle: 'Speed Bench', subtitle: 'Multi-stream TCP/UDP throughput, jitter/loss testing and iperf3 GUI wrapper', modeLabel: 'Native' },
  capture: { title: 'HTTP Local Capture Proxy', shortTitle: 'HTTP Proxy', subtitle: 'Zero-cert 127.0.0.1 HTTP capture proxy with live stream view and HAR 1.2 export', modeLabel: 'Native' },
  assets: { title: 'Device Inventory & Vault', shortTitle: 'Assets / Vault', subtitle: 'CMDB asset inventory, config snapshots & Argon2id + AES-256-GCM encrypted vault', modeLabel: 'Hybrid' },
  'wifi-info': { title: 'Wi-Fi & Channel Analyzer', shortTitle: 'Wi-Fi', subtitle: 'Inspect RSSI, noise, SNR, link rate and channel congestion recommendations', modeLabel: 'Native' },
  terminal: { title: 'Multi-Protocol Ops Terminal', shortTitle: 'Terminal', subtitle: 'SSH/SFTP/Tunnels, Telnet, Serial & local PTY with session recording and batch send', modeLabel: 'Native' },
  topology: { title: 'Network Topology Discovery', shortTitle: 'Topology', subtitle: 'Build interactive L2/L3 switch topologies from LLDP/CDP CLI output, SNMP multi-hop crawl or SSH collection', modeLabel: 'Hybrid' },
  shark: { title: 'NetPulse Shark Analyzer', shortTitle: 'Shark', subtitle: 'Local Npcap/SSH tcpdump/PCAP dissection, traffic audit, packet builder & replay', modeLabel: 'Hybrid' },
  'cutover-ops': { title: 'Cutover Checklist & Batch Ops', shortTitle: 'Cutover Ops', subtitle: 'Structured pre/post cutover verification checklists and multi-device command runs', modeLabel: 'Hybrid' },
  'net-checkup': { title: '10s Full-Link Checkup', shortTitle: 'Checkup', subtitle: 'One-click serial diagnosis across NIC, gateway, DHCP, DNS, latency and egress', modeLabel: 'Hybrid' },
  'log-workbench': { title: 'Config & Large Log Workbench', shortTitle: 'Log Workbench', subtitle: 'Streaming GB-scale log viewer, regex/context filter, batch config gen & Hex preview', modeLabel: 'Hybrid' },
  'text-editor': { title: 'Text & Config Editor', shortTitle: 'Text Editor', subtitle: 'Official extension: multi-tab editing, dual split, live diff, column select & atomic save', modeLabel: 'Official Ext' },
};

export function localizeModule(mod: ToolModule, locale: Locale): ToolModule {
  if (locale !== 'en') return mod;
  const hit = MODULE_EN_MAP[mod.id];
  if (!hit) return mod;
  return {
    ...mod,
    title: hit.title,
    shortTitle: hit.shortTitle ?? mod.shortTitle,
    subtitle: hit.subtitle,
  };
}

export function localizeTool(tool: WebToolMeta, locale: Locale): WebToolMeta {
  if (locale !== 'en') return tool;
  const hit = TOOL_EN_MAP[tool.id];
  if (!hit) return tool;
  return {
    ...tool,
    title: hit.title,
    shortTitle: hit.shortTitle ?? tool.shortTitle,
    subtitle: hit.subtitle,
    modeLabel: hit.modeLabel ?? tool.modeLabel,
  };
}

/** Concise inline bilingual selector: returns Chinese by default, English when `locale === 'en'`. */
export function tr(locale: Locale, zh: string, en: string): string {
  return locale === 'en' ? en : zh;
}

import { Channel, invoke } from '@tauri-apps/api/core';

export function isTauriNative(): boolean {
  return typeof window !== 'undefined' && '__TAURI_INTERNALS__' in window;
}

export interface RuntimeInfo {
  appVersion: string;
  os: string;
  arch: string;
  isNative: boolean;
  updaterCacheDir: string;
}

export interface NativePingResult {
  ok: boolean;
  status: 'ok' | 'timeout' | 'unreachable' | 'error';
  host: string;
  ip: string | null;
  rttMs: number | null;
  ttl: number | null;
  message: string;
}

export interface NativeTcpingResult {
  ok: boolean;
  status: 'open' | 'refused' | 'timeout' | 'error';
  host: string;
  ip: string | null;
  port: number;
  rttMs: number | null;
  message: string;
}

export interface NativeTraceHop {
  hop: number;
  ip: string | null;
  rttsMs: number[];
  avgMs: number | null;
  timedOut: boolean;
  reached: boolean;
}

export interface NativeTracerouteResult {
  host: string;
  hops: NativeTraceHop[];
  elapsedMs: number;
  rawNote: string | null;
}

export type TraceStreamEvent =
  | { event: 'started'; data: { host: string; targetIp: string | null; maxHops: number } }
  | { event: 'probing'; data: { hop: number } }
  | { event: 'hop'; data: NativeTraceHop }
  | { event: 'done'; data: { host: string; elapsedMs: number; cancelled: boolean; reached: boolean; rawNote: string | null } };

export interface OpenPortEntry {
  port: number;
  service: string;
  rttMs: number;
  banner: string | null;
}

export interface NativePortScanResult {
  host: string;
  resolvedIp: string;
  scannedCount: number;
  openPorts: OpenPortEntry[];
  elapsedMs: number;
}

export interface LanHostEntry {
  ip: string;
  mac: string | null;
  rttMs: number | null;
  openPorts: number[];
  source: string;
}

export interface NativeLanScanResult {
  cidr: string;
  scannedCount: number;
  hosts: LanHostEntry[];
  elapsedMs: number;
}

export interface SystemProxyInfo {
  httpEnabled: boolean;
  httpProxy: string | null;
  httpsEnabled: boolean;
  httpsProxy: string | null;
  pacEnabled: boolean;
  pacUrl: string | null;
}

export interface LocalInterfaceRow {
  name: string;
  ipv4: string | null;
  ipv4Mask: string | null;
  ipv4Cidr: string | null;
  ipv4Prefix: number | null;
  ipv6: string | null;
  mac: string | null;
  isLoopback: boolean;
}

export interface ArpRow {
  ip: string;
  mac: string;
}

export interface NativeSystemNetInfo {
  os: string;
  arch: string;
  hostname: string;
  primaryIpv4: string | null;
  primaryMask: string | null;
  primaryCidr: string | null;
  defaultGateway: string | null;
  proxy: SystemProxyInfo;
  interfaces: LocalInterfaceRow[];
  arpEntries: ArpRow[];
}

export interface RouteRow {
  destination: string;
  gateway: string;
  netmask: string;
  interface: string;
  flagsOrMetric: string;
}

export interface ListeningPortRow {
  proto: string;
  localAddr: string;
  port: number;
  state: string;
  pid: number | null;
  processName: string;
}

export interface RoutesAndPortsResult {
  os: string;
  routes: RouteRow[];
  listeningPorts: ListeningPortRow[];
}

export interface NativeHttpRequest {
  method: string;
  url: string;
  headers?: Record<string, string>;
  body?: string;
  timeoutMs?: number;
  proxyMode?: 'system' | 'direct' | 'http';
  proxyUrl?: string;
  insecureTls?: boolean;
  followRedirects?: boolean;
}

export interface NativeHttpResponse {
  ok: boolean;
  status: number;
  statusText: string;
  elapsedMs: number;
  headers: Record<string, string>;
  body: string;
  bodyBytes: number;
  truncated: boolean;
  finalUrl: string;
}

export interface CertChainEntry {
  index: number;
  subject: string;
  commonName: string | null;
  issuer: string;
  issuerOrg: string | null;
  sans: string[];
  notBefore: string;
  notAfter: string;
  daysRemaining: number;
  isExpired: boolean;
  isSelfSigned: boolean;
  serialHex: string;
  sigAlgorithm: string;
  sha256Fingerprint: string;
}

export interface TlsInspectResult {
  host: string;
  sni: string;
  port: number;
  resolvedIp: string;
  tcpMs: number;
  tlsMs: number;
  protocolVersion: string;
  cipherSuite: string;
  chainTrusted: boolean;
  verifyError: string | null;
  chain: CertChainEntry[];
}

export interface HttpTimingHop {
  hopIndex: number;
  url: string;
  resolvedIp: string;
  status: number;
  statusText: string;
  protocol: string;
  tlsVersion: string | null;
  dnsMs: number;
  tcpMs: number;
  tlsMs: number;
  ttfbMs: number;
  downloadMs: number;
  totalMs: number;
  bodyBytes: number;
  redirectLocation: string | null;
  headers: Record<string, string>;
}

export interface HttpTimingResult {
  finalUrl: string;
  totalMs: number;
  hops: HttpTimingHop[];
}

export interface ProxyTestRequest {
  scheme: 'system' | 'http' | 'https' | 'socks5' | 'socks5h';
  host?: string;
  port?: number;
  username?: string;
  password?: string;
  targetUrl: string;
  timeoutMs?: number;
  fetchExitIp?: boolean;
}

export interface ProxyTestResult {
  ok: boolean;
  proxyLabel: string;
  targetUrl: string;
  proxyTcpMs: number | null;
  totalMs: number;
  httpStatus: number | null;
  exitIp: string | null;
  message: string;
}

export interface WolResult {
  macNormalized: string;
  targetAddr: string;
  bytesSent: number;
  packetPreviewHex: string;
  message: string;
}

export interface PmtudStep {
  payloadBytes: number;
  mtuBytes: number;
  ok: boolean;
  rttMs: number | null;
  note: string;
}

export interface PmtudResult {
  host: string;
  discoveredMtu: number;
  recommendedMss: number;
  maxTestedMtu: number;
  elapsedMs: number;
  steps: PmtudStep[];
}

export interface SocketExchangeRequest {
  protocol: 'tcp' | 'tls' | 'udp';
  host: string;
  port: number;
  payload: string;
  payloadIsHex?: boolean;
  lineEnding?: 'none' | 'lf' | 'crlf';
  timeoutMs?: number;
  sni?: string;
}

export interface SocketExchangeResult {
  protocol: string;
  remoteAddr: string;
  connectMs: number;
  rttMs: number;
  bytesSent: number;
  bytesReceived: number;
  text: string;
  hex: string;
  truncated: boolean;
}

export interface MonitorTargetInput {
  id: string;
  name: string;
  kind: 'ping' | 'tcping' | 'http';
  target: string;
  port?: number;
  timeoutMs?: number;
}

export interface MonitorSampleResult {
  id: string;
  ok: boolean;
  rttMs: number | null;
  statusLabel: string;
  message: string;
}

export interface WebhookAlertRequest {
  channel: 'feishu' | 'dingtalk' | 'wecom' | 'generic';
  url: string;
  title: string;
  message: string;
}

export interface WebhookAlertResult {
  ok: boolean;
  status: number;
  responseSnippet: string;
}

export interface UpdateAsset {
  name: string;
  downloadUrl: string;
  sizeBytes: number;
  sha256Digest: string | null;
}

export interface UpdateCheckInfo {
  currentVersion: string;
  latestVersion: string | null;
  tagName: string | null;
  releaseUrl: string;
  releaseNotes: string;
  hasUpdate: boolean;
  asset: UpdateAsset | null;
  checksumsUrl: string | null;
  routeLabel: string;
}

export interface VerifiedDownload {
  version: string;
  fileName: string;
  filePath: string;
  sha256Hex: string;
  sizeBytes: number;
  routeLabel: string;
}

export interface ApplyResult {
  status: 'restarting' | 'opened_folder' | 'error';
  message: string;
}

export const nativeBridge = {
  getRuntimeInfo: () => invoke<RuntimeInfo>('get_runtime_info'),
  ping: (host: string, timeoutMs = 2500) =>
    invoke<NativePingResult>('native_ping', { host, timeoutMs }),
  tcping: (host: string, port: number, timeoutMs = 2500) =>
    invoke<NativeTcpingResult>('native_tcping', { host, port, timeoutMs }),
  traceroute: (host: string, maxHops = 20, timeoutMs = 1500) =>
    invoke<NativeTracerouteResult>('native_traceroute', { host, maxHops, timeoutMs }),
  tracerouteStream: (
    host: string,
    maxHops = 20,
    timeoutMs = 1500,
    onEvent?: (ev: TraceStreamEvent) => void,
  ) => {
    const channel = new Channel<TraceStreamEvent>();
    if (onEvent) {
      channel.onmessage = onEvent;
    }
    return invoke<NativeTracerouteResult>('native_traceroute_stream', {
      host,
      maxHops,
      timeoutMs,
      onEvent: channel,
    });
  },
  tracerouteCancel: () => invoke<void>('native_traceroute_cancel'),
  portScan: (host: string, ports: number[], timeoutMs = 800, concurrency = 96) =>
    invoke<NativePortScanResult>('native_port_scan', { host, ports, timeoutMs, concurrency }),
  lanScan: (cidr: string, timeoutMs = 350, concurrency = 96) =>
    invoke<NativeLanScanResult>('native_lan_scan', { cidr, timeoutMs, concurrency }),
  systemInfo: () => invoke<NativeSystemNetInfo>('native_system_info'),
  routesAndPorts: () => invoke<RoutesAndPortsResult>('native_routes_and_ports'),
  httpRequest: (req: NativeHttpRequest) =>
    invoke<NativeHttpResponse>('native_http_request', { req }),
  tlsInspect: (host: string, port = 443, sni?: string, originIp?: string, timeoutMs = 8000) =>
    invoke<TlsInspectResult>('native_tls_inspect', { host, port, sni, originIp, timeoutMs }),
  httpTiming: (url: string, method = 'GET', followRedirects = true, resolveIp?: string, timeoutMs = 10000) =>
    invoke<HttpTimingResult>('native_http_timing', { url, method, followRedirects, resolveIp, timeoutMs }),
  proxyTest: (req: ProxyTestRequest) =>
    invoke<ProxyTestResult>('native_proxy_test', { req }),
  wol: (mac: string, broadcastIp = '255.255.255.255', port = 9) =>
    invoke<WolResult>('native_wol', { mac, broadcastIp, port }),
  pmtud: (host: string, maxMtu = 1500, timeoutMs = 1500) =>
    invoke<PmtudResult>('native_pmtud', { host, maxMtu, timeoutMs }),
  socketExchange: (req: SocketExchangeRequest) =>
    invoke<SocketExchangeResult>('native_socket_exchange', { req }),
  monitorTick: (targets: MonitorTargetInput[]) =>
    invoke<MonitorSampleResult[]>('native_monitor_tick', { targets }),
  sendWebhook: (req: WebhookAlertRequest) =>
    invoke<WebhookAlertResult>('native_send_webhook', { req }),
  updaterCheck: (proxyMode = 'system', proxyUrl?: string) =>
    invoke<UpdateCheckInfo>('updater_check', { proxyMode, proxyUrl }),
  updaterDownloadAndVerify: (params: {
    version: string;
    asset: UpdateAsset;
    checksumsUrl?: string | null;
    proxyMode?: string;
    proxyUrl?: string;
    mirrorPrefix?: string;
  }) => invoke<VerifiedDownload>('updater_download_and_verify', params),
  updaterApplyAndRestart: (filePath: string, expectedSha256: string) =>
    invoke<ApplyResult>('updater_apply_and_restart', { filePath, expectedSha256 }),
  updaterOpenCacheDir: () => invoke<string>('updater_open_cache_dir'),
  updaterCleanupCache: () => invoke<number>('updater_cleanup_cache'),
};

import { invoke } from '@tauri-apps/api/core';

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
}

export interface NativeTracerouteResult {
  host: string;
  hops: NativeTraceHop[];
  elapsedMs: number;
  rawNote: string | null;
}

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
  ipv6: string | null;
  mac: string | null;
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
  defaultGateway: string | null;
  proxy: SystemProxyInfo;
  interfaces: LocalInterfaceRow[];
  arpEntries: ArpRow[];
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
  portScan: (host: string, ports: number[], timeoutMs = 800, concurrency = 96) =>
    invoke<NativePortScanResult>('native_port_scan', { host, ports, timeoutMs, concurrency }),
  lanScan: (cidr: string, timeoutMs = 350, concurrency = 96) =>
    invoke<NativeLanScanResult>('native_lan_scan', { cidr, timeoutMs, concurrency }),
  systemInfo: () => invoke<NativeSystemNetInfo>('native_system_info'),
  httpRequest: (req: NativeHttpRequest) =>
    invoke<NativeHttpResponse>('native_http_request', { req }),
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

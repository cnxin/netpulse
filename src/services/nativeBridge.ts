import { Channel, invoke } from '@tauri-apps/api/core';
import {
  mergeAndroidSystemInfo,
  mergeAndroidWifiAnalysis,
  parseAndroidNetworkInfoJson,
  type AndroidNativeNetworkInfo,
} from '../utils/mobileBridge';

export function isTauriNative(): boolean {
  return typeof window !== 'undefined' && '__TAURI_INTERNALS__' in window;
}

export interface NetPulseAndroidBridge {
  openExternalUrl?: (url: string) => boolean;
  installApk?: (filePath: string) => string;
  setSystemBarTheme?: (isDark: boolean) => void;
  getNetworkInfoJson?: () => string;
}

export function getAndroidBridge(): NetPulseAndroidBridge | null {
  if (typeof window === 'undefined') return null;
  const bridge = (window as unknown as { NetPulseAndroid?: NetPulseAndroidBridge }).NetPulseAndroid;
  return bridge && typeof bridge === 'object' ? bridge : null;
}

export function isMobileNative(): boolean {
  if (!isTauriNative()) return false;
  if (getAndroidBridge()) return true;
  if (typeof navigator !== 'undefined') {
    return /Android|iPhone|iPad|iPod/i.test(navigator.userAgent || '');
  }
  return false;
}

export function isDesktopNative(): boolean {
  return isTauriNative() && !isMobileNative();
}

export function getAndroidNetworkInfo(): AndroidNativeNetworkInfo | null {
  const android = getAndroidBridge();
  if (!android?.getNetworkInfoJson) return null;
  try {
    return parseAndroidNetworkInfoJson(android.getNetworkInfoJson());
  } catch {
    return null;
  }
}

export function isSafeExternalUrl(raw: string): boolean {
  const s = raw.trim();
  if (!s || s.length > 4096 || /[\s\x00-\x1f]/.test(s)) return false;
  return /^https?:\/\//i.test(s) || /^mailto:/i.test(s);
}

/**
 * Opens an external http(s)/mailto URL in the OS default browser across all platforms:
 * - Android: calls MainActivity's `NetPulseAndroid.openExternalUrl` (Intent.ACTION_VIEW), never inside WebView.
 * - Windows / macOS / Linux: invokes Rust `native_open_external_url`.
 * - Web / iOS fallback: `window.open(..., '_blank', 'noopener,noreferrer')`.
 */
export async function openExternalUrl(rawUrl: string): Promise<boolean> {
  const url = rawUrl.trim();
  if (!isSafeExternalUrl(url)) return false;

  const android = getAndroidBridge();
  if (android?.openExternalUrl) {
    try {
      if (android.openExternalUrl(url)) return true;
    } catch {
      // fall through
    }
  }

  if (isTauriNative()) {
    try {
      await invoke<void>('native_open_external_url', { url });
      return true;
    } catch {
      // e.g. iOS fallback or missing desktop opener
    }
  }

  try {
    const win = window.open(url, '_blank', 'noopener,noreferrer');
    return win !== null;
  } catch {
    return false;
  }
}

export type AndroidApkInstallResult =
  | { status: 'ok' }
  | { status: 'need_permission' }
  | { status: 'unavailable' }
  | { status: 'error'; message: string };

export function installAndroidApk(filePath: string): AndroidApkInstallResult {
  const android = getAndroidBridge();
  if (!android?.installApk) return { status: 'unavailable' };
  try {
    const res = String(android.installApk(filePath) ?? '');
    if (res === 'ok') return { status: 'ok' };
    if (res === 'need_permission') return { status: 'need_permission' };
    return {
      status: 'error',
      message: res.startsWith('error:') ? res.slice(6) : res || '唤起 Android 系统安装器失败',
    };
  } catch (e) {
    return { status: 'error', message: e instanceof Error ? e.message : String(e) };
  }
}

export interface RuntimeInfo {
  appVersion: string;
  os: string;
  arch: string;
  isNative: boolean;
  updaterCacheDir: string;
}

export interface NativeNtpProbeResult {
  server: string;
  resolvedIp: string;
  port: number;
  stratum: number;
  referenceId: string;
  offsetMs: number;
  rttMs: number;
  serverUtcMs: number;
  localUtcMs: number;
  serverIso: string;
}

export function nativeNtpProbe(server?: string, timeoutMs = 3000): Promise<NativeNtpProbeResult> {
  return invoke<NativeNtpProbeResult>('native_ntp_probe', { server, timeoutMs });
}

export interface NativeIcpLookupRequest {
  query: string;
  apiUrlTemplate?: string;
  apiKey?: string;
  authHeader?: string;
  timeoutMs?: number;
}

export interface NativeIcpRecord {
  query: string;
  domain: string;
  found: boolean;
  unitName: string | null;
  natureName: string | null;
  mainLicence: string | null;
  serviceLicence: string | null;
  serviceName: string | null;
  updateTime: string | null;
  limitAccess: string | null;
  source: string;
  error: string | null;
}

export interface SnmpTargetConfig {
  host: string;
  port?: number;
  version?: 'v1' | 'v2c' | 'v3';
  community?: string;
  v3Username?: string;
  v3SecLevel?: 'noAuthNoPriv' | 'authNoPriv' | 'authPriv';
  v3AuthProto?: 'md5' | 'sha1' | 'sha256';
  v3AuthPassword?: string;
  v3PrivProto?: 'aes128';
  v3PrivPassword?: string;
  v3ContextName?: string;
  timeoutMs?: number;
}

export interface SnmpVarBind {
  oid: string;
  valueType: string;
  value: string;
  rawU64: number | null;
}

export interface SnmpQueryResult {
  host: string;
  resolvedIp: string;
  port: number;
  version: string;
  elapsedMs: number;
  varBinds: SnmpVarBind[];
  truncated: boolean;
  note: string | null;
}

export interface SnmpInterfaceRow {
  index: number;
  name: string;
  alias: string;
  adminStatus: string;
  operStatus: string;
  speedMbps: number;
  mtu: number | null;
  mac: string | null;
  inOctets: number;
  outOctets: number;
  inErrors: number;
  outErrors: number;
  uses64bit: boolean;
}

export interface SnmpDeviceSummary {
  host: string;
  resolvedIp: string;
  port: number;
  version: string;
  sysName: string | null;
  sysDescr: string | null;
  sysUptime: string | null;
  sysContact: string | null;
  sysLocation: string | null;
  sysObjectId: string | null;
  interfaces: SnmpInterfaceRow[];
  elapsedMs: number;
}

export interface BenchServerStatus {
  running: boolean;
  port: number;
  authEnabled: boolean;
  totalSessions: number;
  totalBytesRx: number;
  totalBytesTx: number;
}

export interface BenchRunRequest {
  host: string;
  port?: number;
  protocol?: 'tcp' | 'udp';
  direction?: 'upload' | 'download' | 'bidir';
  streams?: number;
  durationSec?: number;
  udpBitrateMbps?: number;
  udpPacketBytes?: number;
  token?: string;
  dscp?: number;
  windowKb?: number;
  mss?: number;
  customIperf3Path?: string;
}

export interface BenchIntervalSample {
  second: number;
  uploadMbps: number;
  downloadMbps: number;
  totalMbps: number;
  bytesInterval: number;
  udpLossPct: number | null;
  udpJitterMs: number | null;
}

export interface BenchSummary {
  engine: string;
  host: string;
  resolvedIp: string;
  port: number;
  protocol: string;
  direction: string;
  streams: number;
  durationMs: number;
  totalBytes: number;
  uploadMbps: number;
  downloadMbps: number;
  avgMbps: number;
  peakMbps: number;
  udpSent: number | null;
  udpReceived: number | null;
  udpLost: number | null;
  udpOutOfOrder: number | null;
  udpLossPct: number | null;
  udpJitterMs: number | null;
  cancelled: boolean;
  intervals: BenchIntervalSample[];
}

export type BenchStreamEvent =
  | { event: 'interval'; data: BenchIntervalSample }
  | { event: 'done'; data: BenchSummary };

export interface Iperf3CheckResult {
  available: boolean;
  versionLine: string | null;
  binaryPath: string | null;
  source: 'custom' | 'managed' | 'system' | 'missing';
  toolsDir: string;
  canAutoInstall: boolean;
}

export interface Iperf3ServerStatus {
  running: boolean;
  port: number;
  pid: number | null;
  binaryPath: string | null;
}

export interface NdrRunRequest {
  host: string;
  port?: number;
  minMbps?: number;
  maxMbps?: number;
  steps?: number;
  stepDurationSec?: number;
  maxLossPct?: number;
  udpPacketBytes?: number;
  token?: string;
}

export interface NdrStepResult {
  step: number;
  targetMbps: number;
  achievedMbps: number;
  lossPct: number;
  jitterMs: number | null;
  passed: boolean;
}

export interface NdrSummary {
  host: string;
  resolvedIp: string;
  port: number;
  maxLossPctThreshold: number;
  ndrMbps: number;
  cancelled: boolean;
  steps: NdrStepResult[];
}

export type NdrStreamEvent =
  | { event: 'step'; data: NdrStepResult }
  | { event: 'done'; data: NdrSummary };

export interface CaptureEntry {
  id: number;
  timestampMs: number;
  method: string;
  scheme: string;
  host: string;
  url: string;
  status: number | null;
  statusText: string;
  durationMs: number;
  txBytes: number;
  rxBytes: number;
  reqHeaders: Record<string, string>;
  respHeaders: Record<string, string>;
  respPreview: string;
  error: string | null;
}

export interface CaptureStatus {
  running: boolean;
  bindAddr: string;
  port: number;
  allowLan: boolean;
  totalCaptured: number;
  bufferedCount: number;
  latestId: number;
}

export interface CapturePollResult {
  status: CaptureStatus;
  entries: CaptureEntry[];
}

export interface ActiveConnectionRow {
  proto: string;
  localAddr: string;
  remoteAddr: string;
  state: string;
  pid: number | null;
  process: string;
}

export interface WifiCurrentLink {
  interface: string | null;
  macAddress: string | null;
  countryCode: string | null;
  ssid: string | null;
  bssid: string | null;
  phyMode: string | null;
  security: string | null;
  channel: number | null;
  band: string | null;
  widthMhz: number | null;
  rssiDbm: number | null;
  noiseDbm: number | null;
  snrDb: number | null;
  signalPct: number | null;
  txRateMbps: number | null;
  mcsIndex: number | null;
  connected: boolean;
}

export interface WifiNetworkEntry {
  ssid: string;
  bssid: string | null;
  vendor: string | null;
  channel: number;
  band: string;
  widthMhz: number | null;
  rssiDbm: number;
  noiseDbm: number | null;
  signalPct: number;
  security: string;
  phyMode: string;
  isCurrent: boolean;
}

export interface ChannelCongestionRow {
  channel: number;
  band: string;
  apCount: number;
  overlapCount: number;
  interferenceScore: number;
  rating: string;
  recommended: boolean;
}

export interface WifiAnalysisResult {
  os: string;
  supported: boolean;
  current: WifiCurrentLink;
  networks: WifiNetworkEntry[];
  channels2g: ChannelCongestionRow[];
  channels5g: ChannelCongestionRow[];
  recommended2g: number[];
  recommended5g: number[];
  elapsedMs: number;
  note: string | null;
}

export interface SerialPortRow {
  name: string;
  portType: string;
  description: string;
}

export interface SshConfigHost {
  alias: string;
  hostName: string;
  port: number;
  user: string | null;
  identityFile: string | null;
  proxyJump: string | null;
  sourceFile: string;
}

export type TermCharset = 'auto' | 'utf8' | 'gbk' | 'latin1';

export interface TermOpenRequest {
  protocol: 'ssh' | 'telnet' | 'serial' | 'local';
  host?: string;
  port?: number;
  username?: string;
  password?: string;
  privateKeyPem?: string;
  keyPassphrase?: string;
  serialPort?: string;
  baudRate?: number;
  dataBits?: 5 | 6 | 7 | 8;
  parity?: 'none' | 'odd' | 'even';
  stopBits?: 1 | 2;
  flowControl?: 'none' | 'software' | 'hardware';
  shell?: string;
  charset?: TermCharset;
  antiIdleSec?: number;
  knownFingerprint?: string;
  trustNewHost?: boolean;
  jumpHost?: string;
  jumpPort?: number;
  jumpUsername?: string;
  jumpPassword?: string;
  jumpPrivateKeyPem?: string;
  jumpKeyPassphrase?: string;
  cols?: number;
  rows?: number;
  timeoutMs?: number;
}

export interface TermSessionInfo {
  sessionId: string;
  protocol: string;
  title: string;
  sftpSupported: boolean;
  hostFingerprint: string | null;
  hostKeyType: string | null;
  subscriberId?: number;
}

export interface TermSessionSummary {
  sessionId: string;
  protocol: string;
  title: string;
  hostLabel: string;
  sftpSupported: boolean;
  hostFingerprint: string | null;
  hostKeyType: string | null;
  cols: number;
  rows: number;
  charset: string;
  subscriberCount: number;
}

export interface TermAttachResult {
  session: TermSessionSummary;
  backlog: string;
  subscriberId: number;
}

export interface TopologySnmpRequest {
  seedHosts: string[];
  port?: number;
  version?: 'v1' | 'v2c' | 'v3';
  community?: string;
  v3Username?: string;
  v3SecLevel?: 'noAuthNoPriv' | 'authNoPriv' | 'authPriv';
  v3AuthProto?: 'md5' | 'sha1' | 'sha256';
  v3AuthPassword?: string;
  v3PrivProto?: 'aes128';
  v3PrivPassword?: string;
  v3ContextName?: string;
  timeoutMs?: number;
  maxHops?: number;
  maxDevices?: number;
}

export interface TopologySshRequest {
  seedHosts: string[];
  protocol?: 'ssh' | 'telnet';
  port?: number;
  vendor?: string;
  username?: string;
  password?: string;
  privateKeyPem?: string;
  keyPassphrase?: string;
  jumpHost?: string;
  jumpPort?: number;
  jumpUsername?: string;
  jumpPassword?: string;
  connectTimeoutMs?: number;
  commandTimeoutMs?: number;
  maxHops?: number;
  maxDevices?: number;
}

export interface NativeDiscoveredNeighbor {
  localDevice: string;
  localIp: string | null;
  localPort: string;
  remoteDevice: string;
  remotePort: string;
  remoteIp: string | null;
  remotePlatform: string | null;
  remoteChassisId: string | null;
  protocol: string;
  vendor: string;
}

export interface NativeDiscoveredDevice {
  host: string;
  resolvedIp: string | null;
  sysName: string;
  sysDescr: string | null;
  vendor: string;
  depth: number;
  ok: boolean;
  error: string | null;
  neighborCount: number;
  rawOutput: string | null;
}

export interface TopologyDiscoveryResult {
  mode: string;
  devices: NativeDiscoveredDevice[];
  neighbors: NativeDiscoveredNeighbor[];
  cancelled: boolean;
  elapsedMs: number;
}

export type TopologyProgressEvent =
  | { event: 'started'; data: { mode: string; seedCount: number; maxHops: number; maxDevices: number } }
  | { event: 'deviceProbing'; data: { host: string; depth: number; scanned: number } }
  | { event: 'deviceDone'; data: { device: NativeDiscoveredDevice; neighbors: NativeDiscoveredNeighbor[] } }
  | { event: 'finished'; data: { result: TopologyDiscoveryResult } };

export type TermStreamEvent =
  | { event: 'data'; data: { sessionId: string; text: string } }
  | { event: 'closed'; data: { sessionId: string; reason: string } };

export interface SftpFileEntry {
  name: string;
  path: string;
  isDir: boolean;
  size: number;
  modifiedMs: number | null;
  permissions: string;
}

export interface SftpDownloadResult {
  savedPath: string;
  bytes: number;
}

export interface SshTunnelStartRequest {
  sessionId: string;
  kind: 'local' | 'socks5';
  localBind?: string;
  localPort: number;
  remoteHost?: string;
  remotePort?: number;
}

export interface SshTunnelInfo {
  tunnelId: string;
  sessionId: string;
  kind: 'local' | 'socks5';
  localAddr: string;
  remoteAddr: string | null;
  activeConnections: number;
  txBytes: number;
  rxBytes: number;
}

export interface LinuxNicCounters {
  name: string;
  rxBytes: number;
  txBytes: number;
}

export interface LinuxStatsSnapshot {
  kernel: string;
  uptimeSec: number;
  load1: number;
  load5: number;
  load15: number;
  cpuTotalTicks: number;
  cpuIdleTicks: number;
  memTotalKb: number;
  memAvailKb: number;
  memUsedPct: number;
  diskTotalKb: number;
  diskUsedKb: number;
  diskUsedPct: number;
  nics: LinuxNicCounters[];
  sampledAtMs: number;
}

export interface SharkEnvInfo {
  os: string;
  localCaptureAvailable: boolean;
  driverName: string;
  driverVersion: string | null;
  installHint: string | null;
  installUrl: string | null;
  remoteSshSupported: boolean;
  capturing: boolean;
  sourceLabel: string | null;
  bufferedCount: number;
}

export interface SharkInterface {
  name: string;
  description: string;
  addresses: string[];
  isLoopback: boolean;
  isUp: boolean;
}

export interface SharkPacketSummary {
  no: number;
  tsMs: number;
  relSec: number;
  src: string;
  dst: string;
  srcPort: number | null;
  dstPort: number | null;
  protocol: string;
  length: number;
  info: string;
  expert: string | null;
  streamKey: string | null;
  tlsSni: string | null;
  dnsQuery: string | null;
}

export interface SharkField {
  label: string;
  value: string;
  startByte: number;
  endByte: number;
}

export interface SharkLayer {
  name: string;
  protoKey: string;
  startByte: number;
  endByte: number;
  fields: SharkField[];
}

export interface SharkPacketDetail {
  summary: SharkPacketSummary;
  linkType: number;
  origLen: number;
  layers: SharkLayer[];
  rawHex: string;
}

export interface SharkStreamChunk {
  packetNo: number;
  tsMs: number;
  direction: 'c2s' | 's2c';
  src: string;
  dst: string;
  bytesLen: number;
  text: string;
  hex: string;
}

export interface SharkFollowStreamResult {
  streamKey: string;
  protocol: string;
  clientEndpoint: string;
  serverEndpoint: string;
  totalPackets: number;
  c2sBytes: number;
  s2cBytes: number;
  chunks: SharkStreamChunk[];
}

export interface SharkImportResult {
  format: string;
  packets: SharkPacketSummary[];
  totalBuffered: number;
  truncated: boolean;
}

export interface SharkSaveResult {
  savedPath: string;
  packetCount: number;
  bytes: number;
}

export interface SharkSendPacketRequest {
  interface: string;
  rawHex: string;
  count?: number;
  intervalMs?: number;
}

export interface SharkReplayRequest {
  interface: string;
  packetNos?: number[];
  speedMultiplier?: number;
  loopCount?: number;
}

export interface SharkInjectResult {
  sentPackets: number;
  sentBytes: number;
  elapsedMs: number;
  cancelled: boolean;
  message: string;
}

export type SharkStreamEvent =
  | { event: 'started'; data: { source: string; linkType: number } }
  | { event: 'batch'; data: { packets: SharkPacketSummary[]; totalBuffered: number; dropped: number } }
  | { event: 'status'; data: { message: string } }
  | { event: 'stopped'; data: { reason: string; totalBuffered: number } }
  | { event: 'error'; data: { message: string } };

export interface SharkLocalStartRequest {
  interface: string;
  bpfFilter?: string;
  promiscuous?: boolean;
  snaplen?: number;
}

export interface SharkSshStartRequest {
  host: string;
  port?: number;
  username: string;
  password?: string;
  privateKeyPem?: string;
  keyPassphrase?: string;
  jumpHost?: string;
  jumpPort?: number;
  jumpUsername?: string;
  jumpPassword?: string;
  jumpPrivateKeyPem?: string;
  jumpKeyPassphrase?: string;
  interface?: string;
  bpfFilter?: string;
  useSudo?: boolean;
  timeoutMs?: number;
}

export interface BatchTargetInput {
  id: string;
  name: string;
  host: string;
  port?: number;
  protocol?: 'ssh' | 'telnet';
  vendor?: string;
  username?: string;
  password?: string;
  privateKeyPem?: string;
  keyPassphrase?: string;
}

export interface BatchExecRequest {
  targets: BatchTargetInput[];
  commands: string[];
  defaultUsername?: string;
  defaultPassword?: string;
  defaultPrivateKeyPem?: string;
  defaultKeyPassphrase?: string;
  jumpHost?: string;
  jumpPort?: number;
  jumpUsername?: string;
  jumpPassword?: string;
  jumpPrivateKeyPem?: string;
  jumpKeyPassphrase?: string;
  concurrency?: number;
  connectTimeoutMs?: number;
  commandTimeoutMs?: number;
  disablePaging?: boolean;
}

export interface BatchCommandOutput {
  command: string;
  output: string;
  durationMs: number;
  ok: boolean;
  error: string | null;
}

export interface BatchHostResult {
  targetId: string;
  name: string;
  host: string;
  port: number;
  protocol: string;
  vendor: string;
  ok: boolean;
  durationMs: number;
  error: string | null;
  commands: BatchCommandOutput[];
}

export interface BatchExecSummary {
  totalHosts: number;
  succeededHosts: number;
  failedHosts: number;
  cancelled: boolean;
  totalDurationMs: number;
  results: BatchHostResult[];
}

export type BatchExecEvent =
  | { event: 'started'; data: { totalHosts: number; totalCommands: number } }
  | { event: 'hostStarted'; data: { targetId: string; name: string; host: string } }
  | { event: 'hostDone'; data: { result: BatchHostResult } }
  | { event: 'finished'; data: { summary: BatchExecSummary } };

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

export interface MtrRunRequest {
  host: string;
  maxHops?: number;
  intervalMs?: number;
  timeoutMs?: number;
  payloadBytes?: number;
  rounds?: number;
  preferIpv6?: boolean;
  lookupGeo?: boolean;
  lookupRdns?: boolean;
}

export interface MtrHopSnapshot {
  hop: number;
  ip: string | null;
  alternateIps: string[];
  hostname: string | null;
  geo: string | null;
  asn: string | null;
  isp: string | null;
  backboneTag: string | null;
  sent: number;
  recv: number;
  lossPct: number;
  lastMs: number | null;
  avgMs: number | null;
  bestMs: number | null;
  worstMs: number | null;
  p95Ms: number | null;
  stdevMs: number | null;
  recentRtts: Array<number | null>;
  reached: boolean;
}

export type MtrStreamEvent =
  | {
      event: 'started';
      data: {
        host: string;
        targetIp: string;
        isIpv6: boolean;
        engine: string;
        maxHops: number;
        continuous: boolean;
      };
    }
  | {
      event: 'round';
      data: {
        round: number;
        totalRounds: number | null;
        reached: boolean;
        discoveredHops: number;
        elapsedMs: number;
        hops: MtrHopSnapshot[];
      };
    }
  | {
      event: 'done';
      data: {
        host: string;
        targetIp: string;
        rounds: number;
        reached: boolean;
        cancelled: boolean;
        elapsedMs: number;
        hops: MtrHopSnapshot[];
      };
    };

export interface MtrFinalResult {
  host: string;
  targetIp: string;
  engine: string;
  rounds: number;
  reached: boolean;
  cancelled: boolean;
  elapsedMs: number;
  hops: MtrHopSnapshot[];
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
  dnsServers?: string[];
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

export interface ActiveConnectionRow {
  proto: string;
  localAddr: string;
  localPort: number;
  remoteAddr: string;
  remotePort: number;
  state: string;
  pid: number | null;
  processName: string;
}

export interface RoutesAndPortsResult {
  os: string;
  routes: RouteRow[];
  listeningPorts: ListeningPortRow[];
  activeConnections?: ActiveConnectionRow[];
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
  isPrerelease: boolean;
  channelUsed: 'prerelease' | 'stable';
  releaseUrl: string;
  releaseNotes: string;
  hasUpdate: boolean;
  asset: UpdateAsset | null;
  missingAssetNote: string | null;
  checksumsUrl: string | null;
  routeLabel: string;
  signatureVerified?: boolean;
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

export interface DownloadProgressEvent {
  stage: 'checksum' | 'probing' | 'connecting' | 'downloading' | 'verifying';
  downloadedBytes: number;
  totalBytes: number;
  percent: number;
  speedBytesPerSec: number;
  activeRoute?: string;
}

export interface UpdateRouteProbeItem {
  id: string;
  label: string;
  kind: 'official_api' | 'signed_manifest' | 'official_download' | 'mirror_download' | 'custom_mirror';
  reachable: boolean;
  latencyMs: number | null;
  httpStatus: number | null;
  detail: string;
}

export interface UpdateRouteProbeReport {
  recommendedMode: 'auto' | 'official' | 'mirror';
  recommendedLabel: string;
  routes: UpdateRouteProbeItem[];
}

export interface DiscoveredService {
  protocol: 'mDNS' | 'SSDP';
  name: string;
  serviceType: string;
  ip: string;
  host: string | null;
  port: number | null;
  detail: string | null;
}

export interface DiscoveryResult {
  services: DiscoveredService[];
  elapsedMs: number;
  note: string | null;
}

export interface DhcpServerOffer {
  serverId: string;
  sourceIp: string;
  offeredIp: string;
  subnetMask: string | null;
  router: string | null;
  dnsServers: string[];
  leaseSec: number | null;
}

export interface RogueDhcpResult {
  supported: boolean;
  rogueDetected: boolean;
  servers: DhcpServerOffer[];
  elapsedMs: number;
  note: string | null;
}

export interface IpMatrixEntry {
  ip: string;
  label: string;
  group: string;
  online: boolean;
  rttMs: number | null;
  mac: string | null;
  openPorts: number[];
  source: string;
}

export interface IpMatrixResult {
  total: number;
  onlineCount: number;
  truncated: boolean;
  cancelled: boolean;
  cidr24Prefix: string | null;
  elapsedMs: number;
  entries: IpMatrixEntry[];
}

export type IpMatrixEvent =
  | { event: 'progress'; data: { completed: number; total: number; onlineCount: number } }
  | { event: 'done'; data: { completed: number; total: number; onlineCount: number; cancelled: boolean; elapsedMs: number } };

export interface SyslogEntry {
  id: number;
  receivedMs: number;
  transport: string;
  sourceIp: string;
  sourcePort: number;
  format: string;
  facility: number;
  severity: number;
  timestampText: string | null;
  hostname: string | null;
  appName: string | null;
  procId: string | null;
  message: string;
  raw: string;
}

export interface SyslogStatus {
  running: boolean;
  port: number;
  udpEnabled: boolean;
  tcpEnabled: boolean;
  loopbackOnly: boolean;
  totalReceived: number;
  bufferedCount: number;
  latestId: number;
}

export interface SyslogPollResult {
  status: SyslogStatus;
  entries: SyslogEntry[];
}

export interface TwampSample {
  seq: number;
  ok: boolean;
  rttMs: number | null;
  reflectorProcMs: number | null;
  netRttMs: number | null;
  jitterMs: number | null;
  ttl: number | null;
  note: string;
}

export interface TwampProbeSummary {
  host: string;
  resolvedIp: string;
  port: number;
  sent: number;
  received: number;
  lossPct: number;
  avgRttMs: number | null;
  minRttMs: number | null;
  maxRttMs: number | null;
  avgProcMs: number | null;
  jitterMs: number | null;
  cancelled: boolean;
  samples: TwampSample[];
}

export type TwampStreamEvent =
  | { event: 'sample'; data: TwampSample }
  | { event: 'done'; data: TwampProbeSummary };

export interface TwampReflectorStatus {
  running: boolean;
  port: number;
  reflectedCount: number;
}

export interface FileTransferLog {
  id: number;
  timestampMs: number;
  protocol: string;
  clientIp: string;
  method: string;
  path: string;
  status: string;
  bytes: number;
}

export interface SharedFileEntry {
  name: string;
  isDir: boolean;
  sizeBytes: number;
}

export interface FileServerStatus {
  httpRunning: boolean;
  tftpRunning: boolean;
  httpPort: number;
  tftpPort: number;
  rootDir: string;
  allowUpload: boolean;
  remainingSecs: number | null;
  files: SharedFileEntry[];
  logs: FileTransferLog[];
}

export interface LogLineRow {
  lineNo: number;
  text: string;
}

export interface LogFileMeta {
  path: string;
  fileName: string;
  sizeBytes: number;
  totalLines: number;
  charset: string;
  charsetLabel: string;
  isBinaryHint: boolean;
  previewLines: LogLineRow[];
  scanMs: number;
}

export interface LogLinesPage {
  path: string;
  startLine: number;
  totalLines: number;
  charset: string;
  lines: LogLineRow[];
}

export interface LogFilterRequest {
  path: string;
  query: string;
  forcedCharset?: string;
  caseSensitive?: boolean;
  invertMatch?: boolean;
  maxPreview?: number;
  matchMode?: 'or' | 'and' | 'wildcard' | 'regex';
  contextLines?: number;
}

export interface LogFilterResult {
  path: string;
  totalScanned: number;
  totalMatched: number;
  truncated: boolean;
  matches: LogLineRow[];
  elapsedMs: number;
}

export interface LogExportRequest {
  path: string;
  outputPath?: string;
  query: string;
  forcedCharset?: string;
  caseSensitive?: boolean;
  invertMatch?: boolean;
  includeLineNumbers?: boolean;
  matchMode?: 'or' | 'and' | 'wildcard' | 'regex';
  contextLines?: number;
}

export interface RecentLogFileEntry {
  path: string;
  fileName: string;
  sizeBytes: number;
  modifiedMs: number;
}

export interface LogConvertRequest {
  path: string;
  outputPath?: string;
  sourceCharset?: string;
  targetCharset: 'utf-8' | 'utf-8-bom' | 'gb18030' | 'utf-16le';
  lineEnding?: 'lf' | 'crlf';
}

export interface LogConvertResult {
  outputPath: string;
  sourceCharset: string;
  targetCharset: string;
  linesConverted: number;
  bytesWritten: number;
  elapsedMs: number;
}

export interface TextFileContent {
  path: string;
  fileName: string;
  content: string;
  sizeBytes: number;
  charset: string;
  charsetLabel: string;
  lineEnding: 'lf' | 'crlf' | 'cr';
  lineCount: number;
  isBinary: boolean;
  modifiedMs: number;
}

export interface TextWriteRequest {
  path: string;
  content: string;
  charset?: string;
  lineEnding?: string;
}

export interface TextWriteResult {
  path: string;
  fileName: string;
  sizeBytes: number;
  charset: string;
  charsetLabel: string;
  lineEnding: string;
  lineCount: number;
  modifiedMs: number;
}

export interface PluginManifest {
  schemaVersion: number;
  id: string;
  name: string;
  shortTitle?: string | null;
  version: string;
  author?: string | null;
  kind: 'ui' | 'rules';
  category: 'diag' | 'discover' | 'ops' | 'inspect' | 'domain' | 'calc';
  description: string;
  minAppVersion?: string | null;
  entry: string;
  permissions: string[];
  keywords: string[];
}

export interface InstalledPlugin {
  manifest: PluginManifest;
  enabled: boolean;
  source: 'market' | 'local_pkg' | 'dev_dir' | string;
  installDir: string;
  installedAtMs: number;
  sha256Hex?: string | null;
  sizeBytes: number;
}

export interface RemoteCatalogItem {
  id: string;
  name: string;
  shortTitle?: string | null;
  version: string;
  author?: string | null;
  kind: 'ui' | 'rules';
  category: 'diag' | 'discover' | 'ops' | 'inspect' | 'domain' | 'calc';
  description: string;
  downloadUrl: string;
  sha256?: string | null;
  sizeBytes?: number | null;
  minAppVersion?: string | null;
  permissions: string[];
  keywords: string[];
}

export interface RemoteRegistryCatalog {
  name: string;
  sourceUrl: string;
  updatedAt?: string | null;
  plugins: RemoteCatalogItem[];
}

export interface PluginEntryBundle {
  id: string;
  kind: string;
  html?: string | null;
  rulesJson?: string | null;
}

export interface VaultEntry {
  id: string;
  title: string;
  kind: 'ssh' | 'telnet' | 'snmpv3' | 'webhook' | 'api' | 'generic' | string;
  host: string;
  port?: number | null;
  username: string;
  secret: string;
  secondarySecret?: string | null;
  privateKeyPem?: string | null;
  tags: string[];
  notes: string;
  updatedAt: string;
}

export interface VaultEntrySummary {
  id: string;
  title: string;
  kind: string;
  host: string;
  port: number | null;
  username: string;
  hasSecret: boolean;
  hasSecondarySecret: boolean;
  hasPrivateKey: boolean;
  tags: string[];
  notes: string;
  updatedAt: string;
}

export interface VaultStatus {
  initialized: boolean;
  unlocked: boolean;
  entryCount: number;
  autoLockMins: number;
  remainingIdleSecs: number | null;
  vaultPath: string;
}

export interface LogExportResult {
  outputPath: string;
  matchedLines: number;
  bytesWritten: number;
  elapsedMs: number;
}

export interface LogHexSlice {
  path: string;
  fileSize: number;
  offset: number;
  length: number;
  rawHex: string;
  utf8Preview: string;
  gbkPreview: string;
}

export interface ApplyIpProfileRequest {
  interfaceName: string;
  mode: 'static' | 'dhcp';
  ip?: string;
  mask?: string;
  gateway?: string;
  dns1?: string;
  dns2?: string;
}

export interface ApplyIpProfileResult {
  ok: boolean;
  message: string;
  commandSummary: string;
  requiresElevation: boolean;
}

export const nativeBridge = {
  getRuntimeInfo: () => invoke<RuntimeInfo>('get_runtime_info'),
  ping: (host: string, timeoutMs = 2500, payloadBytes?: number, ttl?: number) =>
    invoke<NativePingResult>('native_ping', { host, timeoutMs, payloadBytes, ttl }),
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
  mtrStream: (req: MtrRunRequest, onEvent?: (ev: MtrStreamEvent) => void) => {
    const channel = new Channel<MtrStreamEvent>();
    if (onEvent) channel.onmessage = onEvent;
    return invoke<MtrFinalResult>('native_mtr_stream', { req, onEvent: channel });
  },
  mtrCancel: () => invoke<void>('native_mtr_cancel'),
  portScan: (host: string, ports: number[], timeoutMs = 800, concurrency = 96) =>
    invoke<NativePortScanResult>('native_port_scan', { host, ports, timeoutMs, concurrency }),
  lanScan: (cidr: string, timeoutMs = 350, concurrency = 96) =>
    invoke<NativeLanScanResult>('native_lan_scan', { cidr, timeoutMs, concurrency }),
  systemInfo: async () => {
    const info = await invoke<NativeSystemNetInfo>('native_system_info');
    return mergeAndroidSystemInfo(info, getAndroidNetworkInfo());
  },
  applyIpProfile: (req: ApplyIpProfileRequest) =>
    invoke<ApplyIpProfileResult>('native_apply_ip_profile', { req }),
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
  discoverServices: (durationMs = 2400, customService?: string) =>
    invoke<DiscoveryResult>('native_discover_services', { durationMs, customService }),
  rogueDhcpProbe: (timeoutMs = 2400) =>
    invoke<RogueDhcpResult>('native_rogue_dhcp_probe', { timeoutMs }),
  ipMatrixScan: (
    rawSpec: string,
    ports: number[],
    timeoutMs = 500,
    concurrency = 64,
    onEvent?: (ev: IpMatrixEvent) => void,
  ) => {
    const channel = new Channel<IpMatrixEvent>();
    if (onEvent) channel.onmessage = onEvent;
    return invoke<IpMatrixResult>('native_ip_matrix_scan', {
      rawSpec,
      ports,
      timeoutMs,
      concurrency,
      onEvent: channel,
    });
  },
  ipMatrixCancel: () => invoke<void>('native_ip_matrix_cancel'),
  syslogStart: (port = 5140, enableUdp = true, enableTcp = true, loopbackOnly = false) =>
    invoke<SyslogStatus>('native_syslog_start', { port, enableUdp, enableTcp, loopbackOnly }),
  syslogStop: () => invoke<SyslogStatus>('native_syslog_stop'),
  syslogClear: () => invoke<SyslogStatus>('native_syslog_clear'),
  syslogPoll: (sinceId?: number) => invoke<SyslogPollResult>('native_syslog_poll', { sinceId }),
  syslogSendTest: (port?: number) => invoke<string>('native_syslog_send_test', { port }),
  twampReflectorStart: (port = 8620) =>
    invoke<TwampReflectorStatus>('native_twamp_reflector_start', { port }),
  twampReflectorStop: () => invoke<TwampReflectorStatus>('native_twamp_reflector_stop'),
  twampReflectorStatus: () => invoke<TwampReflectorStatus>('native_twamp_reflector_status'),
  twampProbeStream: (
    host: string,
    port: number,
    count = 15,
    intervalMs = 250,
    timeoutMs = 1500,
    onEvent?: (ev: TwampStreamEvent) => void,
  ) => {
    const channel = new Channel<TwampStreamEvent>();
    if (onEvent) channel.onmessage = onEvent;
    return invoke<TwampProbeSummary>('native_twamp_probe_stream', {
      host,
      port,
      count,
      intervalMs,
      timeoutMs,
      onEvent: channel,
    });
  },
  twampProbeCancel: () => invoke<void>('native_twamp_probe_cancel'),
  fileServerDefaultDir: () => invoke<string>('native_fileserver_default_dir'),
  fileServerStart: (params: {
    rootDir: string;
    enableHttp: boolean;
    httpPort: number;
    enableTftp: boolean;
    tftpPort: number;
    allowUpload: boolean;
    autoStopMins?: number;
  }) => invoke<FileServerStatus>('native_fileserver_start', params),
  fileServerStop: () => invoke<FileServerStatus>('native_fileserver_stop'),
  fileServerExtend: (mins = 30) => invoke<FileServerStatus>('native_fileserver_extend', { mins }),
  fileServerStatus: () => invoke<FileServerStatus>('native_fileserver_status'),
  fileServerClearLogs: () => invoke<FileServerStatus>('native_fileserver_clear_logs'),
  updaterCheck: (
    proxyMode = 'system',
    proxyUrl?: string,
    channel: 'auto' | 'prerelease' | 'stable' = 'auto',
    routeMode: 'auto' | 'official' | 'mirror' = 'auto',
    mirrorPrefix?: string,
  ) =>
    invoke<UpdateCheckInfo>('updater_check', { proxyMode, proxyUrl, channel, routeMode, mirrorPrefix }),
  updaterProbeRoutes: (proxyMode = 'system', proxyUrl?: string, mirrorPrefix?: string) =>
    invoke<UpdateRouteProbeReport>('updater_probe_routes', { proxyMode, proxyUrl, mirrorPrefix }),
  updaterDownloadAndVerify: (
    params: {
      version: string;
      asset: UpdateAsset;
      checksumsUrl?: string | null;
      proxyMode?: string;
      proxyUrl?: string;
      routeMode?: 'auto' | 'official' | 'mirror';
      mirrorPrefix?: string;
    },
    onProgress?: (ev: DownloadProgressEvent) => void,
  ) => {
    const channel = new Channel<DownloadProgressEvent>();
    if (onProgress) channel.onmessage = onProgress;
    return invoke<VerifiedDownload>('updater_download_and_verify', { ...params, onEvent: channel });
  },
  updaterCancelDownload: () => invoke<void>('updater_cancel_download'),
  updaterApplyAndRestart: (filePath: string, expectedSha256: string) =>
    invoke<ApplyResult>('updater_apply_and_restart', { filePath, expectedSha256 }),
  updaterOpenCacheDir: () => invoke<string>('updater_open_cache_dir'),
  updaterCleanupCache: () => invoke<number>('updater_cleanup_cache'),
  ntpProbe: (server?: string, timeoutMs = 3000) => nativeNtpProbe(server, timeoutMs),
  icpLookup: (req: NativeIcpLookupRequest) => invoke<NativeIcpRecord>('native_icp_lookup', { req }),
  snmpGet: (cfg: SnmpTargetConfig, oids: string[]) => invoke<SnmpQueryResult>('native_snmp_get', { cfg, oids }),
  snmpWalk: (cfg: SnmpTargetConfig, rootOid: string, maxRows = 200) =>
    invoke<SnmpQueryResult>('native_snmp_walk', { cfg, rootOid, maxRows }),
  snmpSummary: (cfg: SnmpTargetConfig) => invoke<SnmpDeviceSummary>('native_snmp_summary', { cfg }),
  topologyDiscoverSnmp: (
    req: TopologySnmpRequest,
    onEvent: (ev: TopologyProgressEvent) => void,
  ) => {
    const channel = new Channel<TopologyProgressEvent>();
    channel.onmessage = onEvent;
    return invoke<TopologyDiscoveryResult>('native_topology_discover_snmp', { req, onEvent: channel });
  },
  topologyDiscoverSsh: (
    req: TopologySshRequest,
    onEvent: (ev: TopologyProgressEvent) => void,
  ) => {
    const channel = new Channel<TopologyProgressEvent>();
    channel.onmessage = onEvent;
    return invoke<TopologyDiscoveryResult>('native_topology_discover_ssh', { req, onEvent: channel });
  },
  topologyCancel: () => invoke<void>('native_topology_cancel'),
  benchServerStart: (port = 5209, token?: string) =>
    invoke<BenchServerStatus>('native_bench_server_start', { port, token }),
  benchServerStop: () => invoke<BenchServerStatus>('native_bench_server_stop'),
  benchServerStatus: () => invoke<BenchServerStatus>('native_bench_server_status'),
  benchCancel: () => invoke<void>('native_bench_cancel'),
  benchRunStream: (req: BenchRunRequest, onEvent?: (ev: BenchStreamEvent) => void) => {
    const channel = new Channel<BenchStreamEvent>();
    if (onEvent) channel.onmessage = onEvent;
    return invoke<BenchSummary>('native_bench_run_stream', { req, onEvent: channel });
  },
  benchIperf3Check: (customPath?: string) =>
    invoke<Iperf3CheckResult>('native_bench_iperf3_check', { customPath }),
  benchIperf3OpenDir: () => invoke<string>('native_bench_iperf3_open_dir'),
  benchIperf3Install: (
    params: { proxyMode?: string; proxyUrl?: string; mirrorPrefix?: string },
    onProgress?: (ev: DownloadProgressEvent) => void,
  ) => {
    const channel = new Channel<DownloadProgressEvent>();
    if (onProgress) channel.onmessage = onProgress;
    return invoke<Iperf3CheckResult>('native_bench_iperf3_install', { ...params, onEvent: channel });
  },
  benchIperf3Run: (req: BenchRunRequest) => invoke<BenchSummary>('native_bench_iperf3_run', { req }),
  benchIperf3RunStream: (req: BenchRunRequest, onEvent?: (ev: BenchStreamEvent) => void) => {
    const channel = new Channel<BenchStreamEvent>();
    if (onEvent) channel.onmessage = onEvent;
    return invoke<BenchSummary>('native_bench_iperf3_run_stream', { req, onEvent: channel });
  },
  benchIperf3ServerStart: (port = 5201, customPath?: string) =>
    invoke<Iperf3ServerStatus>('native_bench_iperf3_server_start', { port, customPath }),
  benchIperf3ServerStop: () => invoke<Iperf3ServerStatus>('native_bench_iperf3_server_stop'),
  benchIperf3ServerStatus: () => invoke<Iperf3ServerStatus>('native_bench_iperf3_server_status'),
  benchNdrStream: (req: NdrRunRequest, onEvent?: (ev: NdrStreamEvent) => void) => {
    const channel = new Channel<NdrStreamEvent>();
    if (onEvent) channel.onmessage = onEvent;
    return invoke<NdrSummary>('native_bench_ndr_stream', { req, onEvent: channel });
  },
  captureStart: (port = 8888, allowLan = false) =>
    invoke<CaptureStatus>('native_capture_start', { port, allowLan }),
  captureStop: () => invoke<CaptureStatus>('native_capture_stop'),
  captureClear: () => invoke<CaptureStatus>('native_capture_clear'),
  capturePoll: (sinceId?: number) => invoke<CapturePollResult>('native_capture_poll', { sinceId }),
  captureExportHar: () => invoke<string>('native_capture_export_har'),
  activeConnections: () => invoke<ActiveConnectionRow[]>('native_active_connections'),
  wifiScan: async () => {
    const res = await invoke<WifiAnalysisResult>('native_wifi_scan');
    return mergeAndroidWifiAnalysis(res, getAndroidNetworkInfo());
  },
  termListSerialPorts: () => invoke<SerialPortRow[]>('native_term_list_serial_ports'),
  termListSshConfig: () => invoke<SshConfigHost[]>('native_term_list_ssh_config'),
  termReadIdentityFile: (path: string) =>
    invoke<string>('native_term_read_identity_file', { path }),
  termOpen: (req: TermOpenRequest, onEvent: (ev: TermStreamEvent) => void) => {
    const channel = new Channel<TermStreamEvent>();
    channel.onmessage = onEvent;
    return invoke<TermSessionInfo>('native_term_open', { req, onEvent: channel });
  },
  termWrite: (sessionId: string, data: string) =>
    invoke<void>('native_term_write', { sessionId, data }),
  termResize: (sessionId: string, cols: number, rows: number) =>
    invoke<void>('native_term_resize', { sessionId, cols, rows }),
  termClose: (sessionId: string) => invoke<void>('native_term_close', { sessionId }),
  termListSessions: () => invoke<TermSessionSummary[]>('native_term_list_sessions'),
  termAttach: (sessionId: string, onEvent: (ev: TermStreamEvent) => void) => {
    const channel = new Channel<TermStreamEvent>();
    channel.onmessage = onEvent;
    return invoke<TermAttachResult>('native_term_attach', { sessionId, onEvent: channel });
  },
  termDetach: (sessionId: string, subscriberId: number) =>
    invoke<number>('native_term_detach', { sessionId, subscriberId }),
  openTerminalWindow: (sessionId?: string, title?: string) =>
    invoke<string>('native_open_terminal_window', { sessionId: sessionId || null, title: title || null }),
  focusMainWindow: (routePath?: string) =>
    invoke<void>('native_focus_main_window', { routePath: routePath || null }),
  termSetCharset: (sessionId: string, charset: TermCharset) =>
    invoke<void>('native_term_set_charset', { sessionId, charset }),
  termSetHexMode: (sessionId: string, enabled: boolean) =>
    invoke<void>('native_term_set_hex_mode', { sessionId, enabled }),
  termSendBreak: (sessionId: string) => invoke<void>('native_term_send_break', { sessionId }),
  termKeepalive: (sessionId: string) => invoke<void>('native_term_keepalive', { sessionId }),
  termLogStart: (
    sessionId: string,
    template: string,
    host: string,
    stripAnsi: boolean,
    timestampLines: boolean,
  ) =>
    invoke<string>('native_term_log_start', {
      sessionId,
      template,
      host,
      stripAnsi,
      timestampLines,
    }),
  termLogStop: (sessionId: string) => invoke<string | null>('native_term_log_stop', { sessionId }),
  termSaveLogFile: (suggestedName: string, content: string) =>
    invoke<string>('native_term_save_log_file', { suggestedName, content }),
  termOpenLogDir: () => invoke<string>('native_term_open_log_dir'),
  termSftpList: (sessionId: string, path?: string) =>
    invoke<SftpFileEntry[]>('native_term_sftp_list', { sessionId, path }),
  termSftpReadText: (sessionId: string, path: string) =>
    invoke<string>('native_term_sftp_read_text', { sessionId, path }),
  termSftpWriteText: (sessionId: string, path: string, content: string, backupBak = false) =>
    invoke<number>('native_term_sftp_write_text', { sessionId, path, content, backupBak }),
  termSftpMkdir: (sessionId: string, path: string) =>
    invoke<void>('native_term_sftp_mkdir', { sessionId, path }),
  termSftpRemove: (sessionId: string, path: string, isDir: boolean) =>
    invoke<void>('native_term_sftp_remove', { sessionId, path, isDir }),
  termSftpRename: (sessionId: string, oldPath: string, newPath: string) =>
    invoke<void>('native_term_sftp_rename', { sessionId, oldPath, newPath }),
  termSftpChmod: (sessionId: string, path: string, modeOctal: string) =>
    invoke<void>('native_term_sftp_chmod', { sessionId, path, modeOctal }),
  termSftpUploadBase64: (sessionId: string, remotePath: string, contentBase64: string) =>
    invoke<number>('native_term_sftp_upload_base64', { sessionId, remotePath, contentBase64 }),
  termSftpDownloadToLocal: (sessionId: string, remotePath: string) =>
    invoke<SftpDownloadResult>('native_term_sftp_download_to_local', { sessionId, remotePath }),
  termTunnelStart: (req: SshTunnelStartRequest) =>
    invoke<SshTunnelInfo>('native_term_tunnel_start', { req }),
  termTunnelStop: (tunnelId: string) => invoke<void>('native_term_tunnel_stop', { tunnelId }),
  termTunnelList: (sessionId?: string) =>
    invoke<SshTunnelInfo[]>('native_term_tunnel_list', { sessionId }),
  termLinuxStats: (sessionId: string) =>
    invoke<LinuxStatsSnapshot>('native_term_linux_stats', { sessionId }),
  sharkEnvInfo: () => invoke<SharkEnvInfo>('native_shark_env_info'),
  sharkListInterfaces: () => invoke<SharkInterface[]>('native_shark_list_interfaces'),
  sharkStartLocalStream: (req: SharkLocalStartRequest, onEvent: (ev: SharkStreamEvent) => void) => {
    const channel = new Channel<SharkStreamEvent>();
    channel.onmessage = onEvent;
    return invoke<void>('native_shark_start_local_stream', { req, onEvent: channel });
  },
  sharkStartSshStream: (req: SharkSshStartRequest, onEvent: (ev: SharkStreamEvent) => void) => {
    const channel = new Channel<SharkStreamEvent>();
    channel.onmessage = onEvent;
    return invoke<void>('native_shark_start_ssh_stream', { req, onEvent: channel });
  },
  sharkStop: () => invoke<number>('native_shark_stop'),
  sharkClear: () => invoke<void>('native_shark_clear'),
  sharkPacketDetail: (packetNo: number) =>
    invoke<SharkPacketDetail>('native_shark_packet_detail', { packetNo }),
  sharkFollowStream: (streamKey: string) =>
    invoke<SharkFollowStreamResult>('native_shark_follow_stream', { streamKey }),
  sharkImportBase64: (contentBase64: string, sourceName?: string) =>
    invoke<SharkImportResult>('native_shark_import_base64', { contentBase64, sourceName }),
  sharkExportPcapngBase64: (packetNos?: number[]) =>
    invoke<string>('native_shark_export_pcapng_base64', { packetNos }),
  sharkSavePcapngFile: (suggestedName: string, packetNos?: number[]) =>
    invoke<SharkSaveResult>('native_shark_save_pcapng_file', { suggestedName, packetNos }),
  sharkOpenExportDir: () => invoke<string>('native_shark_open_export_dir'),
  sharkSendPacket: (req: SharkSendPacketRequest) =>
    invoke<SharkInjectResult>('native_shark_send_packet', { req }),
  sharkReplayPcap: (req: SharkReplayRequest) =>
    invoke<SharkInjectResult>('native_shark_replay_pcap', { req }),
  sharkReplayCancel: () => invoke<void>('native_shark_replay_cancel'),
  batchExecStream: (req: BatchExecRequest, onEvent: (ev: BatchExecEvent) => void) => {
    const channel = new Channel<BatchExecEvent>();
    channel.onmessage = onEvent;
    return invoke<BatchExecSummary>('native_batch_exec_stream', { req, onEvent: channel });
  },
  batchCancel: () => invoke<void>('native_batch_cancel'),
  logOpen: (path: string, forcedCharset?: string) =>
    invoke<LogFileMeta>('native_log_open', { path, forcedCharset }),
  logReadLines: (path: string, startLine: number, lineCount = 200, forcedCharset?: string) =>
    invoke<LogLinesPage>('native_log_read_lines', { path, startLine, lineCount, forcedCharset }),
  logFilter: (req: LogFilterRequest) =>
    invoke<LogFilterResult>('native_log_filter', { req }),
  logExportFiltered: (req: LogExportRequest) =>
    invoke<LogExportResult>('native_log_export_filtered', { req }),
  logReadHex: (path: string, offset = 0, length = 1024) =>
    invoke<LogHexSlice>('native_log_read_hex', { path, offset, length }),
  logListRecentLogs: () =>
    invoke<RecentLogFileEntry[]>('native_log_list_recent_logs'),
  logConvertEncoding: (req: LogConvertRequest) =>
    invoke<LogConvertResult>('native_log_convert_encoding', { req }),
  textReadFile: (path: string, forcedCharset?: string) =>
    invoke<TextFileContent>('native_text_read_file', { path, forcedCharset }),
  textWriteFile: (req: TextWriteRequest) =>
    invoke<TextWriteResult>('native_text_write_file', { req }),
  pickOpenFile: (prompt?: string) =>
    invoke<string | null>('native_pick_open_file', { prompt }),
  pickSaveFile: (suggestedName?: string, defaultDir?: string) =>
    invoke<string | null>('native_pick_save_file', { suggestedName, defaultDir }),
  pluginsList: () => invoke<InstalledPlugin[]>('native_plugins_list'),
  pluginsInstallBase64: (contentBase64: string, sourceLabel?: string) =>
    invoke<InstalledPlugin>('native_plugins_install_base64', { contentBase64, sourceLabel }),
  pluginsInstallFile: (path: string) =>
    invoke<InstalledPlugin>('native_plugins_install_file', { path }),
  pluginsAddDevDir: (path: string) =>
    invoke<InstalledPlugin>('native_plugins_add_dev_dir', { path }),
  pluginsSetEnabled: (id: string, enabled: boolean) =>
    invoke<InstalledPlugin[]>('native_plugins_set_enabled', { id, enabled }),
  pluginsUninstall: (id: string) =>
    invoke<InstalledPlugin[]>('native_plugins_uninstall', { id }),
  pluginsOpenDir: () => invoke<string>('native_plugins_open_dir'),
  pluginsReadEntry: (id: string) => invoke<PluginEntryBundle>('native_plugins_read_entry', { id }),
  pluginsStorageGet: (pluginId: string, key: string) =>
    invoke<unknown>('native_plugins_storage_get', { pluginId, key }),
  pluginsStorageSet: (pluginId: string, key: string, value: unknown) =>
    invoke<void>('native_plugins_storage_set', { pluginId, key, value }),
  pluginsStorageDelete: (pluginId: string, key: string) =>
    invoke<void>('native_plugins_storage_delete', { pluginId, key }),
  pluginsFetchRegistry: (registryUrl: string, proxyMode?: string, proxyUrl?: string) =>
    invoke<RemoteRegistryCatalog>('native_plugins_fetch_registry', { registryUrl, proxyMode, proxyUrl }),
  pluginsInstallFromUrl: (
    downloadUrl: string,
    expectedSha256?: string,
    proxyMode?: string,
    proxyUrl?: string,
    mirrorPrefix?: string,
  ) =>
    invoke<InstalledPlugin>('native_plugins_install_from_url', {
      downloadUrl,
      expectedSha256,
      proxyMode,
      proxyUrl,
      mirrorPrefix,
    }),
  vaultStatus: () => invoke<VaultStatus>('native_vault_status'),
  vaultInit: (masterPassword: string, autoLockMins = 15) =>
    invoke<VaultStatus>('native_vault_init', { masterPassword, autoLockMins }),
  vaultUnlock: (masterPassword: string) =>
    invoke<VaultStatus>('native_vault_unlock', { masterPassword }),
  vaultLock: () => invoke<VaultStatus>('native_vault_lock'),
  vaultSetAutoLock: (mins: number) =>
    invoke<VaultStatus>('native_vault_set_auto_lock', { mins }),
  vaultListEntries: () => invoke<VaultEntrySummary[]>('native_vault_list_entries'),
  vaultGetEntry: (id: string) => invoke<VaultEntry>('native_vault_get_entry', { id }),
  vaultUpsertEntry: (entry: VaultEntry) =>
    invoke<VaultEntrySummary>('native_vault_upsert_entry', { entry }),
  vaultDeleteEntry: (id: string) => invoke<VaultStatus>('native_vault_delete_entry', { id }),
  vaultChangePassword: (oldPassword: string, newPassword: string) =>
    invoke<VaultStatus>('native_vault_change_password', { oldPassword, newPassword }),
  vaultExportEncrypted: () => invoke<string>('native_vault_export_encrypted'),
  vaultImportEncrypted: (envelopeJson: string, importPassword: string, merge = true) =>
    invoke<VaultStatus>('native_vault_import_encrypted', { envelopeJson, importPassword, merge }),
  traySetCloseBehavior: (minimizeToTray: boolean) =>
    invoke<void>('native_tray_set_close_behavior', { minimizeToTray }),
  trayUpdateStatus: (tooltip: string, monitorSummary: string, hasAlert: boolean) =>
    invoke<void>('native_tray_update_status', { tooltip, monitorSummary, hasAlert }),
  sendOsNotification: (title: string, body: string, urgent = false) =>
    invoke<void>('native_send_os_notification', { title, body, urgent }),
  openExternalUrl: (url: string) => invoke<void>('native_open_external_url', { url }),
};

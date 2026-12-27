/**
 * Pure helpers for merging Android native ConnectivityManager / WifiManager
 * network snapshots into NetPulse's shared SystemInfo & WifiAnalysis models.
 */

export interface AndroidNativeNetworkInfo {
  interfaceName?: string | null;
  transport?: string | null;
  defaultGateway?: string | null;
  primaryIpv4?: string | null;
  primaryPrefix?: number | null;
  primaryIpv6?: string | null;
  dnsServers?: string[];
  httpProxy?: string | null;
  wifiSsid?: string | null;
  wifiRssi?: number | null;
  wifiLinkSpeedMbps?: number | null;
  wifiFreqMhz?: number | null;
}

export function parseAndroidNetworkInfoJson(raw: string | null | undefined): AndroidNativeNetworkInfo | null {
  if (!raw || typeof raw !== 'string') return null;
  try {
    const obj = JSON.parse(raw) as Record<string, unknown>;
    if (!obj || typeof obj !== 'object') return null;
    const strOrNull = (v: unknown): string | null =>
      typeof v === 'string' && v.trim().length > 0 ? v.trim() : null;
    const numOrNull = (v: unknown): number | null =>
      typeof v === 'number' && Number.isFinite(v) ? v : null;
    const dnsRaw = Array.isArray(obj.dnsServers) ? obj.dnsServers : [];
    return {
      interfaceName: strOrNull(obj.interfaceName),
      transport: strOrNull(obj.transport),
      defaultGateway: strOrNull(obj.defaultGateway),
      primaryIpv4: strOrNull(obj.primaryIpv4),
      primaryPrefix: numOrNull(obj.primaryPrefix),
      primaryIpv6: strOrNull(obj.primaryIpv6),
      dnsServers: dnsRaw.filter((x): x is string => typeof x === 'string' && x.trim().length > 0),
      httpProxy: strOrNull(obj.httpProxy),
      wifiSsid: strOrNull(obj.wifiSsid),
      wifiRssi: numOrNull(obj.wifiRssi),
      wifiLinkSpeedMbps: numOrNull(obj.wifiLinkSpeedMbps),
      wifiFreqMhz: numOrNull(obj.wifiFreqMhz),
    };
  } catch {
    return null;
  }
}

export function prefixToIpv4Mask(prefix: number): string | null {
  if (!Number.isInteger(prefix) || prefix < 0 || prefix > 32) return null;
  const mask = prefix === 0 ? 0 : (0xffffffff << (32 - prefix)) >>> 0;
  return `${(mask >>> 24) & 255}.${(mask >>> 16) & 255}.${(mask >>> 8) & 255}.${mask & 255}`;
}

export function ipv4ToCidr(ip: string, prefix: number): string | null {
  const parts = ip.split('.').map(Number);
  if (parts.length !== 4 || parts.some((n) => !Number.isInteger(n) || n < 0 || n > 255)) return null;
  if (!Number.isInteger(prefix) || prefix < 0 || prefix > 32) return null;
  const ipInt = (((parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3]) >>> 0);
  const mask = prefix === 0 ? 0 : (0xffffffff << (32 - prefix)) >>> 0;
  const net = (ipInt & mask) >>> 0;
  return `${(net >>> 24) & 255}.${(net >>> 16) & 255}.${(net >>> 8) & 255}.${net & 255}/${prefix}`;
}

export function wifiFreqToBandAndChannel(freqMhz: number | null | undefined): { band: string | null; channel: number | null } {
  if (typeof freqMhz !== 'number' || !Number.isFinite(freqMhz)) return { band: null, channel: null };
  if (freqMhz === 2484) return { band: '2.4 GHz', channel: 14 };
  if (freqMhz >= 2412 && freqMhz <= 2472) {
    return { band: '2.4 GHz', channel: Math.round((freqMhz - 2407) / 5) };
  }
  if (freqMhz >= 5180 && freqMhz <= 5885) {
    return { band: '5 GHz', channel: Math.round((freqMhz - 5000) / 5) };
  }
  if (freqMhz >= 5955 && freqMhz <= 7115) {
    return { band: '6 GHz', channel: Math.round((freqMhz - 5950) / 5) };
  }
  return { band: null, channel: null };
}

export function rssiToSignalPct(rssiDbm: number | null | undefined): number | null {
  if (typeof rssiDbm !== 'number' || !Number.isFinite(rssiDbm)) return null;
  if (rssiDbm <= -100) return 0;
  if (rssiDbm >= -50) return 100;
  return Math.round(2 * (rssiDbm + 100));
}

export interface MergeableSystemNetInfo {
  os: string;
  arch: string;
  hostname: string;
  primaryIpv4: string | null;
  primaryMask: string | null;
  primaryCidr: string | null;
  defaultGateway: string | null;
  dnsServers?: string[];
  proxy: {
    httpEnabled: boolean;
    httpProxy: string | null;
    httpsEnabled: boolean;
    httpsProxy: string | null;
    pacEnabled: boolean;
    pacUrl: string | null;
  };
  interfaces: Array<{
    name: string;
    ipv4: string | null;
    ipv4Mask: string | null;
    ipv4Cidr: string | null;
    ipv4Prefix: number | null;
    ipv6: string | null;
    mac: string | null;
    isLoopback: boolean;
  }>;
  arpEntries: Array<{ ip: string; mac: string }>;
}

export function mergeAndroidSystemInfo<T extends MergeableSystemNetInfo>(
  base: T,
  androidNet: AndroidNativeNetworkInfo | null,
): T {
  if (!androidNet) return base;
  const primaryIpv4 = base.primaryIpv4 || androidNet.primaryIpv4 || null;
  const prefix = androidNet.primaryPrefix ?? null;
  const primaryMask = base.primaryMask || (prefix !== null ? prefixToIpv4Mask(prefix) : null);
  const primaryCidr = base.primaryCidr || (primaryIpv4 && prefix !== null ? ipv4ToCidr(primaryIpv4, prefix) : null);
  const defaultGateway = base.defaultGateway || androidNet.defaultGateway || null;
  const dnsServers =
    base.dnsServers && base.dnsServers.length > 0
      ? base.dnsServers
      : androidNet.dnsServers && androidNet.dnsServers.length > 0
        ? androidNet.dnsServers
        : undefined;

  const hasExistingProxy = base.proxy.httpEnabled || base.proxy.httpsEnabled;
  const proxy =
    !hasExistingProxy && androidNet.httpProxy
      ? {
          ...base.proxy,
          httpEnabled: true,
          httpProxy: androidNet.httpProxy,
          httpsEnabled: true,
          httpsProxy: androidNet.httpProxy,
        }
      : base.proxy;

  let interfaces = base.interfaces;
  if (androidNet.interfaceName && !interfaces.some((i) => i.name === androidNet.interfaceName)) {
    interfaces = [
      {
        name: androidNet.interfaceName,
        ipv4: androidNet.primaryIpv4 ?? null,
        ipv4Mask: prefix !== null ? prefixToIpv4Mask(prefix) : null,
        ipv4Cidr: androidNet.primaryIpv4 && prefix !== null ? ipv4ToCidr(androidNet.primaryIpv4, prefix) : null,
        ipv4Prefix: prefix,
        ipv6: androidNet.primaryIpv6 ?? null,
        mac: null,
        isLoopback: false,
      },
      ...interfaces,
    ];
  }

  return {
    ...base,
    primaryIpv4,
    primaryMask,
    primaryCidr,
    defaultGateway,
    dnsServers,
    proxy,
    interfaces,
  };
}

export interface MergeableWifiAnalysis {
  os: string;
  supported: boolean;
  current: {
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
  };
  networks: unknown[];
  channels2g: unknown[];
  channels5g: unknown[];
  recommended2g: number[];
  recommended5g: number[];
  elapsedMs: number;
  note: string | null;
}

export function mergeAndroidWifiAnalysis<T extends MergeableWifiAnalysis>(
  base: T,
  androidNet: AndroidNativeNetworkInfo | null,
): T {
  if (!androidNet || androidNet.transport !== 'wifi') return base;
  if (base.current.connected && base.current.rssiDbm !== null) return base;
  const { band, channel } = wifiFreqToBandAndChannel(androidNet.wifiFreqMhz);
  const rssiDbm = base.current.rssiDbm ?? androidNet.wifiRssi ?? null;
  const signalPct = base.current.signalPct ?? rssiToSignalPct(rssiDbm);
  return {
    ...base,
    supported: true,
    current: {
      ...base.current,
      connected: true,
      interface: base.current.interface || androidNet.interfaceName || 'wlan0',
      ssid: base.current.ssid || androidNet.wifiSsid || '已连接 Wi-Fi（系统隐私保护隐藏 SSID）',
      band: base.current.band || band,
      channel: base.current.channel ?? channel,
      rssiDbm,
      signalPct,
      txRateMbps: base.current.txRateMbps ?? androidNet.wifiLinkSpeedMbps ?? null,
    },
    note:
      base.note ||
      'Android 系统限制应用免定位权限扫描周边 Wi-Fi 列表；当前已通过系统无线接口读取本机链路信号、频段与协商速率。',
  };
}

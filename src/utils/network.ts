// WHATWG Fetch standard "bad port" list blocked by browsers for fetch/WebSocket.
export const BROWSER_BAD_PORTS = new Set([
  1, 7, 9, 11, 13, 15, 17, 19, 20, 21, 22, 23, 25, 37, 42, 43, 53, 69, 77, 79,
  87, 95, 101, 102, 103, 104, 109, 110, 111, 113, 115, 117, 119, 123, 135, 137,
  139, 143, 161, 179, 389, 427, 465, 512, 513, 514, 515, 526, 530, 531, 532,
  540, 548, 554, 556, 563, 587, 601, 636, 989, 990, 993, 995, 1719, 1720, 1723,
  2049, 3659, 4045, 5060, 5061, 6000, 6566, 6665, 6666, 6667, 6668, 6669, 6697,
  10080,
]);

export interface PublicIpInfo {
  ip: string;
  country?: string;
  region?: string;
  city?: string;
  isp?: string;
  asn?: string;
  source?: string;
  error?: string;
}

export async function fetchWithTimeout(url: string, init: RequestInit = {}, timeoutMs = 5000): Promise<Response> {
  const ctrl = new AbortController();
  const timer = window.setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    return await fetch(url, { ...init, signal: ctrl.signal });
  } finally {
    window.clearTimeout(timer);
  }
}

export async function detectPublicIp(version: 4 | 6, timeoutMs = 4500): Promise<string | null> {
  const endpoints =
    version === 4
      ? ['https://api4.ipify.org?format=json', 'https://api.ip.sb/jsonip']
      : ['https://api6.ipify.org?format=json'];
  for (const url of endpoints) {
    try {
      const res = await fetchWithTimeout(url, { cache: 'no-store' }, timeoutMs);
      if (!res.ok) continue;
      const data = (await res.json()) as { ip?: string };
      if (data.ip && (version === 4 ? !data.ip.includes(':') : data.ip.includes(':'))) {
        return data.ip.trim();
      }
    } catch {
      // Try next
    }
  }
  return null;
}

export async function lookupIpGeo(ip: string, timeoutMs = 5000): Promise<PublicIpInfo> {
  const target = ip.trim();
  if (!target) return { ip: '', error: '请输入 IP 地址' };
  try {
    const res = await fetchWithTimeout(`https://ipwho.is/${encodeURIComponent(target)}?lang=zh-CN`, {}, timeoutMs);
    if (res.ok) {
      const m = (await res.json()) as Record<string, unknown>;
      if (m.success === true) {
        const conn = (m.connection ?? {}) as Record<string, unknown>;
        return {
          ip: String(m.ip ?? target),
          country: m.country ? String(m.country) : undefined,
          region: m.region ? String(m.region) : undefined,
          city: m.city ? String(m.city) : undefined,
          isp: conn.isp ? String(conn.isp) : conn.org ? String(conn.org) : undefined,
          asn: conn.asn ? `AS${conn.asn}` : undefined,
          source: 'ipwho.is',
        };
      }
      return { ip: target, error: String(m.message ?? '未查到归属地（可能是私网地址）') };
    }
  } catch {
    // Fallback below
  }
  try {
    const res = await fetchWithTimeout(`https://freeipapi.com/api/json/${encodeURIComponent(target)}`, {}, timeoutMs);
    if (res.ok) {
      const m = (await res.json()) as Record<string, unknown>;
      if (m.countryName && m.countryName !== '-') {
        return {
          ip: String(m.ipAddress ?? target),
          country: String(m.countryName),
          region: m.regionName && m.regionName !== '-' ? String(m.regionName) : undefined,
          city: m.cityName && m.cityName !== '-' ? String(m.cityName) : undefined,
          isp: m.asnOrganization ? String(m.asnOrganization) : undefined,
          asn: m.asn ? `AS${m.asn}` : undefined,
          source: 'freeipapi.com',
        };
      }
    }
  } catch {
    // Ignore
  }
  try {
    const res = await fetchWithTimeout(`https://api.ip.sb/geoip/${encodeURIComponent(target)}`, {}, timeoutMs);
    if (res.ok) {
      const m = (await res.json()) as Record<string, unknown>;
      if (m.country) {
        return {
          ip: String(m.ip ?? target),
          country: String(m.country),
          region: m.region ? String(m.region) : undefined,
          city: m.city ? String(m.city) : undefined,
          isp: m.isp ? String(m.isp) : m.organization ? String(m.organization) : undefined,
          asn: m.asn ? `AS${m.asn}` : undefined,
          source: 'ip.sb',
        };
      }
    }
  } catch {
    // Ignore
  }
  return { ip: target, error: '归属地服务暂不可达或被浏览器拦截' };
}

export function locationText(info: PublicIpInfo): string {
  const seen = new Set<string>();
  return [info.country, info.region, info.city]
    .filter((v): v is string => Boolean(v && v.trim()))
    .filter((v) => {
      if (seen.has(v)) return false;
      seen.add(v);
      return true;
    })
    .join(' · ');
}

export interface BrowserProbeResult {
  ok: boolean;
  status: 'reachable' | 'ws_open' | 'ws_error' | 'timeout' | 'blocked' | 'error';
  rttMs: number | null;
  message: string;
}

export async function browserHttpPing(url: string, timeoutMs: number, bustCache: boolean): Promise<BrowserProbeResult> {
  let targetUrl = url;
  if (bustCache) {
    const sep = targetUrl.includes('?') ? '&' : '?';
    targetUrl = `${targetUrl}${sep}_np=${Date.now()}_${Math.random().toString(36).slice(2, 6)}`;
  }
  const ctrl = new AbortController();
  let timedOut = false;
  const timer = window.setTimeout(() => {
    timedOut = true;
    ctrl.abort();
  }, timeoutMs);
  const t0 = performance.now();
  try {
    const res = await fetch(targetUrl, {
      method: 'GET',
      mode: 'no-cors',
      cache: 'no-store',
      credentials: 'omit',
      redirect: 'follow',
      signal: ctrl.signal,
    });
    const rttMs = Math.max(0.1, performance.now() - t0);
    const note = res.type === 'opaque' ? 'HTTP(S) 可达（no-cors 隐藏状态码）' : `HTTP ${res.status}`;
    return { ok: true, status: 'reachable', rttMs, message: note };
  } catch (err) {
    if (timedOut) {
      return { ok: false, status: 'timeout', rttMs: null, message: `超时 (${timeoutMs} ms)` };
    }
    const msg = err instanceof Error ? err.message : String(err);
    return { ok: false, status: 'error', rttMs: null, message: `无法连接（DNS / TLS / 拒绝 / 被拦截：${msg}）` };
  } finally {
    window.clearTimeout(timer);
  }
}

export function browserWsProbe(url: string, timeoutMs: number): Promise<BrowserProbeResult> {
  return new Promise((resolve) => {
    let settled = false;
    const finish = (r: BrowserProbeResult) => {
      if (settled) return;
      settled = true;
      window.clearTimeout(timer);
      resolve(r);
    };
    const t0 = performance.now();
    let ws: WebSocket;
    try {
      ws = new WebSocket(url);
    } catch (err) {
      finish({
        ok: false,
        status: 'blocked',
        rttMs: null,
        message: `浏览器拒绝建立连接：${err instanceof Error ? err.message : String(err)}`,
      });
      return;
    }
    const timer = window.setTimeout(() => {
      try {
        ws.close();
      } catch {
        // Ignore
      }
      finish({ ok: false, status: 'timeout', rttMs: null, message: `握手超时 (${timeoutMs} ms)` });
    }, timeoutMs);
    ws.onopen = () => {
      const rttMs = Math.max(0.1, performance.now() - t0);
      try {
        ws.close();
      } catch {
        // Ignore
      }
      finish({ ok: true, status: 'ws_open', rttMs, message: 'WebSocket 握手成功' });
    };
    ws.onerror = () => {
      const rttMs = Math.max(0.1, performance.now() - t0);
      finish({
        ok: false,
        status: 'ws_error',
        rttMs,
        message: '握手失败（可能是目标非 WS 服务、端口关闭、TLS 错误或 DNS 失败；浏览器不区分细因）',
      });
    };
  });
}

export const DNS_RECORD_TYPES = ['A', 'AAAA', 'CNAME', 'MX', 'TXT', 'NS', 'SOA', 'SRV', 'CAA', 'PTR'] as const;

export const DOH_RESOLVERS = [
  { id: 'ali', name: '阿里 DoH', endpoint: 'https://dns.alidns.com/resolve', region: '国内' },
  { id: 'tencent', name: '腾讯 DoH', endpoint: 'https://doh.pub/resolve', region: '国内' },
  { id: 'cf', name: 'Cloudflare DoH', endpoint: 'https://cloudflare-dns.com/dns-query', region: '海外' },
  { id: 'google', name: 'Google DoH', endpoint: 'https://dns.google/resolve', region: '海外' },
] as const;

const DNS_TYPE_NAMES: Record<number, string> = {
  1: 'A', 2: 'NS', 5: 'CNAME', 6: 'SOA', 12: 'PTR', 15: 'MX', 16: 'TXT', 28: 'AAAA', 33: 'SRV', 257: 'CAA',
};

export interface DnsAnswer {
  type: string;
  ttl: number;
  data: string;
}

export interface DnsResult {
  id: string;
  name: string;
  region: string;
  rttMs: number;
  answers: DnsAnswer[];
  error?: string;
}

export async function queryDoh(
  resolver: (typeof DOH_RESOLVERS)[number],
  domain: string,
  type: string,
  timeoutMs = 5500,
): Promise<DnsResult> {
  const url = `${resolver.endpoint}?name=${encodeURIComponent(domain)}&type=${encodeURIComponent(type)}`;
  const t0 = performance.now();
  try {
    const res = await fetchWithTimeout(url, { headers: { Accept: 'application/dns-json' }, cache: 'no-store' }, timeoutMs);
    const rttMs = Math.round(performance.now() - t0);
    if (!res.ok) return { ...resolver, rttMs, answers: [], error: `HTTP ${res.status}` };
    const data = (await res.json()) as { Status?: number; Answer?: Array<{ type: number; TTL: number; data: string }> };
    if (data.Status === 3) return { ...resolver, rttMs, answers: [], error: 'NXDOMAIN（域名不存在）' };
    if (data.Status && data.Status !== 0) return { ...resolver, rttMs, answers: [], error: `DNS 状态码 ${data.Status}` };
    const answers = (data.Answer ?? []).map((a) => ({
      type: DNS_TYPE_NAMES[a.type] ?? String(a.type),
      ttl: a.TTL ?? 0,
      data: String(a.data ?? '').replace(/^"|"$/g, ''),
    }));
    return { ...resolver, rttMs, answers };
  } catch (err) {
    const rttMs = Math.round(performance.now() - t0);
    const aborted = err instanceof DOMException && err.name === 'AbortError';
    return { ...resolver, rttMs, answers: [], error: aborted ? '超时或无法连接' : '请求失败（网络不可达或受代理影响）' };
  }
}

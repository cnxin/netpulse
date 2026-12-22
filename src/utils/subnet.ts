export function parseIpv4(raw: string): number | null {
  const s = raw.trim();
  const m = s.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
  if (!m) return null;
  let n = 0;
  for (let i = 1; i <= 4; i++) {
    const oct = Number(m[i]);
    if (oct < 0 || oct > 255) return null;
    n = (n * 256) + oct;
  }
  return n >>> 0;
}

export function ipv4ToString(n: number): string {
  const u = n >>> 0;
  return `${(u >>> 24) & 255}.${(u >>> 16) & 255}.${(u >>> 8) & 255}.${u & 255}`;
}

export function ipv4Mask(prefix: number): number {
  if (prefix <= 0) return 0;
  if (prefix >= 32) return 0xffffffff >>> 0;
  return (0xffffffff << (32 - prefix)) >>> 0;
}

export function maskToPrefix(mask: number): number | null {
  const u = mask >>> 0;
  const inv = (~u) >>> 0;
  if (((inv + 1) & inv) !== 0) return null;
  let p = 0;
  for (let i = 31; i >= 0; i--) {
    if ((u >>> i) & 1) p++;
    else break;
  }
  return p;
}

export function classifyIpv4(n: number): { cls: string; scope: string } {
  const a = (n >>> 24) & 255;
  const b = (n >>> 16) & 255;
  const c = (n >>> 8) & 255;
  const cls = a < 128 ? 'A 类' : a < 192 ? 'B 类' : a < 224 ? 'C 类' : a < 240 ? 'D 类（组播）' : 'E 类（保留）';
  if (a === 10) return { cls, scope: '私网 (RFC 1918)' };
  if (a === 172 && b >= 16 && b <= 31) return { cls, scope: '私网 (RFC 1918)' };
  if (a === 192 && b === 168) return { cls, scope: '私网 (RFC 1918)' };
  if (a === 127) return { cls, scope: '本机环回 (Loopback)' };
  if (a === 100 && b >= 64 && b <= 127) return { cls, scope: '运营商级 NAT (CGNAT)' };
  if (a === 169 && b === 254) return { cls, scope: '链路本地 (APIPA)' };
  if (a === 198 && (b === 18 || b === 19)) return { cls, scope: '基准测试 / TUN (RFC 2544)' };
  if ((a === 192 && b === 0 && c === 2) || (a === 198 && b === 51 && c === 100) || (a === 203 && b === 0 && c === 113)) {
    return { cls, scope: '文档示例 (RFC 5737)' };
  }
  if (a >= 224 && a <= 239) return { cls, scope: '组播地址' };
  if (a === 0) return { cls, scope: '当前网络 / 未指定' };
  if (a >= 240) return { cls, scope: '保留地址' };
  return { cls, scope: '公网单播' };
}

export interface Ipv4SubnetInfo {
  ip: string;
  ipInt: number;
  prefix: number;
  mask: string;
  wildcard: string;
  network: string;
  broadcast: string;
  firstUsable: string;
  lastUsable: string;
  total: number;
  usable: number;
  cls: string;
  scope: string;
  binary: string;
}

export function calcIpv4Subnet(raw: string, fallbackPrefix = 24): Ipv4SubnetInfo | null {
  const s = raw.trim();
  if (!s) return null;
  let ipStr = s;
  let prefix = fallbackPrefix;
  if (s.includes('/')) {
    const [left, right] = s.split('/');
    ipStr = left.trim();
    const r = right.trim();
    if (/^\d+$/.test(r)) {
      prefix = Number(r);
    } else {
      const mInt = parseIpv4(r);
      if (mInt === null) return null;
      const p = maskToPrefix(mInt);
      if (p === null) return null;
      prefix = p;
    }
  }
  if (!Number.isInteger(prefix) || prefix < 0 || prefix > 32) return null;
  const ipInt = parseIpv4(ipStr);
  if (ipInt === null) return null;
  const maskInt = ipv4Mask(prefix);
  const wildInt = (~maskInt) >>> 0;
  const netInt = (ipInt & maskInt) >>> 0;
  const bcastInt = (netInt | wildInt) >>> 0;
  const total = 2 ** (32 - prefix);
  let usable: number;
  let firstInt: number;
  let lastInt: number;
  if (prefix === 32) {
    usable = 1;
    firstInt = netInt;
    lastInt = netInt;
  } else if (prefix === 31) {
    usable = 2; // RFC 3021 point-to-point
    firstInt = netInt;
    lastInt = bcastInt;
  } else {
    usable = total - 2;
    firstInt = (netInt + 1) >>> 0;
    lastInt = (bcastInt - 1) >>> 0;
  }
  const { cls, scope } = classifyIpv4(ipInt);
  return {
    ip: ipv4ToString(ipInt),
    ipInt,
    prefix,
    mask: ipv4ToString(maskInt),
    wildcard: ipv4ToString(wildInt),
    network: ipv4ToString(netInt),
    broadcast: ipv4ToString(bcastInt),
    firstUsable: ipv4ToString(firstInt),
    lastUsable: ipv4ToString(lastInt),
    total,
    usable,
    cls,
    scope,
    binary: ipInt.toString(2).padStart(32, '0'),
  };
}

export interface VlsmRow {
  label: string;
  needed: number;
  cidr: string;
  allocated: number;
  mask: string;
  range: string;
}

export function splitVlsm(baseCidr: string, requests: Array<{ label: string; hosts: number }>): { rows?: VlsmRow[]; error?: string } {
  const base = calcIpv4Subnet(baseCidr);
  if (!base) return { error: '基础网段格式无效，请输入如 192.168.0.0/24' };
  const valid = requests.filter((r) => Number.isFinite(r.hosts) && r.hosts > 0);
  if (valid.length === 0) return { error: '请至少填写一个正整数主机数需求' };
  const sorted = [...valid].sort((a, b) => b.hosts - a.hosts);
  let cursor = parseIpv4(base.network)!;
  const end = parseIpv4(base.broadcast)!;
  const rows: VlsmRow[] = [];
  for (const req of sorted) {
    const hostBits = req.hosts === 1 ? 0 : Math.ceil(Math.log2(req.hosts + 2));
    const prefix = Math.max(0, 32 - hostBits);
    const size = 2 ** (32 - prefix);
    if (cursor % size !== 0) {
      cursor += size - (cursor % size);
    }
    if (cursor + size - 1 > end) {
      return { error: `基础网段空间不足，无法为「${req.label}」（${req.hosts} 台）分配 /${prefix}` };
    }
    const sub = calcIpv4Subnet(`${ipv4ToString(cursor)}/${prefix}`)!;
    rows.push({
      label: req.label,
      needed: req.hosts,
      cidr: `${sub.network}/${prefix}`,
      allocated: sub.usable,
      mask: sub.mask,
      range: prefix >= 31 ? `${sub.firstUsable} – ${sub.lastUsable}` : `${sub.firstUsable} – ${sub.lastUsable}`,
    });
    cursor += size;
  }
  return { rows };
}

export function summarizeIpv4Cidrs(lines: string[]): { cidrs?: string[]; error?: string } {
  const ranges: Array<[number, number]> = [];
  for (const raw of lines) {
    const s = raw.trim();
    if (!s) continue;
    const sub = calcIpv4Subnet(s, 32);
    if (!sub) return { error: `无效条目：${s}` };
    ranges.push([parseIpv4(sub.network)!, parseIpv4(sub.broadcast)!]);
  }
  if (ranges.length === 0) return { error: '请输入至少一条 IPv4 地址或 CIDR' };
  ranges.sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  const merged: Array<[number, number]> = [];
  for (const r of ranges) {
    const prev = merged[merged.length - 1];
    if (!prev || r[0] > prev[1] + 1) merged.push([r[0], r[1]]);
    else if (r[1] > prev[1]) prev[1] = r[1];
  }
  const out: string[] = [];
  for (let [start, end] of merged) {
    while (start <= end) {
      let maxBits = 32;
      while (maxBits > 0) {
        const size = 2 ** (32 - (maxBits - 1));
        if (start % size !== 0 || start + size - 1 > end) break;
        maxBits--;
      }
      out.push(`${ipv4ToString(start)}/${maxBits}`);
      start += 2 ** (32 - maxBits);
    }
  }
  return { cidrs: out };
}

export function parseIpv6(raw: string): bigint | null {
  let s = raw.trim().replace(/^\[|\]$/g, '').split('%')[0];
  if (!s || !s.includes(':')) return null;
  // Embedded IPv4 suffix
  const lastColon = s.lastIndexOf(':');
  const tail = s.slice(lastColon + 1);
  if (tail.includes('.')) {
    const v4 = parseIpv4(tail);
    if (v4 === null) return null;
    s = `${s.slice(0, lastColon + 1)}${((v4 >>> 16) & 0xffff).toString(16)}:${(v4 & 0xffff).toString(16)}`;
  }
  const halves = s.split('::');
  if (halves.length > 2) return null;
  const left = halves[0] ? halves[0].split(':') : [];
  const right = halves.length === 2 && halves[1] ? halves[1].split(':') : [];
  const missing = 8 - left.length - right.length;
  if (halves.length === 1 && missing !== 0) return null;
  if (halves.length === 2 && missing < 1) return null;
  const groups = [...left, ...Array(missing).fill('0'), ...right];
  let acc = 0n;
  for (const g of groups) {
    if (!/^[0-9a-fA-F]{1,4}$/.test(g)) return null;
    acc = (acc << 16n) | BigInt(parseInt(g, 16));
  }
  return acc;
}

export function ipv6Expand(n: bigint): string {
  const parts: string[] = [];
  for (let i = 7; i >= 0; i--) {
    parts.push(((n >> BigInt(i * 16)) & 0xffffn).toString(16).padStart(4, '0'));
  }
  return parts.join(':');
}

export function ipv6Compress(n: bigint): string {
  const parts: number[] = [];
  for (let i = 7; i >= 0; i--) parts.push(Number((n >> BigInt(i * 16)) & 0xffffn));
  let bestStart = -1;
  let bestLen = 0;
  let curStart = -1;
  for (let i = 0; i <= 8; i++) {
    if (i < 8 && parts[i] === 0) {
      if (curStart === -1) curStart = i;
    } else if (curStart !== -1) {
      const len = i - curStart;
      if (len > bestLen && len >= 2) {
        bestStart = curStart;
        bestLen = len;
      }
      curStart = -1;
    }
  }
  const hex = parts.map((p) => p.toString(16));
  if (bestStart === -1) return hex.join(':');
  const head = hex.slice(0, bestStart).join(':');
  const tail = hex.slice(bestStart + bestLen).join(':');
  return `${head}::${tail}`;
}

export function classifyIpv6(n: bigint): string {
  if (n === 0n) return '未指定 (::)';
  if (n === 1n) return '本机环回 (::1)';
  if (n >> 120n === 0xffn) return '组播 (ff00::/8)';
  if (n >> 118n === 0x3fan) return '链路本地 (fe80::/10)';
  if (n >> 121n === 0x7en) return '唯一本地 ULA (fc00::/7)';
  if (n >> 32n === 0xffffn) return 'IPv4 映射 (::ffff:0:0/96)';
  if (n >> 96n === 0x20010db8n) return '文档示例 (2001:db8::/32)';
  if (n >> 125n === 1n) return '全球单播公网 (GUA 2000::/3)';
  return '保留 / 特殊前缀';
}

export function calcIpv6Subnet(raw: string): {
  expanded: string;
  compressed: string;
  prefix: number;
  network: string;
  last: string;
  scope: string;
} | null {
  const s = raw.trim();
  if (!s) return null;
  const [ipPart, pPart] = s.split('/');
  const prefix = pPart === undefined ? 64 : /^\d+$/.test(pPart.trim()) ? Number(pPart.trim()) : -1;
  if (prefix < 0 || prefix > 128) return null;
  const n = parseIpv6(ipPart);
  if (n === null) return null;
  const full = (1n << 128n) - 1n;
  const hostBits = BigInt(128 - prefix);
  const mask = prefix === 0 ? 0n : (full << hostBits) & full;
  const net = n & mask;
  const last = net | (full ^ mask);
  return {
    expanded: ipv6Expand(n),
    compressed: ipv6Compress(n),
    prefix,
    network: ipv6Compress(net),
    last: ipv6Compress(last),
    scope: classifyIpv6(n),
  };
}

export function normalizeMac(raw: string): string | null {
  const hex = raw.trim().replace(/[^0-9a-fA-F]/g, '').toUpperCase();
  return hex.length === 12 ? hex : null;
}

export function macToEui64(macRaw: string, prefixRaw = 'fe80::'): string | null {
  const hex = normalizeMac(macRaw);
  const p = parseIpv6(prefixRaw);
  if (!hex || p === null) return null;
  const bytes = [0, 2, 4, 6, 8, 10].map((i) => parseInt(hex.slice(i, i + 2), 16));
  bytes[0] ^= 0x02;
  const iid = [bytes[0], bytes[1], bytes[2], 0xff, 0xfe, bytes[3], bytes[4], bytes[5]].reduce(
    (acc, b) => (acc << 8n) | BigInt(b),
    0n,
  );
  const net = (p >> 64n) << 64n;
  return ipv6Compress(net | iid);
}

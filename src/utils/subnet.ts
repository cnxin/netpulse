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

// ---------------------------------------------------------------------------
// Qianyue-style IPv4 engineering utilities:
// 1. Route overlap / conflict detection
// 2. CIDR subtraction (remaining unallocated space)
// 3. Batch IP sort / dedup / mask conversion / ACL & route template generation
// ---------------------------------------------------------------------------

export interface ParsedIpv4Range {
  lineNo: number;
  raw: string;
  label: string;
  canonical: string;
  start: number;
  end: number;
  size: number;
  prefix: number | null;
}

export type OverlapRelation = 'duplicate' | 'contains' | 'contained_by' | 'overlap';

export interface RouteOverlapConflict {
  a: ParsedIpv4Range;
  b: ParsedIpv4Range;
  relation: OverlapRelation;
  overlapStart: string;
  overlapEnd: string;
  overlapCount: number;
}

export interface RouteOverlapReport {
  entries: ParsedIpv4Range[];
  invalidLines: Array<{ lineNo: number; raw: string }>;
  conflicts: RouteOverlapConflict[];
  totalCoveredAddresses: number;
  mergedCidrs: string[];
}

function rangesToMinimalCidrs(ranges: Array<[number, number]>): string[] {
  if (ranges.length === 0) return [];
  const sorted = [...ranges].sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  const merged: Array<[number, number]> = [];
  for (const r of sorted) {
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
  return out;
}

/**
 * Parses a single IPv4 entry: CIDR (`10.0.0.0/24`), dotted mask (`10.0.0.0 255.255.255.0` or `/255.255.255.0`),
 * wildcard mask (`10.0.0.0 0.0.0.255`), range (`10.0.0.1-10.0.0.50` or `10.0.0.1-50`), or plain host IP.
 * Optional trailing/leading note separated by `#` or `//` is preserved as `label`.
 */
export function parseIpv4Entry(rawLine: string, lineNo = 1): ParsedIpv4Range | null {
  let label = '';
  let body = rawLine.trim();
  if (!body) return null;

  const commentMatch = /^([^#]+?)\s*(?:#|\/\/)\s*(.+)$/.exec(body);
  if (commentMatch) {
    body = commentMatch[1].trim();
    label = commentMatch[2].trim();
  }

  // Range format: 192.168.1.10-192.168.1.50 or 192.168.1.10-50
  const rangeMatch = /^(\d{1,3}(?:\.\d{1,3}){3})\s*[-–~]\s*(\d{1,3}(?:\.\d{1,3}){3}|\d{1,3})$/.exec(body);
  if (rangeMatch) {
    const sInt = parseIpv4(rangeMatch[1]);
    if (sInt === null) return null;
    let eInt: number | null;
    if (rangeMatch[2].includes('.')) {
      eInt = parseIpv4(rangeMatch[2]);
    } else {
      const lastOct = Number(rangeMatch[2]);
      if (!Number.isInteger(lastOct) || lastOct < 0 || lastOct > 255) return null;
      eInt = ((sInt & 0xffffff00) | lastOct) >>> 0;
    }
    if (eInt === null) return null;
    const start = Math.min(sInt, eInt);
    const end = Math.max(sInt, eInt);
    const size = end - start + 1;
    // Detect whether the range is an exact aligned CIDR
    let prefix: number | null = null;
    if ((size & (size - 1)) === 0 && start % size === 0) {
      prefix = 32 - Math.round(Math.log2(size));
    }
    return {
      lineNo,
      raw: rawLine.trim(),
      label,
      canonical: prefix !== null ? `${ipv4ToString(start)}/${prefix}` : `${ipv4ToString(start)}-${ipv4ToString(end)}`,
      start,
      end,
      size,
      prefix,
    };
  }

  // Space-separated mask or wildcard: `10.0.0.0 255.255.255.0` or `10.0.0.0 0.0.0.255`
  const spaceMaskMatch = /^(\d{1,3}(?:\.\d{1,3}){3})\s+(\d{1,3}(?:\.\d{1,3}){3})$/.exec(body);
  if (spaceMaskMatch) {
    const ipInt = parseIpv4(spaceMaskMatch[1]);
    const secondInt = parseIpv4(spaceMaskMatch[2]);
    if (ipInt === null || secondInt === null) return null;
    let prefix = maskToPrefix(secondInt);
    if (prefix === null) {
      // Try wildcard mask (inverse of contiguous mask)
      const inv = (~secondInt) >>> 0;
      prefix = maskToPrefix(inv);
    }
    if (prefix === null) return null;
    const sub = calcIpv4Subnet(`${ipv4ToString(ipInt)}/${prefix}`);
    if (!sub) return null;
    const start = parseIpv4(sub.network)!;
    const end = parseIpv4(sub.broadcast)!;
    return {
      lineNo,
      raw: rawLine.trim(),
      label,
      canonical: `${sub.network}/${sub.prefix}`,
      start,
      end,
      size: end - start + 1,
      prefix: sub.prefix,
    };
  }

  // Standard CIDR / IP/mask / plain IP
  const sub = calcIpv4Subnet(body, 32);
  if (!sub) return null;
  const start = parseIpv4(sub.network)!;
  const end = parseIpv4(sub.broadcast)!;
  return {
    lineNo,
    raw: rawLine.trim(),
    label,
    canonical: `${sub.network}/${sub.prefix}`,
    start,
    end,
    size: end - start + 1,
    prefix: sub.prefix,
  };
}

export function detectRouteOverlaps(lines: string[]): RouteOverlapReport {
  const entries: ParsedIpv4Range[] = [];
  const invalidLines: Array<{ lineNo: number; raw: string }> = [];

  lines.forEach((raw, idx) => {
    const trimmed = raw.trim();
    if (!trimmed || trimmed.startsWith('#') || trimmed.startsWith('//')) return;
    const parsed = parseIpv4Entry(trimmed, idx + 1);
    if (!parsed) {
      invalidLines.push({ lineNo: idx + 1, raw: trimmed });
    } else {
      entries.push(parsed);
    }
  });

  const conflicts: RouteOverlapConflict[] = [];
  for (let i = 0; i < entries.length; i++) {
    for (let j = i + 1; j < entries.length; j++) {
      const a = entries[i];
      const b = entries[j];
      const ovStart = Math.max(a.start, b.start);
      const ovEnd = Math.min(a.end, b.end);
      if (ovStart <= ovEnd) {
        let relation: OverlapRelation;
        if (a.start === b.start && a.end === b.end) {
          relation = 'duplicate';
        } else if (a.start <= b.start && a.end >= b.end) {
          relation = 'contains';
        } else if (b.start <= a.start && b.end >= a.end) {
          relation = 'contained_by';
        } else {
          relation = 'overlap';
        }
        conflicts.push({
          a,
          b,
          relation,
          overlapStart: ipv4ToString(ovStart),
          overlapEnd: ipv4ToString(ovEnd),
          overlapCount: ovEnd - ovStart + 1,
        });
      }
    }
  }

  const rawRanges: Array<[number, number]> = entries.map((e) => [e.start, e.end]);
  const sorted = [...rawRanges].sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  const merged: Array<[number, number]> = [];
  for (const r of sorted) {
    const prev = merged[merged.length - 1];
    if (!prev || r[0] > prev[1] + 1) merged.push([r[0], r[1]]);
    else if (r[1] > prev[1]) prev[1] = r[1];
  }
  const totalCoveredAddresses = merged.reduce((sum, [s, e]) => sum + (e - s + 1), 0);

  return {
    entries,
    invalidLines,
    conflicts,
    totalCoveredAddresses,
    mergedCidrs: rangesToMinimalCidrs(merged),
  };
}

export interface CidrSubtractResult {
  remainingCidrs: string[];
  remainingAddresses: number;
  baseAddresses: number;
  excludedAddresses: number;
  error?: string;
}

/**
 * Subtracts a set of allocated/excluded IPv4 CIDRs or ranges from one or more base CIDRs,
 * returning the minimal list of remaining free CIDRs.
 */
export function subtractIpv4Cidrs(baseLines: string[], excludeLines: string[]): CidrSubtractResult {
  const baseRanges: Array<[number, number]> = [];
  for (let i = 0; i < baseLines.length; i++) {
    const t = baseLines[i].trim();
    if (!t || t.startsWith('#')) continue;
    const p = parseIpv4Entry(t, i + 1);
    if (!p) {
      return { remainingCidrs: [], remainingAddresses: 0, baseAddresses: 0, excludedAddresses: 0, error: `基础网段无效（第 ${i + 1} 行）：${t}` };
    }
    baseRanges.push([p.start, p.end]);
  }
  if (baseRanges.length === 0) {
    return { remainingCidrs: [], remainingAddresses: 0, baseAddresses: 0, excludedAddresses: 0, error: '请输入至少一条基础网段' };
  }

  const mergeIntervals = (arr: Array<[number, number]>): Array<[number, number]> => {
    const s = [...arr].sort((a, b) => a[0] - b[0] || a[1] - b[1]);
    const out: Array<[number, number]> = [];
    for (const r of s) {
      const prev = out[out.length - 1];
      if (!prev || r[0] > prev[1] + 1) out.push([r[0], r[1]]);
      else if (r[1] > prev[1]) prev[1] = r[1];
    }
    return out;
  };

  let current = mergeIntervals(baseRanges);
  const baseAddresses = current.reduce((acc, [s, e]) => acc + (e - s + 1), 0);

  const exclRanges: Array<[number, number]> = [];
  for (let i = 0; i < excludeLines.length; i++) {
    const t = excludeLines[i].trim();
    if (!t || t.startsWith('#')) continue;
    const p = parseIpv4Entry(t, i + 1);
    if (!p) {
      return { remainingCidrs: [], remainingAddresses: 0, baseAddresses, excludedAddresses: 0, error: `扣除网段无效（第 ${i + 1} 行）：${t}` };
    }
    exclRanges.push([p.start, p.end]);
  }

  const mergedExcl = mergeIntervals(exclRanges);
  for (const [exS, exE] of mergedExcl) {
    const next: Array<[number, number]> = [];
    for (const [s, e] of current) {
      if (exE < s || exS > e) {
        next.push([s, e]);
      } else {
        if (exS > s) next.push([s, exS - 1]);
        if (exE < e) next.push([exE + 1, e]);
      }
    }
    current = next;
  }

  const remainingAddresses = current.reduce((acc, [s, e]) => acc + (e - s + 1), 0);
  return {
    remainingCidrs: rangesToMinimalCidrs(current),
    remainingAddresses,
    baseAddresses,
    excludedAddresses: baseAddresses - remainingAddresses,
  };
}

export type BatchIpFormat = 'cidr' | 'ip-mask' | 'ip-wildcard' | 'ip-only' | 'range' | 'template';

export interface BatchIpOptions {
  sort: 'none' | 'asc' | 'desc';
  dedup: boolean;
  format: BatchIpFormat;
  prefixText?: string;
  suffixText?: string;
  template?: string;
  startIndex?: number;
  indexStep?: number;
}

export interface BatchIpResult {
  outputLines: string[];
  validCount: number;
  dedupRemoved: number;
  invalidLines: Array<{ lineNo: number; raw: string }>;
}

export const BATCH_IP_TEMPLATE_PRESETS: Array<{ id: string; label: string; template: string; desc: string }> = [
  {
    id: 'huawei-acl',
    label: '华为/华三 ACL',
    template: 'rule {n} permit ip source {net} {wildcard}',
    desc: '按步长生成华为 VRP / 华三 Comware ACL 规则',
  },
  {
    id: 'cisco-acl',
    label: '思科标准 ACL',
    template: 'access-list 100 permit ip {net} {wildcard} any',
    desc: '生成思科 IOS 扩展 ACL 条目',
  },
  {
    id: 'huawei-route',
    label: '华为/华三静态路由',
    template: 'ip route-static {net} {prefix} 10.0.0.1',
    desc: '生成华为/华三静态路由（可按需修改下一跳）',
  },
  {
    id: 'cisco-route',
    label: '思科静态路由',
    template: 'ip route {net} {mask} 10.0.0.1',
    desc: '生成思科点分掩码静态路由',
  },
  {
    id: 'fw-addrset',
    label: '防火墙地址对象',
    template: 'address {n0} {net} mask {prefix}',
    desc: '生成华为 USG / 国产防火墙地址组条目',
  },
  {
    id: 'nginx-allow',
    label: 'Nginx / 防火墙白名单',
    template: 'allow {cidr};',
    desc: '生成 Nginx 白名单规则',
  },
];

/**
 * Qianyue-style IPv4 batch processor: numeric sort, deduplication, mask/wildcard/CIDR conversion,
 * and prefix/suffix or placeholder template rendering (`{ip}`, `{net}`, `{mask}`, `{wildcard}`,
 * `{prefix}`, `{cidr}`, `{first}`, `{last}`, `{bcast}`, `{n}`, `{n0}`).
 */
export function batchProcessIpv4(lines: string[], opts: BatchIpOptions): BatchIpResult {
  const parsed: Array<{ entry: ParsedIpv4Range; sub: Ipv4SubnetInfo }> = [];
  const invalidLines: Array<{ lineNo: number; raw: string }> = [];

  lines.forEach((raw, idx) => {
    const trimmed = raw.trim();
    if (!trimmed) return;
    const entry = parseIpv4Entry(trimmed, idx + 1);
    if (!entry) {
      invalidLines.push({ lineNo: idx + 1, raw: trimmed });
      return;
    }
    const sub =
      entry.prefix !== null
        ? calcIpv4Subnet(`${ipv4ToString(entry.start)}/${entry.prefix}`)!
        : calcIpv4Subnet(`${ipv4ToString(entry.start)}/32`)!;
    parsed.push({ entry, sub });
  });

  let working = parsed;
  let dedupRemoved = 0;
  if (opts.dedup) {
    const seen = new Set<string>();
    const next: typeof parsed = [];
    for (const item of working) {
      const key = `${item.entry.start}-${item.entry.end}`;
      if (seen.has(key)) {
        dedupRemoved += 1;
      } else {
        seen.add(key);
        next.push(item);
      }
    }
    working = next;
  }

  if (opts.sort !== 'none') {
    const dir = opts.sort === 'asc' ? 1 : -1;
    working = [...working].sort((a, b) => {
      if (a.entry.start !== b.entry.start) return (a.entry.start - b.entry.start) * dir;
      return (a.entry.end - b.entry.end) * dir;
    });
  }

  const startIdx = Number.isFinite(opts.startIndex) ? Number(opts.startIndex) : 5;
  const step = Number.isFinite(opts.indexStep) && Number(opts.indexStep) !== 0 ? Number(opts.indexStep) : 5;
  const pre = opts.prefixText ?? '';
  const suf = opts.suffixText ?? '';
  const tpl = opts.template || '{cidr}';

  const outputLines = working.map(({ entry, sub }, idx) => {
    const num = startIdx + idx * step;
    if (opts.format === 'template') {
      return tpl
        .replace(/\{ip\}/g, sub.ip)
        .replace(/\{net\}/g, sub.network)
        .replace(/\{mask\}/g, sub.mask)
        .replace(/\{wildcard\}/g, sub.wildcard)
        .replace(/\{prefix\}/g, String(sub.prefix))
        .replace(/\{cidr\}/g, `${sub.network}/${sub.prefix}`)
        .replace(/\{first\}/g, sub.firstUsable)
        .replace(/\{last\}/g, sub.lastUsable)
        .replace(/\{bcast\}/g, sub.broadcast)
        .replace(/\{range\}/g, `${ipv4ToString(entry.start)}-${ipv4ToString(entry.end)}`)
        .replace(/\{label\}/g, entry.label)
        .replace(/\{n0\}/g, String(idx))
        .replace(/\{n\}/g, String(num));
    }

    let core: string;
    switch (opts.format) {
      case 'ip-mask':
        core = `${sub.network} ${sub.mask}`;
        break;
      case 'ip-wildcard':
        core = `${sub.network} ${sub.wildcard}`;
        break;
      case 'ip-only':
        core = sub.network;
        break;
      case 'range':
        core = `${ipv4ToString(entry.start)}-${ipv4ToString(entry.end)}`;
        break;
      case 'cidr':
      default:
        core = entry.canonical;
        break;
    }
    return `${pre}${core}${suf}`;
  });

  return {
    outputLines,
    validCount: working.length,
    dedupRemoved,
    invalidLines,
  };
}

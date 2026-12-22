export function formatMs(v: number | null | undefined, digits = 1): string {
  if (v === null || v === undefined || Number.isNaN(v)) return '—';
  return v.toFixed(digits);
}

export function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes < 0) return '0 B';
  if (bytes < 1024) return `${bytes} B`;
  const units = ['KB', 'MB', 'GB', 'TB'];
  let n = bytes / 1024;
  let i = 0;
  while (n >= 1024 && i < units.length - 1) {
    n /= 1024;
    i++;
  }
  return `${n.toFixed(n >= 100 ? 0 : n >= 10 ? 1 : 2)} ${units[i]}`;
}

export function formatDurationSec(sec: number): string {
  if (!Number.isFinite(sec) || sec <= 0) return '0 秒';
  if (sec < 1) return `${Math.round(sec * 1000)} 毫秒`;
  if (sec < 60) return `${sec.toFixed(1)} 秒`;
  const h = Math.floor(sec / 3600);
  const m = Math.floor((sec % 3600) / 60);
  const s = Math.round(sec % 60);
  const parts: string[] = [];
  if (h >= 24) {
    const d = Math.floor(h / 24);
    parts.push(`${d} 天`);
    if (h % 24 > 0) parts.push(`${h % 24} 小时`);
  } else if (h > 0) {
    parts.push(`${h} 小时`);
  }
  if (m > 0) parts.push(`${m} 分`);
  if (s > 0 && h < 24) parts.push(`${s} 秒`);
  return parts.join(' ');
}

export function maskSensitive(value: string, enabled: boolean): string {
  if (!enabled || !value) return value;
  const v = value.trim();
  if (/^\d{1,3}(\.\d{1,3}){3}$/.test(v)) {
    const p = v.split('.');
    return `${p[0]}.*.*.${p[3]}`;
  }
  if (v.includes(':') && /^[0-9a-fA-F:]+$/.test(v)) {
    const p = v.split(':');
    return `${p[0] || ''}::****:${p[p.length - 1] || ''}`;
  }
  if (v.length <= 6) return '***';
  return `${v.slice(0, 3)}***${v.slice(-2)}`;
}

export function parseHostPort(raw: string): { host: string; port: number | null; protocol: string | null; path: string } {
  let s = raw.trim();
  if (!s) return { host: '', port: null, protocol: null, path: '' };
  let protocol: string | null = null;
  const protoMatch = s.match(/^([a-zA-Z][a-zA-Z0-9+.-]*):\/\//);
  if (protoMatch) {
    protocol = protoMatch[1].toLowerCase();
    s = s.slice(protoMatch[0].length);
  }
  let path = '';
  const slashIdx = s.search(/[/?#]/);
  if (slashIdx >= 0) {
    path = s.slice(slashIdx);
    s = s.slice(0, slashIdx);
  }
  const atIdx = s.lastIndexOf('@');
  if (atIdx >= 0) s = s.slice(atIdx + 1);
  if (s.startsWith('[')) {
    const end = s.indexOf(']');
    if (end > 0) {
      const host = s.slice(1, end);
      const rest = s.slice(end + 1);
      const pm = rest.match(/^:(\d+)$/);
      const port = pm ? Number(pm[1]) : null;
      return { host, port: port && port >= 1 && port <= 65535 ? port : null, protocol, path };
    }
  }
  const colons = (s.match(/:/g) || []).length;
  if (colons === 1) {
    const [h, p] = s.split(':');
    const port = /^\d+$/.test(p) ? Number(p) : null;
    return { host: h.trim(), port: port && port >= 1 && port <= 65535 ? port : null, protocol, path };
  }
  return { host: s.trim(), port: null, protocol, path };
}

export function isValidHost(host: string): boolean {
  if (!host || host.length > 253 || host.startsWith('-')) return false;
  if (/^\d{1,3}(\.\d{1,3}){3}$/.test(host)) {
    return host.split('.').every((n) => Number(n) >= 0 && Number(n) <= 255);
  }
  if (/^[0-9a-fA-F:]+$/.test(host) && host.includes(':')) return true;
  return /^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*\.?$/.test(host);
}

export function formatHostForUrl(host: string): string {
  const clean = host.replace(/^\[|\]$/g, '');
  return clean.includes(':') ? `[${clean}]` : clean;
}

export function isLocalhostName(host: string): boolean {
  const h = host.toLowerCase().replace(/^\[|\]$/g, '');
  return h === 'localhost' || h === '127.0.0.1' || h === '::1' || h.endsWith('.localhost');
}

export function relativeTimeZh(ms: number): string {
  const diff = Math.round((ms - Date.now()) / 1000);
  const abs = Math.abs(diff);
  const suffix = diff >= 0 ? '后' : '前';
  if (abs < 5) return '刚刚';
  if (abs < 60) return `${abs} 秒${suffix}`;
  if (abs < 3600) return `${Math.floor(abs / 60)} 分钟${suffix}`;
  if (abs < 86400) return `${Math.floor(abs / 3600)} 小时${suffix}`;
  return `${Math.floor(abs / 86400)} 天${suffix}`;
}

export async function copyText(text: string): Promise<boolean> {
  try {
    if (navigator.clipboard && window.isSecureContext) {
      await navigator.clipboard.writeText(text);
      return true;
    }
  } catch {
    // Fallback below
  }
  try {
    const ta = document.createElement('textarea');
    ta.value = text;
    ta.style.position = 'fixed';
    ta.style.opacity = '0';
    document.body.appendChild(ta);
    ta.select();
    const ok = document.execCommand('copy');
    document.body.removeChild(ta);
    return ok;
  } catch {
    return false;
  }
}

export function readStorage<T>(key: string, fallback: T): T {
  try {
    const raw = localStorage.getItem(key);
    return raw === null ? fallback : (JSON.parse(raw) as T);
  } catch {
    return fallback;
  }
}

export function writeStorage<T>(key: string, value: T): void {
  try {
    localStorage.setItem(key, JSON.stringify(value));
  } catch {
    // Ignore quota errors
  }
}

export interface RttStats {
  sent: number;
  ok: number;
  lost: number;
  lossPct: number;
  last: number | null;
  avg: number | null;
  best: number | null;
  worst: number | null;
  stdev: number | null;
}

export function computeRttStats(samples: Array<{ ok: boolean; rttMs: number | null }>): RttStats {
  const sent = samples.length;
  const rtts = samples.filter((s) => s.ok && s.rttMs !== null).map((s) => s.rttMs as number);
  const ok = rtts.length;
  const lost = sent - ok;
  const lossPct = sent === 0 ? 0 : (lost / sent) * 100;
  if (ok === 0) {
    return { sent, ok, lost, lossPct, last: null, avg: null, best: null, worst: null, stdev: null };
  }
  const sum = rtts.reduce((a, b) => a + b, 0);
  const avg = sum / ok;
  const best = Math.min(...rtts);
  const worst = Math.max(...rtts);
  const variance = rtts.reduce((acc, v) => acc + (v - avg) ** 2, 0) / ok;
  return { sent, ok, lost, lossPct, last: rtts[ok - 1], avg, best, worst, stdev: Math.sqrt(variance) };
}

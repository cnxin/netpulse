export interface ReleaseAssetInfo {
  name: string;
  downloadUrl: string;
  sizeBytes: number;
  sha256Digest: string | null;
}

export interface LatestReleaseInfo {
  tag: string;
  htmlUrl: string;
  publishedAt: string | null;
  name: string | null;
  source?: 'github_api' | 'signed_manifest';
  assets?: ReleaseAssetInfo[];
}

export const WEB_ACCELERATOR_MIRRORS: ReadonlyArray<{ id: string; label: string; prefix: string }> = [
  { id: 'gh-proxy-org', label: '国内加速 1 (gh-proxy.org)', prefix: 'https://gh-proxy.org/' },
  { id: 'gh-proxy-com', label: '国内加速 2 (gh-proxy.com)', prefix: 'https://gh-proxy.com/' },
  { id: 'hk-gh-proxy', label: '香港加速 (hk.gh-proxy.com)', prefix: 'https://hk.gh-proxy.com/' },
  { id: 'ghproxy-net', label: '备用加速 (ghproxy.net)', prefix: 'https://ghproxy.net/' },
  { id: 'official', label: 'GitHub 官方直连', prefix: '' },
];

export function buildAcceleratedDownloadUrl(officialUrl: string, mirrorPrefix: string): string {
  const p = mirrorPrefix.trim();
  if (!p || !p.startsWith('https://')) return officialUrl;
  if (p.includes('{url}')) return p.replace('{url}', officialUrl);
  return p.endsWith('/') ? `${p}${officialUrl}` : `${p}/${officialUrl}`;
}

export function normalizeVersionTag(raw: string): string {
  const s = raw.trim();
  if (!s) return '';
  return s.startsWith('v') || s.startsWith('V') ? `v${s.slice(1)}` : `v${s}`;
}

interface ParsedSemver {
  major: number;
  minor: number;
  patch: number;
  prerelease: string[];
}

function parseSemver(raw: string): ParsedSemver | null {
  const clean = raw.trim().replace(/^[vV]/, '').split('+')[0];
  const [core, pre] = clean.split('-', 2);
  const parts = core.split('.');
  if (parts.length < 2 || parts.length > 3) return null;
  const major = Number(parts[0]);
  const minor = Number(parts[1]);
  const patch = parts.length === 3 ? Number(parts[2]) : 0;
  if (!Number.isInteger(major) || !Number.isInteger(minor) || !Number.isInteger(patch)) {
    return null;
  }
  return {
    major,
    minor,
    patch,
    prerelease: pre ? pre.split('.').filter(Boolean) : [],
  };
}

/**
 * Compares two SemVer version tags (with or without leading `v`).
 * Returns > 0 if `a > b`, < 0 if `a < b`, and 0 if equal.
 */
export function compareVersionTags(a: string, b: string): number {
  const pa = parseSemver(a);
  const pb = parseSemver(b);
  if (!pa || !pb) {
    return normalizeVersionTag(a).localeCompare(normalizeVersionTag(b));
  }
  if (pa.major !== pb.major) return pa.major - pb.major;
  if (pa.minor !== pb.minor) return pa.minor - pb.minor;
  if (pa.patch !== pb.patch) return pa.patch - pb.patch;

  // Stable release > prerelease
  if (pa.prerelease.length === 0 && pb.prerelease.length === 0) return 0;
  if (pa.prerelease.length === 0) return 1;
  if (pb.prerelease.length === 0) return -1;

  const len = Math.max(pa.prerelease.length, pb.prerelease.length);
  for (let i = 0; i < len; i++) {
    const ia = pa.prerelease[i];
    const ib = pb.prerelease[i];
    if (ia === undefined) return -1;
    if (ib === undefined) return 1;
    const na = /^\d+$/.test(ia) ? Number(ia) : null;
    const nb = /^\d+$/.test(ib) ? Number(ib) : null;
    if (na !== null && nb !== null) {
      if (na !== nb) return na - nb;
    } else if (na !== null) {
      return -1;
    } else if (nb !== null) {
      return 1;
    } else if (ia !== ib) {
      return ia < ib ? -1 : 1;
    }
  }
  return 0;
}

function normalizeSha256(raw: unknown): string | null {
  if (typeof raw !== 'string') return null;
  const cleaned = raw.trim().replace(/^sha256:/i, '').toLowerCase();
  return /^[0-9a-f]{64}$/.test(cleaned) ? cleaned : null;
}

export function parseLatestReleasePayload(payload: unknown): LatestReleaseInfo | null {
  if (!payload || typeof payload !== 'object') return null;
  const obj = payload as Record<string, unknown>;
  const rawTag = typeof obj.tag_name === 'string' ? obj.tag_name.trim() : '';
  if (!rawTag) return null;
  const tag = normalizeVersionTag(rawTag);
  const htmlUrl =
    typeof obj.html_url === 'string' && obj.html_url.startsWith('https://')
      ? obj.html_url
      : `https://github.com/cnxin/netpulse/releases/tag/${encodeURIComponent(tag)}`;
  const publishedAt = typeof obj.published_at === 'string' ? obj.published_at : null;
  const name = typeof obj.name === 'string' ? obj.name : null;

  const assets: ReleaseAssetInfo[] = [];
  if (Array.isArray(obj.assets)) {
    for (const item of obj.assets) {
      if (!item || typeof item !== 'object') continue;
      const a = item as Record<string, unknown>;
      const assetName = typeof a.name === 'string' ? a.name.trim() : '';
      const dl = typeof a.browser_download_url === 'string' ? a.browser_download_url.trim() : '';
      if (!assetName || !dl.startsWith('https://')) continue;
      assets.push({
        name: assetName,
        downloadUrl: dl,
        sizeBytes: typeof a.size === 'number' && Number.isFinite(a.size) ? a.size : 0,
        sha256Digest: normalizeSha256(a.digest),
      });
    }
  }

  return { tag, htmlUrl, publishedAt, name, source: 'github_api', assets };
}

export function parseSignedManifestEnvelope(envelope: unknown): LatestReleaseInfo | null {
  if (!envelope || typeof envelope !== 'object') return null;
  const env = envelope as Record<string, unknown>;
  let payload: Record<string, unknown> | null = null;
  if (typeof env.payloadBase64 === 'string' && env.payloadBase64.trim()) {
    try {
      const bin = atob(env.payloadBase64.trim());
      const bytes = new Uint8Array(bin.length);
      for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
      const decoded = new TextDecoder().decode(bytes);
      const parsed: unknown = JSON.parse(decoded);
      if (parsed && typeof parsed === 'object') payload = parsed as Record<string, unknown>;
    } catch {
      // fall through to preview if atob fails in non-browser context
    }
  }
  if (!payload && env.preview && typeof env.preview === 'object') {
    payload = env.preview as Record<string, unknown>;
  }
  if (!payload || !Array.isArray(payload.releases) || payload.releases.length === 0) return null;

  const stable =
    payload.releases.find(
      (r): r is Record<string, unknown> =>
        Boolean(r && typeof r === 'object' && !(r as Record<string, unknown>).isPrerelease),
    ) ?? (payload.releases[0] as Record<string, unknown>);
  if (!stable || typeof stable !== 'object') return null;

  const rawTag =
    typeof stable.tagName === 'string'
      ? stable.tagName.trim()
      : typeof stable.version === 'string'
        ? stable.version.trim()
        : '';
  if (!rawTag) return null;
  const tag = normalizeVersionTag(rawTag);
  const htmlUrl =
    typeof stable.htmlUrl === 'string' && stable.htmlUrl.startsWith('https://')
      ? stable.htmlUrl
      : `https://github.com/cnxin/netpulse/releases/tag/${encodeURIComponent(tag)}`;
  const publishedAt = typeof stable.publishedAt === 'string' ? stable.publishedAt : null;

  const assets: ReleaseAssetInfo[] = [];
  if (Array.isArray(stable.assets)) {
    for (const item of stable.assets) {
      if (!item || typeof item !== 'object') continue;
      const a = item as Record<string, unknown>;
      const assetName = typeof a.name === 'string' ? a.name.trim() : '';
      const dl = typeof a.downloadUrl === 'string' ? a.downloadUrl.trim() : '';
      if (!assetName || !dl.startsWith('https://')) continue;
      assets.push({
        name: assetName,
        downloadUrl: dl,
        sizeBytes: typeof a.sizeBytes === 'number' && Number.isFinite(a.sizeBytes) ? a.sizeBytes : 0,
        sha256Digest: normalizeSha256(a.sha256Digest),
      });
    }
  }

  return {
    tag,
    htmlUrl,
    publishedAt,
    name: `NetPulse ${tag}`,
    source: 'signed_manifest',
    assets,
  };
}

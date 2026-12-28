export interface LatestReleaseInfo {
  tag: string;
  htmlUrl: string;
  publishedAt: string | null;
  name: string | null;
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
  return { tag, htmlUrl, publishedAt, name };
}

import { useCallback, useEffect, useState } from 'react';
import { CLIENT_VERSION, LATEST_RELEASE_API_URL, RELEASES_URL, WEB_VERSION } from '../data/tools';
import { isTauriNative } from '../services/nativeBridge';
import {
  compareVersionTags,
  parseLatestReleasePayload,
  parseSignedManifestEnvelope,
  type LatestReleaseInfo,
} from '../utils/releaseVersion';

const CACHE_KEY = 'np_web_latest_release_v2';
const CACHE_TTL_MS = 10 * 60 * 1000;
const STATIC_MANIFEST_PAGES_URL = 'https://cnxin.github.io/netpulse-web/releases-manifest.json';

interface CachedRelease {
  info: LatestReleaseInfo;
  fetchedAt: number;
}

let memoryCache: CachedRelease | null = null;
let inflight: Promise<LatestReleaseInfo | null> | null = null;
const listeners = new Set<(info: LatestReleaseInfo | null) => void>();

function readCachedRelease(): CachedRelease | null {
  if (memoryCache && Date.now() - memoryCache.fetchedAt < CACHE_TTL_MS) {
    return memoryCache;
  }
  if (typeof window === 'undefined') return null;
  try {
    const raw = window.sessionStorage.getItem(CACHE_KEY);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as CachedRelease;
    if (
      parsed &&
      parsed.info &&
      typeof parsed.info.tag === 'string' &&
      typeof parsed.fetchedAt === 'number' &&
      Date.now() - parsed.fetchedAt < CACHE_TTL_MS
    ) {
      memoryCache = parsed;
      return parsed;
    }
  } catch {
    // ignore storage errors
  }
  return null;
}

function writeCachedRelease(info: LatestReleaseInfo) {
  const entry: CachedRelease = { info, fetchedAt: Date.now() };
  memoryCache = entry;
  if (typeof window !== 'undefined') {
    try {
      window.sessionStorage.setItem(CACHE_KEY, JSON.stringify(entry));
    } catch {
      // ignore storage quota errors
    }
  }
  listeners.forEach((fn) => fn(info));
}

async function fetchJsonWithTimeout(
  url: string,
  timeoutMs: number,
  headers?: Record<string, string>,
): Promise<unknown | null> {
  const controller = new AbortController();
  const timer = window.setTimeout(() => controller.abort(), timeoutMs);
  try {
    const resp = await fetch(url, { headers, signal: controller.signal });
    if (!resp.ok) return null;
    return (await resp.json()) as unknown;
  } catch {
    return null;
  } finally {
    window.clearTimeout(timer);
  }
}

async function fetchStaticManifestFallback(): Promise<LatestReleaseInfo | null> {
  // Prefer same-origin relative manifest when hosted on GitHub Pages (zero CORS, instant CDN hit).
  const isPagesHost =
    typeof window !== 'undefined' &&
    window.location.hostname.endsWith('.github.io');
  const candidates = isPagesHost
    ? ['./releases-manifest.json', STATIC_MANIFEST_PAGES_URL]
    : [STATIC_MANIFEST_PAGES_URL];
  for (const url of candidates) {
    const json = await fetchJsonWithTimeout(url, 3200);
    const parsed = parseSignedManifestEnvelope(json);
    if (parsed) return parsed;
  }
  return null;
}

async function fetchLatestRelease(force = false): Promise<LatestReleaseInfo | null> {
  if (!force) {
    const cached = readCachedRelease();
    if (cached) return cached.info;
    if (inflight) return inflight;
  }

  const run = (async () => {
    // Concurrently race official GitHub API + static Pages manifest so China visitors
    // without proxy still receive live version, asset sizes, and SHA-256 digests immediately.
    const [apiJson, manifestInfo] = await Promise.all([
      fetchJsonWithTimeout(LATEST_RELEASE_API_URL, 3500, {
        Accept: 'application/vnd.github+json',
      }),
      fetchStaticManifestFallback(),
    ]);
    const apiInfo = parseLatestReleasePayload(apiJson);

    let chosen: LatestReleaseInfo | null = null;
    if (apiInfo && manifestInfo) {
      chosen = compareVersionTags(manifestInfo.tag, apiInfo.tag) > 0 ? manifestInfo : apiInfo;
    } else {
      chosen = apiInfo ?? manifestInfo;
    }

    if (chosen) {
      writeCachedRelease(chosen);
      return chosen;
    }
    return memoryCache?.info ?? null;
  })();

  inflight = run;
  void run.finally(() => {
    if (inflight === run) inflight = null;
  });
  return run;
}

/**
 * In Web mode, fetches the latest published GitHub Release tag (cached 10m in sessionStorage)
 * so Web visitors always see the current published client version even between Web rebuilds.
 * In native Tauri mode, does not make any background network call.
 */
export function useLatestRelease() {
  const native = isTauriNative();
  const [release, setRelease] = useState<LatestReleaseInfo | null>(() =>
    native ? null : (readCachedRelease()?.info ?? null),
  );
  const [checking, setChecking] = useState(false);

  useEffect(() => {
    if (native) return;
    const onUpdate = (info: LatestReleaseInfo | null) => {
      if (info) setRelease(info);
    };
    listeners.add(onUpdate);
    if (!readCachedRelease()) {
      setChecking(true);
      void fetchLatestRelease(false).then((info) => {
        if (info) setRelease(info);
        setChecking(false);
      });
    }
    return () => {
      listeners.delete(onUpdate);
    };
  }, [native]);

  const refresh = useCallback(async () => {
    if (native) return null;
    setChecking(true);
    try {
      const info = await fetchLatestRelease(true);
      if (info) setRelease(info);
      return info;
    } finally {
      setChecking(false);
    }
  }, [native]);

  const liveClientVersion = release?.tag ?? CLIENT_VERSION;
  const hasNewerRelease =
    Boolean(release?.tag) && compareVersionTags(release!.tag, WEB_VERSION) > 0;
  const releaseUrl = release?.htmlUrl ?? RELEASES_URL;

  return {
    webVersion: WEB_VERSION,
    liveClientVersion,
    release,
    hasNewerRelease,
    releaseUrl,
    checking,
    refresh,
  };
}

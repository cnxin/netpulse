import { useCallback, useEffect, useState } from 'react';
import { CLIENT_VERSION, LATEST_RELEASE_API_URL, RELEASES_URL, WEB_VERSION } from '../data/tools';
import { isTauriNative } from '../services/nativeBridge';
import {
  compareVersionTags,
  parseLatestReleasePayload,
  type LatestReleaseInfo,
} from '../utils/releaseVersion';

const CACHE_KEY = 'np_web_latest_release_v1';
const CACHE_TTL_MS = 10 * 60 * 1000;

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

async function fetchLatestRelease(force = false): Promise<LatestReleaseInfo | null> {
  if (!force) {
    const cached = readCachedRelease();
    if (cached) return cached.info;
    if (inflight) return inflight;
  }

  const run = (async () => {
    const controller = new AbortController();
    const timer = window.setTimeout(() => controller.abort(), 3500);
    try {
      const resp = await fetch(LATEST_RELEASE_API_URL, {
        headers: { Accept: 'application/vnd.github+json' },
        signal: controller.signal,
      });
      if (!resp.ok) return memoryCache?.info ?? null;
      const json: unknown = await resp.json();
      const parsed = parseLatestReleasePayload(json);
      if (parsed) {
        writeCachedRelease(parsed);
        return parsed;
      }
      return memoryCache?.info ?? null;
    } catch {
      return memoryCache?.info ?? null;
    } finally {
      window.clearTimeout(timer);
    }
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

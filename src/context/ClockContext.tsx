import React, { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState } from 'react';
import { arrayMove } from '@dnd-kit/sortable';
import { isTauriNative, nativeNtpProbe, type NativeNtpProbeResult } from '../services/nativeBridge';
import { readStorage, writeStorage } from '../utils/format';

export type ClockSourceKind = 'system' | 'ntp' | 'custom';

export interface WorldClockItem {
  id: string;
  tz: string;
  label: string;
}

export interface CutoverCountdownState {
  active: boolean;
  mode: 'target' | 'duration';
  label: string;
  targetTz: string;
  targetUtcMs: number | null;
  windowEndUtcMs: number | null;
  rollbackUtcMs: number | null;
  durationSec: number;
  pausedRemainingMs: number | null;
}

export interface StopwatchLap {
  idx: number;
  wallTime: string;
  utcTime: string;
  elapsedMs: number;
  deltaMs: number;
  note: string;
}

export interface TimeZonePreset {
  tz: string;
  label: string;
  region: string;
}

export const WORLD_TZ_PRESETS: TimeZonePreset[] = [
  { tz: 'UTC', label: 'UTC 协调世界时', region: 'Global' },
  { tz: 'Asia/Shanghai', label: '北京 / 上海', region: 'Asia' },
  { tz: 'Asia/Hong_Kong', label: '香港', region: 'Asia' },
  { tz: 'Asia/Taipei', label: '台北', region: 'Asia' },
  { tz: 'Asia/Singapore', label: '新加坡', region: 'Asia' },
  { tz: 'Asia/Tokyo', label: '东京', region: 'Asia' },
  { tz: 'Asia/Seoul', label: '首尔', region: 'Asia' },
  { tz: 'Asia/Kolkata', label: '孟买 / 新德里', region: 'Asia' },
  { tz: 'Asia/Dubai', label: '迪拜', region: 'Middle East' },
  { tz: 'Europe/London', label: '伦敦', region: 'Europe' },
  { tz: 'Europe/Berlin', label: '法兰克福 / 柏林', region: 'Europe' },
  { tz: 'Europe/Paris', label: '巴黎', region: 'Europe' },
  { tz: 'Europe/Amsterdam', label: '阿姆斯特丹', region: 'Europe' },
  { tz: 'Europe/Zurich', label: '苏黎世', region: 'Europe' },
  { tz: 'Europe/Moscow', label: '莫斯科', region: 'Europe' },
  { tz: 'America/New_York', label: '纽约 (美东)', region: 'Americas' },
  { tz: 'America/Chicago', label: '芝加哥 (美中)', region: 'Americas' },
  { tz: 'America/Denver', label: '丹佛 (山地)', region: 'Americas' },
  { tz: 'America/Los_Angeles', label: '洛杉矶 / 硅谷 (美西)', region: 'Americas' },
  { tz: 'America/Toronto', label: '多伦多', region: 'Americas' },
  { tz: 'America/Sao_Paulo', label: '圣保罗', region: 'Americas' },
  { tz: 'Australia/Sydney', label: '悉尼', region: 'Oceania' },
  { tz: 'Pacific/Auckland', label: '奥克兰', region: 'Oceania' },
];

export const NTP_PRESET_SERVERS = [
  { host: 'ntp.aliyun.com', label: '阿里云 NTP' },
  { host: 'ntp.tencent.com', label: '腾讯云 NTP' },
  { host: 'time.cloudflare.com', label: 'Cloudflare NTP' },
  { host: 'pool.ntp.org', label: 'NTP Pool 全球' },
  { host: 'time.apple.com', label: 'Apple NTP' },
];

const STORAGE_CLOCK_PREFS = 'np_v3_clock_prefs_v1';
const STORAGE_COUNTDOWN = 'np_v3_cutover_countdown_v1';

interface SavedClockPrefs {
  primaryTz: string;
  use12h: boolean;
  showMs: boolean;
  soundEnabled: boolean;
  ntpServer: string;
  worldClocks: WorldClockItem[];
}

export function detectSystemTimeZone(): string {
  try {
    const tz = Intl.DateTimeFormat().resolvedOptions().timeZone;
    if (tz && isValidTimeZoneSpec(tz)) return tz;
  } catch {
    // ignore
  }
  return 'UTC';
}

export function parseFixedUtcOffsetMinutes(spec: string): number | null {
  const s = spec.trim();
  const m = /^(?:UTC|GMT)?\s*([+-])(\d{1,2})(?::?(\d{2}))?$/i.exec(s);
  if (!m) return null;
  const sign = m[1] === '-' ? -1 : 1;
  const h = Number(m[2]);
  const min = m[3] ? Number(m[3]) : 0;
  if (h > 14 || min > 59) return null;
  return sign * (h * 60 + min);
}

function normalizeTimeZoneAlias(spec: string): string {
  const s = spec.trim();
  if (s.toLowerCase() === 'europe/frankfurt') return 'Europe/Berlin';
  return s;
}

export function isValidTimeZoneSpec(spec: string): boolean {
  const s = normalizeTimeZoneAlias(spec);
  if (!s) return false;
  if (s.toUpperCase() === 'UTC' || s.toUpperCase() === 'GMT') return true;
  if (parseFixedUtcOffsetMinutes(s) !== null) return true;
  try {
    new Intl.DateTimeFormat('en-US', { timeZone: s }).format(new Date(0));
    return true;
  } catch {
    return false;
  }
}

export function getOffsetMinutesAt(utcMs: number, tzSpec: string): number {
  const norm = normalizeTimeZoneAlias(tzSpec);
  const fixed = parseFixedUtcOffsetMinutes(norm);
  if (fixed !== null) return fixed;
  if (norm.toUpperCase() === 'UTC' || norm.toUpperCase() === 'GMT') return 0;
  try {
    const d = new Date(utcMs);
    const parts = new Intl.DateTimeFormat('en-US', {
      timeZone: norm,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      second: '2-digit',
      hourCycle: 'h23',
    }).formatToParts(d);
    const get = (t: string) => Number(parts.find((p) => p.type === t)?.value ?? '0');
    const asUtc = Date.UTC(get('year'), get('month') - 1, get('day'), get('hour'), get('minute'), get('second'));
    return Math.round((asUtc - Math.floor(utcMs / 1000) * 1000) / 60000);
  } catch {
    return 0;
  }
}

export function formatUtcOffsetLabel(offsetMinutes: number): string {
  const sign = offsetMinutes < 0 ? '-' : '+';
  const abs = Math.abs(offsetMinutes);
  const h = Math.floor(abs / 60);
  const m = abs % 60;
  return `UTC${sign}${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}`;
}

export interface FormattedClockParts {
  time: string;
  timeWithMs: string;
  date: string;
  weekday: string;
  hour24: number;
  offsetMinutes: number;
  offsetLabel: string;
  isNight: boolean;
  dayKey: string;
}

const WEEKDAYS_CN = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];

export function formatClockInZone(utcMs: number, tzSpec: string, use12h = false): FormattedClockParts {
  const offsetMinutes = getOffsetMinutesAt(utcMs, tzSpec);
  const shifted = new Date(utcMs + offsetMinutes * 60_000);
  const year = shifted.getUTCFullYear();
  const month = shifted.getUTCMonth() + 1;
  const day = shifted.getUTCDate();
  const hour24 = shifted.getUTCHours();
  const minute = shifted.getUTCMinutes();
  const second = shifted.getUTCSeconds();
  const ms = shifted.getUTCMilliseconds();
  const weekday = WEEKDAYS_CN[shifted.getUTCDay()] ?? '';

  const p2 = (n: number) => String(n).padStart(2, '0');
  const p3 = (n: number) => String(n).padStart(3, '0');

  let time: string;
  let timeWithMs: string;
  if (use12h) {
    const suffix = hour24 < 12 ? 'AM' : 'PM';
    const h12 = hour24 % 12 === 0 ? 12 : hour24 % 12;
    time = `${p2(h12)}:${p2(minute)}:${p2(second)} ${suffix}`;
    timeWithMs = `${p2(h12)}:${p2(minute)}:${p2(second)}.${p3(ms)} ${suffix}`;
  } else {
    time = `${p2(hour24)}:${p2(minute)}:${p2(second)}`;
    timeWithMs = `${p2(hour24)}:${p2(minute)}:${p2(second)}.${p3(ms)}`;
  }

  const date = `${year}-${p2(month)}-${p2(day)}`;
  return {
    time,
    timeWithMs,
    date,
    weekday,
    hour24,
    offsetMinutes,
    offsetLabel: formatUtcOffsetLabel(offsetMinutes),
    isNight: hour24 >= 22 || hour24 < 6,
    dayKey: date,
  };
}

export function formatHmsDuration(totalMs: number): string {
  const totalSec = Math.max(0, Math.floor(totalMs / 1000));
  const h = Math.floor(totalSec / 3600);
  const m = Math.floor((totalSec % 3600) / 60);
  const s = totalSec % 60;
  return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`;
}

export function formatStopwatchDisplay(elapsedMs: number): string {
  const cs = Math.floor((Math.max(0, elapsedMs) % 1000) / 10);
  return `${formatHmsDuration(elapsedMs)}.${String(cs).padStart(2, '0')}`;
}

/** Converts a civil time input (`HH:MM`, `HH:MM:SS`, or `YYYY-MM-DD HH:MM[:SS]`) in `tzSpec` to UTC ms. */
export function parseCivilInputToUtcMs(
  spec: string,
  nowUtcMs: number,
  tzSpec: string,
  rollNextDayIfPast = true,
): number | null {
  const s = spec.trim();
  if (!s) return null;

  const fullMatch = /^(\d{4})-(\d{1,2})-(\d{1,2})[T\s](\d{1,2}):(\d{2})(?::(\d{2}))?$/.exec(s);
  if (fullMatch) {
    const [, ys, ms, ds, hs, mins, secs] = fullMatch;
    const approxUtc = Date.UTC(Number(ys), Number(ms) - 1, Number(ds), Number(hs), Number(mins), Number(secs ?? '0'));
    const off1 = getOffsetMinutesAt(approxUtc, tzSpec);
    const candidate = approxUtc - off1 * 60_000;
    // Second pass resolves DST boundaries cleanly
    const off2 = getOffsetMinutesAt(candidate, tzSpec);
    return approxUtc - off2 * 60_000;
  }

  const timeMatch = /^(\d{1,2}):(\d{2})(?::(\d{2}))?$/.exec(s);
  if (timeMatch) {
    const h = Number(timeMatch[1]);
    const m = Number(timeMatch[2]);
    const sec = Number(timeMatch[3] ?? '0');
    if (h > 23 || m > 59 || sec > 59) return null;
    const cur = formatClockInZone(nowUtcMs, tzSpec, false);
    const [cy, cm, cd] = cur.date.split('-').map(Number);
    const approxUtc = Date.UTC(cy, cm - 1, cd, h, m, sec);
    const off = getOffsetMinutesAt(approxUtc, tzSpec);
    let targetUtc = approxUtc - off * 60_000;
    if (rollNextDayIfPast && targetUtc <= nowUtcMs) {
      const nextApprox = approxUtc + 86_400_000;
      const nextOff = getOffsetMinutesAt(nextApprox, tzSpec);
      targetUtc = nextApprox - nextOff * 60_000;
    }
    return targetUtc;
  }
  return null;
}

function playOfflineChime(kind: 'tick' | 'go' | 'warn') {
  try {
    const AudioCtx = window.AudioContext || (window as unknown as { webkitAudioContext?: typeof AudioContext }).webkitAudioContext;
    if (!AudioCtx) return;
    const ctx = new AudioCtx();
    const now = ctx.currentTime;
    const playTone = (freq: number, start: number, dur: number, gainPeak: number) => {
      const osc = ctx.createOscillator();
      const gain = ctx.createGain();
      osc.type = kind === 'tick' ? 'sine' : 'triangle';
      osc.frequency.setValueAtTime(freq, start);
      gain.gain.setValueAtTime(0.0001, start);
      gain.gain.exponentialRampToValueAtTime(gainPeak, start + 0.015);
      gain.gain.exponentialRampToValueAtTime(0.0001, start + dur);
      osc.connect(gain);
      gain.connect(ctx.destination);
      osc.start(start);
      osc.stop(start + dur + 0.02);
    };
    if (kind === 'tick') {
      playTone(880, now, 0.09, 0.12);
    } else if (kind === 'warn') {
      playTone(660, now, 0.14, 0.14);
      playTone(880, now + 0.16, 0.18, 0.14);
    } else {
      playTone(880, now, 0.16, 0.18);
      playTone(1174.66, now + 0.18, 0.16, 0.18);
      playTone(1318.51, now + 0.36, 0.32, 0.2);
    }
    window.setTimeout(() => {
      void ctx.close().catch(() => {});
    }, 1000);
  } catch {
    // Web Audio blocked or unavailable
  }
}

function buildDefaultWorldClocks(primaryTz: string): WorldClockItem[] {
  const candidates: WorldClockItem[] = [
    { id: 'utc', tz: 'UTC', label: 'UTC 协调世界时' },
    { id: 'sh', tz: 'Asia/Shanghai', label: '北京 / 上海' },
    { id: 'sg', tz: 'Asia/Singapore', label: '新加坡' },
    { id: 'tyo', tz: 'Asia/Tokyo', label: '东京' },
    { id: 'lon', tz: 'Europe/London', label: '伦敦' },
    { id: 'fra', tz: 'Europe/Berlin', label: '法兰克福' },
    { id: 'nyc', tz: 'America/New_York', label: '纽约' },
  ];
  return candidates.filter((c) => c.tz !== primaryTz).slice(0, 6);
}

export type CountdownPhase = 'idle' | 'counting' | 'soon' | 'imminent' | 'elapsed' | 'rollback_warn' | 'overtime';

interface ClockContextValue {
  nowUtcMs: number;
  sourceKind: ClockSourceKind;
  ntpServer: string;
  setNtpServer: (srv: string) => void;
  ntpInfo: NativeNtpProbeResult | null;
  ntpBusy: boolean;
  ntpError: string;
  syncNtp: (overrideServer?: string) => Promise<void>;
  setCustomUtcMs: (utcMs: number) => void;
  adjustCustomSeconds: (deltaSec: number) => void;
  resetToSystem: () => void;

  primaryTz: string;
  setPrimaryTz: (tz: string) => void;
  systemTz: string;
  use12h: boolean;
  setUse12h: (v: boolean) => void;
  showMs: boolean;
  setShowMs: (v: boolean) => void;
  soundEnabled: boolean;
  setSoundEnabled: (v: boolean) => void;
  testChime: () => void;

  worldClocks: WorldClockItem[];
  addWorldClock: (tz: string, label?: string) => string | null;
  removeWorldClock: (id: string) => void;
  renameWorldClock: (id: string, label: string) => void;
  reorderWorldClocks: (fromId: string, toId: string) => void;
  resetWorldClocks: () => void;

  countdown: CutoverCountdownState;
  countdownPhase: CountdownPhase;
  countdownDeltaMs: number;
  countdownDisplay: string;
  startTargetCountdown: (opts: {
    label: string;
    targetUtcMs: number;
    targetTz: string;
    rollbackUtcMs?: number | null;
    windowEndUtcMs?: number | null;
  }) => void;
  startDurationCountdown: (durationSec: number, label?: string) => void;
  togglePauseDuration: () => void;
  stopCountdown: () => void;

  swRunning: boolean;
  swElapsedMs: number;
  swLaps: StopwatchLap[];
  swToggle: () => void;
  swReset: () => void;
  swAddLap: (note?: string) => void;
  swClearLaps: () => void;
  exportLapsMarkdown: () => string;
}

const ClockContext = createContext<ClockContextValue | null>(null);

const DEFAULT_COUNTDOWN: CutoverCountdownState = {
  active: false,
  mode: 'target',
  label: '夜间核心网络割接',
  targetTz: detectSystemTimeZone(),
  targetUtcMs: null,
  windowEndUtcMs: null,
  rollbackUtcMs: null,
  durationSec: 600,
  pausedRemainingMs: null,
};

export const ClockProvider: React.FC<{ children: React.ReactNode }> = ({ children }) => {
  const systemTz = useMemo(() => detectSystemTimeZone(), []);
  const saved = useMemo<SavedClockPrefs>(() => {
    const def: SavedClockPrefs = {
      primaryTz: systemTz,
      use12h: false,
      showMs: false,
      soundEnabled: true,
      ntpServer: 'ntp.aliyun.com',
      worldClocks: buildDefaultWorldClocks(systemTz),
    };
    const raw = readStorage<Partial<SavedClockPrefs>>(STORAGE_CLOCK_PREFS, def);
    const normPrimary = raw.primaryTz ? normalizeTimeZoneAlias(raw.primaryTz) : '';
    const migratedClocks =
      Array.isArray(raw.worldClocks) && raw.worldClocks.length > 0
        ? raw.worldClocks.map((item) => ({ ...item, tz: normalizeTimeZoneAlias(item.tz) }))
        : def.worldClocks;
    return {
      primaryTz: normPrimary && isValidTimeZoneSpec(normPrimary) ? normPrimary : def.primaryTz,
      use12h: Boolean(raw.use12h),
      showMs: Boolean(raw.showMs),
      soundEnabled: raw.soundEnabled !== false,
      ntpServer: typeof raw.ntpServer === 'string' && raw.ntpServer.trim() ? raw.ntpServer : def.ntpServer,
      worldClocks: migratedClocks,
    };
  }, [systemTz]);

  const [primaryTz, setPrimaryTzState] = useState(saved.primaryTz);
  const [use12h, setUse12hState] = useState(saved.use12h);
  const [showMs, setShowMsState] = useState(saved.showMs);
  const [soundEnabled, setSoundEnabledState] = useState(saved.soundEnabled);
  const [ntpServer, setNtpServerState] = useState(saved.ntpServer);
  const [worldClocks, setWorldClocks] = useState<WorldClockItem[]>(saved.worldClocks);

  const [sourceKind, setSourceKind] = useState<ClockSourceKind>('system');
  const [ntpInfo, setNtpInfo] = useState<NativeNtpProbeResult | null>(null);
  const [ntpBusy, setNtpBusy] = useState(false);
  const [ntpError, setNtpError] = useState('');

  // Monotonic anchors for NTP & Custom time sources
  const ntpOffsetRef = useRef<number>(0);
  const customAnchorUtcRef = useRef<number>(Date.now());
  const customAnchorPerfRef = useRef<number>(typeof performance !== 'undefined' ? performance.now() : 0);

  const computeNowUtcMs = useCallback((kind: ClockSourceKind) => {
    if (kind === 'ntp') return Math.round(Date.now() + ntpOffsetRef.current);
    if (kind === 'custom') {
      const perf = typeof performance !== 'undefined' ? performance.now() : 0;
      return Math.round(customAnchorUtcRef.current + (perf - customAnchorPerfRef.current));
    }
    return Date.now();
  }, []);

  const [nowUtcMs, setNowUtcMs] = useState<number>(() => Date.now());

  const [countdown, setCountdown] = useState<CutoverCountdownState>(() => {
    const loaded = readStorage<Partial<CutoverCountdownState>>(STORAGE_COUNTDOWN, DEFAULT_COUNTDOWN);
    return { ...DEFAULT_COUNTDOWN, ...loaded };
  });

  // Stopwatch state
  const [swRunning, setSwRunning] = useState(false);
  const swAccumRef = useRef<number>(0);
  const swStartPerfRef = useRef<number | null>(null);
  const [swElapsedMs, setSwElapsedMs] = useState(0);
  const [swLaps, setSwLaps] = useState<StopwatchLap[]>([]);

  // Persist prefs
  useEffect(() => {
    writeStorage(STORAGE_CLOCK_PREFS, {
      primaryTz,
      use12h,
      showMs,
      soundEnabled,
      ntpServer,
      worldClocks,
    } satisfies SavedClockPrefs);
  }, [primaryTz, use12h, showMs, soundEnabled, ntpServer, worldClocks]);

  useEffect(() => {
    writeStorage(STORAGE_COUNTDOWN, countdown);
  }, [countdown]);

  // High-precision tick loop (60ms when showing ms or running stopwatch, 200ms otherwise)
  useEffect(() => {
    const intervalMs = showMs || swRunning ? 50 : 200;
    const id = window.setInterval(() => {
      setNowUtcMs(computeNowUtcMs(sourceKind));
      if (swRunning && swStartPerfRef.current !== null) {
        setSwElapsedMs(swAccumRef.current + (performance.now() - swStartPerfRef.current));
      }
    }, intervalMs);
    return () => window.clearInterval(id);
  }, [sourceKind, showMs, swRunning, computeNowUtcMs]);

  const setPrimaryTz = useCallback((tz: string) => {
    if (isValidTimeZoneSpec(tz)) setPrimaryTzState(tz.trim());
  }, []);
  const setUse12h = useCallback((v: boolean) => setUse12hState(v), []);
  const setShowMs = useCallback((v: boolean) => setShowMsState(v), []);
  const setSoundEnabled = useCallback((v: boolean) => setSoundEnabledState(v), []);
  const setNtpServer = useCallback((srv: string) => setNtpServerState(srv), []);
  const testChime = useCallback(() => playOfflineChime('go'), []);

  const syncNtp = useCallback(
    async (overrideServer?: string) => {
      const srv = (overrideServer ?? ntpServer).trim() || 'ntp.aliyun.com';
      setNtpError('');
      if (!isTauriNative()) {
        setNtpError('纯网页模式无法发送 UDP 123 SNTP 报文，请使用 NetPulse 客户端或切换到「自定义基准时间」。');
        return;
      }
      setNtpBusy(true);
      try {
        const res = await nativeNtpProbe(srv, 3500);
        ntpOffsetRef.current = res.offsetMs;
        setNtpInfo(res);
        setNtpServerState(srv);
        setSourceKind('ntp');
        setNowUtcMs(Math.round(Date.now() + res.offsetMs));
      } catch (e) {
        setNtpError(e instanceof Error ? e.message : String(e));
      } finally {
        setNtpBusy(false);
      }
    },
    [ntpServer],
  );

  const setCustomUtcMs = useCallback((utcMs: number) => {
    customAnchorUtcRef.current = utcMs;
    customAnchorPerfRef.current = typeof performance !== 'undefined' ? performance.now() : 0;
    setSourceKind('custom');
    setNowUtcMs(utcMs);
  }, []);

  const adjustCustomSeconds = useCallback(
    (deltaSec: number) => {
      const cur = computeNowUtcMs(sourceKind);
      setCustomUtcMs(cur + deltaSec * 1000);
    },
    [computeNowUtcMs, sourceKind, setCustomUtcMs],
  );

  const resetToSystem = useCallback(() => {
    ntpOffsetRef.current = 0;
    setSourceKind('system');
    setNowUtcMs(Date.now());
  }, []);

  const addWorldClock = useCallback((tz: string, label?: string): string | null => {
    const cleanTz = tz.trim();
    if (!isValidTimeZoneSpec(cleanTz)) {
      return `无法识别的时区「${cleanTz}」，请输入标准 IANA 名称（如 America/New_York）或 UTC±HH:MM`;
    }
    const preset = WORLD_TZ_PRESETS.find((p) => p.tz.toLowerCase() === cleanTz.toLowerCase());
    const finalTz = preset ? preset.tz : cleanTz;
    const finalLabel = label?.trim() || preset?.label || finalTz;
    setWorldClocks((prev) => [
      ...prev,
      { id: `${finalTz}-${Date.now().toString(36)}`, tz: finalTz, label: finalLabel },
    ]);
    return null;
  }, []);

  const removeWorldClock = useCallback((id: string) => {
    setWorldClocks((prev) => prev.filter((c) => c.id !== id));
  }, []);

  const renameWorldClock = useCallback((id: string, label: string) => {
    setWorldClocks((prev) => prev.map((c) => (c.id === id ? { ...c, label: label.trim() || c.tz } : c)));
  }, []);

  const reorderWorldClocks = useCallback((fromId: string, toId: string) => {
    setWorldClocks((prev) => {
      const oldIndex = prev.findIndex((c) => c.id === fromId);
      const newIndex = prev.findIndex((c) => c.id === toId);
      if (oldIndex < 0 || newIndex < 0 || oldIndex === newIndex) return prev;
      return arrayMove(prev, oldIndex, newIndex);
    });
  }, []);

  const resetWorldClocks = useCallback(() => {
    setWorldClocks(buildDefaultWorldClocks(primaryTz));
  }, [primaryTz]);

  // Countdown calculations & audio chimes
  const countdownDeltaMs = useMemo(() => {
    if (!countdown.active) return 0;
    if (countdown.pausedRemainingMs !== null) return countdown.pausedRemainingMs;
    if (countdown.targetUtcMs === null) return 0;
    return countdown.targetUtcMs - nowUtcMs;
  }, [countdown, nowUtcMs]);

  const countdownPhase = useMemo<CountdownPhase>(() => {
    if (!countdown.active) return 'idle';
    if (countdownDeltaMs > 600_000) return 'counting';
    if (countdownDeltaMs > 60_000) return 'soon';
    if (countdownDeltaMs > 0) return 'imminent';
    if (countdown.windowEndUtcMs && nowUtcMs >= countdown.windowEndUtcMs) return 'overtime';
    if (countdown.rollbackUtcMs && nowUtcMs >= countdown.rollbackUtcMs) return 'rollback_warn';
    return 'elapsed';
  }, [countdown.active, countdown.rollbackUtcMs, countdown.windowEndUtcMs, countdownDeltaMs, nowUtcMs]);

  const countdownDisplay = useMemo(() => {
    if (!countdown.active) return 'T - 00:00:00';
    if (countdownDeltaMs >= 0) {
      // Ceil seconds so T-00:00:01 flips cleanly to T+00:00:00 at exact 0
      const ceilMs = Math.ceil(countdownDeltaMs / 1000) * 1000;
      return `T - ${formatHmsDuration(ceilMs)}`;
    }
    return `T + ${formatHmsDuration(Math.abs(countdownDeltaMs))}`;
  }, [countdown.active, countdownDeltaMs]);

  // Trigger audio cues exactly once per milestone second
  const lastChimeSecRef = useRef<number | null>(null);
  useEffect(() => {
    if (!countdown.active || countdown.pausedRemainingMs !== null) {
      lastChimeSecRef.current = null;
      return;
    }
    const sec = Math.ceil(countdownDeltaMs / 1000);
    if (lastChimeSecRef.current === sec) return;
    const prev = lastChimeSecRef.current;
    lastChimeSecRef.current = sec;
    if (prev === null || !soundEnabled) return;

    if (sec === 60 || sec === 300) {
      playOfflineChime('warn');
    } else if (sec > 0 && sec <= 10) {
      playOfflineChime('tick');
    } else if (sec === 0 && prev > 0) {
      playOfflineChime('go');
    }
  }, [countdown.active, countdown.pausedRemainingMs, countdownDeltaMs, soundEnabled]);

  const startTargetCountdown = useCallback(
    (opts: {
      label: string;
      targetUtcMs: number;
      targetTz: string;
      rollbackUtcMs?: number | null;
      windowEndUtcMs?: number | null;
    }) => {
      lastChimeSecRef.current = null;
      setCountdown({
        active: true,
        mode: 'target',
        label: opts.label.trim() || '网络割接窗口',
        targetTz: opts.targetTz,
        targetUtcMs: opts.targetUtcMs,
        rollbackUtcMs: opts.rollbackUtcMs ?? null,
        windowEndUtcMs: opts.windowEndUtcMs ?? null,
        durationSec: 0,
        pausedRemainingMs: null,
      });
    },
    [],
  );

  const startDurationCountdown = useCallback(
    (durationSec: number, label?: string) => {
      const cleanSec = Math.max(1, Math.round(durationSec));
      const now = computeNowUtcMs(sourceKind);
      lastChimeSecRef.current = null;
      setCountdown({
        active: true,
        mode: 'duration',
        label: label?.trim() || `${Math.floor(cleanSec / 60) > 0 ? `${Math.floor(cleanSec / 60)}分` : ''}${cleanSec % 60 > 0 ? `${cleanSec % 60}秒` : ''}观察计时`,
        targetTz: primaryTz,
        targetUtcMs: now + cleanSec * 1000,
        rollbackUtcMs: null,
        windowEndUtcMs: null,
        durationSec: cleanSec,
        pausedRemainingMs: null,
      });
    },
    [computeNowUtcMs, primaryTz, sourceKind],
  );

  const togglePauseDuration = useCallback(() => {
    setCountdown((prev) => {
      if (!prev.active || prev.mode !== 'duration') return prev;
      const now = computeNowUtcMs(sourceKind);
      if (prev.pausedRemainingMs === null) {
        const rem = Math.max(0, (prev.targetUtcMs ?? now) - now);
        return { ...prev, pausedRemainingMs: rem };
      }
      return {
        ...prev,
        targetUtcMs: now + prev.pausedRemainingMs,
        pausedRemainingMs: null,
      };
    });
  }, [computeNowUtcMs, sourceKind]);

  const stopCountdown = useCallback(() => {
    lastChimeSecRef.current = null;
    setCountdown((prev) => ({ ...prev, active: false, pausedRemainingMs: null }));
  }, []);

  // Stopwatch controls
  const swToggle = useCallback(() => {
    if (swRunning) {
      if (swStartPerfRef.current !== null) {
        swAccumRef.current += performance.now() - swStartPerfRef.current;
        swStartPerfRef.current = null;
      }
      setSwElapsedMs(swAccumRef.current);
      setSwRunning(false);
    } else {
      swStartPerfRef.current = performance.now();
      setSwRunning(true);
    }
  }, [swRunning]);

  const swReset = useCallback(() => {
    swAccumRef.current = 0;
    swStartPerfRef.current = null;
    setSwRunning(false);
    setSwElapsedMs(0);
  }, []);

  const swAddLap = useCallback(
    (note?: string) => {
      const elapsed = swRunning && swStartPerfRef.current !== null
        ? swAccumRef.current + (performance.now() - swStartPerfRef.current)
        : swAccumRef.current;
      const now = computeNowUtcMs(sourceKind);
      const localParts = formatClockInZone(now, primaryTz, false);
      const utcParts = formatClockInZone(now, 'UTC', false);
      setSwLaps((prev) => {
        const prevElapsed = prev.length > 0 ? prev[0].elapsedMs : 0;
        const entry: StopwatchLap = {
          idx: prev.length + 1,
          wallTime: `${localParts.date} ${localParts.time} (${localParts.offsetLabel})`,
          utcTime: `${utcParts.time} UTC`,
          elapsedMs: elapsed,
          deltaMs: Math.max(0, elapsed - prevElapsed),
          note: note?.trim() || `里程碑 #${prev.length + 1}`,
        };
        return [entry, ...prev];
      });
    },
    [computeNowUtcMs, primaryTz, sourceKind, swRunning],
  );

  const swClearLaps = useCallback(() => setSwLaps([]), []);

  const exportLapsMarkdown = useCallback(() => {
    const ordered = [...swLaps].reverse();
    const lines = [
      `### 网络割接计时记录（时区：${primaryTz}）`,
      '',
      '| # | 当地时间 | UTC 时间 | 累计耗时 (T+) | 阶段间隔 (Δ) | 里程碑备注 |',
      '|---:|---|---|---|---|---|',
      ...ordered.map(
        (l) =>
          `| ${l.idx} | ${l.wallTime} | ${l.utcTime} | ${formatStopwatchDisplay(l.elapsedMs)} | +${formatStopwatchDisplay(l.deltaMs)} | ${l.note} |`,
      ),
    ];
    return lines.join('\n');
  }, [primaryTz, swLaps]);

  const value = useMemo<ClockContextValue>(
    () => ({
      nowUtcMs,
      sourceKind,
      ntpServer,
      setNtpServer,
      ntpInfo,
      ntpBusy,
      ntpError,
      syncNtp,
      setCustomUtcMs,
      adjustCustomSeconds,
      resetToSystem,
      primaryTz,
      setPrimaryTz,
      systemTz,
      use12h,
      setUse12h,
      showMs,
      setShowMs,
      soundEnabled,
      setSoundEnabled,
      testChime,
      worldClocks,
      addWorldClock,
      removeWorldClock,
      renameWorldClock,
      reorderWorldClocks,
      resetWorldClocks,
      countdown,
      countdownPhase,
      countdownDeltaMs,
      countdownDisplay,
      startTargetCountdown,
      startDurationCountdown,
      togglePauseDuration,
      stopCountdown,
      swRunning,
      swElapsedMs,
      swLaps,
      swToggle,
      swReset,
      swAddLap,
      swClearLaps,
      exportLapsMarkdown,
    }),
    [
      nowUtcMs,
      sourceKind,
      ntpServer,
      setNtpServer,
      ntpInfo,
      ntpBusy,
      ntpError,
      syncNtp,
      setCustomUtcMs,
      adjustCustomSeconds,
      resetToSystem,
      primaryTz,
      setPrimaryTz,
      systemTz,
      use12h,
      setUse12h,
      showMs,
      setShowMs,
      soundEnabled,
      setSoundEnabled,
      testChime,
      worldClocks,
      addWorldClock,
      removeWorldClock,
      renameWorldClock,
      reorderWorldClocks,
      resetWorldClocks,
      countdown,
      countdownPhase,
      countdownDeltaMs,
      countdownDisplay,
      startTargetCountdown,
      startDurationCountdown,
      togglePauseDuration,
      stopCountdown,
      swRunning,
      swElapsedMs,
      swLaps,
      swToggle,
      swReset,
      swAddLap,
      swClearLaps,
      exportLapsMarkdown,
    ],
  );

  return <ClockContext.Provider value={value}>{children}</ClockContext.Provider>;
};

export function useClock(): ClockContextValue {
  const ctx = useContext(ClockContext);
  if (!ctx) throw new Error('useClock must be used within ClockProvider');
  return ctx;
}

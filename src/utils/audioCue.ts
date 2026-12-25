/**
 * Zero-dependency Web Audio API cue synthesizer for Ping / Multi-Ping / Monitor alerts.
 * Inspired by Qianyue Network Assistant's on-site audio ping feedback (listen without watching screen).
 */

export type AudioCueKind = 'ok' | 'fail' | 'recover' | 'down';
export type PingAudioMode = 'off' | 'transition' | 'all';

let sharedCtx: AudioContext | null = null;

function getAudioContext(): AudioContext | null {
  if (typeof window === 'undefined') return null;
  const Ctx =
    window.AudioContext ||
    (window as unknown as { webkitAudioContext?: typeof AudioContext }).webkitAudioContext;
  if (!Ctx) return null;
  if (!sharedCtx) {
    try {
      sharedCtx = new Ctx();
    } catch {
      return null;
    }
  }
  if (sharedCtx.state === 'suspended') {
    void sharedCtx.resume().catch(() => {});
  }
  return sharedCtx;
}

function scheduleTone(
  ctx: AudioContext,
  freqHz: number,
  startOffsetSec: number,
  durationSec: number,
  gainPeak: number,
  type: OscillatorType = 'sine',
): void {
  const now = ctx.currentTime + startOffsetSec;
  const osc = ctx.createOscillator();
  const gain = ctx.createGain();
  osc.type = type;
  osc.frequency.setValueAtTime(freqHz, now);

  gain.gain.setValueAtTime(0.0001, now);
  gain.gain.exponentialRampToValueAtTime(Math.max(0.001, gainPeak), now + 0.012);
  gain.gain.exponentialRampToValueAtTime(0.0001, now + durationSec);

  osc.connect(gain);
  gain.connect(ctx.destination);
  osc.start(now);
  osc.stop(now + durationSec + 0.015);
}

/**
 * Plays a crisp, non-intrusive acoustic cue for Ping reachability states.
 * Safe no-op in headless/Node environments or when audio is blocked by autoplay policy.
 */
export function playPingCue(kind: AudioCueKind, volume = 0.14): boolean {
  const ctx = getAudioContext();
  if (!ctx) return false;
  const vol = Math.min(0.4, Math.max(0.02, volume));
  try {
    switch (kind) {
      case 'ok':
        scheduleTone(ctx, 880, 0, 0.065, vol * 0.75, 'sine');
        break;
      case 'fail':
        scheduleTone(ctx, 240, 0, 0.11, vol * 0.9, 'triangle');
        break;
      case 'recover':
        // Bright ascending 2-note chime: device came back online
        scheduleTone(ctx, 660, 0, 0.085, vol, 'sine');
        scheduleTone(ctx, 990, 0.09, 0.13, vol, 'sine');
        break;
      case 'down':
        // Distinct descending 2-note alert: target went offline
        scheduleTone(ctx, 520, 0, 0.1, vol, 'triangle');
        scheduleTone(ctx, 260, 0.11, 0.16, vol, 'triangle');
        break;
    }
    return true;
  } catch {
    return false;
  }
}

let lastTtsAt = 0;

/**
 * Optional browser / WebView TTS speech announcement (e.g. "核心交换机已断开" / "已恢复").
 * Safely no-ops when SpeechSynthesis is unavailable and debounces rapid bursts.
 */
export function speakPingAnnouncement(text: string): boolean {
  const clean = text.trim();
  if (!clean || typeof window === 'undefined' || !('speechSynthesis' in window)) return false;
  const now = Date.now();
  if (now - lastTtsAt < 1800) return false;
  lastTtsAt = now;
  try {
    const synth = window.speechSynthesis;
    synth.cancel();
    const utter = new SpeechSynthesisUtterance(clean);
    utter.lang = 'zh-CN';
    utter.rate = 1.08;
    utter.volume = 0.9;
    synth.speak(utter);
    return true;
  } catch {
    return false;
  }
}

/**
 * Decides which acoustic cue (if any) should fire given audio mode and previous/current reachability.
 */
export function resolvePingCue(
  mode: PingAudioMode,
  prevOk: boolean | null,
  currentOk: boolean,
): AudioCueKind | null {
  if (mode === 'off') return null;
  if (prevOk !== null && prevOk !== currentOk) {
    return currentOk ? 'recover' : 'down';
  }
  if (mode === 'transition') {
    if (prevOk === null && !currentOk) return 'down';
    return null;
  }
  return currentOk ? 'ok' : 'fail';
}

export interface MultiPingTargetSpec {
  id: string;
  raw: string;
  host: string;
  port: number | null;
  label: string;
}

/**
 * Parses a multi-line target list for Multi-Ping:
 * Supports `223.5.5.5`, `192.168.1.1 # 核心网关`, `10.0.0.10:22 # SSH`, `[2001:db8::1]:443`.
 */
export function parseMultiPingTargets(rawText: string): MultiPingTargetSpec[] {
  const seen = new Set<string>();
  const out: MultiPingTargetSpec[] = [];
  const lines = rawText.split(/\r?\n/);

  for (const rawLine of lines) {
    let line = rawLine.trim();
    if (!line || line.startsWith('#') || line.startsWith('//')) continue;

    let label = '';
    // Match `#` comments or whitespace-preceded `//` comments (avoid matching `https://`)
    const noteMatch = /^(.+?)\s*(?:#|\s+\/\/)\s*(.+)$/.exec(line);
    if (noteMatch) {
      line = noteMatch[1].trim();
      label = noteMatch[2].trim();
    } else if (/\s+/.test(line)) {
      const parts = line.split(/\s+/);
      line = parts[0].trim();
      label = parts.slice(1).join(' ').trim();
    }

    // Strip URL scheme if user pasted https://example.com/path
    line = line.replace(/^https?:\/\//i, '').split('/')[0].trim();
    if (!line) continue;

    let host = line;
    let port: number | null = null;
    const v6Port = /^\[([0-9a-fA-F:]+)\]:(\d{1,5})$/.exec(line);
    const v4OrDomainPort = /^([^:\s]+):(\d{1,5})$/.exec(line);
    if (v6Port) {
      host = v6Port[1];
      const p = Number(v6Port[2]);
      if (p >= 1 && p <= 65535) port = p;
    } else if (v4OrDomainPort && !line.includes('::')) {
      host = v4OrDomainPort[1];
      const p = Number(v4OrDomainPort[2]);
      if (p >= 1 && p <= 65535) port = p;
    }

    const key = `${host.toLowerCase()}${port !== null ? `:${port}` : ''}`;
    if (seen.has(key)) continue;
    seen.add(key);

    out.push({
      id: key,
      raw: rawLine.trim(),
      host,
      port,
      label,
    });
  }

  return out;
}

/**
 * Pebrel-inspired Terminal Workspace Engine for NetPulse v3.9.0:
 * - Flexible multi-pane split layouts (`single` / `cols-2` / `rows-2` / `grid-3` / `grid-4`)
 *   with draggable divider ratios, pane swap, and active-pane zoom
 * - Environment color tags (Production / Cutover / Staging / Test / Bastion)
 * - Zero-secret workspace layout templates & crash-safe last-session restore
 * - OSC 7 working-directory extraction + OSC 9 / OSC 777 / BEL attention signal parsing
 * - Hybrid Inline Ghost-Text + Frequency-Ranked Command Completion
 */

import { suggestTerminalCommands, type CommandSuggestion } from './terminalThemes.ts';
import type { QuickButton } from './terminalHelpers.ts';

export type SplitLayoutMode = 'single' | 'cols-2' | 'rows-2' | 'grid-3' | 'grid-4';

export type TabColorTag = 'none' | 'prod' | 'cutover' | 'staging' | 'test' | 'bastion';

export interface TabColorMeta {
  id: TabColorTag;
  label: string;
  shortLabel: string;
  dotColor: string;
  borderColor: string;
  bgTint: string;
}

export const TAB_COLOR_TAGS: ReadonlyArray<TabColorMeta> = [
  {
    id: 'none',
    label: '默认无色标',
    shortLabel: '默认',
    dotColor: 'var(--ok)',
    borderColor: 'var(--border)',
    bgTint: 'transparent',
  },
  {
    id: 'prod',
    label: '生产核心（高危防误操）',
    shortLabel: '生产',
    dotColor: '#ef4444',
    borderColor: 'rgba(239, 68, 68, 0.58)',
    bgTint: 'rgba(239, 68, 68, 0.08)',
  },
  {
    id: 'cutover',
    label: '割接变更中',
    shortLabel: '割接',
    dotColor: '#f59e0b',
    borderColor: 'rgba(245, 158, 11, 0.58)',
    bgTint: 'rgba(245, 158, 11, 0.08)',
  },
  {
    id: 'staging',
    label: '汇聚 / 预发环境',
    shortLabel: '预发',
    dotColor: '#3b82f6',
    borderColor: 'rgba(59, 130, 246, 0.52)',
    bgTint: 'rgba(59, 130, 246, 0.08)',
  },
  {
    id: 'test',
    label: '测试 / 实验环境',
    shortLabel: '测试',
    dotColor: '#10b981',
    borderColor: 'rgba(16, 185, 129, 0.52)',
    bgTint: 'rgba(16, 185, 129, 0.08)',
  },
  {
    id: 'bastion',
    label: '跳板机 / 堡垒机',
    shortLabel: '跳板',
    dotColor: '#8b5cf6',
    borderColor: 'rgba(139, 92, 246, 0.52)',
    bgTint: 'rgba(139, 92, 246, 0.08)',
  },
];

export function getTabColorMeta(tag?: TabColorTag | null): TabColorMeta {
  return TAB_COLOR_TAGS.find((c) => c.id === tag) ?? TAB_COLOR_TAGS[0];
}

export function requiredSlotsForLayout(mode: SplitLayoutMode): number {
  switch (mode) {
    case 'single':
      return 1;
    case 'cols-2':
    case 'rows-2':
      return 2;
    case 'grid-3':
      return 3;
    case 'grid-4':
      return 4;
  }
}

/**
 * Reconciles desired `paneSlots` with currently open `tabIds` and `activeId`,
 * guaranteeing every visible slot points to a valid distinct session ID (up to available tabs)
 * and `activeId` is always present in slot 0 or one of the visible slots.
 */
export function reconcilePaneSlots(
  mode: SplitLayoutMode,
  currentSlots: string[],
  tabIds: string[],
  activeId: string | null,
): string[] {
  const validSet = new Set(tabIds);
  const need = Math.min(requiredSlotsForLayout(mode), tabIds.length);
  if (need <= 0) return [];

  const next: string[] = [];
  const seen = new Set<string>();

  if (mode === 'single') {
    const primary = activeId && validSet.has(activeId) ? activeId : tabIds[0];
    return primary ? [primary] : [];
  }

  for (const id of currentSlots) {
    if (next.length >= need) break;
    if (validSet.has(id) && !seen.has(id)) {
      next.push(id);
      seen.add(id);
    }
  }

  // Ensure activeId is visible in the split layout
  if (activeId && validSet.has(activeId) && !seen.has(activeId)) {
    if (next.length < need) {
      next.unshift(activeId);
    } else {
      next[0] = activeId;
    }
    seen.add(activeId);
  }

  // Fill remaining slots with other open tabs
  for (const id of tabIds) {
    if (next.length >= need) break;
    if (!seen.has(id)) {
      next.push(id);
      seen.add(id);
    }
  }
  return next;
}

/**
 * Swaps the active pane with its neighbor in the requested direction (`left` | `right` | `up` | `down`)
 * matching Pebrel's `Ctrl+Alt+Shift+Arrow` spatial pane swapping ergonomics.
 */
export function swapPaneInDirection(
  mode: SplitLayoutMode,
  slots: string[],
  activeId: string,
  direction: 'left' | 'right' | 'up' | 'down',
): string[] {
  const idx = slots.indexOf(activeId);
  if (idx < 0 || slots.length < 2) return slots;
  let target = -1;

  if (mode === 'cols-2') {
    if (direction === 'left' || direction === 'right') target = idx === 0 ? 1 : 0;
  } else if (mode === 'rows-2') {
    if (direction === 'up' || direction === 'down') target = idx === 0 ? 1 : 0;
  } else if (mode === 'grid-3') {
    // slot 0 = left tall pane, slot 1 = right-top, slot 2 = right-bottom
    if (idx === 0 && direction === 'right') target = 1;
    else if ((idx === 1 || idx === 2) && direction === 'left') target = 0;
    else if (idx === 1 && direction === 'down') target = 2;
    else if (idx === 2 && direction === 'up') target = 1;
  } else if (mode === 'grid-4') {
    // [0, 1] / [2, 3]
    const row = Math.floor(idx / 2);
    const col = idx % 2;
    if (direction === 'left' && col === 1) target = idx - 1;
    else if (direction === 'right' && col === 0 && idx + 1 < slots.length) target = idx + 1;
    else if (direction === 'up' && row === 1) target = idx - 2;
    else if (direction === 'down' && row === 0 && idx + 2 < slots.length) target = idx + 2;
  }

  if (target < 0 || target >= slots.length || target === idx) return slots;
  const copy = [...slots];
  const tmp = copy[idx];
  copy[idx] = copy[target];
  copy[target] = tmp;
  return copy;
}

export function clampSplitRatio(ratio: number): number {
  if (!Number.isFinite(ratio)) return 50;
  return Math.max(25, Math.min(75, Math.round(ratio * 10) / 10));
}

// =============================================================================
// Zero-Secret Workspace Layout Templates & Last-Session Snapshot
// =============================================================================

export interface SavedWorkspaceSlot {
  protocol: 'ssh' | 'telnet' | 'serial' | 'local';
  title: string;
  host?: string;
  port?: number;
  username?: string;
  serialPort?: string;
  baudRate?: number;
  shell?: string;
  charset?: string;
  colorTag?: TabColorTag;
}

export interface WorkspaceLayoutTemplate {
  id: string;
  name: string;
  layoutMode: SplitLayoutMode;
  splitRatioX: number;
  splitRatioY: number;
  slots: SavedWorkspaceSlot[];
  savedAt: number;
}

export interface LastWorkspaceSnapshot {
  layoutMode: SplitLayoutMode;
  splitRatioX: number;
  splitRatioY: number;
  tabLayoutMode: 'top' | 'sidebar';
  slots: SavedWorkspaceSlot[];
  savedAt: number;
  restoreAttempts?: number;
}

export const WORKSPACE_TEMPLATES_KEY = 'np_v3_term_workspace_templates_v1';
export const LAST_WORKSPACE_KEY = 'np_v3_term_last_workspace_v1';
export const QUARANTINED_WORKSPACE_KEY = 'np_v3_term_crashed_workspace_v1';

/**
 * Strips all credential fields (passwords, private keys, passphrases) so workspace snapshots
 * and saved layout templates NEVER persist secrets to localStorage.
 */
export function sanitizeWorkspaceSlot(raw: Partial<SavedWorkspaceSlot> & Record<string, unknown>): SavedWorkspaceSlot | null {
  const proto =
    raw.protocol === 'ssh' || raw.protocol === 'telnet' || raw.protocol === 'serial' || raw.protocol === 'local'
      ? raw.protocol
      : null;
  if (!proto) return null;
  const colorTag: TabColorTag =
    raw.colorTag === 'prod' ||
    raw.colorTag === 'cutover' ||
    raw.colorTag === 'staging' ||
    raw.colorTag === 'test' ||
    raw.colorTag === 'bastion'
      ? raw.colorTag
      : 'none';
  return {
    protocol: proto,
    title: String(raw.title || raw.host || proto).slice(0, 80),
    host: typeof raw.host === 'string' && raw.host.trim() ? raw.host.trim() : undefined,
    port: typeof raw.port === 'number' && Number.isFinite(raw.port) ? raw.port : undefined,
    username: typeof raw.username === 'string' && raw.username.trim() ? raw.username.trim() : undefined,
    serialPort: typeof raw.serialPort === 'string' && raw.serialPort.trim() ? raw.serialPort.trim() : undefined,
    baudRate: typeof raw.baudRate === 'number' && Number.isFinite(raw.baudRate) ? raw.baudRate : undefined,
    shell: typeof raw.shell === 'string' && raw.shell.trim() ? raw.shell.trim() : undefined,
    charset: typeof raw.charset === 'string' && raw.charset.trim() ? raw.charset.trim() : undefined,
    colorTag,
  };
}

export function loadWorkspaceTemplates(): WorkspaceLayoutTemplate[] {
  try {
    const raw = localStorage.getItem(WORKSPACE_TEMPLATES_KEY);
    if (!raw) return [];
    const arr = JSON.parse(raw) as unknown;
    if (!Array.isArray(arr)) return [];
    const out: WorkspaceLayoutTemplate[] = [];
    for (const item of arr) {
      if (!item || typeof item !== 'object') continue;
      const o = item as Record<string, unknown>;
      const slots = Array.isArray(o.slots)
        ? o.slots
            .map((s) => (s && typeof s === 'object' ? sanitizeWorkspaceSlot(s as Record<string, unknown>) : null))
            .filter((s): s is SavedWorkspaceSlot => s !== null)
        : [];
      if (slots.length === 0) continue;
      const mode: SplitLayoutMode =
        o.layoutMode === 'cols-2' || o.layoutMode === 'rows-2' || o.layoutMode === 'grid-3' || o.layoutMode === 'grid-4'
          ? o.layoutMode
          : 'single';
      out.push({
        id: String(o.id || `ws-${Date.now()}`),
        name: String(o.name || '未命名布局').slice(0, 60),
        layoutMode: mode,
        splitRatioX: clampSplitRatio(Number(o.splitRatioX ?? 50)),
        splitRatioY: clampSplitRatio(Number(o.splitRatioY ?? 50)),
        slots,
        savedAt: Number(o.savedAt || Date.now()),
      });
    }
    return out;
  } catch {
    return [];
  }
}

export function saveWorkspaceTemplates(list: WorkspaceLayoutTemplate[]): void {
  try {
    localStorage.setItem(WORKSPACE_TEMPLATES_KEY, JSON.stringify(list.slice(0, 20)));
  } catch {
    // ignore storage quota errors
  }
}

export function saveLastWorkspaceSnapshot(snap: LastWorkspaceSnapshot | null): void {
  try {
    if (!snap || snap.slots.length === 0) {
      localStorage.removeItem(LAST_WORKSPACE_KEY);
      return;
    }
    const cleanSlots = snap.slots
      .map((s) => sanitizeWorkspaceSlot(s as unknown as Record<string, unknown>))
      .filter((s): s is SavedWorkspaceSlot => s !== null);
    if (cleanSlots.length === 0) {
      localStorage.removeItem(LAST_WORKSPACE_KEY);
      return;
    }
    localStorage.setItem(
      LAST_WORKSPACE_KEY,
      JSON.stringify({
        layoutMode: snap.layoutMode,
        splitRatioX: clampSplitRatio(snap.splitRatioX),
        splitRatioY: clampSplitRatio(snap.splitRatioY),
        tabLayoutMode: snap.tabLayoutMode === 'sidebar' ? 'sidebar' : 'top',
        slots: cleanSlots.slice(0, 12),
        savedAt: snap.savedAt || Date.now(),
        restoreAttempts: snap.restoreAttempts ?? 0,
      }),
    );
  } catch {
    // ignore
  }
}

/**
 * Loads last saved workspace snapshot with Pebrel-style crash quarantine:
 * if a previous restore attempt crashed >= 2 times, moves it aside to QUARANTINED_WORKSPACE_KEY.
 */
export function loadLastWorkspaceSnapshot(): LastWorkspaceSnapshot | null {
  try {
    const raw = localStorage.getItem(LAST_WORKSPACE_KEY);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as Record<string, unknown>;
    const attempts = Number(parsed.restoreAttempts ?? 0);
    if (attempts >= 2) {
      localStorage.setItem(QUARANTINED_WORKSPACE_KEY, raw);
      localStorage.removeItem(LAST_WORKSPACE_KEY);
      return null;
    }
    const slots = Array.isArray(parsed.slots)
      ? parsed.slots
          .map((s) => (s && typeof s === 'object' ? sanitizeWorkspaceSlot(s as Record<string, unknown>) : null))
          .filter((s): s is SavedWorkspaceSlot => s !== null)
      : [];
    if (slots.length === 0) return null;
    const mode: SplitLayoutMode =
      parsed.layoutMode === 'cols-2' ||
      parsed.layoutMode === 'rows-2' ||
      parsed.layoutMode === 'grid-3' ||
      parsed.layoutMode === 'grid-4'
        ? parsed.layoutMode
        : 'single';
    return {
      layoutMode: mode,
      splitRatioX: clampSplitRatio(Number(parsed.splitRatioX ?? 50)),
      splitRatioY: clampSplitRatio(Number(parsed.splitRatioY ?? 50)),
      tabLayoutMode: parsed.tabLayoutMode === 'sidebar' ? 'sidebar' : 'top',
      slots,
      savedAt: Number(parsed.savedAt || Date.now()),
      restoreAttempts: attempts,
    };
  } catch {
    return null;
  }
}

// =============================================================================
// Terminal OSC 7 Working Directory & OSC 9 / 777 / BEL Attention Signal Parser
// =============================================================================

export interface TerminalChunkSignals {
  /** Decoded working directory path from OSC 7 (`\x1b]7;file://host/path\x07`) */
  cwd: string | null;
  /** Notification / attention text from OSC 9 / OSC 777 or standalone BEL */
  attentionMessage: string | null;
  hasBell: boolean;
}

/**
 * Extracts OSC 7 current-working-directory updates and OSC 9 / OSC 777 / BEL attention signals
 * from raw terminal output chunks without disturbing normal display rendering.
 */
export function extractTerminalSignals(rawChunk: string): TerminalChunkSignals {
  let cwd: string | null = null;
  let attentionMessage: string | null = null;
  let hasBell = false;

  if (!rawChunk) return { cwd, attentionMessage, hasBell };

  // OSC 7: ESC ] 7 ; file://<host><percent-encoded-path> (BEL | ST)
  const osc7Re = /\x1b\]7;file:\/\/[^/\x07\x1b]*(\/[^\x07\x1b]*)(?:\x07|\x1b\\)/g;
  let m: RegExpExecArray | null;
  while ((m = osc7Re.exec(rawChunk)) !== null) {
    try {
      const decoded = decodeURIComponent(m[1]).trim();
      if (decoded.startsWith('/')) cwd = decoded;
    } catch {
      if (m[1].startsWith('/')) cwd = m[1];
    }
  }

  // OSC 9 (iTerm2 / ConEmu / Pebrel notification): ESC ] 9 ; <msg> (BEL | ST)
  // Ignore OSC 9;4;... progress state codes unless message text is non-numeric
  const osc9Re = /\x1b\]9;([^\x07\x1b]+)(?:\x07|\x1b\\)/g;
  while ((m = osc9Re.exec(rawChunk)) !== null) {
    const body = m[1].trim();
    if (body && !body.startsWith('4;')) {
      attentionMessage = body.slice(0, 120);
    } else if (body.startsWith('4;0')) {
      // Progress finished signal
      attentionMessage = '后台任务执行完成';
    }
  }

  // OSC 777: ESC ] 777 ; notify ; <title> ; <body> (BEL | ST)
  const osc777Re = /\x1b\]777;notify;([^;\x07\x1b]*);([^\x07\x1b]*)(?:\x07|\x1b\\)/g;
  while ((m = osc777Re.exec(rawChunk)) !== null) {
    const combined = [m[1].trim(), m[2].trim()].filter(Boolean).join(' · ');
    if (combined) attentionMessage = combined.slice(0, 120);
  }

  // Detect standalone BEL (\x07) that is NOT the terminator of an OSC sequence
  const strippedOsc = rawChunk.replace(/\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)/g, '');
  if (strippedOsc.includes('\x07')) {
    hasBell = true;
    if (!attentionMessage) attentionMessage = '终端触发提醒 (BEL)';
  }

  return { cwd, attentionMessage, hasBell };
}

// =============================================================================
// Hybrid Inline Ghost-Text + Frequency-Ranked Command Completion
// =============================================================================

export interface HybridCompletionResult {
  /** Remaining suffix to display as translucent inline ghost text right after user's typed text */
  ghostSuffix: string;
  /** Full top command when user hits Tab or Right-Arrow */
  topCommand: string | null;
  suggestions: CommandSuggestion[];
}

export function buildHybridCompletions(
  input: string,
  history: string[],
  quickButtons: QuickButton[],
  sshAliases: string[],
  limit = 6,
): HybridCompletionResult {
  const trimmedStart = input.trimStart();
  if (!trimmedStart) {
    return { ghostSuffix: '', topCommand: null, suggestions: [] };
  }
  const lower = trimmedStart.toLowerCase();

  // 1. Frequency + recency weighted session history candidates
  const freqMap = new Map<string, { cmd: string; count: number; latestIdx: number }>();
  for (let i = 0; i < history.length; i += 1) {
    const cmd = history[i].trim();
    if (!cmd) continue;
    const prev = freqMap.get(cmd);
    if (prev) {
      prev.count += 1;
    } else {
      freqMap.set(cmd, { cmd, count: 1, latestIdx: i });
    }
  }

  const scored: Array<CommandSuggestion & { score: number }> = [];
  const seen = new Set<string>();

  for (const entry of freqMap.values()) {
    const cl = entry.cmd.toLowerCase();
    if (cl === lower) continue;
    const isPrefix = cl.startsWith(lower);
    if (!isPrefix && !cl.includes(lower)) continue;
    seen.add(cl);
    const recencyBonus = Math.max(0, 30 - entry.latestIdx);
    scored.push({
      command: entry.cmd,
      source: '高频历史',
      task: entry.count > 1 ? `用过 ${entry.count} 次` : '最近使用',
      risk: 'read',
      score: (isPrefix ? 200 : 80) + entry.count * 12 + recencyBonus,
    });
  }

  // 2. ~/.ssh/config alias completions when typing `ssh ...` or `ping ...`
  const sshMatch = lower.match(/^(ssh|scp|ping|mtr)\s+(.*)$/);
  if (sshMatch && sshAliases.length > 0) {
    const verb = sshMatch[1];
    const hostPrefix = sshMatch[2].trim();
    for (const alias of sshAliases) {
      const al = alias.toLowerCase();
      if (hostPrefix && !al.startsWith(hostPrefix) && !al.includes(hostPrefix)) continue;
      const full = `${verb} ${alias}`;
      const fl = full.toLowerCase();
      if (fl === lower || seen.has(fl)) continue;
      seen.add(fl);
      scored.push({
        command: full,
        source: 'SSH Config',
        task: `主机别名 ${alias}`,
        risk: 'read',
        score: al.startsWith(hostPrefix) ? 185 : 90,
      });
    }
  }

  // 3. Merge existing vendor CLI & quick-button dictionary
  const base = suggestTerminalCommands(trimmedStart, [], quickButtons, limit + 4);
  for (const item of base) {
    const cl = item.command.toLowerCase();
    if (cl === lower || seen.has(cl)) continue;
    seen.add(cl);
    scored.push({
      ...item,
      score: cl.startsWith(lower) ? 150 : 60,
    });
  }

  scored.sort((a, b) => b.score - a.score || a.command.length - b.command.length);
  const suggestions: CommandSuggestion[] = scored
    .slice(0, limit)
    .map(({ command, source, task, risk }) => ({
      command,
      source,
      task,
      risk,
    }));

  // Compute inline ghost suffix strictly for prefix match so cursor alignment stays pixel-accurate
  const prefixHit = suggestions.find((s) => s.command.toLowerCase().startsWith(lower));
  const ghostSuffix =
    prefixHit && input.length === trimmedStart.length
      ? prefixHit.command.slice(input.length)
      : '';

  return {
    ghostSuffix,
    topCommand: prefixHit?.command ?? suggestions[0]?.command ?? null,
    suggestions,
  };
}

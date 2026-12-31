export type LineEndingMode = 'cr' | 'lf' | 'crlf';

export interface HighlightRule {
  id: string;
  name: string;
  pattern: string;
  ansiCode: string;
  colorHex?: string;
  matchCase?: boolean;
  enabled: boolean;
}

export interface QuickButton {
  id: string;
  group: string;
  label: string;
  command: string; // supports \r (Enter) and \p (1s pause)
}

export interface PastePlan {
  normalized: string;
  trimmedEnd: string;
  hadTrailingNewline: boolean;
  hasInternalNewline: boolean;
  lineCount: number;
  isMultiLine: boolean;
  isOnlyBlankNewlines: boolean;
}

export interface DiffHandoffPayload {
  side: 'before' | 'after';
  text: string;
  label: string;
  ts: number;
}

export interface LintHandoffPayload {
  text: string;
  label: string;
  ts: number;
}

export interface TermScriptHandoffPayload {
  script: string;
  label: string;
  ts: number;
}

export interface RemoteSftpTarget {
  sessionId: string;
  remotePath: string;
  hostLabel: string;
}

export interface EditorHandoffPayload {
  text: string;
  title: string;
  ts: number;
  remoteSftp?: RemoteSftpTarget;
}

export const DIFF_HANDOFF_KEY = 'np_v3_diff_handoff_v1';
export const LINT_HANDOFF_KEY = 'np_v3_lint_handoff_v1';
export const TERM_SCRIPT_HANDOFF_KEY = 'np_v3_term_script_handoff_v1';
export const EDITOR_HANDOFF_KEY = 'np_v3_editor_handoff_v1';
export const STORAGE_ASSETS_KEY = 'np_v3_device_assets_v1';
export const STORAGE_SNAPSHOTS_KEY = 'np_v3_config_snapshots_v1';

// eslint-disable-next-line no-control-regex
const ANSI_RE = /\x1B\[[0-9;?]*[ -/]*[@-~]|\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)|\x1B[@-Z\\-_]/g;

export function stripAnsi(input: string): string {
  return input.replace(ANSI_RE, '');
}

export function lineEndingToEol(mode: LineEndingMode): string {
  if (mode === 'lf') return '\n';
  if (mode === 'crlf') return '\r\n';
  return '\r';
}

/**
 * Industry-standard Backspace byte per protocol (aligned with SecureCRT / Xshell / PuTTY):
 * - Telnet & Serial consoles (H3C Comware, Huawei VRP, Cisco IOS, Ruijie) expect BS (0x08 / ^H).
 * - Modern SSH & Local PTY shells expect DEL (0x7F) matching SSH `VERASE = 0x7F`.
 */
export function defaultBackspaceAsBsForProtocol(
  protocol: 'ssh' | 'telnet' | 'serial' | 'local' | string,
): boolean {
  return protocol === 'telnet' || protocol === 'serial';
}

/**
 * Translates outgoing xterm.js keystroke chunks according to session Backspace & EOL settings:
 * - Backspace (`\x7f`) -> `\x08` when `backspaceAsBs` is enabled
 * - Forward Delete (`\x1b[3~`) -> `\x7f` (DEL) when `backspaceAsBs` is enabled (H3C/Huawei/Cisco Telnet & Console)
 * - Enter (`\r`) -> configured EOL (`cr` / `lf` / `crlf`)
 */
export function translateTerminalInputChunk(
  chunk: string,
  opts: { backspaceAsBs: boolean; lineEnding: LineEndingMode },
): string {
  if (opts.backspaceAsBs && chunk === '\x7f') {
    return '\x08';
  }
  if (opts.backspaceAsBs && chunk === '\x1b[3~') {
    return '\x7f';
  }
  if (chunk === '\r' && opts.lineEnding !== 'cr') {
    return lineEndingToEol(opts.lineEnding);
  }
  return chunk;
}

export function isTerminalFocusedElement(el: Element | null | undefined): boolean {
  if (!el) return false;
  if (el.classList?.contains('xterm-helper-textarea')) return true;
  return Boolean(typeof (el as HTMLElement).closest === 'function' && (el as HTMLElement).closest('.xterm'));
}

export const DEFAULT_HIGHLIGHT_RULES: HighlightRule[] = [
  {
    id: 'hl-up',
    name: '正常 / UP',
    pattern: String.raw`\b(up|established|full|ok|active|connected|success|listening)\b`,
    ansiCode: '1;32',
    enabled: true,
  },
  {
    id: 'hl-down',
    name: '故障 / DOWN',
    pattern: String.raw`\b(down|err-disable|errdisabled|crc|fail(?:ed)?|error|denied|critical|offline|unreachable|timeout|blocked)\b`,
    ansiCode: '1;31',
    enabled: true,
  },
  {
    id: 'hl-warn',
    name: '告警 / 波动',
    pattern: String.raw`\b(warn(?:ing)?|flap(?:ping)?|init|half|standby|degraded|drop(?:ped)?|discard)\b`,
    ansiCode: '1;33',
    enabled: true,
  },
  {
    id: 'hl-if',
    name: '接口名称',
    pattern: String.raw`\b(?:GigabitEthernet|Ten-GigabitEthernet|TenGigabitEthernet|FastEthernet|Ethernet|Eth-Trunk|Vlanif|Vlan|LoopBack|Loopback|GE|XGE|XGigabitEthernet|Gi|Fa|Te|Po|Lo|eth|ens|enp|wlan|bond|br)\d+(?:[/.:]\d+)*\b`,
    ansiCode: '36',
    enabled: true,
  },
  {
    id: 'hl-ip',
    name: 'IPv4 地址',
    pattern: String.raw`\b(?:(?:25[0-5]|2[0-4]\d|[01]?\d\d?)\.){3}(?:25[0-5]|2[0-4]\d|[01]?\d\d?)(?:/\d{1,2})?\b`,
    ansiCode: '1;35',
    enabled: true,
  },
  {
    id: 'hl-mac',
    name: 'MAC 地址',
    pattern: String.raw`\b(?:[0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}\b|\b(?:[0-9a-fA-F]{4}[.-]){2}[0-9a-fA-F]{4}\b`,
    ansiCode: '1;34',
    enabled: true,
  },
];

export const HIGHLIGHT_SWATCHES: Array<{ name: string; ansiCode: string; color: string }> = [
  { name: 'CRT 红', ansiCode: '1;38;2;248;113;113', color: '#f87171' },
  { name: 'CRT 绿', ansiCode: '1;38;2;74;222;128', color: '#4ade80' },
  { name: 'CRT 橙', ansiCode: '38;2;251;146;60', color: '#fb923c' },
  { name: 'CRT 蓝', ansiCode: '38;2;56;189;248', color: '#38bdf8' },
  { name: 'CRT 紫', ansiCode: '38;2;232;121;249', color: '#e879f9' },
  { name: '亮黄', ansiCode: '1;33', color: '#fbbf24' },
  { name: '青色', ansiCode: '36', color: '#22d3ee' },
  { name: '灰暗', ansiCode: '90', color: '#94a3b8' },
  { name: '亮白', ansiCode: '1;37', color: '#f8fafc' },
];

export const DEFAULT_QUICK_BUTTONS: QuickButton[] = [
  { id: 'g1', group: '通用', label: 'Ctrl+C', command: '\x03' },
  { id: 'g2', group: '通用', label: '清屏', command: 'clear\\r' },
  { id: 'g3', group: '通用', label: '退出', command: 'exit\\r' },
  { id: 'h1', group: 'Huawei', label: '关闭分页', command: 'screen-length 0 temporary\\r' },
  { id: 'h2', group: 'Huawei', label: '查看配置', command: 'display current-configuration\\r' },
  { id: 'h3', group: 'Huawei', label: '接口摘要', command: 'display ip interface brief\\r' },
  { id: 'h4', group: 'Huawei', label: 'MAC 表', command: 'display mac-address\\r' },
  { id: 'h5', group: 'Huawei', label: 'LLDP 邻居', command: 'display lldp neighbor brief\\r' },
  { id: 'h5b', group: 'Huawei', label: '光模块', command: 'display transceiver verbose\\r' },
  { id: 'h6', group: 'Huawei', label: '保存配置', command: 'save\\r\\py\\r' },
  { id: 'h3c1', group: 'H3C', label: '关闭分页', command: 'screen-length disable\\r' },
  { id: 'h3c2', group: 'H3C', label: '查看配置', command: 'display current-configuration\\r' },
  { id: 'h3c3', group: 'H3C', label: '接口摘要', command: 'display ip interface brief\\r' },
  { id: 'h3c4', group: 'H3C', label: 'LLDP 邻居', command: 'display lldp neighbor-information list\\r' },
  { id: 'h3c5', group: 'H3C', label: '强制保存', command: 'save force\\r' },
  { id: 'c1', group: 'Cisco', label: '关闭分页', command: 'terminal length 0\\r' },
  { id: 'c2', group: 'Cisco', label: '查看配置', command: 'show running-config\\r' },
  { id: 'c3', group: 'Cisco', label: '接口摘要', command: 'show ip interface brief\\r' },
  { id: 'c3b', group: 'Cisco', label: 'CDP 邻居', command: 'show cdp neighbors\\r' },
  { id: 'c3c', group: 'Cisco', label: 'LLDP 邻居', command: 'show lldp neighbors\\r' },
  { id: 'c4', group: 'Cisco', label: '路由表', command: 'show ip route\\r' },
  { id: 'c5', group: 'Cisco', label: '保存配置', command: 'write memory\\r' },
  { id: 'l1', group: 'Linux', label: '系统概览', command: 'uname -a && uptime && free -h\\r' },
  { id: 'l2', group: 'Linux', label: '网卡与路由', command: 'ip -br a && ip r\\r' },
  { id: 'l3', group: 'Linux', label: '监听端口', command: 'ss -tulnp\\r' },
  { id: 'l4', group: 'Linux', label: '磁盘空间', command: 'df -h\\r' },
  { id: 'l5', group: 'Linux', label: 'LLDP 邻居', command: 'lldpctl\\r' },
];

const DANGEROUS_CMD_RE =
  /(?:^|[\s;&|])(?:save|write(?:\s+mem|\s+erase)?|reload|reboot|reset|erase|delete|format|shutdown|poweroff|halt|mkfs|dd|rm|kill|killall|pkill|undo|no\s+shutdown|init\s+0|init\s+6)\b/i;

export function isDangerousCommand(command: string): boolean {
  const expanded = command.replace(/\\r|\\n|\\p/g, ' ');
  return DANGEROUS_CMD_RE.test(expanded);
}

/**
 * Formats a QuickButton command template into clean editable text for the bottom command editor.
 * Strips trailing `\r`/`\n` so pasting into editor does not accidentally trigger execution.
 */
export function formatQuickCommandForEditor(template: string): string {
  if (template === '\x03') return '^C';
  return template
    .replace(/\\p/g, '')
    .replace(/\\r\\n|\\r|\\n/g, '\n')
    .replace(/\n+$/, '');
}

export type QuickCommandStep = { type: 'text'; text: string } | { type: 'pause'; ms: number };

/**
 * Parses a QuickButton command template supporting `\r`, `\n`, `\p` (1000ms pause), and `\\`.
 */
export function parseQuickButtonSteps(template: string, eol: string): QuickCommandStep[] {
  const steps: QuickCommandStep[] = [];
  let buf = '';
  let i = 0;
  while (i < template.length) {
    if (template[i] === '\\' && i + 1 < template.length) {
      const nxt = template[i + 1];
      if (nxt === 'p') {
        if (buf) {
          steps.push({ type: 'text', text: buf });
          buf = '';
        }
        steps.push({ type: 'pause', ms: 1000 });
        i += 2;
        continue;
      }
      if (nxt === 'r' || nxt === 'n') {
        buf += eol;
        i += 2;
        continue;
      }
      if (nxt === '\\') {
        buf += '\\';
        i += 2;
        continue;
      }
    }
    buf += template[i];
    i += 1;
  }
  if (buf) steps.push({ type: 'text', text: buf });
  return steps;
}

export function cleanCopiedSelection(raw: string): string {
  if (!raw) return '';
  const normalized = raw.replace(/\r\n|\r|\u2028|\u2029/g, '\n');
  const lines = normalized.split('\n').map((l) => l.replace(/[ \t]+$/, ''));
  while (lines.length > 0 && lines[lines.length - 1] === '') {
    lines.pop();
  }
  return lines.join('\n');
}

export function analyzePasteText(raw: string): PastePlan {
  const normalized = raw.replace(/\r\n|\r|\u2028|\u2029/g, '\n');
  const trimmedEnd = normalized.replace(/\n+$/, '');
  const hadTrailingNewline = trimmedEnd.length < normalized.length;
  const hasInternalNewline = trimmedEnd.includes('\n');
  const lineCount = trimmedEnd ? trimmedEnd.split('\n').length : 0;
  return {
    normalized,
    trimmedEnd,
    hadTrailingNewline,
    hasInternalNewline,
    lineCount,
    isMultiLine: hasInternalNewline,
    isOnlyBlankNewlines: trimmedEnd.length === 0,
  };
}

export function formatForDirectPaste(
  plan: PastePlan,
  eol: string,
  stripTrailingEnter: boolean,
): string {
  if (!plan.trimmedEnd) return '';
  const body = plan.trimmedEnd.replace(/\n/g, eol);
  if (!stripTrailingEnter && plan.hadTrailingNewline) {
    return `${body}${eol}`;
  }
  return body;
}

/**
 * SecureCRT-style ANSI-safe keyword regex highlighter + optional OMZ/Powerlevel10k-style
 * device/shell prompt accenting (User view `<Host>` cyan, Config view `[Host]` / `(config)#` amber).
 * Only wraps plain uncolored runs outside existing ANSI sequences and alt-screen TUIs.
 */
const PROMPT_PATTERNS: Array<{ re: RegExp; code: string }> = [
  // Huawei / H3C System or Interface Config View: [SW-CORE-01] or [SW-CORE-01-GigabitEthernet1/0/1]
  { re: /(^|\r?\n)(\[[^[\]\r\n]{1,64}\])/g, code: '1;38;2;251;191;36' },
  // Huawei / H3C User View: <SW-CORE-01>
  { re: /(^|\r?\n)(<[^<>\r\n]{1,48}>)/g, code: '1;38;2;56;189;248' },
  // Cisco / Ruijie / Juniper Config Mode: Switch(config-if)#
  { re: /(^|\r?\n)([A-Za-z0-9._-]{1,40}\([^)\r\n]{1,32}\)#)/g, code: '1;38;2;251;191;36' },
  // Linux root prompt: root@host:path#
  { re: /(^|\r?\n)(root@[A-Za-z0-9._-]+:[^\r\n#]{0,80}#)/g, code: '1;38;2;248;113;113' },
  // Linux non-root prompt: user@host:path$
  { re: /(^|\r?\n)([A-Za-z0-9._-]+@[A-Za-z0-9._-]+:[^\r\n$]{0,80}\$)/g, code: '1;38;2;74;222;128' },
  // Cisco / Ruijie Privileged Exec Mode: Switch#
  { re: /(^|\r?\n)([A-Za-z0-9._-]{2,40}#)(?=\s|$)/g, code: '1;38;2;74;222;128' },
];

export class TerminalHighlighter {
  private inColor = false;
  private inAltScreen = false;
  private compiled: Array<{ re: RegExp; code: string }> = [];

  get isAltScreen(): boolean {
    return this.inAltScreen;
  }

  setRules(rules: HighlightRule[]): void {
    const next: Array<{ re: RegExp; code: string }> = [];
    for (const r of rules) {
      if (!r.enabled || !r.pattern.trim()) continue;
      try {
        const flags = r.matchCase ? 'g' : 'gi';
        next.push({ re: new RegExp(r.pattern, flags), code: r.ansiCode });
      } catch {
        // ignore malformed user regex
      }
    }
    this.compiled = next;
  }

  private trackSeq(seq: string): void {
    if (seq === '\x1b[?1049h' || seq === '\x1b[?47h') {
      this.inAltScreen = true;
    } else if (seq === '\x1b[?1049l' || seq === '\x1b[?47l') {
      this.inAltScreen = false;
    } else if (seq.startsWith('\x1b[') && seq.endsWith('m')) {
      const body = seq.slice(2, -1);
      this.inColor = body.length > 0 && body !== '0';
    }
  }

  observe(chunk: string): void {
    if (!chunk) return;
    ANSI_RE.lastIndex = 0;
    let m: RegExpExecArray | null;
    while ((m = ANSI_RE.exec(chunk)) !== null) {
      this.trackSeq(m[0]);
    }
  }

  apply(chunk: string, enabled: boolean, promptAccentEnabled = false): string {
    if (!chunk) return chunk;
    const hasWork = (enabled && this.compiled.length > 0) || promptAccentEnabled;
    if (!hasWork) {
      this.observe(chunk);
      return chunk;
    }
    let out = '';
    let cursor = 0;
    ANSI_RE.lastIndex = 0;
    let m: RegExpExecArray | null;
    while ((m = ANSI_RE.exec(chunk)) !== null) {
      if (m.index > cursor) {
        const plain = chunk.slice(cursor, m.index);
        out +=
          !this.inAltScreen && !this.inColor
            ? this.highlightPlain(plain, enabled, promptAccentEnabled)
            : plain;
      }
      this.trackSeq(m[0]);
      out += m[0];
      cursor = m.index + m[0].length;
    }
    if (cursor < chunk.length) {
      const tail = chunk.slice(cursor);
      out +=
        !this.inAltScreen && !this.inColor
          ? this.highlightPlain(tail, enabled, promptAccentEnabled)
          : tail;
    }
    return out;
  }

  private highlightPlain(
    text: string,
    keywordsEnabled: boolean,
    promptAccentEnabled: boolean,
  ): string {
    // Merge non-overlapping first-rule-wins spans (prompt accents take top priority).
    const hits: Array<{ start: number; end: number; code: string }> = [];

    if (promptAccentEnabled) {
      for (const { re, code } of PROMPT_PATTERNS) {
        re.lastIndex = 0;
        let m: RegExpExecArray | null;
        while ((m = re.exec(text)) !== null) {
          const lead = m[1] ?? '';
          const prompt = m[2] ?? '';
          if (!prompt) {
            re.lastIndex += 1;
            continue;
          }
          const start = m.index + lead.length;
          const end = start + prompt.length;
          const overlaps = hits.some((h) => start < h.end && end > h.start);
          if (!overlaps) hits.push({ start, end, code });
        }
      }
    }

    if (keywordsEnabled) {
      for (const { re, code } of this.compiled) {
        re.lastIndex = 0;
        let m: RegExpExecArray | null;
        while ((m = re.exec(text)) !== null) {
          if (m[0].length === 0) {
            re.lastIndex += 1;
            continue;
          }
          const start = m.index;
          const end = start + m[0].length;
          const overlaps = hits.some((h) => start < h.end && end > h.start);
          if (!overlaps) hits.push({ start, end, code });
        }
      }
    }

    if (hits.length === 0) return text;
    hits.sort((a, b) => a.start - b.start);
    let out = '';
    let pos = 0;
    for (const h of hits) {
      if (h.start > pos) out += text.slice(pos, h.start);
      out += `\x1b[${h.code}m${text.slice(h.start, h.end)}\x1b[0m`;
      pos = h.end;
    }
    if (pos < text.length) out += text.slice(pos);
    return out;
  }
}

/**
 * Prefixes non-empty incoming terminal lines with dim `[HH:mm:ss] ` timestamps.
 * Skips stamping automatically inside alt-screen TUIs (vim/top/htop).
 */
export class TerminalLineTimestamper {
  private atLineStart = true;

  reset(): void {
    this.atLineStart = true;
  }

  apply(chunk: string, enabled: boolean, skip = false, now?: Date): string {
    if (!chunk) return chunk;
    if (!enabled || skip) {
      this.atLineStart = chunk.endsWith('\n');
      return chunk;
    }
    const dt = now ?? new Date();
    const p2 = (n: number) => String(n).padStart(2, '0');
    const stamp = `\x1b[90m[${p2(dt.getHours())}:${p2(dt.getMinutes())}:${p2(dt.getSeconds())}]\x1b[0m `;
    const lines = chunk.split('\n');
    let out = '';
    for (let i = 0; i < lines.length; i += 1) {
      const line = lines[i];
      if (this.atLineStart && line.replace(/\r/g, '').length > 0) {
        out += stamp;
        this.atLineStart = false;
      }
      out += line;
      if (i < lines.length - 1) {
        out += '\n';
        this.atLineStart = true;
      }
    }
    return out;
  }
}

export function formatTimestampedLog(raw: string, stripAnsiCodes: boolean, includeTimestamps: boolean): string {
  const base = stripAnsiCodes ? stripAnsi(raw).replace(/\r\n/g, '\n').replace(/\r/g, '') : raw;
  if (!includeTimestamps) return base;
  const now = new Date();
  const p2 = (n: number) => String(n).padStart(2, '0');
  const stamp = `[${now.getFullYear()}-${p2(now.getMonth() + 1)}-${p2(now.getDate())} ${p2(now.getHours())}:${p2(now.getMinutes())}:${p2(now.getSeconds())}] `;
  return base
    .split('\n')
    .map((line) => (line.length > 0 ? `${stamp}${line}` : line))
    .join('\n');
}

export function buildSuggestedLogFilename(hostOrTitle: string, now = new Date()): string {
  const p2 = (n: number) => String(n).padStart(2, '0');
  const safe = (hostOrTitle || 'session').replace(/[^A-Za-z0-9._-]+/g, '_').replace(/^_+|_+$/g, '') || 'session';
  return `${safe}_${now.getFullYear()}${p2(now.getMonth() + 1)}${p2(now.getDate())}_${p2(now.getHours())}${p2(now.getMinutes())}${p2(now.getSeconds())}.log`;
}

export function writeDiffHandoff(side: 'before' | 'after', text: string, label: string): void {
  try {
    const payload: DiffHandoffPayload = { side, text, label, ts: Date.now() };
    sessionStorage.setItem(DIFF_HANDOFF_KEY, JSON.stringify(payload));
  } catch {
    // ignore storage errors
  }
}

export function consumeDiffHandoff(): DiffHandoffPayload | null {
  try {
    const raw = sessionStorage.getItem(DIFF_HANDOFF_KEY);
    if (!raw) return null;
    sessionStorage.removeItem(DIFF_HANDOFF_KEY);
    const parsed = JSON.parse(raw) as DiffHandoffPayload;
    if (parsed && (parsed.side === 'before' || parsed.side === 'after') && typeof parsed.text === 'string') {
      return parsed;
    }
    return null;
  } catch {
    return null;
  }
}

export function writeLintHandoff(text: string, label: string): void {
  try {
    const payload: LintHandoffPayload = { text, label, ts: Date.now() };
    sessionStorage.setItem(LINT_HANDOFF_KEY, JSON.stringify(payload));
  } catch {
    // ignore storage errors
  }
}

export function consumeLintHandoff(): LintHandoffPayload | null {
  try {
    const raw = sessionStorage.getItem(LINT_HANDOFF_KEY);
    if (!raw) return null;
    sessionStorage.removeItem(LINT_HANDOFF_KEY);
    const parsed = JSON.parse(raw) as LintHandoffPayload;
    if (parsed && typeof parsed.text === 'string') {
      return parsed;
    }
    return null;
  } catch {
    return null;
  }
}

export function writeTerminalScriptHandoff(script: string, label: string): void {
  try {
    const payload: TermScriptHandoffPayload = { script, label, ts: Date.now() };
    sessionStorage.setItem(TERM_SCRIPT_HANDOFF_KEY, JSON.stringify(payload));
  } catch {
    // ignore storage errors
  }
}

export function consumeTerminalScriptHandoff(): TermScriptHandoffPayload | null {
  try {
    const raw = sessionStorage.getItem(TERM_SCRIPT_HANDOFF_KEY);
    if (!raw) return null;
    sessionStorage.removeItem(TERM_SCRIPT_HANDOFF_KEY);
    const parsed = JSON.parse(raw) as TermScriptHandoffPayload;
    if (parsed && typeof parsed.script === 'string') {
      return parsed;
    }
    return null;
  } catch {
    return null;
  }
}

export function writeEditorHandoff(
  text: string,
  title: string,
  remoteSftp?: RemoteSftpTarget,
): void {
  try {
    const payload: EditorHandoffPayload = {
      text,
      title,
      ts: Date.now(),
      ...(remoteSftp ? { remoteSftp } : {}),
    };
    sessionStorage.setItem(EDITOR_HANDOFF_KEY, JSON.stringify(payload));
    if (typeof window !== 'undefined') {
      window.dispatchEvent(new CustomEvent('netpulse-editor-handoff'));
    }
  } catch {
    // ignore storage errors
  }
}

export function consumeEditorHandoff(): EditorHandoffPayload | null {
  try {
    const raw = sessionStorage.getItem(EDITOR_HANDOFF_KEY);
    if (!raw) return null;
    sessionStorage.removeItem(EDITOR_HANDOFF_KEY);
    const parsed = JSON.parse(raw) as EditorHandoffPayload;
    if (parsed && typeof parsed.text === 'string') {
      return parsed;
    }
    return null;
  } catch {
    return null;
  }
}

export function saveTerminalSnapshotToAssets(params: {
  deviceName: string;
  hostIp: string;
  label: string;
  content: string;
}): { assetName: string; lines: number } {
  const cleanContent = stripAnsi(params.content).replace(/\r\n/g, '\n').replace(/\r/g, '').trim();
  const lines = cleanContent ? cleanContent.split('\n').length : 0;
  const nowStr = new Date().toISOString().slice(0, 19).replace('T', ' ');
  const host = params.hostIp.trim();
  const devName = params.deviceName.trim() || host || '终端设备';

  interface AssetLike {
    id: string;
    name: string;
    ip: string;
    mac: string;
    vendor: string;
    role: string;
    group: string;
    mgmtPort: number;
    notes: string;
    updatedAt: string;
  }
  interface SnapLike {
    id: string;
    assetId: string;
    label: string;
    vendorHint: string;
    content: string;
    lines: number;
    createdAt: string;
  }

  let assets: AssetLike[] = [];
  let snaps: SnapLike[] = [];
  try {
    const aRaw = localStorage.getItem(STORAGE_ASSETS_KEY);
    if (aRaw) assets = JSON.parse(aRaw) as AssetLike[];
  } catch {
    assets = [];
  }
  try {
    const sRaw = localStorage.getItem(STORAGE_SNAPSHOTS_KEY);
    if (sRaw) snaps = JSON.parse(sRaw) as SnapLike[];
  } catch {
    snaps = [];
  }

  let matched = assets.find((a) => (host && a.ip === host) || a.name === devName);
  if (!matched) {
    matched = {
      id: `asset-term-${Date.now()}`,
      name: devName,
      ip: host || '0.0.0.0',
      mac: '',
      vendor: '华三 H3C',
      role: '核心交换机',
      group: '终端抓取',
      mgmtPort: 22,
      notes: '由全协议终端自动归档',
      updatedAt: nowStr,
    };
    assets = [matched, ...assets];
    localStorage.setItem(STORAGE_ASSETS_KEY, JSON.stringify(assets));
  }

  const snap: SnapLike = {
    id: `snap-${Date.now()}`,
    assetId: matched.id,
    label: params.label.trim() || `终端快照 ${nowStr.slice(11)}`,
    vendorHint: matched.vendor,
    content: cleanContent,
    lines,
    createdAt: nowStr,
  };
  snaps = [snap, ...snaps].slice(0, 120);
  localStorage.setItem(STORAGE_SNAPSHOTS_KEY, JSON.stringify(snaps));
  return { assetName: matched.name, lines };
}

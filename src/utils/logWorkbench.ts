/**
 * EverEdit + UltraEdit inspired network config & large-log workbench utilities:
 * 1. Multi-vendor network configuration syntax highlighter (Cisco / Huawei / H3C / Ruijie / Juniper / Firewall)
 * 2. Column/sequence & multi-column table batch configuration generator
 * 3. Text cleaning, sorting, deduplication, column extraction & CSV/Markdown table pipeline
 * 4. Indented config-block extractor (extract full `interface ...` blocks matching keywords)
 * 5. Hex byte inspector & multi-encoding live preview (UTF-8 / GBK / UInt16/32 / IPv4 / MAC / control chars)
 */

import { ipv4ToString, parseIpv4 } from './subnet.ts';
import { decodeTextBytes } from './textEncoding.ts';

// ---------------------------------------------------------------------------
// 1. Multi-Vendor Network Config Syntax Highlighter (Wordfile / EverEdit style)
// ---------------------------------------------------------------------------

export type ConfigTokenKind =
  | 'comment'
  | 'section'
  | 'danger'
  | 'keyword'
  | 'iface'
  | 'ip'
  | 'number'
  | 'plain';

export interface ConfigToken {
  kind: ConfigTokenKind;
  text: string;
}

const SECTION_WORDS = new Set([
  'interface', 'vlan', 'acl', 'ospf', 'bgp', 'isis', 'rip', 'router',
  'sysname', 'hostname', 'security-policy', 'nat-policy', 'policy-map',
  'class-map', 'route-policy', 'route-map', 'ip-prefix', 'ip', 'ipv6',
  'aaa', 'user-interface', 'line', 'line-vty', 'vpn-instance', 'vrf',
  'eth-trunk', 'bridge-aggregation', 'port-channel', 'object-group', 'address-set',
]);

const DANGER_WORDS = new Set([
  'shutdown', 'undo', 'no', 'deny', 'reset', 'delete', 'clear', 'reload',
  'reboot', 'drop', 'reject', 'blackhole', 'err-disable', 'down', 'error', 'fail', 'failed',
]);

const KEYWORD_WORDS = new Set([
  'permit', 'description', 'port', 'link-type', 'access', 'trunk', 'hybrid',
  'default', 'allow-pass', 'switchport', 'mode', 'native', 'allowed',
  'address', 'route-static', 'route', 'next-hop', 'gateway', 'peer', 'network',
  'area', 'source', 'destination', 'service', 'action', 'rule', 'mask',
  'snmp-agent', 'community', 'local-user', 'password', 'cipher', 'secret',
  'stelnet', 'ssh', 'telnet', 'protocol', 'inbound', 'outbound', 'vty',
  'authentication-mode', 'authorization', 'logging', 'syslog', 'ntp-service',
  'stp', 'edged-port', 'bpdu-protection', 'dhcp', 'snooping', 'trust',
  'qos', 'car', 'cir', 'pir', 'mtu', 'duplex', 'speed', 'encapsulation',
  'dot1q', 'termination', 'vid', 'up', 'established', 'full', 'ok', 'info', 'warn',
]);

const TOKEN_RE =
  /((?:GigabitEthernet|Ten-GigabitEthernet|XGigabitEthernet|FortyGigabitEthernet|Ethernet|FastEthernet|Eth-Trunk|Bridge-Aggregation|Route-Aggregation|Port-channel|Vlanif|Vlan-interface|LoopBack|Loopback|Tunnel|NULL|GE|XGE|Gi|Fa|Te|Fo|Eth|Po|ae|ge|xe|et)-?\d+(?:\/\d+)*(?:\.\d+)?)|(\b(?:\d{1,3}\.){3}\d{1,3}(?:\/\d{1,2})?\b)|(\b(?:[0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}\b|\b(?:[0-9a-fA-F]{4}-){2}[0-9a-fA-F]{4}\b)|(\b[A-Za-z][A-Za-z0-9_-]*\b)|(\b\d+\b)/g;

export function tokenizeNetworkConfigLine(line: string): ConfigToken[] {
  const trimmed = line.trimStart();
  if (trimmed.startsWith('#') || trimmed.startsWith('!') || trimmed.startsWith('//')) {
    return [{ kind: 'comment', text: line }];
  }

  const tokens: ConfigToken[] = [];
  let lastIdx = 0;
  let isFirstWord = true;
  TOKEN_RE.lastIndex = 0;

  let m: RegExpExecArray | null;
  while ((m = TOKEN_RE.exec(line)) !== null) {
    if (m.index > lastIdx) {
      tokens.push({ kind: 'plain', text: line.slice(lastIdx, m.index) });
    }
    const text = m[0];
    let kind: ConfigTokenKind = 'plain';
    if (m[1]) {
      kind = 'iface';
    } else if (m[2] || m[3]) {
      kind = 'ip';
    } else if (m[4]) {
      const low = text.toLowerCase();
      if (DANGER_WORDS.has(low)) {
        kind = 'danger';
      } else if (isFirstWord && SECTION_WORDS.has(low)) {
        kind = 'section';
      } else if (KEYWORD_WORDS.has(low) || SECTION_WORDS.has(low)) {
        kind = 'keyword';
      }
      isFirstWord = false;
    } else if (m[5]) {
      kind = 'number';
    }
    tokens.push({ kind, text });
    lastIdx = m.index + text.length;
  }

  if (lastIdx < line.length) {
    tokens.push({ kind: 'plain', text: line.slice(lastIdx) });
  }
  return tokens.length > 0 ? tokens : [{ kind: 'plain', text: line }];
}

// ---------------------------------------------------------------------------
// 2. Column / Sequence & Multi-Column Table Batch Config Generator
// ---------------------------------------------------------------------------

export interface SequenceGeneratorRequest {
  mode: 'range' | 'table';
  template: string;
  // Range mode options (UltraEdit Insert Number / EverEdit Insert Sequence)
  start?: number;
  step?: number;
  count?: number;
  padWidth?: number;
  startIp?: string;
  ipStep?: number;
  startVlan?: number;
  vlanStep?: number;
  // Table mode options (Excel / TSV / CSV rows)
  tableInput?: string;
  tableDelimiter?: 'auto' | 'tab' | 'comma' | 'space';
}

export interface SequenceGeneratorResult {
  output: string;
  itemCount: number;
  error?: string;
}

export const SEQUENCE_PRESETS: Array<{
  id: string;
  label: string;
  mode: 'range' | 'table';
  template: string;
  start?: number;
  step?: number;
  count?: number;
  padWidth?: number;
  startIp?: string;
  ipStep?: number;
  startVlan?: number;
  vlanStep?: number;
  tableInput?: string;
}> = [
  {
    id: 'hw-48-access',
    label: '华为/华三 24口接入批配',
    mode: 'range',
    start: 1,
    step: 1,
    count: 24,
    padWidth: 2,
    startVlan: 10,
    vlanStep: 0,
    template:
      'interface GigabitEthernet0/0/{i}\n description ACCESS-PORT-{i0}\n port link-type access\n port default vlan {vlan}\n stp edged-port enable\n undo shutdown\n#',
  },
  {
    id: 'cisco-24-access',
    label: '思科 24口接入批配',
    mode: 'range',
    start: 1,
    step: 1,
    count: 24,
    padWidth: 2,
    startVlan: 20,
    vlanStep: 0,
    template:
      'interface GigabitEthernet1/0/{i}\n description USER-PORT-{i0}\n switchport mode access\n switchport access vlan {vlan}\n spanning-tree portfast\n no shutdown\n!',
  },
  {
    id: 'vlan-svi-batch',
    label: '批量 VLAN + Vlanif 网关',
    mode: 'range',
    start: 1,
    step: 1,
    count: 8,
    padWidth: 2,
    startVlan: 101,
    vlanStep: 1,
    startIp: '10.10.1.1',
    ipStep: 256,
    template:
      'vlan {vlan}\n description DEPT-{i0}\n#\ninterface Vlanif{vlan}\n ip address {ip} 255.255.255.0\n#',
  },
  {
    id: 'table-port-desc',
    label: '表格多列套模板 (Excel粘贴)',
    mode: 'table',
    tableInput: 'GigabitEthernet0/0/1\t核心上联-A\t100\nGigabitEthernet0/0/2\t核心上联-B\t100\nGigabitEthernet0/0/3\t无线AP-01\t200\nGigabitEthernet0/0/4\t监控汇聚\t300',
    template: 'interface {c1}\n description {c2}\n port default vlan {c3}\n#',
  },
];

export function generateSequenceConfig(req: SequenceGeneratorRequest): SequenceGeneratorResult {
  const tpl = req.template ?? '';
  if (!tpl.trim()) return { output: '', itemCount: 0, error: '模板内容不能为空' };

  if (req.mode === 'table') {
    const raw = (req.tableInput ?? '').trim();
    if (!raw) return { output: '', itemCount: 0, error: '请粘贴表格或按列分隔的文本数据' };
    const lines = raw.split(/\r?\n/).map((l) => l.trim()).filter(Boolean);
    const delim = req.tableDelimiter ?? 'auto';
    const blocks: string[] = [];

    lines.forEach((line, idx) => {
      let cols: string[];
      if (delim === 'tab') cols = line.split('\t').map((c) => c.trim());
      else if (delim === 'comma') cols = line.split(',').map((c) => c.trim());
      else if (delim === 'space') cols = line.split(/\s+/);
      else if (line.includes('\t')) cols = line.split('\t').map((c) => c.trim());
      else if (line.includes(',')) cols = line.split(',').map((c) => c.trim());
      else cols = line.split(/\s+/);

      const n = idx + 1;
      const pad = Math.max(1, req.padWidth ?? 2);
      let rendered = tpl
        .replace(/\{line\}/g, line)
        .replace(/\{i0\}/g, String(n).padStart(pad, '0'))
        .replace(/\{i\}/g, String(n))
        .replace(/\{n0\}/g, String(idx));

      rendered = rendered.replace(/\{c(\d+)\}/g, (_all, numStr: string) => {
        const colIdx = Number(numStr) - 1;
        return cols[colIdx] ?? '';
      });
      blocks.push(rendered);
    });

    return { output: blocks.join('\n'), itemCount: blocks.length };
  }

  const start = Number.isFinite(req.start) ? Math.trunc(req.start!) : 1;
  const step = Number.isFinite(req.step) ? Math.trunc(req.step!) : 1;
  const count = Math.min(2000, Math.max(1, Math.trunc(req.count ?? 10)));
  const pad = Math.min(8, Math.max(1, Math.trunc(req.padWidth ?? 2)));
  const startVlan = Number.isFinite(req.startVlan) ? Math.trunc(req.startVlan!) : 100;
  const vlanStep = Number.isFinite(req.vlanStep) ? Math.trunc(req.vlanStep!) : 1;
  const ipStep = Number.isFinite(req.ipStep) ? Math.trunc(req.ipStep!) : 1;

  let baseIpInt: number | null = null;
  if (req.startIp && req.startIp.trim()) {
    baseIpInt = parseIpv4(req.startIp.trim());
    if (baseIpInt === null) {
      return { output: '', itemCount: 0, error: `起始 IPv4 格式无效：${req.startIp}` };
    }
  }

  const blocks: string[] = [];
  for (let idx = 0; idx < count; idx++) {
    const val = start + idx * step;
    const vlan = startVlan + idx * vlanStep;
    const ipStr = baseIpInt !== null ? ipv4ToString((baseIpInt + idx * ipStep) >>> 0) : '';
    const rendered = tpl
      .replace(/\{i0\}/g, String(val).padStart(pad, '0'))
      .replace(/\{i\}/g, String(val))
      .replace(/\{hex\}/g, Math.max(0, val).toString(16).toUpperCase().padStart(2, '0'))
      .replace(/\{vlan\}/g, String(vlan))
      .replace(/\{ip\}/g, ipStr)
      .replace(/\{n0\}/g, String(idx));
    blocks.push(rendered);
  }

  return { output: blocks.join('\n'), itemCount: blocks.length };
}

// ---------------------------------------------------------------------------
// 3. Text Cleaning, Sorting, Dedup & Column-to-CSV/Markdown Pipeline
// ---------------------------------------------------------------------------

export type SortMode = 'none' | 'alpha-asc' | 'alpha-desc' | 'num-asc' | 'num-desc' | 'ip-asc' | 'ip-desc';

export interface TextCleanOptions {
  stripAnsi?: boolean;
  stripPaging?: boolean;
  stripControl?: boolean;
  trimLines?: boolean;
  removeEmpty?: boolean;
  filterMode?: 'none' | 'keep' | 'exclude';
  filterQuery?: string;
  filterRegex?: boolean;
  filterCaseSensitive?: boolean;
  extractCols?: string; // e.g. "1,2,4" (1-based)
  colOutputFormat?: 'space' | 'tab' | 'csv' | 'markdown';
  sortMode?: SortMode;
  dedup?: boolean;
}

export interface TextCleanResult {
  output: string;
  inputLines: number;
  outputLines: number;
  removedEmpty: number;
  removedDedup: number;
  ansiStripped: number;
  error?: string;
}

const ANSI_ESC_RE = /\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\)|[@-Z\\-_])/g;
const PAGING_RE = /^\s*(?:----\s*More\s*----|--More--|<--- More --->)\s*$/i;
const IPV4_IN_LINE_RE = /\b(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})\b/;
const NUM_IN_LINE_RE = /-?\d+(?:\.\d+)?/;

export function runTextCleanPipeline(rawText: string, opts: TextCleanOptions): TextCleanResult {
  if (!rawText) {
    return { output: '', inputLines: 0, outputLines: 0, removedEmpty: 0, removedDedup: 0, ansiStripped: 0 };
  }

  let text = rawText.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
  let ansiStripped = 0;

  if (opts.stripAnsi) {
    text = text.replace(ANSI_ESC_RE, () => {
      ansiStripped += 1;
      return '';
    });
  }
  if (opts.stripControl) {
    text = text.replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/g, '');
  }

  let lines = text.split('\n');
  const inputLines = lines.length;

  if (opts.stripPaging) {
    lines = lines.filter((l) => !PAGING_RE.test(l));
  }
  if (opts.trimLines) {
    lines = lines.map((l) => l.trim());
  }

  let removedEmpty = 0;
  if (opts.removeEmpty) {
    const before = lines.length;
    lines = lines.filter((l) => l.trim().length > 0);
    removedEmpty = before - lines.length;
  }

  // Filter lines (keep or exclude)
  const filterMode = opts.filterMode ?? 'none';
  const query = (opts.filterQuery ?? '').trim();
  if (filterMode !== 'none' && query) {
    const cs = Boolean(opts.filterCaseSensitive);
    let matcher: (line: string) => boolean;
    if (opts.filterRegex) {
      try {
        const re = new RegExp(query, cs ? '' : 'i');
        matcher = (l) => re.test(l);
      } catch (e) {
        return {
          output: '',
          inputLines,
          outputLines: 0,
          removedEmpty,
          removedDedup: 0,
          ansiStripped,
          error: `正则表达式无效：${e instanceof Error ? e.message : String(e)}`,
        };
      }
    } else {
      const terms = query
        .split('|')
        .map((s) => (cs ? s.trim() : s.trim().toLowerCase()))
        .filter(Boolean);
      matcher = (l) => {
        const hay = cs ? l : l.toLowerCase();
        return terms.some((t) => hay.includes(t));
      };
    }
    lines = lines.filter((l) => (filterMode === 'keep' ? matcher(l) : !matcher(l)));
  }

  // Column extraction (display arp / display mac-address / display interface brief -> CSV/Markdown)
  const colSpec = (opts.extractCols ?? '').trim();
  let colRows: string[][] | null = null;
  if (colSpec) {
    const indices = colSpec
      .split(/[,\s]+/)
      .map((s) => Number(s.trim()))
      .filter((n) => Number.isInteger(n) && n >= 1)
      .map((n) => n - 1);
    if (indices.length > 0) {
      colRows = lines.map((l) => {
        const parts = l.trim().split(/\s+/);
        return indices.map((i) => parts[i] ?? '');
      });
      const fmt = opts.colOutputFormat ?? 'csv';
      if (fmt === 'csv') {
        lines = colRows.map((row) =>
          row.map((cell) => (/[",\n]/.test(cell) ? `"${cell.replace(/"/g, '""')}"` : cell)).join(','),
        );
      } else if (fmt === 'tab') {
        lines = colRows.map((row) => row.join('\t'));
      } else if (fmt === 'space') {
        lines = colRows.map((row) => row.join(' '));
      } else if (fmt === 'markdown') {
        lines = colRows.map((row) => `| ${row.join(' | ')} |`);
      }
    }
  }

  // Dedup
  let removedDedup = 0;
  if (opts.dedup) {
    const seen = new Set<string>();
    const unique: string[] = [];
    for (const l of lines) {
      if (seen.has(l)) {
        removedDedup += 1;
      } else {
        seen.add(l);
        unique.push(l);
      }
    }
    lines = unique;
  }

  // Sort (UE-style alpha / numeric / IP numeric sort)
  const sortMode = opts.sortMode ?? 'none';
  if (sortMode !== 'none') {
    const dir = sortMode.endsWith('-desc') ? -1 : 1;
    lines = [...lines].sort((a, b) => {
      if (sortMode.startsWith('alpha')) {
        return a.localeCompare(b) * dir;
      }
      if (sortMode.startsWith('ip')) {
        const ma = IPV4_IN_LINE_RE.exec(a);
        const mb = IPV4_IN_LINE_RE.exec(b);
        const ia = ma ? parseIpv4(ma[1]) : null;
        const ib = mb ? parseIpv4(mb[1]) : null;
        if (ia !== null && ib !== null && ia !== ib) return (ia - ib) * dir;
        if (ia !== null && ib === null) return -1;
        if (ia === null && ib !== null) return 1;
        return a.localeCompare(b) * dir;
      }
      const na = NUM_IN_LINE_RE.exec(a);
      const nb = NUM_IN_LINE_RE.exec(b);
      const va = na ? Number(na[0]) : Number.NaN;
      const vb = nb ? Number(nb[0]) : Number.NaN;
      if (!Number.isNaN(va) && !Number.isNaN(vb) && va !== vb) return (va - vb) * dir;
      return a.localeCompare(b) * dir;
    });
  }

  // Insert Markdown table separator after header row if markdown output selected
  if (colRows && opts.colOutputFormat === 'markdown' && lines.length >= 1) {
    const colCount = colRows[0]?.length ?? 1;
    const sep = `| ${Array(colCount).fill('---').join(' | ')} |`;
    lines = [lines[0], sep, ...lines.slice(1)];
  }

  return {
    output: lines.join('\n'),
    inputLines,
    outputLines: lines.length,
    removedEmpty,
    removedDedup,
    ansiStripped,
  };
}

// ---------------------------------------------------------------------------
// 4. Indented Network Config Block Extractor (e.g. extract all `interface` blocks)
// ---------------------------------------------------------------------------

export interface ExtractedConfigBlock {
  startLine: number;
  endLine: number;
  header: string;
  content: string;
}

export function extractConfigBlocks(
  rawText: string,
  query: string,
  caseSensitive = false,
): ExtractedConfigBlock[] {
  const q = query.trim();
  if (!rawText.trim() || !q) return [];
  const terms = q
    .split('|')
    .map((s) => (caseSensitive ? s.trim() : s.trim().toLowerCase()))
    .filter(Boolean);
  if (terms.length === 0) return [];

  const lines = rawText.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
  const blocks: ExtractedConfigBlock[] = [];

  let curStart = -1;
  let curLines: string[] = [];

  const flush = (endLine: number) => {
    if (curLines.length === 0 || curStart < 1) return;
    const joined = curLines.join('\n');
    const hay = caseSensitive ? joined : joined.toLowerCase();
    if (terms.some((t) => hay.includes(t))) {
      blocks.push({
        startLine: curStart,
        endLine,
        header: curLines[0].trim(),
        content: joined,
      });
    }
    curStart = -1;
    curLines = [];
  };

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const trimmed = line.trim();
    const isDelimiter = trimmed === '#' || trimmed === '!' || trimmed === '';
    const isIndented = /^\s+/.test(line) && !isDelimiter;

    if (isDelimiter) {
      flush(i);
      continue;
    }

    if (!isIndented) {
      flush(i);
      curStart = i + 1;
      curLines = [line];
    } else if (curStart !== -1) {
      curLines.push(line);
    } else {
      curStart = i + 1;
      curLines = [line];
    }
  }
  flush(lines.length);

  return blocks;
}

// ---------------------------------------------------------------------------
// 5. Hex Inspector & Real-Time Multi-Encoding Preview (UltraEdit 2026 style)
// ---------------------------------------------------------------------------

export interface HexControlAudit {
  totalBytes: number;
  nulCount: number;
  crCount: number;
  lfCount: number;
  escCount: number;
  otherControlCount: number;
  nonAsciiCount: number;
}

export interface HexEncodingPreview {
  offset: number;
  length: number;
  hexSpaced: string;
  utf8: string;
  gbk: string;
  ascii: string;
  utf8Valid: boolean;
  gbkValid: boolean;
  detectedEncoding: 'ascii' | 'utf-8' | 'gb18030' | 'binary';
  uint8: number | null;
  int8: number | null;
  uint16BE: number | null;
  uint16LE: number | null;
  uint32BE: number | null;
  uint32LE: number | null;
  ipv4: string | null;
  mac: string | null;
}

/**
 * Zero-dependency wildcard matcher mirroring Rust `log_reader::wildcard_match`.
 * Supports `*` (0+ chars), `?` (1 char), `^` (line start), `$` (line end).
 */
export function wildcardMatchLine(pattern: string, text: string): boolean {
  let raw = pattern;
  let anchorStart = false;
  let anchorEnd = false;
  if (raw.startsWith('^')) {
    anchorStart = true;
    raw = raw.slice(1);
  }
  if (raw.endsWith('$')) {
    anchorEnd = true;
    raw = raw.slice(0, -1);
  }
  const pat: string[] = [];
  if (!anchorStart) pat.push('*');
  for (const ch of raw) {
    if (ch === '*' && pat[pat.length - 1] === '*') continue;
    pat.push(ch);
  }
  if (!anchorEnd && pat[pat.length - 1] !== '*') pat.push('*');

  const txt = Array.from(text);
  let pi = 0;
  let ti = 0;
  let starPi = -1;
  let starTi = 0;

  while (ti < txt.length) {
    if (pi < pat.length && (pat[pi] === '?' || pat[pi] === txt[ti])) {
      pi++;
      ti++;
    } else if (pi < pat.length && pat[pi] === '*') {
      starPi = pi;
      starTi = ti;
      pi++;
    } else if (starPi !== -1) {
      pi = starPi + 1;
      starTi++;
      ti = starTi;
    } else {
      return false;
    }
  }
  while (pi < pat.length && pat[pi] === '*') pi++;
  return pi === pat.length;
}

export function auditControlBytes(bytes: Uint8Array): HexControlAudit {
  let nulCount = 0;
  let crCount = 0;
  let lfCount = 0;
  let escCount = 0;
  let otherControlCount = 0;
  let nonAsciiCount = 0;

  for (let i = 0; i < bytes.length; i++) {
    const b = bytes[i];
    if (b === 0x00) nulCount++;
    else if (b === 0x0d) crCount++;
    else if (b === 0x0a) lfCount++;
    else if (b === 0x1b) escCount++;
    else if ((b < 0x20 && b !== 0x09) || b === 0x7f) otherControlCount++;
    else if (b >= 0x80) nonAsciiCount++;
  }

  return {
    totalBytes: bytes.length,
    nulCount,
    crCount,
    lfCount,
    escCount,
    otherControlCount,
    nonAsciiCount,
  };
}

export function inspectHexSelection(
  bytes: Uint8Array,
  startOffset: number,
  selectionLen: number,
): HexEncodingPreview {
  const start = Math.max(0, Math.min(bytes.length, Math.trunc(startOffset)));
  const len = Math.max(0, Math.min(bytes.length - start, Math.trunc(selectionLen)));
  const slice = bytes.subarray(start, start + len);

  const hexSpaced = Array.from(slice)
    .map((b) => b.toString(16).padStart(2, '0').toUpperCase())
    .join(' ');
  const utf8 = slice.length > 0 ? decodeTextBytes(slice, { forcedCharset: 'utf-8' }).text : '';
  const gbk = slice.length > 0 ? decodeTextBytes(slice, { forcedCharset: 'gb18030' }).text : '';
  const ascii = Array.from(slice)
    .map((b) => (b >= 32 && b <= 126 ? String.fromCharCode(b) : '.'))
    .join('');

  let hasNonAscii = false;
  let hasNul = false;
  for (let i = 0; i < slice.length; i++) {
    if (slice[i] >= 0x80) hasNonAscii = true;
    if (slice[i] === 0x00) hasNul = true;
  }

  let utf8Valid = true;
  if (slice.length > 0) {
    try {
      new TextDecoder('utf-8', { fatal: true }).decode(slice);
    } catch {
      utf8Valid = false;
    }
  }

  let gbkValid = true;
  if (slice.length > 0) {
    try {
      new TextDecoder('gb18030', { fatal: true }).decode(slice);
    } catch {
      gbkValid = false;
    }
  }

  const detectedEncoding: 'ascii' | 'utf-8' | 'gb18030' | 'binary' = hasNul
    ? 'binary'
    : !hasNonAscii
      ? 'ascii'
      : utf8Valid
        ? 'utf-8'
        : gbkValid
          ? 'gb18030'
          : 'binary';

  const view = new DataView(slice.buffer, slice.byteOffset, slice.byteLength);
  const uint8 = slice.length >= 1 ? view.getUint8(0) : null;
  const int8 = slice.length >= 1 ? view.getInt8(0) : null;
  const uint16BE = slice.length >= 2 ? view.getUint16(0, false) : null;
  const uint16LE = slice.length >= 2 ? view.getUint16(0, true) : null;
  const uint32BE = slice.length >= 4 ? view.getUint32(0, false) : null;
  const uint32LE = slice.length >= 4 ? view.getUint32(0, true) : null;
  const ipv4 =
    slice.length >= 4 ? `${slice[0]}.${slice[1]}.${slice[2]}.${slice[3]}` : null;
  const mac =
    slice.length >= 6
      ? Array.from(slice.subarray(0, 6))
          .map((b) => b.toString(16).padStart(2, '0').toUpperCase())
          .join(':')
      : null;

  return {
    offset: start,
    length: slice.length,
    hexSpaced,
    utf8,
    gbk,
    ascii,
    utf8Valid,
    gbkValid,
    detectedEncoding,
    uint8,
    int8,
    uint16BE,
    uint16LE,
    uint32BE,
    uint32LE,
    ipv4,
    mac,
  };
}

export function hexStringToBytes(rawHex: string): Uint8Array {
  const clean = rawHex.replace(/[^0-9a-fA-F]/g, '');
  const len = Math.floor(clean.length / 2);
  const out = new Uint8Array(len);
  for (let i = 0; i < len; i++) {
    out[i] = Number.parseInt(clean.slice(i * 2, i * 2 + 2), 16);
  }
  return out;
}

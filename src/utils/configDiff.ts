/**
 * Pure-offline network-config Diff engine for NetPulse Web (synced with Dart ConfigDiffEngine):
 * block-aware large-file LCS, side-by-side pairing, inline token diff, parent block headers,
 * dynamic noise filters, heuristic vendor patch/rollback drafts, and HTML/Markdown/Unified export.
 */

export interface ConfigDiffOptions {
  ignoreBlank?: boolean;
  ignoreComments?: boolean;
  ignoreSeparators?: boolean;
  ignoreDynamicHeaders?: boolean;
  ignoreExtraWhitespace?: boolean;
  ignoreCase?: boolean;
  ignoreSecrets?: boolean;
  trimTrailing?: boolean;
  customIgnorePattern?: string;
}

export type DiffRowKind = 'equal' | 'added' | 'removed' | 'modified';

export interface DiffSpan {
  text: string;
  changed: boolean;
}

export interface DiffRow {
  kind: DiffRowKind;
  leftLine?: number;
  rightLine?: number;
  leftText?: string;
  rightText?: string;
  leftSpans: DiffSpan[];
  rightSpans: DiffSpan[];
  blockHeader?: string;
}

export interface DiffBlockSummary {
  header: string;
  firstRowIndex: number;
  added: number;
  removed: number;
  modified: number;
}

export interface ConfigDiffResult {
  rows: DiffRow[];
  blocks: DiffBlockSummary[];
  changeRowIndices: number[];
  added: number;
  removed: number;
  modified: number;
  unchanged: number;
  regexError?: string;
  usedBlockAlignment: boolean;
}

export type VisibleDiffItem =
  | { type: 'row'; row: DiffRow; rowIndex: number }
  | { type: 'header'; header: string }
  | { type: 'fold'; foldId: number; hiddenCount: number; startRow: number; endRow: number };

interface PrepLine {
  no: number;
  raw: string;
  key: string;
  indent: number;
  isTopHeader: boolean;
  blockHeader?: string;
}

interface RawOp {
  kind: 'eq' | 'del' | 'add';
  left?: PrepLine;
  right?: PrepLine;
}

const SEPARATOR_RE = /^[#!=\-*~_\s]+$/;
const DYNAMIC_RE =
  /^(?:[!#]\s*)?(?:last configuration change|nvram config last updated|last updated|time:|current configuration\s*:|command:|!version|version\s+\d|building configuration|software,\s*version|clock datetime|configuration last changed|##\s*last commit)/i;
const SECRET_RE =
  /\b(?:cipher|secret|password|pre-shared-key|authentication-key|snmp-server\s+community|snmp-agent\s+community|encrypted-password|key-string)\b/i;
const BLOCK_CLOSE_RE = /^(?:quit|exit|end|return|\}|!|#)$/i;
const DP_LIMIT = 1_500_000;

function leadingIndent(s: string): number {
  let i = 0;
  while (i < s.length && (s.charCodeAt(i) === 32 || s.charCodeAt(i) === 9)) i++;
  return i;
}

function isComment(t: string): boolean {
  return t.startsWith('!') || t.startsWith('#') || t.startsWith('//') || t.startsWith('--');
}

function prepare(src: string, opts: ConfigDiffOptions, customRe?: RegExp): PrepLine[] {
  const clean = src.charCodeAt(0) === 0xfeff ? src.slice(1) : src;
  const rawLines = clean.replace(/\r\n?/g, '\n').split('\n');
  const out: PrepLine[] = [];
  let currentBlock: string | undefined;
  for (let i = 0; i < rawLines.length; i++) {
    const raw = rawLines[i];
    const trimmed = raw.trim();
    const indent = leadingIndent(raw);
    const comment = isComment(trimmed);
    const sep = trimmed.length > 0 && SEPARATOR_RE.test(trimmed);
    const close = trimmed.length > 0 && BLOCK_CLOSE_RE.test(trimmed);

    let isTopHeader = false;
    if (trimmed.length > 0 && indent === 0) {
      if (close || sep || comment) {
        if (close || sep) currentBlock = undefined;
      } else {
        let hasChild = trimmed.endsWith('{');
        if (!hasChild && i + 1 < rawLines.length) {
          const next = rawLines[i + 1];
          const nt = next.trim();
          if (nt.length > 0 && leadingIndent(next) > 0 && !SEPARATOR_RE.test(nt)) hasChild = true;
        }
        if (hasChild) {
          currentBlock = trimmed;
          isTopHeader = true;
        } else {
          currentBlock = undefined;
        }
      }
    }

    if (opts.ignoreBlank && !trimmed) continue;
    if (opts.ignoreComments && comment) continue;
    if (opts.ignoreSeparators && sep) continue;
    if (opts.ignoreDynamicHeaders && DYNAMIC_RE.test(trimmed)) continue;
    if (opts.ignoreSecrets && SECRET_RE.test(raw)) continue;
    if (customRe && customRe.test(raw)) continue;

    let key = opts.trimTrailing !== false ? raw.trimEnd() : raw;
    if (opts.ignoreExtraWhitespace) key = key.trim().replace(/\s+/g, ' ');
    if (opts.ignoreCase) key = key.toLowerCase();
    out.push({
      no: i + 1,
      raw,
      key,
      indent,
      isTopHeader,
      blockHeader: isTopHeader ? trimmed : currentBlock,
    });
  }
  return out;
}

function appendFlatLcs(a: PrepLine[], ao: number, am: number, b: PrepLine[], bo: number, bn: number, out: RawOp[]) {
  const stride = bn + 1;
  const dp = new Int32Array((am + 1) * stride);
  for (let i = am - 1; i >= 0; i--) {
    const ak = a[ao + i].key;
    const row = i * stride;
    const next = row + stride;
    for (let j = bn - 1; j >= 0; j--) {
      if (ak === b[bo + j].key) {
        dp[row + j] = dp[next + j + 1] + 1;
      } else {
        const d = dp[next + j];
        const r = dp[row + j + 1];
        dp[row + j] = d >= r ? d : r;
      }
    }
  }
  let i = 0;
  let j = 0;
  while (i < am && j < bn) {
    if (a[ao + i].key === b[bo + j].key) {
      out.push({ kind: 'eq', left: a[ao + i], right: b[bo + j] });
      i++;
      j++;
    } else if (dp[(i + 1) * stride + j] >= dp[i * stride + j + 1]) {
      out.push({ kind: 'del', left: a[ao + i++] });
    } else {
      out.push({ kind: 'add', right: b[bo + j++] });
    }
  }
  while (i < am) out.push({ kind: 'del', left: a[ao + i++] });
  while (j < bn) out.push({ kind: 'add', right: b[bo + j++] });
}

function appendPatienceLite(a: PrepLine[], b: PrepLine[], out: RawOp[]) {
  const posA = new Map<string, number>();
  a.forEach((l, i) => posA.set(l.key, posA.has(l.key) ? -1 : i));
  const posB = new Map<string, number>();
  b.forEach((l, j) => posB.set(l.key, posB.has(l.key) ? -1 : j));
  let ai = 0;
  let bi = 0;
  let lastJ = -1;
  for (let i = 0; i < a.length; i++) {
    const k = a[i].key;
    if (posA.get(k) === i) {
      const jb = posB.get(k) ?? -1;
      if (jb > lastJ) {
        lastJ = jb;
        for (let x = ai; x < i; x++) out.push({ kind: 'del', left: a[x] });
        for (let y = bi; y < jb; y++) out.push({ kind: 'add', right: b[y] });
        out.push({ kind: 'eq', left: a[i], right: b[jb] });
        ai = i + 1;
        bi = jb + 1;
      }
    }
  }
  for (let x = ai; x < a.length; x++) out.push({ kind: 'del', left: a[x] });
  for (let y = bi; y < b.length; y++) out.push({ kind: 'add', right: b[y] });
}

function splitBlocks(src: PrepLine[]): Array<{ headerKey: string; lines: PrepLine[] }> {
  const blocks: Array<{ headerKey: string; lines: PrepLine[] }> = [];
  let cur: PrepLine[] = [];
  let curKey = '';
  for (const line of src) {
    if (line.indent === 0 && (line.isTopHeader || cur.length >= 64) && cur.length > 0) {
      blocks.push({ headerKey: curKey, lines: cur });
      cur = [];
    }
    if (cur.length === 0) curKey = line.isTopHeader ? line.key : line.blockHeader ? `hdr_${line.blockHeader}` : `__chunk_${line.key}`;
    cur.push(line);
  }
  if (cur.length > 0) blocks.push({ headerKey: curKey, lines: cur });
  return blocks;
}

function diffSlice(a: PrepLine[], b: PrepLine[], onBlock?: () => void): RawOp[] {
  const m = a.length;
  const n = b.length;
  let p = 0;
  while (p < m && p < n && a[p].key === b[p].key) p++;
  let s = 0;
  while (s < m - p && s < n - p && a[m - 1 - s].key === b[n - 1 - s].key) s++;

  const out: RawOp[] = [];
  for (let i = 0; i < p; i++) out.push({ kind: 'eq', left: a[i], right: b[i] });

  const am = m - p - s;
  const bn = n - p - s;
  if (am === 0) {
    for (let j = 0; j < bn; j++) out.push({ kind: 'add', right: b[p + j] });
  } else if (bn === 0) {
    for (let i = 0; i < am; i++) out.push({ kind: 'del', left: a[p + i] });
  } else if (am * bn <= DP_LIMIT) {
    appendFlatLcs(a, p, am, b, p, bn, out);
  } else {
    onBlock?.();
    const sa = a.slice(p, p + am);
    const sb = b.slice(p, p + bn);
    const ba = splitBlocks(sa);
    const bb = splitBlocks(sb);
    if (ba.length * bb.length > DP_LIMIT || (ba.length <= 1 && bb.length <= 1)) {
      appendPatienceLite(sa, sb, out);
    } else {
      const bm = ba.length;
      const bn2 = bb.length;
      const stride = bn2 + 1;
      const dp = new Int32Array((bm + 1) * stride);
      for (let i = bm - 1; i >= 0; i--) {
        for (let j = bn2 - 1; j >= 0; j--) {
          dp[i * stride + j] =
            ba[i].headerKey === bb[j].headerKey
              ? dp[(i + 1) * stride + j + 1] + 1
              : Math.max(dp[(i + 1) * stride + j], dp[i * stride + j + 1]);
        }
      }
      let i = 0;
      let j = 0;
      while (i < bm && j < bn2) {
        if (ba[i].headerKey === bb[j].headerKey) {
          const la = ba[i].lines;
          const lb = bb[j].lines;
          if (la.length * lb.length <= DP_LIMIT) out.push(...diffSlice(la, lb));
          else appendPatienceLite(la, lb, out);
          i++;
          j++;
        } else if (dp[(i + 1) * stride + j] >= dp[i * stride + j + 1]) {
          ba[i++].lines.forEach((l) => out.push({ kind: 'del', left: l }));
        } else {
          bb[j++].lines.forEach((l) => out.push({ kind: 'add', right: l }));
        }
      }
      while (i < bm) ba[i++].lines.forEach((l) => out.push({ kind: 'del', left: l }));
      while (j < bn2) bb[j++].lines.forEach((l) => out.push({ kind: 'add', right: l }));
    }
  }

  for (let i = 0; i < s; i++) out.push({ kind: 'eq', left: a[m - s + i], right: b[n - s + i] });
  return out;
}

function similarity(a: string, b: string): number {
  const ta = a.trim().split(/\s+/).filter(Boolean);
  const tb = b.trim().split(/\s+/).filter(Boolean);
  if (!ta.length || !tb.length) return 0;
  const setA = new Set(ta);
  const inter = tb.filter((t) => setA.has(t)).length;
  return (2 * inter) / (ta.length + tb.length);
}

function mergeSpans(raw: DiffSpan[]): DiffSpan[] {
  const out: DiffSpan[] = [];
  for (const sp of raw) {
    const prev = out[out.length - 1];
    if (prev && prev.changed === sp.changed) prev.text += sp.text;
    else out.push({ ...sp });
  }
  return out;
}

export function diffInlineTokens(left: string, right: string): { left: DiffSpan[]; right: DiffSpan[] } {
  const lt = left.match(/\s+|[A-Za-z0-9_./:-]+|./gu) ?? [];
  const rt = right.match(/\s+|[A-Za-z0-9_./:-]+|./gu) ?? [];
  const m = lt.length;
  const n = rt.length;
  if (m * n > 4000) {
    let p = 0;
    while (p < m && p < n && lt[p] === rt[p]) p++;
    let s = 0;
    while (s < m - p && s < n - p && lt[m - 1 - s] === rt[n - 1 - s]) s++;
    return {
      left: [
        ...(p > 0 ? [{ text: lt.slice(0, p).join(''), changed: false }] : []),
        ...(m - p - s > 0 ? [{ text: lt.slice(p, m - s).join(''), changed: true }] : []),
        ...(s > 0 ? [{ text: lt.slice(m - s).join(''), changed: false }] : []),
      ],
      right: [
        ...(p > 0 ? [{ text: rt.slice(0, p).join(''), changed: false }] : []),
        ...(n - p - s > 0 ? [{ text: rt.slice(p, n - s).join(''), changed: true }] : []),
        ...(s > 0 ? [{ text: rt.slice(n - s).join(''), changed: false }] : []),
      ],
    };
  }
  const stride = n + 1;
  const dp = new Int32Array((m + 1) * stride);
  for (let i = m - 1; i >= 0; i--) {
    for (let j = n - 1; j >= 0; j--) {
      dp[i * stride + j] =
        lt[i] === rt[j]
          ? dp[(i + 1) * stride + j + 1] + 1
          : Math.max(dp[(i + 1) * stride + j], dp[i * stride + j + 1]);
    }
  }
  const ls: DiffSpan[] = [];
  const rs: DiffSpan[] = [];
  let i = 0;
  let j = 0;
  while (i < m && j < n) {
    if (lt[i] === rt[j]) {
      ls.push({ text: lt[i], changed: false });
      rs.push({ text: rt[j], changed: false });
      i++;
      j++;
    } else if (dp[(i + 1) * stride + j] >= dp[i * stride + j + 1]) {
      ls.push({ text: lt[i++], changed: true });
    } else {
      rs.push({ text: rt[j++], changed: true });
    }
  }
  while (i < m) ls.push({ text: lt[i++], changed: true });
  while (j < n) rs.push({ text: rt[j++], changed: true });
  return { left: mergeSpans(ls), right: mergeSpans(rs) };
}

export function computeConfigDiff(before: string, after: string, opts: ConfigDiffOptions = {}): ConfigDiffResult {
  let customRe: RegExp | undefined;
  let regexError: string | undefined;
  if (opts.customIgnorePattern?.trim()) {
    try {
      customRe = new RegExp(opts.customIgnorePattern.trim());
    } catch (e) {
      regexError = `忽略正则无效：${(e as Error).message}`;
    }
  }
  const a = prepare(before, opts, customRe);
  const b = prepare(after, opts, customRe);
  let usedBlockAlignment = false;
  const ops = diffSlice(a, b, () => { usedBlockAlignment = true; });

  const rows: DiffRow[] = [];
  let i = 0;
  while (i < ops.length) {
    const op = ops[i];
    if (op.kind === 'eq') {
      rows.push({
        kind: 'equal',
        leftLine: op.left!.no,
        rightLine: op.right!.no,
        leftText: op.left!.raw,
        rightText: op.right!.raw,
        leftSpans: [],
        rightSpans: [],
        blockHeader: op.right!.blockHeader ?? op.left!.blockHeader,
      });
      i++;
      continue;
    }
    const dels: PrepLine[] = [];
    const adds: PrepLine[] = [];
    while (i < ops.length && ops[i].kind !== 'eq') {
      if (ops[i].kind === 'del') dels.push(ops[i].left!);
      else adds.push(ops[i].right!);
      i++;
    }
    const pairCount = Math.min(dels.length, adds.length);
    for (let k = 0; k < pairCount; k++) {
      const l = dels[k];
      const r = adds[k];
      if ((dels.length === 1 && adds.length === 1) || similarity(l.raw, r.raw) >= 0.35) {
        const sp = diffInlineTokens(l.raw, r.raw);
        rows.push({
          kind: 'modified',
          leftLine: l.no,
          rightLine: r.no,
          leftText: l.raw,
          rightText: r.raw,
          leftSpans: sp.left,
          rightSpans: sp.right,
          blockHeader: r.blockHeader ?? l.blockHeader,
        });
      } else {
        rows.push({ kind: 'removed', leftLine: l.no, leftText: l.raw, leftSpans: [], rightSpans: [], blockHeader: l.blockHeader });
        rows.push({ kind: 'added', rightLine: r.no, rightText: r.raw, leftSpans: [], rightSpans: [], blockHeader: r.blockHeader });
      }
    }
    for (let k = pairCount; k < dels.length; k++) {
      const l = dels[k];
      rows.push({ kind: 'removed', leftLine: l.no, leftText: l.raw, leftSpans: [], rightSpans: [], blockHeader: l.blockHeader });
    }
    for (let k = pairCount; k < adds.length; k++) {
      const r = adds[k];
      rows.push({ kind: 'added', rightLine: r.no, rightText: r.raw, leftSpans: [], rightSpans: [], blockHeader: r.blockHeader });
    }
  }

  let added = 0;
  let removed = 0;
  let modified = 0;
  let unchanged = 0;
  const changeRowIndices: number[] = [];
  const blockMap = new Map<string, DiffBlockSummary>();

  rows.forEach((r, idx) => {
    if (r.kind === 'equal') { unchanged++; return; }
    changeRowIndices.push(idx);
    if (r.kind === 'added') added++;
    else if (r.kind === 'removed') removed++;
    else modified++;
    const hdr = r.blockHeader ?? '全局 / 顶级配置';
    const cur = blockMap.get(hdr) ?? { header: hdr, firstRowIndex: idx, added: 0, removed: 0, modified: 0 };
    if (r.kind === 'added') cur.added++;
    else if (r.kind === 'removed') cur.removed++;
    else cur.modified++;
    blockMap.set(hdr, cur);
  });

  return {
    rows,
    blocks: Array.from(blockMap.values()),
    changeRowIndices,
    added,
    removed,
    modified,
    unchanged,
    regexError,
    usedBlockAlignment,
  };
}

export function buildVisibleDiffItems(
  rows: DiffRow[],
  opts: { onlyChanges: boolean; foldContext: boolean; contextLines?: number; expandedFoldIds?: Set<number> },
): VisibleDiffItem[] {
  if (!rows.length) return [];
  const ctx = opts.contextLines ?? 3;
  const expanded = opts.expandedFoldIds ?? new Set<number>();
  const keep = new Array<boolean>(rows.length).fill(!opts.onlyChanges && !opts.foldContext);
  if (opts.onlyChanges) {
    rows.forEach((r, i) => { if (r.kind !== 'equal') keep[i] = true; });
  } else if (opts.foldContext) {
    rows.forEach((r, i) => {
      if (r.kind === 'equal') return;
      for (let k = Math.max(0, i - ctx); k <= Math.min(rows.length - 1, i + ctx); k++) keep[k] = true;
    });
  }
  const out: VisibleDiffItem[] = [];
  let lastHdr: string | undefined;
  let i = 0;
  while (i < rows.length) {
    if (!keep[i]) {
      const start = i;
      while (i < rows.length && !keep[i]) i++;
      const count = i - start;
      if (opts.onlyChanges) { lastHdr = undefined; continue; }
      if (expanded.has(start) || count <= 2) {
        for (let k = start; k < i; k++) {
          const r = rows[k];
          const txt = (r.rightText ?? r.leftText ?? '').trim();
          if (r.blockHeader && txt === r.blockHeader) lastHdr = r.blockHeader;
          out.push({ type: 'row', row: r, rowIndex: k });
        }
      } else {
        out.push({ type: 'fold', foldId: start, hiddenCount: count, startRow: start, endRow: i - 1 });
        lastHdr = undefined;
      }
      continue;
    }
    const r = rows[i];
    const txt = (r.rightText ?? r.leftText ?? '').trim();
    if ((opts.onlyChanges || opts.foldContext) && r.blockHeader && r.blockHeader !== txt && lastHdr !== r.blockHeader) {
      out.push({ type: 'header', header: r.blockHeader });
      lastHdr = r.blockHeader;
    } else if (r.blockHeader && txt === r.blockHeader) {
      lastHdr = r.blockHeader;
    } else if (!r.blockHeader) {
      lastHdr = undefined;
    }
    out.push({ type: 'row', row: r, rowIndex: i });
    i++;
  }
  return out;
}

export function generatePatchAndRollback(
  res: ConfigDiffResult,
  vendor: 'huawei' | 'h3c' | 'cisco' | 'ruijie' | 'juniper' = 'huawei',
): { patch: string; rollback: string } {
  const neg = vendor === 'huawei' || vendor === 'h3c' ? 'undo' : vendor === 'juniper' ? 'delete' : 'no';
  const close = vendor === 'huawei' || vendor === 'h3c' ? 'quit' : vendor === 'juniper' ? '' : '!';
  const comment = vendor === 'huawei' || vendor === 'h3c' || vendor === 'juniper' ? '#' : '!';
  const negate = (t: string) => {
    if (vendor === 'juniper') {
      if (t.startsWith('set ')) return `delete ${t.slice(4)}`;
      if (t.startsWith('delete ')) return `set ${t.slice(7)}`;
      return `delete ${t}`;
    }
    return t.toLowerCase().startsWith(`${neg} `) ? t.slice(neg.length + 1).trim() : `${neg} ${t}`;
  };
  const build = (title: string, reverse: boolean) => {
    const lines = [
      `${comment} ================================================================`,
      `${comment} ${title} (${vendor})`,
      `${comment} [警告] 启发式草稿：下发前必须人工复核语法与依赖顺序，切勿盲目粘贴执行！`,
      `${comment} ================================================================`,
    ];
    let openBlock: string | undefined;
    const enter = (hdr: string | undefined, indented: boolean) => {
      const target = indented && hdr && hdr !== '全局 / 顶级配置' ? hdr : undefined;
      if (openBlock === target) return;
      if (openBlock && close) lines.push(close);
      if (target) lines.push(target);
      openBlock = target;
    };
    for (const r of res.rows) {
      if (r.kind === 'equal') continue;
      const indented = leadingIndent(r.rightText ?? r.leftText ?? '') > 0;
      const lt = r.leftText?.trim() ?? '';
      const rt = r.rightText?.trim() ?? '';
      if (!lt && !rt) continue;
      if (r.kind === 'modified') {
        enter(r.blockHeader, indented);
        const target = reverse ? lt : rt;
        const old = reverse ? rt : lt;
        lines.push(`${indented ? ' ' : ''}${target}  ${comment} 替换: ${old}`);
      } else if ((!reverse && r.kind === 'added') || (reverse && r.kind === 'removed')) {
        const line = reverse ? lt : rt;
        if (line) { enter(r.blockHeader, indented); lines.push(`${indented ? ' ' : ''}${line}`); }
      } else {
        const line = reverse ? rt : lt;
        if (line && !BLOCK_CLOSE_RE.test(line)) { enter(r.blockHeader, indented); lines.push(`${indented ? ' ' : ''}${negate(line)}`); }
      }
    }
    if (openBlock && close) lines.push(close);
    if (!res.changeRowIndices.length) lines.push(`${comment} 无配置差异。`);
    return lines.join('\n');
  };
  return {
    patch: build('增量下发草案 (Before -> After)', false),
    rollback: build('回滚恢复草案 (After -> Before)', true),
  };
}

export function formatUnifiedRows(rows: DiffRow[], beforeName = 'before.cfg', afterName = 'after.cfg'): string {
  const out = [`--- ${beforeName}`, `+++ ${afterName}`];
  for (const r of rows) {
    if (r.kind === 'equal') out.push(` ${r.rightText ?? r.leftText ?? ''}`);
    else if (r.kind === 'removed') out.push(`-${r.leftText ?? ''}`);
    else if (r.kind === 'added') out.push(`+${r.rightText ?? ''}`);
    else { out.push(`-${r.leftText ?? ''}`); out.push(`+${r.rightText ?? ''}`); }
  }
  return out.join('\n');
}

function escHtml(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}

export function formatHtmlReport(res: ConfigDiffResult, beforeName = 'before.cfg', afterName = 'after.cfg', foldContext = true): string {
  const vis = buildVisibleDiffItems(res.rows, { onlyChanges: false, foldContext });
  const toc = res.blocks
    .map((b) => `<a class="pill" href="#r${b.firstRowIndex}">${escHtml(b.header)} (+${b.added}/-${b.removed}/~${b.modified})</a>`)
    .join(' ');
  const renderSpans = (text: string | undefined, spans: DiffSpan[], cls: string) =>
    text == null ? '' : spans.length ? spans.map((sp) => (sp.changed ? `<mark class="${cls}">${escHtml(sp.text)}</mark>` : escHtml(sp.text))).join('') : escHtml(text);
  const body = vis.map((item) => {
    if (item.type === 'fold') return `<tr class="fold"><td colspan="4">⋯ 省略 ${item.hiddenCount} 行相同上下文 ⋯</td></tr>`;
    if (item.type === 'header') return `<tr class="hdr"><td colspan="4">${escHtml(item.header)}</td></tr>`;
    const r = item.row;
    const lc = r.kind === 'removed' || r.kind === 'modified' ? 'del' : '';
    const rc = r.kind === 'added' || r.kind === 'modified' ? 'add' : '';
    return `<tr id="r${item.rowIndex}"><td class="ln">${r.leftLine ?? ''}</td><td class="code ${lc}">${renderSpans(r.leftText, r.leftSpans, 'mdel')}</td><td class="ln">${r.rightLine ?? ''}</td><td class="code ${rc}">${renderSpans(r.rightText, r.rightSpans, 'madd')}</td></tr>`;
  }).join('\n');
  return `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>NetPulse 配置对比报告</title><style>body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;margin:20px;background:#f8fafc;color:#0f172a}.meta{background:#fff;border:1px solid #e2e8f0;border-radius:10px;padding:14px 18px;margin-bottom:14px}h1{font-size:18px;margin:0 0 8px}.stats span{display:inline-block;padding:2px 8px;border-radius:99px;font-size:12px;font-family:monospace;margin-right:6px}.sa{background:#dcfce7;color:#166534}.sr{background:#fee2e2;color:#991b1b}.sm{background:#fef3c7;color:#92400e}.se{background:#e2e8f0;color:#334155}.toc{margin-top:10px;display:flex;flex-wrap:wrap;gap:6px}.pill{text-decoration:none;font-size:12px;font-family:monospace;background:#f1f5f9;color:#1e293b;padding:3px 8px;border-radius:6px;border:1px solid #cbd5e1}table{width:100%;border-collapse:collapse;background:#fff;border:1px solid #cbd5e1;font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,"PingFang SC","Microsoft YaHei UI","Microsoft YaHei",monospace;font-size:12px;table-layout:fixed}th{background:#f1f5f9;text-align:left;padding:6px 8px;border-bottom:1px solid #cbd5e1}td{padding:2px 8px;vertical-align:top;white-space:pre-wrap;word-break:break-all;border-bottom:1px solid #f1f5f9}td.ln{width:46px;text-align:right;color:#94a3b8;background:#f8fafc;border-right:1px solid #e2e8f0}td.del{background:#fef2f2}td.add{background:#f0fdf4}mark.mdel{background:#fecaca;color:#7f1d1d}mark.madd{background:#bbf7d0;color:#14532d}tr.fold td{text-align:center;color:#64748b;background:#f8fafc;font-style:italic;padding:4px}tr.hdr td{background:#e0f2fe;color:#0369a1;font-weight:700;padding:4px 8px}</style></head><body><div class="meta"><h1>NetPulse 配置变更审计报告</h1><div class="stats"><span class="sa">+${res.added} 新增</span><span class="sr">-${res.removed} 删除</span><span class="sm">~${res.modified} 修改</span><span class="se">${res.unchanged} 未变</span></div>${toc ? `<div class="toc">${toc}</div>` : ''}</div><table><thead><tr><th class="ln">A</th><th>${escHtml(beforeName)}</th><th class="ln">B</th><th>${escHtml(afterName)}</th></tr></thead><tbody>${body}</tbody></table></body></html>`;
}

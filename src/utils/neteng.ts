/**
 * Pure-offline network-engineering & ops helpers (zero third-party dependencies):
 * Config Diff (LCS), 5-field Cron parser, JSON/YAML/TOML converter, Optical dBm/mW & budget.
 */

export type DiffKind = 'equal' | 'added' | 'removed';

export interface DiffLine {
  kind: DiffKind;
  text: string;
  leftLine?: number;
  rightLine?: number;
}

export interface DiffResult {
  lines: DiffLine[];
  added: number;
  removed: number;
  unchanged: number;
}

export function diffConfigs(
  before: string,
  after: string,
  opts: { ignoreBlank?: boolean; ignoreComments?: boolean; trimTrailing?: boolean } = {},
): DiffResult {
  const ignoreBlank = Boolean(opts.ignoreBlank);
  const ignoreComments = Boolean(opts.ignoreComments);
  const trimTrailing = opts.trimTrailing ?? true;

  const prep = (src: string) => {
    const rawLines = src.replace(/\r\n/g, '\n').split('\n');
    const out: Array<{ no: number; raw: string; key: string }> = [];
    for (let i = 0; i < rawLines.length; i++) {
      const raw = rawLines[i];
      const trimmed = raw.trim();
      if (ignoreBlank && !trimmed) continue;
      if (
        ignoreComments &&
        (trimmed.startsWith('!') ||
          trimmed.startsWith('#') ||
          trimmed.startsWith('//') ||
          trimmed.startsWith('--'))
      ) {
        continue;
      }
      out.push({ no: i + 1, raw, key: trimTrailing ? raw.trimEnd() : raw });
    }
    return out;
  };

  const a = prep(before);
  const b = prep(after);
  const m = a.length;
  const n = b.length;

  let p = 0;
  while (p < m && p < n && a[p].key === b[p].key) p++;
  let s = 0;
  while (s < m - p && s < n - p && a[m - 1 - s].key === b[n - 1 - s].key) s++;

  const out: DiffLine[] = [];
  for (let i = 0; i < p; i++) {
    out.push({ kind: 'equal', text: a[i].raw, leftLine: a[i].no, rightLine: b[i].no });
  }

  const am = m - p - s;
  const bn = n - p - s;
  if (am * bn <= 1_500_000) {
    const stride = bn + 1;
    const dp = new Int32Array((am + 1) * stride);
    for (let i = am - 1; i >= 0; i--) {
      for (let j = bn - 1; j >= 0; j--) {
        if (a[p + i].key === b[p + j].key) {
          dp[i * stride + j] = dp[(i + 1) * stride + (j + 1)] + 1;
        } else {
          const down = dp[(i + 1) * stride + j];
          const right = dp[i * stride + (j + 1)];
          dp[i * stride + j] = down >= right ? down : right;
        }
      }
    }
    let i = 0;
    let j = 0;
    while (i < am && j < bn) {
      if (a[p + i].key === b[p + j].key) {
        out.push({ kind: 'equal', text: a[p + i].raw, leftLine: a[p + i].no, rightLine: b[p + j].no });
        i++;
        j++;
      } else if (dp[(i + 1) * stride + j] >= dp[i * stride + (j + 1)]) {
        out.push({ kind: 'removed', text: a[p + i].raw, leftLine: a[p + i].no });
        i++;
      } else {
        out.push({ kind: 'added', text: b[p + j].raw, rightLine: b[p + j].no });
        j++;
      }
    }
    while (i < am) {
      out.push({ kind: 'removed', text: a[p + i].raw, leftLine: a[p + i].no });
      i++;
    }
    while (j < bn) {
      out.push({ kind: 'added', text: b[p + j].raw, rightLine: b[p + j].no });
      j++;
    }
  } else {
    for (let i = 0; i < am; i++) out.push({ kind: 'removed', text: a[p + i].raw, leftLine: a[p + i].no });
    for (let j = 0; j < bn; j++) out.push({ kind: 'added', text: b[p + j].raw, rightLine: b[p + j].no });
  }

  for (let i = 0; i < s; i++) {
    const la = a[m - s + i];
    const rb = b[n - s + i];
    out.push({ kind: 'equal', text: la.raw, leftLine: la.no, rightLine: rb.no });
  }

  let added = 0;
  let removed = 0;
  let unchanged = 0;
  for (const l of out) {
    if (l.kind === 'added') added++;
    else if (l.kind === 'removed') removed++;
    else unchanged++;
  }
  return { lines: out, added, removed, unchanged };
}

export function formatUnifiedDiff(lines: DiffLine[]): string {
  const out = ['--- before', '+++ after'];
  for (const l of lines) {
    const prefix = l.kind === 'added' ? '+' : l.kind === 'removed' ? '-' : ' ';
    out.push(`${prefix}${l.text}`);
  }
  return out.join('\n') + '\n';
}

// ==================== 2. CRON PARSER (5-FIELD) ====================

const MONTH_NAMES: Record<string, number> = {
  JAN: 1, FEB: 2, MAR: 3, APR: 4, MAY: 5, JUN: 6,
  JUL: 7, AUG: 8, SEP: 9, OCT: 10, NOV: 11, DEC: 12,
};
const DOW_NAMES: Record<string, number> = {
  SUN: 0, MON: 1, TUE: 2, WED: 3, THU: 4, FRI: 5, SAT: 6,
};

function parseCronToken(tok: string, names?: Record<string, number>): number {
  if (names && tok in names) return names[tok];
  if (!/^\d+$/.test(tok)) throw new Error(`无法识别：${tok}`);
  return Number(tok);
}

function parseCronField(
  raw: string,
  min: number,
  max: number,
  names?: Record<string, number>,
  allowSevenAsZero = false,
): Set<number> {
  const result = new Set<number>();
  for (const part of raw.trim().toUpperCase().split(',')) {
    if (!part) throw new Error(`空字段项：${raw}`);
    const stepSplit = part.split('/');
    if (stepSplit.length > 2) throw new Error(`步长格式错误：${part}`);
    const step = stepSplit.length === 2 ? Number(stepSplit[1]) : 1;
    if (!Number.isInteger(step) || step <= 0) throw new Error(`无效步长：${part}`);
    const rangePart = stepSplit[0];
    let start: number;
    let end: number;
    if (rangePart === '*') {
      start = min;
      end = max;
    } else if (rangePart.includes('-')) {
      const ab = rangePart.split('-');
      if (ab.length !== 2) throw new Error(`范围格式错误：${part}`);
      start = parseCronToken(ab[0], names);
      end = parseCronToken(ab[1], names);
    } else {
      start = parseCronToken(rangePart, names);
      end = stepSplit.length === 2 ? max : start;
    }
    const hiLimit = allowSevenAsZero ? 7 : max;
    if (start < min || end > hiLimit || start > end) {
      throw new Error(`取值越界（${min}–${max}）：${part}`);
    }
    for (let v = start; v <= end; v += step) {
      result.add(allowSevenAsZero && v === 7 ? 0 : v);
    }
  }
  return result;
}

export interface CronResult {
  summary: string;
  nextRuns: Date[];
  error: string | null;
}

export function parseCron(expr: string, count = 10, from?: Date): CronResult {
  const low = expr.trim().toLowerCase();
  const normalized =
    low === '@yearly' || low === '@annually'
      ? '0 0 1 1 *'
      : low === '@monthly'
        ? '0 0 1 * *'
        : low === '@weekly'
          ? '0 0 * * 0'
          : low === '@daily' || low === '@midnight'
            ? '0 0 * * *'
            : low === '@hourly'
              ? '0 * * * *'
              : expr.trim();
  const parts = normalized.split(/\s+/).filter(Boolean);
  if (parts.length !== 5) {
    return {
      summary: '',
      nextRuns: [],
      error: '标准 Cron 需包含 5 段：分 时 日 月 周（也支持 @daily / @hourly 等预设）',
    };
  }
  try {
    const mins = parseCronField(parts[0], 0, 59);
    const hours = parseCronField(parts[1], 0, 23);
    const doms = parseCronField(parts[2], 1, 31);
    const months = parseCronField(parts[3], 1, 12, MONTH_NAMES);
    const dows = parseCronField(parts[4], 0, 6, DOW_NAMES, true);
    const domWild = parts[2].trim() === '*';
    const dowWild = parts[4].trim() === '*';

    const base = from ?? new Date();
    let cursor = new Date(base.getFullYear(), base.getMonth(), base.getDate(), base.getHours(), base.getMinutes() + 1, 0, 0);
    const limit = new Date(cursor.getTime() + 366 * 2 * 86_400_000);
    const runs: Date[] = [];

    while (runs.length < count && cursor < limit) {
      if (!months.has(cursor.getMonth() + 1)) {
        cursor = new Date(cursor.getFullYear(), cursor.getMonth() + 1, 1, 0, 0, 0, 0);
        continue;
      }
      const dow = cursor.getDay();
      const dayOk =
        domWild && dowWild
          ? true
          : domWild
            ? dows.has(dow)
            : dowWild
              ? doms.has(cursor.getDate())
              : doms.has(cursor.getDate()) || dows.has(dow);
      if (!dayOk) {
        cursor = new Date(cursor.getFullYear(), cursor.getMonth(), cursor.getDate() + 1, 0, 0, 0, 0);
        continue;
      }
      if (!hours.has(cursor.getHours())) {
        cursor = new Date(cursor.getFullYear(), cursor.getMonth(), cursor.getDate(), cursor.getHours() + 1, 0, 0, 0);
        continue;
      }
      if (!mins.has(cursor.getMinutes())) {
        cursor = new Date(cursor.getTime() + 60_000);
        continue;
      }
      runs.push(new Date(cursor.getTime()));
      cursor = new Date(cursor.getTime() + 60_000);
    }

    const desc = (raw: string, unit: string, all: string) => {
      if (raw === '*') return all;
      if (raw.startsWith('*/')) return `每 ${raw.slice(2)} ${unit}`;
      return `第 ${raw} ${unit}`;
    };
    const summary = [
      desc(parts[3], '月', '每月'),
      !domWild ? desc(parts[2], '日', '') : '',
      !dowWild ? `周 ${parts[4]}` : '',
      desc(parts[1], '点', '每小时'),
      desc(parts[0], '分', '每分钟'),
    ]
      .filter(Boolean)
      .join(' · ');

    return { summary, nextRuns: runs, error: null };
  } catch (e) {
    return { summary: '', nextRuns: [], error: e instanceof Error ? e.message : String(e) };
  }
}

// ==================== 3. JSON / YAML / TOML CONVERTER ====================

export type ConfigFormat = 'json' | 'yaml' | 'toml';

function isPlainObj(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v);
}

function stripInlineComment(s: string): string {
  let inS = false;
  let inD = false;
  for (let i = 0; i < s.length; i++) {
    const c = s[i];
    if (c === "'" && !inD) inS = !inS;
    if (c === '"' && !inS && (i === 0 || s[i - 1] !== '\\')) inD = !inD;
    if (c === '#' && !inS && !inD && (i === 0 || s[i - 1] === ' ' || s[i - 1] === '\t')) {
      return s.slice(0, i).trimEnd();
    }
  }
  return s.trimEnd();
}

function splitFlow(s: string): string[] {
  const out: string[] = [];
  let buf = '';
  let depth = 0;
  let inS = false;
  let inD = false;
  for (let i = 0; i < s.length; i++) {
    const c = s[i];
    if (c === "'" && !inD) inS = !inS;
    if (c === '"' && !inS) inD = !inD;
    if (!inS && !inD) {
      if (c === '[' || c === '{') depth++;
      if (c === ']' || c === '}') depth--;
      if (c === ',' && depth === 0) {
        out.push(buf.trim());
        buf = '';
        continue;
      }
    }
    buf += c;
  }
  if (buf.length > 0) out.push(buf.trim());
  return out;
}

function parseScalar(raw: string): unknown {
  const s = raw.trim();
  if (!s || s === 'null' || s === '~') return null;
  if (s === 'true') return true;
  if (s === 'false') return false;
  if (s.startsWith('"') && s.endsWith('"') && s.length >= 2) {
    try {
      return JSON.parse(s);
    } catch {
      return s.slice(1, -1);
    }
  }
  if (s.startsWith("'") && s.endsWith("'") && s.length >= 2) {
    return s.slice(1, -1).replace(/''/g, "'");
  }
  if (s.startsWith('[') && s.endsWith(']')) {
    const inner = s.slice(1, -1).trim();
    return inner ? splitFlow(inner).map(parseScalar) : [];
  }
  if (s.startsWith('{') && s.endsWith('}')) {
    try {
      return JSON.parse(s);
    } catch {
      const inner = s.slice(1, -1).trim();
      const map: Record<string, unknown> = {};
      for (const item of splitFlow(inner)) {
        const idx = item.indexOf(':');
        if (idx > 0) map[item.slice(0, idx).trim()] = parseScalar(item.slice(idx + 1));
      }
      return map;
    }
  }
  if (/^-?(0|[1-9]\d*)$/.test(s)) return Number(s);
  if (/^-?\d+\.\d+$/.test(s)) return Number(s);
  return s;
}

function findYamlColon(s: string): number {
  let inS = false;
  let inD = false;
  for (let i = 0; i < s.length; i++) {
    const c = s[i];
    if (c === "'" && !inD) inS = !inS;
    if (c === '"' && !inS) inD = !inD;
    if (!inS && !inD && c === ':' && (i + 1 === s.length || s[i + 1] === ' ')) return i;
  }
  return -1;
}

function unquoteKey(k: string): string {
  if ((k.startsWith('"') && k.endsWith('"')) || (k.startsWith("'") && k.endsWith("'"))) {
    return k.slice(1, -1);
  }
  return k;
}

function parseYaml(src: string): unknown {
  const lines: Array<{ indent: number; text: string }> = [];
  for (const raw of src.replace(/\r\n/g, '\n').split('\n')) {
    const cleaned = stripInlineComment(raw);
    const trimmed = cleaned.trimStart();
    if (!trimmed || trimmed === '---' || trimmed === '...') continue;
    lines.push({ indent: cleaned.length - trimmed.length, text: trimmed });
  }
  if (!lines.length) return {};

  const parseBlock = (startIdx: number, minIndent: number): [unknown, number] => {
    let idx = startIdx;
    if (lines[idx].text.startsWith('- ') || lines[idx].text === '-') {
      const list: unknown[] = [];
      while (idx < lines.length && lines[idx].indent === minIndent) {
        const t = lines[idx].text;
        if (!t.startsWith('- ') && t !== '-') break;
        const rest = t === '-' ? '' : t.slice(2).trim();
        idx++;
        if (!rest) {
          if (idx < lines.length && lines[idx].indent > minIndent) {
            const [val, next] = parseBlock(idx, lines[idx].indent);
            list.push(val);
            idx = next;
          } else {
            list.push(null);
          }
        } else if (
          findYamlColon(rest) > 0 &&
          !rest.startsWith('"') &&
          !rest.startsWith("'") &&
          !rest.startsWith('{') &&
          !rest.startsWith('[')
        ) {
          const map: Record<string, unknown> = {};
          const ci = findYamlColon(rest);
          const k = rest.slice(0, ci).trim();
          const v = rest.slice(ci + 1).trim();
          map[k] = v ? parseScalar(v) : null;
          const childIndent = idx < lines.length ? lines[idx].indent : -1;
          if (childIndent > minIndent) {
            const [sub, next] = parseBlock(idx, childIndent);
            if (!v) map[k] = sub;
            else if (isPlainObj(sub)) Object.assign(map, sub);
            idx = next;
          }
          list.push(map);
        } else {
          list.push(parseScalar(rest));
        }
      }
      return [list, idx];
    }

    const map: Record<string, unknown> = {};
    while (idx < lines.length && lines[idx].indent === minIndent) {
      const t = lines[idx].text;
      const ci = findYamlColon(t);
      if (ci <= 0) throw new Error(`YAML 语法错误：${t}`);
      const key = unquoteKey(t.slice(0, ci).trim());
      const rest = t.slice(ci + 1).trim();
      idx++;
      if (!rest || rest === '|' || rest === '>') {
        if (idx < lines.length && lines[idx].indent > minIndent) {
          const [val, next] = parseBlock(idx, lines[idx].indent);
          map[key] = val;
          idx = next;
        } else {
          map[key] = null;
        }
      } else {
        map[key] = parseScalar(rest);
      }
    }
    return [map, idx];
  };

  return parseBlock(0, lines[0].indent)[0];
}

function yamlScalar(v: unknown): string {
  if (v === null || v === undefined) return 'null';
  if (typeof v === 'boolean' || typeof v === 'number') return String(v);
  const s = String(v);
  if (
    !s ||
    s === 'true' ||
    s === 'false' ||
    s === 'null' ||
    /[:#[\]{},&*!?|>%@`\n]|^\s|\s$/.test(s) ||
    !Number.isNaN(Number(s))
  ) {
    return JSON.stringify(s);
  }
  return s;
}

function toYaml(data: unknown, indent = 0): string {
  const pad = '  '.repeat(indent);
  if (isPlainObj(data)) {
    const entries = Object.entries(data);
    if (!entries.length) return `${pad}{}\n`;
    let out = '';
    for (const [key, v] of entries) {
      const k = yamlScalar(key);
      if (isPlainObj(v) || Array.isArray(v)) {
        if ((isPlainObj(v) && !Object.keys(v).length) || (Array.isArray(v) && !v.length)) {
          out += `${pad}${k}: ${Array.isArray(v) ? '[]' : '{}'}\n`;
        } else {
          out += `${pad}${k}:\n${toYaml(v, indent + 1)}`;
        }
      } else {
        out += `${pad}${k}: ${yamlScalar(v)}\n`;
      }
    }
    return out;
  }
  if (Array.isArray(data)) {
    if (!data.length) return `${pad}[]\n`;
    let out = '';
    for (const item of data) {
      if (isPlainObj(item) || Array.isArray(item)) {
        out += `${pad}-\n${toYaml(item, indent + 1)}`;
      } else {
        out += `${pad}- ${yamlScalar(item)}\n`;
      }
    }
    return out;
  }
  return `${pad}${yamlScalar(data)}\n`;
}

function parseToml(src: string): Record<string, unknown> {
  const root: Record<string, unknown> = {};
  let current: Record<string, unknown> = root;
  for (const raw of src.replace(/\r\n/g, '\n').split('\n')) {
    const line = stripInlineComment(raw).trim();
    if (!line) continue;
    if (line.startsWith('[[') && line.endsWith(']]')) {
      const path = line.slice(2, -2).trim().split('.');
      let target = root;
      for (let i = 0; i < path.length - 1; i++) {
        const seg = path[i].trim();
        if (!isPlainObj(target[seg])) target[seg] = {};
        target = target[seg] as Record<string, unknown>;
      }
      const last = path[path.length - 1].trim();
      if (!Array.isArray(target[last])) target[last] = [];
      const entry: Record<string, unknown> = {};
      (target[last] as unknown[]).push(entry);
      current = entry;
    } else if (line.startsWith('[') && line.endsWith(']')) {
      const path = line.slice(1, -1).trim().split('.');
      let target = root;
      for (const rawSeg of path) {
        const seg = rawSeg.trim();
        if (!isPlainObj(target[seg])) target[seg] = {};
        target = target[seg] as Record<string, unknown>;
      }
      current = target;
    } else {
      const eq = line.indexOf('=');
      if (eq <= 0) throw new Error(`TOML 语法错误：${line}`);
      const key = unquoteKey(line.slice(0, eq).trim());
      current[key] = parseScalar(line.slice(eq + 1).trim());
    }
  }
  return root;
}

function tomlValue(v: unknown): string {
  if (v === null || v === undefined) return '""';
  if (typeof v === 'boolean' || typeof v === 'number') return String(v);
  if (Array.isArray(v)) return `[${v.map(tomlValue).join(', ')}]`;
  if (isPlainObj(v)) return `{ ${Object.entries(v).map(([k, val]) => `${k} = ${tomlValue(val)}`).join(', ')} }`;
  return JSON.stringify(String(v));
}

function toToml(data: unknown, prefix = ''): string {
  if (!isPlainObj(data)) throw new Error('TOML 根节点必须为对象 (Map)');
  const scalars: Array<[string, unknown]> = [];
  const tables: Array<[string, unknown]> = [];
  for (const [k, v] of Object.entries(data)) {
    if (isPlainObj(v)) tables.push([k, v]);
    else scalars.push([k, v]);
  }
  const out: string[] = [];
  if (prefix) out.push(`[${prefix}]`);
  for (const [k, v] of scalars) out.push(`${k} = ${tomlValue(v)}`);
  if (scalars.length && tables.length) out.push('');
  for (const [k, v] of tables) {
    const next = prefix ? `${prefix}.${k}` : k;
    out.push(toToml(v, next).trimEnd());
    out.push('');
  }
  return out.join('\n').trimEnd();
}

export function parseConfig(raw: string, format: ConfigFormat): unknown {
  const s = raw.trim();
  if (!s) throw new Error('输入内容为空');
  if (format === 'json') return JSON.parse(s);
  if (format === 'yaml') return parseYaml(s);
  return parseToml(s);
}

export function formatConfig(data: unknown, format: ConfigFormat): string {
  if (format === 'json') return JSON.stringify(data, null, 2);
  if (format === 'yaml') return toYaml(data, 0).trimEnd();
  return toToml(data).trimEnd();
}

// ==================== 4. OPTICAL POWER (dBm <-> mW) ====================

export function dbmToMw(dbm: number): number {
  return Math.pow(10, dbm / 10);
}

export function mwToDbm(mw: number): number {
  if (mw <= 0) throw new Error('毫瓦 (mW) 必须大于 0');
  return 10 * Math.log10(mw);
}

export interface OpticalBudgetInput {
  txDbm: number;
  rxSensitivityDbm: number;
  rxOverloadDbm: number;
  distanceKm: number;
  attenuationDbPerKm: number;
  connectorPairs?: number;
  lossPerConnectorDb?: number;
  splices?: number;
  lossPerSpliceDb?: number;
  safetyMarginDb?: number;
}

export interface OpticalBudgetResult {
  fiberLossDb: number;
  connectorLossDb: number;
  spliceLossDb: number;
  totalLossDb: number;
  expectedRxDbm: number;
  marginDb: number;
  status: 'ok' | 'warn' | 'fail' | 'overload';
  verdict: string;
}

export function calcOpticalBudget(input: OpticalBudgetInput): OpticalBudgetResult {
  const safety = input.safetyMarginDb ?? 3.0;
  const fiberLossDb = Math.max(0, input.distanceKm) * Math.max(0, input.attenuationDbPerKm);
  const connectorLossDb = Math.max(0, input.connectorPairs ?? 2) * Math.max(0, input.lossPerConnectorDb ?? 0.3);
  const spliceLossDb = Math.max(0, input.splices ?? 0) * Math.max(0, input.lossPerSpliceDb ?? 0.1);
  const totalLossDb = fiberLossDb + connectorLossDb + spliceLossDb;
  const expectedRxDbm = input.txDbm - totalLossDb;
  const marginDb = expectedRxDbm - input.rxSensitivityDbm - safety;

  if (expectedRxDbm > input.rxOverloadDbm) {
    return { fiberLossDb, connectorLossDb, spliceLossDb, totalLossDb, expectedRxDbm, marginDb, status: 'overload', verdict: '接收光功率过高（存在过载/烧毁风险），建议加装光衰耗器' };
  }
  if (expectedRxDbm < input.rxSensitivityDbm) {
    return { fiberLossDb, connectorLossDb, spliceLossDb, totalLossDb, expectedRxDbm, marginDb, status: 'fail', verdict: '低于接收灵敏度，链路无法 UP 或严重丢包' };
  }
  if (marginDb < 0) {
    return { fiberLossDb, connectorLossDb, spliceLossDb, totalLossDb, expectedRxDbm, marginDb, status: 'warn', verdict: `高于灵敏度但安全余量不足 ${safety.toFixed(1)} dB（临界状态，注意老化/弯曲）` };
  }
  return { fiberLossDb, connectorLossDb, spliceLossDb, totalLossDb, expectedRxDbm, marginDb, status: 'ok', verdict: `链路光功率健康（扣除 ${safety.toFixed(1)} dB 余量后仍富余 ${marginDb.toFixed(2)} dB）` };
}

export interface OpticalModuleRef {
  name: string;
  fiber: string;
  wave: string;
  reach: string;
  tx: string;
  rxSens: string;
  rxMax: string;
}

export const OPTICAL_MODULES: OpticalModuleRef[] = [
  { name: '1G SFP-SX', fiber: '多模 MMF', wave: '850 nm', reach: '550 m', tx: '-9.5 ~ -4', rxSens: '-17 dBm', rxMax: '0 dBm' },
  { name: '1G SFP-LX', fiber: '单模 SMF', wave: '1310 nm', reach: '10 km', tx: '-9 ~ -3', rxSens: '-20 dBm', rxMax: '-3 dBm' },
  { name: '1G SFP-ZX', fiber: '单模 SMF', wave: '1550 nm', reach: '80 km', tx: '0 ~ +5', rxSens: '-23 dBm', rxMax: '-3 dBm' },
  { name: '10G SFP+-SR', fiber: '多模 OM3', wave: '850 nm', reach: '300 m', tx: '-7.3 ~ -1', rxSens: '-11.1 dBm', rxMax: '-1 dBm' },
  { name: '10G SFP+-LR', fiber: '单模 SMF', wave: '1310 nm', reach: '10 km', tx: '-8.2 ~ +0.5', rxSens: '-14.4 dBm', rxMax: '+0.5 dBm' },
  { name: '10G SFP+-ER', fiber: '单模 SMF', wave: '1550 nm', reach: '40 km', tx: '-4.7 ~ +4', rxSens: '-15.8 dBm', rxMax: '-1 dBm' },
  { name: '10G SFP+-ZR', fiber: '单模 SMF', wave: '1550 nm', reach: '80 km', tx: '0 ~ +4', rxSens: '-24 dBm', rxMax: '-7 dBm' },
  { name: '25G SFP28-SR', fiber: '多模 OM4', wave: '850 nm', reach: '100 m', tx: '-8.4 ~ +2.4', rxSens: '-10.3 dBm', rxMax: '+2.4 dBm' },
  { name: '25G SFP28-LR', fiber: '单模 SMF', wave: '1310 nm', reach: '10 km', tx: '-7 ~ +2', rxSens: '-13.3 dBm', rxMax: '+2 dBm' },
  { name: '100G QSFP28-SR4', fiber: '多模 OM4', wave: '850 nm', reach: '100 m', tx: '-8.4 ~ +2.4', rxSens: '-10.3 dBm', rxMax: '+2.4 dBm' },
  { name: '100G QSFP28-LR4', fiber: '单模 SMF', wave: '1310 nm', reach: '10 km', tx: '-4.3 ~ +4.5', rxSens: '-10.6 dBm', rxMax: '+4.5 dBm' },
  { name: 'GPON B+ (ONU)', fiber: '单模 SMF', wave: '1490/1310', reach: '20 km', tx: '+0.5 ~ +5', rxSens: '-27 dBm', rxMax: '-8 dBm' },
];

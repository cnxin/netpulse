/**
 * CyberChef-lite composable codec recipe pipeline (NetPulse Web v1.3.0).
 * Zero external dependencies; uses Web Crypto & native CompressionStream when available.
 */
import { base64ToUtf8, decodeJwt, digestHex, escapeUnicode, md5Hex, unescapeUnicode, utf8ToBase64 } from './crypto.ts';

export interface RecipeOpMeta {
  id: string;
  label: string;
  category: string;
}

export const RECIPE_OPS: RecipeOpMeta[] = [
  { id: 'b64_enc', label: 'Base64 编码', category: '编码' },
  { id: 'b64_dec', label: 'Base64 解码', category: '编码' },
  { id: 'url_enc', label: 'URL 编码', category: '编码' },
  { id: 'url_dec', label: 'URL 解码', category: '编码' },
  { id: 'hex_enc', label: 'Hex 编码', category: '编码' },
  { id: 'hex_dec', label: 'Hex 解码', category: '编码' },
  { id: 'gzip_enc', label: 'Gzip 压缩 → Base64', category: '压缩' },
  { id: 'gzip_dec', label: 'Base64 → Gzip 解压', category: '压缩' },
  { id: 'json_pretty', label: 'JSON 格式化', category: '数据' },
  { id: 'json_minify', label: 'JSON 压缩', category: '数据' },
  { id: 'jwt_payload', label: 'JWT 提取 Payload', category: '数据' },
  { id: 'regex_extract', label: '正则提取匹配', category: '文本' },
  { id: 'regex_replace', label: '正则替换', category: '文本' },
  { id: 'hash', label: '哈希摘要', category: '摘要' },
  { id: 'case_op', label: '大小写 / 去空白', category: '文本' },
  { id: 'lines_op', label: '行去重 / 排序', category: '文本' },
  { id: 'unicode_esc', label: 'Unicode 转义', category: '编码' },
  { id: 'unicode_unesc', label: 'Unicode 反转义', category: '编码' },
];

export interface RecipeStep {
  id: string;
  op: string;
  enabled: boolean;
  params: Record<string, string>;
}

export interface SavedRecipe {
  id: string;
  name: string;
  steps: RecipeStep[];
}

export interface RecipeStepTrace {
  stepId: string;
  opLabel: string;
  enabled: boolean;
  output: string;
  byteLength: number;
  error?: string;
}

export interface RecipeRunResult {
  ok: boolean;
  output: string;
  traces: RecipeStepTrace[];
  error?: string;
  failedIndex?: number;
}

export const RECIPE_PRESETS: SavedRecipe[] = [
  {
    id: 'preset_url_b64_json',
    name: 'URL → Base64 解码 → JSON',
    steps: [
      { id: 'p1', op: 'url_dec', enabled: true, params: {} },
      { id: 'p2', op: 'b64_dec', enabled: true, params: {} },
      { id: 'p3', op: 'json_pretty', enabled: true, params: {} },
    ],
  },
  {
    id: 'preset_gzip_json',
    name: 'Gzip+Base64 解压 → JSON',
    steps: [
      { id: 'g1', op: 'gzip_dec', enabled: true, params: {} },
      { id: 'g2', op: 'json_pretty', enabled: true, params: {} },
    ],
  },
  {
    id: 'preset_extract_ipv4',
    name: '提取去重 IPv4',
    steps: [
      { id: 'i1', op: 'regex_extract', enabled: true, params: { pattern: '\\b(?:(?:25[0-5]|2[0-4]\\d|[01]?\\d\\d?)\\.){3}(?:25[0-5]|2[0-4]\\d|[01]?\\d\\d?)\\b' } },
      { id: 'i2', op: 'lines_op', enabled: true, params: { mode: 'unique' } },
    ],
  },
  {
    id: 'preset_jwt',
    name: 'JWT Payload 解码',
    steps: [{ id: 'j1', op: 'jwt_payload', enabled: true, params: {} }],
  },
  {
    id: 'preset_json_b64url',
    name: 'JSON 压缩 → Base64URL',
    steps: [
      { id: 'c1', op: 'json_minify', enabled: true, params: {} },
      { id: 'c2', op: 'b64_enc', enabled: true, params: { urlSafe: '1' } },
    ],
  },
];

export function defaultRecipeParams(op: string): Record<string, string> {
  switch (op) {
    case 'b64_enc': return { urlSafe: '0' };
    case 'hex_enc': return { sep: ' ' };
    case 'regex_extract': return { pattern: '\\d+' };
    case 'regex_replace': return { pattern: '\\s+', replacement: ' ' };
    case 'hash': return { algo: 'SHA-256' };
    case 'case_op': return { mode: 'trim' };
    case 'lines_op': return { mode: 'sort_unique' };
    default: return {};
  }
}

export function recipeOpLabel(op: string): string {
  return RECIPE_OPS.find((m) => m.id === op)?.label ?? op;
}

const MAX_GZIP_BYTES = 4 * 1024 * 1024;
const encoder = new TextEncoder();
const decoder = new TextDecoder('utf-8', { fatal: false });

function bytesToBase64(bytes: Uint8Array): string {
  let bin = '';
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  return btoa(bin);
}

function base64ToBytes(raw: string): Uint8Array {
  let s = raw.trim().replace(/\s+/g, '').replace(/-/g, '+').replace(/_/g, '/');
  s += '='.repeat((4 - (s.length % 4)) % 4);
  const bin = atob(s);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

async function gzipTransform(data: Uint8Array, compress: boolean): Promise<Uint8Array> {
  const Ctor = compress ? globalThis.CompressionStream : globalThis.DecompressionStream;
  if (typeof Ctor !== 'function') {
    throw new Error('当前浏览器不支持原生 CompressionStream / DecompressionStream');
  }
  const stream = new Ctor('gzip');
  const writer = stream.writable.getWriter();
  const copy = new Uint8Array(data.byteLength);
  copy.set(data);
  const writePromise = writer.write(copy).then(() => writer.close());
  const reader = stream.readable.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      if (value) {
        total += value.byteLength;
        if (!compress && total > MAX_GZIP_BYTES) {
          await reader.cancel();
          throw new Error('Gzip 解压结果超过 4 MB 安全上限');
        }
        chunks.push(value);
      }
    }
    await writePromise;
  } catch (err) {
    writePromise.catch(() => {});
    throw err;
  }
  const out = new Uint8Array(total);
  let off = 0;
  for (const c of chunks) {
    out.set(c, off);
    off += c.byteLength;
  }
  return out;
}

async function applyStep(input: string, step: RecipeStep): Promise<string> {
  switch (step.op) {
    case 'b64_enc': return utf8ToBase64(input, step.params.urlSafe === '1');
    case 'b64_dec': return base64ToUtf8(input);
    case 'url_enc': return encodeURIComponent(input);
    case 'url_dec': return decodeURIComponent(input);
    case 'hex_enc': {
      const sep = step.params.sep === 'none' ? '' : (step.params.sep === ':' ? ':' : ' ');
      return Array.from(encoder.encode(input), (b) => b.toString(16).padStart(2, '0').toUpperCase()).join(sep);
    }
    case 'hex_dec': {
      const clean = input.replace(/[\s,:_-]+/g, '');
      if (clean.length === 0) return '';
      if (clean.length % 2 !== 0 || !/^[0-9a-fA-F]+$/.test(clean)) {
        throw new Error('Hex 长度必须为偶数且仅含 0-9 / A-F');
      }
      const out = new Uint8Array(clean.length / 2);
      for (let i = 0; i < out.length; i++) out[i] = parseInt(clean.slice(i * 2, i * 2 + 2), 16);
      return decoder.decode(out);
    }
    case 'gzip_enc': return bytesToBase64(await gzipTransform(encoder.encode(input), true));
    case 'gzip_dec': {
      if (!input.trim()) return '';
      return decoder.decode(await gzipTransform(base64ToBytes(input), false));
    }
    case 'json_pretty': return JSON.stringify(JSON.parse(input), null, 2);
    case 'json_minify': return JSON.stringify(JSON.parse(input));
    case 'jwt_payload': return JSON.stringify(decodeJwt(input).payload, null, 2);
    case 'regex_extract': {
      const pat = step.params.pattern ?? '';
      if (!pat) throw new Error('正则表达式不能为空');
      const re = new RegExp(pat, 'gm');
      return Array.from(input.matchAll(re), (m) => m[0]).filter(Boolean).join('\n');
    }
    case 'regex_replace': {
      const pat = step.params.pattern ?? '';
      if (!pat) throw new Error('正则表达式不能为空');
      return input.replace(new RegExp(pat, 'gm'), step.params.replacement ?? '');
    }
    case 'hash': {
      const algo = (step.params.algo ?? 'SHA-256').toUpperCase();
      if (algo === 'MD5') return md5Hex(input);
      if (algo === 'SHA-1' || algo === 'SHA-256' || algo === 'SHA-512') return digestHex(algo, input);
      return digestHex('SHA-256', input);
    }
    case 'case_op': {
      const mode = step.params.mode ?? 'trim';
      if (mode === 'upper') return input.toUpperCase();
      if (mode === 'lower') return input.toLowerCase();
      if (mode === 'reverse') return Array.from(input).reverse().join('');
      return input.trim();
    }
    case 'lines_op': {
      const lines = input.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
      const nonEmpty = lines.filter((l) => l.trim().length > 0);
      const unique = Array.from(new Set(nonEmpty));
      switch (step.params.mode) {
        case 'unique': return unique.join('\n');
        case 'sort': return [...lines].sort().join('\n');
        case 'drop_empty': return nonEmpty.join('\n');
        case 'count': return String(nonEmpty.length);
        default: return [...unique].sort().join('\n');
      }
    }
    case 'unicode_esc': return escapeUnicode(input);
    case 'unicode_unesc': return unescapeUnicode(input);
    default: throw new Error(`未知算子：${step.op}`);
  }
}

export async function runRecipe(input: string, steps: RecipeStep[]): Promise<RecipeRunResult> {
  let current = input;
  const traces: RecipeStepTrace[] = [];
  for (let i = 0; i < steps.length; i++) {
    const step = steps[i];
    const label = recipeOpLabel(step.op);
    if (!step.enabled) {
      traces.push({ stepId: step.id, opLabel: label, enabled: false, output: current, byteLength: encoder.encode(current).byteLength });
      continue;
    }
    try {
      current = await applyStep(current, step);
      traces.push({ stepId: step.id, opLabel: label, enabled: true, output: current, byteLength: encoder.encode(current).byteLength });
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      traces.push({ stepId: step.id, opLabel: label, enabled: true, output: current, byteLength: encoder.encode(current).byteLength, error: msg });
      return { ok: false, output: current, traces, error: `第 ${i + 1} 步（${label}）失败：${msg}`, failedIndex: i };
    }
  }
  return { ok: true, output: current, traces };
}

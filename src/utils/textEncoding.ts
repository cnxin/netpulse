/**
 * Unified text encoding auto-detector for NetPulse Web (UTF-8 / BOM / UTF-16 LE & BE / GB18030 & GBK).
 * Prevents Chinese mojibake when opening Windows / Huawei / H3C / Ruijie / Cisco configs or GBK API responses.
 */

export interface DecodedText {
  text: string;
  charset: string;
  label: string;
  isNonUtf8: boolean;
}

const CHARSET_LABELS: Record<string, string> = {
  'utf-8': 'UTF-8',
  'utf-8-bom': 'UTF-8 BOM',
  'utf-16le': 'UTF-16 LE',
  'utf-16be': 'UTF-16 BE',
  gb18030: 'GBK / GB18030',
  'iso-8859-1': 'Latin-1',
};

function labelFor(cs: string): string {
  return CHARSET_LABELS[cs] ?? cs.toUpperCase();
}

function normalizeCharset(raw: string): string {
  const s = raw.trim().toLowerCase().replace(/_/g, '-');
  if (s === 'utf8' || s === 'utf-8') return 'utf-8';
  if (['gbk', 'gb2312', 'gb-2312', 'gb18030', 'gb-18030', 'cp936', 'ms936', 'x-gbk'].includes(s)) return 'gb18030';
  if (s === 'utf16le' || s === 'utf-16le' || s === 'ucs-2le') return 'utf-16le';
  if (s === 'utf16be' || s === 'utf-16be' || s === 'ucs-2be') return 'utf-16be';
  if (['latin1', 'latin-1', 'iso-8859-1', 'iso8859-1'].includes(s)) return 'iso-8859-1';
  return s;
}

function parseContentTypeCharset(contentType?: string | null): string | null {
  if (!contentType) return null;
  const m = /charset\s*=\s*"?([A-Za-z0-9._-]+)"?/i.exec(contentType);
  return m ? normalizeCharset(m[1]) : null;
}

function badCharScore(s: string): number {
  let score = 0;
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    if (c === 0xfffd) score += 10;
    else if ((c < 0x20 && c !== 0x09 && c !== 0x0a && c !== 0x0d) || (c >= 0x7f && c <= 0x9f)) score += 4;
  }
  return score;
}

function tryDecode(bytes: Uint8Array, encoding: string, fatal: boolean): string | null {
  try {
    return new TextDecoder(encoding, { fatal, ignoreBOM: false }).decode(bytes);
  } catch {
    return null;
  }
}

export function decodeTextBytes(
  raw: Uint8Array,
  opts?: { contentType?: string | null; forcedCharset?: string | null },
): DecodedText {
  if (raw.length === 0) {
    return { text: '', charset: 'utf-8', label: 'UTF-8', isNonUtf8: false };
  }

  const forced = opts?.forcedCharset?.trim();
  if (forced && forced !== 'auto') {
    const norm = normalizeCharset(forced);
    const text = tryDecode(raw, norm, false) ?? new TextDecoder('utf-8', { fatal: false }).decode(raw);
    return { text, charset: norm, label: labelFor(norm), isNonUtf8: norm !== 'utf-8' };
  }

  // 1. Deterministic BOM detection (TextDecoder strips BOM automatically when ignoreBOM: false).
  if (raw.length >= 3 && raw[0] === 0xef && raw[1] === 0xbb && raw[2] === 0xbf) {
    const text = new TextDecoder('utf-8', { fatal: false }).decode(raw);
    return { text, charset: 'utf-8-bom', label: labelFor('utf-8-bom'), isNonUtf8: false };
  }
  if (raw.length >= 2 && raw[0] === 0xff && raw[1] === 0xfe && !(raw.length >= 4 && raw[2] === 0 && raw[3] === 0)) {
    const text = tryDecode(raw, 'utf-16le', false) ?? new TextDecoder('utf-8', { fatal: false }).decode(raw);
    return { text, charset: 'utf-16le', label: labelFor('utf-16le'), isNonUtf8: true };
  }
  if (raw.length >= 2 && raw[0] === 0xfe && raw[1] === 0xff) {
    const text = tryDecode(raw, 'utf-16be', false) ?? new TextDecoder('utf-8', { fatal: false }).decode(raw);
    return { text, charset: 'utf-16be', label: labelFor('utf-16be'), isNonUtf8: true };
  }

  // 2. Explicit Content-Type charset (e.g. GBK / GB2312 / GB18030).
  const declared = parseContentTypeCharset(opts?.contentType);
  if (declared && declared !== 'utf-8' && declared !== 'iso-8859-1') {
    const decoded = tryDecode(raw, declared, false);
    if (decoded !== null) {
      return { text: decoded, charset: declared, label: labelFor(declared), isNonUtf8: true };
    }
  }

  // 3. Strict UTF-8 first.
  const strictUtf8 = tryDecode(raw, 'utf-8', true);
  if (strictUtf8 !== null) {
    return { text: strictUtf8, charset: 'utf-8', label: labelFor('utf-8'), isNonUtf8: false };
  }

  // 4. Strict GB18030 / GBK (standard browser TextDecoder encoding).
  const strictGbk = tryDecode(raw, 'gb18030', true);
  if (strictGbk !== null) {
    return { text: strictGbk, charset: 'gb18030', label: labelFor('gb18030'), isNonUtf8: true };
  }

  // 5. Fallback for partially corrupted streams: pick fewer replacement chars.
  const utf8Text = new TextDecoder('utf-8', { fatal: false }).decode(raw);
  const gbkText = tryDecode(raw, 'gb18030', false);
  if (gbkText !== null && badCharScore(gbkText) < badCharScore(utf8Text)) {
    return { text: gbkText, charset: 'gb18030', label: labelFor('gb18030'), isNonUtf8: true };
  }
  return { text: utf8Text, charset: 'utf-8', label: labelFor('utf-8'), isNonUtf8: false };
}

export async function readFileTextSmart(
  file: File,
  forcedCharset?: string | null,
): Promise<DecodedText & { raw: Uint8Array }> {
  const buf = await file.arrayBuffer();
  const raw = new Uint8Array(buf);
  const res = decodeTextBytes(raw, { forcedCharset });
  return { ...res, raw };
}

export async function decodeFetchResponseText(res: Response): Promise<DecodedText & { byteLength: number }> {
  const buf = await res.arrayBuffer();
  const raw = new Uint8Array(buf);
  const decoded = decodeTextBytes(raw, { contentType: res.headers.get('content-type') });
  return { ...decoded, byteLength: raw.byteLength };
}

const encoder = new TextEncoder();
const decoder = new TextDecoder();

export function bytesToHex(bytes: Uint8Array): string {
  return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
}

export function hexToBytes(hex: string): Uint8Array {
  const clean = hex.replace(/[^0-9a-fA-F]/g, '');
  if (clean.length % 2 !== 0) throw new Error('Hex 长度必须为偶数');
  const out = new Uint8Array(clean.length / 2);
  for (let i = 0; i < out.length; i++) {
    out[i] = parseInt(clean.slice(i * 2, i * 2 + 2), 16);
  }
  return out;
}

export function bytesToBase64(bytes: Uint8Array, urlSafe = false): string {
  let bin = '';
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  const b64 = btoa(bin);
  return urlSafe ? b64.replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '') : b64;
}

export function base64ToBytes(raw: string): Uint8Array {
  let s = raw.trim().replace(/-/g, '+').replace(/_/g, '/').replace(/\s+/g, '');
  while (s.length % 4 !== 0) s += '=';
  const bin = atob(s);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export function utf8ToBase64(text: string, urlSafe = false): string {
  return bytesToBase64(encoder.encode(text), urlSafe);
}

export function base64ToUtf8(b64: string): string {
  return decoder.decode(base64ToBytes(b64));
}

// Pure MD5 (RFC 1321) for non-cryptographic checksum display (Web Crypto omits MD5).
const MD5_S = [
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
  5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
  4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
];
const MD5_K = Array.from({ length: 64 }, (_, i) => Math.floor(Math.abs(Math.sin(i + 1)) * 0x100000000) >>> 0);

export function md5Hex(input: string): string {
  const src = encoder.encode(input);
  const bitLen = BigInt(src.length) * 8n;
  const padLen = ((56 - ((src.length + 1) % 64)) + 64) % 64;
  const buf = new Uint8Array(src.length + 1 + padLen + 8);
  buf.set(src);
  buf[src.length] = 0x80;
  const dv = new DataView(buf.buffer);
  dv.setBigUint64(buf.length - 8, bitLen, true);
  let a0 = 0x67452301 >>> 0;
  let b0 = 0xefcdab89 >>> 0;
  let c0 = 0x98badcfe >>> 0;
  let d0 = 0x10325476 >>> 0;
  const m = new Uint32Array(16);
  for (let offset = 0; offset < buf.length; offset += 64) {
    for (let j = 0; j < 16; j++) m[j] = dv.getUint32(offset + j * 4, true);
    let a = a0;
    let b = b0;
    let c = c0;
    let d = d0;
    for (let i = 0; i < 64; i++) {
      let f = 0;
      let g = 0;
      if (i < 16) { f = (b & c) | (~b & d); g = i; }
      else if (i < 32) { f = (d & b) | (~d & c); g = (5 * i + 1) % 16; }
      else if (i < 48) { f = b ^ c ^ d; g = (3 * i + 5) % 16; }
      else { f = c ^ (b | ~d); g = (7 * i) % 16; }
      const sum = (f + a + MD5_K[i] + m[g]) >>> 0;
      a = d;
      d = c;
      c = b;
      const s = MD5_S[i];
      b = (b + (((sum << s) | (sum >>> (32 - s))) >>> 0)) >>> 0;
    }
    a0 = (a0 + a) >>> 0;
    b0 = (b0 + b) >>> 0;
    c0 = (c0 + c) >>> 0;
    d0 = (d0 + d) >>> 0;
  }
  const out = new Uint8Array(16);
  const odv = new DataView(out.buffer);
  odv.setUint32(0, a0, true);
  odv.setUint32(4, b0, true);
  odv.setUint32(8, c0, true);
  odv.setUint32(12, d0, true);
  return bytesToHex(out);
}

export async function digestHex(algo: 'SHA-1' | 'SHA-256' | 'SHA-384' | 'SHA-512', input: string): Promise<string> {
  if (!globalThis.crypto?.subtle) {
    throw new Error('当前页面非安全上下文（需 HTTPS 或 localhost），浏览器禁用了 Web Crypto API');
  }
  const buf = await globalThis.crypto.subtle.digest(algo, encoder.encode(input));
  return bytesToHex(new Uint8Array(buf));
}

export async function hmacHex(algo: 'SHA-256' | 'SHA-512', secret: string, input: string): Promise<string> {
  if (!globalThis.crypto?.subtle) {
    throw new Error('当前页面非安全上下文（需 HTTPS 或 localhost），浏览器禁用了 Web Crypto API');
  }
  const key = await globalThis.crypto.subtle.importKey(
    'raw',
    encoder.encode(secret),
    { name: 'HMAC', hash: algo },
    false,
    ['sign'],
  );
  const sig = await globalThis.crypto.subtle.sign('HMAC', key, encoder.encode(input));
  return bytesToHex(new Uint8Array(sig));
}

export type AesMode = 'AES-256-GCM' | 'AES-128-GCM' | 'AES-256-CBC';

async function deriveAesKey(passphrase: string, mode: AesMode, salt: Uint8Array, usage: KeyUsage): Promise<CryptoKey> {
  if (!globalThis.crypto?.subtle) {
    throw new Error('当前页面非安全上下文（需 HTTPS 或 localhost），无法使用 Web Crypto AES');
  }
  const baseKey = await globalThis.crypto.subtle.importKey('raw', encoder.encode(passphrase), 'PBKDF2', false, ['deriveKey']);
  const algName = mode.endsWith('GCM') ? 'AES-GCM' : 'AES-CBC';
  const length = mode.includes('128') ? 128 : 256;
  return globalThis.crypto.subtle.deriveKey(
    { name: 'PBKDF2', salt: salt as BufferSource, iterations: 100000, hash: 'SHA-256' },
    baseKey,
    { name: algName, length },
    false,
    [usage],
  );
}

export async function aesEncrypt(plaintext: string, passphrase: string, mode: AesMode): Promise<{ cipherB64: string; ivHex: string; saltHex: string }> {
  if (!passphrase) throw new Error('请输入密钥 / 口令');
  const salt = globalThis.crypto.getRandomValues(new Uint8Array(16));
  const iv = globalThis.crypto.getRandomValues(new Uint8Array(mode.endsWith('GCM') ? 12 : 16));
  const key = await deriveAesKey(passphrase, mode, salt, 'encrypt');
  const algName = mode.endsWith('GCM') ? 'AES-GCM' : 'AES-CBC';
  const ct = await globalThis.crypto.subtle.encrypt({ name: algName, iv }, key, encoder.encode(plaintext));
  return { cipherB64: bytesToBase64(new Uint8Array(ct)), ivHex: bytesToHex(iv), saltHex: bytesToHex(salt) };
}

export async function aesDecrypt(cipherB64: string, passphrase: string, mode: AesMode, ivHex: string, saltHex: string): Promise<string> {
  if (!passphrase) throw new Error('请输入密钥 / 口令');
  const salt = hexToBytes(saltHex);
  const iv = hexToBytes(ivHex);
  const ct = base64ToBytes(cipherB64);
  const key = await deriveAesKey(passphrase, mode, salt, 'decrypt');
  const algName = mode.endsWith('GCM') ? 'AES-GCM' : 'AES-CBC';
  const pt = await globalThis.crypto.subtle.decrypt({ name: algName, iv: iv as BufferSource }, key, ct as BufferSource);
  return decoder.decode(pt);
}

const RADIX_ALPHA = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';

export function parseBigIntRadix(raw: string, base: number): bigint {
  let s = raw.trim().replace(/[\s_]/g, '');
  if (!s) throw new Error('请输入数值');
  let neg = false;
  if (s.startsWith('-')) { neg = true; s = s.slice(1); }
  else if (s.startsWith('+')) s = s.slice(1);
  if (base === 16 && s.toLowerCase().startsWith('0x')) s = s.slice(2);
  if (base === 2 && s.toLowerCase().startsWith('0b')) s = s.slice(2);
  if (base === 8 && s.toLowerCase().startsWith('0o')) s = s.slice(2);
  if (base <= 36) s = s.toUpperCase();
  const b = BigInt(base);
  let acc = 0n;
  for (const ch of s) {
    const idx = RADIX_ALPHA.indexOf(ch);
    if (idx < 0 || idx >= base) throw new Error(`字符「${ch}」不属于 ${base} 进制`);
    acc = acc * b + BigInt(idx);
  }
  return neg ? -acc : acc;
}

export function formatBigIntRadix(value: bigint, base: number): string {
  if (value === 0n) return '0';
  const neg = value < 0n;
  let n = neg ? -value : value;
  const b = BigInt(base);
  let out = '';
  while (n > 0n) {
    out = RADIX_ALPHA[Number(n % b)] + out;
    n /= b;
  }
  return neg ? `-${out}` : out;
}

export function escapeUnicode(s: string): string {
  return Array.from(s)
    .map((ch) => {
      const code = ch.codePointAt(0)!;
      if (code < 0x80) return ch;
      if (code <= 0xffff) return `\\u${code.toString(16).padStart(4, '0')}`;
      const u = code - 0x10000;
      const hi = 0xd800 + (u >> 10);
      const lo = 0xdc00 + (u & 0x3ff);
      return `\\u${hi.toString(16)}\\u${lo.toString(16)}`;
    })
    .join('');
}

export function unescapeUnicode(s: string): string {
  return s
    .replace(/\\u\{([0-9a-fA-F]+)\}/g, (_, h) => String.fromCodePoint(parseInt(h, 16)))
    .replace(/\\u([0-9a-fA-F]{4})/g, (_, h) => String.fromCharCode(parseInt(h, 16)));
}

export function escapeHtml(s: string): string {
  return s
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

export function unescapeHtml(s: string): string {
  const el = document.createElement('textarea');
  el.innerHTML = s;
  return el.value;
}

// RFC 3492 Punycode (minimal encode/decode for IDN labels)
const BASE = 36;
const TMIN = 1;
const TMAX = 26;
const SKEW = 38;
const DAMP = 700;
const INITIAL_BIAS = 72;
const INITIAL_N = 128;

function adapt(delta: number, numPoints: number, first: boolean): number {
  let d = first ? Math.floor(delta / DAMP) : delta >> 1;
  d += Math.floor(d / numPoints);
  let k = 0;
  while (d > ((BASE - TMIN) * TMAX) >> 1) {
    d = Math.floor(d / (BASE - TMIN));
    k += BASE;
  }
  return Math.floor(k + ((BASE - TMIN + 1) * d) / (d + SKEW));
}

function encodeDigit(d: number): number {
  return d + 22 + (d < 26 ? 75 : 0);
}

function decodeDigit(cp: number): number {
  if (cp - 48 < 10) return cp - 22;
  if (cp - 65 < 26) return cp - 65;
  if (cp - 97 < 26) return cp - 97;
  return BASE;
}

function encodeLabel(input: string): string {
  const cps = Array.from(input, (c) => c.codePointAt(0)!);
  const output: number[] = [];
  for (const cp of cps) if (cp < 0x80) output.push(cp);
  const basicLen = output.length;
  let handled = basicLen;
  if (handled === cps.length) return input;
  if (basicLen > 0) output.push(0x2d);
  let n = INITIAL_N;
  let delta = 0;
  let bias = INITIAL_BIAS;
  while (handled < cps.length) {
    const m = Math.min(...cps.filter((cp) => cp >= n));
    delta += (m - n) * (handled + 1);
    n = m;
    for (const cp of cps) {
      if (cp < n) delta++;
      if (cp === n) {
        let q = delta;
        for (let k = BASE; ; k += BASE) {
          const t = k <= bias ? TMIN : k >= bias + TMAX ? TMAX : k - bias;
          if (q < t) break;
          output.push(encodeDigit(t + ((q - t) % (BASE - t))));
          q = Math.floor((q - t) / (BASE - t));
        }
        output.push(encodeDigit(q));
        bias = adapt(delta, handled + 1, handled === basicLen);
        delta = 0;
        handled++;
      }
    }
    delta++;
    n++;
  }
  return `xn--${String.fromCharCode(...output)}`;
}

function decodeLabel(raw: string): string {
  const input = raw.slice(4);
  const output: number[] = [];
  const basic = Math.max(0, input.lastIndexOf('-'));
  for (let j = 0; j < basic; j++) output.push(input.charCodeAt(j));
  let i = 0;
  let n = INITIAL_N;
  let bias = INITIAL_BIAS;
  let idx = basic > 0 ? basic + 1 : 0;
  while (idx < input.length) {
    const oldi = i;
    let w = 1;
    for (let k = BASE; ; k += BASE) {
      if (idx >= input.length) throw new Error('无效的 Punycode');
      const digit = decodeDigit(input.charCodeAt(idx++));
      if (digit >= BASE) throw new Error('无效的 Punycode 字符');
      i += digit * w;
      const t = k <= bias ? TMIN : k >= bias + TMAX ? TMAX : k - bias;
      if (digit < t) break;
      w *= BASE - t;
    }
    const out = output.length + 1;
    bias = adapt(i - oldi, out, oldi === 0);
    n += Math.floor(i / out);
    i %= out;
    output.splice(i++, 0, n);
  }
  return String.fromCodePoint(...output);
}

export function domainToAscii(domain: string): string {
  return domain.trim().split('.').map((lbl) => (/^[\x00-\x7f]*$/.test(lbl) ? lbl : encodeLabel(lbl.toLowerCase()))).join('.');
}

export function domainToUnicode(domain: string): string {
  return domain.trim().split('.').map((lbl) => (lbl.toLowerCase().startsWith('xn--') ? decodeLabel(lbl) : lbl)).join('.');
}

export function decodeJwt(token: string): { header: Record<string, unknown>; payload: Record<string, unknown>; signature: string } {
  const parts = token.trim().split('.');
  if (parts.length !== 3) throw new Error('JWT 必须包含 3 段（header.payload.signature）');
  return {
    header: JSON.parse(base64ToUtf8(parts[0])) as Record<string, unknown>,
    payload: JSON.parse(base64ToUtf8(parts[1])) as Record<string, unknown>,
    signature: parts[2],
  };
}

export function generateUuidV4(): string {
  if (globalThis.crypto?.randomUUID) return globalThis.crypto.randomUUID();
  const b = globalThis.crypto.getRandomValues(new Uint8Array(16));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  const h = bytesToHex(b);
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}

export function generateRandomSecret(length: number, charset: string): string {
  if (!charset) return '';
  const out: string[] = [];
  const limit = Math.floor(256 / charset.length) * charset.length;
  const buf = new Uint8Array(length * 2);
  while (out.length < length) {
    globalThis.crypto.getRandomValues(buf);
    for (let i = 0; i < buf.length && out.length < length; i++) {
      if (buf[i] < limit) out.push(charset[buf[i] % charset.length]);
    }
  }
  return out.join('');
}

#!/usr/bin/env node
/**
 * NetPulse Web — Optional Local Companion Agent (zero dependencies, Node.js 18+)
 *
 * Security model:
 * - Binds strictly to 127.0.0.1 (never exposed to LAN/WAN).
 * - Requires a fresh 192-bit random Bearer token (verified with timingSafeEqual) on every request.
 * - Uses child_process.execFile (no shell) with strict IP/hostname validation.
 * - Caps concurrent probes and request body size.
 *
 * Usage:
 *   node netpulse-agent.mjs
 *   NETPULSE_PORT=17890 NETPULSE_ORIGIN=https://your-site.example node netpulse-agent.mjs
 */

import { execFile } from 'node:child_process';
import { randomBytes, timingSafeEqual } from 'node:crypto';
import http from 'node:http';
import net from 'node:net';
import { performance } from 'node:perf_hooks';
import { fileURLToPath } from 'node:url';

export const AGENT_VERSION = '1.0.0';
const MAX_BODY_BYTES = 2048;
const MAX_INFLIGHT = 30;
let inflight = 0;

export function isValidTargetHost(host) {
  if (typeof host !== 'string') return false;
  const h = host.trim();
  if (!h || h.length > 253 || h.startsWith('-')) return false;
  if (net.isIP(h) !== 0) return true;
  return /^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*\.?$/.test(h);
}

export function parsePingOutput(output, fallbackHost) {
  const ipMatch =
    output.match(/from\s+([0-9a-fA-F.:]+)\s*[:(]/i) ||
    output.match(/来自\s+([0-9a-fA-F.:]+)/) ||
    output.match(/PING\s+\S+\s+\(([0-9a-fA-F.:]+)\)/i);
  const rttMatch =
    output.match(/(?:time|时间)\s*[=<]\s*([0-9]+(?:\.[0-9]+)?)\s*(?:ms|毫秒|\uFFFD+)/i);
  const ttlMatch = output.match(/ttl\s*=\s*(\d+)/i);
  const ip = ipMatch ? ipMatch[1] : fallbackHost;
  const rttMs = rttMatch ? Math.max(0.1, Number(rttMatch[1])) : null;
  const ttl = ttlMatch ? Number(ttlMatch[1]) : null;
  return { ip, rttMs, ttl };
}

function runPingOnce(host, timeoutMs) {
  return new Promise((resolve) => {
    const safeTimeout = Math.max(300, Math.min(8000, Math.round(timeoutMs || 2000)));
    const isWin = process.platform === 'win32';
    const isMac = process.platform === 'darwin';
    const isV6 = net.isIP(host) === 6;

    let exe = 'ping';
    let args = [];
    if (isWin) {
      args = [isV6 ? '-6' : '-4', '-n', '1', '-w', String(safeTimeout), host];
    } else if (isMac) {
      exe = isV6 ? '/sbin/ping6' : '/sbin/ping';
      args = isV6 ? ['-c', '1', '-i', '1', host] : ['-c', '1', '-W', String(safeTimeout), host];
    } else {
      exe = isV6 ? 'ping6' : 'ping';
      args = ['-c', '1', '-W', String(Math.max(1, Math.ceil(safeTimeout / 1000))), host];
    }

    execFile(exe, args, { timeout: safeTimeout + 1000, windowsHide: true }, (err, stdout, stderr) => {
      const combined = `${stdout || ''}\n${stderr || ''}`;
      const parsed = parsePingOutput(combined, net.isIP(host) ? host : null);
      if (!err && parsed.rttMs !== null) {
        resolve({ ok: true, status: 'reply', ...parsed });
        return;
      }
      const lower = combined.toLowerCase();
      if (lower.includes('unreachable') || combined.includes('无法访问')) {
        resolve({ ok: false, status: 'unreachable', ip: parsed.ip, rttMs: null, ttl: null, message: '目标不可达' });
        return;
      }
      if (lower.includes('cannot resolve') || lower.includes('unknown host') || combined.includes('找不到主机')) {
        resolve({ ok: false, status: 'error', ip: null, rttMs: null, ttl: null, message: 'DNS 解析失败' });
        return;
      }
      resolve({ ok: false, status: 'timeout', ip: parsed.ip, rttMs: null, ttl: null, message: '请求超时' });
    });
  });
}

function runTcpingOnce(host, port, timeoutMs) {
  return new Promise((resolve) => {
    const safeTimeout = Math.max(200, Math.min(8000, Math.round(timeoutMs || 2000)));
    let settled = false;
    const finish = (payload) => {
      if (settled) return;
      settled = true;
      resolve(payload);
    };
    const t0 = performance.now();
    const socket = net.createConnection({ host, port });
    socket.setTimeout(safeTimeout);
    socket.once('connect', () => {
      const rttMs = Math.max(0.1, performance.now() - t0);
      const ip = socket.remoteAddress || null;
      socket.destroy();
      finish({ ok: true, status: 'open', ip, port, rttMs });
    });
    socket.once('timeout', () => {
      socket.destroy();
      finish({ ok: false, status: 'timeout', ip: null, port, rttMs: null, message: '连接超时' });
    });
    socket.once('error', (err) => {
      const rttMs = Math.max(0.1, performance.now() - t0);
      const code = err && 'code' in err ? String(err.code) : '';
      socket.destroy();
      if (code === 'ECONNREFUSED') {
        finish({ ok: false, status: 'refused', ip: null, port, rttMs, message: '端口关闭 / 拒绝连接 (ECONNREFUSED)' });
      } else if (code === 'ENOTFOUND' || code === 'EAI_AGAIN') {
        finish({ ok: false, status: 'error', ip: null, port, rttMs: null, message: 'DNS 解析失败' });
      } else {
        finish({ ok: false, status: 'error', ip: null, port, rttMs: null, message: code || err.message });
      }
    });
  });
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    let total = 0;
    const chunks = [];
    req.on('data', (chunk) => {
      total += chunk.length;
      if (total > MAX_BODY_BYTES) {
        reject(new Error('请求体过大'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      try {
        const text = Buffer.concat(chunks).toString('utf8');
        resolve(text ? JSON.parse(text) : {});
      } catch {
        reject(new Error('无效的 JSON 请求体'));
      }
    });
    req.on('error', reject);
  });
}

function tokenMatches(headerValue, expectedToken) {
  if (typeof headerValue !== 'string' || !headerValue.startsWith('Bearer ')) return false;
  const provided = Buffer.from(headerValue.slice(7).trim(), 'utf8');
  const expected = Buffer.from(expectedToken, 'utf8');
  if (provided.length !== expected.length) return false;
  return timingSafeEqual(provided, expected);
}

export function createAgentServer({ token, allowedOrigin = '' }) {
  return http.createServer(async (req, res) => {
    const origin = req.headers.origin;
    if (origin) {
      if (!allowedOrigin || allowedOrigin === '*' || allowedOrigin === origin) {
        res.setHeader('Access-Control-Allow-Origin', origin);
        res.setHeader('Vary', 'Origin');
      }
    }
    res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    res.setHeader('Access-Control-Allow-Headers', 'Authorization, Content-Type');
    if (req.headers['access-control-request-private-network'] === 'true') {
      res.setHeader('Access-Control-Allow-Private-Network', 'true');
    }

    const send = (status, data) => {
      res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' });
      res.end(JSON.stringify(data));
    };

    if (req.method === 'OPTIONS') {
      res.writeHead(204);
      res.end();
      return;
    }

    if (!tokenMatches(req.headers.authorization, token)) {
      send(401, { ok: false, message: 'Unauthorized: missing or invalid Bearer token' });
      return;
    }

    const url = (req.url || '/').split('?')[0];
    if (req.method === 'GET' && url === '/api/health') {
      send(200, {
        ok: true,
        version: AGENT_VERSION,
        platform: process.platform,
        arch: process.arch,
        capabilities: ['ping', 'tcping'],
      });
      return;
    }

    if (req.method !== 'POST' || (url !== '/api/ping' && url !== '/api/tcping')) {
      send(404, { ok: false, message: 'Not Found' });
      return;
    }

    if (inflight >= MAX_INFLIGHT) {
      send(429, { ok: false, message: '并发探测数过多，请稍后再试' });
      return;
    }

    inflight++;
    try {
      const body = await readJsonBody(req);
      const host = typeof body.host === 'string' ? body.host.trim() : '';
      const timeoutMs = Number(body.timeoutMs ?? 2000);
      if (!isValidTargetHost(host)) {
        send(400, { ok: false, message: '无效的目标域名或 IP 地址' });
        return;
      }
      if (url === '/api/ping') {
        const result = await runPingOnce(host, timeoutMs);
        send(200, result);
      } else {
        const port = Number(body.port);
        if (!Number.isInteger(port) || port < 1 || port > 65535) {
          send(400, { ok: false, message: '端口必须是 1–65535 的整数' });
          return;
        }
        const result = await runTcpingOnce(host, port, timeoutMs);
        send(200, result);
      }
    } catch (err) {
      send(400, { ok: false, message: err instanceof Error ? err.message : 'Bad Request' });
    } finally {
      inflight--;
    }
  });
}

const isMain = process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1];
if (isMain) {
  const port = Number(process.env.NETPULSE_PORT || 17890);
  const token = (process.env.NETPULSE_TOKEN || '').trim() || randomBytes(24).toString('hex');
  const allowedOrigin = (process.env.NETPULSE_ORIGIN || '').trim();
  const server = createAgentServer({ token, allowedOrigin });
  server.listen(port, '127.0.0.1', () => {
    console.log('');
    console.log(`NetPulse Local Agent v${AGENT_VERSION} is running (loopback only).`);
    console.log(`  URL   : http://127.0.0.1:${port}`);
    console.log(`  Token : ${token}`);
    if (allowedOrigin) console.log(`  Origin: ${allowedOrigin}`);
    console.log('');
    console.log('Paste the Token into NetPulse Web -> 连通诊断 -> 本机伴侣桥接.');
    console.log('Press Ctrl+C to stop.');
  });
}

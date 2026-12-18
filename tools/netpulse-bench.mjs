#!/usr/bin/env node
/**
 * NetPulse Dual-End Benchmark Server v2 (zero-dependency, Node.js 18+)
 *
 * Compatible with NetPulse v2.1.0+ mobile & desktop clients (TCP multi-stream / UDP / bi-dir).
 * Usage:
 *   node netpulse-bench.mjs --port 5209 --token 123456
 */

import { timingSafeEqual } from 'node:crypto';
import dgram from 'node:dgram';
import net from 'node:net';
import { performance } from 'node:perf_hooks';

const MAGIC = 0x4e504232;
const HEADER_SIZE = 24;
const FLAG_PUNCH = 0x0001;

const argv = process.argv.slice(2);
const arg = (name, def) => {
  const i = argv.indexOf(name);
  return i >= 0 && i + 1 < argv.length ? argv[i + 1] : def;
};
const port = Number(arg('--port', '5209'));
const token = String(arg('--token', '')).trim();
const host = String(arg('--host', '0.0.0.0'));

function sessionHash(sid) {
  let h = 2166136261 >>> 0;
  for (let i = 0; i < sid.length; i++) {
    h ^= sid.charCodeAt(i) & 0xff;
    h = Math.imul(h, 16777619) >>> 0;
  }
  return h >>> 0;
}

function safeEq(a, b) {
  const ab = Buffer.from(a);
  const bb = Buffer.from(b);
  return ab.length === bb.length && timingSafeEqual(ab, bb);
}

const sessions = new Map();
const byHash = new Map();

const udp = dgram.createSocket(host.includes(':') ? 'udp6' : 'udp4');
udp.bind(port, host);

function createSession(msg, ctrl) {
  const sid = String(msg.sessionId || `s_${Date.now()}`);
  const s = {
    id: sid,
    hash: sessionHash(sid),
    proto: msg.proto === 'udp' ? 'udp' : 'tcp',
    dir: ['up', 'down', 'bidir'].includes(msg.dir) ? msg.dir : 'up',
    blockBytes: Math.max(4096, Math.min(1048576, Number(msg.blockBytes) || 131072)),
    targetMbps: Math.max(0.1, Math.min(10000, Number(msg.targetMbps) || 50)),
    pktBytes: Math.max(HEADER_SIZE, Math.min(8972, Number(msg.packetBytes) || 1400)),
    ctrl,
    t0: performance.now(),
    tcpUp: 0,
    tcpDown: 0,
    udpDown: 0,
    udpRx: 0,
    udpBytes: 0,
    udpOoo: 0,
    udpDup: 0,
    maxSeq: 0,
    recent: new Set(),
    lastTransit: null,
    jitterUs: 0,
    dataSockets: new Set(),
    udpTimer: null,
    sec: 0,
    closed: false,
    statsTimer: null,
  };
  s.sendStats = (isFinal = false) => {
    if (s.closed && !isFinal) return;
    s.sec++;
    const lost = s.maxSeq > 0 ? Math.max(0, s.maxSeq - s.udpRx) : 0;
    const out = {
      op: isFinal ? 'final' : 'stats',
      sec: s.sec,
      upBytes: s.proto === 'udp' ? s.udpBytes : s.tcpUp,
      downBytes: s.proto === 'udp' ? s.udpDown : s.tcpDown,
      udpRx: s.udpRx,
      udpLost: lost,
      udpOoo: s.udpOoo,
      udpDup: s.udpDup,
      jitterMs: Number((s.jitterUs / 1000).toFixed(3)),
    };
    try { ctrl.write(`${JSON.stringify(out)}\n`); } catch { /* ignore */ }
  };
  s.close = () => {
    if (s.closed) return;
    s.closed = true;
    clearInterval(s.statsTimer);
    clearInterval(s.udpTimer);
    for (const ds of s.dataSockets) ds.destroy();
    s.dataSockets.clear();
    ctrl.destroy();
    if (sessions.get(s.id) === s) sessions.delete(s.id);
    if (byHash.get(s.hash) === s) byHash.delete(s.hash);
  };
  s.statsTimer = setInterval(() => s.sendStats(false), 1000);
  sessions.get(sid)?.close();
  sessions.set(sid, s);
  byHash.set(s.hash, s);
  return s;
}

udp.on('message', (buf, rinfo) => {
  if (buf.length < HEADER_SIZE) return;
  if (buf.readUInt32BE(0) !== MAGIC) return;
  const s = byHash.get(buf.readUInt32BE(4));
  if (!s || s.closed || s.proto !== 'udp') return;
  const flags = buf.readUInt16BE(10);
  if ((flags & FLAG_PUNCH) !== 0) {
    if ((s.dir === 'down' || s.dir === 'bidir') && !s.udpTimer) {
      const bps = (s.targetMbps * 1_000_000) / 8;
      const t0 = performance.now();
      let sent = 0;
      let seq = 0;
      const pkt = Buffer.alloc(s.pktBytes);
      pkt.writeUInt32BE(MAGIC, 0);
      pkt.writeUInt32BE(s.hash, 4);
      s.udpTimer = setInterval(() => {
        if (s.closed) return;
        const allowed = ((performance.now() - t0) / 1000) * bps;
        let burst = 0;
        while (sent + s.pktBytes <= allowed && burst < 64) {
          seq++;
          pkt.writeUInt32BE(seq >>> 0, 12);
          pkt.writeBigInt64BE(BigInt(Math.round((performance.now() - s.t0) * 1000)), 16);
          udp.send(pkt, rinfo.port, rinfo.address);
          sent += s.pktBytes;
          s.udpDown += s.pktBytes;
          burst++;
        }
      }, 2);
    }
    return;
  }
  if (s.dir === 'up' || s.dir === 'bidir') {
    const seq = buf.readUInt32BE(12);
    if (seq <= 0) return;
    if (s.recent.has(seq)) { s.udpDup++; return; }
    s.recent.add(seq);
    if (s.recent.size > 8192) {
      const cut = Math.max(0, s.maxSeq - 4096);
      for (const k of s.recent) if (k < cut) s.recent.delete(k);
    }
    s.udpRx++;
    s.udpBytes += buf.length;
    if (seq < s.maxSeq) s.udpOoo++;
    else s.maxSeq = seq;
    const sendUs = Number(buf.readBigInt64BE(16));
    const recvUs = Math.round((performance.now() - s.t0) * 1000);
    const transit = recvUs - sendUs;
    if (s.lastTransit !== null) s.jitterUs += (Math.abs(transit - s.lastTransit) - s.jitterUs) / 16;
    s.lastTransit = transit;
  }
});

const tcp = net.createServer((sock) => {
  sock.setNoDelay(true);
  let buf = Buffer.alloc(0);
  let mode = 'init';
  let sess = null;

  const pumpDown = (s) => {
    const chunk = Buffer.alloc(s.blockBytes);
    const writeMore = () => {
      while (!s.closed && !sock.destroyed) {
        const ok = sock.write(chunk);
        s.tcpDown += chunk.length;
        if (!ok) { sock.once('drain', writeMore); return; }
      }
    };
    writeMore();
  };

  sock.on('data', (chunk) => {
    if (mode === 'up') { if (sess && !sess.closed) sess.tcpUp += chunk.length; return; }
    if (mode === 'down') return;
    buf = Buffer.concat([buf, chunk]);
    if (mode === 'init' && buf.length > 4096) { sock.destroy(); return; }
    let nl;
    while ((nl = buf.indexOf(0x0a)) >= 0) {
      const line = buf.subarray(0, nl).toString('utf8').trim();
      buf = buf.subarray(nl + 1);
      if (!line) continue;
      let msg;
      try { msg = JSON.parse(line); } catch { sock.destroy(); return; }
      if (mode === 'init' && msg.op === 'hello') {
        if (token && !safeEq(String(msg.token || ''), token)) {
          sock.end(`${JSON.stringify({ ok: false, error: '配对码错误' })}\n`);
          return;
        }
        sess = createSession(msg, sock);
        mode = 'ctrl';
        sock.write(`${JSON.stringify({ ok: true, ver: 2, udpPort: port, server: 'netpulse-node-2.1' })}\n`);
        console.log(`[+] session ${sess.id} from ${sock.remoteAddress} (${sess.proto.toUpperCase()} ${sess.dir})`);
      } else if (mode === 'init' && msg.op === 'data') {
        sess = sessions.get(String(msg.sessionId || ''));
        if (!sess || sess.closed) { sock.destroy(); return; }
        sess.dataSockets.add(sock);
        sock.write('OK\n');
        mode = msg.role === 'down' ? 'down' : 'up';
        if (mode === 'up') { sess.tcpUp += buf.length; buf = Buffer.alloc(0); return; }
        buf = Buffer.alloc(0);
        pumpDown(sess);
        return;
      } else if (mode === 'ctrl' && msg.op === 'finish' && sess) {
        sess.sendStats(true);
        setTimeout(() => sess.close(), 50);
        return;
      }
    }
  });
  sock.on('error', () => {});
  sock.on('close', () => {
    if (mode === 'ctrl' && sess) sess.close();
    else if (sess) sess.dataSockets.delete(sock);
  });
});

tcp.listen(port, host, () => {
  console.log(`NetPulse Benchmark Server v2 listening on ${host}:${port} (TCP/UDP)`);
  console.log(`Pairing token: ${token || '(disabled)'}`);
});

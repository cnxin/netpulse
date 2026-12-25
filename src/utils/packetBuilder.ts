/**
 * Colasoft Packet Builder inspired L2-L7 network frame constructor & standard .pcap exporter.
 * Supports Ethernet II (+ optional 802.1Q VLAN tag), ARP, IPv4, ICMP Echo, TCP, UDP, and DNS Query,
 * with exact RFC 1071 IPv4/ICMP/TCP/UDP pseudo-header checksums and byte-span protocol trees.
 */

import type {
  SharkField,
  SharkLayer,
  SharkPacketDetail,
  SharkPacketSummary,
} from '../services/nativeBridge';
import { hexStringToBytes } from './logWorkbench.ts';
import { parseIpv4 } from './subnet.ts';

export type PacketBuilderKind = 'tcp' | 'udp' | 'icmp' | 'arp' | 'dns';

export interface TcpFlagSet {
  syn: boolean;
  ack: boolean;
  fin: boolean;
  rst: boolean;
  psh: boolean;
  urg: boolean;
}

export interface PacketBuilderConfig {
  kind: PacketBuilderKind;
  srcMac: string;
  dstMac: string;
  vlanId: number | null; // 1..4094 or null
  srcIp: string;
  dstIp: string;
  ttl: number;
  ipId: number;
  // ARP
  arpOp: 1 | 2; // 1=Request, 2=Reply
  arpTargetMac: string;
  // L4 TCP/UDP
  srcPort: number;
  dstPort: number;
  tcpFlags: TcpFlagSet;
  tcpSeq: number;
  tcpAck: number;
  tcpWindow: number;
  // ICMP
  icmpType: number;
  icmpCode: number;
  icmpId: number;
  icmpSeq: number;
  // DNS
  dnsDomain: string;
  dnsQtype: 1 | 5 | 15 | 16 | 28; // A, CNAME, MX, TXT, AAAA
  // Payload (for TCP/UDP/ICMP)
  payloadMode: 'utf8' | 'hex';
  payloadText: string;
}

export interface BuiltPacketResult {
  bytes: Uint8Array;
  rawHex: string;
  ipv4ChecksumHex: string | null;
  l4ChecksumHex: string | null;
  summary: SharkPacketSummary;
  detail: SharkPacketDetail;
  error?: string;
}

export const DEFAULT_PACKET_CONFIG: PacketBuilderConfig = {
  kind: 'tcp',
  srcMac: 'A4:83:E7:11:22:33',
  dstMac: '08:35:71:2E:49:13',
  vlanId: null,
  srcIp: '10.10.100.12',
  dstIp: '10.10.1.10',
  ttl: 64,
  ipId: 0x1a2b,
  arpOp: 1,
  arpTargetMac: '00:00:00:00:00:00',
  srcPort: 54321,
  dstPort: 443,
  tcpFlags: { syn: true, ack: false, fin: false, rst: false, psh: false, urg: false },
  tcpSeq: 100001,
  tcpAck: 0,
  tcpWindow: 65535,
  icmpType: 8,
  icmpCode: 0,
  icmpId: 0x0400,
  icmpSeq: 1,
  dnsDomain: 'api.github.com',
  dnsQtype: 1,
  payloadMode: 'utf8',
  payloadText: 'GET / HTTP/1.1\r\nHost: example.com\r\n\r\n',
};

export const PACKET_BUILDER_PRESETS: Array<{
  id: string;
  label: string;
  patch: Partial<PacketBuilderConfig>;
}> = [
  {
    id: 'tcp-syn',
    label: 'TCP SYN 建连探测',
    patch: {
      kind: 'tcp',
      dstMac: '08:35:71:2E:49:13',
      dstPort: 443,
      tcpFlags: { syn: true, ack: false, fin: false, rst: false, psh: false, urg: false },
      payloadText: '',
    },
  },
  {
    id: 'tcp-rst',
    label: 'TCP RST 复位测试',
    patch: {
      kind: 'tcp',
      dstPort: 80,
      tcpFlags: { syn: false, ack: true, fin: false, rst: true, psh: false, urg: false },
      payloadText: '',
    },
  },
  {
    id: 'arp-who-has',
    label: 'ARP 广播探测 (Who-has)',
    patch: {
      kind: 'arp',
      dstMac: 'FF:FF:FF:FF:FF:FF',
      arpOp: 1,
      arpTargetMac: '00:00:00:00:00:00',
      srcIp: '192.168.1.100',
      dstIp: '192.168.1.1',
    },
  },
  {
    id: 'icmp-echo',
    label: 'ICMP Echo (Ping) + VLAN',
    patch: {
      kind: 'icmp',
      vlanId: 100,
      dstIp: '223.5.5.5',
      icmpType: 8,
      icmpCode: 0,
      payloadMode: 'utf8',
      payloadText: 'NetPulse-ICMP-Test-Payload-01234',
    },
  },
  {
    id: 'dns-query',
    label: 'DNS A 记录查询',
    patch: {
      kind: 'dns',
      dstIp: '223.5.5.5',
      dstPort: 53,
      dnsDomain: 'www.huawei.com',
      dnsQtype: 1,
    },
  },
  {
    id: 'udp-syslog',
    label: 'UDP Syslog 514 报文',
    patch: {
      kind: 'udp',
      dstPort: 514,
      payloadMode: 'utf8',
      payloadText: '<134>Dec 25 15:00:00 SW-CORE-01 %%01IFNET/4/LINK_STATE: Interface GE0/0/1 UP',
    },
  },
];

function parseMacBytes(raw: string): Uint8Array | null {
  const hex = raw.trim().replace(/[^0-9a-fA-F]/g, '');
  if (hex.length !== 12) return null;
  const out = new Uint8Array(6);
  for (let i = 0; i < 6; i++) out[i] = Number.parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return out;
}

function fmtMac(bytes: Uint8Array): string {
  return Array.from(bytes)
    .map((b) => b.toString(16).padStart(2, '0').toUpperCase())
    .join(':');
}

function ipToBytes(raw: string): Uint8Array | null {
  const n = parseIpv4(raw);
  if (n === null) return null;
  return new Uint8Array([(n >>> 24) & 255, (n >>> 16) & 255, (n >>> 8) & 255, n & 255]);
}

function bytesToHex(bytes: Uint8Array): string {
  let out = '';
  for (let i = 0; i < bytes.length; i++) {
    out += bytes[i].toString(16).padStart(2, '0');
  }
  return out;
}

/**
 * Standard RFC 1071 16-bit one's-complement Internet Checksum.
 */
export function rfc1071Checksum(data: Uint8Array): number {
  let sum = 0;
  for (let i = 0; i + 1 < data.length; i += 2) {
    sum += (data[i] << 8) | data[i + 1];
  }
  if (data.length % 2 === 1) {
    sum += data[data.length - 1] << 8;
  }
  while (sum >>> 16) {
    sum = (sum & 0xffff) + (sum >>> 16);
  }
  return (~sum) & 0xffff;
}

function transportPseudoChecksum(
  srcIp: Uint8Array,
  dstIp: Uint8Array,
  proto: number,
  l4Bytes: Uint8Array,
): number {
  const buf = new Uint8Array(12 + l4Bytes.length);
  buf.set(srcIp, 0);
  buf.set(dstIp, 4);
  buf[8] = 0;
  buf[9] = proto & 0xff;
  buf[10] = (l4Bytes.length >>> 8) & 0xff;
  buf[11] = l4Bytes.length & 0xff;
  buf.set(l4Bytes, 12);
  return rfc1071Checksum(buf);
}

function encodeDnsQueryPayload(domainRaw: string, qtype: number): Uint8Array {
  const labels = domainRaw
    .trim()
    .replace(/\.$/, '')
    .split('.')
    .filter(Boolean);
  const qnameParts: number[] = [];
  for (const lab of labels) {
    const enc = new TextEncoder().encode(lab).slice(0, 63);
    qnameParts.push(enc.length, ...enc);
  }
  qnameParts.push(0);

  const out = new Uint8Array(12 + qnameParts.length + 4);
  // TxID = 0x4E50 ("NP"), Flags = 0x0100 (Standard query RD=1), QDCOUNT = 1
  out[0] = 0x4e;
  out[1] = 0x50;
  out[2] = 0x01;
  out[3] = 0x00;
  out[4] = 0x00;
  out[5] = 0x01;
  out.set(qnameParts, 12);
  const tail = 12 + qnameParts.length;
  out[tail] = (qtype >>> 8) & 0xff;
  out[tail + 1] = qtype & 0xff;
  out[tail + 2] = 0x00;
  out[tail + 3] = 0x01; // IN
  return out;
}

function concatBytes(parts: Uint8Array[]): Uint8Array {
  const total = parts.reduce((acc, p) => acc + p.length, 0);
  const out = new Uint8Array(total);
  let off = 0;
  for (const p of parts) {
    out.set(p, off);
    off += p.length;
  }
  return out;
}

function buildErrorResult(msg: string): BuiltPacketResult {
  const emptySummary: SharkPacketSummary = {
    no: 1,
    tsMs: Date.now(),
    relSec: 0,
    src: '—',
    dst: '—',
    srcPort: null,
    dstPort: null,
    protocol: 'INVALID',
    length: 0,
    info: msg,
    expert: null,
    streamKey: null,
    tlsSni: null,
    dnsQuery: null,
  };
  return {
    bytes: new Uint8Array(0),
    rawHex: '',
    ipv4ChecksumHex: null,
    l4ChecksumHex: null,
    summary: emptySummary,
    detail: { summary: emptySummary, layers: [], rawHex: '', linkType: 1, origLen: 0 },
    error: msg,
  };
}

export function buildPacketFrame(cfg: PacketBuilderConfig, packetNo = 1, relSec = 0): BuiltPacketResult {
  const srcMac = parseMacBytes(cfg.srcMac);
  const dstMac = parseMacBytes(cfg.dstMac);
  if (!srcMac) return buildErrorResult(`源 MAC 格式无效：${cfg.srcMac}`);
  if (!dstMac) return buildErrorResult(`目的 MAC 格式无效：${cfg.dstMac}`);

  const srcIp = ipToBytes(cfg.srcIp);
  const dstIp = ipToBytes(cfg.dstIp);
  if (!srcIp) return buildErrorResult(`源 IPv4 格式无效：${cfg.srcIp}`);
  if (!dstIp) return buildErrorResult(`目的 IPv4 格式无效：${cfg.dstIp}`);

  const hasVlan = cfg.vlanId !== null && Number.isInteger(cfg.vlanId) && cfg.vlanId >= 1 && cfg.vlanId <= 4094;
  const innerEtherType = cfg.kind === 'arp' ? 0x0806 : 0x0800;

  // L2 Ethernet II (+ optional 802.1Q VLAN)
  const ethLen = hasVlan ? 18 : 14;
  const eth = new Uint8Array(ethLen);
  eth.set(dstMac, 0);
  eth.set(srcMac, 6);
  if (hasVlan) {
    eth[12] = 0x81;
    eth[13] = 0x00;
    const tci = cfg.vlanId! & 0x0fff;
    eth[14] = (tci >>> 8) & 0xff;
    eth[15] = tci & 0xff;
    eth[16] = (innerEtherType >>> 8) & 0xff;
    eth[17] = innerEtherType & 0xff;
  } else {
    eth[12] = (innerEtherType >>> 8) & 0xff;
    eth[13] = innerEtherType & 0xff;
  }

  const layers: SharkLayer[] = [];
  const ethFields: SharkField[] = [
    { label: '目的 MAC (Dst)', value: fmtMac(dstMac), startByte: 0, endByte: 6 },
    { label: '源 MAC (Src)', value: fmtMac(srcMac), startByte: 6, endByte: 12 },
    {
      label: 'EtherType',
      value: hasVlan
        ? `0x8100 (802.1Q VLAN ${cfg.vlanId}) → 0x${innerEtherType.toString(16).padStart(4, '0')}`
        : `0x${innerEtherType.toString(16).padStart(4, '0')} (${innerEtherType === 0x0806 ? 'ARP' : 'IPv4'})`,
      startByte: 12,
      endByte: ethLen,
    },
  ];
  layers.push({
    name: `Ethernet II, Src: ${fmtMac(srcMac)}, Dst: ${fmtMac(dstMac)}${hasVlan ? ` [VLAN ${cfg.vlanId}]` : ''}`,
    protoKey: 'eth',
    startByte: 0,
    endByte: ethLen,
    fields: ethFields,
  });

  // Case 1: ARP
  if (cfg.kind === 'arp') {
    const targetMac = parseMacBytes(cfg.arpTargetMac) ?? new Uint8Array(6);
    const arp = new Uint8Array(28);
    arp[0] = 0x00; arp[1] = 0x01; // HTYPE Ethernet
    arp[2] = 0x08; arp[3] = 0x00; // PTYPE IPv4
    arp[4] = 6; arp[5] = 4; // HLEN, PLEN
    arp[6] = 0x00; arp[7] = cfg.arpOp;
    arp.set(srcMac, 8);
    arp.set(srcIp, 14);
    arp.set(targetMac, 18);
    arp.set(dstIp, 24);

    const frame = concatBytes([eth, arp]);
    const o = ethLen;
    layers.push({
      name: `Address Resolution Protocol (${cfg.arpOp === 1 ? 'Request' : 'Reply'})`,
      protoKey: 'arp',
      startByte: o,
      endByte: o + 28,
      fields: [
        { label: '操作码 (Opcode)', value: cfg.arpOp === 1 ? '1 (ARP Request)' : '2 (ARP Reply)', startByte: o + 6, endByte: o + 8 },
        { label: '发送方 MAC', value: fmtMac(srcMac), startByte: o + 8, endByte: o + 14 },
        { label: '发送方 IP', value: cfg.srcIp, startByte: o + 14, endByte: o + 18 },
        { label: '目标 MAC', value: fmtMac(targetMac), startByte: o + 18, endByte: o + 24 },
        { label: '目标 IP', value: cfg.dstIp, startByte: o + 24, endByte: o + 28 },
      ],
    });

    const info =
      cfg.arpOp === 1
        ? `Who has ${cfg.dstIp}? Tell ${cfg.srcIp}`
        : `${cfg.srcIp} is at ${fmtMac(srcMac)}`;
    const rawHex = bytesToHex(frame);
    const summary: SharkPacketSummary = {
      no: packetNo,
      tsMs: Date.now(),
      relSec,
      src: cfg.srcIp,
      dst: cfg.dstIp,
      srcPort: null,
      dstPort: null,
      protocol: 'ARP',
      length: frame.length,
      info,
      expert: null,
      streamKey: null,
      tlsSni: null,
      dnsQuery: null,
    };
    return {
      bytes: frame,
      rawHex,
      ipv4ChecksumHex: null,
      l4ChecksumHex: null,
      summary,
      detail: { summary, layers, rawHex, linkType: 1, origLen: frame.length },
    };
  }

  // Payload bytes
  const payloadBytes =
    cfg.kind === 'dns'
      ? encodeDnsQueryPayload(cfg.dnsDomain || 'example.com', cfg.dnsQtype)
      : cfg.payloadMode === 'hex'
        ? hexStringToBytes(cfg.payloadText)
        : new TextEncoder().encode(cfg.payloadText);

  const l3Offset = ethLen;
  const ipProto = cfg.kind === 'icmp' ? 1 : cfg.kind === 'tcp' ? 6 : 17;
  let l4Bytes: Uint8Array;
  let l4ChecksumHex: string | null = null;
  let protoLabel = 'TCP';
  let info = '';
  let srcPort: number | null = null;
  let dstPort: number | null = null;
  let streamKey: string | null = null;
  let expert: string | null = null;
  let dnsQuery: string | null = null;

  const l4Offset = l3Offset + 20;
  let l4Layer: SharkLayer;

  if (cfg.kind === 'icmp') {
    protoLabel = 'ICMP';
    l4Bytes = new Uint8Array(8 + payloadBytes.length);
    l4Bytes[0] = cfg.icmpType & 0xff;
    l4Bytes[1] = cfg.icmpCode & 0xff;
    l4Bytes[4] = (cfg.icmpId >>> 8) & 0xff;
    l4Bytes[5] = cfg.icmpId & 0xff;
    l4Bytes[6] = (cfg.icmpSeq >>> 8) & 0xff;
    l4Bytes[7] = cfg.icmpSeq & 0xff;
    l4Bytes.set(payloadBytes, 8);
    const csum = rfc1071Checksum(l4Bytes);
    l4Bytes[2] = (csum >>> 8) & 0xff;
    l4Bytes[3] = csum & 0xff;
    l4ChecksumHex = `0x${csum.toString(16).padStart(4, '0').toUpperCase()}`;
    info = `Type=${cfg.icmpType} Code=${cfg.icmpCode} id=0x${cfg.icmpId.toString(16)} seq=${cfg.icmpSeq} (${payloadBytes.length}B)`;
    if (cfg.icmpType === 3 || cfg.icmpType === 11) expert = 'icmp_unreach';

    l4Layer = {
      name: `Internet Control Message Protocol (Type ${cfg.icmpType}, Code ${cfg.icmpCode})`,
      protoKey: 'icmp',
      startByte: l4Offset,
      endByte: l4Offset + l4Bytes.length,
      fields: [
        { label: 'Type / Code', value: `${cfg.icmpType} / ${cfg.icmpCode}`, startByte: l4Offset, endByte: l4Offset + 2 },
        { label: 'ICMP Checksum (自动计算)', value: l4ChecksumHex, startByte: l4Offset + 2, endByte: l4Offset + 4 },
        { label: 'Identifier / Sequence', value: `0x${cfg.icmpId.toString(16).padStart(4, '0')} / ${cfg.icmpSeq}`, startByte: l4Offset + 4, endByte: l4Offset + 8 },
        { label: 'Payload 长度', value: `${payloadBytes.length} bytes`, startByte: l4Offset + 8, endByte: l4Offset + l4Bytes.length },
      ],
    };
  } else if (cfg.kind === 'tcp') {
    protoLabel = 'TCP';
    srcPort = Math.min(65535, Math.max(0, Math.trunc(cfg.srcPort)));
    dstPort = Math.min(65535, Math.max(0, Math.trunc(cfg.dstPort)));
    const flagsByte =
      (cfg.tcpFlags.fin ? 0x01 : 0) |
      (cfg.tcpFlags.syn ? 0x02 : 0) |
      (cfg.tcpFlags.rst ? 0x04 : 0) |
      (cfg.tcpFlags.psh ? 0x08 : 0) |
      (cfg.tcpFlags.ack ? 0x10 : 0) |
      (cfg.tcpFlags.urg ? 0x20 : 0);

    l4Bytes = new Uint8Array(20 + payloadBytes.length);
    const dv = new DataView(l4Bytes.buffer);
    dv.setUint16(0, srcPort, false);
    dv.setUint16(2, dstPort, false);
    dv.setUint32(4, cfg.tcpSeq >>> 0, false);
    dv.setUint32(8, cfg.tcpAck >>> 0, false);
    l4Bytes[12] = 0x50; // Data Offset = 5 (20 bytes)
    l4Bytes[13] = flagsByte;
    dv.setUint16(14, Math.min(65535, Math.max(0, Math.trunc(cfg.tcpWindow))), false);
    l4Bytes.set(payloadBytes, 20);

    const csum = transportPseudoChecksum(srcIp, dstIp, 6, l4Bytes);
    dv.setUint16(16, csum, false);
    l4ChecksumHex = `0x${csum.toString(16).padStart(4, '0').toUpperCase()}`;

    const flagNames = [
      cfg.tcpFlags.syn && 'SYN',
      cfg.tcpFlags.ack && 'ACK',
      cfg.tcpFlags.psh && 'PSH',
      cfg.tcpFlags.fin && 'FIN',
      cfg.tcpFlags.rst && 'RST',
      cfg.tcpFlags.urg && 'URG',
    ].filter(Boolean);
    if (cfg.tcpFlags.rst) expert = 'rst';
    else if (cfg.tcpWindow === 0 && !cfg.tcpFlags.syn) expert = 'zero_window';

    info = `${srcPort} → ${dstPort} [${flagNames.join(', ') || 'NONE'}] Seq=${cfg.tcpSeq >>> 0} Ack=${cfg.tcpAck >>> 0} Win=${cfg.tcpWindow} Len=${payloadBytes.length}`;
    const [eA, eB] =
      `${cfg.srcIp}:${srcPort}` <= `${cfg.dstIp}:${dstPort}`
        ? [`${cfg.srcIp}:${srcPort}`, `${cfg.dstIp}:${dstPort}`]
        : [`${cfg.dstIp}:${dstPort}`, `${cfg.srcIp}:${srcPort}`];
    streamKey = `tcp|${eA}<->${eB}`;

    l4Layer = {
      name: `Transmission Control Protocol, Src Port: ${srcPort}, Dst Port: ${dstPort}`,
      protoKey: 'tcp',
      startByte: l4Offset,
      endByte: l4Offset + 20,
      fields: [
        { label: '源端口 (Src Port)', value: String(srcPort), startByte: l4Offset, endByte: l4Offset + 2 },
        { label: '目的端口 (Dst Port)', value: String(dstPort), startByte: l4Offset + 2, endByte: l4Offset + 4 },
        { label: '序列号 (Seq)', value: String(cfg.tcpSeq >>> 0), startByte: l4Offset + 4, endByte: l4Offset + 8 },
        { label: '确认号 (Ack)', value: String(cfg.tcpAck >>> 0), startByte: l4Offset + 8, endByte: l4Offset + 12 },
        { label: 'TCP Flags', value: `0x${flagsByte.toString(16).padStart(2, '0')} [${flagNames.join(', ') || 'NONE'}]`, startByte: l4Offset + 13, endByte: l4Offset + 14 },
        { label: '窗口大小 (Window)', value: String(cfg.tcpWindow), startByte: l4Offset + 14, endByte: l4Offset + 16 },
        { label: 'TCP Checksum (伪首部自动计算)', value: l4ChecksumHex, startByte: l4Offset + 16, endByte: l4Offset + 18 },
      ],
    };
  } else {
    // UDP or DNS
    protoLabel = cfg.kind === 'dns' ? 'DNS' : 'UDP';
    srcPort = Math.min(65535, Math.max(0, Math.trunc(cfg.srcPort)));
    dstPort = cfg.kind === 'dns' ? 53 : Math.min(65535, Math.max(0, Math.trunc(cfg.dstPort)));
    const udpLen = 8 + payloadBytes.length;
    l4Bytes = new Uint8Array(udpLen);
    const dv = new DataView(l4Bytes.buffer);
    dv.setUint16(0, srcPort, false);
    dv.setUint16(2, dstPort, false);
    dv.setUint16(4, udpLen, false);
    l4Bytes.set(payloadBytes, 8);

    const csum = transportPseudoChecksum(srcIp, dstIp, 17, l4Bytes);
    dv.setUint16(6, csum === 0 ? 0xffff : csum, false);
    l4ChecksumHex = `0x${(csum === 0 ? 0xffff : csum).toString(16).padStart(4, '0').toUpperCase()}`;

    const qtypeName =
      cfg.dnsQtype === 1 ? 'A' : cfg.dnsQtype === 28 ? 'AAAA' : cfg.dnsQtype === 15 ? 'MX' : cfg.dnsQtype === 16 ? 'TXT' : 'CNAME';
    if (cfg.kind === 'dns') {
      dnsQuery = cfg.dnsDomain.trim() || 'example.com';
      info = `Standard query 0x4e50 ${qtypeName} ${dnsQuery}`;
    } else {
      info = `${srcPort} → ${dstPort} Len=${payloadBytes.length}`;
    }
    const [eA, eB] =
      `${cfg.srcIp}:${srcPort}` <= `${cfg.dstIp}:${dstPort}`
        ? [`${cfg.srcIp}:${srcPort}`, `${cfg.dstIp}:${dstPort}`]
        : [`${cfg.dstIp}:${dstPort}`, `${cfg.srcIp}:${srcPort}`];
    streamKey = `udp|${eA}<->${eB}`;

    l4Layer = {
      name: `User Datagram Protocol, Src Port: ${srcPort}, Dst Port: ${dstPort}`,
      protoKey: 'udp',
      startByte: l4Offset,
      endByte: l4Offset + 8,
      fields: [
        { label: '源端口 (Src Port)', value: String(srcPort), startByte: l4Offset, endByte: l4Offset + 2 },
        { label: '目的端口 (Dst Port)', value: String(dstPort), startByte: l4Offset + 2, endByte: l4Offset + 4 },
        { label: 'UDP 长度', value: `${udpLen} bytes`, startByte: l4Offset + 4, endByte: l4Offset + 6 },
        { label: 'UDP Checksum (伪首部自动计算)', value: l4ChecksumHex, startByte: l4Offset + 6, endByte: l4Offset + 8 },
      ],
    };
  }

  // L3 IPv4 Header (20 bytes)
  const ipTotalLen = 20 + l4Bytes.length;
  const ip = new Uint8Array(20);
  const ipDv = new DataView(ip.buffer);
  ip[0] = 0x45; // IPv4, IHL=5
  ip[1] = 0x00;
  ipDv.setUint16(2, ipTotalLen, false);
  ipDv.setUint16(4, cfg.ipId & 0xffff, false);
  ipDv.setUint16(6, 0x4000, false); // DF=1
  ip[8] = Math.min(255, Math.max(1, Math.trunc(cfg.ttl)));
  ip[9] = ipProto;
  ip.set(srcIp, 12);
  ip.set(dstIp, 16);
  const ipCsum = rfc1071Checksum(ip);
  ipDv.setUint16(10, ipCsum, false);
  const ipv4ChecksumHex = `0x${ipCsum.toString(16).padStart(4, '0').toUpperCase()}`;

  layers.push({
    name: `Internet Protocol Version 4, Src: ${cfg.srcIp}, Dst: ${cfg.dstIp}`,
    protoKey: 'ipv4',
    startByte: l3Offset,
    endByte: l3Offset + 20,
    fields: [
      { label: '版本 / 首部长度', value: 'IPv4 / 20 bytes', startByte: l3Offset, endByte: l3Offset + 1 },
      { label: '总长度 (Total Length)', value: `${ipTotalLen} bytes`, startByte: l3Offset + 2, endByte: l3Offset + 4 },
      { label: '标识 (Identification)', value: `0x${(cfg.ipId & 0xffff).toString(16).padStart(4, '0')}`, startByte: l3Offset + 4, endByte: l3Offset + 6 },
      { label: 'TTL / Protocol', value: `TTL=${ip[8]} · Proto=${ipProto} (${protoLabel})`, startByte: l3Offset + 8, endByte: l3Offset + 10 },
      { label: 'IPv4 Header Checksum (自动计算)', value: ipv4ChecksumHex, startByte: l3Offset + 10, endByte: l3Offset + 12 },
      { label: '源 IP (Src)', value: cfg.srcIp, startByte: l3Offset + 12, endByte: l3Offset + 16 },
      { label: '目的 IP (Dst)', value: cfg.dstIp, startByte: l3Offset + 16, endByte: l3Offset + 20 },
    ],
  });
  layers.push(l4Layer);

  if (cfg.kind === 'dns') {
    layers.push({
      name: `Domain Name System (Query: ${dnsQuery})`,
      protoKey: 'dns',
      startByte: l4Offset + 8,
      endByte: l4Offset + l4Bytes.length,
      fields: [
        { label: 'Transaction ID', value: '0x4E50', startByte: l4Offset + 8, endByte: l4Offset + 10 },
        { label: 'Flags', value: '0x0100 (Standard query, RD=1)', startByte: l4Offset + 10, endByte: l4Offset + 12 },
        { label: 'Query Name', value: dnsQuery ?? '', startByte: l4Offset + 20, endByte: l4Offset + l4Bytes.length - 4 },
      ],
    });
  } else if (payloadBytes.length > 0 && cfg.kind !== 'icmp') {
    const pStart = cfg.kind === 'tcp' ? l4Offset + 20 : l4Offset + 8;
    layers.push({
      name: `Application Payload (${payloadBytes.length} bytes)`,
      protoKey: 'data',
      startByte: pStart,
      endByte: pStart + payloadBytes.length,
      fields: [
        {
          label: '载荷预览',
          value: new TextDecoder('utf-8', { fatal: false }).decode(payloadBytes).slice(0, 120),
          startByte: pStart,
          endByte: pStart + payloadBytes.length,
        },
      ],
    });
  }

  const frame = concatBytes([eth, ip, l4Bytes]);
  const rawHex = bytesToHex(frame);
  const summary: SharkPacketSummary = {
    no: packetNo,
    tsMs: Date.now(),
    relSec,
    src: cfg.srcIp,
    dst: cfg.dstIp,
    srcPort,
    dstPort,
    protocol: protoLabel,
    length: frame.length,
    info,
    expert,
    streamKey,
    tlsSni: null,
    dnsQuery,
  };

  return {
    bytes: frame,
    rawHex,
    ipv4ChecksumHex,
    l4ChecksumHex,
    summary,
    detail: { summary, layers, rawHex, linkType: 1, origLen: frame.length },
  };
}

/**
 * Encodes one or more raw Ethernet frames into a valid standard libpcap (.pcap) binary file
 * readable by Wireshark, Colasoft Capsa, tcpdump, and NetPulse Shark.
 */
export function buildPcapFileBytes(
  frames: Array<{ bytes: Uint8Array; tsSec?: number; tsUsec?: number }>,
): Uint8Array {
  const globalHeader = new Uint8Array(24);
  const gDv = new DataView(globalHeader.buffer);
  gDv.setUint32(0, 0xa1b2c3d4, true); // standard LE pcap magic
  gDv.setUint16(4, 2, true); // major 2
  gDv.setUint16(6, 4, true); // minor 4
  gDv.setInt32(8, 0, true); // thiszone
  gDv.setUint32(12, 0, true); // sigfigs
  gDv.setUint32(16, 65535, true); // snaplen
  gDv.setUint32(20, 1, true); // LINKTYPE_ETHERNET

  const nowSec = Math.floor(Date.now() / 1000);
  const chunks: Uint8Array[] = [globalHeader];
  frames.forEach((f, idx) => {
    const rec = new Uint8Array(16);
    const rDv = new DataView(rec.buffer);
    rDv.setUint32(0, f.tsSec ?? nowSec, true);
    rDv.setUint32(4, f.tsUsec ?? idx * 12_500, true);
    rDv.setUint32(8, f.bytes.length, true);
    rDv.setUint32(12, f.bytes.length, true);
    chunks.push(rec, f.bytes);
  });
  return concatBytes(chunks);
}

/**
 * Builds a realistic multi-protocol troubleshooting sample capture so users in both
 * Web Preview and Desktop can immediately test Colasoft Expert Diagnosis, Matrix, and Stream Timeline.
 */
export function buildColasoftDemoCapture(): {
  packets: SharkPacketSummary[];
  details: Record<number, SharkPacketDetail>;
} {
  const specs: Array<{
    relSec: number;
    cfg: Partial<PacketBuilderConfig>;
    override?: Partial<SharkPacketSummary>;
  }> = [
    { relSec: 0.0, cfg: { kind: 'arp', dstMac: 'FF:FF:FF:FF:FF:FF', srcIp: '10.10.100.12', dstIp: '10.10.100.1', arpOp: 1 } },
    { relSec: 0.002, cfg: { kind: 'arp', srcMac: '08:35:71:2E:49:13', dstMac: 'A4:83:E7:11:22:33', srcIp: '10.10.100.1', dstIp: '10.10.100.12', arpOp: 2, arpTargetMac: 'A4:83:E7:11:22:33' } },
    { relSec: 0.015, cfg: { kind: 'dns', srcIp: '10.10.100.12', dstIp: '223.5.5.5', dnsDomain: 'api.github.com', dnsQtype: 1 } },
    { relSec: 0.032, cfg: { kind: 'dns', srcIp: '10.10.100.12', dstIp: '223.5.5.5', dnsDomain: 'legacy-erp.internal', dnsQtype: 1 }, override: { info: 'Standard query response 0x4e50 NXDOMAIN legacy-erp.internal', expert: 'dns_error' } },
    { relSec: 0.05, cfg: { kind: 'tcp', srcIp: '10.10.100.12', dstIp: '10.20.1.50', srcPort: 52100, dstPort: 443, tcpFlags: { syn: true, ack: false, fin: false, rst: false, psh: false, urg: false }, tcpSeq: 1000, tcpAck: 0, payloadText: '' } },
    { relSec: 0.072, cfg: { kind: 'tcp', srcIp: '10.20.1.50', dstIp: '10.10.100.12', srcPort: 443, dstPort: 52100, tcpFlags: { syn: true, ack: true, fin: false, rst: false, psh: false, urg: false }, tcpSeq: 5000, tcpAck: 1001, payloadText: '' } },
    { relSec: 0.074, cfg: { kind: 'tcp', srcIp: '10.10.100.12', dstIp: '10.20.1.50', srcPort: 52100, dstPort: 443, tcpFlags: { syn: false, ack: true, fin: false, rst: false, psh: true, urg: false }, tcpSeq: 1001, tcpAck: 5001, payloadText: 'TLSv1.3 ClientHello SNI=api.github.com' }, override: { protocol: 'TLSv1.3', tlsSni: 'api.github.com', info: 'Client Hello (SNI=api.github.com)' } },
    { relSec: 0.295, cfg: { kind: 'tcp', srcIp: '10.10.100.12', dstIp: '10.20.1.50', srcPort: 52100, dstPort: 443, tcpFlags: { syn: false, ack: true, fin: false, rst: false, psh: true, urg: false }, tcpSeq: 1001, tcpAck: 5001, payloadText: 'POST /v1/orders HTTP/1.1 [Retransmission]' }, override: { length: 1380, expert: 'retransmission', info: '52100 → 443 [PSH, ACK] TCP Retransmission Seq=1001 Len=1326' } },
    { relSec: 0.308, cfg: { kind: 'tcp', srcIp: '10.20.1.50', dstIp: '10.10.100.12', srcPort: 443, dstPort: 52100, tcpFlags: { syn: false, ack: true, fin: false, rst: false, psh: false, urg: false }, tcpSeq: 5001, tcpAck: 1001, tcpWindow: 0, payloadText: '' }, override: { expert: 'zero_window', info: '443 → 52100 [ACK] TCP ZeroWindow Win=0' } },
    { relSec: 0.321, cfg: { kind: 'tcp', srcIp: '10.10.100.12', dstIp: '10.20.1.50', srcPort: 52100, dstPort: 443, tcpFlags: { syn: false, ack: true, fin: false, rst: false, psh: false, urg: false }, tcpSeq: 2327, tcpAck: 5001, payloadText: '' }, override: { expert: 'dup_ack', info: '52100 → 443 [TCP Dup ACK 7#1] Ack=5001' } },
    { relSec: 0.41, cfg: { kind: 'tcp', srcIp: '10.10.100.25', dstIp: '10.20.1.88', srcPort: 49812, dstPort: 3306, tcpFlags: { syn: false, ack: true, fin: false, rst: true, psh: false, urg: false }, payloadText: '' }, override: { expert: 'rst', info: '49812 → 3306 [RST, ACK] Connection reset by firewall' } },
    { relSec: 0.45, cfg: { kind: 'icmp', srcIp: '10.10.100.1', dstIp: '10.10.100.12', icmpType: 3, icmpCode: 13, payloadText: 'Admin Prohibited' }, override: { expert: 'icmp_unreach', info: 'Destination unreachable (Communication administratively filtered)' } },
    { relSec: 0.51, cfg: { kind: 'udp', srcIp: '10.10.100.12', dstIp: '10.20.1.200', srcPort: 51400, dstPort: 514, payloadText: '<134>SW-CORE-01 IFNET GE0/0/1 UP' }, override: { protocol: 'SYSLOG' } },
  ];

  const packets: SharkPacketSummary[] = [];
  const details: Record<number, SharkPacketDetail> = {};

  specs.forEach((sp, i) => {
    const no = i + 1;
    const built = buildPacketFrame({ ...DEFAULT_PACKET_CONFIG, ...sp.cfg }, no, sp.relSec);
    const mergedSummary: SharkPacketSummary = {
      ...built.summary,
      ...(sp.override ?? {}),
      no,
      relSec: sp.relSec,
    };
    packets.push(mergedSummary);
    details[no] = {
      ...built.detail,
      summary: mergedSummary,
    };
  });

  return { packets, details };
}

/**
 * Parses an existing captured raw Ethernet II frame hex string back into an editable
 * `PacketBuilderConfig` so engineers can clone a real captured packet, tweak fields,
 * auto-recompute IPv4/L4 checksums, and re-inject it onto the wire.
 */
export function parseRawHexToPacketConfig(rawHex: string): PacketBuilderConfig | null {
  const bytes = hexStringToBytes(rawHex);
  if (bytes.length < 14) return null;

  const dstMac = fmtMac(bytes.subarray(0, 6));
  const srcMac = fmtMac(bytes.subarray(6, 12));
  let offset = 12;
  let vlanId: number | null = null;
  let ethType = (bytes[offset] << 8) | bytes[offset + 1];
  offset += 2;
  if (ethType === 0x8100 && bytes.length >= offset + 4) {
    vlanId = ((bytes[offset] << 8) | bytes[offset + 1]) & 0x0fff;
    ethType = (bytes[offset + 2] << 8) | bytes[offset + 3];
    offset += 4;
  }

  const base: PacketBuilderConfig = {
    ...DEFAULT_PACKET_CONFIG,
    srcMac,
    dstMac,
    vlanId,
  };

  if (ethType === 0x0806 && bytes.length >= offset + 28) {
    const op = (bytes[offset + 6] << 8) | bytes[offset + 7];
    const senderIp = `${bytes[offset + 14]}.${bytes[offset + 15]}.${bytes[offset + 16]}.${bytes[offset + 17]}`;
    const targetMac = fmtMac(bytes.subarray(offset + 18, offset + 24));
    const targetIp = `${bytes[offset + 24]}.${bytes[offset + 25]}.${bytes[offset + 26]}.${bytes[offset + 27]}`;
    return {
      ...base,
      kind: 'arp',
      arpOp: op === 2 ? 2 : 1,
      srcIp: senderIp,
      dstIp: targetIp,
      arpTargetMac: targetMac,
    };
  }

  if (ethType !== 0x0800 || bytes.length < offset + 20) return null;
  const ihl = (bytes[offset] & 0x0f) * 4;
  if (ihl < 20 || bytes.length < offset + ihl) return null;
  const ttl = bytes[offset + 8];
  const proto = bytes[offset + 9];
  const srcIp = `${bytes[offset + 12]}.${bytes[offset + 13]}.${bytes[offset + 14]}.${bytes[offset + 15]}`;
  const dstIp = `${bytes[offset + 16]}.${bytes[offset + 17]}.${bytes[offset + 18]}.${bytes[offset + 19]}`;
  const l4 = offset + ihl;

  const toPayload = (slice: Uint8Array): { mode: 'utf8' | 'hex'; text: string } => {
    if (slice.length === 0) return { mode: 'utf8', text: '' };
    const printable = slice.every((b) => (b >= 32 && b <= 126) || b === 10 || b === 13 || b === 9);
    if (printable) return { mode: 'utf8', text: new TextDecoder().decode(slice) };
    return { mode: 'hex', text: bytesToHex(slice) };
  };

  if (proto === 1 && bytes.length >= l4 + 8) {
    const pl = toPayload(bytes.subarray(l4 + 8));
    return {
      ...base,
      kind: 'icmp',
      srcIp,
      dstIp,
      ttl,
      icmpType: bytes[l4],
      icmpCode: bytes[l4 + 1],
      payloadMode: pl.mode,
      payloadText: pl.text,
    };
  }

  if (proto === 6 && bytes.length >= l4 + 20) {
    const dv = new DataView(bytes.buffer, bytes.byteOffset + l4, bytes.length - l4);
    const srcPort = dv.getUint16(0, false);
    const dstPort = dv.getUint16(2, false);
    const tcpSeq = dv.getUint32(4, false);
    const tcpAck = dv.getUint32(8, false);
    const dataOff = ((bytes[l4 + 12] >>> 4) & 0x0f) * 4;
    const flags = bytes[l4 + 13];
    const tcpWindow = dv.getUint16(14, false);
    const plStart = l4 + Math.max(20, dataOff);
    const pl = toPayload(plStart < bytes.length ? bytes.subarray(plStart) : new Uint8Array(0));
    return {
      ...base,
      kind: 'tcp',
      srcIp,
      dstIp,
      ttl,
      srcPort,
      dstPort,
      tcpSeq,
      tcpAck,
      tcpWindow,
      tcpFlags: {
        fin: Boolean(flags & 0x01),
        syn: Boolean(flags & 0x02),
        rst: Boolean(flags & 0x04),
        psh: Boolean(flags & 0x08),
        ack: Boolean(flags & 0x10),
        urg: Boolean(flags & 0x20),
      },
      payloadMode: pl.mode,
      payloadText: pl.text,
    };
  }

  if (proto === 17 && bytes.length >= l4 + 8) {
    const dv = new DataView(bytes.buffer, bytes.byteOffset + l4, bytes.length - l4);
    const srcPort = dv.getUint16(0, false);
    const dstPort = dv.getUint16(2, false);
    const pl = toPayload(bytes.subarray(l4 + 8));
    return {
      ...base,
      kind: 'udp',
      srcIp,
      dstIp,
      ttl,
      srcPort,
      dstPort,
      payloadMode: pl.mode,
      payloadText: pl.text,
    };
  }

  return null;
}

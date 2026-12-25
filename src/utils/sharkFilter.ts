import type { SharkPacketSummary } from '../services/nativeBridge';

export interface SharkStatsSummary {
  total: number;
  anomalyCount: number;
  protocols: Array<{ protocol: string; count: number; pct: number }>;
  topTalkers: Array<{ endpoint: string; packets: number; bytes: number }>;
  uniqueSnis: string[];
}

function matchAtom(pkt: SharkPacketSummary, rawToken: string): boolean {
  let neg = false;
  let token = rawToken.trim();
  if (!token) return true;
  if (token.startsWith('!') || token.toLowerCase().startsWith('not ')) {
    neg = true;
    token = token.startsWith('!') ? token.slice(1).trim() : token.slice(4).trim();
  }
  const hit = evalPositiveAtom(pkt, token);
  return neg ? !hit : hit;
}

function evalPositiveAtom(pkt: SharkPacketSummary, raw: string): boolean {
  const s = raw.trim();
  if (!s) return true;
  const low = s.toLowerCase();
  const proto = pkt.protocol.toLowerCase();

  // Exact anomaly / expert shorthands
  if (low === 'expert' || low === 'error' || low === 'anomaly') {
    return pkt.expert !== null;
  }
  if (low === 'tcp.rst' || low === 'rst') return pkt.expert === 'rst';
  if (low === 'tcp.retrans' || low === 'retrans' || low === 'tcp.analysis.retransmission') {
    return pkt.expert === 'retransmission';
  }
  if (low === 'tcp.dup_ack' || low === 'dup_ack') return pkt.expert === 'dup_ack';
  if (low === 'tcp.zero_window' || low === 'zero_window') return pkt.expert === 'zero_window';
  if (low === 'dns.err' || low === 'dns.error') return pkt.expert === 'dns_error';

  // Field equality / contains expressions: `field == val`, `field != val`, `field contains val`
  const eqMatch = /^([a-z0-9._]+)\s*(==|!=|contains)\s*(.+)$/i.exec(s);
  if (eqMatch) {
    const field = eqMatch[1].toLowerCase();
    const op = eqMatch[2].toLowerCase();
    const val = eqMatch[3].trim().replace(/^["']|["']$/g, '').toLowerCase();
    const check = (candidate: string | number | null | undefined): boolean => {
      if (candidate === null || candidate === undefined) return false;
      const c = String(candidate).toLowerCase();
      if (op === '==') return c === val;
      if (op === '!=') return c !== val;
      return c.includes(val);
    };

    switch (field) {
      case 'ip':
      case 'ip.addr':
      case 'host':
        return op === '!='
          ? pkt.src.toLowerCase() !== val && pkt.dst.toLowerCase() !== val
          : check(pkt.src) || check(pkt.dst);
      case 'ip.src':
      case 'src':
        return check(pkt.src);
      case 'ip.dst':
      case 'dst':
        return check(pkt.dst);
      case 'port':
      case 'tcp.port':
      case 'udp.port':
        if (field === 'tcp.port' && !pkt.streamKey?.startsWith('tcp|')) return false;
        if (field === 'udp.port' && !pkt.streamKey?.startsWith('udp|')) return false;
        return op === '!='
          ? String(pkt.srcPort ?? '') !== val && String(pkt.dstPort ?? '') !== val
          : check(pkt.srcPort) || check(pkt.dstPort);
      case 'src.port':
      case 'tcp.srcport':
      case 'udp.srcport':
        return check(pkt.srcPort);
      case 'dst.port':
      case 'tcp.dstport':
      case 'udp.dstport':
        return check(pkt.dstPort);
      case 'proto':
      case 'protocol':
        return check(pkt.protocol);
      case 'sni':
      case 'tls.sni':
      case 'tls.handshake.extensions_server_name':
        return check(pkt.tlsSni);
      case 'dns.qry':
      case 'dns.qry.name':
        return check(pkt.dnsQuery);
      case 'stream':
        return check(pkt.streamKey);
      case 'info':
        return check(pkt.info);
      default:
        return false;
    }
  }

  // `contains <text>`
  if (low.startsWith('contains ')) {
    const kw = low.slice(9).trim().replace(/^["']|["']$/g, '');
    return (
      pkt.info.toLowerCase().includes(kw) ||
      pkt.src.toLowerCase().includes(kw) ||
      pkt.dst.toLowerCase().includes(kw) ||
      (pkt.tlsSni?.toLowerCase().includes(kw) ?? false) ||
      (pkt.dnsQuery?.toLowerCase().includes(kw) ?? false)
    );
  }

  // Protocol keyword shortcuts
  if (low === 'tcp') return proto === 'tcp' || (pkt.streamKey?.startsWith('tcp|') ?? false);
  if (low === 'udp') return proto === 'udp' || (pkt.streamKey?.startsWith('udp|') ?? false);
  if (low === 'tls' || low === 'ssl') return proto.startsWith('tls') || proto.startsWith('ssl');
  if (low === 'dns') return proto === 'dns' || proto === 'mdns';
  if (['http', 'arp', 'lldp', 'icmp', 'icmpv6', 'dhcp', 'ssh', 'telnet', 'snmp', 'syslog', 'quic'].includes(low)) {
    return proto === low;
  }

  // Generic substring match across key summary columns
  return (
    proto.includes(low) ||
    pkt.src.toLowerCase().includes(low) ||
    pkt.dst.toLowerCase().includes(low) ||
    String(pkt.srcPort ?? '') === low ||
    String(pkt.dstPort ?? '') === low ||
    pkt.info.toLowerCase().includes(low) ||
    (pkt.tlsSni?.toLowerCase().includes(low) ?? false) ||
    (pkt.dnsQuery?.toLowerCase().includes(low) ?? false)
  );
}

/**
 * Evaluates a Wireshark-style display filter expression against a captured packet summary.
 * Supports `||` / `or` disjunctions of `&&` / `and` conjunctions, `!` negation,
 * protocol shorthands (`tcp`, `dns`, `tls`, `lldp`, `arp`, `tcp.rst`, `tcp.retrans`),
 * and field expressions (`ip == 10.0.0.1`, `port == 443`, `sni contains github`).
 */
export function matchesSharkFilter(pkt: SharkPacketSummary, expr: string): boolean {
  const trimmed = expr.trim();
  if (!trimmed) return true;
  const orBranches = trimmed.split(/\s*(?:\|\||\bor\b)\s*/i).filter(Boolean);
  if (orBranches.length === 0) return true;

  return orBranches.some((branch) => {
    const andTerms = branch.split(/\s*(?:&&|\band\b)\s*/i).filter(Boolean);
    return andTerms.every((term) => matchAtom(pkt, term));
  });
}

export function summarizeSharkPackets(packets: SharkPacketSummary[]): SharkStatsSummary {
  const protoCounts = new Map<string, number>();
  const talkers = new Map<string, { packets: number; bytes: number }>();
  const sniSet = new Set<string>();
  let anomalyCount = 0;

  for (const p of packets) {
    if (p.expert) anomalyCount += 1;
    protoCounts.set(p.protocol, (protoCounts.get(p.protocol) ?? 0) + 1);
    if (p.tlsSni) sniSet.add(p.tlsSni);
    for (const ep of [p.src, p.dst]) {
      if (!ep || ep === '—') continue;
      const prev = talkers.get(ep) ?? { packets: 0, bytes: 0 };
      prev.packets += 1;
      prev.bytes += p.length;
      talkers.set(ep, prev);
    }
  }

  const total = packets.length;
  const protocols = Array.from(protoCounts.entries())
    .map(([protocol, count]) => ({
      protocol,
      count,
      pct: total > 0 ? Math.round((count / total) * 1000) / 10 : 0,
    }))
    .sort((a, b) => b.count - a.count)
    .slice(0, 8);

  const topTalkers = Array.from(talkers.entries())
    .map(([endpoint, v]) => ({ endpoint, ...v }))
    .sort((a, b) => b.bytes - a.bytes)
    .slice(0, 6);

  return {
    total,
    anomalyCount,
    protocols,
    topTalkers,
    uniqueSnis: Array.from(sniSet).slice(0, 12),
  };
}

// ---------------------------------------------------------------------------
// Colasoft Capsa-inspired macro traffic health diagnosis, matrix, sessions,
// stream latency timeline, and Chinese Markdown report generation.
// ---------------------------------------------------------------------------

export interface SharkDiagnosisFinding {
  id: string;
  severity: 'err' | 'warn' | 'info';
  title: string;
  count: number;
  ratioPct: number;
  filterExpr: string;
  cause: string;
  advice: string;
}

export interface SharkConversationRow {
  pairKey: string;
  endpointA: string;
  endpointB: string;
  packets: number;
  bytes: number;
  anomalies: number;
  topProto: string;
  filterExpr: string;
}

export interface SharkMatrixCell {
  src: string;
  dst: string;
  packets: number;
  bytes: number;
  anomalies: number;
}

export interface SharkMatrixData {
  nodes: string[];
  cells: Record<string, SharkMatrixCell>;
  maxBytes: number;
}

export interface SharkColasoftReport {
  totalPackets: number;
  totalBytes: number;
  durationSec: number;
  avgPps: number;
  avgBps: number;
  healthScore: number;
  grade: '健康' | '轻度异常' | '存在瓶颈' | '严重告警';
  gradeTone: 'ok' | 'accent' | 'warn' | 'err';
  findings: SharkDiagnosisFinding[];
  conversations: SharkConversationRow[];
  matrix: SharkMatrixData;
  protocols: Array<{ protocol: string; count: number; bytes: number; pct: number }>;
}

export interface SharkTimelinePoint {
  no: number;
  relSec: number;
  deltaMs: number;
  src: string;
  dst: string;
  length: number;
  protocol: string;
  expert: string | null;
  info: string;
}

export interface SharkStreamTimeline {
  streamKey: string;
  packetCount: number;
  durationMs: number;
  maxGapMs: number;
  maxGapPacketNo: number | null;
  avgGapMs: number;
  anomalyCount: number;
  points: SharkTimelinePoint[];
}

export function analyzeSharkColasoft(packets: SharkPacketSummary[]): SharkColasoftReport {
  const totalPackets = packets.length;
  let totalBytes = 0;
  let minSec = Number.POSITIVE_INFINITY;
  let maxSec = 0;

  let retrans = 0;
  let dupAck = 0;
  let rst = 0;
  let zeroWin = 0;
  let dnsErr = 0;
  let icmpUnreach = 0;
  let arpCount = 0;
  let synOnlyCount = 0;

  const protoMap = new Map<string, { count: number; bytes: number }>();
  const nodeBytes = new Map<string, number>();
  const dirCells = new Map<string, SharkMatrixCell>();
  const convMap = new Map<
    string,
    { endpointA: string; endpointB: string; packets: number; bytes: number; anomalies: number; protos: Map<string, number> }
  >();

  for (const p of packets) {
    totalBytes += p.length;
    if (p.relSec < minSec) minSec = p.relSec;
    if (p.relSec > maxSec) maxSec = p.relSec;

    if (p.expert === 'retransmission') retrans += 1;
    else if (p.expert === 'dup_ack') dupAck += 1;
    else if (p.expert === 'rst') rst += 1;
    else if (p.expert === 'zero_window') zeroWin += 1;
    else if (p.expert === 'dns_error') dnsErr += 1;
    else if (p.expert === 'icmp_unreach') icmpUnreach += 1;

    const upProto = p.protocol.toUpperCase();
    if (upProto === 'ARP') arpCount += 1;
    if (/\bSYN\b/.test(p.info) && !/\bACK\b/.test(p.info)) synOnlyCount += 1;

    const pm = protoMap.get(p.protocol) ?? { count: 0, bytes: 0 };
    pm.count += 1;
    pm.bytes += p.length;
    protoMap.set(p.protocol, pm);

    const srcValid = p.src && p.src !== '—';
    const dstValid = p.dst && p.dst !== '—';
    if (srcValid) nodeBytes.set(p.src, (nodeBytes.get(p.src) ?? 0) + p.length);
    if (dstValid) nodeBytes.set(p.dst, (nodeBytes.get(p.dst) ?? 0) + p.length);

    if (srcValid && dstValid) {
      const dirKey = `${p.src}|${p.dst}`;
      const cell = dirCells.get(dirKey) ?? { src: p.src, dst: p.dst, packets: 0, bytes: 0, anomalies: 0 };
      cell.packets += 1;
      cell.bytes += p.length;
      if (p.expert) cell.anomalies += 1;
      dirCells.set(dirKey, cell);

      const [a, b] = p.src <= p.dst ? [p.src, p.dst] : [p.dst, p.src];
      const pairKey = `${a}<->${b}`;
      let conv = convMap.get(pairKey);
      if (!conv) {
        conv = { endpointA: a, endpointB: b, packets: 0, bytes: 0, anomalies: 0, protos: new Map() };
        convMap.set(pairKey, conv);
      }
      conv.packets += 1;
      conv.bytes += p.length;
      if (p.expert) conv.anomalies += 1;
      conv.protos.set(p.protocol, (conv.protos.get(p.protocol) ?? 0) + 1);
    }
  }

  const durationSec = totalPackets > 1 && Number.isFinite(minSec) ? Math.max(0.001, maxSec - minSec) : 0;
  const avgPps = durationSec > 0 ? totalPackets / durationSec : totalPackets;
  const avgBps = durationSec > 0 ? (totalBytes * 8) / durationSec : totalBytes * 8;

  const pct = (n: number) => (totalPackets > 0 ? Math.round((n / totalPackets) * 1000) / 10 : 0);

  const findings: SharkDiagnosisFinding[] = [];
  let penalty = 0;

  if (retrans > 0) {
    const r = pct(retrans);
    const sev = r >= 3 || retrans >= 20 ? 'err' : 'warn';
    penalty += sev === 'err' ? 25 : 12;
    findings.push({
      id: 'retrans',
      severity: sev,
      title: '检测到 TCP 重传报文',
      count: retrans,
      ratioPct: r,
      filterExpr: 'tcp.retrans',
      cause: '链路存在丢包、交换机接口错包/拥塞队列溢出、光衰过大，或中间防火墙超时丢弃会话。',
      advice: '点击过滤重传流，结合交换机接口 CRC/Discard 计数与 MTR 丢包跳定位具体物理或路由瓶颈。',
    });
  }

  if (zeroWin > 0) {
    const r = pct(zeroWin);
    penalty += 22;
    findings.push({
      id: 'zero_window',
      severity: 'err',
      title: '检测到 TCP 零窗口（接收端阻塞）',
      count: zeroWin,
      ratioPct: r,
      filterExpr: 'tcp.zero_window',
      cause: '接收端应用处理缓慢或 CPU/磁盘 I/O 打满，导致 TCP 接收缓冲区耗尽并通告 Window=0，通常非纯网络故障。',
      advice: '优先排查通告零窗口一侧服务器的应用线程、数据库连接池与系统负载，明确网络侧免责边界。',
    });
  }

  if (rst > 0) {
    const r = pct(rst);
    const sev = r >= 5 || rst >= 15 ? 'err' : 'warn';
    penalty += sev === 'err' ? 18 : 8;
    findings.push({
      id: 'rst',
      severity: sev,
      title: '检测到 TCP RST 异常中断',
      count: rst,
      ratioPct: r,
      filterExpr: 'tcp.rst',
      cause: '目标端口未监听、安全设备（防火墙/IPS）主动拦截重置连接，或应用进程异常崩溃。',
      advice: '检查发出 RST 报文的源 IP 与 TTL 值，判断是否由中间安全网关伪造重置或服务端主动拒绝。',
    });
  }

  if (dupAck > 0) {
    const r = pct(dupAck);
    penalty += r >= 5 ? 12 : 6;
    findings.push({
      id: 'dup_ack',
      severity: 'warn',
      title: '检测到 TCP 重复 ACK（疑似乱序或前序丢包）',
      count: dupAck,
      ratioPct: r,
      filterExpr: 'tcp.dup_ack',
      cause: '多路径 ECMP 转发乱序，或个别报文丢失触发接收端连续请求重传（快重传前兆）。',
      advice: '与 TCP 重传联动核查；若仅重复 ACK 无重传，重点检查链路聚合（LACP）或 ECMP 哈希策略。',
    });
  }

  if (dnsErr > 0) {
    const r = pct(dnsErr);
    penalty += 12;
    findings.push({
      id: 'dns_error',
      severity: 'warn',
      title: '检测到 DNS 解析错误（NXDOMAIN / SERVFAIL）',
      count: dnsErr,
      ratioPct: r,
      filterExpr: 'dns.err',
      cause: '内网 DNS 转发异常、域名配置拼写错误、上游权威服务器超时或被策略劫持拒绝。',
      advice: '点击过滤 DNS 错误包，核查失败域名与 DNS 服务器响应码，必要时用「DNS 多源对比」交叉验证。',
    });
  }

  if (icmpUnreach > 0) {
    const r = pct(icmpUnreach);
    penalty += 14;
    findings.push({
      id: 'icmp_unreach',
      severity: 'warn',
      title: '检测到 ICMP 不可达 / TTL 超时',
      count: icmpUnreach,
      ratioPct: r,
      filterExpr: 'icmp || icmpv6',
      cause: '存在路由黑洞、路由环路（TTL Expired）、ACL 明确拒绝（Admin Prohibited）或需要分片但 DF 置位。',
      advice: '展开 ICMP 载荷查看触发不可达的原始目的地址与不可达 Code，定位具体网关路由或 MTU 问题。',
    });
  }

  if (totalPackets >= 20 && pct(arpCount) >= 20) {
    penalty += 10;
    findings.push({
      id: 'arp_burst',
      severity: 'warn',
      title: 'ARP 广播占比偏高（疑似扫描或二层环路前兆）',
      count: arpCount,
      ratioPct: pct(arpCount),
      filterExpr: 'arp',
      cause: '内网存在主机大范围扫描网段、网关配置错误导致持续解析非本地 IP，或二层广播域过大。',
      advice: '过滤 ARP 报文查看高频 Who-has 发起源 MAC，在接入交换机核查端口安全与风暴抑制配置。',
    });
  }

  if (totalPackets >= 30 && synOnlyCount >= 20 && pct(synOnlyCount) >= 35) {
    penalty += 10;
    findings.push({
      id: 'syn_scan',
      severity: 'info',
      title: '纯 TCP SYN 请求比例偏高（疑似端口扫描或建连受阻）',
      count: synOnlyCount,
      ratioPct: pct(synOnlyCount),
      filterExpr: 'tcp',
      cause: '客户端向大量端口或不可达服务发起 SYN 握手而未收到 SYN-ACK，可能是扫描行为或安全策略静默丢包。',
      advice: '检查发起高频 SYN 的源 IP，确认是否为预期巡检工具或异常终端。',
    });
  }

  const sevOrder = { err: 0, warn: 1, info: 2 };
  findings.sort((a, b) => sevOrder[a.severity] - sevOrder[b.severity] || b.count - a.count);

  const healthScore = totalPackets === 0 ? 100 : Math.max(0, Math.min(100, 100 - penalty));
  const grade: SharkColasoftReport['grade'] =
    healthScore >= 90 ? '健康' : healthScore >= 75 ? '轻度异常' : healthScore >= 55 ? '存在瓶颈' : '严重告警';
  const gradeTone: SharkColasoftReport['gradeTone'] =
    healthScore >= 90 ? 'ok' : healthScore >= 75 ? 'accent' : healthScore >= 55 ? 'warn' : 'err';

  const protocols = Array.from(protoMap.entries())
    .map(([protocol, v]) => ({
      protocol,
      count: v.count,
      bytes: v.bytes,
      pct: pct(v.count),
    }))
    .sort((a, b) => b.bytes - a.bytes || b.count - a.count)
    .slice(0, 10);

  const conversations: SharkConversationRow[] = Array.from(convMap.entries())
    .map(([pairKey, c]) => {
      let topProto = 'OTHER';
      let topCount = -1;
      for (const [pr, cnt] of c.protos.entries()) {
        if (cnt > topCount) {
          topProto = pr;
          topCount = cnt;
        }
      }
      return {
        pairKey,
        endpointA: c.endpointA,
        endpointB: c.endpointB,
        packets: c.packets,
        bytes: c.bytes,
        anomalies: c.anomalies,
        topProto,
        filterExpr: `ip == ${c.endpointA} && ip == ${c.endpointB}`,
      };
    })
    .sort((a, b) => b.bytes - a.bytes)
    .slice(0, 15);

  const nodes = Array.from(nodeBytes.entries())
    .sort((a, b) => b[1] - a[1])
    .slice(0, 8)
    .map(([ep]) => ep);
  const nodeSet = new Set(nodes);
  const cells: Record<string, SharkMatrixCell> = {};
  let maxBytes = 0;
  for (const [k, cell] of dirCells.entries()) {
    if (nodeSet.has(cell.src) && nodeSet.has(cell.dst)) {
      cells[k] = cell;
      if (cell.bytes > maxBytes) maxBytes = cell.bytes;
    }
  }

  return {
    totalPackets,
    totalBytes,
    durationSec,
    avgPps,
    avgBps,
    healthScore,
    grade,
    gradeTone,
    findings,
    conversations,
    matrix: { nodes, cells, maxBytes },
    protocols,
  };
}

export function analyzeStreamTimeline(
  packets: SharkPacketSummary[],
  streamKey: string,
): SharkStreamTimeline {
  const streamPkts = packets.filter((p) => p.streamKey === streamKey);
  const points: SharkTimelinePoint[] = [];
  let maxGapMs = 0;
  let maxGapPacketNo: number | null = null;
  let totalGapMs = 0;
  let anomalyCount = 0;

  for (let i = 0; i < streamPkts.length; i++) {
    const p = streamPkts[i];
    const deltaMs = i === 0 ? 0 : Math.max(0, (p.relSec - streamPkts[i - 1].relSec) * 1000);
    if (deltaMs > maxGapMs) {
      maxGapMs = deltaMs;
      maxGapPacketNo = p.no;
    }
    if (i > 0) totalGapMs += deltaMs;
    if (p.expert) anomalyCount += 1;
    points.push({
      no: p.no,
      relSec: p.relSec,
      deltaMs: Math.round(deltaMs * 100) / 100,
      src: p.src,
      dst: p.dst,
      length: p.length,
      protocol: p.protocol,
      expert: p.expert,
      info: p.info,
    });
  }

  const durationMs =
    streamPkts.length > 1
      ? Math.round((streamPkts[streamPkts.length - 1].relSec - streamPkts[0].relSec) * 1000 * 100) / 100
      : 0;
  const avgGapMs =
    streamPkts.length > 1 ? Math.round((totalGapMs / (streamPkts.length - 1)) * 100) / 100 : 0;

  return {
    streamKey,
    packetCount: streamPkts.length,
    durationMs,
    maxGapMs: Math.round(maxGapMs * 100) / 100,
    maxGapPacketNo,
    avgGapMs,
    anomalyCount,
    points,
  };
}

export function formatSharkDiagnosisMarkdown(
  report: SharkColasoftReport,
  sourceLabel = 'NetPulse Shark 抓包会话',
): string {
  const fmtBytes = (n: number) =>
    n >= 1024 * 1024 ? `${(n / (1024 * 1024)).toFixed(2)} MB` : n >= 1024 ? `${(n / 1024).toFixed(1)} KB` : `${n} B`;
  const lines: string[] = [
    `# NetPulse Shark 网络抓包专家诊断报告`,
    ``,
    `- **数据来源**：${sourceLabel}`,
    `- **健康评分**：**${report.healthScore} / 100**（${report.grade}）`,
    `- **流量概况**：共 ${report.totalPackets.toLocaleString()} 包 · ${fmtBytes(report.totalBytes)} · 时长 ${report.durationSec.toFixed(2)} s · 平均 ${report.avgPps.toFixed(1)} pps / ${(report.avgBps / 1000).toFixed(1)} kbps`,
    ``,
    `## 1. 专家故障诊断结论`,
    ``,
  ];

  if (report.findings.length === 0) {
    lines.push(`未检测到明显异常（重传 / RST / 零窗口 / DNS 错误 / ICMP 不可达），链路与会话整体健康。`);
  } else {
    for (const f of report.findings) {
      const icon = f.severity === 'err' ? '🔴' : f.severity === 'warn' ? '🟠' : '🔵';
      lines.push(`### ${icon} ${f.title}（${f.count} 包 · ${f.ratioPct}%）`);
      lines.push(`- **定位过滤**：\`${f.filterExpr}\``);
      lines.push(`- **可能根因**：${f.cause}`);
      lines.push(`- **排障建议**：${f.advice}`);
      lines.push(``);
    }
  }

  lines.push(`## 2. 协议分布 Top ${report.protocols.length}`);
  lines.push(``);
  lines.push(`| 协议 | 包数 | 占比 | 字节量 |`);
  lines.push(`| :--- | ---: | ---: | ---: |`);
  for (const p of report.protocols) {
    lines.push(`| ${p.protocol} | ${p.count} | ${p.pct}% | ${fmtBytes(p.bytes)} |`);
  }

  if (report.conversations.length > 0) {
    lines.push(``);
    lines.push(`## 3. Top 通信会话（按流量排序）`);
    lines.push(``);
    lines.push(`| 端点 A | 端点 B | 主协议 | 包数 | 流量 | 异常包 |`);
    lines.push(`| :--- | :--- | :--- | ---: | ---: | ---: |`);
    for (const c of report.conversations.slice(0, 10)) {
      lines.push(`| \`${c.endpointA}\` | \`${c.endpointB}\` | ${c.topProto} | ${c.packets} | ${fmtBytes(c.bytes)} | ${c.anomalies} |`);
    }
  }

  return lines.join('\n');
}

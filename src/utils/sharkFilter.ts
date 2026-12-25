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

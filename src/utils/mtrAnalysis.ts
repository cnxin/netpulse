import { maskSensitive } from './format.ts';

export interface MtrHopLike {
  hop: number;
  ip: string | null;
  alternateIps: string[];
  hostname: string | null;
  geo: string | null;
  asn: string | null;
  isp: string | null;
  backboneTag: string | null;
  sent: number;
  recv: number;
  lossPct: number;
  lastMs: number | null;
  avgMs: number | null;
  bestMs: number | null;
  worstMs: number | null;
  p95Ms: number | null;
  stdevMs: number | null;
  recentRtts: Array<number | null>;
  reached: boolean;
}

export interface MtrDiagnosis {
  tone: 'ok' | 'accent' | 'warn' | 'err';
  headline: string;
  detail: string;
  culpritHop: number | null;
  latencyJumpHop: number | null;
  rateLimitedHops: number[];
}

/**
 * Distinguishes true persistent end-to-end packet loss from benign intermediate
 * router ICMP control-plane rate limiting, and identifies latency jump / jitter bottlenecks.
 */
export function analyzeMtrHealth(hops: MtrHopLike[]): MtrDiagnosis | null {
  if (hops.length === 0) return null;

  const responding = hops.filter((h) => h.ip !== null && h.sent > 0);
  if (responding.length === 0) {
    return {
      tone: 'warn',
      headline: '所有探测跳均未返回 ICMP 响应',
      detail: '可能是本地防火墙、VPN 虚拟网卡或上游网关禁用了 ICMP 回包。',
      culpritHop: null,
      latencyJumpHop: null,
      rateLimitedHops: [],
    };
  }

  const finalHop = responding[responding.length - 1];
  const destLoss = finalHop.lossPct;
  const rateLimitedHops: number[] = [];

  // Any intermediate hop with >= 5% loss while downstream final hop has < 2% loss is ICMP rate-limiting.
  for (let i = 0; i < responding.length - 1; i++) {
    const h = responding[i];
    if (h.lossPct >= 5 && destLoss < 2) {
      rateLimitedHops.push(h.hop);
    }
  }

  // Find earliest hop where loss >= 5% persists through the final hop.
  let culpritHop: number | null = null;
  if (destLoss >= 5) {
    culpritHop = finalHop.hop;
    for (let i = responding.length - 2; i >= 0; i--) {
      if (responding[i].lossPct >= 5) {
        culpritHop = responding[i].hop;
      } else {
        break;
      }
    }
  }

  // Find largest sustained latency jump (>= +60ms jump from previous responding hop).
  let latencyJumpHop: number | null = null;
  let latencyJumpDelta = 0;
  for (let i = 1; i < responding.length; i++) {
    const prevAvg = responding[i - 1].avgMs;
    const curAvg = responding[i].avgMs;
    if (prevAvg != null && curAvg != null) {
      const delta = curAvg - prevAvg;
      if (delta >= 60 && delta > latencyJumpDelta) {
        // Confirm downstream hops don't drop dramatically back below prevAvg + 20
        const staysHigh =
          finalHop.avgMs == null || finalHop.avgMs >= prevAvg + delta * 0.55;
        if (staysHigh) {
          latencyJumpDelta = delta;
          latencyJumpHop = responding[i].hop;
        }
      }
    }
  }

  if (culpritHop !== null) {
    const h = hops.find((x) => x.hop === culpritHop);
    const label = h?.ip
      ? `第 ${culpritHop} 跳（${h.ip}${h.backboneTag ? ` · ${h.backboneTag}` : h.geo ? ` · ${h.geo}` : ''}）`
      : `第 ${culpritHop} 跳`;
    return {
      tone: 'err',
      headline: `检测到持续丢包 · 疑似瓶颈起点：${label}`,
      detail: `从第 ${culpritHop} 跳起至终点（丢包 ${destLoss.toFixed(1)}%）持续存在丢包，建议优先核查该节点链路拥塞、光衰或 QoS 策略。`,
      culpritHop,
      latencyJumpHop,
      rateLimitedHops,
    };
  }

  if (latencyJumpHop !== null) {
    const h = hops.find((x) => x.hop === latencyJumpHop);
    const label = h?.ip
      ? `第 ${latencyJumpHop} 跳（${h.ip}${h.geo ? ` · ${h.geo}` : ''}）`
      : `第 ${latencyJumpHop} 跳`;
    return {
      tone: 'warn',
      headline: `端到端 0% 真丢包，但 ${label} 延迟跃升 +${latencyJumpDelta.toFixed(0)} ms`,
      detail:
        rateLimitedHops.length > 0
          ? `终点延迟稳定（均值 ${finalHop.avgMs?.toFixed(1) ?? '—'} ms）；第 ${rateLimitedHops.join('、')} 跳仅为路由器控制面 ICMP 限速。`
          : `常见于跨境出海、跨运营商绕路或高负载中转节点；终点均值 ${finalHop.avgMs?.toFixed(1) ?? '—'} ms。`,
      culpritHop: null,
      latencyJumpHop,
      rateLimitedHops,
    };
  }

  if ((finalHop.stdevMs ?? 0) >= 25) {
    return {
      tone: 'warn',
      headline: `链路连通但终点抖动偏高（StDev ±${finalHop.stdevMs?.toFixed(1)} ms）`,
      detail: `终点平均延迟 ${finalHop.avgMs?.toFixed(1) ?? '—'} ms，P95 ${finalHop.p95Ms?.toFixed(1) ?? '—'} ms，语音/视频或实时业务可能偶发卡顿。`,
      culpritHop: null,
      latencyJumpHop: null,
      rateLimitedHops,
    };
  }

  if (rateLimitedHops.length > 0) {
    return {
      tone: 'accent',
      headline: `端到端链路健康（终点丢包 ${destLoss.toFixed(1)}% · 均值 ${finalHop.avgMs?.toFixed(1) ?? '—'} ms）`,
      detail: `第 ${rateLimitedHops.join('、')} 跳显示的丢包为中间路由器控制面 ICMP 限速，后续跳与终点无丢包，属正常现象。`,
      culpritHop: null,
      latencyJumpHop: null,
      rateLimitedHops,
    };
  }

  return {
    tone: 'ok',
    headline: `全路径健康稳定（${hops.length} 跳 · 终点均值 ${finalHop.avgMs?.toFixed(1) ?? '—'} ms · 抖动 ±${finalHop.stdevMs?.toFixed(1) ?? '0.0'} ms）`,
    detail: finalHop.reached
      ? '已完整抵达目标节点，各跳无持续性丢包或异常延迟跃升。'
      : '中间链路无异常丢包（目标主机可能关闭了 ICMP Echo 回复）。',
    culpritHop: null,
    latencyJumpHop: null,
    rateLimitedHops: [],
  };
}

function fmtOpt(v: number | null): string {
  return v == null ? '—' : v.toFixed(1);
}

export function formatMtrTsv(hops: MtrHopLike[], privacy = false): string {
  const header = '#\t节点IP\t归属地/ASN\t丢包%\t已发\t最近(ms)\t平均(ms)\t最快(ms)\t最慢(ms)\tP95(ms)\t抖动(ms)\tECMP';
  const rows = hops.map((h) => {
    const ipStr = h.ip ? maskSensitive(h.ip, privacy) : '*';
    const geoParts = [h.backboneTag, h.asn, privacy ? undefined : h.geo].filter(Boolean).join(' ');
    const ecmp = h.alternateIps.map((ip) => maskSensitive(ip, privacy)).join(',');
    return `${h.hop}\t${ipStr}\t${geoParts || '—'}\t${h.lossPct.toFixed(1)}%\t${h.sent}\t${fmtOpt(h.lastMs)}\t${fmtOpt(h.avgMs)}\t${fmtOpt(h.bestMs)}\t${fmtOpt(h.worstMs)}\t${fmtOpt(h.p95Ms)}\t${fmtOpt(h.stdevMs)}\t${ecmp}`;
  });
  return [header, ...rows].join('\n');
}

export function formatMtrMarkdownReport(params: {
  host: string;
  targetIp: string | null;
  engine: string | null;
  round: number;
  hops: MtrHopLike[];
  diagnosis: MtrDiagnosis | null;
  privacy?: boolean;
}): string {
  const { host, targetIp, engine, round, hops, diagnosis, privacy = false } = params;
  const now = new Date().toLocaleString('zh-CN', { hour12: false });
  const targetDisplay = targetIp ? `${host} (${maskSensitive(targetIp, privacy)})` : host;
  const lines = [
    `### NetPulse MTR 路由诊断报告`,
    `- **目标主机**：\`${targetDisplay}\``,
    `- **探测时间**：${now} · 共 ${round} 轮 · ${hops.length} 跳${engine ? ` · ${engine}` : ''}`,
  ];
  if (diagnosis) {
    lines.push(`- **智能诊断**：${diagnosis.headline} — ${diagnosis.detail}`);
  }
  lines.push('');
  lines.push('| # | 节点 IP | 归属地 / ASN | 丢包% | 已发 | 最近 | 平均 | 最快 | 最慢 | P95 | 抖动 |');
  lines.push('|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|');
  for (const h of hops) {
    const ipStr = h.ip ? maskSensitive(h.ip, privacy) : '*';
    const geoParts = [h.backboneTag, h.asn, privacy ? undefined : h.geo].filter(Boolean).join(' ') || '—';
    lines.push(
      `| ${h.hop} | \`${ipStr}\`${h.alternateIps.length > 0 ? ` (+${h.alternateIps.length})` : ''} | ${geoParts} | ${h.lossPct.toFixed(1)}% | ${h.sent} | ${fmtOpt(h.lastMs)} | ${fmtOpt(h.avgMs)} | ${fmtOpt(h.bestMs)} | ${fmtOpt(h.worstMs)} | ${fmtOpt(h.p95Ms)} | ${fmtOpt(h.stdevMs)} |`,
    );
  }
  return lines.join('\n');
}

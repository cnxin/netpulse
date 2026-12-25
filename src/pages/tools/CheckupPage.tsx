import React, { useEffect, useState } from 'react';
import {
  Activity,
  AlertTriangle,
  CheckCircle2,
  Copy,
  Globe,
  Network,
  Play,
  Router,
  Ruler,
  ShieldAlert,
  ShieldCheck,
  XCircle,
} from 'lucide-react';
import { isTauriNative, nativeBridge } from '../../services/nativeBridge';
import { copyText } from '../../utils/format';
import { Banner, PageHeader, Pill } from '../../components/ui';
import { useApp } from '../../context/AppContext';
import { useTabScope } from '../../context/TabScopeContext';

type StageStatus = 'pending' | 'running' | 'ok' | 'warn' | 'err';

interface CheckStage {
  id: string;
  title: string;
  subtitle: string;
  status: StageStatus;
  scoreImpact: number;
  summary: string;
  details: string[];
  advice?: string;
  elapsedMs?: number;
}

const INITIAL_STAGES: CheckStage[] = [
  {
    id: 'nic',
    title: '1. 本机网卡、默认网关与代理状态',
    subtitle: '检查活跃私网 IPv4/IPv6、默认路由下一跳与系统代理配置',
    status: 'pending',
    scoreImpact: 0,
    summary: '等待检测',
    details: [],
  },
  {
    id: 'gw',
    title: '2. 默认网关 5 轮 ICMP 连通与抖动',
    subtitle: '排查物理网线松动、局域网环路、高延迟与网关丢包',
    status: 'pending',
    scoreImpact: 0,
    summary: '等待检测',
    details: [],
  },
  {
    id: 'dhcp',
    title: '3. 局域网私接路由 / Rogue DHCP 探测',
    subtitle: 'UDP 广播探测同一广播域是否出现多个冲突 DHCP 服务器',
    status: 'pending',
    scoreImpact: 0,
    summary: '等待检测',
    details: [],
  },
  {
    id: 'dns',
    title: '4. 多源 DNS 解析一致性校验',
    subtitle: '并发比对阿里 DoH / 腾讯 DoH / Cloudflare DoH 解析结果与耗时',
    status: 'pending',
    scoreImpact: 0,
    summary: '等待检测',
    details: [],
  },
  {
    id: 'pmtud',
    title: '5. 路径 MTU / 分片黑洞快速探测 (PMTUD)',
    subtitle: 'ICMP DF 不分片二分探测，排查 PPPoE / VPN / GRE 导致的网页卡死',
    status: 'pending',
    scoreImpact: 0,
    summary: '等待检测',
    details: [],
  },
  {
    id: 'exit',
    title: '6. 公网出口连通性与 HTTPS 握手体检',
    subtitle: '端到端验证 TCP / TLS / TTFB 全流程耗时与公网出口可达性',
    status: 'pending',
    scoreImpact: 0,
    summary: '等待检测',
    details: [],
  },
];

async function queryDohQuick(
  name: string,
  url: string,
  domain: string,
): Promise<{ name: string; ok: boolean; ips: string[]; ms: number; error?: string }> {
  const t0 = performance.now();
  const full = `${url}?name=${encodeURIComponent(domain)}&type=A`;
  try {
    if (isTauriNative()) {
      const resp = await nativeBridge.httpRequest({
        url: full,
        method: 'GET',
        headers: { accept: 'application/dns-json' },
        timeoutMs: 4500,
      });
      const ms = Math.round(performance.now() - t0);
      if (resp.status >= 200 && resp.status < 300) {
        const j = JSON.parse(resp.body) as { Answer?: Array<{ type?: number; data?: string }> };
        const ips = (j.Answer ?? []).filter((a) => a.type === 1 && a.data).map((a) => String(a.data));
        return { name, ok: ips.length > 0, ips, ms };
      }
      return { name, ok: false, ips: [], ms, error: `HTTP ${resp.status}` };
    }
    const r = await fetch(full, { headers: { accept: 'application/dns-json' } });
    const ms = Math.round(performance.now() - t0);
    const j = (await r.json()) as { Answer?: Array<{ type?: number; data?: string }> };
    const ips = (j.Answer ?? []).filter((a) => a.type === 1 && a.data).map((a) => String(a.data));
    return { name, ok: ips.length > 0, ips, ms };
  } catch (e) {
    return {
      name,
      ok: false,
      ips: [],
      ms: Math.round(performance.now() - t0),
      error: e instanceof Error ? e.message : String(e),
    };
  }
}

export const CheckupPage: React.FC = () => {
  const { toast } = useApp();
  const tabScope = useTabScope();
  const native = isTauriNative();

  const [dnsDomain, setDnsDomain] = useState('www.baidu.com');
  const [pmtudHost, setPmtudHost] = useState('223.5.5.5');
  const [exitUrl, setExitUrl] = useState('https://www.baidu.com');
  const [running, setRunning] = useState(false);
  const [stages, setStages] = useState<CheckStage[]>(INITIAL_STAGES);
  const [finishedAt, setFinishedAt] = useState<string>('');
  const [totalElapsedMs, setTotalElapsedMs] = useState<number>(0);

  useEffect(() => {
    if (!tabScope) return;
    if (running) {
      const doneCount = stages.filter((s) => s.status !== 'pending' && s.status !== 'running').length;
      tabScope.setActivity({ active: true, tone: 'ok', label: `体检中 ${doneCount}/6` });
    } else {
      tabScope.setActivity(null);
    }
  }, [tabScope, running, stages]);

  const updateStage = (id: string, patch: Partial<CheckStage>) => {
    setStages((prev) => prev.map((s) => (s.id === id ? { ...s, ...patch } : s)));
  };

  const healthScore = Math.max(
    0,
    100 - stages.reduce((acc, s) => acc + Math.max(0, s.scoreImpact), 0),
  );

  const hasRun = stages.some((s) => s.status !== 'pending');

  const runCheckup = async () => {
    setRunning(true);
    setFinishedAt('');
    setStages(INITIAL_STAGES.map((s) => ({ ...s, status: 'pending', scoreImpact: 0, details: [], advice: undefined })));
    const allStart = performance.now();

    let detectedGateway: string | null = null;

    // Stage 1: Local NIC / Gateway / Proxy
    updateStage('nic', { status: 'running', summary: '正在读取本机网卡与默认路由...' });
    const t1 = performance.now();
    try {
      if (!native) {
        updateStage('nic', {
          status: 'warn',
          scoreImpact: 5,
          summary: '浏览器模式无法读取底层网卡，跳过内网层检测',
          details: [`在线状态: ${navigator.onLine ? '在线' : '离线'}`],
          elapsedMs: Math.round(performance.now() - t1),
        });
      } else {
        const [sys, rp] = await Promise.all([
          nativeBridge.systemInfo(),
          nativeBridge.routesAndPorts().catch(() => null),
        ]);
        const primaryIpv4 = sys.primaryIpv4 || '未获取到 IPv4';
        detectedGateway = sys.defaultGateway || null;
        const proxySummary = sys.proxy.httpEnabled && sys.proxy.httpProxy
          ? `HTTP ${sys.proxy.httpProxy}`
          : sys.proxy.httpsEnabled && sys.proxy.httpsProxy
            ? `HTTPS ${sys.proxy.httpsProxy}`
            : sys.proxy.pacEnabled && sys.proxy.pacUrl
              ? `PAC ${sys.proxy.pacUrl}`
              : '直连（未开启系统代理）';
        const details: string[] = [
          `主内网 IPv4：${primaryIpv4}${sys.primaryCidr ? ` (${sys.primaryCidr})` : ''}`,
          `默认网关：${detectedGateway ?? '未检测到默认网关'}`,
          `系统代理：${proxySummary}`,
          `活跃网卡数：${sys.interfaces.length}，路由表项：${rp ? rp.routes.length : '—'}`,
        ];
        if (!sys.primaryIpv4 || !detectedGateway) {
          updateStage('nic', {
            status: 'err',
            scoreImpact: 30,
            summary: !sys.primaryIpv4 ? '未获取到有效内网 IPv4 地址' : '已获取 IP 但缺失默认网关',
            details,
            advice: '请检查网线链路灯、VLAN 划分、DHCP 服务是否正常或是否被配置为冲突静态 IP。',
            elapsedMs: Math.round(performance.now() - t1),
          });
        } else if (sys.primaryIpv4.startsWith('169.254.')) {
          updateStage('nic', {
            status: 'err',
            scoreImpact: 30,
            summary: `获取到 APIPA 自配地址 (${sys.primaryIpv4})，DHCP 分配失败`,
            details,
            advice: '本机未能从 DHCP 获取有效地址，请排查交换机端口 VLAN / DHCP Relay / DHCP Snooping 配置。',
            elapsedMs: Math.round(performance.now() - t1),
          });
        } else {
          updateStage('nic', {
            status: 'ok',
            scoreImpact: 0,
            summary: `正常 · ${primaryIpv4} → 网关 ${detectedGateway}`,
            details,
            elapsedMs: Math.round(performance.now() - t1),
          });
        }
      }
    } catch (e) {
      updateStage('nic', {
        status: 'err',
        scoreImpact: 20,
        summary: `读取本机网络信息失败：${e instanceof Error ? e.message : String(e)}`,
        details: [],
        elapsedMs: Math.round(performance.now() - t1),
      });
    }

    // Stage 2: Gateway 5x Ping
    updateStage('gw', { status: 'running', summary: '正在执行默认网关 5 轮 ICMP Ping...' });
    const t2 = performance.now();
    if (!native || !detectedGateway) {
      updateStage('gw', {
        status: 'warn',
        scoreImpact: native ? 15 : 0,
        summary: native ? '缺少默认网关，无法执行网关连通体检' : '仅客户端支持原生 ICMP Ping',
        details: [],
        elapsedMs: Math.round(performance.now() - t2),
      });
    } else {
      try {
        const samples = [];
        for (let i = 0; i < 5; i++) {
          samples.push(await nativeBridge.ping(detectedGateway, 1500));
        }
        const okRtts = samples
          .filter((r) => r.ok && r.rttMs !== null)
          .map((r) => r.rttMs as number);
        const sent = samples.length;
        const received = okRtts.length;
        const lossPct = ((sent - received) / sent) * 100;
        const avg = received > 0 ? okRtts.reduce((a, b) => a + b, 0) / received : 0;
        const minMs = received > 0 ? Math.min(...okRtts) : null;
        const maxMs = received > 0 ? Math.max(...okRtts) : null;
        const details = [
          `目标网关：${detectedGateway}`,
          `发送/接收：${sent} / ${received}（丢包 ${lossPct.toFixed(1)}%）`,
          `延迟：min ${minMs?.toFixed(2) ?? '—'} ms / avg ${received > 0 ? avg.toFixed(2) : '—'} ms / max ${maxMs?.toFixed(2) ?? '—'} ms`,
        ];
        if (received === 0) {
          updateStage('gw', {
            status: 'err',
            scoreImpact: 25,
            summary: `网关 ${detectedGateway} 100% 不可达（或禁 Ping）`,
            details,
            advice: '请排查物理网线、ARP 表项是否学习到网关 MAC，或确认网关防火墙是否允许 ICMP。',
            elapsedMs: Math.round(performance.now() - t2),
          });
        } else if (lossPct > 0 || avg > 20) {
          updateStage('gw', {
            status: 'warn',
            scoreImpact: 12,
            summary: `网关存在波动：丢包 ${lossPct.toFixed(1)}%，平均 ${avg.toFixed(1)} ms`,
            details,
            advice: '内网到网关正常应在 1–3ms 且 0% 丢包；持续抖动常见于 Wi-Fi 信道干扰、网线降速百兆半双工或广播风暴。',
            elapsedMs: Math.round(performance.now() - t2),
          });
        } else {
          updateStage('gw', {
            status: 'ok',
            scoreImpact: 0,
            summary: `健康 · 0% 丢包 · 平均 ${avg.toFixed(2)} ms`,
            details,
            elapsedMs: Math.round(performance.now() - t2),
          });
        }
      } catch (e) {
        updateStage('gw', {
          status: 'err',
          scoreImpact: 20,
          summary: `Ping 网关失败：${e instanceof Error ? e.message : String(e)}`,
          details: [],
          elapsedMs: Math.round(performance.now() - t2),
        });
      }
    }

    // Stage 3: Rogue DHCP Probe
    updateStage('dhcp', { status: 'running', summary: '正在广播探测局域网 DHCP 服务器（2.4s）...' });
    const t3 = performance.now();
    if (!native) {
      updateStage('dhcp', {
        status: 'warn',
        scoreImpact: 0,
        summary: '浏览器模式不支持 UDP 68 广播探测',
        details: [],
        elapsedMs: Math.round(performance.now() - t3),
      });
    } else {
      try {
        const dr = await nativeBridge.rogueDhcpProbe(2400);
        if (!dr.supported) {
          updateStage('dhcp', {
            status: 'warn',
            scoreImpact: 0,
            summary: 'UDP 68 端口受系统权限/客户端占用，已跳过',
            details: dr.note ? [dr.note] : [],
            advice: '若需排查私接小路由器，可以管理员/sudo 权限运行客户端，或在「NetPulse Shark」中过滤 `dhcp` 抓包观察。',
            elapsedMs: dr.elapsedMs,
          });
        } else if (dr.rogueDetected) {
          updateStage('dhcp', {
            status: 'err',
            scoreImpact: 25,
            summary: `⚠ 严重告警：检测到 ${dr.servers.length} 台 DHCP 服务器同时下发地址！`,
            details: dr.servers.map(
              (s) =>
                `Server ${s.serverId} (来源 ${s.sourceIp}) → Offer ${s.offeredIp} · GW ${s.router ?? '—'} · DNS ${s.dnsServers.join(',') || '—'}`,
            ),
            advice: '同一广播域存在私接小路由器或冲突 DHCP！请立即根据上述 Server IP 定位对应交换机接入端口并开启 DHCP Snooping。',
            elapsedMs: dr.elapsedMs,
          });
        } else if (dr.servers.length === 1) {
          const s = dr.servers[0];
          updateStage('dhcp', {
            status: 'ok',
            scoreImpact: 0,
            summary: `正常 · 唯一 DHCP 服务器 ${s.serverId}`,
            details: [
              `DHCP Server：${s.serverId} · 分配示例：${s.offeredIp}`,
              `掩码：${s.subnetMask ?? '—'} · 网关：${s.router ?? '—'} · DNS：${s.dnsServers.join(', ') || '—'}`,
            ],
            elapsedMs: dr.elapsedMs,
          });
        } else {
          updateStage('dhcp', {
            status: 'ok',
            scoreImpact: 0,
            summary: '未发现异常私接 DHCP 广播响应',
            details: dr.note ? [dr.note] : [],
            elapsedMs: dr.elapsedMs,
          });
        }
      } catch (e) {
        updateStage('dhcp', {
          status: 'warn',
          scoreImpact: 0,
          summary: `DHCP 探测异常：${e instanceof Error ? e.message : String(e)}`,
          details: [],
          elapsedMs: Math.round(performance.now() - t3),
        });
      }
    }

    // Stage 4: Multi-DoH DNS Consistency
    updateStage('dns', { status: 'running', summary: `正在并发对比多源 DoH 解析 ${dnsDomain}...` });
    const t4 = performance.now();
    const dohRes = await Promise.all([
      queryDohQuick('阿里 DoH', 'https://dns.alidns.com/resolve', dnsDomain.trim() || 'www.baidu.com'),
      queryDohQuick('腾讯 DoH', 'https://doh.pub/resolve', dnsDomain.trim() || 'www.baidu.com'),
      queryDohQuick('Cloudflare DoH', 'https://cloudflare-dns.com/dns-query', dnsDomain.trim() || 'www.baidu.com'),
    ]);
    const okDoh = dohRes.filter((r) => r.ok);
    const details4 = dohRes.map((r) =>
      r.ok
        ? `${r.name} (${r.ms} ms)：${r.ips.slice(0, 3).join(', ')}`
        : `${r.name} (${r.ms} ms)：失败 (${r.error ?? '无记录'})`,
    );
    if (okDoh.length === 0) {
      updateStage('dns', {
        status: 'err',
        scoreImpact: 20,
        summary: '全部 3 路公共 DoH 解析均失败，外网或 DNS 链路异常',
        details: details4,
        advice: '请检查外网出口连通性、防火墙是否阻断 443 端口或系统代理配置是否正确。',
        elapsedMs: Math.round(performance.now() - t4),
      });
    } else if (okDoh.length < dohRes.length) {
      updateStage('dns', {
        status: 'warn',
        scoreImpact: 6,
        summary: `部分 DoH 可用 (${okDoh.length}/${dohRes.length})，最快 ${Math.min(...okDoh.map((r) => r.ms))} ms`,
        details: details4,
        advice: '国际 DoH 节点在国内网络偶尔抖动属正常现象；若国内节点也失败请检查出口策略。',
        elapsedMs: Math.round(performance.now() - t4),
      });
    } else {
      updateStage('dns', {
        status: 'ok',
        scoreImpact: 0,
        summary: `健康 · 3/3 多源解析正常（最快 ${Math.min(...okDoh.map((r) => r.ms))} ms）`,
        details: details4,
        elapsedMs: Math.round(performance.now() - t4),
      });
    }

    // Stage 5: PMTUD
    updateStage('pmtud', { status: 'running', summary: `正在二分探测至 ${pmtudHost} 的路径 MTU...` });
    const t5 = performance.now();
    if (!native) {
      updateStage('pmtud', {
        status: 'warn',
        scoreImpact: 0,
        summary: '仅客户端支持 ICMP DF 路径 MTU 探测',
        details: [],
        elapsedMs: Math.round(performance.now() - t5),
      });
    } else {
      try {
        const pm = await nativeBridge.pmtud(pmtudHost.trim() || '223.5.5.5', 1500, 1500);
        const maxPayload = pm.discoveredMtu > 28 ? pm.discoveredMtu - 28 : 0;
        const details5 = [
          `探测目标：${pm.host}`,
          `发现路径 MTU：${pm.discoveredMtu} 字节`,
          `推荐 TCP MSS：${pm.recommendedMss} 字节`,
          `最大不分片 ICMP 载荷：${maxPayload} 字节（${pm.steps.length} 步二分）`,
        ];
        if (!pm.discoveredMtu) {
          updateStage('pmtud', {
            status: 'warn',
            scoreImpact: 10,
            summary: '未能探测到有效 MTU（目标可能拦截 ICMP）',
            details: details5,
            advice: '可更换公网可 Ping 目标（如 119.29.29.29 或网关 IP）重新复测。',
            elapsedMs: Math.round(performance.now() - t5),
          });
        } else if (pm.discoveredMtu < 1460) {
          updateStage('pmtud', {
            status: 'warn',
            scoreImpact: 8,
            summary: `检测到隧道/窄链路 MTU = ${pm.discoveredMtu} 字节（建议 MSS=${pm.recommendedMss}）`,
            details: details5,
            advice: '低于标准以太网 1500（常见于 PPPoE 1492 / IPsec / WireGuard / GRE）；若业务页面加载卡死，请在出口路由器调整 TCP MSS Clamping。',
            elapsedMs: Math.round(performance.now() - t5),
          });
        } else {
          updateStage('pmtud', {
            status: 'ok',
            scoreImpact: 0,
            summary: `健康 · 路径 MTU ${pm.discoveredMtu} 字节（MSS ${pm.recommendedMss}）`,
            details: details5,
            elapsedMs: Math.round(performance.now() - t5),
          });
        }
      } catch (e) {
        updateStage('pmtud', {
          status: 'warn',
          scoreImpact: 8,
          summary: `MTU 探测失败：${e instanceof Error ? e.message : String(e)}`,
          details: [],
          elapsedMs: Math.round(performance.now() - t5),
        });
      }
    }

    // Stage 6: Public Exit & HTTPS Handshake Timing
    updateStage('exit', { status: 'running', summary: `正在体检公网 HTTPS 细分耗时 (${exitUrl})...` });
    const t6 = performance.now();
    if (!native) {
      updateStage('exit', {
        status: 'warn',
        scoreImpact: 0,
        summary: '仅客户端支持精确 TCP/TLS/TTFB 细分耗时体检',
        details: [],
        elapsedMs: Math.round(performance.now() - t6),
      });
    } else {
      try {
        const ht = await nativeBridge.httpTiming(
          exitUrl.trim() || 'https://www.baidu.com',
          'GET',
          true,
          undefined,
          8000,
        );
        const lastHop = ht.hops[ht.hops.length - 1];
        const status = lastHop?.status ?? 0;
        const details6 = lastHop
          ? [
              `目标 URL：${ht.finalUrl}`,
              `对端 IP：${lastHop.resolvedIp || '—'} · HTTP ${status} (${lastHop.protocol}${lastHop.tlsVersion ? ` / ${lastHop.tlsVersion}` : ''})`,
              `DNS ${lastHop.dnsMs.toFixed(1)} ms · TCP ${lastHop.tcpMs.toFixed(1)} ms · TLS ${lastHop.tlsMs.toFixed(1)} ms · TTFB ${lastHop.ttfbMs.toFixed(1)} ms · 总计 ${ht.totalMs.toFixed(1)} ms`,
            ]
          : [`目标 URL：${ht.finalUrl}`, `总耗时：${ht.totalMs.toFixed(1)} ms`];
        if (status >= 200 && status < 400 && ht.totalMs < 1500) {
          updateStage('exit', {
            status: 'ok',
            scoreImpact: 0,
            summary: `畅通 · HTTP ${status} · TTFB ${(lastHop?.ttfbMs ?? 0).toFixed(0)} ms · 总耗时 ${ht.totalMs.toFixed(0)} ms`,
            details: details6,
            elapsedMs: Math.round(performance.now() - t6),
          });
        } else if (status >= 200 && status < 500) {
          updateStage('exit', {
            status: 'warn',
            scoreImpact: 8,
            summary: `可达但响应较慢：HTTP ${status} · 总耗时 ${ht.totalMs.toFixed(0)} ms`,
            details: details6,
            advice: '若 DNS 或 TLS 阶段耗时偏高，建议排查上游代理或跨境链路拥塞。',
            elapsedMs: Math.round(performance.now() - t6),
          });
        } else {
          updateStage('exit', {
            status: 'err',
            scoreImpact: 20,
            summary: `公网访问异常：HTTP ${status}`,
            details: details6,
            advice: '请检查出口 NAT、防火墙策略或认证门户（Portal）。',
            elapsedMs: Math.round(performance.now() - t6),
          });
        }
      } catch (e) {
        updateStage('exit', {
          status: 'err',
          scoreImpact: 25,
          summary: `外网 HTTPS 握手失败：${e instanceof Error ? e.message : String(e)}`,
          details: [],
          advice: '内网到网关通但外网不通时，重点检查出口 NAT、默认路由、防火墙安全策略或是否需要 Web Portal 认证。',
          elapsedMs: Math.round(performance.now() - t6),
        });
      }
    }

    setTotalElapsedMs(Math.round(performance.now() - allStart));
    setFinishedAt(new Date().toLocaleString());
    setRunning(false);
    toast('全链路体检完成');
  };

  const copyMarkdownReport = () => {
    const lines: string[] = [
      `# NetPulse 插网线全链路体检报告`,
      '',
      `- 体检时间：${finishedAt || new Date().toLocaleString()}`,
      `- 综合健康评分：**${healthScore} / 100**（总耗时 ${(totalElapsedMs / 1000).toFixed(1)}s）`,
      '',
    ];
    for (const s of stages) {
      const icon = s.status === 'ok' ? '✅' : s.status === 'warn' ? '⚠️' : s.status === 'err' ? '❌' : '⏳';
      lines.push(`## ${icon} ${s.title}`);
      lines.push(`- 结论：${s.summary}`);
      for (const d of s.details) lines.push(`  - ${d}`);
      if (s.advice) lines.push(`- 排障建议：${s.advice}`);
      lines.push('');
    }
    void copyText(lines.join('\n'));
    toast('已复制 Markdown 体检报告（可直接粘贴至工单/IM）');
  };

  const stageIcon = (id: string) => {
    switch (id) {
      case 'nic': return <Network size={16} />;
      case 'gw': return <Router size={16} />;
      case 'dhcp': return <ShieldAlert size={16} />;
      case 'dns': return <Globe size={16} />;
      case 'pmtud': return <Ruler size={16} />;
      default: return <Activity size={16} />;
    }
  };

  return (
    <div className="stack" style={{ gap: 14 }}>
      <PageHeader
        title="插网线 10 秒全链路体检"
        subtitle="新入场 / 故障接手一键跑完 6 大层级：本机网卡 → 网关抖动 → 私接 Rogue DHCP → 多源 DNS → 路径 MTU → 公网出口"
        back
        badge={
          hasRun ? (
            <Pill tone={healthScore >= 85 ? 'ok' : healthScore >= 60 ? 'warn' : 'err'}>
              健康度 {healthScore} / 100
            </Pill>
          ) : (
            <Pill tone="accent">6 项一键串行</Pill>
          )
        }
        actions={
          <div className="row" style={{ gap: 8 }}>
            <button
              type="button"
              className="btn btn-sm"
              onClick={copyMarkdownReport}
              disabled={!hasRun || running}
            >
              <Copy size={13} /> 复制体检报告
            </button>
            <button
              type="button"
              className="btn btn-primary btn-sm"
              onClick={() => void runCheckup()}
              disabled={running}
            >
              <Play size={13} /> {running ? '正在全链路体检...' : '一键开始 10 秒体检'}
            </button>
          </div>
        }
      />

      {/* Config + Score Banner */}
      <div className="card" style={{ padding: 14 }}>
        <div className="row-wrap" style={{ gap: 10, alignItems: 'center', justifyContent: 'space-between' }}>
          <div className="row-wrap" style={{ gap: 8, flex: '1 1 520px' }}>
            <div style={{ flex: '1 1 160px' }}>
              <div style={{ fontSize: 11.5, color: 'var(--muted)', marginBottom: 4 }}>DNS 校对域名</div>
              <input
                className="input mono"
                value={dnsDomain}
                onChange={(e) => setDnsDomain(e.target.value)}
                disabled={running}
              />
            </div>
            <div style={{ flex: '1 1 140px' }}>
              <div style={{ fontSize: 11.5, color: 'var(--muted)', marginBottom: 4 }}>PMTUD 探测目标</div>
              <input
                className="input mono"
                value={pmtudHost}
                onChange={(e) => setPmtudHost(e.target.value)}
                disabled={running}
              />
            </div>
            <div style={{ flex: '1 1 190px' }}>
              <div style={{ fontSize: 11.5, color: 'var(--muted)', marginBottom: 4 }}>公网 HTTPS 体检 URL</div>
              <input
                className="input mono"
                value={exitUrl}
                onChange={(e) => setExitUrl(e.target.value)}
                disabled={running}
              />
            </div>
          </div>

          {hasRun && (
            <div
              style={{
                padding: '10px 18px',
                borderRadius: 12,
                background:
                  healthScore >= 85
                    ? 'color-mix(in srgb, var(--ok) 12%, transparent)'
                    : healthScore >= 60
                      ? 'color-mix(in srgb, var(--warn) 14%, transparent)'
                      : 'color-mix(in srgb, var(--err) 14%, transparent)',
                textAlign: 'center',
                minWidth: 140,
              }}
            >
              <div
                className="mono"
                style={{
                  fontSize: 28,
                  fontWeight: 800,
                  lineHeight: 1.1,
                  color:
                    healthScore >= 85
                      ? 'var(--ok)'
                      : healthScore >= 60
                        ? 'var(--warn)'
                        : 'var(--err)',
                }}
              >
                {healthScore}
              </div>
              <div style={{ fontSize: 11.5, color: 'var(--muted)', marginTop: 2 }}>
                {running ? '计算中...' : `综合健康分 · ${(totalElapsedMs / 1000).toFixed(1)}s`}
              </div>
            </div>
          )}
        </div>
      </div>

      {/* 6 Stage Cards */}
      <div className="grid-2" style={{ gap: 12 }}>
        {stages.map((s) => {
          const badgeTone =
            s.status === 'ok'
              ? 'ok'
              : s.status === 'warn'
                ? 'warn'
                : s.status === 'err'
                  ? 'err'
                  : s.status === 'running'
                    ? 'accent'
                    : 'neutral';
          const StatusIcon =
            s.status === 'ok'
              ? CheckCircle2
              : s.status === 'warn'
                ? AlertTriangle
                : s.status === 'err'
                  ? XCircle
                  : ShieldCheck;

          return (
            <div
              key={s.id}
              className="card"
              style={{
                padding: 14,
                borderColor:
                  s.status === 'err'
                    ? 'color-mix(in srgb, var(--err) 45%, var(--border))'
                    : s.status === 'warn'
                      ? 'color-mix(in srgb, var(--warn) 45%, var(--border))'
                      : undefined,
              }}
            >
              <div className="row" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 6 }}>
                <div className="row" style={{ gap: 8, fontWeight: 700, fontSize: 13.8 }}>
                  <span style={{ color: 'var(--accent)' }}>{stageIcon(s.id)}</span>
                  <span>{s.title}</span>
                </div>
                <Pill tone={badgeTone} sq>
                  <StatusIcon size={12} style={{ marginRight: 4 }} />
                  {s.status === 'ok'
                    ? '通过'
                    : s.status === 'warn'
                      ? '注意'
                      : s.status === 'err'
                        ? '异常'
                        : s.status === 'running'
                          ? '检测中'
                          : '待测'}
                  {s.elapsedMs !== undefined ? ` · ${s.elapsedMs}ms` : ''}
                </Pill>
              </div>

              <div style={{ fontSize: 12, color: 'var(--muted)', marginBottom: 8 }}>{s.subtitle}</div>
              <div style={{ fontWeight: 600, fontSize: 13, marginBottom: s.details.length > 0 ? 6 : 0 }}>
                {s.summary}
              </div>

              {s.details.length > 0 && (
                <div
                  className="mono"
                  style={{
                    fontSize: 11.8,
                    padding: '6px 8px',
                    borderRadius: 6,
                    background: 'var(--surface-2)',
                    display: 'flex',
                    flexDirection: 'column',
                    gap: 3,
                  }}
                >
                  {s.details.map((line, i) => (
                    <div key={i} style={{ wordBreak: 'break-all' }}>
                      {line}
                    </div>
                  ))}
                </div>
              )}

              {s.advice && (
                <div style={{ marginTop: 8 }}>
                  <Banner tone={s.status === 'err' ? 'err' : 'warn'}>{s.advice}</Banner>
                </div>
              )}
            </div>
          );
        })}
      </div>
    </div>
  );
};

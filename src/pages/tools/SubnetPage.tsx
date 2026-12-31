import React, { useEffect, useMemo, useState } from 'react';
import { Copy } from 'lucide-react';
import { useApp } from '../../context/AppContext';
import { copyText } from '../../utils/format';
import {
  BATCH_IP_TEMPLATE_PRESETS,
  batchProcessIpv4,
  calcIpv4Subnet,
  calcIpv6Subnet,
  detectRouteOverlaps,
  macToEui64,
  splitVlsm,
  subtractIpv4Cidrs,
  summarizeIpv4Cidrs,
  type BatchIpFormat,
  type OverlapRelation,
} from '../../utils/subnet';
import { Banner, CopyButton, Copyable, PageHeader, Pill, StatBox } from '../../components/ui';
import { SubTabRail, type SubTabItem } from '../../components/SubTabRail';

type SubnetTab = 'v4' | 'vlsm' | 'agg' | 'overlap' | 'batch' | 'v6';

const SUBNET_TAB_ITEMS: ReadonlyArray<SubTabItem<SubnetTab>> = [
  { id: 'v4', label: 'IPv4 CIDR', description: '子网掩码、反掩码、广播地址与可用主机范围', keywords: ['ipv4', 'cidr', 'mask', 'wildcard', '掩码'] },
  { id: 'vlsm', label: 'VLSM 拆分', description: '按各部门主机数需求自动划分子网块', keywords: ['vlsm', 'split', '拆分', '子网划分'] },
  { id: 'agg', label: '路由汇总', description: '将多条网段聚合成最小精确 CIDR 超网', keywords: ['aggregate', 'summary', 'supernet', '汇总', '聚合'] },
  { id: 'overlap', label: '冲突与差集', description: '检测重叠/重复路由，或从母网段扣减已用子网', keywords: ['overlap', 'conflict', 'subtract', '冲突', '差集', '重叠'] },
  { id: 'batch', label: 'IP 批处理', description: '去重排序、掩码互转与 ACL/路由脚本批量生成', keywords: ['batch', 'acl', 'sort', 'dedup', '批处理'] },
  { id: 'v6', label: 'IPv6 / EUI-64', description: 'IPv6 地址压缩展开、前缀计算与 MAC 转 EUI-64', keywords: ['ipv6', 'eui64', 'mac'] },
];

const OVERLAP_META: Record<OverlapRelation, { label: string; tone: 'err' | 'warn' | 'accent' }> = {
  duplicate: { label: '完全重复', tone: 'err' },
  contains: { label: '前者包含后者', tone: 'warn' },
  contained_by: { label: '后者包含前者', tone: 'warn' },
  overlap: { label: '交叉重叠', tone: 'err' },
};

export const SubnetPage: React.FC = () => {
  const { route, toast } = useApp();
  const [tab, setTab] = useState<SubnetTab>('v4');
  const [v4In, setV4In] = useState('192.168.1.10/24');
  const [vlsmBase, setVlsmBase] = useState('192.168.10.0/24');
  const [vlsmReq, setVlsmReq] = useState('办公区: 100\n服务器: 50\n访客: 20\n管理: 10');
  const [aggIn, setAggIn] = useState('10.0.0.0/24\n10.0.1.0/24\n10.0.2.0/24\n10.0.3.0/24\n10.0.8.0/24');

  // Qianyue-style route overlap detection & CIDR subtraction
  const [overlapIn, setOverlapIn] = useState(
    '10.10.0.0/16 # 总部汇总\n10.10.1.0/24 # 办公网段\n10.10.1.0 255.255.255.0 # 重复录入\n10.20.0.0/23 # 生产区\n10.20.1.128/25 # 数据库区\n172.16.10.1-172.16.10.50 # 管理段\n172.16.10.32/27 # 交叉段',
  );
  const [subBaseIn, setSubBaseIn] = useState('10.10.0.0/22');
  const [subExclIn, setSubExclIn] = useState('10.10.0.0/24\n10.10.1.0/25\n10.10.2.0/26');

  // Qianyue-style IP batch sort / dedup / mask convert / prefix-suffix & ACL template generator
  const [batchIn, setBatchIn] = useState(
    '10.0.10.0/24\n10.0.2.0 255.255.255.0\n10.0.1.0 0.0.0.255\n10.0.10.0/24\n192.168.20.1\n192.168.3.0/25',
  );
  const [batchSort, setBatchSort] = useState<'none' | 'asc' | 'desc'>('asc');
  const [batchDedup, setBatchDedup] = useState(true);
  const [batchFormat, setBatchFormat] = useState<BatchIpFormat>('template');
  const [batchPrefix, setBatchPrefix] = useState('permit ip source ');
  const [batchSuffix, setBatchSuffix] = useState('');
  const [batchTemplate, setBatchTemplate] = useState(BATCH_IP_TEMPLATE_PRESETS[0].template);
  const [batchStartIdx, setBatchStartIdx] = useState(5);
  const [batchStep, setBatchStep] = useState(5);

  const [v6In, setV6In] = useState('2001:db8:85a3::8a2e:370:7334/64');
  const [euiMac, setEuiMac] = useState('A4:83:E7:11:22:33');
  const [euiPrefix, setEuiPrefix] = useState('fe80::');

  useEffect(() => {
    if (route.query) {
      if (route.query.includes(':')) { setTab('v6'); setV6In(route.query); }
      else { setTab('v4'); setV4In(route.query); }
    }
  }, [route.query]);

  const v4 = useMemo(() => calcIpv4Subnet(v4In), [v4In]);
  const vlsm = useMemo(() => {
    const reqs = vlsmReq.split(/\r?\n/).map((line, i) => {
      const s = line.trim();
      if (!s) return null;
      const parts = s.split(/[:：,\s]+/);
      const last = Number(parts[parts.length - 1]);
      const label = parts.length > 1 ? parts.slice(0, -1).join(' ') : `子网 ${i + 1}`;
      return { label, hosts: last };
    }).filter((x): x is { label: string; hosts: number } => Boolean(x));
    return splitVlsm(vlsmBase, reqs);
  }, [vlsmBase, vlsmReq]);
  const agg = useMemo(() => summarizeIpv4Cidrs(aggIn.split(/\r?\n/)), [aggIn]);
  const overlapReport = useMemo(() => detectRouteOverlaps(overlapIn.split(/\r?\n/)), [overlapIn]);
  const subtractRes = useMemo(
    () => subtractIpv4Cidrs(subBaseIn.split(/\r?\n/), subExclIn.split(/\r?\n/)),
    [subBaseIn, subExclIn],
  );
  const batchRes = useMemo(
    () =>
      batchProcessIpv4(batchIn.split(/\r?\n/), {
        sort: batchSort,
        dedup: batchDedup,
        format: batchFormat,
        prefixText: batchPrefix,
        suffixText: batchSuffix,
        template: batchTemplate,
        startIndex: batchStartIdx,
        indexStep: batchStep,
      }),
    [batchIn, batchSort, batchDedup, batchFormat, batchPrefix, batchSuffix, batchTemplate, batchStartIdx, batchStep],
  );
  const v6 = useMemo(() => calcIpv6Subnet(v6In), [v6In]);
  const eui = useMemo(() => macToEui64(euiMac, euiPrefix), [euiMac, euiPrefix]);

  return (
    <div className="stack">
      <PageHeader
        title="子网掩码与 IP 工程计算"
        subtitle="IPv4/IPv6 CIDR、VLSM 拆分、路由汇总、路由重叠冲突检测、网段差集与批量 ACL/路由脚本生成"
        back
        badge={<Pill tone="ok">纯离线</Pill>}
      />

      <SubTabRail
        items={SUBNET_TAB_ITEMS}
        activeId={tab}
        onSelect={setTab}
        ariaLabel="子网计算器子功能"
        variant="seg"
        pickerMode="auto"
        searchPlaceholder="搜索子网功能（如 vlsm / 汇总 / 冲突 / ipv6）..."
      />

      {tab === 'v4' && (
        <div className="stack">
          <div className="card">
            <label className="label">输入 IPv4 / CIDR 或点分掩码（例如 192.168.1.10/24 或 10.0.0.1/255.255.240.0）</label>
            <input className="input mono" value={v4In} onChange={(e) => setV4In(e.target.value)} />
            {v4 && (
              <div style={{ marginTop: 12 }}>
                <div className="row" style={{ justifyContent: 'space-between', fontSize: 12, marginBottom: 4 }}>
                  <span>快捷调节前缀长度：<strong className="mono">/{v4.prefix}</strong></span>
                  <span style={{ color: 'var(--muted)' }}>蓝 = 网络位 ({v4.prefix}) · 绿 = 主机位 ({32 - v4.prefix})</span>
                </div>
                <input
                  type="range"
                  min={0}
                  max={32}
                  value={v4.prefix}
                  style={{ width: '100%' }}
                  onChange={(e) => setV4In(`${v4.ip}/${e.target.value}`)}
                />
                <div className="bit-bar" style={{ marginTop: 8 }}>
                  {[0, 1, 2, 3].map((oct) => (
                    <span key={oct} className="bit-octet">
                      {v4.binary.slice(oct * 8, oct * 8 + 8).split('').map((b, bi) => {
                        const pos = oct * 8 + bi;
                        return <span key={bi} className={`bit-cell ${pos < v4.prefix ? 'net' : 'host'}`}>{b}</span>;
                      })}
                    </span>
                  ))}
                </div>
              </div>
            )}
          </div>
          {!v4 ? (
            <Banner tone="err">无效的 IPv4 或子网掩码格式</Banner>
          ) : (
            <div className="card card-tight">
              <table className="np-table">
                <tbody>
                  {[
                    ['网络地址 (CIDR)', `${v4.network}/${v4.prefix}`],
                    ['子网掩码', v4.mask],
                    ['反掩码 (Wildcard)', v4.wildcard],
                    ['广播地址', v4.broadcast],
                    ['首个可用 IP', v4.firstUsable],
                    ['末个可用 IP', v4.lastUsable],
                    ['总地址数 / 可用主机数', `${v4.total.toLocaleString()} / ${v4.usable.toLocaleString()}${v4.prefix === 31 ? ' (RFC 3021 点对点)' : ''}`],
                    ['地址类别与范围', `${v4.cls} · ${v4.scope}`],
                  ].map(([k, val]) => (
                    <tr key={k}><td style={{ width: 200, color: 'var(--muted)' }}>{k}</td><td><Copyable value={val} /></td></tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}

      {tab === 'vlsm' && (
        <div className="stack">
          <div className="card">
            <label className="label">基础网段</label>
            <input className="input mono" value={vlsmBase} onChange={(e) => setVlsmBase(e.target.value)} />
            <label className="label" style={{ marginTop: 10 }}>每行一个需求（格式：名称: 主机数，或直接写数字）</label>
            <textarea className="textarea mono" value={vlsmReq} onChange={(e) => setVlsmReq(e.target.value)} />
          </div>
          {vlsm.error ? <Banner tone="err">{vlsm.error}</Banner> : (
            <div className="card card-tight">
              <div className="table-wrap">
                <table className="np-table">
                  <thead><tr><th>分组</th><th className="num">需求</th><th>分配 CIDR</th><th className="num">可用数</th><th>掩码</th><th>可用范围</th></tr></thead>
                  <tbody>
                    {vlsm.rows!.map((r, i) => (
                      <tr key={i}>
                        <td style={{ fontWeight: 600 }}>{r.label}</td>
                        <td className="num">{r.needed}</td>
                        <td><Copyable value={r.cidr} /></td>
                        <td className="num">{r.allocated}</td>
                        <td className="mono">{r.mask}</td>
                        <td className="mono">{r.range}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </div>
          )}
        </div>
      )}

      {tab === 'agg' && (
        <div className="io-split">
          <div className="io-pane io-h-med">
            <div className="io-pane-head">
              <div className="io-pane-title">
                <span className="io-pane-dot" />
                <span>输入待聚合的 IPv4 / CIDR（每行一条）</span>
              </div>
            </div>
            <textarea className="io-textarea mono" value={aggIn} onChange={(e) => setAggIn(e.target.value)} />
          </div>
          <div className="io-pane io-h-med">
            <div className="io-pane-head">
              <div className="io-pane-title">
                <span className="io-pane-dot ok" />
                <span>最小精确汇总结果</span>
              </div>
              <div className="io-pane-actions">
                {agg.cidrs && (
                  <button
                    type="button"
                    className="io-pane-btn"
                    title="复制汇总结果"
                    onClick={async () => {
                      if (await copyText(agg.cidrs!.join('\n'))) toast('已复制汇总结果');
                    }}
                  >
                    <Copy size={11} /> 复制
                  </button>
                )}
              </div>
            </div>
            {agg.error ? (
              <div style={{ padding: 10 }}><Banner tone="err">{agg.error}</Banner></div>
            ) : (
              <pre className="io-pre mono">{agg.cidrs!.join('\n')}</pre>
            )}
          </div>
        </div>
      )}

      {tab === 'overlap' && (
        <div className="stack">
          <div className="kpi-4">
            <StatBox label="有效网段" value={overlapReport.entries.length} />
            <StatBox
              label="冲突 / 重叠对"
              value={overlapReport.conflicts.length}
              tone={overlapReport.conflicts.length > 0 ? 'err' : 'ok'}
            />
            <StatBox label="聚合后路由数" value={overlapReport.mergedCidrs.length} tone="accent" />
            <StatBox label="覆盖总地址数" value={overlapReport.totalCoveredAddresses.toLocaleString()} />
          </div>

          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 6 }}>
              <label className="label" style={{ margin: 0 }}>
                路由重叠 / 冲突检测（支持 CIDR、点分掩码、反掩码、范围 `a-b` 及 `# 备注`）
              </label>
              {overlapReport.mergedCidrs.length > 0 && (
                <CopyButton text={overlapReport.mergedCidrs.join('\n')} label="复制去重汇总" />
              )}
            </div>
            <textarea
              className="textarea mono io-h-compact"
              value={overlapIn}
              onChange={(e) => setOverlapIn(e.target.value)}
            />
            {overlapReport.invalidLines.length > 0 && (
              <div style={{ marginTop: 8 }}>
                <Banner tone="warn">
                  有 {overlapReport.invalidLines.length} 行格式未能识别：
                  {overlapReport.invalidLines.map((x) => `第 ${x.lineNo} 行「${x.raw}」`).join('、')}
                </Banner>
              </div>
            )}
          </div>

          {overlapReport.conflicts.length === 0 ? (
            <Banner tone="ok">未发现任何路由重叠、包含或重复网段，地址规划干净无冲突。</Banner>
          ) : (
            <div className="card card-tight">
              <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '10px 14px', borderBottom: '1px solid var(--border)' }}>
                <strong style={{ fontSize: 13 }}>检测到 {overlapReport.conflicts.length} 组冲突关系</strong>
                <Pill tone="err" sq>割接 / VPN 对接请先消解冲突</Pill>
              </div>
              <div className="table-wrap">
                <table className="np-table">
                  <thead>
                    <tr>
                      <th>网段 A</th>
                      <th>关系</th>
                      <th>网段 B</th>
                      <th>重叠区间</th>
                      <th className="num">冲突地址数</th>
                    </tr>
                  </thead>
                  <tbody>
                    {overlapReport.conflicts.map((c, idx) => {
                      const meta = OVERLAP_META[c.relation];
                      return (
                        <tr key={idx}>
                          <td className="mono">
                            <div>
                              <span style={{ color: 'var(--muted)', marginRight: 6 }}>L{c.a.lineNo}</span>
                              <strong>{c.a.canonical}</strong>
                            </div>
                            {c.a.label && <div style={{ fontSize: 11, color: 'var(--muted)' }}>{c.a.label}</div>}
                          </td>
                          <td>
                            <Pill tone={meta.tone} sq>{meta.label}</Pill>
                          </td>
                          <td className="mono">
                            <div>
                              <span style={{ color: 'var(--muted)', marginRight: 6 }}>L{c.b.lineNo}</span>
                              <strong>{c.b.canonical}</strong>
                            </div>
                            {c.b.label && <div style={{ fontSize: 11, color: 'var(--muted)' }}>{c.b.label}</div>}
                          </td>
                          <td className="mono" style={{ fontSize: 12 }}>
                            {c.overlapStart === c.overlapEnd ? c.overlapStart : `${c.overlapStart} – ${c.overlapEnd}`}
                          </td>
                          <td className="num mono" style={{ fontWeight: 700, color: 'var(--err)' }}>
                            {c.overlapCount.toLocaleString()}
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            </div>
          )}

          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 8 }}>
              <strong style={{ fontSize: 13.5 }}>网段差集计算（大网段 − 已分配子网 = 剩余可用 CIDR）</strong>
              {subtractRes.remainingCidrs.length > 0 && (
                <CopyButton text={subtractRes.remainingCidrs.join('\n')} label="复制剩余 CIDR" />
              )}
            </div>
            <div className="grid-2" style={{ marginBottom: 10 }}>
              <div>
                <label className="label">总池基础网段（每行一条）</label>
                <textarea className="textarea mono io-h-compact" value={subBaseIn} onChange={(e) => setSubBaseIn(e.target.value)} />
              </div>
              <div>
                <label className="label">已使用 / 待排除子网（每行一条）</label>
                <textarea className="textarea mono io-h-compact" value={subExclIn} onChange={(e) => setSubExclIn(e.target.value)} />
              </div>
            </div>
            {subtractRes.error ? (
              <Banner tone="err">{subtractRes.error}</Banner>
            ) : (
              <div className="stack" style={{ gap: 8 }}>
                <div className="row-wrap" style={{ gap: 8, fontSize: 12, color: 'var(--muted)' }}>
                  <span>总池：{subtractRes.baseAddresses.toLocaleString()}</span>
                  <span>已扣除：{subtractRes.excludedAddresses.toLocaleString()}</span>
                  <span style={{ color: 'var(--ok)', fontWeight: 700 }}>
                    剩余可用：{subtractRes.remainingAddresses.toLocaleString()}（{subtractRes.remainingCidrs.length} 段）
                  </span>
                </div>
                <pre className="code-block" style={{ minHeight: 130, maxHeight: 320 }}>
                  {subtractRes.remainingCidrs.length > 0 ? subtractRes.remainingCidrs.join('\n') : '（已全部分配，无剩余网段）'}
                </pre>
              </div>
            )}
          </div>
        </div>
      )}

      {tab === 'batch' && (
        <div className="stack">
          <div className="card">
            <div className="row-wrap" style={{ gap: 10, justifyContent: 'space-between', marginBottom: 10 }}>
              <div className="row-wrap" style={{ gap: 8 }}>
                <select
                  className="select select-sm"
                  value={batchFormat}
                  onChange={(e) => setBatchFormat(e.target.value as BatchIpFormat)}
                >
                  <option value="template">模板生成（ACL / 路由 / 配置）</option>
                  <option value="cidr">转标准 CIDR（x.x.x.x/24）</option>
                  <option value="ip-mask">转 IP + 点分掩码</option>
                  <option value="ip-wildcard">转 IP + 通配符反掩码</option>
                  <option value="ip-only">仅提取网络/IP 地址</option>
                  <option value="range">转起止范围（a-b）</option>
                </select>
                <select
                  className="select select-sm"
                  value={batchSort}
                  onChange={(e) => setBatchSort(e.target.value as 'none' | 'asc' | 'desc')}
                >
                  <option value="asc">IP 数值升序</option>
                  <option value="desc">IP 数值降序</option>
                  <option value="none">保持原始顺序</option>
                </select>
                <label className="row" style={{ gap: 5, fontSize: 12.5, cursor: 'pointer' }}>
                  <input type="checkbox" checked={batchDedup} onChange={(e) => setBatchDedup(e.target.checked)} />
                  自动去重
                </label>
              </div>
              <div className="row-wrap" style={{ gap: 6 }}>
                <Pill tone="accent" mono>有效 {batchRes.validCount} 条</Pill>
                {batchRes.dedupRemoved > 0 && <Pill tone="ok" mono>已去重 {batchRes.dedupRemoved}</Pill>}
                {batchRes.invalidLines.length > 0 && <Pill tone="warn" mono>无效 {batchRes.invalidLines.length}</Pill>}
              </div>
            </div>

            {batchFormat === 'template' ? (
              <div className="stack" style={{ gap: 8, marginBottom: 10 }}>
                <div className="row-wrap" style={{ gap: 6 }}>
                  <span style={{ fontSize: 12, color: 'var(--muted)' }}>网工模板：</span>
                  {BATCH_IP_TEMPLATE_PRESETS.map((p) => (
                    <button
                      key={p.id}
                      type="button"
                      className={`chip${batchTemplate === p.template ? ' active' : ''}`}
                      onClick={() => setBatchTemplate(p.template)}
                      title={p.desc}
                    >
                      {p.label}
                    </button>
                  ))}
                </div>
                <div className="row-wrap" style={{ gap: 8 }}>
                  <input
                    className="input mono"
                    style={{ flex: '1 1 320px' }}
                    value={batchTemplate}
                    onChange={(e) => setBatchTemplate(e.target.value)}
                    placeholder="可用占位符: {net} {ip} {mask} {wildcard} {prefix} {cidr} {first} {last} {n} {n0}"
                  />
                  <label className="row" style={{ gap: 4, fontSize: 12, color: 'var(--muted)' }}>
                    起始序号
                    <input
                      className="input mono"
                      type="number"
                      style={{ width: 68 }}
                      value={batchStartIdx}
                      onChange={(e) => setBatchStartIdx(Number(e.target.value))}
                    />
                  </label>
                  <label className="row" style={{ gap: 4, fontSize: 12, color: 'var(--muted)' }}>
                    步长
                    <input
                      className="input mono"
                      type="number"
                      style={{ width: 60 }}
                      value={batchStep}
                      onChange={(e) => setBatchStep(Number(e.target.value))}
                    />
                  </label>
                </div>
                <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                  支持变量：<code>{'{net}'}</code> <code>{'{ip}'}</code> <code>{'{mask}'}</code> <code>{'{wildcard}'}</code>{' '}
                  <code>{'{prefix}'}</code> <code>{'{cidr}'}</code> <code>{'{first}'}</code> <code>{'{last}'}</code>{' '}
                  <code>{'{bcast}'}</code> <code>{'{n}'}</code>（按步长递增） <code>{'{n0}'}</code>（从 0 递增）
                </div>
              </div>
            ) : (
              <div className="grid-2" style={{ marginBottom: 10 }}>
                <div>
                  <label className="label">批量前缀（可选）</label>
                  <input className="input mono" value={batchPrefix} onChange={(e) => setBatchPrefix(e.target.value)} placeholder="如 permit ip source " />
                </div>
                <div>
                  <label className="label">批量后缀（可选）</label>
                  <input className="input mono" value={batchSuffix} onChange={(e) => setBatchSuffix(e.target.value)} placeholder="如  any" />
                </div>
              </div>
            )}

            <div className="io-split">
              <div className="io-pane io-h-med">
                <div className="io-pane-head">
                  <div className="io-pane-title">
                    <span className="io-pane-dot" />
                    <span>输入原始 IP / CIDR / 掩码列表（每行一条）</span>
                  </div>
                </div>
                <textarea className="io-textarea mono" value={batchIn} onChange={(e) => setBatchIn(e.target.value)} />
              </div>
              <div className="io-pane io-h-med">
                <div className="io-pane-head">
                  <div className="io-pane-title">
                    <span className="io-pane-dot ok" />
                    <span>批量输出结果</span>
                  </div>
                  <div className="io-pane-actions">
                    <button
                      type="button"
                      className="io-pane-btn"
                      title="复制全部输出"
                      disabled={batchRes.outputLines.length === 0}
                      onClick={async () => {
                        if (await copyText(batchRes.outputLines.join('\n'))) toast('已复制全部结果');
                      }}
                    >
                      <Copy size={11} /> 复制
                    </button>
                  </div>
                </div>
                <pre className="io-pre mono">{batchRes.outputLines.join('\n')}</pre>
              </div>
            </div>
          </div>
        </div>
      )}

      {tab === 'v6' && (
        <div className="stack">
          <div className="card">
            <label className="label">IPv6 / 前缀</label>
            <input className="input mono" value={v6In} onChange={(e) => setV6In(e.target.value)} />
            {v6 ? (
              <table className="np-table" style={{ marginTop: 10 }}>
                <tbody>
                  <tr><td style={{ width: 160, color: 'var(--muted)' }}>压缩格式</td><td><Copyable value={v6.compressed} /></td></tr>
                  <tr><td style={{ color: 'var(--muted)' }}>完整展开</td><td><Copyable value={v6.expanded} /></td></tr>
                  <tr><td style={{ color: 'var(--muted)' }}>所属前缀</td><td><Copyable value={`${v6.network}/${v6.prefix}`} /></td></tr>
                  <tr><td style={{ color: 'var(--muted)' }}>末地址</td><td><Copyable value={v6.last} /></td></tr>
                  <tr><td style={{ color: 'var(--muted)' }}>地址作用域</td><td><Pill tone="accent" sq>{v6.scope}</Pill></td></tr>
                </tbody>
              </table>
            ) : <div style={{ color: 'var(--err)', fontSize: 12, marginTop: 8 }}>无效 IPv6 地址</div>}
          </div>
          <div className="card">
            <strong style={{ fontSize: 13.5, display: 'block', marginBottom: 8 }}>MAC → IPv6 EUI-64 生成</strong>
            <div className="grid-2">
              <div><label className="label">MAC 地址</label><input className="input mono" value={euiMac} onChange={(e) => setEuiMac(e.target.value)} /></div>
              <div><label className="label">/64 前缀</label><input className="input mono" value={euiPrefix} onChange={(e) => setEuiPrefix(e.target.value)} /></div>
            </div>
            <div style={{ marginTop: 10 }}>
              {eui ? <Copyable value={eui} /> : <span style={{ color: 'var(--err)', fontSize: 12 }}>请输入有效的 MAC 地址与 IPv6 前缀</span>}
            </div>
          </div>
        </div>
      )}
    </div>
  );
};

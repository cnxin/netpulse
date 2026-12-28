import React, { useEffect, useMemo, useState } from 'react';
import { Copy, Play, RefreshCw, ShieldCheck } from 'lucide-react';
import {
  isTauriNative,
  nativeBridge,
  type SnmpDeviceSummary,
  type SnmpQueryResult,
  type SnmpTargetConfig,
} from '../../services/nativeBridge';
import { Banner, PageHeader, Pill } from '../../components/ui';
import { copyText } from '../../utils/format';
import { useApp } from '../../context/AppContext';

const WALK_PRESETS = [
  { label: 'System 基本信息', oid: '1.3.6.1.2.1.1' },
  { label: 'IF-MIB 接口表', oid: '1.3.6.1.2.1.2.2' },
  { label: 'ifXTable 64位表', oid: '1.3.6.1.2.1.31.1.1' },
  { label: 'IP 地址表', oid: '1.3.6.1.2.1.4.20' },
  { label: 'ARP 映射表', oid: '1.3.6.1.2.1.4.22' },
  { label: 'LLDP 邻接表', oid: '1.0.8802.1.1.2.1.4.1' },
  { label: 'Host 资源', oid: '1.3.6.1.2.1.25.1' },
];

function formatBytes(b: number): string {
  if (b >= 1e12) return `${(b / 1e12).toFixed(2)} TB`;
  if (b >= 1e9) return `${(b / 1e9).toFixed(2)} GB`;
  if (b >= 1e6) return `${(b / 1e6).toFixed(1)} MB`;
  if (b >= 1e3) return `${(b / 1e3).toFixed(1)} KB`;
  return `${b} B`;
}

export const SnmpPage: React.FC = () => {
  const { toast, route } = useApp();
  const native = isTauriNative();

  const [mode, setMode] = useState<'summary' | 'walk' | 'get'>('summary');
  const [host, setHost] = useState('192.168.1.1');

  useEffect(() => {
    if (route.path === '/tools/snmp' && route.query.trim()) {
      setHost(route.query.trim());
    }
  }, [route.path, route.query]);
  const [port, setPort] = useState('161');
  const [version, setVersion] = useState<'v1' | 'v2c' | 'v3'>('v2c');
  const [community, setCommunity] = useState('public');
  // SNMPv3 USM credentials strictly in-memory
  const [v3User, setV3User] = useState('');
  const [v3SecLevel, setV3SecLevel] = useState<'noAuthNoPriv' | 'authNoPriv' | 'authPriv'>('authPriv');
  const [v3AuthProto, setV3AuthProto] = useState<'md5' | 'sha1' | 'sha256'>('sha1');
  const [v3AuthPass, setV3AuthPass] = useState('');
  const [v3PrivPass, setV3PrivPass] = useState('');
  const [v3Context, setV3Context] = useState('');

  const [walkOid, setWalkOid] = useState('1.3.6.1.2.1.1');
  const [getOids, setGetOids] = useState('1.3.6.1.2.1.1.1.0\n1.3.6.1.2.1.1.3.0\n1.3.6.1.2.1.1.5.0');
  const [onlyUp, setOnlyUp] = useState(false);

  const [loading, setLoading] = useState(false);
  const [err, setErr] = useState('');
  const [summary, setSummary] = useState<SnmpDeviceSummary | null>(null);
  const [queryRes, setQueryRes] = useState<SnmpQueryResult | null>(null);

  const buildCfg = (): SnmpTargetConfig => ({
    host: host.trim(),
    port: Number(port) || 161,
    version,
    community: version === 'v3' ? undefined : community,
    v3Username: version === 'v3' ? v3User : undefined,
    v3SecLevel: version === 'v3' ? v3SecLevel : undefined,
    v3AuthProto: version === 'v3' ? v3AuthProto : undefined,
    v3AuthPassword: version === 'v3' ? v3AuthPass : undefined,
    v3PrivProto: version === 'v3' ? 'aes128' : undefined,
    v3PrivPassword: version === 'v3' ? v3PrivPass : undefined,
    v3ContextName: version === 'v3' && v3Context.trim() ? v3Context.trim() : undefined,
    timeoutMs: 3000,
  });

  const run = async () => {
    if (!native) {
      setErr('SNMP 需要原生 UDP 161 套接字，请在 NetPulse 桌面或移动端客户端中使用。');
      return;
    }
    setLoading(true);
    setErr('');
    try {
      const cfg = buildCfg();
      if (mode === 'summary') {
        const res = await nativeBridge.snmpSummary(cfg);
        setSummary(res);
      } else if (mode === 'walk') {
        const res = await nativeBridge.snmpWalk(cfg, walkOid.trim(), 250);
        setQueryRes(res);
      } else {
        const list = getOids
          .split(/[\r\n,\s]+/)
          .map((s) => s.trim())
          .filter(Boolean);
        const res = await nativeBridge.snmpGet(cfg, list);
        setQueryRes(res);
      }
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setLoading(false);
    }
  };

  const visibleIfs = useMemo(() => {
    if (!summary) return [];
    return onlyUp ? summary.interfaces.filter((x) => x.operStatus === 'up') : summary.interfaces;
  }, [summary, onlyUp]);

  return (
    <div className="stack">
      <PageHeader
        title="SNMP v1 / v2c / v3 设备巡检"
        subtitle="内置 ASN.1 BER 编解码与 SNMPv3 USM（MD5/SHA-1/SHA-256 认证 + AES-128-CFB 加密），支持一键接口与 64 位流量采集"
        badge={<Pill tone="ok">本地直连 · USM</Pill>}
        back
      />

      <Banner tone="accent">
        <ShieldCheck size={14} style={{ verticalAlign: '-2px', marginRight: 6 }} />
        安全承诺：Community 团体字与 SNMPv3 认证/加密口令严格仅存于当前会话内存，绝不写入磁盘或日志。
      </Banner>

      <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
        <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
          <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            <button type="button" className={`btn btn-sm${mode === 'summary' ? ' btn-primary' : ' btn-ghost'}`} onClick={() => setMode('summary')}>
              一键设备体检 (IF-MIB)
            </button>
            <button type="button" className={`btn btn-sm${mode === 'walk' ? ' btn-primary' : ' btn-ghost'}`} onClick={() => setMode('walk')}>
              MIB 子树 Walk
            </button>
            <button type="button" className={`btn btn-sm${mode === 'get' ? ' btn-primary' : ' btn-ghost'}`} onClick={() => setMode('get')}>
              指定 OID GET
            </button>
          </div>
          <button type="button" className="btn btn-cta btn-sm" onClick={() => void run()} disabled={loading || !host.trim()}>
            {loading ? <RefreshCw size={14} className="spin" /> : <Play size={14} />}
            {loading ? '采集中...' : '开始采集'}
          </button>
        </div>

        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(160px, 1fr))', gap: 10 }}>
          <div>
            <label className="label">设备 IP / 域名</label>
            <input className="input input-sm mono" value={host} onChange={(e) => setHost(e.target.value)} placeholder="192.168.1.1" />
          </div>
          <div>
            <label className="label">UDP 端口</label>
            <input className="input input-sm mono" value={port} onChange={(e) => setPort(e.target.value)} />
          </div>
          <div>
            <label className="label">协议版本</label>
            <select className="input input-sm" value={version} onChange={(e) => setVersion(e.target.value as 'v1' | 'v2c' | 'v3')}>
              <option value="v2c">SNMPv2c（支持 64位计数器）</option>
              <option value="v3">SNMPv3 (USM 安全认证)</option>
              <option value="v1">SNMPv1（老旧设备兼容）</option>
            </select>
          </div>
          {version !== 'v3' && (
            <div>
              <label className="label">Community 团体字</label>
              <input className="input input-sm mono" type="password" value={community} onChange={(e) => setCommunity(e.target.value)} />
            </div>
          )}
        </div>

        {version === 'v3' && (
          <div style={{ background: 'var(--surface-2)', border: '1px solid var(--border)', borderRadius: 12, padding: 12, display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(170px, 1fr))', gap: 10 }}>
            <div>
              <label className="label">USM 用户名</label>
              <input className="input input-sm mono" value={v3User} onChange={(e) => setV3User(e.target.value)} placeholder="snmp_ops" />
            </div>
            <div>
              <label className="label">安全级别</label>
              <select className="input input-sm" value={v3SecLevel} onChange={(e) => setV3SecLevel(e.target.value as 'noAuthNoPriv' | 'authNoPriv' | 'authPriv')}>
                <option value="authPriv">authPriv（认证 + AES-128 加密）</option>
                <option value="authNoPriv">authNoPriv（仅认证）</option>
                <option value="noAuthNoPriv">noAuthNoPriv（无认证加密）</option>
              </select>
            </div>
            {v3SecLevel !== 'noAuthNoPriv' && (
              <>
                <div>
                  <label className="label">认证算法</label>
                  <select className="input input-sm" value={v3AuthProto} onChange={(e) => setV3AuthProto(e.target.value as 'md5' | 'sha1' | 'sha256')}>
                    <option value="sha256">HMAC-SHA-256</option>
                    <option value="sha1">HMAC-SHA-1</option>
                    <option value="md5">HMAC-MD5</option>
                  </select>
                </div>
                <div>
                  <label className="label">认证口令 (≥8位)</label>
                  <input className="input input-sm mono" type="password" value={v3AuthPass} onChange={(e) => setV3AuthPass(e.target.value)} />
                </div>
              </>
            )}
            {v3SecLevel === 'authPriv' && (
              <div>
                <label className="label">AES-128-CFB 加密口令</label>
                <input className="input input-sm mono" type="password" value={v3PrivPass} onChange={(e) => setV3PrivPass(e.target.value)} />
              </div>
            )}
            <div>
              <label className="label">Context Name（可选）</label>
              <input className="input input-sm mono" value={v3Context} onChange={(e) => setV3Context(e.target.value)} placeholder="默认空" />
            </div>
          </div>
        )}

        {mode === 'walk' && (
          <div style={{ display: 'flex', flexDirection: 'column', gap: 8 }}>
            <input className="input input-sm mono" value={walkOid} onChange={(e) => setWalkOid(e.target.value)} placeholder="输入根 OID，如 1.3.6.1.2.1.1" />
            <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
              {WALK_PRESETS.map((pr) => (
                <button key={pr.oid} type="button" className="chip" onClick={() => setWalkOid(pr.oid)}>
                  {pr.label}
                </button>
              ))}
            </div>
          </div>
        )}

        {mode === 'get' && (
          <div>
            <label className="label">OID 列表（每行一个）</label>
            <textarea className="input mono" rows={3} value={getOids} onChange={(e) => setGetOids(e.target.value)} />
          </div>
        )}
      </div>

      {err && <Banner tone="err">{err}</Banner>}

      {mode === 'summary' && summary && (
        <div className="stack">
          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 10 }}>
              <strong>{summary.sysName || summary.host}</strong>
              <div style={{ display: 'flex', gap: 6 }}>
                <Pill tone="accent">{summary.version}</Pill>
                <Pill tone="neutral">{summary.elapsedMs} ms</Pill>
              </div>
            </div>
            <div className="grid-2" style={{ fontSize: 13 }}>
              <div><span className="stat-label">系统描述</span><div>{summary.sysDescr || '—'}</div></div>
              <div><span className="stat-label">运行时间 (sysUpTime)</span><div className="mono">{summary.sysUptime || '—'}</div></div>
              <div><span className="stat-label">位置 (sysLocation)</span><div>{summary.sysLocation || '—'}</div></div>
              <div><span className="stat-label">联系人 / ObjectID</span><div className="mono">{summary.sysContact || summary.sysObjectId || '—'}</div></div>
            </div>
          </div>

          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 10 }}>
              <strong>接口表（共 {summary.interfaces.length} 个，UP {summary.interfaces.filter((x) => x.operStatus === 'up').length} 个）</strong>
              <label style={{ display: 'inline-flex', alignItems: 'center', gap: 6, fontSize: 12.5 }}>
                <input type="checkbox" checked={onlyUp} onChange={(e) => setOnlyUp(e.target.checked)} />
                仅看 Oper=UP 接口
              </label>
            </div>
            <div style={{ overflowX: 'auto' }}>
              <table className="table">
                <thead>
                  <tr>
                    <th>#</th>
                    <th>接口名</th>
                    <th>描述 (Alias)</th>
                    <th>状态</th>
                    <th>速率</th>
                    <th>入流量</th>
                    <th>出流量</th>
                    <th>错包 (In/Out)</th>
                  </tr>
                </thead>
                <tbody>
                  {visibleIfs.map((i) => (
                    <tr key={i.index}>
                      <td className="mono">{i.index}</td>
                      <td className="mono">
                        {i.name} {i.uses64bit && <Pill tone="accent">64b</Pill>}
                      </td>
                      <td style={{ fontSize: 12, color: 'var(--muted)' }}>{i.alias || '—'}</td>
                      <td>
                        <Pill tone={i.operStatus === 'up' ? 'ok' : 'neutral'}>
                          {i.adminStatus}/{i.operStatus}
                        </Pill>
                      </td>
                      <td className="mono">{i.speedMbps > 0 ? `${i.speedMbps} Mbps` : '—'}</td>
                      <td className="mono">{formatBytes(i.inOctets)}</td>
                      <td className="mono">{formatBytes(i.outOctets)}</td>
                      <td className="mono" style={{ color: i.inErrors + i.outErrors > 0 ? 'var(--err)' : undefined }}>
                        {i.inErrors} / {i.outErrors}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>
        </div>
      )}

      {mode !== 'summary' && queryRes && (
        <div className="card">
          <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 10 }}>
            <strong>
              采集到 {queryRes.varBinds.length} 条记录（{queryRes.version} · {queryRes.elapsedMs} ms）
            </strong>
            <button
              type="button"
              className="btn btn-sm btn-ghost"
              onClick={async () => {
                const txt = queryRes.varBinds.map((v) => `${v.oid} = ${v.valueType}: ${v.value}`).join('\n');
                toast((await copyText(txt)) ? '已复制 OID 结果' : '复制失败');
              }}
            >
              <Copy size={13} /> 复制全部
            </button>
          </div>
          {queryRes.note && <Banner tone="warn">{queryRes.note}</Banner>}
          <div style={{ overflowX: 'auto', maxHeight: 420 }}>
            <table className="table">
              <thead>
                <tr>
                  <th>OID</th>
                  <th>类型</th>
                  <th>值</th>
                </tr>
              </thead>
              <tbody>
                {queryRes.varBinds.map((v, idx) => (
                  <tr key={`${v.oid}-${idx}`}>
                    <td className="mono" style={{ fontSize: 12 }}>{v.oid}</td>
                    <td><Pill tone="neutral">{v.valueType}</Pill></td>
                    <td className="mono" style={{ wordBreak: 'break-all' }}>{v.value}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}
    </div>
  );
};

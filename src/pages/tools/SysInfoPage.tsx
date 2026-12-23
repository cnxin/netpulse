import React, { useCallback, useEffect, useMemo, useState } from 'react';
import { Cpu, Network, Radio, RefreshCw, Route, Search, Shield } from 'lucide-react';
import { OUI_VENDORS } from '../../data/reference';
import {
  isTauriNative,
  nativeBridge,
  type NativeSystemNetInfo,
  type RoutesAndPortsResult,
} from '../../services/nativeBridge';
import { Banner, Copyable, PageHeader, Pill, StatBox } from '../../components/ui';

function ouiVendor(mac: string): string {
  const oui = mac.replace(/[^0-9A-Fa-f]/g, '').toUpperCase().slice(0, 6);
  return OUI_VENDORS[oui] ?? '未知厂商';
}

type SysTab = 'net' | 'routes' | 'ports' | 'arp';

export const SysInfoPage: React.FC = () => {
  const native = isTauriNative();
  const [tab, setTab] = useState<SysTab>('net');
  const [info, setInfo] = useState<NativeSystemNetInfo | null>(null);
  const [rp, setRp] = useState<RoutesAndPortsResult | null>(null);
  const [filter, setFilter] = useState('');
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    if (!native) return;
    setLoading(true);
    setError(null);
    try {
      const [sysRes, rpRes] = await Promise.all([
        nativeBridge.systemInfo(),
        nativeBridge.routesAndPorts(),
      ]);
      setInfo(sysRes);
      setRp(rpRes);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setLoading(false);
    }
  }, [native]);

  useEffect(() => {
    void load();
  }, [load]);

  const kw = filter.trim().toLowerCase();

  const filteredRoutes = useMemo(() => {
    if (!rp) return [];
    if (!kw) return rp.routes;
    return rp.routes.filter(
      (r) =>
        r.destination.toLowerCase().includes(kw) ||
        r.gateway.toLowerCase().includes(kw) ||
        r.interface.toLowerCase().includes(kw) ||
        r.netmask.toLowerCase().includes(kw),
    );
  }, [rp, kw]);

  const filteredPorts = useMemo(() => {
    if (!rp) return [];
    if (!kw) return rp.listeningPorts;
    return rp.listeningPorts.filter(
      (p) =>
        String(p.port).includes(kw) ||
        p.localAddr.toLowerCase().includes(kw) ||
        p.processName.toLowerCase().includes(kw) ||
        p.proto.toLowerCase().includes(kw) ||
        String(p.pid ?? '').includes(kw),
    );
  }, [rp, kw]);

  const filteredArp = useMemo(() => {
    if (!info) return [];
    if (!kw) return info.arpEntries;
    return info.arpEntries.filter(
      (a) =>
        a.ip.toLowerCase().includes(kw) ||
        a.mac.toLowerCase().includes(kw) ||
        ouiVendor(a.mac).toLowerCase().includes(kw),
    );
  }, [info, kw]);

  const primaryIface = useMemo(() => {
    if (!info?.primaryIpv4) return null;
    return info.interfaces.find((iface) => iface.ipv4 === info.primaryIpv4) ?? null;
  }, [info]);

  const isOnLinkGateway = (gw: string) =>
    gw.includes('链路上') || gw.includes('直连') || gw.toLowerCase().includes('on-link') || gw.startsWith('link#');

  return (
    <div className="stack">
      <PageHeader
        title="本机网络、路由与监听端口"
        subtitle="Rust 原生读取网卡、默认网关、完整系统路由表、进程监听端口 (PID)、系统代理与 ARP 邻接表"
        back
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? 'Rust 原生' : '仅桌面端可用'}</Pill>}
        actions={
          native ? (
            <button type="button" className="btn btn-sm" onClick={() => void load()} disabled={loading}>
              <RefreshCw size={13} className={loading ? 'spin' : ''} />
              刷新全部
            </button>
          ) : undefined
        }
      />

      {!native && (
        <Banner tone="warn">
          浏览器沙盒无法读取本机网卡、路由表与进程监听端口，请在 NetPulse v3.0 桌面客户端中查看。
        </Banner>
      )}
      {error && <Banner tone="err">{error}</Banner>}

      {info && (
        <>
          <div className="grid-4">
            <StatBox
              label="主机 / 系统"
              value={
                <span style={{ display: 'block', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }} title={info.hostname}>
                  {info.hostname}
                </span>
              }
              sub={`${info.os} / ${info.arch}`}
            />
            <StatBox
              label="主内网 IPv4"
              value={info.primaryIpv4 ? <Copyable value={info.primaryIpv4} label="已复制主内网 IPv4" /> : '—'}
              sub={
                info.primaryCidr ? (
                  <>
                    <span style={{ fontFamily: 'var(--font-sans)' }}>网段</span>
                    <Copyable value={info.primaryCidr} label="已复制内网 CIDR" />
                  </>
                ) : undefined
              }
              tone="ok"
            />
            <StatBox
              label="默认网关"
              value={info.defaultGateway ? <Copyable value={info.defaultGateway} label="已复制默认网关" /> : '—'}
              sub={primaryIface ? `出接口 ${primaryIface.name}` : undefined}
              tone="accent"
            />
            <StatBox
              label="系统代理"
              value={
                (info.proxy.httpsEnabled || info.proxy.httpEnabled) && (info.proxy.httpsProxy || info.proxy.httpProxy)
                  ? <Copyable value={info.proxy.httpsProxy || info.proxy.httpProxy || ''} label="已复制系统代理" />
                  : '直连'
              }
              sub={info.proxy.httpsEnabled || info.proxy.httpEnabled ? 'HTTP / HTTPS 系统代理已启用' : '未启用系统代理'}
              tone={info.proxy.httpsEnabled || info.proxy.httpEnabled ? 'warn' : undefined}
            />
          </div>

          <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
            <div className="seg">
              <button type="button" className={`seg-btn${tab === 'net' ? ' active' : ''}`} onClick={() => setTab('net')}>
                <Network size={13} /> 网卡与代理 ({info.interfaces.length})
              </button>
              <button type="button" className={`seg-btn${tab === 'routes' ? ' active' : ''}`} onClick={() => setTab('routes')}>
                <Route size={13} /> 路由表 ({rp?.routes.length ?? 0})
              </button>
              <button type="button" className={`seg-btn${tab === 'ports' ? ' active' : ''}`} onClick={() => setTab('ports')}>
                <Radio size={13} /> 监听端口与进程 ({rp?.listeningPorts.length ?? 0})
              </button>
              <button type="button" className={`seg-btn${tab === 'arp' ? ' active' : ''}`} onClick={() => setTab('arp')}>
                <Cpu size={13} /> ARP 邻接表 ({info.arpEntries.length})
              </button>
            </div>

            {tab !== 'net' && (
              <div style={{ position: 'relative', width: 240, maxWidth: '100%' }}>
                <Search size={14} style={{ position: 'absolute', left: 10, top: 9, color: 'var(--muted)' }} />
                <input
                  className="input input-sm"
                  style={{ width: '100%', paddingLeft: 30 }}
                  value={filter}
                  onChange={(e) => setFilter(e.target.value)}
                  placeholder="筛选 IP / 端口 / 进程 / 网关..."
                />
              </div>
            )}
          </div>

          {tab === 'net' && (
            <>
              <div className="card">
                <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 14, marginBottom: 10 }}>
                  <Network size={16} />
                  本地网络接口（{info.interfaces.length}）
                </div>
                <div className="table-wrap">
                  <table className="np-table">
                    <thead>
                      <tr>
                        <th>接口名</th>
                        <th>IPv4 / 真实网段</th>
                        <th>IPv6</th>
                        <th>MAC 地址</th>
                      </tr>
                    </thead>
                    <tbody>
                      {info.interfaces.map((iface, idx) => (
                        <tr key={`${iface.name}-${idx}`}>
                          <td className="mono"><strong>{iface.name}</strong></td>
                          <td>
                            {iface.ipv4 ? (
                              <div>
                                <Copyable value={iface.ipv4} />
                                {iface.ipv4Cidr && (
                                  <div className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>
                                    {iface.ipv4Cidr}{iface.ipv4Mask ? ` · ${iface.ipv4Mask}` : ''}
                                  </div>
                                )}
                              </div>
                            ) : '—'}
                          </td>
                          <td className="mono" style={{ wordBreak: 'break-all' }}>{iface.ipv6 ?? '—'}</td>
                          <td>{iface.mac ? <Copyable value={iface.mac} /> : '—'}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </div>

              <div className="card">
                <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 14, marginBottom: 10 }}>
                  <Shield size={16} />
                  系统代理状态
                </div>
                <table className="np-table">
                  <tbody>
                    <tr><td style={{ width: 180, color: 'var(--muted)' }}>HTTP 代理</td><td className="mono">{info.proxy.httpEnabled ? info.proxy.httpProxy : '关闭'}</td></tr>
                    <tr><td style={{ color: 'var(--muted)' }}>HTTPS 代理</td><td className="mono">{info.proxy.httpsEnabled ? info.proxy.httpsProxy : '关闭'}</td></tr>
                    <tr><td style={{ color: 'var(--muted)' }}>PAC 自动配置</td><td className="mono">{info.proxy.pacEnabled ? info.proxy.pacUrl : '关闭'}</td></tr>
                  </tbody>
                </table>
              </div>
            </>
          )}

          {tab === 'routes' && (
            <div className="card card-tight">
              {filteredRoutes.length === 0 ? (
                <div className="empty-state">未匹配到路由条目</div>
              ) : (
                <div className="table-wrap">
                  <table className="np-table">
                    <thead>
                      <tr>
                        <th>目的网段 (Destination)</th>
                        <th>掩码 (Netmask)</th>
                        <th>下一跳网关 (Gateway)</th>
                        <th>出接口</th>
                        <th>标志 / 跃点数</th>
                      </tr>
                    </thead>
                    <tbody>
                      {filteredRoutes.map((r, i) => (
                        <tr key={`${r.destination}-${r.gateway}-${i}`}>
                          <td className="mono" style={{ fontWeight: 600 }}>{r.destination}</td>
                          <td className="mono" style={{ color: 'var(--muted)' }}>{r.netmask}</td>
                          <td className="mono">
                            {isOnLinkGateway(r.gateway) ? (
                              <Pill tone="neutral" sq>{r.gateway}</Pill>
                            ) : (
                              <Copyable value={r.gateway} label="已复制下一跳网关" />
                            )}
                          </td>
                          <td className="mono">{r.interface}</td>
                          <td className="mono" style={{ color: 'var(--muted)' }}>{r.flagsOrMetric}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
          )}

          {tab === 'ports' && (
            <div className="card card-tight">
              {filteredPorts.length === 0 ? (
                <div className="empty-state">未匹配到监听端口（部分系统进程需管理员权限可见）</div>
              ) : (
                <div className="table-wrap">
                  <table className="np-table">
                    <thead>
                      <tr>
                        <th>协议</th>
                        <th>监听端口</th>
                        <th>绑定地址</th>
                        <th>状态</th>
                        <th>PID</th>
                        <th>进程名</th>
                      </tr>
                    </thead>
                    <tbody>
                      {filteredPorts.map((p, i) => (
                        <tr key={`${p.proto}-${p.localAddr}-${p.port}-${p.pid}-${i}`}>
                          <td><Pill tone={p.proto === 'TCP' ? 'accent' : 'violet'} sq mono>{p.proto}</Pill></td>
                          <td className="mono" style={{ fontWeight: 700 }}>{p.port}</td>
                          <td className="mono">{p.localAddr}</td>
                          <td><Pill tone="ok" sq>{p.state}</Pill></td>
                          <td className="mono" style={{ color: 'var(--muted)' }}>{p.pid ?? '—'}</td>
                          <td className="mono" style={{ fontWeight: 600 }}>{p.processName}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
          )}

          {tab === 'arp' && (
            <div className="card card-tight">
              {filteredArp.length === 0 ? (
                <div className="empty-state">ARP 邻居缓存为空</div>
              ) : (
                <div className="table-wrap">
                  <table className="np-table">
                    <thead>
                      <tr>
                        <th>IP 地址</th>
                        <th>MAC 地址</th>
                        <th>离线厂商 (OUI)</th>
                      </tr>
                    </thead>
                    <tbody>
                      {filteredArp.map((row) => (
                        <tr key={row.ip}>
                          <td><Copyable value={row.ip} /></td>
                          <td><Copyable value={row.mac} /></td>
                          <td>{ouiVendor(row.mac)}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
          )}
        </>
      )}
    </div>
  );
};

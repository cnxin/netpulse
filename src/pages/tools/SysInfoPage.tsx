import React, { useCallback, useEffect, useState } from 'react';
import { Cpu, Network, RefreshCw, Shield } from 'lucide-react';
import { OUI_VENDORS } from '../../data/reference';
import { isTauriNative, nativeBridge, type NativeSystemNetInfo } from '../../services/nativeBridge';
import { Banner, Copyable, PageHeader, Pill, StatBox } from '../../components/ui';

function ouiVendor(mac: string): string {
  const oui = mac.replace(/[^0-9A-Fa-f]/g, '').toUpperCase().slice(0, 6);
  return OUI_VENDORS[oui] ?? '未知厂商';
}

export const SysInfoPage: React.FC = () => {
  const native = isTauriNative();
  const [info, setInfo] = useState<NativeSystemNetInfo | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    if (!native) return;
    setLoading(true);
    setError(null);
    try {
      const res = await nativeBridge.systemInfo();
      setInfo(res);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setLoading(false);
    }
  }, [native]);

  useEffect(() => {
    void load();
  }, [load]);

  return (
    <div className="stack">
      <PageHeader
        title="本机网络与系统代理"
        subtitle="Rust 原生读取本机网卡、默认网关、系统代理（Windows 注册表 / macOS scutil）与 ARP 邻居表"
        back
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? 'Rust 原生' : '仅桌面端可用'}</Pill>}
        actions={
          native ? (
            <button type="button" className="btn btn-sm" onClick={() => void load()} disabled={loading}>
              <RefreshCw size={13} className={loading ? 'spin' : ''} />
              刷新
            </button>
          ) : undefined
        }
      />

      {!native && (
        <Banner tone="warn">
          浏览器环境无法读取系统网卡、网关与 ARP 表，请在 NetPulse v3.0 桌面客户端中查看。
        </Banner>
      )}
      {error && <Banner tone="err">{error}</Banner>}

      {info && (
        <>
          <div className="grid-4">
            <StatBox label="主机 / 系统" value={`${info.hostname} (${info.os}/${info.arch})`} />
            <StatBox label="主内网 IPv4" value={info.primaryIpv4 ? <Copyable value={info.primaryIpv4} /> : '—'} tone="ok" />
            <StatBox label="默认网关" value={info.defaultGateway ? <Copyable value={info.defaultGateway} /> : '—'} tone="accent" />
            <StatBox
              label="系统代理"
              value={
                info.proxy.httpsEnabled || info.proxy.httpEnabled
                  ? info.proxy.httpsProxy || info.proxy.httpProxy
                  : '未开启'
              }
              tone={info.proxy.httpsEnabled || info.proxy.httpEnabled ? 'warn' : undefined}
            />
          </div>

          <div className="card">
            <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 14, marginBottom: 10 }}>
              <Network size={16} />
              本地网络接口（{info.interfaces.length}）
            </div>
            <table className="np-table">
              <thead>
                <tr>
                  <th>接口名</th>
                  <th>IPv4</th>
                  <th>IPv6</th>
                  <th>MAC 地址</th>
                </tr>
              </thead>
              <tbody>
                {info.interfaces.map((iface, idx) => (
                  <tr key={`${iface.name}-${idx}`}>
                    <td className="mono"><strong>{iface.name}</strong></td>
                    <td>{iface.ipv4 ? <Copyable value={iface.ipv4} /> : '—'}</td>
                    <td className="mono" style={{ wordBreak: 'break-all' }}>{iface.ipv6 ?? '—'}</td>
                    <td>{iface.mac ? <Copyable value={iface.mac} /> : '—'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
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

          <div className="card">
            <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 14, marginBottom: 10 }}>
              <Cpu size={16} />
              系统 ARP 邻居缓存（{info.arpEntries.length}）
            </div>
            {info.arpEntries.length === 0 ? (
              <div className="empty-state">ARP 缓存为空。</div>
            ) : (
              <table className="np-table">
                <thead>
                  <tr>
                    <th>IP 地址</th>
                    <th>MAC 地址</th>
                    <th>离线厂商 (OUI)</th>
                  </tr>
                </thead>
                <tbody>
                  {info.arpEntries.map((row) => (
                    <tr key={row.ip}>
                      <td><Copyable value={row.ip} /></td>
                      <td><Copyable value={row.mac} /></td>
                      <td>{ouiVendor(row.mac)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>
        </>
      )}
    </div>
  );
};

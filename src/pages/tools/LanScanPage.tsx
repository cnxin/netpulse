import React, { useEffect, useState } from 'react';
import { Play, Radar, RefreshCw } from 'lucide-react';
import { OUI_VENDORS } from '../../data/reference';
import { isTauriNative, nativeBridge, type NativeLanScanResult } from '../../services/nativeBridge';
import { Banner, Copyable, PageHeader, Pill, StatBox } from '../../components/ui';

function lookupVendor(mac: string | null): string {
  if (!mac) return '—';
  const oui = mac.replace(/[^0-9A-Fa-f]/g, '').toUpperCase().slice(0, 6);
  return OUI_VENDORS[oui] ?? '未知厂商';
}

export const LanScanPage: React.FC = () => {
  const native = isTauriNative();
  const [cidr, setCidr] = useState('192.168.1.0/24');
  const [timeoutMs, setTimeoutMs] = useState(350);
  const [concurrency, setConcurrency] = useState(96);
  const [scanning, setScanning] = useState(false);
  const [result, setResult] = useState<NativeLanScanResult | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!native) return;
    void nativeBridge.systemInfo().then((info) => {
      if (info.primaryIpv4) {
        const parts = info.primaryIpv4.split('.');
        if (parts.length === 4) {
          setCidr(`${parts[0]}.${parts[1]}.${parts[2]}.0/24`);
        }
      }
    }).catch(() => {});
  }, [native]);

  const runScan = async () => {
    setScanning(true);
    setError(null);
    try {
      const res = await nativeBridge.lanScan(cidr.trim(), timeoutMs, concurrency);
      setResult(res);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setScanning(false);
    }
  };

  return (
    <div className="stack">
      <PageHeader
        title="局域网设备扫描"
        subtitle="Rust Tokio 高并发子网扫描 + OS ARP 邻居表合并 + 离线 OUI 厂商识别"
        back
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? 'Rust 原生' : '仅桌面端可用'}</Pill>}
      />

      {!native && (
        <Banner tone="warn">
          浏览器沙盒不允许访问局域网 ARP 与任意内网端口，请在 NetPulse v3.0 桌面客户端中使用本工具。
        </Banner>
      )}

      <div className="card">
        <div className="row-wrap" style={{ gap: 10, alignItems: 'flex-end' }}>
          <div style={{ flex: 2, minWidth: 200 }}>
            <label className="label">目标网段（IPv4 CIDR，最大 /22）</label>
            <input
              className="input mono"
              value={cidr}
              onChange={(e) => setCidr(e.target.value)}
              placeholder="192.168.1.0/24"
              disabled={!native || scanning}
            />
          </div>
          <div style={{ width: 120 }}>
            <label className="label">单端口超时 (ms)</label>
            <input
              className="input mono"
              type="number"
              value={timeoutMs}
              onChange={(e) => setTimeoutMs(Number(e.target.value) || 350)}
              disabled={!native || scanning}
            />
          </div>
          <div style={{ width: 110 }}>
            <label className="label">并发协程</label>
            <input
              className="input mono"
              type="number"
              value={concurrency}
              onChange={(e) => setConcurrency(Number(e.target.value) || 96)}
              disabled={!native || scanning}
            />
          </div>
          <button
            type="button"
            className="btn btn-cta"
            disabled={!native || scanning}
            onClick={() => void runScan()}
          >
            {scanning ? <RefreshCw size={14} className="spin" /> : <Play size={14} />}
            {scanning ? '扫描中…' : '开始扫描'}
          </button>
        </div>
        {error && (
          <div style={{ marginTop: 12 }}>
            <Banner tone="err">{error}</Banner>
          </div>
        )}
      </div>

      {result && (
        <>
          <div className="grid-4">
            <StatBox label="扫描网段" value={<span className="mono">{result.cidr}</span>} />
            <StatBox label="探测主机数" value={result.scannedCount} />
            <StatBox label="发现在线设备" value={result.hosts.length} tone="ok" />
            <StatBox label="总耗时" value={`${result.elapsedMs} ms`} tone="accent" />
          </div>

          <div className="card">
            <div className="row" style={{ justifyContent: 'space-between', marginBottom: 10 }}>
              <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 14 }}>
                <Radar size={16} />
                局域网在线主机（{result.hosts.length}）
              </div>
            </div>
            {result.hosts.length === 0 ? (
              <div className="empty-state">未发现响应主机，请确认网段或本机防火墙设置。</div>
            ) : (
              <table className="np-table">
                <thead>
                  <tr>
                    <th>IP 地址</th>
                    <th>MAC 地址</th>
                    <th>厂商 (OUI)</th>
                    <th>延迟</th>
                    <th>开放探测端口</th>
                    <th>发现来源</th>
                  </tr>
                </thead>
                <tbody>
                  {result.hosts.map((h) => (
                    <tr key={h.ip}>
                      <td><Copyable value={h.ip} /></td>
                      <td>{h.mac ? <Copyable value={h.mac} /> : <span style={{ color: 'var(--muted)' }}>—</span>}</td>
                      <td>{lookupVendor(h.mac)}</td>
                      <td className="mono">{h.rttMs != null ? `${h.rttMs} ms` : '—'}</td>
                      <td className="mono">
                        {h.openPorts.length > 0 ? h.openPorts.join(', ') : <span style={{ color: 'var(--muted)' }}>—</span>}
                      </td>
                      <td><Pill sq>{h.source}</Pill></td>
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

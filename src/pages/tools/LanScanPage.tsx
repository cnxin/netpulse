import React, { useEffect, useMemo, useRef, useState } from 'react';
import { ChevronDown, ChevronUp, Play, Radar, RefreshCw, SlidersHorizontal } from 'lucide-react';
import { OUI_VENDORS } from '../../data/reference';
import { useApp } from '../../context/AppContext';
import {
  isTauriNative,
  nativeBridge,
  type LocalInterfaceRow,
  type NativeLanScanResult,
  type NativeSystemNetInfo,
} from '../../services/nativeBridge';
import { Banner, CopyButton, Copyable, PageHeader, Pill, StatBox } from '../../components/ui';

function lookupVendor(mac: string | null): string {
  if (!mac) return '—';
  const oui = mac.replace(/[^0-9A-Fa-f]/g, '').toUpperCase().slice(0, 6);
  return OUI_VENDORS[oui] ?? '未知厂商';
}

function hostCapacityForPrefix(prefix: number): number {
  if (prefix >= 32) return 1;
  if (prefix === 31) return 2;
  return Math.max(0, Math.pow(2, 32 - prefix) - 2);
}

/** If a detected interface has a huge mask (< /20, e.g. /16 or /8), narrow scan suggestion to its containing /22. */
function scannableCidrForNic(nic: LocalInterfaceRow): { cidr: string; clampedFrom: string | null } {
  if (!nic.ipv4 || !nic.ipv4Cidr) {
    return { cidr: '192.168.1.0/24', clampedFrom: null };
  }
  const prefix = nic.ipv4Prefix ?? Number(nic.ipv4Cidr.split('/')[1] || 24);
  if (prefix >= 20 && prefix <= 32) {
    return { cidr: nic.ipv4Cidr, clampedFrom: null };
  }
  const octets = nic.ipv4.split('.').map(Number);
  if (octets.length === 4 && octets.every((n) => Number.isInteger(n) && n >= 0 && n <= 255)) {
    const net22Third = octets[2] & 0xfc;
    return {
      cidr: `${octets[0]}.${octets[1]}.${net22Third}.0/22`,
      clampedFrom: nic.ipv4Cidr,
    };
  }
  return { cidr: nic.ipv4Cidr, clampedFrom: null };
}

function friendlyNicLabel(name: string): string {
  const l = name.toLowerCase();
  if (l === 'en0' || l.startsWith('wlan') || l.includes('wi-fi')) return `Wi-Fi (${name})`;
  if (l.startsWith('en') || l.startsWith('eth') || l.includes('以太网') || l.includes('ethernet')) return `有线 (${name})`;
  if (l.startsWith('utun') || l.startsWith('tun') || l.startsWith('wg') || l.includes('clash') || l.includes('tailscale')) {
    return `隧道 (${name})`;
  }
  return name;
}

interface DetectedSubnetOption {
  label: string;
  nicName: string;
  ip: string;
  realCidr: string;
  scanCidr: string;
  mask: string;
  prefix: number;
  hosts: number;
  clampedFrom: string | null;
  isPrimary: boolean;
}

export const LanScanPage: React.FC = () => {
  const native = isTauriNative();
  const { overview } = useApp();
  const [sysInfo, setSysInfo] = useState<NativeSystemNetInfo | null>(() => overview.sysInfo);
  const [cidr, setCidr] = useState('192.168.1.0/24');
  const [timeoutMs, setTimeoutMs] = useState(350);
  const [concurrency, setConcurrency] = useState(96);
  const [showParams, setShowParams] = useState(false);
  const [scanning, setScanning] = useState(false);
  const [result, setResult] = useState<NativeLanScanResult | null>(null);
  const [error, setError] = useState<string | null>(null);
  const userEditedCidrRef = useRef(false);

  // Reuse cached sysInfo from AppContext if ready, or fetch once on mount.
  useEffect(() => {
    if (overview.sysInfo) {
      setSysInfo(overview.sysInfo);
      return;
    }
    if (!native) return;
    void nativeBridge.systemInfo().then(setSysInfo).catch(() => {});
  }, [native, overview.sysInfo]);

  const detectedSubnets = useMemo<DetectedSubnetOption[]>(() => {
    if (!sysInfo) return [];
    const seen = new Set<string>();
    const out: DetectedSubnetOption[] = [];
    for (const nic of sysInfo.interfaces) {
      if (nic.isLoopback || !nic.ipv4 || !nic.ipv4Cidr) continue;
      if (nic.ipv4.startsWith('169.254.')) continue;
      const { cidr: scanCidr, clampedFrom } = scannableCidrForNic(nic);
      if (seen.has(scanCidr)) continue;
      seen.add(scanCidr);
      const prefix = nic.ipv4Prefix ?? Number(nic.ipv4Cidr.split('/')[1] || 24);
      const scanPrefix = Number(scanCidr.split('/')[1] || 24);
      out.push({
        label: friendlyNicLabel(nic.name),
        nicName: nic.name,
        ip: nic.ipv4,
        realCidr: nic.ipv4Cidr,
        scanCidr,
        mask: nic.ipv4Mask ?? '—',
        prefix,
        hosts: hostCapacityForPrefix(scanPrefix),
        clampedFrom,
        isPrimary: sysInfo.primaryIpv4 === nic.ipv4,
      });
    }
    out.sort((a, b) => Number(b.isPrimary) - Number(a.isPrimary));
    return out;
  }, [sysInfo]);

  // Auto-fill the REAL detected primary subnet CIDR once sysInfo arrives (unless user already typed).
  useEffect(() => {
    if (userEditedCidrRef.current || !sysInfo) return;
    if (detectedSubnets.length > 0) {
      setCidr(detectedSubnets[0].scanCidr);
    } else if (sysInfo.primaryCidr) {
      setCidr(sysInfo.primaryCidr);
    } else if (sysInfo.primaryIpv4) {
      const parts = sysInfo.primaryIpv4.split('.');
      if (parts.length === 4) {
        setCidr(`${parts[0]}.${parts[1]}.${parts[2]}.0/24`);
      }
    }
  }, [sysInfo, detectedSubnets]);

  const activeNic = useMemo(
    () => detectedSubnets.find((n) => n.scanCidr === cidr.trim()) ?? detectedSubnets[0] ?? null,
    [detectedSubnets, cidr],
  );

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

  const csvText = useMemo(() => {
    if (!result) return '';
    const head = 'IP,MAC,厂商(OUI),延迟(ms),开放端口,发现来源';
    const rows = result.hosts.map(
      (h) => `${h.ip},${h.mac ?? ''},"${lookupVendor(h.mac)}",${h.rttMs ?? ''},"${h.openPorts.join(' ')}",${h.source}`,
    );
    return [head, ...rows].join('\n');
  }, [result]);

  const subtitle = activeNic
    ? activeNic.clampedFrom
      ? `本机网卡真实网段 ${activeNic.clampedFrom}（掩码 ${activeNic.mask}）过大，已定位至所属 /22 段`
      : `已自动匹配本机真实掩码 ${activeNic.mask} → 网段 ${activeNic.realCidr}（${activeNic.hosts} 台主机）`
    : 'Rust Tokio 高并发子网扫描 + OS ARP 邻居表合并 + 离线 OUI 厂商识别';

  return (
    <div className="stack">
      <PageHeader
        title="局域网设备扫描"
        subtitle={subtitle}
        back
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? 'Rust 原生' : '仅客户端可用'}</Pill>}
      />

      {!native && (
        <Banner tone="warn">
          浏览器沙盒不允许访问局域网 ARP 与任意内网端口，请在 NetPulse v3.0 客户端中使用本工具。
        </Banner>
      )}

      {/* Clean Unified Command Card (Flush-right CTA, collapsible params, zero cramped wrapping) */}
      <div className="card">
        <div className="cmd-bar">
          <div className="cmd-input-wrap">
            <input
              className="cmd-input mono"
              value={cidr}
              onChange={(e) => {
                userEditedCidrRef.current = true;
                setCidr(e.target.value);
              }}
              onKeyDown={(e) => {
                if (e.key === 'Enter' && native && !scanning) void runScan();
              }}
              placeholder="输入 IPv4 CIDR（如 172.31.44.0/22，最大 /20）"
              disabled={!native || scanning}
              aria-label="目标扫描网段"
            />
          </div>

          <button
            type="button"
            className={`cmd-gear${showParams ? ' open' : ''}`}
            onClick={() => setShowParams((v) => !v)}
            title="高级扫描参数（超时与并发）"
          >
            <SlidersHorizontal size={14} />
            <span className="cmd-gear-text mono">
              {timeoutMs}ms · {concurrency} 并发
            </span>
            {showParams ? <ChevronUp size={13} /> : <ChevronDown size={13} />}
          </button>

          <button
            type="button"
            className="btn btn-cta cmd-cta"
            disabled={!native || scanning}
            onClick={() => void runScan()}
          >
            {scanning ? <RefreshCw size={14} className="spin" /> : <Play size={14} />}
            {scanning ? '扫描中…' : '开始扫描'}
          </button>
        </div>

        {/* Auto-Detected Real Local NIC Subnets (Single-line scrollable on mobile, never vertical!) */}
        <div className="chip-strip">
          <span className="chip-strip-label">
            {detectedSubnets.length > 0 ? '本机网卡网段：' : '常用网段：'}
          </span>
          {detectedSubnets.length > 0 ? (
            detectedSubnets.map((nic) => (
              <button
                key={`${nic.nicName}-${nic.scanCidr}`}
                type="button"
                className={`chip${cidr.trim() === nic.scanCidr ? ' active' : ''}`}
                onClick={() => {
                  userEditedCidrRef.current = true;
                  setCidr(nic.scanCidr);
                }}
                disabled={scanning}
                title={`本机 IP ${nic.ip} · 掩码 ${nic.mask}`}
              >
                <span>{nic.isPrimary ? '主网卡' : nic.label}</span>
                <span className="mono">{nic.scanCidr}</span>
              </button>
            ))
          ) : (
            ['192.168.1.0/24', '192.168.0.0/24', '10.0.0.0/24'].map((preset) => (
              <button
                key={preset}
                type="button"
                className={`chip mono${cidr.trim() === preset ? ' active' : ''}`}
                onClick={() => {
                  userEditedCidrRef.current = true;
                  setCidr(preset);
                }}
                disabled={scanning}
              >
                {preset}
              </button>
            ))
          )}
        </div>

        {showParams && (
          <div className="cmd-drawer">
            <div>
              <label className="label">单端口超时 (ms)</label>
              <input
                className="input mono"
                type="number"
                min={120}
                max={2000}
                value={timeoutMs}
                onChange={(e) => setTimeoutMs(Number(e.target.value) || 350)}
                disabled={!native || scanning}
              />
            </div>
            <div>
              <label className="label">并发协程上限</label>
              <input
                className="input mono"
                type="number"
                min={8}
                max={256}
                value={concurrency}
                onChange={(e) => setConcurrency(Number(e.target.value) || 96)}
                disabled={!native || scanning}
              />
            </div>
          </div>
        )}

        {error && (
          <div style={{ marginTop: 12 }}>
            <Banner tone="err">{error}</Banner>
          </div>
        )}
      </div>

      {result && (
        <>
          <div className="kpi-4">
            <StatBox label="扫描网段" value={<span className="mono" style={{ fontSize: 14 }}>{result.cidr}</span>} />
            <StatBox label="探测主机数" value={result.scannedCount} />
            <StatBox label="在线设备" value={result.hosts.length} tone="ok" />
            <StatBox label="总耗时" value={`${(result.elapsedMs / 1000).toFixed(2)} s`} tone="accent" />
          </div>

          <div className="card card-tight">
            <div className="row" style={{ justifyContent: 'space-between', padding: '12px 16px', borderBottom: '1px solid var(--border)' }}>
              <div className="row" style={{ gap: 7, fontWeight: 700, fontSize: 13.5 }}>
                <Radar size={15} />
                在线主机（{result.hosts.length}）
              </div>
              {result.hosts.length > 0 && (
                <CopyButton text={csvText} label="复制 CSV" toastMsg="已复制局域网设备 CSV" />
              )}
            </div>

            {result.hosts.length === 0 ? (
              <div className="empty-state">未发现响应主机，请确认网段掩码或本机防火墙设置。</div>
            ) : (
              <>
                <div className="table-wrap desktop-only-table">
                  <table className="np-table">
                    <thead>
                      <tr>
                        <th>IP 地址</th>
                        <th>MAC / 厂商 (OUI)</th>
                        <th>开放探测端口</th>
                        <th className="num">延迟</th>
                      </tr>
                    </thead>
                    <tbody>
                      {result.hosts.map((h) => (
                        <tr key={h.ip}>
                          <td>
                            <Copyable value={h.ip} />
                          </td>
                          <td>
                            <div className="mono" style={{ fontSize: 12.5 }}>
                              {h.mac ? <Copyable value={h.mac} /> : <span style={{ color: 'var(--muted)' }}>—</span>}
                            </div>
                            <div style={{ fontSize: 11.5, color: 'var(--muted)', marginTop: 1 }}>
                              {lookupVendor(h.mac)} · {h.source}
                            </div>
                          </td>
                          <td>
                            {h.openPorts.length > 0 ? (
                              <div className="row-wrap" style={{ gap: 4 }}>
                                {h.openPorts.map((p) => (
                                  <Pill key={p} tone="accent" sq mono>{p}</Pill>
                                ))}
                              </div>
                            ) : (
                              <span style={{ color: 'var(--muted)' }}>—</span>
                            )}
                          </td>
                          <td className="num" style={{ fontWeight: 700, color: h.rttMs != null ? 'var(--ok)' : 'var(--muted)' }}>
                            {h.rttMs != null ? `${h.rttMs} ms` : '—'}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>

                <div className="mobile-log-list">
                  {result.hosts.map((h) => (
                    <div key={h.ip} className="mobile-log-row">
                      <div className="mobile-log-top">
                        <div className="mobile-log-meta">
                          <Copyable value={h.ip} />
                          <Pill sq>{h.source}</Pill>
                        </div>
                        <span className="mono mobile-log-rtt" style={{ color: h.rttMs != null ? 'var(--ok)' : 'var(--muted)' }}>
                          {h.rttMs != null ? `${h.rttMs} ms` : '—'}
                        </span>
                      </div>
                      <div className="mobile-log-sub">
                        <span className="mono">{h.mac ?? '无 MAC'}</span>
                        <span>{lookupVendor(h.mac)}</span>
                        {h.openPorts.length > 0 && (
                          <span className="mono" style={{ color: 'var(--accent)' }}>
                            端口: {h.openPorts.join(', ')}
                          </span>
                        )}
                      </div>
                    </div>
                  ))}
                </div>
              </>
            )}
          </div>
        </>
      )}
    </div>
  );
};

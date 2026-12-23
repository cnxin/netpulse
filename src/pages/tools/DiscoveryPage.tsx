import React, { useMemo, useState } from 'react';
import { ChevronDown, ChevronUp, Play, Radio, RefreshCw, SlidersHorizontal } from 'lucide-react';
import {
  isTauriNative,
  nativeBridge,
  type DiscoveryResult,
} from '../../services/nativeBridge';
import { Banner, CopyButton, Copyable, PageHeader, Pill, StatBox } from '../../components/ui';

type ProtoFilter = 'all' | 'mDNS' | 'SSDP';

export const DiscoveryPage: React.FC = () => {
  const native = isTauriNative();
  const [customService, setCustomService] = useState('');
  const [durationMs, setDurationMs] = useState(2400);
  const [showParams, setShowParams] = useState(false);
  const [protoFilter, setProtoFilter] = useState<ProtoFilter>('all');
  const [scanning, setScanning] = useState(false);
  const [result, setResult] = useState<DiscoveryResult | null>(null);
  const [error, setError] = useState<string | null>(null);

  const runDiscovery = async () => {
    setScanning(true);
    setError(null);
    try {
      const res = await nativeBridge.discoverServices(durationMs, customService.trim() || undefined);
      setResult(res);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setScanning(false);
    }
  };

  const filtered = useMemo(() => {
    if (!result) return [];
    if (protoFilter === 'all') return result.services;
    return result.services.filter((s) => s.protocol === protoFilter);
  }, [result, protoFilter]);

  const mdnsCount = useMemo(
    () => result?.services.filter((s) => s.protocol === 'mDNS').length ?? 0,
    [result],
  );
  const ssdpCount = useMemo(
    () => result?.services.filter((s) => s.protocol === 'SSDP').length ?? 0,
    [result],
  );

  const csvText = useMemo(() => {
    if (!filtered.length) return '';
    const head = '协议,服务名称,类型,IP,端口,详情';
    const rows = filtered.map(
      (s) => `${s.protocol},"${s.name}","${s.serviceType}",${s.ip},${s.port ?? ''},"${s.detail ?? ''}"`,
    );
    return [head, ...rows].join('\n');
  }, [filtered]);

  return (
    <div className="stack">
      <PageHeader
        title="mDNS / SSDP 服务发现"
        subtitle="Rust 原生 UDP 组播并发探测 Bonjour (224.0.0.251:5353) 与 UPnP/SSDP (239.255.255.250:1900)"
        back
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? 'Rust 原生' : '仅客户端可用'}</Pill>}
      />

      {!native && (
        <Banner tone="warn">
          浏览器沙盒不支持 UDP 组播套接字，请在 NetPulse v3.0 桌面或移动端客户端中使用。
        </Banner>
      )}

      <div className="card">
        <div className="cmd-bar">
          <div className="cmd-input-wrap">
            <input
              className="cmd-input mono"
              value={customService}
              onChange={(e) => setCustomService(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter' && native && !scanning) void runDiscovery();
              }}
              placeholder="可选：附加自定义 mDNS 服务（如 _mqtt._tcp.local），留空扫全部 12 类"
              disabled={!native || scanning}
              aria-label="自定义 mDNS 服务类型"
            />
          </div>

          <button
            type="button"
            className={`cmd-gear${showParams ? ' open' : ''}`}
            onClick={() => setShowParams((v) => !v)}
            title="扫描时长设置"
          >
            <SlidersHorizontal size={14} />
            <span className="cmd-gear-text mono">{(durationMs / 1000).toFixed(1)}s 监听</span>
            {showParams ? <ChevronUp size={13} /> : <ChevronDown size={13} />}
          </button>

          <button
            type="button"
            className="btn btn-cta cmd-cta"
            disabled={!native || scanning}
            onClick={() => void runDiscovery()}
          >
            {scanning ? <RefreshCw size={14} className="spin" /> : <Play size={14} />}
            {scanning ? '发现中…' : '开始发现'}
          </button>
        </div>

        <div className="chip-strip">
          <span className="chip-strip-label">快捷附加服务：</span>
          {['_ssh._tcp', '_smb._tcp', '_airplay._tcp', '_hap._tcp', '_ipp._tcp', '_mqtt._tcp'].map((svc) => (
            <button
              key={svc}
              type="button"
              className={`chip mono${customService === svc ? ' active' : ''}`}
              onClick={() => setCustomService((cur) => (cur === svc ? '' : svc))}
              disabled={scanning}
            >
              {svc}
            </button>
          ))}
        </div>

        {showParams && (
          <div className="cmd-drawer">
            <div>
              <label className="label">组播监听窗口时长</label>
              <select
                className="select"
                value={durationMs}
                onChange={(e) => setDurationMs(Number(e.target.value))}
                disabled={scanning}
              >
                <option value={1500}>1.5 秒（快速）</option>
                <option value={2400}>2.4 秒（推荐）</option>
                <option value={4000}>4.0 秒（复杂局域网）</option>
                <option value={6000}>6.0 秒（深度等待）</option>
              </select>
            </div>
            <div>
              <label className="label">内置探测范围</label>
              <div style={{ fontSize: 12, color: 'var(--muted)', paddingTop: 6 }}>
                自动覆盖 HTTP/HTTPS、SSH、SMB、AirPlay、打印机、HomeKit、Chromecast 与全部 UPnP 设备。
              </div>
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
            <StatBox label="发现服务总数" value={result.services.length} tone="accent" />
            <StatBox label="mDNS / Bonjour" value={mdnsCount} tone="ok" />
            <StatBox label="SSDP / UPnP" value={ssdpCount} tone="violet" />
            <StatBox label="监听耗时" value={`${(result.elapsedMs / 1000).toFixed(2)} s`} />
          </div>

          {result.note && <Banner tone="warn">{result.note}</Banner>}

          <div className="card card-tight">
            <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '12px 16px', borderBottom: '1px solid var(--border)' }}>
              <div className="seg">
                <button type="button" className={`seg-btn${protoFilter === 'all' ? ' active' : ''}`} onClick={() => setProtoFilter('all')}>
                  全部 ({result.services.length})
                </button>
                <button type="button" className={`seg-btn${protoFilter === 'mDNS' ? ' active' : ''}`} onClick={() => setProtoFilter('mDNS')}>
                  mDNS ({mdnsCount})
                </button>
                <button type="button" className={`seg-btn${protoFilter === 'SSDP' ? ' active' : ''}`} onClick={() => setProtoFilter('SSDP')}>
                  SSDP ({ssdpCount})
                </button>
              </div>
              {filtered.length > 0 && (
                <CopyButton text={csvText} label="复制 CSV" toastMsg="已复制服务发现清单" />
              )}
            </div>

            {filtered.length === 0 ? (
              <div className="empty-state">
                <Radio size={20} />
                当前筛选下暂无发现的局域网服务
              </div>
            ) : (
              <>
                <div className="table-wrap desktop-only-table">
                  <table className="np-table">
                    <thead>
                      <tr>
                        <th style={{ width: 82 }}>协议</th>
                        <th>服务名称</th>
                        <th>服务类型</th>
                        <th>IP / 端口</th>
                        <th>主机 / 详情</th>
                      </tr>
                    </thead>
                    <tbody>
                      {filtered.map((s, idx) => (
                        <tr key={`${s.protocol}-${s.ip}-${s.serviceType}-${s.name}-${idx}`}>
                          <td>
                            <Pill tone={s.protocol === 'mDNS' ? 'ok' : 'violet'} sq mono>{s.protocol}</Pill>
                          </td>
                          <td style={{ fontWeight: 700 }}>{s.name}</td>
                          <td className="mono" style={{ fontSize: 12, color: 'var(--ink-2)' }}>{s.serviceType}</td>
                          <td>
                            <Copyable value={s.port ? `${s.ip}:${s.port}` : s.ip} />
                          </td>
                          <td className="mono" style={{ fontSize: 11.5, color: 'var(--muted)', wordBreak: 'break-all' }}>
                            {s.detail ?? '—'}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>

                <div className="mobile-log-list">
                  {filtered.map((s, idx) => (
                    <div key={`${s.protocol}-${s.ip}-${s.serviceType}-${s.name}-${idx}`} className="mobile-log-row">
                      <div className="mobile-log-top">
                        <div className="mobile-log-meta">
                          <Pill tone={s.protocol === 'mDNS' ? 'ok' : 'violet'} sq mono>{s.protocol}</Pill>
                          <span style={{ fontWeight: 700, fontSize: 13 }}>{s.name}</span>
                        </div>
                        <Copyable value={s.port ? `${s.ip}:${s.port}` : s.ip} />
                      </div>
                      <div className="mobile-log-sub">
                        <span className="mono">{s.serviceType}</span>
                        {s.detail && <span className="mono" style={{ color: 'var(--muted)' }}>{s.detail}</span>}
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

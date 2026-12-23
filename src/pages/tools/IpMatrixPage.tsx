import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  BookmarkPlus,
  ChevronDown,
  ChevronUp,
  GitCompareArrows,
  Grid2x2,
  Play,
  SlidersHorizontal,
  Square,
  Trash2,
} from 'lucide-react';
import { OUI_VENDORS } from '../../data/reference';
import { useApp } from '../../context/AppContext';
import {
  isTauriNative,
  nativeBridge,
  type IpMatrixEntry,
  type IpMatrixEvent,
  type IpMatrixResult,
} from '../../services/nativeBridge';
import { readStorage, writeStorage } from '../../utils/format';
import { Banner, CopyButton, Copyable, PageHeader, Pill, StatBox } from '../../components/ui';

const SNAPSHOTS_KEY = 'np_v3_ip_matrix_snapshots';
const DEFAULT_PORTS = [22, 80, 443, 445, 3389];
const PRESET_PORTS = [22, 23, 53, 80, 443, 445, 161, 3306, 3389, 5900, 6379, 8080, 8443];

interface MatrixSnapshot {
  id: string;
  name: string;
  createdAt: string;
  total: number;
  onlineCount: number;
  entries: IpMatrixEntry[];
}

interface DiffChange {
  ip: string;
  kind: 'added' | 'removed' | 'changed';
  detail: string;
  entry: IpMatrixEntry;
}

function lookupVendor(mac: string | null): string {
  if (!mac) return '—';
  const oui = mac.replace(/[^0-9A-Fa-f]/g, '').toUpperCase().slice(0, 6);
  return OUI_VENDORS[oui] ?? '未知厂商';
}

function computeMatrixDiff(base: IpMatrixEntry[], curr: IpMatrixEntry[]): DiffChange[] {
  const baseMap = new Map<string, IpMatrixEntry>();
  for (const e of base) baseMap.set(e.ip, e);
  const currMap = new Map<string, IpMatrixEntry>();
  for (const e of curr) currMap.set(e.ip, e);

  const changes: DiffChange[] = [];
  for (const [ip, c] of currMap.entries()) {
    const b = baseMap.get(ip);
    if (c.online && (!b || !b.online)) {
      changes.push({
        ip,
        kind: 'added',
        detail: `新增在线${c.openPorts.length ? ` · 端口 ${c.openPorts.join(',')}` : ''}`,
        entry: c,
      });
    } else if (!c.online && b?.online) {
      changes.push({
        ip,
        kind: 'removed',
        detail: `主机下线（原端口 ${b.openPorts.join(',') || '无'}）`,
        entry: c,
      });
    } else if (c.online && b?.online) {
      const bPorts = b.openPorts.join(',');
      const cPorts = c.openPorts.join(',');
      const macChanged = b.mac && c.mac && b.mac !== c.mac;
      if (bPorts !== cPorts || macChanged) {
        const notes: string[] = [];
        if (bPorts !== cPorts) notes.push(`端口 [${bPorts || '无'}] → [${cPorts || '无'}]`);
        if (macChanged) notes.push(`MAC ${b.mac} → ${c.mac}`);
        changes.push({ ip, kind: 'changed', detail: notes.join(' · '), entry: c });
      }
    }
  }
  return changes;
}

export const IpMatrixPage: React.FC = () => {
  const native = isTauriNative();
  const { overview, toast } = useApp();
  const [rawSpec, setRawSpec] = useState('192.168.1.0/24');
  const [selectedPorts, setSelectedPorts] = useState<number[]>(DEFAULT_PORTS);
  const [timeoutMs, setTimeoutMs] = useState(500);
  const [concurrency, setConcurrency] = useState(64);
  const [showParams, setShowParams] = useState(false);
  const [scanning, setScanning] = useState(false);
  const [progress, setProgress] = useState<{ completed: number; total: number; onlineCount: number } | null>(null);
  const [result, setResult] = useState<IpMatrixResult | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [selectedEntry, setSelectedEntry] = useState<IpMatrixEntry | null>(null);
  const [viewTab, setViewTab] = useState<'grid' | 'table' | 'diff'>('grid');
  const [onlyOnline, setOnlyOnline] = useState(false);
  const [snapshots, setSnapshots] = useState<MatrixSnapshot[]>(() =>
    readStorage<MatrixSnapshot[]>(SNAPSHOTS_KEY, []),
  );
  const [baselineId, setBaselineId] = useState<string>('');
  const userEditedRef = useRef(false);

  useEffect(() => {
    if (userEditedRef.current) return;
    const pcidr = overview.sysInfo?.primaryCidr;
    if (pcidr) {
      const prefix = Number(pcidr.split('/')[1] || 24);
      if (prefix >= 22) {
        setRawSpec(pcidr);
      } else if (overview.sysInfo?.primaryIpv4) {
        const o = overview.sysInfo.primaryIpv4.split('.');
        if (o.length === 4) setRawSpec(`${o[0]}.${o[1]}.${o[2]}.0/24`);
      }
    }
  }, [overview.sysInfo]);

  useEffect(() => {
    if (!baselineId && snapshots.length > 0) {
      setBaselineId(snapshots[0].id);
    }
  }, [snapshots, baselineId]);

  const togglePort = (p: number) => {
    setSelectedPorts((prev) =>
      prev.includes(p) ? (prev.length > 1 ? prev.filter((x) => x !== p) : prev) : [...prev, p].sort((a, b) => a - b),
    );
  };

  const startScan = async () => {
    setScanning(true);
    setError(null);
    setProgress({ completed: 0, total: 0, onlineCount: 0 });
    setSelectedEntry(null);
    try {
      const res = await nativeBridge.ipMatrixScan(
        rawSpec.trim(),
        selectedPorts,
        timeoutMs,
        concurrency,
        (ev: IpMatrixEvent) => {
          if (ev.event === 'progress') {
            setProgress(ev.data);
          }
        },
      );
      setResult(res);
      const firstOnline = res.entries.find((e) => e.online) ?? res.entries[0] ?? null;
      setSelectedEntry(firstOnline);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setScanning(false);
    }
  };

  const stopScan = () => {
    void nativeBridge.ipMatrixCancel().catch(() => {});
  };

  const saveSnapshot = () => {
    if (!result) return;
    const now = new Date();
    const label = rawSpec.split('\n')[0].trim().slice(0, 24);
    const snap: MatrixSnapshot = {
      id: `${Date.now()}`,
      name: `${label} (${now.toLocaleTimeString('zh-CN', { hour12: false })})`,
      createdAt: now.toLocaleString('zh-CN', { hour12: false }),
      total: result.total,
      onlineCount: result.onlineCount,
      entries: result.entries,
    };
    const next = [snap, ...snapshots].slice(0, 12);
    setSnapshots(next);
    setBaselineId(snap.id);
    writeStorage(SNAPSHOTS_KEY, next);
    toast('已保存当前扫描快照，可用于后续变更 Diff');
  };

  const deleteSnapshot = (id: string) => {
    const next = snapshots.filter((s) => s.id !== id);
    setSnapshots(next);
    writeStorage(SNAPSHOTS_KEY, next);
    if (baselineId === id) setBaselineId(next[0]?.id ?? '');
  };

  const baselineSnap = useMemo(
    () => snapshots.find((s) => s.id === baselineId) ?? null,
    [snapshots, baselineId],
  );

  const diffChanges = useMemo(() => {
    if (!result || !baselineSnap) return [];
    return computeMatrixDiff(baselineSnap.entries, result.entries);
  }, [result, baselineSnap]);

  const diffMap = useMemo(() => {
    const m = new Map<string, DiffChange['kind']>();
    for (const c of diffChanges) m.set(c.ip, c.kind);
    return m;
  }, [diffChanges]);

  const tableEntries = useMemo(() => {
    if (!result) return [];
    return onlyOnline ? result.entries.filter((e) => e.online) : result.entries;
  }, [result, onlyOnline]);

  const csvText = useMemo(() => {
    if (!result) return '';
    const head = 'IP,名称,分组,状态,延迟(ms),MAC,厂商,开放端口';
    const rows = result.entries
      .filter((e) => !onlyOnline || e.online)
      .map(
        (e) =>
          `${e.ip},"${e.label}","${e.group}",${e.online ? '在线' : '离线'},${e.rttMs ?? ''},${e.mac ?? ''},"${lookupVendor(e.mac)}","${e.openPorts.join(' ')}"`,
      );
    return [head, ...rows].join('\n');
  }, [result, onlyOnline]);

  const pct = progress && progress.total > 0 ? Math.round((progress.completed / progress.total) * 100) : 0;

  return (
    <div className="stack">
      <PageHeader
        title="IP 资产矩阵与 Diff"
        subtitle="支持 CIDR / IP 区间 / CSV 清单并发探测管理口，16×16 热力图与历史快照变更对比"
        back
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? 'Rust 原生' : '仅客户端可用'}</Pill>}
      />

      {!native && (
        <Banner tone="warn">
          浏览器沙盒不支持批量管理口并发探测，请在 NetPulse v3.0 客户端中使用。
        </Banner>
      )}

      <div className="card">
        <div className="cmd-bar">
          <div className="cmd-input-wrap">
            <input
              className="cmd-input mono"
              value={rawSpec.includes('\n') ? rawSpec.split('\n')[0] : rawSpec}
              onChange={(e) => {
                userEditedRef.current = true;
                setRawSpec(e.target.value);
              }}
              onKeyDown={(e) => {
                if (e.key === 'Enter' && native && !scanning) void startScan();
              }}
              placeholder="输入 CIDR（如 192.168.1.0/24）或区间（10.0.0.1-50），展开高级可贴多行 CSV"
              disabled={!native || scanning}
            />
          </div>

          <button
            type="button"
            className={`cmd-gear${showParams ? ' open' : ''}`}
            onClick={() => setShowParams((v) => !v)}
            title="端口、多行 CSV 与并发参数"
          >
            <SlidersHorizontal size={14} />
            <span className="cmd-gear-text mono">{selectedPorts.length} 端口 · {timeoutMs}ms</span>
            {showParams ? <ChevronUp size={13} /> : <ChevronDown size={13} />}
          </button>

          <button
            type="button"
            className={`btn cmd-cta${scanning ? ' btn-danger' : ' btn-cta'}`}
            disabled={!native}
            onClick={scanning ? stopScan : () => void startScan()}
          >
            {scanning ? <Square size={14} /> : <Play size={14} />}
            {scanning ? `停止 (${pct}%)` : '开始扫描'}
          </button>
        </div>

        <div className="chip-strip">
          <span className="chip-strip-label">探测端口：</span>
          {PRESET_PORTS.map((p) => (
            <button
              key={p}
              type="button"
              className={`chip mono${selectedPorts.includes(p) ? ' active' : ''}`}
              onClick={() => togglePort(p)}
              disabled={scanning}
            >
              {p}
            </button>
          ))}
        </div>

        {showParams && (
          <div className="cmd-drawer">
            <div style={{ gridColumn: '1 / -1' }}>
              <label className="label">多行目标 / CSV 资产清单（格式：ip,名称,分组，支持 # 注释）</label>
              <textarea
                className="textarea mono"
                style={{ minHeight: 84 }}
                value={rawSpec}
                onChange={(e) => {
                  userEditedRef.current = true;
                  setRawSpec(e.target.value);
                }}
                placeholder={'192.168.1.0/24\n# 或多行 CSV：\n10.0.0.1,核心交换机,机房A'}
                disabled={scanning}
              />
            </div>
            <div>
              <label className="label">单端口超时 (ms)</label>
              <input
                className="input mono"
                type="number"
                min={150}
                max={3000}
                value={timeoutMs}
                onChange={(e) => setTimeoutMs(Number(e.target.value) || 500)}
                disabled={scanning}
              />
            </div>
            <div>
              <label className="label">并发协程上限</label>
              <input
                className="input mono"
                type="number"
                min={8}
                max={192}
                value={concurrency}
                onChange={(e) => setConcurrency(Number(e.target.value) || 64)}
                disabled={scanning}
              />
            </div>
          </div>
        )}

        {scanning && progress && progress.total > 0 && (
          <div style={{ marginTop: 12 }}>
            <div className="row" style={{ justifyContent: 'space-between', fontSize: 12, color: 'var(--muted)' }}>
              <span>正在探测 {progress.completed} / {progress.total} 主机</span>
              <span className="mono">已发现 {progress.onlineCount} 在线 ({pct}%)</span>
            </div>
            <div className="bar-track" style={{ height: 6 }}>
              <div className="bar-fill" style={{ width: `${pct}%`, transition: 'width 0.15s ease' }} />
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
            <StatBox label="目标总数" value={result.total} />
            <StatBox label="在线资产" value={result.onlineCount} tone="ok" />
            <StatBox
              label="较基线变更"
              value={baselineSnap ? String(diffChanges.length) : '无基线'}
              tone={diffChanges.length > 0 ? 'warn' : undefined}
            />
            <StatBox label="扫描耗时" value={`${(result.elapsedMs / 1000).toFixed(2)} s`} tone="accent" />
          </div>

          <div className="card card-tight">
            <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '12px 16px', borderBottom: '1px solid var(--border)' }}>
              <div className="seg">
                <button type="button" className={`seg-btn${viewTab === 'grid' ? ' active' : ''}`} onClick={() => setViewTab('grid')}>
                  <Grid2x2 size={13} /> 热力矩阵
                </button>
                <button type="button" className={`seg-btn${viewTab === 'table' ? ' active' : ''}`} onClick={() => setViewTab('table')}>
                  明细表 ({tableEntries.length})
                </button>
                <button type="button" className={`seg-btn${viewTab === 'diff' ? ' active' : ''}`} onClick={() => setViewTab('diff')}>
                  <GitCompareArrows size={13} /> 快照 Diff ({diffChanges.length})
                </button>
              </div>
              <div className="row-wrap" style={{ gap: 6 }}>
                <button type="button" className="btn btn-sm btn-sq" onClick={saveSnapshot}>
                  <BookmarkPlus size={13} /> 保存基线快照
                </button>
                <CopyButton text={csvText} label="复制 CSV" toastMsg="已复制资产矩阵 CSV" />
              </div>
            </div>

            {viewTab === 'grid' && (
              <div style={{ padding: 16 }}>
                <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 10, fontSize: 12, color: 'var(--muted)' }}>
                  <div className="row-wrap" style={{ gap: 12 }}>
                    <span className="row" style={{ gap: 5 }}><span className="matrix-legend ok" />在线</span>
                    <span className="row" style={{ gap: 5 }}><span className="matrix-legend off" />离线</span>
                    {baselineSnap && (
                      <>
                        <span className="row" style={{ gap: 5 }}><span className="matrix-legend added" />新增</span>
                        <span className="row" style={{ gap: 5 }}><span className="matrix-legend changed" />变更</span>
                        <span className="row" style={{ gap: 5 }}><span className="matrix-legend removed" />下线</span>
                      </>
                    )}
                  </div>
                  <span>点击任意格子查看详情</span>
                </div>

                <div className="matrix-grid">
                  {result.entries.slice(0, 256).map((e) => {
                    const lastOct = e.ip.split('.').pop() ?? e.ip;
                    const diffKind = diffMap.get(e.ip);
                    const cls = diffKind
                      ? `matrix-cell ${diffKind}`
                      : `matrix-cell ${e.online ? 'ok' : 'off'}`;
                    const active = selectedEntry?.ip === e.ip;
                    return (
                      <button
                        key={e.ip}
                        type="button"
                        className={`${cls}${active ? ' selected' : ''}`}
                        onClick={() => setSelectedEntry(e)}
                        title={`${e.ip} · ${e.online ? `在线 (${e.openPorts.join(',') || 'RST/ARP'})` : '离线'}`}
                      >
                        {lastOct}
                      </button>
                    );
                  })}
                </div>
                {result.entries.length > 256 && (
                  <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 8 }}>
                    热力图展示前 256 个节点，全部 {result.entries.length} 个主机可在「明细表」查看。
                  </div>
                )}

                {selectedEntry && (
                  <div
                    style={{
                      marginTop: 14,
                      padding: 12,
                      borderRadius: 12,
                      border: '1px solid var(--border)',
                      background: 'var(--surface-2)',
                    }}
                  >
                    <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 6 }}>
                      <div className="row" style={{ gap: 8 }}>
                        <Copyable value={selectedEntry.ip} />
                        <Pill tone={selectedEntry.online ? 'ok' : 'neutral'} sq>
                          {selectedEntry.online ? selectedEntry.source : '离线'}
                        </Pill>
                        {selectedEntry.label && <Pill tone="accent" sq>{selectedEntry.label}</Pill>}
                      </div>
                      <span className="mono" style={{ fontSize: 12.5, fontWeight: 700, color: 'var(--ok)' }}>
                        {selectedEntry.rttMs != null ? `${selectedEntry.rttMs} ms` : '—'}
                      </span>
                    </div>
                    <div className="row-wrap" style={{ fontSize: 12, color: 'var(--ink-2)', gap: 14 }}>
                      <span>MAC：<span className="mono">{selectedEntry.mac ?? '—'}</span></span>
                      <span>厂商：{lookupVendor(selectedEntry.mac)}</span>
                      <span>
                        开放端口：
                        <span className="mono">
                          {selectedEntry.openPorts.length > 0 ? selectedEntry.openPorts.join(', ') : '无'}
                        </span>
                      </span>
                    </div>
                  </div>
                )}
              </div>
            )}

            {viewTab === 'table' && (
              <>
                <div style={{ padding: '10px 16px', borderBottom: '1px solid var(--border)' }}>
                  <label className="row" style={{ fontSize: 12, color: 'var(--ink-2)', cursor: 'pointer' }}>
                    <input type="checkbox" checked={onlyOnline} onChange={(e) => setOnlyOnline(e.target.checked)} />
                    仅显示在线主机（{result.onlineCount} / {result.total}）
                  </label>
                </div>
                <div className="table-wrap desktop-only-table">
                  <table className="np-table">
                    <thead>
                      <tr>
                        <th>IP 地址</th>
                        <th>名称 / 分组</th>
                        <th>状态</th>
                        <th>MAC / 厂商</th>
                        <th>开放端口</th>
                        <th className="num">延迟</th>
                      </tr>
                    </thead>
                    <tbody>
                      {tableEntries.map((e) => (
                        <tr key={e.ip}>
                          <td><Copyable value={e.ip} /></td>
                          <td>{e.label || e.group ? `${e.label}${e.group ? ` · ${e.group}` : ''}` : '—'}</td>
                          <td><Pill tone={e.online ? 'ok' : 'neutral'} sq>{e.online ? e.source : '离线'}</Pill></td>
                          <td>
                            <div className="mono" style={{ fontSize: 12 }}>{e.mac ?? '—'}</div>
                            {e.mac && <div style={{ fontSize: 11, color: 'var(--muted)' }}>{lookupVendor(e.mac)}</div>}
                          </td>
                          <td className="mono">{e.openPorts.length > 0 ? e.openPorts.join(', ') : '—'}</td>
                          <td className="num">{e.rttMs != null ? `${e.rttMs} ms` : '—'}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
                <div className="mobile-log-list">
                  {tableEntries.map((e) => (
                    <div key={e.ip} className="mobile-log-row">
                      <div className="mobile-log-top">
                        <div className="mobile-log-meta">
                          <Copyable value={e.ip} />
                          <Pill tone={e.online ? 'ok' : 'neutral'} sq>{e.online ? '在线' : '离线'}</Pill>
                        </div>
                        <span className="mono mobile-log-rtt">{e.rttMs != null ? `${e.rttMs} ms` : '—'}</span>
                      </div>
                      <div className="mobile-log-sub">
                        {e.mac && <span className="mono">{e.mac}</span>}
                        {e.openPorts.length > 0 && <span className="mono" style={{ color: 'var(--accent)' }}>端口: {e.openPorts.join(', ')}</span>}
                      </div>
                    </div>
                  ))}
                </div>
              </>
            )}

            {viewTab === 'diff' && (
              <div style={{ padding: 16 }}>
                {snapshots.length === 0 ? (
                  <div className="empty-state">
                    尚无历史基线快照。先点击右上角「保存基线快照」，下次扫描即可一键对比新增/下线/端口变更。
                  </div>
                ) : (
                  <div className="stack">
                    <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
                      <div className="row" style={{ gap: 8 }}>
                        <span style={{ fontSize: 12, color: 'var(--muted)' }}>对比基线：</span>
                        <select
                          className="select select-sm"
                          value={baselineId}
                          onChange={(e) => setBaselineId(e.target.value)}
                        >
                          {snapshots.map((s) => (
                            <option key={s.id} value={s.id}>
                              {s.name} ({s.onlineCount}/{s.total} 在线)
                            </option>
                          ))}
                        </select>
                      </div>
                      {baselineSnap && (
                        <button
                          type="button"
                          className="btn btn-sm btn-sq"
                          onClick={() => deleteSnapshot(baselineSnap.id)}
                        >
                          <Trash2 size={13} /> 删除此快照
                        </button>
                      )}
                    </div>

                    {diffChanges.length === 0 ? (
                      <div className="empty-state">与所选基线快照完全一致，无新增、下线或端口变更。</div>
                    ) : (
                      <div className="mobile-log-list" style={{ display: 'flex', flexDirection: 'column', border: '1px solid var(--border)', borderRadius: 12 }}>
                        {diffChanges.map((c) => (
                          <div key={c.ip} className="mobile-log-row">
                            <div className="mobile-log-top">
                              <div className="mobile-log-meta">
                                <Copyable value={c.ip} />
                                <Pill
                                  tone={c.kind === 'added' ? 'ok' : c.kind === 'removed' ? 'err' : 'warn'}
                                  sq
                                >
                                  {c.kind === 'added' ? '+ 新增在线' : c.kind === 'removed' ? '− 主机下线' : '~ 端口/MAC 变更'}
                                </Pill>
                              </div>
                            </div>
                            <div className="mobile-log-sub">{c.detail}</div>
                          </div>
                        ))}
                      </div>
                    )}
                  </div>
                )}
              </div>
            )}
          </div>
        </>
      )}
    </div>
  );
};

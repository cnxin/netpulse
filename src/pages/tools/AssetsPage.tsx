import React, { useMemo, useState } from 'react';
import type { ColumnDef } from '@tanstack/react-table';
import { toast as sonnerToast } from 'sonner';
import {
  Activity,
  Camera,
  Copy,
  Download,
  FileDiff,
  Plus,
  RefreshCw,
  Server,
  ShieldAlert,
  Trash2,
} from 'lucide-react';
import { isTauriNative, nativeBridge } from '../../services/nativeBridge';
import { copyText, readStorage, writeStorage } from '../../utils/format';
import { computeConfigDiff, generatePatchAndRollback } from '../../utils/configDiff';
import { analyzeConfig } from '../../utils/configLint';
import { readFileTextSmart } from '../../utils/textEncoding';
import { Banner, PageHeader, Pill } from '../../components/ui';
import { FileDropZone } from '../../components/FileDropZone';
import { NpDataTable } from '../../components/NpDataTable';
import { VaultPanel } from '../../components/VaultPanel';
import { HighlightedConfigLine } from '../../components/HighlightedConfig';
import { useApp } from '../../context/AppContext';

const STORAGE_ASSETS = 'np_v3_device_assets_v1';
const STORAGE_SNAPSHOTS = 'np_v3_config_snapshots_v1';

export interface DeviceAsset {
  id: string;
  name: string;
  ip: string;
  mac: string;
  vendor: string;
  role: string;
  group: string;
  mgmtPort: number;
  notes: string;
  updatedAt: string;
}

export interface ConfigSnapshot {
  id: string;
  assetId: string;
  label: string;
  vendorHint: string;
  content: string;
  lines: number;
  createdAt: string;
}

const VENDORS = ['华为 Huawei', '华三 H3C', '思科 Cisco', '锐捷 Ruijie', 'Juniper', 'Linux / 服务器', '防火墙 / 其他'];
const ROLES = ['核心交换机', '汇聚交换机', '接入交换机', '边界防火墙', '出口路由器', '无线控制器 / AP', '业务服务器'];

const SAMPLE_ASSETS: DeviceAsset[] = [
  {
    id: 'demo-core-sw1',
    name: 'DC1-CORE-SW01',
    ip: '192.168.1.1',
    mac: '08:35:71:2E:49:13',
    vendor: '华为 Huawei',
    role: '核心交换机',
    group: '核心机房',
    mgmtPort: 22,
    notes: '示例核心交换机（可编辑或删除）',
    updatedAt: new Date().toISOString().slice(0, 19).replace('T', ' '),
  },
];

export const AssetsPage: React.FC = () => {
  const { toast } = useApp();
  const native = isTauriNative();
  const [section, setSection] = useState<'assets' | 'vault'>('assets');

  const [assets, setAssets] = useState<DeviceAsset[]>(() => readStorage<DeviceAsset[]>(STORAGE_ASSETS, SAMPLE_ASSETS));
  const [snapshots, setSnapshots] = useState<ConfigSnapshot[]>(() => readStorage<ConfigSnapshot[]>(STORAGE_SNAPSHOTS, []));
  const [selectedAssetId, setSelectedAssetId] = useState<string>(() => assets[0]?.id ?? '');
  const [search, setSearch] = useState('');
  const [groupFilter, setGroupFilter] = useState('全部');

  // Add / Edit form
  const [showAdd, setShowAdd] = useState(false);
  const [fName, setFName] = useState('');
  const [fIp, setFIp] = useState('');
  const [fMac, setFMac] = useState('');
  const [fVendor, setFVendor] = useState(VENDORS[0]);
  const [fRole, setFRole] = useState(ROLES[0]);
  const [fGroup, setFGroup] = useState('核心机房');
  const [fPort, setFPort] = useState('22');
  const [fNotes, setFNotes] = useState('');

  // Reachability probing
  const [probing, setProbing] = useState(false);
  const [reachMap, setReachMap] = useState<Record<string, { ok: boolean; rttMs: number | null; label: string }>>({});

  // Snapshot creation & inline Diff / Lint
  const [snapLabel, setSnapLabel] = useState('割接前基线');
  const [snapContent, setSnapContent] = useState('');
  const [diffBaseId, setDiffBaseId] = useState('');
  const [diffHeadId, setDiffHeadId] = useState('');
  const [lintSnapId, setLintSnapId] = useState('');

  const persistAssets = (next: DeviceAsset[]) => {
    setAssets(next);
    writeStorage(STORAGE_ASSETS, next);
  };

  const persistSnapshots = (next: ConfigSnapshot[]) => {
    setSnapshots(next);
    writeStorage(STORAGE_SNAPSHOTS, next);
  };

  const groups = useMemo(() => {
    const s = new Set<string>(['全部']);
    assets.forEach((a) => {
      if (a.group.trim()) s.add(a.group.trim());
    });
    return Array.from(s);
  }, [assets]);

  const visibleAssets = useMemo(() => {
    const q = search.trim().toLowerCase();
    return assets.filter((a) => {
      if (groupFilter !== '全部' && a.group !== groupFilter) return false;
      if (!q) return true;
      return (
        a.name.toLowerCase().includes(q) ||
        a.ip.toLowerCase().includes(q) ||
        a.mac.toLowerCase().includes(q) ||
        a.vendor.toLowerCase().includes(q) ||
        a.notes.toLowerCase().includes(q)
      );
    });
  }, [assets, search, groupFilter]);

  const activeAsset = useMemo(
    () => assets.find((a) => a.id === selectedAssetId) ?? visibleAssets[0] ?? null,
    [assets, selectedAssetId, visibleAssets],
  );

  const assetSnapshots = useMemo(
    () => (activeAsset ? snapshots.filter((s) => s.assetId === activeAsset.id) : []),
    [snapshots, activeAsset],
  );

  const handleAddAsset = () => {
    if (!fName.trim() || !fIp.trim()) {
      toast('请填写设备名称与管理 IP');
      return;
    }
    const item: DeviceAsset = {
      id: `asset-${Date.now().toString(36)}`,
      name: fName.trim(),
      ip: fIp.trim(),
      mac: fMac.trim(),
      vendor: fVendor,
      role: fRole,
      group: fGroup.trim() || '默认分组',
      mgmtPort: Number(fPort) || 22,
      notes: fNotes.trim(),
      updatedAt: new Date().toISOString().slice(0, 19).replace('T', ' '),
    };
    const next = [item, ...assets];
    persistAssets(next);
    setSelectedAssetId(item.id);
    setFName('');
    setFIp('');
    setFMac('');
    setFNotes('');
    setShowAdd(false);
    toast(`已添加设备资产：${item.name}`);
  };

  const handleDeleteAsset = (id: string) => {
    const removedAsset = assets.find((a) => a.id === id);
    const removedSnaps = snapshots.filter((s) => s.assetId === id);
    persistAssets(assets.filter((a) => a.id !== id));
    persistSnapshots(snapshots.filter((s) => s.assetId !== id));
    if (selectedAssetId === id) setSelectedAssetId('');
    if (removedAsset) {
      sonnerToast(`已删除设备资产「${removedAsset.name}」`, {
        duration: 5000,
        action: {
          label: '撤销',
          onClick: () => {
            setAssets((prev) => {
              if (prev.some((x) => x.id === removedAsset.id)) return prev;
              const next = [removedAsset, ...prev];
              writeStorage(STORAGE_ASSETS, next);
              return next;
            });
            if (removedSnaps.length > 0) {
              setSnapshots((prev) => {
                const ids = new Set(prev.map((x) => x.id));
                const next = [...removedSnaps.filter((x) => !ids.has(x.id)), ...prev];
                writeStorage(STORAGE_SNAPSHOTS, next);
                return next;
              });
            }
          },
        },
      });
    }
  };

  const snapshotCountByAsset = useMemo(() => {
    const m = new Map<string, number>();
    for (const s of snapshots) m.set(s.assetId, (m.get(s.assetId) ?? 0) + 1);
    return m;
  }, [snapshots]);

  const assetColumns = useMemo<ColumnDef<DeviceAsset>[]>(
    () => [
      {
        accessorKey: 'name',
        header: '设备名称',
        cell: ({ row }) => (
          <div>
            <div style={{ fontWeight: 700 }}>{row.original.name}</div>
            {row.original.notes && <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>{row.original.notes}</div>}
          </div>
        ),
      },
      {
        id: 'addr',
        accessorFn: (a) => `${a.ip}:${a.mgmtPort}`,
        header: '管理地址',
        cell: ({ getValue }) => <span className="mono">{getValue<string>()}</span>,
      },
      {
        id: 'vendorRole',
        accessorFn: (a) => `${a.vendor} · ${a.role}`,
        header: '厂商 / 角色',
        cell: ({ getValue }) => <span style={{ fontSize: 12.5 }}>{getValue<string>()}</span>,
      },
      {
        accessorKey: 'group',
        header: '分组',
        cell: ({ getValue }) => <Pill tone="neutral">{getValue<string>()}</Pill>,
      },
      {
        id: 'status',
        accessorFn: (a) => {
          const st = reachMap[a.id];
          if (!st) return 999999;
          return st.ok ? (st.rttMs ?? 0) : 999998;
        },
        header: '状态',
        cell: ({ row }) => {
          const st = reachMap[row.original.id];
          return st ? (
            <Pill tone={st.ok ? 'ok' : 'err'}>
              {st.ok ? `${st.rttMs?.toFixed(1) ?? ''}ms` : st.label}
            </Pill>
          ) : (
            <span style={{ fontSize: 12, color: 'var(--muted)' }}>未测</span>
          );
        },
      },
      {
        id: 'snaps',
        accessorFn: (a) => snapshotCountByAsset.get(a.id) ?? 0,
        header: '快照数',
        cell: ({ getValue }) => <span className="mono">{getValue<number>()}</span>,
      },
      {
        id: 'actions',
        header: '操作',
        enableSorting: false,
        cell: ({ row }) => (
          <button
            type="button"
            className="icon-btn"
            title="删除设备"
            aria-label={`删除设备 ${row.original.name}`}
            onClick={(e) => {
              e.stopPropagation();
              handleDeleteAsset(row.original.id);
            }}
          >
            <Trash2 size={13} />
          </button>
        ),
      },
    ],
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [reachMap, snapshotCountByAsset, assets, snapshots, selectedAssetId],
  );

  const handleBatchProbe = async () => {
    if (!native) {
      toast('批量连通性巡检需要客户端原生套接字');
      return;
    }
    if (visibleAssets.length === 0) return;
    setProbing(true);
    try {
      const targets = visibleAssets.map((a) => ({
        id: a.id,
        name: a.name,
        kind: 'tcping' as const,
        target: a.ip,
        port: a.mgmtPort || 22,
        timeoutMs: 1200,
      }));
      const res = await nativeBridge.monitorTick(targets);
      const next: Record<string, { ok: boolean; rttMs: number | null; label: string }> = {};
      for (const r of res) {
        next[r.id] = { ok: r.ok, rttMs: r.rttMs, label: r.statusLabel };
      }
      setReachMap((prev) => ({ ...prev, ...next }));
      const online = res.filter((r) => r.ok).length;
      toast(`巡检完成：${online} / ${res.length} 台设备管理口可达`);
    } catch (e) {
      toast(`巡检失败：${e instanceof Error ? e.message : String(e)}`);
    } finally {
      setProbing(false);
    }
  };

  const handleSaveSnapshot = () => {
    if (!activeAsset) return;
    if (!snapContent.trim()) {
      toast('请先粘贴或输入设备配置文本');
      return;
    }
    const snap: ConfigSnapshot = {
      id: `snap-${Date.now().toString(36)}`,
      assetId: activeAsset.id,
      label: snapLabel.trim() || `快照 ${new Date().toLocaleTimeString()}`,
      vendorHint: activeAsset.vendor,
      content: snapContent,
      lines: snapContent.split(/\r?\n/).length,
      createdAt: new Date().toISOString().slice(0, 19).replace('T', ' '),
    };
    const next = [snap, ...snapshots];
    persistSnapshots(next);
    setSnapContent('');
    toast(`已保存配置快照「${snap.label}」（${snap.lines} 行）`);
  };

  const diffResult = useMemo(() => {
    if (!diffBaseId || !diffHeadId || diffBaseId === diffHeadId) return null;
    const base = assetSnapshots.find((s) => s.id === diffBaseId);
    const head = assetSnapshots.find((s) => s.id === diffHeadId);
    if (!base || !head) return null;
    const diff = computeConfigDiff(base.content, head.content, { ignoreDynamicHeaders: true });
    const drafts = generatePatchAndRollback(diff, 'huawei');
    return { base, head, diff, drafts };
  }, [diffBaseId, diffHeadId, assetSnapshots]);

  const lintResult = useMemo(() => {
    if (!lintSnapId) return null;
    const snap = assetSnapshots.find((s) => s.id === lintSnapId);
    if (!snap) return null;
    return { snap, report: analyzeConfig(snap.content) };
  }, [lintSnapId, assetSnapshots]);

  const exportCsv = async () => {
    const rows = [
      '名称,IP,管理端口,MAC,厂商,角色,分组,备注,更新时间',
      ...assets.map((a) =>
        [a.name, a.ip, String(a.mgmtPort), a.mac, a.vendor, a.role, a.group, a.notes, a.updatedAt]
          .map((x) => (/[",\n]/.test(x) ? `"${x.replace(/"/g, '""')}"` : x))
          .join(','),
      ),
    ];
    toast((await copyText(rows.join('\n'))) ? '已复制设备资产台账 CSV' : '复制失败');
  };

  return (
    <div className="stack">
      <PageHeader
        title="设备资产台账、快照与加密凭据库"
        subtitle="本地设备台账与批量可达巡检、多版本配置快照 Diff/Lint，以及 Argon2id + AES-256-GCM 加密凭据保险箱"
        badge={<Pill tone="accent">{assets.length} 台设备 · {snapshots.length} 份快照</Pill>}
        back
        actions={
          section === 'assets' ? (
            <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
              <button type="button" className="btn btn-sm btn-primary" onClick={() => setShowAdd((v) => !v)}>
                <Plus size={14} /> 新增设备
              </button>
              <button type="button" className="btn btn-sm btn-ghost" onClick={() => void handleBatchProbe()} disabled={probing}>
                {probing ? <RefreshCw size={13} className="spin" /> : <Activity size={13} />} 巡检可达性
              </button>
              <button type="button" className="btn btn-sm btn-ghost" onClick={() => void exportCsv()}>
                <Download size={13} /> 复制 CSV
              </button>
            </div>
          ) : undefined
        }
      />

      <div className="seg" style={{ maxWidth: 420 }}>
        <button
          type="button"
          className={`seg-btn${section === 'assets' ? ' active' : ''}`}
          onClick={() => setSection('assets')}
        >
          设备资产与配置快照
        </button>
        <button
          type="button"
          className={`seg-btn${section === 'vault' ? ' active' : ''}`}
          onClick={() => setSection('vault')}
        >
          加密凭据保险箱 (Vault)
        </button>
      </div>

      {section === 'vault' ? (
        <VaultPanel />
      ) : (
        <>
      {showAdd && (
        <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
          <strong>添加网络设备 / 服务器资产（绝不保存密码）</strong>
          <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(160px, 1fr))', gap: 10 }}>
            <div><label className="label">设备名称 *</label><input className="input input-sm" value={fName} onChange={(e) => setFName(e.target.value)} placeholder="DC1-AGG-SW02" /></div>
            <div><label className="label">管理 IP *</label><input className="input input-sm mono" value={fIp} onChange={(e) => setFIp(e.target.value)} placeholder="10.0.0.2" /></div>
            <div><label className="label">管理端口</label><input className="input input-sm mono" value={fPort} onChange={(e) => setFPort(e.target.value)} placeholder="22 / 443" /></div>
            <div><label className="label">MAC 地址</label><input className="input input-sm mono" value={fMac} onChange={(e) => setFMac(e.target.value)} placeholder="可选" /></div>
            <div>
              <label className="label">厂商</label>
              <select className="input input-sm" value={fVendor} onChange={(e) => setFVendor(e.target.value)}>
                {VENDORS.map((v) => <option key={v} value={v}>{v}</option>)}
              </select>
            </div>
            <div>
              <label className="label">设备角色</label>
              <select className="input input-sm" value={fRole} onChange={(e) => setFRole(e.target.value)}>
                {ROLES.map((r) => <option key={r} value={r}>{r}</option>)}
              </select>
            </div>
            <div><label className="label">机房/分组</label><input className="input input-sm" value={fGroup} onChange={(e) => setFGroup(e.target.value)} /></div>
            <div><label className="label">备注</label><input className="input input-sm" value={fNotes} onChange={(e) => setFNotes(e.target.value)} placeholder="机柜 U 位 / 责任人" /></div>
          </div>
          <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
            <button type="button" className="btn btn-sm btn-ghost" onClick={() => setShowAdd(false)}>取消</button>
            <button type="button" className="btn btn-sm btn-cta" onClick={handleAddAsset}>保存设备</button>
          </div>
        </div>
      )}

      {/* Asset Table */}
      <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
        <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
          <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            {groups.map((g) => (
              <button
                key={g}
                type="button"
                className={`chip${groupFilter === g ? ' active' : ''}`}
                onClick={() => setGroupFilter(g)}
              >
                {g}
              </button>
            ))}
          </div>
          <input
            className="input input-sm"
            style={{ width: 220, maxWidth: '100%' }}
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="搜索设备名、IP、MAC、备注..."
          />
        </div>

        <NpDataTable
          data={visibleAssets}
          columns={assetColumns}
          tableClassName="table"
          pageSize={15}
          pageSizeOptions={[10, 15, 25, 50]}
          hidePaginationWhenSinglePage
          onRowClick={(a) => {
            setSelectedAssetId(a.id);
            setDiffBaseId('');
            setDiffHeadId('');
            setLintSnapId('');
          }}
          getRowStyle={(a) => (activeAsset?.id === a.id ? { background: 'var(--surface-2)' } : undefined)}
          emptyText="未找到匹配的设备资产。"
        />
      </div>

      {/* Config Snapshots Panel for Selected Asset */}
      {activeAsset && (
        <FileDropZone
          className="card"
          style={{ display: 'flex', flexDirection: 'column', gap: 12 }}
          maxSize={5 * 1024 * 1024}
          onFiles={async (files) => {
            const f = files[0];
            if (!f) return;
            try {
              const decoded = await readFileTextSmart(f);
              setSnapContent(decoded.text);
              setSnapLabel(f.name.replace(/\.[^.]+$/, ''));
              toast(`已载入配置文件「${f.name}」，点击「保存新快照」归档`);
            } catch {
              toast('读取配置文件失败');
            }
          }}
          hint="松手载入设备配置文件到快照输入框（自动识别 UTF-8 / GBK）"
        >
          <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
            <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
              <Camera size={16} style={{ color: 'var(--accent)' }} />
              <strong>
                <Server size={13} style={{ verticalAlign: '-2px', marginRight: 4 }} />
                {activeAsset.name} ({activeAsset.ip}) — 配置快照与割接对比
              </strong>
            </div>
            <Pill tone="neutral">{assetSnapshots.length} 份历史快照</Pill>
          </div>

          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <input
              className="input input-sm"
              style={{ width: 200 }}
              value={snapLabel}
              onChange={(e) => setSnapLabel(e.target.value)}
              placeholder="快照标签（如 割接前基线）"
            />
            <button type="button" className="btn btn-sm btn-primary" onClick={handleSaveSnapshot}>
              <Plus size={13} /> 保存新快照
            </button>
          </div>
          <textarea
            className="input mono"
            rows={4}
            value={snapContent}
            onChange={(e) => setSnapContent(e.target.value)}
            placeholder="粘贴 `display current-configuration` 或 `show running-config` 文本，一键归档并支持跨版本 Diff 与安全基线体检..."
          />

          {assetSnapshots.length > 0 && (
            <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
              <div className="row-wrap" style={{ gap: 8, background: 'var(--surface-2)', padding: 10, borderRadius: 10, border: '1px solid var(--border)' }}>
                <FileDiff size={14} />
                <span style={{ fontSize: 12.5, fontWeight: 600 }}>快照对比 Diff：</span>
                <select className="input input-sm" style={{ width: 175 }} value={diffBaseId} onChange={(e) => setDiffBaseId(e.target.value)}>
                  <option value="">选择基准快照 (旧)</option>
                  {assetSnapshots.map((s) => (
                    <option key={s.id} value={s.id}>{s.label} ({s.createdAt.slice(5, 16)})</option>
                  ))}
                </select>
                <span>→</span>
                <select className="input input-sm" style={{ width: 175 }} value={diffHeadId} onChange={(e) => setDiffHeadId(e.target.value)}>
                  <option value="">选择目标快照 (新)</option>
                  {assetSnapshots.map((s) => (
                    <option key={s.id} value={s.id}>{s.label} ({s.createdAt.slice(5, 16)})</option>
                  ))}
                </select>
              </div>

              <div style={{ overflowX: 'auto' }}>
                <table className="table">
                  <thead>
                    <tr>
                      <th>快照标签</th>
                      <th>行数</th>
                      <th>归档时间</th>
                      <th>操作</th>
                    </tr>
                  </thead>
                  <tbody>
                    {assetSnapshots.map((s) => (
                      <tr key={s.id}>
                        <td style={{ fontWeight: 600 }}>{s.label}</td>
                        <td className="mono">{s.lines}</td>
                        <td className="mono" style={{ fontSize: 12 }}>{s.createdAt}</td>
                        <td>
                          <div style={{ display: 'flex', gap: 6 }}>
                            <button type="button" className="btn btn-sm btn-ghost" onClick={() => setLintSnapId(s.id)}>
                              <ShieldAlert size={12} /> 安全体检
                            </button>
                            <button
                              type="button"
                              className="btn btn-sm btn-ghost"
                              onClick={async () => toast((await copyText(s.content)) ? '已复制快照全文' : '复制失败')}
                            >
                              <Copy size={12} /> 复制
                            </button>
                            <button
                              type="button"
                              className="icon-btn"
                              onClick={() => persistSnapshots(snapshots.filter((x) => x.id !== s.id))}
                            >
                              <Trash2 size={12} />
                            </button>
                          </div>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </div>
          )}

          {diffResult && (
            <div style={{ background: 'var(--surface-2)', border: '1px solid var(--border)', borderRadius: 12, padding: 12, display: 'flex', flexDirection: 'column', gap: 8 }}>
              <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
                <strong>
                  Diff：{diffResult.base.label} → {diffResult.head.label}
                </strong>
                <div style={{ display: 'flex', gap: 6 }}>
                  <Pill tone="ok">+{diffResult.diff.added} 新增</Pill>
                  <Pill tone="err">-{diffResult.diff.removed} 删除</Pill>
                  <Pill tone="warn">~{diffResult.diff.modified} 修改</Pill>
                  <button
                    type="button"
                    className="btn btn-sm btn-ghost"
                    onClick={async () => toast((await copyText(diffResult.drafts.rollback)) ? '已复制回滚脚本草案' : '复制失败')}
                  >
                    <Copy size={12} /> 复制回滚草案
                  </button>
                </div>
              </div>
              <pre className="mono" style={{ fontSize: 11.5, maxHeight: 220, overflow: 'auto', margin: 0 }}>
                {diffResult.diff.rows
                  .filter((r) => r.kind !== 'equal')
                  .flatMap((r, idx) =>
                    r.kind === 'added'
                      ? [{ key: `${idx}-a`, prefix: '+ ', text: r.rightText ?? '', color: 'var(--ok)' }]
                      : r.kind === 'removed'
                        ? [{ key: `${idx}-r`, prefix: '- ', text: r.leftText ?? '', color: 'var(--err)' }]
                        : [
                            { key: `${idx}-m1`, prefix: '- ', text: r.leftText ?? '', color: 'var(--err)' },
                            { key: `${idx}-m2`, prefix: '+ ', text: r.rightText ?? '', color: 'var(--ok)' },
                          ],
                  )
                  .map((item) => (
                    <div key={item.key}>
                      <span style={{ color: item.color, fontWeight: 700 }}>{item.prefix}</span>
                      <HighlightedConfigLine text={item.text} />
                    </div>
                  ))}
                {diffResult.diff.rows.every((r) => r.kind === 'equal') &&
                  '两份快照核心配置完全一致（已忽略动态时间头）'}
              </pre>
            </div>
          )}

          {lintResult && (
            <Banner tone={lintResult.report.score >= 85 ? 'ok' : lintResult.report.score >= 60 ? 'warn' : 'err'}>
              <strong>
                快照「{lintResult.snap.label}」安全基线评分：{lintResult.report.score} / 100
              </strong>
              （识别厂商：{lintResult.report.detectedVendor}，检出 {lintResult.report.findings.length} 项风险：
              {lintResult.report.findings.slice(0, 5).map((f) => `${f.ruleId} ${f.title}`).join('；') || '未发现明显基线风险'}）
            </Banner>
          )}
        </FileDropZone>
      )}
        </>
      )}
    </div>
  );
};

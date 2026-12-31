import React, { useEffect, useMemo, useState } from 'react';
import type { ColumnDef, VisibilityState } from '@tanstack/react-table';
import { toast as sonnerToast } from 'sonner';
import {
  applyCliPlaceholders,
  CLI_CATEGORIES,
  CLI_PLACEHOLDERS,
  CLI_VENDORS,
  VENDOR_CLI_ENTRIES,
  type CliEntry,
  type CliRisk,
  type VendorId,
} from '../../data/vendorCli';
import { Copyable, PageHeader, Pill } from '../../components/ui';
import { NpDataTable } from '../../components/NpDataTable';
import { SubTabRail, type SubTabItem } from '../../components/SubTabRail';
import { useApp } from '../../context/AppContext';

const CLI_CATEGORY_DESC: Record<string, string> = {
  '全部': '浏览全部多厂商运维与防火墙高频命令',
  '基础与系统': '版本、序列号、保存、时钟、SSH 与重启',
  '接口与光模块': '状态、错包 CRC、光功率 DDM 与速率双工',
  '二层交换与 VLAN': 'VLAN、Trunk/Access、MAC 表与环路隔离',
  '堆叠 / 聚合 / 生成树': 'Eth-Trunk/LACP、IRF/CSS 堆叠与 STP 状态',
  '静态路由与 OSPF': '路由表查询、静态路由与 OSPF 邻居排障',
  'BGP / ISIS / VRF': 'BGP 对等体、路由发布、IS-IS 与多 VRF 隔离',
  '高可用与监控': 'VRRP、HRP/RBM 双机热备、SNMP 与健康监测',
  '安全 / ACL / NAT / 防火墙': '安全策略、会话表、NAT 映射与 ACL 命中',
  'VPN 与隧道': 'IPSec IKE/SA 状态、GRE 与 SSL VPN 排查',
  'DHCP / DNS / QoS': '地址池分配、中继、限速策略与队列统计',
  '文件管理 / 升级与救砖': 'Flash 文件、TFTP/FTP 备份、版本升级与回滚',
  '排障 / 抓包与日志': '端口镜像、流统计、Ping/Tracert 与 Syslog',
};

const K_VENDORS = 'np_web_cli_vendors_v2';
const K_FAVS = 'np_web_cli_favs_v2';
const K_CUSTOM = 'np_web_cli_custom_v2';
const DEFAULT_VENDORS: VendorId[] = ['cisco', 'huawei', 'h3c', 'usg', 'linux'];
const SWITCH_PRESET: VendorId[] = ['cisco', 'huawei', 'h3c', 'ruijie', 'juniper', 'linux'];
const FW_PRESET: VendorId[] = ['usg', 'secpath', 'hillstone', 'sangfor'];

function entryKey(e: CliEntry): string {
  return e.id ?? `${e.category}::${e.task}`;
}

export const VendorCliPage: React.FC = () => {
  const { toast } = useApp();
  const [query, setQuery] = useState('');
  const [category, setCategory] = useState<string>('全部');
  const [riskFilter, setRiskFilter] = useState<'all' | CliRisk>('all');
  const [onlyFavs, setOnlyFavs] = useState(false);
  const [showSlots, setShowSlots] = useState(false);
  const [showAllSlots, setShowAllSlots] = useState(false);
  const [slots, setSlots] = useState<Record<string, string>>({});
  const [vendors, setVendors] = useState<VendorId[]>(() => {
    try {
      const raw = localStorage.getItem(K_VENDORS);
      if (raw) {
        const valid = new Set(CLI_VENDORS.map((v) => v.id));
        const parsed = (JSON.parse(raw) as VendorId[]).filter((v) => valid.has(v));
        if (parsed.length > 0) return parsed;
      }
    } catch { /* ignore */ }
    return DEFAULT_VENDORS;
  });
  const [favs, setFavs] = useState<string[]>(() => {
    try {
      const raw = localStorage.getItem(K_FAVS);
      if (raw) return JSON.parse(raw) as string[];
    } catch { /* ignore */ }
    return [];
  });
  const [customs, setCustoms] = useState<CliEntry[]>(() => {
    try {
      const raw = localStorage.getItem(K_CUSTOM);
      if (raw) return (JSON.parse(raw) as CliEntry[]).map((e) => ({ ...e, isCustom: true }));
    } catch { /* ignore */ }
    return [];
  });
  const [showCustomForm, setShowCustomForm] = useState(false);
  const [draftTask, setDraftTask] = useState('');
  const [draftCat, setDraftCat] = useState<string>(CLI_CATEGORIES[1]);
  const [draftRisk, setDraftRisk] = useState<CliRisk>('read');
  const [draftNote, setDraftNote] = useState('');
  const [draftCmds, setDraftCmds] = useState<Partial<Record<VendorId, string>>>({});

  useEffect(() => {
    try { localStorage.setItem(K_VENDORS, JSON.stringify(vendors)); } catch { /* ignore */ }
  }, [vendors]);
  useEffect(() => {
    try { localStorage.setItem(K_FAVS, JSON.stringify(favs)); } catch { /* ignore */ }
  }, [favs]);
  useEffect(() => {
    try { localStorage.setItem(K_CUSTOM, JSON.stringify(customs)); } catch { /* ignore */ }
  }, [customs]);

  const toggleVendor = (id: VendorId) => {
    setVendors((prev) => {
      if (prev.includes(id)) return prev.length > 1 ? prev.filter((v) => v !== id) : prev;
      return CLI_VENDORS.map((v) => v.id).filter((v) => prev.includes(v) || v === id);
    });
  };

  const toggleFav = (key: string) => {
    setFavs((prev) => (prev.includes(key) ? prev.filter((k) => k !== key) : [...prev, key]));
  };

  const deleteCustomEntry = (entry: CliEntry) => {
    const key = entryKey(entry);
    setCustoms((prev) => prev.filter((c) => entryKey(c) !== key));
    sonnerToast(`已删除自定义命令「${entry.task}」`, {
      duration: 5000,
      action: {
        label: '撤销',
        onClick: () => {
          setCustoms((prev) => (prev.some((c) => entryKey(c) === key) ? prev : [entry, ...prev]));
        },
      },
    });
  };

  const allEntries = useMemo(() => [...customs, ...VENDOR_CLI_ENTRIES], [customs]);
  const favSet = useMemo(() => new Set(favs), [favs]);
  const filledSlotCount = useMemo(() => Object.values(slots).filter((v) => v.trim()).length, [slots]);

  const categoryItems = useMemo<SubTabItem<string>[]>(() => {
    const counts = new Map<string, number>();
    for (const e of allEntries) {
      counts.set(e.category, (counts.get(e.category) ?? 0) + 1);
    }
    return CLI_CATEGORIES.map((c) => ({
      id: c,
      label: c,
      description: CLI_CATEGORY_DESC[c],
      badge: c === '全部' ? allEntries.length : (counts.get(c) ?? 0),
      keywords: [c, CLI_CATEGORY_DESC[c] ?? ''],
    }));
  }, [allEntries]);

  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase();
    const list = allEntries.filter((entry) => {
      if (onlyFavs && !favSet.has(entryKey(entry))) return false;
      if (category !== '全部' && entry.category !== category) return false;
      if (riskFilter !== 'all' && entry.risk !== riskFilter) return false;
      if (!q) return true;
      const cmdsText = Object.values(entry.commands).filter(Boolean).join(' ');
      const hay = `${entry.category} ${entry.task} ${entry.note ?? ''} ${cmdsText}`.toLowerCase();
      return hay.includes(q);
    });
    return [...list].sort((a, b) => (favSet.has(entryKey(a)) ? 0 : 1) - (favSet.has(entryKey(b)) ? 0 : 1));
  }, [allEntries, query, category, riskFilter, onlyFavs, favSet]);

  const activeVendors = useMemo(() => CLI_VENDORS.filter((v) => vendors.includes(v.id)), [vendors]);
  const columnVisibility = useMemo<VisibilityState>(() => {
    const vis: VisibilityState = {};
    for (const v of CLI_VENDORS) vis[v.id] = vendors.includes(v.id);
    return vis;
  }, [vendors]);

  const columns = useMemo<ColumnDef<CliEntry>[]>(
    () => [
      {
        id: 'task',
        accessorKey: 'task',
        header: () => <div style={{ minWidth: 210 }}>场景 / 任务</div>,
        cell: ({ row }) => {
          const entry = row.original;
          const key = entryKey(entry);
          const isFav = favSet.has(key);
          const riskTone = entry.risk === 'danger' ? 'err' : entry.risk === 'config' ? 'warn' : 'ok';
          const riskText = entry.risk === 'danger' ? '高危' : entry.risk === 'config' ? '变更' : '只读';
          return (
            <div style={{ minWidth: 210 }}>
              <div className="row" style={{ gap: 6, alignItems: 'flex-start' }}>
                <button
                  type="button"
                  onClick={() => toggleFav(key)}
                  title={isFav ? '取消收藏' : '收藏置顶'}
                  style={{
                    background: 'none',
                    border: 'none',
                    cursor: 'pointer',
                    padding: 0,
                    color: isFav ? 'var(--warn)' : 'var(--muted)',
                    fontSize: 15,
                    lineHeight: 1.2,
                  }}
                >
                  {isFav ? '★' : '☆'}
                </button>
                <div style={{ fontWeight: 600, fontSize: 13 }}>{entry.task}</div>
              </div>
              <div className="row-wrap" style={{ gap: 4, marginTop: 4 }}>
                <Pill tone={riskTone} sq>{riskText}</Pill>
                <Pill sq>{entry.category}</Pill>
                {entry.isCustom && (
                  <button
                    type="button"
                    className="btn btn-sm btn-sq"
                    style={{ padding: '0 6px', fontSize: 11 }}
                    onClick={() => deleteCustomEntry(entry)}
                  >
                    删除
                  </button>
                )}
              </div>
              {entry.note && (
                <div style={{ fontSize: 11.5, color: entry.risk === 'danger' ? 'var(--err)' : 'var(--muted)', marginTop: 4 }}>
                  {entry.note}
                </div>
              )}
            </div>
          );
        },
      },
      ...CLI_VENDORS.map<ColumnDef<CliEntry>>((v) => ({
        id: v.id,
        header: () => <div style={{ minWidth: 195 }}>{v.label}</div>,
        enableSorting: false,
        cell: ({ row }) => {
          const raw = row.original.commands[v.id] ?? '—';
          const cmd = applyCliPlaceholders(raw, slots);
          return (
            <div style={{ minWidth: 195 }}>
              <Copyable value={cmd} />
            </div>
          );
        },
      })),
    ],
    [favSet, slots],
  );

  const visibleSlots = showAllSlots ? CLI_PLACEHOLDERS : CLI_PLACEHOLDERS.slice(0, 7);

  const saveCustomEntry = () => {
    const task = draftTask.trim();
    const cleaned = {} as Record<VendorId, string>;
    let count = 0;
    for (const v of CLI_VENDORS) {
      const val = (draftCmds[v.id] ?? '').trim();
      cleaned[v.id] = val || '—';
      if (val) count++;
    }
    if (!task || count === 0) {
      toast('请填写任务名称并至少输入 1 个厂商命令');
      return;
    }
    const item: CliEntry = {
      id: `custom_${Date.now()}`,
      category: draftCat,
      task,
      risk: draftRisk,
      note: draftNote.trim() || undefined,
      commands: cleaned,
      isCustom: true,
    };
    setCustoms((prev) => [item, ...prev]);
    setDraftTask('');
    setDraftNote('');
    setDraftCmds({});
    setShowCustomForm(false);
    toast('已新增自定义 CLI 命令');
  };

  return (
    <div className="stack">
      <PageHeader
        title="多厂商 CLI 速查"
        subtitle={`${CLI_VENDORS.length} 大厂商（含华为 USG / 华三 SecPath / 山石 / 深信服）高频命令对照，支持冻结首列横向比对、实时参数填槽与收藏`}
        back
        badge={<Pill tone="ok">纯离线 · {VENDOR_CLI_ENTRIES.length} 条</Pill>}
        actions={
          <button type="button" className="btn btn-sm btn-sq" onClick={() => setShowCustomForm((v) => !v)}>
            {showCustomForm ? '收起表单' : '+ 自定义命令'}
          </button>
        }
      />

      {showCustomForm && (
        <div className="card stack" style={{ gap: 10 }}>
          <div style={{ fontWeight: 700, fontSize: 13.5 }}>新增自定义命令（保存在浏览器本地）</div>
          <div className="row-wrap" style={{ gap: 8 }}>
            <input
              className="input flex-1"
              style={{ minWidth: 200 }}
              value={draftTask}
              onChange={(e) => setDraftTask(e.target.value)}
              placeholder="场景 / 任务名称 *"
            />
            <select className="input" style={{ width: 'auto' }} value={draftCat} onChange={(e) => setDraftCat(e.target.value)}>
              {CLI_CATEGORIES.slice(1).map((c) => <option key={c} value={c}>{c}</option>)}
            </select>
            <select className="input" style={{ width: 'auto' }} value={draftRisk} onChange={(e) => setDraftRisk(e.target.value as CliRisk)}>
              <option value="read">只读巡检</option>
              <option value="config">变更配置</option>
              <option value="danger">高危操作</option>
            </select>
          </div>
          <input className="input" value={draftNote} onChange={(e) => setDraftNote(e.target.value)} placeholder="备注 / 注意事项（可选）" />
          <div className="grid-2" style={{ gap: 8 }}>
            {CLI_VENDORS.map((v) => (
              <input
                key={v.id}
                className="input mono"
                value={draftCmds[v.id] ?? ''}
                onChange={(e) => setDraftCmds((prev) => ({ ...prev, [v.id]: e.target.value }))}
                placeholder={`${v.label} 命令`}
              />
            ))}
          </div>
          <div className="row" style={{ justifyContent: 'flex-end', gap: 8 }}>
            <button type="button" className="btn btn-sm btn-sq" onClick={() => setShowCustomForm(false)}>取消</button>
            <button type="button" className="btn btn-sm btn-cta btn-sq" onClick={saveCustomEntry}>保存命令</button>
          </div>
        </div>
      )}

      <div className="card">
        <div className="row-wrap" style={{ gap: 8 }}>
          <input
            className="input flex-1"
            style={{ minWidth: 220 }}
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder="搜索任务或命令（如 会话表 / hrp / rbm / mac / bgp / 光模块 / 黑名单）..."
          />
          {query && (
            <button type="button" className="btn btn-sq" onClick={() => setQuery('')}>清空</button>
          )}
        </div>

        <div className="row-wrap" style={{ marginTop: 10, gap: 6 }}>
          {([
            ['all', '全部级别'],
            ['read', '只读巡检'],
            ['config', '变更配置'],
            ['danger', '高危操作'],
          ] as const).map(([id, label]) => (
            <button key={id} type="button" className={`chip${riskFilter === id ? ' active' : ''}`} onClick={() => setRiskFilter(id)}>
              {label}
            </button>
          ))}
          <button type="button" className={`chip${onlyFavs ? ' active' : ''}`} onClick={() => setOnlyFavs((v) => !v)}>
            ★ 仅看收藏{favs.length > 0 ? ` (${favs.length})` : ''}
          </button>
          <button type="button" className={`chip${showSlots ? ' active' : ''}`} onClick={() => setShowSlots((v) => !v)}>
            参数填槽{filledSlotCount > 0 ? ` (${filledSlotCount})` : ''}
          </button>
        </div>

        {showSlots && (
          <div style={{ marginTop: 10, padding: 10, background: 'var(--surface-2)', borderRadius: 10, border: '1px solid var(--border)' }}>
            <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 8, gap: 6 }}>
              <span style={{ fontSize: 12, color: 'var(--muted)' }}>填入参数后整页所有匹配占位符将实时替换：</span>
              <div className="row" style={{ gap: 6 }}>
                <button type="button" className="btn btn-sm btn-sq" onClick={() => setShowAllSlots((v) => !v)}>
                  {showAllSlots ? '精简' : `展开全部 (${CLI_PLACEHOLDERS.length})`}
                </button>
                {filledSlotCount > 0 && (
                  <button type="button" className="btn btn-sm btn-sq" onClick={() => setSlots({})}>清空</button>
                )}
              </div>
            </div>
            <div className="row-wrap" style={{ gap: 8 }}>
              {visibleSlots.map((s) => (
                <input
                  key={s.token}
                  className="input mono"
                  style={{ width: 156, fontSize: 12 }}
                  value={slots[s.token] ?? ''}
                  onChange={(e) => setSlots((prev) => ({ ...prev, [s.token]: e.target.value }))}
                  placeholder={`${s.label} ${s.token}`}
                />
              ))}
            </div>
          </div>
        )}

        <div style={{ marginTop: 10 }}>
          <SubTabRail
            items={categoryItems}
            activeId={category}
            onSelect={setCategory}
            ariaLabel="厂商命令场景分类"
            variant="chip"
            pickerMode="always"
            searchPlaceholder="筛选场景分类（如 vlan / bgp / nat / 防火墙）..."
          />
        </div>

        <div className="row-wrap" style={{ marginTop: 10, gap: 6, alignItems: 'center' }}>
          <span style={{ fontSize: 12, color: 'var(--muted)', marginRight: 2 }}>显示厂商列：</span>
          {CLI_VENDORS.map((v) => (
            <button key={v.id} type="button" className={`chip${vendors.includes(v.id) ? ' active' : ''}`} onClick={() => toggleVendor(v.id)}>
              {v.label}
            </button>
          ))}
          <button type="button" className="btn btn-sm btn-sq" onClick={() => setVendors(SWITCH_PRESET)}>常用交换</button>
          <button type="button" className="btn btn-sm btn-sq" onClick={() => setVendors(FW_PRESET)}>国内防火墙</button>
          <button type="button" className="btn btn-sm btn-sq" onClick={() => setVendors(CLI_VENDORS.map((v) => v.id))}>全选</button>
        </div>
      </div>

      <div className="card card-tight">
        <div style={{ padding: '10px 14px', fontSize: 12.5, color: 'var(--muted)', borderBottom: '1px solid var(--border)' }}>
          共匹配 <strong className="mono" style={{ color: 'var(--ink)' }}>{filtered.length}</strong> / {allEntries.length} 条命令（显示 {activeVendors.length} 家厂商 · 首列已冻结便于横向对照）
        </div>
        <NpDataTable
          data={filtered}
          columns={columns}
          columnVisibility={columnVisibility}
          stickyFirstCol
          pageSize={25}
          pageSizeOptions={[15, 25, 50, 100]}
          emptyText="没有匹配的命令条目，请尝试更换关键词或分类。"
        />
      </div>
    </div>
  );
};

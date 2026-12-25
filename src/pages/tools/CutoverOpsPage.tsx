import React, { useEffect, useMemo, useState } from 'react';
import {
  AlertTriangle,
  CheckCircle2,
  ClipboardCheck,
  Copy,
  Download,
  FileDiff,
  Layers,
  Play,
  Plus,
  Search,
  Server,
  ShieldAlert,
  Square,
  Trash2,
  X,
} from 'lucide-react';
import {
  isTauriNative,
  nativeBridge,
  type BatchExecEvent,
  type BatchHostResult,
  type BatchTargetInput,
} from '../../services/nativeBridge';
import { computeConfigDiff, type ConfigDiffResult } from '../../utils/configDiff';
import { copyText, readStorage } from '../../utils/format';
import { Banner, PageHeader, Pill } from '../../components/ui';
import { useApp } from '../../context/AppContext';
import { useTabScope } from '../../context/TabScopeContext';

interface StoredAsset {
  id: string;
  name: string;
  ip: string;
  vendor: string;
  mgmtPort: number;
  group: string;
}

interface HostEntry {
  id: string;
  name: string;
  host: string;
  port: number;
  protocol: 'ssh' | 'telnet';
  vendor: string;
  selected: boolean;
}

const STORAGE_ASSETS = 'np_v3_device_assets_v1';

const VENDOR_TEMPLATES: Record<string, { label: string; commands: string[] }> = {
  huawei: {
    label: '华为 VRP 割接巡检',
    commands: [
      'display interface brief',
      'display ip routing-table statistics',
      'display bgp peer',
      'display ospf peer brief',
      'display transceiver diagnosis interface',
      'display arp statistics',
    ],
  },
  h3c: {
    label: '华三 Comware 割接巡检',
    commands: [
      'display interface brief',
      'display ip routing-table statistics',
      'display bgp peer ipv4',
      'display ospf peer',
      'display transceiver manuinfo',
      'display lldp neighbor-information list',
    ],
  },
  cisco: {
    label: '思科 IOS / NX-OS 割接巡检',
    commands: [
      'show ip interface brief',
      'show ip route summary',
      'show ip bgp summary',
      'show ip ospf neighbor',
      'show interfaces status',
      'show cdp neighbors',
    ],
  },
  ruijie: {
    label: '锐捷 RGOS 割接巡检',
    commands: [
      'show ip interface brief',
      'show ip route summary',
      'show ip ospf neighbor',
      'show interfaces status',
      'show lldp neighbors',
    ],
  },
  linux: {
    label: 'Linux 服务器巡检',
    commands: [
      'hostname && uptime',
      'ip -br addr',
      'ip route',
      'ss -tlnp | head -n 30',
      'df -h',
    ],
  },
};

const DANGEROUS_CMD_RE =
  /(?:^|\s)(?:reload|reboot|poweroff|halt|shutdown|reset\s+saved|erase|format|delete|write\s+erase|rm\s+-rf|undo\s+|no\s+interface|no\s+router|save\s+force|mkfs)/i;

function normalizeVendor(raw: string): string {
  const low = raw.toLowerCase();
  if (low.includes('华为') || low.includes('huawei') || low.includes('vrp')) return 'huawei';
  if (low.includes('华三') || low.includes('h3c') || low.includes('comware')) return 'h3c';
  if (low.includes('思科') || low.includes('cisco') || low.includes('ios')) return 'cisco';
  if (low.includes('锐捷') || low.includes('ruijie')) return 'ruijie';
  if (low.includes('juniper') || low.includes('junos')) return 'juniper';
  if (low.includes('linux') || low.includes('服务器')) return 'linux';
  return 'huawei';
}

function downloadBlob(filename: string, content: string, mime: string) {
  const blob = new Blob([content], { type: mime });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  a.click();
  window.setTimeout(() => URL.revokeObjectURL(url), 1000);
}

function escapeHtml(s: string): string {
  return s
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');
}

interface DiffCellItem {
  hostId: string;
  hostName: string;
  hostIp: string;
  command: string;
  beforeText: string;
  afterText: string;
  diff: ConfigDiffResult;
  changedCount: number;
}

export const CutoverOpsPage: React.FC = () => {
  const { toast } = useApp();
  const tabScope = useTabScope();
  const native = isTauriNative();

  const [workMode, setWorkMode] = useState<'cutover' | 'batch'>('cutover');
  const [cutoverTitle, setCutoverTitle] = useState(() => `核心网络割接巡检-${new Date().toISOString().slice(0, 10)}`);

  // Device target roster
  const [hosts, setHosts] = useState<HostEntry[]>(() => {
    const saved = readStorage<StoredAsset[]>(STORAGE_ASSETS, []);
    return saved.map((a) => ({
      id: a.id,
      name: a.name || a.ip,
      host: a.ip,
      port: a.mgmtPort || 22,
      protocol: a.mgmtPort === 23 ? 'telnet' : 'ssh',
      vendor: normalizeVendor(a.vendor || 'huawei'),
      selected: true,
    }));
  });
  const [pasteText, setPasteText] = useState('');
  const [showPasteBox, setShowPasteBox] = useState(false);

  // Credentials (strictly in-memory only)
  const [username, setUsername] = useState('admin');
  const [password, setPassword] = useState('');
  const [privateKeyPem, setPrivateKeyPem] = useState('');
  const [showAdvAuth, setShowAdvAuth] = useState(false);
  const [jumpHost, setJumpHost] = useState('');
  const [jumpPort, setJumpPort] = useState('22');
  const [jumpUser, setJumpUser] = useState('');
  const [jumpPass, setJumpPass] = useState('');
  const [concurrency, setConcurrency] = useState(4);
  const [disablePaging, setDisablePaging] = useState(true);

  // Commands
  const [templateVendor, setTemplateVendor] = useState<string>('huawei');
  const [commandsText, setCommandsText] = useState<string>(VENDOR_TEMPLATES.huawei.commands.join('\n'));

  // Execution state
  const [runningPhase, setRunningPhase] = useState<null | 'pre' | 'post' | 'batch'>(null);
  const [runningIds, setRunningIds] = useState<Set<string>>(new Set());
  const [preResults, setPreResults] = useState<Record<string, BatchHostResult>>({});
  const [postResults, setPostResults] = useState<Record<string, BatchHostResult>>({});
  const [batchResults, setBatchResults] = useState<Record<string, BatchHostResult>>({});
  const [preAt, setPreAt] = useState<string>('');
  const [postAt, setPostAt] = useState<string>('');
  const [error, setError] = useState<string | null>(null);

  // Diff viewer & batch search
  const [selectedDiffKey, setSelectedDiffKey] = useState<string>('');
  const [onlyShowDiff, setOnlyShowDiff] = useState<boolean>(false);
  const [batchSearch, setBatchSearch] = useState<string>('');
  const [pendingDangerRun, setPendingDangerRun] = useState<{
    phase: 'pre' | 'post' | 'batch';
    hits: string[];
  } | null>(null);

  const selectedHosts = useMemo(() => hosts.filter((h) => h.selected), [hosts]);
  const parsedCommands = useMemo(
    () => commandsText.split(/\r?\n/).map((s) => s.trim()).filter(Boolean),
    [commandsText],
  );

  useEffect(() => {
    if (!tabScope) return;
    if (runningPhase) {
      const lbl =
        runningPhase === 'pre'
          ? '采集中(割接前)'
          : runningPhase === 'post'
            ? '采集中(割接后)'
            : '批量执行中';
      tabScope.setActivity({ active: true, tone: 'ok', label: lbl });
    } else {
      tabScope.setActivity(null);
    }
  }, [tabScope, runningPhase]);

  const reloadFromAssets = () => {
    const saved = readStorage<StoredAsset[]>(STORAGE_ASSETS, []);
    if (saved.length === 0) {
      toast('设备资产台账为空，可直接粘贴 IP 列表添加');
      return;
    }
    setHosts((prev) => {
      const existingIps = new Set(prev.map((p) => `${p.host}:${p.port}`));
      const additions: HostEntry[] = [];
      for (const a of saved) {
        const port = a.mgmtPort || 22;
        if (!existingIps.has(`${a.ip}:${port}`)) {
          additions.push({
            id: a.id,
            name: a.name || a.ip,
            host: a.ip,
            port,
            protocol: port === 23 ? 'telnet' : 'ssh',
            vendor: normalizeVendor(a.vendor || 'huawei'),
            selected: true,
          });
        }
      }
      if (additions.length === 0) {
        toast('资产台账中的所有设备均已在列表中');
        return prev;
      }
      toast(`已导入 ${additions.length} 台资产设备`);
      return [...prev, ...additions];
    });
  };

  const addPastedHosts = () => {
    const lines = pasteText
      .split(/\r?\n/)
      .map((l) => l.trim())
      .filter((l) => l && !l.startsWith('#'));
    if (lines.length === 0) return;

    const added: HostEntry[] = [];
    lines.forEach((line, idx) => {
      // Accept formats: `10.0.0.1` | `10.0.0.1:23 telnet` | `CORE-SW1 10.0.0.1 ssh h3c`
      const parts = line.split(/[\s,]+/).filter(Boolean);
      let name = '';
      let hostPort = '';
      let protocol: 'ssh' | 'telnet' = 'ssh';
      let vendor = templateVendor;

      if (parts.length === 1) {
        hostPort = parts[0];
        name = parts[0];
      } else if (/^[\d.:a-fA-F[\]]+$/.test(parts[0])) {
        hostPort = parts[0];
        name = parts[0];
        for (const p of parts.slice(1)) {
          const low = p.toLowerCase();
          if (low === 'ssh' || low === 'telnet') protocol = low;
          else vendor = normalizeVendor(p);
        }
      } else {
        name = parts[0];
        hostPort = parts[1];
        for (const p of parts.slice(2)) {
          const low = p.toLowerCase();
          if (low === 'ssh' || low === 'telnet') protocol = low;
          else vendor = normalizeVendor(p);
        }
      }

      let host = hostPort;
      let port = protocol === 'telnet' ? 23 : 22;
      const colonIdx = hostPort.lastIndexOf(':');
      if (colonIdx > 0 && !hostPort.includes(']')) {
        const maybePort = Number(hostPort.slice(colonIdx + 1));
        if (Number.isInteger(maybePort) && maybePort > 0 && maybePort <= 65535) {
          host = hostPort.slice(0, colonIdx);
          port = maybePort;
          if (port === 23) protocol = 'telnet';
        }
      }

      added.push({
        id: `host-${Date.now()}-${idx}`,
        name,
        host,
        port,
        protocol,
        vendor,
        selected: true,
      });
    });

    setHosts((prev) => [...prev, ...added]);
    setPasteText('');
    setShowPasteBox(false);
    toast(`已添加 ${added.length} 台设备`);
  };

  const executePhase = async (phase: 'pre' | 'post' | 'batch', bypassDangerCheck = false) => {
    if (selectedHosts.length === 0) {
      toast('请至少勾选一台目标设备');
      return;
    }
    if (parsedCommands.length === 0) {
      toast('请至少输入一条命令');
      return;
    }

    if (!bypassDangerCheck) {
      const hits = parsedCommands.filter((c) => DANGEROUS_CMD_RE.test(c));
      if (hits.length > 0) {
        setPendingDangerRun({ phase, hits });
        return;
      }
    }

    setError(null);
    setRunningPhase(phase);
    setRunningIds(new Set());
    if (phase === 'pre') setPreResults({});
    if (phase === 'post') setPostResults({});
    if (phase === 'batch') setBatchResults({});

    const targets: BatchTargetInput[] = selectedHosts.map((h) => ({
      id: h.id,
      name: h.name,
      host: h.host,
      port: h.port,
      protocol: h.protocol,
      vendor: h.vendor,
    }));

    try {
      const summary = await nativeBridge.batchExecStream(
        {
          targets,
          commands: parsedCommands,
          defaultUsername: username.trim() || undefined,
          defaultPassword: password || undefined,
          defaultPrivateKeyPem: privateKeyPem.trim() || undefined,
          jumpHost: jumpHost.trim() || undefined,
          jumpPort: jumpHost.trim() ? Number(jumpPort) || 22 : undefined,
          jumpUsername: jumpUser.trim() || undefined,
          jumpPassword: jumpPass || undefined,
          concurrency,
          disablePaging,
        },
        (ev: BatchExecEvent) => {
          if (ev.event === 'hostStarted') {
            setRunningIds((prev) => new Set(prev).add(ev.data.targetId));
          } else if (ev.event === 'hostDone') {
            setRunningIds((prev) => {
              const next = new Set(prev);
              next.delete(ev.data.result.targetId);
              return next;
            });
            const apply = (prev: Record<string, BatchHostResult>) => ({
              ...prev,
              [ev.data.result.targetId]: ev.data.result,
            });
            if (phase === 'pre') setPreResults(apply);
            else if (phase === 'post') setPostResults(apply);
            else setBatchResults(apply);
          }
        },
      );

      const stamp = new Date().toLocaleString();
      if (phase === 'pre') setPreAt(stamp);
      if (phase === 'post') setPostAt(stamp);
      toast(
        `完成：成功 ${summary.succeededHosts}/${summary.totalHosts} 台（耗时 ${(summary.totalDurationMs / 1000).toFixed(1)}s）`,
      );
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setRunningPhase(null);
      setRunningIds(new Set());
    }
  };

  // Compute Cutover Pre vs Post Diff Matrix
  const diffItems = useMemo<DiffCellItem[]>(() => {
    const out: DiffCellItem[] = [];
    const hostIds = Array.from(new Set([...Object.keys(preResults), ...Object.keys(postResults)]));
    for (const hid of hostIds) {
      const pre = preResults[hid];
      const post = postResults[hid];
      const hostName = post?.name || pre?.name || hid;
      const hostIp = post?.host || pre?.host || '';
      const cmdList = Array.from(
        new Set([
          ...(pre?.commands.map((c) => c.command) ?? []),
          ...(post?.commands.map((c) => c.command) ?? []),
        ]),
      );
      for (const cmd of cmdList) {
        const b = pre?.commands.find((c) => c.command === cmd)?.output ?? '';
        const a = post?.commands.find((c) => c.command === cmd)?.output ?? '';
        const diff = computeConfigDiff(b, a, {
          ignoreBlank: true,
          ignoreDynamicHeaders: true,
          trimTrailing: true,
        });
        const changedCount = diff.added + diff.removed + diff.modified;
        out.push({
          hostId: hid,
          hostName,
          hostIp,
          command: cmd,
          beforeText: b,
          afterText: a,
          diff,
          changedCount,
        });
      }
    }
    return out;
  }, [preResults, postResults]);

  const activeDiffItem = useMemo(() => {
    if (diffItems.length === 0) return null;
    return (
      diffItems.find((d) => `${d.hostId}||${d.command}` === selectedDiffKey) ??
      diffItems.find((d) => d.changedCount > 0) ??
      diffItems[0]
    );
  }, [diffItems, selectedDiffKey]);

  const exportCutoverMarkdown = () => {
    if (diffItems.length === 0) {
      toast('请先完成割接前与割接后采集');
      return;
    }
    const lines: string[] = [
      `# ${cutoverTitle}`,
      '',
      `- 割接前基线时间：${preAt || '未采集'}`,
      `- 割接后验收时间：${postAt || '未采集'}`,
      `- 巡检项总数：${diffItems.length}（无变化 ${diffItems.filter((d) => d.changedCount === 0).length} · 有变化 ${diffItems.filter((d) => d.changedCount > 0).length}）`,
      '',
      '| 设备 | IP | 巡检命令 | 新增 | 删除 | 修改 | 状态 |',
      '| --- | --- | --- | ---: | ---: | ---: | --- |',
    ];
    for (const item of diffItems) {
      lines.push(
        `| ${item.hostName} | ${item.hostIp} | \`${item.command}\` | +${item.diff.added} | -${item.diff.removed} | ~${item.diff.modified} | ${item.changedCount === 0 ? '无变化' : '存在差异'} |`,
      );
    }
    for (const item of diffItems.filter((d) => d.changedCount > 0)) {
      lines.push('', `## 差异明细：${item.hostName} (${item.hostIp}) — \`${item.command}\``, '', '```diff');
      for (const r of item.diff.rows) {
        if (r.kind === 'removed') lines.push(`- ${r.leftText ?? ''}`);
        else if (r.kind === 'added') lines.push(`+ ${r.rightText ?? ''}`);
        else if (r.kind === 'modified') {
          lines.push(`- ${r.leftText ?? ''}`);
          lines.push(`+ ${r.rightText ?? ''}`);
        }
      }
      lines.push('```');
    }
    downloadBlob(`${cutoverTitle}.md`, lines.join('\n'), 'text/markdown;charset=utf-8');
    toast('已导出 Markdown 割接验收报告');
  };

  const exportCutoverHtml = () => {
    if (diffItems.length === 0) {
      toast('请先完成割接前与割接后采集');
      return;
    }
    const rowsHtml = diffItems
      .map(
        (d) =>
          `<tr><td>${escapeHtml(d.hostName)}</td><td>${escapeHtml(d.hostIp)}</td><td><code>${escapeHtml(d.command)}</code></td><td style="color:#15803d">+${d.diff.added}</td><td style="color:#b91c1c">-${d.diff.removed}</td><td style="color:#b45309">~${d.diff.modified}</td><td>${d.changedCount === 0 ? '✅ 一致' : '⚠ 变更'}</td></tr>`,
      )
      .join('');
    const diffDetails = diffItems
      .filter((d) => d.changedCount > 0)
      .map((d) => {
        const body = d.diff.rows
          .filter((r) => r.kind !== 'equal')
          .map((r) => {
            if (r.kind === 'added') return `<div style="background:#dcfce7;color:#14532d">+ ${escapeHtml(r.rightText ?? '')}</div>`;
            if (r.kind === 'removed') return `<div style="background:#fee2e2;color:#7f1d1d">- ${escapeHtml(r.leftText ?? '')}</div>`;
            return `<div style="background:#fee2e2;color:#7f1d1d">- ${escapeHtml(r.leftText ?? '')}</div><div style="background:#dcfce7;color:#14532d">+ ${escapeHtml(r.rightText ?? '')}</div>`;
          })
          .join('');
        return `<h3>${escapeHtml(d.hostName)} (${escapeHtml(d.hostIp)}) · <code>${escapeHtml(d.command)}</code></h3><pre style="padding:10px;border:1px solid #e2e8f0;border-radius:8px;overflow:auto">${body}</pre>`;
      })
      .join('');
    const html = `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>${escapeHtml(cutoverTitle)}</title><style>body{font-family:system-ui,-apple-system,sans-serif;max-width:1080px;margin:24px auto;padding:0 16px;color:#0f172a}table{width:100%;border-collapse:collapse;font-size:13px}th,td{border:1px solid #cbd5e1;padding:6px 10px;text-align:left}th{background:#f1f5f9}</style></head><body><h1>${escapeHtml(cutoverTitle)}</h1><p>割接前基线：${escapeHtml(preAt || '—')} ｜ 割接后验收：${escapeHtml(postAt || '—')}</p><table><thead><tr><th>设备</th><th>IP</th><th>命令</th><th>新增</th><th>删除</th><th>修改</th><th>状态</th></tr></thead><tbody>${rowsHtml}</tbody></table>${diffDetails || '<p>所有巡检命令输出在割接前后完全一致。</p>'}</body></html>`;
    downloadBlob(`${cutoverTitle}.html`, html, 'text/html;charset=utf-8');
    toast('已导出 HTML 割接验收报告');
  };

  const exportBatchCsv = () => {
    const list = Object.values(batchResults);
    if (list.length === 0) {
      toast('暂无批量执行结果');
      return;
    }
    const esc = (s: string) => `"${s.replace(/"/g, '""')}"`;
    const rows = ['设备名,IP,协议,状态,耗时ms,命令,回显摘要/错误'];
    for (const h of list) {
      if (h.commands.length === 0) {
        rows.push([h.name, h.host, h.protocol, h.ok ? 'OK' : 'FAIL', String(h.durationMs), '', h.error ?? ''].map(esc).join(','));
      } else {
        for (const c of h.commands) {
          rows.push([h.name, h.host, h.protocol, c.ok ? 'OK' : 'FAIL', String(c.durationMs), c.command, c.error ?? c.output.slice(0, 500)].map(esc).join(','));
        }
      }
    }
    downloadBlob(`netpulse-batch-${new Date().toISOString().slice(0, 10)}.csv`, `\uFEFF${rows.join('\n')}`, 'text/csv;charset=utf-8');
    toast('已导出 CSV 巡检汇总表');
  };

  if (!native) {
    return (
      <div className="stack">
        <PageHeader
          title="割接巡检单与多设备批量运维"
          subtitle="SSH / Telnet 并发巡检、割接前后基线自动红绿 Diff 与一键验收报告"
          back
        />
        <Banner tone="warn">
          多设备并发 SSH / Telnet 批量执行与割接巡检单需要在 NetPulse 桌面端或移动端客户端运行。
        </Banner>
      </div>
    );
  }

  return (
    <div className="stack" style={{ gap: 14 }}>
      <PageHeader
        title="割接巡检单与多设备批量运维"
        subtitle="支持多厂商自动关分页、SSH 跳板机并发采集、割接前后红绿逐项 Diff 与一键导出验收报告"
        back
        badge={
          runningPhase ? (
            <Pill tone="ok">并发执行中 · {runningIds.size} 台</Pill>
          ) : (
            <Pill tone="violet">已选 {selectedHosts.length} 台设备</Pill>
          )
        }
        actions={
          <div className="seg">
            <button
              type="button"
              className={`seg-btn${workMode === 'cutover' ? ' active' : ''}`}
              onClick={() => setWorkMode('cutover')}
            >
              <ClipboardCheck size={13} /> 割接巡检单 (前/后 Diff)
            </button>
            <button
              type="button"
              className={`seg-btn${workMode === 'batch' ? ' active' : ''}`}
              onClick={() => setWorkMode('batch')}
            >
              <Layers size={13} /> 多设备批量巡检 / 命令下发
            </button>
          </div>
        }
      />

      {/* Row 1: Device Roster + Credentials */}
      <div className="grid-2" style={{ gap: 12, alignItems: 'start' }}>
        {/* Left: Target Devices */}
        <div className="card" style={{ padding: 14 }}>
          <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 10 }}>
            <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 13.5 }}>
              <Server size={14} style={{ color: 'var(--accent)' }} />
              <span>目标设备清单 ({selectedHosts.length}/{hosts.length})</span>
            </div>
            <div className="row-wrap" style={{ gap: 6 }}>
              <button type="button" className="btn btn-sm" onClick={reloadFromAssets}>
                导入资产台账
              </button>
              <button type="button" className="btn btn-sm" onClick={() => setShowPasteBox((v) => !v)}>
                <Plus size={13} /> 批量粘贴 IP
              </button>
              {hosts.length > 0 && (
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() =>
                    setHosts((prev) => {
                      const allSel = prev.every((h) => h.selected);
                      return prev.map((h) => ({ ...h, selected: !allSel }));
                    })
                  }
                >
                  全选/反选
                </button>
              )}
            </div>
          </div>

          {showPasteBox && (
            <div className="stack" style={{ gap: 6, marginBottom: 10, padding: 10, background: 'var(--surface-2)', borderRadius: 8 }}>
              <textarea
                className="textarea mono"
                rows={4}
                value={pasteText}
                onChange={(e) => setPasteText(e.target.value)}
                placeholder={'每行一台设备，支持多种格式：\n10.10.0.1\nCORE-SW01 10.10.0.2 ssh huawei\nACCESS-03 10.10.0.3:23 telnet h3c'}
              />
              <div className="row" style={{ justifyContent: 'flex-end', gap: 6 }}>
                <button type="button" className="btn btn-sm" onClick={() => setShowPasteBox(false)}>
                  取消
                </button>
                <button type="button" className="btn btn-primary btn-sm" onClick={addPastedHosts}>
                  确认添加
                </button>
              </div>
            </div>
          )}

          {hosts.length === 0 ? (
            <div style={{ padding: 20, textAlign: 'center', fontSize: 12.5, color: 'var(--muted)' }}>
              暂无目标设备，点击上方「导入资产台账」或「批量粘贴 IP」添加。
            </div>
          ) : (
            <div style={{ maxHeight: 220, overflowY: 'auto' }}>
              <table className="np-table" style={{ margin: 0, fontSize: 12 }}>
                <thead>
                  <tr>
                    <th style={{ width: 30 }}></th>
                    <th>设备名 / IP</th>
                    <th style={{ width: 88 }}>协议</th>
                    <th style={{ width: 92 }}>厂商</th>
                    <th style={{ width: 34 }}></th>
                  </tr>
                </thead>
                <tbody>
                  {hosts.map((h) => (
                    <tr key={h.id}>
                      <td>
                        <input
                          type="checkbox"
                          checked={h.selected}
                          onChange={(e) =>
                            setHosts((prev) =>
                              prev.map((x) => (x.id === h.id ? { ...x, selected: e.target.checked } : x)),
                            )
                          }
                        />
                      </td>
                      <td>
                        <div style={{ fontWeight: 600 }}>{h.name}</div>
                        <div className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>
                          {h.host}:{h.port}
                        </div>
                      </td>
                      <td>
                        <select
                          className="select"
                          style={{ height: 26, fontSize: 11.5, padding: '0 6px' }}
                          value={h.protocol}
                          onChange={(e) => {
                            const proto = e.target.value as 'ssh' | 'telnet';
                            setHosts((prev) =>
                              prev.map((x) =>
                                x.id === h.id
                                  ? { ...x, protocol: proto, port: proto === 'telnet' ? 23 : 22 }
                                  : x,
                              ),
                            );
                          }}
                        >
                          <option value="ssh">SSH</option>
                          <option value="telnet">Telnet</option>
                        </select>
                      </td>
                      <td>
                        <select
                          className="select"
                          style={{ height: 26, fontSize: 11.5, padding: '0 6px' }}
                          value={h.vendor}
                          onChange={(e) =>
                            setHosts((prev) =>
                              prev.map((x) => (x.id === h.id ? { ...x, vendor: e.target.value } : x)),
                            )
                          }
                        >
                          <option value="huawei">华为</option>
                          <option value="h3c">华三</option>
                          <option value="cisco">思科</option>
                          <option value="ruijie">锐捷</option>
                          <option value="juniper">Juniper</option>
                          <option value="linux">Linux</option>
                        </select>
                      </td>
                      <td>
                        <button
                          type="button"
                          onClick={() => setHosts((prev) => prev.filter((x) => x.id !== h.id))}
                          style={{ border: 0, background: 'transparent', color: 'var(--muted)', cursor: 'pointer' }}
                          aria-label="移除设备"
                        >
                          <Trash2 size={13} />
                        </button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>

        {/* Right: Auth & Execution Parameters */}
        <div className="card" style={{ padding: 14 }}>
          <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 10 }}>
            <span style={{ fontWeight: 700, fontSize: 13.5 }}>统一认证与并发设置（凭证仅内存使用，绝不落盘）</span>
            <button type="button" className="btn btn-sm" onClick={() => setShowAdvAuth((v) => !v)}>
              {showAdvAuth ? '收起跳板机/私钥' : '跳板机 / SSH 私钥'}
            </button>
          </div>

          <div className="stack" style={{ gap: 8 }}>
            {workMode === 'cutover' && (
              <input
                className="input"
                value={cutoverTitle}
                onChange={(e) => setCutoverTitle(e.target.value)}
                placeholder="本次割接任务名称（用于导出报告标题）"
              />
            )}
            <div className="row-wrap" style={{ gap: 8 }}>
              <input
                className="input mono"
                style={{ flex: '1 1 130px' }}
                value={username}
                onChange={(e) => setUsername(e.target.value)}
                placeholder="默认用户名"
              />
              <input
                className="input"
                type="password"
                style={{ flex: '1 1 150px' }}
                value={password}
                onChange={(e) => setPassword(e.target.value)}
                placeholder="默认密码（仅本次内存使用）"
              />
              <select
                className="select"
                style={{ width: 112 }}
                value={concurrency}
                onChange={(e) => setConcurrency(Number(e.target.value))}
                title="最大并发设备数"
              >
                {[1, 2, 4, 6, 8, 12].map((n) => (
                  <option key={n} value={n}>
                    并发 {n} 台
                  </option>
                ))}
              </select>
            </div>

            <label className="row" style={{ gap: 6, fontSize: 12.5, color: 'var(--muted)', cursor: 'pointer' }}>
              <input
                type="checkbox"
                checked={disablePaging}
                onChange={(e) => setDisablePaging(e.target.checked)}
              />
              自动下发对应厂商关分页指令（如 <code>screen-length 0 temporary</code> / <code>terminal length 0</code>）并自动翻页
            </label>

            {showAdvAuth && (
              <div className="stack" style={{ gap: 8, paddingTop: 6, borderTop: '1px solid var(--border)' }}>
                <div className="row-wrap" style={{ gap: 8 }}>
                  <input
                    className="input mono"
                    style={{ flex: '1 1 140px' }}
                    value={jumpHost}
                    onChange={(e) => setJumpHost(e.target.value)}
                    placeholder="SSH 跳板机 Host（可选）"
                  />
                  <input
                    className="input mono"
                    style={{ width: 68 }}
                    value={jumpPort}
                    onChange={(e) => setJumpPort(e.target.value)}
                    placeholder="22"
                  />
                  <input
                    className="input mono"
                    style={{ width: 100 }}
                    value={jumpUser}
                    onChange={(e) => setJumpUser(e.target.value)}
                    placeholder="跳板机用户"
                  />
                  <input
                    className="input"
                    type="password"
                    style={{ flex: '1 1 120px' }}
                    value={jumpPass}
                    onChange={(e) => setJumpPass(e.target.value)}
                    placeholder="跳板机密码"
                  />
                </div>
                <textarea
                  className="textarea mono"
                  rows={2}
                  value={privateKeyPem}
                  onChange={(e) => setPrivateKeyPem(e.target.value)}
                  placeholder="可选：SSH 私钥 PEM / OpenSSH / PPK 内容（留空则使用密码）"
                />
              </div>
            )}
          </div>
        </div>
      </div>

      {/* Row 2: Command List + Action Bar */}
      <div className="card" style={{ padding: 14 }}>
        <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 8 }}>
          <div className="row-wrap" style={{ gap: 6 }}>
            <span style={{ fontWeight: 700, fontSize: 13.5 }}>巡检 / 执行命令清单（每行一条）</span>
            {Object.entries(VENDOR_TEMPLATES).map(([k, tpl]) => (
              <button
                key={k}
                type="button"
                className={`chip${templateVendor === k ? ' active' : ''}`}
                onClick={() => {
                  setTemplateVendor(k);
                  setCommandsText(tpl.commands.join('\n'));
                }}
              >
                {tpl.label}
              </button>
            ))}
          </div>
        </div>

        <textarea
          className="textarea mono"
          rows={5}
          value={commandsText}
          onChange={(e) => setCommandsText(e.target.value)}
          placeholder="每行输入一条只读巡检或批量执行命令..."
        />

        <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginTop: 10 }}>
          <div style={{ fontSize: 12, color: 'var(--muted)' }}>
            共 {parsedCommands.length} 条命令 × {selectedHosts.length} 台设备
            {workMode === 'cutover' && preAt ? ` · 割接前基线：${preAt}` : ''}
            {workMode === 'cutover' && postAt ? ` · 割接后验收：${postAt}` : ''}
          </div>
          <div className="row-wrap" style={{ gap: 8 }}>
            {runningPhase ? (
              <button
                type="button"
                className="btn btn-danger btn-sm"
                onClick={() => void nativeBridge.batchCancel()}
              >
                <Square size={13} /> 中止任务
              </button>
            ) : workMode === 'cutover' ? (
              <>
                <button
                  type="button"
                  className="btn btn-primary btn-sm"
                  onClick={() => void executePhase('pre')}
                >
                  <Play size={13} /> ① 采集割接前基线
                </button>
                <button
                  type="button"
                  className="btn btn-primary btn-sm"
                  onClick={() => void executePhase('post')}
                  disabled={Object.keys(preResults).length === 0}
                >
                  <Play size={13} /> ② 采集割接后状态
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={exportCutoverMarkdown}
                  disabled={diffItems.length === 0}
                >
                  <Download size={13} /> 导出 Markdown 报告
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={exportCutoverHtml}
                  disabled={diffItems.length === 0}
                >
                  <Download size={13} /> 导出 HTML 验收单
                </button>
              </>
            ) : (
              <>
                <button
                  type="button"
                  className="btn btn-primary btn-sm"
                  onClick={() => void executePhase('batch')}
                >
                  <Play size={13} /> 并发执行全部设备
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={exportBatchCsv}
                  disabled={Object.keys(batchResults).length === 0}
                >
                  <Download size={13} /> 导出 CSV 汇总
                </button>
              </>
            )}
          </div>
        </div>
      </div>

      {error && <Banner tone="err">{error}</Banner>}

      {/* Results Area: Cutover Diff vs Batch Outputs */}
      {workMode === 'cutover' ? (
        diffItems.length > 0 && (
          <div className="grid-2" style={{ gap: 12, alignItems: 'start' }}>
            {/* Left: Per-Host Per-Command Diff Matrix */}
            <div className="card" style={{ padding: 12 }}>
              <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 8 }}>
                <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 13.5 }}>
                  <FileDiff size={14} style={{ color: 'var(--accent)' }} />
                  <span>③ 割接前后巡检比对清单</span>
                </div>
                <label className="row" style={{ gap: 5, fontSize: 12, color: 'var(--muted)', cursor: 'pointer' }}>
                  <input
                    type="checkbox"
                    checked={onlyShowDiff}
                    onChange={(e) => setOnlyShowDiff(e.target.checked)}
                  />
                  仅看有差异项 ({diffItems.filter((d) => d.changedCount > 0).length})
                </label>
              </div>
              <div style={{ maxHeight: 380, overflowY: 'auto' }}>
                <table className="np-table" style={{ margin: 0, fontSize: 12 }}>
                  <thead>
                    <tr>
                      <th>设备</th>
                      <th>命令</th>
                      <th style={{ width: 92 }}>前后对比</th>
                    </tr>
                  </thead>
                  <tbody>
                    {diffItems
                      .filter((d) => (!onlyShowDiff ? true : d.changedCount > 0))
                      .map((item) => {
                        const key = `${item.hostId}||${item.command}`;
                        const active =
                          activeDiffItem &&
                          `${activeDiffItem.hostId}||${activeDiffItem.command}` === key;
                        return (
                          <tr
                            key={key}
                            onClick={() => setSelectedDiffKey(key)}
                            style={{
                              cursor: 'pointer',
                              background: active
                                ? 'color-mix(in srgb, var(--accent) 14%, transparent)'
                                : undefined,
                            }}
                          >
                            <td>
                              <div style={{ fontWeight: 600 }}>{item.hostName}</div>
                              <div className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>
                                {item.hostIp}
                              </div>
                            </td>
                            <td className="mono">{item.command}</td>
                            <td>
                              {item.changedCount === 0 ? (
                                <Pill tone="ok" sq>
                                  一致
                                </Pill>
                              ) : (
                                <Pill tone="warn" sq mono>
                                  +{item.diff.added} -{item.diff.removed} ~{item.diff.modified}
                                </Pill>
                              )}
                            </td>
                          </tr>
                        );
                      })}
                  </tbody>
                </table>
              </div>
            </div>

            {/* Right: Line-by-line Red/Green Diff Detail */}
            <div className="card" style={{ padding: 12 }}>
              <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 8 }}>
                <div>
                  <div style={{ fontWeight: 700, fontSize: 13.5 }}>
                    {activeDiffItem
                      ? `${activeDiffItem.hostName} · ${activeDiffItem.command}`
                      : '割接差异明细'}
                  </div>
                  {activeDiffItem && (
                    <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                      新增 {activeDiffItem.diff.added} 行 · 删除 {activeDiffItem.diff.removed} 行 · 修改{' '}
                      {activeDiffItem.diff.modified} 行 · 一致 {activeDiffItem.diff.unchanged} 行
                    </div>
                  )}
                </div>
                {activeDiffItem && (
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => {
                      const txt = activeDiffItem.diff.rows
                        .map((r) =>
                          r.kind === 'added'
                            ? `+ ${r.rightText ?? ''}`
                            : r.kind === 'removed'
                              ? `- ${r.leftText ?? ''}`
                              : r.kind === 'modified'
                                ? `- ${r.leftText ?? ''}\n+ ${r.rightText ?? ''}`
                                : `  ${r.leftText ?? ''}`,
                        )
                        .join('\n');
                      void copyText(txt);
                      toast('已复制本项 Diff 内容');
                    }}
                  >
                    <Copy size={12} /> 复制 Diff
                  </button>
                )}
              </div>

              {activeDiffItem && (
                <div
                  className="mono"
                  style={{
                    maxHeight: 380,
                    overflowY: 'auto',
                    background: 'var(--surface-2)',
                    borderRadius: 8,
                    padding: 8,
                    fontSize: 11.8,
                    lineHeight: 1.55,
                  }}
                >
                  {activeDiffItem.diff.rows.length === 0 ? (
                    <div style={{ color: 'var(--muted)', padding: 12 }}>两侧输出均为空。</div>
                  ) : (
                    activeDiffItem.diff.rows.map((r, i) => {
                      if (r.kind === 'equal') {
                        return (
                          <div key={i} style={{ color: 'var(--muted)', whiteSpace: 'pre-wrap' }}>
                            {'  '}
                            {r.leftText}
                          </div>
                        );
                      }
                      if (r.kind === 'removed') {
                        return (
                          <div
                            key={i}
                            style={{
                              background: 'color-mix(in srgb, var(--err) 14%, transparent)',
                              color: 'var(--err)',
                              whiteSpace: 'pre-wrap',
                            }}
                          >
                            - {r.leftText}
                          </div>
                        );
                      }
                      if (r.kind === 'added') {
                        return (
                          <div
                            key={i}
                            style={{
                              background: 'color-mix(in srgb, var(--ok) 14%, transparent)',
                              color: 'var(--ok)',
                              whiteSpace: 'pre-wrap',
                            }}
                          >
                            + {r.rightText}
                          </div>
                        );
                      }
                      return (
                        <div key={i}>
                          <div
                            style={{
                              background: 'color-mix(in srgb, var(--err) 14%, transparent)',
                              color: 'var(--err)',
                              whiteSpace: 'pre-wrap',
                            }}
                          >
                            - {r.leftText}
                          </div>
                          <div
                            style={{
                              background: 'color-mix(in srgb, var(--ok) 14%, transparent)',
                              color: 'var(--ok)',
                              whiteSpace: 'pre-wrap',
                            }}
                          >
                            + {r.rightText}
                          </div>
                        </div>
                      );
                    })
                  )}
                </div>
              )}
            </div>
          </div>
        )
      ) : (
        Object.keys(batchResults).length > 0 && (
          <div className="stack" style={{ gap: 10 }}>
            <div className="card" style={{ padding: 10 }}>
              <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8 }}>
                <div style={{ position: 'relative', flex: '1 1 280px' }}>
                  <Search size={14} style={{ position: 'absolute', left: 10, top: 10, color: 'var(--muted)' }} />
                  <input
                    className="input"
                    style={{ width: '100%', paddingLeft: 32 }}
                    value={batchSearch}
                    onChange={(e) => setBatchSearch(e.target.value)}
                    placeholder="跨全设备回显关键词搜索（如：DOWN、Error、Established、10.0.）..."
                  />
                </div>
                <Pill tone="ok">
                  成功 {Object.values(batchResults).filter((r) => r.ok).length} / {Object.keys(batchResults).length}
                </Pill>
              </div>
            </div>

            {Object.values(batchResults).map((hr) => {
              const kw = batchSearch.trim().toLowerCase();
              const matchedCmds = kw
                ? hr.commands.filter(
                    (c) =>
                      c.command.toLowerCase().includes(kw) ||
                      c.output.toLowerCase().includes(kw) ||
                      (c.error?.toLowerCase().includes(kw) ?? false),
                  )
                : hr.commands;
              if (kw && matchedCmds.length === 0 && !(hr.error?.toLowerCase().includes(kw) ?? false)) {
                return null;
              }
              return (
                <div key={hr.targetId} className="card" style={{ padding: 12 }}>
                  <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 8 }}>
                    <div className="row" style={{ gap: 8 }}>
                      {hr.ok ? (
                        <CheckCircle2 size={15} style={{ color: 'var(--ok)' }} />
                      ) : (
                        <AlertTriangle size={15} style={{ color: 'var(--err)' }} />
                      )}
                      <span style={{ fontWeight: 700 }}>{hr.name}</span>
                      <span className="mono" style={{ fontSize: 12, color: 'var(--muted)' }}>
                        {hr.protocol}://{hr.host}:{hr.port} ({hr.vendor})
                      </span>
                    </div>
                    <Pill tone={hr.ok ? 'ok' : 'err'} mono>
                      {hr.ok ? `${hr.durationMs} ms` : hr.error ?? '执行失败'}
                    </Pill>
                  </div>
                  <div className="stack" style={{ gap: 8 }}>
                    {matchedCmds.map((c, idx) => (
                      <div key={idx}>
                        <div className="row" style={{ justifyContent: 'space-between', fontSize: 12, marginBottom: 4 }}>
                          <code style={{ fontWeight: 700 }}>$ {c.command}</code>
                          <span style={{ color: 'var(--muted)' }}>{c.durationMs} ms</span>
                        </div>
                        <pre
                          className="mono"
                          style={{
                            margin: 0,
                            padding: 8,
                            borderRadius: 6,
                            background: 'var(--surface-2)',
                            maxHeight: 220,
                            overflowY: 'auto',
                            fontSize: 11.8,
                            whiteSpace: 'pre-wrap',
                          }}
                        >
                          {c.error ? `错误：${c.error}` : c.output || '(无回显)'}
                        </pre>
                      </div>
                    ))}
                  </div>
                </div>
              );
            })}
          </div>
        )
      )}

      {/* Dangerous Command Confirmation Modal */}
      {pendingDangerRun && (
        <div
          style={{
            position: 'fixed',
            inset: 0,
            background: 'rgba(15, 23, 42, 0.55)',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            zIndex: 1000,
            padding: 16,
          }}
          onClick={() => setPendingDangerRun(null)}
        >
          <div className="card" onClick={(e) => e.stopPropagation()} style={{ maxWidth: 500, width: '100%' }}>
            <div className="row" style={{ gap: 8, color: 'var(--err)', fontWeight: 700, fontSize: 15, marginBottom: 8 }}>
              <ShieldAlert size={18} />
              <span>检测到高危变更/重启命令，请二次确认</span>
            </div>
            <div style={{ fontSize: 13, color: 'var(--muted)', marginBottom: 10 }}>
              即将向 <strong>{selectedHosts.length} 台设备</strong>并发下发包含潜在风险的命令，请仔细核对：
            </div>
            <pre
              className="mono"
              style={{
                padding: 10,
                borderRadius: 8,
                background: 'color-mix(in srgb, var(--err) 10%, transparent)',
                color: 'var(--err)',
                fontSize: 12,
                whiteSpace: 'pre-wrap',
                marginBottom: 12,
              }}
            >
              {pendingDangerRun.hits.join('\n')}
            </pre>
            <div className="row" style={{ justifyContent: 'flex-end', gap: 8 }}>
              <button type="button" className="btn btn-sm" onClick={() => setPendingDangerRun(null)}>
                <X size={13} /> 取消执行
              </button>
              <button
                type="button"
                className="btn btn-danger btn-sm"
                onClick={() => {
                  const phase = pendingDangerRun.phase;
                  setPendingDangerRun(null);
                  void executePhase(phase, true);
                }}
              >
                确认风险并继续执行
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
};

import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  Copy,
  Download,
  Eye,
  EyeOff,
  KeyRound,
  Lock,
  Plus,
  RefreshCw,
  ShieldCheck,
  Terminal,
  Trash2,
  Unlock,
  Upload,
} from 'lucide-react';
import {
  isTauriNative,
  nativeBridge,
  type VaultEntry,
  type VaultEntrySummary,
  type VaultStatus,
} from '../services/nativeBridge';
import { copyText } from '../utils/format';
import { stageVaultTerminalConnect } from '../utils/vaultMemoryHandoff';
import { Banner, Pill } from './ui';
import { useApp } from '../context/AppContext';

const KIND_OPTIONS = [
  { id: 'ssh', label: 'SSH 设备' },
  { id: 'telnet', label: 'Telnet 设备' },
  { id: 'snmpv3', label: 'SNMPv3 USM' },
  { id: 'webhook', label: 'Webhook 密钥' },
  { id: 'api', label: 'API Token' },
  { id: 'generic', label: '通用凭据' },
] as const;

export const VaultPanel: React.FC = () => {
  const { toast, navigate } = useApp();
  const native = isTauriNative();

  const [status, setStatus] = useState<VaultStatus | null>(null);
  const [entries, setEntries] = useState<VaultEntrySummary[]>([]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [search, setSearch] = useState('');

  // Unlock / Init form
  const [masterPwd, setMasterPwd] = useState('');
  const [confirmPwd, setConfirmPwd] = useState('');
  const [initLockMins, setInitLockMins] = useState(15);

  // Add / Edit entry form
  const [showForm, setShowForm] = useState(false);
  const [editId, setEditId] = useState('');
  const [fTitle, setFTitle] = useState('');
  const [fKind, setFKind] = useState('ssh');
  const [fHost, setFHost] = useState('');
  const [fPort, setFPort] = useState('22');
  const [fUser, setFUser] = useState('admin');
  const [fSecret, setFSecret] = useState('');
  const [fSecondary, setFSecondary] = useState('');
  const [fPem, setFPem] = useState('');
  const [fNotes, setFNotes] = useState('');

  // Revealed secret map (RAM only, cleared on lock)
  const [revealed, setRevealed] = useState<Record<string, VaultEntry>>({});

  // Rotate password & encrypted import/export panels
  const [showRotate, setShowRotate] = useState(false);
  const [oldPwd, setOldPwd] = useState('');
  const [newPwd, setNewPwd] = useState('');
  const [newPwd2, setNewPwd2] = useState('');

  const [showImport, setShowImport] = useState(false);
  const [importJson, setImportJson] = useState('');
  const [importPwd, setImportPwd] = useState('');
  const [importMerge, setImportMerge] = useState(true);
  const importFileRef = useRef<HTMLInputElement | null>(null);

  const refresh = useCallback(async () => {
    if (!native) return;
    try {
      const st = await nativeBridge.vaultStatus();
      setStatus(st);
      if (st.unlocked) {
        const list = await nativeBridge.vaultListEntries();
        setEntries(list);
      } else {
        setEntries([]);
        setRevealed({});
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  }, [native]);

  useEffect(() => {
    void refresh();
  }, [refresh]);

  const handleInitOrUnlock = async () => {
    if (!masterPwd) {
      setError('请输入主密码');
      return;
    }
    if (!status?.initialized && masterPwd !== confirmPwd) {
      setError('两次输入的主密码不一致');
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const st = status?.initialized
        ? await nativeBridge.vaultUnlock(masterPwd)
        : await nativeBridge.vaultInit(masterPwd, initLockMins);
      setStatus(st);
      setMasterPwd('');
      setConfirmPwd('');
      const list = await nativeBridge.vaultListEntries();
      setEntries(list);
      toast(status?.initialized ? '凭据保险箱已解锁' : '已创建本地 Argon2id + AES-256-GCM 加密凭据保险箱');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const handleLock = async () => {
    const st = await nativeBridge.vaultLock();
    setStatus(st);
    setEntries([]);
    setRevealed({});
    setShowForm(false);
    setShowRotate(false);
    toast('凭据保险箱已立即锁定并清空内存密钥');
  };

  const handleAutoLockChange = async (mins: number) => {
    try {
      const st = await nativeBridge.vaultSetAutoLock(mins);
      setStatus(st);
      toast(mins === 0 ? '已关闭空闲自动锁库' : `空闲 ${mins} 分钟后将自动锁库`);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const resetForm = () => {
    setEditId('');
    setFTitle('');
    setFKind('ssh');
    setFHost('');
    setFPort('22');
    setFUser('admin');
    setFSecret('');
    setFSecondary('');
    setFPem('');
    setFNotes('');
  };

  const handleSaveEntry = async () => {
    if (!fTitle.trim()) {
      setError('请填写凭据名称');
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const portNum = Number.parseInt(fPort, 10);
      await nativeBridge.vaultUpsertEntry({
        id: editId,
        title: fTitle.trim(),
        kind: fKind,
        host: fHost.trim(),
        port: Number.isInteger(portNum) && portNum > 0 && portNum <= 65535 ? portNum : null,
        username: fUser.trim(),
        secret: fSecret,
        secondarySecret: fSecondary.trim() ? fSecondary : null,
        privateKeyPem: fPem.trim() ? fPem : null,
        tags: [],
        notes: fNotes.trim(),
        updatedAt: new Date().toISOString().slice(0, 19).replace('T', ' '),
      });
      resetForm();
      setShowForm(false);
      await refresh();
      toast('已加密写入本地凭据保险箱');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const handleEditEntry = async (id: string) => {
    try {
      const full = await nativeBridge.vaultGetEntry(id);
      setEditId(full.id);
      setFTitle(full.title);
      setFKind(full.kind);
      setFHost(full.host);
      setFPort(full.port ? String(full.port) : '');
      setFUser(full.username);
      setFSecret(full.secret);
      setFSecondary(full.secondarySecret ?? '');
      setFPem(full.privateKeyPem ?? '');
      setFNotes(full.notes);
      setShowForm(true);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const handleToggleReveal = async (id: string) => {
    if (revealed[id]) {
      setRevealed((prev) => {
        const next = { ...prev };
        delete next[id];
        return next;
      });
      return;
    }
    try {
      const full = await nativeBridge.vaultGetEntry(id);
      setRevealed((prev) => ({ ...prev, [id]: full }));
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const handleCopySecret = async (id: string) => {
    try {
      const full = revealed[id] ?? (await nativeBridge.vaultGetEntry(id));
      if (!full.secret) {
        toast('该条目未保存主口令');
        return;
      }
      await copyText(full.secret);
      toast(`已复制「${full.title}」口令`);
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  const handleOpenInTerminal = async (id: string) => {
    try {
      const full = revealed[id] ?? (await nativeBridge.vaultGetEntry(id));
      const proto = full.kind === 'telnet' ? 'telnet' : 'ssh';
      stageVaultTerminalConnect({
        title: full.title,
        protocol: proto,
        host: full.host,
        port: full.port || (proto === 'telnet' ? 23 : 22),
        username: full.username || 'admin',
        secret: full.secret,
        privateKeyPem: full.privateKeyPem || undefined,
      });
      navigate('/tools/terminal');
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  const handleDeleteEntry = async (id: string, title: string) => {
    setBusy(true);
    try {
      await nativeBridge.vaultDeleteEntry(id);
      await refresh();
      toast(`已从保险箱移除「${title}」`);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const handleRotatePassword = async () => {
    if (!oldPwd || !newPwd) {
      setError('请填写原主密码与新主密码');
      return;
    }
    if (newPwd !== newPwd2) {
      setError('两次输入的新主密码不一致');
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const st = await nativeBridge.vaultChangePassword(oldPwd, newPwd);
      setStatus(st);
      setOldPwd('');
      setNewPwd('');
      setNewPwd2('');
      setShowRotate(false);
      toast('主密码修改成功，已使用新随机盐重新加密全部凭据');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const handleExportEncrypted = async () => {
    try {
      const json = await nativeBridge.vaultExportEncrypted();
      const blob = new Blob([json], { type: 'application/json;charset=utf-8' });
      const url = URL.createObjectURL(blob);
      const a = document.createElement('a');
      a.href = url;
      a.download = `netpulse-vault-${new Date().toISOString().slice(0, 10)}.npv`;
      a.click();
      window.setTimeout(() => URL.revokeObjectURL(url), 1000);
      toast('已导出端到端加密的 .npv 凭据包（无主密码不可解密）');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const handleImportEncrypted = async () => {
    if (!importJson.trim() || !importPwd) {
      setError('请粘贴/选择加密 .npv 内容并输入该备份包对应的主密码');
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const st = await nativeBridge.vaultImportEncrypted(importJson, importPwd, importMerge);
      setStatus(st);
      setImportJson('');
      setImportPwd('');
      setShowImport(false);
      await refresh();
      toast(`已解密并${importMerge ? '合并' : '覆盖'}导入凭据（当前共 ${st.entryCount} 条）`);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const filtered = useMemo(() => {
    const q = search.trim().toLowerCase();
    if (!q) return entries;
    return entries.filter(
      (e) =>
        e.title.toLowerCase().includes(q) ||
        e.host.toLowerCase().includes(q) ||
        e.username.toLowerCase().includes(q) ||
        e.kind.toLowerCase().includes(q) ||
        e.notes.toLowerCase().includes(q),
    );
  }, [entries, search]);

  if (!native) {
    return (
      <Banner tone="warn">
        本地 Argon2id + AES-256-GCM 加密凭据保险箱仅在 NetPulse 原生客户端提供，确保密钥派生与加密落盘完全在本地 Rust 进程内完成。
      </Banner>
    );
  }

  return (
    <div className="stack">
      <div className="card">
        <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 10 }}>
          <div className="row-wrap" style={{ gap: 8 }}>
            <KeyRound size={16} style={{ color: 'var(--accent)' }} />
            <strong style={{ fontSize: 14 }}>本地加密凭据保险箱（Argon2id + AES-256-GCM）</strong>
            <Pill tone={status?.unlocked ? 'ok' : 'neutral'} sq>
              {status?.unlocked ? `已解锁 · ${status.entryCount} 条` : status?.initialized ? '已锁定' : '未初始化'}
            </Pill>
          </div>

          <div className="row-wrap" style={{ gap: 6 }}>
            {status?.unlocked && (
              <>
                <select
                  className="select select-sm"
                  value={status.autoLockMins}
                  onChange={(e) => void handleAutoLockChange(Number(e.target.value))}
                  title="空闲自动锁库时间"
                >
                  <option value={5}>空闲 5 分钟锁库</option>
                  <option value={15}>空闲 15 分钟锁库</option>
                  <option value={30}>空闲 30 分钟锁库</option>
                  <option value={60}>空闲 60 分钟锁库</option>
                  <option value={0}>永不自动锁库</option>
                </select>
                <button
                  type="button"
                  className="btn btn-sm btn-primary"
                  onClick={() => {
                    resetForm();
                    setShowForm((v) => !v);
                  }}
                >
                  <Plus size={13} /> 新增凭据
                </button>
                <button type="button" className="btn btn-sm" onClick={() => setShowRotate((v) => !v)}>
                  <ShieldCheck size={13} /> 修改主密码
                </button>
                <button type="button" className="btn btn-sm" onClick={() => void handleExportEncrypted()}>
                  <Download size={13} /> 导出加密包
                </button>
                <button type="button" className="btn btn-sm" onClick={() => setShowImport((v) => !v)}>
                  <Upload size={13} /> 导入合并
                </button>
                <button type="button" className="btn btn-sm btn-danger" onClick={() => void handleLock()}>
                  <Lock size={13} /> 立即锁库
                </button>
              </>
            )}
            {!status?.unlocked && (
              <button type="button" className="btn btn-sm" onClick={() => setShowImport((v) => !v)}>
                <Upload size={13} /> 导入 .npv 备份
              </button>
            )}
          </div>
        </div>

        {status?.vaultPath && (
          <div style={{ fontSize: 11.5, color: 'var(--muted)', marginTop: 6 }}>
            加密存储路径：<span className="mono">{status.vaultPath}</span>（所有口令与私钥仅以密文落盘，解锁后仅驻留当前会话内存）
          </div>
        )}
      </div>

      {error && <Banner tone="err">{error}</Banner>}

      {/* Lock / Init View */}
      {!status?.unlocked && (
        <div className="card" style={{ maxWidth: 520 }}>
          <strong style={{ fontSize: 14, display: 'block', marginBottom: 8 }}>
            {status?.initialized ? '输入主密码解锁保险箱' : '首次创建本地加密凭据保险箱'}
          </strong>
          <div className="stack" style={{ gap: 10 }}>
            <div>
              <label className="label">主密码（至少 6 位，遗忘无法找回）</label>
              <input
                type="password"
                className="input"
                value={masterPwd}
                onChange={(e) => setMasterPwd(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === 'Enter') void handleInitOrUnlock();
                }}
                placeholder="输入主密码"
              />
            </div>
            {!status?.initialized && (
              <>
                <div>
                  <label className="label">确认主密码</label>
                  <input
                    type="password"
                    className="input"
                    value={confirmPwd}
                    onChange={(e) => setConfirmPwd(e.target.value)}
                    placeholder="再次输入主密码"
                  />
                </div>
                <div>
                  <label className="label">空闲自动锁库超时</label>
                  <select className="select" value={initLockMins} onChange={(e) => setInitLockMins(Number(e.target.value))}>
                    <option value={5}>5 分钟</option>
                    <option value={15}>15 分钟（推荐）</option>
                    <option value={30}>30 分钟</option>
                    <option value={60}>60 分钟</option>
                    <option value={0}>不自动锁定</option>
                  </select>
                </div>
              </>
            )}
            <div className="row" style={{ gap: 8 }}>
              <button
                type="button"
                className="btn btn-cta"
                disabled={busy}
                onClick={() => void handleInitOrUnlock()}
              >
                {busy ? <RefreshCw size={14} className="spin" /> : <Unlock size={14} />}
                {status?.initialized ? '解锁保险箱' : '创建并解锁'}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Rotate Master Password Panel */}
      {status?.unlocked && showRotate && (
        <div className="card">
          <strong style={{ fontSize: 13.5, display: 'block', marginBottom: 8 }}>无损修改主密码（生成新随机盐并原子重加密）</strong>
          <div className="row-wrap" style={{ gap: 8 }}>
            <input type="password" className="input" style={{ flex: '1 1 180px' }} value={oldPwd} onChange={(e) => setOldPwd(e.target.value)} placeholder="原主密码" />
            <input type="password" className="input" style={{ flex: '1 1 180px' }} value={newPwd} onChange={(e) => setNewPwd(e.target.value)} placeholder="新主密码（≥6位）" />
            <input type="password" className="input" style={{ flex: '1 1 180px' }} value={newPwd2} onChange={(e) => setNewPwd2(e.target.value)} placeholder="确认新主密码" />
            <button type="button" className="btn btn-primary btn-sm" disabled={busy} onClick={() => void handleRotatePassword()}>
              确认修改
            </button>
            <button type="button" className="btn btn-sm" onClick={() => setShowRotate(false)}>
              取消
            </button>
          </div>
        </div>
      )}

      {/* Encrypted Import Panel */}
      {showImport && (
        <div className="card">
          <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 8, gap: 8 }}>
            <strong style={{ fontSize: 13.5 }}>导入加密凭据包 (.npv)</strong>
            <div className="row" style={{ gap: 6 }}>
              <input
                ref={importFileRef}
                type="file"
                accept=".npv,.json"
                style={{ display: 'none' }}
                onChange={(e) => {
                  const f = e.target.files?.[0];
                  e.target.value = '';
                  if (!f) return;
                  const reader = new FileReader();
                  reader.onload = () => setImportJson(String(reader.result ?? ''));
                  reader.readAsText(f);
                }}
              />
              <button type="button" className="btn btn-sm" onClick={() => importFileRef.current?.click()}>
                选择 .npv 文件
              </button>
              <button type="button" className="btn btn-sm" onClick={() => setShowImport(false)}>
                关闭
              </button>
            </div>
          </div>
          <textarea
            className="textarea mono"
            style={{ minHeight: 80, marginBottom: 8 }}
            value={importJson}
            onChange={(e) => setImportJson(e.target.value)}
            placeholder="粘贴 .npv 加密 JSON 内容，或点击右上角选择 .npv 文件"
          />
          <div className="row-wrap" style={{ gap: 8 }}>
            <input
              type="password"
              className="input"
              style={{ flex: '1 1 220px' }}
              value={importPwd}
              onChange={(e) => setImportPwd(e.target.value)}
              placeholder="输入该 .npv 备份包对应的主密码"
            />
            {status?.unlocked && (
              <label className="row" style={{ fontSize: 12, cursor: 'pointer', gap: 4 }}>
                <input type="checkbox" checked={importMerge} onChange={(e) => setImportMerge(e.target.checked)} />
                合并到现有凭据（不勾选则覆盖）
              </label>
            )}
            <button type="button" className="btn btn-primary btn-sm" disabled={busy} onClick={() => void handleImportEncrypted()}>
              解密并导入
            </button>
          </div>
        </div>
      )}

      {/* Add / Edit Entry Form */}
      {status?.unlocked && showForm && (
        <div className="card">
          <strong style={{ fontSize: 13.5, display: 'block', marginBottom: 10 }}>
            {editId ? '编辑加密凭据' : '新增加密凭据'}
          </strong>
          <div className="grid-2" style={{ gap: 10 }}>
            <div>
              <label className="label">凭据名称</label>
              <input className="input" value={fTitle} onChange={(e) => setFTitle(e.target.value)} placeholder="如：核心交换机 DC1-SW01" />
            </div>
            <div>
              <label className="label">凭据类型</label>
              <select
                className="select"
                value={fKind}
                onChange={(e) => {
                  setFKind(e.target.value);
                  if (!editId) {
                    setFPort(e.target.value === 'telnet' ? '23' : e.target.value === 'snmpv3' ? '161' : '22');
                  }
                }}
              >
                {KIND_OPTIONS.map((k) => (
                  <option key={k.id} value={k.id}>{k.label}</option>
                ))}
              </select>
            </div>
            <div>
              <label className="label">主机 / 地址</label>
              <input className="input mono" value={fHost} onChange={(e) => setFHost(e.target.value)} placeholder="10.0.0.1 或 Webhook URL" />
            </div>
            <div>
              <label className="label">端口（可选）</label>
              <input className="input mono" value={fPort} onChange={(e) => setFPort(e.target.value.replace(/\D/g, '').slice(0, 5))} placeholder="22" />
            </div>
            <div>
              <label className="label">用户名 / USM User</label>
              <input className="input mono" value={fUser} onChange={(e) => setFUser(e.target.value)} placeholder="admin" />
            </div>
            <div>
              <label className="label">主口令 / 认证密码 / Token</label>
              <input type="password" className="input mono" value={fSecret} onChange={(e) => setFSecret(e.target.value)} placeholder="将经 AES-256-GCM 加密落盘" />
            </div>
            <div>
              <label className="label">次级口令（Enable / SNMP 加密密码 / 私钥口令，可选）</label>
              <input type="password" className="input mono" value={fSecondary} onChange={(e) => setFSecondary(e.target.value)} placeholder="选填" />
            </div>
            <div>
              <label className="label">备注</label>
              <input className="input" value={fNotes} onChange={(e) => setFNotes(e.target.value)} placeholder="机柜/业务归属说明" />
            </div>
          </div>
          {fKind === 'ssh' && (
            <div style={{ marginTop: 10 }}>
              <label className="label">SSH 私钥（OpenSSH / PEM / PPK，可选）</label>
              <textarea
                className="textarea mono"
                style={{ minHeight: 72 }}
                value={fPem}
                onChange={(e) => setFPem(e.target.value)}
                placeholder="-----BEGIN OPENSSH PRIVATE KEY-----"
              />
            </div>
          )}
          <div className="row" style={{ gap: 8, marginTop: 12 }}>
            <button type="button" className="btn btn-primary btn-sm" disabled={busy} onClick={() => void handleSaveEntry()}>
              加密保存
            </button>
            <button type="button" className="btn btn-sm" onClick={() => setShowForm(false)}>
              取消
            </button>
          </div>
        </div>
      )}

      {/* Unlocked Entries List */}
      {status?.unlocked && (
        <div className="card card-tight">
          <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '10px 14px', borderBottom: '1px solid var(--border)', gap: 8 }}>
            <strong style={{ fontSize: 13.5 }}>已存凭据（{filtered.length}）</strong>
            <input
              className="input"
              style={{ width: 240, height: 32, fontSize: 12.5 }}
              value={search}
              onChange={(e) => setSearch(e.target.value)}
              placeholder="搜索名称 / IP / 用户名 / 备注…"
            />
          </div>
          {filtered.length === 0 ? (
            <div className="empty-state">保险箱暂无匹配凭据，点击上方「新增凭据」录入 SSH / Telnet / SNMPv3 / Webhook 凭据。</div>
          ) : (
            <div className="table-wrap">
              <table className="np-table">
                <thead>
                  <tr>
                    <th>名称</th>
                    <th>类型</th>
                    <th>地址</th>
                    <th>账号 / 口令</th>
                    <th>操作</th>
                  </tr>
                </thead>
                <tbody>
                  {filtered.map((item) => {
                    const full = revealed[item.id];
                    return (
                      <tr key={item.id}>
                        <td>
                          <div style={{ fontWeight: 700 }}>{item.title}</div>
                          {item.notes && <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>{item.notes}</div>}
                        </td>
                        <td><Pill sq mono>{item.kind.toUpperCase()}</Pill></td>
                        <td className="mono">{item.host || '—'}{item.port ? `:${item.port}` : ''}</td>
                        <td className="mono" style={{ fontSize: 12 }}>
                          <div>{item.username || '—'}</div>
                          <div style={{ color: 'var(--muted)', fontSize: 11.5 }}>
                            {full ? full.secret || '（空）' : item.hasSecret ? '••••••••' : '无口令'}
                            {item.hasPrivateKey && ' · 含私钥'}
                          </div>
                        </td>
                        <td>
                          <div className="row-wrap" style={{ gap: 6 }}>
                            {(item.kind === 'ssh' || item.kind === 'telnet') && item.host && (
                              <button
                                type="button"
                                className="btn btn-sm btn-primary"
                                onClick={() => void handleOpenInTerminal(item.id)}
                                title="仅在内存中传入凭据并打开终端连接面板"
                              >
                                <Terminal size={12} /> 连终端
                              </button>
                            )}
                            <button type="button" className="btn btn-sm" onClick={() => void handleToggleReveal(item.id)}>
                              {full ? <EyeOff size={12} /> : <Eye size={12} />}
                              {full ? '隐藏' : '查看'}
                            </button>
                            <button type="button" className="btn btn-sm" onClick={() => void handleCopySecret(item.id)}>
                              <Copy size={12} /> 复制
                            </button>
                            <button type="button" className="btn btn-sm" onClick={() => void handleEditEntry(item.id)}>
                              编辑
                            </button>
                            <button
                              type="button"
                              className="btn btn-sm btn-danger"
                              onClick={() => void handleDeleteEntry(item.id, item.title)}
                            >
                              <Trash2 size={12} />
                            </button>
                          </div>
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}
    </div>
  );
};

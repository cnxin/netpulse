import React, { useCallback, useEffect, useRef, useState } from 'react';
import { Terminal as XTerm } from '@xterm/xterm';
import { FitAddon } from '@xterm/addon-fit';
import '@xterm/xterm/css/xterm.css';
import {
  Bookmark,
  ChevronLeft,
  Copy,
  FileCode2,
  Folder,
  FolderOpen,
  FolderPlus,
  HardDrive,
  KeyRound,
  Plus,
  RefreshCw,
  Save,
  Send,
  Terminal as TerminalIcon,
  Trash2,
  Usb,
  X,
} from 'lucide-react';
import {
  isTauriNative,
  nativeBridge,
  type SerialPortRow,
  type SftpFileEntry,
  type TermOpenRequest,
} from '../../services/nativeBridge';
import { Banner, PageHeader, Pill } from '../../components/ui';
import { copyText } from '../../utils/format';
import { useApp } from '../../context/AppContext';

type Proto = 'ssh' | 'telnet' | 'serial' | 'local';

interface SavedProfile {
  id: string;
  name: string;
  protocol: Proto;
  host?: string;
  port?: number;
  username?: string;
  serialPort?: string;
  baudRate?: number;
}

interface LiveTab {
  sessionId: string;
  protocol: Proto;
  title: string;
  sftpSupported: boolean;
  hostFingerprint: string | null;
  status: 'open' | 'closed';
  closedReason?: string;
}

const PROFILE_STORAGE_KEY = 'netpulse.terminal.profiles.v1';

const QUICK_SNIPPETS: Array<{ label: string; cmd: string }> = [
  { label: '华为不分页', cmd: 'screen-length 0 temporary\r' },
  { label: '思科不分页', cmd: 'terminal length 0\r' },
  { label: '华为查看配置', cmd: 'display current-configuration\r' },
  { label: '思科查看配置', cmd: 'show running-config\r' },
  { label: '华为接口摘要', cmd: 'display interface brief\r' },
  { label: '思科接口摘要', cmd: 'show ip interface brief\r' },
  { label: 'Ctrl+C', cmd: '\x03' },
];

const BAUD_PRESETS = [9600, 19200, 38400, 57600, 115200, 230400];

function loadProfiles(): SavedProfile[] {
  try {
    const raw = localStorage.getItem(PROFILE_STORAGE_KEY);
    if (!raw) return [];
    const parsed = JSON.parse(raw);
    return Array.isArray(parsed) ? parsed : [];
  } catch {
    return [];
  }
}

function saveProfiles(list: SavedProfile[]): void {
  try {
    // Strictly persist non-secret connection coordinates only.
    const clean = list.map((p) => ({
      id: p.id,
      name: p.name,
      protocol: p.protocol,
      host: p.host,
      port: p.port,
      username: p.username,
      serialPort: p.serialPort,
      baudRate: p.baudRate,
    }));
    localStorage.setItem(PROFILE_STORAGE_KEY, JSON.stringify(clean));
  } catch {
    // ignore storage quota errors
  }
}

function formatBytes(n: number): string {
  if (n < 1024) return `${n} B`;
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KB`;
  return `${(n / (1024 * 1024)).toFixed(2)} MB`;
}

function parentPath(p: string): string {
  const clean = p.replace(/\/+$/, '');
  if (!clean || clean === '.' || clean === '/') return '/';
  const idx = clean.lastIndexOf('/');
  if (idx <= 0) return '/';
  return clean.slice(0, idx);
}

function joinRemote(base: string, name: string): string {
  if (!base || base === '.') return name;
  return base.endsWith('/') ? `${base}${name}` : `${base}/${name}`;
}

interface XtermPaneProps {
  sessionId: string;
  protocol: Proto;
  localEcho: boolean;
  active: boolean;
  onBind: (sessionId: string, api: { write: (text: string) => void; clear: () => void; getTranscript: () => string; fit: () => void; focus: () => void }) => void;
  onUnbind: (sessionId: string) => void;
}

const XtermPane: React.FC<XtermPaneProps> = ({ sessionId, protocol, localEcho, active, onBind, onUnbind }) => {
  const hostRef = useRef<HTMLDivElement | null>(null);
  const fitRef = useRef<FitAddon | null>(null);
  const termRef = useRef<XTerm | null>(null);
  const transcriptRef = useRef<string>('');
  const localEchoRef = useRef(localEcho);
  localEchoRef.current = localEcho;

  useEffect(() => {
    const el = hostRef.current;
    if (!el) return;

    const term = new XTerm({
      cursorBlink: true,
      convertEol: protocol === 'telnet' || protocol === 'serial',
      fontSize: 13,
      lineHeight: 1.25,
      fontFamily: "'JetBrains Mono', 'SF Mono', Menlo, Consolas, monospace",
      scrollback: 5000,
      theme: {
        background: '#0b1120',
        foreground: '#e2e8f0',
        cursor: '#38bdf8',
        selectionBackground: 'rgba(56, 189, 248, 0.3)',
        black: '#0f172a',
        red: '#f87171',
        green: '#4ade80',
        yellow: '#fbbf24',
        blue: '#60a5fa',
        magenta: '#c084fc',
        cyan: '#22d3ee',
        white: '#f1f5f9',
        brightBlack: '#64748b',
        brightRed: '#fca5a5',
        brightGreen: '#86efac',
        brightYellow: '#fde047',
        brightBlue: '#93c5fd',
        brightMagenta: '#d8b4fe',
        brightCyan: '#67e8f9',
        brightWhite: '#ffffff',
      },
    });
    const fit = new FitAddon();
    term.loadAddon(fit);
    term.open(el);
    termRef.current = term;
    fitRef.current = fit;

    const doFit = () => {
      try {
        if (el.offsetWidth <= 0 || el.offsetHeight <= 0) return;
        fit.fit();
        if (term.cols > 0 && term.rows > 0) {
          void nativeBridge.termResize(sessionId, term.cols, term.rows).catch(() => {});
        }
      } catch {
        // ignore resize before layout
      }
    };

    const dataSub = term.onData((chunk) => {
      if (localEchoRef.current) {
        if (chunk === '\r') term.write('\r\n');
        else if (chunk === '\x7f') term.write('\b \b');
        else term.write(chunk);
      }
      void nativeBridge.termWrite(sessionId, chunk).catch(() => {});
    });

    const ro = new ResizeObserver(() => {
      if (el.offsetWidth > 0 && el.offsetHeight > 0) {
        doFit();
      }
    });
    ro.observe(el);

    onBind(sessionId, {
      write: (text: string) => {
        transcriptRef.current = (transcriptRef.current + text).slice(-200_000);
        term.write(text);
      },
      clear: () => {
        transcriptRef.current = '';
        term.clear();
      },
      getTranscript: () => transcriptRef.current,
      fit: doFit,
      focus: () => term.focus(),
    });

    const raf = requestAnimationFrame(() => {
      doFit();
      term.focus();
    });

    return () => {
      cancelAnimationFrame(raf);
      ro.disconnect();
      dataSub.dispose();
      onUnbind(sessionId);
      term.dispose();
      termRef.current = null;
      fitRef.current = null;
    };
  }, [sessionId, protocol, onBind, onUnbind]);

  useEffect(() => {
    if (active && fitRef.current && termRef.current) {
      const id = requestAnimationFrame(() => {
        try {
          fitRef.current?.fit();
          termRef.current?.focus();
          if (termRef.current && termRef.current.cols > 0 && termRef.current.rows > 0) {
            void nativeBridge.termResize(sessionId, termRef.current.cols, termRef.current.rows).catch(() => {});
          }
        } catch {
          // ignore
        }
      });
      return () => cancelAnimationFrame(id);
    }
    return undefined;
  }, [active, sessionId]);

  return (
    <div
      onClick={() => termRef.current?.focus()}
      style={{
        display: active ? 'block' : 'none',
        width: '100%',
        height: 460,
        background: '#0b1120',
        borderRadius: 10,
        padding: '10px 12px',
        boxSizing: 'border-box',
        overflow: 'hidden',
        cursor: 'text',
      }}
    >
      <div ref={hostRef} style={{ width: '100%', height: '100%' }} />
    </div>
  );
};

export const TerminalPage: React.FC = () => {
  const native = isTauriNative();
  const { toast } = useApp();

  // Connection form state (credentials stay in React state only, never persisted)
  const [protocol, setProtocol] = useState<Proto>('ssh');
  const [host, setHost] = useState('192.168.1.1');
  const [port, setPort] = useState('22');
  const [username, setUsername] = useState('admin');
  const [authMode, setAuthMode] = useState<'password' | 'key'>('password');
  const [password, setPassword] = useState('');
  const [privateKeyPem, setPrivateKeyPem] = useState('');
  const [keyPassphrase, setKeyPassphrase] = useState('');
  const [serialPorts, setSerialPorts] = useState<SerialPortRow[]>([]);
  const [serialPort, setSerialPort] = useState('');
  const [baudRate, setBaudRate] = useState(9600);
  const [localShell, setLocalShell] = useState('');
  const [profileName, setProfileName] = useState('');
  const [profiles, setProfiles] = useState<SavedProfile[]>(() => loadProfiles());

  const [connecting, setConnecting] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [showConnectForm, setShowConnectForm] = useState(true);

  // Live sessions
  const [tabs, setTabs] = useState<LiveTab[]>([]);
  const [activeId, setActiveId] = useState<string | null>(null);
  const [customCmd, setCustomCmd] = useState('');
  const [localEcho, setLocalEcho] = useState(false);

  // Terminal handle registry + pending data queue for chunks arriving before Xterm mounts
  const termApisRef = useRef<
    Map<string, { write: (t: string) => void; clear: () => void; getTranscript: () => string; fit: () => void; focus: () => void }>
  >(new Map());
  const pendingBufRef = useRef<Map<string, string>>(new Map());
  const openSessionsRef = useRef<Set<string>>(new Set());

  // SFTP drawer state
  const [sftpOpen, setSftpOpen] = useState(false);
  const [sftpPath, setSftpPath] = useState('.');
  const [sftpEntries, setSftpEntries] = useState<SftpFileEntry[]>([]);
  const [sftpLoading, setSftpLoading] = useState(false);
  const [sftpErr, setSftpErr] = useState<string | null>(null);
  const [editingFile, setEditingFile] = useState<{ path: string; content: string } | null>(null);
  const [sftpSaving, setSftpSaving] = useState(false);
  const [newDirName, setNewDirName] = useState('');

  const activeTab = tabs.find((t) => t.sessionId === activeId) ?? null;

  const refreshSerialPorts = useCallback(async () => {
    if (!native) return;
    try {
      const list = await nativeBridge.termListSerialPorts();
      setSerialPorts(list);
      if (list.length > 0 && !serialPort) {
        setSerialPort(list[0].name);
      }
    } catch {
      // ignore
    }
  }, [native, serialPort]);

  useEffect(() => {
    if (native && protocol === 'serial') {
      void refreshSerialPorts();
    }
  }, [native, protocol, refreshSerialPorts]);

  // Close all open native terminal sessions on page unmount so no orphan PTY/SSH handles remain
  useEffect(() => {
    const sessions = openSessionsRef.current;
    return () => {
      for (const sid of sessions) {
        void nativeBridge.termClose(sid).catch(() => {});
      }
      sessions.clear();
    };
  }, []);

  const handleBind = useCallback(
    (
      sessionId: string,
      api: { write: (text: string) => void; clear: () => void; getTranscript: () => string; fit: () => void; focus: () => void },
    ) => {
      termApisRef.current.set(sessionId, api);
      const pending = pendingBufRef.current.get(sessionId);
      if (pending) {
        api.write(pending);
        pendingBufRef.current.delete(sessionId);
      }
    },
    [],
  );

  const handleUnbind = useCallback((sessionId: string) => {
    termApisRef.current.delete(sessionId);
  }, []);

  const switchProtocol = (next: Proto) => {
    setProtocol(next);
    if (next === 'ssh') setPort('22');
    if (next === 'telnet') setPort('23');
    setError(null);
  };

  const openSession = async () => {
    if (!native) return;
    setConnecting(true);
    setError(null);

    const req: TermOpenRequest = {
      protocol,
      cols: 110,
      rows: 30,
      timeoutMs: 12000,
    };

    if (protocol === 'ssh') {
      req.host = host.trim();
      req.port = Number(port) || 22;
      req.username = username.trim();
      if (authMode === 'key' && privateKeyPem.trim()) {
        req.privateKeyPem = privateKeyPem;
        if (keyPassphrase) req.keyPassphrase = keyPassphrase;
      } else {
        req.password = password;
      }
    } else if (protocol === 'telnet') {
      req.host = host.trim();
      req.port = Number(port) || 23;
    } else if (protocol === 'serial') {
      req.serialPort = serialPort.trim();
      req.baudRate = baudRate;
    } else if (protocol === 'local') {
      if (localShell.trim()) req.shell = localShell.trim();
    }

    try {
      const info = await nativeBridge.termOpen(req, (ev) => {
        if (ev.event === 'data') {
          const api = termApisRef.current.get(ev.data.sessionId);
          if (api) {
            api.write(ev.data.text);
          } else {
            const prev = pendingBufRef.current.get(ev.data.sessionId) ?? '';
            pendingBufRef.current.set(ev.data.sessionId, prev + ev.data.text);
          }
        } else if (ev.event === 'closed') {
          openSessionsRef.current.delete(ev.data.sessionId);
          const api = termApisRef.current.get(ev.data.sessionId);
          api?.write(`\r\n\x1b[33m[会话已结束：${ev.data.reason}]\x1b[0m\r\n`);
          setTabs((prev) =>
            prev.map((t) =>
              t.sessionId === ev.data.sessionId
                ? { ...t, status: 'closed', closedReason: ev.data.reason }
                : t,
            ),
          );
        }
      });

      openSessionsRef.current.add(info.sessionId);
      const tab: LiveTab = {
        sessionId: info.sessionId,
        protocol: (info.protocol as Proto) || protocol,
        title: info.title,
        sftpSupported: info.sftpSupported,
        hostFingerprint: info.hostFingerprint,
        status: 'open',
      };
      setTabs((prev) => [...prev, tab]);
      setActiveId(info.sessionId);
      setShowConnectForm(false);
      setSftpOpen(false);
      setEditingFile(null);
      toast(`已连接：${info.title}`);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setConnecting(false);
    }
  };

  const closeTab = async (sessionId: string) => {
    openSessionsRef.current.delete(sessionId);
    pendingBufRef.current.delete(sessionId);
    void nativeBridge.termClose(sessionId).catch(() => {});
    setTabs((prev) => {
      const next = prev.filter((t) => t.sessionId !== sessionId);
      if (activeId === sessionId) {
        setActiveId(next.length > 0 ? next[next.length - 1].sessionId : null);
        setSftpOpen(false);
        setEditingFile(null);
        if (next.length === 0) setShowConnectForm(true);
      }
      return next;
    });
  };

  const sendSnippet = async (cmd: string) => {
    if (!activeTab || activeTab.status !== 'open') return;
    try {
      await nativeBridge.termWrite(activeTab.sessionId, cmd);
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  const handleSaveProfile = () => {
    const label =
      profileName.trim() ||
      (protocol === 'ssh'
        ? `${username}@${host}:${port}`
        : protocol === 'telnet'
          ? `telnet://${host}:${port}`
          : protocol === 'serial'
            ? `${serialPort}@${baudRate}`
            : '本地 Shell');
    const item: SavedProfile = {
      id: `${Date.now()}`,
      name: label,
      protocol,
      host: protocol === 'ssh' || protocol === 'telnet' ? host.trim() : undefined,
      port: protocol === 'ssh' || protocol === 'telnet' ? Number(port) || undefined : undefined,
      username: protocol === 'ssh' ? username.trim() : undefined,
      serialPort: protocol === 'serial' ? serialPort.trim() : undefined,
      baudRate: protocol === 'serial' ? baudRate : undefined,
    };
    const next = [item, ...profiles.filter((p) => p.name !== label)].slice(0, 24);
    setProfiles(next);
    saveProfiles(next);
    setProfileName('');
    toast('已保存无凭据连接配置');
  };

  const applyProfile = (p: SavedProfile) => {
    setProtocol(p.protocol);
    if (p.host) setHost(p.host);
    if (p.port) setPort(String(p.port));
    if (p.username) setUsername(p.username);
    if (p.serialPort) setSerialPort(p.serialPort);
    if (p.baudRate) setBaudRate(p.baudRate);
    setShowConnectForm(true);
    toast(`已载入配置：${p.name}（请填写本次会话凭据）`);
  };

  const deleteProfile = (id: string) => {
    const next = profiles.filter((p) => p.id !== id);
    setProfiles(next);
    saveProfiles(next);
  };

  // SFTP operations
  const loadSftpDir = useCallback(
    async (sessionId: string, path: string) => {
      setSftpLoading(true);
      setSftpErr(null);
      try {
        const list = await nativeBridge.termSftpList(sessionId, path);
        setSftpPath(path);
        setSftpEntries(list);
      } catch (e) {
        setSftpErr(e instanceof Error ? e.message : String(e));
      } finally {
        setSftpLoading(false);
      }
    },
    [],
  );

  const toggleSftp = () => {
    if (!activeTab || !activeTab.sftpSupported) return;
    if (!sftpOpen) {
      setSftpOpen(true);
      void loadSftpDir(activeTab.sessionId, '.');
    } else {
      setSftpOpen(false);
      setEditingFile(null);
    }
  };

  const openSftpFile = async (entry: SftpFileEntry) => {
    if (!activeTab) return;
    if (entry.isDir) {
      setEditingFile(null);
      await loadSftpDir(activeTab.sessionId, entry.path);
      return;
    }
    setSftpLoading(true);
    setSftpErr(null);
    try {
      const content = await nativeBridge.termSftpReadText(activeTab.sessionId, entry.path);
      setEditingFile({ path: entry.path, content });
    } catch (e) {
      setSftpErr(e instanceof Error ? e.message : String(e));
    } finally {
      setSftpLoading(false);
    }
  };

  const saveSftpFile = async () => {
    if (!activeTab || !editingFile) return;
    setSftpSaving(true);
    setSftpErr(null);
    try {
      const bytes = await nativeBridge.termSftpWriteText(
        activeTab.sessionId,
        editingFile.path,
        editingFile.content,
      );
      toast(`已写入远端文件（${formatBytes(bytes)}）`);
      await loadSftpDir(activeTab.sessionId, sftpPath);
    } catch (e) {
      setSftpErr(e instanceof Error ? e.message : String(e));
    } finally {
      setSftpSaving(false);
    }
  };

  const createSftpDir = async () => {
    if (!activeTab || !newDirName.trim()) return;
    const target = joinRemote(sftpPath, newDirName.trim());
    setSftpLoading(true);
    setSftpErr(null);
    try {
      await nativeBridge.termSftpMkdir(activeTab.sessionId, target);
      setNewDirName('');
      toast(`已创建目录：${target}`);
      await loadSftpDir(activeTab.sessionId, sftpPath);
    } catch (e) {
      setSftpErr(e instanceof Error ? e.message : String(e));
    } finally {
      setSftpLoading(false);
    }
  };

  const removeSftpEntry = async (entry: SftpFileEntry) => {
    if (!activeTab) return;
    setSftpLoading(true);
    setSftpErr(null);
    try {
      await nativeBridge.termSftpRemove(activeTab.sessionId, entry.path, entry.isDir);
      if (editingFile?.path === entry.path) setEditingFile(null);
      toast(`已删除：${entry.name}`);
      await loadSftpDir(activeTab.sessionId, sftpPath);
    } catch (e) {
      setSftpErr(e instanceof Error ? e.message : String(e));
    } finally {
      setSftpLoading(false);
    }
  };

  const handleLoadKeyFile = (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file) return;
    const reader = new FileReader();
    reader.onload = () => {
      if (typeof reader.result === 'string') {
        setPrivateKeyPem(reader.result);
        toast(`已载入密钥文件到内存：${file.name}`);
      }
    };
    reader.readAsText(file);
  };

  return (
    <div className="stack">
      <PageHeader
        title="全协议运维终端（SSH / SFTP / Telnet / 串口 / Shell）"
        subtitle="SSH（兼容老旧交换机算法与 PuTTY PPK）+ 同会话 SFTP 文件管理 + RFC 854 Telnet + 串口 Console + 本地 PTY"
        back
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? '本地直连' : '仅客户端可用'}</Pill>}
        actions={
          native ? (
            <div className="row" style={{ gap: 6 }}>
              <button
                type="button"
                className="btn btn-sm"
                onClick={() => setShowConnectForm((v) => !v)}
              >
                <Plus size={14} />
                {showConnectForm ? '收起新建连接' : '新建会话'}
              </button>
              {activeTab && activeTab.sftpSupported && activeTab.status === 'open' && (
                <button
                  type="button"
                  className={`btn btn-sm${sftpOpen ? ' btn-primary' : ''}`}
                  onClick={toggleSftp}
                >
                  <FolderOpen size={14} />
                  {sftpOpen ? '关闭 SFTP' : 'SFTP 文件管理'}
                </button>
              )}
            </div>
          ) : undefined
        }
      />

      {!native && (
        <Banner tone="warn">
          浏览器沙盒无法建立原生 SSH / Telnet / 串口或本机 PTY 会话，请在 NetPulse v3.0 客户端中使用。
        </Banner>
      )}
      {error && <Banner tone="err">{error}</Banner>}

      {/* Connection builder */}
      {native && showConnectForm && (
        <div className="card">
          <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 12 }}>
            <div className="seg">
              <button
                type="button"
                className={`seg-btn${protocol === 'ssh' ? ' active' : ''}`}
                onClick={() => switchProtocol('ssh')}
              >
                <KeyRound size={13} /> SSH + SFTP
              </button>
              <button
                type="button"
                className={`seg-btn${protocol === 'telnet' ? ' active' : ''}`}
                onClick={() => switchProtocol('telnet')}
              >
                <TerminalIcon size={13} /> Telnet
              </button>
              <button
                type="button"
                className={`seg-btn${protocol === 'serial' ? ' active' : ''}`}
                onClick={() => switchProtocol('serial')}
              >
                <Usb size={13} /> 串口 Console
              </button>
              <button
                type="button"
                className={`seg-btn${protocol === 'local' ? ' active' : ''}`}
                onClick={() => switchProtocol('local')}
              >
                <HardDrive size={13} /> 本地 Shell
              </button>
            </div>

            <Pill tone="neutral" sq>
              密码与私钥严格仅存内存，不写入磁盘或 localStorage
            </Pill>
          </div>

          {protocol === 'ssh' && (
            <div className="stack" style={{ gap: 10 }}>
              <div className="grid-3">
                <div>
                  <label className="field-label">主机 IP / 域名</label>
                  <input
                    className="input mono"
                    value={host}
                    onChange={(e) => setHost(e.target.value)}
                    placeholder="192.168.1.1"
                  />
                </div>
                <div>
                  <label className="field-label">端口</label>
                  <input
                    className="input mono"
                    value={port}
                    onChange={(e) => setPort(e.target.value)}
                    placeholder="22"
                  />
                </div>
                <div>
                  <label className="field-label">用户名</label>
                  <input
                    className="input mono"
                    value={username}
                    onChange={(e) => setUsername(e.target.value)}
                    placeholder="admin / root"
                  />
                </div>
              </div>

              <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
                <div className="seg">
                  <button
                    type="button"
                    className={`seg-btn${authMode === 'password' ? ' active' : ''}`}
                    onClick={() => setAuthMode('password')}
                  >
                    口令认证
                  </button>
                  <button
                    type="button"
                    className={`seg-btn${authMode === 'key' ? ' active' : ''}`}
                    onClick={() => setAuthMode('key')}
                  >
                    私钥认证 (PEM / OpenSSH / PuTTY PPK)
                  </button>
                </div>
              </div>

              {authMode === 'password' ? (
                <div>
                  <label className="field-label">登录密码（仅内存会话使用）</label>
                  <input
                    type="password"
                    className="input mono"
                    value={password}
                    onChange={(e) => setPassword(e.target.value)}
                    onKeyDown={(e) => e.key === 'Enter' && void openSession()}
                    placeholder="输入密码（支持 password 与 keyboard-interactive）"
                  />
                </div>
              ) : (
                <div className="stack" style={{ gap: 8 }}>
                  <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
                    <label className="field-label" style={{ margin: 0 }}>
                      粘贴私钥内容或从本地选择 PEM / PPK 文件
                    </label>
                    <label className="btn btn-sm" style={{ cursor: 'pointer' }}>
                      选择私钥文件
                      <input type="file" style={{ display: 'none' }} onChange={handleLoadKeyFile} />
                    </label>
                  </div>
                  <textarea
                    className="input mono"
                    rows={4}
                    value={privateKeyPem}
                    onChange={(e) => setPrivateKeyPem(e.target.value)}
                    placeholder="-----BEGIN OPENSSH PRIVATE KEY----- 或 PuTTY-User-Key-File-2..."
                  />
                  <div>
                    <label className="field-label">私钥保护口令（无加密可留空）</label>
                    <input
                      type="password"
                      className="input mono"
                      value={keyPassphrase}
                      onChange={(e) => setKeyPassphrase(e.target.value)}
                      placeholder="Passphrase（可选）"
                    />
                  </div>
                </div>
              )}
            </div>
          )}

          {protocol === 'telnet' && (
            <div className="grid-2">
              <div>
                <label className="field-label">设备 IP / 域名</label>
                <input
                  className="input mono"
                  value={host}
                  onChange={(e) => setHost(e.target.value)}
                  onKeyDown={(e) => e.key === 'Enter' && void openSession()}
                  placeholder="192.168.1.1"
                />
              </div>
              <div>
                <label className="field-label">Telnet 端口</label>
                <input
                  className="input mono"
                  value={port}
                  onChange={(e) => setPort(e.target.value)}
                  placeholder="23"
                />
              </div>
            </div>
          )}

          {protocol === 'serial' && (
            <div className="grid-2">
              <div>
                <div className="row" style={{ justifyContent: 'space-between', marginBottom: 4 }}>
                  <label className="field-label" style={{ margin: 0 }}>串口设备（COM / /dev/cu.* / /dev/ttyUSB*）</label>
                  <button type="button" className="btn btn-sm" onClick={() => void refreshSerialPorts()}>
                    <RefreshCw size={12} /> 刷新串口
                  </button>
                </div>
                {serialPorts.length > 0 ? (
                  <select
                    className="input mono"
                    value={serialPort}
                    onChange={(e) => setSerialPort(e.target.value)}
                  >
                    {serialPorts.map((sp) => (
                      <option key={sp.name} value={sp.name}>
                        {sp.name} ({sp.portType} · {sp.description})
                      </option>
                    ))}
                  </select>
                ) : (
                  <input
                    className="input mono"
                    value={serialPort}
                    onChange={(e) => setSerialPort(e.target.value)}
                    placeholder="未枚举到 USB 串口，也可手动输入如 COM3 或 /dev/ttyUSB0"
                  />
                )}
              </div>
              <div>
                <label className="field-label">波特率（8-N-1，交换机 Console 默认 9600）</label>
                <select
                  className="input mono"
                  value={baudRate}
                  onChange={(e) => setBaudRate(Number(e.target.value))}
                >
                  {BAUD_PRESETS.map((b) => (
                    <option key={b} value={b}>
                      {b} bps
                    </option>
                  ))}
                </select>
              </div>
            </div>
          )}

          {protocol === 'local' && (
            <div>
              <label className="field-label">Shell 可执行路径（留空自动调用系统默认 zsh / bash / PowerShell）</label>
              <input
                className="input mono"
                value={localShell}
                onChange={(e) => setLocalShell(e.target.value)}
                onKeyDown={(e) => e.key === 'Enter' && void openSession()}
                placeholder="留空自动检测"
              />
            </div>
          )}

          <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', marginTop: 14, gap: 8 }}>
            <div className="row" style={{ gap: 8, flex: 1, minWidth: 220 }}>
              <input
                className="input"
                style={{ maxWidth: 220 }}
                value={profileName}
                onChange={(e) => setProfileName(e.target.value)}
                placeholder="配置备注名（可选）"
              />
              <button type="button" className="btn" onClick={handleSaveProfile}>
                <Bookmark size={14} /> 保存无凭据模板
              </button>
            </div>
            <button
              type="button"
              className="btn btn-cta"
              onClick={() => void openSession()}
              disabled={connecting}
            >
              <TerminalIcon size={14} />
              {connecting ? '正在建立连接...' : '打开终端会话'}
            </button>
          </div>

          {profiles.length > 0 && (
            <div style={{ marginTop: 12, paddingTop: 10, borderTop: '1px solid var(--border)' }}>
              <div style={{ fontSize: 12, color: 'var(--muted)', marginBottom: 6 }}>常用连接模板（无凭据）：</div>
              <div className="row-wrap" style={{ gap: 6 }}>
                {profiles.map((p) => (
                  <span
                    key={p.id}
                    className="chip"
                    style={{ display: 'inline-flex', alignItems: 'center', gap: 6, paddingRight: 6 }}
                  >
                    <button
                      type="button"
                      style={{ background: 'none', border: 0, color: 'inherit', cursor: 'pointer', font: 'inherit', padding: 0 }}
                      onClick={() => applyProfile(p)}
                    >
                      <strong style={{ textTransform: 'uppercase', marginRight: 4, fontSize: 10 }}>{p.protocol}</strong>
                      {p.name}
                    </button>
                    <button
                      type="button"
                      aria-label="删除模板"
                      style={{ background: 'none', border: 0, color: 'var(--muted)', cursor: 'pointer', padding: 0, display: 'flex' }}
                      onClick={() => deleteProfile(p.id)}
                    >
                      <X size={12} />
                    </button>
                  </span>
                ))}
              </div>
            </div>
          )}
        </div>
      )}

      {/* Active multi-tab terminal workspace */}
      {tabs.length > 0 && (
        <div className="card card-tight" style={{ padding: 12 }}>
          {/* Tab bar */}
          <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 10, gap: 8 }}>
            <div className="row-wrap" style={{ gap: 6 }}>
              {tabs.map((t) => {
                const isActive = t.sessionId === activeId;
                return (
                  <div
                    key={t.sessionId}
                    className={`chip${isActive ? ' active' : ''}`}
                    style={{ display: 'inline-flex', alignItems: 'center', gap: 6, cursor: 'pointer' }}
                    onClick={() => {
                      setActiveId(t.sessionId);
                      if (!t.sftpSupported) {
                        setSftpOpen(false);
                        setEditingFile(null);
                      }
                    }}
                  >
                    <span
                      style={{
                        width: 7,
                        height: 7,
                        borderRadius: '50%',
                        background: t.status === 'open' ? 'var(--ok)' : 'var(--muted)',
                      }}
                    />
                    <span className="mono" style={{ fontSize: 12 }}>{t.title}</span>
                    <button
                      type="button"
                      aria-label="关闭标签"
                      style={{ background: 'none', border: 0, color: 'inherit', cursor: 'pointer', display: 'flex', padding: 0 }}
                      onClick={(e) => {
                        e.stopPropagation();
                        void closeTab(t.sessionId);
                      }}
                    >
                      <X size={12} />
                    </button>
                  </div>
                );
              })}
            </div>

            {activeTab && (
              <div className="row-wrap" style={{ gap: 6 }}>
                {activeTab.hostFingerprint && (
                  <Pill tone="ok" sq mono title="SSH 服务端公钥 SHA-256 指纹">
                    {activeTab.hostFingerprint}
                  </Pill>
                )}
                {(activeTab.protocol === 'telnet' || activeTab.protocol === 'serial') && (
                  <button
                    type="button"
                    className={`btn btn-sm${localEcho ? ' btn-primary' : ''}`}
                    onClick={() => setLocalEcho((v) => !v)}
                    title="当远端设备不回显按键时开启"
                  >
                    本地回显：{localEcho ? '开' : '关'}
                  </button>
                )}
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={async () => {
                    const txt = termApisRef.current.get(activeTab.sessionId)?.getTranscript() ?? '';
                    if (await copyText(txt)) toast('已复制当前会话输出记录');
                  }}
                >
                  <Copy size={12} /> 复制日志
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => termApisRef.current.get(activeTab.sessionId)?.clear()}
                >
                  清屏
                </button>
              </div>
            )}
          </div>

          {/* Quick NetOps commands bar */}
          {activeTab && activeTab.status === 'open' && (
            <div className="row-wrap" style={{ gap: 6, marginBottom: 10, alignItems: 'center' }}>
              {QUICK_SNIPPETS.map((s) => (
                <button
                  key={s.label}
                  type="button"
                  className="chip"
                  style={{ fontSize: 11.5 }}
                  onClick={() => void sendSnippet(s.cmd)}
                >
                  {s.label}
                </button>
              ))}
              <div className="row" style={{ gap: 4, marginLeft: 'auto' }}>
                <input
                  className="input input-sm mono"
                  style={{ width: 200 }}
                  value={customCmd}
                  onChange={(e) => setCustomCmd(e.target.value)}
                  onKeyDown={(e) => {
                    if (e.key === 'Enter' && customCmd.trim()) {
                      void sendSnippet(`${customCmd}\r`);
                      setCustomCmd('');
                      termApisRef.current.get(activeTab.sessionId)?.focus();
                    }
                  }}
                  placeholder="快捷下发命令 + 回车"
                />
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => {
                    if (!customCmd) return;
                    void sendSnippet(`${customCmd}\r`);
                    setCustomCmd('');
                    termApisRef.current.get(activeTab.sessionId)?.focus();
                  }}
                >
                  <Send size={12} />
                </button>
              </div>
            </div>
          )}

          {/* Split pane: Xterm + optional SFTP browser */}
          <div
            style={{
              display: 'grid',
              gridTemplateColumns: sftpOpen && activeTab?.sftpSupported ? 'minmax(0, 1.35fr) minmax(290px, 0.9fr)' : 'minmax(0, 1fr)',
              gap: 12,
              alignItems: 'stretch',
            }}
          >
            <div style={{ minWidth: 0 }}>
              {tabs.map((t) => (
                <XtermPane
                  key={t.sessionId}
                  sessionId={t.sessionId}
                  protocol={t.protocol}
                  localEcho={localEcho}
                  active={t.sessionId === activeId}
                  onBind={handleBind}
                  onUnbind={handleUnbind}
                />
              ))}
            </div>

            {sftpOpen && activeTab?.sftpSupported && (
              <div
                style={{
                  border: '1px solid var(--border)',
                  borderRadius: 10,
                  background: 'var(--surface-2)',
                  padding: 10,
                  display: 'flex',
                  flexDirection: 'column',
                  height: 460,
                  minWidth: 0,
                }}
              >
                <div className="row" style={{ justifyContent: 'space-between', marginBottom: 8, gap: 6 }}>
                  <div className="row" style={{ gap: 6, minWidth: 0 }}>
                    <button
                      type="button"
                      className="btn btn-sm"
                      onClick={() => void loadSftpDir(activeTab.sessionId, parentPath(sftpPath))}
                      title="上级目录"
                    >
                      <ChevronLeft size={13} />
                    </button>
                    <span className="mono" style={{ fontSize: 12, fontWeight: 700, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                      SFTP: {sftpPath}
                    </span>
                  </div>
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => void loadSftpDir(activeTab.sessionId, sftpPath)}
                    disabled={sftpLoading}
                  >
                    <RefreshCw size={12} className={sftpLoading ? 'spin' : ''} />
                  </button>
                </div>

                {sftpErr && (
                  <div style={{ fontSize: 12, color: 'var(--err)', marginBottom: 6 }}>{sftpErr}</div>
                )}

                {editingFile ? (
                  <div style={{ display: 'flex', flexDirection: 'column', flex: 1, minHeight: 0, gap: 6 }}>
                    <div className="row" style={{ justifyContent: 'space-between', gap: 6 }}>
                      <span className="mono" style={{ fontSize: 11.5, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                        {editingFile.path}
                      </span>
                      <div className="row" style={{ gap: 4 }}>
                        <button
                          type="button"
                          className="btn btn-sm btn-primary"
                          onClick={() => void saveSftpFile()}
                          disabled={sftpSaving}
                        >
                          <Save size={12} /> {sftpSaving ? '保存中' : '写回'}
                        </button>
                        <button
                          type="button"
                          className="btn btn-sm"
                          onClick={() => setEditingFile(null)}
                        >
                          返回
                        </button>
                      </div>
                    </div>
                    <textarea
                      className="input mono"
                      style={{ flex: 1, resize: 'none', fontSize: 12 }}
                      value={editingFile.content}
                      onChange={(e) => setEditingFile({ ...editingFile, content: e.target.value })}
                    />
                  </div>
                ) : (
                  <>
                    <div className="row" style={{ gap: 4, marginBottom: 8 }}>
                      <input
                        className="input input-sm mono"
                        style={{ flex: 1 }}
                        value={newDirName}
                        onChange={(e) => setNewDirName(e.target.value)}
                        placeholder="新建远端目录名..."
                      />
                      <button
                        type="button"
                        className="btn btn-sm"
                        onClick={() => void createSftpDir()}
                        disabled={!newDirName.trim() || sftpLoading}
                      >
                        <FolderPlus size={12} />
                      </button>
                    </div>

                    <div style={{ flex: 1, overflowY: 'auto' }}>
                      {sftpEntries.length === 0 ? (
                        <div className="empty-state" style={{ padding: 20 }}>
                          {sftpLoading ? '读取目录中...' : '空目录'}
                        </div>
                      ) : (
                        <table className="np-table" style={{ fontSize: 12 }}>
                          <tbody>
                            {sftpEntries.map((ent) => (
                              <tr key={ent.path}>
                                <td style={{ maxWidth: 160 }}>
                                  <button
                                    type="button"
                                    style={{
                                      background: 'none',
                                      border: 0,
                                      padding: 0,
                                      color: ent.isDir ? 'var(--accent)' : 'var(--ink)',
                                      cursor: 'pointer',
                                      display: 'inline-flex',
                                      alignItems: 'center',
                                      gap: 5,
                                      fontFamily: 'var(--font-mono)',
                                      fontSize: 12,
                                      textAlign: 'left',
                                      wordBreak: 'break-all',
                                    }}
                                    onClick={() => void openSftpFile(ent)}
                                  >
                                    {ent.isDir ? <Folder size={13} /> : <FileCode2 size={13} />}
                                    {ent.name}
                                  </button>
                                </td>
                                <td className="mono" style={{ color: 'var(--muted)', whiteSpace: 'nowrap' }}>
                                  {ent.isDir ? 'DIR' : formatBytes(ent.size)}
                                </td>
                                <td style={{ width: 28, textAlign: 'right' }}>
                                  <button
                                    type="button"
                                    title="删除"
                                    style={{ background: 'none', border: 0, color: 'var(--muted)', cursor: 'pointer', padding: 2 }}
                                    onClick={() => void removeSftpEntry(ent)}
                                  >
                                    <Trash2 size={12} />
                                  </button>
                                </td>
                              </tr>
                            ))}
                          </tbody>
                        </table>
                      )}
                    </div>
                  </>
                )}
              </div>
            )}
          </div>
        </div>
      )}
    </div>
  );
};

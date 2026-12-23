import React, { useCallback, useEffect, useMemo, useState } from 'react';
import {
  ChevronDown,
  ChevronUp,
  Clock,
  File,
  Folder,
  Play,
  SlidersHorizontal,
  Square,
  Trash2,
} from 'lucide-react';
import { useApp } from '../../context/AppContext';
import {
  isTauriNative,
  nativeBridge,
  type FileServerStatus,
} from '../../services/nativeBridge';
import { Banner, CopyButton, PageHeader, Pill, StatBox } from '../../components/ui';

function fmtBytes(n: number): string {
  if (n < 1024) return `${n} B`;
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KB`;
  if (n < 1024 * 1024 * 1024) return `${(n / (1024 * 1024)).toFixed(2)} MB`;
  return `${(n / (1024 * 1024 * 1024)).toFixed(2)} GB`;
}

function fmtCountdown(secs: number | null): string {
  if (secs == null) return '—';
  const m = Math.floor(secs / 60);
  const s = secs % 60;
  return `${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`;
}

export const FileServerPage: React.FC = () => {
  const native = isTauriNative();
  const { overview, toast } = useApp();
  const [rootDir, setRootDir] = useState('');
  const [enableHttp, setEnableHttp] = useState(true);
  const [httpPort, setHttpPort] = useState(8080);
  const [enableTftp, setEnableTftp] = useState(true);
  const [tftpPort, setTftpPort] = useState(6969);
  const [allowUpload, setAllowUpload] = useState(false);
  const [autoStopMins, setAutoStopMins] = useState(30);
  const [showParams, setShowParams] = useState(false);
  const [selectedFile, setSelectedFile] = useState('firmware.bin');
  const [status, setStatus] = useState<FileServerStatus | null>(null);
  const [tab, setTab] = useState<'commands' | 'files' | 'logs'>('commands');
  const [error, setError] = useState<string | null>(null);

  const refresh = useCallback(async () => {
    if (!native) return;
    try {
      const st = await nativeBridge.fileServerStatus();
      setStatus(st);
      setRootDir((prev) => prev || st.rootDir);
      if (st.httpRunning || st.tftpRunning) {
        setHttpPort(st.httpPort);
        setTftpPort(st.tftpPort);
      }
    } catch {
      // ignore
    }
  }, [native]);

  useEffect(() => {
    if (!native) return;
    void nativeBridge.fileServerDefaultDir().then((d) => {
      setRootDir((prev) => prev || d);
    }).catch(() => {});
    void refresh();
    const id = window.setInterval(() => void refresh(), 2000);
    return () => window.clearInterval(id);
  }, [native, refresh]);

  const running = Boolean(status?.httpRunning || status?.tftpRunning);

  const startServer = async () => {
    setError(null);
    try {
      const st = await nativeBridge.fileServerStart({
        rootDir: rootDir.trim(),
        enableHttp,
        httpPort,
        enableTftp,
        tftpPort,
        allowUpload,
        autoStopMins,
      });
      setStatus(st);
      toast('临时文件服务已启动，到期自动关闭');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const stopServer = async () => {
    try {
      const st = await nativeBridge.fileServerStop();
      setStatus(st);
      toast('临时文件服务已停止');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const extendTimer = async () => {
    try {
      const st = await nativeBridge.fileServerExtend(30);
      setStatus(st);
      toast('已续期 30 分钟');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const clearLogs = async () => {
    try {
      const st = await nativeBridge.fileServerClearLogs();
      setStatus(st);
    } catch {
      // ignore
    }
  };

  const hostIp = overview.sysInfo?.primaryIpv4 || '<本机IP>';
  const activeHttpPort = status?.httpRunning ? status.httpPort : httpPort;
  const activeTftpPort = status?.tftpRunning ? status.tftpPort : tftpPort;

  const vendorCommands = useMemo(() => {
    const fn = selectedFile || 'firmware.bin';
    const portNote = activeTftpPort === 69 ? '' : `  # 注：多数交换机仅连 UDP 69，当前 :${activeTftpPort}`;
    return [
      { vendor: 'Huawei VRP', label: 'TFTP 下载固件', cmd: `tftp ${hostIp} get ${fn}${portNote}` },
      { vendor: 'Huawei VRP', label: 'TFTP 备份配置', cmd: `tftp ${hostIp} put vrpcfg.zip${portNote}` },
      { vendor: 'H3C Comware', label: 'TFTP 下载固件', cmd: `tftp ${hostIp} get ${fn}${portNote}` },
      { vendor: 'Cisco IOS', label: 'TFTP 下载固件', cmd: `copy tftp://${hostIp}/${fn} flash:${fn}${portNote}` },
      { vendor: 'Cisco IOS', label: 'TFTP 备份配置', cmd: `copy running-config tftp://${hostIp}/switch-backup.cfg${portNote}` },
      { vendor: 'Cisco IOS', label: 'HTTP 下载固件', cmd: `copy http://${hostIp}:${activeHttpPort}/${fn} flash:${fn}` },
      { vendor: 'Linux / OpenWrt', label: 'HTTP 下载', cmd: `curl -O http://${hostIp}:${activeHttpPort}/${fn}` },
      { vendor: 'Linux / OpenWrt', label: 'HTTP 上传', cmd: `curl -T backup.cfg http://${hostIp}:${activeHttpPort}/backup.cfg` },
      { vendor: 'Linux', label: 'TFTP 二进制下载', cmd: `tftp ${hostIp} ${activeTftpPort} -m binary -c get ${fn}` },
    ];
  }, [hostIp, activeHttpPort, activeTftpPort, selectedFile]);

  return (
    <div className="stack">
      <PageHeader
        title="临时 TFTP / HTTP 文件服务"
        subtitle="机房刷固件与配置备份专用：RFC 1350/2348 TFTP + 轻量 HTTP 目录、防路径穿越沙盒与 30 分钟自动关闭"
        back
        badge={<Pill tone={running ? 'ok' : native ? 'accent' : 'warn'}>{running ? '运行中' : native ? 'Rust 原生' : '仅客户端可用'}</Pill>}
      />

      {!native && (
        <Banner tone="warn">
          浏览器无法开启本地 TFTP/HTTP 文件服务，请在 NetPulse v3.0 客户端中使用。
        </Banner>
      )}

      <div className="card">
        <div className="cmd-bar">
          <div className="cmd-input-wrap">
            <input
              className="cmd-input mono"
              value={rootDir}
              onChange={(e) => setRootDir(e.target.value)}
              placeholder="输入共享根目录绝对路径（如 /Users/xxx/Downloads）"
              disabled={!native || running}
              aria-label="共享根目录路径"
            />
          </div>

          <button
            type="button"
            className={`cmd-gear${showParams ? ' open' : ''}`}
            onClick={() => setShowParams((v) => !v)}
            title="端口、上传开关与自动关闭时限"
          >
            <SlidersHorizontal size={14} />
            <span className="cmd-gear-text mono">
              HTTP:{httpPort} · TFTP:{tftpPort}
            </span>
            {showParams ? <ChevronUp size={13} /> : <ChevronDown size={13} />}
          </button>

          <button
            type="button"
            className={`btn cmd-cta${running ? ' btn-danger' : ' btn-cta'}`}
            disabled={!native}
            onClick={() => void (running ? stopServer() : startServer())}
          >
            {running ? <Square size={14} /> : <Play size={14} />}
            {running ? '立即停止' : '启动服务'}
          </button>
        </div>

        <div className="chip-strip">
          <span className="chip-strip-label">服务模式：</span>
          <button
            type="button"
            className={`chip${enableHttp ? ' active' : ''}`}
            onClick={() => setEnableHttp((v) => !v)}
            disabled={running}
          >
            HTTP :{httpPort}
          </button>
          <button
            type="button"
            className={`chip${enableTftp ? ' active' : ''}`}
            onClick={() => setEnableTftp((v) => !v)}
            disabled={running}
          >
            TFTP UDP :{tftpPort}
          </button>
          <button
            type="button"
            className={`chip${allowUpload ? ' active' : ''}`}
            onClick={() => setAllowUpload((v) => !v)}
            disabled={running}
            title="默认只读；开启后允许交换机 TFTP WRQ / HTTP PUT 上传备份配置"
          >
            {allowUpload ? '允许上传写入 (已开)' : '只读模式 (安全)'}
          </button>
          {running && (
            <button
              type="button"
              className="chip"
              onClick={() => void extendTimer()}
              style={{ marginLeft: 'auto', borderColor: 'var(--accent-border)', color: 'var(--accent)' }}
            >
              <Clock size={12} /> 续期 30 分钟
            </button>
          )}
        </div>

        {showParams && (
          <div className="cmd-drawer cmd-drawer-3">
            <div>
              <label className="label">HTTP 监听端口</label>
              <input
                className="input mono"
                type="number"
                value={httpPort}
                onChange={(e) => setHttpPort(Number(e.target.value) || 8080)}
                disabled={running}
              />
            </div>
            <div>
              <label className="label">TFTP UDP 端口（标准 69 / 免权 6969）</label>
              <input
                className="input mono"
                type="number"
                value={tftpPort}
                onChange={(e) => setTftpPort(Number(e.target.value) || 6969)}
                disabled={running}
              />
            </div>
            <div>
              <label className="label">自动安全关闭倒计时</label>
              <select
                className="select"
                value={autoStopMins}
                onChange={(e) => setAutoStopMins(Number(e.target.value))}
                disabled={running}
              >
                <option value={15}>15 分钟</option>
                <option value={30}>30 分钟（推荐）</option>
                <option value={60}>60 分钟</option>
                <option value={120}>120 分钟</option>
              </select>
            </div>
          </div>
        )}

        {error && (
          <div style={{ marginTop: 12 }}>
            <Banner tone="err">{error}</Banner>
          </div>
        )}
      </div>

      <div className="kpi-4">
        <StatBox
          label="HTTP 服务"
          value={status?.httpRunning ? `:${status.httpPort}` : '已关闭'}
          tone={status?.httpRunning ? 'ok' : undefined}
        />
        <StatBox
          label="TFTP 服务"
          value={status?.tftpRunning ? `UDP :${status.tftpPort}` : '已关闭'}
          tone={status?.tftpRunning ? 'ok' : undefined}
        />
        <StatBox
          label="自动关闭倒计时"
          value={fmtCountdown(status?.remainingSecs ?? null)}
          tone={running ? 'accent' : undefined}
        />
        <StatBox label="目录文件数" value={status?.files.length ?? 0} />
      </div>

      <div className="card card-tight">
        <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '12px 16px', borderBottom: '1px solid var(--border)' }}>
          <div className="seg">
            <button type="button" className={`seg-btn${tab === 'commands' ? ' active' : ''}`} onClick={() => setTab('commands')}>
              厂商拷贝命令
            </button>
            <button type="button" className={`seg-btn${tab === 'files' ? ' active' : ''}`} onClick={() => setTab('files')}>
              共享文件 ({status?.files.length ?? 0})
            </button>
            <button type="button" className={`seg-btn${tab === 'logs' ? ' active' : ''}`} onClick={() => setTab('logs')}>
              传输日志 ({status?.logs.length ?? 0})
            </button>
          </div>
          {tab === 'logs' && (status?.logs.length ?? 0) > 0 && (
            <button type="button" className="btn btn-sm btn-sq" onClick={() => void clearLogs()}>
              <Trash2 size={13} /> 清空日志
            </button>
          )}
        </div>

        {tab === 'commands' && (
          <div style={{ padding: 16 }} className="stack">
            <div className="row-wrap" style={{ gap: 10 }}>
              <span style={{ fontSize: 12, color: 'var(--muted)' }}>本机地址：<strong className="mono">{hostIp}</strong></span>
              <span style={{ fontSize: 12, color: 'var(--muted)' }}>示例文件名：</span>
              <input
                className="input input-sm mono"
                style={{ width: 200 }}
                value={selectedFile}
                onChange={(e) => setSelectedFile(e.target.value)}
              />
            </div>
            <div className="mobile-log-list" style={{ display: 'flex', flexDirection: 'column', border: '1px solid var(--border)', borderRadius: 12 }}>
              {vendorCommands.map((c, idx) => (
                <div key={`${c.vendor}-${c.label}-${idx}`} className="mobile-log-row">
                  <div className="mobile-log-top">
                    <div className="mobile-log-meta">
                      <Pill tone="accent" sq>{c.vendor}</Pill>
                      <span style={{ fontSize: 12.5, fontWeight: 600 }}>{c.label}</span>
                    </div>
                    <CopyButton text={c.cmd} label="复制" toastMsg={`已复制 ${c.vendor} 命令`} />
                  </div>
                  <div className="mobile-log-sub mono" style={{ color: 'var(--ink)' }}>{c.cmd}</div>
                </div>
              ))}
            </div>
          </div>
        )}

        {tab === 'files' && (
          (status?.files.length ?? 0) === 0 ? (
            <div className="empty-state">共享目录下暂无可见文件</div>
          ) : (
            <div className="mobile-log-list" style={{ display: 'flex', flexDirection: 'column' }}>
              {status!.files.map((f) => (
                <div key={f.name} className="mobile-log-row">
                  <div className="mobile-log-top">
                    <div className="mobile-log-meta">
                      {f.isDir ? <Folder size={14} style={{ color: 'var(--accent)' }} /> : <File size={14} style={{ color: 'var(--muted)' }} />}
                      <span className="mono" style={{ fontWeight: 600, fontSize: 13 }}>{f.name}</span>
                    </div>
                    <div className="row" style={{ gap: 8 }}>
                      <span className="mono" style={{ fontSize: 12, color: 'var(--muted)' }}>
                        {f.isDir ? '目录' : fmtBytes(f.sizeBytes)}
                      </span>
                      {!f.isDir && (
                        <button
                          type="button"
                          className="btn btn-sm btn-sq"
                          onClick={() => {
                            setSelectedFile(f.name);
                            setTab('commands');
                            toast(`已将命令示例文件切换为 ${f.name}`);
                          }}
                        >
                          生成命令
                        </button>
                      )}
                    </div>
                  </div>
                </div>
              ))}
            </div>
          )
        )}

        {tab === 'logs' && (
          (status?.logs.length ?? 0) === 0 ? (
            <div className="empty-state">暂无传输记录，启动服务后每次下载/上传都会实时记录在这里。</div>
          ) : (
            <div className="mobile-log-list" style={{ display: 'flex', flexDirection: 'column' }}>
              {status!.logs.map((l) => {
                const t = new Date(l.timestampMs).toLocaleTimeString('zh-CN', { hour12: false });
                return (
                  <div key={l.id} className="mobile-log-row">
                    <div className="mobile-log-top">
                      <div className="mobile-log-meta">
                        <Pill tone={l.protocol === 'HTTP' ? 'accent' : l.protocol === 'TFTP' ? 'ok' : 'neutral'} sq mono>
                          {l.protocol}
                        </Pill>
                        <Pill sq mono>{l.method}</Pill>
                        <span className="mono" style={{ fontWeight: 600, fontSize: 12.5 }}>{l.clientIp}</span>
                      </div>
                      <span className="mono" style={{ fontSize: 11.5, color: 'var(--muted)' }}>{t}</span>
                    </div>
                    <div className="mobile-log-sub mono">
                      <span>{l.path || '—'}</span>
                      <span style={{ color: 'var(--ok)' }}>{l.status}</span>
                      {l.bytes > 0 && <span>{fmtBytes(l.bytes)}</span>}
                    </div>
                  </div>
                );
              })}
            </div>
          )
        )}
      </div>
    </div>
  );
};

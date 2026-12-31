import React, { useEffect, useMemo, useState } from 'react';
import {
  ArrowRight,
  CheckCircle2,
  Copy,
  Download,
  ExternalLink,
  Laptop,
  Lock,
  RefreshCw,
  ShieldCheck,
  Smartphone,
  Terminal,
  Zap,
} from 'lucide-react';
import { DESKTOP_ONLY_FEATURES, REPO_SLUG, REPO_URL } from '../data/tools';
import { isTauriNative, nativeBridge, type RuntimeInfo } from '../services/nativeBridge';
import { useApp } from '../context/AppContext';
import { useLatestRelease } from '../hooks/useLatestRelease';
import {
  WEB_ACCELERATOR_MIRRORS,
  buildAcceleratedDownloadUrl,
  type ReleaseAssetInfo,
} from '../utils/releaseVersion';
import { copyText, readStorage, writeStorage } from '../utils/format';
import { Banner, CopyButton, PageHeader, Pill } from '../components/ui';

function fmtSizeMb(bytes: number): string {
  if (!bytes || bytes <= 0) return '';
  if (bytes >= 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  return `${(bytes / 1024).toFixed(0)} KB`;
}

function buildPlatformDownloads(ver: string, liveAssets?: ReleaseAssetInfo[]) {
  const byName = new Map<string, ReleaseAssetInfo>();
  for (const a of liveAssets ?? []) {
    byName.set(a.name.toLowerCase(), a);
  }
  const makeEntry = (
    name: string,
    file: string,
    note: string,
    icon: typeof Laptop,
  ) => {
    const matched = byName.get(file.toLowerCase());
    const officialUrl =
      matched?.downloadUrl ??
      `https://github.com/${REPO_SLUG}/releases/download/${encodeURIComponent(ver)}/${encodeURIComponent(file)}`;
    return {
      name,
      file,
      note,
      icon,
      officialUrl,
      sizeBytes: matched?.sizeBytes ?? 0,
      sha256: matched?.sha256Digest ?? null,
    };
  };

  return [
    makeEntry('Windows (x64 绿色单文件)', `NetPulse-${ver}-windows-x64.exe`, '免安装绿色单文件直跑版（约 10 MB），内置智能选路原子自更新', Laptop),
    makeEntry('macOS (Apple Silicon)', `NetPulse-${ver}-macos-arm64.zip`, '原生 .app 应用包（Ad-hoc 自签名，未公证）；附 SHA256SUMS、Ed25519 签名清单与 SLSA 溯源证明', Laptop),
    makeEntry('Linux (x86_64 .deb)', `NetPulse-${ver}-linux-amd64.deb`, 'Debian / Ubuntu 原生安装包（Release 同时附便携 .tar.gz）', Laptop),
    makeEntry('Android (arm64 APK)', `NetPulse-${ver}-android.apk`, '固定签名 APK，支持无缝覆盖升级（免 root 支持 ICMP / MTR / LAN 扫描）', Smartphone),
    makeEntry('iOS (无签名 IPA)', `NetPulse-${ver}-ios-unsigned.ipa`, '支持 Sideloadly / AltStore / SideStore / 巨魔自签安装', Smartphone),
    makeEntry('NetPulse CLI / MCP', `netpulse-cli-${ver}-linux-x86_64-musl.tar.gz`, '零依赖静态二进制，含 9 页签全屏 TUI、CI 体检与只读 netpulse mcp 服务', Terminal),
  ];
}

const FEATURE_ROUTES: Record<string, string> = {
  '专业双端打流与 iperf3 图形封装': '/tools/bench',
  '路径 MTU / 巨型帧探测 (PMTUD)': '/tools/pmtud',
  '原生免 root Traceroute / MTR': '/probe',
  '零配置 ICMP Ping 与任意端口 TCPing': '/probe',
  '局域网扫描与独立端口扫描': '/tools/lan-scan',
  'Wi-Fi 扫描与信道频谱分析': '/tools/wifi-info',
  '本机网卡、路由表与监听端口': '/tools/sys-info',
  'HTTP 本地代理抓包与活跃连接': '/tools/capture',
  'SSL / TLS 证书检测（含 SNI）': '/tools/tls-cert',
  'HTTP 细分耗时诊断': '/tools/http-timing',
  '代理连通测试 & 定时掉线监控': '/tools/monitor',
  'WOL 唤醒 & mDNS / SSDP & TCP/UDP 调试': '/tools/socket-debug',
};

export const DesktopPage: React.FC = () => {
  const native = isTauriNative();
  const { navigate, toast } = useApp();
  const { liveClientVersion, release, releaseUrl } = useLatestRelease();
  const [runtime, setRuntime] = useState<RuntimeInfo | null>(null);
  const [mirrorId, setMirrorId] = useState<string>(() =>
    readStorage<string>('np_v3_web_dl_mirror', 'gh-proxy-org'),
  );

  useEffect(() => {
    if (!native) return;
    void nativeBridge.getRuntimeInfo().then(setRuntime).catch(() => {});
  }, [native]);

  const activeMirror = useMemo(
    () => WEB_ACCELERATOR_MIRRORS.find((m) => m.id === mirrorId) ?? WEB_ACCELERATOR_MIRRORS[0],
    [mirrorId],
  );

  const versionText = runtime?.appVersion ? `v${runtime.appVersion}` : liveClientVersion;
  const targetVer = native ? versionText : liveClientVersion;
  const platforms = useMemo(
    () => buildPlatformDownloads(targetVer, release?.assets),
    [targetVer, release?.assets],
  );
  const shaSumsOfficialUrl = `https://github.com/${REPO_SLUG}/releases/download/${encodeURIComponent(targetVer)}/SHA256SUMS.txt`;
  const shaSumsUrl = buildAcceleratedDownloadUrl(shaSumsOfficialUrl, activeMirror.prefix);

  return (
    <div className="stack">
      <PageHeader
        title={native ? '本机已解锁能力与多平台分发' : '客户端专属能力与下载'}
        subtitle={
          native
            ? `当前运行 NetPulse ${versionText} 原生桌面/移动客户端${runtime ? `（${runtime.os}/${runtime.arch}）` : ''}，全部底层网络诊断能力已在本机直接解锁可用`
            : `NetPulse ${liveClientVersion} 开源跨平台原生客户端，提供浏览器沙盒无法访问的底层网络诊断能力`
        }
        actions={
          <div className="row-wrap" style={{ gap: 6 }}>
            {native && (
              <button type="button" className="btn btn-sm btn-cta" onClick={() => navigate('/settings')}>
                <RefreshCw size={13} />
                检查应用内更新
              </button>
            )}
            <a href={REPO_URL} target="_blank" rel="noreferrer" className="btn btn-sm">
              <ExternalLink size={13} />
              GitHub 仓库
            </a>
          </div>
        }
      />

      {native ? (
        <Banner tone="ok">
          <strong>当前已处于原生客户端环境（{runtime ? `${runtime.os}/${runtime.arch}` : '本地直连'}）：</strong>
          下方列出的全部 12 项底层网络能力均已在本机直接解锁，无需安装任何浏览器插件或伴侣脚本，点击右侧「立即打开」即可使用。
        </Banner>
      ) : (
        <Banner tone="accent">
          提示：如果你只需要在网页里执行<strong>真实 ICMP Ping 与任意端口 TCPing</strong>，也可以直接前往「连通诊断 → 本机伴侣桥接」，下载单文件 <span className="mono">netpulse-agent.mjs</span>（Node.js 18+）运行在本地 <span className="mono">127.0.0.1</span>。
        </Banner>
      )}

      <div className="section-header">
        <div>
          <h2 className="section-title">{native ? '其他设备与命令行版 (CLI) 分发包' : '多平台客户端与命令行版下载'}</h2>
          <div className="section-sub">
            支持国内加速通道与 GitHub 官方直链双入口；下载后可对照 SHA-256 摘要验证文件完整无篡改
          </div>
        </div>
        <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
          <Pill tone="ok" sq><ShieldCheck size={12} /> {targetVer}</Pill>
          <select
            className="select select-sm"
            aria-label="选择下载线路"
            value={activeMirror.id}
            onChange={(e) => {
              setMirrorId(e.target.value);
              writeStorage('np_v3_web_dl_mirror', e.target.value);
            }}
          >
            {WEB_ACCELERATOR_MIRRORS.map((m) => (
              <option key={m.id} value={m.id}>{m.label}</option>
            ))}
          </select>
          <a href={shaSumsUrl} target="_blank" rel="noreferrer" className="btn btn-sm">
            SHA256SUMS.txt
          </a>
          <a href={releaseUrl} target="_blank" rel="noreferrer" className="btn btn-sm">
            <ExternalLink size={12} />
            全部附件
          </a>
        </div>
      </div>

      <div className="grid-3">
        {platforms.map((p) => {
          const Icon = p.icon;
          const accelUrl = buildAcceleratedDownloadUrl(p.officialUrl, activeMirror.prefix);
          const isAccel = Boolean(activeMirror.prefix);
          return (
            <div key={p.name} className="card" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
              <div className="row" style={{ gap: 8, justifyContent: 'space-between' }}>
                <div className="row" style={{ gap: 8, minWidth: 0 }}>
                  <span className="tool-icon accent"><Icon size={18} /></span>
                  <strong style={{ fontSize: 13.5 }}>{p.name}</strong>
                </div>
                {p.sizeBytes > 0 && <Pill sq mono>{fmtSizeMb(p.sizeBytes)}</Pill>}
              </div>
              <div className="mono" style={{ fontSize: 11, color: 'var(--muted)', wordBreak: 'break-all' }}>{p.file}</div>
              <div style={{ fontSize: 12, color: 'var(--ink-2)', flex: 1 }}>{p.note}</div>
              <div className="row-wrap" style={{ gap: 6 }}>
                <a href={accelUrl} target="_blank" rel="noreferrer" className="btn btn-cta btn-sm" style={{ flex: '1 1 auto', justifyContent: 'center' }}>
                  {isAccel ? <Zap size={13} /> : <Download size={13} />}
                  {isAccel ? '加速下载' : '官方直连'}
                </a>
                {isAccel && (
                  <a href={p.officialUrl} target="_blank" rel="noreferrer" className="btn btn-sm" title="GitHub 官方直链">
                    <Download size={12} />
                    直链
                  </a>
                )}
                {p.sha256 && (
                  <button
                    type="button"
                    className="btn btn-sm"
                    title={`复制 SHA-256：${p.sha256}`}
                    onClick={async () => {
                      if (await copyText(p.sha256!)) toast(`已复制 ${p.file} 的 SHA-256`);
                    }}
                  >
                    <Copy size={12} />
                    SHA256
                  </button>
                )}
              </div>
            </div>
          );
        })}
      </div>

      <Banner tone="warn">
        <div className="stack" style={{ gap: 6 }}>
          <div>
            <strong>macOS 首次打开提示（未公证说明）：</strong>
            当前 macOS 应用包为完整 Ad-hoc 自签名、暂未购买 Apple Developer 证书进行公证。通过浏览器下载解压后若 macOS 提示「已损坏，无法打开」或「无法验证开发者」，请先核对上方 SHA-256，将 <span className="mono">NetPulse.app</span> 拖入「应用程序」目录后，在终端执行一次：
          </div>
          <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
            <code
              className="mono"
              style={{
                fontSize: 12,
                padding: '4px 8px',
                borderRadius: 6,
                background: 'var(--surface-2)',
                border: '1px solid var(--border)',
                overflowWrap: 'anywhere',
                wordBreak: 'break-all',
              }}
            >
              xattr -dr com.apple.quarantine /Applications/NetPulse.app
            </code>
            <CopyButton
              text="xattr -dr com.apple.quarantine /Applications/NetPulse.app"
              label="复制命令"
              toastMsg="已复制 macOS 首次打开命令"
            />
          </div>
        </div>
      </Banner>

      <div className="section-header">
        <div>
          <h2 className="section-title">{native ? '本机已解锁的底层网络能力清单' : '为什么以下功能仅在客户端提供？'}</h2>
          <div className="section-sub">
            {native
              ? '所有能力均由本机直接发起真实套接字探测，数据零上传'
              : '浏览器为保护用户隐私与内网安全，严格禁止网页访问底层套接字与本地网络接口'}
          </div>
        </div>
      </div>

      <div className="card card-tight">
        <div className="table-wrap">
          <table className="np-table">
            <thead>
              <tr>
                <th>功能</th>
                <th>能力说明</th>
                <th>{native ? '本机状态与入口' : '浏览器限制原因'}</th>
              </tr>
            </thead>
            <tbody>
              {DESKTOP_ONLY_FEATURES.map((f) => {
                const targetPath = FEATURE_ROUTES[f.title];
                return (
                  <tr key={f.title}>
                    <td style={{ fontWeight: 600, whiteSpace: 'nowrap' }}>
                      <span className="row" style={{ gap: 6 }}>
                        {native ? (
                          <CheckCircle2 size={14} style={{ color: 'var(--ok)', flexShrink: 0 }} />
                        ) : (
                          <Lock size={13} style={{ color: 'var(--muted)', flexShrink: 0 }} />
                        )}
                        {f.title}
                      </span>
                    </td>
                    <td style={{ color: 'var(--ink-2)' }}>{f.subtitle}</td>
                    <td style={{ whiteSpace: 'nowrap' }}>
                      {native ? (
                        <div className="row" style={{ gap: 6 }}>
                          <Pill tone="ok" sq>本机已启用</Pill>
                          {targetPath && (
                            <button
                              type="button"
                              className="btn btn-sm btn-ghost"
                              onClick={() => navigate(targetPath)}
                            >
                              打开
                              <ArrowRight size={12} />
                            </button>
                          )}
                        </div>
                      ) : (
                        <Pill sq>{f.reason}</Pill>
                      )}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      </div>
    </div>
  );
};

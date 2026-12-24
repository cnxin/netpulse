import React, { useEffect, useState } from 'react';
import {
  ArrowRight,
  CheckCircle2,
  Download,
  ExternalLink,
  Laptop,
  Lock,
  RefreshCw,
  Smartphone,
  Terminal,
} from 'lucide-react';
import { CLIENT_VERSION, DESKTOP_ONLY_FEATURES, RELEASES_URL, REPO_URL } from '../data/tools';
import { isTauriNative, nativeBridge, type RuntimeInfo } from '../services/nativeBridge';
import { useApp } from '../context/AppContext';
import { Banner, PageHeader, Pill } from '../components/ui';

const PLATFORMS = [
  { name: 'Windows (x64)', file: `NetPulse-${CLIENT_VERSION}-windows-x64.zip`, note: '绿色免安装包（内含 NetPulse.exe）及单文件直跑版 / NSIS 安装包', icon: Laptop },
  { name: 'macOS (Apple Silicon)', file: `NetPulse-${CLIENT_VERSION}-macos-arm64.zip`, note: '原生 .app 应用包，附完整 SHA256SUMS 与 GitHub SLSA 构建溯源证明', icon: Laptop },
  { name: 'Linux (x86_64)', file: `NetPulse-${CLIENT_VERSION}-linux-amd64.deb`, note: '提供 .deb 安装包与便携 .tar.gz，支持应用内校验更新', icon: Laptop },
  { name: 'Android (arm64)', file: `NetPulse-${CLIENT_VERSION}-android.apk`, note: '已签名 APK，直接安装使用（免 root 支持 ICMP / MTR / LAN 扫描）', icon: Smartphone },
  { name: 'iOS (无签名 IPA)', file: `NetPulse-${CLIENT_VERSION}-ios-unsigned.ipa`, note: '支持 Sideloadly / AltStore / SideStore 自签安装', icon: Smartphone },
  { name: 'NetPulse CLI (命令行)', file: `netpulse-cli-${CLIENT_VERSION}-linux-x86_64-musl.tar.gz`, note: '单文件静态二进制，支持 Windows / macOS / Linux (x64 & arm64) 服务端打流与交互终端', icon: Terminal },
];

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
  const { navigate } = useApp();
  const [runtime, setRuntime] = useState<RuntimeInfo | null>(null);

  useEffect(() => {
    if (!native) return;
    void nativeBridge.getRuntimeInfo().then(setRuntime).catch(() => {});
  }, [native]);

  const versionText = runtime?.appVersion ? `v${runtime.appVersion}` : CLIENT_VERSION;

  return (
    <div className="stack">
      <PageHeader
        title={native ? '本机已解锁能力与多平台分发' : '客户端专属能力与下载'}
        subtitle={
          native
            ? `当前运行 NetPulse ${versionText} 原生桌面/移动客户端${runtime ? `（${runtime.os}/${runtime.arch}）` : ''}，全部底层网络诊断能力已在本机直接解锁可用`
            : `NetPulse ${CLIENT_VERSION} 开源跨平台原生客户端，提供浏览器沙盒无法访问的底层网络诊断能力`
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

      <div className="section-header">
        <div>
          <h2 className="section-title">{native ? '其他设备与命令行版 (CLI) 分发包' : '多平台客户端与命令行版下载'}</h2>
          <div className="section-sub">方便在手机、macOS / Linux 笔记本或远端打流服务器上部署同一套 NetPulse 工具链</div>
        </div>
      </div>

      <div className="grid-3">
        {PLATFORMS.map((p) => {
          const Icon = p.icon;
          return (
            <div key={p.name} className="card" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
              <div className="row" style={{ gap: 8 }}>
                <span className="tool-icon accent"><Icon size={18} /></span>
                <strong style={{ fontSize: 13.5 }}>{p.name}</strong>
              </div>
              <div className="mono" style={{ fontSize: 11, color: 'var(--muted)', wordBreak: 'break-all' }}>{p.file}</div>
              <div style={{ fontSize: 12, color: 'var(--ink-2)', flex: 1 }}>{p.note}</div>
              <a href={RELEASES_URL} target="_blank" rel="noreferrer" className="btn btn-cta btn-sm">
                <Download size={13} />
                前往 Release 下载
              </a>
            </div>
          );
        })}
      </div>
    </div>
  );
};

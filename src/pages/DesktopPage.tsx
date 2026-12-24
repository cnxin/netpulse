import React from 'react';
import { Download, ExternalLink, Laptop, Lock, Smartphone } from 'lucide-react';
import { CLIENT_VERSION, DESKTOP_ONLY_FEATURES, RELEASES_URL, REPO_URL } from '../data/tools';
import { Banner, PageHeader, Pill } from '../components/ui';

const PLATFORMS = [
  { name: 'Windows (x64)', file: `NetPulse-${CLIENT_VERSION}-windows-x64.zip`, note: '绿色免安装包，解压运行 NetPulse.exe', icon: Laptop },
  { name: 'macOS (Apple Silicon)', file: `NetPulse-${CLIENT_VERSION}-macos-arm64.zip`, note: '已启用 Hardened Runtime（Ad-hoc 签名未公证），推荐先用 gh attestation verify 校验源码溯源或自行编译', icon: Laptop },
  { name: 'Android', file: `NetPulse-${CLIENT_VERSION}-android.apk`, note: '安装包，直接安装使用（免 root）', icon: Smartphone },
  { name: 'iOS (无签名 IPA)', file: `NetPulse-${CLIENT_VERSION}-ios-unsigned.ipa`, note: '需 Sideloadly / AltStore / SideStore 自签', icon: Smartphone },
];

export const DesktopPage: React.FC = () => (
  <div className="stack">
    <PageHeader
      title="客户端专属能力与下载"
      subtitle={`NetPulse ${CLIENT_VERSION} 开源跨平台客户端（Flutter），提供浏览器沙盒无法访问的底层网络诊断能力`}
      actions={
        <a href={REPO_URL} target="_blank" rel="noreferrer" className="btn btn-sm">
          <ExternalLink size={13} />
          GitHub 仓库
        </a>
      }
    />

    <div className="grid-4">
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

    <Banner tone="accent">
      提示：如果你只需要在网页里执行<strong>真实 ICMP Ping 与任意端口 TCPing</strong>，也可以直接前往「连通诊断 → 本机伴侣桥接」，下载单文件 <span className="mono">netpulse-agent.mjs</span>（Node.js 18+）运行在本地 <span className="mono">127.0.0.1</span>。
    </Banner>

    <div className="section-header">
      <div>
        <h2 className="section-title">为什么以下功能仅在客户端提供？</h2>
        <div className="section-sub">浏览器为保护用户隐私与内网安全，严格禁止网页访问底层套接字与本地网络接口</div>
      </div>
    </div>

    <div className="card card-tight">
      <div className="table-wrap">
        <table className="np-table">
          <thead>
            <tr>
              <th>功能</th>
              <th>能力说明</th>
              <th>浏览器限制原因</th>
            </tr>
          </thead>
          <tbody>
            {DESKTOP_ONLY_FEATURES.map((f) => (
              <tr key={f.title}>
                <td style={{ fontWeight: 600, whiteSpace: 'nowrap' }}>
                  <span className="row" style={{ gap: 6 }}>
                    <Lock size={13} style={{ color: 'var(--muted)' }} />
                    {f.title}
                  </span>
                </td>
                <td style={{ color: 'var(--ink-2)' }}>{f.subtitle}</td>
                <td><Pill sq>{f.reason}</Pill></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  </div>
);

import React, { useEffect, useMemo, useRef, useState } from 'react';
import { Activity, CornerDownLeft, Download, Home, LayoutGrid, Search } from 'lucide-react';
import { CODEC_TABS, WEB_TOOLS } from '../data/tools';
import { useApp } from '../context/AppContext';
import { isTauriNative } from '../services/nativeBridge';
import { ToolGlyph } from './ui';

interface PaletteAction {
  key: string;
  title: string;
  subtitle: string;
  badge?: string;
  icon: React.ReactNode;
  run: () => void;
}

export const CommandPalette: React.FC = () => {
  const { paletteOpen, setPaletteOpen, navigate } = useApp();
  const [q, setQ] = useState('');
  const [idx, setIdx] = useState(0);
  const inputRef = useRef<HTMLInputElement | null>(null);

  useEffect(() => {
    if (paletteOpen) {
      setQ('');
      setIdx(0);
      window.setTimeout(() => inputRef.current?.focus(), 20);
    }
  }, [paletteOpen]);

  const actions = useMemo<PaletteAction[]>(() => {
    const raw = q.trim();
    const low = raw.toLowerCase();
    const list: PaletteAction[] = [];

    if (raw) {
      const isCidr = /^\d{1,3}(\.\d{1,3}){3}\/\d{1,2}$/.test(raw);
      const isIpv4 = /^\d{1,3}(\.\d{1,3}){3}$/.test(raw);
      const isMac = /^([0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}$/.test(raw) || /^([0-9a-fA-F]{4}\.){2}[0-9a-fA-F]{4}$/.test(raw);
      const isTs = /^\d{10}$/.test(raw) || /^\d{13}$/.test(raw);
      const isDomain = /^[a-zA-Z0-9-]+\.[a-zA-Z]{2,}$/.test(raw);

      if (isCidr) {
        list.push({
          key: 'intent-cidr',
          title: `子网掩码计算：${raw}`,
          subtitle: '识别为 CIDR 网段，直接计算掩码与可用范围',
          badge: '直达',
          icon: <ToolGlyph id="subnet" size={16} />,
          run: () => navigate('/tools/subnet', { query: raw }),
        });
      }
      if (isIpv4) {
        list.push({
          key: 'intent-ip-probe',
          title: `Ping / TCPing 探测：${raw}`,
          subtitle: '进入访客本机连通诊断',
          badge: '直达',
          icon: <Activity size={16} />,
          run: () => navigate('/probe', { query: raw }),
        });
        list.push({
          key: 'intent-ip-geo',
          title: `查询 IP 归属地：${raw}`,
          subtitle: '查看运营商、ASN 与地区',
          badge: '直达',
          icon: <ToolGlyph id="ip-geo" size={16} />,
          run: () => navigate('/tools/ip-geo', { query: raw }),
        });
      }
      if (isMac) {
        list.push({
          key: 'intent-mac',
          title: `MAC 格式与厂商查询：${raw}`,
          subtitle: '识别为 MAC 地址，离线匹配 OUI 厂商',
          badge: '直达',
          icon: <ToolGlyph id="converter" size={16} />,
          run: () => navigate('/tools/converter', { query: raw }),
        });
      }
      if (isTs) {
        list.push({
          key: 'intent-ts',
          title: `转换时间戳：${raw}`,
          subtitle: '转为本地时间与 UTC 日期',
          badge: '直达',
          icon: <ToolGlyph id="codec" size={16} />,
          run: () => navigate('/tools/codec/time', { query: raw }),
        });
      }
      if (isDomain) {
        list.push({
          key: 'intent-dns',
          title: `DNS 多源对比：${raw}`,
          subtitle: '并发查询阿里 / 腾讯 / Cloudflare / Google DoH',
          badge: '直达',
          icon: <ToolGlyph id="dns" size={16} />,
          run: () => navigate('/tools/dns', { query: raw }),
        });
        list.push({
          key: 'intent-probe',
          title: `Ping / 连通探测：${raw}`,
          subtitle: '进入访客本机连通诊断',
          badge: '直达',
          icon: <Activity size={16} />,
          run: () => navigate('/probe', { query: raw }),
        });
      }
    }

    const native = isTauriNative();
    const pages: PaletteAction[] = [
      { key: 'p-home', title: native ? '网络概览' : '概览与 IPv6', subtitle: '公网双栈检测、内网网关与常用固定工具', icon: <Home size={16} />, run: () => navigate('/') },
      { key: 'p-probe', title: '连通诊断（Ping / TCPing / MTR）', subtitle: native ? '本机直连真 ICMP、任意端口 TCPing 与持续实时 MTR' : '浏览器直连探测 / 本机伴侣真 ICMP·TCPing / 命令生成', icon: <Activity size={16} />, run: () => navigate('/probe') },
      { key: 'p-toolbox', title: '全部工具箱', subtitle: `按模块浏览 ${WEB_TOOLS.length} 个网络与运维工具`, icon: <LayoutGrid size={16} />, run: () => navigate('/toolbox') },
      {
        key: 'p-desktop',
        title: native ? '本机已解锁能力 & 多平台包下载' : '客户端专属 & 下载',
        subtitle: native ? '查看已解锁底层能力直达入口，以及手机 / Linux / CLI 分发包' : '局域网扫描、Wi-Fi 信道、原生 MTR 与抓包',
        icon: <Download size={16} />,
        run: () => navigate('/desktop'),
      },
    ];
    for (const p of pages) {
      if (!low || p.title.toLowerCase().includes(low) || p.subtitle.toLowerCase().includes(low)) list.push(p);
    }

    for (const t of WEB_TOOLS) {
      const hit =
        !low ||
        t.title.toLowerCase().includes(low) ||
        t.subtitle.toLowerCase().includes(low) ||
        t.keywords.some((k) => k.toLowerCase().includes(low));
      if (hit) {
        list.push({
          key: `t-${t.id}`,
          title: t.title,
          subtitle: t.subtitle,
          badge: t.modeLabel,
          icon: <ToolGlyph id={t.id} size={16} />,
          run: () => navigate(`/tools/${t.id}`),
        });
      }
    }

    if (low) {
      for (const c of CODEC_TABS) {
        if (c.label.toLowerCase().includes(low) || c.keywords.some((k) => k.toLowerCase().includes(low))) {
          list.push({
            key: `c-${c.id}`,
            title: `编码与加密 · ${c.label}`,
            subtitle: c.subtitle,
            badge: '子页签',
            icon: <ToolGlyph id="codec" size={16} />,
            run: () => navigate(`/tools/codec/${c.id}`),
          });
        }
      }
    }

    return list.slice(0, 12);
  }, [q, navigate]);

  useEffect(() => {
    setIdx(0);
  }, [q]);

  if (!paletteOpen) return null;

  const exec = (a: PaletteAction | undefined) => {
    if (!a) return;
    setPaletteOpen(false);
    a.run();
  };

  return (
    <div className="modal-backdrop" onClick={() => setPaletteOpen(false)}>
      <div className="palette" onClick={(e) => e.stopPropagation()} role="dialog" aria-modal="true" aria-label="快捷命令面板">
        <div className="palette-head">
          <Search size={16} style={{ color: 'var(--muted)' }} />
          <input
            ref={inputRef}
            value={q}
            onChange={(e) => setQ(e.target.value)}
            placeholder="搜索工具，或直接输入 IP / CIDR / 域名 / MAC / 时间戳 / md5..."
            onKeyDown={(e) => {
              if (e.key === 'ArrowDown') {
                e.preventDefault();
                setIdx((i) => (actions.length ? (i + 1) % actions.length : 0));
              } else if (e.key === 'ArrowUp') {
                e.preventDefault();
                setIdx((i) => (actions.length ? (i - 1 + actions.length) % actions.length : 0));
              } else if (e.key === 'Enter') {
                e.preventDefault();
                exec(actions[idx]);
              }
            }}
          />
          <span className="pill sq mono">ESC</span>
        </div>
        <div className="palette-list">
          {actions.length === 0 ? (
            <div className="empty-state" style={{ padding: '24px 12px' }}>
              没有匹配的工具或快捷命令
            </div>
          ) : (
            actions.map((a, i) => (
              <button
                key={a.key}
                type="button"
                className={`palette-item${i === idx ? ' selected' : ''}`}
                onMouseEnter={() => setIdx(i)}
                onClick={() => exec(a)}
              >
                <span className="tool-icon accent" style={{ width: 30, height: 30, borderRadius: 8 }}>
                  {a.icon}
                </span>
                <span style={{ flex: 1, minWidth: 0 }}>
                  <div style={{ fontSize: 13, fontWeight: 600 }}>{a.title}</div>
                  <div style={{ fontSize: 11.5, color: 'var(--muted)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                    {a.subtitle}
                  </div>
                </span>
                {a.badge && <span className="pill sq">{a.badge}</span>}
                {i === idx && <CornerDownLeft size={13} style={{ color: 'var(--accent)' }} />}
              </button>
            ))
          )}
        </div>
        <div className="palette-foot">
          <span>↑↓ 切换 · Enter 打开</span>
          <span>智能识别 IP / CIDR / 域名 / MAC / 时间戳</span>
        </div>
      </div>
    </div>
  );
};

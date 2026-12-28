import React, { useEffect, useMemo, useRef, useState } from 'react';
import { Command } from 'cmdk';
import {
  Activity,
  CornerDownLeft,
  Download,
  Eye,
  EyeOff,
  Home,
  LayoutGrid,
  Moon,
  Plus,
  Puzzle,
  Search,
  Server,
  Settings,
  Sun,
} from 'lucide-react';
import { CODEC_TABS, WEB_TOOLS } from '../data/tools';
import { useApp } from '../context/AppContext';
import { usePlugins } from '../context/PluginContext';
import { isTauriNative } from '../services/nativeBridge';
import { readStorage } from '../utils/format';
import { ToolGlyph } from './ui';

interface IntentAction {
  key: string;
  title: string;
  subtitle: string;
  icon: React.ReactNode;
  run: () => void;
}

interface StoredAssetLite {
  id: string;
  name: string;
  ip: string;
  vendor?: string;
  group?: string;
  mgmtPort?: number;
}

export const CommandPalette: React.FC = () => {
  const {
    paletteOpen,
    setPaletteOpen,
    navigate,
    openNewTab,
    openTabs,
    activeTabId,
    tabActivities,
    activateTab,
    theme,
    toggleTheme,
    privacy,
    togglePrivacy,
    toast,
  } = useApp();
  const [search, setSearch] = useState('');
  const { enabledUiExtensions, isToolEnabled } = usePlugins();
  const visibleTools = useMemo(() => WEB_TOOLS.filter((t) => isToolEnabled(t.id)), [isToolEnabled]);
  const inputRef = useRef<HTMLInputElement | null>(null);
  const native = isTauriNative();

  useEffect(() => {
    if (paletteOpen) {
      setSearch('');
      window.setTimeout(() => inputRef.current?.focus(), 20);
    }
  }, [paletteOpen]);

  const savedAssets = useMemo<StoredAssetLite[]>(() => {
    if (!paletteOpen) return [];
    const list = readStorage<StoredAssetLite[]>('np_v3_device_assets_v1', []);
    return Array.isArray(list) ? list.slice(0, 40) : [];
  }, [paletteOpen]);

  const intents = useMemo<IntentAction[]>(() => {
    const raw = search.trim();
    if (!raw) return [];
    const list: IntentAction[] = [];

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
        icon: <ToolGlyph id="subnet" size={16} />,
        run: () => navigate('/tools/subnet', { query: raw }),
      });
    }
    if (isIpv4) {
      list.push({
        key: 'intent-ip-probe',
        title: `Ping / TCPing / MTR 探测：${raw}`,
        subtitle: native ? '进入原生 ICMP / TCPing / MTR 连通诊断' : '进入访客本机连通诊断',
        icon: <Activity size={16} />,
        run: () => navigate('/probe', { query: raw }),
      });
      list.push({
        key: 'intent-ip-geo',
        title: `查询 IP 归属地：${raw}`,
        subtitle: '查看运营商、ASN 与地区',
        icon: <ToolGlyph id="ip-geo" size={16} />,
        run: () => navigate('/tools/ip-geo', { query: raw }),
      });
    }
    if (isMac) {
      list.push({
        key: 'intent-mac',
        title: `MAC 格式与厂商查询：${raw}`,
        subtitle: '识别为 MAC 地址，离线匹配 OUI 厂商',
        icon: <ToolGlyph id="converter" size={16} />,
        run: () => navigate('/tools/converter', { query: raw }),
      });
    }
    if (isTs) {
      list.push({
        key: 'intent-ts',
        title: `转换时间戳：${raw}`,
        subtitle: '转为本地时间与 UTC 日期',
        icon: <ToolGlyph id="codec" size={16} />,
        run: () => navigate('/tools/codec/time', { query: raw }),
      });
    }
    if (isDomain) {
      list.push({
        key: 'intent-dns',
        title: `DNS 多源对比：${raw}`,
        subtitle: '并发查询阿里 / 腾讯 / Cloudflare / Google DoH',
        icon: <ToolGlyph id="dns" size={16} />,
        run: () => navigate('/tools/dns', { query: raw }),
      });
      list.push({
        key: 'intent-probe',
        title: `Ping / 连通探测：${raw}`,
        subtitle: native ? '进入原生连通诊断与 MTR' : '进入访客本机连通诊断',
        icon: <Activity size={16} />,
        run: () => navigate('/probe', { query: raw }),
      });
    }
    return list;
  }, [search, navigate, native]);

  if (!paletteOpen) return null;

  const exec = (fn: () => void) => {
    setPaletteOpen(false);
    fn();
  };

  return (
    <div className="np-cmdk-backdrop" onClick={() => setPaletteOpen(false)}>
      <div className="np-cmdk-root" onClick={(e) => e.stopPropagation()} role="dialog" aria-modal="true" aria-label="快捷命令面板">
        <Command label="NetPulse 智能命令面板" loop>
          <div className="np-cmdk-head">
            <Search size={16} style={{ color: 'var(--accent)' }} />
            <Command.Input
              ref={inputRef}
              value={search}
              onValueChange={setSearch}
              placeholder="搜工具、已开标签、设备资产，或输入 IP / CIDR / 域名 / MAC / 时间戳..."
            />
            <span className="pill sq mono">ESC</span>
          </div>

          <Command.List className="np-cmdk-list">
            {intents.length === 0 && (
              <Command.Empty>没有匹配的工具、标签或资产，试试输入 IP、CIDR、域名或工具名</Command.Empty>
            )}

            {intents.length > 0 && (
              <>
                <Command.Group heading="⚡ 智能识别直达" forceMount>
                  {intents.map((it) => (
                    <Command.Item key={it.key} value={`${it.key} ${search}`} forceMount onSelect={() => exec(it.run)}>
                      <span className="tool-icon ok" style={{ width: 30, height: 30, borderRadius: 8 }}>
                        {it.icon}
                      </span>
                      <span style={{ flex: 1, minWidth: 0 }}>
                        <div style={{ fontSize: 13, fontWeight: 600 }}>{it.title}</div>
                        <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>{it.subtitle}</div>
                      </span>
                      <span className="pill ok sq">直达</span>
                      <CornerDownLeft size={13} style={{ color: 'var(--accent)' }} />
                    </Command.Item>
                  ))}
                </Command.Group>
                <Command.Separator />
              </>
            )}

            {openTabs.length > 1 && (
              <>
                <Command.Group heading={`🟢 已打开的工作台标签 (${openTabs.length})`}>
                  {openTabs.map((t, idx) => {
                    const act = tabActivities[t.id];
                    const isCur = t.id === activeTabId;
                    return (
                      <Command.Item
                        key={t.id}
                        value={`标签 tab ${t.title} ${t.path} ${act?.label ?? ''}`}
                        onSelect={() => exec(() => activateTab(t.id))}
                      >
                        <span className={`tool-icon ${act?.active ? 'ok' : 'accent'}`} style={{ width: 30, height: 30, borderRadius: 8 }}>
                          <ToolGlyph id={t.iconId || 'toolbox'} size={15} />
                        </span>
                        <span style={{ flex: 1, minWidth: 0 }}>
                          <div style={{ fontSize: 13, fontWeight: 600 }}>
                            {t.title}
                            {isCur ? '（当前）' : ''}
                          </div>
                          <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                            {act?.active ? `后台运行中 · ${act.label || '保持会话'}` : `Alt+${idx + 1} 快速切换`}
                          </div>
                        </span>
                        <span className={`pill sq${act?.active ? ' ok' : ''}`}>{act?.active ? act.label || '活跃' : '切标签'}</span>
                      </Command.Item>
                    );
                  })}
                </Command.Group>
                <Command.Separator />
              </>
            )}

            {savedAssets.length > 0 && (
              <>
                <Command.Group heading="🖥️ 设备资产快捷联动">
                  {savedAssets.map((a) => (
                    <Command.Item
                      key={a.id}
                      value={`资产 设备 asset ${a.name} ${a.ip} ${a.vendor ?? ''} ${a.group ?? ''}`}
                      onSelect={() => exec(() => navigate('/probe', { query: a.ip }))}
                    >
                      <span className="tool-icon warn" style={{ width: 30, height: 30, borderRadius: 8 }}>
                        <Server size={15} />
                      </span>
                      <span style={{ flex: 1, minWidth: 0 }}>
                        <div style={{ fontSize: 13, fontWeight: 600 }}>
                          {a.name} · <span className="mono">{a.ip}</span>
                        </div>
                        <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                          {[a.vendor, a.group, a.mgmtPort ? `端口 ${a.mgmtPort}` : ''].filter(Boolean).join(' · ') || '点击直接发起连通诊断'}
                        </div>
                      </span>
                      <span className="pill warn sq">诊断</span>
                    </Command.Item>
                  ))}
                </Command.Group>
                <Command.Separator />
              </>
            )}

            <Command.Group heading="快捷系统动作">
              <Command.Item value="新建独立标签页 new tab 工作台" onSelect={() => exec(() => openNewTab('/new-tab'))}>
                <span className="tool-icon accent" style={{ width: 30, height: 30, borderRadius: 8 }}>
                  <Plus size={15} />
                </span>
                <span style={{ flex: 1 }}>
                  <div style={{ fontSize: 13, fontWeight: 600 }}>新建自由标签页</div>
                  <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>独立 Keep-Alive 工作台实例，支持并开多终端/MTR</div>
                </span>
                <span className="pill sq mono">⌘T</span>
              </Command.Item>
              <Command.Item
                value="切换主题 深色 浅色 theme dark light"
                onSelect={() =>
                  exec(() => {
                    toggleTheme();
                    toast(`已切换为${theme === 'light' ? '深色监控' : '浅色极简'}主题`);
                  })
                }
              >
                <span className="tool-icon violet" style={{ width: 30, height: 30, borderRadius: 8 }}>
                  {theme === 'light' ? <Moon size={15} /> : <Sun size={15} />}
                </span>
                <span style={{ flex: 1 }}>
                  <div style={{ fontSize: 13, fontWeight: 600 }}>切换为{theme === 'light' ? '深色监控' : '浅色极简'}主题</div>
                  <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>双主题即时生效</div>
                </span>
                <span className="pill sq">系统</span>
              </Command.Item>
              <Command.Item
                value="隐私脱敏 隐藏IP privacy mask"
                onSelect={() =>
                  exec(() => {
                    togglePrivacy();
                    toast(privacy ? '已关闭隐私脱敏' : '已开启一键隐私脱敏');
                  })
                }
              >
                <span className="tool-icon warn" style={{ width: 30, height: 30, borderRadius: 8 }}>
                  {privacy ? <Eye size={15} /> : <EyeOff size={15} />}
                </span>
                <span style={{ flex: 1 }}>
                  <div style={{ fontSize: 13, fontWeight: 600 }}>{privacy ? '关闭隐私脱敏' : '开启一键隐私脱敏'}</div>
                  <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>截图或录屏时自动隐藏公网 IP 与归属地</div>
                </span>
                <span className="pill sq">安全</span>
              </Command.Item>
            </Command.Group>

            <Command.Separator />

            <Command.Group heading="主工作台">
              <Command.Item value="网络概览 IPv6 home overview" onSelect={() => exec(() => navigate('/'))}>
                <span className="tool-icon accent" style={{ width: 30, height: 30, borderRadius: 8 }}><Home size={15} /></span>
                <span style={{ flex: 1 }}>
                  <div style={{ fontSize: 13, fontWeight: 600 }}>{native ? '网络概览' : '概览与 IPv6'}</div>
                  <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>公网双栈检测、内网网关与常用固定工具</div>
                </span>
              </Command.Item>
              <Command.Item value="连通诊断 Ping TCPing MTR probe" onSelect={() => exec(() => navigate('/probe'))}>
                <span className="tool-icon accent" style={{ width: 30, height: 30, borderRadius: 8 }}><Activity size={15} /></span>
                <span style={{ flex: 1 }}>
                  <div style={{ fontSize: 13, fontWeight: 600 }}>连通诊断（Ping / TCPing / MTR）</div>
                  <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                    {native ? '本机直连真 ICMP、任意端口 TCPing 与持续实时 MTR' : '浏览器直连 / 本机伴侣真 ICMP·TCPing'}
                  </div>
                </span>
              </Command.Item>
              <Command.Item value="全部工具箱 toolbox all" onSelect={() => exec(() => navigate('/toolbox'))}>
                <span className="tool-icon accent" style={{ width: 30, height: 30, borderRadius: 8 }}><LayoutGrid size={15} /></span>
                <span style={{ flex: 1 }}>
                  <div style={{ fontSize: 13, fontWeight: 600 }}>全部工具箱 ({WEB_TOOLS.length})</div>
                  <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>按 6 大分类浏览全部网络与运维工具</div>
                </span>
              </Command.Item>
              <Command.Item value="扩展中心 插件市场 离线导入 plugin extensions" onSelect={() => exec(() => navigate('/extensions'))}>
                <span className="tool-icon accent" style={{ width: 30, height: 30, borderRadius: 8 }}><Puzzle size={15} /></span>
                <span style={{ flex: 1 }}>
                  <div style={{ fontSize: 13, fontWeight: 600 }}>扩展中心</div>
                  <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>管理官方扩展、订阅企业扩展源、导入 .nppkg 或热载本地开发扩展</div>
                </span>
              </Command.Item>
              {enabledUiExtensions.map((ext) => (
                <Command.Item
                  key={ext.id}
                  value={`${ext.name} ${ext.shortTitle} ${ext.id} ${ext.keywords.join(' ')} 扩展 plugin`}
                  onSelect={() => exec(() => navigate(ext.route!, { newTab: true }))}
                >
                  <span className="tool-icon accent" style={{ width: 30, height: 30, borderRadius: 8 }}><Puzzle size={15} /></span>
                  <span style={{ flex: 1 }}>
                    <div style={{ fontSize: 13, fontWeight: 600 }}>{ext.name}</div>
                    <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>{ext.description}</div>
                  </span>
                  <span className="pill sq">扩展</span>
                </Command.Item>
              ))}
              <Command.Item value="设置 更新 备份 settings update" onSelect={() => exec(() => navigate('/settings'))}>
                <span className="tool-icon accent" style={{ width: 30, height: 30, borderRadius: 8 }}><Settings size={15} /></span>
                <span style={{ flex: 1 }}>
                  <div style={{ fontSize: 13, fontWeight: 600 }}>设置与更新</div>
                  <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>配置备份导入导出、主题与自更新检查</div>
                </span>
              </Command.Item>
              {!native && (
                <Command.Item value="客户端专属下载 desktop client" onSelect={() => exec(() => navigate('/desktop'))}>
                  <span className="tool-icon accent" style={{ width: 30, height: 30, borderRadius: 8 }}><Download size={15} /></span>
                  <span style={{ flex: 1 }}>
                    <div style={{ fontSize: 13, fontWeight: 600 }}>客户端专属 &amp; 下载</div>
                    <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>局域网扫描、Wi-Fi 信道、原生 MTR 与抓包</div>
                  </span>
                </Command.Item>
              )}
            </Command.Group>

            <Command.Separator />

            <Command.Group heading={`全部工具 (${visibleTools.length})`}>
              {visibleTools.map((t) => (
                <Command.Item
                  key={t.id}
                  value={`${t.title} ${t.subtitle} ${t.keywords.join(' ')}`}
                  onSelect={() => exec(() => navigate(`/tools/${t.id}`))}
                >
                  <span className={`tool-icon ${t.tone}`} style={{ width: 30, height: 30, borderRadius: 8 }}>
                    <ToolGlyph id={t.id} size={15} />
                  </span>
                  <span style={{ flex: 1, minWidth: 0 }}>
                    <div style={{ fontSize: 13, fontWeight: 600 }}>{t.title}</div>
                    <div style={{ fontSize: 11.5, color: 'var(--muted)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                      {t.subtitle}
                    </div>
                  </span>
                  <span className="pill sq">{t.modeLabel}</span>
                </Command.Item>
              ))}
            </Command.Group>

            <Command.Separator />

            <Command.Group heading="编码与加密子页签">
              {CODEC_TABS.map((c) => (
                <Command.Item
                  key={c.id}
                  value={`编码 加密 ${c.label} ${c.subtitle} ${c.keywords.join(' ')}`}
                  onSelect={() => exec(() => navigate(`/tools/codec/${c.id}`))}
                >
                  <span className="tool-icon violet" style={{ width: 30, height: 30, borderRadius: 8 }}>
                    <ToolGlyph id="codec" size={15} />
                  </span>
                  <span style={{ flex: 1, minWidth: 0 }}>
                    <div style={{ fontSize: 13, fontWeight: 600 }}>编码与加密 · {c.label}</div>
                    <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>{c.subtitle}</div>
                  </span>
                  <span className="pill sq">子页签</span>
                </Command.Item>
              ))}
            </Command.Group>
          </Command.List>

          <div className="palette-foot">
            <span>↑↓ 循环切换 · Enter 打开 · ESC 关闭</span>
            <span>支持多标签 · 设备资产 · IP / CIDR / 域名 / MAC / 时间戳</span>
          </div>
        </Command>
      </div>
    </div>
  );
};

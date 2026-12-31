import React, { useCallback, useEffect, useMemo, useState } from 'react';
import { Activity, Cpu, Globe, Network, Pause, Play, Plus, Radio, RefreshCw, Route, Search, Shield, SlidersHorizontal, Trash2, Zap } from 'lucide-react';
import { OUI_VENDORS } from '../../data/reference';
import {
  isMobileNative,
  isTauriNative,
  nativeBridge,
  type ApplyIpProfileResult,
  type NativeSystemNetInfo,
  type RoutesAndPortsResult,
} from '../../services/nativeBridge';
import {
  buildOsIpSwitchCommands,
  BUILTIN_IP_PROFILES,
  validateNicIpProfile,
  type NicIpProfile,
} from '../../utils/ipProfiles';
import { readStorage, writeStorage } from '../../utils/format';
import { Banner, CopyButton, Copyable, PageHeader, Pill, StatBox } from '../../components/ui';
import { SubTabRail, type SubTabItem } from '../../components/SubTabRail';
import { useApp } from '../../context/AppContext';
import { useLiveTablePause } from '../../hooks/useLiveTablePause';

function ouiVendor(mac: string): string {
  const oui = mac.replace(/[^0-9A-Fa-f]/g, '').toUpperCase().slice(0, 6);
  return OUI_VENDORS[oui] ?? '未知厂商';
}

type SysTab = 'net' | 'profiles' | 'routes' | 'ports' | 'conns' | 'arp';
type ConnStateFilter = 'ALL' | 'ESTABLISHED' | 'CLOSE_WAIT' | 'TIME_WAIT' | 'SYN_SENT';

function isRoutableHost(addr: string): boolean {
  const clean = addr.trim().replace(/^\[|\]$/g, '');
  if (!clean || clean === '*' || clean === '0.0.0.0' || clean === '::' || clean === '127.0.0.1' || clean === '::1') {
    return false;
  }
  return true;
}

function connStateTone(state: string): 'ok' | 'warn' | 'err' | 'accent' | 'neutral' {
  const s = state.toUpperCase();
  if (s === 'ESTABLISHED') return 'ok';
  if (s === 'CLOSE_WAIT' || s === 'SYN_SENT' || s === 'SYN_RECV') return 'warn';
  if (s === 'CLOSED' || s === 'CLOSING') return 'err';
  if (s.startsWith('FIN_WAIT') || s === 'TIME_WAIT' || s === 'LAST_ACK') return 'neutral';
  return 'accent';
}

const STORAGE_IP_PROFILES = 'np_v3_custom_ip_profiles_v1';

export const SysInfoPage: React.FC = () => {
  const { toast, navigate } = useApp();
  const native = isTauriNative();
  const mobileNative = isMobileNative();
  const [tab, setTab] = useState<SysTab>(() => (native ? 'net' : 'profiles'));
  const [info, setInfo] = useState<NativeSystemNetInfo | null>(null);
  const [rp, setRp] = useState<RoutesAndPortsResult | null>(null);
  const [filter, setFilter] = useState('');
  const [connStateFilter, setConnStateFilter] = useState<ConnStateFilter>('ALL');
  const [autoRefreshConns, setAutoRefreshConns] = useState(true);
  const connPause = useLiveTablePause();
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  // NIC IP profile switcher state (works in both Desktop native and Web preview)
  const [customProfiles, setCustomProfiles] = useState<NicIpProfile[]>(() =>
    readStorage<NicIpProfile[]>(STORAGE_IP_PROFILES, []),
  );
  const allProfiles = useMemo(() => [...BUILTIN_IP_PROFILES, ...customProfiles], [customProfiles]);
  const [selectedProfileId, setSelectedProfileId] = useState<string>(BUILTIN_IP_PROFILES[1].id);
  const [targetIface, setTargetIface] = useState<string>('Ethernet');
  const [applying, setApplying] = useState(false);
  const [applyRes, setApplyRes] = useState<ApplyIpProfileResult | null>(null);
  const [showAddForm, setShowAddForm] = useState(false);
  const [newName, setNewName] = useState('');
  const [newNote, setNewNote] = useState('');
  const [newIp, setNewIp] = useState('192.168.10.100');
  const [newMask, setNewMask] = useState('255.255.255.0');
  const [newGw, setNewGw] = useState('192.168.10.1');
  const [newDns1, setNewDns1] = useState('223.5.5.5');

  const load = useCallback(async () => {
    if (!native) return;
    setLoading(true);
    setError(null);
    try {
      const [sysRes, rpRes] = await Promise.all([
        nativeBridge.systemInfo(),
        nativeBridge.routesAndPorts(),
      ]);
      setInfo(sysRes);
      setRp(rpRes);
      const firstNonLo = sysRes.interfaces.find((x) => !x.isLoopback);
      if (firstNonLo) {
        setTargetIface((prev) => (prev === 'Ethernet' ? firstNonLo.name : prev));
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setLoading(false);
    }
  }, [native]);

  useEffect(() => {
    void load();
  }, [load]);

  // Silent 3s auto-refresh for Active Connections tab; freezes cleanly while hovering or holding Ctrl
  useEffect(() => {
    if (!native || tab !== 'conns' || !autoRefreshConns || connPause.paused) return;
    let alive = true;
    const timer = window.setInterval(() => {
      void nativeBridge
        .routesAndPorts()
        .then((nextRp) => {
          if (alive) setRp(nextRp);
        })
        .catch(() => {});
    }, 3000);
    return () => {
      alive = false;
      window.clearInterval(timer);
    };
  }, [native, tab, autoRefreshConns, connPause.paused]);

  const kw = filter.trim().toLowerCase();

  const filteredRoutes = useMemo(() => {
    if (!rp) return [];
    if (!kw) return rp.routes;
    return rp.routes.filter(
      (r) =>
        r.destination.toLowerCase().includes(kw) ||
        r.gateway.toLowerCase().includes(kw) ||
        r.interface.toLowerCase().includes(kw) ||
        r.netmask.toLowerCase().includes(kw),
    );
  }, [rp, kw]);

  const filteredPorts = useMemo(() => {
    if (!rp) return [];
    if (!kw) return rp.listeningPorts;
    return rp.listeningPorts.filter(
      (p) =>
        String(p.port).includes(kw) ||
        p.localAddr.toLowerCase().includes(kw) ||
        p.processName.toLowerCase().includes(kw) ||
        p.proto.toLowerCase().includes(kw) ||
        String(p.pid ?? '').includes(kw),
    );
  }, [rp, kw]);

  const activeConnections = useMemo(() => rp?.activeConnections ?? [], [rp]);

  const connStateCounts = useMemo(() => {
    const counts = { ALL: activeConnections.length, ESTABLISHED: 0, CLOSE_WAIT: 0, TIME_WAIT: 0, SYN_SENT: 0 };
    for (const c of activeConnections) {
      const s = c.state.toUpperCase();
      if (s === 'ESTABLISHED') counts.ESTABLISHED += 1;
      else if (s === 'CLOSE_WAIT') counts.CLOSE_WAIT += 1;
      else if (s === 'TIME_WAIT') counts.TIME_WAIT += 1;
      else if (s === 'SYN_SENT' || s === 'SYN_RECV') counts.SYN_SENT += 1;
    }
    return counts;
  }, [activeConnections]);

  const filteredConns = useMemo(() => {
    return activeConnections.filter((c) => {
      if (connStateFilter !== 'ALL') {
        const s = c.state.toUpperCase();
        if (connStateFilter === 'SYN_SENT') {
          if (s !== 'SYN_SENT' && s !== 'SYN_RECV') return false;
        } else if (s !== connStateFilter) {
          return false;
        }
      }
      if (!kw) return true;
      return (
        c.localAddr.toLowerCase().includes(kw) ||
        String(c.localPort).includes(kw) ||
        c.remoteAddr.toLowerCase().includes(kw) ||
        String(c.remotePort).includes(kw) ||
        c.state.toLowerCase().includes(kw) ||
        c.processName.toLowerCase().includes(kw) ||
        String(c.pid ?? '').includes(kw)
      );
    });
  }, [activeConnections, connStateFilter, kw]);

  const filteredArp = useMemo(() => {
    if (!info) return [];
    if (!kw) return info.arpEntries;
    return info.arpEntries.filter(
      (a) =>
        a.ip.toLowerCase().includes(kw) ||
        a.mac.toLowerCase().includes(kw) ||
        ouiVendor(a.mac).toLowerCase().includes(kw),
    );
  }, [info, kw]);

  const primaryIface = useMemo(() => {
    if (!info?.primaryIpv4) return null;
    return info.interfaces.find((iface) => iface.ipv4 === info.primaryIpv4) ?? null;
  }, [info]);

  const selectedProfile = useMemo(
    () => allProfiles.find((p) => p.id === selectedProfileId) ?? allProfiles[0],
    [allProfiles, selectedProfileId],
  );
  const profileValidationErr = useMemo(
    () => validateNicIpProfile(targetIface, selectedProfile),
    [targetIface, selectedProfile],
  );
  const osCommands = useMemo(
    () => buildOsIpSwitchCommands(targetIface, selectedProfile),
    [targetIface, selectedProfile],
  );

  const saveCustomProfile = () => {
    const cleanName = newName.trim();
    if (!cleanName) {
      toast('请填写方案名称');
      return;
    }
    const candidate: NicIpProfile = {
      id: `custom_${Date.now()}`,
      name: cleanName,
      note: newNote.trim() || '自定义机房调试方案',
      mode: 'static',
      ip: newIp.trim(),
      mask: newMask.trim(),
      gateway: newGw.trim(),
      dns1: newDns1.trim(),
      dns2: '',
    };
    const err = validateNicIpProfile(targetIface || 'Ethernet', candidate);
    if (err) {
      toast(err);
      return;
    }
    const next = [...customProfiles, candidate];
    setCustomProfiles(next);
    writeStorage(STORAGE_IP_PROFILES, next);
    setSelectedProfileId(candidate.id);
    setShowAddForm(false);
    setNewName('');
    setNewNote('');
    toast(`已保存自定义 IP 方案「${candidate.name}」`);
  };

  const deleteCustomProfile = (id: string) => {
    const next = customProfiles.filter((p) => p.id !== id);
    setCustomProfiles(next);
    writeStorage(STORAGE_IP_PROFILES, next);
    if (selectedProfileId === id) setSelectedProfileId(BUILTIN_IP_PROFILES[0].id);
    toast('已删除自定义方案');
  };

  const applyProfileNative = async () => {
    if (!native || profileValidationErr) return;
    setApplying(true);
    setApplyRes(null);
    try {
      const res = await nativeBridge.applyIpProfile({
        interfaceName: targetIface.trim(),
        mode: selectedProfile.mode,
        ip: selectedProfile.ip || undefined,
        mask: selectedProfile.mask || undefined,
        gateway: selectedProfile.gateway || undefined,
        dns1: selectedProfile.dns1 || undefined,
        dns2: selectedProfile.dns2 || undefined,
      });
      setApplyRes(res);
      if (res.ok) {
        toast(res.message);
        void load();
      }
    } catch (e) {
      setApplyRes({
        ok: false,
        message: e instanceof Error ? e.message : String(e),
        commandSummary: '',
        requiresElevation: false,
      });
    } finally {
      setApplying(false);
    }
  };

  const isOnLinkGateway = (gw: string) =>
    gw.includes('链路上') || gw.includes('直连') || gw.toLowerCase().includes('on-link') || gw.startsWith('link#');

  const sysTabItems = useMemo<SubTabItem<SysTab>[]>(() => {
    const list: SubTabItem<SysTab>[] = [
      {
        id: 'net',
        label: '网卡与代理',
        description: '本机全部 IPv4/IPv6、MAC 地址、DNS 与系统代理',
        keywords: ['nic', 'interface', 'proxy', 'dns', '网卡', '代理'],
        icon: <Network size={13} />,
        badge: info?.interfaces.length ?? 0,
      },
    ];
    if (!mobileNative) {
      list.push({
        id: 'profiles',
        label: 'IP 方案切换',
        description: '机房现场静态 IP 与 DHCP 预设方案一键切换',
        keywords: ['profile', 'static', 'dhcp', 'ip', '方案', '切换'],
        icon: <SlidersHorizontal size={13} />,
        badge: allProfiles.length,
      });
    }
    list.push(
      {
        id: 'routes',
        label: '路由表',
        description: '本机完整内核路由条目、出接口与跃点数',
        keywords: ['route', 'gateway', 'metric', '路由表', '网关'],
        icon: <Route size={13} />,
        badge: rp?.routes.length ?? 0,
      },
      {
        id: 'ports',
        label: '监听端口与进程',
        description: 'TCP/UDP 监听端口及对应 PID 与进程名',
        keywords: ['port', 'listen', 'pid', 'process', '端口', '进程'],
        icon: <Radio size={13} />,
        badge: rp?.listeningPorts.length ?? 0,
      },
      {
        id: 'conns',
        label: '活跃连接',
        description: '实时外部会话状态（ESTABLISHED / TIME_WAIT 等）',
        keywords: ['connection', 'socket', 'tcp', 'established', '活跃连接'],
        icon: <Activity size={13} />,
        badge: activeConnections.length,
      },
      {
        id: 'arp',
        label: 'ARP 邻接表',
        description: '同网段已知 IP ↔ MAC 缓存映射与厂商 OUI',
        keywords: ['arp', 'mac', 'oui', 'neighbor', '邻接表'],
        icon: <Cpu size={13} />,
        badge: info?.arpEntries.length ?? 0,
      },
    );
    return list;
  }, [info, mobileNative, allProfiles.length, rp, activeConnections.length]);

  return (
    <div className="stack">
      <PageHeader
        title="本机网络、路由与 IP 方案切换"
        subtitle="读取本机网卡/默认网关/完整路由表/监听端口/ARP，并支持机房调试静态 IP 与 DHCP 预设方案一键切换"
        back
        badge={<Pill tone={native ? 'ok' : 'accent'}>{native ? '本地直连' : 'Web 方案命令模式'}</Pill>}
        actions={
          native ? (
            <button type="button" className="btn btn-sm" onClick={() => void load()} disabled={loading}>
              <RefreshCw size={13} className={loading ? 'spin' : ''} />
              刷新全部
            </button>
          ) : undefined
        }
      />

      {!native && (
        <Banner tone="accent">
          当前为 Web 预览：本机网卡/路由/端口实时枚举需在桌面客户端运行，下方「网卡 IP 方案切换」已可直接管理预设方案并一键生成 Windows / macOS / Linux 切 IP 命令。
        </Banner>
      )}
      {error && <Banner tone="err">{error}</Banner>}

      {info && (
        <>
          <div className="grid-4">
            <StatBox
              label="主机 / 系统"
              value={
                <span style={{ display: 'block', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }} title={info.hostname}>
                  {info.hostname}
                </span>
              }
              sub={`${info.os} / ${info.arch}`}
            />
            <StatBox
              label="主内网 IPv4"
              value={info.primaryIpv4 ? <Copyable value={info.primaryIpv4} label="已复制主内网 IPv4" /> : '—'}
              sub={
                info.primaryCidr ? (
                  <>
                    <span style={{ fontFamily: 'var(--font-sans)' }}>网段</span>
                    <Copyable value={info.primaryCidr} label="已复制内网 CIDR" />
                  </>
                ) : undefined
              }
              tone="ok"
            />
            <StatBox
              label="默认网关"
              value={info.defaultGateway ? <Copyable value={info.defaultGateway} label="已复制默认网关" /> : '—'}
              sub={
                info.dnsServers && info.dnsServers.length > 0
                  ? `DNS ${info.dnsServers.slice(0, 2).join(', ')}`
                  : primaryIface
                    ? `出接口 ${primaryIface.name}`
                    : undefined
              }
              tone="accent"
            />
            <StatBox
              label="系统代理"
              value={
                (info.proxy.httpsEnabled || info.proxy.httpEnabled) && (info.proxy.httpsProxy || info.proxy.httpProxy)
                  ? <Copyable value={info.proxy.httpsProxy || info.proxy.httpProxy || ''} label="已复制系统代理" />
                  : '直连'
              }
              sub={info.proxy.httpsEnabled || info.proxy.httpEnabled ? 'HTTP / HTTPS 系统代理已启用' : '未启用系统代理'}
              tone={info.proxy.httpsEnabled || info.proxy.httpEnabled ? 'warn' : undefined}
            />
          </div>

          <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
            <SubTabRail
              items={sysTabItems}
              activeId={tab}
              onSelect={setTab}
              ariaLabel="本机网络信息视图"
              variant="seg"
              pickerMode="auto"
              autoThreshold={5}
              searchPlaceholder="搜索视图（如 路由 / 端口 / 连接 / arp）..."
              style={{ flex: '1 1 320px', minWidth: 0 }}
            />

            {tab !== 'net' && tab !== 'profiles' && (
              <div style={{ position: 'relative', width: 240, maxWidth: '100%' }}>
                <Search size={14} style={{ position: 'absolute', left: 10, top: 9, color: 'var(--muted)' }} />
                <input
                  className="input input-sm"
                  style={{ width: '100%', paddingLeft: 30 }}
                  value={filter}
                  onChange={(e) => setFilter(e.target.value)}
                  placeholder="筛选 IP / 端口 / 进程 / 网关..."
                />
              </div>
            )}
          </div>

          {tab === 'net' && (
            <>
              <div className="card">
                <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 14, marginBottom: 10 }}>
                  <Network size={16} />
                  本地网络接口（{info.interfaces.length}）
                </div>
                <div className="table-wrap">
                  <table className="np-table">
                    <thead>
                      <tr>
                        <th>接口名</th>
                        <th>IPv4 / 真实网段</th>
                        <th>IPv6</th>
                        <th>MAC 地址</th>
                      </tr>
                    </thead>
                    <tbody>
                      {info.interfaces.map((iface, idx) => (
                        <tr key={`${iface.name}-${idx}`}>
                          <td className="mono"><strong>{iface.name}</strong></td>
                          <td>
                            {iface.ipv4 ? (
                              <div>
                                <Copyable value={iface.ipv4} />
                                {iface.ipv4Cidr && (
                                  <div className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>
                                    {iface.ipv4Cidr}{iface.ipv4Mask ? ` · ${iface.ipv4Mask}` : ''}
                                  </div>
                                )}
                              </div>
                            ) : '—'}
                          </td>
                          <td className="mono" style={{ wordBreak: 'break-all' }}>{iface.ipv6 ?? '—'}</td>
                          <td>{iface.mac ? <Copyable value={iface.mac} /> : '—'}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </div>

              <div className="card">
                <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 14, marginBottom: 10 }}>
                  <Shield size={16} />
                  系统代理状态
                </div>
                <table className="np-table">
                  <tbody>
                    <tr><td style={{ width: 180, color: 'var(--muted)' }}>HTTP 代理</td><td className="mono">{info.proxy.httpEnabled ? info.proxy.httpProxy : '关闭'}</td></tr>
                    <tr><td style={{ color: 'var(--muted)' }}>HTTPS 代理</td><td className="mono">{info.proxy.httpsEnabled ? info.proxy.httpsProxy : '关闭'}</td></tr>
                    <tr><td style={{ color: 'var(--muted)' }}>PAC 自动配置</td><td className="mono">{info.proxy.pacEnabled ? info.proxy.pacUrl : '关闭'}</td></tr>
                  </tbody>
                </table>
              </div>
            </>
          )}

          {tab === 'routes' && (
            <div className="card card-tight">
              {filteredRoutes.length === 0 ? (
                <div className="empty-state">未匹配到路由条目</div>
              ) : (
                <div className="table-wrap">
                  <table className="np-table">
                    <thead>
                      <tr>
                        <th>目的网段 (Destination)</th>
                        <th>掩码 (Netmask)</th>
                        <th>下一跳网关 (Gateway)</th>
                        <th>出接口</th>
                        <th>标志 / 跃点数</th>
                      </tr>
                    </thead>
                    <tbody>
                      {filteredRoutes.map((r, i) => (
                        <tr key={`${r.destination}-${r.gateway}-${i}`}>
                          <td className="mono" style={{ fontWeight: 600 }}>{r.destination}</td>
                          <td className="mono" style={{ color: 'var(--muted)' }}>{r.netmask}</td>
                          <td className="mono">
                            {isOnLinkGateway(r.gateway) ? (
                              <Pill tone="neutral" sq>{r.gateway}</Pill>
                            ) : (
                              <Copyable value={r.gateway} label="已复制下一跳网关" />
                            )}
                          </td>
                          <td className="mono">{r.interface}</td>
                          <td className="mono" style={{ color: 'var(--muted)' }}>{r.flagsOrMetric}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
          )}

          {tab === 'ports' && (
            <div className="card card-tight">
              {filteredPorts.length === 0 ? (
                <div className="empty-state">未匹配到监听端口（部分系统进程需管理员权限可见）</div>
              ) : (
                <div className="table-wrap">
                  <table className="np-table">
                    <thead>
                      <tr>
                        <th>协议</th>
                        <th>监听端口</th>
                        <th>绑定地址</th>
                        <th>状态</th>
                        <th>PID</th>
                        <th>进程名</th>
                      </tr>
                    </thead>
                    <tbody>
                      {filteredPorts.map((p, i) => (
                        <tr key={`${p.proto}-${p.localAddr}-${p.port}-${p.pid}-${i}`}>
                          <td><Pill tone={p.proto === 'TCP' ? 'accent' : 'violet'} sq mono>{p.proto}</Pill></td>
                          <td className="mono" style={{ fontWeight: 700 }}>{p.port}</td>
                          <td className="mono">{p.localAddr}</td>
                          <td><Pill tone="ok" sq>{p.state}</Pill></td>
                          <td className="mono" style={{ color: 'var(--muted)' }}>{p.pid ?? '—'}</td>
                          <td className="mono" style={{ fontWeight: 600 }}>{p.processName}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
          )}

          {tab === 'conns' && (
            <div className="card card-tight" {...connPause.freezeProps}>
              <div
                className="row-wrap"
                style={{
                  justifyContent: 'space-between',
                  alignItems: 'center',
                  gap: 8,
                  padding: '10px 14px',
                  borderBottom: '1px solid var(--border)',
                }}
              >
                <div className="row-wrap" style={{ gap: 6 }}>
                  {(
                    [
                      ['ALL', `全部 (${connStateCounts.ALL})`],
                      ['ESTABLISHED', `ESTABLISHED (${connStateCounts.ESTABLISHED})`],
                      ['CLOSE_WAIT', `CLOSE_WAIT (${connStateCounts.CLOSE_WAIT})`],
                      ['TIME_WAIT', `TIME_WAIT (${connStateCounts.TIME_WAIT})`],
                      ['SYN_SENT', `SYN (${connStateCounts.SYN_SENT})`],
                    ] as const
                  ).map(([st, label]) => (
                    <button
                      key={st}
                      type="button"
                      className={`chip${connStateFilter === st ? ' active' : ''}`}
                      onClick={() => setConnStateFilter(st)}
                    >
                      {label}
                    </button>
                  ))}
                </div>
                <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
                  {autoRefreshConns && connPause.paused ? (
                    <Pill tone="warn" sq>
                      {connPause.reason === 'ctrl'
                        ? '按住 Ctrl 冻结中'
                        : connPause.reason === 'hover'
                          ? '鼠标悬停已冻结'
                          : '已手动暂停'}
                    </Pill>
                  ) : autoRefreshConns ? (
                    <Pill tone="ok" sq>3s 自动刷新（悬停/Ctrl 冻结）</Pill>
                  ) : (
                    <Pill tone="neutral" sq>已暂停刷新</Pill>
                  )}
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => setAutoRefreshConns((v) => !v)}
                  >
                    {autoRefreshConns ? <Pause size={12} /> : <Play size={12} />}
                    {autoRefreshConns ? '暂停刷新' : '继续刷新'}
                  </button>
                </div>
              </div>

              {filteredConns.length === 0 ? (
                <div className="empty-state">
                  {activeConnections.length === 0
                    ? '当前未检测到活跃 TCP 连接（部分系统进程需管理员权限可见）'
                    : '当前状态或关键字筛选下无匹配连接'}
                </div>
              ) : (
                <div className="table-wrap">
                  <table className="np-table">
                    <thead>
                      <tr>
                        <th>状态</th>
                        <th>本地端点</th>
                        <th>远端端点</th>
                        <th>PID</th>
                        <th>进程名</th>
                        <th style={{ width: 132 }}>快捷排查</th>
                      </tr>
                    </thead>
                    <tbody>
                      {filteredConns.map((c, i) => {
                        const canProbe = isRoutableHost(c.remoteAddr);
                        return (
                          <tr key={`${c.localAddr}:${c.localPort}-${c.remoteAddr}:${c.remotePort}-${c.pid ?? 'x'}-${i}`}>
                            <td>
                              <Pill tone={connStateTone(c.state)} sq mono>{c.state}</Pill>
                            </td>
                            <td className="mono">
                              {c.localAddr}
                              <span style={{ color: 'var(--muted)' }}>:{c.localPort}</span>
                            </td>
                            <td className="mono">
                              <Copyable value={`${c.remoteAddr}:${c.remotePort}`} label="已复制远端地址" />
                            </td>
                            <td className="mono" style={{ color: 'var(--muted)' }}>{c.pid ?? '—'}</td>
                            <td className="mono" style={{ fontWeight: 600 }}>{c.processName}</td>
                            <td>
                              {canProbe ? (
                                <div className="row" style={{ gap: 4 }}>
                                  <button
                                    type="button"
                                    className="btn btn-sm"
                                    onClick={() => navigate('/probe', { query: c.remoteAddr })}
                                    title={`Ping / 诊断 ${c.remoteAddr}`}
                                  >
                                    <Activity size={12} /> Ping
                                  </button>
                                  <button
                                    type="button"
                                    className="btn btn-sm"
                                    onClick={() => navigate('/tools/ip-geo', { query: c.remoteAddr })}
                                    title={`查询 ${c.remoteAddr} 归属地与 ASN`}
                                  >
                                    <Globe size={12} /> 归属地
                                  </button>
                                </div>
                              ) : (
                                <span style={{ fontSize: 12, color: 'var(--muted)' }}>本机回环</span>
                              )}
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

          {tab === 'arp' && (
            <div className="card card-tight">
              {filteredArp.length === 0 ? (
                <div className="empty-state">ARP 邻居缓存为空</div>
              ) : (
                <div className="table-wrap">
                  <table className="np-table">
                    <thead>
                      <tr>
                        <th>IP 地址</th>
                        <th>MAC 地址</th>
                        <th>离线厂商 (OUI)</th>
                      </tr>
                    </thead>
                    <tbody>
                      {filteredArp.map((row) => (
                        <tr key={row.ip}>
                          <td><Copyable value={row.ip} /></td>
                          <td><Copyable value={row.mac} /></td>
                          <td>{ouiVendor(row.mac)}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
          )}
        </>
      )}

      {(tab === 'profiles' || !native) && (
        <div className="stack">
          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 10 }}>
              <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 14 }}>
                <SlidersHorizontal size={15} style={{ color: 'var(--accent)' }} />
                网卡静态 IP / DHCP 预设方案一键切换（机房调试利器）
              </div>
              <button type="button" className="btn btn-sm" onClick={() => setShowAddForm((v) => !v)}>
                <Plus size={13} /> {showAddForm ? '收起新建' : '新增自定义方案'}
              </button>
            </div>

            <div className="row-wrap" style={{ gap: 8, marginBottom: 12, alignItems: 'center' }}>
              <span style={{ fontSize: 12.5, color: 'var(--muted)' }}>目标网卡 / 服务名：</span>
              {info && info.interfaces.filter((x) => !x.isLoopback).length > 0 ? (
                <select
                  className="select select-sm mono"
                  value={targetIface}
                  onChange={(e) => setTargetIface(e.target.value)}
                >
                  {info.interfaces
                    .filter((x) => !x.isLoopback)
                    .map((x) => (
                      <option key={x.name} value={x.name}>
                        {x.name} {x.ipv4 ? `(${x.ipv4})` : ''}
                      </option>
                    ))}
                </select>
              ) : null}
              <input
                className="input mono"
                style={{ width: 190 }}
                value={targetIface}
                onChange={(e) => setTargetIface(e.target.value)}
                placeholder="如 以太网 / Ethernet / Wi-Fi"
              />
              {native && (
                <button
                  type="button"
                  className="btn btn-primary btn-sm"
                  disabled={applying || Boolean(profileValidationErr)}
                  onClick={() => void applyProfileNative()}
                >
                  <Zap size={13} /> {applying ? '正在切换…' : `一键应用「${selectedProfile.name}」`}
                </button>
              )}
            </div>

            {showAddForm && (
              <div
                className="stack"
                style={{
                  gap: 8,
                  padding: 12,
                  marginBottom: 12,
                  borderRadius: 10,
                  background: 'var(--bg-elev)',
                  border: '1px solid var(--border)',
                }}
              >
                <div className="row-wrap" style={{ gap: 8 }}>
                  <input className="input" style={{ flex: '1 1 180px' }} value={newName} onChange={(e) => setNewName(e.target.value)} placeholder="方案名称，如 客户核心机房 VLAN10" />
                  <input className="input" style={{ flex: '1 1 180px' }} value={newNote} onChange={(e) => setNewNote(e.target.value)} placeholder="备注说明（可选）" />
                </div>
                <div className="row-wrap" style={{ gap: 8 }}>
                  <input className="input mono" style={{ flex: '1 1 130px' }} value={newIp} onChange={(e) => setNewIp(e.target.value)} placeholder="静态 IP" />
                  <input className="input mono" style={{ flex: '1 1 130px' }} value={newMask} onChange={(e) => setNewMask(e.target.value)} placeholder="子网掩码" />
                  <input className="input mono" style={{ flex: '1 1 130px' }} value={newGw} onChange={(e) => setNewGw(e.target.value)} placeholder="网关（可选）" />
                  <input className="input mono" style={{ flex: '1 1 130px' }} value={newDns1} onChange={(e) => setNewDns1(e.target.value)} placeholder="DNS（可选）" />
                  <button type="button" className="btn btn-primary btn-sm" onClick={saveCustomProfile}>
                    保存方案
                  </button>
                </div>
              </div>
            )}

            <div
              style={{
                display: 'grid',
                gridTemplateColumns: 'repeat(auto-fill, minmax(240px, 1fr))',
                gap: 10,
                marginBottom: 12,
              }}
            >
              {allProfiles.map((p) => {
                const active = p.id === selectedProfile.id;
                return (
                  <div
                    key={p.id}
                    onClick={() => setSelectedProfileId(p.id)}
                    style={{
                      cursor: 'pointer',
                      border: `1.5px solid ${active ? 'var(--accent)' : 'var(--border)'}`,
                      borderRadius: 10,
                      padding: '10px 12px',
                      background: active ? 'color-mix(in srgb, var(--accent) 8%, var(--surface))' : 'var(--surface)',
                      display: 'flex',
                      flexDirection: 'column',
                      gap: 4,
                    }}
                  >
                    <div className="row" style={{ justifyContent: 'space-between', gap: 6 }}>
                      <strong style={{ fontSize: 13 }}>{p.name}</strong>
                      <div className="row" style={{ gap: 4 }}>
                        <Pill tone={p.mode === 'dhcp' ? 'ok' : 'accent'} sq>
                          {p.mode === 'dhcp' ? 'DHCP' : '静态'}
                        </Pill>
                        {!p.builtin && (
                          <button
                            type="button"
                            className="btn btn-sm"
                            style={{ padding: '2px 5px' }}
                            onClick={(e) => {
                              e.stopPropagation();
                              deleteCustomProfile(p.id);
                            }}
                            title="删除方案"
                          >
                            <Trash2 size={12} />
                          </button>
                        )}
                      </div>
                    </div>
                    <div style={{ fontSize: 11.5, color: 'var(--muted)' }}>{p.note}</div>
                    {p.mode === 'static' && (
                      <div className="mono" style={{ fontSize: 11.5, color: 'var(--ink-2)', marginTop: 2 }}>
                        {p.ip} / {p.mask}
                        {p.gateway ? ` · GW ${p.gateway}` : ''}
                      </div>
                    )}
                  </div>
                );
              })}
            </div>

            {profileValidationErr && <Banner tone="err">{profileValidationErr}</Banner>}
            {applyRes && (
              <div style={{ marginBottom: 10 }}>
                <Banner tone={applyRes.ok ? 'ok' : 'warn'}>
                  <strong>{applyRes.ok ? '切换成功：' : '未能直接写入系统网卡：'}</strong>
                  {applyRes.message}
                  {applyRes.requiresElevation && '（修改系统网卡需要管理员/sudo 权限，请以管理员运行或直接复制下方等价命令执行）'}
                </Banner>
              </div>
            )}

            <div className="grid-3" style={{ gap: 10 }}>
              {(
                [
                  ['Windows（管理员 CMD / PowerShell）', osCommands.windows],
                  ['macOS（终端 networksetup）', osCommands.macos],
                  ['Linux（NetworkManager nmcli）', osCommands.linux],
                ] as const
              ).map(([title, cmd]) => (
                <div key={title} className="card" style={{ padding: 10 }}>
                  <div className="row" style={{ justifyContent: 'space-between', marginBottom: 6 }}>
                    <strong style={{ fontSize: 12 }}>{title}</strong>
                    <CopyButton text={cmd} label="复制" />
                  </div>
                  <pre className="code-block" style={{ fontSize: 11.2, margin: 0, whiteSpace: 'pre-wrap', wordBreak: 'break-all' }}>
                    {cmd}
                  </pre>
                </div>
              ))}
            </div>
          </div>
        </div>
      )}
    </div>
  );
};

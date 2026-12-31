import React, { useEffect, useRef, useState } from 'react';
import {
  Activity,
  Bot,
  Copy,
  Download,
  ExternalLink,
  FolderOpen,
  Keyboard,
  RefreshCw,
  RotateCw,
  Shield,
  ShieldCheck,
  Smartphone,
  Square,
  Trash2,
  Upload,
} from 'lucide-react';
import { REPO_URL, WEB_VERSION } from '../data/tools';
import { useLatestRelease } from '../hooks/useLatestRelease';
import {
  BACKUP_CATEGORIES,
  applyWorkspaceBackup,
  buildWorkspaceBackup,
  type BackupCategoryId,
} from '../utils/workspaceBackup';
import { useApp } from '../context/AppContext';
import { tr } from '../utils/i18n';
import {
  installAndroidApk,
  isMobileNative,
  isTauriNative,
  nativeBridge,
  openExternalUrl,
  type DownloadProgressEvent,
  type RuntimeInfo,
  type UpdateCheckInfo,
  type UpdateRouteProbeReport,
  type VerifiedDownload,
} from '../services/nativeBridge';
import { readStorage, writeStorage } from '../utils/format';
import { Banner, PageHeader, Pill } from '../components/ui';
import { FileDropZone } from '../components/FileDropZone';

type UpdateChannel = 'auto' | 'prerelease' | 'stable';
type UpdateRouteMode = 'auto' | 'official' | 'mirror';

function fmtBytes(n: number): string {
  if (n >= 1024 * 1024) return `${(n / (1024 * 1024)).toFixed(2)} MB`;
  if (n >= 1024) return `${(n / 1024).toFixed(1)} KB`;
  return `${n} B`;
}

const MCP_CONFIG_JSON = JSON.stringify(
  {
    mcpServers: {
      netpulse: {
        command: 'netpulse',
        args: ['mcp'],
      },
    },
  },
  null,
  2,
);

const MCP_AI_PROMPT_ZH = `请将本地的 NetPulse 只读 MCP 服务器注册到当前 AI 客户端的 MCP 配置中，配置如下：
\`\`\`json
${MCP_CONFIG_JSON}
\`\`\`
如果 \`netpulse\` 不在系统 PATH 中，请替换为我本机 \`netpulse\` CLI 可执行文件的绝对路径。该服务仅提供只读网络诊断与离线分析工具（Ping / TCPing / 路由追踪 / TLS / HTTP 耗时 / 子网与 MAC 计算 / 配置安全体检 / PCAP 摘要 / 大日志过滤 / 本机路由端口与活跃连接），不触碰密码库、SSH 执行或系统写入。`;

const MCP_AI_PROMPT_EN = `Please register the local read-only NetPulse MCP server in this AI client's MCP configuration:
\`\`\`json
${MCP_CONFIG_JSON}
\`\`\`
If \`netpulse\` is not in PATH, replace \`"netpulse"\` with the absolute path to my local \`netpulse\` CLI binary. This server exposes strictly read-only diagnostics and offline engineering tools (ping, tcping, trace, TLS, HTTP timing, subnet/MAC calc, config lint, PCAP summary, large log search, local routes/ports/connections) with zero Vault, SSH, or write access.`;

const MCP_TOOLS_SUMMARY = [
  'netpulse_ping',
  'netpulse_tcping',
  'netpulse_trace',
  'netpulse_tls_inspect',
  'netpulse_http_timing',
  'netpulse_subnet_calc',
  'netpulse_mac_convert',
  'netpulse_config_lint',
  'netpulse_shark_inspect',
  'netpulse_log_filter',
  'netpulse_routes_ports',
];

const KEYBOARD_SHORTCUTS: Array<{ keys: string; zh: string; en: string }> = [
  { keys: 'Ctrl / ⌘ + K', zh: '打开全局命令面板（搜工具、IP、域名、端口；终端聚焦时自动放行给 CLI）', en: 'Open command palette (yields to CLI when terminal is focused)' },
  { keys: 'Ctrl / ⌘ + B', zh: '循环切换桌面侧边栏：标准展开 → 图标窄轨 → 沉浸隐藏', en: 'Cycle desktop sidebar: Full → Icon Rail → Hidden' },
  { keys: 'Ctrl / ⌘ + T', zh: '新建自由工作台标签页', en: 'Open a new workspace tab' },
  { keys: 'Ctrl + Tab / Shift+Tab', zh: '正序 / 逆序循环切换已打开标签页', en: 'Cycle forward / backward through open tabs' },
  { keys: 'Alt + 1..9', zh: '直达第 1–9 个工作台标签页', en: 'Jump directly to tab 1–9' },
  { keys: 'Ctrl+Shift+F / ⌘F', zh: '运维终端缓冲搜索（释放 Ctrl+F 给远程 Vim / CLI）', en: 'Terminal buffer search (keeps Ctrl+F free for Vim/CLI)' },
  { keys: '悬停 / 按住 Ctrl', zh: '冻结活跃连接、MTR、抓包与 Syslog 实时表刷新', en: 'Freeze live tables (Connections, MTR, Shark, Syslog)' },
  { keys: 'F2 / Ctrl+F / Alt+拖拽', zh: '文本编辑器书签、查找替换与列块选择', en: 'Text editor bookmarks, find/replace & column select' },
];

function applyMirrorToUrl(officialUrl: string, mirrorPrefix: string): string {
  const p = mirrorPrefix.trim();
  if (!p || !p.startsWith('https://')) return officialUrl;
  if (p.includes('{url}')) return p.replace('{url}', officialUrl);
  return p.endsWith('/') ? `${p}${officialUrl}` : `${p}/${officialUrl}`;
}

export const SettingsPage: React.FC = () => {
  const {
    theme,
    toggleTheme,
    locale,
    setLocale,
    density,
    setDensity,
    layoutWidthMode,
    setLayoutWidthMode,
    sidebarMode,
    setSidebarMode,
    expandPageSubtitle,
    setExpandPageSubtitle,
    privacy,
    togglePrivacy,
    toast,
  } = useApp();
  const native = isTauriNative();
  const {
    liveClientVersion,
    release: webLatestRelease,
    hasNewerRelease: webHasNewerRelease,
    releaseUrl: webReleaseUrl,
    checking: webCheckingRelease,
    refresh: refreshWebRelease,
  } = useLatestRelease();

  const [runtime, setRuntime] = useState<RuntimeInfo | null>(null);
  const [proxyMode, setProxyMode] = useState<'system' | 'direct' | 'http'>(() =>
    readStorage<'system' | 'direct' | 'http'>('np_v3_proxy_mode', 'system'),
  );
  const [proxyUrl, setProxyUrl] = useState(() => readStorage('np_v3_proxy_url', 'http://127.0.0.1:7890'));
  const [mirrorPrefix, setMirrorPrefix] = useState(() => readStorage('np_v3_mirror_prefix', ''));
  const [routeMode, setRouteMode] = useState<UpdateRouteMode>(() => {
    const saved = readStorage<string>('np_v3_update_route_mode', '');
    if (saved === 'auto' || saved === 'official' || saved === 'mirror') return saved;
    const legacyMirror = readStorage<string>('np_v3_mirror_prefix', '').trim();
    return legacyMirror ? 'mirror' : 'auto';
  });
  const [closeToTray, setCloseToTray] = useState<boolean>(() => readStorage<boolean>('np_v3_close_to_tray', false));
  const [channel, setChannel] = useState<UpdateChannel>(() =>
    readStorage<UpdateChannel>('np_v3_update_channel', 'auto'),
  );

  const [checking, setChecking] = useState(false);
  const [probingRoutes, setProbingRoutes] = useState(false);
  const [probeReport, setProbeReport] = useState<UpdateRouteProbeReport | null>(null);
  const [downloading, setDownloading] = useState(false);
  const [dlProgress, setDlProgress] = useState<DownloadProgressEvent | null>(null);
  const [applying, setApplying] = useState(false);
  const [checkInfo, setCheckInfo] = useState<UpdateCheckInfo | null>(null);
  const [verified, setVerified] = useState<VerifiedDownload | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [backupCats, setBackupCats] = useState<BackupCategoryId[]>(() =>
    BACKUP_CATEGORIES.map((c) => c.id),
  );
  const backupFileRef = useRef<HTMLInputElement | null>(null);

  useEffect(() => {
    if (!native) return;
    void nativeBridge.getRuntimeInfo().then(setRuntime).catch(() => {});
  }, [native]);

  const saveNetPrefs = (
    nextMode: 'system' | 'direct' | 'http',
    nextProxy: string,
    nextMirror: string,
    nextChannel: UpdateChannel = channel,
    nextRouteMode: UpdateRouteMode = routeMode,
  ) => {
    setProxyMode(nextMode);
    setProxyUrl(nextProxy);
    setMirrorPrefix(nextMirror);
    setChannel(nextChannel);
    setRouteMode(nextRouteMode);
    writeStorage('np_v3_proxy_mode', nextMode);
    writeStorage('np_v3_proxy_url', nextProxy);
    writeStorage('np_v3_mirror_prefix', nextMirror);
    writeStorage('np_v3_update_channel', nextChannel);
    writeStorage('np_v3_update_route_mode', nextRouteMode);
    toast('已保存更新与网络设置');
  };

  const handleCheck = async () => {
    setChecking(true);
    setError(null);
    setVerified(null);
    try {
      const info = await nativeBridge.updaterCheck(
        proxyMode,
        proxyMode === 'http' ? proxyUrl : undefined,
        channel,
        routeMode,
        routeMode === 'official' ? undefined : mirrorPrefix.trim() || undefined,
      );
      setCheckInfo(info);
      toast(info.hasUpdate ? `发现新版本 v${info.latestVersion}` : `当前已是最新（远端 v${info.latestVersion ?? info.currentVersion}）`);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setChecking(false);
    }
  };

  const handleProbeRoutes = async () => {
    setProbingRoutes(true);
    setError(null);
    try {
      const rep = await nativeBridge.updaterProbeRoutes(
        proxyMode,
        proxyMode === 'http' ? proxyUrl : undefined,
        routeMode === 'official' ? undefined : mirrorPrefix.trim() || undefined,
      );
      setProbeReport(rep);
      toast(rep.recommendedLabel);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setProbingRoutes(false);
    }
  };

  const handleDownload = async () => {
    if (!checkInfo?.asset) return;
    setDownloading(true);
    setDlProgress({
      stage: 'checksum',
      downloadedBytes: 0,
      totalBytes: checkInfo.asset.sizeBytes,
      percent: 0,
      speedBytesPerSec: 0,
    });
    setError(null);
    try {
      const dl = await nativeBridge.updaterDownloadAndVerify(
        {
          version: checkInfo.latestVersion ?? '',
          asset: checkInfo.asset,
          checksumsUrl: checkInfo.checksumsUrl,
          proxyMode,
          proxyUrl: proxyMode === 'http' ? proxyUrl : undefined,
          routeMode,
          mirrorPrefix: routeMode === 'official' ? undefined : mirrorPrefix.trim() || undefined,
        },
        (ev) => setDlProgress(ev),
      );
      setVerified(dl);
      toast('SHA-256 校验通过');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setDownloading(false);
      setDlProgress(null);
    }
  };

  const handleCancelDownload = async () => {
    try {
      await nativeBridge.updaterCancelDownload();
      toast('正在取消下载（已保留断点进度，可随时继续）');
    } catch {
      // ignore
    }
  };

  const handleCopyUrl = async (url: string, label: string) => {
    try {
      await navigator.clipboard.writeText(url);
      toast(`已复制${label}`);
    } catch {
      toast(`复制失败，请手动访问：${url}`);
    }
  };

  const handleOpenExternal = async (url: string, label: string) => {
    const ok = await openExternalUrl(url);
    if (!ok) {
      await handleCopyUrl(url, `${label}（未能拉起系统浏览器，请粘贴至浏览器打开）`);
    }
  };

  const handleApply = async () => {
    if (!verified) return;
    setApplying(true);
    setError(null);
    try {
      const res = await nativeBridge.updaterApplyAndRestart(verified.filePath, verified.sha256Hex);
      if (isAndroid) {
        const installRes = installAndroidApk(verified.filePath);
        if (installRes.status === 'ok') {
          toast('二次 SHA-256 校验通过，正在唤起 Android 系统安装器…');
        } else if (installRes.status === 'need_permission') {
          toast('请在系统设置中允许 NetPulse「安装未知应用」，返回后再点「立即安装 APK」');
        } else if (installRes.status === 'unavailable') {
          toast('当前旧版本暂不支持应用内直装，已转为系统浏览器下载 APK');
          if (directAssetUrl) {
            await handleOpenExternal(directAssetUrl, 'APK 下载链接');
          }
        } else {
          setError(`唤起 Android 系统安装器失败：${installRes.message}`);
        }
      } else {
        toast(res.message);
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setApplying(false);
    }
  };

  const handleCleanup = async () => {
    try {
      const count = await nativeBridge.updaterCleanupCache();
      toast(count > 0 ? `已清理 ${count} 个过期更新缓存文件` : '更新缓存目录已干净');
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  const toggleBackupCat = (id: BackupCategoryId) => {
    setBackupCats((prev) =>
      prev.includes(id) ? prev.filter((x) => x !== id) : [...prev, id],
    );
  };

  const handleExportWorkspace = () => {
    if (backupCats.length === 0) {
      toast('请至少勾选一项要导出的配置');
      return;
    }
    const payload = buildWorkspaceBackup(
      window.localStorage,
      backupCats,
      runtime?.appVersion ?? WEB_VERSION,
    );
    const blob = new Blob([JSON.stringify(payload, null, 2)], {
      type: 'application/json;charset=utf-8',
    });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `netpulse-workspace-backup-${new Date().toISOString().slice(0, 10)}.json`;
    a.click();
    window.setTimeout(() => URL.revokeObjectURL(url), 1000);
    toast(`已导出 ${Object.keys(payload.data).length} 项无凭证工作台配置`);
  };

  const handleImportWorkspace = (file: File) => {
    const reader = new FileReader();
    reader.onload = () => {
      try {
        const res = applyWorkspaceBackup(
          window.localStorage,
          String(reader.result ?? ''),
          backupCats.length > 0 ? backupCats : undefined,
        );
        toast(`已恢复 ${res.restoredKeys} 项配置，刷新页面或重新打开对应工具即可生效`);
      } catch (e) {
        toast(e instanceof Error ? e.message : String(e));
      }
    };
    reader.readAsText(file);
  };

  const os = runtime?.os ?? '';
  const isAndroid = os === 'android';
  const isIos = os === 'ios';
  const isMobileOs = isAndroid || isIos || isMobileNative();

  const platformUpdateSummary = isAndroid
    ? 'Android 端支持代理/镜像断点下载与 SHA-256 强制复验后一键唤起系统安装器覆盖升级，亦支持跳转系统外部浏览器下载 APK。'
    : isIos
      ? 'iOS 端自动检测新版与预发布版，展示官方 SHA-256 指纹并直达 Release 获取未签名 IPA（供自签安装）。'
      : os === 'macos'
        ? 'macOS 采用 ditto 解压、自动清除隔离属性并原地原子替换 NetPulse.app 重启（失败自动回滚）。'
        : os === 'linux'
          ? 'Linux 便携版支持原地原子替换重启，系统 .deb 安装版自动复验 SHA-256 并给出 apt 安装命令。'
          : 'Windows 支持单文件自动替换与重启（无需外部脚本，异常自动回滚）。';

  const applyBtnLabel = os === 'macos'
    ? '立即替换 NetPulse.app 并重启'
    : os === 'linux' && verified?.fileName.endsWith('.deb')
      ? '打开目录并查看 apt 安装命令'
      : '立即原地替换并重启';

  const directAssetUrl = checkInfo?.asset
    ? applyMirrorToUrl(checkInfo.asset.downloadUrl, mirrorPrefix)
    : null;

  return (
    <div className="stack">
      <PageHeader
        title={tr(locale, '设置与更新', 'Settings & Updates')}
        subtitle={tr(locale, '语言、界面密度、主题偏好、隐私脱敏、代理设置与应用内更新', 'Language, UI density, theme, privacy masking, proxy & in-app updater')}
        badge={<Pill tone="accent" mono>{runtime ? `v${runtime.appVersion}` : WEB_VERSION}</Pill>}
      />

      <div className="card">
        <div style={{ fontWeight: 700, fontSize: 15, marginBottom: 12 }}>{tr(locale, '界面、语言与隐私', 'Appearance, Language & Privacy')}</div>
        <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '8px 0', borderBottom: '1px solid var(--border)' }}>
          <div>
            <div style={{ fontWeight: 600, fontSize: 13.5 }}>{tr(locale, '界面语言 / Language', 'Language / 界面语言')}</div>
            <div style={{ fontSize: 12, color: 'var(--muted)' }}>{tr(locale, '即时切换简体中文 / English 导航与核心工具界面', 'Switch navigation, overview, toolbox and core UI between Chinese and English')}</div>
          </div>
          <div className="seg">
            <button type="button" className={`seg-btn${locale === 'zh-CN' ? ' active' : ''}`} onClick={() => setLocale('zh-CN')}>
              简体中文
            </button>
            <button type="button" className={`seg-btn${locale === 'en' ? ' active' : ''}`} onClick={() => setLocale('en')}>
              English
            </button>
          </div>
        </div>
        <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '8px 0', borderBottom: '1px solid var(--border)' }}>
          <div>
            <div style={{ fontWeight: 600, fontSize: 13.5 }}>{tr(locale, '界面密度', 'UI Density')}</div>
            <div style={{ fontSize: 12, color: 'var(--muted)' }}>{tr(locale, '紧凑模式缩小卡片与表格留白，适合高密度监控与笔记本小屏', 'Compact mode reduces card and table padding for denser NOC monitoring views')}</div>
          </div>
          <div className="seg">
            <button type="button" className={`seg-btn${density === 'comfortable' ? ' active' : ''}`} onClick={() => setDensity('comfortable')}>
              {tr(locale, '标准舒适', 'Standard')}
            </button>
            <button type="button" className={`seg-btn${density === 'compact' ? ' active' : ''}`} onClick={() => setDensity('compact')}>
              {tr(locale, '紧凑监控', 'Compact')}
            </button>
          </div>
        </div>
        <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '8px 0', borderBottom: '1px solid var(--border)' }}>
          <div>
            <div style={{ fontWeight: 600, fontSize: 13.5 }}>{tr(locale, '页面宽度模式', 'Layout Width Mode')}</div>
            <div style={{ fontSize: 12, color: 'var(--muted)' }}>
              {tr(
                locale,
                '自适应宽屏让编辑器、终端、抓包、拓扑、MTR 等重工作台 100% 铺满屏幕，概览与表单页放宽至 1400px 居中',
                'Adaptive gives editors, terminal, Shark, topology & MTR 100% full width while keeping dashboard/forms comfortable at 1400px',
              )}
            </div>
          </div>
          <div className="seg">
            <button
              type="button"
              className={`seg-btn${layoutWidthMode === 'adaptive' ? ' active' : ''}`}
              onClick={() => setLayoutWidthMode('adaptive')}
            >
              {tr(locale, '自适应宽屏', 'Adaptive')}
            </button>
            <button
              type="button"
              className={`seg-btn${layoutWidthMode === 'full' ? ' active' : ''}`}
              onClick={() => setLayoutWidthMode('full')}
            >
              {tr(locale, '全站铺满', 'Full Width')}
            </button>
            <button
              type="button"
              className={`seg-btn${layoutWidthMode === 'classic' ? ' active' : ''}`}
              onClick={() => setLayoutWidthMode('classic')}
            >
              {tr(locale, '经典 1080px', 'Classic')}
            </button>
          </div>
        </div>
        <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '8px 0', borderBottom: '1px solid var(--border)' }}>
          <div>
            <div style={{ fontWeight: 600, fontSize: 13.5 }}>{tr(locale, '桌面侧边栏显示', 'Desktop Sidebar')}</div>
            <div style={{ fontSize: 12, color: 'var(--muted)' }}>
              {tr(
                locale,
                '也可随时按 Ctrl/⌘+B 或点击顶栏左侧按钮在「标准展开 / 图标窄轨 / 隐藏」间循环切换',
                'Also cycle anytime with Ctrl/⌘+B or the top-left sidebar toggle button',
              )}
            </div>
          </div>
          <div className="seg">
            <button
              type="button"
              className={`seg-btn${sidebarMode === 'full' ? ' active' : ''}`}
              onClick={() => setSidebarMode('full')}
            >
              {tr(locale, '标准展开', 'Full')}
            </button>
            <button
              type="button"
              className={`seg-btn${sidebarMode === 'rail' ? ' active' : ''}`}
              onClick={() => setSidebarMode('rail')}
            >
              {tr(locale, '图标窄轨', 'Icon Rail')}
            </button>
            <button
              type="button"
              className={`seg-btn${sidebarMode === 'hidden' ? ' active' : ''}`}
              onClick={() => setSidebarMode('hidden')}
            >
              {tr(locale, '沉浸隐藏', 'Hidden')}
            </button>
          </div>
        </div>
        <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '8px 0', borderBottom: '1px solid var(--border)' }}>
          <div>
            <div style={{ fontWeight: 600, fontSize: 13.5 }}>{tr(locale, '页头功能介绍', 'Page Header Descriptions')}</div>
            <div style={{ fontSize: 12, color: 'var(--muted)' }}>
              {tr(
                locale,
                '默认收起为标题旁 ⓘ 悬浮说明以释放终端、编辑器与工作区垂直空间；开启后在桌面端顶部常驻展开',
                'Collapsed into an inline ⓘ popover by default to maximize workspace height; enable to always expand subtitles on desktop',
              )}
            </div>
          </div>
          <div className="seg">
            <button
              type="button"
              className={`seg-btn${!expandPageSubtitle ? ' active' : ''}`}
              onClick={() => setExpandPageSubtitle(false)}
            >
              {tr(locale, '紧凑收起', 'Compact (ⓘ)')}
            </button>
            <button
              type="button"
              className={`seg-btn${expandPageSubtitle ? ' active' : ''}`}
              onClick={() => setExpandPageSubtitle(true)}
            >
              {tr(locale, '始终展开', 'Expanded')}
            </button>
          </div>
        </div>
        <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '8px 0', borderBottom: '1px solid var(--border)' }}>
          <div>
            <div style={{ fontWeight: 600, fontSize: 13.5 }}>{tr(locale, '外观主题', 'Color Theme')}</div>
            <div style={{ fontSize: 12, color: 'var(--muted)' }}>{tr(locale, '浅色极简 / 深色监控双主题实时切换', 'Switch between minimal Light and NOC Dark themes')}</div>
          </div>
          <button type="button" className="btn btn-sm" onClick={toggleTheme}>
            {tr(
              locale,
              `当前：${theme === 'light' ? '浅色' : '深色'}（点击切换）`,
              `Current: ${theme === 'light' ? 'Light' : 'Dark'} (Toggle)`,
            )}
          </button>
        </div>
        <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '8px 0', borderBottom: native && !isMobileOs ? '1px solid var(--border)' : undefined }}>
          <div>
            <div style={{ fontWeight: 600, fontSize: 13.5 }}>{tr(locale, '全局隐私脱敏', 'Global Privacy Mask')}</div>
            <div style={{ fontSize: 12, color: 'var(--muted)' }}>{tr(locale, '隐藏公网 IP、归属地与 ASN 等敏感字段，适合截屏与演示', 'Mask public IPv4/IPv6, location and ASN for safe screen sharing')}</div>
          </div>
          <button type="button" className="btn btn-sm" onClick={togglePrivacy}>
            {privacy ? tr(locale, '已开启脱敏', 'Masking On') : tr(locale, '未开启', 'Off')}
          </button>
        </div>
        {native && !isMobileOs && (
          <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '8px 0' }}>
            <div>
              <div style={{ fontWeight: 600, fontSize: 13.5 }}>关闭窗口时最小化到系统托盘</div>
              <div style={{ fontSize: 12, color: 'var(--muted)' }}>开启后点击右上角关闭将隐藏至托盘常驻，后台掉线监控与告警持续运行（右键托盘可彻底退出）</div>
            </div>
            <button
              type="button"
              className={`btn btn-sm${closeToTray ? ' btn-primary' : ''}`}
              onClick={() => {
                const next = !closeToTray;
                setCloseToTray(next);
                writeStorage('np_v3_close_to_tray', next);
                void nativeBridge.traySetCloseBehavior(next).catch(() => {});
                toast(next ? '已开启：关闭窗口时最小化到系统托盘' : '已关闭：关闭窗口时直接退出应用');
              }}
            >
              {closeToTray ? '已开启托盘驻留' : '未开启（直接退出）'}
            </button>
          </div>
        )}
      </div>

      <div className="card">
        <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', marginBottom: 12 }}>
          <div style={{ minWidth: 0, flex: '1 1 240px' }}>
            <div className="row-wrap" style={{ gap: 8 }}>
              <span style={{ fontWeight: 700, fontSize: 15 }}>应用内更新</span>
              <Pill tone="ok" sq><ShieldCheck size={12} /> Ed25519 签名 + SHA-256 双重校验</Pill>
            </div>
            <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 3 }}>
              {platformUpdateSummary}
            </div>
          </div>
          {native && (
            <div className="row-wrap" style={{ gap: 8 }}>
              <button
                type="button"
                className="btn"
                onClick={() => void handleProbeRoutes()}
                disabled={probingRoutes || downloading}
              >
                <Activity size={14} className={probingRoutes ? 'spin' : ''} />
                {probingRoutes ? '测速中…' : '测试各线路'}
              </button>
              <button type="button" className="btn btn-cta" onClick={() => void handleCheck()} disabled={checking || downloading}>
                <RefreshCw size={14} className={checking ? 'spin' : ''} />
                {checking ? '检查中…' : '检查更新'}
              </button>
            </div>
          )}
        </div>

        {!native ? (
          <div className="stack" style={{ gap: 10 }}>
            <div
              className="row-wrap"
              style={{
                justifyContent: 'space-between',
                alignItems: 'center',
                gap: 10,
                padding: '10px 12px',
                borderRadius: 10,
                border: '1px solid var(--border)',
                background: 'var(--surface-2)',
              }}
            >
              <div className="stack" style={{ gap: 4, minWidth: 0 }}>
                <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
                  <span style={{ fontWeight: 600, fontSize: 13 }}>
                    {tr(locale, 'Web 端版本', 'Web Version')} <span className="mono">{WEB_VERSION}</span>
                  </span>
                  <span style={{ color: 'var(--muted)' }}>·</span>
                  <span style={{ fontWeight: 600, fontSize: 13 }}>
                    {tr(locale, '最新客户端 Release', 'Latest Client Release')}{' '}
                    <span className="mono">{liveClientVersion}</span>
                  </span>
                  {webHasNewerRelease ? (
                    <Pill tone="warn" sq>{tr(locale, `发现新版 ${liveClientVersion}`, `New ${liveClientVersion}`)}</Pill>
                  ) : webLatestRelease ? (
                    <Pill tone="ok" sq>{tr(locale, '已与客户端版本同步', 'Synced with Client')}</Pill>
                  ) : (
                    <Pill tone="accent" sq>{tr(locale, '同源构建', 'Unified Build')}</Pill>
                  )}
                </div>
                <div style={{ fontSize: 12, color: 'var(--muted)' }}>
                  {tr(
                    locale,
                    '当前运行在 NetPulse v3 统一纯静态 Web 模式，版本号与客户端完全同步并自动读取 GitHub Releases 最新版本。',
                    'Running NetPulse v3 unified static Web edition — versioned in lockstep with native clients and synced live with GitHub Releases.',
                  )}
                </div>
              </div>
              <div className="row-wrap" style={{ gap: 6 }}>
                <button
                  type="button"
                  className="btn btn-sm"
                  disabled={webCheckingRelease}
                  onClick={() => {
                    void refreshWebRelease().then((info) => {
                      toast(
                        info
                          ? tr(locale, `已获取最新客户端版本：${info.tag}`, `Latest release: ${info.tag}`)
                          : tr(locale, '未能连接 GitHub Releases API，当前显示内置版本号', 'Could not reach GitHub API; showing bundled version'),
                      );
                    });
                  }}
                >
                  <RefreshCw size={13} className={webCheckingRelease ? 'spin' : ''} />
                  {tr(locale, '刷新版本', 'Check Latest')}
                </button>
                <a href={webReleaseUrl} target="_blank" rel="noreferrer" className="btn btn-primary btn-sm">
                  <ExternalLink size={13} />
                  {tr(locale, 'GitHub Releases', 'GitHub Releases')}
                </a>
              </div>
            </div>
          </div>
        ) : (
          <div className="stack" style={{ gap: 12 }}>
            <div className="row-wrap" style={{ gap: 10, alignItems: 'flex-end' }}>
              <div style={{ width: 210 }}>
                <label className="label">下载线路策略</label>
                <select
                  className="input"
                  value={routeMode}
                  onChange={(e) => saveNetPrefs(proxyMode, proxyUrl, mirrorPrefix, channel, e.target.value as UpdateRouteMode)}
                >
                  <option value="auto">智能自动选路（推荐 · 多节点）</option>
                  <option value="official">仅官方直连（绝不经镜像）</option>
                  <option value="mirror">自定义加速源优先</option>
                </select>
              </div>
              <div style={{ width: 165 }}>
                <label className="label">更新通道</label>
                <select
                  className="input"
                  value={channel}
                  onChange={(e) => saveNetPrefs(proxyMode, proxyUrl, mirrorPrefix, e.target.value as UpdateChannel, routeMode)}
                >
                  <option value="auto">自动（跟随当前分支）</option>
                  <option value="prerelease">包含预览版 (Alpha/Beta)</option>
                  <option value="stable">仅正式稳定版</option>
                </select>
              </div>
              <div style={{ width: 145 }}>
                <label className="label">代理模式</label>
                <select
                  className="input"
                  value={proxyMode}
                  onChange={(e) => saveNetPrefs(e.target.value as 'system' | 'direct' | 'http', proxyUrl, mirrorPrefix, channel, routeMode)}
                >
                  <option value="system">跟随系统代理</option>
                  <option value="direct">直连</option>
                  <option value="http">手动 HTTP 代理</option>
                </select>
              </div>
              {proxyMode === 'http' && (
                <div style={{ width: 190 }}>
                  <label className="label">代理地址</label>
                  <input
                    className="input mono"
                    value={proxyUrl}
                    onChange={(e) => setProxyUrl(e.target.value)}
                    placeholder="http://127.0.0.1:7890"
                  />
                </div>
              )}
              {routeMode !== 'official' && (
                <div style={{ flex: '1 1 200px', minWidth: 0, maxWidth: '100%' }}>
                  <label className="label">自定义 HTTPS 加速镜像前缀（可选，下载后强制校验签名与 SHA-256）</label>
                  <input
                    className="input mono"
                    style={{ width: '100%' }}
                    value={mirrorPrefix}
                    onChange={(e) => setMirrorPrefix(e.target.value)}
                    placeholder="留空自动优选内置加速节点（例：https://your-mirror.example.com/）"
                  />
                </div>
              )}
              <button
                type="button"
                className="btn"
                onClick={() => saveNetPrefs(proxyMode, proxyUrl, mirrorPrefix, channel, routeMode)}
              >
                保存设置
              </button>
            </div>

            {probeReport && (
              <div
                style={{
                  padding: '10px 12px',
                  borderRadius: 10,
                  border: '1px solid var(--border)',
                  background: 'var(--surface-2)',
                }}
              >
                <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 8, gap: 6 }}>
                  <span style={{ fontWeight: 600, fontSize: 12.5 }}>{probeReport.recommendedLabel}</span>
                  <span style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                    所有非官方节点均经过 Ed25519 签名与 SHA-256 强制校验，断流自动无缝续传切换
                  </span>
                </div>
                <div className="row-wrap" style={{ gap: 6 }}>
                  {probeReport.routes.map((r) => (
                    <Pill
                      key={r.id}
                      tone={r.reachable ? 'ok' : 'neutral'}
                      sq
                    >
                      {r.label}：{r.reachable && r.latencyMs !== null ? `${r.latencyMs} ms` : r.detail}
                    </Pill>
                  ))}
                </div>
              </div>
            )}

            {error && <Banner tone="err">{error}</Banner>}

            {checkInfo && (
              <div className="card" style={{ background: 'var(--surface-2)', boxShadow: 'none' }}>
                <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 8 }}>
                  <div className="row-wrap" style={{ gap: 8 }}>
                    <strong>
                      {checkInfo.hasUpdate
                        ? `发现新版本 v${checkInfo.latestVersion}`
                        : `当前已是最新（本地 v${checkInfo.currentVersion} · 远端 v${checkInfo.latestVersion ?? checkInfo.currentVersion}）`}
                    </strong>
                    <Pill tone={checkInfo.channelUsed === 'prerelease' ? 'accent' : 'ok'} sq>
                      {checkInfo.channelUsed === 'prerelease' ? '预览通道' : '稳定通道'}
                    </Pill>
                    {checkInfo.signatureVerified && (
                      <Pill tone="ok" sq><ShieldCheck size={11} /> Ed25519 验签通过</Pill>
                    )}
                    <Pill sq>{checkInfo.routeLabel}</Pill>
                    {checkInfo.asset && <Pill mono sq>{fmtBytes(checkInfo.asset.sizeBytes)}</Pill>}
                  </div>
                </div>

                {checkInfo.missingAssetNote && (
                  <div style={{ marginBottom: 8 }}>
                    <Banner tone="warn">{checkInfo.missingAssetNote}</Banner>
                  </div>
                )}

                {checkInfo.releaseNotes && (
                  <pre className="mono" style={{ fontSize: 12, whiteSpace: 'pre-wrap', maxHeight: 160, overflow: 'auto', margin: '8px 0' }}>
                    {checkInfo.releaseNotes}
                  </pre>
                )}

                {downloading && dlProgress && (
                  <div
                    style={{
                      marginTop: 10,
                      padding: '10px 12px',
                      borderRadius: 10,
                      background: 'var(--surface)',
                      border: '1px solid var(--border)',
                    }}
                  >
                    <div className="row-wrap" style={{ justifyContent: 'space-between', fontSize: 12, marginBottom: 6 }}>
                      <span style={{ fontWeight: 600 }}>
                        {dlProgress.stage === 'checksum'
                          ? '正在获取可信 SHA-256 摘要…'
                          : dlProgress.stage === 'probing'
                            ? '正在并发测速优选最快下载节点…'
                            : dlProgress.stage === 'connecting'
                              ? dlProgress.downloadedBytes > 0
                                ? `正在断点续传连接${dlProgress.activeRoute ? ` (${dlProgress.activeRoute})` : ''}…`
                                : `正在连接${dlProgress.activeRoute ? ` ${dlProgress.activeRoute}` : '下载节点'}…`
                              : dlProgress.stage === 'verifying'
                                ? '下载完成，正在核验 SHA-256 完整性…'
                                : `正在下载更新包${dlProgress.activeRoute ? ` · ${dlProgress.activeRoute}` : ''}…`}
                      </span>
                      <span className="mono" style={{ color: 'var(--muted)' }}>
                        {dlProgress.totalBytes > 0
                          ? `${fmtBytes(dlProgress.downloadedBytes)} / ${fmtBytes(dlProgress.totalBytes)} · ${dlProgress.percent.toFixed(0)}%`
                          : fmtBytes(dlProgress.downloadedBytes)}
                        {dlProgress.stage === 'downloading' && dlProgress.speedBytesPerSec > 0
                          ? ` · ${fmtBytes(dlProgress.speedBytesPerSec)}/s`
                          : ''}
                      </span>
                    </div>
                    <div style={{ height: 7, borderRadius: 99, background: 'var(--border)', overflow: 'hidden' }}>
                      <div
                        style={{
                          width: `${Math.max(dlProgress.stage === 'checksum' ? 6 : 2, Math.min(100, dlProgress.percent))}%`,
                          height: '100%',
                          borderRadius: 99,
                          background: dlProgress.stage === 'verifying' ? 'var(--ok)' : 'var(--accent)',
                          transition: 'width 0.14s ease-out',
                        }}
                      />
                    </div>
                  </div>
                )}

                {verified ? (
                  <div className="stack" style={{ gap: 10, marginTop: 10 }}>
                    <Banner tone="ok">
                      已校验通过：{verified.fileName}（SHA-256: <span className="mono">{verified.sha256Hex.slice(0, 20)}…</span> · 线路：{verified.routeLabel}）
                    </Banner>
                    <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
                      {!isMobileOs ? (
                        <>
                          <button type="button" className="btn btn-cta" onClick={() => void handleApply()} disabled={applying}>
                            <RotateCw size={14} className={applying ? 'spin' : ''} />
                            {applying ? '正在替换并验证启动…' : applyBtnLabel}
                          </button>
                          <button type="button" className="btn" onClick={() => void nativeBridge.updaterOpenCacheDir()}>
                            <FolderOpen size={14} />
                            打开更新目录
                          </button>
                        </>
                      ) : isAndroid ? (
                        <>
                          <button type="button" className="btn btn-cta" onClick={() => void handleApply()} disabled={applying}>
                            <Smartphone size={14} />
                            {applying ? '正在二次校验并唤起安装器…' : '立即安装 APK'}
                          </button>
                          {directAssetUrl && (
                            <button
                              type="button"
                              className="btn"
                              onClick={() => void handleOpenExternal(directAssetUrl, 'APK 下载链接')}
                            >
                              <ExternalLink size={14} />
                              外部浏览器下载 APK
                            </button>
                          )}
                          <button
                            type="button"
                            className="btn"
                            onClick={() => void handleOpenExternal(checkInfo.releaseUrl, 'Release 链接')}
                          >
                            <ExternalLink size={14} />
                            浏览器打开 Release
                          </button>
                        </>
                      ) : (
                        <>
                          {directAssetUrl && (
                            <button
                              type="button"
                              className="btn btn-cta"
                              onClick={() => void handleOpenExternal(directAssetUrl, 'IPA 下载链接')}
                            >
                              <ExternalLink size={14} />
                              前往获取未签名 IPA
                            </button>
                          )}
                          <button
                            type="button"
                            className="btn"
                            onClick={() => void handleCopyUrl(directAssetUrl || checkInfo.releaseUrl, '下载链接')}
                          >
                            <Copy size={14} />
                            复制链接
                          </button>
                        </>
                      )}
                    </div>
                  </div>
                ) : (
                  checkInfo.hasUpdate && (
                    <div className="row-wrap" style={{ gap: 8, marginTop: 10, alignItems: 'center' }}>
                      {!isIos && checkInfo.asset && (
                        <button
                          type="button"
                          className="btn btn-cta"
                          onClick={() => void handleDownload()}
                          disabled={downloading}
                        >
                          <Download size={14} />
                          {downloading
                            ? '下载并校验 SHA-256 中…'
                            : isAndroid
                              ? '下载并校验 APK（应用内安装）'
                              : '下载并校验 SHA-256'}
                        </button>
                      )}
                      {downloading && (
                        <button
                          type="button"
                          className="btn btn-danger"
                          onClick={() => void handleCancelDownload()}
                        >
                          <Square size={14} />
                          取消下载
                        </button>
                      )}
                      {isAndroid && directAssetUrl && (
                        <button
                          type="button"
                          className="btn"
                          onClick={() => void handleOpenExternal(directAssetUrl, 'APK 下载链接')}
                        >
                          <ExternalLink size={14} />
                          外部浏览器下载 APK
                        </button>
                      )}
                      {isIos && (
                        <button
                          type="button"
                          className="btn btn-cta"
                          onClick={() => void handleOpenExternal(checkInfo.releaseUrl, 'Release 链接')}
                        >
                          <ExternalLink size={14} />
                          前往 Release 获取 IPA（自签安装）
                        </button>
                      )}
                      <button
                        type="button"
                        className="btn"
                        onClick={() => void handleOpenExternal(checkInfo.releaseUrl, 'Release 链接')}
                      >
                        <ExternalLink size={14} />
                        在浏览器打开 Release
                      </button>
                      {isMobileOs && (
                        <button
                          type="button"
                          className="btn"
                          onClick={() => void handleCopyUrl(directAssetUrl || checkInfo.releaseUrl, '下载链接')}
                        >
                          <Copy size={14} />
                          复制链接
                        </button>
                      )}
                    </div>
                  )
                )}
              </div>
            )}

            <div className="row-wrap" style={{ justifyContent: 'space-between', fontSize: 12, color: 'var(--muted)', gap: 8 }}>
              <span className="mono" style={{ wordBreak: 'break-all', overflowWrap: 'anywhere', minWidth: 0, flex: '1 1 180px' }}>
                缓存目录：{runtime?.updaterCacheDir || '—'}
              </span>
              <div className="row-wrap" style={{ gap: 6 }}>
                {!isMobileOs && (
                  <button type="button" className="btn btn-sm" onClick={() => void nativeBridge.updaterOpenCacheDir()}>
                    <FolderOpen size={13} />
                    打开缓存目录
                  </button>
                )}
                <button type="button" className="btn btn-sm" onClick={() => void handleCleanup()}>
                  <Trash2 size={13} />
                  清理过期缓存
                </button>
              </div>
            </div>
          </div>
        )}
      </div>

      {/* Workspace Config Backup & Restore (Strictly Credential-Free) */}
      <FileDropZone
        className="card"
        accept={{ 'application/json': ['.json'] }}
        maxSize={5 * 1024 * 1024}
        onFiles={(files) => {
          if (files[0]) handleImportWorkspace(files[0]);
        }}
        hint="松手导入 NetPulse 工作台配置备份 (.json)"
      >
        <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 10, marginBottom: 10 }}>
          <div>
            <div className="row" style={{ gap: 8 }}>
              <span style={{ fontWeight: 700, fontSize: 15 }}>工作台配置备份与恢复</span>
              <Pill tone="ok">已剔除凭据</Pill>
            </div>
            <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 3 }}>
              跨设备换机一键迁移首页固定工具、设备台账、终端无密码档案/快捷按钮/高亮规则与监控目标；支持直接拖入备份 JSON，严格递归过滤任何密码、私钥、口令与 Webhook 密钥。
            </div>
          </div>
          <div className="row-wrap" style={{ gap: 6 }}>
            <input
              ref={backupFileRef}
              type="file"
              accept=".json,application/json"
              style={{ display: 'none' }}
              onChange={(e) => {
                const f = e.target.files?.[0];
                if (f) handleImportWorkspace(f);
                e.target.value = '';
              }}
            />
            <button type="button" className="btn btn-sm" onClick={handleExportWorkspace}>
              <Download size={13} /> 导出配置 JSON
            </button>
            <button
              type="button"
              className="btn btn-primary btn-sm"
              onClick={() => backupFileRef.current?.click()}
            >
              <Upload size={13} /> 导入恢复配置
            </button>
          </div>
        </div>

        <div className="grid-2" style={{ gap: 8 }}>
          {BACKUP_CATEGORIES.map((cat) => {
            const checked = backupCats.includes(cat.id);
            return (
              <label
                key={cat.id}
                style={{
                  display: 'flex',
                  alignItems: 'flex-start',
                  gap: 8,
                  padding: '8px 10px',
                  borderRadius: 8,
                  border: `1px solid ${checked ? 'color-mix(in srgb, var(--accent) 45%, var(--border))' : 'var(--border)'}`,
                  background: checked ? 'color-mix(in srgb, var(--accent) 5%, transparent)' : 'var(--surface-2)',
                  cursor: 'pointer',
                }}
              >
                <input
                  type="checkbox"
                  checked={checked}
                  onChange={() => toggleBackupCat(cat.id)}
                  style={{ marginTop: 3 }}
                />
                <div style={{ minWidth: 0 }}>
                  <div style={{ fontWeight: 600, fontSize: 12.8 }}>{cat.label}</div>
                  <div style={{ fontSize: 11.5, color: 'var(--muted)', marginTop: 2 }}>{cat.description}</div>
                </div>
              </label>
            );
          })}
        </div>
      </FileDropZone>

      {/* AI Access (Read-Only MCP Server) */}
      <div className="card">
        <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'flex-start', gap: 10, marginBottom: 10 }}>
          <div style={{ minWidth: 0, flex: '1 1 260px' }}>
            <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
              <Bot size={16} style={{ color: 'var(--accent)' }} />
              <span style={{ fontWeight: 700, fontSize: 15 }}>
                {tr(locale, 'AI 访问 (MCP 只读协议)', 'AI Access (Read-Only MCP)')}
              </span>
              <Pill tone="ok" sq>{tr(locale, '仅只读诊断', 'Read-Only')}</Pill>
              <Pill sq mono>netpulse mcp</Pill>
            </div>
            <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 4, lineHeight: 1.55 }}>
              {tr(
                locale,
                '内置标准 stdio JSON-RPC 2.0 MCP 服务，供 Claude Code、Cursor、Antigravity 等 AI 助手直接调用本机诊断与离线分析工具。严格只读边界：绝不暴露密码库凭据、SSH/串口执行、网卡改配或磁盘写入，配置体检片段自动脱敏。',
                'Built-in stdio JSON-RPC 2.0 MCP server for Claude Code, Cursor, Antigravity and other AI clients. Strictly read-only: zero Vault credentials, zero SSH/serial execution, zero NIC or disk writes, with automatic secret redaction.',
              )}
            </div>
          </div>
          <div className="row-wrap" style={{ gap: 6 }}>
            <button
              type="button"
              className="btn btn-primary btn-sm"
              onClick={() =>
                void handleCopyUrl(
                  locale === 'en' ? MCP_AI_PROMPT_EN : MCP_AI_PROMPT_ZH,
                  tr(locale, '给 AI 的自动配置指令', 'AI setup prompt'),
                )
              }
            >
              <Copy size={13} />
              {tr(locale, '复制给 AI 的自动配置指令', 'Copy AI Setup Prompt')}
            </button>
            <button
              type="button"
              className="btn btn-sm"
              onClick={() => void handleCopyUrl(MCP_CONFIG_JSON, 'mcpServers JSON')}
            >
              <Copy size={13} />
              {tr(locale, '复制 mcpServers JSON', 'Copy JSON')}
            </button>
            <button
              type="button"
              className="btn btn-sm"
              onClick={() => void handleCopyUrl('netpulse mcp', 'netpulse mcp')}
            >
              <Copy size={13} />
              netpulse mcp
            </button>
          </div>
        </div>

        <pre
          className="code-block"
          style={{ fontSize: 11.5, margin: '0 0 10px 0', overflowX: 'auto' }}
        >
          {MCP_CONFIG_JSON}
        </pre>

        <div className="row-wrap" style={{ gap: 6 }}>
          {MCP_TOOLS_SUMMARY.map((name) => (
            <Pill key={name} sq mono>
              {name}
            </Pill>
          ))}
        </div>
      </div>

      {/* Keyboard Shortcuts Reference */}
      <div className="card">
        <div className="row-wrap" style={{ gap: 8, alignItems: 'center', marginBottom: 10 }}>
          <Keyboard size={16} style={{ color: 'var(--accent)' }} />
          <span style={{ fontWeight: 700, fontSize: 15 }}>
            {tr(locale, '快捷键速查', 'Keyboard Shortcuts')}
          </span>
        </div>
        <div className="grid-2" style={{ gap: 8 }}>
          {KEYBOARD_SHORTCUTS.map((item) => (
            <div
              key={item.keys}
              className="row-wrap"
              style={{
                justifyContent: 'space-between',
                alignItems: 'center',
                gap: 8,
                padding: '8px 10px',
                borderRadius: 8,
                border: '1px solid var(--border)',
                background: 'var(--surface-2)',
              }}
            >
              <span style={{ fontSize: 12.2, color: 'var(--ink-2)' }}>
                {locale === 'en' ? item.en : item.zh}
              </span>
              <kbd
                className="mono"
                style={{
                  fontSize: 11.2,
                  padding: '2px 7px',
                  borderRadius: 6,
                  border: '1px solid var(--border)',
                  background: 'var(--surface)',
                  color: 'var(--ink)',
                  whiteSpace: 'nowrap',
                }}
              >
                {item.keys}
              </kbd>
            </div>
          ))}
        </div>
      </div>

      <div className="card">
        <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 10 }}>
          <div>
            <div style={{ fontWeight: 700, fontSize: 14 }}>{tr(locale, '关于 NetPulse', 'About NetPulse')}</div>
            <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 3 }}>
              {native
                ? `v${runtime?.appVersion ?? WEB_VERSION.replace(/^v/, '')} · ${runtime ? `${runtime.os}/${runtime.arch}` : tr(locale, '桌面/移动客户端', 'Desktop / Mobile')} · MIT`
                : `Web ${WEB_VERSION} · ${tr(locale, `最新客户端 ${liveClientVersion}`, `Latest Client ${liveClientVersion}`)} · MIT`}
            </div>
          </div>
          <div className="row-wrap" style={{ gap: 6 }}>
            <a
              href={`${REPO_URL}/blob/v3/PRIVACY.md`}
              target="_blank"
              rel="noreferrer"
              className="btn btn-sm"
            >
              <Shield size={13} />
              {tr(locale, '隐私说明 (PRIVACY.md)', 'Privacy Policy')}
            </a>
            <a href={REPO_URL} target="_blank" rel="noreferrer" className="btn btn-sm">
              <ExternalLink size={13} />
              {tr(locale, 'GitHub 仓库', 'GitHub')}
            </a>
          </div>
        </div>
      </div>
    </div>
  );
};

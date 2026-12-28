import React, { Suspense, lazy, useCallback, useEffect, useMemo, useState } from 'react';
import { Toaster } from 'sonner';
import { AppProvider, useApp, type TabActivity, type WorkbenchTab } from './context/AppContext';
import { ClockProvider } from './context/ClockContext';
import { PluginProvider } from './context/PluginContext';
import { TabScopeProvider } from './context/TabScopeContext';
import { Layout } from './components/Layout';
import { OverviewPage } from './pages/OverviewPage';

const ProbePage = lazy(() => import('./pages/ProbePage').then((m) => ({ default: m.ProbePage })));
const ToolboxPage = lazy(() => import('./pages/ToolboxPage').then((m) => ({ default: m.ToolboxPage })));
const DesktopPage = lazy(() => import('./pages/DesktopPage').then((m) => ({ default: m.DesktopPage })));
const SettingsPage = lazy(() => import('./pages/SettingsPage').then((m) => ({ default: m.SettingsPage })));
const NewTabPage = lazy(() => import('./pages/NewTabPage').then((m) => ({ default: m.NewTabPage })));
const ExtensionsPage = lazy(() => import('./pages/ExtensionsPage').then((m) => ({ default: m.ExtensionsPage })));
const PluginRunnerPage = lazy(() => import('./pages/PluginRunnerPage').then((m) => ({ default: m.PluginRunnerPage })));

const DnsPage = lazy(() => import('./pages/tools/DnsPage').then((m) => ({ default: m.DnsPage })));
const SiteCheckPage = lazy(() => import('./pages/tools/SiteCheckPage').then((m) => ({ default: m.SiteCheckPage })));
const SpeedtestPage = lazy(() => import('./pages/tools/SpeedtestPage').then((m) => ({ default: m.SpeedtestPage })));
const IpGeoPage = lazy(() => import('./pages/tools/IpGeoPage').then((m) => ({ default: m.IpGeoPage })));
const WhoisPage = lazy(() => import('./pages/tools/WhoisPage').then((m) => ({ default: m.WhoisPage })));
const IcpPage = lazy(() => import('./pages/tools/IcpPage').then((m) => ({ default: m.IcpPage })));
const ApiDebugPage = lazy(() => import('./pages/tools/ApiDebugPage').then((m) => ({ default: m.ApiDebugPage })));
const HarPage = lazy(() => import('./pages/tools/HarPage').then((m) => ({ default: m.HarPage })));
const RegexPage = lazy(() => import('./pages/tools/RegexPage').then((m) => ({ default: m.RegexPage })));
const WsDebugPage = lazy(() => import('./pages/tools/WsDebugPage').then((m) => ({ default: m.WsDebugPage })));
const ReferencePage = lazy(() => import('./pages/tools/ReferencePage').then((m) => ({ default: m.ReferencePage })));
const CodecPage = lazy(() => import('./pages/tools/CodecPage').then((m) => ({ default: m.CodecPage })));
const SubnetPage = lazy(() => import('./pages/tools/SubnetPage').then((m) => ({ default: m.SubnetPage })));
const ConverterPage = lazy(() => import('./pages/tools/ConverterPage').then((m) => ({ default: m.ConverterPage })));
const BandwidthPage = lazy(() => import('./pages/tools/BandwidthPage').then((m) => ({ default: m.BandwidthPage })));
const ConfigDiffPage = lazy(() => import('./pages/tools/ConfigDiffPage').then((m) => ({ default: m.ConfigDiffPage })));
const ConfigLintPage = lazy(() => import('./pages/tools/ConfigLintPage').then((m) => ({ default: m.ConfigLintPage })));
const VendorCliPage = lazy(() => import('./pages/tools/VendorCliPage').then((m) => ({ default: m.VendorCliPage })));
const OpsCalcPage = lazy(() => import('./pages/tools/OpsCalcPage').then((m) => ({ default: m.OpsCalcPage })));
const OpticalPage = lazy(() => import('./pages/tools/OpticalPage').then((m) => ({ default: m.OpticalPage })));
const LanScanPage = lazy(() => import('./pages/tools/LanScanPage').then((m) => ({ default: m.LanScanPage })));
const PortScanPage = lazy(() => import('./pages/tools/PortScanPage').then((m) => ({ default: m.PortScanPage })));
const SysInfoPage = lazy(() => import('./pages/tools/SysInfoPage').then((m) => ({ default: m.SysInfoPage })));
const TlsCertPage = lazy(() => import('./pages/tools/TlsCertPage').then((m) => ({ default: m.TlsCertPage })));
const HttpTimingPage = lazy(() => import('./pages/tools/HttpTimingPage').then((m) => ({ default: m.HttpTimingPage })));
const ProxyTestPage = lazy(() => import('./pages/tools/ProxyTestPage').then((m) => ({ default: m.ProxyTestPage })));
const MonitorPage = lazy(() => import('./pages/tools/MonitorPage').then((m) => ({ default: m.MonitorPage })));
const SocketDebugPage = lazy(() => import('./pages/tools/SocketDebugPage').then((m) => ({ default: m.SocketDebugPage })));
const PmtudPage = lazy(() => import('./pages/tools/PmtudPage').then((m) => ({ default: m.PmtudPage })));
const WolPage = lazy(() => import('./pages/tools/WolPage').then((m) => ({ default: m.WolPage })));
const DiscoveryPage = lazy(() => import('./pages/tools/DiscoveryPage').then((m) => ({ default: m.DiscoveryPage })));
const IpMatrixPage = lazy(() => import('./pages/tools/IpMatrixPage').then((m) => ({ default: m.IpMatrixPage })));
const SyslogPage = lazy(() => import('./pages/tools/SyslogPage').then((m) => ({ default: m.SyslogPage })));
const TwampPage = lazy(() => import('./pages/tools/TwampPage').then((m) => ({ default: m.TwampPage })));
const FileServerPage = lazy(() => import('./pages/tools/FileServerPage').then((m) => ({ default: m.FileServerPage })));
const CutoverClockPage = lazy(() => import('./pages/tools/CutoverClockPage').then((m) => ({ default: m.CutoverClockPage })));
const SnmpPage = lazy(() => import('./pages/tools/SnmpPage').then((m) => ({ default: m.SnmpPage })));
const BenchPage = lazy(() => import('./pages/tools/BenchPage').then((m) => ({ default: m.BenchPage })));
const CapturePage = lazy(() => import('./pages/tools/CapturePage').then((m) => ({ default: m.CapturePage })));
const AssetsPage = lazy(() => import('./pages/tools/AssetsPage').then((m) => ({ default: m.AssetsPage })));
const WifiInfoPage = lazy(() => import('./pages/tools/WifiInfoPage').then((m) => ({ default: m.WifiInfoPage })));
const TerminalPage = lazy(() => import('./pages/tools/TerminalPage').then((m) => ({ default: m.TerminalPage })));
const TopologyPage = lazy(() => import('./pages/tools/TopologyPage').then((m) => ({ default: m.TopologyPage })));
const SharkPage = lazy(() => import('./pages/tools/SharkPage').then((m) => ({ default: m.SharkPage })));
const CutoverOpsPage = lazy(() => import('./pages/tools/CutoverOpsPage').then((m) => ({ default: m.CutoverOpsPage })));
const CheckupPage = lazy(() => import('./pages/tools/CheckupPage').then((m) => ({ default: m.CheckupPage })));
const LogWorkbenchPage = lazy(() => import('./pages/tools/LogWorkbenchPage').then((m) => ({ default: m.LogWorkbenchPage })));
const TextEditorPage = lazy(() => import('./pages/tools/TextEditorPage').then((m) => ({ default: m.TextEditorPage })));

function renderPathPage(p: string): React.ReactNode {
  if (p === '/new-tab') return <NewTabPage />;
  if (p === '/probe') return <ProbePage />;
  if (p === '/toolbox') return <ToolboxPage />;
  if (p === '/settings') return <SettingsPage />;
  if (p === '/desktop') return <DesktopPage />;
  if (p === '/extensions') return <ExtensionsPage />;
  if (p.startsWith('/plugin/')) {
    const pluginId = decodeURIComponent(p.slice('/plugin/'.length));
    return <PluginRunnerPage pluginId={pluginId} />;
  }
  if (p.startsWith('/tools/')) {
    const id = p.split('/')[2];
    switch (id) {
      case 'dns': return <DnsPage />;
      case 'site-check': return <SiteCheckPage />;
      case 'speedtest': return <SpeedtestPage />;
      case 'ip-geo': return <IpGeoPage />;
      case 'whois': return <WhoisPage />;
      case 'icp': return <IcpPage />;
      case 'api-debug': return <ApiDebugPage />;
      case 'har': return <HarPage />;
      case 'regex': return <RegexPage />;
      case 'ws-debug': return <WsDebugPage />;
      case 'reference': return <ReferencePage />;
      case 'codec': return <CodecPage />;
      case 'subnet': return <SubnetPage />;
      case 'converter': return <ConverterPage />;
      case 'bandwidth': return <BandwidthPage />;
      case 'config-diff': return <ConfigDiffPage />;
      case 'config-lint': return <ConfigLintPage />;
      case 'vendor-cli': return <VendorCliPage />;
      case 'ops-calc': return <OpsCalcPage />;
      case 'optical': return <OpticalPage />;
      case 'lan-scan': return <LanScanPage />;
      case 'port-scan': return <PortScanPage />;
      case 'sys-info': return <SysInfoPage />;
      case 'tls-cert': return <TlsCertPage />;
      case 'http-timing': return <HttpTimingPage />;
      case 'proxy-test': return <ProxyTestPage />;
      case 'monitor': return <MonitorPage />;
      case 'socket-debug': return <SocketDebugPage />;
      case 'pmtud': return <PmtudPage />;
      case 'wol': return <WolPage />;
      case 'service-discovery': return <DiscoveryPage />;
      case 'ip-matrix': return <IpMatrixPage />;
      case 'syslog': return <SyslogPage />;
      case 'twamp': return <TwampPage />;
      case 'file-server': return <FileServerPage />;
      case 'cutover-clock': return <CutoverClockPage />;
      case 'snmp': return <SnmpPage />;
      case 'bench': return <BenchPage />;
      case 'capture': return <CapturePage />;
      case 'assets': return <AssetsPage />;
      case 'wifi-info': return <WifiInfoPage />;
      case 'terminal': return null; // Hosted in PersistentTerminalHost so sessions NEVER disconnect on route/back changes
      case 'topology': return <TopologyPage />;
      case 'shark': return <SharkPage />;
      case 'cutover-ops': return <CutoverOpsPage />;
      case 'net-checkup': return <CheckupPage />;
      case 'log-workbench': return <LogWorkbenchPage />;
      case 'text-editor': return <TextEditorPage />;
      default: return <ToolboxPage />;
    }
  }
  return <OverviewPage />;
}

const WorkspaceTabPane: React.FC<{
  tab: WorkbenchTab;
  isActive: boolean;
  setTabActivity: (tabIdOrPath: string, activity: TabActivity | null) => void;
}> = React.memo(({ tab, isActive, setTabActivity }) => {
  const setActivity = useCallback(
    (act: TabActivity | null) => setTabActivity(tab.id, act),
    [tab.id, setTabActivity],
  );
  const tabRoute = useMemo(
    () => ({ path: tab.path, query: tab.query, moduleFilter: tab.moduleFilter }),
    [tab.path, tab.query, tab.moduleFilter],
  );
  const scopeValue = useMemo(
    () => ({ tabId: tab.id, isActive, tabRoute, setActivity }),
    [tab.id, isActive, tabRoute, setActivity],
  );
  return (
    <div
      className={`workbench-pane${isActive ? ' active' : ''}`}
      style={{ display: isActive ? 'block' : 'none' }}
      aria-hidden={!isActive}
    >
      <TabScopeProvider value={scopeValue}>
        <Suspense fallback={<div className="card" data-loading="true"><div className="empty-state">加载工具模块中...</div></div>}>
          {renderPathPage(tab.path)}
        </Suspense>
      </TabScopeProvider>
    </div>
  );
});

const RouterView: React.FC = () => {
  const { openTabs, activeTabId, route, setTabActivity } = useApp();
  const activeTab = openTabs.find((t) => t.id === activeTabId);
  const isTerminalActive =
    (activeTab ? activeTab.path === '/tools/terminal' : route.path === '/tools/terminal');
  const [terminalMounted, setTerminalMounted] = useState<boolean>(() => isTerminalActive);

  useEffect(() => {
    if (isTerminalActive && !terminalMounted) {
      setTerminalMounted(true);
    }
  }, [isTerminalActive, terminalMounted]);

  // Render every open non-terminal workspace tab keyed by unique `tab.id`, AND keep
  // TerminalPage mounted in a permanent app-level Keep-Alive container once visited so
  // back navigation, tab switches, or closing tabs can NEVER drop live SSH/Telnet/Serial sessions.
  return (
    <>
      {openTabs
        .filter((tab) => tab.path !== '/tools/terminal')
        .map((tab) => (
          <WorkspaceTabPane
            key={tab.id}
            tab={tab}
            isActive={!isTerminalActive && tab.id === activeTabId}
            setTabActivity={setTabActivity}
          />
        ))}
      {terminalMounted && (
        <div
          className={`workbench-pane${isTerminalActive ? ' active' : ''}`}
          style={{ display: isTerminalActive ? 'block' : 'none' }}
          aria-hidden={!isTerminalActive}
        >
          <Suspense fallback={<div className="card" data-loading="true"><div className="empty-state">加载运维终端中...</div></div>}>
            <TerminalPage isActiveOverride={isTerminalActive} />
          </Suspense>
        </div>
      )}
    </>
  );
};

function getStandaloneTerminalLaunch(): { standalone: boolean; attachSessionId: string | null } {
  if (typeof window === 'undefined') return { standalone: false, attachSessionId: null };
  const qs = new URLSearchParams(window.location.search);
  const hashRaw = window.location.hash.replace(/^#/, '');
  const [hashPath, hashQs] = hashRaw.split('?');
  const hParams = new URLSearchParams(hashQs || '');
  const standalone = qs.get('standalone') === 'terminal' || hashPath === '/terminal-standalone';
  const attachSessionId = qs.get('sid') || hParams.get('sid') || null;
  return { standalone, attachSessionId };
}

const StandaloneTerminalShell: React.FC<{ attachSessionId: string | null }> = ({ attachSessionId }) => {
  const { theme } = useApp();
  return (
    <>
      <main
        className="standalone-term-shell"
        style={{
          minHeight: '100vh',
          padding: '12px 16px 18px',
          background: 'var(--bg)',
          boxSizing: 'border-box',
        }}
      >
        <Suspense fallback={<div className="card" data-loading="true"><div className="empty-state">加载独立终端窗口...</div></div>}>
          <TerminalPage standalone initialAttachSessionId={attachSessionId} isActiveOverride />
        </Suspense>
      </main>
      <Toaster theme={theme} position="bottom-right" offset={16} richColors closeButton visibleToasts={4} />
    </>
  );
};

export const App: React.FC = () => {
  const launch = useMemo(() => getStandaloneTerminalLaunch(), []);
  if (launch.standalone) {
    return (
      <AppProvider>
        <StandaloneTerminalShell attachSessionId={launch.attachSessionId} />
      </AppProvider>
    );
  }
  return (
    <AppProvider>
      <PluginProvider>
        <ClockProvider>
          <Layout>
            <RouterView />
          </Layout>
        </ClockProvider>
      </PluginProvider>
    </AppProvider>
  );
};

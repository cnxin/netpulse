import React, { useEffect, useState } from 'react';
import {
  CheckCircle2,
  Download,
  FolderOpen,
  RefreshCw,
  RotateCw,
  ShieldCheck,
  Trash2,
} from 'lucide-react';
import { RELEASES_URL, WEB_VERSION } from '../data/tools';
import { useApp } from '../context/AppContext';
import {
  isTauriNative,
  nativeBridge,
  type RuntimeInfo,
  type UpdateCheckInfo,
  type VerifiedDownload,
} from '../services/nativeBridge';
import { readStorage, writeStorage } from '../utils/format';
import { Banner, PageHeader, Pill } from '../components/ui';

function fmtBytes(n: number): string {
  if (n >= 1024 * 1024) return `${(n / (1024 * 1024)).toFixed(2)} MB`;
  if (n >= 1024) return `${(n / 1024).toFixed(1)} KB`;
  return `${n} B`;
}

export const SettingsPage: React.FC = () => {
  const { theme, toggleTheme, privacy, togglePrivacy, toast } = useApp();
  const native = isTauriNative();

  const [runtime, setRuntime] = useState<RuntimeInfo | null>(null);
  const [proxyMode, setProxyMode] = useState<'system' | 'direct' | 'http'>(() =>
    readStorage<'system' | 'direct' | 'http'>('np_v3_proxy_mode', 'system'),
  );
  const [proxyUrl, setProxyUrl] = useState(() => readStorage('np_v3_proxy_url', 'http://127.0.0.1:7890'));
  const [mirrorPrefix, setMirrorPrefix] = useState(() => readStorage('np_v3_mirror_prefix', ''));

  const [checking, setChecking] = useState(false);
  const [downloading, setDownloading] = useState(false);
  const [applying, setApplying] = useState(false);
  const [checkInfo, setCheckInfo] = useState<UpdateCheckInfo | null>(null);
  const [verified, setVerified] = useState<VerifiedDownload | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!native) return;
    void nativeBridge.getRuntimeInfo().then(setRuntime).catch(() => {});
  }, [native]);

  const saveNetPrefs = (nextMode: 'system' | 'direct' | 'http', nextProxy: string, nextMirror: string) => {
    setProxyMode(nextMode);
    setProxyUrl(nextProxy);
    setMirrorPrefix(nextMirror);
    writeStorage('np_v3_proxy_mode', nextMode);
    writeStorage('np_v3_proxy_url', nextProxy);
    writeStorage('np_v3_mirror_prefix', nextMirror);
    toast('已保存代理与镜像设置');
  };

  const handleCheck = async () => {
    setChecking(true);
    setError(null);
    setVerified(null);
    try {
      const info = await nativeBridge.updaterCheck(proxyMode, proxyMode === 'http' ? proxyUrl : undefined);
      setCheckInfo(info);
      toast(info.hasUpdate ? `发现新版本 v${info.latestVersion}` : '当前已是最新版本');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setChecking(false);
    }
  };

  const handleDownload = async () => {
    if (!checkInfo?.asset) return;
    setDownloading(true);
    setError(null);
    try {
      const dl = await nativeBridge.updaterDownloadAndVerify({
        version: checkInfo.latestVersion ?? '',
        asset: checkInfo.asset,
        checksumsUrl: checkInfo.checksumsUrl,
        proxyMode,
        proxyUrl: proxyMode === 'http' ? proxyUrl : undefined,
        mirrorPrefix: mirrorPrefix.trim() || undefined,
      });
      setVerified(dl);
      toast('SHA-256 校验通过，可立即原地替换重启');
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setDownloading(false);
    }
  };

  const handleApply = async () => {
    if (!verified) return;
    setApplying(true);
    setError(null);
    try {
      const res = await nativeBridge.updaterApplyAndRestart(verified.filePath, verified.sha256Hex);
      toast(res.message);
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

  const isMobileOs = runtime?.os === 'android' || runtime?.os === 'ios';

  return (
    <div className="stack">
      <PageHeader
        title="设置与原生自更新"
        subtitle="主题偏好、隐私脱敏、系统代理与 Arke 风格 Rust 原生单文件自更新"
        badge={<Pill tone="accent" mono>{runtime ? `v${runtime.appVersion} (${runtime.os}/${runtime.arch})` : WEB_VERSION}</Pill>}
      />

      <div className="card">
        <div style={{ fontWeight: 700, fontSize: 15, marginBottom: 12 }}>界面与隐私</div>
        <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '8px 0', borderBottom: '1px solid var(--border)' }}>
          <div>
            <div style={{ fontWeight: 600, fontSize: 13.5 }}>外观主题</div>
            <div style={{ fontSize: 12, color: 'var(--muted)' }}>浅色极简 / 深色监控双主题实时切换</div>
          </div>
          <button type="button" className="btn btn-sm" onClick={toggleTheme}>
            当前：{theme === 'light' ? '浅色' : '深色'}（点击切换）
          </button>
        </div>
        <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '8px 0' }}>
          <div>
            <div style={{ fontWeight: 600, fontSize: 13.5 }}>全局隐私脱敏</div>
            <div style={{ fontSize: 12, color: 'var(--muted)' }}>隐藏公网 IP、归属地等敏感字段，适合截屏与演示</div>
          </div>
          <button type="button" className="btn btn-sm" onClick={togglePrivacy}>
            {privacy ? '已开启脱敏' : '未开启'}
          </button>
        </div>
      </div>

      <div className="card">
        <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', marginBottom: 12 }}>
          <div>
            <div className="row" style={{ gap: 8 }}>
              <span style={{ fontWeight: 700, fontSize: 15 }}>Rust 原生应用内更新（零 PowerShell）</span>
              <Pill tone="ok" sq><ShieldCheck size={12} /> SHA-256 强制复验</Pill>
            </div>
            <div style={{ fontSize: 12, color: 'var(--muted)', marginTop: 3 }}>
              Windows 采用单 exe 原地原子重命名替换（参考 Arke），无需外部脚本且不带浏览器 Mark of the Web，失败原地回滚不闪退。
            </div>
          </div>
          {native && (
            <button type="button" className="btn btn-cta" onClick={() => void handleCheck()} disabled={checking || downloading}>
              <RefreshCw size={14} className={checking ? 'spin' : ''} />
              {checking ? '检查中…' : '检查更新'}
            </button>
          )}
        </div>

        {!native ? (
          <Banner tone="accent">
            当前运行在纯静态 Web 模式，刷新页面即可获取最新网页版；如需原生桌面端请前往{' '}
            <a href={RELEASES_URL} target="_blank" rel="noreferrer">GitHub Releases</a>。
          </Banner>
        ) : (
          <div className="stack" style={{ gap: 12 }}>
            <div className="row-wrap" style={{ gap: 10, alignItems: 'flex-end' }}>
              <div style={{ width: 160 }}>
                <label className="label">代理模式</label>
                <select
                  className="input"
                  value={proxyMode}
                  onChange={(e) => saveNetPrefs(e.target.value as 'system' | 'direct' | 'http', proxyUrl, mirrorPrefix)}
                >
                  <option value="system">跟随系统代理</option>
                  <option value="direct">直连</option>
                  <option value="http">手动 HTTP 代理</option>
                </select>
              </div>
              {proxyMode === 'http' && (
                <div style={{ width: 220 }}>
                  <label className="label">代理地址</label>
                  <input
                    className="input mono"
                    value={proxyUrl}
                    onChange={(e) => setProxyUrl(e.target.value)}
                    placeholder="http://127.0.0.1:7890"
                  />
                </div>
              )}
              <div style={{ flex: '1 1 200px', minWidth: 0, maxWidth: '100%' }}>
                <label className="label">自定义 HTTPS 加速镜像前缀（可选，校验仍走官方 api.github.com）</label>
                <input
                  className="input mono"
                  style={{ width: '100%' }}
                  value={mirrorPrefix}
                  onChange={(e) => setMirrorPrefix(e.target.value)}
                  placeholder="留空直连官方（例：https://your-mirror.example.com/）"
                />
              </div>
              <button
                type="button"
                className="btn btn-sm"
                onClick={() => saveNetPrefs(proxyMode, proxyUrl, mirrorPrefix)}
              >
                保存网络设置
              </button>
            </div>

            {error && <Banner tone="err">{error}</Banner>}

            {checkInfo && (
              <div className="card" style={{ background: 'var(--surface2)', margin: 0 }}>
                <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 8 }}>
                  <div className="row" style={{ gap: 8 }}>
                    <strong>{checkInfo.hasUpdate ? `发现新版本 v${checkInfo.latestVersion}` : `当前已是最新（v${checkInfo.currentVersion}）`}</strong>
                    <Pill sq>{checkInfo.routeLabel}</Pill>
                    {checkInfo.asset && <Pill mono sq>{fmtBytes(checkInfo.asset.sizeBytes)}</Pill>}
                  </div>
                </div>
                {checkInfo.releaseNotes && (
                  <pre className="mono" style={{ fontSize: 12, whiteSpace: 'pre-wrap', maxHeight: 160, overflow: 'auto', margin: '8px 0' }}>
                    {checkInfo.releaseNotes}
                  </pre>
                )}
                {verified ? (
                  <div className="stack" style={{ gap: 8, marginTop: 8 }}>
                    <Banner tone="ok">
                      <CheckCircle2 size={14} /> 已校验通过：{verified.fileName}（SHA-256: <span className="mono">{verified.sha256Hex.slice(0, 20)}…</span>）
                    </Banner>
                    <div className="row-wrap" style={{ gap: 8 }}>
                      <button type="button" className="btn btn-cta" onClick={() => void handleApply()} disabled={applying}>
                        <RotateCw size={14} className={applying ? 'spin' : ''} />
                        {applying ? '正在原地替换并验证启动…' : '立即原地替换并重启'}
                      </button>
                      <button type="button" className="btn btn-sm" onClick={() => void nativeBridge.updaterOpenCacheDir()}>
                        <FolderOpen size={14} />
                        打开更新目录
                      </button>
                    </div>
                  </div>
                ) : (
                  checkInfo.hasUpdate && checkInfo.asset && (
                    <div className="row-wrap" style={{ gap: 8, marginTop: 8 }}>
                      <button type="button" className="btn btn-cta" onClick={() => void handleDownload()} disabled={downloading}>
                        <Download size={14} />
                        {downloading ? '下载并校验 SHA-256 中…' : '下载并校验 SHA-256'}
                      </button>
                      <a href={checkInfo.releaseUrl} target="_blank" rel="noreferrer" className="btn btn-sm">
                        在浏览器打开 Release
                      </a>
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
    </div>
  );
};

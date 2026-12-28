import React, { useEffect, useState } from 'react';
import { Puzzle, RefreshCw, Shield } from 'lucide-react';
import { usePlugins } from '../context/PluginContext';
import { useApp } from '../context/AppContext';
import { PluginHostFrame } from '../components/PluginHostFrame';
import { Banner, PageHeader, Pill } from '../components/ui';
import { PLUGIN_PERMISSION_META, type PluginPermission } from '../utils/pluginSdk';

export const PluginRunnerPage: React.FC<{ pluginId: string }> = ({ pluginId }) => {
  const { extensions, readPluginEntry, refreshPlugins, getEffectivePermissions } = usePlugins();
  const { navigate } = useApp();
  const ext = extensions.find((e) => e.id === pluginId);
  const effectivePermissions = ext ? getEffectivePermissions(ext) : [];
  const effectiveSet = new Set(effectivePermissions);

  const [html, setHtml] = useState<string | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [reloadKey, setReloadKey] = useState(0);

  useEffect(() => {
    let active = true;
    setErr(null);
    void readPluginEntry(pluginId)
      .then((bundle) => {
        if (!active) return;
        if (!bundle.html) {
          setErr('该扩展未提供 UI 入口文件');
          setHtml(null);
        } else {
          setHtml(bundle.html);
        }
      })
      .catch((e) => {
        if (!active) return;
        setErr(e instanceof Error ? e.message : String(e));
        setHtml(null);
      });
    return () => {
      active = false;
    };
  }, [pluginId, reloadKey, readPluginEntry]);

  if (!ext) {
    return (
      <div className="stack">
        <PageHeader title="扩展未安装" subtitle={`未找到扩展 ${pluginId}`} back />
        <Banner tone="warn">
          该扩展可能已被卸载或尚未安装，请前往「扩展中心」管理。
        </Banner>
        <div>
          <button type="button" className="btn btn-primary" onClick={() => navigate('/extensions')}>
            前往扩展中心
          </button>
        </div>
      </div>
    );
  }

  return (
    <div className="stack">
      <PageHeader
        title={ext.name}
        subtitle={ext.description || `扩展 ID：${ext.id}`}
        back
        badge={
          <Pill tone={ext.source === 'dev_dir' ? 'warn' : 'accent'} mono>
            v{ext.version} · {ext.source === 'dev_dir' ? '开发热载' : '沙盒运行'}
          </Pill>
        }
        actions={
          <div className="row-wrap" style={{ gap: 6 }}>
            <button
              type="button"
              className="btn btn-sm"
              onClick={async () => {
                await refreshPlugins();
                setReloadKey((k) => k + 1);
              }}
            >
              <RefreshCw size={13} /> 重载扩展
            </button>
            <button type="button" className="btn btn-sm" onClick={() => navigate('/extensions')}>
              <Puzzle size={13} /> 扩展中心
            </button>
          </div>
        }
      />

      <div className="row-wrap" style={{ gap: 6, alignItems: 'center', fontSize: 12, color: 'var(--muted)' }}>
        <Shield size={13} />
        <span>沙盒隔离运行（无凭据库访问权）· 生效权限 ({effectivePermissions.length}/{ext.permissions.length})：</span>
        {ext.permissions.length === 0 ? (
          <Pill tone="ok" sq>无敏感权限</Pill>
        ) : (
          ext.permissions.map((p) => {
            const granted = effectiveSet.has(p);
            return (
              <Pill key={p} tone={granted ? 'neutral' : 'warn'} sq title={granted ? '已授予' : '已在扩展中心手动禁用'}>
                {granted ? '' : '已禁用 · '}
                {PLUGIN_PERMISSION_META[p as PluginPermission]?.label ?? p}
              </Pill>
            );
          })
        )}
      </div>

      {err && <Banner tone="err">{err}</Banner>}

      {html && (
        <PluginHostFrame
          pluginId={ext.id}
          rawHtml={html}
          permissions={effectivePermissions}
          reloadKey={reloadKey}
        />
      )}
    </div>
  );
};

import React, { useEffect, useMemo, useRef } from 'react';
import { useApp } from '../context/AppContext';
import { isTauriNative, nativeBridge, type SnmpTargetConfig } from '../services/nativeBridge';
import {
  injectPluginSdkIntoHtml,
  type ThemeTokensPayload,
} from '../utils/pluginSdk';
import { writeDiffHandoff, writeLintHandoff, writeTerminalScriptHandoff } from '../utils/terminalHelpers';
import { stageTopologyHandoff, type NeighborRecord, type TopoVendor } from '../utils/topologyEngine';

const HOST_CSS_VARS = [
  '--bg',
  '--surface',
  '--surface-2',
  '--surface-hover',
  '--ink',
  '--ink-2',
  '--muted',
  '--border',
  '--border-strong',
  '--accent',
  '--accent-soft',
  '--ok',
  '--ok-soft',
  '--warn',
  '--warn-soft',
  '--err',
  '--err-soft',
  '--font-sans',
  '--font-mono',
];

function readThemeTokens(theme: 'light' | 'dark'): ThemeTokensPayload {
  const vars: Record<string, string> = {};
  if (typeof window !== 'undefined') {
    const cs = window.getComputedStyle(document.documentElement);
    for (const key of HOST_CSS_VARS) {
      const val = cs.getPropertyValue(key).trim();
      if (val) vars[key] = val;
    }
  }
  return { theme, vars };
}

function webPluginStorageKey(pluginId: string): string {
  return `np_v3_plug_kv_${pluginId}`;
}

export const PluginHostFrame: React.FC<{
  pluginId: string;
  rawHtml: string;
  permissions: string[];
  reloadKey?: number;
}> = ({ pluginId, rawHtml, permissions, reloadKey = 0 }) => {
  const { theme, toast, navigate } = useApp();
  const native = isTauriNative();
  const iframeRef = useRef<HTMLIFrameElement | null>(null);
  // Maps opaque handleId -> approved disk path chosen interactively by the user (prevents path traversal).
  const fileHandlesRef = useRef<Map<string, string>>(new Map());

  const sessionToken = useMemo(
    () => `np_plug_${pluginId}_${reloadKey}_${Math.random().toString(36).slice(2, 12)}`,
    [pluginId, reloadKey],
  );

  const srcDoc = useMemo(() => {
    const tokens = readThemeTokens(theme);
    return injectPluginSdkIntoHtml(rawHtml, pluginId, sessionToken, tokens);
  }, [rawHtml, pluginId, sessionToken]); // eslint-disable-line react-hooks/exhaustive-deps

  // Push live theme token updates whenever user switches Light/Dark without reloading plugin state.
  useEffect(() => {
    const win = iframeRef.current?.contentWindow;
    if (!win) return;
    const payload = readThemeTokens(theme);
    win.postMessage({ __npHostTheme: true, token: sessionToken, ...payload }, '*');
  }, [theme, sessionToken]);

  useEffect(() => {
    const permSet = new Set(permissions);

    const reply = (id: number, ok: boolean, result?: unknown, error?: string) => {
      iframeRef.current?.contentWindow?.postMessage(
        { __npHostReply: true, token: sessionToken, id, ok, result, error },
        '*',
      );
    };

    const requirePerm = (perm: string) => {
      if (!permSet.has(perm)) {
        throw new Error(`权限不足：该扩展未声明「${perm}」权限`);
      }
    };

    const onMessage = async (ev: MessageEvent) => {
      if (ev.source !== iframeRef.current?.contentWindow) return;
      const msg = ev.data as {
        __npPluginRpc?: boolean;
        token?: string;
        id?: number;
        method?: string;
        params?: Record<string, unknown>;
      };
      if (!msg?.__npPluginRpc || msg.token !== sessionToken || typeof msg.id !== 'number') return;

      const reqId = msg.id;
      const method = String(msg.method ?? '');
      const params = msg.params ?? {};

      try {
        switch (method) {
          case 'ui.toast': {
            toast(String(params.message ?? '').slice(0, 180));
            reply(reqId, true, true);
            return;
          }
          case 'clipboard.write': {
            requirePerm('clipboard');
            await navigator.clipboard.writeText(String(params.text ?? ''));
            reply(reqId, true, true);
            return;
          }
          case 'storage.get': {
            requirePerm('storage:plugin');
            const key = String(params.key ?? '').trim();
            if (!key) throw new Error('无效的存储键名');
            if (native) {
              const v = await nativeBridge.pluginsStorageGet(pluginId, key);
              reply(reqId, true, v);
            } else {
              const raw = window.localStorage.getItem(webPluginStorageKey(pluginId));
              const map = raw ? (JSON.parse(raw) as Record<string, unknown>) : {};
              reply(reqId, true, map[key] ?? null);
            }
            return;
          }
          case 'storage.set': {
            requirePerm('storage:plugin');
            const key = String(params.key ?? '').trim();
            if (!key) throw new Error('无效的存储键名');
            if (native) {
              await nativeBridge.pluginsStorageSet(pluginId, key, params.value ?? null);
            } else {
              const raw = window.localStorage.getItem(webPluginStorageKey(pluginId));
              const map = raw ? (JSON.parse(raw) as Record<string, unknown>) : {};
              map[key] = params.value ?? null;
              window.localStorage.setItem(webPluginStorageKey(pluginId), JSON.stringify(map));
            }
            reply(reqId, true, true);
            return;
          }
          case 'storage.delete': {
            requirePerm('storage:plugin');
            const key = String(params.key ?? '').trim();
            if (native) {
              await nativeBridge.pluginsStorageDelete(pluginId, key);
            } else {
              const raw = window.localStorage.getItem(webPluginStorageKey(pluginId));
              const map = raw ? (JSON.parse(raw) as Record<string, unknown>) : {};
              delete map[key];
              window.localStorage.setItem(webPluginStorageKey(pluginId), JSON.stringify(map));
            }
            reply(reqId, true, true);
            return;
          }
          case 'fs.openFile': {
            requirePerm('fs:pick');
            if (!native) throw new Error('本地文件读写仅在桌面端客户端可用');
            const picked = await nativeBridge.pickOpenFile('选择文件（供扩展打开）');
            if (!picked) {
              reply(reqId, true, null);
              return;
            }
            const file = await nativeBridge.textReadFile(
              picked,
              typeof params.forcedCharset === 'string' ? params.forcedCharset : undefined,
            );
            const handleId = `fh_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`;
            fileHandlesRef.current.set(handleId, file.path);
            reply(reqId, true, {
              handleId,
              fileName: file.fileName,
              content: file.content,
              charset: file.charset,
              lineEnding: file.lineEnding,
              sizeBytes: file.sizeBytes,
            });
            return;
          }
          case 'fs.saveFile': {
            requirePerm('fs:pick');
            if (!native) throw new Error('本地文件写回仅在桌面端客户端可用');
            const handleId = typeof params.handleId === 'string' ? params.handleId : '';
            let targetPath = handleId ? fileHandlesRef.current.get(handleId) : undefined;
            if (!targetPath) {
              const picked = await nativeBridge.pickSaveFile(
                typeof params.suggestedName === 'string' ? params.suggestedName : 'output.txt',
              );
              if (!picked) {
                reply(reqId, true, null);
                return;
              }
              targetPath = picked;
            }
            const saved = await nativeBridge.textWriteFile({
              path: targetPath,
              content: String(params.content ?? ''),
              charset: typeof params.charset === 'string' ? params.charset : undefined,
              lineEnding: typeof params.lineEnding === 'string' ? params.lineEnding : undefined,
            });
            const nextHandle = handleId && fileHandlesRef.current.has(handleId)
              ? handleId
              : `fh_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`;
            fileHandlesRef.current.set(nextHandle, saved.path);
            reply(reqId, true, {
              handleId: nextHandle,
              fileName: saved.fileName,
              sizeBytes: saved.sizeBytes,
              charset: saved.charset,
              lineEnding: saved.lineEnding,
            });
            return;
          }
          case 'net.ping': {
            requirePerm('net:ping');
            const host = String(params.host ?? '').trim();
            const count = Math.max(1, Math.min(10, Number(params.count ?? 3) || 3));
            if (!host) throw new Error('目标主机不能为空');
            if (!native) throw new Error('原生 ICMP Ping 需在桌面或手机客户端运行');
            const res = await nativeBridge.ping(host, count);
            reply(reqId, true, res);
            return;
          }
          case 'net.tcping': {
            requirePerm('net:tcping');
            const host = String(params.host ?? '').trim();
            const port = Math.trunc(Number(params.port ?? 443));
            if (!host) throw new Error('目标主机不能为空');
            if (!Number.isFinite(port) || port < 1 || port > 65535) throw new Error('端口号必须在 1–65535 之间');
            if (!native) throw new Error('原生 TCPing 需在桌面或手机客户端运行');
            const res = await nativeBridge.tcping(host, port, 3000);
            reply(reqId, true, res);
            return;
          }
          case 'net.tlsInspect': {
            requirePerm('net:tls');
            const host = String(params.host ?? '').trim();
            const port = Math.trunc(Number(params.port ?? 443));
            if (!host) throw new Error('目标域名不能为空');
            if (!Number.isFinite(port) || port < 1 || port > 65535) throw new Error('端口号必须在 1–65535 之间');
            if (!native) throw new Error('原生 TLS 证书检测需在桌面或手机客户端运行');
            const res = await nativeBridge.tlsInspect(host, port, undefined, undefined, 8000);
            reply(reqId, true, res);
            return;
          }
          case 'net.httpFetch': {
            requirePerm('net:http');
            const url = String(params.url ?? '').trim();
            if (!/^https?:\/\//i.test(url)) throw new Error('仅允许 http:// 或 https:// 请求');
            if (!native) throw new Error('宿主 HTTP 代理请求需在桌面或手机客户端运行');
            const res = await nativeBridge.httpRequest({
              url,
              method: String(params.method ?? 'GET'),
              headers: (params.headers as Record<string, string>) ?? {},
              body: typeof params.body === 'string' ? params.body : undefined,
              timeoutMs: 15000,
            });
            reply(reqId, true, res);
            return;
          }
          case 'net.snmpGet': {
            requirePerm('net:snmp');
            if (!native) throw new Error('原生 SNMP 查询需在桌面或手机客户端运行');
            const rawCfg = (params.cfg ?? {}) as Record<string, unknown>;
            const host = String(rawCfg.host ?? '').trim();
            if (!host) throw new Error('SNMP 目标主机不能为空');
            const oids = Array.isArray(params.oids)
              ? params.oids.map((o) => String(o ?? '').trim()).filter(Boolean).slice(0, 40)
              : [];
            if (oids.length === 0) throw new Error('请至少提供 1 个有效 OID');
            const cfg: SnmpTargetConfig = {
              host,
              port: typeof rawCfg.port === 'number' ? rawCfg.port : 161,
              version: rawCfg.version === 'v1' || rawCfg.version === 'v3' ? rawCfg.version : 'v2c',
              community: typeof rawCfg.community === 'string' ? rawCfg.community : 'public',
              v3Username: typeof rawCfg.v3Username === 'string' ? rawCfg.v3Username : undefined,
              v3SecLevel:
                rawCfg.v3SecLevel === 'noAuthNoPriv' ||
                rawCfg.v3SecLevel === 'authNoPriv' ||
                rawCfg.v3SecLevel === 'authPriv'
                  ? rawCfg.v3SecLevel
                  : undefined,
              v3AuthProto:
                rawCfg.v3AuthProto === 'md5' || rawCfg.v3AuthProto === 'sha1' || rawCfg.v3AuthProto === 'sha256'
                  ? rawCfg.v3AuthProto
                  : undefined,
              v3AuthPassword: typeof rawCfg.v3AuthPassword === 'string' ? rawCfg.v3AuthPassword : undefined,
              v3PrivProto: rawCfg.v3PrivProto === 'aes128' ? 'aes128' : undefined,
              v3PrivPassword: typeof rawCfg.v3PrivPassword === 'string' ? rawCfg.v3PrivPassword : undefined,
              timeoutMs: Math.min(10000, Math.max(1000, Number(rawCfg.timeoutMs ?? 3000) || 3000)),
            };
            const res = await nativeBridge.snmpGet(cfg, oids);
            reply(reqId, true, res);
            return;
          }
          case 'net.snmpWalk': {
            requirePerm('net:snmp');
            if (!native) throw new Error('原生 SNMP WALK 需在桌面或手机客户端运行');
            const rawCfg = (params.cfg ?? {}) as Record<string, unknown>;
            const host = String(rawCfg.host ?? '').trim();
            const rootOid = String(params.rootOid ?? '').trim();
            if (!host) throw new Error('SNMP 目标主机不能为空');
            if (!/^\d+(?:\.\d+)+$/.test(rootOid)) throw new Error('无效的 SNMP Root OID 格式');
            const maxRows = Math.min(250, Math.max(1, Number(params.maxRows ?? 120) || 120));
            const cfg: SnmpTargetConfig = {
              host,
              port: typeof rawCfg.port === 'number' ? rawCfg.port : 161,
              version: rawCfg.version === 'v1' || rawCfg.version === 'v3' ? rawCfg.version : 'v2c',
              community: typeof rawCfg.community === 'string' ? rawCfg.community : 'public',
              v3Username: typeof rawCfg.v3Username === 'string' ? rawCfg.v3Username : undefined,
              v3SecLevel:
                rawCfg.v3SecLevel === 'noAuthNoPriv' ||
                rawCfg.v3SecLevel === 'authNoPriv' ||
                rawCfg.v3SecLevel === 'authPriv'
                  ? rawCfg.v3SecLevel
                  : undefined,
              v3AuthProto:
                rawCfg.v3AuthProto === 'md5' || rawCfg.v3AuthProto === 'sha1' || rawCfg.v3AuthProto === 'sha256'
                  ? rawCfg.v3AuthProto
                  : undefined,
              v3AuthPassword: typeof rawCfg.v3AuthPassword === 'string' ? rawCfg.v3AuthPassword : undefined,
              v3PrivProto: rawCfg.v3PrivProto === 'aes128' ? 'aes128' : undefined,
              v3PrivPassword: typeof rawCfg.v3PrivPassword === 'string' ? rawCfg.v3PrivPassword : undefined,
              timeoutMs: Math.min(10000, Math.max(1000, Number(rawCfg.timeoutMs ?? 3000) || 3000)),
            };
            const res = await nativeBridge.snmpWalk(cfg, rootOid, maxRows);
            reply(reqId, true, res);
            return;
          }
          case 'handoff.toDiff': {
            requirePerm('handoff:diff');
            writeDiffHandoff('before', String(params.text ?? ''), String(params.label ?? pluginId));
            navigate('/tools/config-diff', { newTab: true });
            reply(reqId, true, true);
            return;
          }
          case 'handoff.toLint': {
            requirePerm('handoff:lint');
            writeLintHandoff(String(params.text ?? ''), String(params.label ?? pluginId));
            navigate('/tools/config-lint', { newTab: true });
            reply(reqId, true, true);
            return;
          }
          case 'handoff.toTerminal': {
            requirePerm('handoff:terminal');
            writeTerminalScriptHandoff(String(params.text ?? ''), String(params.label ?? pluginId));
            navigate('/tools/terminal', { newTab: true });
            reply(reqId, true, true);
            return;
          }
          case 'handoff.toTopology': {
            requirePerm('handoff:topology');
            const p = (params.payload ?? {}) as Record<string, unknown>;
            const rawNeighbors = Array.isArray(p.neighbors) ? p.neighbors : [];
            const sanitized: NeighborRecord[] = rawNeighbors
              .slice(0, 500)
              .map((item) => {
                const r = (item ?? {}) as Record<string, unknown>;
                return {
                  localDevice: String(r.localDevice ?? '').trim(),
                  localIp: typeof r.localIp === 'string' ? r.localIp.trim() || undefined : undefined,
                  localPort: String(r.localPort ?? '—').trim() || '—',
                  remoteDevice: String(r.remoteDevice ?? '').trim(),
                  remotePort: String(r.remotePort ?? '—').trim() || '—',
                  remoteIp: typeof r.remoteIp === 'string' ? r.remoteIp.trim() || undefined : undefined,
                  remotePlatform: typeof r.remotePlatform === 'string' ? r.remotePlatform.slice(0, 120) : undefined,
                  protocol: (
                    r.protocol === 'CDP' || r.protocol === 'SNMP-LLDP' || r.protocol === 'SNMP-CDP' || r.protocol === 'MANUAL'
                      ? r.protocol
                      : 'LLDP'
                  ) as NeighborRecord['protocol'],
                  vendor: (typeof r.vendor === 'string' ? r.vendor : 'unknown') as TopoVendor,
                };
              })
              .filter((r) => r.localDevice && r.remoteDevice);
            stageTopologyHandoff({
              sourceLabel: String(p.sourceLabel ?? pluginId),
              localDevice: typeof p.localDevice === 'string' ? p.localDevice.trim() || undefined : undefined,
              localIp: typeof p.localIp === 'string' ? p.localIp.trim() || undefined : undefined,
              vendor: (typeof p.vendor === 'string' ? p.vendor : undefined) as TopoVendor | undefined,
              neighbors: sanitized,
              rawText: typeof p.rawText === 'string' ? p.rawText.slice(0, 200_000) : undefined,
              createdAt: Date.now(),
            });
            navigate('/tools/topology', { newTab: true });
            reply(reqId, true, { count: sanitized.length });
            return;
          }
          default:
            throw new Error(`未知或不支持的扩展方法: ${method}`);
        }
      } catch (err) {
        reply(reqId, false, undefined, err instanceof Error ? err.message : String(err));
      }
    };

    window.addEventListener('message', onMessage);
    return () => window.removeEventListener('message', onMessage);
  }, [pluginId, permissions, sessionToken, native, toast, navigate]);

  return (
    <iframe
      ref={iframeRef}
      key={sessionToken}
      title={`NetPulse Plugin ${pluginId}`}
      sandbox="allow-scripts"
      srcDoc={srcDoc}
      style={{
        width: '100%',
        minHeight: 'calc(100vh - 210px)',
        height: '72vh',
        border: '1px solid var(--border)',
        borderRadius: 14,
        background: 'var(--bg)',
      }}
    />
  );
};

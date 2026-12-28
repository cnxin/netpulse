/**
 * NetPulse v3 Plugin SDK, permission metadata, sandbox iframe injector,
 * declarative rules schema, official extension catalog, and pure-JS `.nppkg` builder.
 */

export type PluginPermission =
  | 'fs:pick'
  | 'clipboard'
  | 'storage:plugin'
  | 'net:ping'
  | 'net:tcping'
  | 'net:tls'
  | 'net:http'
  | 'net:snmp'
  | 'handoff:diff'
  | 'handoff:lint'
  | 'handoff:terminal'
  | 'handoff:topology';

export interface PermissionMeta {
  id: PluginPermission;
  label: string;
  description: string;
  risk: 'low' | 'medium';
}

export const PLUGIN_PERMISSION_META: Record<PluginPermission, PermissionMeta> = {
  'storage:plugin': {
    id: 'storage:plugin',
    label: '扩展隔离存储',
    description: '读写本扩展专属的本地键值对配置（无法读取主程序或其他扩展数据）',
    risk: 'low',
  },
  clipboard: {
    id: 'clipboard',
    label: '写入剪贴板',
    description: '将结果文本复制到系统剪贴板',
    risk: 'low',
  },
  'handoff:diff': {
    id: 'handoff:diff',
    label: '联动配置对比',
    description: '将生成的文本送入「配置对比 Diff」页面',
    risk: 'low',
  },
  'handoff:lint': {
    id: 'handoff:lint',
    label: '联动规范体检',
    description: '将配置送入「配置规范体检」页面进行离线扫描',
    risk: 'low',
  },
  'handoff:terminal': {
    id: 'handoff:terminal',
    label: '联动运维终端',
    description: '将脚本送入「运维终端」批量发送框（需人工确认执行，且无法读取凭据）',
    risk: 'medium',
  },
  'handoff:topology': {
    id: 'handoff:topology',
    label: '联动网络拓扑',
    description: '将解析的设备节点与邻居链路推送至「网络拓扑发现」画布渲染与导出',
    risk: 'low',
  },
  'fs:pick': {
    id: 'fs:pick',
    label: '用户选定文件读写',
    description: '仅可读写用户通过系统文件框手动选定的文件，无法遍历或访问任意磁盘路径',
    risk: 'medium',
  },
  'net:ping': {
    id: 'net:ping',
    label: '网络连通探测',
    description: '调用宿主 ICMP Ping 能力探测目标主机',
    risk: 'medium',
  },
  'net:tcping': {
    id: 'net:tcping',
    label: 'TCP 端口探测',
    description: '调用宿主 TCPing 探测指定主机端口连通性与握手延迟',
    risk: 'medium',
  },
  'net:tls': {
    id: 'net:tls',
    label: 'TLS 证书检测',
    description: '调用宿主探测目标站点的 TLS 证书链、有效期与 SAN 域名',
    risk: 'low',
  },
  'net:http': {
    id: 'net:http',
    label: '发起 HTTP 请求',
    description: '通过宿主发起 HTTP / HTTPS 接口调用（可用于对接内部 CMDB / 工单接口）',
    risk: 'medium',
  },
  'net:snmp': {
    id: 'net:snmp',
    label: 'SNMP 查询',
    description: '调用宿主 SNMP GET / WALK 查询网络设备 OID（凭据仅存当前会话内存）',
    risk: 'medium',
  },
};

export interface PermissionRiskSummary {
  level: 'none' | 'low' | 'medium';
  mediumPerms: string[];
  lowPerms: string[];
}

export function inspectPluginPermissions(permissions: string[]): PermissionRiskSummary {
  const mediumPerms: string[] = [];
  const lowPerms: string[] = [];
  for (const p of permissions) {
    const meta = PLUGIN_PERMISSION_META[p as PluginPermission];
    if (!meta || meta.risk === 'medium') mediumPerms.push(p);
    else lowPerms.push(p);
  }
  const level = mediumPerms.length > 0 ? 'medium' : lowPerms.length > 0 ? 'low' : 'none';
  return { level, mediumPerms, lowPerms };
}

export function resolveEffectivePermissions(declared: string[], revoked: string[] = []): string[] {
  if (!revoked || revoked.length === 0) return [...declared];
  const rev = new Set(revoked);
  return declared.filter((p) => !rev.has(p));
}

export type WorkspacePresetId = 'all' | 'netops' | 'diag-lite' | 'dev-debug';

export interface WorkspacePresetMeta {
  id: WorkspacePresetId;
  label: string;
  description: string;
  /** When `null`, enables all tools; otherwise keeps ONLY these built-in tool IDs visible. */
  keepToolIds: string[] | null;
}

export const WORKSPACE_TRIM_PRESETS: WorkspacePresetMeta[] = [
  {
    id: 'all',
    label: '全功能工作台',
    description: '显示全部内置网络、抓包、运维与开发工具',
    keepToolIds: null,
  },
  {
    id: 'netops',
    label: '网工运维精简',
    description: '聚焦终端、拓扑、Shark 抓包、SNMP、配置对比/体检、割接、资产、子网、CLI 速查与大日志',
    keepToolIds: [
      'terminal',
      'topology',
      'shark',
      'snmp',
      'config-diff',
      'config-lint',
      'cutover-ops',
      'cutover-clock',
      'assets',
      'monitor',
      'syslog',
      'file-server',
      'log-workbench',
      'text-editor',
      'lan-scan',
      'port-scan',
      'ip-matrix',
      'sys-info',
      'wifi-info',
      'net-checkup',
      'bench',
      'pmtud',
      'twamp',
      'subnet',
      'converter',
      'bandwidth',
      'optical',
      'vendor-cli',
      'dns',
    ],
  },
  {
    id: 'diag-lite',
    label: '轻量排查模式',
    description: '只保留高频连通诊断、10 秒体检、局域网/Wi-Fi、本机路由、DNS、测速与站点连通',
    keepToolIds: [
      'net-checkup',
      'site-check',
      'speedtest',
      'dns',
      'ip-geo',
      'lan-scan',
      'port-scan',
      'sys-info',
      'wifi-info',
      'pmtud',
      'http-timing',
      'proxy-test',
      'subnet',
      'converter',
    ],
  },
  {
    id: 'dev-debug',
    label: '开发与接口调试',
    description: '聚焦 API/WS/Socket 调试、本地 HTTP 抓包、HAR 分析、TLS 证书、DNS、正则与编解码',
    keepToolIds: [
      'api-debug',
      'ws-debug',
      'har',
      'capture',
      'socket-debug',
      'shark',
      'http-timing',
      'tls-cert',
      'dns',
      'site-check',
      'proxy-test',
      'regex',
      'codec',
      'ops-calc',
      'reference',
      'text-editor',
      'log-workbench',
    ],
  },
];

export function computeDisabledToolsForPreset(
  presetId: WorkspacePresetId,
  allToolIds: string[],
): string[] {
  const preset = WORKSPACE_TRIM_PRESETS.find((p) => p.id === presetId);
  if (!preset || preset.keepToolIds === null) return [];
  const keep = new Set(preset.keepToolIds);
  return allToolIds.filter((id) => !keep.has(id));
}

export interface CustomLintRuleDef {
  id: string;
  severity: 'high' | 'medium' | 'low';
  title: string;
  description: string;
  fix: string;
  /** Regex pattern (case-insensitive) */
  pattern: string;
  /** When true, rule triggers if pattern is ABSENT from the entire config (e.g. missing NTP / Syslog) */
  mustContain?: boolean;
  /** Optional vendor filter (`all` or vendor code) */
  vendor?: string;
}

export interface CustomBatchPresetDef {
  id: string;
  label: string;
  mode: 'range' | 'table';
  template: string;
  start?: number;
  step?: number;
  count?: number;
  padWidth?: number;
  startVlan?: number;
  vlanStep?: number;
  startIp?: string;
  ipStep?: number;
  tableInput?: string;
}

export interface PluginRulesBundle {
  pluginId: string;
  pluginName: string;
  lintRules: CustomLintRuleDef[];
  batchPresets: CustomBatchPresetDef[];
}

export function comparePluginSemver(a: string, b: string): number {
  const parse = (raw: string) =>
    raw
      .trim()
      .replace(/^v/i, '')
      .split('-')[0]
      .split('.')
      .slice(0, 3)
      .map((s) => {
        const n = parseInt(s, 10);
        return Number.isFinite(n) ? n : 0;
      });
  const pa = parse(a);
  const pb = parse(b);
  for (let i = 0; i < 3; i++) {
    const da = pa[i] ?? 0;
    const db = pb[i] ?? 0;
    if (da !== db) return da > db ? 1 : -1;
  }
  return 0;
}

export function parsePluginRulesBundle(
  pluginId: string,
  pluginName: string,
  rawJson: string,
): PluginRulesBundle {
  const parsed = JSON.parse(rawJson) as {
    lintRules?: unknown[];
    batchPresets?: unknown[];
  };
  const lintRules: CustomLintRuleDef[] = [];
  if (Array.isArray(parsed.lintRules)) {
    for (const item of parsed.lintRules) {
      if (!item || typeof item !== 'object') continue;
      const r = item as Record<string, unknown>;
      const id = String(r.id ?? '').trim();
      const title = String(r.title ?? '').trim();
      const pattern = String(r.pattern ?? '').trim();
      if (!id || !title || !pattern) continue;
      // Validate regex compiles safely
      try {
        new RegExp(pattern, 'im');
      } catch {
        continue;
      }
      const sev = r.severity === 'high' || r.severity === 'low' ? r.severity : 'medium';
      lintRules.push({
        id,
        severity: sev,
        title,
        description: String(r.description ?? title),
        fix: String(r.fix ?? '请参照企业安全基线加固对应配置项'),
        pattern,
        mustContain: Boolean(r.mustContain),
        vendor: typeof r.vendor === 'string' ? r.vendor : undefined,
      });
    }
  }
  const batchPresets: CustomBatchPresetDef[] = [];
  if (Array.isArray(parsed.batchPresets)) {
    for (const item of parsed.batchPresets) {
      if (!item || typeof item !== 'object') continue;
      const b = item as Record<string, unknown>;
      const id = String(b.id ?? '').trim();
      const label = String(b.label ?? '').trim();
      const template = String(b.template ?? '');
      if (!id || !label || !template.trim()) continue;
      batchPresets.push({
        id,
        label,
        mode: b.mode === 'table' ? 'table' : 'range',
        template,
        start: typeof b.start === 'number' ? b.start : undefined,
        step: typeof b.step === 'number' ? b.step : undefined,
        count: typeof b.count === 'number' ? b.count : undefined,
        padWidth: typeof b.padWidth === 'number' ? b.padWidth : undefined,
        startVlan: typeof b.startVlan === 'number' ? b.startVlan : undefined,
        vlanStep: typeof b.vlanStep === 'number' ? b.vlanStep : undefined,
        startIp: typeof b.startIp === 'string' ? b.startIp : undefined,
        ipStep: typeof b.ipStep === 'number' ? b.ipStep : undefined,
        tableInput: typeof b.tableInput === 'string' ? b.tableInput : undefined,
      });
    }
  }
  return { pluginId, pluginName, lintRules, batchPresets };
}

/**
 * Built-in Official Extensions (managed through ExtensionsPage alongside third-party `.nppkg` plugins).
 */
export interface BuiltinExtensionMeta {
  id: string;
  name: string;
  shortTitle: string;
  version: string;
  author: string;
  kind: 'builtin-ui' | 'rules';
  category: 'diag' | 'discover' | 'ops' | 'inspect' | 'domain' | 'calc';
  description: string;
  route?: string;
  defaultEnabled: boolean;
  permissions: PluginPermission[];
  keywords: string[];
  rulesJson?: string;
}

export const ENTERPRISE_BASELINE_RULES_JSON = JSON.stringify(
  {
    lintRules: [
      {
        id: 'EXT-NTP-001',
        severity: 'medium',
        title: '未配置 NTP 时钟同步源',
        description: '设备配置中未检测到 ntp / clock 同步源，割接与日志溯源可能出现时间偏差。',
        fix: '配置内网冗余 NTP 服务器（如 ntp-service unicast-server 10.0.0.10）。',
        pattern: '^\\s*(?:ntp-service|ntp\\s+server|sntp\\s+server|set\\s+system\\s+ntp)',
        mustContain: true,
      },
      {
        id: 'EXT-LOG-002',
        severity: 'medium',
        title: '未配置远程 Syslog 审计日志主机',
        description: '未检测到外发日志服务器配置，设备重启或异常断电后将丢失审计追踪记录。',
        fix: '配置集中 Syslog 日志主机（如 info-center loghost / logging host）。',
        pattern: '^\\s*(?:info-center\\s+loghost|logging\\s+host|logging\\s+\\d+\\.\\d+|set\\s+system\\s+syslog\\s+host)',
        mustContain: true,
      },
      {
        id: 'EXT-STP-003',
        severity: 'high',
        title: '接入端口开启边缘端口但缺少 BPDU 防护',
        description: '检测到 stp edged-port / portfast，但全局未启用 bpdu-protection，私接交换机可能引发环路或根桥抢占。',
        fix: '在全局视图启用 stp bpdu-protection 或 spanning-tree portfast bpduguard default。',
        pattern: '^\\s*(?:stp\\s+bpdu-protection|spanning-tree\\s+.*bpduguard)',
        mustContain: true,
      },
      {
        id: 'EXT-DHCP-004',
        severity: 'low',
        title: '未启用 DHCP Snooping 防私接路由器',
        description: '建议在接入层交换机开启 DHCP Snooping 并仅在上联口配置信任口。',
        fix: '全局启用 dhcp snooping enable / ip dhcp snooping，并在上联 Trunk 口配置 trust。',
        pattern: '^\\s*(?:dhcp\\s+snooping\\s+enable|ip\\s+dhcp\\s+snooping)',
        mustContain: true,
      },
      {
        id: 'EXT-BGP-005',
        severity: 'medium',
        title: 'BGP 邻居未配置认证密码（MD5 / Keychain）',
        description: '存在 BGP 邻居配置但未发现 peer ... password / neighbor ... password 认证项。',
        fix: '为跨机房或运营商 BGP 邻居配置 password cipher 或 keychain 认证。',
        pattern: '^\\s*(?:peer|neighbor)\\s+[0-9a-fA-F:.]+\\s+(?:password|keychain)',
        mustContain: false,
      },
    ],
    batchPresets: [
      {
        id: 'ext-access-hardening',
        label: '等保接入端口安全加固 (24口)',
        mode: 'range',
        start: 1,
        step: 1,
        count: 24,
        padWidth: 2,
        startVlan: 20,
        vlanStep: 0,
        template:
          'interface GigabitEthernet0/0/{i}\n description SEC-ACCESS-{i0}\n port link-type access\n port default vlan {vlan}\n stp edged-port enable\n stp bpdu-filter disable\n port-security enable\n port-security max-mac-num 2\n undo shutdown\n#',
      },
      {
        id: 'ext-syslog-ntp-base',
        label: '等保基础管理面加固模板',
        mode: 'range',
        start: 1,
        step: 1,
        count: 1,
        padWidth: 2,
        startVlan: 10,
        vlanStep: 0,
        startIp: '10.10.0.10',
        ipStep: 1,
        template:
          '# 集中日志与时钟同步加固\ninfo-center enable\ninfo-center loghost {ip}\nntp-service unicast-server {ip}\nstp bpdu-protection\ndhcp snooping enable\nundo telnet server enable\nundo http server enable\nstelnet server enable\n#',
      },
    ],
  },
  null,
  2,
);

export const OFFICIAL_BUILTIN_EXTENSIONS: BuiltinExtensionMeta[] = [
  {
    id: 'com.netpulse.text-editor',
    name: '高级文本与配置编辑器',
    shortTitle: '文本编辑器',
    version: '1.0.0',
    author: 'NetPulse 官方',
    kind: 'builtin-ui',
    category: 'ops',
    description:
      '多标签原地编辑、Alt+拖拽列块选择、多光标、配置块折叠、正则查找替换、书签、GBK/UTF-8 编码与换行原子写回保存。',
    route: '/tools/text-editor',
    defaultEnabled: true,
    permissions: ['fs:pick', 'clipboard', 'storage:plugin', 'handoff:diff', 'handoff:lint', 'handoff:terminal'],
    keywords: ['editor', 'text', 'code', 'everedit', 'ultraedit', '文本', '编辑器', '列块', '查找替换'],
  },
  {
    id: 'com.netpulse.rules.enterprise-baseline',
    name: '政企与等保加固规则包',
    shortTitle: '等保规则包',
    version: '1.0.0',
    author: 'NetPulse 官方',
    kind: 'rules',
    category: 'ops',
    description:
      '零代码声明式规则扩展：为「配置规范体检」增加 NTP/Syslog/BPDU-Guard/DHCP Snooping 基线核查，并为「批量配置生成」新增接入安全加固模板。',
    defaultEnabled: true,
    permissions: [],
    keywords: ['rules', 'lint', '等保', '安全基线', '规则包', '合规'],
    rulesJson: ENTERPRISE_BASELINE_RULES_JSON,
  },
];

/**
 * Sample standalone sandboxed UI plugin (can be installed 1-click offline OR exported as `.nppkg` starter!).
 */
export const SAMPLE_SANDBOX_PLUGIN_MANIFEST = {
  schemaVersion: 1,
  id: 'com.netpulse.sample.quick-probe',
  name: '多节点快捷拨测卡片（示例扩展）',
  shortTitle: '快捷拨测示例',
  version: '1.0.0',
  author: 'NetPulse 官方示例',
  kind: 'ui' as const,
  category: 'diag' as const,
  description:
    '标准沙盒 UI 扩展开发示例：演示如何通过 window.netpulse SDK 继承主题色、持久化自定义节点、调用宿主 Ping 并一键送入配置对比。',
  entry: 'index.html',
  permissions: ['storage:plugin', 'net:ping', 'clipboard'] as PluginPermission[],
  keywords: ['sample', 'plugin', 'demo', 'ping', '示例', '插件'],
};

export const SAMPLE_SANDBOX_PLUGIN_HTML = `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>多节点快捷拨测卡片</title>
  <style>
    * { box-sizing: border-box; }
    body {
      margin: 0;
      padding: 16px;
      background: var(--bg);
      color: var(--ink);
      font-family: var(--font-sans);
      font-size: 13px;
    }
    .wrap { display: flex; flex-direction: column; gap: 12px; max-width: 960px; }
    .card {
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 14px;
      padding: 14px 16px;
      display: flex;
      flex-direction: column;
      gap: 10px;
    }
    .row { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
    .input {
      height: 34px;
      padding: 0 10px;
      border-radius: 8px;
      border: 1px solid var(--border);
      background: var(--surface-2);
      color: var(--ink);
      font-family: var(--font-mono);
      font-size: 12.5px;
      flex: 1;
      min-width: 180px;
    }
    .btn {
      height: 34px;
      padding: 0 12px;
      border-radius: 8px;
      border: 1px solid var(--border);
      background: var(--surface);
      color: var(--ink);
      font-size: 12.5px;
      font-weight: 600;
      cursor: pointer;
    }
    .btn-primary {
      background: var(--accent);
      border-color: var(--accent);
      color: #fff;
    }
    .grid {
      display: grid;
      grid-template-columns: repeat(auto-fill, minmax(220px, 1fr));
      gap: 10px;
    }
    .tile {
      background: var(--surface-2);
      border: 1px solid var(--border);
      border-radius: 10px;
      padding: 10px 12px;
      display: flex;
      flex-direction: column;
      gap: 6px;
    }
    .mono { font-family: var(--font-mono); }
    .ok { color: var(--ok); font-weight: 700; }
    .err { color: var(--err); font-weight: 700; }
    .muted { color: var(--muted); font-size: 12px; }
  </style>
</head>
<body>
  <div class="wrap">
    <div class="card">
      <div class="row" style="justify-content: space-between;">
        <div>
          <strong style="font-size: 15px;">多节点快捷拨测卡片</strong>
          <div class="muted">运行在 NetPulse 沙盒内 · 通过 <code>window.netpulse</code> SDK 调用宿主能力</div>
        </div>
        <div class="row">
          <button class="btn btn-primary" id="btnRun">一键拨测全部</button>
          <button class="btn" id="btnCopy">复制结果</button>
        </div>
      </div>
      <div class="row">
        <input class="input" id="hostInput" placeholder="输入目标 IP 或域名，如 223.5.5.5" />
        <button class="btn" id="btnAdd">添加节点</button>
      </div>
    </div>
    <div class="grid" id="grid"></div>
  </div>
  <script>
    const DEFAULT_HOSTS = ['223.5.5.5', '119.29.29.29', '1.1.1.1'];
    let hosts = [...DEFAULT_HOSTS];
    let results = {};

    function render() {
      const grid = document.getElementById('grid');
      grid.innerHTML = '';
      hosts.forEach((h, idx) => {
        const r = results[h];
        const el = document.createElement('div');
        el.className = 'tile';
        const statusHtml = !r
          ? '<span class="muted">待探测</span>'
          : r.loading
            ? '<span class="muted">探测中…</span>'
            : r.ok
              ? '<span class="ok">可达 · ' + r.rtt + ' ms</span>'
              : '<span class="err">' + r.err + '</span>';
        el.innerHTML =
          '<div class="row" style="justify-content:space-between;">' +
            '<strong class="mono">' + h + '</strong>' +
            '<button class="btn" style="height:24px;padding:0 8px;font-size:11px;" data-del="' + idx + '">移除</button>' +
          '</div>' +
          '<div class="mono">' + statusHtml + '</div>';
        grid.appendChild(el);
      });
      grid.querySelectorAll('[data-del]').forEach((btn) => {
        btn.addEventListener('click', async () => {
          const i = Number(btn.getAttribute('data-del'));
          hosts.splice(i, 1);
          await window.netpulse.storage.set('hosts', hosts);
          render();
        });
      });
    }

    async function runAll() {
      for (const h of hosts) {
        results[h] = { loading: true };
      }
      render();
      await Promise.all(hosts.map(async (h) => {
        try {
          const res = await window.netpulse.net.ping(h, 2);
          results[h] = res && res.received > 0
            ? { ok: true, rtt: (res.avgMs ?? 0).toFixed(1) }
            : { ok: false, err: '100% 丢包' };
        } catch (e) {
          results[h] = { ok: false, err: String(e && e.message || e || '失败') };
        }
        render();
      }));
      window.netpulse.ui.toast('沙盒扩展拨测完成（共 ' + hosts.length + ' 个节点）');
    }

    document.getElementById('btnAdd').addEventListener('click', async () => {
      const inp = document.getElementById('hostInput');
      const v = inp.value.trim();
      if (!v) return;
      if (!hosts.includes(v)) {
        hosts.push(v);
        await window.netpulse.storage.set('hosts', hosts);
      }
      inp.value = '';
      render();
    });
    document.getElementById('btnRun').addEventListener('click', runAll);
    document.getElementById('btnCopy').addEventListener('click', async () => {
      const txt = hosts.map((h) => {
        const r = results[h];
        return h + '\\t' + (r && r.ok ? r.rtt + 'ms' : (r && r.err) || '未探测');
      }).join('\\n');
      await window.netpulse.clipboard.write(txt);
      window.netpulse.ui.toast('已复制拨测结果');
    });

    (async () => {
      try {
        const saved = await window.netpulse.storage.get('hosts');
        if (Array.isArray(saved) && saved.length > 0) hosts = saved;
      } catch {}
      render();
    })();
  </script>
</body>
</html>`;

export interface ThemeTokensPayload {
  theme: 'light' | 'dark';
  vars: Record<string, string>;
}

/**
 * Injects NetPulse CSS design tokens and the sandboxed `window.netpulse` postMessage RPC client
 * into a UI plugin's HTML document before rendering inside `<iframe sandbox="allow-scripts">`.
 */
export function injectPluginSdkIntoHtml(
  rawHtml: string,
  pluginId: string,
  sessionToken: string,
  themePayload: ThemeTokensPayload,
): string {
  const varsCss = Object.entries(themePayload.vars)
    .map(([k, v]) => `  ${k}: ${v};`)
    .join('\n');

  const sdkBlock = `<style id="np-host-theme">
:root {
${varsCss}
}
</style>
<script>
(function() {
  var TOKEN = ${JSON.stringify(sessionToken)};
  var PLUGIN_ID = ${JSON.stringify(pluginId)};
  var seq = 0;
  var pending = Object.create(null);
  var themeListeners = [];

  function callHost(method, params) {
    return new Promise(function(resolve, reject) {
      var id = ++seq;
      pending[id] = { resolve: resolve, reject: reject };
      window.parent.postMessage({ __npPluginRpc: true, token: TOKEN, id: id, method: method, params: params || {} }, '*');
      setTimeout(function() {
        if (pending[id]) {
          delete pending[id];
          reject(new Error('宿主响应超时: ' + method));
        }
      }, 30000);
    });
  }

  window.addEventListener('message', function(ev) {
    var msg = ev.data;
    if (!msg || typeof msg !== 'object') return;
    if (msg.__npHostReply && msg.token === TOKEN && pending[msg.id]) {
      var p = pending[msg.id];
      delete pending[msg.id];
      if (msg.ok) p.resolve(msg.result);
      else p.reject(new Error(msg.error || '扩展调用被拒绝'));
    } else if (msg.__npHostTheme && msg.token === TOKEN) {
      var styleEl = document.getElementById('np-host-theme');
      if (styleEl && msg.vars) {
        var lines = Object.keys(msg.vars).map(function(k) { return '  ' + k + ': ' + msg.vars[k] + ';'; }).join('\\n');
        styleEl.textContent = ':root {\\n' + lines + '\\n}';
      }
      themeListeners.forEach(function(fn) { try { fn(msg.theme); } catch(_) {} });
    }
  });

  window.netpulse = Object.freeze({
    pluginId: PLUGIN_ID,
    sdkVersion: 3,
    theme: {
      current: ${JSON.stringify(themePayload.theme)},
      onChange: function(fn) { if (typeof fn === 'function') themeListeners.push(fn); }
    },
    ui: {
      toast: function(message) { return callHost('ui.toast', { message: String(message || '') }); }
    },
    clipboard: {
      write: function(text) { return callHost('clipboard.write', { text: String(text || '') }); }
    },
    storage: {
      get: function(key) { return callHost('storage.get', { key: String(key || '') }); },
      set: function(key, value) { return callHost('storage.set', { key: String(key || ''), value: value }); },
      delete: function(key) { return callHost('storage.delete', { key: String(key || '') }); }
    },
    fs: {
      openFile: function(forcedCharset) { return callHost('fs.openFile', { forcedCharset: forcedCharset }); },
      saveFile: function(handleId, content, charset, lineEnding, suggestedName) {
        return callHost('fs.saveFile', { handleId: handleId, content: content, charset: charset, lineEnding: lineEnding, suggestedName: suggestedName });
      }
    },
    net: {
      ping: function(host, count) { return callHost('net.ping', { host: String(host || ''), count: count || 3 }); },
      tcping: function(host, port) { return callHost('net.tcping', { host: String(host || ''), port: Number(port || 443) }); },
      tlsInspect: function(host, port) { return callHost('net.tlsInspect', { host: String(host || ''), port: Number(port || 443) }); },
      httpFetch: function(url, method, headers, body) {
        return callHost('net.httpFetch', { url: url, method: method || 'GET', headers: headers || {}, body: body });
      },
      snmpGet: function(cfg, oids) {
        return callHost('net.snmpGet', { cfg: cfg || {}, oids: Array.isArray(oids) ? oids : [] });
      },
      snmpWalk: function(cfg, rootOid, maxRows) {
        return callHost('net.snmpWalk', { cfg: cfg || {}, rootOid: String(rootOid || ''), maxRows: maxRows || 120 });
      }
    },
    handoff: {
      toDiff: function(text, label) { return callHost('handoff.toDiff', { text: text, label: label }); },
      toLint: function(text, label) { return callHost('handoff.toLint', { text: text, label: label }); },
      toTerminal: function(text, label) { return callHost('handoff.toTerminal', { text: text, label: label }); },
      toTopology: function(payload) { return callHost('handoff.toTopology', { payload: payload || {} }); }
    }
  });
})();
</script>`;

  if (/<head[^>]*>/i.test(rawHtml)) {
    return rawHtml.replace(/<head([^>]*)>/i, `<head$1>\n${sdkBlock}\n`);
  }
  return `<!doctype html><html><head><meta charset="utf-8" />${sdkBlock}</head><body>${rawHtml}</body></html>`;
}

/**
 * Pure-JS ZIP (STORE) archive builder for exporting `.nppkg` plugin packages directly in browser/Node.
 */
const CRC32_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let c = i;
    for (let k = 0; k < 8; k++) {
      c = (c & 1) !== 0 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    }
    t[i] = c >>> 0;
  }
  return t;
})();

function crc32(bytes: Uint8Array): number {
  let c = 0xffffffff;
  for (let i = 0; i < bytes.length; i++) {
    c = CRC32_TABLE[(c ^ bytes[i]) & 0xff] ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) >>> 0;
}

export function buildNppkgZipBytes(files: Array<{ name: string; content: string | Uint8Array }>): Uint8Array {
  const enc = new TextEncoder();
  const localParts: Uint8Array[] = [];
  const centralParts: Uint8Array[] = [];
  let offset = 0;

  for (const f of files) {
    const nameBytes = enc.encode(f.name.replace(/^\/+/, ''));
    const dataBytes = typeof f.content === 'string' ? enc.encode(f.content) : f.content;
    const sum = crc32(dataBytes);

    const local = new Uint8Array(30 + nameBytes.length);
    const lv = new DataView(local.buffer);
    lv.setUint32(0, 0x04034b50, true);
    lv.setUint16(4, 20, true);
    lv.setUint16(6, 0x0800, true); // UTF-8 filename flag
    lv.setUint16(8, 0, true); // STORE
    lv.setUint32(14, sum, true);
    lv.setUint32(18, dataBytes.length, true);
    lv.setUint32(22, dataBytes.length, true);
    lv.setUint16(26, nameBytes.length, true);
    local.set(nameBytes, 30);

    const central = new Uint8Array(46 + nameBytes.length);
    const cv = new DataView(central.buffer);
    cv.setUint32(0, 0x02014b50, true);
    cv.setUint16(4, 20, true);
    cv.setUint16(6, 20, true);
    cv.setUint16(8, 0x0800, true);
    cv.setUint16(10, 0, true);
    cv.setUint32(16, sum, true);
    cv.setUint32(20, dataBytes.length, true);
    cv.setUint32(24, dataBytes.length, true);
    cv.setUint16(28, nameBytes.length, true);
    cv.setUint32(42, offset, true);
    central.set(nameBytes, 46);

    localParts.push(local, dataBytes);
    centralParts.push(central);
    offset += local.length + dataBytes.length;
  }

  const centralSize = centralParts.reduce((a, b) => a + b.length, 0);
  const eocd = new Uint8Array(22);
  const ev = new DataView(eocd.buffer);
  ev.setUint32(0, 0x06054b50, true);
  ev.setUint16(8, files.length, true);
  ev.setUint16(10, files.length, true);
  ev.setUint32(12, centralSize, true);
  ev.setUint32(16, offset, true);

  const totalLen = offset + centralSize + eocd.length;
  const out = new Uint8Array(totalLen);
  let pos = 0;
  for (const part of [...localParts, ...centralParts, eocd]) {
    out.set(part, pos);
    pos += part.length;
  }
  return out;
}

export function uint8ArrayToBase64(bytes: Uint8Array): string {
  let bin = '';
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    bin += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return btoa(bin);
}

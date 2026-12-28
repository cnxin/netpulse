# NetPulse v3 扩展（插件）开发指南

NetPulse v3 提供两类标准化扩展形态，支持**离线 `.nppkg` 分发**、**企业内网私有静态源订阅**与**本地目录热重载调试**：

1. **声明式规则扩展（`kind: "rules"`，零代码）**：通过 `rules.json` 注入自定义 Config Lint 安全基线规则与批量配置生成预设，跨桌面 / 移动端 / Web 全端零风险即装即用。
2. **沙盒 UI 工具扩展（`kind: "ui"`，HTML / JS / CSS）**：以独立网页形式运行在受限沙盒 `<iframe>` 中（不暴露 `window.__TAURI_INTERNALS__`，永久隔离加密凭据保险箱），通过宿主自动注入的 `window.netpulse` SDK 与主题 CSS 变量无缝融入工作台。

---

## 一、快速开始（5 分钟跑通第一个扩展）

1. 在 NetPulse 左侧进入 **「扩展中心」→「已安装与官方扩展」**，点击 **「导出示例 .nppkg」** 并解压；或新建目录 `my-plugin/`，放入 `manifest.json` 和 `index.html`。
2. 在 **「扩展中心」→「离线导入 / 开发调试」** 点击 **「选择 manifest.json」** 挂载本地目录。
3. 左侧工具箱或 `Ctrl+K` 中即可直接打开你的扩展；修改代码后点击页面右上角 **「重载扩展」** 即刻热更新。
4. 开发完成后将目录内容打成 `.zip` 并重命名为 `.nppkg` 即可分发给他人离线导入或上传至团队内部静态源。

---

## 二、`manifest.json` 规范（`schemaVersion: 1`）

```json
{
  "schemaVersion": 1,
  "id": "com.myteam.switch-audit",
  "name": "交换机端口审计助手",
  "shortTitle": "端口审计",
  "version": "1.0.0",
  "author": "NetOps Team",
  "kind": "ui",
  "category": "ops",
  "description": "自定义端口合规检查与快速拨测工具",
  "minAppVersion": "3.0.0",
  "entry": "index.html",
  "permissions": ["storage:plugin", "net:ping", "clipboard", "handoff:lint"],
  "keywords": ["audit", "switch", "审计"]
}
```

### 字段说明
- `id`：必填，3–64 位小写字母 / 数字 / `.` / `-` / `_`，建议反域名格式。
- `kind`：`"ui"`（独立沙盒界面）或 `"rules"`（零代码规则包）。
- `category`：归属工具箱分类，可选 `diag`、`discover`、`ops`、`inspect`、`domain`、`calc`。
- `entry`：包内相对路径（禁止 `..` 或绝对路径），相对引用的 `<link rel="stylesheet" href="./...">` 与 `<script src="./...">` 会由宿主自动安全内联。
- `permissions`：按需声明权限，未声明的宿主接口调用会被网关直接拦截：
  - `storage:plugin`：读写当前扩展专属隔离 KV 存储（上限 2 MB）
  - `clipboard`：写入系统剪贴板
  - `fs:pick`：仅读写用户通过系统文件框手动选定的文件（宿主使用不透明句柄，扩展无法访问任意磁盘路径）
  - `net:ping`：调用宿主 ICMP Ping
  - `net:tcping`：调用宿主 TCPing 端口连通探测
  - `net:tls`：调用宿主 TLS 证书链与有效期检测
  - `net:http`：通过宿主代理发起 HTTP/HTTPS 请求
  - `net:snmp`：调用宿主 SNMP GET / WALK 查询（SDK v3，支持 v1/v2c/v3）
  - `handoff:diff` / `handoff:lint` / `handoff:terminal` / `handoff:topology`：将文本或邻居发现结果一键联动送入对比、体检、运维终端或拓扑发现画布

> **安全机制**：在线目录或离线导入安装扩展前，宿主会弹出 **安装前权限审查弹窗** 分类标注高危/中危/低危权限；安装后也可在「扩展中心 → 已安装扩展」中对单个插件逐项实时撤回或恢复权限，且无需重启。

---

## 三、沙盒 `window.netpulse` SDK 参考

宿主在加载 UI 扩展时会自动注入当前主题 CSS 变量（`--bg`, `--surface`, `--surface-2`, `--ink`, `--ink-2`, `--muted`, `--border`, `--accent`, `--ok`, `--warn`, `--err`, `--font-sans`, `--font-mono`）及 `window.netpulse` 对象：

```js
// 1. 弹出宿主通知
await window.netpulse.ui.toast('操作完成');

// 2. 监听浅色 / 深色主题实时切换
window.netpulse.theme.onChange((mode) => console.log('当前主题:', mode));

// 3. 隔离持久化存储（需 storage:plugin）
await window.netpulse.storage.set('targets', ['223.5.5.5', '119.29.29.29']);
const targets = await window.netpulse.storage.get('targets');

// 4. 调用原生探测与 SNMP 能力（SDK v3，需对应 net:* 权限）
const res = await window.netpulse.net.ping('223.5.5.5', 3);
const tcp = await window.netpulse.net.tcping('github.com', 443);
const tls = await window.netpulse.net.tlsInspect('github.com', 443);
const snmp = await window.netpulse.net.snmpGet({
  host: '10.10.0.1',
  version: 'v2c',
  community: 'public',
  oids: ['1.3.6.1.2.1.1.1.0'],
});
const walk = await window.netpulse.net.snmpWalk({
  host: '10.10.0.1',
  version: 'v2c',
  community: 'public',
  rootOid: '1.3.6.1.2.1.2.2.1.2',
  maxVarbinds: 64,
});

// 5. 读写用户交互选定的本地文件（需 fs:pick）
const file = await window.netpulse.fs.openFile();
if (file) {
  await window.netpulse.fs.saveFile(file.handleId, file.content + '\n# updated', file.charset, file.lineEnding);
}

// 6. 一键联动主工作台模块（需对应 handoff:* 权限）
await window.netpulse.handoff.toLint(configText, '来自我的扩展');
await window.netpulse.handoff.toTopology({
  title: 'CMDB 资产拓扑',
  rawText: lldpRawOutput, // 或直接传 neighbors 结构化数组
});
```

---

## 四、企业内网私有扩展源 (`registry.json`)

团队只需在内网 Nginx / GitLab Pages / 对象存储放置一份静态 `registry.json` 与 `.nppkg` 文件，并在「扩展中心 → 在线扩展源」填入地址即可全团队同步：

```json
{
  "name": "企业网工内部扩展源",
  "updatedAt": "2026-12-27",
  "plugins": [
    {
      "id": "com.corp.cmdb-sync",
      "name": "内部 CMDB 资产同步",
      "version": "1.0.0",
      "kind": "ui",
      "category": "ops",
      "description": "对接公司 CMDB 接口拉取机房资产",
      "downloadUrl": "https://intranet.corp/netpulse/com.corp.cmdb-sync-1.0.0.nppkg",
      "sha256": "填写 64 位小写 SHA-256 摘要",
      "permissions": ["net:http", "storage:plugin"]
    }
  ]
}
```

---

## 五、CLI / CI 规则包复用与官方扩展构建

- **GUI 与 CLI 共用零代码规则包**：通过「扩展中心」安装并启用的声明式规则包会被 `netpulse lint` 自动加载；在无头 CI 流水线中，也可通过 `--rules-file` 直接指定仓库内的 `rules.json`：

```bash
netpulse lint core-switch.cfg --rules-file ./team-rules.json --fail-below 85 --json
```

- **构建官方扩展目录**：源码位于 `extensions-official/`，运行 `node scripts/build-official-plugins.mjs` 即可确定性生成带 SHA-256 校验的 `docs/extensions/*.nppkg` 并更新 `docs/plugins-registry.json`。

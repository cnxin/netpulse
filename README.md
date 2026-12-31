<p align="center">
  <img src="src-tauri/icons/128x128@2x.png" width="88" height="88" alt="NetPulse Logo" />
</p>

<h1 align="center">NetPulse v3.0</h1>

<p align="center">
  <strong>跨平台网络诊断、网工运维与可扩展工具平台</strong>
</p>

<p align="center">
  <strong>简体中文</strong> · <a href="README_EN.md">English</a>
</p>

<p align="center">
  <a href="https://github.com/cnxin/netpulse/releases/latest"><img src="https://img.shields.io/badge/release-v3.9.3-2563eb?style=flat-square" alt="Release v3.9.3" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-10b981?style=flat-square" alt="MIT License" /></a>
  <img src="https://img.shields.io/badge/engine-Rust%20%2B%20Tauri%20v2-f97316?style=flat-square" alt="Rust + Tauri v2" />
  <img src="https://img.shields.io/badge/platforms-Win%20%7C%20macOS%20%7C%20Linux%20%7C%20Android%20%7C%20iOS%20%7C%20CLI-6366f1?style=flat-square" alt="Cross-Platform" />
</p>

<p align="center">
  基于 <strong>Rust (Tokio) + Tauri v2 + 统一 React 18 / TypeScript 前端</strong> 打造，同源编译 <strong>5 端图形客户端 + 纯静态 Web 版 + 无头 CLI / 全屏交互 TUI</strong>。<br />
  内置 <strong>49 项高频网络与运维工具</strong>，全新引入 <strong>扩展平台（插件系统）</strong> 与 <strong>官方文本与配置编辑器</strong>，全程本地直连执行、数据零上传。
</p>

<p align="center">
  <a href="https://github.com/cnxin/netpulse/releases/latest"><strong>下载最新正式版</strong></a> ·
  <a href="#界面预览">界面预览</a> ·
  <a href="#核心能力">核心能力</a> ·
  <a href="#扩展平台与官方编辑器">扩展平台</a> ·
  <a href="docs/plugin-development.md">扩展开发指南</a> ·
  <a href="PRIVACY.md">隐私说明</a> ·
  <a href="CHANGELOG.md">更新日志</a>
</p>

> **分支说明**：`v3` 分支为当前正式版 **NetPulse v3.0（Rust + Tauri v2）**；历史 Flutter `v2.x` 版本归档保留在 [`main`](https://github.com/cnxin/netpulse/tree/main) 分支。

---

## 界面预览

<p align="center">
  <img src="docs/screenshots/overview.png" width="100%" alt="NetPulse v3.0 工作台概览（浅色极简主题与隐私脱敏）" />
  <br />
  <sub><strong>工作台概览</strong> — 浅色极简主题、公网 IPv4 / IPv6 检测、全局一键隐私脱敏与自定义常用直达</sub>
</p>

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/text-editor.png" width="100%" alt="官方扩展：文本与配置编辑器" /><br />
      <sub><strong>文本与配置编辑器（官方扩展）</strong><br />多标签编辑、Alt+拖拽列块选择、代码折叠、正则查找替换与 GBK/UTF-8 原子保存</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/extensions.png" width="100%" alt="扩展中心与沙盒插件系统" /><br />
      <sub><strong>扩展中心（插件平台）</strong><br />内置官方扩展、零代码规则包、企业私有静态源、离线 `.nppkg` 与沙盒权限隔离</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/shark-dark.png" width="100%" alt="NetPulse Shark 抓包分析（深色监控主题）" /><br />
      <sub><strong>NetPulse Shark 抓包分析（深色监控主题）</strong><br />本机 / SSH 远端 / 离线 PCAP 抓包、三窗格协议分层树、异常体检与流量回放</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/log-workbench.png" width="100%" alt="配置与大日志工作台批量配置生成" /><br />
      <sub><strong>配置与大日志工作台</strong><br />流式读取数 GB 日志、多厂商语法高亮、序号/表格批量配置生成与一键联动</sub>
    </td>
  </tr>
  <tr>
    <td colspan="2" align="center">
      <img src="docs/screenshots/cutover-clock.png" width="84%" alt="割接时钟与跨时区世界时间" /><br />
      <sub><strong>割接时钟与世界时间</strong> — 定点割接倒计时、正向秒表打点导出与多城市跨时区基线对齐</sub>
    </td>
  </tr>
</table>

---

## 下载与平台支持

前往 [GitHub Releases](https://github.com/cnxin/netpulse/releases/latest)（或通过 [Web 端下载中心](https://cnxin.github.io/netpulse-web/#/desktop) 获取国内加速通道与官方直链）获取全平台正式版安装包，所有发布产物均提供 `SHA256SUMS.txt`、Ed25519 签名清单 `releases-manifest.json` 与 GitHub 构建溯源签名（SLSA Provenance）：

| 平台 | 交付产物 | 核心特性与说明 |
| :--- | :--- | :--- |
| **Windows x64** | `NetPulse-v3.9.3-windows-x64.exe`（绿色单文件）<br />`NetPulse-v3.9.3-windows-x64-setup.exe`（安装包） | 复用系统 WebView2，单文件约 10 MB；支持智能多线路自动选路原子自更新与失败回滚、系统托盘常驻、Npcap 实时抓包与发包 |
| **macOS Apple Silicon** | `NetPulse-v3.9.3-macos-arm64.zip` | 原生 `.app` 应用包（Ad-hoc 自签名，未经过 Apple 公证），完整桌面端网络诊断、抓包、终端、托盘通知与大文件拖拽 |
| **Linux x86_64** | `NetPulse-v3.9.3-linux-amd64.deb`<br />`NetPulse-v3.9.3-linux-x86_64.tar.gz` | 适配 Ubuntu / Debian 及主流桌面发行版，支持 libpcap 抓包与本地文件读写 |
| **Android arm64** | `NetPulse-v3.9.3-android.apk`（正式签名） | 移动端自适应界面；原生读取网关/DNS/Wi-Fi 链路、SSH 触屏虚拟按键、应用内多线路校验直装升级与浅/深色状态栏自适应 |
| **iOS arm64** | `NetPulse-v3.9.3-ios-unsigned.ipa` | 无签名 IPA，适用于自签或企业内部测试分发 |
| **独立 CLI / TUI / MCP** | `netpulse-cli-v3.9.3-{linux-x86_64-musl,linux-aarch64-musl,windows-x64,macos-arm64}` | 零运行时依赖静态二进制；支持 `--json` / `--jsonl` / `--csv`、`netpulse mcp` 只读 MCP 服务、`--rules-file` 与 9 页签全屏 `netpulse tui` |

> **macOS 首次打开提示（无 Apple 付费证书说明）**：开源项目暂未购买 Apple Developer 证书进行公证（CI 已对 `.app` 执行完整 Ad-hoc 签名与 `codesign --verify` 校验）。通过浏览器下载解压后，macOS Gatekeeper 会因 `com.apple.quarantine` 隔离属性提示「“NetPulse.app”已损坏，无法打开」或「无法验证开发者」。请先对照 `SHA256SUMS.txt` 校验压缩包完整无篡改，将 `NetPulse.app` 拖入「应用程序」目录后在终端执行一次即可：
> ```bash
> xattr -dr com.apple.quarantine /Applications/NetPulse.app
> ```
> 首次运行后，后续版本可直接在应用内「设置与更新」自动完成校验与替换升级。

---

## 核心能力

### 1. 链路诊断与测速
- **连通诊断 / MTR**：真实 ICMP Ping（自定义载荷大小与 TTL）、任意端口 TCPing、多目标状态墙 + 同屏延迟叠加对比图 + 资产台账导入 + 声效/语音告警、并发流式 MTR 与 PNG/SVG 图表导出。
- **全链路与吞吐测试**：插网线 10 秒全链路体检（网关 / DHCP / 私接路由 / DNS / 出口连通）、双端 TCP/UDP 打流与 iperf3 图形封装、RFC 5357 TWAMP-Light 双向 SLA 探测、路径 MTU / 巨型帧二分探测、HTTP 细分耗时与站点连通性检测。

### 2. 抓包与协议调试（NetPulse Shark）
- **多源采集**：本机 Npcap / libpcap 网卡实时抓包、SSH 远端 `tcpdump` 流式拉包、离线 PCAP / PCAPNG 解析。
- **深度诊断与回放**：三窗格报文表 / 协议分层树 / Hex 视图、通信热力矩阵、TCP 左右双端交互时序梯形图、ARP 冲突 / 重传 / 零窗口 / DNS 错误 / 明文管理协议等异常诊断、单文件离线 HTML 图文报告导出、数据帧构造与网卡 L2 发包（`pcap_sendpacket`）、PCAP 流量倍速回放。
- **应用层调试**：本地 HTTP 抓包代理、HAR 流量分析、Socket 原始报文收发、REST API / WebSocket 调试。

### 3. 设备运维、安全与割接
- **全协议运维终端**：纯 Rust 原生 SSH / SFTP / 端口转发隧道 / Telnet / 串口 / 本地终端，支持主窗口永久常驻防断开、桌面端一键弹出独立终端窗口（热附着不断线）、按协议自动适配退格/删除与完整 PTY/Telnet BINARY 协商、顶栏一键切换 `BS/DEL` 与回显、一键解析 LLDP/CDP 网络邻居（智能过滤 PC 终端并支持勾选后精准入图与跳连）、实时 Linux 状态仪表盘、会话自动录屏、快捷命令按钮与多设备批量慢发。
- **网络拓扑发现（LLDP / CDP / SNMP）**：支持终端勾选推送邻居、多厂商 CLI 离线文本粘贴解析、原生 SNMP v1/v2c/v3 与 SSH/Telnet 1–3 跳自动发现、自动过滤疑似接入 PC/终端，交互式分层/环形拖拽画布与 SVG / PNG / Mermaid / Draw.io (`.drawio`) 导出。
- **本地加密凭据保险箱（Vault）**：基于 `Argon2id` + `AES-256-GCM` 的本地 `.npv` 加密库，支持空闲自动锁库、无损改密、加密跨机导入合并，向终端填充凭据全程走内存一次性交接，绝不写明文。
- **配置与大日志工作台**：流式检查点索引大文件（原生拖拽直读多 GB 日志，自动识别 UTF-8 / GBK / UTF-16 零乱码）、OR/AND/通配符/正则与上下文过滤、流式编码转换另存、多厂商配置语法高亮、序号/Excel 表格批量配置生成、文本清洗流水线、Hex 实时编码查看。
- **规范体检、对比与割接**：20+ 项多厂商配置安全体检 Lint（支持扩展规则注入）、配置 Diff 对比、SNMP v1/v2c/v3 巡检、设备资产台账、割接倒计时与世界时间、全局后台掉线监控（桌面托盘常驻、OS 原生弹窗、飞书/钉钉/企微 Webhook 告警）。

### 4. 网络发现、域名证书与计算速查
- 局域网 ARP/NDP 发现、高并发 TCP 端口扫描、IP 资产矩阵、本机网卡/路由表/IP 方案一键切换、Wi-Fi 信道分析、mDNS / SSDP / 异常 DHCP 探测。
- 多源 DoH DNS 对比、SSL/TLS 证书链巡检、IP 归属地与 ASN 批量查询、RDAP 域名查询、子网 / VLSM / CIDR 差集与路由冲突检查、IP/MAC 格式互转（含 `0835-712e-4913`）、光功率换算、多步骤编解码配方管道与 10 厂商 CLI 命令速查。

### 5. 安全可靠的应用内自更新
- 双源 SHA-256 强制复验（GitHub API 官方摘要 + `SHA256SUMS.txt`），支持系统代理与自定义 HTTPS 加速镜像。
- 支持随时取消下载、HTTP `Range` 断点续传、20 秒停滞自动重连与已校验缓存秒级复用；Windows 单文件原地原子重命名替换与失败自动回滚，Android 应用内校验后直调系统安装器。

---

## 扩展平台与官方编辑器

NetPulse v3.0 正式升级为可扩展的模块化网工平台，在左侧 **「扩展中心」** 统一管理：

- **官方内置扩展 — 文本与配置编辑器（`com.netpulse.text-editor`）**：
  - 基于 CodeMirror 6 构建，支持多标签原地编辑与草稿自动恢复、**双栏分屏编辑**、**对称左右选文档 + 词级高对比实时 Diff（仅看差异 / 上下跳转 / 逐行合并）**、`Alt+拖拽` 矩形列块选择、`Ctrl+D` 多光标编辑、缩进与花括号代码折叠、行号区书签星标与 `F2` 跳转；
  - 宽屏自适应铺满全屏视野，配合 `Ctrl/⌘ + B` 三态折叠侧边栏，单行紧凑工具栏始终保持「体检 / 对比 / 终端慢发」等右侧动作按钮吸顶可见；
  - 支持普通 / 通配符 / 正则（含 `$1` 捕获组）查找替换与匹配行一键标为书签、列插入递增序号、多厂商网络配置 / JSON / YAML / INI / Shell 语法高亮；
  - 原生读写本地文本文件（最大 32 MB，自动识别并保留 UTF-8 / UTF-8 BOM / GBK / UTF-16 与 LF / CRLF 原子写回），超 32 MB 文件一键移交「大日志工作台」流式查看，并无缝联动体检 Lint、对比 Diff 与终端慢发。
- **官方内置规则包 — 政企与等保加固规则包（`com.netpulse.rules.enterprise-baseline`）**：
  - 零代码声明式规则包，自动向「配置规范体检」注入 5 条等保合规核查规则，并向「批量配置生成」注入 2 套安全加固模板，同时支持通过 `netpulse lint --rules-file` 在 CLI / CI 流水线复用。
- **官方在线扩展源已上架 7 款 `.nppkg` 扩展（SHA-256 校验、安装前权限审查、单权限实时开关与版本更新检测）**：
  - **多厂商 ACL 策略双向互转助手**（Cisco IOS / 华为 VRP / 华三 Comware 双向转换与终端/体检联动）
  - **IPAM 子网规划与割接分表生成器**（VLSM 自动无重叠分配、Markdown/CSV 导出与 Vlanif 脚本生成）
  - **机房跳纤标签与工单核对卡**（Excel 粘贴批量生成可打印 SVG 标签与割接核对表）
  - **端口规划与合规审计台**（`port-audit`，服务端口合规基线核对与暴露审计）
  - **路由表变化与收敛对比器**（`route-diff`，割接前后路由表精准比对与缺漏/下一跳漂移识别）
  - **CMDB 资产→拓扑桥接器**（`cmdb-topo-bridge`，基于 SDK v3 `handoff:topology` 一键导入资产关系渲染拓扑图）
  - **多节点快捷拨测卡片**（SDK v3 沙盒示例扩展）
- **内置模块裁剪与面向个人/团队的扩展体系**：
  - **内置模块按需精简**：支持在「扩展中心 → 内置模块裁剪」一键切换 4 套角色预设或逐项隐藏不常用工具，保持工具箱与命令面板清爽；
  - **两类扩展形态**：零代码声明式规则包（`rules`）与独立沙盒 UI 扩展（`ui`）；
  - **最小权限沙盒（SDK v3）**：第三方 UI 扩展运行于受限 `<iframe>`（隔离底层 IPC 与凭据保险箱），支持安装前权限审查弹窗与运行时逐项权限撤回，文件读写通过宿主不透明句柄仅限用户选定文件；
  - **灵活分发**：支持 `.nppkg` 离线包导入导出、企业内网私有 `registry.json` 订阅源、以及本地目录挂载与一键热重载调试。

> 扩展清单规范、`window.netpulse` SDK 接口及企业私有源搭建步骤见 **[docs/plugin-development.md](docs/plugin-development.md)**。

---

## 独立 CLI 与全屏交互 TUI

`netpulse-cli` 共享同一套 Rust 原生网络引擎，适合在跳板机、无桌面 Linux 服务器及 CI/CD 流水线中使用：

```bash
# 直接启动 9 页签全屏交互工作台（概览 / Ping / 路由 / 扫描 / TLS / Syslog / 割接时钟 / 多Ping墙 / 大日志）
netpulse
netpulse tui --clock

# 高速命令行探测与结构化输出（支持 --json / --jsonl / --csv）
netpulse ping 223.5.5.5 -c 4 -s 1400 --json
netpulse tcping github.com:443 -c 5
netpulse trace 1.1.1.1 --max-hops 20
netpulse tls github.com --json
netpulse lint switch-core.cfg --rules-file ./team-rules.json --fail-below 80
netpulse log filter core.log --pattern "BGP|OSPF" --context 2
netpulse shark inspect capture.pcapng --json

# 启动只读 MCP 服务（stdio JSON-RPC 2.0，供 Claude Code / Cursor / Antigravity 直接调用）
netpulse mcp
```

> 隐私与数据安全边界（零遥测、凭据隔离、MCP 只读边界与可选联网清单）详见 **[PRIVACY.md](PRIVACY.md)**。

---

## 本地开发与构建

### 环境要求

- **Node.js 20+**（推荐 22+）
- **Rust stable**（`rustc >= 1.89`）
- **平台构建依赖**：
  - **macOS**：Xcode Command Line Tools
  - **Windows**：MSVC Build Tools + 系统 WebView2 Runtime
  - **Linux (Ubuntu/Debian)**：`libwebkit2gtk-4.1-dev build-essential curl wget file libxdo-dev libssl-dev libayatana-appindicator3-dev librsvg2-dev pkg-config`

### 常用命令

```bash
# 1. 安装前端依赖
npm install

# 2. 启动纯 Web 开发预览
npm run dev

# 3. 启动桌面原生模式（Vite + Rust 热重载）
npm run tauri dev

# 4. 运行全量测试与静态检查
npm test
npm run typecheck
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace

# 5. 构建桌面生产包 / 独立 CLI
npm run tauri build
cargo build --release -p netpulse-cli
```

---

## 目录结构

```text
netpulse (branch: v3)
├── crates/
│   ├── netpulse-core/          # 共享 Rust 原生引擎（探测、抓包、终端、大日志、文本原子 I/O、插件运行时、凭据库、自更新）
│   └── netpulse-cli/           # 独立无头 CLI + ratatui 9 页签全屏交互 TUI
├── src/                        # 统一 React 18 + TypeScript 前端（48 项工具 + 扩展中心 + 编辑器）
│   ├── components/             # 布局、命令面板、CodeMirror 6 编辑器、插件沙盒宿主
│   ├── context/                # 全局应用状态、割接时钟与扩展运行时上下文
│   ├── pages/                  # 概览 / 连通诊断 / 扩展中心 / 设置与更新 / tools/*
│   ├── services/nativeBridge.ts # Tauri v2 类型安全 IPC 桥接层
│   └── utils/                  # 离线诊断算法、协议解析、扩展 SDK 与纯 JS .nppkg 打包器
├── src-tauri/                  # Tauri v2 五端壳层、系统托盘与 Android 原生桥接
├── tests/                      # 前端与核心算法自动化单元测试
├── docs/
│   ├── screenshots/            # v3.0.0 界面预览截图
│   ├── plugin-development.md   # 扩展开发指南与 SDK 参考
│   ├── plugins-registry.json   # 官方示例扩展源清单
│   └── v3-architecture.md      # v3.0 架构设计文档
└── .github/workflows/ci-v3.yml # Windows / macOS / Linux / Android / iOS / CLI 全平台 CI 与自动发布
```

---

## 开源许可

本项目采用 [MIT License](LICENSE) 开源许可。

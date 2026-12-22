<p align="center">
  <img src="src-tauri/icons/128x128@2x.png" width="84" height="84" alt="NetPulse Logo" />
</p>

<h1 align="center">NetPulse v3.0 (Alpha · Rust + Tauri v2)</h1>

<p align="center">
  下一代跨平台网络诊断、开发与网工运维工具箱（<strong>MIT 开源许可</strong>）。<br />
  基于 <strong>Tauri v2 + Rust (Tokio) + 统一 React 18 / TypeScript 前端</strong> 重构，桌面端与纯静态 Web 版共享同一套前端代码。<br />
  <br />
  <strong>分支说明：</strong>本分支（<code>v3</code>）为 v3.0 Rust 重构开发分支；稳定正式版（Flutter <code>v2.11.3</code>）继续保留在 <a href="https://github.com/cnxin/netpulse/tree/main"><code>main</code></a> 分支。
</p>

## Phase 1 Desktop MVP 已实现能力

- **统一前端架构（23 个工具）**：直接整合原 Web 版全部 **20 个纯离线与在线工具**（配置对比 Diff、20 项安全体检 Lint、10 厂商 156 条 CLI 速查、CyberChef 风格配方管道、子网/VLSM/CIDR、IP/MAC 换算含华为 `0835-712e-4913` 格式、光功率、HAR 分析、正则、API 调试等），并新增 **3 个 Rust 原生桌面工具**。
- **Rust 原生网络引擎（`src-tauri/src/net/`）**：
  - **连通诊断**：零配置真实 ICMP Ping、任意端口 TCPing（22/3306/6379 等不受浏览器禁用端口限制）、免 root 逐跳路由追踪（Traceroute）。
  - **TCP 端口扫描**：Tokio 异步高并发扫描 + 常见服务识别 + 明文 Banner 自动抓取。
  - **局域网设备扫描**：子网并发 TCP 探测 + 系统 ARP 表融合 + 本地离线 OUI 厂商识别。
  - **本机网络与代理信息**：跨平台读取网卡 IPv4/IPv6/MAC、默认网关、Windows 注册表 / macOS `scutil` 系统代理与完整 ARP 邻接表。
  - **无 CORS API 调试**：桌面端自动经由 Rust `reqwest (rustls-tls)` 转发请求，彻底突破浏览器 CORS 限制并支持系统代理。
- **Arke 风格 Rust 单文件进程内自更新（`src-tauri/src/updater.rs`）**：
  - 支持官方 `api.github.com` 资产摘要与 `SHA256SUMS.txt` 双源校验 + 国内 HTTPS 加速镜像；
  - Windows 单文件 `netpulse.exe` 进程内原子改名替换（`netpulse.exe` → `netpulse.exe.old`）+ **1.5 秒健康检查与失败秒级回滚**；
  - 零 PowerShell、零外部更新进程、启动自动清理残留 `.old` 与过期缓存包。

详细架构设计与分阶段路线图见 [docs/v3-architecture.md](docs/v3-architecture.md)。

## 本地开发与构建

### 前置依赖

- **Node.js 20+**（推荐 22+）
- **Rust stable 工具链**（`rustup`，`rustc >= 1.85`）
- **平台系统依赖**：
  - macOS：Xcode Command Line Tools
  - Windows：MSVC Build Tools + 系统自带 WebView2 Runtime
  - Linux (Ubuntu/Debian)：`libwebkit2gtk-4.1-dev build-essential curl wget file libxdo-dev libssl-dev libayatana-appindicator3-dev librsvg2-dev pkg-config`

### 常用命令

```bash
# 1. 安装前端依赖
npm install

# 2. 仅运行 Web 预览模式（与纯静态版同源）
npm run dev

# 3. 启动桌面原生模式（Vite + Rust 热重载）
npm run tauri dev

# 4. 运行前后端单元测试
npm test
cargo test --manifest-path src-tauri/Cargo.toml

# 5. 构建桌面生产包
npm run tauri build
```

## 目录结构

```text
netpulse (branch: v3)
├── src/                      # 统一 React 18 + TypeScript 前端
│   ├── services/nativeBridge.ts  # Tauri v2 IPC 类型安全桥接层
│   ├── pages/
│   │   ├── ProbePage.tsx         # Rust 原生 Ping / TCPing / Traceroute
│   │   ├── SettingsPage.tsx      # 设置与 Rust 原生自更新面板
│   │   └── tools/                # 23 个工具（含 LanScan / PortScan / SysInfo）
│   └── utils/                    # 纯离线算法与测试工具库
├── src-tauri/                # Tauri v2 + Rust 后端
│   ├── src/net/                  # ping / tcping / traceroute / scanner / sysinfo / http_proxy
│   ├── src/updater.rs            # Arke 风格单文件自更新与双源 SHA-256 校验
│   └── capabilities/             # Tauri v2 最小权限能力配置
├── tests/                    # Node 原生单测
├── docs/v3-architecture.md   # v3.0 架构与路线图文档
└── .github/workflows/ci-v3.yml   # Windows / macOS / Linux 多平台 CI
```

## 开源许可

本项目采用 [MIT License](LICENSE) 开源。

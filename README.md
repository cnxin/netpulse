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

## 当前已实现能力（`v3.0.0-alpha.3` · 五端全平台 · 30 个工具）

- **五端同源发布**：支持 **Windows x64（单文件 `.exe` + NSIS）** · **macOS Apple Silicon（`.app`）** · **Linux x86_64（`.deb` + 二进制）** · **Android arm64（正式签名 `.apk`）** · **iOS arm64（无签名 `.ipa`）**。

- **统一前端架构（30 个工具）**：完整整合原 Web 全部 **20 个纯离线/在线工具**（配置对比 Diff、20 项安全体检 Lint、10 厂商 156 条 CLI 速查、CyberChef 风格配方管道、子网/VLSM/CIDR、IP/MAC 换算含华为 `0835-712e-4913` 格式、光功率、HAR 分析、正则等），并内置 **10 个 Rust 原生桌面工具**。
- **Rust 原生网络引擎（`src-tauri/src/net/` · 22 个 IPC 命令）**：
  - **连通诊断**：零配置真实 ICMP Ping、任意端口 TCPing（22/3306/6379 等）、免 root 逐跳路由追踪（Traceroute）。
  - **SSL / TLS 证书检测**：纯 Rust `tokio-rustls` + `x509-parser` 握手解析完整证书链、到期天数、SAN、SHA-256 指纹，支持指定 SNI、回源 IP 与批量巡检。
  - **HTTP 细分耗时诊断**：手动精确拆解 DNS / TCP / TLS / TTFB / 下载全阶段瀑布条与最多 5 跳重定向链，支持强制解析 IP。
  - **本机网络、路由与监听端口**：跨平台读取网卡 IPv4/IPv6/MAC、默认网关、完整系统路由表、进程监听端口（含 PID 与进程名）、系统代理与 ARP 表。
  - **TCP 端口扫描 & 局域网设备扫描**：Tokio 异步高并发端口扫描（+Banner 抓取）与子网扫描（TCP + 系统 ARP + 离线 OUI）。
  - **代理连通测试（HTTP / HTTPS / SOCKS5）**：代理握手延迟、多目标并发验证与出口 IP 检测（认证凭据仅存内存）。
  - **全局后台掉线监控与 Webhook 告警**：切页不中断巡检、顶栏实时状态胶囊、飞书/钉钉/企业微信/通用 JSON Webhook 自动推送与 CSV 导出。
  - **Socket 调试助手 / 路径 MTU / WOL 唤醒**：原生 TCP/TLS/UDP 报文收发（UTF-8 & Hex）、DF 不分片二分探测 Path MTU（支持 9000 巨帧）与标准 102 字节 WOL 魔术包唤醒。
  - **无 CORS API 调试 & 站点连通**：桌面端自动经由 Rust `reqwest (rustls-tls)` 转发，返回真实 HTTP 状态码并支持系统代理。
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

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

## 当前已实现能力（`v3.0.0-alpha.21` · 五端全平台 + 无头 CLI/TUI · 46 个工具）

- **五端桌面/移动 + 独立 CLI/TUI 同源发布**：
  - GUI 客户端支持 **Windows x64（单文件 `.exe` + NSIS）** · **macOS Apple Silicon（`.app`）** · **Linux x86_64（`.deb` + 二进制）** · **Android arm64（正式签名 `.apk`）** · **iOS arm64（无签名 `.ipa`）**；
  - 独立无头命令行工具 **`netpulse-cli`**（含 `netpulse tui` 全屏交互工作台），提供 Windows x64 / macOS arm64 / Linux musl x86_64 & aarch64 静态二进制，支持 `--json` / `--jsonl` / `--csv` 自动化集成。
- **统一前端架构（46 个网络诊断与运维工具）**：
  - **链路诊断与测速**：真实 ICMP Ping（支持自定义包大小 Payload 与 TTL）、任意端口 TCPing、多目标红绿灯批量 Ping + 同屏延迟叠加对比图 + 资产台账导入 + 机房声效告警、并发流式 MTR、双端 TCP/UDP 测速 & iperf3 封装、TWAMP-Light、路径 MTU、插网线 10 秒全链路体检。
  - **抓包与协议调试（NetPulse Shark）**：本机 Npcap/libpcap 实时抓包、SSH 远端 tcpdump 流式抓包、离线 PCAP/PCAPNG 分析、科来式专家体检与通信热力矩阵、数据帧构造器 + **真实网卡 L2 发包（`pcap_sendpacket`）**、**PCAP 流量回放（Packet Player）**、零证书 HTTP 抓包代理与 Socket 收发调试。
  - **设备运维与割接**：纯 Rust 多协议终端（SSH / Telnet / 串口 / SFTP / 隧道 / 实时 Linux 仪表盘 / 自动录屏日志）、割接巡检单与多设备批量运维、**配置与大日志工作台**（Rust 流式原生拖拽秒开数 GB 日志、GBK/UTF-8/UTF-16 零乱码、OR/AND/通配符与上下文过滤、多厂商语法高亮、批配生成、文本清洗、Hex 实时编码识别、一键联动 Lint/Diff）、配置对比 Diff、20 项安全体检 Lint、SNMPv1/v2c/v3 巡检、设备资产台账、全局后台掉线监控（声效 + Webhook 告警）。
  - **网络发现、域名证书与计算速查**：局域网/端口/IP 资产矩阵扫描、mDNS/SSDP/Rogue DHCP 探测、TLS 证书链检测、HTTP 细分耗时、代理测试、子网/VLSM/CIDR 差集与路由冲突体检、批量 IPv4 模板、IP/MAC 换算（含华为 `0835-712e-4913`）、网卡 IP 方案一键切换、CyberChef 配方管道与 10 厂商 CLI 速查。
- **Arke 风格 Rust 单文件进程内自更新（`crates/netpulse-core/src/updater.rs`）**：
  - 支持官方 `api.github.com` 资产摘要与 `SHA256SUMS.txt` 双源校验 + 国内 HTTPS 加速镜像与系统代理；
  - 支持 **取消下载、HTTP `Range` 断点续传、20 秒停滞检测自动重试、已校验缓存秒级复用**，彻底避免更新中断后二次下载卡死；
  - Windows 单文件 `netpulse.exe` 进程内原子改名替换 + 健康检查与失败自动回滚，零 PowerShell。

详细架构设计与分阶段路线图见 [docs/v3-architecture.md](docs/v3-architecture.md)。

## 本地开发与构建

### 前置依赖

- **Node.js 20+**（推荐 22+）
- **Rust stable 工具链**（`rustup`，`rustc >= 1.89`）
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
cargo test --manifest-path crates/netpulse-core/Cargo.toml --lib
cargo check --workspace
cargo check --manifest-path src-tauri/Cargo.toml

# 5. 构建桌面生产包 / 独立 CLI
npm run tauri build
cargo build --release -p netpulse-cli
```

## 目录结构

```text
netpulse (branch: v3)
├── crates/
│   ├── netpulse-core/        # 共享 Rust 原生引擎（网络探测、抓包、终端、大日志索引、自更新）
│   └── netpulse-cli/         # 无头 CLI + ratatui 全屏交互 TUI（ping/log/shark/ssh/snmp/clock 等）
├── src/                      # 统一 React 18 + TypeScript 前端（46 个工具）
│   ├── services/nativeBridge.ts  # Tauri v2 IPC 类型安全桥接层
│   ├── pages/                    # 概览 / 连通诊断 / 设置与更新 / tools/*
│   └── utils/                    # 纯离线算法与测试工具库
├── src-tauri/                # Tauri v2 桌面/移动端壳层与 IPC 路由
├── tests/                    # Node 原生单测
├── docs/v3-architecture.md   # v3.0 架构与路线图文档
└── .github/workflows/ci-v3.yml   # Windows / macOS / Linux / Android / iOS / CLI 全平台 CI
```

## 开源许可

本项目采用 [MIT License](LICENSE) 开源。

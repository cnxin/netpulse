# NetPulse v3.0 架构设计文档

> 状态：**`v3.0.0` 正式版（五端 GUI + 纯静态 Web + 无头 CLI/TUI + 模块化扩展平台 + 官方文本编辑器）** · 分支：`v3`（`main` 分支归档保留 Flutter `v2.x`）

## 1. 架构选型：共享 Rust Core + Tauri v2 五端 GUI + 独立 CLI/TUI + 扩展平台

NetPulse v3.0 将客户端与网页端统一为 **单一仓库、一套 Rust 引擎、一套 React 18 / TypeScript 前端**，同时交付：
- **五端图形客户端**：Windows x64（绿色单文件 `.exe` + NSIS 安装包）、macOS Apple Silicon（`.app`）、Linux x86_64（`.deb` + `.tar.gz`）、Android arm64（正式签名 `.apk`）、iOS arm64（无签名 `.ipa`）
- **纯静态 Web 版**：与客户端 100% 共享 `src/`，自动检测 `__TAURI_INTERNALS__` 切换原生或浏览器引擎
- **独立无头命令行 & 全屏交互工作台 (`netpulse-cli`)**：支持 Windows / macOS / Linux musl (`x86_64` & `aarch64`)，提供 `--json` / `--jsonl` / `--csv` 与 9 页签 `ratatui` TUI
- **模块化扩展平台**：支持零代码声明式规则包（`rules`）与沙盒 UI 扩展（`ui`），离线 `.nppkg` 分发、企业私有静态源订阅与本地目录热重载

| 维度 | v2.x（Flutter + 独立 Web） | v3.0（Rust Core + Tauri v2 + Unified Web + CLI + Plugins） |
| :--- | :--- | :--- |
| 前端代码库 | Dart + React 两套 | **单一 React 18 / TS 前端（48 项工具 + 扩展中心）全端同源** |
| Windows 产物体积 | ~36 MB（多 DLL + `data/` 目录） | **绿色单文件 `NetPulse.exe`（约 10 MB，复用 WebView2）** |
| 自更新机制 | 外部更新器 + 目录覆盖 | **进程内原子改名替换 + HTTP Range 断点续传 + Android 直装** |
| 加密凭据存储 | Dart PBKDF2 Isolate | **Rust Argon2id + AES-256-GCM (`ring`) 本地 `.npv` 保险箱** |
| 可扩展能力 | 固定内置工具 | **沙盒 UI 插件 + 零代码规则包 + 企业私有扩展源 + 官方文本编辑器** |
| 无头自动化 | 无 | **`netpulse-cli`（Ping/MTR/SNMP/SSH/Log/Lint/Shark/TUI）** |

---

## 2. 总体分层架构

```text
┌────────────────────────────────────────────────────────────────────────────┐
│  Unified React 18 + TypeScript + Vite 6 Frontend (src/)                    │
│  ├─ 48 项网络诊断、抓包调试、配置运维、割接与速查工具                         │
│  ├─ 扩展中心（ExtensionsPage）与沙盒宿主（PluginHostFrame + window.netpulse）│
│  ├─ 官方旗舰扩展：高级文本与配置编辑器（CodeMirror 6 · 列块/折叠/正则/保存）   │
│  ├─ NetPulse Shark（抓包 · 诊断评分/热力矩阵/TCP时序图/构造发包/流量回放）     │
│  ├─ 配置与大日志工作台（流式索引/正则/转码/批配/Hex）与资产台账/凭据保险箱     │
│  └─ 全局后台掉线监控（桌面托盘常驻 · OS原生通知 · 声效/TTS · Webhook）         │
└────────────────────────────────────┬───────────────────────────────────────┘
                                     │ src/services/nativeBridge.ts (Tauri v2 IPC)
                                     ▼
┌────────────────────────────────────────────────────────────────────────────┐
│  Tauri v2 Shell (src-tauri/src/lib.rs + Android MainActivity.kt)           │
│  ├─ 桌面系统托盘 TrayIcon + 关窗最小化托盘 + OS 原生通知（移动端条件隔离）     │
│  ├─ Android 原生外链浏览器跳转 + FileProvider APK 安装桥接                    │
│  └─ 全异步 IPC 路由（CPU/IO 密集型任务统一 spawn_blocking 防主线程卡顿）       │
└────────────────────────────────────┬───────────────────────────────────────┘
                                     ▼
┌────────────────────────────────────────────────────────────────────────────┐
│  Shared Rust Core (crates/netpulse-core)  ◄──►  CLI & TUI (netpulse-cli)   │
│  ├─ net/ping.rs · mtr.rs · scanner.rs · ip_matrix.rs · wol_pmtud.rs        │
│  ├─ net/shark.rs        libpcap/Npcap 实时抓包 + pcap_sendpacket + PCAP回放 │
│  ├─ net/terminal.rs     russh SSH/SFTP/隧道 · Telnet · 串口 · portable-pty │
│  ├─ net/snmp.rs · tls_cert.rs · http_timing.rs · bench.rs · twamp.rs       │
│  ├─ log_reader.rs       流式大日志索引/过滤/转码 + 原子文本读写与系统文件框    │
│  ├─ plugins.rs          .nppkg 校验安装 · Zip-Slip 防护 · 隔离 KV · 远程源   │
│  ├─ config_lint.rs      跨厂商配置安全基线离线审计引擎                        │
│  ├─ vault.rs            Argon2id + AES-256-GCM 加密凭据库（空闲自动锁库）    │
│  └─ updater.rs          双源 SHA-256 自更新 · Range 断点续传 · 原子回滚      │
└────────────────────────────────────────────────────────────────────────────┘
```

---

## 3. 核心安全与可靠性设计

- **扩展平台最小权限沙盒（`plugins.rs` + `PluginHostFrame.tsx`）**：
  - `.nppkg` 安装严格执行 Zip-Slip 路径遍历阻断、符号链接拒绝、单文件与总解压体积上限及可选 SHA-256 核验；
  - 第三方 UI 扩展运行于 `<iframe sandbox="allow-scripts">`，不暴露 `window.__TAURI_INTERNALS__`，永久隔离加密凭据保险箱；
  - 所有宿主能力通过 `postMessage` RPC 经宿主权限网关按声明鉴权；`fs:pick` 使用宿主侧不透明 `handleId` 映射真实路径，扩展只能读写用户通过系统文件框明确选定的单个文件；隔离存储限定在 `plugins/_storage/<id>.json`（上限 2 MB）。
- **本地加密凭据保险箱（`vault.rs`）**：使用 `Argon2id`（19 MiB / t=2 / p=1）+ 16 字节 CSPRNG 盐派生 256 位密钥，`ring::aead::AES_256_GCM`（AAD=`netpulse-vault-v1`）加密落盘于 `vault.npv`；解锁后明文仅驻留当前会话内存，空闲超时自动清零锁库；向终端填充凭据走纯内存一次性交接。
- **高可靠应用内自更新（`updater.rs`）**：
  - 双源 SHA-256 核验（`api.github.com` 资产摘要 + `SHA256SUMS.txt`），支持系统代理与自定义 HTTPS 加速镜像；
  - 全局下载代次 + 随时取消 + 严格超时保护（摘要 5s/15s、建连 20s、单块停滞 20s）+ HTTP `Range` (`206 Partial Content`) 断点续传 + 已校验缓存复用；
  - Windows 单文件原地原子重命名替换 + 启动健康检查与失败自动回滚（覆盖 `updater_e2e.rs` 与 `windows-latest` CI 验证）；Android 校验完成后直接经 `FileProvider` 调起系统安装器。
- **跨平台安全边界**：全部外部探测命令采用参数数组直调，禁止通过 Shell 拼接执行；桌面专属依赖（`libloading` / `portable-pty` / `serialport` / `tray-icon`）严格按 `cfg` 隔离，确保 Android / iOS / Linux musl 全量构建通过。

---

## 4. v3.0.0 交付里程碑

- **Phase 1 — Desktop MVP**：[x] 已完成（Tauri v2 + Rust 引擎、基础探测与扫描、进程内自更新）
- **Phase 2 — 深度网工运维与抓包能力**：[x] 已完成（全协议终端、加密凭据保险箱、NetPulse Shark、配置与大日志工作台、后台托盘监控、割接时钟）
- **Phase 3 — 五端全平台与独立 CLI/TUI**：[x] 已完成（Windows / macOS / Linux / Android / iOS / 纯静态 Web + `netpulse-cli` 9 页签 TUI）
- **Phase 4 — 扩展平台与官方旗舰文本编辑器**：[x] 已完成（插件运行时、扩展中心、`.nppkg` 与私有源、CodeMirror 6 文本与配置编辑器、原生原子文件读写与官方等保规则包）

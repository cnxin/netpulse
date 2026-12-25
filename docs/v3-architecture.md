# NetPulse v3.0 架构设计文档

> 状态：**`v3.0.0-alpha.21`（全端融合 + 无头 CLI/TUI + 加密凭据保险箱）** · 分支：`v3`（`main` 分支保留稳定 Flutter `v2.x`）

## 1. 架构选型：共享 Rust Core + Tauri v2 五端 GUI + 独立 CLI/TUI

v3.0 将原本分裂的 Flutter 客户端与 React 网页版统一为 **单一仓库、一套 Rust 引擎、一套 React 18 / TypeScript 前端**，同时编译出：
- **五端图形客户端**：Windows x64（单文件 `.exe` + NSIS）、macOS Apple Silicon（`.app`）、Linux x86_64（`.deb` + 便携二进制）、Android arm64（正式签名 `.apk`）、iOS arm64（无签名 `.ipa`）
- **纯静态 Web 版**：与客户端 100% 共享 `src/`，自动检测 `__TAURI_INTERNALS__` 切换引擎
- **独立无头命令行 & 全屏终端工作台 (`netpulse-cli`)**：支持 Windows / macOS / Linux musl (x86_64 & aarch64)，提供 `--json` / `--jsonl` / `--csv` 与 9 页签 `ratatui` TUI

| 维度 | v2.x（Flutter + 独立 Web） | v3.0（Rust Core + Tauri v2 + Unified Web + CLI） |
| :--- | :--- | :--- |
| 前端代码库 | Dart + React 两套 | **单一 React 18 / TS 前端（46 个工具）全端同源** |
| Windows 产物体积 | ~36 MB（多 DLL + `data/` 目录） | **单文件 `netpulse.exe`（约 9–12 MB，复用 WebView2）** |
| 自更新机制 | 外部 C++ 更新器 + 目录覆盖 | **进程内原子改名替换 + HTTP Range 断点续传 + 秒级回滚** |
| 加密凭据存储 | Dart PBKDF2 Isolate | **Rust Argon2id + AES-256-GCM (`ring`) 本地 `.npv` 保险箱** |
| 无头自动化 | 无 | **`netpulse-cli`（Ping/MTR/SNMP/SSH/Log/Lint/Shark/TUI）** |

---

## 2. 总体分层架构

```text
┌────────────────────────────────────────────────────────────────────────────┐
│  Unified React 18 + TypeScript + Vite 6 Frontend (src/)                    │
│  ├─ 46 个网络诊断、抓包调试、配置运维与速查工具                                │
│  ├─ 连通诊断（ICMP Payload/TTL · TCPing · 多Ping叠加图/声效/TTS · 实时MTR）   │
│  ├─ NetPulse Shark（抓包 · 科来专家体检/热力矩阵/TCP时序图 · 构造发包 · 回放） │
│  ├─ 配置与大日志工作台（Tauri原生拖拽 · 流式正则/上下文/转码 · 批配 · Hex）    │
│  ├─ 设备资产台账、快照 Diff/Lint 与 Argon2id 加密凭据保险箱 (VaultPanel)       │
│  └─ 全局后台掉线监控（桌面托盘常驻 · OS原生通知 · 声效/TTS · Webhook）         │
└────────────────────────────────────┬───────────────────────────────────────┘
                                     │ src/services/nativeBridge.ts (Tauri v2 IPC)
                                     ▼
┌────────────────────────────────────────────────────────────────────────────┐
│  Tauri v2 Shell (src-tauri/src/lib.rs)                                     │
│  ├─ 桌面托盘 TrayIcon + 关窗最小化托盘 + OS 原生通知（移动端自动条件隔离）      │
│  └─ 全异步 IPC 路由（CPU/IO 密集型任务统一 spawn_blocking 防主线程卡顿）       │
└────────────────────────────────────┬───────────────────────────────────────┘
                                     ▼
┌────────────────────────────────────────────────────────────────────────────┐
│  Shared Rust Core (crates/netpulse-core)  ◄──►  CLI & TUI (netpulse-cli)   │
│  ├─ net/ping.rs · mtr.rs · scanner.rs · ip_matrix.rs · wol_pmtud.rs        │
│  ├─ net/shark.rs        libpcap/Npcap 实时抓包 + pcap_sendpacket + PCAP回放 │
│  ├─ net/terminal.rs     russh SSH/SFTP/隧道 · Telnet · 串口 · portable-pty │
│  ├─ net/snmp.rs · tls_cert.rs · http_timing.rs · bench.rs · twamp.rs       │
│  ├─ log_reader.rs       检查点大日志索引 · OR/AND/通配符/Regex · 流式转码    │
│  ├─ config_lint.rs      跨厂商配置安全基线离线审计引擎                        │
│  ├─ vault.rs            Argon2id + AES-256-GCM 加密凭据库（空闲自动锁库）    │
│  └─ updater.rs          Arke 单文件自更新 · Range 断点续传 · 双源 SHA-256    │
└────────────────────────────────────────────────────────────────────────────┘
```

---

## 3. 核心安全与可靠性设计

- **本地加密凭据保险箱（`vault.rs`）**：使用 `Argon2id`（19 MiB / t=2 / p=1）+ 16 字节 CSPRNG 盐派生 256 位密钥，`ring::aead::AES_256_GCM`（AAD=`netpulse-vault-v1`）加密存储于 `vault.npv`；解锁后密钥与明文仅驻留当前会话内存，空闲超时自动清零锁库；向运维终端一键填充凭据仅通过纯内存变量一次性交接，绝不写入 `localStorage` / `sessionStorage`。
- **Arke 风格自更新与防卡死（`updater.rs`）**：
  - 双源 SHA-256 核验（`api.github.com` 资产摘要 + `SHA256SUMS.txt`），支持国内 HTTPS 加速镜像与系统代理；
  - 全局下载代次 + 随时取消 + 严格超时保护（摘要 5s/15s、建连 20s、单块停滞 20s）+ **HTTP `Range` (`206 Partial Content`) 断点续传** + **已校验完整缓存复用**；
  - Windows 单文件原地原子重命名 + 1.5 秒健康检查与失败回滚，零 PowerShell；已纳入 `crates/netpulse-core/tests/updater_e2e.rs` 与 `windows-latest` CI 自动化验证。
  - *正式版代码签名说明*：v3.0 GA 阶段将评估接入 [SignPath.io](https://signpath.io/) 开源免费代码签名证书，消除 Windows SmartScreen 首次运行未知发布者提示。
- **零 Shell 注入与跨平台安全边界**：全部外部探测命令采用参数数组直调，禁止 `sh -c` / `cmd /c`；所有桌面专属能力（`libloading` / `portable-pty` / `serialport` / `tray-icon`）严格按 `cfg` 隔离，确保 Android / iOS / Linux musl 全量绿灯。

---

## 4. 路线图完成状态

- **Phase 1 — Desktop MVP**：已全部完成
  - [x] Tauri v2 + Rust 后端脚手架与统一 React/TS 前端融合
  - [x] 原生 ICMP Ping（含 Payload/TTL）、TCPing、流式路由追踪与并发 MTR
  - [x] 高并发端口扫描、局域网扫描、IP 资产矩阵与本机网络/IP 方案切换
  - [x] Arke 风格单文件进程内自更新引擎（含取消、断点续传、缓存清理与 E2E 测试）
- **Phase 2 — 进阶网工运维与四款标杆工具融合**：已全部完成
  - [x] 全协议运维终端（SSH / SFTP / 隧道 / Telnet / 串口 / 本地 PTY / 自动录屏 / 批配慢发）
  - [x] 本地 Argon2id + AES-256-GCM 加密凭据保险箱（自动锁库、改密、加密导入导出、终端内存直连）
  - [x] TLS 证书链、HTTP 细分耗时、SNMP v1/v2c/v3、WOL、mDNS/SSDP、双端打流、TWAMP、文件共享
  - [x] 全局后台掉线监控 + **桌面系统托盘驻留** + **OS 原生通知** + 声效/TTS 语音 + 多通道 Webhook
  - [x] NetPulse Shark（本机/SSH/离线抓包、科来专家诊断/热力矩阵/TCP 时序梯形图/HTML 报告、报文克隆与 `pcap_sendpacket` 真实发包、PCAP 流量回放）
  - [x] 配置与大日志工作台（Tauri 原生拖拽、流式 OR/AND/通配符/正则与上下文过滤、编码转换另存、多厂商高亮全站复用、批配直推 Lint/Diff/终端慢发、Hex 编码识别）
- **Phase 3 — 全端统一与独立 CLI/TUI**：已全部完成
  - [x] 五端同源 CI 发布（Windows / macOS / Linux / Android APK / iOS IPA）+ 纯静态 Web 构建
  - [x] 独立无头 `netpulse-cli`（含 `ping` / `log` / `lint` / `shark inspect` 等）与 9 页签全屏 `netpulse tui`（含多 Ping 红绿灯墙与大日志检索）

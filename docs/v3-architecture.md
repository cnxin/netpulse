# NetPulse v3.0 架构设计文档

> 状态：**Phase 1 Desktop MVP（`v3.0.0-alpha.1`）** · 分支：`v3`（`main` 分支继续维护稳定的 Flutter `v2.x` 正式版）

## 1. 为什么启动 v3.0（Tauri v2 + Rust + Unified React/TS）

在 v2.x 演进过程中，我们同时维护了 Flutter 客户端（`cnxin/netpulse`）和纯静态 React/TS 网页版（`cnxin/netpulse-web`），带来三个核心工程痛点：

1. **双端 UI 与离线算法重复维护**：配置对比 Diff、配置安全体检 Lint、多厂商 CLI、MAC/IP/子网换算、编码配方管道需要在 Dart 与 TypeScript 中各维护一套。
2. **Windows 多 DLL 产物体积大且更新脆弱**：Flutter Windows 产出包含 `netpulse.exe`、`flutter_windows.dll`、多个插件 DLL 及 `data/` 目录（解压 ~36 MB）；跨进程目录覆盖在 Windows 上易受杀软（Defender/360/火绒）拦截或文件锁干扰。
3. **底层网络能力与并发性能上限**：Dart 单线程事件循环与异步 Isolate 通信在高并发端口/局域网扫描、原始套接字、SNMP/SSH/抓包代理等网工重负载场景下，相比 Rust + Tokio 零拷贝异步运行时有明显开销。

**v3.0 选型：Tauri v2 + Rust 后端 + 统一 React 18 / TypeScript 前端**

| 维度 | v2.x（Flutter + 独立 Web） | v3.0（Tauri v2 + Rust + Unified Web） |
| :--- | :--- | :--- |
| 前端代码库 | Dart Flutter + React Web 两套 | **一套 React/TS 代码同时构建桌面端与纯静态网页版** |
| Windows 产物体积 | ~36 MB（多 DLL + `data/` 目录） | **单文件 `netpulse.exe`（约 8–12 MB，复用系统 WebView2）** |
| Windows 自更新机制 | 外部 C++ 更新器 + 跨进程目录覆盖 | **进程内单文件原子改名替换（参考 Arke 设计）** |
| 异步网络与并发引擎 | Dart Isolate + 系统命令 | **Rust + Tokio 多核异步引擎 + `reqwest (rustls-tls)`** |
| 原生 TLS / OpenSSL 依赖 | 依赖系统证书/动态库 | **纯 Rust `rustls-tls` 零 OpenSSL 外部依赖** |
| 后续移动扩展 | 原生 Flutter Android/iOS | Tauri v2 Mobile（Phase 3 按需演进） |

---

## 2. 总体分层架构

```text
┌────────────────────────────────────────────────────────────────────┐
│  Unified React 18 + TypeScript + Vite 6 UI (src/)                  │
│  ├─ 20 个纯离线/Web 工具（与网页版 100% 同源共享）                    │
│  ├─ 3 个 Rust 原生新工具（局域网扫描 / 端口扫描 / 本机网络与代理）     │
│  ├─ 探测页（自动检测桌面原生 -> Rust ICMP/TCPing/Traceroute）         │
│  ├─ API 调试台（桌面端自动走 Rust reqwest，彻底摆脱 CORS 限制）       │
│  └─ 设置页（主题 / 隐私脱敏 / 代理与镜像 / Rust 原生校验自更新）      │
└───────────────────────────────┬────────────────────────────────────┘
                                │ src/services/nativeBridge.ts
                                │ (自动检测 __TAURI_INTERNALS__)
                                ▼
┌────────────────────────────────────────────────────────────────────┐
│  Tauri v2 IPC Command Layer (src-tauri/src/lib.rs)                 │
│  ├─ net/mod.rs        参数白名单校验 / CIDR 解析 / 隐藏窗口启动器    │
│  ├─ net/ping.rs       ICMP Ping / 任意端口 TCPing / 免 root 路由追踪 │
│  ├─ net/scanner.rs    Tokio 高并发 TCP 端口扫描(+Banner) / LAN 扫描  │
│  ├─ net/sysinfo.rs    跨平台网卡 / 默认网关 / 系统代理 / ARP 邻接表  │
│  ├─ net/http_proxy.rs 无 CORS HTTP 客户端（rustls + 代理切换）       │
│  └─ updater.rs        Arke 风格进程内原子自更新 + 双源 SHA-256 校验  │
└────────────────────────────────────────────────────────────────────┘
```

---

## 3. 核心机制：Arke 风格 Rust 进程内自更新（Windows 单文件）

在 v2.x 排障中，我们深入研究了开源 Rust 工具 [Koimsurai/Arke](https://github.com/Koimsurai/Arke) 的更新设计。Windows NTFS 允许对**正在运行中的 `.exe` 文件执行同目录重命名**（只是禁止直接删除或覆写内容）。得益于 Tauri v2 在 Windows 上产出**单文件 `netpulse.exe`**，v3.0 实现了极简且高可靠的进程内原子自更新：

1. **双源校验（支持国内镜像）**：
   - 检查更新优先直连/走系统代理访问 `api.github.com`，解析 Release 资产服务端自带的官方 `digest: "sha256:..."`；
   - 下载阶段允许配置 HTTPS 加速镜像前缀（仅加速文件流，元数据与校验和始终锁定官方域名）；
   - 若 `SHA256SUMS.txt` 可达则执行**双源交叉一致性校验**，否则回退官方 `api.github.com` 摘要；落盘后与真正安装前执行**两次 SHA-256 复验**。
2. **Windows 单文件原子替换 + 秒级原地回滚**：
   - 不调用 PowerShell / CMD，不向 `%TEMP%` 释放执行器，不产生 `Zone.Identifier`（MotW）；
   - 将当前运行中的 `netpulse.exe` 重命名为同目录 `netpulse.exe.old`；
   - 将校验通过的新版 `netpulse.exe` 移入/复制到原路径；
   - 拉起新版进程并传入 `--after-update <old_pid>`；
   - 旧进程等待 **1.5 秒健康检查**：若新进程立即退出（如被杀软拦截或损坏），旧进程立刻将 `netpulse.exe.old` 换回 `netpulse.exe` 完成**秒级原地回滚**；
   - 若新进程存活，旧进程正常退出；新进程在下次启动时自动清理残留的 `*.old` 与过期下载缓存。
3. **macOS / Linux**：
   - 校验通过后按平台解压/打开缓存目录或引导覆盖，启动时同样自动清理过期缓存（超过 7 天或已升级旧版本）。

> 注：Windows SmartScreen 首次启动蓝屏提示取决于是否拥有代码签名证书（OV/EV 或 SignPath 开源免费代码签名），与语言/框架本身无关。v3.0 稳定后可接入 SignPath.io 免费开源代码签名彻底消除 SmartScreen 弹窗。

---

## 4. 安全边界与工程约束

- **零 Shell 注入**：全部外部系统探测命令（如免 root `ping` / `tracert` / `traceroute` / `arp` / `scutil`）均使用 `Command::new(bin).arg(...)` 严格传参，绝不拼接 `sh -c` / `cmd /c`，并对 `host` 参数做严格字符白名单与首字符防 `-` 标志注入校验。
- **隐藏子进程控制台**：Windows 下所有子进程均显式注入 `CREATE_NO_WINDOW (0x08000000)`，杜绝黑框闪烁。
- **更新域名强约束**：Release API 与官方下载默认限制在 `api.github.com` / `github.com` / `objects.githubusercontent.com` / `release-assets.githubusercontent.com`；镜像仅允许 HTTPS。
- **响应体与缓存有界保护**：Native HTTP 代理响应体限制 2 MB 防止内存膨胀；LAN 扫描限制最大 `/20`（4094 主机）；并发任务通过 Tokio `Semaphore` 严格限流。

---

## 5. 分阶段路线图

- **Phase 1（当前 · `v3.0.0-alpha.1`）Desktop MVP**
  - [x] Tauri v2 + Rust 后端脚手架与统一 React/TS 前端融合（20 离线工具 + 3 Rust 原生工具）
  - [x] Rust 原生 ICMP Ping / 任意端口 TCPing / 路由追踪（Traceroute）
  - [x] Rust 异步并发 TCP 端口扫描（含 Banner 抓取）与局域网设备扫描（TCP + ARP + OUI）
  - [x] 跨平台本机网络信息（网卡 / 默认网关 / 系统代理 / ARP 表）与无 CORS HTTP 代理
  - [x] Arke 风格单文件进程内自更新引擎 + 过期缓存自动清理
  - [x] Windows / macOS / Linux 多平台 GitHub Actions CI
- **Phase 2（进阶网工与运维能力迁移）**
  - [ ] 全协议终端（Rust `russh` SSH / Telnet / `serialport` 串口 / `portable-pty` 本地 Shell + `xterm.js`）
  - [ ] 加密设备资产台账 & 配置快照库（Rust `argon2` + `aes-gcm` + SQLite）
  - [ ] 原生 TLS/SSL 证书检测、HTTP 细分耗时瀑布、SNMP v1/v2c/v3、WOL、mDNS/SSDP
  - [ ] 后台掉线监控 + 系统托盘通知 + Webhook 告警
  - [ ] Windows 自动化 E2E 自更新测试 & 正式 Release 流水线（含 SignPath 开源签名评估）
- **Phase 3（全端统一）**
  - [ ] 探索 Tauri v2 Mobile（Android / iOS）与纯静态 GitHub Pages Web 构建共用同一套 `src/`

# NetPulse 隐私与数据安全说明 / Privacy Policy

NetPulse 是一款以**本地直连、离线优先、零数据上传**为原则的 MIT 开源网络诊断与运维工作台。本文档明确列出 NetPulse 在本地存储、网络通信、凭据保护与 AI (MCP) 访问中的完整数据边界。

NetPulse is an MIT-licensed, local-first network diagnostics and operations workbench. This document defines its complete data, credential, network, and AI (MCP) privacy boundaries.

---

## 1. 零遥测与零后台上报 / Zero Telemetry

- **无埋点、无分析 SDK、无崩溃自动上报**：NetPulse 不包含任何第三方统计代码、广告跟踪器或遥测上报服务。
- **离线可用**：子网/VLSM、IPv6、MAC/OUI 转换、配置安全体检、文本编辑器/Diff、大日志检索、PCAP 离线分析、编解码与正则表达式工具均 100% 在本机运行，不发起任何联网请求。
- **No analytics, tracking, or crash telemetry**: NetPulse ships with zero telemetry SDKs and zero background phone-home tasks. All offline engineering tools run 100% locally.

---

## 2. 凭据与本地存储边界 / Local Storage & Credential Boundaries

- **零云同步**：设备台账、会话配置、界面偏好、监控目标和本地日志仅保存在你的设备本地（浏览器 `localStorage` 或操作系统应用数据目录）。
- **SSH / 密码库保护**：桌面客户端支持使用操作系统原生凭据库（Windows Credential Manager / macOS Keychain / Linux Secret Service）或本地主密码加密（AES-256-GCM）保存凭据；**导出「工作台配置备份 JSON」时会递归剔除所有密码、私钥、口令、Token 与 Webhook 密钥**。
- **截屏隐私脱敏**：开启顶部「隐私脱敏」开关后，公网 IPv4/IPv6、归属地与 ASN 字段在界面与导出报告中自动掩码处理（如 `AS****`）。
- **Local-only storage**: All configurations, host inventories, and logs stay strictly on your machine. Workspace backup exports recursively strip all passwords, private keys, passphrases, tokens, and webhook secrets.

---

## 3. 内置只读 MCP 服务安全边界 / Read-Only MCP Server Boundary

当你在终端主动启动 `netpulse mcp` 连接 AI 客户端（Claude Code / Cursor / Antigravity 等）时：

- **纯本地 stdio 管道**：仅通过标准输入输出（`stdin` / `stdout`）与当前 AI 客户端通信，**不监听任何 TCP/UDP 网络端口**。
- **严格只读工具集**：仅暴露只读诊断与离线分析工具（Ping / TCPing / 路由追踪 / TLS / HTTP GET/HEAD 耗时 / 子网与 MAC 计算 / 配置安全体检 / PCAP 摘要 / 大日志过滤 / 本机路由端口与活跃连接）。
- **绝对隔离敏感与写操作**：MCP 协议层**不提供**密码库读取、SSH/Telnet/串口命令执行、网卡 IP 修改、WOL 发包或磁盘文件写入能力；配置体检返回的匹配片段会自动对密码与团体字进行脱敏替换。
- **Strict read-only isolation**: `netpulse mcp` runs strictly over local `stdio` (never opens a network socket), exposes only read-only diagnostic/offline tools, never accesses Vault/SSH/write operations, and automatically redacts secrets in config-lint snippets.

---

## 4. 全部可选联网请求清单 / Explicit List of Optional Outbound Requests

NetPulse 仅在你**主动触发**以下特定功能时，直接从本机发起对应的出站网络请求（不经过任何 NetPulse 中转服务器）：

| 功能 / Feature | 触发时机 / Trigger | 目标服务 / Destination | 用途 / Purpose |
| :--- | :--- | :--- | :--- |
| 应用内更新 / In-App Updater | 点击「检查更新」或 `netpulse self-update` | `api.github.com` / `github.com`（及可选自配镜像） | 查询最新版本并下载官方 SHA-256 校验文件 |
| 纯静态 Web 版客户端版本号同步 / Web Release Badge | 仅在浏览器 Web 版访问时自动查询（每 10 分钟缓存一次） | `api.github.com/repos/cnxin/netpulse/releases/latest` | 展示最新已发布的客户端版本号与下载链接（桌面/移动客户端不发此请求） |
| 在线网络诊断 / Network Probes | 点击 Ping / TCPing / MTR / TLS / HTTP / 扫描 / SNMP | 你手动输入的 IP、域名或 URL | 由本机直连执行诊断探测 |
| 公网 IP、归属地、DNS DoH、RDAP、ICP | 打开概览或主动查询 | 对应公共接口（如 Cloudflare / Aliyun DoH、IP Geo、RDAP 等） | 解析公开 DNS 记录、公网出口信息与归属地 |
| 扩展市场在线目录 / Extension Registry | 在扩展中心点击「刷新目录」或安装扩展 | 官方 GitHub Pages 索引或你手动添加的索引 URL | 拉取扩展列表与 `.nppkg`（安装前强制核验 SHA-256） |
| 掉线监控 Webhook 告警 / Monitor Alerts | 你主动开启并填写 Webhook URL 后触发告警 | 你配置的飞书 / 钉钉 / 企微 / 自定义 Webhook 地址 | 推送链路故障与恢复通知 |

---

## 5. 开源可审计 / Open-Source Auditability

NetPulse 全部前后端及 CLI 源码基于 **MIT 协议**公开发布在 [GitHub (`cnxin/netpulse`)](https://github.com/cnxin/netpulse)，所有安装包均由 GitHub Actions 自动构建并附带官方 `SHA256SUMS.txt` 校验指纹，欢迎随时审计与自行编译。

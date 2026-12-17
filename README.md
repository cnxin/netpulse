# NetPulse

跨平台现代网络诊断与运维工具箱，基于 **Flutter** 构建，面向 **Android、Windows、iOS、macOS**，同步支持 **浅色极简** 与 **深色监控** 双主题，内置 **20 个实用工具**（按 5 大功能模块组织）。

## 下载与安装（免登录）

前往 **[Releases 页面](https://github.com/cnxin/netpulse/releases)** 或直接下载最新构建（每次 `main` 推送通过 CI 后自动更新 `latest`；推送 `v*` 标签会自动创建固定版本发行版）：

| 平台 | 最新版直链 | 说明 |
| :--- | :--- | :--- |
| **Android** | [NetPulse-latest-android.apk](https://github.com/cnxin/netpulse/releases/download/latest/NetPulse-latest-android.apk) | 下载 APK 直接安装 |
| **Windows (x64)** | [NetPulse-latest-windows-x64.zip](https://github.com/cnxin/netpulse/releases/download/latest/NetPulse-latest-windows-x64.zip) | 解压后运行 `NetPulse/netpulse.exe` |
| **macOS (Apple Silicon)** | [NetPulse-latest-macos-arm64.zip](https://github.com/cnxin/netpulse/releases/download/latest/NetPulse-latest-macos-arm64.zip) | 解压运行 `netpulse.app`；未签名首次打开若提示无法验证，可执行 `xattr -cr netpulse.app` |
| **iOS (无签名)** | [NetPulse-latest-ios-unsigned.ipa](https://github.com/cnxin/netpulse/releases/download/latest/NetPulse-latest-ios-unsigned.ipa) | 需使用个人 Apple ID 通过 Sideloadly / AltStore / SideStore / Xcode 签名安装 |

> 完整产品设计、四端平台权限矩阵与分批路线图见 [docs/design-plan.md](docs/design-plan.md)。

## 核心定位与设计风格

- **极简浅色 + 专业深色**：融合清爽留白、柔和氛围渐变与高对比胶囊操作，同时提供适合长时间挂机监控的深海青绿深色主题。
- **跨平台优雅降级**：默认免 root / 免管理员运行；在 Windows / macOS 上提供完整底层网络能力，在 Android 11+ 与 iOS 上基于系统合法 API 最大化实现并对受限字段给出清晰降级提示。
- **5 主入口 + 快捷命令**：`概览` · `局域网` · `诊断` · `本机与路由` · `工具箱`（支持分类筛选与收藏置顶），配合 `Ctrl/⌘ + K` 智能意图命令面板与一键隐私脱敏。

## 分批路线图

### Batch 1 — 核心全能闭环（已完成 ✅）
- **概览与本机**：网卡与 IPv4/IPv6（区分 GUA / ULA / Link-Local）、公网出口（支持纯离线模式）、IPv6 四步分级诊断、一键综合网络体检
- **局域网**：网段设备扫描（ARP/NDP + 并发探测 + 离线 OUI 厂商识别 + Android/iOS 降级）、设备备注、设备详情与并发 TCP 端口扫描、WOL 远程唤醒
- **连通诊断**：Ping (ICMP) 与 TCPing (TCP) 实时探测（KPI 卡、延迟曲线、阈值线、丢包标记、智能粘贴、原始日志）
- **本机与路由**：IPv4/IPv6 路由表（噪声折叠、Flags 中文释义、「去哪儿走」命中查询）、桌面端本机监听端口与进程查看
- **工具箱（离线）**：IPv4/IPv6 子网掩码计算器（反掩码、32 位二进制条、VLSM 拆分、CIDR 聚合、IPv6 展开压缩）、IP/MAC 格式换算、端口/HTTP 状态码/私网段速查
- **工具箱（联网）**：ICP 备案查询（默认免 Key 公开接口一键查询 + 网页直达 + 可选自定义 API，批量与导出）、DNS 多源并发对比（含 DoH）、SSL/TLS 证书检测（支持指定 IP + SNI）、WHOIS/RDAP 查询、HTTP/HTTPS 耗时瀑布与重定向链、IP 归属地与 ASN 查询

### Batch 2 — 专业进阶（已完成 ✅）
- **诊断增强**：Traceroute / MTR 实时路由追踪（逐跳 IP / 归属地 / ASN / 丢包 / 延迟条）、Ping / TCPing 多目标同图对比、批量 Ping / TCPing 拨测（分组保存 + 排序 + CSV 导出）
- **本机与路由增强**：路由快照 Diff 对比、ARP / NDP 缓存查看与 DNS 刷新命令提示、Hosts 与系统代理只读查看、实时网速与流量曲线
- **工具箱新增 4 项**：独立端口扫描（单机多端口 + 整网段端口发现）、代理连通性测试（HTTP / SOCKS5 含认证与出口 IP）、mDNS / SSDP 局域网服务发现、带宽 / 传输时间 / MTU 计算

### Batch 3 — 进阶扩展（已完成 ✅）
- **工具箱新增 6 项（现共 20 个工具，按 5 大模块分类）**：
  - **站点 / AI 连通性测试**：内置 ChatGPT、Gemini、Grok、Claude、OpenAI API、Google、YouTube、GitHub、X、Cloudflare、百度、哔哩哔哩等 12 个预设，支持自定义增删改与当前网络 / HTTP / SOCKS5 代理模式，并发检测并如实区分可达、受限/需验证与不可达
  - **网络测速 / 局域网双端互测**：无广告公网 HTTP 测速（默认 Cloudflare，支持自定义 / LibreSpeed 兼容节点）+ 两台 NetPulse 设备的局域网 TCP 吞吐服务端/客户端互测
  - **Socket 调试助手**：TCP / UDP / WebSocket 收发客户端，支持 UTF-8 与 Hex 报文模式及 `\r\n` 追加
  - **定时掉线监控**：周期性 Ping / TCPing 巡检、可用率统计、24 格状态条与状态变更告警日志（会话打开期间运行）
  - **网络编解码工具**：URL 编解码与 Query 拆解、RFC 3492 Punycode 中文域名互转、Base64 / Base64URL、纯本地 JWT 解析（含过期提示，不校验签名）
  - **Wi-Fi 信号与链路**：桌面端（Windows / macOS / Linux）查看 SSID、信道、协议模式、协商速率与定时信号趋势；移动端优雅降级
- **安全与迁移增强**：ARP 缓存页内置 **ARP 冲突 / 多 IP 共用 MAC / 网关 MAC 基线变更** 检测；设置页 JSON 导出支持勾选是否包含 ICP API 密钥，覆盖设备备注、收藏、WOL、批量分组与监控目标。

> **暂缓的可选原生扩展**：为保持纯 Dart、零提权及四端 CI 稳定，桌面端系统托盘常驻、授权写入 Hosts / 静态路由、以及完整 iPerf3 协议/Android 原生周边 Wi-Fi 信道扫描暂保留为后续可选增强项。

## 快速开始

### 1. 环境要求
- Flutter `stable`（本仓库基于 Flutter 3.50+ / Dart 3.14+ 初始化）
- 如在国内网络环境，建议配置官方镜像：

```bash
export PUB_HOSTED_URL="https://pub.flutter-io.cn"
export FLUTTER_STORAGE_BASE_URL="https://storage.flutter-io.cn"
```

### 2. 获取依赖与检查

```bash
flutter pub get
flutter analyze
flutter test
```

### 3. 运行与构建

```bash
# Android APK（需安装 JDK 17 与 Android SDK）
flutter build apk --release

# Windows 桌面端（在 Windows 上运行）
flutter build windows --release

# macOS 桌面端（需安装完整 Xcode）
flutter build macos --release

# iOS（需完整 Xcode 与开发者签名）
flutter build ios --release --no-codesign
```

> **macOS 沙盒说明**：由于直接调用系统 `/sbin/ping`、`/usr/sbin/arp`、`/sbin/route`、`/usr/sbin/netstat`、`/usr/sbin/lsof`，`macos/Runner/*.entitlements` 默认关闭了 `com.apple.security.app-sandbox`（适用于直接分发）。若后续计划上架 Mac App Store，需开启沙盒并将子进程调用替换为对应的原生 API。

> **ICP 备案查询说明**：本应用不内置任何绕过工信部官网验证码的逻辑。默认使用 [UApiPro (uapis.cn)](https://uapis.cn/) 正式 OpenAPI 文档提供的免 Key 公开接口实现一键按域名查询，并在页面内提供工信部官网、站长之家、BeianX、爱站备案一键直达链接；如需更高稳定性或按主体/备案号查询，也可在「设置 → ICP 备案查询 API（可选）」中覆盖为自己的合法第三方或自建接口（凭证仅存本机）。


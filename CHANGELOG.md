# 更新日志（Changelog）

本文件记录 **NetPulse** 每个正式版本的变更内容；GitHub Actions 在检测到 `pubspec.yaml` 版本号升级（对应 `vX.Y.Z` 标签尚未存在）时，会自动提取此处对应 `## vX.Y.Z` 小节作为 GitHub Release 更新说明，并永久保留该版本的各平台安装包与校验文件。

## v2.0.3 — 2026-12-18

### 修复与优化
- **修复 macOS / iOS 原生 ICMP 串包问题**：在 Darwin `SOCK_DGRAM` ICMP/ICMPv6 接收逻辑中，对 `Time Exceeded` 与 `Destination Unreachable` 报文改为严格校验内嵌 IP 协议（ICMP/ICMPv6）、内嵌类型（Echo Request）、原始目标地址及序列号，丢弃截断或非 ICMP 的无关回包（如后台 UDP 触发的 `Port Unreachable`），避免个别跳数被误标为假高延迟或错误不可达。
- **单次路由追踪改为默认 3 轮取样 + 错峰发包**：对齐系统 `tracert` 习惯，单次追踪默认每跳探测 3 轮（标题栏实时显示 `第 1/3 轮` → `第 3/3 轮`；若首轮全超时则直接结束不浪费等待），避免单包抖动或限速偶发峰值（例如偶发 ~300 ms 尖刺而实际均值 ~30 ms）误导判断，同时提高对 ICMP 限速中间跳的发现率；探针发射增加 25 ms 轻量错峰间隔，并在已命中目标后跳过排队中的超跳数探针，减少突发碰撞。
- **提高连续超时截断阈值（6 → 10）**：适配运营商骨干与云厂商清洗节点常见的 6–9 跳连续静默 MPLS 链路，避免在到达终点前被误判提前截断。
- **延后归属地查询并优化缓存**：将 `IpGeoService` HTTPS 归属地查询延后至单次探测全部轮次结束后（或 MTR 每轮结束间隙）发起，避免与 ICMP 探测包争抢链路；失败结果不再写入空缓存，并修正结束后的状态回调保护。
- **明确展示到达状态与不可达标记**：路由追踪标题栏新增「已到达目标」「未到达 · 提前截断」「未到达目标」状态胶囊与原因提示条，目标行显示「目标」标签；中间跳返回 `dest_unreach` 时显示标准不可达标识（`!N` / `!H` / `!P` / `!F` / `!X` / `!S` / `!U`，含中文悬停提示与 TSV 导出，UDP 命中终点不误标）。
- **收紧 Windows 原生 ICMP 计时与载荷**：将 `IcmpSendEcho` / `Icmp6SendEcho2` 的默认请求载荷从 8 字节调整为与系统 `ping` 一致的 **32 字节**（macOS / iOS 同步对齐 32 字节载荷），计时区间收窄至紧贴系统调用前后（排除句柄打开/关闭耗时），`cnt == 0` 超时回包时亦优先采用内核 `RoundTripTime`，并将 Win32 不可达状态码标准化为标准 ICMPv4/ICMPv6 code；`ping 兜底` 计时起点后移至子进程启动之后。

## v2.0.2 — 2026-12-18

### 新增功能
- **Wi-Fi 扫描与信道分析（全面重构）**：将原「Wi-Fi 信号与链路」升级为 **当前链路 / 周边扫描 / 信道分析** 三页签工作台，新增统一原生通道 `com.cnxin.netpulse/wifi`（零新增第三方插件）：
  - **Windows**：改用 Win32 原生 WLAN API（`wlanapi.lib`），彻底解决中文系统 `netsh` 编码乱码导致信道、信号、速率与频段缺失的问题；支持 UTF-8 / ANSI SSID 解码、`WlanScan` 主动扫描、每 BSSID 精确 RSSI 与 IE 解析（`20 / 40 / 80 / 160 / 320 MHz` 频宽），并在 Windows 11 24H2+ 缺少定位权限时提供一键跳转系统定位设置。
  - **macOS**：接入原生 `CoreWLAN` + `CoreLocation`，毫秒级读取当前与周边热点的信道、频宽、频段、RSSI、底噪、PHY 与加密方式；未授予定位权限时如实提示并提供权限申请与系统设置入口（`Info.plist` 已补充定位用途说明）。
  - **Android**：接入原生 `WifiManager`（含 API 31+ `ConnectivityManager` 与 API 33+ `WifiSsid` UTF-8 字节解码），支持运行时定位权限申请、`startScan()` 主动扫描（前台限流时自动回退系统缓存并提示）与定位开关跳转。
  - **iOS**：受苹果系统沙盒限制，普通/无签名应用无周边 Wi-Fi 扫描与信道公开 API，页面给出清晰如实提示。
  - **信道频谱图与推荐信道**：支持 2.4 / 5 / 6 GHz 频段过滤、按信号/信道/名称排序、OUI 厂商识别、TSV 复制导出，以及实时 `CustomPainter` 信道频谱分布图、主信道占用统计与最优非重叠信道推荐（2.4G 的 `1/6/11`、5G 非 DFS 信道、6G PSC 信道，自动排除当前连接热点自身）。
- **DNS 多源解析代理支持**：默认改为 **跟随系统代理**（自动读取 Windows 注册表 / macOS `scutil --proxy` / Linux 环境变量，修复此前 Dart `HttpClient` 忽略系统代理导致 Cloudflare / Google DoH 超时的问题），并支持切换 **直连 / HTTP 代理 / SOCKS5 代理**、可选 **仅海外源走代理** 开关（配置持久化）、6 秒超时、SOCKS5 `chunked` 响应解码、出口标签与更具体的错误提示。
- **路由追踪 / MTR 指标列中英文切换**：在路由追踪与 MTR 标题栏新增 `中 / EN` 一键切换胶囊（默认中文 `最近 / 平均 / 最快 / 最慢 / 抖动` 与 `丢包 (发)`，可随时切回 `Last / Avg / Best / Wrst / StDev` 与 `Loss% (Snt)`，偏好本地持久化），同步覆盖桌面表头（含悬停双语提示）、移动端紧凑指标条与复制出的 TSV 表头。

## v2.0.1 — 2026-12-17

### 修复与优化
- **四端原生免 root Traceroute / MTR 重构**：新增统一原生探针通道 `com.cnxin.netpulse/icmp`（Android C JNI `SOCK_DGRAM` + `IP_RECVERR`、iOS / macOS Darwin `SOCK_DGRAM` ICMP、Windows Win32 `IcmpSendEcho` / `Icmp6SendEcho2`），免 root / 免管理员且不引入额外第三方插件；支持滑动并发窗口探测、到达目标自动截断、连续超时提前终止、真正并发的 MTR 持续刷新、`Last / Avg / Best / Wrst / StDev` 统计与当前引擎徽章；Android / Linux 支持 `ICMP / UDP` 切换，并在受限时自动降级至 `UDP` → 并发 `ping`（Windows / macOS 亦保留修复编码后的 `tracert` / `traceroute` 兜底，兼容中文 Windows `毫秒` 输出）。
- **解锁 iOS 原生 ICMP Ping**：通过 Darwin 非特权 ICMP 通道，iOS 端 Ping 与路由追踪均无需再强切 TCPing。
- **移动端一体化底部导航栏**：替换默认仅图标高亮的 `NavigationBar`，改为图标与文字共享同一圆角胶囊热区、水波纹与选中态填充，并适配底部安全区；进入「设置」页时底栏不高亮任何项。
- **移动端返回手感与紧凑顶栏**：新增去重、防环的跨页历史返回栈（支持 `抓包 → 重放 → API 调试 → 抓包` 等路径），接管系统返回键 / 手势（`概览` 根页 2 秒内双击「再按一次返回桌面」）；工具详情页与设置页支持左侧边缘右滑返回，并在顶栏直接展示返回键与标题、隐藏正文中重复的标题与返回按钮。

## v2.0.0 — 2026-12-17

### 新增功能
- **工具箱 UI 重构**：支持 **宫格 / 列表 / 卡片** 三种视图切换（移动端默认 4 列紧凑宫格，桌面端默认 4 列紧凑卡片），两端偏好独立持久化；重排为 5 大模块 23 个工具。
- **编码与加密 10 合一工作台（纯离线）**：整合 **哈希 / HMAC**（MD5、SHA-1/224/256/384/512）、**AES 加解密**（AES-256-GCM / AES-128-GCM / AES-256-CBC，支持随机安全 IV）、**时间戳转换**（10 位秒 / 13 位毫秒 / 日期与相对时间）、**UUID v4 / 随机密码生成**、**Base64 / Base64URL**、**URL 编解码与 Query 拆解**、**Unicode 万国码**、**HTML 实体转义**、**进制转换**（2/8/10/16/36/62 任意大整数）与 **JWT / Punycode**；支持 `⌘K / Ctrl+K` 搜索关键词直达对应子页签。
- **API 调试台**（参考 [Hoppscotch](https://github.com/hoppscotch/hoppscotch)）：支持左右/上下双栏布局切换、可折叠集合与历史记录（本地持久化）、`{{变量名}}` 环境变量、Params / Body（含 JSON 格式化）/ Headers / Auth（Bearer / API Key / Basic）、cURL 一键导出，以及从抓包记录一键「重放 ↗」。
- **抓包与流量分析（零 root / 零证书一期）**：
  - **本地 HTTP 代理抓包**：默认仅监听 `127.0.0.1:8888`（可选开启局域网接入 `0.0.0.0` 供同网手机 Wi-Fi 代理调试），完整记录明文 HTTP 请求/响应并支持导出 HAR 1.2；HTTPS 透传 `CONNECT` 隧道并统计域名、耗时与上下行字节。
  - **HAR 流量分析**：支持导入 Chrome DevTools / Charles / Reqable 导出的 `.har` 文件或粘贴 JSON（也可直接分析当前代理记录），统计总请求数、总流量、平均耗时、状态码分布与按域名流量占比。
  - **活跃连接**：桌面端（macOS / Windows / Linux）通过 `lsof` / `netstat` 查看当前活跃 TCP/UDP 连接与进程；移动端优雅降级。
- **正则表达式测试器**：实时三色高亮匹配、`g / i / m / s` 标志切换、捕获组明细、替换预览（支持 `$1` / `$2` / `$&`）与 8 个常用网络/开发模板。
- **安全与体验**：配置导出升级为 `version: 2`，默认脱敏 API 集合中的鉴权字段与环境变量（仅勾选包含密钥时导出）；修复按钮与等宽输入框的中文字体回退；补充全平台应用图标与 iOS 无签名 IPA 构建产物。

## v1.0 历史批次（Batch 1 – Batch 3）

- **Batch 1 — 核心全能闭环**：概览与 IPv6 四步分级诊断、一键体检、局域网扫描（ARP/NDP + 离线 OUI）、Ping / TCPing 实时探测、路由表与命中查询、监听端口、掩码计算、ICP / DNS / SSL / WHOIS / HTTP / IP 归属地。
- **Batch 2 — 专业进阶**：Traceroute / MTR 实时路由追踪、多目标对比、批量拨测分组与 CSV 导出、路由 Diff、ARP / NDP 缓存、Hosts 与系统代理只读查看、实时流量曲线、端口扫描、代理测试、mDNS / SSDP、带宽与 MTU。
- **Batch 3 — 进阶扩展**：站点 / AI 连通性测试、无广告公网测速与局域网 TCP 双端互测、Socket 调试、定时掉线监控、初版编解码、桌面端 Wi-Fi 信号、ARP 异常检测、配置导入导出、CI 自动发布与全平台新图标。

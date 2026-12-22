<p align="center">
  <img src="assets/icon/netpulse_icon.png" width="84" height="84" alt="NetPulse Logo" />
</p>

<h1 align="center">NetPulse v2.11.2</h1>

<p align="center">
  跨平台现代网络诊断、开发与网工运维工具箱，基于 <strong>Flutter</strong> 构建（<strong>MIT 开源许可</strong>）。<br />
  面向 <strong>Android · Windows · iOS · macOS</strong>，同步支持 <strong>浅色极简</strong> 与 <strong>深色监控</strong> 双主题，内置 <strong>6 大模块 · 38 个实用工具</strong>。<br />
  轻量在线 Web 版 v1.4.0（纯静态零后端 · 20 工具）：<a href="https://cnxin.github.io/netpulse-web/">cnxin.github.io/netpulse-web</a>
</p>

## 下载与安装（免登录 · 支持应用内校验自更新）

前往 **[最新正式版 (Releases/latest)](https://github.com/cnxin/netpulse/releases/latest)** 下载对应平台安装包，或直接在应用内 **设置 → 应用更新** 一键检测、校验 SHA-256 并升级（`v2.8.0+` 支持）。也可以浏览 **[全部历史版本](https://github.com/cnxin/netpulse/releases)**（每次 `pubspec.yaml` 版本号升级并推送到 `main` 且 CI 全部通过后，会自动打 `v*` 标签、生成 GitHub Artifact Attestation 构建溯源证明并创建独立正式版 Release，旧版本与历史包永久保留）。

| 平台 | 文件名格式 | 获取入口 | 说明 |
| :--- | :--- | :--- | :--- |
| **Android** | `NetPulse-v*-android.apk` | [下载最新版](https://github.com/cnxin/netpulse/releases/latest) | 使用固定 RSA-4096 正式签名；`v2.5.0+` 可直接覆盖升级并支持应用内校验安装（`≤ v2.4.1` 升级需先卸载旧包） |
| **Windows (x64)** | `NetPulse-v*-windows-x64.zip` | [下载最新版](https://github.com/cnxin/netpulse/releases/latest) | 绿色免安装包，解压后运行 `NetPulse/netpulse.exe`；支持应用内 SHA-256 校验后自动替换重启 |
| **macOS (Apple Silicon)** | `NetPulse-v*-macos-arm64.zip` | [下载最新版](https://github.com/cnxin/netpulse/releases/latest) | 已启用 **Hardened Runtime** 并移除 `get-task-allow`；因无付费 Apple Developer ID 证书故为 Ad-hoc 签名（无公证）。安全起见建议先用下方命令校验源码溯源，或直接从源码自行构建 |
| **iOS (无签名)** | `NetPulse-v*-ios-unsigned.ipa` | [下载最新版](https://github.com/cnxin/netpulse/releases/latest) | 需使用个人 Apple ID 通过 Sideloadly / AltStore / SideStore / Xcode 签名安装 |

> **二进制溯源校验（推荐）**：每个正式版资产均附带 `SHA256SUMS.txt` 与 GitHub 构建溯源证明，可通过 GitHub CLI 验证二进制确由本仓库公开源码在 GitHub Actions 编译：`gh attestation verify NetPulse-v2.11.2-macos-arm64.zip --repo cnxin/netpulse`。
>
> 完整产品设计、四端平台权限矩阵与分批路线图见 [docs/design-plan.md](docs/design-plan.md)。Linux 服务器无界面打流伴侣脚本见 [tools/netpulse-bench.py](tools/netpulse-bench.py)（Python 3.8+）与 [tools/netpulse-bench.mjs](tools/netpulse-bench.mjs)（Node.js 18+）。

## 界面预览

> 以下截图均由 NetPulse `v2.8.0` Flutter 实际界面渲染（IP、设备资产、配置与接口响应均为脱敏演示样例数据）。

### 桌面端

| 工具箱全览 · 6 大模块 38 个工具（浅色） | 全协议终端工作台 · SSH / Telnet / 串口 / 本地 Shell（深色） |
| :---: | :---: |
| <img src="docs/screenshots/desktop_toolbox_light.png" alt="桌面端工具箱全览浅色模式" width="100%" /> | <img src="docs/screenshots/desktop_terminal_dark.png" alt="全协议终端工作台深色模式" width="100%" /> |

| 专业配置对比 Diff · 并排词级高亮与 Minimap（深色） | 配置安全体检 Lint · 17 项离线基线与脱敏整改（浅色） |
| :---: | :---: |
| <img src="docs/screenshots/desktop_config_diff_dark.png" alt="配置对比 Diff 深色模式" width="100%" /> | <img src="docs/screenshots/desktop_config_lint_light.png" alt="配置安全体检 Lint 浅色模式" width="100%" /> |

| 多厂商 CLI 速查 · 10 大厂商 156 条命令（浅色） | 编码与加密 · 11 合一与 CyberChef 风格配方管道（深色） |
| :---: | :---: |
| <img src="docs/screenshots/desktop_vendor_cli_light.png" alt="多厂商 CLI 速查浅色模式" width="100%" /> | <img src="docs/screenshots/desktop_codec_recipe_dark.png" alt="编码与加密配方管道深色模式" width="100%" /> |

| 设备资产台账 · 零明文凭据与一键联动（浅色） | API 调试台 · 双栏请求/响应与环境变量（深色） |
| :---: | :---: |
| <img src="docs/screenshots/desktop_assets_light.png" alt="设备资产台账浅色模式" width="100%" /> | <img src="docs/screenshots/desktop_api_dark.png" alt="API 调试台深色模式" width="100%" /> |

| 安全设置与应用内自更新 · SHA-256 校验与加密凭据库（浅色） | 配置快照库 · AES-256-GCM 加密与自动脱敏归档（深色） |
| :---: | :---: |
| <img src="docs/screenshots/desktop_settings_light.png" alt="安全设置与应用内自更新浅色模式" width="100%" /> | <img src="docs/screenshots/desktop_snapshots_dark.png" alt="配置快照库深色模式" width="100%" /> |

### 移动端（支持宫格 / 列表 / 卡片一键切换与一体化底栏）

| 4 列紧凑宫格 · 浅色（默认） | 紧凑分组列表 · 深色 |
| :---: | :---: |
| <img src="docs/screenshots/mobile_toolbox_grid.png" alt="移动端工具箱宫格视图浅色" width="290" /> | <img src="docs/screenshots/mobile_toolbox_list.png" alt="移动端工具箱列表视图深色" width="290" /> |

## 核心特性与设计风格

- **极简浅色 + 专业深色**：融合清爽留白与高对比胶囊操作，同时提供适合长时间运维值守与监控的深海青绿深色主题。
- **工具箱三视图切换**：手机端默认 **4 列紧凑宫格**、桌面端默认 **4 列紧凑卡片**，右上角可随时切换 **宫格 / 列表 / 卡片** 并分别记住偏好。
- **5 主入口 + 智能命令面板**：`概览` · `局域网` · `诊断` · `本机与路由` · `工具箱`，配合 `Ctrl / ⌘ + K` 智能意图命令面板（输入域名、IP、CIDR、MAC、时间戳或 `md5` / `aes` / `配方` / `lint` / `ssh` / `正则` 等关键词直达）与一键隐私脱敏。
- **跨平台优雅降级**：默认免 root / 免管理员运行；在 Windows / macOS 上提供完整底层网络、串口与本地 Shell 能力，在 Android 11+ 与 iOS 上基于系统合法 API 最大化实现并对受限字段给出清晰提示。

## 工具箱全览（6 大模块 · 38 个工具）

| 模块 | 包含工具 |
| :--- | :--- |
| **连通与测速 (6)** | 站点 / AI 连通性测试（内置 Google/YouTube/Gemini/ChatGPT/Grok 等 12 预设，支持自定义与代理）、**网络测速**（LibreSpeed 风格四宫格、多节点延迟优选与独立历史）、**专业打流**（双端 TCP 多流/UDP/双向/阶梯 NDR、iperf3 图形封装与历史对比）、定时掉线监控、代理连通测试（HTTP/SOCKS5）、HTTP 耗时诊断 |
| **局域网与无线 (4)** | 独立端口扫描、mDNS / SSDP 服务发现、WOL 网络唤醒、Wi-Fi 扫描与分析（当前链路 / 周边扫描 / 2.4·5·6G 信道频谱图与推荐信道） |
| **域名与站长 (5)** | ICP 备案查询（免 Key 一键查）、**DNS 多源并发对比（含 DoH / DoT TCP 853 / DNSSEC AD & RRSIG）**、**SSL / TLS 证书检测（支持批量巡检）**、WHOIS / RDAP、IP 归属地与 ASN |
| **开发与抓包 (5)** | API 调试台、抓包与流量分析（HTTP 代理 + HAR 分析 + 活跃连接）、正则测试器、**Socket 调试助手（TCP / TLS / UDP / WS · 报文模板库 · `127.0.0.1` 规则 Mock 服务端）**、端口与协议速查 |
| **计算与加密 (4)** | **编码与加密（11 合一 · 含 CyberChef 风格 18 算子配方管道）**、子网掩码计算（IPv4/IPv6 CIDR/VLSM/聚合）、IP / MAC 换算（含离线 OUI）、带宽与 MTU 计算 |
| **网工运维 (14)** | **配置安全体检 Lint（20 项离线基线 · 含国产防火墙）**、**设备资产台账（零明文凭据/一键联动）**、**配置快照库（gzip 压缩/SHA-256 去重/Diff & HTML）**、**全协议终端（SSH/Telnet/串口/桌面本地 Shell/Xmodem & Ymodem）**、临时 TFTP / HTTP 服务、**SNMP v1/v2c/v3 (USM) 监控**、Syslog 日志接收器、IP 资产矩阵与 Diff、TWAMP-Light 探测、路径 MTU / 巨帧探测、专业配置对比 Diff、10 厂商 156 条 CLI 速查、Cron 与配置转换、光功率与链路预算 |

## 版本更新记录

> 完整更新日志与 Release 自动提取说明见 [CHANGELOG.md](CHANGELOG.md)；各历史版本安装包与 `SHA256SUMS.txt` 请前往 [Releases 页面](https://github.com/cnxin/netpulse/releases)。

### v2.11.0 — SNMPv3 USM、全局后台掉线监控、凭据库异步改密与全量备份 v3（当前版本 ✅）
- **纯 Dart SNMPv3 USM**：支持 RFC 3414/3826/7860 引擎发现、MD5/SHA-1/SHA-256 认证与 AES-128-CFB 加密，口令仅存会话内存。
- **全局后台掉线监控与 Webhook 告警**：切换页面持续运行、顶栏实时状态胶囊、告警日志持久化与 CSV 导出、桌面系统通知及飞书/钉钉/企微/通用 Webhook 推送。
- **凭据库异步 KDF / 自动锁库 / 无损改密**：100k PBKDF2 迁至后台 Isolate、可配置空闲自动锁库，并支持无损重加密全部 AES 配置快照。
- **API 调试台 / 局域网 mDNS / 国产防火墙 Lint / 全量备份 v3**：API 支持 cURL 导入、Multipart 文件上传、系统代理与自签 TLS 选项；局域网扫描合并 mDNS/SSDP；配置体检扩充至 20 项覆盖华为 USG / 华三 SecPath / 山石 / 深信服（同步至 Web `v1.4.0`）；设置页支持 v3 全量工作区迁移，同时优化根节点重建、主页面懒加载并模块化拆分终端工作台。

### v2.10.1 — 修复检查更新解压异常、全局按钮对齐与站点连通系统代理
- **修复「无法连接 GitHub 检查更新：FormatException」**：改用 RFC 1952 gzip 魔数与 RFC 1950 zlib 头精确识别压缩态，彻底避免 `HttpClient(autoUncompress: true)` 二次解压明文 JSON 报错。
- **全局按钮与下拉框尺寸对齐**：排查并统一全仓 14 个页面、19 处同排控件高度与视觉重心。
- **站点 / AI 连通性测试默认启用「系统代理」**：自动读取 Windows 注册表 / macOS `scutil` 系统代理，与「直连 / TUN」明确区分并内置四种网络模式说明卡片。

### v2.10.0 — Wi-Fi 扫描与分析重构：物理 AP 聚合、漫游对比与射频体检
- **物理 AP 自动聚合 & 三视角切换**：按 OUI / 射频段智能聚合多 VAP 与同机双频热点，支持「物理 AP / SSID 漫游 / 原始」切换并对比同名 SSID 信号落差（`ΔdB`）与协议代差。
- **独立射频健康体检子页 & 企业 AC 排障命令**：自动检测同频重叠、混布与非标准信道并支持脱敏导出 Markdown 报告；补充 H3C / 锐捷 / Aruba / 中兴 / 烽火等企业级 OUI 并生成对应 AC 核查命令。

### v2.9.5 — 工具箱角标极简升级：点击即消小圆点
- **移除全部常驻「新 / 升 / 升级」文字胶囊**：清理 22 个历史工具角标，改为按版本号驱动的轻量 **右上角提示小圆点**；当前仅在近期重点升级的 2 个工具（「配置对比 Diff」「全协议终端」）显示，点击进入后立即永久消失并本地持久化记录。

### v2.9.4 — 修复内置更新 SLSA 溯源解析异常与更新卡片布局优化
- **修复内置更新「构建来源证明解析异常」**：分离元数据客户端（`autoUncompress: true`）与 6 线程分片下载客户端（`autoUncompress: false` + `Accept-Encoding: identity`），并增加有界 `gzip` / `deflate` 防御性解压，彻底解决 GitHub Attestation API 返回 gzip 压缩 JSON 时误报解析异常并拦截安装的问题。
- **优化设置页更新卡片 UI**：重构「检查更新」按钮为全宽右对齐（与下方开关齐平、移动端自适应换行），并将更新说明由原始 Markdown 文本升级为清晰的富文本排版。

### v2.9.3 — 全仓中文编码统一治理与防乱码升级
- **配置对比与全仓本地文件自动识别编码**：新增 `TextEncodingUtils`，自动识别 **UTF-8 / UTF-8 BOM / UTF-16 LE & BE / GBK & GB18030 / Latin-1**；「配置对比 Diff」打开 GBK/UTF-16 交换机配置零乱码，并支持标题栏一键切换编码重解与自动去首行 BOM；同步覆盖配置安全体检、快照导入、HAR 导入、私钥导入、Windows `hosts` 与 SFTP 在线编辑（按原编码安全回写）。
- **网元协议与 HTTP/CLI 全链路防乱码**：修复国产交换机 SNMP 中文端口描述（`ifAlias`）退化为十六进制、Syslog/Socket/SSH 批量抓取 GBK 乱码、API/抓包响应忽略 `charset=gbk`、Dart `http.Response.body` 默认 Latin-1 陷阱，以及 Windows `tracert`/`ping`/`Find-NetRoute`/`netsh` 子进程 CP936 编码问题。

### v2.9.2 — 更新 6 线程提速、全局 Apple 弹性按键动效与终端底栏修复
- **全局按键交互与微动效升级**：参考 `uinotes.com` 与 Apple HIG 规范，新增统一 `NpInteractive` 交互原语，全端主/次按钮、筛选胶囊、工具卡片、侧栏导航与顶栏图标全面支持 **悬停着色微浮 + 弹性按压缩放**（遵循系统「减弱动态效果」）；升级 `NpSegmented` 为 **Apple 平滑滑动滑块**；终端快捷按钮点击填入命令行增加绿色 `✓ 已填入` 瞬时微闪回馈。
- **内置更新下载提速**：更新器正式接入 Windows 注册表 / macOS `scutil` 真实系统代理；启用 **6 线程 HTTP `Range` 并发分片下载**（带单片重试与自动降级），合并后继续强制核验官方 `SHA256SUMS.txt` 与 SLSA 构建溯源；120 ms 节流刷新并实时显示下载速率、剩余时间与实际代理路径；设置页内置更新代理切换与可选 HTTPS 镜像前缀（仅加速安装包拉取）。
- **终端底栏显示修复**：修复「命令行 & 快捷 | SFTP 文件」切换胶囊在 Windows 下被垂直压扁裁切的问题，并将底栏默认高度由 `162px` 优化至 `204px` 使快捷按钮完整显示。

### v2.9.1 — 全协议终端粘贴防误回车修复
- **单行自动去尾随回车**：从 Excel / 记事本 / 网页 / 终端复制带 `\r\n` 或 `\n` 的单行文本粘贴到终端时自动剥离末尾换行，停留在提示符等待人工核对回车；纯空白换行剪贴板直接拦截。
- **多行粘贴防最后一行误执行 & 防双回车**：多行粘贴确认框默认勾选「去除末尾回车」，并将 `\r\n` 统一转为当前会话协议行尾（避免交换机把 Windows `CRLF` 当成双回车）。
- **复制与系统剪贴板全路径净化**：清理终端选区复制的行尾空白与误扫换行；将 `Win+V` 与输入法剪贴板粘贴同样接入安全粘贴防线。

### v2.9.0 — 全协议终端体验大升级：视野扩展、Telnet 乱码根治、命令行编辑区与右键复制粘贴
- **终端空间释放与自由缩放**：新增外层主导航栏折叠开关、`F11` 专注全屏模式、连接成功后自动收起连接栏、单行合并顶栏与精简工具栏；左侧会话栏与底部停靠区支持拖拽调宽/调高；支持 `A±` / `Ctrl+滚轮` / `Ctrl+±/0` 实时缩放字号（`10–24px`）与 `列×行` 网格显示。
- **类 SecureCRT 底部命令行编辑区**：支持单行/多行脚本编辑、`↑/↓` 历史回溯、当前/全部标签发送与安全慢发；点击快捷按钮**默认先填入命令行**便于改参核对（可选开启「快捷直发」，高危命令始终先填入）。
- **Telnet 登录乱码彻底修复**：重写 RFC 1143 Q-Method 协商状态机（防乒乓与重复回显、剥离 `CR NUL` / `NUL`、`TTYPE` 逐级回退与预缓冲），并将默认字符集升级为 **自动 (UTF-8/GBK)**（跨分片自动识别与游离高字节清洗，消除 `` 乱码）。
- **桌面端右键与智能复制粘贴**：默认右键弹出完整上下文菜单，支持一键切换「网工极速模式」（选中自动复制 / 右键直接粘贴 / `Shift+右键` 开菜单）；补齐智能 `Ctrl+C`、`Ctrl/Shift+Insert` 与多行粘贴安全预览确认（支持一键放入命令行、慢粘贴或直粘）。

### v2.8.1 — 安全复审专项维护更新
- **P1 关键修复**：ICP 凭据与服务地址严格绑定并支持锁库期变更持久化失效（杜绝解锁复活旧凭据）；消除配置快照保存期间并发锁库的“假加密”竞态（加密条件失效即中止保存，绝不降级明文）。
- **P2 凭据、快照与隐私加固**：凭据库重置新增破坏性二次确认、加密快照数量统计、脱敏备份与关联清理；冷启动严格等待偏好加载完成后再决定是否检查更新或触发公网探针；补齐 JSON 数组/对象、IPv6/ICP 内联 URL 与 HAR 头/正文 IP 深度脱敏；防止解锁覆盖锁库期间修改的 API 请求与删除的环境变量；新增 `≤ v2.7.0` 旧版未加密快照检测与一键 AES 加密/批量脱敏迁移。
- **P2/P3 自更新与供应链统一**：应用内自更新新增安装前二次 SHA-256 复验、GitHub SLSA 构建来源证明核验（伪造硬阻断 + 限流/断网警示确认）及 macOS/Windows 新版启动存活检测与失败自动回滚；备用发布工作流 `publish-run.yml` 同步锁定 40 位 Commit SHA 并接入构建溯源证明。

### v2.8.0 — 全面安全加固、应用内校验自更新与供应链治理
- **应用内安全自更新（新）**：设置页支持一键检测官方 GitHub Releases（HTTPS 域名白名单 + 强制 `SHA256SUMS.txt` 校验 + ZIP 路径穿越检查），Android 直接调起系统覆盖安装，Windows / macOS 支持校验后一键替换重启，iOS 提供自签指引。
- **凭据与导出安全修复**：API 集合/历史与环境变量绝不明文写入 `SharedPreferences`（敏感项仅存当前会话内存或加密凭据库），新增清空历史；Android 禁用系统云备份（`allowBackup="false"` + `dataExtractionRules`）；配置导出深度脱敏 URL/Query/自定义 Header/JSON & Form Body；导入变更 `icpApiUrl` 时自动清空旧 ICP 凭据并弹窗确认。
- **快照、文件服务、隐私脱敏与体检修复**：配置快照在凭据库解锁时 AES-256-GCM 完整加密、未解锁时自动脱敏保存；临时 HTTP/TFTP 文件服务默认收敛为 `127.0.0.1` 并预警高敏感目录；HAR 导出默认脱敏、路由追踪与各模块 CSV 统一接入 `privacyMode`；修复配置体检 `SEC-002` Cisco 明文与 Type 7 口令漏报（同步至 Web `v1.3.1`）。
- **macOS 与供应链治理**：macOS 正式版启用 **Hardened Runtime** 并移除 `get-task-allow`（CI 强制门禁校验），Release 资产接入 `attest-build-provenance` 构建溯源证明，双仓补齐 **MIT License** 并将全部第三方 GitHub Actions 锁定为 40 位 Commit SHA。

### v2.7.0 — 离线配置体检、编解码配方管道、Socket Mock 与串口 X/Ymodem
- **离线配置安全体检 Lint（新）**：17 项纯离线规则扫描华为/华三/思科/锐捷/Juniper 配置（默认 SNMP、弱口令、Telnet/HTTP、VTY ACL/超时、同 VRF 重复 IPv4、MTU 不一致等），支持快照直连、0–100 评分与默认脱敏的 Markdown / HTML 报告。
- **编解码配方管道（升级 · 11 合一）**：CyberChef 风格 18 算子串联流水线（含 4 MB 防解压炸弹 Gzip）、逐步错误定位、5 套预设与自定义配方持久化。
- **Socket 调试升级**：新增 TLS（默认校验证书）、可保存/导入导出的报文模板库，以及默认仅绑 `127.0.0.1` 的 TCP/UDP 规则自动应答 Mock 服务端。
- **串口 Xmodem / Ymodem**：纯 Dart 串口文件发送（Checksum / CRC-16 / 1K / Ymodem-Batch），传输期间自动暂停终端回显。
- **Web 同步**：同步「配置安全体检 Lint」与「编解码配方管道」至 [NetPulse Web](https://cnxin.github.io/netpulse-web/) `v1.3.0`。
- **Android 覆盖升级**：延续 `v2.5.0` 固定 RSA-4096 签名（`versionCode` `12 → 13`），`v2.5.0+` 用户可直接覆盖安装。

### v2.6.0 — 设备资产台账、配置快照库、终端打磨与 MTR / DoT 升级
- **统一设备资产台账（新）**：登记交换机、路由器、防火墙与服务器（零明文凭据），支持从终端会话与 WOL 一键同步、无凭据 JSON 导入导出，以及一键联动 `SSH / Telnet / SFTP / Ping / MTR / SNMP / 打流 / 快照 / WOL / mstsc`。
- **本地配置快照库（新）**：`gzip + base64` 本地压缩存储（单份 ≤ 512 KB、每设备 ≤ 10 份、全局 ≤ 60 份，SHA-256 自动去重），支持 SSH 远程拉取与终端缓冲保存，任选 2 份一键送入配置 Diff 或导出离线 HTML 报告。
- **终端体验打磨**：持久化高亮规则编辑器、实时行时间戳（自动跳过全屏 TUI）、内存命令历史（自动跳过密码提示）、断线重试、`Alt+1..9` / `Cmd+1..9` 切标签、SFTP 多选批量上传与桌面端轻量本地 Shell（macOS/Linux `/usr/bin/script` PTY；Windows stdio 管道模式）。
- **MTR 与 DNS DoT 升级**：MTR 新增每跳迷你延迟火花线、ECMP `+N` 多路径徽章与 `P50 / P95 / P99` 统计；DNS 多源对比新增可选纯 Dart DoT（TCP 853 直连）并展示 `DNSSEC AD`、`RRSIG` 与响应字节数。
- **Android 覆盖升级**：延续 `v2.5.0` 固定 RSA-4096 签名（`versionCode` `11 → 12`），`v2.5.0+` 用户可直接覆盖安装。

### v2.5.0 — 拆分测速与打流、10 厂商 156 条 CLI、专业配置 Diff 与 Android 固定签名

- **Android 持久化正式签名**：接入固定 RSA-4096 Release Keystore（SHA-256：`AA:7D:F0:FD:55:3E:75:33:F0:9F:BD:78:A3:33:AD:96:1D:9A:4A:74:81:A7:13:3B:E8:70:88:A9:52:8F:62:48`）。从 `≤ v2.4.1` 升级至 `v2.5.0` 需最后一次卸载重装，之后所有版本均可直接覆盖安装并保留数据。
- **拆分「网络测速」与「专业打流」**：公网 HTTP 测速独立为「网络测速」（四宫格卡片 + 节点延迟优选 + 独立历史），双端打流 / iperf3 / NDR 独立为「专业打流」。
- **10 厂商 156 条 CLI 命令库**：新增 **华为 USG、华三 SecPath、山石 StoneOS、深信服 AF**，支持安全分级筛选、15 个占位符实时填槽、收藏置顶、自定义 JSON 导入导出与一键加入终端快捷按钮（高危不自动回车）。
- **专业配置对比 Diff**：支持打开本地文件、并排/统一视图、行内词级高亮、缩进块父级标题保留、动态头/密文/正则去噪、移除 1,000 行截断（块对齐大文件 LCS）、变更块目录与 Minimap、启发式回滚草案，以及 `.diff` / Markdown / 离线 HTML 审计报告导出。

### v2.4.1 — 终端输入与视口裁剪修复
- 修复 Windows / macOS 下终端只能按回车、无法输入普通字符与中文 IME 的问题（为 `TextInputConfiguration` 补齐 Flutter 3.x 多视图要求的 `viewId` 与光标坐标同步，新增 `NpTerminalInput` 输入桥接）。
- 修复终端滚动时顶部文字越界绘入留白并被半行裁切的问题（补充 `ClipRect`、按单行行高整行对齐视口高度、统一 `#0B1120` 背景与平台等宽/中文回退字体）。

### v2.4.0 — 终端进阶联动与机房现场工具
- **全协议终端进阶（升级）**：新增 SFTP `≤ 2 MB` 轻量在线文本编辑器（自动拦截二进制、查找、`Ctrl/⌘+S`、保存前 Diff 预览与 `.bak` 备份）、**ProxyJump 1–2 跳内存跳板机**、**SSH `-L / -R` 端口转发**（`-L` 默认仅绑 `127.0.0.1`）、桌面端 **左右 / 上下双屏**、底部**命令广播栏**（红框 + 二次确认）、**多机 SSH `exec` 批量只读巡检**（支持 CSV/汇总复制）、**SSH 一键远端拉起打流**（下发内置 `tools/netpulse-bench.py` 或 `iperf3 -s -1`，30 分钟自动清理并预填打流中心）、终端/SFTP 一键送入「配置 Diff」，以及 Windows 一键唤起系统 `mstsc.exe`。
- **临时 TFTP / HTTP 文件服务（新）**：纯 Dart 零依赖（HTTP 目录浏览/流式下载 + RFC 1350/2347/2348 TFTP `blksize`/`tsize`），严格防路径穿越与符号链接逃逸，上传默认关闭，切页保持运行并内置 **30 分钟自动关闭倒计时**，附 Cisco / 华为 / 华三 / Linux 拷贝命令速用与传输日志。

### v2.3.0 — 全协议终端工作台一期
- **全协议终端工作台（SSH / Telnet / Serial Console）**：内置 `xterm 4.0.0` 多标签终端，桌面端支持可折叠三栏（会话/Linux 监控 | 终端 | 快捷按钮/SFTP），移动端提供 5 页签与单行虚拟快捷键条（`ESC / TAB / CTRL / ALT / ^C / 方向键` 等）。
- **SSH2 与本地加密凭据库**：支持密码 / keyboard-interactive / OpenSSH PEM 私钥与 **TOFU SHA-256** 主机指纹校验（变更时红框告警）；凭据默认仅存内存不落盘，可选主密码启用本地 **PBKDF2-100k + AES-256-GCM** 加密凭据库，导出会话 JSON 严格剔除所有密钥。
- **Telnet 与 Serial 串口**：纯 Dart RFC 854 Telnet（`ECHO/SGA/TTYPE/NAWS/BINARY/BRK/NOP` + 明文警示条）；macOS/Windows 通过内置原生通道支持 POSIX `termios` / Win32 异步串口（含 `9600/115200` 预设、自定义波特率、流控、DTR/RTS、BREAK 与 Hex 显示），Android 支持 USB-OTG（CP210x/CH340/FTDI/PL2303/CDC-ACM），iOS 因系统沙盒（仅限 MFi）如实提示不可用。
- **类 FinalShell & SecureCRT 效率能力**：SSH 单次探测 Linux CPU/内存/磁盘/网卡速率/Top 进程/Docker（非 Linux 交换机自动静默停用）；流式 SFTP 浏览、新建目录、重命名、`chmod`、删除与带进度/取消的上传下载；ANSI 安全且跳过全屏备选缓冲的 6 组网工关键字高亮、`UTF-8 / GBK / Latin-1` 流式编解码、缓冲搜索、19 个多厂商快捷按钮（支持 `\r`/`\p` 与自定义）、安全慢粘贴与会话日志录制。

### v2.2.0 — 设备巡检与监控套件
- **SNMP v1 / v2c 实时监控**：纯 Dart UDP ASN.1/BER 编解码（零依赖），采集 `system` 与 IF-MIB / 64 位 `ifXTable` 接口表，持续轮询计算实时 `Rx/Tx Mbps`（支持 64/32 位计数器回绕）与错包/丢包增量，支持自定义 OID `GET / WALK` 与 15 条常见厂商预设（团体字仅限当前会话、不落盘）。
- **Syslog 轻量接收器**：UDP / TCP（含 RFC 6587 长度帧）本地监听（默认 `5140`），RFC 5424 / 3164 与 Cisco/Huawei 解析，分级/Facility/来源/正则过滤、环形缓冲与 CSV/TXT 导出。
- **IP 资产矩阵与快照 Diff**：支持 CIDR / IP 段 / CSV 导入并发探测 ICMP 与 TCP 管理端口，**16×16 热力矩阵** 分色展示，支持保存最多 15 份快照并对比新增/掉线/端口变动。
- **SSL / TLS 证书批量巡检（升级）**：新增多站点批量巡检页签（支持 `@回源IP` 与清单持久化），`<7 天` / 不可信标红、`<30 天` 标黄，支持 CSV 与 Markdown 报告导出。
- **TWAMP-Light 双向探测**：RFC 5357 简化无认证 UDP 双向 RTT / 抖动 / 丢包探测（扣除反射处理耗时），内置可选反射端。

### v2.1.0 — 专业双端打流、iperf3 封装与网工运维模块
- **专业打流与测速（升级）**：新增 **双端打流 / iperf3 / 公网测速 / 历史对比** 四页签；内置零依赖 NetPulse Protocol v2（TCP 1–16 并发流、UDP 限速与丢包/乱序/RFC 3550 抖动、双向同时、DSCP/TOS、双栈、可选 6 位配对码、类 RFC 2544 阶梯 NDR 扫描），配套 [tools/netpulse-bench.py](tools/netpulse-bench.py) 与 [tools/netpulse-bench.mjs](tools/netpulse-bench.mjs) 零依赖服务器伴侣脚本；桌面端支持标准 `iperf3` 客户端/服务端图形封装与等价命令预览；支持历史 20 条记录对比与 CSV / Markdown 报告导出。
- **新增「网工运维」模块（5 个工具）**：路径 MTU / 巨帧探测（PMTUD）、配置对比 Diff（LCS）、六厂商 CLI 速查（Cisco / 华为 / 华三 / 锐捷 / Juniper / Linux）、Cron 解析与 JSON/YAML/TOML 互转、光功率 dBm/mW 与链路预算（含 12 款光模块参考表）。其中 4 个纯离线工具已同步至独立轻量 Web 版 [NetPulse Web](https://cnxin.github.io/netpulse-web/)。

### v2.0.3 — 路由追踪准确度提升与 macOS / iOS 串包修复
- **单次追踪 3 轮取样 + 错峰发包**：对齐系统 `tracert`，单次追踪默认每跳发送 3 轮（显示 `第 1/3 轮` 等进度），并加入 25 ms 轻量错峰间隔与归属地查询延后，消除单包偶发尖刺误导并降低 ICMP 突发限速。
- **连续超时阈值提升（6 → 10）与到达状态提示**：避免跨 6–9 个连续静默骨干跳时提前截断；明确展示「已到达目标 / 未到达 · 提前截断 / 未到达目标」胶囊、目标行标签与 `!N` / `!H` / `!P` 等不可达标识。
- **四端原生探针细节修复**：修复 macOS / iOS 原生 ICMP 对无关 UDP/截断错误报文的串包漏过滤问题；Windows 端 `IcmpSendEcho` / `Icmp6SendEcho2` 收窄计时区间、标准化不可达状态码，并与 macOS / iOS 同步对齐 32 字节默认载荷。

### v2.0.2 — Wi-Fi 扫描与信道分析、DNS 代理与指标中英文切换
- **Wi-Fi 扫描与分析**：新增统一原生通道 `com.cnxin.netpulse/wifi`（Windows Win32 WLAN API、macOS CoreWLAN、Android WifiManager，iOS 沙盒如实说明），彻底修复中文 Windows 乱码与 Android 空架子问题；升级为 **当前链路 / 周边扫描 / 信道分析** 三页签，提供 2.4 / 5 / 6 GHz 频谱分布图、推荐信道、OUI 厂商识别与定位权限引导。
- **DNS 多源解析代理**：默认自动跟随系统代理（Windows / macOS / Linux），并支持手动切换直连 / HTTP / SOCKS5 代理与「仅海外源走代理」开关，解决 Cloudflare / Google DoH 在已开系统代理环境下仍直连超时的问题。
- **路由追踪指标列中英文切换**：支持一键切换 `最近 / 平均 / 最快 / 最慢 / 抖动` 与 `Last / Avg / Best / Wrst / StDev`（含双语提示、移动端指标条、导出表头与持久化）。

### v2.0.1 — 移动端交互体验与四端原生 Traceroute / MTR 修复
- **四端原生免 root Traceroute / MTR 重构**：新增统一原生探针通道 `com.cnxin.netpulse/icmp`（Android C JNI `SOCK_DGRAM` + `IP_RECVERR`、iOS / macOS Darwin `SOCK_DGRAM` ICMP、Windows Win32 `IcmpSendEcho` / `Icmp6SendEcho2`），免 root / 免管理员且不引入额外第三方插件；支持滑动并发窗口探测、到达目标自动截断、连续超时提前终止、真正并发的 MTR 持续刷新、`Last / Avg / Best / Wrst / StDev` 统计与当前引擎徽章；Android / Linux 支持 `ICMP / UDP` 切换，并在受限时自动降级至 `UDP` → 并发 `ping`（Windows / macOS 亦保留修复编码后的 `tracert` / `traceroute` 兜底，兼容中文 Windows `毫秒` 输出）。
- **解锁 iOS 原生 ICMP Ping**：通过上述 Darwin 非特权 ICMP 通道，iOS 端 Ping 与路由追踪均无需再强切 TCPing。
- **移动端一体化底部导航栏**：替换默认仅图标高亮的 `NavigationBar`，改为图标与文字共享同一圆角胶囊热区、水波纹与选中态填充，并适配底部安全区；进入「设置」页时底栏不高亮任何项。
- **移动端返回手感与紧凑顶栏**：新增去重/防环的跨页历史返回栈（支持 `抓包 → 重放 → API 调试 → 抓包` 等路径），接管系统返回键 / 手势（`概览` 根页 2 秒内双击「再按一次返回桌面」）；工具详情页与设置页支持左侧边缘右滑返回，并在顶栏直接展示返回键与标题、隐藏正文中重复的标题与返回按钮。

### v2.0.0 — 开发者工作台与抓包升级
- **工具箱 UI 重构**：支持 **宫格 / 列表 / 卡片** 三种视图切换（移动端默认 4 列紧凑宫格，桌面端默认 4 列紧凑卡片），两端偏好独立持久化；重排为 5 大模块 23 个工具。
- **编码与加密 10 合一工作台**（纯离线）：整合 **哈希 / HMAC**（MD5、SHA-1/224/256/384/512）、**AES 加解密**（AES-256-GCM / AES-128-GCM / AES-256-CBC，支持随机安全 IV）、**时间戳转换**（10 位秒 / 13 位毫秒 / 日期与相对时间）、**UUID v4 / 随机密码生成**、**Base64 / Base64URL**、**URL 编解码与 Query 拆解**、**Unicode 万国码**、**HTML 实体转义**、**进制转换**（2/8/10/16/36/62 任意大整数）与 **JWT / Punycode**；支持 `⌘K / Ctrl+K` 搜索关键词直达对应子页签。
- **API 调试台**（参考 [Hoppscotch](https://github.com/hoppscotch/hoppscotch)）：支持左右/上下双栏布局切换、可折叠集合与历史记录（本地持久化）、`{{变量名}}` 环境变量、Params / Body（含 JSON 格式化）/ Headers / Auth（Bearer / API Key / Basic）、cURL 一键导出，以及从抓包记录一键「重放 ↗」。
- **抓包与流量分析（零 root / 零证书一期）**：
  - **本地 HTTP 代理抓包**：默认仅监听 `127.0.0.1:8888`（可选开启局域网接入 `0.0.0.0` 供同网手机 Wi-Fi 代理调试），完整记录明文 HTTP 请求/响应并支持导出 HAR 1.2；HTTPS 透传 `CONNECT` 隧道并统计域名、耗时与上下行字节。
  - **HAR 流量分析**：支持导入 Chrome DevTools / Charles / Reqable 导出的 `.har` 文件或粘贴 JSON（也可直接分析当前代理记录），统计总请求数、总流量、平均耗时、状态码分布与按域名流量占比。
  - **活跃连接**：桌面端（macOS / Windows / Linux）通过 `lsof` / `netstat` 查看当前活跃 TCP/UDP 连接与进程；移动端优雅降级。
- **正则表达式测试器**：实时三色高亮匹配、`g / i / m / s` 标志切换、捕获组明细、替换预览（支持 `$1` / `$2` / `$&`）与 8 个常用网络/开发模板。
- **安全与体验**：配置导出升级为 `version: 2`，默认脱敏 API 集合中的鉴权字段与环境变量（仅勾选包含密钥时导出）；修复按钮与等宽输入框的中文字体回退。

<details>
<summary>查看 v1.0 历史批次（Batch 1 – Batch 3）</summary>

- **Batch 1 — 核心全能闭环**：概览与 IPv6 四步分级诊断、一键体检、局域网扫描（ARP/NDP + 离线 OUI）、Ping / TCPing 实时探测、路由表与命中查询、监听端口、掩码计算、ICP/DNS/SSL/WHOIS/HTTP/IP 归属地。
- **Batch 2 — 专业进阶**：Traceroute / MTR 实时路由追踪、多目标对比、批量拨测分组与 CSV 导出、路由 Diff、ARP / NDP 缓存、Hosts 与系统代理只读查看、实时流量曲线、端口扫描、代理测试、mDNS / SSDP、带宽与 MTU。
- **Batch 3 — 进阶扩展**：站点 / AI 连通性测试、无广告公网测速与局域网 TCP 双端互测、Socket 调试、定时掉线监控、初版编解码、桌面端 Wi-Fi 信号、ARP 异常检测、配置导入导出、CI 自动发布与全平台新图标。

</details>

> **后续可选增强**：可选本地自签 CA 解密 HTTPS 明文（需用户手动安装信任）、移动端 VPN 扩展全局抓包、桌面端系统托盘常驻、授权写入 Hosts / 静态路由等暂保留为后续可选方向，以维持当前版本纯 Dart、免 root 与四端 CI 稳定。

## 快速开始

### 1. 环境要求
- Flutter `stable`（本仓库基于 Flutter 3.50+ / Dart 3.14+ 构建）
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
# Android APK（需安装 JDK 21 与 Android SDK）
flutter build apk --release

# Windows 桌面端（在 Windows 上运行）
flutter build windows --release

# macOS 桌面端（需安装完整 Xcode）
flutter build macos --release

# iOS（需完整 Xcode 与开发者签名）
flutter build ios --release --no-codesign
```

## 平台、安全与合规说明

- **本地安全与脱敏边界**：终端密码、API/ICP 密钥与敏感环境变量默认仅保存在当前会话内存，绝不明文写入 `SharedPreferences`（解锁本地加密凭据库后以 PBKDF2-100k + AES-256-GCM 加密存储）；Android 清单已显式关闭系统自动云备份（`allowBackup="false"` 与 `dataExtractionRules`）。设备配置快照在凭据库解锁时全量加密保存，未解锁时自动脱敏口令与团体字。配置导出、HAR 导出、配置对比 Diff、配置安全体检 Lint 与编解码配方管道默认脱敏且纯离线计算。
- **主动联网说明（零隐藏遥测）**：本应用不含广告、统计或用户追踪 SDK，所有外联均对应明确功能（开启「纯离线模式」可禁用全部自动外联）：`4.ipw.cn` / `6.ipw.cn` / `ipify.org`（首页公网 IPv4/IPv6 探测）、`ipwho.is` / `freeipapi.com`（IP 归属地）、`uapis.cn`（ICP 备案）、Cloudflare / 阿里 / 腾讯 / Google（DNS 与测速）、`api.github.com`（可选应用更新检查，可在设置中关闭）。
- **macOS 签名与沙盒说明**：由于直接调用系统 `/sbin/ping`、`/usr/sbin/arp`、`/sbin/route`、`/usr/sbin/netstat`、`/usr/sbin/lsof`，`macos/Runner/Release.entitlements` 关闭了 `app-sandbox`；`v2.8.0+` 正式版已启用 **Hardened Runtime** 并彻底移除 `get-task-allow`（CI 强门禁校验），但因无付费 Apple Developer ID 证书暂无法进行 Apple 官方公证，主力机高安全场景建议先用 `gh attestation verify` 核验源码溯源或本地 `flutter build macos --release` 自行构建。
- **抓包代理与文件服务边界**：HTTP 抓包代理、Socket Mock 与临时 HTTP/TFTP 文件服务默认均仅监听 `127.0.0.1` 本机回环；仅当你在可信局域网显式切换网卡地址时才对外开放，使用完毕后请及时停止（临时文件服务自带 30 分钟自动关闭）。
- **ICP 备案查询说明**：本应用不内置任何绕过工信部官网验证码的逻辑。默认使用 [UApiPro (uapis.cn)](https://uapis.cn/) 正式 OpenAPI 文档提供的免 Key 公开接口实现一键按域名查询，并在页面内提供工信部官网、站长之家、BeianX、爱站备案一键直达链接；也可在「设置 → ICP 备案查询 API（可选）」中覆盖为自己的合法第三方或自建接口（凭据绝不明文落盘，且导入配置变更接口地址时自动清空旧凭据）。

## 开源许可

本项目采用 [MIT License](LICENSE) 开源许可。

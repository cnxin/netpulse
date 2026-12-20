# 更新日志（Changelog）

本文件记录 **NetPulse** 每个正式版本的变更内容；GitHub Actions 在检测到 `pubspec.yaml` 版本号升级（对应 `vX.Y.Z` 标签尚未存在）时，会自动提取此处对应 `## vX.Y.Z` 小节作为 GitHub Release 更新说明，并永久保留该版本的各平台安装包与校验文件。

## v2.8.1 — 2026-12-20

### 安全复审维护更新（覆盖全部 9 项 P1 / P2 / P3 专项整改）
- **P1 关键安全修复**：
  - **ICP 凭据与服务地址严格绑定及锁库失效（P1-1）**：凭据库中的 ICP `API Key / Authorization` 与规范化 `boundUrl` 绑定存储；锁库期间导入或修改 `icpApiUrl` 时持久化失效标记，后续重新解锁或重启加载控制器时先核验绑定地址与失效标记，不一致则立即清除旧凭据而绝不恢复。
  - **消除快照保存并发锁库“假加密”竞态（P1-2）**：新增原子 `tryEncryptBytes` 路径，选定加密保存后若保存期间发生锁库则**直接中止保存并报错**（绝不静默降级为明文落盘）；索引 `encrypted` 标志严格由实际写入密文前缀（`encgz:` / `encraw:`）推导，读取层增加双重校验防线。
- **P2 安全与体验加固**：
  - **凭据库重置二次确认与加密快照保护（P2-1）**：终端页与设置页统一接入破坏性二次确认弹窗，明确统计受影响的加密快照数量并警示重置后同密码亦无法解密；解锁态支持重置前一键复制脱敏快照备份，并默认提供同步清理不可解密快照选项。
  - **冷启动严格等待用户偏好加载（P2-2）**：`AppController` 新增 `whenLoaded` 完成信号，`AppShell` 启动检查更新与 `OverviewPage` 首页公网/IPv6 探针一律在配置加载完成后再判断 `offlineMode` 与 `autoCheckUpdates`，杜绝离线模式下冷启动触发联网。
  - **补齐深度脱敏覆盖盲区（P2-3）**：修复 JSON 敏感字段包含字符串数组或嵌套对象时的递归脱敏；默认配置导出与本地偏好同步清洗 `v6ProbeUrl` / `icpApiUrl` 中的内联密钥（导出提示调整为“已自动脱敏常见凭据，分享前请人工复核”）；HAR 导出在隐私模式下统一掩码 `Host` 等全部请求/响应头与正文中的 IPv4 / IPv6。
  - **防止解锁凭据库覆盖锁库期间的 API 修改与删除（P2-4）**：将 API 集合结构与凭据库密钥补丁解耦并记录锁库期修改/删除墓碑，解锁时仅向未变更条目回填密钥，绝不覆盖锁库期修改的请求名/URL 或复活已删除的敏感环境变量。
  - **旧版（≤ v2.7.0）未加密历史快照检测与一键迁移（P2-5）**：清晰区分 `AES 加密`、`已自动脱敏`、`旧版未加密` 三种状态徽章；快照页检测到旧版明文快照时展示警示横幅，支持 **一键 AES 加密迁移** 与 **一键批量脱敏**。
  - **应用内自更新强化（P2-6）**：安装/解压前二次流式复验本地文件 SHA-256 与 ZIP 路径安全（篡改即删并中止）；接入官方 GitHub Attestations API 核验 **SLSA 构建来源证明**（伪造/仓库或工作流不匹配一律硬阻断，网络不可达/限流且 SHA-256 通过时弹出二次警示确认）；macOS 与 Windows 桌面端更新脚本完善备份保留、新版进程启动存活探测与失败自动回滚。
- **P3 供应链统一与测试**：
  - **统一备用发布工作流 `publish-run.yml`（P3-1）**：全部第三方 Action 锁定为与 `ci.yml` 一致的 40 位 Commit SHA，补齐 `id-token: write`、`attestations: write` 与 `actions/attest-build-provenance` 构建溯源证明，移除旧版 `xattr -cr` 建议。
  - **自动化测试**：新增 16 项专项安全回归单测，全量 `188 / 188` 项测试通过、`flutter analyze` 零问题。
  - **Android 覆盖升级**：延续 `v2.5.0+` 固定 RSA-4096 正式签名（`versionCode` `14 → 15`），支持应用内校验覆盖升级。

## v2.8.0 — 2026-12-19

### 全面安全加固、应用内校验自更新与工程供应链治理
- **应用内安全自更新（新 · 设置页与侧栏提示）**：
  - 直连官方 GitHub Releases（强制 HTTPS 域名白名单，遵循代理配置，纯离线模式自动禁用），自动比对 SemVer 版本并展示更新日志。
  - **强制 SHA-256 完整性校验**：下载安装包前先获取同版本 `SHA256SUMS.txt`，边流式下载边计算 SHA-256，校验失败或发现 ZIP 路径穿越（Zip-Slip）立即删除并中止。
  - **四端原生安全安装**：Android 经私有缓存 `FileProvider` 直接拉起系统覆盖安装（沿用固定 RSA-4096 签名保留数据）；Windows / macOS 解压校验后支持「一键替换并重启」或「打开更新包目录」（绝不静默绕过系统安全检查）；iOS 展示版本日志并直达下载页供自签。
- **高风险安全修复**：
  - **API / ICP 凭据防明文落盘与 Android 禁云备份**：API 集合与最近 30 条请求历史落盘前强制深度脱敏（Token、Basic 密码、Cookie、Authorization、敏感 Query/Header/JSON Body），升级启动时自动清洗旧版本明文残留；API 敏感变量与 ICP 密钥默认仅存当前会话内存，解锁本地加密凭据库后以 **AES-256-GCM** 加密保存；API 调试台新增「清空历史」且删除集合同步清理历史；Android 显式设置 `allowBackup="false"`、`fullBackupContent="false"` 及 Android 12+ `dataExtractionRules` 排除共享偏好与本地文件。
  - **深度脱敏配置导出（`SecretRedactor`）**：默认「不含密钥」导出全面覆盖 URL `user:pass@` 与敏感 Query 参数、Params 密钥、广义自定义认证请求头（`*token*`/`*secret*`/`*key*`/`*auth*`/`*cookie*`/`*session*`）、JSON/Form/文本请求体敏感字段及内联 `Bearer/Basic/JWT/PEM` 片段，并清洗 `icpApiUrl` 内误写密钥。
  - **防配置导入凭据外泄**：导入配置前新增安全确认弹窗（展示外部 URL 变更与内含密钥提醒），校验仅允许 `http`/`https`；一旦 `icpApiUrl` 变更，**自动清空原有 ICP API Key 与 Authorization**，杜绝旧凭据发往陌生地址。
- **中风险安全加固**：
  - **配置快照加密与脱敏**：解锁加密凭据库时，设备配置快照使用 **AES-256-GCM** 完整加密保存（锁库后需主密码解锁方可查看/对比）；未解锁时自动脱敏口令、SNMP 团体字与私钥后再压缩存储，并给出清晰状态徽章。
  - **临时 HTTP / TFTP 文件服务收敛默认监听**：默认绑定地址由 `0.0.0.0` 收敛为 **`127.0.0.1`**（与抓包代理、Socket Mock 一致），需手动选择局域网网卡或 `0.0.0.0`（附高危横幅），并对共享桌面/下载/文稿/用户主目录弹出敏感目录预警。
  - **隐私脱敏全覆盖**：HAR 1.2 导出默认开启 `redactSecrets: true`（清洗认证头、Cookie、Query 密钥与敏感请求/响应体），并在 `privacyMode` 开启时统一掩码 HAR、路由追踪复制、批量拨测、IP 归属地、IP 矩阵、Syslog 与 SSL 批量巡检 CSV 中的 IP 地址。
  - **修复配置安全体检 `SEC-002` 漏报（同步至 Web `v1.3.1`）**：修复原正则 `\S\b` 截断缺陷，全面检出并脱敏 Cisco `username ... password <明文>`、`username ... secret <明文>`、`password 0/7 <多位>`、`enable password`、`enable secret <非哈希>`、`line` 明文口令及常见密钥，同时对合法 Type 4/5/8/9 强哈希保持零误报。
- **macOS 发布包加固与供应链治理**：
  - macOS `Release` 构建显式关闭 `CODE_SIGN_INJECT_BASE_ENTITLEMENTS`、开启 **Hardened Runtime**（`ENABLE_HARDENED_RUNTIME = YES`），并在 CI 中增加 `codesign` 强校验门禁：若检测到 `com.apple.security.get-task-allow` 或缺少 `runtime` 标志立即阻断发布。
  - 接入 `actions/attest-build-provenance` 为全部 Release 资产生成 **SLSA 构建溯源证明**（支持 `gh attestation verify` 校验二进制对应公开源码）。
  - 双仓补齐 **MIT License**，并将全部第三方 GitHub Actions 锁定为 **40 位 Commit SHA**。
  - **Android 覆盖升级**：延续 `v2.5.0` 固定 RSA-4096 签名（`versionCode` `13 → 14`），`v2.5.0+` 用户可直接覆盖安装。

## v2.7.0 — 2026-12-19

### 新增与升级（零新增第三方依赖 · 6 大模块 38 个工具）
- **离线配置安全与规范体检 Lint（`ToolIds.configLint` · 网工运维）**：
  - 轻量级 `Batfish` 风格纯离线规则引擎（绝不上传配置），支持自动识别或指定 **华为 VRP / 华三 Comware / 思科 IOS / 锐捷 RGOS / Juniper Junos**，内置 **17 项**安全与运维基线规则：默认 SNMP `public`/`private`、明文或弱可逆口令（`simple` / Type 0 / Type 7）、明文 HTTP 管理口、SNMP 读写/只读团体字未绑 ACL、明文 Telnet、VTY 缺 ACL、VTY 缺超时或设为 `0`、Console/线路禁用认证、缺失 `service password-encryption`、兼容 SSHv1、同 VRF 活跃接口重复 IPv4、活跃接口显式 MTU 不一致、缺 NTP / Syslog、默认主机名、活跃物理/聚合口缺 `description`。
  - 提供 0–100 综合健康评分、按严重级别筛选（`严重 / 高危 / 中危 / 建议`）、一键载入本地文件（≤ 2 MB）或「配置快照库」快照（快照查看弹窗亦新增「安全体检」入口），并支持 **默认脱敏敏感口令** 的 **Markdown 整改清单** 与 **单文件离线 HTML 体检报告** 导出。
- **编解码「配方管道」（轻量版 `CyberChef` · 升级 `ToolIds.codec`，11 合一）**：
  - 新增「配方管道」子页签，内置 **18 个**可自由组合的离线算子（Base64/Base64URL、URL、Hex、Gzip+Base64 压缩/解压含 **4 MB 防解压炸弹上限**、JSON 美化/压缩、JWT Payload 提取、正则提取/替换、MD5/SHA-1/SHA-256/SHA-512 哈希、大小写/反转/去空白、行去重/排序/计数、Unicode 转义/反转义）。
  - 支持上移/下移排序、单步启停、行内参数配置、逐步字节数与精确报错定位、结果回填输入、5 套内置常用预设，以及自定义配方持久化保存。
- **Socket 调试助手升级（轻量版 `PacketSender` · `ToolIds.socketDebug`）**：
  - 客户端新增 **TLS** 协议支持（默认强制校验证书链与主机名）。
  - 新增 **报文模板库**（内置 HTTP HEAD / Redis PING / Modbus TCP Hex / Syslog UDP 4 套示例），支持一键将当前报文存为模板、载入发送与 JSON 导入导出。
  - 新增 **本地规则自动应答 Mock 服务端**（支持 TCP / UDP，**默认仅绑定 `127.0.0.1` 回环**，可选显式开启局域网 `0.0.0.0` 并带告警提示；内建每秒 64 条应答速率上限与 32 并发连接上限），支持 `contains / exact / regex / hex / any` 匹配规则与实时收发日志。
- **纯 Dart 串口 Xmodem / Ymodem 文件发送（全协议终端 · Serial）**：
  - 串口连接后在工具栏新增 `X/Ymodem` 入口，面向 BootROM 无网络救砖场景，支持 **Xmodem（自动 CRC/校验和）、Xmodem-CRC16（128B）、Xmodem-Checksum（128B）、Xmodem-1K（1024B）、Ymodem（含 Block 0 文件名/大小与空块结束）**；内置波特率耗时估算、低波特率大文件提醒、NAK 自动重传与 `CAN` 中止，传输期间自动暂停终端回显与键盘转发。
- **同步 `NetPulse Web v1.3.0`**：将纯离线「配置安全体检 Lint」与「编解码配方管道」同步至纯静态 Web 版。
- **Android 签名与覆盖升级**：沿用 `v2.5.0` / `v2.6.0` 的同一 RSA-4096 正式发布签名（`versionCode` `12 → 13`，SHA-256 指纹：`AA:7D:F0:FD:55:3E:75:33:F0:9F:BD:78:A3:33:AD:96:1D:9A:4A:74:81:A7:13:3B:E8:70:88:A9:52:8F:62:48`）。`v2.5.0+` 用户可直接覆盖升级并保留数据。

## v2.6.0 — 2026-12-19

### 新增与升级（零新增第三方依赖 · 6 大模块 37 个工具）
- **统一设备资产台账（`ToolIds.assets` · 网工运维）**：
  - 轻量级 `NETworkManager` 风格设备清册，支持名称、管理 IP/域名、分组、厂商/系统、角色、标签、MAC、常用端口（SSH / Telnet / SNMP / RDP）、关联终端会话与非敏感备注，**绝不存储或导出任何明文密码、私钥或 SNMP 团体字**。
  - 支持从已保存的终端会话与 Wake-on-LAN 设备**一键去重同步导入**，以及**无凭据 JSON 导出 / 导入**（合并或覆盖）。
  - 每张设备卡片提供**一键联动**：`SSH / Telnet / SFTP / Ping / MTR / SNMP / 打流 / 快照 / WOL`，Windows 桌面端支持安全唤起系统 `mstsc`。
- **本地配置快照库（`ToolIds.snapshots` · 网工运维）**：
  - 轻量级 `Oxidized` 风格本地配置归档，使用 `gzip + base64` 压缩存于本机（零新增原生插件）；单份原始上限 **512 KB**、单设备最多 **10 份**、全局最多 **60 份**，同一设备连续相同内容（SHA-256 一致）自动去重。
  - 支持按设备/关键字/SHA-256 前缀筛选、从资产台账快速填充、手动粘贴或本地文件导入；终端工具栏新增「快照」弹窗，支持 **SSH `exec` 远程拉取**（内置各厂商默认只读配置命令）与 **「从当前终端缓冲保存」** 回退（兼容禁用 `exec` 通道的交换机，以及 Telnet / 串口 / 本地 Shell）。
  - 勾选任意 2 份快照即可按时间顺序（旧 → 新）一键 **「送入配置 Diff」** 或直接 **导出单文件离线 HTML 对比报告**。
- **全协议终端体验打磨**：
  - **关键字高亮规则编辑器**：支持新增/编辑/启停/删除正则规则、ANSI 预设色板与「恢复默认」，内置无效正则校验，持久化保存并同步到所有标签页（自动跳过 ANSI 控制序列与全屏交互程序）。
  - **实时行时间戳**：工具栏新增「时间戳」开关，为非空输出行添加暗灰 `[HH:mm:ss]` 前缀，进入 `vim / top` 等备用屏幕时自动暂停。
  - **命令历史快捷条**：按标签页在内存中保留最近 50 条已提交命令，检测到 `password / passphrase / 口令 / 密码` 等提示后自动跳过，点击历史胶囊仅填入命令行而不自动回车。
  - **快捷操作与可靠性**：断线或报错时在状态胶囊旁显示一键「重试」；支持 `Alt+1..9`（Apple 端亦支持 `Cmd+1..9`）快速切换标签；新增「到底」回到底部按钮。
  - **SFTP 多选批量上传**：支持通过系统文件选择器一次多选多个文件顺序上传并独立追踪进度（为保持零额外原生插件，暂不含系统级文件拖放上传）。
  - **桌面端轻量本地 Shell**：仅桌面端显示「本地」协议选项，严格按系统白名单枚举与启动 Shell；macOS / Linux 优先通过 `/usr/bin/script` 启动伪终端 PTY，Windows 使用 `powershell.exe -NoLogo -NoExit` / `cmd.exe` **stdio 管道模式**（未内置 ConPTY，不支持 `vim / top` 等全屏交互 TUI）。
- **链路诊断升级（MTR + DNS DoT / DNSSEC）**：
  - **MTR / 路由追踪**：每跳记录最近 30 次探测序列（含丢包 `null`），宽屏新增**迷你延迟火花线**（红线标记丢包）与 **P95** 列，同时展示 **P50 / P95 / P99** 分位统计；自动识别同一 TTL 下的 **ECMP 等价多路径**其他响应 IP 并显示 `+N ECMP` 徽章（悬停查看全部 IP），复制结果同步附带 P95 与 ECMP 列；支持从资产台账一键跳转并预填目标主机。
  - **DNS 多源对比**：新增纯 Dart **DoT（DNS over TLS，RFC 7858，TCP 853）** 报文编解码（含 EDNS0 OPT `DO` 标志与压缩指针循环防护），可选启用阿里 / 腾讯 / Cloudflare / Google DoT（直连 TLS 853，不经过 HTTP 代理）；DoH 与 DoT 结果卡片同步展示 **`DNSSEC AD`**、`RRSIG` 标记与响应字节数。
- **Android 签名与覆盖升级**：沿用 `v2.5.0` 的同一 RSA-4096 正式发布签名（`versionCode` `11 → 12`，SHA-256 指纹：`AA:7D:F0:FD:55:3E:75:33:F0:9F:BD:78:A3:33:AD:96:1D:9A:4A:74:81:A7:13:3B:E8:70:88:A9:52:8F:62:48`）。已安装 `v2.5.0` 的设备可直接覆盖升级并保留本地数据（`≤ v2.4.1` 仍需先卸载旧包）。

## v2.5.0 — 2026-12-18

### 重要修复
- **Android 持久化正式发布签名**：改为通过 GitHub Actions Secrets 注入固定 RSA-4096 Release Keystore（`android/app/build.gradle.kts` 读取本地 `key.properties`，私钥绝不入库），并在 CI 中通过 `apksigner verify --print-certs` 校验绝不发布 `CN=Android Debug` 临时签名包。证书 SHA-256 指纹：`AA:7D:F0:FD:55:3E:75:33:F0:9F:BD:78:A3:33:AD:96:1D:9A:4A:74:81:A7:13:3B:E8:70:88:A9:52:8F:62:48`。**注意**：由于 `≤ v2.4.1` 使用的旧临时调试私钥已随 CI runner 销毁，升级至 `v2.5.0` 时仍需**最后一次**卸载重装；从 `v2.5.0` 起后续所有版本均可直接覆盖升级并保留数据。
- **CI 合并 Apple 构建 Job**：将 `build_macos` 与 `build_ios` 合并为单个 `macos-latest` Job（`build_apple`），减少一次 macOS arm64 队列等待；新增仅手动触发的 `publish-run.yml` 以便极端队列拥堵时快速发布已有构件。

### 新增与升级（零新增第三方依赖 · 6 大模块 35 个工具）
- **拆分「网络测速」与「专业打流」**（原 2,200 行单文件拆分为 `speedtest_page.dart`、`bench_page.dart` 与共享组件 `bench_charts.dart`，均位于「连通与测速」模块）：
  - **网络测速（`ToolIds.speedtest`）**：借鉴 LibreSpeed，提供 **下载 / 上传 / 延迟 / 抖动** 四宫格核心卡片、预设节点（Cloudflare / CacheFly / Hetzner）**一键测延迟优选**、自定义 LibreSpeed URL 与独立公网测速历史。
  - **专业打流（`ToolIds.bench`）**：专注双端受控打流（NetPulse v2 TCP 多流/UDP/双向/阶梯 NDR）、`iperf3` 图形封装与独立打流历史对比；终端 SSH「一键远端打流」自动跳转并预填至此。
- **多厂商 CLI 速查大幅扩充（`6 → 10` 厂商，`5 → 12` 分类，`30 → 156` 条 · 1,560 条命令映射）**：
  - 在 Cisco / Huawei VRP / H3C Comware / Ruijie / Juniper / Linux 基础上，新增 4 家国内安全设备：**华为 USG、华三 SecPath、山石 StoneOS、深信服 AF**（纯 WebUI 项如实标注），并支持「常用交换 / 国内防火墙 / 全选」一键切换与偏好持久化。
  - 新增 **安全分级筛选**（`只读巡检 / 变更配置 / 高危操作`，高危带红色警示）、**实时参数填槽条**（`<IF> / <VLAN> / <IP> / <SRC> / <VRF> / <PEER> / <MAC>` 等 15 个占位符实时替换）、**星标收藏置顶**、**自定义命令增删改与 JSON 导入导出**，以及 **一键加入终端快捷按钮**（高危命令默认不附带 `\r` 回车，防止误触执行）。
- **配置对比 Diff 专业升级（`ConfigDiffEngine` + `ConfigDiffPage`）**：
  - 新增 **本地打开文件**（`.cfg/.txt/.conf/.log/.yaml` 等，≤ 10 MB）、`A ↔ B` 互换、输入区折叠、**并排视图 / 统一视图**切换、**行内词级/Token 级高亮**、**折叠上下文 (±3 行，点击展开)** 与轻量网络配置语法着色。
  - 新增 **缩进块父级标题自动保留**（仅看差异或折叠时自动显示 `↳ interface ...` 父级段落）、**变更块目录胶囊**、**上一处/下一处差异跳转**、**差异内搜索**与右侧 **Minimap 概览**。
  - 新增 **智能噪声过滤预设**（忽略动态时间戳/版本头、纯分隔线、多余空白、大小写、密文/口令行、自定义忽略正则）。
  - **移除 1,000 行截断限制**：改用 `ListView.builder` 虚拟滚动 + 超大文件顶级配置块对齐 LCS / 唯一行锚点算法。
  - 新增 **启发式增量下发与回滚草案**（支持 Huawei/H3C `undo`、Cisco/Ruijie `no`、Juniper `delete`，带显著人工复核警示、绝不自动执行），以及 **`.diff` / Markdown / 单文件离线 HTML 审计报告**导出。
- **同步 `NetPulse Web v1.2.0`**：将 10 厂商 156 条 CLI 命令库（含填槽/分级/收藏/自定义）与专业配置 Diff（并排/词级高亮/块父级保留/去噪/回滚草案/HTML 导出）同步至纯静态 Web 版。

## v2.4.1 — 2026-12-18

### 修复
- **修复终端只能按回车、无法输入字符的问题**：`xterm 4.0.0` 内置 `CustomTextEdit` 构造 `TextInputConfiguration` 时未传入 Flutter 3.x 多视图引擎要求的 `viewId`，导致 Windows / macOS 上 `TextInput.setClient` 被拒绝、普通字符与中文 IME 均丢失（仅 `Enter` 等直接走 `KeyEvent` 的按键有效）。新增 `NpTerminalInput` 输入桥接组件，显式携带 `View.maybeOf(context)?.viewId` 与光标位置（修复 IME 候选窗定位）、补齐 `Ctrl+C`（SIGINT）/ `Ctrl+Shift+C` / `Ctrl+V` / `Cmd+C` / `Cmd+V` / 功能键 / Android 退格探测，并使用 `skipRemainingHandlers` 避免空格键被外层容器拦截。
- **修复终端文字越界与顶部半行裁切问题**：`xterm 4.0.0` 的 `RenderTerminal.paint` 未执行画布裁剪且视口高度未按单行行高取整，滚动后顶部文字会越界绘入内边距并贴着工具栏被截断。现将 `TerminalView` 置于外层留白与 `ClipRect` 内、按实测单行行高整行对齐视口高度、统一终端主题背景色（`#0B1120`），并优化 Windows/macOS 等宽字体与中文回退。

## v2.4.0 — 2026-12-18

### 新增功能（零新增第三方依赖 · 6 大模块 34 个工具）
- **全协议终端工作台进阶（升级）**：
  - **SFTP 轻量在线文本编辑器**：支持编辑远端 `≤ 2 MB` 文本配置文件（双层大小校验 + NUL/控制字符二进制拦截），提供查找、行数/字节统计、`Ctrl/⌘+S` 写回、**保存前 Diff 预览**（复用 `NetengUtils.diffConfigs`）、可选写入 `.bak` 备份（默认开启）、复制路径，以及一键「送入 Diff (A/B)」。
  - **SSH 跳板机（ProxyJump）与端口转发（`-L / -R`）**：会话配置支持绑定 1–2 个已保存 SSH 会话作为跳板机（导出 JSON 仅保留引用 ID，严格不含密钥），通过 `dartssh2` `forwardLocal` 建立纯内存 `direct-tcpip` 隧道（每跳独立 TOFU 指纹校验与凭据解析，断开主会话时逆序释放全部跳板连接）；已连接 SSH 工具栏新增「隧道」管理弹窗，可视化启停本地 `-L`（默认仅绑 `127.0.0.1`）与远程 `-R` 端口转发。
  - **左右 / 上下双屏对比**：桌面端顶栏新增 `单屏 / 左右 / 上下` 切换（仅 1 个标签时自动补建第 2 标签），点击任一窗格即可切换焦点与所属工具栏/底栏。
  - **命令广播栏 & 多机批量只读巡检**：底部可选「命令广播栏」，支持「仅当前 / 广播全部已选」（广播模式以**红色边框**提示，并在发送前弹出**二次确认**列出目标标签与命令）；新增「巡检」弹窗，通过各已连接 SSH 标签的独立 `exec` 通道并发执行只读命令（内置 `uptime / uname -sr / df -h / free -h / ip -br a / display version / show version` 预设），展示退出码、耗时与输出，支持一键复制汇总文本或 CSV。
  - **跨模块联动与 Windows `mstsc`**：
    - **SSH 一键远端拉起打流**：探测远端 `python3` / `iperf3`，支持一键下发随包内置的 `tools/netpulse-bench.py`（自动生成 6 位配对码）或启动 `iperf3 -s -1`（均附带 30 分钟远端自动停止清理），支持一键「前往打流中心」自动预填主机/端口/配对码，以及「停止并清理」。
    - **一键送入「配置 Diff」**：终端工具栏（选中文本或当前缓冲）与 SFTP 编辑器均支持一键送入变更前 (A) / 变更后 (B)。
    - **Windows 快捷唤起 `mstsc`**：在 Windows 桌面端顶栏提供 `RDP` 入口，经参数安全校验后调用系统 `mstsc.exe`（不内置重型 RDP 客户端）。
- **临时 TFTP / HTTP 文件服务（新 · 机房现场）**：纯 Dart 零依赖实现，面向交换机刷固件与备份配置，托管于 `AppController`（切换至终端执行拷贝命令期间保持运行），内置 **30 分钟自动关闭倒计时**与一键延长。
  - **严格根目录隔离**：规范化解码并阻止 `..` 路径穿越、NUL 字节与指向根目录外的符号链接逃逸；上传（HTTP `PUT/POST` 与 TFTP `WRQ`）默认关闭（只读）。
  - **HTTP + TFTP 双协议**：HTTP 支持目录浏览、流式下载与可选上传；TFTP 实现 **RFC 1350 + RFC 2347/2348 `blksize`（512–1428 B）/`tsize` 协商**、`octet` 与 `netascii` 模式、独立 TID 会话与超时重传；非 root 绑定 `< 1024` 端口（如 `69`）时给出友好提示（推荐 `6969`）；桌面端完整支持，Android 仅启用 HTTP，iOS/Web 如实提示沙盒受限。
  - 内置 **Cisco IOS / Huawei VRP / H3C Comware / Linux** 拷贝命令一键复制与实时传输日志。

## v2.3.0 — 2026-12-18

### 新增功能（6 大模块 33 个工具）
- **全协议终端工作台一期（`SSH + Telnet + Serial Console`）**：基于 `xterm 4.0.0` + `dartssh2 4.5.0` + 自研纯 Dart RFC 854 Telnet + 原生串口通道，支持多标签新建/克隆/关闭、桌面端可折叠三栏（会话/监控 | 终端 | 快捷按钮/SFTP）与移动端 5 页签（`终端 / 会话 / 文件 / 状态 / 按钮`）+ 单行虚拟快捷键条（`ESC / TAB / CTRL / ALT / ^C / 方向键 / | / / / ~ / BRK`）。
  - **SSH2 与安全凭据库**：支持密码、keyboard-interactive 与 OpenSSH/PEM 私钥（含可选口令与文件导入）、`xterm-256color` PTY 动态 `resize` 与 Keep-Alive；首次连接执行 **TOFU SHA-256 主机指纹校验**，指纹变更弹出红色 MITM 警告并默认断开。凭据默认仅保留在当前会话内存，不落盘；用户可显式设置主密码启用本地 **PBKDF2-HMAC-SHA256 (100k) + AES-256-GCM** 加密凭据库（复用既有 `pointycastle`），支持一键锁定与重置；**导出会话 JSON 严格剔除所有密码与私钥**。
  - **Telnet（纯 Dart RFC 854）**：完整 IAC 状态机，支持 `ECHO / SGA / TTYPE (xterm-256color) / NAWS / BINARY` 协商、`IAC IAC` 双向转义、`BRK`、`NOP` 反空闲心跳与动态窗口大小调整；所有 Telnet 标签顶部持续显示琥珀色 **明文协议 · 仅限内网/带外管理** 警示条。
  - **Serial Console 串口**：
    - **macOS**：内嵌于现有原生通道 `com.cnxin.netpulse/serial`（POSIX `termios` + `DispatchSource` 异步读 + `tcsendbreak` + `DTR/RTS` + `/dev/cu.*` 枚举，支持自定义波特率 `IOSSIOSPEED`，无 `.pbxproj` 改动）。
    - **Windows**：内嵌于现有原生通道 `com.cnxin.netpulse/serial`（Win32 `FILE_FLAG_OVERLAPPED` 异步读写 + 注册表 `SERIALCOMM` 枚举 + `\\.\COM*` 兼容 `COM10+` + `SetCommBreak` + `DTR/RTS` + 窗口销毁安全清理）。
    - **Android**：接入 `usb_serial 0.6.0` 支持 USB-OTG 串口线（CP210x / CH340 / FTDI / PL2303 / CDC-ACM，运行时权限弹窗；`AndroidManifest.xml` 声明 `android.hardware.usb.host` 为 `required="false"` 不影响无 OTG 设备安装）。
    - **iOS**：受苹果系统沙盒限制，普通/无签名应用无法直接读写第三方 USB 串口芯片（仅限 MFi 认证配件），页面如实提示并引导改用 SSH / Telnet。
    - 内置 `9600 / 115200` 一键预设，完整参数设置（常用/自定义波特率、数据位、校验位、停止位、无/RTS-CTS/XON-XOFF 流控、CR/LF/CRLF、本地回显、BS/DEL）、DTR/RTS 开关、Hex 显示模式与 BREAK 信号（桌面端）。
  - **类 FinalShell Linux 实时监控 & SFTP**：SSH 连接后单次 POSIX `sh -c` 探测 CPU%、内存/Swap、磁盘占用、网卡实时 `Rx/Tx Mbps` 速率、Top 8 进程与 Docker 容器状态（若远端为交换机/路由器等非 Linux 设备则自动静默停用）；内置流式 SFTP 面板（32 KB 分块，支持浏览、隐藏文件切换、新建目录、重命名、`chmod`、删除、上传/下载进度与取消）。
  - **类 SecureCRT 运维效率工具**：ANSI 安全且自动跳过全屏备选缓冲（如 `vim`/`top`）的 6 组网工关键字正则高亮（UP/DOWN/告警/接口名/IPv4/MAC）、`UTF-8 / GBK / Latin-1` 跨分片流式解码与编码、缓冲搜索与高亮跳转、19 个多厂商预设快捷命令按钮（`通用 / Huawei / H3C / Cisco / Linux`，支持自定义新增与 `\r`/`\p` 暂停 1 秒）、**安全慢粘贴**（行/字符间隔与随时中止，适配 9600 波特率 Console），以及 **会话日志录制**（支持 `%H/%Y/%M/%D/%h/%m/%s` 模板、去 ANSI 与行时间戳）。

## v2.2.0 — 2026-12-18

### 新增功能（零新增第三方依赖 · 6 大模块 32 个工具）
- **SNMP v1 / v2c 实时监控（新）**：纯 Dart UDP ASN.1/BER 编解码器与客户端（四端免 root 可用）。支持 `GetRequest / GetNextRequest / GetBulkRequest`（遇到 `tooBig` 或 SNMPv1 自动降级 `GetNext`）及严格字典序 OID 防死循环保护；一键采集设备 `system` 信息、IF-MIB `ifTable` 与 SNMPv2c 64 位 `ifXTable`（`ifName` / `ifHCInOctets` / `ifHCOutOctets` / `ifHighSpeed` / `ifAlias`）；支持 `2 / 3 / 5 / 10 s` 持续轮询并自动计算实时 `Rx / Tx Mbps` 速率（含 64 位 / 32 位计数器回绕处理）、利用率与错包/丢包增量 `Δ`；内置 **自定义 OID GET / WALK** 与 15 条常见厂商（通用 / Cisco / Huawei / H3C / Juniper / Linux）CPU/内存/温度预设，支持 CSV/TSV 导出。团体字仅在当前会话内存中使用，默认不落盘，并提示仅使用只读 (RO) 团体字与 ACL 保护。
- **Syslog 轻量接收器（新）**：本地监听 **UDP / TCP / UDP+TCP**（默认端口 `5140`，可选仅监听 `127.0.0.1` 与 IPv4/IPv6 双栈；非 root 尝试 `< 1024` 端口给出友好提示），TCP 同时支持换行分帧与 **RFC 6587 八位字节计数帧**（含 64 KB 单连接缓冲上限防异常输入）；内置 **RFC 5424 / RFC 3164** 与 Cisco/Huawei 常见格式解析器；支持 `1000 / 5000 / 10000` 条环形缓冲、暂停/恢复刷新、按严重级别（`EMERG`–`DEBUG`）与 Facility / 来源 IP / 关键字或正则过滤、详情展开、一键复制 Cisco/华为/H3C 推送示例命令，以及 CSV / TXT 导出。
- **IP 资产矩阵与快照 Diff（新）**：支持 **IPv4 CIDR**（如 `10.0.0.0/24`，上限 4096 台）、**IP 范围**（`10.0.0.1-50`）与 **CSV/文本资产表**（`ip,名称,分组`）导入；复用既有 `ProbeService` 并发探测 ICMP Ping 与所选 TCP 管理端口（默认 `22 / 23 / 80 / 443 / 3389`，支持 `16 / 32 / 64` 并发）；提供 **16×16 热力矩阵**（按 RTT 分色，超过 256 台自动分页，`/24` 标注网络号 `N` 与广播地址 `B`）、在线列表与点击详情；支持本地持久化最多 **15 份历史快照**，选择任意快照作为基线对比 **新增上线 / 掉线 / 端口变动**，并在矩阵上叠加彩色边框，支持结果与 Diff CSV 导出。
- **SSL / TLS 证书批量巡检（升级）**：在完整保留原有「单站检测」的同时新增 **「批量巡检」** 页签；支持每行 `host`、`host:port`、`https://url` 或 `host:port@回源IP,备注`（忽略空行与 `#` 注释，自动持久化清单）；支持 `4 / 6 / 10` 并发检测并按严重程度与剩余天数升序排列（`<7 天` 或不受信任标红、`<30 天` 标黄、`≥30 天` 标绿），支持状态筛选、点击条目跳转单站详情，以及 **CSV / Markdown 巡检报告** 一键复制。
- **TWAMP-Light 双向探测（新）**：纯 Dart 实现 **RFC 5357 Appendix I** 无认证 UDP 探测报文（48 字节 NTP 时间戳），扣除反射端处理耗时计算双向 `RTT`、丢包率、反射处理耗时与 RFC 3550 抖动，并展示去/回程估计值（注明单向时延依赖两端 NTP/PTP 同步）；同时内置用户显式启停的 **反射端 (Reflector)**，便于两台 NetPulse 设备同网互测。

## v2.1.0 — 2026-12-18

### 新增功能（零新增第三方依赖 · 6 大模块 28 个工具）
- **专业打流与测速（原「网络测速」全面升级）**：拆分为 **双端打流 / iperf3 / 公网测速 / 历史对比** 四页签工作台：
  - **内置 NetPulse Protocol v2 双端受控打流**：单端口同时承载 TCP 控制/数据与 UDP 数据（24 字节 `NPB2` 帧头），支持 IPv4/IPv6 双栈（不可用自动回退 IPv4）、可选 6 位随机配对码（常量时间校验）、**TCP 1–16 并发流**（上行 / 下行 / 双向同时、32 KB–1 MB 块大小）、**UDP 令牌桶限速发包**（64–8972 B 包长预设、实时丢包/乱序/重复/RFC 3550 抖动统计）、**DSCP / TOS 标记**（CS0/AF11–AF41/EF/CS6）、定时或持续模式，以及 **阶梯扫描 (NDR)**（类 RFC 2544 二分查找最大无丢包速率 / 线性步进）。仅支持显式启动对端服务端的双端受控测试，不提供单端洪泛能力。
  - **无界面服务器伴侣脚本**：新增 [tools/netpulse-bench.py](tools/netpulse-bench.py)（Python 3.8+）与 [tools/netpulse-bench.mjs](tools/netpulse-bench.mjs)（Node.js 18+），零第三方依赖，可一键部署到 Linux 服务器与桌面/移动端 NetPulse 互通打流。
  - **标准 iperf3 图形封装（桌面端）**：自动检测本机 `iperf3`（支持自定义可执行路径与安装提示），支持客户端 `-c`（TCP/UDP、`-R`、`--bidir`、`-P`、`-t`、`-O`、`-b`、`-l`、`-w`、`-S`、`-6`、`--forceflush` 实时解析曲线、重传 `Retr` 与 `Cwnd`、折叠原始日志）与服务端 `-s`（支持 `-1` 单次退出与实时日志），并实时生成可复制等价 CLI 命令；移动端与 Web 端提供清晰提示与命令生成。
  - **历史记录与前后对比**：自动持久化最近 20 条打流记录，支持勾选任意 2 条对比平均上下行、P95、丢包率与抖动差值及百分比；支持一键导出 **CSV** 与 **Markdown 测试报告**；保留原有无广告公网 HTTP 测速（含自定义 LibreSpeed 节点）。
- **新增第 6 大模块「网工运维」（5 个工具）**：
  - **路径 MTU / 巨帧探测（PMTUD）**：基于系统 `ping` 的 DF 不分片标志（Windows `-f -l` / macOS `-D -s` / Linux & Android `-M do -s`）二分探测沿途最大 MTU，支持 1500 标准与 9000 巨帧模式、IPv4/IPv6 与 64 B 连通性预检，自动计算推荐 TCP MSS 并提示 PPPoE/VXLAN/GRE 等典型封装特征（iOS / Web 端沙盒受限如实说明）。
  - **配置对比 Diff（纯离线）**：纯 Dart LCS 行级差异引擎（前缀/后缀裁剪加速），支持忽略空行、忽略注释行、去除行尾空格与统一 diff 格式导出，适合交换机/路由器割接与服务器配置变更前后核对。
  - **多厂商 CLI 速查（纯离线）**：覆盖 **Cisco / 华为 / 华三 / 锐捷 / Juniper / Linux** 六大厂商、6 个分类共 30 条高频运维命令，支持关键词搜索、分类筛选与一键复制。
  - **Cron 与配置转换（纯离线）**：5 段 Cron（含 `@daily`/`@hourly` 等预设与 `MON-SUN`/`JAN-DEC` 别名）中文语义解析与未来 10 次触发时间计算；支持 **JSON / YAML / TOML** 常用配置结构互转与校验。
  - **光功率与链路预算（纯离线）**：`dBm` ↔ `mW` 实时双向换算、光纤衰耗/接头/熔接点/安全余量预算与过载/余量充足/告警/超标判定，内置 12 款常见光模块（SFP / SFP+ / QSFP28 等）参数参考表。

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

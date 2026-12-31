# 更新日志（Changelog）

本文件记录 **NetPulse** 每个版本的变更内容；GitHub Actions 在检测到版本升级时会自动生成对应标签的 GitHub Release 与全平台产物及校验文件。

## v3.9.3 — 2026-12-31

### 全站 7 个多子标签工具升级为「自由横滑 + 右侧悬浮卡片网格下拉」统一导航
- **全新统一多标签导航组件 `<SubTabRail />`（`src/components/SubTabRail.tsx` + `src/utils/subTabRail.ts`）**：
  - **保留自由左右滑动**：左侧轨道保持原生惯性触控横滑与桌面滚轮横向滚动，并带左右边缘渐隐遮罩提示；
  - **右侧固定悬浮下拉按钮（`全部 ▾` / `全部 (N) ▾`）**：基于 `@floating-ui/react` `FloatingPortal` 渲染为 `position: fixed` 悬浮浮层，展开时直接覆盖在内容上方、下方工作区 **0px 位移**，点击空白处或按 `Esc` 立即收起；
  - **卡片网格 + 中英文多关键词实时快搜**：2–3 列卡片网格展示每个子项的用途说明与实时计数，支持回车直达首条匹配，点选后上方横滑轨自动平滑滚动居中（仅横滚不带动页面竖滚）；
  - **智能适配桌面与未来扩项**：支持 `always`（如 11 项编码、13 类厂商 CLI）与 `auto`（子项 ≥ 6 或发生水平溢出时自动显现），桌面窄窗与后续扩充子项零折行。
- **全站 7 个多标签工具页面一次性统一接入**：
  - P0：`CodecPage`（11 项编解码与配方管道）、`VendorCliPage`（13 类多厂商 CLI 场景分类，告别移动端 4–5 行折行）；
  - P1：`SubnetPage`（6 项子网工程计算）、`SysInfoPage`（6 项本机网络与路由视图含图标/实时计数）、`SharkPage`（8 项协议显示快筛）；
  - P2：`LogWorkbenchPage`（4 项大日志与配置工作台）、`ProbePage`（连通诊断模式切换）。
- **自动化验证加固**：新增 `SubTabRail` 单元测试与 360px 移动端 / 1920px 桌面端悬浮下拉 0px 位移、边界防裁切与路由跳转的 Headless Chrome 回归断言；Android `versionCode` 升级至 `3000193`。

## v3.9.2 — 2026-12-31

### 文本编辑器与运维终端标签栏新建按钮「+」对齐优化
- **文本与配置编辑器标签栏新建按钮统一为紧凑 `+`（`TextEditorPage.tsx`）**：
  - 修复文档标签页旁原胶囊形「新建」按钮高度与底边不齐的问题：文档标签统一锁高 `32px` 并贴底对齐，旁侧改为与顶栏工作台风格完全一致的 `26×26` 紧凑 **`+`** 图标按钮（垂直中线像素对齐，保留「新建空白文档」提示与无障碍标签）；
  - 同步将 `TerminalPage.tsx` 专注模式的新建按钮统一为同款紧凑 **`+`** 按钮；
  - 在 `scripts/layout-check.mjs` 中新增编辑器页签与 `+` 按钮中线像素偏差 ≤ 2px 的自动化回归断言；Android `versionCode` 升级至 `3000192`。

## v3.9.1 — 2026-12-31

### macOS 应用包完整 Ad-hoc 签名修复、CI 校验门禁与首次打开指引
- **修复 macOS `.app` 打包签名残缺导致的“已损坏，无法打开”结构缺陷（`.github/workflows/ci-v3.yml`）**：
  - 修复此前未配置 Apple Developer 证书时 Tauri 打包产物缺失 `_CodeSignature/CodeResources`、仅残留编译器 `linker-signed` 局部签名（触发 `codesign --verify` 报错 `code has no resources but signature indicates they must be present`、`Info.plist=not bound`、`Sealed Resources=none`）的问题；
  - 在 CI 打包链路新增条件式签名与强制校验门禁：未配置正式证书时自动对完整 `NetPulse.app` 执行 `codesign --force --deep --sign -` 完整 Ad-hoc 封签，并强制校验 `codesign --verify --deep --strict`、断言 `Info.plist` 与 `Sealed Resources` 完整绑定，同时在 `ditto` 压缩为 ZIP 后执行解压回环 `codesign --verify` 验证；
  - 预留条件式 Apple Developer ID 证书与公证凭据环境变量透传，后续补充 Secrets 即可无缝启用正式公证；新版本 GitHub Release 自动置顶 macOS 首次打开提示。
- **Web 下载页与中英文文档补充 macOS 无公证首次打开说明（`DesktopPage.tsx` + `README.md` + `README_EN.md`）**：
  - 下载中心标注 macOS 包当前为 Ad-hoc 自签名状态，并在下载区下方新增首次打开告警横幅与 `xattr -dr com.apple.quarantine /Applications/NetPulse.app` 一键复制按钮；Android `versionCode` 升级至 `3000191`。

## v3.9.0 — 2026-12-31

### 运维终端全面升级（借鉴 Pebrel 工作台架构：~/.ssh/config 快搜、多窗格自由拖拽分屏、侧栏会话树、生产色标、Inline 幽灵补全与 SFTP↔编辑器联动）
- **原生 `~/.ssh/config` 自动识别与多字段模糊快搜（`terminal.rs` + `TerminalPage.tsx`）**：
  - Rust 端新增只读 OpenSSH 配置解析器（支持 `Host`、`HostName`、`Port`、`User`、`IdentityFile`、`ProxyJump`、`Host *` 继承与 `~/.ssh/` 内 `Include`），仅读取元数据不触碰私钥；
  - 新增统一快搜输入框，同时按别名、IP、用户名、分组模糊过滤已保存模板与本机 `~/.ssh/config` 主机，点击一键填入连接参数，并支持按需安全读取 `~/.ssh/` 下对应私钥到会话内存。
- **多窗格自由拖拽分屏、快捷键换位与布局模板（`terminalWorkspace.ts` + `TerminalPage.tsx` + `XtermPane.tsx`）**：
  - 将原固定双分屏升级为 **5 种多机视图**（单屏 / 左右双分屏 / 上下双分屏 / 左主右二 3 屏 / 2×2 四宫格），采用单层 CSS Grid 布局树确保切换布局时 **零清屏、零重建 XTerm、不断线**；
  - 支持鼠标拖拽分割条实时调整比例（25%–75%，双击复原 50%）、`Ctrl+Alt+Shift+方向键` 空间交换窗格、单窗临时聚焦放大（Zoom）以及保存/一键拉起无凭据多机工作区布局模板。
- **左侧会话树切换、环境生产色标与后台完成提醒（`TerminalPage.tsx` + `XtermPane.tsx`）**：
  - 新增 **顶部标签 ↔ 左侧会话列表** 一键切换，同时管理 6–15 台设备依然清晰利落；
  - 新增 6 色 **环境色标**（生产红 / 割接橙 / 预发蓝 / 测试绿 / 跳板紫），生产核心会话自动高亮红色警示边框与顶栏提示防误操；
  - 解析终端 `OSC 9` / `OSC 777` / `BEL` 信号，后台长任务结束时在标签与侧栏亮起提醒角标并给出提示。
- **SFTP ↔ 官方文本编辑器直连写回、OSC 7 目录同步与 Inline 幽灵补全（`TextEditorPage.tsx` + `TerminalPage.tsx`）**：
  - SFTP 列表与预览区新增 **「在编辑器打开」**，调用官方 CodeMirror 6 编辑器打开远端文件后按 `Ctrl/⌘+S` 直接写回远端服务器并自动留存 `.bak` 备份；解析 `OSC 7` 目录上报，支持 SFTP 一键跳转终端当前工作目录；
  - 底部命令栏升级 **Inline 灰字幽灵补全 + 历史频次/SSH 别名/厂商 CLI 混合排序**，按 `Tab` 或 `→` 丝滑采纳；新增崩溃隔离保护的无凭据 **「恢复上次工作区」** 能力；Android `versionCode` 升级至 `3000190`。

## v3.8.0 — 2026-12-31

### 全站双栏头部对齐彻底修复 + 国内网络智能多线路更新与 Ed25519 签名清单（方案 A）
- **全站双栏面板头部严格单行等高对齐（`global.css` + `CodecPage` + `CodecRecipePanel` + `RegexPage` + `OpsCalcPage` + `LogWorkbenchPage` + `SubnetPage` + `ConfigDiffPage` + `TextEditorPage`）**：
  - 修复编码与加密（Base64 / AES / URL / Unicode / HTML / JWT）在中等桌面宽度下左侧头部按钮折行成两行、右侧保持单行导致左右分隔线与文本框错位的问题；
  - `.io-pane-head` 锁定 `38px` 严格单行等高布局，配合 CSS 容器查询（`@container iopane`）在超窄分栏时优雅收敛元信息，按钮文案统一精简为「复制 / 清空 / 编辑器」并保留完整悬浮提示；
  - 统一排查并修复 `LogWorkbenchPage` 与 `SubnetPage` 中混用 32px `CopyButton` 导致右栏顶栏偏高的问题，以及 `ConfigDiffPage` 和 `TextEditorPage` 分屏顶栏的长文件名折行风险；
  - 在 `scripts/layout-check.mjs` 中新增全站双栏等高与文本框顶部对齐自动化回归断言（1280×820 与 1920×1080 像素级校验 ≤ 1px）。
- **国内网络智能多线路加速更新与 Ed25519 离线签名校验（`updater.rs` + `sign-release-manifest.mjs` + `SettingsPage.tsx` + `DesktopPage.tsx`）**：
  - **Ed25519 签名静态发布清单（`releases-manifest.json`）**：CI 发布时自动生成并签发原子化 Ed25519 签名清单，同步上传至 GitHub Release 与 GitHub Pages，彻底摆脱对 `api.github.com` 的单点依赖与 60 次/小时匿名限流；所有非官方 API 渠道获取的版本清单必须通过内置 32 字节公钥 `ring::signature::ED25519` 验签，篡改即拦截；
  - **智能多线路并发选路与自动断点故障切换**：应用内更新新增「**智能自动选路（推荐）** / **仅官方直连** / **自定义加速源优先**」三档策略；下载前并发探测官方与内置 HTTPS 加速节点，自动优选最快可达线路；中途断流或节点异常时自动无缝切换备用节点并基于 HTTP `Range` 续传已下载字节，完成后仍强制对本地安装包执行 SHA-256 校验；
  - **设置页一键测速选路 & Web 端加速下载中心**：设置页新增「**测试各线路**」实时并发连通与延迟诊断面板；Web 版 `DesktopPage` 与 `useLatestRelease` 支持静态清单兜底及「国内加速下载 + 官方直链 + 一键复制 SHA-256」全平台下载矩阵；Android `versionCode` 升级至 `3000180`。

## v3.7.2 — 2026-12-31

### 全站多模块自由拖拽换位与持久化排序（割接时钟、网络概览、掉线监控、运维终端、文本编辑器）
- **割接时钟自由拖拽编排（`CutoverClockPage.tsx` + `ClockContext.tsx`）**：
  - **世界时间城市卡片网格拖拽**：按住任意城市卡片即可自由拖动调整位置（带悬浮卡片投影与自动持久化），新增卡片右上角 **「设为主时钟」** 一键切换按钮；
  - **页面主功能模块拖拽与互换**：主时钟大屏、割接倒计时 & 正向秒表双栏、世界时间 3 大区块支持按住标题左侧握把上下拖拽换位，割接倒计时与正向秒表支持一键 **⇄ 左右互换**，随时一键「恢复布局」。
- **全站其余 4 处高频同类模块补齐统一 `@dnd-kit` 拖拽排序**：
  - **网络概览 & 新标签页「常用工具直达」卡片（`OverviewPage.tsx` + `NewTabPage.tsx`）**：直接在首页按住卡片拖拽换位，顺序实时持久化并同步到新标签页，告别弹窗点左右箭头逐格挪动；
  - **掉线监控目标列表（`MonitorPage.tsx`）**：表格每行左侧新增拖拽握把，上下拖排监控优先级，核心设备轻松置顶；
  - **运维终端（`TerminalPage.tsx`）**：已保存会话模板卡片与底部快捷命令按钮条全面支持拖拽排序并持久化；
  - **文本与配置编辑器（`TextEditorPage.tsx`）**：内部多文档标签栏支持横向拖拽调序，多文件编辑与对比更顺手；Android `versionCode` 升级至 `3000172`。

## v3.7.1 — 2026-12-31

### 全站 10 类输入/输出工具工作区升级：视口自适应高占比面板、编码器全面重做与 CyberChef 风格配方管道
- **统一视口自适应 I/O 面板体系（`global.css` + `Layout.tsx` + `terminalHelpers.ts` + `TextEditorPage.tsx`）**：
  - 建立三档桌面动态视口高度体系（`.io-h-tall` `360–740px` / `.io-h-med` `260–560px` / `.io-h-compact` `150–260px`），彻底消除大屏下 110px 矮文本框与底部大片空白，移动端（`< 900px`）自动回落紧凑高度不撑爆手机屏；
  - 将 `编码与加密`、`正则测试器`、`格式转换`、`配置体检`、`Socket/WebSocket 调试` 全面纳入桌面宽屏全幅工作台，并新增跨工具「送入文本编辑器」一键联动（`writeEditorHandoff`）。
- **编码与加密（11 合一）深度升级（`CodecPage.tsx` + `CodecRecipePanel.tsx`）**：
  - 11 个子标签收敛为单行紧凑横滑条，不再孤立换行；
  - **Base64 / Unicode / HTML**：左右双栏自适应铺满屏幕，补齐两侧独立顶栏（实时行数/字数/字节统计、**复制原文 / 复制编码**、**清空**、**送入编辑器**）、**⇄ 互换**、**⤢ 单栏放大预览**，以及智能 **实时同步**（≤ 100 KB 输入/粘贴即时编解码，超长文本自动提示手动执行防卡顿）；
  - **URL 编解码** 改为左右双栏双向可编辑视图；**AES / Hash / JWT / UUID** 同步升级自适应高面板与独立复制操作；
  - **配方管道** 在桌面端升级为 **CyberChef 风格左右双栏工作台**（左侧拖拽管理流水线算子、右侧上下平分全高输入与实时输出），调参无需上下翻滚。
- **同步优化全站其余 9 类同类工具页**：
  - `正则表达式测试器`（匹配双栏升至视口全高、支持一键提取匹配项与折叠替换区）、`JSON / YAML / TOML 格式转换`（等高全屏双栏）、`配置对比 Diff`（结果区去掉 560px 上限、收起输入即可全屏对比）、`配置体检 Lint`、`API 调试台`（放大 Body 与响应体）、`大日志工作台`（批量生成与文本清洗去掉固定高度限制）、`子网聚合/差集/批量 ACL`、`Socket / WebSocket 调试` 以及多目标 Ping / IP 归属 / TLS 批量 / IP 矩阵 / 拓扑粘贴等多行输入框；Android `versionCode` 升级至 `3000171`。

## v3.7.0 — 2026-12-29

### 运维终端命令行全套修复、编辑器实时词级高亮对比与双选文档、LLDP/CDP 邻居智能筛选 PC，以及全屏宽屏自适应与三态折叠侧边栏
- **运维终端命令行与退格/删除能力彻底修复（`terminal.rs` + `terminalHelpers.ts` + `XtermPane.tsx` + `TerminalPage.tsx` + `AppContext.tsx`）**：
  - **按协议自动匹配退格与删除码**：Telnet 与串口 Console 会话默认启用 `BS (0x08)` 退格与 `Delete → 0x7F`（完美适配华三 / 华为 / 思科等网络设备），SSH 与本地 Shell 保持 `DEL (0x7F)` 与 `ESC[3~`；会话顶栏新增显眼一键切换按钮 **「退格:BS/DEL」** 与 **「回显」**，无需再去「更多」菜单深翻；
  - **Rust SSH PTY 完整模式表 & Telnet BINARY 协商**：SSH `request_pty` 显式下发 RFC 4254 终端控制模式（`VERASE=0x7F`、`VINTR`、`VKILL`、`VWERASE`、`VSUSP`、`IUTF8=1` 等）；Telnet 协议状态机补齐 `OPT_BINARY (0)` 协商以消除 GBK/UTF-8 中文传输异常；
  - **彻底解决终端快捷键冲突**：终端聚焦时自动向远端 CLI 放行 `Ctrl+K`、`Alt+1..9`、`Ctrl+B`、`Ctrl+R/W/P/S/L/F/U/A/E/H/D` 等常用键，屏蔽 WebView 刷新/打印/保存误触发；Windows/Linux 缓冲搜索改为 `Ctrl+Shift+F`（释放 `Ctrl+F` 给远程 Vim/CLI）；修复 `F11` 全屏监听重复触发抵消问题；支持 `Ctrl+Backspace` 删词、`Shift+PageUp/PageDown/Home/End` 滚屏与 macOS `Option` 元键；
  - **移动端与输入法补齐**：修复 Android 软键盘空缓冲退格无响应问题，触屏虚拟键栏补齐 `⌫`、`Del`、`Space`、`Ctrl+U`、`Ctrl+W`、`Home`、`End`。
- **文本与配置编辑器实时对比升级 & 对称左右选文档（`TextEditorPage.tsx` + `global.css`）**：
  - 实时对比视图接入词级差异高亮（`.tok-del` / `.tok-add` 内联高对比色块 + 3px 左侧竖条 + 行号区 `~ / - / +` 差异标识），新增 **「仅看差异」** 过滤与 **「↑ / ↓ 上下处差异跳转」** 定位环；
  - 实时对比与双栏分屏顶部均升级为清晰醒目的 **「左 · 基准」** / **「右 · 对比」** 双色文档下拉选择器，任意打开标签可自由互选或一键互换；
  - 编辑器工作区铺满全屏视野，修复长日志文件名撑爆工具栏导致右侧「体检 / 对比 / 终端慢发」按钮被裁切的问题（下拉框限宽 + 右侧按钮区吸顶固定）并消除全屏底部大块空白。
- **网络邻居智能识别与精准勾选过滤（`topologyEngine.ts` + `TerminalPage.tsx` + `TopologyPage.tsx`）**：
  - 新增 `classifyNeighborDevice()` 智能区分 **网络设备**（交换机/路由器/防火墙/AP，默认勾选）与 **疑似 PC/接入终端**（无系统名/裸 MAC 端口且无管理 IP/常见 PC 主机名，默认不勾选）；修复华三 `verbose + list` 混合采集时出现重复 `-` 占位行的问题；
  - 终端「获取网络邻居」弹窗新增逐行复选框、表头全选、**「仅选网络设备」「全选」「全不选」「隐藏疑似 PC/终端」** 快捷筛选与关键词搜索，动态按勾选条数送入拓扑图与复制 Markdown；管理 IP 缺失时跳连列精简显示 `—`；
  - 「网络拓扑发现」页同步增加 **「自动过滤疑似 PC/终端」** 开关，覆盖离线粘贴、SNMP 与 SSH/Telnet 采集。
- **全屏宽屏自适应与三态折叠侧边栏（`Layout.tsx` + `SettingsPage.tsx` + `AppContext.tsx` + `global.css`）**：
  - 取消 1080px 全站死锁，按页面类型分层自适应：编辑器、运维终端、Shark 抓包、网络拓扑、配置对比、大日志、连通诊断/MTR、API 调试等重工作台 **100% 铺满屏幕**；概览、工具箱与表单页放宽至 **1400px**（大屏工具箱自动 4 列展开）；可在「设置与更新」自由切换「自适应宽屏 / 全站铺满 / 经典 1080px」；
  - 桌面端新增 **三态可折叠侧边栏（标准展开 → 58px 图标窄轨 → 沉浸隐藏）**，支持顶栏按钮点击或 `Ctrl/⌘ + B` 随时切换；Android `versionCode` 升级至 `3000170`。

## v3.6.2 — 2026-12-29

### 彻底解决 MTR 与路由追踪实时刷新时的画面跳动问题（桌面端 + 移动端 + Rust 引擎）
- **消除桌面端与移动端 MTR 页面上下/左右跳动（`ProbePage.tsx` + `global.css`）**：
  - **锁定诊断横幅位置**：将动态变化的健康诊断横幅移至 MTR 表格下方，避免每轮文案长短变化把 KPI 与逐跳表格反复上下顶动；
  - **消除悬停冻结震荡死循环**：表头状态胶囊改为单槽位原地切换（不再插入额外胶囊触发换行把表格推离鼠标），并新增手动 **「冻结视图 / 恢复刷新」** 按钮（桌面与移动端通用）；
  - **桌面端锁定列宽与行高**：MTR 表格启用 `table-layout: fixed` + 明确列宽 + `tabular-nums` 等宽数字 + 50px 固定行高，`限速` 改为行内紧凑标识，无论数值位数变动或异步 GeoIP / rDNS 返回均零列宽抖动、零行高跳变；
  - **移动端固定高度 3 行网格卡片**：去除 `.hop-enter` 动画，将移动端逐跳条目重构为严格单行不折行的「跳号/IP/延迟」+「4 列等宽指标网格（丢包/已发/P95/抖动）」+「单行截断归属地」，彻底消除移动端逐跳反复折行弹跳，并支持点击单跳下钻波形与 ECMP 详情；
  - **常驻稳态 KPI 条**：MTR 模式下 4 格 KPI 卡片常驻占位并启用单行等宽截断，消除启动首轮的整体下移。
- **Rust 并发 MTR 引擎数据稳定化（`crates/netpulse-core/src/net/mtr.rs`）**：
  - 修复 ECMP 场景下 `HashMap` 相等计数随机切换导致主 IP、归属地与 rDNS 每轮来回闪烁的问题，改为严格计数超越才切换的粘性主 IP 策略；
  - 修复未达终点时仅按单轮 `replies` 截断跳数导致偶发丢包时末尾行反复消失/重现的问题，改为按全历史累积最高响应跳数稳定收敛；Android `versionCode` 升级至 `3000162`。

## v3.6.1 — 2026-12-29

### 修复 Android 端圆角按钮点击出现直角蓝色方框问题与触控反馈优化
- **消除 Android WebView 触摸直角蓝色高亮方框（`global.css` + `ui-enhancements.css`）**：
  - 全局设置 `-webkit-tap-highlight-color: transparent`，彻底关闭 Android System WebView 在圆角按钮、标签与卡片上绘制的默认蓝色直角点击高亮遮罩；
  - 统一规范 `button / a / [role="button"] / [role="tab"]` 的聚焦样式：触控点击不再出现浏览器默认直角 `outline`，键盘 Tab 导航（`:focus-visible`）使用贴合圆角的 `box-shadow` 焦点环；
  - 将细腻的按压缩放反馈扩展至工具卡片、分类卡片、页头 `ⓘ` 按钮、返回按钮与底栏，提升移动端点击手感。
- **防复发自动化检查（`scripts/layout-check.mjs`）**：
  - 在 360×800 移动端回归测试中新增全页可点击元素 `-webkit-tap-highlight-color` 透明校验；Android `versionCode` 升级至 `3000161`。

## v3.6.0 — 2026-12-28

### 桌面紧凑顶栏与单行编辑器工具栏、移动端全站去拥挤与表单对齐、扩展平台三期（SDK v3 / 权限审查 / 内置模块裁剪）
- **桌面端垂直空间释放与可折叠页头说明（`ui.tsx` + `AppContext.tsx` + `SettingsPage.tsx` + `TextEditorPage.tsx`）**：
  - 全局 `PageHeader` 默认切换为紧凑单行顶栏（约 36–40px），将模块说明收纳为标题旁的 `ⓘ` 交互浮层（悬停或点击即看，内置一键切换开关）；同步在「设置与更新」提供 **「页头功能介绍：紧凑收起 / 始终展开」** 偏好设置，随时无痛切回经典展开视图；
  - 重构官方「文本与配置编辑器」工具栏，将原本换行占 3 行的 19 个按钮按「文件 | 编辑与导航 | 视图与变换 | 运维联动」收编为 1 行紧凑 IDE 工具栏，释放约 +140px 代码可视区。
- **移动端全站去拥挤与表单对齐深度修复（`global.css` + `Layout.tsx` + `IcpPage.tsx` + `SharkPage.tsx`）**：
  - 彻底隐藏移动端导航栏下方重复的大号页面标题与副标题，仅保留精简状态徽章、`ⓘ 说明` 按钮与操作条；手机端无割接倒计时运行时自动隐藏顶栏冗余时钟胶囊；
  - 全局修复 `.label + .input-sm` 及网格表单中 `.input-sm / .select-sm` 宽度缩为 `auto` 导致输入框半宽截断的问题（同步惠及 ICP 备案查询、SNMP、打流压测、终端等全部工具页）；
  - 重排 **ICP 备案查询**（移动端上下堆叠全宽按钮、默认折叠可选高级接口设置、2×2 对齐官网直达按钮）与 **NetPulse Shark**（移动端页头次要动作收纳进 `更多 ⋯` 菜单、等宽单行分段切换栏、带字段标签的 12 栅格对齐 SSH 表单、单行横向滑动协议过滤条）；新增自动化布局回归断言防复发。
- **扩展平台三期与内置工作台精简（`pluginSdk.ts` + `PluginHostFrame.tsx` + `PluginContext.tsx` + `ExtensionsPage.tsx` + `plugins.rs`）**：
  - **沙盒 SDK 升级至 v3**：新增 `window.netpulse.net.snmpGet`、`net.snmpWalk` 与 `handoff.toTopology`（对应新权限 `handoff:topology`），扩展可直接采集 SNMP 并一键生成网络拓扑图；
  - **安装前权限审查 + 单插件实时权限开关**：在线目录与离线导入前弹出按风险等级分类的权限审查弹窗，安装后支持在扩展中心对单个插件逐项撤回或恢复权限；
  - **内置模块裁剪（「扩展中心 → 内置模块裁剪」）**：内置 4 套角色预设（全功能 / 网工运维精简 / 轻量排查 / 开发与接口调试）及逐项勾选开关，实时同步过滤工具箱、左侧分类计数与 `Ctrl+K` 命令面板；
  - **新增 3 款官方 `.nppkg` 扩展（目录共 7 款 SHA-256 校验扩展）**：端口规划与合规审计台（`port-audit`）、路由表变化与收敛对比器（`route-diff`）、CMDB 资产→拓扑桥接器（`cmdb-topo-bridge`，基于 SDK v3 联动拓扑发现）；Android `versionCode` 升级至 `3000160`。

## v3.5.0 — 2026-12-28

### 运维终端永久常驻防断开、桌面独立终端窗口弹出、一键获取网络邻居与交互式网络拓扑发现
- **彻底解决终端切页/返回断开问题：主窗口永久常驻终端层 + 返回保护（`App.tsx` + `AppContext.tsx` + `Layout.tsx` + `TerminalPage.tsx`）**：
  - 修复 `goBackInternal()` 与浏览器/鼠标/安卓返回手势（`popstate`）绕过活跃会话保护、直接覆写并卸载当前终端标签的缺陷；
  - 将 `<TerminalPage />` 提升为应用级永久 Keep-Alive 常驻容器，无论点击左上角返回箭头、侧边栏、移动端底栏还是系统返回手势，终端仅在后台隐藏保活，绝不卸载组件或触发 `termClose`，顶栏与侧栏持续显示「终端 · N 在线」一键回切胶囊。
- **桌面端一键弹出独立终端窗口 + Rust 会话环形缓冲无感热附着（`terminal.rs` + `src-tauri/src/lib.rs` + `capabilities/default.json`）**：
  - Rust 侧为每条 SSH / Telnet / 串口 / 本地 Shell 会话引入 512 KB 环形输出缓冲与多订阅者事件分发器（`TermSessionHub`），新增 `native_term_list_sessions`、`native_term_attach` 与 `native_term_detach` 接口；
  - 新增桌面端 Tauri 原生多窗口命令 `native_open_terminal_window` 与 `native_focus_main_window`：在终端页点击 **「弹出独立窗口」** 或会话标签右侧弹出图标，即可拉起无主侧边栏干扰的独立终端窗口，自动回放历史滚屏并实时接管在线会话，全程不断线、支持双屏并行运维；修复关闭独立终端窗口时误触发「最小化到托盘」的问题。
- **运维终端内置「一键获取邻居（LLDP / CDP）」与跳连联动（`TerminalPage.tsx` + `terminalHelpers.ts`）**：
  - 连上设备后点击 **「获取邻居」**，支持自动识别厂商（华三 / 华为 / 思科 / 锐捷 / Juniper / Linux）并只读采集 LLDP / CDP 邻居（自动翻页处理 `--More--`），或直接零命令入侵解析当前终端屏幕输出；
  - 展示结构化邻居表（本端端口 ↔ 对端设备 / 对端端口 / 管理 IP / 平台型号），支持一键 **SSH / Telnet 跳连**对端设备、复制 Markdown，或一键 **「送入拓扑图」**（支持从独立终端窗口跨窗推送至主窗口）；同步为华为、思科与 Linux 快捷按钮组补齐 `LLDP / CDP 邻居` 预设按钮。
- **全新内置工具「网络拓扑发现（LLDP / CDP / SNMP）」（`TopologyPage.tsx` + `topologyEngine.ts` + `topology.rs`）**：
  - 支持 **3 种数据源融合建图**：① 多厂商 LLDP / CDP 离线文本逐台粘贴拼接（Web / 桌面 / 移动全端可用，内置 11 节点企业园区三层演示拓扑）、② 原生 **SNMP v1/v2c/v3 多跳自动发现**（自动遍历 `LLDP-MIB`、`lldpRemManAddrTable` 与 `CDP-MIB`，支持 1–3 跳 BFS 递归爬网）、③ 原生 **SSH / Telnet 批量多跳邻居采集**（支持跳板机）；
  - 交互式矢量画布支持核心→汇聚→接入自动分层与环形分布切换、自由拖拽任意节点与缩放平移、双端互报自动去重与多条平行上行链路弧线分离、速率线宽与聚合口虚线标识、节点点击一键跳转 SSH / Ping / SNMP 及隐私模式 IP 脱敏；
  - 支持导出 **矢量 SVG、2x 高清 PNG、Draw.io (`.drawio` XML)、Mermaid (`graph TD`) 与 JSON 拓扑快照**；同步升级至 `v3.5.0`（49 项内置工具 + Android `versionCode: 3000150`）。

## v3.4.0 — 2026-12-28

### 内置只读 MCP 协议服务、活跃网络连接排查、实时表悬停 / Ctrl 冻结与独立隐私说明
- **内置只读 MCP 协议服务（`netpulse mcp` + 设置页「AI 访问」一键配置卡）**：
  - `netpulse-cli` 新增纯标准输入输出（stdio JSON-RPC 2.0）的 `netpulse mcp` 子命令，直接向 Claude Code、Cursor、Antigravity 等 AI 客户端开放 11 项严格只读网络诊断与离线分析工具（`netpulse_ping` / `netpulse_tcping` / `netpulse_trace` / `netpulse_tls_inspect` / `netpulse_http_timing` / `netpulse_subnet_calc` / `netpulse_mac_convert` / `netpulse_config_lint` / `netpulse_shark_inspect` / `netpulse_log_filter` / `netpulse_routes_ports`）；
  - 严格安全隔离：绝不监听网络端口、绝不暴露密码库凭据、SSH/串口执行或任何写操作，HTTP 仅允许 `GET/HEAD`，配置体检返回片段自动脱敏；设置页提供「复制给 AI 的自动配置指令」与 `mcpServers` JSON 一键复制。
- **跨平台「活跃网络连接与端口排查」页签（`routes_ports.rs` + `SysInfoPage.tsx`）**：
  - 在「本机网络与 IP 方案」新增「活跃连接」页签，跨 Windows（`netstat -ano` + `tasklist`）、macOS（`lsof -nP -iTCP`）与 Linux（`ss -tunap`）实时枚举并展示本地/远端端点、TCP 状态筛选（`ESTABLISHED` / `CLOSE_WAIT` / `TIME_WAIT` / `SYN`）、PID/进程名与 3 秒静默自动刷新，支持对远端公网/内网 IP 一键跳转 Ping 诊断或归属地查询。
- **实时表悬停 / 按住 `Ctrl` 冻结显示（`useLiveTablePause.ts`）**：
  - 在「活跃连接」、「实时 MTR 逐跳统计表」、「NetPulse Shark 实时抓包列表」与「Syslog 实时日志流」统一接入悬停与按住 `Ctrl` 冻结视图机制：鼠标悬停或按住 `Ctrl` 时行位置立即静止便于点选复制，后台采集与统计不丢包、松开后即时同步最新数据。
- **高频快捷键与独立双语隐私说明（`PRIVACY.md`）**：
  - 工作台新增 `Ctrl+Tab` / `Ctrl+Shift+Tab` 循环切换已打开标签页，并在设置页新增「快捷键速查」卡片；
  - 新增中英双语 [PRIVACY.md](PRIVACY.md) 明确零遥测、凭据隔离、MCP 只读边界与全部可选联网请求清单；Android `versionCode` 升级至 `3000140`。

## v3.3.0 — 2026-12-28

### 中 / 英双语国际化支持、紧凑 NOC 界面密度模式与英文文档 `README_EN.md`
- **零依赖中 / 英双语切换（`src/utils/i18n.ts` + `AppContext` + 核心页面）**：
  - 完整覆盖侧边栏、移动端底栏、顶栏、网络概览、工具箱 6 大模块与全部 47 项工具卡片、扩展中心及设置页的中英双语即时切换（持久化至本地并同步更新 `<html lang>`）；支持在「设置与更新」或桌面侧栏底部一键切中/英，并配套单元测试强制保证 100% 词条覆盖无遗漏。
- **紧凑监控界面密度模式（`data-density="compact"`）**：
  - 在「设置与更新」新增「界面密度：标准舒适 / 紧凑监控」切换，缩小卡片、导航项与表格内边距，方便笔记本小屏与 NOC 监控大屏同屏展示更多实时信息。
- **完善英文社区文档与自动化回归校验**：
  - 新增原生英文版 [README_EN.md](README_EN.md) 并与中文 [README.md](README.md) 顶部互链；
  - 扩展 `scripts/layout-check.mjs` 自动化守卫，新增「切换 English + 紧凑模式零溢出」实时渲染断言；Android `versionCode` 升级至 `3000130`。

## v3.2.0 — 2026-12-27

### 首屏打包瘦身（主入口按需拆分）与官方文本编辑器双栏分屏 / 实时逐行 Diff 合并
- **首屏冷启动体积大幅瘦身（`App.tsx` + `Layout.tsx` + `vite.config.ts`）**：
  - 将 `ProbePage`、`ToolboxPage`、`SettingsPage`、`ExtensionsPage`、`PluginRunnerPage`、`DesktopPage`、`NewTabPage` 与 `CommandPalette`（`Ctrl+K` 面板）全部切换为按需懒加载，仅保留首屏「网络概览」同步直出；
  - 将 `@dnd-kit/*`、`@floating-ui/react + sonner + cmdk`、`@codemirror/*` 与 `@xterm/*` 拆分为独立可长效缓存的供应商分包，显著降低移动端 WebView 与纯静态 Web 首次加载解析耗时。
- **官方文本与配置编辑器升级（`TextEditorPage.tsx`）**：
  - **双栏分屏编辑（「分屏」）**：支持左右双独立 CodeMirror 6 实例对照修改两个打开的文档标签；仅打开单个文档时一键自动生成可编辑右栏对比副本，窄屏下自动纵向堆叠不溢出；
  - **编辑器内多标签实时对比与逐行合并（「实时对比」）**：实时高亮左右标签的新增/删除/修改行并统计变更数，支持单行 `←`（右→左采纳）与 `→`（左→右同步）原地合并，以及一键交换左右或切回分屏继续编辑。
- **自动化布局守卫扩展（`scripts/layout-check.mjs`）**：
  - 新增桌面端文本编辑器「分屏双实例渲染 + 实时对比模式」自动巡检与零横向溢出断言；Android `versionCode` 升级至 `3000120`。

## v3.1.0 — 2026-12-27

### 扩展平台 Phase 2、首批官方实用 `.nppkg` 扩展、CLI 规则包互通与移动端深度打磨
（包含未单独发版的 `v3.0.2` 全部移动端增强并修复了其 Android Kotlin 字符串转义问题）
- **首批 4 款官方实用 `.nppkg` 扩展正式上架在线扩展源（`extensions-official/` + `docs/extensions/` + `docs/plugins-registry.json`）**：
  - **多厂商 ACL 策略双向互转助手（`com.netpulse.ext.acl-converter`）**：支持 Cisco IOS / 华为 VRP / 华三 Comware 扩展 ACL 自动识别与互转（处理 `host`、通配符、端口/端口范围、规则号步长），一键送入体检 Lint、对比 Diff 与终端慢发；
  - **IPAM 子网规划与割接分表生成器（`com.netpulse.ext.ipam-planner`）**：按总网段与业务 VLAN 需求自动无重叠 VLSM 分配，一键复制 Markdown 割接表、CSV 及送入终端批量生成 Vlanif 脚本；
  - **机房跳纤标签与工单核对卡（`com.netpulse.ext.cutover-label`）**：支持 Excel/TSV 粘贴批量生成高对比度可打印 SVG 跳纤标签与 Markdown 割接核对表；
  - **多节点快捷拨测卡片（`com.netpulse.sample.quick-probe`）**：打包为真实可校验 `.nppkg`，配套 `npm run build:plugins` 确定性打包与 SHA-256 清单生成脚本。
- **扩展平台 Phase 2 能力升级（`ExtensionsPage` + `PluginHostFrame` + `pluginSdk.ts` + `plugins.rs`）**：
  - 扩展中心新增 **SemVer 版本比对与一键更新检测**：自动识别本地已装扩展与远端扩展源的版本差异，在「已安装与官方扩展」与「在线扩展源」直接展示「发现新版 vX.Y.Z」与一键升级按钮；
  - 沙盒 `window.netpulse` SDK 升级至 **v2**，新增 `net:tcping`（`window.netpulse.net.tcping`）与 `net:tls`（`window.netpulse.net.tlsInspect`）两项最小权限网络能力。
- **GUI 与无头 CLI / CI 声明式规则包互通（`config_lint.rs` + `netpulse-cli`）**：
  - `netpulse lint <cfg>` 现自动加载本机已启用的零代码规则扩展（可用 `--no-plugins` 关闭），并新增 `--rules-file <rules.json>` 参数，允许团队在本地 GUI 与无头 CI 流水线中复用同一份合规规则包。
- **移动端深度打磨、Android 原生网络信息桥接与自动化布局守卫（合入 `v3.0.2` 改动）**：
  - Android 原生 `NetPulseAndroid.getNetworkInfoJson()` 读取真实默认网关、DNS、系统代理与 Wi-Fi 信号/频段/协商速率（并修复 Kotlin 字符串引号转义确保 Android APK 绿灯构建，Android `versionCode: 3000110`）；
  - 移动端「工具箱」首屏新增扩展中心/文本编辑器快捷入口、自动折叠桌面专属入口、新增 SSH/Telnet 触屏虚拟按键条、窄屏两行探测输入栏与默认单栏配置对比，并接入无头 Chrome 19 路由自动化布局回归守卫（`npm run test:layout`）。

## v3.0.2 — 2026-12-27（已并入 v3.1.0 发布）

### 移动端深度打磨、Android 原生网关/DNS/Wi-Fi 桥接、终端触屏按键条与自动化布局回归守卫
- **Android 原生网络信息桥接（`MainActivity.kt` + `mobileBridge.ts` + `nativeBridge.ts`）**：
  - 在 `NetPulseAndroid` 桥接中新增 `getNetworkInfoJson()`，通过 Android `ConnectivityManager.getLinkProperties()` 与 `WifiManager` 读取真实 **默认网关、DNS 服务器、系统代理、当前网卡与 Wi-Fi 信号/频段/协商速率**，解决 Android 10+ 下概览页默认网关显示 `—` 的问题，并自动融合到「网络概览」「本机网络信息」与「Wi-Fi 链路分析」。
- **桌面原生与移动原生能力清晰分层（`isMobileNative()`）**：
  - 移动端「工具箱」首屏新增一键直达 **「扩展中心」** 与 **「文本编辑器」** 的快捷入口；
  - 在手机端自动隐藏仅桌面端可用的「串口 Console」「本地 Shell」「Npcap/BPF 本机网卡抓包」「网卡 IP 方案切换」与「托盘驻留」入口，界面更聚焦清爽。
- **手机端高频运维体验优化**：
  - **SSH / Telnet 终端触屏虚拟按键条（`TerminalPage`）**：移动端会话底部新增可横滑虚拟快捷栏（`Esc`、`Tab`、`Ctrl+C/D/Z/L`、方向键、`|`、`/`、`-`、`~`、`↵`），手机机房应急排障不再缺按键；
  - **连通诊断窄屏输入栏（`ProbePage`）**：`<= 640px` 屏幕下目标输入框自动独占第一行全宽，避免长域名/URL 被挤压截断；
  - **配置对比窄屏默认单栏（`ConfigDiffPage`）**：`<= 640px` 自动以 Unified 单栏模式展开，显式切换并排双栏时亦支持流畅横向滚动不挤字。
- **零依赖自动化布局回归守卫接入 CI（`scripts/layout-check.mjs` + `ci-v3.yml`）**：
  - 新增 `npm run test:layout`，使用无头 Chrome (CDP) 同时巡检 **手机 `360×800`（触屏仿真）** 与 **桌面 `1280×820`** 共 19 个核心视图，自动校验零横向溢出、顶栏按钮零裁切、工具标题零挤压、分段按钮零越界、浅/深色主题切换及零触屏残留 Tooltip，并接入 GitHub Actions 每次构建强制拦截；Android `versionCode` 升级至 `3000102`。

## v3.0.1 — 2026-12-27

### 移动端窄屏排版全面修复与 Android 系统状态栏浅/深色自适应
- **修复工具箱模块页在手机端功能名称被挤压不可见（`ToolboxPage` + `global.css`）**：
  - 将工具卡片重构为防挤压双行头部布局（首行图标 + 运行模式徽章与固定按钮，次行全宽加粗工具名称 + 描述），并在 `<= 640px` 手机屏幕自动切换为单列全宽卡片，彻底消除功能名称被挤成单字或裁切的问题。
- **修复连通诊断 4 项分段栏「路由追踪 / MTR」超出边框（`global.css`）**：
  - `.seg-3.seg-4` 在窄屏（`<= 640px`）自动折叠为对称 2×2 网格，并为分段按钮与 `.chip` 胶囊补充防溢出与防折字保护，确保所有按钮完整收敛在容器边框内。
- **修复移动端顶栏主题切换按钮被右边界裁切及触屏悬浮提示残留遮挡（`global.css` + `Tooltip.tsx`）**：
  - 修正移动端样式层叠顺序，消除 `.search-trigger-compact` 的 `176px` 宽度覆盖导致右侧图标被顶出屏幕边缘的问题，并恢复移动端页面标题显示；
  - 在触屏设备上自动禁用点击触发的悬浮 Tooltip（仅桌面鼠标悬停与键盘焦点显示），避免点击切换主题时黑色提示框遮挡相邻按钮。
- **修复 Android 浅色主题下系统状态栏图标白底白字看不清（`MainActivity.kt` + `themes.xml` + `AppContext` + `index.html`）**：
  - 在 Android `themes.xml` 默认启用 `android:windowLightStatusBar` 与浅色系统栏背景，并在 `MainActivity.kt` 新增 `NetPulseAndroid.setSystemBarTheme(isDark)` 桥接接口（调用 `WindowCompat.getInsetsController` 实时同步状态栏与导航栏明暗图标及配色，兼顾 Android 7–16 与主流国产 ROM），随浅/深色主题切换实时生效；同步动态更新 `<meta name="theme-color">`，Android `versionCode` 升级至 `3000101`。

## v3.0.0 — 2026-12-27

### NetPulse v3.0 正式发布：Rust + Tauri v2 五端同源架构、模块化扩展平台与官方文本编辑器

历经 22 个 Alpha 迭代验证，**NetPulse v3.0.0 正式版**现已发布，全面转向 **Rust (`netpulse-core`) + Tauri v2 + 统一 React 18 / TypeScript 前端**，同源构建 5 端图形客户端、纯静态 Web 版与独立无头 CLI / TUI。

#### v3.0.0 正式版全新亮点（相对 `alpha.21` 新增与修复）
- **全新模块化扩展平台（插件系统 Phase 1）**：
  - **Rust 扩展运行时（`crates/netpulse-core/src/plugins.rs`）**：支持 `schemaVersion: 1` 清单校验、`.nppkg`（ZIP）安全解包（防 Zip-Slip、拒符号链接、体积与文件数上限、可选 SHA-256 核验）、相对静态资源安全内联、每扩展独立隔离 KV 存储（2 MB 上限）、企业内网私有 `registry.json` 在线源拉取与本地目录挂载热重载调试。
  - **前端扩展中心与沙盒宿主（`ExtensionsPage` + `PluginHostFrame` + `pluginSdk.ts`）**：左侧新增「扩展中心」（已安装与官方扩展 / 在线扩展源 / 离线导入与开发调试 / 零代码创建规则包），第三方 UI 扩展运行于受限 `<iframe>` 并通过 `window.netpulse` SDK 与宿主权限网关通信（永久隔离底层 IPC 与加密凭据保险箱；文件读写采用不透明句柄机制）；内置可运行沙盒示例扩展与一键导出 `.nppkg` 模板，并提供 [扩展开发指南](docs/plugin-development.md)。
  - **零代码声明式规则扩展与官方规则包**：内置 **「政企与等保加固规则包」**（`com.netpulse.rules.enterprise-baseline`），启用后自动向「配置规范体检 Lint」注入 5 条等保基线规则、向「批量配置生成」注入 2 套安全加固模板。
- **官方旗舰扩展：高级文本与配置编辑器（`com.netpulse.text-editor`）**：
  - 基于 **CodeMirror 6** 实现多标签原地编辑与草稿自动持久化、`Alt+拖拽` 矩形列块选择、`Ctrl+D` 多光标编辑、缩进与花括号配置块折叠、行号区书签星标与 `F2` 跳转、普通/通配符/正则（支持 `$1` 捕获组）查找替换与匹配行一键标为书签、列插入递增序号、可撤销文本变换及多厂商网络配置 / JSON / YAML / INI / Shell 语法高亮；
  - 配套 Rust 原生安全文本读写与跨平台系统文件对话框（`log_reader.rs`，最大 32 MB，自动识别并保留 UTF-8 / UTF-8 BOM / GBK / UTF-16 与 LF / CRLF 原子写回），超 32 MB 文件一键无缝移交「配置与大日志工作台」流式查看，并一键联动「体检 Lint」「对比 Diff」「终端慢发」。
- **视觉排版、时区与隐私细节完善**：
  - 升级全局 `.stack` 容器布局与嵌套卡片阴影去重，彻底消除设置页「应用内更新」卡片重叠问题；
  - 重构「批量配置生成」为 4×2 规整参数网格、顶底严格对齐的模板与实时高亮预览区及底栏单行联动工具条；
  - 统一「世界时间」城市卡片四层基线对齐，将非标准时区 `Europe/Frankfurt` 修正为 `Europe/Berlin`（`UTC+01:00`）并自动迁移历史缓存；
  - 修复全局隐私脱敏模式下首页右上角 ASN 徽章仍显示真实编号的问题（现脱敏为 `AS****`），并清理全站文档、界面与 CLI 中的开发内部术语；
  - 更新全套 `v3.0.0` 正式版文档与 6 张全新产品界面截图，Android 正式版升级至 `versionCode: 3000100` 确保从任意 Alpha 版本平滑覆盖升级。

#### v3.0 架构与核心能力汇总
- **五端 GUI + 纯静态 Web + 独立 CLI/TUI 同源发布**：Windows 绿色单文件 `.exe` / NSIS、macOS Apple Silicon `.app`、Linux `.deb` / `.tar.gz`、Android 正式签名 `.apk`、iOS `.ipa` 以及 4 平台静态无头 `netpulse-cli`（含 9 页签全屏 `netpulse tui`）。
- **48 项内置网络与运维工具**：覆盖连通诊断（ICMP Payload/TTL、TCPing、多 Ping 对比墙与声效告警、并发 MTR）、NetPulse Shark 抓包分析与发包回放、全协议运维终端（SSH/SFTP/隧道/Telnet/串口）、Argon2id + AES-256-GCM 加密凭据保险箱、配置与大日志工作台、割接时钟、桌面系统托盘后台掉线监控与双源 SHA-256 断点续传应用内自更新。

## v3.0.0-alpha.22 — 2026-12-27

### 全局容器布局修复、批配与世界时间视觉对齐、法兰克福时区修正与全站文案精简
- **全局 `.stack` 布局引擎修复与套娃卡片去重投影（`global.css` + `SettingsPage`）**：
  - 将 `.stack` 从块级 `margin-top` 正式升级为标准 `display: flex; flex-direction: column; gap: 14px; min-width: 0;`，彻底解决设置页「应用内更新」内层版本卡片与上方输入行紧贴重叠的问题，并使全站 40 余处自定义 `gap` 生效；同时全局增加 `.card .card { box-shadow: none; }` 消除嵌套卡片双重阴影。
- **重构「批量配置生成」页面排版（`LogWorkbenchPage`）**：
  - 顶部模式切换与常用预设分层整理；8 项序号 / VLAN / IP 参数升级为 4×2 规整等宽网格；左右「配置模板」与「实时预览」严格顶底对齐（等高单行标题栏 + 一致高度编辑/预览框），将联动输出按钮收拢至底栏单行工具条。
- **修复「世界时间」卡片基线对齐与法兰克福时区错误（`CutoverClockPage` + `ClockContext` + `tui.rs`）**：
  - 城市卡片固定为四层单行布局（左侧 IANA 时区 + 右侧 `UTC±HH:MM` 强制不换行），同行所有大号等宽时间严格对齐同一水平基线，放宽跨区换算输入框防止文字裁切；
  - 将非标准 IANA 标识 `Europe/Frankfurt` 修正为 `Europe/Berlin`（`UTC+01:00`），并自动迁移本地历史缓存中的旧条目，同步修正 TUI 提示示例。
- **全站文案去 AI 味与底层行话清理（`mtr.rs` + `mtrAnalysis.ts` + 前端全站 + CLI）**：
  - 替换 MTR 探测引擎内部术语（`Win32 IcmpSendEcho (免权并发)` → `ICMP 并发探测`）及工作台、Shark、设置页、保险箱、CLI 帮助中的竞品名与开发行话，整体文案更克制专业。

## v3.0.0-alpha.21 — 2026-12-25

### 自更新防卡死与断点续传、加密凭据保险箱、桌面托盘通知、Shark 科来时序/发包/回放、大日志正则转码与 CLI/TUI 全面补齐
- **彻底修复应用内更新中断后二次下载卡死（`crates/netpulse-core/src/updater.rs` + `SettingsPage` + E2E 测试）**：
  - 引入全局下载代次与「取消下载」按钮、严格超时保护（摘要 5s/15s、建连 20s、单块停滞 20s）、每次重试新建 `Connection: close` 连接、**HTTP `Range` (`206 Partial Content`) 断点续传**与**已校验完整缓存秒级复用**，并新增跨平台中文/括号路径原子替换与回滚集成测试（`updater_e2e.rs`）接入 Windows CI。
- **修复 Android 端外部链接/下载无响应并实现应用内直装 APK（`MainActivity.kt` + `AppContext` + `nativeBridge.ts` + `SettingsPage` + `updater.rs`）**：
  - 在 Android `MainActivity` 注入 `NetPulseAndroid` 原生桥接（`Intent.ACTION_VIEW` 外链直跳系统浏览器 + `FileProvider` 一键唤起系统安装器）与 `WebView.setDownloadListener` 兜底，补齐 `REQUEST_INSTALL_PACKAGES`、Android 11+ `<queries>`、缓存 `file_paths.xml` 与 R8/ProGuard 保留规则；
  - Tauri 启动阶段向移动端注入真实可写应用缓存目录（`app_cache_dir()/updates`），并在前端全局捕获拦截全站外链，Android 端现支持「应用内代理/镜像断点下载 + 二次 SHA-256 校验后直接安装 APK」与「跳转系统外部浏览器下载/查看 Release」双路径（含复制链接兜底）。
- **本地加密凭据保险箱 Vault（`crates/netpulse-core/src/vault.rs` + `AssetsPage` + `TerminalPage`）**：
  - 基于 **Argon2id + AES-256-GCM (`ring`)** 的本地加密凭据库（`.npv`），支持空闲自动锁库、无损修改主密码、加密跨机导入合并，以及 **纯内存一次性交接一键直连运维终端**（绝不写入本地明文存储）。
- **桌面系统托盘驻留 & OS 原生弹窗通知（`src-tauri/src/lib.rs` + `AppContext` + `MonitorPage` + `SettingsPage`）**：
  - 新增桌面系统托盘图标与动态监控状态菜单、可选「关闭主窗口时最小化到托盘继续后台监控」，以及掉线/恢复时的 OS 原生系统通知与任务栏/Dock 提醒（零 PowerShell，移动端自动隔离）。
- **NetPulse Shark 科来式全链路升级（`shark.rs` + `sharkFilter.ts` + `packetBuilder.ts` + `SharkPage`）**：
  - 动态加载 `pcap_sendpacket` 支持真实网卡 L2 发包与离线 **PCAP 流量回放（Packet Player，支持 0.5x–极速与循环）**；
  - 新增 **SVG 左右双端 TCP 交互时序梯形图**（拆分网络传输 vs 服务端处理耗时占比）、**实抓报文一键克隆进构造器修改重发**、**ARP 冲突/HTTP 5xx/明文管理协议**专家规则及**单文件离线 HTML 图文诊断报告导出**。
- **配置与大日志工作台全闭环 + Hex 乱码标注修复（`log_reader.rs` + `LogWorkbenchPage` + `ConfigDiffPage` + `AssetsPage`）**：
  - 接入 Tauri v2 原生系统文件拖拽（多 GB 零内存直读）与「近期终端日志」快捷载入；
  - 新增 **OR / AND / 通配符 (`*?^$`) / 完整正则 (Rust `regex`)** + **±2/±5 上下文行**流式过滤，新增 **流式编码转换另存（GBK ↔ UTF-8 / UTF-8 BOM / UTF-16 LE + LF/CRLF）**；
  - 打通一键 **「送入体检 Lint」「送入对比 Diff」「送入终端慢发」** 闭环，并将多厂商配置语法高亮全站复用到 Diff 与资产快照视图；
  - 修复 Hex 编码预览中 UTF-8 字节按 GBK 强解易被误认为乱码的展示问题并优化 ASCII 列宽避免裁切。
- **连通诊断 & 后台监控增强（`ping.rs` + `ProbePage` + `MonitorPage` + `audioCue.ts`）**：
  - ICMP Ping 新增自定义 **包大小（64/512/1400/1472 B）** 与 **TTL**；多 Ping 新增 **多目标同屏延迟叠加折线图** 与 **从资产台账一键导入**；
  - Ping 与后台监控新增 **Web Audio 声效告警**、可选 **TTS 语音播报**，以及延迟图表一键导出 **PNG / SVG**。
- **无头 CLI & 全屏 TUI 全面扩展（`crates/netpulse-core/src/config_lint.rs` + `crates/netpulse-cli`）**：
  - `netpulse ping` 新增 `-s/--size`、`--ttl`；新增 `netpulse log { open | lines | filter | convert | hex }`、`netpulse lint <cfg>`（支持 `--fail-below` CI 门禁）与 `netpulse shark inspect <pcap>`；
  - `netpulse tui` 扩充至 9 页签，新增 **`[8] 多Ping` 红绿灯墙** 与 **`[9] 大日志` 流式检索**。

## v3.0.0-alpha.20 — 2026-12-25

### 融合科来、千月网络助手、EverEdit 与 UltraEdit 核心高频运维能力
- **配置与大日志工作台（新增）**：Rust 流式大文件检查点索引（秒开数 GB 日志、自动识别 GBK / UTF-8 / UTF-16）、书签与缩进配置块抽取、多厂商语法高亮、序号/Excel 表格批量配置生成、文本清洗流水线（去 ANSI/More/排序/去重/切列）与 Hex 实时编码预览。
- **NetPulse Shark 科来式诊断与报文构造器**：内置专家体检评分、TCP 零窗口/重传/RST/DNS 异常诊断、通信热力矩阵、会话流时序分析与标准以太网/VLAN/ARP/ICMP/TCP/UDP/DNS 报文构造与 `.pcap` 导出。
- **千月风格运维效率升级**：多 Ping 红绿灯状态墙与机房声效播报、网卡 IP 方案管理（静态/DHCP 一键切换）、子网路由冲突体检 / CIDR 差集 / 批量 IPv4 ACL 模板生成。

## v2.11.3 — 2026-12-22

### 重构 Windows 原生 C++ 自更新引擎（彻底告别 PowerShell）、纯 Dart 解压与全平台缓存自动清理
- **彻底重构 Windows 自动更新：原生 Win32 C++ 更新引擎 + 纯 Dart ZIP 解压（零 PowerShell / 零脚本）**：
  - 根因定位：此前通过 `powershell.exe -WindowStyle Hidden -ExecutionPolicy Bypass` 脱离运行更新脚本，易被 Windows Defender / 火绒 / 360 等安全软件按高危脚本特征拦截，且受 Dart `ProcessStartMode.detached` 脱离限制，导致脚本在主程序退出后无法执行。
  - 修复方案（借鉴 `Koimsurai/Arke` 并针对 Flutter 多文件包优化）：
    - 新增纯 Dart ZIP 解压器（支持 STORE / DEFLATE、严格 Zip-Slip 与 512 MB 防炸弹校验），解压过程**零 PowerShell、零浏览器 `Zone.Identifier` 标记**。
    - 将 Windows 更新缓存目录迁至 `%LOCALAPPDATA%\NetPulse\updates`（避开 `%TEMP%` 高敏拦截区）。
    - 在 `windows/runner/win_updater.cpp` 中实现纯 Win32 UTF-16 原生更新模式（`netpulse.exe --np-apply-update <job>`），通过原生 `CreateProcessW`（带 `CREATE_BREAKAWAY_FROM_JOB`）脱离拉起，全程原生 `OpenProcess`、`CreateFileW` 锁释放轮询与 `CopyFileW` 重试覆盖；主程序**先在 3 秒内握手确认原生更新器已启动才退出**，彻底杜绝静默消失。
    - 应用内更新完成后文件不带浏览器 `Zone.Identifier`（Mark of the Web），后续版本通过应用内更新不会反复触发 Windows SmartScreen 蓝屏认证。
- **全平台更新缓存与安装包自动清理策略**：
  - **更新成功**：Windows 原生更新器立即删除 `.zip` 与 `backup`，新启动进程后台清理 `stage_*`；macOS 同步清空暂存与 `.zip`；Android / 桌面端每次冷启动运行 `UpdateService.cleanupStaleUpdateArtifacts()`，自动删除版本 `<= 当前版本` 的旧安装包（含升级后不再需要的 74 MB Android APK）。
  - **更新失败**：若为校验/安全失败立即删除损坏包；若校验通过但安装失败，立即清理 38 MB 临时解压目录并**保留已校验安装包 7 天**供手动覆盖免重下，超期或升级成功后自动清理。
- **IP / MAC 换算新增华为 / 华三 4-4-4 短横线格式（同步至 Web 端）**：
  - 支持直接输出并一键复制 `0835-712e-4913`（`xxxx-xxxx-xxxx` 华为 VRP / 华三 Comware 常用短横线格式），命令面板与输入框同样无缝解析。
- **端到端实机验证**：新增 `test/v2_11_3_native_windows_updater_test.dart` 与 GitHub Actions `windows-latest` 已编译 `netpulse.exe` 真实端到端测试（中文/中括号路径、成功自动清理与异常退出自动回滚）；全量 **263 / 263** 项测试通过、`flutter analyze` 零问题；Android 延续固定 RSA-4096 正式签名（`versionCode` `26 → 27`）。

## v2.11.2 — 2026-12-22

### 修复 Android 移动网络更新解析失败（`release-assets.githubusercontent.com`）、接入 Android 系统代理与 OEM 安装器兼容
- **接入 GitHub Releases API 官方服务端 SHA-256 摘要，彻底打通国内网络镜像更新链路**：
  - 根因定位：国内 5G / 运营商 DNS 常屏蔽 GitHub 附件 CDN `release-assets.githubusercontent.com`（`SocketException: Failed host lookup ... errno = 7`），而 `api.github.com` 仍可直连；此前下载校验强依赖 `release-assets.githubusercontent.com` 拉取 `SHA256SUMS.txt`，导致即便用户已配置 HTTPS 加速镜像也在第一步即报错。
  - 修复方案：`parseReleaseJson` 解析官方 `api.github.com` 资产自带的服务端 `digest: "sha256:..."`；使用加速镜像或 `SHA256SUMS.txt` 不可达时自动回退至该官方 API 摘要（两者均可达时执行交叉一致性校验），并继续走 `api.github.com` 完成 SLSA 构建溯源核验，安全校验零降级。
- **Android 系统代理自动识别与 OEM APK 安装器增强**：
  - 在 `MainActivity.kt` 新增 `getSystemProxy` 原生通道（读取 `ConnectivityManager.defaultProxy` 及系统属性），接入 `SystemInfoService.readSystemProxy()`，使 Android 端「跟随系统代理」在应用更新、站点连通性测试、API 调试与 DNS 诊断中真实生效。
  - 调起 Android 系统 APK 安装器时补充 `ClipData.newRawUri` 与 `AndroidManifest.xml` `<queries>` 安装器声明，提升 HyperOS / HarmonyOS / ColorOS 等国产 ROM 兼容性；首次跳转「允许安装未知应用」权限设置时不再清空已下载的校验包。
- **可读性更强的网络诊断提示与一键展开配置**：
  - 将 `release-assets.githubusercontent.com` DNS 解析失败、连接超时、TLS 重置等原始英文异常转为清晰中文引导，并在错误横幅内提供一键 **「配置代理 / 加速镜像」** 按钮；同时修复取消下载时误带 `Bad state:` 前缀的小问题。
- **测试覆盖**：新增 `test/v2_11_2_android_updater_test.dart`，全量 **259 / 259** 项测试通过、`flutter analyze` 零问题；Android 延续固定 RSA-4096 正式签名（`versionCode` `25 → 26`）。

## v2.11.1 — 2026-12-22

### 修复 Windows 应用内「立即替换并重启」更新失败与静默退出问题
- **彻底修复 Windows 中文路径 / 非 ASCII 目录更新脚本解析失败**：
  - 根因定位：此前 `apply_update.ps1` 以无 BOM UTF-8 落盘，Windows PowerShell 5.1 在中文系统下默认按本地 ANSI（GBK / CP936）读取无 BOM 脚本，导致用户名或安装目录包含中文字符时路径乱码或语法中断，应用退出后既未替换文件也未重启。
  - 修复方案：`apply_update.ps1` 强制以 **UTF-8 with BOM (`EF BB BF`) + CRLF** 写入，并通过 `powershell.exe -EncodedCommand`（UTF-16LE Base64）与 `[WildcardPattern]::Escape` 调起，彻底绕过 Windows 命令行空格、引号、中括号 `[ ]` 与代码页解析缺陷。
- **消除父目录权限限制、PowerShell 5.1 `Copy-Item` 目录冲突与文件锁竞态**：
  - 将更新备份目录从安装目录同级 `$target.bak.<pid>` 迁至临时暂存区 `$stageRoot\backup`，无需应用父目录写权限且绝不残留 `.bak` 文件夹。
  - 替换原通配符 `Copy-Item -Path ... -Recurse` 为纯 .NET `Copy-TreeWithRetry` / `Copy-FileWithRetry` + `Wait-FilesUnlocked` 独占锁释放轮询（最长等待 15 秒并自动清除只读属性、单文件最多 16 次重试），彻底避免退出瞬间 Defender / 资源管理器短暂占用 `netpulse.exe` 或 `flutter_windows.dll` 导致覆盖失败；ZIP 解压升级为 .NET `ZipFile::ExtractToDirectory`（保留 `Expand-Archive -LiteralPath` 回退）。
- **增强自动回滚与更新诊断可见性**：
  - 修复 `Invoke-Rollback` 中回滚复制异常会跳过 `Start-Process` 的缺陷，确保任何回滚分支都会携带 `-WorkingDirectory` 与 `-WindowStyle Normal` 尝试拉起应用；同时保留已校验更新包不误删。
  - 新增 `%TEMP%\netpulse_updates\last_update.log` 结构化更新日志；若上次自动更新失败或被安全软件拦截，再次打开 **设置 → 应用更新** 时会显示具体原因并提供一键「打开更新目录」。
- **实机验证与测试覆盖**：新增 `test/v2_11_1_windows_updater_test.dart`（含 CI `windows-latest` 实机 PowerShell 5.1 AST 语法解析、中文/括号路径执行与解压端到端验证）；Android 延续固定 RSA-4096 正式签名（`versionCode` `24 → 25`）。

## v2.11.0 — 2026-12-22

### SNMPv3 USM 加密认证、全局后台掉线监控、凭据库异步改密与自动锁库、API 调试与全量备份升级
- **纯 Dart SNMPv3 USM 全面支持（零新增依赖）**：
  - 新增 RFC 3412 / 3414 / 3826 / 7860 完整 SNMPv3 USM 引擎自动发现与协议栈，支持 `noAuthNoPriv`、`authNoPriv`（MD5 / SHA-1 / SHA-256）与 `authPriv`（AES-128-CFB 加密），自动处理时间窗同步与 64 位 `ifXTable` 采集；所有认证/加密口令严格仅存会话内存不落盘。
- **全局后台掉线监控与多通道告警（升级）**：
  - 将「定时掉线监控」升级为由 `AppController` 托管的全局后台服务 `MonitorService`，切换任意页面或使用终端期间持续巡检不中断，桌面端顶栏实时展示后台监控/掉线告警状态胶囊。
  - 新增告警日志持久化（最多 100 条）与脱敏 CSV 导出、桌面端原生系统通知（零额外插件），以及自动适配 **飞书 / 钉钉 / 企业微信 / 通用 JSON** 的 Webhook 告警推送（Webhook 地址解锁凭据库时加密保存）。
- **加密凭据库性能与安全加固**：
  - 10 万次 PBKDF2-HMAC-SHA256 密钥派生迁入后台 Isolate 异步执行，彻底消除解锁界面卡顿；新增可配置 **空闲自动锁定超时**（5 / 15 / 30 / 60 分钟 / 永不）与 **无损修改主密码**（校验旧密码、生成新盐并原子重加密全部 AES 配置快照，异常自动回滚）。
- **API 调试台、局域网扫描、配置体检与全量备份升级**：
  - **API 调试台**：接入系统代理 / 直连 / 手动 HTTP 代理切换、可选忽略自签 TLS 开关、`multipart/form-data` 表单与附件上传（≤ 20 MB）及 **cURL 命令一键解析导入**。
  - **局域网扫描**：阶段 3 并发合并 mDNS / SSDP 服务发现，自动补全 `.local` 主机名、开放服务端口与设备图标推断（显著改善 Android/iOS 无 MAC 场景识别率）。
  - **配置安全体检 Lint（同步至 Web `v1.4.0`）**：扩展识别 **华为 USG、华三 SecPath、山石 StoneOS、深信服 AF** 四大国产防火墙，新增 `FW-001`（`any → any permit` 全放行策略）、`FW-002`（非信任区/明文管理口暴露）、`FW-003`（放行策略未开会话日志）规则（基线规则 17 → 20 项）。
  - **全量配置备份 v3**：设置页备份升级为 v3 格式（兼容 v1/v2），可一次性打包导出/恢复设备资产台账、无密钥终端会话、快捷按钮、高亮规则、SSL 批量巡检清单、Socket 模板、自定义配方与自定义 CLI。
- **架构优化与测试覆盖**：
  - 隔离 `MaterialApp` 根节点仅响应主题变化，实现 6 大主页面按需懒加载挂载，并将 4,468 行终端工作台拆分为 4 个内聚模块；清理 `.github/workflows` 残留异常目录并同步双端文档。
  - 新增 14 项 `audit_improvements_test.dart` 专项回归测试（全量 **`251 / 251`** 项测试通过、`flutter analyze` 零问题）；Android 延续固定 RSA-4096 正式签名（`versionCode` `23 → 24`）。

## v2.10.1 — 2026-12-21

### 修复检查更新连接异常、全局统一按钮尺寸对齐与站点连通性系统代理升级
- **彻底修复「无法连接 GitHub 检查更新：FormatException: Filter error, bad data」**：
  - 根因定位：Dart `HttpClient` 开启 `autoUncompress = true` 时会自动解压响应流为明文 JSON，但响应头仍保留原始 `Content-Encoding: gzip`；`UpdateService.decodeHttpTextBytes` 此前仅凭响应头再次调用 `gzip.decoder`，导致对已解压的明文 JSON 二次解压报错。
  - 修复方案：改为严格依据 RFC 1952 `0x1F 0x8B` gzip 魔数与 RFC 1950 zlib 头判断是否真正仍处于压缩态，兼容 `autoUncompress = true / false` 两种场景且保留防 gzip 炸弹上限校验。
- **全局核查并统一全仓按钮与下拉框尺寸对齐**：
  - 优化 `NpCtaButton` 与 `NpGhostButton` 高度档位自适应字号、图标与内边距比例（`height >= 38` 自动与主按钮视觉等重，`height <= 34` 紧凑对齐）。
  - 全面排查并修复全仓 **14 个页面、19 处** 同排按钮/下拉框高度不一致问题（涵盖站点连通性测试、连通性诊断、定时掉线监控、资产台账、打流中心、网段矩阵、SNMP、测速、SSL 巡检、HTTP 诊断、Socket 调试、配置快照、Syslog、TWAMP 与编解码配方）。
- **站点 / AI 连通性测试新增「系统代理」默认模式与四种网络模式说明**：
  - 新增并默认启用 **「系统代理」** 模式，自动读取 Windows 注册表 / macOS `scutil` 系统代理（支持 HTTP / SOCKS5）及环境变量，解决开启系统代理型 VPN 时测试海外站点却直连失败的困惑。
  - 将原「当前网络」更名为更明确的 **「直连 / TUN」**（强制绕过系统代理，仅走物理网卡或 VPN TUN 虚拟网卡）；若在「直连 / TUN」模式下检测到本机正开启系统代理，自动弹出提示条并支持一键切换回「系统代理」。
  - 卡片内新增可展开的 **「四种网络模式有什么区别？」** 简明对比卡片，清晰说明 `系统代理 / 直连 TUN / HTTP 代理 / SOCKS5 代理` 的适用场景与 DNS 解析差异。
- **回归测试覆盖**：新增 `test/v2_10_1_fixes_test.dart` 覆盖真实本地 `HttpServer` + `HttpClient(autoUncompress: true/false)` gzip/deflate 解码、`SiteCheckService` 系统代理转发与直连绕过、以及 `SiteCheckPage` 按钮等高与双端布局断言；Android 延续固定 RSA-4096 签名（`versionCode` `22 → 23`）。

## v2.10.0 — 2026-12-21

### Wi-Fi 扫描与分析全面重构：物理 AP 自动聚合、SSID 漫游对比与独立射频健康体检子页
- **物理 AP 自动聚合（多 VAP + 同机双频智能识别）**：
  - 新增 `WifiAnalyzer` 无线射频分析引擎，基于 OUI + 同 16-MAC 射频段（及本地管理字节 VAP 规则）与信道一致性，自动将同一台物理 AP 广播的多个虚拟 SSID（如办公网 + 访客网）以及同机 2.4G / 5G 双频射频聚合到同一张 AP 卡片中，卡片内清晰展示各 VAP 名称、BSSID 尾号、信号与加密状态，彻底告别同 AP 刷屏。
  - 扫描页新增 **「物理 AP / SSID 漫游 / 原始」三视角分段切换**：切换至「SSID 漫游」可直接并排对比同名 SSID 下多台物理 AP 的信号落差（`ΔdB`）、协议代差（如 Wi-Fi 4 vs Wi-Fi 5）与频宽差异，一眼看清无线漫游状态。
- **独立「射频健康体检」子页面（主界面保持极简清爽）**：
  - 主扫描列表顶部仅保留一条紧凑的 **射频健康体检入口栏**（展示综合健康分与高/中优问题计数），点击进入独立子页面 `WifiHealthPage`（原生路由入栈，支持 Android 系统返回键与手势直接回到扫描列表）。
  - 自动按物理 AP 去重检测：**5G / 6G / 2.4G 同频与频宽重叠（避免同 AP 多 VAP 误报自干扰）**、**同名 SSID 新老协议与频宽混布**、**2.4G 非标准信道（非 1/6/11）邻频串扰** 与 **开放式空口安全提醒**；支持一键「在列表中定位 / 切至漫游对比 / 查看信道图谱」，并支持按当前隐私模式脱敏导出 Markdown 体检报告。
- **企业无线 OUI 厂商库扩充与 AC 排障命令联动**：
  - 离线 OUI 库大幅补充 **H3C（新华三）、Ruijie（锐捷）、Aruba / HPE、ZTE（中兴）、FiberHome（烽火）、TP-Link** 等常见企业级 AP 与光猫前缀；各 AP 卡片与列表新增厂商标签与理论单/双流峰值速率估算（如 `150/300M`、`433/866M`、`600/1201M`），体检子页按检测到的企业厂商自动生成对应的 AC 核查命令（H3C / 华为 / Cisco / 锐捷 / Aruba）支持一键复制。
- **测试覆盖**：新增 `test/v2_10_0_wifi_analyzer_test.dart` 覆盖 OUI 识别、多 VAP / 双频聚合、射频健康诊断与双端（390px 手机 + 1280px 桌面）子页跳转交互回归测试；Android 延续固定 RSA-4096 签名（`versionCode` `21 → 22`），支持应用内一键校验升级。

## v2.9.5 — 2026-12-21

### 工具箱角标极简升级：移除常驻「新 / 升」文字标签，改为点击即消小圆点
- **彻底清理 22 个历史常驻「新 / 升级 / 升」文字角标**：
  - 将 `ToolMeta` 的静态文字角标重构为按版本号驱动的 `badgeRev`，移除全部历史版本的固定文字胶囊；当前仅对近期重点升级的 **2 个工具**（「配置对比 Diff」「全协议终端」）展示轻量 **7.5px 右上角提示圆点**（宫格 / 卡片 / 列表视图统一风格）。
- **点击进入即刻消点并持久记住**：
  - 在 `AppController` 中新增已读角标记录（持久化至 `SharedPreferences` 的 `np_seen_tool_badges`）；用户无论是从工具箱、快捷搜索（`Ctrl+K` / `⌘K`）还是跨模块跳转进入该工具，小圆点都会**立即永久消失**，直至未来版本该工具再次迎来大升级（`badgeRev` 更新）才会重新亮起。
- **工具箱宫格触感统一**：同步为宫格视图磁贴接入 `NpInteractive` 悬停着色微浮与弹性按压反馈。
- **测试覆盖**：新增 3 项小圆点计数校验、点击即消与跨重启持久化测试（全量 **`229 / 229`** 项测试通过）；Android 延续固定 RSA-4096 签名（`versionCode` `20 → 21`），`v2.9.4` 及以上版本可直接应用内 6 线程加速升级。

## v2.9.4 — 2026-12-21

### 修复内置更新 SLSA 溯源解析异常并优化设置页更新卡片排版
- **彻底修复「构建来源证明解析异常，已拦截安装」Bug**：
  - 根因定位：`v2.9.2` 为支持 6 线程 HTTP `Range` 并发下载将更新器 `HttpClient` 的 `autoUncompress` 设为 `false`，随后拉取官方 GitHub SLSA Attestation JSON 时复用了同一客户端；当 GitHub API 返回 `Content-Encoding: gzip` 响应时，未解压的 gzip 二进制流直接进入 `jsonDecode` 触发 `FormatException`，误报解析异常并删除安装包。
  - 修复方案：在 `UpdateService.downloadAndVerify` 中彻底拆分 **元数据客户端（`autoUncompress: true`）** 与 **分片下载客户端（`autoUncompress: false` + 显式 `Accept-Encoding: identity`）**；新增带体积上限保护的 `decodeHttpTextBytes` 统一处理 `gzip` / `deflate` 防御性解压；增强 `verifyAttestationPayload` 兼容 Sigstore v0.1–v0.3 证书字段与 Base64 规范化。
- **优化设置页「应用更新」卡片布局与更新说明排版**：
  - 将「检查更新」按钮由不占满全宽的 `Wrap` 改为响应式 `LayoutBuilder` + `Row`，桌面端严格右对齐于卡片边缘（与下方自动检查开关及包体大小徽章齐平），移动端自动上下堆叠无溢出。
  - 更新说明区域支持轻量 Markdown 富文本渲染（标题、项目符号、粗体、行内代码），告别原始 `**` 与 `###` 字符。
- **回归测试覆盖**：新增针对 gzip 压缩溯源响应（含 `autoUncompress: false` 边界）、Sigstore 真实结构校验与设置页「检查更新」右对齐断言的自动化测试（全量 **`226 / 226`** 项测试通过）；Android 延续固定 RSA-4096 签名（`versionCode` `19 → 20`）。

## v2.9.3 — 2026-12-21

### 全仓中文编码统一治理：彻底修复配置对比及 14 处中文乱码隐患
- **新增统一自动编码引擎 `TextEncodingUtils`**：
  - 自动识别 **UTF-8、UTF-8 BOM（自动去 BOM）、UTF-16 LE/BE、GBK / GB2312 / GB18030 / CP936 与 Latin-1**，并在混杂异常字节时择优解码，零新增第三方依赖。
- **配置对比 Diff 与本地文件导入全面防乱码**：
  - **配置对比 Diff**：打开本地配置文件（`.cfg` / `.txt` / `.conf` / `.log` 等）自动识别 GBK / UTF-16 / UTF-8 BOM 并弹出非 UTF-8 编码提示；编辑器标题栏新增**单侧编码标识与一键切换重解菜单**（`自动 / UTF-8 / GBK / UTF-16 LE / UTF-16 BE / Latin-1`）；`ConfigDiffEngine` 同步去除首行 BOM 避免首行假差异，并开启正则 `unicode: true` 防止行内 Diff 拆断代理对（Emoji / 生僻汉字）。
  - **配置安全体检、配置快照导入、HAR 抓包导入、私钥导入、系统 `hosts` 读取**：全部由硬编码 UTF-8 升级为自动编码识别，Windows 下含 GBK 中文注释的 `hosts` 与国产交换机导出配置均正常显示。
  - **SFTP 在线文本编辑**：自动识别并展示远端文件编码（且 `looksBinary` 不再误拦 UTF-16 文本），保存写回与 `.bak` 备份均按**原文件编码**回写，避免编辑 GBK 远端文件后覆盖损坏。
- **网元协议、终端批量执行与 HTTP 响应乱码治理**：
  - **SNMP 巡检**：`SnmpCodec.formatOctetString` 优先尝试严格 UTF-8 与 GBK 解码，国产华为/H3C/锐捷交换机的 GBK 中文端口描述（`ifAlias`）与位置（`sysLocation`）不再退化成 `0x HEX` 十六进制乱码。
  - **Syslog 接收器（UDP/TCP）、Socket 调试与 Mock 规则、端口 Banner 抓取、SSH 批量执行与一键抓快照、WHOIS TCP 43、Base64/Hex/Gzip 解码**：全面支持 GBK/UTF-8 自动解码。
  - **API 调试台、HTTP 抓包代理、ICP 查询、代理连通测试、站点探测**：按 HTTP `Content-Type` 的 `charset=` 及 HTML `<meta charset>` 智能解码（支持 GBK/GB2312/GB18030），并修复 502 错误头缺失 `charset=utf-8`。
  - **消除 `package:http` 默认 Latin-1 陷阱**：IP 归属地、首页出口探测与 RDAP 查询改由 `res.bodyBytes` + 统一解码器解析，避免服务端省略 `charset=utf-8` 时中文归属地变成 Latin-1 乱码。
- **Windows 系统子进程与等宽字体回退增强**：
  - Windows `tracert`、`ping`、PMTUD、`Find-NetRoute`、`netsh wlan` 均改读原始字节流并自动兼容 CP936/GBK 与 UTF-8，确保中文提示与中文网卡名（如「以太网」「本地连接」）准确解析。
  - 补全 `kMonoStyle`、`AppTheme` 与 HTML 审计报告中的 `Microsoft YaHei` / `Noto Sans Mono CJK SC` 等中文字体回退链。
- **测试覆盖升级**：新增 10 项 `v2.9.3` 多编码与跨模块中文乱码回归测试（全量 **`223 / 223`** 项测试通过）；Android 延续固定 RSA-4096 签名（`versionCode` `18 → 19`），支持应用内 6 线程加速升级。

## v2.9.2 — 2026-12-21

### 应用内更新 6 线程提速、全局按键微动效升级（uinotes × Apple HIG）与终端底栏修复
- **全局按键交互与微动效重构（参考 `uinotes.com` 与 Apple HIG）**：
  - 新增统一交互原语 `NpInteractive`，全应用主按钮（`NpCtaButton`）、次级/开关按钮（`NpGhostButton`）、筛选胶囊（`NpFilterChip`）、可点击工具卡片（`NpCard`）、侧栏导航项、顶栏与工具栏图标按钮全面接入 **150ms 悬停着色微浮（`-1px` / 柔光投影）** 与 **95ms 弹性按压缩放（`0.965 / 0.95 / 0.90`）**，并自动遵循系统「减弱动态效果（Reduced Motion）」无障碍设置。
  - **Apple 滑动滑块分段控件（`NpSegmented`）**：升级为实测宽度的平滑滑动胶囊滑块（`230ms` Apple 弹性曲线），悬停自动提亮未选标签并带按压反馈。
  - **终端快捷按钮点击确认微闪**：点击快捷按钮填入底部命令行瞬间展示 `460ms` 绿色 `✓ 已填入` 微闪反馈，高危命令悬停呈现琥珀色警示边框。
- **应用内更新下载大幅提速（系统代理 + 6 线程 Range 并发 + 实时测速）**：
  - **自动读取真实 OS 系统代理**：修复此前内置更新器仅依赖环境变量、未读取 Windows 注册表系统代理（`Internet Settings`）及 macOS `scutil --proxy` 导致绕过系统代理慢速直连的问题。
  - **6 线程 HTTP `Range` 并发分片下载**：对 `≥ 2 MB` 安装包自动解析最终 CDN 地址并启用最多 **6 线程并发分片拉取**（单片异常自动重试最多 2 次，不支持 Range 时无缝降级单流），流式合并后照旧强制核验官方 `SHA256SUMS.txt`、Zip-Slip 与 GitHub **SLSA 构建来源证明**，提速同时安全性零妥协。
  - **进度刷新节流与实时速率/路由展示**：将下载进度回调由每包触发优化为 **120 ms 节流刷新**，新增实时速率（`MB/s` / `KB/s`）、剩余时间（ETA）、线程数与实际网络路由标签（如 `系统代理 127.0.0.1:7897 · 6 线程并发`）。
  - **设置页直达代理与可选 HTTPS 加速前缀**：在「设置 → 应用更新」内新增折叠式 **下载代理与加速镜像设置**（一键切换系统代理 / 直连 / 手动 HTTP 代理，以及可选自定义 HTTPS 镜像前缀——仅加速大文件拉取，校验清单与 SLSA 溯源仍严锁官方源）。
- **修复全协议终端底栏显示裁切问题**：
  - 移除底栏顶部「命令行 & 快捷 | SFTP 文件」切换胶囊的固定 `30px` 限高及分组条硬限高，彻底解决 Windows 字体下胶囊文字上下被裁切的问题。
  - 将底栏默认高度提升至 `204px`（支持 `144–360px` 自由拖拽及一键收起），默认完整展示 2 行快捷按钮不再半截裁切。
- **测试与覆盖升级**：新增 8 项 `v2.9.2` 并发分片下载、系统代理、滑动分段控件与微动效单测（全量 **`213 / 213`** 项测试通过）；Android 延续固定 RSA-4096 签名（`versionCode` `17 → 18`），支持应用内覆盖升级。

## v2.9.1 — 2026-12-21

### 全协议终端粘贴防误回车修复
- **单行粘贴自动去除尾随回车**：从 Excel、记事本、网页、聊天窗口或终端复制单行文本时，若剪贴板末尾带有 `\r\n` / `\n` / `\r`，现在直接粘贴到终端会**自动剥离末尾换行**并给出提示（核对后再手动按 Enter 执行），同时拦截仅含空白换行的剪贴板内容，杜绝误执行命令。
- **多行粘贴安全确认升级**：多行粘贴确认框默认勾选 **「去除末尾回车（防止最后一行自动执行）」**，并将 Windows `\r\n` 统一转换为当前会话协议行尾（如 `\r`），防止传统交换机将 `\r\n` 误判为双回车。
- **终端选中复制与系统/输入法粘贴同步净化**：终端内选中复制（右键复制 / `Ctrl+C` / 网工极速模式自动复制）自动清理行尾多余空格与误拖到下一行带来的尾随换行；右键「粘贴到底部命令行编辑」同步去除尾随换行；`Win+V` 剪贴板历史或第三方输入法经 `TextInput` 注入的含换行文本亦统一接入安全粘贴防线，并避免按住 `Ctrl+V` 触发连发粘贴。
- **测试与覆盖升级**：新增 4 项 `v2.9.1` 粘贴净化专项测试（全量 **`205 / 205`** 项测试通过）；Android 延续固定 RSA-4096 签名（`versionCode` `16 → 17`），支持应用内自更新直接覆盖安装。

## v2.9.0 — 2026-12-21

### 全协议终端工作台重大升级：空间释放、Telnet 乱码根治、右键复制粘贴与类 SecureCRT 命令行编辑区
- **终端视野最大化、全向可折叠、可拖拽缩放与专注模式**：
  - **外层导航栏折叠 + 专注全屏模式（`F11`）**：桌面端顶栏新增最左侧主导航栏收起/展开开关（持久化），全协议终端支持一键进入 / `F11` 切换「专注模式」，同时隐藏主导航栏、顶栏、连接栏、会话栏与底栏，将终端可视面积提升至 **90%+**。
  - **连接成功后自动收起顶部连接栏**：建立连接后自动折叠顶部快速连接表单，点击状态胶囊或顶部「连接栏」按钮可随时展开；无已保存会话时左侧会话栏默认收起，不再占用宽屏空间。
  - **合并顶栏与标签栏 & 精简工具栏**：将桌面端原两行标题+标签栏合并为单行紧凑顶栏；将原全宽黄色 Telnet 明文横幅收敛为工具栏内联 `明文` 胶囊（悬浮查看详情）；二级操作收纳至「更多 `⋯`」菜单，彻底解决工具栏右侧被裁切问题。
  - **自由拖拽调宽/调高 & 实时字号缩放**：左侧会话/监控栏（`160–360px`）与底部命令行/SFTP 停靠区（`124–340px`）均支持鼠标拖拽调整尺寸（双击分隔条恢复默认，偏好持久化）；支持 `A-` / `13.5px`（点击重置）/ `A+`、`Ctrl/⌘ + 滚轮` 与 `Ctrl/⌘ + +/-/0` 实时缩放字号（`10–24px`），并实时显示当前终端 `列×行` 网格尺寸。
- **类 SecureCRT 底部命令行编辑区与快捷按钮协同**：
  - 底部停靠区新增等宽 **命令行编辑区**，支持 **单行 / 多行脚本模式**（`Enter` 发送、`Shift+Enter` 切多行、`Ctrl/⌘+Enter` 发送多行脚本、`↑/↓` 翻阅当前标签命令历史）、**当前标签 / 广播全部** 目标切换（广播全部自带二次红框确认）以及 **发送 / 安全慢发** 双通道。
  - **安全默认值**：点击下方快捷按钮**默认先填入底部命令行编辑区**（便于核对并修改接口号、VLAN 等参数后再按回车发送），支持一键切换「快捷直发」（高危命令如 `reload / reboot / reset / erase / rm -rf` 始终先填入，绝不盲发）。
- **彻底修复 Telnet 登录乱码与编码自动适配**：
  - **RFC 1143 Q-Method 严格协商状态机（`TelnetProtocolProcessor`）**：追踪本地与远端选项状态，杜绝传统网络设备（如华三 Comware / 华为 VRP / 思科 IOS）在 `WONT / DONT` 或重复 `WILL / DO` 下引发的协商乒乓与指令回显；停止主动请求 `BINARY`；严格剥离 RFC 854 NVT `CR NUL`（`\r\x00`）与游离 `NUL`；修复 `SB ... IAC SE` 异常中断恢复；支持 RFC 1091 `TTYPE` 逐级回退（`xterm-256color → xterm → vt100`）；新增监听前预缓冲（`pre-listen buffer`）防止首包横幅丢失。
  - **默认字符集升级为 `自动 (UTF-8/GBK)`**：智能识别整块 UTF-8 与 GBK（含跨分片多字节无缝拼接，检测到 GBK 后自动切换发送编码为 GBK），并对设备反射的游离非法高字节进行静默清洗，彻底消除提示符前的 ``（`U+FFFD`）乱码方块。
- **桌面端右键菜单、网工极速模式与多行粘贴安全护栏**：
  - 终端内右键**默认弹出完整上下文菜单**（复制选区/全部缓冲、粘贴到终端、粘贴到底部命令行编辑、安全慢粘贴、全选缓冲、送入配置 Diff A/B、清屏、字号缩放），并支持在菜单内一键切换为 **「网工极速模式」**（选中文本自动复制；有选区时右键复制、无选区时右键直接粘贴；`Shift+右键` 仍可打开菜单，设置持久化）。
  - 补齐 `Ctrl+Shift+C / V`、`Ctrl+Insert / Shift+Insert`、`Cmd+C / V` 及智能 `Ctrl+C`（有选区时复制文本，无选区时发送 `^C` 中断信号）。
  - **多行粘贴安全护栏**：检测到剪贴板包含多行命令时自动弹出预览确认框，支持一键「放入底部命令行编辑」、「安全慢粘贴」或「直接粘贴」，避免误粘贴批量配置导致生产设备异常执行。
- **质量与升级说明**：
  - 新增 13 项 `v2.9.0` 专项单元测试与组件测试，全量 **`201 / 201`** 项自动化测试通过、`flutter analyze` 零问题。
  - **Android 覆盖升级**：延续 `v2.5.0+` 固定 RSA-4096 正式签名（`versionCode` `15 → 16`），支持应用内校验覆盖升级。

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

export const RELEASES_URL = 'https://github.com/cnxin/netpulse/releases/latest';
export const REPO_URL = 'https://github.com/cnxin/netpulse';
export const WEB_VERSION = 'v3.0.0-alpha.2';
export const CLIENT_VERSION = 'v3.0.0-alpha.2';

export type Tone = 'accent' | 'ok' | 'warn' | 'err' | 'violet';
export type ModuleId = 'perf' | 'domain' | 'dev' | 'calc' | 'ops';

export interface ToolModule {
  id: ModuleId;
  title: string;
  shortTitle: string;
  subtitle: string;
  tone: Tone;
}

export interface WebToolMeta {
  id: string;
  title: string;
  shortTitle: string;
  subtitle: string;
  module: ModuleId;
  tone: Tone;
  mode: 'offline' | 'browser' | 'hybrid' | 'native';
  modeLabel: string;
  /** Optional revision tag for recently added/upgraded tools; rendered as a dismissible dot. */
  badgeRev?: string;
  keywords: string[];
}

export interface CodecTabMeta {
  id: string;
  label: string;
  subtitle: string;
  keywords: string[];
}

export interface DesktopOnlyMeta {
  title: string;
  subtitle: string;
  reason: string;
}

export const TOOL_MODULES: ToolModule[] = [
  { id: 'perf', title: '连通与测速', shortTitle: '连通测速', subtitle: '站点/AI 连通性测试与轻量公网测速', tone: 'ok' },
  { id: 'domain', title: '域名与站长', shortTitle: '域名站长', subtitle: 'DNS 多源 DoH 对比、IP 归属地、RDAP 与备案核验', tone: 'violet' },
  { id: 'dev', title: '开发与分析', shortTitle: '开发分析', subtitle: 'API 调试台、HAR 流量分析、正则测试、WebSocket 与速查', tone: 'accent' },
  { id: 'calc', title: '计算与加密', shortTitle: '计算加密', subtitle: '纯离线编码加密 11 合一（含配方管道）、子网掩码、IP/MAC 换算与带宽', tone: 'warn' },
  { id: 'ops', title: '网工运维', shortTitle: '网工运维', subtitle: '专业配置对比 Diff、配置安全体检 Lint、10 厂商 CLI 速查、Cron/配置换算与光功率', tone: 'violet' },
];

export const WEB_TOOLS: WebToolMeta[] = [
  {
    id: 'site-check',
    title: '站点 / AI 连通性',
    shortTitle: '站点连通',
    subtitle: '由访客浏览器直测 Google / YouTube / Gemini / ChatGPT / GitHub 等，支持自定义',
    module: 'perf',
    tone: 'accent',
    mode: 'browser',
    modeLabel: '访客本机',
    keywords: ['site', 'check', 'google', 'youtube', 'gemini', 'chatgpt', 'claude', 'grok', 'github', 'ai', '连通', '站点'],
  },
  {
    id: 'speedtest',
    title: '轻量公网测速',
    shortTitle: '公网测速',
    subtitle: '基于支持 CORS 的测速节点测试延迟、抖动与下载吞吐，支持自定义地址',
    module: 'perf',
    tone: 'ok',
    mode: 'browser',
    modeLabel: '访客本机',
    keywords: ['speed', 'speedtest', '测速', '下载', '带宽', 'rtt'],
  },
  {
    id: 'dns',
    title: 'DNS 多源对比',
    shortTitle: 'DNS对比',
    subtitle: '并发查询阿里 / 腾讯 / Cloudflare / Google DoH，快速发现解析分流与差异',
    module: 'domain',
    tone: 'ok',
    mode: 'browser',
    modeLabel: '访客本机',
    keywords: ['dns', 'doh', 'dig', 'nslookup', 'a', 'aaaa', 'cname', 'mx', 'txt', '解析'],
  },
  {
    id: 'ip-geo',
    title: 'IP 归属地与 ASN',
    shortTitle: 'IP归属地',
    subtitle: '单个或批量查询 IPv4 / IPv6 归属地区、运营商与 ASN',
    module: 'domain',
    tone: 'accent',
    mode: 'browser',
    modeLabel: '在线查询',
    keywords: ['ip', 'geo', 'asn', 'isp', '归属地', '运营商'],
  },
  {
    id: 'whois',
    title: 'RDAP 域名查询',
    shortTitle: 'RDAP',
    subtitle: '通过标准 RDAP 接口查询注册商、到期日、NS 与 EPP 状态码中文释义',
    module: 'domain',
    tone: 'violet',
    mode: 'browser',
    modeLabel: '在线查询',
    keywords: ['whois', 'rdap', 'domain', '域名', '注册商', '到期'],
  },
  {
    id: 'icp',
    title: 'ICP 备案查询',
    shortTitle: '备案查询',
    subtitle: '免 Key 尝试公开接口查询（支持自定义接口），并提供工信部等官网直达核验',
    module: 'domain',
    tone: 'warn',
    mode: 'hybrid',
    modeLabel: '公开接口',
    keywords: ['icp', 'beian', 'miit', '备案', '工信部'],
  },
  {
    id: 'api-debug',
    title: 'API 调试台',
    shortTitle: 'API调试',
    subtitle: '类 Hoppscotch REST 调试、Params / Headers / Body / Auth、历史记录与 cURL 导出',
    module: 'dev',
    tone: 'ok',
    mode: 'browser',
    modeLabel: 'CORS直连',
    keywords: ['api', 'rest', 'http', 'fetch', 'postman', 'hoppscotch', 'curl', 'json', '接口', '调试'],
  },
  {
    id: 'har',
    title: 'HAR 流量分析',
    shortTitle: 'HAR分析',
    subtitle: '纯本地解析 Chrome / Charles / Reqable 导出的 .har 文件，统计状态码与域名耗时',
    module: 'dev',
    tone: 'accent',
    mode: 'offline',
    modeLabel: '纯离线',
    keywords: ['har', 'capture', 'traffic', 'waterfall', '抓包', '流量', '分析'],
  },
  {
    id: 'regex',
    title: '正则测试器',
    shortTitle: '正则测试',
    subtitle: '实时三色高亮匹配、捕获组拆解、替换预览与 8 个常用网络/开发模板',
    module: 'dev',
    tone: 'violet',
    mode: 'offline',
    modeLabel: '纯离线',
    keywords: ['regex', 'regexp', 'pattern', '正则', '匹配', '替换'],
  },
  {
    id: 'ws-debug',
    title: 'WebSocket 调试',
    shortTitle: 'WebSocket',
    subtitle: '连接 wss:// / ws:// 服务端，支持 UTF-8 与 Hex 收发日志与心跳/格式化',
    module: 'dev',
    tone: 'accent',
    mode: 'browser',
    modeLabel: '访客本机',
    keywords: ['ws', 'wss', 'websocket', 'socket', '调试', '报文'],
  },
  {
    id: 'reference',
    title: '端口与协议速查',
    shortTitle: '协议速查',
    subtitle: '离线秒搜常用 TCP/UDP 端口、HTTP 状态码与 RFC 1918 / IPv6 保留网段',
    module: 'dev',
    tone: 'violet',
    mode: 'offline',
    modeLabel: '纯离线',
    keywords: ['port', 'http', 'status', 'rfc1918', '端口', '状态码', '速查'],
  },
  {
    id: 'codec',
    title: '编码与加密',
    shortTitle: '编码加密',
    subtitle: '配方管道（CyberChef 风格）+ 哈希 / HMAC / AES / 时间戳 / UUID / Base64 / URL / 进制 / JWT',
    module: 'calc',
    tone: 'warn',
    mode: 'offline',
    modeLabel: '纯离线',
    keywords: ['codec', 'crypto', 'recipe', 'pipeline', 'cyberchef', 'gzip', 'md5', 'sha256', 'hmac', 'aes', 'timestamp', 'uuid', 'base64', 'url', 'unicode', 'html', 'radix', 'jwt', 'punycode', '编码', '解码', '加密', '配方', '管道'],
  },
  {
    id: 'subnet',
    title: '子网掩码计算',
    shortTitle: '掩码计算',
    subtitle: 'IPv4/IPv6 CIDR、32 位二进制条、VLSM 拆分、CIDR 聚合与 EUI-64',
    module: 'calc',
    tone: 'accent',
    mode: 'offline',
    modeLabel: '纯离线',
    keywords: ['subnet', 'cidr', 'mask', 'vlsm', 'ipv4', 'ipv6', 'eui64', '子网', '掩码', '聚合'],
  },
  {
    id: 'converter',
    title: 'IP / MAC 换算',
    shortTitle: '地址换算',
    subtitle: 'IPv4 整数/十六进制/二进制与 IPv6 展开压缩，MAC 格式切换与离线 OUI 厂商查询',
    module: 'calc',
    tone: 'ok',
    mode: 'offline',
    modeLabel: '纯离线',
    keywords: ['ip', 'mac', 'oui', 'hex', 'binary', '换算', '厂商'],
  },
  {
    id: 'bandwidth',
    title: '带宽与 MTU 计算',
    shortTitle: '带宽MTU',
    subtitle: 'Mbps / MB/s 实时换算、文件传输耗时估算与常见隧道 MTU/MSS 对照表',
    module: 'calc',
    tone: 'warn',
    mode: 'offline',
    modeLabel: '纯离线',
    keywords: ['bandwidth', 'mtu', 'mss', 'wireguard', 'pppoe', '带宽', '传输'],
  },
  {
    id: 'config-diff',
    title: '配置对比 Diff',
    shortTitle: '配置对比',
    subtitle: '并排/统一视图、行内词级高亮、缩进块父级保留、去噪过滤、回滚草案与 HTML 报告',
    module: 'ops',
    tone: 'ok',
    mode: 'offline',
    modeLabel: '纯离线',
    badgeRev: '2.9.5',
    keywords: ['diff', 'compare', 'config', 'patch', 'unified', 'switch', 'rollback', 'html', '对比', '配置', '变更', '割接', '回滚'],
  },
  {
    id: 'config-lint',
    title: '配置安全体检 Lint',
    shortTitle: '配置体检',
    subtitle: '纯离线扫描华为/华三/思科/锐捷/国产防火墙配置 20 项基线（含全放行策略/管理口暴露/弱口令/重复 IP），支持脱敏报告',
    module: 'ops',
    tone: 'err',
    mode: 'offline',
    modeLabel: '纯离线',
    badgeRev: '2.9.5',
    keywords: ['lint', 'audit', 'batfish', 'security', 'config', 'telnet', 'snmp', 'vty', 'acl', 'mtu', '体检', '合规', '安全', '基线'],
  },
  {
    id: 'vendor-cli',
    title: '多厂商 CLI 速查',
    shortTitle: 'CLI速查',
    subtitle: '10 大厂商（含华为 USG/华三 SecPath/山石/深信服）156 条命令对照、参数填槽与收藏',
    module: 'ops',
    tone: 'violet',
    mode: 'offline',
    modeLabel: '纯离线',
    keywords: ['cli', 'cisco', 'huawei', 'h3c', 'ruijie', 'juniper', 'linux', 'vlan', 'bgp', 'ospf', 'lldp', '思科', '华为', '华三', '锐捷', '交换机', '命令', '速查'],
  },
  {
    id: 'ops-calc',
    title: 'Cron 与配置转换',
    shortTitle: 'Cron/YAML',
    subtitle: '5 段 Cron 中文解析与未来 10 次触发时间，JSON / YAML / TOML 离线互转',
    module: 'ops',
    tone: 'warn',
    mode: 'offline',
    modeLabel: '纯离线',
    keywords: ['cron', 'crontab', 'schedule', 'json', 'yaml', 'yml', 'toml', '定时', '计划任务', '配置转换'],
  },
  {
    id: 'optical',
    title: '光功率与链路预算',
    shortTitle: '光功率',
    subtitle: 'dBm / mW 互转、光纤衰耗与余量预算，内置 12 款常见光模块参考表',
    module: 'ops',
    tone: 'accent',
    mode: 'offline',
    modeLabel: '纯离线',
    keywords: ['optical', 'sfp', 'qsfp', 'dbm', 'mw', 'fiber', 'tx', 'rx', '光模块', '光功率', '光纤', '衰耗'],
  },
  {
    id: 'lan-scan',
    title: '局域网设备扫描',
    shortTitle: '局域网扫描',
    subtitle: 'Rust 异步并发扫描整个子网，识别在线设备、开放端口、ARP MAC 与厂商 OUI',
    module: 'perf',
    tone: 'accent',
    mode: 'native',
    modeLabel: 'Rust 原生',
    badgeRev: '3.0.0',
    keywords: ['lan', 'arp', 'scan', 'subnet', 'mac', 'oui', '局域网', '扫描', '在线设备'],
  },
  {
    id: 'port-scan',
    title: 'TCP 端口扫描',
    shortTitle: '端口扫描',
    subtitle: 'Rust 并发 TCP 扫描常用运维/数据库/网管端口，支持自动抓取明文服务 Banner',
    module: 'perf',
    tone: 'ok',
    mode: 'native',
    modeLabel: 'Rust 原生',
    badgeRev: '3.0.0',
    keywords: ['port', 'scan', 'tcp', 'banner', 'nmap', '端口', '扫描', '服务'],
  },
  {
    id: 'sys-info',
    title: '本机网络、路由与监听端口',
    shortTitle: '本机与路由',
    subtitle: 'Rust 原生读取网卡、默认网关、完整路由表、进程监听端口 (PID)、系统代理与 ARP 表',
    module: 'ops',
    tone: 'accent',
    mode: 'native',
    modeLabel: 'Rust 原生',
    badgeRev: '3.0.0-alpha.2',
    keywords: ['sys', 'interface', 'nic', 'gateway', 'proxy', 'arp', 'route', 'netstat', 'listen', 'pid', '本机', '网卡', '代理', '网关', '路由表', '监听端口'],
  },
  {
    id: 'tls-cert',
    title: 'SSL / TLS 证书检测',
    shortTitle: 'TLS 证书',
    subtitle: 'Rust 原生 TLS 握手解析完整证书链、到期天数、SAN、SHA-256 指纹，支持 SNI / 回源 IP 与批量巡检',
    module: 'domain',
    tone: 'ok',
    mode: 'native',
    modeLabel: 'Rust 原生',
    badgeRev: '3.0.0-alpha.2',
    keywords: ['ssl', 'tls', 'cert', 'certificate', 'sni', 'x509', 'https', '证书', '到期', '回源'],
  },
  {
    id: 'http-timing',
    title: 'HTTP 细分耗时诊断',
    shortTitle: 'HTTP 瀑布',
    subtitle: '精确拆解 DNS / TCP / TLS / TTFB / 下载瀑布耗时条与完整重定向链，支持指定回源解析 IP',
    module: 'perf',
    tone: 'accent',
    mode: 'native',
    modeLabel: 'Rust 原生',
    badgeRev: '3.0.0-alpha.2',
    keywords: ['http', 'timing', 'waterfall', 'ttfb', 'dns', 'tls', 'redirect', '耗时', '瀑布', '诊断'],
  },
  {
    id: 'proxy-test',
    title: '代理连通测试 (HTTP/SOCKS5)',
    shortTitle: '代理测试',
    subtitle: '原生检测 HTTP / HTTPS / SOCKS5 代理握手延迟、多站点可达性与出口 IP，凭据仅存内存',
    module: 'perf',
    tone: 'violet',
    mode: 'native',
    modeLabel: 'Rust 原生',
    badgeRev: '3.0.0-alpha.2',
    keywords: ['proxy', 'socks5', 'http', 'clash', 'v2ray', '代理', '出口', '连通'],
  },
  {
    id: 'monitor',
    title: '后台掉线监控与告警',
    shortTitle: '掉线监控',
    subtitle: '全局后台定时巡检 Ping / TCP / HTTP，切页持续运行、顶栏实时状态胶囊与飞书/钉钉/企微 Webhook 告警',
    module: 'perf',
    tone: 'err',
    mode: 'native',
    modeLabel: 'Rust 原生',
    badgeRev: '3.0.0-alpha.2',
    keywords: ['monitor', 'alert', 'webhook', 'feishu', 'dingtalk', 'wecom', 'ping', '监控', '掉线', '告警'],
  },
  {
    id: 'socket-debug',
    title: 'Socket 调试助手 (TCP/TLS/UDP)',
    shortTitle: 'Socket 调试',
    subtitle: 'Rust 原生 TCP / TLS / UDP 原始报文收发，支持 UTF-8 与 Hex 双视图、换行符控制与常用协议模板',
    module: 'dev',
    tone: 'accent',
    mode: 'native',
    modeLabel: 'Rust 原生',
    badgeRev: '3.0.0-alpha.2',
    keywords: ['socket', 'tcp', 'tls', 'udp', 'hex', 'raw', 'redis', 'smtp', '报文', '套接字', '调试'],
  },
  {
    id: 'pmtud',
    title: '路径 MTU / 巨帧探测',
    shortTitle: '路径 MTU',
    subtitle: '基于系统 DF 不分片标志二分探测端到端 Path MTU（支持 1500 标准帧与 9000 巨型帧）并计算推荐 MSS',
    module: 'ops',
    tone: 'warn',
    mode: 'native',
    modeLabel: 'Rust 原生',
    badgeRev: '3.0.0-alpha.2',
    keywords: ['mtu', 'pmtud', 'mss', 'jumbo', 'df', 'fragment', '巨帧', '分片', '路径'],
  },
  {
    id: 'wol',
    title: 'WOL 网络唤醒',
    shortTitle: 'WOL 唤醒',
    subtitle: '发送标准 102 字节 UDP 魔术包远程开机，兼容冒号 / 横杠 / 华为 0835-712e-4913 等所有 MAC 格式',
    module: 'ops',
    tone: 'ok',
    mode: 'native',
    modeLabel: 'Rust 原生',
    badgeRev: '3.0.0-alpha.2',
    keywords: ['wol', 'wake', 'lan', 'magic', 'udp', 'mac', '唤醒', '远程开机'],
  },
];

export const CODEC_TABS: CodecTabMeta[] = [
  { id: 'hash', label: '哈希 / HMAC', subtitle: 'MD5、SHA-1/256/384/512 与 HMAC 签名', keywords: ['md5', 'sha1', 'sha256', 'sha384', 'sha512', 'hmac', 'hash', '哈希'] },
  { id: 'aes', label: 'AES 加解密', subtitle: 'Web Crypto 原生 AES-256-GCM / AES-128-GCM / AES-256-CBC', keywords: ['aes', 'gcm', 'cbc', 'encrypt', 'decrypt', '加密', '解密'] },
  { id: 'time', label: '时间戳', subtitle: 'Unix 10 位秒 / 13 位毫秒与本地/UTC 日期互转', keywords: ['time', 'timestamp', 'unix', 'epoch', '时间戳', '日期'] },
  { id: 'uuid', label: 'UUID / 随机', subtitle: 'CSPRNG 批量 UUID v4 与安全随机密码/密钥', keywords: ['uuid', 'guid', 'random', 'password', 'token', '随机'] },
  { id: 'base64', label: 'Base64', subtitle: '标准 Base64 与 Base64URL 编解码（支持 UTF-8 中文）', keywords: ['base64', 'b64', 'base64url'] },
  { id: 'url', label: 'URL 编解码', subtitle: 'URL 转义与 Query 参数表格拆解', keywords: ['url', 'uri', 'urlencode', 'query'] },
  { id: 'unicode', label: 'Unicode', subtitle: '中文与 \\uXXXX 万国码互转', keywords: ['unicode', '万国码'] },
  { id: 'html', label: 'HTML 转义', subtitle: 'HTML 实体字符转义与反转义', keywords: ['html', 'entity', '转义'] },
  { id: 'radix', label: '进制转换', subtitle: '2 / 8 / 10 / 16 / 36 / 62 任意大整数互转', keywords: ['radix', 'hex', 'binary', 'base62', '进制'] },
  { id: 'jwt', label: 'JWT / Punycode', subtitle: '本地解析 JWT 令牌载荷与 RFC 3492 中文域名互转', keywords: ['jwt', 'punycode', 'idn', 'bearer'] },
  { id: 'recipe', label: '配方管道', subtitle: 'CyberChef 风格多步骤串联：Base64 / URL / Hex / Gzip / JSON / 正则 / 哈希', keywords: ['recipe', 'pipeline', 'cyberchef', 'gzip', '配方', '管道'] },
];

export const DESKTOP_ONLY_FEATURES: DesktopOnlyMeta[] = [
  { title: '专业双端打流与 iperf3 图形封装', subtitle: 'TCP 1–16 并发流、UDP 限速/丢包/抖动、双向、DSCP、阶梯 NDR 与服务器伴侣脚本', reason: '浏览器不支持原生多流 TCP/UDP 套接字或调用本机 iperf3 进程' },
  { title: '路径 MTU / 巨型帧探测 (PMTUD)', subtitle: '基于系统 ping 不分片 (DF) 标志二分探测 1500/9000 MTU 与推荐 MSS', reason: '浏览器无法发送设置 DF 标志的 ICMP 报文' },
  { title: '原生免 root Traceroute / MTR', subtitle: '四端原生 ICMP/UDP 逐跳追踪、3 轮取样、实时 MTR 与归属地', reason: '浏览器无法设置 IP TTL 或接收 ICMP Time Exceeded' },
  { title: '零配置 ICMP Ping 与任意端口 TCPing', subtitle: '无需启动伴侣脚本，直接探测 22/3306/6379 等任意端口', reason: '网页版需依赖本机伴侣脚本或降级为 HTTP(S)/WS 探测' },
  { title: '局域网扫描与独立端口扫描', subtitle: 'ARP/NDP 发现局域网设备与 MAC、整网段并发端口扫描', reason: '浏览器沙盒禁用原始套接字与局域网广播' },
  { title: 'Wi-Fi 扫描与信道频谱分析', subtitle: '当前链路 RSSI/底噪/频宽、周边扫描与 2.4/5/6 GHz 推荐信道', reason: '无公开浏览器 API 读取无线网卡扫描结果' },
  { title: '本机网卡、路由表与监听端口', subtitle: '查看完整路由表、路由命中查询、路由 Diff、ARP 与进程监听端口', reason: '受浏览器隐私沙盒限制' },
  { title: 'HTTP 本地代理抓包与活跃连接', subtitle: '一键起 127.0.0.1 代理记录请求/响应并导出 HAR 1.2', reason: '网页无法监听本地 TCP 端口或枚举系统连接' },
  { title: 'SSL / TLS 证书检测（含 SNI）', subtitle: '查看到期天数、证书链、SHA-256 指纹并支持指定回源 IP', reason: '浏览器 JS 无法读取握手后的原始 TLS 证书' },
  { title: 'HTTP 细分耗时诊断', subtitle: '精确拆解 DNS / TCP / TLS / TTFB / 下载瀑布条与重定向链', reason: '跨域请求受 Timing-Allow-Origin 与 CORS 限制' },
  { title: '代理连通测试 & 定时掉线监控', subtitle: '测试 HTTP/SOCKS5 代理握手与出口 IP，后台周期巡检告警', reason: '网页无法直连 SOCKS5 代理或绕过 CORS' },
  { title: 'WOL 唤醒 & mDNS / SSDP & TCP/UDP 调试', subtitle: 'UDP 魔术包远程开机、Bonjour/UPnP 服务发现与原始报文收发', reason: '浏览器不支持原生 UDP/TCP 套接字' },
];

export function findTool(id: string): WebToolMeta | undefined {
  return WEB_TOOLS.find((t) => t.id === id);
}

export function findModule(id: ModuleId): ToolModule | undefined {
  return TOOL_MODULES.find((m) => m.id === id);
}

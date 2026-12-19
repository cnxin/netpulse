import 'package:material_ui/material_ui.dart';

import '../models/network_models.dart';
import '../widgets/np_components.dart';

@immutable
class ToolModule {
  const ToolModule({
    required this.id,
    required this.title,
    required this.shortTitle,
    required this.subtitle,
    required this.icon,
    required this.tone,
  });

  final String id;
  final String title;
  final String shortTitle;
  final String subtitle;
  final IconData icon;
  final NpTone tone;
}

class ToolModuleIds {
  static const perf = 'perf';
  static const lan = 'lan';
  static const domain = 'domain';
  static const dev = 'dev';
  static const calc = 'calc';
  static const ops = 'ops';
}

const List<ToolModule> kToolModules = [
  ToolModule(
    id: ToolModuleIds.perf,
    title: '连通与测速',
    shortTitle: '连通测速',
    subtitle: 'AI/常用站点连通测试、公网测速、双端专业打流 / iperf3、代理验证与持续巡检',
    icon: Icons.speed_rounded,
    tone: NpTone.ok,
  ),
  ToolModule(
    id: ToolModuleIds.lan,
    title: '局域网与无线',
    shortTitle: '局域网',
    subtitle: '端口扫描、局域网服务发现、远程唤醒与 Wi-Fi 链路信号',
    icon: Icons.hub_outlined,
    tone: NpTone.accent,
  ),
  ToolModule(
    id: ToolModuleIds.domain,
    title: '域名与站长',
    shortTitle: '域名站长',
    subtitle: '备案查询、DNS 对比、SSL 证书、WHOIS 与 IP 归属地',
    icon: Icons.public_rounded,
    tone: NpTone.violet,
  ),
  ToolModule(
    id: ToolModuleIds.dev,
    title: '开发与抓包',
    shortTitle: '开发抓包',
    subtitle: 'API 调试台、HTTP 代理抓包与 HAR 分析、正则测试与 Socket 调试',
    icon: Icons.terminal_rounded,
    tone: NpTone.accent,
  ),
  ToolModule(
    id: ToolModuleIds.calc,
    title: '计算与加密',
    shortTitle: '计算加密',
    subtitle: '纯离线编码与加解密、子网掩码、IP/MAC 换算与带宽 MTU 计算',
    icon: Icons.calculate_outlined,
    tone: NpTone.warn,
  ),
  ToolModule(
    id: ToolModuleIds.ops,
    title: '网工运维',
    shortTitle: '网工运维',
    subtitle: '设备资产台账、配置快照库、配置安全体检、全协议终端、TFTP/HTTP、SNMP、Syslog 与配置 Diff',
    icon: Icons.engineering_rounded,
    tone: NpTone.violet,
  ),
];

@immutable
class ToolMeta {
  const ToolMeta({
    required this.id,
    required this.title,
    required this.shortTitle,
    required this.subtitle,
    required this.category,
    required this.icon,
    required this.tone,
    required this.offline,
    this.badge,
    this.keywords = const [],
  });

  final String id;
  final String title;
  final String shortTitle;
  final String subtitle;

  /// One of [ToolModuleIds].
  final String category;
  final IconData icon;
  final NpTone tone;
  final bool offline;
  final String? badge;
  final List<String> keywords;

  String get categoryLabel => findToolModule(category)?.title ?? '工具';
}

@immutable
class CodecSubItem {
  const CodecSubItem({
    required this.id,
    required this.label,
    required this.subtitle,
    required this.icon,
    required this.keywords,
  });

  final String id;
  final String label;
  final String subtitle;
  final IconData icon;
  final List<String> keywords;
}

const List<CodecSubItem> kCodecSubItems = [
  CodecSubItem(
    id: 'hash',
    label: '哈希 / HMAC',
    subtitle: 'MD5、SHA-1/224/256/384/512 与 HMAC 签名',
    icon: Icons.fingerprint_rounded,
    keywords: ['hash', 'md5', 'sha1', 'sha224', 'sha256', 'sha384', 'sha512', 'hmac', '哈希', '摘要'],
  ),
  CodecSubItem(
    id: 'aes',
    label: 'AES 加解密',
    subtitle: 'AES-256-GCM / AES-128-GCM / AES-256-CBC',
    icon: Icons.enhanced_encryption_outlined,
    keywords: ['aes', 'gcm', 'cbc', 'encrypt', 'decrypt', '加密', '解密', '对称'],
  ),
  CodecSubItem(
    id: 'time',
    label: '时间戳转换',
    subtitle: 'Unix 10 位秒 / 13 位毫秒与日期互转',
    icon: Icons.schedule_rounded,
    keywords: ['time', 'timestamp', 'unixtime', 'date', 'epoch', '时间', '时间戳', '日期'],
  ),
  CodecSubItem(
    id: 'uuid',
    label: 'UUID / 随机',
    subtitle: '批量生成 UUID v4 / GUID 与随机安全密钥',
    icon: Icons.casino_outlined,
    keywords: ['uuid', 'guid', 'random', 'password', 'token', '随机', '唯一值', '密码'],
  ),
  CodecSubItem(
    id: 'base64',
    label: 'Base64',
    subtitle: '标准 Base64 / Base64URL 编解码',
    icon: Icons.data_object_rounded,
    keywords: ['base64', 'b64', 'base64url', '编码', '解码'],
  ),
  CodecSubItem(
    id: 'url',
    label: 'URL 编解码',
    subtitle: 'encodeComponent / decodeComponent 与 Query 拆解',
    icon: Icons.link_rounded,
    keywords: ['url', 'uri', 'urlencode', 'urldecode', 'query', '链接', '编解码'],
  ),
  CodecSubItem(
    id: 'unicode',
    label: 'Unicode',
    subtitle: r'中文与 \uXXXX 万国码序列互转',
    icon: Icons.translate_rounded,
    keywords: ['unicode', 'utf', '万国码', '中文', '转码'],
  ),
  CodecSubItem(
    id: 'html',
    label: 'HTML 转义',
    subtitle: 'HTML 实体字符转义与反转义',
    icon: Icons.code_rounded,
    keywords: ['html', 'entity', 'escape', 'unescape', '转义', '实体'],
  ),
  CodecSubItem(
    id: 'radix',
    label: '进制转换',
    subtitle: '2 / 8 / 10 / 16 / 36 / 62 任意大整数互转',
    icon: Icons.pin_outlined,
    keywords: ['radix', 'base', 'hex', 'binary', 'octal', 'base62', '进制', '十六进制', '二进制'],
  ),
  CodecSubItem(
    id: 'jwt',
    label: 'JWT / Punycode',
    subtitle: '本地 JWT 令牌解析与 RFC 3492 中文域名互转',
    icon: Icons.key_rounded,
    keywords: ['jwt', 'punycode', 'idn', 'bearer', 'token', '令牌', '中文域名'],
  ),
  CodecSubItem(
    id: 'recipe',
    label: '配方管道',
    subtitle: 'CyberChef 风格多步骤串联：Base64 / URL / Hex / Gzip / JSON / 正则 / 哈希',
    icon: Icons.account_tree_outlined,
    keywords: ['recipe', 'pipeline', 'cyberchef', 'chain', 'gzip', 'hex', '配方', '管道', '流水线', '串联'],
  ),
];

/// Ordered by functional module ([kToolModules]) — 38 tools total.
const List<ToolMeta> kBatch1Tools = [
  // ==================== 连通与测速 (6) ====================
  ToolMeta(
    id: ToolIds.siteCheck,
    title: '站点 / AI 连通性测试',
    shortTitle: '站点连通',
    subtitle: 'Google / YouTube / Gemini / ChatGPT / Grok 等一键测，支持代理',
    category: ToolModuleIds.perf,
    icon: Icons.language_rounded,
    tone: NpTone.accent,
    offline: false,
    keywords: [
      'site', 'check', 'youtube', 'google', 'gemini', 'grok', 'chatgpt', 'openai',
      'claude', 'github', 'twitter', 'ai', '谷歌', '油管', '连通', '站点', '自定义', '代理',
    ],
  ),
  ToolMeta(
    id: ToolIds.speedtest,
    title: '网络测速',
    shortTitle: '网络测速',
    subtitle: '无广告公网 HTTP 下载/上传测速、多节点延迟优选、自定义 LibreSpeed 与测速历史',
    category: ToolModuleIds.perf,
    icon: Icons.speed_rounded,
    tone: NpTone.ok,
    offline: false,
    badge: '升级',
    keywords: [
      'speed', 'speedtest', 'librespeed', 'cloudflare', 'http', '测速', '宽带', '下载', '上传', '延迟', '抖动',
    ],
  ),
  ToolMeta(
    id: ToolIds.bench,
    title: '专业打流',
    shortTitle: '专业打流',
    subtitle: '双端受控 TCP 多流 / UDP / 双向 / 阶梯 NDR 打流、iperf3 图形封装与历史对比',
    category: ToolModuleIds.perf,
    icon: Icons.shutter_speed_rounded,
    tone: NpTone.accent,
    offline: true,
    badge: '新',
    keywords: [
      'bench', 'benchmark', 'iperf', 'iperf3', 'lan', 'udp', 'tcp', 'ndr', 'rfc2544', 'dscp',
      '打流', '吞吐', '互测', '抖动', '丢包', '交换机',
    ],
  ),
  ToolMeta(
    id: ToolIds.monitor,
    title: '定时掉线监控',
    shortTitle: '掉线监控',
    subtitle: '周期性 Ping/TCPing 巡检、可用率统计、状态条与变更提醒',
    category: ToolModuleIds.perf,
    icon: Icons.notifications_active_outlined,
    tone: NpTone.warn,
    offline: false,
    keywords: ['monitor', 'uptime', 'alert', '监控', '掉线', '巡检', '可用率'],
  ),
  ToolMeta(
    id: ToolIds.proxyTest,
    title: '代理连通测试',
    shortTitle: '代理测试',
    subtitle: '测试 HTTP / SOCKS5 代理存活、握手延迟与真实出口 IP',
    category: ToolModuleIds.perf,
    icon: Icons.vpn_key_outlined,
    tone: NpTone.violet,
    offline: false,
    keywords: ['proxy', 'socks5', 'http', 'clash', '代理', '测速', '7890'],
  ),
  ToolMeta(
    id: ToolIds.httpDiag,
    title: 'HTTP 耗时诊断',
    shortTitle: 'HTTP诊断',
    subtitle: 'DNS / TCP / TLS / TTFB / 下载瀑布条与重定向跳转链',
    category: ToolModuleIds.perf,
    icon: Icons.speed_rounded,
    tone: NpTone.accent,
    offline: false,
    keywords: ['http', 'https', 'curl', 'ttfb', 'header', '重定向', '耗时'],
  ),

  // ==================== 局域网与无线 (4) ====================
  ToolMeta(
    id: ToolIds.portScan,
    title: '独立端口扫描',
    shortTitle: '端口扫描',
    subtitle: '扫描任意单机开放端口，或整网段快速查找指定端口',
    category: ToolModuleIds.lan,
    icon: Icons.track_changes_rounded,
    tone: NpTone.accent,
    offline: true,
    keywords: ['port', 'scan', 'nmap', 'tcp', '端口', '扫描', '网段'],
  ),
  ToolMeta(
    id: ToolIds.serviceDiscovery,
    title: 'mDNS / SSDP 发现',
    shortTitle: '服务发现',
    subtitle: '浏览局域网广播的 Bonjour / UPnP 服务（SSH/SMB/AirPlay）',
    category: ToolModuleIds.lan,
    icon: Icons.sensors_rounded,
    tone: NpTone.ok,
    offline: true,
    keywords: ['mdns', 'bonjour', 'ssdp', 'upnp', 'airplay', 'smb', '发现', '服务'],
  ),
  ToolMeta(
    id: ToolIds.wol,
    title: 'WOL 网络唤醒',
    shortTitle: '远程唤醒',
    subtitle: '发送 UDP Magic Packet 远程开机，支持保存常用主机',
    category: ToolModuleIds.lan,
    icon: Icons.power_settings_new_rounded,
    tone: NpTone.warn,
    offline: true,
    keywords: ['wol', 'wake', 'lan', 'magic', '唤醒', '开机'],
  ),
  ToolMeta(
    id: ToolIds.wifiInfo,
    title: 'Wi-Fi 扫描与分析',
    shortTitle: 'Wi-Fi扫描',
    subtitle: '查看当前链路信号、扫描周边 Wi-Fi 信道与 2.4/5/6G 拥挤度分析',
    category: ToolModuleIds.lan,
    icon: Icons.wifi_find_rounded,
    tone: NpTone.accent,
    offline: true,
    keywords: ['wifi', 'wlan', 'scan', 'rssi', 'signal', 'channel', 'ssid', 'bssid', '扫', '扫描', '信号', '信道', '频段'],
  ),

  // ==================== 域名与站长 (5) ====================
  ToolMeta(
    id: ToolIds.icp,
    title: 'ICP 备案查询',
    shortTitle: '备案查询',
    subtitle: '免 Key 一键查域名备案并支持批量与官网核验跳转',
    category: ToolModuleIds.domain,
    icon: Icons.verified_user_outlined,
    tone: NpTone.accent,
    offline: false,
    keywords: ['icp', 'beian', 'miit', '备案', '工信部', '域名'],
  ),
  ToolMeta(
    id: ToolIds.dns,
    title: 'DNS 多源对比',
    shortTitle: 'DNS对比',
    subtitle: '并发查询系统与多家 DoH 解析记录，快速发现分流与差异',
    category: ToolModuleIds.domain,
    icon: Icons.public_rounded,
    tone: NpTone.ok,
    offline: false,
    keywords: ['dns', 'dig', 'doh', 'nslookup', 'a', 'aaaa', 'cname', 'mx', 'txt', '解析'],
  ),
  ToolMeta(
    id: ToolIds.ssl,
    title: 'SSL / TLS 证书检测',
    shortTitle: 'SSL证书',
    subtitle: '单站与批量到期巡检（<30天黄/<7天红）、SNI 指定回源 IP 与 CSV/MD 导出',
    category: ToolModuleIds.domain,
    icon: Icons.lock_outline_rounded,
    tone: NpTone.warn,
    offline: false,
    badge: '升级',
    keywords: ['ssl', 'tls', 'https', 'cert', 'batch', '证书', '过期', 'sni', '批量', '巡检'],
  ),
  ToolMeta(
    id: ToolIds.whois,
    title: 'WHOIS / RDAP',
    shortTitle: 'WHOIS',
    subtitle: '查询域名注册商、到期日、NS 与状态码中文释义',
    category: ToolModuleIds.domain,
    icon: Icons.badge_outlined,
    tone: NpTone.violet,
    offline: false,
    keywords: ['whois', 'rdap', 'registrar', '域名', '注册商'],
  ),
  ToolMeta(
    id: ToolIds.ipGeo,
    title: 'IP 归属地与 ASN',
    shortTitle: 'IP归属地',
    subtitle: '单个或批量查询 IPv4/IPv6 运营商、ASN 与归属地区',
    category: ToolModuleIds.domain,
    icon: Icons.location_on_outlined,
    tone: NpTone.ok,
    offline: false,
    keywords: ['ip', 'geo', 'asn', 'isp', '归属地', '运营商'],
  ),

  // ==================== 开发与抓包 (5) ====================
  ToolMeta(
    id: ToolIds.apiDebug,
    title: 'API 调试台',
    shortTitle: 'API调试',
    subtitle: '类 Hoppscotch REST 调试、环境变量、集合与 cURL 导出',
    category: ToolModuleIds.dev,
    icon: Icons.rocket_launch_outlined,
    tone: NpTone.ok,
    offline: false,
    badge: '新',
    keywords: ['api', 'rest', 'http', 'postman', 'hoppscotch', 'curl', 'json', 'post', 'get', '调试', '接口'],
  ),
  ToolMeta(
    id: ToolIds.capture,
    title: '抓包与流量分析',
    shortTitle: '抓包分析',
    subtitle: '零 root HTTP 代理抓包、HTTPS 隧道元数据、HAR 与活跃连接',
    category: ToolModuleIds.dev,
    icon: Icons.troubleshoot_rounded,
    tone: NpTone.accent,
    offline: true,
    badge: '新',
    keywords: ['capture', 'proxy', 'charles', 'wireshark', 'har', 'traffic', 'sniff', 'packet', '抓包', '流量', '代理'],
  ),
  ToolMeta(
    id: ToolIds.regex,
    title: '正则测试器',
    shortTitle: '正则测试',
    subtitle: '实时高亮匹配、捕获组拆解、替换预览与常用模板库',
    category: ToolModuleIds.dev,
    icon: Icons.manage_search_rounded,
    tone: NpTone.violet,
    offline: true,
    badge: '新',
    keywords: ['regex', 'regexp', 'pattern', 'match', 'replace', '正则', '表达式', '匹配', '替换'],
  ),
  ToolMeta(
    id: ToolIds.socketDebug,
    title: 'Socket 调试助手',
    shortTitle: 'Socket',
    subtitle: 'TCP / TLS / UDP / WebSocket 收发、可保存报文模板库与本地规则自动应答 Mock',
    category: ToolModuleIds.dev,
    icon: Icons.terminal_rounded,
    tone: NpTone.accent,
    offline: true,
    badge: '升级',
    keywords: ['tcp', 'tls', 'udp', 'websocket', 'ws', 'socket', 'hex', 'mock', 'template', 'packetsender', '调试', '报文', '模板', '应答'],
  ),
  ToolMeta(
    id: ToolIds.reference,
    title: '端口与协议速查',
    shortTitle: '协议速查',
    subtitle: '离线秒搜常用端口、HTTP 状态码与保留/私有网段',
    category: ToolModuleIds.dev,
    icon: Icons.menu_book_rounded,
    tone: NpTone.violet,
    offline: true,
    keywords: ['port', 'http', 'status', 'rfc1918', '端口', '状态码', '字典', '速查'],
  ),

  // ==================== 计算与加密 (4) ====================
  ToolMeta(
    id: ToolIds.codec,
    title: '编码与加密',
    shortTitle: '编码加密',
    subtitle: '配方管道（CyberChef 风格）+ 时间 / UUID / 哈希 / HMAC / AES / Base64 / URL / 进制 / JWT',
    category: ToolModuleIds.calc,
    icon: Icons.code_rounded,
    tone: NpTone.warn,
    offline: true,
    badge: '升级',
    keywords: [
      'codec', 'crypto', 'md5', 'sha256', 'hmac', 'aes', 'gcm', 'cbc', 'timestamp',
      'uuid', 'guid', 'base64', 'url', 'unicode', 'html', 'radix', 'jwt', 'punycode',
      '编码', '解码', '加密', '解密', '哈希', '时间戳', '进制', '万国码',
    ],
  ),
  ToolMeta(
    id: ToolIds.subnet,
    title: '子网掩码计算',
    shortTitle: '掩码计算',
    subtitle: 'IPv4/IPv6 CIDR、反掩码、二进制条、VLSM 拆分与聚合',
    category: ToolModuleIds.calc,
    icon: Icons.calculate_rounded,
    tone: NpTone.accent,
    offline: true,
    keywords: ['cidr', 'mask', 'subnet', 'vlsm', 'ipv4', 'ipv6', '掩码', '子网', '聚合', 'eui64'],
  ),
  ToolMeta(
    id: ToolIds.converter,
    title: 'IP / MAC 换算',
    shortTitle: '地址换算',
    subtitle: 'IP 进制/整数互转，MAC 冒号/思科格式与离线厂商查询',
    category: ToolModuleIds.calc,
    icon: Icons.swap_horiz_rounded,
    tone: NpTone.ok,
    offline: true,
    keywords: ['ip', 'mac', 'hex', 'binary', 'oui', 'cisco', '进制', '厂商', '换算'],
  ),
  ToolMeta(
    id: ToolIds.bandwidthCalc,
    title: '带宽与 MTU 计算',
    shortTitle: '带宽计算',
    subtitle: 'Mbps/MB/s 换算、文件传输耗时估算与隧道 MTU/MSS 对照',
    category: ToolModuleIds.calc,
    icon: Icons.network_check_rounded,
    tone: NpTone.warn,
    offline: true,
    keywords: ['bandwidth', 'mbps', 'mtu', 'mss', 'wireguard', 'pppoe', '带宽', '网速', '传输'],
  ),

  // ==================== 网工运维 (14) ====================
  ToolMeta(
    id: ToolIds.terminal,
    title: '全协议终端',
    shortTitle: '终端工作台',
    subtitle: 'SSH/Telnet/串口/桌面本地 Shell、高亮规则、命令历史、快照拉取、SFTP 批量上传与分屏广播',
    category: ToolModuleIds.ops,
    icon: Icons.terminal_rounded,
    tone: NpTone.accent,
    offline: true,
    badge: '升级',
    keywords: [
      'ssh', 'sftp', 'telnet', 'serial', 'console', 'com', 'uart', 'tty', 'shell', 'local',
      'proxyjump', 'tunnel', 'forward', 'mstsc', 'rdp', 'split', 'broadcast', 'finalshell',
      'securecrt', 'xterm', 'putty', '终端', '串口', '本地终端', '文件传输', '跳板', '端口转发', '分屏', '广播',
    ],
  ),
  ToolMeta(
    id: ToolIds.assets,
    title: '设备资产台账',
    shortTitle: '资产台账',
    subtitle: '统一管理交换机、路由器、防火墙与服务器（零明文凭据），一键联动 SSH / MTR / SNMP / 打流 / 快照 / WOL',
    category: ToolModuleIds.ops,
    icon: Icons.inventory_2_outlined,
    tone: NpTone.violet,
    offline: true,
    badge: '新',
    keywords: [
      'asset', 'assets', 'inventory', 'cmdb', 'device', 'host', 'networkmanager', 'mstsc',
      '资产', '台账', '设备', '清册', '主机', '交换机', '路由器', '防火墙', '服务器',
    ],
  ),
  ToolMeta(
    id: ToolIds.snapshots,
    title: '配置快照库',
    shortTitle: '配置快照',
    subtitle: '本地压缩归档设备配置（SHA-256 去重），支持终端拉取/导入，任选两份直达配置 Diff 或 HTML 报告',
    category: ToolModuleIds.ops,
    icon: Icons.history_edu_rounded,
    tone: NpTone.ok,
    offline: true,
    badge: '新',
    keywords: [
      'snapshot', 'snapshots', 'backup', 'oxidized', 'config', 'archive', 'diff', 'running-config',
      '快照', '备份', '配置库', '归档', '版本', '对比', '审计',
    ],
  ),
  ToolMeta(
    id: ToolIds.fileServer,
    title: '临时 TFTP / HTTP 服务',
    shortTitle: '文件服务',
    subtitle: '机房刷固件与备份配置：共享目录、RFC 1350 TFTP/HTTP、厂商拷贝命令与 30 分钟自动关闭',
    category: ToolModuleIds.ops,
    icon: Icons.drive_folder_upload_rounded,
    tone: NpTone.ok,
    offline: true,
    badge: '新',
    keywords: ['tftp', 'http', 'server', 'firmware', 'backup', 'upload', '69', '文件服务', '固件', '共享', '备份'],
  ),
  ToolMeta(
    id: ToolIds.pmtud,
    title: '路径 MTU / 巨帧探测',
    shortTitle: 'PMTUD探测',
    subtitle: '基于 DF 标志二分探测沿途最大 MTU（含 9000 巨帧）并给出 MSS 建议',
    category: ToolModuleIds.ops,
    icon: Icons.straighten_rounded,
    tone: NpTone.accent,
    offline: true,
    badge: '新',
    keywords: ['pmtud', 'mtu', 'mss', 'jumbo', 'df', 'pppoe', 'vxlan', 'gre', '路径', '巨帧', '分片'],
  ),
  ToolMeta(
    id: ToolIds.configDiff,
    title: '配置对比 Diff',
    shortTitle: '配置对比',
    subtitle: '并排/统一视图、行内词级高亮、缩进块父级保留、噪声过滤、回滚草案与离线 HTML 报告',
    category: ToolModuleIds.ops,
    icon: Icons.difference_outlined,
    tone: NpTone.ok,
    offline: true,
    badge: '升级',
    keywords: ['diff', 'compare', 'config', 'patch', 'unified', 'switch', 'rollback', 'html', '对比', '配置', '变更', '割接', '回滚'],
  ),
  ToolMeta(
    id: ToolIds.configLint,
    title: '配置安全体检 Lint',
    shortTitle: '配置体检',
    subtitle: '纯离线扫描华为/华三/思科/锐捷配置：Telnet/默认 SNMP/弱口令/VTY ACL/MTU 不一致/重复 IP 等 17 项',
    category: ToolModuleIds.ops,
    icon: Icons.health_and_safety_outlined,
    tone: NpTone.err,
    offline: true,
    badge: '新',
    keywords: [
      'lint', 'audit', 'batfish', 'security', 'check', 'config', 'compliance', 'hardening',
      'telnet', 'snmp', 'vty', 'acl', 'mtu', 'ntp', 'syslog', '体检', '合规', '安全', '基线', '审计',
    ],
  ),
  ToolMeta(
    id: ToolIds.vendorCli,
    title: '多厂商 CLI 速查',
    shortTitle: 'CLI速查',
    subtitle: '10 大厂商（含华为 USG/华三 SecPath/山石/深信服）156 条命令对照、参数填槽与收藏',
    category: ToolModuleIds.ops,
    icon: Icons.view_column_rounded,
    tone: NpTone.violet,
    offline: true,
    badge: '升级',
    keywords: [
      'cli', 'cisco', 'huawei', 'h3c', 'ruijie', 'juniper', 'linux', 'ios', 'vrp', 'comware',
      'usg', 'secpath', 'hillstone', 'stoneos', 'sangfor', 'ngaf', 'firewall',
      'vlan', 'bgp', 'ospf', 'acl', 'stp', '思科', '华为', '华三', '锐捷', '山石', '深信服', '防火墙', '交换机', '命令', '速查',
    ],
  ),
  ToolMeta(
    id: ToolIds.opsCalc,
    title: 'Cron 与配置转换',
    shortTitle: 'Cron/YAML',
    subtitle: '5 段 Cron 中文解析与未来 10 次触发时间，JSON / YAML / TOML 互转',
    category: ToolModuleIds.ops,
    icon: Icons.data_array_rounded,
    tone: NpTone.warn,
    offline: true,
    badge: '新',
    keywords: ['cron', 'crontab', 'schedule', 'json', 'yaml', 'yml', 'toml', '定时', '计划任务', '配置转换'],
  ),
  ToolMeta(
    id: ToolIds.optical,
    title: '光功率与链路预算',
    shortTitle: '光功率',
    subtitle: 'dBm / mW 互转、光纤衰耗与余量预算，内置 12 款常见光模块参考表',
    category: ToolModuleIds.ops,
    icon: Icons.wb_iridescent_outlined,
    tone: NpTone.accent,
    offline: true,
    badge: '新',
    keywords: ['optical', 'sfp', 'qsfp', 'dbm', 'mw', 'fiber', 'tx', 'rx', '光模块', '光功率', '光纤', '衰耗'],
  ),
  ToolMeta(
    id: ToolIds.snmp,
    title: 'SNMP v1 / v2c 监控',
    shortTitle: 'SNMP巡检',
    subtitle: '纯 Dart ASN.1/BER 采集系统信息、64 位接口实时速率/错包与 OID GET/WALK',
    category: ToolModuleIds.ops,
    icon: Icons.router_outlined,
    tone: NpTone.ok,
    offline: true,
    badge: '新',
    keywords: ['snmp', 'snmpwalk', 'snmpget', 'mib', 'oid', 'ifxtable', 'switch', '交换机', '接口', '流量', '巡检'],
  ),
  ToolMeta(
    id: ToolIds.syslog,
    title: 'Syslog 日志接收器',
    shortTitle: 'Syslog',
    subtitle: '本地 UDP/TCP 监听（默认 5140），RFC 3164/5424 解析、分级正则过滤与导出',
    category: ToolModuleIds.ops,
    icon: Icons.article_outlined,
    tone: NpTone.warn,
    offline: true,
    badge: '新',
    keywords: ['syslog', 'log', 'rfc3164', 'rfc5424', '514', '5140', '日志', '接收', '告警'],
  ),
  ToolMeta(
    id: ToolIds.ipMatrix,
    title: 'IP 资产矩阵与 Diff',
    shortTitle: 'IP矩阵',
    subtitle: 'CIDR / IP 段 / CSV 并发扫描管理口，16×16 热力格与历史快照变更对比',
    category: ToolModuleIds.ops,
    icon: Icons.grid_on_rounded,
    tone: NpTone.accent,
    offline: true,
    badge: '新',
    keywords: ['ip', 'matrix', 'ipam', 'cidr', 'snapshot', 'diff', 'asset', 'heatmap', '矩阵', '资产', '热力图', '快照'],
  ),
  ToolMeta(
    id: ToolIds.twamp,
    title: 'TWAMP-Light 探测',
    shortTitle: 'TWAMP',
    subtitle: 'RFC 5357 UDP 双向延迟与抖动探测（扣除反射耗时），内置可选反射端',
    category: ToolModuleIds.ops,
    icon: Icons.compare_arrows_rounded,
    tone: NpTone.violet,
    offline: true,
    badge: '新',
    keywords: ['twamp', 'twamp-light', 'rfc5357', '862', 'sla', 'jitter', 'rtt', '反射', '抖动', '双向'],
  ),
];

const List<ToolMeta> kAllTools = kBatch1Tools;

ToolMeta? findToolMeta(String id) {
  for (final t in kBatch1Tools) {
    if (t.id == id) return t;
  }
  return null;
}

ToolModule? findToolModule(String id) {
  for (final m in kToolModules) {
    if (m.id == id) return m;
  }
  return null;
}

List<ToolMeta> toolsInModule(String moduleId) {
  return kBatch1Tools.where((t) => t.category == moduleId).toList();
}

import 'package:material_ui/material_ui.dart';

import '../models/network_models.dart';
import '../widgets/np_components.dart';

@immutable
class ToolModule {
  const ToolModule({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.tone,
  });

  final String id;
  final String title;
  final String subtitle;
  final IconData icon;
  final NpTone tone;
}

class ToolModuleIds {
  static const perf = 'perf';
  static const lan = 'lan';
  static const domain = 'domain';
  static const calc = 'calc';
  static const dev = 'dev';
}

const List<ToolModule> kToolModules = [
  ToolModule(
    id: ToolModuleIds.perf,
    title: '连通与测速',
    subtitle: 'AI/常用站点连通测试、公网与局域网测速、代理验证与持续巡检',
    icon: Icons.speed_rounded,
    tone: NpTone.ok,
  ),
  ToolModule(
    id: ToolModuleIds.lan,
    title: '局域网与无线',
    subtitle: '端口扫描、局域网服务发现、远程唤醒与 Wi-Fi 链路信号',
    icon: Icons.hub_outlined,
    tone: NpTone.accent,
  ),
  ToolModule(
    id: ToolModuleIds.domain,
    title: '域名与站长',
    subtitle: '备案查询、DNS 对比、SSL 证书、WHOIS 与 IP 归属地',
    icon: Icons.public_rounded,
    tone: NpTone.violet,
  ),
  ToolModule(
    id: ToolModuleIds.calc,
    title: '地址与计算',
    subtitle: '纯离线子网掩码、IP/MAC 格式换算与带宽 MTU 计算',
    icon: Icons.calculate_outlined,
    tone: NpTone.warn,
  ),
  ToolModule(
    id: ToolModuleIds.dev,
    title: '开发与调试',
    subtitle: 'Socket 报文收发、常用网络编解码与端口协议速查字典',
    icon: Icons.terminal_rounded,
    tone: NpTone.accent,
  ),
];

@immutable
class ToolMeta {
  const ToolMeta({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.category,
    required this.icon,
    required this.tone,
    required this.offline,
    this.keywords = const [],
  });

  final String id;
  final String title;
  final String subtitle;

  /// One of [ToolModuleIds].
  final String category;
  final IconData icon;
  final NpTone tone;
  final bool offline;
  final List<String> keywords;

  String get categoryLabel => findToolModule(category)?.title ?? '工具';
}

/// Ordered by functional module ([kToolModules]).
const List<ToolMeta> kBatch1Tools = [
  // ==================== 连通与测速 (5) ====================
  ToolMeta(
    id: ToolIds.siteCheck,
    title: '站点 / AI 连通性测试',
    subtitle: '一键测 Google、YouTube、Gemini、ChatGPT、Grok 等，支持自定义与代理',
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
    title: '网络测速 / 局域网互测',
    subtitle: '无广告公网测速（支持自定义节点）与双端局域网 TCP 吞吐互测',
    category: ToolModuleIds.perf,
    icon: Icons.shutter_speed_rounded,
    tone: NpTone.ok,
    offline: false,
    keywords: ['speed', 'speedtest', 'iperf', 'lan', '测速', '下载', '上传', '互测'],
  ),
  ToolMeta(
    id: ToolIds.monitor,
    title: '定时掉线监控',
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
    subtitle: '发送 UDP Magic Packet 远程开机，支持保存常用主机',
    category: ToolModuleIds.lan,
    icon: Icons.power_settings_new_rounded,
    tone: NpTone.warn,
    offline: true,
    keywords: ['wol', 'wake', 'lan', 'magic', '唤醒', '开机'],
  ),
  ToolMeta(
    id: ToolIds.wifiInfo,
    title: 'Wi-Fi 信号与链路',
    subtitle: '查看当前 Wi-Fi 信道、频段、速率与信号质量趋势（桌面端）',
    category: ToolModuleIds.lan,
    icon: Icons.wifi_find_rounded,
    tone: NpTone.accent,
    offline: true,
    keywords: ['wifi', 'wlan', 'rssi', 'signal', 'channel', '信号', '信道'],
  ),

  // ==================== 域名与站长 (5) ====================
  ToolMeta(
    id: ToolIds.icp,
    title: 'ICP 备案查询',
    subtitle: '单个/批量查域名备案并导出 CSV，支持官网核验跳转',
    category: ToolModuleIds.domain,
    icon: Icons.verified_user_outlined,
    tone: NpTone.accent,
    offline: false,
    keywords: ['icp', 'beian', 'miit', '备案', '工信部', '域名'],
  ),
  ToolMeta(
    id: ToolIds.dns,
    title: 'DNS 多源对比',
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
    subtitle: '查看到期天数、颁发机构、指纹，支持指定 IP 与 SNI',
    category: ToolModuleIds.domain,
    icon: Icons.lock_outline_rounded,
    tone: NpTone.warn,
    offline: false,
    keywords: ['ssl', 'tls', 'https', 'cert', '证书', '过期', 'sni'],
  ),
  ToolMeta(
    id: ToolIds.whois,
    title: 'WHOIS / RDAP',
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
    subtitle: '单个或批量查询 IPv4/IPv6 运营商、ASN 与归属地区',
    category: ToolModuleIds.domain,
    icon: Icons.location_on_outlined,
    tone: NpTone.ok,
    offline: false,
    keywords: ['ip', 'geo', 'asn', 'isp', '归属地', '运营商'],
  ),

  // ==================== 地址与计算 (3) ====================
  ToolMeta(
    id: ToolIds.subnet,
    title: '子网掩码计算',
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
    subtitle: 'Mbps/MB/s 换算、文件传输耗时估算与隧道 MTU/MSS 对照',
    category: ToolModuleIds.calc,
    icon: Icons.network_check_rounded,
    tone: NpTone.warn,
    offline: true,
    keywords: ['bandwidth', 'mbps', 'mtu', 'mss', 'wireguard', 'pppoe', '带宽', '网速', '传输'],
  ),

  // ==================== 开发与调试 (3) ====================
  ToolMeta(
    id: ToolIds.socketDebug,
    title: 'Socket 调试助手',
    subtitle: 'TCP / UDP / WebSocket 收发调试，支持 UTF-8 与 Hex 模式',
    category: ToolModuleIds.dev,
    icon: Icons.terminal_rounded,
    tone: NpTone.accent,
    offline: true,
    keywords: ['tcp', 'udp', 'websocket', 'ws', 'socket', 'hex', '调试', '报文'],
  ),
  ToolMeta(
    id: ToolIds.codec,
    title: '网络编解码工具',
    subtitle: 'URL 拆解、Punycode 中文域名、Base64 与本地 JWT 解析',
    category: ToolModuleIds.dev,
    icon: Icons.code_rounded,
    tone: NpTone.violet,
    offline: true,
    keywords: ['url', 'punycode', 'base64', 'jwt', 'decode', 'encode', '编解码', '令牌'],
  ),
  ToolMeta(
    id: ToolIds.reference,
    title: '端口与协议速查',
    subtitle: '离线秒搜常用端口、HTTP 状态码与保留/私有网段',
    category: ToolModuleIds.dev,
    icon: Icons.menu_book_rounded,
    tone: NpTone.violet,
    offline: true,
    keywords: ['port', 'http', 'status', 'rfc1918', '端口', '状态码', '字典', '速查'],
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

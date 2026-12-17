import 'package:flutter/foundation.dart';

@immutable
class PortRef {
  const PortRef(this.port, this.proto, this.name, this.desc, this.category);
  final int port;
  final String proto;
  final String name;
  final String desc;
  final String category;
}

@immutable
class HttpStatusRef {
  const HttpStatusRef(this.code, this.name, this.desc, this.group);
  final int code;
  final String name;
  final String desc;
  final String group;
}

@immutable
class CidrRef {
  const CidrRef(this.cidr, this.name, this.desc);
  final String cidr;
  final String name;
  final String desc;
}

const List<PortRef> kCommonPorts = [
  PortRef(20, 'TCP', 'FTP-Data', 'FTP 文件传输数据通道', '文件'),
  PortRef(21, 'TCP', 'FTP', 'FTP 文件传输控制通道', '文件'),
  PortRef(22, 'TCP', 'SSH', '安全远程登录 / SFTP / SCP', '远程'),
  PortRef(23, 'TCP', 'Telnet', '明文远程终端（不建议公网开放）', '远程'),
  PortRef(25, 'TCP', 'SMTP', '邮件发送协议', '邮件'),
  PortRef(53, 'TCP/UDP', 'DNS', '域名解析服务', '基础'),
  PortRef(67, 'UDP', 'DHCP Server', '动态主机配置（服务端）', '基础'),
  PortRef(68, 'UDP', 'DHCP Client', '动态主机配置（客户端）', '基础'),
  PortRef(69, 'UDP', 'TFTP', '简单文件传输协议', '文件'),
  PortRef(80, 'TCP', 'HTTP', '明文超文本传输协议', 'Web'),
  PortRef(110, 'TCP', 'POP3', '邮件接收协议', '邮件'),
  PortRef(123, 'UDP', 'NTP', '网络时间同步协议', '基础'),
  PortRef(135, 'TCP', 'MS-RPC', 'Windows RPC 端点映射', '系统'),
  PortRef(139, 'TCP', 'NetBIOS', 'NetBIOS 会话服务', '系统'),
  PortRef(143, 'TCP', 'IMAP', '交互式邮件访问协议', '邮件'),
  PortRef(161, 'UDP', 'SNMP', '简单网络管理协议', '运维'),
  PortRef(389, 'TCP/UDP', 'LDAP', '轻量目录访问协议', '系统'),
  PortRef(443, 'TCP/UDP', 'HTTPS', '加密 Web 服务（TCP TLS / UDP QUIC）', 'Web'),
  PortRef(445, 'TCP', 'SMB', 'Windows / Samba 局域网文件共享', '文件'),
  PortRef(465, 'TCP', 'SMTPS', 'SSL 加密邮件发送', '邮件'),
  PortRef(514, 'UDP', 'Syslog', '系统日志收集', '运维'),
  PortRef(554, 'TCP/UDP', 'RTSP', '实时流媒体（监控摄像头）', '媒体'),
  PortRef(587, 'TCP', 'SMTP Submit', '邮件提交（STARTTLS）', '邮件'),
  PortRef(631, 'TCP/UDP', 'IPP / CUPS', '网络打印 / AirPrint', '系统'),
  PortRef(853, 'TCP', 'DoT', 'DNS over TLS 加密解析', '基础'),
  PortRef(873, 'TCP', 'rsync', '增量文件同步', '文件'),
  PortRef(993, 'TCP', 'IMAPS', 'SSL 加密 IMAP', '邮件'),
  PortRef(995, 'TCP', 'POP3S', 'SSL 加密 POP3', '邮件'),
  PortRef(1080, 'TCP/UDP', 'SOCKS', 'SOCKS5 代理默认端口', '代理'),
  PortRef(1194, 'UDP/TCP', 'OpenVPN', 'OpenVPN 默认端口', '代理'),
  PortRef(1433, 'TCP', 'SQL Server', 'Microsoft SQL Server 数据库', '数据库'),
  PortRef(1521, 'TCP', 'Oracle', 'Oracle 数据库监听', '数据库'),
  PortRef(1883, 'TCP', 'MQTT', '物联网消息队列（明文）', '运维'),
  PortRef(2049, 'TCP/UDP', 'NFS', 'Linux / NAS 网络文件系统', '文件'),
  PortRef(2375, 'TCP', 'Docker', 'Docker Engine API（明文，勿公网暴露）', '开发'),
  PortRef(2376, 'TCP', 'Docker TLS', 'Docker Engine TLS API', '开发'),
  PortRef(3000, 'TCP', 'Dev / Grafana', '常见 Node / Grafana 开发端口', '开发'),
  PortRef(3128, 'TCP', 'Squid', 'HTTP 代理服务器', '代理'),
  PortRef(3306, 'TCP', 'MySQL', 'MySQL / MariaDB 数据库', '数据库'),
  PortRef(3389, 'TCP/UDP', 'RDP', 'Windows 远程桌面', '远程'),
  PortRef(4000, 'TCP', 'Dev HTTP', '常见本地开发服务端口', '开发'),
  PortRef(5000, 'TCP', 'DSM / Flask', '群晖 NAS HTTP / Flask 开发端口', 'Web'),
  PortRef(5001, 'TCP', 'DSM HTTPS', '群晖 NAS HTTPS 管理页', 'Web'),
  PortRef(5173, 'TCP', 'Vite', 'Vite 前端开发服务器', '开发'),
  PortRef(51820, 'UDP', 'WireGuard', 'WireGuard VPN 默认端口', '代理'),
  PortRef(5201, 'TCP/UDP', 'iPerf3', 'iPerf3 网络带宽测速', '运维'),
  PortRef(5353, 'UDP', 'mDNS', 'Bonjour / 组播 DNS 发现', '基础'),
  PortRef(5432, 'TCP', 'PostgreSQL', 'PostgreSQL 数据库', '数据库'),
  PortRef(5555, 'TCP', 'ADB', 'Android 无线调试桥', '开发'),
  PortRef(5672, 'TCP', 'RabbitMQ', 'AMQP 消息队列', '数据库'),
  PortRef(5900, 'TCP', 'VNC', '远程桌面共享 / 屏幕共享', '远程'),
  PortRef(6379, 'TCP', 'Redis', 'Redis 内存数据库', '数据库'),
  PortRef(6443, 'TCP', 'Kubernetes', 'K8s API Server', '运维'),
  PortRef(7000, 'TCP', 'AirPlay / frp', 'AirPlay 投屏 / frp 常用控制端口', '媒体'),
  PortRef(7890, 'TCP/UDP', 'Clash / Mihomo', '常见本地混合代理端口', '代理'),
  PortRef(8000, 'TCP', 'HTTP-Alt', '常用备用 Web / Django 端口', 'Web'),
  PortRef(8006, 'TCP', 'Proxmox VE', 'PVE 虚拟化 Web 管理台', '运维'),
  PortRef(8080, 'TCP', 'HTTP-Alt', 'Tomcat / qBittorrent / 代理备用端口', 'Web'),
  PortRef(8096, 'TCP', 'Jellyfin', 'Jellyfin / Emby 媒体服务器', '媒体'),
  PortRef(8123, 'TCP', 'Home Assistant', '智能家居中控 Web', 'Web'),
  PortRef(8443, 'TCP', 'HTTPS-Alt', '备用 HTTPS 管理端口', 'Web'),
  PortRef(8888, 'TCP', 'Dev / Panel', '常见面板 / Jupyter / 代理端口', '开发'),
  PortRef(9000, 'TCP', 'MinIO / PHP', 'PHP-FPM / Portainer / MinIO API', '开发'),
  PortRef(9090, 'TCP', 'Prometheus', 'Prometheus 监控 / Cockpit', '运维'),
  PortRef(9100, 'TCP', 'JetDirect', '网络打印机 RAW 端口 / Node Exporter', '系统'),
  PortRef(9200, 'TCP', 'Elasticsearch', 'ES HTTP REST 接口', '数据库'),
  PortRef(9443, 'TCP', 'Portainer TLS', 'Portainer HTTPS 管理台', '运维'),
  PortRef(10808, 'TCP', 'SOCKS-Alt', '常见本地代理 SOCKS 端口', '代理'),
  PortRef(27017, 'TCP', 'MongoDB', 'MongoDB 文档数据库', '数据库'),
  PortRef(32400, 'TCP', 'Plex', 'Plex 媒体服务器', '媒体'),
];

const Map<int, String> kPortServiceMap = {
  21: 'FTP', 22: 'SSH', 23: 'Telnet', 25: 'SMTP', 53: 'DNS', 80: 'HTTP',
  110: 'POP3', 135: 'MS-RPC', 139: 'NetBIOS', 143: 'IMAP', 389: 'LDAP',
  443: 'HTTPS', 445: 'SMB', 465: 'SMTPS', 548: 'AFP', 554: 'RTSP',
  587: 'SMTP', 631: 'IPP', 853: 'DoT', 873: 'rsync', 993: 'IMAPS',
  995: 'POP3S', 1080: 'SOCKS5', 1433: 'MSSQL', 1521: 'Oracle', 1883: 'MQTT',
  2049: 'NFS', 2222: 'SSH-Alt', 2375: 'Docker', 3000: 'HTTP/App',
  3128: 'Proxy', 3306: 'MySQL', 3389: 'RDP', 4000: 'HTTP-Dev',
  5000: 'DSM/HTTP', 5001: 'DSM/HTTPS', 5173: 'Vite', 5201: 'iPerf3',
  5432: 'PostgreSQL', 5555: 'ADB', 5672: 'RabbitMQ', 5900: 'VNC',
  6379: 'Redis', 6443: 'K8s API', 7000: 'AirPlay', 7890: 'Proxy',
  8000: 'HTTP-Alt', 8006: 'PVE', 8080: 'HTTP-Alt', 8081: 'HTTP-Alt',
  8096: 'Jellyfin', 8123: 'HomeAssistant', 8443: 'HTTPS-Alt', 8888: 'HTTP-Alt',
  9000: 'HTTP/MinIO', 9090: 'Prometheus', 9100: 'JetDirect', 9200: 'Elasticsearch',
  9443: 'HTTPS-Alt', 10808: 'SOCKS5', 27017: 'MongoDB', 32400: 'Plex',
};

String serviceNameForPort(int port) => kPortServiceMap[port] ?? 'TCP';

const Map<String, List<int>> kPortPresets = {
  'top50': [
    21, 22, 23, 25, 53, 80, 110, 135, 139, 143, 443, 445, 548, 554, 631,
    853, 993, 995, 1080, 1433, 1883, 2049, 2222, 3000, 3128, 3306, 3389,
    5000, 5001, 5173, 5201, 5432, 5555, 5900, 6379, 6443, 7000, 7890,
    8000, 8006, 8080, 8081, 8096, 8123, 8443, 8888, 9000, 9090, 9100, 27017,
  ],
  'web': [80, 443, 8000, 8006, 8080, 8081, 8096, 8123, 8443, 8888, 9000, 9443, 5000, 5001, 3000, 32400],
  'db': [1433, 1521, 3306, 5432, 5672, 6379, 9000, 9200, 27017, 1883],
  'dev': [22, 80, 443, 2375, 2376, 3000, 4000, 5000, 5173, 5432, 5555, 6379, 7890, 8000, 8080, 8888, 9000, 9090],
};

const List<HttpStatusRef> kHttpStatuses = [
  HttpStatusRef(100, 'Continue', '客户端可继续发送请求体', '1xx'),
  HttpStatusRef(101, 'Switching Protocols', '正在切换协议（如 WebSocket）', '1xx'),
  HttpStatusRef(200, 'OK', '请求成功', '2xx'),
  HttpStatusRef(201, 'Created', '已创建新资源', '2xx'),
  HttpStatusRef(204, 'No Content', '成功但无返回内容', '2xx'),
  HttpStatusRef(206, 'Partial Content', '范围请求部分内容（断点续传）', '2xx'),
  HttpStatusRef(301, 'Moved Permanently', '永久重定向（浏览器会缓存）', '3xx'),
  HttpStatusRef(302, 'Found', '临时重定向', '3xx'),
  HttpStatusRef(304, 'Not Modified', '资源未修改，使用本地缓存', '3xx'),
  HttpStatusRef(307, 'Temporary Redirect', '临时重定向（保持原 HTTP 方法）', '3xx'),
  HttpStatusRef(308, 'Permanent Redirect', '永久重定向（保持原 HTTP 方法）', '3xx'),
  HttpStatusRef(400, 'Bad Request', '请求语法或参数错误', '4xx'),
  HttpStatusRef(401, 'Unauthorized', '未认证或凭证失效', '4xx'),
  HttpStatusRef(403, 'Forbidden', '无权限访问（常见于 WAF / 防盗链）', '4xx'),
  HttpStatusRef(404, 'Not Found', '目标资源不存在', '4xx'),
  HttpStatusRef(405, 'Method Not Allowed', '请求方法不被允许', '4xx'),
  HttpStatusRef(408, 'Request Timeout', '请求超时', '4xx'),
  HttpStatusRef(409, 'Conflict', '资源状态冲突', '4xx'),
  HttpStatusRef(413, 'Payload Too Large', '请求体超过限制（检查 Nginx client_max_body_size）', '4xx'),
  HttpStatusRef(422, 'Unprocessable Entity', '语义/字段校验失败', '4xx'),
  HttpStatusRef(429, 'Too Many Requests', '触发频率限制 / 限流', '4xx'),
  HttpStatusRef(451, 'Unavailable For Legal Reasons', '因法律合规原因不可用', '4xx'),
  HttpStatusRef(500, 'Internal Server Error', '服务端内部异常', '5xx'),
  HttpStatusRef(502, 'Bad Gateway', '网关从上游收到无效响应（检查反代后端是否存活）', '5xx'),
  HttpStatusRef(503, 'Service Unavailable', '服务暂不可用或维护中', '5xx'),
  HttpStatusRef(504, 'Gateway Timeout', '网关等待上游响应超时', '5xx'),
  HttpStatusRef(521, 'Web Server Is Down', 'Cloudflare 无法连接源站', '5xx'),
  HttpStatusRef(522, 'Connection Timed Out', 'Cloudflare 连接源站 TCP 超时', '5xx'),
  HttpStatusRef(525, 'SSL Handshake Failed', 'Cloudflare 与源站 TLS 握手失败', '5xx'),
];

const List<CidrRef> kReservedCidrs = [
  CidrRef('0.0.0.0/8', '本网络 / 默认', '用于默认路由或监听所有 IPv4 网卡'),
  CidrRef('10.0.0.0/8', 'RFC 1918 私网 A 类', '企业/云厂商常用大规模内网（约 1677 万地址）'),
  CidrRef('100.64.0.0/10', 'RFC 6598 CGNAT', '运营商级 NAT 内网、Tailscale 常用段'),
  CidrRef('127.0.0.0/8', 'Loopback 回环', '本机回环通信（常用 127.0.0.1）'),
  CidrRef('169.254.0.0/16', 'APIPA 链路本地', 'DHCP 获取失败时自动分配的本地地址'),
  CidrRef('172.16.0.0/12', 'RFC 1918 私网 B 类', 'Docker 默认网桥与中型内网常用段'),
  CidrRef('192.0.2.0/24', 'TEST-NET-1', '文档与示例保留网段'),
  CidrRef('192.168.0.0/16', 'RFC 1918 私网 C 类', '家庭路由器与小型局域网默认段'),
  CidrRef('198.18.0.0/15', 'RFC 2544 基准测试', '常被透明代理 / Fake-IP 使用'),
  CidrRef('203.0.113.0/24', 'TEST-NET-3', '文档与示例保留网段'),
  CidrRef('224.0.0.0/4', 'IPv4 组播', 'Multicast 组播段（如 mDNS 224.0.0.251）'),
  CidrRef('255.255.255.255/32', '受限广播', '当前子网二层广播（如 WOL / DHCP）'),
  CidrRef('::1/128', 'IPv6 回环', 'IPv6 本机回环地址'),
  CidrRef('::ffff:0:0/96', 'IPv4 映射 IPv6', '双栈 Socket 映射 IPv4 地址前缀'),
  CidrRef('2000::/3', 'IPv6 GUA 公网', '全球单播可路由地址（2000::–3fff::）'),
  CidrRef('2001:db8::/32', 'IPv6 文档保留', '示例与测试专用前缀'),
  CidrRef('fc00::/7', 'IPv6 ULA 唯一本地', 'IPv6 私有内网地址（常用 fd00::/8）'),
  CidrRef('fe80::/10', 'IPv6 Link-Local', '仅当前链路有效，不可跨路由转发'),
  CidrRef('ff00::/8', 'IPv6 组播', '邻居发现等组播通信'),
];

const Map<String, String> kRouteFlagDescriptions = {
  'U': 'U 启用 (Up)',
  'G': 'G 经网关 (Gateway)',
  'H': 'H 主机路由 (Host)',
  'S': 'S 静态 (Static)',
  'R': 'R 拒绝 (Reject)',
  'D': 'D 动态创建 (Dynamic)',
  'M': 'M 被重定向修改',
  'C': 'C 生成克隆路由',
  'c': 'c 协议克隆 (Cloning)',
  'L': 'L 链路层 (Link)',
  'g': 'g 全局作用域 (Global)',
  'I': 'I 接口作用域 (IFSCOPE)',
  'm': 'm 组播 (Multicast)',
  'b': 'b 广播 (Broadcast)',
  'W': 'W 克隆生成',
  'a': 'a 需 ARP 解析',
  'i': 'i 接口路由',
};

String decodeRouteFlags(String flags) {
  if (flags.isEmpty || flags == '—') return '无标志位';
  return flags
      .split('')
      .map((c) => kRouteFlagDescriptions[c] ?? c)
      .join(' · ');
}

const Map<String, String> kDomainStatusZh = {
  'active': '正常活跃',
  'ok': '正常（无锁定）',
  'clienttransferprohibited': '禁止转移（注册商锁）',
  'clientdeleteprohibited': '禁止删除（注册商锁）',
  'clientupdateprohibited': '禁止修改（注册商锁）',
  'clienthold': '客户端暂停解析',
  'clientrenewprohibited': '禁止续费（注册商锁）',
  'servertransferprohibited': '禁止转移（注册局锁）',
  'serverdeleteprohibited': '禁止删除（注册局锁）',
  'serverupdateprohibited': '禁止修改（注册局锁）',
  'serverhold': '注册局暂停解析',
  'redemptionperiod': '赎回期',
  'pendingdelete': '待删除',
  'pendingtransfer': '转移中',
  'autorenewperiod': '自动续费宽限期',
};

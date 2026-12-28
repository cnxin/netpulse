mod commands;
mod mcp;
mod output;
mod tui;

use std::io::IsTerminal;

use clap::{CommandFactory, Parser, Subcommand};
use output::Printer;

#[derive(Parser)]
#[command(
    name = "netpulse",
    version,
    about = "NetPulse CLI & 交互式终端 — 跨平台网络诊断、网工运维与割接精准时钟",
    long_about = "NetPulse CLI & 交互式终端（共享 netpulse-core Rust 原生引擎）。\n直接运行 `netpulse`（交互 TTY 下）将进入全屏交互式工作台 `netpulse tui`；传入子命令则以高速命令行模式运行，支持 --json / --jsonl / --csv 供脚本与 CI 管道集成。"
)]
struct Cli {
    /// 输出完整 JSON（适合 jq / 自动化脚本）
    #[arg(long, global = true)]
    json: bool,

    /// 逐条流式输出 JSON Lines（适合 ping / trace / twamp / syslog）
    #[arg(long, global = true)]
    jsonl: bool,

    /// 以 CSV 表格格式输出
    #[arg(long, global = true)]
    csv: bool,

    /// 禁用 ANSI 彩色输出
    #[arg(long, global = true)]
    no_color: bool,

    /// 精简输出（省略标题与汇总）
    #[arg(short, long, global = true)]
    quiet: bool,

    #[command(subcommand)]
    command: Option<Commands>,
}

#[derive(Subcommand)]
enum Commands {
    /// 启动全屏交互式终端工作台（概览 / Ping 波形 / 路由追踪 / 扫描 / TLS / Syslog / 割接时钟）
    Tui {
        /// 启动后直接进入「时钟与割接」页面
        #[arg(long)]
        clock: bool,
    },

    /// ICMP Ping 连通性与延迟探测
    Ping {
        /// 目标主机或 IP
        host: String,
        /// 探测次数（0 表示持续运行直到 Ctrl+C）
        #[arg(short, long, default_value_t = 4)]
        count: u32,
        /// 发包间隔（毫秒）
        #[arg(short, long, default_value_t = 1000)]
        interval: u64,
        /// 单次超时（毫秒）
        #[arg(short, long, default_value_t = 2000)]
        timeout: u64,
        /// ICMP 载荷包大小（字节，0–8972，如 64 / 512 / 1400 / 1472）
        #[arg(short = 's', long = "size")]
        size: Option<u16>,
        /// 自定义 TTL（1–255）
        #[arg(long)]
        ttl: Option<u8>,
    },

    /// TCP 端口握手延迟探测（支持 host port 或 host:port）
    Tcping {
        /// 目标主机（或 host:port）
        host: String,
        /// 目标端口（若 host 已带 :port 可省略）
        port: Option<u16>,
        /// 探测次数（0 表示持续运行）
        #[arg(short, long, default_value_t = 4)]
        count: u32,
        /// 探测间隔（毫秒）
        #[arg(short, long, default_value_t = 1000)]
        interval: u64,
        /// 单次超时（毫秒）
        #[arg(short, long, default_value_t = 2000)]
        timeout: u64,
    },

    /// 逐跳流式路由追踪（Traceroute）
    Trace {
        /// 目标主机或 IP
        host: String,
        /// 最大跳数 (1–30)
        #[arg(short = 'm', long, default_value_t = 20)]
        max_hops: u8,
        /// 单跳超时（毫秒）
        #[arg(short, long, default_value_t = 1500)]
        timeout: u64,
    },

    /// 路径 MTU / 巨型帧探测（DF 不分片二分探测）
    Pmtud {
        /// 目标主机或 IP
        host: String,
        /// 探测上限 MTU（如 1500 或 9000）
        #[arg(long, default_value_t = 1500)]
        max_mtu: u16,
        /// 单次探测超时（毫秒）
        #[arg(short, long, default_value_t = 1500)]
        timeout: u64,
    },

    /// RFC 5357 TWAMP-Light 双向 SLA 延迟/抖动探测与反射端
    Twamp {
        #[command(subcommand)]
        action: TwampAction,
    },

    /// 局域网设备扫描（省略 CIDR 时自动识别本机网卡真实网段）
    Lan {
        /// 目标 IPv4 CIDR（如 192.168.1.0/24）
        cidr: Option<String>,
        /// 单端口超时（毫秒）
        #[arg(short, long, default_value_t = 350)]
        timeout: u64,
        /// 并发协程数
        #[arg(long, default_value_t = 96)]
        concurrency: usize,
    },

    /// 高并发 TCP 端口扫描与 Banner 识别
    Scan {
        /// 目标主机或 IP
        host: String,
        /// 端口列表/区间或预设（top / web / db / 22,80,443 / 1-1024）
        #[arg(short, long, default_value = "top")]
        ports: String,
        /// 单端口超时（毫秒）
        #[arg(short, long, default_value_t = 450)]
        timeout: u64,
        /// 并发协程数
        #[arg(long, default_value_t = 96)]
        concurrency: usize,
    },

    /// IP 资产矩阵并发扫描（支持 CIDR / IP区间 / @assets.csv）
    Matrix {
        /// CIDR、IP 段（10.0.0.1-50）或 @文件路径
        spec: String,
        /// 探测端口列表
        #[arg(short, long, default_value = "22,80,443,445,3389")]
        ports: String,
        /// 超时（毫秒）
        #[arg(short, long, default_value_t = 500)]
        timeout: u64,
        /// 并发数
        #[arg(long, default_value_t = 64)]
        concurrency: usize,
    },

    /// 局域网 mDNS / Bonjour / SSDP 服务发现
    Discover {
        /// 采集等待时长（毫秒）
        #[arg(short, long, default_value_t = 2200)]
        duration_ms: u64,
        /// 自定义 mDNS 服务类型（如 _http._tcp.local）
        #[arg(long)]
        service: Option<String>,
    },

    /// WOL 局域网魔术包远程唤醒（兼容华为 0835-712e-4913 等全部 MAC 格式）
    Wol {
        /// 目标网卡 MAC 地址
        mac: String,
        /// 广播地址（默认 255.255.255.255）
        #[arg(short, long)]
        broadcast: Option<String>,
        /// 目标 UDP 端口（默认 9）
        #[arg(short, long, default_value_t = 9)]
        port: u16,
    },

    /// SSL / TLS 证书链与到期天数检测
    Tls {
        /// 目标域名或 IP
        host: String,
        /// 端口（默认 443）
        #[arg(short, long, default_value_t = 443)]
        port: u16,
        /// 自定义 SNI 主机名
        #[arg(long)]
        sni: Option<String>,
        /// 指定回源连接 IP
        #[arg(long)]
        resolve_ip: Option<String>,
        /// 超时（毫秒）
        #[arg(short, long, default_value_t = 6000)]
        timeout: u64,
        /// 证书剩余天数告警阈值（低于该天数退出码返回 1）
        #[arg(long)]
        warn_days: Option<i64>,
    },

    /// HTTP 细分耗时诊断（DNS / TCP / TLS / TTFB / 传输）
    Http {
        /// 目标 URL
        url: String,
        /// HTTP 方法
        #[arg(short = 'X', long, default_value = "GET")]
        method: String,
        /// 禁用自动跟随重定向
        #[arg(long)]
        no_redirect: bool,
        /// 指定回源解析 IP
        #[arg(long)]
        resolve_ip: Option<String>,
        /// 超时（毫秒）
        #[arg(short, long, default_value_t = 10000)]
        timeout: u64,
    },

    /// HTTP / HTTPS / SOCKS5 代理连通性与出口 IP 测试
    Proxy {
        /// 代理地址（如 socks5://127.0.0.1:7890）
        proxy_url: String,
        /// 探测目标站点（可重复传入多次）
        #[arg(long = "target")]
        targets: Vec<String>,
        /// 超时（毫秒）
        #[arg(short, long, default_value_t = 8000)]
        timeout: u64,
    },

    /// TCP / TLS / UDP 原始报文收发调试
    Sock {
        /// 协议（tcp / tls / udp）
        protocol: String,
        /// 目标主机
        host: String,
        /// 目标端口
        port: u16,
        /// 待发送载荷
        #[arg(long, default_value = "")]
        send: String,
        /// 载荷是否为 Hex 十六进制
        #[arg(long)]
        hex: bool,
        /// 结尾换行符（none / lf / crlf）
        #[arg(long, default_value = "none")]
        newline: String,
        /// 超时（毫秒）
        #[arg(short, long, default_value_t = 5000)]
        timeout: u64,
    },

    /// 查看本机网卡、真实掩码、网关、路由表、监听端口与 ARP
    Sysinfo {
        /// 附带完整系统路由表
        #[arg(long)]
        routes: bool,
        /// 附带本机监听端口与进程 PID
        #[arg(long)]
        ports: bool,
        /// 附带 ARP 邻居表
        #[arg(long)]
        arp: bool,
        /// 全部显示（等价于 --routes --ports --arp）
        #[arg(short, long)]
        all: bool,
    },

    /// 本地 Syslog (UDP/TCP) 实时日志接收与过滤
    Syslog {
        /// 监听端口（默认 5140，免 root）
        #[arg(short, long, default_value_t = 5140)]
        port: u16,
        /// 禁用 UDP 监听
        #[arg(long)]
        no_udp: bool,
        /// 禁用 TCP 监听
        #[arg(long)]
        no_tcp: bool,
        /// 仅绑定 127.0.0.1 回环地址
        #[arg(long)]
        loopback: bool,
        /// 关键词过滤
        #[arg(short, long)]
        filter: Option<String>,
        /// 最高严重级编号（0=Emerg .. 7=Debug，默认 7 全部）
        #[arg(long, default_value_t = 7)]
        max_sev: u8,
    },

    /// 临时 TFTP / HTTP 机房固件与配置共享服务（带沙盒与自动停止）
    Serve {
        /// 共享根目录（省略时使用默认临时目录）
        dir: Option<String>,
        /// HTTP 端口
        #[arg(long, default_value_t = 8080)]
        http_port: u16,
        /// TFTP UDP 端口
        #[arg(long, default_value_t = 6969)]
        tftp_port: u16,
        /// 关闭 HTTP
        #[arg(long)]
        no_http: bool,
        /// 关闭 TFTP
        #[arg(long)]
        no_tftp: bool,
        /// 允许设备上传备份文件
        #[arg(long)]
        allow_upload: bool,
        /// 自动关闭倒计时（分钟）
        #[arg(long, default_value_t = 30)]
        auto_stop: u64,
    },

    /// 纯离线 IPv4 CIDR / 子网掩码计算器
    Calc {
        /// CIDR 或 IP/点分掩码（如 192.168.10.25/24）
        cidr: String,
    },

    /// 纯离线 MAC 地址格式转换（含华为 0835-712e-4913、思科点分、OUI 与 EUI-64）
    Mac {
        /// 任意格式 MAC 地址
        mac: String,
    },

    /// 精准时钟、全球世界时间、SNTP 只读校时、割接倒计时与打点秒表
    Clock {
        /// 自定义世界时钟时区列表（逗号分隔，支持 IANA 与 UTC±HH:MM）
        #[arg(long = "tz")]
        zones: Vec<String>,
        /// 主时钟时区（默认自动识别本机 OS 时区）
        #[arg(long)]
        primary_tz: Option<String>,
        /// 使用指定 NTP 服务器进行只读校时偏移（不修改系统时间）
        #[arg(long)]
        ntp: Option<String>,
        /// 设定自定义基准时间（YYYY-MM-DD HH:MM:SS 或 HH:MM:SS）
        #[arg(long = "set")]
        set_time: Option<String>,
        /// 12 小时制显示
        #[arg(long = "12h")]
        use_12h: bool,
        /// 显示毫秒
        #[arg(long)]
        ms: bool,
        /// 仅打印一次后退出（适合脚本）
        #[arg(long)]
        once: bool,
        #[command(subcommand)]
        action: Option<ClockAction>,
    },

    /// 检查并执行 CLI 原地自更新（强制 SHA-256 校验）
    SelfUpdate {
        /// 仅检查版本，不下载替换
        #[arg(long)]
        check: bool,
        /// 更新通道（auto / prerelease / stable）
        #[arg(long, default_value = "auto")]
        channel: String,
        /// 自定义 HTTPS 加速镜像前缀
        #[arg(long)]
        mirror: Option<String>,
        /// 自定义代理 URL
        #[arg(long)]
        proxy: Option<String>,
    },

    /// ICP 备案查询（原生无 CORS，支持批量域名与自定义 API）
    Icp {
        /// 一个或多个域名
        domains: Vec<String>,
        /// 可选自定义 API 模板（支持 {domain} 占位符）
        #[arg(long)]
        api: Option<String>,
        /// 可选自定义接口 Authorization 请求头
        #[arg(long)]
        auth: Option<String>,
    },

    /// SNMP v1 / v2c / v3 (USM) 网络设备巡检、MIB Walk 与 OID GET
    Snmp {
        /// 设备 IP 或主机名
        host: String,
        /// UDP 端口（默认 161）
        #[arg(short, long, default_value_t = 161)]
        port: u16,
        /// SNMP 协议版本（v1 / v2c / v3）
        #[arg(short = 'V', long, default_value = "v2c")]
        snmp_version: String,
        /// v1/v2c Community 团体字
        #[arg(short, long, default_value = "public")]
        community: String,
        /// v3 USM 用户名
        #[arg(short = 'u', long)]
        user: Option<String>,
        /// v3 安全级别（noAuthNoPriv / authNoPriv / authPriv）
        #[arg(short = 'l', long, default_value = "authPriv")]
        sec_level: String,
        /// v3 认证协议（md5 / sha1 / sha256）
        #[arg(short = 'a', long, default_value = "sha1")]
        auth_proto: String,
        /// v3 认证口令
        #[arg(short = 'A', long)]
        auth_pass: Option<String>,
        /// v3 AES-128 加密口令
        #[arg(short = 'X', long)]
        priv_pass: Option<String>,
        /// 超时（毫秒）
        #[arg(short, long, default_value_t = 3000)]
        timeout: u64,
        #[command(subcommand)]
        action: SnmpAction,
    },

    /// 专业双端流量打流与 iperf3 封装（TCP 1–16 多流 / UDP 限速抖动丢包）
    Bench {
        #[command(subcommand)]
        action: BenchAction,
    },

    /// 零证书本地 HTTP/CONNECT 抓包代理（支持 HAR 1.2 导出）与活跃连接查看
    Capture {
        #[command(subcommand)]
        action: Option<CaptureAction>,
        /// 代理监听端口（默认 8888）
        #[arg(short, long, default_value_t = 8888)]
        port: u16,
        /// 允许局域网其他设备接入（绑定 0.0.0.0）
        #[arg(long)]
        lan: bool,
        /// 退出时自动导出 HAR 1.2 文件路径
        #[arg(long)]
        har_out: Option<String>,
    },

    /// Wi-Fi 当前无线链路与 2.4G / 5G 周边 AP 信道拥挤度分析
    Wifi,

    /// 纯 Rust SSH 交互式终端（支持老旧交换机算法与 OpenSSH / PuTTY PPK 私钥）
    Ssh {
        /// 目标（user@host 或 host）
        target: String,
        /// SSH 端口（默认 22）
        #[arg(short, long, default_value_t = 22)]
        port: u16,
        /// 用户名（若 target 未含 user@ 则使用此项）
        #[arg(short = 'l', long)]
        user: Option<String>,
        /// 私钥文件路径（支持 PEM / OpenSSH / PuTTY .ppk）
        #[arg(short = 'i', long)]
        identity: Option<String>,
        /// 连接超时（毫秒）
        #[arg(short, long, default_value_t = 12000)]
        timeout: u64,
    },

    /// RFC 854 Telnet 交互式终端（交换机 / OLT / 带外 Console）
    Telnet {
        /// 设备 IP 或主机名
        host: String,
        /// Telnet 端口（默认 23）
        #[arg(default_value_t = 23)]
        port: u16,
        /// 连接超时（毫秒）
        #[arg(short, long, default_value_t = 10000)]
        timeout: u64,
    },

    /// 串口 Console 交互终端（省略设备名或传入 --list 枚举本机串口）
    Serial {
        /// 串口设备路径（如 COM3 或 /dev/cu.usbserial-*）
        device: Option<String>,
        /// 波特率（交换机 Console 默认 9600）
        #[arg(short, long, default_value_t = 9600)]
        baud: u32,
        /// 仅列出本机可用串口设备
        #[arg(short, long)]
        list: bool,
    },

    /// 流式大日志检索、按行跳转、上下文过滤导出与 Hex 切片查看（支持 GBK/UTF-8/UTF-16）
    Log {
        #[command(subcommand)]
        action: LogAction,
    },

    /// 离线网络设备配置安全基线体检（支持华为/华三/思科/国产防火墙与自定义规则包，适合 CI 门禁）
    Lint {
        /// 配置文件路径（自动识别 UTF-8 / GBK / UTF-16）
        path: String,
        /// 指定厂商（auto / huawei / h3c / cisco / juniper / huawei-usg）
        #[arg(long)]
        vendor: Option<String>,
        /// 额外加载的声明式规则包文件（JSON 格式，与 GUI 规则扩展同源）
        #[arg(long = "rules-file")]
        rules_file: Option<String>,
        /// 不自动加载本机已启用的 NetPulse 规则扩展
        #[arg(long)]
        no_plugins: bool,
        /// 最低及格分阈值（低于该分数以非零退出码退出，适合 CI）
        #[arg(long)]
        fail_below: Option<u8>,
    },

    /// 离线 PCAP / PCAPNG 抓包诊断体检与流量摘要
    Shark {
        #[command(subcommand)]
        action: SharkAction,
    },

    /// 启动内置只读 MCP 协议服务（stdio JSON-RPC 2.0，供 Claude Code / Cursor / Antigravity 等 AI 客户端直接调用诊断工具）
    Mcp,
}

#[derive(Subcommand)]
enum SharkAction {
    /// 分析离线 .pcap / .pcapng 文件并输出协议分布、Top 会话与 TCP/DNS 异常诊断
    Inspect {
        /// 抓包文件路径（.pcap / .pcapng）
        path: String,
    },
}

#[derive(Subcommand)]
enum LogAction {
    /// 索引并查看大文件元信息与编码检测（行数、字节数、UTF-8/GBK/UTF-16）
    Open {
        /// 日志或配置文件路径
        path: String,
        /// 强制指定字符集（auto / utf-8 / gb18030 / utf-16le / utf-16be）
        #[arg(long)]
        charset: Option<String>,
    },
    /// 按行号定点读取指定区间（基于检查点索引，数 GB 文件恒定低内存）
    Lines {
        /// 文件路径
        path: String,
        /// 起始行号（1-based）
        #[arg(short = 'n', long, default_value_t = 1)]
        start: usize,
        /// 读取行数（1–1000）
        #[arg(short = 'c', long, default_value_t = 50)]
        count: usize,
        /// 强制指定字符集
        #[arg(long)]
        charset: Option<String>,
    },
    /// 流式过滤（支持 OR / AND / 通配符 *?^$ / 完整正则 Regex 与 ±N 行上下文，可选流式导出到文件）
    Filter {
        /// 文件路径
        path: String,
        /// 检索词（多词用 | 分隔，regex 模式直接写正则表达式）
        query: String,
        /// 匹配模式：or / and / wildcard / regex
        #[arg(short = 'm', long, default_value = "or")]
        mode: String,
        /// 上下文行数（类似 grep -C，0–10）
        #[arg(short = 'C', long, default_value_t = 0)]
        context: usize,
        /// 区分大小写
        #[arg(short = 's', long)]
        case_sensitive: bool,
        /// 反向剔除匹配行
        #[arg(short = 'v', long)]
        invert: bool,
        /// 终端预览最大行数（导出模式不受此限）
        #[arg(short = 'l', long, default_value_t = 200)]
        limit: usize,
        /// 将命中结果流式导出到指定文件（适合超大日志提取）
        #[arg(short = 'o', long)]
        output: Option<String>,
        /// 强制指定字符集
        #[arg(long)]
        charset: Option<String>,
    },
    /// 流式编码与换行符转换另存（如 GBK <-> UTF-8 / UTF-8 BOM / UTF-16 LE）
    Convert {
        /// 源文件路径
        path: String,
        /// 目标编码（utf-8 / utf-8-bom / gb18030 / utf-16le）
        #[arg(long, default_value = "utf-8")]
        to: String,
        /// 目标换行符（lf / crlf）
        #[arg(long, default_value = "lf")]
        eol: String,
        /// 输出文件路径（留空则在同目录自动命名）
        #[arg(short = 'o', long)]
        output: Option<String>,
        /// 强制源字符集
        #[arg(long)]
        charset: Option<String>,
    },
    /// 按字节偏移随机读取 Hex + ASCII 与 UTF-8/GBK 预览
    Hex {
        /// 文件路径
        path: String,
        /// 起始字节偏移（默认 0）
        #[arg(short = 'O', long, default_value_t = 0)]
        offset: u64,
        /// 读取长度（字节，1–4096）
        #[arg(short = 'l', long, default_value_t = 256)]
        length: usize,
    },
}

#[derive(Subcommand)]
enum SnmpAction {
    /// 一键体检（系统信息 + IF-MIB / 64位 ifXTable 接口流量）
    Summary,
    /// 遍历指定 MIB 子树
    Walk {
        #[arg(default_value = "1.3.6.1.2.1.1")]
        oid: String,
        #[arg(long, default_value_t = 200)]
        max_rows: usize,
    },
    /// 直接获取一个或多个 OID
    Get { oids: Vec<String> },
}

#[derive(Subcommand)]
enum BenchAction {
    /// 启动本机双端打流服务端（TCP + UDP 同端口）
    Server {
        #[arg(short, long, default_value_t = 5209)]
        port: u16,
        #[arg(long)]
        token: Option<String>,
    },
    /// 作为客户端向打流服务端发起高并发吞吐压测
    Client {
        host: String,
        #[arg(short, long)]
        port: Option<u16>,
        /// 使用 UDP 限速/丢包/抖动模式
        #[arg(short = 'u', long)]
        udp: bool,
        /// 方向：upload / download / bidir
        #[arg(short = 'd', long, default_value = "upload")]
        direction: String,
        /// TCP 并发流数 (1–16)
        #[arg(short = 'P', long, default_value_t = 4)]
        streams: usize,
        /// 测试时长（秒）
        #[arg(short = 't', long, default_value_t = 10)]
        duration: u64,
        /// UDP 目标速率（Mbps）
        #[arg(short = 'b', long, default_value_t = 100.0)]
        bitrate: f64,
        /// 鉴权 Token（可选）
        #[arg(long)]
        token: Option<String>,
        /// 调用本机系统 iperf3 引擎
        #[arg(long)]
        iperf3: bool,
    },
}

#[derive(Subcommand)]
enum CaptureAction {
    /// 查看本机活跃 TCP/UDP 连接及进程
    Conns,
}

#[derive(Subcommand)]
enum TwampAction {
    /// 向远端 TWAMP 反射端发起探测
    Probe {
        host: String,
        #[arg(short, long, default_value_t = 8620)]
        port: u16,
        #[arg(short, long, default_value_t = 15)]
        count: u16,
        #[arg(short, long, default_value_t = 250)]
        interval: u64,
        #[arg(short, long, default_value_t = 1500)]
        timeout: u64,
    },
    /// 在本机启动 RFC 5357 TWAMP-Light 反射端
    Reflector {
        #[arg(short, long, default_value_t = 8620)]
        port: u16,
    },
}

#[derive(Subcommand)]
enum ClockAction {
    /// RFC 4330 SNTP 只读校时探测（测算本机与 NTP 服务器毫秒偏差）
    Ntp {
        /// NTP 服务器地址（默认 ntp.aliyun.com，可选 host:port）
        server: Option<String>,
        #[arg(short, long, default_value_t = 3000)]
        timeout: u64,
    },
    /// 割接定点/时长倒计时（到达 0 后自动切换 T+ 正计时，支持回退红线与响铃）
    Countdown {
        /// 目标割接时刻（HH:MM:SS 或 YYYY-MM-DD HH:MM:SS，自动跨午夜）
        #[arg(long)]
        at: Option<String>,
        /// 倒计时时长（如 30s、15m、1h30m）
        #[arg(long = "for")]
        duration: Option<String>,
        /// 目标时刻所在时区（默认本机时区，可填 UTC / Asia/Shanghai / America/New_York）
        #[arg(long)]
        tz: Option<String>,
        /// 回退红线时刻（可选，如 03:00:00）
        #[arg(long)]
        rollback: Option<String>,
        /// 变更窗口结束时刻（可选，如 04:00:00）
        #[arg(long)]
        end: Option<String>,
        /// 割接任务名称
        #[arg(long)]
        label: Option<String>,
        /// 开启 T-10s 与准点终端响铃（默认开启，传入 --no-beep 关闭）
        #[arg(long)]
        no_beep: bool,
        /// 使用指定 NTP 服务器只读校时
        #[arg(long)]
        ntp: Option<String>,
        /// 自定义当前基准时间
        #[arg(long = "set")]
        set_time: Option<String>,
    },
    /// 终端交互式正向秒表与割接打点（退出时输出 Markdown 时间线）
    Stopwatch {
        /// 打点时间戳时区（默认本机时区）
        #[arg(long)]
        tz: Option<String>,
    },
}

#[tokio::main]
async fn main() {
    let cli = Cli::parse();
    let printer = Printer::new(cli.json, cli.jsonl, cli.csv, cli.no_color, cli.quiet);

    let code = match cli.command {
        None => {
            if std::io::stdout().is_terminal() && std::io::stdin().is_terminal() {
                tui::run_tui(false).await
            } else {
                let _ = Cli::command().print_help();
                println!();
                output::EXIT_OK
            }
        }
        Some(Commands::Tui { clock }) => tui::run_tui(clock).await,
        Some(Commands::Ping {
            host,
            count,
            interval,
            timeout,
            size,
            ttl,
        }) => commands::cmd_ping(printer, host, count, interval, timeout, size, ttl).await,
        Some(Commands::Tcping {
            host,
            port,
            count,
            interval,
            timeout,
        }) => {
            let (h, p) = match port {
                Some(p) => (host, p),
                None => match host.rsplit_once(':') {
                    Some((hh, pp)) if !hh.is_empty() => match pp.parse::<u16>() {
                        Ok(pn) => (hh.to_string(), pn),
                        Err(_) => {
                            eprintln!("错误：请提供合法端口号（如 netpulse tcping github.com 443）");
                            std::process::exit(output::EXIT_BAD_ARGS);
                        }
                    },
                    _ => {
                        eprintln!("错误：请提供目标端口（如 netpulse tcping github.com 443 或 github.com:443）");
                        std::process::exit(output::EXIT_BAD_ARGS);
                    }
                },
            };
            commands::cmd_tcping(printer, h, p, count, interval, timeout).await
        }
        Some(Commands::Trace {
            host,
            max_hops,
            timeout,
        }) => commands::cmd_trace(printer, host, max_hops, timeout).await,
        Some(Commands::Pmtud {
            host,
            max_mtu,
            timeout,
        }) => commands::cmd_pmtud(printer, host, max_mtu, timeout).await,
        Some(Commands::Twamp { action }) => match action {
            TwampAction::Probe {
                host,
                port,
                count,
                interval,
                timeout,
            } => commands::cmd_twamp_probe(printer, host, port, count, interval, timeout).await,
            TwampAction::Reflector { port } => commands::cmd_twamp_reflector(printer, port).await,
        },
        Some(Commands::Lan {
            cidr,
            timeout,
            concurrency,
        }) => commands::cmd_lan(printer, cidr, timeout, concurrency).await,
        Some(Commands::Scan {
            host,
            ports,
            timeout,
            concurrency,
        }) => commands::cmd_scan(printer, host, ports, timeout, concurrency).await,
        Some(Commands::Matrix {
            spec,
            ports,
            timeout,
            concurrency,
        }) => commands::cmd_matrix(printer, spec, ports, timeout, concurrency).await,
        Some(Commands::Discover {
            duration_ms,
            service,
        }) => commands::cmd_discover(printer, duration_ms, service).await,
        Some(Commands::Wol {
            mac,
            broadcast,
            port,
        }) => commands::cmd_wol(printer, mac, broadcast, port).await,
        Some(Commands::Tls {
            host,
            port,
            sni,
            resolve_ip,
            timeout,
            warn_days,
        }) => commands::cmd_tls(printer, host, port, sni, resolve_ip, timeout, warn_days).await,
        Some(Commands::Http {
            url,
            method,
            no_redirect,
            resolve_ip,
            timeout,
        }) => commands::cmd_http(printer, url, method, !no_redirect, resolve_ip, timeout).await,
        Some(Commands::Proxy {
            proxy_url,
            targets,
            timeout,
        }) => commands::cmd_proxy(printer, proxy_url, targets, timeout).await,
        Some(Commands::Sock {
            protocol,
            host,
            port,
            send,
            hex,
            newline,
            timeout,
        }) => {
            commands::cmd_sock(printer, protocol, host, port, send, hex, newline, timeout).await
        }
        Some(Commands::Sysinfo {
            routes,
            ports,
            arp,
            all,
        }) => commands::cmd_sysinfo(printer, routes || all, ports || all, arp || all).await,
        Some(Commands::Syslog {
            port,
            no_udp,
            no_tcp,
            loopback,
            filter,
            max_sev,
        }) => {
            commands::cmd_syslog(
                printer,
                port,
                !no_udp,
                !no_tcp,
                loopback,
                filter,
                max_sev,
            )
            .await
        }
        Some(Commands::Serve {
            dir,
            http_port,
            tftp_port,
            no_http,
            no_tftp,
            allow_upload,
            auto_stop,
        }) => {
            commands::cmd_serve(
                printer,
                dir,
                http_port,
                tftp_port,
                !no_http,
                !no_tftp,
                allow_upload,
                auto_stop,
            )
            .await
        }
        Some(Commands::Calc { cidr }) => commands::cmd_calc(printer, cidr),
        Some(Commands::Mac { mac }) => commands::cmd_mac(printer, mac),
        Some(Commands::Clock {
            zones,
            primary_tz,
            ntp,
            set_time,
            use_12h,
            ms,
            once,
            action,
        }) => match action {
            None => {
                commands::cmd_clock_world(
                    printer, zones, primary_tz, ntp, set_time, use_12h, ms, once,
                )
                .await
            }
            Some(ClockAction::Ntp { server, timeout }) => {
                commands::cmd_clock_ntp(printer, server, timeout).await
            }
            Some(ClockAction::Countdown {
                at,
                duration,
                tz,
                rollback,
                end,
                label,
                no_beep,
                ntp,
                set_time,
            }) => {
                commands::cmd_clock_countdown(
                    printer, at, duration, tz, rollback, end, label, !no_beep, ntp, set_time,
                )
                .await
            }
            Some(ClockAction::Stopwatch { tz }) => commands::cmd_clock_stopwatch(printer, tz),
        },
        Some(Commands::SelfUpdate {
            check,
            channel,
            mirror,
            proxy,
        }) => commands::cmd_self_update(printer, check, channel, mirror, proxy).await,
        Some(Commands::Icp { domains, api, auth }) => {
            commands::cmd_icp(printer, domains, api, auth).await
        }
        Some(Commands::Snmp {
            host,
            port,
            snmp_version,
            community,
            user,
            sec_level,
            auth_proto,
            auth_pass,
            priv_pass,
            timeout,
            action,
        }) => {
            let cfg = netpulse_core::net::snmp::SnmpTargetConfig {
                host,
                port: Some(port),
                version: Some(snmp_version),
                community: Some(community),
                v3_username: user,
                v3_sec_level: Some(sec_level),
                v3_auth_proto: Some(auth_proto),
                v3_auth_password: auth_pass,
                v3_priv_proto: Some("aes128".to_string()),
                v3_priv_password: priv_pass,
                v3_context_name: None,
                timeout_ms: Some(timeout),
            };
            match action {
                SnmpAction::Summary => commands::cmd_snmp_summary(printer, cfg).await,
                SnmpAction::Walk { oid, max_rows } => {
                    commands::cmd_snmp_walk(printer, cfg, oid, max_rows).await
                }
                SnmpAction::Get { oids } => commands::cmd_snmp_get(printer, cfg, oids).await,
            }
        }
        Some(Commands::Bench { action }) => match action {
            BenchAction::Server { port, token } => {
                commands::cmd_bench_server(printer, port, token).await
            }
            BenchAction::Client {
                host,
                port,
                udp,
                direction,
                streams,
                duration,
                bitrate,
                token,
                iperf3,
            } => {
                let req = netpulse_core::net::bench::BenchRunRequest {
                    host,
                    port,
                    protocol: Some(if udp { "udp" } else { "tcp" }.to_string()),
                    direction: Some(direction),
                    streams: Some(streams),
                    duration_sec: Some(duration),
                    udp_bitrate_mbps: Some(bitrate),
                    udp_packet_bytes: None,
                    token,
                    ..Default::default()
                };
                commands::cmd_bench_client(printer, req, iperf3).await
            }
        },
        Some(Commands::Capture {
            action,
            port,
            lan,
            har_out,
        }) => match action {
            Some(CaptureAction::Conns) => commands::cmd_capture_conns(printer).await,
            None => commands::cmd_capture_proxy(printer, port, lan, har_out).await,
        },
        Some(Commands::Wifi) => commands::cmd_wifi(printer).await,
        Some(Commands::Ssh {
            target,
            port,
            user,
            identity,
            timeout,
        }) => commands::cmd_ssh(printer, target, port, user, identity, timeout).await,
        Some(Commands::Telnet {
            host,
            port,
            timeout,
        }) => commands::cmd_telnet(host, port, timeout).await,
        Some(Commands::Serial { device, baud, list }) => {
            commands::cmd_serial(printer, device, baud, list).await
        }
        Some(Commands::Log { action }) => match action {
            LogAction::Open { path, charset } => commands::cmd_log_open(printer, path, charset),
            LogAction::Lines {
                path,
                start,
                count,
                charset,
            } => commands::cmd_log_lines(printer, path, start, count, charset),
            LogAction::Filter {
                path,
                query,
                mode,
                context,
                case_sensitive,
                invert,
                limit,
                output,
                charset,
            } => commands::cmd_log_filter(
                printer,
                path,
                query,
                mode,
                context,
                case_sensitive,
                invert,
                limit,
                output,
                charset,
            ),
            LogAction::Convert {
                path,
                to,
                eol,
                output,
                charset,
            } => commands::cmd_log_convert(printer, path, to, eol, output, charset),
            LogAction::Hex {
                path,
                offset,
                length,
            } => commands::cmd_log_hex(printer, path, offset, length),
        },
        Some(Commands::Lint {
            path,
            vendor,
            rules_file,
            no_plugins,
            fail_below,
        }) => commands::cmd_lint(printer, path, vendor, rules_file, no_plugins, fail_below),
        Some(Commands::Shark { action }) => match action {
            SharkAction::Inspect { path } => commands::cmd_shark_inspect(printer, path),
        },
        Some(Commands::Mcp) => mcp::run_mcp_server().await,
    };

    std::process::exit(code);
}

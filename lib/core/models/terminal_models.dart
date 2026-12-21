import 'package:flutter/foundation.dart';

/// Models for v2.3.0 Unified Terminal Workbench (SSH / Telnet / Serial Console).

enum TerminalProtocol {
  ssh('ssh', 'SSH', 22),
  telnet('telnet', 'Telnet', 23),
  serial('serial', 'Serial 串口', 0),
  local('local', '本地 Shell', 0);

  const TerminalProtocol(this.wire, this.label, this.defaultPort);
  final String wire;
  final String label;
  final int defaultPort;

  static TerminalProtocol fromWire(String? w) => switch (w) {
        'telnet' => TerminalProtocol.telnet,
        'serial' => TerminalProtocol.serial,
        'local' => TerminalProtocol.local,
        _ => TerminalProtocol.ssh,
      };
}

enum TerminalCharset {
  auto('auto', '自动 (UTF-8/GBK)'),
  utf8('utf8', 'UTF-8'),
  gbk('gbk', 'GBK'),
  latin1('latin1', 'Latin-1');

  const TerminalCharset(this.wire, this.label);
  final String wire;
  final String label;

  static TerminalCharset fromWire(String? w) => switch (w) {
        'utf8' => TerminalCharset.utf8,
        'gbk' => TerminalCharset.gbk,
        'latin1' => TerminalCharset.latin1,
        _ => TerminalCharset.auto,
      };
}

@immutable
class TerminalCapabilities {
  const TerminalCapabilities({
    this.supportsResize = false,
    this.supportsBreak = false,
    this.supportsSftp = false,
    this.supportsLinuxMonitor = false,
    this.supportsDtrRts = false,
    this.isPlaintext = false,
    this.supportsKeepAlive = false,
  });

  final bool supportsResize;
  final bool supportsBreak;
  final bool supportsSftp;
  final bool supportsLinuxMonitor;
  final bool supportsDtrRts;
  final bool isPlaintext;
  final bool supportsKeepAlive;
}

@immutable
class SerialPortInfo {
  const SerialPortInfo({
    required this.path,
    required this.displayName,
    this.description = '',
    this.deviceId,
  });

  final String path;
  final String displayName;
  final String description;
  final int? deviceId; // Android UsbDevice.deviceId
}

@immutable
class TerminalSessionProfile {
  const TerminalSessionProfile({
    required this.id,
    required this.name,
    this.group = '默认分组',
    this.protocol = TerminalProtocol.ssh,
    this.host = '',
    this.port = 22,
    this.username = 'root',
    this.authType = 'password', // 'password' | 'key'
    this.charset = TerminalCharset.auto,
    this.backspaceAsBs = false, // false = DEL (0x7F), true = BS (0x08)
    this.serialPath = '',
    this.baudRate = 9600,
    this.dataBits = 8,
    this.parity = 'none', // none | odd | even | mark | space
    this.stopBits = '1', // 1 | 1.5 | 2
    this.flowControl = 'none', // none | rtscts | xonxoff
    this.lineEnding = 'cr', // cr | lf | crlf
    this.localEcho = false,
    this.antiIdleSec = 30,
    this.autoLog = false,
    this.autoMonitor = true,
    this.hasSavedSecret = false,
    this.note = '',
    this.jumpProfileIds = const [],
  });

  final String id;
  final String name;
  final String group;
  final TerminalProtocol protocol;
  final String host;
  final int port;
  final String username;
  final String authType;
  final TerminalCharset charset;
  final bool backspaceAsBs;
  final String serialPath;
  final int baudRate;
  final int dataBits;
  final String parity;
  final String stopBits;
  final String flowControl;
  final String lineEnding;
  final bool localEcho;
  final int antiIdleSec;
  final bool autoLog;
  final bool autoMonitor;
  final bool hasSavedSecret;
  final String note;
  /// Optional 1-2 saved SSH profile IDs used as ProxyJump bastions (no secrets stored).
  final List<String> jumpProfileIds;

  String get endpointLabel {
    if (protocol == TerminalProtocol.serial) {
      final p = serialPath.isEmpty ? '未选串口' : serialPath;
      return '$p · $baudRate-$dataBits-${parity[0].toUpperCase()}-$stopBits';
    }
    if (protocol == TerminalProtocol.local) {
      return serialPath.isEmpty ? '本地 Shell' : serialPath;
    }
    final u = (protocol == TerminalProtocol.ssh && username.isNotEmpty) ? '$username@' : '';
    return '$u$host:$port';
  }

  TerminalSessionProfile copyWith({
    String? id,
    String? name,
    String? group,
    TerminalProtocol? protocol,
    String? host,
    int? port,
    String? username,
    String? authType,
    TerminalCharset? charset,
    bool? backspaceAsBs,
    String? serialPath,
    int? baudRate,
    int? dataBits,
    String? parity,
    String? stopBits,
    String? flowControl,
    String? lineEnding,
    bool? localEcho,
    int? antiIdleSec,
    bool? autoLog,
    bool? autoMonitor,
    bool? hasSavedSecret,
    String? note,
    List<String>? jumpProfileIds,
  }) {
    return TerminalSessionProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      group: group ?? this.group,
      protocol: protocol ?? this.protocol,
      host: host ?? this.host,
      port: port ?? this.port,
      username: username ?? this.username,
      authType: authType ?? this.authType,
      charset: charset ?? this.charset,
      backspaceAsBs: backspaceAsBs ?? this.backspaceAsBs,
      serialPath: serialPath ?? this.serialPath,
      baudRate: baudRate ?? this.baudRate,
      dataBits: dataBits ?? this.dataBits,
      parity: parity ?? this.parity,
      stopBits: stopBits ?? this.stopBits,
      flowControl: flowControl ?? this.flowControl,
      lineEnding: lineEnding ?? this.lineEnding,
      localEcho: localEcho ?? this.localEcho,
      antiIdleSec: antiIdleSec ?? this.antiIdleSec,
      autoLog: autoLog ?? this.autoLog,
      autoMonitor: autoMonitor ?? this.autoMonitor,
      hasSavedSecret: hasSavedSecret ?? this.hasSavedSecret,
      note: note ?? this.note,
      jumpProfileIds: jumpProfileIds ?? this.jumpProfileIds,
    );
  }

  /// Note: intentionally NEVER includes passwords, private keys, or passphrases.
  Map<String, dynamic> toJson({bool forExport = false}) => {
        'id': id,
        'name': name,
        'group': group,
        'protocol': protocol.wire,
        'host': host,
        'port': port,
        'username': username,
        'authType': authType,
        'charset': charset.wire,
        'backspaceAsBs': backspaceAsBs,
        'serialPath': serialPath,
        'baudRate': baudRate,
        'dataBits': dataBits,
        'parity': parity,
        'stopBits': stopBits,
        'flowControl': flowControl,
        'lineEnding': lineEnding,
        'localEcho': localEcho,
        'antiIdleSec': antiIdleSec,
        'autoLog': autoLog,
        'autoMonitor': autoMonitor,
        if (!forExport) 'hasSavedSecret': hasSavedSecret,
        if (note.isNotEmpty) 'note': note,
        if (jumpProfileIds.isNotEmpty) 'jumpProfileIds': jumpProfileIds.take(2).toList(),
      };

  factory TerminalSessionProfile.fromJson(Map<String, dynamic> m) {
    final proto = TerminalProtocol.fromWire(m['protocol']?.toString());
    return TerminalSessionProfile(
      id: m['id']?.toString() ?? '',
      name: m['name']?.toString() ?? '未命名会话',
      group: m['group']?.toString().isNotEmpty == true ? m['group'].toString() : '默认分组',
      protocol: proto,
      host: m['host']?.toString() ?? '',
      port: (m['port'] as num?)?.toInt() ?? proto.defaultPort,
      username: m['username']?.toString() ?? 'root',
      authType: m['authType']?.toString() == 'key' ? 'key' : 'password',
      charset: TerminalCharset.fromWire(m['charset']?.toString()),
      backspaceAsBs: m['backspaceAsBs'] == true,
      serialPath: m['serialPath']?.toString() ?? '',
      baudRate: (m['baudRate'] as num?)?.toInt() ?? 9600,
      dataBits: (m['dataBits'] as num?)?.toInt() ?? 8,
      parity: m['parity']?.toString() ?? 'none',
      stopBits: m['stopBits']?.toString() ?? '1',
      flowControl: m['flowControl']?.toString() ?? 'none',
      lineEnding: m['lineEnding']?.toString() ?? 'cr',
      localEcho: m['localEcho'] == true,
      antiIdleSec: (m['antiIdleSec'] as num?)?.toInt() ?? 30,
      autoLog: m['autoLog'] == true,
      autoMonitor: m['autoMonitor'] != false,
      hasSavedSecret: m['hasSavedSecret'] == true,
      note: m['note']?.toString() ?? '',
      jumpProfileIds: (m['jumpProfileIds'] is List)
          ? (m['jumpProfileIds'] as List)
              .map((e) => e.toString())
              .where((s) => s.isNotEmpty)
              .take(2)
              .toList()
          : const [],
    );
  }
}

/// Ephemeral runtime credentials (kept strictly in memory unless saved to encrypted vault).
@immutable
class TerminalSecret {
  const TerminalSecret({
    this.password = '',
    this.privateKeyPem = '',
    this.passphrase = '',
  });

  final String password;
  final String privateKeyPem;
  final String passphrase;

  bool get isEmpty => password.isEmpty && privateKeyPem.isEmpty;

  Map<String, dynamic> toJson() => {
        if (password.isNotEmpty) 'p': password,
        if (privateKeyPem.isNotEmpty) 'k': privateKeyPem,
        if (passphrase.isNotEmpty) 'pp': passphrase,
      };

  factory TerminalSecret.fromJson(Map<String, dynamic> m) => TerminalSecret(
        password: m['p']?.toString() ?? '',
        privateKeyPem: m['k']?.toString() ?? '',
        passphrase: m['pp']?.toString() ?? '',
      );
}

@immutable
class KnownHostEntry {
  const KnownHostEntry({
    required this.hostKeyId, // host:port
    required this.keyType,
    required this.sha256Fingerprint,
    required this.addedAtIso,
  });

  final String hostKeyId;
  final String keyType;
  final String sha256Fingerprint;
  final String addedAtIso;

  Map<String, dynamic> toJson() => {
        'id': hostKeyId,
        'type': keyType,
        'fp': sha256Fingerprint,
        'at': addedAtIso,
      };

  factory KnownHostEntry.fromJson(Map<String, dynamic> m) => KnownHostEntry(
        hostKeyId: m['id']?.toString() ?? '',
        keyType: m['type']?.toString() ?? '',
        sha256Fingerprint: m['fp']?.toString() ?? '',
        addedAtIso: m['at']?.toString() ?? '',
      );
}

@immutable
class HighlightRule {
  const HighlightRule({
    required this.name,
    required this.pattern,
    required this.ansiCode, // e.g. '1;32' bright green
    this.enabled = true,
  });

  final String name;
  final String pattern;
  final String ansiCode;
  final bool enabled;

  HighlightRule copyWith({
    String? name,
    String? pattern,
    String? ansiCode,
    bool? enabled,
  }) =>
      HighlightRule(
        name: name ?? this.name,
        pattern: pattern ?? this.pattern,
        ansiCode: ansiCode ?? this.ansiCode,
        enabled: enabled ?? this.enabled,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'pattern': pattern,
        'ansi': ansiCode,
        'enabled': enabled,
      };

  factory HighlightRule.fromJson(Map<String, dynamic> m) => HighlightRule(
        name: m['name']?.toString() ?? '',
        pattern: m['pattern']?.toString() ?? '',
        ansiCode: m['ansi']?.toString() ?? '36',
        enabled: m['enabled'] != false,
      );
}

const List<HighlightRule> kDefaultHighlightRules = [
  HighlightRule(name: '正常/UP', pattern: r'\b(up|established|full|ok|active|connected|success|listening)\b', ansiCode: '1;32'),
  HighlightRule(name: '故障/DOWN', pattern: r'\b(down|err-disable|errdisabled|crc|fail(?:ed)?|error|denied|critical|offline|unreachable|timeout|blocked)\b', ansiCode: '1;31'),
  HighlightRule(name: '告警/波动', pattern: r'\b(warn(?:ing)?|flap(?:ping)?|init|half|standby|degraded|drop(?:ped)?|discard)\b', ansiCode: '1;33'),
  HighlightRule(name: '接口名', pattern: r'\b(?:GigabitEthernet|Ten-GigabitEthernet|TenGigabitEthernet|FastEthernet|Ethernet|Eth-Trunk|Vlanif|Vlan|LoopBack|Loopback|GE|XGE|XGigabitEthernet|Gi|Fa|Te|Po|Lo|eth|ens|enp|wlan|bond|br)\d+(?:[/.:]\d+)*\b', ansiCode: '36'),
  HighlightRule(name: 'IPv4 地址', pattern: r'\b(?:(?:25[0-5]|2[0-4]\d|[01]?\d\d?)\.){3}(?:25[0-5]|2[0-4]\d|[01]?\d\d?)(?:/\d{1,2})?\b', ansiCode: '1;35'),
  HighlightRule(name: 'MAC 地址', pattern: r'\b(?:[0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}\b|\b(?:[0-9a-fA-F]{4}\.){2}[0-9a-fA-F]{4}\b', ansiCode: '34'),
];

/// Curated ANSI SGR color swatches for the highlight rules editor.
const List<({String name, String ansiCode, int colorValue})> kHighlightAnsiSwatches = [
  (name: '亮绿', ansiCode: '1;32', colorValue: 0xFF34D399),
  (name: '亮红', ansiCode: '1;31', colorValue: 0xFFF87171),
  (name: '亮黄', ansiCode: '1;33', colorValue: 0xFFFBBF24),
  (name: '青色', ansiCode: '36', colorValue: 0xFF22D3EE),
  (name: '亮青', ansiCode: '1;36', colorValue: 0xFF67E8F9),
  (name: '亮紫', ansiCode: '1;35', colorValue: 0xFFC084FC),
  (name: '蓝色', ansiCode: '1;34', colorValue: 0xFF60A5FA),
  (name: '灰暗', ansiCode: '90', colorValue: 0xFF94A3B8),
  (name: '亮白', ansiCode: '1;37', colorValue: 0xFFF8FAFC),
];

@immutable
class QuickButton {
  const QuickButton({
    required this.id,
    required this.group,
    required this.label,
    required this.command, // supports \r (Enter) and \p (1s pause)
    this.tone = 'muted',
  });

  final String id;
  final String group;
  final String label;
  final String command;
  final String tone;

  Map<String, dynamic> toJson() => {
        'id': id,
        'group': group,
        'label': label,
        'command': command,
        'tone': tone,
      };

  factory QuickButton.fromJson(Map<String, dynamic> m) => QuickButton(
        id: m['id']?.toString() ?? '',
        group: m['group']?.toString() ?? '通用',
        label: m['label']?.toString() ?? '',
        command: m['command']?.toString() ?? '',
        tone: m['tone']?.toString() ?? 'muted',
      );
}

const List<QuickButton> kDefaultQuickButtons = [
  QuickButton(id: 'g1', group: '通用', label: '清屏', command: r'clear\r'),
  QuickButton(id: 'g2', group: '通用', label: '退出', command: r'exit\r'),
  QuickButton(id: 'h1', group: 'Huawei', label: '关闭分页', command: r'screen-length 0 temporary\r'),
  QuickButton(id: 'h2', group: 'Huawei', label: '接口摘要', command: r'display ip interface brief\r'),
  QuickButton(id: 'h3', group: 'Huawei', label: 'MAC 表', command: r'display mac-address\r'),
  QuickButton(id: 'h4', group: 'Huawei', label: '光模块', command: r'display transceiver verbose\r'),
  QuickButton(id: 'h5', group: 'Huawei', label: '保存配置', command: r'save\r\py\r'),
  QuickButton(id: 'h3c1', group: 'H3C', label: '关闭分页', command: r'screen-length disable\r'),
  QuickButton(id: 'h3c2', group: 'H3C', label: '接口摘要', command: r'display ip interface brief\r'),
  QuickButton(id: 'h3c3', group: 'H3C', label: 'LLDP 邻居', command: r'display lldp neighbor-information list\r'),
  QuickButton(id: 'h3c4', group: 'H3C', label: '强制保存', command: r'save force\r'),
  QuickButton(id: 'c1', group: 'Cisco', label: '关闭分页', command: r'terminal length 0\r'),
  QuickButton(id: 'c2', group: 'Cisco', label: '接口摘要', command: r'show ip interface brief\r'),
  QuickButton(id: 'c3', group: 'Cisco', label: '路由表', command: r'show ip route\r'),
  QuickButton(id: 'c4', group: 'Cisco', label: '保存配置', command: r'write memory\r'),
  QuickButton(id: 'l1', group: 'Linux', label: '系统概览', command: r'uname -a && uptime && free -h\r'),
  QuickButton(id: 'l2', group: 'Linux', label: '网卡与路由', command: r'ip -br a && ip r\r'),
  QuickButton(id: 'l3', group: 'Linux', label: '监听端口', command: r'ss -tulnp\r'),
  QuickButton(id: 'l4', group: 'Linux', label: '磁盘空间', command: r'df -h\r'),
];

const List<int> kCommonBaudRates = [1200, 2400, 4800, 9600, 19200, 38400, 57600, 115200, 230400, 460800, 921600];

// ==================== FinalShell-style Linux Monitor ====================

@immutable
class LinuxDiskUsage {
  const LinuxDiskUsage({
    required this.mount,
    required this.device,
    required this.totalKb,
    required this.usedKb,
    required this.usedPct,
  });

  final String mount;
  final String device;
  final int totalKb;
  final int usedKb;
  final double usedPct;
}

@immutable
class LinuxNicRate {
  const LinuxNicRate({
    required this.name,
    required this.rxBytes,
    required this.txBytes,
    this.rxMbps,
    this.txMbps,
  });

  final String name;
  final int rxBytes;
  final int txBytes;
  final double? rxMbps;
  final double? txMbps;
}

@immutable
class LinuxProcRow {
  const LinuxProcRow({required this.pid, required this.cpuPct, required this.memPct, required this.command});
  final String pid;
  final String cpuPct;
  final String memPct;
  final String command;
}

@immutable
class LinuxDockerRow {
  const LinuxDockerRow({required this.name, required this.status});
  final String name;
  final String status;
}

@immutable
class LinuxMonitorSnapshot {
  const LinuxMonitorSnapshot({
    required this.timestamp,
    required this.osName,
    required this.kernel,
    required this.uptimeText,
    required this.loadAvg,
    required this.cpuTotalTicks,
    required this.cpuIdleTicks,
    this.cpuPct,
    required this.memTotalKb,
    required this.memUsedKb,
    required this.swapTotalKb,
    required this.swapUsedKb,
    required this.disks,
    required this.nics,
    required this.topProcs,
    required this.containers,
  });

  final DateTime timestamp;
  final String osName;
  final String kernel;
  final String uptimeText;
  final String loadAvg;
  final int cpuTotalTicks;
  final int cpuIdleTicks;
  final double? cpuPct;
  final int memTotalKb;
  final int memUsedKb;
  final int swapTotalKb;
  final int swapUsedKb;
  final List<LinuxDiskUsage> disks;
  final List<LinuxNicRate> nics;
  final List<LinuxProcRow> topProcs;
  final List<LinuxDockerRow> containers;

  double get memPct => memTotalKb <= 0 ? 0 : (memUsedKb / memTotalKb) * 100.0;
  double get swapPct => swapTotalKb <= 0 ? 0 : (swapUsedKb / swapTotalKb) * 100.0;
}

// ==================== SFTP ====================

@immutable
class SftpEntry {
  const SftpEntry({
    required this.name,
    required this.fullPath,
    required this.isDirectory,
    required this.isSymlink,
    required this.size,
    this.modeOctal,
    this.modifyTime,
  });

  final String name;
  final String fullPath;
  final bool isDirectory;
  final bool isSymlink;
  final int size;
  final String? modeOctal;
  final DateTime? modifyTime;
}

@immutable
class SftpTransferTask {
  const SftpTransferTask({
    required this.id,
    required this.direction, // 'upload' | 'download'
    required this.fileName,
    required this.remotePath,
    required this.transferred,
    required this.total,
    required this.status, // 'running' | 'done' | 'error'
    this.error,
  });

  final String id;
  final String direction;
  final String fileName;
  final String remotePath;
  final int transferred;
  final int total;
  final String status;
  final String? error;

  double get progress => total <= 0 ? (status == 'done' ? 1.0 : 0.0) : (transferred / total).clamp(0.0, 1.0);
}

// ==================== v2.4.0 Tunnels, Batch Ops & File Server ====================

@immutable
class SshTunnelSpec {
  const SshTunnelSpec({
    required this.id,
    required this.direction, // 'local' | 'remote'
    required this.bindHost,
    required this.bindPort,
    required this.targetHost,
    required this.targetPort,
    this.active = true,
    this.lastError,
  });

  final String id;
  final String direction;
  final String bindHost;
  final int bindPort;
  final String targetHost;
  final int targetPort;
  final bool active;
  final String? lastError;

  String get summary => direction == 'local'
      ? '-L $bindHost:$bindPort → $targetHost:$targetPort'
      : '-R $bindHost:$bindPort → $targetHost:$targetPort';
}

@immutable
class BatchExecResult {
  const BatchExecResult({
    required this.tabId,
    required this.label,
    required this.command,
    required this.output,
    required this.elapsedMs,
    this.exitCode,
    this.error,
  });

  final String tabId;
  final String label;
  final String command;
  final String output;
  final int elapsedMs;
  final int? exitCode;
  final String? error;
}

@immutable
class RemoteBenchInfo {
  const RemoteBenchInfo({
    required this.host,
    required this.port,
    required this.engine, // 'netpulse' | 'iperf3'
    required this.token,
    required this.cleanupCommand,
    required this.startedAt,
    this.remoteScriptPath,
  });

  final String host;
  final int port;
  final String engine;
  final String token;
  final String cleanupCommand;
  final DateTime startedAt;
  final String? remoteScriptPath;
}

@immutable
class FileTransferLog {
  const FileTransferLog({
    required this.timestamp,
    required this.protocol, // 'HTTP' | 'TFTP'
    required this.clientIp,
    required this.method,
    required this.path,
    required this.status,
    required this.bytes,
  });

  final DateTime timestamp;
  final String protocol;
  final String clientIp;
  final String method;
  final String path;
  final String status;
  final int bytes;
}

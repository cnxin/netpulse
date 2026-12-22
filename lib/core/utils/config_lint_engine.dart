import 'package:flutter/foundation.dart';

import 'secret_redactor.dart';

/// Pure-Dart offline network configuration security & hygiene lint engine (v2.7.0).
///
/// Covers Huawei VRP, H3C Comware, Cisco IOS/IOS-XE, Ruijie RGOS, and basic Juniper Junos.
/// Never executes commands or uploads configs; redacts sensitive tokens by default in output.

enum LintSeverity {
  critical('critical', '严重', 20),
  high('high', '高危', 10),
  medium('medium', '中危', 5),
  low('low', '建议', 2);

  const LintSeverity(this.wire, this.label, this.penalty);
  final String wire;
  final String label;
  final int penalty;
}

@immutable
class LintRuleMeta {
  const LintRuleMeta({
    required this.id,
    required this.title,
    required this.severity,
    required this.category,
  });

  final String id;
  final String title;
  final LintSeverity severity;
  final String category;
}

@immutable
class LintFinding {
  const LintFinding({
    required this.ruleId,
    required this.title,
    required this.severity,
    required this.category,
    required this.description,
    required this.remediation,
    this.lineNumber,
    this.section,
    this.rawEvidence = '',
    this.redactedEvidence = '',
  });

  final String ruleId;
  final String title;
  final LintSeverity severity;
  final String category;
  final String description;
  final String remediation;
  final int? lineNumber;
  final String? section;
  final String rawEvidence;
  final String redactedEvidence;

  String evidence({bool redact = true}) => redact ? redactedEvidence : rawEvidence;
}

@immutable
class LintResult {
  const LintResult({
    required this.vendor,
    required this.detectedVendor,
    required this.score,
    required this.totalLines,
    required this.findings,
  });

  final String vendor;
  final String detectedVendor;
  final int score;
  final int totalLines;
  final List<LintFinding> findings;

  int countOf(LintSeverity s) => findings.where((f) => f.severity == s).length;
  int get criticalCount => countOf(LintSeverity.critical);
  int get highCount => countOf(LintSeverity.high);
  int get mediumCount => countOf(LintSeverity.medium);
  int get lowCount => countOf(LintSeverity.low);

  String get grade => switch (score) {
        >= 90 => '优秀',
        >= 75 => '良好',
        >= 55 => '需整改',
        _ => '高风险',
      };
}

class _CfgLine {
  const _CfgLine(this.num, this.raw, this.trimmed, this.indent);
  final int num;
  final String raw;
  final String trimmed;
  final int indent;
}

class _CfgBlock {
  _CfgBlock(this.headerLine);
  final _CfgLine headerLine;
  final List<_CfgLine> body = [];
}

class ConfigLintEngine {
  static const List<(String id, String label)> vendors = [
    ('auto', '自动识别'),
    ('huawei', '华为 VRP'),
    ('h3c', '华三 Comware'),
    ('cisco', '思科 IOS / NX-OS'),
    ('ruijie', '锐捷 RGOS'),
    ('juniper', 'Juniper Junos'),
    ('huawei_usg', '华为 USG 防火墙'),
    ('h3c_secpath', '华三 SecPath 防火墙'),
    ('hillstone', '山石 StoneOS 防火墙'),
    ('sangfor', '深信服 AF 防火墙'),
  ];

  static String vendorLabel(String id) {
    for (final v in vendors) {
      if (v.$1 == id) return v.$2;
    }
    return '通用';
  }

  static const List<LintRuleMeta> rules = [
    LintRuleMeta(id: 'SEC-001', title: '使用默认 SNMP 团体字', severity: LintSeverity.critical, category: '认证与口令'),
    LintRuleMeta(id: 'SEC-002', title: '存在明文或弱加密口令', severity: LintSeverity.critical, category: '认证与口令'),
    LintRuleMeta(id: 'SEC-003', title: '启用明文 HTTP 管理服务', severity: LintSeverity.critical, category: '管理面安全'),
    LintRuleMeta(id: 'SEC-004', title: 'SNMP 读写团体字未绑定 ACL', severity: LintSeverity.critical, category: '管理面安全'),
    LintRuleMeta(id: 'SEC-005', title: '启用明文 Telnet 登录', severity: LintSeverity.high, category: '管理面安全'),
    LintRuleMeta(id: 'SEC-006', title: 'VTY 线路未绑定访问控制列表', severity: LintSeverity.high, category: '管理面安全'),
    LintRuleMeta(id: 'SEC-007', title: 'VTY 未设空闲超时或永不超时', severity: LintSeverity.high, category: '管理面安全'),
    LintRuleMeta(id: 'SEC-008', title: 'Console / 线路未启用认证', severity: LintSeverity.high, category: '认证与口令'),
    LintRuleMeta(id: 'SEC-009', title: '未开启全局密码加密服务', severity: LintSeverity.high, category: '认证与口令'),
    LintRuleMeta(id: 'NET-001', title: '活跃接口存在重复 IPv4 地址', severity: LintSeverity.high, category: '接口与路由'),
    LintRuleMeta(id: 'SEC-010', title: '启用或兼容 SSHv1 协议', severity: LintSeverity.medium, category: '管理面安全'),
    LintRuleMeta(id: 'SEC-011', title: 'SNMP 只读团体字未绑定 ACL', severity: LintSeverity.medium, category: '管理面安全'),
    LintRuleMeta(id: 'OPS-001', title: '未配置 NTP 时钟同步', severity: LintSeverity.medium, category: '审计与时钟'),
    LintRuleMeta(id: 'OPS-002', title: '未配置远端 Syslog 日志主机', severity: LintSeverity.medium, category: '审计与时钟'),
    LintRuleMeta(id: 'NET-003', title: '活跃接口显式 MTU 不一致', severity: LintSeverity.medium, category: '接口与路由'),
    LintRuleMeta(id: 'FW-001', title: '防火墙存在全放行策略 (any → any permit)', severity: LintSeverity.critical, category: '防火墙策略'),
    LintRuleMeta(id: 'FW-002', title: '防火墙接口暴露明文或全开放管理服务', severity: LintSeverity.high, category: '管理面安全'),
    LintRuleMeta(id: 'FW-003', title: '防火墙放行策略未开启会话日志审计', severity: LintSeverity.medium, category: '防火墙审计'),
    LintRuleMeta(id: 'OPS-003', title: '仍使用出厂默认主机名', severity: LintSeverity.low, category: '规范与基线'),
    LintRuleMeta(id: 'NET-002', title: '活跃接口缺少 description 描述', severity: LintSeverity.low, category: '规范与基线'),
  ];

  static final RegExp _commentRe = RegExp(r'^(?:#|!|//|/\*|\*)');
  static final RegExp _negateRe = RegExp(r'^(?:undo|no|delete|deactivate)\s+', caseSensitive: false);
  static final RegExp _ipv4Re = RegExp(r'^(?:(?:25[0-5]|2[0-4]\d|[01]?\d\d?)\.){3}(?:25[0-5]|2[0-4]\d|[01]?\d\d?)$');

  static String detectVendor(String config) {
    final lower = config.toLowerCase();
    var huawei = 0;
    var h3c = 0;
    var cisco = 0;
    var ruijie = 0;
    var juniper = 0;
    var huaweiUsg = 0;
    var h3cSecPath = 0;
    var hillstone = 0;
    var sangfor = 0;

    if (lower.contains('sysname ')) {
      huawei += 2;
      h3c += 2;
      huaweiUsg += 1;
      h3cSecPath += 1;
    }
    if (lower.contains('undo ')) {
      huawei += 2;
      h3c += 2;
      huaweiUsg += 1;
      h3cSecPath += 1;
    }
    if (lower.contains('vlan batch') || lower.contains('eth-trunk') || lower.contains('vlanif') || lower.contains('stelnet')) {
      huawei += 3;
    }
    if (lower.contains('comware') || lower.contains('bridge-aggregation') || lower.contains('vlan-interface') || (lower.contains('line vty') && lower.contains('sysname'))) {
      h3c += 3;
    }
    if (lower.contains('ruijie') || lower.contains('rgos') || lower.contains('aggregateport')) {
      ruijie += 4;
    }
    if (lower.contains('hostname ') || lower.contains('switchport ') || lower.contains('service password-encryption') || lower.contains('snmp-server ')) {
      cisco += 3;
    }
    if (lower.contains('set system ') || lower.contains('set interfaces ') || lower.contains('set security ')) {
      juniper += 5;
    }
    if (lower.contains('firewall zone ') || lower.contains('service-manage ') || lower.contains('usg') || (lower.contains('security-policy') && lower.contains('rule name '))) {
      huaweiUsg += 6;
    }
    if (lower.contains('secpath') || lower.contains('security-zone name ') || lower.contains('security-policy ip') || lower.contains('zone-pair security')) {
      h3cSecPath += 6;
    }
    if (lower.contains('stoneos') || lower.contains('sg-6000') || lower.contains('ip vrouter') || (lower.contains('rule id ') && (lower.contains('src-zone ') || lower.contains('dst-zone ')))) {
      hillstone += 7;
    }
    if (lower.contains('sangfor') || lower.contains('af-') || lower.contains('security-rule ')) {
      sangfor += 6;
    }

    final scores = {
      'huawei': huawei,
      'h3c': h3c,
      'cisco': cisco,
      'ruijie': ruijie,
      'juniper': juniper,
      'huawei_usg': huaweiUsg,
      'h3c_secpath': h3cSecPath,
      'hillstone': hillstone,
      'sangfor': sangfor,
    };
    String best = 'generic';
    var bestVal = 0;
    for (final e in scores.entries) {
      if (e.value > bestVal) {
        bestVal = e.value;
        best = e.key;
      }
    }
    return best;
  }

  /// Redacts likely credentials, hashes, and SNMP community strings for safe report sharing.
  static String redactEvidence(String line) => SecretRedactor.redactConfigLine(line.trim());

  static final RegExp _safePasswordTokenRe = RegExp(
    r'^(?:cipher|irreversible-cipher|hash|md5|sha256|4|5|8|9|encryption|policy|aging|expire|control|level|min-length|type|lifetime|history)$',
    caseSensitive: false,
  );

  /// Detects plaintext or weak reversible passwords across Huawei VRP, H3C Comware,
  /// Cisco IOS/IOS-XE/NX-OS, Ruijie RGOS, and Juniper Junos (v2.8.0).
  static bool hasWeakOrPlaintextPassword(String t) {
    // 1. VRP / Comware explicit `simple` plaintext
    if (RegExp(
      r'\b(?:password|super\s+password(?:\s+level\s+\d+)?|set\s+authentication\s+password|pre-shared-key|authentication-mode|key)\s+simple\s+\S+',
      caseSensitive: false,
    ).hasMatch(t)) {
      return true;
    }
    if (RegExp(r'\bsnmp-agent\s+community\s+(?:read|write)\s+simple\s+\S+', caseSensitive: false).hasMatch(t)) {
      return true;
    }
    // 2. Explicit Type 0 (plaintext) or Type 7 (weak reversible Vigenere)
    if (RegExp(r'\b(?:password|key-string|key)\s+(?:0|7)\s+\S+', caseSensitive: false).hasMatch(t)) {
      return true;
    }
    // 3. Cisco `enable password` (always weak/plaintext even without 0/7)
    if (RegExp(r'^enable\s+password\s+(?:level\s+\d+\s+)?\S+', caseSensitive: false).hasMatch(t)) {
      return true;
    }
    // 4. `secret 0 <val>` or `secret <plaintext>` (without Cisco type 4/5/8/9 hash prefix or modular crypt $n$)
    if (RegExp(r'\bsecret\s+0\s+\S+', caseSensitive: false).hasMatch(t)) {
      return true;
    }
    final secretMatch = RegExp(
      r'^(?:enable|username\s+\S+(?:\s+.*)?)\s+secret\s+(\S+)(?:\s+(\S+))?',
      caseSensitive: false,
    ).firstMatch(t);
    if (secretMatch != null) {
      final first = secretMatch.group(1)!;
      final second = secretMatch.group(2) ?? '';
      final isTypedHash = RegExp(r'^(?:4|5|8|9)$').hasMatch(first) && second.isNotEmpty;
      final isModularCrypt = RegExp(r'^\$[145689]\$').hasMatch(first);
      if (!isTypedHash && !isModularCrypt) return true;
    }
    // 5. `username <user> ... password <plaintext>` (without 0/7/simple or safe cipher keyword)
    final userPwd = RegExp(
      r'^username\s+\S+(?:\s+.*)?\s+password\s+(\S+)',
      caseSensitive: false,
    ).firstMatch(t);
    if (userPwd != null && !_safePasswordTokenRe.hasMatch(userPwd.group(1)!)) {
      return true;
    }
    // 6. Standalone `password <plaintext>` inside line con/vty/aux blocks
    final linePwd = RegExp(r'^password\s+(\S+)', caseSensitive: false).firstMatch(t);
    if (linePwd != null && !_safePasswordTokenRe.hasMatch(linePwd.group(1)!)) {
      return true;
    }
    // 7. Juniper explicit plain-text-password
    if (RegExp(r'\bplain-text-password\s+\S+', caseSensitive: false).hasMatch(t)) {
      return true;
    }
    return false;
  }

  static int _indentOf(String s) {
    var i = 0;
    while (i < s.length && (s[i] == ' ' || s[i] == '\t')) {
      i++;
    }
    return i;
  }

  static bool _isVrpStyle(String v) =>
      v == 'huawei' || v == 'h3c' || v == 'huawei_usg' || v == 'h3c_secpath';

  static bool _isFirewallVendor(String v) =>
      v == 'huawei_usg' || v == 'h3c_secpath' || v == 'hillstone' || v == 'sangfor';

  static LintResult analyze(
    String config, {
    String vendor = 'auto',
    Set<String> disabledRules = const {},
  }) {
    final normalized = config.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final rawLines = normalized.split('\n');
    final detected = detectVendor(normalized);
    final effectiveVendor = vendor == 'auto' ? detected : vendor;
    final vrp = _isVrpStyle(effectiveVendor);
    final isJuniper = effectiveVendor == 'juniper';

    final activeLines = <_CfgLine>[];
    for (var i = 0; i < rawLines.length; i++) {
      final raw = rawLines[i];
      final trimmed = raw.trim();
      if (trimmed.isEmpty || _commentRe.hasMatch(trimmed)) continue;
      if (trimmed == 'quit' || trimmed == 'exit' || trimmed == 'return' || trimmed == 'end') continue;
      activeLines.add(_CfgLine(i + 1, raw, trimmed, _indentOf(raw)));
    }

    // Parse top-level indentation blocks (interfaces, user-interface/line, aaa, etc.).
    final blocks = <_CfgBlock>[];
    _CfgBlock? current;
    for (final line in activeLines) {
      if (line.indent == 0) {
        current = _CfgBlock(line);
        blocks.add(current);
      } else if (current != null) {
        current.body.add(line);
      }
    }

    final findings = <LintFinding>[];
    void add({
      required String ruleId,
      required String title,
      required LintSeverity severity,
      required String category,
      required String description,
      required String remediation,
      int? lineNumber,
      String? section,
      String evidence = '',
    }) {
      if (disabledRules.contains(ruleId)) return;
      findings.add(LintFinding(
        ruleId: ruleId,
        title: title,
        severity: severity,
        category: category,
        description: description,
        remediation: remediation,
        lineNumber: lineNumber,
        section: section,
        rawEvidence: evidence.trim(),
        redactedEvidence: evidence.isEmpty ? '' : redactEvidence(evidence),
      ));
    }

    bool hasNtp = false;
    bool hasSyslog = false;
    bool hasPwdEncryption = false;

    for (final line in activeLines) {
      final t = line.trimmed;
      final neg = _negateRe.hasMatch(t);

      // Presence checks (non-negated)
      if (!neg) {
        if (RegExp(r'^(?:ntp-service\s+(?:unicast-server|refclock-master|unicast-peer)|ntp\s+server|sntp\s+server|set\s+system\s+ntp\s+server)\b', caseSensitive: false).hasMatch(t)) {
          hasNtp = true;
        }
        if (RegExp(r'^(?:info-center\s+loghost\b|logging\s+(?:host|server|\d{1,3}\.\d{1,3}\.)\b|set\s+system\s+syslog\s+host\b)', caseSensitive: false).hasMatch(t)) {
          hasSyslog = true;
        }
        if (RegExp(r'^service\s+password-encryption\b', caseSensitive: false).hasMatch(t)) {
          hasPwdEncryption = true;
        }
      }

      if (neg) continue;

      // SEC-001: Default SNMP community
      final snmpDefault = RegExp(
        r'^snmp-(?:agent|server)\s+community\s+.*\b(public|private)\b',
        caseSensitive: false,
      ).firstMatch(t);
      if (snmpDefault != null) {
        add(
          ruleId: 'SEC-001',
          title: '使用默认 SNMP 团体字 (${snmpDefault.group(1)!.toLowerCase()})',
          severity: LintSeverity.critical,
          category: '认证与口令',
          description: '默认团体字 public/private 极易被内网扫描猜解，可能导致设备信息泄露或配置被篡改。',
          remediation: vrp
              ? 'undo snmp-agent community read <旧团体字>，改为 SNMPv3（authPriv）或高复杂度团体字并绑定 ACL。'
              : 'no snmp-server community <旧团体字>，改用 SNMPv3（priv）或随机长团体字并附加 ACL。',
          lineNumber: line.num,
          evidence: t,
        );
      }

      // SEC-004 / SEC-011: SNMP community without ACL
      final snmpAgent = RegExp(
        r'^snmp-agent\s+community\s+(read|write)\s+(?:(?:cipher|simple)\s+)?\S+(.*)$',
        caseSensitive: false,
      ).firstMatch(t);
      if (snmpAgent != null) {
        final mode = snmpAgent.group(1)!.toLowerCase();
        final rest = snmpAgent.group(2)!.toLowerCase();
        if (!rest.contains('acl ')) {
          final isWrite = mode == 'write';
          add(
            ruleId: isWrite ? 'SEC-004' : 'SEC-011',
            title: isWrite ? 'SNMP 读写 (write) 团体字未绑定 ACL' : 'SNMP 只读团体字未绑定 ACL',
            severity: isWrite ? LintSeverity.critical : LintSeverity.medium,
            category: '管理面安全',
            description: isWrite
                ? '任何可达设备 UDP 161 端口的主机均可凭借读写团体字修改配置。'
                : '未限制允许轮询 SNMP 的网管源 IP，建议通过 ACL 收敛到监控服务器。',
            remediation: 'snmp-agent community $mode cipher <强团体字> acl 2001',
            lineNumber: line.num,
            evidence: t,
          );
        }
      }
      final snmpServer = RegExp(
        r'^snmp-server\s+community\s+\S+\s+(?:view\s+\S+\s+)?(ro|rw)(?:\s+(.*))?$',
        caseSensitive: false,
      ).firstMatch(t);
      if (snmpServer != null) {
        final mode = snmpServer.group(1)!.toLowerCase();
        final rest = (snmpServer.group(2) ?? '').trim();
        if (rest.isEmpty) {
          final isWrite = mode == 'rw';
          add(
            ruleId: isWrite ? 'SEC-004' : 'SEC-011',
            title: isWrite ? 'SNMP 读写 (RW) 团体字未绑定 ACL' : 'SNMP 只读 (RO) 团体字未绑定 ACL',
            severity: isWrite ? LintSeverity.critical : LintSeverity.medium,
            category: '管理面安全',
            description: isWrite
                ? 'SNMP RW 权限未限制源地址，存在被远程修改配置的高风险。'
                : 'SNMP RO 未绑定 ACL，建议仅放行网管监控平台网段。',
            remediation: 'snmp-server community <强团体字> ${mode.toUpperCase()} <ACL_NAME_OR_NUM>',
            lineNumber: line.num,
            evidence: t,
          );
        }
      }

      // SEC-002: Plaintext / weak password
      if (hasWeakOrPlaintextPassword(t)) {
        add(
          ruleId: 'SEC-002',
          title: '存在明文或弱可逆加密口令',
          severity: LintSeverity.critical,
          category: '认证与口令',
          description: 'simple / Type 0 为明文存储，Cisco Type 7 为可秒级还原的弱混淆算法，配置备份泄露即等同口令泄露。',
          remediation: vrp
              ? '改为 irreversible-cipher 或 cipher（例如：local-user admin password irreversible-cipher <强口令>）。'
              : '改用 enable secret / username <name> algorithm-type scrypt secret <强口令>，并启用 service password-encryption。',
          lineNumber: line.num,
          evidence: t,
        );
      }

      // SEC-003: Plaintext HTTP server
      if (RegExp(r'^(?:ip\s+http\s+server|http\s+server\s+enable)\s*$', caseSensitive: false).hasMatch(t) ||
          RegExp(r'^set\s+system\s+services\s+web-management\s+http\b', caseSensitive: false).hasMatch(t)) {
        add(
          ruleId: 'SEC-003',
          title: '启用了明文 HTTP Web 管理服务',
          severity: LintSeverity.critical,
          category: '管理面安全',
          description: 'HTTP 管理口明文传输登录凭据与会话 Cookie，建议关闭 HTTP 并仅保留 HTTPS（或仅用 SSH）。',
          remediation: vrp ? 'undo http server enable' : 'no ip http server',
          lineNumber: line.num,
          evidence: t,
        );
      }

      // SEC-005: Telnet server enabled globally or in line/vty
      if (RegExp(
        r'^(?:telnet\s+server\s+enable|protocol\s+inbound\s+(?:telnet|all)|transport\s+input\s+.*\b(?:telnet|all)\b|set\s+system\s+services\s+telnet\b)',
        caseSensitive: false,
      ).hasMatch(t)) {
        add(
          ruleId: 'SEC-005',
          title: '启用了明文 Telnet 登录',
          severity: LintSeverity.high,
          category: '管理面安全',
          description: 'Telnet 全程明文传输账号、密码与配置命令，易在局域网被嗅探，应仅保留 SSH。',
          remediation: vrp
              ? 'undo telnet server enable；并在 user-interface vty 下执行 protocol inbound ssh。'
              : '在 line vty 0 15 下执行 transport input ssh。',
          lineNumber: line.num,
          evidence: t,
        );
      }

      // SEC-010: SSHv1 compatibility
      if (RegExp(
        r'^(?:ssh\s+server\s+compatible-ssh1x\s+enable|ip\s+ssh\s+version\s+1\b|set\s+system\s+services\s+ssh\s+protocol-version\s+v1\b)',
        caseSensitive: false,
      ).hasMatch(t)) {
        add(
          ruleId: 'SEC-010',
          title: '启用或兼容不安全的 SSHv1',
          severity: LintSeverity.medium,
          category: '管理面安全',
          description: 'SSHv1 存在已知协议加密缺陷，应强制仅使用 SSHv2。',
          remediation: vrp ? 'undo ssh server compatible-ssh1x enable' : 'ip ssh version 2',
          lineNumber: line.num,
          evidence: t,
        );
      }

      // OPS-003: Default hostname
      final hostMatch = RegExp(r'^(?:sysname|hostname|set\s+system\s+host-name)\s+(\S+)', caseSensitive: false).firstMatch(t);
      if (hostMatch != null) {
        final hn = hostMatch.group(1)!.replaceAll(RegExp(r'["\x27;]'), '').toLowerCase();
        if (const {'huawei', 'h3c', 'quidway', 'switch', 'router', 'ruijie', 'localhost'}.contains(hn)) {
          add(
            ruleId: 'OPS-003',
            title: '仍使用出厂默认主机名 (${hostMatch.group(1)})',
            severity: LintSeverity.low,
            category: '规范与基线',
            description: '默认主机名在多台设备并发 SSH 或 Syslog 归集时极易混淆，建议按「站点-角色-序号」规范命名。',
            remediation: vrp ? 'sysname DC1-CORE-SW01' : 'hostname DC1-CORE-SW01',
            lineNumber: line.num,
            evidence: t,
          );
        }
      }
    }

    // Block-level checks
    final activeIps = <String, List<({String iface, int line})>>{};
    final explicitMtus = <int, List<String>>{};
    var missingDescCount = 0;

    for (final block in blocks) {
      final hdr = block.headerLine.trimmed;
      final hdrLower = hdr.toLowerCase();

      // VTY lines
      if (RegExp(r'^(?:user-interface|line)\s+vty\b', caseSensitive: false).hasMatch(hdr)) {
        final bodyActive = block.body.where((l) => !_negateRe.hasMatch(l.trimmed)).toList();
        final hasAcl = bodyActive.any((l) => RegExp(r'^(?:acl\s+|access-class\s+)', caseSensitive: false).hasMatch(l.trimmed));
        final zeroTimeout = bodyActive.where((l) => RegExp(r'^(?:idle-timeout|exec-timeout)\s+0(?:\s+0)?\s*$', caseSensitive: false).hasMatch(l.trimmed)).firstOrNull;
        final hasTimeout = bodyActive.any((l) => RegExp(r'^(?:idle-timeout|exec-timeout)\s+', caseSensitive: false).hasMatch(l.trimmed));
        final noAuth = block.body.where((l) => RegExp(r'^(?:authentication-mode\s+none|no\s+login)\b', caseSensitive: false).hasMatch(l.trimmed)).firstOrNull;

        if (!hasAcl) {
          add(
            ruleId: 'SEC-006',
            title: 'VTY 线路未绑定 ACL 访问限制',
            severity: LintSeverity.high,
            category: '管理面安全',
            description: '未通过 ACL 限定允许 SSH 登录的运维网段/堡垒机，增大暴力破解与横向移动风险。',
            remediation: vrp ? 'acl 2000 inbound' : 'access-class MGMT_VTY in',
            lineNumber: block.headerLine.num,
            section: hdr,
            evidence: hdr,
          );
        }
        if (zeroTimeout != null) {
          add(
            ruleId: 'SEC-007',
            title: 'VTY 空闲超时设为永不断开',
            severity: LintSeverity.high,
            category: '管理面安全',
            description: '超时设为 0 会导致遗忘退出或半开的运维会话长期保持登录态并占用 VTY 通道。',
            remediation: vrp ? 'idle-timeout 15 0' : 'exec-timeout 15 0',
            lineNumber: zeroTimeout.num,
            section: hdr,
            evidence: zeroTimeout.trimmed,
          );
        } else if (!hasTimeout) {
          add(
            ruleId: 'SEC-007',
            title: 'VTY 未显式配置空闲超时时间',
            severity: LintSeverity.high,
            category: '管理面安全',
            description: '建议显式配置 10–15 分钟会话超时，避免依赖不同版本固件的默认行为。',
            remediation: vrp ? 'idle-timeout 15 0' : 'exec-timeout 15 0',
            lineNumber: block.headerLine.num,
            section: hdr,
            evidence: hdr,
          );
        }
        if (noAuth != null) {
          add(
            ruleId: 'SEC-008',
            title: 'VTY 线路禁用认证',
            severity: LintSeverity.high,
            category: '认证与口令',
            description: '远程线路允许无认证直接进入，属于严重安全缺陷。',
            remediation: vrp ? 'authentication-mode aaa' : 'login local',
            lineNumber: noAuth.num,
            section: hdr,
            evidence: noAuth.trimmed,
          );
        }
      }

      // Console / AUX lines
      if (RegExp(r'^(?:user-interface\s+(?:con|aux)|line\s+(?:con|aux))\b', caseSensitive: false).hasMatch(hdr)) {
        final noAuth = block.body.where((l) => RegExp(r'^(?:authentication-mode\s+none|no\s+login)\b', caseSensitive: false).hasMatch(l.trimmed)).firstOrNull;
        if (noAuth != null) {
          add(
            ruleId: 'SEC-008',
            title: 'Console / AUX 线路禁用认证',
            severity: LintSeverity.high,
            category: '认证与口令',
            description: '物理串口未设置认证，任何接触机柜的人员均可直接获得设备控制权。',
            remediation: vrp ? 'authentication-mode aaa（或 password cipher <强口令>）' : 'login local',
            lineNumber: noAuth.num,
            section: hdr,
            evidence: noAuth.trimmed,
          );
        }
      }

      // Interface blocks
      if (hdrLower.startsWith('interface ')) {
        final isShutdown = block.body.any((l) => l.trimmed.toLowerCase() == 'shutdown');
        if (isShutdown) continue;

        final isLogicalIgnored = RegExp(
          r'^interface\s+(?:loopback|lo\d|null|mgmt-null|inloopback|register-tunnel|bdi)',
          caseSensitive: false,
        ).hasMatch(hdr);

        final hasDesc = block.body.any((l) => RegExp(r'^description\s+\S', caseSensitive: false).hasMatch(l.trimmed));
        final isPhysicalOrLag = RegExp(
          r'^interface\s+(?:gigabitethernet|tengigabitethernet|ten-gigabitethernet|xgigabitethernet|25ge|40ge|100ge|fastethernet|ethernet|eth-trunk|bridge-aggregation|port-channel|aggregateport|gi|fa|te|ge|xge)\d',
          caseSensitive: false,
        ).hasMatch(hdr);

        if (isPhysicalOrLag && !hasDesc && missingDescCount < 15) {
          missingDescCount++;
          add(
            ruleId: 'NET-002',
            title: '活跃接口缺少 description 描述',
            severity: LintSeverity.low,
            category: '规范与基线',
            description: '未 shutdown 的接口缺少对端设备/端口描述，排障或割接时容易误拔/误关。',
            remediation: '在 $hdr 下补充：description TO_<对端设备>_<对端端口>',
            lineNumber: block.headerLine.num,
            section: hdr,
            evidence: hdr,
          );
        }

        // VRF name (if any) so overlapping VPN IPs don't trigger false duplicate IPv4 alerts.
        var vrf = 'default';
        for (final l in block.body) {
          final vm = RegExp(
            r'^(?:ip\s+binding\s+vpn-instance|ip\s+vrf\s+forwarding|vrf\s+forwarding|vrf\s+member)\s+(\S+)',
            caseSensitive: false,
          ).firstMatch(l.trimmed);
          if (vm != null) {
            vrf = vm.group(1)!.toLowerCase();
            break;
          }
        }

        for (final l in block.body) {
          if (_negateRe.hasMatch(l.trimmed)) continue;
          final ipm = RegExp(r'^ip\s+address\s+(\d{1,3}(?:\.\d{1,3}){3})\b', caseSensitive: false).firstMatch(l.trimmed);
          if (ipm != null) {
            final ip = ipm.group(1)!;
            if (_ipv4Re.hasMatch(ip) && ip != '0.0.0.0') {
              activeIps.putIfAbsent('$vrf|$ip', () => []).add((iface: hdr, line: l.num));
            }
          }
          if (!isLogicalIgnored) {
            final mtum = RegExp(r'^(?:mtu|ip\s+mtu)\s+(\d{3,5})\b', caseSensitive: false).firstMatch(l.trimmed);
            if (mtum != null) {
              final mtu = int.tryParse(mtum.group(1)!);
              if (mtu != null && mtu >= 576 && mtu <= 65535) {
                explicitMtus.putIfAbsent(mtu, () => []).add(hdr.replaceFirst(RegExp(r'^interface\s+', caseSensitive: false), ''));
              }
            }
          }
        }
      }
    }

    // NET-001: Duplicate IPv4 within same VRF
    for (final entry in activeIps.entries) {
      if (entry.value.length > 1) {
        final parts = entry.key.split('|');
        final vrf = parts[0];
        final ip = parts[1];
        final listText = entry.value.map((e) => '${e.iface} (L${e.line})').join('、');
        add(
          ruleId: 'NET-001',
          title: '活跃接口存在重复 IPv4：$ip',
          severity: LintSeverity.high,
          category: '接口与路由',
          description: '同一路由实例 ($vrf) 中多个未关闭接口配置了相同 IPv4 地址：$listText。',
          remediation: '核对地址规划并修改重复接口的 IPv4，或确认是否应划分至不同 VRF / VPN 实例。',
          lineNumber: entry.value.first.line,
          evidence: '$ip → $listText',
        );
      }
    }

    // NET-003: Explicit MTU mismatch
    if (explicitMtus.length >= 2) {
      final summary = explicitMtus.entries
          .map((e) => 'MTU ${e.key}: ${e.value.take(5).join(", ")}${e.value.length > 5 ? " 等${e.value.length}口" : ""}')
          .join('；');
      add(
        ruleId: 'NET-003',
        title: '活跃接口间存在显式 MTU 不一致（${explicitMtus.keys.join(" / ")}）',
        severity: LintSeverity.medium,
        category: '接口与路由',
        description: '同一设备上显式配置了多种 MTU 值（$summary）。若两端 OSPF 邻居或 VXLAN/巨帧链路 MTU 不一致，易导致卡 ExStart 或大包丢弃。',
        remediation: '核对链路两端及聚合口成员的 MTU 是否一致；如确为业务差异（如外网 PPPoE 1492 vs 内网 9000），请确认为预期配置。',
        evidence: summary,
      );
    }

    // Global baseline checks (only when config has meaningful content)
    if (activeLines.length >= 5) {
      if ((effectiveVendor == 'cisco' || effectiveVendor == 'ruijie') && !hasPwdEncryption) {
        add(
          ruleId: 'SEC-009',
          title: '未开启 service password-encryption',
          severity: LintSeverity.high,
          category: '认证与口令',
          description: '未开启全局口令加密时，线路口令与旧式用户口令会以明文形式出现在 running-config 中。',
          remediation: '在全局配置模式执行：service password-encryption（并优先使用 secret / scrypt）。',
        );
      }
      if (!hasNtp) {
        add(
          ruleId: 'OPS-001',
          title: '未检测到 NTP 时钟同步配置',
          severity: LintSeverity.medium,
          category: '审计与时钟',
          description: '缺少 NTP 会导致日志时间戳漂移，故障跨设备溯源与证书校验困难。',
          remediation: isJuniper
              ? 'set system ntp server 10.0.0.123'
              : (vrp ? 'ntp-service unicast-server 10.0.0.123' : 'ntp server 10.0.0.123'),
        );
      }
      if (!hasSyslog) {
        add(
          ruleId: 'OPS-002',
          title: '未检测到远端 Syslog 日志主机',
          severity: LintSeverity.medium,
          category: '审计与时钟',
          description: '设备重启或异常宕机后本地日志缓冲可能丢失，建议推送至集中式 Syslog 服务器。',
          remediation: isJuniper
              ? 'set system syslog host 10.0.0.51 any warning'
              : (vrp ? 'info-center loghost 10.0.0.51' : 'logging host 10.0.0.51'),
        );
      }
    }

    // ==================== Firewall baseline checks (FW-001 / FW-002 / FW-003) ====================
    final isFw = _isFirewallVendor(effectiveVendor);
    final untrustIfaces = <String>{};
    for (final block in blocks) {
      final hdrLow = block.headerLine.trimmed.toLowerCase();
      if (RegExp(r'^(?:firewall\s+zone\s+untrust|security-zone\s+name\s+untrust)\b').hasMatch(hdrLow)) {
        for (final bl in block.body) {
          final m = RegExp(r'^(?:add\s+interface|import\s+interface)\s+(\S+)', caseSensitive: false)
              .firstMatch(bl.trimmed);
          if (m != null) untrustIfaces.add(m.group(1)!.toLowerCase());
        }
      }
    }

    // FW-002: Firewall interface plaintext / overly broad management exposure
    for (final block in blocks) {
      final hdr = block.headerLine.trimmed;
      if (!hdr.toLowerCase().startsWith('interface ')) continue;
      final isShutdown = block.body.any((l) => l.trimmed.toLowerCase() == 'shutdown');
      if (isShutdown) continue;
      final ifaceName = hdr.replaceFirst(RegExp(r'^interface\s+', caseSensitive: false), '').trim().toLowerCase();
      final inUntrust = untrustIfaces.contains(ifaceName) ||
          block.body.any((l) => RegExp(r'^\s*zone\s+untrust\b', caseSensitive: false).hasMatch(l.trimmed));

      for (final bl in block.body) {
        final lt = bl.trimmed;
        if (_negateRe.hasMatch(lt)) continue;
        final svcMgmt = RegExp(
          r'^(?:service-manage\s+(all|http|telnet|snmp)\s+permit|manage\s+(all|http|telnet|snmp))\b',
          caseSensitive: false,
        ).firstMatch(lt);
        if (svcMgmt != null) {
          final svc = (svcMgmt.group(1) ?? svcMgmt.group(2) ?? 'manage').toUpperCase();
          add(
            ruleId: 'FW-002',
            title: inUntrust
                ? '非信任区接口开放管理服务 ($svc)'
                : '防火墙接口开放高危/明文管理服务 ($svc)',
            severity: inUntrust || svc == 'ALL' ? LintSeverity.critical : LintSeverity.high,
            category: '管理面安全',
            description: inUntrust
                ? '接口属于 untrust 外网/非信任安全域，却放行了 $svc 管理访问，极易遭受公网扫描与暴力破解。'
                : '接口开启了 $svc 管理服务（明文协议或全协议放行），建议仅在独立带外管理口开放 HTTPS / SSH。',
            remediation: effectiveVendor == 'hillstone'
                ? 'no manage ${svc.toLowerCase()}（仅保留受控 HTTPS/SSH）'
                : 'undo service-manage ${svc.toLowerCase()} permit（仅保留受控 HTTPS/SSH 并配 ACL）',
            lineNumber: bl.num,
            section: hdr,
            evidence: lt,
          );
        }
      }
    }

    // Extract firewall security-policy rule sub-blocks (Huawei USG, H3C SecPath, Hillstone, Sangfor)
    final fwRules = <({String name, int line, List<_CfgLine> lines})>[];
    for (final block in blocks) {
      final hdr = block.headerLine.trimmed;
      final hdrLow = hdr.toLowerCase();
      if (RegExp(r'^(?:rule\s+id\s+\S+|security-rule\s+\S+)\b').hasMatch(hdrLow)) {
        fwRules.add((name: hdr, line: block.headerLine.num, lines: block.body));
      } else if (hdrLow.startsWith('security-policy')) {
        String? curRule;
        int curLine = block.headerLine.num;
        var curLines = <_CfgLine>[];
        void flushRule() {
          if (curRule != null) {
            fwRules.add((name: curRule, line: curLine, lines: curLines));
          }
        }
        for (final bl in block.body) {
          final lt = bl.trimmed;
          if (RegExp(r'^rule\s+(?:name\s+\S+|\d+(?:\s+name\s+\S+)?)', caseSensitive: false).hasMatch(lt)) {
            flushRule();
            curRule = lt;
            curLine = bl.num;
            curLines = [];
          } else if (curRule != null) {
            curLines.add(bl);
          }
        }
        flushRule();
      }
    }

    final unloggedPermitRules = <String>[];
    int? firstUnloggedLine;
    for (final rule in fwRules) {
      final nonNeg = rule.lines.where((l) => !_negateRe.hasMatch(l.trimmed)).toList();
      final isDisabled = nonNeg.any((l) => RegExp(r'^(?:disable|status\s+disable|enable\s+false)\b', caseSensitive: false).hasMatch(l.trimmed));
      if (isDisabled) continue;

      final isPermit = nonNeg.any((l) => RegExp(r'^(?:action\s+(?:permit|pass|allow)|permit\b)', caseSensitive: false).hasMatch(l.trimmed));
      if (!isPermit) continue;

      bool hasNonAny(RegExp keyRe) {
        final matched = nonNeg.where((l) => keyRe.hasMatch(l.trimmed)).toList();
        if (matched.isEmpty) return false;
        return matched.any((l) => !RegExp(r'\bany\b|\ball\b|0\.0\.0\.0/0', caseSensitive: false).hasMatch(l.trimmed));
      }

      final hasSrcAddr = hasNonAny(RegExp(r'^(?:source-address|source-ip|src-addr|src-ip)\b', caseSensitive: false));
      final hasDstAddr = hasNonAny(RegExp(r'^(?:destination-address|destination-ip|dst-addr|dst-ip)\b', caseSensitive: false));
      final hasService = hasNonAny(RegExp(r'^(?:service|application)\b', caseSensitive: false));
      final hasZoneRestrict = hasNonAny(RegExp(r'^(?:source-zone|destination-zone|src-zone|dst-zone)\b', caseSensitive: false));
      final mentionsAnyZone = nonNeg.any((l) => RegExp(r'^(?:source-zone|destination-zone|src-zone|dst-zone)\s+any\b', caseSensitive: false).hasMatch(l.trimmed));

      if (!hasSrcAddr && !hasDstAddr && !hasService && (!hasZoneRestrict || mentionsAnyZone || nonNeg.any((l) => RegExp(r'\bany\b', caseSensitive: false).hasMatch(l.trimmed)))) {
        add(
          ruleId: 'FW-001',
          title: '防火墙存在全放行安全策略 (${rule.name})',
          severity: LintSeverity.critical,
          category: '防火墙策略',
          description: '安全策略「${rule.name}」动作设为放行且未限制源/目的地址与服务（any → any），违背最小权限原则，使防火墙形同虚设。',
          remediation: '按业务矩阵收敛 source-address / destination-address / service，禁止全放行策略长期驻留。',
          lineNumber: rule.line,
          section: rule.name,
          evidence: '${rule.name} (${nonNeg.map((e) => e.trimmed).take(4).join("; ")})',
        );
      }

      final hasLog = nonNeg.any((l) => RegExp(r'\b(?:logging|log\s+session|session\s+logging|log\s+enable)\b', caseSensitive: false).hasMatch(l.trimmed));
      if (!hasLog && isFw) {
        unloggedPermitRules.add(rule.name);
        firstUnloggedLine ??= rule.line;
      }
    }

    if (unloggedPermitRules.isNotEmpty) {
      final preview = unloggedPermitRules.take(4).join('、');
      final more = unloggedPermitRules.length > 4 ? ' 等 ${unloggedPermitRules.length} 条' : '';
      add(
        ruleId: 'FW-003',
        title: '防火墙放行策略未开启会话日志（$preview$more）',
        severity: LintSeverity.medium,
        category: '防火墙审计',
        description: '检测到 ${unloggedPermitRules.length} 条生效的放行策略未启用会话日志记录，发生入侵或异常外联时难以溯源。',
        remediation: effectiveVendor == 'hillstone'
            ? '在关键放行策略下启用：log session-start 与 log session-end'
            : (effectiveVendor == 'h3c_secpath'
                ? '在关键放行策略下启用：logging enable'
                : '在关键放行策略下启用：session logging enable（或 logging enable）'),
        lineNumber: firstUnloggedLine,
        evidence: '$preview$more',
      );
    }

    // Sort: critical -> high -> medium -> low, then lineNumber
    findings.sort((a, b) {
      final sc = a.severity.index.compareTo(b.severity.index);
      if (sc != 0) return sc;
      return (a.lineNumber ?? 1 << 20).compareTo(b.lineNumber ?? 1 << 20);
    });

    // Compute 0..100 score (cap NET-002 penalty at 10)
    var penalty = 0;
    var descPenalty = 0;
    for (final f in findings) {
      if (f.ruleId == 'NET-002') {
        if (descPenalty < 10) {
          final step = (f.severity.penalty).clamp(0, 10 - descPenalty);
          descPenalty += step;
          penalty += step;
        }
      } else {
        penalty += f.severity.penalty;
      }
    }
    final score = (100 - penalty).clamp(0, 100);

    return LintResult(
      vendor: effectiveVendor,
      detectedVendor: detected,
      score: score,
      totalLines: rawLines.length,
      findings: findings,
    );
  }

  static String formatMarkdown(LintResult res, {bool redactSecrets = true}) {
    final buf = StringBuffer()
      ..writeln('# NetPulse 配置安全体检报告')
      ..writeln()
      ..writeln('- **综合评分**：${res.score}/100（${res.grade}）')
      ..writeln('- **识别厂商**：${vendorLabel(res.vendor)}（共 ${res.totalLines} 行）')
      ..writeln('- **发现统计**：严重 ${res.criticalCount} · 高危 ${res.highCount} · 中危 ${res.mediumCount} · 建议 ${res.lowCount}')
      ..writeln('- **脱敏模式**：${redactSecrets ? "已开启（敏感口令/团体字已替换为 <REDACTED>）" : "未开启（分享前请谨慎核对）"}')
      ..writeln();

    if (res.findings.isEmpty) {
      buf.writeln('> 未发现命中当前基线规则的风险项。');
      return buf.toString();
    }

    for (final f in res.findings) {
      final loc = f.lineNumber != null ? '第 ${f.lineNumber} 行' : '全局配置';
      final sec = f.section != null ? ' · `${f.section}`' : '';
      buf
        ..writeln('### [${f.severity.label}] ${f.ruleId} ${f.title}')
        ..writeln('- **位置**：$loc$sec（${f.category}）');
      final ev = f.evidence(redact: redactSecrets);
      if (ev.isNotEmpty) {
        buf.writeln('- **命中片段**：`$ev`');
      }
      buf
        ..writeln('- **风险说明**：${f.description}')
        ..writeln('- **整改建议**：`${f.remediation}`')
        ..writeln();
    }
    return buf.toString();
  }

  static String _esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static String formatHtml(LintResult res, {bool redactSecrets = true}) {
    String color(LintSeverity s) => switch (s) {
          LintSeverity.critical => '#dc2626',
          LintSeverity.high => '#ea580c',
          LintSeverity.medium => '#ca8a04',
          LintSeverity.low => '#2563eb',
        };
    final rows = StringBuffer();
    for (final f in res.findings) {
      final ev = f.evidence(redact: redactSecrets);
      rows.writeln('''
      <div class="item">
        <div class="hdr">
          <span class="badge" style="background:${color(f.severity)}">${_esc(f.severity.label)}</span>
          <code>${_esc(f.ruleId)}</code>
          <strong>${_esc(f.title)}</strong>
          <span class="meta">${f.lineNumber != null ? "L${f.lineNumber}" : "全局"}${f.section != null ? " · ${_esc(f.section!)}" : ""} · ${_esc(f.category)}</span>
        </div>
        ${ev.isNotEmpty ? '<pre>${_esc(ev)}</pre>' : ''}
        <p>${_esc(f.description)}</p>
        <p class="fix"><strong>整改建议：</strong><code>${_esc(f.remediation)}</code></p>
      </div>''');
    }
    return '''<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<title>NetPulse 配置安全体检报告</title>
<style>
  body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;background:#f8fafc;color:#0f172a;margin:0;padding:24px;}
  .wrap{max-width:960px;margin:0 auto;}
  .sum{background:#fff;border:1px solid #e2e8f0;border-radius:14px;padding:18px 20px;margin-bottom:16px;}
  .score{font-size:32px;font-weight:800;margin-right:12px;}
  .item{background:#fff;border:1px solid #e2e8f0;border-radius:12px;padding:14px 16px;margin-bottom:10px;}
  .hdr{display:flex;flex-wrap:wrap;gap:8px;align-items:center;}
  .badge{color:#fff;font-size:12px;font-weight:700;padding:2px 8px;border-radius:999px;}
  .meta{color:#64748b;font-size:12px;margin-left:auto;}
  pre{background:#0f172a;color:#e2e8f0;padding:8px 10px;border-radius:8px;overflow:auto;font-size:12px;}
  p{font-size:13px;line-height:1.55;margin:6px 0;}
  .fix{color:#065f46;}
  code{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:12px;}
</style>
</head>
<body>
<div class="wrap">
  <div class="sum">
    <h1 style="margin:0 0 8px 0;font-size:20px;">NetPulse 配置安全体检报告</h1>
    <div><span class="score">${res.score}/100</span><strong>${_esc(res.grade)}</strong> · ${_esc(vendorLabel(res.vendor))} · 共 ${res.totalLines} 行</div>
    <p style="color:#475569;">严重 ${res.criticalCount} · 高危 ${res.highCount} · 中危 ${res.mediumCount} · 建议 ${res.lowCount} · 脱敏模式：${redactSecrets ? "已开启" : "未开启"}</p>
  </div>
  ${res.findings.isEmpty ? '<div class="item">未发现命中当前基线规则的风险项。</div>' : rows.toString()}
</div>
</body>
</html>''';
  }

  /// Sanitized example configs (RFC 1918 IPs and obvious fake placeholders only).
  static const String sampleHuaweiConfig = '''
#
sysname Huawei
#
telnet server enable
http server enable
#
snmp-agent
snmp-agent community read simple public
snmp-agent community write cipher FAKE_RW_TOKEN_EXAMPLE
#
interface Vlanif10
 ip address 10.0.10.1 255.255.255.0
#
interface GigabitEthernet0/0/1
 port link-type trunk
 mtu 9000
#
interface GigabitEthernet0/0/2
 description TO_ACCESS_SW02
 mtu 1500
#
user-interface con 0
 authentication-mode none
user-interface vty 0 4
 protocol inbound telnet
 idle-timeout 0 0
#
''';

  static const String sampleCiscoConfig = '''
!
hostname Switch
!
enable password 0 FAKE_DEMO_PASS_0
ip http server
ip ssh version 1
!
snmp-server community public RO
snmp-server community FAKE_RW_EXAMPLE RW
!
interface GigabitEthernet0/1
 ip address 10.1.0.1 255.255.255.0
 no shutdown
!
interface GigabitEthernet0/2
 description TO_UPLINK
 ip address 10.1.0.1 255.255.255.0
!
line vty 0 4
 transport input telnet ssh
 exec-timeout 0 0
!
end
''';
}

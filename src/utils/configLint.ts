/**
 * Pure-offline network configuration security & hygiene lint engine (NetPulse Web v1.3.0).
 * Mirrors `ConfigLintEngine` in the Flutter client (17 rules, zero uploads, default secret redaction).
 */

export type LintSeverity = 'critical' | 'high' | 'medium' | 'low';

export const LINT_SEVERITY_META: Record<LintSeverity, { label: string; penalty: number; order: number; color: string }> = {
  critical: { label: '严重', penalty: 20, order: 0, color: '#dc2626' },
  high: { label: '高危', penalty: 10, order: 1, color: '#ea580c' },
  medium: { label: '中危', penalty: 5, order: 2, color: '#ca8a04' },
  low: { label: '建议', penalty: 2, order: 3, color: '#2563eb' },
};

export const LINT_VENDORS: Array<{ id: string; label: string }> = [
  { id: 'auto', label: '自动识别' },
  { id: 'huawei', label: '华为 VRP' },
  { id: 'h3c', label: '华三 Comware' },
  { id: 'cisco', label: '思科 IOS / NX-OS' },
  { id: 'ruijie', label: '锐捷 RGOS' },
  { id: 'juniper', label: 'Juniper Junos' },
  { id: 'huawei_usg', label: '华为 USG 防火墙' },
  { id: 'h3c_secpath', label: '华三 SecPath 防火墙' },
  { id: 'hillstone', label: '山石 StoneOS 防火墙' },
  { id: 'sangfor', label: '深信服 AF 防火墙' },
];

export function lintVendorLabel(id: string): string {
  return LINT_VENDORS.find((v) => v.id === id)?.label ?? '通用';
}

export interface LintFinding {
  ruleId: string;
  title: string;
  severity: LintSeverity;
  category: string;
  description: string;
  remediation: string;
  lineNumber?: number;
  section?: string;
  rawEvidence: string;
  redactedEvidence: string;
}

export interface LintResult {
  vendor: string;
  detectedVendor: string;
  score: number;
  grade: string;
  totalLines: number;
  findings: LintFinding[];
  counts: Record<LintSeverity, number>;
}

interface CfgLine {
  num: number;
  raw: string;
  trimmed: string;
  indent: number;
}

interface CfgBlock {
  header: CfgLine;
  body: CfgLine[];
}

const COMMENT_RE = /^(?:#|!|\/\/|\/\*|\*)/;
const NEGATE_RE = /^(?:undo|no|delete|deactivate)\s+/i;
const IPV4_RE = /^(?:(?:25[0-5]|2[0-4]\d|[01]?\d\d?)\.){3}(?:25[0-5]|2[0-4]\d|[01]?\d\d?)$/;
const DEFAULT_HOSTS = new Set(['huawei', 'h3c', 'quidway', 'switch', 'router', 'ruijie', 'localhost']);

export function detectLintVendor(config: string): string {
  const lower = config.toLowerCase();
  const s: Record<string, number> = {
    huawei: 0, h3c: 0, cisco: 0, ruijie: 0, juniper: 0,
    huawei_usg: 0, h3c_secpath: 0, hillstone: 0, sangfor: 0,
  };
  if (lower.includes('sysname ')) { s.huawei += 2; s.h3c += 2; s.huawei_usg += 1; s.h3c_secpath += 1; }
  if (lower.includes('undo ')) { s.huawei += 2; s.h3c += 2; s.huawei_usg += 1; s.h3c_secpath += 1; }
  if (lower.includes('vlan batch') || lower.includes('eth-trunk') || lower.includes('vlanif') || lower.includes('stelnet')) s.huawei += 3;
  if (lower.includes('comware') || lower.includes('bridge-aggregation') || lower.includes('vlan-interface') || (lower.includes('line vty') && lower.includes('sysname'))) s.h3c += 3;
  if (lower.includes('ruijie') || lower.includes('rgos') || lower.includes('aggregateport')) s.ruijie += 4;
  if (lower.includes('hostname ') || lower.includes('switchport ') || lower.includes('service password-encryption') || lower.includes('snmp-server ')) s.cisco += 3;
  if (lower.includes('set system ') || lower.includes('set interfaces ') || lower.includes('set security ')) s.juniper += 5;
  if (lower.includes('firewall zone ') || lower.includes('service-manage ') || lower.includes('usg') || (lower.includes('security-policy') && lower.includes('rule name '))) s.huawei_usg += 6;
  if (lower.includes('secpath') || lower.includes('security-zone name ') || lower.includes('security-policy ip') || lower.includes('zone-pair security')) s.h3c_secpath += 6;
  if (lower.includes('stoneos') || lower.includes('sg-6000') || lower.includes('ip vrouter') || (lower.includes('rule id ') && (lower.includes('src-zone ') || lower.includes('dst-zone ')))) s.hillstone += 7;
  if (lower.includes('sangfor') || lower.includes('af-') || lower.includes('security-rule ')) s.sangfor += 6;

  let best = 'generic';
  let bestVal = 0;
  for (const [k, v] of Object.entries(s)) {
    if (v > bestVal) { best = k; bestVal = v; }
  }
  return best;
}

export function redactLintEvidence(line: string): string {
  let out = line.trim();
  out = out.replace(
    /\b(password|passphrase|secret|pre-shared-key|key-string|authentication-key|plain-text-password|key|cipher|hash)\s+(?:(simple|cipher|irreversible-cipher|hash|md5|sha256|0|4|5|7|8|9)\s+)?(\S+)/gi,
    (full, kw: string, mode: string | undefined, val: string) => {
      const vl = val.toLowerCase();
      if (vl === 'encryption' || vl === 'type' || vl === 'control' || vl === 'policy' || vl === 'aging' || vl === 'expire' || vl === 'min-length') return full;
      return mode ? `${kw} ${mode} <REDACTED>` : `${kw} <REDACTED>`;
    },
  );
  out = out.replace(/\b(snmp-agent\s+community\s+(?:read|write)\s+(?:(?:cipher|simple)\s+)?)(\S+)/gi, '$1<REDACTED>');
  out = out.replace(/\b(snmp-server\s+community\s+)(\S+)/gi, '$1<REDACTED>');
  return out;
}

const SAFE_PASSWORD_TOKENS = /^(?:cipher|irreversible-cipher|hash|md5|sha256|4|5|8|9|encryption|policy|aging|expire|control|level|min-length|type|lifetime|history)$/i;

export function hasWeakOrPlaintextPassword(t: string): boolean {
  // 1. VRP / Comware explicit `simple` plaintext
  if (/\b(?:password|super\s+password(?:\s+level\s+\d+)?|set\s+authentication\s+password|pre-shared-key|authentication-mode|key)\s+simple\s+\S+/i.test(t)) {
    return true;
  }
  if (/\bsnmp-agent\s+community\s+(?:read|write)\s+simple\s+\S+/i.test(t)) {
    return true;
  }
  // 2. Explicit Type 0 (plaintext) or Type 7 (weak reversible Vigenere)
  if (/\b(?:password|key-string|key)\s+(?:0|7)\s+\S+/i.test(t)) {
    return true;
  }
  // 3. Cisco `enable password` (always weak/plaintext even without 0/7)
  if (/^enable\s+password\s+(?:level\s+\d+\s+)?\S+/i.test(t)) {
    return true;
  }
  // 4. `secret 0 <val>` or `secret <plaintext>` (without Cisco type 4/5/8/9 hash prefix or modular crypt $n$)
  if (/\bsecret\s+0\s+\S+/i.test(t)) {
    return true;
  }
  const secretMatch = /^(?:enable|username\s+\S+(?:\s+.*)?)\s+secret\s+(\S+)(?:\s+(\S+))?/i.exec(t);
  if (secretMatch) {
    const first = secretMatch[1];
    const second = secretMatch[2] ?? '';
    const isTypedHash = /^(?:4|5|8|9)$/.test(first) && second.length > 0;
    const isModularCrypt = /^\$[145689]\$/.test(first);
    if (!isTypedHash && !isModularCrypt) return true;
  }
  // 5. `username <user> ... password <plaintext>` (no 0/7/simple keyword, and not a safe hash/cipher keyword)
  const userPwd = /^username\s+\S+(?:\s+.*)?\s+password\s+(\S+)/i.exec(t);
  if (userPwd && !SAFE_PASSWORD_TOKENS.test(userPwd[1])) {
    return true;
  }
  // 6. Standalone `password <plaintext>` inside line con/vty/aux blocks
  const linePwd = /^password\s+(\S+)/i.exec(t);
  if (linePwd && !SAFE_PASSWORD_TOKENS.test(linePwd[1])) {
    return true;
  }
  // 7. Juniper explicit plain-text-password
  if (/\bplain-text-password\s+\S+/i.test(t)) {
    return true;
  }
  return false;
}

export function analyzeConfig(config: string, vendor = 'auto'): LintResult {
  const normalized = config.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
  const rawLines = normalized.split('\n');
  const detectedVendor = detectLintVendor(normalized);
  const effectiveVendor = vendor === 'auto' ? detectedVendor : vendor;
  const vrp = effectiveVendor === 'huawei' || effectiveVendor === 'h3c' || effectiveVendor === 'huawei_usg' || effectiveVendor === 'h3c_secpath';
  const isFw = effectiveVendor === 'huawei_usg' || effectiveVendor === 'h3c_secpath' || effectiveVendor === 'hillstone' || effectiveVendor === 'sangfor';
  const isJuniper = effectiveVendor === 'juniper';

  const activeLines: CfgLine[] = [];
  for (let i = 0; i < rawLines.length; i++) {
    const raw = rawLines[i];
    const trimmed = raw.trim();
    if (!trimmed || COMMENT_RE.test(trimmed)) continue;
    if (trimmed === 'quit' || trimmed === 'exit' || trimmed === 'return' || trimmed === 'end') continue;
    let indent = 0;
    while (indent < raw.length && (raw[indent] === ' ' || raw[indent] === '\t')) indent++;
    activeLines.push({ num: i + 1, raw, trimmed, indent });
  }

  const blocks: CfgBlock[] = [];
  let current: CfgBlock | null = null;
  for (const line of activeLines) {
    if (line.indent === 0) {
      current = { header: line, body: [] };
      blocks.push(current);
    } else if (current) {
      current.body.push(line);
    }
  }

  const findings: LintFinding[] = [];
  const add = (f: Omit<LintFinding, 'rawEvidence' | 'redactedEvidence'> & { evidence?: string }) => {
    const ev = (f.evidence ?? '').trim();
    findings.push({
      ruleId: f.ruleId,
      title: f.title,
      severity: f.severity,
      category: f.category,
      description: f.description,
      remediation: f.remediation,
      lineNumber: f.lineNumber,
      section: f.section,
      rawEvidence: ev,
      redactedEvidence: ev ? redactLintEvidence(ev) : '',
    });
  };

  let hasNtp = false;
  let hasSyslog = false;
  let hasPwdEnc = false;

  for (const line of activeLines) {
    const t = line.trimmed;
    const neg = NEGATE_RE.test(t);
    if (!neg) {
      if (/^(?:ntp-service\s+(?:unicast-server|refclock-master|unicast-peer)|ntp\s+server|sntp\s+server|set\s+system\s+ntp\s+server)\b/i.test(t)) hasNtp = true;
      if (/^(?:info-center\s+loghost\b|logging\s+(?:host|server|\d{1,3}\.\d{1,3}\.)\b|set\s+system\s+syslog\s+host\b)/i.test(t)) hasSyslog = true;
      if (/^service\s+password-encryption\b/i.test(t)) hasPwdEnc = true;
    }
    if (neg) continue;

    const snmpDef = /^snmp-(?:agent|server)\s+community\s+.*\b(public|private)\b/i.exec(t);
    if (snmpDef) {
      add({
        ruleId: 'SEC-001',
        title: `使用默认 SNMP 团体字 (${snmpDef[1].toLowerCase()})`,
        severity: 'critical',
        category: '认证与口令',
        description: '默认团体字 public/private 极易被内网扫描猜解，可能导致信息泄露或配置被篡改。',
        remediation: vrp ? '改为 SNMPv3（authPriv）或高复杂度团体字并绑定 ACL。' : '改用 SNMPv3（priv）或随机长团体字并附加 ACL。',
        lineNumber: line.num,
        evidence: t,
      });
    }

    const snmpAgent = /^snmp-agent\s+community\s+(read|write)\s+(?:(?:cipher|simple)\s+)?\S+(.*)$/i.exec(t);
    if (snmpAgent && !snmpAgent[2].toLowerCase().includes('acl ')) {
      const isWrite = snmpAgent[1].toLowerCase() === 'write';
      add({
        ruleId: isWrite ? 'SEC-004' : 'SEC-011',
        title: isWrite ? 'SNMP 读写 (write) 团体字未绑定 ACL' : 'SNMP 只读团体字未绑定 ACL',
        severity: isWrite ? 'critical' : 'medium',
        category: '管理面安全',
        description: isWrite ? '任何可达 UDP 161 的主机均可凭读写团体字修改配置。' : '未限制允许轮询 SNMP 的网管源 IP，建议绑定 ACL。',
        remediation: `snmp-agent community ${snmpAgent[1].toLowerCase()} cipher <强团体字> acl 2001`,
        lineNumber: line.num,
        evidence: t,
      });
    }

    const snmpServer = /^snmp-server\s+community\s+\S+\s+(?:view\s+\S+\s+)?(ro|rw)(?:\s+(.*))?$/i.exec(t);
    if (snmpServer && !(snmpServer[2] ?? '').trim()) {
      const isWrite = snmpServer[1].toLowerCase() === 'rw';
      add({
        ruleId: isWrite ? 'SEC-004' : 'SEC-011',
        title: isWrite ? 'SNMP 读写 (RW) 团体字未绑定 ACL' : 'SNMP 只读 (RO) 团体字未绑定 ACL',
        severity: isWrite ? 'critical' : 'medium',
        category: '管理面安全',
        description: isWrite ? 'SNMP RW 未限制源地址，存在远程修改配置高风险。' : 'SNMP RO 未绑定 ACL，建议仅放行监控平台网段。',
        remediation: `snmp-server community <强团体字> ${snmpServer[1].toUpperCase()} <ACL>`,
        lineNumber: line.num,
        evidence: t,
      });
    }

    if (hasWeakOrPlaintextPassword(t)) {
      add({
        ruleId: 'SEC-002',
        title: '存在明文或弱可逆加密口令',
        severity: 'critical',
        category: '认证与口令',
        description: 'simple / Type 0 为明文，Type 7 为弱可逆混淆，配置泄露即等同口令泄露。',
        remediation: vrp ? '改为 irreversible-cipher 或 cipher。' : '改用 enable secret / scrypt secret，并开启 service password-encryption。',
        lineNumber: line.num,
        evidence: t,
      });
    }

    if (/^(?:ip\s+http\s+server|http\s+server\s+enable)\s*$/i.test(t) || /^set\s+system\s+services\s+web-management\s+http\b/i.test(t)) {
      add({
        ruleId: 'SEC-003',
        title: '启用了明文 HTTP Web 管理服务',
        severity: 'critical',
        category: '管理面安全',
        description: 'HTTP 管理口明文传输凭据与会话，建议关闭 HTTP 仅保留 HTTPS 或 SSH。',
        remediation: vrp ? 'undo http server enable' : 'no ip http server',
        lineNumber: line.num,
        evidence: t,
      });
    }

    if (/^(?:telnet\s+server\s+enable|protocol\s+inbound\s+(?:telnet|all)|transport\s+input\s+.*\b(?:telnet|all)\b|set\s+system\s+services\s+telnet\b)/i.test(t)) {
      add({
        ruleId: 'SEC-005',
        title: '启用了明文 Telnet 登录',
        severity: 'high',
        category: '管理面安全',
        description: 'Telnet 明文传输账号与命令，应仅保留 SSH。',
        remediation: vrp ? 'undo telnet server enable；VTY 下执行 protocol inbound ssh。' : 'line vty 下执行 transport input ssh。',
        lineNumber: line.num,
        evidence: t,
      });
    }

    if (/^(?:ssh\s+server\s+compatible-ssh1x\s+enable|ip\s+ssh\s+version\s+1\b|set\s+system\s+services\s+ssh\s+protocol-version\s+v1\b)/i.test(t)) {
      add({
        ruleId: 'SEC-010',
        title: '启用或兼容不安全的 SSHv1',
        severity: 'medium',
        category: '管理面安全',
        description: 'SSHv1 存在已知加密缺陷，应强制仅使用 SSHv2。',
        remediation: vrp ? 'undo ssh server compatible-ssh1x enable' : 'ip ssh version 2',
        lineNumber: line.num,
        evidence: t,
      });
    }

    const hm = /^(?:sysname|hostname|set\s+system\s+host-name)\s+(\S+)/i.exec(t);
    if (hm && DEFAULT_HOSTS.has(hm[1].replace(/["';]/g, '').toLowerCase())) {
      add({
        ruleId: 'OPS-003',
        title: `仍使用出厂默认主机名 (${hm[1]})`,
        severity: 'low',
        category: '规范与基线',
        description: '默认主机名在多机运维与日志归集时易混淆，建议按规范命名。',
        remediation: vrp ? 'sysname DC1-CORE-SW01' : 'hostname DC1-CORE-SW01',
        lineNumber: line.num,
        evidence: t,
      });
    }
  }

  const activeIps = new Map<string, Array<{ iface: string; line: number }>>();
  const explicitMtus = new Map<number, string[]>();
  let missingDescCount = 0;

  for (const block of blocks) {
    const hdr = block.header.trimmed;
    const bodyActive = block.body.filter((l) => !NEGATE_RE.test(l.trimmed));

    if (/^(?:user-interface|line)\s+vty\b/i.test(hdr)) {
      const hasAcl = bodyActive.some((l) => /^(?:acl\s+|access-class\s+)/i.test(l.trimmed));
      const zeroTo = bodyActive.find((l) => /^(?:idle-timeout|exec-timeout)\s+0(?:\s+0)?\s*$/i.test(l.trimmed));
      const hasTo = bodyActive.some((l) => /^(?:idle-timeout|exec-timeout)\s+/i.test(l.trimmed));
      const noAuth = block.body.find((l) => /^(?:authentication-mode\s+none|no\s+login)\b/i.test(l.trimmed));
      if (!hasAcl) {
        add({ ruleId: 'SEC-006', title: 'VTY 线路未绑定 ACL 访问限制', severity: 'high', category: '管理面安全', description: '未通过 ACL 限定允许登录的运维网段。', remediation: vrp ? 'acl 2000 inbound' : 'access-class MGMT_VTY in', lineNumber: block.header.num, section: hdr, evidence: hdr });
      }
      if (zeroTo) {
        add({ ruleId: 'SEC-007', title: 'VTY 空闲超时设为永不断开', severity: 'high', category: '管理面安全', description: '超时为 0 会导致遗忘会话长期保持登录态。', remediation: vrp ? 'idle-timeout 15 0' : 'exec-timeout 15 0', lineNumber: zeroTo.num, section: hdr, evidence: zeroTo.trimmed });
      } else if (!hasTo) {
        add({ ruleId: 'SEC-007', title: 'VTY 未显式配置空闲超时时间', severity: 'high', category: '管理面安全', description: '建议显式配置 10–15 分钟会话超时。', remediation: vrp ? 'idle-timeout 15 0' : 'exec-timeout 15 0', lineNumber: block.header.num, section: hdr, evidence: hdr });
      }
      if (noAuth) {
        add({ ruleId: 'SEC-008', title: 'VTY 线路禁用认证', severity: 'high', category: '认证与口令', description: '远程线路允许无认证直接登录。', remediation: vrp ? 'authentication-mode aaa' : 'login local', lineNumber: noAuth.num, section: hdr, evidence: noAuth.trimmed });
      }
    }

    if (/^(?:user-interface\s+(?:con|aux)|line\s+(?:con|aux))\b/i.test(hdr)) {
      const noAuth = block.body.find((l) => /^(?:authentication-mode\s+none|no\s+login)\b/i.test(l.trimmed));
      if (noAuth) {
        add({ ruleId: 'SEC-008', title: 'Console / AUX 线路禁用认证', severity: 'high', category: '认证与口令', description: '物理串口未设置认证，存在本地越权风险。', remediation: vrp ? 'authentication-mode aaa' : 'login local', lineNumber: noAuth.num, section: hdr, evidence: noAuth.trimmed });
      }
    }

    if (hdr.toLowerCase().startsWith('interface ')) {
      if (block.body.some((l) => l.trimmed.toLowerCase() === 'shutdown')) continue;
      const isIgnored = /^interface\s+(?:loopback|lo\d|null|mgmt-null|inloopback|register-tunnel|bdi)/i.test(hdr);
      const isPhys = /^interface\s+(?:gigabitethernet|tengigabitethernet|ten-gigabitethernet|xgigabitethernet|25ge|40ge|100ge|fastethernet|ethernet|eth-trunk|bridge-aggregation|port-channel|aggregateport|gi|fa|te|ge|xge)\d/i.test(hdr);
      const hasDesc = block.body.some((l) => /^description\s+\S/i.test(l.trimmed));
      if (isPhys && !hasDesc && missingDescCount < 15) {
        missingDescCount++;
        add({ ruleId: 'NET-002', title: '活跃接口缺少 description 描述', severity: 'low', category: '规范与基线', description: '未 shutdown 接口缺少对端描述，排障割接易误操作。', remediation: `在 ${hdr} 下补充 description`, lineNumber: block.header.num, section: hdr, evidence: hdr });
      }
      let vrf = 'default';
      for (const l of block.body) {
        const vm = /^(?:ip\s+binding\s+vpn-instance|ip\s+vrf\s+forwarding|vrf\s+forwarding|vrf\s+member)\s+(\S+)/i.exec(l.trimmed);
        if (vm) { vrf = vm[1].toLowerCase(); break; }
      }
      for (const l of block.body) {
        if (NEGATE_RE.test(l.trimmed)) continue;
        const ipm = /^ip\s+address\s+(\d{1,3}(?:\.\d{1,3}){3})\b/i.exec(l.trimmed);
        if (ipm && IPV4_RE.test(ipm[1]) && ipm[1] !== '0.0.0.0') {
          const key = `${vrf}|${ipm[1]}`;
          const arr = activeIps.get(key) ?? [];
          arr.push({ iface: hdr, line: l.num });
          activeIps.set(key, arr);
        }
        if (!isIgnored) {
          const mtum = /^(?:mtu|ip\s+mtu)\s+(\d{3,5})\b/i.exec(l.trimmed);
          if (mtum) {
            const mtu = Number(mtum[1]);
            if (mtu >= 576 && mtu <= 65535) {
              const arr = explicitMtus.get(mtu) ?? [];
              arr.push(hdr.replace(/^interface\s+/i, ''));
              explicitMtus.set(mtu, arr);
            }
          }
        }
      }
    }
  }

  for (const [key, list] of activeIps.entries()) {
    if (list.length > 1) {
      const [vrf, ip] = key.split('|');
      const txt = list.map((e) => `${e.iface} (L${e.line})`).join('、');
      add({ ruleId: 'NET-001', title: `活跃接口存在重复 IPv4：${ip}`, severity: 'high', category: '接口与路由', description: `同一实例 (${vrf}) 中多个活跃接口配置了相同 IPv4：${txt}。`, remediation: '核对地址规划或划分至不同 VRF。', lineNumber: list[0].line, evidence: `${ip} → ${txt}` });
    }
  }

  if (explicitMtus.size >= 2) {
    const summary = Array.from(explicitMtus.entries())
      .map(([k, v]) => `MTU ${k}: ${v.slice(0, 5).join(', ')}${v.length > 5 ? ` 等${v.length}口` : ''}`)
      .join('；');
    add({ ruleId: 'NET-003', title: `活跃接口间存在显式 MTU 不一致（${Array.from(explicitMtus.keys()).join(' / ')}）`, severity: 'medium', category: '接口与路由', description: `检测到多种显式 MTU（${summary}），易导致 OSPF 卡 ExStart 或巨帧丢包。`, remediation: '核对链路两端及聚合口成员 MTU 是否一致。', evidence: summary });
  }

  if (activeLines.length >= 5) {
    if ((effectiveVendor === 'cisco' || effectiveVendor === 'ruijie') && !hasPwdEnc) {
      add({ ruleId: 'SEC-009', title: '未开启 service password-encryption', severity: 'high', category: '认证与口令', description: '未开启全局口令加密时，部分线路与旧式用户口令会以明文保存。', remediation: 'service password-encryption' });
    }
    if (!hasNtp) {
      add({ ruleId: 'OPS-001', title: '未检测到 NTP 时钟同步配置', severity: 'medium', category: '审计与时钟', description: '缺少 NTP 会导致日志时间戳漂移，故障溯源困难。', remediation: isJuniper ? 'set system ntp server 10.0.0.123' : (vrp ? 'ntp-service unicast-server 10.0.0.123' : 'ntp server 10.0.0.123') });
    }
    if (!hasSyslog) {
      add({ ruleId: 'OPS-002', title: '未检测到远端 Syslog 日志主机', severity: 'medium', category: '审计与时钟', description: '设备重启后本地日志可能丢失，建议推送至集中式 Syslog。', remediation: isJuniper ? 'set system syslog host 10.0.0.51 any warning' : (vrp ? 'info-center loghost 10.0.0.51' : 'logging host 10.0.0.51') });
    }
  }

  // Firewall baseline checks (FW-001 / FW-002 / FW-003)
  const untrustIfaces = new Set<string>();
  for (const block of blocks) {
    const hdrLow = block.header.trimmed.toLowerCase();
    if (/^(?:firewall\s+zone\s+untrust|security-zone\s+name\s+untrust)\b/.test(hdrLow)) {
      for (const bl of block.body) {
        const m = /^(?:add\s+interface|import\s+interface)\s+(\S+)/i.exec(bl.trimmed);
        if (m) untrustIfaces.add(m[1].toLowerCase());
      }
    }
  }

  for (const block of blocks) {
    const hdr = block.header.trimmed;
    if (!hdr.toLowerCase().startsWith('interface ')) continue;
    if (block.body.some((l) => l.trimmed.toLowerCase() === 'shutdown')) continue;
    const ifaceName = hdr.replace(/^interface\s+/i, '').trim().toLowerCase();
    const inUntrust = untrustIfaces.has(ifaceName) || block.body.some((l) => /^zone\s+untrust\b/i.test(l.trimmed));
    for (const bl of block.body) {
      const lt = bl.trimmed;
      if (NEGATE_RE.test(lt)) continue;
      const m = /^(?:service-manage\s+(all|http|telnet|snmp)\s+permit|manage\s+(all|http|telnet|snmp))\b/i.exec(lt);
      if (m) {
        const svc = (m[1] ?? m[2] ?? 'manage').toUpperCase();
        add({
          ruleId: 'FW-002',
          title: inUntrust ? `非信任区接口开放管理服务 (${svc})` : `防火墙接口开放高危/明文管理服务 (${svc})`,
          severity: inUntrust || svc === 'ALL' ? 'critical' : 'high',
          category: '管理面安全',
          description: inUntrust
            ? `接口属于 untrust 非信任域却放行了 ${svc} 管理访问，极易遭受公网扫描与暴力破解。`
            : `接口开启了 ${svc} 管理服务（明文或全协议放行），建议仅在带外管理口开放受控 HTTPS / SSH。`,
          remediation: effectiveVendor === 'hillstone'
            ? `no manage ${svc.toLowerCase()}（仅保留受控 HTTPS/SSH）`
            : `undo service-manage ${svc.toLowerCase()} permit（仅保留受控 HTTPS/SSH）`,
          lineNumber: bl.num,
          section: hdr,
          evidence: lt,
        });
      }
    }
  }

  const fwRules: Array<{ name: string; line: number; lines: CfgLine[] }> = [];
  for (const block of blocks) {
    const hdr = block.header.trimmed;
    const hdrLow = hdr.toLowerCase();
    if (/^(?:rule\s+id\s+\S+|security-rule\s+\S+)\b/.test(hdrLow)) {
      fwRules.push({ name: hdr, line: block.header.num, lines: block.body });
    } else if (hdrLow.startsWith('security-policy')) {
      let curRule: string | null = null;
      let curLine = block.header.num;
      let curLines: CfgLine[] = [];
      const flush = () => { if (curRule) fwRules.push({ name: curRule, line: curLine, lines: curLines }); };
      for (const bl of block.body) {
        const lt = bl.trimmed;
        if (/^rule\s+(?:name\s+\S+|\d+(?:\s+name\s+\S+)?)/i.test(lt)) {
          flush();
          curRule = lt;
          curLine = bl.num;
          curLines = [];
        } else if (curRule) {
          curLines.push(bl);
        }
      }
      flush();
    }
  }

  const unloggedPermits: string[] = [];
  let firstUnloggedLine: number | undefined;
  for (const rule of fwRules) {
    const nonNeg = rule.lines.filter((l) => !NEGATE_RE.test(l.trimmed));
    if (nonNeg.some((l) => /^(?:disable|status\s+disable|enable\s+false)\b/i.test(l.trimmed))) continue;
    if (!nonNeg.some((l) => /^(?:action\s+(?:permit|pass|allow)|permit\b)/i.test(l.trimmed))) continue;

    const hasNonAny = (re: RegExp) => {
      const m = nonNeg.filter((l) => re.test(l.trimmed));
      return m.length > 0 && m.some((l) => !/\bany\b|\ball\b|0\.0\.0\.0\/0/i.test(l.trimmed));
    };
    const hasSrc = hasNonAny(/^(?:source-address|source-ip|src-addr|src-ip)\b/i);
    const hasDst = hasNonAny(/^(?:destination-address|destination-ip|dst-addr|dst-ip)\b/i);
    const hasSvc = hasNonAny(/^(?:service|application)\b/i);
    const hasZone = hasNonAny(/^(?:source-zone|destination-zone|src-zone|dst-zone)\b/i);
    const anyZone = nonNeg.some((l) => /^(?:source-zone|destination-zone|src-zone|dst-zone)\s+any\b/i.test(l.trimmed));

    if (!hasSrc && !hasDst && !hasSvc && (!hasZone || anyZone || nonNeg.some((l) => /\bany\b/i.test(l.trimmed)))) {
      add({
        ruleId: 'FW-001',
        title: `防火墙存在全放行安全策略 (${rule.name})`,
        severity: 'critical',
        category: '防火墙策略',
        description: `安全策略「${rule.name}」放行且未限制源/目的地址与服务（any → any），违背最小权限原则。`,
        remediation: '按业务矩阵收敛 source-address / destination-address / service，禁止全放行策略长期驻留。',
        lineNumber: rule.line,
        section: rule.name,
        evidence: `${rule.name} (${nonNeg.map((e) => e.trimmed).slice(0, 4).join('; ')})`,
      });
    }

    const hasLog = nonNeg.some((l) => /\b(?:logging|log\s+session|session\s+logging|log\s+enable)\b/i.test(l.trimmed));
    if (!hasLog && isFw) {
      unloggedPermits.push(rule.name);
      firstUnloggedLine ??= rule.line;
    }
  }

  if (unloggedPermits.length > 0) {
    const preview = unloggedPermits.slice(0, 4).join('、');
    const more = unloggedPermits.length > 4 ? ` 等 ${unloggedPermits.length} 条` : '';
    add({
      ruleId: 'FW-003',
      title: `防火墙放行策略未开启会话日志（${preview}${more}）`,
      severity: 'medium',
      category: '防火墙审计',
      description: `检测到 ${unloggedPermits.length} 条放行策略未启用会话日志记录，发生异常外联时难以溯源。`,
      remediation: effectiveVendor === 'hillstone'
        ? '在关键放行策略下启用：log session-start 与 log session-end'
        : (effectiveVendor === 'h3c_secpath' ? '在关键放行策略下启用：logging enable' : '在关键放行策略下启用：session logging enable'),
      lineNumber: firstUnloggedLine,
      evidence: `${preview}${more}`,
    });
  }

  findings.sort((a, b) => (LINT_SEVERITY_META[a.severity].order - LINT_SEVERITY_META[b.severity].order) || ((a.lineNumber ?? 1e9) - (b.lineNumber ?? 1e9)));

  const counts: Record<LintSeverity, number> = { critical: 0, high: 0, medium: 0, low: 0 };
  let penalty = 0;
  let descPenalty = 0;
  for (const f of findings) {
    counts[f.severity]++;
    const p = LINT_SEVERITY_META[f.severity].penalty;
    if (f.ruleId === 'NET-002') {
      const addP = Math.min(p, Math.max(0, 10 - descPenalty));
      descPenalty += addP;
      penalty += addP;
    } else {
      penalty += p;
    }
  }
  const score = Math.max(0, Math.min(100, 100 - penalty));
  const grade = score >= 90 ? '优秀' : score >= 75 ? '良好' : score >= 55 ? '需整改' : '高风险';

  return { vendor: effectiveVendor, detectedVendor, score, grade, totalLines: rawLines.length, findings, counts };
}

function escHtml(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}

export function formatLintMarkdown(res: LintResult, redact = true): string {
  const lines = [
    '# NetPulse 配置安全体检报告',
    '',
    `- **综合评分**：${res.score}/100（${res.grade}）`,
    `- **识别厂商**：${lintVendorLabel(res.vendor)}（共 ${res.totalLines} 行）`,
    `- **发现统计**：严重 ${res.counts.critical} · 高危 ${res.counts.high} · 中危 ${res.counts.medium} · 建议 ${res.counts.low}`,
    `- **脱敏模式**：${redact ? '已开启（敏感口令已替换为 <REDACTED>）' : '未开启'}`,
    '',
  ];
  if (res.findings.length === 0) {
    lines.push('> 未发现命中当前基线规则的风险项。');
    return lines.join('\n');
  }
  for (const f of res.findings) {
    const ev = redact ? f.redactedEvidence : f.rawEvidence;
    lines.push(`### [${LINT_SEVERITY_META[f.severity].label}] ${f.ruleId} ${f.title}`);
    lines.push(`- **位置**：${f.lineNumber ? `第 ${f.lineNumber} 行` : '全局配置'}${f.section ? ` · \`${f.section}\`` : ''}（${f.category}）`);
    if (ev) lines.push(`- **命中片段**：\`${ev}\``);
    lines.push(`- **风险说明**：${f.description}`);
    lines.push(`- **整改建议**：\`${f.remediation}\``);
    lines.push('');
  }
  return lines.join('\n');
}

export function formatLintHtml(res: LintResult, redact = true): string {
  const items = res.findings.map((f) => {
    const ev = redact ? f.redactedEvidence : f.rawEvidence;
    const m = LINT_SEVERITY_META[f.severity];
    return `<div class="item"><div class="hdr"><span class="badge" style="background:${m.color}">${escHtml(m.label)}</span><code>${escHtml(f.ruleId)}</code><strong>${escHtml(f.title)}</strong><span class="meta">${f.lineNumber ? `L${f.lineNumber}` : '全局'}${f.section ? ` · ${escHtml(f.section)}` : ''} · ${escHtml(f.category)}</span></div>${ev ? `<pre>${escHtml(ev)}</pre>` : ''}<p>${escHtml(f.description)}</p><p class="fix"><strong>整改建议：</strong><code>${escHtml(f.remediation)}</code></p></div>`;
  }).join('\n');
  return `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>NetPulse 配置安全体检报告</title><style>body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;background:#f8fafc;color:#0f172a;margin:0;padding:24px}.wrap{max-width:960px;margin:0 auto}.sum,.item{background:#fff;border:1px solid #e2e8f0;border-radius:12px;padding:14px 16px;margin-bottom:10px}.score{font-size:32px;font-weight:800;margin-right:10px}.hdr{display:flex;flex-wrap:wrap;gap:8px;align-items:center}.badge{color:#fff;font-size:12px;font-weight:700;padding:2px 8px;border-radius:999px}.meta{color:#64748b;font-size:12px;margin-left:auto}pre{background:#0f172a;color:#e2e8f0;padding:8px 10px;border-radius:8px;overflow:auto;font-size:12px}.fix{color:#065f46}code{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:12px}</style></head><body><div class="wrap"><div class="sum"><h1 style="margin:0 0 8px;font-size:20px">NetPulse 配置安全体检报告</h1><div><span class="score">${res.score}/100</span><strong>${escHtml(res.grade)}</strong> · ${escHtml(lintVendorLabel(res.vendor))} · 共 ${res.totalLines} 行</div><p style="color:#475569">严重 ${res.counts.critical} · 高危 ${res.counts.high} · 中危 ${res.counts.medium} · 建议 ${res.counts.low}</p></div>${items || '<div class="item">未发现命中当前基线规则的风险项。</div>'}</div></body></html>`;
}

export const SAMPLE_HUAWEI_CONFIG = `#
sysname Huawei
#
telnet server enable
http server enable
#
snmp-agent community read simple public
snmp-agent community write cipher FAKE_RW_TOKEN_EXAMPLE
#
interface GigabitEthernet0/0/1
 port link-type trunk
 mtu 9000
#
interface GigabitEthernet0/0/2
 description TO_ACCESS_SW02
 mtu 1500
#
user-interface vty 0 4
 protocol inbound telnet
 idle-timeout 0 0
#`;

export const SAMPLE_CISCO_CONFIG = `!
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
!
interface GigabitEthernet0/2
 description TO_UPLINK
 ip address 10.1.0.1 255.255.255.0
!
line vty 0 4
 transport input telnet ssh
 exec-timeout 0 0
!`;

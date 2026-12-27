//! Offline network configuration security baseline auditor for CLI / CI pipelines.
//! Covers Huawei VRP, H3C Comware, Cisco IOS/NX-OS, Ruijie, Juniper, and domestic firewalls.

use regex::{Regex, RegexBuilder};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CustomLintRule {
    pub id: String,
    #[serde(default = "default_custom_severity")]
    pub severity: String, // critical | high | medium | low
    pub title: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub fix: String,
    pub pattern: String,
    #[serde(default)]
    pub must_contain: bool,
    #[serde(default)]
    pub vendor: Option<String>,
}

fn default_custom_severity() -> String {
    "medium".to_string()
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct RulesBundleEnvelope {
    #[serde(default)]
    lint_rules: Vec<CustomLintRule>,
}

/// Parses a NetPulse declarative `rules.json` file (either `{ "lintRules": [...] }` or `[...]`).
pub fn parse_custom_rules_json(raw: &str) -> Result<Vec<CustomLintRule>, String> {
    let trimmed = raw.trim().trim_start_matches('\u{FEFF}');
    if trimmed.is_empty() {
        return Ok(Vec::new());
    }
    if trimmed.starts_with('[') {
        serde_json::from_str::<Vec<CustomLintRule>>(trimmed)
            .map_err(|e| format!("解析自定义规则数组失败: {e}"))
    } else {
        let env: RulesBundleEnvelope = serde_json::from_str(trimmed)
            .map_err(|e| format!("解析规则包 JSON 失败: {e}"))?;
        Ok(env.lint_rules)
    }
}

/// Loads all custom lint rules from enabled declarative `rules` plugins on disk.
pub fn load_enabled_plugin_lint_rules() -> Vec<CustomLintRule> {
    let mut rules = Vec::new();
    for (_id, _name, json) in crate::plugins::load_enabled_rules_bundles() {
        if let Ok(parsed) = parse_custom_rules_json(&json) {
            rules.extend(parsed);
        }
    }
    rules
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LintFinding {
    pub id: String,
    pub severity: String, // critical | high | medium | low
    pub title: String,
    pub detail: String,
    pub remediation: String,
    pub line_no: Option<usize>,
    pub snippet: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ConfigLintReport {
    pub vendor: String,
    pub total_lines: usize,
    pub score: u8,
    pub critical: usize,
    pub high: usize,
    pub medium: usize,
    pub low: usize,
    pub findings: Vec<LintFinding>,
}

pub fn detect_vendor(content: &str) -> String {
    let lower = content.to_ascii_lowercase();
    if lower.contains("usg") || lower.contains("security-policy") && lower.contains("source-zone") {
        return "huawei-usg".to_string();
    }
    if lower.contains("secpath") || lower.contains("security-policy ip") {
        return "h3c-secpath".to_string();
    }
    if lower.contains("hillstone") || lower.contains("sg-6000") || lower.contains("rule id ") {
        return "hillstone".to_string();
    }
    if lower.contains("sysname ") && (lower.contains("vlan batch") || lower.contains("huawei")) {
        return "huawei".to_string();
    }
    if lower.contains("sysname ") && (lower.contains("h3c") || lower.contains("comware")) {
        return "h3c".to_string();
    }
    if lower.contains("sysname ") {
        return "huawei".to_string();
    }
    if lower.contains("set system host-name") || lower.contains("security {") {
        return "juniper".to_string();
    }
    if lower.contains("hostname ") || lower.contains("enable secret") || lower.contains("line vty") {
        return "cisco".to_string();
    }
    "generic".to_string()
}

fn find_first_match(lines: &[&str], re: &Regex) -> Option<(usize, String)> {
    for (idx, line) in lines.iter().enumerate() {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') || trimmed.starts_with('!') {
            continue;
        }
        if re.is_match(line) {
            return Some((idx + 1, trimmed.to_string()));
        }
    }
    None
}

fn find_first_active_match(lines: &[&str], re: &Regex) -> Option<(usize, String)> {
    for (idx, line) in lines.iter().enumerate() {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') || trimmed.starts_with('!') {
            continue;
        }
        let low = trimmed.to_ascii_lowercase();
        if low.starts_with("undo ") || low.starts_with("no ") {
            continue;
        }
        if re.is_match(line) {
            return Some((idx + 1, trimmed.to_string()));
        }
    }
    None
}

fn redact_snippet(raw: &str) -> String {
    let re = Regex::new(
        r"(?i)(password|secret|community|passphrase)((?:\s+(?:simple|cipher|irreversible-cipher|read|write|0|7))*)\s+(\S+)",
    )
    .unwrap();
    re.replace_all(raw, "$1$2 ******").to_string()
}

pub fn analyze_config_text(content: &str, vendor_hint: Option<&str>) -> ConfigLintReport {
    analyze_config_text_with_rules(content, vendor_hint, &[])
}

pub fn analyze_config_text_with_rules(
    content: &str,
    vendor_hint: Option<&str>,
    extra_rules: &[CustomLintRule],
) -> ConfigLintReport {
    let normalized = content.replace("\r\n", "\n");
    let lines: Vec<&str> = normalized.lines().collect();
    let vendor = match vendor_hint.map(str::trim).filter(|s| !s.is_empty() && *s != "auto") {
        Some(v) => v.to_ascii_lowercase(),
        None => detect_vendor(&normalized),
    };

    let mut findings: Vec<LintFinding> = Vec::new();
    let mut push_match = |id: &str,
                          sev: &str,
                          title: &str,
                          detail: &str,
                          remediation: &str,
                          m: Option<(usize, String)>,
                          redact: bool| {
        if let Some((ln, snip)) = m {
            findings.push(LintFinding {
                id: id.to_string(),
                severity: sev.to_string(),
                title: title.to_string(),
                detail: detail.to_string(),
                remediation: remediation.to_string(),
                line_no: Some(ln),
                snippet: Some(if redact { redact_snippet(&snip) } else { snip }),
            });
        }
    };

    // 1. Plaintext / reversible passwords
    let re_plain_pwd = Regex::new(r"(?i)\b(?:password\s+(?:simple|0|7)\s+\S+|enable\s+password\s+(?:0|7)?\s*\S+|username\s+\S+\s+password\s+(?:0|7)\s+\S+)").unwrap();
    push_match(
        "SEC-001",
        "critical",
        "存在明文或可逆弱加密口令（simple / Type 0 / Type 7）",
        "配置中使用了明文或可秒级还原的 Type 7/simple 口令，配置文件一旦泄露将直接暴露管理权限。",
        "改用 `password irreversible-cipher`（华为/H3C）或 `enable secret` / `algorithm-type scrypt`（思科）。",
        find_first_match(&lines, &re_plain_pwd),
        true,
    );

    // 2. Weak default SNMP community
    let re_snmp_weak = Regex::new(r"(?i)snmp-agent\s+community\s+(?:read|write)\s+(?:simple\s+)?(?:public|private|admin|123456)\b|snmp-server\s+community\s+(?:public|private|admin|123456)\b").unwrap();
    push_match(
        "SEC-002",
        "critical",
        "SNMP 使用默认或弱团体字（public / private）",
        "弱 SNMP v1/v2c 团体字易被扫描器读取全网拓扑甚至修改设备配置。",
        "迁移至 SNMPv3 USM（authPriv AES-128），或更换高强度随机团体字并绑定来源 ACL。",
        find_first_match(&lines, &re_snmp_weak),
        true,
    );

    // 3. Telnet enabled
    let re_telnet = Regex::new(r"(?i)(?:^|\s)(?:telnet\s+server\s+enable|protocol\s+inbound\s+(?:telnet|all)|transport\s+input\s+.*\btelnet\b|transport\s+input\s+all)").unwrap();
    push_match(
        "SEC-003",
        "high",
        "启用了明文 Telnet 远程管理",
        "Telnet 传输全部凭据与命令明文，在同网段或镜像口下可被直接嗅探。",
        "关闭 Telnet 服务（`undo telnet server enable`），VTY 仅放行 SSHv2（`protocol inbound ssh` / `transport input ssh`）。",
        find_first_active_match(&lines, &re_telnet),
        false,
    );

    // 4. Plaintext HTTP web management
    let re_http = Regex::new(r"(?i)(?:^|\s)(?:ip\s+http\s+server\b|http\s+server\s+enable\b)").unwrap();
    let re_no_http = Regex::new(r"(?i)(?:no\s+ip\s+http\s+server|undo\s+http\s+server)").unwrap();
    if find_first_match(&lines, &re_no_http).is_none() {
        push_match(
            "SEC-004",
            "high",
            "开启了明文 HTTP Web 管理服务",
            "HTTP 管理界面未加密，登录 Cookie 与口令存在窃听风险。",
            "禁用明文 HTTP，仅保留 HTTPS（`undo http server enable` / `no ip http server`）。",
            find_first_active_match(&lines, &re_http),
            false,
        );
    }

    // 5. SSH v1 / weak compatibility
    let re_sshv1 = Regex::new(r"(?i)(?:ssh\s+server\s+compatible-ssh1x\s+enable|ip\s+ssh\s+version\s+1\b)").unwrap();
    push_match(
        "SEC-005",
        "high",
        "允许过时的 SSHv1 协议兼容",
        "SSHv1 存在已知加密缺陷与中间人攻击漏洞。",
        "强制使用 SSHv2（`undo ssh server compatible-ssh1x enable` / `ip ssh version 2`）。",
        find_first_active_match(&lines, &re_sshv1),
        false,
    );

    // 6. Overly permissive ACL / Firewall any-any
    let re_any_any = Regex::new(r"(?i)(?:rule\s+\d+\s+permit\s+ip\s+source\s+any\s+destination\s+any|permit\s+ip\s+any\s+any\b|action\s+permit\b)").unwrap();
    if let Some((ln, snip)) = find_first_match(&lines, &re_any_any) {
        if !snip.to_ascii_lowercase().starts_with("action permit")
            || normalized.to_ascii_lowercase().contains("source-zone untrust")
        {
            findings.push(LintFinding {
                id: "FW-001".to_string(),
                severity: "high".to_string(),
                title: "存在全放行宽泛策略（permit ip any any）".to_string(),
                detail: "宽泛放行规则会绕过最小权限隔离，扩大横向渗透面。".to_string(),
                remediation: "按业务矩阵收敛源/目的网段与具体端口，并在末尾保留显式拒绝与日志记录。".to_string(),
                line_no: Some(ln),
                snippet: Some(snip),
            });
        }
    }

    // 7. VTY missing ACL restriction
    let has_vty = Regex::new(r"(?i)(?:user-interface\s+vty|line\s+vty)").unwrap().is_match(&normalized);
    let has_vty_acl = Regex::new(r"(?i)(?:acl\s+\d+\s+inbound|access-class\s+\S+\s+in)").unwrap().is_match(&normalized);
    if has_vty && !has_vty_acl {
        findings.push(LintFinding {
            id: "SEC-006".to_string(),
            severity: "medium".to_string(),
            title: "VTY 远程登录线路未绑定来源限制 ACL".to_string(),
            detail: "未限制管理来源 IP 时，任意可达主机均可尝试暴力破解 SSH/Telnet。".to_string(),
            remediation: "在 VTY 下绑定仅放行堡垒机/运维网段的 ACL（`acl 2000 inbound` / `access-class ... in`）。".to_string(),
            line_no: None,
            snippet: None,
        });
    }

    // 8. Missing idle timeout
    let has_idle = Regex::new(r"(?i)(?:idle-timeout\s+[1-9]|exec-timeout\s+[1-9])").unwrap().is_match(&normalized);
    let re_zero_timeout = Regex::new(r"(?i)(?:idle-timeout\s+0\s+0|exec-timeout\s+0\s+0)").unwrap();
    if let Some((ln, snip)) = find_first_match(&lines, &re_zero_timeout) {
        findings.push(LintFinding {
            id: "SEC-007".to_string(),
            severity: "medium".to_string(),
            title: "终端会话空闲超时被设为永不超时 (0 0)".to_string(),
            detail: "无人值守终端永久保持登录状态存在物理/会话接管风险。".to_string(),
            remediation: "建议配置 10–15 分钟空闲自动登出（如 `idle-timeout 15 0`）。".to_string(),
            line_no: Some(ln),
            snippet: Some(snip),
        });
    } else if has_vty && !has_idle {
        findings.push(LintFinding {
            id: "SEC-007".to_string(),
            severity: "low".to_string(),
            title: "未显式配置 VTY 会话空闲超时".to_string(),
            detail: "建议显式声明超时基线以满足等保合规要求。".to_string(),
            remediation: "在 VTY 下配置 `idle-timeout 10 0` 或 `exec-timeout 10 0`。".to_string(),
            line_no: None,
            snippet: None,
        });
    }

    // 9. Missing NTP or Syslog auditing
    let has_ntp = Regex::new(r"(?i)(?:ntp-service|ntp\s+server)").unwrap().is_match(&normalized);
    if !has_ntp && lines.len() >= 8 {
        findings.push(LintFinding {
            id: "OPS-001".to_string(),
            severity: "low".to_string(),
            title: "未检测到 NTP 时钟同步配置".to_string(),
            detail: "设备时钟漂移会导致故障日志与割接时间线无法跨设备对齐。".to_string(),
            remediation: "配置统一内网时钟源（如 `ntp-service unicast-server <IP>`）。".to_string(),
            line_no: None,
            snippet: None,
        });
    }

    let has_syslog = Regex::new(r"(?i)(?:info-center\s+loghost|logging\s+(?:host\s+)?\d+\.\d+\.\d+\.\d+)").unwrap().is_match(&normalized);
    if !has_syslog && lines.len() >= 8 {
        findings.push(LintFinding {
            id: "OPS-002".to_string(),
            severity: "low".to_string(),
            title: "未配置集中 Syslog 日志外发主机".to_string(),
            detail: "设备本地缓存重启易丢失，不利于安全事件溯源与等保留存。".to_string(),
            remediation: "配置远端 Syslog 服务器（如 `info-center loghost <IP>` / `logging host <IP>`）。".to_string(),
            line_no: None,
            snippet: None,
        });
    }

    // Evaluate declarative custom rules (from `--rules-file` or enabled `rules` plugins)
    for rule in extra_rules {
        if rule.id.trim().is_empty() || rule.pattern.trim().is_empty() {
            continue;
        }
        if let Some(v) = rule.vendor.as_deref().map(str::trim).filter(|s| !s.is_empty() && !s.eq_ignore_ascii_case("all")) {
            if !vendor.eq_ignore_ascii_case(v) && !vendor.starts_with(&v.to_ascii_lowercase()) {
                continue;
            }
        }
        let Ok(re) = RegexBuilder::new(&rule.pattern).case_insensitive(true).build() else {
            continue;
        };
        let sev = match rule.severity.trim().to_ascii_lowercase().as_str() {
            "critical" => "critical",
            "high" => "high",
            "low" => "low",
            _ => "medium",
        };
        let detail = if rule.description.trim().is_empty() {
            rule.title.clone()
        } else {
            rule.description.clone()
        };
        let fix = if rule.fix.trim().is_empty() {
            "请按组织合规基线核查并整改对应配置项。".to_string()
        } else {
            rule.fix.clone()
        };
        if rule.must_contain {
            if find_first_active_match(&lines, &re).is_none() {
                findings.push(LintFinding {
                    id: rule.id.clone(),
                    severity: sev.to_string(),
                    title: rule.title.clone(),
                    detail,
                    remediation: fix,
                    line_no: None,
                    snippet: None,
                });
            }
        } else if let Some((ln, snip)) = find_first_active_match(&lines, &re) {
            findings.push(LintFinding {
                id: rule.id.clone(),
                severity: sev.to_string(),
                title: rule.title.clone(),
                detail,
                remediation: fix,
                line_no: Some(ln),
                snippet: Some(redact_snippet(&snip)),
            });
        }
    }

    let mut penalty: u32 = 0;
    let (mut critical, mut high, mut medium, mut low) = (0, 0, 0, 0);
    for f in &findings {
        match f.severity.as_str() {
            "critical" => {
                critical += 1;
                penalty += 25;
            }
            "high" => {
                high += 1;
                penalty += 15;
            }
            "medium" => {
                medium += 1;
                penalty += 8;
            }
            _ => {
                low += 1;
                penalty += 3;
            }
        }
    }
    let score = 100u32.saturating_sub(penalty) as u8;

    ConfigLintReport {
        vendor,
        total_lines: lines.len(),
        score,
        critical,
        high,
        medium,
        low,
        findings,
    }
}

/// Reads a config file from disk (auto-detecting UTF-8 / GB18030 / UTF-16) and runs baseline lint.
pub fn analyze_config_file(path: &str, vendor_hint: Option<&str>) -> Result<ConfigLintReport, String> {
    analyze_config_file_with_rules(path, vendor_hint, &[])
}

pub fn analyze_config_file_with_rules(
    path: &str,
    vendor_hint: Option<&str>,
    extra_rules: &[CustomLintRule],
) -> Result<ConfigLintReport, String> {
    let raw = std::fs::read(path.trim()).map_err(|e| format!("读取配置文件失败 `{}`: {e}", path))?;
    let sample_len = raw.len().min(64 * 1024);
    let (cs, _) = crate::log_reader::detect_bytes_charset(&raw[..sample_len]);
    let enc = match cs.as_str() {
        "utf-16le" => encoding_rs::UTF_16LE,
        "utf-16be" => encoding_rs::UTF_16BE,
        "gb18030" => encoding_rs::GB18030,
        "iso-8859-1" => encoding_rs::WINDOWS_1252,
        _ => encoding_rs::UTF_8,
    };
    let (decoded, _, _) = enc.decode(&raw);
    Ok(analyze_config_text_with_rules(
        decoded.trim_start_matches('\u{FEFF}'),
        vendor_hint,
        extra_rules,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn flags_insecure_huawei_config_and_scores_hardened_config_high() {
        let bad = "\
sysname SW-BAD
telnet server enable
snmp-agent community read public
local-user admin password simple Admin123
user-interface vty 0 4
 protocol inbound all
 idle-timeout 0 0
acl number 3000
 rule 5 permit ip source any destination any
";
        let rep = analyze_config_text(bad, None);
        assert_eq!(rep.vendor, "huawei");
        assert!(rep.critical >= 2);
        assert!(rep.high >= 2);
        assert!(rep.score < 30);
        // Secret must be redacted in snippet
        assert!(rep
            .findings
            .iter()
            .all(|f| !f.snippet.as_deref().unwrap_or("").contains("Admin123")));

        let good = "\
sysname SW-HARDENED
undo telnet server enable
undo http server enable
ntp-service unicast-server 10.0.0.10
info-center loghost 10.0.0.20
user-interface vty 0 4
 acl 2000 inbound
 protocol inbound ssh
 idle-timeout 15 0
";
        let rep_good = analyze_config_text(good, None);
        assert_eq!(rep_good.score, 100);
        assert!(rep_good.findings.is_empty());
    }

    #[test]
    fn evaluates_declarative_plugin_rules_including_must_contain() {
        let rules_json = r#"{
          "lintRules": [
            {
              "id": "CORP-001",
              "severity": "high",
              "title": "禁止使用默认 test 账号",
              "description": "发现未清理的测试账号",
              "fix": "删除 local-user test",
              "pattern": "^\\s*local-user\\s+test\\b",
              "mustContain": false
            },
            {
              "id": "CORP-002",
              "severity": "medium",
              "title": "必须开启 DHCP Snooping",
              "description": "接入交换机需启用 dhcp snooping enable",
              "fix": "全局执行 dhcp snooping enable",
              "pattern": "^\\s*dhcp\\s+snooping\\s+enable\\b",
              "mustContain": true
            }
          ]
        }"#;
        let rules = parse_custom_rules_json(rules_json).expect("parse custom rules");
        assert_eq!(rules.len(), 2);

        let cfg = "\
sysname SW-ACCESS-01
local-user test password simple Test1234
undo telnet server enable
undo http server enable
ntp-service unicast-server 10.0.0.10
info-center loghost 10.0.0.20
user-interface vty 0 4
 acl 2000 inbound
 protocol inbound ssh
 idle-timeout 15 0
";
        let rep = analyze_config_text_with_rules(cfg, None, &rules);
        assert!(rep.findings.iter().any(|f| f.id == "CORP-001" && f.line_no == Some(2)));
        assert!(rep.findings.iter().any(|f| f.id == "CORP-002" && f.line_no.is_none()));
        assert!(rep.findings.iter().all(|f| !f.snippet.as_deref().unwrap_or("").contains("Test1234")));
    }
}

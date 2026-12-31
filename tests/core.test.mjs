import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import net from 'node:net';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, it } from 'node:test';

import {
  createAgentServer,
  isValidTargetHost,
  parsePingOutput,
} from '../agent/netpulse-agent.mjs';
import {
  aesDecrypt,
  aesEncrypt,
  base64ToUtf8,
  decodeJwt,
  digestHex,
  domainToAscii,
  domainToUnicode,
  escapeUnicode,
  formatBigIntRadix,
  hmacHex,
  md5Hex,
  parseBigIntRadix,
  unescapeUnicode,
  utf8ToBase64,
} from '../src/utils/crypto.ts';
import { computeRttStats, isValidHost, maskSensitive, parseHostPort } from '../src/utils/format.ts';
import {
  buildNppkgZipBytes,
  comparePluginSemver,
  computeDisabledToolsForPreset,
  ENTERPRISE_BASELINE_RULES_JSON,
  injectPluginSdkIntoHtml,
  inspectPluginPermissions,
  parsePluginRulesBundle,
  resolveEffectivePermissions,
} from '../src/utils/pluginSdk.ts';
import {
  mergeAndroidSystemInfo,
  mergeAndroidWifiAnalysis,
  parseAndroidNetworkInfoJson,
  rssiToSignalPct,
  wifiFreqToBandAndChannel,
} from '../src/utils/mobileBridge.ts';
import { localizeModule, localizeTool, MODULE_EN_MAP, TOOL_EN_MAP, tr } from '../src/utils/i18n.ts';
import {
  buildHybridCompletions,
  clampSplitRatio,
  extractTerminalSignals,
  reconcilePaneSlots,
  sanitizeWorkspaceSlot,
  swapPaneInDirection,
} from '../src/utils/terminalWorkspace.ts';
import {
  buildAcceleratedDownloadUrl,
  compareVersionTags,
  normalizeVersionTag,
  parseLatestReleasePayload,
  parseSignedManifestEnvelope,
  WEB_ACCELERATOR_MIRRORS,
} from '../src/utils/releaseVersion.ts';
import { filterSubTabItems, shouldShowSubTabPicker } from '../src/utils/subTabRail.ts';
import {
  extractRawPublicKeyHex,
  PRODUCTION_PUBLIC_KEY_HEX,
  signManifestPayload,
  verifyManifestEnvelope,
} from '../scripts/sign-release-manifest.mjs';
import {
  analyzePasteText,
  cleanCopiedSelection,
  consumeLintHandoff,
  consumeTerminalScriptHandoff,
  DEFAULT_HIGHLIGHT_RULES,
  defaultBackspaceAsBsForProtocol,
  formatForDirectPaste,
  formatQuickCommandForEditor,
  isDangerousCommand,
  parseQuickButtonSteps,
  stripAnsi,
  TerminalHighlighter,
  TerminalLineTimestamper,
  translateTerminalInputChunk,
  writeLintHandoff,
  writeTerminalScriptHandoff,
} from '../src/utils/terminalHelpers.ts';
import {
  consumeVaultTerminalConnect,
  stageVaultTerminalConnect,
} from '../src/utils/vaultMemoryHandoff.ts';
import {
  analyzeMtrHealth,
  formatMtrMarkdownReport,
  formatMtrTsv,
} from '../src/utils/mtrAnalysis.ts';
import {
  colorrefToRgb,
  CRT_NETWORK_HIGHLIGHT_RULES,
  parseSecureCrtIni,
  suggestTerminalCommands,
  TERMINAL_THEMES,
} from '../src/utils/terminalThemes.ts';
import {
  batchProcessIpv4,
  calcIpv4Subnet,
  calcIpv6Subnet,
  detectRouteOverlaps,
  ipv4ToString,
  macToEui64,
  parseIpv4,
  splitVlsm,
  subtractIpv4Cidrs,
  summarizeIpv4Cidrs,
} from '../src/utils/subnet.ts';
import {
  calcOpticalBudget,
  dbmToMw,
  diffConfigs,
  formatConfig,
  formatUnifiedDiff,
  mwToDbm,
  OPTICAL_MODULES,
  parseConfig,
  parseCron,
} from '../src/utils/neteng.ts';
import { applyCliPlaceholders, CLI_VENDORS, VENDOR_CLI_ENTRIES } from '../src/data/vendorCli.ts';
import {
  buildVisibleDiffItems,
  computeConfigDiff,
  formatHtmlReport,
  generatePatchAndRollback,
} from '../src/utils/configDiff.ts';
import { CLIENT_VERSION, TOOL_MODULES, WEB_TOOLS, WEB_VERSION } from '../src/data/tools.ts';
import { analyzeConfig, formatLintHtml, formatLintMarkdown, SAMPLE_CISCO_CONFIG, SAMPLE_HUAWEI_CONFIG } from '../src/utils/configLint.ts';
import { RECIPE_PRESETS, runRecipe } from '../src/utils/codecRecipe.ts';
import {
  analyzeSharkColasoft,
  analyzeStreamTimeline,
  formatSharkDiagnosisHtml,
  formatSharkDiagnosisMarkdown,
  matchesSharkFilter,
  summarizeSharkPackets,
} from '../src/utils/sharkFilter.ts';
import { parseMultiPingTargets, resolvePingCue } from '../src/utils/audioCue.ts';
import {
  auditControlBytes,
  extractConfigBlocks,
  generateSequenceConfig,
  inspectHexSelection,
  runTextCleanPipeline,
  tokenizeNetworkConfigLine,
  wildcardMatchLine,
} from '../src/utils/logWorkbench.ts';
import {
  buildColasoftDemoCapture,
  buildPacketFrame,
  buildPcapFileBytes,
  DEFAULT_PACKET_CONFIG,
  parseRawHexToPacketConfig,
  rfc1071Checksum,
} from '../src/utils/packetBuilder.ts';
import {
  buildOsIpSwitchCommands,
  BUILTIN_IP_PROFILES,
  validateNicIpProfile,
} from '../src/utils/ipProfiles.ts';
import {
  applyWorkspaceBackup,
  buildWorkspaceBackup,
  scrubSensitiveFields,
} from '../src/utils/workspaceBackup.ts';
import {
  buildDemoEnterpriseTopology,
  buildTopologyGraph,
  classifyNeighborDevice,
  exportTopologyDrawioXml,
  exportTopologyMermaid,
  exportTopologySvg,
  parseNeighborText,
} from '../src/utils/topologyEngine.ts';

describe('subnet math', () => {
  it('computes IPv4 CIDR, RFC 3021 /31, and /32', () => {
    const s = calcIpv4Subnet('192.168.1.10/24');
    assert.ok(s);
    assert.equal(s.network, '192.168.1.0');
    assert.equal(s.broadcast, '192.168.1.255');
    assert.equal(s.mask, '255.255.255.0');
    assert.equal(s.wildcard, '0.0.0.255');
    assert.equal(s.usable, 254);

    const dotted = calcIpv4Subnet('10.0.5.1/255.255.240.0');
    assert.equal(dotted?.prefix, 20);
    assert.equal(dotted?.network, '10.0.0.0');

    const p31 = calcIpv4Subnet('10.0.0.0/31');
    assert.equal(p31?.usable, 2);
    assert.equal(p31?.firstUsable, '10.0.0.0');
    assert.equal(p31?.lastUsable, '10.0.0.1');

    const p32 = calcIpv4Subnet('203.0.113.5/32');
    assert.equal(p32?.usable, 1);
  });

  it('splits VLSM and summarizes CIDRs', () => {
    const vlsm = splitVlsm('10.0.0.0/24', [
      { label: 'A', hosts: 100 },
      { label: 'B', hosts: 50 },
      { label: 'C', hosts: 10 },
    ]);
    assert.ok(vlsm.rows);
    assert.deepEqual(vlsm.rows.map((r) => r.cidr), ['10.0.0.0/25', '10.0.0.128/26', '10.0.0.192/28']);

    const agg = summarizeIpv4Cidrs(['10.0.0.0/24', '10.0.1.0/24', '10.0.2.0/24', '10.0.3.0/24', '10.0.8.0/24']);
    assert.deepEqual(agg.cidrs, ['10.0.0.0/22', '10.0.8.0/24']);
  });

  it('handles IPv6 compression, expansion, and EUI-64', () => {
    const v6 = calcIpv6Subnet('2001:0db8:0000:0000:0000:0000:0000:0001/64');
    assert.ok(v6);
    assert.equal(v6.compressed, '2001:db8::1');
    assert.equal(v6.expanded, '2001:0db8:0000:0000:0000:0000:0000:0001');
    assert.equal(v6.network, '2001:db8::');

    assert.equal(macToEui64('00:0C:29:11:22:33', 'fe80::'), 'fe80::20c:29ff:fe11:2233');
    assert.equal(ipv4ToString(parseIpv4('223.5.5.5')), '223.5.5.5');
  });
});

describe('crypto & codec helpers', () => {
  it('computes RFC 1321 MD5, SHA-256, HMAC, and AES-GCM round-trip', async () => {
    assert.equal(md5Hex(''), 'd41d8cd98f00b204e9800998ecf8427e');
    assert.equal(md5Hex('abc'), '900150983cd24fb0d6963f7d28e17f72');
    assert.equal(await digestHex('SHA-256', 'abc'), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    const sig = await hmacHex('SHA-256', 'secret', 'msg');
    assert.equal(sig.length, 64);

    const enc = await aesEncrypt('你好 NetPulse', 'pass123!', 'AES-256-GCM');
    const dec = await aesDecrypt(enc.cipherB64, 'pass123!', 'AES-256-GCM', enc.ivHex, enc.saltHex);
    assert.equal(dec, '你好 NetPulse');
    await assert.rejects(() => aesDecrypt(enc.cipherB64, 'wrong', 'AES-256-GCM', enc.ivHex, enc.saltHex));
  });

  it('handles UTF-8 Base64, radix 2-62, Unicode, Punycode, and JWT', () => {
    assert.equal(base64ToUtf8(utf8ToBase64('网络工具', true)), '网络工具');
    const big = parseBigIntRadix('123456789012345678901234567890', 10);
    assert.equal(parseBigIntRadix(formatBigIntRadix(big, 62), 62), big);
    assert.equal(unescapeUnicode(escapeUnicode('中文ABC')), '中文ABC');
    assert.equal(domainToAscii('中文.example.com'), 'xn--fiq228c.example.com');
    assert.equal(domainToUnicode('xn--fiq228c.example.com'), '中文.example.com');

    const token = `${utf8ToBase64('{"alg":"HS256"}', true)}.${utf8ToBase64('{"sub":"u1"}', true)}.sig`;
    const decoded = decodeJwt(token);
    assert.equal(decoded.header.alg, 'HS256');
    assert.equal(decoded.payload.sub, 'u1');
  });
});

describe('format & stats helpers', () => {
  it('parses host/port, validates hosts, masks IPs, and computes RTT stats', () => {
    assert.deepEqual(parseHostPort('https://example.com:8443/path'), {
      host: 'example.com',
      port: 8443,
      protocol: 'https',
      path: '/path',
    });
    assert.equal(parseHostPort('[2001:db8::1]:443').host, '2001:db8::1');
    assert.equal(parseHostPort('[2001:db8::1]:443').port, 443);
    assert.equal(isValidHost('-c'), false);
    assert.equal(isValidHost('example.com;id'), false);
    assert.equal(isValidHost('223.5.5.5'), true);
    assert.equal(maskSensitive('203.0.113.42', true), '203.*.*.42');

    const st = computeRttStats([
      { ok: true, rttMs: 10 },
      { ok: false, rttMs: null },
      { ok: true, rttMs: 20 },
      { ok: true, rttMs: 30 },
    ]);
    assert.equal(st.sent, 4);
    assert.equal(st.ok, 3);
    assert.equal(st.lossPct, 25);
    assert.equal(st.avg, 20);
    assert.equal(st.best, 10);
    assert.equal(st.worst, 30);
    assert.ok(st.stdev && Math.abs(st.stdev - Math.sqrt(200 / 3)) < 1e-6);
  });
});

describe('local companion agent', () => {
  it('validates target hosts and parses ping outputs across locales', () => {
    assert.equal(isValidTargetHost('223.5.5.5'), true);
    assert.equal(isValidTargetHost('2001:db8::1'), true);
    assert.equal(isValidTargetHost('example.com'), true);
    assert.equal(isValidTargetHost('-n'), false);
    assert.equal(isValidTargetHost('1.1.1.1 && whoami'), false);

    assert.deepEqual(
      parsePingOutput('64 bytes from 223.5.5.5: icmp_seq=0 ttl=118 time=12.4 ms', null),
      { ip: '223.5.5.5', rttMs: 12.4, ttl: 118 },
    );
    assert.deepEqual(
      parsePingOutput('来自 223.5.5.5 的回复: 字节=32 时间=9ms TTL=118', null),
      { ip: '223.5.5.5', rttMs: 9, ttl: 118 },
    );
    assert.deepEqual(
      parsePingOutput('来自 10.0.0.1 的回复: 字节=32 时间<1\uFFFD\uFFFD TTL=64', null),
      { ip: '10.0.0.1', rttMs: 1, ttl: 64 },
    );
  });

  it('enforces Bearer token auth, rejects unsafe args, and runs real loopback tcping', async () => {
    const token = 'test-secret-token-123456';
    const agent = createAgentServer({ token });
    await new Promise((r) => agent.listen(0, '127.0.0.1', r));
    const { port: agentPort } = agent.address();
    const base = `http://127.0.0.1:${agentPort}`;

    const target = net.createServer();
    await new Promise((r) => target.listen(0, '127.0.0.1', r));
    const { port: openPort } = target.address();

    try {
      const unauth = await fetch(`${base}/api/health`);
      assert.equal(unauth.status, 401);

      const health = await fetch(`${base}/api/health`, { headers: { Authorization: `Bearer ${token}` } });
      assert.equal(health.status, 200);
      const hj = await health.json();
      assert.equal(hj.ok, true);
      assert.deepEqual(hj.capabilities, ['ping', 'tcping']);

      const badHost = await fetch(`${base}/api/ping`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ host: '-c 1 127.0.0.1' }),
      });
      assert.equal(badHost.status, 400);

      const tcpOpen = await fetch(`${base}/api/tcping`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ host: '127.0.0.1', port: openPort, timeoutMs: 1000 }),
      });
      assert.equal(tcpOpen.status, 200);
      const tj = await tcpOpen.json();
      assert.equal(tj.ok, true);
      assert.equal(tj.status, 'open');
      assert.ok(typeof tj.rttMs === 'number' && tj.rttMs >= 0.1);

      const badPort = await fetch(`${base}/api/tcping`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ host: '127.0.0.1', port: 99999 }),
      });
      assert.equal(badPort.status, 400);
    } finally {
      await new Promise((r) => target.close(r));
      await new Promise((r) => agent.close(r));
    }
  });
});

describe('neteng offline helpers (v1.1.0)', () => {
  it('computes LCS config diff with ignoreBlank/ignoreComments and unified format', () => {
    const a = 'hostname SW1\n! old\n\ninterface Gi0/1\n description a\n';
    const b = 'hostname SW1\n! new\ninterface Gi0/1\n description b\n switchport mode trunk\n';
    const res = diffConfigs(a, b, { ignoreBlank: true, ignoreComments: true });
    assert.equal(res.removed, 1);
    assert.equal(res.added, 2);
    assert.equal(res.unchanged, 2);
    const uni = formatUnifiedDiff(res.lines);
    assert.ok(uni.includes('- description a'));
    assert.ok(uni.includes('+ description b'));
    assert.ok(uni.includes('+ switchport mode trunk'));
  });

  it('parses Cron expressions and converts JSON/YAML/TOML', () => {
    const base = new Date(2026, 11, 18, 10, 0, 0);
    const daily = parseCron('@daily', 3, base);
    assert.equal(daily.error, null);
    assert.equal(daily.nextRuns.length, 3);
    assert.equal(daily.nextRuns[0].getHours(), 0);
    assert.equal(daily.nextRuns[0].getDate(), 19);

    const step = parseCron('*/15 9-17 * * MON-FRI', 2, base);
    assert.equal(step.error, null);
    assert.equal(step.nextRuns[0].getMinutes(), 15);

    assert.ok(parseCron('99 * * * *').error);

    const data = parseConfig('{"name":"netpulse","port":5209,"enabled":true,"server":{"host":"0.0.0.0"}}', 'json');
    const yaml = formatConfig(data, 'yaml');
    const fromYaml = parseConfig(yaml, 'yaml');
    assert.equal(fromYaml.port, 5209);
    const toml = formatConfig(fromYaml, 'toml');
    assert.ok(toml.includes('[server]'));
    const fromToml = parseConfig(toml, 'toml');
    assert.equal(fromToml.server.host, '0.0.0.0');
  });

  it('computes optical dBm/mW, budgets, and exposes 19 web tools / 30 CLI entries', () => {
    assert.ok(Math.abs(dbmToMw(0) - 1) < 1e-6);
    assert.ok(Math.abs(mwToDbm(10) - 10) < 1e-6);
    assert.equal(
      calcOpticalBudget({ txDbm: -2, rxSensitivityDbm: -14.4, rxOverloadDbm: 0.5, distanceKm: 5, attenuationDbPerKm: 0.35 }).status,
      'ok',
    );
    assert.equal(
      calcOpticalBudget({ txDbm: -5, rxSensitivityDbm: -14, rxOverloadDbm: 0.5, distanceKm: 18, attenuationDbPerKm: 0.35 }).status,
      'warn',
    );
    assert.equal(
      calcOpticalBudget({ txDbm: -5, rxSensitivityDbm: -14, rxOverloadDbm: 0.5, distanceKm: 40, attenuationDbPerKm: 0.35 }).status,
      'fail',
    );
    assert.equal(
      calcOpticalBudget({ txDbm: 3, rxSensitivityDbm: -24, rxOverloadDbm: -1, distanceKm: 0.1, attenuationDbPerKm: 0.25 }).status,
      'overload',
    );
    assert.equal(OPTICAL_MODULES.length, 12);
    assert.equal(CLI_VENDORS.length, 10);
    assert.equal(VENDOR_CLI_ENTRIES.length, 156);
    assert.equal(
      applyCliPlaceholders('int <IF>.<VLAN> <IP>', { '<IF>': 'Gi0/0/1', '<VLAN>': '100', '<IP>': '' }),
      'int Gi0/0/1.100 <IP>',
    );
    const diff = computeConfigDiff(
      '# Last updated 1\ninterface Gi0/0/1\n mtu 1500\n#\n',
      '# Last updated 2\ninterface Gi0/0/1\n mtu 9000\n description <script>x</script>\n#\n',
      { ignoreDynamicHeaders: true },
    );
    assert.equal(diff.modified, 1);
    assert.equal(diff.added, 1);
    const vis = buildVisibleDiffItems(diff.rows, { onlyChanges: true, foldContext: false });
    assert.equal(vis[0].type, 'header');
    const drafts = generatePatchAndRollback(diff, 'huawei');
    assert.ok(drafts.rollback.includes('undo description'));
    const html = formatHtmlReport(diff);
    assert.ok(html.includes('&lt;script&gt;'));
    assert.ok(!html.includes('<script>x</script>'));
    assert.equal(TOOL_MODULES.length, 6);
    assert.equal(WEB_TOOLS.length, 48);
    assert.ok(WEB_TOOLS.some((t) => t.id === 'topology' && t.mode === 'hybrid'), 'missing hybrid tool: topology');
    assert.ok(WEB_TOOLS.some((t) => t.id === 'log-workbench' && t.mode === 'hybrid'), 'missing hybrid tool: log-workbench');
    assert.ok(WEB_TOOLS.some((t) => t.id === 'text-editor' && t.mode === 'hybrid'), 'missing hybrid tool: text-editor');
    for (const id of [
      'lan-scan',
      'port-scan',
      'sys-info',
      'tls-cert',
      'http-timing',
      'proxy-test',
      'monitor',
      'socket-debug',
      'pmtud',
      'wol',
      'service-discovery',
      'ip-matrix',
      'syslog',
      'twamp',
      'file-server',
      'snmp',
      'bench',
      'capture',
      'wifi-info',
      'terminal',
    ]) {
      assert.ok(WEB_TOOLS.some((t) => t.id === id && t.mode === 'native'), `missing native tool: ${id}`);
    }
  });
});

describe('config lint & codec recipe (v1.3.0)', () => {
  it('detects config risks, redacts secrets, escapes HTML, and scores clean config 100', () => {
    const hw = analyzeConfig(SAMPLE_HUAWEI_CONFIG);
    const ids = new Set(hw.findings.map((f) => f.ruleId));
    assert.ok(ids.has('SEC-001') && ids.has('SEC-002') && ids.has('SEC-005') && ids.has('NET-003'));
    const md = formatLintMarkdown(hw, true);
    assert.ok(md.includes('<REDACTED>'));
    assert.ok(!md.includes('FAKE_RW_TOKEN_EXAMPLE'));

    const cisco = analyzeConfig(SAMPLE_CISCO_CONFIG + '\n! <script>x</script>\n');
    assert.ok(cisco.findings.some((f) => f.ruleId === 'NET-001'));
    const html = formatLintHtml(cisco, true);
    assert.ok(!html.includes('FAKE_DEMO_PASS_0'));
    assert.ok(!html.includes('<script>'));

    const clean = [
      'sysname DC1-SW01',
      'undo telnet server enable',
      'ntp-service unicast-server 10.0.0.123',
      'info-center loghost 10.0.0.51',
      'interface GigabitEthernet0/0/1',
      ' description TO_CORE',
      'user-interface vty 0 4',
      ' acl 2000 inbound',
      ' idle-timeout 15 0',
      ' protocol inbound ssh',
    ].join('\n');
    const cleanRes = analyzeConfig(clean);
    assert.equal(cleanRes.findings.length, 0);
    assert.equal(cleanRes.score, 100);
  });

  it('catches all Cisco plaintext and Type 7 password variants without false positives on strong hashes (v1.3.1)', () => {
    const baseCleanCisco = [
      'hostname DC1-EDGE-01',
      'service password-encryption',
      'ntp server 10.0.0.123',
      'logging host 10.0.0.51',
      'line vty 0 4',
      ' access-class MGMT_VTY in',
      ' exec-timeout 15 0',
      ' transport input ssh',
    ];
    const weakCases = [
      'enable password FAKE_ENABLE_PASS',
      'username ops privilege 15 password FAKE_PLAIN_USER_PASS',
      'username ops privilege 15 secret FAKE_PLAIN_USER_SECRET',
      'username ops privilege 15 password 7 0822455D0A16',
      'enable secret FAKE_PLAIN_ENABLE_SECRET',
      'username ops password 0 FAKE_TYPE0_PASS',
    ];
    for (const line of weakCases) {
      const r = analyzeConfig([...baseCleanCisco, line].join('\n'), 'cisco');
      assert.ok(r.findings.some((f) => f.ruleId === 'SEC-002'), `expected SEC-002 for: ${line}`);
      assert.ok(r.score <= 80, `expected score <= 80 for: ${line}, got ${r.score}`);
      const md = formatLintMarkdown(r, true);
      assert.ok(md.includes('<REDACTED>'), `expected redacted output for: ${line}`);
      assert.ok(!md.includes('FAKE_') && !md.includes('0822455D0A16'), `secret leaked in output for: ${line}`);
    }

    const safeHashedCisco = [
      ...baseCleanCisco,
      'enable secret 5 $1$mERr$hx5rVt7rPNoS4wqbXKX7m0',
      'username ops privilege 15 secret 9 $9$exampleSalt$exampleHashValue',
      'username ops2 algorithm-type scrypt secret 9 $9$salt2$hash2',
    ].join('\n');
    const safeRes = analyzeConfig(safeHashedCisco, 'cisco');
    assert.equal(safeRes.findings.filter((f) => f.ruleId === 'SEC-002').length, 0);
    assert.equal(safeRes.score, 100);
  });

  it('runs codec recipe presets, gzip round-trip, and reports failing step index', async () => {
    const r = await runRecipe('eyJhIjoxfQ%3D%3D', RECIPE_PRESETS[0].steps);
    assert.equal(r.ok, true);
    assert.ok(r.output.includes('"a": 1'));

    const enc = await runRecipe('你好 NetPulse Web', [{ id: '1', op: 'gzip_enc', enabled: true, params: {} }]);
    assert.equal(enc.ok, true);
    const dec = await runRecipe(enc.output, [{ id: '2', op: 'gzip_dec', enabled: true, params: {} }]);
    assert.equal(dec.ok, true);
    assert.equal(dec.output, '你好 NetPulse Web');

    const ips = await runRecipe('x 10.0.0.1 y 10.0.0.2 z 10.0.0.1', RECIPE_PRESETS[2].steps);
    assert.equal(ips.output, '10.0.0.1\n10.0.0.2');

    const bad = await runRecipe('oops', [
      { id: '1', op: 'case_op', enabled: true, params: { mode: 'trim' } },
      { id: '2', op: 'json_pretty', enabled: true, params: {} },
    ]);
    assert.equal(bad.ok, false);
    assert.equal(bad.failedIndex, 1);
  });

  it('detects domestic firewall vendors and triggers FW-001/FW-002/FW-003 rules', () => {
    const usgCfg = [
      'sysname FW-EDGE-01',
      'firewall zone untrust',
      ' add interface GigabitEthernet1/0/1',
      'interface GigabitEthernet1/0/1',
      ' description WAN',
      ' service-manage http permit',
      'security-policy',
      ' rule name ALLOW_ALL_TEMP',
      '  source-zone any',
      '  destination-zone any',
      '  action permit',
      ' rule name DISABLED_ANY',
      '  disable',
      '  source-zone any',
      '  action permit',
      'ntp-service unicast-server 10.0.0.123',
      'info-center loghost 10.0.0.51',
    ].join('\n');
    const res = analyzeConfig(usgCfg);
    assert.equal(res.detectedVendor, 'huawei_usg');
    const ids = new Set(res.findings.map((f) => f.ruleId));
    assert.ok(ids.has('FW-001') && ids.has('FW-002') && ids.has('FW-003'));
    assert.equal(res.findings.filter((f) => f.ruleId === 'FW-001').length, 1);
  });
});

describe('global UI button consistency guard', () => {
  it('defines all btn-* / field-label classes in global.css and never mixes default .btn with .btn-sm in the same row', () => {
    const srcDir = path.resolve(import.meta.dirname, '../src');
    const css = fs.readFileSync(path.join(srcDir, 'styles/global.css'), 'utf8');
    const tsxFiles = [];
    const walk = (dir) => {
      for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
        const full = path.join(dir, ent.name);
        if (ent.isDirectory()) walk(full);
        else if (ent.name.endsWith('.tsx')) tsxFiles.push(full);
      }
    };
    walk(srcDir);

    const missingClasses = new Set();
    const mixedRows = [];

    for (const file of tsxFiles) {
      const rel = path.relative(srcDir, file);
      const txt = fs.readFileSync(file, 'utf8');
      for (const m of txt.matchAll(/\b(btn-[a-z0-9-]+|field-label)\b/g)) {
        const cls = m[1];
        if (!new RegExp(`\\.${cls}\\b`).test(css)) {
          missingClasses.add(`${cls} (${rel})`);
        }
      }
      const lines = txt.split('\n');
      for (let i = 0; i < lines.length; i++) {
        if (!lines[i].includes('className="row')) continue;
        let depth = 0;
        const seg = [];
        for (let j = i; j < Math.min(lines.length, i + 35); j++) {
          const l = lines[j];
          depth += (l.match(/<div\b/g)?.length ?? 0) - (l.match(/<\/div>/g)?.length ?? 0);
          seg.push(l);
          if (depth <= 0) break;
        }
        const block = seg.join('\n');
        if (block.includes('className="card') || block.includes('<table')) continue;
        const sizes = new Set();
        for (const m of block.matchAll(/className=(?:"([^"]*)"|\{`([^`]*)`\})/g)) {
          const cls = m[1] ?? m[2] ?? '';
          const toks = cls.split(/[\s$?{}':]+/);
          if (toks.includes('btn')) {
            sizes.add(cls.includes('btn-sm') ? 'sm' : 'md');
          }
        }
        if (sizes.size > 1) {
          mixedRows.push(`${rel}:${i + 1}`);
        }
      }
    }

    assert.deepEqual([...missingClasses], [], 'undefined button/label CSS classes found');
    assert.deepEqual(mixedRows, [], 'mixed default .btn and .btn-sm buttons found in same row');
  });
});

describe('terminal safety, quick buttons, highlighter & timestamper (v3.0.0-alpha.12)', () => {
  it('analyzes multiline paste, strips trailing newline, and formats protocol EOL cleanly', () => {
    const plan = analyzePasteText('sys\r\ninterface Gi0/0/1\r\n dis this\r\n');
    assert.equal(plan.isMultiLine, true);
    assert.equal(plan.hadTrailingNewline, true);
    assert.equal(plan.lineCount, 3);
    assert.equal(formatForDirectPaste(plan, '\r', true), 'sys\rinterface Gi0/0/1\r dis this');
    assert.equal(formatForDirectPaste(plan, '\r', false), 'sys\rinterface Gi0/0/1\r dis this\r');
    assert.equal(cleanCopiedSelection('line1   \r\nline2\t\n\n'), 'line1\nline2');
  });

  it('flags dangerous switch/Linux commands and parses quick button pause templates', () => {
    assert.equal(isDangerousCommand('save\\r\\py\\r'), true);
    assert.equal(isDangerousCommand('reload\\r'), true);
    assert.equal(isDangerousCommand('undo interface Vlanif10\\r'), true);
    assert.equal(isDangerousCommand('display current-configuration\\r'), false);
    assert.equal(formatQuickCommandForEditor('display current-configuration\\r'), 'display current-configuration');
    const steps = parseQuickButtonSteps('save\\r\\py\\r', '\r');
    assert.deepEqual(steps, [
      { type: 'text', text: 'save\r' },
      { type: 'pause', ms: 1000 },
      { type: 'text', text: 'y\r' },
    ]);
  });

  it('highlights NetOps keywords without corrupting ANSI sequences and prefixes line timestamps', () => {
    const hl = new TerminalHighlighter();
    hl.setRules(DEFAULT_HIGHLIGHT_RULES);
    const colored = hl.apply('GigabitEthernet0/0/1 is UP 10.0.0.1\r\n', true);
    assert.ok(colored.includes('\x1b[36mGigabitEthernet0/0/1\x1b[0m'));
    assert.ok(colored.includes('\x1b[1;32mUP\x1b[0m'));
    assert.ok(colored.includes('\x1b[1;35m10.0.0.1\x1b[0m'));
    assert.equal(stripAnsi(colored), 'GigabitEthernet0/0/1 is UP 10.0.0.1\r\n');

    // Alt-screen TUI bypass
    const alt = hl.apply('\x1b[?1049hUP\x1b[?1049l', true);
    assert.equal(alt, '\x1b[?1049hUP\x1b[?1049l');

    const ts = new TerminalLineTimestamper();
    const stamped = ts.apply('hello\nworld\n', true, false, new Date(2026, 11, 24, 9, 5, 3));
    assert.ok(stamped.includes('[09:05:03]'));
    assert.equal(stripAnsi(stamped), '[09:05:03] hello\n[09:05:03] world\n');
  });

  it('parses SecureCRT colorful-network.ini COLORREF, applies CRT/OMZ highlights & prompt views, and suggests vendor CLIs', () => {
    // 1. Windows COLORREF (00BBGGRR) decoding
    assert.deepEqual(colorrefToRgb('000000ff'), { r: 255, g: 0, b: 0, hex: '#ff0000' });
    assert.deepEqual(colorrefToRgb('00ff8000'), { r: 0, g: 128, b: 255, hex: '#0080ff' });
    assert.deepEqual(colorrefToRgb('000080ff'), { r: 255, g: 128, b: 0, hex: '#ff8000' });

    // 2. Parse actual SecureCRT Keyword List V2 format (including tricky zero-length line 4)
    const sampleIni = [
      'D:"Match Case"=00000000',
      'Z:"Keyword List V2"=00000004',
      ' "(no(t)?(connect)?)|((shut)?(down)?)",000000ff,00000001',
      ' "green|up|forward|full|active",0000ff00,00000001',
      ' "(bgp|(ospf(v3)?)|static)",00ff8000,00000001',
      ' "(([7-9]\\d)|(100))(\\.\\d{0,2})?\\%",000000ff,00000001',
    ].join('\r\n');
    const parsed = parseSecureCrtIni(sampleIni);
    assert.equal(parsed.rules.length, 4);
    assert.equal(parsed.matchCase, false);
    assert.equal(parsed.skippedCount, 0);

    // Ensure whole-word boundary prevents coloring "setup" as "up"
    const crtHl = new TerminalHighlighter();
    crtHl.setRules(parsed.rules);
    const setupOut = crtHl.apply('setup complete, port is up 88%\r\n', true, false);
    assert.ok(!setupOut.includes('\x1b[1;38;2;56;255;56mup\x1b[0m complete'));
    assert.ok(setupOut.includes('port is \x1b[1;38;2;56;255;56mup\x1b[0m'));
    assert.ok(setupOut.includes('88%\x1b[0m'));

    // 3. Built-in CRT 22-group preset + OMZ prompt view coloring (<User> cyan, [Config] amber)
    const richHl = new TerminalHighlighter();
    richHl.setRules(CRT_NETWORK_HIGHLIGHT_RULES);
    const switchOut = richHl.apply(
      '<SW-CORE-01>dis int brief\r\n[SW-CORE-01-GigabitEthernet1/0/1] shutdown 85% 22%\r\n',
      true,
      true,
    );
    assert.ok(switchOut.includes('\x1b[1;38;2;56;189;248m<SW-CORE-01>\x1b[0m'));
    assert.ok(switchOut.includes('\x1b[1;38;2;251;191;36m[SW-CORE-01-GigabitEthernet1/0/1]\x1b[0m'));
    assert.ok(switchOut.includes('\x1b[1;38;2;248;113;113m85%\x1b[0m'));
    assert.ok(switchOut.includes('\x1b[1;38;2;74;222;128m22%\x1b[0m'));
    // Vanilla mode (both disabled) must pass text 100% untouched
    assert.equal(richHl.apply('<SW-CORE-01> UP 85%', false, false), '<SW-CORE-01> UP 85%');

    // 4. 6 curated themes & OMZ CLI autosuggest (history first, then 156 vendor CLIs)
    assert.equal(TERMINAL_THEMES.length, 6);
    const sugg = suggestTerminalCommands('display ip int', ['display ip interface brief'], []);
    assert.ok(sugg.length >= 1);
    assert.equal(sugg[0].command, 'display ip interface brief');
    assert.equal(sugg[0].source, '历史');
    const vendorSugg = suggestTerminalCommands('show ip bgp', [], []);
    assert.ok(vendorSugg.some((s) => s.command.toLowerCase().startsWith('show ip bgp')));
  });

  it('analyzes MTR rate-limiting vs persistent loss, latency jumps, and formats reports', () => {
    const mkHop = (hop, ip, lossPct, avgMs, extra = {}) => ({
      hop,
      ip,
      alternateIps: [],
      hostname: null,
      geo: '中国 · 上海',
      asn: 'AS4134',
      isp: 'China Telecom',
      backboneTag: null,
      sent: 10,
      recv: Math.round(10 * (1 - lossPct / 100)),
      lossPct,
      lastMs: avgMs,
      avgMs,
      bestMs: avgMs,
      worstMs: avgMs,
      p95Ms: avgMs,
      stdevMs: 1.2,
      recentRtts: [avgMs],
      reached: false,
      ...extra,
    });

    // Case 1: Intermediate hop 2 drops 40% ICMP, but hop 3 & destination have 0% loss -> benign rate limiting!
    const rateLimited = analyzeMtrHealth([
      mkHop(1, '192.168.1.1', 0, 1.0),
      mkHop(2, '202.97.1.1', 40, 8.0),
      mkHop(3, '223.5.5.5', 0, 14.0, { reached: true }),
    ]);
    assert.equal(rateLimited.tone, 'accent');
    assert.equal(rateLimited.culpritHop, null);
    assert.deepEqual(rateLimited.rateLimitedHops, [2]);

    // Case 2: Persistent real loss starting at hop 2 through destination
    const realLoss = analyzeMtrHealth([
      mkHop(1, '192.168.1.1', 0, 1.0),
      mkHop(2, '202.97.1.1', 20, 18.0, { backboneTag: '电信 163' }),
      mkHop(3, '223.5.5.5', 20, 24.0, { reached: true }),
    ]);
    assert.equal(realLoss.tone, 'err');
    assert.equal(realLoss.culpritHop, 2);

    // Case 3: Latency jump >= +60ms at hop 3
    const jump = analyzeMtrHealth([
      mkHop(1, '192.168.1.1', 0, 1.0),
      mkHop(2, '202.97.1.1', 0, 12.0),
      mkHop(3, '1.1.1.1', 0, 165.0, { reached: true }),
    ]);
    assert.equal(jump.tone, 'warn');
    assert.equal(jump.latencyJumpHop, 3);

    // Case 4: Markdown & TSV report with privacy IP masking
    const md = formatMtrMarkdownReport({
      host: '223.5.5.5',
      targetIp: '223.5.5.5',
      engine: 'Win32 IcmpSendEcho',
      round: 10,
      hops: [mkHop(1, '202.97.1.1', 0, 10.5, { alternateIps: ['202.97.1.2'], reached: true })],
      diagnosis: rateLimited,
      privacy: true,
    });
    assert.ok(md.includes('NetPulse MTR 路由诊断报告'));
    assert.ok(!md.includes('202.97.1.1'));
    const tsv = formatMtrTsv([mkHop(1, '202.97.1.1', 0, 10.5)], false);
    assert.ok(tsv.includes('202.97.1.1'));
  });

  it('evaluates Wireshark-style display filters and summarizes Shark captures', () => {
    const pkts = [
      {
        no: 1,
        tsMs: 1000,
        relSec: 0,
        src: '10.0.0.5',
        dst: '140.82.114.6',
        srcPort: 54321,
        dstPort: 443,
        protocol: 'TLSv1.3',
        length: 517,
        info: 'Client Hello SNI=api.github.com',
        expert: null,
        streamKey: 'tcp|10.0.0.5:54321|140.82.114.6:443',
        tlsSni: 'api.github.com',
        dnsQuery: null,
      },
      {
        no: 2,
        tsMs: 1200,
        relSec: 0.2,
        src: '140.82.114.6',
        dst: '10.0.0.5',
        srcPort: 443,
        dstPort: 54321,
        protocol: 'TCP',
        length: 54,
        info: '[TCP RST] 443 -> 54321 [RST, ACK]',
        expert: 'rst',
        streamKey: 'tcp|10.0.0.5:54321|140.82.114.6:443',
        tlsSni: null,
        dnsQuery: null,
      },
      {
        no: 3,
        tsMs: 1300,
        relSec: 0.3,
        src: '08:35:71:2e:49:13',
        dst: '01:80:c2:00:00:0e',
        srcPort: null,
        dstPort: null,
        protocol: 'LLDP',
        length: 128,
        info: 'Switch=CORE-SW01 Port=GE1/0/24',
        expert: null,
        streamKey: null,
        tlsSni: null,
        dnsQuery: null,
      },
    ];

    assert.equal(pkts.filter((p) => matchesSharkFilter(p, 'tls && sni contains github')).length, 1);
    assert.equal(pkts.filter((p) => matchesSharkFilter(p, 'tcp.rst')).length, 1);
    assert.equal(pkts.filter((p) => matchesSharkFilter(p, 'lldp || tcp.rst')).length, 2);
    assert.equal(pkts.filter((p) => matchesSharkFilter(p, 'ip == 10.0.0.5 && !tcp.rst')).length, 1);

    const st = summarizeSharkPackets(pkts);
    assert.equal(st.total, 3);
    assert.equal(st.anomalyCount, 1);
    assert.deepEqual(st.uniqueSnis, ['api.github.com']);
  });

  it('exports and restores workspace config while strictly scrubbing all credentials', () => {
    const store = new Map();
    const mockStorage = {
      getItem: (k) => (store.has(k) ? store.get(k) : null),
      setItem: (k, v) => store.set(k, v),
    };
    mockStorage.setItem('np_v3_pinned_tools', JSON.stringify(['terminal', 'shark']));
    mockStorage.setItem(
      'np_v3_term_profiles_v2',
      JSON.stringify([
        {
          id: 'p1',
          name: 'CORE-SW01',
          host: '10.0.0.1',
          username: 'admin',
          password: 'SUPER_SECRET_PASSWORD',
          privateKeyPem: '-----BEGIN OPENSSH PRIVATE KEY-----',
          snmpCommunity: 'private123',
        },
      ]),
    );
    mockStorage.setItem('np_v3_proxy_url', JSON.stringify('http://alice:topsecret@127.0.0.1:7890'));
    mockStorage.setItem(
      'np_v3_monitor_targets_v1',
      JSON.stringify([{ host: '223.5.5.5', webhookUrl: 'https://oapi.dingtalk.com/robot/send?access_token=abc', apiToken: 'tok-999' }]),
    );

    const backup = buildWorkspaceBackup(
      mockStorage,
      ['overview', 'terminal', 'monitor', 'network'],
      '3.0.0-alpha.17',
    );
    const json = JSON.stringify(backup);
    assert.ok(!json.includes('SUPER_SECRET_PASSWORD'));
    assert.ok(!json.includes('BEGIN OPENSSH PRIVATE KEY'));
    assert.ok(!json.includes('private123'));
    assert.ok(!json.includes('topsecret'));
    assert.ok(!json.includes('access_token=abc'));
    assert.ok(!json.includes('tok-999'));
    assert.ok(json.includes('CORE-SW01'));
    assert.ok(json.includes('http://127.0.0.1:7890'));

    const targetStore = new Map();
    const targetStorage = {
      getItem: (k) => (targetStore.has(k) ? targetStore.get(k) : null),
      setItem: (k, v) => targetStore.set(k, v),
    };
    const res = applyWorkspaceBackup(targetStorage, json, ['overview', 'terminal', 'network']);
    assert.equal(res.restoredKeys, 3);
    assert.deepEqual(JSON.parse(targetStorage.getItem('np_v3_pinned_tools')), ['terminal', 'shark']);
    assert.deepEqual(scrubSensitiveFields({ a: 1, secretKey: 'x' }), { a: 1 });
  });
});

describe('Qianyue / Colasoft / EverEdit / UltraEdit iteration utilities', () => {
  it('detects route overlaps, computes CIDR subtraction, and batch-processes IPv4 ACL templates', () => {
    const ov = detectRouteOverlaps([
      '10.10.0.0/16 # HQ',
      '10.10.1.0/24 # Office',
      '10.10.1.0 255.255.255.0 # Dup',
      '172.16.0.10-172.16.0.40 # Range',
      '172.16.0.32/27 # Overlap',
      '192.168.99.0/24 # Clean',
    ]);
    assert.equal(ov.entries.length, 6);
    assert.equal(ov.invalidLines.length, 0);
    assert.ok(ov.conflicts.some((c) => c.relation === 'contains'));
    assert.ok(ov.conflicts.some((c) => c.relation === 'duplicate'));
    assert.ok(ov.conflicts.some((c) => c.relation === 'overlap'));

    const sub = subtractIpv4Cidrs(['10.0.0.0/22'], ['10.0.0.0/24', '10.0.1.0/25']);
    assert.equal(sub.error, undefined);
    assert.deepEqual(sub.remainingCidrs, ['10.0.1.128/25', '10.0.2.0/23']);
    assert.equal(sub.remainingAddresses, 128 + 512);

    const batch = batchProcessIpv4(
      ['10.0.10.0/24', '10.0.2.0 0.0.0.255', '10.0.10.0/24', '10.0.1.0 255.255.255.0'],
      {
        sort: 'asc',
        dedup: true,
        format: 'template',
        template: 'rule {n} permit ip source {net} {wildcard}',
        startIndex: 5,
        indexStep: 5,
      },
    );
    assert.equal(batch.dedupRemoved, 1);
    assert.deepEqual(batch.outputLines, [
      'rule 5 permit ip source 10.0.1.0 0.0.0.255',
      'rule 10 permit ip source 10.0.2.0 0.0.0.255',
      'rule 15 permit ip source 10.0.10.0 0.0.0.255',
    ]);
  });

  it('resolves Ping audio cues and parses Multi-Ping target lists with ports & comments', () => {
    assert.equal(resolvePingCue('off', true, false), null);
    assert.equal(resolvePingCue('transition', true, true), null);
    assert.equal(resolvePingCue('transition', true, false), 'down');
    assert.equal(resolvePingCue('transition', false, true), 'recover');
    assert.equal(resolvePingCue('all', true, true), 'ok');
    assert.equal(resolvePingCue('all', false, false), 'fail');

    const targets = parseMultiPingTargets(
      '# comment\n223.5.5.5 # AliDNS\n10.0.0.1:22 # SW-SSH\n223.5.5.5\n[2001:db8::1]:443 v6web\nhttps://github.com/cnxin',
    );
    assert.equal(targets.length, 4);
    assert.deepEqual(
      targets.map((t) => [t.host, t.port, t.label]),
      [
        ['223.5.5.5', null, 'AliDNS'],
        ['10.0.0.1', 22, 'SW-SSH'],
        ['2001:db8::1', 443, 'v6web'],
        ['github.com', null, ''],
      ],
    );
  });

  it('produces Colasoft-style Shark diagnosis, matrix, conversations, timeline & Markdown report', () => {
    const pkts = [
      { no: 1, tsMs: 1000, relSec: 0.0, src: '10.0.0.5', dst: '10.0.0.10', srcPort: 50000, dstPort: 443, protocol: 'TCP', length: 66, info: 'SYN', expert: null, streamKey: 'tcp|10.0.0.5:50000<->10.0.0.10:443', tlsSni: null, dnsQuery: null },
      { no: 2, tsMs: 1250, relSec: 0.25, src: '10.0.0.10', dst: '10.0.0.5', srcPort: 443, dstPort: 50000, protocol: 'TCP', length: 66, info: 'SYN, ACK', expert: null, streamKey: 'tcp|10.0.0.5:50000<->10.0.0.10:443', tlsSni: null, dnsQuery: null },
      { no: 3, tsMs: 1300, relSec: 0.3, src: '10.0.0.5', dst: '10.0.0.10', srcPort: 50000, dstPort: 443, protocol: 'TCP', length: 1400, info: 'PSH, ACK [Retransmission]', expert: 'retransmission', streamKey: 'tcp|10.0.0.5:50000<->10.0.0.10:443', tlsSni: null, dnsQuery: null },
      { no: 4, tsMs: 1320, relSec: 0.32, src: '10.0.0.10', dst: '10.0.0.5', srcPort: 443, dstPort: 50000, protocol: 'TCP', length: 60, info: 'ACK Win=0', expert: 'zero_window', streamKey: 'tcp|10.0.0.5:50000<->10.0.0.10:443', tlsSni: null, dnsQuery: null },
      { no: 5, tsMs: 1340, relSec: 0.34, src: '10.0.0.5', dst: '223.5.5.5', srcPort: 51111, dstPort: 53, protocol: 'DNS', length: 92, info: 'NXDOMAIN bad.local', expert: 'dns_error', streamKey: null, tlsSni: null, dnsQuery: 'bad.local' },
    ];
    const report = analyzeSharkColasoft(pkts);
    assert.ok(report.healthScore < 70);
    assert.ok(report.findings.some((f) => f.id === 'retrans'));
    assert.ok(report.findings.some((f) => f.id === 'zero_window'));
    assert.ok(report.findings.some((f) => f.id === 'dns_error'));
    assert.equal(report.conversations[0].endpointA, '10.0.0.10');
    assert.equal(report.conversations[0].endpointB, '10.0.0.5');
    assert.ok(report.matrix.nodes.includes('10.0.0.5'));

    const tl = analyzeStreamTimeline(pkts, 'tcp|10.0.0.5:50000<->10.0.0.10:443');
    assert.equal(tl.packetCount, 4);
    assert.equal(tl.maxGapMs, 250);
    assert.equal(tl.maxGapPacketNo, 2);
    assert.equal(tl.handshakeRttMs, 250);
    assert.equal(tl.endpointA, '10.0.0.5');
    assert.equal(tl.endpointB, '10.0.0.10');

    const md = formatSharkDiagnosisMarkdown(report, 'test.pcapng');
    assert.ok(md.includes('专家故障诊断结论'));
    assert.ok(md.includes('TCP 零窗口'));

    const html = formatSharkDiagnosisHtml(report, 'test.pcapng');
    assert.ok(html.includes('<!doctype html>'));
    assert.ok(html.includes('TCP 零窗口'));

    // ARP conflict, HTTP 5xx, and cleartext Telnet expert rules
    const secPkts = [
      { no: 1, tsMs: 1000, relSec: 0, src: '10.0.0.1', dst: '10.0.0.2', srcPort: null, dstPort: null, protocol: 'ARP', length: 42, info: '10.0.0.1 is at aa:bb:cc:dd:ee:01', expert: null, streamKey: null, tlsSni: null, dnsQuery: null },
      { no: 2, tsMs: 1010, relSec: 0.01, src: '10.0.0.1', dst: '10.0.0.2', srcPort: null, dstPort: null, protocol: 'ARP', length: 42, info: '10.0.0.1 is at aa:bb:cc:dd:ee:99', expert: null, streamKey: null, tlsSni: null, dnsQuery: null },
      { no: 3, tsMs: 1020, relSec: 0.02, src: '10.0.0.9', dst: '10.0.0.2', srcPort: 80, dstPort: 50000, protocol: 'HTTP', length: 120, info: 'HTTP/1.1 502 Bad Gateway', expert: null, streamKey: null, tlsSni: null, dnsQuery: null },
      { no: 4, tsMs: 1030, relSec: 0.03, src: '10.0.0.2', dst: '10.0.0.1', srcPort: 50001, dstPort: 23, protocol: 'TELNET', length: 64, info: 'Telnet Data', expert: null, streamKey: null, tlsSni: null, dnsQuery: null },
    ];
    const secReport = analyzeSharkColasoft(secPkts);
    assert.ok(secReport.findings.some((f) => f.id === 'arp_spoof'));
    assert.ok(secReport.findings.some((f) => f.id === 'http_5xx'));
    assert.ok(secReport.findings.some((f) => f.id === 'cleartext_proto'));
  });

  it('highlights configs, generates sequences, cleans logs, extracts blocks, and previews Hex encodings', () => {
    const tokens = tokenizeNetworkConfigLine('interface GigabitEthernet0/0/1 shutdown 10.0.0.1');
    assert.ok(tokens.some((t) => t.kind === 'section' && t.text === 'interface'));
    assert.ok(tokens.some((t) => t.kind === 'iface' && t.text === 'GigabitEthernet0/0/1'));
    assert.ok(tokens.some((t) => t.kind === 'danger' && t.text === 'shutdown'));
    assert.ok(tokens.some((t) => t.kind === 'ip' && t.text === '10.0.0.1'));

    const seq = generateSequenceConfig({
      mode: 'range',
      start: 1,
      step: 1,
      count: 3,
      padWidth: 2,
      startVlan: 100,
      vlanStep: 1,
      startIp: '10.1.0.1',
      ipStep: 256,
      template: 'port {i0} vlan {vlan} gw {ip}',
    });
    assert.equal(seq.itemCount, 3);
    assert.equal(
      seq.output,
      'port 01 vlan 100 gw 10.1.0.1\nport 02 vlan 101 gw 10.1.1.1\nport 03 vlan 102 gw 10.1.2.1',
    );

    const tbl = generateSequenceConfig({
      mode: 'table',
      tableInput: 'Gi0/0/1\tCORE-A\t100\nGi0/0/2\tCORE-B\t200',
      template: 'int {c1} desc {c2} vlan {c3}',
    });
    assert.equal(tbl.output, 'int Gi0/0/1 desc CORE-A vlan 100\nint Gi0/0/2 desc CORE-B vlan 200');

    const cleaned = runTextCleanPipeline(
      '\x1b[32m10.0.0.10 aa-bb GE1\x1b[0m\n---- More ----\n10.0.0.2 cc-dd GE2\n10.0.0.10 aa-bb GE1\n\n',
      {
        stripAnsi: true,
        stripPaging: true,
        removeEmpty: true,
        dedup: true,
        sortMode: 'ip-asc',
        extractCols: '1,3',
        colOutputFormat: 'csv',
      },
    );
    assert.equal(cleaned.ansiStripped, 2);
    assert.equal(cleaned.removedDedup, 1);
    assert.equal(cleaned.output, '10.0.0.2,GE2\n10.0.0.10,GE1');

    const cfg = 'interface Gi0/0/1\n port default vlan 100\n#\ninterface Gi0/0/2\n port default vlan 200\n#';
    const blocks = extractConfigBlocks(cfg, 'vlan 200');
    assert.equal(blocks.length, 1);
    assert.equal(blocks[0].header, 'interface Gi0/0/2');

    const bytes = new Uint8Array([0xc0, 0xa8, 0x01, 0x01, 0x0d, 0x0a, 0x1b, 0x00]);
    const audit = auditControlBytes(bytes);
    assert.equal(audit.crCount, 1);
    assert.equal(audit.lfCount, 1);
    assert.equal(audit.escCount, 1);
    assert.equal(audit.nulCount, 1);

    const preview = inspectHexSelection(bytes, 0, 6);
    assert.equal(preview.ipv4, '192.168.1.1');
    assert.equal(preview.uint16BE, 0xc0a8);
    assert.equal(preview.mac, 'C0:A8:01:01:0D:0A');

    // UTF-8 vs GBK detection in Hex preview
    const utf8Core = new TextEncoder().encode('# 核心');
    const utf8Prev = inspectHexSelection(utf8Core, 0, utf8Core.length);
    assert.equal(utf8Prev.utf8, '# 核心');
    assert.equal(utf8Prev.utf8Valid, true);
    assert.equal(utf8Prev.detectedEncoding, 'utf-8');

    // Wildcard line matching (* ? ^ $)
    assert.equal(wildcardMatchLine('gi0/0/?*down$', 'interface gi0/0/2 is down'), true);
    assert.equal(wildcardMatchLine('^interface*', 'interface gi0/0/2 is down'), true);
    assert.equal(wildcardMatchLine('^gi0/0/*', 'interface gi0/0/2 is down'), false);

    // Lint handoff helper roundtrip
    const ssMap = new Map();
    const prevSS = globalThis.sessionStorage;
    globalThis.sessionStorage = {
      getItem: (k) => (ssMap.has(k) ? ssMap.get(k) : null),
      setItem: (k, v) => ssMap.set(k, String(v)),
      removeItem: (k) => ssMap.delete(k),
    };
    try {
      writeLintHandoff('sysname SW-CORE\n', 'test.cfg');
      const got = consumeLintHandoff();
      assert.equal(got?.text, 'sysname SW-CORE\n');
      assert.equal(got?.label, 'test.cfg');
      assert.equal(consumeLintHandoff(), null);

      writeTerminalScriptHandoff('interface Gi0/0/1\n undo shutdown', 'batch-script');
      const sc = consumeTerminalScriptHandoff();
      assert.equal(sc?.script, 'interface Gi0/0/1\n undo shutdown');
      assert.equal(consumeTerminalScriptHandoff(), null);
    } finally {
      globalThis.sessionStorage = prevSS;
    }

    // Pure RAM-only vault terminal connect handoff (cleared on first read)
    stageVaultTerminalConnect({
      title: 'SW-01',
      protocol: 'ssh',
      host: '10.0.0.1',
      port: 22,
      username: 'admin',
      secret: 'ram-only-pass',
    });
    const vc = consumeVaultTerminalConnect();
    assert.equal(vc?.secret, 'ram-only-pass');
    assert.equal(consumeVaultTerminalConnect(), null);
  });

  it('constructs valid Ethernet/VLAN/ARP/ICMP/TCP/UDP/DNS frames with RFC 1071 checksums and .pcap export', () => {
    // Classic RFC 1071 IPv4 header checksum self-check: checksum over header containing valid checksum == 0
    const tcpBuilt = buildPacketFrame({
      ...DEFAULT_PACKET_CONFIG,
      kind: 'tcp',
      vlanId: 100,
      dstPort: 443,
      tcpFlags: { syn: true, ack: false, fin: false, rst: false, psh: false, urg: false },
      payloadText: 'hello',
    });
    assert.equal(tcpBuilt.error, undefined);
    assert.ok(tcpBuilt.ipv4ChecksumHex?.startsWith('0x'));
    assert.ok(tcpBuilt.l4ChecksumHex?.startsWith('0x'));
    // Ethernet (14) + 802.1Q (4) = 18; IPv4 header is bytes 18..38
    assert.equal(rfc1071Checksum(tcpBuilt.bytes.subarray(18, 38)), 0);

    const icmpBuilt = buildPacketFrame({
      ...DEFAULT_PACKET_CONFIG,
      kind: 'icmp',
      vlanId: null,
      payloadText: 'ping-test',
    });
    assert.equal(icmpBuilt.error, undefined);
    // ICMP starts at 14 + 20 = 34
    assert.equal(rfc1071Checksum(icmpBuilt.bytes.subarray(34)), 0);

    const arpBuilt = buildPacketFrame({
      ...DEFAULT_PACKET_CONFIG,
      kind: 'arp',
      dstMac: 'FF:FF:FF:FF:FF:FF',
      arpOp: 1,
    });
    assert.equal(arpBuilt.bytes.length, 42);
    assert.equal(arpBuilt.summary.protocol, 'ARP');

    const dnsBuilt = buildPacketFrame({
      ...DEFAULT_PACKET_CONFIG,
      kind: 'dns',
      dnsDomain: 'api.github.com',
      dnsQtype: 1,
    });
    assert.equal(dnsBuilt.summary.protocol, 'DNS');
    assert.equal(dnsBuilt.summary.dnsQuery, 'api.github.com');

    const pcap = buildPcapFileBytes([{ bytes: tcpBuilt.bytes }, { bytes: arpBuilt.bytes }]);
    assert.equal(pcap.length, 24 + 16 + tcpBuilt.bytes.length + 16 + arpBuilt.bytes.length);
    const dv = new DataView(pcap.buffer, pcap.byteOffset, pcap.byteLength);
    assert.equal(dv.getUint32(0, true), 0xa1b2c3d4);

    const demo = buildColasoftDemoCapture();
    assert.equal(demo.packets.length, 13);
    const diag = analyzeSharkColasoft(demo.packets);
    assert.ok(diag.findings.length >= 4);
    assert.ok(diag.healthScore < 60);

    // Reverse-parse captured raw frame hex back into PacketBuilderConfig for clone-and-resend
    const clonedTcp = parseRawHexToPacketConfig(tcpBuilt.rawHex);
    assert.ok(clonedTcp);
    assert.equal(clonedTcp.kind, 'tcp');
    assert.equal(clonedTcp.vlanId, 100);
    assert.equal(clonedTcp.dstPort, 443);
    assert.equal(clonedTcp.tcpFlags.syn, true);
    assert.equal(clonedTcp.payloadText, 'hello');

    const clonedArp = parseRawHexToPacketConfig(arpBuilt.rawHex);
    assert.ok(clonedArp);
    assert.equal(clonedArp.kind, 'arp');
    assert.equal(clonedArp.arpOp, 1);
  });

  it('validates NIC IP profiles strictly and builds safe Windows/macOS/Linux switch commands', () => {
    const hwProfile = BUILTIN_IP_PROFILES.find((p) => p.id === 'huawei-192-0');
    assert.ok(hwProfile);
    assert.equal(validateNicIpProfile('Ethernet', hwProfile), null);
    assert.notEqual(validateNicIpProfile('eth0; rm -rf /', hwProfile), null);
    assert.notEqual(validateNicIpProfile('Ethernet', { ...hwProfile, mask: '255.0.255.0' }), null);

    const cmds = buildOsIpSwitchCommands('Ethernet', hwProfile);
    assert.ok(cmds.windows.includes('netsh interface ip set address name="Ethernet" static 192.168.0.100 255.255.255.0 192.168.0.1'));
    assert.ok(cmds.macos.includes('networksetup -setmanual "Ethernet" 192.168.0.100 255.255.255.0 192.168.0.1'));
    assert.ok(cmds.linux.includes('192.168.0.100/24'));

    const dhcpProfile = BUILTIN_IP_PROFILES.find((p) => p.id === 'dhcp-auto');
    assert.ok(dhcpProfile);
    const dhcpCmds = buildOsIpSwitchCommands('en0', dhcpProfile);
    assert.ok(dhcpCmds.macos.includes('-setdhcp "Wi-Fi"'));
    assert.ok(dhcpCmds.windows.includes('source=dhcp'));
  });

  it('builds valid .nppkg ZIP packages, parses declarative rules bundles, and injects sandbox SDK', () => {
    const bundle = parsePluginRulesBundle(
      'com.netpulse.rules.enterprise-baseline',
      '政企与等保加固规则包',
      ENTERPRISE_BASELINE_RULES_JSON,
    );
    assert.ok(bundle.lintRules.length >= 4);
    assert.ok(bundle.batchPresets.length >= 2);

    const zip = buildNppkgZipBytes([
      { name: 'manifest.json', content: '{"schemaVersion":1,"id":"com.test.demo"}' },
      { name: 'index.html', content: '<html><head></head><body>ok</body></html>' },
    ]);
    // Verify PK\x03\x04 local file header & PK\x05\x06 EOCD signature
    assert.equal(zip[0], 0x50);
    assert.equal(zip[1], 0x4b);
    assert.equal(zip[2], 0x03);
    assert.equal(zip[3], 0x04);
    assert.equal(zip[zip.length - 22], 0x50);
    assert.equal(zip[zip.length - 21], 0x4b);
    assert.equal(zip[zip.length - 20], 0x05);
    assert.equal(zip[zip.length - 19], 0x06);

    const injected = injectPluginSdkIntoHtml(
      '<html><head><title>Test</title></head><body>hi</body></html>',
      'com.test.demo',
      'tok_123',
      { theme: 'dark', vars: { '--bg': '#0b1220', '--accent': '#2563eb' } },
    );
    assert.ok(injected.includes('--bg: #0b1220;'));
    assert.ok(injected.includes('window.netpulse = Object.freeze'));
    assert.ok(injected.includes('sdkVersion: 3'));
    assert.ok(injected.includes('tcping:'));
    assert.ok(injected.includes('tlsInspect:'));
    assert.ok(injected.includes('snmpGet:'));
    assert.ok(injected.includes('snmpWalk:'));
    assert.ok(injected.includes('toTopology:'));
    assert.ok(injected.includes('"tok_123"'));
    assert.equal(comparePluginSemver('1.2.0', '1.1.9'), 1);
    assert.equal(comparePluginSemver('v1.0.0', '1.0.0'), 0);
    assert.equal(comparePluginSemver('1.0.0', '2.0.0'), -1);

    const permReview = inspectPluginPermissions(['net:snmp', 'handoff:topology', 'storage:plugin']);
    assert.equal(permReview.level, 'medium');
    assert.deepEqual(permReview.mediumPerms, ['net:snmp']);
    assert.deepEqual(permReview.lowPerms, ['handoff:topology', 'storage:plugin']);
    assert.deepEqual(
      resolveEffectivePermissions(['net:snmp', 'handoff:topology', 'storage:plugin'], ['net:snmp']),
      ['handoff:topology', 'storage:plugin'],
    );
    const allIds = WEB_TOOLS.map((t) => t.id);
    const trimmed = computeDisabledToolsForPreset('diag-lite', allIds);
    assert.ok(trimmed.length >= 20, 'diag-lite preset should hide non-essential tools');
    assert.ok(!trimmed.includes('dns') && !trimmed.includes('lan-scan'), 'diag-lite preset keeps core diagnostic tools');
    assert.deepEqual(computeDisabledToolsForPreset('all', allIds), []);
  });

  it('parses Android native ConnectivityManager JSON and merges gateway, DNS, proxy & Wi-Fi link info', () => {
    const parsed = parseAndroidNetworkInfoJson(
      JSON.stringify({
        interfaceName: 'wlan0',
        transport: 'wifi',
        defaultGateway: '10.44.199.1',
        primaryIpv4: '10.44.199.244',
        primaryPrefix: 24,
        dnsServers: ['223.5.5.5', '119.29.29.29'],
        httpProxy: 'http://127.0.0.1:7890',
        wifiSsid: 'Office-5G',
        wifiRssi: -58,
        wifiLinkSpeedMbps: 866,
        wifiFreqMhz: 5745,
      }),
    );
    assert.ok(parsed);
    assert.equal(parsed.defaultGateway, '10.44.199.1');
    assert.deepEqual(wifiFreqToBandAndChannel(5745), { band: '5 GHz', channel: 149 });
    assert.equal(rssiToSignalPct(-58), 84);

    const mergedSys = mergeAndroidSystemInfo(
      {
        os: 'android',
        arch: 'aarch64',
        hostname: 'localhost',
        primaryIpv4: '10.44.199.244',
        primaryMask: null,
        primaryCidr: null,
        defaultGateway: null,
        proxy: { httpEnabled: false, httpProxy: null, httpsEnabled: false, httpsProxy: null, pacEnabled: false, pacUrl: null },
        interfaces: [],
        arpEntries: [],
      },
      parsed,
    );
    assert.equal(mergedSys.defaultGateway, '10.44.199.1');
    assert.equal(mergedSys.primaryMask, '255.255.255.0');
    assert.equal(mergedSys.primaryCidr, '10.44.199.0/24');
    assert.deepEqual(mergedSys.dnsServers, ['223.5.5.5', '119.29.29.29']);
    assert.equal(mergedSys.proxy.httpsProxy, 'http://127.0.0.1:7890');
    assert.equal(mergedSys.interfaces[0].name, 'wlan0');

    const mergedWifi = mergeAndroidWifiAnalysis(
      {
        os: 'android',
        supported: false,
        current: {
          interface: null, macAddress: null, countryCode: null, ssid: null, bssid: null,
          phyMode: null, security: null, channel: null, band: null, widthMhz: null,
          rssiDbm: null, noiseDbm: null, snrDb: null, signalPct: null, txRateMbps: null,
          mcsIndex: null, connected: false,
        },
        networks: [],
        channels2g: [],
        channels5g: [],
        recommended2g: [],
        recommended5g: [],
        elapsedMs: 1,
        note: null,
      },
      parsed,
    );
    assert.equal(mergedWifi.supported, true);
    assert.equal(mergedWifi.current.connected, true);
    assert.equal(mergedWifi.current.ssid, 'Office-5G');
    assert.equal(mergedWifi.current.channel, 149);
    assert.equal(mergedWifi.current.txRateMbps, 866);
  });

  it('parses multi-vendor LLDP/CDP outputs, deduplicates reciprocal links, and exports SVG/Mermaid/Draw.io', () => {
    const h3cVerbose = `
<SW-CORE-01>display lldp neighbor-information verbose
LLDP neighbor-information of port 24[GigabitEthernet1/0/24]:
LLDP neighbor index : 1
Chassis ID          : 3891-d5aa-1100
Port ID             : Ten-GigabitEthernet1/0/49
System name         : SW-AGG-01
System description  : H3C Comware Platform Software
Management address  : 10.10.1.1
`;
    const r1 = parseNeighborText(h3cVerbose);
    assert.equal(r1.detectedVendor, 'h3c');
    assert.equal(r1.detectedLocalDevice, 'SW-CORE-01');
    assert.equal(r1.neighbors.length, 1);
    assert.equal(r1.neighbors[0].localPort, 'GE1/0/24');
    assert.equal(r1.neighbors[0].remotePort, 'XGE1/0/49');
    assert.equal(r1.neighbors[0].remoteIp, '10.10.1.1');

    const huaweiBrief = `
<SW-AGG-01>display lldp neighbor brief
Local Intf          Neighbor Dev             Neighbor Intf             Exptime(s)
XGE1/0/49           SW-CORE-01               GE1/0/24                  110
GE0/0/12            SW-ACC-3F                GE0/0/48                  95
`;
    const r2 = parseNeighborText(huaweiBrief);
    assert.equal(r2.detectedVendor, 'huawei');
    assert.equal(r2.neighbors.length, 2);

    const ciscoCdp = `
SW-ACC-3F#show cdp neighbors detail
-------------------------
Device ID: AP-3F-01.corp.local
Entry address(es):
  IP address: 10.10.3.15
Platform: cisco AIR-AP2802I,  Capabilities: Trans-Bridge
Interface: GigabitEthernet0/0/1,  Port ID (outgoing port): GigabitEthernet0
`;
    const r3 = parseNeighborText(ciscoCdp);
    assert.equal(r3.detectedVendor, 'cisco');
    assert.equal(r3.neighbors.length, 1);
    assert.equal(r3.neighbors[0].protocol, 'CDP');
    assert.equal(r3.neighbors[0].remoteIp, '10.10.3.15');

    // Merge all 3 devices: SW-CORE-01 <-> SW-AGG-01 reciprocal pair MUST collapse into 1 link
    const graph = buildTopologyGraph([...r1.neighbors, ...r2.neighbors, ...r3.neighbors]);
    assert.equal(graph.nodes.length, 4);
    assert.equal(graph.links.length, 3);

    const demo = buildDemoEnterpriseTopology();
    assert.equal(demo.nodes.length, 11);
    assert.ok(demo.links.length >= 12);
    const svg = exportTopologySvg(demo, { privacy: true });
    assert.ok(svg.startsWith('<svg '));
    assert.ok(!svg.includes('10.10.0.11'), 'privacy mode must mask management IPs in SVG');
    const mm = exportTopologyMermaid(demo, true);
    assert.ok(mm.startsWith('graph TD'));
    assert.ok(!mm.includes('10.10.0.11'));
    const drawio = exportTopologyDrawioXml(demo, false);
    assert.ok(drawio.includes('<mxfile '));
    assert.ok(drawio.includes('SW-CORE-01'));
  });

  it('v3.7.0: translates terminal Backspace/Delete by protocol and classifies/deduplicates LLDP endpoints vs switches', () => {
    // Protocol-specific Backspace defaults
    assert.equal(defaultBackspaceAsBsForProtocol('telnet'), true);
    assert.equal(defaultBackspaceAsBsForProtocol('serial'), true);
    assert.equal(defaultBackspaceAsBsForProtocol('ssh'), false);
    assert.equal(defaultBackspaceAsBsForProtocol('local'), false);

    // Telnet / Serial mode (backspaceAsBs=true): Backspace 0x7F -> BS 0x08, Delete ESC[3~ -> 0x7F
    assert.equal(translateTerminalInputChunk('\x7f', { backspaceAsBs: true, lineEnding: 'cr' }), '\x08');
    assert.equal(translateTerminalInputChunk('\x1b[3~', { backspaceAsBs: true, lineEnding: 'cr' }), '\x7f');
    assert.equal(translateTerminalInputChunk('\r', { backspaceAsBs: true, lineEnding: 'crlf' }), '\r\n');

    // SSH / Linux mode (backspaceAsBs=false): keep DEL 0x7F and ESC[3~
    assert.equal(translateTerminalInputChunk('\x7f', { backspaceAsBs: false, lineEnding: 'cr' }), '\x7f');
    assert.equal(translateTerminalInputChunk('\x1b[3~', { backspaceAsBs: false, lineEnding: 'cr' }), '\x1b[3~');
    assert.equal(translateTerminalInputChunk('\r', { backspaceAsBs: false, lineEnding: 'lf' }), '\n');

    // H3C verbose + list combined output containing PCs, bare MACs, real switch, and duplicate "-" row
    const mixedH3c = `
<SW-ACCESS-01>display lldp neighbor-information verbose
LLDP neighbor-information of port 2[GigabitEthernet1/0/2]:
LLDP neighbor index : 1
Chassis ID          : aabb-ccdd-0001
Port ID             : aabb-ccdd-0001
System name         : WORKSTATION-01

LLDP neighbor-information of port 5[GigabitEthernet1/0/5]:
LLDP neighbor index : 1
Chassis ID          : aabb-ccdd-0002
Port ID             : aabb-ccdd-0002
System name         : DESKTOP-LAB09

LLDP neighbor-information of port 47[GigabitEthernet1/0/47]:
LLDP neighbor index : 1
Chassis ID          : 0011-2233-4455
Port ID             : GigabitEthernet1/0/5
System name         : SW-DIST-01
System description  : H3C Comware Platform Software
Management address  : 10.20.0.10

<SW-ACCESS-01>display lldp neighbor-information list
System Name          Local Interface Chassis ID      Port ID
-                    GE1/0/2         aabb-ccdd-0001  aabb-ccdd-0001
aabb-ccdd-0003       GE1/0/10        aabb-ccdd-0003  aabb-ccdd-0003
SW-DIST-01           GE1/0/47        0011-2233-4455  GE1/0/5
`;
    const parsed = parseNeighborText(mixedH3c);
    // Duplicate "-" row on GE1/0/2 MUST be merged with WORKSTATION-01 (total 4 unique neighbors, zero "-" rows)
    assert.equal(parsed.neighbors.length, 4);
    assert.equal(parsed.neighbors.some((r) => r.remoteDevice === '-'), false);

    const byPort = new Map(parsed.neighbors.map((r) => [r.localPort, r]));
    assert.equal(classifyNeighborDevice(byPort.get('GE1/0/47')).isNetworkDevice, true);
    assert.equal(classifyNeighborDevice(byPort.get('GE1/0/2')).isNetworkDevice, false);
    assert.equal(classifyNeighborDevice(byPort.get('GE1/0/5')).isNetworkDevice, false);
    assert.equal(classifyNeighborDevice(byPort.get('GE1/0/10')).isNetworkDevice, false);

    // Brief switch neighbor without Mgmt IP or platform still recognized as network device via standard port
    assert.equal(
      classifyNeighborDevice({
        localDevice: 'SW-CORE-01',
        localPort: 'GE1/0/48',
        remoteDevice: 'SW-FLOOR-02',
        remotePort: 'GE1/0/1',
        protocol: 'LLDP',
      }).isNetworkDevice,
      true,
    );
  });

  it('provides complete English i18n translations for all 6 modules and all 48 tools', () => {
    assert.equal(tr('zh-CN', '设置', 'Settings'), '设置');
    assert.equal(tr('en', '设置', 'Settings'), 'Settings');
    for (const m of TOOL_MODULES) {
      assert.ok(MODULE_EN_MAP[m.id]?.title, `Missing English translation for module ${m.id}`);
      const loc = localizeModule(m, 'en');
      assert.notEqual(loc.title, m.title);
    }
    for (const tool of WEB_TOOLS) {
      assert.ok(TOOL_EN_MAP[tool.id]?.title, `Missing English translation for tool ${tool.id}`);
      const loc = localizeTool(tool, 'en');
      assert.ok(loc.title.length >= 3);
      assert.ok(loc.subtitle.length >= 10);
    }
  });

  it('keeps Web and Client versions strictly synchronized across all manifests and parses GitHub release tags', () => {
    const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
    const pkgVer = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8')).version;
    const tauriConfVer = JSON.parse(fs.readFileSync(path.join(root, 'src-tauri/tauri.conf.json'), 'utf8')).version;
    const workspaceCargo = fs.readFileSync(path.join(root, 'Cargo.toml'), 'utf8').match(/^version\s*=\s*"([^"]+)"/m)?.[1];
    const tauriCargo = fs.readFileSync(path.join(root, 'src-tauri/Cargo.toml'), 'utf8').match(/^version\s*=\s*"([^"]+)"/m)?.[1];

    assert.equal(tauriConfVer, pkgVer, 'tauri.conf.json version must match package.json');
    assert.equal(workspaceCargo, pkgVer, 'Cargo.toml workspace version must match package.json');
    assert.equal(tauriCargo, pkgVer, 'src-tauri/Cargo.toml version must match package.json');
    assert.equal(WEB_VERSION, `v${pkgVer}`, 'WEB_VERSION must match package.json');
    assert.equal(CLIENT_VERSION, WEB_VERSION, 'CLIENT_VERSION must equal WEB_VERSION');

    assert.equal(normalizeVersionTag('3.4.0'), 'v3.4.0');
    assert.equal(normalizeVersionTag('V3.4.0'), 'v3.4.0');
    assert.ok(compareVersionTags('v3.4.0', 'v3.3.0') > 0);
    assert.ok(compareVersionTags('v3.10.0', 'v3.4.0') > 0);
    assert.ok(compareVersionTags('v3.4.0', 'v3.4.0-alpha.21') > 0);
    assert.equal(compareVersionTags('v3.4.0', '3.4.0'), 0);

    const parsed = parseLatestReleasePayload({
      tag_name: 'v3.4.0',
      html_url: 'https://github.com/cnxin/netpulse/releases/tag/v3.4.0',
      published_at: '2026-12-28T01:30:00Z',
      name: 'NetPulse v3.4.0',
    });
    assert.equal(parsed?.tag, 'v3.4.0');
    assert.equal(parsed?.htmlUrl, 'https://github.com/cnxin/netpulse/releases/tag/v3.4.0');
    assert.equal(parseLatestReleasePayload({}), null);
  });

  it('v3.8.0: Ed25519 release manifest signing, verification, tamper rejection, and accelerated mirror URLs stay in sync with Rust', () => {
    const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
    const updaterRs = fs.readFileSync(path.join(root, 'crates/netpulse-core/src/updater.rs'), 'utf8');
    const rustPubMatch = updaterRs.match(/RELEASE_SIGNING_PUBLIC_KEY_HEX:\s*&str\s*=\s*"([0-9a-f]{64})"/i);
    assert.ok(rustPubMatch, 'Rust updater.rs must declare 64-hex RELEASE_SIGNING_PUBLIC_KEY_HEX');
    assert.equal(
      rustPubMatch[1].toLowerCase(),
      PRODUCTION_PUBLIC_KEY_HEX.toLowerCase(),
      'Node signing script public key and Rust verifier public key must be identical',
    );

    // Ephemeral Ed25519 keypair sign -> verify -> parseSignedManifestEnvelope round-trip
    const { privateKey } = crypto.generateKeyPairSync('ed25519');
    const pubHex = extractRawPublicKeyHex(privateKey);
    const payload = {
      schemaVersion: 1,
      generatedAt: '2026-12-31T03:00:00Z',
      repo: 'cnxin/netpulse',
      releases: [
        {
          version: '3.8.0',
          tagName: 'v3.8.0',
          isPrerelease: false,
          publishedAt: '2026-12-31T03:00:00Z',
          htmlUrl: 'https://github.com/cnxin/netpulse/releases/tag/v3.8.0',
          releaseNotes: 'Smart multi-route updater',
          checksumsUrl: 'https://github.com/cnxin/netpulse/releases/download/v3.8.0/SHA256SUMS.txt',
          assets: [
            {
              name: 'NetPulse-v3.8.0-windows-x64.exe',
              downloadUrl: 'https://github.com/cnxin/netpulse/releases/download/v3.8.0/NetPulse-v3.8.0-windows-x64.exe',
              sizeBytes: 10485760,
              sha256Digest: 'a'.repeat(64),
            },
          ],
        },
      ],
    };
    const envelope = signManifestPayload(payload, privateKey);
    const verified = verifyManifestEnvelope(envelope, pubHex);
    assert.equal(verified.releases[0].tagName, 'v3.8.0');

    // Wrong key MUST fail
    assert.throws(() => verifyManifestEnvelope(envelope, PRODUCTION_PUBLIC_KEY_HEX));

    // Tampered payload MUST fail
    const rawBytes = Buffer.from(envelope.payloadBase64, 'base64');
    rawBytes[0] ^= 0x01;
    assert.throws(() =>
      verifyManifestEnvelope({ ...envelope, payloadBase64: rawBytes.toString('base64') }, pubHex),
    );

    // Web edition parser extracts assets + SHA-256 digests cleanly
    const webInfo = parseSignedManifestEnvelope(envelope);
    assert.equal(webInfo?.tag, 'v3.8.0');
    assert.equal(webInfo?.source, 'signed_manifest');
    assert.equal(webInfo?.assets?.length, 1);
    assert.equal(webInfo?.assets?.[0].sha256Digest, 'a'.repeat(64));

    // Accelerated download URL formatting
    assert.ok(WEB_ACCELERATOR_MIRRORS.length >= 4);
    const official = 'https://github.com/cnxin/netpulse/releases/download/v3.8.0/NetPulse-v3.8.0-windows-x64.exe';
    assert.equal(buildAcceleratedDownloadUrl(official, ''), official);
    assert.equal(
      buildAcceleratedDownloadUrl(official, 'https://gh-proxy.org/'),
      `https://gh-proxy.org/${official}`,
    );
    assert.equal(buildAcceleratedDownloadUrl(official, 'http://insecure.example.com/'), official);
  });

  it('v3.9.0: Pebrel-inspired multi-pane split slots, spatial swap, OSC 7/9/BEL signals, zero-secret slot sanitization, and hybrid ghost completion', () => {
    // Multi-pane slot reconciliation & directional swap
    const tabs = ['s1', 's2', 's3', 's4'];
    assert.deepEqual(reconcilePaneSlots('single', [], tabs, 's2'), ['s2']);
    assert.deepEqual(reconcilePaneSlots('cols-2', [], tabs, 's2'), ['s2', 's1']);
    assert.deepEqual(reconcilePaneSlots('grid-3', ['s1', 's2', 's3'], tabs, 's1'), ['s1', 's2', 's3']);
    assert.deepEqual(reconcilePaneSlots('grid-4', ['s1', 's2'], tabs, 's1'), ['s1', 's2', 's3', 's4']);

    // grid-3: slot 0 (left) <-> slot 1 (right-top), slot 1 <-> slot 2 (right-bottom)
    assert.deepEqual(swapPaneInDirection('grid-3', ['s1', 's2', 's3'], 's1', 'right'), ['s2', 's1', 's3']);
    assert.deepEqual(swapPaneInDirection('grid-3', ['s1', 's2', 's3'], 's2', 'down'), ['s1', 's3', 's2']);
    assert.deepEqual(swapPaneInDirection('grid-4', ['s1', 's2', 's3', 's4'], 's1', 'down'), ['s3', 's2', 's1', 's4']);
    assert.equal(clampSplitRatio(10), 25);
    assert.equal(clampSplitRatio(90), 75);

    // OSC 7 CWD + OSC 9 / 777 / BEL signal extraction (must not falsely flag OSC BEL terminator!)
    const cwdSig = extractTerminalSignals('\x1b]7;file://core-sw/etc/nginx%20conf\x07prompt# ');
    assert.equal(cwdSig.cwd, '/etc/nginx conf');
    assert.equal(cwdSig.hasBell, false);
    assert.equal(cwdSig.attentionMessage, null);

    const osc9Sig = extractTerminalSignals('\x1b]9;Backup completed\x07');
    assert.equal(osc9Sig.attentionMessage, 'Backup completed');
    assert.equal(osc9Sig.hasBell, false);

    const osc777Sig = extractTerminalSignals('\x1b]777;notify;NetPulse;Diagnostic ready\x1b\\');
    assert.equal(osc777Sig.attentionMessage, 'NetPulse · Diagnostic ready');

    const belSig = extractTerminalSignals('done\x07');
    assert.equal(belSig.hasBell, true);
    assert.ok(belSig.attentionMessage);

    // Zero-secret workspace slot sanitization strictly strips passwords & private keys
    const cleanSlot = sanitizeWorkspaceSlot({
      protocol: 'ssh',
      title: 'SW-CORE-01',
      host: '10.10.0.1',
      port: 22,
      username: 'netops',
      colorTag: 'prod',
      password: 'SHOULD_NEVER_PERSIST',
      privateKeyPem: '-----BEGIN OPENSSH PRIVATE KEY-----',
    });
    assert.equal(cleanSlot?.host, '10.10.0.1');
    assert.equal(cleanSlot?.colorTag, 'prod');
    assert.equal('password' in (cleanSlot ?? {}), false);
    assert.equal('privateKeyPem' in (cleanSlot ?? {}), false);

    // Hybrid Inline Ghost-Text + Frequency History + SSH Alias completion
    const hist = ['display interface brief', 'display interface brief', 'display ip routing-table'];
    const comp = buildHybridCompletions('display int', hist, [], ['core-hz', 'edge-bj'], 5);
    assert.equal(comp.topCommand, 'display interface brief');
    assert.equal(comp.ghostSuffix, 'erface brief');

    const sshComp = buildHybridCompletions('ssh cor', [], [], ['core-hz', 'edge-bj'], 5);
    assert.equal(sshComp.topCommand, 'ssh core-hz');
    assert.equal(sshComp.ghostSuffix, 'e-hz');
  });

  it('v3.9.3: SubTabRail picker threshold, multi-token fuzzy filter, and 7-page unified adoption', () => {
    // Trigger visibility strategy
    assert.equal(shouldShowSubTabPicker('always', 1, false), false);
    assert.equal(shouldShowSubTabPicker('always', 4, false), true);
    assert.equal(shouldShowSubTabPicker('auto', 4, false), false);
    assert.equal(shouldShowSubTabPicker('auto', 4, true), true);
    assert.equal(shouldShowSubTabPicker('auto', 6, false), true);
    assert.equal(shouldShowSubTabPicker('overflow', 11, false), false);
    assert.equal(shouldShowSubTabPicker('overflow', 11, true), true);

    // Multi-field AND-token search
    const sample = [
      { id: 'base64', label: 'Base64', description: 'UTF-8 编解码', keywords: ['b64', 'url'] },
      { id: 'jwt', label: 'JWT / Punycode', description: '解析令牌载荷与中文域名', keywords: ['bearer', 'idn'] },
      { id: 'recipe', label: '配方管道', description: '多步骤串联流水线', keywords: ['cyberchef', 'gzip'] },
    ];
    assert.equal(filterSubTabItems(sample, '').length, 3);
    assert.deepEqual(
      filterSubTabItems(sample, 'bearer 域名').map((x) => x.id),
      ['jwt'],
    );
    assert.deepEqual(
      filterSubTabItems(sample, 'cyberchef').map((x) => x.id),
      ['recipe'],
    );
    assert.equal(filterSubTabItems(sample, 'nonexistent_xyz').length, 0);

    // Verify all 7 multi-tab tool pages adopted unified SubTabRail
    const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
    const expectedPages = [
      'src/pages/tools/CodecPage.tsx',
      'src/pages/tools/VendorCliPage.tsx',
      'src/pages/tools/SubnetPage.tsx',
      'src/pages/tools/SysInfoPage.tsx',
      'src/pages/tools/SharkPage.tsx',
      'src/pages/tools/LogWorkbenchPage.tsx',
      'src/pages/ProbePage.tsx',
    ];
    for (const rel of expectedPages) {
      const src = fs.readFileSync(path.join(root, rel), 'utf8');
      assert.ok(src.includes('<SubTabRail'), `${rel} should render unified <SubTabRail />`);
    }
  });
});

import type { ITheme } from '@xterm/xterm';
import { CLI_VENDORS, VENDOR_CLI_ENTRIES, type CliRisk } from '../data/vendorCli.ts';
import type { HighlightRule, QuickButton } from './terminalHelpers.ts';

export type TerminalThemeId =
  | 'default'
  | 'tokyo-night'
  | 'dracula'
  | 'catppuccin'
  | 'one-dark'
  | 'crt-classic';

export type HighlightPresetId = 'crt-network' | 'omz-devops' | 'classic-6' | 'custom' | 'off';

export interface TerminalThemeSpec {
  id: TerminalThemeId;
  name: string;
  tag: string;
  bg: string;
  fg: string;
  accent: string;
  xterm: ITheme;
}

export const TERMINAL_THEMES: TerminalThemeSpec[] = [
  {
    id: 'default',
    name: '原版深蓝',
    tag: 'NetPulse 默认',
    bg: '#0b1120',
    fg: '#e2e8f0',
    accent: '#38bdf8',
    xterm: {
      background: '#0b1120',
      foreground: '#e2e8f0',
      cursor: '#38bdf8',
      selectionBackground: 'rgba(56, 189, 248, 0.35)',
      black: '#0f172a',
      red: '#f87171',
      green: '#34d399',
      yellow: '#fbbf24',
      blue: '#60a5fa',
      magenta: '#c084fc',
      cyan: '#22d3ee',
      white: '#f1f5f9',
      brightBlack: '#64748b',
      brightRed: '#fca5a5',
      brightGreen: '#6ee7b7',
      brightYellow: '#fde68a',
      brightBlue: '#93c5fd',
      brightMagenta: '#d8b4fe',
      brightCyan: '#67e8f9',
      brightWhite: '#ffffff',
    },
  },
  {
    id: 'tokyo-night',
    name: 'Tokyo Night',
    tag: 'OMZ / Neovim',
    bg: '#1a1b26',
    fg: '#c0caf5',
    accent: '#7aa2f7',
    xterm: {
      background: '#1a1b26',
      foreground: '#c0caf5',
      cursor: '#c0caf5',
      selectionBackground: 'rgba(122, 162, 247, 0.32)',
      black: '#15161e',
      red: '#f7768e',
      green: '#9ece6a',
      yellow: '#e0af68',
      blue: '#7aa2f7',
      magenta: '#bb9af7',
      cyan: '#7dcfff',
      white: '#a9b1d6',
      brightBlack: '#414868',
      brightRed: '#ff899d',
      brightGreen: '#b9f27c',
      brightYellow: '#ff9e64',
      brightBlue: '#89b4fa',
      brightMagenta: '#c0a7f9',
      brightCyan: '#b4f9f8',
      brightWhite: '#c0caf5',
    },
  },
  {
    id: 'dracula',
    name: 'Dracula',
    tag: '开源经典',
    bg: '#282a36',
    fg: '#f8f8f2',
    accent: '#bd93f9',
    xterm: {
      background: '#282a36',
      foreground: '#f8f8f2',
      cursor: '#f8f8f2',
      selectionBackground: 'rgba(189, 147, 249, 0.34)',
      black: '#21222c',
      red: '#ff5555',
      green: '#50fa7b',
      yellow: '#f1fa8c',
      blue: '#bd93f9',
      magenta: '#ff79c6',
      cyan: '#8be9fd',
      white: '#f8f8f2',
      brightBlack: '#6272a4',
      brightRed: '#ff6e6e',
      brightGreen: '#69ff94',
      brightYellow: '#ffffa5',
      brightBlue: '#d6acff',
      brightMagenta: '#ff92df',
      brightCyan: '#a4ffff',
      brightWhite: '#ffffff',
    },
  },
  {
    id: 'catppuccin',
    name: 'Catppuccin Mocha',
    tag: '温润护眼',
    bg: '#1e1e2e',
    fg: '#cdd6f4',
    accent: '#89b4fa',
    xterm: {
      background: '#1e1e2e',
      foreground: '#cdd6f4',
      cursor: '#f5e0dc',
      selectionBackground: 'rgba(137, 180, 250, 0.3)',
      black: '#45475a',
      red: '#f38ba8',
      green: '#a6e3a1',
      yellow: '#f9e2af',
      blue: '#89b4fa',
      magenta: '#f5c2e7',
      cyan: '#94e2d5',
      white: '#bac2de',
      brightBlack: '#585b70',
      brightRed: '#f38ba8',
      brightGreen: '#a6e3a1',
      brightYellow: '#fab387',
      brightBlue: '#89b4fa',
      brightMagenta: '#cba6f7',
      brightCyan: '#89dceb',
      brightWhite: '#cdd6f4',
    },
  },
  {
    id: 'one-dark',
    name: 'One Dark Pro',
    tag: 'VS Code',
    bg: '#21252b',
    fg: '#abb2bf',
    accent: '#61afef',
    xterm: {
      background: '#21252b',
      foreground: '#abb2bf',
      cursor: '#528bff',
      selectionBackground: 'rgba(97, 175, 239, 0.3)',
      black: '#282c34',
      red: '#e06c75',
      green: '#98c379',
      yellow: '#e5c07b',
      blue: '#61afef',
      magenta: '#c678dd',
      cyan: '#56b6c2',
      white: '#dcdfe4',
      brightBlack: '#5c6370',
      brightRed: '#e06c75',
      brightGreen: '#98c379',
      brightYellow: '#d19a66',
      brightBlue: '#61afef',
      brightMagenta: '#c678dd',
      brightCyan: '#56b6c2',
      brightWhite: '#ffffff',
    },
  },
  {
    id: 'crt-classic',
    name: 'CRT 经典黑绿',
    tag: '复古网工',
    bg: '#05080b',
    fg: '#86efac',
    accent: '#22c55e',
    xterm: {
      background: '#05080b',
      foreground: '#86efac',
      cursor: '#4ade80',
      selectionBackground: 'rgba(74, 222, 128, 0.3)',
      black: '#090d12',
      red: '#ff5c5c',
      green: '#4ade80',
      yellow: '#facc15',
      blue: '#38bdf8',
      magenta: '#f472b6',
      cyan: '#22d3ee',
      white: '#d1fae5',
      brightBlack: '#4b5563',
      brightRed: '#ff8080',
      brightGreen: '#86efac',
      brightYellow: '#fde047',
      brightBlue: '#7dd3fc',
      brightMagenta: '#f9a8d4',
      brightCyan: '#67e8f9',
      brightWhite: '#ffffff',
    },
  },
];

export function getTerminalTheme(id: TerminalThemeId): TerminalThemeSpec {
  return TERMINAL_THEMES.find((t) => t.id === id) ?? TERMINAL_THEMES[0];
}

/**
 * Refined SecureCRT `colorful-network.ini` preset (all 22 categories across 5 semantic color
 * families + 3-tier utilization percentage heatmap + full Huawei/H3C/Cisco interface & MAC formats).
 * Ordered from most specific (addresses/interfaces/percentages) to general keywords.
 */
export const CRT_NETWORK_HIGHLIGHT_RULES: HighlightRule[] = [
  {
    id: 'crt-pct-high',
    name: '高负载 70%–100%',
    pattern: String.raw`(?<![\d.])(?:[7-9]\d|100)(?:\.\d{1,2})?%`,
    ansiCode: '1;38;2;248;113;113',
    colorHex: '#f87171',
    enabled: true,
  },
  {
    id: 'crt-pct-mid',
    name: '中负载 40%–69%',
    pattern: String.raw`(?<![\d.])[4-6]\d(?:\.\d{1,2})?%`,
    ansiCode: '1;38;2;232;121;249',
    colorHex: '#e879f9',
    enabled: true,
  },
  {
    id: 'crt-pct-low',
    name: '健康负载 0%–39%',
    pattern: String.raw`(?<![\d.])(?:[0-3]?\d)(?:\.\d{1,2})?%`,
    ansiCode: '1;38;2;74;222;128',
    colorHex: '#4ade80',
    enabled: true,
  },
  {
    id: 'crt-ipv4',
    name: 'IPv4 地址 / CIDR',
    pattern: String.raw`\b(?:(?:25[0-5]|2[0-4]\d|[01]?\d\d?)\.){3}(?:25[0-5]|2[0-4]\d|[01]?\d\d?)(?:\/\d{1,2})?\b`,
    ansiCode: '38;2;251;146;60',
    colorHex: '#fb923c',
    enabled: true,
  },
  {
    id: 'crt-ipv6',
    name: 'IPv6 地址 / 前缀',
    pattern: String.raw`(?<![0-9A-Fa-f:])(?:(?:[0-9A-Fa-f]{1,4}:){2,7}[0-9A-Fa-f]{1,4}|(?:[0-9A-Fa-f]{1,4}:){1,6}:(?:[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*)?|::(?:[0-9A-Fa-f]{1,4}:?){1,6})(?:\/\d{1,3})?\b`,
    ansiCode: '38;2;251;146;60',
    colorHex: '#fb923c',
    enabled: true,
  },
  {
    id: 'crt-mac',
    name: 'MAC 地址（全格式）',
    pattern: String.raw`\b(?:[0-9A-Fa-f]{4}[.-]){2}[0-9A-Fa-f]{4}\b|\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b`,
    ansiCode: '38;2;251;146;60',
    colorHex: '#fb923c',
    enabled: true,
  },
  {
    id: 'crt-isis-net',
    name: 'IS-IS NET / NSAP 地址',
    pattern: String.raw`\b\d{1,2}\.(?:[0-9A-Fa-f]{4}\.){2,6}[0-9A-Fa-f]{2}\b`,
    ansiCode: '38;2;251;146;60',
    colorHex: '#fb923c',
    enabled: true,
  },
  {
    id: 'crt-if',
    name: '交换机 / 路由器接口',
    pattern: String.raw`\b(?:HundredGigE|FortyGigE|TwentyFiveGigE|Ten-?GigabitEthernet|XGigabitEthernet|GigabitEthernet|FastEthernet|Ethernet|Eth-?Trunk|Bridge-Aggregation|Route-Aggregation|BAGG|RAGG|Port-?Channel|Channel-?Group|Ether-?Channel|Virtual-(?:Template|PPP|Access)|Vlan-?interface|Vlanif|LoopBack|Loopback|Tunnel|Dialer|Serial|Null|XGE|GE|Fa|Fe|Te|Gi|Po|Lo|BRI|ATM|POS|Vlan|eth|ens|enp|wlan|bond|br)\d+(?:[/.:]\d+)*(?:\.\d{1,4})?\b`,
    ansiCode: '38;2;251;146;60',
    colorHex: '#fb923c',
    enabled: true,
  },
  {
    id: 'crt-err-down',
    name: '故障 / 阻断 / 高危（红）',
    pattern: String.raw`\b(?:notconnect(?:ed)?|shutdown|down|administratively|disabled?|disconnected?|disallowed?|discard(?:ed)?|err-?disabled?|errors?|fail(?:ed|ure)?|den(?:y|ied)|undo|unknown|fault|block(?:ed)?|refused|problem|warnings?|alerts?|critical|delete|inactive|unassigned|offline|unreachable|timeout|crc)\b`,
    ansiCode: '1;38;2;248;113;113',
    colorHex: '#f87171',
    enabled: true,
  },
  {
    id: 'crt-ok-up',
    name: '连通 / 正常 / 放行（绿）',
    pattern: String.raw`\b(?:up|forward(?:ing)?|full|active|connected?|permit(?:ted)?|estab(?:lish(?:ed)?)?|enabled?|allowed?|ok|success|listening|online)\b`,
    ansiCode: '1;38;2;74;222;128',
    colorHex: '#4ade80',
    enabled: true,
  },
  {
    id: 'crt-routing-proto',
    name: '路由与组播协议（天蓝）',
    pattern: String.raw`\b(?:bgp|ospfv?3?|ripng?|eigrp|is-?is|pim|static|direct|odr|unr)(?:-\d+)?\b`,
    ansiCode: '38;2;56;189;248',
    colorHex: '#38bdf8',
    enabled: true,
  },
  {
    id: 'crt-net-proto',
    name: '传输 / 运维协议（天蓝）',
    pattern: String.raw`\b(?:ipv6|ipv4|tcp|udp|icmp|igmp|gre|esp|ah|isakmp|ipsec|arpa?|dhcp|https?|dns|t?ftp|telnet|ssh|www|ntp|radius|tacacs|snmp|syslog|smtp|pop\d|ppp|frame-?relay|hdlc)\b`,
    ansiCode: '38;2;56;189;248',
    colorHex: '#38bdf8',
    enabled: true,
  },
  {
    id: 'crt-l2-ha',
    name: '二层生成树与冗余（天蓝）',
    pattern: String.raw`\b(?:standby|vrrp|hsrp|glbp|m?r?stp|spanning-tree|dot1q|802\.1q|lldp|cdp|lacp)\b`,
    ansiCode: '38;2;56;189;248',
    colorHex: '#38bdf8',
    enabled: true,
  },
  {
    id: 'crt-mpls-vrf',
    name: 'MPLS / BFD / VRF / AAA（天蓝）',
    pattern: String.raw`\b(?:ldp|tdp|mpls|aaa|account(?:ing)?|auth(?:entication|orization)|nat|bfd|nqa|sla|rtr|vrf|vpn-instance|evpn|vxlan)\b`,
    ansiCode: '38;2;56;189;248',
    colorHex: '#38bdf8',
    enabled: true,
  },
  {
    id: 'crt-policy-cfg',
    name: '接口方向 / ACL / 路由策略（品红）',
    pattern: String.raw`\b(?:(?:passive-|silent-)?interface|(?:in|out)(?:bound|put)|router|redistribute|import-route|export|network|neighbor|peer|area|acl|classifier|class-map|behavior|policy-map|access-(?:list|class|group)|ip-prefix|prefix-list|route-(?:policy|map)|traffic-(?:policy|classifier|behavior))\b`,
    ansiCode: '38;2;232;121;249',
    colorHex: '#e879f9',
    enabled: true,
  },
];

export const OMZ_DEVOPS_HIGHLIGHT_RULES: HighlightRule[] = [
  {
    id: 'omz-err',
    name: '错误 / 异常 (ERROR/FATAL)',
    pattern: String.raw`\b(?:fatal|panic|crit(?:ical)?|err(?:or)?|fail(?:ed|ure)?|exception|denied|refused|timeout|down|offline)\b`,
    ansiCode: '1;38;2;248;113;113',
    colorHex: '#f87171',
    enabled: true,
  },
  {
    id: 'omz-warn',
    name: '告警 / 降级 (WARN)',
    pattern: String.raw`\b(?:warn(?:ing)?|deprecated|retry(?:ing)?|degraded|slow|standby|flap(?:ping)?)\b`,
    ansiCode: '1;38;2;251;191;36',
    colorHex: '#fbbf24',
    enabled: true,
  },
  {
    id: 'omz-info',
    name: '正常 / 成功 (INFO/OK)',
    pattern: String.raw`\b(?:info|ok|ready|pass(?:ed)?|success(?:ful)?|active|running|listening|connected|established|up|healthy)\b`,
    ansiCode: '1;38;2;74;222;128',
    colorHex: '#4ade80',
    enabled: true,
  },
  {
    id: 'omz-debug',
    name: '调试级别 (DEBUG/TRACE)',
    pattern: String.raw`\b(?:debug|trace|verbose)\b`,
    ansiCode: '90',
    colorHex: '#94a3b8',
    enabled: true,
  },
  {
    id: 'omz-http-5xx',
    name: 'HTTP 5xx 状态码',
    pattern: String.raw`\b(?:50[0-9]|51[01])\b`,
    ansiCode: '1;38;2;248;113;113',
    colorHex: '#f87171',
    enabled: true,
  },
  {
    id: 'omz-http-4xx',
    name: 'HTTP 4xx 状态码',
    pattern: String.raw`\b(?:40[0-9]|41[0-8]|42[1-9]|451)\b`,
    ansiCode: '1;38;2;251;191;36',
    colorHex: '#fbbf24',
    enabled: true,
  },
  {
    id: 'omz-latency',
    name: '耗时与吞吐指标 (ms/Mbps)',
    pattern: String.raw`\b\d+(?:\.\d+)?\s?(?:ms|us|µs|ns|Gbps|Mbps|Kbps|MB/s|KB/s|GiB|MiB)\b`,
    ansiCode: '38;2;34;211;238',
    colorHex: '#22d3ee',
    enabled: true,
  },
  {
    id: 'omz-iso-ts',
    name: 'ISO 时间戳',
    pattern: String.raw`\b\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?Z?\b`,
    ansiCode: '38;2;148;163;184',
    colorHex: '#94a3b8',
    enabled: true,
  },
  {
    id: 'omz-ip',
    name: 'IPv4 / CIDR / 端口',
    pattern: String.raw`\b(?:(?:25[0-5]|2[0-4]\d|[01]?\d\d?)\.){3}(?:25[0-5]|2[0-4]\d|[01]?\d\d?)(?:[:/]\d{1,5})?\b`,
    ansiCode: '38;2;192;132;252',
    colorHex: '#c084fc',
    enabled: true,
  },
  {
    id: 'omz-url-path',
    name: 'URL 与系统路径',
    pattern: String.raw`https?:\/\/[^\s"'<>]+|(?<=[\s=:"'(])\/(?:[\w.-]+\/)+[\w.-]*`,
    ansiCode: '38;2;96;165;250',
    colorHex: '#60a5fa',
    enabled: true,
  },
];

export const CLASSIC_HIGHLIGHT_RULES: HighlightRule[] = [
  {
    id: 'hl-up',
    name: '正常 / UP',
    pattern: String.raw`\b(up|established|full|ok|active|connected|success|listening)\b`,
    ansiCode: '1;32',
    colorHex: '#34d399',
    enabled: true,
  },
  {
    id: 'hl-down',
    name: '故障 / DOWN',
    pattern: String.raw`\b(down|err-disable|errdisabled|crc|fail(?:ed)?|error|denied|critical|offline|unreachable|timeout|blocked)\b`,
    ansiCode: '1;31',
    colorHex: '#f87171',
    enabled: true,
  },
  {
    id: 'hl-warn',
    name: '告警 / 波动',
    pattern: String.raw`\b(warn(?:ing)?|flap(?:ping)?|init|half|standby|degraded|drop(?:ped)?|discard)\b`,
    ansiCode: '1;33',
    colorHex: '#fbbf24',
    enabled: true,
  },
  {
    id: 'hl-if',
    name: '接口名称',
    pattern: String.raw`\b(?:GigabitEthernet|Ten-GigabitEthernet|TenGigabitEthernet|FastEthernet|Ethernet|Eth-Trunk|Vlanif|Vlan|LoopBack|Loopback|GE|XGE|XGigabitEthernet|Gi|Fa|Te|Po|Lo|eth|ens|enp|wlan|bond|br)\d+(?:[/.:]\d+)*\b`,
    ansiCode: '36',
    colorHex: '#22d3ee',
    enabled: true,
  },
  {
    id: 'hl-ip',
    name: 'IPv4 地址',
    pattern: String.raw`\b(?:(?:25[0-5]|2[0-4]\d|[01]?\d\d?)\.){3}(?:25[0-5]|2[0-4]\d|[01]?\d\d?)(?:\/\d{1,2})?\b`,
    ansiCode: '1;35',
    colorHex: '#c084fc',
    enabled: true,
  },
  {
    id: 'hl-mac',
    name: 'MAC 地址',
    pattern: String.raw`\b(?:[0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}\b|\b(?:[0-9a-fA-F]{4}[.-]){2}[0-9a-fA-F]{4}\b`,
    ansiCode: '1;34',
    colorHex: '#60a5fa',
    enabled: true,
  },
];

export const HIGHLIGHT_PRESET_META: Array<{
  id: HighlightPresetId;
  label: string;
  shortLabel: string;
  desc: string;
}> = [
  {
    id: 'crt-network',
    label: 'CRT 网工全彩（22 组）',
    shortLabel: 'CRT 全彩',
    desc: '参考 SecureCRT colorful-network.ini，含三段负载热力色与协议/接口/地址 5 大色系',
  },
  {
    id: 'omz-devops',
    label: 'OMZ 运维与日志风',
    shortLabel: 'OMZ 日志',
    desc: '借鉴 Oh My Zsh / lnav / ccze，突出日志级别、HTTP 状态码、耗时指标与路径',
  },
  {
    id: 'classic-6',
    label: '轻量经典（6 条）',
    shortLabel: '轻量经典',
    desc: '克制高亮 UP/DOWN/告警/接口/IP/MAC',
  },
  {
    id: 'off',
    label: '关闭高亮（原版）',
    shortLabel: '关闭',
    desc: '原样显示设备输出，不做任何额外着色',
  },
];

export function getPresetRules(preset: HighlightPresetId): HighlightRule[] {
  switch (preset) {
    case 'crt-network':
      return CRT_NETWORK_HIGHLIGHT_RULES.map((r) => ({ ...r }));
    case 'omz-devops':
      return OMZ_DEVOPS_HIGHLIGHT_RULES.map((r) => ({ ...r }));
    case 'classic-6':
      return CLASSIC_HIGHLIGHT_RULES.map((r) => ({ ...r }));
    case 'off':
      return [];
    case 'custom':
    default:
      return CRT_NETWORK_HIGHLIGHT_RULES.map((r) => ({ ...r }));
  }
}

/**
 * Converts a SecureCRT Windows COLORREF hex string (`00BBGGRR`) to `{ r, g, b, hex }`.
 */
export function colorrefToRgb(hex8: string): { r: number; g: number; b: number; hex: string } {
  const clean = hex8.trim().padStart(8, '0').slice(-8);
  const b = parseInt(clean.slice(2, 4), 16) || 0;
  const g = parseInt(clean.slice(4, 6), 16) || 0;
  const r = parseInt(clean.slice(6, 8), 16) || 0;
  const toHex = (n: number) => n.toString(16).padStart(2, '0');
  return { r, g, b, hex: `#${toHex(r)}${toHex(g)}${toHex(b)}` };
}

/**
 * Softens extreme CRT primary colors (`#FF0000` / `#00FF00` / `#0080FF`) slightly for crisp
 * readability on modern dark terminal backgrounds while keeping the exact hue identity.
 */
function harmonizeCrtRgb(r: number, g: number, b: number): { r: number; g: number; b: number; hex: string } {
  // Preserve near-white / custom mid-tones, gently lift pure primary channels from 0 to ~56
  const lift = (v: number, othersMax: number) => (v === 0 && othersMax >= 240 ? 56 : v);
  const maxC = Math.max(r, g, b);
  const nr = lift(r, maxC);
  const ng = lift(g, maxC);
  const nb = lift(b, maxC);
  const toHex = (n: number) => n.toString(16).padStart(2, '0');
  return { r: nr, g: ng, b: nb, hex: `#${toHex(nr)}${toHex(ng)}${toHex(nb)}` };
}

/**
 * Wraps bare CRT word patterns with `\b` boundaries when safe, matching SecureCRT's whole-word
 * matching behavior so `"up"` does not stain `"setup"`.
 */
function sanitizeCrtRegex(raw: string): string | null {
  const trimmed = raw.trim();
  if (!trimmed) return null;
  // Verify valid JS regex first
  try {
    const testRe = new RegExp(trimmed, 'i');
    // Fix classic CRT pattern `(no(t)?(connect)?)|((shut)?(down)?)` that matches empty string
    if (testRe.test('')) {
      const cleaned = trimmed
        .replace(/\(\(shut\)\?\(down\)\?\)/gi, '(?:shutdown|down)')
        .replace(/\(no\(t\)\?\(connect\)\?\)/gi, '(?:notconnect|no\\b)');
      try {
        const re2 = new RegExp(cleaned, 'i');
        if (!re2.test('')) {
          return wrapWordBoundaryIfNeeded(cleaned);
        }
      } catch {
        // fall through
      }
      // Still keep pattern; TerminalHighlighter safely skips zero-length matches
    }
    return wrapWordBoundaryIfNeeded(trimmed);
  } catch {
    return null;
  }
}

function wrapWordBoundaryIfNeeded(pat: string): string {
  // Only add \b around patterns that look like plain keyword alternations (no %, no \, no ^/$)
  if (/^[\w|()\-?+]+$/.test(pat) && !pat.includes('\\b')) {
    return `\\b(?:${pat})\\b`;
  }
  return pat;
}

export interface ParsedCrtIni {
  rules: HighlightRule[];
  matchCase: boolean;
  skippedCount: number;
}

/**
 * Parses a SecureCRT `.ini` keyword highlight file (`Keyword List V2` / `Keyword List`),
 * decoding Windows `COLORREF (00BBGGRR)` into 24-bit TrueColor ANSI escape codes.
 */
export function parseSecureCrtIni(iniText: string): ParsedCrtIni {
  const lines = iniText.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
  let matchCase = false;
  let inList = false;
  let skippedCount = 0;
  const rules: HighlightRule[] = [];

  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line) continue;
    const mcMatch = /^D:"Match Case"=([0-9a-fA-F]+)/i.exec(line);
    if (mcMatch) {
      matchCase = parseInt(mcMatch[1], 16) !== 0;
      continue;
    }
    if (/^Z:"Keyword List(?: V2)?"=/i.test(line)) {
      inList = true;
      continue;
    }
    if (/^[A-Z]:"/.test(line)) {
      inList = false;
      continue;
    }
    if (!inList) continue;

    // Match `"pattern",000000ff,00000001` (V2) or `"pattern",000000ff` (V1)
    const entryMatch = /^"((?:[^"\\]|\\.)*)",\s*([0-9a-fA-F]{6,8})(?:,\s*([0-9a-fA-F]{1,8}))?/.exec(
      line,
    );
    if (!entryMatch) {
      skippedCount += 1;
      continue;
    }
    const rawPattern = entryMatch[1].replace(/\\"/g, '"');
    const colorHex8 = entryMatch[2];
    const flags = entryMatch[3] ? parseInt(entryMatch[3], 16) : 1;

    const safePattern = sanitizeCrtRegex(rawPattern);
    if (!safePattern) {
      skippedCount += 1;
      continue;
    }

    const rgb = colorrefToRgb(colorHex8);
    const soft = harmonizeCrtRgb(rgb.r, rgb.g, rgb.b);
    const isReverse = (flags & 0x02) !== 0;
    const isBold = (flags & 0x01) !== 0;
    const prefix = isReverse ? '7;' : isBold ? '1;' : '';
    const ansiCode = `${prefix}38;2;${soft.r};${soft.g};${soft.b}`;

    const labelPreview = rawPattern
      .replace(/[\\()[\]?*+^$]/g, '')
      .replace(/\|+/g, ' / ')
      .slice(0, 26);

    rules.push({
      id: `crt-imp-${rules.length + 1}`,
      name: `CRT #${rules.length + 1}: ${labelPreview || '自定义规则'}`,
      pattern: safePattern,
      ansiCode,
      colorHex: soft.hex,
      matchCase,
      enabled: true,
    });
  }

  return { rules, matchCase, skippedCount };
}

// =============================================================================
// OMZ / Fish-style Command Autosuggest (History + QuickButtons + 156 Vendor CLIs)
// =============================================================================

export interface CommandSuggestion {
  command: string;
  source: string;
  task: string;
  risk: CliRisk;
}

let cachedVendorCommands: CommandSuggestion[] | null = null;

function getVendorCommandIndex(): CommandSuggestion[] {
  if (cachedVendorCommands) return cachedVendorCommands;
  const vendorLabelMap = new Map(CLI_VENDORS.map((v) => [v.id, v.label.split(' ')[0]]));
  const seen = new Map<string, CommandSuggestion>();

  for (const entry of VENDOR_CLI_ENTRIES) {
    for (const [vid, rawCmd] of Object.entries(entry.commands)) {
      const cmd = rawCmd.trim();
      if (!cmd || cmd === '—' || cmd === '-') continue;
      // Use first line for single-line suggestions
      const firstLine = cmd.split('\n')[0].trim();
      if (!firstLine || firstLine.startsWith('#') || firstLine.startsWith('!')) continue;
      const key = firstLine.toLowerCase();
      if (!seen.has(key)) {
        seen.set(key, {
          command: firstLine,
          source: vendorLabelMap.get(vid as keyof typeof entry.commands) || vid,
          task: entry.task,
          risk: entry.risk,
        });
      }
    }
  }
  cachedVendorCommands = Array.from(seen.values());
  return cachedVendorCommands;
}

export function suggestTerminalCommands(
  input: string,
  history: string[],
  quickButtons: QuickButton[],
  limit = 5,
): CommandSuggestion[] {
  const q = input.trimStart().toLowerCase();
  if (q.length < 2 || input.includes('\n')) return [];

  const results: CommandSuggestion[] = [];
  const added = new Set<string>();
  const push = (item: CommandSuggestion) => {
    const k = item.command.toLowerCase();
    if (k === q || added.has(k)) return;
    added.add(k);
    results.push(item);
  };

  // 1. Session command history (highest priority, like zsh-autosuggestions)
  for (const h of history) {
    if (h.toLowerCase().startsWith(q)) {
      push({ command: h, source: '历史', task: '当前会话历史命令', risk: 'read' });
      if (results.length >= limit) return results;
    }
  }

  // 2. Quick buttons
  for (const b of quickButtons) {
    const clean = b.command.replace(/\\r|\\n|\\p/g, '').trim();
    if (clean && clean.toLowerCase().startsWith(q)) {
      push({ command: clean, source: b.group, task: b.label, risk: 'read' });
      if (results.length >= limit) return results;
    }
  }

  // 3. Built-in 10-vendor 156 CLI library (prefix match first)
  const index = getVendorCommandIndex();
  for (const item of index) {
    if (item.command.toLowerCase().startsWith(q)) {
      push(item);
      if (results.length >= limit) return results;
    }
  }

  // 4. Token-contains fallback if few prefix matches
  if (results.length < 3 && q.length >= 3) {
    for (const item of index) {
      if (item.command.toLowerCase().includes(q)) {
        push(item);
        if (results.length >= limit) return results;
      }
    }
  }

  return results;
}

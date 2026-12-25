/**
 * Field-engineer NIC IPv4 profile presets & cross-platform safe command builder
 * (Huawei/H3C/Cisco/Ruijie lab quick static IP switch & one-click DHCP restore).
 */

import { maskToPrefix, parseIpv4 } from './subnet.ts';

export interface NicIpProfile {
  id: string;
  name: string;
  note: string;
  mode: 'static' | 'dhcp';
  ip: string;
  mask: string;
  gateway: string;
  dns1: string;
  dns2: string;
  builtin?: boolean;
}

export const BUILTIN_IP_PROFILES: NicIpProfile[] = [
  {
    id: 'dhcp-auto',
    name: '一键恢复 DHCP 自动获取',
    note: '切回办公网/自动分配 IP 与 DNS',
    mode: 'dhcp',
    ip: '',
    mask: '',
    gateway: '',
    dns1: '',
    dns2: '',
    builtin: true,
  },
  {
    id: 'huawei-192-0',
    name: '华为 / 华三管理口 (192.168.0.x)',
    note: '对接默认管理 IP 192.168.0.1 / 0.254',
    mode: 'static',
    ip: '192.168.0.100',
    mask: '255.255.255.0',
    gateway: '192.168.0.1',
    dns1: '223.5.5.5',
    dns2: '',
    builtin: true,
  },
  {
    id: 'cisco-h3c-192-1',
    name: '思科 / 华三 / 常见网关 (192.168.1.x)',
    note: '对接默认管理 IP 192.168.1.1 / 1.254',
    mode: 'static',
    ip: '192.168.1.100',
    mask: '255.255.255.0',
    gateway: '192.168.1.1',
    dns1: '223.5.5.5',
    dns2: '119.29.29.29',
    builtin: true,
  },
  {
    id: 'ruijie-192-100',
    name: '锐捷 / 安防监控段 (192.168.100.x)',
    note: '机房带外 / 摄像头 / 锐捷交换机调试',
    mode: 'static',
    ip: '192.168.100.100',
    mask: '255.255.255.0',
    gateway: '192.168.100.1',
    dns1: '',
    dns2: '',
    builtin: true,
  },
  {
    id: 'oob-10-0',
    name: '机房带外网段 (10.0.0.x)',
    note: 'BMC / iDRAC / iLO / 核心带外口调试',
    mode: 'static',
    ip: '10.0.0.100',
    mask: '255.255.255.0',
    gateway: '10.0.0.1',
    dns1: '',
    dns2: '',
    builtin: true,
  },
];

export const SAFE_IFACE_RE = /^[A-Za-z0-9\u4e00-\u9fff][A-Za-z0-9\u4e00-\u9fff ._:-]{0,63}$/;

export function validateNicIpProfile(ifaceName: string, profile: NicIpProfile): string | null {
  const iface = ifaceName.trim();
  if (!iface || !SAFE_IFACE_RE.test(iface)) {
    return '网卡/网络服务名称格式无效（禁止特殊控制字符或以短横线开头）';
  }
  if (profile.mode === 'dhcp') return null;

  if (parseIpv4(profile.ip) === null) return `静态 IPv4 格式无效：${profile.ip}`;
  const maskInt = parseIpv4(profile.mask);
  if (maskInt === null || maskToPrefix(maskInt) === null) {
    return `子网掩码无效：${profile.mask}`;
  }
  if (profile.gateway.trim() && parseIpv4(profile.gateway) === null) {
    return `默认网关 IPv4 格式无效：${profile.gateway}`;
  }
  if (profile.dns1.trim() && parseIpv4(profile.dns1) === null) {
    return `主 DNS IPv4 格式无效：${profile.dns1}`;
  }
  if (profile.dns2.trim() && parseIpv4(profile.dns2) === null) {
    return `备 DNS IPv4 格式无效：${profile.dns2}`;
  }
  return null;
}

export interface OsIpSwitchCommands {
  windows: string;
  macos: string;
  linux: string;
}

/**
 * Generates equivalent copy-pasteable OS commands for Windows (netsh), macOS (networksetup),
 * and Linux (nmcli) with strict quoting.
 */
export function buildOsIpSwitchCommands(ifaceName: string, profile: NicIpProfile): OsIpSwitchCommands {
  const safeIface = ifaceName.trim().replace(/["'`$\\;|\r\n]/g, '') || 'Ethernet';
  const macService = safeIface === 'en0' ? 'Wi-Fi' : safeIface;

  if (profile.mode === 'dhcp') {
    return {
      windows: [
        `netsh interface ip set address name="${safeIface}" source=dhcp`,
        `netsh interface ip set dns name="${safeIface}" source=dhcp`,
      ].join('\n'),
      macos: [
        `sudo networksetup -setdhcp "${macService}"`,
        `sudo networksetup -setdnsservers "${macService}" Empty`,
      ].join('\n'),
      linux: `sudo nmcli con mod "${safeIface}" ipv4.method auto ipv4.addresses "" ipv4.gateway "" ipv4.dns "" && sudo nmcli con up "${safeIface}"`,
    };
  }

  const maskInt = parseIpv4(profile.mask);
  const prefix = maskInt !== null ? (maskToPrefix(maskInt) ?? 24) : 24;
  const gw = profile.gateway.trim();
  const dnsList = [profile.dns1.trim(), profile.dns2.trim()].filter(Boolean);

  const winLines = [
    gw
      ? `netsh interface ip set address name="${safeIface}" static ${profile.ip.trim()} ${profile.mask.trim()} ${gw}`
      : `netsh interface ip set address name="${safeIface}" static ${profile.ip.trim()} ${profile.mask.trim()}`,
  ];
  if (dnsList[0]) {
    winLines.push(`netsh interface ip set dns name="${safeIface}" static ${dnsList[0]}`);
  }
  if (dnsList[1]) {
    winLines.push(`netsh interface ip add dns name="${safeIface}" ${dnsList[1]} index=2`);
  }

  const macLines = [
    gw
      ? `sudo networksetup -setmanual "${macService}" ${profile.ip.trim()} ${profile.mask.trim()} ${gw}`
      : `sudo networksetup -setmanual "${macService}" ${profile.ip.trim()} ${profile.mask.trim()}`,
  ];
  if (dnsList.length > 0) {
    macLines.push(`sudo networksetup -setdnsservers "${macService}" ${dnsList.join(' ')}`);
  }

  const linuxParts = [
    `sudo nmcli con mod "${safeIface}" ipv4.method manual ipv4.addresses ${profile.ip.trim()}/${prefix}`,
  ];
  if (gw) linuxParts.push(`ipv4.gateway ${gw}`);
  if (dnsList.length > 0) linuxParts.push(`ipv4.dns "${dnsList.join(' ')}"`);
  const linuxCmd = `${linuxParts.join(' ')} && sudo nmcli con up "${safeIface}"`;

  return {
    windows: winLines.join('\n'),
    macos: macLines.join('\n'),
    linux: linuxCmd,
  };
}

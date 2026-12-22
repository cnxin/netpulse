import React, { useEffect, useMemo, useState } from 'react';
import { OUI_VENDORS } from '../../data/reference';
import { useApp } from '../../context/AppContext';
import { ipv4ToString, ipv6Compress, ipv6Expand, normalizeMac, parseIpv4, parseIpv6 } from '../../utils/subnet';
import { Copyable, PageHeader, Pill } from '../../components/ui';

export const ConverterPage: React.FC = () => {
  const { route } = useApp();
  const [ipIn, setIpIn] = useState('223.5.5.5');
  const [macIn, setMacIn] = useState('A4:83:E7:11:22:33');

  useEffect(() => {
    if (route.query) {
      if (normalizeMac(route.query)) setMacIn(route.query);
      else setIpIn(route.query);
    }
  }, [route.query]);

  const ipInfo = useMemo(() => {
    const s = ipIn.trim();
    if (!s) return null;
    if (/^\d+$/.test(s)) {
      const n = Number(s);
      if (n >= 0 && n <= 0xffffffff) return { kind: 'v4' as const, n: n >>> 0 };
    }
    if (/^0x[0-9a-fA-F]{1,8}$/.test(s)) {
      return { kind: 'v4' as const, n: parseInt(s, 16) >>> 0 };
    }
    const v4 = parseIpv4(s);
    if (v4 !== null) return { kind: 'v4' as const, n: v4 };
    const v6 = parseIpv6(s);
    if (v6 !== null) return { kind: 'v6' as const, n: v6 };
    return null;
  }, [ipIn]);

  const macInfo = useMemo(() => {
    const hex = normalizeMac(macIn);
    if (!hex) return null;
    const pairs = [0, 2, 4, 6, 8, 10].map((i) => hex.slice(i, i + 2));
    const oui = hex.slice(0, 6);
    const firstByte = parseInt(pairs[0], 16);
    const isLocal = (firstByte & 0x02) !== 0;
    const isMulticast = (firstByte & 0x01) !== 0;
    return {
      colonUpper: pairs.join(':'),
      colonLower: pairs.join(':').toLowerCase(),
      dash: pairs.join('-').toLowerCase(),
      huawei: `${hex.slice(0, 4)}-${hex.slice(4, 8)}-${hex.slice(8, 12)}`.toLowerCase(),
      cisco: `${hex.slice(0, 4)}.${hex.slice(4, 8)}.${hex.slice(8, 12)}`.toLowerCase(),
      plain: hex,
      oui,
      vendor: OUI_VENDORS[oui] ?? (isLocal ? '本地管理 / 随机隐私 MAC' : '离线库未收录'),
      isLocal,
      isMulticast,
    };
  }, [macIn]);

  return (
    <div className="stack">
      <PageHeader title="IP / MAC 格式换算" subtitle="IPv4 点分/整数/十六进制/二进制/IPv6 映射，MAC 格式互转与离线 OUI 厂商识别" back badge={<Pill tone="ok">纯离线</Pill>} />

      <div className="card">
        <label className="label">IP 地址换算（支持点分 IPv4、32 位无符号整数、0x 十六进制或 IPv6）</label>
        <input className="input mono" value={ipIn} onChange={(e) => setIpIn(e.target.value)} />
        {ipInfo?.kind === 'v4' && (
          <table className="np-table" style={{ marginTop: 10 }}>
            <tbody>
              <tr><td style={{ width: 180, color: 'var(--muted)' }}>点分十进制</td><td><Copyable value={ipv4ToString(ipInfo.n)} /></td></tr>
              <tr><td style={{ color: 'var(--muted)' }}>32 位整数</td><td><Copyable value={String(ipInfo.n)} /></td></tr>
              <tr><td style={{ color: 'var(--muted)' }}>十六进制</td><td><Copyable value={`0x${ipInfo.n.toString(16).toUpperCase().padStart(8, '0')}`} /></td></tr>
              <tr><td style={{ color: 'var(--muted)' }}>二进制</td><td><Copyable value={ipInfo.n.toString(2).padStart(32, '0').replace(/(.{8})(?=.)/g, '$1.')} /></td></tr>
              <tr><td style={{ color: 'var(--muted)' }}>IPv4 映射 IPv6</td><td><Copyable value={`::ffff:${ipv4ToString(ipInfo.n)}`} /></td></tr>
            </tbody>
          </table>
        )}
        {ipInfo?.kind === 'v6' && (
          <table className="np-table" style={{ marginTop: 10 }}>
            <tbody>
              <tr><td style={{ width: 180, color: 'var(--muted)' }}>压缩格式</td><td><Copyable value={ipv6Compress(ipInfo.n)} /></td></tr>
              <tr><td style={{ color: 'var(--muted)' }}>完整展开</td><td><Copyable value={ipv6Expand(ipInfo.n)} /></td></tr>
              <tr><td style={{ color: 'var(--muted)' }}>128 位整数</td><td><Copyable value={ipInfo.n.toString(10)} /></td></tr>
            </tbody>
          </table>
        )}
        {!ipInfo && <div style={{ color: 'var(--err)', fontSize: 12, marginTop: 8 }}>无法识别的 IP 格式</div>}
      </div>

      <div className="card">
        <label className="label">MAC 地址格式切换与离线 OUI 厂商查询</label>
        <input className="input mono" value={macIn} onChange={(e) => setMacIn(e.target.value)} />
        {macInfo ? (
          <table className="np-table" style={{ marginTop: 10 }}>
            <tbody>
              <tr>
                <td style={{ width: 180, color: 'var(--muted)' }}>OUI 厂商 ({macInfo.oui})</td>
                <td>
                  <strong style={{ marginRight: 8 }}>{macInfo.vendor}</strong>
                  <Pill tone={macInfo.isLocal ? 'warn' : 'ok'} sq>{macInfo.isLocal ? '本地/随机 MAC' : '全局唯一 OUI'}</Pill>{' '}
                  <Pill sq>{macInfo.isMulticast ? '组播' : '单播'}</Pill>
                </td>
              </tr>
              <tr><td style={{ color: 'var(--muted)' }}>冒号大写 (IEEE)</td><td><Copyable value={macInfo.colonUpper} /></td></tr>
              <tr><td style={{ color: 'var(--muted)' }}>冒号小写 (Linux)</td><td><Copyable value={macInfo.colonLower} /></td></tr>
              <tr><td style={{ color: 'var(--muted)' }}>短横线 (Windows)</td><td><Copyable value={macInfo.dash} /></td></tr>
              <tr><td style={{ color: 'var(--muted)' }}>华为 / 华三 (4-4-4 短横线)</td><td><Copyable value={macInfo.huawei} /></td></tr>
              <tr><td style={{ color: 'var(--muted)' }}>点分 (Cisco)</td><td><Copyable value={macInfo.cisco} /></td></tr>
              <tr><td style={{ color: 'var(--muted)' }}>无分隔符</td><td><Copyable value={macInfo.plain} /></td></tr>
            </tbody>
          </table>
        ) : <div style={{ color: 'var(--err)', fontSize: 12, marginTop: 8 }}>请输入 12 位十六进制 MAC 地址</div>}
      </div>
    </div>
  );
};

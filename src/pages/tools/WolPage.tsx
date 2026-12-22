import React, { useState } from 'react';
import { Plus, Power, RefreshCw, Trash2 } from 'lucide-react';
import { isTauriNative, nativeBridge, type WolResult } from '../../services/nativeBridge';
import { readStorage, writeStorage } from '../../utils/format';
import { Banner, Copyable, PageHeader, Pill } from '../../components/ui';

interface SavedHost {
  id: string;
  name: string;
  mac: string;
  broadcast: string;
  port: number;
}

const STORAGE_KEY = 'np_v3_wol_hosts';

export const WolPage: React.FC = () => {
  const native = isTauriNative();
  const [name, setName] = useState('');
  const [mac, setMac] = useState('0835-712e-4913');
  const [broadcast, setBroadcast] = useState('255.255.255.255');
  const [port, setPort] = useState('9');
  const [saved, setSaved] = useState<SavedHost[]>(() => readStorage(STORAGE_KEY, []));
  const [sending, setSending] = useState(false);
  const [result, setResult] = useState<WolResult | null>(null);
  const [error, setError] = useState<string | null>(null);

  const sendWol = async (m = mac, b = broadcast, p = Number(port) || 9) => {
    if (!native) return;
    setSending(true);
    setError(null);
    try {
      const res = await nativeBridge.wol(m.trim(), b.trim() || '255.255.255.255', p);
      setResult(res);
    } catch (e) {
      setResult(null);
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setSending(false);
    }
  };

  const addSaved = () => {
    if (!mac.trim()) return;
    const item: SavedHost = {
      id: `${Date.now()}`,
      name: name.trim() || mac.trim(),
      mac: mac.trim(),
      broadcast: broadcast.trim() || '255.255.255.255',
      port: Number(port) || 9,
    };
    const next = [item, ...saved].slice(0, 20);
    setSaved(next);
    writeStorage(STORAGE_KEY, next);
    setName('');
  };

  const removeSaved = (id: string) => {
    const next = saved.filter((s) => s.id !== id);
    setSaved(next);
    writeStorage(STORAGE_KEY, next);
  };

  return (
    <div className="stack">
      <PageHeader
        title="WOL 网络唤醒 (Wake-on-LAN)"
        subtitle="Rust 原生构造标准 102 字节 UDP 魔术包并广播唤醒目标主机，兼容冒号、横杠、点分及华为 0835-712e-4913 等任意 MAC 格式"
        back
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? 'Rust 原生' : '仅桌面端可用'}</Pill>}
      />

      {!native && <Banner tone="warn">浏览器无法发送 UDP 广播魔术包，请在 NetPulse v3.0 桌面端使用。</Banner>}

      <div className="card">
        <div className="row-wrap">
          <input
            className="input mono flex-1"
            value={mac}
            onChange={(e) => setMac(e.target.value)}
            placeholder="目标 MAC（如 AA:BB:CC:DD:EE:FF 或 0835-712e-4913）"
          />
          <input
            className="input mono"
            style={{ width: 170 }}
            value={broadcast}
            onChange={(e) => setBroadcast(e.target.value)}
            placeholder="广播地址 255.255.255.255"
          />
          <input
            className="input mono"
            style={{ width: 82 }}
            value={port}
            onChange={(e) => setPort(e.target.value.replace(/\D/g, '').slice(0, 5))}
            placeholder="9"
          />
          <button type="button" className="btn btn-cta" disabled={!native || sending} onClick={() => void sendWol()}>
            {sending ? <RefreshCw size={14} className="spin" /> : <Power size={14} />}
            发送唤醒包
          </button>
        </div>

        <div className="row-wrap" style={{ marginTop: 10 }}>
          <input
            className="input input-sm"
            style={{ width: 200 }}
            value={name}
            onChange={(e) => setName(e.target.value)}
            placeholder="设备备注名（如 机房 NAS）"
          />
          <button type="button" className="btn btn-sm btn-sq" onClick={addSaved}>
            <Plus size={13} /> 保存到常用主机
          </button>
        </div>
      </div>

      {error && <Banner tone="err">{error}</Banner>}

      {result && (
        <Banner tone="ok">
          <div>
            <strong>{result.message}</strong>
            <div className="mono" style={{ fontSize: 12, marginTop: 4 }}>
              目标 MAC：<Copyable value={result.macNormalized} /> · 载荷预览：{result.packetPreviewHex}
            </div>
          </div>
        </Banner>
      )}

      {saved.length > 0 && (
        <div className="card">
          <strong style={{ fontSize: 13.5, display: 'block', marginBottom: 10 }}>常用唤醒主机（{saved.length}）</strong>
          <div className="table-wrap">
            <table className="np-table">
              <thead>
                <tr>
                  <th>设备名</th>
                  <th>MAC 地址</th>
                  <th>广播目标</th>
                  <th>操作</th>
                </tr>
              </thead>
              <tbody>
                {saved.map((h) => (
                  <tr key={h.id}>
                    <td style={{ fontWeight: 600 }}>{h.name}</td>
                    <td className="mono">{h.mac}</td>
                    <td className="mono">{h.broadcast}:{h.port}</td>
                    <td>
                      <div className="row" style={{ gap: 6 }}>
                        <button type="button" className="btn btn-sm btn-cta" disabled={!native || sending} onClick={() => void sendWol(h.mac, h.broadcast, h.port)}>
                          <Power size={12} /> 唤醒
                        </button>
                        <button type="button" className="icon-btn" style={{ width: 28, height: 28 }} onClick={() => removeSaved(h.id)} aria-label="删除">
                          <Trash2 size={13} />
                        </button>
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}
    </div>
  );
};

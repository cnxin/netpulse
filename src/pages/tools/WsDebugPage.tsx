import React, { useEffect, useRef, useState } from 'react';
import { Plug, Send, Trash2, Unplug } from 'lucide-react';
import { bytesToHex, hexToBytes } from '../../utils/crypto';
import { Banner, PageHeader, Pill } from '../../components/ui';

interface WsLog {
  id: number;
  dir: 'tx' | 'rx' | 'sys';
  time: string;
  text: string;
}

export const WsDebugPage: React.FC = () => {
  const [url, setUrl] = useState('wss://echo.websocket.events');
  const [state, setState] = useState<'closed' | 'connecting' | 'open'>('closed');
  const [hexMode, setHexMode] = useState(false);
  const [draft, setDraft] = useState('{"ping":"netpulse"}');
  const [logs, setLogs] = useState<WsLog[]>([]);
  const wsRef = useRef<WebSocket | null>(null);
  const seqRef = useRef(0);

  const pushLog = (dir: WsLog['dir'], text: string) => {
    setLogs((prev) => [...prev.slice(-199), { id: ++seqRef.current, dir, time: new Date().toLocaleTimeString('zh-CN', { hour12: false }), text }]);
  };

  useEffect(() => () => wsRef.current?.close(), []);

  const disconnect = () => {
    wsRef.current?.close();
    wsRef.current = null;
    setState('closed');
  };

  const connect = () => {
    disconnect();
    const u = url.trim();
    if (!/^wss?:\/\//i.test(u)) {
      pushLog('sys', '地址必须以 wss:// 或 ws:// 开头');
      return;
    }
    setState('connecting');
    pushLog('sys', `正在连接 ${u} ...`);
    try {
      const ws = new WebSocket(u);
      ws.binaryType = 'arraybuffer';
      wsRef.current = ws;
      ws.onopen = () => { setState('open'); pushLog('sys', '连接已建立'); };
      ws.onmessage = (ev) => {
        if (ev.data instanceof ArrayBuffer) {
          pushLog('rx', `[BIN ${ev.data.byteLength}B] ${bytesToHex(new Uint8Array(ev.data))}`);
        } else {
          pushLog('rx', String(ev.data));
        }
      };
      ws.onerror = () => pushLog('sys', '连接出错（可能是服务端不可达、TLS 证书错误或被混合内容策略拦截）');
      ws.onclose = (ev) => {
        setState('closed');
        pushLog('sys', `连接已关闭 (code=${ev.code}${ev.reason ? `, reason=${ev.reason}` : ''})`);
      };
    } catch (err) {
      setState('closed');
      pushLog('sys', `无法创建 WebSocket：${err instanceof Error ? err.message : String(err)}`);
    }
  };

  const send = () => {
    const ws = wsRef.current;
    if (!ws || ws.readyState !== WebSocket.OPEN) return;
    try {
      if (hexMode) {
        const bytes = hexToBytes(draft);
        ws.send(bytes);
        pushLog('tx', `[HEX ${bytes.length}B] ${bytesToHex(bytes)}`);
      } else {
        ws.send(draft);
        pushLog('tx', draft);
      }
    } catch (err) {
      pushLog('sys', err instanceof Error ? err.message : '发送失败');
    }
  };

  return (
    <div className="stack">
      <PageHeader
        title="WebSocket 调试助手"
        subtitle="由访客浏览器直连 wss:// / ws:// 服务端，支持 UTF-8 文本与 Hex 二进制帧收发"
        back
        badge={<Pill tone={state === 'open' ? 'ok' : state === 'connecting' ? 'warn' : 'neutral'}>{state === 'open' ? '已连接' : state === 'connecting' ? '连接中' : '未连接'}</Pill>}
      />

      <div className="card">
        <div className="row-wrap">
          <input className="input mono flex-1" value={url} onChange={(e) => setUrl(e.target.value)} disabled={state !== 'closed'} placeholder="wss://example.com/ws" />
          <button type="button" className={`btn${state !== 'closed' ? ' btn-danger' : ' btn-cta'}`} onClick={state !== 'closed' ? disconnect : connect}>
            {state !== 'closed' ? <Unplug size={14} /> : <Plug size={14} />}
            {state !== 'closed' ? '断开' : '连接'}
          </button>
        </div>
        <div className="row-wrap" style={{ marginTop: 10 }}>
          <div className="seg">
            <button type="button" className={`seg-btn${!hexMode ? ' active' : ''}`} onClick={() => setHexMode(false)}>UTF-8 文本</button>
            <button type="button" className={`seg-btn${hexMode ? ' active' : ''}`} onClick={() => setHexMode(true)}>Hex 二进制</button>
          </div>
          <input className="input mono flex-1" value={draft} onChange={(e) => setDraft(e.target.value)} onKeyDown={(e) => { if (e.key === 'Enter' && state === 'open') send(); }} placeholder={hexMode ? '例如 48 65 6c 6c 6f' : '输入要发送的消息'} />
          <button type="button" className="btn btn-sq" onClick={send} disabled={state !== 'open'}>
            <Send size={13} /> 发送
          </button>
        </div>
      </div>

      <Banner tone="accent">
        提示：在 HTTPS 页面下仅能连接 <span className="mono">wss://</span>（或本机 <span className="mono">ws://127.0.0.1</span>）。如需原始 TCP / UDP Socket 收发调试，请使用 NetPulse 客户端。
      </Banner>

      <div className="card">
        <div className="row" style={{ justifyContent: 'space-between', marginBottom: 8 }}>
          <strong style={{ fontSize: 13 }}>收发日志 ({logs.length})</strong>
          {logs.length > 0 && <button type="button" className="btn btn-sm btn-sq" onClick={() => setLogs([])}><Trash2 size={13} /> 清空</button>}
        </div>
        <div className="code-block" style={{ minHeight: 220, maxHeight: 420 }}>
          {logs.length === 0 ? '暂无消息日志' : logs.map((l) => (
            <div key={l.id} style={{ color: l.dir === 'tx' ? 'var(--accent)' : l.dir === 'rx' ? 'var(--ok)' : 'var(--muted)' }}>
              [{l.time}] {l.dir === 'tx' ? '→ TX ' : l.dir === 'rx' ? '← RX ' : '• SYS'} {l.text}
            </div>
          ))}
        </div>
      </div>
    </div>
  );
};

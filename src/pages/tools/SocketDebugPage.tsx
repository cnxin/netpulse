import React, { useState } from 'react';
import { RefreshCw, Send, Trash2 } from 'lucide-react';
import {
  isTauriNative,
  nativeBridge,
  type SocketExchangeResult,
} from '../../services/nativeBridge';
import { Banner, CopyButton, PageHeader, Pill } from '../../components/ui';

interface ExchangeLog {
  id: string;
  time: string;
  sentPreview: string;
  result: SocketExchangeResult;
}

const TEMPLATES: Array<{
  label: string;
  protocol: 'tcp' | 'tls' | 'udp';
  host: string;
  port: string;
  payload: string;
  isHex: boolean;
  ending: 'none' | 'lf' | 'crlf';
}> = [
  {
    label: 'HTTP HEAD',
    protocol: 'tcp',
    host: 'example.com',
    port: '80',
    payload: 'HEAD / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n',
    isHex: false,
    ending: 'crlf',
  },
  {
    label: 'HTTPS HEAD (TLS)',
    protocol: 'tls',
    host: 'example.com',
    port: '443',
    payload: 'HEAD / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n',
    isHex: false,
    ending: 'crlf',
  },
  {
    label: 'Redis PING',
    protocol: 'tcp',
    host: '127.0.0.1',
    port: '6379',
    payload: '*1\r\n$4\r\nPING',
    isHex: false,
    ending: 'crlf',
  },
  {
    label: 'SMTP Banner',
    protocol: 'tcp',
    host: 'smtp.qq.com',
    port: '25',
    payload: 'EHLO netpulse.local',
    isHex: false,
    ending: 'crlf',
  },
  {
    label: 'UDP DNS 查询 (Hex)',
    protocol: 'udp',
    host: '223.5.5.5',
    port: '53',
    payload: '12 34 01 00 00 01 00 00 00 00 00 00 07 65 78 61 6d 70 6c 65 03 63 6f 6d 00 00 01 00 01',
    isHex: true,
    ending: 'none',
  },
];

export const SocketDebugPage: React.FC = () => {
  const native = isTauriNative();
  const [protocol, setProtocol] = useState<'tcp' | 'tls' | 'udp'>('tcp');
  const [host, setHost] = useState('example.com');
  const [port, setPort] = useState('80');
  const [sni, setSni] = useState('');
  const [payload, setPayload] = useState('HEAD / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n');
  const [payloadIsHex, setPayloadIsHex] = useState(false);
  const [lineEnding, setLineEnding] = useState<'none' | 'lf' | 'crlf'>('crlf');
  const [viewMode, setViewMode] = useState<'text' | 'hex'>('text');
  const [sending, setSending] = useState(false);
  const [logs, setLogs] = useState<ExchangeLog[]>([]);
  const [error, setError] = useState<string | null>(null);

  const applyTemplate = (t: (typeof TEMPLATES)[number]) => {
    setProtocol(t.protocol);
    setHost(t.host);
    setPort(t.port);
    setPayload(t.payload);
    setPayloadIsHex(t.isHex);
    setLineEnding(t.ending);
    if (t.isHex) setViewMode('hex');
  };

  const send = async () => {
    if (!native || !host.trim()) return;
    setSending(true);
    setError(null);
    try {
      const res = await nativeBridge.socketExchange({
        protocol,
        host: host.trim(),
        port: Number(port) || 80,
        payload,
        payloadIsHex,
        lineEnding,
        timeoutMs: 3500,
        sni: protocol === 'tls' && sni.trim() ? sni.trim() : undefined,
      });
      setLogs((prev) => [
        {
          id: `${Date.now()}`,
          time: new Date().toLocaleTimeString('zh-CN', { hour12: false }),
          sentPreview: payload.slice(0, 80) || '(仅连接接收 Banner)',
          result: res,
        },
        ...prev.slice(0, 19),
      ]);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setSending(false);
    }
  };

  return (
    <div className="stack">
      <PageHeader
        title="Socket 调试助手 (TCP / TLS / UDP)"
        subtitle="TCP / TLS / UDP 套接字原始报文收发，支持 UTF-8 / Hex 十六进制模式、换行符控制与常用协议模板"
        back
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? '本地直连' : '仅桌面端可用'}</Pill>}
      />

      {!native && <Banner tone="warn">浏览器无法创建原始 TCP / TLS / UDP 套接字，请在 NetPulse v3.0 桌面端使用。</Banner>}

      <div className="card">
        <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 10 }}>
          <div className="seg">
            {(['tcp', 'tls', 'udp'] as const).map((p) => (
              <button key={p} type="button" className={`seg-btn${protocol === p ? ' active' : ''}`} onClick={() => setProtocol(p)}>
                {p.toUpperCase()}
              </button>
            ))}
          </div>
          <div className="row-wrap" style={{ fontSize: 12 }}>
            <span style={{ color: 'var(--muted)' }}>报文模板：</span>
            {TEMPLATES.map((t) => (
              <button key={t.label} type="button" className="chip" onClick={() => applyTemplate(t)}>{t.label}</button>
            ))}
          </div>
        </div>

        <div className="row-wrap" style={{ marginBottom: 10 }}>
          <input className="input mono flex-1" value={host} onChange={(e) => setHost(e.target.value)} placeholder="目标主机或 IP" />
          <input className="input mono" style={{ width: 92 }} value={port} onChange={(e) => setPort(e.target.value.replace(/\D/g, '').slice(0, 5))} placeholder="端口" />
          {protocol === 'tls' && (
            <input className="input mono" style={{ width: 170 }} value={sni} onChange={(e) => setSni(e.target.value)} placeholder="自定义 SNI（可选）" />
          )}
          <button type="button" className="btn btn-cta" disabled={!native || sending} onClick={() => void send()}>
            {sending ? <RefreshCw size={14} className="spin" /> : <Send size={14} />}
            发送并接收
          </button>
        </div>

        <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 8 }}>
          <div className="row-wrap">
            <div className="seg">
              <button type="button" className={`seg-btn${!payloadIsHex ? ' active' : ''}`} onClick={() => setPayloadIsHex(false)}>UTF-8 文本</button>
              <button type="button" className={`seg-btn${payloadIsHex ? ' active' : ''}`} onClick={() => setPayloadIsHex(true)}>Hex 十六进制</button>
            </div>
            {!payloadIsHex && (
              <select className="select select-sm" value={lineEnding} onChange={(e) => setLineEnding(e.target.value as 'none' | 'lf' | 'crlf')}>
                <option value="none">不附加换行</option>
                <option value="lf">末尾附加 LF (\n)</option>
                <option value="crlf">末尾附加 CRLF (\r\n)</option>
              </select>
            )}
          </div>
          <div className="seg">
            <button type="button" className={`seg-btn${viewMode === 'text' ? ' active' : ''}`} onClick={() => setViewMode('text')}>响应：文本</button>
            <button type="button" className={`seg-btn${viewMode === 'hex' ? ' active' : ''}`} onClick={() => setViewMode('hex')}>响应：Hex Dump</button>
          </div>
        </div>

        <textarea
          className="textarea mono"
          style={{ minHeight: 110 }}
          value={payload}
          onChange={(e) => setPayload(e.target.value)}
          placeholder={payloadIsHex ? '输入十六进制字节，如 48 65 6C 6C 6F（留空则仅接收服务端 Banner）' : '输入要发送的文本报文（留空则仅连接读取 Banner）'}
        />
      </div>

      {error && <Banner tone="err">{error}</Banner>}

      {logs.length > 0 && (
        <div className="stack">
          <div className="row" style={{ justifyContent: 'space-between' }}>
            <strong style={{ fontSize: 13.5 }}>收发记录（{logs.length}）</strong>
            <button type="button" className="btn btn-sm btn-sq" onClick={() => setLogs([])}>
              <Trash2 size={13} /> 清空
            </button>
          </div>
          {logs.map((item) => {
            const out = viewMode === 'hex' ? item.result.hex : item.result.text;
            return (
              <div key={item.id} className="card">
                <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 8 }}>
                  <div className="row-wrap" style={{ gap: 6 }}>
                    <Pill tone="accent" sq mono>{item.result.protocol}</Pill>
                    <span className="mono" style={{ fontWeight: 600 }}>{item.result.remoteAddr}</span>
                    <Pill sq mono>建连 {item.result.connectMs} ms</Pill>
                    <Pill sq mono>RTT {item.result.rttMs} ms</Pill>
                    <Pill tone="ok" sq mono>发 {item.result.bytesSent}B / 收 {item.result.bytesReceived}B</Pill>
                  </div>
                  <div className="row" style={{ gap: 8 }}>
                    <span className="mono" style={{ fontSize: 11.5, color: 'var(--muted)' }}>{item.time}</span>
                    <CopyButton text={out} label="复制响应" />
                  </div>
                </div>
                <pre className="code-block" style={{ maxHeight: 280 }}>
                  {out || '(服务端未返回数据或读取超时)'}
                </pre>
              </div>
            );
          })}
        </div>
      )}
    </div>
  );
};

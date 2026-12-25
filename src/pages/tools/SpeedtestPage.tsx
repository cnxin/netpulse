import React, { useRef, useState } from 'react';
import { Play, Square } from 'lucide-react';
import { NumberFlowGroup } from '@number-flow/react';
import { formatBytes } from '../../utils/format';
import { Banner, PageHeader, Pill, StatBox } from '../../components/ui';
import { AnimatedNumber } from '../../components/AnimatedNumber';

const PRESET_NODES = [
  { label: 'Cloudflare 边缘测速 (10 MB)', url: 'https://speed.cloudflare.com/__down?bytes=10000000', pingUrl: 'https://speed.cloudflare.com/__down?bytes=0' },
  { label: 'Cloudflare 边缘测速 (25 MB)', url: 'https://speed.cloudflare.com/__down?bytes=25000000', pingUrl: 'https://speed.cloudflare.com/__down?bytes=0' },
];

export const SpeedtestPage: React.FC = () => {
  const [nodeIdx, setNodeIdx] = useState(0);
  const [customUrl, setCustomUrl] = useState('');
  const [running, setRunning] = useState(false);
  const [stage, setStage] = useState('');
  const [rtt, setRtt] = useState<number | null>(null);
  const [jitter, setJitter] = useState<number | null>(null);
  const [mbps, setMbps] = useState<number | null>(null);
  const [loaded, setLoaded] = useState(0);
  const [error, setError] = useState<string | null>(null);
  const ctrlRef = useRef<AbortController | null>(null);

  const stop = () => {
    ctrlRef.current?.abort();
    ctrlRef.current = null;
    setRunning(false);
    setStage('已停止');
  };

  const start = async () => {
    setError(null);
    setRtt(null);
    setJitter(null);
    setMbps(null);
    setLoaded(0);
    setRunning(true);
    const ctrl = new AbortController();
    ctrlRef.current = ctrl;

    const dlUrl = customUrl.trim() || PRESET_NODES[nodeIdx].url;
    const pingUrl = customUrl.trim() || PRESET_NODES[nodeIdx].pingUrl;

    try {
      setStage('正在测量延迟与抖动（4 次）...');
      const rtts: number[] = [];
      for (let i = 0; i < 4; i++) {
        const sep = pingUrl.includes('?') ? '&' : '?';
        const t0 = performance.now();
        await fetch(`${pingUrl}${sep}_t=${Date.now()}_${i}`, { mode: customUrl.trim() ? 'no-cors' : 'cors', cache: 'no-store', signal: ctrl.signal });
        rtts.push(performance.now() - t0);
      }
      const avg = rtts.reduce((a, b) => a + b, 0) / rtts.length;
      const sd = Math.sqrt(rtts.reduce((acc, v) => acc + (v - avg) ** 2, 0) / rtts.length);
      setRtt(avg);
      setJitter(sd);

      setStage('正在下载测速...');
      const sep = dlUrl.includes('?') ? '&' : '?';
      const t0 = performance.now();
      const res = await fetch(`${dlUrl}${sep}_t=${Date.now()}`, { cache: 'no-store', signal: ctrl.signal });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      let bytes = 0;
      let lastUi = 0;
      if (res.body) {
        const reader = res.body.getReader();
        while (true) {
          const { done, value } = await reader.read();
          if (done) break;
          bytes += value.byteLength;
          const now = performance.now();
          if (now - lastUi >= 120) {
            lastUi = now;
            setLoaded(bytes);
            const sec = (now - t0) / 1000;
            if (sec > 0.08) setMbps((bytes * 8) / sec / 1_000_000);
          }
        }
      } else {
        const buf = await res.arrayBuffer();
        bytes = buf.byteLength;
      }
      setLoaded(bytes);
      const totalSec = Math.max(0.05, (performance.now() - t0) / 1000);
      setMbps((bytes * 8) / totalSec / 1_000_000);
      setStage('测速完成');
    } catch (err) {
      if (!(err instanceof DOMException && err.name === 'AbortError')) {
        setError('测速失败：节点不可达或不支持浏览器 CORS 读取流（可尝试自定义允许 CORS 的 HTTPS 测速文件）。');
        setStage('');
      }
    } finally {
      ctrlRef.current = null;
      setRunning(false);
    }
  };

  return (
    <div className="stack">
      <PageHeader
        title="轻量公网测速"
        subtitle="无广告、无跟踪；基于支持 CORS 的边缘节点测量访客本机延迟、抖动与单流下载速率"
        back
        badge={<Pill tone="ok">访客本机</Pill>}
      />

      <div className="card">
        <div className="grid-2">
          <div>
            <label className="label">预设测速节点</label>
            <select className="select" value={nodeIdx} onChange={(e) => setNodeIdx(Number(e.target.value))} disabled={Boolean(customUrl.trim()) || running}>
              {PRESET_NODES.map((n, i) => <option key={n.label} value={i}>{n.label}</option>)}
            </select>
          </div>
          <div>
            <label className="label">或自定义 HTTPS 测速 URL（需支持 CORS）</label>
            <input className="input mono" value={customUrl} onChange={(e) => setCustomUrl(e.target.value)} disabled={running} placeholder="留空使用左侧预设节点" />
          </div>
        </div>
        <div className="row-wrap" style={{ marginTop: 12, justifyContent: 'space-between' }}>
          <span style={{ fontSize: 12.5, color: 'var(--muted)' }}>{stage || '点击「开始测速」发起下载测试'}</span>
          <button type="button" className={`btn${running ? ' btn-danger' : ' btn-cta'}`} onClick={running ? stop : () => void start()}>
            {running ? <Square size={14} /> : <Play size={14} />}
            {running ? '停止测速' : '开始测速'}
          </button>
        </div>
      </div>

      {error && <Banner tone="err">{error}</Banner>}

      <NumberFlowGroup>
        <div className="stat-grid">
          <StatBox
            label="下载速率 (Mbps)"
            value={<AnimatedNumber value={mbps} format={{ minimumFractionDigits: 1, maximumFractionDigits: 1 }} />}
            tone={mbps !== null ? 'ok' : undefined}
          />
          <StatBox
            label="换算 (MB/s)"
            value={<AnimatedNumber value={mbps !== null ? mbps / 8 : null} format={{ minimumFractionDigits: 2, maximumFractionDigits: 2 }} />}
          />
          <StatBox
            label="平均延迟 (ms)"
            value={<AnimatedNumber value={rtt} format={{ minimumFractionDigits: 1, maximumFractionDigits: 1 }} />}
            tone={rtt !== null ? 'accent' : undefined}
          />
          <StatBox
            label="抖动 (ms)"
            value={<AnimatedNumber value={jitter} format={{ minimumFractionDigits: 1, maximumFractionDigits: 1 }} />}
          />
          <StatBox label="已下载" value={formatBytes(loaded)} />
        </div>
      </NumberFlowGroup>

      <Banner tone="accent">
        提示：Cloudflare 边缘节点反映的是国际/边缘线路单流吞吐，国内宽带建议搭配自定义国内 CORS 节点或使用 NetPulse 客户端（支持自定义多线程与局域网 TCP 双端互测）。
      </Banner>
    </div>
  );
};

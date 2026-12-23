import React, { useMemo, useState } from 'react';
import { formatConfig, parseConfig, parseCron, type ConfigFormat } from '../../utils/neteng';
import { Banner, CopyButton, PageHeader, Pill } from '../../components/ui';

const CRON_PRESETS = [
  { label: '每 5 分钟', expr: '*/5 * * * *' },
  { label: '每小时整点', expr: '0 * * * *' },
  { label: '每天凌晨 3 点', expr: '0 3 * * *' },
  { label: '工作日 9–18 点每 15 分', expr: '*/15 9-18 * * 1-5' },
  { label: '每周日 02:30', expr: '30 2 * * 0' },
  { label: '每月 1 号 0 点', expr: '0 0 1 * *' },
];

const SAMPLE_YAML = `network:
  version: 2
  ethernets:
    eth0:
      dhcp4: false
      addresses: [10.0.0.10/24]
      mtu: 1500`;

const WEEKDAYS = ['日', '一', '二', '三', '四', '五', '六'];

function fmtLocal(d: Date): string {
  const p = (n: number) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}`;
}

export const OpsCalcPage: React.FC = () => {
  const [tab, setTab] = useState<'cron' | 'convert'>('cron');
  const [cronExpr, setCronExpr] = useState('*/15 9-18 * * 1-5');
  const [srcFmt, setSrcFmt] = useState<ConfigFormat>('yaml');
  const [dstFmt, setDstFmt] = useState<ConfigFormat>('json');
  const [srcText, setSrcText] = useState(SAMPLE_YAML);

  const cron = useMemo(() => parseCron(cronExpr, 10), [cronExpr]);

  const converted = useMemo(() => {
    try {
      const parsed = parseConfig(srcText, srcFmt);
      return { out: formatConfig(parsed, dstFmt), error: null as string | null };
    } catch (e) {
      return { out: '', error: e instanceof Error ? e.message : String(e) };
    }
  }, [srcText, srcFmt, dstFmt]);

  return (
    <div className="stack">
      <PageHeader
        title="Cron 与配置格式互转"
        subtitle="5 段 Cron 表达式解析与未来 10 次触发预览，以及 JSON / YAML / TOML 离线校验互转"
        back
        badge={<Pill tone="ok">纯离线</Pill>}
      />

      <div>
        <div className="seg">
          <button type="button" className={`seg-btn${tab === 'cron' ? ' active' : ''}`} onClick={() => setTab('cron')}>
            Cron 表达式
          </button>
          <button type="button" className={`seg-btn${tab === 'convert' ? ' active' : ''}`} onClick={() => setTab('convert')}>
            JSON / YAML / TOML
          </button>
        </div>
      </div>

      {tab === 'cron' ? (
        <>
          <div className="card">
            <label className="label">输入 5 段 Cron（分 时 日 月 周，支持 @daily / @hourly / MON-FRI / JAN-DEC）</label>
            <input
              className="input mono"
              style={{ fontSize: 15, fontWeight: 600 }}
              value={cronExpr}
              onChange={(e) => setCronExpr(e.target.value)}
            />
            <div className="row-wrap" style={{ marginTop: 10, gap: 6 }}>
              {CRON_PRESETS.map((p) => (
                <button
                  key={p.expr}
                  type="button"
                  className={`chip${cronExpr.trim() === p.expr ? ' active' : ''}`}
                  onClick={() => setCronExpr(p.expr)}
                >
                  {p.label}
                </button>
              ))}
            </div>
          </div>

          {cron.error ? (
            <Banner tone="err">{cron.error}</Banner>
          ) : (
            <>
              <Banner tone="ok">
                <strong>中文释义：</strong>
                {cron.summary}
              </Banner>
              <div className="card card-tight">
                <div style={{ padding: '12px 14px', fontWeight: 700, fontSize: 13.5, borderBottom: '1px solid var(--border)' }}>
                  未来 {cron.nextRuns.length} 次触发时间（本地时区）
                </div>
                <div className="table-wrap">
                  <table className="np-table">
                    <tbody>
                      {cron.nextRuns.map((d, i) => (
                        <tr key={d.getTime()}>
                          <td className="mono" style={{ width: 48, color: 'var(--muted)' }}>#{i + 1}</td>
                          <td className="mono" style={{ fontWeight: 600 }}>{fmtLocal(d)}</td>
                          <td><Pill sq>周{WEEKDAYS[d.getDay()]}</Pill></td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </div>
            </>
          )}
        </>
      ) : (
        <div className="card">
          <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 12, gap: 8 }}>
            <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
              <select className="select select-sm" style={{ width: 108 }} value={srcFmt} onChange={(e) => setSrcFmt(e.target.value as ConfigFormat)}>
                <option value="yaml">YAML</option>
                <option value="json">JSON</option>
                <option value="toml">TOML</option>
              </select>
              <span style={{ color: 'var(--muted)' }}>→</span>
              <select className="select select-sm" style={{ width: 108 }} value={dstFmt} onChange={(e) => setDstFmt(e.target.value as ConfigFormat)}>
                <option value="json">JSON</option>
                <option value="yaml">YAML</option>
                <option value="toml">TOML</option>
              </select>
              <button
                type="button"
                className="btn btn-sm btn-sq"
                onClick={() => {
                  if (converted.out) {
                    setSrcText(converted.out);
                    setSrcFmt(dstFmt);
                    setDstFmt(srcFmt);
                  }
                }}
              >
                反向互换
              </button>
            </div>
            {converted.out && <CopyButton text={converted.out} label="复制结果" toastMsg="已复制转换结果" />}
          </div>

          <div className="grid-2">
            <div>
              <label className="label">输入 ({srcFmt.toUpperCase()})</label>
              <textarea
                className="textarea mono"
                rows={13}
                value={srcText}
                onChange={(e) => setSrcText(e.target.value)}
              />
            </div>
            <div>
              <label className="label">输出 ({dstFmt.toUpperCase()})</label>
              {converted.error ? (
                <Banner tone="err">{converted.error}</Banner>
              ) : (
                <pre className="code-block mono" style={{ minHeight: 274, margin: 0, overflow: 'auto' }}>
                  {converted.out || '—'}
                </pre>
              )}
            </div>
          </div>
        </div>
      )}
    </div>
  );
};

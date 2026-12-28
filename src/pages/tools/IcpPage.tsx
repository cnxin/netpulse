import React, { useState } from 'react';
import { ChevronDown, ChevronRight, Download, ExternalLink, RefreshCw, Search, SlidersHorizontal } from 'lucide-react';
import { isTauriNative, nativeBridge, type NativeIcpRecord } from '../../services/nativeBridge';
import { fetchWithTimeout } from '../../utils/network';
import { copyText, readStorage, writeStorage } from '../../utils/format';
import { Banner, Copyable, PageHeader, Pill } from '../../components/ui';
import { useApp } from '../../context/AppContext';

const DEFAULT_API = 'https://uapis.cn/api/v1/network/icp?domain={domain}';
const API_KEY = 'np_web_icp_api';

function csvCell(v: string | null | undefined): string {
  const s = v ?? '';
  return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
}

export const IcpPage: React.FC = () => {
  const { toast } = useApp();
  const native = isTauriNative();
  const [input, setInput] = useState('baidu.com');
  const [customApi, setCustomApi] = useState(() => readStorage(API_KEY, ''));
  const [authHeader, setAuthHeader] = useState('');
  const [showAdvanced, setShowAdvanced] = useState(() => Boolean(readStorage(API_KEY, '').trim()));
  const [loading, setLoading] = useState(false);
  const [records, setRecords] = useState<NativeIcpRecord[]>([]);

  const domains = input
    .split(/[\r\n,，;；]+/)
    .map((s) => s.trim())
    .filter(Boolean)
    .slice(0, 20);
  const firstClean = (domains[0] ?? '').replace(/^https?:\/\//i, '').split(/[/?#:]/)[0];

  const lookupOneBrowser = async (q: string): Promise<NativeIcpRecord> => {
    const clean = q.replace(/^https?:\/\//i, '').split(/[/?#:]/)[0].replace(/^www\./i, '');
    const tmpl = customApi.trim() || DEFAULT_API;
    const url = tmpl.includes('{domain}')
      ? tmpl.replaceAll('{domain}', encodeURIComponent(clean))
      : `${tmpl}${encodeURIComponent(clean)}`;
    try {
      const res = await fetchWithTimeout(url, { cache: 'no-store' }, 6500);
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const m = (await res.json()) as Record<string, unknown>;
      const data = (m.data && typeof m.data === 'object' ? m.data : m) as Record<string, unknown>;
      const licence = data.serviceLicence ?? data.icp ?? data.mainLicence ?? data.licence;
      const unit = data.unitName ?? data.organizer ?? data.owner;
      const found = Boolean(licence || unit);
      return {
        query: q,
        domain: clean,
        found,
        unitName: unit ? String(unit) : null,
        natureName: data.natureName ? String(data.natureName) : data.nature ? String(data.nature) : null,
        mainLicence: data.mainLicence ? String(data.mainLicence) : null,
        serviceLicence: licence ? String(licence) : null,
        serviceName: data.serviceName ? String(data.serviceName) : data.siteName ? String(data.siteName) : null,
        updateTime: data.updateRecordTime ? String(data.updateRecordTime) : null,
        limitAccess: data.limitAccess ? String(data.limitAccess) : null,
        source: '浏览器直连',
        error: found ? null : String(m.msg ?? m.message ?? '未查到备案信息或域名未备案'),
      };
    } catch {
      return {
        query: q,
        domain: clean,
        found: false,
        unitName: null,
        natureName: null,
        mainLicence: null,
        serviceLicence: null,
        serviceName: null,
        updateTime: null,
        limitAccess: null,
        source: '浏览器直连',
        error: '浏览器直连被上游 CORS 策略拦截，请使用 NetPulse 客户端（无 CORS 限制）或点击下方官网直达核验。',
      };
    }
  };

  const run = async () => {
    if (domains.length === 0) return;
    setLoading(true);
    setRecords([]);
    const out: NativeIcpRecord[] = [];
    for (const q of domains) {
      if (native) {
        try {
          const rec = await nativeBridge.icpLookup({
            query: q,
            apiUrlTemplate: customApi.trim() || undefined,
            authHeader: authHeader.trim() || undefined,
          });
          out.push(rec);
        } catch (e) {
          out.push({
            query: q,
            domain: q,
            found: false,
            unitName: null,
            natureName: null,
            mainLicence: null,
            serviceLicence: null,
            serviceName: null,
            updateTime: null,
            limitAccess: null,
            source: '本地直连',
            error: e instanceof Error ? e.message : String(e),
          });
        }
      } else {
        out.push(await lookupOneBrowser(q));
      }
      setRecords([...out]);
    }
    setLoading(false);
  };

  const exportCsv = async () => {
    if (records.length === 0) return;
    const lines = [
      '域名,是否备案,备案号,主体备案号,主办单位,单位性质,网站/服务名,审核日期,来源,说明',
      ...records.map((r) =>
        [
          r.domain,
          r.found ? '已备案' : '未查到',
          r.serviceLicence,
          r.mainLicence,
          r.unitName,
          r.natureName,
          r.serviceName,
          r.updateTime,
          r.source,
          r.error,
        ]
          .map(csvCell)
          .join(','),
      ),
    ];
    const ok = await copyText(lines.join('\n'));
    toast(ok ? '已复制 ICP 备案查询 CSV 结果' : '复制失败');
  };

  const links = [
    { name: '工信部政务服务平台（权威）', url: 'https://beian.miit.gov.cn/' },
    { name: '站长之家备案查询', url: firstClean ? `https://icp.chinaz.com/${encodeURIComponent(firstClean)}` : 'https://icp.chinaz.com/' },
    { name: 'BeianX 备案查询', url: firstClean ? `https://www.beianx.cn/search/${encodeURIComponent(firstClean)}` : 'https://www.beianx.cn/' },
    { name: '爱站网备案查询', url: firstClean ? `https://icp.aizhan.com/${encodeURIComponent(firstClean)}/` : 'https://icp.aizhan.com/' },
  ];

  return (
    <div className="stack">
      <PageHeader
        title="ICP 备案查询"
        subtitle="直连免 Key 公开接口（绕开浏览器 CORS 限制，自动跟随系统代理），支持单条与批量核验及 CSV 导出"
        badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? '联网 · 无 CORS' : '浏览器模式'}</Pill>}
        back
      />

      <div className="card">
        <label className="field-label">输入主域名（支持换行或逗号分隔批量查询，最多 20 个）</label>
        <div className="mobile-stack-row">
          <textarea
            className="input mono flex-1"
            rows={2}
            style={{ minHeight: 62, resize: 'vertical', width: '100%' }}
            value={input}
            onChange={(e) => setInput(e.target.value)}
            placeholder={'baidu.com\nqq.com\ngithub.com'}
          />
          <div className="mobile-stack-actions">
            <button type="button" className="btn btn-cta" onClick={() => void run()} disabled={loading || domains.length === 0}>
              {loading ? <RefreshCw size={14} className="spin" /> : <Search size={14} />}
              {domains.length > 1 ? `批量查询 (${domains.length})` : '一键查询'}
            </button>
            {records.length > 0 && (
              <button type="button" className="btn btn-ghost" onClick={() => void exportCsv()}>
                <Download size={14} /> 复制 CSV
              </button>
            )}
          </div>
        </div>

        <div style={{ marginTop: 10, paddingTop: 10, borderTop: '1px solid var(--border)' }}>
          <button
            type="button"
            className="collapsible-trigger"
            onClick={() => setShowAdvanced((v) => !v)}
            aria-expanded={showAdvanced}
          >
            <span className="row" style={{ gap: 6 }}>
              <SlidersHorizontal size={13} />
              <span>高级接口设置（可选 · 自定义 API 模板 / Authorization）</span>
              {(customApi.trim() || authHeader.trim()) && <Pill tone="accent" sq>已配置</Pill>}
            </span>
            {showAdvanced ? <ChevronDown size={14} /> : <ChevronRight size={14} />}
          </button>

          {showAdvanced && (
            <div className="grid-2" style={{ marginTop: 10, gap: 10 }}>
              <div>
                <label className="field-label">自定义备案 API 模板（支持 &#123;domain&#125; 占位符）</label>
                <input
                  className="input input-sm mono"
                  style={{ width: '100%' }}
                  value={customApi}
                  onChange={(e) => {
                    setCustomApi(e.target.value);
                    writeStorage(API_KEY, e.target.value);
                  }}
                  placeholder={DEFAULT_API}
                />
              </div>
              <div>
                <label className="field-label">自定义接口 Authorization 头（仅存内存，不发给默认接口）</label>
                <input
                  className="input input-sm mono"
                  style={{ width: '100%' }}
                  type="password"
                  value={authHeader}
                  onChange={(e) => setAuthHeader(e.target.value)}
                  placeholder="Bearer your-token（仅自定义 API 生效）"
                />
              </div>
            </div>
          )}
        </div>
      </div>

      {records.length === 1 &&
        (records[0].error ? (
          <Banner tone="warn">{records[0].error}</Banner>
        ) : (
          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 10 }}>
              <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                <strong>
                  <Copyable value={records[0].domain} />
                </strong>
                <Pill tone="ok">已备案</Pill>
              </div>
              <span className="mono" style={{ fontSize: 12, color: 'var(--muted)' }}>
                {records[0].source}
              </span>
            </div>
            <div className="grid-2" style={{ fontSize: 13 }}>
              <div>
                <span className="stat-label">备案号</span>
                <div>
                  <Copyable value={records[0].serviceLicence ?? records[0].mainLicence ?? '—'} />
                </div>
              </div>
              <div>
                <span className="stat-label">主办单位</span>
                <div style={{ fontWeight: 600 }}>{records[0].unitName ?? '—'}</div>
              </div>
              <div>
                <span className="stat-label">单位性质</span>
                <div>{records[0].natureName ?? '—'}</div>
              </div>
              <div>
                <span className="stat-label">网站/服务名</span>
                <div>{records[0].serviceName ?? '—'}</div>
              </div>
              {records[0].updateTime && (
                <div>
                  <span className="stat-label">审核/更新时间</span>
                  <div className="mono">{records[0].updateTime}</div>
                </div>
              )}
            </div>
          </div>
        ))}

      {records.length > 1 && (
        <div className="card">
          <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 10 }}>
            <strong>批量核验结果（{records.filter((r) => r.found).length} / {records.length} 已备案）</strong>
          </div>
          <div style={{ overflowX: 'auto' }}>
            <table className="table">
              <thead>
                <tr>
                  <th>域名</th>
                  <th>状态</th>
                  <th>备案号</th>
                  <th>主办单位</th>
                  <th>性质</th>
                  <th>说明</th>
                </tr>
              </thead>
              <tbody>
                {records.map((r, i) => (
                  <tr key={`${r.domain}-${i}`}>
                    <td className="mono">{r.domain}</td>
                    <td>
                      <Pill tone={r.found ? 'ok' : 'warn'}>{r.found ? '已备案' : '未查到'}</Pill>
                    </td>
                    <td className="mono">{r.serviceLicence ?? r.mainLicence ?? '—'}</td>
                    <td>{r.unitName ?? '—'}</td>
                    <td>{r.natureName ?? '—'}</td>
                    <td style={{ fontSize: 12, color: 'var(--muted)' }}>{r.error ?? r.serviceName ?? '—'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}

      <div className="card">
        <strong style={{ fontSize: 13.5 }}>官方与常用核验直达</strong>
        <div className="link-grid-2" style={{ marginTop: 10 }}>
          {links.map((l) => (
            <a key={l.name} href={l.url} target="_blank" rel="noreferrer" className="btn btn-sm btn-sq" style={{ justifyContent: 'space-between' }}>
              <span style={{ overflow: 'hidden', textOverflow: 'ellipsis' }}>{l.name}</span>
              <ExternalLink size={12} style={{ flexShrink: 0 }} />
            </a>
          ))}
        </div>
      </div>
    </div>
  );
};

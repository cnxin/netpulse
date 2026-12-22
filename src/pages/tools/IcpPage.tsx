import React, { useState } from 'react';
import { ExternalLink, RefreshCw } from 'lucide-react';
import { fetchWithTimeout } from '../../utils/network';
import { readStorage, writeStorage } from '../../utils/format';
import { Banner, Copyable, PageHeader, Pill } from '../../components/ui';

const DEFAULT_API = 'https://uapis.cn/api/v1/network/icp?domain={domain}';
const API_KEY = 'np_web_icp_api';

interface IcpRecord {
  domain: string;
  unit?: string;
  nature?: string;
  licence?: string;
  service?: string;
  updateTime?: string;
  error?: string;
}

export const IcpPage: React.FC = () => {
  const [domain, setDomain] = useState('');
  const [customApi, setCustomApi] = useState(() => readStorage(API_KEY, ''));
  const [loading, setLoading] = useState(false);
  const [result, setResult] = useState<IcpRecord | null>(null);

  const clean = domain.trim().replace(/^https?:\/\//i, '').split(/[/?#:]/)[0];

  const run = async () => {
    if (!clean) return;
    setLoading(true);
    setResult(null);
    const tmpl = customApi.trim() || DEFAULT_API;
    const url = tmpl.includes('{domain}') ? tmpl.replaceAll('{domain}', encodeURIComponent(clean)) : `${tmpl}${encodeURIComponent(clean)}`;
    try {
      const res = await fetchWithTimeout(url, { cache: 'no-store' }, 6500);
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const m = (await res.json()) as Record<string, unknown>;
      const data = (m.data && typeof m.data === 'object' ? m.data : m) as Record<string, unknown>;
      const licence = data.serviceLicence ?? data.icp ?? data.mainLicence ?? data.licence;
      const unit = data.unitName ?? data.organizer ?? data.owner;
      if (!licence && !unit) {
        setResult({ domain: clean, error: String(m.msg ?? m.message ?? '未查到备案信息或域名未备案') });
      } else {
        setResult({
          domain: clean,
          unit: unit ? String(unit) : undefined,
          nature: data.natureName ? String(data.natureName) : data.nature ? String(data.nature) : undefined,
          licence: licence ? String(licence) : undefined,
          service: data.serviceName ? String(data.serviceName) : data.siteName ? String(data.siteName) : undefined,
          updateTime: data.updateRecordTime ? String(data.updateRecordTime) : undefined,
        });
      }
    } catch {
      setResult({
        domain: clean,
        error: '浏览器直连公开接口失败（可能是接口限流或未开放 CORS）。请点击下方官方/第三方直达链接核验，或在下方配置你自己的支持 CORS 接口，或使用 NetPulse 客户端。',
      });
    } finally {
      setLoading(false);
    }
  };

  const links = [
    { name: '工信部政务服务平台（权威）', url: 'https://beian.miit.gov.cn/' },
    { name: '站长之家备案查询', url: clean ? `https://icp.chinaz.com/${encodeURIComponent(clean)}` : 'https://icp.chinaz.com/' },
    { name: 'BeianX 备案查询', url: clean ? `https://www.beianx.cn/search/${encodeURIComponent(clean)}` : 'https://www.beianx.cn/' },
    { name: '爱站网备案查询', url: clean ? `https://icp.aizhan.com/${encodeURIComponent(clean)}/` : 'https://icp.aizhan.com/' },
  ];

  return (
    <div className="stack">
      <PageHeader title="ICP 备案查询" subtitle="默认尝试免 Key 公开接口，并保留工信部与常用备案平台直达核验入口（不爬虫、不绕过验证码）" back />

      <div className="card">
        <div className="row-wrap">
          <input
            className="input mono flex-1"
            value={domain}
            onChange={(e) => setDomain(e.target.value)}
            onKeyDown={(e) => { if (e.key === 'Enter' && !loading) void run(); }}
            placeholder="输入主域名，如 baidu.com / qq.com"
          />
          <button type="button" className="btn btn-cta" onClick={() => void run()} disabled={loading || !clean}>
            {loading && <RefreshCw size={14} className="spin" />}
            一键查询
          </button>
        </div>
        <div style={{ marginTop: 10 }}>
          <label className="label">可选：自定义备案 API 模板（支持 &#123;domain&#125; 占位符，留空使用公开接口）</label>
          <input
            className="input mono"
            value={customApi}
            onChange={(e) => {
              setCustomApi(e.target.value);
              writeStorage(API_KEY, e.target.value);
            }}
            placeholder={DEFAULT_API}
          />
        </div>
      </div>

      {result && (result.error ? (
        <Banner tone="warn">{result.error}</Banner>
      ) : (
        <div className="card">
          <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 10 }}>
            <strong><Copyable value={result.domain} /></strong>
            <Pill tone="ok">已备案</Pill>
          </div>
          <div className="grid-2" style={{ fontSize: 13 }}>
            <div><span className="stat-label">备案号</span><div><Copyable value={result.licence ?? '—'} /></div></div>
            <div><span className="stat-label">主办单位</span><div style={{ fontWeight: 600 }}>{result.unit ?? '—'}</div></div>
            <div><span className="stat-label">单位性质</span><div>{result.nature ?? '—'}</div></div>
            <div><span className="stat-label">网站/服务名</span><div>{result.service ?? '—'}</div></div>
            {result.updateTime && <div><span className="stat-label">审核/更新时间</span><div className="mono">{result.updateTime}</div></div>}
          </div>
        </div>
      ))}

      <div className="card">
        <strong style={{ fontSize: 13.5 }}>官方与常用核验直达</strong>
        <div className="row-wrap" style={{ marginTop: 10 }}>
          {links.map((l) => (
            <a key={l.name} href={l.url} target="_blank" rel="noreferrer" className="btn btn-sm btn-sq">
              {l.name}
              <ExternalLink size={12} />
            </a>
          ))}
        </div>
      </div>
    </div>
  );
};

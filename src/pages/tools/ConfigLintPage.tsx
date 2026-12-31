import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  analyzeConfig,
  formatLintHtml,
  formatLintMarkdown,
  LINT_SEVERITY_META,
  LINT_VENDORS,
  lintVendorLabel,
  SAMPLE_CISCO_CONFIG,
  SAMPLE_HUAWEI_CONFIG,
  type LintSeverity,
} from '../../utils/configLint';
import { Banner, CopyButton, PageHeader, Pill } from '../../components/ui';
import { FileDropZone } from '../../components/FileDropZone';
import { AnimatedNumber } from '../../components/AnimatedNumber';
import { useApp } from '../../context/AppContext';
import { usePlugins } from '../../context/PluginContext';
import { readFileTextSmart } from '../../utils/textEncoding';
import { consumeLintHandoff } from '../../utils/terminalHelpers';

const SEVERITIES: LintSeverity[] = ['critical', 'high', 'medium', 'low'];

export const ConfigLintPage: React.FC = () => {
  const { toast } = useApp();
  const { customLintRules } = usePlugins();
  const fileRef = useRef<HTMLInputElement>(null);
  const [config, setConfig] = useState(SAMPLE_HUAWEI_CONFIG);
  const [vendor, setVendor] = useState('auto');
  const [redact, setRedact] = useState(true);
  const [sevFilter, setSevFilter] = useState<LintSeverity | 'all'>('all');
  const [collapsed, setCollapsed] = useState(false);

  useEffect(() => {
    const handoff = consumeLintHandoff();
    if (handoff && handoff.text.trim()) {
      setConfig(handoff.text);
      setVendor('auto');
      toast(`已从「${handoff.label}」载入待体检配置`);
    }
  }, [toast]);

  const result = useMemo(() => {
    if (!config.trim()) return null;
    const base = analyzeConfig(config, vendor);
    if (customLintRules.length === 0) return base;

    const lines = config.split(/\r?\n/);
    const extraFindings = [...base.findings];
    const counts = { ...base.counts };
    let score = base.score;

    for (const rule of customLintRules) {
      if (rule.vendor && rule.vendor !== 'all' && rule.vendor !== base.vendor) continue;
      let re: RegExp;
      try {
        re = new RegExp(rule.pattern, 'im');
      } catch {
        continue;
      }
      if (rule.mustContain) {
        if (!re.test(config)) {
          extraFindings.push({
            ruleId: rule.id,
            severity: rule.severity,
            category: `扩展 · ${rule.pluginName}`,
            title: rule.title,
            description: rule.description,
            remediation: rule.fix,
            rawEvidence: '',
            redactedEvidence: '',
          });
          counts[rule.severity] = (counts[rule.severity] ?? 0) + 1;
          score -= rule.severity === 'high' ? 10 : rule.severity === 'medium' ? 5 : 2;
        }
      } else {
        for (let i = 0; i < lines.length; i++) {
          const ln = lines[i];
          const trimmed = ln.trim();
          if (!trimmed || trimmed.startsWith('#') || trimmed.startsWith('!')) continue;
          if (/^(?:undo|no)\s+/i.test(trimmed)) continue;
          if (re.test(ln)) {
            extraFindings.push({
              ruleId: rule.id,
              severity: rule.severity,
              category: `扩展 · ${rule.pluginName}`,
              title: rule.title,
              description: rule.description,
              remediation: rule.fix,
              lineNumber: i + 1,
              rawEvidence: trimmed,
              redactedEvidence: trimmed,
            });
            counts[rule.severity] = (counts[rule.severity] ?? 0) + 1;
            score -= rule.severity === 'high' ? 10 : rule.severity === 'medium' ? 5 : 2;
            break;
          }
        }
      }
    }

    return {
      ...base,
      score: Math.max(0, Math.min(100, score)),
      counts,
      findings: extraFindings,
    };
  }, [config, vendor, customLintRules]);

  const visible = useMemo(() => {
    if (!result) return [];
    return sevFilter === 'all' ? result.findings : result.findings.filter((f) => f.severity === sevFilter);
  }, [result, sevFilter]);

  const loadConfigFile = async (file: File | undefined) => {
    if (!file) return;
    if (file.size > 2 * 1024 * 1024) {
      toast('文件超过 2 MB 上限，未载入');
      return;
    }
    const decoded = await readFileTextSmart(file);
    setConfig(decoded.text);
    toast(decoded.isNonUtf8 ? `已自动按 ${decoded.label} 编码载入 ${file.name}` : `已载入 ${file.name}`);
  };

  const onFile = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = '';
    await loadConfigFile(file);
  };

  const downloadHtml = () => {
    if (!result) return;
    const html = formatLintHtml(result, redact);
    const blob = new Blob([html], { type: 'text/html;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = 'netpulse-config-lint.html';
    a.click();
    URL.revokeObjectURL(url);
    toast('已导出离线 HTML 体检报告');
  };

  const sevTone = (s: LintSeverity): 'err' | 'warn' | 'violet' | 'accent' => {
    if (s === 'critical') return 'err';
    if (s === 'high') return 'warn';
    if (s === 'medium') return 'violet';
    return 'accent';
  };

  return (
    <div className="stack">
      <PageHeader
        title="配置安全体检 Lint"
        subtitle="纯浏览器离线扫描 20 项安全与规范基线（含国产防火墙策略规则，配置绝不上传服务器，默认脱敏口令）"
        badge={<Pill tone="ok">纯离线</Pill>}
        back
        actions={
          <>
            <input ref={fileRef} type="file" accept=".cfg,.conf,.txt,.log,.text" style={{ display: 'none' }} onChange={onFile} />
            <button type="button" className="btn btn-sm btn-sq" onClick={() => fileRef.current?.click()}>打开文件</button>
          </>
        }
      />

      <FileDropZone
        className="card stack"
        maxSize={2 * 1024 * 1024}
        onFiles={(files) => { if (files[0]) void loadConfigFile(files[0]); }}
        hint="松手载入配置文件进行安全体检（自动识别 UTF-8 / GBK，≤ 2 MB）"
      >
        <div className="row-wrap">
          <select className="select" style={{ width: 170 }} value={vendor} onChange={(e) => setVendor(e.target.value)}>
            {LINT_VENDORS.map((v) => <option key={v.id} value={v.id}>{v.label}</option>)}
          </select>
          <button type="button" className={`chip${redact ? ' active' : ''}`} onClick={() => setRedact((v) => !v)}>
            敏感口令脱敏
          </button>
          <button type="button" className="btn btn-sm btn-sq" onClick={() => { setVendor('huawei'); setConfig(SAMPLE_HUAWEI_CONFIG); }}>
            华为示例
          </button>
          <button type="button" className="btn btn-sm btn-sq" onClick={() => { setVendor('cisco'); setConfig(SAMPLE_CISCO_CONFIG); }}>
            思科示例
          </button>
          {config && (
            <>
              <button type="button" className="btn btn-sm btn-sq" onClick={() => setCollapsed((v) => !v)}>
                {collapsed ? '展开输入区' : '折叠输入区'}
              </button>
              <button type="button" className="btn btn-sm btn-sq" onClick={() => setConfig('')}>清空</button>
            </>
          )}
        </div>
        {!collapsed && (
          <textarea
            className={`textarea mono${result ? ' io-h-compact' : ' io-h-med'}`}
            value={config}
            onChange={(e) => setConfig(e.target.value)}
            placeholder="粘贴或拖拽 display current-configuration / show running-config..."
          />
        )}
      </FileDropZone>

      {!result ? (
        <div className="card"><div className="empty-state">粘贴配置文本或点击「华为示例 / 思科示例」即可离线体检。</div></div>
      ) : (
        <>
          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center' }}>
              <div className="row-wrap" style={{ alignItems: 'center', gap: 12 }}>
                <span
                  className="mono"
                  style={{
                    fontSize: 34,
                    fontWeight: 800,
                    color: result.score >= 85 ? 'var(--ok)' : (result.score >= 60 ? 'var(--warn)' : 'var(--err)'),
                  }}
                >
                  <AnimatedNumber value={result.score} />
                </span>
                <div>
                  <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
                    <strong>{result.grade}</strong>
                    <Pill tone="accent">{lintVendorLabel(result.vendor)}</Pill>
                  </div>
                  <div style={{ fontSize: 12, color: 'var(--muted)' }}>
                    共扫描 {result.totalLines} 行 · 命中 {result.findings.length} 项
                  </div>
                </div>
              </div>
              <div className="row-wrap">
                <CopyButton text={formatLintMarkdown(result, redact)} label="复制 Markdown 清单" toastMsg="已复制 Markdown 整改清单" />
                <button type="button" className="btn btn-sm btn-sq" onClick={downloadHtml}>导出 HTML 报告</button>
              </div>
            </div>
          </div>

          <div className="row-wrap">
            <button type="button" className={`chip${sevFilter === 'all' ? ' active' : ''}`} onClick={() => setSevFilter('all')}>
              全部 ({result.findings.length})
            </button>
            {SEVERITIES.map((s) => (
              <button
                key={s}
                type="button"
                className={`chip${sevFilter === s ? ' active' : ''}`}
                onClick={() => setSevFilter(sevFilter === s ? 'all' : s)}
              >
                {LINT_SEVERITY_META[s].label} ({result.counts[s]})
              </button>
            ))}
          </div>

          {visible.length === 0 ? (
            <Banner tone="ok">当前筛选下没有命中风险项。</Banner>
          ) : (
            visible.map((f, idx) => {
              const ev = redact ? f.redactedEvidence : f.rawEvidence;
              return (
                <div key={`${f.ruleId}_${f.lineNumber ?? 'g'}_${idx}`} className="card stack" style={{ gap: 8 }}>
                  <div className="row-wrap" style={{ alignItems: 'center', gap: 6 }}>
                    <Pill tone={sevTone(f.severity)}>{LINT_SEVERITY_META[f.severity].label}</Pill>
                    <Pill mono sq>{f.ruleId}</Pill>
                    <Pill>{f.category}</Pill>
                    <strong style={{ fontSize: 14 }}>{f.title}</strong>
                    {f.lineNumber && <Pill mono sq>第 {f.lineNumber} 行</Pill>}
                    {f.section && <Pill mono sq>{f.section}</Pill>}
                  </div>
                  {ev && <pre className="code-block" style={{ margin: 0 }}>{ev}</pre>}
                  <div style={{ fontSize: 13, color: 'var(--ink-2)' }}>{f.description}</div>
                  <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center' }}>
                    <code className="mono" style={{ fontSize: 12, color: 'var(--ok)', wordBreak: 'break-all' }}>
                      建议：{f.remediation}
                    </code>
                    <CopyButton text={f.remediation} label="复制建议" />
                  </div>
                </div>
              );
            })
          )}
        </>
      )}
    </div>
  );
};

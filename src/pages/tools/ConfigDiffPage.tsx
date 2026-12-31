import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  buildVisibleDiffItems,
  computeConfigDiff,
  formatHtmlReport,
  formatUnifiedRows,
  generatePatchAndRollback,
  type DiffSpan,
} from '../../utils/configDiff';
import { consumeDiffHandoff } from '../../utils/terminalHelpers';
import { CopyButton, PageHeader, Pill, Banner } from '../../components/ui';
import { FileDropZone } from '../../components/FileDropZone';
import { HighlightedConfigLine } from '../../components/HighlightedConfig';
import { useApp } from '../../context/AppContext';
import { readFileTextSmart } from '../../utils/textEncoding';

const SAMPLE_BEFORE = `# Last updated 2026-12-01 00:00:00
sysname CORE-SW-01
#
vlan batch 10 20
#
interface GigabitEthernet0/0/1
 description Uplink-Old
 port link-type trunk
 port trunk allow-pass vlan 10 20
 mtu 1500
#
ip route-static 0.0.0.0 0.0.0.0 10.0.0.254`;

const SAMPLE_AFTER = `# Last updated 2026-12-18 12:00:00
sysname CORE-SW-01
#
vlan batch 10 20 30
#
interface GigabitEthernet0/0/1
 description Uplink-Core-01
 port link-type trunk
 port trunk allow-pass vlan 10 20 30
 mtu 9000
#
ip route-static 0.0.0.0 0.0.0.0 10.0.0.1`;

const renderSpans = (text: string | undefined, spans: DiffSpan[], markBg: string, highlight = true) => {
  if (!text) return ' ';
  if (!spans.length) return <HighlightedConfigLine text={text} enabled={highlight} />;
  return spans.map((sp, i) =>
    sp.changed ? (
      <mark key={i} style={{ background: markBg, color: 'inherit', borderRadius: 2, fontWeight: 700, padding: '0 1px' }}>
        {sp.text}
      </mark>
    ) : (
      <React.Fragment key={i}>
        <HighlightedConfigLine text={sp.text} enabled={highlight} />
      </React.Fragment>
    ),
  );
};

export const ConfigDiffPage: React.FC = () => {
  const { toast } = useApp();
  const [before, setBefore] = useState(SAMPLE_BEFORE);
  const [after, setAfter] = useState(SAMPLE_AFTER);
  const [beforeName, setBeforeName] = useState('before.cfg');
  const [afterName, setAfterName] = useState('after.cfg');
  const [showInputs, setShowInputs] = useState(true);
  const [viewMode, setViewMode] = useState<'split' | 'unified'>(() =>
    typeof window !== 'undefined' && window.innerWidth <= 640 ? 'unified' : 'split',
  );
  const [ignoreBlank, setIgnoreBlank] = useState(true);
  const [ignoreDynamicHeaders, setIgnoreDynamicHeaders] = useState(true);
  const [ignoreComments, setIgnoreComments] = useState(false);
  const [ignoreExtraWhitespace, setIgnoreExtraWhitespace] = useState(false);
  const [ignoreCase, setIgnoreCase] = useState(false);
  const [ignoreSecrets, setIgnoreSecrets] = useState(false);
  const [customRegex, setCustomRegex] = useState('');
  const [onlyChanges, setOnlyChanges] = useState(false);
  const [syntaxHighlight, setSyntaxHighlight] = useState(true);
  const [foldContext, setFoldContext] = useState(true);
  const [expandedFolds, setExpandedFolds] = useState<Set<number>>(new Set());
  const [showDraft, setShowDraft] = useState(false);
  const [draftVendor, setDraftVendor] = useState<'huawei' | 'h3c' | 'cisco' | 'ruijie' | 'juniper'>('huawei');
  const [draftTab, setDraftTab] = useState<'patch' | 'rollback'>('patch');
  const [search, setSearch] = useState('');
  const fileARef = useRef<HTMLInputElement>(null);
  const fileBRef = useRef<HTMLInputElement>(null);

  useEffect(() => {
    const handoff = consumeDiffHandoff();
    if (!handoff) return;
    if (handoff.side === 'before') {
      setBefore(handoff.text);
      setBeforeName(handoff.label || 'terminal-A.cfg');
      toast(`已从终端载入变更前配置 A（${handoff.label}）`);
    } else {
      setAfter(handoff.text);
      setAfterName(handoff.label || 'terminal-B.cfg');
      toast(`已从终端载入变更后配置 B（${handoff.label}）`);
    }
    setExpandedFolds(new Set());
  }, [toast]);

  const res = useMemo(
    () =>
      computeConfigDiff(before, after, {
        ignoreBlank,
        ignoreDynamicHeaders,
        ignoreComments,
        ignoreExtraWhitespace,
        ignoreCase,
        ignoreSecrets,
        trimTrailing: true,
        customIgnorePattern: customRegex,
      }),
    [before, after, ignoreBlank, ignoreDynamicHeaders, ignoreComments, ignoreExtraWhitespace, ignoreCase, ignoreSecrets, customRegex],
  );

  const visible = useMemo(
    () => buildVisibleDiffItems(res.rows, { onlyChanges, foldContext, contextLines: 3, expandedFoldIds: expandedFolds }),
    [res.rows, onlyChanges, foldContext, expandedFolds],
  );

  const unified = useMemo(() => formatUnifiedRows(res.rows, beforeName, afterName), [res.rows, beforeName, afterName]);
  const drafts = useMemo(() => generatePatchAndRollback(res, draftVendor), [res, draftVendor]);

  const loadFile = async (file: File | undefined, isBefore: boolean) => {
    if (!file) return;
    if (file.size > 10 * 1024 * 1024) {
      toast('文件超过 10 MB 限制');
      return;
    }
    try {
      const decoded = await readFileTextSmart(file);
      if (isBefore) { setBefore(decoded.text); setBeforeName(file.name); }
      else { setAfter(decoded.text); setAfterName(file.name); }
      setExpandedFolds(new Set());
      if (decoded.isNonUtf8) {
        toast(`已自动按 ${decoded.label} 编码载入 ${file.name}`);
      }
    } catch {
      toast('读取文件失败');
    }
  };

  const downloadHtml = () => {
    const html = formatHtmlReport(res, beforeName, afterName, foldContext);
    const blob = new Blob([html], { type: 'text/html;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = 'netpulse-diff-report.html';
    a.click();
    URL.revokeObjectURL(url);
    toast('已导出离线 HTML 审计报告');
  };

  const jumpToRow = (rowIndex: number) => {
    const el = document.getElementById(`np-diff-r-${rowIndex}`);
    if (el) el.scrollIntoView({ behavior: 'smooth', block: 'center' });
  };

  const sq = search.trim().toLowerCase();

  return (
    <div className="stack">
      <PageHeader
        title="配置对比 Diff"
        subtitle="并排 / 统一视图、行内词级高亮、缩进块父级保留、智能去噪、大文件块对齐与离线 HTML 审计报告"
        back
        badge={<Pill tone="ok">纯离线</Pill>}
        actions={
          <div className="row-wrap" style={{ gap: 6 }}>
            <button type="button" className="btn btn-sm btn-sq" onClick={() => setShowDraft((v) => !v)}>
              {showDraft ? '收起草案' : '下发 / 回滚草案'}
            </button>
            <CopyButton text={unified} label="复制 .diff" toastMsg="已复制 Unified Diff" />
            <button type="button" className="btn btn-sm btn-sq" onClick={downloadHtml}>导出 HTML</button>
          </div>
        }
      />

      <input ref={fileARef} type="file" hidden onChange={(e) => loadFile(e.target.files?.[0], true)} />
      <input ref={fileBRef} type="file" hidden onChange={(e) => loadFile(e.target.files?.[0], false)} />

      {showDraft && (
        <div className="card stack" style={{ gap: 10 }}>
          <Banner tone="err">启发式草稿：下发前必须人工复核语法与依赖顺序，NetPulse 绝不自动执行。</Banner>
          <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8 }}>
            <div className="row" style={{ gap: 6 }}>
              <button type="button" className={`chip${draftTab === 'patch' ? ' active' : ''}`} onClick={() => setDraftTab('patch')}>增量下发草案</button>
              <button type="button" className={`chip${draftTab === 'rollback' ? ' active' : ''}`} onClick={() => setDraftTab('rollback')}>回滚恢复草案</button>
            </div>
            <div className="row" style={{ gap: 8 }}>
              <select className="input" style={{ width: 'auto' }} value={draftVendor} onChange={(e) => setDraftVendor(e.target.value as typeof draftVendor)}>
                <option value="huawei">Huawei / USG (undo)</option>
                <option value="h3c">H3C / SecPath (undo)</option>
                <option value="cisco">Cisco IOS (no)</option>
                <option value="ruijie">Ruijie RGOS (no)</option>
                <option value="juniper">Juniper JunOS (delete)</option>
              </select>
              <CopyButton text={draftTab === 'patch' ? drafts.patch : drafts.rollback} label="复制草案" />
            </div>
          </div>
          <pre className="mono" style={{ margin: 0, padding: 12, borderRadius: 10, background: 'var(--surface-2)', border: '1px solid var(--border)', fontSize: 12, maxHeight: 280, overflow: 'auto', whiteSpace: 'pre-wrap' }}>
            {draftTab === 'patch' ? drafts.patch : drafts.rollback}
          </pre>
        </div>
      )}

      {showInputs && (
        <div className="grid-2">
          <FileDropZone
            className="card"
            maxSize={10 * 1024 * 1024}
            onFiles={(files) => { if (files[0]) void loadFile(files[0], true); }}
            hint="松手载入到变更前 A（自动识别 UTF-8 / GBK 编码）"
          >
            <div className="row" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 6, marginBottom: 6, height: 32, flexWrap: 'nowrap' }}>
              <label className="label" style={{ margin: 0, flex: '1 1 0', minWidth: 0, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }} title={`变更前 A · ${beforeName}`}>
                变更前 A · <span className="mono" style={{ color: 'var(--muted)' }}>{beforeName}</span>
              </label>
              <div className="row" style={{ gap: 6, flexShrink: 0 }}>
                <button type="button" className="btn btn-sm btn-sq" onClick={() => fileARef.current?.click()}>打开文件</button>
                <button type="button" className="btn btn-sm btn-sq" onClick={() => { setBefore(''); setBeforeName('before.cfg'); }}>清空</button>
              </div>
            </div>
            <textarea className="textarea mono io-h-compact" value={before} onChange={(e) => { setBefore(e.target.value); setExpandedFolds(new Set()); }} placeholder="粘贴、打开或拖拽变更前配置文件到此..." />
          </FileDropZone>
          <FileDropZone
            className="card"
            maxSize={10 * 1024 * 1024}
            onFiles={(files) => { if (files[0]) void loadFile(files[0], false); }}
            hint="松手载入到变更后 B（自动识别 UTF-8 / GBK 编码）"
          >
            <div className="row" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 6, marginBottom: 6, height: 32, flexWrap: 'nowrap' }}>
              <label className="label" style={{ margin: 0, flex: '1 1 0', minWidth: 0, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }} title={`变更后 B · ${afterName}`}>
                变更后 B · <span className="mono" style={{ color: 'var(--muted)' }}>{afterName}</span>
              </label>
              <div className="row" style={{ gap: 6, flexShrink: 0 }}>
                <button type="button" className="btn btn-sm btn-sq" onClick={() => fileBRef.current?.click()}>打开文件</button>
                <button type="button" className="btn btn-sm btn-sq" onClick={() => { setBefore(after); setAfter(before); setBeforeName(afterName); setAfterName(beforeName); }}>互换</button>
                <button type="button" className="btn btn-sm btn-sq" onClick={() => { setAfter(''); setAfterName('after.cfg'); }}>清空</button>
              </div>
            </div>
            <textarea className="textarea mono io-h-compact" value={after} onChange={(e) => { setAfter(e.target.value); setExpandedFolds(new Set()); }} placeholder="粘贴、打开或拖拽变更后配置文件到此..." />
          </FileDropZone>
        </div>
      )}

      <div className="card card-tight">
        <div className="row-wrap" style={{ padding: '10px 14px', justifyContent: 'space-between', borderBottom: '1px solid var(--border)', gap: 8 }}>
          <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
            <button type="button" className="btn btn-sm btn-sq" onClick={() => setShowInputs((v) => !v)}>
              {showInputs ? '收起输入区' : '展开输入区'}
            </button>
            <button type="button" className={`chip${viewMode === 'split' ? ' active' : ''}`} onClick={() => setViewMode('split')}>并排</button>
            <button type="button" className={`chip${viewMode === 'unified' ? ' active' : ''}`} onClick={() => setViewMode('unified')}>统一</button>
            <button type="button" className={`chip${foldContext && !onlyChanges ? ' active' : ''}`} onClick={() => { setOnlyChanges(false); setFoldContext((v) => !v); }}>折叠上下文</button>
            <button type="button" className={`chip${onlyChanges ? ' active' : ''}`} onClick={() => setOnlyChanges((v) => !v)}>仅看差异</button>
            <button type="button" className={`chip${ignoreBlank ? ' active' : ''}`} onClick={() => setIgnoreBlank((v) => !v)}>忽略空行</button>
            <button type="button" className={`chip${ignoreDynamicHeaders ? ' active' : ''}`} onClick={() => setIgnoreDynamicHeaders((v) => !v)}>忽略动态头</button>
            <button type="button" className={`chip${ignoreComments ? ' active' : ''}`} onClick={() => setIgnoreComments((v) => !v)}>忽略注释</button>
            <button type="button" className={`chip${ignoreExtraWhitespace ? ' active' : ''}`} onClick={() => setIgnoreExtraWhitespace((v) => !v)}>忽略空白</button>
            <button type="button" className={`chip${ignoreCase ? ' active' : ''}`} onClick={() => setIgnoreCase((v) => !v)}>忽略大小写</button>
            <button type="button" className={`chip${ignoreSecrets ? ' active' : ''}`} onClick={() => setIgnoreSecrets((v) => !v)}>忽略密文行</button>
            <button type="button" className={`chip${syntaxHighlight ? ' active' : ''}`} onClick={() => setSyntaxHighlight((v) => !v)}>语法高亮</button>
          </div>
          <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
            <Pill tone="ok" mono>+{res.added}</Pill>
            <Pill tone="err" mono>-{res.removed}</Pill>
            <Pill tone="warn" mono>~{res.modified}</Pill>
            <Pill mono>{res.unchanged} 未变</Pill>
            {res.usedBlockAlignment && <Pill tone="accent">块对齐</Pill>}
          </div>
        </div>

        <div className="row-wrap" style={{ padding: '8px 14px', borderBottom: '1px solid var(--border)', gap: 8, alignItems: 'center' }}>
          <input className="input mono" style={{ width: 220, fontSize: 12 }} value={customRegex} onChange={(e) => setCustomRegex(e.target.value)} placeholder="自定义忽略正则（可选）" />
          <input className="input mono" style={{ width: 200, fontSize: 12 }} value={search} onChange={(e) => setSearch(e.target.value)} placeholder="搜索差异文本..." />
          {res.regexError && <span style={{ fontSize: 12, color: 'var(--err)' }}>{res.regexError}</span>}
          {res.blocks.length > 0 && (
            <div className="row-wrap" style={{ gap: 4 }}>
              {res.blocks.slice(0, 20).map((b) => (
                <button key={b.firstRowIndex} type="button" className="chip mono" style={{ fontSize: 11.5 }} onClick={() => jumpToRow(b.firstRowIndex)}>
                  {b.header} (+{b.added}/-{b.removed}/~{b.modified})
                </button>
              ))}
            </div>
          )}
        </div>

        {visible.length === 0 ? (
          <div className="empty-state">两份配置在当前过滤规则下完全一致。</div>
        ) : (
          <div
            className="mono"
            style={{
              fontSize: 12.2,
              lineHeight: 1.55,
              overflow: 'auto',
              maxHeight: showInputs ? 'clamp(360px, calc(100vh - 450px), 660px)' : 'clamp(460px, calc(100vh - 250px), 860px)',
            }}
          >
            {visible.map((item, idx) => {
              if (item.type === 'fold') {
                return (
                  <button
                    key={`f-${item.foldId}`}
                    type="button"
                    onClick={() => setExpandedFolds((prev) => new Set(prev).add(item.foldId))}
                    style={{ width: '100%', textAlign: 'center', padding: '4px 8px', background: 'var(--surface-2)', border: 'none', borderBottom: '1px solid var(--border)', color: 'var(--muted)', cursor: 'pointer', fontFamily: 'inherit', fontSize: 11.5 }}
                  >
                    ⋯ 点击展开隐藏的 {item.hiddenCount} 行相同上下文 ⋯
                  </button>
                );
              }
              if (item.type === 'header') {
                return (
                  <div key={`h-${idx}`} style={{ padding: '3px 12px', background: 'var(--accent-soft)', color: 'var(--accent)', fontWeight: 700, fontSize: 11.5 }}>
                    ↳ {item.header}
                  </div>
                );
              }
              const r = item.row;
              const hit = sq && ((r.leftText ?? '').toLowerCase().includes(sq) || (r.rightText ?? '').toLowerCase().includes(sq));
              if (viewMode === 'split') {
                const lBg = hit ? 'var(--warn-soft)' : r.kind === 'removed' || r.kind === 'modified' ? 'var(--err-soft)' : 'transparent';
                const rBg = hit ? 'var(--warn-soft)' : r.kind === 'added' || r.kind === 'modified' ? 'var(--ok-soft)' : 'transparent';
                return (
                  <div key={item.rowIndex} id={`np-diff-r-${item.rowIndex}`} style={{ display: 'grid', gridTemplateColumns: '42px minmax(0,1fr) 42px minmax(0,1fr)', minWidth: 560, borderBottom: '1px solid var(--border)' }}>
                    <span style={{ textAlign: 'right', padding: '1px 6px', color: 'var(--muted)', background: 'var(--surface-2)', userSelect: 'none' }}>{r.leftLine ?? ''}</span>
                    <span style={{ padding: '1px 8px', background: lBg, whiteSpace: 'pre-wrap', wordBreak: 'break-all', borderRight: '1px solid var(--border)' }}>{renderSpans(r.leftText, r.leftSpans, 'rgba(239,68,68,0.28)', syntaxHighlight)}</span>
                    <span style={{ textAlign: 'right', padding: '1px 6px', color: 'var(--muted)', background: 'var(--surface-2)', userSelect: 'none' }}>{r.rightLine ?? ''}</span>
                    <span style={{ padding: '1px 8px', background: rBg, whiteSpace: 'pre-wrap', wordBreak: 'break-all' }}>{renderSpans(r.rightText, r.rightSpans, 'rgba(34,197,94,0.28)', syntaxHighlight)}</span>
                  </div>
                );
              }
              const lines = r.kind === 'modified'
                ? [
                    { k: '-', lnA: r.leftLine, lnB: undefined, t: r.leftText, sp: r.leftSpans, bg: 'var(--err-soft)', mk: 'rgba(239,68,68,0.28)' },
                    { k: '+', lnA: undefined, lnB: r.rightLine, t: r.rightText, sp: r.rightSpans, bg: 'var(--ok-soft)', mk: 'rgba(34,197,94,0.28)' },
                  ]
                : [
                    {
                      k: r.kind === 'added' ? '+' : r.kind === 'removed' ? '-' : ' ',
                      lnA: r.leftLine,
                      lnB: r.rightLine,
                      t: r.rightText ?? r.leftText,
                      sp: r.kind === 'removed' ? r.leftSpans : r.rightSpans,
                      bg: r.kind === 'added' ? 'var(--ok-soft)' : r.kind === 'removed' ? 'var(--err-soft)' : 'transparent',
                      mk: r.kind === 'removed' ? 'rgba(239,68,68,0.28)' : 'rgba(34,197,94,0.28)',
                    },
                  ];
              return (
                <div key={item.rowIndex} id={`np-diff-r-${item.rowIndex}`}>
                  {lines.map((ln, li) => (
                    <div key={li} style={{ display: 'flex', background: hit ? 'var(--warn-soft)' : ln.bg, padding: '1px 10px', whiteSpace: 'pre-wrap', wordBreak: 'break-all' }}>
                      <span style={{ width: 34, textAlign: 'right', paddingRight: 6, color: 'var(--muted)', userSelect: 'none' }}>{ln.lnA ?? ''}</span>
                      <span style={{ width: 34, textAlign: 'right', paddingRight: 6, color: 'var(--muted)', userSelect: 'none' }}>{ln.lnB ?? ''}</span>
                      <span style={{ width: 14, fontWeight: 700, color: ln.k === '+' ? 'var(--ok)' : ln.k === '-' ? 'var(--err)' : 'var(--muted)' }}>{ln.k}</span>
                      <span style={{ flex: 1 }}>{renderSpans(ln.t, ln.sp, ln.mk, syntaxHighlight)}</span>
                    </div>
                  ))}
                </div>
              );
            })}
          </div>
        )}
      </div>
    </div>
  );
};

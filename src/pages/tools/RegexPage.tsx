import React, { useMemo, useState } from 'react';
import { ChevronDown, ChevronUp, Copy, FilePenLine, Trash2 } from 'lucide-react';
import { useApp } from '../../context/AppContext';
import { copyText } from '../../utils/format';
import { writeEditorHandoff } from '../../utils/terminalHelpers';
import { Banner, CopyButton, PageHeader, Pill } from '../../components/ui';

const TEMPLATES = [
  { name: 'IPv4', pat: '\\b(?:(?:25[0-5]|2[0-4]\\d|1\\d\\d|[1-9]?\\d)\\.){3}(?:25[0-5]|2[0-4]\\d|1\\d\\d|[1-9]?\\d)\\b', sample: 'Gateway 192.168.1.1 -> DNS 223.5.5.5, invalid 999.1.2.3' },
  { name: '域名', pat: '\\b(?:[a-zA-Z0-9-]+\\.)+[a-zA-Z]{2,}\\b', sample: 'Visit example.com, sub.github.com or dns.alidns.com today.' },
  { name: 'URL', pat: 'https?://[^\\s"\'<>]+', sample: 'Docs: https://github.com/cnxin/netpulse and http://example.com:8080/a?b=1' },
  { name: '邮箱', pat: '[\\w.+-]+@[\\w-]+\\.[\\w.-]+', sample: 'Contact admin@example.com or dev.ops+1@company.org.' },
  { name: 'MAC', pat: '(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}', sample: 'NIC1: A4:83:E7:11:22:33, NIC2: 00-50-56-aa-bb-cc' },
  { name: '日期', pat: '(\\d{4})-(\\d{2})-(\\d{2})', sample: 'Release dates: 2026-12-17 and 2026-12-18.' },
  { name: '手机号(CN)', pat: '\\b1[3-9]\\d{9}\\b', sample: '测试号码 13800138000，非手机号 12345678901' },
  { name: 'JWT', pat: 'eyJ[A-Za-z0-9_-]+\\.eyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+', sample: 'Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ1MSJ9.sig123' },
];

const FLAGS = ['g', 'i', 'm', 's', 'u'] as const;

export const RegexPage: React.FC = () => {
  const { toast, navigate } = useApp();
  const [pattern, setPattern] = useState(TEMPLATES[0].pat);
  const [flags, setFlags] = useState<string>('g');
  const [text, setText] = useState(TEMPLATES[0].sample);
  const [replacement, setReplacement] = useState('[$&]');
  const [showReplace, setShowReplace] = useState(false);

  const toggleFlag = (f: string) => {
    setFlags((prev) => (prev.includes(f) ? prev.replace(f, '') : `${prev}${f}`));
  };

  const result = useMemo(() => {
    if (!pattern) return { matches: [] as Array<{ index: number; text: string; groups: string[] }>, error: null as string | null, replaced: text };
    try {
      const re = new RegExp(pattern, flags);
      const matches: Array<{ index: number; text: string; groups: string[] }> = [];
      if (flags.includes('g')) {
        let m: RegExpExecArray | null;
        while ((m = re.exec(text)) !== null) {
          matches.push({ index: m.index, text: m[0], groups: m.slice(1).map((g) => g ?? '') });
          if (m[0].length === 0) re.lastIndex++;
          if (matches.length >= 500) break;
        }
      } else {
        const m = re.exec(text);
        if (m) matches.push({ index: m.index, text: m[0], groups: m.slice(1).map((g) => g ?? '') });
      }
      const replaced = text.replace(new RegExp(pattern, flags), replacement);
      return { matches, error: null as string | null, replaced };
    } catch (err) {
      return { matches: [], error: err instanceof Error ? err.message : '正则表达式语法错误', replaced: '' };
    }
  }, [pattern, flags, text, replacement]);

  const highlighted = useMemo(() => {
    if (result.error || result.matches.length === 0) return text;
    const nodes: React.ReactNode[] = [];
    let cursor = 0;
    result.matches.forEach((m, i) => {
      if (m.index > cursor) nodes.push(text.slice(cursor, m.index));
      if (m.text.length > 0) {
        nodes.push(<mark key={i} className={`hl-${i % 3}`}>{m.text}</mark>);
      }
      cursor = m.index + m.text.length;
    });
    if (cursor < text.length) nodes.push(text.slice(cursor));
    return nodes;
  }, [result, text]);

  const textLines = text ? text.split('\n').length : 0;
  const matchedListText = result.matches.map((m) => m.text).join('\n');

  return (
    <div className="stack">
      <PageHeader title="正则表达式测试器" subtitle="实时三色高亮匹配、捕获组拆解、替换预览与常用模板库" back badge={<Pill tone="ok">纯离线</Pill>} />

      <div className="card">
        <div className="row-wrap" style={{ marginBottom: 10 }}>
          <span style={{ fontSize: 12, color: 'var(--muted)' }}>常用模板：</span>
          {TEMPLATES.map((t) => (
            <button key={t.name} type="button" className="chip" onClick={() => { setPattern(t.pat); setText(t.sample); }}>
              {t.name}
            </button>
          ))}
        </div>
        <div className="row-wrap">
          <input className="input mono flex-1" value={pattern} onChange={(e) => setPattern(e.target.value)} placeholder="输入正则表达式（无需首尾斜杠）" />
          <div className="seg">
            {FLAGS.map((f) => (
              <button key={f} type="button" className={`seg-btn mono${flags.includes(f) ? ' active' : ''}`} onClick={() => toggleFlag(f)}>{f}</button>
            ))}
          </div>
          <Pill tone={result.error ? 'err' : result.matches.length > 0 ? 'ok' : 'neutral'} sq>
            {result.error ? '语法错误' : `${result.matches.length} 处匹配`}
          </Pill>
          <button
            type="button"
            className="btn btn-sm btn-sq"
            onClick={() => setShowReplace((v) => !v)}
          >
            {showReplace ? <ChevronUp size={12} /> : <ChevronDown size={12} />}
            {showReplace ? '收起替换预览' : '展开替换预览'}
          </button>
        </div>
      </div>

      {result.error && <Banner tone="err">{result.error}</Banner>}

      <div className="io-split">
        <div className={`io-pane ${showReplace ? 'io-h-med' : 'io-h-tall'}`}>
          <div className="io-pane-head">
            <div className="io-pane-title">
              <span className="io-pane-dot" />
              <span>待匹配文本</span>
              <span className="io-pane-meta">{textLines} 行 · {text.length} 字</span>
            </div>
            <div className="io-pane-actions">
              <button
                type="button"
                className="io-pane-btn"
                onClick={async () => {
                  if (text && (await copyText(text))) toast('已复制待匹配文本');
                }}
              >
                <Copy size={11} /> 复制
              </button>
              <button type="button" className="io-pane-btn" onClick={() => setText('')}>
                <Trash2 size={11} /> 清空
              </button>
            </div>
          </div>
          <textarea
            className="io-textarea mono"
            value={text}
            onChange={(e) => setText(e.target.value)}
            placeholder="粘贴日志、配置文件或待匹配的多行文本..."
          />
        </div>

        <div className={`io-pane ${showReplace ? 'io-h-med' : 'io-h-tall'}`}>
          <div className="io-pane-head">
            <div className="io-pane-title">
              <span className="io-pane-dot ok" />
              <span>实时高亮结果</span>
              <span className="io-pane-meta">{result.matches.length} 处命中</span>
            </div>
            <div className="io-pane-actions">
              <button
                type="button"
                className="io-pane-btn"
                title="提取并复制全部匹配项"
                disabled={result.matches.length === 0}
                onClick={async () => {
                  if (matchedListText && (await copyText(matchedListText))) {
                    toast(`已提取并复制 ${result.matches.length} 项匹配内容`);
                  }
                }}
              >
                <Copy size={11} /> 提取
              </button>
              <button
                type="button"
                className="io-pane-btn accent"
                title="将匹配项送入文本编辑器"
                disabled={result.matches.length === 0}
                onClick={() => {
                  writeEditorHandoff(matchedListText, 'regex-matches.txt');
                  navigate('/tools/text-editor', { newTab: true });
                }}
              >
                <FilePenLine size={11} /> 编辑器
              </button>
            </div>
          </div>
          <pre className="io-pre mono">{highlighted}</pre>
        </div>
      </div>

      {showReplace && (
        <div className="card stack" style={{ gap: 10 }}>
          <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center' }}>
            <label className="label" style={{ margin: 0 }}>替换模板（支持 $&amp;、$1、$2）</label>
            <CopyButton text={result.replaced} label="复制替换结果" />
          </div>
          <input className="input mono" value={replacement} onChange={(e) => setReplacement(e.target.value)} />
          <div className="io-pane" style={{ height: 'clamp(160px, 24vh, 300px)' }}>
            <pre className="io-pre mono">{result.replaced}</pre>
          </div>
        </div>
      )}

      {result.matches.length > 0 && (
        <div className="card card-tight">
          <div className="table-wrap">
            <table className="np-table">
              <thead>
                <tr><th>#</th><th>位置</th><th>匹配内容</th><th>捕获组</th></tr>
              </thead>
              <tbody>
                {result.matches.slice(0, 100).map((m, i) => (
                  <tr key={i}>
                    <td className="mono">{i + 1}</td>
                    <td className="mono">{m.index}..{m.index + m.text.length}</td>
                    <td className="mono">{m.text}</td>
                    <td className="mono" style={{ color: 'var(--muted)' }}>
                      {m.groups.length ? m.groups.map((g, gi) => `$${gi + 1}=${g}`).join('  ') : '—'}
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

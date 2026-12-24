import React, { useEffect, useState } from 'react';
import {
  AlertTriangle,
  Camera,
  Download,
  FolderOpen,
  Plus,
  Radio,
  ShieldAlert,
  Sparkles,
  Trash2,
  X,
} from 'lucide-react';
import {
  DEFAULT_HIGHLIGHT_RULES,
  HIGHLIGHT_SWATCHES,
  type HighlightRule,
  type PastePlan,
  type QuickButton,
} from '../../utils/terminalHelpers';

const ModalShell: React.FC<{
  title: string;
  tone?: 'normal' | 'warn' | 'err';
  width?: number;
  onClose: () => void;
  children: React.ReactNode;
}> = ({ title, tone = 'normal', width = 520, onClose, children }) => {
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') onClose();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [onClose]);

  const titleColor =
    tone === 'err' ? 'var(--err)' : tone === 'warn' ? 'var(--warn)' : 'var(--ink)';

  return (
    <div
      role="dialog"
      aria-modal="true"
      onClick={onClose}
      style={{
        position: 'fixed',
        inset: 0,
        zIndex: 90,
        background: 'rgba(15, 23, 42, 0.56)',
        backdropFilter: 'blur(3px)',
        display: 'flex',
        alignItems: 'center',
        justifyContent: 'center',
        padding: 16,
      }}
    >
      <div
        className="card"
        onClick={(e) => e.stopPropagation()}
        style={{
          width: '100%',
          maxWidth: width,
          maxHeight: '86vh',
          overflowY: 'auto',
          margin: 0,
          boxShadow: '0 24px 60px rgba(0, 0, 0, 0.35)',
        }}
      >
        <div
          className="row"
          style={{ justifyContent: 'space-between', alignItems: 'center', marginBottom: 12 }}
        >
          <div
            className="row"
            style={{ gap: 8, alignItems: 'center', fontWeight: 700, fontSize: 15, color: titleColor }}
          >
            {tone === 'err' && <ShieldAlert size={18} />}
            {tone === 'warn' && <AlertTriangle size={18} />}
            <span>{title}</span>
          </div>
          <button type="button" className="btn btn-sm btn-ghost" onClick={onClose} aria-label="关闭">
            <X size={14} />
          </button>
        </div>
        {children}
      </div>
    </div>
  );
};

// 1. Multiline Paste Safety Confirmation Modal
export const PasteConfirmModal: React.FC<{
  plan: PastePlan;
  onClose: () => void;
  onPutInEditor: (text: string) => void;
  onOpenSlowPaste: (text: string) => void;
  onDirectPaste: (stripTrailingEnter: boolean) => void;
}> = ({ plan, onClose, onPutInEditor, onOpenSlowPaste, onDirectPaste }) => {
  const [stripTrailing, setStripTrailing] = useState(true);
  const lines = plan.trimmedEnd.split('\n');
  const preview = lines.slice(0, 12).join('\n');
  const more = lines.length > 12 ? `\n...（其余 ${lines.length - 12} 行已折叠）` : '';

  return (
    <ModalShell
      title={`多行粘贴安全确认（${plan.lineCount} 行）`}
      tone="warn"
      width={540}
      onClose={onClose}
    >
      <div className="stack" style={{ gap: 10 }}>
        <p style={{ margin: 0, fontSize: 13, color: 'var(--ink-2)', lineHeight: 1.5 }}>
          检测到剪贴板包含多行内容或末尾回车，直接粘贴到交换机/服务器会逐行立即执行。建议先放入底部命令行自由修改，或使用安全慢粘贴。
        </p>
        <pre
          className="mono"
          style={{
            margin: 0,
            padding: 10,
            borderRadius: 8,
            background: 'var(--surface-2)',
            border: '1px solid var(--border)',
            maxHeight: 180,
            overflow: 'auto',
            fontSize: 12,
            whiteSpace: 'pre-wrap',
            wordBreak: 'break-all',
          }}
        >
          {preview}
          {more}
        </pre>
        {plan.hadTrailingNewline && (
          <label
            className="row"
            style={{ gap: 8, fontSize: 12.5, cursor: 'pointer', userSelect: 'none' }}
          >
            <input
              type="checkbox"
              checked={stripTrailing}
              onChange={(e) => setStripTrailing(e.target.checked)}
            />
            <span>去除末尾回车（防止最后一行自动执行）</span>
          </label>
        )}
        <div
          className="row-wrap"
          style={{ justifyContent: 'flex-end', gap: 8, marginTop: 4 }}
        >
          <button type="button" className="btn btn-sm" onClick={onClose}>
            取消
          </button>
          <button
            type="button"
            className="btn btn-sm"
            onClick={() => onDirectPaste(stripTrailing)}
          >
            直接粘贴
          </button>
          <button
            type="button"
            className="btn btn-sm"
            onClick={() => onOpenSlowPaste(plan.trimmedEnd)}
          >
            安全慢粘贴…
          </button>
          <button
            type="button"
            className="btn btn-sm btn-primary"
            onClick={() => onPutInEditor(plan.trimmedEnd)}
          >
            放入底部命令行编辑
          </button>
        </div>
      </div>
    </ModalShell>
  );
};

// 2. Slow-Paste Modal
export const SlowPasteModal: React.FC<{
  initialText: string;
  onClose: () => void;
  onStart: (text: string, lineDelayMs: number, charDelayMs: number) => void;
}> = ({ initialText, onClose, onStart }) => {
  const [text, setText] = useState(initialText);
  const [lineDelayMs, setLineDelayMs] = useState(120);
  const [charDelayMs, setCharDelayMs] = useState(0);

  const lineCount = text.trim() ? text.replace(/\r\n|\r/g, '\n').split('\n').length : 0;

  return (
    <ModalShell title="安全慢粘贴（逐行 / 逐字延时下发）" width={560} onClose={onClose}>
      <div className="stack" style={{ gap: 10 }}>
        <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center' }}>
          <span style={{ fontSize: 12.5, color: 'var(--muted)' }}>
            适合 9600 波特率 Console / 老旧交换机批量刷配置，发送中可随时中止
          </span>
          <button
            type="button"
            className="btn btn-sm"
            onClick={() => {
              if (navigator.clipboard?.readText) {
                void navigator.clipboard.readText().then((t) => {
                  if (t) setText(t);
                });
              }
            }}
          >
            读取剪贴板
          </button>
        </div>
        <textarea
          className="input mono"
          rows={7}
          value={text}
          onChange={(e) => setText(e.target.value)}
          placeholder="在此粘贴或修改待下发的多行命令..."
        />
        <div className="grid-2">
          <div>
            <label className="field-label">行间隔（ms，推荐 80–300）</label>
            <input
              type="number"
              className="input input-sm mono"
              min={0}
              max={5000}
              step={20}
              value={lineDelayMs}
              onChange={(e) => setLineDelayMs(Math.max(0, Number(e.target.value) || 0))}
            />
          </div>
          <div>
            <label className="field-label">字符间隔（ms，串口丢字时设 5–20）</label>
            <input
              type="number"
              className="input input-sm mono"
              min={0}
              max={500}
              step={5}
              value={charDelayMs}
              onChange={(e) => setCharDelayMs(Math.max(0, Number(e.target.value) || 0))}
            />
          </div>
        </div>
        <div className="row" style={{ justifyContent: 'space-between', alignItems: 'center', marginTop: 4 }}>
          <span className="mono" style={{ fontSize: 12, color: 'var(--muted)' }}>
            共 {lineCount} 行
          </span>
          <div className="row" style={{ gap: 8 }}>
            <button type="button" className="btn btn-sm" onClick={onClose}>
              取消
            </button>
            <button
              type="button"
              className="btn btn-sm btn-primary"
              disabled={!text.trim()}
              onClick={() => onStart(text, lineDelayMs, charDelayMs)}
            >
              开始发送
            </button>
          </div>
        </div>
      </div>
    </ModalShell>
  );
};

// 3. Export & Live Record Log Modal
export const LogModal: React.FC<{
  mode: 'export' | 'record';
  hostLabel: string;
  isRecording: boolean;
  recordingPath: string | null;
  native: boolean;
  onClose: () => void;
  onExportNow: (opts: { filename: string; stripAnsi: boolean; timestamps: boolean }) => void;
  onStartRecord: (opts: { template: string; stripAnsi: boolean; timestamps: boolean }) => void;
  onStopRecord: () => void;
  onOpenLogDir: () => void;
}> = ({
  mode: initialMode,
  hostLabel,
  isRecording,
  recordingPath,
  native,
  onClose,
  onExportNow,
  onStartRecord,
  onStopRecord,
  onOpenLogDir,
}) => {
  const [tab, setTab] = useState<'export' | 'record'>(initialMode);
  const [stripAnsiOpt, setStripAnsiOpt] = useState(true);
  const [timestampsOpt, setTimestampsOpt] = useState(false);
  const [template, setTemplate] = useState('%H_%Y%M%D_%h%m%s.log');
  const now = new Date();
  const p2 = (n: number) => String(n).padStart(2, '0');
  const safeHost = (hostLabel || 'session').replace(/[^A-Za-z0-9._-]+/g, '_').replace(/^_+|_+$/g, '') || 'session';
  const defaultExportName = `${safeHost}_${now.getFullYear()}${p2(now.getMonth() + 1)}${p2(now.getDate())}_${p2(now.getHours())}${p2(now.getMinutes())}${p2(now.getSeconds())}.log`;
  const [filename, setFilename] = useState(defaultExportName);

  const previewTemplate = template
    .replace(/%Y/g, String(now.getFullYear()))
    .replace(/%M/g, p2(now.getMonth() + 1))
    .replace(/%D/g, p2(now.getDate()))
    .replace(/%h/g, p2(now.getHours()))
    .replace(/%m/g, p2(now.getMinutes()))
    .replace(/%s/g, p2(now.getSeconds()))
    .replace(/%H/g, safeHost);

  return (
    <ModalShell title="会话日志导出与实时录制" width={520} onClose={onClose}>
      <div className="stack" style={{ gap: 12 }}>
        <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center' }}>
          <div className="seg">
            <button
              type="button"
              className={`seg-btn${tab === 'export' ? ' active' : ''}`}
              onClick={() => setTab('export')}
            >
              <Download size={13} /> 导出当前日志
            </button>
            <button
              type="button"
              className={`seg-btn${tab === 'record' ? ' active' : ''}`}
              onClick={() => setTab('record')}
            >
              <Radio size={13} /> 实时录制会话
            </button>
          </div>
          {native && (
            <button type="button" className="btn btn-sm" onClick={onOpenLogDir}>
              <FolderOpen size={13} /> 打开日志目录
            </button>
          )}
        </div>

        {tab === 'export' ? (
          <div className="stack" style={{ gap: 10 }}>
            <div>
              <label className="field-label">导出文件名（保存至 Downloads/NetPulse-Logs）</label>
              <input
                className="input input-sm mono"
                value={filename}
                onChange={(e) => setFilename(e.target.value)}
              />
            </div>
            <label className="row" style={{ gap: 8, fontSize: 12.5, cursor: 'pointer' }}>
              <input
                type="checkbox"
                checked={stripAnsiOpt}
                onChange={(e) => setStripAnsiOpt(e.target.checked)}
              />
              <span>去除 ANSI 颜色控制符（推荐，便于记事本/工单直接阅读）</span>
            </label>
            <label className="row" style={{ gap: 8, fontSize: 12.5, cursor: 'pointer' }}>
              <input
                type="checkbox"
                checked={timestampsOpt}
                onChange={(e) => setTimestampsOpt(e.target.checked)}
              />
              <span>每行附加导出时间戳</span>
            </label>
            <div className="row" style={{ justifyContent: 'flex-end', gap: 8, marginTop: 4 }}>
              <button type="button" className="btn btn-sm" onClick={onClose}>
                取消
              </button>
              <button
                type="button"
                className="btn btn-sm btn-primary"
                onClick={() =>
                  onExportNow({
                    filename: filename.trim() || defaultExportName,
                    stripAnsi: stripAnsiOpt,
                    timestamps: timestampsOpt,
                  })
                }
              >
                <Download size={13} /> 立即导出保存
              </button>
            </div>
          </div>
        ) : (
          <div className="stack" style={{ gap: 10 }}>
            {isRecording ? (
              <>
                <div
                  style={{
                    padding: 10,
                    borderRadius: 8,
                    background: 'var(--err-soft)',
                    border: '1px solid var(--err)',
                    fontSize: 12.5,
                  }}
                >
                  <strong>● 正在实时录制会话日志</strong>
                  <div className="mono" style={{ marginTop: 4, fontSize: 11.5, wordBreak: 'break-all' }}>
                    {recordingPath}
                  </div>
                </div>
                <div className="row" style={{ justifyContent: 'flex-end', gap: 8 }}>
                  <button type="button" className="btn btn-sm" onClick={onClose}>
                    关闭
                  </button>
                  <button type="button" className="btn btn-sm btn-danger" onClick={onStopRecord}>
                    停止录制
                  </button>
                </div>
              </>
            ) : (
              <>
                <div>
                  <label className="field-label">
                    文件名模板（支持 %H 主机 · %Y %M %D %h %m %s）
                  </label>
                  <input
                    className="input input-sm mono"
                    value={template}
                    onChange={(e) => setTemplate(e.target.value)}
                  />
                  <div className="mono" style={{ fontSize: 11.5, color: 'var(--muted)', marginTop: 4 }}>
                    预览：{previewTemplate}
                  </div>
                </div>
                <label className="row" style={{ gap: 8, fontSize: 12.5, cursor: 'pointer' }}>
                  <input
                    type="checkbox"
                    checked={stripAnsiOpt}
                    onChange={(e) => setStripAnsiOpt(e.target.checked)}
                  />
                  <span>去除 ANSI 颜色控制符</span>
                </label>
                <label className="row" style={{ gap: 8, fontSize: 12.5, cursor: 'pointer' }}>
                  <input
                    type="checkbox"
                    checked={timestampsOpt}
                    onChange={(e) => setTimestampsOpt(e.target.checked)}
                  />
                  <span>每行附加本地时间戳 ([YYYY-MM-DD HH:mm:ss])</span>
                </label>
                <div className="row" style={{ justifyContent: 'flex-end', gap: 8, marginTop: 4 }}>
                  <button type="button" className="btn btn-sm" onClick={onClose}>
                    取消
                  </button>
                  <button
                    type="button"
                    className="btn btn-sm btn-primary"
                    onClick={() =>
                      onStartRecord({
                        template: template.trim() || '%H_%Y%M%D_%h%m%s.log',
                        stripAnsi: stripAnsiOpt,
                        timestamps: timestampsOpt,
                      })
                    }
                  >
                    开始会话日志录制
                  </button>
                </div>
              </>
            )}
          </div>
        )}
      </div>
    </ModalShell>
  );
};

// 4. Custom Highlight Rules Modal
export const HighlightRulesModal: React.FC<{
  rules: HighlightRule[];
  onClose: () => void;
  onSave: (next: HighlightRule[]) => void;
}> = ({ rules, onClose, onSave }) => {
  const [draft, setDraft] = useState<HighlightRule[]>(() => rules.map((r) => ({ ...r })));
  const [name, setName] = useState('');
  const [pattern, setPattern] = useState('');
  const [ansiCode, setAnsiCode] = useState('1;36');
  const [err, setErr] = useState<string | null>(null);

  const addRule = () => {
    if (!name.trim() || !pattern.trim()) {
      setErr('请填写规则名称与正则表达式');
      return;
    }
    try {
      // eslint-disable-next-line no-new
      new RegExp(pattern.trim(), 'gi');
    } catch {
      setErr('正则表达式语法无效，请检查');
      return;
    }
    setErr(null);
    setDraft((prev) => [
      ...prev,
      {
        id: `hl-custom-${Date.now()}`,
        name: name.trim(),
        pattern: pattern.trim(),
        ansiCode,
        enabled: true,
      },
    ]);
    setName('');
    setPattern('');
  };

  return (
    <ModalShell title="关键字高亮规则（SecureCRT 风格）" width={620} onClose={onClose}>
      <div className="stack" style={{ gap: 10 }}>
        <div className="stack" style={{ gap: 6, maxHeight: 260, overflowY: 'auto' }}>
          {draft.map((r, idx) => {
            const swatch = HIGHLIGHT_SWATCHES.find((s) => s.ansiCode === r.ansiCode);
            return (
              <div
                key={r.id}
                className="row"
                style={{
                  gap: 8,
                  padding: '6px 8px',
                  borderRadius: 8,
                  background: 'var(--surface-2)',
                  border: '1px solid var(--border)',
                  alignItems: 'center',
                }}
              >
                <input
                  type="checkbox"
                  checked={r.enabled}
                  onChange={(e) =>
                    setDraft((prev) =>
                      prev.map((x, i) => (i === idx ? { ...x, enabled: e.target.checked } : x)),
                    )
                  }
                />
                <span
                  style={{
                    width: 10,
                    height: 10,
                    borderRadius: '50%',
                    background: swatch?.color ?? '#38bdf8',
                    flexShrink: 0,
                  }}
                />
                <div style={{ flex: 1, minWidth: 0 }}>
                  <div style={{ fontSize: 12.5, fontWeight: 600 }}>{r.name}</div>
                  <div
                    className="mono"
                    style={{
                      fontSize: 11,
                      color: 'var(--muted)',
                      overflow: 'hidden',
                      textOverflow: 'ellipsis',
                      whiteSpace: 'nowrap',
                    }}
                  >
                    {r.pattern}
                  </div>
                </div>
                <button
                  type="button"
                  className="btn btn-sm btn-ghost"
                  onClick={() => setDraft((prev) => prev.filter((_, i) => i !== idx))}
                  title="删除规则"
                >
                  <Trash2 size={12} />
                </button>
              </div>
            );
          })}
        </div>

        <div
          style={{
            padding: 10,
            borderRadius: 8,
            border: '1px solid var(--border)',
            background: 'var(--surface-2)',
          }}
        >
          <div style={{ fontSize: 12, fontWeight: 700, marginBottom: 8 }}>新增高亮规则</div>
          <div className="grid-2" style={{ gap: 8 }}>
            <input
              className="input input-sm"
              value={name}
              onChange={(e) => setName(e.target.value)}
              placeholder="规则名称（如 BGP 状态）"
            />
            <input
              className="input input-sm mono"
              value={pattern}
              onChange={(e) => setPattern(e.target.value)}
              placeholder="正则表达式（忽略大小写）"
            />
          </div>
          <div className="row-wrap" style={{ gap: 6, marginTop: 8, alignItems: 'center' }}>
            {HIGHLIGHT_SWATCHES.map((s) => (
              <button
                key={s.ansiCode}
                type="button"
                className={`chip${ansiCode === s.ansiCode ? ' active' : ''}`}
                style={{ fontSize: 11, display: 'inline-flex', alignItems: 'center', gap: 4 }}
                onClick={() => setAnsiCode(s.ansiCode)}
              >
                <span style={{ width: 8, height: 8, borderRadius: '50%', background: s.color }} />
                {s.name}
              </button>
            ))}
            <button
              type="button"
              className="btn btn-sm"
              style={{ marginLeft: 'auto' }}
              onClick={addRule}
            >
              <Plus size={12} /> 添加规则
            </button>
          </div>
          {err && <div style={{ fontSize: 12, color: 'var(--err)', marginTop: 6 }}>{err}</div>}
        </div>

        <div className="row" style={{ justifyContent: 'space-between', marginTop: 4 }}>
          <button
            type="button"
            className="btn btn-sm"
            onClick={() => setDraft(DEFAULT_HIGHLIGHT_RULES.map((r) => ({ ...r })))}
          >
            恢复默认
          </button>
          <div className="row" style={{ gap: 8 }}>
            <button type="button" className="btn btn-sm" onClick={onClose}>
              取消
            </button>
            <button
              type="button"
              className="btn btn-sm btn-primary"
              onClick={() => onSave(draft)}
            >
              <Sparkles size={13} /> 保存并应用
            </button>
          </div>
        </div>
      </div>
    </ModalShell>
  );
};

// 5. Capture Config Snapshot Modal
export const SnapshotCaptureModal: React.FC<{
  defaultDevice: string;
  defaultHost: string;
  initialContent: string;
  onClose: () => void;
  onSave: (params: { deviceName: string; hostIp: string; label: string; content: string }) => void;
}> = ({ defaultDevice, defaultHost, initialContent, onClose, onSave }) => {
  const [deviceName, setDeviceName] = useState(defaultDevice);
  const [hostIp, setHostIp] = useState(defaultHost);
  const [label, setLabel] = useState(`割接基线 ${new Date().toTimeString().slice(0, 8)}`);
  const [content, setContent] = useState(initialContent);

  return (
    <ModalShell title="从终端缓冲抓取配置快照" width={600} onClose={onClose}>
      <div className="stack" style={{ gap: 10 }}>
        <div className="grid-3">
          <div>
            <label className="field-label">设备名称</label>
            <input
              className="input input-sm"
              value={deviceName}
              onChange={(e) => setDeviceName(e.target.value)}
              placeholder="如 WX-4F-187"
            />
          </div>
          <div>
            <label className="field-label">主机 IP</label>
            <input
              className="input input-sm mono"
              value={hostIp}
              onChange={(e) => setHostIp(e.target.value)}
              placeholder="10.0.0.1"
            />
          </div>
          <div>
            <label className="field-label">快照备注</label>
            <input
              className="input input-sm"
              value={label}
              onChange={(e) => setLabel(e.target.value)}
              placeholder="割接前基线"
            />
          </div>
        </div>
        <div>
          <label className="field-label">配置正文（可删减首尾登录提示，将归档至「资产与快照」）</label>
          <textarea
            className="input mono"
            rows={10}
            value={content}
            onChange={(e) => setContent(e.target.value)}
          />
        </div>
        <div className="row" style={{ justifyContent: 'flex-end', gap: 8 }}>
          <button type="button" className="btn btn-sm" onClick={onClose}>
            取消
          </button>
          <button
            type="button"
            className="btn btn-sm btn-primary"
            disabled={!content.trim()}
            onClick={() => onSave({ deviceName, hostIp, label, content })}
          >
            <Camera size={13} /> 保存配置快照
          </button>
        </div>
      </div>
    </ModalShell>
  );
};

// 6. Add Custom Quick Button Modal
export const AddQuickButtonModal: React.FC<{
  groups: string[];
  onClose: () => void;
  onAdd: (btn: QuickButton) => void;
}> = ({ groups, onClose, onAdd }) => {
  const [group, setGroup] = useState(groups[0] || '通用');
  const [label, setLabel] = useState('');
  const [command, setCommand] = useState('');

  return (
    <ModalShell title="新增自定义快捷命令按钮" width={480} onClose={onClose}>
      <div className="stack" style={{ gap: 10 }}>
        <div className="grid-2">
          <div>
            <label className="field-label">所属分组</label>
            <input
              className="input input-sm"
              value={group}
              onChange={(e) => setGroup(e.target.value)}
              placeholder="Huawei / H3C / Cisco / Linux / 自定义"
            />
          </div>
          <div>
            <label className="field-label">按钮标题</label>
            <input
              className="input input-sm"
              value={label}
              onChange={(e) => setLabel(e.target.value)}
              placeholder="如 查看 BGP 邻居"
            />
          </div>
        </div>
        <div>
          <label className="field-label">命令模板（支持 \r 回车、\p 停顿 1 秒）</label>
          <textarea
            className="input mono"
            rows={3}
            value={command}
            onChange={(e) => setCommand(e.target.value)}
            placeholder="display bgp peer\r"
          />
        </div>
        <div className="row" style={{ justifyContent: 'flex-end', gap: 8 }}>
          <button type="button" className="btn btn-sm" onClick={onClose}>
            取消
          </button>
          <button
            type="button"
            className="btn btn-sm btn-primary"
            disabled={!label.trim() || !command.trim()}
            onClick={() =>
              onAdd({
                id: `qb_${Date.now()}`,
                group: group.trim() || '通用',
                label: label.trim(),
                command,
              })
            }
          >
            添加按钮
          </button>
        </div>
      </div>
    </ModalShell>
  );
};

// 7. SSH TOFU Host Key Verification / MITM Warning Modal
export const TofuConfirmModal: React.FC<{
  kind: 'unknown' | 'mismatch';
  endpoint: string;
  keyType: string;
  fingerprint: string;
  expectedFingerprint?: string;
  onReject: () => void;
  onTrust: () => void;
}> = ({ kind, endpoint, keyType, fingerprint, expectedFingerprint, onReject, onTrust }) => (
  <ModalShell
    title={kind === 'mismatch' ? 'SSH 主机密钥发生变更（高危警告）' : '首次连接 SSH 主机指纹确认 (TOFU)'}
    tone={kind === 'mismatch' ? 'err' : 'warn'}
    width={540}
    onClose={onReject}
  >
    <div className="stack" style={{ gap: 10 }}>
      <p style={{ margin: 0, fontSize: 13, color: 'var(--ink-2)', lineHeight: 1.5 }}>
        {kind === 'mismatch'
          ? '远端主机公钥指纹与历史记录不一致！可能存在中间人攻击 (MITM) 或设备已重装系统。密码/私钥尚未发送。'
          : '尚未记录该主机的公钥指纹，请核对后决定是否信任并继续认证（密码/私钥尚未发送）：'}
      </p>
      <div
        className="mono"
        style={{
          padding: 10,
          borderRadius: 8,
          background: kind === 'mismatch' ? 'var(--err-soft)' : 'var(--surface-2)',
          border: `1px solid ${kind === 'mismatch' ? 'var(--err)' : 'var(--border)'}`,
          fontSize: 12,
          lineHeight: 1.6,
          wordBreak: 'break-all',
        }}
      >
        <div>目标：{endpoint}</div>
        <div>算法：{keyType}</div>
        <div>当前指纹：{fingerprint}</div>
        {expectedFingerprint && <div style={{ color: 'var(--err)' }}>历史指纹：{expectedFingerprint}</div>}
      </div>
      <div className="row" style={{ justifyContent: 'flex-end', gap: 8, marginTop: 4 }}>
        <button type="button" className="btn btn-sm" onClick={onReject}>
          拒绝连接
        </button>
        <button
          type="button"
          className={`btn btn-sm ${kind === 'mismatch' ? 'btn-danger' : 'btn-primary'}`}
          onClick={onTrust}
        >
          {kind === 'mismatch' ? '仍要信任并覆盖' : '信任并连接'}
        </button>
      </div>
    </div>
  </ModalShell>
);

// 8. Multi-Tab Broadcast Confirmation Modal
export const BroadcastConfirmModal: React.FC<{
  command: string;
  targets: Array<{ sessionId: string; title: string }>;
  onCancel: () => void;
  onConfirm: () => void;
}> = ({ command, targets, onCancel, onConfirm }) => (
  <ModalShell title="确认广播命令至多台终端" tone="err" width={500} onClose={onCancel}>
    <div className="stack" style={{ gap: 10 }}>
      <div style={{ fontSize: 13, color: 'var(--ink-2)' }}>
        即将向 <strong>{targets.length}</strong> 个已连接终端同时发送以下内容：
      </div>
      <pre
        className="mono"
        style={{
          margin: 0,
          padding: 10,
          borderRadius: 8,
          background: 'var(--err-soft)',
          border: '1px solid var(--err)',
          color: 'var(--err)',
          maxHeight: 160,
          overflow: 'auto',
          fontSize: 12,
        }}
      >
        {command}
      </pre>
      <div style={{ fontSize: 12, color: 'var(--muted)' }}>
        目标标签：{targets.map((t) => t.title).join('、')}
      </div>
      <div className="row" style={{ justifyContent: 'flex-end', gap: 8 }}>
        <button type="button" className="btn btn-sm" onClick={onCancel}>
          取消
        </button>
        <button type="button" className="btn btn-sm btn-danger" onClick={onConfirm}>
          确认广播发送
        </button>
      </div>
    </div>
  </ModalShell>
);

// 9. Session Templates JSON Import Modal
export const ProfileImportModal: React.FC<{
  onClose: () => void;
  onImport: (jsonText: string) => void;
}> = ({ onClose, onImport }) => {
  const [text, setText] = useState('');
  return (
    <ModalShell title="导入会话模板 JSON（无凭据）" width={520} onClose={onClose}>
      <div className="stack" style={{ gap: 10 }}>
        <p style={{ margin: 0, fontSize: 12.5, color: 'var(--muted)' }}>
          仅导入主机、端口、用户名、分组、串口与字符集参数，自动剔除任何密码或私钥字段。
        </p>
        <textarea
          className="input mono"
          rows={7}
          value={text}
          onChange={(e) => setText(e.target.value)}
          placeholder="粘贴导出的 JSON 数组..."
        />
        <div className="row" style={{ justifyContent: 'flex-end', gap: 8 }}>
          <button type="button" className="btn btn-sm" onClick={onClose}>
            取消
          </button>
          <button
            type="button"
            className="btn btn-sm btn-primary"
            disabled={!text.trim()}
            onClick={() => onImport(text)}
          >
            导入合并
          </button>
        </div>
      </div>
    </ModalShell>
  );
};

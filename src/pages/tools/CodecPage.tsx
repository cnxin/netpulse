import React, { useEffect, useMemo, useState } from 'react';
import {
  ArrowLeftRight,
  Copy,
  FilePenLine,
  Maximize2,
  Minimize2,
  RefreshCw,
  Trash2,
} from 'lucide-react';
import { CODEC_TABS } from '../../data/tools';
import { useApp } from '../../context/AppContext';
import {
  aesDecrypt,
  aesEncrypt,
  base64ToUtf8,
  decodeJwt,
  digestHex,
  domainToAscii,
  domainToUnicode,
  escapeHtml,
  escapeUnicode,
  formatBigIntRadix,
  generateRandomSecret,
  generateUuidV4,
  hmacHex,
  md5Hex,
  parseBigIntRadix,
  unescapeHtml,
  unescapeUnicode,
  utf8ToBase64,
  type AesMode,
} from '../../utils/crypto';
import { copyText, relativeTimeZh } from '../../utils/format';
import { writeEditorHandoff } from '../../utils/terminalHelpers';
import { Banner, CopyButton, Copyable, PageHeader, Pill } from '../../components/ui';
import { SubTabRail, type SubTabItem } from '../../components/SubTabRail';
import { CodecRecipePanel } from './CodecRecipePanel';

const LIVE_SYNC_CHAR_LIMIT = 100_000;

function formatTextStats(text: string): string {
  if (!text) return '0 行 · 0 B';
  const lines = text.split('\n').length;
  const bytes = new TextEncoder().encode(text).length;
  const sizeStr =
    bytes >= 1024 * 1024
      ? `${(bytes / (1024 * 1024)).toFixed(2)} MB`
      : bytes >= 1024
        ? `${(bytes / 1024).toFixed(1)} KB`
        : `${bytes} B`;
  return `${lines} 行 · ${text.length} 字 · ${sizeStr}`;
}

export const CodecPage: React.FC = () => {
  const { route, navigate, toast } = useApp();
  const sub = route.path.split('/')[3] || 'hash';
  const activeTab = CODEC_TABS.some((t) => t.id === sub) ? sub : 'hash';

  // Shared UX state: single-pane focus/expand & smart live-sync (<= 100 KB auto-updates)
  const [expandPane, setExpandPane] = useState<'both' | 'left' | 'right'>('both');
  const [liveSync, setLiveSync] = useState(true);

  useEffect(() => {
    setExpandPane('both');
  }, [activeTab]);

  const cycleExpand = () => {
    setExpandPane((prev) => (prev === 'both' ? 'left' : prev === 'left' ? 'right' : 'both'));
  };

  const handleCopy = async (text: string, msg: string) => {
    if (!text) {
      toast('内容为空');
      return;
    }
    if (await copyText(text)) toast(msg);
  };

  const sendToEditor = (text: string, title: string) => {
    if (!text) {
      toast('内容为空，无法送入编辑器');
      return;
    }
    writeEditorHandoff(text, title);
    navigate('/tools/text-editor', { newTab: true });
  };

  // Hash / HMAC
  const [hashInput, setHashInput] = useState('NetPulse');
  const [hmacKey, setHmacKey] = useState('');
  const [hashes, setHashes] = useState<Record<string, string>>({});
  const [hashErr, setHashErr] = useState<string | null>(null);

  useEffect(() => {
    if (activeTab !== 'hash') return;
    let alive = true;
    setHashErr(null);
    (async () => {
      try {
        const out: Record<string, string> = { MD5: md5Hex(hashInput) };
        const [s1, s256, s384, s512] = await Promise.all([
          digestHex('SHA-1', hashInput),
          digestHex('SHA-256', hashInput),
          digestHex('SHA-384', hashInput),
          digestHex('SHA-512', hashInput),
        ]);
        out['SHA-1'] = s1;
        out['SHA-256'] = s256;
        out['SHA-384'] = s384;
        out['SHA-512'] = s512;
        if (hmacKey) {
          out['HMAC-SHA256'] = await hmacHex('SHA-256', hmacKey, hashInput);
          out['HMAC-SHA512'] = await hmacHex('SHA-512', hmacKey, hashInput);
        }
        if (alive) setHashes(out);
      } catch (err) {
        if (alive) {
          setHashes({ MD5: md5Hex(hashInput) });
          setHashErr(err instanceof Error ? err.message : String(err));
        }
      }
    })();
    return () => { alive = false; };
  }, [activeTab, hashInput, hmacKey]);

  // AES
  const [aesMode, setAesMode] = useState<AesMode>('AES-256-GCM');
  const [aesKey, setAesKey] = useState('');
  const [aesPlain, setAesPlain] = useState('Hello NetPulse Web');
  const [aesCipher, setAesCipher] = useState('');
  const [aesIv, setAesIv] = useState('');
  const [aesSalt, setAesSalt] = useState('');
  const [aesErr, setAesErr] = useState<string | null>(null);

  // Time
  const [nowMs, setNowMs] = useState(() => Date.now());
  const [tsInput, setTsInput] = useState(() => String(Math.floor(Date.now() / 1000)));
  const [dateInput, setDateInput] = useState(() => new Date().toISOString().slice(0, 19).replace('T', ' '));

  useEffect(() => {
    if (activeTab !== 'time') return;
    const t = window.setInterval(() => setNowMs(Date.now()), 1000);
    return () => window.clearInterval(t);
  }, [activeTab]);

  useEffect(() => {
    if (route.query && activeTab === 'time') setTsInput(route.query);
  }, [route.query, activeTab]);

  const parsedTs = useMemo(() => {
    const s = tsInput.trim();
    if (!/^-?\d+$/.test(s)) return null;
    const n = Number(s);
    const ms = Math.abs(n) < 1e12 ? n * 1000 : n;
    const d = new Date(ms);
    return Number.isNaN(d.getTime()) ? null : d;
  }, [tsInput]);

  const parsedDate = useMemo(() => {
    const d = new Date(dateInput.trim());
    return Number.isNaN(d.getTime()) ? null : d;
  }, [dateInput]);

  // UUID / Random
  const [uuidCount, setUuidCount] = useState(10);
  const [uuids, setUuids] = useState<string[]>(() => Array.from({ length: 10 }, generateUuidV4));
  const [pwLen, setPwLen] = useState(24);
  const [pwUpper, setPwUpper] = useState(true);
  const [pwLower, setPwLower] = useState(true);
  const [pwDigit, setPwDigit] = useState(true);
  const [pwSym, setPwSym] = useState(true);
  const [secret, setSecret] = useState(() =>
    generateRandomSecret(24, 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!@#$%^&*_-+=')
  );

  // Base64
  const [b64Plain, setB64Plain] = useState('NetPulse 网络工具箱');
  const [b64Encoded, setB64Encoded] = useState(() => utf8ToBase64('NetPulse 网络工具箱'));
  const [b64UrlSafe, setB64UrlSafe] = useState(false);
  const [b64Err, setB64Err] = useState<string | null>(null);
  const [b64SizeNotice, setB64SizeNotice] = useState(false);

  const onB64PlainChange = (val: string) => {
    setB64Plain(val);
    setB64Err(null);
    if (!liveSync) {
      setB64SizeNotice(false);
      return;
    }
    if (val.length > LIVE_SYNC_CHAR_LIMIT) {
      setB64SizeNotice(true);
      return;
    }
    setB64SizeNotice(false);
    setB64Encoded(utf8ToBase64(val, b64UrlSafe));
  };

  const onB64EncodedChange = (val: string) => {
    setB64Encoded(val);
    setB64Err(null);
    if (!liveSync) {
      setB64SizeNotice(false);
      return;
    }
    if (val.length > LIVE_SYNC_CHAR_LIMIT) {
      setB64SizeNotice(true);
      return;
    }
    setB64SizeNotice(false);
    if (!val.trim()) {
      setB64Plain('');
      return;
    }
    try {
      setB64Plain(base64ToUtf8(val));
    } catch {
      setB64Err('Base64 格式暂不完整或包含非法字符（粘贴完整后会自动解码）');
    }
  };

  // URL (now symmetric dual-pane editable!)
  const [urlIn, setUrlIn] = useState('https://example.com/search?q=网络工具&page=1&tag=dns');
  const [urlOut, setUrlOut] = useState(() => encodeURIComponent('https://example.com/search?q=网络工具&page=1&tag=dns'));
  const [urlErr, setUrlErr] = useState<string | null>(null);
  const urlQueryRows = useMemo(() => {
    try {
      const s = urlIn.trim();
      const qs = s.includes('?') ? s.slice(s.indexOf('?') + 1).split('#')[0] : s.includes('=') ? s : '';
      return qs ? Array.from(new URLSearchParams(qs).entries()) : [];
    } catch { return []; }
  }, [urlIn]);

  // Unicode
  const [uniPlain, setUniPlain] = useState('你好 NetPulse');
  const [uniEsc, setUniEsc] = useState(() => escapeUnicode('你好 NetPulse'));

  const onUniPlainChange = (val: string) => {
    setUniPlain(val);
    if (liveSync && val.length <= LIVE_SYNC_CHAR_LIMIT) {
      setUniEsc(escapeUnicode(val));
    }
  };

  const onUniEscChange = (val: string) => {
    setUniEsc(val);
    if (liveSync && val.length <= LIVE_SYNC_CHAR_LIMIT) {
      setUniPlain(unescapeUnicode(val));
    }
  };

  // HTML
  const [htmlPlain, setHtmlPlain] = useState('<div class="np">A & B</div>');
  const [htmlEsc, setHtmlEsc] = useState(() => escapeHtml('<div class="np">A & B</div>'));

  const onHtmlPlainChange = (val: string) => {
    setHtmlPlain(val);
    if (liveSync && val.length <= LIVE_SYNC_CHAR_LIMIT) {
      setHtmlEsc(escapeHtml(val));
    }
  };

  const onHtmlEscChange = (val: string) => {
    setHtmlEsc(val);
    if (liveSync && val.length <= LIVE_SYNC_CHAR_LIMIT) {
      setHtmlPlain(unescapeHtml(val));
    }
  };

  // Radix
  const [radixBase, setRadixBase] = useState(10);
  const [radixVal, setRadixVal] = useState('20261218');
  const radixResult = useMemo(() => {
    try {
      const n = parseBigIntRadix(radixVal, radixBase);
      return {
        err: null as string | null,
        rows: [2, 8, 10, 16, 36, 62].map((b) => ({ base: b, val: formatBigIntRadix(n, b) })),
      };
    } catch (err) {
      return { err: err instanceof Error ? err.message : '无效数值', rows: [] };
    }
  }, [radixVal, radixBase]);

  // JWT / Punycode
  const [jwtIn, setJwtIn] = useState('');
  const jwtRes = useMemo(() => {
    if (!jwtIn.trim()) return null;
    try { return { ok: true as const, data: decodeJwt(jwtIn) }; }
    catch (err) { return { ok: false as const, err: err instanceof Error ? err.message : '解析失败' }; }
  }, [jwtIn]);
  const [idnIn, setIdnIn] = useState('中文.example.com');
  const [idnOut, setIdnOut] = useState(() => domainToAscii('中文.example.com'));

  const currentMeta = CODEC_TABS.find((t) => t.id === activeTab)!;
  const expandLabel =
    expandPane === 'both' ? '放大单栏' : expandPane === 'left' ? '仅左侧（切右侧）' : '仅右侧（复原双栏）';

  const codecTabItems = useMemo<SubTabItem[]>(
    () =>
      CODEC_TABS.map((t) => ({
        id: t.id,
        label: t.label,
        description: t.subtitle,
        keywords: t.keywords,
      })),
    [],
  );

  return (
    <div className="stack">
      <PageHeader
        title="编码与加密（11 合一）"
        subtitle={currentMeta.subtitle}
        back
        badge={<Pill tone="ok">纯离线 · 零上传</Pill>}
      />

      {/* Horizontal swipeable rail + pinned right floating card-grid dropdown */}
      <SubTabRail
        items={codecTabItems}
        activeId={activeTab}
        onSelect={(id) => navigate(`/tools/codec/${id}`)}
        ariaLabel="编码与加密子工具"
        variant="chip"
        pickerMode="always"
        searchPlaceholder="搜索编解码（如 base64 / aes / jwt / 管道）..."
      />

      {activeTab === 'hash' && (
        <div className="stack">
          <div className="card stack" style={{ gap: 10 }}>
            <div className="io-pane" style={{ height: 'clamp(170px, 24vh, 300px)' }}>
              <div className="io-pane-head">
                <div className="io-pane-title">
                  <span className="io-pane-dot" />
                  <span>输入文本</span>
                  <span className="io-pane-meta">{formatTextStats(hashInput)}</span>
                </div>
                <div className="io-pane-actions">
                  <button type="button" className="io-pane-btn" onClick={() => void handleCopy(hashInput, '已复制输入文本')}>
                    <Copy size={11} /> 复制
                  </button>
                  <button type="button" className="io-pane-btn" onClick={() => setHashInput('')}>
                    <Trash2 size={11} /> 清空
                  </button>
                </div>
              </div>
              <textarea
                className="io-textarea mono"
                value={hashInput}
                onChange={(e) => setHashInput(e.target.value)}
                placeholder="粘贴或输入待计算摘要的文本..."
              />
            </div>
            <div>
              <label className="label">可选 HMAC 密钥（填写后自动计算 HMAC-SHA256 / 512）</label>
              <input className="input mono" value={hmacKey} onChange={(e) => setHmacKey(e.target.value)} placeholder="留空仅计算普通摘要" />
            </div>
          </div>
          {hashErr && <Banner tone="warn">{hashErr}</Banner>}
          <div className="card card-tight">
            <table className="np-table">
              <tbody>
                {Object.entries(hashes).map(([alg, val]) => (
                  <tr key={alg}>
                    <td style={{ width: 140 }}><Pill sq mono>{alg}</Pill></td>
                    <td><Copyable value={val} /></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}

      {activeTab === 'aes' && (
        <div className="stack">
          <div className="card stack" style={{ gap: 10 }}>
            <div className="grid-4">
              <div>
                <label className="label">加密模式</label>
                <select className="select select-sm mono" value={aesMode} onChange={(e) => setAesMode(e.target.value as AesMode)}>
                  <option value="AES-256-GCM">AES-256-GCM（推荐）</option>
                  <option value="AES-128-GCM">AES-128-GCM</option>
                  <option value="AES-256-CBC">AES-256-CBC</option>
                </select>
              </div>
              <div>
                <label className="label">口令 / 密钥（PBKDF2 100k）</label>
                <input className="input input-sm mono" type="password" value={aesKey} onChange={(e) => setAesKey(e.target.value)} placeholder="输入加密/解密口令" />
              </div>
              <div>
                <label className="label">IV (Hex)</label>
                <input className="input input-sm mono" value={aesIv} onChange={(e) => setAesIv(e.target.value)} placeholder="加密时自动生成" />
              </div>
              <div>
                <label className="label">Salt (Hex)</label>
                <input className="input input-sm mono" value={aesSalt} onChange={(e) => setAesSalt(e.target.value)} placeholder="加密时自动生成" />
              </div>
            </div>

            <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
              <div className="row-wrap" style={{ gap: 6 }}>
                <button
                  type="button"
                  className="btn btn-cta btn-sm"
                  onClick={async () => {
                    setAesErr(null);
                    try {
                      const r = await aesEncrypt(aesPlain, aesKey, aesMode);
                      setAesCipher(r.cipherB64);
                      setAesIv(r.ivHex);
                      setAesSalt(r.saltHex);
                    } catch (err) { setAesErr(err instanceof Error ? err.message : '加密失败'); }
                  }}
                >
                  加密 →
                </button>
                <button
                  type="button"
                  className="btn btn-sm btn-sq"
                  onClick={async () => {
                    setAesErr(null);
                    try {
                      setAesPlain(await aesDecrypt(aesCipher, aesKey, aesMode, aesIv, aesSalt));
                    } catch { setAesErr('解密失败：请检查口令、模式、IV、Salt 与密文是否匹配'); }
                  }}
                >
                  ← 解密
                </button>
                {aesCipher && (
                  <CopyButton
                    text={JSON.stringify({ mode: aesMode, salt: aesSalt, iv: aesIv, data: aesCipher })}
                    label="复制完整 JSON"
                  />
                )}
              </div>
              <button type="button" className="btn btn-sm btn-sq" onClick={cycleExpand}>
                {expandPane === 'both' ? <Maximize2 size={12} /> : <Minimize2 size={12} />} {expandLabel}
              </button>
            </div>

            <div className={`io-split${expandPane !== 'both' ? ' single-pane' : ''}`}>
              {expandPane !== 'right' && (
                <div className={`io-pane ${expandPane === 'left' ? 'io-h-expanded' : 'io-h-med'}`}>
                  <div className="io-pane-head">
                    <div className="io-pane-title">
                      <span className="io-pane-dot" />
                      <span>明文</span>
                      <span className="io-pane-meta">{formatTextStats(aesPlain)}</span>
                    </div>
                    <div className="io-pane-actions">
                      <button type="button" className="io-pane-btn" title="复制明文" onClick={() => void handleCopy(aesPlain, '已复制明文')}>
                        <Copy size={11} /> 复制
                      </button>
                      <button type="button" className="io-pane-btn" title="清空明文" onClick={() => setAesPlain('')}>
                        <Trash2 size={11} /> 清空
                      </button>
                      <button type="button" className="io-pane-btn accent" title="送入文本编辑器打开" onClick={() => sendToEditor(aesPlain, 'aes-plain.txt')}>
                        <FilePenLine size={11} /> 编辑器
                      </button>
                    </div>
                  </div>
                  <textarea className="io-textarea mono" value={aesPlain} onChange={(e) => setAesPlain(e.target.value)} placeholder="输入待加密明文，或解密后在此查看..." />
                </div>
              )}
              {expandPane !== 'left' && (
                <div className={`io-pane ${expandPane === 'right' ? 'io-h-expanded' : 'io-h-med'}`}>
                  <div className="io-pane-head">
                    <div className="io-pane-title">
                      <span className="io-pane-dot ok" />
                      <span>密文（Base64）</span>
                      <span className="io-pane-meta">{formatTextStats(aesCipher)}</span>
                    </div>
                    <div className="io-pane-actions">
                      <button type="button" className="io-pane-btn" title="复制密文" onClick={() => void handleCopy(aesCipher, '已复制密文')}>
                        <Copy size={11} /> 复制
                      </button>
                      <button type="button" className="io-pane-btn" title="清空密文" onClick={() => setAesCipher('')}>
                        <Trash2 size={11} /> 清空
                      </button>
                    </div>
                  </div>
                  <textarea className="io-textarea mono" value={aesCipher} onChange={(e) => setAesCipher(e.target.value)} placeholder="加密结果或待解密 Base64 密文..." />
                </div>
              )}
            </div>
          </div>
          {aesErr && <Banner tone="err">{aesErr}</Banner>}
        </div>
      )}

      {activeTab === 'time' && (
        <div className="stack">
          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
              <div>
                <div className="stat-label">当前 Unix 时间戳</div>
                <div className="row-wrap" style={{ fontSize: 16, fontWeight: 700 }}>
                  <Copyable value={String(Math.floor(nowMs / 1000))} />
                  <span style={{ color: 'var(--muted)', fontSize: 12 }}>秒</span>
                  <Copyable value={String(nowMs)} />
                  <span style={{ color: 'var(--muted)', fontSize: 12 }}>毫秒</span>
                </div>
              </div>
              <div className="mono" style={{ fontSize: 12.5, color: 'var(--ink-2)' }}>{new Date(nowMs).toLocaleString('zh-CN', { hour12: false })}</div>
            </div>
          </div>
          <div className="grid-2">
            <div className="card">
              <label className="label">时间戳 → 日期（自动识别 10 位秒 / 13 位毫秒）</label>
              <input className="input mono" value={tsInput} onChange={(e) => setTsInput(e.target.value)} />
              <div style={{ marginTop: 10, fontSize: 13 }}>
                {parsedTs ? (
                  <>
                    <div>本地：<Copyable value={parsedTs.toLocaleString('zh-CN', { hour12: false })} /></div>
                    <div style={{ marginTop: 4 }}>UTC：<Copyable value={parsedTs.toISOString()} /></div>
                    <div style={{ marginTop: 4, color: 'var(--muted)', fontSize: 12 }}>相对时间：{relativeTimeZh(parsedTs.getTime())}</div>
                  </>
                ) : <span style={{ color: 'var(--err)' }}>无效时间戳</span>}
              </div>
            </div>
            <div className="card">
              <label className="label">日期 → 时间戳（支持 ISO 8601 或 YYYY-MM-DD HH:mm:ss）</label>
              <input className="input mono" value={dateInput} onChange={(e) => setDateInput(e.target.value)} />
              <div style={{ marginTop: 10, fontSize: 13 }}>
                {parsedDate ? (
                  <>
                    <div>秒 (10位)：<Copyable value={String(Math.floor(parsedDate.getTime() / 1000))} /></div>
                    <div style={{ marginTop: 4 }}>毫秒 (13位)：<Copyable value={String(parsedDate.getTime())} /></div>
                  </>
                ) : <span style={{ color: 'var(--err)' }}>无效日期格式</span>}
              </div>
            </div>
          </div>
        </div>
      )}

      {activeTab === 'uuid' && (
        <div className="grid-2">
          <div className="card stack" style={{ gap: 10 }}>
            <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
              <strong>批量 UUID v4</strong>
              <div className="row" style={{ gap: 6 }}>
                <select className="select select-sm" value={uuidCount} onChange={(e) => setUuidCount(Number(e.target.value))}>
                  {[1, 5, 10, 20, 50, 100].map((n) => <option key={n} value={n}>{n} 个</option>)}
                </select>
                <button type="button" className="btn btn-cta btn-sm" onClick={() => setUuids(Array.from({ length: uuidCount }, generateUuidV4))}>
                  <RefreshCw size={12} /> 生成
                </button>
                <CopyButton text={uuids.join('\n')} label="复制" />
              </div>
            </div>
            <div className="io-pane io-h-med">
              <pre className="io-pre mono">{uuids.join('\n')}</pre>
            </div>
          </div>
          <div className="card stack" style={{ gap: 10 }}>
            <strong>随机安全密码 / Token (CSPRNG)</strong>
            <div className="row-wrap">
              <label className="row" style={{ fontSize: 12 }}>长度 <input type="number" min={6} max={128} className="input input-sm mono" style={{ width: 68 }} value={pwLen} onChange={(e) => setPwLen(Math.max(6, Math.min(128, Number(e.target.value) || 16)))} /></label>
              <label className="row" style={{ fontSize: 12 }}><input type="checkbox" checked={pwUpper} onChange={(e) => setPwUpper(e.target.checked)} /> A-Z</label>
              <label className="row" style={{ fontSize: 12 }}><input type="checkbox" checked={pwLower} onChange={(e) => setPwLower(e.target.checked)} /> a-z</label>
              <label className="row" style={{ fontSize: 12 }}><input type="checkbox" checked={pwDigit} onChange={(e) => setPwDigit(e.target.checked)} /> 0-9</label>
              <label className="row" style={{ fontSize: 12 }}><input type="checkbox" checked={pwSym} onChange={(e) => setPwSym(e.target.checked)} /> 符号</label>
            </div>
            <pre className="code-block" style={{ minHeight: 88 }}>{secret || '请至少勾选一种字符集'}</pre>
            <div className="row" style={{ gap: 6 }}>
              <button
                type="button"
                className="btn btn-cta btn-sm"
                onClick={() => {
                  const cs = `${pwUpper ? 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' : ''}${pwLower ? 'abcdefghijklmnopqrstuvwxyz' : ''}${pwDigit ? '0123456789' : ''}${pwSym ? '!@#$%^&*_-+=' : ''}`;
                  setSecret(generateRandomSecret(pwLen, cs));
                }}
              >
                <RefreshCw size={12} /> 重新生成
              </button>
              <CopyButton text={secret} label="复制" />
            </div>
          </div>
        </div>
      )}

      {activeTab === 'base64' && (
        <div className="card stack" style={{ gap: 10 }}>
          <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
            <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
              <button
                type="button"
                className="btn btn-cta btn-sm"
                onClick={() => {
                  setB64Err(null);
                  setB64SizeNotice(false);
                  setB64Encoded(utf8ToBase64(b64Plain, b64UrlSafe));
                }}
              >
                编码 →
              </button>
              <button
                type="button"
                className="btn btn-sm btn-sq"
                onClick={() => {
                  setB64Err(null);
                  setB64SizeNotice(false);
                  try {
                    setB64Plain(base64ToUtf8(b64Encoded));
                  } catch {
                    setB64Err('Base64 解码失败，请检查输入');
                  }
                }}
              >
                ← 解码
              </button>
              <button
                type="button"
                className="btn btn-sm btn-sq"
                onClick={() => {
                  setB64Err(null);
                  const tmp = b64Plain;
                  setB64Plain(b64Encoded);
                  setB64Encoded(tmp);
                }}
              >
                <ArrowLeftRight size={12} /> 互换
              </button>
              <label className="row" style={{ fontSize: 12, gap: 5, cursor: 'pointer', userSelect: 'none', padding: '0 4px' }}>
                <input type="checkbox" checked={liveSync} onChange={(e) => setLiveSync(e.target.checked)} />
                实时同步
              </label>
              <label className="row" style={{ fontSize: 12, gap: 5, cursor: 'pointer', userSelect: 'none', padding: '0 4px' }}>
                <input
                  type="checkbox"
                  checked={b64UrlSafe}
                  onChange={(e) => {
                    const next = e.target.checked;
                    setB64UrlSafe(next);
                    if (liveSync && b64Plain.length <= LIVE_SYNC_CHAR_LIMIT) {
                      setB64Encoded(utf8ToBase64(b64Plain, next));
                    }
                  }}
                />
                Base64URL (- / _)
              </label>
            </div>
            <button type="button" className="btn btn-sm btn-sq" onClick={cycleExpand}>
              {expandPane === 'both' ? <Maximize2 size={12} /> : <Minimize2 size={12} />} {expandLabel}
            </button>
          </div>

          {b64SizeNotice && (
            <Banner tone="warn">
              内容超过 100 KB，已暂停自动实时编解码以防卡顿，请点击上方「编码 →」或「← 解码」手动执行。
            </Banner>
          )}
          {b64Err && <Banner tone="err">{b64Err}</Banner>}

          <div className={`io-split${expandPane !== 'both' ? ' single-pane' : ''}`}>
            {expandPane !== 'right' && (
              <div className={`io-pane ${expandPane === 'left' ? 'io-h-expanded' : 'io-h-tall'}`}>
                <div className="io-pane-head">
                  <div className="io-pane-title">
                    <span className="io-pane-dot" />
                    <span>原始文本（UTF-8）</span>
                    <span className="io-pane-meta">{formatTextStats(b64Plain)}</span>
                  </div>
                  <div className="io-pane-actions">
                    <button type="button" className="io-pane-btn" title="复制原始文本" onClick={() => void handleCopy(b64Plain, '已复制原始文本')}>
                      <Copy size={11} /> 复制
                    </button>
                    <button
                      type="button"
                      className="io-pane-btn"
                      title="清空原始文本"
                      onClick={() => {
                        setB64Plain('');
                        if (liveSync) setB64Encoded('');
                        setB64Err(null);
                      }}
                    >
                      <Trash2 size={11} /> 清空
                    </button>
                    <button type="button" className="io-pane-btn accent" title="送入文本编辑器打开" onClick={() => sendToEditor(b64Plain, 'base64-decoded.txt')}>
                      <FilePenLine size={11} /> 编辑器
                    </button>
                  </div>
                </div>
                <textarea
                  className="io-textarea mono"
                  value={b64Plain}
                  onChange={(e) => onB64PlainChange(e.target.value)}
                  placeholder="粘贴或输入待编码的原始文本，或在右侧粘贴 Base64 自动解码到此处..."
                />
              </div>
            )}

            {expandPane !== 'left' && (
              <div className={`io-pane ${expandPane === 'right' ? 'io-h-expanded' : 'io-h-tall'}`}>
                <div className="io-pane-head">
                  <div className="io-pane-title">
                    <span className="io-pane-dot ok" />
                    <span>Base64 结果</span>
                    <span className="io-pane-meta">{formatTextStats(b64Encoded)}</span>
                  </div>
                  <div className="io-pane-actions">
                    <button type="button" className="io-pane-btn" title="复制 Base64 编码" onClick={() => void handleCopy(b64Encoded, '已复制 Base64 编码')}>
                      <Copy size={11} /> 复制
                    </button>
                    <button
                      type="button"
                      className="io-pane-btn"
                      title="清空 Base64 结果"
                      onClick={() => {
                        setB64Encoded('');
                        setB64Err(null);
                      }}
                    >
                      <Trash2 size={11} /> 清空
                    </button>
                  </div>
                </div>
                <textarea
                  className="io-textarea mono"
                  value={b64Encoded}
                  onChange={(e) => onB64EncodedChange(e.target.value)}
                  placeholder="粘贴 Base64 字符串可实时解码，或由左侧实时生成..."
                />
              </div>
            )}
          </div>
        </div>
      )}

      {activeTab === 'url' && (
        <div className="stack">
          <div className="card stack" style={{ gap: 10 }}>
            <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
              <div className="row-wrap" style={{ gap: 6 }}>
                <button type="button" className="btn btn-cta btn-sm" onClick={() => { setUrlErr(null); setUrlOut(encodeURIComponent(urlIn)); }}>
                  encodeURIComponent →
                </button>
                <button type="button" className="btn btn-sm btn-sq" onClick={() => { setUrlErr(null); setUrlOut(encodeURI(urlIn)); }}>
                  encodeURI →
                </button>
                <button
                  type="button"
                  className="btn btn-sm btn-sq"
                  onClick={() => {
                    setUrlErr(null);
                    try {
                      setUrlIn(decodeURIComponent(urlOut.replace(/\+/g, ' ')));
                    } catch {
                      setUrlErr('解码失败，包含无效的 % 转义序列');
                    }
                  }}
                >
                  ← 解码右侧
                </button>
                <button
                  type="button"
                  className="btn btn-sm btn-sq"
                  onClick={() => {
                    setUrlErr(null);
                    try {
                      setUrlOut(decodeURIComponent(urlIn.replace(/\+/g, ' ')));
                    } catch {
                      setUrlErr('解码失败，包含无效的 % 转义序列');
                    }
                  }}
                >
                  解码左侧 →
                </button>
                <button
                  type="button"
                  className="btn btn-sm btn-sq"
                  onClick={() => {
                    const tmp = urlIn;
                    setUrlIn(urlOut);
                    setUrlOut(tmp);
                  }}
                >
                  <ArrowLeftRight size={12} /> 互换
                </button>
              </div>
              <button type="button" className="btn btn-sm btn-sq" onClick={cycleExpand}>
                {expandPane === 'both' ? <Maximize2 size={12} /> : <Minimize2 size={12} />} {expandLabel}
              </button>
            </div>

            {urlErr && <Banner tone="err">{urlErr}</Banner>}

            <div className={`io-split${expandPane !== 'both' ? ' single-pane' : ''}`}>
              {expandPane !== 'right' && (
                <div className={`io-pane ${expandPane === 'left' ? 'io-h-expanded' : urlQueryRows.length > 0 ? 'io-h-med' : 'io-h-tall'}`}>
                  <div className="io-pane-head">
                    <div className="io-pane-title">
                      <span className="io-pane-dot" />
                      <span>原始 URL / 文本</span>
                      <span className="io-pane-meta">{formatTextStats(urlIn)}</span>
                    </div>
                    <div className="io-pane-actions">
                      <button type="button" className="io-pane-btn" title="复制原始 URL" onClick={() => void handleCopy(urlIn, '已复制原始 URL')}>
                        <Copy size={11} /> 复制
                      </button>
                      <button type="button" className="io-pane-btn" title="清空输入" onClick={() => setUrlIn('')}>
                        <Trash2 size={11} /> 清空
                      </button>
                      <button type="button" className="io-pane-btn accent" title="送入文本编辑器打开" onClick={() => sendToEditor(urlIn, 'url-decoded.txt')}>
                        <FilePenLine size={11} /> 编辑器
                      </button>
                    </div>
                  </div>
                  <textarea className="io-textarea mono" value={urlIn} onChange={(e) => setUrlIn(e.target.value)} />
                </div>
              )}
              {expandPane !== 'left' && (
                <div className={`io-pane ${expandPane === 'right' ? 'io-h-expanded' : urlQueryRows.length > 0 ? 'io-h-med' : 'io-h-tall'}`}>
                  <div className="io-pane-head">
                    <div className="io-pane-title">
                      <span className="io-pane-dot ok" />
                      <span>编码 / 解码结果</span>
                      <span className="io-pane-meta">{formatTextStats(urlOut)}</span>
                    </div>
                    <div className="io-pane-actions">
                      <button type="button" className="io-pane-btn" title="复制 URL 结果" onClick={() => void handleCopy(urlOut, '已复制 URL 结果')}>
                        <Copy size={11} /> 复制
                      </button>
                      <button type="button" className="io-pane-btn" title="清空结果" onClick={() => setUrlOut('')}>
                        <Trash2 size={11} /> 清空
                      </button>
                    </div>
                  </div>
                  <textarea className="io-textarea mono" value={urlOut} onChange={(e) => setUrlOut(e.target.value)} />
                </div>
              )}
            </div>
          </div>

          {urlQueryRows.length > 0 && (
            <div className="card card-tight">
              <div style={{ padding: '10px 14px', fontWeight: 700, fontSize: 13, borderBottom: '1px solid var(--border)' }}>Query 参数拆解 ({urlQueryRows.length})</div>
              <table className="np-table">
                <tbody>
                  {urlQueryRows.map(([k, v], i) => (
                    <tr key={i}><td className="mono" style={{ width: 200, fontWeight: 600 }}>{k}</td><td><Copyable value={v} /></td></tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}

      {activeTab === 'unicode' && (
        <div className="card stack" style={{ gap: 10 }}>
          <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
            <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
              <button type="button" className="btn btn-cta btn-sm" onClick={() => setUniEsc(escapeUnicode(uniPlain))}>转 \uXXXX →</button>
              <button type="button" className="btn btn-sm btn-sq" onClick={() => setUniPlain(unescapeUnicode(uniEsc))}>← 还原中文</button>
              <button
                type="button"
                className="btn btn-sm btn-sq"
                onClick={() => {
                  const tmp = uniPlain;
                  setUniPlain(uniEsc);
                  setUniEsc(tmp);
                }}
              >
                <ArrowLeftRight size={12} /> 互换
              </button>
              <label className="row" style={{ fontSize: 12, gap: 5, cursor: 'pointer', userSelect: 'none', padding: '0 4px' }}>
                <input type="checkbox" checked={liveSync} onChange={(e) => setLiveSync(e.target.checked)} />
                实时同步
              </label>
            </div>
            <button type="button" className="btn btn-sm btn-sq" onClick={cycleExpand}>
              {expandPane === 'both' ? <Maximize2 size={12} /> : <Minimize2 size={12} />} {expandLabel}
            </button>
          </div>

          <div className={`io-split${expandPane !== 'both' ? ' single-pane' : ''}`}>
            {expandPane !== 'right' && (
              <div className={`io-pane ${expandPane === 'left' ? 'io-h-expanded' : 'io-h-tall'}`}>
                <div className="io-pane-head">
                  <div className="io-pane-title">
                    <span className="io-pane-dot" />
                    <span>原文</span>
                    <span className="io-pane-meta">{formatTextStats(uniPlain)}</span>
                  </div>
                  <div className="io-pane-actions">
                    <button type="button" className="io-pane-btn" title="复制原文" onClick={() => void handleCopy(uniPlain, '已复制原文')}>
                      <Copy size={11} /> 复制
                    </button>
                    <button type="button" className="io-pane-btn" title="清空原文" onClick={() => { setUniPlain(''); if (liveSync) setUniEsc(''); }}>
                      <Trash2 size={11} /> 清空
                    </button>
                    <button type="button" className="io-pane-btn accent" title="送入文本编辑器打开" onClick={() => sendToEditor(uniPlain, 'unicode-decoded.txt')}>
                      <FilePenLine size={11} /> 编辑器
                    </button>
                  </div>
                </div>
                <textarea className="io-textarea mono" value={uniPlain} onChange={(e) => onUniPlainChange(e.target.value)} />
              </div>
            )}
            {expandPane !== 'left' && (
              <div className={`io-pane ${expandPane === 'right' ? 'io-h-expanded' : 'io-h-tall'}`}>
                <div className="io-pane-head">
                  <div className="io-pane-title">
                    <span className="io-pane-dot ok" />
                    <span>Unicode (\uXXXX)</span>
                    <span className="io-pane-meta">{formatTextStats(uniEsc)}</span>
                  </div>
                  <div className="io-pane-actions">
                    <button type="button" className="io-pane-btn" title="复制 Unicode 编码" onClick={() => void handleCopy(uniEsc, '已复制 Unicode 编码')}>
                      <Copy size={11} /> 复制
                    </button>
                    <button type="button" className="io-pane-btn" title="清空编码" onClick={() => setUniEsc('')}>
                      <Trash2 size={11} /> 清空
                    </button>
                  </div>
                </div>
                <textarea className="io-textarea mono" value={uniEsc} onChange={(e) => onUniEscChange(e.target.value)} />
              </div>
            )}
          </div>
        </div>
      )}

      {activeTab === 'html' && (
        <div className="card stack" style={{ gap: 10 }}>
          <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
            <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
              <button type="button" className="btn btn-cta btn-sm" onClick={() => setHtmlEsc(escapeHtml(htmlPlain))}>转义 →</button>
              <button type="button" className="btn btn-sm btn-sq" onClick={() => setHtmlPlain(unescapeHtml(htmlEsc))}>← 反转义</button>
              <button
                type="button"
                className="btn btn-sm btn-sq"
                onClick={() => {
                  const tmp = htmlPlain;
                  setHtmlPlain(htmlEsc);
                  setHtmlEsc(tmp);
                }}
              >
                <ArrowLeftRight size={12} /> 互换
              </button>
              <label className="row" style={{ fontSize: 12, gap: 5, cursor: 'pointer', userSelect: 'none', padding: '0 4px' }}>
                <input type="checkbox" checked={liveSync} onChange={(e) => setLiveSync(e.target.checked)} />
                实时同步
              </label>
            </div>
            <button type="button" className="btn btn-sm btn-sq" onClick={cycleExpand}>
              {expandPane === 'both' ? <Maximize2 size={12} /> : <Minimize2 size={12} />} {expandLabel}
            </button>
          </div>

          <div className={`io-split${expandPane !== 'both' ? ' single-pane' : ''}`}>
            {expandPane !== 'right' && (
              <div className={`io-pane ${expandPane === 'left' ? 'io-h-expanded' : 'io-h-tall'}`}>
                <div className="io-pane-head">
                  <div className="io-pane-title">
                    <span className="io-pane-dot" />
                    <span>HTML 原文</span>
                    <span className="io-pane-meta">{formatTextStats(htmlPlain)}</span>
                  </div>
                  <div className="io-pane-actions">
                    <button type="button" className="io-pane-btn" title="复制 HTML 原文" onClick={() => void handleCopy(htmlPlain, '已复制 HTML 原文')}>
                      <Copy size={11} /> 复制
                    </button>
                    <button type="button" className="io-pane-btn" title="清空原文" onClick={() => { setHtmlPlain(''); if (liveSync) setHtmlEsc(''); }}>
                      <Trash2 size={11} /> 清空
                    </button>
                    <button type="button" className="io-pane-btn accent" title="送入文本编辑器打开" onClick={() => sendToEditor(htmlPlain, 'snippet.html')}>
                      <FilePenLine size={11} /> 编辑器
                    </button>
                  </div>
                </div>
                <textarea className="io-textarea mono" value={htmlPlain} onChange={(e) => onHtmlPlainChange(e.target.value)} />
              </div>
            )}
            {expandPane !== 'left' && (
              <div className={`io-pane ${expandPane === 'right' ? 'io-h-expanded' : 'io-h-tall'}`}>
                <div className="io-pane-head">
                  <div className="io-pane-title">
                    <span className="io-pane-dot ok" />
                    <span>转义结果</span>
                    <span className="io-pane-meta">{formatTextStats(htmlEsc)}</span>
                  </div>
                  <div className="io-pane-actions">
                    <button type="button" className="io-pane-btn" title="复制转义结果" onClick={() => void handleCopy(htmlEsc, '已复制转义结果')}>
                      <Copy size={11} /> 复制
                    </button>
                    <button type="button" className="io-pane-btn" title="清空结果" onClick={() => setHtmlEsc('')}>
                      <Trash2 size={11} /> 清空
                    </button>
                  </div>
                </div>
                <textarea className="io-textarea mono" value={htmlEsc} onChange={(e) => onHtmlEscChange(e.target.value)} />
              </div>
            )}
          </div>
        </div>
      )}

      {activeTab === 'radix' && (
        <div className="stack">
          <div className="card">
            <div className="row-wrap">
              <select className="select" style={{ width: 130 }} value={radixBase} onChange={(e) => setRadixBase(Number(e.target.value))}>
                {[2, 8, 10, 16, 36, 62].map((b) => <option key={b} value={b}>{b} 进制</option>)}
              </select>
              <input className="input mono flex-1" value={radixVal} onChange={(e) => setRadixVal(e.target.value)} placeholder="支持任意长度大整数" />
            </div>
            {radixResult.err && <div style={{ color: 'var(--err)', fontSize: 12, marginTop: 8 }}>{radixResult.err}</div>}
          </div>
          {!radixResult.err && (
            <div className="card card-tight">
              <table className="np-table">
                <tbody>
                  {radixResult.rows.map((r) => (
                    <tr key={r.base}><td style={{ width: 120 }}><Pill sq mono>Base {r.base}</Pill></td><td><Copyable value={r.val} /></td></tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}

      {activeTab === 'jwt' && (
        <div className="stack">
          <div className="card stack" style={{ gap: 10 }}>
            <div className="io-pane" style={{ height: 126 }}>
              <div className="io-pane-head">
                <div className="io-pane-title">
                  <span className="io-pane-dot" />
                  <span>JWT 令牌本地解析（仅解码 Header / Payload，不校验签名、绝不上传）</span>
                  <span className="io-pane-meta">{jwtIn.length} 字符</span>
                </div>
                <div className="io-pane-actions">
                  <button type="button" className="io-pane-btn" onClick={() => setJwtIn('')}>
                    <Trash2 size={11} /> 清空
                  </button>
                </div>
              </div>
              <textarea
                className="io-textarea mono"
                value={jwtIn}
                onChange={(e) => setJwtIn(e.target.value)}
                placeholder="粘贴 eyJ... 开头的 JWT 令牌"
              />
            </div>

            {jwtRes && !jwtRes.ok && <Banner tone="err">{jwtRes.err}</Banner>}
            {jwtRes && jwtRes.ok && (
              <div className="io-split">
                <div className="io-pane io-h-med">
                  <div className="io-pane-head">
                    <div className="io-pane-title">
                      <span className="io-pane-dot" />
                      <span>Header</span>
                    </div>
                    <div className="io-pane-actions">
                      <button
                        type="button"
                        className="io-pane-btn"
                        onClick={() => void handleCopy(JSON.stringify(jwtRes.data.header, null, 2), '已复制 JWT Header')}
                      >
                        <Copy size={11} /> 复制
                      </button>
                    </div>
                  </div>
                  <pre className="io-pre mono">{JSON.stringify(jwtRes.data.header, null, 2)}</pre>
                </div>
                <div className="io-pane io-h-med">
                  <div className="io-pane-head">
                    <div className="io-pane-title">
                      <span className="io-pane-dot ok" />
                      <span>Payload</span>
                      {typeof jwtRes.data.payload.exp === 'number' && (
                        <Pill tone={jwtRes.data.payload.exp * 1000 > Date.now() ? 'ok' : 'err'} sq>
                          exp: {relativeTimeZh(jwtRes.data.payload.exp * 1000)}
                        </Pill>
                      )}
                    </div>
                    <div className="io-pane-actions">
                      <button
                        type="button"
                        className="io-pane-btn"
                        onClick={() => void handleCopy(JSON.stringify(jwtRes.data.payload, null, 2), '已复制 JWT Payload')}
                      >
                        <Copy size={11} /> 复制
                      </button>
                      <button
                        type="button"
                        className="io-pane-btn accent"
                        title="送入文本编辑器打开"
                        onClick={() => sendToEditor(JSON.stringify(jwtRes.data.payload, null, 2), 'jwt-payload.json')}
                      >
                        <FilePenLine size={11} /> 编辑器
                      </button>
                    </div>
                  </div>
                  <pre className="io-pre mono">{JSON.stringify(jwtRes.data.payload, null, 2)}</pre>
                </div>
              </div>
            )}
          </div>
          <div className="card">
            <label className="label">Punycode 中文域名互转（RFC 3492）</label>
            <div className="row-wrap">
              <input className="input mono flex-1" value={idnIn} onChange={(e) => setIdnIn(e.target.value)} />
              <button type="button" className="btn btn-cta" onClick={() => setIdnOut(domainToAscii(idnIn))}>→ ASCII (xn--)</button>
              <button type="button" className="btn" onClick={() => { try { setIdnOut(domainToUnicode(idnIn)); } catch { setIdnOut('无效 Punycode'); } }}>→ Unicode</button>
            </div>
            <div style={{ marginTop: 10 }}><Copyable value={idnOut} /></div>
          </div>
        </div>
      )}
      {activeTab === 'recipe' && <CodecRecipePanel />}
    </div>
  );
};

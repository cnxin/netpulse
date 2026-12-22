import React, { useEffect, useMemo, useState } from 'react';
import { RefreshCw } from 'lucide-react';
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
import { relativeTimeZh } from '../../utils/format';
import { Banner, CopyButton, Copyable, PageHeader, Pill } from '../../components/ui';
import { CodecRecipePanel } from './CodecRecipePanel';

export const CodecPage: React.FC = () => {
  const { route, navigate } = useApp();
  const sub = route.path.split('/')[3] || 'hash';
  const activeTab = CODEC_TABS.some((t) => t.id === sub) ? sub : 'hash';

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
  const [uuidCount, setUuidCount] = useState(5);
  const [uuids, setUuids] = useState<string[]>(() => Array.from({ length: 5 }, generateUuidV4));
  const [pwLen, setPwLen] = useState(24);
  const [pwUpper, setPwUpper] = useState(true);
  const [pwLower, setPwLower] = useState(true);
  const [pwDigit, setPwDigit] = useState(true);
  const [pwSym, setPwSym] = useState(true);
  const [secret, setSecret] = useState(() =>
    generateRandomSecret(24, 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!@#$%^&*_-+=')
  );

  // Base64 / URL / Unicode / HTML
  const [b64Plain, setB64Plain] = useState('NetPulse 网络工具箱');
  const [b64Encoded, setB64Encoded] = useState(() => utf8ToBase64('NetPulse 网络工具箱'));
  const [b64UrlSafe, setB64UrlSafe] = useState(false);
  const [b64Err, setB64Err] = useState<string | null>(null);

  const [urlIn, setUrlIn] = useState('https://example.com/search?q=网络工具&page=1&tag=dns');
  const [urlOut, setUrlOut] = useState('');
  const [urlErr, setUrlErr] = useState<string | null>(null);
  const urlQueryRows = useMemo(() => {
    try {
      const s = urlIn.trim();
      const qs = s.includes('?') ? s.slice(s.indexOf('?') + 1).split('#')[0] : s.includes('=') ? s : '';
      return qs ? Array.from(new URLSearchParams(qs).entries()) : [];
    } catch { return []; }
  }, [urlIn]);

  const [uniPlain, setUniPlain] = useState('你好 NetPulse');
  const [uniEsc, setUniEsc] = useState(() => escapeUnicode('你好 NetPulse'));

  const [htmlPlain, setHtmlPlain] = useState('<div class="np">A & B</div>');
  const [htmlEsc, setHtmlEsc] = useState(() => escapeHtml('<div class="np">A & B</div>'));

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

  return (
    <div className="stack">
      <PageHeader
        title="编码与加密（11 合一）"
        subtitle={currentMeta.subtitle}
        back
        badge={<Pill tone="ok">纯离线 · 零上传</Pill>}
      />

      <div className="row-wrap">
        {CODEC_TABS.map((t) => (
          <button
            key={t.id}
            type="button"
            className={`chip${activeTab === t.id ? ' active' : ''}`}
            onClick={() => navigate(`/tools/codec/${t.id}`)}
          >
            {t.label}
          </button>
        ))}
      </div>

      {activeTab === 'hash' && (
        <div className="stack">
          <div className="card">
            <label className="label">输入文本</label>
            <textarea className="textarea mono" value={hashInput} onChange={(e) => setHashInput(e.target.value)} />
            <label className="label" style={{ marginTop: 10 }}>可选 HMAC 密钥（填写后自动计算 HMAC-SHA256 / 512）</label>
            <input className="input mono" value={hmacKey} onChange={(e) => setHmacKey(e.target.value)} placeholder="留空仅计算普通摘要" />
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
          <div className="card">
            <div className="grid-2">
              <div>
                <label className="label">加密模式（PBKDF2-HMAC-SHA256 100k 派生密钥 + 随机盐/IV）</label>
                <select className="select mono" value={aesMode} onChange={(e) => setAesMode(e.target.value as AesMode)}>
                  <option value="AES-256-GCM">AES-256-GCM（推荐，带认证）</option>
                  <option value="AES-128-GCM">AES-128-GCM</option>
                  <option value="AES-256-CBC">AES-256-CBC</option>
                </select>
              </div>
              <div>
                <label className="label">口令 / 密钥</label>
                <input className="input mono" type="password" value={aesKey} onChange={(e) => setAesKey(e.target.value)} placeholder="输入加密/解密口令" />
              </div>
            </div>
            <div className="grid-2" style={{ marginTop: 10 }}>
              <div>
                <label className="label">明文</label>
                <textarea className="textarea mono" value={aesPlain} onChange={(e) => setAesPlain(e.target.value)} />
              </div>
              <div>
                <label className="label">密文（Base64）</label>
                <textarea className="textarea mono" value={aesCipher} onChange={(e) => setAesCipher(e.target.value)} />
              </div>
            </div>
            <div className="grid-2" style={{ marginTop: 10 }}>
              <div><label className="label">IV (Hex)</label><input className="input mono" value={aesIv} onChange={(e) => setAesIv(e.target.value)} placeholder="加密时自动生成" /></div>
              <div><label className="label">Salt (Hex)</label><input className="input mono" value={aesSalt} onChange={(e) => setAesSalt(e.target.value)} placeholder="加密时自动生成" /></div>
            </div>
            <div className="row-wrap" style={{ marginTop: 12 }}>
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
              {aesCipher && <CopyButton text={JSON.stringify({ mode: aesMode, salt: aesSalt, iv: aesIv, data: aesCipher })} label="复制完整 JSON" />}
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
          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 10 }}>
              <strong>批量 UUID v4</strong>
              <div className="row">
                <select className="select select-sm" value={uuidCount} onChange={(e) => setUuidCount(Number(e.target.value))}>
                  {[1, 5, 10, 20].map((n) => <option key={n} value={n}>{n} 个</option>)}
                </select>
                <button type="button" className="btn btn-cta btn-sm" onClick={() => setUuids(Array.from({ length: uuidCount }, generateUuidV4))}>
                  <RefreshCw size={12} /> 生成
                </button>
                <CopyButton text={uuids.join('\n')} label="复制" />
              </div>
            </div>
            <pre className="code-block">{uuids.join('\n')}</pre>
          </div>
          <div className="card">
            <strong style={{ display: 'block', marginBottom: 10 }}>随机安全密码 / Token (CSPRNG)</strong>
            <div className="row-wrap" style={{ marginBottom: 8 }}>
              <label className="row" style={{ fontSize: 12 }}>长度 <input type="number" min={6} max={128} className="input input-sm mono" style={{ width: 68 }} value={pwLen} onChange={(e) => setPwLen(Math.max(6, Math.min(128, Number(e.target.value) || 16)))} /></label>
              <label className="row" style={{ fontSize: 12 }}><input type="checkbox" checked={pwUpper} onChange={(e) => setPwUpper(e.target.checked)} /> A-Z</label>
              <label className="row" style={{ fontSize: 12 }}><input type="checkbox" checked={pwLower} onChange={(e) => setPwLower(e.target.checked)} /> a-z</label>
              <label className="row" style={{ fontSize: 12 }}><input type="checkbox" checked={pwDigit} onChange={(e) => setPwDigit(e.target.checked)} /> 0-9</label>
              <label className="row" style={{ fontSize: 12 }}><input type="checkbox" checked={pwSym} onChange={(e) => setPwSym(e.target.checked)} /> 符号</label>
            </div>
            <pre className="code-block" style={{ marginBottom: 10 }}>{secret || '请至少勾选一种字符集'}</pre>
            <div className="row">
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
        <div className="card">
          <label className="row" style={{ fontSize: 12, marginBottom: 10, cursor: 'pointer' }}>
            <input type="checkbox" checked={b64UrlSafe} onChange={(e) => setB64UrlSafe(e.target.checked)} />
            Base64URL 模式（- / _ 替换且去除尾部 =）
          </label>
          <div className="grid-2">
            <div><label className="label">原始文本（UTF-8）</label><textarea className="textarea mono" value={b64Plain} onChange={(e) => setB64Plain(e.target.value)} /></div>
            <div><label className="label">Base64 结果</label><textarea className="textarea mono" value={b64Encoded} onChange={(e) => setB64Encoded(e.target.value)} /></div>
          </div>
          {b64Err && <div style={{ color: 'var(--err)', fontSize: 12, marginTop: 8 }}>{b64Err}</div>}
          <div className="row-wrap" style={{ marginTop: 10 }}>
            <button type="button" className="btn btn-cta btn-sm" onClick={() => { setB64Err(null); setB64Encoded(utf8ToBase64(b64Plain, b64UrlSafe)); }}>编码 →</button>
            <button type="button" className="btn btn-sm btn-sq" onClick={() => { setB64Err(null); try { setB64Plain(base64ToUtf8(b64Encoded)); } catch { setB64Err('Base64 解码失败，请检查输入'); } }}>← 解码</button>
            <CopyButton text={b64Encoded} label="复制编码" />
          </div>
        </div>
      )}

      {activeTab === 'url' && (
        <div className="stack">
          <div className="card">
            <label className="label">输入 URL 或文本</label>
            <textarea className="textarea mono" value={urlIn} onChange={(e) => setUrlIn(e.target.value)} />
            <div className="row-wrap" style={{ marginTop: 10 }}>
              <button type="button" className="btn btn-cta btn-sm" onClick={() => { setUrlErr(null); setUrlOut(encodeURIComponent(urlIn)); }}>encodeURIComponent</button>
              <button type="button" className="btn btn-sm btn-sq" onClick={() => { setUrlErr(null); setUrlOut(encodeURI(urlIn)); }}>encodeURI</button>
              <button type="button" className="btn btn-sm btn-sq" onClick={() => { setUrlErr(null); try { setUrlOut(decodeURIComponent(urlIn.replace(/\+/g, ' '))); } catch { setUrlErr('解码失败，包含无效的 % 转义'); } }}>解码</button>
              {urlOut && <CopyButton text={urlOut} label="复制结果" />}
            </div>
            {urlErr && <div style={{ color: 'var(--err)', fontSize: 12, marginTop: 8 }}>{urlErr}</div>}
            {urlOut && <pre className="code-block" style={{ marginTop: 10 }}>{urlOut}</pre>}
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
        <div className="card">
          <div className="grid-2">
            <div><label className="label">原文</label><textarea className="textarea mono" value={uniPlain} onChange={(e) => setUniPlain(e.target.value)} /></div>
            <div><label className="label">Unicode (\uXXXX)</label><textarea className="textarea mono" value={uniEsc} onChange={(e) => setUniEsc(e.target.value)} /></div>
          </div>
          <div className="row-wrap" style={{ marginTop: 10 }}>
            <button type="button" className="btn btn-cta btn-sm" onClick={() => setUniEsc(escapeUnicode(uniPlain))}>转 \uXXXX →</button>
            <button type="button" className="btn btn-sm btn-sq" onClick={() => setUniPlain(unescapeUnicode(uniEsc))}>← 还原中文</button>
            <CopyButton text={uniEsc} label="复制" />
          </div>
        </div>
      )}

      {activeTab === 'html' && (
        <div className="card">
          <div className="grid-2">
            <div><label className="label">HTML 原文</label><textarea className="textarea mono" value={htmlPlain} onChange={(e) => setHtmlPlain(e.target.value)} /></div>
            <div><label className="label">转义结果</label><textarea className="textarea mono" value={htmlEsc} onChange={(e) => setHtmlEsc(e.target.value)} /></div>
          </div>
          <div className="row-wrap" style={{ marginTop: 10 }}>
            <button type="button" className="btn btn-cta btn-sm" onClick={() => setHtmlEsc(escapeHtml(htmlPlain))}>转义 →</button>
            <button type="button" className="btn btn-sm btn-sq" onClick={() => setHtmlPlain(unescapeHtml(htmlEsc))}>← 反转义</button>
            <CopyButton text={htmlEsc} label="复制" />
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
          <div className="card">
            <label className="label">JWT 令牌本地解析（仅解码 Header / Payload，不校验签名、绝不上传）</label>
            <textarea className="textarea mono" style={{ minHeight: 80 }} value={jwtIn} onChange={(e) => setJwtIn(e.target.value)} placeholder="粘贴 eyJ... 开头的 JWT" />
            {jwtRes && !jwtRes.ok && <div style={{ color: 'var(--err)', fontSize: 12, marginTop: 8 }}>{jwtRes.err}</div>}
            {jwtRes && jwtRes.ok && (
              <div className="grid-2" style={{ marginTop: 10 }}>
                <div>
                  <label className="label">Header</label>
                  <pre className="code-block">{JSON.stringify(jwtRes.data.header, null, 2)}</pre>
                </div>
                <div>
                  <label className="label">
                    Payload{' '}
                    {typeof jwtRes.data.payload.exp === 'number' && (
                      <Pill tone={jwtRes.data.payload.exp * 1000 > Date.now() ? 'ok' : 'err'} sq>
                        exp: {relativeTimeZh(jwtRes.data.payload.exp * 1000)}
                      </Pill>
                    )}
                  </label>
                  <pre className="code-block">{JSON.stringify(jwtRes.data.payload, null, 2)}</pre>
                </div>
              </div>
            )}
          </div>
          <div className="card">
            <label className="label">Punycode 中文域名互转（RFC 3492）</label>
            <div className="row-wrap">
              <input className="input mono flex-1" value={idnIn} onChange={(e) => setIdnIn(e.target.value)} />
              <button type="button" className="btn btn-cta btn-sm" onClick={() => setIdnOut(domainToAscii(idnIn))}>→ ASCII (xn--)</button>
              <button type="button" className="btn btn-sm btn-sq" onClick={() => { try { setIdnOut(domainToUnicode(idnIn)); } catch { setIdnOut('无效 Punycode'); } }}>→ Unicode</button>
            </div>
            <div style={{ marginTop: 10 }}><Copyable value={idnOut} /></div>
          </div>
        </div>
      )}
      {activeTab === 'recipe' && <CodecRecipePanel />}
    </div>
  );
};

import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  Bookmark,
  Clock,
  Code2,
  Copy,
  Download,
  FileCode2,
  Filter,
  FolderOpen,
  GitCompareArrows,
  Layers,
  ShieldCheck,
  Sparkles,
  Terminal,
  Wand2,
} from 'lucide-react';
import {
  isTauriNative,
  nativeBridge,
  type LogFileMeta,
  type LogFilterResult,
  type LogHexSlice,
  type LogLineRow,
  type RecentLogFileEntry,
} from '../../services/nativeBridge';
import {
  auditControlBytes,
  extractConfigBlocks,
  generateSequenceConfig,
  hexStringToBytes,
  inspectHexSelection,
  runTextCleanPipeline,
  SEQUENCE_PRESETS,
  tokenizeNetworkConfigLine,
  wildcardMatchLine,
  type ConfigTokenKind,
  type SortMode,
} from '../../utils/logWorkbench';
import { readFileTextSmart } from '../../utils/textEncoding';
import { writeDiffHandoff, writeLintHandoff, writeTerminalScriptHandoff } from '../../utils/terminalHelpers';
import { copyText } from '../../utils/format';
import { Banner, CopyButton, PageHeader, Pill, StatBox } from '../../components/ui';
import { FileDropZone } from '../../components/FileDropZone';
import { SubTabRail, type SubTabItem } from '../../components/SubTabRail';
import { useApp } from '../../context/AppContext';
import { usePlugins } from '../../context/PluginContext';

type WorkbenchTab = 'log' | 'gen' | 'clean' | 'hex';

const LOG_WORKBENCH_TABS: ReadonlyArray<SubTabItem<WorkbenchTab>> = [
  { id: 'log', label: '大日志与书签过滤', description: 'GB 级大文件流式翻页、正则/上下文过滤与配置块提取', keywords: ['log', 'grep', 'bookmark', 'regex', '大日志', '书签'] },
  { id: 'gen', label: '批量配置生成', description: '按端口范围或表格变量批量套用交换机模板', keywords: ['gen', 'batch', 'template', 'vlan', '批量', '模板'] },
  { id: 'clean', label: '文本清洗流水线', description: '去 ANSI 转义、去 More 分页、去重排序与列提取', keywords: ['clean', 'ansi', 'dedup', 'sort', '清洗', '去重'] },
  { id: 'hex', label: 'Hex 与编码预览', description: '十六进制字节视图、不可见控制字符与 BOM 审计', keywords: ['hex', 'binary', 'bom', 'encoding', '编码'] },
];

const SAMPLE_SWITCH_CONFIG = `# 核心汇聚交换机配置示例 (Huawei VRP)
sysname SW-CORE-A01
#
vlan batch 10 20 100 200
#
interface GigabitEthernet0/0/1
 description UPLINK-TO-FW-01
 port link-type trunk
 port trunk allow-pass vlan 10 20 100
 undo shutdown
#
interface GigabitEthernet0/0/2
 description OFFICE-FLOOR-2
 port link-type access
 port default vlan 100
 stp edged-port enable
#
interface GigabitEthernet0/0/3
 description SPARE-DISABLED-PORT
 port link-type access
 port default vlan 200
 shutdown
#
interface Vlanif100
 description OFFICE-GW
 ip address 10.10.100.1 255.255.255.0
#
acl number 3000
 rule 5 permit ip source 10.10.100.0 0.0.0.255 destination 10.20.0.0 0.0.255.255
 rule 10 deny ip source any destination 172.16.0.0 0.0.255.255
#
ip route-static 0.0.0.0 0.0.0.0 10.10.1.254`;

const SAMPLE_ARP_OUTPUT = `\x1b[32mIP ADDRESS      MAC ADDRESS     EXPIRE(M) TYPE        INTERFACE\x1b[0m
10.10.100.12    a483-e711-2233  18        D-0         GE0/0/2
10.10.100.2     00e0-fc12-3456  20        D-0         GE0/0/1
---- More ----
10.10.100.100   5489-98aa-bbcc  15        D-0         GE0/0/5
10.10.100.2     00e0-fc12-3456  20        D-0         GE0/0/1

10.10.100.25    c89c-1d44-5566  12        D-0         GE0/0/3`;

const TOKEN_COLORS: Record<ConfigTokenKind, string | undefined> = {
  comment: 'var(--muted)',
  section: 'var(--accent)',
  danger: 'var(--err)',
  keyword: 'var(--violet, #7c3aed)',
  iface: 'var(--ok)',
  ip: 'var(--warn)',
  number: 'var(--chart-1, var(--accent))',
  plain: undefined,
};

function fmtSize(bytes: number): string {
  if (bytes >= 1024 * 1024 * 1024) return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`;
  if (bytes >= 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
  if (bytes >= 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${bytes} B`;
}

const HighlightedLine: React.FC<{ text: string; enabled: boolean }> = React.memo(({ text, enabled }) => {
  if (!enabled) return <>{text}</>;
  const tokens = tokenizeNetworkConfigLine(text);
  return (
    <>
      {tokens.map((tok, i) => {
        const color = TOKEN_COLORS[tok.kind];
        return color ? (
          <span
            key={i}
            style={{
              color,
              fontWeight: tok.kind === 'section' || tok.kind === 'danger' ? 700 : undefined,
              fontStyle: tok.kind === 'comment' ? 'italic' : undefined,
            }}
          >
            {tok.text}
          </span>
        ) : (
          <React.Fragment key={i}>{tok.text}</React.Fragment>
        );
      })}
    </>
  );
});

export const LogWorkbenchPage: React.FC = () => {
  const { toast, navigate } = useApp();
  const { customBatchPresets } = usePlugins();
  const native = isTauriNative();
  const [tab, setTab] = useState<WorkbenchTab>('log');
  const tabRef = useRef<WorkbenchTab>('log');
  tabRef.current = tab;

  // --- Tab 1: Large Log & Bookmark / Block Extractor ---
  const [nativePath, setNativePath] = useState('');
  const [charsetOpt, setCharsetOpt] = useState('auto');
  const [nativeMeta, setNativeMeta] = useState<LogFileMeta | null>(null);
  const [nativePageStart, setNativePageStart] = useState(1);
  const [nativePageSize, setNativePageSize] = useState(200);
  const [nativeLines, setNativeLines] = useState<LogLineRow[]>([]);
  const [nativeFilterRes, setNativeFilterRes] = useState<LogFilterResult | null>(null);
  const [nativeBusy, setNativeBusy] = useState(false);
  const [nativeErr, setNativeErr] = useState<string | null>(null);
  const [nativeDragOver, setNativeDragOver] = useState(false);
  const [recentLogs, setRecentLogs] = useState<RecentLogFileEntry[]>([]);
  const [jumpInput, setJumpInput] = useState('1');

  // In-memory / web / pasted text mode
  const [memText, setMemText] = useState(SAMPLE_SWITCH_CONFIG);
  const [memLabel, setMemLabel] = useState('内置交换机配置样例（UTF-8）');
  const [syntaxHighlight, setSyntaxHighlight] = useState(true);
  const [logQuery, setLogQuery] = useState('');
  const [logMatchMode, setLogMatchMode] = useState<'or' | 'and' | 'wildcard' | 'regex'>('or');
  const [logContextLines, setLogContextLines] = useState<number>(0);
  const [convertTargetCs, setConvertTargetCs] = useState<'utf-8' | 'utf-8-bom' | 'gb18030' | 'utf-16le'>('utf-8');
  const [convertEol, setConvertEol] = useState<'lf' | 'crlf'>('lf');
  const [logCaseSensitive, setLogCaseSensitive] = useState(false);
  const [logInvert, setLogInvert] = useState(false);
  const [logViewMode, setLogViewMode] = useState<'lines' | 'blocks' | 'bookmarks'>('lines');
  const [bookmarks, setBookmarks] = useState<Record<number, boolean>>({});

  // --- Tab 2: Sequence & Column Batch Generator ---
  const [genMode, setGenMode] = useState<'range' | 'table'>('range');
  const [genTemplate, setGenTemplate] = useState(SEQUENCE_PRESETS[0].template);
  const [genStart, setGenStart] = useState(1);
  const [genStep, setGenStep] = useState(1);
  const [genCount, setGenCount] = useState(24);
  const [genPad, setGenPad] = useState(2);
  const [genStartVlan, setGenStartVlan] = useState(10);
  const [genVlanStep, setGenVlanStep] = useState(0);
  const [genStartIp, setGenStartIp] = useState('10.10.1.1');
  const [genIpStep, setGenIpStep] = useState(256);
  const [genTableInput, setGenTableInput] = useState(SEQUENCE_PRESETS[3].tableInput ?? '');

  // --- Tab 3: Text Cleaning Pipeline ---
  const [cleanInput, setCleanInput] = useState(SAMPLE_ARP_OUTPUT);
  const [stripAnsi, setStripAnsi] = useState(true);
  const [stripPaging, setStripPaging] = useState(true);
  const [stripControl, setStripControl] = useState(true);
  const [trimLines, setTrimLines] = useState(true);
  const [removeEmpty, setRemoveEmpty] = useState(true);
  const [cleanFilterMode, setCleanFilterMode] = useState<'none' | 'keep' | 'exclude'>('none');
  const [cleanFilterQuery, setCleanFilterQuery] = useState('');
  const [cleanFilterRegex, setCleanFilterRegex] = useState(false);
  const [extractCols, setExtractCols] = useState('1,2,5');
  const [colOutputFormat, setColOutputFormat] = useState<'space' | 'tab' | 'csv' | 'markdown'>('markdown');
  const [cleanSortMode, setCleanSortMode] = useState<SortMode>('ip-asc');
  const [cleanDedup, setCleanDedup] = useState(true);

  // --- Tab 4: Hex & Real-Time Encoding Preview ---
  const [hexSourceText, setHexSourceText] = useState('sysname 核心交换机-01\r\ninterface Gi0/0/1\x1b[32m UP\x1b[0m\n');
  const [hexRawBytes, setHexRawBytes] = useState<Uint8Array | null>(null);
  const [hexNativeSlice, setHexNativeSlice] = useState<LogHexSlice | null>(null);
  const [hexOffsetInput, setHexOffsetInput] = useState('0');
  const [hexSelStart, setHexSelStart] = useState(0);
  const [hexSelLen, setHexSelLen] = useState(8);

  // Native large-file operations
  const openNativeLog = async (overrideCharset?: string, pathOverride?: string) => {
    const p = (pathOverride ?? nativePath).trim();
    if (!p) {
      toast('请先填写本地文件路径');
      return;
    }
    if (pathOverride) setNativePath(pathOverride);
    const cs = overrideCharset ?? charsetOpt;
    setNativeBusy(true);
    setNativeErr(null);
    setNativeFilterRes(null);
    try {
      const meta = await nativeBridge.logOpen(p, cs === 'auto' ? undefined : cs);
      setNativeMeta(meta);
      setNativeLines(meta.previewLines);
      setNativePageStart(1);
      setJumpInput('1');
      setBookmarks({});
      toast(`已索引 ${meta.fileName}（${fmtSize(meta.sizeBytes)} · ${meta.totalLines.toLocaleString()} 行 · ${meta.charsetLabel} · ${meta.scanMs}ms）`);
    } catch (e) {
      setNativeErr(e instanceof Error ? e.message : String(e));
    } finally {
      setNativeBusy(false);
    }
  };

  const loadNativePage = async (startLine: number) => {
    if (!nativeMeta) return;
    const clamped = Math.max(1, Math.min(Math.max(1, nativeMeta.totalLines), startLine));
    setNativeBusy(true);
    setNativeErr(null);
    try {
      const page = await nativeBridge.logReadLines(
        nativeMeta.path,
        clamped,
        nativePageSize,
        charsetOpt === 'auto' ? undefined : charsetOpt,
      );
      setNativeLines(page.lines);
      setNativePageStart(page.startLine);
      setJumpInput(String(page.startLine));
    } catch (e) {
      setNativeErr(e instanceof Error ? e.message : String(e));
    } finally {
      setNativeBusy(false);
    }
  };

  const runNativeFilter = async () => {
    if (!nativeMeta) return;
    if (!logQuery.trim()) {
      setNativeFilterRes(null);
      return;
    }
    setNativeBusy(true);
    setNativeErr(null);
    try {
      const res = await nativeBridge.logFilter({
        path: nativeMeta.path,
        query: logQuery,
        forcedCharset: charsetOpt === 'auto' ? undefined : charsetOpt,
        caseSensitive: logCaseSensitive,
        invertMatch: logInvert,
        matchMode: logMatchMode,
        contextLines: logContextLines,
        maxPreview: 1000,
      });
      setNativeFilterRes(res);
      toast(`流式扫描 ${res.totalScanned.toLocaleString()} 行，命中 ${res.totalMatched.toLocaleString()} 行（${res.elapsedMs}ms）`);
    } catch (e) {
      setNativeErr(e instanceof Error ? e.message : String(e));
    } finally {
      setNativeBusy(false);
    }
  };

  const exportNativeFiltered = async () => {
    if (!nativeMeta || !logQuery.trim()) return;
    setNativeBusy(true);
    try {
      const res = await nativeBridge.logExportFiltered({
        path: nativeMeta.path,
        query: logQuery,
        forcedCharset: charsetOpt === 'auto' ? undefined : charsetOpt,
        caseSensitive: logCaseSensitive,
        invertMatch: logInvert,
        matchMode: logMatchMode,
        contextLines: logContextLines,
        includeLineNumbers: true,
      });
      toast(`已流式导出 ${res.matchedLines.toLocaleString()} 行至 ${res.outputPath}`);
    } catch (e) {
      setNativeErr(e instanceof Error ? e.message : String(e));
    } finally {
      setNativeBusy(false);
    }
  };

  const convertNativeEncoding = async () => {
    if (!nativeMeta) return;
    setNativeBusy(true);
    setNativeErr(null);
    try {
      const res = await nativeBridge.logConvertEncoding({
        path: nativeMeta.path,
        sourceCharset: charsetOpt === 'auto' ? undefined : charsetOpt,
        targetCharset: convertTargetCs,
        lineEnding: convertEol,
      });
      toast(`已流式转码 ${res.linesConverted.toLocaleString()} 行（${res.sourceCharset} → ${res.targetCharset}），保存至 ${res.outputPath}`);
    } catch (e) {
      setNativeErr(e instanceof Error ? e.message : String(e));
    } finally {
      setNativeBusy(false);
    }
  };

  const loadNativeHex = async (offsetOverride?: number, pathOverride?: string) => {
    const p = (pathOverride ?? nativeMeta?.path ?? nativePath).trim();
    if (!p) {
      toast('请先在上方或「大日志」页签指定本地文件路径');
      return;
    }
    if (pathOverride) setNativePath(pathOverride);
    const off = offsetOverride ?? Math.max(0, Number.parseInt(hexOffsetInput, 10) || 0);
    setNativeBusy(true);
    try {
      const slice = await nativeBridge.logReadHex(p, off, 1024);
      setHexNativeSlice(slice);
      setHexRawBytes(hexStringToBytes(slice.rawHex));
      setHexOffsetInput(String(slice.offset));
      setHexSelStart(0);
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    } finally {
      setNativeBusy(false);
    }
  };

  const openNativeRef = useRef(openNativeLog);
  openNativeRef.current = openNativeLog;
  const loadNativeHexRef = useRef(loadNativeHex);
  loadNativeHexRef.current = loadNativeHex;

  // Desktop: fetch recent terminal logs + attach Tauri v2 OS file drag-drop listener (zero RAM copy for multi-GB files)
  useEffect(() => {
    if (!native) return;
    let disposed = false;
    let unlisten: (() => void) | null = null;
    void nativeBridge
      .logListRecentLogs()
      .then((list) => {
        if (!disposed) setRecentLogs(list);
      })
      .catch(() => {});

    void import('@tauri-apps/api/webview')
      .then(({ getCurrentWebview }) => {
        if (disposed) return null;
        return getCurrentWebview().onDragDropEvent((ev) => {
          if (disposed) return;
          if (ev.payload.type === 'enter' || ev.payload.type === 'over') {
            setNativeDragOver(true);
          } else if (ev.payload.type === 'leave') {
            setNativeDragOver(false);
          } else if (ev.payload.type === 'drop') {
            setNativeDragOver(false);
            const first = ev.payload.paths?.[0];
            if (!first) return;
            if (tabRef.current === 'hex') {
              void loadNativeHexRef.current(0, first);
            } else {
              setTab('log');
              void openNativeRef.current(undefined, first);
            }
          }
        });
      })
      .then((fn) => {
        if (!fn) return;
        if (disposed) fn();
        else unlisten = fn;
      })
      .catch(() => {});

    return () => {
      disposed = true;
      if (unlisten) unlisten();
    };
  }, [native]);

  const handleDropTextFile = async (files: File[]) => {
    const f = files[0];
    if (!f) return;
    const decoded = await readFileTextSmart(f, charsetOpt === 'auto' ? undefined : charsetOpt);
    setNativeMeta(null);
    setNativeFilterRes(null);
    setMemText(decoded.text);
    setMemLabel(`${f.name} · ${fmtSize(f.size)} · ${decoded.label}`);
    setHexRawBytes(decoded.raw.slice(0, 65536));
    setHexNativeSlice(null);
    setBookmarks({});
    toast(`已载入 ${f.name}（识别编码：${decoded.label}）`);
  };

  // In-memory lines & filtering
  const memAllLines = useMemo<LogLineRow[]>(() => {
    return memText.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n').map((text, idx) => ({
      lineNo: idx + 1,
      text,
    }));
  }, [memText]);

  const displayedLines = useMemo<LogLineRow[]>(() => {
    if (nativeMeta) {
      const base = nativeFilterRes ? nativeFilterRes.matches : nativeLines;
      if (logViewMode === 'bookmarks') return base.filter((r) => bookmarks[r.lineNo]);
      return base;
    }
    let rows = memAllLines;
    if (logViewMode === 'bookmarks') {
      return rows.filter((r) => bookmarks[r.lineNo]);
    }
    const q = logQuery.trim();
    if (q) {
      let memRegex: RegExp | null = null;
      if (logMatchMode === 'regex') {
        try {
          memRegex = new RegExp(q, logCaseSensitive ? '' : 'i');
        } catch {
          return [];
        }
      }
      const terms = q
        .split('|')
        .map((s) => (logCaseSensitive ? s.trim() : s.trim().toLowerCase()))
        .filter(Boolean);
      const matchedIdx = new Set<number>();
      rows.forEach((r, idx) => {
        const hay = logCaseSensitive ? r.text : r.text.toLowerCase();
        const hit =
          logMatchMode === 'regex' && memRegex
            ? memRegex.test(r.text)
            : logMatchMode === 'and'
              ? terms.every((t) => hay.includes(t))
              : logMatchMode === 'wildcard'
                ? terms.some((t) => wildcardMatchLine(t, hay))
                : terms.some((t) => hay.includes(t));
        if (logInvert ? !hit : hit) {
          const lo = Math.max(0, idx - logContextLines);
          const hi = Math.min(rows.length - 1, idx + logContextLines);
          for (let j = lo; j <= hi; j++) matchedIdx.add(j);
        }
      });
      rows = rows.filter((_, idx) => matchedIdx.has(idx));
    }
    return rows;
  }, [nativeMeta, nativeFilterRes, nativeLines, memAllLines, logQuery, logMatchMode, logContextLines, logCaseSensitive, logInvert, logViewMode, bookmarks]);

  const sendTextToTerminal = (text: string, label: string) => {
    if (!text.trim()) {
      toast('当前无有效脚本可送入终端');
      return;
    }
    writeTerminalScriptHandoff(text, label);
    navigate('/tools/terminal');
  };

  const sendTextToLint = (text: string, label: string) => {
    if (!text.trim()) {
      toast('当前无有效配置文本可送入体检');
      return;
    }
    writeLintHandoff(text, label);
    navigate('/tools/config-lint');
  };

  const sendTextToDiff = (text: string, label: string) => {
    if (!text.trim()) {
      toast('当前无有效配置文本可送入对比');
      return;
    }
    writeDiffHandoff('before', text, label);
    navigate('/tools/config-diff');
  };

  const extractedBlocks = useMemo(
    () => extractConfigBlocks(memText, logQuery || 'interface', logCaseSensitive),
    [memText, logQuery, logCaseSensitive],
  );

  const bookmarkCount = useMemo(() => Object.values(bookmarks).filter(Boolean).length, [bookmarks]);

  const toggleBookmark = (lineNo: number) => {
    setBookmarks((prev) => ({ ...prev, [lineNo]: !prev[lineNo] }));
  };

  // Tab 2 result
  const genResult = useMemo(
    () =>
      generateSequenceConfig({
        mode: genMode,
        template: genTemplate,
        start: genStart,
        step: genStep,
        count: genCount,
        padWidth: genPad,
        startVlan: genStartVlan,
        vlanStep: genVlanStep,
        startIp: genStartIp,
        ipStep: genIpStep,
        tableInput: genTableInput,
      }),
    [genMode, genTemplate, genStart, genStep, genCount, genPad, genStartVlan, genVlanStep, genStartIp, genIpStep, genTableInput],
  );

  // Tab 3 result
  const cleanResult = useMemo(
    () =>
      runTextCleanPipeline(cleanInput, {
        stripAnsi,
        stripPaging,
        stripControl,
        trimLines,
        removeEmpty,
        filterMode: cleanFilterMode,
        filterQuery: cleanFilterQuery,
        filterRegex: cleanFilterRegex,
        extractCols,
        colOutputFormat,
        sortMode: cleanSortMode,
        dedup: cleanDedup,
      }),
    [
      cleanInput,
      stripAnsi,
      stripPaging,
      stripControl,
      trimLines,
      removeEmpty,
      cleanFilterMode,
      cleanFilterQuery,
      cleanFilterRegex,
      extractCols,
      colOutputFormat,
      cleanSortMode,
      cleanDedup,
    ],
  );

  // Tab 4 bytes & preview
  const activeHexBytes = useMemo(() => {
    if (hexRawBytes) return hexRawBytes;
    return new TextEncoder().encode(hexSourceText);
  }, [hexRawBytes, hexSourceText]);

  const hexAudit = useMemo(() => auditControlBytes(activeHexBytes), [activeHexBytes]);
  const hexPreview = useMemo(
    () => inspectHexSelection(activeHexBytes, hexSelStart, hexSelLen),
    [activeHexBytes, hexSelStart, hexSelLen],
  );

  return (
    <div className="stack">
      <PageHeader
        title="配置与大日志工作台"
        subtitle="大文件流式查看与过滤、书签与配置块抽取、多厂商语法高亮、批量配置生成、文本清洗与 Hex 编码查看"
        back
        badge={<Pill tone="ok">{native ? '本地流式' : '离线模式'}</Pill>}
      />

      <SubTabRail
        items={LOG_WORKBENCH_TABS}
        activeId={tab}
        onSelect={setTab}
        ariaLabel="配置与大日志工作台子功能"
        variant="seg"
        pickerMode="auto"
      />

      {/* ==================== TAB 1: LARGE LOG & BOOKMARK / BLOCK VIEWER ==================== */}
      {tab === 'log' && (
        <div className="stack">
          {native && (
            <div
              className="card"
              style={
                nativeDragOver
                  ? {
                      borderColor: 'var(--accent)',
                      boxShadow: '0 0 0 2px color-mix(in srgb, var(--accent) 28%, transparent)',
                    }
                  : undefined
              }
            >
              <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 8 }}>
                <strong style={{ fontSize: 13 }}>
                  <FolderOpen size={14} style={{ verticalAlign: -2, marginRight: 6 }} />
                  本地大文件直读（支持直接拖入本地文件，流式分页加载）
                </strong>
                {nativeMeta && (
                  <Pill tone="accent" mono>
                    {fmtSize(nativeMeta.sizeBytes)} · {nativeMeta.totalLines.toLocaleString()} 行 · {nativeMeta.charsetLabel}
                  </Pill>
                )}
              </div>
              {nativeDragOver && (
                <div style={{ marginBottom: 8 }}>
                  <Banner tone="accent">松开鼠标即可流式读取该文件（支持 GB 级交换机 / 防火墙日志）</Banner>
                </div>
              )}
              <div className="row-wrap" style={{ gap: 8 }}>
                <input
                  className="input mono"
                  style={{ flex: '1 1 340px' }}
                  value={nativePath}
                  onChange={(e) => setNativePath(e.target.value)}
                  placeholder="直接拖入系统文件，或粘贴绝对路径（如 /var/log/firewall.log、D:\logs\switch.txt）"
                  onKeyDown={(e) => {
                    if (e.key === 'Enter') void openNativeLog();
                  }}
                />
                <select
                  className="select select-sm"
                  value={charsetOpt}
                  onChange={(e) => {
                    setCharsetOpt(e.target.value);
                    if (nativeMeta) void openNativeLog(e.target.value);
                  }}
                >
                  <option value="auto">自动识别编码</option>
                  <option value="utf-8">UTF-8</option>
                  <option value="gb18030">GBK / GB18030</option>
                  <option value="utf-16le">UTF-16 LE</option>
                  <option value="utf-16be">UTF-16 BE</option>
                  <option value="iso-8859-1">Latin-1</option>
                </select>
                <button
                  type="button"
                  className="btn btn-primary btn-sm"
                  disabled={nativeBusy}
                  onClick={() => void openNativeLog()}
                >
                  打开文件
                </button>
                {nativeMeta && (
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => {
                      setNativeMeta(null);
                      setNativeFilterRes(null);
                    }}
                  >
                    切回内存文本
                  </button>
                )}
              </div>
              {nativeMeta && (
                <div className="row-wrap" style={{ gap: 6, marginTop: 8, paddingTop: 8, borderTop: '1px solid var(--border)' }}>
                  <span style={{ fontSize: 12, color: 'var(--muted)' }}>流式编码转换另存：</span>
                  <select
                    className="select select-sm"
                    value={convertTargetCs}
                    onChange={(e) => setConvertTargetCs(e.target.value as 'utf-8' | 'utf-8-bom' | 'gb18030' | 'utf-16le')}
                  >
                    <option value="utf-8">转为 UTF-8</option>
                    <option value="utf-8-bom">转为 UTF-8 BOM</option>
                    <option value="gb18030">转为 GBK / GB18030</option>
                    <option value="utf-16le">转为 UTF-16 LE</option>
                  </select>
                  <select
                    className="select select-sm"
                    value={convertEol}
                    onChange={(e) => setConvertEol(e.target.value as 'lf' | 'crlf')}
                  >
                    <option value="lf">LF (Unix)</option>
                    <option value="crlf">CRLF (Windows)</option>
                  </select>
                  <button
                    type="button"
                    className="btn btn-sm"
                    disabled={nativeBusy}
                    onClick={() => void convertNativeEncoding()}
                  >
                    <Download size={12} /> 转码另存文件
                  </button>
                </div>
              )}
              {recentLogs.length > 0 && (
                <div className="chip-strip" style={{ marginTop: 8 }}>
                  <span className="chip-strip-label">
                    <Clock size={12} style={{ verticalAlign: -2, marginRight: 3 }} />
                    近期终端日志：
                  </span>
                  {recentLogs.slice(0, 6).map((f) => (
                    <button
                      key={f.path}
                      type="button"
                      className={`chip mono${nativeMeta?.path === f.path ? ' active' : ''}`}
                      onClick={() => void openNativeLog(undefined, f.path)}
                      title={`${f.path} (${fmtSize(f.sizeBytes)})`}
                    >
                      {f.fileName} · {fmtSize(f.sizeBytes)}
                    </button>
                  ))}
                </div>
              )}
              {nativeErr && (
                <div style={{ marginTop: 8 }}>
                  <Banner tone="err">{nativeErr}</Banner>
                </div>
              )}
            </div>
          )}

          {!nativeMeta && (
            <FileDropZone
              className="card"
              maxSize={25 * 1024 * 1024}
              onFiles={(files) => void handleDropTextFile(files)}
              hint="拖放 .cfg / .log / .txt 配置文件或日志（自动识别 GBK / UTF-8 / UTF-16 零乱码）"
            >
              <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 8 }}>
                <div className="row-wrap" style={{ gap: 6 }}>
                  <strong style={{ fontSize: 13 }}>当前文档：</strong>
                  <Pill tone="accent" sq>{memLabel}</Pill>
                  <Pill sq mono>{memAllLines.length} 行</Pill>
                </div>
                <div className="row-wrap" style={{ gap: 6 }}>
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => {
                      setMemText(SAMPLE_SWITCH_CONFIG);
                      setMemLabel('内置交换机配置样例（UTF-8）');
                      setBookmarks({});
                    }}
                  >
                    载入交换机配置样例
                  </button>
                  <button type="button" className="btn btn-sm" onClick={() => setMemText('')}>
                    清空
                  </button>
                </div>
              </div>
              <textarea
                className="textarea mono"
                style={{ minHeight: 110 }}
                value={memText}
                onChange={(e) => {
                  setMemText(e.target.value);
                  setMemLabel('手动编辑缓冲区');
                }}
                placeholder="粘贴交换机配置或巡检日志，或将文件拖放到此处…"
              />
            </FileDropZone>
          )}

          <div className="card">
            <div className="row-wrap" style={{ gap: 8, marginBottom: 10, alignItems: 'center' }}>
              <div style={{ position: 'relative', flex: '1 1 260px' }}>
                <Filter size={14} style={{ position: 'absolute', left: 10, top: 10, color: 'var(--muted)' }} />
                <input
                  className="input mono"
                  style={{ width: '100%', paddingLeft: 30 }}
                  value={logQuery}
                  onChange={(e) => setLogQuery(e.target.value)}
                  onKeyDown={(e) => {
                    if (e.key === 'Enter' && nativeMeta) void runNativeFilter();
                  }}
                  placeholder={
                    logMatchMode === 'regex'
                      ? '完整正则表达式，如：Gi0/0/\\d+.*(down|err-disable)'
                      : logMatchMode === 'wildcard'
                        ? '通配符匹配（支持 * ? ^ $，| 分隔），如：^interface* | Gi0/0/?*down$'
                        : logMatchMode === 'and'
                          ? '多词同时命中（用 | 分隔），如：ERR | Gi0/0/1'
                          : '多关键字用 | 分隔，例如：vlan 100 | shutdown | ERR | down'
                  }
                />
              </div>
              <select
                className="select select-sm"
                value={logMatchMode}
                onChange={(e) => setLogMatchMode(e.target.value as 'or' | 'and' | 'wildcard' | 'regex')}
                title="匹配逻辑：任一词 OR / 全部词 AND / 通配符 *?^$ / 完整正则 Regex"
              >
                <option value="or">任一词 (OR)</option>
                <option value="and">全部词 (AND)</option>
                <option value="wildcard">通配符 (*?^$)</option>
                <option value="regex">完整正则 (Regex)</option>
              </select>
              <select
                className="select select-sm"
                value={logContextLines}
                onChange={(e) => setLogContextLines(Number(e.target.value))}
                title="命中行前后上下文行数（类似 grep -C）"
              >
                <option value={0}>无上下文</option>
                <option value={2}>上下文 ±2 行</option>
                <option value={5}>上下文 ±5 行</option>
              </select>
              <label className="row" style={{ gap: 4, fontSize: 12, cursor: 'pointer' }}>
                <input type="checkbox" checked={logInvert} onChange={(e) => setLogInvert(e.target.checked)} />
                反向剔除
              </label>
              <label className="row" style={{ gap: 4, fontSize: 12, cursor: 'pointer' }}>
                <input type="checkbox" checked={logCaseSensitive} onChange={(e) => setLogCaseSensitive(e.target.checked)} />
                区分大小写
              </label>
              <label className="row" style={{ gap: 4, fontSize: 12, cursor: 'pointer' }}>
                <input type="checkbox" checked={syntaxHighlight} onChange={(e) => setSyntaxHighlight(e.target.checked)} />
                网工语法高亮
              </label>
              {nativeMeta && (
                <>
                  <button
                    type="button"
                    className="btn btn-primary btn-sm"
                    disabled={nativeBusy}
                    onClick={() => void runNativeFilter()}
                  >
                    全文件流式筛选
                  </button>
                  <button
                    type="button"
                    className="btn btn-sm"
                    disabled={nativeBusy || !logQuery.trim()}
                    onClick={() => void exportNativeFiltered()}
                  >
                    <Download size={13} /> 流式导出文件
                  </button>
                </>
              )}
            </div>

            <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 10 }}>
              <div className="row-wrap" style={{ gap: 6 }}>
                <button
                  type="button"
                  className={`chip${logViewMode === 'lines' ? ' active' : ''}`}
                  onClick={() => setLogViewMode('lines')}
                >
                  行视图 ({displayedLines.length})
                </button>
                {!nativeMeta && (
                  <button
                    type="button"
                    className={`chip${logViewMode === 'blocks' ? ' active' : ''}`}
                    onClick={() => setLogViewMode('blocks')}
                  >
                    <Layers size={12} /> 整块配置抽取 ({extractedBlocks.length} 块)
                  </button>
                )}
                <button
                  type="button"
                  className={`chip${logViewMode === 'bookmarks' ? ' active' : ''}`}
                  onClick={() => setLogViewMode('bookmarks')}
                >
                  <Bookmark size={12} /> 仅看书签 ({bookmarkCount})
                </button>
              </div>

              <div className="row-wrap" style={{ gap: 6 }}>
                {nativeMeta && !nativeFilterRes && (
                  <>
                    <button
                      type="button"
                      className="btn btn-sm"
                      disabled={nativeBusy || nativePageStart <= 1}
                      onClick={() => void loadNativePage(Math.max(1, nativePageStart - nativePageSize))}
                    >
                      上一页
                    </button>
                    <input
                      className="input mono"
                      style={{ width: 84, height: 30, fontSize: 12 }}
                      value={jumpInput}
                      onChange={(e) => setJumpInput(e.target.value.replace(/\D/g, ''))}
                      onKeyDown={(e) => {
                        if (e.key === 'Enter') void loadNativePage(Number(jumpInput) || 1);
                      }}
                      title="输入目标行号回车跳转"
                    />
                    <button
                      type="button"
                      className="btn btn-sm"
                      disabled={nativeBusy}
                      onClick={() => void loadNativePage(Number(jumpInput) || 1)}
                    >
                      跳行
                    </button>
                    <button
                      type="button"
                      className="btn btn-sm"
                      disabled={nativeBusy || nativePageStart + nativePageSize > nativeMeta.totalLines}
                      onClick={() => void loadNativePage(nativePageStart + nativePageSize)}
                    >
                      下一页
                    </button>
                    <select
                      className="select select-sm"
                      value={nativePageSize}
                      onChange={(e) => setNativePageSize(Number(e.target.value))}
                    >
                      <option value={100}>100 行/页</option>
                      <option value={200}>200 行/页</option>
                      <option value={500}>500 行/页</option>
                    </select>
                  </>
                )}
                {nativeFilterRes && (
                  <button type="button" className="btn btn-sm" onClick={() => setNativeFilterRes(null)}>
                    退出筛选 ({nativeFilterRes.totalMatched.toLocaleString()} 命中)
                  </button>
                )}
                <CopyButton
                  text={
                    logViewMode === 'blocks'
                      ? extractedBlocks.map((b) => b.content).join('\n#\n')
                      : displayedLines.map((r) => r.text).join('\n')
                  }
                  label="复制当前结果"
                />
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => {
                    const txt =
                      logViewMode === 'blocks'
                        ? extractedBlocks.map((b) => b.content).join('\n#\n')
                        : displayedLines.slice(0, 80).map((r) => r.text).join('\n');
                    setHexNativeSlice(null);
                    setHexRawBytes(null);
                    setHexSourceText(txt);
                    setHexSelStart(0);
                    setTab('hex');
                    toast('已将当前结果送入 Hex 与控制字符体检');
                  }}
                >
                  <Code2 size={13} /> 送入 Hex
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => {
                    const txt =
                      logViewMode === 'blocks'
                        ? extractedBlocks.map((b) => b.content).join('\n#\n')
                        : displayedLines.map((r) => r.text).join('\n');
                    sendTextToLint(txt, nativeMeta ? nativeMeta.fileName : memLabel);
                  }}
                >
                  <ShieldCheck size={13} /> 送入体检 Lint
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => {
                    const txt =
                      logViewMode === 'blocks'
                        ? extractedBlocks.map((b) => b.content).join('\n#\n')
                        : displayedLines.map((r) => r.text).join('\n');
                    sendTextToDiff(txt, nativeMeta ? nativeMeta.fileName : memLabel);
                  }}
                >
                  <GitCompareArrows size={13} /> 送入对比 Diff
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => {
                    const txt =
                      logViewMode === 'blocks'
                        ? extractedBlocks.map((b) => b.content).join('\n#\n')
                        : displayedLines.map((r) => r.text).join('\n');
                    sendTextToTerminal(txt, nativeMeta ? nativeMeta.fileName : memLabel);
                  }}
                >
                  <Terminal size={13} /> 送入终端慢发
                </button>
              </div>
            </div>

            {logViewMode === 'blocks' && !nativeMeta ? (
              extractedBlocks.length === 0 ? (
                <div className="empty-state">未匹配到包含「{logQuery || 'interface'}」的缩进配置块</div>
              ) : (
                <div className="stack" style={{ gap: 8, maxHeight: 440, overflowY: 'auto' }}>
                  {extractedBlocks.map((blk, i) => (
                    <div
                      key={i}
                      style={{
                        border: '1px solid var(--border)',
                        borderRadius: 8,
                        overflow: 'hidden',
                      }}
                    >
                      <div
                        className="row"
                        style={{
                          justifyContent: 'space-between',
                          padding: '5px 10px',
                          background: 'var(--bg-elev)',
                          borderBottom: '1px solid var(--border)',
                          fontSize: 12,
                        }}
                      >
                        <strong className="mono">{blk.header}</strong>
                        <span className="mono" style={{ color: 'var(--muted)' }}>
                          L{blk.startLine}–L{blk.endLine}
                        </span>
                      </div>
                      <pre className="code-block" style={{ margin: 0, borderRadius: 0, border: 0 }}>
                        {blk.content.split('\n').map((l, li) => (
                          <div key={li}>
                            <HighlightedLine text={l} enabled={syntaxHighlight} />
                          </div>
                        ))}
                      </pre>
                    </div>
                  ))}
                </div>
              )
            ) : (
              <div
                className="mono"
                style={{
                  maxHeight: 460,
                  overflowY: 'auto',
                  background: 'var(--bg-elev)',
                  borderRadius: 8,
                  border: '1px solid var(--border)',
                  fontSize: 12,
                  lineHeight: 1.6,
                }}
              >
                {displayedLines.length === 0 ? (
                  <div className="empty-state">当前视图无匹配行（点击左侧行号可添加/取消书签）</div>
                ) : (
                  displayedLines.slice(0, 1000).map((row) => {
                    const marked = Boolean(bookmarks[row.lineNo]);
                    return (
                      <div
                        key={row.lineNo}
                        style={{
                          display: 'flex',
                          alignItems: 'flex-start',
                          gap: 10,
                          padding: '1px 10px',
                          background: marked ? 'color-mix(in srgb, var(--warn) 14%, transparent)' : undefined,
                          borderBottom: '1px solid color-mix(in srgb, var(--border) 45%, transparent)',
                        }}
                      >
                        <button
                          type="button"
                          onClick={() => toggleBookmark(row.lineNo)}
                          title={marked ? '取消书签' : '点击标记书签'}
                          style={{
                            minWidth: 64,
                            textAlign: 'right',
                            border: 0,
                            background: 'transparent',
                            color: marked ? 'var(--warn)' : 'var(--muted)',
                            fontWeight: marked ? 700 : 400,
                            cursor: 'pointer',
                            padding: 0,
                            fontFamily: 'var(--font-mono)',
                            fontSize: 11.5,
                            flexShrink: 0,
                            userSelect: 'none',
                          }}
                        >
                          {marked ? '★ ' : ''}
                          {row.lineNo}
                        </button>
                        <span style={{ whiteSpace: 'pre-wrap', wordBreak: 'break-all', flex: 1 }}>
                          <HighlightedLine text={row.text} enabled={syntaxHighlight} />
                        </span>
                      </div>
                    );
                  })
                )}
              </div>
            )}
          </div>
        </div>
      )}

      {/* ==================== TAB 2: COLUMN / SEQUENCE BATCH CONFIG GENERATOR ==================== */}
      {tab === 'gen' && (
        <div className="stack">
          <div className="card stack" style={{ gap: 14 }}>
            {/* Top Mode & Presets Bar */}
            <div
              className="stack"
              style={{ gap: 10, paddingBottom: 12, borderBottom: '1px solid var(--border)' }}
            >
              <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 10 }}>
                <div className="seg" role="tablist" aria-label="批量生成模式">
                  <button
                    type="button"
                    className={`seg-btn${genMode === 'range' ? ' active' : ''}`}
                    onClick={() => setGenMode('range')}
                  >
                    序号递增（列模式）
                  </button>
                  <button
                    type="button"
                    className={`seg-btn${genMode === 'table' ? ' active' : ''}`}
                    onClick={() => setGenMode('table')}
                  >
                    Excel 多列套模板
                  </button>
                </div>
                <Pill tone="accent" sq mono>
                  已生成 {genResult.itemCount} 段
                </Pill>
              </div>

              <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
                <span style={{ fontSize: 12, color: 'var(--muted)', display: 'inline-flex', alignItems: 'center', gap: 4 }}>
                  <Wand2 size={13} />
                  常用预设：
                </span>
                {[...SEQUENCE_PRESETS, ...customBatchPresets].map((p) => (
                  <button
                    key={p.id}
                    type="button"
                    className="chip"
                    onClick={() => {
                      setGenMode(p.mode);
                      setGenTemplate(p.template);
                      if (p.start !== undefined) setGenStart(p.start);
                      if (p.step !== undefined) setGenStep(p.step);
                      if (p.count !== undefined) setGenCount(p.count);
                      if (p.padWidth !== undefined) setGenPad(p.padWidth);
                      if (p.startVlan !== undefined) setGenStartVlan(p.startVlan);
                      if (p.vlanStep !== undefined) setGenVlanStep(p.vlanStep);
                      if (p.startIp !== undefined) setGenStartIp(p.startIp);
                      if (p.ipStep !== undefined) setGenIpStep(p.ipStep);
                      if (p.tableInput !== undefined) setGenTableInput(p.tableInput);
                    }}
                  >
                    {p.label}
                  </button>
                ))}
              </div>
            </div>

            {/* Structured 4x2 Parameter Grid or Table Input */}
            {genMode === 'range' ? (
              <div
                style={{
                  background: 'var(--surface-2)',
                  border: '1px solid var(--border)',
                  borderRadius: 10,
                  padding: 12,
                  display: 'grid',
                  gridTemplateColumns: 'repeat(auto-fit, minmax(175px, 1fr))',
                  gap: 10,
                }}
              >
                <div>
                  <label className="label">起始 <code>{'{i}'}</code></label>
                  <input className="input input-sm mono" style={{ width: '100%' }} type="number" value={genStart} onChange={(e) => setGenStart(Number(e.target.value))} />
                </div>
                <div>
                  <label className="label">序号步长</label>
                  <input className="input input-sm mono" style={{ width: '100%' }} type="number" value={genStep} onChange={(e) => setGenStep(Number(e.target.value))} />
                </div>
                <div>
                  <label className="label">生成数量</label>
                  <input className="input input-sm mono" style={{ width: '100%' }} type="number" value={genCount} onChange={(e) => setGenCount(Number(e.target.value))} />
                </div>
                <div>
                  <label className="label">补零位宽 <code>{'{i0}'}</code></label>
                  <input className="input input-sm mono" style={{ width: '100%' }} type="number" value={genPad} onChange={(e) => setGenPad(Number(e.target.value))} />
                </div>
                <div>
                  <label className="label">起始 VLAN <code>{'{vlan}'}</code></label>
                  <input className="input input-sm mono" style={{ width: '100%' }} type="number" value={genStartVlan} onChange={(e) => setGenStartVlan(Number(e.target.value))} />
                </div>
                <div>
                  <label className="label">VLAN 步长</label>
                  <input className="input input-sm mono" style={{ width: '100%' }} type="number" value={genVlanStep} onChange={(e) => setGenVlanStep(Number(e.target.value))} />
                </div>
                <div>
                  <label className="label">起始 IP <code>{'{ip}'}</code></label>
                  <input className="input input-sm mono" style={{ width: '100%' }} value={genStartIp} onChange={(e) => setGenStartIp(e.target.value)} />
                </div>
                <div>
                  <label className="label">IP 步长</label>
                  <input className="input input-sm mono" style={{ width: '100%' }} type="number" value={genIpStep} onChange={(e) => setGenIpStep(Number(e.target.value))} />
                </div>
              </div>
            ) : (
              <div>
                <label className="label">粘贴 Excel / TSV / CSV / 空格分列数据（依次映射为 {'{c1}'}, {'{c2}'}, {'{c3}'}...）</label>
                <textarea
                  className="textarea mono"
                  style={{ minHeight: 96 }}
                  value={genTableInput}
                  onChange={(e) => setGenTableInput(e.target.value)}
                />
              </div>
            )}

            {/* Strictly Aligned Dual-Pane Editor & Preview */}
            <div className="io-split">
              <div className="io-pane io-h-tall">
                <div className="io-pane-head">
                  <div className="io-pane-title">
                    <span className="io-pane-dot" />
                    <span>配置模板</span>
                  </div>
                  <span className="io-pane-meta" style={{ overflow: 'hidden', textOverflow: 'ellipsis' }}>
                    变量：{genMode === 'range' ? '{i} {i0} {hex} {vlan} {ip}' : '{i} {i0} {c1} {c2} {c3}'}
                  </span>
                </div>
                <textarea
                  className="io-textarea mono"
                  value={genTemplate}
                  onChange={(e) => setGenTemplate(e.target.value)}
                />
              </div>

              <div className="io-pane io-h-tall">
                <div className="io-pane-head">
                  <div className="io-pane-title">
                    <span className="io-pane-dot ok" />
                    <span>实时预览（共 {genResult.itemCount} 段）</span>
                  </div>
                  <div className="io-pane-actions">
                    <button
                      type="button"
                      className="io-pane-btn"
                      title="复制生成脚本"
                      disabled={!genResult.output}
                      onClick={async () => {
                        if (genResult.output && (await copyText(genResult.output))) toast('已复制生成脚本');
                      }}
                    >
                      <Copy size={11} /> 复制
                    </button>
                  </div>
                </div>
                {genResult.error ? (
                  <div style={{ padding: 10 }}>
                    <Banner tone="err">{genResult.error}</Banner>
                  </div>
                ) : (
                  <pre className="io-pre mono">
                    {genResult.output.split('\n').map((line, i) => (
                      <div key={i}>
                        <HighlightedLine text={line} enabled />
                      </div>
                    ))}
                  </pre>
                )}
              </div>
            </div>

            {/* Unified Single-Row Output Handoff Toolbar */}
            <div
              className="row-wrap"
              style={{
                justifyContent: 'space-between',
                alignItems: 'center',
                gap: 8,
                paddingTop: 10,
                borderTop: '1px solid var(--border)',
              }}
            >
              <span style={{ fontSize: 12, color: 'var(--muted)' }}>
                输出联动：可直接将生成脚本送入查看器、规范体检、差异对比或运维终端
              </span>
              <div className="row-wrap" style={{ gap: 6 }}>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => {
                    setMemText(genResult.output);
                    setMemLabel(`批量生成脚本（${genResult.itemCount} 段）`);
                    setNativeMeta(null);
                    setTab('log');
                    toast('已送入「大日志与书签过滤」视图');
                  }}
                >
                  <FileCode2 size={13} /> 送入查看器
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => sendTextToLint(genResult.output, `批量配置生成（${genResult.itemCount} 段）`)}
                >
                  <ShieldCheck size={13} /> 体检 Lint
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => sendTextToDiff(genResult.output, `批量配置生成（${genResult.itemCount} 段）`)}
                >
                  <GitCompareArrows size={13} /> 对比 Diff
                </button>
                <button
                  type="button"
                  className="btn btn-sm btn-primary"
                  onClick={() => sendTextToTerminal(genResult.output, `批量配置生成（${genResult.itemCount} 段）`)}
                >
                  <Terminal size={13} /> 送入终端慢发
                </button>
              </div>
            </div>
          </div>
        </div>
      )}

      {/* ==================== TAB 3: TEXT CLEANING PIPELINE ==================== */}
      {tab === 'clean' && (
        <div className="stack">
          <div className="kpi-4">
            <StatBox label="输入行数" value={cleanResult.inputLines} />
            <StatBox label="输出行数" value={cleanResult.outputLines} tone="accent" />
            <StatBox label="剥离 ANSI / 去空行" value={`${cleanResult.ansiStripped} / ${cleanResult.removedEmpty}`} tone="ok" />
            <StatBox label="去重移除" value={cleanResult.removedDedup} tone={cleanResult.removedDedup > 0 ? 'warn' : undefined} />
          </div>

          <div className="card">
            <div className="row-wrap" style={{ gap: 10, marginBottom: 10, justifyContent: 'space-between' }}>
              <div className="row-wrap" style={{ gap: 10 }}>
                <label className="row" style={{ gap: 4, fontSize: 12.5, cursor: 'pointer' }}>
                  <input type="checkbox" checked={stripAnsi} onChange={(e) => setStripAnsi(e.target.checked)} />
                  去 ANSI 色码
                </label>
                <label className="row" style={{ gap: 4, fontSize: 12.5, cursor: 'pointer' }}>
                  <input type="checkbox" checked={stripPaging} onChange={(e) => setStripPaging(e.target.checked)} />
                  去 More 分页符
                </label>
                <label className="row" style={{ gap: 4, fontSize: 12.5, cursor: 'pointer' }}>
                  <input type="checkbox" checked={stripControl} onChange={(e) => setStripControl(e.target.checked)} />
                  去控制字符
                </label>
                <label className="row" style={{ gap: 4, fontSize: 12.5, cursor: 'pointer' }}>
                  <input type="checkbox" checked={trimLines} onChange={(e) => setTrimLines(e.target.checked)} />
                  裁剪空白
                </label>
                <label className="row" style={{ gap: 4, fontSize: 12.5, cursor: 'pointer' }}>
                  <input type="checkbox" checked={removeEmpty} onChange={(e) => setRemoveEmpty(e.target.checked)} />
                  去空行
                </label>
                <label className="row" style={{ gap: 4, fontSize: 12.5, cursor: 'pointer' }}>
                  <input type="checkbox" checked={cleanDedup} onChange={(e) => setCleanDedup(e.target.checked)} />
                  去重
                </label>
              </div>
              <button
                type="button"
                className="btn btn-sm"
                onClick={() => {
                  setCleanInput(SAMPLE_ARP_OUTPUT);
                  setExtractCols('1,2,5');
                  setColOutputFormat('markdown');
                  setCleanSortMode('ip-asc');
                }}
              >
                <Sparkles size={13} /> 载入 ARP 清洗样例
              </button>
            </div>

            <div className="row-wrap" style={{ gap: 8, marginBottom: 10 }}>
              <select
                className="select select-sm"
                value={cleanSortMode}
                onChange={(e) => setCleanSortMode(e.target.value as SortMode)}
              >
                <option value="none">不排序</option>
                <option value="ip-asc">IP 数值升序</option>
                <option value="ip-desc">IP 数值降序</option>
                <option value="num-asc">数字升序（2 &lt; 10）</option>
                <option value="num-desc">数字降序</option>
                <option value="alpha-asc">字母升序</option>
                <option value="alpha-desc">字母降序</option>
              </select>

              <select
                className="select select-sm"
                value={cleanFilterMode}
                onChange={(e) => setCleanFilterMode(e.target.value as 'none' | 'keep' | 'exclude')}
              >
                <option value="none">不过滤行</option>
                <option value="keep">仅保留匹配行</option>
                <option value="exclude">删除匹配行</option>
              </select>
              {cleanFilterMode !== 'none' && (
                <>
                  <input
                    className="input mono"
                    style={{ width: 180 }}
                    value={cleanFilterQuery}
                    onChange={(e) => setCleanFilterQuery(e.target.value)}
                    placeholder="过滤词或正则"
                  />
                  <label className="row" style={{ gap: 4, fontSize: 12, cursor: 'pointer' }}>
                    <input type="checkbox" checked={cleanFilterRegex} onChange={(e) => setCleanFilterRegex(e.target.checked)} />
                    正则
                  </label>
                </>
              )}

              <input
                className="input mono"
                style={{ width: 145 }}
                value={extractCols}
                onChange={(e) => setExtractCols(e.target.value)}
                placeholder="提取列如 1,2,5（留空不切）"
                title="按空白分列后提取指定 1-based 列号，留空保持整行"
              />
              {extractCols.trim() && (
                <select
                  className="select select-sm"
                  value={colOutputFormat}
                  onChange={(e) => setColOutputFormat(e.target.value as 'space' | 'tab' | 'csv' | 'markdown')}
                >
                  <option value="markdown">输出 Markdown 表</option>
                  <option value="csv">输出 CSV</option>
                  <option value="tab">输出 TSV (Excel)</option>
                  <option value="space">输出空格分列</option>
                </select>
              )}
            </div>

            {cleanResult.error && <Banner tone="err">{cleanResult.error}</Banner>}

            <div className="io-split">
              <div className="io-pane io-h-tall">
                <div className="io-pane-head">
                  <div className="io-pane-title">
                    <span className="io-pane-dot" />
                    <span>原始文本（终端日志 / ARP / MAC / ACL）</span>
                  </div>
                </div>
                <textarea
                  className="io-textarea mono"
                  value={cleanInput}
                  onChange={(e) => setCleanInput(e.target.value)}
                />
              </div>
              <div className="io-pane io-h-tall">
                <div className="io-pane-head">
                  <div className="io-pane-title">
                    <span className="io-pane-dot ok" />
                    <span>清洗与转换结果</span>
                  </div>
                  <div className="io-pane-actions">
                    <button
                      type="button"
                      className="io-pane-btn"
                      title="复制清洗结果"
                      disabled={!cleanResult.output}
                      onClick={async () => {
                        if (cleanResult.output && (await copyText(cleanResult.output))) toast('已复制清洗结果');
                      }}
                    >
                      <Copy size={11} /> 复制
                    </button>
                  </div>
                </div>
                <pre className="io-pre mono">{cleanResult.output}</pre>
              </div>
            </div>
          </div>
        </div>
      )}

      {/* ==================== TAB 4: HEX & REAL-TIME ENCODING PREVIEW ==================== */}
      {tab === 'hex' && (
        <div className="stack">
          <div className="kpi-4">
            <StatBox label="切片总字节" value={hexAudit.totalBytes} />
            <StatBox
              label="CRLF (\\r / \\n)"
              value={`${hexAudit.crCount} / ${hexAudit.lfCount}`}
              tone={hexAudit.crCount > 0 ? 'warn' : 'ok'}
            />
            <StatBox
              label="ANSI ESC / NUL"
              value={`${hexAudit.escCount} / ${hexAudit.nulCount}`}
              tone={hexAudit.escCount > 0 || hexAudit.nulCount > 0 ? 'err' : 'ok'}
            />
            <StatBox label="非 ASCII 字节" value={hexAudit.nonAsciiCount} tone="accent" />
          </div>

          <div className="card">
            <div className="row-wrap" style={{ justifyContent: 'space-between', gap: 8, marginBottom: 8 }}>
              <strong style={{ fontSize: 13 }}>
                <Code2 size={14} style={{ verticalAlign: -2, marginRight: 6 }} />
                数据来源与偏移定位（支持按字节偏移直接读取本地大文件）
              </strong>
              {hexNativeSlice && (
                <Pill tone="accent" mono>
                  文件 {fmtSize(hexNativeSlice.fileSize)} · 偏移 0x{hexNativeSlice.offset.toString(16).toUpperCase()}
                </Pill>
              )}
            </div>

            {native && (
              <div className="row-wrap" style={{ gap: 8, marginBottom: 10 }}>
                <input
                  className="input mono"
                  style={{ flex: '1 1 260px' }}
                  value={nativePath}
                  onChange={(e) => setNativePath(e.target.value)}
                  placeholder="本地文件路径（固件 / 二进制 / 超大日志）"
                />
                <input
                  className="input mono"
                  style={{ width: 120 }}
                  value={hexOffsetInput}
                  onChange={(e) => setHexOffsetInput(e.target.value.replace(/\D/g, ''))}
                  placeholder="字节偏移"
                />
                <button type="button" className="btn btn-primary btn-sm" disabled={nativeBusy} onClick={() => void loadNativeHex()}>
                  按偏移读取 1KB Hex
                </button>
                {hexNativeSlice && (
                  <>
                    <button
                      type="button"
                      className="btn btn-sm"
                      disabled={nativeBusy || hexNativeSlice.offset === 0}
                      onClick={() => void loadNativeHex(Math.max(0, hexNativeSlice.offset - 1024))}
                    >
                      上 1KB
                    </button>
                    <button
                      type="button"
                      className="btn btn-sm"
                      disabled={nativeBusy || hexNativeSlice.offset + 1024 >= hexNativeSlice.fileSize}
                      onClick={() => void loadNativeHex(hexNativeSlice.offset + 1024)}
                    >
                      下 1KB
                    </button>
                  </>
                )}
              </div>
            )}

            {!hexNativeSlice && (
              <div style={{ marginBottom: 10 }}>
                <div className="row" style={{ justifyContent: 'space-between', marginBottom: 4 }}>
                  <label className="label" style={{ margin: 0 }}>文本转字节即时检验（用于排查隐藏 `\r`、ANSI 转义、GBK 乱码字节）</label>
                  {hexRawBytes && (
                    <button type="button" className="btn btn-sm" onClick={() => setHexRawBytes(null)}>
                      切回文本输入
                    </button>
                  )}
                </div>
                <textarea
                  className="textarea mono"
                  style={{ minHeight: 68 }}
                  value={hexSourceText}
                  onChange={(e) => {
                    setHexRawBytes(null);
                    setHexSourceText(e.target.value);
                    setHexSelStart(0);
                  }}
                />
              </div>
            )}

            <div
              style={{
                display: 'grid',
                gridTemplateColumns: 'repeat(auto-fit, minmax(min(100%, 420px), 1fr))',
                gap: 14,
                alignItems: 'start',
              }}
            >
              {/* Hex + ASCII Grid */}
              <div style={{ minWidth: 0 }}>
                <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 6, gap: 6 }}>
                  <span style={{ fontSize: 12, fontWeight: 700 }}>
                    Hex + ASCII 视图（点击任意字节设置编码预览起点；红/橙底为控制字符）
                  </span>
                  <div className="row" style={{ gap: 4 }}>
                    <span style={{ fontSize: 11.5, color: 'var(--muted)' }}>选中字节数：</span>
                    {[1, 2, 4, 6, 8, 16].map((n) => (
                      <button
                        key={n}
                        type="button"
                        className={`chip mono${hexSelLen === n ? ' active' : ''}`}
                        onClick={() => setHexSelLen(n)}
                      >
                        {n}B
                      </button>
                    ))}
                  </div>
                </div>
                <div
                  className="mono"
                  style={{
                    maxHeight: 340,
                    overflowY: 'auto',
                    overflowX: 'auto',
                    background: 'var(--bg-elev)',
                    borderRadius: 8,
                    border: '1px solid var(--border)',
                    padding: '8px 10px',
                    fontSize: 11.2,
                    lineHeight: 1.65,
                  }}
                >
                  {Array.from({ length: Math.min(128, Math.ceil(activeHexBytes.length / 16)) }, (_, rowIdx) => {
                    const base = rowIdx * 16;
                    const slice = activeHexBytes.slice(base, base + 16);
                    const absBase = (hexNativeSlice?.offset ?? 0) + base;
                    return (
                      <div key={base} style={{ display: 'flex', gap: 8, whiteSpace: 'pre', width: 'max-content' }}>
                        <span style={{ color: 'var(--muted)', userSelect: 'none' }}>
                          {absBase.toString(16).padStart(6, '0')}
                        </span>
                        <span>
                          {Array.from(slice).map((b, i) => {
                            const off = base + i;
                            const inSel = off >= hexSelStart && off < hexSelStart + hexSelLen;
                            const isCtrl = b < 0x20 || b === 0x7f;
                            return (
                              <span
                                key={off}
                                onClick={() => setHexSelStart(off)}
                                style={{
                                  cursor: 'pointer',
                                  padding: '0 1.5px',
                                  borderRadius: 3,
                                  marginRight: i === 7 ? 5 : 1,
                                  background: inSel
                                    ? 'var(--accent)'
                                    : b === 0x00 || b === 0x1b
                                      ? 'color-mix(in srgb, var(--err) 22%, transparent)'
                                      : isCtrl
                                        ? 'color-mix(in srgb, var(--warn) 22%, transparent)'
                                        : 'transparent',
                                  color: inSel ? '#fff' : 'var(--text)',
                                }}
                              >
                                {b.toString(16).padStart(2, '0')}
                              </span>
                            );
                          })}
                          {slice.length < 16 ? '   '.repeat(16 - slice.length) : ''}
                        </span>
                        <span style={{ color: 'var(--muted)' }}>
                          {Array.from(slice).map((b, i) => {
                            const off = base + i;
                            const inSel = off >= hexSelStart && off < hexSelStart + hexSelLen;
                            const ch = b >= 32 && b <= 126 ? String.fromCharCode(b) : '.';
                            return (
                              <span
                                key={off}
                                onClick={() => setHexSelStart(off)}
                                style={{
                                  cursor: 'pointer',
                                  background: inSel ? 'color-mix(in srgb, var(--accent) 26%, transparent)' : 'transparent',
                                  color: inSel ? 'var(--text)' : undefined,
                                }}
                              >
                                {ch}
                              </span>
                            );
                          })}
                        </span>
                      </div>
                    );
                  })}
                </div>
              </div>

              {/* UltraEdit 2026 Encoding Preview Inspector */}
              <div className="card card-tight" style={{ minWidth: 0 }}>
                <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '10px 14px', borderBottom: '1px solid var(--border)', gap: 6 }}>
                  <div className="row" style={{ gap: 6 }}>
                    <strong style={{ fontSize: 13 }}>实时编码预览</strong>
                    <Pill
                      tone={
                        hexPreview.detectedEncoding === 'utf-8' || hexPreview.detectedEncoding === 'gb18030'
                          ? 'ok'
                          : hexPreview.detectedEncoding === 'ascii'
                            ? 'accent'
                            : 'warn'
                      }
                      sq
                    >
                      {hexPreview.detectedEncoding === 'utf-8'
                        ? '识别：UTF-8'
                        : hexPreview.detectedEncoding === 'gb18030'
                          ? '识别：GBK'
                          : hexPreview.detectedEncoding === 'ascii'
                            ? '纯 ASCII'
                            : '二进制 / 截断'}
                    </Pill>
                  </div>
                  <div className="row" style={{ gap: 6 }}>
                    <Pill tone="accent" mono>
                      偏移 {hexPreview.offset} · {hexPreview.length} B
                    </Pill>
                    {hexPreview.hexSpaced && (
                      <button
                        type="button"
                        className="btn btn-sm"
                        onClick={() => {
                          void copyText(hexPreview.hexSpaced);
                          toast('已复制选中 Hex 字节');
                        }}
                      >
                        复制 Hex
                      </button>
                    )}
                  </div>
                </div>
                <table className="np-table">
                  <tbody>
                    <tr>
                      <td style={{ width: 150, color: 'var(--muted)', fontSize: 12 }}>Hex 字节</td>
                      <td className="mono" style={{ fontSize: 12, wordBreak: 'break-all' }}>{hexPreview.hexSpaced || '—'}</td>
                    </tr>
                    <tr>
                      <td style={{ color: 'var(--muted)', fontSize: 12 }}>
                        <div className="row" style={{ gap: 5 }}>
                          <span>UTF-8 解码</span>
                          {hexPreview.detectedEncoding === 'utf-8' && <Pill tone="ok" sq>匹配</Pill>}
                          {!hexPreview.utf8Valid && <Pill tone="warn" sq>非 UTF-8</Pill>}
                        </div>
                      </td>
                      <td
                        className="mono"
                        style={{
                          fontSize: 12,
                          wordBreak: 'break-all',
                          fontWeight: hexPreview.detectedEncoding === 'utf-8' ? 700 : undefined,
                          color: !hexPreview.utf8Valid ? 'var(--muted)' : undefined,
                        }}
                      >
                        {hexPreview.utf8 || '—'}
                      </td>
                    </tr>
                    <tr>
                      <td style={{ color: 'var(--muted)', fontSize: 12 }}>
                        <div className="row" style={{ gap: 5 }}>
                          <span>GBK / GB18030</span>
                          {hexPreview.detectedEncoding === 'gb18030' && <Pill tone="ok" sq>匹配</Pill>}
                          {hexPreview.detectedEncoding === 'utf-8' && <Pill tone="neutral" sq>对照</Pill>}
                        </div>
                      </td>
                      <td
                        className="mono"
                        style={{
                          fontSize: 12,
                          wordBreak: 'break-all',
                          fontWeight: hexPreview.detectedEncoding === 'gb18030' ? 700 : undefined,
                          color: hexPreview.detectedEncoding === 'utf-8' || !hexPreview.gbkValid ? 'var(--muted)' : undefined,
                        }}
                      >
                        {hexPreview.gbk || '—'}
                        {hexPreview.detectedEncoding === 'utf-8' && (
                          <div style={{ fontSize: 11, color: 'var(--muted)', fontFamily: 'var(--font-sans)', marginTop: 2 }}>
                            当前选区为合法 UTF-8 字节，按 GBK 强解会出现乱码（供排查跨编码日志乱码对照）
                          </div>
                        )}
                      </td>
                    </tr>
                    {[
                      ['ASCII（仅 0x20–0x7E）', hexPreview.ascii || '—'],
                      ['UInt8 / Int8', hexPreview.uint8 !== null ? `${hexPreview.uint8} / ${hexPreview.int8}` : '—'],
                      ['UInt16 (BE / LE)', hexPreview.uint16BE !== null ? `${hexPreview.uint16BE} / ${hexPreview.uint16LE}` : '—'],
                      ['UInt32 (BE / LE)', hexPreview.uint32BE !== null ? `${hexPreview.uint32BE} / ${hexPreview.uint32LE}` : '—'],
                      ['IPv4 (前 4 字节)', hexPreview.ipv4 ?? '需 ≥ 4 字节'],
                      ['MAC (前 6 字节)', hexPreview.mac ?? '需 ≥ 6 字节'],
                    ].map(([k, val]) => (
                      <tr key={k}>
                        <td style={{ width: 150, color: 'var(--muted)', fontSize: 12 }}>{k}</td>
                        <td className="mono" style={{ fontSize: 12, wordBreak: 'break-all' }}>
                          {val}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </div>
          </div>
        </div>
      )}
    </div>
  );
};

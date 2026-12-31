import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  DndContext,
  KeyboardSensor,
  PointerSensor,
  closestCenter,
  useSensor,
  useSensors,
  type DragEndEvent,
} from '@dnd-kit/core';
import {
  SortableContext,
  arrayMove,
  horizontalListSortingStrategy,
  sortableKeyboardCoordinates,
  useSortable,
} from '@dnd-kit/sortable';
import { restrictToHorizontalAxis } from '@dnd-kit/modifiers';
import { CSS } from '@dnd-kit/utilities';
import {
  ArrowLeftRight,
  Bookmark,
  ChevronDown,
  ChevronUp,
  Columns,
  Columns2,
  Copy,
  FileCode2,
  FoldVertical,
  FolderOpen,
  GitCompareArrows,
  Hash,
  ListOrdered,
  Plus,
  Puzzle,
  Redo2,
  Replace,
  Save,
  Search,
  ShieldCheck,
  Terminal,
  Undo2,
  UnfoldVertical,
  WrapText,
  X,
} from 'lucide-react';
import {
  CodeMirrorEditor,
  type CodeMirrorEditorHandle,
  type EditorCursorInfo,
  type EditorLanguageId,
  type FindOptions,
  type FindSummary,
} from '../../components/CodeMirrorEditor';
import { useApp } from '../../context/AppContext';
import { usePlugins } from '../../context/PluginContext';
import { isTauriNative, nativeBridge, type RecentLogFileEntry } from '../../services/nativeBridge';
import { readStorage, writeStorage } from '../../utils/format';
import { runTextCleanPipeline } from '../../utils/logWorkbench';
import { computeConfigDiff, type DiffRow, type DiffSpan } from '../../utils/configDiff';
import {
  consumeEditorHandoff,
  writeDiffHandoff,
  writeLintHandoff,
  writeTerminalScriptHandoff,
  type RemoteSftpTarget,
} from '../../utils/terminalHelpers';
import { Banner, PageHeader, Pill } from '../../components/ui';
import { FileDropZone } from '../../components/FileDropZone';

const DEFAULT_EDITOR_SAMPLE = `# 核心汇聚交换机配置示例 (Huawei VRP)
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
 port default vlan 20
 stp edged-port enable
 undo shutdown
#
interface Vlanif100
 ip address 10.10.100.1 255.255.255.0
#
ip route-static 0.0.0.0 0.0.0.0 10.10.100.254
#
`;

interface EditorDocTab {
  id: string;
  title: string;
  path: string | null;
  remoteSftp?: RemoteSftpTarget;
  content: string;
  savedContent: string;
  charset: string;
  lineEnding: 'lf' | 'crlf' | 'cr';
  language: EditorLanguageId;
  dirty: boolean;
}

const STORAGE_EDITOR_DRAFTS = 'np_v3_text_editor_tabs_v1';

function detectLanguageFromNameOrContent(name: string, content: string): EditorLanguageId {
  const lower = name.toLowerCase();
  if (lower.endsWith('.json')) return 'json';
  if (lower.endsWith('.yaml') || lower.endsWith('.yml')) return 'yaml';
  if (lower.endsWith('.ini') || lower.endsWith('.toml')) return 'ini';
  if (lower.endsWith('.sh') || lower.endsWith('.bash') || lower.endsWith('.zsh')) return 'shell';
  if (lower.endsWith('.cfg') || lower.endsWith('.conf') || lower.endsWith('.log')) return 'netconfig';
  const head = content.slice(0, 600).trim();
  if (head.startsWith('{') || head.startsWith('[')) return 'json';
  if (/(?:^|\n)\s*(?:sysname|hostname|interface\s+|vlan\s+|ip\s+route|acl\s+)/i.test(head)) return 'netconfig';
  return 'plain';
}

function makeTabId(): string {
  return `doc_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`;
}

function createInitialTabs(): EditorDocTab[] {
  const saved = readStorage<EditorDocTab[]>(STORAGE_EDITOR_DRAFTS, []);
  if (Array.isArray(saved) && saved.length > 0) {
    return saved.slice(0, 12);
  }
  return [
    {
      id: makeTabId(),
      title: 'switch-core.cfg',
      path: null,
      content: DEFAULT_EDITOR_SAMPLE,
      savedContent: DEFAULT_EDITOR_SAMPLE,
      charset: 'utf-8',
      lineEnding: 'lf',
      language: 'netconfig',
      dirty: false,
    },
  ];
}

const SortableEditorDocTab: React.FC<{
  tab: EditorDocTab;
  isAct: boolean;
  onActivate: () => void;
  onClose: () => void;
}> = ({ tab: t, isAct, onActivate, onClose }) => {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id: t.id });
  return (
    <div
      ref={setNodeRef}
      {...attributes}
      {...listeners}
      role="tab"
      aria-selected={isAct}
      onClick={() => {
        if (!isDragging) onActivate();
      }}
      title={`${t.path || t.title}（按住可左右拖拽排序）`}
      style={{
        display: 'inline-flex',
        alignItems: 'center',
        gap: 6,
        height: 32,
        padding: '0 10px',
        borderRadius: '8px 8px 0 0',
        border: `1px solid ${isDragging ? 'var(--accent)' : 'var(--border)'}`,
        borderBottom: isAct ? '1px solid var(--surface)' : '1px solid var(--border)',
        marginBottom: -1,
        background: isAct ? 'var(--surface)' : 'transparent',
        color: isAct ? 'var(--ink)' : 'var(--muted)',
        fontSize: 12.5,
        fontWeight: isAct ? 600 : 500,
        boxSizing: 'border-box',
        cursor: isDragging ? 'grabbing' : 'pointer',
        whiteSpace: 'nowrap',
        flexShrink: 0,
        opacity: isDragging ? 0.55 : 1,
        transform: CSS.Translate.toString(transform),
        transition,
        touchAction: 'none',
      }}
    >
      {t.dirty && <span style={{ color: 'var(--warn)', fontSize: 10 }}>●</span>}
      <span className="mono">{t.title}</span>
      <button
        type="button"
        onPointerDown={(e) => e.stopPropagation()}
        onClick={(e) => {
          e.stopPropagation();
          onClose();
        }}
        style={{
          border: 0,
          background: 'transparent',
          color: 'inherit',
          cursor: 'pointer',
          padding: 0,
          display: 'inline-flex',
        }}
        title="关闭文档"
      >
        <X size={12} />
      </button>
    </div>
  );
};

export const TextEditorPage: React.FC = () => {
  const { navigate, toast } = useApp();
  const { isBuiltinEnabled } = usePlugins();
  const native = isTauriNative();

  const editorRef = useRef<CodeMirrorEditorHandle | null>(null);
  const webFileInputRef = useRef<HTMLInputElement | null>(null);

  const [tabs, setTabs] = useState<EditorDocTab[]>(createInitialTabs);
  const [activeId, setActiveId] = useState<string>(() => tabs[0]?.id ?? '');

  const docTabSensors = useSensors(
    useSensor(PointerSensor, { activationConstraint: { distance: 6 } }),
    useSensor(KeyboardSensor, { coordinateGetter: sortableKeyboardCoordinates }),
  );

  const handleDocTabDragEnd = (ev: DragEndEvent) => {
    const { active, over } = ev;
    if (!over || active.id === over.id) return;
    setTabs((prev) => {
      const oldIdx = prev.findIndex((t) => t.id === String(active.id));
      const newIdx = prev.findIndex((t) => t.id === String(over.id));
      if (oldIdx < 0 || newIdx < 0) return prev;
      return arrayMove(prev, oldIdx, newIdx);
    });
  };
  const [cursor, setCursor] = useState<EditorCursorInfo>({
    line: 1,
    col: 1,
    totalLines: 1,
    totalChars: 0,
    selectedChars: 0,
    selectedLines: 0,
    cursorCount: 1,
    bookmarkCount: 0,
  });

  // View toggles
  const [wordWrap, setWordWrap] = useState(true);
  const [showWhitespace, setShowWhitespace] = useState(false);
  const [fontSize, setFontSize] = useState(13);
  const [splitMode, setSplitMode] = useState<'single' | 'split' | 'diff'>('single');
  const [secondaryId, setSecondaryId] = useState<string>('');
  const [diffOnlyChanges, setDiffOnlyChanges] = useState(false);
  const [diffFocusIdx, setDiffFocusIdx] = useState(0);
  const diffRowRefs = useRef<Map<number, HTMLDivElement>>(new Map());

  // Panels
  const [showFind, setShowFind] = useState(false);
  const [showReplace, setShowReplace] = useState(false);
  const [findQuery, setFindQuery] = useState('');
  const [replaceText, setReplaceText] = useState('');
  const [findMode, setFindMode] = useState<'plain' | 'wildcard' | 'regex'>('plain');
  const [findCase, setFindCase] = useState(false);
  const [findWord, setFindWord] = useState(false);
  const [findInSel, setFindInSel] = useState(false);
  const [findSummary, setFindSummary] = useState<FindSummary>({ total: 0, currentIndex: 0, error: null });

  const [showGoto, setShowGoto] = useState(false);
  const [gotoInput, setGotoInput] = useState('');

  const [showColSeq, setShowColSeq] = useState(false);
  const [seqStart, setSeqStart] = useState(1);
  const [seqStep, setSeqStep] = useState(1);
  const [seqPad, setSeqPad] = useState(2);

  const [recentLogs, setRecentLogs] = useState<RecentLogFileEntry[]>([]);
  const [largeFileNotice, setLargeFileNotice] = useState<{ path: string; sizeMb: string } | null>(null);
  const [error, setError] = useState<string | null>(null);

  const activeTab = useMemo(
    () => tabs.find((t) => t.id === activeId) ?? tabs[0],
    [tabs, activeId],
  );

  const secondaryTab = useMemo(() => {
    const others = tabs.filter((t) => t.id !== activeTab?.id);
    if (others.length === 0) return null;
    return others.find((t) => t.id === secondaryId) ?? others[0];
  }, [tabs, activeTab?.id, secondaryId]);

  const liveDiff = useMemo(() => {
    if (splitMode !== 'diff' || !activeTab || !secondaryTab) return null;
    return computeConfigDiff(activeTab.content, secondaryTab.content, {
      ignoreBlank: false,
      ignoreComments: false,
      ignoreCase: false,
      ignoreDynamicHeaders: false,
      ignoreExtraWhitespace: false,
      ignoreSecrets: false,
      trimTrailing: false,
    });
  }, [splitMode, activeTab, secondaryTab]);

  useEffect(() => {
    setDiffFocusIdx(0);
  }, [activeTab?.id, secondaryTab?.id, splitMode]);

  const jumpDiffChange = useCallback(
    (delta: -1 | 1) => {
      const indices = liveDiff?.changeRowIndices ?? [];
      if (indices.length === 0) return;
      const nextPos = (diffFocusIdx + delta + indices.length) % indices.length;
      setDiffFocusIdx(nextPos);
      const targetRowIdx = indices[nextPos];
      requestAnimationFrame(() => {
        diffRowRefs.current.get(targetRowIdx)?.scrollIntoView({
          block: 'center',
          behavior: 'smooth',
        });
      });
    },
    [liveDiff?.changeRowIndices, diffFocusIdx],
  );

  const selectLeftDoc = useCallback(
    (nextLeftId: string) => {
      if (!activeTab) return;
      if (nextLeftId === secondaryTab?.id) {
        setSecondaryId(activeTab.id);
      }
      setActiveId(nextLeftId);
    },
    [activeTab, secondaryTab?.id],
  );

  const selectRightDoc = useCallback(
    (nextRightId: string) => {
      if (!activeTab) return;
      if (nextRightId === activeTab.id && secondaryTab) {
        setActiveId(secondaryTab.id);
        setSecondaryId(activeTab.id);
      } else {
        setSecondaryId(nextRightId);
      }
    },
    [activeTab, secondaryTab],
  );

  const renderDiffSpans = (spans: DiffSpan[] | undefined, side: 'left' | 'right', fallback?: string) => {
    if (!spans || spans.length === 0) return fallback ?? '';
    return spans.map((sp, i) =>
      sp.changed ? (
        <mark key={i} className={side === 'left' ? 'tok-del' : 'tok-add'}>
          {sp.text}
        </mark>
      ) : (
        <React.Fragment key={i}>{sp.text}</React.Fragment>
      ),
    );
  };

  // Persist reasonable-size drafts locally so accidental tab/window close never loses unsaved edits
  useEffect(() => {
    const compact = tabs
      .filter((t) => !t.remoteSftp && t.content.length <= 200_000)
      .slice(0, 8);
    if (compact.length > 0) {
      writeStorage(STORAGE_EDITOR_DRAFTS, compact);
    }
  }, [tabs]);

  useEffect(() => {
    if (!native) return;
    void nativeBridge.logListRecentLogs().then(setRecentLogs).catch(() => {});
  }, [native]);

  useEffect(() => {
    const ingest = () => {
      const h = consumeEditorHandoff();
      if (!h) return;
      const newTab: EditorDocTab = {
        id: makeTabId(),
        title: h.title || 'handoff.txt',
        path: null,
        remoteSftp: h.remoteSftp,
        content: h.text,
        savedContent: h.text,
        charset: 'utf-8',
        lineEnding: 'lf',
        language: detectLanguageFromNameOrContent(h.title || 'handoff.txt', h.text),
        dirty: !h.remoteSftp,
      };
      setTabs((prev) => [...prev, newTab]);
      setActiveId(newTab.id);
      toast(
        h.remoteSftp
          ? `已打开远端 SFTP 文件「${h.remoteSftp.hostLabel}:${h.remoteSftp.remotePath}」，按 Ctrl/⌘+S 可直接写回`
          : `已在编辑器新标签中打开「${newTab.title}」`,
      );
    };
    ingest();
    window.addEventListener('netpulse-editor-handoff', ingest);
    return () => window.removeEventListener('netpulse-editor-handoff', ingest);
  }, [toast]);

  const updateActiveTab = useCallback(
    (patch: Partial<EditorDocTab>) => {
      setTabs((prev) =>
        prev.map((t) => (t.id === activeTab?.id ? { ...t, ...patch } : t)),
      );
    },
    [activeTab?.id],
  );

  const handleDocChange = useCallback(
    (next: string) => {
      setTabs((prev) =>
        prev.map((t) =>
          t.id === activeTab?.id
            ? { ...t, content: next, dirty: next !== t.savedContent }
            : t,
        ),
      );
    },
    [activeTab?.id],
  );

  const handleSecondaryDocChange = useCallback(
    (next: string) => {
      if (!secondaryTab) return;
      const targetId = secondaryTab.id;
      setTabs((prev) =>
        prev.map((t) =>
          t.id === targetId
            ? { ...t, content: next, dirty: next !== t.savedContent }
            : t,
        ),
      );
    },
    [secondaryTab],
  );

  const toggleSplitMode = useCallback(
    (target: 'split' | 'diff') => {
      if (splitMode === target) {
        setSplitMode('single');
        return;
      }
      if (!activeTab) return;
      const existingOther = tabs.find((t) => t.id !== activeTab.id);
      if (existingOther) {
        setSecondaryId(existingOther.id);
        setSplitMode(target);
        return;
      }
      // Automatically spawn a companion editable copy tab so 1-click split / diff works immediately
      const dotIdx = activeTab.title.lastIndexOf('.');
      const copyTitle =
        dotIdx > 0
          ? `${activeTab.title.slice(0, dotIdx)}-对比副本${activeTab.title.slice(dotIdx)}`
          : `${activeTab.title}-对比副本`;
      const copyTab: EditorDocTab = {
        id: makeTabId(),
        title: copyTitle,
        path: null,
        content: activeTab.content,
        savedContent: activeTab.content,
        charset: activeTab.charset,
        lineEnding: activeTab.lineEnding,
        language: activeTab.language,
        dirty: false,
      };
      setTabs((prev) => [...prev, copyTab]);
      setSecondaryId(copyTab.id);
      setSplitMode(target);
      toast(`已创建右栏对比副本「${copyTitle}」，可直接分屏编辑或比对差异`);
    },
    [splitMode, activeTab, tabs, toast],
  );

  const applyDiffRow = useCallback(
    (row: DiffRow, direction: 'rightToLeft' | 'leftToRight') => {
      if (!activeTab || !secondaryTab) return;
      const targetTab = direction === 'rightToLeft' ? activeTab : secondaryTab;
      const targetLine = direction === 'rightToLeft' ? row.leftLine : row.rightLine;
      const sourceText = direction === 'rightToLeft' ? row.rightText : row.leftText;
      const lines = targetTab.content.split('\n');

      if (targetLine !== undefined && sourceText !== undefined) {
        // Modify existing line
        lines[targetLine - 1] = sourceText;
      } else if (targetLine !== undefined && sourceText === undefined) {
        // Remove extra line
        lines.splice(targetLine - 1, 1);
      } else if (targetLine === undefined && sourceText !== undefined) {
        // Insert missing line near corresponding line index
        const anchor = Math.max(0, Math.min(lines.length, (direction === 'rightToLeft' ? row.rightLine ?? lines.length + 1 : row.leftLine ?? lines.length + 1) - 1));
        lines.splice(anchor, 0, sourceText);
      } else {
        return;
      }

      const nextContent = lines.join('\n');
      setTabs((prev) =>
        prev.map((t) =>
          t.id === targetTab.id ? { ...t, content: nextContent, dirty: nextContent !== t.savedContent } : t,
        ),
      );
      toast(direction === 'rightToLeft' ? '已将右侧变更采纳到左侧文档' : '已将左侧内容同步到右侧文档');
    },
    [activeTab, secondaryTab, toast],
  );

  const openNativePath = useCallback(
    async (filePath: string, forcedCharset?: string) => {
      setError(null);
      setLargeFileNotice(null);
      try {
        const loaded = await nativeBridge.textReadFile(filePath, forcedCharset);
        const existing = tabs.find((t) => t.path === loaded.path);
        if (existing && !forcedCharset) {
          setActiveId(existing.id);
          toast(`已切换至已打开文件：${loaded.fileName}`);
          return;
        }
        if (existing && forcedCharset) {
          setTabs((prev) =>
            prev.map((t) =>
              t.id === existing.id
                ? {
                    ...t,
                    content: loaded.content,
                    savedContent: loaded.content,
                    charset: loaded.charset,
                    lineEnding: loaded.lineEnding,
                    dirty: false,
                  }
                : t,
            ),
          );
          toast(`已按 ${loaded.charsetLabel} 重新解码`);
          return;
        }
        const nextTab: EditorDocTab = {
          id: makeTabId(),
          title: loaded.fileName,
          path: loaded.path,
          content: loaded.content,
          savedContent: loaded.content,
          charset: loaded.charset,
          lineEnding: loaded.lineEnding,
          language: detectLanguageFromNameOrContent(loaded.fileName, loaded.content),
          dirty: false,
        };
        setTabs((prev) => [...prev, nextTab]);
        setActiveId(nextTab.id);
        toast(`已打开 ${loaded.fileName}（${loaded.charsetLabel} · ${loaded.lineEnding.toUpperCase()}）`);
      } catch (e) {
        const msg = e instanceof Error ? e.message : String(e);
        if (msg.startsWith('FILE_TOO_LARGE:')) {
          const bytes = Number(msg.split(':')[1] || 0);
          setLargeFileNotice({ path: filePath, sizeMb: (bytes / (1024 * 1024)).toFixed(1) });
        } else {
          setError(msg);
        }
      }
    },
    [tabs, toast],
  );

  const handleOpenFile = useCallback(async () => {
    if (native) {
      try {
        const picked = await nativeBridge.pickOpenFile('打开文本或配置文件');
        if (picked) await openNativePath(picked);
      } catch (e) {
        setError(e instanceof Error ? e.message : String(e));
      }
    } else {
      webFileInputRef.current?.click();
    }
  }, [native, openNativePath]);

  const handleOpenWebFileObj = (file: File) => {
    if (file.size > 16 * 1024 * 1024) {
      toast('浏览器模式单文件建议 ≤ 16 MB；更大日志请使用客户端流式大日志查看');
      return;
    }
    const reader = new FileReader();
    reader.onload = () => {
      const content = String(reader.result ?? '').replace(/\r\n/g, '\n');
      const nextTab: EditorDocTab = {
        id: makeTabId(),
        title: file.name,
        path: null,
        content,
        savedContent: content,
        charset: 'utf-8',
        lineEnding: 'lf',
        language: detectLanguageFromNameOrContent(file.name, content),
        dirty: false,
      };
      setTabs((prev) => [...prev, nextTab]);
      setActiveId(nextTab.id);
      toast(`已打开 ${file.name}`);
    };
    reader.readAsText(file);
  };

  const downloadTabWeb = (doc: EditorDocTab) => {
    const out = doc.lineEnding === 'crlf' ? doc.content.replace(/\n/g, '\r\n') : doc.content;
    const blob = new Blob([out], { type: 'text/plain;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = doc.title || 'untitled.txt';
    a.click();
    window.setTimeout(() => URL.revokeObjectURL(url), 1000);
    updateActiveTab({ savedContent: doc.content, dirty: false });
    toast(`已下载保存 ${doc.title}`);
  };

  const handleSaveAs = useCallback(async () => {
    if (!activeTab) return;
    setError(null);
    if (!native) {
      downloadTabWeb(activeTab);
      return;
    }
    try {
      const picked = await nativeBridge.pickSaveFile(activeTab.title);
      if (!picked) return;
      const saved = await nativeBridge.textWriteFile({
        path: picked,
        content: activeTab.content,
        charset: activeTab.charset,
        lineEnding: activeTab.lineEnding,
      });
      updateActiveTab({
        path: saved.path,
        title: saved.fileName,
        savedContent: activeTab.content,
        dirty: false,
      });
      toast(`已另存为 ${saved.fileName}（${saved.charsetLabel} · ${saved.lineEnding.toUpperCase()}）`);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  }, [activeTab, native, toast, updateActiveTab]); // eslint-disable-line react-hooks/exhaustive-deps

  const handleSave = useCallback(async () => {
    if (!activeTab) return;
    setError(null);
    if (!native) {
      downloadTabWeb(activeTab);
      return;
    }
    if (activeTab.remoteSftp) {
      try {
        const out =
          activeTab.lineEnding === 'crlf'
            ? activeTab.content.replace(/\n/g, '\r\n')
            : activeTab.content;
        await nativeBridge.termSftpWriteText(
          activeTab.remoteSftp.sessionId,
          activeTab.remoteSftp.remotePath,
          out,
          true,
        );
        updateActiveTab({
          savedContent: activeTab.content,
          dirty: false,
        });
        toast(
          `已写回远端 ${activeTab.remoteSftp.hostLabel}:${activeTab.remoteSftp.remotePath}（自动保留 .bak 备份）`,
        );
      } catch (e) {
        setError(
          `写回远端 SFTP 失败（请确认 SSH 会话仍在线）：${e instanceof Error ? e.message : String(e)}`,
        );
      }
      return;
    }
    if (!activeTab.path) {
      await handleSaveAs();
      return;
    }
    try {
      const saved = await nativeBridge.textWriteFile({
        path: activeTab.path,
        content: activeTab.content,
        charset: activeTab.charset,
        lineEnding: activeTab.lineEnding,
      });
      updateActiveTab({
        savedContent: activeTab.content,
        dirty: false,
      });
      toast(`已保存 ${saved.fileName}（${saved.charsetLabel} · ${saved.lineEnding.toUpperCase()}）`);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  }, [activeTab, native, handleSaveAs, toast, updateActiveTab]); // eslint-disable-line react-hooks/exhaustive-deps

  const handleNewTab = () => {
    const idx = tabs.length + 1;
    const nextTab: EditorDocTab = {
      id: makeTabId(),
      title: `untitled-${idx}.txt`,
      path: null,
      content: '',
      savedContent: '',
      charset: 'utf-8',
      lineEnding: 'lf',
      language: 'netconfig',
      dirty: false,
    };
    setTabs((prev) => [...prev, nextTab]);
    setActiveId(nextTab.id);
  };

  const handleCloseTab = (id: string) => {
    const target = tabs.find((t) => t.id === id);
    if (target?.dirty && !window.confirm(`「${target.title}」有未保存修改，确定关闭？`)) {
      return;
    }
    if (tabs.length === 1) {
      const fresh: EditorDocTab = {
        id: makeTabId(),
        title: 'untitled-1.txt',
        path: null,
        content: '',
        savedContent: '',
        charset: 'utf-8',
        lineEnding: 'lf',
        language: 'netconfig',
        dirty: false,
      };
      setTabs([fresh]);
      setActiveId(fresh.id);
      return;
    }
    const next = tabs.filter((t) => t.id !== id);
    setTabs(next);
    if (activeId === id) {
      setActiveId(next[Math.max(0, tabs.findIndex((t) => t.id === id) - 1)]?.id ?? next[0].id);
    }
  };

  const findOpts: FindOptions = useMemo(
    () => ({
      query: findQuery,
      mode: findMode,
      caseSensitive: findCase,
      wholeWord: findWord,
      inSelectionOnly: findInSel,
    }),
    [findQuery, findMode, findCase, findWord, findInSel],
  );

  // Live highlight search matches when search panel is open
  useEffect(() => {
    if (!showFind) return;
    const summary = editorRef.current?.highlightSearch(findOpts);
    if (summary) setFindSummary(summary);
  }, [showFind, findOpts, activeTab?.id]);

  const handleTransform = (kind: string) => {
    if (!editorRef.current) return;
    if (kind === 'json-pretty') {
      editorRef.current.applyTransform((txt) => {
        try {
          return JSON.stringify(JSON.parse(txt), null, 2);
        } catch {
          toast('当前内容不是合法 JSON');
          return txt;
        }
      });
      return;
    }
    if (kind === 'json-minify') {
      editorRef.current.applyTransform((txt) => {
        try {
          return JSON.stringify(JSON.parse(txt));
        } catch {
          toast('当前内容不是合法 JSON');
          return txt;
        }
      });
      return;
    }
    if (kind === 'upper') {
      editorRef.current.applyTransform((txt) => txt.toUpperCase());
      return;
    }
    if (kind === 'lower') {
      editorRef.current.applyTransform((txt) => txt.toLowerCase());
      return;
    }
    editorRef.current.applyTransform((txt) => {
      const res = runTextCleanPipeline(txt, {
        stripAnsi: kind === 'clean-device',
        stripPaging: kind === 'clean-device',
        stripControl: kind === 'clean-device',
        trimLines: kind === 'trim' || kind === 'clean-device',
        removeEmpty: kind === 'remove-empty',
        dedup: kind === 'dedup',
        sortMode: kind === 'sort-ip' ? 'ip-asc' : kind === 'sort-alpha' ? 'alpha-asc' : 'none',
        filterMode: 'none',
      });
      return res.output;
    });
    toast('已执行文本变换（可按 Ctrl+Z 撤销）');
  };

  if (!isBuiltinEnabled('com.netpulse.text-editor')) {
    return (
      <div className="stack">
        <PageHeader title="高级文本与配置编辑器" subtitle="该官方扩展当前处于停用状态" back />
        <Banner tone="warn">
          你可以在「扩展中心」中重新启用「高级文本与配置编辑器」。
        </Banner>
        <div>
          <button type="button" className="btn btn-primary" onClick={() => navigate('/extensions')}>
            前往扩展中心启用
          </button>
        </div>
      </div>
    );
  }

  return (
    <div className="stack" style={{ gap: 10 }}>
      <PageHeader
        title="文本与配置编辑器"
        subtitle="多标签原地编辑、Alt+拖拽列块选择、Ctrl+D 多光标、配置块折叠、正则查找替换、书签与 GBK/UTF-8 原子保存"
        back
        badge={
          <Pill tone="accent" sq>
            官方扩展 · v1.0.0
          </Pill>
        }
        actions={
          <div className="row-wrap" style={{ gap: 6 }}>
            <button type="button" className="btn btn-sm" onClick={() => navigate('/tools/log-workbench', { newTab: true })}>
              <FileCode2 size={13} /> 大日志与批配
            </button>
            <button type="button" className="btn btn-sm" onClick={() => navigate('/extensions')}>
              <Puzzle size={13} /> 扩展中心
            </button>
          </div>
        }
      />

      {error && <Banner tone="err">{error}</Banner>}

      {largeFileNotice && (
        <Banner tone="warn">
          <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
            <span>
              文件体积 {largeFileNotice.sizeMb} MB（超过 32 MB 原地编辑上限），建议使用流式大日志查看器恒定低内存打开：
              <span className="mono">{largeFileNotice.path}</span>
            </span>
            <button
              type="button"
              className="btn btn-sm btn-primary"
              onClick={() => navigate('/tools/log-workbench')}
            >
              转到流式大日志查看
            </button>
          </div>
        </Banner>
      )}

      <FileDropZone
        className="card card-tight"
        maxSize={32 * 1024 * 1024}
        onFiles={(files) => {
          if (files[0]) handleOpenWebFileObj(files[0]);
        }}
        onNativePaths={(paths) => {
          if (paths[0]) void openNativePath(paths[0]);
        }}
        hint="松手打开本地文本或配置文件到新编辑标签（超 32 MB 自动引导至大日志流式查看）"
      >
        <input
          ref={webFileInputRef}
          type="file"
          style={{ display: 'none' }}
          onChange={(e) => {
            const f = e.target.files?.[0];
            if (f) handleOpenWebFileObj(f);
            e.target.value = '';
          }}
        />

        {/* 1. Multi-Document Tab Bar (Horizontal Drag-to-Reorder) */}
        <DndContext
          sensors={docTabSensors}
          collisionDetection={closestCenter}
          modifiers={[restrictToHorizontalAxis]}
          onDragEnd={handleDocTabDragEnd}
        >
          <SortableContext items={tabs.map((t) => t.id)} strategy={horizontalListSortingStrategy}>
            <div
              role="tablist"
              aria-label="已打开文档标签"
              style={{
                display: 'flex',
                alignItems: 'flex-end',
                gap: 5,
                padding: '6px 10px 0',
                background: 'var(--surface-2)',
                borderBottom: '1px solid var(--border)',
                overflowX: 'auto',
              }}
            >
              {tabs.map((t) => (
                <SortableEditorDocTab
                  key={t.id}
                  tab={t}
                  isAct={t.id === activeTab?.id}
                  onActivate={() => setActiveId(t.id)}
                  onClose={() => handleCloseTab(t.id)}
                />
              ))}
              <button
                type="button"
                className="wb-tab-plus"
                style={{ width: 26, height: 26, marginBottom: 3, marginLeft: 1, borderRadius: 7 }}
                onClick={handleNewTab}
                title="新建空白文档"
                aria-label="新建空白文档"
              >
                <Plus size={14} />
              </button>
            </div>
          </SortableContext>
        </DndContext>

        {/* 2. Compact Single-Row IDE Action Toolbar */}
        <div className="ide-toolbar" role="toolbar" aria-label="编辑器工具栏">
          <div className="ide-tool-group">
            <button type="button" className="ide-tool-btn" onClick={() => void handleOpenFile()} title="打开文件 (Ctrl+O)">
              <FolderOpen size={13} /> 打开
            </button>
            <button
              type="button"
              className={`ide-tool-btn${activeTab?.dirty ? ' primary' : ''}`}
              onClick={() => void handleSave()}
              title="保存文件 (Ctrl+S)"
            >
              <Save size={13} /> 保存
            </button>
            <button type="button" className="ide-tool-btn" onClick={() => void handleSaveAs()} title="另存为 (Ctrl+Shift+S)">
              另存
            </button>
          </div>

          <span className="ide-tool-sep" aria-hidden="true" />

          <div className="ide-tool-group">
            <button type="button" className="ide-tool-btn icon-only" onClick={() => editorRef.current?.undo()} title="撤销 (Ctrl+Z)" aria-label="撤销">
              <Undo2 size={13} />
            </button>
            <button type="button" className="ide-tool-btn icon-only" onClick={() => editorRef.current?.redo()} title="重做 (Ctrl+Y)" aria-label="重做">
              <Redo2 size={13} />
            </button>
            <button
              type="button"
              className={`ide-tool-btn${showFind ? ' active' : ''}`}
              onClick={() => {
                setShowFind((v) => !v);
                setShowReplace(false);
              }}
              title="查找与替换 (Ctrl+F / Ctrl+H)"
            >
              <Search size={13} /> 查找
            </button>
            <button
              type="button"
              className={`ide-tool-btn icon-only${showGoto ? ' active' : ''}`}
              onClick={() => setShowGoto((v) => !v)}
              title="跳转到行 (Ctrl+G)"
              aria-label="跳行"
            >
              <Hash size={13} />
            </button>
            <button
              type="button"
              className="ide-tool-btn icon-only"
              onClick={() => editorRef.current?.toggleBookmark()}
              title="切换当前行书签 (Ctrl+F2)"
              aria-label="书签"
            >
              <Bookmark size={13} />
            </button>
            <button
              type="button"
              className="ide-tool-btn mono"
              onClick={() => editorRef.current?.nextBookmark()}
              title="下一处书签 (F2)"
            >
              F2
            </button>
            <button type="button" className="ide-tool-btn icon-only" onClick={() => editorRef.current?.foldAll()} title="全部折叠代码块/配置块" aria-label="全部折叠">
              <FoldVertical size={13} />
            </button>
            <button type="button" className="ide-tool-btn icon-only" onClick={() => editorRef.current?.unfoldAll()} title="全部展开" aria-label="全部展开">
              <UnfoldVertical size={13} />
            </button>
            <button
              type="button"
              className={`ide-tool-btn icon-only${showColSeq ? ' active' : ''}`}
              onClick={() => setShowColSeq((v) => !v)}
              title="在多光标或 Alt+拖拽列选区批量插入递增序号"
              aria-label="列插序号"
            >
              <ListOrdered size={13} />
            </button>
          </div>

          <span className="ide-tool-sep" aria-hidden="true" />

          <div className="ide-tool-group">
            <button
              type="button"
              className={`ide-tool-btn${splitMode === 'split' ? ' active' : ''}`}
              onClick={() => toggleSplitMode('split')}
              title="双栏分屏对照编辑两个标签文档"
            >
              <Columns2 size={13} /> 分屏
            </button>
            <button
              type="button"
              className={`ide-tool-btn${splitMode === 'diff' ? ' active' : ''}`}
              onClick={() => toggleSplitMode('diff')}
              title="在编辑器内即时对比两个标签差异并逐行合并"
            >
              <GitCompareArrows size={13} /> 实时对比
            </button>
            <select
              className="select select-sm ide-tool-select"
              defaultValue=""
              onChange={(e) => {
                if (e.target.value) {
                  handleTransform(e.target.value);
                  e.target.value = '';
                }
              }}
              title="对选中文本或全文执行变换（支持 Ctrl+Z 撤销）"
            >
              <option value="" disabled>变换…</option>
              <option value="clean-device">清洗设备回显（去 ANSI/More）</option>
              <option value="trim">裁剪首尾空白</option>
              <option value="remove-empty">去除空行</option>
              <option value="dedup">去除重复行</option>
              <option value="sort-ip">按 IP 数值升序</option>
              <option value="sort-alpha">按字母升序</option>
              <option value="json-pretty">JSON 美化缩进</option>
              <option value="json-minify">JSON 压缩单行</option>
              <option value="upper">转为大写</option>
              <option value="lower">转为小写</option>
            </select>
            {native && recentLogs.length > 0 && (
              <select
                className="select select-sm ide-tool-select"
                defaultValue=""
                onChange={(e) => {
                  if (e.target.value) {
                    void openNativePath(e.target.value);
                    e.target.value = '';
                  }
                }}
              >
                <option value="" disabled>日志…</option>
                {recentLogs.map((l) => (
                  <option key={l.path} value={l.path}>
                    {l.fileName}
                  </option>
                ))}
              </select>
            )}
          </div>

          <div className="ide-tool-group ide-tool-right">
            <button
              type="button"
              className="ide-tool-btn icon-only"
              title="复制全文"
              aria-label="复制全文"
              onClick={() => {
                if (!activeTab) return;
                void navigator.clipboard.writeText(activeTab.content);
                toast('已复制全文');
              }}
            >
              <Copy size={13} />
            </button>
            <button
              type="button"
              className="ide-tool-btn"
              title="发送至配置安全体检"
              onClick={() => {
                if (!activeTab) return;
                writeLintHandoff(activeTab.content, activeTab.title);
                navigate('/tools/config-lint', { newTab: true });
              }}
            >
              <ShieldCheck size={13} /> 体检
            </button>
            <button
              type="button"
              className="ide-tool-btn"
              title="发送至配置对比 Diff"
              onClick={() => {
                if (!activeTab) return;
                writeDiffHandoff('before', activeTab.content, activeTab.title);
                navigate('/tools/config-diff', { newTab: true });
              }}
            >
              <GitCompareArrows size={13} /> 对比
            </button>
            <button
              type="button"
              className="ide-tool-btn primary"
              title="发送至运维终端慢速逐行下发"
              onClick={() => {
                if (!activeTab) return;
                writeTerminalScriptHandoff(activeTab.content, activeTab.title);
                navigate('/tools/terminal', { newTab: true });
              }}
            >
              <Terminal size={13} /> 终端慢发
            </button>
          </div>
        </div>

        {/* 3. Find & Replace Strip */}
        {showFind && (
          <div
            className="stack"
            style={{
              gap: 8,
              padding: '10px 12px',
              background: 'var(--surface-2)',
              borderBottom: '1px solid var(--border)',
            }}
          >
            <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
              <input
                className="input input-sm mono"
                style={{ width: 240 }}
                value={findQuery}
                onChange={(e) => setFindQuery(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === 'Enter') {
                    const s = editorRef.current?.findStep(findOpts, e.shiftKey ? -1 : 1);
                    if (s) setFindSummary(s);
                  }
                }}
                placeholder="查找内容（Enter 下一个，Shift+Enter 上一个）"
                autoFocus
              />
              <select
                className="select select-sm"
                value={findMode}
                onChange={(e) => setFindMode(e.target.value as 'plain' | 'wildcard' | 'regex')}
              >
                <option value="plain">普通匹配</option>
                <option value="wildcard">通配符 (*?)</option>
                <option value="regex">正则 (支持 $1)</option>
              </select>
              <label className="row" style={{ gap: 4, fontSize: 12, cursor: 'pointer' }}>
                <input type="checkbox" checked={findCase} onChange={(e) => setFindCase(e.target.checked)} /> 区分大小写
              </label>
              <label className="row" style={{ gap: 4, fontSize: 12, cursor: 'pointer' }}>
                <input type="checkbox" checked={findWord} onChange={(e) => setFindWord(e.target.checked)} /> 全词
              </label>
              <label className="row" style={{ gap: 4, fontSize: 12, cursor: 'pointer' }}>
                <input type="checkbox" checked={findInSel} onChange={(e) => setFindInSel(e.target.checked)} /> 仅选区
              </label>
              <span className="mono" style={{ fontSize: 12, color: findSummary.error ? 'var(--err)' : 'var(--muted)' }}>
                {findSummary.error ? findSummary.error : `${findSummary.currentIndex} / ${findSummary.total}`}
              </span>
              <button
                type="button"
                className="btn btn-sm"
                onClick={() => {
                  const s = editorRef.current?.findStep(findOpts, -1);
                  if (s) setFindSummary(s);
                }}
              >
                <ChevronUp size={13} />
              </button>
              <button
                type="button"
                className="btn btn-sm"
                onClick={() => {
                  const s = editorRef.current?.findStep(findOpts, 1);
                  if (s) setFindSummary(s);
                }}
              >
                <ChevronDown size={13} />
              </button>
              <button
                type="button"
                className={`btn btn-sm${showReplace ? ' btn-primary' : ''}`}
                onClick={() => setShowReplace((v) => !v)}
              >
                <Replace size={13} /> 替换
              </button>
              <button
                type="button"
                className="btn btn-sm"
                onClick={() => {
                  const res = editorRef.current?.bookmarkMatches(findOpts);
                  if (res?.error) toast(res.error);
                  else toast(`已将 ${res?.count ?? 0} 个匹配行标记为书签`);
                }}
              >
                <Bookmark size={13} /> 标为书签
              </button>
              <button type="button" className="btn btn-sm" onClick={() => setShowFind(false)}>
                <X size={13} />
              </button>
            </div>

            {showReplace && (
              <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
                <input
                  className="input input-sm mono"
                  style={{ width: 240 }}
                  value={replaceText}
                  onChange={(e) => setReplaceText(e.target.value)}
                  placeholder="替换为（正则模式支持 $1、$2 捕获组）"
                />
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => {
                    const s = editorRef.current?.replaceCurrent(findOpts, replaceText);
                    if (s) setFindSummary(s);
                  }}
                >
                  替换当前
                </button>
                <button
                  type="button"
                  className="btn btn-sm btn-primary"
                  onClick={() => {
                    const res = editorRef.current?.replaceAll(findOpts, replaceText);
                    if (res?.error) toast(res.error);
                    else {
                      toast(`已替换 ${res?.count ?? 0} 处（可按 Ctrl+Z 一键撤销）`);
                      setFindSummary({ total: 0, currentIndex: 0, error: null });
                    }
                  }}
                >
                  全部替换
                </button>
              </div>
            )}
          </div>
        )}

        {/* 4. Go to Line Strip */}
        {showGoto && (
          <div
            className="row-wrap"
            style={{
              gap: 8,
              padding: '8px 12px',
              background: 'var(--surface-2)',
              borderBottom: '1px solid var(--border)',
              alignItems: 'center',
            }}
          >
            <span style={{ fontSize: 12, color: 'var(--ink-2)' }}>跳转到行[:列]（1 – {cursor.totalLines}）：</span>
            <input
              className="input input-sm mono"
              style={{ width: 130 }}
              value={gotoInput}
              onChange={(e) => setGotoInput(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter') {
                  const [ln, col] = gotoInput.split(':').map((n) => Number(n.trim()));
                  if (Number.isFinite(ln) && ln >= 1) {
                    editorRef.current?.goToLine(ln, Number.isFinite(col) ? col : 1);
                    setShowGoto(false);
                  }
                }
              }}
              placeholder="如 120 或 120:8"
              autoFocus
            />
            <button
              type="button"
              className="btn btn-sm btn-primary"
              onClick={() => {
                const [ln, col] = gotoInput.split(':').map((n) => Number(n.trim()));
                if (Number.isFinite(ln) && ln >= 1) {
                  editorRef.current?.goToLine(ln, Number.isFinite(col) ? col : 1);
                  setShowGoto(false);
                }
              }}
            >
              跳转
            </button>
            <button type="button" className="btn btn-sm" onClick={() => setShowGoto(false)}>
              取消
            </button>
          </div>
        )}

        {/* Remote SFTP file editing banner */}
        {activeTab?.remoteSftp && (
          <div
            className="row-wrap"
            style={{
              justifyContent: 'space-between',
              alignItems: 'center',
              gap: 8,
              padding: '6px 12px',
              background: 'var(--accent-soft)',
              borderBottom: '1px solid var(--accent-border)',
              fontSize: 12,
            }}
          >
            <div className="row" style={{ gap: 6, minWidth: 0 }}>
              <Pill tone="accent" sq>SFTP 远端编辑</Pill>
              <span className="mono" style={{ fontWeight: 600, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                {activeTab.remoteSftp.hostLabel}:{activeTab.remoteSftp.remotePath}
              </span>
            </div>
            <div className="row" style={{ gap: 6 }}>
              <span style={{ color: 'var(--muted)', fontSize: 11.5 }}>按 Ctrl/⌘+S 直接写回服务器（自动保留 .bak）</span>
              <button type="button" className="btn btn-sm btn-primary" onClick={() => void handleSave()}>
                <Save size={12} /> 写回远端
              </button>
            </div>
          </div>
        )}

        {/* 5. Column / Multi-Cursor Sequence Insert Strip */}
        {showColSeq && (
          <div
            className="row-wrap"
            style={{
              gap: 8,
              padding: '8px 12px',
              background: 'var(--surface-2)',
              borderBottom: '1px solid var(--border)',
              alignItems: 'center',
            }}
          >
            <span style={{ fontSize: 12, color: 'var(--ink-2)' }}>
              <Columns size={13} style={{ verticalAlign: -2, marginRight: 4 }} />
              先按住 <b>Alt + 鼠标拖拽</b>（或 <b>Ctrl+D</b>）放置多个光标（当前 {cursor.cursorCount} 个），再插入递增序号：
            </span>
            <label className="row" style={{ gap: 4, fontSize: 12 }}>
              起始 <input className="input input-sm mono" type="number" style={{ width: 64 }} value={seqStart} onChange={(e) => setSeqStart(Number(e.target.value))} />
            </label>
            <label className="row" style={{ gap: 4, fontSize: 12 }}>
              步长 <input className="input input-sm mono" type="number" style={{ width: 58 }} value={seqStep} onChange={(e) => setSeqStep(Number(e.target.value))} />
            </label>
            <label className="row" style={{ gap: 4, fontSize: 12 }}>
              补零宽 <input className="input input-sm mono" type="number" style={{ width: 54 }} value={seqPad} onChange={(e) => setSeqPad(Number(e.target.value))} />
            </label>
            <button
              type="button"
              className="btn btn-sm btn-primary"
              onClick={() => {
                editorRef.current?.insertSequenceAtCursors(seqStart, seqStep, seqPad);
                toast(`已在 ${cursor.cursorCount} 个光标处插入递增序号`);
              }}
            >
              插入序号
            </button>
            <button type="button" className="btn btn-sm" onClick={() => setShowColSeq(false)}>
              收起
            </button>
          </div>
        )}

        {/* 6. Main CodeMirror 6 Editor Surface (Single / Dual Split / Inline Live Diff) */}
        {splitMode === 'diff' && activeTab && secondaryTab && liveDiff ? (
          <div style={{ display: 'flex', flexDirection: 'column', minHeight: 460, height: 'calc(100vh - 196px)' }}>
            {/* Symmetric Left/Right Document Picker & Diff Controls */}
            <div className="diff-picker-bar">
              <div className="diff-picker-card diff-picker-left">
                <span className="diff-side-tag left">左 · 基准</span>
                <select
                  className="select select-sm mono diff-doc-select"
                  value={activeTab.id}
                  onChange={(e) => selectLeftDoc(e.target.value)}
                  aria-label="选择左侧基准文档"
                >
                  {tabs.map((t) => (
                    <option key={t.id} value={t.id}>
                      {t.title}{t.dirty ? ' *' : ''}
                    </option>
                  ))}
                </select>
              </div>

              <div className="diff-picker-center">
                <button
                  type="button"
                  className="btn btn-sm"
                  title="互换左右对比文档"
                  onClick={() => {
                    setActiveId(secondaryTab.id);
                    setSecondaryId(activeTab.id);
                  }}
                >
                  <ArrowLeftRight size={13} /> 交换左右
                </button>
                <Pill tone="ok" mono sq>+{liveDiff.added}</Pill>
                <Pill tone="err" mono sq>-{liveDiff.removed}</Pill>
                <Pill tone="warn" mono sq>~{liveDiff.modified}</Pill>
                <button
                  type="button"
                  className={`btn btn-sm${diffOnlyChanges ? ' btn-primary' : ''}`}
                  onClick={() => setDiffOnlyChanges((v) => !v)}
                  title="仅展示有差异的行，隐藏完全一致的上下文"
                >
                  仅看差异
                </button>
                {liveDiff.changeRowIndices.length > 0 && (
                  <div className="row" style={{ gap: 3, alignItems: 'center' }}>
                    <button
                      type="button"
                      className="btn btn-sm"
                      style={{ padding: '0 6px' }}
                      onClick={() => jumpDiffChange(-1)}
                      title="上一处差异"
                      aria-label="上一处差异"
                    >
                      <ChevronUp size={13} />
                    </button>
                    <span className="mono" style={{ fontSize: 11.5, color: 'var(--ink-2)', minWidth: 34, textAlign: 'center' }}>
                      {Math.min(diffFocusIdx + 1, liveDiff.changeRowIndices.length)}/{liveDiff.changeRowIndices.length}
                    </span>
                    <button
                      type="button"
                      className="btn btn-sm"
                      style={{ padding: '0 6px' }}
                      onClick={() => jumpDiffChange(1)}
                      title="下一处差异"
                      aria-label="下一处差异"
                    >
                      <ChevronDown size={13} />
                    </button>
                  </div>
                )}
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => setSplitMode('split')}
                >
                  <Columns2 size={13} /> 切到分屏编辑
                </button>
                <button type="button" className="btn btn-sm" onClick={() => setSplitMode('single')}>
                  退出对比
                </button>
              </div>

              <div className="diff-picker-card diff-picker-right">
                <span className="diff-side-tag right">右 · 对比</span>
                <select
                  className="select select-sm mono diff-doc-select"
                  value={secondaryTab.id}
                  onChange={(e) => selectRightDoc(e.target.value)}
                  aria-label="选择右侧对比文档"
                >
                  {tabs.map((t) => (
                    <option key={t.id} value={t.id}>
                      {t.title}{t.dirty ? ' *' : ''}
                    </option>
                  ))}
                </select>
              </div>
            </div>

            <div className="mono" style={{ flex: 1, overflow: 'auto', fontSize: 12.2, lineHeight: 1.55 }}>
              {liveDiff.rows.every((r) => r.kind === 'equal') ? (
                <div className="empty-state">两份文档内容完全一致，可直接切回分屏编辑修改右侧副本查看实时差异。</div>
              ) : (
                liveDiff.rows.map((r, idx) => {
                  const changed = r.kind !== 'equal';
                  if (diffOnlyChanges && !changed) return null;
                  const isFocused =
                    changed && liveDiff.changeRowIndices[diffFocusIdx] === idx;
                  const leftCls =
                    r.kind === 'modified'
                      ? 'diff-row-mod-l'
                      : r.kind === 'removed'
                        ? 'diff-row-only-l'
                        : r.kind === 'added'
                          ? 'diff-row-empty'
                          : '';
                  const rightCls =
                    r.kind === 'modified'
                      ? 'diff-row-mod-r'
                      : r.kind === 'added'
                        ? 'diff-row-only-r'
                        : r.kind === 'removed'
                          ? 'diff-row-empty'
                          : '';
                  const leftMark = r.kind === 'modified' ? '~' : r.kind === 'removed' ? '-' : '';
                  const rightMark = r.kind === 'modified' ? '~' : r.kind === 'added' ? '+' : '';
                  return (
                    <div
                      key={idx}
                      ref={(el) => {
                        if (changed) {
                          if (el) diffRowRefs.current.set(idx, el);
                          else diffRowRefs.current.delete(idx);
                        }
                      }}
                      className={`editor-diff-row${isFocused ? ' diff-active-ring' : ''}`}
                    >
                      <span className={`editor-diff-ln${changed ? ` kind-${r.kind}` : ''}`}>
                        <span className="diff-gutter-mark">{leftMark}</span>
                        <span>{r.leftLine ?? ''}</span>
                      </span>
                      <span className={`editor-diff-cell ${leftCls}`}>
                        {renderDiffSpans(r.leftSpans, 'left', r.leftText)}
                      </span>
                      <span className="editor-diff-mid">
                        {changed && (
                          <>
                            <button
                              type="button"
                              className="btn btn-sm"
                              style={{ height: 22, padding: '0 5px', fontSize: 11 }}
                              title="采纳右侧此行到左侧"
                              onClick={() => applyDiffRow(r, 'rightToLeft')}
                            >
                              ←
                            </button>
                            <button
                              type="button"
                              className="btn btn-sm"
                              style={{ height: 22, padding: '0 5px', fontSize: 11 }}
                              title="同步左侧此行到右侧"
                              onClick={() => applyDiffRow(r, 'leftToRight')}
                            >
                              →
                            </button>
                          </>
                        )}
                      </span>
                      <span className={`editor-diff-ln${changed ? ` kind-${r.kind}` : ''}`}>
                        <span className="diff-gutter-mark">{rightMark}</span>
                        <span>{r.rightLine ?? ''}</span>
                      </span>
                      <span className={`editor-diff-cell ${rightCls}`}>
                        {renderDiffSpans(r.rightSpans, 'right', r.rightText)}
                      </span>
                    </div>
                  );
                })
              )}
            </div>
          </div>
        ) : splitMode === 'split' && activeTab && secondaryTab ? (
          <div
            style={{
              display: 'grid',
              gridTemplateColumns: 'repeat(auto-fit, minmax(min(100%, 360px), 1fr))',
              minHeight: 460,
              height: 'calc(100vh - 196px)',
            }}
          >
            <div style={{ minWidth: 0, height: '100%', borderRight: '1px solid var(--border)', display: 'flex', flexDirection: 'column' }}>
              <div
                className="row"
                style={{
                  justifyContent: 'space-between',
                  alignItems: 'center',
                  flexWrap: 'nowrap',
                  gap: 6,
                  height: 38,
                  minHeight: 38,
                  padding: '0 10px',
                  background: 'var(--surface-2)',
                  borderBottom: '1px solid var(--border)',
                  fontSize: 12,
                }}
              >
                <div className="row" style={{ gap: 6, minWidth: 0, flex: 1 }}>
                  <span className="diff-side-tag left" style={{ flexShrink: 0 }}>左 · 主编辑</span>
                  <select
                    className="select select-sm mono diff-doc-select"
                    style={{ minWidth: 0, flex: '0 1 220px' }}
                    value={activeTab.id}
                    onChange={(e) => selectLeftDoc(e.target.value)}
                    aria-label="选择左栏编辑文档"
                  >
                    {tabs.map((t) => (
                      <option key={t.id} value={t.id}>
                        {t.title}{t.dirty ? ' *' : ''}
                      </option>
                    ))}
                  </select>
                </div>
                <button
                  type="button"
                  className="btn btn-sm"
                  style={{ flexShrink: 0 }}
                  title="互换左右分屏文档"
                  onClick={() => {
                    setActiveId(secondaryTab.id);
                    setSecondaryId(activeTab.id);
                  }}
                >
                  <ArrowLeftRight size={12} /> 交换
                </button>
              </div>
              <div style={{ flex: 1, minHeight: 0 }}>
                <CodeMirrorEditor
                  ref={editorRef}
                  docId={activeTab.id}
                  value={activeTab.content}
                  language={activeTab.language}
                  wordWrap={wordWrap}
                  showWhitespace={showWhitespace}
                  fontSize={fontSize}
                  onChange={handleDocChange}
                  onCursorChange={setCursor}
                  onShortcut={(act) => {
                    if (act === 'save') void handleSave();
                    else if (act === 'saveAs') void handleSaveAs();
                    else if (act === 'open') void handleOpenFile();
                    else if (act === 'find') {
                      setShowFind(true);
                      setShowReplace(false);
                    } else if (act === 'replace') {
                      setShowFind(true);
                      setShowReplace(true);
                    } else if (act === 'goto') setShowGoto(true);
                  }}
                />
              </div>
            </div>

            <div style={{ minWidth: 0, height: '100%', display: 'flex', flexDirection: 'column' }}>
              <div
                className="row"
                style={{
                  justifyContent: 'space-between',
                  alignItems: 'center',
                  flexWrap: 'nowrap',
                  gap: 6,
                  height: 38,
                  minHeight: 38,
                  padding: '0 10px',
                  background: 'var(--surface-2)',
                  borderBottom: '1px solid var(--border)',
                  fontSize: 12,
                }}
              >
                <div className="row" style={{ gap: 6, minWidth: 0, flex: 1 }}>
                  <span className="diff-side-tag right" style={{ flexShrink: 0 }}>右 · 对照</span>
                  <select
                    className="select select-sm mono diff-doc-select"
                    style={{ minWidth: 0, flex: '0 1 220px' }}
                    value={secondaryTab.id}
                    onChange={(e) => selectRightDoc(e.target.value)}
                    aria-label="选择右栏编辑文档"
                  >
                    {tabs.map((t) => (
                      <option key={t.id} value={t.id}>
                        {t.title}{t.dirty ? ' *' : ''}
                      </option>
                    ))}
                  </select>
                </div>
                <div className="row" style={{ gap: 4, flexShrink: 0 }}>
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => setSplitMode('diff')}
                  >
                    <GitCompareArrows size={12} /> 对比差异
                  </button>
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => setSplitMode('single')}
                    title="关闭分屏"
                  >
                    <X size={12} />
                  </button>
                </div>
              </div>
              <div style={{ flex: 1, minHeight: 0 }}>
                <CodeMirrorEditor
                  docId={`split_${secondaryTab.id}`}
                  value={secondaryTab.content}
                  language={secondaryTab.language}
                  wordWrap={wordWrap}
                  showWhitespace={showWhitespace}
                  fontSize={fontSize}
                  onChange={handleSecondaryDocChange}
                />
              </div>
            </div>
          </div>
        ) : (
          <div style={{ height: 'calc(100vh - 196px)', minHeight: 460 }}>
            {activeTab && (
              <CodeMirrorEditor
                ref={editorRef}
                docId={activeTab.id}
                value={activeTab.content}
                language={activeTab.language}
                wordWrap={wordWrap}
                showWhitespace={showWhitespace}
                fontSize={fontSize}
                onChange={handleDocChange}
                onCursorChange={setCursor}
                onShortcut={(act) => {
                  if (act === 'save') void handleSave();
                  else if (act === 'saveAs') void handleSaveAs();
                  else if (act === 'open') void handleOpenFile();
                  else if (act === 'find') {
                    setShowFind(true);
                    setShowReplace(false);
                  } else if (act === 'replace') {
                    setShowFind(true);
                    setShowReplace(true);
                  } else if (act === 'goto') setShowGoto(true);
                }}
              />
            )}
          </div>
        )}

        {/* 7. Bottom IDE-Style Status Bar */}
        <div
          className="row-wrap"
          style={{
            justifyContent: 'space-between',
            alignItems: 'center',
            gap: 8,
            padding: '6px 12px',
            background: 'var(--surface-2)',
            borderTop: '1px solid var(--border)',
            fontSize: 11.5,
            color: 'var(--muted)',
          }}
        >
          <div className="row-wrap" style={{ gap: 10 }}>
            <span className="mono" style={{ color: 'var(--ink-2)' }}>
              行 {cursor.line}, 列 {cursor.col}
            </span>
            <span className="mono">共 {cursor.totalLines} 行 · {cursor.totalChars} 字符</span>
            {cursor.selectedChars > 0 && (
              <span className="mono" style={{ color: 'var(--accent)' }}>
                已选 {cursor.selectedLines} 行 / {cursor.selectedChars} 字符
              </span>
            )}
            {cursor.cursorCount > 1 && (
              <span className="mono" style={{ color: 'var(--ok)', fontWeight: 600 }}>
                {cursor.cursorCount} 个多光标
              </span>
            )}
            {cursor.bookmarkCount > 0 && (
              <span className="mono" style={{ color: 'var(--warn)' }}>
                ★ {cursor.bookmarkCount} 书签
              </span>
            )}
            <span>提示：Alt+拖拽列块选择 · Ctrl+D 多选同类词</span>
          </div>

          {activeTab && (
            <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
              <select
                className="select select-sm"
                style={{ height: 24, fontSize: 11.5, padding: '0 6px' }}
                value={activeTab.language}
                onChange={(e) => updateActiveTab({ language: e.target.value as EditorLanguageId })}
                title="语法高亮模式"
              >
                <option value="netconfig">网络配置</option>
                <option value="json">JSON</option>
                <option value="yaml">YAML</option>
                <option value="ini">INI</option>
                <option value="shell">Shell</option>
                <option value="plain">纯文本</option>
              </select>
              <select
                className="select select-sm"
                style={{ height: 24, fontSize: 11.5, padding: '0 6px' }}
                value={activeTab.charset}
                onChange={(e) => {
                  const nextCs = e.target.value;
                  if (native && activeTab.path && !activeTab.dirty) {
                    void openNativePath(activeTab.path, nextCs);
                  } else {
                    updateActiveTab({ charset: nextCs, dirty: true });
                    toast(`保存编码已切换为 ${nextCs.toUpperCase()}（Ctrl+S 生效）`);
                  }
                }}
                title="文件编码（未修改时切换即按新编码重读，修改后切换在保存时转码写出）"
              >
                <option value="utf-8">UTF-8</option>
                <option value="utf-8-bom">UTF-8 BOM</option>
                <option value="gb18030">GBK / GB18030</option>
                <option value="utf-16le">UTF-16 LE</option>
                <option value="iso-8859-1">Latin-1</option>
              </select>
              <button
                type="button"
                className="btn btn-sm"
                style={{ height: 24, fontSize: 11, padding: '0 8px' }}
                onClick={() => {
                  const nextEol = activeTab.lineEnding === 'lf' ? 'crlf' : 'lf';
                  updateActiveTab({ lineEnding: nextEol, dirty: true });
                  toast(`换行符已切换为 ${nextEol.toUpperCase()}`);
                }}
                title="切换换行符 LF / CRLF"
              >
                {activeTab.lineEnding.toUpperCase()}
              </button>
              <button
                type="button"
                className={`btn btn-sm${wordWrap ? ' btn-primary' : ''}`}
                style={{ height: 24, fontSize: 11, padding: '0 8px' }}
                onClick={() => setWordWrap((v) => !v)}
                title="自动换行开关"
              >
                <WrapText size={11} /> 换行
              </button>
              <button
                type="button"
                className={`btn btn-sm${showWhitespace ? ' btn-primary' : ''}`}
                style={{ height: 24, fontSize: 11, padding: '0 8px' }}
                onClick={() => setShowWhitespace((v) => !v)}
                title="显示空格与制表符"
              >
                空白符
              </button>
              <select
                className="select select-sm"
                style={{ height: 24, fontSize: 11.5, padding: '0 6px' }}
                value={fontSize}
                onChange={(e) => setFontSize(Number(e.target.value))}
                title="字号"
              >
                {[12, 13, 14, 15, 16].map((sz) => (
                  <option key={sz} value={sz}>
                    {sz}px
                  </option>
                ))}
              </select>
            </div>
          )}
        </div>
      </FileDropZone>
    </div>
  );
};

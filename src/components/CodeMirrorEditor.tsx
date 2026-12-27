import React, { useEffect, useImperativeHandle, useRef } from 'react';
import {
  Compartment,
  EditorSelection,
  EditorState,
  RangeSet,
  RangeSetBuilder,
  StateEffect,
  StateField,
  type Extension,
} from '@codemirror/state';
import {
  Decoration,
  EditorView,
  GutterMarker,
  crosshairCursor,
  drawSelection,
  gutter,
  highlightActiveLine,
  highlightActiveLineGutter,
  highlightSpecialChars,
  highlightTrailingWhitespace,
  highlightWhitespace,
  keymap,
  lineNumbers,
  rectangularSelection,
  type DecorationSet,
} from '@codemirror/view';
import {
  defaultKeymap,
  history,
  historyKeymap,
  indentWithTab,
  redo,
  undo,
} from '@codemirror/commands';
import {
  HighlightStyle,
  StreamLanguage,
  bracketMatching,
  foldAll,
  foldGutter,
  foldService,
  indentOnInput,
  syntaxHighlighting,
  unfoldAll,
} from '@codemirror/language';
import { selectNextOccurrence } from '@codemirror/search';
import { tags as t } from '@lezer/highlight';

export type EditorLanguageId = 'netconfig' | 'json' | 'yaml' | 'ini' | 'shell' | 'plain';

export interface EditorCursorInfo {
  line: number;
  col: number;
  totalLines: number;
  totalChars: number;
  selectedChars: number;
  selectedLines: number;
  cursorCount: number;
  bookmarkCount: number;
}

export interface FindOptions {
  query: string;
  mode: 'plain' | 'wildcard' | 'regex';
  caseSensitive: boolean;
  wholeWord: boolean;
  inSelectionOnly: boolean;
}

export interface FindSummary {
  total: number;
  currentIndex: number; // 1-based, 0 if none
  error: string | null;
}

export interface CodeMirrorEditorHandle {
  focus: () => void;
  undo: () => void;
  redo: () => void;
  foldAll: () => void;
  unfoldAll: () => void;
  goToLine: (line: number, col?: number) => void;
  toggleBookmark: (lineNo?: number) => void;
  nextBookmark: () => void;
  prevBookmark: () => void;
  clearBookmarks: () => void;
  getBookmarkedLines: () => Array<{ lineNo: number; text: string }>;
  applyTransform: (fn: (text: string, isSelection: boolean) => string) => void;
  insertSequenceAtCursors: (start: number, step: number, padWidth: number) => void;
  highlightSearch: (opts: FindOptions) => FindSummary;
  findStep: (opts: FindOptions, direction: 1 | -1) => FindSummary;
  replaceCurrent: (opts: FindOptions, replacement: string) => FindSummary;
  replaceAll: (opts: FindOptions, replacement: string) => { count: number; error: string | null };
  bookmarkMatches: (opts: FindOptions) => { count: number; error: string | null };
}

// ==================== Bookmark Gutter State ====================

const toggleBookmarkEffect = StateEffect.define<number>();
const setBookmarksEffect = StateEffect.define<number[]>();
const clearBookmarksEffect = StateEffect.define<null>();

class BookmarkMarker extends GutterMarker {
  toDOM() {
    const el = document.createElement('span');
    el.className = 'cm-np-bookmark-star';
    el.textContent = '★';
    el.title = '书签行（点击取消）';
    return el;
  }
}

const bookmarkMarker = new BookmarkMarker();

const bookmarkField = StateField.define<RangeSet<GutterMarker>>({
  create() {
    return RangeSet.empty;
  },
  update(set, tr) {
    let next = set.map(tr.changes);
    for (const eff of tr.effects) {
      if (eff.is(clearBookmarksEffect)) {
        next = RangeSet.empty;
      } else if (eff.is(toggleBookmarkEffect)) {
        const pos = eff.value;
        let exists = false;
        next.between(pos, pos, () => {
          exists = true;
        });
        if (exists) {
          next = next.update({ filter: (from) => from !== pos });
        } else {
          next = next.update({ add: [bookmarkMarker.range(pos)] });
        }
      } else if (eff.is(setBookmarksEffect)) {
        const uniq = Array.from(new Set(eff.value)).sort((a, b) => a - b);
        const builder = new RangeSetBuilder<GutterMarker>();
        for (const pos of uniq) {
          builder.add(pos, pos, bookmarkMarker);
        }
        next = builder.finish();
      }
    }
    return next;
  },
});

const bookmarkGutterExt = gutter({
  class: 'cm-np-bookmark-gutter',
  markers: (v) => v.state.field(bookmarkField),
  initialSpacer: () => bookmarkMarker,
  domEventHandlers: {
    mousedown(view, line) {
      view.dispatch({ effects: toggleBookmarkEffect.of(line.from) });
      return true;
    },
  },
});

// ==================== Search Match Highlights ====================

const setSearchRangesEffect = StateEffect.define<{
  ranges: Array<{ from: number; to: number }>;
  activeIndex: number;
}>();

const matchMark = Decoration.mark({ class: 'cm-np-search-hit' });
const activeMatchMark = Decoration.mark({ class: 'cm-np-search-hit-active' });

const searchDecorationsField = StateField.define<DecorationSet>({
  create() {
    return Decoration.none;
  },
  update(decos, tr) {
    let next = decos.map(tr.changes);
    for (const eff of tr.effects) {
      if (eff.is(setSearchRangesEffect)) {
        const builder = new RangeSetBuilder<Decoration>();
        eff.value.ranges.forEach((r, idx) => {
          if (r.to > r.from) {
            builder.add(r.from, r.to, idx === eff.value.activeIndex ? activeMatchMark : matchMark);
          }
        });
        next = builder.finish();
      }
    }
    return next;
  },
  provide: (f) => EditorView.decorations.from(f),
});

// ==================== Custom Stream Languages ====================

const NETCONFIG_KW = new Set([
  'sysname', 'hostname', 'interface', 'vlan', 'batch', 'port', 'link-type', 'access', 'trunk', 'hybrid',
  'allow-pass', 'default', 'switchport', 'mode', 'allowed', 'ip', 'ipv6', 'address', 'route', 'route-static',
  'bgp', 'ospf', 'isis', 'rip', 'peer', 'neighbor', 'network', 'area', 'acl', 'rule', 'permit', 'deny',
  'description', 'shutdown', 'aaa', 'local-user', 'username', 'service-type', 'ssh', 'stelnet', 'telnet',
  'snmp-agent', 'snmp-server', 'ntp-service', 'ntp', 'info-center', 'logging', 'stp', 'dhcp', 'snooping',
  'security-policy', 'nat', 'vrf', 'vpn-instance', 'eth-trunk', 'port-channel', 'line', 'vty', 'user-interface',
  'set', 'delete', 'edit', 'commit', 'quit', 'return', 'exit', 'enable', 'disable', 'trust', 'untrust',
]);

const NETCONFIG_NEG = new Set(['undo', 'no', 'deny', 'shutdown', 'drop', 'disable']);

const netConfigLang = StreamLanguage.define({
  token(stream) {
    if (stream.sol()) {
      stream.eatSpace();
      if (stream.peek() === '#' || stream.peek() === '!') {
        stream.skipToEnd();
        return 'comment';
      }
    }
    if (stream.eatSpace()) return null;
    if (stream.match(/^"[^"]*"/)) return 'string';
    if (stream.match(/^'[^']*'/)) return 'string';
    // IPv4 / CIDR
    if (stream.match(/^(?:\d{1,3}\.){3}\d{1,3}(?:\/\d{1,2})?/)) return 'number';
    // MAC
    if (stream.match(/^(?:[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}|(?:[0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2})/)) {
      return 'atom';
    }
    // Interface name e.g. GigabitEthernet0/0/1, Vlanif10, Gi0/1, Eth-Trunk1
    if (stream.match(/^(?:GigabitEthernet|Ten-GigabitEthernet|XGigabitEthernet|FastEthernet|Ethernet|Eth-Trunk|Port-channel|LoopBack|Loopback|Vlanif|Vlan|GE|Gi|Fa|Te|Xe|Et|ge-|xe-|et-)[\w/.:-]+/i)) {
      return 'typeName';
    }
    if (stream.match(/^[A-Za-z][A-Za-z0-9_-]*/)) {
      const w = stream.current().toLowerCase();
      if (NETCONFIG_NEG.has(w)) return 'deleted';
      if (NETCONFIG_KW.has(w)) return 'keyword';
      return null;
    }
    if (stream.match(/^\d+(?:\.\d+)?/)) return 'number';
    stream.next();
    return null;
  },
});

const jsonLang = StreamLanguage.define({
  token(stream) {
    if (stream.eatSpace()) return null;
    if (stream.match(/^"(?:[^"\\]|\\.)*"(?=\s*:)/)) return 'propertyName';
    if (stream.match(/^"(?:[^"\\]|\\.)*"/)) return 'string';
    if (stream.match(/^(?:true|false|null)\b/)) return 'atom';
    if (stream.match(/^-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?/)) return 'number';
    stream.next();
    return null;
  },
});

const yamlLang = StreamLanguage.define({
  token(stream) {
    if (stream.eatSpace()) return null;
    if (stream.peek() === '#') {
      stream.skipToEnd();
      return 'comment';
    }
    if (stream.match(/^[\w.-]+(?=\s*:)/)) return 'propertyName';
    if (stream.match(/^"[^"]*"/) || stream.match(/^'[^']*'/)) return 'string';
    if (stream.match(/^(?:true|false|yes|no|null)\b/i)) return 'atom';
    if (stream.match(/^-?\d+(?:\.\d+)?/)) return 'number';
    stream.next();
    return null;
  },
});

const iniLang = StreamLanguage.define({
  token(stream) {
    if (stream.sol()) {
      stream.eatSpace();
      if (stream.peek() === ';' || stream.peek() === '#') {
        stream.skipToEnd();
        return 'comment';
      }
      if (stream.match(/^\[[^\]]+\]/)) return 'keyword';
      if (stream.match(/^[^=]+(?==)/)) return 'propertyName';
    }
    if (stream.eatSpace()) return null;
    if (stream.match(/^"[^"]*"/)) return 'string';
    if (stream.match(/^-?\d+(?:\.\d+)?/)) return 'number';
    stream.next();
    return null;
  },
});

const shellLang = StreamLanguage.define({
  token(stream) {
    if (stream.eatSpace()) return null;
    if (stream.peek() === '#') {
      stream.skipToEnd();
      return 'comment';
    }
    if (stream.match(/^"(?:[^"\\]|\\.)*"/) || stream.match(/^'[^']*'/)) return 'string';
    if (stream.match(/^\$\{?[\w_]+\}?/)) return 'variableName';
    if (stream.match(/^(?:if|then|else|elif|fi|for|in|do|done|while|case|esac|function|export|local|return|exit|echo|grep|awk|sed|curl|ssh|ping|ip|systemctl)\b/)) {
      return 'keyword';
    }
    if (stream.match(/^-?\d+/)) return 'number';
    stream.next();
    return null;
  },
});

function languageExtension(lang: EditorLanguageId): Extension {
  switch (lang) {
    case 'netconfig':
      return netConfigLang;
    case 'json':
      return jsonLang;
    case 'yaml':
      return yamlLang;
    case 'ini':
      return iniLang;
    case 'shell':
      return shellLang;
    default:
      return [];
  }
}

// ==================== Indentation + Brace Folding ====================

const smartFoldExt = foldService.of((state, lineStart, lineEnd) => {
  const line = state.doc.lineAt(lineStart);
  const text = line.text;
  const trimmed = text.trim();
  if (!trimmed || trimmed === '#' || trimmed === '!') return null;

  // 1. Brace folding for JSON / scripts / Juniper `{ ... }`
  if (trimmed.endsWith('{') || trimmed.endsWith('[')) {
    const openCh = trimmed.endsWith('{') ? '{' : '[';
    const closeCh = openCh === '{' ? '}' : ']';
    let depth = 0;
    for (let ln = line.number; ln <= state.doc.lines; ln++) {
      const l = state.doc.line(ln);
      for (const ch of l.text) {
        if (ch === openCh) depth++;
        else if (ch === closeCh) depth--;
      }
      if (depth <= 0 && ln > line.number) {
        return { from: lineEnd, to: l.to };
      }
    }
    return null;
  }

  // 2. Indentation-based folding for Huawei / H3C / Cisco / YAML blocks
  const baseIndent = text.length - text.trimStart().length;
  let lastChildEnd = -1;
  for (let ln = line.number + 1; ln <= state.doc.lines; ln++) {
    const nextLine = state.doc.line(ln);
    const nt = nextLine.text.trim();
    if (!nt) continue;
    const nextIndent = nextLine.text.length - nextLine.text.trimStart().length;
    if (nextIndent > baseIndent) {
      lastChildEnd = nextLine.to;
    } else {
      break;
    }
  }
  return lastChildEnd > lineEnd ? { from: lineEnd, to: lastChildEnd } : null;
});

// ==================== NetPulse Design-Token Syntax & Editor Theme ====================

const netpulseHighlight = HighlightStyle.define([
  { tag: t.keyword, color: 'var(--accent)', fontWeight: '600' },
  { tag: t.deleted, color: 'var(--err)', fontWeight: '600' },
  { tag: t.typeName, color: 'var(--ok)', fontWeight: '600' },
  { tag: t.propertyName, color: 'var(--accent)' },
  { tag: t.string, color: 'var(--ok)' },
  { tag: t.number, color: 'var(--warn)' },
  { tag: t.atom, color: 'var(--violet, #7c3aed)' },
  { tag: t.variableName, color: 'var(--warn)' },
  { tag: t.comment, color: 'var(--muted)', fontStyle: 'italic' },
]);

function buildEditorTheme(fontSize: number) {
  return EditorView.theme({
    '&': {
      height: '100%',
      backgroundColor: 'var(--surface)',
      color: 'var(--ink)',
      fontFamily: 'var(--font-mono)',
      fontSize: `${fontSize}px`,
      lineHeight: '1.58',
    },
    '&.cm-focused': {
      outline: 'none',
    },
    '.cm-scroller': {
      overflow: 'auto',
      fontFamily: 'var(--font-mono)',
    },
    '.cm-content': {
      caretColor: 'var(--accent)',
      padding: '8px 0',
    },
    '.cm-cursor, .cm-dropCursor': {
      borderLeftColor: 'var(--accent)',
      borderLeftWidth: '2px',
    },
    '.cm-selectionBackground, &.cm-focused .cm-selectionBackground, ::selection': {
      backgroundColor: 'color-mix(in srgb, var(--accent) 26%, transparent) !important',
    },
    '.cm-gutters': {
      backgroundColor: 'var(--surface-2)',
      color: 'var(--muted)',
      borderRight: '1px solid var(--border)',
      userSelect: 'none',
    },
    '.cm-activeLineGutter': {
      backgroundColor: 'color-mix(in srgb, var(--accent) 12%, transparent)',
      color: 'var(--ink)',
      fontWeight: '700',
    },
    '.cm-activeLine': {
      backgroundColor: 'color-mix(in srgb, var(--accent) 6%, transparent)',
    },
    '.cm-np-bookmark-gutter': {
      width: '20px',
      cursor: 'pointer',
      textAlign: 'center',
    },
    '.cm-np-bookmark-star': {
      color: 'var(--warn)',
      fontSize: '11px',
      lineHeight: '1',
    },
    '.cm-foldGutter .cm-gutterElement': {
      padding: '0 4px',
      cursor: 'pointer',
      color: 'var(--muted)',
    },
    '.cm-np-search-hit': {
      backgroundColor: 'color-mix(in srgb, var(--warn) 32%, transparent)',
      borderRadius: '2px',
    },
    '.cm-np-search-hit-active': {
      backgroundColor: 'color-mix(in srgb, var(--accent) 42%, transparent)',
      outline: '1px solid var(--accent)',
      borderRadius: '2px',
    },
    '.cm-matchingBracket': {
      backgroundColor: 'color-mix(in srgb, var(--ok) 24%, transparent)',
      outline: '1px solid var(--ok)',
    },
  });
}

// ==================== Search Regex Compiler ====================

function escapeRegex(s: string): string {
  return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

export function buildFindRegex(opts: FindOptions): { regex: RegExp | null; error: string | null } {
  const q = opts.query;
  if (!q) return { regex: null, error: null };
  let source: string;
  if (opts.mode === 'regex') {
    source = q;
  } else if (opts.mode === 'wildcard') {
    source = q
      .split('')
      .map((ch) => (ch === '*' ? '.*?' : ch === '?' ? '.' : escapeRegex(ch)))
      .join('');
  } else {
    source = escapeRegex(q);
  }
  if (opts.wholeWord) {
    source = `\\b(?:${source})\\b`;
  }
  const flags = opts.caseSensitive ? 'gm' : 'gim';
  try {
    return { regex: new RegExp(source, flags), error: null };
  } catch (e) {
    return { regex: null, error: e instanceof Error ? e.message : '正则表达式无效' };
  }
}

function collectMatches(
  docText: string,
  regex: RegExp,
  boundFrom: number,
  boundTo: number,
): Array<{ from: number; to: number }> {
  const ranges: Array<{ from: number; to: number }> = [];
  const slice = docText.slice(boundFrom, boundTo);
  regex.lastIndex = 0;
  let m: RegExpExecArray | null;
  let guard = 0;
  while ((m = regex.exec(slice)) !== null && guard < 10_000) {
    guard++;
    const from = boundFrom + m.index;
    const to = from + m[0].length;
    if (to > from) {
      ranges.push({ from, to });
    }
    if (m[0].length === 0) {
      regex.lastIndex += 1;
    }
  }
  return ranges;
}

// ==================== React Wrapper Component ====================

export interface CodeMirrorEditorProps {
  docId: string;
  value: string;
  language: EditorLanguageId;
  wordWrap: boolean;
  showWhitespace: boolean;
  fontSize: number;
  onChange: (next: string) => void;
  onCursorChange?: (info: EditorCursorInfo) => void;
  onShortcut?: (action: 'save' | 'saveAs' | 'open' | 'find' | 'replace' | 'goto') => void;
}

export const CodeMirrorEditor = React.forwardRef<CodeMirrorEditorHandle, CodeMirrorEditorProps>(
  (
    {
      docId,
      value,
      language,
      wordWrap,
      showWhitespace,
      fontSize,
      onChange,
      onCursorChange,
      onShortcut,
    },
    ref,
  ) => {
    const hostRef = useRef<HTMLDivElement | null>(null);
    const viewRef = useRef<EditorView | null>(null);
    const onChangeRef = useRef(onChange);
    const onCursorRef = useRef(onCursorChange);
    const onShortcutRef = useRef(onShortcut);
    const lastSearchRangesRef = useRef<Array<{ from: number; to: number }>>([]);
    const activeSearchIdxRef = useRef<number>(-1);
    const applyingExternalRef = useRef(false);

    const langCompRef = useRef(new Compartment());
    const wrapCompRef = useRef(new Compartment());
    const wsCompRef = useRef(new Compartment());
    const themeCompRef = useRef(new Compartment());

    onChangeRef.current = onChange;
    onCursorRef.current = onCursorChange;
    onShortcutRef.current = onShortcut;

    const emitCursor = (view: EditorView) => {
      const cb = onCursorRef.current;
      if (!cb) return;
      const st = view.state;
      const main = st.selection.main;
      const lineObj = st.doc.lineAt(main.head);
      const selFromLine = st.doc.lineAt(main.from).number;
      const selToLine = st.doc.lineAt(main.to).number;
      let bmCount = 0;
      const bmSet = st.field(bookmarkField);
      bmSet.between(0, st.doc.length, () => {
        bmCount++;
      });
      cb({
        line: lineObj.number,
        col: main.head - lineObj.from + 1,
        totalLines: st.doc.lines,
        totalChars: st.doc.length,
        selectedChars: Math.abs(main.to - main.from),
        selectedLines: main.to > main.from ? selToLine - selFromLine + 1 : 0,
        cursorCount: st.selection.ranges.length,
        bookmarkCount: bmCount,
      });
    };

    const jumpBookmark = (view: EditorView, dir: 1 | -1) => {
      const bmSet = view.state.field(bookmarkField);
      const positions: number[] = [];
      bmSet.between(0, view.state.doc.length, (from) => {
        positions.push(from);
      });
      if (positions.length === 0) return;
      const curLineFrom = view.state.doc.lineAt(view.state.selection.main.head).from;
      let target: number;
      if (dir === 1) {
        target = positions.find((p) => p > curLineFrom) ?? positions[0];
      } else {
        target = [...positions].reverse().find((p) => p < curLineFrom) ?? positions[positions.length - 1];
      }
      view.dispatch({
        selection: { anchor: target },
        effects: EditorView.scrollIntoView(target, { y: 'center' }),
      });
      view.focus();
    };

    // Recreate editor state cleanly when switching document tabs (`docId`), preserving separate undo history per open tab lifecycle
    useEffect(() => {
      if (!hostRef.current) return;
      const langComp = langCompRef.current;
      const wrapComp = wrapCompRef.current;
      const wsComp = wsCompRef.current;
      const themeComp = themeCompRef.current;

      const customKeys = keymap.of([
        {
          key: 'Mod-s',
          preventDefault: true,
          run: () => {
            onShortcutRef.current?.('save');
            return true;
          },
        },
        {
          key: 'Mod-Shift-s',
          preventDefault: true,
          run: () => {
            onShortcutRef.current?.('saveAs');
            return true;
          },
        },
        {
          key: 'Mod-o',
          preventDefault: true,
          run: () => {
            onShortcutRef.current?.('open');
            return true;
          },
        },
        {
          key: 'Mod-f',
          preventDefault: true,
          run: () => {
            onShortcutRef.current?.('find');
            return true;
          },
        },
        {
          key: 'Mod-h',
          preventDefault: true,
          run: () => {
            onShortcutRef.current?.('replace');
            return true;
          },
        },
        {
          key: 'Mod-g',
          preventDefault: true,
          run: () => {
            onShortcutRef.current?.('goto');
            return true;
          },
        },
        {
          key: 'Mod-d',
          preventDefault: true,
          run: selectNextOccurrence,
        },
        {
          key: 'F2',
          preventDefault: true,
          run: (v) => {
            jumpBookmark(v, 1);
            return true;
          },
        },
        {
          key: 'Shift-F2',
          preventDefault: true,
          run: (v) => {
            jumpBookmark(v, -1);
            return true;
          },
        },
        {
          key: 'Mod-F2',
          preventDefault: true,
          run: (v) => {
            const l = v.state.doc.lineAt(v.state.selection.main.head);
            v.dispatch({ effects: toggleBookmarkEffect.of(l.from) });
            return true;
          },
        },
      ]);

      const state = EditorState.create({
        doc: value,
        extensions: [
          bookmarkField,
          bookmarkGutterExt,
          lineNumbers(),
          highlightActiveLineGutter(),
          highlightSpecialChars(),
          history(),
          foldGutter(),
          smartFoldExt,
          drawSelection(),
          EditorState.allowMultipleSelections.of(true),
          rectangularSelection(),
          crosshairCursor(),
          indentOnInput(),
          bracketMatching(),
          highlightActiveLine(),
          syntaxHighlighting(netpulseHighlight),
          searchDecorationsField,
          langComp.of(languageExtension(language)),
          wrapComp.of(wordWrap ? EditorView.lineWrapping : []),
          wsComp.of(showWhitespace ? [highlightWhitespace(), highlightTrailingWhitespace()] : []),
          themeComp.of(buildEditorTheme(fontSize)),
          customKeys,
          keymap.of([indentWithTab, ...defaultKeymap, ...historyKeymap]),
          EditorView.updateListener.of((u) => {
            if (u.docChanged && !applyingExternalRef.current) {
              onChangeRef.current(u.state.doc.toString());
            }
            if (u.selectionSet || u.docChanged || u.transactions.some((tr) => tr.effects.length > 0)) {
              emitCursor(u.view);
            }
          }),
        ],
      });

      const view = new EditorView({ state, parent: hostRef.current });
      viewRef.current = view;
      lastSearchRangesRef.current = [];
      activeSearchIdxRef.current = -1;
      emitCursor(view);

      return () => {
        view.destroy();
        viewRef.current = null;
      };
    }, [docId]); // eslint-disable-line react-hooks/exhaustive-deps

    // Sync external document replacements (e.g. reload with different charset) without destroying undo stack unnecessarily
    useEffect(() => {
      const view = viewRef.current;
      if (!view) return;
      const current = view.state.doc.toString();
      if (current !== value) {
        applyingExternalRef.current = true;
        view.dispatch({
          changes: { from: 0, to: current.length, insert: value },
        });
        applyingExternalRef.current = false;
      }
    }, [value]);

    useEffect(() => {
      viewRef.current?.dispatch({
        effects: langCompRef.current.reconfigure(languageExtension(language)),
      });
    }, [language]);

    useEffect(() => {
      viewRef.current?.dispatch({
        effects: wrapCompRef.current.reconfigure(wordWrap ? EditorView.lineWrapping : []),
      });
    }, [wordWrap]);

    useEffect(() => {
      viewRef.current?.dispatch({
        effects: wsCompRef.current.reconfigure(
          showWhitespace ? [highlightWhitespace(), highlightTrailingWhitespace()] : [],
        ),
      });
    }, [showWhitespace]);

    useEffect(() => {
      viewRef.current?.dispatch({
        effects: themeCompRef.current.reconfigure(buildEditorTheme(fontSize)),
      });
    }, [fontSize]);

    useImperativeHandle(ref, () => ({
      focus: () => viewRef.current?.focus(),
      undo: () => {
        if (viewRef.current) undo(viewRef.current);
      },
      redo: () => {
        if (viewRef.current) redo(viewRef.current);
      },
      foldAll: () => {
        if (viewRef.current) foldAll(viewRef.current);
      },
      unfoldAll: () => {
        if (viewRef.current) unfoldAll(viewRef.current);
      },
      goToLine: (line, col = 1) => {
        const view = viewRef.current;
        if (!view) return;
        const clampedLine = Math.max(1, Math.min(view.state.doc.lines, Math.floor(line)));
        const l = view.state.doc.line(clampedLine);
        const pos = Math.min(l.to, l.from + Math.max(0, Math.floor(col) - 1));
        view.dispatch({
          selection: { anchor: pos },
          effects: EditorView.scrollIntoView(pos, { y: 'center' }),
        });
        view.focus();
      },
      toggleBookmark: (lineNo) => {
        const view = viewRef.current;
        if (!view) return;
        const l = lineNo
          ? view.state.doc.line(Math.max(1, Math.min(view.state.doc.lines, lineNo)))
          : view.state.doc.lineAt(view.state.selection.main.head);
        view.dispatch({ effects: toggleBookmarkEffect.of(l.from) });
      },
      nextBookmark: () => {
        if (viewRef.current) jumpBookmark(viewRef.current, 1);
      },
      prevBookmark: () => {
        if (viewRef.current) jumpBookmark(viewRef.current, -1);
      },
      clearBookmarks: () => {
        viewRef.current?.dispatch({ effects: clearBookmarksEffect.of(null) });
      },
      getBookmarkedLines: () => {
        const view = viewRef.current;
        if (!view) return [];
        const out: Array<{ lineNo: number; text: string }> = [];
        const bmSet = view.state.field(bookmarkField);
        bmSet.between(0, view.state.doc.length, (from) => {
          const l = view.state.doc.lineAt(from);
          out.push({ lineNo: l.number, text: l.text });
        });
        return out;
      },
      applyTransform: (fn) => {
        const view = viewRef.current;
        if (!view) return;
        const sel = view.state.selection.main;
        if (sel.to > sel.from) {
          const slice = view.state.sliceDoc(sel.from, sel.to);
          const next = fn(slice, true);
          view.dispatch({
            changes: { from: sel.from, to: sel.to, insert: next },
            selection: { anchor: sel.from, head: sel.from + next.length },
          });
        } else {
          const full = view.state.doc.toString();
          const next = fn(full, false);
          view.dispatch({
            changes: { from: 0, to: full.length, insert: next },
          });
        }
        view.focus();
      },
      insertSequenceAtCursors: (start, step, padWidth) => {
        const view = viewRef.current;
        if (!view) return;
        const ranges = view.state.selection.ranges;
        const changes = ranges.map((r, idx) => {
          const val = start + idx * step;
          const str = padWidth > 0 ? String(val).padStart(padWidth, '0') : String(val);
          return { from: r.from, to: r.to, insert: str };
        });
        view.dispatch({ changes });
        view.focus();
      },
      highlightSearch: (opts) => {
        const view = viewRef.current;
        if (!view) return { total: 0, currentIndex: 0, error: null };
        const { regex, error } = buildFindRegex(opts);
        if (error || !regex) {
          lastSearchRangesRef.current = [];
          activeSearchIdxRef.current = -1;
          view.dispatch({ effects: setSearchRangesEffect.of({ ranges: [], activeIndex: -1 }) });
          return { total: 0, currentIndex: 0, error };
        }
        const docText = view.state.doc.toString();
        const sel = view.state.selection.main;
        const boundFrom = opts.inSelectionOnly && sel.to > sel.from ? sel.from : 0;
        const boundTo = opts.inSelectionOnly && sel.to > sel.from ? sel.to : docText.length;
        const ranges = collectMatches(docText, regex, boundFrom, boundTo);
        lastSearchRangesRef.current = ranges;
        const head = sel.head;
        const idx = ranges.length === 0 ? -1 : Math.max(0, ranges.findIndex((r) => r.from >= head));
        activeSearchIdxRef.current = idx;
        view.dispatch({ effects: setSearchRangesEffect.of({ ranges, activeIndex: idx }) });
        return { total: ranges.length, currentIndex: idx >= 0 ? idx + 1 : 0, error: null };
      },
      findStep: (opts, direction) => {
        const view = viewRef.current;
        if (!view) return { total: 0, currentIndex: 0, error: null };
        const { regex, error } = buildFindRegex(opts);
        if (error || !regex) return { total: 0, currentIndex: 0, error };
        const docText = view.state.doc.toString();
        const sel = view.state.selection.main;
        const boundFrom = opts.inSelectionOnly && sel.to > sel.from ? sel.from : 0;
        const boundTo = opts.inSelectionOnly && sel.to > sel.from ? sel.to : docText.length;
        const ranges = collectMatches(docText, regex, boundFrom, boundTo);
        lastSearchRangesRef.current = ranges;
        if (ranges.length === 0) {
          activeSearchIdxRef.current = -1;
          view.dispatch({ effects: setSearchRangesEffect.of({ ranges: [], activeIndex: -1 }) });
          return { total: 0, currentIndex: 0, error: null };
        }
        let nextIdx: number;
        if (direction === 1) {
          nextIdx = ranges.findIndex((r) => r.from > sel.from);
          if (nextIdx < 0) nextIdx = 0;
        } else {
          nextIdx = -1;
          for (let i = ranges.length - 1; i >= 0; i--) {
            if (ranges[i].from < sel.from) {
              nextIdx = i;
              break;
            }
          }
          if (nextIdx < 0) nextIdx = ranges.length - 1;
        }
        activeSearchIdxRef.current = nextIdx;
        const hit = ranges[nextIdx];
        view.dispatch({
          selection: EditorSelection.range(hit.from, hit.to),
          effects: [
            setSearchRangesEffect.of({ ranges, activeIndex: nextIdx }),
            EditorView.scrollIntoView(hit.from, { y: 'center' }),
          ],
        });
        view.focus();
        return { total: ranges.length, currentIndex: nextIdx + 1, error: null };
      },
      replaceCurrent: (opts, replacement) => {
        const view = viewRef.current;
        if (!view) return { total: 0, currentIndex: 0, error: null };
        const { regex, error } = buildFindRegex(opts);
        if (error || !regex) return { total: 0, currentIndex: 0, error };
        const sel = view.state.selection.main;
        const selectedText = view.state.sliceDoc(sel.from, sel.to);
        const testRe = new RegExp(regex.source, opts.caseSensitive ? '' : 'i');
        const matchesSel = sel.to > sel.from && testRe.test(selectedText) && selectedText.replace(testRe, '') === '';
        if (matchesSel) {
          const nextStr = opts.mode === 'regex' ? selectedText.replace(testRe, replacement) : replacement;
          view.dispatch({
            changes: { from: sel.from, to: sel.to, insert: nextStr },
            selection: { anchor: sel.from + nextStr.length },
          });
        }
        // Step to next match
        const docText = view.state.doc.toString();
        const ranges = collectMatches(docText, regex, 0, docText.length);
        const curPos = view.state.selection.main.head;
        const nextIdx = ranges.length === 0 ? -1 : Math.max(0, ranges.findIndex((r) => r.from >= curPos));
        activeSearchIdxRef.current = nextIdx;
        if (nextIdx >= 0) {
          const hit = ranges[nextIdx];
          view.dispatch({
            selection: EditorSelection.range(hit.from, hit.to),
            effects: [
              setSearchRangesEffect.of({ ranges, activeIndex: nextIdx }),
              EditorView.scrollIntoView(hit.from, { y: 'center' }),
            ],
          });
        } else {
          view.dispatch({ effects: setSearchRangesEffect.of({ ranges: [], activeIndex: -1 }) });
        }
        return { total: ranges.length, currentIndex: nextIdx >= 0 ? nextIdx + 1 : 0, error: null };
      },
      replaceAll: (opts, replacement) => {
        const view = viewRef.current;
        if (!view) return { count: 0, error: null };
        const { regex, error } = buildFindRegex(opts);
        if (error || !regex) return { count: 0, error };
        const docText = view.state.doc.toString();
        const sel = view.state.selection.main;
        const boundFrom = opts.inSelectionOnly && sel.to > sel.from ? sel.from : 0;
        const boundTo = opts.inSelectionOnly && sel.to > sel.from ? sel.to : docText.length;
        const ranges = collectMatches(docText, regex, boundFrom, boundTo);
        if (ranges.length === 0) return { count: 0, error: null };
        const singleRe = new RegExp(regex.source, opts.caseSensitive ? '' : 'i');
        const changes = ranges.map((r) => {
          const orig = docText.slice(r.from, r.to);
          const ins = opts.mode === 'regex' ? orig.replace(singleRe, replacement) : replacement;
          return { from: r.from, to: r.to, insert: ins };
        });
        view.dispatch({
          changes,
          effects: setSearchRangesEffect.of({ ranges: [], activeIndex: -1 }),
        });
        return { count: ranges.length, error: null };
      },
      bookmarkMatches: (opts) => {
        const view = viewRef.current;
        if (!view) return { count: 0, error: null };
        const { regex, error } = buildFindRegex(opts);
        if (error || !regex) return { count: 0, error };
        const docText = view.state.doc.toString();
        const ranges = collectMatches(docText, regex, 0, docText.length);
        const lineStarts = new Set<number>();
        for (const r of ranges) {
          lineStarts.add(view.state.doc.lineAt(r.from).from);
        }
        const arr = Array.from(lineStarts);
        view.dispatch({ effects: setBookmarksEffect.of(arr) });
        return { count: arr.length, error: null };
      },
    }));

    return (
      <div
        ref={hostRef}
        style={{
          width: '100%',
          height: '100%',
          minHeight: 420,
          overflow: 'hidden',
        }}
      />
    );
  },
);

CodeMirrorEditor.displayName = 'CodeMirrorEditor';

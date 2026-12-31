import React, { useEffect, useRef } from 'react';
import { Terminal as XTerm } from '@xterm/xterm';
import { FitAddon } from '@xterm/addon-fit';
import '@xterm/xterm/css/xterm.css';
import { nativeBridge } from '../../services/nativeBridge';
import {
  cleanCopiedSelection,
  TerminalHighlighter,
  TerminalLineTimestamper,
  translateTerminalInputChunk,
  type HighlightRule,
  type LineEndingMode,
} from '../../utils/terminalHelpers';
import { extractTerminalSignals, type TerminalChunkSignals } from '../../utils/terminalWorkspace';
import { getTerminalTheme, type TerminalThemeId } from '../../utils/terminalThemes';

export interface SearchMatch {
  row: number;
  col: number;
  len: number;
}

export interface XtermPaneApi {
  write: (text: string) => void;
  clear: () => void;
  getTranscript: () => string;
  getSelection: () => string;
  selectAll: () => void;
  clearSelection: () => void;
  search: (query: string) => SearchMatch[];
  selectMatch: (m: SearchMatch) => void;
  scrollToBottom: () => void;
  fit: () => void;
  focus: () => void;
  getDims: () => { cols: number; rows: number };
}

export interface XtermPaneProps {
  sessionId: string;
  protocol: 'ssh' | 'telnet' | 'serial' | 'local';
  localEcho: boolean;
  lineEnding: LineEndingMode;
  backspaceAsBs: boolean;
  highlightEnabled: boolean;
  highlightRules: HighlightRule[];
  promptAccentEnabled: boolean;
  themeId: TerminalThemeId;
  timestampsEnabled: boolean;
  fontSize: number;
  rightClickDirectPaste: boolean;
  active: boolean;
  heightStyle: string | number;
  onBind: (sessionId: string, api: XtermPaneApi) => void;
  onUnbind: (sessionId: string) => void;
  onDimsChange?: (sessionId: string, cols: number, rows: number) => void;
  onPasteText: (sessionId: string, text: string) => void;
  onCopyNotice: (text: string) => void;
  onContextMenu: (sessionId: string, x: number, y: number) => void;
  onZoom: (delta: number | 'reset') => void;
  onToggleZen: () => void;
  onToggleSearch: () => void;
  onSignals?: (sessionId: string, signals: TerminalChunkSignals) => void;
  onSwapPane?: (dir: 'left' | 'right' | 'up' | 'down') => void;
}

export const XtermPane: React.FC<XtermPaneProps> = ({
  sessionId,
  protocol,
  localEcho,
  lineEnding,
  backspaceAsBs,
  highlightEnabled,
  highlightRules,
  promptAccentEnabled,
  themeId,
  timestampsEnabled,
  fontSize,
  rightClickDirectPaste,
  active,
  heightStyle,
  onBind,
  onUnbind,
  onDimsChange,
  onPasteText,
  onCopyNotice,
  onContextMenu,
  onZoom,
  onToggleZen,
  onToggleSearch,
  onSignals,
  onSwapPane,
}) => {
  const hostRef = useRef<HTMLDivElement | null>(null);
  const fitRef = useRef<FitAddon | null>(null);
  const termRef = useRef<XTerm | null>(null);
  const transcriptRef = useRef<string>('');
  const highlighterRef = useRef<TerminalHighlighter>(new TerminalHighlighter());
  const timestamperRef = useRef<TerminalLineTimestamper>(new TerminalLineTimestamper());

  // Mutable refs so live toggles take effect without re-creating the XTerm instance
  const localEchoRef = useRef(localEcho);
  localEchoRef.current = localEcho;
  const lineEndingRef = useRef(lineEnding);
  lineEndingRef.current = lineEnding;
  const backspaceAsBsRef = useRef(backspaceAsBs);
  backspaceAsBsRef.current = backspaceAsBs;
  const highlightEnabledRef = useRef(highlightEnabled);
  highlightEnabledRef.current = highlightEnabled;
  const promptAccentEnabledRef = useRef(promptAccentEnabled);
  promptAccentEnabledRef.current = promptAccentEnabled;
  const timestampsEnabledRef = useRef(timestampsEnabled);
  timestampsEnabledRef.current = timestampsEnabled;
  const rightClickDirectPasteRef = useRef(rightClickDirectPaste);
  rightClickDirectPasteRef.current = rightClickDirectPaste;

  const onDimsChangeRef = useRef(onDimsChange);
  onDimsChangeRef.current = onDimsChange;
  const onPasteTextRef = useRef(onPasteText);
  onPasteTextRef.current = onPasteText;
  const onCopyNoticeRef = useRef(onCopyNotice);
  onCopyNoticeRef.current = onCopyNotice;
  const onContextMenuRef = useRef(onContextMenu);
  onContextMenuRef.current = onContextMenu;
  const onZoomRef = useRef(onZoom);
  onZoomRef.current = onZoom;
  const onToggleZenRef = useRef(onToggleZen);
  onToggleZenRef.current = onToggleZen;
  const onToggleSearchRef = useRef(onToggleSearch);
  onToggleSearchRef.current = onToggleSearch;
  const onSignalsRef = useRef(onSignals);
  onSignalsRef.current = onSignals;
  const onSwapPaneRef = useRef(onSwapPane);
  onSwapPaneRef.current = onSwapPane;

  useEffect(() => {
    highlighterRef.current.setRules(highlightRules);
  }, [highlightRules]);

  const activeTheme = getTerminalTheme(themeId);

  useEffect(() => {
    if (termRef.current) {
      termRef.current.options.theme = activeTheme.xterm;
    }
  }, [activeTheme]);

  useEffect(() => {
    const term = termRef.current;
    const fit = fitRef.current;
    const el = hostRef.current;
    if (!term || !fit || !el) return;
    term.options.fontSize = fontSize;
    if (el.offsetWidth > 0 && el.offsetHeight > 0) {
      try {
        fit.fit();
        if (term.cols > 0 && term.rows > 0) {
          onDimsChangeRef.current?.(sessionId, term.cols, term.rows);
          void nativeBridge.termResize(sessionId, term.cols, term.rows).catch(() => {});
        }
      } catch {
        // ignore resize before layout
      }
    }
  }, [fontSize, sessionId]);

  useEffect(() => {
    const el = hostRef.current;
    if (!el) return;

    highlighterRef.current.setRules(highlightRules);
    timestamperRef.current.reset();

    const term = new XTerm({
      cursorBlink: true,
      convertEol: protocol === 'telnet' || protocol === 'serial',
      macOptionIsMeta: true,
      fontSize,
      lineHeight: 1.26,
      fontFamily:
        "'JetBrains Mono', 'SF Mono', Menlo, Consolas, 'Sarasa Mono SC', 'Microsoft YaHei Mono', monospace",
      scrollback: 10000,
      theme: activeTheme.xterm,
    });
    const fit = new FitAddon();
    term.loadAddon(fit);
    term.open(el);
    termRef.current = term;
    fitRef.current = fit;

    const doFit = () => {
      try {
        if (el.offsetWidth <= 0 || el.offsetHeight <= 0) return;
        fit.fit();
        if (term.cols > 0 && term.rows > 0) {
          onDimsChangeRef.current?.(sessionId, term.cols, term.rows);
          void nativeBridge.termResize(sessionId, term.cols, term.rows).catch(() => {});
        }
      } catch {
        // ignore resize before layout
      }
    };

    const readClipboardAndPaste = () => {
      if (navigator.clipboard?.readText) {
        void navigator.clipboard
          .readText()
          .then((txt) => {
            if (txt) onPasteTextRef.current(sessionId, txt);
          })
          .catch(() => {});
      }
    };

    const copyCurrentSelection = (): boolean => {
      if (!term.hasSelection()) return false;
      const cleaned = cleanCopiedSelection(term.getSelection());
      if (!cleaned) return false;
      if (navigator.clipboard?.writeText) {
        void navigator.clipboard.writeText(cleaned).catch(() => {});
      }
      term.clearSelection();
      onCopyNoticeRef.current(cleaned);
      return true;
    };

    const sendRawChunk = (chunk: string) => {
      const out = translateTerminalInputChunk(chunk, {
        backspaceAsBs: backspaceAsBsRef.current,
        lineEnding: lineEndingRef.current,
      });

      if (localEchoRef.current) {
        if (chunk === '\r') term.write('\r\n');
        else if (chunk === '\x7f' || chunk === '\x08') term.write('\b \b');
        else if (chunk !== '\x1b[3~') term.write(chunk);
      }
      void nativeBridge.termWrite(sessionId, out).catch(() => {});
    };

    let lastKeydownBackspaceAt = 0;

    term.attachCustomKeyEventHandler((ev: KeyboardEvent) => {
      if (ev.type !== 'keydown') return true;
      const isMac = navigator.platform.toUpperCase().includes('MAC');
      const primaryMod = isMac ? ev.metaKey && !ev.ctrlKey : ev.ctrlKey && !ev.metaKey;
      const lower = ev.key.toLowerCase();

      // Track genuine hardware/desktop Backspace keydowns so Android IME beforeinput fallback never double-fires
      if (ev.key === 'Backspace' && !ev.ctrlKey && !ev.altKey && !ev.metaKey) {
        lastKeydownBackspaceAt = Date.now();
        return true;
      }

      // Ctrl+Backspace -> delete previous word (Ctrl+W / 0x17)
      if (ev.key === 'Backspace' && ev.ctrlKey && !ev.altKey && !ev.metaKey && !ev.shiftKey) {
        ev.preventDefault();
        ev.stopPropagation();
        lastKeydownBackspaceAt = Date.now();
        sendRawChunk('\x17');
        return false;
      }

      // Shift+PageUp / Shift+PageDown / Shift+Home / Shift+End scroll local terminal scrollback
      if (ev.shiftKey && !ev.ctrlKey && !ev.altKey && !ev.metaKey) {
        if (ev.key === 'PageUp') {
          ev.preventDefault();
          term.scrollPages(-1);
          return false;
        }
        if (ev.key === 'PageDown') {
          ev.preventDefault();
          term.scrollPages(1);
          return false;
        }
        if (ev.key === 'Home') {
          ev.preventDefault();
          term.scrollToTop();
          return false;
        }
        if (ev.key === 'End') {
          ev.preventDefault();
          term.scrollToBottom();
          return false;
        }
      }

      // Pebrel-style spatial pane swapping: Ctrl+Alt+Shift+Arrow keys
      if (ev.ctrlKey && ev.altKey && ev.shiftKey && !ev.metaKey) {
        if (ev.key === 'ArrowLeft') {
          ev.preventDefault();
          ev.stopPropagation();
          onSwapPaneRef.current?.('left');
          return false;
        }
        if (ev.key === 'ArrowRight') {
          ev.preventDefault();
          ev.stopPropagation();
          onSwapPaneRef.current?.('right');
          return false;
        }
        if (ev.key === 'ArrowUp') {
          ev.preventDefault();
          ev.stopPropagation();
          onSwapPaneRef.current?.('up');
          return false;
        }
        if (ev.key === 'ArrowDown') {
          ev.preventDefault();
          ev.stopPropagation();
          onSwapPaneRef.current?.('down');
          return false;
        }
      }

      // F11 toggles Zen fullscreen (stopPropagation prevents double-toggle from window listener!)
      if (ev.key === 'F11' && !ev.ctrlKey && !ev.altKey && !ev.metaKey) {
        ev.preventDefault();
        ev.stopPropagation();
        onToggleZenRef.current();
        return false;
      }

      // Buffer search: Cmd+F on macOS, Ctrl+Shift+F on Windows/Linux (leaves Ctrl+F free for CLI/Vim!)
      if (
        ((isMac && ev.metaKey && !ev.ctrlKey && !ev.shiftKey) ||
          (!isMac && ev.ctrlKey && ev.shiftKey && !ev.metaKey)) &&
        !ev.altKey &&
        lower === 'f'
      ) {
        ev.preventDefault();
        ev.stopPropagation();
        onToggleSearchRef.current();
        return false;
      }

      // Font zoom shortcuts: Ctrl/Cmd + (+ / = / - / 0)
      if (primaryMod && !ev.altKey) {
        if (ev.key === '=' || ev.key === '+') {
          ev.preventDefault();
          ev.stopPropagation();
          onZoomRef.current(1);
          return false;
        }
        if (ev.key === '-') {
          ev.preventDefault();
          ev.stopPropagation();
          onZoomRef.current(-1);
          return false;
        }
        if (ev.key === '0') {
          ev.preventDefault();
          ev.stopPropagation();
          onZoomRef.current('reset');
          return false;
        }
      }

      // Copy selection: Cmd+C / Ctrl+Shift+C / smart Ctrl+C when selection exists
      if (
        (isMac && ev.metaKey && !ev.ctrlKey && lower === 'c') ||
        (ev.ctrlKey && ev.shiftKey && lower === 'c') ||
        (ev.ctrlKey && !ev.shiftKey && !ev.altKey && !ev.metaKey && lower === 'c' && term.hasSelection())
      ) {
        if (copyCurrentSelection()) {
          ev.preventDefault();
          ev.stopPropagation();
          return false;
        }
      }

      // Literal Ctrl+V (0x16) for Vim visual-block mode via Ctrl+Alt+V
      if (ev.ctrlKey && ev.altKey && !ev.metaKey && !ev.shiftKey && lower === 'v') {
        ev.preventDefault();
        ev.stopPropagation();
        sendRawChunk('\x16');
        return false;
      }

      // Smart paste interception: Cmd+V / Ctrl+V / Ctrl+Shift+V / Shift+Insert
      if (
        (isMac && ev.metaKey && !ev.ctrlKey && lower === 'v') ||
        (ev.ctrlKey && !ev.altKey && !ev.metaKey && lower === 'v') ||
        (ev.shiftKey && ev.key === 'Insert')
      ) {
        ev.preventDefault();
        ev.stopPropagation();
        readClipboardAndPaste();
        return false;
      }

      // Shield critical CLI Ctrl+<key> shortcuts from WebView/browser defaults (reload, close, print, save, palette)
      // while returning `true` so xterm.js still encodes and sends the exact ASCII control byte to the remote device!
      if (
        ev.ctrlKey &&
        !ev.metaKey &&
        !ev.altKey &&
        !ev.shiftKey &&
        ['k', 'r', 'w', 'p', 's', 'l', 'f', 'b', 'u', 'a', 'e', 'h', 'd', 'n', 't'].includes(lower)
      ) {
        ev.preventDefault();
        ev.stopPropagation();
        return true;
      }

      return true;
    });

    // Android WebView soft-keyboard (Gboard / Sogou / Huawei IME) fallback:
    // tapping Backspace on an empty xterm-helper-textarea emits beforeinput(deleteContentBackward)
    // without a standard Backspace keydown. Synthesize the session Backspace byte cleanly.
    const handleBeforeInput = (ev: Event) => {
      const ie = ev as InputEvent;
      if (ie.inputType !== 'deleteContentBackward' || ie.isComposing) return;
      if (Date.now() - lastKeydownBackspaceAt <= 80) return;
      const targetEl = ie.target as HTMLTextAreaElement | null;
      if (targetEl && targetEl.value.length > 0) return;
      ie.preventDefault();
      sendRawChunk('\x7f');
    };
    el.addEventListener('beforeinput', handleBeforeInput, true);

    const handleDomPaste = (ev: ClipboardEvent) => {
      const txt = ev.clipboardData?.getData('text/plain');
      if (txt) {
        ev.preventDefault();
        ev.stopPropagation();
        onPasteTextRef.current(sessionId, txt);
      }
    };
    el.addEventListener('paste', handleDomPaste, true);

    const handleWheel = (ev: WheelEvent) => {
      if (ev.ctrlKey || ev.metaKey) {
        ev.preventDefault();
        onZoomRef.current(ev.deltaY < 0 ? 1 : -1);
      }
    };
    el.addEventListener('wheel', handleWheel, { passive: false });

    const dataSub = term.onData((chunk) => {
      sendRawChunk(chunk);
    });

    const ro = new ResizeObserver(() => {
      if (el.offsetWidth > 0 && el.offsetHeight > 0) {
        doFit();
      }
    });
    ro.observe(el);

    onBind(sessionId, {
      write: (text: string) => {
        const sig = extractTerminalSignals(text);
        if (sig.cwd || sig.attentionMessage || sig.hasBell) {
          onSignalsRef.current?.(sessionId, sig);
        }
        transcriptRef.current = (transcriptRef.current + text).slice(-500_000);
        const stamped = timestamperRef.current.apply(
          text,
          timestampsEnabledRef.current,
          highlighterRef.current.isAltScreen,
        );
        const colored = highlighterRef.current.apply(
          stamped,
          highlightEnabledRef.current,
          promptAccentEnabledRef.current,
        );
        term.write(colored);
      },
      clear: () => {
        transcriptRef.current = '';
        timestamperRef.current.reset();
        term.clear();
      },
      getTranscript: () => transcriptRef.current,
      getSelection: () => cleanCopiedSelection(term.getSelection()),
      selectAll: () => term.selectAll(),
      clearSelection: () => term.clearSelection(),
      search: (query: string) => {
        const q = query.trim().toLowerCase();
        if (!q) return [];
        const matches: SearchMatch[] = [];
        const buf = term.buffer.active;
        for (let row = 0; row < buf.length; row += 1) {
          const line = buf.getLine(row)?.translateToString(true) ?? '';
          if (!line) continue;
          const lowerLine = line.toLowerCase();
          let start = 0;
          while (start < lowerLine.length) {
            const idx = lowerLine.indexOf(q, start);
            if (idx === -1) break;
            matches.push({ row, col: idx, len: q.length });
            start = idx + Math.max(1, q.length);
            if (matches.length >= 2000) return matches;
          }
        }
        return matches;
      },
      selectMatch: (m: SearchMatch) => {
        term.scrollToLine(Math.max(0, m.row - 4));
        term.select(m.col, m.row, m.len);
      },
      scrollToBottom: () => term.scrollToBottom(),
      fit: doFit,
      focus: () => term.focus(),
      getDims: () => ({ cols: term.cols, rows: term.rows }),
    });

    const raf = requestAnimationFrame(() => {
      doFit();
      term.focus();
    });

    return () => {
      cancelAnimationFrame(raf);
      el.removeEventListener('beforeinput', handleBeforeInput, true);
      el.removeEventListener('paste', handleDomPaste, true);
      el.removeEventListener('wheel', handleWheel);
      ro.disconnect();
      dataSub.dispose();
      onUnbind(sessionId);
      term.dispose();
      termRef.current = null;
      fitRef.current = null;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [sessionId, protocol, onBind, onUnbind]);

  useEffect(() => {
    if (active && fitRef.current && termRef.current) {
      const id = requestAnimationFrame(() => {
        try {
          fitRef.current?.fit();
          termRef.current?.focus();
          if (termRef.current && termRef.current.cols > 0 && termRef.current.rows > 0) {
            onDimsChangeRef.current?.(sessionId, termRef.current.cols, termRef.current.rows);
            void nativeBridge
              .termResize(sessionId, termRef.current.cols, termRef.current.rows)
              .catch(() => {});
          }
        } catch {
          // ignore
        }
      });
      return () => cancelAnimationFrame(id);
    }
    return undefined;
  }, [active, sessionId, heightStyle]);

  return (
    <div
      onClick={() => termRef.current?.focus()}
      onMouseUp={() => {
        if (rightClickDirectPasteRef.current && termRef.current?.hasSelection()) {
          const cleaned = cleanCopiedSelection(termRef.current.getSelection());
          if (cleaned && navigator.clipboard?.writeText) {
            void navigator.clipboard.writeText(cleaned).catch(() => {});
            onCopyNoticeRef.current(cleaned);
          }
        }
      }}
      onContextMenu={(ev) => {
        ev.preventDefault();
        if (rightClickDirectPasteRef.current && !ev.shiftKey) {
          const term = termRef.current;
          if (term?.hasSelection()) {
            const cleaned = cleanCopiedSelection(term.getSelection());
            if (cleaned && navigator.clipboard?.writeText) {
              void navigator.clipboard.writeText(cleaned).catch(() => {});
              term.clearSelection();
              onCopyNoticeRef.current(cleaned);
            }
            return;
          }
          if (navigator.clipboard?.readText) {
            void navigator.clipboard
              .readText()
              .then((txt) => {
                if (txt) onPasteTextRef.current(sessionId, txt);
              })
              .catch(() => {});
          }
          return;
        }
        onContextMenuRef.current(sessionId, ev.clientX, ev.clientY);
      }}
      style={{
        display: active ? 'block' : 'none',
        width: '100%',
        height: heightStyle,
        background: activeTheme.bg,
        borderRadius: 10,
        padding: '10px 12px',
        boxSizing: 'border-box',
        overflow: 'hidden',
        cursor: 'text',
      }}
    >
      <div ref={hostRef} style={{ width: '100%', height: '100%' }} />
    </div>
  );
};

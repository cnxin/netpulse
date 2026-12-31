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
  rectSortingStrategy,
  sortableKeyboardCoordinates,
  useSortable,
} from '@dnd-kit/sortable';
import { restrictToHorizontalAxis } from '@dnd-kit/modifiers';
import { CSS } from '@dnd-kit/utilities';
import {
  Activity,
  Bell,
  Bookmark,
  Check,
  ChevronDown,
  ChevronLeft,
  ChevronUp,
  Columns2,
  Compass,
  Copy,
  Cpu,
  Download,
  Edit3,
  ExternalLink,
  FileCode2,
  FilePenLine,
  Folder,
  FolderOpen,
  FolderPlus,
  GripVertical,
  HardDrive,
  Home,
  KeyRound,
  LayoutGrid,
  Lock,
  Maximize2,
  Minimize2,
  Moon,
  MoreHorizontal,
  Network,
  Palette,
  PanelLeft,
  Plus,
  Radio,
  RefreshCw,
  RotateCcw,
  Save,
  Search,
  Send,
  Sun,
  Terminal as TerminalIcon,
  Trash2,
  Upload,
  Usb,
  Waypoints,
  X,
} from 'lucide-react';
import {
  isMobileNative,
  isTauriNative,
  nativeBridge,
  type LinuxStatsSnapshot,
  type SerialPortRow,
  type SftpFileEntry,
  type SshConfigHost,
  type SshTunnelInfo,
  type TermCharset,
  type TermOpenRequest,
} from '../../services/nativeBridge';
import { Banner, PageHeader, Pill } from '../../components/ui';
import { copyText } from '../../utils/format';
import { useApp } from '../../context/AppContext';
import { useTabScope } from '../../context/TabScopeContext';
import {
  XtermPane,
  type SearchMatch,
  type XtermPaneApi,
} from '../../components/terminal/XtermPane';
import {
  AddQuickButtonModal,
  BroadcastConfirmModal,
  HighlightRulesModal,
  LogModal,
  PasteConfirmModal,
  ProfileImportModal,
  SlowPasteModal,
  SnapshotCaptureModal,
  TofuConfirmModal,
} from '../../components/terminal/TerminalModals';
import {
  analyzePasteText,
  consumeTerminalScriptHandoff,
  DEFAULT_QUICK_BUTTONS,
  defaultBackspaceAsBsForProtocol,
  formatForDirectPaste,
  formatQuickCommandForEditor,
  formatTimestampedLog,
  isDangerousCommand,
  lineEndingToEol,
  parseQuickButtonSteps,
  saveTerminalSnapshotToAssets,
  stripAnsi,
  writeDiffHandoff,
  writeEditorHandoff,
  type HighlightRule,
  type LineEndingMode,
  type PastePlan,
  type QuickButton,
} from '../../utils/terminalHelpers';
import {
  CRT_NETWORK_HIGHLIGHT_RULES,
  getPresetRules,
  HIGHLIGHT_PRESET_META,
  type HighlightPresetId,
  type TerminalThemeId,
} from '../../utils/terminalThemes';
import {
  buildHybridCompletions,
  clampSplitRatio,
  getTabColorMeta,
  loadLastWorkspaceSnapshot,
  loadWorkspaceTemplates,
  reconcilePaneSlots,
  saveLastWorkspaceSnapshot,
  saveWorkspaceTemplates,
  swapPaneInDirection,
  TAB_COLOR_TAGS,
  type LastWorkspaceSnapshot,
  type SavedWorkspaceSlot,
  type SplitLayoutMode,
  type TabColorTag,
  type TerminalChunkSignals,
  type WorkspaceLayoutTemplate,
} from '../../utils/terminalWorkspace';
import { consumeVaultTerminalConnect } from '../../utils/vaultMemoryHandoff';
import {
  classifyNeighborDevice,
  detectHostnameFromText,
  detectVendorFromText,
  getNeighborQueryCommands,
  parseNeighborText,
  stageTopologyHandoff,
  type NeighborRecord,
  type TopoVendor,
} from '../../utils/topologyEngine';

type Proto = 'ssh' | 'telnet' | 'serial' | 'local';

interface SavedProfile {
  id: string;
  name: string;
  group: string;
  protocol: Proto;
  host?: string;
  port?: number;
  username?: string;
  serialPort?: string;
  baudRate?: number;
  dataBits?: 5 | 6 | 7 | 8;
  parity?: 'none' | 'odd' | 'even';
  stopBits?: 1 | 2;
  flowControl?: 'none' | 'software' | 'hardware';
  charset?: TermCharset;
  antiIdleSec?: number;
  colorTag?: TabColorTag;
}

const SortableProfileChip: React.FC<{
  profile: SavedProfile;
  onApply: () => void;
  onDelete: () => void;
}> = ({ profile: p, onApply, onDelete }) => {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id: p.id });
  return (
    <span
      ref={setNodeRef}
      className="chip"
      title="按住可拖拽排序，点击一键填充连接参数"
      style={{
        display: 'inline-flex',
        alignItems: 'center',
        gap: 5,
        paddingRight: 6,
        opacity: isDragging ? 0.5 : 1,
        borderColor: isDragging ? 'var(--accent)' : undefined,
        transform: CSS.Translate.toString(transform),
        transition,
        touchAction: 'none',
      }}
      {...attributes}
      {...listeners}
    >
      <GripVertical size={11} style={{ color: 'var(--muted)', flexShrink: 0, cursor: 'grab' }} />
      <button
        type="button"
        style={{
          background: 'none',
          border: 0,
          color: 'inherit',
          cursor: 'pointer',
          font: 'inherit',
          padding: 0,
        }}
        onClick={() => {
          if (!isDragging) onApply();
        }}
      >
        <strong style={{ textTransform: 'uppercase', marginRight: 4, fontSize: 10 }}>
          {p.protocol}
        </strong>
        {p.name}
      </button>
      <button
        type="button"
        aria-label="删除模板"
        onPointerDown={(e) => e.stopPropagation()}
        style={{
          background: 'none',
          border: 0,
          color: 'var(--muted)',
          cursor: 'pointer',
          padding: 0,
          display: 'flex',
        }}
        onClick={onDelete}
      >
        <X size={12} />
      </button>
    </span>
  );
};

const SortableQuickBtnChip: React.FC<{
  btn: QuickButton;
  displayLabel: string;
  dangerous: boolean;
  flashed: boolean;
  isCustom: boolean;
  quickBtnDirectSend: boolean;
  onTrigger: () => void;
  onDelete: () => void;
}> = ({ btn, displayLabel, dangerous, flashed, isCustom, quickBtnDirectSend, onTrigger, onDelete }) => {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id: btn.id });
  return (
    <span
      ref={setNodeRef}
      style={{
        display: 'inline-flex',
        alignItems: 'center',
        gap: 4,
        height: 28,
        padding: isCustom ? '0 6px 0 8px' : '0 9px 0 7px',
        borderRadius: 6,
        fontSize: 12,
        fontWeight: 500,
        flexShrink: 0,
        opacity: isDragging ? 0.5 : 1,
        transform: CSS.Translate.toString(transform),
        transition,
        touchAction: 'none',
        cursor: isDragging ? 'grabbing' : 'grab',
        background: flashed ? 'var(--ok-soft)' : 'var(--surface)',
        border: `1px solid ${
          isDragging
            ? 'var(--accent)'
            : flashed
              ? 'var(--ok)'
              : dangerous
                ? 'var(--warn)'
                : 'var(--border)'
        }`,
        color: flashed
          ? 'var(--ok)'
          : dangerous
            ? 'var(--warn)'
            : 'var(--ink)',
      }}
      title={`${btn.group} · ${!quickBtnDirectSend || dangerous ? '点击先填入命令行' : '点击直接发送'} · 按住可左右拖拽排序\n${btn.command}`}
      {...attributes}
      {...listeners}
    >
      <GripVertical size={11} style={{ color: 'var(--muted)', opacity: 0.7, flexShrink: 0 }} />
      <button
        type="button"
        style={{
          background: 'none',
          border: 0,
          color: 'inherit',
          cursor: 'pointer',
          font: 'inherit',
          padding: 0,
          display: 'inline-flex',
          alignItems: 'center',
          gap: 4,
        }}
        onClick={() => {
          if (!isDragging) onTrigger();
        }}
      >
        {flashed && <Check size={12} />}
        {flashed ? '已填入' : displayLabel}
      </button>
      {isCustom && (
        <button
          type="button"
          aria-label="删除自定义按钮"
          onPointerDown={(e) => e.stopPropagation()}
          style={{
            background: 'none',
            border: 0,
            color: 'var(--muted)',
            cursor: 'pointer',
            padding: 0,
            display: 'flex',
          }}
          onClick={onDelete}
        >
          <X size={11} />
        </button>
      )}
    </span>
  );
};

interface KnownHostEntry {
  endpoint: string;
  keyType: string;
  fingerprint: string;
  updatedAt: string;
}

interface LiveTab {
  sessionId: string;
  protocol: Proto;
  title: string;
  hostLabel: string;
  sftpSupported: boolean;
  hostFingerprint: string | null;
  status: 'open' | 'closed';
  closedReason?: string;
  charset: TermCharset;
  lineEnding: LineEndingMode;
  backspaceAsBs: boolean;
  localEcho: boolean;
  highlightEnabled: boolean;
  timestampsEnabled: boolean;
  hexMode: boolean;
  recordingPath: string | null;
  dims: { cols: number; rows: number };
  commandHistory: string[];
  colorTag: TabColorTag;
  cwd?: string | null;
  unread?: boolean;
  attentionMsg?: string | null;
  /** Kept strictly in memory for one-click reconnect; never persisted. */
  connectReq: TermOpenRequest;
}

const PROFILE_STORAGE_KEY = 'netpulse.terminal.profiles.v2';
const LEGACY_PROFILE_KEY = 'netpulse.terminal.profiles.v1';
const KNOWN_HOSTS_KEY = 'netpulse.terminal.known_hosts.v1';
const QUICK_BUTTONS_KEY = 'netpulse.terminal.quick_buttons.v1';
const HIGHLIGHT_RULES_KEY = 'netpulse.terminal.highlight_rules.v1';
const UI_PREFS_KEY = 'netpulse.terminal.ui_prefs.v1';

const BAUD_PRESETS = [1200, 2400, 4800, 9600, 19200, 38400, 57600, 115200, 230400, 460800, 921600];

const CHARSET_OPTIONS: Array<{ value: TermCharset; label: string }> = [
  { value: 'auto', label: '自动 (UTF-8/GBK)' },
  { value: 'utf8', label: 'UTF-8' },
  { value: 'gbk', label: 'GBK' },
  { value: 'latin1', label: 'Latin-1' },
];

function sanitizeProfile(raw: Partial<SavedProfile>): SavedProfile | null {
  if (!raw || !raw.name) return null;
  const proto: Proto =
    raw.protocol === 'telnet' || raw.protocol === 'serial' || raw.protocol === 'local'
      ? raw.protocol
      : 'ssh';
  return {
    id: String(raw.id || `p-${Date.now()}-${Math.random().toString(36).slice(2, 6)}`),
    name: String(raw.name),
    group: String(raw.group || '默认分组'),
    protocol: proto,
    host: raw.host ? String(raw.host) : undefined,
    port: typeof raw.port === 'number' && Number.isFinite(raw.port) ? raw.port : undefined,
    username: raw.username ? String(raw.username) : undefined,
    serialPort: raw.serialPort ? String(raw.serialPort) : undefined,
    baudRate: typeof raw.baudRate === 'number' ? raw.baudRate : undefined,
    dataBits: raw.dataBits === 5 || raw.dataBits === 6 || raw.dataBits === 7 || raw.dataBits === 8 ? raw.dataBits : undefined,
    parity: raw.parity === 'odd' || raw.parity === 'even' ? raw.parity : raw.parity === 'none' ? 'none' : undefined,
    stopBits: raw.stopBits === 2 ? 2 : raw.stopBits === 1 ? 1 : undefined,
    flowControl:
      raw.flowControl === 'software' || raw.flowControl === 'hardware'
        ? raw.flowControl
        : raw.flowControl === 'none'
          ? 'none'
          : undefined,
    charset:
      raw.charset === 'utf8' || raw.charset === 'gbk' || raw.charset === 'latin1'
        ? raw.charset
        : 'auto',
    antiIdleSec: typeof raw.antiIdleSec === 'number' ? raw.antiIdleSec : undefined,
    colorTag:
      raw.colorTag === 'prod' ||
      raw.colorTag === 'cutover' ||
      raw.colorTag === 'staging' ||
      raw.colorTag === 'test' ||
      raw.colorTag === 'bastion'
        ? raw.colorTag
        : 'none',
  };
}

function loadProfiles(): SavedProfile[] {
  try {
    const raw = localStorage.getItem(PROFILE_STORAGE_KEY) || localStorage.getItem(LEGACY_PROFILE_KEY);
    if (!raw) return [];
    const parsed = JSON.parse(raw);
    if (!Array.isArray(parsed)) return [];
    return parsed.map((x) => sanitizeProfile(x)).filter((x): x is SavedProfile => x !== null);
  } catch {
    return [];
  }
}

function saveProfiles(list: SavedProfile[]): void {
  try {
    const clean = list.map((p) => sanitizeProfile(p)).filter((x): x is SavedProfile => x !== null);
    localStorage.setItem(PROFILE_STORAGE_KEY, JSON.stringify(clean));
  } catch {
    // ignore quota errors
  }
}

function loadKnownHosts(): Record<string, KnownHostEntry> {
  try {
    const raw = localStorage.getItem(KNOWN_HOSTS_KEY);
    if (!raw) return {};
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === 'object' ? (parsed as Record<string, KnownHostEntry>) : {};
  } catch {
    return {};
  }
}

function saveKnownHosts(map: Record<string, KnownHostEntry>): void {
  try {
    localStorage.setItem(KNOWN_HOSTS_KEY, JSON.stringify(map));
  } catch {
    // ignore
  }
}

function loadQuickButtons(): QuickButton[] {
  try {
    const raw = localStorage.getItem(QUICK_BUTTONS_KEY);
    if (!raw) return DEFAULT_QUICK_BUTTONS;
    const parsed = JSON.parse(raw);
    return Array.isArray(parsed) && parsed.length > 0 ? (parsed as QuickButton[]) : DEFAULT_QUICK_BUTTONS;
  } catch {
    return DEFAULT_QUICK_BUTTONS;
  }
}

function loadHighlightRules(preset: HighlightPresetId): HighlightRule[] {
  try {
    const raw = localStorage.getItem(HIGHLIGHT_RULES_KEY);
    if (!raw) return getPresetRules(preset);
    const parsed = JSON.parse(raw);
    if (Array.isArray(parsed) && parsed.length > 0) {
      return parsed as HighlightRule[];
    }
    return getPresetRules(preset);
  } catch {
    return CRT_NETWORK_HIGHLIGHT_RULES;
  }
}

interface UiPrefs {
  fontSize: number;
  quickBtnDirectSend: boolean;
  rightClickDirectPaste: boolean;
  cmdMultiline: boolean;
  showBottomBar: boolean;
  buttonGroup: string;
  pureVanillaMode: boolean;
  themeId: TerminalThemeId;
  highlightPreset: HighlightPresetId;
  promptAccentEnabled: boolean;
  autosuggestEnabled: boolean;
  tabLayoutMode: 'top' | 'sidebar';
  splitRatioX: number;
  splitRatioY: number;
}

const VALID_THEMES: TerminalThemeId[] = [
  'default',
  'tokyo-night',
  'dracula',
  'catppuccin',
  'one-dark',
  'crt-classic',
];
const VALID_PRESETS: HighlightPresetId[] = ['crt-network', 'omz-devops', 'classic-6', 'custom', 'off'];

function loadUiPrefs(): UiPrefs {
  const defaults: UiPrefs = {
    fontSize: 13.5,
    quickBtnDirectSend: false, // Safe default matching v2: click populates editor first!
    rightClickDirectPaste: false,
    cmdMultiline: false,
    showBottomBar: true,
    buttonGroup: 'H3C',
    pureVanillaMode: false, // Default enhanced CRT + OMZ experience with 1-click switch to Vanilla
    themeId: 'default',
    highlightPreset: 'crt-network',
    promptAccentEnabled: true,
    autosuggestEnabled: true,
    tabLayoutMode: 'top',
    splitRatioX: 50,
    splitRatioY: 50,
  };
  try {
    const raw = localStorage.getItem(UI_PREFS_KEY);
    if (!raw) return defaults;
    const p = JSON.parse(raw) as Partial<UiPrefs>;
    return {
      fontSize: typeof p.fontSize === 'number' ? Math.min(22, Math.max(10, p.fontSize)) : 13.5,
      quickBtnDirectSend: p.quickBtnDirectSend === true,
      rightClickDirectPaste: p.rightClickDirectPaste === true,
      cmdMultiline: p.cmdMultiline === true,
      showBottomBar: p.showBottomBar !== false,
      buttonGroup: typeof p.buttonGroup === 'string' && p.buttonGroup.trim() ? p.buttonGroup : 'H3C',
      pureVanillaMode: p.pureVanillaMode === true,
      themeId: p.themeId && VALID_THEMES.includes(p.themeId) ? p.themeId : 'default',
      highlightPreset:
        p.highlightPreset && VALID_PRESETS.includes(p.highlightPreset)
          ? p.highlightPreset
          : 'crt-network',
      promptAccentEnabled: p.promptAccentEnabled !== false,
      autosuggestEnabled: p.autosuggestEnabled !== false,
      tabLayoutMode: p.tabLayoutMode === 'sidebar' ? 'sidebar' : 'top',
      splitRatioX: clampSplitRatio(typeof p.splitRatioX === 'number' ? p.splitRatioX : 50),
      splitRatioY: clampSplitRatio(typeof p.splitRatioY === 'number' ? p.splitRatioY : 50),
    };
  } catch {
    return defaults;
  }
}

function formatBytes(n: number): string {
  if (n < 1024) return `${n} B`;
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KB`;
  return `${(n / (1024 * 1024)).toFixed(2)} MB`;
}

function parentPath(p: string): string {
  const clean = p.replace(/\/+$/, '');
  if (!clean || clean === '.' || clean === '/') return '/';
  const idx = clean.lastIndexOf('/');
  if (idx <= 0) return '/';
  return clean.slice(0, idx);
}

function joinRemote(base: string, name: string): string {
  if (!base || base === '.') return name;
  return base.endsWith('/') ? `${base}${name}` : `${base}/${name}`;
}

function readFileAsBase64(file: File): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => {
      const res = typeof reader.result === 'string' ? reader.result : '';
      const idx = res.indexOf(',');
      resolve(idx >= 0 ? res.slice(idx + 1) : res);
    };
    reader.onerror = () => reject(new Error('读取本地文件失败'));
    reader.readAsDataURL(file);
  });
}

function sleep(ms: number): Promise<void> {
  return new Promise((r) => setTimeout(r, ms));
}

export interface TerminalPageProps {
  standalone?: boolean;
  initialAttachSessionId?: string | null;
  isActiveOverride?: boolean;
}

export const TerminalPage: React.FC<TerminalPageProps> = ({
  standalone = false,
  initialAttachSessionId = null,
  isActiveOverride,
}) => {
  const native = isTauriNative();
  const mobileNative = isMobileNative();
  const { toast, navigate, route, setTabActivity, setTerminalActivity, theme, toggleTheme } = useApp();
  const tabScope = useTabScope();
  const isPageVisible =
    isActiveOverride !== undefined
      ? isActiveOverride
      : standalone
        ? true
        : tabScope
          ? tabScope.isActive
          : route.path === '/tools/terminal';
  const isPageVisibleRef = useRef(isPageVisible);
  isPageVisibleRef.current = isPageVisible;
  const setTabActivityStable = tabScope?.setActivity;
  const reportTabActivity = useCallback(
    (act: Parameters<typeof setTabActivity>[1]) => {
      if (standalone) return;
      setTerminalActivity(act);
      if (setTabActivityStable) setTabActivityStable(act);
      else setTabActivity('/tools/terminal', act);
    },
    [standalone, setTerminalActivity, setTabActivityStable, setTabActivity],
  );
  const reportTabActivityRef = useRef(reportTabActivity);
  reportTabActivityRef.current = reportTabActivity;
  const [hasUnreadOutput, setHasUnreadOutput] = useState(false);

  // Persisted preferences
  const initialPrefs = useMemo(() => loadUiPrefs(), []);
  const [fontSize, setFontSize] = useState(initialPrefs.fontSize);
  const [quickBtnDirectSend, setQuickBtnDirectSend] = useState(initialPrefs.quickBtnDirectSend);
  const [rightClickDirectPaste, setRightClickDirectPaste] = useState(initialPrefs.rightClickDirectPaste);
  const [cmdMultiline, setCmdMultiline] = useState(initialPrefs.cmdMultiline);
  const [showBottomBar, setShowBottomBar] = useState(initialPrefs.showBottomBar);
  const [buttonGroup, setButtonGroup] = useState(initialPrefs.buttonGroup);
  const [pureVanillaMode, setPureVanillaMode] = useState(initialPrefs.pureVanillaMode);
  const [themeId, setThemeId] = useState<TerminalThemeId>(initialPrefs.themeId);
  const [highlightPreset, setHighlightPreset] = useState<HighlightPresetId>(
    initialPrefs.highlightPreset,
  );
  const [promptAccentEnabled, setPromptAccentEnabled] = useState(initialPrefs.promptAccentEnabled);
  const [autosuggestEnabled, setAutosuggestEnabled] = useState(initialPrefs.autosuggestEnabled);
  const [tabLayoutMode, setTabLayoutMode] = useState<'top' | 'sidebar'>(initialPrefs.tabLayoutMode);
  const [splitRatioX, setSplitRatioX] = useState<number>(initialPrefs.splitRatioX);
  const [splitRatioY, setSplitRatioY] = useState<number>(initialPrefs.splitRatioY);

  useEffect(() => {
    try {
      localStorage.setItem(
        UI_PREFS_KEY,
        JSON.stringify({
          fontSize,
          quickBtnDirectSend,
          rightClickDirectPaste,
          cmdMultiline,
          showBottomBar,
          buttonGroup,
          pureVanillaMode,
          themeId,
          highlightPreset,
          promptAccentEnabled,
          autosuggestEnabled,
          tabLayoutMode,
          splitRatioX,
          splitRatioY,
        }),
      );
    } catch {
      // ignore
    }
  }, [
    fontSize,
    quickBtnDirectSend,
    rightClickDirectPaste,
    cmdMultiline,
    showBottomBar,
    buttonGroup,
    pureVanillaMode,
    themeId,
    highlightPreset,
    promptAccentEnabled,
    autosuggestEnabled,
    tabLayoutMode,
    splitRatioX,
    splitRatioY,
  ]);

  // Connection form state (credentials stay in React state only, never persisted)
  const [protocol, setProtocol] = useState<Proto>('ssh');
  const [host, setHost] = useState('192.168.1.1');
  const [port, setPort] = useState('22');
  const [username, setUsername] = useState('admin');
  const [authMode, setAuthMode] = useState<'password' | 'key'>('password');
  const [password, setPassword] = useState('');
  const [privateKeyPem, setPrivateKeyPem] = useState('');
  const [keyPassphrase, setKeyPassphrase] = useState('');
  // Optional SSH ProxyJump bastion (all credentials in-memory only)
  const [showJumpBox, setShowJumpBox] = useState(false);
  const [jumpHost, setJumpHost] = useState('');
  const [jumpPort, setJumpPort] = useState('22');
  const [jumpUsername, setJumpUsername] = useState('');
  const [jumpPassword, setJumpPassword] = useState('');
  const [serialPorts, setSerialPorts] = useState<SerialPortRow[]>([]);
  const [serialPort, setSerialPort] = useState('');
  const [baudRate, setBaudRate] = useState(9600);
  const [customBaud, setCustomBaud] = useState('');
  const [dataBits, setDataBits] = useState<5 | 6 | 7 | 8>(8);
  const [parity, setParity] = useState<'none' | 'odd' | 'even'>('none');
  const [stopBits, setStopBits] = useState<1 | 2>(1);
  const [flowControl, setFlowControl] = useState<'none' | 'software' | 'hardware'>('none');
  const [localShell, setLocalShell] = useState('');
  const [connectCharset, setConnectCharset] = useState<TermCharset>('auto');
  const [antiIdleSec, setAntiIdleSec] = useState(30);
  const [profileName, setProfileName] = useState('');
  const [profileGroup, setProfileGroup] = useState('默认分组');
  const [profileGroupFilter, setProfileGroupFilter] = useState('全部');
  const [connectColorTag, setConnectColorTag] = useState<TabColorTag>('none');
  const [hostSearch, setHostSearch] = useState('');
  const [sshConfigHosts, setSshConfigHosts] = useState<SshConfigHost[]>([]);
  const [sshConfigIdentityHint, setSshConfigIdentityHint] = useState<string | null>(null);
  const [profiles, setProfiles] = useState<SavedProfile[]>(() => loadProfiles());
  const [knownHosts, setKnownHosts] = useState<Record<string, KnownHostEntry>>(() => loadKnownHosts());
  const [workspaceTemplates, setWorkspaceTemplates] = useState<WorkspaceLayoutTemplate[]>(() =>
    loadWorkspaceTemplates(),
  );
  const [lastWorkspaceSnap, setLastWorkspaceSnap] = useState<LastWorkspaceSnapshot | null>(() =>
    standalone ? null : loadLastWorkspaceSnapshot(),
  );
  const [pendingRestoreSlots, setPendingRestoreSlots] = useState<SavedWorkspaceSlot[]>([]);

  const [connecting, setConnecting] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [showConnectForm, setShowConnectForm] = useState(true);

  useEffect(() => {
    if (!isPageVisible) return;
    const vc = consumeVaultTerminalConnect();
    if (vc) {
      setProtocol(vc.protocol);
      setHost(vc.host);
      setPort(String(vc.port));
      setUsername(vc.username);
      setProfileName(vc.title);
      if (vc.privateKeyPem) {
        setAuthMode('key');
        setPrivateKeyPem(vc.privateKeyPem);
        setKeyPassphrase(vc.secret || '');
        setPassword('');
      } else {
        setAuthMode('password');
        setPassword(vc.secret || '');
        setPrivateKeyPem('');
      }
      setShowConnectForm(true);
      toast(`已从加密凭据库填充「${vc.title}」（仅存当前内存），点击连接即可`);
    }
    const sc = consumeTerminalScriptHandoff();
    if (sc && sc.script.trim()) {
      setCmdText(sc.script);
      setShowBottomBar(true);
      toast(`已载入「${sc.label}」脚本至底部命令区，连接设备后可安全逐行慢发`);
    }
    if (route.path === '/tools/terminal' && route.query.trim()) {
      setHost(route.query.trim());
      setShowConnectForm(true);
    }
  }, [isPageVisible, route.path, route.query, toast]);

  // Live sessions & multi-pane split layout modes (Pebrel-inspired)
  const [tabs, setTabs] = useState<LiveTab[]>([]);
  const [activeId, setActiveId] = useState<string | null>(null);
  const activeIdRef = useRef<string | null>(null);
  activeIdRef.current = activeId;
  const [splitLayout, setSplitLayout] = useState<SplitLayoutMode>('single');
  const [paneSlots, setPaneSlots] = useState<string[]>([]);
  const [paneZoomed, setPaneZoomed] = useState(false);
  const [zenMode, setZenMode] = useState(false);
  const splitViewportRef = useRef<HTMLDivElement | null>(null);

  // Bottom command editor & quick buttons
  const [cmdText, setCmdText] = useState('');
  const [cmdHistoryIdx, setCmdHistoryIdx] = useState(-1);
  const [cmdDraftBackup, setCmdDraftBackup] = useState('');
  const cmdInputRef = useRef<HTMLInputElement | HTMLTextAreaElement | null>(null);
  const [quickButtons, setQuickButtons] = useState<QuickButton[]>(() => loadQuickButtons());
  const [flashedBtnId, setFlashedBtnId] = useState<string | null>(null);

  const termDndSensors = useSensors(
    useSensor(PointerSensor, { activationConstraint: { distance: 6 } }),
    useSensor(KeyboardSensor, { coordinateGetter: sortableKeyboardCoordinates }),
  );

  const handleProfileDragEnd = (ev: DragEndEvent) => {
    const { active, over } = ev;
    if (!over || active.id === over.id) return;
    setProfiles((prev) => {
      const oldIdx = prev.findIndex((p) => p.id === String(active.id));
      const newIdx = prev.findIndex((p) => p.id === String(over.id));
      if (oldIdx < 0 || newIdx < 0) return prev;
      const next = arrayMove(prev, oldIdx, newIdx);
      saveProfiles(next);
      return next;
    });
  };

  const handleQuickBtnDragEnd = (ev: DragEndEvent) => {
    const { active, over } = ev;
    if (!over || active.id === over.id) return;
    setQuickButtons((prev) => {
      const oldIdx = prev.findIndex((b) => b.id === String(active.id));
      const newIdx = prev.findIndex((b) => b.id === String(over.id));
      if (oldIdx < 0 || newIdx < 0) return prev;
      const next = arrayMove(prev, oldIdx, newIdx);
      try {
        localStorage.setItem(QUICK_BUTTONS_KEY, JSON.stringify(next));
      } catch {
        // ignore
      }
      return next;
    });
  };

  // Highlight rules
  const [highlightRules, setHighlightRules] = useState<HighlightRule[]>(() =>
    loadHighlightRules(initialPrefs.highlightPreset),
  );

  // Buffer search
  const [showSearch, setShowSearch] = useState(false);
  const [searchQuery, setSearchQuery] = useState('');
  const [searchMatches, setSearchMatches] = useState<SearchMatch[]>([]);
  const [searchIdx, setSearchIdx] = useState(0);
  const searchInputRef = useRef<HTMLInputElement | null>(null);

  // Multi-tab broadcast
  const [showBroadcast, setShowBroadcast] = useState(false);
  const [broadcastInput, setBroadcastInput] = useState('');
  const [broadcastSelectedIds, setBroadcastSelectedIds] = useState<string[]>([]);
  const [broadcastConfirm, setBroadcastConfirm] = useState<{
    command: string;
    targets: Array<{ sessionId: string; title: string }>;
  } | null>(null);

  // Slow-paste runtime
  const [slowPasteState, setSlowPasteState] = useState<{
    sessionId: string;
    sent: number;
    total: number;
  } | null>(null);
  const slowPasteCancelRef = useRef(false);

  // Menus & Modals
  const [moreMenuOpen, setMoreMenuOpen] = useState(false);
  const moreMenuRef = useRef<HTMLDivElement | null>(null);
  const [ctxMenu, setCtxMenu] = useState<{ sessionId: string; x: number; y: number } | null>(null);
  const [pasteModal, setPasteModal] = useState<{ sessionId: string; plan: PastePlan } | null>(null);
  const [slowPasteModalText, setSlowPasteModalText] = useState<string | null>(null);
  const [logModalMode, setLogModalMode] = useState<'export' | 'record' | null>(null);
  const [highlightModalOpen, setHighlightModalOpen] = useState(false);
  const [snapshotModalData, setSnapshotModalData] = useState<{
    device: string;
    host: string;
    content: string;
  } | null>(null);
  const [addQuickBtnOpen, setAddQuickBtnOpen] = useState(false);
  const [importProfileOpen, setImportProfileOpen] = useState(false);
  const [tofuPrompt, setTofuPrompt] = useState<{
    kind: 'unknown' | 'mismatch';
    endpoint: string;
    keyType: string;
    fingerprint: string;
    expectedFingerprint?: string;
    pendingReq: TermOpenRequest;
    replaceSessionId?: string;
  } | null>(null);

  // SFTP drawer state
  const [sftpOpen, setSftpOpen] = useState(false);

  // SSH Port Forwarding Tunnels (-L / -D) modal state
  const [tunnelModalOpen, setTunnelModalOpen] = useState(false);
  const [tunnels, setTunnels] = useState<SshTunnelInfo[]>([]);
  const [tunKind, setTunKind] = useState<'local' | 'socks5'>('local');
  const [tunLocalBind, setTunLocalBind] = useState('127.0.0.1');
  const [tunLocalPort, setTunLocalPort] = useState('13306');
  const [tunRemoteHost, setTunRemoteHost] = useState('127.0.0.1');
  const [tunRemotePort, setTunRemotePort] = useState('3306');
  const [tunErr, setTunErr] = useState<string | null>(null);

  // Linux Real-Time Resource Sidebar (reuses live SSH handle)
  const [linuxMonOpen, setLinuxMonOpen] = useState(false);
  const [linuxStats, setLinuxStats] = useState<LinuxStatsSnapshot | null>(null);
  const [prevLinuxStats, setPrevLinuxStats] = useState<LinuxStatsSnapshot | null>(null);
  const [linuxMonErr, setLinuxMonErr] = useState<string | null>(null);
  const [sftpPath, setSftpPath] = useState('.');
  const [sftpEntries, setSftpEntries] = useState<SftpFileEntry[]>([]);
  const [sftpLoading, setSftpLoading] = useState(false);
  const [sftpErr, setSftpErr] = useState<string | null>(null);
  const [editingFile, setEditingFile] = useState<{ path: string; content: string } | null>(null);
  const [sftpBackupBak, setSftpBackupBak] = useState(true);
  const [sftpSaving, setSftpSaving] = useState(false);
  const [newDirName, setNewDirName] = useState('');
  const [sftpAction, setSftpAction] = useState<
    | { kind: 'rename'; entry: SftpFileEntry; value: string }
    | { kind: 'chmod'; entry: SftpFileEntry; value: string }
    | null
  >(null);

  // Terminal handle registry + pending data queue for chunks arriving before Xterm mounts
  const termApisRef = useRef<Map<string, XtermPaneApi>>(new Map());
  const pendingBufRef = useRef<Map<string, string>>(new Map());
  const openSessionsRef = useRef<Set<string>>(new Set());
  const subIdsRef = useRef<Map<string, number>>(new Map());
  const attachedExternalRef = useRef<Set<string>>(new Set());

  // Neighbor Discovery (LLDP / CDP) modal state
  const [neighborModalOpen, setNeighborModalOpen] = useState(false);
  const [neighborVendor, setNeighborVendor] = useState<TopoVendor | 'auto'>('auto');
  const [neighborLocalDevice, setNeighborLocalDevice] = useState('');
  const [neighborBusy, setNeighborBusy] = useState(false);
  const [neighborRecords, setNeighborRecords] = useState<NeighborRecord[]>([]);
  const [neighborSelectedKeys, setNeighborSelectedKeys] = useState<Set<string>>(() => new Set());
  const [neighborHideEndpoints, setNeighborHideEndpoints] = useState(false);
  const [neighborFilterKw, setNeighborFilterKw] = useState('');
  const [neighborWarnings, setNeighborWarnings] = useState<string[]>([]);
  const neighborCaptureRef = useRef<{
    sessionId: string | null;
    buf: string;
    lastChunkAt: number;
    pagesSent: number;
  }>({ sessionId: null, buf: '', lastChunkAt: 0, pagesSent: 0 });

  const activeTab = tabs.find((t) => t.sessionId === activeId) ?? null;
  const effectiveSlots = useMemo(
    () =>
      reconcilePaneSlots(
        splitLayout,
        paneSlots,
        tabs.map((t) => t.sessionId),
        activeId,
      ),
    [splitLayout, paneSlots, tabs, activeId],
  );
  const sideDrawerActive = Boolean((sftpOpen || linuxMonOpen) && activeTab?.sftpSupported);
  const effectiveSplitLayout: SplitLayoutMode =
    sideDrawerActive || paneZoomed || tabs.length < 2 ? 'single' : splitLayout;

  const updateTab = useCallback((sessionId: string, updater: (t: LiveTab) => LiveTab) => {
    setTabs((prev) => prev.map((t) => (t.sessionId === sessionId ? updater(t) : t)));
  }, []);

  const selectTab = useCallback(
    (sessionId: string) => {
      setActiveId(sessionId);
      setTabs((prev) =>
        prev.map((t) =>
          t.sessionId === sessionId && (t.unread || t.attentionMsg)
            ? { ...t, unread: false, attentionMsg: null }
            : t,
        ),
      );
      const target = tabs.find((t) => t.sessionId === sessionId);
      if (target && !target.sftpSupported) {
        setSftpOpen(false);
        setLinuxMonOpen(false);
        setEditingFile(null);
      }
      if (splitLayout !== 'single' && !effectiveSlots.includes(sessionId)) {
        setPaneSlots((prev) => {
          const base = reconcilePaneSlots(
            splitLayout,
            prev,
            tabs.map((t) => t.sessionId),
            activeId,
          );
          if (base.length === 0) return [sessionId];
          const copy = [...base];
          copy[0] = sessionId;
          return copy;
        });
      }
    },
    [tabs, splitLayout, effectiveSlots, activeId],
  );

  const handleTerminalSignals = useCallback(
    (sessionId: string, sig: TerminalChunkSignals) => {
      setTabs((prev) =>
        prev.map((t) => {
          if (t.sessionId !== sessionId) return t;
          const isBackground = sessionId !== activeIdRef.current || !isPageVisibleRef.current;
          const nextCwd = sig.cwd ?? t.cwd ?? null;
          const nextAttention =
            isBackground && (sig.attentionMessage || sig.hasBell)
              ? sig.attentionMessage || '后台任务提醒'
              : t.attentionMsg ?? null;
          const nextUnread = isBackground && (sig.attentionMessage || sig.hasBell) ? true : t.unread;
          if (nextCwd === t.cwd && nextAttention === t.attentionMsg && nextUnread === t.unread) {
            return t;
          }
          return { ...t, cwd: nextCwd, attentionMsg: nextAttention, unread: nextUnread };
        }),
      );
      if (
        (sig.attentionMessage || sig.hasBell) &&
        sessionId !== activeIdRef.current &&
        isPageVisibleRef.current
      ) {
        const tabTitle = tabs.find((t) => t.sessionId === sessionId)?.title ?? '后台会话';
        toast(`🔔 ${tabTitle}：${sig.attentionMessage || '收到终端提醒'}`);
      }
    },
    [tabs, toast],
  );

  const handleSwapPane = useCallback(
    (dir: 'left' | 'right' | 'up' | 'down') => {
      if (effectiveSplitLayout === 'single' || !activeId) return;
      const swapped = swapPaneInDirection(effectiveSplitLayout, effectiveSlots, activeId, dir);
      if (swapped !== effectiveSlots) {
        setPaneSlots(swapped);
        toast('已交换分屏窗格位置');
        requestAnimationFrame(() => {
          for (const sid of swapped) termApisRef.current.get(sid)?.fit();
        });
      }
    },
    [effectiveSplitLayout, effectiveSlots, activeId, toast],
  );

  const startSplitDrag = useCallback(
    (axis: 'x' | 'y', ev: React.PointerEvent<HTMLDivElement>) => {
      ev.preventDefault();
      const container = splitViewportRef.current;
      if (!container) return;
      const rect = container.getBoundingClientRect();
      const onMove = (me: PointerEvent) => {
        if (axis === 'x' && rect.width > 120) {
          const pct = ((me.clientX - rect.left) / rect.width) * 100;
          setSplitRatioX(clampSplitRatio(pct));
        } else if (axis === 'y' && rect.height > 120) {
          const pct = ((me.clientY - rect.top) / rect.height) * 100;
          setSplitRatioY(clampSplitRatio(pct));
        }
      };
      const onUp = () => {
        window.removeEventListener('pointermove', onMove);
        window.removeEventListener('pointerup', onUp);
        requestAnimationFrame(() => {
          for (const sid of effectiveSlots) termApisRef.current.get(sid)?.fit();
        });
      };
      window.addEventListener('pointermove', onMove);
      window.addEventListener('pointerup', onUp);
    },
    [effectiveSlots],
  );

  const refreshSshConfig = useCallback(async () => {
    if (!native || mobileNative) return;
    try {
      const list = await nativeBridge.termListSshConfig();
      setSshConfigHosts(list);
    } catch {
      // ignore when ~/.ssh/config is absent
    }
  }, [native, mobileNative]);

  useEffect(() => {
    if (!native || mobileNative) return;
    void refreshSshConfig();
  }, [native, mobileNative, refreshSshConfig]);

  // Persist non-secret workspace layout snapshot for crash-safe restore on next launch
  useEffect(() => {
    if (standalone || tabs.length === 0) return;
    saveLastWorkspaceSnapshot({
      layoutMode: splitLayout,
      splitRatioX,
      splitRatioY,
      tabLayoutMode,
      slots: tabs.map((t) => ({
        protocol: t.protocol,
        title: t.title,
        host: t.connectReq.host,
        port: t.connectReq.port,
        username: t.connectReq.username,
        serialPort: t.connectReq.serialPort,
        baudRate: t.connectReq.baudRate,
        shell: t.connectReq.shell,
        charset: t.charset,
        colorTag: t.colorTag,
      })),
      savedAt: Date.now(),
      restoreAttempts: 0,
    });
  }, [standalone, tabs, splitLayout, splitRatioX, splitRatioY, tabLayoutMode]);

  // Dismiss dropdowns on click outside / Escape (only when Terminal tab is visible)
  useEffect(() => {
    const onDown = (e: MouseEvent) => {
      if (!isPageVisibleRef.current) return;
      if (moreMenuOpen && moreMenuRef.current && !moreMenuRef.current.contains(e.target as Node)) {
        setMoreMenuOpen(false);
      }
      if (ctxMenu) setCtxMenu(null);
    };
    const onKey = (e: KeyboardEvent) => {
      if (!isPageVisibleRef.current) return;
      if (e.key === 'Escape') {
        setMoreMenuOpen(false);
        setCtxMenu(null);
        if (showSearch) setShowSearch(false);
      }
      if (e.key === 'F11' && tabs.length > 0) {
        e.preventDefault();
        setZenMode((v) => !v);
      }
    };
    window.addEventListener('mousedown', onDown);
    window.addEventListener('keydown', onKey);
    return () => {
      window.removeEventListener('mousedown', onDown);
      window.removeEventListener('keydown', onKey);
    };
  }, [moreMenuOpen, ctxMenu, showSearch, tabs.length]);

  // Refit active xterm panes & clear unread indicator when switching back to Terminal tab
  useEffect(() => {
    if (!isPageVisible) return;
    setHasUnreadOutput(false);
    const raf = window.requestAnimationFrame(() => {
      if (activeId) {
        const api = termApisRef.current.get(activeId);
        api?.fit();
        api?.focus();
      }
      if (effectiveSplitLayout !== 'single') {
        for (const sid of effectiveSlots) {
          if (sid !== activeId) termApisRef.current.get(sid)?.fit();
        }
      }
    });
    return () => window.cancelAnimationFrame(raf);
  }, [isPageVisible, activeId, effectiveSplitLayout, effectiveSlots, tabLayoutMode, splitRatioX, splitRatioY, paneZoomed]);

  // Publish live session count & unread badge to Topbar pill + Workspace tab
  useEffect(() => {
    const openCount = tabs.filter((t) => t.status === 'open').length;
    if (openCount > 0) {
      reportTabActivity({
        active: true,
        label: hasUnreadOutput ? `${openCount} · 新输出` : `${openCount} 在线`,
        tone: hasUnreadOutput ? 'accent' : 'ok',
        confirmCloseMsg: `终端尚有 ${openCount} 个活跃连接，关闭标签将断开全部会话，确定关闭吗？`,
      });
    } else {
      reportTabActivity(null);
    }
  }, [tabs, hasUnreadOutput, reportTabActivity]);

  // Keep sessions alive across route switches in main window!
  // Only detach/close when the OS window itself exits (`beforeunload`), never on React navigation.
  useEffect(() => {
    const sessions = openSessionsRef.current;
    const subIds = subIdsRef.current;
    const external = attachedExternalRef.current;
    const onUnload = () => {
      for (const sid of sessions) {
        const subId = subIds.get(sid);
        if (standalone && external.has(sid) && subId !== undefined) {
          void nativeBridge.termDetach(sid, subId).catch(() => {});
        } else {
          void nativeBridge.termClose(sid).catch(() => {});
        }
      }
    };
    window.addEventListener('beforeunload', onUnload);
    return () => {
      window.removeEventListener('beforeunload', onUnload);
      slowPasteCancelRef.current = true;
      if (standalone) {
        for (const sid of sessions) {
          const subId = subIds.get(sid);
          if (external.has(sid) && subId !== undefined) {
            void nativeBridge.termDetach(sid, subId).catch(() => {});
          }
        }
      }
    };
  }, [standalone]);

  // Unified stream handler shared by termOpen and termAttach (standalone pop-out)
  const handleStreamEvent = useCallback((ev: { event: 'data'; data: { sessionId: string; text: string } } | { event: 'closed'; data: { sessionId: string; reason: string } }) => {
    if (ev.event === 'data') {
      if (!isPageVisibleRef.current && ev.data.text.trim().length > 0) {
        setHasUnreadOutput(true);
      }
      if (ev.data.sessionId !== activeIdRef.current && ev.data.text.trim().length > 0) {
        setTabs((prev) =>
          prev.map((t) => (t.sessionId === ev.data.sessionId && !t.unread ? { ...t, unread: true } : t)),
        );
      }
      // Feed active neighbor capture buffer & auto-advance pager if needed
      const cap = neighborCaptureRef.current;
      if (cap.sessionId === ev.data.sessionId) {
        cap.buf += ev.data.text;
        cap.lastChunkAt = Date.now();
        if (cap.pagesSent < 18 && /(?:----\s*More\s*----|--\s*More\s*--|<--- More --->)/i.test(ev.data.text)) {
          cap.pagesSent += 1;
          void nativeBridge.termWrite(ev.data.sessionId, ' ').catch(() => {});
        }
      }
      const api = termApisRef.current.get(ev.data.sessionId);
      if (api) {
        api.write(ev.data.text);
      } else {
        const prev = pendingBufRef.current.get(ev.data.sessionId) ?? '';
        pendingBufRef.current.set(ev.data.sessionId, prev + ev.data.text);
      }
    } else if (ev.event === 'closed') {
      openSessionsRef.current.delete(ev.data.sessionId);
      subIdsRef.current.delete(ev.data.sessionId);
      attachedExternalRef.current.delete(ev.data.sessionId);
      const api = termApisRef.current.get(ev.data.sessionId);
      api?.write(`\r\n\x1b[33m[会话已结束：${ev.data.reason}]\x1b[0m\r\n`);
      setTabs((prev) =>
        prev.map((t) =>
          t.sessionId === ev.data.sessionId
            ? { ...t, status: 'closed', closedReason: ev.data.reason, recordingPath: null }
            : t,
        ),
      );
    }
  }, []);

  // In standalone pop-out window mode, immediately attach to the target live session with full backlog replay
  const attachedInitDoneRef = useRef(false);
  useEffect(() => {
    if (!standalone || !native || !initialAttachSessionId || attachedInitDoneRef.current) return;
    attachedInitDoneRef.current = true;
    void nativeBridge
      .termAttach(initialAttachSessionId, handleStreamEvent)
      .then((res) => {
        openSessionsRef.current.add(res.session.sessionId);
        subIdsRef.current.set(res.session.sessionId, res.subscriberId);
        attachedExternalRef.current.add(res.session.sessionId);
        if (res.backlog) {
          pendingBufRef.current.set(res.session.sessionId, res.backlog);
        }
        const attachedProto = (res.session.protocol as Proto) || 'ssh';
        const attachedTab: LiveTab = {
          sessionId: res.session.sessionId,
          protocol: attachedProto,
          title: res.session.title,
          hostLabel: res.session.hostLabel || 'remote',
          sftpSupported: res.session.sftpSupported,
          hostFingerprint: res.session.hostFingerprint,
          status: 'open',
          charset: (res.session.charset as TermCharset) || 'auto',
          lineEnding: 'cr',
          backspaceAsBs: defaultBackspaceAsBsForProtocol(attachedProto),
          localEcho: false,
          highlightEnabled: true,
          timestampsEnabled: false,
          hexMode: false,
          recordingPath: null,
          dims: { cols: res.session.cols || 110, rows: res.session.rows || 30 },
          commandHistory: [],
          colorTag: 'none',
          connectReq: {
            protocol: (res.session.protocol as Proto) || 'ssh',
            host: res.session.hostLabel,
          },
        };
        setTabs([attachedTab]);
        setActiveId(attachedTab.sessionId);
        setShowConnectForm(false);
        toast(`已无感接入在线会话：${res.session.title}`);
      })
      .catch((e) => {
        setError(`接入会话失败：${e instanceof Error ? e.message : String(e)}`);
      });
  }, [standalone, native, initialAttachSessionId, handleStreamEvent, toast]);

  const refreshSerialPorts = useCallback(async () => {
    if (!native) return;
    try {
      const list = await nativeBridge.termListSerialPorts();
      setSerialPorts(list);
      if (list.length > 0 && !serialPort) {
        setSerialPort(list[0].name);
      }
    } catch {
      // ignore
    }
  }, [native, serialPort]);

  useEffect(() => {
    if (native && protocol === 'serial') {
      void refreshSerialPorts();
    }
  }, [native, protocol, refreshSerialPorts]);

  const handleBind = useCallback((sessionId: string, api: XtermPaneApi) => {
    termApisRef.current.set(sessionId, api);
    const pending = pendingBufRef.current.get(sessionId);
    if (pending) {
      api.write(pending);
      pendingBufRef.current.delete(sessionId);
    }
  }, []);

  const handleUnbind = useCallback((sessionId: string) => {
    termApisRef.current.delete(sessionId);
  }, []);

  const handleDimsChange = useCallback(
    (sessionId: string, cols: number, rows: number) => {
      updateTab(sessionId, (t) =>
        t.dims.cols === cols && t.dims.rows === rows ? t : { ...t, dims: { cols, rows } },
      );
    },
    [updateTab],
  );

  const switchProtocol = (next: Proto) => {
    setProtocol(next);
    if (next === 'ssh') setPort('22');
    if (next === 'telnet') setPort('23');
    setError(null);
  };

  const openSessionWithReq = async (
    req: TermOpenRequest,
    opts?: { replaceSessionId?: string; trustHostOverride?: boolean; colorTag?: TabColorTag },
  ) => {
    if (!native) return;
    setConnecting(true);
    setError(null);

    const finalReq: TermOpenRequest = { ...req };
    const endpoint =
      finalReq.protocol === 'ssh'
        ? `${finalReq.host ?? ''}:${finalReq.port ?? 22}`
        : finalReq.protocol === 'telnet'
          ? `${finalReq.host ?? ''}:${finalReq.port ?? 23}`
          : finalReq.protocol === 'serial'
            ? finalReq.serialPort ?? 'serial'
            : 'local';

    if (finalReq.protocol === 'ssh') {
      const known = knownHosts[endpoint];
      if (opts?.trustHostOverride) {
        finalReq.trustNewHost = true;
      } else {
        finalReq.knownFingerprint = known?.fingerprint;
        finalReq.trustNewHost = false;
      }
    }

    try {
      const info = await nativeBridge.termOpen(finalReq, handleStreamEvent);

      // Persist newly trusted SSH fingerprint
      if (finalReq.protocol === 'ssh' && info.hostFingerprint) {
        const nextKnown = {
          ...knownHosts,
          [endpoint]: {
            endpoint,
            keyType: info.hostKeyType || 'ssh-key',
            fingerprint: info.hostFingerprint,
            updatedAt: new Date().toISOString(),
          },
        };
        setKnownHosts(nextKnown);
        saveKnownHosts(nextKnown);
      }

      openSessionsRef.current.add(info.sessionId);
      if (typeof info.subscriberId === 'number') {
        subIdsRef.current.set(info.sessionId, info.subscriberId);
      }
      const resolvedProto = (info.protocol as Proto) || (finalReq.protocol as Proto);
      const tab: LiveTab = {
        sessionId: info.sessionId,
        protocol: resolvedProto,
        title: info.title,
        hostLabel: finalReq.host || finalReq.serialPort || 'local',
        sftpSupported: info.sftpSupported,
        hostFingerprint: info.hostFingerprint,
        status: 'open',
        charset: finalReq.charset || 'auto',
        lineEnding: 'cr',
        backspaceAsBs: defaultBackspaceAsBsForProtocol(resolvedProto),
        localEcho: false,
        highlightEnabled: true,
        timestampsEnabled: false,
        hexMode: false,
        recordingPath: null,
        dims: { cols: finalReq.cols || 110, rows: finalReq.rows || 30 },
        commandHistory: [],
        colorTag: opts?.colorTag ?? connectColorTag,
        connectReq: { ...finalReq, trustNewHost: undefined },
      };

      if (opts?.replaceSessionId) {
        const oldId = opts.replaceSessionId;
        openSessionsRef.current.delete(oldId);
        pendingBufRef.current.delete(oldId);
        void nativeBridge.termClose(oldId).catch(() => {});
        setTabs((prev) =>
          prev.map((t) => (t.sessionId === oldId ? { ...tab, colorTag: t.colorTag } : t)),
        );
        if (activeId === oldId) setActiveId(info.sessionId);
        setPaneSlots((prev) => prev.map((id) => (id === oldId ? info.sessionId : id)));
      } else {
        setTabs((prev) => [...prev, tab]);
        setActiveId(info.sessionId);
      }
      setShowConnectForm(false);
      setSftpOpen(false);
      setEditingFile(null);
      toast(`已连接：${info.title}`);
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      if (msg.startsWith('TOFU_UNKNOWN|')) {
        const [, keyType, fingerprint] = msg.split('|');
        setTofuPrompt({
          kind: 'unknown',
          endpoint,
          keyType: keyType || 'ssh',
          fingerprint: fingerprint || '',
          pendingReq: finalReq,
          replaceSessionId: opts?.replaceSessionId,
        });
      } else if (msg.startsWith('TOFU_MISMATCH|')) {
        const [, keyType, fingerprint, expectedFingerprint] = msg.split('|');
        setTofuPrompt({
          kind: 'mismatch',
          endpoint,
          keyType: keyType || 'ssh',
          fingerprint: fingerprint || '',
          expectedFingerprint: expectedFingerprint || '',
          pendingReq: finalReq,
          replaceSessionId: opts?.replaceSessionId,
        });
      } else {
        setError(msg);
      }
    } finally {
      setConnecting(false);
    }
  };

  const openSession = async () => {
    const resolvedBaud = customBaud.trim() ? Number(customBaud.trim()) || baudRate : baudRate;
    const req: TermOpenRequest = {
      protocol,
      charset: connectCharset,
      antiIdleSec,
      cols: 110,
      rows: 30,
      timeoutMs: 12000,
    };

    if (protocol === 'ssh') {
      req.host = host.trim();
      req.port = Number(port) || 22;
      req.username = username.trim();
      if (authMode === 'key' && privateKeyPem.trim()) {
        req.privateKeyPem = privateKeyPem;
        if (keyPassphrase) req.keyPassphrase = keyPassphrase;
      } else {
        req.password = password;
      }
      if (jumpHost.trim()) {
        req.jumpHost = jumpHost.trim();
        req.jumpPort = Number(jumpPort) || 22;
        if (jumpUsername.trim()) req.jumpUsername = jumpUsername.trim();
        if (jumpPassword) req.jumpPassword = jumpPassword;
      }
    } else if (protocol === 'telnet') {
      req.host = host.trim();
      req.port = Number(port) || 23;
    } else if (protocol === 'serial') {
      req.serialPort = serialPort.trim();
      req.baudRate = resolvedBaud;
      req.dataBits = dataBits;
      req.parity = parity;
      req.stopBits = stopBits;
      req.flowControl = flowControl;
    } else if (protocol === 'local') {
      if (localShell.trim()) req.shell = localShell.trim();
    }

    await openSessionWithReq(req);
  };

  const reconnectTab = async (tab: LiveTab) => {
    await openSessionWithReq(tab.connectReq, { replaceSessionId: tab.sessionId });
  };

  const closeTab = async (sessionId: string) => {
    openSessionsRef.current.delete(sessionId);
    pendingBufRef.current.delete(sessionId);
    const subId = subIdsRef.current.get(sessionId);
    subIdsRef.current.delete(sessionId);
    const wasExternal = attachedExternalRef.current.delete(sessionId);
    if (standalone && wasExternal && subId !== undefined) {
      // Only detach from standalone window; keep underlying session alive if main window holds it
      void nativeBridge.termDetach(sessionId, subId).catch(() => {});
    } else {
      void nativeBridge.termClose(sessionId).catch(() => {});
    }
    setTabs((prev) => {
      const next = prev.filter((t) => t.sessionId !== sessionId);
      if (activeId === sessionId) {
        setActiveId(next.length > 0 ? next[next.length - 1].sessionId : null);
        setSftpOpen(false);
        setLinuxMonOpen(false);
        setEditingFile(null);
        if (next.length === 0) {
          setShowConnectForm(true);
          setZenMode(false);
        }
      }
      setPaneSlots((prev) => prev.filter((id) => id !== sessionId));
      if (next.length < 2) {
        setSplitLayout('single');
        setPaneZoomed(false);
      }
      return next;
    });
  };

  const putIntoCommandEditor = useCallback((text: string, focusEditor = true) => {
    const normalized = text.replace(/\r\n|\r/g, '\n');
    const isMulti = normalized.includes('\n');
    setShowBottomBar(true);
    if (isMulti) setCmdMultiline(true);
    setCmdText(normalized);
    setCmdHistoryIdx(-1);
    if (focusEditor) {
      requestAnimationFrame(() => cmdInputRef.current?.focus());
    }
  }, []);

  const runSlowPaste = useCallback(
    async (sessionId: string, text: string, lineDelayMs: number, charDelayMs: number) => {
      const tab = tabs.find((t) => t.sessionId === sessionId);
      if (!tab || tab.status !== 'open') {
        toast('当前会话未连接');
        return;
      }
      const eol = lineEndingToEol(tab.lineEnding);
      const lines = text.replace(/\r\n|\r/g, '\n').split('\n');
      slowPasteCancelRef.current = false;
      setSlowPasteState({ sessionId, sent: 0, total: lines.length });

      try {
        for (let i = 0; i < lines.length; i += 1) {
          if (slowPasteCancelRef.current || !openSessionsRef.current.has(sessionId)) break;
          const line = lines[i];
          if (charDelayMs > 0) {
            for (const ch of line) {
              if (slowPasteCancelRef.current) break;
              await nativeBridge.termWrite(sessionId, ch);
              await sleep(charDelayMs);
            }
          } else if (line.length > 0) {
            await nativeBridge.termWrite(sessionId, line);
          }
          if (i < lines.length - 1) {
            await nativeBridge.termWrite(sessionId, eol);
            setSlowPasteState({ sessionId, sent: i + 1, total: lines.length });
            if (lineDelayMs > 0) await sleep(lineDelayMs);
          } else {
            setSlowPasteState({ sessionId, sent: lines.length, total: lines.length });
          }
        }
      } catch (e) {
        toast(e instanceof Error ? e.message : String(e));
      } finally {
        setSlowPasteState(null);
      }
    },
    [tabs, toast],
  );

  const handleSmartPaste = useCallback(
    (sessionId: string, rawText: string) => {
      if (!rawText) return;
      const tab = tabs.find((t) => t.sessionId === sessionId);
      if (!tab || tab.status !== 'open') {
        putIntoCommandEditor(rawText);
        toast('当前会话未连接，已将内容放入底部命令行编辑区');
        return;
      }
      const plan = analyzePasteText(rawText);
      if (plan.isOnlyBlankNewlines) return;
      if (plan.isMultiLine || plan.hadTrailingNewline) {
        setPasteModal({ sessionId, plan });
        return;
      }
      const payload = formatForDirectPaste(plan, lineEndingToEol(tab.lineEnding), true);
      void nativeBridge.termWrite(sessionId, payload).catch(() => {});
    },
    [tabs, putIntoCommandEditor, toast],
  );

  const triggerQuickButton = async (btn: QuickButton) => {
    if (!activeTab) return;
    // Ctrl+C is an immediate interrupt signal, never put into editor
    if (btn.command === '\x03') {
      if (activeTab.status === 'open') {
        await nativeBridge.termWrite(activeTab.sessionId, '\x03').catch(() => {});
        termApisRef.current.get(activeTab.sessionId)?.focus();
      }
      return;
    }

    const dangerous = isDangerousCommand(btn.command);
    if (!quickBtnDirectSend || dangerous) {
      const formatted = formatQuickCommandForEditor(btn.command);
      putIntoCommandEditor(formatted, true);
      setFlashedBtnId(btn.id);
      setTimeout(() => setFlashedBtnId((cur) => (cur === btn.id ? null : cur)), 650);
      if (dangerous && quickBtnDirectSend) {
        toast(`高危命令「${btn.label}」已填入命令行，请核对后手动发送`);
      }
      return;
    }

    if (activeTab.status !== 'open') {
      toast('请先连接会话');
      return;
    }
    setFlashedBtnId(btn.id);
    setTimeout(() => setFlashedBtnId((cur) => (cur === btn.id ? null : cur)), 550);
    const steps = parseQuickButtonSteps(btn.command, lineEndingToEol(activeTab.lineEnding));
    for (const step of steps) {
      if (!openSessionsRef.current.has(activeTab.sessionId)) break;
      if (step.type === 'pause') {
        await sleep(step.ms);
      } else {
        await nativeBridge.termWrite(activeTab.sessionId, step.text).catch(() => {});
      }
    }
    termApisRef.current.get(activeTab.sessionId)?.focus();
  };

  const sendCommandEditor = async (slow: boolean) => {
    if (!activeTab || !cmdText) return;
    if (activeTab.status !== 'open') {
      toast('当前会话未连接，请先重连或新建会话');
      return;
    }
    const normalized = cmdText.replace(/\r\n|\r/g, '\n');
    const trimmedSingle = normalized.trim();
    if (!normalized.includes('\n') && trimmedSingle && trimmedSingle.length <= 240) {
      // Skip storing likely password entries
      const recentText = termApisRef.current.get(activeTab.sessionId)?.getTranscript().slice(-80) ?? '';
      const looksLikeSecretPrompt = /(?:password|passphrase|口令|密码)\s*[:：]\s*$/i.test(
        stripAnsi(recentText),
      );
      if (!looksLikeSecretPrompt) {
        updateTab(activeTab.sessionId, (t) => ({
          ...t,
          commandHistory: [trimmedSingle, ...t.commandHistory.filter((x) => x !== trimmedSingle)].slice(0, 50),
        }));
      }
    }

    setCmdText('');
    setCmdHistoryIdx(-1);
    setCmdDraftBackup('');

    if (slow) {
      const payload = normalized.endsWith('\n') ? normalized : `${normalized}\n`;
      await runSlowPaste(activeTab.sessionId, payload, 120, 0);
      return;
    }

    const eol = lineEndingToEol(activeTab.lineEnding);
    const payload = `${normalized.split('\n').join(eol)}${eol}`;
    try {
      await nativeBridge.termWrite(activeTab.sessionId, payload);
      termApisRef.current.get(activeTab.sessionId)?.focus();
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  // Buffer search execution
  useEffect(() => {
    if (!showSearch || !activeTab) {
      setSearchMatches([]);
      setSearchIdx(0);
      return;
    }
    const api = termApisRef.current.get(activeTab.sessionId);
    if (!api || !searchQuery.trim()) {
      setSearchMatches([]);
      setSearchIdx(0);
      return;
    }
    const matches = api.search(searchQuery);
    setSearchMatches(matches);
    setSearchIdx(matches.length > 0 ? matches.length - 1 : 0);
    if (matches.length > 0) {
      api.selectMatch(matches[matches.length - 1]);
    }
  }, [showSearch, searchQuery, activeTab]);

  const jumpSearch = (delta: number) => {
    if (!activeTab || searchMatches.length === 0) return;
    const nextIdx = (searchIdx + delta + searchMatches.length) % searchMatches.length;
    setSearchIdx(nextIdx);
    termApisRef.current.get(activeTab.sessionId)?.selectMatch(searchMatches[nextIdx]);
  };

  // Zoom control
  const handleZoom = useCallback((delta: number | 'reset') => {
    setFontSize((cur) => {
      if (delta === 'reset') return 13.5;
      return Math.min(22, Math.max(10, Number((cur + delta * 0.5).toFixed(1))));
    });
  }, []);

  // Log export & live recording
  const handleExportLogNow = async (opts: {
    filename: string;
    stripAnsi: boolean;
    timestamps: boolean;
  }) => {
    if (!activeTab) return;
    const raw = termApisRef.current.get(activeTab.sessionId)?.getTranscript() ?? '';
    if (!raw.trim()) {
      toast('当前终端缓冲为空，暂无可导出日志');
      return;
    }
    const content = formatTimestampedLog(raw, opts.stripAnsi, opts.timestamps);
    if (native) {
      try {
        const saved = await nativeBridge.termSaveLogFile(opts.filename, content);
        setLogModalMode(null);
        toast(`已导出日志：${saved}`);
      } catch (e) {
        toast(e instanceof Error ? e.message : String(e));
      }
    } else {
      const blob = new Blob([content], { type: 'text/plain;charset=utf-8' });
      const url = URL.createObjectURL(blob);
      const a = document.createElement('a');
      a.href = url;
      a.download = opts.filename;
      a.click();
      URL.revokeObjectURL(url);
      setLogModalMode(null);
      toast(`已下载日志：${opts.filename}`);
    }
  };

  const handleStartLiveRecord = async (opts: {
    template: string;
    stripAnsi: boolean;
    timestamps: boolean;
  }) => {
    if (!activeTab) return;
    try {
      const path = await nativeBridge.termLogStart(
        activeTab.sessionId,
        opts.template,
        activeTab.hostLabel,
        opts.stripAnsi,
        opts.timestamps,
      );
      updateTab(activeTab.sessionId, (t) => ({ ...t, recordingPath: path }));
      setLogModalMode(null);
      toast(`已开始实时录制日志：${path.split(/[\\/]/).pop()}`);
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  const handleStopLiveRecord = async (sessionId: string) => {
    try {
      const saved = await nativeBridge.termLogStop(sessionId);
      updateTab(sessionId, (t) => ({ ...t, recordingPath: null }));
      setLogModalMode(null);
      toast(saved ? `已停止录制：${saved.split(/[\\/]/).pop()}` : '已停止日志录制');
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  // Send to Config Diff
  const sendToDiff = (sessionId: string, side: 'before' | 'after') => {
    const tab = tabs.find((t) => t.sessionId === sessionId);
    const api = termApisRef.current.get(sessionId);
    if (!tab || !api) return;
    const sel = api.getSelection();
    const raw = sel || api.getTranscript();
    const clean = stripAnsi(raw).replace(/\r\n/g, '\n').replace(/\r/g, '').trim();
    if (!clean) {
      toast('当前终端缓冲为空');
      return;
    }
    writeDiffHandoff(side, clean, `${tab.hostLabel}-${side === 'before' ? 'A' : 'B'}.cfg`);
    setZenMode(false);
    navigate('/tools/config-diff');
  };

  // Open snapshot capture modal
  const openSnapshotCapture = (sessionId: string) => {
    const tab = tabs.find((t) => t.sessionId === sessionId);
    const api = termApisRef.current.get(sessionId);
    if (!tab || !api) return;
    const sel = api.getSelection();
    const raw = sel || api.getTranscript();
    const clean = stripAnsi(raw).replace(/\r\n/g, '\n').replace(/\r/g, '').trim();
    setSnapshotModalData({
      device: tab.hostLabel,
      host: tab.connectReq.host || '',
      content: clean,
    });
  };

  // Profiles
  const handleSaveProfile = () => {
    const label =
      profileName.trim() ||
      (protocol === 'ssh'
        ? `${username}@${host}:${port}`
        : protocol === 'telnet'
          ? `telnet://${host}:${port}`
          : protocol === 'serial'
            ? `${serialPort}@${baudRate}`
            : '本地 Shell');
    const item: SavedProfile = {
      id: `p-${Date.now()}`,
      name: label,
      group: profileGroup.trim() || '默认分组',
      protocol,
      host: protocol === 'ssh' || protocol === 'telnet' ? host.trim() : undefined,
      port: protocol === 'ssh' || protocol === 'telnet' ? Number(port) || undefined : undefined,
      username: protocol === 'ssh' ? username.trim() : undefined,
      serialPort: protocol === 'serial' ? serialPort.trim() : undefined,
      baudRate:
        protocol === 'serial'
          ? customBaud.trim()
            ? Number(customBaud.trim()) || baudRate
            : baudRate
          : undefined,
      dataBits: protocol === 'serial' ? dataBits : undefined,
      parity: protocol === 'serial' ? parity : undefined,
      stopBits: protocol === 'serial' ? stopBits : undefined,
      flowControl: protocol === 'serial' ? flowControl : undefined,
      charset: connectCharset,
      antiIdleSec,
      colorTag: connectColorTag,
    };
    const next = [item, ...profiles.filter((p) => p.name !== label)].slice(0, 48);
    setProfiles(next);
    saveProfiles(next);
    setProfileName('');
    toast('已保存无凭据会话模板');
  };

  const applyProfile = (p: SavedProfile) => {
    setProtocol(p.protocol);
    if (p.host) setHost(p.host);
    if (p.port) setPort(String(p.port));
    if (p.username) setUsername(p.username);
    if (p.serialPort) setSerialPort(p.serialPort);
    if (p.baudRate) {
      if (BAUD_PRESETS.includes(p.baudRate)) {
        setBaudRate(p.baudRate);
        setCustomBaud('');
      } else {
        setCustomBaud(String(p.baudRate));
      }
    }
    if (p.dataBits) setDataBits(p.dataBits);
    if (p.parity) setParity(p.parity);
    if (p.stopBits) setStopBits(p.stopBits);
    if (p.flowControl) setFlowControl(p.flowControl);
    if (p.charset) setConnectCharset(p.charset);
    if (typeof p.antiIdleSec === 'number') setAntiIdleSec(p.antiIdleSec);
    setProfileGroup(p.group || '默认分组');
    setConnectColorTag(p.colorTag ?? 'none');
    setSshConfigIdentityHint(null);
    setShowConnectForm(true);
    toast(`已载入模板：${p.name}（请填写本次会话凭据）`);
  };

  const applySshConfigHost = (entry: SshConfigHost) => {
    setProtocol('ssh');
    setHost(entry.hostName);
    setPort(String(entry.port || 22));
    if (entry.user) setUsername(entry.user);
    setProfileName(entry.alias);
    if (entry.proxyJump) {
      const jp = entry.proxyJump.trim();
      const [uPart, hpPart] = jp.includes('@') ? jp.split('@', 2) : ['', jp];
      const [jh, jpPort] = hpPart.split(':', 2);
      setShowJumpBox(true);
      setJumpHost(jh || jp);
      setJumpPort(jpPort || '22');
      if (uPart) setJumpUsername(uPart);
    } else {
      setShowJumpBox(false);
      setJumpHost('');
    }
    setSshConfigIdentityHint(entry.identityFile || null);
    if (entry.identityFile) {
      setAuthMode('key');
    }
    setShowConnectForm(true);
    toast(
      entry.identityFile
        ? `已从 ~/.ssh/config 载入 ${entry.alias}（可一键读取 ${entry.identityFile} 或改用口令）`
        : `已从 ~/.ssh/config 载入 ${entry.alias}（${entry.hostName}:${entry.port}）`,
    );
  };

  const handleLoadSshIdentityFromPath = async (rawPath: string) => {
    if (!native) return;
    try {
      const pem = await nativeBridge.termReadIdentityFile(rawPath);
      setAuthMode('key');
      setPrivateKeyPem(pem);
      toast(`已安全读取私钥到内存：${rawPath}（如加密请填写口令）`);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  };

  const saveCurrentLayoutTemplate = () => {
    if (tabs.length === 0) return;
    const defaultName =
      tabs.length >= 2
        ? `${tabs[0].hostLabel} + ${tabs[1].hostLabel} (${tabs.length}屏)`
        : `${tabs[0].title} 布局`;
    const name = window.prompt('输入要保存的工作区布局名称（仅保存无凭据布局与主机）：', defaultName)?.trim();
    if (!name) return;
    const item: WorkspaceLayoutTemplate = {
      id: `ws-${Date.now()}`,
      name,
      layoutMode: splitLayout,
      splitRatioX,
      splitRatioY,
      slots: tabs.map((t) => ({
        protocol: t.protocol,
        title: t.title,
        host: t.connectReq.host,
        port: t.connectReq.port,
        username: t.connectReq.username,
        serialPort: t.connectReq.serialPort,
        baudRate: t.connectReq.baudRate,
        shell: t.connectReq.shell,
        charset: t.charset,
        colorTag: t.colorTag,
      })),
      savedAt: Date.now(),
    };
    const next = [item, ...workspaceTemplates.filter((w) => w.name !== name)].slice(0, 16);
    setWorkspaceTemplates(next);
    saveWorkspaceTemplates(next);
    toast(`已保存工作区布局模板「${name}」（无凭据）`);
  };

  const deleteLayoutTemplate = (id: string) => {
    const next = workspaceTemplates.filter((w) => w.id !== id);
    setWorkspaceTemplates(next);
    saveWorkspaceTemplates(next);
  };

  const launchWorkspaceSlots = async (
    slots: SavedWorkspaceSlot[],
    mode: SplitLayoutMode,
    rx: number,
    ry: number,
    nextTabLayout?: 'top' | 'sidebar',
  ) => {
    setSplitLayout(mode);
    setSplitRatioX(clampSplitRatio(rx));
    setSplitRatioY(clampSplitRatio(ry));
    if (nextTabLayout) setTabLayoutMode(nextTabLayout);

    const queued: SavedWorkspaceSlot[] = [];
    for (const slot of slots) {
      if (slot.protocol === 'local' && native && !mobileNative) {
        await openSessionWithReq(
          {
            protocol: 'local',
            shell: slot.shell,
            charset: (slot.charset as TermCharset) || 'auto',
            cols: 110,
            rows: 30,
          },
          { colorTag: slot.colorTag ?? 'none' },
        );
      } else {
        queued.push(slot);
      }
    }
    if (queued.length > 0) {
      setPendingRestoreSlots(queued);
      const first = queued[0];
      setProtocol(first.protocol);
      if (first.host) setHost(first.host);
      if (first.port) setPort(String(first.port));
      if (first.username) setUsername(first.username);
      if (first.serialPort) setSerialPort(first.serialPort);
      if (first.baudRate) setBaudRate(first.baudRate);
      if (first.charset) setConnectCharset(first.charset as TermCharset);
      setConnectColorTag(first.colorTag ?? 'none');
      setShowConnectForm(true);
      toast(`已就绪 ${queued.length} 个远程会话卡片，依次填入凭据或从 Vault 一键连接即可恢复布局`);
    }
    setLastWorkspaceSnap(null);
  };

  const deleteProfile = (id: string) => {
    const next = profiles.filter((p) => p.id !== id);
    setProfiles(next);
    saveProfiles(next);
  };

  const handleExportProfilesJson = async () => {
    const json = JSON.stringify(profiles, null, 2);
    if (await copyText(json)) {
      toast(`已复制 ${profiles.length} 条会话模板 JSON（已剔除所有密码与私钥）`);
    }
  };

  const handleImportProfilesJson = (jsonText: string) => {
    try {
      const parsed = JSON.parse(jsonText);
      const arr = Array.isArray(parsed) ? parsed : [parsed];
      const imported = arr
        .map((x) => sanitizeProfile(x as Partial<SavedProfile>))
        .filter((x): x is SavedProfile => x !== null);
      if (imported.length === 0) {
        toast('未解析到有效的会话模板');
        return;
      }
      const existingNames = new Set(profiles.map((p) => p.name));
      const merged = [
        ...imported.filter((x) => !existingNames.has(x.name)),
        ...profiles,
      ].slice(0, 64);
      setProfiles(merged);
      saveProfiles(merged);
      setImportProfileOpen(false);
      toast(`已导入 ${imported.length} 条无凭据会话模板`);
    } catch {
      toast('JSON 解析失败，请检查格式');
    }
  };

  // SFTP operations
  const loadSftpDir = useCallback(async (sessionId: string, path: string) => {
    setSftpLoading(true);
    setSftpErr(null);
    setSftpAction(null);
    try {
      const list = await nativeBridge.termSftpList(sessionId, path);
      setSftpPath(path);
      setSftpEntries(list);
    } catch (e) {
      setSftpErr(e instanceof Error ? e.message : String(e));
    } finally {
      setSftpLoading(false);
    }
  }, []);

  const toggleSftp = () => {
    if (!activeTab || !activeTab.sftpSupported) return;
    if (!sftpOpen) {
      setSftpOpen(true);
      void loadSftpDir(activeTab.sessionId, '.');
    } else {
      setSftpOpen(false);
      setEditingFile(null);
    }
  };

  const openSftpInFullEditor = async (entry: SftpFileEntry) => {
    if (!activeTab || entry.isDir) return;
    setSftpLoading(true);
    setSftpErr(null);
    try {
      const content = await nativeBridge.termSftpReadText(activeTab.sessionId, entry.path);
      writeEditorHandoff(content, entry.name, {
        sessionId: activeTab.sessionId,
        remotePath: entry.path,
        hostLabel: activeTab.hostLabel || activeTab.title,
      });
      navigate('/tools/text-editor', { newTab: true });
    } catch (e) {
      setSftpErr(e instanceof Error ? e.message : String(e));
    } finally {
      setSftpLoading(false);
    }
  };

  const openSftpFile = async (entry: SftpFileEntry) => {
    if (!activeTab) return;
    if (entry.isDir) {
      setEditingFile(null);
      await loadSftpDir(activeTab.sessionId, entry.path);
      return;
    }
    setSftpLoading(true);
    setSftpErr(null);
    try {
      const content = await nativeBridge.termSftpReadText(activeTab.sessionId, entry.path);
      setEditingFile({ path: entry.path, content });
    } catch (e) {
      setSftpErr(e instanceof Error ? e.message : String(e));
    } finally {
      setSftpLoading(false);
    }
  };

  const saveSftpFile = async () => {
    if (!activeTab || !editingFile) return;
    setSftpSaving(true);
    setSftpErr(null);
    try {
      const bytes = await nativeBridge.termSftpWriteText(
        activeTab.sessionId,
        editingFile.path,
        editingFile.content,
        sftpBackupBak,
      );
      toast(
        `已写入远端文件（${formatBytes(bytes)}${sftpBackupBak ? '，已保留 .bak 备份' : ''}）`,
      );
      await loadSftpDir(activeTab.sessionId, sftpPath);
    } catch (e) {
      setSftpErr(e instanceof Error ? e.message : String(e));
    } finally {
      setSftpSaving(false);
    }
  };

  const createSftpDir = async () => {
    if (!activeTab || !newDirName.trim()) return;
    const target = joinRemote(sftpPath, newDirName.trim());
    setSftpLoading(true);
    setSftpErr(null);
    try {
      await nativeBridge.termSftpMkdir(activeTab.sessionId, target);
      setNewDirName('');
      toast(`已创建目录：${target}`);
      await loadSftpDir(activeTab.sessionId, sftpPath);
    } catch (e) {
      setSftpErr(e instanceof Error ? e.message : String(e));
    } finally {
      setSftpLoading(false);
    }
  };

  const handleSftpUploadFiles = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const files = e.target.files;
    if (!activeTab || !files || files.length === 0) return;
    setSftpLoading(true);
    setSftpErr(null);
    let okCount = 0;
    try {
      for (const file of Array.from(files)) {
        const b64 = await readFileAsBase64(file);
        const remoteTarget = joinRemote(sftpPath, file.name);
        await nativeBridge.termSftpUploadBase64(activeTab.sessionId, remoteTarget, b64);
        okCount += 1;
      }
      toast(`已上传 ${okCount} 个文件至 ${sftpPath}`);
      await loadSftpDir(activeTab.sessionId, sftpPath);
    } catch (err) {
      setSftpErr(err instanceof Error ? err.message : String(err));
    } finally {
      setSftpLoading(false);
      e.target.value = '';
    }
  };

  const handleSftpDownload = async (entry: SftpFileEntry) => {
    if (!activeTab || entry.isDir) return;
    setSftpLoading(true);
    setSftpErr(null);
    try {
      const res = await nativeBridge.termSftpDownloadToLocal(activeTab.sessionId, entry.path);
      toast(`已下载 (${formatBytes(res.bytes)})：${res.savedPath}`);
    } catch (err) {
      setSftpErr(err instanceof Error ? err.message : String(err));
    } finally {
      setSftpLoading(false);
    }
  };

  const submitSftpAction = async () => {
    if (!activeTab || !sftpAction || !sftpAction.value.trim()) return;
    setSftpLoading(true);
    setSftpErr(null);
    try {
      if (sftpAction.kind === 'rename') {
        const newPath = joinRemote(parentPath(sftpAction.entry.path), sftpAction.value.trim());
        await nativeBridge.termSftpRename(activeTab.sessionId, sftpAction.entry.path, newPath);
        toast(`已重命名为：${sftpAction.value.trim()}`);
      } else {
        await nativeBridge.termSftpChmod(
          activeTab.sessionId,
          sftpAction.entry.path,
          sftpAction.value.trim(),
        );
        toast(`已修改权限为 ${sftpAction.value.trim()}`);
      }
      setSftpAction(null);
      await loadSftpDir(activeTab.sessionId, sftpPath);
    } catch (err) {
      setSftpErr(err instanceof Error ? err.message : String(err));
    } finally {
      setSftpLoading(false);
    }
  };

  const removeSftpEntry = async (entry: SftpFileEntry) => {
    if (!activeTab) return;
    setSftpLoading(true);
    setSftpErr(null);
    try {
      await nativeBridge.termSftpRemove(activeTab.sessionId, entry.path, entry.isDir);
      if (editingFile?.path === entry.path) setEditingFile(null);
      toast(`已删除：${entry.name}`);
      await loadSftpDir(activeTab.sessionId, sftpPath);
    } catch (e) {
      setSftpErr(e instanceof Error ? e.message : String(e));
    } finally {
      setSftpLoading(false);
    }
  };

  const handleLoadKeyFile = (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file) return;
    const reader = new FileReader();
    reader.onload = () => {
      if (typeof reader.result === 'string') {
        setPrivateKeyPem(reader.result);
        toast(`已载入密钥文件到内存：${file.name}`);
      }
    };
    reader.readAsText(file);
  };

  const profileGroups = useMemo(() => {
    const set = new Set<string>(['全部']);
    profiles.forEach((p) => set.add(p.group || '默认分组'));
    return Array.from(set);
  }, [profiles]);

  const visibleProfiles = useMemo(() => {
    const kw = hostSearch.trim().toLowerCase();
    return profiles.filter((p) => {
      if (profileGroupFilter !== '全部' && (p.group || '默认分组') !== profileGroupFilter) return false;
      if (!kw) return true;
      return (
        p.name.toLowerCase().includes(kw) ||
        (p.host || '').toLowerCase().includes(kw) ||
        (p.username || '').toLowerCase().includes(kw) ||
        (p.group || '').toLowerCase().includes(kw) ||
        p.protocol.toLowerCase().includes(kw)
      );
    });
  }, [profiles, profileGroupFilter, hostSearch]);

  const visibleSshConfigHosts = useMemo(() => {
    const kw = hostSearch.trim().toLowerCase();
    if (!kw) return sshConfigHosts;
    return sshConfigHosts.filter(
      (h) =>
        h.alias.toLowerCase().includes(kw) ||
        h.hostName.toLowerCase().includes(kw) ||
        (h.user || '').toLowerCase().includes(kw) ||
        (h.proxyJump || '').toLowerCase().includes(kw),
    );
  }, [sshConfigHosts, hostSearch]);

  const sshConfigAliases = useMemo(() => sshConfigHosts.map((h) => h.alias), [sshConfigHosts]);

  const quickGroups = useMemo(() => {
    const ordered = ['H3C', 'Huawei', 'Cisco', 'Linux', '通用'];
    const set = new Set<string>();
    ordered.forEach((g) => {
      if (quickButtons.some((b) => b.group === g)) set.add(g);
    });
    quickButtons.forEach((b) => set.add(b.group));
    set.add('全部');
    return Array.from(set);
  }, [quickButtons]);

  const visibleQuickButtons = useMemo(() => {
    if (buttonGroup === '全部') return quickButtons;
    const ctrlBtn = quickButtons.find((b) => b.command === '\x03');
    const matched = quickButtons.filter((b) => b.group === buttonGroup && b.command !== '\x03');
    return ctrlBtn ? [ctrlBtn, ...matched] : matched;
  }, [quickButtons, buttonGroup]);

  const connectedTabs = useMemo(() => tabs.filter((t) => t.status === 'open'), [tabs]);

  const hybridCompletion = useMemo(() => {
    if (pureVanillaMode || !autosuggestEnabled || cmdMultiline) {
      return { ghostSuffix: '', topCommand: null, suggestions: [] };
    }
    return buildHybridCompletions(
      cmdText,
      activeTab?.commandHistory ?? [],
      quickButtons,
      sshConfigAliases,
      6,
    );
  }, [pureVanillaMode, autosuggestEnabled, cmdMultiline, cmdText, activeTab, quickButtons, sshConfigAliases]);
  const cmdSuggestions = hybridCompletion.suggestions;

  const cmdLooksDangerous = useMemo(
    () => !pureVanillaMode && autosuggestEnabled && Boolean(cmdText.trim()) && isDangerousCommand(cmdText),
    [pureVanillaMode, autosuggestEnabled, cmdText],
  );

  const effectiveThemeId: TerminalThemeId = pureVanillaMode ? 'default' : themeId;
  const effectivePromptAccent = !pureVanillaMode && promptAccentEnabled;

  const switchHighlightPresetQuick = (nextPreset: HighlightPresetId) => {
    setHighlightPreset(nextPreset);
    if (nextPreset === 'off') {
      setHighlightRules([]);
      localStorage.setItem(HIGHLIGHT_RULES_KEY, JSON.stringify([]));
      toast('已关闭关键词高亮（原版输出）');
    } else {
      setPureVanillaMode(false);
      const nextRules = getPresetRules(nextPreset);
      setHighlightRules(nextRules);
      localStorage.setItem(HIGHLIGHT_RULES_KEY, JSON.stringify(nextRules));
      const meta = HIGHLIGHT_PRESET_META.find((m) => m.id === nextPreset);
      toast(`已切换高亮方案：${meta?.label ?? nextPreset}`);
    }
  };

  const initiateBroadcast = () => {
    const raw = broadcastInput.trim();
    if (!raw) return;
    const targets = connectedTabs.filter(
      (t) => broadcastSelectedIds.length === 0 || broadcastSelectedIds.includes(t.sessionId),
    );
    if (targets.length === 0) {
      toast('没有选中的已连接终端');
      return;
    }
    setBroadcastConfirm({
      command: raw,
      targets: targets.map((t) => ({ sessionId: t.sessionId, title: t.title })),
    });
  };

  const executeBroadcast = async () => {
    if (!broadcastConfirm) return;
    const { command, targets } = broadcastConfirm;
    setBroadcastConfirm(null);
    for (const target of targets) {
      const tab = tabs.find((t) => t.sessionId === target.sessionId);
      if (!tab || tab.status !== 'open') continue;
      const eol = lineEndingToEol(tab.lineEnding);
      await nativeBridge.termWrite(tab.sessionId, `${command}${eol}`).catch(() => {});
    }
    setBroadcastInput('');
    toast(`已向 ${targets.length} 个终端广播命令`);
  };

  const refreshTunnels = useCallback(async (sid?: string) => {
    if (!native) return;
    try {
      const list = await nativeBridge.termTunnelList(sid);
      setTunnels(list);
    } catch {
      // ignore
    }
  }, [native]);

  useEffect(() => {
    if (!tunnelModalOpen || !activeId) return;
    void refreshTunnels(activeId);
    const id = window.setInterval(() => void refreshTunnels(activeId), 2000);
    return () => window.clearInterval(id);
  }, [tunnelModalOpen, activeId, refreshTunnels]);

  const activeIsOpenSsh = Boolean(
    activeTab && activeTab.sftpSupported && activeTab.status === 'open',
  );

  useEffect(() => {
    if (!linuxMonOpen || !activeIsOpenSsh || !activeId || !native) return;
    let cancelled = false;
    const poll = async () => {
      try {
        const snap = await nativeBridge.termLinuxStats(activeId);
        if (cancelled) return;
        setLinuxMonErr(null);
        setLinuxStats((prev) => {
          setPrevLinuxStats(prev);
          return snap;
        });
      } catch (e) {
        if (!cancelled) {
          setLinuxMonErr(e instanceof Error ? e.message : String(e));
        }
      }
    };
    void poll();
    const timer = window.setInterval(() => void poll(), 3000);
    return () => {
      cancelled = true;
      window.clearInterval(timer);
    };
  }, [linuxMonOpen, activeIsOpenSsh, activeId, native]);

  const linuxCpuPct = useMemo(() => {
    if (!linuxStats || !prevLinuxStats) return null;
    const dTotal = linuxStats.cpuTotalTicks - prevLinuxStats.cpuTotalTicks;
    const dIdle = linuxStats.cpuIdleTicks - prevLinuxStats.cpuIdleTicks;
    if (dTotal <= 0) return null;
    return Math.max(0, Math.min(100, ((dTotal - dIdle) / dTotal) * 100));
  }, [linuxStats, prevLinuxStats]);

  const linuxNicRates = useMemo(() => {
    if (!linuxStats) return [];
    const dtSec = prevLinuxStats
      ? Math.max(0.5, (linuxStats.sampledAtMs - prevLinuxStats.sampledAtMs) / 1000)
      : null;
    return linuxStats.nics.map((nic) => {
      const prev = prevLinuxStats?.nics.find((p) => p.name === nic.name);
      const rxMbps =
        prev && dtSec && nic.rxBytes >= prev.rxBytes
          ? ((nic.rxBytes - prev.rxBytes) * 8) / (dtSec * 1_000_000)
          : null;
      const txMbps =
        prev && dtSec && nic.txBytes >= prev.txBytes
          ? ((nic.txBytes - prev.txBytes) * 8) / (dtSec * 1_000_000)
          : null;
      return { ...nic, rxMbps, txMbps };
    });
  }, [linuxStats, prevLinuxStats]);

  const startSshTunnel = async () => {
    if (!activeId) return;
    setTunErr(null);
    try {
      const lp = Number(tunLocalPort);
      if (!Number.isInteger(lp) || lp < 1 || lp > 65535) {
        setTunErr('本地监听端口必须为 1–65535');
        return;
      }
      await nativeBridge.termTunnelStart({
        sessionId: activeId,
        kind: tunKind,
        localBind: tunLocalBind.trim() || '127.0.0.1',
        localPort: lp,
        remoteHost: tunKind === 'local' ? tunRemoteHost.trim() : undefined,
        remotePort: tunKind === 'local' ? Number(tunRemotePort) || undefined : undefined,
      });
      await refreshTunnels(activeId);
      toast(tunKind === 'socks5' ? `已启动 SOCKS5 隧道 127.0.0.1:${lp}` : `已启动本地转发隧道 :${lp}`);
    } catch (e) {
      setTunErr(e instanceof Error ? e.message : String(e));
    }
  };

  const stopSshTunnel = async (tid: string) => {
    try {
      await nativeBridge.termTunnelStop(tid);
      await refreshTunnels(activeId ?? undefined);
      toast('已关闭 SSH 隧道');
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  const popOutTerminalWindow = async (sessionId?: string, title?: string) => {
    if (!native) {
      toast('独立窗口仅桌面客户端可用');
      return;
    }
    try {
      await nativeBridge.openTerminalWindow(sessionId, title);
      toast(sessionId ? `已在独立终端窗口无感打开：${title || sessionId}` : '已打开独立终端窗口');
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e));
    }
  };

  const neighborRowKey = useCallback(
    (nb: NeighborRecord, idx: number) =>
      `${nb.localPort}|${nb.remoteDevice}|${nb.remotePort}|${nb.remoteChassisId || ''}|${idx}`,
    [],
  );

  const neighborAnnotated = useMemo(
    () =>
      neighborRecords.map((nb, idx) => ({
        nb,
        idx,
        key: neighborRowKey(nb, idx),
        cls: classifyNeighborDevice(nb),
      })),
    [neighborRecords, neighborRowKey],
  );

  const neighborNetworkCount = useMemo(
    () => neighborAnnotated.filter((item) => item.cls.isNetworkDevice).length,
    [neighborAnnotated],
  );
  const neighborEndpointCount = neighborAnnotated.length - neighborNetworkCount;

  const neighborFilteredRows = useMemo(() => {
    const kw = neighborFilterKw.trim().toLowerCase();
    return neighborAnnotated.filter(({ nb, cls }) => {
      if (neighborHideEndpoints && !cls.isNetworkDevice) return false;
      if (!kw) return true;
      return (
        nb.localPort.toLowerCase().includes(kw) ||
        nb.remoteDevice.toLowerCase().includes(kw) ||
        nb.remotePort.toLowerCase().includes(kw) ||
        (nb.remoteIp || '').toLowerCase().includes(kw) ||
        (nb.remotePlatform || '').toLowerCase().includes(kw)
      );
    });
  }, [neighborAnnotated, neighborHideEndpoints, neighborFilterKw]);

  const applyParsedNeighbors = useCallback(
    (list: NeighborRecord[]) => {
      setNeighborRecords(list);
      const nextSel = new Set<string>();
      list.forEach((nb, idx) => {
        if (classifyNeighborDevice(nb).isNetworkDevice) {
          nextSel.add(neighborRowKey(nb, idx));
        }
      });
      setNeighborSelectedKeys(nextSel);
      setNeighborFilterKw('');
    },
    [neighborRowKey],
  );

  const openNeighborModal = () => {
    if (!activeTab) return;
    const screen = termApisRef.current.get(activeTab.sessionId)?.getTranscript() ?? '';
    const detectedVendor = detectVendorFromText(screen);
    const detectedHost = detectHostnameFromText(screen) || activeTab.hostLabel || activeTab.title;
    setNeighborLocalDevice(detectedHost);
    setNeighborVendor(detectedVendor !== 'unknown' ? detectedVendor : 'auto');
    // Immediately attempt zero-intrusive parse from existing terminal buffer
    const parsed = parseNeighborText(screen, {
      localDevice: detectedHost,
      localIp: /^\d+\.\d+\.\d+\.\d+$/.test(activeTab.hostLabel) ? activeTab.hostLabel : undefined,
      vendorHint: detectedVendor,
    });
    applyParsedNeighbors(parsed.neighbors);
    setNeighborWarnings([]);
    setNeighborModalOpen(true);
  };

  const parseNeighborsFromScreen = () => {
    if (!activeTab) return;
    const screen = termApisRef.current.get(activeTab.sessionId)?.getTranscript() ?? '';
    const vHint: TopoVendor = neighborVendor === 'auto' ? detectVendorFromText(screen) : neighborVendor;
    const localName = neighborLocalDevice.trim() || detectHostnameFromText(screen) || activeTab.hostLabel;
    const parsed = parseNeighborText(screen, {
      localDevice: localName,
      localIp: /^\d+\.\d+\.\d+\.\d+$/.test(activeTab.hostLabel) ? activeTab.hostLabel : undefined,
      vendorHint: vHint,
    });
    applyParsedNeighbors(parsed.neighbors);
    setNeighborWarnings(parsed.warnings);
    if (parsed.neighbors.length > 0) {
      const netCnt = parsed.neighbors.filter((r) => classifyNeighborDevice(r).isNetworkDevice).length;
      toast(`已解析 ${parsed.neighbors.length} 条邻居（自动勾选 ${netCnt} 条网络设备）`);
    } else {
      toast('当前屏幕暂未检测到邻居输出，可点击「自动执行查询并解析」');
    }
  };

  const runAutoNeighborQuery = async () => {
    if (!activeTab || activeTab.status !== 'open') {
      toast('请先保持设备终端会话处于已连接状态');
      return;
    }
    setNeighborBusy(true);
    setNeighborWarnings([]);
    const screen = termApisRef.current.get(activeTab.sessionId)?.getTranscript() ?? '';
    const resolvedVendor: TopoVendor =
      neighborVendor === 'auto' ? detectVendorFromText(screen) : neighborVendor;
    const plan = getNeighborQueryCommands(resolvedVendor);
    const eol = lineEndingToEol(activeTab.lineEnding);

    neighborCaptureRef.current = {
      sessionId: activeTab.sessionId,
      buf: '',
      lastChunkAt: Date.now(),
      pagesSent: 0,
    };

    try {
      if (plan.disablePaging) {
        await nativeBridge.termWrite(activeTab.sessionId, `${plan.disablePaging}${eol}`);
        await sleep(320);
      }
      for (const cmd of plan.commands) {
        await nativeBridge.termWrite(activeTab.sessionId, `${cmd}${eol}`);
        // Wait until stream goes quiet for 750ms (max 4200ms per command)
        const cmdStart = Date.now();
        while (Date.now() - cmdStart < 4200) {
          await sleep(180);
          const cap = neighborCaptureRef.current;
          if (Date.now() - cmdStart > 650 && Date.now() - cap.lastChunkAt > 750) {
            break;
          }
        }
      }

      const captured = neighborCaptureRef.current.buf;
      const detectedHost =
        detectHostnameFromText(captured) ||
        neighborLocalDevice.trim() ||
        detectHostnameFromText(screen) ||
        activeTab.hostLabel;
      setNeighborLocalDevice(detectedHost);
      const parsed = parseNeighborText(captured, {
        localDevice: detectedHost,
        localIp: /^\d+\.\d+\.\d+\.\d+$/.test(activeTab.hostLabel) ? activeTab.hostLabel : undefined,
        vendorHint: resolvedVendor,
      });
      applyParsedNeighbors(parsed.neighbors);
      setNeighborWarnings(parsed.warnings);
      if (parsed.neighbors.length > 0) {
        const netCnt = parsed.neighbors.filter((r) => classifyNeighborDevice(r).isNetworkDevice).length;
        toast(`已采集 ${parsed.neighbors.length} 条邻居，自动勾选 ${netCnt} 条网络设备（${plan.label}）`);
      } else {
        toast('命令已发送，未匹配到标准邻居表；请确认设备已开启 LLDP/CDP 或手动切换厂商');
      }
    } catch (e) {
      setNeighborWarnings([`执行邻居查询失败：${e instanceof Error ? e.message : String(e)}`]);
    } finally {
      neighborCaptureRef.current.sessionId = null;
      setNeighborBusy(false);
    }
  };

  const jumpConnectNeighbor = (nb: NeighborRecord, targetProto: 'ssh' | 'telnet') => {
    if (!nb.remoteIp) {
      toast('该邻居未上报管理 IP（可使用 verbose/detail 查询或查看 ARP 表）');
      return;
    }
    setProtocol(targetProto);
    setHost(nb.remoteIp);
    setPort(targetProto === 'ssh' ? '22' : '23');
    setProfileName(nb.remoteDevice);
    setNeighborModalOpen(false);
    setShowConnectForm(true);
    toast(`已填充邻居「${nb.remoteDevice} (${nb.remoteIp})」至 ${targetProto.toUpperCase()} 连接栏，点击连接即可跳连`);
  };

  const selectedNeighborRecords = useMemo(
    () =>
      neighborAnnotated
        .filter((item) => neighborSelectedKeys.has(item.key))
        .map((item) => item.nb),
    [neighborAnnotated, neighborSelectedKeys],
  );

  const sendNeighborsToTopology = () => {
    if (selectedNeighborRecords.length === 0) {
      toast('请至少勾选 1 条需要加入拓扑图的邻居链路');
      return;
    }
    stageTopologyHandoff({
      sourceLabel: activeTab?.title || neighborLocalDevice || '运维终端',
      localDevice: neighborLocalDevice.trim() || activeTab?.hostLabel || 'LOCAL-DEVICE',
      localIp: activeTab && /^\d+\.\d+\.\d+\.\d+$/.test(activeTab.hostLabel) ? activeTab.hostLabel : undefined,
      vendor: neighborVendor === 'auto' ? undefined : neighborVendor,
      neighbors: selectedNeighborRecords,
      createdAt: Date.now(),
    });
    setNeighborModalOpen(false);
    if (standalone && native) {
      void nativeBridge.focusMainWindow('/tools/topology').catch(() => {});
      toast(`已推送 ${selectedNeighborRecords.length} 条已选链路至主窗口「网络拓扑发现」`);
    } else {
      navigate('/tools/topology');
      toast(`已将 ${selectedNeighborRecords.length} 条已选邻居链路导入「网络拓扑发现」`);
    }
  };

  const paneHeight: string | number = zenMode
    ? '100%'
    : standalone && !showConnectForm
      ? 'max(420px, calc(100vh - 240px))'
      : 440;

  return (
    <div className="stack">
      {!zenMode && standalone && (
        <div
          className="card card-tight"
          style={{
            padding: '10px 14px',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'space-between',
            flexWrap: 'wrap',
            gap: 10,
          }}
        >
          <div className="row" style={{ gap: 10, alignItems: 'center' }}>
            <img src="./icon.png" alt="NetPulse" style={{ width: 24, height: 24, borderRadius: 6 }} />
            <div>
              <div className="row" style={{ gap: 8, alignItems: 'center' }}>
                <strong style={{ fontSize: 14.5 }}>NetPulse 独立终端窗口</strong>
                <Pill tone="ok" sq>独立运行 · 切页不中断</Pill>
              </div>
            </div>
          </div>
          <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
            <button
              type="button"
              className="btn btn-sm"
              onClick={() => setShowConnectForm((v) => !v)}
            >
              <Plus size={14} />
              {showConnectForm ? '收起新建' : '新建会话'}
            </button>
            {activeTab && activeTab.status === 'open' && (
              <button
                type="button"
                className="btn btn-sm"
                onClick={openNeighborModal}
                title="自动查询并解析当前设备的 LLDP / CDP 网络邻居"
              >
                <Network size={14} /> 获取邻居
              </button>
            )}
            {activeTab && activeTab.sftpSupported && activeTab.status === 'open' && (
              <>
                <button
                  type="button"
                  className={`btn btn-sm${sftpOpen ? ' btn-primary' : ''}`}
                  onClick={() => {
                    if (!sftpOpen) setLinuxMonOpen(false);
                    toggleSftp();
                  }}
                >
                  <FolderOpen size={14} />
                  {sftpOpen ? '关闭 SFTP' : 'SFTP'}
                </button>
                <button
                  type="button"
                  className={`btn btn-sm${tunnelModalOpen ? ' btn-primary' : ''}`}
                  onClick={() => setTunnelModalOpen(true)}
                >
                  <Waypoints size={14} />
                  隧道{tunnels.length > 0 ? ` (${tunnels.length})` : ''}
                </button>
                <button
                  type="button"
                  className={`btn btn-sm${linuxMonOpen ? ' btn-primary' : ''}`}
                  onClick={() => {
                    setLinuxMonOpen((v) => {
                      if (!v) setSftpOpen(false);
                      return !v;
                    });
                  }}
                >
                  <Activity size={14} />
                  Linux 监控
                </button>
              </>
            )}
            <button
              type="button"
              className="btn btn-sm"
              onClick={toggleTheme}
              title="切换浅色 / 深色主题"
            >
              {theme === 'light' ? <Moon size={14} /> : <Sun size={14} />}
            </button>
            {native && (
              <button
                type="button"
                className="btn btn-sm"
                onClick={() => void nativeBridge.focusMainWindow().catch(() => {})}
                title="切换到 NetPulse 主窗口"
              >
                <Home size={14} /> 回到主窗口
              </button>
            )}
          </div>
        </div>
      )}

      {!zenMode && !standalone && (
        <PageHeader
          title="全协议运维终端（SSH / SFTP / Telnet / 串口 / Shell）"
          subtitle="后台永久常驻防断开 + 桌面独立窗口弹出 · 自动 UTF-8/GBK + 一键获取 LLDP/CDP 邻居 + 同会话 SFTP"
          back
          badge={<Pill tone={native ? 'ok' : 'warn'}>{native ? '常驻保活' : '仅客户端可用'}</Pill>}
          actions={
            native ? (
              <div className="row-wrap" style={{ gap: 6 }}>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => setShowConnectForm((v) => !v)}
                >
                  <Plus size={14} />
                  {showConnectForm ? '收起新建连接' : '新建会话'}
                </button>
                {!mobileNative && (
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() =>
                      void popOutTerminalWindow(
                        activeTab && activeTab.status === 'open' ? activeTab.sessionId : undefined,
                        activeTab && activeTab.status === 'open' ? activeTab.title : undefined,
                      )
                    }
                    title={
                      activeTab && activeTab.status === 'open'
                        ? '将当前在线会话无感弹出到独立桌面窗口（不断线，可双屏使用）'
                        : '打开独立终端桌面窗口（无侧边栏干扰）'
                    }
                  >
                    <ExternalLink size={14} />
                    {activeTab && activeTab.status === 'open' ? '弹出独立窗口' : '独立窗口'}
                  </button>
                )}
                {activeTab && activeTab.status === 'open' && (
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={openNeighborModal}
                    title="一键采集或从屏幕解析当前设备的 LLDP / CDP 网络邻居并送入拓扑图"
                  >
                    <Network size={14} />
                    获取邻居
                  </button>
                )}
                {activeTab && activeTab.sftpSupported && activeTab.status === 'open' && (
                  <>
                    <button
                      type="button"
                      className={`btn btn-sm${sftpOpen ? ' btn-primary' : ''}`}
                      onClick={() => {
                        if (!sftpOpen) setLinuxMonOpen(false);
                        toggleSftp();
                      }}
                    >
                      <FolderOpen size={14} />
                      {sftpOpen ? '关闭 SFTP' : 'SFTP 文件管理'}
                    </button>
                    <button
                      type="button"
                      className={`btn btn-sm${tunnelModalOpen ? ' btn-primary' : ''}`}
                      onClick={() => setTunnelModalOpen(true)}
                    >
                      <Waypoints size={14} />
                      隧道 (-L/-D){tunnels.length > 0 ? ` (${tunnels.length})` : ''}
                    </button>
                    <button
                      type="button"
                      className={`btn btn-sm${linuxMonOpen ? ' btn-primary' : ''}`}
                      onClick={() => {
                        setLinuxMonOpen((v) => {
                          if (!v) setSftpOpen(false);
                          return !v;
                        });
                      }}
                    >
                      <Activity size={14} />
                      {linuxMonOpen ? '关闭监控' : 'Linux 监控'}
                    </button>
                  </>
                )}
              </div>
            ) : undefined
          }
        />
      )}

      {!native && (
        <Banner tone="warn">
          浏览器沙盒无法建立原生 SSH / Telnet / 串口或本机 PTY 会话，请在 NetPulse 客户端中使用。
        </Banner>
      )}
      {error && <Banner tone="err">{error}</Banner>}

      {/* Connection builder */}
      {native && showConnectForm && !zenMode && (
        <div className="card">
          {/* Crash-safe Last Session Restore Banner (Zero-Secret) */}
          {tabs.length === 0 && lastWorkspaceSnap && (
            <div
              className="row-wrap"
              style={{
                justifyContent: 'space-between',
                alignItems: 'center',
                gap: 8,
                padding: '8px 12px',
                marginBottom: 12,
                borderRadius: 9,
                border: '1px solid var(--accent-border)',
                background: 'var(--accent-soft)',
                fontSize: 12.2,
              }}
            >
              <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
                <RotateCcw size={13} style={{ color: 'var(--accent)' }} />
                <span>
                  检测到上次保存的工作区布局（<strong>{lastWorkspaceSnap.slots.length}</strong> 个会话 ·{' '}
                  {lastWorkspaceSnap.layoutMode === 'single' ? '单屏' : lastWorkspaceSnap.layoutMode}，无凭据）
                </span>
              </div>
              <div className="row" style={{ gap: 6 }}>
                <button
                  type="button"
                  className="btn btn-sm btn-primary"
                  onClick={() =>
                    void launchWorkspaceSlots(
                      lastWorkspaceSnap.slots,
                      lastWorkspaceSnap.layoutMode,
                      lastWorkspaceSnap.splitRatioX,
                      lastWorkspaceSnap.splitRatioY,
                      lastWorkspaceSnap.tabLayoutMode,
                    )
                  }
                >
                  恢复上次工作区
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => {
                    setLastWorkspaceSnap(null);
                    saveLastWorkspaceSnapshot(null);
                  }}
                >
                  忽略
                </button>
              </div>
            </div>
          )}

          {/* Pending Restore / Layout Template Queue */}
          {pendingRestoreSlots.length > 0 && (
            <div
              style={{
                padding: '8px 10px',
                marginBottom: 12,
                borderRadius: 9,
                border: '1px solid var(--border)',
                background: 'var(--surface-2)',
              }}
            >
              <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 6, gap: 6 }}>
                <span style={{ fontSize: 12, fontWeight: 600 }}>
                  待连接布局队列（点击任意设备填充参数，输入密码/私钥后点「打开终端会话」）：
                </span>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => setPendingRestoreSlots([])}
                >
                  清空队列
                </button>
              </div>
              <div className="row-wrap" style={{ gap: 6 }}>
                {pendingRestoreSlots.map((slot, idx) => {
                  const cm = getTabColorMeta(slot.colorTag);
                  return (
                    <button
                      key={`${slot.title}-${idx}`}
                      type="button"
                      className="chip"
                      style={{
                        borderColor: slot.colorTag && slot.colorTag !== 'none' ? cm.borderColor : undefined,
                      }}
                      onClick={() => {
                        setProtocol(slot.protocol);
                        if (slot.host) setHost(slot.host);
                        if (slot.port) setPort(String(slot.port));
                        if (slot.username) setUsername(slot.username);
                        if (slot.serialPort) setSerialPort(slot.serialPort);
                        if (slot.baudRate) setBaudRate(slot.baudRate);
                        if (slot.charset) setConnectCharset(slot.charset as TermCharset);
                        setConnectColorTag(slot.colorTag ?? 'none');
                        setPendingRestoreSlots((prev) => prev.filter((_, i) => i !== idx));
                        toast(`已填充 ${slot.title}，补充凭据后连接即可`);
                      }}
                    >
                      <span
                        style={{
                          width: 7,
                          height: 7,
                          borderRadius: '50%',
                          background: cm.dotColor,
                        }}
                      />
                      <span className="mono">{slot.protocol.toUpperCase()}</span> {slot.title}
                    </button>
                  );
                })}
              </div>
            </div>
          )}

          <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 12, gap: 8 }}>
            <div className="seg">
              <button
                type="button"
                className={`seg-btn${protocol === 'ssh' ? ' active' : ''}`}
                onClick={() => switchProtocol('ssh')}
              >
                <KeyRound size={13} /> SSH + SFTP
              </button>
              <button
                type="button"
                className={`seg-btn${protocol === 'telnet' ? ' active' : ''}`}
                onClick={() => switchProtocol('telnet')}
              >
                <TerminalIcon size={13} /> Telnet
              </button>
              {!mobileNative && (
                <>
                  <button
                    type="button"
                    className={`seg-btn${protocol === 'serial' ? ' active' : ''}`}
                    onClick={() => switchProtocol('serial')}
                  >
                    <Usb size={13} /> 串口 Console
                  </button>
                  <button
                    type="button"
                    className={`seg-btn${protocol === 'local' ? ' active' : ''}`}
                    onClick={() => switchProtocol('local')}
                  >
                    <HardDrive size={13} /> 本地 Shell
                  </button>
                </>
              )}
            </div>

            <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
              {protocol === 'telnet' && (
                <Pill tone="warn" sq>
                  明文协议 · 仅限内网/带外管理
                </Pill>
              )}
              <Pill tone="neutral" sq>
                密码与私钥仅存内存，不落盘
              </Pill>
            </div>
          </div>

          {protocol === 'ssh' && (
            <div className="stack" style={{ gap: 10 }}>
              <div className="grid-3">
                <div>
                  <label className="field-label">主机 IP / 域名</label>
                  <input
                    className="input mono"
                    value={host}
                    onChange={(e) => setHost(e.target.value)}
                    placeholder="192.168.1.1"
                  />
                </div>
                <div>
                  <label className="field-label">端口</label>
                  <input
                    className="input mono"
                    value={port}
                    onChange={(e) => setPort(e.target.value)}
                    placeholder="22"
                  />
                </div>
                <div>
                  <label className="field-label">用户名</label>
                  <input
                    className="input mono"
                    value={username}
                    onChange={(e) => setUsername(e.target.value)}
                    placeholder="admin / root"
                  />
                </div>
              </div>

              <div className="row-wrap" style={{ gap: 10, alignItems: 'center' }}>
                <div className="seg">
                  <button
                    type="button"
                    className={`seg-btn${authMode === 'password' ? ' active' : ''}`}
                    onClick={() => setAuthMode('password')}
                  >
                    口令认证
                  </button>
                  <button
                    type="button"
                    className={`seg-btn${authMode === 'key' ? ' active' : ''}`}
                    onClick={() => setAuthMode('key')}
                  >
                    私钥认证 (PEM / OpenSSH / PPK)
                  </button>
                </div>
                <div className="row" style={{ gap: 6, marginLeft: 'auto', alignItems: 'center' }}>
                  <span style={{ fontSize: 12, color: 'var(--muted)' }}>编码</span>
                  <select
                    className="select select-sm mono"
                    style={{ width: 155 }}
                    value={connectCharset}
                    onChange={(e) => setConnectCharset(e.target.value as TermCharset)}
                  >
                    {CHARSET_OPTIONS.map((c) => (
                      <option key={c.value} value={c.value}>
                        {c.label}
                      </option>
                    ))}
                  </select>
                  <span style={{ fontSize: 12, color: 'var(--muted)' }}>心跳(秒)</span>
                  <input
                    type="number"
                    className="input input-sm mono"
                    style={{ width: 68 }}
                    min={0}
                    max={300}
                    value={antiIdleSec}
                    onChange={(e) => setAntiIdleSec(Math.max(0, Number(e.target.value) || 0))}
                  />
                </div>
              </div>

              {authMode === 'password' ? (
                <div>
                  <label className="field-label">登录密码（支持 password 与 keyboard-interactive）</label>
                  <input
                    type="password"
                    className="input mono"
                    value={password}
                    onChange={(e) => setPassword(e.target.value)}
                    onKeyDown={(e) => e.key === 'Enter' && void openSession()}
                    placeholder="输入密码（仅本次会话内存使用）"
                  />
                </div>
              ) : (
                <div className="stack" style={{ gap: 8 }}>
                  <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
                    <label className="field-label" style={{ margin: 0 }}>
                      粘贴私钥内容或从本地选择 PEM / PPK 文件
                    </label>
                    <label className="btn btn-sm" style={{ cursor: 'pointer' }}>
                      选择私钥文件
                      <input type="file" style={{ display: 'none' }} onChange={handleLoadKeyFile} />
                    </label>
                  </div>
                  <textarea
                    className="input mono"
                    rows={4}
                    value={privateKeyPem}
                    onChange={(e) => setPrivateKeyPem(e.target.value)}
                    placeholder="-----BEGIN OPENSSH PRIVATE KEY----- 或 PuTTY-User-Key-File-2..."
                  />
                  <div>
                    <label className="field-label">私钥保护口令（无加密可留空）</label>
                    <input
                      type="password"
                      className="input mono"
                      value={keyPassphrase}
                      onChange={(e) => setKeyPassphrase(e.target.value)}
                      placeholder="Passphrase（可选）"
                    />
                  </div>
                </div>
              )}

              {/* Collapsible SSH ProxyJump Bastion */}
              <div style={{ paddingTop: 6, borderTop: '1px dashed var(--border)' }}>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => setShowJumpBox((v) => !v)}
                >
                  <Waypoints size={13} />
                  {showJumpBox ? '收起跳板机 (ProxyJump)' : jumpHost.trim() ? `跳板机：${jumpHost}` : '配置跳板机 (SSH ProxyJump，可选)'}
                </button>
                {showJumpBox && (
                  <div className="grid-4" style={{ marginTop: 8, gap: 8 }}>
                    <div>
                      <label className="field-label">跳板机 IP / 域名</label>
                      <input
                        className="input mono"
                        value={jumpHost}
                        onChange={(e) => setJumpHost(e.target.value)}
                        placeholder="bastion.corp.local"
                      />
                    </div>
                    <div>
                      <label className="field-label">跳板机端口</label>
                      <input
                        className="input mono"
                        value={jumpPort}
                        onChange={(e) => setJumpPort(e.target.value)}
                        placeholder="22"
                      />
                    </div>
                    <div>
                      <label className="field-label">跳板机用户名（留空同目标）</label>
                      <input
                        className="input mono"
                        value={jumpUsername}
                        onChange={(e) => setJumpUsername(e.target.value)}
                        placeholder={username || 'admin'}
                      />
                    </div>
                    <div>
                      <label className="field-label">跳板机密码（仅内存使用）</label>
                      <input
                        type="password"
                        className="input mono"
                        value={jumpPassword}
                        onChange={(e) => setJumpPassword(e.target.value)}
                        placeholder="留空则复用目标凭证"
                      />
                    </div>
                  </div>
                )}
              </div>
            </div>
          )}

          {protocol === 'telnet' && (
            <div className="grid-3">
              <div>
                <label className="field-label">设备 IP / 域名</label>
                <input
                  className="input mono"
                  value={host}
                  onChange={(e) => setHost(e.target.value)}
                  onKeyDown={(e) => e.key === 'Enter' && void openSession()}
                  placeholder="192.168.1.1"
                />
              </div>
              <div>
                <label className="field-label">Telnet 端口</label>
                <input
                  className="input mono"
                  value={port}
                  onChange={(e) => setPort(e.target.value)}
                  placeholder="23"
                />
              </div>
              <div>
                <label className="field-label">字符编码 / 防空闲心跳(秒)</label>
                <div className="row" style={{ gap: 6 }}>
                  <select
                    className="select mono"
                    style={{ flex: 1 }}
                    value={connectCharset}
                    onChange={(e) => setConnectCharset(e.target.value as TermCharset)}
                  >
                    {CHARSET_OPTIONS.map((c) => (
                      <option key={c.value} value={c.value}>
                        {c.label}
                      </option>
                    ))}
                  </select>
                  <input
                    type="number"
                    className="input mono"
                    style={{ width: 72 }}
                    min={0}
                    max={300}
                    value={antiIdleSec}
                    onChange={(e) => setAntiIdleSec(Math.max(0, Number(e.target.value) || 0))}
                    title="反空闲心跳间隔（秒，0 禁用）"
                  />
                </div>
              </div>
            </div>
          )}

          {protocol === 'serial' && (
            <div className="stack" style={{ gap: 10 }}>
              <div className="grid-3">
                <div>
                  <div className="row" style={{ justifyContent: 'space-between', marginBottom: 4 }}>
                    <label className="field-label" style={{ margin: 0 }}>
                      串口设备
                    </label>
                    <button
                      type="button"
                      className="btn btn-sm"
                      onClick={() => void refreshSerialPorts()}
                    >
                      <RefreshCw size={12} /> 刷新
                    </button>
                  </div>
                  {serialPorts.length > 0 ? (
                    <select
                      className="select mono"
                      value={serialPort}
                      onChange={(e) => setSerialPort(e.target.value)}
                    >
                      {serialPorts.map((sp) => (
                        <option key={sp.name} value={sp.name}>
                          {sp.name} ({sp.portType} · {sp.description})
                        </option>
                      ))}
                    </select>
                  ) : (
                    <input
                      className="input mono"
                      value={serialPort}
                      onChange={(e) => setSerialPort(e.target.value)}
                      placeholder="COM3 或 /dev/cu.usbserial-*"
                    />
                  )}
                </div>
                <div>
                  <label className="field-label">波特率（交换机 Console 默认 9600）</label>
                  <div className="row" style={{ gap: 6 }}>
                    <select
                      className="select mono"
                      style={{ flex: 1 }}
                      value={baudRate}
                      onChange={(e) => {
                        setBaudRate(Number(e.target.value));
                        setCustomBaud('');
                      }}
                    >
                      {BAUD_PRESETS.map((b) => (
                        <option key={b} value={b}>
                          {b} bps
                        </option>
                      ))}
                    </select>
                    <input
                      className="input mono"
                      style={{ width: 96 }}
                      value={customBaud}
                      onChange={(e) => setCustomBaud(e.target.value)}
                      placeholder="自定义"
                    />
                  </div>
                </div>
                <div>
                  <label className="field-label">字符编码</label>
                  <select
                    className="select mono"
                    value={connectCharset}
                    onChange={(e) => setConnectCharset(e.target.value as TermCharset)}
                  >
                    {CHARSET_OPTIONS.map((c) => (
                      <option key={c.value} value={c.value}>
                        {c.label}
                      </option>
                    ))}
                  </select>
                </div>
              </div>
              <div className="grid-4">
                <div>
                  <label className="field-label">数据位</label>
                  <select
                    className="select select-sm mono"
                    value={dataBits}
                    onChange={(e) => setDataBits(Number(e.target.value) as 5 | 6 | 7 | 8)}
                  >
                    <option value={8}>8 位</option>
                    <option value={7}>7 位</option>
                    <option value={6}>6 位</option>
                    <option value={5}>5 位</option>
                  </select>
                </div>
                <div>
                  <label className="field-label">校验位</label>
                  <select
                    className="select select-sm mono"
                    value={parity}
                    onChange={(e) => setParity(e.target.value as 'none' | 'odd' | 'even')}
                  >
                    <option value="none">None (无)</option>
                    <option value="odd">Odd (奇)</option>
                    <option value="even">Even (偶)</option>
                  </select>
                </div>
                <div>
                  <label className="field-label">停止位</label>
                  <select
                    className="select select-sm mono"
                    value={stopBits}
                    onChange={(e) => setStopBits(Number(e.target.value) as 1 | 2)}
                  >
                    <option value={1}>1 位</option>
                    <option value={2}>2 位</option>
                  </select>
                </div>
                <div>
                  <label className="field-label">流控</label>
                  <select
                    className="select select-sm mono"
                    value={flowControl}
                    onChange={(e) =>
                      setFlowControl(e.target.value as 'none' | 'software' | 'hardware')
                    }
                  >
                    <option value="none">无流控</option>
                    <option value="hardware">RTS / CTS</option>
                    <option value="software">XON / XOFF</option>
                  </select>
                </div>
              </div>
            </div>
          )}

          {protocol === 'local' && (
            <div className="grid-2">
              <div>
                <label className="field-label">Shell 路径（留空自动调用默认 zsh / bash / PowerShell）</label>
                <input
                  className="input mono"
                  value={localShell}
                  onChange={(e) => setLocalShell(e.target.value)}
                  onKeyDown={(e) => e.key === 'Enter' && void openSession()}
                  placeholder="留空自动检测"
                />
              </div>
              <div>
                <label className="field-label">字符编码</label>
                <select
                  className="select mono"
                  value={connectCharset}
                  onChange={(e) => setConnectCharset(e.target.value as TermCharset)}
                >
                  {CHARSET_OPTIONS.map((c) => (
                    <option key={c.value} value={c.value}>
                      {c.label}
                    </option>
                  ))}
                </select>
              </div>
            </div>
          )}

          <div
            className="row-wrap"
            style={{ justifyContent: 'space-between', alignItems: 'center', marginTop: 14, gap: 8 }}
          >
            <div className="row-wrap" style={{ gap: 8, flex: 1, minWidth: 260, alignItems: 'center' }}>
              <input
                className="input"
                style={{ maxWidth: 150 }}
                value={profileName}
                onChange={(e) => setProfileName(e.target.value)}
                placeholder="模板名（可选）"
              />
              <input
                className="input"
                style={{ maxWidth: 115 }}
                value={profileGroup}
                onChange={(e) => setProfileGroup(e.target.value)}
                placeholder="分组名"
              />
              <select
                className="select"
                style={{ width: 130 }}
                value={connectColorTag}
                title="环境色标（生产环境自动红色边框防误操作）"
                onChange={(e) => setConnectColorTag(e.target.value as TabColorTag)}
              >
                {TAB_COLOR_TAGS.map((c) => (
                  <option key={c.id} value={c.id}>
                    {c.label}
                  </option>
                ))}
              </select>
              <button type="button" className="btn" onClick={handleSaveProfile}>
                <Bookmark size={14} /> 保存模板
              </button>
              {sshConfigIdentityHint && protocol === 'ssh' && (
                <button
                  type="button"
                  className="btn"
                  onClick={() => void handleLoadSshIdentityFromPath(sshConfigIdentityHint)}
                  title={`仅读取 ~/.ssh/ 下私钥到当前内存：${sshConfigIdentityHint}`}
                >
                  <KeyRound size={14} /> 读取 {sshConfigIdentityHint.split(/[\\/]/).pop()}
                </button>
              )}
            </div>
            <button
              type="button"
              className="btn btn-cta"
              onClick={() => void openSession()}
              disabled={connecting}
            >
              <TerminalIcon size={14} />
              {connecting ? '正在建立连接...' : '打开终端会话'}
            </button>
          </div>

          {/* Saved session templates + ~/.ssh/config discovery + saved workspace layout presets */}
          <div style={{ marginTop: 12, paddingTop: 10, borderTop: '1px solid var(--border)' }}>
            <div
              className="row-wrap"
              style={{ justifyContent: 'space-between', alignItems: 'center', marginBottom: 8, gap: 6 }}
            >
              <div className="row-wrap" style={{ gap: 6, alignItems: 'center', flex: '1 1 260px' }}>
                <div style={{ position: 'relative', minWidth: 190, flex: '0 1 250px' }}>
                  <Search
                    size={12}
                    style={{
                      position: 'absolute',
                      left: 9,
                      top: '50%',
                      transform: 'translateY(-50%)',
                      color: 'var(--muted)',
                      pointerEvents: 'none',
                    }}
                  />
                  <input
                    className="input input-sm"
                    style={{ paddingLeft: 26, width: '100%' }}
                    value={hostSearch}
                    onChange={(e) => setHostSearch(e.target.value)}
                    placeholder="快搜模板 / ~/.ssh/config（别名、IP、用户）"
                  />
                </div>
                {profileGroups.map((g) => (
                  <button
                    key={g}
                    type="button"
                    className={`chip${profileGroupFilter === g ? ' active' : ''}`}
                    style={{ fontSize: 11.5 }}
                    onClick={() => setProfileGroupFilter(g)}
                  >
                    {g}
                  </button>
                ))}
              </div>
              <div className="row" style={{ gap: 6 }}>
                {!mobileNative && (
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => {
                      void refreshSshConfig().then(() =>
                        toast(`已刷新 ~/.ssh/config（识别到 ${sshConfigHosts.length} 台主机）`),
                      );
                    }}
                    title="重新解析本机 ~/.ssh/config 主机清单"
                  >
                    <RefreshCw size={12} /> ~/.ssh/config
                  </button>
                )}
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => void handleExportProfilesJson()}
                  disabled={profiles.length === 0}
                >
                  <Copy size={12} /> 导出 JSON
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => setImportProfileOpen(true)}
                >
                  <Upload size={12} /> 导入 JSON
                </button>
              </div>
            </div>
            {visibleProfiles.length === 0 ? (
              <div style={{ fontSize: 12, color: 'var(--muted)' }}>
                {hostSearch.trim()
                  ? '没有匹配的已保存模板。'
                  : '暂无模板，填好主机参数后点击「保存模板」即可归档（不存密码/私钥）。'}
              </div>
            ) : (
              <DndContext
                sensors={termDndSensors}
                collisionDetection={closestCenter}
                onDragEnd={handleProfileDragEnd}
              >
                <SortableContext items={visibleProfiles.map((p) => p.id)} strategy={rectSortingStrategy}>
                  <div className="row-wrap" style={{ gap: 6 }}>
                    {visibleProfiles.map((p) => (
                      <SortableProfileChip
                        key={p.id}
                        profile={p}
                        onApply={() => applyProfile(p)}
                        onDelete={() => deleteProfile(p.id)}
                      />
                    ))}
                  </div>
                </SortableContext>
              </DndContext>
            )}

            {/* Auto-discovered ~/.ssh/config hosts */}
            {visibleSshConfigHosts.length > 0 && (
              <div style={{ marginTop: 10, paddingTop: 8, borderTop: '1px dashed var(--border)' }}>
                <div style={{ fontSize: 11.5, color: 'var(--muted)', marginBottom: 6 }}>
                  本机 <span className="mono">~/.ssh/config</span> 自动发现（{visibleSshConfigHosts.length} 台 · 点击一键填充连接参数）：
                </div>
                <div className="row-wrap" style={{ gap: 6 }}>
                  {visibleSshConfigHosts.slice(0, 24).map((h) => (
                    <button
                      key={`${h.sourceFile}:${h.alias}`}
                      type="button"
                      className="chip"
                      title={`${h.user ? `${h.user}@` : ''}${h.hostName}:${h.port}${h.proxyJump ? ` · Jump: ${h.proxyJump}` : ''}${h.identityFile ? ` · Key: ${h.identityFile}` : ''}`}
                      onClick={() => applySshConfigHost(h)}
                    >
                      <KeyRound size={11} style={{ color: 'var(--accent)' }} />
                      <span className="mono" style={{ fontWeight: 600 }}>{h.alias}</span>
                      <span className="mono" style={{ fontSize: 10.5, color: 'var(--muted)' }}>
                        {h.hostName !== h.alias ? h.hostName : `:${h.port}`}
                      </span>
                      {h.proxyJump && (
                        <span style={{ fontSize: 10, color: 'var(--violet)' }}>Jump</span>
                      )}
                    </button>
                  ))}
                </div>
              </div>
            )}

            {/* Saved multi-pane workspace layout templates */}
            {workspaceTemplates.length > 0 && (
              <div style={{ marginTop: 10, paddingTop: 8, borderTop: '1px dashed var(--border)' }}>
                <div style={{ fontSize: 11.5, color: 'var(--muted)', marginBottom: 6 }}>
                  已保存分屏工作区布局（一键恢复多机布局与色标）：
                </div>
                <div className="row-wrap" style={{ gap: 6 }}>
                  {workspaceTemplates.map((tpl) => (
                    <span
                      key={tpl.id}
                      className="chip"
                      style={{ display: 'inline-flex', alignItems: 'center', gap: 5, paddingRight: 6 }}
                    >
                      <button
                        type="button"
                        style={{
                          background: 'none',
                          border: 0,
                          color: 'inherit',
                          cursor: 'pointer',
                          font: 'inherit',
                          padding: 0,
                          display: 'inline-flex',
                          alignItems: 'center',
                          gap: 5,
                        }}
                        onClick={() =>
                          void launchWorkspaceSlots(
                            tpl.slots,
                            tpl.layoutMode,
                            tpl.splitRatioX,
                            tpl.splitRatioY,
                          )
                        }
                      >
                        <LayoutGrid size={11} style={{ color: 'var(--accent)' }} />
                        <span>{tpl.name}</span>
                        <span className="mono" style={{ fontSize: 10.5, color: 'var(--muted)' }}>
                          {tpl.slots.length}屏
                        </span>
                      </button>
                      <button
                        type="button"
                        aria-label="删除布局模板"
                        style={{
                          background: 'none',
                          border: 0,
                          color: 'var(--muted)',
                          cursor: 'pointer',
                          padding: 0,
                          display: 'flex',
                        }}
                        onClick={() => deleteLayoutTemplate(tpl.id)}
                      >
                        <X size={11} />
                      </button>
                    </span>
                  ))}
                </div>
              </div>
            )}
          </div>
        </div>
      )}

      {/* Active multi-tab terminal workspace */}
      {tabs.length > 0 && (
        <div
          className="card card-tight"
          style={
            zenMode
              ? {
                  position: 'fixed',
                  inset: 0,
                  zIndex: 65,
                  borderRadius: 0,
                  margin: 0,
                  padding: 10,
                  display: 'flex',
                  flexDirection: 'column',
                  gap: 8,
                  background: 'var(--surface)',
                }
              : { padding: 12, display: 'flex', flexDirection: 'column', gap: 8 }
          }
        >
          {/* Row 1: Top Tabs (or Compact Header when Left Session Sidebar active) + Multi-Pane Split / Zen / Reconnect */}
          <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
            <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
              {tabLayoutMode === 'top' ? (
                tabs.map((t) => {
                  const isActive = t.sessionId === activeId;
                  const cm = getTabColorMeta(t.colorTag);
                  const hasColor = t.colorTag !== 'none';
                  return (
                    <div
                      key={t.sessionId}
                      className={`chip${isActive ? ' active' : ''}`}
                      title={
                        t.attentionMsg
                          ? `${t.title} · 🔔 ${t.attentionMsg}`
                          : hasColor
                            ? `${t.title} · ${cm.label}`
                            : t.title
                      }
                      style={{
                        display: 'inline-flex',
                        alignItems: 'center',
                        gap: 6,
                        cursor: 'pointer',
                        borderColor: hasColor ? cm.borderColor : undefined,
                        background: hasColor && !isActive ? cm.bgTint : undefined,
                      }}
                      onClick={() => selectTab(t.sessionId)}
                    >
                      <span
                        style={{
                          width: 7,
                          height: 7,
                          borderRadius: '50%',
                          background:
                            t.status !== 'open'
                              ? 'var(--muted)'
                              : hasColor
                                ? cm.dotColor
                                : 'var(--ok)',
                        }}
                      />
                      {hasColor && (
                        <span style={{ fontSize: 10, fontWeight: 700, color: cm.dotColor }}>
                          {cm.shortLabel}
                        </span>
                      )}
                      <span className="mono" style={{ fontSize: 12 }}>
                        {t.title}
                      </span>
                      {t.attentionMsg ? (
                        <span
                          title={t.attentionMsg}
                          style={{
                            display: 'inline-flex',
                            alignItems: 'center',
                            gap: 2,
                            color: 'var(--warn)',
                            fontSize: 10,
                            fontWeight: 700,
                          }}
                        >
                          <Bell size={10} />
                        </span>
                      ) : t.unread && !isActive ? (
                        <span className="term-attention-dot" title="后台有新输出" />
                      ) : null}
                      {t.recordingPath && (
                        <span style={{ color: 'var(--err)', fontSize: 10, fontWeight: 700 }}>●REC</span>
                      )}
                      {!standalone && !mobileNative && native && t.status === 'open' && (
                        <button
                          type="button"
                          aria-label="弹出到独立窗口"
                          title="无感弹出到独立终端窗口（不断线）"
                          style={{
                            background: 'none',
                            border: 0,
                            color: 'inherit',
                            cursor: 'pointer',
                            display: 'flex',
                            padding: 0,
                            opacity: 0.78,
                          }}
                          onClick={(e) => {
                            e.stopPropagation();
                            void popOutTerminalWindow(t.sessionId, t.title);
                          }}
                        >
                          <ExternalLink size={11} />
                        </button>
                      )}
                      <button
                        type="button"
                        aria-label="关闭标签"
                        style={{
                          background: 'none',
                          border: 0,
                          color: 'inherit',
                          cursor: 'pointer',
                          display: 'flex',
                          padding: 0,
                        }}
                        onClick={(e) => {
                          e.stopPropagation();
                          void closeTab(t.sessionId);
                        }}
                      >
                        <X size={12} />
                      </button>
                    </div>
                  );
                })
              ) : (
                <div className="row" style={{ gap: 6, alignItems: 'center' }}>
                  <Pill tone="accent" sq>侧栏会话树 · {tabs.length} 台</Pill>
                  {activeTab && (
                    <span className="mono" style={{ fontSize: 12.5, fontWeight: 700 }}>
                      {activeTab.title}
                    </span>
                  )}
                </div>
              )}
              {zenMode && (
                <button
                  type="button"
                  className="wb-tab-plus"
                  style={{ width: 26, height: 26, borderRadius: 7 }}
                  title="新建终端会话"
                  aria-label="新建终端会话"
                  onClick={() => {
                    setZenMode(false);
                    setShowConnectForm(true);
                  }}
                >
                  <Plus size={14} />
                </button>
              )}
            </div>

            <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
              {activeTab && activeTab.status === 'closed' && (
                <button
                  type="button"
                  className="btn btn-sm btn-primary"
                  onClick={() => void reconnectTab(activeTab)}
                  disabled={connecting}
                >
                  <RotateCcw size={12} /> 断线重连
                </button>
              )}
              {activeTab && (
                <select
                  className="select select-sm"
                  style={{
                    width: 96,
                    borderColor:
                      activeTab.colorTag !== 'none'
                        ? getTabColorMeta(activeTab.colorTag).borderColor
                        : undefined,
                  }}
                  title="标记当前会话环境色标（生产环境红框防误操）"
                  value={activeTab.colorTag}
                  onChange={(e) => {
                    const nextTag = e.target.value as TabColorTag;
                    updateTab(activeTab.sessionId, (t) => ({ ...t, colorTag: nextTag }));
                    toast(`已标记当前会话：${getTabColorMeta(nextTag).label}`);
                  }}
                >
                  {TAB_COLOR_TAGS.map((c) => (
                    <option key={c.id} value={c.id}>
                      色标:{c.shortLabel}
                    </option>
                  ))}
                </select>
              )}
              {!mobileNative && (
                <button
                  type="button"
                  className={`btn btn-sm${tabLayoutMode === 'sidebar' ? ' btn-primary' : ''}`}
                  onClick={() => setTabLayoutMode((m) => (m === 'top' ? 'sidebar' : 'top'))}
                  title="切换顶部标签栏 / 左侧会话列表（多设备管理更清爽）"
                >
                  <PanelLeft size={13} /> {tabLayoutMode === 'sidebar' ? '顶部标签' : '侧栏会话'}
                </button>
              )}
              {tabs.length >= 2 && (
                <>
                  <select
                    className="select select-sm"
                    style={{ width: 112 }}
                    aria-label="选择分屏布局"
                    title="多窗格自由分屏（支持拖拽分割线调比例与 Ctrl+Alt+Shift+方向键 换位）"
                    value={splitLayout}
                    onChange={(e) => {
                      const next = e.target.value as SplitLayoutMode;
                      setSplitLayout(next);
                      setPaneZoomed(false);
                      if (next !== 'single') {
                        setSftpOpen(false);
                        setLinuxMonOpen(false);
                      }
                    }}
                  >
                    <option value="single">单屏视图</option>
                    <option value="cols-2">左右双分屏</option>
                    <option value="rows-2">上下双分屏</option>
                    <option value="grid-3" disabled={tabs.length < 3}>
                      左主右二 (3屏)
                    </option>
                    <option value="grid-4" disabled={tabs.length < 4}>
                      四宫格 (2×2)
                    </option>
                  </select>
                  {splitLayout !== 'single' && (
                    <button
                      type="button"
                      className={`btn btn-sm${paneZoomed ? ' btn-primary' : ''}`}
                      onClick={() => setPaneZoomed((z) => !z)}
                      title="临时放大当前聚焦窗格（再次点击恢复分屏）"
                    >
                      <Columns2 size={12} /> {paneZoomed ? '恢复分屏' : '聚焦单窗'}
                    </button>
                  )}
                </>
              )}
              {tabs.length >= 1 && !standalone && (
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={saveCurrentLayoutTemplate}
                  title="将当前多机分屏组合保存为无凭据工作区模板"
                >
                  <LayoutGrid size={12} /> 存布局
                </button>
              )}
              <button
                type="button"
                className={`btn btn-sm${zenMode ? ' btn-primary' : ''}`}
                onClick={() => setZenMode((v) => !v)}
                title="专注全屏模式 (F11)"
              >
                {zenMode ? <Minimize2 size={13} /> : <Maximize2 size={13} />}
                {zenMode ? '退出专注 (F11)' : '专注'}
              </button>
            </div>
          </div>

          {/* Row 2: Active Tab Action Toolbar (uniform .btn-sm / .select-sm) */}
          {activeTab && (
            <div
              className="row-wrap"
              style={{
                justifyContent: 'space-between',
                alignItems: 'center',
                gap: 6,
                paddingBottom: 6,
                borderBottom: '1px solid var(--border)',
              }}
            >
              <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
                <select
                  className="select select-sm mono"
                  style={{ width: 145 }}
                  value={activeTab.charset}
                  title="实时切换当前会话字符编码"
                  onChange={(e) => {
                    const cs = e.target.value as TermCharset;
                    updateTab(activeTab.sessionId, (t) => ({ ...t, charset: cs }));
                    void nativeBridge.termSetCharset(activeTab.sessionId, cs).catch(() => {});
                    toast(`已切换编码：${CHARSET_OPTIONS.find((x) => x.value === cs)?.label}`);
                  }}
                >
                  {CHARSET_OPTIONS.map((c) => (
                    <option key={c.value} value={c.value}>
                      {c.label}
                    </option>
                  ))}
                </select>

                {/* Prominent 1-click Vanilla vs Enhanced CRT/OMZ switch */}
                <div
                  className="seg"
                  title="一键在「彩色增强（CRT 高亮 + OMZ 视图提示符 + 命令补全）」与「原版纯净（100% 原始无着色）」之间切换"
                >
                  <button
                    type="button"
                    className={`seg-btn${!pureVanillaMode ? ' active' : ''}`}
                    style={{ padding: '4px 8px', fontSize: 11.5 }}
                    onClick={() => {
                      if (pureVanillaMode) {
                        setPureVanillaMode(false);
                        toast('已开启 CRT / OMZ 增强模式');
                      }
                    }}
                  >
                    彩色增强
                  </button>
                  <button
                    type="button"
                    className={`seg-btn${pureVanillaMode ? ' active' : ''}`}
                    style={{ padding: '4px 8px', fontSize: 11.5 }}
                    onClick={() => {
                      if (!pureVanillaMode) {
                        setPureVanillaMode(true);
                        toast('已切回原版纯净模式（关闭所有着色、提示符与补全）');
                      }
                    }}
                  >
                    原版纯净
                  </button>
                </div>

                {!pureVanillaMode && (
                  <select
                    className="select select-sm"
                    style={{ width: 112 }}
                    value={highlightPreset}
                    title="快速切换关键词高亮预设"
                    onChange={(e) => {
                      const val = e.target.value as HighlightPresetId;
                      if (val === 'custom') {
                        setHighlightModalOpen(true);
                      } else {
                        switchHighlightPresetQuick(val);
                      }
                    }}
                  >
                    <option value="crt-network">CRT 全彩</option>
                    <option value="omz-devops">OMZ 日志</option>
                    <option value="classic-6">轻量经典</option>
                    {highlightPreset === 'custom' && <option value="custom">自定义/INI</option>}
                    <option value="off">关闭高亮</option>
                  </select>
                )}

                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => setHighlightModalOpen(true)}
                  title="切换 6 套终端主题、导入 SecureCRT .ini 或微调高亮/OMZ 开关"
                >
                  <Palette size={12} /> 外观
                </button>

                {/* Font Zoom Control */}
                <div className="seg" title="字号缩放 (Ctrl+滚轮 / Ctrl±0)">
                  <button
                    type="button"
                    className="seg-btn"
                    style={{ padding: '4px 7px' }}
                    onClick={() => handleZoom(-1)}
                  >
                    A-
                  </button>
                  <button
                    type="button"
                    className="seg-btn"
                    style={{ padding: '4px 7px' }}
                    onClick={() => handleZoom('reset')}
                  >
                    {fontSize}px
                  </button>
                  <button
                    type="button"
                    className="seg-btn"
                    style={{ padding: '4px 7px' }}
                    onClick={() => handleZoom(1)}
                  >
                    A+
                  </button>
                </div>

                <span className="mono" style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                  {activeTab.dims.cols}×{activeTab.dims.rows}
                </span>

                {/* Visible 1-click Backspace & Local Echo toggles (prevents hunting in More menu) */}
                <button
                  type="button"
                  className={`btn btn-sm${activeTab.backspaceAsBs ? ' btn-primary' : ''}`}
                  onClick={() => {
                    const nextBs = !activeTab.backspaceAsBs;
                    updateTab(activeTab.sessionId, (t) => ({ ...t, backspaceAsBs: nextBs }));
                    toast(
                      nextBs
                        ? '已切换退格键为 BS (0x08) / Delete→0x7F（适配 Telnet、串口与华三/华为/思科设备）'
                        : '已切换退格键为 DEL (0x7F) / Delete→ESC[3~（适配 SSH 与 Linux）',
                    );
                  }}
                  title="一键切换退格键发送码：Telnet/串口/交换机推荐 BS(0x08)，SSH/Linux 推荐 DEL(0x7F)"
                >
                  退格:{activeTab.backspaceAsBs ? 'BS' : 'DEL'}
                </button>
                <button
                  type="button"
                  className={`btn btn-sm${activeTab.localEcho ? ' btn-primary' : ''}`}
                  onClick={() => {
                    const nextEcho = !activeTab.localEcho;
                    updateTab(activeTab.sessionId, (t) => ({ ...t, localEcho: nextEcho }));
                    toast(nextEcho ? '已开启本地回显（若出现双字请关闭）' : '已关闭本地回显');
                  }}
                  title="若输入字符屏幕不显示（常见于部分串口或半双工 Telnet），可开启本地回显"
                >
                  回显{activeTab.localEcho ? '开' : ''}
                </button>

                {activeTab.hostFingerprint && (
                  <Pill tone="ok" sq mono title="SSH 主机公钥 SHA-256 指纹">
                    {activeTab.hostFingerprint.slice(0, 22)}…
                  </Pill>
                )}
              </div>

              <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={async () => {
                    const api = termApisRef.current.get(activeTab.sessionId);
                    const sel = api?.getSelection();
                    const txt = sel || stripAnsi(api?.getTranscript() ?? '');
                    if (txt && (await copyText(txt))) {
                      toast(sel ? '已复制选中文本' : '已复制会话输出日志');
                    }
                  }}
                >
                  <Copy size={12} /> 复制日志
                </button>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => setLogModalMode('export')}
                >
                  <Download size={12} /> 导出日志
                </button>
                {activeTab.recordingPath ? (
                  <button
                    type="button"
                    className="btn btn-sm btn-danger"
                    onClick={() => void handleStopLiveRecord(activeTab.sessionId)}
                  >
                    <Radio size={12} /> ● 停止录制
                  </button>
                ) : (
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => setLogModalMode('record')}
                    disabled={activeTab.status !== 'open'}
                  >
                    <Radio size={12} /> 录制
                  </button>
                )}
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => {
                    if (navigator.clipboard?.readText) {
                      void navigator.clipboard
                        .readText()
                        .then((txt) => {
                          if (txt) handleSmartPaste(activeTab.sessionId, txt);
                          else toast('剪贴板为空');
                        })
                        .catch(() => toast('无法读取剪贴板，请直接按 Ctrl+V'));
                    }
                  }}
                >
                  粘贴
                </button>
                <button
                  type="button"
                  className={`btn btn-sm${showBroadcast ? ' btn-danger' : ''}`}
                  onClick={() => setShowBroadcast((v) => !v)}
                  title="打开/关闭多终端命令广播条"
                >
                  广播
                </button>

                {/* More options dropdown */}
                <div ref={moreMenuRef} style={{ position: 'relative' }}>
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => setMoreMenuOpen((v) => !v)}
                    title="更多终端工具与选项"
                  >
                    <MoreHorizontal size={14} /> 更多
                  </button>
                  {moreMenuOpen && (
                    <div
                      className="card"
                      style={{
                        position: 'absolute',
                        right: 0,
                        top: 'calc(100% + 6px)',
                        zIndex: 75,
                        width: 245,
                        padding: 6,
                        margin: 0,
                        boxShadow: '0 16px 40px rgba(0,0,0,0.28)',
                        display: 'flex',
                        flexDirection: 'column',
                        gap: 2,
                      }}
                    >
                      {[
                        {
                          label: `${showSearch ? '✓ ' : ''}缓冲搜索 (Ctrl+Shift+F / ⌘F)`,
                          action: () => {
                            setShowSearch((v) => !v);
                            requestAnimationFrame(() => searchInputRef.current?.focus());
                          },
                        },
                        {
                          label: '安全慢粘贴…',
                          action: () => setSlowPasteModalText(cmdText),
                        },
                        {
                          label: '抓取配置快照…',
                          action: () => openSnapshotCapture(activeTab.sessionId),
                        },
                        {
                          label: '送入配置 Diff (A 变更前)',
                          action: () => sendToDiff(activeTab.sessionId, 'before'),
                        },
                        {
                          label: '送入配置 Diff (B 变更后)',
                          action: () => sendToDiff(activeTab.sessionId, 'after'),
                        },
                        { divider: true },
                        {
                          label: `${!pureVanillaMode && activeTab.highlightEnabled && highlightPreset !== 'off' ? '✓ ' : ''}本标签关键词高亮`,
                          action: () => {
                            if (pureVanillaMode) setPureVanillaMode(false);
                            updateTab(activeTab.sessionId, (t) => ({
                              ...t,
                              highlightEnabled: !t.highlightEnabled,
                            }));
                          },
                        },
                        {
                          label: `${effectivePromptAccent ? '✓ ' : ''}OMZ 视图提示符着色`,
                          action: () => {
                            if (pureVanillaMode) setPureVanillaMode(false);
                            setPromptAccentEnabled((v) => !v);
                          },
                        },
                        {
                          label: `${!pureVanillaMode && autosuggestEnabled ? '✓ ' : ''}底部命令 Tab 智能补全`,
                          action: () => {
                            if (pureVanillaMode) setPureVanillaMode(false);
                            setAutosuggestEnabled((v) => !v);
                          },
                        },
                        {
                          label: '外观主题 / 导入 CRT .ini…',
                          action: () => setHighlightModalOpen(true),
                        },
                        {
                          label: `${activeTab.timestampsEnabled ? '✓ ' : ''}行时间戳 ([HH:mm:ss])`,
                          action: () =>
                            updateTab(activeTab.sessionId, (t) => ({
                              ...t,
                              timestampsEnabled: !t.timestampsEnabled,
                            })),
                        },
                        {
                          label: `${activeTab.localEcho ? '✓ ' : ''}本地回显 (Local Echo)`,
                          action: () =>
                            updateTab(activeTab.sessionId, (t) => ({
                              ...t,
                              localEcho: !t.localEcho,
                            })),
                        },
                        {
                          label: `退格键：${activeTab.backspaceAsBs ? 'BS (0x08)' : 'DEL (0x7F)'}`,
                          action: () =>
                            updateTab(activeTab.sessionId, (t) => ({
                              ...t,
                              backspaceAsBs: !t.backspaceAsBs,
                            })),
                        },
                        {
                          label: `回车换行符：${activeTab.lineEnding.toUpperCase()}`,
                          action: () => {
                            const order: LineEndingMode[] = ['cr', 'lf', 'crlf'];
                            const next =
                              order[(order.indexOf(activeTab.lineEnding) + 1) % order.length];
                            updateTab(activeTab.sessionId, (t) => ({ ...t, lineEnding: next }));
                            toast(`已切换回车换行符：${next.toUpperCase()}`);
                          },
                        },
                        {
                          label: rightClickDirectPaste
                            ? '✓ 右键：网工极速（切回菜单）'
                            : '右键：菜单（切换网工极速）',
                          action: () => {
                            setRightClickDirectPaste((v) => {
                              const next = !v;
                              toast(
                                next
                                  ? '已开启网工极速模式：选中自动复制，右键直接粘贴（Shift+右键开菜单）'
                                  : '已切回默认右键菜单模式',
                              );
                              return next;
                            });
                          },
                        },
                        { divider: true },
                        {
                          label: `${activeTab.hexMode ? '✓ ' : ''}Hex 十六进制诊断`,
                          action: () => {
                            const next = !activeTab.hexMode;
                            updateTab(activeTab.sessionId, (t) => ({ ...t, hexMode: next }));
                            void nativeBridge
                              .termSetHexMode(activeTab.sessionId, next)
                              .catch(() => {});
                          },
                        },
                        ...(activeTab.protocol === 'telnet' || activeTab.protocol === 'serial'
                          ? [
                              {
                                label: '发送 BREAK 中断信号',
                                action: () => {
                                  void nativeBridge
                                    .termSendBreak(activeTab.sessionId)
                                    .then(() => toast('已发送 BREAK 信号'))
                                    .catch(() => {});
                                },
                              },
                            ]
                          : []),
                        {
                          label: '滚动到底部',
                          action: () => termApisRef.current.get(activeTab.sessionId)?.scrollToBottom(),
                        },
                        {
                          label: '清空终端屏幕',
                          action: () => termApisRef.current.get(activeTab.sessionId)?.clear(),
                        },
                      ].map((item, idx) =>
                        'divider' in item ? (
                          <div
                            key={`div-${idx}`}
                            style={{ height: 1, background: 'var(--border)', margin: '3px 4px' }}
                          />
                        ) : (
                          <button
                            key={item.label}
                            type="button"
                            className="btn btn-sm btn-ghost"
                            style={{
                              justifyContent: 'flex-start',
                              width: '100%',
                              fontWeight: 500,
                              fontSize: 12.5,
                              height: 30,
                            }}
                            onClick={() => {
                              setMoreMenuOpen(false);
                              item.action();
                            }}
                          >
                            {item.label}
                          </button>
                        ),
                      )}
                    </div>
                  )}
                </div>
              </div>
            </div>
          )}

          {/* Optional Buffer Search Bar */}
          {showSearch && activeTab && (
            <div
              className="row-wrap"
              style={{
                gap: 6,
                padding: '6px 10px',
                borderRadius: 8,
                background: 'var(--surface-2)',
                border: '1px solid var(--border)',
                alignItems: 'center',
              }}
            >
              <Search size={14} style={{ color: 'var(--muted)' }} />
              <input
                ref={searchInputRef}
                className="input input-sm mono"
                style={{ flex: 1, minWidth: 160 }}
                value={searchQuery}
                onChange={(e) => setSearchQuery(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === 'Enter') jumpSearch(e.shiftKey ? -1 : 1);
                  if (e.key === 'Escape') setShowSearch(false);
                }}
                placeholder="搜索终端缓冲内容..."
              />
              <span className="mono" style={{ fontSize: 12, color: 'var(--muted)' }}>
                {searchMatches.length > 0 ? `${searchIdx + 1} / ${searchMatches.length}` : '0 处匹配'}
              </span>
              <button
                type="button"
                className="btn btn-sm"
                disabled={searchMatches.length === 0}
                onClick={() => jumpSearch(-1)}
              >
                上一个
              </button>
              <button
                type="button"
                className="btn btn-sm"
                disabled={searchMatches.length === 0}
                onClick={() => jumpSearch(1)}
              >
                下一个
              </button>
              <button
                type="button"
                className="btn btn-sm btn-ghost"
                onClick={() => {
                  setShowSearch(false);
                  termApisRef.current.get(activeTab.sessionId)?.clearSelection();
                }}
              >
                <X size={13} />
              </button>
            </div>
          )}

          {/* Optional Multi-Tab Command Broadcast Bar */}
          {showBroadcast && (
            <div
              className="stack"
              style={{
                gap: 6,
                padding: '8px 10px',
                borderRadius: 8,
                background: 'var(--err-soft)',
                border: '1px solid var(--err)',
              }}
            >
              <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
                <span style={{ fontSize: 12, fontWeight: 700, color: 'var(--err)' }}>
                  多终端广播（发送前强制二次确认）
                </span>
                {connectedTabs.map((t) => {
                  const checked =
                    broadcastSelectedIds.length === 0 ||
                    broadcastSelectedIds.includes(t.sessionId);
                  return (
                    <label
                      key={t.sessionId}
                      className="row"
                      style={{ gap: 4, fontSize: 11.5, cursor: 'pointer' }}
                    >
                      <input
                        type="checkbox"
                        checked={checked}
                        onChange={() => {
                          setBroadcastSelectedIds((prev) => {
                            const base = prev.length === 0 ? connectedTabs.map((x) => x.sessionId) : prev;
                            return base.includes(t.sessionId)
                              ? base.filter((id) => id !== t.sessionId)
                              : [...base, t.sessionId];
                          });
                        }}
                      />
                      <span className="mono">{t.title}</span>
                    </label>
                  );
                })}
              </div>
              <div className="row" style={{ gap: 6 }}>
                <input
                  className="input input-sm mono"
                  style={{ flex: 1 }}
                  value={broadcastInput}
                  onChange={(e) => setBroadcastInput(e.target.value)}
                  onKeyDown={(e) => e.key === 'Enter' && initiateBroadcast()}
                  placeholder="输入要同时广播至已选终端的命令..."
                />
                <button
                  type="button"
                  className="btn btn-sm btn-danger"
                  onClick={initiateBroadcast}
                  disabled={!broadcastInput.trim()}
                >
                  <Send size={12} /> 广播发送
                </button>
              </div>
            </div>
          )}

          {/* Slow-paste active progress bar */}
          {slowPasteState && (
            <div
              className="row"
              style={{
                justifyContent: 'space-between',
                padding: '6px 10px',
                borderRadius: 8,
                background: 'var(--warn-soft)',
                border: '1px solid var(--warn)',
                fontSize: 12.5,
              }}
            >
              <span>
                安全慢粘贴进行中：{slowPasteState.sent} / {slowPasteState.total} 行
              </span>
              <button
                type="button"
                className="btn btn-sm btn-danger"
                onClick={() => {
                  slowPasteCancelRef.current = true;
                  toast('已中止慢粘贴');
                }}
              >
                中止发送
              </button>
            </div>
          )}

          {/* Main Terminal Viewport + Optional Left Session Sidebar + Multi-Pane Draggable Splits / SFTP Side Pane */}
          <div
            className="term-workspace-body"
            style={{
              flex: zenMode ? 1 : undefined,
              minHeight: zenMode ? 0 : undefined,
            }}
          >
            {tabLayoutMode === 'sidebar' && (
              <aside className="term-session-sidebar" style={{ height: paneHeight }}>
                <div className="row" style={{ justifyContent: 'space-between', padding: '0 2px 4px', borderBottom: '1px solid var(--border)' }}>
                  <span style={{ fontSize: 11.5, fontWeight: 700, color: 'var(--muted)' }}>
                    在线会话 ({tabs.length})
                  </span>
                  <button
                    type="button"
                    className="io-pane-btn"
                    onClick={() => {
                      setZenMode(false);
                      setShowConnectForm(true);
                    }}
                    title="新建连接"
                  >
                    <Plus size={11} /> 新建
                  </button>
                </div>
                {tabs.map((t) => {
                  const isActive = t.sessionId === activeId;
                  const cm = getTabColorMeta(t.colorTag);
                  const hasColor = t.colorTag !== 'none';
                  return (
                    <div
                      key={t.sessionId}
                      className={`term-sidebar-item${isActive ? ' active' : ''}`}
                      style={{
                        borderColor: hasColor ? cm.borderColor : undefined,
                        background: hasColor && !isActive ? cm.bgTint : undefined,
                      }}
                      onClick={() => selectTab(t.sessionId)}
                    >
                      <span
                        style={{
                          width: 8,
                          height: 8,
                          borderRadius: '50%',
                          flexShrink: 0,
                          background:
                            t.status !== 'open'
                              ? 'var(--muted)'
                              : hasColor
                                ? cm.dotColor
                                : 'var(--ok)',
                        }}
                      />
                      <div style={{ flex: 1, minWidth: 0 }}>
                        <div
                          className="mono"
                          style={{
                            fontSize: 12,
                            fontWeight: 600,
                            overflow: 'hidden',
                            textOverflow: 'ellipsis',
                            whiteSpace: 'nowrap',
                          }}
                        >
                          {t.title}
                        </div>
                        <div
                          style={{
                            fontSize: 10.5,
                            color: 'var(--muted)',
                            display: 'flex',
                            alignItems: 'center',
                            gap: 4,
                          }}
                        >
                          <span style={{ textTransform: 'uppercase' }}>{t.protocol}</span>
                          {hasColor && <span style={{ color: cm.dotColor, fontWeight: 700 }}>{cm.shortLabel}</span>}
                          {t.attentionMsg && <span style={{ color: 'var(--warn)' }}>🔔</span>}
                          {!t.attentionMsg && t.unread && !isActive && <span className="term-attention-dot" />}
                        </div>
                      </div>
                      <button
                        type="button"
                        aria-label="关闭会话"
                        style={{
                          background: 'none',
                          border: 0,
                          color: 'var(--muted)',
                          cursor: 'pointer',
                          padding: 2,
                          display: 'flex',
                        }}
                        onClick={(e) => {
                          e.stopPropagation();
                          void closeTab(t.sessionId);
                        }}
                      >
                        <X size={12} />
                      </button>
                    </div>
                  );
                })}
              </aside>
            )}

            <div
              style={{
                flex: 1,
                minWidth: 0,
                display: 'grid',
                gridTemplateColumns: sideDrawerActive
                  ? 'minmax(0, 1.35fr) minmax(290px, 0.85fr)'
                  : 'minmax(0, 1fr)',
                gap: 10,
                alignItems: 'stretch',
                minHeight: zenMode ? 0 : undefined,
              }}
            >
              {/* Unified Single-Tree CSS Grid for Zero-Unmount Multi-Pane Splits */}
              <div
                ref={splitViewportRef}
                style={{
                  minWidth: 0,
                  height: paneHeight,
                  display: 'grid',
                  gridTemplateColumns:
                    effectiveSplitLayout === 'cols-2' ||
                    effectiveSplitLayout === 'grid-3' ||
                    effectiveSplitLayout === 'grid-4'
                      ? `${splitRatioX}% 8px minmax(0, 1fr)`
                      : 'minmax(0, 1fr)',
                  gridTemplateRows:
                    effectiveSplitLayout === 'rows-2' ||
                    effectiveSplitLayout === 'grid-3' ||
                    effectiveSplitLayout === 'grid-4'
                      ? `${splitRatioY}% 8px minmax(0, 1fr)`
                      : 'minmax(0, 1fr)',
                }}
              >
                {tabs.map((t) => {
                  const slotIdx = effectiveSlots.indexOf(t.sessionId);
                  const isVisibleSlot = slotIdx >= 0;
                  const isFocused = t.sessionId === activeId;
                  const cm = getTabColorMeta(t.colorTag);
                  const hasColor = t.colorTag !== 'none';

                  let gridColumn = '1 / 2';
                  let gridRow = '1 / 2';
                  if (effectiveSplitLayout === 'cols-2') {
                    gridColumn = slotIdx === 0 ? '1 / 2' : '3 / 4';
                  } else if (effectiveSplitLayout === 'rows-2') {
                    gridRow = slotIdx === 0 ? '1 / 2' : '3 / 4';
                  } else if (effectiveSplitLayout === 'grid-3') {
                    if (slotIdx === 0) {
                      gridColumn = '1 / 2';
                      gridRow = '1 / 4';
                    } else if (slotIdx === 1) {
                      gridColumn = '3 / 4';
                      gridRow = '1 / 2';
                    } else {
                      gridColumn = '3 / 4';
                      gridRow = '3 / 4';
                    }
                  } else if (effectiveSplitLayout === 'grid-4') {
                    gridColumn = slotIdx % 2 === 0 ? '1 / 2' : '3 / 4';
                    gridRow = slotIdx < 2 ? '1 / 2' : '3 / 4';
                  }

                  const showMiniHeader = effectiveSplitLayout !== 'single' || t.colorTag === 'prod';

                  return (
                    <div
                      key={t.sessionId}
                      className={`term-pane-card${isFocused && effectiveSplitLayout !== 'single' ? ' focused' : ''}`}
                      onMouseDown={() => {
                        if (activeId !== t.sessionId) selectTab(t.sessionId);
                      }}
                      style={{
                        display: isVisibleSlot ? 'flex' : 'none',
                        gridColumn,
                        gridRow,
                        borderColor:
                          t.colorTag === 'prod'
                            ? cm.borderColor
                            : isFocused && effectiveSplitLayout !== 'single'
                              ? 'var(--accent)'
                              : hasColor
                                ? cm.borderColor
                                : 'transparent',
                      }}
                    >
                      {showMiniHeader && (
                        <div
                          className="term-pane-mini-head"
                          style={{
                            background: t.colorTag === 'prod' ? cm.bgTint : undefined,
                          }}
                        >
                          <div className="row" style={{ gap: 6, minWidth: 0, flex: 1 }}>
                            <span
                              style={{
                                width: 7,
                                height: 7,
                                borderRadius: '50%',
                                flexShrink: 0,
                                background: hasColor ? cm.dotColor : 'var(--ok)',
                              }}
                            />
                            {effectiveSplitLayout !== 'single' ? (
                              <select
                                className="select select-sm mono"
                                style={{ height: 22, fontSize: 11, maxWidth: 210, padding: '0 6px' }}
                                value={t.sessionId}
                                onChange={(e) => {
                                  const chosen = e.target.value;
                                  setPaneSlots((prev) => {
                                    const base = reconcilePaneSlots(
                                      splitLayout,
                                      prev,
                                      tabs.map((x) => x.sessionId),
                                      activeId,
                                    );
                                    const existingPos = base.indexOf(chosen);
                                    const copy = [...base];
                                    if (existingPos >= 0 && existingPos !== slotIdx) {
                                      copy[existingPos] = t.sessionId;
                                    }
                                    copy[slotIdx] = chosen;
                                    return copy;
                                  });
                                  selectTab(chosen);
                                }}
                              >
                                {tabs.map((opt) => (
                                  <option key={opt.sessionId} value={opt.sessionId}>
                                    {opt.title}
                                  </option>
                                ))}
                              </select>
                            ) : (
                              <span className="mono" style={{ fontWeight: 700, color: cm.dotColor }}>
                                ⚠ 生产核心会话 · {t.title}（请谨慎执行写操作）
                              </span>
                            )}
                            {t.cwd && (
                              <span
                                className="mono"
                                style={{
                                  fontSize: 10.5,
                                  color: 'var(--muted)',
                                  overflow: 'hidden',
                                  textOverflow: 'ellipsis',
                                  whiteSpace: 'nowrap',
                                }}
                                title={t.cwd}
                              >
                                {t.cwd}
                              </span>
                            )}
                          </div>
                          {effectiveSplitLayout !== 'single' && (
                            <div className="row" style={{ gap: 4, flexShrink: 0 }}>
                              <button
                                type="button"
                                className="io-pane-btn"
                                style={{ height: 20, padding: '0 6px', fontSize: 10.5 }}
                                onClick={(e) => {
                                  e.stopPropagation();
                                  selectTab(t.sessionId);
                                  setPaneZoomed(true);
                                }}
                                title="放大聚焦此窗格"
                              >
                                <Maximize2 size={10} />
                              </button>
                            </div>
                          )}
                        </div>
                      )}
                      <div style={{ flex: 1, minHeight: 0, width: '100%' }}>
                        <XtermPane
                          sessionId={t.sessionId}
                          protocol={t.protocol}
                          localEcho={t.localEcho}
                          lineEnding={t.lineEnding}
                          backspaceAsBs={t.backspaceAsBs}
                          highlightEnabled={
                            !pureVanillaMode && t.highlightEnabled && highlightPreset !== 'off'
                          }
                          highlightRules={highlightRules}
                          promptAccentEnabled={effectivePromptAccent}
                          themeId={effectiveThemeId}
                          timestampsEnabled={t.timestampsEnabled}
                          fontSize={fontSize}
                          rightClickDirectPaste={rightClickDirectPaste}
                          active={isVisibleSlot}
                          heightStyle="100%"
                          onBind={handleBind}
                          onUnbind={handleUnbind}
                          onDimsChange={handleDimsChange}
                          onPasteText={handleSmartPaste}
                          onCopyNotice={() => toast('已复制选中文本')}
                          onContextMenu={(sid, x, y) => setCtxMenu({ sessionId: sid, x, y })}
                          onZoom={handleZoom}
                          onToggleZen={() => setZenMode((v) => !v)}
                          onToggleSearch={() => {
                            setShowSearch((v) => !v);
                            requestAnimationFrame(() => searchInputRef.current?.focus());
                          }}
                          onSignals={handleTerminalSignals}
                          onSwapPane={handleSwapPane}
                        />
                      </div>
                    </div>
                  );
                })}

                {/* Draggable Vertical Splitter */}
                {(effectiveSplitLayout === 'cols-2' ||
                  effectiveSplitLayout === 'grid-3' ||
                  effectiveSplitLayout === 'grid-4') && (
                  <div
                    className="term-split-handle-x"
                    role="separator"
                    aria-orientation="vertical"
                    title="拖拽调整左右分屏比例（双击还原 50%）"
                    style={{
                      gridColumn: '2 / 3',
                      gridRow: effectiveSplitLayout === 'cols-2' ? '1 / 2' : '1 / 4',
                    }}
                    onPointerDown={(ev) => startSplitDrag('x', ev)}
                    onDoubleClick={() => setSplitRatioX(50)}
                  />
                )}

                {/* Draggable Horizontal Splitter */}
                {(effectiveSplitLayout === 'rows-2' ||
                  effectiveSplitLayout === 'grid-3' ||
                  effectiveSplitLayout === 'grid-4') && (
                  <div
                    className="term-split-handle-y"
                    role="separator"
                    aria-orientation="horizontal"
                    title="拖拽调整上下分屏比例（双击还原 50%）"
                    style={{
                      gridColumn:
                        effectiveSplitLayout === 'grid-3'
                          ? '3 / 4'
                          : effectiveSplitLayout === 'grid-4'
                            ? '1 / 4'
                            : '1 / 2',
                      gridRow: '2 / 3',
                    }}
                    onPointerDown={(ev) => startSplitDrag('y', ev)}
                    onDoubleClick={() => setSplitRatioY(50)}
                  />
                )}
              </div>

            {/* Linux Real-Time Resource Monitor Side Pane */}
            {linuxMonOpen && !sftpOpen && activeTab?.sftpSupported && (
              <div
                style={{
                  border: '1px solid var(--border)',
                  borderRadius: 10,
                  background: 'var(--surface-2)',
                  padding: 12,
                  display: 'flex',
                  flexDirection: 'column',
                  gap: 10,
                  height: zenMode ? '100%' : 440,
                  overflowY: 'auto',
                  minWidth: 0,
                }}
              >
                <div className="row" style={{ justifyContent: 'space-between', gap: 6 }}>
                  <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 13 }}>
                    <Cpu size={14} style={{ color: 'var(--accent)' }} />
                    <span>Linux 实时状态监控 (3s)</span>
                  </div>
                  <button
                    type="button"
                    className="btn btn-sm"
                    onClick={() => setLinuxMonOpen(false)}
                  >
                    <X size={13} />
                  </button>
                </div>

                {linuxMonErr ? (
                  <Banner tone="warn">{linuxMonErr}</Banner>
                ) : !linuxStats ? (
                  <div style={{ fontSize: 12.5, color: 'var(--muted)', padding: 12 }}>
                    正在通过当前 SSH 通道采集 /proc 与网卡计数...
                  </div>
                ) : (
                  <div className="stack" style={{ gap: 10, fontSize: 12.2 }}>
                    <div style={{ padding: 8, borderRadius: 8, background: 'var(--surface-2)' }}>
                      <div className="mono" style={{ fontWeight: 600 }}>{linuxStats.kernel}</div>
                      <div style={{ color: 'var(--muted)', fontSize: 11.5, marginTop: 2 }}>
                        运行 {Math.floor(linuxStats.uptimeSec / 86400)} 天 {Math.floor((linuxStats.uptimeSec % 86400) / 3600)} 小时 {Math.floor((linuxStats.uptimeSec % 3600) / 60)} 分
                      </div>
                    </div>

                    <div>
                      <div className="row" style={{ justifyContent: 'space-between', marginBottom: 4 }}>
                        <span>CPU 占用</span>
                        <span className="mono" style={{ fontWeight: 700 }}>
                          {linuxCpuPct !== null ? `${linuxCpuPct.toFixed(1)}%` : '采样中...'}
                        </span>
                      </div>
                      <div style={{ height: 7, borderRadius: 99, background: 'var(--border)', overflow: 'hidden' }}>
                        <div
                          style={{
                            width: `${Math.min(100, linuxCpuPct ?? 0)}%`,
                            height: '100%',
                            background: (linuxCpuPct ?? 0) > 85 ? 'var(--err)' : 'var(--accent)',
                            transition: 'width .3s',
                          }}
                        />
                      </div>
                      <div className="mono" style={{ fontSize: 11, color: 'var(--muted)', marginTop: 4 }}>
                        Load: {linuxStats.load1.toFixed(2)} / {linuxStats.load5.toFixed(2)} / {linuxStats.load15.toFixed(2)}
                      </div>
                    </div>

                    <div>
                      <div className="row" style={{ justifyContent: 'space-between', marginBottom: 4 }}>
                        <span>内存使用</span>
                        <span className="mono" style={{ fontWeight: 700 }}>
                          {linuxStats.memUsedPct.toFixed(1)}% ({((linuxStats.memTotalKb - linuxStats.memAvailKb) / 1048576).toFixed(2)} / {(linuxStats.memTotalKb / 1048576).toFixed(2)} GB)
                        </span>
                      </div>
                      <div style={{ height: 7, borderRadius: 99, background: 'var(--border)', overflow: 'hidden' }}>
                        <div
                          style={{
                            width: `${Math.min(100, linuxStats.memUsedPct)}%`,
                            height: '100%',
                            background: linuxStats.memUsedPct > 85 ? 'var(--err)' : 'var(--ok)',
                            transition: 'width .3s',
                          }}
                        />
                      </div>
                    </div>

                    <div>
                      <div className="row" style={{ justifyContent: 'space-between', marginBottom: 4 }}>
                        <span>根分区 / 磁盘</span>
                        <span className="mono" style={{ fontWeight: 700 }}>
                          {linuxStats.diskUsedPct.toFixed(1)}% ({(linuxStats.diskUsedKb / 1048576).toFixed(1)} / {(linuxStats.diskTotalKb / 1048576).toFixed(1)} GB)
                        </span>
                      </div>
                      <div style={{ height: 7, borderRadius: 99, background: 'var(--border)', overflow: 'hidden' }}>
                        <div
                          style={{
                            width: `${Math.min(100, linuxStats.diskUsedPct)}%`,
                            height: '100%',
                            background: linuxStats.diskUsedPct > 88 ? 'var(--err)' : 'var(--warn)',
                          }}
                        />
                      </div>
                    </div>

                    <div>
                      <div style={{ fontWeight: 700, marginBottom: 5 }}>网卡实时速率</div>
                      {linuxNicRates.length === 0 ? (
                        <div style={{ color: 'var(--muted)' }}>未读取到非回环网卡</div>
                      ) : (
                        <div className="stack" style={{ gap: 5 }}>
                          {linuxNicRates.slice(0, 6).map((n) => (
                            <div
                              key={n.name}
                              style={{
                                padding: '6px 8px',
                                borderRadius: 6,
                                background: 'var(--surface-2)',
                                display: 'flex',
                                justifyContent: 'space-between',
                                alignItems: 'center',
                              }}
                            >
                              <span className="mono" style={{ fontWeight: 600 }}>{n.name}</span>
                              <span className="mono" style={{ fontSize: 11.2, color: 'var(--muted)' }}>
                                ↓ {n.rxMbps !== null ? `${n.rxMbps.toFixed(2)} Mbps` : '—'} · ↑{' '}
                                {n.txMbps !== null ? `${n.txMbps.toFixed(2)} Mbps` : '—'}
                              </span>
                            </div>
                          ))}
                        </div>
                      )}
                    </div>
                  </div>
                )}
              </div>
            )}

            {/* Full SFTP Side Pane */}
            {sftpOpen && activeTab?.sftpSupported && (
              <div
                style={{
                  border: '1px solid var(--border)',
                  borderRadius: 10,
                  background: 'var(--surface-2)',
                  padding: 10,
                  display: 'flex',
                  flexDirection: 'column',
                  height: zenMode ? '100%' : 440,
                  minWidth: 0,
                }}
              >
                <div className="row" style={{ justifyContent: 'space-between', marginBottom: 8, gap: 4 }}>
                  <div className="row" style={{ gap: 4, minWidth: 0 }}>
                    <button
                      type="button"
                      className="btn btn-sm"
                      onClick={() => void loadSftpDir(activeTab.sessionId, '.')}
                      title="主目录"
                    >
                      <Home size={12} />
                    </button>
                    <button
                      type="button"
                      className="btn btn-sm"
                      onClick={() => void loadSftpDir(activeTab.sessionId, parentPath(sftpPath))}
                      title="上级目录"
                    >
                      <ChevronLeft size={13} />
                    </button>
                    <span
                      className="mono"
                      style={{
                        fontSize: 12,
                        fontWeight: 700,
                        overflow: 'hidden',
                        textOverflow: 'ellipsis',
                        whiteSpace: 'nowrap',
                      }}
                      title={sftpPath}
                    >
                      {sftpPath}
                    </span>
                  </div>
                  <div className="row" style={{ gap: 4 }}>
                    {activeTab.cwd && (
                      <button
                        type="button"
                        className="btn btn-sm btn-primary"
                        onClick={() => void loadSftpDir(activeTab.sessionId, activeTab.cwd!)}
                        title={`同步跳转到终端当前目录 (OSC 7)：${activeTab.cwd}`}
                      >
                        <Compass size={12} />
                      </button>
                    )}
                    <button
                      type="button"
                      className="btn btn-sm"
                      onClick={async () => {
                        if (await copyText(sftpPath)) toast(`已复制路径：${sftpPath}`);
                      }}
                      title="复制当前路径"
                    >
                      <Copy size={12} />
                    </button>
                    <label className="btn btn-sm" style={{ cursor: 'pointer' }} title="上传一个或多个本地文件">
                      <Upload size={12} />
                      <input type="file" multiple style={{ display: 'none' }} onChange={handleSftpUploadFiles} />
                    </label>
                    <button
                      type="button"
                      className="btn btn-sm"
                      onClick={() => void loadSftpDir(activeTab.sessionId, sftpPath)}
                      disabled={sftpLoading}
                      title="刷新目录"
                    >
                      <RefreshCw size={12} className={sftpLoading ? 'spin' : ''} />
                    </button>
                  </div>
                </div>

                {sftpErr && (
                  <div style={{ fontSize: 12, color: 'var(--err)', marginBottom: 6 }}>{sftpErr}</div>
                )}

                {sftpAction && (
                  <div
                    className="row"
                    style={{
                      gap: 4,
                      marginBottom: 8,
                      padding: 6,
                      borderRadius: 8,
                      background: 'var(--surface)',
                      border: '1px solid var(--accent-border)',
                    }}
                  >
                    <input
                      className="input input-sm mono"
                      style={{ flex: 1 }}
                      value={sftpAction.value}
                      onChange={(e) => setSftpAction({ ...sftpAction, value: e.target.value })}
                      onKeyDown={(e) => e.key === 'Enter' && void submitSftpAction()}
                      placeholder={
                        sftpAction.kind === 'rename' ? '输入新文件名...' : '八进制权限（如 644 / 755）'
                      }
                    />
                    <button
                      type="button"
                      className="btn btn-sm btn-primary"
                      onClick={() => void submitSftpAction()}
                    >
                      确定
                    </button>
                    <button
                      type="button"
                      className="btn btn-sm"
                      onClick={() => setSftpAction(null)}
                    >
                      取消
                    </button>
                  </div>
                )}

                {editingFile ? (
                  <div style={{ display: 'flex', flexDirection: 'column', flex: 1, minHeight: 0, gap: 6 }}>
                    <div className="row" style={{ justifyContent: 'space-between', gap: 6 }}>
                      <span
                        className="mono"
                        style={{
                          fontSize: 11.5,
                          overflow: 'hidden',
                          textOverflow: 'ellipsis',
                          whiteSpace: 'nowrap',
                        }}
                      >
                        {editingFile.path}
                      </span>
                      <div className="row" style={{ gap: 4 }}>
                        <button
                          type="button"
                          className="btn btn-sm"
                          title="转入官方 CodeMirror 编辑器全屏编辑（支持 Ctrl/⌘+S 直接写回服务器）"
                          onClick={() => {
                            writeEditorHandoff(
                              editingFile.content,
                              editingFile.path.split('/').pop() || 'remote.txt',
                              {
                                sessionId: activeTab.sessionId,
                                remotePath: editingFile.path,
                                hostLabel: activeTab.hostLabel || activeTab.title,
                              },
                            );
                            navigate('/tools/text-editor', { newTab: true });
                          }}
                        >
                          <FilePenLine size={12} /> 编辑器
                        </button>
                        <button
                          type="button"
                          className="btn btn-sm btn-primary"
                          onClick={() => void saveSftpFile()}
                          disabled={sftpSaving}
                        >
                          <Save size={12} /> {sftpSaving ? '保存中' : '写回'}
                        </button>
                        <button
                          type="button"
                          className="btn btn-sm"
                          onClick={() => setEditingFile(null)}
                        >
                          返回
                        </button>
                      </div>
                    </div>
                    <label className="row" style={{ gap: 6, fontSize: 11.5, color: 'var(--muted)', cursor: 'pointer' }}>
                      <input
                        type="checkbox"
                        checked={sftpBackupBak}
                        onChange={(e) => setSftpBackupBak(e.target.checked)}
                      />
                      <span>保存前自动写入 .bak 备份（支持 Ctrl/⌘+S）</span>
                    </label>
                    <textarea
                      className="input mono"
                      style={{ flex: 1, resize: 'none', fontSize: 12 }}
                      value={editingFile.content}
                      onChange={(e) => setEditingFile({ ...editingFile, content: e.target.value })}
                      onKeyDown={(e) => {
                        if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 's') {
                          e.preventDefault();
                          void saveSftpFile();
                        }
                      }}
                    />
                  </div>
                ) : (
                  <>
                    <div className="row" style={{ gap: 4, marginBottom: 8 }}>
                      <input
                        className="input input-sm mono"
                        style={{ flex: 1 }}
                        value={newDirName}
                        onChange={(e) => setNewDirName(e.target.value)}
                        onKeyDown={(e) => e.key === 'Enter' && void createSftpDir()}
                        placeholder="新建远端目录名..."
                      />
                      <button
                        type="button"
                        className="btn btn-sm"
                        onClick={() => void createSftpDir()}
                        disabled={!newDirName.trim() || sftpLoading}
                        title="新建目录"
                      >
                        <FolderPlus size={12} />
                      </button>
                    </div>

                    <div style={{ flex: 1, overflowY: 'auto' }}>
                      {sftpEntries.length === 0 ? (
                        <div className="empty-state" style={{ padding: 20 }}>
                          {sftpLoading ? '读取目录中...' : '空目录'}
                        </div>
                      ) : (
                        <table className="np-table" style={{ fontSize: 12 }}>
                          <tbody>
                            {sftpEntries.map((ent) => (
                              <tr key={ent.path}>
                                <td style={{ maxWidth: 145 }}>
                                  <button
                                    type="button"
                                    style={{
                                      background: 'none',
                                      border: 0,
                                      padding: 0,
                                      color: ent.isDir ? 'var(--accent)' : 'var(--ink)',
                                      cursor: 'pointer',
                                      display: 'inline-flex',
                                      alignItems: 'center',
                                      gap: 5,
                                      fontFamily: 'var(--font-mono)',
                                      fontSize: 12,
                                      textAlign: 'left',
                                      wordBreak: 'break-all',
                                    }}
                                    onClick={() => void openSftpFile(ent)}
                                  >
                                    {ent.isDir ? <Folder size={13} /> : <FileCode2 size={13} />}
                                    {ent.name}
                                  </button>
                                </td>
                                <td className="mono" style={{ color: 'var(--muted)', whiteSpace: 'nowrap' }}>
                                  {ent.isDir ? 'DIR' : formatBytes(ent.size)}
                                </td>
                                <td style={{ whiteSpace: 'nowrap', textAlign: 'right' }}>
                                  <div className="row" style={{ gap: 2, justifyContent: 'flex-end' }}>
                                    {!ent.isDir && (
                                      <>
                                        <button
                                          type="button"
                                          title="在官方文本编辑器中打开（按 Ctrl/⌘+S 直接写回远端）"
                                          style={{ background: 'none', border: 0, color: 'var(--accent)', cursor: 'pointer', padding: 3 }}
                                          onClick={() => void openSftpInFullEditor(ent)}
                                        >
                                          <FilePenLine size={12} />
                                        </button>
                                        <button
                                          type="button"
                                          title="下载到本地 (Downloads/NetPulse-SFTP)"
                                          style={{ background: 'none', border: 0, color: 'var(--muted)', cursor: 'pointer', padding: 3 }}
                                          onClick={() => void handleSftpDownload(ent)}
                                        >
                                          <Download size={12} />
                                        </button>
                                      </>
                                    )}
                                    <button
                                      type="button"
                                      title="重命名"
                                      style={{ background: 'none', border: 0, color: 'var(--muted)', cursor: 'pointer', padding: 3 }}
                                      onClick={() => setSftpAction({ kind: 'rename', entry: ent, value: ent.name })}
                                    >
                                      <Edit3 size={12} />
                                    </button>
                                    <button
                                      type="button"
                                      title={`修改权限 (${ent.permissions})`}
                                      style={{ background: 'none', border: 0, color: 'var(--muted)', cursor: 'pointer', padding: 3 }}
                                      onClick={() => setSftpAction({ kind: 'chmod', entry: ent, value: '644' })}
                                    >
                                      <Lock size={12} />
                                    </button>
                                    <button
                                      type="button"
                                      title="删除"
                                      style={{ background: 'none', border: 0, color: 'var(--muted)', cursor: 'pointer', padding: 3 }}
                                      onClick={() => void removeSftpEntry(ent)}
                                    >
                                      <Trash2 size={12} />
                                    </button>
                                  </div>
                                </td>
                              </tr>
                            ))}
                          </tbody>
                        </table>
                      )}
                    </div>
                  </>
                )}
              </div>
            )}
            </div>
          </div>

          {/* Mobile Touch Virtual Key Bar (Backspace / Del / Esc / Tab / Space / Ctrl / Home-End / Arrows / Pipe) */}
          {activeTab && activeTab.status === 'open' && (
            <div className="term-touch-keys" role="toolbar" aria-label="移动端终端虚拟按键">
              {(
                [
                  { label: '⌫', seq: activeTab.backspaceAsBs ? '\x08' : '\x7f', title: '退格删除' },
                  { label: 'Del', seq: activeTab.backspaceAsBs ? '\x7f' : '\x1b[3~', title: '向前删除' },
                  { label: 'Esc', seq: '\x1b', title: 'Escape' },
                  { label: 'Tab', seq: '\t', title: '自动补全' },
                  { label: 'Space', seq: ' ', title: '空格 / 翻页' },
                  { label: 'Ctrl+C', seq: '\x03', title: '中断当前命令' },
                  { label: 'Ctrl+D', seq: '\x04', title: 'EOF / 退出' },
                  { label: 'Ctrl+U', seq: '\x15', title: '删除整行' },
                  { label: 'Ctrl+W', seq: '\x17', title: '删除前词' },
                  { label: 'Ctrl+Z', seq: '\x1a', title: '退回用户视图 / 挂起' },
                  { label: 'Ctrl+L', seq: '\x0c', title: '清屏' },
                  { label: 'Home', seq: '\x1b[H', title: '行首' },
                  { label: 'End', seq: '\x1b[F', title: '行尾' },
                  { label: '↑', seq: '\x1b[A', title: '上一条命令' },
                  { label: '↓', seq: '\x1b[B', title: '下一条命令' },
                  { label: '←', seq: '\x1b[D', title: '左移光标' },
                  { label: '→', seq: '\x1b[C', title: '右移光标' },
                  { label: '|', seq: '|', title: '管道符' },
                  { label: '/', seq: '/', title: '斜杠' },
                  { label: '-', seq: '-', title: '短横' },
                  { label: '~', seq: '~', title: '波浪号' },
                  { label: '↵', seq: '\r', title: '回车' },
                ] as const
              ).map((k) => (
                <button
                  key={k.label}
                  type="button"
                  className="term-touch-key mono"
                  title={k.title}
                  onMouseDown={(e) => e.preventDefault()}
                  onClick={() => {
                    void nativeBridge.termWrite(activeTab.sessionId, k.seq).catch(() => {});
                  }}
                >
                  {k.label}
                </button>
              ))}
            </div>
          )}

          {/* Redesigned Compact 2-Row Bottom Command & Quick-Buttons Dock */}
          {!showBottomBar ? (
            <button
              type="button"
              onClick={() => setShowBottomBar(true)}
              style={{
                width: '100%',
                height: 28,
                borderRadius: 8,
                border: '1px solid var(--border)',
                background: 'var(--surface-2)',
                color: 'var(--muted)',
                fontSize: 12,
                cursor: 'pointer',
                display: 'flex',
                alignItems: 'center',
                justifyContent: 'center',
                gap: 6,
              }}
            >
              <ChevronUp size={13} />
              <span>展开命令行编辑区与快捷按钮</span>
            </button>
          ) : (
            <div
              style={{
                border: '1px solid var(--border)',
                borderRadius: 10,
                background: 'var(--surface-2)',
                padding: 8,
                display: 'flex',
                flexDirection: 'column',
                gap: 7,
              }}
            >
              {/* Row 1: Compact Command Editor */}
              <div
                style={{
                  display: 'flex',
                  gap: 6,
                  alignItems: cmdMultiline ? 'flex-start' : 'center',
                }}
              >
                <button
                  type="button"
                  className={`btn btn-sm${cmdMultiline ? ' btn-primary' : ''}`}
                  style={{ flexShrink: 0, padding: '0 9px' }}
                  onClick={() => setCmdMultiline((v) => !v)}
                  title="切换单行 / 多行编辑 (Shift+Enter)"
                >
                  {cmdMultiline ? '单行' : '≡ 多行'}
                </button>

                <div style={{ position: 'relative', flex: 1, minWidth: 0 }}>
                  {cmdMultiline ? (
                    <textarea
                      ref={(el) => {
                        cmdInputRef.current = el;
                      }}
                      className="input mono"
                      rows={3}
                      style={{
                        width: '100%',
                        paddingRight: cmdText ? 28 : 10,
                        fontSize: 12.5,
                        lineHeight: 1.45,
                        resize: 'vertical',
                        background: 'var(--surface)',
                      }}
                      value={cmdText}
                      onChange={(e) => setCmdText(e.target.value)}
                      onKeyDown={(e) => {
                        if ((e.ctrlKey || e.metaKey) && e.key === 'Enter') {
                          e.preventDefault();
                          void sendCommandEditor(false);
                        }
                      }}
                      placeholder="多行命令/配置草稿（Enter 换行自由修改，Ctrl/⌘+Enter 发送，或点「慢发」逐行安全下发）..."
                    />
                  ) : (
                    <div className="term-ghost-wrap">
                      {hybridCompletion.ghostSuffix && (
                        <div className="term-ghost-layer" aria-hidden="true">
                          <span className="term-ghost-typed">{cmdText}</span>
                          <span className="term-ghost-suffix">{hybridCompletion.ghostSuffix}</span>
                        </div>
                      )}
                      <input
                        ref={(el) => {
                          cmdInputRef.current = el;
                        }}
                        className="input input-sm mono"
                        style={{
                          width: '100%',
                          paddingRight: cmdText ? 28 : 10,
                          background: hybridCompletion.ghostSuffix ? 'transparent' : 'var(--surface)',
                          position: 'relative',
                        }}
                        value={cmdText}
                        onChange={(e) => {
                          const val = e.target.value;
                          if (val.includes('\n')) setCmdMultiline(true);
                          setCmdText(val);
                        }}
                        onPaste={(e) => {
                          const txt = e.clipboardData.getData('text/plain');
                          if (txt.includes('\n') || txt.includes('\r')) {
                            e.preventDefault();
                            putIntoCommandEditor(
                              `${cmdText}${txt.replace(/\r\n|\r/g, '\n')}`,
                              true,
                            );
                          }
                        }}
                        onKeyDown={(e) => {
                          if (e.key === 'Tab' && hybridCompletion.topCommand) {
                            e.preventDefault();
                            setCmdText(hybridCompletion.topCommand);
                            return;
                          }
                          if (
                            e.key === 'ArrowRight' &&
                            hybridCompletion.topCommand &&
                            e.currentTarget.selectionStart === cmdText.length
                          ) {
                            e.preventDefault();
                            setCmdText(hybridCompletion.topCommand);
                            return;
                          }
                          if (e.key === 'Enter') {
                            e.preventDefault();
                            if (e.shiftKey) {
                              setCmdMultiline(true);
                              setCmdText((prev) => `${prev}\n`);
                              return;
                            }
                            void sendCommandEditor(false);
                            return;
                          }
                          if (e.key === 'ArrowUp' && activeTab && activeTab.commandHistory.length > 0) {
                            e.preventDefault();
                            if (cmdHistoryIdx === -1) setCmdDraftBackup(cmdText);
                            const next = Math.min(cmdHistoryIdx + 1, activeTab.commandHistory.length - 1);
                            setCmdHistoryIdx(next);
                            setCmdText(activeTab.commandHistory[next]);
                            return;
                          }
                          if (e.key === 'ArrowDown' && activeTab && cmdHistoryIdx >= 0) {
                            e.preventDefault();
                            const next = cmdHistoryIdx - 1;
                            setCmdHistoryIdx(next);
                            setCmdText(next < 0 ? cmdDraftBackup : activeTab.commandHistory[next]);
                          }
                        }}
                        placeholder="输入命令回车发送 · Tab/→ 幽灵补全 · ↑/↓ 翻历史 · Shift+Enter 切多行"
                      />
                    </div>
                  )}
                  {cmdText && (
                    <button
                      type="button"
                      aria-label="清空编辑区"
                      title="清空"
                      onClick={() => {
                        setCmdText('');
                        setCmdHistoryIdx(-1);
                        cmdInputRef.current?.focus();
                      }}
                      style={{
                        position: 'absolute',
                        right: 6,
                        top: 6,
                        width: 20,
                        height: 20,
                        borderRadius: 4,
                        border: 0,
                        background: 'transparent',
                        color: 'var(--muted)',
                        cursor: 'pointer',
                        display: 'flex',
                        alignItems: 'center',
                        justifyContent: 'center',
                        padding: 0,
                      }}
                    >
                      <X size={13} />
                    </button>
                  )}
                </div>

                <div className="row" style={{ gap: 5, flexShrink: 0 }}>
                  <button
                    type="button"
                    className="btn btn-sm"
                    disabled={!cmdText || activeTab?.status !== 'open'}
                    onClick={() => void sendCommandEditor(true)}
                    title="逐行延时安全发送（防止老交换机/串口丢字）"
                  >
                    慢发
                  </button>
                  <button
                    type="button"
                    className="btn btn-sm btn-primary"
                    disabled={!cmdText || activeTab?.status !== 'open'}
                    onClick={() => void sendCommandEditor(false)}
                  >
                    <Send size={12} /> 发送
                  </button>
                  <button
                    type="button"
                    className="btn btn-sm"
                    style={{ padding: '0 7px' }}
                    onClick={() => setShowBottomBar(false)}
                    title="收起底栏，最大化终端视野"
                  >
                    <ChevronDown size={14} />
                  </button>
                </div>
              </div>

              {/* OMZ / Fish-style Command Autosuggest & High-Risk Indicator */}
              {(cmdSuggestions.length > 0 || cmdLooksDangerous) && (
                <div className="row-wrap" style={{ gap: 5, alignItems: 'center' }}>
                  {cmdLooksDangerous && (
                    <Pill tone="warn" sq>
                      ⚠ 高危指令，请核对设备与参数后再发送
                    </Pill>
                  )}
                  {cmdSuggestions.map((s, idx) => (
                    <button
                      key={s.command}
                      type="button"
                      className="chip"
                      style={{
                        fontSize: 11.5,
                        display: 'inline-flex',
                        alignItems: 'center',
                        gap: 5,
                        borderColor: idx === 0 ? 'var(--accent-border)' : undefined,
                        background: idx === 0 ? 'var(--accent-soft)' : undefined,
                      }}
                      title={`${s.source} · ${s.task}（点击或按 Tab 补全）`}
                      onClick={() => {
                        setCmdText(s.command);
                        cmdInputRef.current?.focus();
                      }}
                    >
                      {idx === 0 && (
                        <span
                          className="mono"
                          style={{
                            fontSize: 10,
                            padding: '0 4px',
                            borderRadius: 4,
                            background: 'var(--surface)',
                            color: 'var(--accent)',
                          }}
                        >
                          Tab
                        </span>
                      )}
                      <span className="mono">{s.command}</span>
                      <span style={{ fontSize: 10.5, color: 'var(--muted)' }}>
                        {s.source} · {s.task}
                      </span>
                    </button>
                  ))}
                </div>
              )}

              {/* Row 2: Single-Row Vendor Dropdown + Scrollable Flat Quick Buttons + Compact Mode Switch */}
              <div
                style={{
                  display: 'flex',
                  alignItems: 'center',
                  gap: 6,
                  paddingTop: 6,
                  borderTop: '1px solid var(--border)',
                  minWidth: 0,
                }}
              >
                <select
                  className="select select-sm"
                  style={{ width: 92, height: 28, fontSize: 12, fontWeight: 600, flexShrink: 0 }}
                  value={buttonGroup}
                  onChange={(e) => setButtonGroup(e.target.value)}
                  title="切换快捷命令厂商分组"
                >
                  {quickGroups.map((g) => (
                    <option key={g} value={g}>
                      {g}
                    </option>
                  ))}
                </select>

                <DndContext
                  sensors={termDndSensors}
                  collisionDetection={closestCenter}
                  modifiers={[restrictToHorizontalAxis]}
                  onDragEnd={handleQuickBtnDragEnd}
                >
                  <SortableContext items={visibleQuickButtons.map((b) => b.id)} strategy={horizontalListSortingStrategy}>
                    <div
                      style={{
                        flex: 1,
                        minWidth: 0,
                        display: 'flex',
                        alignItems: 'center',
                        gap: 5,
                        overflowX: 'auto',
                        whiteSpace: 'nowrap',
                        paddingBottom: 1,
                      }}
                    >
                      {visibleQuickButtons.map((btn) => {
                        const dangerous = isDangerousCommand(btn.command);
                        const flashed = flashedBtnId === btn.id;
                        const isCustom = btn.id.startsWith('qb_');
                        const displayLabel =
                          buttonGroup === '全部' && btn.command !== '\x03'
                            ? `${btn.group === 'Huawei' ? '华为' : btn.group === 'Cisco' ? '思科' : btn.group}·${btn.label}`
                            : btn.label;
                        return (
                          <SortableQuickBtnChip
                            key={btn.id}
                            btn={btn}
                            displayLabel={displayLabel}
                            dangerous={dangerous}
                            flashed={flashed}
                            isCustom={isCustom}
                            quickBtnDirectSend={quickBtnDirectSend}
                            onTrigger={() => void triggerQuickButton(btn)}
                            onDelete={() => {
                              const next = quickButtons.filter((x) => x.id !== btn.id);
                              setQuickButtons(next);
                              localStorage.setItem(QUICK_BUTTONS_KEY, JSON.stringify(next));
                              toast(`已删除快捷按钮「${btn.label}」`);
                            }}
                          />
                        );
                      })}
                    </div>
                  </SortableContext>
                </DndContext>

                <div
                  className="row"
                  style={{
                    gap: 4,
                    flexShrink: 0,
                    paddingLeft: 6,
                    borderLeft: '1px solid var(--border)',
                  }}
                >
                  <button
                    type="button"
                    className="btn btn-sm"
                    style={{
                      height: 28,
                      padding: '0 8px',
                      fontSize: 11.5,
                      borderColor: quickBtnDirectSend ? 'var(--warn)' : undefined,
                      color: quickBtnDirectSend ? 'var(--warn)' : undefined,
                    }}
                    onClick={() => {
                      setQuickBtnDirectSend((v) => {
                        const next = !v;
                        toast(
                          next
                            ? '已切为「快捷直发」（高危命令仍强制先填入确认）'
                            : '已切回「快捷先填入」（安全默认）',
                        );
                        return next;
                      });
                    }}
                    title="点击切换快捷按钮行为：先填入命令行确认 / 直接发送（高危命令始终先填入）"
                  >
                    {quickBtnDirectSend ? '直发' : '先填入'}
                  </button>
                  <button
                    type="button"
                    className="btn btn-sm"
                    style={{ height: 28, padding: '0 7px' }}
                    onClick={() => setAddQuickBtnOpen(true)}
                    title="新增自定义快捷按钮"
                  >
                    <Plus size={13} />
                  </button>
                </div>
              </div>
            </div>
          )}
        </div>
      )}

      {/* Floating Right-Click Context Menu */}
      {ctxMenu && (
        <div
          className="card"
          onMouseDown={(e) => e.stopPropagation()}
          style={{
            position: 'fixed',
            left: Math.min(ctxMenu.x, window.innerWidth - 230),
            top: Math.min(ctxMenu.y, window.innerHeight - 310),
            zIndex: 85,
            width: 215,
            padding: 6,
            margin: 0,
            boxShadow: '0 16px 40px rgba(0,0,0,0.32)',
            display: 'flex',
            flexDirection: 'column',
            gap: 2,
          }}
        >
          {[
            {
              label: '复制选中 / 缓冲',
              action: async () => {
                const api = termApisRef.current.get(ctxMenu.sessionId);
                const sel = api?.getSelection();
                const txt = sel || stripAnsi(api?.getTranscript() ?? '');
                if (txt && (await copyText(txt))) {
                  toast(sel ? '已复制选中文本' : '已复制终端缓冲');
                }
              },
            },
            {
              label: '智能粘贴 (安全检查)',
              action: () => {
                if (navigator.clipboard?.readText) {
                  void navigator.clipboard.readText().then((txt) => {
                    if (txt) handleSmartPaste(ctxMenu.sessionId, txt);
                  });
                }
              },
            },
            {
              label: '粘贴到底部命令行编辑',
              action: () => {
                if (navigator.clipboard?.readText) {
                  void navigator.clipboard.readText().then((txt) => {
                    if (txt) putIntoCommandEditor(txt, true);
                  });
                }
              },
            },
            {
              label: '安全慢粘贴…',
              action: () => {
                if (navigator.clipboard?.readText) {
                  void navigator.clipboard
                    .readText()
                    .then((txt) => setSlowPasteModalText(txt || ''))
                    .catch(() => setSlowPasteModalText(''));
                } else {
                  setSlowPasteModalText('');
                }
              },
            },
            {
              label: '全选终端缓冲',
              action: () => termApisRef.current.get(ctxMenu.sessionId)?.selectAll(),
            },
            {
              label: '导出会话日志…',
              action: () => setLogModalMode('export'),
            },
            {
              label: '送入配置 Diff (A 变更前)',
              action: () => sendToDiff(ctxMenu.sessionId, 'before'),
            },
            {
              label: '送入配置 Diff (B 变更后)',
              action: () => sendToDiff(ctxMenu.sessionId, 'after'),
            },
            {
              label: '清空终端屏幕',
              action: () => termApisRef.current.get(ctxMenu.sessionId)?.clear(),
            },
          ].map((item) => (
            <button
              key={item.label}
              type="button"
              className="btn btn-sm btn-ghost"
              style={{
                justifyContent: 'flex-start',
                width: '100%',
                fontWeight: 500,
                fontSize: 12.5,
                height: 30,
              }}
              onClick={() => {
                setCtxMenu(null);
                void item.action();
              }}
            >
              {item.label}
            </button>
          ))}
        </div>
      )}

      {/* Modals */}
      {pasteModal && (
        <PasteConfirmModal
          plan={pasteModal.plan}
          onClose={() => setPasteModal(null)}
          onPutInEditor={(text) => {
            setPasteModal(null);
            putIntoCommandEditor(text, true);
          }}
          onOpenSlowPaste={(text) => {
            setPasteModal(null);
            setSlowPasteModalText(text);
          }}
          onDirectPaste={(stripTrailing) => {
            const tab = tabs.find((t) => t.sessionId === pasteModal.sessionId);
            const eol = lineEndingToEol(tab?.lineEnding ?? 'cr');
            const payload = formatForDirectPaste(pasteModal.plan, eol, stripTrailing);
            setPasteModal(null);
            if (payload) {
              void nativeBridge.termWrite(pasteModal.sessionId, payload).catch(() => {});
            }
          }}
        />
      )}

      {slowPasteModalText !== null && activeTab && (
        <SlowPasteModal
          initialText={slowPasteModalText}
          onClose={() => setSlowPasteModalText(null)}
          onStart={(text, lineDelayMs, charDelayMs) => {
            setSlowPasteModalText(null);
            void runSlowPaste(activeTab.sessionId, text, lineDelayMs, charDelayMs);
          }}
        />
      )}

      {logModalMode && activeTab && (
        <LogModal
          mode={logModalMode}
          hostLabel={activeTab.hostLabel}
          isRecording={Boolean(activeTab.recordingPath)}
          recordingPath={activeTab.recordingPath}
          native={native}
          onClose={() => setLogModalMode(null)}
          onExportNow={(opts) => void handleExportLogNow(opts)}
          onStartRecord={(opts) => void handleStartLiveRecord(opts)}
          onStopRecord={() => void handleStopLiveRecord(activeTab.sessionId)}
          onOpenLogDir={() => {
            void nativeBridge
              .termOpenLogDir()
              .then((dir) => toast(`已打开日志目录：${dir}`))
              .catch((e) => toast(e instanceof Error ? e.message : String(e)));
          }}
        />
      )}

      {highlightModalOpen && (
        <HighlightRulesModal
          rules={highlightRules}
          preset={highlightPreset}
          themeId={themeId}
          pureVanillaMode={pureVanillaMode}
          promptAccentEnabled={promptAccentEnabled}
          autosuggestEnabled={autosuggestEnabled}
          onClose={() => setHighlightModalOpen(false)}
          onApply={(next) => {
            setHighlightRules(next.rules);
            setHighlightPreset(next.preset);
            setThemeId(next.themeId);
            setPureVanillaMode(next.pureVanillaMode);
            setPromptAccentEnabled(next.promptAccentEnabled);
            setAutosuggestEnabled(next.autosuggestEnabled);
            localStorage.setItem(HIGHLIGHT_RULES_KEY, JSON.stringify(next.rules));
            setHighlightModalOpen(false);
            toast(
              next.pureVanillaMode
                ? '已切回原版纯净终端模式'
                : '已保存并应用终端主题与关键词高亮设置',
            );
          }}
        />
      )}

      {snapshotModalData && (
        <SnapshotCaptureModal
          defaultDevice={snapshotModalData.device}
          defaultHost={snapshotModalData.host}
          initialContent={snapshotModalData.content}
          onClose={() => setSnapshotModalData(null)}
          onSave={(params) => {
            const res = saveTerminalSnapshotToAssets(params);
            setSnapshotModalData(null);
            toast(`已归档快照至「资产与快照」：${res.assetName}（${res.lines} 行）`);
          }}
        />
      )}

      {addQuickBtnOpen && (
        <AddQuickButtonModal
          groups={quickGroups.filter((g) => g !== '全部')}
          onClose={() => setAddQuickBtnOpen(false)}
          onAdd={(btn) => {
            const next = [...quickButtons, btn];
            setQuickButtons(next);
            localStorage.setItem(QUICK_BUTTONS_KEY, JSON.stringify(next));
            setAddQuickBtnOpen(false);
            toast(`已新增快捷按钮「${btn.label}」`);
          }}
        />
      )}

      {tofuPrompt && (
        <TofuConfirmModal
          kind={tofuPrompt.kind}
          endpoint={tofuPrompt.endpoint}
          keyType={tofuPrompt.keyType}
          fingerprint={tofuPrompt.fingerprint}
          expectedFingerprint={tofuPrompt.expectedFingerprint}
          onReject={() => {
            setTofuPrompt(null);
            toast('已拒绝连接并中止 SSH 认证');
          }}
          onTrust={() => {
            const prompt = tofuPrompt;
            setTofuPrompt(null);
            void openSessionWithReq(prompt.pendingReq, {
              replaceSessionId: prompt.replaceSessionId,
              trustHostOverride: true,
            });
          }}
        />
      )}

      {broadcastConfirm && (
        <BroadcastConfirmModal
          command={broadcastConfirm.command}
          targets={broadcastConfirm.targets}
          onCancel={() => setBroadcastConfirm(null)}
          onConfirm={() => void executeBroadcast()}
        />
      )}

      {importProfileOpen && (
        <ProfileImportModal
          onClose={() => setImportProfileOpen(false)}
          onImport={handleImportProfilesJson}
        />
      )}

      {/* SSH Port Forwarding Tunnels (-L Local / -D Dynamic SOCKS5) Modal */}
      {tunnelModalOpen && activeTab && (
        <div
          style={{
            position: 'fixed',
            inset: 0,
            background: 'rgba(15, 23, 42, 0.55)',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            zIndex: 1000,
            padding: 16,
          }}
          onClick={() => setTunnelModalOpen(false)}
        >
          <div
            className="card"
            onClick={(e) => e.stopPropagation()}
            style={{ width: 'min(640px, 95vw)', maxHeight: '85vh', overflowY: 'auto' }}
          >
            <div className="row" style={{ justifyContent: 'space-between', marginBottom: 10 }}>
              <div className="row" style={{ gap: 8, fontWeight: 700, fontSize: 15 }}>
                <Waypoints size={16} style={{ color: 'var(--accent)' }} />
                <span>SSH 端口转发隧道（复用当前会话：{activeTab.title}）</span>
              </div>
              <button type="button" className="btn btn-sm" onClick={() => setTunnelModalOpen(false)}>
                <X size={13} /> 关闭
              </button>
            </div>

            {tunErr && <Banner tone="err">{tunErr}</Banner>}

            <div className="stack" style={{ gap: 10, marginTop: 8 }}>
              <div className="seg">
                <button
                  type="button"
                  className={`seg-btn${tunKind === 'local' ? ' active' : ''}`}
                  onClick={() => {
                    setTunKind('local');
                    setTunLocalPort('13306');
                  }}
                >
                  -L 本地端口转发（映射内网 Web / DB）
                </button>
                <button
                  type="button"
                  className={`seg-btn${tunKind === 'socks5' ? ' active' : ''}`}
                  onClick={() => {
                    setTunKind('socks5');
                    setTunLocalPort('10808');
                  }}
                >
                  -D 动态 SOCKS5 代理（一键穿透内网）
                </button>
              </div>

              <div className="row-wrap" style={{ gap: 8 }}>
                <input
                  className="input mono"
                  style={{ width: 120 }}
                  value={tunLocalBind}
                  onChange={(e) => setTunLocalBind(e.target.value)}
                  placeholder="127.0.0.1"
                />
                <input
                  className="input mono"
                  style={{ width: 90 }}
                  value={tunLocalPort}
                  onChange={(e) => setTunLocalPort(e.target.value)}
                  placeholder="本地端口"
                />
                {tunKind === 'local' && (
                  <>
                    <span style={{ color: 'var(--muted)' }}>→</span>
                    <input
                      className="input mono"
                      style={{ flex: '1 1 150px' }}
                      value={tunRemoteHost}
                      onChange={(e) => setTunRemoteHost(e.target.value)}
                      placeholder="内网目标 IP (如 10.0.1.50)"
                    />
                    <input
                      className="input mono"
                      style={{ width: 82 }}
                      value={tunRemotePort}
                      onChange={(e) => setTunRemotePort(e.target.value)}
                      placeholder="目标端口"
                    />
                  </>
                )}
                <button type="button" className="btn btn-primary btn-sm" onClick={() => void startSshTunnel()}>
                  <Plus size={13} /> 启动隧道
                </button>
              </div>

              <div style={{ fontSize: 12, color: 'var(--muted)' }}>
                {tunKind === 'socks5'
                  ? `启动后浏览器或 curl 可直接配置 socks5h://${tunLocalBind}:${tunLocalPort} 访问远端内网（SSH 会话断开时自动释放端口）。`
                  : `启动后访问本机 ${tunLocalBind}:${tunLocalPort} 将通过当前 SSH 加密转发至 ${tunRemoteHost}:${tunRemotePort}。`}
              </div>

              <div style={{ borderTop: '1px solid var(--border)', paddingTop: 10 }}>
                <div style={{ fontWeight: 700, fontSize: 13, marginBottom: 6 }}>
                  活跃隧道列表 ({tunnels.length})
                </div>
                {tunnels.length === 0 ? (
                  <div style={{ fontSize: 12.5, color: 'var(--muted)', padding: 10 }}>
                    当前会话尚未创建任何端口转发隧道。
                  </div>
                ) : (
                  <div className="stack" style={{ gap: 6 }}>
                    {tunnels.map((t) => (
                      <div
                        key={t.tunnelId}
                        style={{
                          padding: '8px 10px',
                          borderRadius: 8,
                          background: 'var(--surface-2)',
                          display: 'flex',
                          justifyContent: 'space-between',
                          alignItems: 'center',
                          gap: 8,
                        }}
                      >
                        <div>
                          <div className="row" style={{ gap: 6 }}>
                            <Pill tone={t.kind === 'socks5' ? 'violet' : 'accent'} sq>
                              {t.kind === 'socks5' ? '-D SOCKS5' : '-L LOCAL'}
                            </Pill>
                            <span className="mono" style={{ fontWeight: 600 }}>
                              {t.localAddr} {t.remoteAddr ? `→ ${t.remoteAddr}` : '→ 动态路由'}
                            </span>
                          </div>
                          <div className="mono" style={{ fontSize: 11.5, color: 'var(--muted)', marginTop: 3 }}>
                            活跃连接: {t.activeConnections} · ↑ {formatBytes(t.txBytes)} · ↓ {formatBytes(t.rxBytes)}
                          </div>
                        </div>
                        <button
                          type="button"
                          className="btn btn-danger btn-sm"
                          onClick={() => void stopSshTunnel(t.tunnelId)}
                        >
                          停止
                        </button>
                      </div>
                    ))}
                  </div>
                )}
              </div>
            </div>
          </div>
        </div>
      )}
      {/* Device Neighbor Discovery (LLDP / CDP) Modal */}
      {neighborModalOpen && activeTab && (
        <div
          style={{
            position: 'fixed',
            inset: 0,
            zIndex: 92,
            background: 'rgba(15,23,42,0.58)',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            padding: 16,
          }}
          onClick={() => !neighborBusy && setNeighborModalOpen(false)}
        >
          <div
            className="card"
            style={{ width: 'min(860px, 96vw)', maxHeight: '86vh', overflow: 'auto', margin: 0 }}
            onClick={(e) => e.stopPropagation()}
          >
            <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', marginBottom: 12, gap: 8 }}>
              <div className="row" style={{ gap: 8, alignItems: 'center' }}>
                <Network size={16} />
                <strong style={{ fontSize: 15 }}>获取网络邻居（LLDP / CDP）</strong>
                <Pill tone="accent" sq mono>{activeTab.title}</Pill>
              </div>
              <button
                type="button"
                className="btn btn-sm"
                disabled={neighborBusy}
                onClick={() => setNeighborModalOpen(false)}
              >
                <X size={13} /> 关闭
              </button>
            </div>

            <div className="stack" style={{ gap: 10 }}>
              <div className="grid-3" style={{ gap: 8 }}>
                <div>
                  <label className="field-label">当前设备名（用于拓扑节点标识）</label>
                  <input
                    className="input mono"
                    value={neighborLocalDevice}
                    onChange={(e) => setNeighborLocalDevice(e.target.value)}
                    placeholder="SW-CORE-01"
                  />
                </div>
                <div>
                  <label className="field-label">设备厂商命令模板</label>
                  <select
                    className="select"
                    value={neighborVendor}
                    onChange={(e) => setNeighborVendor(e.target.value as TopoVendor | 'auto')}
                  >
                    <option value="auto">自动识别（按终端回显判断）</option>
                    <option value="h3c">华三 H3C (display lldp neighbor-information)</option>
                    <option value="huawei">华为 Huawei (display lldp neighbor)</option>
                    <option value="cisco">思科 Cisco (show cdp / lldp neighbors detail)</option>
                    <option value="ruijie">锐捷 Ruijie (show lldp neighbors detail)</option>
                    <option value="juniper">Juniper Junos (show lldp neighbors)</option>
                    <option value="linux">Linux (lldpctl)</option>
                  </select>
                </div>
                <div style={{ display: 'flex', alignItems: 'flex-end', gap: 6, flexWrap: 'wrap' }}>
                  <button
                    type="button"
                    className="btn btn-primary btn-sm"
                    disabled={neighborBusy || activeTab.status !== 'open'}
                    onClick={() => void runAutoNeighborQuery()}
                  >
                    <RefreshCw size={13} />
                    {neighborBusy ? '正在采集解析...' : '自动执行查询并解析'}
                  </button>
                  <button
                    type="button"
                    className="btn btn-sm"
                    disabled={neighborBusy}
                    onClick={parseNeighborsFromScreen}
                    title="不发送任何新命令，直接从当前终端已显示内容中提取邻居"
                  >
                    解析当前屏幕
                  </button>
                </div>
              </div>

              {neighborWarnings.length > 0 && (
                <Banner tone="warn">{neighborWarnings.join(' ')}</Banner>
              )}

              {neighborRecords.length === 0 ? (
                <div
                  style={{
                    padding: '22px 14px',
                    borderRadius: 10,
                    border: '1px dashed var(--border)',
                    textAlign: 'center',
                    color: 'var(--muted)',
                    fontSize: 12.5,
                  }}
                >
                  点击上方 <strong>「自动执行查询并解析」</strong>（只读 LLDP/CDP 查询，自动处理分页），或先在终端中手动执行{' '}
                  <code className="mono">display lldp neighbor-information list</code> /{' '}
                  <code className="mono">show cdp neighbors detail</code> 后点击 <strong>「解析当前屏幕」</strong>。
                </div>
              ) : (
                <>
                  {/* Smart selection & endpoint filter bar */}
                  <div
                    className="row-wrap"
                    style={{
                      justifyContent: 'space-between',
                      alignItems: 'center',
                      gap: 8,
                      padding: '8px 10px',
                      borderRadius: 10,
                      background: 'var(--surface-2)',
                      border: '1px solid var(--border)',
                    }}
                  >
                    <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
                      <button
                        type="button"
                        className="btn btn-sm"
                        onClick={() => {
                          const next = new Set<string>();
                          neighborAnnotated.forEach((item) => {
                            if (item.cls.isNetworkDevice) next.add(item.key);
                          });
                          setNeighborSelectedKeys(next);
                        }}
                      >
                        仅选网络设备 ({neighborNetworkCount})
                      </button>
                      <button
                        type="button"
                        className="btn btn-sm"
                        onClick={() =>
                          setNeighborSelectedKeys(new Set(neighborAnnotated.map((item) => item.key)))
                        }
                      >
                        全选 ({neighborAnnotated.length})
                      </button>
                      <button
                        type="button"
                        className="btn btn-sm"
                        onClick={() => setNeighborSelectedKeys(new Set())}
                      >
                        全不选
                      </button>
                      <label
                        className="row"
                        style={{ gap: 5, fontSize: 12, color: 'var(--ink-2)', cursor: 'pointer', userSelect: 'none' }}
                      >
                        <input
                          type="checkbox"
                          checked={neighborHideEndpoints}
                          onChange={(e) => setNeighborHideEndpoints(e.target.checked)}
                        />
                        <span>隐藏疑似 PC/终端 ({neighborEndpointCount})</span>
                      </label>
                    </div>
                    <input
                      className="input input-sm"
                      style={{ width: 170 }}
                      value={neighborFilterKw}
                      onChange={(e) => setNeighborFilterKw(e.target.value)}
                      placeholder="过滤端口 / 设备 / IP..."
                    />
                  </div>

                  <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
                    <div style={{ fontSize: 12.5, color: 'var(--ink-2)' }}>
                      共识别 <strong>{neighborRecords.length}</strong> 条（网络设备{' '}
                      <strong style={{ color: 'var(--ok)' }}>{neighborNetworkCount}</strong> · 疑似终端/PC{' '}
                      <strong>{neighborEndpointCount}</strong>），当前已勾选{' '}
                      <strong style={{ color: 'var(--accent)' }}>{selectedNeighborRecords.length}</strong> 条
                    </div>
                    <div className="row-wrap" style={{ gap: 6 }}>
                      <button
                        type="button"
                        className="btn btn-sm"
                        disabled={selectedNeighborRecords.length === 0}
                        onClick={async () => {
                          const md = [
                            '| 本端设备 | 本端端口 | 对端设备 | 对端端口 | 对端管理 IP | 协议 |',
                            '| :--- | :--- | :--- | :--- | :--- | :--- |',
                            ...selectedNeighborRecords.map(
                              (r) =>
                                `| ${r.localDevice} | ${r.localPort} | ${r.remoteDevice} | ${r.remotePort} | ${r.remoteIp || '—'} | ${r.protocol} |`,
                            ),
                          ].join('\n');
                          if (await copyText(md)) toast(`已复制已选 ${selectedNeighborRecords.length} 条邻居 Markdown`);
                        }}
                      >
                        <Copy size={12} /> 复制已选 Markdown
                      </button>
                      <button
                        type="button"
                        className="btn btn-primary btn-sm"
                        disabled={selectedNeighborRecords.length === 0}
                        onClick={sendNeighborsToTopology}
                      >
                        <Waypoints size={13} /> 送入拓扑图 (已选 {selectedNeighborRecords.length} / {neighborRecords.length})
                      </button>
                    </div>
                  </div>

                  <div className="table-wrap">
                    <table className="table">
                      <thead>
                        <tr>
                          <th style={{ width: 34, textAlign: 'center' }}>
                            <input
                              type="checkbox"
                              aria-label="全选或取消全选当前可见邻居"
                              checked={
                                neighborFilteredRows.length > 0 &&
                                neighborFilteredRows.every((item) => neighborSelectedKeys.has(item.key))
                              }
                              onChange={(e) => {
                                const checked = e.target.checked;
                                setNeighborSelectedKeys((prev) => {
                                  const next = new Set(prev);
                                  neighborFilteredRows.forEach((item) => {
                                    if (checked) next.add(item.key);
                                    else next.delete(item.key);
                                  });
                                  return next;
                                });
                              }}
                            />
                          </th>
                          <th>本端端口</th>
                          <th>对端设备 & 类型</th>
                          <th>对端端口</th>
                          <th>管理 IP</th>
                          <th>协议</th>
                          <th style={{ whiteSpace: 'nowrap' }}>快捷跳连</th>
                        </tr>
                      </thead>
                      <tbody>
                        {neighborFilteredRows.map(({ nb, key, cls }) => {
                          const checked = neighborSelectedKeys.has(key);
                          const toggleRow = () => {
                            setNeighborSelectedKeys((prev) => {
                              const next = new Set(prev);
                              if (next.has(key)) next.delete(key);
                              else next.add(key);
                              return next;
                            });
                          };
                          return (
                            <tr
                              key={key}
                              onClick={toggleRow}
                              style={{
                                cursor: 'pointer',
                                opacity: checked ? 1 : 0.56,
                                background: checked ? 'var(--accent-soft)' : undefined,
                              }}
                            >
                              <td style={{ textAlign: 'center' }} onClick={(e) => e.stopPropagation()}>
                                <input
                                  type="checkbox"
                                  checked={checked}
                                  onChange={toggleRow}
                                />
                              </td>
                              <td className="mono">{nb.localPort}</td>
                              <td>
                                <div className="row-wrap" style={{ gap: 6, alignItems: 'center' }}>
                                  <span style={{ fontWeight: 600 }}>{nb.remoteDevice}</span>
                                  <Pill
                                    tone={cls.isNetworkDevice ? 'ok' : 'neutral'}
                                    sq
                                    title={cls.reason}
                                  >
                                    {cls.isNetworkDevice ? '网络设备' : '疑似终端/PC'}
                                  </Pill>
                                </div>
                                {nb.remotePlatform ? (
                                  <div style={{ fontSize: 11, color: 'var(--muted)', marginTop: 2 }}>
                                    {nb.remotePlatform.slice(0, 56)}
                                  </div>
                                ) : !cls.isNetworkDevice ? (
                                  <div style={{ fontSize: 11, color: 'var(--muted)', marginTop: 2 }}>
                                    {cls.reason}
                                  </div>
                                ) : null}
                              </td>
                              <td className="mono">{nb.remotePort}</td>
                              <td className="mono">{nb.remoteIp || '—'}</td>
                              <td>
                                <Pill tone={nb.protocol === 'CDP' ? 'violet' : 'accent'} sq>
                                  {nb.protocol}
                                </Pill>
                              </td>
                              <td style={{ whiteSpace: 'nowrap' }} onClick={(e) => e.stopPropagation()}>
                                {nb.remoteIp ? (
                                  <div className="row" style={{ gap: 4, flexWrap: 'nowrap' }}>
                                    <button
                                      type="button"
                                      className="btn btn-sm"
                                      onClick={() => jumpConnectNeighbor(nb, 'ssh')}
                                    >
                                      SSH
                                    </button>
                                    <button
                                      type="button"
                                      className="btn btn-sm"
                                      onClick={() => jumpConnectNeighbor(nb, 'telnet')}
                                    >
                                      Telnet
                                    </button>
                                  </div>
                                ) : (
                                  <span style={{ color: 'var(--muted)', fontSize: 12 }}>—</span>
                                )}
                              </td>
                            </tr>
                          );
                        })}
                      </tbody>
                    </table>
                  </div>
                </>
              )}
            </div>
          </div>
        </div>
      )}
    </div>
  );
};

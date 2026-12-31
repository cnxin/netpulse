import React, { useMemo, useState } from 'react';
import {
  DndContext,
  DragOverlay,
  KeyboardSensor,
  PointerSensor,
  closestCenter,
  useSensor,
  useSensors,
  type DragEndEvent,
  type DragStartEvent,
} from '@dnd-kit/core';
import {
  SortableContext,
  arrayMove,
  rectSortingStrategy,
  sortableKeyboardCoordinates,
  useSortable,
  verticalListSortingStrategy,
} from '@dnd-kit/sortable';
import { restrictToVerticalAxis } from '@dnd-kit/modifiers';
import { CSS } from '@dnd-kit/utilities';
import {
  ArrowLeftRight,
  Bell,
  Clock,
  Copy,
  Flag,
  Globe,
  GripVertical,
  Moon,
  Pause,
  Pin,
  Play,
  Plus,
  RefreshCw,
  RotateCcw,
  Square,
  Sun,
  Timer,
  Trash2,
  Volume2,
  VolumeX,
} from 'lucide-react';
import {
  NTP_PRESET_SERVERS,
  WORLD_TZ_PRESETS,
  formatClockInZone,
  formatHmsDuration,
  formatStopwatchDisplay,
  parseCivilInputToUtcMs,
  useClock,
  type FormattedClockParts,
  type WorldClockItem,
} from '../../context/ClockContext';
import { useApp } from '../../context/AppContext';
import { PageHeader, Pill } from '../../components/ui';
import { DateTimePickerButton } from '../../components/DateTimePicker';
import { AnimatedNumber } from '../../components/AnimatedNumber';
import { Tooltip } from '../../components/Tooltip';
import { copyText, readStorage, writeStorage } from '../../utils/format';

type ClockSectionId = 'master' | 'timers' | 'world';
const DEFAULT_CLOCK_SECTIONS: ClockSectionId[] = ['master', 'timers', 'world'];
const STORAGE_CLOCK_LAYOUT = 'np_v3_clock_layout_v1';

interface SavedClockLayout {
  sections: ClockSectionId[];
  timersSwapped: boolean;
}

function loadClockLayout(): SavedClockLayout {
  const saved = readStorage<SavedClockLayout | null>(STORAGE_CLOCK_LAYOUT, null);
  const validSet = new Set<ClockSectionId>(DEFAULT_CLOCK_SECTIONS);
  if (
    saved &&
    Array.isArray(saved.sections) &&
    saved.sections.length === 3 &&
    saved.sections.every((s) => validSet.has(s)) &&
    new Set(saved.sections).size === 3
  ) {
    return { sections: saved.sections, timersSwapped: Boolean(saved.timersSwapped) };
  }
  return { sections: DEFAULT_CLOCK_SECTIONS, timersSwapped: false };
}

const SortableClockSection: React.FC<{
  id: ClockSectionId;
  children: (handle: React.ReactNode) => React.ReactNode;
}> = ({ id, children }) => {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id });
  const handle = (
    <Tooltip content="按住上下拖拽调整模块顺序">
      <button
        type="button"
        className="np-drag-handle"
        style={{ width: 22, height: 24, marginLeft: -4 }}
        aria-label={`拖拽调整模块位置 ${id}`}
        {...attributes}
        {...listeners}
      >
        <GripVertical size={14} />
      </button>
    </Tooltip>
  );
  return (
    <div
      ref={setNodeRef}
      className={isDragging ? 'np-sortable-card dragging' : undefined}
      style={{
        transform: CSS.Translate.toString(transform),
        transition,
        position: 'relative',
        zIndex: isDragging ? 10 : undefined,
      }}
    >
      {children(handle)}
    </div>
  );
};

const SortableWorldClockCard: React.FC<{
  item: WorldClockItem;
  parts: FormattedClockParts;
  dayRel: string;
  diffStr: string;
  isPrimary: boolean;
  onSetPrimary: () => void;
  onRemove: () => void;
}> = ({ item, parts: p, dayRel, diffStr, isPrimary, onSetPrimary, onRemove }) => {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id: item.id });

  return (
    <div
      ref={setNodeRef}
      className={`np-sortable-card${isDragging ? ' dragging' : ''}`}
      style={{
        background: 'var(--surface-2)',
        border: `1px solid ${isPrimary ? 'var(--accent-border)' : 'var(--border)'}`,
        borderRadius: 12,
        padding: '12px 14px',
        display: 'flex',
        flexDirection: 'column',
        justifyContent: 'space-between',
        gap: 6,
        minWidth: 0,
        cursor: 'grab',
        touchAction: 'none',
        transform: CSS.Transform.toString(transform),
        transition,
      }}
      title="按住拖拽可自由调整世界时钟顺序"
      {...attributes}
      {...listeners}
    >
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 6, minHeight: 26 }}>
        <div
          style={{
            display: 'flex',
            alignItems: 'center',
            gap: 4,
            fontWeight: 700,
            fontSize: 13.5,
            overflow: 'hidden',
            textOverflow: 'ellipsis',
            whiteSpace: 'nowrap',
            minWidth: 0,
          }}
          title={item.label}
        >
          <GripVertical size={13} style={{ color: 'var(--muted)', flexShrink: 0, marginLeft: -3 }} />
          <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{item.label}</span>
        </div>
        <div
          style={{ display: 'inline-flex', alignItems: 'center', gap: 2, flexShrink: 0 }}
          onPointerDown={(e) => e.stopPropagation()}
        >
          <Tooltip content={isPrimary ? '当前已是主时钟时区' : '设为主时钟时区'}>
            <button
              type="button"
              className="icon-btn"
              style={{
                width: 24,
                height: 24,
                color: isPrimary ? 'var(--accent)' : undefined,
              }}
              onClick={onSetPrimary}
              aria-label={`将 ${item.label} 设为主时钟`}
            >
              <Pin size={12} />
            </button>
          </Tooltip>
          <button
            type="button"
            className="icon-btn"
            style={{ width: 24, height: 24 }}
            onClick={onRemove}
            title="移除该世界时钟"
            aria-label={`移除 ${item.label}`}
          >
            <Trash2 size={13} />
          </button>
        </div>
      </div>

      <div
        className="mono"
        style={{
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'space-between',
          gap: 8,
          fontSize: 11,
          lineHeight: 1.3,
          minHeight: 16,
        }}
      >
        <span
          style={{
            color: 'var(--muted)',
            overflow: 'hidden',
            textOverflow: 'ellipsis',
            whiteSpace: 'nowrap',
            minWidth: 0,
          }}
          title={item.tz}
        >
          {item.tz}
        </span>
        <span style={{ color: 'var(--ink-2)', fontWeight: 600, whiteSpace: 'nowrap', flexShrink: 0 }}>
          {p.offsetLabel}
        </span>
      </div>

      <div
        className="mono"
        style={{
          fontSize: 24,
          fontWeight: 800,
          lineHeight: 1.2,
          fontVariantNumeric: 'tabular-nums',
          letterSpacing: '0.02em',
          padding: '2px 0',
          whiteSpace: 'nowrap',
        }}
      >
        {p.time}
      </div>

      <div
        style={{
          display: 'flex',
          justifyContent: 'space-between',
          alignItems: 'center',
          gap: 6,
          fontSize: 11.5,
          color: 'var(--muted)',
          whiteSpace: 'nowrap',
        }}
      >
        <span className="mono">
          {p.date} {p.weekday}
        </span>
        <span style={{ display: 'inline-flex', alignItems: 'center', gap: 4, flexShrink: 0 }}>
          <span>
            {dayRel} ({diffStr})
          </span>
          {p.isNight ? <Moon size={12} /> : <Sun size={12} />}
        </span>
      </div>
    </div>
  );
};

const DURATION_PRESETS = [
  { label: '30 秒', sec: 30 },
  { label: '1 分', sec: 60 },
  { label: '5 分', sec: 300 },
  { label: '10 分', sec: 600 },
  { label: '15 分', sec: 900 },
  { label: '30 分', sec: 1800 },
  { label: '1 小时', sec: 3600 },
];

const QUICK_LAP_TAGS = ['割接开始', '主备切换', '路由收敛', '业务验证通过', '观察无异常', '触发回退'];
const CUTOVER_TIME_SHORTCUTS = ['23:00:00', '00:00:00', '02:00:00'];

type SourceTab = 'system' | 'ntp' | 'custom';

export const CutoverClockPage: React.FC = () => {
  const { toast } = useApp();
  const clock = useClock();

  const [clockLayout, setClockLayout] = useState<SavedClockLayout>(loadClockLayout);
  const [activeWorldDragId, setActiveWorldDragId] = useState<string | null>(null);

  const dndSensors = useSensors(
    useSensor(PointerSensor, { activationConstraint: { distance: 6 } }),
    useSensor(KeyboardSensor, { coordinateGetter: sortableKeyboardCoordinates }),
  );

  const updateClockLayout = (updater: (prev: SavedClockLayout) => SavedClockLayout) => {
    setClockLayout((prev) => {
      const next = updater(prev);
      writeStorage(STORAGE_CLOCK_LAYOUT, next);
      return next;
    });
  };

  const handleSectionDragEnd = (ev: DragEndEvent) => {
    const { active, over } = ev;
    if (!over || active.id === over.id) return;
    updateClockLayout((prev) => {
      const oldIdx = prev.sections.indexOf(active.id as ClockSectionId);
      const newIdx = prev.sections.indexOf(over.id as ClockSectionId);
      if (oldIdx < 0 || newIdx < 0) return prev;
      return { ...prev, sections: arrayMove(prev.sections, oldIdx, newIdx) };
    });
  };

  const handleWorldDragStart = (ev: DragStartEvent) => {
    setActiveWorldDragId(String(ev.active.id));
  };

  const handleWorldDragEnd = (ev: DragEndEvent) => {
    const { active, over } = ev;
    setActiveWorldDragId(null);
    if (!over || active.id === over.id) return;
    clock.reorderWorldClocks(String(active.id), String(over.id));
  };

  const isCustomLayout =
    clockLayout.timersSwapped ||
    clockLayout.sections.some((s, i) => s !== DEFAULT_CLOCK_SECTIONS[i]);

  const primaryParts = useMemo(
    () => formatClockInZone(clock.nowUtcMs, clock.primaryTz, clock.use12h),
    [clock.nowUtcMs, clock.primaryTz, clock.use12h],
  );
  const utcParts = useMemo(
    () => formatClockInZone(clock.nowUtcMs, 'UTC', false),
    [clock.nowUtcMs],
  );

  // Unified time source tab (declutters the previous 2 heavy subcards + 11 buttons)
  const [sourceTab, setSourceTab] = useState<SourceTab>(clock.sourceKind);
  const [customInput, setCustomInput] = useState(() => `${primaryParts.date} ${primaryParts.time.slice(0, 8)}`);

  // Primary timezone selector (only reveals manual input when user chooses custom)
  const isPresetPrimaryTz =
    clock.primaryTz === clock.systemTz || WORLD_TZ_PRESETS.some((p) => p.tz === clock.primaryTz);
  const [showCustomPrimaryTz, setShowCustomPrimaryTz] = useState(!isPresetPrimaryTz);
  const [customPrimaryTzInput, setCustomPrimaryTzInput] = useState(clock.primaryTz);

  // World clocks add & time converter preview
  const [addTz, setAddTz] = useState('America/New_York');
  const [showCustomAddTz, setShowCustomAddTz] = useState(false);
  const [addLabel, setAddLabel] = useState('');
  const [addErr, setAddErr] = useState('');
  const [previewSpec, setPreviewSpec] = useState('');
  const [previewTz, setPreviewTz] = useState(clock.primaryTz);

  const previewUtcMs = useMemo(() => {
    if (!previewSpec.trim()) return null;
    return parseCivilInputToUtcMs(previewSpec, clock.nowUtcMs, previewTz, false);
  }, [previewSpec, previewTz, clock.nowUtcMs]);

  const effectiveWorldUtcMs = previewUtcMs ?? clock.nowUtcMs;
  const worldRefParts = useMemo(
    () => formatClockInZone(effectiveWorldUtcMs, clock.primaryTz, false),
    [effectiveWorldUtcMs, clock.primaryTz],
  );

  // Cutover countdown inputs
  const [cdTab, setCdTab] = useState<'target' | 'duration'>(clock.countdown.mode);
  const [cdLabel, setCdLabel] = useState(clock.countdown.label || '夜间核心割接');
  const [cdTargetTime, setCdTargetTime] = useState('00:00:00');
  const [cdRollbackTime, setCdRollbackTime] = useState('03:00:00');
  const [cdWindowEndTime, setCdWindowEndTime] = useState('04:00:00');
  const [cdTargetTz, setCdTargetTz] = useState(clock.primaryTz);
  const [cdCustomMins, setCdCustomMins] = useState('15');
  const [cdErr, setCdErr] = useState('');

  // Stopwatch lap input
  const [lapNote, setLapNote] = useState('');

  const handleApplyCustomTime = () => {
    const ms = parseCivilInputToUtcMs(customInput, clock.nowUtcMs, clock.primaryTz, false);
    if (ms === null) {
      toast('时间格式无效，请输入 YYYY-MM-DD HH:MM:SS 或 HH:MM:SS');
      return;
    }
    clock.setCustomUtcMs(ms);
    toast('已切换为自定义基准时间（按单调时钟连续走字，不修改系统时钟）');
  };

  const handleApplyPrimaryTz = (nextTz: string) => {
    const clean = nextTz.trim();
    if (!clean) return;
    clock.setPrimaryTz(clean);
    setCustomPrimaryTzInput(clean);
  };

  const handleAddWorldClock = () => {
    const err = clock.addWorldClock(addTz, addLabel);
    if (err) {
      setAddErr(err);
      return;
    }
    setAddErr('');
    setAddLabel('');
    toast('已添加到世界时钟面板');
  };

  const handleStartTargetCutover = () => {
    setCdErr('');
    const targetMs = parseCivilInputToUtcMs(cdTargetTime, clock.nowUtcMs, cdTargetTz, true);
    if (targetMs === null) {
      setCdErr('目标时间格式无效（支持 HH:MM、HH:MM:SS 或 YYYY-MM-DD HH:MM:SS）');
      return;
    }
    let rollbackMs: number | null = null;
    if (cdRollbackTime.trim()) {
      const r = parseCivilInputToUtcMs(cdRollbackTime, targetMs, cdTargetTz, true);
      if (r === null) {
        setCdErr('回退红线时间格式无效');
        return;
      }
      rollbackMs = r;
    }
    let endMs: number | null = null;
    if (cdWindowEndTime.trim()) {
      const e = parseCivilInputToUtcMs(cdWindowEndTime, targetMs, cdTargetTz, true);
      if (e === null) {
        setCdErr('变更窗口结束时间格式无效');
        return;
      }
      endMs = e;
    }
    clock.startTargetCountdown({
      label: cdLabel,
      targetUtcMs: targetMs,
      targetTz: cdTargetTz,
      rollbackUtcMs: rollbackMs,
      windowEndUtcMs: endMs,
    });
    toast(`已启动割接倒计时：${cdLabel || '夜间核心割接'}`);
  };

  const phaseMeta = useMemo(() => {
    switch (clock.countdownPhase) {
      case 'imminent':
        return { label: '临近割接 (<1分钟)', tone: 'err' as const };
      case 'soon':
        return { label: '预备阶段 (<10分钟)', tone: 'warn' as const };
      case 'counting':
        return { label: '等待割接窗口', tone: 'accent' as const };
      case 'elapsed':
        return { label: '割接进行中 (T+)', tone: 'ok' as const };
      case 'rollback_warn':
        return { label: '已达回退红线', tone: 'warn' as const };
      case 'overtime':
        return { label: '已超变更窗口', tone: 'err' as const };
      default:
        return { label: '未启动', tone: 'neutral' as const };
    }
  }, [clock.countdownPhase]);

  const windowProgress = useMemo(() => {
    const { active, targetUtcMs, windowEndUtcMs, rollbackUtcMs } = clock.countdown;
    if (!active || !targetUtcMs || !windowEndUtcMs || windowEndUtcMs <= targetUtcMs) return null;
    const total = windowEndUtcMs - targetUtcMs;
    const elapsed = Math.max(0, clock.nowUtcMs - targetUtcMs);
    const pct = Math.min(100, (elapsed / total) * 100);
    const rollbackPct =
      rollbackUtcMs && rollbackUtcMs > targetUtcMs && rollbackUtcMs < windowEndUtcMs
        ? ((rollbackUtcMs - targetUtcMs) / total) * 100
        : null;
    return { pct, rollbackPct, total };
  }, [clock.countdown, clock.nowUtcMs]);

  const copyTimeline = async () => {
    if (clock.swLaps.length === 0) {
      toast('暂无打点记录可导出');
      return;
    }
    const ok = await copyText(clock.exportLapsMarkdown());
    toast(ok ? '已复制 Markdown 割接时间线' : '复制失败');
  };

  const sourceLabel =
    clock.sourceKind === 'ntp'
      ? `NTP 已校准 (${clock.ntpInfo?.server ?? clock.ntpServer})`
      : clock.sourceKind === 'custom'
        ? '自定义基准'
        : '系统时钟';

  const ntpPresetValue = NTP_PRESET_SERVERS.some((s) => s.host === clock.ntpServer)
    ? clock.ntpServer
    : '__custom';

  const quickTagStyle: React.CSSProperties = {
    border: '1px solid transparent',
    background: 'var(--surface-2)',
    color: 'var(--ink-2)',
    borderRadius: 8,
    padding: '4px 9px',
    fontSize: 12,
    fontWeight: 500,
    cursor: 'pointer',
    lineHeight: 1.3,
  };

  return (
    <div className="stack">
      <PageHeader
        title="割接时钟与世界时间"
        subtitle="秒级主时钟、全球 IANA 时区、只读 SNTP 校时、自定义基准、割接倒计时与里程碑秒表"
        badge={
          <Pill tone={clock.sourceKind === 'ntp' ? 'ok' : clock.sourceKind === 'custom' ? 'warn' : 'accent'}>
            {sourceLabel}
          </Pill>
        }
        back
        actions={
          <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
            <div className="seg" role="group" aria-label="时间制式">
              <button
                type="button"
                className={`seg-btn${!clock.use12h ? ' active' : ''}`}
                onClick={() => clock.setUse12h(false)}
              >
                24H
              </button>
              <button
                type="button"
                className={`seg-btn${clock.use12h ? ' active' : ''}`}
                onClick={() => clock.setUse12h(true)}
              >
                12H
              </button>
            </div>
            <div className="seg" role="group" aria-label="显示精度">
              <button
                type="button"
                className={`seg-btn${!clock.showMs ? ' active' : ''}`}
                onClick={() => clock.setShowMs(false)}
              >
                秒
              </button>
              <button
                type="button"
                className={`seg-btn${clock.showMs ? ' active' : ''}`}
                onClick={() => clock.setShowMs(true)}
              >
                毫秒
              </button>
            </div>
            <Tooltip content={clock.soundEnabled ? '点击静音（T-10s 与准点响铃已开启）' : '点击开启准点提示音'}>
              <button
                type="button"
                className={`btn btn-sm btn-sq${clock.soundEnabled ? '' : ' btn-ghost'}`}
                onClick={() => clock.setSoundEnabled(!clock.soundEnabled)}
              >
                {clock.soundEnabled ? <Volume2 size={14} /> : <VolumeX size={14} />}
                {clock.soundEnabled ? '提示音' : '静音'}
              </button>
            </Tooltip>
            {clock.soundEnabled && (
              <Tooltip content="试听割接准点提示音">
                <button
                  type="button"
                  className="icon-btn"
                  style={{ width: 32, height: 32 }}
                  onClick={clock.testChime}
                  aria-label="试听提示音"
                >
                  <Bell size={15} />
                </button>
              </Tooltip>
            )}
            {isCustomLayout && (
              <button
                type="button"
                className="btn btn-sm btn-sq"
                onClick={() => {
                  updateClockLayout(() => ({ sections: DEFAULT_CLOCK_SECTIONS, timersSwapped: false }));
                  toast('已恢复割接时钟默认模块布局');
                }}
              >
                <RotateCcw size={12} /> 恢复布局
              </button>
            )}
          </div>
        }
      />

      <DndContext
        sensors={dndSensors}
        collisionDetection={closestCenter}
        modifiers={[restrictToVerticalAxis]}
        onDragEnd={handleSectionDragEnd}
      >
        <SortableContext items={clockLayout.sections} strategy={verticalListSortingStrategy}>
          <div className="stack" style={{ gap: 14 }}>
            {clockLayout.sections.map((secId) => {
              if (secId === 'master') {
                return (
                  <SortableClockSection key="master" id="master">
                    {(sectionHandle) => (
      <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
        <div
          style={{
            display: 'flex',
            flexWrap: 'wrap',
            alignItems: 'flex-start',
            justifyContent: 'space-between',
            gap: 16,
          }}
        >
          <div style={{ minWidth: 0 }}>
            <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap', marginBottom: 4 }}>
              {sectionHandle}
              <Clock size={15} style={{ color: 'var(--accent)' }} />
              <span style={{ fontWeight: 700, fontSize: 13.5 }}>{clock.primaryTz}</span>
              <Pill tone="neutral" sq>{primaryParts.offsetLabel}</Pill>
              {clock.primaryTz === clock.systemTz && <Pill tone="ok" sq>本机时区</Pill>}
              {clock.sourceKind === 'ntp' && clock.ntpInfo && (
                <Pill tone="ok" sq mono>
                  偏差 {clock.ntpInfo.offsetMs >= 0 ? '+' : ''}
                  {clock.ntpInfo.offsetMs.toFixed(1)}ms · RTT {clock.ntpInfo.rttMs.toFixed(1)}ms
                </Pill>
              )}
              {clock.sourceKind === 'custom' && <Pill tone="warn" sq>自定义走字中</Pill>}
            </div>
            <div
              className="mono"
              style={{
                fontSize: 'clamp(36px, 6vw, 56px)',
                fontWeight: 800,
                letterSpacing: '0.03em',
                lineHeight: 1.08,
                fontVariantNumeric: 'tabular-nums',
              }}
            >
              {clock.showMs ? primaryParts.timeWithMs : primaryParts.time}
            </div>
            <div style={{ display: 'flex', gap: 14, flexWrap: 'wrap', marginTop: 6, color: 'var(--muted)', fontSize: 13 }}>
              <span className="mono">
                {primaryParts.date} {primaryParts.weekday}
              </span>
              <span className="mono">
                UTC <strong style={{ color: 'var(--ink-2)' }}>{utcParts.time}</strong> ({utcParts.date})
              </span>
            </div>
          </div>

          {/* Clean Single-Row Primary Timezone Selector */}
          <div style={{ display: 'flex', flexDirection: 'column', gap: 6, minWidth: 230, flex: '0 1 280px' }}>
            <label className="label" style={{ marginBottom: 0 }}>主时钟时区</label>
            <div className="row" style={{ gap: 6 }}>
              <select
                className="select select-sm"
                style={{ flex: 1, minWidth: 0 }}
                value={showCustomPrimaryTz ? '__custom' : clock.primaryTz}
                onChange={(e) => {
                  if (e.target.value === '__custom') {
                    setShowCustomPrimaryTz(true);
                  } else {
                    setShowCustomPrimaryTz(false);
                    handleApplyPrimaryTz(e.target.value);
                  }
                }}
              >
                <option value={clock.systemTz}>自动本机 ({clock.systemTz})</option>
                {WORLD_TZ_PRESETS.filter((p) => p.tz !== clock.systemTz).map((p) => (
                  <option key={p.tz} value={p.tz}>
                    {p.label} ({p.tz})
                  </option>
                ))}
                <option value="__custom">自定义 IANA / UTC±偏移…</option>
              </select>
              {clock.primaryTz !== clock.systemTz && (
                <button
                  type="button"
                  className="btn btn-sm btn-sq"
                  onClick={() => {
                    setShowCustomPrimaryTz(false);
                    handleApplyPrimaryTz(clock.systemTz);
                  }}
                >
                  本机
                </button>
              )}
            </div>
            {showCustomPrimaryTz && (
              <div className="row" style={{ gap: 6 }}>
                <input
                  className="input input-sm mono"
                  style={{ flex: 1, minWidth: 0 }}
                  value={customPrimaryTzInput}
                  onChange={(e) => setCustomPrimaryTzInput(e.target.value)}
                  onKeyDown={(e) => e.key === 'Enter' && handleApplyPrimaryTz(customPrimaryTzInput)}
                  placeholder="Europe/London 或 UTC+05:30"
                />
                <button
                  type="button"
                  className="btn btn-sm btn-sq"
                  onClick={() => handleApplyPrimaryTz(customPrimaryTzInput)}
                >
                  应用
                </button>
              </div>
            )}
          </div>
        </div>

        {/* Unified Time Source Calibration Strip */}
        <div
          style={{
            background: 'var(--surface-2)',
            border: '1px solid var(--border)',
            borderRadius: 12,
            padding: '10px 12px',
            display: 'flex',
            flexDirection: 'column',
            gap: 10,
          }}
        >
          <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
            <div className="seg" role="tablist" aria-label="时钟基准来源">
              <button
                type="button"
                className={`seg-btn${sourceTab === 'system' ? ' active' : ''}`}
                onClick={() => {
                  setSourceTab('system');
                  if (clock.sourceKind !== 'system') clock.resetToSystem();
                }}
              >
                系统时钟
              </button>
              <button
                type="button"
                className={`seg-btn${sourceTab === 'ntp' ? ' active' : ''}`}
                onClick={() => setSourceTab('ntp')}
              >
                SNTP 只读校时
              </button>
              <button
                type="button"
                className={`seg-btn${sourceTab === 'custom' ? ' active' : ''}`}
                onClick={() => setSourceTab('custom')}
              >
                自定义基准
              </button>
            </div>

            {clock.sourceKind !== 'system' && (
              <button
                type="button"
                className="btn btn-sm btn-sq"
                onClick={() => {
                  clock.resetToSystem();
                  setSourceTab('system');
                }}
              >
                <RotateCcw size={13} /> 恢复系统时间
              </button>
            )}
          </div>

          {sourceTab === 'system' && (
            <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
              <span style={{ fontSize: 12.5, color: 'var(--muted)' }}>
                当前跟随设备系统时间运行；如需精准对时可切换至 SNTP 只读校时（不修改操作系统时钟）。
              </span>
              <button
                type="button"
                className="btn btn-sm btn-sq"
                disabled={clock.ntpBusy}
                onClick={() => {
                  setSourceTab('ntp');
                  void clock.syncNtp();
                }}
              >
                <RefreshCw size={13} className={clock.ntpBusy ? 'spin' : ''} />
                一键 SNTP 校时
              </button>
            </div>
          )}

          {sourceTab === 'ntp' && (
            <div style={{ display: 'flex', flexDirection: 'column', gap: 6 }}>
              <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
                <select
                  className="select select-sm"
                  style={{ width: 165 }}
                  value={ntpPresetValue}
                  onChange={(e) => {
                    if (e.target.value !== '__custom') {
                      clock.setNtpServer(e.target.value);
                    }
                  }}
                >
                  {NTP_PRESET_SERVERS.map((s) => (
                    <option key={s.host} value={s.host}>
                      {s.label}
                    </option>
                  ))}
                  <option value="__custom">自定义 NTP 服务器</option>
                </select>
                <input
                  className="input input-sm mono"
                  style={{ flex: 1, minWidth: 160 }}
                  value={clock.ntpServer}
                  onChange={(e) => clock.setNtpServer(e.target.value)}
                  onKeyDown={(e) => e.key === 'Enter' && void clock.syncNtp()}
                  placeholder="ntp.aliyun.com 或内网 NTP IP"
                />
                <button
                  type="button"
                  className="btn btn-sm btn-cta btn-sq"
                  disabled={clock.ntpBusy}
                  onClick={() => void clock.syncNtp()}
                >
                  <RefreshCw size={13} className={clock.ntpBusy ? 'spin' : ''} />
                  {clock.ntpBusy ? '校时中…' : '立即校时'}
                </button>
              </div>
              {clock.ntpError && <div style={{ fontSize: 12, color: 'var(--err)' }}>{clock.ntpError}</div>}
              {clock.ntpInfo && (
                <div className="mono" style={{ fontSize: 11.5, color: 'var(--muted)' }}>
                  解析 {clock.ntpInfo.resolvedIp}:{clock.ntpInfo.port} · Stratum {clock.ntpInfo.stratum} · Ref {clock.ntpInfo.referenceId || '-'}
                </div>
              )}
            </div>
          )}

          {sourceTab === 'custom' && (
            <div className="row-wrap" style={{ gap: 8, alignItems: 'center' }}>
              <input
                className="input input-sm mono"
                style={{ width: 195 }}
                value={customInput}
                onChange={(e) => setCustomInput(e.target.value)}
                onKeyDown={(e) => e.key === 'Enter' && handleApplyCustomTime()}
                placeholder="2026-12-24 23:55:00"
              />
              <button type="button" className="btn btn-sm btn-cta btn-sq" onClick={handleApplyCustomTime}>
                设为基准
              </button>
              <div className="seg" role="group" aria-label="微调偏移" style={{ marginLeft: 'auto' }}>
                {[-60, -10, -1, 1, 10, 60].map((d) => (
                  <button
                    key={d}
                    type="button"
                    className="seg-btn mono"
                    style={{ padding: '4px 8px', fontSize: 11.5 }}
                    onClick={() => clock.adjustCustomSeconds(d)}
                  >
                    {d > 0 ? `+${d}s` : `${d}s`}
                  </button>
                ))}
              </div>
            </div>
          )}
        </div>
      </div>
                    )}
                  </SortableClockSection>
                );
              }

              if (secId === 'timers') {
                return (
                  <SortableClockSection key="timers" id="timers">
                    {(sectionHandle) => (
      <div className="grid-2" style={{ alignItems: 'stretch' }}>
        {/* Cutover Countdown & Maintenance Window */}
        <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 12, order: clockLayout.timersSwapped ? 2 : 1 }}>
          <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
            <div className="row" style={{ gap: 7 }}>
              {!clockLayout.timersSwapped && sectionHandle}
              <Timer size={16} style={{ color: 'var(--accent)' }} />
              <span style={{ fontWeight: 700, fontSize: 15 }}>割接倒计时</span>
              <Pill tone={phaseMeta.tone} sq>{phaseMeta.label}</Pill>
            </div>
            <div className="row" style={{ gap: 6 }}>
              <Tooltip content="左右互换「割接倒计时」与「正向秒表」位置">
                <button
                  type="button"
                  className="icon-btn"
                  style={{ width: 28, height: 28 }}
                  onClick={() => updateClockLayout((prev) => ({ ...prev, timersSwapped: !prev.timersSwapped }))}
                  aria-label="左右互换倒计时与秒表"
                >
                  <ArrowLeftRight size={13} />
                </button>
              </Tooltip>
              <div className="seg" role="tablist" aria-label="倒计时模式">
              <button
                type="button"
                className={`seg-btn${cdTab === 'target' ? ' active' : ''}`}
                onClick={() => setCdTab('target')}
              >
                定点割接
              </button>
                <button
                  type="button"
                  className={`seg-btn${cdTab === 'duration' ? ' active' : ''}`}
                  onClick={() => setCdTab('duration')}
                >
                  时长倒计时
                </button>
              </div>
            </div>
          </div>

          <div
            style={{
              background: 'var(--surface-2)',
              borderRadius: 12,
              padding: '16px 14px',
              border: `1px solid ${
                clock.countdownPhase === 'imminent' || clock.countdownPhase === 'overtime'
                  ? 'var(--err)'
                  : clock.countdownPhase === 'soon' || clock.countdownPhase === 'rollback_warn'
                    ? 'var(--warn)'
                    : clock.countdownPhase === 'elapsed'
                      ? 'var(--ok)'
                      : 'var(--border)'
              }`,
              textAlign: 'center',
            }}
          >
            <div style={{ fontSize: 12, color: 'var(--muted)', marginBottom: 4 }}>
              {clock.countdown.active ? clock.countdown.label : '切页后台持续计时，到达 0 自动切换 T+ 正计时'}
            </div>
            <div
              className="mono"
              style={{
                fontSize: 'clamp(28px, 4.2vw, 40px)',
                fontWeight: 800,
                fontVariantNumeric: 'tabular-nums',
                color:
                  clock.countdownPhase === 'imminent' || clock.countdownPhase === 'overtime'
                    ? 'var(--err)'
                    : clock.countdownPhase === 'soon' || clock.countdownPhase === 'rollback_warn'
                      ? 'var(--warn)'
                      : clock.countdownPhase === 'elapsed'
                        ? 'var(--ok)'
                        : 'var(--ink)',
              }}
            >
              {clock.countdownDisplay}
            </div>
            {clock.countdown.active && clock.countdown.targetUtcMs && (
              <div className="mono" style={{ fontSize: 11.5, color: 'var(--muted)', marginTop: 4 }}>
                目标：{formatClockInZone(clock.countdown.targetUtcMs, clock.countdown.targetTz).date}{' '}
                {formatClockInZone(clock.countdown.targetUtcMs, clock.countdown.targetTz).time} ({clock.countdown.targetTz})
              </div>
            )}

            {windowProgress && (
              <div style={{ marginTop: 10 }}>
                <div style={{ position: 'relative', height: 7, background: 'var(--border)', borderRadius: 99, overflow: 'hidden' }}>
                  <div
                    style={{
                      width: `${windowProgress.pct}%`,
                      height: '100%',
                      background:
                        clock.countdownPhase === 'overtime'
                          ? 'var(--err)'
                          : clock.countdownPhase === 'rollback_warn'
                            ? 'var(--warn)'
                            : 'var(--ok)',
                      transition: 'width 0.25s linear',
                    }}
                  />
                  {windowProgress.rollbackPct !== null && (
                    <div
                      title="回退红线"
                      style={{
                        position: 'absolute',
                        left: `${windowProgress.rollbackPct}%`,
                        top: 0,
                        bottom: 0,
                        width: 2,
                        background: 'var(--err)',
                      }}
                    />
                  )}
                </div>
                <div className="mono" style={{ display: 'flex', justifyContent: 'space-between', fontSize: 11, color: 'var(--muted)', marginTop: 4 }}>
                  <span>
                    窗口 <AnimatedNumber value={windowProgress.pct} suffix="%" format={{ maximumFractionDigits: 0 }} />
                  </span>
                  {clock.countdown.rollbackUtcMs && (
                    <span>回退线 {formatClockInZone(clock.countdown.rollbackUtcMs, clock.countdown.targetTz).time}</span>
                  )}
                  {clock.countdown.windowEndUtcMs && (
                    <span>结束 {formatClockInZone(clock.countdown.windowEndUtcMs, clock.countdown.targetTz).time}</span>
                  )}
                </div>
              </div>
            )}

            {clock.countdown.active && (
              <div className="row" style={{ justifyContent: 'center', gap: 8, marginTop: 12 }}>
                {clock.countdown.mode === 'duration' && (
                  <button type="button" className="btn btn-sm btn-sq" onClick={clock.togglePauseDuration}>
                    {clock.countdown.pausedRemainingMs !== null ? <Play size={13} /> : <Pause size={13} />}
                    {clock.countdown.pausedRemainingMs !== null ? '继续' : '暂停'}
                  </button>
                )}
                <button type="button" className="btn btn-sm btn-sq" onClick={clock.stopCountdown}>
                  <Square size={12} /> 结束倒计时
                </button>
              </div>
            )}
          </div>

          {cdTab === 'target' ? (
            <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
              <div className="grid-2" style={{ gap: 8 }}>
                <div>
                  <label className="label">割接任务名</label>
                  <input className="input input-sm" style={{ width: '100%' }} value={cdLabel} onChange={(e) => setCdLabel(e.target.value)} />
                </div>
                <div>
                  <label className="label">目标时区</label>
                  <select className="select select-sm" style={{ width: '100%' }} value={cdTargetTz} onChange={(e) => setCdTargetTz(e.target.value)}>
                    <option value={clock.primaryTz}>主时钟 ({clock.primaryTz})</option>
                    <option value="UTC">UTC 协调世界时</option>
                    {clock.worldClocks
                      .filter((w) => w.tz !== clock.primaryTz && w.tz !== 'UTC')
                      .map((w) => (
                        <option key={w.id} value={w.tz}>
                          {w.label} ({w.tz})
                        </option>
                      ))}
                  </select>
                </div>
              </div>
              <div className="grid-3" style={{ gap: 8 }}>
                <div>
                  <label className="label">开始时刻</label>
                  <div className="row" style={{ gap: 6 }}>
                    <input
                      className="input input-sm mono"
                      style={{ flex: 1, minWidth: 0 }}
                      value={cdTargetTime}
                      onChange={(e) => setCdTargetTime(e.target.value)}
                      placeholder="00:00:00"
                    />
                    <DateTimePickerButton
                      value={cdTargetTime}
                      onChange={setCdTargetTime}
                      ariaLabel="选择割接开始日期与时刻"
                    />
                  </div>
                </div>
                <div>
                  <label className="label">回退红线（可选）</label>
                  <div className="row" style={{ gap: 6 }}>
                    <input
                      className="input input-sm mono"
                      style={{ flex: 1, minWidth: 0 }}
                      value={cdRollbackTime}
                      onChange={(e) => setCdRollbackTime(e.target.value)}
                      placeholder="03:00:00"
                    />
                    <DateTimePickerButton
                      value={cdRollbackTime}
                      onChange={setCdRollbackTime}
                      ariaLabel="选择回退红线日期与时刻"
                    />
                  </div>
                </div>
                <div>
                  <label className="label">窗口结束（可选）</label>
                  <div className="row" style={{ gap: 6 }}>
                    <input
                      className="input input-sm mono"
                      style={{ flex: 1, minWidth: 0 }}
                      value={cdWindowEndTime}
                      onChange={(e) => setCdWindowEndTime(e.target.value)}
                      placeholder="04:00:00"
                    />
                    <DateTimePickerButton
                      value={cdWindowEndTime}
                      onChange={setCdWindowEndTime}
                      ariaLabel="选择窗口结束日期与时刻"
                    />
                  </div>
                </div>
              </div>
              {cdErr && <div style={{ fontSize: 12, color: 'var(--err)' }}>{cdErr}</div>}
              <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
                <div className="row" style={{ gap: 6 }}>
                  <span style={{ fontSize: 12, color: 'var(--muted)' }}>常用：</span>
                  {CUTOVER_TIME_SHORTCUTS.map((t) => (
                    <button key={t} type="button" className="mono" style={quickTagStyle} onClick={() => setCdTargetTime(t)}>
                      {t.slice(0, 5)}
                    </button>
                  ))}
                </div>
                <button type="button" className="btn btn-cta btn-sm btn-sq" onClick={handleStartTargetCutover}>
                  <Play size={13} /> 启动倒计时
                </button>
              </div>
            </div>
          ) : (
            <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
              <div className="row-wrap" style={{ gap: 6 }}>
                {DURATION_PRESETS.map((p) => (
                  <button
                    key={p.sec}
                    type="button"
                    style={quickTagStyle}
                    onClick={() => {
                      clock.startDurationCountdown(p.sec, `${p.label}倒计时`);
                      toast(`已开始 ${p.label} 倒计时`);
                    }}
                  >
                    {p.label}
                  </button>
                ))}
              </div>
              <div className="row" style={{ gap: 8 }}>
                <input
                  className="input input-sm mono"
                  type="number"
                  min={1}
                  max={1440}
                  style={{ width: 96 }}
                  value={cdCustomMins}
                  onChange={(e) => setCdCustomMins(e.target.value)}
                />
                <span style={{ fontSize: 12.5, color: 'var(--muted)' }}>分钟观察期</span>
                <button
                  type="button"
                  className="btn btn-cta btn-sm btn-sq"
                  style={{ marginLeft: 'auto' }}
                  onClick={() => {
                    const mins = Number(cdCustomMins);
                    if (!Number.isFinite(mins) || mins <= 0) return;
                    clock.startDurationCountdown(Math.round(mins * 60), `${mins} 分钟变更观察`);
                  }}
                >
                  <Play size={13} /> 开始倒计时
                </button>
              </div>
            </div>
          )}
        </div>

        {/* Cutover Stopwatch & Milestones */}
        <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 12, order: clockLayout.timersSwapped ? 1 : 2 }}>
          <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
            <div className="row" style={{ gap: 7 }}>
              {clockLayout.timersSwapped && sectionHandle}
              <Flag size={16} style={{ color: 'var(--ok)' }} />
              <span style={{ fontWeight: 700, fontSize: 15 }}>正向秒表与打点</span>
            </div>
            <div className="row" style={{ gap: 6 }}>
              <button type="button" className="btn btn-sm btn-sq" onClick={copyTimeline}>
                <Copy size={13} /> 复制时间线
              </button>
              {clock.swLaps.length > 0 && (
                <button type="button" className="btn btn-sm btn-sq" onClick={clock.swClearLaps}>
                  清空
                </button>
              )}
            </div>
          </div>

          <div
            style={{
              background: 'var(--surface-2)',
              borderRadius: 12,
              padding: '16px 14px',
              border: '1px solid var(--border)',
              textAlign: 'center',
            }}
          >
            <div
              className="mono"
              style={{
                fontSize: 'clamp(28px, 4.2vw, 40px)',
                fontWeight: 800,
                fontVariantNumeric: 'tabular-nums',
              }}
            >
              {formatStopwatchDisplay(clock.swElapsedMs)}
            </div>
            <div className="row" style={{ justifyContent: 'center', gap: 8, marginTop: 12, flexWrap: 'wrap' }}>
              <button type="button" className="btn btn-cta btn-sm btn-sq" onClick={clock.swToggle}>
                {clock.swRunning ? <Pause size={13} /> : <Play size={13} />}
                {clock.swRunning ? '暂停' : clock.swElapsedMs > 0 ? '继续' : '开始计时'}
              </button>
              <button
                type="button"
                className="btn btn-sm btn-sq"
                onClick={() => {
                  clock.swAddLap(lapNote);
                  setLapNote('');
                }}
              >
                <Flag size={13} /> 记录打点
              </button>
              <button type="button" className="btn btn-sm btn-sq" onClick={clock.swReset}>
                <RotateCcw size={13} /> 归零
              </button>
            </div>
          </div>

          <div style={{ display: 'flex', flexDirection: 'column', gap: 8 }}>
            <input
              className="input input-sm"
              style={{ width: '100%' }}
              value={lapNote}
              onChange={(e) => setLapNote(e.target.value)}
              placeholder="输入里程碑备注后按回车记录（或点击下方快捷标签）"
              onKeyDown={(e) => {
                if (e.key === 'Enter') {
                  clock.swAddLap(lapNote);
                  setLapNote('');
                }
              }}
            />
            <div className="row-wrap" style={{ gap: 6 }}>
              {QUICK_LAP_TAGS.map((tag) => (
                <button
                  key={tag}
                  type="button"
                  style={quickTagStyle}
                  onClick={() => clock.swAddLap(tag)}
                >
                  + {tag}
                </button>
              ))}
            </div>
          </div>

          {clock.swLaps.length > 0 ? (
            <div className="table-wrap" style={{ maxHeight: 190, overflowY: 'auto', border: '1px solid var(--border)', borderRadius: 10 }}>
              <table className="np-table" style={{ fontSize: 12 }}>
                <thead>
                  <tr>
                    <th>#</th>
                    <th>时间</th>
                    <th>累计 (T+)</th>
                    <th>间隔 (Δ)</th>
                    <th>备注</th>
                  </tr>
                </thead>
                <tbody>
                  {clock.swLaps.map((l) => (
                    <tr key={l.idx}>
                      <td className="mono">{l.idx}</td>
                      <td className="mono">{l.wallTime.split(' ')[1]}</td>
                      <td className="mono">{formatHmsDuration(l.elapsedMs)}</td>
                      <td className="mono" style={{ color: 'var(--muted)' }}>
                        +{formatHmsDuration(l.deltaMs)}
                      </td>
                      <td>{l.note}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ) : (
            <div style={{ fontSize: 12, color: 'var(--muted)', textAlign: 'center', padding: '8px 0' }}>
              打点记录完成后，可一键复制 Markdown 时间线贴入割接工单
            </div>
          )}
        </div>
      </div>
                    )}
                  </SortableClockSection>
                );
              }

              const activeDragWorldItem = activeWorldDragId
                ? clock.worldClocks.find((w) => w.id === activeWorldDragId) ?? null
                : null;
              const activeDragWorldParts = activeDragWorldItem
                ? formatClockInZone(effectiveWorldUtcMs, activeDragWorldItem.tz, clock.use12h)
                : null;

              return (
                <SortableClockSection key="world" id="world">
                  {(sectionHandle) => (
      <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
        <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
          <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
            {sectionHandle}
            <Globe size={16} style={{ color: 'var(--violet)' }} />
            <span style={{ fontWeight: 700, fontSize: 15 }}>世界时间</span>
            <Pill tone="neutral" sq>{clock.worldClocks.length} 个城市</Pill>
            <span style={{ fontSize: 11.5, color: 'var(--muted)' }}>按住卡片可拖拽换位</span>
            {previewUtcMs !== null && <Pill tone="warn" sq>换算预览中</Pill>}
          </div>
          <button type="button" className="btn btn-sm btn-sq" onClick={clock.resetWorldClocks}>
            <RotateCcw size={13} /> 恢复默认
          </button>
        </div>

        {/* Compact Time Preview Bar */}
        <div
          className="row-wrap"
          style={{
            gap: 8,
            alignItems: 'center',
            background: 'var(--surface-2)',
            padding: '8px 10px',
            borderRadius: 10,
            border: '1px solid var(--border)',
          }}
        >
          <span style={{ fontSize: 12, fontWeight: 600, color: 'var(--ink-2)' }}>跨区换算：</span>
          <input
            className="input input-sm mono"
            style={{ width: 215 }}
            value={previewSpec}
            onChange={(e) => setPreviewSpec(e.target.value)}
            placeholder="00:00 或 2026-12-24 02:00"
          />
          <select className="select select-sm" style={{ minWidth: 195 }} value={previewTz} onChange={(e) => setPreviewTz(e.target.value)}>
            <option value={clock.primaryTz}>主时钟 ({clock.primaryTz})</option>
            <option value="UTC">UTC</option>
            {WORLD_TZ_PRESETS.filter((p) => p.tz !== clock.primaryTz && p.tz !== 'UTC').map((p) => (
              <option key={p.tz} value={p.tz}>
                {p.label}
              </option>
            ))}
          </select>
          {previewSpec && (
            <button type="button" className="btn btn-sm btn-sq" onClick={() => setPreviewSpec('')}>
              回到实时
            </button>
          )}
        </div>

        {/* World Clocks Grid (Drag-and-Drop Reorderable via dnd-kit) */}
        <DndContext
          sensors={dndSensors}
          collisionDetection={closestCenter}
          onDragStart={handleWorldDragStart}
          onDragEnd={handleWorldDragEnd}
          onDragCancel={() => setActiveWorldDragId(null)}
        >
          <SortableContext items={clock.worldClocks.map((c) => c.id)} strategy={rectSortingStrategy}>
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(228px, 1fr))', gap: 10 }}>
              {clock.worldClocks.map((item) => {
                const p = formatClockInZone(effectiveWorldUtcMs, item.tz, clock.use12h);
                const diffMin = p.offsetMinutes - worldRefParts.offsetMinutes;
                const diffSign = diffMin > 0 ? '+' : diffMin < 0 ? '-' : '';
                const absMin = Math.abs(diffMin);
                const diffStr =
                  diffMin === 0
                    ? '同步'
                    : absMin % 60 === 0
                      ? `${diffSign}${absMin / 60}h`
                      : `${diffSign}${Math.floor(absMin / 60)}h${String(absMin % 60).padStart(2, '0')}m`;
                const dayRel =
                  p.dayKey === worldRefParts.dayKey ? '今日' : p.dayKey > worldRefParts.dayKey ? '次日' : '昨日';

                return (
                  <SortableWorldClockCard
                    key={item.id}
                    item={item}
                    parts={p}
                    dayRel={dayRel}
                    diffStr={diffStr}
                    isPrimary={item.tz === clock.primaryTz}
                    onSetPrimary={() => {
                      clock.setPrimaryTz(item.tz);
                      toast(`已将「${item.label}」设为主时钟时区`);
                    }}
                    onRemove={() => clock.removeWorldClock(item.id)}
                  />
                );
              })}
            </div>
          </SortableContext>
          <DragOverlay>
            {activeDragWorldItem && activeDragWorldParts ? (
              <div className="np-sortable-overlay" style={{ width: 240, display: 'flex', flexDirection: 'column', gap: 6 }}>
                <div style={{ display: 'flex', alignItems: 'center', gap: 5, fontWeight: 700, fontSize: 13.5 }}>
                  <GripVertical size={13} style={{ color: 'var(--accent)' }} />
                  <span>{activeDragWorldItem.label}</span>
                </div>
                <div className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>
                  {activeDragWorldItem.tz} · {activeDragWorldParts.offsetLabel}
                </div>
                <div className="mono" style={{ fontSize: 22, fontWeight: 800 }}>
                  {activeDragWorldParts.time}
                </div>
              </div>
            ) : null}
          </DragOverlay>
        </DndContext>

        {/* Add World Clock Form */}
        <div className="row-wrap" style={{ gap: 8, alignItems: 'center', paddingTop: 8, borderTop: '1px solid var(--border)' }}>
          <select
            className="select select-sm"
            style={{ width: 215 }}
            value={showCustomAddTz ? '__custom' : addTz}
            onChange={(e) => {
              if (e.target.value === '__custom') {
                setShowCustomAddTz(true);
              } else {
                setShowCustomAddTz(false);
                setAddTz(e.target.value);
              }
            }}
          >
            {WORLD_TZ_PRESETS.map((p) => (
              <option key={p.tz} value={p.tz}>
                [{p.region}] {p.label}
              </option>
            ))}
            <option value="__custom">自定义 IANA / UTC±偏移…</option>
          </select>
          {showCustomAddTz && (
            <input
              className="input input-sm mono"
              style={{ width: 175 }}
              value={addTz}
              onChange={(e) => setAddTz(e.target.value)}
              placeholder="Europe/Berlin 或 UTC+05:30"
            />
          )}
          <input
            className="input input-sm"
            style={{ flex: 1, minWidth: 150 }}
            value={addLabel}
            onChange={(e) => setAddLabel(e.target.value)}
            onKeyDown={(e) => e.key === 'Enter' && handleAddWorldClock()}
            placeholder="自定义备注（如：法兰克福 POP）"
          />
          <button type="button" className="btn btn-cta btn-sm btn-sq" onClick={handleAddWorldClock}>
            <Plus size={14} /> 添加城市
          </button>
        </div>
        {addErr && <div style={{ fontSize: 12, color: 'var(--err)' }}>{addErr}</div>}
      </div>
                  )}
                </SortableClockSection>
              );
            })}
          </div>
        </SortableContext>
      </DndContext>
    </div>
  );
};

import React, { useMemo, useState } from 'react';
import {
  Clock,
  Copy,
  Flag,
  Globe,
  Moon,
  Pause,
  Play,
  Plus,
  RefreshCw,
  RotateCcw,
  SlidersHorizontal,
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
} from '../../context/ClockContext';
import { useApp } from '../../context/AppContext';
import { PageHeader, Pill } from '../../components/ui';
import { copyText } from '../../utils/format';
import { isTauriNative } from '../../services/nativeBridge';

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

export const CutoverClockPage: React.FC = () => {
  const { toast } = useApp();
  const clock = useClock();
  const native = isTauriNative();

  const primaryParts = useMemo(
    () => formatClockInZone(clock.nowUtcMs, clock.primaryTz, clock.use12h),
    [clock.nowUtcMs, clock.primaryTz, clock.use12h],
  );
  const utcParts = useMemo(
    () => formatClockInZone(clock.nowUtcMs, 'UTC', false),
    [clock.nowUtcMs],
  );

  // Time source controls
  const [customInput, setCustomInput] = useState(() => `${primaryParts.date} ${primaryParts.time.slice(0, 8)}`);
  const [customPrimaryTzInput, setCustomPrimaryTzInput] = useState(clock.primaryTz);

  // World clocks add & time converter preview
  const [addTz, setAddTz] = useState('America/New_York');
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
        return { label: '已达回退红线！', tone: 'warn' as const };
      case 'overtime':
        return { label: '已超出变更窗口！', tone: 'err' as const };
      default:
        return { label: '未启动', tone: 'neutral' as const };
    }
  }, [clock.countdownPhase]);

  // Progress ratio during maintenance window (target -> windowEnd)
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
        ? '自定义基准时间'
        : '系统本地时钟';

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
      <PageHeader
        title="割接时钟与世界时间"
        subtitle="秒级主时钟、全球 IANA 时区（自动适配本地时区与夏令时）、只读 SNTP 校时、自定义基准、割接倒计时与打点秒表"
        badge={
          <Pill tone={clock.sourceKind === 'ntp' ? 'ok' : clock.sourceKind === 'custom' ? 'warn' : 'accent'}>
            {sourceLabel}
          </Pill>
        }
        back
        actions={
          <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            <button
              type="button"
              className={`btn btn-sm${clock.use12h ? ' btn-primary' : ' btn-ghost'}`}
              onClick={() => clock.setUse12h(!clock.use12h)}
            >
              {clock.use12h ? '12H' : '24H'}
            </button>
            <button
              type="button"
              className={`btn btn-sm${clock.showMs ? ' btn-primary' : ' btn-ghost'}`}
              onClick={() => clock.setShowMs(!clock.showMs)}
            >
              毫秒
            </button>
            <button
              type="button"
              className="btn btn-sm btn-ghost"
              onClick={() => clock.setSoundEnabled(!clock.soundEnabled)}
              title={clock.soundEnabled ? '点击静音（T-10s 与准点响铃已开启）' : '点击开启割接准点提示音'}
            >
              {clock.soundEnabled ? <Volume2 size={14} /> : <VolumeX size={14} />}
              {clock.soundEnabled ? '提示音开' : '已静音'}
            </button>
            <button type="button" className="btn btn-sm btn-ghost" onClick={clock.testChime}>
              试听
            </button>
          </div>
        }
      />

      {/* Primary Precision Clock & Time Source */}
      <div className="card">
        <div
          style={{
            display: 'flex',
            flexWrap: 'wrap',
            alignItems: 'center',
            justifyContent: 'space-between',
            gap: 16,
            paddingBottom: 14,
            borderBottom: '1px solid var(--border)',
          }}
        >
          <div style={{ minWidth: 0 }}>
            <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap', marginBottom: 4 }}>
              <Clock size={16} style={{ color: 'var(--accent)' }} />
              <span style={{ fontWeight: 700, fontSize: 13 }}>{clock.primaryTz}</span>
              <Pill tone="neutral">{primaryParts.offsetLabel}</Pill>
              {clock.primaryTz === clock.systemTz && <Pill tone="ok">本机时区</Pill>}
              {clock.sourceKind === 'ntp' && clock.ntpInfo && (
                <Pill tone="ok">
                  本机偏差 {clock.ntpInfo.offsetMs >= 0 ? '+' : ''}
                  {clock.ntpInfo.offsetMs.toFixed(1)}ms · RTT {clock.ntpInfo.rttMs.toFixed(1)}ms
                </Pill>
              )}
              {clock.sourceKind === 'custom' && <Pill tone="warn">自定义走字中（未改系统时间）</Pill>}
            </div>
            <div
              className="mono"
              style={{
                fontSize: 'clamp(34px, 6vw, 56px)',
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
                UTC: <strong>{utcParts.time}</strong> ({utcParts.date})
              </span>
            </div>
          </div>

          {/* Primary Timezone Selector (international ready) */}
          <div style={{ display: 'flex', flexDirection: 'column', gap: 6, minWidth: 230, flex: '0 1 280px' }}>
            <label style={{ fontSize: 12, color: 'var(--muted)' }}>主时钟时区（自动识别设备时区，支持国际 IANA / UTC±偏移）</label>
            <div style={{ display: 'flex', gap: 6 }}>
              <select
                className="input input-sm"
                style={{ flex: 1, minWidth: 0 }}
                value={WORLD_TZ_PRESETS.some((p) => p.tz === clock.primaryTz) ? clock.primaryTz : '__custom'}
                onChange={(e) => {
                  if (e.target.value !== '__custom') handleApplyPrimaryTz(e.target.value);
                }}
              >
                <option value={clock.systemTz}>自动本机 ({clock.systemTz})</option>
                {WORLD_TZ_PRESETS.filter((p) => p.tz !== clock.systemTz).map((p) => (
                  <option key={p.tz} value={p.tz}>
                    {p.label} ({p.tz})
                  </option>
                ))}
                {!WORLD_TZ_PRESETS.some((p) => p.tz === clock.primaryTz) && clock.primaryTz !== clock.systemTz && (
                  <option value="__custom">{clock.primaryTz}</option>
                )}
              </select>
              <button
                type="button"
                className="btn btn-sm btn-ghost"
                onClick={() => handleApplyPrimaryTz(clock.systemTz)}
                title="恢复设备自动时区"
              >
                本机
              </button>
            </div>
            <div style={{ display: 'flex', gap: 6 }}>
              <input
                className="input input-sm mono"
                style={{ flex: 1, minWidth: 0 }}
                value={customPrimaryTzInput}
                onChange={(e) => setCustomPrimaryTzInput(e.target.value)}
                placeholder="如 Europe/London 或 UTC+05:30"
              />
              <button
                type="button"
                className="btn btn-sm btn-ghost"
                onClick={() => handleApplyPrimaryTz(customPrimaryTzInput)}
              >
                应用
              </button>
            </div>
          </div>
        </div>

        {/* Time Source Controls: System / NTP / Custom */}
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(260px, 1fr))', gap: 12, marginTop: 14 }}>
          <div style={{ background: 'var(--surface-2)', borderRadius: 12, padding: 12, border: '1px solid var(--border)' }}>
            <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 8, marginBottom: 8 }}>
              <span style={{ fontWeight: 700, fontSize: 13 }}>1. 系统时间 / 只读 NTP 校时</span>
              {clock.sourceKind !== 'system' && (
                <button type="button" className="btn btn-sm btn-ghost" onClick={clock.resetToSystem}>
                  <RotateCcw size={13} /> 恢复系统时间
                </button>
              )}
            </div>
            <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', marginBottom: 8 }}>
              <input
                className="input input-sm mono"
                style={{ flex: 1, minWidth: 140 }}
                value={clock.ntpServer}
                onChange={(e) => clock.setNtpServer(e.target.value)}
                placeholder="ntp.aliyun.com 或内网 NTP IP"
              />
              <button
                type="button"
                className="btn btn-sm btn-primary"
                disabled={clock.ntpBusy}
                onClick={() => void clock.syncNtp()}
              >
                <RefreshCw size={13} className={clock.ntpBusy ? 'spin' : ''} />
                {clock.ntpBusy ? '校时中...' : 'SNTP 校时'}
              </button>
            </div>
            <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
              {NTP_PRESET_SERVERS.map((s) => (
                <button
                  key={s.host}
                  type="button"
                  className="chip"
                  onClick={() => {
                    clock.setNtpServer(s.host);
                    if (native) void clock.syncNtp(s.host);
                  }}
                >
                  {s.label}
                </button>
              ))}
            </div>
            {clock.ntpError && (
              <div style={{ marginTop: 8, fontSize: 12, color: 'var(--err)' }}>{clock.ntpError}</div>
            )}
            {clock.ntpInfo && (
              <div className="mono" style={{ marginTop: 8, fontSize: 11.5, color: 'var(--muted)' }}>
                解析 {clock.ntpInfo.resolvedIp}:{clock.ntpInfo.port} · Stratum {clock.ntpInfo.stratum} · Ref {clock.ntpInfo.referenceId || '-'}
              </div>
            )}
          </div>

          <div style={{ background: 'var(--surface-2)', borderRadius: 12, padding: 12, border: '1px solid var(--border)' }}>
            <div style={{ display: 'flex', alignItems: 'center', gap: 6, fontWeight: 700, fontSize: 13, marginBottom: 8 }}>
              <SlidersHorizontal size={14} /> 2. 自定义基准时间（不修改系统时钟）
            </div>
            <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', marginBottom: 8 }}>
              <input
                className="input input-sm mono"
                style={{ flex: 1, minWidth: 165 }}
                value={customInput}
                onChange={(e) => setCustomInput(e.target.value)}
                placeholder="2026-12-23 23:55:00"
              />
              <button type="button" className="btn btn-sm btn-primary" onClick={handleApplyCustomTime}>
                设为基准
              </button>
            </div>
            <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', alignItems: 'center' }}>
              <span style={{ fontSize: 12, color: 'var(--muted)' }}>微调：</span>
              {[-60, -10, -1, 1, 10, 60].map((d) => (
                <button
                  key={d}
                  type="button"
                  className="chip mono"
                  onClick={() => clock.adjustCustomSeconds(d)}
                >
                  {d > 0 ? `+${d}s` : `${d}s`}
                </button>
              ))}
            </div>
          </div>
        </div>
      </div>

      {/* Cutover Countdown + Stopwatch Grid */}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(320px, 1fr))', gap: 16 }}>
        {/* Cutover Countdown & Maintenance Window */}
        <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
            <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
              <Timer size={16} style={{ color: 'var(--accent)' }} />
              <span style={{ fontWeight: 700, fontSize: 15 }}>割接倒计时与变更窗口</span>
            </div>
            <Pill tone={phaseMeta.tone}>{phaseMeta.label}</Pill>
          </div>

          {/* Big Countdown Banner */}
          <div
            style={{
              background: 'var(--surface-2)',
              borderRadius: 14,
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
            <div style={{ fontSize: 12.5, color: 'var(--muted)', marginBottom: 4 }}>
              {clock.countdown.active ? clock.countdown.label : '设定目标割接时刻或倒计时时长（切页不中断）'}
            </div>
            <div
              className="mono"
              style={{
                fontSize: 'clamp(28px, 4.5vw, 42px)',
                fontWeight: 800,
                fontVariantNumeric: 'tabular-nums',
                color:
                  clock.countdownPhase === 'imminent' || clock.countdownPhase === 'overtime'
                    ? 'var(--err)'
                    : clock.countdownPhase === 'soon' || clock.countdownPhase === 'rollback_warn'
                      ? 'var(--warn)'
                      : clock.countdownPhase === 'elapsed'
                        ? 'var(--ok)'
                        : 'var(--text)',
              }}
            >
              {clock.countdownDisplay}
            </div>
            {clock.countdown.active && clock.countdown.targetUtcMs && (
              <div className="mono" style={{ fontSize: 12, color: 'var(--muted)', marginTop: 4 }}>
                目标：{formatClockInZone(clock.countdown.targetUtcMs, clock.countdown.targetTz).date}{' '}
                {formatClockInZone(clock.countdown.targetUtcMs, clock.countdown.targetTz).time} ({clock.countdown.targetTz})
              </div>
            )}

            {windowProgress && (
              <div style={{ marginTop: 12 }}>
                <div style={{ position: 'relative', height: 8, background: 'var(--border)', borderRadius: 99, overflow: 'hidden' }}>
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
                  <span>窗口进度 {windowProgress.pct.toFixed(0)}%</span>
                  {clock.countdown.rollbackUtcMs && (
                    <span>
                      回退线 {formatClockInZone(clock.countdown.rollbackUtcMs, clock.countdown.targetTz).time}
                    </span>
                  )}
                  {clock.countdown.windowEndUtcMs && (
                    <span>
                      结束 {formatClockInZone(clock.countdown.windowEndUtcMs, clock.countdown.targetTz).time}
                    </span>
                  )}
                </div>
              </div>
            )}

            {clock.countdown.active && (
              <div style={{ display: 'flex', justifyContent: 'center', gap: 8, marginTop: 12 }}>
                {clock.countdown.mode === 'duration' && (
                  <button type="button" className="btn btn-sm btn-ghost" onClick={clock.togglePauseDuration}>
                    {clock.countdown.pausedRemainingMs !== null ? <Play size={13} /> : <Pause size={13} />}
                    {clock.countdown.pausedRemainingMs !== null ? '继续' : '暂停'}
                  </button>
                )}
                <button type="button" className="btn btn-sm btn-ghost" onClick={clock.stopCountdown}>
                  <Square size={13} /> 结束倒计时
                </button>
              </div>
            )}
          </div>

          {/* Mode Tabs */}
          <div style={{ display: 'flex', gap: 6 }}>
            <button
              type="button"
              className={`btn btn-sm${cdTab === 'target' ? ' btn-primary' : ' btn-ghost'}`}
              onClick={() => setCdTab('target')}
            >
              定点割接 (准点 T-)
            </button>
            <button
              type="button"
              className={`btn btn-sm${cdTab === 'duration' ? ' btn-primary' : ' btn-ghost'}`}
              onClick={() => setCdTab('duration')}
            >
              时长倒计时 (观察期)
            </button>
          </div>

          {cdTab === 'target' ? (
            <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
              <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 8 }}>
                <div>
                  <label className="field-label">割接任务名</label>
                  <input className="input input-sm" value={cdLabel} onChange={(e) => setCdLabel(e.target.value)} />
                </div>
                <div>
                  <label className="field-label">目标时区</label>
                  <select className="input input-sm" value={cdTargetTz} onChange={(e) => setCdTargetTz(e.target.value)}>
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
              <div style={{ display: 'grid', gridTemplateColumns: 'repeat(3, minmax(0, 1fr))', gap: 8 }}>
                <div>
                  <label className="field-label">开始时刻 (自动跨午夜)</label>
                  <input
                    className="input input-sm mono"
                    value={cdTargetTime}
                    onChange={(e) => setCdTargetTime(e.target.value)}
                    placeholder="00:00:00"
                  />
                </div>
                <div>
                  <label className="field-label">回退红线 (可选)</label>
                  <input
                    className="input input-sm mono"
                    value={cdRollbackTime}
                    onChange={(e) => setCdRollbackTime(e.target.value)}
                    placeholder="03:00:00"
                  />
                </div>
                <div>
                  <label className="field-label">窗口结束 (可选)</label>
                  <input
                    className="input input-sm mono"
                    value={cdWindowEndTime}
                    onChange={(e) => setCdWindowEndTime(e.target.value)}
                    placeholder="04:00:00"
                  />
                </div>
              </div>
              {cdErr && <div style={{ fontSize: 12, color: 'var(--err)' }}>{cdErr}</div>}
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
                <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                  {['23:00:00', '00:00:00', '02:00:00'].map((t) => (
                    <button key={t} type="button" className="chip mono" onClick={() => setCdTargetTime(t)}>
                      {t}
                    </button>
                  ))}
                </div>
                <button type="button" className="btn btn-primary btn-sm" onClick={handleStartTargetCutover}>
                  <Play size={13} /> 启动定点割接倒计时
                </button>
              </div>
            </div>
          ) : (
            <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
              <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                {DURATION_PRESETS.map((p) => (
                  <button
                    key={p.sec}
                    type="button"
                    className="chip"
                    onClick={() => {
                      clock.startDurationCountdown(p.sec, `${p.label}倒计时`);
                      toast(`已开始 ${p.label} 倒计时`);
                    }}
                  >
                    {p.label}
                  </button>
                ))}
              </div>
              <div style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
                <input
                  className="input input-sm mono"
                  type="number"
                  min={1}
                  max={1440}
                  style={{ width: 100 }}
                  value={cdCustomMins}
                  onChange={(e) => setCdCustomMins(e.target.value)}
                />
                <span style={{ fontSize: 13, color: 'var(--muted)' }}>分钟</span>
                <button
                  type="button"
                  className="btn btn-primary btn-sm"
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
        <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 8 }}>
            <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
              <Flag size={16} style={{ color: 'var(--ok)' }} />
              <span style={{ fontWeight: 700, fontSize: 15 }}>正向秒表与割接打点</span>
            </div>
            <div style={{ display: 'flex', gap: 6 }}>
              <button type="button" className="btn btn-sm btn-ghost" onClick={copyTimeline}>
                <Copy size={13} /> 复制时间线
              </button>
              {clock.swLaps.length > 0 && (
                <button type="button" className="btn btn-sm btn-ghost" onClick={clock.swClearLaps}>
                  清空
                </button>
              )}
            </div>
          </div>

          <div
            style={{
              background: 'var(--surface-2)',
              borderRadius: 14,
              padding: '16px 14px',
              border: '1px solid var(--border)',
              textAlign: 'center',
            }}
          >
            <div
              className="mono"
              style={{
                fontSize: 'clamp(28px, 4.5vw, 42px)',
                fontWeight: 800,
                fontVariantNumeric: 'tabular-nums',
              }}
            >
              {formatStopwatchDisplay(clock.swElapsedMs)}
            </div>
            <div style={{ display: 'flex', justifyContent: 'center', gap: 8, marginTop: 12, flexWrap: 'wrap' }}>
              <button type="button" className="btn btn-primary btn-sm" onClick={clock.swToggle}>
                {clock.swRunning ? <Pause size={13} /> : <Play size={13} />}
                {clock.swRunning ? '暂停' : clock.swElapsedMs > 0 ? '继续' : '开始计时'}
              </button>
              <button
                type="button"
                className="btn btn-sm btn-ghost"
                onClick={() => {
                  clock.swAddLap(lapNote);
                  setLapNote('');
                }}
              >
                <Flag size={13} /> 记录打点
              </button>
              <button type="button" className="btn btn-sm btn-ghost" onClick={clock.swReset}>
                <RotateCcw size={13} /> 归零
              </button>
            </div>
          </div>

          <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            <input
              className="input input-sm"
              style={{ flex: 1, minWidth: 160 }}
              value={lapNote}
              onChange={(e) => setLapNote(e.target.value)}
              placeholder="里程碑备注（如：核心链路切换完成）"
              onKeyDown={(e) => {
                if (e.key === 'Enter') {
                  clock.swAddLap(lapNote);
                  setLapNote('');
                }
              }}
            />
          </div>
          <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            {QUICK_LAP_TAGS.map((tag) => (
              <button
                key={tag}
                type="button"
                className="chip"
                onClick={() => clock.swAddLap(tag)}
              >
                + {tag}
              </button>
            ))}
          </div>

          {clock.swLaps.length > 0 ? (
            <div style={{ maxHeight: 200, overflowY: 'auto', border: '1px solid var(--border)', borderRadius: 10 }}>
              <table className="table" style={{ fontSize: 12 }}>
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
            <div style={{ fontSize: 12.5, color: 'var(--muted)', textAlign: 'center', padding: '10px 0' }}>
              点击上方快捷标签或「记录打点」，割接结束后可一键复制 Markdown 时间线贴入工单
            </div>
          )}
        </div>
      </div>

      {/* World Clocks Section */}
      <div className="card" style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
            <Globe size={16} style={{ color: 'var(--violet)' }} />
            <span style={{ fontWeight: 700, fontSize: 15 }}>世界时间（多时区协作 / 海外友好）</span>
            <Pill tone="neutral">{clock.worldClocks.length} 个城市</Pill>
            {previewUtcMs !== null && <Pill tone="warn">正在预览换算时刻</Pill>}
          </div>
          <button type="button" className="btn btn-sm btn-ghost" onClick={clock.resetWorldClocks}>
            <RotateCcw size={13} /> 恢复默认城市
          </button>
        </div>

        {/* Cutover Time Preview Bar */}
        <div
          style={{
            display: 'flex',
            gap: 8,
            flexWrap: 'wrap',
            alignItems: 'center',
            background: 'var(--surface-2)',
            padding: '8px 10px',
            borderRadius: 10,
            border: '1px solid var(--border)',
          }}
        >
          <span style={{ fontSize: 12.5, fontWeight: 600 }}>割接跨区换算预览：</span>
          <input
            className="input input-sm mono"
            style={{ width: 175 }}
            value={previewSpec}
            onChange={(e) => setPreviewSpec(e.target.value)}
            placeholder="输入如 00:00 或 2026-12-24 02:00"
          />
          <select className="input input-sm" style={{ width: 170 }} value={previewTz} onChange={(e) => setPreviewTz(e.target.value)}>
            <option value={clock.primaryTz}>主时钟 ({clock.primaryTz})</option>
            <option value="UTC">UTC</option>
            {WORLD_TZ_PRESETS.filter((p) => p.tz !== clock.primaryTz && p.tz !== 'UTC').map((p) => (
              <option key={p.tz} value={p.tz}>
                {p.label}
              </option>
            ))}
          </select>
          {previewSpec && (
            <button type="button" className="btn btn-sm btn-ghost" onClick={() => setPreviewSpec('')}>
              回到实时走字
            </button>
          )}
        </div>

        {/* World Clocks Grid */}
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(225px, 1fr))', gap: 10 }}>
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
              <div
                key={item.id}
                style={{
                  background: 'var(--surface-2)',
                  border: '1px solid var(--border)',
                  borderRadius: 12,
                  padding: '12px 13px',
                  display: 'flex',
                  flexDirection: 'column',
                  gap: 6,
                }}
              >
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 6 }}>
                  <div style={{ minWidth: 0 }}>
                    <div style={{ fontWeight: 700, fontSize: 13.5, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                      {item.label}
                    </div>
                    <div className="mono" style={{ fontSize: 11, color: 'var(--muted)' }}>
                      {item.tz} · {p.offsetLabel}
                    </div>
                  </div>
                  <button
                    type="button"
                    className="icon-btn"
                    style={{ width: 26, height: 26 }}
                    onClick={() => clock.removeWorldClock(item.id)}
                    title="移除该世界时钟"
                  >
                    <Trash2 size={13} />
                  </button>
                </div>
                <div className="mono" style={{ fontSize: 24, fontWeight: 800, fontVariantNumeric: 'tabular-nums' }}>
                  {p.time}
                </div>
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', fontSize: 11.5, color: 'var(--muted)' }}>
                  <span className="mono">
                    {p.date} {p.weekday}
                  </span>
                  <span style={{ display: 'inline-flex', alignItems: 'center', gap: 5 }}>
                    <span>
                      {dayRel} ({diffStr})
                    </span>
                    {p.isNight ? <Moon size={12} /> : <Sun size={12} />}
                  </span>
                </div>
              </div>
            );
          })}
        </div>

        {/* Add World Clock Form */}
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center', paddingTop: 6, borderTop: '1px solid var(--border)' }}>
          <select
            className="input input-sm"
            style={{ width: 210 }}
            value={WORLD_TZ_PRESETS.some((p) => p.tz === addTz) ? addTz : '__custom'}
            onChange={(e) => {
              if (e.target.value !== '__custom') setAddTz(e.target.value);
            }}
          >
            {WORLD_TZ_PRESETS.map((p) => (
              <option key={p.tz} value={p.tz}>
                [{p.region}] {p.label} ({p.tz})
              </option>
            ))}
            {!WORLD_TZ_PRESETS.some((p) => p.tz === addTz) && <option value="__custom">自定义：{addTz}</option>}
          </select>
          <input
            className="input input-sm mono"
            style={{ width: 175 }}
            value={addTz}
            onChange={(e) => setAddTz(e.target.value)}
            placeholder="IANA 时区或 UTC+05:30"
          />
          <input
            className="input input-sm"
            style={{ flex: 1, minWidth: 140 }}
            value={addLabel}
            onChange={(e) => setAddLabel(e.target.value)}
            placeholder="自定义备注（如：法兰克福 POP）"
          />
          <button type="button" className="btn btn-primary btn-sm" onClick={handleAddWorldClock}>
            <Plus size={14} /> 添加时钟
          </button>
        </div>
        {addErr && <div style={{ fontSize: 12, color: 'var(--err)' }}>{addErr}</div>}
      </div>
    </div>
  );
};

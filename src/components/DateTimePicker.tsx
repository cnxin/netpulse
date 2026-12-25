import React, { useMemo, useState } from 'react';
import { DayPicker } from 'react-day-picker';
import { zhCN } from 'react-day-picker/locale/zh-CN';
import 'react-day-picker/style.css';
import {
  FloatingPortal,
  autoUpdate,
  flip,
  offset,
  shift,
  useClick,
  useDismiss,
  useFloating,
  useInteractions,
} from '@floating-ui/react';
import { Calendar } from 'lucide-react';

const DEFAULT_TIME_SLOTS = ['22:00:00', '23:00:00', '00:00:00', '02:00:00', '03:00:00', '04:00:00'];

function pad2(n: number): string {
  return String(n).padStart(2, '0');
}

function fmtDateYmd(d: Date): string {
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}

function parseDateAndTime(raw: string): { date: Date; time: string } {
  const trimmed = raw.trim();
  const fullMatch = /^(\d{4})-(\d{1,2})-(\d{1,2})(?:[ T](\d{1,2}:\d{2}(?::\d{2})?))?$/.exec(trimmed);
  if (fullMatch) {
    const y = Number(fullMatch[1]);
    const m = Number(fullMatch[2]) - 1;
    const day = Number(fullMatch[3]);
    const t = fullMatch[4] ? (fullMatch[4].length === 5 ? `${fullMatch[4]}:00` : fullMatch[4]) : '00:00:00';
    return { date: new Date(y, m, day), time: t };
  }
  const timeMatch = /^(\d{1,2}:\d{2}(?::\d{2})?)$/.exec(trimmed);
  const now = new Date();
  if (timeMatch) {
    const t = timeMatch[1].length === 5 ? `${timeMatch[1]}:00` : timeMatch[1];
    return { date: now, time: t };
  }
  return { date: now, time: '00:00:00' };
}

export const DateTimePickerButton: React.FC<{
  value: string;
  onChange: (next: string) => void;
  timeSlots?: string[];
  ariaLabel?: string;
}> = ({ value, onChange, timeSlots = DEFAULT_TIME_SLOTS, ariaLabel = '选择日期与时刻' }) => {
  const [open, setOpen] = useState(false);
  const parsed = useMemo(() => parseDateAndTime(value), [value]);

  const { refs, floatingStyles, context } = useFloating({
    open,
    onOpenChange: setOpen,
    placement: 'bottom-end',
    whileElementsMounted: autoUpdate,
    middleware: [offset(6), flip(), shift({ padding: 10 })],
  });
  const click = useClick(context);
  const dismiss = useDismiss(context);
  const { getReferenceProps, getFloatingProps } = useInteractions([click, dismiss]);

  return (
    <>
      <button
        ref={refs.setReference}
        type="button"
        className="icon-btn"
        style={{
          width: 30,
          height: 30,
          border: `1px solid ${open ? 'var(--accent)' : 'var(--border)'}`,
          borderRadius: 8,
          background: open ? 'var(--accent-soft)' : 'var(--surface)',
          color: open ? 'var(--accent)' : 'var(--ink-2)',
          flexShrink: 0,
        }}
        aria-label={ariaLabel}
        title={ariaLabel}
        {...getReferenceProps()}
      >
        <Calendar size={14} />
      </button>

      {open && (
        <FloatingPortal>
          <div ref={refs.setFloating} style={floatingStyles} className="np-popover np-rdp-wrap" {...getFloatingProps()}>
            <DayPicker
              mode="single"
              locale={zhCN}
              selected={parsed.date}
              onSelect={(d) => {
                if (d) {
                  onChange(`${fmtDateYmd(d)} ${parsed.time}`);
                }
              }}
            />
            <div style={{ borderTop: '1px solid var(--border)', paddingTop: 8, marginTop: 6 }}>
              <div style={{ fontSize: 11, color: 'var(--muted)', marginBottom: 5 }}>快捷时刻：</div>
              <div className="row-wrap" style={{ gap: 4, maxWidth: 248 }}>
                {timeSlots.map((slot) => (
                  <button
                    key={slot}
                    type="button"
                    className={`chip mono${parsed.time === slot ? ' active' : ''}`}
                    style={{ padding: '2px 7px', fontSize: 11 }}
                    onClick={() => {
                      onChange(`${fmtDateYmd(parsed.date)} ${slot}`);
                      setOpen(false);
                    }}
                  >
                    {slot.slice(0, 5)}
                  </button>
                ))}
              </div>
            </div>
          </div>
        </FloatingPortal>
      )}
    </>
  );
};

import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  FloatingPortal,
  autoUpdate,
  flip,
  offset,
  shift,
  size,
  useClick,
  useDismiss,
  useFloating,
  useInteractions,
  useRole,
} from '@floating-ui/react';
import { Check, ChevronDown, Search, X } from 'lucide-react';
import { useApp } from '../context/AppContext';
import {
  filterSubTabItems,
  shouldShowSubTabPicker,
  type SubTabFilterableItem,
  type SubTabPickerMode,
} from '../utils/subTabRail';

export interface SubTabItem<T extends string = string> extends SubTabFilterableItem {
  id: T;
  label: string;
  /** Short description displayed inside the Plan A floating card grid */
  description?: string;
  keywords?: ReadonlyArray<string>;
  icon?: React.ReactNode;
  badge?: React.ReactNode;
  tone?: 'default' | 'warn' | 'err';
}

export interface SubTabRailProps<T extends string = string> {
  items: ReadonlyArray<SubTabItem<T>>;
  activeId: T | null;
  onSelect: (id: T) => void;
  ariaLabel: string;
  /** 'chip' matches rounded pill tabs (Codec / Vendor CLI / Shark); 'seg' matches segmented control (Subnet / SysInfo / Log / Probe) */
  variant?: 'chip' | 'seg';
  /** Controls when the pinned right dropdown button is visible */
  pickerMode?: SubTabPickerMode;
  /** Threshold for pickerMode='auto' (defaults to 6 items) */
  autoThreshold?: number;
  /** Hide quick search input when item count <= searchMinItems (defaults to 5) */
  searchMinItems?: number;
  searchPlaceholder?: string;
  className?: string;
  style?: React.CSSProperties;
}

export function SubTabRail<T extends string = string>({
  items,
  activeId,
  onSelect,
  ariaLabel,
  variant = 'chip',
  pickerMode = 'auto',
  autoThreshold = 6,
  searchMinItems = 5,
  searchPlaceholder,
  className,
  style,
}: SubTabRailProps<T>): React.ReactElement {
  const { locale } = useApp();
  const isEn = locale === 'en';
  const trackRef = useRef<HTMLDivElement | null>(null);
  const searchInputRef = useRef<HTMLInputElement | null>(null);
  const hasMountedRef = useRef(false);

  const [open, setOpen] = useState(false);
  const [query, setQuery] = useState('');
  const [isOverflowing, setIsOverflowing] = useState(false);
  const [fadeLeft, setFadeLeft] = useState(false);
  const [fadeRight, setFadeRight] = useState(false);

  const handleOpenChange = useCallback((next: boolean) => {
    setOpen(next);
    if (!next) setQuery('');
  }, []);

  const { refs, floatingStyles, context } = useFloating({
    open,
    onOpenChange: handleOpenChange,
    placement: 'bottom-end',
    strategy: 'fixed',
    whileElementsMounted: autoUpdate,
    middleware: [
      offset(8),
      flip({ padding: 12 }),
      shift({ padding: 10 }),
      size({
        padding: 10,
        apply({ availableWidth, availableHeight, elements }) {
          const capW = items.length <= 4 ? 440 : 620;
          const maxW = Math.min(capW, Math.max(260, availableWidth));
          const maxH = Math.min(430, Math.max(200, availableHeight));
          Object.assign(elements.floating.style, {
            width: `${maxW}px`,
            maxHeight: `${maxH}px`,
          });
        },
      }),
    ],
  });

  const click = useClick(context);
  const dismiss = useDismiss(context, { outsidePressEvent: 'mousedown' });
  const role = useRole(context, { role: 'dialog' });
  const { getReferenceProps, getFloatingProps } = useInteractions([click, dismiss, role]);

  const syncScrollMeta = useCallback(() => {
    const el = trackRef.current;
    if (!el) return;
    const maxScroll = Math.max(0, el.scrollWidth - el.clientWidth);
    const overflow = maxScroll > 2;
    setIsOverflowing(overflow);
    setFadeLeft(overflow && el.scrollLeft > 4);
    setFadeRight(overflow && el.scrollLeft < maxScroll - 4);
  }, []);

  // Measure horizontal overflow on mount, resize, and items changes
  useEffect(() => {
    const el = trackRef.current;
    if (!el) return;
    syncScrollMeta();
    const raf = window.requestAnimationFrame(syncScrollMeta);
    let ro: ResizeObserver | null = null;
    if (typeof ResizeObserver !== 'undefined') {
      ro = new ResizeObserver(syncScrollMeta);
      ro.observe(el);
      if (el.parentElement) ro.observe(el.parentElement);
    }
    window.addEventListener('resize', syncScrollMeta);
    return () => {
      window.cancelAnimationFrame(raf);
      ro?.disconnect();
      window.removeEventListener('resize', syncScrollMeta);
    };
  }, [items.length, syncScrollMeta]);

  // Smooth horizontal mouse-wheel scrolling without hijacking vertical scroll at track ends
  useEffect(() => {
    const el = trackRef.current;
    if (!el) return;
    const onWheel = (e: WheelEvent) => {
      if (el.scrollWidth <= el.clientWidth + 2) return;
      if (Math.abs(e.deltaY) <= Math.abs(e.deltaX)) return;
      const atStart = el.scrollLeft <= 0 && e.deltaY < 0;
      const atEnd = el.scrollLeft >= el.scrollWidth - el.clientWidth - 1 && e.deltaY > 0;
      if (!atStart && !atEnd) {
        el.scrollLeft += e.deltaY;
        e.preventDefault();
      }
    };
    el.addEventListener('wheel', onWheel, { passive: false });
    return () => el.removeEventListener('wheel', onWheel);
  }, []);

  // Center the active item inside the horizontal track ONLY (never scrolls page vertically)
  useEffect(() => {
    const track = trackRef.current;
    if (!track || activeId === null) return;
    const activeBtn = track.querySelector<HTMLElement>('[aria-selected="true"]');
    if (!activeBtn) return;
    const maxScroll = Math.max(0, track.scrollWidth - track.clientWidth);
    if (maxScroll <= 2) {
      hasMountedRef.current = true;
      return;
    }
    const targetLeft = activeBtn.offsetLeft - (track.clientWidth - activeBtn.offsetWidth) / 2;
    const clamped = Math.max(0, Math.min(maxScroll, targetLeft));
    const smooth = hasMountedRef.current;
    hasMountedRef.current = true;
    if (typeof track.scrollTo === 'function') {
      track.scrollTo({ left: clamped, behavior: smooth ? 'smooth' : 'auto' });
    } else {
      track.scrollLeft = clamped;
    }
    const timer = window.setTimeout(syncScrollMeta, 180);
    return () => window.clearTimeout(timer);
  }, [activeId, items.length, syncScrollMeta]);

  const showSearch = items.length > searchMinItems;

  // Auto-focus search input only on pointer-fine desktop so mobile virtual keyboard does not jump up
  useEffect(() => {
    if (!open || !showSearch) return;
    const isDesktopPointer =
      typeof window !== 'undefined' &&
      typeof window.matchMedia === 'function' &&
      window.matchMedia('(hover: hover) and (pointer: fine)').matches;
    if (!isDesktopPointer) return;
    const raf = window.requestAnimationFrame(() => searchInputRef.current?.focus());
    return () => window.cancelAnimationFrame(raf);
  }, [open, showSearch]);

  const showPicker = shouldShowSubTabPicker(pickerMode, items.length, isOverflowing, autoThreshold);
  const filteredItems = useMemo(() => filterSubTabItems(items, query), [items, query]);
  const activeIdx = useMemo(
    () => (activeId === null ? -1 : items.findIndex((it) => it.id === activeId)),
    [items, activeId],
  );

  const pickItem = (id: T) => {
    onSelect(id);
    setOpen(false);
    setQuery('');
  };

  const triggerTitle = isEn ? `Show all ${items.length} items` : `展开全部 ${items.length} 项快速选择`;
  const triggerText = isEn ? 'All' : '全部';
  const placeholderText =
    searchPlaceholder ?? (isEn ? 'Filter items by name or keyword...' : '输入关键词快速定位...');

  return (
    <div
      className={`subtab-rail subtab-rail--${variant}${className ? ` ${className}` : ''}`}
      style={style}
      data-subtab-rail=""
      data-subtab-variant={variant}
    >
      <div
        ref={trackRef}
        className={`subtab-rail-track${variant === 'seg' ? ' subtab-rail-track--seg' : ''}`}
        role="tablist"
        aria-label={ariaLabel}
        data-fade-left={fadeLeft ? '1' : '0'}
        data-fade-right={fadeRight ? '1' : '0'}
        onScroll={syncScrollMeta}
      >
        {items.map((item) => {
          const isActive = activeId !== null && item.id === activeId;
          const btnClass =
            variant === 'seg'
              ? `seg-btn${isActive ? ' active' : ''}`
              : `chip${isActive ? ' active' : ''}`;
          return (
            <button
              key={item.id}
              type="button"
              role="tab"
              aria-selected={isActive}
              data-subtab-item={item.id}
              className={btnClass}
              style={
                !isActive && item.tone === 'err'
                  ? { borderColor: 'var(--err)', color: 'var(--err)' }
                  : !isActive && item.tone === 'warn'
                    ? { borderColor: 'var(--warn)', color: 'var(--warn)' }
                    : undefined
              }
              onClick={() => onSelect(item.id)}
            >
              {item.icon}
              <span>{item.label}</span>
              {item.badge !== undefined && item.badge !== null && item.badge !== '' && (
                <span className="subtab-badge mono">({item.badge})</span>
              )}
            </button>
          );
        })}
      </div>

      {showPicker && (
        <button
          ref={refs.setReference}
          type="button"
          className={`subtab-trigger${open ? ' open' : ''}`}
          aria-expanded={open}
          aria-haspopup="dialog"
          aria-label={triggerTitle}
          title={triggerTitle}
          data-subtab-trigger=""
          {...getReferenceProps()}
        >
          <span>{triggerText}</span>
          <span className="subtab-trigger-count mono">({items.length})</span>
          <ChevronDown
            size={13}
            className="subtab-trigger-caret"
            style={{ transform: open ? 'rotate(180deg)' : 'rotate(0deg)' }}
          />
        </button>
      )}

      {open && (
        <FloatingPortal>
          <div
            ref={refs.setFloating}
            style={floatingStyles}
            className="subtab-popover"
            data-subtab-popover=""
            aria-label={ariaLabel}
            {...getFloatingProps()}
          >
            <div className="subtab-popover-head">
              {showSearch ? (
                <div className="subtab-search-wrap">
                  <Search size={13} className="subtab-search-ico" />
                  <input
                    ref={searchInputRef}
                    type="text"
                    className="subtab-search-input"
                    value={query}
                    onChange={(e) => setQuery(e.target.value)}
                    onKeyDown={(e) => {
                      if (e.key === 'Enter' && filteredItems.length > 0) {
                        e.preventDefault();
                        pickItem(filteredItems[0].id);
                      }
                    }}
                    placeholder={placeholderText}
                    data-subtab-search=""
                  />
                  {query && (
                    <button
                      type="button"
                      className="subtab-search-clear"
                      aria-label={isEn ? 'Clear search' : '清空搜索'}
                      onClick={() => {
                        setQuery('');
                        searchInputRef.current?.focus();
                      }}
                    >
                      <X size={12} />
                    </button>
                  )}
                </div>
              ) : (
                <span className="subtab-popover-title">{ariaLabel}</span>
              )}
              <span className="subtab-popover-counter mono">
                {query.trim()
                  ? `${filteredItems.length}/${items.length}`
                  : activeIdx >= 0
                    ? `${activeIdx + 1}/${items.length}`
                    : `${items.length}`}
              </span>
            </div>

            <div className="subtab-popover-grid" data-subtab-grid="">
              {filteredItems.length === 0 ? (
                <div className="subtab-popover-empty">
                  {isEn ? 'No matching items found' : '未找到匹配的子项'}
                </div>
              ) : (
                filteredItems.map((item) => {
                  const isActive = activeId !== null && item.id === activeId;
                  return (
                    <button
                      key={item.id}
                      type="button"
                      className={`subtab-card${isActive ? ' active' : ''}`}
                      data-subtab-option={item.id}
                      onClick={() => pickItem(item.id)}
                    >
                      <div className="subtab-card-top">
                        <span className="subtab-card-label">
                          {item.icon}
                          <span>{item.label}</span>
                        </span>
                        {isActive ? (
                          <Check size={13} className="subtab-card-check" />
                        ) : item.badge !== undefined && item.badge !== null && item.badge !== '' ? (
                          <span className="subtab-card-badge mono">{item.badge}</span>
                        ) : null}
                      </div>
                      {item.description && (
                        <span className="subtab-card-desc">{item.description}</span>
                      )}
                    </button>
                  );
                })
              )}
            </div>
          </div>
        </FloatingPortal>
      )}
    </div>
  );
}

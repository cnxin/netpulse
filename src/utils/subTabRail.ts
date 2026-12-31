export type SubTabPickerMode = 'auto' | 'always' | 'overflow';

export interface SubTabFilterableItem {
  id: string;
  label: string;
  description?: string;
  keywords?: ReadonlyArray<string>;
}

/**
 * Decide whether the pinned right-side dropdown trigger button should appear.
 * - 'always': always render the trigger (e.g. Codec 11 items, Vendor CLI 13 items)
 * - 'overflow': only render when the horizontal rail actually overflows
 * - 'auto' (default): render whenever items.length >= autoThreshold OR the rail overflows
 */
export function shouldShowSubTabPicker(
  mode: SubTabPickerMode,
  itemCount: number,
  isOverflowing: boolean,
  autoThreshold = 6,
): boolean {
  if (itemCount <= 1) return false;
  if (mode === 'always') return true;
  if (mode === 'overflow') return isOverflowing;
  return isOverflowing || itemCount >= autoThreshold;
}

/**
 * Case-insensitive multi-field search across label, description, keywords, and id.
 * Supports space-separated multi-token queries (AND semantics).
 */
export function filterSubTabItems<T extends SubTabFilterableItem>(
  items: ReadonlyArray<T>,
  rawQuery: string,
): T[] {
  const trimmed = rawQuery.trim().toLowerCase();
  if (!trimmed) return [...items];
  const tokens = trimmed.split(/\s+/).filter(Boolean);
  return items.filter((item) => {
    const haystack = [
      item.label,
      item.description ?? '',
      item.id,
      ...(item.keywords ?? []),
    ]
      .join(' ')
      .toLowerCase();
    return tokens.every((tok) => haystack.includes(tok));
  });
}

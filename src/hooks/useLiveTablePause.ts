import { useCallback, useEffect, useState } from 'react';

export type TablePauseReason = 'ctrl' | 'hover' | 'manual' | null;

/**
 * Freezes live-refreshing tables while the user holds `Ctrl` or hovers the table
 * (inspired by high-frequency NOC monitors) so rows never jump right before a click.
 */
export function useLiveTablePause() {
  const [ctrlHeld, setCtrlHeld] = useState(false);
  const [hovered, setHovered] = useState(false);
  const [manualPaused, setManualPaused] = useState(false);

  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Control') setCtrlHeld(true);
    };
    const onKeyUp = (e: KeyboardEvent) => {
      if (e.key === 'Control') setCtrlHeld(false);
    };
    const onBlur = () => setCtrlHeld(false);
    window.addEventListener('keydown', onKeyDown);
    window.addEventListener('keyup', onKeyUp);
    window.addEventListener('blur', onBlur);
    return () => {
      window.removeEventListener('keydown', onKeyDown);
      window.removeEventListener('keyup', onKeyUp);
      window.removeEventListener('blur', onBlur);
    };
  }, []);

  const reason: TablePauseReason = manualPaused
    ? 'manual'
    : ctrlHeld
      ? 'ctrl'
      : hovered
        ? 'hover'
        : null;

  const toggleManualPause = useCallback(() => setManualPaused((v) => !v), []);

  const freezeProps = {
    onMouseEnter: () => setHovered(true),
    onMouseLeave: () => setHovered(false),
  };

  return {
    paused: reason !== null,
    reason,
    manualPaused,
    toggleManualPause,
    freezeProps,
  };
}

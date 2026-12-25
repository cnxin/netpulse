import React from 'react';
import { tokenizeNetworkConfigLine, type ConfigTokenKind } from '../utils/logWorkbench';

const TOKEN_COLORS: Record<ConfigTokenKind, string | undefined> = {
  comment: 'var(--muted)',
  section: 'var(--accent)',
  danger: 'var(--err)',
  keyword: 'var(--violet, #7c3aed)',
  iface: 'var(--ok)',
  ip: 'var(--warn)',
  number: 'var(--chart-1, var(--accent))',
  plain: undefined,
};

export const HighlightedConfigLine: React.FC<{ text: string; enabled?: boolean }> = React.memo(
  ({ text, enabled = true }) => {
    if (!enabled) return <>{text}</>;
    const tokens = tokenizeNetworkConfigLine(text);
    return (
      <>
        {tokens.map((tok, i) => {
          const color = TOKEN_COLORS[tok.kind];
          return color ? (
            <span
              key={i}
              style={{
                color,
                fontWeight: tok.kind === 'section' || tok.kind === 'danger' ? 700 : undefined,
                fontStyle: tok.kind === 'comment' ? 'italic' : undefined,
              }}
            >
              {tok.text}
            </span>
          ) : (
            <React.Fragment key={i}>{tok.text}</React.Fragment>
          );
        })}
      </>
    );
  },
);

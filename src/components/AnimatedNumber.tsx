import React from 'react';
import NumberFlow, { usePrefersReducedMotion, type Format } from '@number-flow/react';

export const AnimatedNumber: React.FC<{
  value: number | null | undefined;
  format?: Format;
  prefix?: string;
  suffix?: string;
  fallback?: string;
  className?: string;
}> = ({ value, format, prefix, suffix, fallback = '—', className }) => {
  const reduced = usePrefersReducedMotion();
  if (value === null || value === undefined || !Number.isFinite(value)) {
    return <span className={className}>{fallback}</span>;
  }
  return (
    <NumberFlow
      value={value}
      format={format}
      prefix={prefix}
      suffix={suffix}
      animated={!reduced}
      className={className}
    />
  );
};

'use client';

import type { CSSProperties } from 'react';
import { useBrand } from '@/lib/brand';
import { cn } from '../ui/cn';

/**
 * The brand name where the wordmark sits. Room Of Jeans: "ROOM OF JEANS" in a slow, seamless moving gold (the deep
 * ramp on light surfaces, the bright ramp on dark ones and over photography; static under reduced motion).
 * Classic: the existing text, unchanged. Typography and box come from the caller's classes (t-wordmark), so it
 * sits exactly where the old wordmark sat.
 */
export function BrandWordmark({ className, style, onPhoto = false }: { className?: string; style?: CSSProperties; onPhoto?: boolean }) {
  const b = useBrand();
  if (!b.isRoj) return <span className={className} style={style}>{b.name}</span>;
  return (
    <span className={cn('sw-gold-text', className)} data-surface={onPhoto ? 'photo' : undefined} style={style}>
      {b.name.toUpperCase()}
    </span>
  );
}

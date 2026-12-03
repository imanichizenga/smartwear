'use client';

import { A_GEOMETRY as G } from '@smartwear/brand';
import { useBrand } from '@/lib/brand';
import { cn } from '@/lib/cn';

/**
 * The brand's logo at `size` px. Room Of Jeans: the static logo (the gold mark on its black tile at ≤ 40 px, where
 * the lettering can't be read; the full sticker above). Classic: the Atelier A (ink follows currentColor).
 */
export function BrandMark({ size = 32, className }: { size?: number; className?: string }) {
  const b = useBrand();
  if (b.isRoj)
    // eslint-disable-next-line @next/next/no-img-element -- static brand file, sized exactly
    return <img src={b.logo(size)} width={size} height={size} alt="" aria-hidden className={cn('shrink-0 select-none', size <= 40 && 'rounded-[22%]', className)} draggable={false} />;
  return (
    <svg width={size} height={size} viewBox="0 0 100 100" className={className} aria-hidden>
      <path d={G.leftLegPath} stroke="currentColor" strokeWidth={7} strokeLinecap="round" fill="none" />
      <path d={G.rightLegPath} stroke="currentColor" strokeWidth={7} strokeLinecap="round" fill="none" />
      <path d={G.crossbarPath} stroke="currentColor" strokeWidth={4} strokeLinecap="round" strokeDasharray="4.2 3.6" fill="none" />
      <path d={G.sparklePath} style={{ fill: 'var(--sw-accent)' }} />
    </svg>
  );
}

/** "ROOM OF JEANS" in moving gold (static under reduced motion), or the classic "SMARTWEAR". Same box either way. */
export function Wordmark({ className }: { className?: string }) {
  const b = useBrand();
  if (b.isRoj) return <span className={`sw-gold-text text-[13px] font-semibold tracking-[0.28em] ${className ?? ''}`}>{b.name.toUpperCase()}</span>;
  return <span className={`text-[13px] font-semibold tracking-[0.28em] ${className ?? ''}`}>SMARTWEAR</span>;
}

/** The large faint A behind the sign-in panel: part of the classic brand only. */
export function AtelierWatermark() {
  if (useBrand().isRoj) return null;
  return (
    <svg aria-hidden className="pointer-events-none absolute -bottom-28 -right-20 size-[560px] text-ink opacity-[0.06]" viewBox="0 0 100 100">
      <path d="M18 86 L50 14 L82 86" stroke="currentColor" strokeWidth="1.6" fill="none" />
      <path d="M28.67 62 L71.33 62" stroke="currentColor" strokeWidth="1" strokeDasharray="3.2 2.4" fill="none" />
    </svg>
  );
}

/** The resolved store name (Room Of Jeans, an admin-typed name, or SmartWear on the classic brand). */
export function BrandName() {
  return <>{useBrand().name}</>;
}

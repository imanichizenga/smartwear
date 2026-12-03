'use client';

import { useId } from 'react';
import { A_GEOMETRY as G, LOADER_NEEDLE_RADIUS, LOADER_SIZES, LOADER_STITCH_STROKE, LOADER_STROKE, type LoaderSize } from '@smartwear/brand';
import { useBrand } from '@/lib/brand';
import { cn } from '@/lib/cn';

export interface LoaderAProps {
  size?: LoaderSize;
  /** Frosted backdrop for use over images. */
  backdrop?: boolean;
  /** Accessible label; omit when the surrounding control already announces "loading". */
  label?: string;
  className?: string;
  /** On gold (accent) surfaces the gold Room Of Jeans loader sits on a small black disc. */
  surface?: 'default' | 'gold';
}

/**
 * The brand loader (same props, same box). Room Of Jeans: the gold mark traces and glows (animated WebP, shared URL
 * so it's decoded once; colour ignored); reduced motion shows the static mark with a gentle pulse. Classic: the A.
 */
export function LoaderA(props: LoaderAProps) {
  const brand = useBrand();
  if (!brand.isRoj) return <AtelierLoader {...props} />;
  const { size = 'md', backdrop = false, label, className, surface = 'default' } = props;
  const px = LOADER_SIZES[size];
  const draw = surface === 'gold' ? Math.round(px * 0.82) : size === 'xs' || size === 'sm' ? Math.round(px * 1.25) : px;
  return (
    <span
      role={label ? 'status' : undefined}
      aria-label={label}
      className={cn('sw-loader sw-loader-roj', backdrop && 'rounded-full bg-scrim p-2 backdrop-blur-md', className)}
      data-surface={surface === 'gold' ? 'gold' : undefined}
      style={{ width: backdrop ? undefined : px, height: backdrop ? undefined : px }}
    >
      <span className="sw-loader-box" style={{ width: px, height: px }}>
        <picture>
          <source media="(prefers-reduced-motion: reduce)" srcSet={brand.markSrc} />
          {/* eslint-disable-next-line @next/next/no-img-element -- animated WebP; next/image would re-encode it */}
          <img src={brand.loaderSrc(draw)} width={draw} height={draw} alt="" aria-hidden decoding="async" draggable={false} style={{ width: draw, height: draw }} />
        </picture>
      </span>
    </span>
  );
}

/**
 * The Atelier A — strokes draw from base to apex with a champagne sheen, the crossbar is sewn as a
 * dashed stitch led by a needle dot, a sparkle twinkles at the apex, then the mark breathes and fades.
 * Pure SVG + CSS keyframes (globals.css). Colour follows `currentColor`, so it adapts to any surface.
 */
function AtelierLoader({ size = 'md', backdrop = false, label, className }: LoaderAProps) {
  const id = useId().replace(/:/g, '');
  const px = LOADER_SIZES[size];
  const sw = LOADER_STROKE[size];
  const svg = (
    <svg width={px} height={px} viewBox="0 0 100 100" aria-hidden="true" focusable="false">
      <defs>
        <mask id={`stitch-${id}`} maskUnits="userSpaceOnUse">
          <rect className="stitch-reveal" x={G.crossbar.x1 - 4} y={G.crossbar.y - 8} width={G.crossbarLength + 8} height={16} fill="#fff" />
        </mask>
      </defs>
      <g className="breathe">
        <g className="fade">
          <path className="leg" d={G.leftLegPath} stroke="currentColor" strokeWidth={sw} strokeLinecap="round" fill="none" />
          <path className="leg" d={G.rightLegPath} stroke="currentColor" strokeWidth={sw} strokeLinecap="round" fill="none" />
          {size !== 'xs' && size !== 'sm' && (
            <>
              <path className="sheen" d={G.leftLegPath} stroke="var(--sw-accent)" strokeWidth={sw * 0.55} strokeLinecap="round" fill="none" />
              <path className="sheen" d={G.rightLegPath} stroke="var(--sw-accent)" strokeWidth={sw * 0.55} strokeLinecap="round" fill="none" />
            </>
          )}
          <path d={G.crossbarPath} mask={`url(#stitch-${id})`} stroke="currentColor" strokeWidth={LOADER_STITCH_STROKE[size]} strokeLinecap="round" strokeDasharray={G.stitchDash.join(' ')} fill="none" />
          <circle className="needle" cx={G.crossbar.x1} cy={G.crossbar.y} r={LOADER_NEEDLE_RADIUS[size]} fill="var(--sw-accent)" />
        </g>
        <path className="sparkle" d={G.sparklePath} fill="var(--sw-accent)" />
      </g>
    </svg>
  );
  return (
    <span
      role={label ? 'status' : undefined}
      aria-label={label}
      className={cn('sw-loader', backdrop && 'rounded-full bg-scrim p-2 backdrop-blur-md', className)}
      style={{ width: backdrop ? undefined : px, height: backdrop ? undefined : px }}
    >
      {svg}
    </span>
  );
}

/** Full-area wait (route `loading.tsx`, panels): the `lg` mark centred with an optional serif line. */
export function LoaderBlock({ message, size = 'lg', className }: { message?: string; size?: LoaderSize; className?: string }) {
  return (
    <div className={cn('flex min-h-[40vh] flex-col items-center justify-center gap-4', className)}>
      <LoaderA size={size} label={message ?? 'Loading'} />
      {message && <p className="font-display text-lg text-muted">{message}</p>}
    </div>
  );
}

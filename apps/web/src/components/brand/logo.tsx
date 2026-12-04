'use client';

import { rojWeb } from '@smartwear/brand';
import { useBrand } from '@/lib/brand';
import { cn } from '../ui/cn';

/**
 * The animated Room Of Jeans sticker (the intro's animation, looping) beside the wordmark: phone Home header and the
 * desktop top bar, as in the app. 64 / 96 / 128 px files by screen density; the still sticker under reduced motion.
 * Nothing for the classic brand, which has no logo image.
 */
export function BrandLogo({ size = 32, className }: { size?: number; className?: string }) {
  const b = useBrand();
  if (!b.isRoj) return null;
  return (
    <picture className={cn('block shrink-0', className)} style={{ width: size, height: size }}>
      <source media="(prefers-reduced-motion: reduce)" srcSet={`${rojWeb.logo(64)} 2x, ${rojWeb.logo(128)} 4x`} />
      <img
        src={rojWeb.sticker(64)}
        srcSet={`${rojWeb.sticker(64)} 2x, ${rojWeb.sticker(96)} 3x, ${rojWeb.sticker(128)} 4x`}
        width={size}
        height={size}
        alt=""
        aria-hidden
        draggable={false}
        decoding="async"
        style={{ width: size, height: size }}
      />
    </picture>
  );
}

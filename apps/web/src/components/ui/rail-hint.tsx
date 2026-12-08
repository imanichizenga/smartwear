'use client';

import { useEffect, useRef, useState, type ReactNode } from 'react';
import { cn } from './cn';
import { Ic, Icon } from './icons';

/**
 * Makes a horizontal rail (its single child, a `.sw-rail` scroller) say "there is more this way", on phones too:
 * the edge with more content fades out and a round chevron sits over it (the app's RailScrollHint). The next
 * chevron gives a short nudge the first time the rail has more to show (not under reduced motion). Tapping a
 * chevron scrolls by ~80 % of the rail.
 *
 * `arrowTop`: CSS `top` of the chevrons' centre (defaults to the middle), e.g. the centre of the card photos.
 */
export function RailHint({ children, arrowTop = '50%', className }: { children: ReactNode; arrowTop?: string; className?: string }) {
  const ref = useRef<HTMLDivElement>(null);
  const [edge, setEdge] = useState({ before: false, after: false });
  const [nudge, setNudge] = useState(false);
  const nudged = useRef(false);
  useEffect(() => {
    const el = ref.current?.firstElementChild as HTMLElement | null;
    if (!el) return;
    const update = () => {
      const before = el.scrollLeft > 8;
      const after = el.scrollLeft + el.clientWidth < el.scrollWidth - 8;
      setEdge((e) => (e.before === before && e.after === after ? e : { before, after }));
      if (after && !before && !nudged.current) {
        nudged.current = true;
        setNudge(true);
      }
    };
    update();
    el.addEventListener('scroll', update, { passive: true });
    const ro = new ResizeObserver(update);
    ro.observe(el);
    return () => {
      el.removeEventListener('scroll', update);
      ro.disconnect();
    };
  }, []);
  const go = (dir: 1 | -1) => {
    const el = ref.current?.firstElementChild as HTMLElement | null;
    el?.scrollBy({ left: dir * el.clientWidth * 0.8, behavior: 'smooth' });
  };
  return (
    <div ref={ref} className={cn('sw-rail-hint group/rail relative', className)} data-before={edge.before || undefined} data-after={edge.after || undefined}>
      {children}
      {(['prev', 'next'] as const).map((k) => {
        const shown = k === 'prev' ? edge.before : edge.after;
        return (
          <button
            key={k}
            type="button"
            tabIndex={-1}
            aria-label={k === 'prev' ? 'Previous' : 'More'}
            onClick={() => go(k === 'prev' ? -1 : 1)}
            className={cn(
              'sw-rail-arrow absolute z-20 flex size-9 -translate-y-1/2 items-center justify-center rounded-full border border-hairline bg-[color-mix(in_srgb,var(--sw-surface)_94%,transparent)] text-ink shadow-[0_6px_18px_rgba(0,0,0,.16)] transition-opacity duration-200 md:size-11',
              k === 'prev' ? 'left-2 md:-left-5' : 'right-2 md:-right-5',
              shown ? 'opacity-100' : 'pointer-events-none opacity-0',
            )}
            data-nudge={k === 'next' && nudge ? 'true' : undefined}
            style={{ top: arrowTop }}
          >
            <Icon icon={k === 'prev' ? Ic.chevronLeft : Ic.chevronRight} size={20} />
          </button>
        );
      })}
    </div>
  );
}

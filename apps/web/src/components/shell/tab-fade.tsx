'use client';

import { usePathname } from 'next/navigation';
import { useEffect, useLayoutEffect, useRef, type ReactNode } from 'react';

/** Last scroll position of each tab, so a tab-bar tap returns where the shopper left off (the app's indexed stack). */
const scrollOf = new Map<string, number>();
let restoreNext: string | null = null;

export const tabKey = (pathname: string) => (pathname === '/' ? '/' : `/${pathname.split('/')[1]}`);

/** Called by the tab bar on tap: the next arrival on `href` restores its scroll instead of starting at the top. */
export function restoreTabScroll(href: string) {
  restoreNext = href;
}

/**
 * Tab switches fade the new tab in (CSS only, every browser). Deliberately not a View Transition: WebKit crashes
 * when those are interrupted by quick tab taps, and the old tab stays tappable until the new one is on screen.
 * Opacity only, never a transform or filter: those would make this wrapper the containing block of fixed layers
 * (Discover's full-screen feed, the bag's checkout bar). Fill mode `backwards` leaves nothing behind afterwards.
 */
export function TabFade({ children }: { children: ReactNode }) {
  const tab = tabKey(usePathname());
  const current = useRef(tab);

  useEffect(() => {
    const onScroll = () => scrollOf.set(current.current, window.scrollY);
    window.addEventListener('scroll', onScroll, { passive: true });
    return () => window.removeEventListener('scroll', onScroll);
  }, []);

  // Before paint, so the tab never flashes at the wrong position. Tab-bar links pass scroll={false}, so Next does
  // not scroll; anything else that lands on a tab (a "Continue shopping" button, Back) keeps Next's behaviour.
  useLayoutEffect(() => {
    if (current.current === tab) return;
    current.current = tab;
    if (restoreNext !== tab) return;
    restoreNext = null;
    window.scrollTo({ top: scrollOf.get(tab) ?? 0, behavior: 'instant' });
  }, [tab]);

  return (
    <div key={tab} className="sw-tab-fade">
      {children}
    </div>
  );
}

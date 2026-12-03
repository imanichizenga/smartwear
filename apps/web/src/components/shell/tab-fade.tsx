'use client';

import { usePathname } from 'next/navigation';
import type { ReactNode } from 'react';

/**
 * Tab switches fade the new tab in (CSS only, every browser). Deliberately not a View Transition: WebKit crashes
 * when those are interrupted by quick tab taps, and the old tab stays tappable until the new one is on screen.
 * Opacity only, never a transform or filter: those would make this wrapper the containing block of fixed layers
 * (Discover's full-screen feed, the bag's checkout bar). Fill mode `backwards` leaves nothing behind afterwards.
 */
export function TabFade({ children }: { children: ReactNode }) {
  const pathname = usePathname();
  const tab = pathname === '/' ? '/' : `/${pathname.split('/')[1]}`;
  return (
    <div key={tab} className="sw-tab-fade">
      {children}
    </div>
  );
}

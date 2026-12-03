'use client';

import { useEffect, useSyncExternalStore } from 'react';

/**
 * Thin gold bar at the top while any navigation is pending (ported from the admin's lib/nav-progress.tsx; CSS
 * keyframes instead of motion). Every NavLink / PLink / useNavigate reports into one counter.
 */
let count = 0;
const subs = new Set<() => void>();
const emit = () => subs.forEach((f) => f());
export const navProgress = {
  start: () => {
    count += 1;
    emit();
  },
  done: () => {
    count = Math.max(0, count - 1);
    emit();
  },
};

export function useReportPending(pending: boolean) {
  useEffect(() => {
    if (!pending) return;
    navProgress.start();
    return navProgress.done;
  }, [pending]);
}

export function RouteProgress() {
  const active = useSyncExternalStore(
    (f) => {
      subs.add(f);
      return () => subs.delete(f);
    },
    () => count > 0,
    () => false,
  );
  return <div aria-hidden className="sw-progress" data-state={active ? 'on' : 'off'} />;
}

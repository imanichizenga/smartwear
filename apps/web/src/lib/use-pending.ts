'use client';

import { useCallback, useEffect, useMemo, useRef, useState, useTransition } from 'react';
import { useRouter } from 'next/navigation';
import { useReportPending } from '@/components/ui/nav-progress';

const MIN_PENDING_MS = 300;

/**
 * True while `active`, and for at least `min` ms after it first turned on — a fast navigation never flickers the
 * loader (same as the admin's lib/use-pending.ts). State only changes in timer callbacks.
 */
export function useMinimumPending(active: boolean, min = MIN_PENDING_MS): boolean {
  const [lingering, setLingering] = useState(false);
  const since = useRef(0);
  useEffect(() => {
    if (active) {
      since.current = performance.now();
      const t = setTimeout(() => setLingering(true), 0);
      return () => clearTimeout(t);
    }
    const t = setTimeout(() => setLingering(false), Math.max(0, min - (performance.now() - since.current)));
    return () => clearTimeout(t);
  }, [active, min]);
  return active || lingering;
}

export interface NavigateOptions {
  replace?: boolean;
  scroll?: boolean;
}

/**
 * Programmatic navigation after a tap: `[navigate, pending]`. The push runs inside a transition, so `pending`
 * stays true until the destination has actually rendered (not just until the click handler returns). Drive a
 * button's `pending` with it; the top bar follows too.
 */
export function useNavigate() {
  const router = useRouter();
  const [isPending, startTransition] = useTransition();
  const pending = useMinimumPending(isPending);
  useReportPending(isPending);
  const navigate = useCallback(
    (href: string, opts: NavigateOptions = {}) => {
      startTransition(() => {
        if (opts.replace) router.replace(href, { scroll: opts.scroll });
        else router.push(href, { scroll: opts.scroll });
      });
    },
    [router],
  );
  return [navigate, pending] as const;
}

type Router = ReturnType<typeof useRouter>;
export type TransitionRouter = Omit<Router, 'push' | 'replace'> & {
  push: (href: string, opts?: { scroll?: boolean }) => Promise<void>;
  replace: (href: string, opts?: { scroll?: boolean }) => Promise<void>;
};

/**
 * Drop-in for next/navigation's useRouter whose push/replace return a promise that settles once the destination
 * has rendered (the navigation transition finished). Return it from a SwButton/SwIconButton `onPress` and the
 * control keeps its loader until the next page is actually on screen, then its icon comes back.
 */
export function useTransitionRouter(): TransitionRouter {
  const router = useRouter();
  const [isPending, startTransition] = useTransition();
  useReportPending(isPending);
  const waiters = useRef<(() => void)[]>([]);
  const started = useRef(false);
  const flush = useCallback(() => {
    const w = waiters.current;
    waiters.current = [];
    started.current = false;
    w.forEach((f) => f());
  }, []);
  useEffect(() => {
    if (isPending) started.current = true;
    else if (started.current) flush();
  }, [isPending, flush]);
  useEffect(() => flush, [flush]); // unmounted by the navigation itself: settle
  return useMemo(() => {
    const go = (kind: 'push' | 'replace', href: string, opts?: { scroll?: boolean }) =>
      new Promise<void>((resolve) => {
        waiters.current.push(resolve);
        // A navigation that never goes pending (same URL, already cached) settles right away.
        setTimeout(() => !started.current && flush(), 120);
        setTimeout(resolve, 15_000);
        startTransition(() => router[kind](href, opts));
      });
    return { ...router, push: (h: string, o?: { scroll?: boolean }) => go('push', h, o), replace: (h: string, o?: { scroll?: boolean }) => go('replace', h, o) };
  }, [router, flush]);
}

'use client';

import { useCallback, useEffect, useMemo, useRef, useState, useTransition } from 'react';
import { useRouter } from 'next/navigation';
import { useReportPending } from './nav-progress';

const MIN_PENDING_MS = 300;

/**
 * Runs an async action with a pending flag that stays on for at least 300ms (no flicker) and
 * ignores re-entry while pending (no double submits).
 */
export function usePendingAction<A extends unknown[], R>(fn: (...args: A) => Promise<R>) {
  const [pending, setPending] = useState(false);
  const busy = useRef(false);
  const run = useCallback(
    async (...args: A): Promise<R | undefined> => {
      if (busy.current) return undefined;
      busy.current = true;
      setPending(true);
      const started = performance.now();
      try {
        return await fn(...args);
      } finally {
        const left = MIN_PENDING_MS - (performance.now() - started);
        if (left > 0) await new Promise((r) => setTimeout(r, left));
        busy.current = false;
        setPending(false);
      }
    },
    [fn],
  );
  return [run, pending] as const;
}

/**
 * True while `active`, and for at least `min` ms after it first turned on — so a fast navigation
 * never flickers the loader. State only changes in timer callbacks (no synchronous setState in effects).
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

type Router = ReturnType<typeof useRouter>;
export type TransitionRouter = Omit<Router, 'push' | 'replace'> & {
  push: (href: string, opts?: { scroll?: boolean }) => Promise<void>;
  replace: (href: string, opts?: { scroll?: boolean }) => Promise<void>;
};

/**
 * Drop-in for next/navigation's useRouter whose push/replace settle once the destination has rendered (the
 * navigation transition finished) and report to the top RouteProgress bar. `await router.push(…)` inside an
 * ActionButton's onAction keeps its loader until the next page is on screen.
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
  useEffect(() => flush, [flush]);
  return useMemo(() => {
    const go = (kind: 'push' | 'replace', href: string, opts?: { scroll?: boolean }) =>
      new Promise<void>((resolve) => {
        waiters.current.push(resolve);
        setTimeout(() => !started.current && flush(), 120);
        setTimeout(resolve, 15_000);
        startTransition(() => router[kind](href, opts));
      });
    return { ...router, push: (h: string, o?: { scroll?: boolean }) => go('push', h, o), replace: (h: string, o?: { scroll?: boolean }) => go('replace', h, o) };
  }, [router, flush]);
}

/** `[navigate, pending]` for a button that navigates: pending stays on until the destination has rendered. */
export function useNavigate() {
  const router = useTransitionRouter();
  const [pending, setPending] = useState(false);
  const shown = useMinimumPending(pending);
  const navigate = useCallback(
    async (href: string, opts: { replace?: boolean; scroll?: boolean } = {}) => {
      setPending(true);
      try {
        await (opts.replace ? router.replace(href, opts) : router.push(href, opts));
      } finally {
        setPending(false);
      }
    },
    [router],
  );
  return [navigate, shown] as const;
}

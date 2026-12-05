'use client';

import { useEffect } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { api } from './api';
import { int, type Json } from './json';
import { realtime } from './realtime';
import { useSession } from './session';

const KEY = ['notifications', 'unread'];

/**
 * Unread notifications, for the Profile dot (tab bar, desktop Profile link) and the Notifications row badge — the
 * Home bell is gone. Fetched on load and on focus (`GET /notifications/unread-count`), kept current by the realtime
 * socket. 0 while signed out.
 */
export function useUnread(): number {
  const { signedIn, ready } = useSession();
  const qc = useQueryClient();
  const q = useQuery({
    queryKey: KEY,
    queryFn: async () => int(await api.get<Json>('/notifications/unread-count'), 'unread'),
    enabled: ready && signedIn,
    staleTime: 30_000,
    refetchOnWindowFocus: true,
  });
  useEffect(() => {
    if (!signedIn) return;
    return realtime.onEvent((e) => {
      if (e.type !== 'notifications.unread' && e.type !== 'notification') return;
      if (typeof e.unread === 'number') qc.setQueryData(KEY, e.unread);
      else if (e.type === 'notification') qc.setQueryData(KEY, (n: number | undefined) => (n ?? 0) + 1);
    });
  }, [signedIn, qc]);
  return signedIn ? (q.data ?? 0) : 0;
}

/** The inbox knows the exact number after it loads or marks something read. */
export function setUnread(qc: ReturnType<typeof useQueryClient>, n: number) {
  qc.setQueryData(KEY, Math.max(0, n));
}


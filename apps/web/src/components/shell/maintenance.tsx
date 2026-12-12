'use client';

import { useEffect, useState } from 'react';
import { usePathname, useRouter } from 'next/navigation';
import { useQueryClient } from '@tanstack/react-query';
import { SwButton } from '@/components/ui/button';
import { Ic } from '@/components/ui/icons';
import { EmptyState } from '@/components/ui/kit';
import { api, apiHooks } from '@/lib/api';
import { useConfig, useT } from '@/lib/hooks';
import { flag, obj, str, type Json } from '@/lib/json';
import { usePrefs, useSession } from '@/lib/session';

/** Tracking, chat, support and the legal pages stay reachable: the server keeps them working during maintenance. */
const ALLOW = ['/orders', '/track', '/chat', '/support', '/legal', '/privacy', '/terms'];

/**
 * M10 §6 — a calm "We'll be right back" page while Admin → Feature flags → Maintenance mode is on. It appears from
 * the public config, or at once when a request comes back 503 `maintenance`; it checks again every minute.
 */
export function MaintenanceGate() {
  const t = useT();
  const { locale } = usePrefs();
  const { signedIn } = useSession();
  const pathname = usePathname();
  const router = useRouter();
  const qc = useQueryClient();
  const cfg = useConfig().data;
  const [forced, setForced] = useState<string | null>(null);
  const features = obj(cfg, 'features');
  const on = flag(features, 'maintenanceMode') || forced != null;

  const retry = async (clear = true) => {
    try {
      const c = await api.get<Json>('/config/public', undefined, { timeoutMs: 10_000 });
      qc.setQueryData(['config'], c);
      if (clear) setForced(null);
    } catch {
      /* still unreachable: stay calm, try again in a minute */
    }
  };

  useEffect(() => {
    apiHooks.onMaintenance = (m) => {
      setForced(m);
      void retry(false);
    };
    return () => {
      apiHooks.onMaintenance = undefined;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  useEffect(() => {
    if (!on) return;
    const id = setInterval(() => void retry(), 60_000);
    return () => clearInterval(id);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [on]);

  if (!on || ALLOW.some((p) => pathname.startsWith(p))) return null;
  const sw = locale === 'sw' ? str(features, 'maintenanceMessageSw') : '';
  const message = flag(features, 'maintenanceMode') ? sw || str(features, 'maintenanceMessage') || t('maintenance.body') : forced || t('maintenance.body');
  return (
    <div role="alertdialog" aria-modal="true" aria-label={t('maintenance.title')} data-maintenance className="fixed inset-0 z-[90] flex items-center justify-center overflow-y-auto bg-canvas">
      <div className="max-w-md">
        <EmptyState
          icon={Ic.clock}
          title={t('maintenance.title')}
          body={message}
          action={
            <div className="flex flex-col items-center gap-3">
              <SwButton label={t('maintenance.retry')} icon={Ic.rotateCcw} onPress={() => retry()} />
              {signedIn && <SwButton label={t('maintenance.orders')} icon={Ic.package} variant="ghost" onPress={() => router.push('/orders')} />}
            </div>
          }
        />
      </div>
    </div>
  );
}

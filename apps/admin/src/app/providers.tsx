'use client';

import { useEffect, useState, type ReactNode } from 'react';
import { QueryClient, QueryClientProvider, useQuery } from '@tanstack/react-query';
import type { MonitoringConfig } from '@smartwear/shared';
import { Tooltip } from 'radix-ui';
import { Toaster } from 'sonner';
import { api, ApiError } from '@/lib/api';
import { startErrorTracking } from '@/lib/error-tracking';
import { BrandProvider, type BrandSeed } from '@/lib/brand';

/** Tells the boot splash (components/brand/BootSplash.tsx) that the app is interactive. */
function Hydrated() {
  useEffect(() => {
    (window as unknown as { __swHydrated?: boolean }).__swHydrated = true;
    window.dispatchEvent(new Event('sw:hydrated'));
  }, []);
  return null;
}

/** Starts browser error tracking once the public config says monitoring is on (Admin → Settings → Monitoring). */
function ErrorTracking() {
  const { data } = useQuery({ queryKey: ['config-public'], queryFn: () => api<{ monitoring?: MonitoringConfig }>('/config/public'), staleTime: 300_000 });
  useEffect(() => startErrorTracking(data?.monitoring), [data?.monitoring]);
  return null;
}

export function Providers({ children, brand }: { children: ReactNode; brand: BrandSeed }) {
  const [client] = useState(
    () =>
      new QueryClient({
        defaultOptions: {
          queries: { staleTime: 30_000, refetchOnWindowFocus: false, retry: (n, e) => !(e instanceof ApiError && e.status < 500) && n < 2 },
          mutations: { retry: false },
        },
      }),
  );
  return (
    <QueryClientProvider client={client}>
      <BrandProvider seed={brand}>
        <Tooltip.Provider>{children}</Tooltip.Provider>
        <Hydrated />
        <ErrorTracking />
      </BrandProvider>
      <Toaster
        position="bottom-right"
        toastOptions={{
          classNames: {
            toast: '!rounded-md !border !border-hairline !bg-surface !text-ink !shadow-floating !font-sans',
            description: '!text-muted',
            error: '!text-danger',
            success: '[&_[data-icon]]:!text-success',
          },
        }}
      />
    </QueryClientProvider>
  );
}

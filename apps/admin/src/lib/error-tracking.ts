'use client';

import { clientDsn, scrubEvent, scrubValue, type MonitoringConfig } from '@smartwear/shared';

/**
 * Browser error tracking (M10 §4). The DSN comes from the public config (Admin → Settings → Monitoring), so
 * @sentry/browser is only downloaded when monitoring is on. Personal data is scrubbed before anything is sent.
 */
type SentryModule = typeof import('@sentry/browser');
let sentry: Promise<SentryModule> | null = null;
let started = '';

export function startErrorTracking(cfg: MonitoringConfig | undefined | null): void {
  const dsn = clientDsn(cfg, 'admin');
  if (!dsn || started === dsn || typeof window === 'undefined') return;
  started = dsn;
  sentry = import('@sentry/browser').then((S) => {
    S.init({
      dsn,
      environment: cfg?.environment || 'production',
      release: `smartwear-admin@${process.env.NEXT_PUBLIC_GIT_SHA || 'dev'}`,
      sampleRate: cfg?.errorSampleRate ?? 1,
      sendDefaultPii: false,
      beforeSend: (event) => scrubEvent(event as unknown as Record<string, unknown>) as unknown as typeof event,
      beforeBreadcrumb: (crumb) => scrubValue(crumb) as typeof crumb,
    });
    S.setTag('app', 'admin');
    return S;
  });
}

/** Errors caught by our error boundaries never reach the global handlers, so they are reported here. */
export function reportError(error: unknown): void {
  void sentry?.then((S) => S.captureException(error));
}

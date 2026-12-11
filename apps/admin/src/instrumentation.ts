import type { Instrumentation } from 'next';

/**
 * Server-side errors (rendering, route handlers, server actions) → Sentry, with the DSN from the API's public
 * config (cached for a minute). Dependency-free: see @smartwear/shared/monitoring.
 */
const API = process.env.API_INTERNAL_URL ?? process.env.NEXT_PUBLIC_API_URL ?? 'http://localhost:4000';
let cached: { at: number; cfg: unknown } | null = null;

async function monitoringConfig() {
  if (cached && Date.now() - cached.at < 60_000) return cached.cfg;
  try {
    const r = await fetch(`${API}/v1/config/public`, { signal: AbortSignal.timeout(2000), cache: 'no-store' });
    cached = { at: Date.now(), cfg: r.ok ? ((await r.json()) as { monitoring?: unknown }).monitoring : null };
  } catch {
    cached = { at: Date.now(), cfg: null };
  }
  return cached.cfg;
}

export const onRequestError: Instrumentation.onRequestError = async (err, request, context) => {
  const { clientDsn, reportServerError } = await import('@smartwear/shared');
  const cfg = (await monitoringConfig()) as Parameters<typeof clientDsn>[0];
  const dsn = clientDsn(cfg, 'admin');
  if (!dsn) return;
  await reportServerError(dsn, err, {
    release: `smartwear-admin@${process.env.GIT_SHA || process.env.NEXT_PUBLIC_GIT_SHA || 'dev'}`,
    environment: cfg?.environment,
    sampleRate: cfg?.errorSampleRate,
    tags: { app: 'admin', routeType: context.routeType, routerKind: context.routerKind },
    request: { path: request.path, method: request.method },
  });
};

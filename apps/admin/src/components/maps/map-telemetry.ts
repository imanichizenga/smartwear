import { api } from '@/lib/api';

const sent = new Set<string>();

/** One report per admin session to `/v1/telemetry/map` (shown in Settings → Google Maps → Last map load). */
export function reportAdminMapLoad(status: 'ready' | 'failed', renderer: 'google' | 'leaflet' | 'plan', error?: string) {
  if (typeof window === 'undefined') return;
  const key = `${status}:${renderer}`;
  if (sent.has(key)) return;
  sent.add(key);
  api('/telemetry/map', { method: 'POST', body: { platform: 'admin', status, renderer, error: error?.slice(0, 300) } }).catch(() => undefined);
}

/** OpenStreetMap tiles are a development aid only (tile usage policy): never in production builds. */
export const devTilesAllowed = process.env.NODE_ENV !== 'production' || process.env.NEXT_PUBLIC_DEV_MAP_TILES === '1';

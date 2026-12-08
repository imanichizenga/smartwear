import { api } from '@/lib/api';

export type MapRenderer = 'google' | 'leaflet' | 'plan';

const sent = new Set<string>();

/**
 * Reports one map load per page session to `/v1/telemetry/map` (Admin → Settings → Google Maps shows the last result
 * per platform). Never throws — telemetry must not break a map.
 */
export function reportMapLoad(status: 'ready' | 'failed', renderer: MapRenderer, error?: string) {
  if (typeof window === 'undefined') return;
  const key = `${status}:${renderer}`;
  if (sent.has(key)) return;
  sent.add(key);
  api.post('/telemetry/map', { platform: 'web', status, renderer, error: error?.slice(0, 300), appVersion: process.env.NEXT_PUBLIC_APP_VERSION }).catch(() => undefined);
}

/** OpenStreetMap tiles are a development aid only (tile usage policy): never in production builds. */
export const devTilesAllowed = process.env.NODE_ENV !== 'production' || process.env.NEXT_PUBLIC_DEV_MAP_TILES === '1';

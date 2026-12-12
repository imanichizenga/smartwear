import { api } from './api';
import { queryClient } from './session';
import { obj, type Json } from './json';

/**
 * M10 §6 — privacy-respecting funnel counters: only the event name and "web" leave the browser (no account,
 * cookie or position). Off when Admin → Settings → Launch → Shopping funnel is off. Never throws.
 */
export type FunnelEvent = 'product_view' | 'checkout_opened' | 'categories_menu_opened' | 'tracking_opened';

export function trackFunnel(name: FunnelEvent) {
  if (typeof window === 'undefined') return;
  const launch = obj(queryClient.getQueryData<Json>(['config']), 'launch');
  if (launch && launch.funnelAnalytics === false) return;
  api.post('/analytics/events', { events: [{ name, platform: 'web' }] }, undefined, { noAuth: true }).catch(() => undefined);
}

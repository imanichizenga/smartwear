import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, test, type Route } from '@playwright/test';

/** Maps §4 — traffic on the rider's route in web tracking: slow stretches amber, jams deep red, over the ink route. */
const here = dirname(fileURLToPath(import.meta.url));
const fx = (name: string) => JSON.parse(readFileSync(resolve(here, '../../mobile/test/fixtures', `${name}.json`), 'utf8'));
const shots = resolve(here, '../../../docs/screenshots/web');
const ROUTE = "brih@gfmnFHs@Fs@Ds@Ds@Bs@Du@Ds@Fs@Fs@Hs@Js@Hs@Ju@Hs@Fs@Ds@@s@?s@Es@Gq@Is@Ms@Oq@Oq@Qs@Oq@Os@Mq@Ks@Ks@Kq@Is@Kq@Ks@Mq@Ms@";
const TRAFFIC = [
  { from: 0, to: 9, speed: 'NORMAL' },
  { from: 9, to: 18, speed: 'SLOW' },
  { from: 18, to: 26, speed: 'TRAFFIC_JAM' },
  { from: 26, to: 36, speed: 'NORMAL' },
];

test.use({ viewport: { width: 390, height: 844 } });

for (const theme of ['light', 'dark'] as const) {
  test(`tracking draws traffic on the route (${theme})`, async ({ page }) => {
    const order = fx('track_on_the_way');
    await page.addInitScript(([user, th]) => {
      localStorage.setItem('sw.refresh', 'e2e');
      localStorage.setItem('sw.access', 'e2e');
      localStorage.setItem('sw.user', user);
      localStorage.setItem('sw.theme', th);
      for (const k of ['sw.welcomed', 'sw.categoriesHintSeen', 'sw.categoriesOpened', 'sw.heroPeeked']) localStorage.setItem(k, '1');
    }, [JSON.stringify(fx('me')), theme]);
    await page.emulateMedia({ colorScheme: theme });
    const json = (route: Route, body: unknown) => route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(body) });
    await page.route('**/api/v1/**', async (route) => {
      const path = new URL(route.request().url()).pathname.replace(/^\/api\/v1/, '');
      if (path === `/me/orders/${order.id}`) return json(route, { ...order, delivery: { ...order.delivery, route: ROUTE, routeTraffic: TRAFFIC } });
      if (path === '/me') return json(route, fx('me'));
      if (path === '/cart') return json(route, fx('cart'));
      if (path.startsWith('/me/') || path.startsWith('/notifications')) return json(route, path.endsWith('unread-count') ? { unread: 0 } : { items: [] });
      if (path.startsWith('/auth/')) return json(route, {});
      const headers = { ...route.request().headers() };
      delete headers.authorization;
      return route.continue({ headers });
    });
    await page.goto(`/orders/${order.id}/track?nosplash=1`);
    await expect(page.locator('path[data-traffic="SLOW"]')).toHaveCount(1, { timeout: 30_000 });
    await expect(page.locator('path[data-traffic="TRAFFIC_JAM"]')).toHaveCount(1);
    await page.waitForTimeout(1400); // after the route's draw-on, the traffic fades in
    await page.screenshot({ path: `${shots}/maps4-track-traffic-390-${theme}.png` });
  });
}

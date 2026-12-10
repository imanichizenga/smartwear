import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, test, type Route, type WebSocketRoute } from '@playwright/test';

/**
 * Web tracking is live from the socket: no polling while it is up, and "updating…" appears only when the realtime
 * socket has been down for more than 5 s (with a snapshot then, every 15 s during the outage, and on reconnect).
 * Hermetic: the API and the socket are both mocked, so this needs only the web dev server.
 */
const here = dirname(fileURLToPath(import.meta.url));
const fx = (name: string) => JSON.parse(readFileSync(resolve(here, '../../mobile/test/fixtures', `${name}.json`), 'utf8'));
const order = fx('track_on_the_way');

test('tracking: no polling; "updating…" only after the socket is down for more than 5 s', async ({ page }) => {
  test.setTimeout(120_000);
  await page.clock.install();
  await page.addInitScript((user) => {
    localStorage.setItem('sw.refresh', 'e2e');
    localStorage.setItem('sw.access', 'e2e');
    localStorage.setItem('sw.user', user);
    for (const k of ['sw.welcomed', 'sw.categoriesHintSeen', 'sw.categoriesOpened', 'sw.heroPeeked']) localStorage.setItem(k, '1');
  }, JSON.stringify(fx('me')));

  let snapshots = 0;
  const json = (route: Route, body: unknown) => route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(body) });
  await page.route('**/api/v1/**', (route) => {
    const path = new URL(route.request().url()).pathname.replace(/^\/api\/v1/, '');
    if (path === `/me/orders/${order.id}`) {
      snapshots++;
      return json(route, order);
    }
    if (path === '/config/public') return json(route, fx('config'));
    if (path === '/me') return json(route, fx('me'));
    if (path === '/auth/refresh') return json(route, { accessToken: 'e2e', refreshToken: 'e2e', expiresIn: 900 });
    return json(route, path.endsWith('unread-count') ? { unread: 0 } : { items: [] });
  });

  // The socket: accept, say hello, confirm subscriptions. `drop()` closes it; the client reconnects on its own.
  let ws: WebSocketRoute | null = null;
  let accept = true;
  await page.routeWebSocket(/\/realtime\//, (r) => {
    if (!accept) return void r.close({ code: 1006 });
    ws = r;
    r.onMessage((m) => {
      const e = JSON.parse(String(m));
      if (e.type === 'subscribe') r.send(JSON.stringify({ type: 'subscribed', channel: e.channel }));
      if (e.type === 'ping') r.send(JSON.stringify({ type: 'pong' }));
    });
    r.send(JSON.stringify({ type: 'hello', kind: 'customer' }));
  });

  const updating = page.getByText(/updating/i);
  await page.goto(`/orders/${order.id}/track?nosplash=1`);
  await expect(page.getByText(order.number).first()).toBeVisible({ timeout: 30_000 });
  await expect.poll(() => ws !== null).toBe(true);
  const first = snapshots;

  // A minute live with rider fixes: the rider moves, nothing is polled, no chip.
  for (let i = 0; i < 20; i++) {
    ws!.send(JSON.stringify({ type: 'rider.location', orderId: order.id, lat: -6.77 + i * 0.0002, lng: 39.23, heading: 80, etaSeconds: 300 - i * 3 }));
    await page.clock.runFor(3_000);
  }
  expect(snapshots).toBe(first);
  await expect(updating).toHaveCount(0);

  // A 4 s blip stays silent; the reconnect refreshes the snapshot once (events may have been missed).
  accept = false;
  ws!.close({ code: 1006 });
  ws = null;
  await page.clock.runFor(4_000);
  await expect(updating).toHaveCount(0);
  accept = true;
  await expect.poll(async () => (await page.clock.runFor(1_000), ws !== null), { timeout: 30_000 }).toBe(true);
  await expect.poll(() => snapshots).toBe(first + 1);
  await expect(updating).toHaveCount(0);

  // A real outage: the chip shows only after 5 s, with snapshots during it, and goes away on reconnect.
  accept = false;
  ws!.close({ code: 1006 });
  ws = null;
  await page.clock.runFor(4_000);
  await expect(updating).toHaveCount(0);
  await page.clock.runFor(2_000);
  await expect(updating).toBeVisible();
  const during = snapshots;
  await page.clock.runFor(16_000);
  await expect.poll(() => snapshots).toBeGreaterThan(during);
  accept = true;
  await expect.poll(async () => (await page.clock.runFor(1_000), ws !== null), { timeout: 60_000 }).toBe(true);
  await expect(updating).toHaveCount(0);
  const after = snapshots;
  await page.clock.runFor(40_000);
  expect(snapshots - after).toBeLessThanOrEqual(1); // the reconnect snapshot, then no polling again
});

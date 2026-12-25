import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, test, type Page, type Route } from '@playwright/test';

/**
 * Checkout names the dispatch store and handles legacy delivery restrictions. Signed-in calls and quotes are
 * served from the app's fixtures; everything else reads the live API.
 */
const here = dirname(fileURLToPath(import.meta.url));
const fx = (name: string) => JSON.parse(readFileSync(resolve(here, '../../mobile/test/fixtures', `${name}.json`), 'utf8'));
const shots = resolve(here, '../../../docs/screenshots/web');

test.afterEach(async ({ page }) => page.unrouteAll({ behavior: 'ignoreErrors' }));

type Q = Record<string, unknown> & { options: { id: string; kind: string; available: boolean }[] };

async function stub(page: Page, { outOfRange = false, switching = false } = {}) {
  let resume!: () => void;
  const pending = new Promise<void>((resolve) => { resume = resolve; });
  const quotes: Record<string, unknown>[] = [];
  await page.addInitScript((user) => {
    localStorage.setItem('sw.refresh', 'e2e');
    localStorage.setItem('sw.access', 'e2e');
    localStorage.setItem('sw.user', user);
    for (const k of ['sw.welcomed', 'sw.categoriesHintSeen', 'sw.categoriesOpened', 'sw.heroPeeked']) localStorage.setItem(k, '1');
  }, JSON.stringify(fx('me')));
  const json = (route: Route, body: unknown) => route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(body) });
  await page.route('**/api/v1/**', async (route) => {
    const req = route.request();
    const path = new URL(req.url()).pathname.replace(/^\/api\/v1/, '');
    if (switching && path === '/maps/search') return json(route, { items: [
      { kind: 'place', primary: 'District', secondary: 'Tanzania', types: ['administrative_area_level_2'], location: { lat: -6.7053, lng: 39.1127 } },
      { kind: 'place', primary: 'Sinza Mori Road', secondary: 'Dar es Salaam', placeId: 'mori' },
    ] });
    if (switching && path === '/maps/places/mori') return json(route, {
      name: 'Mori Road', address: 'Mori Road, Dar es Salaam', lat: -6.7769402, lng: 39.228349, entrances: [],
    });
    if (switching && path === '/maps/search/select') return json(route, {});
    if (path === '/cart') return json(route, fx('cart'));
    if (switching && path === '/me/places') return json(route, { saved: [
      { id: '1', label: 'Home', address: 'Mori Road', area: 'Sinza', isDefault: true, location: { lat: -6.7733875, lng: 39.2251187 } },
      { id: '2', label: 'Work', address: '16 Kijichi St', area: 'Makumbusho', location: { lat: -6.7829378, lng: 39.2492308 } },
    ], recent: [] });
    if (path === '/me') return json(route, fx('me'));
    if (path.startsWith('/me/') || path.startsWith('/notifications')) return json(route, path.endsWith('unread-count') ? { unread: 0 } : { items: [], saved: [], recent: [] });
    if (path === '/wishlist') return json(route, { boards: [], productIds: [] });
    if (path.startsWith('/auth/')) return json(route, {});
    if (path === '/checkout/quote') {
      const body = (req.postDataJSON() ?? {}) as Record<string, unknown>;
      quotes.push(body);
      const q = fx('checkout_quote') as Q;
      if (switching) {
        const moved = body.lng === 39.2492308;
        if (moved) await pending;
        q.store = { ...(q.store as object), name: moved ? 'Room of Jeans Makumbusho' : 'Room Of Jeans Sinza' };
      }
      if (body.deliveryOptionId) q.selectedOptionId = body.deliveryOptionId;
      if (outOfRange) {
        q.options = q.options.map((o) => (o.kind === 'pickup' ? o : { ...o, available: false, reason: 'out_of_range' }));
        q.store = null; // as the server: no store covers this point
        const pickup = q.selectedOptionId === 'pickup';
        if (!pickup) q.selectedOptionId = null;
        q.problems = [{ reason: 'out_of_range', blocking: !pickup, nearestStore: { name: 'Room Of Jeans · Mbezi Beach', radiusMeters: 15000, distanceMeters: 21000 }, pickupAvailable: true }];
        q.canPlace = pickup;
      }
      return json(route, q);
    }
    const headers = { ...req.headers() };
    delete headers.authorization;
    if (path === '/config/public') {
      const c = await (await route.fetch({ headers })).json();
      return json(route, { ...c, checkout: { ...c.checkout, locationMode: switching ? 'automatic' : 'manual' } });
    }
    return route.continue({ headers });
  });
  return { quotes, resume };
}

test.use({ viewport: { width: 390, height: 844 } });

for (const theme of ['light', 'dark'] as const) {
  test(`names the store it delivers from (${theme})`, async ({ page }) => {
    await page.emulateMedia({ colorScheme: theme });
    await stub(page);
    await page.goto('/checkout?nosplash=1');
    const card = page.getByTestId('store-card');
    await expect(card).toContainText('Delivering from Room Of Jeans · Mlimani City', { timeout: 30_000 });
    await expect(card).toContainText('2.7 km away · arrives in 35–50 min');
    await page.screenshot({ path: `${shots}/checkout-store-390-${theme}.png` });
  });
}

test('legacy quotes do not ask shoppers to change address', async ({ page }) => {
  await stub(page, { outOfRange: true });
  await page.goto('/checkout?nosplash=1');
  await expect(page.getByText('We couldn’t confirm delivery. Please try again.')).toBeVisible({ timeout: 30_000 });
  await expect(page.getByTestId('store-card')).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Pick up instead' })).toHaveCount(0);
});

test('changing the saved address hides the old branch while the new quote loads', async ({ page }) => {
  const { quotes, resume } = await stub(page, { switching: true });
  await page.goto('/checkout?nosplash=1');
  const card = page.getByTestId('store-card');
  await expect(card).toContainText('Room Of Jeans Sinza', { timeout: 30_000 });
  await page.getByRole('button', { name: /Sinza/ }).first().click();
  await page.getByText('16 Kijichi St', { exact: true }).click();
  await expect.poll(() => quotes.at(-1)?.lng).toBe(39.2492308);
  await expect(card).toHaveCount(0);
  resume();
  await expect(card).toContainText('Room of Jeans Makumbusho');

  await page.getByRole('button', { name: /Makumbusho/ }).first().click();
  await page.getByRole('combobox').fill('sinza mori');
  const before = quotes.length;
  await page.getByText('District', { exact: true }).click();
  await expect(page.getByText(/District covers a large area/)).toBeVisible();
  expect(quotes).toHaveLength(before);
  await page.getByText('Sinza Mori Road', { exact: true }).first().click();
  await expect.poll(() => quotes.at(-1)).toMatchObject({ lat: -6.7769402, lng: 39.228349, preferNearestStore: true });
  await expect(card).toContainText('Room Of Jeans Sinza');
});

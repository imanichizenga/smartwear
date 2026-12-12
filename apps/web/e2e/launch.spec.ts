import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, test, type Page, type Route } from '@playwright/test';

/**
 * M10 §6 — soft launch on the web shop: outside the launch zones checkout offers pickup or "tell me when you
 * deliver here"; maintenance shows a calm page (with the Swahili message in Swahili) while tracking stays open;
 * a 503 `maintenance` from any request brings the page up at once; funnel events carry nothing personal.
 */
const here = dirname(fileURLToPath(import.meta.url));
const fx = (name: string) => JSON.parse(readFileSync(resolve(here, '../../mobile/test/fixtures', `${name}.json`), 'utf8'));
const shots = resolve(here, '../../../docs/screenshots/web');

test.afterEach(async ({ page }) => page.unrouteAll({ behavior: 'ignoreErrors' }));
test.use({ viewport: { width: 390, height: 844 } });

type Opts = { outsideArea?: boolean; maintenance?: boolean; locale?: 'en' | 'sw'; cart503?: boolean };

async function stub(page: Page, o: Opts = {}) {
  const seen = { notify: [] as Record<string, unknown>[], events: [] as { body: Record<string, unknown>; auth?: string }[], maintenance: !!o.maintenance };
  await page.addInitScript(([user, locale]) => {
    localStorage.setItem('sw.refresh', 'e2e');
    localStorage.setItem('sw.access', 'e2e');
    localStorage.setItem('sw.user', user);
    localStorage.setItem('sw.locale', locale);
    localStorage.setItem('sw.localeChosen', '1');
    for (const k of ['sw.welcomed', 'sw.categoriesHintSeen', 'sw.categoriesOpened', 'sw.heroPeeked']) localStorage.setItem(k, '1');
  }, [JSON.stringify(fx('me')), o.locale ?? 'en']);
  const json = (route: Route, body: unknown, status = 200) => route.fulfill({ status, contentType: 'application/json', body: JSON.stringify(body) });
  await page.route('**/api/v1/**', async (route) => {
    const req = route.request();
    const path = new URL(req.url()).pathname.replace(/^\/api\/v1/, '');
    if (path === '/analytics/events') {
      seen.events.push({ body: req.postDataJSON(), auth: req.headers().authorization });
      return json(route, { accepted: 1 });
    }
    if (path === '/launch/notify') {
      seen.notify.push(req.postDataJSON());
      return json(route, { ok: true });
    }
    if (path.startsWith('/cart') && o.cart503) return json(route, { code: 'maintenance', message: 'Shopping is paused for a few minutes' }, 503);
    if (path === '/cart') return json(route, fx('cart'));
    if (path === '/me') return json(route, fx('me'));
    if (path.startsWith('/me/') || path.startsWith('/notifications')) return json(route, path.endsWith('unread-count') ? { unread: 0 } : { items: [], saved: [], recent: [] });
    if (path === '/wishlist') return json(route, { boards: [], productIds: [] });
    if (path.startsWith('/auth/')) return json(route, {});
    if (path === '/checkout/quote') {
      const body = (req.postDataJSON() ?? {}) as Record<string, unknown>;
      const q = fx('checkout_quote');
      q.deliverTo = { lat: -6.7712, lng: 39.2399 };
      const pickup = body.deliveryOptionId === 'pickup';
      if (body.deliveryOptionId) q.selectedOptionId = body.deliveryOptionId;
      if (o.outsideArea) {
        q.problems = [{ reason: 'outside_service_area', blocking: !pickup, pickupAvailable: true }];
        q.canPlace = pickup;
      }
      return json(route, q);
    }
    const headers = { ...req.headers() };
    delete headers.authorization;
    if (path === '/config/public') {
      const c = await (await route.fetch({ headers })).json();
      return json(route, {
        ...c,
        checkout: { ...c.checkout, locationMode: 'manual' },
        features: { ...c.features, maintenanceMode: seen.maintenance, maintenanceMessage: "We're restocking for the new collection. Back at 10:00.", maintenanceMessageSw: 'Tunaongeza bidhaa za mkusanyiko mpya. Tutarudi saa 4:00.' },
      });
    }
    return route.continue({ headers });
  });
  return seen;
}

test('outside the launch zones: pickup, or leave your number', async ({ page }) => {
  const seen = await stub(page, { outsideArea: true });
  await page.goto('/checkout?nosplash=1');
  await expect(page.getByText("We're not in your area yet.", { exact: false })).toBeVisible({ timeout: 30_000 });
  await expect(page.getByRole('button', { name: 'Pick up instead' })).toBeVisible();
  await page.getByRole('button', { name: 'Tell me when you deliver here' }).click();
  await expect(page.locator('[data-notify-done]')).toBeVisible();
  expect(seen.notify[0]).toMatchObject({ lat: -6.7712, lng: 39.2399, locale: 'en' });
  // The checkout_opened count carries no token and nothing about the shopper.
  await expect.poll(() => seen.events.map((e) => e.body.events)).toContainEqual([{ name: 'checkout_opened', platform: 'web' }]);
  expect(seen.events.every((e) => !e.auth)).toBe(true);
  await page.screenshot({ path: `${shots}/m10-6-outside-area-390-light.png` });
});

for (const [locale, theme] of [['en', 'light'], ['sw', 'dark']] as const) {
  test(`maintenance: a calm page with the admin's message (${locale}, ${theme})`, async ({ page }) => {
    await page.emulateMedia({ colorScheme: theme });
    const seen = await stub(page, { maintenance: true, locale });
    await page.goto('/?nosplash=1');
    const gate = page.locator('[data-maintenance]');
    await expect(gate).toBeVisible({ timeout: 30_000 });
    await expect(gate).toContainText(locale === 'sw' ? 'Tutarudi muda si mrefu' : "We'll be right back");
    await expect(gate).toContainText(locale === 'sw' ? 'Tutarudi saa 4:00.' : 'Back at 10:00.');
    await page.waitForTimeout(400);
    await page.screenshot({ path: `${shots}/m10-6-maintenance-390-${locale}-${theme}.png` });
    // Tracking stays reachable.
    await gate.getByRole('button', { name: locale === 'sw' ? 'Fuatilia oda zangu' : 'Track my orders' }).click();
    await expect(page).toHaveURL(/\/orders/);
    await expect(gate).toHaveCount(0);
    // The shop reopens on "Try again" once the admin switches maintenance off.
    seen.maintenance = false;
    await page.goto('/?nosplash=1');
    await expect(page.locator('[data-maintenance]')).toHaveCount(0, { timeout: 30_000 });
  });
}

test('a 503 maintenance answer brings the calm page up at once', async ({ page }) => {
  await stub(page, { cart503: true });
  await page.goto('/bag?nosplash=1');
  const gate = page.locator('[data-maintenance]');
  await expect(gate).toBeVisible({ timeout: 30_000 });
  await expect(gate).toContainText('Shopping is paused for a few minutes');
});

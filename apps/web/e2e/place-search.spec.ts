import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, test, type Page, type Route } from '@playwright/test';

/**
 * Maps §3 — search on web checkout. The delivery-address search reads the live API (simulation maps provider):
 * Google-style predictions with keyboard navigation (arrow keys + Enter), the "Search for “…”" row resolved by Text
 * Search, pasted coordinates used directly, points outside Tanzania refused, and "You're near …" chips on the pin
 * screen. The signed-in calls and the quote are served from the app's fixtures.
 */
const here = dirname(fileURLToPath(import.meta.url));
const fx = (name: string) => JSON.parse(readFileSync(resolve(here, '../../mobile/test/fixtures', `${name}.json`), 'utf8'));
const shots = resolve(here, '../../../docs/screenshots/web');

test.afterEach(async ({ page }) => page.unrouteAll({ behavior: 'ignoreErrors' }));
test.use({ viewport: { width: 390, height: 844 } });

async function stub(page: Page) {
  const quotes: Record<string, unknown>[] = [];
  const searches: URLSearchParams[] = [];
  await page.addInitScript((user) => {
    localStorage.setItem('sw.refresh', 'e2e');
    localStorage.setItem('sw.access', 'e2e');
    localStorage.setItem('sw.user', user);
    for (const k of ['sw.welcomed', 'sw.categoriesHintSeen', 'sw.categoriesOpened', 'sw.heroPeeked']) localStorage.setItem(k, '1');
  }, JSON.stringify(fx('me')));
  const json = (route: Route, body: unknown) => route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(body) });
  await page.route('**/api/v1/**', async (route) => {
    const req = route.request();
    const url = new URL(req.url());
    const path = url.pathname.replace(/^\/api\/v1/, '');
    if (path === '/cart') return json(route, fx('cart'));
    if (path === '/me') return json(route, fx('me'));
    if (path.startsWith('/me/') || path.startsWith('/notifications')) return json(route, path.endsWith('unread-count') ? { unread: 0 } : { items: [], saved: [], recent: [] });
    if (path === '/wishlist') return json(route, { boards: [], productIds: [] });
    if (path.startsWith('/auth/')) return json(route, {});
    if (path === '/checkout/quote') {
      quotes.push((req.postDataJSON() ?? {}) as Record<string, unknown>);
      return json(route, fx('checkout_quote'));
    }
    if (path === '/maps/search') searches.push(url.searchParams);
    const headers = { ...req.headers() };
    delete headers.authorization;
    if (path === '/config/public') {
      const c = await (await route.fetch({ headers })).json();
      return json(route, { ...c, checkout: { ...c.checkout, locationMode: 'map' } });
    }
    return route.continue({ headers });
  });
  return { quotes, searches };
}

async function openSearch(page: Page) {
  await page.goto('/checkout?nosplash=1');
  const open = page.getByRole('button', { name: /Deliver to/ }).or(page.getByRole('button', { name: 'Search instead' })).first();
  await open.click({ timeout: 30_000 });
  const box = page.getByPlaceholder('Search for an area, street or landmark');
  await expect(box).toBeVisible();
  return box;
}

const lastPoint = (quotes: Record<string, unknown>[]) => {
  const q = quotes.at(-1) ?? {};
  return { lat: Number(q.lat), lng: Number(q.lng) };
};

for (const theme of ['light', 'dark'] as const) {
  test(`predictions with keyboard navigation (${theme})`, async ({ page }) => {
    await page.emulateMedia({ colorScheme: theme });
    const { quotes, searches } = await stub(page);
    const box = await openSearch(page);
    await box.pressSequentially('Mliman', { delay: 30 });
    const first = page.getByRole('option').filter({ hasText: 'Mlimani City Mall' });
    await expect(first).toBeVisible();
    await expect(page.getByRole('option').filter({ hasText: 'Search for “Mliman”' })).toBeVisible();
    // Typing fast is one search, not one per key (150 ms debounce).
    expect(searches.length).toBeLessThanOrEqual(2);
    expect(searches.at(-1)?.get('q')).toBe('Mliman');
    await page.screenshot({ path: `${shots}/place-search-390-${theme}.png` });
    await box.press('ArrowDown');
    await expect(first).toHaveAttribute('aria-selected', 'true');
    const before = quotes.length;
    await box.press('Enter');
    await expect(box).toBeHidden();
    await expect.poll(() => quotes.length).toBeGreaterThan(before);
    const p = lastPoint(quotes);
    expect(Math.abs(p.lat + 6.77)).toBeLessThan(0.03);
  });
}

test('the query row runs Text Search for landmark phrases', async ({ page }) => {
  const { quotes } = await stub(page);
  const box = await openSearch(page);
  await box.fill('opposite Mlimani City');
  const textSearch = page.waitForResponse((r) => r.url().includes('/maps/textsearch'));
  await page.getByRole('option').filter({ hasText: 'Search for “opposite Mlimani City”' }).click();
  await textSearch;
  await expect(page.getByText('Results', { exact: true })).toBeVisible();
  const hit = page.getByRole('option').filter({ hasText: 'Mlimani City' }).first();
  await expect(hit).toBeVisible();
  await page.screenshot({ path: `${shots}/place-search-textsearch-390-light.png` });
  await hit.click();
  await expect(box).toBeHidden();
  await expect.poll(() => quotes.length).toBeGreaterThan(0);
});

test('pasted coordinates are used directly; points outside Tanzania are refused', async ({ page }) => {
  const { quotes } = await stub(page);
  const box = await openSearch(page);
  await box.fill('51.5, -0.12');
  const london = page.getByRole('option').filter({ hasText: '51.500000' });
  await expect(london).toContainText("Outside Tanzania — we can't deliver there");
  await expect(london).toHaveAttribute('aria-disabled', 'true');
  await london.click({ force: true }); // aria-disabled: Playwright won't click it unless forced
  await expect(box).toBeVisible();
  await box.fill('-6.7700, 39.2420');
  await page.getByRole('option').filter({ hasText: '-6.770000' }).click();
  await expect(box).toBeHidden();
  await expect.poll(() => lastPoint(quotes)).toEqual({ lat: -6.77, lng: 39.242 });
});

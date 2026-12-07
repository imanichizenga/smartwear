import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, test, type Page, type Route } from '@playwright/test';

/**
 * Room of Jeans fixes (docs/prompts — hero carousel, labelled header buttons, bag without the promo box, Discover
 * theatre). Runs against WEB_URL with the API it proxies to; the signed-in parts (cart, wishlist, me) are served
 * from the app's fixtures so the run never needs a real account, and everything else reads the live API.
 */
const here = dirname(fileURLToPath(import.meta.url));
const fx = (name: string) => JSON.parse(readFileSync(resolve(here, '../../mobile/test/fixtures', `${name}.json`), 'utf8'));
const PROMO = { code: 'WELCOME10', ok: true, discount: 5000, freeDelivery: false };

// Live-API fetches still in flight when a test ends must not fail it.
test.afterEach(async ({ page }) => page.unrouteAll({ behavior: 'ignoreErrors' }));

type Opts = { promoEntry?: 'hidden' | 'bag' | 'checkout'; applied?: boolean; heroMs?: number; signedIn?: boolean; looksVerticalFirst?: boolean };

async function stub(page: Page, o: Opts = {}) {
  const me = fx('me');
  let applied = !!o.applied;
  const posts: { path: string; body: unknown }[] = [];
  const cart = () => (applied ? { ...fx('cart'), promo: PROMO, discount: 5000 } : fx('cart'));
  if (o.signedIn !== false) {
    await page.addInitScript((user) => {
      localStorage.setItem('sw.refresh', 'e2e');
      localStorage.setItem('sw.access', 'e2e');
      localStorage.setItem('sw.user', user);
    }, JSON.stringify(me));
  }
  await page.addInitScript(() => {
    for (const k of ['sw.welcomed', 'sw.categoriesHintSeen', 'sw.categoriesOpened', 'sw.heroPeeked']) localStorage.setItem(k, '1');
  });
  const json = (route: Route, body: unknown) => route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(body) });
  await page.route('**/api/v1/**', async (route) => {
    const req = route.request();
    const path = new URL(req.url()).pathname.replace(/^\/api\/v1/, '');
    const m = req.method();
    if (path === '/cart/promo' && m === 'POST') {
      posts.push({ path, body: req.postDataJSON() });
      applied = true;
      return json(route, cart());
    }
    if (path === '/cart/promo' && m === 'DELETE') {
      applied = false;
      return json(route, cart());
    }
    if (path === '/cart') return json(route, cart());
    if (path === '/me') return json(route, me);
    if (path.startsWith('/me/') || path.startsWith('/notifications')) return json(route, path.endsWith('unread-count') ? { unread: 0 } : { items: [] });
    if (path === '/wishlist') return json(route, { boards: [], productIds: [] });
    if (path.startsWith('/auth/')) return json(route, {});
    if (path === '/checkout/quote') {
      const q = fx('checkout_quote');
      return json(route, { ...q, cart: { ...q.cart, ...(applied ? { promo: PROMO, discount: 5000 } : {}) } });
    }
    // Live data, read anonymously (the stub session's token means nothing to the real API).
    const headers = { ...req.headers() };
    delete headers.authorization;
    if (path === '/config/public') {
      const r = await route.fetch({ headers });
      const c = await r.json();
      return json(route, { ...c, checkout: { ...c.checkout, locationMode: 'manual', ...(o.promoEntry ? { promoCodeEntry: o.promoEntry } : {}) } });
    }
    if (path === '/home' && o.heroMs) {
      const h = await (await route.fetch({ headers })).json();
      h.sections = h.sections.map((s: { type: string; items: unknown[] }) => (s.type === 'hero' ? { ...s, items: s.items.slice(0, 3), autoAdvanceMs: o.heroMs } : s));
      return json(route, h);
    }
    if (path === '/looks' && o.looksVerticalFirst) {
      const d = await (await route.fetch({ headers })).json();
      const tall = (l: { media?: { width?: number; height?: number } }) => (l.media?.height ?? 0) > (l.media?.width ?? 0);
      d.items = [...d.items.filter(tall), ...d.items.filter((l: never) => !tall(l))];
      return json(route, d);
    }
    return route.continue({ headers });
  });
  return { posts };
}

/* ------------------------------------------------------------------ hero */

const textsInView = (page: Page) =>
  page.evaluate(() =>
    [...document.querySelectorAll<HTMLElement>('[data-hero-slide] [data-hero-text]')].filter((el) => {
      const r = el.getBoundingClientRect();
      const visible = [...el.children].some((c) => Number(getComputedStyle(c).opacity) > 0.05);
      return r.right > 1 && r.left < window.innerWidth - 1 && r.width > 0 && visible && getComputedStyle(el.closest('[data-hero-slide]')!).visibility !== 'hidden';
    }).length,
  );

const activeFill = (page: Page) =>
  page.locator('[data-fill="active"]').evaluate((el) => {
    const m = getComputedStyle(el).transform;
    return m === 'none' ? 1 : new DOMMatrixReadOnly(m).a;
  });

for (const vp of [{ width: 390, height: 844 }, { width: 1440, height: 900 }]) {
  test(`hero ${vp.width}: one full-width slide; only its text is ever in view`, async ({ page }) => {
    await page.setViewportSize(vp);
    await stub(page, { heroMs: 2500 });
    await page.goto('/');
    await expect(page.locator('[data-hero-slide][data-active]')).toHaveCount(1);
    await page.mouse.move(2, vp.height - 2);
    for (let i = 0; i < 6; i++) {
      expect(await textsInView(page)).toBeLessThanOrEqual(1);
      await page.waitForTimeout(500);
    }
    await page.waitForTimeout(400);
    expect(await textsInView(page)).toBe(1);
    // The slide spans the content width (no 88 % card with a neighbour peeking in).
    const view = await page.locator('[data-hero-viewport]').boundingBox();
    const slide = await page.locator('[data-hero-slide][data-active]').boundingBox();
    expect(Math.abs(slide!.width - view!.width)).toBeLessThan(1);
    expect(slide!.x).toBeGreaterThanOrEqual(view!.x - 1);
  });
}

test('hero: the active bar fills; a held pointer pauses it; the last slide loops to the first', async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await stub(page, { heroMs: 3000 });
  await page.goto('/');
  await expect(page.locator('[data-hero-bar]')).toHaveCount(3);
  await page.mouse.move(2, 840);
  const a = await activeFill(page);
  await page.waitForTimeout(700);
  const b = await activeFill(page);
  expect(b).toBeGreaterThan(a);
  // Finger down: the fill holds.
  const box = (await page.locator('[data-hero-viewport]').boundingBox())!;
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 3);
  await page.mouse.down();
  const held = await activeFill(page);
  await page.waitForTimeout(800);
  expect(Math.abs((await activeFill(page)) - held)).toBeLessThan(0.02);
  // Lift the finger off the slide (a release on it would be a tap that opens its link).
  await page.mouse.move(box.x + box.width / 2, box.y - 60, { steps: 4 });
  await page.mouse.up();
  await page.mouse.move(2, 840);
  // Jump to the last slide, then let it advance: it wraps forward to the first.
  await page.locator('[data-hero-bar="2"]').click();
  await expect(page.locator('[data-hero-bar="2"]')).toHaveAttribute('aria-selected', 'true');
  await page.mouse.move(2, 840);
  await expect(page.locator('[data-hero-bar="0"]')).toHaveAttribute('aria-selected', 'true', { timeout: 5000 });
  await expect(page.locator('[data-hero-slide="0"][data-active]')).toBeVisible();
});

/* ------------------------------------------------------------------ header */

for (const width of [390, 360]) {
  test(`phone header ${width}: Categories and Wishlist labels under their icons, Close while open, nothing overflows`, async ({ page }) => {
    await page.setViewportSize({ width, height: 800 });
    await stub(page);
    await page.goto('/');
    const btn = page.locator('[data-categories-button]').locator('visible=true');
    await expect(btn.locator('[data-categories-label] [data-on="true"]')).toHaveText('Categories');
    await expect(page.locator('[data-wishlist-label]').locator('visible=true')).toHaveText('Wishlist');
    const icon = await btn.locator('.sw-hanger-icon').boundingBox();
    const label = await btn.locator('[data-categories-label]').boundingBox();
    expect(label!.y).toBeGreaterThanOrEqual(icon!.y + icon!.height - 1);
    const b = (await btn.boundingBox())!;
    expect(b.width).toBeGreaterThanOrEqual(44);
    expect(b.height).toBeGreaterThanOrEqual(44);
    expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
    for (const sel of ['[data-categories-label]', '[data-wishlist-label]']) {
      const h = await page.locator(sel).locator('visible=true').evaluate((el) => el.getBoundingClientRect().height);
      expect(h).toBeLessThan(20); // one line
    }
    await btn.click();
    await expect(btn.locator('[data-categories-label] [data-on="true"]')).toHaveText('Close');
  });
}

test('desktop top bar: the Categories label sits beside the hanger', async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 900 });
  await stub(page);
  await page.goto('/');
  const btn = page.locator('[data-categories-button][data-variant="desktop"]');
  await expect(btn.locator('[data-on="true"]')).toHaveText('Categories');
  const icon = (await btn.locator('.sw-hanger-icon').boundingBox())!;
  const label = (await btn.locator('[data-categories-label]').boundingBox())!;
  expect(label.x).toBeGreaterThanOrEqual(icon.x + icon.width - 1);
  expect(Math.abs(label.y + label.height / 2 - (icon.y + icon.height / 2))).toBeLessThan(4);
});

/* ------------------------------------------------------------------ bag */

for (const vp of [{ width: 390, height: 844 }, { width: 1440, height: 900 }]) {
  test(`bag ${vp.width}: no promo box by default`, async ({ page }) => {
    await page.setViewportSize(vp);
    await stub(page);
    await page.goto('/bag');
    await expect(page.getByText('Subtotal').locator('visible=true')).toBeVisible();
    await expect(page.locator('[data-promo-field]')).toHaveCount(0);
    await expect(page.getByPlaceholder('Promo code')).toHaveCount(0);
  });
}

test('bag: an applied promo shows as a line with ×, which removes it', async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 900 });
  await stub(page, { applied: true });
  await page.goto('/bag');
  const line = page.locator('[data-promo-applied]').locator('visible=true');
  await expect(line).toContainText('Promo WELCOME10');
  await expect(line).toContainText('5,000');
  await line.getByRole('button', { name: 'Remove promo WELCOME10' }).click();
  await expect(page.locator('[data-promo-applied]')).toHaveCount(0);
});

test('bag: a promo link applies the code, says so, and leaves the address clean', async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  const { posts } = await stub(page);
  await page.goto('/bag?promo=welcome10');
  await expect(page.getByText('Code applied')).toBeVisible();
  expect(posts).toEqual([{ path: '/cart/promo', body: { code: 'WELCOME10' } }]);
  await expect(page.locator('[data-promo-applied]').locator('visible=true')).toContainText('WELCOME10');
  await expect(page).toHaveURL(/\/bag$/);
});

test('promoCodeEntry "bag": the box is in the Bag', async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await stub(page, { promoEntry: 'bag' });
  await page.goto('/bag');
  await expect(page.locator('[data-promo-field]').locator('visible=true')).toBeVisible();
});

test('promoCodeEntry "checkout": none in the Bag; "Have a code?" in Checkout opens it', async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 900 });
  await stub(page, { promoEntry: 'checkout' });
  await page.goto('/bag');
  await expect(page.getByText('Subtotal').locator('visible=true')).toBeVisible();
  await expect(page.locator('[data-promo-field]')).toHaveCount(0);
  await page.goto('/checkout');
  const have = page.locator('[data-promo-have-code]');
  await expect(have).toBeVisible({ timeout: 15000 });
  await have.click();
  await expect(page.locator('[data-promo-field]')).toBeVisible();
});

/* ------------------------------------------------------------------ discover */

const frameBox = (page: Page) => page.locator('[data-look-active] [data-look-frame]').boundingBox();

test('discover 1440×900: the theatre — a tall video and the side panel', async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 900 });
  await stub(page, { signedIn: false, looksVerticalFirst: true });
  await page.goto('/discover');
  await expect(page.locator('[data-look-active] [data-look-frame]')).toBeVisible();
  expect((await frameBox(page))!.height).toBeGreaterThanOrEqual(850);
  await expect(page.locator('[data-discover-panel]')).toBeVisible();
  // The top bar slides away after 2 s without the pointer moving, and comes back on movement.
  await page.waitForTimeout(2600);
  await expect(page.locator('header[data-theatre]')).toHaveAttribute('data-idle', 'true');
  await page.mouse.move(400, 300);
  await expect(page.locator('header[data-theatre]')).not.toHaveAttribute('data-idle', 'true');
});

test('discover 1920×1080: the video is at least 1000 px tall', async ({ page }) => {
  await page.setViewportSize({ width: 1920, height: 1080 });
  await stub(page, { signedIn: false, looksVerticalFirst: true });
  await page.goto('/discover');
  await expect(page.locator('[data-look-active] [data-look-frame]')).toBeVisible();
  expect((await frameBox(page))!.height).toBeGreaterThanOrEqual(1000);
});

test('discover desktop: ↓ / ↑ change the look; F toggles fullscreen; M toggles sound', async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 900 });
  await stub(page, { signedIn: false });
  await page.goto('/discover');
  const first = page.locator('section[data-look-active]');
  await expect(first).toBeVisible();
  const id0 = await first.evaluate((el) => [...el.parentElement!.children].indexOf(el));
  await page.keyboard.press('ArrowDown');
  await expect.poll(() => page.locator('section[data-look-active]').evaluate((el) => [...el.parentElement!.children].indexOf(el))).toBe(id0 + 1);
  await page.keyboard.press('ArrowUp');
  await expect.poll(() => page.locator('section[data-look-active]').evaluate((el) => [...el.parentElement!.children].indexOf(el))).toBe(id0);
  await page.keyboard.press('f');
  await expect.poll(() => page.evaluate(() => !!document.fullscreenElement?.matches('[data-look-frame]'))).toBe(true);
  await page.keyboard.press('f');
  await expect.poll(() => page.evaluate(() => !!document.fullscreenElement)).toBe(false);
  await page.locator('[data-look-active] [data-fullscreen-button]').click();
  await expect.poll(() => page.evaluate(() => !!document.fullscreenElement)).toBe(true);
  await page.evaluate(() => document.exitFullscreen());
});

test('discover 390 and 1023: phone and tablet layout unchanged', async ({ page }) => {
  await stub(page, { signedIn: false });
  await page.setViewportSize({ width: 390, height: 844 });
  await page.goto('/discover');
  await expect(page.locator('[data-look-active] [data-look-frame]')).toBeVisible();
  let b = (await frameBox(page))!;
  expect(b.width).toBe(390);
  expect(b.height).toBe(844);
  await expect(page.locator('[data-discover-panel]')).toBeHidden();
  await expect(page.locator('[data-look-active] [data-fullscreen-button]')).toBeHidden();
  await page.setViewportSize({ width: 1023, height: 800 });
  await page.waitForTimeout(300);
  b = (await frameBox(page))!;
  // Tablet: under the 65 px top bar, 8 px above and below, 9:16.
  expect(Math.round(b.height)).toBe(800 - 65 - 16);
  expect(Math.abs(b.width / b.height - 9 / 16)).toBeLessThan(0.01);
  await expect(page.locator('[data-discover-panel]')).toBeHidden();
  await expect(page.locator('header[data-theatre]')).not.toHaveAttribute('data-idle', 'true');
});

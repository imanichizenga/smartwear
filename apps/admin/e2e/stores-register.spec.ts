import { join } from 'node:path';
import { expect, test, type Page } from '@playwright/test';
import { djangoShell, signInWithSession } from './session';

/**
 * §5 Store registration on site: Admin → Stores → Add location → "Register this location" with mocked browser GPS.
 * The button turns green at ≤ 25 m, the address is pre-filled by reverse geocoding, the pin can be dragged, and the
 * saved store shows "Registered on site ±12 m". Needs the dev stack (API + seed) and DATABASE_URL.
 * Screenshots (1440, light + dark) go to docs/screenshots/admin/stores-register-*.png.
 */
const SHOTS = join(process.cwd(), '..', '..', 'docs', 'screenshots', 'admin');
const SHOP = { latitude: -6.7801, longitude: 39.2235 }; // Sinza

test.use({ viewport: { width: 1440, height: 900 } });

/** A controllable GPS: `watchPosition` keeps its callbacks; `window.__gps(lat, lng, accuracy)` delivers a fix. */
async function fakeGps(page: Page) {
  await page.addInitScript(() => {
    const watchers = new Map<number, PositionCallback>();
    let n = 0;
    const geo = {
      watchPosition: (ok: PositionCallback) => (watchers.set(++n, ok), n),
      clearWatch: (id: number) => void watchers.delete(id),
      getCurrentPosition: () => undefined,
    };
    Object.defineProperty(navigator, 'geolocation', { value: geo, configurable: true });
    (window as unknown as { __gps: (a: number, b: number, c: number) => void }).__gps = (latitude, longitude, accuracy) =>
      watchers.forEach((cb) => cb({ coords: { latitude, longitude, accuracy }, timestamp: Date.now() } as unknown as GeolocationPosition));
  });
}
const gps = (page: Page, accuracy: number) => page.evaluate(([la, lo, a]) => (window as unknown as { __gps: (a: number, b: number, c: number) => void }).__gps(la!, lo!, a!), [SHOP.latitude, SHOP.longitude, accuracy]);

// Stores this spec creates are removed afterwards, pass or fail, so they never take part in checkout.
test.afterEach(() => void djangoShell('from inventory.models import Store; Store.objects.filter(name__contains=" e2e").delete()'));

for (const theme of ['light', 'dark'] as const) {
  test(`register this location with GPS (${theme})`, async ({ page, context }) => {
    await signInWithSession(context, theme);
    await fakeGps(page);
    const name = `Room Of Jeans · Sinza e2e ${theme}`;
    await page.goto('/stores');
    await expect(page.getByRole('heading', { name: 'Stores & offices' })).toBeVisible();
    // The list map: every store is a gold dot with its delivery ring.
    await expect(page.locator('[data-marker="store"]').first()).toBeVisible();
    await page.waitForTimeout(800);
    await page.screenshot({ path: join(SHOTS, `stores-1440-${theme}.png`) });

    await page.getByRole('button', { name: 'Add location' }).click();
    await page.getByRole('button', { name: 'Register this location' }).click();
    await expect(page.getByText('Finding your position…')).toBeVisible();
    await gps(page, 80);
    // A rough fix first: shown, but not green yet.
    await expect(page.getByText('±80 m', { exact: true })).toBeVisible();
    await expect(page.getByText('waiting for ±25 m or better')).toBeVisible();
    await expect(page.getByRole('button', { name: /Use anyway/ })).toBeVisible();
    await page.waitForTimeout(600);
    await page.screenshot({ path: join(SHOTS, `stores-register-waiting-1440-${theme}.png`) });

    // The fix settles in the shop: the button turns green.
    await gps(page, 12);
    await expect(page.getByText('good enough to register')).toBeVisible({ timeout: 10_000 });
    const use = page.getByRole('button', { name: 'Use this location' });
    await expect(use).toHaveClass(/bg-success/);
    await page.waitForTimeout(600);
    await page.screenshot({ path: join(SHOTS, `stores-register-good-1440-${theme}.png`) });
    await use.click();

    // Address pre-filled from the maps provider; GPS accuracy recorded; pin draggable to fine-tune.
    await expect(page.getByLabel('Address')).not.toHaveValue('', { timeout: 10_000 });
    await expect(page.getByText('GPS ±12 m')).toBeVisible();
    await expect(page.getByText(/Drag the gold pin on the map to fine-tune it/)).toBeVisible();
    const pin = page.locator('[data-marker="store"][data-id="pin"]');
    const before = await pin.getAttribute('data-lng');
    const box = (await pin.boundingBox())!;
    await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
    await page.mouse.down();
    await page.mouse.move(box.x + box.width / 2 + 24, box.y + box.height / 2, { steps: 6 });
    await page.mouse.up();
    await expect.poll(() => pin.getAttribute('data-lng')).not.toBe(before);

    await page.getByLabel('Store name').fill(name);
    await page.getByLabel('Marketing radius').fill('8');
    await page.screenshot({ path: join(SHOTS, `stores-register-form-1440-${theme}.png`) });
    await page.getByRole('button', { name: 'Save location' }).click();
    await expect(page.getByText(`${name} saved`)).toBeVisible();
    const row = page.locator('li', { hasText: name });
    await expect(row.getByText(/Registered on site ±12 m/)).toBeVisible();
  });
}

test('plain HTTP explains that GPS needs a secure page', async ({ page, context }) => {
  await signInWithSession(context);
  await page.addInitScript(() => Object.defineProperty(window, 'isSecureContext', { value: false }));
  await page.goto('/stores');
  await page.getByRole('button', { name: 'Add location' }).click();
  await page.getByRole('button', { name: 'Register this location' }).click();
  await expect(page.getByText(/share GPS only on a secure page/)).toBeVisible();
});

test('blocked location permission gives a way forward', async ({ page, context }) => {
  await signInWithSession(context);
  await context.clearPermissions(); // Chromium answers PERMISSION_DENIED
  await page.goto('/stores');
  await page.getByRole('button', { name: 'Add location' }).click();
  await page.getByRole('button', { name: 'Register this location' }).click();
  await expect(page.getByText(/Location is blocked for this site/)).toBeVisible();
  await expect(page.getByRole('button', { name: 'Try again' })).toBeVisible();
});

test('register a remote store without GPS and delete it', async ({ page, context }) => {
  await signInWithSession(context);
  await context.clearPermissions();
  await page.route('**/api/v1/maps/search?*', (route) => route.fulfill({
    json: { session: 'remote', items: [{ placeId: 'mall', primary: 'Mlimani City', secondary: 'Dar es Salaam' }] },
  }));
  await page.route('**/api/v1/maps/places/mall?session=remote', (route) => route.fulfill({
    json: { lat: -6.7723, lng: 39.2197, address: 'Sam Nujoma Road' },
  }));
  await page.goto('/stores');
  await page.getByRole('button', { name: 'Add location' }).click();
  await page.getByLabel('Store name').fill('Remote e2e');
  await page.getByLabel('Search for a store or address').fill('Mlimani');
  await page.getByRole('button', { name: 'Search', exact: true }).click();
  await page.getByRole('button', { name: /Mlimani City.*Dar es Salaam/ }).click();
  await expect(page.getByLabel('Address')).toHaveValue('Sam Nujoma Road');
  await expect(page.getByText(/-6.77230, 39.21970/)).toBeVisible();
  await page.getByRole('button', { name: 'Save location' }).click();
  const row = page.getByRole('listitem').filter({ hasText: 'Remote e2e' });
  await expect(row.getByText('Pin set by hand')).toBeVisible();
  page.once('dialog', (dialog) => dialog.accept());
  await row.getByRole('button', { name: 'Delete' }).click();
  await expect(row).toHaveCount(0);
});

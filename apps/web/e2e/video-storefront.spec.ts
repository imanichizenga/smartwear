import { expect, test } from '@playwright/test';

// Run against a storefront with a video hero, overflowing Stories and a paginated looks feed.
test.use({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });

test('inline muted autoplay survives loss of the main MP4 and Stories scrolls', async ({ page }) => {
  await page.route(/\/540p\.mp4(\?|$)/, (route) => route.abort());
  await page.goto('/', { waitUntil: 'domcontentloaded' });
  const hero = page.locator('[data-hero-viewport]');
  await expect(hero.getByRole('button', { name: 'Pause' })).toHaveCount(0);
  await page.waitForFunction(() => {
    const v = document.querySelector<HTMLVideoElement>('[data-hero-slide][data-active] video');
    return v && !v.paused && v.muted && v.playsInline && v.currentTime > 0.2 && v.currentSrc.includes('360p.mp4');
  });
  const stories = page.locator('.sw-rail-hint').filter({ has: page.locator('.sw-rail > button') }).first();
  await expect(stories).toHaveAttribute('data-after', 'true');
  await stories.getByRole('button', { name: 'More', exact: true }).tap();
  await expect(stories).toHaveAttribute('data-before', 'true');
});

test('a look beyond page one opens the selected clip and its shopping sheet', async ({ page }) => {
  await page.goto('/', { waitUntil: 'domcontentloaded' });
  const link = page.locator('a[href*="/discover?look="]').last();
  const href = await link.getAttribute('href');
  const id = new URL(href!, page.url()).searchParams.get('look');
  const feed = page.waitForResponse(async (response) => {
    if (!response.ok() || !new URL(response.url()).pathname.endsWith('/looks')) return false;
    const body = await response.json();
    return body.items.some((item: { id: string }) => item.id === id);
  });
  await page.goto(href!, { waitUntil: 'domcontentloaded' });
  const { items } = await (await feed).json();
  const item = items.find((entry: { id: string }) => entry.id === id);
  const frame = page.locator('[data-look-active] [data-look-frame]');
  await expect(frame).toContainText(item.caption);
  await page.waitForFunction(() => {
    const v = document.querySelector<HTMLVideoElement>('[data-look-active] video');
    return v && v.currentTime > 0.35 && !v.paused;
  });
  await frame.getByRole('button', { name: /Shop this look/i }).tap();
  const sheet = page.getByRole('dialog');
  await expect(sheet).toBeVisible();
  const product = sheet.locator('a[href^="/p/"]').first();
  const destination = await product.getAttribute('href');
  await product.tap();
  await expect(page).toHaveURL(destination!);
  await expect(sheet).toHaveCount(0);
  await page.goBack();
  await expect(page).toHaveURL(href!);
  await expect(sheet).toHaveCount(0);
});

for (const type of ['look', 'product']) {
  test(`Stories opens the product page for a linked ${type}`, async ({ page, request }) => {
    const { sections } = await (await request.get('/api/v1/home')).json();
    const stories = sections.find((section: { type: string }) => section.type === 'stories').items;
    const story = stories.find((s: { items: { link?: { type: string } }[] }) => s.items[0]?.link?.type === type);
    const { products, link } = story.items[0];
    await page.goto('/?nosplash=1', { waitUntil: 'domcontentloaded' });
    await page.getByRole('button', { name: story.title, exact: true }).tap();
    const dialog = page.getByRole('dialog');
    await dialog.getByRole('button', { name: 'Shop this look', exact: true }).tap();
    if (products.length > 1) await dialog.locator('a[href^="/p/"]').first().tap();
    await expect(page).toHaveURL('/p/' + (products[0]?.slug ?? link.slug));
    await expect(dialog).toHaveCount(0);
    const size = page.locator('button[aria-pressed][aria-label]:not([aria-label*="sold out"])').filter({ hasText: /^\d+$/ }).first();
    await size.tap();
    await expect(size).toHaveAttribute('aria-pressed', 'true');
    await expect(page.getByRole('button', { name: 'Add to bag' }).first()).toBeVisible();
  });
}

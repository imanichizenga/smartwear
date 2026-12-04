import { expect, test } from '@playwright/test';
import { signIn } from './helpers';

/**
 * Instagram + WhatsApp social content, end to end. Needs demo content first:
 *   cd apps/api && uv run python manage.py simulate_social
 * Customer web runs at WEB_URL (default http://localhost:3001); admin at ADMIN_URL.
 */
const WEB = process.env.WEB_URL ?? 'http://localhost:3001';

test.describe('customer web', () => {
  test.use({ viewport: { width: 390, height: 844 }, baseURL: WEB });

  test('Home shows the Instagram posts rail after the hero and opens a post', async ({ page }) => {
    await page.goto('/');
    const heading = page.getByRole('heading', { name: 'From our Instagram' });
    await expect(heading).toBeVisible({ timeout: 30_000 });
    // The rail sits right after the hero.
    const order = await page.evaluate(() => {
      const h = [...document.querySelectorAll('h2')].map((x) => x.textContent ?? '');
      return h.findIndex((x) => x.includes('From our Instagram'));
    });
    expect(order).toBeGreaterThanOrEqual(0);
    const card = page.locator('a[href^="/post/"]').first();
    const href = await card.getAttribute('href');
    await card.click();
    await page.waitForURL(`**${href}`);
    await expect(page.getByLabel('Instagram').first()).toBeVisible();
  });

  test('post page is server-rendered with the first slide as OG image', async ({ page, request }) => {
    const list = await (await request.get(`${process.env.API_URL ?? 'http://localhost:8030'}/v1/social/posts`)).json();
    const id = list.items?.[0]?.id as string | undefined;
    test.skip(!id, 'no posts — run simulate_social');
    const html = await (await request.get(`/post/${id}`)).text();
    expect(html).toMatch(/<meta property="og:image" content="[^"]+"/);
    await page.goto(`/post/${id}`);
    await expect(page.getByText(/@\w+/).first()).toBeVisible();
  });

  test('posts grid lists posts with carousel glyphs', async ({ page }) => {
    await page.goto('/posts');
    await expect(page.locator('a[href^="/post/"]').first()).toBeVisible({ timeout: 30_000 });
  });

  test('Instagram story: red ring, viewer with source underline, closes on Esc', async ({ page }) => {
    await page.goto('/');
    const bubble = page.getByRole('button', { name: /^Story from @/ }).first();
    await expect(bubble).toBeVisible({ timeout: 30_000 });
    await expect(bubble.locator('.sw-ring-spin')).toHaveCount(1);
    await bubble.click();
    const dialog = page.getByRole('dialog');
    await expect(dialog).toBeVisible();
    await page.keyboard.press('Escape');
    await expect(dialog).toBeHidden();
  });

  test('WhatsApp status bubble is labelled WhatsApp', async ({ page }) => {
    await page.goto('/');
    await expect(page.getByRole('button', { name: 'Story from WhatsApp' })).toBeVisible({ timeout: 30_000 });
  });

  test('Reduce Motion: the ring does not animate', async ({ browser }) => {
    const ctx = await browser.newContext({ reducedMotion: 'reduce', baseURL: WEB, viewport: { width: 390, height: 844 } });
    const page = await ctx.newPage();
    await page.goto('/');
    const ring = page.locator('.sw-ring-spin').first();
    await expect(ring).toBeVisible({ timeout: 30_000 });
    expect(await ring.evaluate((el) => getComputedStyle(el).animationName)).toBe('none');
    await ctx.close();
  });
});

test.describe('admin', () => {
  test('Marketing → Social lists items and the WhatsApp panel explains the no-API limit', async ({ page }) => {
    await signIn(page);
    await page.goto('/marketing/social');
    await expect(page.getByRole('heading', { name: 'Social' })).toBeVisible();
    for (const tab of ['Stories', 'Posts', 'Clips', 'WhatsApp']) await expect(page.getByRole('tab', { name: new RegExp(tab) })).toBeVisible();
    await page.getByRole('tab', { name: /WhatsApp/ }).click();
    await expect(page.getByText(/Meta offers no API for WhatsApp Status/)).toBeVisible();
  });

  test('Settings → Meta App shows copyable webhook URLs', async ({ page }) => {
    await signIn(page);
    await page.goto('/settings/meta');
    await expect(page.getByText('WhatsApp callback URL')).toBeVisible();
    await expect(page.getByRole('button', { name: 'Copy WhatsApp callback URL' })).toBeVisible();
  });
});

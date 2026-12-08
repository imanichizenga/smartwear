import { expect, test, type Page } from '@playwright/test';

/**
 * Home header categories menu (docs/prompts/HEADER_CATEGORIES_MENU_PROMPT.md): the hanger replaces the bell on
 * phones and desktop; the menu is keyboard navigable; parents open the subcategory drawer; leaves show our loader
 * in the row and then navigate. Needs a Home whose category bar has Women (with subcategories) and Shoes.
 */
const phone = { width: 390, height: 844 };
const desktop = { width: 1440, height: 900 };

async function home(page: Page, viewport: { width: number; height: number }) {
  await page.setViewportSize(viewport);
  await page.addInitScript(() => localStorage.setItem('sw.categoriesHintSeen', '1'));
  await page.goto('/');
  return page.getByRole('button', { name: 'Categories', exact: true }).locator('visible=true');
}

test('no bell in the phone header or the desktop top bar', async ({ page }) => {
  for (const vp of [phone, desktop]) {
    const hanger = await home(page, vp);
    await expect(hanger).toBeVisible();
    await expect(page.getByRole('link', { name: 'Notifications' }).locator('visible=true')).toHaveCount(0);
  }
});

test('menu opens from the button, is keyboard navigable, Escape closes it', async ({ page }) => {
  const hanger = await home(page, phone);
  await hanger.click();
  const menu = page.getByRole('menu', { name: 'Categories' });
  await expect(menu).toBeVisible();
  await expect(hanger).toHaveAttribute('aria-expanded', 'true');
  await expect(menu.getByText('Shop by category')).toBeVisible();
  const items = menu.getByRole('menuitem');
  await expect(items.first()).toBeFocused();
  await page.keyboard.press('ArrowDown');
  await expect(items.nth(1)).toBeFocused();
  await page.keyboard.press('ArrowUp');
  await expect(items.first()).toBeFocused();
  await page.keyboard.press('Escape');
  await expect(menu).toHaveCount(0);
  await expect(hanger).toBeFocused();
  await expect(hanger).toHaveAttribute('aria-expanded', 'false');
});

test('Women › closes the menu and opens the subcategory drawer', async ({ page }) => {
  const hanger = await home(page, phone);
  await hanger.click();
  await page.getByRole('menuitem', { name: /^Women, has subcategories/ }).click();
  await expect(page.getByRole('menu')).toHaveCount(0);
  const drawer = page.getByRole('dialog');
  await expect(drawer.getByRole('heading', { name: 'Women' })).toBeVisible();
  await expect(drawer.getByRole('link', { name: /View all Women/ })).toBeVisible();
});

test('Shoes shows our loader in the row, then navigates', async ({ page }) => {
  const hanger = await home(page, phone);
  await hanger.click();
  const shoes = page.getByRole('menuitem', { name: /^Shoes/ });
  // Leaf when the payload says so; with subcategories it opens the drawer like Women.
  if ((await shoes.getAttribute('aria-haspopup')) === 'dialog') test.skip(true, 'Shoes has subcategories in this data');
  await shoes.click();
  await expect(shoes.locator('[data-pending="true"]')).toBeVisible();
  await page.waitForURL(/\/c\/shoes/);
  await expect(page.getByRole('menu')).toHaveCount(0);
});

test('the drawer is a full-height right drawer on desktop, with a breadcrumb', async ({ page }) => {
  const hanger = await home(page, desktop);
  await hanger.click();
  await page.getByRole('menuitem', { name: /^Women, has subcategories/ }).click();
  const drawer = page.getByRole('dialog');
  await expect(drawer).toBeVisible();
  await page.waitForTimeout(700); // the glide-in settles
  const box = (await drawer.boundingBox())!;
  expect(box.width).toBeLessThanOrEqual(520);
  expect(Math.abs(box.x + box.width - desktop.width)).toBeLessThan(2);
  expect(box.y).toBeLessThan(2);
  expect(box.height).toBeGreaterThan(desktop.height - 4);
  await expect(drawer.locator('nav[aria-label]').getByText('Women')).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(drawer).toHaveCount(0);
});

test('the drawer\'s back button returns to the main categories menu', async ({ page }) => {
  const hanger = await home(page, desktop);
  await hanger.click();
  await page.getByRole('menuitem', { name: /^Women, has subcategories/ }).click();
  const drawer = page.getByRole('dialog');
  await expect(drawer).toBeVisible();
  await drawer.getByRole('button', { name: /^Back: Categories/ }).click();
  await expect(drawer).toHaveCount(0);
  await expect(page.getByRole('menu')).toBeVisible();
});

test('the hanger nudges (swing + halo) until the menu has been opened once', async ({ page }) => {
  const hanger = await home(page, phone);
  const glyph = page.locator('[data-categories-button].sw-hanger').locator('visible=true');
  await expect(glyph).toHaveAttribute('data-nudge', 'loud', { timeout: 4000 });
  // The wordmark's moving gold crosses the label while the hanger swings.
  expect(await glyph.locator('[data-categories-label] [data-on="true"]').evaluate((el) => getComputedStyle(el).animationName)).toBe('sw-label-sweep');
  // Only the visible word is painted gold (the hidden "Close" stays invisible).
  expect(await glyph.locator('[data-categories-label] [data-on="false"]').evaluate((el) => getComputedStyle(el).backgroundClip)).not.toBe('text');
  await expect(glyph).not.toHaveAttribute('data-nudge', /.*/, { timeout: 3000 }); // one swing, then rest
  await hanger.click();
  expect(await page.evaluate(() => localStorage.getItem('sw.categoriesOpened'))).toBe('1');
  await page.keyboard.press('Escape');
  // Next visit: only a quiet swing (no halo).
  await page.reload();
  await expect(page.locator('[data-categories-button].sw-hanger').locator('visible=true')).toHaveAttribute('data-nudge', 'quiet', { timeout: 4000 });
});

test('posts rail: no "From our Instagram" heading; cards carry their source (Instagram, Facebook)', async ({ page }) => {
  await home(page, phone);
  const rail = page.getByRole('region', { name: 'Our posts' });
  await rail.scrollIntoViewIfNeeded();
  await expect(page.getByText('From our Instagram')).toHaveCount(0);
  await expect(rail.getByRole('img', { name: 'Facebook' }).first()).toBeAttached();
  await expect(rail.getByRole('img', { name: 'Instagram' }).first()).toBeAttached();
  await expect(rail.getByRole('link', { name: 'View all posts' })).toBeAttached();
});

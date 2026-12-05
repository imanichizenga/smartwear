import { expect, test, type Page } from '@playwright/test';

/**
 * Search v2 on the web, matching the app: recent + trending when empty, live suggestions while typing, detailed
 * results after submit (understood-filter chips, spelling correction, list/grid), and Back from results returns to
 * editing the same words. Needs an API whose suggest answers "dre" with completions and whose /products?q=… returns
 * results; "black …" is understood as a colour, "dres" corrects to "dress" and "zzz" has no results.
 */
const phone = { width: 390, height: 844 };

async function open(page: Page, recent: string[] = []) {
  await page.setViewportSize(phone);
  await page.addInitScript((r) => localStorage.setItem('sw.recentSearches', JSON.stringify(r)), recent);
  await page.goto('/search');
  return page.getByRole('combobox', { name: 'Search' });
}

test('idle: recent searches and trending; a recent row can be removed', async ({ page }) => {
  await open(page, ['linen', 'gold hoops']);
  await expect(page.getByRole('button', { name: 'linen', exact: true })).toBeVisible();
  await expect(page.getByRole('button', { name: /linen dress/ })).toBeVisible(); // trending
  await page.getByRole('button', { name: /Remove “linen”/ }).click();
  await expect(page.getByRole('button', { name: 'linen', exact: true })).toHaveCount(0);
  expect(await page.evaluate(() => localStorage.getItem('sw.recentSearches'))).toBe('["gold hoops"]');
});

test('typing shows suggestions; Enter runs the search; Back returns to editing', async ({ page }) => {
  const field = await open(page);
  await field.fill('dre');
  await expect(page.getByRole('option', { name: 'dresses' })).toBeVisible();
  await expect(page.getByRole('link', { name: /Maxi dresses/ })).toBeVisible();
  // ↓ walks into the suggestions
  await page.keyboard.press('ArrowDown');
  await expect(page.getByRole('option', { name: 'dre', exact: true })).toBeFocused();
  await field.focus();
  await page.keyboard.press('Enter');
  await expect(page).toHaveURL(/\/search\?q=dre$/);
  await expect(page.getByText('6 results for “dre”')).toBeVisible();
  await expect(page.getByRole('link', { name: 'Zuri linen maxi dress' })).toBeVisible();
  expect(await page.evaluate(() => localStorage.getItem('sw.recentSearches'))).toBe('["dre"]');
  await page.goBack();
  await expect(page).toHaveURL(/\/search$/);
  await expect(field).toHaveValue('dre');
  await expect(page.getByRole('option', { name: 'dresses' })).toBeVisible();
});

test('understood words become removable chips; a typo shows the correction', async ({ page }) => {
  const field = await open(page);
  await field.fill('black dress');
  await field.press('Enter');
  const chip = page.getByRole('button', { name: 'Remove Black' });
  await expect(chip).toBeVisible();
  await chip.click();
  await expect(chip).toHaveCount(0);
  await expect(page.getByText('6 results for “black dress”')).toBeVisible();

  await field.fill('dres');
  await field.press('Enter');
  await expect(page.getByText('Showing results for')).toBeVisible();
  await page.getByRole('button', { name: 'Search instead for “dres”' }).click();
  await expect(page.getByText('Showing results for')).toHaveCount(0);
});

test('no results suggests other searches; the view toggle is remembered', async ({ page }) => {
  const field = await open(page);
  await field.fill('zzz');
  await field.press('Enter');
  await expect(page.getByText('No pieces match “zzz” yet')).toBeVisible();
  await page.getByRole('button', { name: /linen dress/ }).click();
  await expect(page.getByText('6 results for “linen dress”')).toBeVisible();
  await page.getByRole('button', { name: 'Grid view' }).click();
  await expect(page.getByRole('button', { name: 'List view' })).toBeVisible();
  expect(await page.evaluate(() => localStorage.getItem('sw.searchView'))).toBe('grid');
});

test('a shared ?q= link opens the results', async ({ page }) => {
  await page.setViewportSize(phone);
  await page.goto('/search?q=dress');
  await expect(page.getByText('6 results for “dress”')).toBeVisible();
});

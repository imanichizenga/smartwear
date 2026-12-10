import { join } from 'node:path';
import { expect, test } from '@playwright/test';
import { signInWithSession } from './session';

/**
 * Milestone 3 — manual dispatch is the default: new orders wait in "To assign" for an admin. Run after
 * `uv run python manage.py demo_ops` (4 waiting orders + 1 on the road).
 */
const shots = join(process.cwd(), '..', '..', 'docs', 'screenshots', 'admin');

test.use({ viewport: { width: 1440, height: 900 } });

for (const theme of ['light', 'dark'] as const) {
  test(`waiting orders read "To assign" (${theme})`, async ({ page, context }) => {
    await signInWithSession(context, theme);
    await page.goto('/dispatch');
    await expect(page.getByRole('tab', { name: /^To assign \d+/ })).toBeVisible({ timeout: 30_000 });
    await expect(page.getByText('To assign', { exact: true }).first()).toBeVisible();
    await expect(page.locator('[data-marker="rider"]').first()).toBeVisible();
    await page.waitForTimeout(1500);
    await page.screenshot({ path: `${shots}/dispatch-to-assign-1440-${theme}.png` });
  });
}

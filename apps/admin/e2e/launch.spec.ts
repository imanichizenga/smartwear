import { join } from 'node:path';
import { expect, test } from '@playwright/test';
import { djangoShell, signInWithSession } from './session';

/**
 * M10 §6 — Settings → Launch (environment, service-area zones, waitlist, demo data) and Reports → Funnel.
 * Funnel counters and a waitlist entry are staged in the database; the clean-up dialog is opened but never
 * confirmed, so the shared e2e data stays.
 */
const shots = join(process.cwd(), '..', '..', 'docs', 'screenshots', 'admin');

test.use({ viewport: { width: 1440, height: 1100 } });

test.beforeAll(() => {
  djangoShell(
    [
      'from datetime import timedelta',
      'from django.utils import timezone',
      'from core.models import AreaWaitlist, FunnelDaily',
      'today = timezone.localdate()',
      'FunnelDaily.objects.filter(day__gte=today - timedelta(days=6)).delete()',
      'counts = {"product_view": (820, 610), "add_to_bag": (190, 0), "checkout_opened": (96, 52), "order_placed": (61, 0), "order_paid": (54, 0), "categories_menu_opened": (210, 140), "search_no_results": (17, 0), "tracking_opened": (88, 31)}',
      'for i in range(7):',
      '    for ev, (app, web) in counts.items():',
      '        if ev in ("add_to_bag", "order_placed", "order_paid", "search_no_results"):',
      '            FunnelDaily.objects.create(day=today - timedelta(days=i), event=ev, platform="server", count=max(1, (app + web) // 7))',
      '        else:',
      '            FunnelDaily.objects.create(day=today - timedelta(days=i), event=ev, platform="app", count=max(1, app // 7))',
      '            if web: FunnelDaily.objects.create(day=today - timedelta(days=i), event=ev, platform="web", count=max(1, web // 7))',
      'AreaWaitlist.objects.update_or_create(phone="+255754123456", area="Bagamoyo", defaults={"lat": -6.44, "lng": 38.9, "name": "Neema"})',
      'AreaWaitlist.objects.update_or_create(phone="+255765432100", area="Kigamboni", defaults={"lat": -6.86, "lng": 39.33})',
    ].join('\n'),
  );
});

for (const theme of ['light', 'dark'] as const) {
  test(`launch settings and funnel report (${theme})`, async ({ page, context }) => {
    await signInWithSession(context, theme);
    await page.goto('/settings/launch');
    const panel = page.locator('[data-launch-panel]');
    await expect(panel).toBeVisible({ timeout: 30_000 });
    await expect(panel.getByText('Waiting for delivery').first()).toBeVisible();
    await expect(panel.getByText('Bagamoyo')).toBeVisible();
    await expect(page.locator('[data-service-area] [role="checkbox"]').first()).toBeVisible();
    await expect(panel.locator('[data-demo-summary]')).toContainText('orders');
    await page.getByRole('button', { name: 'Clean demo data' }).click();
    const dialog = page.getByRole('dialog');
    await expect(dialog.getByRole('button', { name: 'Remove demo data' })).toBeDisabled();
    await dialog.getByLabel('Type CLEAN DEMO DATA to confirm').fill('CLEAN DEMO');
    await expect(dialog.getByRole('button', { name: 'Remove demo data' })).toBeDisabled();
    await page.waitForTimeout(400);
    await page.screenshot({ path: join(shots, `m10-6-launch-clean-dialog-${theme}.png`) });
    await dialog.getByRole('button', { name: 'Keep it' }).click();
    await page.waitForTimeout(400);
    await page.screenshot({ path: join(shots, `m10-6-launch-settings-${theme}.png`), fullPage: true });

    await page.goto('/reports');
    await page.getByRole('tab', { name: 'Funnel' }).click();
    const f = page.locator('[data-funnel]');
    await expect(f).toBeVisible({ timeout: 30_000 });
    await expect(f.getByText('Viewed a product')).toBeVisible();
    await expect(f.getByText('of previous').first()).toBeVisible();
    await expect(f.getByText('Searches with no results')).toBeVisible();
    await page.waitForTimeout(600);
    await page.screenshot({ path: join(shots, `m10-6-funnel-1440-${theme}.png`), fullPage: true });
  });
}

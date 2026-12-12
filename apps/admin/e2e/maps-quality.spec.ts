import { join } from 'node:path';
import { expect, test } from '@playwright/test';
import { djangoShell, signInWithSession } from './session';

/**
 * Maps §8 — Admin → Reports → Maps quality. Stages a little of everything straight in the database (location
 * metadata on recent orders, address-search sessions, ETA predictions on finished jobs, Google API counters), then
 * checks the four groups, the 7/30-day values with trends, the per-API table and the "addresses not found" list.
 */
const shots = join(process.cwd(), '..', '..', 'docs', 'screenshots', 'admin');

test.use({ viewport: { width: 1440, height: 1100 } });

test.beforeAll(() => {
  djangoShell(
    [
      'from datetime import timedelta',
      'from django.utils import timezone',
      'from commerce.models import Order, PlaceSearchSession',
      'from delivery.models import DeliveryJob',
      'from core.integrations import google_maps as gm',
      'now = timezone.now()',
      'metas = [{"autoConfirmed": True, "accuracy": 9}, {"autoConfirmed": True, "accuracy": 14}, {"autoConfirmed": False, "accuracy": 46, "pinMovedMeters": 38}, {"autoConfirmed": False, "accuracy": 80, "approximate": True, "pinMovedMeters": 120}]',
      'for i, o in enumerate(Order.objects.filter(destination__isnull=False).order_by("-placed_at")[:12]):',
      '    Order.objects.filter(pk=o.pk).update(location_mode="automatic", location_meta=metas[i % 4], placed_at=now - timedelta(days=i % 9, hours=1))',
      'for i, j in enumerate(DeliveryJob.objects.filter(status="COMPLETED").order_by("-completed_at")[:6]):',
      '    t = now - timedelta(days=i)',
      '    DeliveryJob.objects.filter(pk=j.pk).update(completed_at=t, predicted_store_at=t - timedelta(minutes=40), at_store_at=t - timedelta(minutes=37 + i), predicted_client_at=t - timedelta(minutes=6), arrived_at=t - timedelta(minutes=3 + i % 3), navigation={"to_store": "in_app", "to_client": "in_app" if i % 3 else "external"}, reroutes=i % 2)',
      'PlaceSearchSession.objects.filter(session__startswith="e2e-").delete()',
      'for i in range(14):',
      '    s = PlaceSearchSession.objects.create(session=f"e2e-{i}", queries=2 + i % 3, zero_result_queries=1 if i % 4 == 0 else 0, last_zero_query=["Kwa Mama Ntilie", "Bus stop ya Shekilango", "Mlango wa bluu Sinza"][i % 3] if i % 4 == 0 else "", selected_at=now - timedelta(days=i % 8) if i % 5 else None, position=1 + i % 3 if i % 5 else None)',
      '    PlaceSearchSession.objects.filter(pk=s.pk).update(started_at=now - timedelta(days=i % 8, seconds=20 + i * 3))',
      'for _ in range(40): gm._stat("places", ok=True, ms=180)',
      'for _ in range(30): gm._stat("routes", ok=True, ms=320)',
      'gm._stat("routes", ok=False, ms=6000)',
      'for _ in range(12): gm._stat("geocode", ok=True, ms=90)',
    ].join('\n'),
  );
});

for (const theme of ['light', 'dark'] as const) {
  test(`maps quality: four groups, 7/30-day trends, per-API table (${theme})`, async ({ page, context }) => {
    await signInWithSession(context, theme);
    await page.goto('/reports');
    await page.getByRole('tab', { name: 'Maps quality' }).click();
    const root = page.locator('[data-maps-quality]');
    await expect(root).toBeVisible({ timeout: 30_000 });
    for (const g of ['Location', 'Search', 'Routes and ETA', 'Google reliability']) await expect(root.getByRole('heading', { name: g })).toBeVisible();
    // The range picker gives way to the fixed windows.
    await expect(page.getByText('Last 7 and 30 days, each against the period before.')).toBeVisible();
    await expect(page.getByLabel('From')).toHaveCount(0);
    const auto = root.locator('[data-metric="autoConfirmed"]');
    await expect(auto).toContainText('%');
    await expect(root.locator('[data-metric="inAppNav"]')).toContainText('%');
    await expect(root.locator('[data-metric="searchSelected"]')).toContainText('%');
    await expect(root.locator('[data-api="routes"]')).toContainText('Routes API');
    await expect(root.getByText('Kwa Mama Ntilie')).toBeVisible();
    await page.waitForTimeout(600);
    await page.screenshot({ path: join(shots, `maps8-quality-1440-${theme}.png`), fullPage: true });
  });
}

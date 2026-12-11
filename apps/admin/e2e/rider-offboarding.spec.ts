import { join } from 'node:path';
import { expect, test } from '@playwright/test';
import { djangoShell, signInWithSession } from './session';

/**
 * M10 §2 follow-up — a rider who asked to delete their account shows in Admin → Riders → Deletion requests. Their
 * page explains the steps (requested → final payout → data deleted); closing without the final payout needs a reason.
 */
const shots = join(process.cwd(), '..', '..', 'docs', 'screenshots', 'admin');

test.use({ viewport: { width: 1440, height: 1000 } });

function seedRider(): string {
  const out = djangoShell(
    [
      'from django.contrib.gis.geos import Point',
      'from accounts.models import User',
      'from commerce.models import Order',
      'from delivery.models import DeliveryJob, Rider, Vehicle',
      'from delivery.services import offboarding',
      'from inventory.models import Store',
      'User.objects.filter(phone="+255754990777").update(phone=None)',
      'u = User.objects.create(phone="+255754990777", name="Baraka Mollel")',
      'r = Rider.objects.create(user=u, status="ACTIVE", payout_method="mobile_money", licence_number="DL-4471")',
      'Vehicle.objects.create(rider=r, type="MOTORBIKE", plate="MC 771 BRK", color="Black", make="Boxer", is_primary=True)',
      'st = Store.objects.first()',
      'o = Order.objects.create(number=f"PW-{u.id.hex[:8]}", user=u, store=st, status="DELIVERED", currency="TZS", subtotal=10000, total=10000, destination=Point(39.24, -6.77, srid=4326))',
      'DeliveryJob.objects.create(order=o, rider=r, status="COMPLETED", store=st, pickup=Point(39.28, -6.75, srid=4326), dropoff=Point(39.24, -6.77, srid=4326), earning=4500)',
      'offboarding.request(r, source="app")',
      'print("RID=" + str(r.id))',
    ].join('\n'),
  );
  return /RID=([0-9a-f-]{36})/.exec(out)![1]!;
}

for (const theme of ['light', 'dark'] as const) {
  test(`rider deletion request: listed, explained, closed with a reason (${theme})`, async ({ page, context }) => {
    test.setTimeout(120_000);
    const id = seedRider();
    await signInWithSession(context, theme);
    await page.goto('/riders');
    await page.getByRole('tab', { name: /Deletion requests/ }).click();
    const row = page.getByRole('link', { name: /Baraka Mollel/ }).first();
    await expect(row).toBeVisible({ timeout: 60_000 });
    await expect(row).toContainText('Deletion requested');
    await page.waitForTimeout(300);
    await page.screenshot({ path: `${shots}/riders-deletion-requests-1440-${theme}.png` });

    await page.goto(`/riders/${id}`);
    const card = page.getByTestId('rider-offboarding');
    await expect(card).toContainText('Asked to delete their account');
    await expect(card).toContainText('still owed');
    await page.waitForTimeout(300);
    await page.screenshot({ path: `${shots}/rider-offboarding-1440-${theme}.png` });

    await card.getByRole('button', { name: 'Close without paying' }).click();
    const dialog = page.getByRole('dialog');
    await expect(dialog).toContainText('Close without the final payout?');
    await expect(dialog.getByRole('button', { name: 'Delete data' })).toBeDisabled();
    await dialog.getByLabel('Reason').fill('Moved to Arusha, unreachable for 60 days');
    await page.screenshot({ path: `${shots}/rider-offboarding-close-1440-${theme}.png` });
    await dialog.getByRole('button', { name: 'Delete data' }).click();
    await expect(card).toContainText('Personal data deleted');
    await expect(page.getByRole('heading', { level: 1, name: 'Deleted rider' })).toBeVisible();
    await page.screenshot({ path: `${shots}/rider-offboarding-done-1440-${theme}.png` });
    expect(djangoShell(`from delivery.models import Rider\nr = Rider.objects.get(id="${id}")\nprint("ERASED=", r.data_erased_at is not None, r.licence_number == "")`)).toContain('ERASED= True True');
  });
}

import { join } from 'node:path';
import { expect, test } from '@playwright/test';
import { djangoShell, signInWithSession } from './session';

/**
 * Milestone 8 — "Push to customers" from the product editor, in push sandbox. Opens a published product, checks the
 * composer's defaults and phone preview, sends a test to me, sends the push, runs the campaign (no Celery worker in
 * e2e) and checks the Push outbox rows open the product; the composer then lists the push with its stats.
 */
const shots = join(process.cwd(), '..', '..', 'docs', 'screenshots', 'admin');

test.use({ viewport: { width: 1440, height: 900 } });

const rules = (quiet: boolean) =>
  djangoShell(['from core import settings_service', `settings_service.update("push", {"provider": "sandbox", "quietHoursEnabled": ${quiet ? 'True' : 'False'}, "marketingMaxPerDay": 0, "marketingMaxPerWeek": 0})`].join('\n'));

function product(): { id: string; slug: string; title: string } {
  const out = djangoShell(
    [
      'import json',
      'from catalog.models import Product',
      'qs = Product.objects.filter(status="PUBLISHED", deleted_at__isnull=True).order_by("created_at")',
      'p = qs.exclude(tagline="").first() or qs.first()',
      'print("P=" + json.dumps({"id": str(p.id), "slug": p.slug, "title": p.title}))',
    ].join('\n'),
  );
  return JSON.parse(/P=(\{.*\})/.exec(out)![1]!);
}

test.afterAll(() => {
  djangoShell(['from core import settings_service', 'settings_service.update("push", {"quietHoursEnabled": True, "marketingMaxPerDay": 1, "marketingMaxPerWeek": 3})'].join('\n'));
});

for (const theme of ['light', 'dark'] as const) {
  test(`push a product to customers (${theme})`, async ({ page, context }) => {
    test.setTimeout(150_000);
    rules(false);
    const p = product();
    await signInWithSession(context, theme);
    await page.goto(`/products/${p.id}`);
    const open = page.getByTestId('push-to-customers');
    await expect(open).toBeEnabled({ timeout: 60_000 });
    await open.click();
    const dialog = page.getByRole('dialog', { name: 'Push to customers' });
    await expect(dialog).toBeVisible();
    await expect(dialog.getByLabel('Title')).toHaveValue(p.title.slice(0, 80));
    await expect(dialog.getByLabel('Message')).not.toHaveValue('');
    await expect(dialog.getByText('Sandbox:')).toBeVisible();
    await expect(dialog.getByTestId('push-reach')).toContainText(/Reaches \d/);
    await page.waitForTimeout(900);
    await page.screenshot({ path: `${shots}/product-push-composer-1440-${theme}.png` });

    await dialog.getByRole('button', { name: 'Has ordered' }).click();
    await dialog.getByLabel('Title').fill(`New in: ${p.title}`.slice(0, 80));
    await dialog.getByTestId('push-test').click();
    await expect(page.getByText('Test written to the Push outbox (sandbox)')).toBeVisible();

    await dialog.getByRole('button', { name: 'Everyone' }).click();
    const created = page.waitForResponse((r) => r.url().endsWith(`/admin/products/${p.id}/push`) && r.request().method() === 'POST' && r.status() === 201);
    await dialog.getByTestId('push-send').click();
    const c = await (await created).json();
    await expect(dialog).toBeHidden();
    expect(c.productIds).toEqual([p.id]);
    expect(c.route).toBe(`/p/${p.slug}`);

    const out = djangoShell(
      [
        'from marketing.tasks import send_campaign',
        'from notifications.models import PushOutbox',
        `print("STATS=", send_campaign("${c.id}"))`,
        `print("ROUTES=", sorted(set(PushOutbox.objects.filter(data__campaignId="${c.id}").values_list("deep_link", flat=True))))`,
      ].join('\n'),
    );
    expect(out).toContain(`/p/${p.slug}`);

    await open.click();
    await expect(page.getByTestId('product-pushes')).toBeVisible();
    await expect(page.getByTestId('product-pushes')).toContainText(/delivered · \d+ opened/);
    await page.waitForTimeout(600);
    await page.screenshot({ path: `${shots}/product-push-sent-1440-${theme}.png` });
  });
}

import { join } from 'node:path';
import { expect, test } from '@playwright/test';
import { djangoShell, signInWithSession } from './session';

/**
 * Milestone 5 — Live Operations. Run after `manage.py demo_ops` and one `manage.py simulate_delivery` (a finished
 * job to replay). Stages two problems straight in the database (a long wait → "No rider", a silent rider on the road
 * → "Rider offline"), then checks: route labels render, a label opens the drawer (Order / Client / Rider), Follow,
 * the Problems queue, a replay of a finished job, and that the board never polls.
 */
const shots = join(process.cwd(), '..', '..', 'docs', 'screenshots', 'admin');

test.use({ viewport: { width: 1440, height: 900 } });

test.beforeAll(() => {
  djangoShell(
    [
      'from datetime import timedelta',
      'from django.utils import timezone',
      'from delivery.models import DeliveryJob, Rider',
      'now = timezone.now()',
      'w = DeliveryJob.objects.filter(status="SEARCHING").order_by("created_at").first()',
      'w and DeliveryJob.objects.filter(pk=w.pk).update(searching_since=now - timedelta(minutes=14))',
      'h = DeliveryJob.objects.filter(status__in=["ACCEPTED","STARTED","AT_STORE","PICKED_UP","EN_ROUTE"], rider__isnull=False).first()',
      'h and Rider.objects.filter(pk=h.rider_id).update(last_seen_at=now - timedelta(minutes=6), last_speed_mps=6.4, last_battery=0.17)',
    ].join('\n'),
  );
});

for (const theme of ['light', 'dark'] as const) {
  test(`live operations: labels, drawer, follow, problems, replay (${theme})`, async ({ page, context }) => {
    await signInWithSession(context, theme);
    const boardCalls: string[] = [];
    page.on('request', (r) => {
      if (/\/admin\/dispatch$/.test(new URL(r.url()).pathname)) boardCalls.push(r.url());
    });
    await page.goto('/dispatch');
    await expect(page.getByRole('heading', { name: 'Live operations' })).toBeVisible({ timeout: 60_000 });
    await expect(page.getByTestId('live-status')).toHaveAttribute('data-status', 'live', { timeout: 20_000 });
    const labels = page.locator('[data-route-label]');
    await expect(labels.first()).toBeVisible();
    expect(await labels.count()).toBeGreaterThanOrEqual(2);
    await expect(labels.first()).toContainText(/#RJ-/);
    await page.waitForTimeout(1200);
    await page.screenshot({ path: `${shots}/liveops-board-1440-${theme}.png` });

    // No polling: after the snapshot on connect, an idle board makes no more board requests.
    const settled = boardCalls.length;
    await page.waitForTimeout(12_000);
    expect(boardCalls.length).toBe(settled);

    // A route label opens the drawer on Order.
    const onRoad = page.locator('[data-route-label]', { hasNotText: /To assign|Finding|No rider/ }).first();
    await onRoad.click();
    const drawer = page.getByTestId('live-drawer');
    await expect(drawer).toBeVisible();
    await expect(drawer.getByRole('tab', { name: 'Order', selected: true })).toBeVisible();
    await expect(drawer.getByText('Timeline')).toBeVisible();
    await expect(drawer.getByText('Total', { exact: true })).toBeVisible();
    await page.waitForTimeout(800);
    await page.screenshot({ path: `${shots}/liveops-drawer-order-1440-${theme}.png` });

    await drawer.getByRole('tab', { name: 'Client' }).click();
    await expect(drawer.getByText('Drop-off')).toBeVisible();
    await expect(drawer.getByRole('button', { name: /Phone call/ })).toBeVisible();
    await page.waitForTimeout(400);
    await page.screenshot({ path: `${shots}/liveops-drawer-client-1440-${theme}.png` });

    await drawer.getByRole('tab', { name: 'Rider' }).click();
    await expect(drawer.getByText('Battery')).toBeVisible();
    await drawer.getByRole('button', { name: 'Follow' }).click();
    await expect(page.getByRole('button', { name: 'Stop following' })).toBeVisible();
    await expect(drawer.getByRole('button', { name: 'Following' })).toHaveAttribute('aria-pressed', 'true');
    await page.waitForTimeout(900);
    await page.screenshot({ path: `${shots}/liveops-drawer-rider-follow-1440-${theme}.png` });
    await page.getByRole('button', { name: 'Stop following' }).click();
    await drawer.getByRole('button', { name: 'Close' }).click();
    await expect(drawer).toBeHidden();

    // Problems queue.
    await page.getByRole('tab', { name: /Problems/ }).click();
    await expect(page.getByText('No rider', { exact: true }).first()).toBeVisible();
    await expect(page.getByText('Rider offline', { exact: true }).first()).toBeVisible();
    await page.waitForTimeout(500);
    await page.screenshot({ path: `${shots}/liveops-problems-1440-${theme}.png` });

    // Replay a finished job.
    await page.getByRole('tab', { name: 'Done today' }).click();
    // The leaving queue's cards animate out first; pick from the finished list itself.
    await page.getByTestId('finished-list').getByRole('button', { name: /RJ-/ }).first().click();
    const bar = page.getByTestId('replay-bar');
    await expect(bar).toBeVisible();
    const slider = bar.getByRole('slider', { name: 'Replay position' });
    await expect(slider).toBeVisible();
    await page.waitForTimeout(1500);
    await page.screenshot({ path: `${shots}/liveops-replay-1440-${theme}.png` });
  });
}

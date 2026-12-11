import { join } from 'node:path';
import { expect, test } from '@playwright/test';
import { djangoShell, signInWithSession } from './session';

/**
 * Milestone 6 — the 3-party order chat in admin. Run after `manage.py demo_ops` (a job on the road). Seeds a
 * customer message and a rider's location pin in that order's chat, then: Live operations → the job → Chat shows
 * role labels (Customer / Rider), the pin card and the trip's events; reading doesn't join; Join posts
 * "… from Room Of Jeans joined" and a staff message goes out live. The order page shows the same thread.
 */
const shots = join(process.cwd(), '..', '..', 'docs', 'screenshots', 'admin');

test.use({ viewport: { width: 1440, height: 900 } });

let number = '';
let orderId = '';

test.beforeEach(() => {
  const out = djangoShell(
    [
      'from delivery.models import DeliveryJob',
      'from notifications import order_chat',
      'from notifications.models import ChatMessage',
      'from notifications.views import _post_message',
      'j = DeliveryJob.objects.filter(status__in=["EN_ROUTE","PICKED_UP","STARTED","ACCEPTED"], rider__isnull=False).select_related("order", "rider__user").order_by("-accepted_at").first()',
      't = order_chat.thread_for_order(j.order, j.rider)',
      // Fresh scene each run: keep the trip events, drop earlier chatter and joins.
      'ChatMessage.objects.filter(thread=t).exclude(kind="event", data__event__in=["assigned","started","arrived"]).delete()',
      'ChatMessage.objects.filter(thread=t, kind="event", data__event="assigned").exists() or order_chat.system_event(t, "assigned", rider=j.rider.user.name.split(" ")[0])',
      't.assigned_to = None; t.save(update_fields=["assigned_to"])',
      '_post_message(t, "customer", body="Gate is blue, I am on the second floor", user=j.order.user)',
      '_post_message(t, "rider", body="", user=j.rider.user, location={"lat": j.dropoff.y + 0.0004, "lng": j.dropoff.x, "label": "Waiting at the main gate"})',
      'print("ORDER=" + j.order.number + "|" + str(j.order_id))',
    ].join('\n'),
  );
  const m = /ORDER=(\S+)\|(\S+)/.exec(out);
  if (!m) throw new Error(`No job on the road:\n${out}`);
  number = m[1]!;
  orderId = m[2]!;
});

for (const theme of ['light', 'dark'] as const) {
  test(`order chat in live operations and on the order page (${theme})`, async ({ page, context }) => {
    test.skip(theme === 'dark' && process.env.CHAT_SHOTS_LIGHT_ONLY === '1');
    await signInWithSession(context, theme);
    await page.goto('/dispatch');
    await expect(page.getByTestId('live-status')).toHaveAttribute('data-status', 'live', { timeout: 60_000 });
    await page.locator('[data-route-label]', { hasText: number }).first().click();
    const drawer = page.getByTestId('live-drawer');
    await drawer.getByRole('tab', { name: 'Chat' }).click();
    const chat = drawer.getByTestId('order-chat');
    await expect(chat.getByText('Gate is blue, I am on the second floor')).toBeVisible();
    await expect(chat.locator('[data-role="customer"]').first()).toBeVisible();
    await expect(chat.locator('[data-role="rider"]').first()).toBeVisible();
    await expect(chat.getByTestId('location-card')).toContainText('Waiting at the main gate');
    await expect(chat.locator('[data-event="assigned"]')).toBeVisible();
    // Reading doesn't join: the composer waits behind Join.
    await expect(chat.getByRole('textbox', { name: 'Message' })).toHaveCount(0);
    await page.waitForTimeout(600);
    await page.screenshot({ path: `${shots}/chat-liveops-1440-${theme}.png` });

    await chat.getByRole('button', { name: 'Join chat' }).click();
    await expect(chat.locator('[data-event="joined"]')).toBeVisible();
    await expect(chat.locator('[data-role="staff"]').first()).toBeVisible();
    const box = chat.getByRole('textbox', { name: 'Message' });
    await box.fill(`On it — ${theme}`);
    await box.press('Enter');
    await expect(chat.getByText(`On it — ${theme}`)).toBeVisible();
    await expect(chat.getByLabel('Sending')).toHaveCount(0, { timeout: 10_000 });
    await page.waitForTimeout(600);
    await page.screenshot({ path: `${shots}/chat-liveops-joined-1440-${theme}.png` });

    await page.goto(`/orders/${orderId}`);
    const onOrder = page.getByTestId('order-chat');
    await onOrder.scrollIntoViewIfNeeded();
    await expect(onOrder.getByText(`On it — ${theme}`)).toBeVisible({ timeout: 30_000 });
    await page.waitForTimeout(500);
    await onOrder.screenshot({ path: `${shots}/chat-order-page-${theme}.png` });
  });
}

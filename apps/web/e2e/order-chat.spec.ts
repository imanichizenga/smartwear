import { execFileSync } from 'node:child_process';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, test } from '@playwright/test';

/**
 * Milestone 6 — the order's 3-party chat on the web, as the customer. Run after `manage.py demo_ops` (a job on the
 * road) with the API under ASGI and web `next dev` on WEB_URL. Seeds the order chat (trip events, the rider's pin,
 * a Room Of Jeans join), then checks role labels, event lines and the pin card, sends a quick reply, and watches a
 * staff message arrive live over the socket (no reload).
 */
const here = dirname(fileURLToPath(import.meta.url));
const API_DIR = resolve(here, '../../api');
const shots = join(here, '..', '..', '..', 'docs', 'screenshots', 'web');

function shell(code: string): string {
  return execFileSync('uv', ['run', 'python', 'manage.py', 'shell', '-c', code], { cwd: API_DIR, env: { ...process.env, NODE_ENV: 'development' }, encoding: 'utf8' });
}

type Seed = { threadId: string; rider: string; customer: { accessToken: string; refreshToken: string; sessionId: string; user: Record<string, string> } };

function seed(): Seed {
  const out = shell(
    [
      'import json',
      'from accounts.models import AdminUser',
      'from accounts.tokens import start_session',
      'from delivery.models import DeliveryJob',
      'from notifications import order_chat',
      'from notifications.models import ChatMessage',
      'from notifications.views import _post_message',
      'j = DeliveryJob.objects.filter(status__in=["EN_ROUTE","PICKED_UP","STARTED","ACCEPTED"], rider__isnull=False).select_related("order__user", "rider__user").order_by("-accepted_at").first()',
      't = order_chat.thread_for_order(j.order, j.rider)',
      'ChatMessage.objects.filter(thread=t).exclude(kind="event", data__event__in=["assigned","started"]).delete()',
      'ChatMessage.objects.filter(thread=t, kind="event", data__event="assigned").exists() or order_chat.system_event(t, "assigned", rider=j.rider.user.name.split(" ")[0])',
      '_post_message(t, "rider", body="Hi, I am 5 minutes away", user=j.rider.user)',
      '_post_message(t, "rider", body="", user=j.rider.user, location={"lat": j.dropoff.y + 0.0004, "lng": j.dropoff.x, "label": "Waiting at the main gate"})',
      'a = AdminUser.objects.filter(is_active=True, role__key="SUPER_ADMIN").order_by("created_at").first()',
      'order_chat.join(t, a)',
      'R = type("R", (), {"headers": {"User-Agent": "playwright"}, "META": {"REMOTE_ADDR": "127.0.0.1"}, "device_id": "pw-web"})',
      'tok = start_session(j.order.user, R(), device_id="pw-web", app="customer")',
      'u = j.order.user',
      'print("SEED=" + json.dumps({"threadId": str(t.id), "rider": j.rider.user.name.split(" ")[0], "customer": {"accessToken": tok["accessToken"], "refreshToken": tok["refreshToken"], "sessionId": str(tok.get("sessionId") or ""), "user": {"id": str(u.id), "name": u.name or "", "phone": u.phone or ""}}}))',
    ].join('\n'),
  );
  const m = /SEED=(\{.*\})/.exec(out);
  if (!m) throw new Error(`No job on the road:\n${out}`);
  return JSON.parse(m[1]!) as Seed;
}

test.use({ viewport: { width: 390, height: 844 } });

for (const theme of ['light', 'dark'] as const) {
  test(`order chat on the web: roles, events, pin, quick reply, live staff message (${theme})`, async ({ page, context }) => {
    const s = seed();
    await context.addInitScript(
      ({ c, theme }) => {
        localStorage.setItem('sw.access', c.accessToken);
        localStorage.setItem('sw.refresh', c.refreshToken);
        localStorage.setItem('sw.sid', c.sessionId);
        localStorage.setItem('sw.user', JSON.stringify(c.user));
        localStorage.setItem('sw.theme', theme);
        for (const k of ['sw.welcomed', 'sw.categoriesHintSeen', 'sw.categoriesOpened', 'sw.heroPeeked']) localStorage.setItem(k, '1');
      },
      { c: s.customer, theme },
    );
    await page.goto(`/chat/${s.threadId}?title=${encodeURIComponent(s.rider)}`);
    await expect(page.getByText('Hi, I am 5 minutes away')).toBeVisible({ timeout: 60_000 });
    await expect(page.locator('[data-role="rider"]').first()).toBeVisible();
    await expect(page.locator('[data-event="assigned"]')).toBeVisible();
    await expect(page.locator('[data-event="joined"]')).toBeVisible();
    await expect(page.getByTestId('location-card')).toContainText('Waiting at the main gate');

    await page.getByRole('button', { name: 'Coming down' }).click();
    await expect(page.locator('main').getByText('Coming down', { exact: true }).last()).toBeVisible();

    // Room Of Jeans writes from the admin: it appears live, gold-labelled, without a reload.
    shell(
      [
        'from accounts.models import AdminUser',
        'from notifications.models import ChatThread',
        'from notifications.views import _post_message',
        `t = ChatThread.objects.get(id="${s.threadId}")`,
        'a = AdminUser.objects.filter(is_active=True, role__key="SUPER_ADMIN").order_by("created_at").first()',
        `_post_message(t, "staff", body="We told the gate you are coming (${theme})", admin=a)`,
      ].join('\n'),
    );
    await expect(page.getByText(`We told the gate you are coming (${theme})`)).toBeVisible({ timeout: 15_000 });
    await expect(page.locator('[data-role="staff"]').first()).toBeVisible();
    await page.waitForTimeout(600);
    await page.screenshot({ path: `${shots}/order-chat-390-${theme}.png` });
  });
}

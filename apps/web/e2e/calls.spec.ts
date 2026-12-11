import { execFileSync } from 'node:child_process';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, test } from '@playwright/test';

/**
 * Milestone 7 — calls on the web tracking page, as the customer. Run after `manage.py demo_ops` with the API under
 * ASGI and web `next dev` on WEB_URL. Switches in-app calls on (LiveKit with an unreachable URL — no media needed),
 * then: the rider rings the customer (started server-side) → the call panel rings in the browser → Decline; the
 * tracking card's call button offers "Call in app / Phone call"; "Phone call" is logged on the order.
 */
const here = dirname(fileURLToPath(import.meta.url));
const API_DIR = resolve(here, '../../api');
const shots = join(here, '..', '..', '..', 'docs', 'screenshots', 'web');

function shell(code: string): string {
  return execFileSync('uv', ['run', 'python', 'manage.py', 'shell', '-c', code], { cwd: API_DIR, env: { ...process.env, NODE_ENV: 'development' }, encoding: 'utf8' });
}

const ACTIVE = 'DeliveryJob.objects.filter(status__in=["EN_ROUTE","PICKED_UP","STARTED","ACCEPTED"], rider__isnull=False).select_related("order__user", "rider__user").order_by("-accepted_at").first()';

const setCalls = (provider: 'disabled' | 'livekit') =>
  shell(['from core import settings_service', `settings_service.update("calls", {"provider": "${provider}", "apiUrl": "wss://127.0.0.1:9", "apiKey": "APIe2e", "apiSecret": "e2e-secret-e2e-secret-e2e-secret-00"})`].join('\n'));

type Seed = { orderId: string; customer: { accessToken: string; refreshToken: string; sessionId: string; user: Record<string, string> } };

function seed(): Seed {
  const out = shell(
    [
      'import json',
      'from accounts.tokens import start_session',
      'from delivery.models import DeliveryJob',
      `j = ${ACTIVE}`,
      'R = type("R", (), {"headers": {"User-Agent": "playwright"}, "META": {"REMOTE_ADDR": "127.0.0.1"}, "device_id": "pw-web"})',
      'tok = start_session(j.order.user, R(), device_id="pw-web", app="customer")',
      'u = j.order.user',
      'print("SEED=" + json.dumps({"orderId": str(j.order.id), "customer": {"accessToken": tok["accessToken"], "refreshToken": tok["refreshToken"], "sessionId": str(tok.get("sessionId") or ""), "user": {"id": str(u.id), "name": u.name or "", "phone": u.phone or ""}}}))',
    ].join('\n'),
  );
  const m = /SEED=(\{.*\})/.exec(out);
  if (!m) throw new Error(`No job on the road:\n${out}`);
  return JSON.parse(m[1]!) as Seed;
}

test.use({ viewport: { width: 390, height: 844 }, permissions: ['microphone'] });
test.afterAll(() => setCalls('disabled'));

for (const theme of ['light', 'dark'] as const) {
  test(`calls on the web: incoming from the rider, call choice, phone call logged (${theme})`, async ({ page, context }) => {
    test.setTimeout(120_000);
    setCalls('livekit');
    const s = seed();
    await context.addInitScript(
      ({ c, theme }) => {
        localStorage.setItem('sw.access', c.accessToken);
        localStorage.setItem('sw.refresh', c.refreshToken);
        localStorage.setItem('sw.sid', c.sessionId);
        localStorage.setItem('sw.user', JSON.stringify(c.user));
        localStorage.setItem('sw.theme', theme);
        localStorage.removeItem('sw.config');
        for (const k of ['sw.welcomed', 'sw.categoriesHintSeen', 'sw.categoriesOpened', 'sw.heroPeeked']) localStorage.setItem(k, '1');
      },
      { c: s.customer, theme },
    );
    await page.goto(`/orders/${s.orderId}/track`);
    const callBtn = page.getByTestId('track-call').first();
    await expect(callBtn).toBeVisible({ timeout: 60_000 });
    await page.waitForTimeout(1500); // the socket connects

    // ---- the rider rings the customer → the panel rings here.
    shell(['from delivery.models import DeliveryJob', 'from notifications import calls', `j = ${ACTIVE}`, 'P = type("P", (), {"kind": "rider", "user": j.rider.user, "admin": None})', 'calls.start(P(), j.order, "customer")'].join('\n'));
    const panel = page.getByTestId('call-panel');
    await expect(panel).toBeVisible({ timeout: 15_000 });
    await expect(panel.getByTestId('call-status')).toHaveText('Incoming call');
    await expect(panel.locator('[data-role="rider"]')).toHaveText('Rider');
    await page.waitForTimeout(900);
    await page.screenshot({ path: `${shots}/calls-incoming-390-${theme}.png` });
    await panel.getByRole('button', { name: 'Decline' }).click();
    await expect(panel).toBeHidden();

    // ---- the call button offers in-app or phone; "Phone call" is logged and returns the number.
    await callBtn.click();
    await expect(page.getByTestId('call-option-app')).toBeVisible();
    await page.waitForTimeout(500);
    await page.screenshot({ path: `${shots}/calls-options-390-${theme}.png` });
    const logged = page.waitForResponse((r) => r.url().includes('/v1/calls') && r.request().method() === 'POST');
    await page.getByTestId('call-option-phone').click();
    const native = await (await logged).json();
    expect(native.mode).toBe('native');
    expect(native.other.role).toBe('rider');
  });
}

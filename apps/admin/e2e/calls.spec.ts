import { join } from 'node:path';
import { expect, test, type Page } from '@playwright/test';
import { djangoShell, signInWithSession } from './session';

/**
 * Milestone 7 — calls from Live Operations. Needs the live stack (uvicorn ASGI + Redis) and a rider on the road
 * (`manage.py demo_ops`). Checks:
 *  - calls disabled: the drawer offers only "Phone call", and pressing it logs a native call on the order;
 *  - calls on (LiveKit with an unreachable URL): "Call in app" rings, can't connect, and offers the phone call;
 *  - an incoming call from the rider (started server-side) rings this browser; Decline ends it.
 */
const shots = join(process.cwd(), '..', '..', 'docs', 'screenshots', 'admin');

test.use({ viewport: { width: 1440, height: 900 }, permissions: ['microphone'] });

const setCalls = (provider: 'disabled' | 'livekit') =>
  djangoShell(
    [
      'from core import settings_service',
      `settings_service.update("calls", {"provider": "${provider}", "apiUrl": "wss://127.0.0.1:9", "apiKey": "APIe2e", "apiSecret": "e2e-secret-e2e-secret-e2e-secret-00"})`,
    ].join('\n'),
  );

test.afterAll(() => setCalls('disabled'));

async function openActiveJob(page: Page) {
  await page.goto('/dispatch');
  await expect(page.getByRole('heading', { name: 'Live operations' })).toBeVisible({ timeout: 60_000 });
  await expect(page.getByTestId('live-status')).toHaveAttribute('data-status', 'live', { timeout: 20_000 });
  const onRoad = page.locator('[data-route-label]', { hasNotText: /To assign|Finding|No rider/ }).first();
  await onRoad.click();
  const drawer = page.getByTestId('live-drawer');
  await expect(drawer).toBeVisible();
  return drawer;
}

for (const theme of ['light', 'dark'] as const) {
  test(`calls: native fallback, in-app failure, incoming (${theme})`, async ({ page, context }) => {
    test.setTimeout(120_000);
    setCalls('disabled');
    await signInWithSession(context, theme);
    const drawer = await openActiveJob(page);

    // ---- calls disabled → only "Phone call"; it is logged on the order and hands back the number.
    await drawer.getByRole('tab', { name: 'Client' }).click();
    await expect(drawer.getByTestId('call-in-app-customer')).toHaveCount(0);
    const logged = page.waitForResponse((r) => r.url().endsWith('/api/v1/calls') && r.request().method() === 'POST');
    await drawer.getByTestId('call-phone-customer').click();
    const native = await (await logged).json();
    expect(native.mode).toBe('native');
    expect(native.tel).toMatch(/^\+255/);
    await page.waitForTimeout(300);
    await page.screenshot({ path: `${shots}/calls-drawer-client-disabled-1440-${theme}.png` });

    // ---- calls on → "Call in app" rings; LiveKit is unreachable → "Couldn't connect" + "Use a phone call instead".
    setCalls('livekit');
    await page.reload();
    const d2 = await openActiveJob(page);
    await d2.getByRole('tab', { name: 'Client' }).click();
    await expect(d2.getByTestId('call-in-app-customer')).toBeVisible({ timeout: 15_000 });
    await page.screenshot({ path: `${shots}/calls-drawer-client-1440-${theme}.png` });
    await d2.getByTestId('call-in-app-customer').click();
    const panel = page.getByTestId('call-panel');
    await expect(panel).toBeVisible();
    await expect(panel.getByTestId('call-status')).toHaveText(/Calling…|Ringing…|Couldn’t connect the call/);
    await expect(panel.getByTestId('call-status')).toHaveText('Couldn’t connect the call', { timeout: 30_000 });
    await expect(panel.getByRole('button', { name: 'Use a phone call instead' })).toBeVisible();
    await page.screenshot({ path: `${shots}/calls-panel-failed-1440-${theme}.png` });
    await panel.getByRole('button', { name: 'Close' }).last().click();
    await expect(panel).toBeHidden();

    // ---- the rider rings Room Of Jeans → this browser rings (on the dispatch room).
    djangoShell(
      [
        'from delivery.models import DeliveryJob',
        'from notifications import calls',
        'j = DeliveryJob.objects.filter(status__in=["ACCEPTED","STARTED","AT_STORE","PICKED_UP","EN_ROUTE"], rider__isnull=False).select_related("order", "rider__user").first()',
        'P = type("P", (), {"kind": "rider", "user": j.rider.user, "admin": None})',
        'calls.start(P(), j.order, "staff")',
      ].join('\n'),
    );
    await expect(panel).toBeVisible({ timeout: 15_000 });
    await expect(panel.getByTestId('call-status')).toHaveText('Incoming call');
    await expect(panel.locator('[data-role="rider"]')).toHaveText('Rider');
    await page.waitForTimeout(900);
    await page.screenshot({ path: `${shots}/calls-panel-incoming-1440-${theme}.png` });
    await panel.getByRole('button', { name: 'Decline' }).click();
    await expect(panel).toBeHidden();
  });
}

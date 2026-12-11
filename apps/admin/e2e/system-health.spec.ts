import { join } from 'node:path';
import { expect, test } from '@playwright/test';
import { djangoShell, signInWithSession } from './session';

/**
 * M10 §4 — Admin → System health: live component state, uptime and integration results, open alerts with
 * "I'm on it", and the alert history. Settings → Monitoring holds Sentry DSNs, recipients, SMTP and thresholds.
 */
const shots = join(process.cwd(), '..', '..', 'docs', 'screenshots', 'admin');

test.use({ viewport: { width: 1440, height: 1100 } });

function seed() {
  djangoShell(
    [
      'import json',
      'from datetime import timedelta',
      'from django.utils import timezone',
      'from core import settings_service',
      'from monitoring import metrics',
      'from monitoring.models import Alert',
      'Alert.objects.all().delete()',
      'settings_service.update("monitoring", {"enabled": True, "environment": "production", "apiDsn": "https://k@o1.ingest.de.sentry.io/11", "clientDsns": {"web": "https://k@o1.ingest.de.sentry.io/12", "admin": "https://k@o1.ingest.de.sentry.io/13", "rider": "https://k@o1.ingest.de.sentry.io/15"}, "alertEmails": ["owner@roomofjeans.co.tz"], "alertPhones": ["+255754000111"], "lastBackupAt": (timezone.now() - timedelta(hours=5)).isoformat()})',
      'metrics.beat()',
      'r = settings_service.redis_client()',
      'now = timezone.now().isoformat()',
      'r.set("sw:mon:uptime", json.dumps({"web": {"title": "Shop website", "url": "https://roomofjeans.co.tz/", "ok": True, "message": "HTTP 200 in 182 ms", "ms": 182, "checkedAt": now}, "api": {"title": "API", "url": "https://api.roomofjeans.co.tz/readyz", "ok": True, "message": "HTTP 200 in 41 ms", "ms": 41, "checkedAt": now}, "ws": {"title": "Live updates (WebSocket)", "url": "wss://api.roomofjeans.co.tz/realtime/", "ok": True, "message": "Handshake OK in 63 ms", "ms": 63, "checkedAt": now}, "admin": {"title": "Admin sign-in", "url": "https://admin.roomofjeans.co.tz/login", "ok": True, "message": "HTTP 200 in 205 ms", "ms": 205, "checkedAt": now}}))',
      'r.set("sw:mon:integrations", json.dumps({"beem": {"title": "SMS (Beem)", "ok": False, "message": "SMS balance is zero: OTP codes can\'t be sent. Top up Beem.", "checkedAt": now}, "snippe": {"title": "Payments (Snippe)", "ok": True, "message": "Balance check OK", "checkedAt": now}, "s3": {"title": "Storage (S3)", "ok": True, "message": "Bucket reachable", "checkedAt": now}, "maps": {"title": "Maps (Google)", "ok": True, "message": "Geocoding OK", "checkedAt": now}, "push": {"title": "Push (Firebase)", "ok": True, "message": "Service account and FCM API OK", "checkedAt": now}}))',
      'ago = lambda m: timezone.now() - timedelta(minutes=m)',
      'a = Alert.objects.create(key="integration:beem", kind="integration", severity="critical", title="SMS (Beem) is failing", detail="SMS balance is zero: OTP codes can\'t be sent. Top up Beem.", occurrences=4, notified_at=ago(18))',
      'Alert.objects.filter(id=a.id).update(opened_at=ago(18), last_seen_at=ago(1))',
      'b = Alert.objects.create(key="queue:media", kind="queue", severity="warning", title="236 jobs waiting in the media queue", detail="More than 200 jobs are waiting. Add workers or look for a job that keeps failing.", occurrences=7, notified_at=ago(9))',
      'Alert.objects.filter(id=b.id).update(opened_at=ago(9), last_seen_at=ago(1))',
      'c = Alert.objects.create(key="scheduler", kind="scheduler", severity="critical", title="Scheduled jobs stopped", detail="No heartbeat for 6 min. Celery beat (or every worker) has stopped.", status="resolved", occurrences=6, resolved_at=ago(60 * 26 - 7))',
      'Alert.objects.filter(id=c.id).update(opened_at=ago(60 * 26), last_seen_at=ago(60 * 26 - 8))',
      'd = Alert.objects.create(key="riders_silent", kind="riders", severity="warning", title="1 rider on a delivery sent no location for 2+ min", detail="Juma Mwakyusa (RJ-10482). Their phone may be off, offline, or location was switched off.", status="resolved", occurrences=3, resolved_at=ago(60 * 50))',
      'Alert.objects.filter(id=d.id).update(opened_at=ago(60 * 50 + 4), last_seen_at=ago(60 * 50 + 1))',
    ].join('\n'),
  );
}

function reset() {
  djangoShell(['from core import settings_service', 'from monitoring.models import Alert', 'Alert.objects.all().delete()', 'settings_service.update("monitoring", {"enabled": False, "apiDsn": "", "clientDsns": {"web": "", "admin": "", "mobile": "", "rider": ""}, "alertEmails": [], "alertPhones": [], "lastBackupAt": ""})'].join('\n'));
}

test.afterAll(reset);

for (const theme of ['light', 'dark'] as const) {
  test(`system health: components, uptime, integrations, alerts (${theme})`, async ({ page, context }) => {
    test.setTimeout(120_000);
    seed();
    await signInWithSession(context, theme);
    await page.goto('/system');
    const summary = page.getByTestId('system-summary');
    await expect(summary).toContainText('1 critical problem', { timeout: 60_000 });
    const open = page.getByTestId('open-alerts');
    await expect(open).toContainText('SMS (Beem) is failing');
    await expect(open).toContainText('236 jobs waiting in the media queue');
    await expect(page.getByText('Handshake OK in 63 ms')).toBeVisible();
    await expect(page.getByText('Scheduled jobs (Celery beat + workers)')).toBeVisible();
    await page.waitForTimeout(400);
    await page.screenshot({ path: `${shots}/system-health-1440-${theme}.png`, fullPage: true });

    if (theme === 'light') {
      // "I'm on it" stops the reminders and names who took it.
      await open.getByTestId('alert-queue:media').getByRole('button', { name: /on it/ }).click();
      await expect(open.getByTestId('alert-queue:media')).toContainText('is on it');
      // History keeps resolved alerts.
      await page.getByRole('tab', { name: 'Resolved' }).click();
      await expect(page.getByText('Scheduled jobs stopped')).toBeVisible();
      await expect(page.getByText('Scheduled jobs stopped')).toHaveCount(1);
    }
  });
}

test('settings → monitoring: Sentry, recipients, SMTP, thresholds', async ({ page, context }) => {
  test.setTimeout(120_000);
  seed();
  await signInWithSession(context, 'light');
  await page.goto('/settings/monitoring');
  await expect(page.getByRole('heading', { name: 'Monitoring & alerts' })).toBeVisible({ timeout: 60_000 });
  await expect(page.getByRole('heading', { name: 'Error tracking (Sentry)' })).toBeVisible();
  await expect(page.getByLabel('Alert emails')).toHaveValue('owner@roomofjeans.co.tz');
  await page.waitForTimeout(400);
  await page.screenshot({ path: `${shots}/settings-monitoring-1440-light.png`, fullPage: true });
});

test('system health on a phone', async ({ page, context }) => {
  test.setTimeout(120_000);
  seed();
  await page.setViewportSize({ width: 390, height: 844 });
  await signInWithSession(context, 'light');
  await page.goto('/system');
  await expect(page.getByTestId('system-summary')).toContainText('critical', { timeout: 60_000 });
  await page.waitForTimeout(400);
  await page.screenshot({ path: `${shots}/system-health-390-light.png`, fullPage: true });
});

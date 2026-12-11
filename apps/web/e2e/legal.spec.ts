import { execFileSync } from 'node:child_process';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, test } from '@playwright/test';

/**
 * M10 §2 — public legal pages (drafts, both languages, indexable, printable), the public /account/delete flow
 * (phone → code → deleted, against the real API), the sign-in consent line, and the "We've updated our terms"
 * sheet. Needs the dev stack (API on :4000 with DATABASE_URL, web `next dev` on WEB_URL).
 */
const here = dirname(fileURLToPath(import.meta.url));
const API_DIR = resolve(here, '../../api');
const shots = join(here, '..', '..', '..', 'docs', 'screenshots', 'web');

function shell(code: string): string {
  return execFileSync('uv', ['run', 'python', 'manage.py', 'shell', '-c', code], { cwd: API_DIR, env: { ...process.env, NODE_ENV: 'development' }, encoding: 'utf8' });
}

/** A customer (fresh each run) with a session; optionally a delete_account code "123456" waiting for them. */
function customer(phone: string, withCode = false) {
  const out = shell(
    [
      'import json',
      'from datetime import timedelta',
      'from django.utils import timezone',
      'from accounts.models import AuthIdentity, OtpChallenge, User',
      'from accounts.otp import _hasher',
      'from accounts.tokens import start_session',
      `AuthIdentity.objects.filter(provider="phone", subject="${phone}").delete()`,
      `User.objects.filter(phone="${phone}").update(phone=None, deleted_at=timezone.now())`,
      `u = User.objects.create(phone="${phone}", name="Zawadi Legal")`,
      'AuthIdentity.objects.create(user=u, provider="phone", subject=u.phone)',
      withCode ? `OtpChallenge.objects.create(phone="${phone}", purpose="delete_account", mode="beem_sms", attempts=0, max_attempts=5, expires_at=timezone.now() + timedelta(minutes=5), code_hash=_hasher.hash("123456"))` : 'pass',
      'R = type("R", (), {"headers": {"User-Agent": "playwright"}, "META": {"REMOTE_ADDR": "127.0.0.1"}, "device_id": "pw-legal"})',
      'tok = start_session(u, R(), device_id="pw-legal", app="customer")',
      'print("C=" + json.dumps({"id": str(u.id), "accessToken": tok["accessToken"], "refreshToken": tok["refreshToken"], "sessionId": str(tok.get("sessionId") or ""), "user": {"id": str(u.id), "name": u.name, "phone": u.phone}}))',
    ].join('\n'),
  );
  return JSON.parse(/C=(\{.*\})/.exec(out)![1]!) as { id: string; accessToken: string; refreshToken: string; sessionId: string; user: Record<string, string> };
}

const prime = (theme: string, locale = 'en') =>
  ({ theme, locale, keys: ['sw.welcomed', 'sw.categoriesHintSeen', 'sw.categoriesOpened', 'sw.heroPeeked'] });

for (const theme of ['light', 'dark'] as const) {
  test(`legal pages: privacy and terms, English and Swahili, draft notice (${theme})`, async ({ page, context }) => {
    await context.addInitScript(({ theme, keys }) => {
      localStorage.setItem('sw.theme', theme);
      for (const k of keys) localStorage.setItem(k, '1');
    }, prime(theme));
    for (const [w, h] of [[1280, 900], [390, 844]] as const) {
      await page.setViewportSize({ width: w, height: h });
      await page.goto('/legal/privacy?lang=en');
      await expect(page.getByRole('heading', { level: 1, name: 'Privacy Policy' })).toBeVisible({ timeout: 60_000 });
      await expect(page.getByRole('note')).toContainText('Draft — have this reviewed by a lawyer in Tanzania before launch.');
      await expect(page.getByText('Personal Data Protection Act, 2022')).toBeVisible();
      await expect(page.getByRole('heading', { level: 2, name: 'What we collect and why' })).toBeVisible();
      await page.waitForTimeout(400);
      await page.screenshot({ path: `${shots}/legal-privacy-${w}-${theme}.png`, fullPage: w === 390 ? false : false });
    }
    await page.setViewportSize({ width: 390, height: 844 });
    await page.getByRole('button', { name: 'Kiswahili' }).click();
    await expect(page.getByRole('heading', { level: 1, name: 'Sera ya Faragha' })).toBeVisible();
    await expect(page.getByRole('note')).toContainText('Rasimu');
    await page.waitForTimeout(300);
    await page.screenshot({ path: `${shots}/legal-privacy-sw-390-${theme}.png` });
    // The other documents are linked from every page, and robots may index them.
    await page.goto('/legal/terms');
    await expect(page.getByRole('heading', { level: 1, name: 'Terms of Service' })).toBeVisible();
    await expect(page.locator('meta[name="robots"]')).toHaveAttribute('content', /index, follow/);
    await expect(page.getByRole('navigation', { name: 'More legal documents' }).getByRole('link', { name: 'Delivery and returns' })).toBeVisible();
    await page.emulateMedia({ media: 'print' });
    await expect(page.getByRole('button', { name: 'Print' })).toBeHidden();
    await page.emulateMedia({ media: 'screen' });
  });
}

test('public account deletion: phone → code → deleted', async ({ page, context }) => {
  const phone = '+255719800401';
  const c = customer(phone, true);
  await context.addInitScript(({ keys }) => keys.forEach((k) => localStorage.setItem(k, '1')), prime('light'));
  // The SMS is the only step stubbed (no Beem keys in dev): the challenge with code 123456 is already in the DB.
  await page.route('**/v1/account/delete/request', (r) => r.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ phone, codeLength: 6, resendInSeconds: 30 }) }));
  for (const [w, h] of [[1280, 900], [390, 844]] as const) {
    await page.setViewportSize({ width: w, height: h });
    await page.goto('/account/delete');
    await expect(page.getByRole('heading', { level: 1, name: 'Delete your account' })).toBeVisible({ timeout: 60_000 });
    await expect(page.getByText('What we keep, and for how long')).toBeVisible();
    await page.screenshot({ path: `${shots}/account-delete-${w}-light.png` });
  }
  await page.getByTestId('delete-phone').fill('719 800 401');
  await page.getByRole('button', { name: 'Send code' }).click();
  await expect(page.getByText('Enter the code')).toBeVisible();
  await page.locator('input[autocomplete="one-time-code"], input[inputmode="numeric"]').first().focus();
  await page.keyboard.type('123456');
  await page.screenshot({ path: `${shots}/account-delete-code-390-light.png` });
  await page.getByRole('button', { name: 'Delete my account' }).click();
  await expect(page.getByTestId('delete-done')).toContainText('Your account is deleted');
  await page.screenshot({ path: `${shots}/account-delete-done-390-light.png` });
  const out = shell(`from accounts.models import User\nu = User.objects.get(id="${c.id}")\nprint("DEL=", u.deleted_at is not None, u.phone)`);
  expect(out).toContain('DEL= True None');
});

test('sign-in shows the consent line; a new Terms version asks again on the next visit', async ({ page, context }) => {
  await context.addInitScript(({ keys }) => keys.forEach((k) => localStorage.setItem(k, '1')), prime('light'));
  await page.setViewportSize({ width: 390, height: 844 });
  await page.goto('/auth/phone');
  await expect(page.getByText(/By continuing you agree to the Terms of Service and Privacy Policy/)).toBeVisible({ timeout: 60_000 });
  await expect(page.getByRole('link', { name: 'Privacy Policy' })).toHaveAttribute('href', '/legal/privacy');

  const c = customer('+255719800402');
  shell(`from legal import documents\nfrom accounts.models import User\ndocuments.accept(User.objects.get(id="${c.id}"), "web")`);
  shell('from core import settings_service\nv = settings_service.get("legal").termsOfService.version\nsettings_service.update("legal", {"termsOfService": {"version": v + 1, "updatedAt": "2027-01-15"}})');
  try {
    await context.addInitScript((c) => {
      localStorage.setItem('sw.access', c.accessToken);
      localStorage.setItem('sw.refresh', c.refreshToken);
      localStorage.setItem('sw.sid', c.sessionId);
      localStorage.setItem('sw.user', JSON.stringify(c.user));
    }, c);
    await page.goto('/profile');
    const sheet = page.getByTestId('terms-sheet');
    await expect(sheet).toBeVisible({ timeout: 60_000 });
    await expect(sheet).toContainText("We've updated our terms");
    await expect(sheet).toContainText('Terms of Service');
    await expect(sheet).not.toContainText('Privacy Policy'); // already accepted, unchanged
    await page.waitForTimeout(500);
    await page.screenshot({ path: `${shots}/legal-updated-sheet-390-light.png` });
    await sheet.getByRole('button', { name: 'Agree' }).click();
    await expect(sheet).toBeHidden();
    expect(shell(`from legal.models import LegalAcceptance\nprint("N=", LegalAcceptance.objects.filter(user_id="${c.id}", document="termsOfService").count())`)).toContain('N= 2');
  } finally {
    shell('from core import settings_service\nv = settings_service.get("legal").termsOfService.version\nsettings_service.update("legal", {"termsOfService": {"version": max(1, v - 1), "updatedAt": "2026-12-11"}})');
  }
});

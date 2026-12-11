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
function customer(phone: string, withCode = false, rider = false) {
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
      rider
        ? [
            'from django.contrib.gis.geos import Point',
            'from commerce.models import Order',
            'from delivery.models import DeliveryJob, Rider',
            'from inventory.models import Store',
            'r = Rider.objects.create(user=u, status="ACTIVE", payout_method="mobile_money")',
            'st = Store.objects.first()',
            'o = Order.objects.create(number=f"PW-{u.id.hex[:8]}", user=u, store=st, status="DELIVERED", currency="TZS", subtotal=10000, total=10000, destination=Point(39.24, -6.77, srid=4326))',
            'DeliveryJob.objects.create(order=o, rider=r, status="COMPLETED", store=st, pickup=Point(39.28, -6.75, srid=4326), dropoff=Point(39.24, -6.77, srid=4326), earning=3500)',
          ].join('\n')
        : 'pass',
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

const DOCS = [
  ['privacy', 'Privacy Policy', 'Sera ya Faragha'],
  ['terms', 'Terms of Service', 'Masharti ya Huduma'],
  ['rider-terms', 'Rider terms', 'Masharti ya Wasafirishaji'],
  ['delivery-returns', 'Delivery and returns', 'Usafirishaji na marejesho'],
  ['cookies', 'Cookie notice', 'Taarifa ya vidakuzi'],
] as const;
const SIZES = [[1440, 900], [390, 844]] as const;

for (const theme of ['light', 'dark'] as const) {
  test(`legal pages: every document, English and Swahili, 1440 and 390 (${theme})`, async ({ page, context }) => {
    test.setTimeout(240_000);
    await context.addInitScript(({ theme, keys }) => {
      localStorage.setItem('sw.theme', theme);
      for (const k of keys) localStorage.setItem(k, '1');
    }, prime(theme));
    // Dark: the two documents everyone is asked to accept. Light: all five.
    const docs = theme === 'dark' ? DOCS.slice(0, 2) : DOCS;
    for (const [w, h] of SIZES) {
      await page.setViewportSize({ width: w, height: h });
      for (const [slug, en, sw] of docs) {
        for (const [lang, title] of [['en', en], ['sw', sw]] as const) {
          await page.goto(`/legal/${slug}?lang=${lang}`);
          await expect(page.getByRole('heading', { level: 1, name: title })).toBeVisible({ timeout: 60_000 });
          await expect(page.getByRole('note')).toContainText(lang === 'en' ? 'Draft — have this reviewed by a lawyer in Tanzania before launch.' : 'Rasimu');
          await page.waitForTimeout(250);
          await page.screenshot({ path: `${shots}/legal-${slug}-${lang}-${w}-${theme}.png` });
        }
      }
      await page.goto('/legal');
      await expect(page.getByRole('heading', { level: 1, name: 'Legal' })).toBeVisible();
      await page.screenshot({ path: `${shots}/legal-index-${w}-${theme}.png` });
    }
    await page.goto('/legal/privacy');
    await expect(page.getByText('Personal Data Protection Act, 2022')).toBeVisible();
    await page.getByRole('button', { name: 'Kiswahili' }).click();
    await expect(page.getByRole('heading', { level: 1, name: 'Sera ya Faragha' })).toBeVisible();
    // The other documents are linked from every page, robots may index them, and print drops the chrome.
    await page.goto('/legal/terms');
    await expect(page.locator('meta[name="robots"]')).toHaveAttribute('content', /index, follow/);
    await expect(page.getByRole('navigation', { name: 'More legal documents' }).getByRole('link', { name: 'Delivery and returns' })).toBeVisible();
    await page.emulateMedia({ media: 'print' });
    await expect(page.getByRole('button', { name: 'Print' })).toBeHidden();
    await page.emulateMedia({ media: 'screen' });
  });
}

/** /account/delete through to the end, with a screenshot of every step at 1440 and 390. */
async function deleteFlow(page: import('@playwright/test').Page, phone: string, local: string, w: number, h: number, tag: string) {
  await page.setViewportSize({ width: w, height: h });
  await page.goto('/account/delete');
  await expect(page.getByRole('heading', { level: 1, name: 'Delete your account' })).toBeVisible({ timeout: 60_000 });
  await expect(page.getByText('What we keep, and for how long')).toBeVisible();
  await expect(page.getByText(/If you're a .* rider/)).toBeVisible();
  await page.screenshot({ path: `${shots}/account-delete-1-phone-${w}-light.png` });
  await page.getByTestId('delete-phone').fill(local);
  await page.getByRole('button', { name: 'Send code' }).click();
  await expect(page.getByText('Enter the code')).toBeVisible();
  await page.locator('input[autocomplete="one-time-code"]').first().focus();
  await page.keyboard.type('123456');
  await page.screenshot({ path: `${shots}/account-delete-2-code-${w}-light.png` });
  await page.getByRole('button', { name: 'Delete my account' }).click();
  await expect(page.getByTestId('delete-done')).toBeVisible();
  await page.screenshot({ path: `${shots}/account-delete-3-${tag}-${w}-light.png` });
  void phone;
}

test('public account deletion: a customer is deleted at once (every step, 1440 and 390)', async ({ page, context }) => {
  await context.addInitScript(({ keys }) => keys.forEach((k) => localStorage.setItem(k, '1')), prime('light'));
  // The SMS is the only step stubbed (no Beem keys in dev): the challenge with code 123456 is already in the DB.
  for (const [w, h] of SIZES) {
    const phone = '+255719800401';
    const c = customer(phone, true);
    await page.route('**/v1/account/delete/request', (r) => r.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ phone, codeLength: 6, resendInSeconds: 30 }) }));
    await deleteFlow(page, phone, '719 800 401', w, h, 'done');
    await expect(page.getByTestId('delete-done')).toContainText('Your account is deleted');
    const out = shell(`from accounts.models import User\nu = User.objects.get(id="${c.id}")\nprint("DEL=", u.deleted_at is not None, u.phone)`);
    expect(out).toContain('DEL= True None');
  }
});

test('public account deletion: a rider still owed money gets an offboarding request', async ({ page, context }) => {
  await context.addInitScript(({ keys }) => keys.forEach((k) => localStorage.setItem(k, '1')), prime('light'));
  for (const [w, h] of SIZES) {
    const phone = '+255719800403';
    const c = customer(phone, true, true);
    await page.route('**/v1/account/delete/request', (r) => r.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ phone, codeLength: 6, resendInSeconds: 30 }) }));
    await deleteFlow(page, phone, '719 800 403', w, h, 'rider-requested');
    await expect(page.getByTestId('delete-done')).toContainText("We've received your request");
    const out = shell(`from delivery.models import Rider\nr = Rider.objects.get(user_id="${c.id}")\nprint("REQ=", r.status, r.deletion_source, r.data_erased_at is None)`);
    expect(out).toContain('REQ= OFFBOARDED web True');
  }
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
    await page.setViewportSize({ width: 1440, height: 900 });
    await page.waitForTimeout(500);
    await page.screenshot({ path: `${shots}/legal-updated-sheet-1440-light.png` });
    await sheet.getByRole('button', { name: 'Agree' }).click();
    await expect(sheet).toBeHidden();
    expect(shell(`from legal.models import LegalAcceptance\nprint("N=", LegalAcceptance.objects.filter(user_id="${c.id}", document="termsOfService").count())`)).toContain('N= 2');
  } finally {
    shell('from core import settings_service\nv = settings_service.get("legal").termsOfService.version\nsettings_service.update("legal", {"termsOfService": {"version": max(1, v - 1), "updatedAt": "2026-12-11"}})');
  }
});

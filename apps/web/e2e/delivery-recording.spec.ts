import { spawn, type ChildProcess } from 'node:child_process';
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, test } from '@playwright/test';

/**
 * M9 — the screen recording of a full simulated delivery (no real keys): `simulate_delivery` orders, an admin
 * assigns the seeded rider, the rider starts and rides over the socket, arrives and completes with the PIN. Two
 * windows are recorded side by side in time: Admin → Live operations (the route label opens the drawer) and the
 * customer's web tracking page. Videos land in docs/screenshots/recording/.
 *
 *   REC=1 WEB_URL=http://localhost:3040 npx playwright test delivery-recording
 * (the dev stack as for live-delivery.spec.ts). Skipped without REC=1.
 */
const here = dirname(fileURLToPath(import.meta.url));
const API_DIR = resolve(here, '../../api');
const API_URL = process.env.API_URL ?? 'http://localhost:4000';
const ADMIN_URL = process.env.ADMIN_URL ?? 'http://localhost:3000';
const OUT = resolve(here, '../../../docs/screenshots/recording');

type Handoff = { orderId: string; number: string; riderId: string; adminSession: string; customer: { accessToken: string; refreshToken: string; sessionId: string; user: Record<string, string> } };

test.skip(!process.env.REC, 'recording only: REC=1');
test.setTimeout(420_000);

let sim: ChildProcess | null = null;
test.afterAll(() => void sim?.kill('SIGTERM'));

test('record a full simulated delivery: Live operations + web tracking', async ({ browser, baseURL }) => {
  const file = join(mkdtempSync(join(tmpdir(), 'sw-rec-')), 'handoff.json');
  let log = '';
  sim = spawn('uv', ['run', 'python', 'manage.py', 'simulate_delivery', '--api', API_URL, '--assign', 'manual', '--speed', '20', '--seed', '11', '--e2e-handoff', file], { cwd: API_DIR, env: { ...process.env, NODE_ENV: 'development' } });
  sim.stdout?.on('data', (d) => (log += String(d)));
  sim.stderr?.on('data', (d) => (log += String(d)));
  const done = new Promise<number>((res) => sim!.on('exit', (c) => res(c ?? 1)));
  for (let i = 0; i < 600 && !existsSync(file); i++) await new Promise((r) => setTimeout(r, 200));
  expect(existsSync(file), log).toBe(true);
  const h = JSON.parse(readFileSync(file, 'utf8')) as Handoff;

  const videos = mkdtempSync(join(tmpdir(), 'sw-rec-video-'));
  const adminCtx = await browser.newContext({ baseURL: ADMIN_URL, viewport: { width: 1280, height: 800 }, recordVideo: { dir: join(videos, 'admin'), size: { width: 960, height: 600 } } });
  await adminCtx.addCookies([{ name: 'sw_admin', value: h.adminSession, url: ADMIN_URL }]);
  const admin = await adminCtx.newPage();
  const webCtx = await browser.newContext({ baseURL, viewport: { width: 390, height: 844 }, recordVideo: { dir: join(videos, 'web'), size: { width: 390, height: 844 } } });
  await webCtx.addInitScript((c) => {
    localStorage.setItem('sw.access', c.accessToken);
    localStorage.setItem('sw.refresh', c.refreshToken);
    localStorage.setItem('sw.sid', c.sessionId);
    localStorage.setItem('sw.user', JSON.stringify(c.user));
    for (const k of ['sw.welcomed', 'sw.categoriesHintSeen', 'sw.categoriesOpened', 'sw.heroPeeked']) localStorage.setItem(k, '1');
  }, h.customer);
  const web = await webCtx.newPage();

  await admin.goto('/dispatch');
  await expect(admin.getByTestId('live-status')).toHaveAttribute('data-status', 'live', { timeout: 60_000 });
  await web.goto(`/orders/${h.orderId}/track?nosplash=1`);
  await expect(web.getByText(h.number).first()).toBeVisible({ timeout: 30_000 });

  writeFileSync(`${file}.go`, '1'); // the rider presses Start
  await expect(web.locator('[data-marker="rider"]')).toHaveCount(1, { timeout: 45_000 });
  // Admin follows the order: its route label opens the drawer.
  const label = admin.locator('[data-route-label]', { hasText: h.number }).first();
  await expect(label).toBeVisible({ timeout: 30_000 });
  await label.click();
  await expect(admin.getByTestId('live-drawer')).toBeVisible();
  await admin.waitForTimeout(6_000);
  mkdirSync(OUT, { recursive: true });
  await admin.screenshot({ path: join(OUT, 'still-1-live-operations.png') });
  await web.screenshot({ path: join(OUT, 'still-1-web-tracking.png') });
  await admin.getByTestId('live-drawer').getByRole('tab', { name: 'Rider' }).click();

  expect(await done, log).toBe(0);
  await expect(web.getByText(/delivered/i).first()).toBeVisible({ timeout: 30_000 });
  await web.waitForTimeout(2_500);
  await admin.screenshot({ path: join(OUT, 'still-2-live-operations.png') });
  await web.screenshot({ path: join(OUT, 'still-2-web-delivered.png') });

  const adminVideo = admin.video();
  const webVideo = web.video();
  await adminCtx.close();
  await webCtx.close();
  copyFileSync(await adminVideo!.path(), join(OUT, 'delivery-live-operations.webm'));
  copyFileSync(await webVideo!.path(), join(OUT, 'delivery-web-tracking.webm'));
});

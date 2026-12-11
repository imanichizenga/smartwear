import { spawn, type ChildProcess } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, test, type Locator, type Page } from '@playwright/test';

/**
 * §2.5 end to end: `simulate_delivery` places a real order, an admin assigns the seeded rider, and the rider rides
 * over the realtime socket. Admin → Dispatch and the customer's web tracking page must both move the rider live,
 * with no page reload (and the tracking page with no polling).
 *
 * Needs the dev stack: API on API_URL (ASGI, so /realtime/ works; default http://localhost:4000) with the seed and
 * DATABASE_URL in the environment, admin on ADMIN_URL (default http://localhost:3000), web on WEB_URL.
 *   API_URL=… ADMIN_URL=… WEB_URL=http://localhost:3040 pnpm --filter @smartwear/web e2e live-delivery
 */
const here = dirname(fileURLToPath(import.meta.url));
const API_DIR = resolve(here, '../../api');
const API_URL = process.env.API_URL ?? 'http://localhost:4000';
const ADMIN_URL = process.env.ADMIN_URL ?? 'http://localhost:3000';

type Handoff = { orderId: string; number: string; riderId: string; adminSession: string; customer: { accessToken: string; refreshToken: string; sessionId: string; user: Record<string, string> } };

test.describe.configure({ mode: 'serial' });
test.setTimeout(240_000);

let sim: ChildProcess | null = null;
let log = '';
test.afterAll(() => void sim?.kill('SIGTERM'));

function startSimulation(): { file: string; ready: Promise<Handoff>; done: Promise<number> } {
  const file = join(mkdtempSync(join(tmpdir(), 'sw-e2e-')), 'handoff.json');
  sim = spawn('uv', ['run', 'python', 'manage.py', 'simulate_delivery', '--api', API_URL, '--assign', 'manual', '--speed', '4', '--seed', '7', '--e2e-handoff', file], {
    cwd: API_DIR,
    env: { ...process.env, NODE_ENV: 'development' },
  });
  sim.stdout?.on('data', (d) => (log += String(d)));
  sim.stderr?.on('data', (d) => (log += String(d)));
  const done = new Promise<number>((res) => sim!.on('exit', (c) => res(c ?? 1)));
  const ready = new Promise<Handoff>((res, rej) => {
    const t = setInterval(() => {
      if (existsSync(file)) {
        clearInterval(t);
        res(JSON.parse(readFileSync(file, 'utf8')) as Handoff);
      }
    }, 200);
    void done.then((c) => {
      clearInterval(t);
      rej(new Error(`simulate_delivery exited (${c}) before the handoff:\n${log}`));
    });
  });
  return { file, ready, done };
}

/** A flag set once per document: if the page reloads it disappears. */
async function markDocument(page: Page) {
  await page.evaluate(() => ((window as unknown as { __swDoc: number }).__swDoc = 1));
}
const sameDocument = (page: Page) => page.evaluate(() => (window as unknown as { __swDoc?: number }).__swDoc === 1);

async function pos(l: Locator) {
  return `${await l.getAttribute('data-lat')},${await l.getAttribute('data-lng')}`;
}

/** Collects at least `n` distinct positions of the marker while the rider rides. */
async function watchMoves(l: Locator, n: number, timeoutMs: number) {
  const seen = new Set<string>();
  const t0 = Date.now();
  while (seen.size < n && Date.now() - t0 < timeoutMs) {
    if (await l.count()) seen.add(await pos(l));
    await new Promise((r) => setTimeout(r, 500));
  }
  return seen;
}

test('simulate_delivery: admin Dispatch and web tracking move the rider live, no reload', async ({ browser, baseURL }) => {
  const s = startSimulation();
  const h = await s.ready;

  // Admin: the opaque cookie session the simulator minted (MFA already passed).
  const adminCtx = await browser.newContext({ baseURL: ADMIN_URL, viewport: { width: 1440, height: 900 } });
  await adminCtx.addCookies([{ name: 'sw_admin', value: h.adminSession, url: ADMIN_URL }]);
  const admin = await adminCtx.newPage();

  // Customer: the web session lives in localStorage.
  const webCtx = await browser.newContext({ baseURL, viewport: { width: 390, height: 844 } });
  await webCtx.addInitScript((c) => {
    localStorage.setItem('sw.access', c.accessToken);
    localStorage.setItem('sw.refresh', c.refreshToken);
    localStorage.setItem('sw.sid', c.sessionId);
    localStorage.setItem('sw.user', JSON.stringify(c.user));
    for (const k of ['sw.welcomed', 'sw.categoriesHintSeen', 'sw.categoriesOpened', 'sw.heroPeeked']) localStorage.setItem(k, '1');
  }, h.customer);
  const web = await webCtx.newPage();
  const orderFetches: number[] = [];
  web.on('request', (r) => {
    if (new URL(r.url()).pathname.endsWith(`/me/orders/${h.orderId}`)) orderFetches.push(Date.now());
  });
  const sockets: string[] = [];
  const frames: string[] = [];
  web.on('websocket', (ws) => {
    sockets.push(ws.url());
    if (!ws.url().includes('/realtime/')) return;
    ws.on('framereceived', (f) => frames.push(`${Date.now() % 1e6} ${String(f.payload).slice(0, 90)}`));
    ws.on('framesent', (f) => frames.push(`${Date.now() % 1e6} SENT ${String(f.payload).slice(0, 90)}`));
    ws.on('close', () => frames.push(`${Date.now() % 1e6} CLOSED`));
  });

  await admin.goto('/dispatch');
  await web.goto(`/orders/${h.orderId}/track?nosplash=1`);
  await expect(web.getByText(h.number).first()).toBeVisible({ timeout: 30_000 });
  await markDocument(admin);
  await markDocument(web);

  // Go: the rider starts riding to the store, every fix over the socket.
  writeFileSync(`${s.file}.go`, '1');

  const adminRider = admin.locator(`[data-marker="rider"][data-id="r-${h.riderId}"]`);
  const webRider = web.locator('[data-marker="rider"]');
  await expect(webRider).toHaveCount(1, { timeout: 45_000 });
  await expect(adminRider).toBeVisible({ timeout: 45_000 });
  const loadedAt = Date.now();

  const [adminMoves, webMoves] = await Promise.all([watchMoves(adminRider, 5, 60_000), watchMoves(webRider, 5, 60_000)]);
  expect(adminMoves.size, 'admin Dispatch map moved the rider').toBeGreaterThanOrEqual(5);
  expect(webMoves.size, 'web tracking moved the rider').toBeGreaterThanOrEqual(5);

  // Live, not reloaded or polled: same documents, a socket was used, and no order snapshot refetch while riding.
  expect(await sameDocument(admin)).toBe(true);
  expect(await sameDocument(web)).toBe(true);
  expect(sockets.some((u) => u.includes('/realtime/'))).toBe(true);
  expect(orderFetches.filter((t) => t > loadedAt + 2_000), 'no polling of the order while the socket is up').toHaveLength(0);
  await expect(web.getByText(/updating/i)).toHaveCount(0);

  // Let the simulator finish the delivery; the tracking page reaches "Delivered" on its own.
  expect(await s.done, log).toBe(0);
  if (process.env.DEBUG_WS) console.log(`${frames.filter((f) => f.includes('rider.location')).length} fixes\n` + frames.filter((f) => !f.includes('rider.location')).join('\n'));
  await expect(web.getByText(/delivered/i).first()).toBeVisible({ timeout: 30_000 });
  expect(await sameDocument(web)).toBe(true);
  await adminCtx.close();
  await webCtx.close();
});

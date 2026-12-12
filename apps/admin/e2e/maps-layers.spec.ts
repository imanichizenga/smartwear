import { join } from 'node:path';
import { expect, test } from '@playwright/test';
import { signInWithSession } from './session';

/**
 * Maps §6 — Live Operations map layers: the demand heatmap (canvas, from GET /admin/dispatch/heatmap) and marker
 * clustering when zoomed out. Run after `manage.py demo_ops` (today's orders give the heatmap its cells). Google-only layers (traffic, satellite, Advanced Markers) need a browser
 * key and are not offered on the keyless renderers this test runs on.
 */
const shots = join(process.cwd(), '..', '..', 'docs', 'screenshots', 'admin');

test.use({ viewport: { width: 1440, height: 900 } });

for (const theme of ['light', 'dark'] as const) {
  test(`live operations: demand heatmap and clusters (${theme})`, async ({ page, context }) => {
    await signInWithSession(context, theme);
    await page.goto('/dispatch');
    await expect(page.getByRole('heading', { name: 'Live operations' })).toBeVisible({ timeout: 60_000 });
    const layers = page.getByRole('group', { name: 'Map layers' });
    await expect(layers).toBeVisible({ timeout: 20_000 });
    // Traffic is a Google layer: not offered on the keyless renderers.
    await expect(layers.getByRole('button', { name: 'Traffic' })).toHaveCount(0);

    // Demand heatmap: fetched only when switched on, drawn on a canvas under the pins.
    const heatCalls: string[] = [];
    page.on('request', (r) => r.url().includes('/admin/dispatch/heatmap') && heatCalls.push(r.url()));
    await page.waitForTimeout(500);
    expect(heatCalls).toHaveLength(0);
    const demand = layers.getByRole('button', { name: 'Demand' });
    await demand.click();
    await expect(demand).toHaveAttribute('aria-pressed', 'true');
    const canvas = page.locator('canvas[data-heatmap]');
    await expect(canvas).toHaveCount(1);
    await expect.poll(async () => Number(await canvas.getAttribute('data-heatmap')), { timeout: 15_000 }).toBeGreaterThan(0);
    expect(heatCalls.length).toBeGreaterThan(0);
    // Painted: some pixels of the canvas are not transparent.
    const painted = await canvas.evaluate((el: HTMLCanvasElement) => {
      const d = el.getContext('2d')!.getImageData(0, 0, el.width, el.height).data;
      let n = 0;
      for (let i = 3; i < d.length; i += 4) if (d[i]! > 0) n++;
      return n;
    });
    expect(painted).toBeGreaterThan(100);
    await page.screenshot({ path: join(shots, `maps6-live-ops-heatmap-${theme}.png`) });

    // Clusters: zoom far out until nearby riders / drop-offs merge into count bubbles.
    const zoomOut = page.getByRole('button', { name: 'Zoom out' });
    for (let i = 0; i < 6; i++) await zoomOut.click();
    const bubble = page.locator('[data-cluster]').first();
    await expect(bubble).toBeVisible({ timeout: 10_000 });
    const count = Number(await bubble.getAttribute('data-cluster'));
    expect(count).toBeGreaterThan(1);
    await page.waitForTimeout(1500); // tiles at the new zoom
    await page.screenshot({ path: join(shots, `maps6-live-ops-clusters-${theme}.png`) });
    // A bubble zooms in to its members (riders glide, so the bubble is never "stable": dispatch the click).
    const biggest = Math.max(...(await page.locator('[data-cluster]').evaluateAll((els) => els.map((e) => Number(e.getAttribute('data-cluster'))))));
    await page.locator(`[data-cluster="${biggest}"]`).first().dispatchEvent('click');
    await expect.poll(async () => Math.max(0, ...(await page.locator('[data-cluster]').evaluateAll((els) => els.map((e) => Number(e.getAttribute('data-cluster')))))), { timeout: 10_000 }).toBeLessThan(biggest);

    // Off again: the canvas goes away.
    await demand.click();
    await expect(canvas).toHaveCount(0);
  });
}

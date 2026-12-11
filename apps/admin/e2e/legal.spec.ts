import { join } from 'node:path';
import { expect, test } from '@playwright/test';
import { djangoShell, signInWithSession } from './session';

/**
 * M10 §2 — Admin → Settings → Legal: the five documents with English/Swahili Markdown, toolbar, live preview from
 * the API (placeholders filled, sanitised), the Draft switch, and "Publish new version" + Save bumping the version.
 */
const shots = join(process.cwd(), '..', '..', 'docs', 'screenshots', 'admin');

test.use({ viewport: { width: 1440, height: 1000 } });

const reset = () =>
  djangoShell(['from core import settings_service', 'settings_service.update("legal", {"termsOfService": {"version": 1, "updatedAt": "2026-12-11", "draft": True, "en": "", "sw": ""}})'].join('\n'));

test.afterAll(reset);

for (const theme of ['light', 'dark'] as const) {
  test(`edit, preview and publish a legal document (${theme})`, async ({ page, context }) => {
    test.setTimeout(120_000);
    reset();
    await signInWithSession(context, theme);
    await page.goto('/settings/legal');
    await expect(page.getByRole('heading', { level: 1, name: 'Legal' })).toBeVisible({ timeout: 60_000 });
    const preview = page.getByTestId('legal-preview');
    await expect(preview.locator('h2').first()).toHaveText('Who we are', { timeout: 30_000 });
    await expect(preview).toContainText('Personal Data Protection Act, 2022');
    await expect(preview).not.toContainText('{{');
    await page.waitForTimeout(500);
    await page.screenshot({ path: `${shots}/legal-settings-privacy-1440-${theme}.png` });

    // Terms, in Swahili; the toolbar inserts Markdown and the preview follows.
    await page.getByRole('tab', { name: 'Terms of Service' }).click();
    await page.getByRole('tab', { name: 'Kiswahili' }).click();
    await expect(preview.locator('h2').first()).toHaveText('Kuhusu masharti haya');
    const editor = page.getByTestId('legal-editor');
    await editor.click();
    await editor.press('ControlOrMeta+End');
    await editor.press('Enter');
    await editor.press('Enter');
    await page.getByRole('button', { name: 'Subheading' }).click();
    await editor.pressSequentially('Mabadiliko ya majaribio');
    await expect(preview.locator('h3', { hasText: 'Mabadiliko ya majaribio' })).toBeVisible();

    await page.getByTestId('legal-publish').click();
    await expect(page.getByText('Version 2', { exact: true })).toBeVisible();
    await page.getByRole('button', { name: 'Save', exact: true }).click();
    await expect(page.getByText('Legal saved')).toBeVisible();
    await page.waitForTimeout(400);
    await page.screenshot({ path: `${shots}/legal-settings-terms-sw-1440-${theme}.png` });
    const out = djangoShell('from core import settings_service\nd = settings_service.get("legal").termsOfService\nprint("V=", d.version, "Mabadiliko ya majaribio" in d.sw)');
    expect(out).toContain('V= 2 True');
  });
}

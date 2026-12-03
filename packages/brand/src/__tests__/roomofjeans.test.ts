import { createHash } from 'node:crypto';
import { existsSync, readFileSync, statSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import sharp from 'sharp';
import { describe, expect, it } from 'vitest';
import { ROJ_ASSETS, rojLoaderVariant, rojWeb } from '../roomofjeans';
import { BRAND_NAMES, DEFAULT_BRAND_VERSION, resolveBrandName, resolveBrandVersion } from '../version';

const pkg = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const repo = join(pkg, '..', '..');
const asset = (f: string) => join(pkg, 'assets', 'roomofjeans', f);
const sha = (p: string) => createHash('sha256').update(readFileSync(p)).digest('hex');

describe('Room Of Jeans size budgets', () => {
  for (const [file, kb] of Object.entries(ROJ_ASSETS.budgetsKb)) {
    it(`${file} ≤ ${kb} KB`, () => {
      expect(statSync(asset(file)).size).toBeLessThanOrEqual(kb * 1024);
    });
  }
});

describe('Room Of Jeans manifest', () => {
  it('lists files that exist with the recorded sizes', () => {
    for (const f of [...ROJ_ASSETS.loader.files, ...ROJ_ASSETS.intro.files]) expect(statSync(asset(f.file)).size).toBe(f.bytes);
  });
  it('keeps the loader loop (~2 s, loops forever) and plays the intro once', async () => {
    for (const f of ROJ_ASSETS.loader.files) {
      const m = await sharp(asset(f.file), { animated: true }).metadata();
      expect(m.loop).toBe(0);
      expect(m.delay!.reduce((a, b) => a + b, 0)).toBe(ROJ_ASSETS.loader.loopMs);
      expect(m.pageHeight).toBe(m.width);
    }
    for (const f of ROJ_ASSETS.intro.files) {
      const m = await sharp(asset(f.file), { animated: true }).metadata();
      expect(m.loop).toBe(1);
      expect(m.hasAlpha).toBe(true);
    }
    expect(ROJ_ASSETS.intro.playMs).toBeLessThanOrEqual(ROJ_ASSETS.intro.capMs);
  });
  it('copies identical files into web, admin and mobile', () => {
    for (const app of ['web', 'admin']) for (const s of ROJ_ASSETS.loader.sizes) expect(sha(join(repo, 'apps', app, 'public', rojWeb.loader(s)))).toBe(sha(asset(`loader-${s}.webp`)));
    for (const f of ['intro-512.webp', 'loader-48.webp', 'loader-96.webp', 'loader-192.webp', 'logo-512.png']) expect(sha(join(repo, 'apps', 'mobile', 'assets', 'brand', 'roomofjeans', f))).toBe(sha(asset(f)));
    expect(existsSync(join(repo, 'apps', 'web', 'public', rojWeb.intro(384)))).toBe(true);
  });
  it('picks the smallest loader that is sharp at 2×', () => {
    expect(rojLoaderVariant(16)).toBe(48);
    expect(rojLoaderVariant(24)).toBe(48);
    expect(rojLoaderVariant(48)).toBe(96);
    expect(rojLoaderVariant(96)).toBe(192);
    expect(rojLoaderVariant(96, 3)).toBe(192);
  });
});

describe('brand version resolution', () => {
  it('defaults to Room Of Jeans', () => {
    expect(DEFAULT_BRAND_VERSION).toBe('roomofjeans');
    expect(resolveBrandVersion(undefined)).toBe('roomofjeans');
    expect(resolveBrandVersion('nope')).toBe('roomofjeans');
    expect(resolveBrandVersion('atelier')).toBe('atelier');
  });
  it('built-in names follow the version, typed names win', () => {
    expect(resolveBrandName('atelier', 'Room Of Jeans')).toBe(BRAND_NAMES.atelier);
    expect(resolveBrandName('roomofjeans', 'SmartWear')).toBe('Room Of Jeans');
    expect(resolveBrandName('roomofjeans', null)).toBe('Room Of Jeans');
    expect(resolveBrandName('atelier', 'Mama Jeans')).toBe('Mama Jeans');
  });
});

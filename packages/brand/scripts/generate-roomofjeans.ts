/**
 * Room Of Jeans asset pipeline. Deterministic and re-runnable:
 *
 *   pnpm --filter @smartwear/brand gen:roomofjeans
 *
 * Reads   packages/brand/assets/roomofjeans/source/{intro.webp, loader.webp, logo.png}  (the owner's originals)
 * Writes  packages/brand/assets/roomofjeans/*          sized animations, logos, marks and icons
 *         packages/brand/src/roomofjeans.ts            the manifest (sizes, durations, paths) — never edit by hand
 *         apps/web/public/brand/roomofjeans/*          web copies
 *         apps/admin/public/brand/roomofjeans/*        admin copies
 *         apps/mobile/assets/brand/roomofjeans/*       Flutter copies
 *         apps/mobile/android|ios/…                    launcher icons and native launch screens
 *
 * Animated WebP: every frame is resized from the 512 px original (never upscaled), identical frames are merged,
 * and if a file is over its budget the loader is re-timed from ~30 fps to 24 fps (loop length kept) and the lossy
 * quality stepped down until it fits. Budgets are asserted again by src/__tests__/roomofjeans.test.ts.
 */
import sharp, { type OverlayOptions, type Region } from 'sharp';
import { copyFileSync, mkdirSync, readFileSync, writeFileSync, rmSync, existsSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const pkg = join(here, '..');
const repo = join(pkg, '..', '..');
const src = join(pkg, 'assets', 'roomofjeans', 'source');
const out = join(pkg, 'assets', 'roomofjeans');

export const BUDGETS_KB: Record<string, number> = { 'loader-48.webp': 60, 'loader-96.webp': 140, 'loader-192.webp': 320, 'intro-384.webp': 180, 'sticker-64.webp': 50, 'sticker-96.webp': 80, 'sticker-128.webp': 120 };
const LOADER_SIZES = [48, 96, 192] as const;
const INTRO_SIZES = [256, 384, 512] as const;
/** The sticker animation (the intro, looping) for the header logo: 32 px at 2×–4×. */
const STICKER_SIZES = [64, 96, 128] as const;
const LOGO_SIZES = [64, 128, 192, 256, 512] as const;
const MARK_SIZES = [32, 64, 128, 256] as const;
/** Box (dp/pt/CSS px) the intro and the native launch logo are drawn in, centred. Fits Android 12's 192 dp icon circle. */
const SPLASH_BOX = 152;
/** How long the finished logo is held after the reveal before the app takes over. */
const INTRO_HOLD_MS = 800;

// ------------------------------------------------------------------ helpers
type Frames = { size: number; frames: Buffer[]; delays: number[] };

async function decode(file: string, size: number): Promise<Frames> {
  const meta = await sharp(file, { animated: true }).metadata();
  const pages = meta.pages ?? 1;
  if (size > (meta.pageHeight ?? meta.height!)) throw new Error(`refusing to upscale ${file} to ${size}`);
  const { data } = await sharp(file, { animated: true }).resize(size, size, { kernel: 'lanczos3', fit: 'fill' }).ensureAlpha().raw().toBuffer({ resolveWithObject: true });
  const len = size * size * 4;
  const frames = Array.from({ length: pages }, (_, i) => Buffer.from(data.subarray(i * len, (i + 1) * len)));
  return { size, frames, delays: [...(meta.delay ?? frames.map(() => 100))] };
}

/** Resample to `fps`, keeping the total loop length to the millisecond (durations are integer-split). */
function retime(f: Frames, fps: number): Frames {
  const total = f.delays.reduce((a, b) => a + b, 0);
  const n = Math.max(1, Math.round((total * fps) / 1000));
  if (n >= f.frames.length) return f;
  const starts: number[] = [];
  f.delays.reduce((t, d) => (starts.push(t), t + d), 0);
  const frames: Buffer[] = [];
  const delays: number[] = [];
  for (let k = 0; k < n; k++) {
    const t = ((k + 0.5) * total) / n;
    let i = 0;
    while (i + 1 < starts.length && starts[i + 1]! <= t) i++;
    frames.push(f.frames[i]!);
    delays.push(Math.round(((k + 1) * total) / n) - Math.round((k * total) / n));
  }
  return { size: f.size, frames, delays };
}

/** Merge consecutive frames that are visually identical (every channel within ±1). */
function dedupe(f: Frames): Frames {
  const frames: Buffer[] = [];
  const delays: number[] = [];
  f.frames.forEach((fr, i) => {
    const prev = frames[frames.length - 1];
    if (prev && same(prev, fr)) delays[delays.length - 1]! += f.delays[i]!;
    else (frames.push(fr), delays.push(f.delays[i]!));
  });
  return { size: f.size, frames, delays };
}
function same(a: Buffer, b: Buffer) {
  for (let i = 0; i < a.length; i++) if (Math.abs(a[i]! - b[i]!) > 1) return false;
  return true;
}

async function encode(f: Frames, o: { quality: number; alphaQuality: number; loop: number }) {
  const { size, frames, delays } = f;
  return sharp(Buffer.concat(frames), { raw: { width: size, height: size * frames.length, channels: 4, pageHeight: size } })
    .webp({ quality: o.quality, alphaQuality: o.alphaQuality, effort: 6, loop: o.loop, delay: delays, minSize: true, mixed: true, smartSubsample: true })
    .toBuffer();
}

const LADDER = [
  { fps: 0, quality: 70, alphaQuality: 80 },
  { fps: 24, quality: 70, alphaQuality: 80 },
  { fps: 24, quality: 64, alphaQuality: 76 },
  { fps: 24, quality: 58, alphaQuality: 72 },
  { fps: 24, quality: 52, alphaQuality: 66 },
];

interface AnimInfo { file: string; size: number; bytes: number; frames: number; durationMs: number; fps: number; quality: number }

async function animated(kind: 'loader' | 'intro' | 'sticker', size: number): Promise<AnimInfo> {
  const file = `${kind}-${size}.webp`;
  // The sticker is the intro's animation, looping forever instead of playing once.
  const base = await decode(join(src, `${kind === 'sticker' ? 'intro' : kind}.webp`), size);
  const budget = BUDGETS_KB[file];
  const ladder = kind !== 'loader' ? [{ fps: 0, quality: 75, alphaQuality: 85 }, { fps: 0, quality: 68, alphaQuality: 80 }, { fps: 0, quality: 60, alphaQuality: 72 }] : LADDER;
  for (const step of ladder) {
    const f = dedupe(step.fps ? retime(base, step.fps) : base);
    const buf = await encode(f, { quality: step.quality, alphaQuality: step.alphaQuality, loop: kind === 'intro' ? 1 : 0 });
    if (budget && buf.length > budget * 1024 && step !== ladder[ladder.length - 1]) {
      console.log(`  ${file}: ${(buf.length / 1024).toFixed(1)} KB > ${budget} KB at fps=${step.fps || 'src'} q=${step.quality}, stepping down`);
      continue;
    }
    writeFileSync(join(out, file), buf);
    const durationMs = f.delays.reduce((a, b) => a + b, 0);
    console.log(`  ${file}: ${(buf.length / 1024).toFixed(1)} KB, ${f.frames.length} frames, ${durationMs} ms, q=${step.quality}`);
    return { file, size, bytes: buf.length, frames: f.frames.length, durationMs, fps: step.fps || Math.round((base.frames.length * 1000) / durationMs), quality: step.quality };
  }
  throw new Error('unreachable');
}

// ------------------------------------------------------------------ static logo, mark, icons
const LOGO = join(src, 'logo.png');

/** Bounding boxes of the logo's parts, measured on the 512 px original. */
async function measure() {
  const { data, info } = await sharp(LOGO).ensureAlpha().raw().toBuffer({ resolveWithObject: true });
  const box = () => ({ x0: Infinity, y0: Infinity, x1: -1, y1: -1 });
  const gold = box(), content = box();
  for (let y = 0; y < info.height; y++)
    for (let x = 0; x < info.width; x++) {
      const i = (y * info.width + x) * 4;
      const [r, g, b, a] = [data[i]!, data[i + 1]!, data[i + 2]!, data[i + 3]!];
      const isGold = a > 200 && r > 90 && r - b > 50;
      // Content = gold mark + white lettering. The white rim and its rounded corners stay outside 80…432 × 60…452.
      const isText = a > 200 && r > 200 && g > 200 && b > 200 && x > 80 && x < 432 && y > 60 && y < 452;
      for (const [bx, hit] of [[gold, isGold], [content, isGold || isText]] as const)
        if (hit) (bx.x0 = Math.min(bx.x0, x), bx.y0 = Math.min(bx.y0, y), bx.x1 = Math.max(bx.x1, x), bx.y1 = Math.max(bx.y1, y));
    }
  const pad = (b: ReturnType<typeof box>, p: number) => ({ left: b.x0 - p, top: b.y0 - p, width: b.x1 - b.x0 + 1 + 2 * p, height: b.y1 - b.y0 + 1 + 2 * p });
  return { mark: pad(gold, 6), content: pad(content, 8) };
}

/** The gold mark alone on transparency: un-matte the anti-aliased edges from the black sticker. */
async function markRgba(region: Region) {
  const { data, info } = await sharp(LOGO).extract(region).ensureAlpha().raw().toBuffer({ resolveWithObject: true });
  const T = 0x8a; // the deepest gold channel (#8A6424): at or above it a pixel is solid gold
  for (let i = 0; i < data.length; i += 4) {
    const m = Math.max(data[i]!, data[i + 1]!, data[i + 2]!);
    const a = Math.min(1, m / T);
    data[i + 3] = Math.round(a * 255);
    if (a > 0 && a < 1) for (let c = 0; c < 3; c++) data[i + c] = Math.min(255, Math.round(data[i + c]! / a));
  }
  return sharp(data, { raw: { width: info.width, height: info.height, channels: 4 } }).png().toBuffer();
}

/** Square of `size` px, `bg` filled (or transparent), with `img` fitted into `fraction` of it, centred. */
async function onSquare(img: Buffer, size: number, fraction: number, bg: string | null, radius = 0) {
  const inner = Math.round(size * fraction);
  const fitted = await sharp(img).resize(inner, inner, { fit: 'contain', background: { r: 0, g: 0, b: 0, alpha: 0 }, kernel: 'lanczos3' }).png().toBuffer();
  const layers: OverlayOptions[] = [];
  if (bg) layers.push({ input: Buffer.from(`<svg xmlns="http://www.w3.org/2000/svg" width="${size}" height="${size}"><rect width="${size}" height="${size}" rx="${radius * size}" fill="${bg}"/></svg>`), left: 0, top: 0 });
  layers.push({ input: fitted, gravity: 'centre' });
  return sharp({ create: { width: size, height: size, channels: 4, background: { r: 0, g: 0, b: 0, alpha: 0 } } }).composite(layers).png({ compressionLevel: 9 }).toBuffer();
}

const resizeLogo = (size: number) => sharp(LOGO).resize(size, size, { kernel: 'lanczos3' });

// ------------------------------------------------------------------ main
async function main() {
  for (const f of ['intro.webp', 'loader.webp', 'logo.png']) if (!existsSync(join(src, f))) throw new Error(`missing source ${f}`);
  console.log('Room Of Jeans assets →', out);

  const loaders: AnimInfo[] = [];
  for (const s of LOADER_SIZES) loaders.push(await animated('loader', s));
  const intros: AnimInfo[] = [];
  for (const s of INTRO_SIZES) intros.push(await animated('intro', s));

  const stickers: AnimInfo[] = [];
  for (const s of STICKER_SIZES) stickers.push(await animated('sticker', s));

  const introMeta = await sharp(join(src, 'intro.webp'), { animated: true }).metadata();
  const introDelays = introMeta.delay ?? [];
  const revealMs = introDelays.slice(0, -1).reduce((a, b) => a + b, 0);
  const loaderMeta = await sharp(join(src, 'loader.webp'), { animated: true }).metadata();
  const loaderLoopMs = (loaderMeta.delay ?? []).reduce((a, b) => a + b, 0);

  // Logo (the full sticker, transparent corners) and the gold mark alone.
  for (const s of LOGO_SIZES) {
    await resizeLogo(s).png({ compressionLevel: 9 }).toFile(join(out, `logo-${s}.png`));
    await resizeLogo(s).webp({ quality: 90, alphaQuality: 100, effort: 6 }).toFile(join(out, `logo-${s}.webp`));
  }
  const { mark, content } = await measure();
  const markPng = await markRgba(mark);
  for (const s of MARK_SIZES) writeFileSync(join(out, `mark-${s}.png`), await onSquare(markPng, s, 1, null));
  // Mark on a black rounded tile: the small logo (≤ 40 px) and the tab favicon, where the lettering can't be read.
  for (const s of [32, 64, 128]) writeFileSync(join(out, `mark-tile-${s}.png`), await onSquare(markPng, s, 0.74, '#000000', 0.22));
  copyFileSync(join(out, 'mark-tile-32.png'), join(out, 'favicon-32.png'));

  // Icons without the white rim or rounded corners (the OS applies its own mask): black square, mark + lettering.
  const contentPng = await sharp(LOGO).extract(content).png().toBuffer();
  // NOTE: 1024 is the App Store size; the original is 512 px, so the content is upscaled ×1.7 here only.
  writeFileSync(join(out, 'icon-1024.png'), await onSquare(contentPng, 1024, 0.66, '#000000'));
  writeFileSync(join(out, 'apple-touch-icon-180.png'), await onSquare(contentPng, 180, 0.66, '#000000'));
  // Maskable: everything inside the 80 % safe circle.
  writeFileSync(join(out, 'maskable-512.png'), await onSquare(contentPng, 512, 0.56, '#000000'));
  // Android adaptive foreground (108 dp canvas, content inside the 66 dp safe circle); background is #000000.
  writeFileSync(join(out, 'adaptive-foreground.png'), await onSquare(contentPng, 432, 0.43, null));
  writeFileSync(join(out, 'adaptive-background.txt'), '#000000\n');
  // Install icons ("any" purpose) are the sticker itself.
  copyFileSync(join(out, 'logo-192.png'), join(out, 'icon-192.png'));
  copyFileSync(join(out, 'logo-512.png'), join(out, 'icon-512.png'));

  // ---------------------------------------------------------------- manifest (TS)
  const manifest = {
    splashBox: SPLASH_BOX,
    intro: { sizes: [...INTRO_SIZES], revealMs, holdMs: INTRO_HOLD_MS, playMs: revealMs + INTRO_HOLD_MS, capMs: 3400, adminCapMs: 2200, reducedMotionMs: 500, files: intros.map(({ file, bytes, frames, durationMs }) => ({ file, bytes, frames, durationMs })) },
    loader: { sizes: [...LOADER_SIZES], loopMs: loaderLoopMs, files: loaders.map(({ file, bytes, frames, durationMs, fps, quality }) => ({ file, bytes, frames, durationMs, fps, quality })) },
    sticker: { sizes: [...STICKER_SIZES], loopMs: introDelays.reduce((a, b) => a + b, 0), files: stickers.map(({ file, bytes, frames, durationMs }) => ({ file, bytes, frames, durationMs })) },
    logo: { sizes: [...LOGO_SIZES] },
    mark: { sizes: [...MARK_SIZES], tileSizes: [32, 64, 128] },
    budgetsKb: BUDGETS_KB,
  };
  const ts = `// GENERATED by scripts/generate-roomofjeans.ts — do not edit by hand. Re-run: pnpm --filter @smartwear/brand gen:roomofjeans
/** Room Of Jeans asset manifest: the only place asset paths, sizes and durations come from. */
export const ROJ_ASSETS = ${JSON.stringify(manifest, null, 2)} as const;

/** Public URL prefix (web and admin serve the copies from public/brand/roomofjeans). */
export const ROJ_WEB_BASE = '/brand/roomofjeans';
/** Flutter asset prefix. */
export const ROJ_MOBILE_BASE = 'assets/brand/roomofjeans';

export type RojLoaderFile = 48 | 96 | 192;
export type RojIntroFile = 256 | 384 | 512;
export type RojStickerFile = 64 | 96 | 128;

/** Smallest sticker file that covers \`cssPx × dpr\` (never upscales past the largest). */
export function rojStickerVariant(cssPx: number, dpr = 2): RojStickerFile {
  const need = cssPx * dpr;
  return (ROJ_ASSETS.sticker.sizes.find((s) => s >= need) ?? ROJ_ASSETS.sticker.sizes[ROJ_ASSETS.sticker.sizes.length - 1]) as RojStickerFile;
}

/** Smallest loader file that covers \`cssPx × dpr\` (never upscales past the largest). */
export function rojLoaderVariant(cssPx: number, dpr = 2): RojLoaderFile {
  const need = cssPx * dpr;
  return (ROJ_ASSETS.loader.sizes.find((s) => s >= need) ?? ROJ_ASSETS.loader.sizes[ROJ_ASSETS.loader.sizes.length - 1]) as RojLoaderFile;
}

export const rojWeb = {
  intro: (s: RojIntroFile = 384) => \`\${ROJ_WEB_BASE}/intro-\${s}.webp\`,
  sticker: (s: RojStickerFile = 96) => \`\${ROJ_WEB_BASE}/sticker-\${s}.webp\`,
  loader: (s: RojLoaderFile) => \`\${ROJ_WEB_BASE}/loader-\${s}.webp\`,
  logo: (s: (typeof ROJ_ASSETS.logo.sizes)[number] = 256, ext: 'png' | 'webp' = 'webp') => \`\${ROJ_WEB_BASE}/logo-\${s}.\${ext}\`,
  mark: (s: (typeof ROJ_ASSETS.mark.sizes)[number] = 64) => \`\${ROJ_WEB_BASE}/mark-\${s}.png\`,
  markTile: (s: 32 | 64 | 128 = 64) => \`\${ROJ_WEB_BASE}/mark-tile-\${s}.png\`,
  favicon32: \`\${ROJ_WEB_BASE}/favicon-32.png\`,
  appleTouchIcon: \`\${ROJ_WEB_BASE}/apple-touch-icon-180.png\`,
  icon192: \`\${ROJ_WEB_BASE}/icon-192.png\`,
  icon512: \`\${ROJ_WEB_BASE}/icon-512.png\`,
  maskable512: \`\${ROJ_WEB_BASE}/maskable-512.png\`,
} as const;
`;
  writeFileSync(join(pkg, 'src', 'roomofjeans.ts'), ts);

  // ---------------------------------------------------------------- copies into the apps
  const webFiles = [
    ...INTRO_SIZES.map((s) => `intro-${s}.webp`),
    ...LOADER_SIZES.map((s) => `loader-${s}.webp`),
    ...STICKER_SIZES.map((s) => `sticker-${s}.webp`),
    ...LOGO_SIZES.flatMap((s) => [`logo-${s}.png`, `logo-${s}.webp`]),
    ...MARK_SIZES.map((s) => `mark-${s}.png`),
    'mark-tile-32.png', 'mark-tile-64.png', 'mark-tile-128.png',
    'favicon-32.png', 'apple-touch-icon-180.png', 'icon-192.png', 'icon-512.png', 'maskable-512.png',
  ];
  for (const app of ['web', 'admin']) {
    const dir = join(repo, 'apps', app, 'public', 'brand', 'roomofjeans');
    rmSync(dir, { recursive: true, force: true });
    mkdirSync(dir, { recursive: true });
    for (const f of webFiles) copyFileSync(join(out, f), join(dir, f));
  }
  const mob = join(repo, 'apps', 'mobile');
  const mobDir = join(mob, 'assets', 'brand', 'roomofjeans');
  rmSync(mobDir, { recursive: true, force: true });
  mkdirSync(mobDir, { recursive: true });
  for (const f of ['intro-512.webp', ...LOADER_SIZES.map((s) => `loader-${s}.webp`), ...STICKER_SIZES.map((s) => `sticker-${s}.webp`), 'logo-512.png', 'logo-256.png', 'mark-128.png', 'mark-tile-128.png']) copyFileSync(join(out, f), join(mobDir, f));

  await nativeMobile(mob, contentPng);
  console.log('done.');
}

// ------------------------------------------------------------------ Android + iOS native files
async function nativeMobile(mob: string, contentPng: Buffer) {
  const res = join(mob, 'android', 'app', 'src', 'main', 'res');
  const densities = { mdpi: 1, hdpi: 1.5, xhdpi: 2, xxhdpi: 3, xxxhdpi: 4 } as const;
  for (const [d, k] of Object.entries(densities)) {
    const dir = join(res, `mipmap-${d}`);
    mkdirSync(dir, { recursive: true });
    // Legacy launcher icon: the sticker itself.
    await resizeLogo(Math.round(48 * k)).png({ compressionLevel: 9 }).toFile(join(dir, 'ic_launcher.png'));
    // Adaptive foreground: 108 dp canvas; content inside the 66 dp safe circle.
    writeFileSync(join(dir, 'ic_launcher_foreground.png'), await onSquare(contentPng, Math.round(108 * k), 0.43, null));
    // Launch logo (pre-Android-12 window background), SPLASH_BOX dp. xxxhdpi would upscale the 512 px source:
    // Android scales the xxhdpi file instead.
    if (d !== 'xxxhdpi') {
      const ddir = join(res, `drawable-${d}`);
      mkdirSync(ddir, { recursive: true });
      await resizeLogo(Math.round(SPLASH_BOX * k)).png({ compressionLevel: 9 }).toFile(join(ddir, 'launch_logo.png'));
      // Android 12+ SplashScreen icon: 288 dp canvas (the system masks it to a 192 dp circle).
      writeFileSync(join(ddir, 'splash_icon.png'), await onSquare(await resizeLogo(Math.round(SPLASH_BOX * k)).png().toBuffer(), Math.round(288 * k), SPLASH_BOX / 288, null));
    }
  }
  mkdirSync(join(res, 'mipmap-anydpi-v26'), { recursive: true });
  writeFileSync(
    join(res, 'mipmap-anydpi-v26', 'ic_launcher.xml'),
    `<?xml version="1.0" encoding="utf-8"?>
<!-- GENERATED by packages/brand/scripts/generate-roomofjeans.ts -->
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background" />
    <foreground android:drawable="@mipmap/ic_launcher_foreground" />
</adaptive-icon>
`,
  );
  writeFileSync(
    join(res, 'values', 'brand_colors.xml'),
    `<?xml version="1.0" encoding="utf-8"?>
<!-- GENERATED by packages/brand/scripts/generate-roomofjeans.ts -->
<resources>
    <color name="ic_launcher_background">#000000</color>
    <color name="splash_background">#000000</color>
</resources>
`,
  );

  // iOS app icon set: black square + content (iOS applies the corner mask; no transparency allowed).
  const set = join(mob, 'ios', 'Runner', 'Assets.xcassets', 'AppIcon.appiconset');
  const contents = JSON.parse(readFileSync(join(set, 'Contents.json'), 'utf8')) as { images: { size: string; scale: string; filename: string }[] };
  for (const img of contents.images) {
    const px = Math.round(parseFloat(img.size) * parseInt(img.scale, 10));
    writeFileSync(join(set, img.filename), await sharp(await onSquare(contentPng, px, 0.66, '#000000')).flatten({ background: '#000000' }).png({ compressionLevel: 9 }).toBuffer());
  }
  // iOS launch image: the static logo at SPLASH_BOX pt.
  const li = join(mob, 'ios', 'Runner', 'Assets.xcassets', 'LaunchImage.imageset');
  for (const [name, k] of [['LaunchImage.png', 1], ['LaunchImage@2x.png', 2], ['LaunchImage@3x.png', 3]] as const) await resizeLogo(SPLASH_BOX * k).png({ compressionLevel: 9 }).toFile(join(li, name));
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});

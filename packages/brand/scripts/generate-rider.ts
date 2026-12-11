/**
 * Room Of Jeans Rider — app icon and launch assets for apps/rider. Deterministic and re-runnable:
 *
 *   pnpm --filter @smartwear/brand gen:rider        (after gen:roomofjeans)
 *
 * Reads   packages/brand/assets/roomofjeans/{icon-1024.png, adaptive-foreground.png, logo-512.png}
 *         (the outputs of generate-roomofjeans.ts) and apps/mobile's generated launch drawables
 * Writes  packages/brand/assets/rider/*                 the rider icon in every size
 *         apps/rider/assets/brand/roomofjeans/*        the same Flutter brand files as the customer app
 *         apps/rider/android|ios/…                     launcher icons (sticker + gold scooter badge) and launch screens
 *
 * The badge is a gold disc with a black scooter, top-right (clear of the lettering), inside the platform safe zones so the OS masks never
 * clip it. Splash and intro are the customer app's (same sticker, same gold loader).
 */
import sharp from 'sharp';
import { copyFileSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const pkg = join(here, '..');
const repo = join(pkg, '..', '..');
const roj = join(pkg, 'assets', 'roomofjeans');
const out = join(pkg, 'assets', 'rider');
const rider = join(repo, 'apps', 'rider');
const mobile = join(repo, 'apps', 'mobile');
const GOLD = '#B8955A';
const GOLD_LIGHT = '#E2C98F';

/** Gold disc + black scooter (original drawing), `size` px square. */
function badgeSvg(size: number): Buffer {
  return Buffer.from(`<svg xmlns="http://www.w3.org/2000/svg" width="${size}" height="${size}" viewBox="0 0 100 100">
  <defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="${GOLD_LIGHT}"/><stop offset="1" stop-color="${GOLD}"/></linearGradient></defs>
  <circle cx="50" cy="50" r="48" fill="#000"/>
  <circle cx="50" cy="50" r="44" fill="url(#g)"/>
  <g fill="none" stroke="#0B0B0C" stroke-width="6" stroke-linecap="round" stroke-linejoin="round">
    <circle cx="29" cy="64" r="9"/>
    <circle cx="72" cy="64" r="9"/>
    <path d="M38 64 H58 L64 44 H70"/>
    <path d="M64 44 L72 64"/>
    <path d="M30 52 H46 L50 60"/>
    <path d="M64 44 L60 33 H54"/>
  </g>
</svg>`);
}

/** `base` (square PNG) with the badge at `fraction` of its width, its centre at (cx, cy) as fractions. */
async function withBadge(base: Buffer, size: number, fraction: number, cx: number, cy: number, flatten = false) {
  const b = Math.round(size * fraction);
  const img = sharp(await sharp(base).resize(size, size, { kernel: 'lanczos3' }).png().toBuffer()).composite([
    { input: await sharp(badgeSvg(b)).png().toBuffer(), left: Math.round(size * cx - b / 2), top: Math.round(size * cy - b / 2) },
  ]);
  return (flatten ? img.flatten({ background: '#000000' }) : img).png({ compressionLevel: 9 }).toBuffer();
}

async function main() {
  mkdirSync(out, { recursive: true });
  const icon = readFileSync(join(roj, 'icon-1024.png'));
  const fg = readFileSync(join(roj, 'adaptive-foreground.png'));
  const logo = readFileSync(join(roj, 'logo-512.png'));

  // Square icon (App Store, Play listing): the black icon; badge in the upper-right (clear of the lettering), inside iOS's rounded mask.
  writeFileSync(join(out, 'icon-1024.png'), await withBadge(icon, 1024, 0.28, 0.73, 0.27, true));
  writeFileSync(join(out, 'icon-512.png'), await withBadge(icon, 512, 0.28, 0.73, 0.27, true));
  // Adaptive foreground (108 dp canvas, safe circle 66 dp → 0.195…0.805): badge kept inside it.
  writeFileSync(join(out, 'adaptive-foreground.png'), await withBadge(fg, 432, 0.16, 0.65, 0.35));
  // Legacy launcher (the sticker itself) with the badge.
  writeFileSync(join(out, 'legacy-512.png'), await withBadge(logo, 512, 0.3, 0.74, 0.27));

  // ---------------------------------------------------------------- Flutter brand files (same as the customer app)
  const flutterDir = join(rider, 'assets', 'brand', 'roomofjeans');
  rmSync(flutterDir, { recursive: true, force: true });
  mkdirSync(flutterDir, { recursive: true });
  for (const f of readdirSync(join(mobile, 'assets', 'brand', 'roomofjeans'))) copyFileSync(join(mobile, 'assets', 'brand', 'roomofjeans', f), join(flutterDir, f));

  // ---------------------------------------------------------------- Android
  const res = join(rider, 'android', 'app', 'src', 'main', 'res');
  const mres = join(mobile, 'android', 'app', 'src', 'main', 'res');
  const densities = { mdpi: 1, hdpi: 1.5, xhdpi: 2, xxhdpi: 3, xxxhdpi: 4 } as const;
  for (const [d, k] of Object.entries(densities)) {
    const dir = join(res, `mipmap-${d}`);
    mkdirSync(dir, { recursive: true });
    await sharp(readFileSync(join(out, 'legacy-512.png'))).resize(Math.round(48 * k), Math.round(48 * k), { kernel: 'lanczos3' }).png({ compressionLevel: 9 }).toFile(join(dir, 'ic_launcher.png'));
    await sharp(readFileSync(join(out, 'adaptive-foreground.png'))).resize(Math.round(108 * k), Math.round(108 * k), { kernel: 'lanczos3' }).png({ compressionLevel: 9 }).toFile(join(dir, 'ic_launcher_foreground.png'));
    if (d !== 'xxxhdpi') {
      const ddir = join(res, `drawable-${d}`);
      mkdirSync(ddir, { recursive: true });
      for (const f of ['launch_logo.png', 'splash_icon.png']) copyFileSync(join(mres, `drawable-${d}`, f), join(ddir, f));
    }
  }
  // Launch background, notification icon, colours: the customer app's (same brand).
  for (const f of ['drawable/launch_background.xml', 'drawable-v21/launch_background.xml', 'drawable/ic_notification.xml', 'values/brand_colors.xml', 'values/notification_colors.xml']) {
    mkdirSync(dirname(join(res, f)), { recursive: true });
    copyFileSync(join(mres, f), join(res, f));
  }
  for (const dir of readdirSync(mres).filter((x) => x.startsWith('values'))) {
    for (const f of readdirSync(join(mres, dir)).filter((x) => x === 'styles.xml')) {
      mkdirSync(join(res, dir), { recursive: true });
      copyFileSync(join(mres, dir, f), join(res, dir, f));
    }
  }
  mkdirSync(join(res, 'mipmap-anydpi-v26'), { recursive: true });
  writeFileSync(
    join(res, 'mipmap-anydpi-v26', 'ic_launcher.xml'),
    `<?xml version="1.0" encoding="utf-8"?>
<!-- GENERATED by packages/brand/scripts/generate-rider.ts -->
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background" />
    <foreground android:drawable="@mipmap/ic_launcher_foreground" />
</adaptive-icon>
`,
  );

  // ---------------------------------------------------------------- iOS
  const set = join(rider, 'ios', 'Runner', 'Assets.xcassets', 'AppIcon.appiconset');
  const contents = JSON.parse(readFileSync(join(set, 'Contents.json'), 'utf8')) as { images: { size: string; scale: string; filename?: string }[] };
  for (const img of contents.images) {
    if (!img.filename) continue;
    const px = Math.round(parseFloat(img.size) * parseInt(img.scale, 10));
    await sharp(readFileSync(join(out, 'icon-1024.png'))).resize(px, px, { kernel: 'lanczos3' }).flatten({ background: '#000000' }).png({ compressionLevel: 9 }).toFile(join(set, img.filename));
  }
  const li = join(rider, 'ios', 'Runner', 'Assets.xcassets', 'LaunchImage.imageset');
  const mli = join(mobile, 'ios', 'Runner', 'Assets.xcassets', 'LaunchImage.imageset');
  mkdirSync(li, { recursive: true });
  for (const f of readdirSync(mli)) copyFileSync(join(mli, f), join(li, f));
  console.log('rider assets →', out);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});

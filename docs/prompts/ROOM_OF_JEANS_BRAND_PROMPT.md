# ROOM OF JEANS — BRAND, SPLASH AND LOADER UPGRADE (fix prompt)

> Paste this whole document into the coding agent working in the `imanichizenga/smartwear` repository. It is written against the code as it stands at commit `f21686a` (Dec 3, 2026). Read it fully before touching anything.

---

## 0. MISSION AND THE ONE RULE

The business is now **Room Of Jeans**. You must:

1. Replace the brand identity (name, logo, app/web icons, splash, loader) in **all three surfaces**: the Flutter mobile app (`apps/mobile`), the Next.js customer web app (`apps/web`) and the Next.js admin (`apps/admin`).
2. Make the new brand the **default**, but **keep the current "SmartWear / Atelier A" brand fully working**. An admin can switch between the two in Admin → Settings, and every surface follows that choice.
3. Make every tappable icon, link and button in the **web** app (and the admin) show the custom loader while the next page or action is still loading. When loading ends, the icon must return to its original state. Improve button and page transitions on web while you are there.

**THE ONE RULE: do not redesign or restyle the existing UI.** No layout, spacing, typography, colour-token, copy or screen-structure changes beyond what this document lists. You only:

- swap brand assets and the brand name;
- swap the loader implementation behind the existing loader components;
- add the splash/intro experiences;
- add pending states and transitions to links and buttons.

If a change is not needed for one of those, do not make it. After each milestone, diff the screenshots against the "before" screenshots (§9) and revert any visual change you did not intend.

---

## 1. WHAT EXISTS TODAY (verified; build on this, don't rebuild it)

**Brand media pushed by the owner** — note that the folder is `docs/brands_media/` (plural), not `brand_media`:

| File | What it is | Facts |
|---|---|---|
| `RoomOfJeans_sticker_animated_512-1.webp` | **Animated intro logo**: gold lines draw the mark, then "ROOM OF JEANS" and an underline appear, on a black rounded "sticker" with a white rim | 512×512 RGBA, 43 frames, ≈3.1 s, loops forever (`loop=0`), 227 KB |
| `RoomOfJeans_loader_512.webp` | **Loader**: gold mark only (no text), transparent background, strokes trace and glow, then fade | 512×512 RGBA, 59 frames at ~30 fps, ≈1.96 s loop, **1.0 MB (far too heavy to ship as-is)** |
| `RoomOfJeans_sticker_512(1).png` | **Static logo**: the final frame of the intro (black sticker, white rim, gold mark, white "ROOM OF JEANS" + underline) | 512×512 RGBA, 47 KB. The filename contains `(1)`, so rename it when you copy it |

**Gold palette sampled from the logo** (use these; do not invent another gold):
`#8A6424` (deep shadow) · `#A07731` · `#B68A39` · `#BD9447` (mid) · `#C79F52` · `#DBB562` (highlight) · `#F3D88A` (glint, seen in the animation). The black is `#000000` and the rim and text are `#FFFFFF`.

**Current brand system ("Atelier A", which becomes the *legacy* brand):**
- `packages/brand/src/loader.ts` and `wordmark.ts` hold the A geometry, timing, `LOADER_SIZES = { xs 16, sm 20, md 24, lg 48, xl 96 }`, and the `SMARTWEAR` wordmark. `packages/brand/assets/*` holds icons and splash images, and `scripts/generate-assets.ts` generates them.
- **Mobile (Flutter, not Expo):**
  - `lib/brand/a_loader.dart` has `ALoader` (a CustomPainter). It is used through `lib/ui/pressable.dart` (`PendingAction` mixin with a 300 ms minimum, `PendingSwap`, `PressableLink`, `SwButton`, `SwIconButton`) and directly in about 12 feature files.
  - `lib/features/shell/splash.dart` shows the `xl` A plus the text `SMARTWEAR`. The router starts at `/splash` and leaves it as soon as `sessionProvider.ready`.
  - The text `SMARTWEAR` is also hard-coded in `features/auth/auth_screens.dart:69` and `features/home/home_screen.dart:61`. `app.dart:35` sets `title: 'SmartWear'`.
  - Native launch screens are the default empty Flutter ones: `android/app/src/main/res/drawable*/launch_background.xml` and `ios/Runner/LaunchScreen.storyboard`. The Android label and iOS `CFBundleDisplayName` are both "SmartWear".
  - Assets: `assets/brand/{icon,adaptive-icon,splash-light,splash-dark}.png`.
- **Web (`apps/web`):**
  - `components/ui/aloader.tsx` has `ALoader`/`ALoaderBlock` (inline SVG plus CSS keyframes in `app/globals.css` lines ~84–100).
  - `components/ui/button.tsx` has `PendingSwap` and `SwButton` with pending states.
  - `components/ui/plink.tsx` has `PLink`. It only shows a loader when an `onNavigate` promise is passed.
  - **Gaps:** the tab bar and desktop header links in `components/shell/app-shell.tsx` are raw `next/link` with **no pending loader**. About 11 raw `<Link>`s and about 53 raw `<button>`s bypass the pending system.
  - Metadata says "SmartWear" (`app/layout.tsx`, `og/`, `seo.tsx`, `i18n.ts`). Icons are in `public/` plus `manifest.webmanifest`.
- **Admin (`apps/admin`):**
  - `components/brand/LoaderA.tsx` (`LoaderA`, `LoaderBlock`) and `components/brand/BrandMark.tsx` (`BrandMark`, `Wordmark` = "SMARTWEAR") are used in `components/layout/shell.tsx`.
  - `components/ui/app-link.tsx` (`AppLink` with `useLinkStatus` + `useMinimumPending` + top `RouteProgress`) and `components/ui/button.tsx` (`Button` with `pending`, `ActionButton`) already exist. That pattern is good: reuse it and copy it to web.
  - About 98 raw `<button>`s need auditing. App icons live in `app/icon.svg` and `app/apple-icon.png`.
- **Settings (database-driven):**
  - `apps/api/core/settings_schema.py` has `Branding` (`storeName` default "SmartWear", `accentLight/Dark`, `logoMediaId`…) and `PUBLIC_CONFIG_PICK`, served at `GET /v1/config/public`.
  - Admin form metadata is in `apps/admin/src/lib/settings-meta.ts` (`branding` group).
- **Housekeeping:** commit `e6462a0` added a stray **`package-lock.json` at the repo root**. This is a pnpm workspace, so delete it.

---

## 2. THE BRAND-VERSION SWITCH (database-driven, default = Room Of Jeans)

### 2.1 Backend
- In `Branding`, add `brandVersion: Literal["roomofjeans", "atelier"] = "roomofjeans"`, and add it to `PUBLIC_CONFIG_PICK["branding"]`.
- Change the `storeName` default to **"Room Of Jeans"**. Add a **data migration** that sets `branding.brandVersion = "roomofjeans"` when it is unset, and changes `storeName` from `"SmartWear"` to `"Room Of Jeans"` **only if it still equals the old default**. Never overwrite a value an admin typed.
- Optional overrides, all nullable: `brandIntroMediaId`, `brandLoaderMediaId`, `brandLogoMediaId`. When set, the apps use the uploaded media from S3/CDN instead of the bundled files. Bundled files are always the fallback.
- Add tests for schema defaults, the migration (both branches), and the public config output.

### 2.2 Admin UI (Settings → Business & branding)
- Show **Brand version** as two large visual option cards: "Room Of Jeans (default)" and "SmartWear Atelier (classic)". Each card has a live preview of its intro, loader and wordmark.
- Saving takes effect instantly through the existing settings cache invalidation.
- Add upload slots for the three override media, each with a preview and a "Use bundled default" reset.
- Keep the existing fields and layout of this page. Only add these controls.

### 2.3 Resolving the version in each client
- **One `useBrand()` / `brandProvider`** per app returns `{ version, name, logo, introSrc, loaderSrc }`. Every brand-dependent component reads only from it. No other file checks the version.
- **Mobile:** read `brandVersion` from the cached public config (already persisted). On the very first launch, before any config exists, use `roomofjeans`. A change made in Admin applies on the next screen render after the config refresh, and the splash uses the cached value at the next cold start.
- **Web/Admin:** read it server-side from the public config (cached with revalidation) so the first HTML is already correct and nothing flashes. Pass it down through context.
- **Build-time exceptions** cannot switch at runtime:
  - native app icons and names (Android `android:label`, iOS `CFBundleDisplayName`);
  - Android/iOS native launch screens;
  - store listing assets.

  These all become **Room Of Jeans**. Document this in `docs/CONFIGURATION.md`. For the web favicon and manifest, use `generateMetadata` plus a route-handler manifest that follows the setting.

---

## 3. ASSET PIPELINE (do this first, and do it well)

Extend `packages/brand` instead of creating a parallel system:

```
packages/brand/assets/roomofjeans/
  source/            (copies of the three originals, renamed: intro.webp, loader.webp, logo.png)
  intro-{256,384,512}.webp
  loader-{48,96,192}.webp          ← loader rendered at 2× the largest CSS/logical size it is shown at
  logo-{64,128,256,512}.png  + logo-{...}.webp
  icon-1024.png, adaptive-foreground.png, adaptive-background (#000000), favicon-32.png, favicon.svg?(only if faithful), apple-touch-icon-180.png, maskable-512.png
packages/brand/assets/atelier/      (move the current assets here — unchanged — so legacy stays intact)
```

- Write `packages/brand/scripts/generate-roomofjeans.ts` using `sharp` (animated WebP: `sharp(src, { animated: true })`). For tighter compression, call `img2webp`/`gif2webp` (libwebp) if it is available. The script must be deterministic and re-runnable, and it **copies the outputs into each app**: `apps/mobile/assets/brand/roomofjeans/…`, `apps/web/public/brand/roomofjeans/…`, and the admin's equivalent.
- **Size budgets.** Verify them in a test that fails the build if exceeded:
  - `loader-48` ≤ 60 KB, `loader-96` ≤ 140 KB, `loader-192` ≤ 320 KB;
  - `intro-384` ≤ 180 KB.

  The source loader is 1 MB. A naïve resize still gives about 93 KB at 64 px, so you must use:
  - lossy alpha (`-lossy -q 70 -alpha_q 80 -m 6`);
  - frame de-duplication;
  - if needed, decimating 30 fps to **24 fps** with durations recomputed so the loop still lasts about 1.96 s.

  Compare the result side by side with the original at 1× and 2× and make sure the motion and the glow still look identical to the eye.
- **Never upscale.** Keep the timing, loop flag (`loop=0` for the loader; the intro plays once, §4) and transparency.
- Icons:
  - The static logo already has a white rim and rounded corners. For **iOS and adaptive Android icons**, generate a version **without** the outer rim and corner radius: the black square with the gold mark and text, safe-zone padded (the OS applies its own mask).
  - Small favicons (≤32 px) should use the **mark only**, without the text, because the text is unreadable that small. Crop the mark from the logo.
- Wire the outputs: `pubspec.yaml` assets, Android `mipmap-*` plus adaptive icon XML, iOS `AppIcon.appiconset`, web `public/` plus manifest, and admin `app/icon.png` / `apple-icon.png`.

---

## 4. THE INTRO (animated logo when the app opens)

The intro is `intro.webp`: it plays **once** (≈3.1 s) and then **holds the final frame**. The final frame is identical to the static logo, which makes the hand-off seamless.

### 4.1 Mobile (Flutter)
1. **Native launch screen** (it cannot animate). Show a pure black `#000000` background with the **static logo** centred at exactly the size and position where the Flutter intro will draw its first frame.
   - **Android 12+:** use the SplashScreen API (`windowSplashScreenBackground` #000000, the icon, and `values-v31/styles.xml`). Older Android versions use `launch_background.xml`.
   - **iOS:** update `LaunchScreen.storyboard` (black background, centred image asset).
   - Use `flutter_native_splash` only if it produces exactly this. Otherwise edit the native files by hand.
2. **Flutter `SplashScreen`** (`lib/features/shell/splash.dart`):
   - Show the black background with the animated intro centred at the same rect, so the native → Flutter transition is invisible.
   - Write a small reusable `AnimatedWebp` widget on `ui.instantiateImageCodec`/`getNextFrame`. It must support `playOnce` + hold the last frame, `loop`, and an `onComplete` callback, plus `cacheWidth` sized to the device pixel ratio. `Image.asset` alone cannot play once.
   - `precacheImage` both the intro and the loader during startup.
   - **Timing:** the splash leaves when **both** the session is ready **and** the intro has completed. Cap it at 3.4 s. Tapping anywhere skips to the final frame and continues as soon as the session is ready. Keep the existing 1.2 s restore timeout logic.
   - Exit with a 250 ms fade/scale into the first screen, using the existing motion tokens.
   - With Reduce Motion on, show the static logo for about 600 ms.
   - Play the intro on **cold start only**. Do not play it on resume from background or on deep links that are already warm. A cold-start deep link (for example from a notification) plays the intro and then goes to the target route, which the router already supports through `/splash?next=`.
   - Status bar and navigation bar must be light-on-black during the splash, then return to the theme's style.
3. **Legacy brand:** when `brandVersion == atelier`, the Flutter splash shows the old `xl` A plus `SMARTWEAR`, exactly as today. The native launch screen stays Room Of Jeans, as documented.

### 4.2 Web (customer app) — "when someone taps a link to open the app"
- Add a **boot splash overlay** that is in the **server-rendered HTML** (in `app/layout.tsx`, before `<Providers>`). It is pure HTML/CSS with an `<img src="/brand/roomofjeans/intro-384.webp" fetchpriority="high">` on black, plus a `<link rel="preload">` for the intro.
  - It must appear on the very first paint, even before JavaScript loads.
- Show it **once per browser session**, on the first document load, for any entry URL (including shared product links). An inline script checks `sessionStorage` and removes the overlay immediately on later full loads.
  - It must never cover client-side navigations.
- Dismiss when the intro has played (3.1 s) **and** the app has hydrated, capped at 3.4 s. Tap or any key skips it. Fade out over 300 ms, then remove the overlay from the DOM.
  - With `prefers-reduced-motion`, show the static logo for 500 ms.
- **SEO and performance:**
  - The overlay is `aria-hidden` and the page content renders underneath, so crawlers and LCP still see the real page.
  - Skip the overlay for bots (user agent check on the server) and when `?nosplash=1` is present.
  - Make sure it causes no layout shift.
- PWA: update `manifest.webmanifest` with name and short_name "Room Of Jeans", background_color and theme_color for the splash `#000000`, and the new icons including maskable ones. This gives installed-PWA launches a native-like splash.

### 4.3 Admin
- Use the same boot overlay pattern (once per session, at sign-in and on the first load of the dashboard), but shorter: cap it at 2.2 s and let a tap skip it.
- Replace `BrandMark` + `Wordmark` in the sidebar with the brand-aware versions (§5).

---

## 5. THE LOGO AND THE MOVING-COLOUR WORDMARK

After the app opens, the brand shows the static **logo** (`logo.png`) together with the name **Room Of Jeans**, written with a **moving gold colour** that matches the logo.

- **`BrandWordmark` component** (one per platform, reading `useBrand()`):
  - Text: `ROOM OF JEANS`, all caps to match the logo lettering. The existing bold sans (Manrope 700) with the same tracking the current wordmark uses (`0.28–0.32em`), so it sits exactly where `SMARTWEAR` sat today with no layout change.
  - **Moving colour:** a gold gradient built from the palette in §1 that sweeps across the letters in a continuous, slow, luxurious loop (≈3.5 s, linear, seamless).
    - Web: `background-clip: text` with an animated `background-position` on a 200%-wide gradient.
    - Flutter: `ShaderMask` + `LinearGradient` with an animated `GradientTransform`, wrapped in a `RepaintBoundary`, driven by one controller that **pauses when the widget is offscreen or the app is in the background**.
  - **Contrast:**
    - On dark surfaces use the bright ramp `#B68A39 → #DBB562 → #F3D88A → #DBB562 → #B68A39`.
    - On light ivory surfaces use the deep ramp `#7A5A1E → #A07731 → #C79F52 → #A07731 → #7A5A1E` so the text stays readable (≥ 4.5:1 for the darkest stop, ≥ 3:1 overall at this size).
    - On photography (the Welcome hero) use the bright ramp plus the existing text shadow or scrim.
  - With Reduce Motion: a static gradient with no movement.
  - Legacy brand: render the existing `SMARTWEAR` wordmark unchanged.
- **Where it goes** (replace only what is there today):
  - Mobile: Home app bar (`home_screen.dart:61`), Welcome screen (`auth_screens.dart:69`), Splash legacy branch, app title.
  - Web: desktop header wordmark (`app-shell.tsx:99`), welcome/auth screen.
  - Admin: sidebar (`shell.tsx:28-29`; the collapsed state shows the mark-only logo), login heading eyebrow.
- **Logo usage:** wherever the old `BrandMark` or icon appears as a logo, show the new static logo at the same box size: the mark-only crop at ≤ 40 px, the full sticker at larger sizes.
- **Name strings:** replace user-facing "SmartWear" with the resolved brand name: `useBrand().name`, i.e. `branding.storeName`. This covers metadata titles and templates, the OG generator (`apps/web/src/app/og/`), `seo.tsx`, i18n strings in both `apps/web/src/lib/i18n.ts` and the Flutter `l10n`, the "Could not reach …" errors, the admin title "Room Of Jeans Admin", and SMS/push/email notification templates in the DB seed defaults.
  - **Do not rename code identifiers, package names (`@smartwear/*`), bundle IDs, the Dart package `smartwear`, API paths, the database, domains or env vars.** Changing those breaks builds and installs and is out of scope. List them in `docs/DECISIONS.md` as intentionally unchanged.

---

## 6. THE LOADER (everywhere a wait happens)

Replace the **implementation** behind the existing loader components. Keep their **public APIs and every call site** as they are:

| Platform | Component to keep (same props) | New behaviour |
|---|---|---|
| Mobile | `ALoader(size, color, backdrop, semanticLabel)` in `lib/brand/a_loader.dart` | If `roomofjeans`: renders `loader.webp` with the `AnimatedWebp` widget, looping, at `size.px`. If `atelier`: the existing painter, untouched (move it to `_AtelierLoader`). |
| Web | `ALoader` / `ALoaderBlock` in `components/ui/aloader.tsx` | `<img src=loader-{48|96|192}.webp>`, choosing the variant by size × 2 DPR. Same span wrapper, role/aria and `backdrop`. If `atelier`: the existing SVG. |
| Admin | `LoaderA` / `LoaderBlock` in `components/brand/LoaderA.tsx` | Same as web. |

Details:
- **Sizes:** keep `LOADER_SIZES`. The new mark is detailed, so at `xs (16)` and `sm (20)` let the image render at up to 1.25× its slot, centred, with `overflow: visible` / `OverflowBox`, so it stays legible **without changing the layout box**. Check legibility at every size on a real-DPR screenshot.
- **Colour:** the new loader is gold with its own colours, so ignore `color`/`currentColor` for `roomofjeans`. On the **premium (gold) button** and any gold surface it would vanish: render it on a small round `#000000` (90% opacity) backdrop inside the same box. On ink/black buttons and on light surfaces it reads well as-is (verify both themes).
- **Performance:**
  - The web `<img>` uses `decoding="async"` and the same URL everywhere so the browser decodes it once.
  - Preload `loader-48` on web and admin, and `precacheImage` it on mobile at startup, so the **first** tap never shows an empty slot.
  - In Flutter, use one shared decoded codec / frame cache for all loader instances of the same size (a small `LoaderFrames` cache), or at least `cacheWidth`, so 20 loaders on a screen do not decode 20 × 512 px frames.
  - Pause loaders that are offscreen.
- **Reduce Motion:** the static logo mark with the existing gentle opacity pulse (`REDUCED_MOTION_PULSE`).
- **Accessibility:** keep the existing `role="status"`/`aria-busy`/semantics behaviour.
- Full-screen waits — Flutter `payment_wait_screen.dart`, the "finding your rider" state in `tracking_screen.dart`, web/admin `loading.tsx` / `LoaderBlock` — use the `xl`/`lg` loader exactly where they use the A today.
- Skeletons for list placeholders stay as they are.

---

## 7. LINKS AND BUTTONS: THE ICON BECOMES THE LOADER, THEN COMES BACK

The rule for **mobile, web and admin**: when the user taps any icon, link, tab or button and the result is **not on screen yet** (route still loading, data still fetching, mutation running), **that control's icon is replaced in place by the loader at the same size**, the control is disabled against double taps, and when loading ends **the original icon returns** (150 ms cross-fade, minimum 300 ms visible). This already exists in `PendingSwap`/`SwButton`/`SwIconButton` (mobile), `SwButton`/`PendingSwap` (web) and `Button`/`AppLink` (admin). Your job is to make it **universal and reliable**:

### 7.1 Web (`apps/web`) — the main gap
1. **Create `NavLink`:** the web equivalent of admin's `AppLink`. It is a `next/link` with an optional `icon`, uses `useLinkStatus()` + a minimum-pending hook, swaps the icon for `ALoader` while pending, and reports to a thin gold top `RouteProgress` bar. Port `apps/admin/src/lib/nav-progress.tsx` and `use-pending` rather than inventing a new pattern.
2. **Tab bar and header** (`components/shell/app-shell.tsx`):
   - Each of the 5 tab icons and the desktop header links (including wishlist) becomes a `NavLink`.
   - The pressed tab's icon becomes the loader until the new route has rendered. The gliding selection pill keeps working exactly as it does now.
3. **Programmatic navigation** from buttons (`router.push` in `onPress`): wrap it in `startTransition` and drive the button's pending flag from `useTransition`'s `isPending`, so the loader stays until the destination has actually rendered, not just until the click handler returns. Add a helper `useNavigate()` returning `[navigate, pending]` and use it everywhere `router.push`/`replace` follows a tap.
4. **`PLink` cards** (product cards and similar) should also use `useLinkStatus` so the frosted card loader shows on every navigation, not only when `onNavigate` is passed. Keep the prefetch-on-press behaviour.
5. **Audit every raw `<Link>` (~11) and `<button>` (~53):**
   - Navigations → `NavLink`/`PLink`.
   - Async actions → `SwButton`/`SwIconButton` with `onPress` returning a promise.
   - Purely local toggles (accordion, quantity stepper UI, theme switch) can stay as they are, but give them the shared press feedback.
   - Add an ESLint `no-restricted-imports` rule for `next/link` outside `components/ui/*`, as the admin already does.
6. **Transitions and feel** (additive; no restyling):
   - Page transitions with the **View Transitions API** (`experimental.viewTransition` in Next 16 / React `<ViewTransition>`): a short fade-through for tab switches, and a shared-element morph from product card image to product hero. Fall back to the existing `sw-page` fade.
   - Buttons:
     - press feedback scale to 0.97 with 120 ms ease-out (extend the existing `.press` class);
     - hover lift only on `(hover: hover)` devices;
     - visible `:focus-visible` ring in the accent colour;
     - disabled and pending states that look different from each other.
   - Respect `prefers-reduced-motion` everywhere.
7. **"Feels native" on phones, still beautiful on desktop.** Behaviour only; the layouts stay as they are:
   - `-webkit-tap-highlight-color: transparent`; `touch-action: manipulation`; `overscroll-behavior-y: none` on the app shell; `100dvh` instead of `100vh`; safe-area insets respected (`env(safe-area-inset-*)`, already `viewportFit: cover`); `user-select: none` on controls only.
   - No 300 ms delays. Inputs at ≥ 16 px so iOS doesn't zoom.
   - `theme-color` per route (black during the boot splash).
   - Desktop: keep the current responsive header. Make sure every hover/focus state exists and that the content is centred at max width. Check 390, 768, 1280 and 1920 px.

### 7.2 Admin
- Audit about 98 raw `<button>`s. Every async or navigation one must go through `Button pending` / `ActionButton` / `AppLink`, or through a `useNavigate()` transition helper for `router.push`.
- Sidebar items already use `AppLink`. Check that the collapsed sidebar shows the loader in the icon slot.

### 7.3 Mobile
- Grep for raw `IconButton(`, `GestureDetector(` and `InkWell(` (about 70 today).
  - Any that **navigate or run async work** must use `PressableLink`/`SwIconButton`/`SwButton`, so the icon swaps to the loader.
  - For navigation taps, the `onTap` future should **prefetch the destination's primary query** (Riverpod `ref.read(provider.future)` with a 1.5 s timeout) before `context.push`. The loader stays in the icon until the next screen can render with data, and then the icon returns.
  - Bottom-tab taps to an already-loaded tab are instant (no loader).
- **"Very native":** keep everything as it is unless it is missing:
  - Platform-correct page transitions: Cupertino swipe-back on iOS, predictive back on Android 14+ (`PredictiveBackPageTransitionsBuilder`).
  - Platform scroll physics.
  - Haptics on the primary actions that already have them.
  - Status and nav bar colours that follow each screen.
  - Edge-to-edge (already on).

---

## 8. QUALITY BAR AND GUARDRAILS

- **Do not touch:** layouts, colour tokens (except adding the brand gold ramp tokens), fonts, copy (other than brand-name strings), screen structure, API behaviour, the database schema (except the settings fields and the migration), or package and bundle identifiers.
- **One source of truth:** the brand version is read only via `useBrand()`/`brandProvider`. Asset paths come only from a generated manifest (`packages/brand/src/roomofjeans.ts` exporting sizes, durations and paths, consumed by web and admin, plus a generated Dart file in the same style as the existing `geometry.g.dart`).
- Legacy (`atelier`) must look **pixel-identical to today**. Add a test or screenshot comparison proving it.
- Performance budgets:
  - Flutter startup must not regress by more than 50 ms before the first frame (measure with `--trace-startup`).
  - Web LCP must not regress; the overlay must not count as LCP (check with Lighthouse with and without `?nosplash=1`).
  - Loaders must hold 60 fps while scrolling lists that show them.
- Tests:
  - brand package: budgets, manifest, version resolution;
  - API: settings default, migration, public config;
  - web: Playwright — first visit shows the boot overlay once, it is skipped on the second load, clicking a tab shows the loader in that tab's icon and then the icon returns, `?nosplash=1` works, switching the setting to `atelier` restores the old loader and wordmark;
  - admin: same switch test plus sidebar link pending;
  - Flutter: widget tests for `AnimatedWebp` (play once → `onComplete`, hold last frame), `ALoader` per version, `PendingSwap` restoring the icon, and `BrandWordmark` pausing when not visible.
- Remove the stray root `package-lock.json`. Run `pnpm -w typecheck lint test`, `uv run pytest -q`, and `flutter analyze && flutter test`. All must pass.
- Update `docs/DECISIONS.md` (brand switch, build-time exceptions, identifiers intentionally not renamed) and `docs/CONFIGURATION.md` (Brand version setting, override uploads, how to regenerate assets).

---

## 9. MILESTONES (each ends with: run it, take screenshots, compare, fix)

0. **Baseline:** take "before" screenshots of the mobile Welcome, Home, a product page, Bag and Checkout (light and dark), the web at 390 and 1440 px for the same screens, and the admin dashboard, settings and orders. Save them in `docs/screenshots/before-brand/`.
1. **Assets:** generation script, budgets test, copy into the apps, icons wired. Delete the root `package-lock.json`.
2. **Switch:** settings field, migration, admin Brand version UI, and `useBrand()`/`brandProvider` in all three apps.
3. **Loader:** new implementations behind `ALoader`/`LoaderA` (both versions) and the Flutter `AnimatedWebp` with shared frame cache.
4. **Intro:** native launch screens, Flutter splash hand-off, web and admin boot overlays, PWA manifest.
5. **Wordmark and name:** `BrandWordmark` with the moving gold, logo swaps, brand-name strings, metadata, OG images.
6. **Pending everywhere:** web `NavLink`, tabs, `useNavigate`, button audit, transitions and native-feel CSS; admin and mobile audits.
7. **Verification:**
   - Record short screen captures: mobile cold start (intro → Home), a tab tap showing the loader in the icon and the icon coming back, web first visit on a phone viewport and on desktop.
   - Take "after" screenshots and diff them against the baseline. Only the brand elements may differ.
   - Switch to `atelier` and confirm that everything matches the baseline exactly.
   - Commit on a feature branch with clear messages. Do not push to `main` unless asked.

## 10. DEFINITION OF DONE
- Opening the mobile app or the web app (including from a shared link) shows the **animated Room Of Jeans intro** once, then the app. The **static logo** and the **moving-gold "ROOM OF JEANS" wordmark** appear where the old brand was.
- Every icon, link, tab and button that waits shows the **Room Of Jeans loader** in place of its icon, and the icon returns when the wait ends. This holds on mobile, web and admin.
- Admin → Settings → Business & branding → **Brand version** switches all three surfaces between **Room Of Jeans (default)** and **SmartWear Atelier (classic)**. The classic version looks exactly as it did before.
- No unintended UI changes. All budgets and tests pass. The docs are updated.

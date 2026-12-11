# ROOM OF JEANS — HERO CAROUSEL, LABELLED CATEGORIES BUTTON, BAG PROMO FIELD, DESKTOP DISCOVER (fix prompt)

> Paste this into the coding agent working in `imanichizenga/smartwear`. Written against `main` at `118e6b0` (Dec 7, 2026). Scope: the four fixes below, in the Flutter app (`apps/mobile`) and the customer web app (`apps/web`), plus the small API/admin pieces listed. Do **not** change anything else.

**Rules:**
- Keep the design system: tokens, kit components, `SwMotion` curves, and **only our gold loader**.
- English and Swahili strings. Reduce Motion fallbacks. Light and dark.
- Before and after screenshots of every changed screen:
  - mobile: 360 and 390, text scale 1.0 and 1.3;
  - web: 390, 1024, 1440, 1920.
- Compare them and fix any regression.

---

## 1. HERO CAROUSEL — ONE FULL-WIDTH SLIDE AT A TIME

**Problem (verified):**
- Mobile `_Hero` (`apps/mobile/lib/features/home/home_screen.dart:226`) uses `PageController(viewportFraction: 0.88)` with `padEnds: false`.
- Web `Hero` (`apps/web/src/screens/home.tsx:240`) renders slides at `w-[88%] md:w-[72%] lg:w-[64%]`.
- On both, the next slide peeks in **with its text**, so the customer sees half a headline ("ce…", "DIS…"). See `docs/screenshots/header-menu/after/hm-390-10-1-home-light.png`.

**Fix:** a **full-width carousel showing one slide at a time.** No peeking neighbour.

- **Mobile:**
  - `viewportFraction: 1.0`.
  - The slide spans the content width with the page's side margins (`SwSpace.s5`), keeping the current 4:5 ratio and small radius.
  - The neighbour is fully off-screen and only appears during a swipe.
- **Web:**
  - Phones/tablets (< 1024 px): the same as mobile (4:5, one slide).
  - Desktop: one slide across the full content width (current max content width), 16:7 aspect (max height 560 px), with **← → arrow buttons** that appear on hover/focus at the slide edges. These are the existing round frosted arrow style from the rails.
- **Swipe hint without cut text:** the first time Home shows, the active slide performs a single gentle "peek" nudge (translateX −24 px and back, 600 ms, on the first build only, skipped with Reduce Motion), so people learn it swipes.
- **Progress indicator** (replaces the current dash dots, same position and width):
  - **segmented bars** (one per slide, 2 dp tall, gaps 4 dp);
  - the active bar **fills over the auto-advance duration**, like stories;
  - finished bars are `ink`, upcoming ones `hairline`;
  - tapping a bar jumps to that slide.
- **Behaviour:**
  - Infinite loop (the last slide → the first, without rewinding through the others).
  - Auto-advance keeps the admin's `autoAdvanceMs`. It **pauses** while the finger is down, while the slide is off-screen, while the app/tab is in the background, and with Reduce Motion.
- **Slide animation (premium, consistent with the brand):**
  - Keep the existing parallax.
  - Add a slow **Ken Burns** zoom (scale 1.00 → 1.06 over the slide's duration) on the active slide only.
  - The **text block (eyebrow, title, subtitle, CTA) staggers in** each time a slide settles: fade + rise 10 dp, 60 ms stagger, using the `Reveal` pattern. It fades out quickly when the slide leaves.
  - Reduce Motion: plain cross-fade, no zoom.
- The skeleton matches the new full-width slide (no peeking skeleton).
- Tests:
  - only one slide's text is visible at rest at both widths;
  - auto-advance pauses on touch;
  - the loop wraps from last to first;
  - the progress bar fills.

---

## 2. CATEGORIES BUTTON — ADD A LABEL, KEEP ONE CONSISTENT ANIMATION

**Problem:**
- The header hanger (`apps/mobile/lib/features/home/categories_menu.dart`, `apps/web/src/components/home/categories-menu.tsx`) has **no text label**.
- The one-time "Categories are here" tooltip and the swing nudge help, but an unlabelled icon is still hard to understand. Best practice (Nielsen Norman Group and others): icons for navigation should carry a visible label.
- The bottom tabs are now labelled, so the header should match.

**Fix (mobile and web phone header):**
- Show **a short label under the icon**: **"Categories"** (Swahili: **"Aina"**). Use the **same style and size as the tab-bar labels** (≈ 10–11 sp, w600, `ink` when active, `muted` otherwise) so header and tab bar read as one system. Keep the hit area at least 44 × 44.
- For consistency, also give the **wishlist heart** a label under it: **"Wishlist"** (Swahili: **"Vipendwa"**). Its count badge stays on the icon.
- Make the header tall enough for icon + label without crowding the logo and wordmark: from 56 dp to **60 dp**, or tighten the icon to 22 dp. Pick whichever matches the tab bar best, and check it at 360 dp and text scale 1.3:
  - labels never wrap;
  - clamp the label's text scale at 1.15;
  - if the wordmark has to ellipsise, it may.
- **Drop the ⌄ caret.** The label now explains the button, and the caret becomes noise.
- **Desktop web top bar:** show the icon with the label **beside it** ("Categories") in the same style as the desktop nav pills, since there is room.
- **Animation (one consistent motion language):** keep the existing swing nudge (hanger swings from its hook, damped, up to 3 per session until first use, then one quiet swing per session). Align it with the brand:
  - During each swing, a **moving-gold sweep** passes across the **label** using the **same gold gradient and timing as the animated wordmark** (`BrandWordmark` / `packages/brand/src/gold.ts`). The label shimmers gold, then settles back to its normal colour.
  - Press: the hanger dips 2 dp with the standard press scale.
  - Open: the existing hanger → × morph. The label changes to **"Close"** (Swahili "Funga") with a 120 ms cross-fade.
  - Reduce Motion: no swing and no sweep; a single opacity pulse of the label.
- Keep the one-time hint tooltip, but now that the label exists, show it **only** if the user hasn't opened the menu after 2 sessions.
- Tests: the label is rendered on mobile and web phone; the desktop shows the label beside the icon; the label reads "Close" while open; nothing overflows at 360 dp / 1.3.

---

## 3. BAG — REMOVE THE PROMO CODE FIELD

**Current:**
- Mobile `_Promo` (`apps/mobile/lib/features/bag/bag_screen.dart:48`, class at `:272`) and web `Promo` (`apps/web/src/screens/bag.tsx:65`, function at `:227`) show an "Enter promo code" input + Apply in the Bag.
- A visible code box makes shoppers leave to hunt for codes and lowers conversion, so remove it.

**Fix (database-driven):**
- Add `checkout.promoCodeEntry: "hidden" | "bag" | "checkout"`, **default `"hidden"`**, in `core/settings_schema.py` (expose it in `PUBLIC_CONFIG_PICK`). Label it in `settings-meta.ts`: "Where customers can type a promo code".
- `hidden` → no code field anywhere. In the Bag, remove the field **and its spacing/divider** so the summary moves up cleanly (no empty gap). `bag` → today's behaviour. `checkout` → a collapsed "Have a code?" text link in Checkout's summary, expanding to the field.
- **Keep promotions working without the field:**
  - **Already-applied promos still show** in the Bag summary as a line ("Promo WELCOME10 −TZS 5,000") with a small × to remove.
  - **Promo links:** opening `/bag?promo=CODE` (web) or the app deep link with `promo=CODE` applies the code automatically through the existing `applyPromo` API, then shows a toast "Code applied".
  - Push and SMS campaigns can use these links.
  - Admin → Marketing → Promos shows the shareable link for each code with a copy button.
- Do not remove any promo API, model or admin screen.
- Tests:
  - with the default setting there is no promo input on mobile or web;
  - the applied promo line still renders;
  - a promo deep link applies the code;
  - `bag` and `checkout` modes render the field in the right place.

---

## 4. DISCOVER ON LARGE SCREENS — A BIGGER VIDEO (WEB DESKTOP ONLY)

**Current:**
- `apps/web/src/screens/discover.tsx` sizes each look to `md:aspect-[9/16] md:h-[calc(100%-16px)]` inside `md:h-[calc(100dvh-65px)]`. On a 1440 × 900 screen the clip is a narrow column of about 456 × 810 px with large empty side areas (`docs/screenshots/header-menu/after/web-1440-discover-light.png`).
- **Mobile and tablet must not change.**

**Fix (≥ 1024 px wide only) — a "theatre" layout:**
- **More height for the video:**
  - On Discover at ≥ 1024 px, the top bar becomes a slim, translucent overlay that **auto-hides** after 2 s of no pointer movement (it reappears on mouse move or focus).
  - The video then uses the **full viewport height minus 24 px**: about 876 px tall on a 900 px screen, and about 1056 px on a 1080 px screen.
  - Rounded corners (`SwRadius.md`) and the existing large soft shadow are kept.
- **Native aspect ratio:** vertical clips stay 9:16 (height-driven). Square and landscape clips use their real aspect, up to the available width minus the side panel, so they become much larger instead of being boxed into 9:16.
- **Side panel on the right** (min-width 1280 px; 340–380 px wide, glass surface on the existing blurred backdrop). It shows:
  - the source chip and account;
  - the full caption;
  - **"Shop this look" product list always visible** (2-column product cards, using the existing card component). The Shop button no longer needs a sheet on desktop.
  - The like/save/share actions move into the panel as a horizontal row.

  Between 1024 and 1279 px, keep the actions on the video and use the sheet as today.
- **Navigation:**
  - ↑/↓ arrow keys and the mouse wheel move one look at a time (with the existing snap; debounce the wheel).
  - Up/down round buttons sit beside the video.
  - **M** toggles mute.
  - **F**, or an expand button in the video's top-right, enters **browser fullscreen** (Fullscreen API) with the video filling the screen. Esc exits.
- Transitions: when a new look becomes active, the side panel content cross-fades (150 ms) and the products stagger in. The video swaps with the existing snap scroll.
- **Check the two grey rings** visible in the middle of the clip in the 1440 screenshot (and the single ring in `docs/screenshots/mobile/20-discover-light.png`). If they are a UI element (a native play/poster or buffering indicator), remove them, or replace them with our `ALoader` behaviour. If they are part of the seed media, leave them and note it in the PR.
- Tests (Playwright):
  - at 1440 × 900 the active video is ≥ 850 px tall and the side panel is visible;
  - at 1920 × 1080 the video is ≥ 1000 px tall;
  - arrow keys change the look;
  - fullscreen toggles;
  - at 390 px and at 1023 px the layout is identical to before.

---

## 5. DEFINITION OF DONE
- The hero shows **one full-width slide at a time** on mobile and web. No half-cut text is ever visible. Segmented progress, Ken Burns zoom and staggered text make it feel premium.
- The categories button has a **visible label** ("Categories"/"Aina"), the wishlist matches ("Wishlist"/"Vipendwa"), and one consistent animation language: the swing, plus a moving-gold sweep shared with the wordmark.
- The Bag has **no promo code field** by default. Admin can choose to show it in the Bag or Checkout. Promo links still apply codes automatically, and applied promos still show.
- On web desktop, Discover videos are **much larger** (full-height theatre layout with a product side panel, native aspect, keyboard and fullscreen). Mobile and tablet are unchanged.
- All tests pass. Before and after screenshots attached.

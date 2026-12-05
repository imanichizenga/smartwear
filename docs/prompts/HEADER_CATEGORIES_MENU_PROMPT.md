# ROOM OF JEANS — CATEGORIES MENU IN THE HOME HEADER (fix prompt)

> Paste this into the coding agent working in `imanichizenga/smartwear`. Written against `main` at `1f4f56c` (Dec 5, 2026). Scope: **only the Home header and how categories are opened**, in the Flutter app (`apps/mobile`) and the customer web app (`apps/web`), plus the small API/admin pieces listed. Do not touch anything else.

---

## START HERE: LOOK AT THE MOCK-UP FIRST

**Before reading further, open the image `docs/prompts/assets/header-categories-menu.png` with your Read tool and study it.** It is the visual spec for this task. Match its layout, proportions, grouping and states. Where this text and the image disagree, the text wins on behaviour and the image wins on look.

What each panel shows (left to right):

1. **"1 · Today"**: the current header. The bell (circled in red) is removed. The chips row (dashed outline) under the header is removed from Home.
2. **"2 · New header"**: logo + gold wordmark, then the wishlist heart with its count, then the **hanger button with a tiny ⌄ caret** (dashed outline) where the bell was. The stories row now sits directly under the header. The **Profile tab carries a small gold dot** for unread notifications.
3. **"3 · Tap the hanger"** (gold frame = the main design):
   - the button turns into a **black circle with an ×**, and the page dims slightly;
   - a **floating rounded card** grows from the top-right under the button;
   - it has a small caps label "SHOP BY CATEGORY", then row groups split by thin dividers: **Women ›, Men ›, Kids ›** | **Shoes, Bags, Accessories, Beauty ›** | **New in, Sale, All categories**;
   - each row has a line icon on the left; the **›** appears only on categories that have subcategories;
   - the "Shoes" row shows the pressed state: its icon is replaced by **our gold loader** while the list loads.
4. **"4 · Tap 'Women ›'"**: the menu has closed and the **existing subcategory drawer** is open (title "Women", ×, 3-column image grid, New in / Best sellers / Sale chips, black "View all Women →" button).

The strip at the bottom compares the chosen **hanger + ⌄ icon** (recommended, implement this) with a "Shop ⌄" pill (**not** chosen; it squeezes the wordmark on 360 dp phones).

---

## 0. GOAL

1. **Remove the notifications bell from the Home header** on mobile and on web (phone header and desktop top bar). Notifications stay reachable from Profile → Notifications, and `/notifications` deep links keep working.
2. **Put a categories button where the bell was.** It is a **hanger icon with a tiny ⌄ caret**. Tapping it opens a **floating categories menu** styled like an X/Twitter-style popover: a rounded floating card anchored to the button's top-right, with icon + label rows, grouped by dividers.
3. **Remove the inline category bar under the header.** The stories row moves up directly under the header.
4. A category **with subcategories** → the menu closes and the **existing subcategory drawer** opens. A category **without** subcategories → our gold loader replaces that row's icon while the first page prefetches, then the list opens and the menu closes.

**Rules:**
- Keep everything else on Home exactly as it is: logo, animated sticker, gold wordmark, wishlist with count, stories, posts rail, hero, rails, tab bar.
- Use only the existing tokens and kit components (`context.sw`, `context.type`, `SwSpace`, `SwRadius`, `SwMotion`, `SwIconButton`, `PressableLink`, `ALoader`; on web, the matching CSS tokens and `NavLink` / `PendingSwap`).
- **Only our loader.**
- English and Swahili strings. Reduce Motion fallbacks. Light and dark.
- Before and after screenshots (390 and 360 widths, text scale 1.0 and 1.3, light and dark) of Home closed, the menu open, and the drawer. Compare them and fix any regression.

---

## 1. WHAT EXISTS TODAY (verified)

- **Mobile header:** `_HomeHeader` in `apps/mobile/lib/features/home/home_screen.dart`. It is a pinned `SliverAppBar` (56 dp) with `_HeaderLogo` + `BrandWordmark` on the left; actions are `_WishlistButton` and `SwIconButton(Ic.bell → /notifications)`.
- **Category bar:**
  - `apps/mobile/lib/features/home/category_bar.dart` has `CategoryBar` (chips/circles), `CategoryBarSkeleton`, `openCategory()` (prefetch ≤ 1.5 s, then push) and `showCategoryDrawer()` / `_CategoryDrawer` (3-column grid, quick filters, View all, nested levels).
  - It is rendered by the `category_bar` Home section (`home_screen.dart:139`).
  - API: `marketing/services.py` builds the items with `hasChildren` and `children`. The style is limited to `chips | circles` (`services.py:224`).
  - The skeleton style is cached in the `sw.categoryBarStyle` pref.
- **Web phone header:** `apps/web/src/screens/home.tsx` (≈ lines 55–95). `AppBar` with `BrandLogo` + `BrandWordmark`; actions are the wishlist button and `NavLink(/notifications)` bell.
- **Web desktop top bar:** `apps/web/src/components/shell/app-shell.tsx` (≈ lines 101–150), which has a bell `NavLink` with `LinkPendingIcon`.
- **The web app has no category bar and no subcategory drawer.** It ignores the `category_bar` section. Overlays are in `components/ui/overlay.tsx` (`openSheet`), icons in `components/ui/icons.tsx` (`Ic`, `categoryIcon`).
- **Notifications:** `GET /v1/notifications` returns `unread`. There is no lightweight unread endpoint. Profile has a Notifications row (`profile_screen.dart:50`).

---

## 2. API AND ADMIN (small)

- `category_bar` section `style` gains **`"menu"`**, which becomes the **default**. Migration: set existing `category_bar` sections to `style="menu"`.
  - `menu` → the section is **not rendered inline**; its items feed the header menu.
  - `chips` / `circles` → the inline row comes back exactly as today (admin choice). The header button stays either way.
- Add optional `menuGroups` to the section config:
  - an ordered list of groups, each with category IDs and an optional label;
  - default: group 1 = departments (Women, Men, Kids), group 2 = the other root categories, group 3 = quick links (`new_in`, `sale`, `all_categories`), each toggleable.
- Home builder (`apps/admin/src/components/marketing/home-builder.tsx`): the category bar editor gets a "Menu (in header)" style option and a simple group editor (drag categories between groups, toggle quick links). Keep the editor's current look.
- Add `GET /v1/notifications/unread-count` → `{unread}` (cheap, indexed count). Also push the count over the existing realtime socket when a notification is created or read.

---

## 3. THE HEADER BUTTON (mobile and web, identical)

- **Icon:** a custom **hanger** glyph matching the Lucide-300 stroke weight used across the app. Draw it as an SVG / `CustomPainter`, or add it to the icon font if that pipeline exists: a hook loop on top, then the shoulders.
  - Size 22–24 dp in a 44 dp hit area.
  - A **9 dp chevron-down caret** sits at the bottom-right, inside the same 44 dp box, so it reads as "opens a menu".
  - Semantics: "Categories", expanded/collapsed state (`aria-haspopup="menu"`, `aria-expanded`).
- **Open state:**
  - The button becomes a 40 dp **ink-filled circle** with an **×** (`onInk`).
  - The hanger → × change is a 160 ms rotate + cross-fade (Reduce Motion: instant).
  - Tapping it again closes the menu.
- **Order in the header actions:** wishlist (with count, unchanged), then categories. Trailing spacing as today.
- **One-time hint** (first launch after update, stored in prefs / localStorage):
  - a small ink tooltip under the button, "Categories are here", with an arrow;
  - it auto-dismisses after 4 s or on any tap;
  - not shown again after that.
- **Unread notifications indicator:** the bell is gone, so show a **6 dp accent dot** on the **Profile tab** (mobile `shell.dart` `_Tab`; web tab bar and desktop Profile link) and a count badge on the Profile → Notifications row while `unread > 0`. Use the existing badge animation (scale in/out).

---

## 4. THE CATEGORIES MENU (the popover in the mock-up)

### 4.1 Structure
- Optional small caps label at the top: "SHOP BY CATEGORY" / Swahili "NUNUA KWA AINA" (`label` style, `muted`).
- **Group 1:** departments. **Group 2:** other root categories. **Group 3:** quick links (New in, Sale, All categories). There is a **1 dp `hairline` divider** between groups, inset 0, like the reference screenshot.
- **Row:**
  - 52 dp tall; leading 24 dp line icon (the category's `icon` via `categoryIconData` / `categoryIcon`, fallback a tag icon);
  - label in `bodyL` (17 sp), `ink`, w500;
  - a trailing **›** chevron (16 dp, `muted`) **only** for categories with subcategories.
  - Padding: 22 dp left, 20 dp right, 16 dp gap between icon and label.
- "All categories" opens the **All categories** sheet: the full tree, roots as section headers and children as rows. Reuse the drawer component in a list mode if possible.

### 4.2 Look
- Width 288 dp (clamp 260–320; on web desktop 300 px).
- Anchored **under the button, right edges aligned** (12 dp from the screen edge), 8 dp below the header.
- Max height 70% of the viewport. It scrolls inside, with a soft fade at the bottom when it overflows.
- **Surface:** `surface` at 92% opacity with a **20 px backdrop blur**, `SwRadius.xl` (24 dp), a hairline 1 px border at 5% ink, and a soft large shadow (0 24 60 at 18% black in light; deeper in dark).
- **Barrier:** the page dims by 10% (`overlay` at low alpha). The header stays undimmed and tappable (the close button).
- **Pressed row:** an ink 5% fill + `PressableLink` press feedback + selection haptic.
- Dark mode uses the dark `surface` with the same blur.

### 4.3 Motion
- **Open:** scale 0.92 → 1 + fade 0 → 1, **transform origin top-right** (the button), 180 ms, `SwMotion` emphasized curve. Rows stagger in (15 ms per row, capped at 8, rising 4 dp).
- **Close:** 140 ms fade + scale to 0.96.
- **Reduce Motion:** fade only.
- Closing paths: barrier tap, ×, Android back / Escape, scroll start on the page, and a route change.

### 4.4 Behaviour
- **Data:** the `category_bar` section items from the Home payload (already in memory). Fallback: `/v1/categories` (`categoriesProvider` / web equivalent) if Home hasn't loaded yet. If neither is ready when tapped, the hanger icon swaps to `ALoader xs` until data arrives, then the menu opens.
- **Category with children:** the menu closes (140 ms), then `showCategoryDrawer()` opens the **existing drawer** with the configured quick filters. One continuous motion, no flash.
- **Leaf category / quick link:**
  - the **row's leading icon swaps to the gold `ALoader` (24 dp)** while `openCategory()` prefetches (≤ 1.5 s);
  - then the route is pushed, and the menu closes as the new page appears;
  - other rows are disabled meanwhile, and the row returns to normal if the user comes back.
- **Accessibility:** `role="menu"` / `menuitem`. Focus moves to the first row on open and returns to the button on close. Arrow keys / Tab / Enter / Escape work on web. Screen readers announce "has subcategories" for › rows.

---

## 5. MOBILE IMPLEMENTATION NOTES

- Create `lib/features/home/categories_menu.dart` with `CategoriesMenuButton` (header action) and `_CategoriesMenu` (an `OverlayEntry` or `showGeneralDialog` with a custom transition, positioned from the button's `RenderBox` so it works at every text scale).
- `_HomeHeader`: replace the bell `SwIconButton` with `CategoriesMenuButton`. Remove the bell import if it is no longer used there.
- `HomeSection`: `category_bar` with `style == "menu"` renders `SizedBox.shrink()`. Update the `sw.categoryBarStyle` pref and `CategoryBarSkeleton` / `_HomeSkeleton` so **no category row skeleton** shows in menu mode (stories skeleton directly under the header; no layout jump).
- Keep `CategoryBar`, `showCategoryDrawer()` and `openCategory()` as they are; the menu reuses them.
- Profile tab dot + Notifications row badge from the unread count provider (fetched on start and on resume, updated by realtime).
- Widget tests:
  - header has no bell;
  - menu opens and closes;
  - a › row opens the drawer;
  - a leaf row shows `ALoader` and then navigates;
  - menu style hides the inline bar;
  - chips style still shows it;
  - the Profile dot appears when unread > 0.

## 6. WEB IMPLEMENTATION NOTES

- **Phone header (`screens/home.tsx`):** replace the bell `NavLink` with `<CategoriesMenuButton/>`.
- **Desktop top bar (`components/shell/app-shell.tsx`):** replace the bell with the same button. On desktop the menu is a **dropdown** anchored under the button, with the same card, rows and motion (CSS transitions; `prefers-reduced-motion` respected). On desktop it also opens on Enter/Space; keep it click-to-open, not hover.
- **Port the subcategory drawer to web** (it doesn't exist there yet): `components/home/category-drawer.tsx`, a bottom sheet on phones (`openSheet`) and a centred dialog (max 720 px) on desktop, with the same 3-column grid (4 on desktop), quick-filter chips, "View all <Category> →" button and nested levels with a back chevron.
  - Tiles and leaf rows use `NavLink`/`PLink`, so our loader shows in place until the page renders.
- `HomeSection` on web: `category_bar` renders nothing in `menu` mode (and renders the chips row only if an admin picks `chips`/`circles` — the chips row can be a simple port of the mobile one).
- Profile dot in the phone tab bar and on the desktop Profile link. Badge on the Notifications row in Profile.
- Playwright:
  - no bell in either header;
  - the menu opens from the button, is keyboard navigable, and Escape closes it;
  - Women › opens the drawer;
  - Shoes shows the loader and then navigates;
  - the drawer works on desktop as a dialog.

---

## 7. DEFINITION OF DONE
- The Home header shows **logo + wordmark + wishlist + hanger button**, with no bell, on mobile and web.
- The stories row sits directly under the header. The inline category bar is gone by default, and an admin can bring it back by choosing chips or circles.
- The hanger opens a beautiful floating categories menu (grouped rows, icons, › for parents), with smooth origin-based motion. Parents open the existing drawer (now on web too). Leaves show our loader in the row and then open.
- Unread notifications are still visible through a dot on Profile.
- Nothing else on Home changed. All tests pass. Before and after screenshots attached.

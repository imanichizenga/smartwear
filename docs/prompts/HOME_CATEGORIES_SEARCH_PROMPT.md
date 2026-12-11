# ROOM OF JEANS — HOME CATEGORY BAR, SUBCATEGORY DRAWER AND SEARCH (fix prompt)

> Paste this whole document into the coding agent working in `imanichizenga/smartwear`. It is written against `main` at commit `85ca969` (Dec 4, 2026). Scope: the **Flutter mobile app** (`apps/mobile`) plus the API changes it needs (`apps/api`) and one Home-builder addition in the admin (`apps/admin`). Do **not** change `apps/web` in this task. All API changes must stay backward compatible so the web app keeps working unchanged.

---

## 0. MISSION AND RULES

Deliver three things:

1. **Home:** directly under the header row, a **compact, well-rounded Categories bar**. Tapping a category that has subcategories opens a **bottom drawer** of its subcategories; a category without subcategories goes straight to its products.
2. **Search tab:** focused **only on searching**. It shows recent searches and live suggestions, is backed by a **much stronger search algorithm**, and shows **detailed product results** (image, brand, title, price, colours, sizes, rating, stock).
3. All of it with excellent, consistent animation and design, using **our custom loader only**.

**Rules (they override everything else):**

- **UI quality comes first. This is a fashion app.** Build everything from the existing design system:
  - tokens: `context.sw.*`, `context.type.*`, `SwSpace`, `SwRadius`, `SwMotion`;
  - existing kit components: `ChoiceChipSw`, `SwChip`, `SwImage`, `PressableLink`, `SwIconButton`, `SwButton`, `showSwSheet`, `SectionHeader`, `PriceTag`, `SwatchDots`, `RatingStars`, `Skeleton*`, `EmptyState`, `Reveal`, `SwSearchBar`.
  - No new colours, fonts, radii or one-off styles. If a component is missing, add it to `lib/ui/kit.dart` in the same style, then use it.
- **Do not break or restyle anything outside this scope:**
  - header row (animated sticker + gold wordmark + wishlist + bell);
  - stories, hero/banner, product rails, product page, bag, checkout, tab bar (keep tab names and icons as they are);
  - the brand intro and loader work from the previous task.
- **The only loader is ours:** `ALoader` (Room Of Jeans gold loader through `BrandScope`) and the pending swap in `PressableLink` / `SwButton` / `SwIconButton` / `PendingSwap`, plus `Skeleton*` for content placeholders.
  - Never use `CircularProgressIndicator`, `RefreshIndicator`, `CupertinoActivityIndicator` or a text "Loading…".
  - While you are here, replace the indeterminate `CircularProgressIndicator` in `features/profile/edit_profile_screen.dart:198` with `ALoader`. Determinate upload progress bars can stay.
- **Everything configurable lives in the database** (settings + Home builder), with safe defaults.
- **Reduce Motion:** every animation you add needs a no-motion fallback (`context.reduceMotion`).
- Take **before and after screenshots** (light and dark, 390×844 and 360×780, text scale 1.0 and 1.3) of Home, the drawer, Search idle, Search typing and Search results. Compare them and fix anything that looks worse.

---

## 1. WHAT EXISTS TODAY (verified; build on it)

**Home** — `apps/mobile/lib/features/home/home_screen.dart`
- `HomeScreen` is a `CustomScrollView`: a pinned `_HomeHeader` (`SliverAppBar`, 56 dp: `_HeaderLogo` animated sticker + `BrandWordmark` + `_WishlistButton` + bell), then the sections from `homeProvider`, rendered by `HomeSection` with a `Reveal` stagger.
- Section types: `stories` (68 dp gold-ringed circles, 112 dp row), `hero`, `new_in`/`product_rail`/`recently_viewed`, `collections`, `drop_countdown`, `category_tiles` ("Shop by category": 96 dp square tiles, 132 dp row, lower on the page), `for_you`, `brand_spotlight`, `beauty_corner`, `looks_teaser`, `banner`.
- `_HomeSkeleton` starts with a row of 60 dp circle skeletons.

**Home data**
- `apps/api/marketing/services.py` builds the sections. The `category_tiles` branch returns `{id, slug, name, image, icon}` for roots or `cfg.categoryIds` and has **no children info**.
- The seed (`apps/api/core/management/commands/seed.py:394`) orders: stories → hero → new_in → collections → drop_countdown → category_tiles → …
- Admin builder: `apps/admin/src/components/marketing/home-builder.tsx`. Section types: `apps/api/marketing/models.py:11`.

**Categories**
- `GET /v1/categories` → `categories_svc.public_tree()` (Redis-cached, versioned) returns nested `children` (`show_in_nav` only).
- `GET /v1/categories/<slug>` returns breadcrumbs, children, filterable attributes and size chart.
- Category model fields: `icon`, `image`, `is_featured`, `show_in_nav`, `sort_order`, `name_sw`.
- Mobile `categoriesProvider` (`lib/core/providers.dart:259`) reads `/categories` → `items`.
- `ProductListScreen` (`features/product/product_list_screen.dart`) is a plain AppBar + `ProductGridView`, with **no subcategory chips**.

**Search (mobile)** — `features/search/search_screen.dart`
- `SwSearchBar` with a 250 ms debounce; results go straight to `ProductGridView`.
- Idle shows Recent chips, Trending chips **and a 3-column grid of category tiles** (remove that grid; the user wants Search to be only about searching).
- **Bug:** `_onChanged` adds every debounced partial query (≥ 2 chars) to recent searches, so typing "denim" stores "de", "den", "deni"…
- `/search/suggest` is only used for `trending`. There are no live suggestions while typing.
- The filter sheet is **hard-coded** (sizes XS–XL, 7 colours). It ignores the API facets.
- Sort options: relevance, newest, price_asc, price_desc, popular.

**Search (API)** — `apps/api/catalog/services/search.py`
- `_text_search`: Postgres FTS (`simple` config, websearch + prefix `:*`), ranked by `ts_rank` + popularity × 0.0001.
- **Trigram fuzzy runs only when full-text returns zero rows.** One weak full-text hit therefore hides every typo-tolerant match ("jeens" or "gauni nyeusi" behave badly).
- No unaccent, no stemming (`simple` config: "dresses" ≠ "dress"), no synonyms (English ↔ Swahili: gauni/dress, suruali/trousers, viatu/shoes, mkoba/bag…), no query understanding ("black jeans under 50k"), no "did you mean".
- `suggest()` returns `productIds`, categories (with crumb), brands and popular queries (Redis ZSET `sw:search:popular`). `record_query` exists.
- `search_text` already includes brand, category names, tags, attributes, option values and materials (`catalog/services/products.py:591`). The GIN index is on `search_vector` only.
- Settings: `Search { trending, typoTolerance, resultsPerPage }` in `core/settings_schema.py:395`.

**Product card payload** (`catalog/services/products.py:87 product_card`): `title`, `brand`, `cover`, `hover`, `price` (retail/wholesale aware), `priceRange`, `badges`, `swatches` (+`moreSwatches`), `rating`, `reviewCount`, `isNew`, `inStock`, `wishlisted`, `department`, `isBeauty`, `category`. It has no tagline, sizes or low-stock count.

---

## 2. HOME — THE CATEGORY BAR

Open the reference mock-up `docs/prompts/assets/home-layout-options.webp` ("Home layout — 3 options compared") before you start. The target is option **C** ("Category chips → Stories → Content"), with option **A2**'s drawer.

### 2.1 Placement and data
- Add a new Home section type **`category_bar`**:
  - API (`marketing/models.py` choices + migration, `marketing/services.py` branch, admin builder icon, label and editor);
  - mobile `HomeSection` switch.
- **Data migration:**
  - Insert an enabled `category_bar` section at **position 0**, so it sits right after the header and before stories, unless one already exists.
  - **Disable** (do not delete) the existing `category_tiles` "Shop by category" section, because the same categories twice looks cluttered. Admins can re-enable it.
  - Update the seed to match.
- Payload: `items: [{ id, slug, name (locale-aware), image, icon, hasChildren, childCount, children: [{id, slug, name, image, icon, hasChildren}] }]`. Use the cached `public_tree()`; do not run new per-request queries.
  - Roots by default, or the admin's ordered `cfg.categoryIds`.
  - Children are `show_in_nav` only, sorted by `sort_order`.
  - Hide categories with `productCount == 0` unless `cfg.showEmpty`.
- Section config (admin builder editor):
  - `style`: `"chips"` (default) | `"circles"`;
  - `categoryIds` (ordered picker);
  - `showAll` (default true);
  - `quickFilters` for the drawer: defaults `[new_in, best_sellers, sale]`, each toggleable.

### 2.2 Visual spec — keep it small, rounded and clearly different from stories
- **`chips` style (default):**
  - One horizontal row, 36 dp tall pills (`SwRadius.full`), with `SwSpace.s5` side padding and `SwSpace.s2` gaps. Total section height ≤ 52 dp including vertical padding, so the stories and the banner still fit on the first screen of a 780 dp phone.
  - First chip is **"All"** (Swahili: "Zote"), in the selected ink style (`ChoiceChipSw(selected: true)`).
  - Categories with subcategories show a small **chevron-down** (`Ic.chevronDown`, 12 dp, `muted`) after the label. Categories without subcategories show none.
  - Optional 18 dp round thumbnail or icon at the start of the chip, only if the category has an image or icon. Keep all chips the same height either way.
- **`circles` style (alternative):**
  - 52 dp circles with **no ring** (rings belong to stories), the image or the icon on `blush`, and a caption label under each (1 line, ellipsised). Row height ≤ 84 dp.
  - The chevron sits as a tiny badge at the bottom-right of the circle.
- No section title ("CATEGORIES" label) in chips style. Circles style may show the small caps label only if `cfg.showLabel`.
- Edge fade: soft 16 dp fade on the trailing edge (`ShaderMask`) so horizontal scrolling is obvious. No scrollbar.
- Text scale 1.3: the chips grow in height naturally (min 36), never clip text, and the row stays a single line.

### 2.3 Behaviour and motion
- **Press:** `PressableLink` scale feedback + light haptic (`HapticFeedback.selectionClick`).
- **No subcategories →** navigate to `/c/<slug>?title=…`. The tapped chip's leading area shows the pending loader (the chevron/icon slot swaps to `ALoader xs`) while the first page of products is **prefetched** (`ref.read(productsPageProvider(query).future)` with a 1.5 s timeout). Then push. The chip returns to normal when the route is shown.
- **Has subcategories →** open the drawer **immediately** (the data is already in the payload; no loader).
- **"All" →** scrolls Home to the top if it isn't there. Otherwise it does nothing (no navigation).
- First appearance: chips slide in with the existing `Reveal` (index-staggered, 30 ms per chip, capped at 6). They never animate again on refresh.
- **Loading:** update `_HomeSkeleton` so its first row matches the chosen style (pill skeletons 36 × 72–96 dp for chips, 52 dp circles for circles). Nothing should jump when the data arrives.

### 2.4 The subcategory drawer (option A2)
- Use `showSwSheet` (existing handle, surface, barrier and radius). Max height 0.86 of the screen, scrollable inside, safe-area aware.
- Header: category name in `displayS` (serif) on the left and an `SwIconButton(Ic.x)` close button on the right. Swipe down, tapping the barrier and Android back all close it.
- **Grid:** 3 columns with `SwSpace.s3` gaps.
  - Each tile is a rounded `SwImage` (`SwRadius.md`, aspect ratio 1:1 or 4:5 — pick one and use it everywhere in the drawer) with the name below in `caption`, `ink`, w600, centred, 1 line.
  - A tile with no image uses the `blush` background with the category icon (exactly like today's `CategoryTile` fallback).
  - Thumbhash blur-up on images.
- **Quick-filter chips row** (from `cfg.quickFilters`): "New in", "Best sellers", "Sale" (+ Swahili). Each opens the category list pre-filtered or sorted: `isNew=1`, `sort=popular`, `badge=sale` or compare-at — use whatever the API already supports and add the minimum needed.
- **Primary button:** full-width `SwButton(large, expand)` labelled "View all <Category> →". It uses the pending loader while the first page prefetches, then pushes `/c/<slug>`.
- Tapping a subcategory:
  - **without** children → pushes `/c/<child-slug>`. The drawer closes **after** the route is ready, with the tile showing the `ALoader md` frosted overlay (existing `PressableLink loaderOverlay`) meanwhile.
  - **with** children → the drawer content **slides** to that level (horizontal shared-axis transition, 280 ms, `SwMotion` curve) with a back chevron next to the title. Android back and swipe go up a level first.
- Motion:
  - The sheet uses the standard spring.
  - Tiles reveal in a stagger (20 ms per tile, capped at 9), fading and rising 8 dp.
  - Close is quick (200 ms).
  - Reduce Motion: no stagger, simple fade.
- Accessibility: the sheet is announced with its title, tiles are buttons with names, and focus goes to the title on open.

### 2.5 Category list page improvement (needed for the flow to feel complete)
- On `ProductListScreen`, when the category has children, show a **subcategory chips row** under the AppBar (same `ChoiceChipSw` style; "All" selected first). Tapping a chip swaps the grid's query in place with a cross-fade. Pushing a new route is not needed.
- Fetch the children from `GET /v1/categories/<slug>`, which already returns them.
- Keep the AppBar and grid as they are.

---

## 3. SEARCH — ONLY ABOUT SEARCHING

### 3.1 Screen states (one screen, three states, cross-faded with `AnimatedSwitcher` using `SwMotion` durations)

**A. Idle** (empty field)
- **Recent searches:** up to 10, newest first.
  - Each is a full-width row (48 dp): clock icon, the query, and a small `x` to remove that one entry (removal animates with a size + fade).
  - A "Clear all" text action sits on the right of the section label.
  - Tap → runs that search.
- **Trending:** chips from the API (real popular queries blended with the admin's pinned `search.trending`). A flame icon in `accent`.
- **Remove the category tiles grid.** Category browsing now lives on Home.
- Empty idle (no recent, no trending): a calm `EmptyState` with a serif line ("Find your next favourite") and no illustration overload.

**B. Typing** (field not empty, not submitted)
- **Live suggestions** from `/v1/search/suggest` (debounce **180 ms**; cancel in-flight requests; ignore stale responses by request id). Sections, in order, each only if non-empty:
  1. **Query completions** (popular queries + vocabulary), with the typed part in regular weight and the completion in bold. Each row has an "arrow-up-left" button that fills the field without submitting.
  2. **Categories**, with breadcrumb context ("Women · Dresses").
  3. **Brands.**
  4. **Top 4 products** as compact rows: 48 × 60 image, brand, title, price.
- Keyboard "Search" or tapping a completion → **submit** (state C).
- While a suggest request is in flight longer than 150 ms, the **search icon inside `SwSearchBar` swaps to `ALoader xs`** and comes back when the request finishes. Never use a spinner.

**C. Results** (submitted)
- Header line: "128 results for “linen dress”" (`caption`, `muted`).
  - If the API used correction: "Showing results for **jeans**. Search instead for “jeens”" (tappable).
  - If the API understood filters in the query ("black jeans under 50k"), show them as removable chips at the start of the filter bar ("Black ×", "Under 50,000 ×").
- **Filter bar:** keep today's Filters and Sort chips. The **filter sheet must be built from the API `facets`** (category, brand, sizes, colours with hex, shades, price range slider, attributes, in-stock), each with counts. Remove the hard-coded sizes and colours.
- **Detailed result cards — the new `SearchResultCard` in `kit.dart`.** Default layout is a list row. A grid/list toggle in the filter bar uses the existing `ProductCard` for grid, and the choice is remembered in prefs.
  - **Left:** cover image, 4:5, 112 dp wide, `SwRadius.md`, thumbhash, with the hover/second image used for the shared-element hero to the product page. Badges as a tiny chip on the image corner (existing badge style).
  - **Right column:**
    - brand (small caps `label`, `muted`);
    - title (`bodyM`, w600, 2 lines, **matched terms highlighted** in w700);
    - one-line tagline or material (`caption`, `muted`);
    - `PriceTag` (retail/wholesale aware, compare-at struck through, as on cards);
    - `SwatchDots` + "+N";
    - available sizes summary ("S · M · L · XL", out-of-stock sizes dimmed, max one line);
    - `RatingStars` + count when rated;
    - stock state: "Only 2 left" **only from real data**, or "Out of stock" muted.
  - **Wishlist heart** at the top-right of the row (existing `_WishButton` behaviour).
  - The whole row is a `PressableLink` → product page, prefetching the product on press-down (existing pattern). The row shows the frosted `ALoader` overlay if the product isn't ready.
  - Rows reveal in a stagger on the first page only. Pagination appends without re-animating earlier rows.
  - Row height is about 150 dp, with `Hairline` dividers between rows.
- **Pagination:** infinite scroll with cursor. The footer shows `ALoader sm` while fetching the next page.
- **Loading state:** skeleton rows that exactly match `SearchResultCard`. **Zero results:** `EmptyState` ("No pieces match “…” yet") + "Try" suggestions (did-you-mean, related categories, trending chips).
- Opening a product from results counts the search as "successful" (sent to the API, §4.6).

### 3.2 Recent searches — fix the bug
- Save a query **only on submit** (keyboard action, completion tap, trending/recent tap) and when a product is opened from suggestions or results. **Never on keystrokes.**
- Normalise for de-duplication: trim, collapse spaces, case-insensitive. Keep 10.
- Store in prefs as today (`sw.recentSearches`). For signed-in users, also sync to the server (`GET/PUT /v1/me/recent-searches`, max 20, debounced) so recent searches follow the account across devices. Merge local and server lists on sign-in.

### 3.3 Search bar behaviour
- When the Search tab opens, the field autofocuses with the keyboard up. Tapping the Search tab again while on it clears the query and focuses the field.
- Clear (`x`) resets to idle. The back gesture from results returns to the typing state with the query kept.
- Scrolling results dismisses the keyboard (`keyboardDismissBehavior: onDrag`).

---

## 4. SEARCH ALGORITHM (API) — MAKE IT STRONG

Keep Postgres. Do not add an external search engine. Make all changes in `catalog/services/search.py` and friends, behind the same endpoints. Response fields may be **added**, never removed or renamed (the web app uses them).

### 4.1 Normalisation and indexing
- Enable `unaccent`. Create an **immutable** wrapper (`sw_unaccent`) so it can be used in indexes.
- Normalise both documents and queries: lowercase, unaccent, punctuation to space, collapse whitespace, and number words like "50k" / "50,000" → `50000`.
- Search vector:
  - Keep the `simple` config (good for Swahili and brand names), **plus** an `english` config vector over title + tagline so stemming matches "dresses" ↔ "dress" and "jeans" ↔ "jean".
  - Weights: title/title_sw **A**; brand + category path names **B**; tags, attributes, colours/materials (the current `search_text`) **C**; description **D** (add the description).
  - Reindex every product with a management command, `reindex_search`, and keep updating on save as today.
- Indexes: GIN on the vectors, and **GIN trigram** (`gin_trgm_ops`) on normalised title, brand name and `search_text`. Add the indexes in migrations with `CREATE INDEX CONCURRENTLY` (non-atomic migration).

### 4.2 Synonyms (database-driven)
- Add `search.synonyms: list[{terms: [str]}]` (two-way groups) to the `Search` settings, editable in Admin → Settings → Search with a simple group editor.
- Seed defaults: dress/gauni, trousers/pants/suruali, shoes/viatu, bag/mkoba/handbag, shirt/shati, skirt/sketi, kitenge/chitenge, jeans/denim, perfume/fragrance/manukato, lipstick/rangi ya mdomo, sneakers/trainers/raba, earrings/hereni, necklace/mkufu, black/nyeusi, white/nyeupe, red/nyekundu, blue/bluu.
- Expand query terms to OR-groups of their synonyms. A synonym match scores slightly below an exact match.

### 4.3 Query understanding
Parse the query into structured filters plus the remaining free text:
- **colours** (from the colour option values and their synonyms);
- **sizes** ("size 40", "XL", "uk 7");
- **price** ("under 50k", "below 30000", "chini ya 50,000", "50k-80k", "over 100k");
- **department** (women/wanawake, men/wanaume, kids/watoto);
- **category names** and **brand names** (exact or trigram ≥ 0.6).

Apply them as filters only when they leave non-empty results; otherwise fall back to plain text. Return them as `understood: [{key, value, label}]` so the app can show removable chips. Removing a chip re-runs the search with `noParse=key`.

### 4.4 Ranking (hybrid, always blended)
- Candidates = full-text matches (stemmed + simple + prefix for the last token) ∪ trigram matches (similarity ≥ 0.3 on title/brand/search_text) whenever full-text gives fewer than `search.minFtResults` (default 12). Typo-tolerant results now appear even when there are a few weak exact hits.
- Score = `w1·ts_rank_cd(A–D weighted)` + `w2·max(trigram sims)` + `w3·exact phrase in title` + `w4·log(1+popularity)` + `w5·rating (Bayesian)` + `w6·recency` + `w7·in_stock`.
  - Out-of-stock items are kept but pushed down.
  - All weights live in settings (`search.weights`) with sensible defaults.
  - Write unit tests that pin the ordering for a fixture catalogue.
- Pagination for relevance keeps the existing offset cursor. Cap candidates at 2,000 before scoring.
- **Did-you-mean:** when results are thin or empty, find the closest term from a vocabulary (titles' words, brands, categories, popular queries, synonyms) by trigram. If it scores well, run the search with it and return `corrected: {from, to}`.

### 4.5 Suggest endpoint
- `GET /v1/search/suggest?q=` returns:
  - `completions` (≤ 6, prefix matches from popular queries + vocabulary, ranked by popularity);
  - `categories` (≤ 4, with crumb);
  - `brands` (≤ 3);
  - `products` (≤ 4, **full card payloads**, not only IDs; keep `productIds` for compatibility);
  - `trending` for an empty `q`.
- Cache per normalised `q` + locale in Redis for 60 s. Target **p95 ≤ 120 ms**.
- Add `view=search` to `GET /v1/products` to enrich cards with:
  - `tagline`;
  - `sizes: [{label, inStock}]` (from size option values; max 8);
  - `lowStock: int | null` — only when total stock ≤ the low-stock threshold;
  - `highlight: [[start, end], …]` match spans on the title.

  Card payloads elsewhere stay as they are.

### 4.6 Analytics and merchandising
- `record_query` only on **submit** (an `event=submit` param or a small `POST /v1/search/events`), plus a `click` event when a product is opened from results, and log zero-result queries.
- Trending = the admin's pinned `search.trending` first, then the top real queries from the last 7 days, with `min_count` and a profanity/blocklist filter set in the settings.
- Admin → Reports gets a small **Search** card: top queries, zero-result queries (with a one-click "Add synonym") and click-through rate. Keep it in the existing admin style, using existing components.

### 4.7 Tests (pytest)
- typo: "jeens" → jeans products;
- stemming: "dresses" ↔ "dress";
- Swahili synonym: "gauni nyeusi" → black dresses;
- parse: "black jeans under 50k" → `colors=black`, `maxPrice=50000`, text "jeans";
- prefix: "den" suggests denim;
- in-stock above out-of-stock at equal relevance;
- did-you-mean;
- suggest returns full cards;
- the old response fields still exist;
- performance smoke test on the seeded catalogue (suggest < 120 ms, search < 250 ms locally).

---

## 5. ANIMATION AND CONSISTENCY CHECKLIST

- Durations and curves come only from `SwMotion`. Press feedback comes only from `PressableLink`/kit buttons.
- Home: the category bar reveals once. The drawer uses a sheet spring, staggered tiles and a shared-axis slide between levels.
- Search: state cross-fades (idle ↔ typing ↔ results); suggestion rows fade in at 120 ms; result rows stagger on the first page; the search icon swaps to the loader during fetches; removing a recent search animates; there is a shared-element hero from the result image to the product page (match the existing card → PDP hero tag pattern).
- Loaders: `ALoader` / pending swaps / skeletons only. Add a CI grep check that fails on `CircularProgressIndicator`, `RefreshIndicator(` or `CupertinoActivityIndicator` in `apps/mobile/lib` (allow determinate progress bars).
- Every new string goes into the l10n files in **English and Swahili** (`lib/l10n`, `packages/shared/src/i18n` if shared).
- Dark mode, text scale 1.3, 360 dp width and RTL-safe paddings are all checked in screenshots.
- Performance:
  - The category bar and the drawer must not rebuild Home when opened (keep providers scoped).
  - Use `SwImage` sizing (`cacheWidth`) for thumbnails.
  - Result lists use builders/slivers. 60 fps while scrolling results on a mid-range Android, checked in a profile build.

---

## 6. MILESTONES (each ends with run → screenshots → compare → fix)

0. **Baseline:** before screenshots of Home (top and scrolled), Search idle, Search results, and a category list.
1. **API:**
   - `category_bar` section type, payload, migration (insert at 0, disable `category_tiles`), seed and admin builder editor;
   - `view=search` card fields;
   - suggest v2;
   - recent-searches endpoints;
   - all with tests.
2. **Home category bar** (chips + circles styles), skeleton update, press/prefetch/pending behaviour.
3. **Subcategory drawer**, including levels, quick filters and "View all"; plus subcategory chips on `ProductListScreen`.
4. **Search UI:** idle / typing / results states, `SearchResultCard`, facet-driven filters, recent-search fix and sync.
5. **Search algorithm:** normalisation, unaccent, stemming, trigram indexes, synonyms with their admin editor, query understanding, hybrid ranking, did-you-mean, analytics and the Reports card.
6. **Polish and verification:**
   - animation pass, Reduce Motion, l10n, dark mode, text scale;
   - CI loader grep;
   - `flutter analyze && flutter test`, `uv run pytest -q`, `pnpm -w typecheck lint test`;
   - after screenshots compared with the baseline;
   - a short screen recording of: Home → tap "Women ▾" → drawer → "Dresses" → list; Search → type "gauni" → suggestions → submit → results → product.

## 7. DEFINITION OF DONE
- Home: header row, then a compact rounded **Categories bar** (≤ 52 dp in chips style, which is the default; circles style can be switched in the Home builder), then stories and the rest as before. The duplicate "Shop by category" section is disabled by default.
- Categories with subcategories open a polished **drawer** (grid, quick filters, View all, nested levels). Categories without subcategories open their products, with our loader in the tapped chip while waiting.
- The **Search tab is only search**: recent searches (saved only on submit, removable, synced for signed-in users), trending, live suggestions, and **detailed result rows** with image, brand, highlighted title, tagline, price, colours, sizes, rating and stock.
- Search finds typos, plurals, Swahili synonyms and filters written in the query, corrects misspellings, and ranks in-stock and popular items sensibly. All tunable in Admin and covered by tests.
- No loader other than ours anywhere in the mobile app. No visual regressions outside this scope. The web app works unchanged.

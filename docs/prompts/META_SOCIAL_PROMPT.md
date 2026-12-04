# ROOM OF JEANS — INSTAGRAM + WHATSAPP (META) SOCIAL CONTENT (build prompt)

> Paste this whole document into the coding agent working in `imanichizenga/smartwear`. It is written against `main` at commit `8104c5b` (Dec 4, 2026: Home category bar + search v2). Scope: API (`apps/api`), admin (`apps/admin`), Flutter app (`apps/mobile`) and customer web (`apps/web`). **Before you call any Meta endpoint, read the current docs on developers.facebook.com.** Graph API versions, permission names and limits change; never rely on memory, and keep the API version in a setting.

---

## 0. MISSION

The business posts on Instagram and on WhatsApp. That content should appear in the app automatically, with each type in its own place:

| Content | Source | Where it shows in the app |
|---|---|---|
| **Stories / Status** | Instagram Stories, WhatsApp Status (see §2.2) | **Stories row on Home.** Instagram bubbles have an **Instagram-red gradient ring**; WhatsApp bubbles have a **WhatsApp-green ring** |
| **Posts** (single image or a carousel of slides, plus caption) | Instagram feed posts | **A new "Posts" section on Home** |
| **Clips / videos** | Instagram Reels and video posts | **Discover** (the existing full-screen Looks feed) |

Every key, token, ID, interval and toggle is **database-driven**: it lives in Admin → Settings, with a Test connection button, exactly like Beem, S3 and Maps today.

**Rules (they override everything else):**
- **UI excellence and consistency come first.**
  - Use the existing tokens (`context.sw`, `context.type`, `SwSpace`, `SwRadius`, `SwMotion`) and kit components (`SwImage`, `PressableLink`, `SwIconButton`, `SwButton`, `showSwSheet`, `SectionHeader`, `Skeleton*`, `Reveal`, `ALoader`). On web and admin, use their existing equivalents.
  - The only new colours allowed are the two source colours in §5.1, added as tokens.
- **Do not change** the header, category bar, hero, product pages, search, bag, checkout or tab bar. Do not change how admin-made stories and looks behave.
- **Only our loader:** `ALoader` / pending swaps / skeletons. The CI guard against platform spinners must stay green.
- Take **before and after screenshots** (light and dark, 390 and 360 widths, text scale 1.0 and 1.3) of Home, the stories viewer, the Posts section, the post viewer and Discover. Compare them and fix anything that looks worse.

---

## 1. WHAT EXISTS TODAY (verified; build on it)

- **Stories:**
  - `marketing.models.Story` has title, kind (drop/brand/tutorial/editorial), cover, brand, active/start/end and sort. `StoryItem` has media, caption, `duration_ms`, link and sort. There is also `StoryView`.
  - `story_out()` and the Home `stories` section are in `marketing/services.py:88` (unseen first). The endpoints are `GET /v1/stories` and `POST /v1/stories/<id>/seen`.
  - Mobile ring: `_Stories` in `apps/mobile/lib/features/home/home_screen.dart` draws a 68 dp circle with a gold `accent` ring when unseen and a `hairline` ring when seen.
  - **The mobile viewer (`openStory` / `_StoryViewer` in `lib/features/shared/nav.dart`) shows images only (`SwImage`). It has no video.** The web viewer (`apps/web/src/components/home/stories.tsx`) is also image-only.
- **Discover:**
  - `Look` holds one `media` (image or video), caption, credit, brand, department, published flag and counters. It has `LookProductTag` and `LookReaction`.
  - The feed is `GET /v1/looks`. Mobile: `features/discover/discover_screen.dart` (`LookPage` plays video with preload and shows `ALoader xs` while buffering). Web: `screens/discover.tsx` (`StreamVideo`, HLS/MP4).
- **Home sections:** `HomeSection` types are in `marketing/models.py`, built in `marketing/services.py`. Mobile `HomeSection` switch is in `home_screen.dart`; web is in `screens/home.tsx`. The admin builder is `components/marketing/home-builder.tsx`. The current order is category_bar → stories → hero → new_in → …
- **Admin content:** `components/marketing/looks.tsx` has the Looks feed / Stories / Banners tabs.
- **Settings:**
  - Pydantic groups and `SECRET_FIELDS` / `PUBLIC_CONFIG_PICK` are in `core/settings_schema.py`. `INTEGRATIONS` metadata is at `core/settings_schema.py:491`. Testers are in `core/integrations/testers.py` (`TESTERS` map).
  - Admin form metadata is in `apps/admin/src/lib/settings-meta.ts`. Secrets are encrypted, masked and audit-logged.
- **Media:**
  - `media/pipeline.py` `process(media_id)` handles images (renditions, ThumbHash) and video (HLS/MP4 + poster).
  - Ingest pattern to copy: `seed.py:173 media_for()` puts the bytes in S3 under `uploads/…`, creates `Media(status="UPLOADED")`, then calls `pipeline.process`. Do it the same way, but in a Celery task.
- **Scheduler:** Celery beat in `smartwear/celery.py` (static `beat_schedule`). Webhooks live in app `urls.py` files (for example `commerce/urls.py: webhooks/snippe`).

---

## 2. META FACTS THAT SHAPE THE DESIGN (confirm against current docs)

### 2.1 Instagram (Instagram Graph API)
- Requires an Instagram **Business or Creator** account. The old Basic Display API for personal accounts is gone.
- Two connection modes. Support both, chosen by a setting:
  - **Instagram API with Instagram Login** (`graph.instagram.com`; no Facebook Page needed; long-lived user token about 60 days, refreshable).
  - **Instagram API with Facebook Login for Business** (`graph.facebook.com`; Instagram account linked to a Page; Page/System-User tokens).
- Reading uses the business basic permission for the chosen mode (for example `instagram_business_basic`, or `instagram_basic` + `pages_show_list` + `pages_read_engagement`). Confirm the names.
- Edges and fields to use:
  - `/{ig-user-id}/media` with fields `id, media_type (IMAGE|VIDEO|CAROUSEL_ALBUM), media_product_type (FEED|REELS|STORY), media_url, thumbnail_url, permalink, caption, timestamp, children{id,media_type,media_url,thumbnail_url}`;
  - `/{ig-user-id}/stories`, returning only stories currently live (24 h);
  - `/{ig-user-id}?fields=username,name,profile_picture_url,media_count`.
- **There is no webhook for "new post published", so poll.** The `story_insights` webhook (fired when a story expires) can be used as an optional expiry signal.
- **Media URLs are temporary CDN links.** Always download them and store them in our S3. Never hot-link.
- Respect the rate limits (Business Use Case usage headers). Back off when usage passes 80%.

### 2.2 WhatsApp (WhatsApp Business Platform — Cloud API)
- **Meta does not offer any API to read or publish WhatsApp Status** (neither yours nor your contacts'). Do not pretend otherwise and do not scrape. Implement WhatsApp "Status" in the app as follows.
- **"Send it to the shop's WhatsApp number."**
  - Authorised staff send a photo or video (with an optional caption) to the business's Cloud API phone number.
  - The **`messages` webhook** delivers it. The server downloads the media (`GET /{media-id}` → temporary URL → download with the bearer token), runs it through our pipeline and publishes it as a **WhatsApp status item** (green ring) that expires after 24 h (configurable).
  - Staff phones that are not on the allowlist are ignored.
  - Commands in the caption: `#status` (default when the setting `defaultKind=status`), `#discover` (publish a video as a clip in Discover instead), `#draft` (hold for review), `#ROJ0142` (product code tag).
  - After processing, the server replies to the staff member with a short confirmation ("Added to Stories · expires 18:04", or the reason it failed). This is allowed because the staff member messaged first, which opens the 24 h service window.
- **Admin upload fallback:** in Admin, "New WhatsApp status" lets staff upload media directly with source `whatsapp`, for times when forwarding isn't convenient.
- Credentials:
  - **WhatsApp Business Account ID**, **Phone number ID**, and a **permanent System User access token** (created in Business Settings → System users, with `whatsapp_business_messaging` + `whatsapp_business_management`);
  - the **App secret** (for webhook signatures) and a **Webhook verify token**.
- Webhook verification: `GET` with `hub.mode`, `hub.verify_token`, `hub.challenge`. Every `POST` must check `X-Hub-Signature-256` (HMAC-SHA256 of the raw body with the App secret).

### 2.3 One Meta App
Both products live in **one Meta App** at developers.facebook.com/apps (App ID + App Secret shared), plus the Meta Business portfolio. Model the settings this way: a shared `meta` group and two product groups.

---

## 3. CONFIGURATION (database-driven, Admin → Settings → Integrations)

Add three groups to `core/settings_schema.py`, with secrets in `SECRET_FIELDS`, `INTEGRATIONS` metadata, `TESTERS` and `settings-meta.ts` labels and help:

**`meta`**: "Meta App"
- `appId`;
- `appSecret` (secret);
- `graphApiVersion` (default: the current stable version at implementation time, e.g. `"v24.0"` — check);
- `webhookVerifyToken` (secret; auto-generated with a "Regenerate" button).
- Console links: https://developers.facebook.com/apps, https://business.facebook.com/settings.

**`social.instagram`**: "Instagram"
- `enabled`;
- `loginMode` (`instagram_login` | `facebook_login`);
- `igUserId`, `username` (read-only, filled by the tester), `accessToken` (secret), `tokenExpiresAt` (read-only), `pageId` (facebook_login only);
- import toggles `importStories` / `importPosts` / `importClips` (all true);
- `autoPublish` per kind (stories true, posts true, clips false → review queue);
- `pollPostsMinutes` (10), `pollStoriesMinutes` (5);
- `skipHashtag` (`#noapp`), `productCodePattern` (regex, default `#?ROJ-?(\d{3,6})`, mapped to product SKU/code);
- `showSourceLink` ("View on Instagram", true).

**`social.whatsapp`**: "WhatsApp Business"
- `enabled`;
- `wabaId`, `phoneNumberId`, `displayPhone` (read-only), `accessToken` (secret, System User);
- `staffNumbers` (E.164 list);
- `defaultKind` (`status` | `discover`);
- `statusHours` (24, range 1–72);
- `autoPublish` (true);
- `replyConfirmations` (true).

**Shown on the integrations page:**
- **Webhook callback URLs** with copy buttons: `https://<api>/v1/webhooks/meta/whatsapp` and `https://<api>/v1/webhooks/meta/instagram` (computed from the API base URL setting).
- A **step-by-step setup card for each product** that mirrors the Meta console flow:
  - create the app → add the product;
  - connect the account / add the phone number;
  - generate the token, with the required permissions listed;
  - paste the callback URL + verify token;
  - subscribe the `messages` field (WhatsApp);
  - press **Test connection**.
- **OAuth "Connect Instagram" button** (preferred over pasting a token). Redirect to the Instagram/Facebook authorize URL with our `appId` and redirect URI, then exchange the code server-side for a long-lived token and store it. Keep the "paste a token" fallback.

**Testers (`TESTERS`):**
- **Meta App:** `GET /{appId}?access_token={appId}|{appSecret}` resolves.
- **Instagram:**
  - profile fetch (username, picture, media count);
  - token expiry (`debug_token` or refresh info);
  - one `media` page (counts by kind);
  - one `stories` call;
  - a clear message naming any missing permission.
- **WhatsApp:**
  - `GET /{phoneNumberId}?fields=display_phone_number,verified_name,quality_rating`;
  - `GET /{wabaId}/subscribed_apps` (warns if our app isn't subscribed);
  - optional "Send test message" to a number the admin types (uses the `hello_world` template, since free text needs an open window).

**Token health:**
- A daily task refreshes the Instagram long-lived token when it has less than 15 days left.
- If refresh fails, a banner appears on the admin dashboard and the integrations page shows "Failing".

Public config (`PUBLIC_CONFIG_PICK`) exposes only: `social.instagram.username`, `showSourceLink`, and whether each source is enabled. **Never** tokens or IDs.

---

## 4. DATA AND PIPELINE (API)

### 4.1 Models — new app `social` (keep `marketing` clean)
- `SocialAccount`:
  - `provider` (instagram|whatsapp), `external_id`, `handle`, `display_name`, `avatar` (Media);
  - `last_synced_at`, `last_error`.
- `SocialItem`:
  - `provider`, `external_id` (unique with provider), `kind` (story|post|clip);
  - `caption`, `permalink`, `posted_at`, `expires_at` (stories/status);
  - `status`: `pending` (review) | `live` | `hidden` | `expired` | `deleted` | `failed`;
  - `raw` (JSON), `account` FK, `sender` (WhatsApp staff number, masked in admin lists).
- `SocialItemMedia`: item FK, Media FK, `sort_order`, `type`. A carousel has N rows.
- `SocialItemProduct`: item FK, product FK, `source` (code|manual).
- **Link into the existing surfaces instead of duplicating viewers:**
  - **clip** → create or update a `Look` (`source="instagram"|"whatsapp"`, `social_item` FK, the media). It is published when the item is `live` and unpublished when `hidden` or `deleted`. Its product tags come from `SocialItemProduct`, with even x/y spacing.
  - **story/status** → create a `StoryItem` (adding `source`, `expires_at` and `social_item` FK to `StoryItem`) under **one system `Story` per provider account**. Add `Story.source = editorial|instagram|whatsapp`; the cover is the account avatar and the title is the handle / "WhatsApp". The provider bubble is hidden when it has no live, unexpired items.
  - **post** → served by the new `posts` Home section (§5.3) directly from `SocialItem`.
- Migrations add these fields with defaults (`source="editorial"`), so existing stories and looks are untouched.

### 4.2 Sync (Celery)
- Add beat entries. Intervals come from settings: use a dispatcher task that runs every minute and checks the elapsed time.
  - `social.sync_instagram_media`: pages through `/media` until it reaches known IDs (cap 50 per run). Classify:
    - `REELS` or `VIDEO` → **clip**;
    - `IMAGE` or `CAROUSEL_ALBUM` → **post** (keep video children inside carousels as video slides).
  - `social.sync_instagram_stories`: `/stories` → **story** with `expires_at = timestamp + 24h`.
  - `social.expire`: every minute. Expires stories and status items, then removes their `StoryItem`s.
  - `social.detect_deleted`: hourly. Items from the last 30 days that no longer come back from the API become `deleted`, and their surfaces are removed.
  - `social.refresh_tokens`: daily.
- **Ingest task** `social.ingest_media(url, purpose)`:
  - allowlist the download hosts (Meta CDNs only, e.g. `*.cdninstagram.com`, `*.fbcdn.net`, `lookaside.fbsbx.com`) to prevent SSRF;
  - stream with a size cap (images 25 MB, video 300 MB);
  - check type with `pipeline.sniff`;
  - put the file in S3 and create the `Media` record, then `pipeline.process` (renditions, ThumbHash, HLS + poster).
  - The item goes `live` only after **all** its media are `READY`.
  - Retries with backoff. After the final failure the item becomes `failed` with a readable reason.
- Idempotent everywhere (`external_id` unique; re-runs update the caption and status and never duplicate).
- Caption parsing: `skipHashtag` → hidden; product codes → `SocialItemProduct`; hashtags kept for display.
- Cache invalidation: bump the Home/stories/looks cache when an item goes live, expires or is deleted.

### 4.3 Webhooks
- `GET/POST /v1/webhooks/meta/whatsapp`:
  - verification handshake;
  - signature check;
  - handles `messages` of type `image`/`video` from `staffNumbers` only;
  - enqueue, and return 200 fast.
  - Ignore other types (reply "Send a photo or video" to staff).
- `GET/POST /v1/webhooks/meta/instagram` (optional): verification, signature check, `story_insights` → mark the story expired early if needed.
- Store processed webhook IDs for 48 h to deduplicate retries.

### 4.4 Public API (additive only)
- `story_out` adds `source`, `account: {handle, avatar}`, and per item `type` (from media), `postedAt`, `expiresAt`, `permalink` (when `showSourceLink`), `products` (compact cards).
- `look_out` adds `source`, `postedAt`, `permalink`, `account`.
- New Home section type **`posts`**: `items: [{id, caption, postedAt, permalink, account, slides: [media…], products: [cards], likes?}]`, newest first, `limit` from config (default 10).
- `GET /v1/social/posts/<id>` returns one post (for the viewer and deep links).
- **Migration:** insert an enabled `posts` section **right after `hero`** (titled "From our Instagram" / Swahili "Kutoka Instagram yetu"). Like other sections, it hides itself while it has no posts.

---

## 5. UI — MOBILE (Flutter) AND WEB (mirror the same design)

### 5.1 Source colours (new tokens, light and dark)
- `instagramRing`: a gradient sweep that is **red-dominant**, like Instagram story rings: `#FEDA75 → #FA7E1E → #D62976 → #962FBF`, with the red-magenta `#D62976` filling the largest arc. Solid fallback colour `#E1306C`.
- `whatsappRing`: `#25D366 → #128C7E` gradient. Solid fallback colour `#25D366`.
- These colours are used **only** for rings, the tiny source badges and the viewer progress accent. Never for buttons or text blocks.
- Source badge: a 16 dp circle at the bottom-right of a bubble, with a 2 dp `canvas` border and the ring gradient as fill. Inside is a minimal white glyph drawn as an SVG/CustomPainter: Instagram = rounded square + circle + dot; WhatsApp = speech bubble + handset. Keep the glyphs generic and do not embed official logo files.

### 5.2 Stories row (Home) — keep its size and layout
- Bubble sizes, spacing and labels stay exactly as they are today (68 dp, 112 dp row).
- Ring by source:
  - editorial: gold `accent` (unchanged);
  - instagram: `instagramRing` sweep gradient;
  - whatsapp: `whatsappRing`.
  - Every ring is 2.5 dp with a 2.5 dp `canvas` gap. **Seen** → `hairline` ring for all sources (as today).
- Labels: Instagram → `@handle` (ellipsised); WhatsApp → "WhatsApp" (Swahili: "WhatsApp"); editorial → its title.
- Order (setting `stories.order`, default): unseen social → unseen editorial → seen social → seen editorial.
- An unseen ring gets a subtle slow shimmer: the gradient rotates 360° over 6 s while on screen, paused offscreen and with Reduce Motion. A new item arriving pops the bubble in with the existing `Bump`.
- Skeleton is unchanged.

### 5.3 Story viewer — upgrade (mobile `nav.dart` and web `stories.tsx`)
- **Video support:**
  - use the same adaptive player as Discover (HLS/MP4, muted until the first tap, then remember the sound choice);
  - the progress bar follows the video duration;
  - buffering shows `ALoader xs` in the header;
  - preload the next item.
- **Header:** avatar with its source ring, handle or "WhatsApp", relative time ("2h"), the source badge, and on the right, close + a **"View on Instagram"** text button (Instagram only, opens the permalink).
- **Progress segments:** white on a 30% white track. The **active segment has a 1 dp underline in the source colour**, a small detail that shows where the story came from.
- **Gestures:** tap left/right, hold to pause (hide the chrome), swipe down to close (with drag-scale), swipe sideways between story groups.
- **Transition between groups:** a 3D **cube rotation** (perspective, about 300 ms, `SwMotion` curve) when swiping between groups; a cross-fade with Reduce Motion.
- **Caption:** bottom, 3 lines with a "more" expand. Hashtags are dimmed and product codes hidden.
- **Products:** if the item has products, a frosted **"Shop · 2"** pill opens the existing look-products sheet (reuse it).
- **Expiry:** an item that expires while open plays to its end, then the viewer skips it.
- Seen tracking is unchanged.

### 5.4 Posts section on Home (new) — "From our Instagram"
- `SectionHeader(title, onViewAll → Posts page)`. Under the title, a `caption`/`muted` line: "@handle · Instagram" with the badge.
- **Horizontal snapping rail** of post cards. Each card is **78% of the screen width** (max 340 dp) so the next one peeks in, with `SwSpace.s3` gaps, and `PageScrollPhysics`-style snapping per card.
- **Card design** (editorial, clean):
  - Image area 4:5, `SwRadius.md`, ThumbHash blur-up, `SwImage` with `cacheWidth`.
  - Top-left: a small **slide counter pill** ("1/4") for carousels, frosted. Top-right: the Instagram badge (16 dp).
  - Carousel hint: the card shows the first slide. When it is mostly visible and idle for 2.5 s, it gently cross-fades to slide 2 and back (one loop only; disabled with Reduce Motion), so customers can tell it is a carousel. **No nested horizontal swiping inside the rail** (it would conflict with the rail scroll).
  - Below the image:
    - caption, 2 lines (`bodyS`, `ink`), hashtags in `muted`;
    - then a row with the relative time (`caption`, `muted`) and, if products are tagged, a **"Shop 3"** text pill (accent outline) on the right.
  - Press: `PressableLink` scale. Product prefetch on press-down. **Shared-element hero** from the card image into the post viewer.
- **Skeleton:** 2 card skeletons matching the card.
- Entrance: `Reveal` on the first build only.

### 5.5 Post viewer (new route `/post/:id`, mobile + web)
- Full-screen on `canvas`. Top bar: back, handle with badge, time, and "View on Instagram".
- **Slides:** `PageView` (web: scroll-snap) of the slides at their native aspect ratio, capped at 4:5–1:1, with pinch-to-zoom and double-tap zoom. Dot indicator (active dot `ink`, others `hairline`). Video slides play muted with tap-to-unmute.
- **Below:** full caption (expandable; links and hashtags styled), then a **"In this post"** product rail (existing `ProductRail` / cards) when products are tagged, then "More from our Instagram" (the next 6 posts as a 3-column grid of square thumbs).
- Close: swipe down or back, with a hero return to the card.
- Deep link `/post/:id` works on mobile (router) and web (SSR page with OG image = first slide).
- **Posts page** (View all): a 3-column square grid (like an Instagram profile grid), with infinite scroll and a carousel glyph on multi-slide posts. Tapping opens the viewer.

### 5.6 Discover (clips)
- Instagram and WhatsApp clips appear in the **same** feed as Looks, ordered by `published_at`. Keep the layout. No new tabs.
- On a clip from a social source, add a small frosted **source chip** above the caption: badge + "@handle · 2h". Tapping it opens the permalink when `showSourceLink` is on.
- "Shop this look" works from tagged products as today.
- Video poster from the pipeline; buffering stays `ALoader xs` (already in place).

### 5.7 Web specifics
- Mirror §5.2–5.6 in `apps/web` with the same tokens. Stories viewer with video, the posts rail (CSS scroll-snap, the same 78% cards on phones, 3–4 visible cards on desktop with arrow buttons as in the existing rails), `/post/[id]` page, and the Discover source chip.
- Links use the existing pending/loader pattern (`NavLink`/`PLink`) so tapping a post shows our loader in place until the viewer renders.

---

## 6. ADMIN

### 6.1 Settings → Integrations
Add "Meta App", "Instagram" and "WhatsApp Business" cards, each with status (Configured / Not configured / Failing), the setup guide (§3), callback URLs with copy buttons, Connect/Test buttons and the token expiry date.

### 6.2 Marketing → **Social** (new page; add it to the nav next to "Looks & stories")
- **Accounts strip:** avatar, handle, last sync ("4 min ago"), the next scheduled sync, an **"Import now"** button (ActionButton with our loader), and the error, if any, in plain words.
- **Tabs: Stories · Posts · Clips**, with counts. Each list shows:
  - thumbnail (carousel/video glyphs), caption excerpt, source badge, posted time;
  - for stories: expiry countdown;
  - status pill (Live / Review / Hidden / Expired / Failed);
  - tagged products.
- **Row actions:** Publish, Hide, Tag products (product picker; for clips, drag the tag dots on the media exactly like the Looks editor), Edit caption override (the original is kept), Move clip ↔ post (for a mis-classified video), Retry (failed), Open on Instagram.
- **Review queue:** when `autoPublish` is off for a kind, new items land in **Review** with a badge count in the nav.
- **WhatsApp panel:** the allowlisted staff numbers (edited in Settings, shown here), the last messages received with their outcomes, and "New WhatsApp status" (upload) as the fallback.
- **Filters and search:** by source, status and date.
- Everything is audit-logged.

### 6.3 Home builder
- A `posts` section editor: title / Swahili title, limit, show-caption toggle.
- In the stories section editor: an order option and a "Show social stories" toggle.

---

## 7. QUALITY, SECURITY, TESTS

- **Security:**
  - Webhook signature checks on every POST.
  - Constant-time comparison of the verify token.
  - Tokens never leave the server. Logs redact tokens and phone numbers (show the last 3 digits).
  - Download host allowlist + size caps.
  - The staff allowlist enforced before any download.
- **Performance:** the Home payload stays cached. Social media are always served from our CDN renditions. Viewers preload only one item ahead. 60 fps in the rail and the viewer (profile build).
- **l10n:** every string in English and Swahili.
- **Reduce Motion:** fallbacks everywhere (no cube, no shimmer, no auto slide hint).
- **Tests (pytest):**
  - classification (REELS → clip, CAROUSEL → post with N slides, STORY → story with `expires_at`);
  - idempotent re-sync;
  - deleted detection;
  - expiry removes `StoryItem`s;
  - `#noapp` skip;
  - product-code tagging;
  - WhatsApp webhook: bad signature 403, unknown sender ignored, image from staff → status item live after processing, `#discover` → Look, `#draft` → review;
  - verify handshake;
  - testers with mocked Meta responses;
  - public payloads are additive (old fields intact).
- **Tests (Flutter widget, web Playwright):**
  - ring colour per source and seen state;
  - story viewer plays video and advances on video end;
  - posts card opens the viewer with hero;
  - carousel dots;
  - Discover source chip;
  - loader-only checks.
- A management command **`simulate_social`** creates fake Instagram posts/clips/stories and a WhatsApp status from local fixture files, so the whole UI can be demoed and screenshot without Meta credentials.

## 8. MILESTONES (each ends with run → screenshots → compare → fix)
0. Baseline screenshots.
1. Settings groups, testers, the OAuth connect flow, the integrations UI with setup guides and webhook URLs.
2. The `social` app models + migrations (`Story.source`, `StoryItem` fields, `Look` fields), the ingest task, Instagram sync, expiry, deleted detection, token refresh, `simulate_social`.
3. WhatsApp webhook flow (staff media → status / clip / draft) with confirmations.
4. Public payloads, the `posts` section + migration, the post endpoints.
5. Mobile: rings + badges, viewer with video + cube + shop pill, posts rail + post viewer + posts page, Discover source chip.
6. Web: the same.
7. Admin Social page, review queue, Home builder editors.
8. Polish: animation pass, Reduce Motion, l10n, dark mode, text scale, tests green (`uv run pytest -q`, `flutter analyze && flutter test`, `pnpm -w typecheck lint test`), after screenshots, and a short recording of: post on Instagram (simulated) → appears in Posts → open viewer; reel → Discover; story → red ring → viewer; WhatsApp photo → green ring.

## 9. DEFINITION OF DONE
- Admin can paste or connect the Meta credentials, see green Test connection results, and see the webhook URLs and setup steps without leaving the page.
- Instagram **posts** (single or carousel + caption) appear in the **Home Posts rail** and a beautiful post viewer. **Reels and videos** appear in **Discover**. **Stories** appear in the Stories row with a **red Instagram-style ring**, and disappear when they expire.
- Photos and videos that staff send to the WhatsApp Business number appear as **WhatsApp status** with a **green ring** for 24 h. WhatsApp offers no Status API; the admin page says this plainly and offers the upload fallback.
- Everything is consistent with the existing design, animated smoothly, uses only our loader, and works on mobile and web, light and dark.

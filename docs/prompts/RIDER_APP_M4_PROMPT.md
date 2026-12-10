# ROOM OF JEANS — MILESTONE 4: THE SEPARATE RIDER APP (Flutter) + CARRY-OVER FIXES

> Paste this into the coding agent working in `imanichizenga/smartwear`. Written against `main` at `5973da9` (Dec 10, 2026). It continues `docs/prompts/DELIVERY_RIDER_APP_PROMPT.md` (milestones 1–3 are done). Read that prompt's §0, §4, §6 and §7 first; this document overrides it where they differ.
>
> **Decision (owner):** the rider app is a **separate Flutter app**, with its own project, its own store listing and its own Firebase app. It is not a flavor of the customer app.

---

## 0. RULES
- Extend what exists. Move code, don't rewrite it. Keep git history readable: do the moves in their own commits.
- Same design system, same motion, **only our gold loader**, English and Swahili, light and dark, Reduce Motion fallbacks.
- Before and after screenshots of every rider screen (360/390, text scale 1.0/1.3, light/dark), plus a screen recording of a full simulated delivery done **in the rider app** (`simulate_delivery` drives the customer side).
- All tests green in CI for **both** apps.

---

## 1. WHERE WE ARE (verified)
- Milestones 1–3 are done: maps simulation and contract tests, push sandbox, on-site store registration, nearest-store naming, auto-confirmed location, manual dispatch, the `STARTED` status, the server arrival rule, socket location ingestion, `RouteFollower` smooth motion, and no polling in tracking.
- **Rider screens still live inside the customer app:** `apps/mobile/lib/features/rider/rider_screens.dart` (1,150 lines) and `rider_state.dart` (189), routes `/rider` and `/rider/earnings` in `apps/mobile/lib/router.dart:132`. There is also a web rider page: `apps/web/src/app/rider/page.tsx` + `screens/rider.tsx` (448 lines).
- **Shared code is cleanly separable:** `lib/core` (1.8k lines), `lib/ui` (3.7k), `lib/design`, `lib/brand`, `lib/l10n` import nothing from `features/`. The one problem is `lib/core/providers.dart`, which mixes shared providers (prefs, theme, online, config, session) with customer-only ones (home, categories, products, cart, wishlist, orders, loyalty).
- **Current rider order screen** (`docs/screenshots/mobile/m3-390-10-rider-start-*.png`):
  - it shows only one line of items, with no product images, no price breakdown and no collapsible snap points;
  - Start is a plain button;
  - no route is drawn before Start;
  - the rider dot sits on top of the gold store dot and looks messy;
  - there are no History / Delivered tabs.
- **Push tokens have no "which app" field** (`notifications.models.PushToken`: provider, platform). Once there are two apps, a person who is both a customer and a rider would get rider alerts in the shopping app and shopping pushes in the rider app.
- **Release builds are signed with the debug key** (`apps/mobile/android/app/build.gradle.kts:70`). App IDs are `africa.smartwear.smartwear` (Android namespace/applicationId and iOS bundle).

---

## 2. MONOREPO STRUCTURE (do this first, in its own commit)

```
apps/
  mobile/            customer app (unchanged name; "Room Of Jeans")
  rider/             NEW Flutter app ("Room Of Jeans Rider")
packages/
  roj_flutter/       NEW shared Dart package (path dependency of both apps)
    lib/
      core/          api, session, realtime, location, geo, money, follow, push, upload, telemetry
      ui/            pressable, kit (base widgets), motion, icons, sw_map (+ markers), sw_image
      design/        tokens.g.dart, theme
      brand/         a_loader, animated_webp, wordmark, brand, roomofjeans.g.dart
      l10n/          strings + messages.g.dart (shared keys; app-specific keys may live in each app)
```

- Move `core/ ui/ design/ brand/ l10n/` from `apps/mobile/lib` into `packages/roj_flutter/lib`, and update imports in `apps/mobile` to `package:roj_flutter/...`.
- **Split `core/providers.dart`:**
  - shared → `roj_flutter/core/app_providers.dart` (prefs, themeMode, online, config, session, api, realtime);
  - customer-only (home, categories, products, cart, wishlist, orders, loyalty, looks…) stays in `apps/mobile/lib/state/`.
- Catalog widgets in `kit.dart` (ProductCard, PriceTag, TierTable…) may stay in the package if they are needed by both apps. The rider app needs compact product rows and price display. Otherwise keep them in the customer app.
- Keep the generated files' generators (tokens, brand, l10n scripts in `tool/` / `packages/*/scripts`) writing to the new package paths.
- **No behaviour change in the customer app.** All of its tests and screenshot tests must pass unchanged after the move.

---

## 3. THE RIDER APP (`apps/rider`)

### 3.1 Identity and setup
- **App IDs: decide before the first upload; they can never change after publishing.** Ask the owner to choose. Propose `tz.co.roomofjeans.rider` (and, while the customer app is not yet published, consider moving it to `tz.co.roomofjeans.app`). Put the chosen IDs in `docs/DECISIONS.md`.
- Names: "Room Of Jeans Rider" (short label "ROJ Rider"). Icon: the Room Of Jeans sticker with a small gold scooter badge (generate it with the brand asset pipeline). Splash and intro: the same animated sticker and gold loader as the customer app.
- **Firebase:** a second Android and iOS app in the same Firebase project, with its own `google-services.json` / `GoogleService-Info.plist` (follow the same git policy as the customer app). Document this in `docs/CONFIGURATION.md`.
- **Release signing for both apps:**
  - `key.properties` + upload keystore read from env/CI secrets;
  - never commit keys;
  - a clear error if missing in release;
  - debug keeps the debug key.
- Dependencies: only what the rider app needs (riverpod, go_router, dio via the package, google_maps_flutter, geolocator + background location, firebase_messaging, flutter_local_notifications, url_launcher, image_picker, audio for the assignment sound, `roj_flutter`). **No** catalog, search, social, video or Google Sign-In packages.
- Android:
  - permissions `ACCESS_FINE_LOCATION`, `ACCESS_BACKGROUND_LOCATION`, `FOREGROUND_SERVICE_LOCATION`, `POST_NOTIFICATIONS`, `CALL_PHONE` not needed (use the dialer intent);
  - a **prominent disclosure screen** before requesting background location (required by Google Play) and a Play Console declaration note in the docs.
- iOS: `UIBackgroundModes` location + remote-notification, the location usage strings (English/Swahili via InfoPlist.strings).

### 3.2 Sign in (riders only)
- Phone OTP through the existing Beem flow.
- The server issues a **rider-scoped session** (claim `app=rider`) only if a `Rider` exists for that user:
  - `APPROVED`/`ACTIVE` → in;
  - `PENDING` → "Waiting for approval" screen with support contact;
  - `SUSPENDED` → a reason screen;
  - no rider → "This number isn't registered as a rider", with a contact button.
- Customer sessions can't call rider endpoints, and vice versa. Add tests.

### 3.3 Navigation: labelled bottom tabs (same style as the customer app)
**Home · History · Delivered · Profile**

**Home**
- **Header:** photo + name, rating, and a large **Online/Offline** toggle (spring animation, haptic, gold glow when online). Going online asks for location if needed.
- **Today strip:** deliveries done, earnings, distance travelled.
- **"Assigned to you"** list. Each card has:
  - order number;
  - **store name** (gold dot);
  - customer area (black dot);
  - up to 3 product thumbnails;
  - **total price**;
  - payment badge: "Paid" or "Collect TZS 120,000";
  - distance to the store and a status chip.
- New assignments arrive in realtime (`rider.<id>` room). The card slides in, with the assignment sound (from settings) and vibration. If the app is backgrounded, a high-priority push opens the order.
- Pull to refresh uses the gold loader. Empty state: illustration + "No deliveries yet — stay online to receive orders".

**Order screen** (the heart of the app)
- A **full-screen map** with markers per the shared spec:
  - client black dot with halo;
  - rider blue dot with heading cone;
  - store gold dot with storefront glyph and name chip.
- **Fix the overlap:** when the rider is within 30 m of the store or client, draw the rider as a blue ring **around** that marker (merged state) instead of two dots on top of each other.
- **Route:**
  - before Start, a dashed `ink` line rider → store;
  - after pickup, solid `ink` 5 dp with a white casing to the customer, the travelled part faded;
  - re-route on `job.route`.
- **Bottom sheet with three snap points**, remembered per session:
  - *Peek (≈ 112 dp):* status line + ETA + distance + the **primary action**;
  - *Half:* a horizontal product image strip (tap to view large), item list with size/colour/qty and line prices, subtotal / delivery / **total**, payment type, landmark note;
  - *Full:* customer name, masked phone, store details, full timeline with times.
  - Drag the handle or tap the map to minimise. A small "Show details" chip brings the sheet back.
- **Primary action by state** (one big button):
  - **Slide to Start** (a slide control with gold progress; accidental taps can't trigger it);
  - **Arrived at store**;
  - **Picked up** (optional photo, per settings);
  - **Navigate** (secondary, opens Google Maps / Apple Maps turn-by-turn);
  - **I've arrived** (manual fallback);
  - **Complete** (PIN pad → cash collected confirm → optional proof photo).
- **Arrival:** when the server emits `job.arrived`, show a banner sliding from the top with a haptic and a sound: **"Order arrived — call {customer phone}"**.
  - Buttons: **Call** (in-app call once milestone 7 exists; until then it is the native call) and **Phone call** (`tel:` dialer), plus **Chat**.
  - The banner stays until dismissed or completed.
- **"Can't do this delivery":** a reason sheet → `rider_release`, which goes back to admin assignment.

**History:** every job grouped by day, with filters (completed / cancelled / released). A job page shows a **route replay** (scrubber animating the recorded pings), the timeline, items and earnings.

**Delivered:** successful deliveries only, with earnings per job, totals for today/week/month (a small bar chart using existing chart tokens), ratings received, and a link to payouts.

**Profile:** photo, vehicle, documents with expiry warnings, payout method, language, theme, notification sound test, support chat, app version, sign out.

### 3.4 Location streaming (background-capable)
- While Online or on an active job: an Android foreground service (persistent notification "Room Of Jeans Rider — sharing location for order RJ-…") or iOS background location.
- Send fixes over the **websocket**, using the message format M3 already ingests. Every 2–3 s while moving, every 15 s while idle, distance filter 8 m, fewer updates below 20% battery.
- An offline buffer replays in order when the socket returns (HTTP batch fallback).
- Stop everything when Offline and no job is active. Show a clear "Location off" warning card on Home if permission is downgraded.

### 3.5 Notifications (rider app)
- Channels: **Assignments** (high importance, custom sound), **Job updates**, **Chat**. Tapping a notification deep-links to the order.

---

## 4. REMOVE RIDER MODE FROM CUSTOMER SURFACES
- Customer app: delete `features/rider/*` (it now lives in `apps/rider`) and the `/rider*` routes. A rider who opens an old link sees an elegant "Deliveries now live in the Room Of Jeans Rider app" page with store buttons (links from `riderApp` settings).
- Customer web: replace `/rider` with the same "Get the Rider app" page (keep the URL so old links don't 404).
- Keep every rider **API** endpoint; the rider app uses them.

---

## 5. SERVER CHANGES FOR TWO APPS
- `PushToken.app: "customer" | "rider"` (migration; existing tokens = customer). The register endpoint takes `app`. Each push declares its target app:
  - assignments, job updates and rider chat → **rider** tokens only;
  - order tracking, marketing, product pushes and customer chat → **customer** tokens only.
- The push sandbox/outbox shows the target app per message.
- Rider-scoped sessions (§3.2). Websocket auth honours the app claim: rider sockets can send `rider.location`; customer sockets can't.
- Settings `riderApp`: Play Store / App Store links, minimum version (the force-update screen in the rider app), assignment sound choice.
- Admin → Riders: an "App" column (installed version, last seen, push enabled, location permission state from telemetry).

---

## 6. CI
- `.github/workflows/ci.yml`: `flutter analyze` + `flutter test` for `packages/roj_flutter`, `apps/mobile` and `apps/rider`. Debug builds of both apps (Android at least). Cache pub.
- Golden/screenshot tests for the rider screens, using the existing screenshot test pattern.

---

## 7. TESTS (minimum)
- Package move: all existing customer tests pass unchanged.
- Rider app:
  - the sign-in gate (approved / pending / suspended / not a rider);
  - the Home list reacts to `job.assigned` from a mocked socket;
  - order screen snap points;
  - slide-to-Start;
  - the arrival banner appears on `job.arrived` and launches `tel:`;
  - complete with PIN + cash confirm;
  - History replay scrubs;
  - location sender throttling and offline buffer replay.
- API:
  - push targeting by app;
  - rider-scoped session enforcement (HTTP + socket);
  - telemetry for the rider app.

---

## 8. DEFINITION OF DONE
- `apps/rider` builds and runs as its **own app** (its own ID, name, icon, Firebase app, signing). Customers never see rider features; riders never see shopping.
- A full simulated delivery is done end to end from the rider app: assigned → slide to Start → live map with the collapsible order card (images, items, total) → arrival banner "Order arrived — call +255…" → native call → PIN + cash → Delivered. The customer app and the admin watch it live.
- Pushes reach the right app. Release signing works for both apps from CI secrets.
- Screenshots, recording and docs (`CONFIGURATION.md`: two Firebase apps, signing, background location declaration; `DECISIONS.md`: separate app, package split, app IDs).

## 9. AFTER THIS (unchanged from the main delivery prompt)
- **M5** Admin Live Operations (route labels, drawer with Order / Client / Rider / Chat, queues, follow, replay).
- **M6** 3-party chat.
- **M7** In-app calls (LiveKit + CallKit / ConnectionService, native fallback).
- **M8** Product push composer.
- **M9** Polish and launch readiness.

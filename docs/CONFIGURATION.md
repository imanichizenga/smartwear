# Configuration

Everything is edited in **Admin → Settings** and stored encrypted in the database (see the brief, §4). Environment variables are only `DATABASE_URL`, `REDIS_URL`, `MASTER_ENCRYPTION_KEY`, plus native build-time values below. Production servers add a few deployment variables (`APP_ENV`, `ALLOWED_HOSTS`, `HSTS_SECONDS`, …), listed in [DEPLOYMENT.md §4](DEPLOYMENT.md#4-environment-reference).

## Payments — Snippe (Settings → Payments)

| Setting | Where to get it |
|---|---|
| Mobile money provider | Choose **Snippe** |
| Public API URL | The public HTTPS address of this API, e.g. `https://api.smartwear.co.tz`. Snippe posts results to `{url}/v1/webhooks/snippe` (sent with every request — no dashboard setup needed). |
| API key (`snp_…`) | [snippe.sh/dashboard](https://snippe.sh/dashboard) → Settings → API Keys → Create. Scopes: `collection:read`, `collection:create`; add `disbursement:read`, `disbursement:create` for rider payouts. Shown once. |
| Webhook secret | Snippe dashboard → Settings → Webhook Secret. Unsigned/forged/stale (>5 min) results are rejected. |
| API base URL | Leave `https://api.snippe.sh`. |
| Pay riders by | `manual` (record cash/bank payouts) or `snippe` (mobile-money payout to the rider's wallet). |
| Smallest payout / Payout description | Minimum Snippe payout (TZS) and the statement narration. |

**Test connection** reads the Snippe balance, checks the webhook secret and URL, and (if payouts are on) calls the payout-fee endpoint to prove the disbursement scope.

Transactions: [snippe.sh/dashboard/payments/transactions](https://snippe.sh/dashboard/payments/transactions) — mirrored in Admin → Payments (collections) and Admin → Rider payouts (disbursements). Collections are TZS only, minimum 500, expire after 4 h.

## Brand (Settings → Business & branding → Brand version)

| Setting | What it does |
|---|---|
| Brand version | **Room Of Jeans** (default): gold intro, gold loader and moving-gold wordmark. **SmartWear Atelier (classic)**: the original Atelier A loader and SMARTWEAR wordmark. Applies to the website, this admin and the app (the app picks it up on its next config refresh and uses the cached value on cold start). |
| Store name | Leave it as the default to have the name follow the version (Room Of Jeans / SmartWear). A name you type yourself is used in both versions. |
| Intro / Loader / Logo uploads | Optional, Room Of Jeans only. Upload a square **animated WebP** for the intro (plays once) and loader (loops, transparent, ideally ≤140 KB), and a square PNG/WebP logo. **Use bundled default** removes an upload. |

Not switchable, because they are built into the app and site: the app icon, the app name under the icon, the phone's launch screen and the favicon. These are Room Of Jeans.

To regenerate the bundled files after changing the sources in `packages/brand/assets/roomofjeans/source/`, run `pnpm --filter @smartwear/brand gen:roomofjeans`, then `cd packages/roj_flutter && npx tsx tool/gen_from_packages.ts`. The first command fails if a file goes over its size budget.

To skip the intro (for example, for screenshots), add `?nosplash=1` to any website or admin URL.

## Maps — simulation first, then Google (Settings → Google Maps Platform)

| Setting | What it does |
|---|---|
| Maps provider | **Simulation** (default with no server key): place search, addresses and routes come from a built-in list of ~210 real Dar es Salaam places (`apps/api/core/fixtures/dar_places.json`, coordinates ±300 m) and road-like simulated routes. Nothing is called or billed. **Google**: Places API (New), Geocoding API and Routes API through the server key. |
| Server API key | Google Cloud → APIs & Services → Credentials. Restrict to *Places API (New)*, *Geocoding API*, *Routes API*, *Roads API*, *Geolocation API*, *Street View Static API*, and to the server's IP. |
| Address descriptors | On by default: reverse geocoding asks for landmarks ("Across the road from Shoppers Plaza") to pre-fill the landmark note. Google marks this *Experimental* outside India; Tanzania results may be sparse, and the app works the same without them. |
| URL signing secret | Optional (Google Cloud → Google Maps Platform → Credentials → *URL signing secret*). When set, Street View requests are signed, so the key alone can't be used for them past the unsigned quota. Stored encrypted. |

**Place search (Maps §3):** one search box over `GET /v1/maps/search`: saved places, where riders met the shopper, recent addresses, then Google results (Places Autocomplete, Text Search and Nearby Search, all part of *Places API (New)*, so no extra API needs enabling). The bias circle is `autocompleteRadiusMeters`. Place photos and Street View images go through signed links on our API, so the server key never reaches a client. Nothing from Places is cached (see DECISIONS.md).

**Routes (Maps §4):** travel mode is **DRIVE**, because Google has no two-wheeler routing in Tanzania. Enable *Routes API* (computeRoutes and computeRouteMatrix) and *Roads API* (snapped trips, the nearest-road hint; turn it off with `snapToRoads`; the hint shows from `nearestRoadSuggestMeters`, 30 m by default). **Route Optimization** (batching a rider's orders) is optional. Enable *Route Optimization API* in a Google Cloud project, create a service account with the role *Route Optimization Editor*, and paste its project ID and JSON key into Admin → Settings → Maps (`routeOptimizationProjectId`, `routeOptimizationServiceAccountJson`, stored encrypted). That API takes OAuth only, not the server key. Without it, our own optimiser plans the stops.

**Google Maps keys and restrictions (Maps §7).** Four keys, each locked down. Test the server key with Admin → Settings → Google Maps → *Test connection*: one line per API, with the optional ones (Route Matrix, Roads, Geolocation, Street View, Static) failing on their own without blocking the rest.

| Key | Application restriction | API restriction |
|---|---|---|
| **Server** (Admin → Settings → Google Maps, stored encrypted) | IP addresses: the API server's public egress IP(s) | Geocoding, Places API (New), Routes, Roads, Geolocation, Street View Static, Maps Static |
| **Android** (`MAPS_API_KEY` at build time) | Android apps: `africa.smartwear.smartwear` **and** `tz.co.roomofjeans.rider`, each with its debug, upload-key and Play app-signing SHA-1 | Maps SDK for Android, Navigation SDK |
| **iOS** (`ios/Flutter/Maps.xcconfig`) | iOS apps: `africa.smartwear.smartwear` and `tz.co.roomofjeans.rider` | Maps SDK for iOS, Navigation SDK |
| **Browser** (Admin → Settings → Google Maps → `browserApiKey`, served to web and admin) | Websites: the shop domain, `admin.` domain (and `localhost:*` only on a dev key) | Maps JavaScript API only |

**Reliability.** Every Google call has its own timeout (6–8 s; Route Optimization 20 s) and is retried twice with jitter on 429/5xx and network errors, honouring `Retry-After` up to 2 s. Five transient failures within 60 s open that API's circuit breaker for 60 s. While it's open, the simulation provider answers (estimated routes, the offline place list), so customers can still pin and order. A **critical** alert goes out (Admin → System health, email/SMS), and it resolves on its own once Google recovers. Key or config errors (400/403) never trip the breaker: *Test connection* explains them. Identical concurrent calls share one request.

**Quotas.** Quality comes first, so set per-API quotas in Google Cloud → APIs & Services → Quotas well above peak (rough guide for launch: Places 20k/day, Routes 30k/day, Geocoding 10k/day, Static/Street View 10k/day). The **usage-spike** alert (warning) fires when an API's calls in the last hour exceed `monitoring.thresholds.mapsSpikeFactor` × its 7-day hourly average and at least `mapsSpikeMinCalls`. That usually means a loop in the code or abuse. Also set a **budget alert** on the billing account.

**In-app navigation (Maps §5):** enable *Navigation SDK* in the same Google Cloud project as the Android and iOS keys (it needs the Maps SDK for Android / iOS too, and billing). The rider app's key must allow the rider package `tz.co.roomofjeans.rider` (debug and release SHA-1) and bundle ID. Riders accept Google's navigation terms the first time. Switches live in Admin → Settings → Rider app: `inAppNavigation` (off = always open Google Maps / Apple Maps) and `navigationVoice` (voice on by default).

**Map experience (Maps §6):** in Google Cloud → *Map Management*, create one map ID per platform: JavaScript (web and admin), Android, iOS, and one for Static Maps. Give each a light and a dark style. Paste them into Admin → Settings → Maps → *Map IDs* (`mapId`, `mapIdAndroid`, `mapIdIos`, `mapIdStatic`). A map ID turns on Advanced Markers in web and admin. Enable *Maps Static API* on the server key for the map in push notifications and the order-list thumbnails (turn it off with `staticMaps`). Static images go through our signed proxy (`/v1/maps/static`), so `PUBLIC_API_URL` must be the public https address. Our pin images are served from there too.

**Test connection** calls Geocoding, Places Autocomplete and Routes and explains every failure in plain words ("Routes API is not enabled for this key — enable it in Google Cloud → APIs & Services", invalid key, key restricted, billing off, quota). When all three pass while the provider is Simulation, it switches the provider to Google by itself. Installs that already had a key keep Google.

**Accurate location (Settings → Checkout):** the app refines GPS until `locateTargetAccuracyMeters` (15 m) or `locateTimeoutSeconds` (10 s), ignoring fixes older than `maxFixAgeSeconds` and outliers, and averages the best recent fixes. A fix is **high** confidence at ≤ `highConfidenceAccuracyMeters` (15 m) from ≥ `highConfidenceMinSamples` (2) agreeing fixes, **medium** at ≤ `autoConfirmAccuracyMeters` (50 m), otherwise **low**. High and medium confirm the address on their own. Low, mock-location, approximate-only permission and Wi-Fi positions always ask the shopper to check the pin. `geolocationFallback` (Android, indoors: nearby Wi-Fi → Geolocation API, only to centre the map) and `streetViewPreview` (a Street View photo of the pin's street in the confirm-pin sheet) can be switched off. Each order stores a location-quality report (`Order.location_meta`), and each completed delivery records the rider's handover point on the customer's saved place.

**Last map load** (same page) shows, per platform (Android, iPhone, Web shop, Admin), whether the map last rendered and the error if not. Apps report to `POST /v1/telemetry/map` (one report per session, rate-limited).

**Dev map tiles:** while the provider is Simulation, debug/staging builds (mobile: debug or `--dart-define=STAGING=true`; web/admin: `next dev`, or `NEXT_PUBLIC_DEV_MAP_TILES=1`) draw OpenStreetMap tiles under the same pins and routes. Release builds never load OSM tiles (OSM tile usage policy); they show the branded plan view instead.

## Push — sandbox, then live (Settings → Push notifications)

| Provider | Behaviour |
|---|---|
| `sandbox` (default) | Nothing leaves the server. Every notification (campaigns, product pushes, delivery updates, chat) is written to **Marketing → Push outbox** with a phone preview, deep link and data. Campaign audiences ignore the "has a device" rule so they can be tested with seed customers (opt-outs still apply). |
| `fcm_apns` | Live: FCM HTTP v1 for both Flutter apps (Android + iPhone), plus direct APNs for tokens from older iPhone builds. |

Push stays in **Sandbox** until credentials pass **Test connection**: paste the Firebase service account JSON (Firebase → Project settings → Service accounts → Generate new private key) and press Test connection. It checks the key with a `validate_only` send to a topic (and, if an APNs key is set, a request Apple answers with `BadDeviceToken` when the key is good), so no device is needed. When every check passes, it switches to Live by itself. Installs that already had credentials stay Live. Expo was retired: the apps register FCM tokens only, and Expo tokens from old builds are skipped (never sent, never an error).

FCM sends retry 429/5xx up to 3 times (honouring `Retry-After`, else 0.5 s → 1 s). `UNREGISTERED` and invalid-token errors disable the token; an invalid *payload* never does. APNs 410 / `BadDeviceToken` / `DeviceTokenNotForTopic` disable the token.

### Marketing send rules (Settings → Push notifications → Marketing)

Campaigns and product pushes (never order, delivery, chat or call alerts) obey:
- **Quiet hours** (`quietHoursStart`–`quietHoursEnd`, default 21:00–08:00, in `timezone`): a push due inside them
  waits until they end (the campaign shows *Scheduled* with that time).
- **Frequency caps**: people who already got `marketingMaxPerDay` (1) marketing pushes in the last 24 h or
  `marketingMaxPerWeek` (3) in the last 7 days are skipped and counted as *capped* in the report. 0 = no cap.
- **Opt-outs**: customers who switched off offers in the app never match an audience.

### Push to customers (Admin → Products → a product → Push to customers, M8)

A compact composer on a **published** product: title (the product name), message (tagline + price), the cover as
the picture, audience (everyone · has ordered · wholesale · a custom segment · near a store), now or later, **Send
test to me** (your own signed-in devices; the Push outbox in sandbox) and a phone preview in light and dark. It
creates an ordinary push campaign with the product, so it appears in Marketing → Campaigns with sent / delivered /
opened, and the last pushes are listed in the composer. A tap opens the product in the app (`/p/<slug>`) and on the
web.

**Rich push on iPhone** needs the notification service extension once (on a Mac; Android shows the picture
without it):
1. In Xcode, open `apps/mobile/ios/Runner.xcworkspace` → File → New → Target → *Notification Service Extension*,
   name it `ImageNotification`, bundle ID `africa.smartwear.smartwear.ImageNotification`; when asked, don't activate
   the scheme.
2. Replace the generated files with `ios/ImageNotification/NotificationService.swift` and `Info.plist`.
3. In `ios/Podfile` add `target 'ImageNotification' do use_frameworks! pod 'Firebase/Messaging' end`, run
   `pod install`, and set the extension's deployment target to the app's.
The API already sends `mutable-content: 1` and `fcm_options.image` on every push with a picture.

## Stores — register on site, delivery radius (Admin → Stores & offices)

- **Register this location**: open the store on a phone or laptop *inside the shop* (HTTPS is required for GPS) and press
  *Register this location*. The panel watches GPS and turns green at ±25 m or better; *Use this location* stores the
  point, its accuracy, when and who registered it, and pre-fills address/area by reverse geocoding. The gold pin can still
  be dragged; moving it by hand more than 1 m drops the "registered on site" badge.
- **Delivers within** (`serviceableRadiusMeters`, 0.2–100 km) is each store's delivery radius, drawn as a gold ring on the
  stores map. Checkout delivers from the nearest store that has *every* item **and** covers the customer; pickup ignores the
  radius. Outside every radius the quote reports `out_of_range` (with the nearest store); when the covering store lacks some
  items it reports `partial_stock`. Both offer pickup and stop blocking once pickup is chosen.

## Checkout location (Settings → Checkout → Detecting the location)

| Setting | Default | Meaning |
| --- | --- | --- |
| `locateTargetAccuracyMeters` | 30 | The phone keeps refining GPS until a fix is this good… |
| `locateTimeoutSeconds` | 8 | …or this many seconds pass (then the best fix so far is used). |
| `autoConfirmAccuracyMeters` | 50 | A fix this accurate confirms the address on its own (still editable via *Edit*); otherwise the drag-the-pin sheet opens once with an accuracy ring. |
| `savedPlaceNearMeters` | 150 | A saved Home/Work this close to the fix is offered first. |

The decision is made by the server (`GET /maps/reverse?lat=&lng=&accuracy=` returns `confirm: auto|pin` and `nearSaved`).

## Dispatch — assign, Start, arrival (Settings → Dispatch rules)

- **Mode** defaults to *Manual*: new orders wait under **To assign** in Live operations. Drag an order onto a rider or use Assign.
- **Start**: the rider presses Start near the store (`startRequiresNearStore`, `startMaxDistanceFromStoreMeters` = 300 m, with a
  fix less than 2 minutes old). From then on the customer follows the rider live.
- **Arrival**: the server marks the order arrived when the rider stays within `arrivalRadiusMeters` (60 m; up to 30 m of GPS
  accuracy is credited) for `arrivalDwellSeconds` (8 s). The rider can also press "I've arrived".
- **Completing**: delivery PIN (`deliveryPinEnabled`), optional door photo (`proofPhotoRequired`), and for pay on delivery the
  rider confirms the cash (`codRequiresCashConfirm`).
- **Rider app cadence**: `locationIntervalMovingSeconds` (3 s) and `locationIntervalIdleSeconds` (15 s); doubled below 20 % battery.

## Live operations (Admin → Live operations)

The control room (`/dispatch`, permission `dispatch.view`; assigning and admin steps need `dispatch.assign`):

- **Map**: every store, online rider and active route. Each route carries a label `#RJ-… · 6 min` (ETA, or *To assign*);
  labels that would overlap are nudged, then the least urgent are hidden (problems are never hidden). Click a label, a
  client pin or a rider to open the drawer.
- **Queues**: *To assign* / *In progress* / *Problems* with counts, plus *Riders* and *Done today*. Filter by store and zone.
  A rise in Problems (or a new order) plays a short chime; the bell mutes it on this browser.
- **Problems** (Settings → Dispatch rules → Live operations problems): *No rider* (waiting longer than
  `noRiderAlertMinutes`), *Stuck* (no step for `problemStuckMinutes`, 20), *Rider offline* (a rider holding a job silent
  for `problemRiderSilentMinutes`, 3), *ETA blown* (`problemEtaGraceMinutes`, 5, past the promised time). The server
  computes them; the page re-checks every 10 s so silent riders surface without an event.
- **Drawer**: *Order* (items, totals, payment, timeline; assign/reassign, auto-assign, mark arrived / mark complete
  with a reason — and a cash checkbox for unpaid cash on delivery — cancel with reason, print label), *Client* (phone
  call, drop-off, landmark, past orders) and *Rider* (vehicle, plate, rating, speed, battery, last seen, today's jobs,
  phone call, Follow). Admin steps go through `POST /admin/dispatch/jobs/<id>/advance` and land on the order timeline.
- **Follow** keeps the map centred on a rider until you drag it. **Replay** (Done today → a job) plays the rider's
  recorded pings for that job at 8×/30×/120× with a scrubber.
- It is live from the `dispatch` socket room. A (re)connect takes a full snapshot; there is no polling.

## Order chat — customer, rider and Room Of Jeans (M6)

- One thread per order (`ChatThread(kind="order")`). It opens when a rider is assigned, with the customer and the rider
  in it; a reassigned rider loses it and the new rider gets it. Trip steps appear as lines (assigned, started,
  arrived, delivered, cancelled).
- **Staff join explicitly**: Live operations → Chat or the order page → *Join chat* (or just write). Everyone sees
  "Amina from Room Of Jeans joined". Reading never joins. Support agents (`support.chat`) and dispatchers
  (`dispatch.view` to read, `dispatch.assign` to write) can open it (`GET/POST /admin/orders/<id>/chat`).
- Messages: text, photos, location pins (`{location: {lat, lng, label}}`), and quick replies ("I'm outside",
  "Coming down", "Call me", "Gate is blue"). Typing, per-party read ticks (`readBy`) and unread counts are live on
  `thread.<id>`. Everyone but the sender gets a push (unless they have the thread open). The rider's push goes to
  the Rider app only.
- Name labels by role, the same in every app: customer = ink, rider = map blue, Room Of Jeans = gold with the mark.
- **Read-only** `delivery.dispatch.chatReadOnlyAfterHours` (48) after the delivery ends: still readable, no new
  messages (`409 thread_read_only`). The rider sees the customer's phone only while the job is active.
- Support conversations are unchanged.

## In-app calls — LiveKit (Settings → In-app calls, M7)

Calls are **Disabled** by default: every call button (rider's arrival banner and order card, the customer's tracking
card, the web tracking page, the Live Operations drawer) opens the phone's dialer, and the call is still logged on
the order timeline ("Phone call · Rider → Customer").

To switch on in-app voice calls:

1. Create a project on [LiveKit Cloud](https://cloud.livekit.io/) (or run a self-hosted LiveKit server).
2. Settings → Keys → create an API key. Paste the project **WebSocket URL** (`wss://….livekit.cloud`), the **API key**
   and the **API secret** (stored encrypted) into Settings → In-app calls, choose **LiveKit**, save.
3. Press **Test connection**: it creates a room through LiveKit's RoomService API and deletes it again. A refused key
   or secret, or an unreachable URL, is explained in one sentence.

How it works: `POST /v1/calls {orderId, to}` checks that the caller and the callee are both on the **active** order
(the customer, the job's current rider, staff with dispatch or support access), then mints a short-lived LiveKit
token (`tokenTtlMinutes`, default 30) for an opaque room and identity — no names or phone numbers reach LiveKit.
Ringing, accepted, declined, ended and missed travel on the realtime socket; a high-priority push wakes a phone that
isn't connected. An unanswered call becomes **missed** after `ringTimeoutSeconds` (30). If the in-app call can't
connect, the screen offers **Use a phone call instead** in one tap.

Devices:
- **Android** — a ringing call arrives as a *data-only* FCM message, so the app's background handler raises the
  full-screen incoming-call screen (ConnectionService, through `flutter_callkit_incoming`). Both apps declare
  `RECORD_AUDIO`, `USE_FULL_SCREEN_INTENT` and the phone-call foreground service.
- **iPhone** — the ringing push is a time-sensitive alert; CallKit shows the call while the app runs. For a native
  incoming-call screen while the app is killed, add a **VoIP Services certificate** (PushKit) — not required for
  launch. Both apps have `NSMicrophoneUsageDescription` and the `audio` + `voip` background modes.
- **Browser** (admin, web) — the panel asks for the microphone on the first call. Staff hear calls to
  "Room Of Jeans" when they have the admin open (the assigned staff member, or everyone on dispatch).

## Order numbers (Settings → Orders)

`commerce.orderNumberPrefix` (default `RJ`, 1–6 capital letters) prefixes **new** order numbers: `RJ-7K3M-Q9`. Orders placed before a change keep their number. Numbers are unique without the prefix, so admin order search, payments search and the support inbox find an order by its code with either prefix (`SW-7K3M-Q9`, `RJ-7K3M-Q9` or `7K3M-Q9`). Payment references follow the order's own prefix unless **Payments → Reference prefix** is set; references already issued are stored and keep resolving.

The seeded stores are named "Room Of Jeans · Masaki", "· Mlimani City", "· Kariakoo", "· Mbezi Beach". Migration `inventory.0002` renamed existing installs' seeded stores only where they still had the old default "SmartWear …" name.

## Simulating a delivery (dev only)

`pnpm simulate:delivery` (`manage.py simulate_delivery`) places a COD order as the demo customer at a real Dar place inside a store's zone, assigns a rider (`--assign setting|manual|auto`), and drives the whole job over the rider socket (`--transport socket|http`, `--speed`, `--seed`, `--place "Mlimani City"`). It works with fake keys: Simulation maps + Sandbox push. Watch it in Admin → Live operations, the customer app/web tracking page and the Push outbox.

End-to-end check (Playwright, `apps/web/e2e/live-delivery.spec.ts`): with the API under ASGI (`uv run uvicorn smartwear.asgi:application --port 4000`, so `/realtime/` works), admin `next dev` on :3000 and web `next dev` on :3040 (`API_INTERNAL_URL=http://127.0.0.1:4000`), run `DATABASE_URL=… WEB_URL=http://localhost:3040 pnpm --filter @smartwear/web e2e live-delivery`. The test runs `simulate_delivery --e2e-handoff`, opens Admin → Dispatch and the customer's tracking page with the sessions it mints, and asserts both move the rider live from socket fixes: no reload, and no order polling. In `next dev` the web socket goes straight to the API port (dev servers can't proxy WebSocket upgrades); production stays same-origin.

If a run is stopped mid-ride, the test rider keeps that job and the Rider app would resume it first; the next `simulate_delivery` cancels such leftovers (it says "released RJ-…") before it places its order.

**Recording** (M9): `REC=1 WEB_URL=http://localhost:3040 npx playwright test delivery-recording` in `apps/web` records one full simulated delivery in two windows: Admin → Live operations (the route label opens the drawer, the timeline fills in) and the customer's web tracking page, through to "Delivered". It writes `docs/screenshots/recording/delivery-live-operations.webm` and `delivery-web-tracking.webm`, plus PNG stills. The Rider app's own run is a frame sequence: `REC=1 flutter test test/recording_test.dart` in `apps/rider`.

**Load** (§13): `pytest delivery/tests/test_socket_fanout.py` connects 50 rider sockets that each send a burst of fixes at once. Every rider reaches the dispatch room exactly once per burst (throttled), within the time budget, and a customer socket is refused the dispatch room.

## Native build-time values

- Google Maps **native** SDK key (display only; restrict it to the Android package + SHA-1 and the iOS bundle ID, Maps SDK only). All Places/Geocoding/Routes calls go through the API with the DB-stored server key.
  - Build with `flutter build apk|appbundle|ipa --dart-define=MAPS_API_KEY=<key>`. Android reads it from the dart-defines automatically (fallbacks: `MAPS_API_KEY` env var, or `MAPS_API_KEY=` in `android/local.properties`) and writes it into the manifest.
  - iOS also needs `ios/Flutter/Maps.xcconfig` (git-ignored; copy `Maps.xcconfig.example`) with the iOS key — `AppDelegate` calls `GMSServices.provideAPIKey` from `Info.plist`'s `GMSApiKey`.
  - No key → the app uses its branded plan view (same black client / blue rider and store dots and routes); it never opens a native map without a key.
- The shopping app asks for location only while in use (checkout, tracking). Background location lives in the Rider app only (see below).
- Google Sign-In URL scheme (iOS) / SHA-1 (Android); the `webClientId` is fetched from `GET /v1/config/public`.
- Push: `google-services.json` / APNs entitlements; server keys in the DB.

## Rider app (`apps/rider`)

A separate Flutter app ("Room Of Jeans Rider", `tz.co.roomofjeans.rider`) sharing `packages/roj_flutter` with the shopping app. Run it with `cd apps/rider && flutter run --dart-define=API_URL=https://smartwearapi.smartwear.co.tz` (add `MAPS_API_KEY` as above).

- **Settings → Rider app (`riderApp`):** Play Store / App Store links (shown on the customer "Get the Rider app" pages), `minVersion` (older builds see a force-update screen), `latestVersion`, the assignment sound (`chime` / `bell` / `horn`) and the support phone shown on the sign-in gate screens.
- **Who can sign in:** only phone numbers with a `Rider` record. Pending riders see "Waiting for approval", suspended ones the reason, unknown numbers "This number isn't registered as a rider" — all with the support contact. Approve riders in Admin → Riders; the **App** column there shows each rider's installed version (red when below `minVersion`), last seen, push and location permission.

### Firebase — two apps, one project

In the existing Firebase project add a second **Android app** (`tz.co.roomofjeans.rider`, with the debug and upload-key SHA-1s) and a second **iOS app** (bundle `tz.co.roomofjeans.rider`). Save the files exactly like the shopping app's:

| App | Android | iOS |
|---|---|---|
| Shopping | `apps/mobile/android/app/google-services.json` (committed — no secrets) | `apps/mobile/ios/Runner/GoogleService-Info.plist` (git-ignored) |
| Rider | `apps/rider/android/app/google-services.json` (committed — no secrets) | `apps/rider/ios/Runner/GoogleService-Info.plist` (git-ignored) |

Without the file the app builds and runs with push off. Upload the APNs key once per bundle ID. The server needs no change: one FCM service account covers both apps, and each token is stored with its app (`PushToken.app`), so rider alerts never reach the shopping app and shopping pushes never reach the Rider app. Rider app notification channels: **Assignments** (high importance, the assignment sound), **Job updates**, **Chat**.

### Release signing (both apps)

Each app has its own Play upload key. Create one with `keytool -genkeypair -v -keystore upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload` and keep it outside git (`*.jks` and `key.properties` are ignored).

- **Locally:** `apps/<app>/android/key.properties` with `storeFile=/abs/path/upload.jks`, `storePassword=…`, `keyAlias=upload`, `keyPassword=…`; or export `ANDROID_KEYSTORE_PATH`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`.
- **CI** (GitHub → Settings → Secrets → Actions): `CUSTOMER_UPLOAD_KEYSTORE_BASE64` (`base64 -w0 upload.jks`), `CUSTOMER_UPLOAD_KEYSTORE_PASSWORD`, `CUSTOMER_UPLOAD_KEY_ALIAS`, `CUSTOMER_UPLOAD_KEY_PASSWORD`, and the same four with the `RIDER_` prefix; optionally `MAPS_API_KEY`. On every push to `main` the `release-apks` job builds a signed `.aab` per app and attaches it to the run; an app without secrets is skipped with a notice.
- A release build without a key stops with "Release signing is not configured…". For a throwaway local test APK only, `ALLOW_DEBUG_SIGNED_RELEASE=true` lets it sign with the debug key (Play rejects such builds).

### Background location — Play Console declaration

The Rider app streams location while the rider is **Online or on a job**: on Android through a foreground service with the persistent notification "Room Of Jeans Rider — sharing location for order RJ-…" (`FOREGROUND_SERVICE_LOCATION`), on iOS through `UIBackgroundModes` `location` (+ `remote-notification`), with usage strings in English and Swahili (`ios/Runner/{en,sw}.lproj/InfoPlist.strings`). Before asking for background location the app shows a full-screen **prominent disclosure** (what is collected, when, why, who sees it), as Google Play requires. Going Offline with no active job stops all location updates.

Play Console → App content → **Location permissions** declaration:
- *Feature:* "Live delivery tracking. While a rider is online or delivering an order, the app shares the rider's location with the store dispatcher and with the customer whose order they carry, so orders are assigned to the nearest rider and the customer can follow the delivery."
- *Why background:* "Riders keep the app in the background while navigating with Google Maps or calling the customer; updates must continue until the order is delivered."
- Attach a short video of: the disclosure screen → the permission prompt → going Online → the persistent notification.
- `ACCESS_BACKGROUND_LOCATION` is declared only in the Rider app, never in the shopping app.


## Legal (Settings → Legal, M10 §2)

- **Documents:** Privacy Policy, Terms of Service, Rider terms, Delivery & returns, Cookie notice. Each has:
  - Markdown in English and Swahili;
  - a version number and "last updated" date;
  - a **Draft** switch.
- **Seed text:** the drafts in `apps/api/legal/drafts/` are seeded until someone saves their own text. A blank language falls back to the draft. These drafts must be **reviewed by a lawyer in Tanzania before launch** (they cite the Personal Data Protection Act, 2022). While Draft is on, the public page says so at the top. Turn it off once the text is approved.
- **Placeholders**, filled in when the page is shown:
  - `{{brand}}`, `{{company}}`, `{{address}}`;
  - `{{email}}`: the privacy email, or else the support email;
  - `{{phone}}`: the support phone;
  - `{{deleteUrl}}`;
  - `{{pingDays}}`: the location-ping retention, 90 days, matching `prune_location_pings`;
  - `{{chatHours}}`: when order chat becomes read-only.

  If an email or phone is missing, the document shows "—", and the panel warns about it.
- **Fixing a typo:** edit and Save. **Changing what it says:** press **Publish new version**, then Save.
  - For the Terms, the Privacy Policy and the Rider terms, a new version means every signed-in user sees "We've updated our terms" on their next open (shopping app, rider app and web). They choose Agree or Later.
  - Acceptances are stored in `legal_legalacceptance` (user, document, version, app, time).
  - Signing in records acceptance of the current versions, because the sign-in screens say "By continuing you agree…".
- **Public pages** (server-rendered, indexable, printable, `?lang=sw` for Swahili):
  - `/legal`, `/legal/privacy`, `/legal/terms`, `/legal/rider-terms`, `/legal/delivery-returns`, `/legal/cookies`;
  - `/account/delete`: phone → SMS code → the account is deleted exactly as in the app. This is the URL for the Play Console "Data deletion" form.
  - The apps open these pages from Profile → Legal, using **Settings → Business & branding → Public website** as the base URL. Set that to the real domain before launch.
- **Account deletion is refused** (with a message) while the customer has an order in progress, or the rider has a delivery in progress.
- **Riders who ask to be deleted** (Rider app → Profile → Delete account, or `/account/delete`) are taken off dispatch and signed out at once. Their request shows in **Admin → Riders → Deletion requests**.
  - Pay what they're owed. When that last payout completes, their personal data is erased automatically: photo, ID and licence numbers, documents, vehicle, payout details, and location points not linked to a delivery.
  - A nightly task (`delivery.tasks.finish_rider_offboarding`) catches any that were missed. An admin can also erase from the rider's page, or close without the final payout by giving a reason.
  - Completed deliveries and payouts are kept without the name.
- Store forms (Data safety, privacy labels, background location): see `docs/STORE_LISTING.md`.

## Monitoring & alerts (Settings → Monitoring, M10 §4)

Sentry DSNs (API, web, admin, both apps), alert recipients (email + SMS), SMTP and thresholds. Live state and alert
history: Admin → System health. Full setup, the external uptime monitor and the alert runbook: [MONITORING.md](MONITORING.md).

| Value | Where |
|---|---|
| Sentry DSNs, sample rates, environment name | Settings → Monitoring (client DSNs are public: they reach the apps in `/v1/config/public`) |
| SMTP password | Settings → Monitoring (encrypted secret) |
| Release SHA | build time: `GIT_SHA` (API, Next.js servers), `NEXT_PUBLIC_GIT_SHA` (browsers), `--dart-define=GIT_SHA` (apps) |
| Health endpoints | `/readyz` (database + Redis), `/readyz/scheduler` (Celery heartbeat); `/health` and `/ready` are unchanged |


## Launch (Settings → Launch, M10 §6)

| Where | What |
|---|---|
| `APP_ENV` (API environment file) | `development`, `staging` or `production`. It defaults to `production` when `NODE_ENV=production`. In production, demo commands need `--i-know-this-is-production`. |
| Settings → Launch → Service area | Zones that get deliveries (none ticked = every active zone). Elsewhere: pickup, or join the waitlist. |
| Settings → Launch → Order throttle | The most orders in progress at once (0 = no limit). Beyond it, checkout says it's busy. |
| Settings → Launch → Shopping funnel | Daily counts for Admin → Reports → Funnel. |
| Settings → Launch → Demo data | One-time clean-up of seeded riders, the demo customer, their orders and simulated posts. |
| Settings → Feature flags → Maintenance mode | Pauses shopping. Messages in English and Swahili. Tracking, chat, riders and the admin keep working. |

Endpoints: `POST /v1/launch/notify`, `POST /v1/analytics/events`, `GET /v1/admin/launch`, `POST /v1/admin/launch/clean-demo` `{confirm: "CLEAN DEMO DATA"}`, `GET /v1/admin/launch/waitlist[?format=csv]`, `GET /v1/admin/reports/funnel`.

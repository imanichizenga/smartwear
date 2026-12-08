# ROOM OF JEANS — BOLT-STYLE DELIVERY, RIDER APP, LIVE OPERATIONS, CHAT, CALLS, PRODUCT PUSH (build prompt)

> Paste this into the coding agent working in `imanichizenga/smartwear`. Written against `main` at `af56642` (Dec 8, 2026). Scope: API (`apps/api`), Flutter (`apps/mobile`, which becomes **two apps**), admin (`apps/admin`) and customer web (`apps/web`, for tracking parity).
>
> Read this whole document first. Then read the existing code it names before changing anything. **Extend what exists. Do not rewrite it.** Before calling any external API (Google Maps Platform, FCM/APNs, the calls provider), check its current official docs.

---

## 0. MISSION AND RULES

Build a delivery experience that works like Bolt/Uber, in our own brand:

1. **Prove everything works before real keys exist.** Use a **simulation mode** and **contract tests** with fake configuration for Google Maps and push notifications. When the owner pastes the real keys, it must work the first time.
2. **Customer flow (map mode):** location is detected and auto-confirmed (still editable), the **nearest registered store** is chosen and named, the customer pays (or chooses pay on delivery), then tracks the rider **live, with no polling**.
3. **Store registration on site:** from the web admin, standing in the shop, press "Register this location". The browser's GPS saves the store's coordinates.
4. **A separate rider app** ("Room Of Jeans Rider"):
   - assigned orders and a map with a collapsible order card;
   - a **Start** button, then live navigation;
   - when the rider is close to the customer: **"Order arrived — call {client phone}"** (native call);
   - Home, History and Successful deliveries tabs.
5. **Admin live operations map:** every rider and route, live. Each route carries an **order label**. Clicking it opens a drawer with order, client and rider details plus a **3-party chat** (client + rider + admin).
6. **Calls:** **in-app voice calls** between client, rider and admin, with **native phone call** as the fallback.
7. **Product push:** an admin marks a product to push → customers get a rich push notification that opens the product.

**Rules:**
- **UI/UX and transitions come first.**
  - Use only the existing design system: tokens `context.sw` / `context.type` / `SwSpace` / `SwRadius` / `SwMotion`; the kit in `lib/ui/kit.dart` and `lib/ui/pressable.dart`; the map wrapper `lib/ui/sw_map.dart`; the brand map styles from `maps.google.mapStyleLight/Dark`. On web and admin, use their existing equivalents.
  - **Only our gold `ALoader`** for loading, plus skeletons for content placeholders.
  - English and Swahili. Light and dark. Reduce Motion fallbacks.
- **Everything configurable is database-driven** (Admin → Settings), with secrets encrypted and a Test connection button for each integration, exactly like the existing integrations.
- **Server-enforced state machines** (`apps/api/delivery/state.py`). Extend them; never bypass them.
- **Privacy:** the rider sees the customer's phone and exact pin **only while the job is active**. The customer sees the rider's live location **only from Start until completion**.
- **Screenshots:** before and after screenshots (360/390 phones, light/dark, text scale 1.0/1.3; admin at 1440) of every changed or new screen, plus a short screen recording of the full simulated delivery.

---

## 1. WHAT EXISTS (verified; build on it)

**Delivery engine** — `apps/api/delivery/`
- Models (`models.py`):
  - `Rider` (status, presence, photo, zone, `home_store`, rating, last location and heading);
  - `Vehicle`, `RiderDocument`;
  - `DeliveryJob`: one per order, with store, rider, statuses `SEARCHING → OFFERED → ACCEPTED → AT_STORE → PICKED_UP → EN_ROUTE → ARRIVED → COMPLETED`, plus `NO_RIDER` and `CANCELLED`; timestamps per step, `route_polyline`, `route_leg`, `eta_seconds`, `nearby_notified_at`, PIN attempts, pickup and proof photos, `manual_assigned_by`;
  - `DeliveryOffer`, `RiderLocationPing`, `DeliveryZone`.
- State machines: `state.py` (`ORDER_TRANSITIONS`, `DELIVERY_TRANSITIONS`, `DELIVERY_TO_ORDER`).
- Dispatch (`services/dispatch.py`):
  - modes `auto | manual | hybrid` (`settings_schema.DeliveryDispatch.mode`);
  - `go_online` / `go_offline`;
  - `update_location` stores the location in Redis GEO, writes sampled pings, refreshes the ETA and broadcasts `rider.location` to `order.<id>` and `dispatch`;
  - `create_job`, `run_round`, `accept`, `decline`, `advance` (PIN, photo, lat/lng), `manual_assign`, `rider_release`, `cancel_job`, `watchdog`, `job_out`.
- `python manage.py simulate_rider` exists.
- `inventory.models.Store` has `location = PointField(geography)`, `serviceable_radius_m`, `fulfils_delivery`. `inventory/services.py:112 nearest_store_with_stock()` is already used by checkout.

**Realtime**
- Django Channels: `notifications/routing.py` (`/realtime/`), `consumers.py`, `realtime.broadcast(group, event)`.
- Rooms: `user.<id>`, `rider.<id>`, `order.<id>`, `dispatch`, `thread.<id>`, `support`.
- Mobile client `lib/core/realtime.dart`: reconnect with backoff, ref-counted subscribe, 25 s ping.
- **Gap:** `features/orders/tracking_screen.dart:69` still polls `_load()` every 10 s **in addition to** the socket.

**Maps**
- `core/integrations/google_maps.py`: autocomplete (Places New), place details, reverse geocode, geocode text, `route()` (Routes API), Plus Codes, `offline_place()` fallback, Redis cache.
- Settings: `MapsGoogle` (`serverApiKey`, `browserApiKey`, `mapId`, region, language, `routesTravelMode`, styles). Tester: `testers.test_maps`.
- The native SDK keys are build-time (see `docs/CONFIGURATION.md`).

**Customer app**
- `features/checkout/checkout_screen.dart` (1,206 lines), `place_picker.dart`, `payment_wait_screen.dart`.
- `features/orders/tracking_screen.dart` (776 lines).
- `Checkout.locationMode` is automatic (map) or manual (form); the manual mode stays as it is.

**Rider mode today:** inside the customer app at `/rider` (`features/rider/rider_screens.dart`, 1,123 lines; `rider_state.dart`), gated by role.

**Admin:** `components/dispatch/control-room.tsx` (live map), `components/stores/stores-workspace.tsx`, `components/riders/*` (registration wizard, detail), `components/orders/order-detail.tsx`.

**Chat:** `notifications.models.ChatThread` with `kind ∈ {support, order}` (`order` = customer ↔ rider), unread counters per party, `thread.<id>` realtime room, mobile `features/chat/chat_screen.dart`, admin `components/sell/support.tsx`.

**Push:**
- `notifications/push.py`: Expo/FCM/APNs, `send_to_user`, `send_to_admin`.
- `marketing.Campaign` (channel, audience, `product_ids`, schedule, stats) + `marketing/tasks.send_campaign`.
- **Gap:** there is no "push this product" action in the product editor (`components/products/product-editor.tsx`).

**Calls:** none exist today.

---

## 2. FIRST: TEST WITHOUT REAL KEYS (simulation + contract tests)

### 2.1 Maps provider switch (database-driven)
Add `maps.provider: "google" | "simulation"` (default `simulation` until a server key is saved and Test connection passes, then `google`) to `MapsGoogle`. Show it in Settings with a clear banner: "Simulation — fake places and straight-ish routes; switch to Google after testing your key".

Create `core/integrations/maps_simulation.py` with the **same function signatures and return shapes** as `google_maps.py`:
- **Autocomplete / place details:** a bundled gazetteer of ~200 real Dar es Salaam places and landmarks (name, area, lat/lng), stored in `core/fixtures/dar_places.json`. Fuzzy prefix match, biased by distance.
- **Reverse geocode:** the nearest gazetteer place plus a Plus Code (reuse `offline_place`).
- **Routes:** a believable road-like polyline:
  - a straight line split into 25–40 m steps with gentle deterministic curvature;
  - encoded polyline output;
  - distance = 1.3 × haversine;
  - duration from `routesTravelMode` speed presets (motorbike ≈ 28 km/h in city).
- A dispatcher `maps.get()` returns the active provider. **Every** caller (checkout, dispatch ETA, place picker endpoints, admin) goes through it.

### 2.2 Contract tests against Google's real response shapes
- Record or author **fixture responses that match Google's documented schemas** for: Geocoding (OK, ZERO_RESULTS, REQUEST_DENIED with an "API key not valid" message, OVER_QUERY_LIMIT), Places API (New) autocomplete and details (success, 403 PERMISSION_DENIED "API not enabled"), Routes `computeRoutes` (success with `encodedPolyline`, 400, 429).
- Use `respx` / `httpx.MockTransport` so `google_maps.py` parsing, caching, error mapping and `test_maps` are proven **without a key**.
- Each failure must produce a **human message in Admin** ("Routes API is not enabled for this key — enable it in Google Cloud → APIs & Services"), never a stack trace.
- Test the full path, `simulation → google` switch included: with a **fake key** (`AIzaFAKE…`) and mocked Google responses, checkout quote → nearest store → job → ETA refresh → tracking payload all work.

### 2.3 Map in the apps without a native key
- Release builds always use the Google Maps SDK.
- **Debug and staging builds** with `maps.provider == simulation` render `SwMap` through a fallback map: `flutter_map` with OpenStreetMap tiles (debug only, following the OSM tile usage policy), styled to resemble our minimal silver style.
- Markers, polylines and camera are behind the same `SwMap` API, so screens don't change. Web uses the same idea with a Leaflet fallback in non-production builds.
- The app reports `map.ready` / `map.failed` (with the native error) through `/v1/telemetry/map`. Admin → Settings → Maps shows "Last map load on Android/iOS/Web: ok/failed (reason)". After the real native key is added, the owner can see at a glance that devices render maps.

### 2.4 Push without real credentials
- Add `push.provider: "fcm" | "apns" | "expo" | "sandbox"`. In `sandbox`, nothing leaves the server. Every message is written to a new `PushOutbox` table (recipient, platform, title, body, image, data, deep link, created).
- **Admin → Marketing → Push outbox** lists these with a phone-style preview of each notification, so campaigns, product pushes and delivery notifications can be checked visually.
- Add contract tests with mocked FCM HTTP v1 responses: success, `UNREGISTERED` (token deleted), `INVALID_ARGUMENT`, quota/5xx retry with backoff. Mocked APNs too.

### 2.5 End-to-end simulation
Extend `simulate_rider` into **`simulate_delivery`**:
- creates a customer order at a gazetteer place;
- picks the nearest store;
- (manual mode) assigns a test rider;
- the rider presses Start and moves along the simulated route at realistic speed, sending location over the **socket**;
- triggers the arrival rule; completes.

Use it for the screen recording and for a Playwright test that watches the admin map and the web tracking page update in real time.

---

## 3. CUSTOMER FLOW (map mode; prepaid or pay on delivery)

Applies when `checkout.locationMode` is automatic (map). Manual mode is unchanged.

1. **Permission:**
   - A friendly pre-permission card (illustration, one line: "We use your location to find your nearest store and bring your order to you") → system prompt.
   - Denied → search or set the pin on the map, with no dead end.
   - "Settings" link if permanently denied.
2. **Detect:** a fast coarse fix, then refine to high accuracy (stop at ≤ 30 m or after 8 s). Reverse-geocode through the maps provider.
3. **Auto-confirm, editable:**
   - With accuracy ≤ 50 m, the address is **confirmed automatically**. The checkout shows an address card (map thumbnail with the **client dot**, area, landmark line, "Edit").
   - With worse accuracy, open the existing drag-the-map "confirm pin" sheet with an accuracy ring.
   - Editing = search (Places / simulation) or drag the pin. An optional one-line landmark note.
   - Saved places (Home/Work) are offered first if near.
4. **Nearest store:**
   - `nearest_store_with_stock()` picks the closest **active, delivering** store that has every line in stock and whose `serviceable_radius_m` covers the customer. If none has full stock, choose the nearest with stock for most lines and say so (existing behaviour).
   - Show **"Delivering from Room Of Jeans · {store name}"** with the distance and ETA on the checkout and in tracking.
   - Out of range of every store → a clear message and pickup or manual options.
5. **Pay:** mobile money / card, or **pay on delivery** (existing setting). Then go to tracking. Both paths create the `DeliveryJob` the same way.

### 3.1 Live tracking (customer app + web `/orders/<id>`)
Use the bottom-sheet-over-map pattern. Sheet states:
- **Preparing at {store}**: store dot and client dot, prep progress.
- **Rider assigned**: rider card (photo, name, vehicle, plate, rating) + **Chat** + **Call** (in-app, with native as an option).
- **On the way**: the rider dot glides along the route; live ETA and distance; the route polyline from the rider to the client (to the store first if not picked up).
- **Arrived**: "Your rider is here", haptic, push; the **delivery PIN** if enabled.
- **Delivered**: celebration, then rate the rider and the products.

**Realtime, no polling:**
- Subscribe to `order.<id>`. **Remove the 10 s `Timer.periodic` poll.** Fetch a fresh snapshot only on (re)connect, on app resume, and when the socket has been down for more than 5 s (the "updating…" chip shows meanwhile).
- Events to handle: `rider.location` (lat, lng, heading, speed, eta, routeLeg), `job.assigned`, `job.started`, `job.status`, `job.route` (new polyline on re-route), `job.arrived`, `job.completed`, `job.cancelled`, `chat.message`, `call.*`.
- **Smooth motion:**
  - interpolate between fixes over the gap between updates (linear on the route polyline, not straight across buildings);
  - rotate the bearing with easing;
  - dead-reckon for ≤ 3 s if a fix is late;
  - never jump backwards (snap to the route progress).
- **Camera:** fits client and rider with padding that respects the sheet height. After the user pans, it stops following, and a "Re-centre" button appears.

---

## 4. MAP MARKERS AND MAP LOOK (one shared spec for customer app, rider app, web and admin)

- **Client:** **black dot** (`ink`, 14 dp) with a 3 dp white ring and a soft pulsing halo (2.4 s, `ink` at 15%). This matches the original brand rule.
- **Rider:** **blue dot** (`#1E6BFF`, 16 dp) with a white ring and a **heading cone** (a translucent wedge pointing along the bearing), like modern ride-hailing apps. Vehicle glyph on zoom ≥ 16.
- **Store:** **champagne-gold dot** (`accent`, 16 dp) with a white ring and a tiny storefront glyph. A label chip with the store name appears at zoom ≥ 14.
  - The original spec made stores blue. Gold is used now so a store is never confused with a moving rider; record this in `docs/DECISIONS.md`.
- **Route:** `ink` polyline 5 dp with a 2 dp white casing. The travelled part fades to 30%. Use a dashed line for the leg to the store.
- **Map style:** the existing brand silver and dark styles. POI clutter reduced. Buildings visible at high zoom.
- All markers are drawn by our own painter/SVG (crisp at any DPR), and also used in the admin map.

---

## 5. STORE REGISTRATION ON SITE (web admin)

In `stores-workspace.tsx`, add **"Register this location"** to the create/edit store form:
- It uses `navigator.geolocation.watchPosition` (high accuracy). An accuracy ring is shown on a live mini-map, and the button turns green when accuracy ≤ 25 m. The admin can also drag the pin to fine-tune.
- Fields: **store name** (shown to customers), code, address (pre-filled by reverse geocode, editable), area, phone, hours, serviceable radius, delivers / allows pickup.
- Save stores `location`, plus `registered_accuracy_m` and `registered_at` / `registered_by` (new fields).
- Works on a phone browser in the shop (HTTPS required; show a clear message on HTTP).
- The store list shows a map of every store with its gold dot and radius circle.

---

## 6. DISPATCH: ADMIN ASSIGNS, RIDER STARTS

- Keep the `auto | manual | hybrid` setting. Make **`manual` the default** (the owner's workflow): new jobs wait in **"To assign"**.
- **Admin assigns** from the order detail or the live map:
  - drag the order onto a rider, or use the "Assign" picker, which lists riders by distance to the store with presence, active jobs and rating;
  - the rider gets a push + realtime `job.assigned`.
- **Add an explicit "Start" step:**
  - new delivery status `STARTED` between `ACCEPTED` and `AT_STORE` (or reuse `EN_ROUTE` semantics if cleaner; update `state.py`, `packages/shared` state mirror, `DELIVERY_TO_ORDER` and tests);
  - **customer live location sharing begins at Start**;
  - the rider must have location permission and be within `startMaxDistanceFromStoreMeters` of the store **or** have picked up (configurable).
- **Arrival rule (settings):**
  - The rider is "arrived" when within **`arrivalRadiusMeters`** (default 60 m, accuracy-adjusted: `distance − min(accuracy, 30) ≤ radius`) for **`arrivalDwellSeconds`** (default 8 s).
  - The server decides from the socket location stream, transitions to `ARRIVED`, and emits `job.arrived` to the rider, the customer and dispatch. The rider can also press "I've arrived" manually.
  - Leaving the radius by more than 150 m returns to `EN_ROUTE` (existing transition).
- Completion: delivery PIN (if `deliveryPinEnabled`) and/or proof photo (setting) → `COMPLETED` → order `DELIVERED`. Pay-on-delivery orders require "Cash collected ✓" before completing.

---

## 7. THE RIDER APP — "Room Of Jeans Rider" (separate app, same codebase)

### 7.1 Packaging
- Use **Flutter flavors** in `apps/mobile`: `customer` (existing) and `rider`. Separate entry points `lib/main_customer.dart` and `lib/main_rider.dart`, separate routers, shared `core/`, `ui/`, `design/`, `brand/`, `l10n/`.
- **Rider app identity:**
  - Android `applicationId` `africa.smartwear.rider`, iOS bundle id `africa.smartwear.rider`;
  - name "ROJ Rider" (short) / "Room Of Jeans Rider";
  - icon = brand sticker with a small gold scooter badge;
  - its own splash (the same intro animation and gold loader).
- Firebase: register both apps in the same Firebase project. Update `google-services.json` / `GoogleService-Info.plist` handling and `docs/CONFIGURATION.md`.
- **Remove Rider Mode from the customer app.** Move `features/rider/*` into the rider flavor. Deep links from old pushes to `/rider` in the customer app show "Use the Room Of Jeans Rider app" with store links.
- Separate build commands: `flutter build apk --flavor rider -t lib/main_rider.dart` (and iOS schemes). CI builds both.

### 7.2 Sign in
- Phone OTP (existing Beem flow). Only **approved** riders can sign in (others see "Your account is waiting for approval" with support contact). Session handling is the same as the customer app.

### 7.3 Tabs (labelled bottom bar, same style as the customer app)
**Home · History · Delivered · Profile**

**Home**
- Header: rider photo + name, an **Online/Offline** switch (big, satisfying toggle with haptic), today's earnings and deliveries.
- **"Assigned to you"** list: cards with order number, store name, customer area, item thumbnails (up to 3), total price, payment type badge ("Paid" / "Collect TZS 120,000"), distance and status chip.
- New assignments slide in with a sound and vibration (a configurable sound in Settings).
- Empty state: an elegant illustration + "No deliveries yet — stay online to receive orders".

**Order screen** (opening a card)
- Requests location permission if needed (pre-permission card first; Android: foreground service notification "Sharing location for order #…"; iOS: "While Using" + background mode).
- **Full-screen map:** store (gold), customer (black) and rider (blue with cone), and the route.
- **Collapsible order card** (bottom sheet with three snap points: peek 96 dp / half / full):
  - *Peek:* order number, customer area, ETA, big primary button;
  - *Half:* product images carousel, items with sizes/colours/qty, total price and payment type, delivery note/landmark;
  - *Full:* customer name, masked phone, store details, timeline.
  - Drag or tap the handle to minimise so the map is fully visible. The sheet remembers its last snap.
- **Primary button by state:**
  - **Start** (slide-to-start to avoid accidents);
  - **Arrived at store**;
  - **Picked up** (optional photo);
  - **Navigate** (opens Google Maps / Apple Maps turn-by-turn with the customer pin as a secondary action);
  - **I've arrived**;
  - **Complete** (PIN entry / proof photo / cash collected).
- **When the arrival rule fires:**
  - a prominent banner slides down: **"Order arrived — call {customer phone}"**, with two buttons: **Call** (in-app call by default) and **Phone call** (opens the native dialer with `tel:`);
  - plus a Chat button;
  - haptic + sound.
- Re-route: when the rider deviates more than 50 m from the route for 10 s, request a new route (provider) and broadcast `job.route`.

**History:** all past jobs, grouped by day, with filters (completed / cancelled). Each opens a read-only job page with a route replay (a scrubber animating the recorded pings).

**Delivered:** successful deliveries with earnings per job, totals by day/week/month, ratings received. This links to existing payouts.

**Profile:** documents (expiry warnings), vehicle, payout method, language, theme, support chat, sign out.

### 7.4 Location streaming (rider app)
- While Online and during an active job: send fixes **over the websocket** (`{type: "rider.location", lat, lng, heading, speed, accuracy, battery, at}`).
  - Every 2–3 s while moving; every 15 s when stationary; distance filter 8 m.
  - HTTP batch fallback when the socket is down, replaying the buffered fixes in order.
- The server:
  - throttles, validates (accuracy cap, impossible-speed filter) and updates Redis GEO + pings;
  - broadcasts to `order.<id>` and `dispatch`;
  - recomputes the ETA through the maps provider no more than every 20 s per job, or immediately on re-route.
- Battery-aware: fewer updates below 20% battery. Pause when offline and no active job.

---

## 8. ADMIN LIVE OPERATIONS (web admin)

Upgrade `components/dispatch/control-room.tsx` into **Live Operations**:
- A full-screen map with all stores (gold), online riders (blue with cone; ring colour shows idle/assigned/en route), active customers (black), and **every active route**.
- **A label chip on each route**, at the polyline midpoint, carrying the **order number + ETA** (for example "#RJ-1042 · 6 min"). Labels avoid overlaps (simple collision nudging) and scale with zoom.
- **Clicking a label, a rider or a customer** opens a **right drawer** with tabs:
  - **Order:** items with images, totals, payment, the timeline with timestamps, actions (assign/reassign, cancel, mark arrived/complete with reason, print).
  - **Client:** name, phone (click to call: in-app or native), address and landmark, past orders count.
  - **Rider:** photo, vehicle, plate, rating, presence, current speed and battery, today's jobs, call buttons.
  - **Chat:** the 3-party thread (§9), embedded.
- **Left panel:** queues **To assign**, **In progress**, **Problems** (no rider, stuck > N min, rider offline mid-job, ETA blown), with counts and sound alerts.
- **Follow mode** (camera locks to a rider), **replay** for finished jobs, filters by store and zone.
- Everything updates live from the `dispatch` room. A socket reconnect triggers a full snapshot. No polling.
- Desktop-first, but usable on a tablet.

---

## 9. CHAT — ONE THREAD PER ORDER, THREE PARTIES

- Extend `ChatThread(kind="order")` so **staff can join** (`assigned_to` and a "joined" system message):
  - the customer and the rider are always in it from assignment until 48 h after completion (then read-only);
  - the admin joins from Live Operations or the order page.
- Messages: text, images (through the media pipeline), quick replies ("I'm outside", "Coming down", "Call me", "Gate is blue"), location share (pin card), system events (assigned, started, arrived, delivered).
- Realtime on `thread.<id>`: typing indicator, delivered/read ticks per party, unread badges. Push for offline recipients.
- **UI:** the same chat design on mobile, web and admin. Each party has a coloured name label: Customer = ink, Rider = blue, Room Of Jeans = gold with the logo.
- Existing support chats keep working unchanged.

---

## 10. CALLS — IN-APP VOICE + NATIVE FALLBACK

- **Provider abstraction, database-driven:** `calls.provider: "livekit" | "agora" | "disabled"` (default `disabled` until configured), with `apiUrl`, `apiKey`, `apiSecret` (secrets), a TURN/region hint, and a Test connection that creates and deletes a room.
  - Recommended: **LiveKit** (WebRTC, Flutter and JS SDKs; cloud or self-hosted).
  - The server mints short-lived room tokens per order call (`POST /v1/calls`), only between participants of an active order (customer ↔ rider ↔ staff).
- **Signalling:** `call.ringing`, `call.accepted`, `call.declined`, `call.ended`, `call.missed` events over the realtime socket. A high-priority push wakes devices that aren't connected.
- **Incoming call UI:**
  - native-feeling full-screen incoming call (Android `ConnectionService` / full-screen intent; iOS CallKit + PushKit VoIP push), for example with `flutter_callkit_incoming`;
  - our own in-app call screen: avatar, name, role badge, timer, mute, speaker, end; subtle gold pulse rings while ringing.
- **Web/admin:** a browser call panel in the drawer (microphone permission prompt, the same controls).
- **Native fallback:** every call button offers **"Phone call"** (`tel:`). If the in-app call fails or isn't configured, it falls back with one tap. In `disabled` mode, call buttons go straight to native.
- **Masked numbers:** rider/customer phone numbers are shown only during an active job. Call logs (who, when, duration, in-app/native) appear in the order timeline.

---

## 11. PUSH A PRODUCT TO CUSTOMERS

- Product editor (`product-editor.tsx`) header gets **"Push to customers"** (ActionButton). It opens a compact composer:
  - title (default the product name), body (default the tagline + price);
  - image (the product cover, auto);
  - audience (all, segment, wholesale, department, has-ordered, region by nearest store), schedule (now / later);
  - **"Send test to me"**;
  - a phone-style preview (light/dark).
- It creates a `Campaign` with `product_ids=[id]` and reuses `send_campaign`. The deep link opens the product page in the app (and on web). Rich notification with the image (FCM `image`, iOS notification service extension for attachments).
- Respect quiet hours, frequency caps (settings) and opt-outs. Report sent / delivered / opened on the product page and in Campaigns.
- In `sandbox` push mode, everything appears in the Push outbox (§2.4).

---

## 12. SETTINGS (new and extended, all in Admin → Settings)
- `maps.google.provider`.
- `delivery.dispatch`:
  - `mode` (default manual), `arrivalRadiusMeters` (60), `arrivalDwellSeconds` (8);
  - `startRequiresNearStore` (true), `startMaxDistanceFromStoreMeters` (300);
  - `proofPhotoRequired` (false), `deliveryPinEnabled` (existing), `codRequiresCashConfirm` (true);
  - `assignmentSound`, `locationIntervalMovingSeconds` (3), `locationIntervalIdleSeconds` (15);
  - `chatReadOnlyAfterHours` (48).
- `calls.*` (§10). `push.provider` + quiet hours + frequency cap.
- `riderApp`: store links (Play/App Store), minimum version.

---

## 13. QUALITY

- **Tests — pytest:**
  - provider switch + contract fixtures (all success/failure shapes);
  - nearest store (in range, out of range, partial stock);
  - auto-confirm thresholds;
  - Start rules;
  - arrival rule with jittery GPS (no false arrivals, accuracy-adjusted);
  - socket location ingestion (throttle, impossible speed);
  - 3-party chat permissions;
  - call token permissions;
  - product push → campaign → outbox;
  - FCM error handling.
- **Tests — Flutter:**
  - rider app flows (sign-in gate, list, order screen snap points, Start, arrival banner → `tel:` launch, complete with PIN/cash);
  - customer tracking with mocked socket events (smooth interpolation, no polling timer);
  - marker painters;
  - flavor builds compile.
- **Tests — Playwright:**
  - store "Register this location" with mocked geolocation;
  - Live Operations: labels render, clicking opens the drawer, chat sends;
  - web tracking updates live during `simulate_delivery`.
- **Performance:**
  - socket fan-out tested with 50 simulated riders;
  - admin map stays smooth (marker clustering when zoomed out, label culling);
  - mobile map 60 fps with interpolation.
- **Security:**
  - every location, chat and call endpoint checks the participant against the active job;
  - rate limits on location ingestion;
  - phone numbers masked in logs.
- **Docs:** update `docs/CONFIGURATION.md` (maps provider, push sandbox, calls, rider app builds, Firebase for two apps) and `docs/DECISIONS.md` (gold store dot, flavors, LiveKit choice, manual dispatch default, Start status).

## 14. MILESTONES (each ends with run → tests → screenshots → compare → fix)
1. Maps simulation provider + contract tests + push sandbox/outbox + `simulate_delivery`.
2. Store on-site registration + nearest-store naming in checkout + auto-confirmed, editable location.
3. Dispatch changes: manual default, `STARTED` status, arrival rule, socket location ingestion. Remove tracking polling; smooth interpolation; shared markers.
4. Rider app flavor: sign-in gate, Home/History/Delivered/Profile, order screen with collapsible card, Start, navigation, arrival banner with Call / Phone call, completion.
5. Admin Live Operations: route labels, drawer with Order/Client/Rider/Chat, queues, follow, replay.
6. 3-party chat on mobile (both apps), web and admin.
7. Calls (provider, signalling, CallKit/ConnectionService, web panel, native fallback).
8. Product push composer + rich push + stats.
9. Polish pass (motion, empty/error states, l10n, dark mode, text scale), all tests green, screenshots + recording, docs.

## 15. DEFINITION OF DONE
- With **fake keys and simulation mode**, the full flow works end to end:
  - location auto-confirmed → nearest store named → pay or pay on delivery → admin assigns → rider presses **Start** → the customer and admin watch the rider move **live (no polling)** → "Order arrived — call +255…" with native and in-app call → complete.
- Contract tests prove the Google Maps and FCM integrations handle real response shapes and errors. Switching to the real keys needs no code change.
- The **separate Room Of Jeans Rider app** builds and runs with Home, History and Delivered, a collapsible order card over an excellent map, and the arrival banner.
- **Live Operations** shows all routes with order labels. Clicking opens order, client and rider details plus the 3-party chat and call buttons.
- Admins can **push a product** to customers, preview it, test it, and see the results.
- The UI is consistent with the existing brand, the motion is smooth, only our loader is used, and everything works in both languages and both themes.

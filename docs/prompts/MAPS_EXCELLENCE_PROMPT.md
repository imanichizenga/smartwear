# ROOM OF JEANS — MAPS EXCELLENCE: LOCATION, SEARCH, ROUTES, NAVIGATION (build prompt)

> Paste this into the coding agent working in `imanichizenga/smartwear`. Written against `main` at `f1e6eeb` (Dec 11, 2026).
>
> **Owner's direction:** maps are a core feature, and **quality comes before Google billing**. Use every Google Maps Platform product that makes location, search, routing, navigation or the map experience better, done to best practice.
>
> **Before using any API, read its current official documentation and regional coverage** (developers.google.com/maps). Products, field names, regional availability (Tanzania) and deprecations change often. When a feature isn't available in Tanzania, keep the code path and fall back gracefully. Every new call also needs a **simulation-provider equivalent** and **contract-test fixtures** (the M1 pattern).

---

## 0. RULES
- Extend `core/integrations/google_maps.py`, `maps_simulation.py` and `maps.py` (provider dispatcher), the Flutter `SwMap` (`packages/roj_flutter/lib/ui/sw_map.dart`), and the web/admin map components. **Don't fork them.**
- The server stays the proxy for every web-service call (keys never ship to clients, except the restricted SDK keys).
- **Same design system,** our marker designs, **only our gold loader**, English and Swahili, light and dark, Reduce Motion.
- **Measure quality** (§8). Every improvement must be visible in the Maps quality dashboard.
- **"Use everything" means everything useful.** Do **not** add products that don't improve this app (Solar, Pollen, Air Quality, Elevation, Time Zone, Aerial View, Photorealistic 3D Tiles). List them as deliberately excluded in `docs/DECISIONS.md`. Unused integrations add failure points, not quality.

---

## 1. WHAT EXISTS (verified)
- **Server (`google_maps.py`):**
  - Places API (New) Autocomplete (field mask: placeId, text, structuredFormat, distanceMeters, types);
  - Place Details (id, displayName, formattedAddress, shortFormattedAddress, location, plusCode, addressComponents);
  - Geocoding (reverse + text);
  - Routes `computeRoutes` (duration, distance, polyline only; `TRAFFIC_AWARE` for DRIVE/TWO_WHEELER);
  - Plus Codes, Redis cache, plain-language error mapping, the simulation provider, contract tests.
- **Store choice:** `inventory/services.py` `nearest_store_with_stock` / `store_choice` use **straight-line geodesic distance**, not travel time.
- **Apps:**
  - `google_maps_flutter` + `geolocator` (shopping app, rider app, `roj_flutter`), `flutter_map` OSM for dev;
  - GPS refine to 30 m / 8 s, auto-confirm ≤ 50 m, confirm-pin sheet;
  - the rider app hands off to the external Google Maps app for navigation (`apps/rider/lib/features/order.dart`).
- **Web/admin:** live maps (Google, plus Leaflet/OSM dev), zones and store registration.

---

## 2. ACCURATE USER LOCATION (customer and rider)
- **Permissions done right:**
  - Android 12+: detect *approximate* permission and explain → ask for *precise*;
  - iOS 14+: if reduced accuracy, call `requestTemporaryFullAccuracy` with a purpose key (`NSLocationTemporaryUsageDescriptionDictionary`, English/Swahili);
  - Location services off → a one-tap "Turn on" (Android resolution dialog / iOS settings deep link).
- **Best-fix algorithm** (shared Dart `LocationRefiner` in `roj_flutter`, unit-tested):
  - stream fused-provider fixes (Android Fused Location Provider via geolocator `forceLocationManager: false`, high accuracy; iOS `kCLLocationAccuracyBest`);
  - reject stale fixes (> 10 s), mock locations (flag, don't silently trust) and outliers (speed jumps);
  - take the accuracy-weighted mean of the best fixes in a sliding window;
  - stop when accuracy ≤ 15 m, or after 10 s, taking the best seen.
  - Expose a confidence level (high/medium/low) that drives the auto-confirm vs. confirm-pin decision (thresholds in settings).
- **Indoors / weak GPS fallback (Android):** the **Geolocation API** (Wi-Fi access points + cell towers, collected on-device where the OS allows, sent through our server). Show it as "approximate". It never auto-confirms on its own; it only centres the confirm-pin map.
- **Confirm-pin experience:**
  - drag the map under a fixed pin, with the accuracy circle;
  - a **satellite/hybrid toggle**, so customers can recognise their roof or gate;
  - a **Street View** thumbnail of the pin when available ("Is this your place?");
  - snap suggestions: "Use the entrance on Mwai Kibaki Rd?" when a navigation/entrance point exists (§3);
  - an optional one-line landmark note, **pre-filled from Address Descriptors** (landmarks and areas: "Near Shoppers Plaza") when Google returns them.
- **Learn from deliveries:** store the rider's **actual drop-off point** (completion location) against the customer's saved place. Offer it next time ("Last delivery was handed over here"). This is the most accurate data we will ever have in informal-address areas.

## 3. STRONG PLACE SEARCH
- **Places API (New) Autocomplete:**
  - session tokens, one per search session, closed by Place Details;
  - `locationBias` circle around the user's best fix (radius from settings), `includedRegionCodes: ["tz"]`, language en/sw;
  - `includeQueryPredictions: true`, with query predictions resolved by **Text Search (New)**;
  - a 150 ms debounce;
  - cancel in-flight requests and drop stale responses;
  - prefetch Place Details on hover/highlight (web) or long-press (app).
- **Text Search (New)** for free-text and landmark phrases ("opposite Total station Mikocheni"), biased to the user. **Nearby Search (New)** to suggest landmarks around a dropped pin ("You're near…").
- **Place Details (New):** request the fields we actually use:
  - `displayName, formattedAddress, shortFormattedAddress, location, viewport, plusCode, addressComponents, types, primaryType, addressDescriptor`;
  - plus `photos` for landmark chips;
  - and entrances / navigation points where the API provides them.
- **Merged results list,** ranked:
  1. saved places;
  2. learned drop-off points;
  3. recent searches;
  4. Google predictions;
  5. query predictions.

  Plus Codes and pasted coordinates/Google Maps links are parsed directly.
- **Address Validation API:** check whether Tanzania is supported. If it is, validate typed addresses. If not, document that and skip it.
- **Attribution and compliance:** show the "Google" attribution where Places results appear outside a Google map. Keep Places content only as the Google Maps Platform Terms allow:
  - place IDs may be stored;
  - coordinates cached ≤ 30 days;
  - no long-term copies of Places content.

  **Audit the existing Redis caches** against this.

## 4. ROUTES: ACCURATE ETAs, BEST STORE, BEST RIDER, BATCHING
- **`computeRoutes` done fully:**
  - `TWO_WHEELER` where supported in Tanzania (check), otherwise `DRIVE`, from the `routesTravelMode` setting;
  - `routingPreference: TRAFFIC_AWARE_OPTIMAL` for customer-facing ETAs;
  - `departureTime` now, `computeAlternativeRoutes` for the rider, `polylineQuality: HIGH_QUALITY`;
  - `extraComputations: TRAFFIC_ON_POLYLINE` to get **speed reading intervals**;
  - `legs.steps` with navigation instructions (as a fallback when the Navigation SDK isn't available).
  - Field masks stay explicit and minimal for each use.
- **Traffic-coloured routes:** draw the route with speed intervals (normal = ink, slow = amber, jam = deep red, from the palette tokens) on the rider app, customer tracking and Live Operations.
- **Store choice by travel time:** replace straight-line ranking in `store_choice` with **`computeRouteMatrix`**:
  - candidates are the stores in range with stock;
  - the destination is the customer;
  - pick the shortest traffic-aware duration, tie-break on stock coverage;
  - cache per (store, customer cell) for a short time;
  - keep the straight-line fallback when Routes fails.
- **Rider suggestions in Live Operations:** rank riders by **matrix travel time to the store**, not straight-line distance.
- **Route Optimization API (batching):** when a rider holds several orders, or an admin wants to batch, **"Optimise route"** produces the best stop order, respecting each order's promised time window and the store pickups.
  - The rider app shows the ordered stops.
  - Re-optimise on new assignment.
  - Admin sees the plan on Live Operations.
- **ETA quality:**
  - recompute on re-route and at most every 20 s per job (as now);
  - blend in the Navigation SDK's remaining time when available (§5);
  - **record predicted vs. actual arrival** for the dashboard (§8).
- **Roads API:**
  - **Snap to Roads** on recorded rider pings, for clean History/Live Operations replays and accurate trip distance (used for rider earnings and the distance strip);
  - **Nearest Roads** to move a drop-off pin that lands inside a building block to the closest road access point (suggest it; never move it silently).

## 5. IN-APP TURN-BY-TURN NAVIGATION (rider app)
- Integrate the **Google Navigation SDK for Flutter** (`google_navigation_flutter`) in `apps/rider`:
  - turn-by-turn guidance with voice (English, and Swahili if supported; otherwise English voice + Swahili UI), lane guidance, speed limits where available, traffic-aware rerouting;
  - **arrival detection** feeds our server arrival rule as an extra signal;
  - night mode follows our theme;
  - the Navigation SDK's terms dialog is shown as required.
- **Flow:**
  - "Start" → the guidance view to the store;
  - after "Picked up" → guidance to the customer, with our order card as a collapsible overlay on top of the navigation view;
  - the "Order arrived — call…" banner still comes from our server rule.
- **Keep the external Google Maps/Apple Maps hand-off** as a secondary "Open in Maps" action, and as the fallback when the SDK can't start (unsupported device, terms declined, project not enabled).
- Battery and data: guidance runs in the existing foreground service. Test on low-end Tecno/Infinix devices (see §5 of the launch-readiness prompt).
- **Fleet Engine / Last Mile Fleet Solution:** do **not** adopt now (it needs a Mobility services agreement and would replace our working dispatch and tracking stack). Record the reasoning in `DECISIONS.md` as a future option.

## 6. MAP EXPERIENCE
- **Map IDs + cloud-based map styling** (light and dark) for Android, iOS and web, replacing the JSON styles. Keep the brand look: minimal silver, reduced POI clutter, readable roads and landmarks. Map IDs are set in Settings → Google Maps (exposed via public config). Vector maps with smooth tilt/rotate for the rider's guidance-adjacent views.
- **Advanced Markers** (JS API) on web and admin, with our marker designs as HTML/SVG (client black, rider blue with heading cone, store gold). Collision behaviour set so store labels hide before riders do.
- **Layer toggles:** traffic (rider app, Live Operations) and satellite/hybrid (confirm pin, store registration).
- **Live Operations:**
  - marker clustering when zoomed out;
  - a **demand heatmap**;
  - zone drawing.

  The Maps JS **HeatmapLayer** and **Drawing Library** were announced as deprecated: use deck.gl's HeatmapLayer and Terra Draw (or the currently recommended replacements).
- **Static Maps API:** order confirmation emails/SMS links, admin order lists and the push images for delivery updates get a branded static map (style via Map ID, our marker icons).
- **Street View Static API:** a drop-off preview in the rider's order card ("What the place looks like"), when imagery exists.
- **Maps URLs** for sharing a location or opening external navigation.
- **Camera polish:** padding-aware fit (exists), smooth fly-to, follow mode, re-centre, and bearing follow during the rider's navigation.

## 7. ENGINEERING BEST PRACTICE
- **Keys:**
  - the server key is restricted to the server's egress IPs and to the APIs used;
  - the Android key is restricted to **both** package names + SHA-1 (shopping and rider, debug and release);
  - the iOS key to both bundle IDs;
  - the browser key to the web/admin domains + the Maps JavaScript API only.
  - Document every key and restriction in `docs/CONFIGURATION.md`, and test each one in Settings → Google Maps (the testers per API).
- **Reliability:**
  - per-API timeouts, retries with jitter on 429/5xx, and a circuit breaker that degrades to the simulation/offline provider (customers can still pin and order) with an admin alert;
  - request coalescing for identical concurrent calls.
- **Quotas:** quality first, but set per-API request quotas high enough for peaks, and alerts when usage spikes unexpectedly (a bug or abuse), via the monitoring section of the launch-readiness prompt.
- **Field masks:** explicit for every call; never `*`.
- **Simulation and contract fixtures:** for every new endpoint (Text Search, Nearby, Geolocation, Route Matrix, Route Optimization, Roads, Static/Street View metadata). Navigation SDK flows are tested with a fake navigator in widget tests.

## 8. MEASURE MAP QUALITY (Admin → Reports → Maps quality)
- **Location:**
  - % of checkouts auto-confirmed;
  - median fix accuracy;
  - % of pins edited, and the median distance moved;
  - % using approximate permission;
  - the distance between the confirmed pin and the actual drop-off point.
- **Search:** % of sessions ending in a selection, zero-result queries, time to select, and the result position chosen.
- **Routes and ETA:**
  - median and P90 ETA error (predicted vs. actual) for store pickup and customer arrival;
  - re-route rate;
  - % of trips navigated in-app vs. externally.
- **Reliability:** per-API error rate, latency P50/P95, and circuit-breaker trips.
- Each metric shows a 7- and 30-day trend. Use it to tune the thresholds in settings.

## 9. TESTS AND DONE
- **Tests — unit:** `LocationRefiner` (outliers, stale, mock, convergence), merged search ranking, traffic polyline colouring, matrix store choice, Route Optimization ordering with time windows, snap-to-roads distance.
- **Tests — contract:** every API with success + typical errors.
- **Tests — widget:** confirm pin with satellite + Street View, navigation flow with a fake navigator, fallback to the external app.
- **Tests — Playwright:** Advanced Markers and the heatmap in Live Operations, search on web checkout.
- **Field test in Dar es Salaam (owner + staff riders):** 20 real deliveries. Compare dashboard metrics before and after, and document the results in `docs/MAPS_FIELD_TEST.md`.
- **Done when:**
  - locations are precise and confirmed with confidence;
  - search finds landmarks and informal places;
  - stores and riders are chosen by real travel time;
  - riders navigate in-app with voice;
  - multi-drop routes are optimised;
  - routes show live traffic;
  - every map looks on-brand;
  - the dashboard proves it with numbers.

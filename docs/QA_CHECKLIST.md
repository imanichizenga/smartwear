# QA checklist — before each release (M10 §5)

Run this on real phones, on a staging API, before every store release and before launch. Tick each line; write the
phone model and Android/iOS version next to anything that fails.

## Phones to cover

| Family | Why | Minimum |
|---|---|---|
| Tecno / Infinix / itel (HiOS, XOS) | Most riders in Dar. Aggressive background killing. | 1 phone, Android 11 or later |
| Samsung (One UI) | Common with shoppers. "Sleeping apps". | 1 phone |
| Xiaomi / Redmi (MIUI, HyperOS) | Autostart is off by default. | 1 phone |
| Oppo / realme (ColorOS) | Auto-launch is off by default. | Nice to have |
| iPhone | Shoppers. Background location for riders on iOS. | 1 iPhone, iOS 17 or later |
| Small, low-RAM Android (2–3 GB) | Map and list performance, cold start. | 1 phone |

## Release builds (both apps)

- [ ] `flutter build appbundle --release --obfuscate --split-debug-info=build/symbols --dart-define=API_URL=…` for Play. For direct installs, `flutter build apk --release --split-per-abi` (one APK per CPU, ~40% smaller).
- [ ] The **first** release build after any plugin change installs and opens. R8 (`isMinifyEnabled`) is on, and a missing keep rule only shows up in a release build. If something crashes in release but not in debug, read `adb logcat` for `ClassNotFoundException` and add the class to `android/app/proguard-rules.pro`.
- [ ] Upload `build/app/outputs/mapping/release/mapping.txt` and `build/symbols` to Sentry for readable stack traces.
- [ ] The version code is higher than the store's current one. `minAppVersionAndroid` / `minAppVersionIos` in Settings → Feature flags are raised only after the build is live.

## Rider app — reliability in the field

- [ ] **Battery guide** (Profile › Keep deliveries running) shows the phone maker's name and its steps. "Allow in background" opens the system dialog, and after *Allow* the status turns green. "Open settings" lands on the maker's auto-start / battery page, or on the app's settings page if that page doesn't exist.
- [ ] The Home card "Your phone may pause the app" shows while online until the exemption is granted, then disappears.
- [ ] **Location watchdog:** start a delivery, then turn Location off in quick settings. Within about 65 s the red full-width "We can't see your location" warning shows on every screen, the rider gets a push, and Admin › Live operations shows *Location lost* on the job. Turn Location back on: the warning goes within a few seconds, and so does the Live operations chip.
- [ ] Screen off for 10 minutes during a delivery (phone in pocket, riding). The trail in Live operations has no gap longer than about 30 s.
- [ ] Kill the app from Recents during a delivery. The foreground notification "Sharing your location for RJ-…" stays (or the app restarts it), and the customer still sees the rider move.
- [ ] No signal for 2 minutes (aeroplane mode), then back. The queued fixes replay in order, with no jump across the map.
- [ ] A new order rings with the screen locked, and over Do Not Disturb if the rider allowed it.
- [ ] In-app navigation: voice on and off, re-route after a wrong turn, arrival at the store and at the customer, and the fallback to Google Maps when the Navigation SDK is unavailable.
- [ ] Call the customer and support from a job (LiveKit). The call rings on the other side and audio works both ways over mobile data.
- [ ] Proof photo, delivery PIN and cash confirmation on a slow 3G connection.

### Why the rider app asks to ignore battery optimisation

The rider app declares `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` and shows the system "Let app always run in the background?" dialog from the battery guide. Google Play allows this for apps whose **core function** breaks when the system defers them. For this app:

- the core function is **live delivery tracking**: the customer and dispatch follow the rider on a map, and the server applies arrival rules from those fixes;
- new delivery offers must **ring within seconds** while the phone is locked;
- the app already runs a `location` foreground service while the rider is online or on a delivery, but on Tecno, Infinix, itel, Xiaomi and Oppo phones the maker's battery manager still kills it unless the app is exempt.

The dialog is only offered from the guide, never on launch, and the app does no background work while the rider is offline. Use this text in the Play Console "Sensitive permissions" declaration.

## Shopping app and web

- [ ] Checkout in automatic location mode: GPS fix, the auto-confirm and pin sheets, delivery to a saved place, and pickup.
- [ ] **Soft launch:** with a service area set (Settings › Launch), an address outside it offers pickup and "Tell me when you deliver here", and the waitlist row appears in Settings › Launch.
- [ ] **Order throttle:** with *Most orders in progress* at 1 and one order open, checkout says it's busy.
- [ ] **Maintenance:** turn it on with an English and a Swahili message. The app and the web show the calm page in each language, "Track my orders" still opens tracking, and the rider app keeps working. Turn it off and press "Try again": the shop is back.
- [ ] Mobile money (Snippe) on a real number, cash on delivery, a refund, and a cancelled payment.
- [ ] Push: order confirmed, rider assigned, on the way, arrived (with the PIN) and delivered, each with the map image. Check light and dark.
- [ ] Swahili throughout, Dynamic Type at 130%, and Reduce Motion on.
- [ ] Offline banner, then back online. A cold start with no network shows saved content.

## Admin

- [ ] Live operations: problems (no rider, rider offline, location lost, stuck, ETA blown), the replay of a finished delivery, and heatmap and clusters.
- [ ] Reports: sales, funnel (counts, no people) and maps quality, plus CSV export.
- [ ] Settings › Launch shows the right environment (`APP_ENV`). On a staging database becoming production, run "Clean demo data" once.

## Server

- [ ] `uv run pytest -n 4`, `ruff check .`, admin lint (`--max-warnings 0`), web lint, and `flutter analyze` for both apps all pass.
- [ ] `/healthz` and `/readyz` return 200 behind nginx. Websockets (`/realtime/`) connect through the proxy.
- [ ] The latest backup restored into a scratch database (see docs/DEPLOYMENT.md, *Restore drill*).

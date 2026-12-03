# Configuration

Everything is edited in **Admin → Settings** and stored encrypted in the database (see the brief, §4). Environment variables are only `DATABASE_URL`, `REDIS_URL`, `MASTER_ENCRYPTION_KEY`, plus native build-time values below.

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

To regenerate the bundled files after changing the sources in `packages/brand/assets/roomofjeans/source/`, run `pnpm --filter @smartwear/brand gen:roomofjeans`, then `cd apps/mobile && npx tsx tool/gen_from_packages.ts`. The first command fails if a file goes over its size budget.

To skip the intro (for example, for screenshots), add `?nosplash=1` to any website or admin URL.

## Native build-time values

- Google Maps **native** SDK key (display only; restrict it to the Android package + SHA-1 and the iOS bundle ID, Maps SDK only). All Places/Geocoding/Routes calls go through the API with the DB-stored server key.
  - Build with `flutter build apk|appbundle|ipa --dart-define=MAPS_API_KEY=<key>`. Android reads it from the dart-defines automatically (fallbacks: `MAPS_API_KEY` env var, or `MAPS_API_KEY=` in `android/local.properties`) and writes it into the manifest.
  - iOS also needs `ios/Flutter/Maps.xcconfig` (git-ignored; copy `Maps.xcconfig.example`) with the iOS key — `AppDelegate` calls `GMSServices.provideAPIKey` from `Info.plist`'s `GMSApiKey`.
  - No key → the app uses its branded plan view (same black client / blue rider and store dots and routes); it never opens a native map without a key.
- Location permissions are declared for checkout/tracking (when in use) and Rider Mode (background: Android foreground service with a persistent notification; iOS `UIBackgroundModes=location`). While-in-use permission is enough: Android keeps rider updates alive through the foreground service, iOS through the blue background-location indicator.
- Google Sign-In URL scheme (iOS) / SHA-1 (Android); the `webClientId` is fetched from `GET /v1/config/public`.
- Push: `google-services.json` / APNs entitlements; server keys in the DB.

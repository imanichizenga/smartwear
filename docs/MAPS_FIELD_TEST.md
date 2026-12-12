# Maps field test — Dar es Salaam (Maps §9)

**Status: to run.** It needs the owner, staff riders, real phones and production keys. Nothing in this file is filled in until the deliveries have happened.

## Goal

Twenty real deliveries prove the maps work end to end on Tanzanian phones and roads. The numbers come from Admin → Reports → **Maps quality**, not from impressions.

## Before (baseline)

1. Production keys are in place (Admin → Settings → Google Maps → *Test connection*: every line green, including the optional APIs).
2. Map IDs are set for web, Android, iOS and Static (Maps §6). `riderApp.inAppNavigation` is on.
3. Write down the **30-day** values from Maps quality in the "Before" column below. If the shop is new, use the first 3 days of pilot traffic.

## The 20 deliveries

| # | Area | Shopper phone | How the pin was set (GPS / search / map) | Auto-confirmed? | Rider phone | In-app nav both legs? | Arrived by server rule? | Notes |
|---|---|---|---|---|---|---|---|---|
| 1 | | | | | | | | |
| … | | | | | | | | |
| 20 | | | | | | | | |

Mix on purpose:
- **Areas:** Kariakoo (dense, poor GPS), Sinza / Mwenge (informal addresses), Masaki / Oyster Bay (gated compounds), Mbezi / Goba (sparse roads), Kigamboni (ferry or bridge).
- **Phones:** at least 5 low-end Android phones (Tecno, Infinix, itel; 2–3 GB RAM), 1 iPhone, 1 Samsung A-series.
- **Search:** at least 6 deliveries where the shopper types a landmark ("opposite Total Sinza", "kwa Mama Ntilie"), not a street address.
- **Batching:** at least 2 riders carrying two orders at once.
- **Bad conditions:** one delivery in heavy rain or at night, one with battery saver on, one with the rider app swiped away mid-trip.

## After — compare

| Metric (Maps quality) | Before | After (7 days incl. test) | Target |
|---|---|---|---|
| Checkouts auto-confirmed | | | ≥ 60 % |
| Median fix accuracy | | | ≤ 20 m |
| Pins edited | | | ≤ 25 % |
| Confirmed pin → actual hand-over (median) | | | ≤ 40 m |
| Searches ending in a selection | | | ≥ 80 % |
| Median time to select | | | ≤ 20 s |
| ETA error to the customer — median / P90 | | | ≤ 3 / ≤ 8 min |
| Trips with a re-route | | | — (watch) |
| Legs navigated in the app | | | ≥ 80 % |
| Google API error rate | | | ≤ 1 % |
| Circuit-breaker trips | | | 0 |

## Findings and tuning

Record what changed and why, for example: "auto-confirm threshold 50 → 40 m because Kariakoo fixes at 45 m were wrong by 120 m". The thresholds live in Admin → Settings → Checkout (`autoConfirmAccuracyMeters`, `highConfidence*`) and → Delivery dispatch (`arrivalRadiusMeters`, `arrivalDwellSeconds`).

- …

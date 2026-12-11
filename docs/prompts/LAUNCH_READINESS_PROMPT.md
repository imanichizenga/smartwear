# ROOM OF JEANS — MILESTONE 10: LAUNCH READINESS (production, monitoring, legal, real devices)

> Paste this into the coding agent working in `imanichizenga/smartwear`. Written against `main` at `d15bd2c` (Dec 11, 2026). All product milestones (delivery M1–M9, rider app, live operations, chat, calls, product push) are done. This milestone makes the system safe to run for real customers.
>
> Rules as before: extend, don't rewrite. Everything configurable lives in the database. Same design system and gold loader for any new screen. English and Swahili. Tests and screenshots for anything user-facing. Commit and push per section.

---

## 1. GAPS FOUND (verified at `d15bd2c`)
1. **No public legal pages.**
   - `apps/web/src/app/(pages)/privacy` is the signed-in *privacy settings* page (`robots: noindex`). It is not a public Privacy Policy.
   - There are no Terms of Service, no rider terms, and no public account-deletion page.
   - Google Play and the App Store require a public privacy-policy URL. Google Play also requires a web page where users can ask for their account and data to be deleted.
2. **No production deployment setup.**
   - Only `apps/api/Dockerfile` exists.
   - `docker-compose.yml` is the dev stack (postgres, redis, api, worker, beat, admin; no web).
   - There are no production images for web/admin/worker, no reverse proxy or TLS config, no staging environment, no backups, and no deploy docs.
3. **Production security settings are incomplete** (`apps/api/smartwear/settings.py`):
   - `ALLOWED_HOSTS = ["*"]`;
   - no `SECURE_SSL_REDIRECT`, HSTS, `CSRF_COOKIE_SECURE` or referrer/content-type headers;
   - no Content-Security-Policy on web/admin.
4. **No monitoring.** There is no crash reporting for the two Flutter apps, no error tracking for the API, web or admin, no uptime checks, and no alerts for Celery beat/worker health, queue backlog or failing integrations.
5. **Leftover test debt:**
   - admin lint has 2 known pre-existing errors;
   - one API timing smoke test flakes under parallel load;
   - the 8 `sim-*-b-osm-track` screenshots can't run in CI.
6. **Real-device risk not covered:** popular phones in Tanzania (Tecno, Infinix, itel, Xiaomi, Samsung A-series) aggressively kill background apps and location services. The rider app's foreground location service must survive this, or live tracking stops mid-delivery.
7. **No launch switches.** Production needs a way to:
   - keep demo data out;
   - run a soft launch (invite-only riders, a single store, limited delivery zone);
   - put the site in maintenance safely.

---

## 2. LEGAL AND STORE COMPLIANCE
- New settings group `legal`. All content is editable in Admin → Settings → Legal, with rich text, English and Swahili, a version number and "last updated":
  - `privacyPolicy`, `termsOfService`, `riderTerms`, `deliveryAndReturnsPolicy`, `cookieNotice`.
- **Public web pages**, server-rendered, indexable, with clean print styles, using the existing editorial typography:
  - `/legal/privacy`, `/legal/terms`, `/legal/rider-terms`, `/legal/delivery-returns`;
  - a public **`/account/delete`** page: request deletion by phone number + OTP, which reuses the existing delete-account flow and states what is deleted and what is kept, and for how long. This is the URL for the Play Console Data deletion form.
- Seed **draft templates** that cover what the apps actually do:
  - phone and OTP;
  - location (customer at checkout and during tracking; rider in the background while online);
  - payments via Snippe;
  - push notifications;
  - in-app calls (LiveKit audio, not recorded);
  - chat retention;
  - analytics;
  - data retention for location pings (match `prune_location_pings`);
  - Instagram, WhatsApp and Facebook content;
  - children (not directed at under-13s).

  Clearly mark them **"Draft — have this reviewed by a lawyer in Tanzania before launch"**, and mention the Personal Data Protection Act, 2022.
- **Consent and links:**
  - shopping app and web sign-up: "By continuing you agree to the Terms and Privacy Policy" with links;
  - rider app sign-in: rider terms; the background-location disclosure links to the policy;
  - Profile → Legal rows in both apps; footer links on the web.
- Store a `legal_acceptance` record (user, document, version, app, time). When a new version is published, show a calm "We've updated our terms" sheet on next open.
- `docs/STORE_LISTING.md`: the data-safety / privacy-label answers for both apps (Play Data safety form, App Store privacy nutrition labels), derived from the real data flows; the background-location declaration text and video script for the rider app; screenshot sizes needed.

## 3. PRODUCTION DEPLOYMENT (AWS, since media is already on S3)
- **Images:** production Dockerfiles for `api` (ASGI with websockets: uvicorn/daphne workers), `worker`, `beat`, `web` (Next standalone output) and `admin` (Next standalone):
  - multi-stage, non-root, small;
  - healthchecks;
  - `HEALTHCHECK` endpoints `/healthz` (liveness) and `/readyz` (DB, Redis, migrations applied).
- **Infrastructure as code (`infra/`).** Recommend and implement one simple, cheap and reliable option. Document the alternative in `docs/DEPLOYMENT.md`.
  - **Option A (recommended to start):** one EC2 instance (or Lightsail) in `af-south-1` (Cape Town; closest AWS region to Tanzania), running Docker Compose (`docker-compose.prod.yml`) with **Caddy** for automatic TLS and websocket proxying, plus **Amazon RDS for PostgreSQL** (PostGIS supported) and **ElastiCache Redis** or Redis on the instance.
  - **Option B (scale later):** ECS Fargate + ALB (websocket-capable) + RDS + ElastiCache.
- Domains: `roomofjeans…` / existing `smartwear.co.tz`. Read the hostnames from env:
  - `api.` for the API and websocket;
  - the main domain for the web shop;
  - `admin.` for the admin, with an optional IP allowlist setting.
- **Environments:** `staging` and `production` with separate databases, buckets/prefixes, Firebase projects or apps, and LiveKit projects.
  - Staging defaults to maps simulation and push sandbox. Production refuses to start in simulation without an explicit override flag.
- **CI/CD:**
  - GitHub Actions builds and pushes images to ECR on tags;
  - deploys to staging automatically and to production on manual approval;
  - runs migrations as a one-off step before switching (with zero-downtime rules documented: additive migrations first);
  - rollback = redeploy the previous tag.
- **Backups:**
  - RDS automated backups (7–14 days) + point-in-time recovery;
  - a weekly logical dump to a separate S3 bucket with lifecycle rules;
  - S3 versioning on the media bucket;
  - **a documented and tested restore drill** (a script that restores the latest backup into staging).
- **Production security:**
  - `ALLOWED_HOSTS` from env (no `*`);
  - `SECURE_SSL_REDIRECT`, HSTS (start at 1 day, then 1 year + preload once stable);
  - `CSRF_COOKIE_SECURE`, `SESSION_COOKIE_SECURE`, `SECURE_CONTENT_TYPE_NOSNIFF`, a referrer policy;
  - CSP for web and admin (allow our CDN, Google Maps, LiveKit, Firebase);
  - admin rate limits on login;
  - secrets only from env / AWS Secrets Manager, with `MASTER_ENCRYPTION_KEY` rotation documented.
- `docs/DEPLOYMENT.md`: first deploy step by step, env var reference, DNS, TLS, scaling notes, the restore drill, and incident basics.

## 4. MONITORING AND ALERTS
- **Error tracking:** Sentry (or an equivalent), configured from the database (`monitoring.*`: DSNs per app/env, sample rates, enabled). Cover:
  - the API (Django + Celery);
  - web and admin (Next.js);
  - both Flutter apps (Sentry Flutter or Firebase Crashlytics; pick one and document why);
  - release tagging with the git SHA.
  - Scrub PII: phone numbers, tokens, exact locations.
- **Uptime:** external checks on the web home, `api /readyz`, the websocket handshake and admin login. Alerts by email + SMS via Beem to the owner.
- **Operational alerts** from the API, shown on the admin dashboard with an alert history and also sent by email/SMS:
  - Celery beat stopped (heartbeat older than 2 min);
  - worker queue backlog over a threshold;
  - failing integrations (S3, Beem, Maps, FCM, Snippe, LiveKit), using the existing testers on a schedule;
  - FCM token failure spike;
  - riders online but no location for more than 2 min during a job;
  - payment reconciliation failures;
  - disk/DB size.
- An **Admin → System health** page: versions of api/web/admin and the apps in use, integration status, queue depths, socket connections, last backup time.

## 5. RIDER APP ON REAL ANDROID DEVICES
- A **battery-optimisation guide inside the rider app:**
  - detect the manufacturer;
  - when the rider goes online for the first time, show a friendly, illustrated step-by-step screen to exclude the app from battery optimisation and allow auto-start. Use `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` where Play policy allows it for this use case (document the justification), and deep-link to the right settings screen for Tecno/Infinix/itel (HiOS/XOS), Xiaomi (MIUI/HyperOS), Samsung and Oppo/realme, with a generic fallback.
- A **location watchdog:**
  - if no fix has been sent for more than 60 s during an active job, the app shows a full-width warning;
  - the server marks the job "rider location lost" (already a Live Operations problem type) and pushes the rider.
- Test on low-end devices (2–3 GB RAM, Android 10–14). Document a manual QA checklist in `docs/QA_CHECKLIST.md`: a full delivery with the screen off for 10 minutes, app swiped away, network switching 3G↔4G, battery saver on, and a phone call during a delivery.
- Startup and memory budgets for both apps on a low-end device; release builds with `--split-per-abi` (or AAB), and R8/minify with keep rules for the plugins.

## 6. LAUNCH SWITCHES
- **Demo data guard:** `seed`, `seed_more`, `simulate_*` and `demo_ops` refuse to run when `ENV=production` unless `--i-know-this-is-production`. Add a one-time **"Clean demo data"** admin action for a staging database that becomes production.
- **Soft launch settings** (`launch.*`):
  - `inviteOnlyRiders` (riders join only via admin invite; already true in practice, now enforced and documented);
  - `serviceAreaZoneIds` (checkout only inside these zones, with a friendly "We're not in your area yet — get notified" capture);
  - `maxActiveOrders` (a throttle with a "busy" message);
  - `maintenance` (it exists; verify the shopping app, rider app and web all show the calm screen, and that the rider app keeps finishing active jobs during maintenance).
- **Product analytics (privacy-respecting, database-driven on/off):** basic funnel events (view product → add to bag → checkout → paid; categories menu opened; search no-results; tracking opened). Store them server-side and show a simple **Admin → Reports → Funnel**, so decisions are made with data.

## 7. CLEAN UP THE REMAINING TEST DEBT
- Fix the 2 pre-existing admin lint errors and make lint blocking in CI.
- Make the flaky API timing smoke test deterministic (use a fake clock, or move it to the load-test job).
- OSM screenshots: mark them as a separate manual job (`workflow_dispatch`) instead of silently not running.
- CI must be fully green and blocking for api, web, admin, shared, roj_flutter, mobile and rider.

## 8. DEFINITION OF DONE
- Public legal pages and an account-deletion page exist (English/Swahili, editable in Admin, versioned acceptance). `docs/STORE_LISTING.md` is ready for both store submissions.
- `docs/DEPLOYMENT.md` + `infra/` + prod Dockerfiles let the owner deploy staging and production on AWS. TLS and websockets work, and backups are restorable (the drill was run once on staging).
- Production security settings are on. Errors, crashes, uptime and operational problems alert the owner. Admin shows System health.
- The rider app keeps tracking through screen-off and battery savers on common Tanzanian phones, following the QA checklist.
- Launch switches exist (demo guard, service area, order throttle, maintenance) and funnel analytics are visible.
- CI is fully green and blocking.

## 9. SUGGESTED ROLLOUT AFTER THIS MILESTONE (owner)
1. **Staging pilot (1 week):** staff as customers, 2–3 staff riders, one store, real Maps/FCM/Beem/Snippe keys, real phones.
2. **Friends and family (2 weeks):** invite-only, one zone around the first store, cash on delivery + mobile money, daily review of Live Operations and funnel data.
3. **Public soft launch:** widen zones store by store. Instagram/WhatsApp content live. First product pushes.

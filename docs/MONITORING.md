# Monitoring, error tracking and alerts (M10 §4)

Everything is configured in **Admin → Settings → Monitoring & alerts** and watched in **Admin → System health**
(permission `system.view`: Super Admin and Manager). Nothing is read from environment variables except the release
SHA, which is baked in at build time.

## 1. Error tracking (Sentry)

One Sentry organisation, five projects:

| Project | Platform | Where the DSN goes | Starts |
|---|---|---|---|
| API | Django | Settings → Monitoring → API DSN | each API, Celery worker and beat process at start (`monitoring/sentry.py`) |
| Web | Browser JavaScript | App and website DSNs → Web shop | on page load, from `/v1/config/public` (`apps/web/src/lib/error-tracking.ts`) plus server errors via `src/instrumentation.ts` |
| Admin | Browser JavaScript | → Admin | same as Web (`apps/admin/src/lib/error-tracking.ts`, `src/instrumentation.ts`) |
| Shopping app | Flutter | → Shopping app | before `runApp`, from the config cached by the previous launch (`roj_flutter/lib/core/error_tracking.dart`) |
| Rider app | Flutter | → Rider app | same |

- **Turning it on:** set the DSNs and switch **Monitoring on**. The websites pick it up at once, the apps on their
  next start, the API after its next restart (every deploy restarts it).
- **Release:** every event names the exact build: `smartwear-<app>@<git sha>`.
  - API and Next.js servers: `GIT_SHA` environment variable (Docker build arg, §3).
  - Browsers: `NEXT_PUBLIC_GIT_SHA` at `next build`.
  - Flutter: `--dart-define=GIT_SHA=$(git rev-parse --short HEAD)`.
- **Privacy (same rules in Python, TypeScript and Dart, each unit-tested):**
  - no request bodies, cookies, screenshots or view hierarchy;
  - the user is sent as an id only;
  - values whose key names a phone, token, secret, PIN/OTP, location, address, note, plate, licence or message
    body are replaced with `[scrubbed]`;
  - phone numbers, JWTs/bearer tokens, `lat, lng` pairs and emails inside any text become `[phone]`,
    `[scrubbed]`, `[location]` and `[email]`.
- **Sample rates:** errors 1.0 (all). Performance traces are off (0) by default; the API honours
  `tracesSampleRate`, while browser and app tracing stays off to keep the bundle and battery cost down.
- **Source maps / debug symbols:** uploaded by the release pipeline (§3) with `sentry-cli` once an auth token
  exists. That token is a CI secret, never stored in Settings.

## 2. Checks and alerts

| Check | Runs | Alert | Default threshold |
|---|---|---|---|
| Scheduled jobs (Celery beat heartbeat) | API watchdog thread, every 60 s | critical | heartbeat older than 120 s |
| Queue backlog (`scheduled`, `media`, `notifications`, `dispatch`, `sms`, `celery`) | beat, every minute | warning | > 200 waiting |
| Push failures (FCM, excluding uninstalled apps) | every minute | warning | ≥ 20 % of pushes in 15 min, at least 20 failures |
| Rider on a delivery without location | every minute | warning | 2 min silent |
| Payment reconciliation failures (Snippe payments + payouts) | every minute | critical | 5 per hour |
| Database size / server disk | every minute | warning / critical | 20 GB / 85 % |
| Backups | every minute | critical | last backup older than 30 h (once the backup job reports, §3) |
| Integrations (Beem balance, Snippe, S3 bucket, Google geocode, Firebase validate-only) | every 15 min | critical for Beem/Snippe/S3, otherwise warning | any failure |
| Uptime: web home, API `/readyz`, WebSocket handshake, admin sign-in | every minute | critical | any failure |

- One open alert per problem. The owner is told when it **opens**, reminded every **6 h** while it stays open
  (until someone presses **I'm on it**), and told again when it **resolves**.
- **Email** goes over SMTP (any provider; Amazon SES in production). **SMS** goes through Beem, for the severities
  chosen (critical by default).
- **Check now** (System health) runs everything immediately.
- **Test connection** (Settings → Monitoring) sends a test email and SMS.

Why the scheduler check lives in the API: if beat or every worker dies, no Celery task can raise the alarm. A
Redis lock makes only one API process evaluate it per minute.

## 3. External uptime monitor (required)

The checks above run *inside* our servers, so they can't report a full outage. Add an external monitor (UptimeRobot,
Better Stack, or AWS Route 53 health checks, which fit the AWS setup in §3) with these targets:

| URL | Expect | Interval |
|---|---|---|
| `https://<web>/` | 200 | 1 min |
| `https://<api>/readyz` | 200 (`{"ok":true}`; 503 when the database or Redis is down) | 1 min |
| `https://<api>/readyz/scheduler` | 200 (503 when timed jobs have stopped) | 5 min |
| `https://<admin>/login` | 200 | 5 min |

Alert contacts: the owner's email and phone. `/readyz` also returns the deployed `release` SHA.

## 4. When an alert fires

| Alert | First look |
|---|---|
| Scheduled jobs stopped | Are the `beat` and `worker` services running? Their logs; Redis reachable? |
| Jobs waiting in a queue | Worker logs for a task failing in a loop; scale workers |
| Push failures | Settings → Push → Test connection; Firebase console (service account revoked? quota?) |
| Rider without location | Call the rider; check Live operations → their last ping and battery |
| Payment checks failing | Settings → Payments → Test connection; Snippe status; orders in "awaiting payment" |
| SMS (Beem) failing | Top up Beem; sign-in codes fail until then |
| Website / API / WebSocket / admin down | Load balancer target health, last deploy, `/readyz` |
| Disk / database size | Clear logs and temp media; grow the volume / RDS storage |

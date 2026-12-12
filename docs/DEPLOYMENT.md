# Deployment — nginx + gunicorn + systemd (no Docker)

M10 §3. Everything referenced here is in [`infra/`](../infra). One Ubuntu 24.04 server runs the whole platform at
launch; §8 says how to grow out of it.

```
             Internet ──443──▶ nginx (TLS, HTTP/2, rate limits, websockets)
                                 │
     api.<domain> ───────────────┼──▶ gunicorn + Uvicorn workers   127.0.0.1:8000   smartwear-api.service
     <domain>  /api, /realtime ──┤        (Django ASGI: REST + Channels websockets)
     admin.<domain> /api, … ─────┘
     <domain> ─────────────────────▶ Next.js standalone (web)      127.0.0.1:3001   smartwear-web.service
     admin.<domain> ───────────────▶ Next.js standalone (admin)    127.0.0.1:3002   smartwear-admin.service
                                     Celery worker (all queues)                     smartwear-worker.service
                                     Celery beat (one per env)                      smartwear-beat.service
                                     PostgreSQL 16 + PostGIS, Redis 7  (local, or RDS / ElastiCache)
                                     nightly pg_dump → S3                           smartwear-backup.timer
```

| Path on the server | What |
|---|---|
| `/srv/smartwear/releases/<time>-<sha>/` | one folder per release (code, `.venv`, Next builds) |
| `/srv/smartwear/current` → a release | what systemd runs; switched atomically by `deploy.sh` |
| `/srv/smartwear/shared/` | static files, caches, the `smartwear` user's home (deploy key in `.ssh/`) |
| `/etc/smartwear/{api,web,admin,backup,deploy}.env` | configuration and secrets (root:smartwear 0640) |
| `/etc/nginx/sites-available/smartwear.conf` | rendered from `infra/nginx/smartwear.conf.template` |
| `/etc/systemd/system/smartwear-*` | copied from `infra/systemd/` |

Only three secrets live on the server (`DATABASE_URL`, `REDIS_URL`, `MASTER_ENCRYPTION_KEY`). Google, SMS, payments,
push, S3/CDN, monitoring and so on are entered in **Admin › Settings** and stored encrypted in the database.

---

## 1. Before you start (owner decisions; nothing here is done for you)

- [ ] **Server**: Ubuntu 24.04, at least 4 vCPU / 8 GB RAM / 80 GB SSD (for example, AWS EC2 `t3.xlarge` in `af-south-1`).
- [ ] **Database**: local PostgreSQL on the same server (simplest), or **RDS PostgreSQL 16 + PostGIS** (recommended:
      automated backups, point-in-time recovery, Multi-AZ). Redis: local, or ElastiCache.
- [ ] **Domains**, for example `smartwearapi.smartwear.co.tz` (API), `smartwear.co.tz` (shop), `admin.smartwear.co.tz`.
- [ ] **S3 buckets**: media (with CloudFront in front, configured in Admin › Settings › Storage) and a **separate**
      backup bucket (versioning on, lifecycle: Glacier after 30 days, delete after 365). Prefer an EC2 instance role to access keys.
- [ ] A **GitHub deploy key** (read-only) for the server.
- [ ] An email address for Let's Encrypt expiry notices.

## 2. DNS

| Record | Value |
|---|---|
| `A smartwearapi.smartwear.co.tz` | server IP (an Elastic IP, so it survives a restart) |
| `A smartwear.co.tz` and `A www.smartwear.co.tz` | server IP |
| `A admin.smartwear.co.tz` | server IP |
| `AAAA …` | the IPv6 address, if the server has one |
| `CNAME media.smartwear.co.tz` | the CloudFront distribution (optional; set the CDN URL in Admin › Settings › Storage) |

Use a low TTL (300 s) for the first week, so moving servers is quick.

## 3. First deploy, step by step

```bash
# 3.1  Provision (as a sudo user on the new server)
git clone https://github.com/<owner>/smartwear.git /tmp/sw && cd /tmp/sw
sudo bash infra/scripts/provision.sh          # LOCAL_DB=0 if the database is RDS and Redis is ElastiCache

# 3.2  Database (local PostgreSQL; on RDS run the same SQL as the master user)
sudo -u postgres psql -c "CREATE ROLE smartwear LOGIN PASSWORD '<strong password>'"
sudo -u postgres psql -c "CREATE DATABASE smartwear OWNER smartwear"
sudo -u postgres psql -d smartwear -c "CREATE EXTENSION IF NOT EXISTS postgis"

# 3.3  Configuration
for f in api web admin backup deploy; do sudo cp infra/env/$f.env.example /etc/smartwear/$f.env; done
sudo chgrp smartwear /etc/smartwear/*.env && sudo chmod 0640 /etc/smartwear/*.env
python3 -c "import os,base64;print('k1.'+base64.b64encode(os.urandom(32)).decode())"   # → MASTER_ENCRYPTION_KEY
sudo nano /etc/smartwear/api.env        # DATABASE_URL, REDIS_URL, MASTER_ENCRYPTION_KEY, hosts (see §4)
sudo nano /etc/smartwear/deploy.env     # API_HOST, WEB_HOST, ADMIN_HOST, REPO_URL
sudo nano /etc/smartwear/web.env /etc/smartwear/admin.env /etc/smartwear/backup.env
```

> **Keep a copy of `MASTER_ENCRYPTION_KEY` offline** (in a password manager). Without it the encrypted settings,
> admin 2FA secrets, rider IDs and delivery PINs in every backup are unreadable.

```bash
# 3.4  Deploy key: the server pulls the code as the smartwear user
sudo -u smartwear ssh-keygen -t ed25519 -N '' -f /srv/smartwear/shared/home/.ssh/id_ed25519
sudo cat /srv/smartwear/shared/home/.ssh/id_ed25519.pub     # add in GitHub › Settings › Deploy keys (read-only)
sudo -u smartwear ssh -o StrictHostKeyChecking=accept-new -T git@github.com   # "successfully authenticated"

# 3.5  TLS (DNS from §2 must already resolve to this server)
sudo CERTBOT_EMAIL=<you@domain> bash infra/scripts/tls.sh

# 3.6  Deploy. FIRST_DEPLOY=1 lets launch_check pass while Maps/push are still simulated (you add keys next).
sudo FIRST_DEPLOY=1 bash infra/scripts/deploy.sh main
```

**3.7 After the first deploy**

1. **Immediately** open `https://admin.<domain>`. While no admin exists, it shows the one-time **setup** screen, which creates the owner (super admin).
   The first person to submit it becomes the owner, so do it straight after the deploy. To be safe, restrict the
   admin to your IP first in `/etc/nginx/snippets/smartwear-admin-allow.conf`. `launch_check` blocks until an admin exists.
2. Sign in at `https://admin.<domain>`, turn on 2FA, then go through **Admin › Settings**: Storage (S3 + CDN), Google Maps
   keys (server key, Android/iOS/Web keys restricted by app/referrer), Push (Firebase), SMS (Beem), Payments (Snippe),
   Monitoring (Sentry DSNs, alert email/phone), Launch (service area, order limit).
3. **Never run `seed` or the demo simulators on production**: they refuse to run unless you pass
   `--i-know-this-is-production`. If staging data was copied over, use **Settings › Launch › Clean demo data**.
4. Run the readiness check. It must print `✓ ready (production)`:
   ```bash
   cd /srv/smartwear/current/apps/api && sudo -u smartwear bash -c 'set -a; source /etc/smartwear/api.env; .venv/bin/python manage.py launch_check'
   ```
5. Add the external uptime monitor ([MONITORING.md §3](MONITORING.md)).
6. Run the restore drill (§7) once before launch.
7. When HTTPS has been stable for a week, raise HSTS (§5).

## 4. Environment reference

`/etc/smartwear/api.env` is used by the API, the Celery worker and beat. Write one `KEY=value` per line: no quotes,
and no comments after a value.

| Variable | Required | Example / default | Notes |
|---|---|---|---|
| `NODE_ENV` | yes | `production` | turns off `DEBUG` |
| `APP_ENV` | yes | `production` / `staging` | production: HTTPS redirect, HSTS, no wildcard hosts, no switching to simulation, demo commands guarded |
| `DATABASE_URL` | yes | `postgresql://smartwear:…@127.0.0.1:5432/smartwear` | RDS: add `?sslmode=require` |
| `REDIS_URL` | yes | `redis://127.0.0.1:6379/0` | Celery broker, Channels layer, caches, rate limits |
| `MASTER_ENCRYPTION_KEY` | yes | `k1.<base64 32 bytes>` | comma-separated during rotation (§9) |
| `PUBLIC_API_URL` | yes | `https://smartwearapi.smartwear.co.tz` | links in SMS/email, webhooks, media URLs |
| `ALLOWED_HOSTS` | yes | `smartwearapi.smartwear.co.tz,smartwear.co.tz,admin.smartwear.co.tz` | API, web and admin hosts (their `/api/` is proxied with their own Host). `*` is refused in production |
| `ADMIN_ORIGINS` | yes | `https://admin.smartwear.co.tz,https://smartwear.co.tz` | CORS and CSRF trusted origins |
| `HSTS_SECONDS` | | `86400` | raise to `31536000` once stable |
| `HSTS_PRELOAD` | | `0` | `1` only after submitting to hstspreload.org |
| `ALLOW_SIMULATION` | | `0` | `1` lets production switch Maps/push to simulation (staging, or a deliberate test) |
| `STATIC_ROOT` | | `/srv/smartwear/shared/staticfiles` | `collectstatic` target, served by WhiteNoise |
| `LOG_LEVEL` | | `INFO` | |
| `GUNICORN_WORKERS` | | 2 × CPU | ~150–250 MB each |
| `CELERY_CONCURRENCY` | | `4` | |

`/etc/smartwear/web.env` and `admin.env`: `API_INTERNAL_URL=http://127.0.0.1:8000` and `NEXT_PUBLIC_API_URL`.
The second is baked into the build: change it, then redeploy.
`backup.env`: `BACKUP_S3_URI`, `AWS_REGION`, plus access keys only if there is no instance role.
`deploy.env`: `API_HOST`, `WEB_HOST`, `ADMIN_HOST`, `REPO_URL`, `KEEP_RELEASES`.

The mobile and rider apps get the API URL at build time:
`--dart-define=API_URL=https://smartwearapi.smartwear.co.tz` (see [QA_CHECKLIST.md](QA_CHECKLIST.md)).

## 5. Security already in place

- **TLS**: Let's Encrypt via certbot. TLS 1.2 and 1.3 only (Mozilla intermediate profile), HTTP/2, automatic renewal plus an nginx reload hook.
- **HTTPS everywhere**: nginx redirects port 80. Django also redirects (`SECURE_SSL_REDIRECT`), and `/healthz` and `/readyz` are exempt so local health checks work. Secure, HttpOnly cookies.
- **HSTS** on both nginx (`smartwear-security.conf`) and Django (`HSTS_SECONDS`). To raise it, edit both to `31536000`,
  then `sudo nginx -t && sudo systemctl reload nginx && sudo systemctl restart smartwear-api`.
- **Headers**:
  - nosniff, a strict referrer policy and same-origin COOP.
  - `X-Frame-Options`: DENY on the API and admin, SAMEORIGIN on the web shop.
  - A **Content-Security-Policy** on web and admin in production. It allows only self, Google Maps, Google Sign-In, https images/media and https/wss connections (CDN, LiveKit, Firebase, Sentry).
- **Client IP**: nginx overwrites `X-Forwarded-For` with the real address, so per-IP limits can't be dodged with a forged header.
- **Rate limits**:
  - nginx: flood limits only, 50 req/s per IP for the API and 60/min on sign-in endpoints. They are generous because mobile carriers share one IP across many phones (CGNAT).
  - The API adds its own limits per endpoint. Admin sign-in is limited to 20 per IP per 15 minutes, plus a lockout per account.
- **Admin allowlist** (optional): `/etc/nginx/snippets/smartwear-admin-allow.conf`. Deploys never overwrite it.
- **Processes** run as the unprivileged `smartwear` user, with systemd sandboxing (read-only system, private /tmp,
  no new privileges, no capabilities). Gunicorn, Next, PostgreSQL and Redis listen on 127.0.0.1 only. The firewall (ufw) allows only SSH, 80 and 443. fail2ban and unattended security upgrades are on.
- **Production guards**:
  - Wildcard `ALLOWED_HOSTS` stops the start.
  - Switching Maps or push to simulation is refused unless `ALLOW_SIMULATION=1`.
  - Demo commands need `--i-know-this-is-production`.
  - `launch_check` blocks a deploy that isn't ready.

## 6. Deploying a new release

```bash
git tag v1.0.1 && git push origin v1.0.1                # from your machine, after CI is green
ssh server 'sudo /srv/smartwear/current/infra/scripts/deploy.sh v1.0.1'
```

What `deploy.sh` does, and where it stops if a step fails:

1. Fetches the ref into a new release folder. A failure here changes nothing.
2. `uv sync --frozen --no-dev`, then `pnpm install --frozen-lockfile` and `next build` for web and admin. A failure changes nothing.
3. `migrate`, `collectstatic`, then `launch_check`. A failure here stops before the switch, so the old code keeps serving. Migrations are additive (below), so the old code is fine on the new schema.
4. Switches `current` atomically, refreshes the nginx site and systemd units (only when they changed), then restarts:
   - worker (warm shutdown: running tasks finish);
   - beat;
   - API (gunicorn finishes in-flight requests; open websockets close, and the apps reconnect within seconds);
   - web and admin.
5. Health checks for up to 60 s: `/readyz` (database, Redis, migrations), web `/`, admin `/login`, and `https://<api>/healthz` through nginx.
   **If they fail, it rolls back automatically** to the previous release and exits non-zero.
6. Keeps the last `KEEP_RELEASES` releases.

- **Manual rollback** (no rebuild): `sudo /srv/smartwear/current/infra/scripts/rollback.sh` or `rollback.sh <release-folder>`.
- **Config-only change** (an env file): `sudo systemctl restart smartwear.target`.
- **API code reload without dropping requests**: `sudo systemctl reload smartwear-api`.

**Migrations must be backwards compatible** (expand, then contract). Add columns as nullable or with defaults, and add new
tables freely. Rename or drop only in a *later* release, once no running code uses the column. That is what keeps rollback
safe: rollbacks never reverse migrations.

**CI/CD**: `.github/workflows/ci.yml` runs on every push. `.github/workflows/deploy.yml` is a manual "Run workflow"
button (pick a tag). It connects over SSH and runs `deploy.sh`. It needs three repository secrets: `DEPLOY_HOST`,
`DEPLOY_USER` (a sudo user allowed to run only `deploy.sh`, see the file), and `DEPLOY_SSH_KEY`. It does nothing until those are set.

## 7. Backups and the restore drill

- **Nightly**: `smartwear-backup.timer` (02:30 EAT) runs `infra/scripts/backup.sh`:
  - `pg_dump` (custom format, compressed), verified with `pg_restore --list`;
  - uploaded to `BACKUP_S3_URI` with SSE;
  - recorded in **System health** (`monitoring.lastBackupAt`). An alert fires if no backup succeeds within `backupMaxAgeHours` (30 h).
- **On RDS**: also keep automated backups (7–35 days) and point-in-time recovery. The dump is the copy that survives outside the database service.
- **Media** is in S3 with versioning; it is not in the dump.
- Run now: `sudo systemctl start smartwear-backup && journalctl -u smartwear-backup -n 20`.
- **Restore drill** (before launch, then monthly). It restores the latest dump into a scratch database, prints row counts, then drops it:
  ```bash
  sudo -u smartwear bash -c 'set -a; source /etc/smartwear/api.env; source /etc/smartwear/backup.env; /srv/smartwear/current/infra/scripts/restore_drill.sh'
  ```
  - Refresh **staging** from production: on the staging server, add `DRILL_DB_URL=<staging database url>`. That database is replaced.
    Afterwards run `migrate`, then in staging's Admin › Settings switch payments, SMS and push back to their sandbox keys, so staging can't charge or message real customers.
    Staging needs the production `MASTER_ENCRYPTION_KEY` to read the copied secrets. Re-enter them instead if you'd rather staging never holds it.
- **Real restore** (disaster):
  1. Stop the services: `systemctl stop smartwear.target`.
  2. `pg_restore --clean --if-exists --no-owner -d "$DATABASE_URL" <dump>`.
  3. `migrate`, start the services, then `launch_check`.
  4. On RDS, prefer point-in-time restore to a new instance, then switch `DATABASE_URL`.

| Restore drill log | Dump | Time taken | By |
|---|---|---|---|
| _yyyy-mm-dd_ | | | |

## 8. Scaling

1. **Same server, more capacity**: raise `GUNICORN_WORKERS` and `CELERY_CONCURRENCY`, or resize the instance.
2. **Separate the database**: move to RDS and ElastiCache. Change `DATABASE_URL`/`REDIS_URL`, then `systemctl restart smartwear.target`.
3. **Split workers**: copy `smartwear-worker.service` to `smartwear-worker-media.service` with `-Q media`, and keep the
   original on `-Q celery,dispatch,notifications,sms,scheduled`. That way a video upload never delays a rider offer.
4. **Several app servers**: put an AWS ALB in front with sticky-free routing (websockets work through the ALB; Channels uses Redis).
   - Run the same release and units on every server, **but beat on exactly one**: `systemctl disable --now smartwear-beat` on the others.
   - Terminate TLS at the ALB (ACM certificate) and keep nginx listening on port 80 for the ALB. In that case set `X-Forwarded-For` from `$proxy_add_x_forwarded_for` and trust the ALB's subnet.

## 9. Rotating `MASTER_ENCRYPTION_KEY`

1. Generate a new key (§3.3) and put it **first**, keeping the old one after a comma:
   `MASTER_ENCRYPTION_KEY=k2.<new>,k1.<old>`. New writes use k2; k1 still decrypts. Django signatures made with the old key stay valid.
2. `sudo systemctl restart smartwear.target`
3. Re-encrypt everything stored (settings secrets, admin 2FA, rider IDs and payout details, delivery PINs):
   `… manage.py rotate_encryption_key --dry-run`, then without `--dry-run`. It is all-or-nothing and safe to repeat.
4. When it reports none left on old keys, **take a fresh backup**, then remove `k1` from the variable and restart.
   Keep the old key offline for as long as you keep backups made with it.

## 10. Incidents — first five minutes

```bash
systemctl status 'smartwear-*' --no-pager             # what's down?
journalctl -u smartwear-api -n 200 --no-pager          # also -worker, -beat, -web, -admin
curl -s http://127.0.0.1:8000/readyz                   # {"checks": {"database", "redis", "migrations"}}
curl -s http://127.0.0.1:8000/readyz/scheduler         # timed jobs alive?
sudo nginx -t; tail -n 100 /var/log/nginx/error.log
df -h /; free -m; redis-cli ping
```

| Symptom | Fix |
|---|---|
| 502 from nginx | The API or Next is down. `systemctl restart smartwear-api` (or `-web`/`-admin`) and read its journal |
| `/readyz` says migrations false | A deploy didn't finish. Re-run `deploy.sh <same tag>` or `rollback.sh` |
| Everything broke after a deploy | `rollback.sh`, then investigate calmly |
| Riders get no offers | `smartwear-worker` and `smartwear-beat` running? Redis up? Admin › System health |
| Maintenance needed | Admin › Settings › Features › Maintenance (the apps show the message; checkout is paused) |
| Certificate expired | `sudo certbot renew && sudo systemctl reload nginx`; check `systemctl list-timers certbot.timer` |
| Disk full | `journalctl --vacuum-size=500M`, remove old releases, grow the volume |

See also [MONITORING.md](MONITORING.md) (what alerts mean) and [QA_CHECKLIST.md](QA_CHECKLIST.md) (pre-release checks for the apps).

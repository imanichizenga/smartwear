# infra — nginx + gunicorn + systemd (no Docker)

Full guide: [docs/DEPLOYMENT.md](../docs/DEPLOYMENT.md).

| Path | What |
|---|---|
| `scripts/provision.sh` | one-time Ubuntu 24.04 setup: packages, `smartwear` user, PostgreSQL + PostGIS, Redis, nginx, certbot, Node, uv, firewall |
| `scripts/tls.sh` | issues the Let's Encrypt certificates (one per host) and installs the nginx reload hook |
| `scripts/deploy.sh <ref>` | builds a release, migrates, runs `launch_check`, switches atomically, restarts, health-checks, auto-rollback |
| `scripts/rollback.sh [release]` | back to the previous (or a named) release, no rebuild |
| `scripts/backup.sh` | pg_dump → S3, recorded in System health (run nightly by `smartwear-backup.timer`) |
| `scripts/restore_drill.sh [dump]` | restores a dump into a scratch database (or staging) and checks it |
| `gunicorn.conf.py` | API process settings (Uvicorn workers: HTTP + websockets) |
| `nginx/smartwear.conf.template` | the site: API, web shop, admin; TLS, websockets, rate limits |
| `nginx/snippets/*.conf` | proxy headers, websocket, TLS profile, HSTS, optional admin IP allowlist |
| `systemd/*` | `smartwear.target`, api, worker, beat, web, admin, backup service + timer |
| `env/*.env.example` | templates for `/etc/smartwear/*.env` |

#!/usr/bin/env bash
# Deploy a release (M10 §3): nginx + gunicorn (Uvicorn workers) + systemd, no Docker.
#
#   sudo /srv/smartwear/current/infra/scripts/deploy.sh v1.4.0        # a tag (or a commit SHA, or a branch)
#   sudo FIRST_DEPLOY=1 infra/scripts/deploy.sh main                   # first time: Maps/push may still be simulated
#
# Steps: fetch → unpack into releases/<time>-<sha> → Python deps (uv, frozen) → web + admin builds (pnpm, frozen)
# → migrate (additive migrations only — see docs/DEPLOYMENT.md) → collectstatic → launch_check → switch the
# `current` symlink atomically → refresh nginx + systemd units → restart → health checks → automatic rollback to
# the previous release if any check fails. Old releases beyond KEEP_RELEASES are removed.
set -euo pipefail

REF="${1:-main}"
ROOT=/srv/smartwear
APP_USER=smartwear
# shellcheck disable=SC1091
source /etc/smartwear/deploy.env
: "${API_HOST:?}" "${WEB_HOST:?}" "${ADMIN_HOST:?}" "${REPO_URL:?}"
KEEP_RELEASES="${KEEP_RELEASES:-5}"

log() { printf '\033[1m[deploy]\033[0m %s\n' "$*"; }
as_app() { sudo -u "$APP_USER" -H env HOME="$ROOT/shared/home" "$@"; }
# Runs a command as the app user inside the new release's API folder, with /etc/smartwear/api.env loaded.
manage() { as_app env "${EXTRA_ENV[@]}" bash -c "set -a; source /etc/smartwear/api.env; set +a; cd '$REL/apps/api' && .venv/bin/python manage.py $*"; }
EXTRA_ENV=()

[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
for h in "$API_HOST" "$WEB_HOST" "$ADMIN_HOST"; do
  [ -f "/etc/letsencrypt/live/$h/fullchain.pem" ] || { echo "no TLS certificate for $h — run infra/scripts/tls.sh first"; exit 1; }
done
mkdir -p "$ROOT"/{releases,shared/home,shared/staticfiles,shared/uv-cache,shared/pnpm-store}
chown -R "$APP_USER:$APP_USER" "$ROOT/shared" "$ROOT/releases"

# ---------------------------------------------------------------- source
if [ ! -d "$ROOT/repo.git" ]; then
  log "cloning $REPO_URL"
  as_app git clone --mirror "$REPO_URL" "$ROOT/repo.git"
fi
as_app git -C "$ROOT/repo.git" remote update --prune >/dev/null
SHA=$(as_app git -C "$ROOT/repo.git" rev-parse --verify "$REF^{commit}")
REL="$ROOT/releases/$(date -u +%Y%m%d%H%M%S)-${SHA:0:8}"
PREV=$(readlink -f "$ROOT/current" 2>/dev/null || true)
log "release ${SHA:0:8} ($REF) → $REL"
as_app mkdir -p "$REL"
as_app bash -c "git -C '$ROOT/repo.git' archive '$SHA' | tar -x -C '$REL'"
echo "GIT_SHA=$SHA" | as_app tee "$REL/RELEASE.env" >/dev/null

# ---------------------------------------------------------------- build
log "python dependencies (uv sync --frozen)"
as_app env UV_CACHE_DIR="$ROOT/shared/uv-cache" bash -c "cd '$REL/apps/api' && uv sync --frozen --no-dev --python 3.12"

log "web + admin (pnpm, frozen lockfile)"
set -a; # shellcheck disable=SC1091
source /etc/smartwear/web.env; set +a
as_app bash -c "cd '$REL' && pnpm config set store-dir '$ROOT/shared/pnpm-store' >/dev/null && pnpm install --frozen-lockfile --filter @smartwear/web... --filter @smartwear/admin..."
as_app env NEXT_PUBLIC_API_URL="$NEXT_PUBLIC_API_URL" NEXT_TELEMETRY_DISABLED=1 GIT_SHA="$SHA" bash -c "cd '$REL' && pnpm --filter @smartwear/web build && pnpm --filter @smartwear/admin build"
for app in web admin; do
  sa="$REL/apps/$app/.next/standalone/apps/$app"
  [ -f "$sa/server.js" ] || { echo "no standalone server for $app (expected $sa/server.js)"; exit 1; }
  as_app mkdir -p "$sa/.next/cache"
  as_app cp -r "$REL/apps/$app/.next/static" "$sa/.next/static"
  [ -d "$REL/apps/$app/public" ] && as_app cp -r "$REL/apps/$app/public" "$sa/public"
done

# ---------------------------------------------------------------- database + static
log "migrations"
manage migrate --noinput
log "collectstatic"
manage collectstatic --noinput -v 0
log "launch check"
if [ "${FIRST_DEPLOY:-0}" = 1 ]; then
  log "FIRST_DEPLOY: simulated Maps/push allowed for this check only"
  EXTRA_ENV=(ALLOW_SIMULATION=1)
fi
manage launch_check
EXTRA_ENV=()

# ---------------------------------------------------------------- switch
switch_to() {
  ln -sfn "$1" "$ROOT/current.new" && mv -T "$ROOT/current.new" "$ROOT/current"
}
log "switching current → $(basename "$REL")"
switch_to "$REL"

# nginx site (only our three variables are substituted; nginx's own $host etc. stay)
TMP=$(mktemp)
envsubst '${API_HOST} ${WEB_HOST} ${ADMIN_HOST}' < "$REL/infra/nginx/smartwear.conf.template" > "$TMP"
install -d /etc/nginx/snippets /var/www/certbot
for f in "$REL"/infra/nginx/snippets/*.conf; do
  dest="/etc/nginx/snippets/$(basename "$f")"
  # The admin allowlist is the owner's to edit: never overwrite it once it exists.
  if [ "$(basename "$f")" = smartwear-admin-allow.conf ] && [ -f "$dest" ]; then continue; fi
  install -m 0644 "$f" "$dest"
done
if ! cmp -s "$TMP" /etc/nginx/sites-available/smartwear.conf 2>/dev/null; then
  install -m 0644 "$TMP" /etc/nginx/sites-available/smartwear.conf
  ln -sfn /etc/nginx/sites-available/smartwear.conf /etc/nginx/sites-enabled/smartwear.conf
fi
rm -f "$TMP"
nginx -t
systemctl reload nginx

# systemd units
changed=0
for f in "$REL"/infra/systemd/*; do
  dest="/etc/systemd/system/$(basename "$f")"
  if ! cmp -s "$f" "$dest" 2>/dev/null; then install -m 0644 "$f" "$dest"; changed=1; fi
done
[ "$changed" = 1 ] && systemctl daemon-reload
systemctl enable --quiet smartwear.target smartwear-api smartwear-worker smartwear-beat smartwear-web smartwear-admin smartwear-backup.timer

restart_all() {
  # Worker first (warm shutdown finishes running tasks), beat, then the API and the two sites.
  systemctl restart smartwear-worker smartwear-beat
  systemctl restart smartwear-api
  systemctl restart smartwear-web smartwear-admin
}
log "restarting services"
restart_all

# ---------------------------------------------------------------- health
healthy() {
  local i
  for i in $(seq 1 30); do
    if curl -fsS -o /dev/null "http://127.0.0.1:8000/readyz" \
      && curl -fsS -o /dev/null "http://127.0.0.1:3001/" \
      && curl -fsS -o /dev/null "http://127.0.0.1:3002/login" \
      && curl -fsS -o /dev/null --resolve "$API_HOST:443:127.0.0.1" "https://$API_HOST/healthz"; then
      return 0
    fi
    sleep 2
  done
  return 1
}
if healthy; then
  log "healthy ✓ ${SHA:0:8}"
else
  log "health checks failed — rolling back to $(basename "${PREV:-none}")"
  journalctl -u smartwear-api -u smartwear-web -u smartwear-admin -n 60 --no-pager || true
  if [ -n "$PREV" ] && [ -d "$PREV" ]; then
    switch_to "$PREV"
    restart_all
    healthy && log "rolled back ✓" || log "rollback is unhealthy too — investigate now (docs/DEPLOYMENT.md › Incidents)"
  fi
  exit 1
fi

# ---------------------------------------------------------------- prune
mapfile -t old < <(ls -1dt "$ROOT"/releases/*/ | tail -n +"$((KEEP_RELEASES + 1))")
for d in "${old[@]}"; do
  [ "$(readlink -f "$d")" = "$(readlink -f "$ROOT/current")" ] && continue
  rm -rf "$d"
done
log "done"

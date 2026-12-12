#!/usr/bin/env bash
# Roll back to the previous release (or a named one) without rebuilding:
#   sudo infra/scripts/rollback.sh                 # the release before `current`
#   sudo infra/scripts/rollback.sh 20261212103000-1a2b3c4d
# Database migrations are NOT reversed: releases only ever add (see docs/DEPLOYMENT.md › Migrations), so the
# previous code runs fine on the newer schema.
set -euo pipefail
ROOT=/srv/smartwear
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
CUR=$(readlink -f "$ROOT/current")
if [ -n "${1:-}" ]; then
  TARGET="$ROOT/releases/$1"
else
  TARGET=$(ls -1dt "$ROOT"/releases/*/ | sed 's#/$##' | grep -vx "$CUR" | head -1)
fi
[ -d "$TARGET" ] || { echo "no such release: $TARGET"; ls -1t "$ROOT/releases"; exit 1; }
echo "rolling back $(basename "$CUR") → $(basename "$TARGET")"
ln -sfn "$TARGET" "$ROOT/current.new" && mv -T "$ROOT/current.new" "$ROOT/current"
systemctl restart smartwear-worker smartwear-beat smartwear-api smartwear-web smartwear-admin
for i in $(seq 1 30); do
  curl -fsS -o /dev/null http://127.0.0.1:8000/readyz && curl -fsS -o /dev/null http://127.0.0.1:3001/ && { echo "healthy ✓"; exit 0; }
  sleep 2
done
echo "still unhealthy — see journalctl -u smartwear-api -n 100"; exit 1

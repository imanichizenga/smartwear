#!/usr/bin/env bash
# Restore drill (M10 §3) — proves the backups work. Restores the latest (or a named) dump from S3 into a SCRATCH
# database, checks it, prints counts, and drops it again (keep it with KEEP=1). Run monthly, and before launch.
#
#   sudo -u smartwear env $(cat /etc/smartwear/api.env /etc/smartwear/backup.env | grep -v '^#' | xargs) \
#        /srv/smartwear/current/infra/scripts/restore_drill.sh [20261212T233000Z.dump]
#
# To restore staging from production instead, point DRILL_DB_URL at the staging database (its data is replaced).
set -euo pipefail
: "${BACKUP_S3_URI:?}" "${DATABASE_URL:?}"
NAME="${1:-$(aws s3 cp "$BACKUP_S3_URI/LATEST" - 2>/dev/null)}"
[ -n "$NAME" ] || { echo "no LATEST marker in $BACKUP_S3_URI"; exit 1; }
BASE="${DATABASE_URL/#postgis:/postgresql:}"
BASE_NOQ="${BASE%%\?*}"; Q=""; [[ "$BASE" == *\?* ]] && Q="?${BASE#*\?}"
ADMIN_URL="${BASE_NOQ%/*}/postgres$Q"
SCRATCH=""
if [ -z "${DRILL_DB_URL:-}" ]; then
  SCRATCH="smartwear_drill_$(date -u +%Y%m%d%H%M)"
  DRILL_DB_URL="${BASE_NOQ%/*}/$SCRATCH$Q"
fi
[ "$DRILL_DB_URL" != "$BASE" ] || { echo "refusing to restore over the live database"; exit 1; }
DIR=$(mktemp -d); trap 'rm -rf "$DIR"' EXIT
START=$(date +%s)
echo "1/4 download $NAME"
aws s3 cp "$BACKUP_S3_URI/$NAME" "$DIR/db.dump" --only-show-errors
if [ -n "$SCRATCH" ]; then
  echo "2/4 create scratch database $SCRATCH"
  psql "$ADMIN_URL" -v ON_ERROR_STOP=1 -qc "CREATE DATABASE $SCRATCH"
  psql "$DRILL_DB_URL" -v ON_ERROR_STOP=1 -qc "CREATE EXTENSION IF NOT EXISTS postgis"
else
  echo "2/4 restoring INTO $DRILL_DB_URL (its data is replaced)"
fi
echo "3/4 restore"
pg_restore --no-owner --no-privileges --clean --if-exists --exit-on-error --dbname="$DRILL_DB_URL" "$DIR/db.dump" 2>&1 | grep -v "does not exist, skipping" || true
echo "4/4 check"
psql "$DRILL_DB_URL" -v ON_ERROR_STOP=1 -At <<'SQL'
SELECT 'orders',          count(*) FROM commerce_order;
SELECT 'products',        count(*) FROM catalog_product;
SELECT 'customers',       count(*) FROM accounts_user;
SELECT 'settings groups', count(*) FROM core_setting;
SELECT 'latest order',    coalesce(max(placed_at)::text, '—') FROM commerce_order;
SELECT 'migrations',      count(*) FROM django_migrations;
SQL
echo "restore took $(( $(date +%s) - START )) s"
if [ -n "$SCRATCH" ] && [ "${KEEP:-0}" != 1 ]; then
  psql "$ADMIN_URL" -qc "DROP DATABASE $SCRATCH"
  echo "scratch database dropped"
fi
echo "drill passed ✓ — write the date, dump name and time taken in docs/DEPLOYMENT.md › Restore drill log"

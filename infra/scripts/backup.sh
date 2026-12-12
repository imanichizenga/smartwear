#!/usr/bin/env bash
# Nightly logical backup (smartwear-backup.timer): pg_dump (custom format, compressed) → S3 (server-side
# encrypted) → record the time for System health. RDS automated backups / PITR are the first line; this dump is
# the off-database copy that survives an account mistake and feeds the restore drill.
set -euo pipefail
: "${DATABASE_URL:?}" "${BACKUP_S3_URI:?}"
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
DIR=$(mktemp -d)
trap 'rm -rf "$DIR"' EXIT
FILE="$DIR/smartwear-$STAMP.dump"
# Django's DATABASE_URL may say postgis://; pg_dump wants postgresql://.
PGURL="${DATABASE_URL/#postgis:/postgresql:}"
pg_dump --format=custom --compress=9 --no-owner --no-privileges --dbname="$PGURL" --file="$FILE"
pg_restore --list "$FILE" >/dev/null   # the archive is readable
BYTES=$(stat -c %s "$FILE")
aws s3 cp "$FILE" "$BACKUP_S3_URI/$STAMP.dump" --sse AES256 --only-show-errors
aws s3 cp - "$BACKUP_S3_URI/LATEST" --only-show-errors <<<"$STAMP.dump"
cd /srv/smartwear/current/apps/api
.venv/bin/python manage.py record_backup --uri "$BACKUP_S3_URI/$STAMP.dump" --bytes "$BYTES"
echo "backup ok: $BACKUP_S3_URI/$STAMP.dump ($BYTES bytes)"

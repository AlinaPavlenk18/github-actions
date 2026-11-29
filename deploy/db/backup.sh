#!/usr/bin/env bash
set -euo pipefail
export PATH="/usr/local/bin:/usr/bin:/bin:/snap/bin:$PATH"   # cron has a minimal PATH; aws CLI is a snap
cd "$(dirname "$0")"

BUCKET="${BACKUP_BUCKET:?BACKUP_BUCKET is not set}"
REGION="${BACKUP_REGION:-eu-west-1}"
KEEP_LOCAL_DAYS="${KEEP_LOCAL_DAYS:-7}"
HOST="$(hostname -s)"
TS="$(date -u +%Y-%m-%dT%H%M%SZ)"
FILE="backups/notes_${TS}.dump"
START=$SECONDS

mkdir -p backups
docker compose exec -T postgres pg_dump -U app -d notes -Fc > "$FILE"

# integrity: the archive must be readable and contain table data
docker compose exec -T postgres pg_restore -l < "$FILE" | grep -q "TABLE DATA public notes"
SHA="$(sha256sum "$FILE" | cut -d' ' -f1)"

aws s3 cp "$FILE" "s3://$BUCKET/vm-postgres/$HOST/$(basename "$FILE")" \
  --region "$REGION" --only-show-errors --metadata "sha256=$SHA"

find backups/ -name 'notes_*.dump' -mtime +"$KEEP_LOCAL_DAYS" -delete
echo "$(date -u +%FT%TZ) OK $(basename "$FILE") size=$(du -h "$FILE" | cut -f1) sha256=$SHA took=$((SECONDS-START))s -> s3://$BUCKET/vm-postgres/$HOST/"
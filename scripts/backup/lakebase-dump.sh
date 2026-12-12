#!/usr/bin/env bash
# Encrypted logical backup of a Lakebase branch to R2 (ADR 0019).
#   scripts/backup/lakebase-dump.sh [branch=production]
# Env: LAKEBASE_PROJECT_ID, LAKEBASE_USER (+ Databricks auth), BACKUP_AGE_RECIPIENT,
#      R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY, BACKUP_BUCKET (default ghostwriter-backups).
# Keys: backups/lakebase/daily/YYYY-MM-DD.dump.age, plus monthly/YYYY-MM.dump.age on the 1st.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BRANCH="${1:-production}"
BUCKET="${BACKUP_BUCKET:-ghostwriter-backups}"
: "${BACKUP_AGE_RECIPIENT:?}" "${R2_ACCOUNT_ID:?}" "${R2_ACCESS_KEY_ID:?}" "${R2_SECRET_ACCESS_KEY:?}"
export AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" AWS_DEFAULT_REGION=auto
S3=(aws s3 --endpoint-url "https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com")
eval "$("$ROOT/scripts/lakebase.sh" env "$BRANCH")"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
day="$(date -u +%F)"
pg_dump -Fc --no-owner --no-privileges -n public -n drizzle | age -r "$BACKUP_AGE_RECIPIENT" > "$work/db.dump.age"
size="$(wc -c < "$work/db.dump.age")"
(( size > 1024 )) || { echo "Backup suspiciously small ($size bytes)" >&2; exit 1; }
"${S3[@]}" cp --only-show-errors "$work/db.dump.age" "s3://$BUCKET/backups/lakebase/daily/$day.dump.age"
if [[ "$(date -u +%d)" == 01 ]]; then
  "${S3[@]}" cp --only-show-errors "$work/db.dump.age" "s3://$BUCKET/backups/lakebase/monthly/$(date -u +%Y-%m).dump.age"
fi
# Retention: daily 30 days, monthly 12 months.
prune() {
  local prefix="$1" keep="$2"
  { "${S3[@]}" ls "s3://$BUCKET/$prefix" || true; } | awk '{print $4}' | sort | awk -v keep="$keep" '{a[NR]=$0} END {for (i=1;i<=NR-keep;i++) print a[i]}' | while read -r k; do
    [[ -n "$k" ]] && "${S3[@]}" rm --only-show-errors "s3://$BUCKET/$prefix$k"
  done
}
prune backups/lakebase/daily/ 30
prune backups/lakebase/monthly/ 12
echo "Backup ok: $day ($size bytes encrypted)"

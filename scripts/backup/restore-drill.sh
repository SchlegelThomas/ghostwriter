#!/usr/bin/env bash
# Restore the latest encrypted backup into a throwaway Lakebase branch and sanity-check it (ADR 0019).
#   scripts/backup/restore-drill.sh [key]   # default: newest daily backup
# Env: as lakebase-dump.sh plus BACKUP_AGE_IDENTITY (age private key text). The branch is always deleted.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BUCKET="${BACKUP_BUCKET:-ghostwriter-backups}"
: "${BACKUP_AGE_IDENTITY:?}" "${R2_ACCOUNT_ID:?}" "${R2_ACCESS_KEY_ID:?}" "${R2_SECRET_ACCESS_KEY:?}"
export AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" AWS_DEFAULT_REGION=auto
S3=(aws s3 --endpoint-url "https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com")
work="$(mktemp -d)"
branch="restore-drill-$(date -u +%Y%m%d%H%M)"
cleanup() { "$ROOT/scripts/lakebase.sh" delete-branch "$branch" >/dev/null 2>&1 || true; rm -rf "$work"; }
trap cleanup EXIT
key="${1:-backups/lakebase/daily/$("${S3[@]}" ls s3://$BUCKET/backups/lakebase/daily/ | awk '{print $4}' | sort | tail -1)}"
echo "Restoring $key into branch $branch"
"${S3[@]}" cp --only-show-errors "s3://$BUCKET/$key" "$work/db.dump.age"
printf '%s\n' "$BACKUP_AGE_IDENTITY" > "$work/id"; chmod 600 "$work/id"
age -d -i "$work/id" "$work/db.dump.age" > "$work/db.dump"
expected="$(pg_restore --list "$work/db.dump" | grep -c 'TABLE DATA')"
# Isolated branch, then a fresh empty database inside it so the restore is the only content.
LAKEBASE_SOURCE_BRANCH=production "$ROOT/scripts/lakebase.sh" create-branch "$branch" 7200 >/dev/null
eval "$("$ROOT/scripts/lakebase.sh" env "$branch")"
psql -v ON_ERROR_STOP=1 -qc "CREATE DATABASE restore_check"
psql -v ON_ERROR_STOP=1 -d restore_check -qc "DROP SCHEMA public CASCADE"
export PGDATABASE=restore_check
pg_restore --no-owner --no-privileges --exit-on-error -d restore_check "$work/db.dump"
tables="$(psql -tAc "select count(*) from information_schema.tables where table_schema='public'")"
migrations="$(psql -tAc "select count(*) from drizzle.__drizzle_migrations" 2>/dev/null || echo 0)"
echo "Restored: $tables public tables, $migrations migrations, $expected table-data entries in dump"
(( tables > 0 && migrations > 0 )) || { echo "Restore drill FAILED sanity checks" >&2; exit 1; }
echo "Restore drill ok"

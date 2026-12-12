#!/usr/bin/env bash
# Restore an encrypted backup into an existing Lakebase branch database (ADR 0019).
#   scripts/backup/restore-into.sh <branch> [key]   # key default: newest daily backup
# Refuses unless the target has no tables in schema public (never overwrites data).
# Env: as lakebase-dump.sh plus BACKUP_AGE_IDENTITY.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BRANCH="${1:?branch}"
BUCKET="${BACKUP_BUCKET:-ghostwriter-backups}"
: "${BACKUP_AGE_IDENTITY:?}" "${R2_ACCOUNT_ID:?}" "${R2_ACCESS_KEY_ID:?}" "${R2_SECRET_ACCESS_KEY:?}"
export AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" AWS_DEFAULT_REGION=auto
S3=(aws s3 --endpoint-url "https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com")
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
latest="$({ "${S3[@]}" ls "s3://$BUCKET/backups/lakebase/daily/" || true; } | awk '{print $4}' | sort | tail -1)"
key="${2:-backups/lakebase/daily/$latest}"
[[ -n "${2:-}" || -n "$latest" ]] || { echo "No backups found in $BUCKET" >&2; exit 3; }
eval "$("$ROOT/scripts/lakebase.sh" env "$BRANCH")"
existing="$(psql -tAc "select count(*) from information_schema.tables where table_schema='public'")"
[[ "$existing" == 0 ]] || { echo "Refusing: $BRANCH already has $existing public tables" >&2; exit 4; }
echo "Restoring $key into $BRANCH"
"${S3[@]}" cp --only-show-errors "s3://$BUCKET/$key" "$work/db.dump.age"
printf '%s\n' "$BACKUP_AGE_IDENTITY" > "$work/id"; chmod 600 "$work/id"
age -d -i "$work/id" "$work/db.dump.age" > "$work/db.dump"
# The target already has schema public; skip recreating it.
pg_restore --list "$work/db.dump" | grep -v ' SCHEMA - public ' > "$work/list"
pg_restore --no-owner --no-privileges --exit-on-error -L "$work/list" -d "$PGDATABASE" "$work/db.dump"
echo "Restored: $(psql -tAc "select count(*) from information_schema.tables where table_schema='public'") public tables"

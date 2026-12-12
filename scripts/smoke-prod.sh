#!/usr/bin/env bash
# Production smoke (ADR 0020): health, demo sign-in, authenticated reads. Read-only.
#   scripts/smoke-prod.sh [origin=https://ghost-writer.studio]
set -euo pipefail
ORIGIN="${1:-https://ghost-writer.studio}"
BACKEND="${SMOKE_BACKEND:-https://ghostwriter-backend.fly.dev}"
jar="$(mktemp)"; trap 'rm -f "$jar"' EXIT
fail() { echo "SMOKE FAIL: $*" >&2; exit 1; }
step() { printf '  %-28s' "$1"; }

step "backend /health";  curl -fsS -m 60 "$BACKEND/health" | grep -q '"ok"' || fail "backend health"; echo ok
step "web shell";        curl -fsS -m 30 "$ORIGIN/" | grep -qi '<title>Ghostwriter' || fail "web shell"; echo ok
step "demo sign-in";     curl -fsS -m 30 -c "$jar" -X POST -H "Origin: $ORIGIN" -H 'content-type: application/json' \
                           -d '{}' "$ORIGIN/api/demo/sign-in" | grep -q '"ok":true' || fail "demo sign-in"; echo ok
step "providers (auth)"; curl -fsS -m 30 -b "$jar" -H "Origin: $ORIGIN" "$ORIGIN/api/me/providers" \
                           | grep -q '"providers"' || fail "authenticated providers read"; echo ok
step "projects (auth)";  curl -fsS -m 30 -b "$jar" -H "Origin: $ORIGIN" "$ORIGIN/api/projects" \
                           | grep -qi 'project' || fail "authenticated project list"; echo ok
echo "Smoke ok: $ORIGIN"

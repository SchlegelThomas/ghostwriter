# 0020: Drop browser E2E; fast layered tests, walkthroughs and production smoke

- Status: accepted
- Date: 2026-12-12
- Plan: `plans/archive/2026-12-12-fast-ci-test-strategy/plan.html`
- Related: ADR 0019 (uptime job), `docs/TESTING.md`

## Context

PR CI took ~12 minutes, 10.7 of them in Vitest: Postgres-backed tests replayed 31 migrations per
test on two workers. The single Playwright journey (1,700 lines) never ran in CI, needed a
human-verification gate enforced by hooks, and rarely ran at all.

## Decision

- Delete Playwright (spec, config, dependency, gate in hooks/skill/agents/AGENTS.md). Keep the
  hermetic `e2e-server.ts`; it is the local demo backend.
- Postgres-backed tests clone a once-per-process migrated PGlite snapshot
  (`createMigratedPgliteDatabase`); one migration-from-empty guard remains.
- CI runs typecheck, lint and tests as parallel jobs behind an aggregate `checks` job; Vitest uses all
  cores; superseded PR runs cancel.
- End-to-end confidence comes from recorded real-browser walkthroughs during feature work and
  `scripts/smoke-prod.sh` after each deploy and every 30 minutes.

## Consequences

- UI regressions are caught by typecheck, route/storage tests and walkthroughs, not scripts.
- Measured locally: suite 4:03 → 1:54 wall, 424 s → 169 s test time, 1,930 tests unchanged.
- CI wall-clock ~12 min → ~2.5 min (three test shards).
- Production breakage (config, auth, deploy) is detected within 30 minutes.

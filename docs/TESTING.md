# Testing strategy

Decision: [ADR 0020](adr/0020-drop-browser-e2e-fast-ci.md). Goal: PR CI under ~3 minutes, tests that
catch real regressions cheaply, no flaky browser scripts.

| Layer | Where | What belongs here | Speed |
|---|---|---|---|
| Core unit | `packages/core`, `editor`, `ai` | Every domain rule, state transition, refusal | ms |
| Storage contract | `packages/storage/src/postgres-*.test.ts` | Repository / unit-of-work behavior: preconditions, conflicts, rollback, constraints | ~0.2 s/db |
| Backend route | `apps/backend/src/*-routes.test.ts`, `test-backend-app.ts` | Auth, authorization, non-disclosure, stable error codes, payload limits | fast |
| Client | `apps/client` | Typecheck + logic tests for non-trivial pure helpers | fast |
| Browser walkthrough | Agent/human, recorded in the plan log | Writer-visible behavior at wide + narrow postures, focus, save truth | manual |
| Production smoke | `scripts/smoke-prod.sh` | Health, demo sign-in, authenticated reads on the real deployment | seconds |

## Rules

- **Postgres-backed tests use `createMigratedPgliteDatabase()`** (from `packages/storage/src/pglite.ts`).
  It migrates once per process and clones the snapshot (~0.18 s vs ~1 s). Use
  `createPgliteDatabase()` + `migratePgliteRepositoryDatabase()` only when the test is about
  migrations; one migration-from-empty guard lives in
  `postgres-story-work-coordination-repository.test.ts`.
- Test each behavior at the lowest layer that can observe it. Route tests cover refusal paths and
  wiring, not every storage permutation.
- A test file slower than ~5 s needs a reason in the plan's record log.
- Never call live model providers in tests; the hermetic fake providers exist for that.
- No browser E2E scripts. UI changes are verified by a recorded real-browser walkthrough.

## CI

`ci.yml` runs `typecheck`, `lint` and three `test` shards in parallel (~2.5 min wall); `checks` aggregates them (required check).
Vitest uses all runner cores. Superseded PR runs are cancelled. After merge, the backend deploy runs
the production smoke; `ops-uptime.yml` repeats it every 30 minutes.

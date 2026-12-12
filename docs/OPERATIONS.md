# Ghostwriter — Operations

How code gets built, tested, and deployed. Everything is git- and CLI-driven so both humans
and AI agents can operate it from a terminal. The static web scaffold costs **$0**. ADR 0004
selects the server-authoritative backend required by ADR 0002: a Databricks Lakebase Postgres
database with Drizzle migrations, a Node/Hono service, and a database branch per pull request.

## Hosting decisions (2026-07-11)

| Concern | Choice | Why |
|---|---|---|
| Repo + CI/CD | GitHub + GitHub Actions | Repo already lives here; public repo → Actions free, no minute cap |
| Web hosting | Cloudflare Pages | Free unlimited bandwidth, per-branch preview URLs, `wrangler` direct-upload deploys from any machine |
| Database | Databricks Lakebase (serverless Postgres) | ADR 0004: standard Postgres, copy-on-write branch per PR, OAuth-token auth, portable |
| Backend service | Node/Hono on Fly.io | Container deploy with a direct TCP path to Lakebase; thin shell over `packages/core` |
| Migrations | Drizzle Kit (checked-in SQL) | `pnpm db:migrate`; applied in CI on PR branches and on deploy to production |
| Identity | Better Auth + Google on the Hono service | ADR 0005; opaque Postgres sessions and provider-neutral writer profiles |
| Browser API | Cloudflare Pages Function → Fly.io | Same-origin `/api/*` keeps auth cookies first-party and streams to the fixed backend |
| Mobile builds (later) | Expo EAS free tier | ~30 builds/month free; EAS Update for OTA fixes |
| Desktop distribution (later) | GitHub Releases | electron-builder artifacts attached by Actions, free |
| MCP server | Runs locally (stdio) | Grant bridge mode: `GHOSTWRITER_MCP_API_URL` + `GHOSTWRITER_MCP_GRANT_TOKEN` with backend `GHOSTWRITER_ENABLE_LOCAL_MCP_BRIDGE=1` (default off). Fixture navigator only when `GHOSTWRITER_MCP_FIXTURE=1`. Half/mixed modes fail clearly. Production remote MCP OAuth remains later. |

Expected future costs are Lakebase/Fly usage beyond their available tiers and Apple's $99/yr
developer account once iOS device/TestFlight builds start. Cloudflare Pages is used in
**direct-upload** mode (we build
in Actions or locally and push the artifact with `wrangler`), so Cloudflare's build-minute
limits never apply.

## Environments and flows

### Authentication and same-origin API (ADR 0005)

The public web origin is `https://ghost-writer.studio` (Cloudflare Pages custom domain on the
`ghostwriter` project; project host `ghostwriter-di2.pages.dev` remains for previews). Its Pages
Function handles only `/api/*` and streams those requests to
`https://ghostwriter-backend.fly.dev`; static asset requests do not traverse the function. Better
Auth therefore sets first-party cookies for the studio origin instead of relying on third-party
web → `fly.dev` cookies.

The dedicated Google Cloud project is `ghostwriter-app-2026` (display name `Ghostwriter`), owned
by `tas9117@gmail.com`. Keep consumer OAuth branding and client configuration in this project;
do not reuse an unrelated Google Cloud project.

Production Google web-client configuration:

- Authorized JavaScript origins: `https://ghost-writer.studio`,
  `https://www.ghost-writer.studio`
- Authorized redirect URI:
  `https://ghost-writer.studio/api/auth/callback/google`
- Better Auth public URL: `https://ghost-writer.studio`
- Trusted origins (Fly `AUTH_TRUSTED_ORIGINS`): canonical studio hosts plus the Pages project
  host and `https://*.ghostwriter-di2.pages.dev` for branch preview aliases

Google has no wildcard redirects, so OAuth always returns to the studio callback. Authenticated
product use should prefer `https://ghost-writer.studio`. Branch preview aliases
(`feat-*.ghostwriter-di2.pages.dev`) remain useful for static/UX review; they are trusted
origins but do not share the studio session cookie. Prefer the stable branch alias URL over
one-off `*.pages.dev` hash deploys when validating beta builds.

Local live-provider smoke configuration:

- Client: `EXPO_PUBLIC_API_URL=http://localhost:8787 pnpm --filter client web`
- Backend: `BETTER_AUTH_URL=http://localhost:8787` and
  `AUTH_TRUSTED_ORIGINS=http://localhost:8081,http://localhost:8787`
- Authorized JavaScript origins: `http://localhost:8081`, `http://localhost:8787`
- Authorized redirect URI: `http://localhost:8787/api/auth/callback/google`

The backend requires `BETTER_AUTH_SECRET`, `GOOGLE_CLIENT_ID`, and `GOOGLE_CLIENT_SECRET` as Fly
secrets. Set them without putting values in command arguments or shell history:

```bash
fly secrets import --app ghostwriter-backend --stage
# Enter NAME=VALUE lines through the interactive stdin, then Ctrl-D.
# Deploy the staged values with the feature release.
```

Optional Reader TTS: set `ELEVENLABS_API_KEY` (and optional `ELEVENLABS_VOICE_DEFAULT`,
`ELEVENLABS_VOICE_NARRATIVE`, `ELEVENLABS_VOICE_NOIR`, `ELEVENLABS_VOICE_SOFT`) on the backend.
Without the key, `POST /api/reader/speak` returns `503 VOICE_UNAVAILABLE` and the Reader UI stays
usable. Optional later chat completion: `OPENAI_API_KEY` — until set, the MCP chat dock is
tool-invoke only.
`BETTER_AUTH_URL` and `AUTH_TRUSTED_ORIGINS` are non-secret values in
`apps/backend/fly.toml`. Google requires exact redirect registration and has no wildcard branch
callback, so required CI uses the hermetic identity boundary; a real Google login is a separate
local or production acceptance check. The test identity server refuses to start unless
`GHOSTWRITER_E2E=1` and is never part of the production entry point.

Hermetic E2E backend (`apps/backend/src/e2e-server.ts`) defaults to a fake validation and
structured-completion provider so tests and the local demo never spend tokens. Cover-image preview uses that
same injected fake and does **not** require a saved key. Set
`GHOSTWRITER_E2E_LIVE_OPENAI=1` (with `GHOSTWRITER_E2E=1`) to use live provider adapters for local
founder checks. For live images/completions, supply BYOK keys either via **Settings** in the app
or (local only) in gitignored `apps/backend/.env.e2e.local` (see
`apps/backend/e2e.env.example` for the template):

- `GHOSTWRITER_E2E_SEED_OPENAI_KEY`
- `GHOSTWRITER_E2E_SEED_ANTHROPIC_KEY`
- `GHOSTWRITER_E2E_SEED_GOOGLE_KEY`

Never commit those keys, and never paste them into chat/logs. Automated runs must leave
`GHOSTWRITER_E2E_LIVE_OPENAI` and all `GHOSTWRITER_E2E_SEED_*_KEY` vars unset.

On boot, the hermetic server seeds a **Harry Potter** multi-book project for the E2E writer
account (seven books, chapters/scenes with original placeholder prose, cast/locations/threads, and
a few Plans (Inbox) captures). Fixture source: `packages/core/src/harry-potter-fixture.ts`;
orchestration: `apps/backend/src/hermetic-seed.ts`. Restarting the hermetic process resets PGlite
and reseeds from scratch.

### Founder demo seed (production / dev)

Production and ordinary local backends also idempotently ensure a Harry Potter demo project owned
by the fixed demo seed account (`account-demo-seed` / `demo@ghostwriter.app`) on boot. Character
portrait PNGs are uploaded to object storage when the project is newly created; production needs
R2 configured for those portraits. The signed-out account gate keeps Google as the only visible
sign-in; an unmarked bottom-right double-click/double-tap calls `POST /api/demo/sign-in`, which
uses a server-only password derived from `BETTER_AUTH_SECRET` (no extra Fly secret) and sets a
normal session cookie. Hermetic E2E exposes the same route but sets the fake `ghostwriter-e2e`
session cookie. Disable seed + route with `GHOSTWRITER_DEMO_SEED=0`. See ADR 0005 demo exception.

Optional Fly secrets (or local env) seed BYOK provider keys for the demo account on boot — same
keys you may use in `apps/backend/.env.e2e.local`, but with the `DEMO_SEED` prefix (hermetic E2E
keeps `E2E_SEED_*`):

- `GHOSTWRITER_DEMO_SEED_OPENAI_KEY`
- `GHOSTWRITER_DEMO_SEED_ANTHROPIC_KEY`
- `GHOSTWRITER_DEMO_SEED_GOOGLE_KEY`

Never commit or log these values. Boot logs provider ids only. If KEK encryption is unavailable or
provider calls are disabled, seeding is skipped without failing startup.

**Production (2026-08-02):** private bucket `ghostwriter-capture`, public bucket
`ghostwriter-public-media` + custom domain `https://media.ghost-writer.studio`, demo portrait
fixtures synced remote, Fly secrets set (`R2_*`, public media, `GHOSTWRITER_PROVIDER_KEK_V1`,
demo BYOK seeds). Boot confirmed demo BYOK seed with encryption available. See ADR 0017.

Prefer CLI OAuth for bucket/domain/sync (no Cloudflare API token for Wrangler). Fly’s Node
backend needs R2 **S3** access keys (Wrangler OAuth cannot mint those):

```bash
wrangler login && fly auth login
./scripts/public-media/provision-public-bucket.sh   # idempotent
./scripts/public-media/sync-demo-character-visuals.sh   # uses --remote
# Store S3 keys as GitHub secrets (not the Pages CLOUDFLARE_API_TOKEN):
gh secret set R2_ACCESS_KEY_ID
gh secret set R2_SECRET_ACCESS_KEY
gh workflow run ops-fly-r2-secrets.yml -f generate_kek=true
```

Local alternative: `apps/backend/fly.env.example` → `.env.fly.local`, then
`./scripts/setup-fly-backend-secrets.sh --generate-kek --sync-public-media`. Orchestrator:
`./scripts/setup-production-media.sh`. Never print secret values. Public media must not be set
without private `R2_*` credentials (incomplete config soft-fails at boot).

### Capture media and private R2 (production provisioned)

ADR 0010 / ADR 0011 boundaries still hold. Private-object adapter, metadata, direct upload,
memory fake (hermetic E2E / CI), and Fly control routes are implemented. Production private R2
bucket and S3 credentials are provisioned (see above); Capture prose/Inbox remain usable when R2
is missing locally via the unavailable adapter.

- Private Cloudflare R2 stores Capture attachment bytes and applied book-cover PNGs
  (`projects/{projectId}/books/{bookId}/cover.png`). Fly holds `R2_ACCOUNT_ID`,
  `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, and `R2_BUCKET_NAME` (`ghostwriter-capture`),
  authorizes every object operation, and issues short-lived single-object URLs. Hermetic E2E uses
  a memory object-store fake (cover download returns a PNG data URI for display). Required CI uses
  the same memory fake.
- Writer provider keys (one envelope per account+provider) are encrypted in Lakebase under a
  versioned AES-GCM envelope. Root keys such as `GHOSTWRITER_PROVIDER_KEK_V1` live only as Fly
  secrets; they are distinct from an optional Ghostwriter-operated `OPENAI_API_KEY`. Migration
  `0020_steady_shooting_star` introduces `provider_credential_keys` with primary key
  `(account_id, provider)` (copied from legacy `provider_credentials`, which remains for
  rollback until an owner-profile cleanup can drop it).
  No LiteLLM or other gateway process is required for multi-provider BYOK (ADR 0012).
- Root-key rotation deploys an overlapping new version, rewraps or replaces safe envelopes, then
  retires the old key. Suspected compromise disables provider calls, deletes affected envelopes,
  requires writer key re-entry, and triggers notification.
- Pending uploads expire after 24 hours. Archived and exited-account attachments remain until an
  explicit purge workflow; operations and product copy must not claim account exit erased them.
- Logs, metrics, audits, errors, and exports never contain provider keys, raw Capture prose, or
  attachment bytes.

R2 uses the S3-compatible endpoint with pinned `aws4fetch` SigV4 signing. Browser PUTs bind the
exact `Content-Type`; finalize performs a server-signed bounded GET and hashes/detects actual bytes.
The private bucket CORS policy must list exact origins—R2 does not accept wildcard preview origins:

```json
[
  {
    "AllowedOrigins": [
      "https://ghost-writer.studio",
      "https://www.ghost-writer.studio",
      "http://localhost:8081",
      "http://localhost:8787"
    ],
    "AllowedMethods": ["PUT", "GET", "HEAD"],
    "AllowedHeaders": ["Content-Type"],
    "ExposeHeaders": ["ETag"],
    "MaxAgeSeconds": 3600
  }
]
```

Add each stable branch-preview origin explicitly when media upload is required there; do not use
`https://*.ghostwriter-di2.pages.dev`. Missing R2 configuration selects a content-free unavailable
adapter: Capture prose/Inbox remain usable while media init/download returns
`ATTACHMENT_STORAGE_UNAVAILABLE`.

### Public character portrait media

Applied Cast character visuals and the Harry Potter demo portraits use a **separate public R2
bucket** with custom HTTPS domain `https://media.ghost-writer.studio` (ADR 0017). Capture
attachments and book covers stay on the private bucket.

Fly secrets (same R2 S3 account credentials as the private bucket):

- `GHOSTWRITER_PUBLIC_MEDIA_ORIGIN=https://media.ghost-writer.studio`
- `GHOSTWRITER_PUBLIC_R2_BUCKET_NAME=ghostwriter-public-media`

Private `R2_*` must also be set. Incomplete public-media config warns and disables public media at
boot instead of crashing. Without public media config, character visuals keep
`https://ghostwriter.character/...` locator URLs resolved via the download API.

Provision/sync: `scripts/public-media/README.md`. Demo seed re-puts portrait objects and rewrites
locator URLs to public HTTPS on boot when configured.

Validated locally on 2026-07-12 against a temporary migrated Lakebase branch: real Google consent,
durable account/profile bootstrap, project creation and reload, and sign-out with zero remaining
server sessions. The temporary branch and downloaded credential files were deleted afterward.
The three Fly auth secrets are staged for the normal feature release; no production deployment was
performed manually.

### Dev deploy — any local feature branch, on demand

```bash
./scripts/deploy-dev.sh
```

Builds the Expo web export and publishes it to Cloudflare Pages under the current branch
name. You get a stable preview URL per branch, e.g.
`https://feat-story-bible.ghostwriter-di2.pages.dev`. Re-running updates the same URL.
This is what "deploy a dev version" means; agents should run it when asked. Production remains
`https://ghost-writer.studio`.

### Production deploy — automatic on merge to main

`.github/workflows/deploy-web-production.yml` triggers on push to `main`, builds the web
export, and deploys it to the Pages production environment. No manual production deploys.

### CI — every PR and push to main

`.github/workflows/ci.yml` runs `typecheck`, `lint` and three test shards as parallel jobs (~2.5 min); the aggregate
`checks` job is the required check. Superseded PR runs are cancelled. There are no browser E2E
scripts (ADR 0020); see `docs/TESTING.md`. After each backend deploy and in the uptime job,
`scripts/smoke-prod.sh` checks health, demo sign-in and authenticated reads in production.

Storage and backend tests run against **PGlite** (in-process Postgres), so `pnpm verify` needs no
database or cloud credentials — CI and forks stay green without Databricks access.

## Database, migrations, and CI branches (ADR 0004)

The canonical store is a Databricks Lakebase Autoscaling project exposing standard Postgres.
Production data lives on the `production` branch; every PR gets its own copy-on-write branch.

### Migrations

Schema lives in `packages/storage/src/schema.ts`. Regenerate SQL after schema changes and apply it:

```bash
pnpm db:generate                 # writes packages/storage/drizzle/*.sql (commit these)
DATABASE_URL=postgres://… pnpm db:migrate
```

Migrations are checked into git, applied to each PR's Lakebase branch in CI, and applied to
`production` on deploy. They are forward-only.

The expanded writing branch adds migrations 0004–0006 for scene documents/revisions/leases,
variants, and relational Story Canvas state/history/preferences. PGlite migration and repository
contracts pass locally; these migrations remain unapplied to production until the normal PR branch
and merge-driven backend workflows run.

Writing-agent catalog work adds:

- **`0021`** — proposal `primaryTarget` for entity drafts (scene / story-knowledge / book /
  project), backfilling Capture-bound rows.
- **`0022`** — `project_catalog_playbook_overrides` for per-project writer steering on catalog
  agents (Settings → Playbooks).

Both migrate on the PR Lakebase branch in CI and on `production` via the backend deploy workflow
after merge. Confirm deploy logs after merge if Drafts or Playbooks look empty in production.

### Per-PR database branches

`.github/workflows/db-branch.yml` creates `pr-<number>` from `production` (with a TTL), migrates it,
and deletes it when the PR closes. It is driven by `scripts/lakebase.sh`, which wraps the Databricks
CLI:

```bash
# local, using the "ghostwriter" CLI profile
export DATABRICKS_PROFILE=ghostwriter
export LAKEBASE_PROJECT_ID=<project-id> LAKEBASE_USER=<pg-identity>
scripts/lakebase.sh create-branch pr-123 172800
scripts/lakebase.sh migrate pr-123
scripts/lakebase.sh delete-branch pr-123
```

### Backend deploy — automatic on merge to main

`.github/workflows/deploy-backend.yml` migrates `production` and deploys `apps/backend` to Fly.io.
Both the branch and deploy workflows no-op until secrets/variables are configured.

### Provisioned Lakebase resources (2026-07-11)

| Field | Value |
|---|---|
| Project | `projects/ghostwriter` (`LAKEBASE_PROJECT_ID=ghostwriter`) |
| Default branch | `production` (source for PR branches) |
| Endpoint | `primary` (read-write) |
| Region / PG | AWS `us-east-2`, Postgres 17 |
| Direct host | `ep-rough-king-d8jin912.database.us-east-2.cloud.databricks.com` (use this — see note) |
| Pooled host | `…-pooler…` — do **not** use: the pooler rejects OAuth-token SASL (Postgres `08P01`) |
| Deployed backend | `https://ghostwriter-backend.fly.dev` (`/health` ok; SP OAuth M2M verified) |
| Owner role | `tas9117@gmail.com` (`LAKEBASE_USER` for local runs via the `ghostwriter` profile) |

Validated end-to-end on 2026-07-11: a throwaway branch was created from `production`, migrated with
`scripts/lakebase.sh migrate`, and deleted.

### Declared production infrastructure (ADR 0019)

Desired state: `infra/prod.json` (names/settings only). Commands:

```bash
DATABRICKS_PROFILE=ghostwriter scripts/provision/prod.sh check   # read-only, exit 1 on drift
DATABRICKS_PROFILE=ghostwriter LAKEBASE_OWNER=<owner email> scripts/provision/prod.sh apply
```

`apply` creates a missing Lakebase project/SP role/ACL/grants and R2 buckets, never deletes, and
never writes secret values — use `scripts/setup-fly-backend-secrets.sh` /
`ops-fly-r2-secrets.yml` for those. If the Lakebase endpoint host changes, update `LAKEBASE_HOST`
in `apps/backend/fly.toml` and merge (deploy migrates from empty). `ops-drift-check.yml` runs the
check daily and opens/closes one `prod-drift` issue. **Account standing:** Databricks stays on its current (non-paid) plan by founder decision
(2026-12-12); provider loss is mitigated by backups and `ops-recover-prod.yml`, not prevented.

### Backups, uptime, and restore (ADR 0019)

- **Nightly backup** (`ops-db-backup.yml`, 07:23 UTC): `scripts/backup/lakebase-dump.sh` dumps
  schemas `public` + `drizzle` of the `production` branch as the CI service principal, encrypts
  with `age` to `BACKUP_AGE_RECIPIENT` (GitHub variable), and uploads to private R2 bucket
  `ghostwriter-backups` under `backups/lakebase/daily/` (30 kept) and `monthly/` (12 kept).
- **Decryption key**: Thomas's `~/.config/ghostwriter/backup-age.key`; also GitHub secret
  `BACKUP_AGE_IDENTITY` for the drill. Keep an offline copy (password manager). Losing every copy
  makes backups unreadable.
- **Restore drill** (`ops-restore-drill.yml`, 2nd of each month): restores the newest dump into a
  fresh database on a throwaway branch, checks tables/migrations, deletes the branch. The SP role
  needs `CREATEDB` (declared in `infra/prod.json`).
- **Uptime** (`ops-uptime.yml`, every 30 min): backend `/health` + web; two failures a minute apart
  open one `prod-down` issue; recovery closes it. Backup/drill failures open `prod-backup` /
  `prod-restore-drill` issues. GitHub pauses schedules after 60 days without repo activity.
- **Restore to production** (manual, destructive — confirm with Thomas first): download and decrypt
  the chosen dump (`age -d -i <key>`), stop the backend (`fly scale count 0`), create a new database
  or recreate the project via `scripts/provision/prod.sh apply`, `pg_restore --no-owner
  --no-privileges -d <db> dump`, then scale back to 1 and verify `/health` and the demo sign-in.

### One-click recovery

GitHub → Actions → **Ops — recover production** → Run workflow (or `gh workflow run
ops-recover-prod.yml`). It converges infra (`prod.sh apply`), restores the newest backup only if the
production database is empty, migrates, restarts Fly (or redeploys and opens a `fly.toml` PR if the
endpoint host changed), waits for `/health`, and runs the drift check. It never overwrites data. Use
it first for any outage; the manual restore steps above are the fallback.

### Lakebase project recreated (2026-12-12)

Production went down because `projects/ghostwriter` had disappeared from the Databricks workspace
(credential requests returned 404; the Fly machine hit its restart limit). Prior production data
was not recoverable. The founder chose to recreate it: same project id, PG 17, default branch
`production`, endpoint `primary`, new direct host above. The `ghostwriter-ci` service principal has
a non-superuser role with `CREATE` on the database and `ALL` on schema `public`, so the
deploy workflow migrates from empty **as the SP** and the SP owns the application tables (this
removes the earlier owner-profile migrate workaround). The demo seed rebuilds on boot.

### CI credential status (2026-07-11)

Provisioned and wired automatically:

- Service principal **`ghostwriter-ci`** — client id `a4622cb7-c206-4ace-a085-2b9ecdf98b37`.
  GitHub `LAKEBASE_USER` and Fly runtime both use this Postgres role. The SP OAuth client mints
  database credentials for CI/deploy.
- GitHub secrets `DATABRICKS_HOST`, `DATABRICKS_CLIENT_ID`; variables `LAKEBASE_PROJECT_ID`,
  `LAKEBASE_USER` (= SP client id), `LAKEBASE_ENDPOINT_ID`.
- Application tables and the Drizzle journal are founder-owned (`tas9117@gmail.com`). Postgres
  requires ownership for `ALTER TABLE … ADD COLUMN`, so owner-profile migrates
  (`DATABRICKS_PROFILE=ghostwriter-owner`, `LAKEBASE_USER=tas9117@gmail.com`) are needed when CI
  would otherwise hit `must be owner of table …`. Additive migrations for this PR were applied to
  `production` that way on 2026-07-25 so PR-branch CoW migrates as the SP are no-ops / CREATE-only.
  Prefer transferring table ownership to the SP long-term if Databricks admin allows it.

Provisioning is complete: `DATABRICKS_CLIENT_SECRET` and `FLY_API_TOKEN` are configured, the Fly
app is deployed, and the backend authenticates to Lakebase with the service principal. The current
Databricks service-principal secret was entered directly in local shell history during initial
provisioning; the founder accepted rotating it later. Rotation remains required security hygiene
but is not an auth-epic deployment blocker by founder direction.

### Backend database connection

The long-running backend uses service-principal OAuth (`DATABRICKS_CLIENT_ID`/`_SECRET`) and mints a
fresh Lakebase credential on demand via `POST /oidc/v1/token` → `POST /api/2.0/postgres/credentials`,
caching it until just before expiry (`packages/storage/src/lakebase.ts`). Local dev and CI migrations
still use a plain `DATABASE_URL` or `PG*` variables.

### Required GitHub configuration

Secrets: `DATABRICKS_HOST`, `DATABRICKS_CLIENT_ID`, `DATABRICKS_CLIENT_SECRET` (service principal),
`FLY_API_TOKEN`. Fly runtime secrets additionally include `BETTER_AUTH_SECRET`, `GOOGLE_CLIENT_ID`,
and `GOOGLE_CLIENT_SECRET`. Variables: `LAKEBASE_PROJECT_ID`, `LAKEBASE_USER`, and optionally
`LAKEBASE_ENDPOINT_ID` (default `primary`).

```bash
gh secret set DATABRICKS_HOST
gh secret set DATABRICKS_CLIENT_ID
gh secret set DATABRICKS_CLIENT_SECRET
gh secret set FLY_API_TOKEN
gh variable set LAKEBASE_PROJECT_ID
gh variable set LAKEBASE_USER
```

## Setup status

Completed 2026-07-11:

- Cloudflare Pages project created and Git-integrated Cloudflare builds disconnected. GitHub
  Actions is the sole deployment path.
- `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` configured as GitHub repository secrets
  (Pages / Wrangler deploy — not R2 S3 credentials).
- `R2_ACCESS_KEY_ID` and `R2_SECRET_ACCESS_KEY` GitHub secrets for Fly via
  `.github/workflows/ops-fly-r2-secrets.yml` (production media + KEK, 2026-08-02).
- `main` protected for all users: current `checks` CI status is required; force-pushes and
  branch deletion are disabled.

For another development machine:

```bash
npm i -g wrangler
wrangler login
```

To rotate a Cloudflare Pages credential:

```bash
gh secret set CLOUDFLARE_API_TOKEN
gh secret set CLOUDFLARE_ACCOUNT_ID
```

To rotate R2 S3 credentials used by Fly:

```bash
gh secret set R2_ACCESS_KEY_ID
gh secret set R2_SECRET_ACCESS_KEY
gh workflow run ops-fly-r2-secrets.yml -f generate_kek=false
```

## Command cheat sheet

| Ask the agent | It runs |
|---|---|
| "deploy a dev version" | `./scripts/deploy-dev.sh` |
| "verify the build" | `pnpm verify` |
| "generate a migration" | `pnpm db:generate` |
| "run migrations" | `pnpm db:migrate` (needs `DATABASE_URL` or `PG*`) |
| "branch the database" | `scripts/lakebase.sh create-branch <id> [ttl]` |
| "ship it" / "open a PR" | `git push -u origin HEAD && gh pr create` |
| "provision public media / R2" | `./scripts/public-media/provision-public-bucket.sh` then sync / `ops-fly-r2-secrets` |
| "release desktop build" (later) | tag push → Actions → GitHub Release |
| "push a mobile update" (later) | `eas update` |

## Story workflow Canvas foundations (implementation in progress)

Migration 0023 adds nullable explicit scope membership without backfilling legacy placements.
Existing geometry-only rows keep their prior behavior. Undo provenance is additive and historical
snapshots remain intact; ambiguous old Undo records require explicit history review. These local
changes have not been deployed. Apply migrations through the normal branch/CI workflow.

The opt-in capacity probe runs entirely in a disposable in-memory PGlite database:
`pnpm --filter @ghostwriter/storage exec tsx src/canvas-capacity-profile.ts`. It reports hardware,
payload and timings for 1,000 objects, 1,500 links, scoped geometry and 200 serialized writes.
It does not connect to production or establish network/browser frame performance.

For direct-browser acceptance using the same fixture, start the existing isolated backend with
`GHOSTWRITER_E2E=1 GHOSTWRITER_CANVAS_CAPACITY=1 PORT=8787 E2E_APP_ORIGIN=http://localhost:8081 pnpm --filter @ghostwriter/backend exec tsx src/e2e-server.ts`.
The opt-in Capacity novel has 201 Canvas revisions and belongs only to the hermetic writer.
It is discarded with the in-memory backend and never seeds the normal backend.

#### Story workflow migration 0025

`0025_even_radioactive_man.sql` adds nullable thread narrative JSONB to story knowledge.
Existing records remain NULL; no causal beats are inferred or backfilled. Normal project
CAS transactions persist the aggregate. Apply through the standard migration process;
local hermetic tests exercise empty/legacy migration and round-trip preservation.

#### Story workflow migration 0026

The personal Canvas preference migration adds independent CAS and a bounded scope-view
JSONB map to the existing preference row. Legacy x/y/zoom/selected-object values are
backfilled into the project scope; no historical child camera is inferred. Old clients keep
the legacy columns in sync. Empty/legacy migration, stale writes and account isolation are
covered by focused repository tests. This is UI return state, never canonical story content.


### Story-work assignment migration (ADR 0018)

Migration `0027_premium_randall.sql` adds assignment and attempt persistence. It stores
request keys/fingerprints and original/current artifact pointers independently of canonical story
metadata. Attempt source mode distinguishes submitted snapshots from explicitly refreshed revisions.
Generation, review and apply use transactional UOWs; provider network calls remain outside database
transactions. The migration has been checked from empty and prior local schemas; production follows
the existing migration/deployment workflow and has not been run for this epic.

Migration `0028_condemned_rogue.sql` adds paired nullable apply-request identity fields to
assignments. Legacy rows retain null values; the database rejects half-populated pairs. This
supports exact scene-apply replay across a lost response without creating another scene or revision.
Local migration, reload and immutable-CAS tests pass. The first-party scene apply workflow is
implemented locally; this migration has not been run against production.

Grounded continuity checks reuse migrations 0027/0028 and the existing JSON proposal/receipt
columns; no CP3 migration is added. Outline/structure work (CP4) likewise adds no migration beyond
`0028`: trusted `story-structure-proposal-v1` artifacts live in existing proposal/assignment JSON,
while canonical effects use project metadata, scene-document genesis initialization and optional
Canvas stores inside the same transactional patterns as scene apply.

**CP5a recovery (local)** adds no migration: cancel/mark-interrupted uses existing assignment,
attempt, and agent-run tables inside transactional recovery UOWs. **CP5b coordination** adds
checked-in migration `0029_material_rachel_grey.sql` after `0028`: `story_work_coordinations`
(parent orchestration row with immutable JSON step definitions, version, status, idempotency key,
fingerprint) and `story_work_coordination_step_bindings` (assignment FK, resolved dependency,
unique per coordination/step and per coordination/assignment). Project delete cascades;
bound assignments restrict delete. Hermetic PGlite and PR copy-on-write branches apply this
migration in CI; **production has not run it** and follows the normal merge/migrate workflow
when the epic ships. **CP5 (local, complete):** create/bind UOW, backend
`/story-work/coordinations`, client coordination UI, coherence review, recovery-replay regression
fix, hermetic browser full chain, and final `pnpm verify` (1,823 tests / 3 skipped) on
`feat/agent-story-workflow` (uncommitted atop `6cc0455`). Post-CP5 product gaps (applied-revision
dependency, multi-check API/UI, coordination cancel route) are documented deferrals before
production rollout. **CP6 (local, complete):** migration `0030_curly_korg.sql` after `0029` adds MCP
grant allowlist columns and story-work MCP origin FK/indexes; flag-gated `/local-mcp/v1/*` bridge;
hermetic stdio walkthrough and final `pnpm verify` (1,914 tests / 3 skipped) on uncommitted
`feat/agent-story-workflow` atop `6cc0455`. **Neither `0029` nor `0030` is production-deployed.**
**CP7** AC10 original-story browser acceptance is **in progress** (see
`plans/archive/2026-09-12-agent-story-workflow/cp7-original-story-acceptance.md`); epic not complete.
Local hermetic backend on `:8787` may hold the walkthrough project in in-memory PGlite — **restarting
the process clears that browser-visible state**; serve the latest static web export on `:8081` after
Reader pagination fixes before rechecking chapters in the browser.

The hermetic backend returns `story_check_findings_candidates_v1` and structure proposal
candidates only when `GHOSTWRITER_E2E=1`, seeds CP5a recovery fixtures without starting providers,
and still reports Providers: hermetic fake. Live-provider acceptance remains separately gated.
Provider calls stay outside database transactions; generation begin/completion, immutable review,
structure preview (read-only), recovery transitions, and atomic apply/replay use the same rollback
patterns as character, scene and check story work.

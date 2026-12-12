# 0019: Declared production infrastructure, drift detection, and recovery

- Status: accepted (implemented; first scheduled runs pending merge)
- Date: 2026-12-12
- Plan: `plans/archive/2026-12-12-prod-resilience/plan.html`
- Related: ADR 0002 (server-authoritative storage), ADR 0004 (Lakebase), ADR 0017 (R2 media)

## Context

On 2026-10-18 the Lakebase project `projects/ghostwriter` disappeared from Databricks with no
workspace-audited delete. Production was down ~8 weeks unnoticed and all data was lost. Recreating
it meant rediscovering hosts, roles, ACLs and grants from audit logs: production had been
hand-provisioned with personal credentials, with no declared desired state, drift detection,
backups, or alerting.

## Decision

- Production infrastructure is declared (names and settings only, never secret values) in
  `infra/prod.json`. `scripts/provision/prod.sh check|apply` compares and converges: Lakebase
  project/endpoint/SP role/project ACL/grants, `fly.toml` host consistency, Fly app + secret names +
  health, R2 buckets, public URLs, GitHub secret/variable names. `apply` only creates; it never
  deletes or writes secret values (existing setup scripts own those).
- The CI service principal has `CAN_MANAGE` on the Lakebase project, its own Postgres role with
  database `CREATE` and schema `public` privileges, and migrates from empty so it owns the tables.
- `ops-drift-check.yml` runs `check` daily and opens/closes a single `prod-drift` GitHub issue.
- An idempotent bash provisioner over the existing CLIs was chosen over Terraform: it matches the
  repo's CLI-driven ops, and Terraform providers for Lakebase (Beta) and Fly are less mature.
- Provider loss remains possible; encrypted nightly backups to R2 (a different vendor), an uptime
  alert, and a monthly restore drill bound the damage (RPO ≈ 24h). Dumps are `age`-encrypted in
  CI (public key only); the private key is held by Thomas and as a GitHub secret used solely by the
  drill. Alerts are GitHub issues (email), not a pager.

## Consequences

- Rebuilding production (minus data) is one command plus existing secret scripts.
- New prod resources must be added to `infra/prod.json` or the drift check will not see them.
- Account standing (paid plan, budget alert) is a human responsibility recorded in OPERATIONS.

#!/usr/bin/env bash
# Declared production provisioner. Desired state: infra/prod.json (names only, no secret values).
#
# Usage:
#   scripts/provision/prod.sh check   # read-only; exit 1 and list drift if reality differs
#   scripts/provision/prod.sh apply   # create what is missing (Lakebase project/role/ACL/grants,
#                                     # R2 buckets), then re-check. Never deletes; never writes
#                                     # secret values (prints the existing setup script to run).
#
# Auth: Databricks via DATABRICKS_PROFILE (local) or DATABRICKS_HOST/CLIENT_ID/SECRET (CI);
#       fly via `fly auth login` or FLY_API_TOKEN; wrangler via login or CLOUDFLARE_API_TOKEN;
#       gh via login (GitHub secret/variable checks are skipped when gh cannot list them).
# Set SKIP=github,cloudflare (comma list) to skip sections.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SPEC="$ROOT/infra/prod.json"
MODE="${1:-check}"
[[ "$MODE" == check || "$MODE" == apply ]] || { echo "usage: $0 check|apply" >&2; exit 2; }
SKIP=",${SKIP:-},"
DRIFT=()
ok() { echo "  ok    $*"; }
drift() { echo "  DRIFT $*"; DRIFT+=("$*"); }
spec() { node -e "const s=require('$SPEC');const v=$1;console.log(Array.isArray(v)?v.join('\n'):v)"; }
fly() { if command -v fly >/dev/null 2>&1; then command fly "$@"; else flyctl "$@"; fi; }
db() { if [[ -n "${DATABRICKS_PROFILE:-}" ]]; then databricks "$@" -p "$DATABRICKS_PROFILE"; else databricks "$@"; fi; }

PROJECT="$(spec s.lakebase.project)"; BRANCH="$(spec s.lakebase.branch)"; ENDPOINT="$(spec s.lakebase.endpoint)"
SP="$(spec s.lakebase.servicePrincipal)"; ROLE_ID="$(spec s.lakebase.servicePrincipalRoleId)"
PERM="$(spec s.lakebase.servicePrincipalProjectPermission)"; PGV="$(spec s.lakebase.pgVersion)"
DBNAME="$(spec s.lakebase.database)"
APP="$(spec s.fly.app)"; FLY_CONFIG="$ROOT/$(spec s.fly.config)"

lakebase() {
  echo "Lakebase ($PROJECT)"
  if ! db postgres get-project "projects/$PROJECT" -o json >/dev/null 2>&1; then
    if [[ "$MODE" == apply ]]; then
      echo "  apply create-project $PROJECT (pg $PGV)"
      db postgres create-project "$PROJECT" --json "{\"spec\":{\"pg_version\":$PGV,\"display_name\":\"$PROJECT\"}}" -o json >/dev/null || { drift "lakebase project create failed"; return; }
    else drift "lakebase project projects/$PROJECT missing"; return; fi
  fi
  ok "project projects/$PROJECT"

  local host
  host="$(db postgres get-endpoint "projects/$PROJECT/branches/$BRANCH/endpoints/$ENDPOINT" -o json 2>/dev/null | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{try{console.log(JSON.parse(d).status.hosts.host)}catch{}})')"
  if [[ -z "$host" ]]; then drift "endpoint $BRANCH/$ENDPOINT missing"; return; fi
  if grep -q "LAKEBASE_HOST = \"$host\"" "$FLY_CONFIG"; then ok "fly.toml LAKEBASE_HOST = $host"
  else drift "fly.toml LAKEBASE_HOST does not match endpoint host $host (update $FLY_CONFIG + docs/OPERATIONS.md, merge to deploy)"; fi

  local role_json
  if role_json="$(db postgres get-role "projects/$PROJECT/branches/$BRANCH/roles/$ROLE_ID" -o json 2>/dev/null)"; then
    ok "SP role $ROLE_ID"
    if grep -q '"createdb": *true' <<<"$role_json"; then ok "SP role CREATEDB (restore drill)"
    elif [[ "$MODE" == apply ]]; then
      db postgres update-role "projects/$PROJECT/branches/$BRANCH/roles/$ROLE_ID" spec.attributes.createdb \
        --json '{"spec":{"attributes":{"createdb":true}}}' >/dev/null && ok "SP CREATEDB set" || drift "SP CREATEDB update failed"
    else drift "SP role lacks CREATEDB"; fi
  elif [[ "$MODE" == apply ]]; then
    echo "  apply create-role $ROLE_ID"
    db postgres create-role "projects/$PROJECT/branches/$BRANCH" --role-id "$ROLE_ID" \
      --json "{\"spec\":{\"identity_type\":\"SERVICE_PRINCIPAL\",\"postgres_role\":\"$SP\",\"auth_method\":\"LAKEBASE_OAUTH_V1\",\"attributes\":{\"createdb\":true}}}" -o json >/dev/null \
      && ok "SP role $ROLE_ID created" || drift "SP role create failed"
    if [[ -n "${DATABRICKS_PROFILE:-}" ]]; then
      echo "  apply grants (as owner profile)"
      ( export LAKEBASE_PROJECT_ID="$PROJECT" LAKEBASE_USER="${LAKEBASE_OWNER:?set LAKEBASE_OWNER to the owner email for grants}"
        eval "$("$ROOT/scripts/lakebase.sh" env "$BRANCH")"
        psql -v ON_ERROR_STOP=1 -qc "GRANT CREATE ON DATABASE $DBNAME TO \"$SP\"; GRANT ALL ON SCHEMA public TO \"$SP\";" ) \
        && ok "SP grants" || drift "SP grants failed"
    fi
  else drift "SP role $ROLE_ID missing on $BRANCH"; fi

  local acl
  acl="$(db permissions get database-projects "$PROJECT" -o json 2>/dev/null)"
  if echo "$acl" | node -e "let d='';process.stdin.on('data',c=>d+=c).on('end',()=>{const a=JSON.parse(d).access_control_list||[];process.exit(a.some(e=>e.service_principal_name==='$SP'&&(e.all_permissions||[]).some(p=>p.permission_level==='$PERM'))?0:1)})"; then
    ok "SP $PERM on project"
  elif [[ "$MODE" == apply ]]; then
    db permissions update database-projects "$PROJECT" --json "{\"access_control_list\":[{\"service_principal_name\":\"$SP\",\"permission_level\":\"$PERM\"}]}" >/dev/null \
      && ok "SP $PERM granted" || drift "SP ACL update failed"
  else drift "SP lacks $PERM on project"; fi
}

fly_section() {
  echo "Fly ($APP)"
  local names
  if ! names="$(fly secrets list -a "$APP" --json 2>/dev/null | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>JSON.parse(d).forEach(s=>console.log(s.Name||s.name)))')"; then
    drift "fly app $APP unreachable (auth or app missing)"; return
  fi
  ok "app $APP"
  while read -r n; do
    grep -qx "$n" <<<"$names" && ok "secret $n" || drift "fly secret $n missing (run scripts/setup-fly-backend-secrets.sh)"
  done < <(spec s.fly.secrets)
  local url code; url="$(spec s.fly.healthUrl)"
  code="$(curl -s -m 60 -o /dev/null -w '%{http_code}' "$url")"
  [[ "$code" == 200 ]] && ok "health $url" || drift "health $url returned $code"
}

cloudflare() {
  echo "Cloudflare"
  # Prefer the R2 S3 API (account-scoped keys); the Pages API token cannot read R2.
  local have_s3=0 buckets=""
  if [[ -n "${R2_ACCESS_KEY_ID:-}" && -n "${R2_SECRET_ACCESS_KEY:-}" && -n "${R2_ACCOUNT_ID:-}" ]] && command -v aws >/dev/null; then
    have_s3=1
  elif ! buckets="$(wrangler r2 bucket list 2>/dev/null)"; then
    drift "cloudflare unreachable (set R2_* keys, run wrangler login, or set CLOUDFLARE_API_TOKEN)"; buckets=""
  else
    buckets="$(awk '/^name:/{print $2}' <<<"$buckets")"
  fi
  r2() { AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" AWS_DEFAULT_REGION=auto \
    aws s3api "$@" --endpoint-url "https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com"; }
  while read -r b; do
    if (( have_s3 )); then
      if r2 head-bucket --bucket "$b" >/dev/null 2>&1; then ok "r2 $b"
      elif [[ "$MODE" == apply ]]; then r2 create-bucket --bucket "$b" >/dev/null && ok "r2 $b created" || drift "r2 $b create failed"
      else drift "r2 bucket $b missing"; fi
    elif [[ -z "$buckets" ]]; then continue
    elif grep -qx "$b" <<<"$buckets"; then ok "r2 $b"
    elif [[ "$MODE" == apply ]]; then wrangler r2 bucket create "$b" >/dev/null && ok "r2 $b created" || drift "r2 $b create failed"
    else drift "r2 bucket $b missing"; fi
  done < <(spec s.cloudflare.r2Buckets)
  for k in webUrl publicMediaUrl; do
    local u c; u="$(spec "s.cloudflare.$k")"; c="$(curl -s -m 30 -o /dev/null -w '%{http_code}' "$u")"
    [[ "$c" =~ ^(200|301|302|403|404)$ ]] && ok "$u reachable ($c)" || drift "$u returned $c"
  done
}

github() {
  echo "GitHub"
  local s v
  if ! s="$(gh secret list 2>/dev/null | awk '{print $1}')" || [[ -z "$s" ]]; then echo "  skip  cannot list secrets with current gh auth"; return; fi
  v="$(gh variable list 2>/dev/null | awk '{print $1}')"
  while read -r n; do grep -qx "$n" <<<"$s" && ok "secret $n" || drift "github secret $n missing"; done < <(spec s.github.secrets)
  while read -r n; do grep -qx "$n" <<<"$v" && ok "variable $n" || drift "github variable $n missing"; done < <(spec s.github.variables)
}

for section in lakebase fly cloudflare github; do
  [[ "$SKIP" == *",$section,"* ]] && { echo "$section: skipped"; continue; }
  case "$section" in fly) fly_section ;; *) "$section" ;; esac
done

echo
if (( ${#DRIFT[@]} )); then
  echo "DRIFT (${#DRIFT[@]}):"; printf -- '- %s\n' "${DRIFT[@]}"; exit 1
fi
echo "No drift."

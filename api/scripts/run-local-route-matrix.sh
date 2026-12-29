#!/usr/bin/env bash
set -euo pipefail

mode="${1:-routes}"
case "$mode" in
  database|routes|node|worker) ;;
  *) echo 'Expected database, routes, node or worker' >&2; exit 2 ;;
esac
# Local test sessions never inherit provider endpoints or operator credentials.
unset PGHOST PGHOSTADDR PGPORT PGSERVICE PGSERVICEFILE PGDATABASE PGUSER PGPASSWORD PGPASSFILE PGOPTIONS DATABASE_URL
unset CLOUDFLARE_API_TOKEN CLOUDFLARE_API_KEY CLOUDFLARE_ACCOUNT_ID OPENAI_API_KEY
unset WORKOS_API_KEY WORKOS_CLIENT_ID WORKOS_WEBHOOK_SECRET WORKOS_ISSUER
export WRANGLER_SEND_METRICS=false CLOUDFLARE_LOAD_DEV_VARS_FROM_DOT_ENV=false

for command_name in initdb pg_ctl pg_isready createdb pg_dump pg_restore pg_basebackup; do
  command -v "$command_name" >/dev/null || {
    printf 'Missing required local PostgreSQL command: %s\n' "$command_name" >&2
    exit 1
  }
done

umask 077
workspace=$(mktemp -d "${TMPDIR:-/tmp}/refwatch-local-routes.XXXXXX")
data_directory="$workspace/postgres"
log_file="$workspace/postgres.log"
port=""

cleanup() {
  if [[ -d "$data_directory" ]]; then
    pg_ctl -D "$data_directory" -m immediate -w stop >/dev/null 2>&1 || true
  fi
  rm -rf "$workspace"
}
trap cleanup EXIT INT TERM

for _ in {1..20}; do
  candidate=$((49152 + RANDOM % 15000))
  if ! pg_isready -h 127.0.0.1 -p "$candidate" >/dev/null 2>&1; then
    port="$candidate"
    break
  fi
done
if [[ -z "$port" ]]; then
  printf 'Unable to reserve a loopback PostgreSQL port\n' >&2
  exit 1
fi

initdb -D "$data_directory" -U postgres -A trust --no-locale -E UTF8 >/dev/null
pg_ctl -D "$data_directory" -l "$log_file" \
  -o "-h 127.0.0.1 -p $port -F" -w start >/dev/null
createdb -h 127.0.0.1 -p "$port" -U postgres refwatch_local_routes

database_url="postgresql://postgres@127.0.0.1:${port}/refwatch_local_routes?sslmode=disable"
DATABASE_URL="$database_url" ./node_modules/.bin/drizzle-kit migrate --config drizzle.config.ts
REFWATCH_CONTRACT_HOST="$mode" REFWATCH_ALLOW_LOCAL_ROUTE_TESTS=1 \
REFWATCH_LOCAL_ROUTE_DATABASE_URL="$database_url" \
  ./node_modules/.bin/vitest run --config vitest.local-routes.config.ts

#!/usr/bin/env bash
# Starts the example's database on this machine, runs its reset and backup
# services, checks the result and removes everything again. Needs docker with
# compose v2.24 or later. Works with bash 3.2.
# The check functions are called by name through check().
# shellcheck disable=SC2329
set -u
set -o pipefail

EXAMPLE=$(cd "$(dirname "$0")/.." && pwd) || exit 1

PROJECT=backup-demo-test
DUMP=${PROJECT}_dump

if [ -n "$(docker ps -aq --filter "label=com.docker.compose.project=$PROJECT")$(
  docker volume ls -q --filter "name=^${PROJECT}_")" ]; then
  echo "A $PROJECT stack already exists; remove it before running this test." >&2
  exit 1
fi

TMP=$(mktemp -d) || exit 1

# The .env the services read is the one in the project directory.
compose() {
  docker compose -p "$PROJECT" --project-directory "$TMP" \
    -f "$EXAMPLE/deploy/compose.yml" -f "$EXAMPLE/tests/compose.local.yml" "$@"
}

cleanup() {
  compose --profile '*' down --volumes --remove-orphans --timeout 5 >/dev/null 2>&1
  rm -rf "$TMP"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

(umask 077 && printf 'POSTGRES_PASSWORD=%s\n' \
  "$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')" >"$TMP/.env") || exit 1

if ! compose up -d --wait --wait-timeout 120 >"$TMP/up.log" 2>&1; then
  cat "$TMP/up.log" >&2
  compose logs --tail 50 >&2
  exit 1
fi
BACKUP_DEMO_DB_HOST=$(docker inspect -f '{{.NetworkSettings.Networks.bridge.IPAddress}}' "$(compose ps -q db)") || exit 1
export BACKUP_DEMO_DB_HOST
IMAGE=$(compose config --images | head -n 1)

# run <service> [<docker compose run options>]
run() {
  local service=$1
  shift
  compose run --rm -T "$@" "$service" </dev/null >"$TMP/last" 2>&1
}

sql() {
  compose exec -T db psql -U demo -d demo -v ON_ERROR_STOP=1 -Atq -c "$1"
}

fingerprint() {
  local table
  for table in customers jobs; do
    sql "SELECT '$table', count(*), md5(string_agg(t::text, '' ORDER BY id)) FROM $table AS t" || return 1
  done
}

# A shell that reads the volume that would be uploaded.
in_dump() {
  docker run --rm --network none --label "com.docker.compose.project=$PROJECT" \
    -v "$DUMP:/v:ro" "$IMAGE" sh -c "$1"
}

FAILED=0
check() {
  local name=$1
  shift
  : >"$TMP/last"
  if "$@"; then
    echo "ok   $name"
  else
    echo "FAIL $name"
    tail -n 15 "$TMP/last" | sed 's/^/     | /' >&2
    FAILED=1
  fi
}

FIXTURES=""

no_network_created() {
  [ -z "$(docker network ls -q --filter "label=com.docker.compose.project=$PROJECT")" ]
}

reset_fills_empty_database() {
  run reset || return 1
  [ "$(sql 'SELECT count(*) FROM customers')" = 12 ] &&
    [ "$(sql 'SELECT count(*) FROM jobs')" = 28 ] || return 1
  FIXTURES=$(fingerprint)
}

emails_are_fictional() {
  [ -n "$FIXTURES" ] &&
    [ "$(sql "SELECT count(*) FROM customers WHERE email !~ '^[a-z.]+@example[.]com\$'")" = 0 ]
}

phones_are_fictional() {
  [ -n "$FIXTURES" ] &&
    [ "$(sql "SELECT count(*) FROM customers WHERE phone !~ '^555-01[0-9][0-9]\$'")" = 0 ]
}

reset_is_deterministic() {
  [ -n "$FIXTURES" ] || return 1
  # What a visitor might leave behind.
  sql "DELETE FROM jobs WHERE id < 5; UPDATE customers SET name = 'changed';
       INSERT INTO jobs VALUES (999, 1, 'x', 'x', 0, '2026-01-01')" || return 1
  run reset && [ "$(fingerprint)" = "$FIXTURES" ] || return 1
  run reset && [ "$(fingerprint)" = "$FIXTURES" ]
}

password_required() {
  ! run reset -e POSTGRES_PASSWORD=not-the-password &&
    grep -q 'password authentication failed' "$TMP/last"
}

backup_writes_dump() {
  run backup || return 1
  in_dump 'test -s /v/db.sql && test ! -e /v/db.sql.tmp &&
    grep -q "^CREATE TABLE public.customers " /v/db.sql &&
    grep -q "^CREATE TABLE public.jobs " /v/db.sql &&
    grep -q "@example.com" /v/db.sql' >>"$TMP/last" 2>&1
}

only_dump_volume_labelled() {
  [ "$(docker volume ls -q --filter "label=com.docker.compose.project=$PROJECT" \
    --filter label=fixwell.backup=true)" = "$DUMP" ]
}

# The server refuses a volume with nothing written in the last hour.
backup_writes_every_run() {
  docker run --rm --network none --label "com.docker.compose.project=$PROJECT" \
    -v "$DUMP:/v" "$IMAGE" touch -d '2000-01-01 00:00:00' /v/db.sql >"$TMP/last" 2>&1 || return 1
  run backup && [ -n "$(in_dump 'find /v/db.sql -mmin -5')" ]
}

failed_backup_keeps_dump() {
  local before
  before=$(in_dump 'sha256sum /v/db.sql') || return 1
  ! run backup -e POSTGRES_PASSWORD=not-the-password &&
    [ "$(in_dump 'sha256sum /v/db.sql')" = "$before" ]
}

check "no Docker network created" no_network_created
check "reset creates and fills the tables: 12 customers, 28 jobs" reset_fills_empty_database
check "every e-mail address ends in @example.com" emails_are_fictional
check "every phone number is 555-01xx" phones_are_fictional
check "reset restores the same data every time" reset_is_deterministic
check "the database asks for the password" password_required
check "backup writes a dump with both tables" backup_writes_dump
check "only the dump volume is labelled for backup" only_dump_volume_labelled
check "backup writes the dump again on every run" backup_writes_every_run
check "a failed backup exits non-zero and keeps the dump" failed_backup_keeps_dump

exit "$FAILED"

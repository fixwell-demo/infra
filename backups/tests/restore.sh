#!/usr/bin/env bash
# Backs up a seeded database with fixwell-backup, destroys it, restores it with
# fixwell-restore and compares. A local S3 server stands in for the real store.
# Needs docker with compose v2. Works with bash 3.2.
# The check functions are called by name through check().
# shellcheck disable=SC2329
set -u
set -o pipefail

BACKUPS=$(cd "$(dirname "$0")/.." && pwd) || exit 1

PROJECT=fixwell-backup-test
OTHER=$PROJECT-other
BIG=$PROJECT-big
DUMP=${PROJECT}_dump
PGDATA=${PROJECT}_pgdata
EMPTY=${PROJECT}_empty
STALE=${PROJECT}_stale
MARKER=marion.quillby@example.com

if [ -n "$(docker ps -aq --filter "label=com.docker.compose.project=$PROJECT")$(
  docker ps -aq --filter "label=fixwell.test=$PROJECT")$(
  docker volume ls -q --filter "name=^${PROJECT}_")" ]; then
  echo "A $PROJECT stack already exists; remove it before running this test." >&2
  exit 1
fi

TMP=$(mktemp -d) || exit 1
ROOT=$TMP/root
# A project's directory is named as its Compose project, as on the server.
STACK=$ROOT/$PROJECT/compose.yml
LOG=$TMP/log/backup-runs.jsonl
LOCK=$TMP/log/backup.lock
HOLDER=""
ENV_FILE=$TMP/restic.env

compose() {
  docker compose -f "$STACK" --profile '*' "$@"
}

cleanup() {
  local ids
  [ -z "$HOLDER" ] || kill "$HOLDER" 2>/dev/null
  ids=$(docker ps -aq --filter "label=fixwell.test=$PROJECT")
  # shellcheck disable=SC2086
  [ -z "$ids" ] || docker rm -f $ids >/dev/null 2>&1
  [ ! -f "$STACK" ] || compose down --volumes --remove-orphans --timeout 5 >/dev/null 2>&1
  # The restored volumes and the empty one are not part of the Compose file.
  ids=$(docker volume ls -q --filter "name=^${PROJECT}_")
  # shellcheck disable=SC2086
  [ -z "$ids" ] || docker volume rm $ids >/dev/null 2>&1
  rm -rf "$TMP"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

secret() {
  od -An -N24 -tx1 /dev/urandom | tr -d ' \n'
}

# Settings in the caller's environment would win over the test's own file.
unset RESTIC_REPOSITORY RESTIC_PASSWORD RESTIC_COMPRESSION AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY

PASSWORD=$(secret)
S3_KEY=$(secret)
mkdir -p "$ROOT/$PROJECT" "$ROOT/$OTHER" "$ROOT/plain" "$ROOT/backups" "$ROOT/traefik" \
  "$TMP/no-projects" "$TMP/shim" || exit 1
cp "$BACKUPS/tests/compose.yml" "$STACK" || exit 1
# A Compose file without a dump service, here the one that pins restic under the
# most confusing name it could get, must be passed over.
cp "$BACKUPS/compose.restic.yml" "$ROOT/plain/compose.yml" || exit 1
# Stands in for docker to make `restic backup` report unreadable files (status 3)
# after it has saved the snapshot.
FIXWELL_TEST_DOCKER=$(command -v docker) || exit 1
export FIXWELL_TEST_DOCKER
cat >"$TMP/shim/docker" <<'SHIM'
#!/bin/sh
"$FIXWELL_TEST_DOCKER" "$@"
status=$?
case " $* " in *" backup --json "*) exit 3 ;; esac
exit "$status"
SHIM
chmod +x "$TMP/shim/docker" || exit 1
(
  umask 077
  printf 'PG_PASSWORD=%s\nS3_ACCESS_KEY=fixwell-test\nS3_SECRET_KEY=%s\n' "$(secret)" "$S3_KEY" >"$ROOT/$PROJECT/.env"
  # Compression off: a string missing from the object store is then hidden by
  # encryption, not merely by zstd.
  cat >"$ENV_FILE" <<SETTINGS
RESTIC_REPOSITORY=s3:http://127.0.0.1:7070/fixwell-backups
RESTIC_PASSWORD=$PASSWORD
RESTIC_COMPRESSION=off
AWS_ACCESS_KEY_ID=fixwell-test
AWS_SECRET_ACCESS_KEY=$S3_KEY
SETTINGS
)
PG_PASSWORD=$(sed -n 's/^PG_PASSWORD=//p' "$ROOT/$PROJECT/.env")

# A second project, sorted after the first, to see that the run goes on past a failure.
image=$(compose config --images | grep -m 1 '^postgres:')
cat >"$ROOT/$OTHER/compose.yml" <<OTHER_STACK
name: $OTHER
services:
  backup:
    image: $image
    network_mode: none
    environment:
      STATUS: \${FIXWELL_TEST_OTHER_STATUS:-0}
    command: [sh, -c, 'echo other-project-dumped; exit \$\$STATUS']
OTHER_STACK
# The server's own directories: nothing in them may be run.
for name in backups traefik; do
  cat >"$ROOT/$name/compose.yml" <<RESERVED_STACK
name: $PROJECT-reserved
services:
  backup:
    image: $image
    network_mode: none
    command: [echo, reserved-directory-ran]
RESERVED_STACK
done

compose up -d --wait --wait-timeout 180 s3 postgres >"$TMP/up.log" 2>&1 || cat "$TMP/up.log" >&2
S3_ID=$(compose ps -q s3)
# The bucket exists beforehand, as it does in production; to this server a bucket
# is a directory. The repository inside it is left to fixwell-backup.
compose exec -T s3 mkdir /data/fixwell-backups >"$TMP/up.log" 2>&1 || cat "$TMP/up.log" >&2
# Without an S3 server the restic containers fail at once, and so do the checks.
NETNS="--network container:${S3_ID:-$PROJECT-no-s3} --label fixwell.test=$PROJECT"

export FIXWELL_BACKUP_ENV=$ENV_FILE
export FIXWELL_ROOT=$ROOT
export FIXWELL_BACKUP_LOG=$LOG
export FIXWELL_BACKUP_DOCKER_ARGS=$NETNS
# The server's default is a directory that only root can create.
export FIXWELL_BACKUP_PROJECT_LOCK_DIR=$TMP/locks
# Volumes that other stacks on this machine have labelled stay out of the test.
export FIXWELL_BACKUP_VOLUME_FILTER=label=fixwell.test=$PROJECT

# Runs a backup script, keeping its output for the assertions and for the report.
script() {
  local name=$1 status=0
  shift
  "$BACKUPS/$name" "$@" >"$TMP/stdout" 2>"$TMP/stderr" || status=$?
  cat "$TMP/stdout" "$TMP/stderr" >"$TMP/last"
  cat "$TMP/last" >>"$TMP/output"
  return "$status"
}

# restic as the operator would run it, to look at the repository.
restic() {
  local image
  image=$(docker compose -f "$BACKUPS/compose.restic.yml" config --images) || return 1
  # shellcheck disable=SC2086
  docker run --rm $NETNS --env-file "$ENV_FILE" ${RESTIC_DOCKER_ARGS:-} "$image" "$@"
}

# A shell in a throwaway container: in_volumes <docker run options> -- <command>
in_volumes() {
  local -a options=()
  while [ "$1" != -- ]; do
    options[${#options[@]}]=$1
    shift
  done
  shift
  docker run --rm --network none --label "fixwell.test=$PROJECT" "${options[@]}" "$image" bash -c "$1"
}

sql() {
  compose exec -T postgres psql -h 127.0.0.1 -U fixwell -d fixwell -v ON_ERROR_STOP=1 -Atq "$@"
}

fingerprint() {
  local table
  for table in customers jobs; do
    sql -c "SELECT '$table', count(*), md5(string_agg(t::text, '' ORDER BY id)) FROM $table AS t" || return 1
  done
}

# Owner, mode and size of everything in a volume, its root included, and the
# content of its files.
manifest() {
  in_volumes -v "$1:/v:ro" -- 'set -e; cd /v
    find . | sort | xargs stat -c "%n %u:%g %a %F"
    find . -type f | sort | xargs sha256sum'
}

last_log() {
  tail -n 1 "$LOG"
}

# The log line without the per-project part.
log_totals() {
  last_log | sed 's/,"projects":.*//'
}

log_number() {
  log_totals | sed -n "s/.*\"$1\":\([0-9]*\).*/\1/p"
}

log_string() {
  log_totals | sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p"
}

# project_field <project> <field>: from that project's object in the last line.
project_field() {
  last_log | grep -o "{\"project\":\"$1\",[^}]*}" |
    sed -n "s/.*\"$2\":\"\{0,1\}\([^\",}]*\).*/\1/p"
}

only_failed() {
  grep -q "\"failed_projects\":\[\"$1\"\]" <<<"$(last_log)"
}

snapshot_ids() {
  restic snapshots --json "$@" | grep -o '"short_id":"[0-9a-f]*"' | cut -d'"' -f4
}

tagged() {
  local ids
  ids=$(snapshot_ids --tag "$1") && grep -qx "$2" <<<"$ids"
}

log_lines() {
  wc -l <"$LOG" | tr -d ' '
}

# labelled_volume <name> [<compose project, or - for none>]
labelled_volume() {
  local -a owner=()
  [ "${2:-}" = - ] || owner=(--label "com.docker.compose.project=${2:-$PROJECT}")
  docker volume create --label fixwell.backup=true --label "fixwell.test=$PROJECT" \
    ${owner[@]+"${owner[@]}"} "$1" >/dev/null
}

volume_exists() {
  docker volume inspect "$1" >/dev/null 2>&1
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

# Most checks mean nothing without a good first backup: a refusal or a failure
# would then happen for the wrong reason.
BACKED_UP=0
FIRST_SNAPSHOT=""
FIRST_BYTES=0
RESTORED=""
COMPLETE=""
PARTIAL=""

seeded() {
  sql <"$BACKUPS/tests/seed.sql" >"$TMP/last" 2>&1 || return 1
  BEFORE=$(fingerprint) || return 1
  grep -q '^customers|80|' <<<"$BEFORE" && grep -q '^jobs|130|' <<<"$BEFORE"
}

backup_succeeds() {
  # Stands for the uploads a project keeps beside its database dump. Random, so
  # that a second backup is small only if unchanged data is not sent again.
  compose run --rm -T backup bash -c 'head -c 4194304 /dev/urandom >/dump/job-photos.bin' \
    </dev/null >"$TMP/last" 2>&1 || return 1
  script fixwell-backup || return 1
  ! grep -Eq '(dumping|dump failed:) (plain|backups|traefik)' "$TMP/last" || return 1
  ! grep -q 'reserved-directory-ran' "$TMP/last" || return 1
  [ "$(log_lines)" = 1 ] || return 1
  [ "$(log_string result)" = ok ] && [ "$(log_number volumes)" = 1 ] || return 1
  [ "$(log_number files)" -gt 0 ] || return 1
  [ "$(project_field "$PROJECT" result)" = ok ] && [ "$(project_field "$PROJECT" volumes)" = 1 ] || return 1
  FIRST_SNAPSHOT=$(project_field "$PROJECT" snapshot)
  FIRST_BYTES=$(log_number bytes_added)
  MANIFEST=$(manifest "$DUMP") || return 1
  [ -n "$FIRST_SNAPSHOT" ] && BACKED_UP=1
}

repository_encrypted() {
  [ "$BACKED_UP" = 1 ] || return 1
  in_volumes -v "$DUMP:/v:ro" -- "grep -rqaF '$MARKER' /v" || return 1
  # grep must run and find nothing (status 1) in a store that does hold objects.
  in_volumes -v "${PROJECT}_s3data:/v:ro" -- "
    [ \"\$(find /v -type f -size +1000k | wc -l)\" -gt 0 ] || exit 1
    grep -rqaF '$MARKER' /v; [ \$? = 1 ]"
}

wrong_password_refused() {
  local status=0
  [ "$BACKED_UP" = 1 ] && restic snapshots >"$TMP/last" 2>&1 || return 1
  RESTIC_DOCKER_ARGS="-e RESTIC_PASSWORD=not-the-password" restic snapshots >"$TMP/last" 2>&1 || status=$?
  # 12 is restic's "wrong password"; any other failure proves nothing.
  [ "$status" = 12 ]
}

existing_volume_refused() {
  local before after
  [ "$BACKED_UP" = 1 ] || return 1
  before=$(manifest "$DUMP") || return 1
  ! script fixwell-restore "$DUMP" --into "$DUMP" || return 1
  grep -q 'already exists' "$TMP/last" || return 1
  # The live database volume is no safer a target.
  ! script fixwell-restore "$DUMP" --into "$PGDATA" || return 1
  grep -q 'already exists' "$TMP/last" || return 1
  after=$(manifest "$DUMP") && [ "$before" = "$after" ]
}

unknown_volume_refused() {
  local into=${PROJECT}_never
  [ "$BACKED_UP" = 1 ] || return 1
  ! script fixwell-restore "${PROJECT}_no-such-volume" --into "$into" || return 1
  grep -q 'has no volume' "$TMP/last" && ! volume_exists "$into"
}

disaster() {
  [ "$BACKED_UP" = 1 ] || return 1
  compose rm --stop --force postgres >"$TMP/last" 2>&1 || return 1
  docker volume rm "$PGDATA" "$DUMP" >"$TMP/last" 2>&1 || return 1
  ! volume_exists "$PGDATA" && ! volume_exists "$DUMP"
}

restore_succeeds() {
  local name
  [ "$BACKED_UP" = 1 ] || return 1
  script fixwell-restore "$DUMP" || return 1
  name=$(tail -n 1 "$TMP/stdout")
  case $name in
    "$DUMP"-restored-[0-9]*) ;;
    *) return 1 ;;
  esac
  volume_exists "$name" && RESTORED=$name
}

data_identical() {
  local after
  [ -n "$RESTORED" ] || return 1
  [ "$(manifest "$RESTORED")" = "$MANIFEST" ] || return 1
  compose up -d --wait --wait-timeout 180 postgres >"$TMP/last" 2>&1 || return 1
  # The new database starts empty, so whatever it holds next came from the dump.
  [ "$(sql -c "SELECT count(*) FROM pg_tables WHERE schemaname = 'public'")" = 0 ] || return 1
  docker run --rm --network "container:$S3_ID" --label "fixwell.test=$PROJECT" \
    -e PGPASSWORD="$PG_PASSWORD" -v "$RESTORED:/dump:ro" "$image" \
    psql -h 127.0.0.1 -U fixwell -d fixwell -v ON_ERROR_STOP=1 -q -f /dump/db.sql >"$TMP/last" 2>&1 || return 1
  after=$(fingerprint) && [ "$after" = "$BEFORE" ]
}

second_backup_incremental() {
  local snapshot bytes ids
  [ -n "$RESTORED" ] || return 1
  # What an operator does next: put the restored files back where the project keeps them.
  compose run --rm -T -v "$RESTORED:/restored:ro" backup cp -p /restored/job-photos.bin /dump/ \
    </dev/null >"$TMP/last" 2>&1 || return 1
  script fixwell-backup || return 1
  snapshot=$(project_field "$PROJECT" snapshot)
  bytes=$(log_number bytes_added)
  [ -n "$snapshot" ] && [ "$snapshot" != "$FIRST_SNAPSHOT" ] || return 1
  echo "     bytes added: first $FIRST_BYTES, second $bytes"
  [ "$FIRST_BYTES" -gt 4000000 ] && [ "$bytes" -lt $((FIRST_BYTES / 10)) ] || return 1
  # Both are there: retention also keeps the oldest snapshot while a rule is not full.
  ids=$(snapshot_ids) && [ "$(wc -l <<<"$ids" | tr -d ' ')" = 2 ] || return 1
  grep -qx "$FIRST_SNAPSHOT" <<<"$ids" && grep -qx "$snapshot" <<<"$ids" || return 1
  restic check >"$TMP/last" 2>&1
}

# An old snapshot of a project's volume: plant <project> <volume> <time>
plant() {
  RESTIC_DOCKER_ARGS="--tmpfs /data/$2" restic backup --host fixwell --tag "project:$1" \
    --tag nightly --time "$3" "/data/$2" >"$TMP/last" 2>&1
}

retention_applied() {
  local month dry count before
  [ "$BACKED_UP" = 1 ] || return 1
  before=$(snapshot_ids | wc -l | tr -d ' ') || return 1
  # Old snapshots: one a month through 2025 and a second one on the last of those days.
  for month in 01 02 03 04 05 06 07 08 09 10 11 12 12; do
    plant "$PROJECT" "$DUMP" "2025-$month-01 03:00:00" || return 1
  done
  [ "$(snapshot_ids | wc -l | tr -d ' ')" = $((before + 13)) ] || return 1
  script fixwell-backup || return 1
  COMPLETE=$(project_field "$PROJECT" snapshot)
  # The newest of today and of the six newest old days; what the weekly and monthly
  # rules keep is among them.
  count=$(snapshot_ids | wc -l | tr -d ' ')
  [ "$count" = 7 ] || return 1
  dry=$(restic forget --dry-run --json --host fixwell --tag "nightly,project:$PROJECT" --group-by host \
    --keep-daily 7 --keep-weekly 4 --keep-monthly 3) || return 1
  grep -q '"keep":\[{' <<<"$dry" && ! grep -q '"remove":\[{' <<<"$dry"
}

failed_dump_is_a_failure() {
  local before
  [ "$BACKED_UP" = 1 ] || return 1
  before=$(snapshot_ids | wc -l | tr -d ' ') || return 1
  # Tells the snapshot of this run apart from the complete ones.
  compose run --rm -T backup bash -c 'echo partial >/dump/only-in-partial' \
    </dev/null >"$TMP/last" 2>&1 || return 1
  ! FIXWELL_TEST_DUMP_FAIL=1 script fixwell-backup || return 1
  grep -q 'dump failure requested' "$TMP/last" || return 1
  grep -q 'other-project-dumped' "$TMP/last" || return 1
  [ "$(log_string result)" = failed ] || return 1
  only_failed "$PROJECT" || return 1
  PARTIAL=$(project_field "$PROJECT" snapshot)
  compose run --rm -T backup rm /dump/only-in-partial </dev/null >"$TMP/last" 2>&1 || return 1
  # The rest is still backed up, and no earlier snapshot is given up for it.
  [ "$(snapshot_ids | wc -l | tr -d ' ')" = $((before + 1)) ] || return 1
  tagged partial "$PARTIAL" && ! tagged nightly "$PARTIAL"
}

default_restore_is_complete() {
  local default=${PROJECT}_default chosen=${PROJECT}_chosen
  [ -n "$PARTIAL" ] || return 1
  script fixwell-restore "$DUMP" --into "$default" || return 1
  in_volumes -v "$default:/v:ro" -- 'test -s /v/db.sql && test ! -e /v/only-in-partial' || return 1
  # Asked for by id, the partial snapshot is still there to take.
  script fixwell-restore "$DUMP" --snapshot "$PARTIAL" --into "$chosen" || return 1
  in_volumes -v "$chosen:/v:ro" -- 'test -e /v/only-in-partial'
}

retention_keeps_the_complete_one() {
  local complete partial
  [ -n "$COMPLETE" ] && [ -n "$PARTIAL" ] || return 1
  # Moved to one past day, the partial one an hour after the complete one. The
  # older snapshots are there, so neither is kept merely for being the oldest.
  restic rewrite --forget --new-time "2025-12-15 02:00:00" "$COMPLETE" >"$TMP/last" 2>&1 || return 1
  restic rewrite --forget --new-time "2025-12-15 03:00:00" "$PARTIAL" >"$TMP/last" 2>&1 || return 1
  complete=$(restic snapshots --compact | awk '/2025-12-15 02:00:00/ { print $1 }')
  partial=$(restic snapshots --compact | awk '/2025-12-15 03:00:00/ { print $1 }')
  [ -n "$complete" ] && [ -n "$partial" ] || return 1
  script fixwell-backup || return 1
  tagged nightly "$complete" && tagged partial "$partial"
}

restic_error_leaves_partial() {
  local before id
  [ "$BACKED_UP" = 1 ] || return 1
  before=$(snapshot_ids --tag nightly) || return 1
  ! PATH="$TMP/shim:$PATH" script fixwell-backup || return 1
  grep -q 'restic backup exited with status 3' "$TMP/last" || return 1
  [ "$(log_string result)" = failed ] || return 1
  id=$(project_field "$PROJECT" snapshot)
  tagged partial "$id" && [ "$(snapshot_ids --tag nightly)" = "$before" ]
}

empty_volume_is_a_failure() {
  local status=0
  [ "$BACKED_UP" = 1 ] || return 1
  labelled_volume "$EMPTY" || return 1
  script fixwell-backup || status=$?
  docker volume rm "$EMPTY" >/dev/null || return 1
  [ "$status" != 0 ] && grep -q "volume $EMPTY holds no data" "$TMP/last" &&
    [ "$(log_string result)" = failed ]
}

stale_volume_is_a_failure() {
  local status=0
  [ "$BACKED_UP" = 1 ] || return 1
  labelled_volume "$STALE" || return 1
  in_volumes -v "$STALE:/v" -- 'echo old >/v/db.sql && touch -d "2020-01-01 00:00:00" /v/db.sql' || return 1
  script fixwell-backup || status=$?
  docker volume rm "$STALE" >/dev/null || return 1
  [ "$status" != 0 ] && grep -q "volume $STALE holds no fresh data" "$TMP/last" &&
    [ "$(log_string result)" = failed ] &&
    tagged partial "$(project_field "$PROJECT" snapshot)"
}

second_run_refused() {
  local lines status=0 tries=0
  [ "$BACKED_UP" = 1 ] || return 1
  lines=$(log_lines)
  FIXWELL_TEST_DUMP_SECONDS=15 "$BACKUPS/fixwell-backup" >"$TMP/holder" 2>&1 &
  HOLDER=$!
  until [ -L "$LOCK" ] || [ "$tries" -ge 50 ]; do
    tries=$((tries + 1))
    sleep 0.2
  done
  script fixwell-backup || status=$?
  [ "$status" = 75 ] && grep -q 'another backup is running' "$TMP/last" || return 1
  [ "$(log_lines)" = "$lines" ] || return 1
  # The first run is not disturbed, and releases the lock.
  status=0
  wait "$HOLDER" || status=$?
  HOLDER=""
  cat "$TMP/holder" >>"$TMP/output"
  [ "$status" = 0 ] && [ "$(log_lines)" = $((lines + 1)) ] && [ ! -L "$LOCK" ] || return 1
  # A lock left by a run that no longer exists is taken over.
  ln -s 999999 "$LOCK" || return 1
  script fixwell-backup && [ ! -L "$LOCK" ]
}

dumped_at() {
  in_volumes -v "$DUMP:/v:ro" -- 'stat -c %y /v/db.sql'
}

# Demo is left alone and named, and the project after it is still dumped.
demo_not_dumped() {
  local before=$1
  grep -q 'other-project-dumped' "$TMP/last" || return 1
  ! grep -qx "dumping $PROJECT" "$TMP/last" || return 1
  [ "$(log_string result)" = failed ] || return 1
  only_failed "$PROJECT" || return 1
  [ "$(dumped_at)" = "$before" ] && tagged partial "$(project_field "$PROJECT" snapshot)"
}

unfinished_deploy_is_not_dumped() {
  local before status=0
  [ "$BACKED_UP" = 1 ] || return 1
  before=$(dumped_at) || return 1
  : >"$ROOT/$PROJECT/.deploying" || return 1
  script fixwell-backup || status=$?
  rm "$ROOT/$PROJECT/.deploying" || return 1
  [ "$status" != 0 ] && grep -q "$PROJECT: a deploy is unfinished" "$TMP/last" && demo_not_dumped "$before"
}

locked_project_is_not_dumped() {
  local before status=0
  [ "$BACKED_UP" = 1 ] || return 1
  before=$(dumped_at) || return 1
  # Held as fixwell-deploy holds it, on a descriptor of this shell.
  exec 8>"$FIXWELL_BACKUP_PROJECT_LOCK_DIR/$PROJECT.lock" && flock -n 8 || return 1
  FIXWELL_BACKUP_PROJECT_LOCK_WAIT_SECONDS=1 script fixwell-backup 8>&- || status=$?
  exec 8>&-
  [ "$status" != 0 ] && grep -q "$PROJECT: still locked" "$TMP/last" && demo_not_dumped "$before" || return 1
  # Released, it is dumped again.
  script fixwell-backup && grep -qx "dumping $PROJECT" "$TMP/last"
}

broken_project_holds_back_nobody() {
  local broken=${PROJECT}_broken restored=${PROJECT}_after planted theirs ids status=0 today
  [ "$BACKED_UP" = 1 ] || return 1
  labelled_volume "$broken" "$OTHER" || return 1
  in_volumes -v "$broken:/v" -- 'echo theirs >/v/db.sql' || return 1
  # One old snapshot of each, from earlier today: retention removes it, if it runs.
  today=$(date -u +%Y-%m-%d)
  plant "$PROJECT" "$DUMP" "$today 00:00:01" || return 1
  planted=$(restic snapshots --compact | awk -v d="$today" '$2 == d && $3 == "00:00:01" { print $1 }')
  plant "$OTHER" "$broken" "$today 00:00:02" || return 1
  theirs=$(restic snapshots --compact | awk -v d="$today" '$2 == d && $3 == "00:00:02" { print $1 }')
  [ -n "$planted" ] && [ -n "$theirs" ] || return 1
  in_volumes -v "$DUMP:/v" -- 'echo new >/v/since-the-break' || return 1

  FIXWELL_TEST_OTHER_STATUS=1 script fixwell-backup || status=$?
  [ "$status" != 0 ] && [ "$(log_string result)" = failed ] && only_failed "$OTHER" || return 1
  [ "$(project_field "$PROJECT" result)" = ok ] && [ "$(project_field "$OTHER" result)" = failed ] || return 1
  tagged nightly "$(project_field "$PROJECT" snapshot)" || return 1
  tagged partial "$(project_field "$OTHER" snapshot)" || return 1
  # Its retention ran; the broken project kept everything.
  ids=$(snapshot_ids) || return 1
  ! grep -qx "$planted" <<<"$ids" || return 1
  grep -qx "$theirs" <<<"$ids" || return 1
  script fixwell-restore "$DUMP" --into "$restored" || return 1
  in_volumes -v "$restored:/v:ro" -- 'test -s /v/since-the-break' || return 1
  docker volume rm "$broken" >/dev/null && in_volumes -v "$DUMP:/v" -- 'rm /v/since-the-break'
}

volume_outside_a_project_is_a_failure() {
  local loose=${PROJECT}_loose status=0
  [ "$BACKED_UP" = 1 ] || return 1
  labelled_volume "$loose" - || return 1
  in_volumes -v "$loose:/v" -- 'echo loose >/v/file' || return 1
  script fixwell-backup || status=$?
  docker volume rm "$loose" >/dev/null || return 1
  [ "$status" != 0 ] && grep -q "volume $loose belongs to no Compose project" "$TMP/last" &&
    only_failed "volume:$loose" && [ "$(project_field "$PROJECT" result)" = ok ]
}

oversized_volume_is_not_uploaded() {
  local big=${PROJECT}_big status=0
  [ "$BACKED_UP" = 1 ] || return 1
  labelled_volume "$big" "$BIG" || return 1
  # One byte over the limit of this run.
  in_volumes -v "$big:/v" -- 'head -c 8388609 /dev/zero >/v/file' || return 1
  FIXWELL_BACKUP_MAX_VOLUME_MB=8 script fixwell-backup || status=$?
  docker volume rm "$big" >/dev/null || return 1
  [ "$status" != 0 ] && grep -q "volume $big is larger than 8 MiB and was not uploaded" "$TMP/last" &&
    only_failed "$BIG" && [ "$(project_field "$BIG" volumes)" = 0 ] &&
    [ -z "$(snapshot_ids --tag "project:$BIG")" ] && [ "$(project_field "$PROJECT" result)" = ok ]
}

slow_dump_is_stopped() {
  local status=0 started=$SECONDS
  [ "$BACKED_UP" = 1 ] || return 1
  FIXWELL_BACKUP_DUMP_TIMEOUT_SECONDS=5 FIXWELL_TEST_DUMP_SECONDS=90 script fixwell-backup || status=$?
  [ "$status" != 0 ] && [ $((SECONDS - started)) -lt 60 ] || return 1
  grep -q "$PROJECT: the dump took longer than 5 seconds" "$TMP/last" && only_failed "$PROJECT" || return 1
  # The other project is still dumped, and no container of the run is left.
  grep -q 'other-project-dumped' "$TMP/last" || return 1
  [ -z "$(docker ps -aq --filter label=fixwell.backup.run \
    --filter "label=com.docker.compose.project=$PROJECT")" ] || return 1
  # Nothing still holds the project's lock.
  ! command -v flock >/dev/null || (
    exec 8>"$FIXWELL_BACKUP_PROJECT_LOCK_DIR/$PROJECT.lock" && flock -n 8
  )
}

nothing_is_a_failure() {
  [ "$BACKED_UP" = 1 ] || return 1
  docker volume rm "$DUMP" >"$TMP/last" 2>&1 && ! volume_exists "$DUMP" || return 1
  ! FIXWELL_ROOT=$TMP/no-projects script fixwell-backup || return 1
  grep -q 'nothing to back up' "$TMP/last" &&
    [ "$(log_string result)" = failed ] && [ "$(log_number volumes)" = 0 ]
}

no_secret_in_output() {
  [ "$BACKED_UP" = 1 ] && [ -s "$TMP/output" ] && [ -s "$LOG" ] || return 1
  ! grep -qF -e "$PASSWORD" -e "$S3_KEY" -e "$PG_PASSWORD" "$TMP/output" "$LOG"
}

check "seeded" seeded
check "backup succeeds" backup_succeeds
check "repository is encrypted" repository_encrypted
check "wrong password is refused" wrong_password_refused
check "restore refuses an existing volume" existing_volume_refused
check "restore of a volume that was never backed up fails" unknown_volume_refused
check "disaster: database and dump volumes are gone" disaster
check "restore succeeds" restore_succeeds
check "data is identical" data_identical
check "second backup is incremental" second_backup_incremental
check "retention is applied" retention_applied
check "failed dump is not a success" failed_dump_is_a_failure
check "default restore skips the partial snapshot" default_restore_is_complete
check "retention never prefers a partial snapshot" retention_keeps_the_complete_one
check "restic error leaves a partial snapshot" restic_error_leaves_partial
check "empty volume is not a success" empty_volume_is_a_failure
check "stale volume is not a success" stale_volume_is_a_failure
check "second run is refused while one is running" second_run_refused
check "a project with an unfinished deploy is not dumped" unfinished_deploy_is_not_dumped
if command -v flock >/dev/null; then
  check "a project locked by a deploy is not dumped" locked_project_is_not_dumped
else
  echo "skip a project locked by a deploy is not dumped (no flock here)"
fi
check "a slow dump is stopped and its container removed" slow_dump_is_stopped
check "a broken project does not hold back the others" broken_project_holds_back_nobody
check "a volume outside any project is a failure" volume_outside_a_project_is_a_failure
check "a volume over the size limit is not uploaded" oversized_volume_is_not_uploaded
check "nothing to back up is a failure" nothing_is_a_failure
check "no secret in output" no_secret_in_output

exit "$FAILED"

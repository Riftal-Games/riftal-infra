#!/usr/bin/env bash
# Self-test for run-migrations.sh, against a real, throwaway mysql:8
# container. Calls `docker` directly, the same way `.github/workflows/ci.yml`'s
# "Lint PHP plugins" step does, so it runs on the self-hosted CI runner and, on
# Nasir's Windows machine, under the WSL fallback engine:
#   wsl -d Ubuntu-26.04 -u runner --exec bash /mnt/c/.../migrations/selftest.sh
#
# OPS_IMAGE names an ops image (release-image.sh's). The runner then runs from
# that image's own tree, with the image's Ubuntu client, in place of the
# checkout's copy in mysql:8. The databases stay on mysql:8.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUNNER="$SCRIPT_DIR/run-migrations.sh"
RUNNER_IMAGE=mysql:8
RUNNER_MOUNT=(-v "$RUNNER:/run-migrations.sh:ro")
RUNNER_BIN=/run-migrations.sh
if [ -n "${OPS_IMAGE:-}" ]; then
  RUNNER_IMAGE="$OPS_IMAGE"
  RUNNER_MOUNT=()
  RUNNER_BIN=/opt/riftal/ops/migrations/run-migrations.sh
fi
FIXTURES="$SCRIPT_DIR/fixtures"
SUFFIX="$$-$(date +%s)"
CONTAINER="riftal_smoke_migrations_$SUFFIX"
FRESH="riftal_smoke_migrations_fresh_$SUFFIX"
NETWORK="riftal_smoke_migrations_net_$SUFFIX"

# Per run, so two runs sharing a host, as the self-hosted CI runners do,
# never read each other's logs.
LOGS="$(mktemp -d)"

# -v takes the anonymous volume the mysql:8 image declares with each container,
# which would otherwise outlive every run.
cleanup() {
  docker rm -f -v "$CONTAINER" "$FRESH" >/dev/null 2>&1 || true
  docker network rm "$NETWORK" >/dev/null 2>&1 || true
  rm -rf "$LOGS"
}
trap cleanup EXIT

# The README's Testing list is the reader's copy of the section titles, so it
# must name each one exactly and in run order. Checked before any container
# starts, so a drift fails in a second.
script_sections="$(sed -n 's/^[[:space:]]*section "\(.*\)"$/\1/p' "${BASH_SOURCE[0]}")"
readme_sections="$(sed -n '/^## Testing$/,/^## /s/^- //p' "$SCRIPT_DIR/README.md")"
if [ "$script_sections" != "$readme_sections" ]; then
  echo "::error::migrations/README.md's section list does not match selftest.sh's section titles"
  diff <(printf '%s\n' "$script_sections") <(printf '%s\n' "$readme_sections") \
    | sed 's/^</selftest.sh /; s/^>/README.md   /' || true
  exit 1
fi

docker network create "$NETWORK" >/dev/null

# Every container this script starts shares a host with other jobs and other
# lanes, and one without a limit can take the whole machine's RAM. mysql:8
# reaches ready and runs every section well inside these.
LIMITS=(-m 1g --cpus 1)

# The data folder is a tmpfs: no section restarts or replaces a server, and a
# first start writes and syncs the whole folder to disk otherwise.
start_mysql() {
  docker run -d --rm "${LIMITS[@]}" --tmpfs /var/lib/mysql --name "$1" --network "$NETWORK" --network-alias "$2" \
    -e MYSQL_ROOT_PASSWORD=selftest -e MYSQL_DATABASE=riftal_selftest \
    mysql:8 >/dev/null
}

wait_mysql() {
  echo "waiting for $1 to accept connections..."
  for _ in $(seq 1 60); do
    if docker exec "$1" mysqladmin ping -h 127.0.0.1 --silent >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  echo "$1 never became ready" >&2
  exit 1
}

start_mysql "$CONTAINER" mysql
wait_mysql "$CONTAINER"
docker exec "$CONTAINER" mysql -uroot -pselftest -e \
  'CREATE DATABASE IF NOT EXISTS riftal_selftest_bad' >/dev/null
docker exec "$CONTAINER" mysql -uroot -pselftest -e \
  'CREATE DATABASE IF NOT EXISTS riftal_selftest_race' >/dev/null
docker exec "$CONTAINER" mysql -uroot -pselftest -e \
  'CREATE DATABASE IF NOT EXISTS riftal_selftest_definer' >/dev/null
docker exec "$CONTAINER" mysql -uroot -pselftest -e \
  'CREATE DATABASE IF NOT EXISTS riftal_selftest_floor' >/dev/null

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=84
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }
# The closing summary lists these titles, so a new section cannot be left out of it.
SECTIONS=()
section() { SECTIONS+=("$1"); printf '\n== %s\n' "$1"; }

# Arguments after the first three go to docker run, for provisioning's env.
run_migrations() {
  local dir="$1" db="$2" lock="$3"
  shift 3
  docker run --rm "${LIMITS[@]}" --network "$NETWORK" \
    "${RUNNER_MOUNT[@]}" -v "$dir:/migrations:ro" \
    -e MYSQL_HOST="${HOST_ALIAS:-mysql}" -e MYSQL_USER=root -e MYSQL_PASSWORD=selftest \
    -e MYSQL_DATABASE="$db" -e MIGRATIONS_DIR=/migrations \
    -e MIGRATIONS_LOCK_NAME="$lock" "$@" \
    "$RUNNER_IMAGE" bash "$RUNNER_BIN"
}

query() {
  docker exec "$CONTAINER" mysql -uroot -pselftest -N -B "$1" -e "$2"
}

# Connects as a provisioned login over TCP, so it matches the '%' host part.
as_login() {
  docker exec -e MYSQL_PWD="$3" "${4:-$CONTAINER}" mysql -h 127.0.0.1 -u"$1" -N -B \
    riftal_selftest -e "$2"
}

GRANTS_ARGS=(-v "$FIXTURES/grants:/grants:ro" -e GRANTS_FILE=/grants/grants.sql)
PW_A=selftestPasswordFirst0000001
PW_B=selftestPasswordRotated00002
provision() {
  run_migrations "$FIXTURES/good" riftal_selftest "selftest-prov-$SUFFIX" \
    "${GRANTS_ARGS[@]}" "$@"
}

section "empty migrations directory is a no-op success"
if run_migrations "$FIXTURES/empty" riftal_selftest "selftest-empty-$SUFFIX" \
     >"$LOGS"/out-empty.log 2>&1; then
  pass "empty directory exits 0"
else
  fail "empty directory should exit 0"; cat "$LOGS"/out-empty.log
fi

section "applies pending migrations in order and records them"
if run_migrations "$FIXTURES/good" riftal_selftest "selftest-good-$SUFFIX" \
     >"$LOGS"/out-good.log 2>&1; then
  pass "good fixtures apply cleanly"
else
  fail "good fixtures should apply cleanly"; cat "$LOGS"/out-good.log
fi

count="$(query riftal_selftest 'SELECT COUNT(*) FROM widgets')"
applied_count="$(query riftal_selftest 'SELECT COUNT(*) FROM schema_migrations')"
if [ "$count" = "1" ] && [ "$applied_count" = "2" ]; then
  pass "seeded row present and both migrations recorded"
else
  fail "expected 1 widget row and 2 schema_migrations rows, got $count / $applied_count"
fi

section "second run with nothing new is a no-op success"
if run_migrations "$FIXTURES/good" riftal_selftest "selftest-good2-$SUFFIX" \
     >"$LOGS"/out-good2.log 2>&1 && grep -q 'nothing pending' "$LOGS"/out-good2.log; then
  pass "second run is a no-op and says so"
else
  fail "second run should exit 0 and report a no-op"; cat "$LOGS"/out-good2.log
fi

section "a broken migration halts loudly and is not recorded"
if run_migrations "$FIXTURES/bad" riftal_selftest_bad "selftest-bad-$SUFFIX" \
     >"$LOGS"/out-bad.log 2>&1; then
  fail "a broken migration should exit nonzero"; cat "$LOGS"/out-bad.log
else
  pass "broken migration exits nonzero"
fi

gadget_applied="$(query riftal_selftest_bad \
  "SELECT COUNT(*) FROM schema_migrations WHERE id='0001_create_gadgets.sql'")"
broken_applied="$(query riftal_selftest_bad \
  "SELECT COUNT(*) FROM schema_migrations WHERE id='0002_broken.sql'")"
if [ "$gadget_applied" = "1" ] && [ "$broken_applied" = "0" ]; then
  pass "the file before the break is recorded, the broken one is not"
else
  fail "expected gadgets recorded (1) and broken not recorded (0), got $gadget_applied / $broken_applied"
fi

section "two invocations racing the same lock name do not double-apply"
RACE_LOCK="selftest-race-$SUFFIX"
run_migrations "$FIXTURES/race" riftal_selftest_race "$RACE_LOCK" \
  >"$LOGS"/out-race-a.log 2>&1 &
race_pid_a=$!
run_migrations "$FIXTURES/race" riftal_selftest_race "$RACE_LOCK" \
  >"$LOGS"/out-race-b.log 2>&1 &
race_pid_b=$!

race_rc_a=0
if ! wait "$race_pid_a"; then race_rc_a=$?; fi
race_rc_b=0
if ! wait "$race_pid_b"; then race_rc_b=$?; fi

things_count="$(query riftal_selftest_race 'SELECT COUNT(*) FROM things')"
race_applied="$(query riftal_selftest_race \
  "SELECT COUNT(*) FROM schema_migrations WHERE id='0001_create_things.sql'")"
if [ "$race_rc_a" -eq 0 ] && [ "$race_rc_b" -eq 0 ] \
   && [ "$things_count" = "1" ] && [ "$race_applied" = "1" ]; then
  pass "the lock serialized the race: applied once, both invocations exited 0"
else
  fail "expected both racers to exit 0 and the migration applied exactly once, got exit $race_rc_a/$race_rc_b, things=$things_count, schema_migrations=$race_applied"
  cat "$LOGS"/out-race-a.log
  cat "$LOGS"/out-race-b.log
fi

section "a lock connection that dies early fails cleanly"
# A wrong password ends the lock session before GET_LOCK answers, so bash has
# reaped the coprocess and unset LOCKCONN by the time the exit trap runs.
dead_rc=0
run_migrations "$FIXTURES/good" riftal_selftest "selftest-dead-$SUFFIX" \
  -e MYSQL_PASSWORD=selftestWrongPassword >"$LOGS"/out-deadlock.log 2>&1 || dead_rc=$?
if [ "$dead_rc" -eq 1 ] \
   && grep -q 'lock connection closed before answering GET_LOCK' "$LOGS"/out-deadlock.log \
   && ! grep -q 'unbound variable' "$LOGS"/out-deadlock.log \
   && ! grep -q 'lost the migration lock' "$LOGS"/out-deadlock.log; then
  pass "a dead lock connection exits 1 with its own error and nothing from the trap"
else
  fail "expected exit 1, the GET_LOCK error, no unbound variable and no lost lock, got exit $dead_rc"
  cat "$LOGS"/out-deadlock.log
fi

section "a lock session that stops reading before GET_LOCK fails cleanly"
# --init keeps the runner off PID 1, where the kernel drops a SIGPIPE that has
# no handler, so an unguarded write here would end the run with 141.
LOCK_PIPE=(--init -v "$FIXTURES/lock-pipe:/lock-pipe:ro" -e BASH_ENV=/lock-pipe/fake-lock-pipe.bash)
pipe_start_rc=0
run_migrations "$FIXTURES/empty" riftal_selftest "selftest-pipe-start-$SUFFIX" \
  "${LOCK_PIPE[@]}" -e SELFTEST_LOCK_PIPE=at-start >"$LOGS"/out-pipe-start.log 2>&1 \
  || pipe_start_rc=$?
if [ "$pipe_start_rc" -eq 1 ] \
   && grep -q 'lock connection closed before answering GET_LOCK' "$LOGS"/out-pipe-start.log \
   && ! grep -q 'lost the migration lock' "$LOGS"/out-pipe-start.log; then
  pass "a lock pipe with no reader at GET_LOCK exits 1 with the GET_LOCK error"
else
  fail "expected exit 1, the GET_LOCK error and no lost lock, got exit $pipe_start_rc"
  cat "$LOGS"/out-pipe-start.log
fi

section "a run whose lock session dies mid-run fails"
lost_rc=0
run_migrations "$FIXTURES/lostlock" riftal_selftest_race selftest-lost-lock \
  >"$LOGS"/out-lostlock.log 2>&1 || lost_rc=$?
if [ "$lost_rc" -eq 1 ] \
   && grep -q "lost the migration lock 'selftest-lost-lock'" "$LOGS"/out-lostlock.log \
   && ! grep -q 'unbound variable' "$LOGS"/out-lostlock.log; then
  pass "a lock lost mid-run exits 1 and says the lock was lost"
else
  fail "expected exit 1 and a lost-lock error, got exit $lost_rc"
  cat "$LOGS"/out-lostlock.log
fi

section "a lock session that stops reading before RELEASE_LOCK fails"
pipe_release_rc=0
run_migrations "$FIXTURES/empty" riftal_selftest "selftest-pipe-release-$SUFFIX" \
  "${LOCK_PIPE[@]}" -e SELFTEST_LOCK_PIPE=after-lock >"$LOGS"/out-pipe-release.log 2>&1 \
  || pipe_release_rc=$?
if [ "$pipe_release_rc" -eq 1 ] \
   && grep -q "lost the migration lock 'selftest-pipe-release-$SUFFIX'" "$LOGS"/out-pipe-release.log; then
  pass "a lock pipe with no reader at RELEASE_LOCK exits 1 and says the lock was lost"
else
  fail "expected exit 1 and a lost-lock error, got exit $pipe_release_rc"
  cat "$LOGS"/out-pipe-release.log
fi

section "a lock held elsewhere times out naming its holder"
# A login of its own, so the user the runner names can only have come from
# the holder's processlist row and not from the runner's own root session.
query riftal_selftest \
  "CREATE USER 'lockholder'@'%' IDENTIFIED BY 'selftestLockHolder00000006'"
hold_lock() {
  docker exec -e MYSQL_PWD=selftestLockHolder00000006 "$CONTAINER" \
    mysql -h 127.0.0.1 -ulockholder -N -B \
    -e "SELECT GET_LOCK('$1', 0); SELECT SLEEP(120);" >/dev/null 2>&1 &
  holder_pid=$!
  holder_id=""
  for _ in $(seq 1 30); do
    holder_id="$(query riftal_selftest "SELECT IS_USED_LOCK('$1')")"
    [ "$holder_id" != "NULL" ] && break
    sleep 1
  done
}
release_lock() {
  query riftal_selftest "KILL $holder_id" 2>/dev/null || true
  wait "$holder_pid" 2>/dev/null || true
}
HELD_LOCK="selftest-held-$SUFFIX"
hold_lock "$HELD_LOCK"
held_rc=0
run_migrations "$FIXTURES/good" riftal_selftest "$HELD_LOCK" \
  -e MIGRATIONS_LOCK_TIMEOUT=1 >"$LOGS"/out-held.log 2>&1 || held_rc=$?
release_lock
if [ "$held_rc" -eq 1 ] && grep -q "could not acquire lock '$HELD_LOCK' within 1s" "$LOGS"/out-held.log \
   && ! grep -q 'lost the migration lock' "$LOGS"/out-held.log; then
  pass "a held lock exits 1 once the timeout passes"
else
  fail "expected exit 1, the lock timeout and no lost lock, got exit $held_rc"; cat "$LOGS"/out-held.log
fi
if grep -qE "held by connection $holder_id, user lockholder from host [^ ]+" "$LOGS"/out-held.log; then
  pass "the timeout names the holder's connection id, user and host"
else
  fail "expected the holder named as connection $holder_id, user lockholder and a host"
  cat "$LOGS"/out-held.log
fi
if ! grep -q "PROCESS" "$LOGS"/out-held.log; then
  pass "the timeout does not blame a missing PROCESS privilege"
else
  fail "expected no mention of PROCESS in the timeout"; cat "$LOGS"/out-held.log
fi
if ! grep -q "released after the timeout" "$LOGS"/out-held.log; then
  pass "the timeout does not claim the lock was released after it"
else
  fail "expected no claim that the lock was released after the timeout"
  cat "$LOGS"/out-held.log
fi

section "a lock failure says which read of its holder came back unusable"
# Holds a database grant and nothing global, so no PROCESS and no grant on
# performance_schema.
query riftal_selftest \
  "CREATE USER 'lockrunner'@'%' IDENTIFIED BY 'selftestLockRunner00000007'"
query riftal_selftest "GRANT ALL ON riftal_selftest.* TO 'lockrunner'@'%'"
UNREAD_LOCK="selftest-unread-$SUFFIX"
# Arguments after the first two go to docker run.
expect_lock_failure() {
  local name="$1" want="$2" rc=0
  shift 2
  run_migrations "$FIXTURES/good" riftal_selftest "$UNREAD_LOCK" \
    -e MIGRATIONS_LOCK_TIMEOUT=1 "$@" >"$LOGS/out-$name.log" 2>&1 || rc=$?
  if [ "$rc" -eq 1 ] && grep -qF -- "$want" "$LOGS/out-$name.log"; then
    pass "$name exits 1 saying: $want"
  else
    fail "$name: expected exit 1 and '$want', got exit $rc"
    cat "$LOGS/out-$name.log"
  fi
}
LOCK_READS=(-v "$FIXTURES/lock-reads:/lock-reads:ro" -e BASH_ENV=/lock-reads/fake-lock-reads.bash)
hold_lock "$UNREAD_LOCK"
expect_lock_failure getlock-null \
  "could not acquire lock '$UNREAD_LOCK': GET_LOCK returned NULL, which is an error and not a timeout" \
  "${LOCK_READS[@]}" -e SELFTEST_GET_LOCK=NULL
expect_lock_failure is-used-lock-null \
  "within 1s (GET_LOCK returned: 0), held by no session by the time IS_USED_LOCK was read" \
  "${LOCK_READS[@]}" -e SELFTEST_IS_USED_LOCK=NULL
expect_lock_failure is-used-lock-error \
  "within 1s (GET_LOCK returned: 0), held by unknown, IS_USED_LOCK could not be read" \
  "${LOCK_READS[@]}" -e SELFTEST_IS_USED_LOCK=error
expect_lock_failure processlist-error \
  "held by connection $holder_id, whose user and host could not be read: the performance_schema.processlist query failed" \
  "${LOCK_READS[@]}" -e SELFTEST_PROCESSLIST=error
# The processlist query itself succeeds for this login: the table is readable
# without a grant, and without PROCESS it hides every session but the login's
# own.
expect_lock_failure no-process-login \
  "held by connection $holder_id, whose user and host could not be read: its processlist row came back empty" \
  -e MYSQL_USER=lockrunner -e MYSQL_PASSWORD=selftestLockRunner00000007
release_lock

section "a lock timeout that is not a whole number is refused before connecting"
# The host resolves to nothing, so only a refusal made before the lock
# session connects can produce the expected message.
for timeout in 1.5 -1 '1 OR SLEEP(5)' abc; do
  timeout_rc=0
  run_migrations "$FIXTURES/good" riftal_selftest "selftest-timeout-$SUFFIX" \
    -e MYSQL_HOST=nowhere.invalid -e MIGRATIONS_LOCK_TIMEOUT="$timeout" \
    >"$LOGS"/out-timeout.log 2>&1 || timeout_rc=$?
  if [ "$timeout_rc" -eq 1 ] && grep -qxF \
       "MIGRATIONS_LOCK_TIMEOUT must be a whole number of seconds, got '$timeout'" \
       "$LOGS"/out-timeout.log; then
    pass "MIGRATIONS_LOCK_TIMEOUT='$timeout' exits 1 naming the variable"
  else
    fail "MIGRATIONS_LOCK_TIMEOUT='$timeout': expected exit 1 and a refusal naming it, got exit $timeout_rc"
    cat "$LOGS"/out-timeout.log
  fi
done

section "a lock name outside the safe character set is refused before connecting"
# 65 characters, one past the longest name MySQL accepts for a user lock.
long_name="$(printf 'a%.0s' $(seq 1 65))"
for name in "a'b" 'lock name' 'lock.name' "$long_name"; do
  name_rc=0
  run_migrations "$FIXTURES/good" riftal_selftest "$name" \
    -e MYSQL_HOST=nowhere.invalid \
    >"$LOGS"/out-lockname.log 2>&1 || name_rc=$?
  if [ "$name_rc" -eq 1 ] && grep -qxF \
       "MIGRATIONS_LOCK_NAME must be 1 to 64 characters from A-Z a-z 0-9 _ -, got '$name'" \
       "$LOGS"/out-lockname.log; then
    pass "MIGRATIONS_LOCK_NAME='$name' exits 1 naming the variable"
  else
    fail "MIGRATIONS_LOCK_NAME='$name': expected exit 1 and a refusal naming it, got exit $name_rc"
    cat "$LOGS"/out-lockname.log
  fi
done

section "a server below MySQL 8.0.30 is refused before anything is applied"
at_version() {
  run_migrations "$FIXTURES/good" riftal_selftest_floor "selftest-floor-$SUFFIX" \
    -v "$FIXTURES/version-floor:/version-floor:ro" \
    -e BASH_ENV=/version-floor/fake-version.bash -e SELFTEST_MYSQL_VERSION="$1"
}
below_rc=0
at_version 8.0.29-log >"$LOGS"/out-floor-below.log 2>&1 || below_rc=$?
floor_tables="$(query riftal_selftest_floor \
  "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='riftal_selftest_floor'")"
if [ "$below_rc" -eq 1 ] && [ "$floor_tables" = "0" ] \
   && grep -q 'MySQL 8.0.29-log is below the 8.0.30 floor' "$LOGS"/out-floor-below.log; then
  pass "8.0.29 exits 1, names the floor and creates no table"
else
  fail "expected 8.0.29 refused with no table created, got exit $below_rc, tables=$floor_tables"
  cat "$LOGS"/out-floor-below.log
fi
if at_version 8.0.30 >"$LOGS"/out-floor-at.log 2>&1; then
  pass "8.0.30, the floor itself, applies cleanly"
else
  fail "8.0.30 should pass the floor"; cat "$LOGS"/out-floor-at.log
fi
# A comparison that read only the patch number would refuse this one.
if at_version 8.1.0 >"$LOGS"/out-floor-above.log 2>&1; then
  pass "8.1.0 passes the floor"
else
  fail "8.1.0 should pass the floor"; cat "$LOGS"/out-floor-above.log
fi

section "a pending file sorting below the highest applied one is refused"
# Stands in for a database that ran its seeded file before the lower-numbered
# ones landed.
seed_order() {
  docker exec "$CONTAINER" mysql -uroot -pselftest -e "CREATE DATABASE $1" 2>/dev/null
  run_migrations "$FIXTURES/empty" "$1" "selftest-order-$SUFFIX" >/dev/null 2>&1
  query "$1" "INSERT INTO schema_migrations (id) VALUES ('$2')"
}
order_state() {
  query "$1" "SELECT CONCAT(GROUP_CONCAT(TABLE_NAME ORDER BY TABLE_NAME), ' ', (SELECT COUNT(*) FROM schema_migrations)) FROM information_schema.TABLES WHERE TABLE_SCHEMA='$1'"
}
seed_order riftal_selftest_order_low 0002_create_sprockets.sql
low_rc=0
run_migrations "$FIXTURES/order" riftal_selftest_order_low "selftest-order-$SUFFIX" \
  >"$LOGS"/out-order-low.log 2>&1 || low_rc=$?
if [ "$low_rc" -eq 1 ] && grep -q \
     'pending migration(s) 0001_create_cogs.sql sort below 0002_create_sprockets.sql' \
     "$LOGS"/out-order-low.log; then
  pass "a lower pending file exits 1 naming it and the highest applied"
else
  fail "expected exit 1 naming 0001_create_cogs.sql and 0002_create_sprockets.sql, got exit $low_rc"
  cat "$LOGS"/out-order-low.log
fi
low_state="$(order_state riftal_selftest_order_low)"
if [ "$low_state" = "schema_migrations 1" ]; then
  pass "the refusal applied nothing, not even the in-order 0003"
else
  fail "expected only schema_migrations with 1 row, got: $low_state"
fi
seed_order riftal_selftest_order_high 0001_create_cogs.sql
high_rc=0
run_migrations "$FIXTURES/order" riftal_selftest_order_high "selftest-order-$SUFFIX" \
  >"$LOGS"/out-order-high.log 2>&1 || high_rc=$?
high_state="$(order_state riftal_selftest_order_high)"
if [ "$high_rc" -eq 0 ] && [ "$high_state" = "gears,schema_migrations,sprockets 3" ]; then
  pass "pending files all above the highest applied one still apply"
else
  fail "expected exit 0 with sprockets and gears applied, got exit $high_rc, state: $high_state"
  cat "$LOGS"/out-order-high.log
fi

section "filename order is bytewise whatever locale the container carries"
in_locale() {
  run_migrations "$FIXTURES/collate" "$1" "selftest-collate-$SUFFIX" \
    -v "$FIXTURES/collate-locale:/collate-locale:ro" \
    -e BASH_ENV=/collate-locale/fake-locale-sort.bash -e LANG=en_US.UTF-8
}
docker exec "$CONTAINER" mysql -uroot -pselftest -e \
  'CREATE DATABASE riftal_selftest_collate' 2>/dev/null
collate_rc=0
in_locale riftal_selftest_collate >"$LOGS"/out-collate.log 2>&1 || collate_rc=$?
collate_order="$(grep '^applying ' "$LOGS"/out-collate.log | tr '\n' ' ')"
if [ "$collate_rc" -eq 0 ] \
   && [ "$collate_order" = "applying 0001_B_create_bolts.sql applying 0001_a_seed_bolts.sql " ]; then
  pass "under a case-folding locale, 0001_B still applies before 0001_a"
else
  fail "expected exit 0 applying 0001_B then 0001_a, got exit $collate_rc, order: $collate_order"
  cat "$LOGS"/out-collate.log
fi
seed_order riftal_selftest_collate_low 0001_a_seed_bolts.sql
collate_low_rc=0
in_locale riftal_selftest_collate_low >"$LOGS"/out-collate-low.log 2>&1 || collate_low_rc=$?
if [ "$collate_low_rc" -eq 1 ] && grep -q \
     'pending migration(s) 0001_B_create_bolts.sql sort below 0001_a_seed_bolts.sql' \
     "$LOGS"/out-collate-low.log; then
  pass "under a case-folding locale, a pending 0001_B below an applied 0001_a is refused"
else
  fail "expected exit 1 refusing 0001_B_create_bolts.sql, got exit $collate_low_rc"
  cat "$LOGS"/out-collate-low.log
fi

section "provisioning on an existing schema creates the login with its role"
if provision -e RIFTAL_DB_PASSWORD_MINES="$PW_A" >"$LOGS"/out-prov1.log 2>&1; then
  pass "first provisioning run exits 0"
else
  fail "first provisioning run should exit 0"; cat "$LOGS"/out-prov1.log
fi
seen="$(as_login mines 'SELECT CURRENT_ROLE(), COUNT(*) FROM widgets' "$PW_A" 2>&1 || true)"
if [ "$seen" = "$(printf '`riftal_role_mines`@`%%`\t1')" ]; then
  pass "mines logs in with its role active by default and reads widgets"
else
  fail "expected mines with riftal_role_mines to read 1 widget, got: $seen"
fi

section "a second provisioning run is idempotent"
if provision -e RIFTAL_DB_PASSWORD_MINES="$PW_A" >"$LOGS"/out-prov2.log 2>&1 \
   && [ "$(as_login mines 'SELECT 1' "$PW_A" 2>&1)" = "1" ]; then
  pass "second run exits 0 and the same password still logs in"
else
  fail "second run should exit 0 and leave the login usable"; cat "$LOGS"/out-prov2.log
fi

section "a changed password in the environment rotates the login"
provision -e RIFTAL_DB_PASSWORD_MINES="$PW_B" >"$LOGS"/out-prov3.log 2>&1 || true
if [ "$(as_login mines 'SELECT 1' "$PW_B" 2>&1)" = "1" ] \
   && ! as_login mines 'SELECT 1' "$PW_A" >/dev/null 2>&1; then
  pass "the new password logs in and the old one is refused"
else
  fail "rotation should admit only the new password"; cat "$LOGS"/out-prov3.log
fi

section "provisioning refuses bad input loudly and changes nothing"
if provision -e RIFTAL_DB_PASSWORD_MINES="selftestPassword'Quote00001" \
     >"$LOGS"/out-prov-quote.log 2>&1; then
  fail "a password with a quote should be refused"; cat "$LOGS"/out-prov-quote.log
else
  pass "a password with a quote is refused"
fi
if provision -e RIFTAL_DB_PASSWORD_MINES=selftestShort1 >"$LOGS"/out-prov-short.log 2>&1; then
  fail "a password under 24 characters should be refused"; cat "$LOGS"/out-prov-short.log
else
  pass "a password under 24 characters is refused"
fi
ghost_rc=0
provision -e RIFTAL_DB_PASSWORD_GHOST="$PW_A" >"$LOGS"/out-prov-ghost.log 2>&1 || ghost_rc=$?
ghosts="$(query riftal_selftest "SELECT COUNT(*) FROM mysql.user WHERE User='ghost'")"
if [ "$ghost_rc" -ne 0 ] && [ "$ghosts" = "0" ] \
   && grep -q 'riftal_role_ghost does not exist' "$LOGS"/out-prov-ghost.log; then
  pass "a login whose role does not exist is refused and not created"
else
  fail "expected a refusal naming riftal_role_ghost and no ghost user, got exit $ghost_rc, ghosts=$ghosts"
  cat "$LOGS"/out-prov-ghost.log
fi
if [ "$(as_login mines 'SELECT 1' "$PW_B" 2>&1)" = "1" ]; then
  pass "the refused runs left the rotated password in place"
else
  fail "a refused run changed the mines login"
fi

section "the feedback logins are skipped, not refused, when this release has no role for them"
feedback_rc=0
provision -e RIFTAL_DB_PASSWORD_FEEDBACK="$PW_A" -e RIFTAL_DB_PASSWORD_FEEDBACK_WORKER="$PW_A" \
  >"$LOGS"/out-prov-feedback.log 2>&1 || feedback_rc=$?
feedback_users="$(query riftal_selftest "SELECT COUNT(*) FROM mysql.user WHERE User IN ('feedback', 'feedback_worker')")"
if [ "$feedback_rc" -eq 0 ] && [ "$feedback_users" = "0" ] \
   && grep -q 'skipped login feedback: this release' "$LOGS"/out-prov-feedback.log \
   && grep -q 'skipped login feedback_worker: this release' "$LOGS"/out-prov-feedback.log; then
  pass "feedback and feedback_worker without roles are skipped by name and not created"
else
  fail "expected both feedback logins skipped and exit 0, got exit $feedback_rc, users=$feedback_users"
  cat "$LOGS"/out-prov-feedback.log
fi
feedback_ghost_rc=0
provision -e RIFTAL_DB_PASSWORD_FEEDBACK="$PW_A" -e RIFTAL_DB_PASSWORD_GHOST="$PW_A" \
  >"$LOGS"/out-prov-feedback-ghost.log 2>&1 || feedback_ghost_rc=$?
if [ "$feedback_ghost_rc" -ne 0 ] && grep -q 'riftal_role_ghost does not exist' "$LOGS"/out-prov-feedback-ghost.log; then
  pass "a login that is not one of the two is still refused beside a skipped feedback login"
else
  fail "expected a refusal naming riftal_role_ghost, got exit $feedback_ghost_rc"
  cat "$LOGS"/out-prov-feedback-ghost.log
fi
query riftal_selftest "CREATE USER 'riftal_role_feedback'@'%'"
feedback_decoy_rc=0
provision -e RIFTAL_DB_PASSWORD_FEEDBACK="$PW_A" >"$LOGS"/out-prov-feedback-decoy.log 2>&1 || feedback_decoy_rc=$?
feedback_users="$(query riftal_selftest "SELECT COUNT(*) FROM mysql.user WHERE User = 'feedback'")"
query riftal_selftest "DROP USER 'riftal_role_feedback'@'%'"
if [ "$feedback_decoy_rc" -ne 0 ] && [ "$feedback_users" = "0" ] \
   && grep -q 'riftal_role_feedback does not exist' "$LOGS"/out-prov-feedback-decoy.log; then
  pass "an account that merely carries the role's name is refused for a feedback login, not skipped"
else
  fail "expected a refusal for a plain account named riftal_role_feedback, got exit $feedback_decoy_rc, users=$feedback_users"
  cat "$LOGS"/out-prov-feedback-decoy.log
fi
query riftal_selftest "CREATE ROLE riftal_role_feedback"
provision -e RIFTAL_DB_PASSWORD_FEEDBACK="$PW_A" >"$LOGS"/out-prov-feedback-role.log 2>&1 || true
feedback_users="$(query riftal_selftest "SELECT COUNT(*) FROM mysql.user WHERE User = 'feedback' AND Host = '%'")"
query riftal_selftest "DROP USER IF EXISTS 'feedback'@'%'"
query riftal_selftest "DROP ROLE riftal_role_feedback"
if [ "$feedback_users" = "1" ] && grep -q 'provisioned login feedback with role riftal_role_feedback' "$LOGS"/out-prov-feedback-role.log; then
  pass "a feedback login whose role exists is provisioned"
else
  fail "expected the feedback login provisioned once its role exists, users=$feedback_users"
  cat "$LOGS"/out-prov-feedback-role.log
fi

section "a restore onto a fresh server, then the step, rebuilds the login"
start_mysql "$FRESH" fresh
wait_mysql "$FRESH"
docker exec "$CONTAINER" mysqldump -uroot -pselftest --single-transaction --routines \
  --triggers riftal_selftest 2>/dev/null \
  | docker exec -i "$FRESH" mysql -uroot -pselftest riftal_selftest 2>/dev/null
HOST_ALIAS=fresh provision -e RIFTAL_DB_PASSWORD_MINES="$PW_B" >"$LOGS"/out-prov-fresh.log 2>&1 \
  || true
if grep -q 'nothing pending' "$LOGS"/out-prov-fresh.log \
   && [ "$(as_login mines 'SELECT COUNT(*) FROM widgets' "$PW_B" "$FRESH" 2>&1)" = "1" ]; then
  pass "restored schema reapplies nothing, and mines logs in and reads widgets"
else
  fail "the step should rebuild role and login on a restored fresh server"
  cat "$LOGS"/out-prov-fresh.log
fi

section "a DEFINER procedure runs on its definer's privileges and survives a restore"
PW_T=selftestPasswordTally0000005
as_tally() {
  docker exec -e MYSQL_PWD="$PW_T" "${2:-$CONTAINER}" mysql -h 127.0.0.1 -utally -N -B \
    riftal_selftest_definer -e "$1"
}
provision_definer() {
  run_migrations "$FIXTURES/definer" riftal_selftest_definer "selftest-definer-$SUFFIX" \
    -v "$FIXTURES/definer-grants:/grants:ro" -e GRANTS_FILE=/grants/grants.sql \
    -e RIFTAL_DB_PASSWORD_TALLY="$PW_T"
}
definer_rc=0
provision_definer >"$LOGS"/out-prov-definer.log 2>&1 || definer_rc=$?
definer="$(query riftal_selftest_definer "SELECT CONCAT(DEFINER, ' ', SECURITY_TYPE) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='riftal_selftest_definer' AND ROUTINE_NAME='tallies_bump'")"
if [ "$definer_rc" -eq 0 ] && [ "$definer" = "root@% DEFINER" ]; then
  pass "the procedure's definer is the account the runner connected as"
else
  fail "expected exit 0 and definer 'root@% DEFINER', got exit $definer_rc, definer '$definer'"
  cat "$LOGS"/out-prov-definer.log
fi
if [ "$(as_tally 'CALL tallies_bump(); SELECT n FROM tallies' 2>&1)" = "1" ]; then
  pass "a login holding only EXECUTE calls the procedure and the row moves"
else
  fail "tally should call tallies_bump and read n=1"
fi
if as_tally 'UPDATE tallies SET n = 99' >/dev/null 2>&1; then
  fail "tally updated tallies directly, so the call did not prove the definer's privileges"
else
  pass "the same login is refused a direct UPDATE of that table"
fi

docker exec "$CONTAINER" mysqldump -uroot -pselftest --single-transaction --routines \
  --triggers riftal_selftest_definer 2>/dev/null >"$LOGS"/definer-dump.sql
docker exec "$CONTAINER" mysqldump -uroot -pselftest --single-transaction \
  riftal_selftest_definer 2>/dev/null >"$LOGS"/definer-dump-noroutines.sql
if grep -qF 'CREATE DEFINER=`root`@`%` PROCEDURE `tallies_bump`' "$LOGS"/definer-dump.sql \
   && ! grep -q 'PROCEDURE' "$LOGS"/definer-dump-noroutines.sql; then
  pass "a dump carries the procedure and its definer with --routines and not without"
else
  fail "expected the DEFINER clause with --routines and no PROCEDURE without"
fi

docker exec "$FRESH" mysql -uroot -pselftest -e \
  'CREATE DATABASE IF NOT EXISTS riftal_selftest_definer' 2>/dev/null
docker exec -i "$FRESH" mysql -uroot -pselftest riftal_selftest_definer \
  <"$LOGS"/definer-dump.sql 2>/dev/null
HOST_ALIAS=fresh provision_definer >"$LOGS"/out-prov-definer-fresh.log 2>&1 || true
if grep -q 'nothing pending' "$LOGS"/out-prov-definer-fresh.log \
   && [ "$(as_tally 'CALL tallies_bump(); SELECT n FROM tallies' "$FRESH" 2>&1)" = "2" ]; then
  pass "after a restore and the step, the login calls the restored procedure"
else
  fail "the restored procedure should be callable by tally once the step has run"
  cat "$LOGS"/out-prov-definer-fresh.log
fi

# Last use of FRESH: its root@'%' is gone after this.
docker exec "$FRESH" mysql -uroot -pselftest -e \
  "RENAME USER 'root'@'%' TO 'root_renamed'@'%'" 2>/dev/null
orphan="$(as_tally 'CALL tallies_bump()' "$FRESH" 2>&1 || true)"
if [[ "$orphan" == *"ERROR 1449"*"('root'@'%') does not exist"* ]]; then
  pass "a renamed definer makes every call fail with ERROR 1449"
else
  fail "expected ERROR 1449 naming 'root'@'%', got: $orphan"
fi

section "a migration failing after one that recreates a procedure still applies grants"
regrant_rc=0
run_migrations "$FIXTURES/regrant" riftal_selftest_definer "selftest-regrant-$SUFFIX" \
  -v "$FIXTURES/regrant-grants:/grants:ro" -e GRANTS_FILE=/grants/grants.sql \
  >"$LOGS"/out-regrant.log 2>&1 || regrant_rc=$?
regrant_applied="$(query riftal_selftest_definer \
  'SELECT GROUP_CONCAT(id ORDER BY id) FROM schema_migrations')"
if [ "$regrant_rc" -eq 1 ] \
   && grep -q 'migration 0003_broken.sql failed' "$LOGS"/out-regrant.log \
   && [ "$regrant_applied" = "0001_create_tallies.sql,0002_recreate_tallies_bump.sql" ]; then
  pass "the run exits 1 naming 0003, with 0002 recorded and 0003 not"
else
  fail "expected exit 1 naming 0003 with only 0001 and 0002 recorded, got exit $regrant_rc, applied: $regrant_applied"
  cat "$LOGS"/out-regrant.log
fi
# The dropped EXECUTE leaves the grant tables at once but lingers in the
# server's cached role privileges until they are reloaded, as a restart does.
query riftal_selftest_definer 'FLUSH PRIVILEGES'
regrant_call="$(as_tally 'CALL tallies_bump(); SELECT n FROM tallies' 2>&1 || true)"
if [ "$regrant_call" = "2" ]; then
  pass "tally still calls the recreated procedure after the failed run"
else
  fail "tally should call the recreated tallies_bump and read n=2, got: $regrant_call"
  cat "$LOGS"/out-regrant.log
fi

section "an empty or missing migrations directory still provisions"
PW_C=selftestPasswordEmptyDir0003
PW_D=selftestPasswordNoDir0000004
run_migrations "$FIXTURES/empty" riftal_selftest "selftest-prov-empty-$SUFFIX" \
  "${GRANTS_ARGS[@]}" -e RIFTAL_DB_PASSWORD_MINES="$PW_C" >"$LOGS"/out-prov-empty.log 2>&1 || true
if [ "$(as_login mines 'SELECT COUNT(*) FROM widgets' "$PW_C" 2>&1)" = "1" ]; then
  pass "an empty directory still provisions mines with its role"
else
  fail "an empty directory should still provision mines"; cat "$LOGS"/out-prov-empty.log
fi
run_migrations "$FIXTURES/empty" riftal_selftest "selftest-prov-nodir-$SUFFIX" \
  "${GRANTS_ARGS[@]}" -e MIGRATIONS_DIR=/missing -e RIFTAL_DB_PASSWORD_MINES="$PW_D" \
  >"$LOGS"/out-prov-nodir.log 2>&1 || true
if grep -q 'no migrations directory at /missing' "$LOGS"/out-prov-nodir.log \
   && [ "$(as_login mines 'SELECT COUNT(*) FROM widgets' "$PW_D" 2>&1)" = "1" ]; then
  pass "a missing directory still provisions mines with its role"
else
  fail "a missing directory should still provision mines"; cat "$LOGS"/out-prov-nodir.log
fi

section "a run needing grants fails when the grants file is not a file"
if run_migrations "$FIXTURES/good" riftal_selftest "selftest-nogrants-$SUFFIX" \
     -v "$FIXTURES/empty:/grants.sql:ro" -e GRANTS_FILE=/grants.sql \
     >"$LOGS"/out-prov-nogrants-dir.log 2>&1; then
  fail "a GRANTS_FILE that is a directory should fail the run"; cat "$LOGS"/out-prov-nogrants-dir.log
else
  pass "a GRANTS_FILE that is a directory fails the run"
fi
if run_migrations "$FIXTURES/good" riftal_selftest "selftest-nogrants-$SUFFIX" \
     -e RIFTAL_DB_PASSWORD_MINES="$PW_A" >"$LOGS"/out-prov-nogrants-pw.log 2>&1 \
   || [ "$(as_login mines 'SELECT 1' "$PW_D" 2>&1)" != "1" ]; then
  fail "a login with no grants file should fail and change nothing"; cat "$LOGS"/out-prov-nogrants-pw.log
else
  pass "a login with no grants file fails and leaves the password in place"
fi

section "a plain login named like a role does not pass as the role"
query riftal_selftest \
  "CREATE USER 'riftal_role_decoy'@'%' IDENTIFIED BY 'selftestDecoyPassword0000'"
decoy_rc=0
provision -e RIFTAL_DB_PASSWORD_DECOY="$PW_A" >"$LOGS"/out-prov-decoy.log 2>&1 || decoy_rc=$?
decoys="$(query riftal_selftest "SELECT COUNT(*) FROM mysql.user WHERE User='decoy'")"
if [ "$decoy_rc" -ne 0 ] && [ "$decoys" = "0" ]; then
  pass "a login whose role name belongs to a plain login is refused"
else
  fail "expected decoy refused and not created, got exit $decoy_rc, decoys=$decoys"
  cat "$LOGS"/out-prov-decoy.log
fi

section "each half of the role check refuses on its own"
# Each decoy fails exactly one half of the check, so deleting either half
# admits one of them.
query riftal_selftest \
  "CREATE USER 'riftal_role_lockedpw'@'%' IDENTIFIED BY 'selftestDecoyPassword0000' ACCOUNT LOCK"
query riftal_selftest "CREATE USER 'riftal_role_openblank'@'%'"
for half in LOCKEDPW OPENBLANK; do
  login="${half,,}"
  half_rc=0
  provision -e "RIFTAL_DB_PASSWORD_$half=$PW_A" >"$LOGS/out-prov-half-$login.log" 2>&1 \
    || half_rc=$?
  halves="$(query riftal_selftest "SELECT COUNT(*) FROM mysql.user WHERE User='$login'")"
  if [ "$half_rc" -ne 0 ] && [ "$halves" = "0" ] \
     && grep -q "riftal_role_$login does not exist" "$LOGS/out-prov-half-$login.log"; then
    pass "a login whose role is riftal_role_$login is refused and not created"
  else
    fail "expected $login refused by the role check and not created, got exit $half_rc, users=$halves"
    cat "$LOGS/out-prov-half-$login.log"
  fi
done

section "the backup login needs no grants file, reads widgets, and is denied INSERT, UPDATE, DELETE, CREATE/ALTER/DROP TABLE, LOCK TABLES, CREATE EVENT, CREATE USER and GRANT"
PW_E=selftestPasswordBackup000005
run_migrations "$FIXTURES/good" riftal_selftest "selftest-prov-backup-$SUFFIX" \
  -e RIFTAL_DB_PASSWORD_BACKUP="$PW_E" >"$LOGS"/out-prov-backup.log 2>&1 || true
seen="$(as_login backup 'SELECT CURRENT_ROLE(), COUNT(*) FROM widgets' "$PW_E" 2>&1 || true)"
if [ "$seen" = "$(printf '`riftal_role_backup`@`%%`\t1')" ]; then
  pass "backup logs in with riftal_role_backup by default and reads widgets"
else
  fail "expected backup with riftal_role_backup to read 1 widget, got: $seen"
  cat "$LOGS"/out-prov-backup.log
fi
written=()
for stmt in "INSERT INTO widgets VALUES (2, 'x')" "UPDATE widgets SET name = 'x'" \
    "DELETE FROM widgets" "CREATE TABLE w2 (id INT)" "ALTER TABLE widgets ADD c INT" \
    "DROP TABLE widgets" "LOCK TABLES widgets WRITE" \
    "CREATE EVENT e ON SCHEDULE EVERY 1 DAY DO SELECT 1" \
    "CREATE USER 'x'@'%'" "GRANT SELECT ON widgets TO 'mines'@'%'"; do
  if as_login backup "$stmt" "$PW_E" >/dev/null 2>&1; then written+=("$stmt"); fi
done
if [ "${#written[@]}" -eq 0 ] \
   && [ "$(query riftal_selftest 'SELECT COUNT(*) FROM widgets')" = "1" ]; then
  pass "backup is denied INSERT, UPDATE, DELETE, CREATE/ALTER/DROP TABLE, LOCK TABLES, CREATE EVENT, CREATE USER and GRANT"
else
  fail "backup was allowed: ${written[*]-none, but widgets changed}"
fi
# mysqldump needs TRIGGER to see a trigger, and MySQL ties creating and
# dropping one to the same privilege. With the binlog on, as
# ../deploy/binlog-check.sh requires, MySQL refuses only CREATE TRIGGER to a
# login without SUPER. Each statement runs as its own client call, because a
# batch stops at its first error and would never reach the DROP. Every
# outcome is pinned, so a narrower or wider reach shows up here.
create_trg="CREATE TRIGGER selftest_backup_trg BEFORE INSERT ON widgets FOR EACH ROW SET @x = 1"
drop_trg="DROP TRIGGER selftest_backup_trg"
triggers_sql="SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA='riftal_selftest'"
if ! as_login backup "$create_trg" "$PW_E" >"$LOGS"/out-prov-backup-trg-binlog.log 2>&1 \
   && grep -q 'ERROR 1419' "$LOGS"/out-prov-backup-trg-binlog.log \
   && [ "$(query riftal_selftest "$triggers_sql")" = "0" ]; then
  pass "with the binlog on, backup cannot create a trigger"
else
  fail "expected backup's CREATE TRIGGER refused with ERROR 1419 and no trigger left"
  cat "$LOGS"/out-prov-backup-trg-binlog.log
fi
query riftal_selftest "$create_trg"
drop_rc=0
as_login backup "$drop_trg" "$PW_E" >"$LOGS"/out-prov-backup-trg-drop.log 2>&1 || drop_rc=$?
if [ "$drop_rc" -eq 0 ] && [ "$(query riftal_selftest "$triggers_sql")" = "0" ]; then
  pass "known, accepted exception: with the binlog on, backup drops a trigger root created"
else
  fail "expected backup to drop root's trigger with the binlog on, got exit $drop_rc"
  cat "$LOGS"/out-prov-backup-trg-drop.log
fi
query riftal_selftest "DROP TRIGGER IF EXISTS selftest_backup_trg"
query riftal_selftest 'SET GLOBAL log_bin_trust_function_creators = 1'
trigger_rc=0
as_login backup "$create_trg" "$PW_E" >"$LOGS"/out-prov-backup-trg-trust.log 2>&1 || trigger_rc=$?
query riftal_selftest 'SET GLOBAL log_bin_trust_function_creators = 0'
created="$(query riftal_selftest "$triggers_sql")"
query riftal_selftest "DROP TRIGGER IF EXISTS selftest_backup_trg"
if [ "$trigger_rc" -eq 0 ] && [ "$created" = "1" ]; then
  pass "with log_bin_trust_function_creators set, backup can create a trigger"
else
  fail "expected backup to create a trigger once the binlog guard is lifted, got exit $trigger_rc, triggers=$created"
  cat "$LOGS"/out-prov-backup-trg-trust.log
fi

section "the items, rares, welcome and effects logins hold only their own privileges and cannot read each other's tables"
PW_I=selftestPasswordItems0000008
PW_R=selftestPasswordRares0000009
PW_W=selftestPasswordWelcome00010
PW_F=selftestPasswordEffects00011
SCHEMA=riftal_selftest_logins
docker exec "$CONTAINER" mysql -uroot -pselftest -e "CREATE DATABASE $SCHEMA" 2>/dev/null

# $1 login, $2 password, $3 SQL.
in_logins() {
  docker exec -e MYSQL_PWD="$2" "$CONTAINER" mysql -h 127.0.0.1 -u"$1" -N -B "$SCHEMA" -e "$3"
}
# $1 login, $2 password, then each privilege as SHOW GRANTS spells it between
# GRANT and TO. Anything the login holds beyond these fails.
holds_only() {
  local login="$1" pw="$2" want got
  shift 2
  want="$({
    printf 'GRANT USAGE ON *.* TO `%s`@`%%`\n' "$login"
    printf "GRANT %s TO \`$login\`@\`%%\`\n" "$@"
    printf 'GRANT `riftal_role_%s`@`%%` TO `%s`@`%%`\n' "$login" "$login"
  } | sort)"
  got="$(in_logins "$login" "$pw" 'SHOW GRANTS' 2>&1 | sort)"
  if [ "$got" = "$want" ]; then
    pass "$login holds exactly the privileges its spec names"
  else
    fail "$login does not hold exactly its privileges"
    diff <(printf '%s\n' "$want") <(printf '%s\n' "$got") || true
  fi
}
# $1 login, $2 password, then the tables of other plugins. Only ERROR 1142, a
# refused privilege, counts as a refusal.
refused_reads() {
  local login="$1" pw="$2" table out bad=()
  shift 2
  for table in "$@"; do
    out="$(in_logins "$login" "$pw" "SELECT COUNT(*) FROM $table" 2>&1 || true)"
    [[ "$out" == *"ERROR 1142"* ]] || bad+=("$table: $out")
  done
  if [ "${#bad[@]}" -eq 0 ]; then
    pass "$login is refused a read of $*"
  else
    fail "$login was not refused: ${bad[*]}"
  fi
}

logins_rc=0
run_migrations "$FIXTURES/logins" "$SCHEMA" "selftest-prov-logins-$SUFFIX" \
  -v "$FIXTURES/logins-grants:/grants:ro" -e GRANTS_FILE=/grants/grants.sql \
  -e RIFTAL_DB_PASSWORD_ITEMS="$PW_I" -e RIFTAL_DB_PASSWORD_RARES="$PW_R" \
  -e RIFTAL_DB_PASSWORD_WELCOME="$PW_W" -e RIFTAL_DB_PASSWORD_EFFECTS="$PW_F" >"$LOGS"/out-prov-logins.log 2>&1 || logins_rc=$?
applied_ids="$(query "$SCHEMA" "SELECT GROUP_CONCAT(LEFT(id, 4) ORDER BY id) FROM schema_migrations")"
if [ "$logins_rc" -eq 0 ] && [ "$applied_ids" = "0001,0048,0049,0050,0051,0052,0053" ]; then
  pass "0048 to 0053 apply and the four logins are provisioned"
else
  fail "expected exit 0 with 0048 to 0053 applied, got exit $logins_rc, applied: $applied_ids"
  cat "$LOGS"/out-prov-logins.log
fi

on="ON \`$SCHEMA\`"
holds_only items "$PW_I" "SELECT, INSERT $on.\`item_registry\`"
holds_only rares "$PW_R" \
  "SELECT $on.\`rare_seeds\`" "SELECT $on.\`rare_caps\`" "SELECT $on.\`rare_ledger\`" \
  "EXECUTE ON PROCEDURE \`$SCHEMA\`.\`rare_seed_claim\`" \
  "EXECUTE ON PROCEDURE \`$SCHEMA\`.\`rare_break_claim\`" \
  "EXECUTE ON PROCEDURE \`$SCHEMA\`.\`rare_serial_move\`" \
  "EXECUTE ON PROCEDURE \`$SCHEMA\`.\`rare_seed_place\`" \
  "EXECUTE ON PROCEDURE \`$SCHEMA\`.\`rare_seed_lose\`" \
  "EXECUTE ON PROCEDURE \`$SCHEMA\`.\`rare_vial_fill\`"
holds_only welcome "$PW_W" "SELECT, INSERT, UPDATE (\`step\`) $on.\`account_onboarding\`"
holds_only effects "$PW_F" "SELECT, INSERT, UPDATE (\`seen\`) $on.\`account_text_seen\`"

seen="$(in_logins items "$PW_I" "INSERT IGNORE INTO item_registry (registry_version, ids_sha256, ids) VALUES (1, REPEAT('a', 64), 'riftal:x'); SELECT COUNT(*) FROM item_registry" 2>&1 || true)"
if [ "$seen" = "1" ]; then
  pass "items writes its registry row and reads it back"
else
  fail "items should write and read item_registry, got: $seen"
fi
seen="$(in_logins rares "$PW_R" "SET @o = NULL; CALL rare_serial_move('none', 'live', 'burned', NULL, NULL, UUID(), @o); SELECT @o, (SELECT COUNT(*) FROM rare_seeds), (SELECT COUNT(*) FROM rare_caps), (SELECT COUNT(*) FROM rare_ledger)" 2>&1 || true)"
if [ "$seen" = "$(printf 'unknown_serial\t0\t0\t0')" ]; then
  pass "rares calls a procedure and reads its three tables"
else
  fail "rares should call rare_serial_move and read its tables, got: $seen"
fi
query "$SCHEMA" 'INSERT INTO accounts (id) VALUES (1)'
upsert="INSERT INTO account_onboarding (account_id, step) VALUES (1, %s) AS reached ON DUPLICATE KEY UPDATE step = GREATEST(account_onboarding.step, reached.step)"
seen="$(in_logins welcome "$PW_W" "$(printf "$upsert" 3); $(printf "$upsert" 2); SELECT step FROM account_onboarding" 2>&1 || true)"
if [ "$seen" = "3" ]; then
  pass "welcome inserts, updates and reads its onboarding row"
else
  fail "welcome should upsert account_onboarding and read step 3, got: $seen"
fi
query "$SCHEMA" 'INSERT INTO accounts (id) VALUES (2)'
seen="$(in_logins rares "$PW_R" "SET @o = NULL; CALL rare_vial_fill('s', 'riftal:soul_vial_filled', 1, 2, 24, 1, 1, 1, 0, @o); SELECT @o" 2>&1 || true)"
if [ "$seen" = "filled" ] && [ "$(query "$SCHEMA" 'SELECT COUNT(*) FROM rare_vial_fills')" = "1" ]; then
  pass "rares writes a vial fill through the procedure"
else
  fail "rares should fill a vial through rare_vial_fill, got: $seen"
fi
upsert="INSERT INTO account_text_seen (account_id, text_key, seen) VALUES (1, 'k', 1) ON DUPLICATE KEY UPDATE seen = LEAST(seen + 1, 255)"
seen="$(in_logins effects "$PW_F" "$upsert; $upsert; SELECT seen FROM account_text_seen" 2>&1 || true)"
if [ "$seen" = "2" ]; then
  pass "effects inserts, updates and reads its seen count"
else
  fail "effects should upsert account_text_seen and read 2, got: $seen"
fi

refused_reads items "$PW_I" accounts rare_seeds rare_caps rare_ledger account_onboarding rare_vial_fills account_text_seen
refused_reads rares "$PW_R" accounts item_registry account_onboarding rare_vial_fills account_text_seen
refused_reads welcome "$PW_W" accounts item_registry rare_seeds rare_caps rare_ledger rare_vial_fills account_text_seen
refused_reads effects "$PW_F" accounts item_registry rare_ledger account_onboarding rare_vial_fills

section "no provisioning run ever prints a password"
if grep -l -e "$PW_A" -e "$PW_B" -e "$PW_C" -e "$PW_D" -e "$PW_E" -e "$PW_T" -e 'Quote00001' -e selftestShort1 \
     -e "$PW_I" -e "$PW_R" -e "$PW_W" -e "$PW_F" "$LOGS"/out-prov*.log; then
  fail "a password appeared in the log files above"
else
  pass "no password in any provisioning log"
fi

printf '\n'
ran=$((PASSES + FAILURES))
if [ "$ran" -ne "$EXPECTED_ASSERTIONS" ]; then
  printf '%s of %s assertions ran, so one did not run and cannot have passed\n' \
    "$ran" "$EXPECTED_ASSERTIONS"
  exit 1
fi
if [ "$FAILURES" -ne 0 ]; then
  printf '%s self-test assertion(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all %s assertions passed across %s sections:\n' "$PASSES" "${#SECTIONS[@]}"
printf '  %s\n' "${SECTIONS[@]}"

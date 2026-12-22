#!/usr/bin/env bash
# Self-test for await in await.sh: harness.sh takes its success as "the server
# logged this", so a log that is missing, late, short or removed must never
# read as one that holds enough matches. Starts no container.
#
# AWAIT_LIB names another await.sh to load in place of this tree's, which is
# how a mutant is shown to go red here.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=SCRIPTDIR source=await.sh
. "${AWAIT_LIB:-$DIR/await.sh}"

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=9
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }

work="$(mktemp -d)"
writer=""
cleanup() {
  [ -z "$writer" ] || wait "$writer" || true
  rm -rf "$work"
}
trap cleanup EXIT

# $1 the case, $2 the wanted status, the rest await's arguments. Sets took.
expect() {
  local what="$1" want="$2" got=0 began=$SECONDS
  shift 2
  await "$@" || got=$?
  took=$((SECONDS - began))
  if [ "$got" = "$want" ]; then
    pass "$what: status $got"
  else
    fail "$what: wanted status $want, got $got"
  fi
}

# SECONDS can tick once during an instant return, so two ticks show a real wait.
log="$work/missing/server.log"
expect "a log that never appears fails" 1 'Done (' 1 3
if [ "$took" -ge 2 ]; then
  pass "it waited for that log before failing"
else
  fail "it gave up on the missing log at once"
fi

log="$work/late.log"
(sleep 1; printf 'Done (1.0s)!\n' >"$log") &
writer=$!
expect "a log that appears late, holding the line, succeeds" 0 'Done (' 1 20
if [ -s "$log" ]; then
  pass "it succeeded only after the line was written"
else
  fail "it succeeded before the log existed"
fi
wait "$writer"
writer=""

log="$work/empty.log"
: >"$log"
expect "an empty log fails" 1 'Done (' 1 1

log="$work/two.log"
printf 'level-drop: false\nother\nlevel-drop: true\n' >"$log"
expect "two matches satisfy a wait for two" 0 'level-drop: ' 2 1
expect "two matches do not satisfy a wait for three" 1 'level-drop: ' 3 1

log="$work/removed.log"
printf 'level-drop: false\n' >"$log"
(sleep 0.5; rm -f "$log") &
writer=$!
expect "a log removed during the wait fails" 1 'level-drop: ' 2 2
wait "$writer"
writer=""

if grep -qxF '. "$DIR/await.sh"' "$DIR/harness.sh" && ! grep -qE '^[[:space:]]*(function[[:space:]]+)?await[[:space:]]*\(\)' "$DIR/harness.sh"; then
  pass "harness.sh loads await.sh and defines no await of its own"
else
  fail "harness.sh does not run the await tested here"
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
printf 'all %s assertions passed: await succeeds only on matches it counted.\n' "$PASSES"

#!/usr/bin/env bash
# Self-test that RiftalNetherNetTimeout gives NetherNet a 30 s channel timeout
# and six unfinished negotiations per address, and changes nothing else
# (PocketMine-MP#289).
#
# ConfigureTest.php calls the configurator inside the pinned core image, and runs
# the library's own negotiator with the result: six clients of one address wait
# 29 s, all six open, and six more may then negotiate, so an open connection
# holds no place. A seventh is refused, and the timeout frees every place. Then the
# real core boots with the shipped plugin and StopProbe beside it, once with
# NetherNet and once with RakNet alone. The configurator runs on the NetherNet
# thread, where no other plugin can observe it, so a control shows that the
# thread reaches it: a copy whose configure() throws must put its message in the
# log and stop the boot. Three more controls mutate the configurator and
# ConfigureTest.php must reject each.
#
# Runs the pinned core image from ../../core-image.sha, present only on the
# self-hosted runners' Docker daemon. It publishes no port and keeps nothing:
# the data directory is the container's own anonymous volume, removed with it.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN="$DIR/../RiftalNetherNetTimeout.php"
. "$DIR/../../core-image.sh"
core_image || { printf 'the NetherNet channel timeout was never checked\n'; exit 1; }
IMAGE="$CORE_IMAGE"
ERRORS='CRITICAL|EMERGENCY|Exception|Stack trace|Fatal error'
APPLIED='NetherNet channel timeout 30.0 s, 6 unfinished negotiations per address'
THROWN='nethernet-timeout-selftest: configure ran'

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=14
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# $1 plugins directory name, $2 the RiftalNetherNetTimeout.php to load
stack() {
  mkdir -p "$work/$1"
  cp "$2" "$work/$1/RiftalNetherNetTimeout.php"
  cp "$DIR/StopProbe.php" "$DIR/ConfigureTest.php" "$work/$1/"
  chmod -R a+rX "$work/$1"
}
stack shipped "$PLUGIN"

# $1 plugins directory name, $2 the text of the plugin to replace, $3 what
# replaces it
mutant() {
  grep -qF "$2" "$PLUGIN" \
    || { printf '::error::RiftalNetherNetTimeout.php no longer holds the text the %s control replaces\n' "$1"; exit 1; }
  while IFS= read -r line; do
    printf '%s\n' "${line//"$2"/"$3"}"
  done <"$PLUGIN" >"$work/$1.php"
  cmp -s "$work/$1.php" "$PLUGIN" \
    && { printf '::error::the %s control did not change RiftalNetherNetTimeout.php\n' "$1"; exit 1; }
  stack "$1" "$work/$1.php"
}
mutant other-timeout 'CHANNEL_TIMEOUT = 30.0;' 'CHANNEL_TIMEOUT = 5.0;'
mutant other-limit 'MAX_NEGOTIATIONS_PER_ADDRESS = 6;' 'MAX_NEGOTIATIONS_PER_ADDRESS = 2;'
mutant dropped-field 'gatheringTimeout: $defaults->gatheringTimeout,' ''
mutant throwing 'configure(ServerConfiguration $defaults) : ServerConfiguration{' \
  "configure(ServerConfiguration \$defaults) : ServerConfiguration{ throw new \\InvalidArgumentException('$THROWN');"

# $1 plugins directory name; runs ConfigureTest.php against its plugin, leaving
# the output in $work/log and the exit status in $status
configure_test() {
  status=0
  timeout 120 docker run --rm -m 1g --cpus 1 -v "$work/$1:/plugins:ro" --entrypoint php \
    "$IMAGE" /plugins/ConfigureTest.php /plugins/RiftalNetherNetTimeout.php >"$work/log" 2>&1 || status=$?
  cat "$work/log"
}

# $1 plugins directory name, $2 transport.name
boot() {
  local name="riftal_selftest_nethernet_timeout_$$_$RANDOM"
  status=0
  timeout 180 docker run --rm --name "$name" -m 2g --cpus 2 -v "$work/$1:/boot-plugins:ro" \
      --entrypoint bash "$IMAGE" -c \
      'mkdir /tmp/roster && cp /boot-plugins/RiftalNetherNetTimeout.php /boot-plugins/StopProbe.php /tmp/roster/ &&
       cd /opt/pocketmine && exec php PocketMine-MP.phar --no-wizard --data=/data --plugins=/tmp/roster "$@"' \
      boot "--transport.name=$2" --auto-report.enabled=0 --auto-updater.enabled=0 --anonymous-statistics.enabled=0 --level-type=flat \
      >"$work/log" 2>&1 || status=$?
  if [ "$status" -eq 124 ]; then
    docker stop -t 60 "$name" >/dev/null 2>&1 || true
  fi
  grep -E 'RiftalNetherNetTimeout|NetherNet|Done \(' "$work/log" || tail -n 20 "$work/log"
  printf 'exit status %s\n' "$status"
}

logged() { grep -qF "$1" "$work/log"; }

printf '\n== the configurator returns 30.0 s, 6 per address and every other default\n'
configure_test shipped
{ [ "$status" -eq 0 ] && logged 'configure-test: PASS'; } \
  && pass "ConfigureTest.php passes" || fail "ConfigureTest.php exited $status"

for control in other-timeout:channelTimeout other-limit:maxNegotiationsPerAddress dropped-field:gatheringTimeout; do
  printf '\n== control: %s must fail ConfigureTest.php\n' "${control%:*}"
  configure_test "${control%:*}"
  { [ "$status" -eq 1 ] && logged "configure-test: FAIL: ${control#*:}"; } \
    && pass "control ${control%:*}: rejected, naming ${control#*:}" \
    || fail "control ${control%:*}: exited $status without naming ${control#*:}"
done

for transport in nethernet,raknet raknet; do
  printf '\n== boot with transport.name=%s\n' "$transport"
  boot shipped "$transport"
  ! grep -qE "$ERRORS" "$work/log" && pass "$transport: the server log has no error" \
    || fail "$transport: the server log has an error: $(grep -E "$ERRORS" "$work/log")"
  logged "$APPLIED" && pass "$transport: the plugin logs: $APPLIED" \
    || fail "$transport: the plugin never logged: $APPLIED"
  grep -qE 'Done \(' "$work/log" && pass "$transport: the server reaches Done" \
    || fail "$transport: the server never reached Done"
  [ "$status" -eq 0 ] && pass "$transport: the server stops cleanly" \
    || fail "$transport: the server exited $status"
done

printf '\n== control: the NetherNet thread runs the configurator\n'
boot throwing nethernet,raknet
logged "$APPLIED" && logged "$THROWN" \
  && pass "control throwing: the message configure() throws reaches the log" \
  || fail "control throwing: configure() never ran on the NetherNet thread"
! grep -qE 'Done \(' "$work/log" && pass "control throwing: the server does not reach Done" \
  || fail "control throwing: the server reached Done"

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
printf 'all %s assertions passed: NetherNet gets a 30 s channel timeout, 6 unfinished negotiations per address and keeps every other default.\n' "$PASSES"

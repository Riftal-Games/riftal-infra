#!/usr/bin/env bash
# Self-test for how the instances restart (riftal-infra#355): the restart
# policy and healthcheck in images/compose.yaml, boot-gate.sh and
# raknet-ping.php, and the main thread heartbeat the healthcheck reads beside
# the pong (riftal-infra#1106).
#
# The gate is driven with a stubbed clock, which is how the 120 s cases run
# in seconds. Then the policy compose resolves is run for real on
# php:8.3-cli-alpine: a start that fails at once has to be restarted and then
# parked Up, and one that exits 0, as a `stop` on stdin does, has to stay
# down. The ping runs against a stand-in server with heartbeats of chosen
# ages, then inside the pinned core image beside RiftalHeartbeat.php and
# HangProbe.php, which blocks the main thread while RakLib still answers.
# Needs docker, jq and the core image in ../../core-image.sha, as on the
# self-hosted CI runner. The core publishes no port.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE="$DIR/../../compose.yaml"
command -v jq >/dev/null || { printf '::error::jq is required\n'; exit 1; }
. "$DIR/../../core-image.sh"
core_image || { printf 'the heartbeat was never checked on the core\n'; exit 1; }

work="$(mktemp -d)"
SUFFIX="$$-$(date +%s)"
LOOP="riftal_smoke_355_loop_$SUFFIX"
STOPPED="riftal_smoke_355_stop_$SUFFIX"
CORE="riftal_smoke_1106_core_$SUFFIX"
HB=/tmp/riftal-main-thread-heartbeat
cleanup() {
  for c in "$LOOP" "$STOPPED"; do
    docker stop -t 5 "$c" >/dev/null 2>&1 || true
    docker rm -v "$c" >/dev/null 2>&1 || true
  done
  # HangProbe's stop is a clean shutdown; docker stop is only for a core that
  # does not answer it.
  if docker inspect "$CORE" >/dev/null 2>&1; then
    docker exec "$CORE" touch /tmp/hang-probe-stop >/dev/null 2>&1 || true
    timeout 60 docker wait "$CORE" >/dev/null 2>&1 || docker stop -t 60 "$CORE" >/dev/null 2>&1 || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT
printf 'MYSQL_ROOT_PASSWORD=x\nINSTANCE_ID=a\nINSTANCE_B_ID=b\n' > "$work/env"

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=30
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

model() { docker compose -f "$1" --env-file "$work/env" config --format json; }
edited() { sed "$1" "$COMPOSE" > "$work/compose.yaml"; model "$work/compose.yaml"; }
B='/^  instance-b:/,/^  backup:/'

printf '\n== every instance restarts on-failure, gated and healthchecked\n'
# PocketMine services that do not restart on bare on-failure, do not run the
# gate first, or are not healthchecked by the RakNet ping after a start period.
ungated() {
  jq -r '.services | to_entries[] | select(.value.image | test("pocketmine"))
    | select(.value.restart != "on-failure"
      or .value.command[0:2] != ["bash", "/plugins/restart/boot-gate.sh"]
      or .value.healthcheck.test != ["CMD", "php", "/plugins/restart/raknet-ping.php"]
      or (.value.healthcheck.start_period // "") == "")
    | .key' <<<"$1"
}
real="$(model "$COMPOSE")"
check "instance and instance-b are the services checked, and both hold" \
  '[ "$(jq -r ".services | to_entries[] | select(.value.image | test(\"pocketmine\")) | .key" \
    <<<"$real" | tr "\n" " ")" = "instance instance-b " ] && [ -z "$(ungated "$real")" ]'
check "a retry cap on instance is caught" \
  '[ "$(ungated "$(edited "0,/restart: on-failure/s//restart: on-failure:5/")")" = instance ]'
check "unless-stopped on instance-b is caught" \
  '[ "$(ungated "$(edited "${B}s/restart: on-failure/restart: unless-stopped/")")" = instance-b ]'
check "instance-b starting without the gate is caught" \
  '[ "$(ungated "$(edited "${B}s#/plugins/restart/boot-gate.sh#/plugins/other.sh#")")" = instance-b ]'
check "instance-b without the RakNet healthcheck is caught" \
  '[ "$(ungated "$(edited "${B}s/healthcheck: \*raknet-health/healthcheck: {test: [CMD, \"true\"]}/")")" = instance-b ]'
# Both instances load every plugin at the top of ./plugins and the release
# image loads its SCRIPTS, so the heartbeat runs wherever the ping does.
check "RiftalHeartbeat.php writes the file raknet-ping.php reads, at the top of ./plugins and in the release roster" \
  'grep -qF "public const PATH = \"$HB\";" "$DIR/../RiftalHeartbeat.php" &&
    grep -qxF "const HEARTBEAT = '"'"'$HB'"'"';" "$DIR/raknet-ping.php" &&
    grep -qE "^SCRIPTS=\(.* RiftalHeartbeat\.php\)" "$DIR/../../release/start-release.sh"'

printf '\n== boot-gate.sh against a stubbed clock\n'
mkdir -p "$work/bin"
printf '#!/bin/sh\necho "$FAKE_NOW"\n' > "$work/bin/date"
printf '#!/bin/sh\necho "P $*"\n' > "$work/bin/sleep"
chmod +x "$work/bin/date" "$work/bin/sleep"
gate() {
  local now="$1"
  shift
  PATH="$work/bin:$PATH" FAKE_NOW="$now" RIFTAL_BOOT_STARTS="$work/starts" \
    sh "$DIR/boot-gate.sh" "$@" > "$work/out"
}
# One container's starts at the given times from a clean writable layer.
# Prints B for each start that booted and P for each that parked.
runs() {
  local t
  rm -f "$work/starts"
  for t in "$@"; do
    gate "$t" echo B
    tail -n 1 "$work/out" | cut -c1
  done | tr -d '\n'
}
check "three starts inside a few seconds park the third" '[ "$(runs 0 5 10)" = BBP ]'
check "starts each 119 s apart still park" '[ "$(runs 0 119 238)" = BBP ]'
check "a crash after 120 s of uptime restarts, every time" '[ "$(runs 0 121 242 363 484)" = BBBBB ]'
check "one long gap among the last three starts boots" '[ "$(runs 0 5 125 130)" = BBBB ]'
check "a restart long after parking boots, then a fresh loop parks again" \
  '[ "$(runs 0 5 10 900 905 910)" = BBPBBP ]'
check "parking prints the one fixed line and sleeps forever" \
  'runs 0 5 >/dev/null && gate 10 echo B &&
    [ "$(cat "$work/out")" = "RIFTAL BOOT LOOP: 3 starts each under 120 s apart, PocketMine not started, container parked
P infinity" ]'
check "the command runs with its arguments intact" \
  'rm -f "$work/starts" && gate 0 printf "%s|" a "b c" && [ "$(cat "$work/out")" = "a|b c|" ]'
check "start times default to the writable layer, not /data or /plugins" \
  'grep -qx "starts=\"\${RIFTAL_BOOT_STARTS:-/tmp/riftal-boot-starts}\"" "$DIR/boot-gate.sh"'

printf '\n== the resolved policy under a real container runtime\n'
policy="$(jq -r '.services.instance.restart' <<<"$real")"
# tini is the core image's entrypoint; --init stands in for it here.
run_gated() {
  local name="$1"
  shift
  # container-cleanup: keep a --restart policy needs the container to outlive each exit, and cleanup removes it
  docker run -d --init --name "$name" -m 1g --cpus 1 --restart "$policy" \
    -v "$DIR:/gate:ro" php:8.3-cli-alpine sh /gate/boot-gate.sh "$@" >/dev/null
}
state() { docker inspect "$1" --format '{{.State.Status}} {{.State.ExitCode}} {{.RestartCount}}'; }
run_gated "$LOOP" sh -c 'exit 137'
for _ in $(seq 1 30); do
  if docker logs "$LOOP" 2>&1 | grep -q '^RIFTAL BOOT LOOP'; then break; fi
  sleep 1
done
check "a start failing at once is restarted twice, then parked Up" \
  '[ "$(state "$LOOP")" = "running 0 2" ] && [ "$(docker logs "$LOOP" 2>&1 | grep -c "^RIFTAL BOOT LOOP")" = 1 ]'
sleep 3
check "parked, it is not restarted again" '[ "$(state "$LOOP")" = "running 0 2" ]'
check "parked, the RakNet healthcheck fails" '! docker exec "$LOOP" php /gate/raknet-ping.php 2>/dev/null'
run_gated "$STOPPED" sh -c 'exit 0'
sleep 5
check "an exit 0, as from stop, stays down" '[ "$(state "$STOPPED")" = "exited 0 0" ]'

printf '\n== raknet-ping.php against a stand-in server\n'
# Answers one unconnected ping with a pong, the magic replaced when MAGIC=bad.
RESPONDER='$s = stream_socket_server("udp://127.0.0.1:19132", $e, $m, STREAM_SERVER_BIND);
$ping = stream_socket_recvfrom($s, 2048, 0, $peer);
$magic = getenv("MAGIC") === "bad" ? str_repeat("\0", 16) : substr($ping, 9, 16);
$status = "MCPE;riftal-dev;2193;1.26.50;0;20;1;riftal;Survival;1;19132;19133;";
stream_socket_sendto($s, "\x1c" . substr($ping, 1, 8) . pack("J", 7) . $magic
  . pack("n", strlen($status)) . $status, 0, $peer);'
# Leaves the heartbeat AGE seconds old, or no heartbeat when AGE is none.
AGED='if (getenv("AGE") !== "none") { touch(getenv("HB"), time() - (int) getenv("AGE")); }'
# $1 MAGIC, $2 AGE, $3 the command run once the heartbeat is set
ping_with() {
  docker run --rm --name "riftal_smoke_355_ping_$SUFFIX" -m 1g --cpus 1 -e MAGIC="$1" -e AGE="$2" \
    -e HB="$HB" -e R="$RESPONDER" -e T="$AGED" -v "$DIR:/gate:ro" php:8.3-cli-alpine \
    sh -c "php -r \"\$T\" && $3" > "$work/ping" 2>&1
}
served='php -r "$R" & sleep 1; php /gate/raknet-ping.php'
check "a real pong and a fresh heartbeat pass and print the status string" \
  'ping_with good 0 "$served" &&
    grep -qx "MCPE;riftal-dev;2193;1.26.50;0;20;1;riftal;Survival;1;19132;19133;" "$work/ping"'
check "a heartbeat 50 s old still passes" 'ping_with good 50 "$served"'
check "a stale heartbeat fails though the pong answers" \
  '! ping_with good 61 "$served" && grep -qE "^main thread heartbeat at $HB is 6[1-9] s old, over 60 s$" "$work/ping"'
check "a missing heartbeat fails though the pong answers" \
  '! ping_with good none "$served" && grep -qx "no main thread heartbeat at $HB" "$work/ping"'
check "a pong without the offline magic fails" \
  '! ping_with bad 0 "$served" && grep -q "^no RakNet pong" "$work/ping"'
check "nothing listening fails, with a fresh heartbeat" \
  '! ping_with good 0 "php /gate/raknet-ping.php" && grep -q "^no RakNet pong" "$work/ping"'

printf '\n== a hung main thread on the core\n'
mkdir -p "$work/core" "$work/gate"
cp "$DIR/../RiftalHeartbeat.php" "$DIR/HangProbe.php" "$work/core/"
cp "$DIR/raknet-ping.php" "$work/gate/"
chmod -R a+rX "$work/core" "$work/gate"
docker run -d --rm --pull never --name "$CORE" -m 2g --cpus 2 \
  -v "$work/core:/plugins:ro" -v "$work/gate:/gate:ro" \
  -e "POCKETMINE_ARGS=--xbox-auth=false --auto-report.enabled=0 --auto-updater.enabled=0 --anonymous-statistics.enabled=0 --level-type=flat" \
  "$CORE_IMAGE" >/dev/null
docker logs -f "$CORE" > "$work/core.log" 2>&1 &
core_logs=$!
# $1 a fixed string, $2 seconds to wait for it in the core's log
await_log() {
  local _
  for _ in $(seq 1 "$2"); do
    grep -qF -- "$1" "$work/core.log" && return 0
    sleep 1
  done
  return 1
}
# The image's healthcheck command, with any extra arguments.
core_ping() { docker exec "$CORE" php /gate/raknet-ping.php "$@" > "$work/core-ping" 2>&1; }
await_log "Done (" 180 || tail -n 20 "$work/core.log"
check "the core enables RiftalHeartbeat, which names its interval and file" \
  'grep -qF "main thread heartbeat every 20 ticks at $HB" "$work/core.log"'
check "a running core with a fresh heartbeat passes the healthcheck" \
  'for _ in $(seq 1 10); do core_ping && break; sleep 1; done; core_ping && grep -q "^MCPE;" "$work/core-ping"'
docker exec "$CORE" sh -c 'echo 25 > /tmp/hang-probe-hang'
await_log "hang-probe blocking the main thread for 25 s" 5 || true
sleep 8
check "the main thread hangs and RakLib still answers, so the pong alone reads healthy" \
  'grep -qF "hang-probe blocking the main thread for 25 s" "$work/core.log" &&
    ! grep -qF "hang-probe released the main thread" "$work/core.log" && core_ping 127.0.0.1 19132 "$HB" 3600'
check "the hung main thread fails the healthcheck on its stale heartbeat" \
  '! core_ping 127.0.0.1 19132 "$HB" 5 &&
    grep -qE "^main thread heartbeat at $HB is [0-9]+ s old, over 5 s$" "$work/core-ping"'
await_log "hang-probe released the main thread" 40 || true
check "the heartbeat is fresh again once the main thread is released" \
  'sleep 3 && core_ping 127.0.0.1 19132 "$HB" 5'
docker exec "$CORE" touch /tmp/hang-probe-stop
timeout 120 docker wait "$CORE" >/dev/null 2>&1 || true
wait "$core_logs" || true
grep -E 'RiftalHeartbeat|hang-probe|Done \(' "$work/core.log" || tail -n 20 "$work/core.log"
check "the core stops cleanly on request with no error in its log" \
  'grep -qF "Stopping other threads" "$work/core.log" &&
    ! grep -qE "CRITICAL|EMERGENCY|Exception|Stack trace" "$work/core.log"'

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
printf 'all %s assertions passed\n' "$PASSES"

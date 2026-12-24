#!/usr/bin/env bash
# Self-test for riftal-watch.sh (riftal-infra#1885). A fake docker, curl, df and
# clock keep the host as files: the instance's state, the sets, the webhook, the
# disk and the time. Each case runs the watch as the timer would, one call a
# minute, and reads what was posted. RIFTAL_WATCH names another copy of the
# script, so mutated copies can be judged.
# shellcheck disable=SC2016
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${RIFTAL_WATCH:-$DIR/riftal-watch.sh}"
TOKEN=SECRETTOKEN123abc
ADDRESS="https://discord.com/api/webhooks/1234567890/$TOKEN"
FAILURES=0
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
REAL_DATE="$(command -v date)"
mkdir "$W/bin" "$W/fake"

cat >"$W/bin/docker" <<'EOF'
#!/usr/bin/env bash
F="${FAKE:?}"
echo "$*" >>"$F/docker-calls"
[ ! -e "$F/docker-down" ] || { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
case "$1" in
  ps)
    case "$*" in
      *service=instance*) cat "$F/ps-instance" 2>/dev/null ;;
      *service=backup*) cat "$F/ps-backup" 2>/dev/null ;;
    esac ;;
  inspect)
    case "$3" in
      *State.Status*) cat "$F/state" ;;
      *Config.Env*) cat "$F/backup-env" 2>/dev/null; exit 0 ;;
      *Config.Image*) echo riftal/backup:T1 ;;
    esac ;;
  info) echo "$F/dockerroot" ;;
  run)
    case "$*" in
      *--entrypoint\ ls*) cat "$F/sets" 2>/dev/null; exit "$(cat "$F/sets-rc" 2>/dev/null || echo 0)" ;;
      *--user\ 1000:1000*) cat "$F/reader-out" 2>/dev/null; exit "$(cat "$F/reader-rc" 2>/dev/null || echo 3)" ;;
    esac ;;
esac
exit 0
EOF

cat >"$W/bin/curl" <<'EOF'
#!/usr/bin/env bash
F="${FAKE:?}"
echo "$*" >>"$F/curl-argv"
cat >>"$F/curl-stdin"
for a in "$@"; do
  case "$a" in @*) cat "${a#@}" >>"$F/posted"; echo >>"$F/posted" ;; esac
done
[ "$(cat "$F/curl-rc" 2>/dev/null || echo 0)" = 0 ] || exit "$(cat "$F/curl-rc")"
printf '%s' "$(cat "$F/curl-code" 2>/dev/null || echo 204)"
EOF

cat >"$W/bin/df" <<EOF
#!/usr/bin/env bash
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\nx 100 1 %s 1%% /\n' "\$(cat "\$FAKE/df-kb")"
EOF

cat >"$W/bin/date" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = -d ]; then exec "$REAL_DATE" "\$@"; fi
done
if [ "\$1" = +%s ]; then cat "\$FAKE/clock"; else exec "$REAL_DATE" "\$@"; fi
EOF
chmod +x "$W/bin/"*

ok() { printf 'ok   %s\n' "$1"; }
# A mutated copy stops at its first red check; the whole suite is slow.
bad() {
  printf 'FAIL %s\n' "$1"
  FAILURES=$((FAILURES + 1))
  if [ -n "${RIFTAL_WATCH:-}" ]; then exit 1; fi
}
# $1 label, $2 expected, $3 actual
same() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected [$2] got [$3]"; fi; }
has() { if grep -qF -- "$2" <<<"$3"; then ok "$1"; else bad "$1: no [$2] in [$3]"; fi; }

BASE=1800000000
reset() {
  find "$W/fake" -mindepth 1 -delete
  find "$W/state" "$W/deploy" "$W/own" -mindepth 0 -delete 2>/dev/null
  echo "$BASE" >"$W/fake/clock"
  echo cid-inst >"$W/fake/ps-instance"
  echo cid-backup >"$W/fake/ps-backup"
  echo "running healthy" >"$W/fake/state"
  echo 50000000 >"$W/fake/df-kb"
  : >"$W/fake/out"
  printf 'BACKUP_INTERVAL_SECONDS=21600\nMYSQL_PASSWORD=hunter2hunter2\n' >"$W/fake/backup-env"
  setname "$BASE" 0 >"$W/fake/sets"
  printf '%s\n' "$ADDRESS" >"$W/own"
}
# $1 an epoch, $2 seconds before it. A set name as backup.sh makes it.
setname() { "$REAL_DATE" -u -d "@$(($1 - $2))" +%Y%m%dT%H%M%S123456789Z; }
# $1 minutes since BASE
at() { echo $((BASE + $1 * 60)) >"$W/fake/clock"; }
# Runs the watch once, as the timer would. Prints nothing; output goes to out.
watch() {
  FAKE="$W/fake" PATH="$W/bin:$PATH" HOME="$W/home" \
    RIFTAL_WATCH_STATE="$W/state" RIFTAL_DEPLOY_STATE="$W/deploy" RIFTAL_WATCH_WEBHOOK_FILE="$W/own" \
    RIFTAL_WATCH_SECRETS_DIR="$W/secrets" RIFTAL_WATCH_DISK_MIN_MB=10240 \
    bash "$SCRIPT" >>"$W/fake/out" 2>&1
}
# Runs the watch at each of the given minutes.
runs() { local m; for m in "$@"; do at "$m"; watch; done; }
# The messages the webhook took, and every try, taken or not.
count() { local n; n="$(grep -cE "$1" "$2" 2>/dev/null)"; echo "${n:-0}"; }
posted() { count ': (start|end) posted$' "$W/fake/out"; }
attempts() { count content "$W/fake/posted"; }
texts() { sed -E 's/.*"content":"([^"]*)".*/\1/' "$W/fake/posted" 2>/dev/null; }
mkdir -p "$W/home" "$W/state" "$W/deploy"
sleep 7200 &
LIVE_PID=$!
trap 'kill "$LIVE_PID" 2>/dev/null; rm -rf "$W"' EXIT
sleep 0 &
DEAD_PID=$!
wait "$DEAD_PID"

printf '== the game\n'
reset
echo "running unhealthy" >"$W/fake/state"
runs 0 1 4
same "bad for under 5 minutes posts nothing" 0 "$(posted)"
runs 5 6 7 20
same "bad for 5 minutes posts one start and no more" 1 "$(posted)"
has "the start says what is wrong" "Riftal alert: the game server has not been healthy for 5 minutes (its health check fails)." "$(texts)"
echo "running healthy" >"$W/fake/state"
runs 21 22 23
same "healthy again posts one end" 2 "$(posted)"
has "the end text" "Riftal alert over: the game server is healthy again." "$(texts)"
echo "running starting" >"$W/fake/state"
runs 30 36
has "a start that is only starting counts" "(it is still starting)" "$(texts)"
reset
: >"$W/fake/ps-instance"
runs 0 5
has "a missing container counts" "(the container is missing)" "$(texts)"
reset
echo "exited none" >"$W/fake/state"
runs 0 5
has "an exited container counts" "(the container is stopped)" "$(texts)"

printf '\n== a post that fails is tried again\n'
reset
echo "running unhealthy" >"$W/fake/state"
echo 500 >"$W/fake/curl-code"
runs 0 5 6
rm -f "$W/fake/curl-code"
runs 7
same "two failed tries and one that worked are three tries" 3 "$(attempts)"
same "the start is recorded as sent once, by the try that worked" 1 "$(posted)"
runs 8
same "no second start" 3 "$(attempts)"
reset
echo "running unhealthy" >"$W/fake/state"
echo 7 >"$W/fake/curl-rc"
runs 0 5
echo "running healthy" >"$W/fake/state"
rm -f "$W/fake/curl-rc"
runs 6 7
same "a start that was never delivered and is over sends nothing more" 1 "$(attempts)"
same "and nothing was delivered" 0 "$(posted)"
reset
echo "running unhealthy" >"$W/fake/state"
runs 0 5
echo "running healthy" >"$W/fake/state"
echo 429 >"$W/fake/curl-code"
runs 6
rm -f "$W/fake/curl-code"
echo "running unhealthy" >"$W/fake/state"
runs 7 8
same "an end that failed and a game that went bad again posts no end" 1 "$(posted)"
echo "running healthy" >"$W/fake/state"
runs 9 10
same "an end that failed is posted on a later run, once" 2 "$(posted)"
same "after two tries at it" 3 "$(attempts)"

printf '\n== no webhook\n'
reset
rm -f "$W/own"
echo "running unhealthy" >"$W/fake/state"
echo 3 >"$W/fake/reader-rc"
runs 0 5 6 7
same "no webhook posts nothing and calls no curl" 0 "$(count . "$W/fake/curl-argv")"
same "no webhook is one line in the log, once" 1 "$(grep -c 'no alert webhook is set' "$W/fake/out")"
printf '%s\n' "$ADDRESS" >"$W/fake/reader-out"
echo 0 >"$W/fake/reader-rc"
runs 8
same "once the webhook is set, the alert that is still on is posted" 1 "$(posted)"
reset
runs 0
rm -f "$W/own"
echo 3 >"$W/fake/reader-rc"
runs 1 2 3
same "a webhook that was set and is gone is one line" 1 "$(grep -c 'no alert webhook is set' "$W/fake/out")"
reset
printf 'http://discord.com/api/webhooks/1/abc\n' >"$W/own"
echo "running unhealthy" >"$W/fake/state"
runs 0 5
same "an address that is not Discord's https address posts nothing" 0 "$(posted)"
printf 'https://example.com/api/webhooks/1/abc\n' >"$W/own"
runs 6
same "another host posts nothing" 0 "$(posted)"
reset
rm -f "$W/own"
printf '%s\n' "$ADDRESS" >"$W/fake/reader-out"
echo 0 >"$W/fake/reader-rc"
echo "running unhealthy" >"$W/fake/state"
runs 0 5
same "with no own copy the webhook is read through a container" 1 "$(posted)"

printf '\n== a planned deploy and a stuck one\n'
reset
echo "running unhealthy" >"$W/fake/state"
mkdir -p "$W/deploy/lock"
echo "$LIVE_PID" >"$W/deploy/lock/pid"
runs 0 5 10 30 44
same "a live deploy lock keeps the alert back" 0 "$(posted)"
runs 45 46
same "a deploy that is stuck for 45 minutes alerts" 1 "$(posted)"
reset
echo "running unhealthy" >"$W/fake/state"
mkdir -p "$W/deploy/lock"
echo "$DEAD_PID" >"$W/deploy/lock/pid"
runs 0 5
same "a lock left by a killed run does not wait" 1 "$(posted)"
reset
echo "running unhealthy" >"$W/fake/state"
mkdir -p "$W/deploy/lock"
echo "$LIVE_PID" >"$W/deploy/lock/pid"
echo 1 >"$W/deploy/lock/start"
echo "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown)" >"$W/deploy/lock/boot"
runs 0 5
same "a pid that is alive with another start time is a reused pid, so no wait" 1 "$(posted)"
reset
echo "running unhealthy" >"$W/fake/state"
mkdir -p "$W/deploy/lock"
runs 0 5
same "a lock with no pid, made just now, waits" 0 "$(posted)"
reset
echo "running unhealthy" >"$W/fake/state"
runs 0 5
mkdir -p "$W/deploy/lock" && echo "$LIVE_PID" >"$W/deploy/lock/pid"
runs 6 30 46
same "a deploy lock that comes after a start posts no end and no second start" 1 "$(posted)"
echo "running healthy" >"$W/fake/state"
runs 47 48
same "and one end once the game is healthy" 2 "$(posted)"

printf '\n== docker does not answer\n'
reset
touch "$W/fake/docker-down"
runs 0 4 5 6
same "docker down for 5 minutes posts one start" 1 "$(posted)"
has "and says so" "(Docker does not answer)" "$(texts)"
rm -f "$W/fake/docker-down"
runs 7
same "docker back posts the end" 2 "$(posted)"
reset
rm -f "$W/own"
touch "$W/fake/docker-down"
runs 0 5 6
same "docker down with no own copy of the webhook cannot post, and says so once" 1 "$(grep -c 'cannot be read now' "$W/fake/out")"
same "and posts nothing" 0 "$(posted)"

printf '\n== backups\n'
reset
setname "$BASE" 0 >"$W/fake/sets"
at 780
watch
same "a set 13 hours old, with a 6 hour interval, posts one start" 1 "$(posted)"
has "the start text" "the newest complete backup set is more than 12 hours old." "$(texts)"
setname "$((BASE + 780 * 60))" 0 >"$W/fake/sets"
at 781
watch
at 782
watch
same "a fresh set posts one end" 2 "$(posted)"
reset
printf '%s\n' "$(setname "$BASE" 0).partial" ".lock" ".lock.discard.1" "notes" >"$W/fake/sets"
runs 0 1
same "a .partial, a lock and a stray name are no set, and nothing counts as no set" 1 "$(posted)"
has "no set at all" "there is no complete backup set." "$(texts)"
reset
printf 'BACKUP_INTERVAL_SECONDS=3600\n' >"$W/fake/backup-env"
setname "$BASE" 0 >"$W/fake/sets"
at 180
watch
same "the interval is read from the backup container" 1 "$(posted)"
reset
: >"$W/fake/ps-backup"
setname "$BASE" 0 >"$W/fake/sets"
at 660
watch
same "with no backup container the default 6 hours holds, so 11 hours is not late" 0 "$(posted)"
reset
echo 1 >"$W/fake/sets-rc"
runs 1500
same "sets that cannot be listed change nothing" 0 "$(posted)"

printf '\n== disk\n'
reset
echo $((9 * 1024 * 1024)) >"$W/fake/df-kb"
runs 0 1
same "under 10 GiB posts one start" 1 "$(posted)"
has "the disk start text" "free disk space for the containers is under 10 GB." "$(texts)"
for kb in 10 11; do
  echo $((kb * 1024 * 1024 - 1000)) >"$W/fake/df-kb"
  runs $((kb * 10))
done
echo $((10 * 1024 * 1024 + 1000)) >"$W/fake/df-kb"
runs 120 121
echo $((9 * 1024 * 1024)) >"$W/fake/df-kb"
runs 122
echo $((10 * 1024 * 1024 + 1000)) >"$W/fake/df-kb"
runs 123
same "a value that hovers at the limit posts no end and no second start" 1 "$(posted)"
echo $((13 * 1024 * 1024)) >"$W/fake/df-kb"
runs 124 125
same "12 GiB and over posts the end, once" 2 "$(posted)"
has "the disk end text" "free disk space is back above 12 GB." "$(texts)"

printf '\n== overlapping runs and secrets\n'
reset
echo "running unhealthy" >"$W/fake/state"
mkdir -p "$W/state/run.lock"
echo "$LIVE_PID" >"$W/state/run.lock/pid"
runs 0 5
same "a live run holds the lock, a second one does nothing" 0 "$(posted)"
echo "$DEAD_PID" >"$W/state/run.lock/pid"
runs 6 11
same "a lock left by a killed run does not stick" 1 "$(posted)"
reset
echo "running unhealthy" >"$W/fake/state"
touch "$W/fake/docker-down"
runs 0 5 6
rm -f "$W/fake/docker-down"
echo $((9 * 1024 * 1024)) >"$W/fake/df-kb"
runs 7 8
setname "$BASE" 90000 >"$W/fake/sets"
runs 9
echo "running healthy" >"$W/fake/state"
runs 10 11
everything="$(cat "$W/fake/out" "$W/fake/curl-argv" "$W/fake/docker-calls" "$W/fake/posted" 2>/dev/null)"
if grep -qF "$TOKEN" <<<"$everything"; then bad "the webhook token is in the output, an argument or a message"; else ok "the webhook token is in no output, argument or message"; fi
if grep -qE 'hunter2|discord\.com' <<<"$everything"; then bad "an address or a password leaked"; else ok "no address and no database password in any output or argument"; fi
if grep -qF "$TOKEN" "$W/fake/curl-stdin"; then ok "the address reached curl on its stdin"; else bad "curl never got the address"; fi
if grep -q -- '--config -' "$W/fake/curl-argv"; then ok "curl reads its config from stdin"; else bad "curl does not use --config -"; fi
bodies="$(cat "$W/fake/posted")"
same "every message has an empty mention list" "$(attempts)" "$(grep -c '"allowed_mentions":{"parse":\[\]}' <<<"$bodies")"
if grep -qE '@|/etc|/home|/var' <<<"$bodies"; then bad "a message names a path or a mention"; else ok "no message names a path, a mention or a host"; fi

if [ "$FAILURES" != 0 ]; then
  printf '\n%s watch checks failed\n' "$FAILURES"
  exit 1
fi

# A copy of the script with one line changed must turn the suite red.
if [ -z "${RIFTAL_WATCH:-}" ]; then
  printf '\n== mutated copies must fail\n'
  M="$(mktemp -d)"
  pids=() labels=()
  mutate() {
    local label="$1" from="$2" to="$3" n=${#pids[@]}
    if ! grep -qF -- "$from" "$DIR/riftal-watch.sh"; then bad "mutant '$label': the line it changes is gone"; return; fi
    FROM="$from" TO="$to" awk 'index($0, ENVIRON["FROM"]) { $0 = ENVIRON["TO"] } { print }' "$DIR/riftal-watch.sh" >"$M/$n.sh"
    if cmp -s "$DIR/riftal-watch.sh" "$M/$n.sh"; then bad "mutant '$label' changed nothing"; return; fi
    RIFTAL_WATCH="$M/$n.sh" bash "${BASH_SOURCE[0]}" >"$M/$n.out" 2>&1 &
    pids+=($!) labels+=("$label")
  }
  mutate "a start is posted every run" '[ ! -e "$STATE_DIR/$name.sent" ] || return 0' ':'
  mutate "a start is recorded before the post" 'if post "$3"; then sput "$name.sent" "$(now)"; say "$name: start posted"; else say "$name: start not posted yet"; fi ;;' 'sput "$name.sent" "$(now)"; post "$3" ;;'
  mutate "an end with no start is posted" '[ -e "$STATE_DIR/$name.sent" ] || return 0' ':'
  mutate "a bad game that is not due ends the alert" '  GAME_ACTIVE=hold' '  GAME_ACTIVE=0'
  mutate "the deploy lock is ignored" 'if deploy_running && [ "$age" -lt "$limit" ]; then return 0; fi' ':'
  mutate "the deploy lock waits forever" 'if deploy_running && [ "$age" -lt "$limit" ]; then return 0; fi' 'if deploy_running; then return 0; fi'
  mutate "the address is a curl argument" 'code="$(printf '"'"'url = "%s"\n'"'"' "$WEBHOOK" | timeout -k 5 "$((CURL_SECONDS + 10))" curl --config - -sS -o /dev/null \' 'code="$(timeout -k 5 "$((CURL_SECONDS + 10))" curl "$WEBHOOK" -sS -o /dev/null \'
  mutate "no hysteresis" 'elif [ "$mb" -ge $((DISK_MIN_MB + DISK_MARGIN_MB)) ]; then' 'elif [ "$mb" -ge "$DISK_MIN_MB" ]; then'
  mutate "a partial set counts" "grep -E '^[0-9]{8}T[0-9]{6}[0-9]*Z\$' <<<\"\$newest\" | LC_ALL=C sort | tail -n 1)\"" '  newest="$(grep -E "^[0-9]{8}T" <<<"$newest" | LC_ALL=C sort | tail -n 1)"'
  mutate "any address is accepted" 'if [[ "$v" =~ $ADDRESS_RE ]]; then' 'if [ -n "$v" ]; then'
  mutate "the missing webhook logs every run" '[ "$last" = "$WEBHOOK_STATE" ] && return 0' ':'
  for i in "${!pids[@]}"; do
    if wait "${pids[i]}"; then bad "mutant '${labels[i]}' passed the suite"; else ok "mutant '${labels[i]}' turns the suite red"; fi
  done
  rm -rf "$M"
fi
if [ "$FAILURES" != 0 ]; then
  printf '\n%s watch checks failed\n' "$FAILURES"
  exit 1
fi
[ -z "${RIFTAL_WATCH:-}" ] || exit 0
printf '\nall watch checks passed\n'

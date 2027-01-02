#!/usr/bin/env bash
# Self-test for release-rehearsal-lib.sh and release-rehearsal.sh. A stub
# docker and stub transfer, compose and rollback scripts stand in for the
# daemon, and fixture logs for the server and the client, so no engine is
# needed. Each check is driven with an input it must refuse beside one it must
# accept.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/release-rehearsal-lib.sh"
FAILURES=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass() { printf 'PASS %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; FAILURES=$((FAILURES + 1)); }
# $1 name, $2 accept or refuse, then the check and its arguments.
expect() {
  local name="$1" want="$2" got=accept
  shift 2
  "$@" >"$TMP/out" 2>&1 || got=refuse
  if [ "$got" = "$want" ]; then pass "$name"; else fail "$name: $got, wanted $want"; sed 's/^/  /' "$TMP/out"; fi
}
# $1 a file, then its lines.
fixture() {
  local file="$TMP/$1"
  shift
  printf '%s\n' "$@" >"$file"
}

closed="[12:00:00] [Server thread/INFO]: [RiftalCustody] $GATE_CLOSED"
fixture gate "$closed"
fixture gate-crlf "$closed"$'\r'
fixture gate-none "[12:00:00] [Server thread/INFO]: Done (1.0s)!"
fixture gate-twice "$closed" "$closed"
fixture gate-tail "$closed and more"
fixture gate-other "[12:00:00] [Server thread/INFO]: [Other] $GATE_CLOSED"
fixture gate-open "$closed" "[12:00:01] [Server thread/WARNING]: [RiftalCustody] $GATE_OPEN"
fixture gate-creative "$closed" "[12:00:01] [Server thread/CRITICAL]: [RiftalCustody] $GATE_CREATIVE Set gamemode to survival."
expect "the closed gate line once passes" accept gate_check "$TMP/gate"
expect "the line ending in a carriage return passes" accept gate_check "$TMP/gate-crlf"
for bad in none twice tail other open creative; do
  expect "gate refuses: $bad" refuse gate_check "$TMP/gate-$bad"
done

yml=$'verify-xuid=true\nice-udp-mux=false\nport-range=[19140,19160]\nadvertise-addresses=["127.0.0.1"]'
env_ok=$'INSTANCE_ID=alpha\nPOCKETMINE_ARGS=--xbox-auth=true --auto-report.enabled=0 --anonymous-statistics.enabled=0'
expect "the NetherNet settings at the default pass" accept nethernet_check "$yml"
expect "another advertised address is refused" refuse nethernet_check "${yml/127.0.0.1/10.0.0.9}"
expect "mux on is refused" refuse nethernet_check "${yml/mux=false/mux=true}"
on="${yml/mux=false/mux=true}"
expect "the one-port pair is refused, the release carries the other" refuse nethernet_check "${on/,19160]/,19140]}"
expect "another port range is refused" refuse nethernet_check "${yml/,19160]/,19150]}"
expect "mux off with the one-port range is refused" refuse nethernet_check "${yml/,19160]/,19140]}"
expect "no settings at all are refused" refuse nethernet_check ""

pong_ok='MCPE;Riftal;944;1.26.70;3;21;123456789;PocketMine-MP;Survival;1;19132;19133;0;1;0;'
expect "a pong with a limit of 21 passes" accept pong_check "$pong_ok"
expect "a limit of 1869 is refused" refuse pong_check "${pong_ok/;21;/;1869;}"
expect "a limit of 30 is refused" refuse pong_check "${pong_ok/;21;/;30;}"
expect "a name with an escaped semicolon still reads the limit" accept pong_check "${pong_ok/Riftal/Rift\\;al}"
expect "no pong is refused" refuse pong_check ""

fixture prune-on "log archive: the newest 10 are kept, checked every 3600s"
fixture prune-day "log archive: the newest 10 are kept, checked every 86400s"
expect "an hourly prune line passes" accept prune_check "$TMP/prune-on"
expect "a daily prune line is refused" refuse prune_check "$TMP/prune-day"

fixture debug-on "[12:00:00.000] [Server thread/INFO]: Loading server configuration" \
  "[12:00:00.100] [Server thread/DEBUG]: Server unique id: 00000000-0000-0000-0000-000000000000"
fixture debug-off "[12:00:00.000] [Server thread/INFO]: Loading server configuration" \
  "[12:00:00.100] [Server thread/INFO]: Server unique id: 00000000-0000-0000-0000-000000000000"
expect "a boot log with a debug line passes" accept debug_check "$TMP/debug-on"
expect "a boot log with none is refused" refuse debug_check "$TMP/debug-off"

udp_head='  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode ref pointer drops'
udp_row() { printf '  %s: 00000000:%04X 00000000:0000 07 00000000:00000000 00:00000000 00000000  1000        0 %s 2 0000000000000000 %s\n' "$1" "$2" "$3" "$4"; }
udp_idle="$udp_head"$'\n'"$(udp_row 0 19132 111 0)"
udp_one="$udp_idle"$'\n'"$(udp_row 1 19140 222 0)"
udp_full="$udp_idle"
for port in $(seq 19140 19160); do
  udp_full="$udp_full"$'\n'"$(udp_row 1 "$port" 222 0)"
done
expect "an idle instance with only the RakNet socket passes" accept udp_check "$udp_idle"
expect "one socket on 19140 passes" accept udp_check "$udp_one"
expect "a socket on 19141 passes" accept udp_check "$udp_one"$'\n'"$(udp_row 2 19141 333 0)"
expect "a socket on 19160 passes" accept udp_check "$udp_one"$'\n'"$(udp_row 2 19160 333 0)"
expect "21 sockets, one on each port of the range, pass" accept udp_check "$udp_full"
expect "a 22nd socket in the range is refused" refuse udp_check "$udp_full"$'\n'"$(udp_row 2 19150 333 0)"
expect "a socket on 19161 is not in the range and passes" accept udp_check "$udp_full"$'\n'"$(udp_row 2 19161 333 0)"
expect "a socket on 19139 is not in the range and passes" accept udp_check "$udp_full"$'\n'"$(udp_row 2 19139 333 0)"
expect "a lost datagram on 19140 is refused" refuse udp_check "$udp_head"$'\n'"$(udp_row 1 19140 222 3)"
expect "a lost datagram on 19155 is refused" refuse udp_check "$udp_head"$'\n'"$(udp_row 1 19155 222 3)"
expect "a lost datagram on the RakNet socket is not read" accept udp_check "$udp_head"$'\n'"$(udp_row 0 19132 111 3)"
expect "online mode and default verify-xuid pass" accept settings_check "$env_ok" "$yml"
expect "verify-xuid false in the file is refused" refuse settings_check "$env_ok" "${yml/xuid=true/xuid=false}"
expect "verify-xuid unreadable is refused" refuse settings_check "$env_ok" "${yml/xuid=true/xuid=null}"
expect "a verify-xuid argument is refused" refuse settings_check "$env_ok --player.verify-xuid=0" "$yml"
expect "a later xbox-auth=false is refused" refuse settings_check "$env_ok --xbox-auth=false" "$yml"
expect "no xbox-auth=true is refused" refuse settings_check "POCKETMINE_ARGS=--level-name=pit" "$yml"

fixture client "CLIENT login sent" "Server requested disconnect: You need to authenticate to Xbox Live." \
  "CLIENT disconnect You need to authenticate to Xbox Live." "CLIENT close"
refused_line="[12:00:00] [Server thread/INFO]: [NetworkSession: RiftalRefused]: Session closed: Not authenticated"
fixture server "[12:00:00] [Server thread/INFO]: [NetworkSession: 127.0.0.1 5]: Player: RiftalRefused" "$refused_line"
expect "a refused login passes" accept refusal_check "$TMP/client" "$TMP/server"
fixture client-timeout "CLIENT login sent" "CLIENT timeout" "CLIENT close"
fixture client-other "CLIENT disconnect Outdated client" "CLIENT close"
fixture client-in "CLIENT join" "CLIENT disconnect You need to authenticate to Xbox Live."
for bad in timeout other in; do
  expect "refusal check refuses the client: $bad" refuse refusal_check "$TMP/client-$bad" "$TMP/server"
done
fixture server-silent "[12:00:00] [Server thread/INFO]: Done (1.0s)!"
fixture server-session "[12:00:00] [Server thread/INFO]: [NetworkSession: RiftalRefused]: Session closed: Invalid session"
fixture server-joined "$refused_line" "[12:00:01] [Server thread/INFO]: RiftalRefused joined the game"
fixture server-login "$refused_line" "[12:00:01] [Server thread/INFO]: RiftalRefused[/127.0.0.1:5] logged in with entity id 1"
for bad in silent session joined login; do
  expect "refusal check refuses the server log: $bad" refuse refusal_check "$TMP/client" "$TMP/server-$bad"
done

expect "NOTICE PRESENT passes" accept notice_check "NOTICE PRESENT"
expect "NOTICE MISSING is refused" refuse notice_check "NOTICE MISSING"
expect "an empty read is refused" refuse notice_check ""
expect "a PHP warning ahead of NOTICE PRESENT is refused" refuse notice_check $'Warning: file_get_contents(): Failed to open stream\nNOTICE PRESENT'
case "$NOTICE_READ" in
  *phar:///opt/riftal/plugins/RiftalWelcome.phar/src/RiftalGames/Welcome/IntroForm.php*'"Closed alpha: progress may be wiped."'*)
    pass "the notice is read from the intro form in RiftalWelcome.phar, by the words a new player reads" ;;
  *) fail "NOTICE_READ names another file or other words: $NOTICE_READ" ;;
esac

fixture rb-pass "ROLLBACK CHECK PASS: a to b, proxy image SKIPPED, 600s window"
fixture rb-coupled "ROLLBACK CHECK REFUSED: a and b differ in: grants.sql migrations. That rollback is not a tag swap"
fixture rb-refused "ROLLBACK CHECK REFUSED: x is not loaded on this daemon"
fixture rb-fail "FAIL: restarted" "ROLLBACK CHECK FAIL: 1 finding(s)"
expect "a rollback pass is a tag swap" accept rollback_outcome 0 "$TMP/rb-pass"
grep -q 'TAG SWAP' "$TMP/out" && pass "it is printed as TAG SWAP" || fail "TAG SWAP not printed"
expect "a coupled pair is the restore path" accept rollback_outcome 2 "$TMP/rb-coupled"
grep -q 'RESTORE PATH' "$TMP/out" && pass "it is printed as RESTORE PATH" || fail "RESTORE PATH not printed"
expect "another refusal fails" refuse rollback_outcome 2 "$TMP/rb-refused"
expect "a finding fails" refuse rollback_outcome 1 "$TMP/rb-fail"
expect "exit 0 without the pass line fails" refuse rollback_outcome 0 "$TMP/rb-fail"
expect "a pass line with exit 1 fails" refuse rollback_outcome 1 "$TMP/rb-pass"
expect "a missing report fails" refuse rollback_outcome 2 "$TMP/none"

mkdir "$TMP/bin"
cat >"$TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB_LOG"
case "$1" in
  image)
    case "$2" in
      inspect)
        [ "${STUB_NO_DEVTOOLS:-}" != 1 ] || exit 1
        printf 'sha256:%064d\n' 7 ;;
      ls) printf 'riftal_smoke_prev/pocketmine-mp:t0\nriftal/pocketmine-mp:t1\n' ;;
    esac ;;
  run)
    case "$*" in
      *refused-login.js*) cat "$STUB_CLIENT" ;;
      *RiftalWelcome.phar/src/RiftalGames/Welcome/IntroForm.php*) printf '%s\n' "${STUB_NOTICE:-NOTICE PRESENT}" ;;
    esac ;;
  exec)
    case "$*" in
      *"cat /proc/net/udp"*) printf '%s\n' "$STUB_UDP" ;;
      *raknet-ping.php*) printf '%s\n' "$STUB_PONG" ;;
      *) printf '%s\n' "$STUB_YML" ;;
    esac ;;
  logs) cat "$STUB_SERVER" ;;
esac
exit 0
STUB
cat >"$TMP/transfer" <<'STUB'
mkdir -p "$2"
printf 'R_ID=%064d\n' 1 >"$2/record"
printf 'save %s %s\n' "$3" "$4" >>"$STUB_LOG"
STUB
cat >"$TMP/selftest" <<'STUB'
printf 'selftest %s release=%s devtools=%s\n' "$*" "${REHEARSAL_RELEASE_DIR##*/}" "$DEVTOOLS_IMAGE" >>"$STUB_LOG"
exit "${STUB_SELFTEST:-0}"
STUB
cat >"$TMP/rollback" <<'STUB'
mkdir -p "$3"
cp "$STUB_REPORT" "$3/report.txt"
printf 'rollback %s %s mysql=%s\n' "${1##*/}" "${2##*/}" "$MYSQL_IMAGE" >>"$STUB_LOG"
exit "${STUB_RB:-0}"
STUB
cat >"$TMP/deploy" <<'STUB'
mkdir -p "$2"
printf 'deploy %s\n' "${1##*/}" >>"$STUB_LOG"
[ "${STUB_DEPLOY:-0}" = 0 ] || exit "$STUB_DEPLOY"
[ "${STUB_NO_RESULT:-}" = 1 ] || printf 'riftal-deploy.sh, t0 to t1: GREEN\n' >"$2/result"
STUB
chmod +x "$TMP/bin/docker"
fixture refs N_R=riftal/pocketmine-mp:t1 N_B=riftal/backup:t1 \
  P_R=riftal_smoke_prev/pocketmine-mp:t0 P_B=riftal_smoke_prev/backup:t0
sed 's|riftal_smoke_prev/|riftal/|' "$TMP/refs" >"$TMP/refs-real"
export STUB_YML="" STUB_CLIENT=/dev/null STUB_SERVER=/dev/null

# $1 the refs file. Sets STATUS; the output is in $TMP/out, the calls in $TMP/log.
rehearse() {
  : >"$TMP/log"
  STATUS=0
  PATH="$TMP/bin:$PATH" STUB_LOG="$TMP/log" STUB_REPORT="${REPORT_FIXTURE:-$TMP/rb-pass}" \
    SELFTEST_SCRIPT="$TMP/selftest" ROLLBACK_SCRIPT="$TMP/rollback" TRANSFER_SCRIPT="$TMP/transfer" \
    DEPLOY_REHEARSAL_SCRIPT="$TMP/deploy" \
    bash "$DIR/release-rehearsal.sh" "$1" >"$TMP/out" 2>&1 || STATUS=$?
}
# $1 name, $2 the wanted status, $3 text the output must hold.
ran() {
  if [ "$STATUS" -eq "$2" ] && grep -qF -- "$3" "$TMP/out"; then pass "$1"; else fail "$1 (status $STATUS)"; sed 's/^/  /' "$TMP/out"; fi
}
logged() { grep -qF -- "$1" "$TMP/log"; }

rehearse "$TMP/refs"
ran "the whole rehearsal passes and names the tag swap" 0 "RELEASE REHEARSAL PASS: riftal/pocketmine-mp:t1"
ran "the record of N is printed" 0 "R_ID=$(printf '%064d' 1)"
logged "selftest --production release=n devtools=riftal-devtools:" && pass "the production list runs on N's saved release" || fail "production list not run on N"
logged "rollback n p mysql=mysql@sha256:" && pass "rollback runs from N to N-1 on the compose's MySQL" || fail "rollback not run"
logged "image rm riftal_smoke_prev/pocketmine-mp:t0" && pass "N-1 is removed" || fail "N-1 was left"
grep '^image rm' "$TMP/log" | grep -q 'riftal/' && fail "N was removed" || pass "N is not removed"
logged "run --rm -m 1g --cpus 1 --network none --entrypoint php riftal/pocketmine-mp:t1" && pass "the notice is read with no network from N" || fail "notice read flags"
ran "the deployer's result line is in the release record" 0 "  riftal-deploy.sh, t0 to t1: GREEN"
[ "$(grep -n '^rollback \|^deploy ' "$TMP/log" | cut -d: -f2 | cut -d' ' -f1 | tr '\n' ' ')" = "rollback deploy " ] \
  && pass "the deployer rehearsal runs after the rollback, once" || fail "deploy rehearsal order: $(cat "$TMP/log")"
logged "deploy refs" && pass "the deployer rehearsal is given the refs file" || fail "deploy rehearsal not given the refs"

STUB_RB=2 REPORT_FIXTURE="$TMP/rb-coupled" rehearse "$TMP/refs"
ran "a coupled pair passes as the restore path" 0 "RESTORE PATH"
STUB_RB=1 REPORT_FIXTURE="$TMP/rb-fail" rehearse "$TMP/refs"
ran "a failed rollback fails the rehearsal" 1 "step 5 failed"
STUB_RB=2 REPORT_FIXTURE="$TMP/rb-refused" rehearse "$TMP/refs"
ran "another refusal fails the rehearsal" 1 "step 5 failed"
STUB_DEPLOY=1 rehearse "$TMP/refs"
ran "a failing deployer rehearsal fails the rehearsal" 1 "riftal-deploy.sh failed on the throwaway stack"
grep -q 'RELEASE REHEARSAL PASS' "$TMP/out" && fail "a pass was printed after a failed deployer rehearsal" || pass "no pass is printed after a failed deployer rehearsal"
logged "image rm riftal_smoke_prev/" && pass "N-1 is removed after a failed deployer rehearsal" || fail "N-1 was left after a failed deployer rehearsal"
STUB_NO_RESULT=1 rehearse "$TMP/refs"
ran "a deployer rehearsal with no result line fails the rehearsal" 1 "wrote no result line"
STUB_RB=1 REPORT_FIXTURE="$TMP/rb-fail" rehearse "$TMP/refs"
logged "deploy " && fail "the deployer rehearsal ran after a failed rollback" || pass "the deployer rehearsal does not run after a failed rollback"
STUB_SELFTEST=1 rehearse "$TMP/refs"
ran "a failed production list fails the rehearsal" 1 "pass list failed"
logged "rollback " && fail "rollback ran after a failed production list" || pass "nothing runs after a failed production list"
logged "image rm riftal_smoke_prev/" && pass "N-1 is removed after a failure" || fail "N-1 was left after a failure"
STUB_NOTICE="NOTICE MISSING" rehearse "$TMP/refs"
ran "a missing wipe notice fails the rehearsal" 1 "step 3 failed"
STUB_NO_DEVTOOLS=1 rehearse "$TMP/refs"
ran "a missing devtools image fails the rehearsal" 1 "pinned devtools image"
rehearse "$TMP/refs-real"
ran "an N-1 outside riftal_smoke_prev/ is refused" 1 "not under riftal_smoke_prev/"
rehearse "$TMP/none"
ran "a missing refs file is refused" 1 "is missing"

if REHEARSAL_RELEASE_DIR="$TMP" bash "$DIR/alpha-selftest.sh" >"$TMP/out" 2>&1; then
  fail "the alpha compose took a rehearsal release"
else
  grep -qF 'needs --production' "$TMP/out" && pass "a rehearsal release needs --production" || fail "refused for another reason: $(cat "$TMP/out")"
fi

# A daemon that keeps one file per reference, holding the image id it names, and
# notes an id whose last reference is removed. It holds no core image, so a run
# of alpha-selftest.sh ends right after it has dealt with the committed ones.
mkdir "$TMP/store-bin"
cat >"$TMP/store-bin/docker" <<'STUB'
#!/usr/bin/env bash
key() { printf '%s/%s' "$STORE" "$(tr '/:' '__' <<<"$1")"; }
case "$1 ${2:-}" in
  "image inspect") [ -f "$(key "${*: -1}")" ] ;;
  "tag "*) cp "$(key "$2")" "$(key "$3")" ;;
  "image rm")
    shift 2
    for ref; do
      file="$(key "$ref")"
      [ -f "$file" ] || continue
      id="$(cat "$file")"
      rm "$file"
      grep -qxF -- "$id" "$STORE"/* 2>/dev/null || printf '%s\n' "$id" >>"$STORE.deleted"
    done ;;
esac
STUB
chmod +x "$TMP/store-bin/docker"
r_ref="$(tr -d '[:space:]' <"$DIR/../instances/alpha/image")"
b_ref="riftal/backup:${r_ref##*:}"
# $1 the CI variable, then alpha-selftest.sh's arguments. Each committed
# reference is seeded as the only name of its image.
aside() {
  local ci="$1" ref
  shift
  rm -rf "$TMP/store" "$TMP/store.deleted"
  mkdir "$TMP/store"
  for ref in "$r_ref" "$b_ref"; do
    printf 'id of %s\n' "$ref" >"$TMP/store/$(tr '/:' '__' <<<"$ref")"
  done
  STORE="$TMP/store" CI="$ci" REHEARSAL_RELEASE_DIR='' PATH="$TMP/store-bin:$PATH" \
    bash "$DIR/alpha-selftest.sh" "$@" >"$TMP/out" 2>&1 || true
}
# Both images are still on the daemon, each under its committed reference alone.
kept() {
  local ref
  [ ! -e "$TMP/store.deleted" ] || return 1
  [ "$(find "$TMP/store" -type f | wc -l)" -eq 2 ] || return 1
  for ref in "$r_ref" "$b_ref"; do
    [ "$(cat "$TMP/store/$(tr '/:' '__' <<<"$ref")" 2>/dev/null)" = "id of $ref" ] || return 1
  done
}
# $1 a name, $2 text the run must have printed.
aside_ran() {
  if kept && grep -qF -- "$2" "$TMP/out"; then
    pass "$1"
  else
    fail "$1: $(cat "$TMP/out" "$TMP/store.deleted" 2>/dev/null)"
  fi
}
for stack in --production ''; do
  aside true ${stack:+"$stack"}
  aside_ran "a CI run ${stack:-of the alpha compose} keeps a committed release" 'pinned core image'
done
aside '' --production
aside_ran "off CI a committed release is refused and kept" 'remove it first'

# golive_reads, with alpha-selftest.sh's own helpers stood in for.
. "$DIR/alpha-selftest-lib.sh"
section() { :; }
die() { printf '%s\n' "$1"; exit 1; }
check() {
  local name="$1"
  shift
  "$@" || die "$name"
}
zones="pit lumber quarry plots"
env_of() { printf '%s\nRIFTAL_LEVEL_ZONES=%s\n' "$env_ok" "$zones"; }
version_line="[12:00:00] [Server thread/INFO]: Starting Minecraft: Bedrock Edition server version v26.70"
prune_line="log archive: the newest 10 are kept, checked every 3600s"
debug_line="[12:00:00] [Server thread/DEBUG]: Server unique id: 00000000-0000-0000-0000-000000000000"
prepared() { printf '[12:00:01] [Server thread/INFO]: Preparing world "%s"\n' "$@"; }
fixture boot "$version_line" "$closed" "$prune_line" "$debug_line" "$(prepared lumber quarry plots pit)"
# $1 the yml the stub reads out of the instance, $2 the client transcript.
reads() (
  : >"$TMP/log"
  export STUB_LOG="$TMP/log" STUB_YML="$1" STUB_CLIENT="$2" STUB_SERVER="$TMP/server"
  export STUB_PONG="${STUB_PONG-$pong_ok}" STUB_UDP="${STUB_UDP-$udp_idle}"
  PATH="$TMP/bin:$PATH" DEVTOOLS_IMAGE=riftal-devtools:x golive_reads abc "${BOOT_LOG:-$TMP/boot}" "$TMP"
)
# $1 one VAR=value for the stubs, then reads' arguments.
reads_with() (
  export "$1"
  shift
  "$@"
)
fixture boot-nodebug "$version_line" "$closed" "$prune_line" "$(prepared lumber quarry plots pit)"
fixture boot-daily "$version_line" "$closed" "${prune_line/3600s/86400s}" "$debug_line" "$(prepared lumber quarry plots pit)"
fixture boot-noplots "$version_line" "$closed" "$prune_line" "$debug_line" "$(prepared lumber quarry pit)"
fixture boot-generated "$version_line" "$closed" "$prune_line" "$debug_line" "$(prepared lumber quarry plots pit)" \
  "[12:00:02] [Server thread/INFO]: [World Provider: plots] Generating spawn terrain: 1 / 289 (0%)"
fixture boot-twice "$version_line" "$closed" "$prune_line" "$debug_line" "$(prepared lumber quarry plots pit plots)"
expect "every listed zone prepared once and none generated passes" accept levels_check "$TMP/boot" "pit lumber quarry plots"
expect "a zone the definition lists and the log never prepared is refused" refuse levels_check "$TMP/boot-noplots" "pit lumber quarry plots"
expect "a zone prepared twice is refused" refuse levels_check "$TMP/boot-twice" "pit lumber quarry plots"
expect "a Generating spawn terrain line is refused" refuse levels_check "$TMP/boot-generated" "pit lumber quarry plots"
expect "a log that prepared more than the definition lists passes" accept levels_check "$TMP/boot" "pit"
expect "a zone that is only a prefix of a prepared one is refused" refuse levels_check "$TMP/boot" "plot"
expect "no zones at all is refused" refuse levels_check "$TMP/boot" ""
expect "a blank zone list is refused" refuse levels_check "$TMP/boot" "  "

expect "the live reads pass" accept reads "$yml" "$TMP/client"
logged "--network container:abc" && logged "/refused-login.js v26.70 RiftalRefused" \
  && pass "the client runs in the instance's namespace with the booted version" || fail "client flags: $(cat "$TMP/log")"
expect "a live read fails on another advertised address" refuse reads "${yml/127.0.0.1/10.0.0.9}" "$TMP/client"
expect "a live read fails on a client that got in" refuse reads "$yml" "$TMP/client-in"
expect "a live read fails on the wrong player limit" refuse reads_with STUB_PONG="${pong_ok/;21;/;1869;}" reads "$yml" "$TMP/client"
expect "a live read fails on a daily prune" refuse reads_with BOOT_LOG="$TMP/boot-daily" reads "$yml" "$TMP/client"
expect "a live read fails on a 22nd socket in the range" refuse reads_with STUB_UDP="$udp_full"$'\n'"$(udp_row 2 19150 333 0)" reads "$yml" "$TMP/client"
expect "a live read passes with a connection's socket open" accept reads_with STUB_UDP="$udp_one" reads "$yml" "$TMP/client"
expect "a live read fails on a boot log with no debug line" refuse reads_with BOOT_LOG="$TMP/boot-nodebug" reads "$yml" "$TMP/client"
expect "a live read fails on a boot log that never prepared the plots level" refuse reads_with BOOT_LOG="$TMP/boot-noplots" reads "$yml" "$TMP/client"
expect "a live read fails on a boot log with a generated level" refuse reads_with BOOT_LOG="$TMP/boot-generated" reads "$yml" "$TMP/client"
grep -qE -- '--privileged|--device|--cap-add|--network[= ]host|--pid[= ]host| -p |--publish' \
  "$DIR/release-rehearsal.sh" "$DIR/release-rehearsal-lib.sh" "$DIR/deploy-rehearsal.sh" \
  && fail "a forbidden docker flag is named" || pass "no privileged, device, capability, host namespace or publish flag"

if [ "$FAILURES" -ne 0 ]; then
  printf '%s check(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all checks passed\n'

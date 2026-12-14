#!/usr/bin/env bash
# Self-test for rollback-check.sh (riftal-infra#1426). A fake container runtime
# keeps each daemon as a directory and starts nothing. Every case is a fresh
# daemon with tags N and N-1 and runs the real script with the window cut to a
# second, so it proves the script's logic, not a real engine's behavior.
# ROLLBACK_CHECK names another copy of the script to test.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${ROLLBACK_CHECK:-$DIR/rollback-check.sh}"

FAILURES=0
PASSES=0
EXPECTED_ASSERTIONS=44
pass() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '::error::%s\n' "$1"; FAILURES=$((FAILURES + 1)); }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cat >"$work/runtime" <<'EOF'
#!/usr/bin/env bash
d="${FAKE_DAEMON:?}"
printf '%s\n' "$*" >>"$d/calls"
san() { printf '%s' "${1//[\/:@]/_}"; }
find_image() {
  local i
  case "$1" in
    sha256:*) for i in "$d"/images/*; do [ "sha256:$(<"$i/id")" = "$1" ] && { printf '%s' "$i"; return; }; done; return 1 ;;
    *) [ -d "$d/images/$(san "$1")" ] && printf '%s' "$d/images/$(san "$1")" ;;
  esac
}
fault() { [ -f "$d/fault/$1" ] && [[ "$2" == *"$(<"$d/fault/$1")"* ]]; }
bump() { local f="$d/containers/$1/$2" n=0; [ ! -f "$f" ] || n="$(<"$f")"; n=$((n + 1)); echo "$n" >"$f"; echo "$n"; }
case "$1 ${2:-}" in
  "image inspect")
    i="$(find_image "$5")" || exit 1
    case "$4" in
      '{{.Id}}') echo "sha256:$(<"$i/id")" ;;
      '{{index .Config.Labels "'*) key="${4#*\"}"; key="${key%\"*}"; if [ -f "$i/labels/$key" ]; then echo "$(<"$i/labels/$key")"; else echo; fi ;;
      *RepoDigests*) cat "$i/repodigests" ;;
    esac ;;
  "network create") [ ! -f "$d/fault/network" ] || exit 1; mkdir -p "$d/networks"; : >"$d/networks/$4" ;;
  "network rm") rm -f "$d/networks/$3" ;;
  "volume create") mkdir -p "$d/volumes/$3" ;;
  "volume rm") shift 2; for v in "$@"; do rm -rf "$d/volumes/$v"; done ;;
  "stop -t") c="$d/containers/$4"; [ -d "$c" ] || exit 1
    fault noshutdown "$(<"$c/image")" || echo 'Stopping other threads' >>"$c/log"
    echo exited >"$c/status" ;;
  "rm -v") rm -rf "$d/containers/$3" ;;
  "logs "*) c="$d/containers/$2"
    if fault logs "$(<"$c/image")" && [ "$(cat "$c/hcalls" 2>/dev/null || echo 0)" -gt 1 ]; then exit 1; fi
    cat "$c/log" ;;
  "inspect --format")
    c="$d/containers/$4"; [ -d "$c" ] || exit 1; img="$(<"$c/image")"
    case "$3" in
      '{{.Image}}')
        n="$(bump "$4" imgcalls)"
        if fault wrongid "$img" || { fault idchange "$img" && [ "$n" -gt 1 ]; }; then echo "sha256:$(printf 'f%.0s' {1..64})"
        else echo "sha256:$(<"$(find_image "$img")/id")"; fi ;;
      '{{.RestartCount}}') n="$(bump "$4" rccalls)"; if fault restart "$img" && [ "$n" -gt 1 ]; then echo 1; else echo 0; fi ;;
      '{{.State.StartedAt}}') n="$(bump "$4" stcalls)"; if fault started "$img" && [ "$n" -gt 1 ]; then echo "t$n"; else echo t1; fi ;;
      '{{.State.Status}}') echo "$(<"$c/status")" ;;
      '{{if .State.Health}}'*) n="$(bump "$4" hcalls)"; if fault unhealthy "$img" && [ "$n" -gt 1 ]; then echo unhealthy; else echo "$(<"$c/health")"; fi ;;
    esac ;;
  "exec -e")
    [ -d "$d/containers/$4" ] || exit 1
    case "$5" in
      mysqladmin) exit 0 ;;
      mysql)
        sqltext="${@: -1}"
        if [[ "$sqltext" == *"INSERT INTO"* ]]; then
          vals="${sqltext#*VALUES (}"; vals="${vals//[\'\),]/}"; echo "$vals" >>"$d/db"
        elif [[ "$sqltext" == *"SELECT value"* ]]; then
          tag="${sqltext#*tag = \'}"; tag="${tag%\'*}"
          fault lose_db "" || sed -n "s/^$tag //p" "$d/db"
        fi ;;
    esac ;;
  "run "*)
    all="$*"
    if [[ "$all" == *run-migrations.sh* ]]; then
      [ -f "$d/fault/migrate" ] && { echo 'migration 0001 failed'; exit 1; }
      echo 'nothing pending'
    elif [[ "$all" == *"--entrypoint bash"* ]]; then
      vol="$(grep -o '[a-z_0-9]*:/data' <<<"$all" | head -n 1)"; vol="${vol%%:*}"
      mkdir -p "$d/volumes/$vol"; printf '%s\n' "$MARKER" >"$d/volumes/$vol/marker"
    elif [[ "$all" == *"--entrypoint cat"* ]]; then
      vol="$(grep -o '[a-z_0-9]*:/data' <<<"$all" | head -n 1)"; vol="${vol%%:*}"
      [ -f "$d/fault/lose_data" ] && exit 1
      cat "$d/volumes/$vol/marker"
    else
      shift 2; name=""
      while [ "$#" -gt 1 ]; do
        case "$1" in --name) name="$2" ;; esac
        shift
      done
      img="$1"; c="$d/containers/$name"; mkdir -p "$c"
      printf '%s' "$img" >"$c/image"; echo running >"$c/status"
      case "$img" in
        mysql@*) : >"$c/log"; : >"$c/health" ;;
        *waterdog*) echo 'proxy up' >"$c/log"; : >"$c/health" ;;
        *) echo '[Server thread/INFO]: Done (1.0s)!' >"$c/log"; echo healthy >"$c/health"
           if fault dirty "$img"; then echo '[Server thread/ERROR]: Uncaught exception' >>"$c/log"; fi ;;
      esac
    fi ;;
  *) exit 3 ;;
esac
EOF
chmod +x "$work/runtime"

hexid() { printf "$1%.0s" {1..64}; }
GRANTS="$(hexid 3)"
MIGS="$(hexid 6)"
MYSQL_DIGEST="$(sed -n 's/^    image: mysql@sha256:\([0-9a-f]\{64\}\)$/\1/p' "$DIR/production/compose.yaml")"
[ -n "$MYSQL_DIGEST" ] || { printf '::error::no mysql digest in the production compose\n'; exit 1; }

# $1 daemon, $2 ref, $3 id, then label=value pairs.
mkimage() {
  local d="$1" ref="$2" id="$3" kv i
  shift 3
  i="$d/images/${ref//[\/:@]/_}"
  mkdir -p "$i/labels"
  printf '%s\n' "$id" >"$i/id"
  for kv in "$@"; do printf '%s\n' "${kv#*=}" >"$i/labels/${kv%%=*}"; done
}
# $1 daemon, $2 slot name, $3 date, $4 two hex digits, the game and infra commits, $5 and $6 the digits of the release and ops image ids.
mkrelease() {
  local d="$1" slot="$2" date="$3" c="$4" tag rid bid game infra
  tag="$date-core1234567-game$(printf "${c:0:1}%.0s" {1..7})-infra$(printf "${c:1:1}%.0s" {1..7})"
  rid="$(hexid "$5")"
  bid="$(hexid "$6")"
  game="$(printf "${c:0:1}%.0s" {1..40})"
  infra="$(printf "${c:1:1}%.0s" {1..40})"
  mkimage "$d" "rt/pocketmine-mp:$tag" "$rid" \
    org.riftal.core-image=local-pocketmine-mp:1234567890123456789012345678901234567890 \
    org.riftal.phars=a=1 org.riftal.script-plugins=b=2 org.riftal.resource-packs=c=3 \
    org.riftal.game-commit="$game" org.riftal.infra-commit="$infra" org.riftal.grants-sha256="$GRANTS" \
    org.riftal.world-index-sha256="$(hexid 5)" org.riftal.levels=pit=aa:bb org.riftal.feedback-worker="$(hexid 9)" org.riftal.backup-image="sha256:$bid"
  mkimage "$d" "rt/backup:$tag" "$bid" \
    org.riftal.infra-commit="$infra" org.riftal.game-commit="$game" org.riftal.grants-sha256="$GRANTS" \
    org.riftal.migrations-sha256="$MIGS" org.riftal.ops-sha256="$(hexid 7)"
  mkdir -p "$d/$slot"
  printf 'R_ID=%s\nB_ID=%s\nARCHIVE_SHA256=%s\n' "$rid" "$bid" "$(hexid 8)" >"$d/$slot/record"
  printf 'R_REF=rt/pocketmine-mp:%s\nB_REF=rt/backup:%s\nSAVE_STORE=graphdriver-overlay2\n' "$tag" "$tag" >"$d/$slot/meta"
  eval "TAG_${slot//-/_}=$tag"
}
# $1 daemon, $2 slot, $3 date, $4 two hex digits, $5 id digit. A proxy image.
mkproxy() {
  local d="$1" slot="$2" date="$3" w="$4" idd="$5" wd inf
  wd="$(printf "${w:0:1}%.0s" {1..40})"
  inf="$(printf "${w:1:1}%.0s" {1..40})"
  PTAG="$date-waterdog${wd:0:7}-infra${inf:0:7}"
  mkimage "$d" "rt/waterdog:$PTAG" "$(hexid "$idd")" org.riftal.waterdog-commit="$wd" org.riftal.infra-commit="$inf"
  eval "PREF_$slot=rt/waterdog:$PTAG PID_$slot=$(hexid "$idd")"
}

# Sets D to a new daemon holding tag N-1 and tag N.
fresh() {
  local d
  d="$(mktemp -d "$work/daemon.XXXXXX")"
  mkdir -p "$d/images" "$d/fault" "$d/containers"
  mkimage "$d" "mysql@sha256:$MYSQL_DIGEST" "$(hexid 9)"
  printf 'mysql@sha256:%s\n' "$MYSQL_DIGEST" >"$d/images/mysql_sha256_$MYSQL_DIGEST/repodigests"
  mkrelease "$d" rel-p 2026-12-01 ab 1 a
  mkrelease "$d" rel-n 2026-12-02 cd 2 b
  D="$d"
}

n=0
# $1 the daemon, then VAR=value pairs. Sets OUT, STATUS and EV.
check() {
  local d="$1"
  shift
  n=$((n + 1))
  EV="$work/ev-$n"
  STATUS=0
  OUT="$(env ROLLBACK_SELFTEST=1 ROLLBACK_WINDOW_SECONDS=1 ROLLBACK_POLL_SECONDS=1 ROLLBACK_BOOT_SECONDS=3 \
    CONTAINER_RUNTIME="$work/runtime" FAKE_DAEMON="$d" "$@" bash "$SCRIPT" "$d/rel-n" "$d/rel-p" "$EV" 2>&1)" || STATUS=$?
}
# $1 name, $2 expected exit status, $3 text the output holds.
expect() {
  if [ "$STATUS" -ne "$2" ]; then fail "$1: exit $STATUS, expected $2: $OUT"
  elif [[ "$OUT" != *"$3"* ]]; then fail "$1: output lacks \"$3\": $OUT"
  else pass "$1"; fi
}
# $1 name, $2 a daemon, $3 text the daemon's call log holds, or "!text" for one it must not hold.
calls_have() {
  if [[ "$3" == '!'* ]]; then
    if grep -qE -- "${3#!}" "$2/calls"; then fail "$1: a call matches ${3#!}"; else pass "$1"; fi
  elif grep -qE -- "$3" "$2/calls"; then pass "$1"; else fail "$1: no call matches $3"; fi
}
# $1 name, $2 a daemon. Passes when nothing the run created is left.
left_nothing() {
  local left
  left="$(find "$2/containers" "$2/volumes" "$2/networks" -mindepth 1 2>/dev/null)"
  if [ -z "$left" ]; then pass "$1"; else fail "$1: $left"; fi
}

printf '== a clean rollback\n'
fresh; d="$D"
check "$d"
expect "the verdict names both tags and the skip" 0 "ROLLBACK CHECK PASS: $TAG_rel_n to $TAG_rel_p, proxy image SKIPPED"
expect "the running id is read against the record" 0 "running image id sha256:$(hexid 2) equals the recorded id"
expect "the labels are printed" 0 "org.riftal.grants-sha256=$GRANTS"
expect "both markers come back after the round trip" 0 "database row under $TAG_rel_n survived"
left_nothing "no container, volume or network is left" "$d"
calls_have "the instance runs under 2g and 2 CPUs" "$d" 'run -d --name riftal_smoke_rb_[0-9]+_instance .*-m 2g --cpus 2 '
calls_have "MySQL runs under 1g and 1 CPU" "$d" 'run -d --name riftal_smoke_rb_[0-9]+_mysql .*-m 1g --cpus 1 '
calls_have "the migration run carries a login for each plugin that has one" "$d" 'run --rm .*-e RIFTAL_DB_PASSWORD_MINES .*run-migrations\.sh'
for call in 'run -d --name riftal_smoke_rb_[0-9]+_instance ' 'run --rm .*run-migrations\.sh'; do
  missing=""
  for login in ACCOUNTS EFFECTS ITEMS; do
    grep -E -- "$call" "$d/calls" | grep -qF -- "-e RIFTAL_DB_PASSWORD_$login " || missing+=" $login"
  done
  if [ -z "$missing" ]; then pass "every instance's logins are on: $call"; else fail "$call lacks$missing"; fi
done
calls_have "no login is provisioned for RiftalAnvil, RiftalLogo or RiftalEnchants" "$d" '!RIFTAL_DB_PASSWORD_(ANVIL|LOGO|ENCHANTS)'
calls_have "nothing is published" "$d" '!(^| )(-p|--publish)[ =]'
calls_have "nothing is privileged or on the host network" "$d" '!--privileged|--network host|--cap-add'
calls_have "no container, volume or network lacks the smoke prefix" "$d" '!(--name|network create --internal|volume create) [^r]'
[ -s "$EV/instance-n.log" ] && [ -s "$EV/instance-prev.log" ] && [ -s "$EV/report.txt" ] && pass "the evidence directory holds the report and both logs" || fail "evidence missing in $EV"

printf '== the proxy image\n'
fresh; d="$D"
mkproxy "$d" N 2026-12-02 12 4
mkproxy "$d" P 2026-12-01 34 5
check "$d" PROXY_REF_N="$PREF_N" PROXY_ID_N="$PID_N" PROXY_REF_PREV="$PREF_P" PROXY_ID_PREV="$PID_P"
expect "a named proxy pair is deployed and passes" 0 "ROLLBACK CHECK PASS: $TAG_rel_n to $TAG_rel_p"
expect "the proxy labels are read back" 0 "org.riftal.waterdog-commit="
check "$d" PROXY_REF_N="$PREF_N" PROXY_ID_N="$PID_N" PROXY_REF_PREV="$PREF_P"
expect "a proxy named in part is refused" 2 "needs all four of PROXY_REF_N"
printf 'f%.0s' {1..40} >"$d/images/${PREF_N//[\/:@]/_}/labels/org.riftal.waterdog-commit"
check "$d" PROXY_REF_N="$PREF_N" PROXY_ID_N="$PID_N" PROXY_REF_PREV="$PREF_P" PROXY_ID_PREV="$PID_P"
expect "a waterdog label that disagrees with the tag fails" 1 "org.riftal.waterdog-commit is"

printf '== the running container is not what the record names\n'
fresh; d="$D"
echo "$TAG_rel_n" >"$d/fault/wrongid"
check "$d"
expect "a running id other than the recorded one fails" 1 "runs image sha256:$(printf 'f%.0s' {1..64}) and the record holds sha256:$(hexid 2)"
left_nothing "a failed run still removes what it made" "$d"
fresh; d="$D"
for kind in pocketmine-mp backup; do printf "f%.0s" {1..40} >"$d/images/rt_${kind}_$TAG_rel_n/labels/org.riftal.game-commit"; done
check "$d"
expect "a game-commit label that disagrees with the tag fails" 1 "org.riftal.game-commit is"
fresh; d="$D"
for kind in pocketmine-mp backup; do printf "e%.0s" {1..40} >"$d/images/rt_${kind}_$TAG_rel_n/labels/org.riftal.infra-commit"; done
check "$d"
expect "an infra-commit label that disagrees with the tag fails" 1 "org.riftal.infra-commit is"
fresh; d="$D"
printf 'local-pocketmine-mp:%s\n' "$(printf 'e%.0s' {1..40})" >"$d/images/rt_pocketmine-mp_$TAG_rel_n/labels/org.riftal.core-image"
check "$d"
expect "a core-image label that disagrees with the tag fails" 1 "org.riftal.core-image is"

printf '== the rollback window\n'
fresh; d="$D"
echo "$TAG_rel_p" >"$d/fault/restart"
check "$d"
expect "a restart in the window fails" 1 "RestartCount went from 0 to 1"
fresh; d="$D"
echo "$TAG_rel_p" >"$d/fault/started"
check "$d"
expect "a changed StartedAt fails" 1 "StartedAt went from t1"
fresh; d="$D"
echo "$TAG_rel_p" >"$d/fault/idchange"
check "$d"
expect "an image id that moves in the window fails" 1 "image id is sha256:"
fresh; d="$D"
echo "$TAG_rel_p" >"$d/fault/unhealthy"
check "$d"
expect "a release instance that turns unhealthy in the window fails" 1 "not healthy in the window"
fresh; d="$D"
echo "$TAG_rel_p" >"$d/fault/dirty"
check "$d"
expect "a severe log line fails" 1 "log holds a severe line"
fresh; d="$D"
echo "$TAG_rel_n" >"$d/fault/noshutdown"
check "$d"
expect "an instance that logs no shutdown line fails" 1 "stopped without logging"

printf '== state written under N\n'
fresh; d="$D"
: >"$d/fault/lose_data"
check "$d"
expect "a lost data marker fails" 1 "instance data marker is"
fresh; d="$D"
: >"$d/fault/lose_db"
check "$d"
expect "a lost database row fails" 1 "database row under $TAG_rel_n is"
fresh; d="$D"
: >"$d/fault/migrate"
check "$d"
expect "a failed migration run fails" 1 "run-migrations.sh failed"
fresh; d="$D"
: >"$d/fault/network"
check "$d"
expect "a network that cannot be created fails" 1 "FAIL: network"
[[ "$OUT" != *"ROLLBACK CHECK PASS"* ]] && pass "a rehearsal that deployed nothing prints no pass" || fail "a pass was printed: $OUT"
fresh; d="$D"
echo "$TAG_rel_p" >"$d/fault/logs"
check "$d"
expect "a log that cannot be read fails" 1 "log could not be read"

printf '== refusals\n'
fresh; d="$D"
printf '%s\n' "$(hexid e)" >"$d/images/rt_backup_$TAG_rel_n/labels/org.riftal.migrations-sha256"
check "$d"
expect "tags that differ in migrations are refused and point at the runbook" 2 "When a restore is a rollback"
calls_have "a coupled pair starts nothing" "$d" "!^(run|network|volume create)"
fresh; d="$D"
printf '%s\n' "$(hexid e)" >"$d/images/rt_pocketmine-mp_$TAG_rel_n/labels/org.riftal.grants-sha256"
printf '%s\n' "$(hexid e)" >"$d/images/rt_backup_$TAG_rel_n/labels/org.riftal.grants-sha256"
check "$d"
expect "tags that differ in grants.sql are refused" 2 "differ in: grants.sql"
fresh; d="$D"
check "$d" ROLLBACK_SELFTEST=
expect "a window under 600 s without the selftest switch is refused" 2 "under the spec's 600 s window"
fresh; d="$D"
rm -rf "$d/images/rt_pocketmine-mp_$TAG_rel_p"
check "$d"
expect "a tag that is not loaded is refused" 2 "is not loaded on this daemon"
fresh; d="$D"
printf '%s\n' "$(hexid 7)" >"$d/images/rt_pocketmine-mp_$TAG_rel_n/id"
check "$d"
expect "an image whose id is not the recorded one is refused" 2 "the record holds"
fresh; d="$D"
rm -rf "$d/rel-p"
cp -r "$d/rel-n" "$d/rel-p"
check "$d"
expect "N and N-1 being one tag is refused" 2 "are both"
fresh; d="$D"
printf 'POCKETMINE_ARGS=--xbox-auth=false --level-name=pit\nRIFTAL_DB_HOST=mysql\nRIFTAL_DB_SCHEMA=s\n' >"$work/off.env"
check "$d" INSTANCE_ENV="$work/off.env"
expect "an instance definition with Xbox authentication off is refused" 2 "does not run --xbox-auth=true"

printf '\n%s passed, %s failed\n' "$PASSES" "$FAILURES"
if [ "$FAILURES" -ne 0 ]; then exit 1; fi
if [ "$PASSES" -ne "$EXPECTED_ASSERTIONS" ]; then
  printf '::error::%s assertions ran and %s were expected; a case did not run\n' "$PASSES" "$EXPECTED_ASSERTIONS"
  exit 1
fi

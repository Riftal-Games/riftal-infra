#!/usr/bin/env bash
# Rehearses an image rollback under the production topology (riftal-infra#1426,
# spec 016 criterion 3): MySQL and one release instance with Xbox authentication
# on, and the proxy image when there is one.
#
#   rollback-check.sh <release dir N> <release dir N-1> <evidence dir>
#
# Each release dir is what transfer-images.sh save wrote, and both tags are
# loaded on this daemon. The check deploys N, confirms the running image id is
# the record's and the labels match the tag, writes a marker into /data and a row
# into MySQL, redeploys N-1 the same way, holds the verification window, and
# reads both markers back. Tags whose ops images carry another grants.sql or
# migrations set are refused before anything starts: that rollback is
# ROLLOUT.md, "When a restore is a rollback".
#
# The proxy image is checked when PROXY_REF_N, PROXY_ID_N, PROXY_REF_PREV and
# PROXY_ID_PREV are all set (tags <date>-waterdog<7>-infra<7>). With none set the
# report says "proxy image: SKIPPED"; with only some set the check is refused.
#
# Optional: CONTAINER_RUNTIME (default docker), INSTANCE_ENV (default
# instances/alpha/instance.env, which must run --xbox-auth=true), MYSQL_IMAGE
# (default the digest of deploy/production/compose.yaml),
# ROLLBACK_WINDOW_SECONDS (default the spec's 600; less is refused unless
# ROLLBACK_SELFTEST=1), ROLLBACK_POLL_SECONDS (5) and ROLLBACK_BOOT_SECONDS (300).
#
# Everything created is named riftal_smoke_rb_<pid>_*, publishes no port and
# sits on an --internal network. Containers stop with docker stop (SIGTERM, 60 s)
# and the instance's log must carry its shutdown line. Exit 0 is ROLLBACK CHECK
# PASS, 1 FAIL, 2 REFUSED.
#
# Sourcing this file defines the functions and runs nothing.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/transfer-images.sh"

REL_TAG_RE='^([0-9]{4}-[0-9]{2}-[0-9]{2})-core([0-9a-f]{7})-game([0-9a-f]{7})-infra([0-9a-f]{7})$'
PROXY_TAG_RE='^([0-9]{4}-[0-9]{2}-[0-9]{2})-waterdog([0-9a-f]{7})-infra([0-9a-f]{7})$'
SEVERE='(EMERGENCY|ALERT|CRITICAL|ERROR)\]|Uncaught |Fatal error|^start-release.sh:|RIFTAL BOOT LOOP'
SHUTDOWN_LINE='Stopping other threads'
MARKER_FILE=/data/riftal-rollback-marker
FMT_IMAGE='{{.Image}}'
FMT_RESTARTS='{{.RestartCount}}'
FMT_STARTED='{{.State.StartedAt}}'
FMT_STATUS='{{.State.Status}}'
FMT_HEALTH='{{if .State.Health}}{{.State.Health.Status}}{{end}}'

declare -A REL_N REL_P PRX_N PRX_P BASE_RC BASE_STARTED EXPECT_ID KIND_OF
FAILS=0
REPORT=""
CREATED=()
VOLS=()
NET=""

say() {
  printf '%s\n' "$*"
  [ -z "$REPORT" ] || printf '%s\n' "$*" >>"$REPORT"
}

refuse() {
  say "ROLLBACK CHECK REFUSED: $1"
  exit 2
}

bad() {
  say "FAIL: $1"
  FAILS=$((FAILS + 1))
}

nap() { sleep "$POLL"; }

cinfo() { rt inspect --format "$2" "$1"; }

# $1 a file, $2 a KEY. Prints the last value the file gives it.
env_value() { sed -n "s/^$2=//p" "$1" | tail -n 1; }

secret() { od -An -N24 -tx1 /dev/urandom | tr -d ' \n'; }

# $1 a release dir, $2 the name of an associative array. Fills r_ref, b_ref,
# r_id, b_id and tag after checking the record, the tag and the daemon agree.
load_release() {
  local dir="$1" got kind
  local -n out="$2"
  read_keyed "$dir/record" R_ID B_ID ARCHIVE_SHA256 || refuse "$dir has no complete record"
  out[r_id]="$(hex64 "$REC_R_ID")" || refuse "$dir record R_ID is not 64 hex digits"
  out[b_id]="$(hex64 "$REC_B_ID")" || refuse "$dir record B_ID is not 64 hex digits"
  read_keyed "$dir/meta" R_REF B_REF SAVE_STORE || refuse "$dir has no complete meta"
  out[r_ref]="$REC_R_REF"
  out[b_ref]="$REC_B_REF"
  out[tag]="${out[r_ref]##*:}"
  [ "${out[b_ref]##*:}" = "${out[tag]}" ] || refuse "$dir names two different tags"
  [[ "${out[tag]}" =~ $REL_TAG_RE ]] || refuse "tag ${out[tag]} is not <date>-core<7>-game<7>-infra<7>"
  for kind in r b; do
    tagged_ref "${out[${kind}_ref]}" || refuse "${out[${kind}_ref]} is not an immutable tag"
    got="$(image_id "${out[${kind}_ref]}")" || refuse "${out[${kind}_ref]} is not loaded on this daemon"
    [ "$got" = "${out[${kind}_id]}" ] || refuse "${out[${kind}_ref]} is sha256:$got here and the record holds sha256:${out[${kind}_id]}"
  done
  pair_check "${out[r_ref]}" "${out[b_ref]}" || refuse "${out[r_ref]} and ${out[b_ref]} fail the pair check"
}

# $1 and $2 the N and N-1 release arrays' names.
refuse_coupled() {
  local -n n="$1" p="$2"
  local what=""
  [ "$(image_label "${n[r_ref]}" org.riftal.grants-sha256)" = "$(image_label "${p[r_ref]}" org.riftal.grants-sha256)" ] || what+=" grants.sql"
  [ "$(image_label "${n[b_ref]}" org.riftal.migrations-sha256)" = "$(image_label "${p[b_ref]}" org.riftal.migrations-sha256)" ] || what+=" migrations"
  [ -z "$what" ] || refuse "${n[tag]} and ${p[tag]} differ in:$what. That rollback is not a tag swap; follow deploy/ROLLOUT.md, \"When a restore is a rollback\""
}

# $1 N or PREV, $2 the array to fill with ref, tag and id.
load_proxy_slot() {
  local ref_var="PROXY_REF_$1" id_var="PROXY_ID_$1" got
  local -n out="$2"
  tagged_ref "${!ref_var}" || refuse "${!ref_var} is not an immutable tag"
  out[ref]="${!ref_var}"
  out[tag]="${!ref_var##*:}"
  [[ "${out[tag]}" =~ $PROXY_TAG_RE ]] || refuse "proxy tag ${out[tag]} is not <date>-waterdog<7>-infra<7>"
  out[id]="$(hex64 "${!id_var}")" || refuse "$id_var is not 64 hex digits"
  got="$(image_id "${out[ref]}")" || refuse "${out[ref]} is not loaded on this daemon"
  [ "$got" = "${out[id]}" ] || refuse "${out[ref]} is sha256:$got here and $id_var holds sha256:${out[id]}"
}

# Returns 1 and says so when no proxy image is named, so the caller skips it.
load_proxy() {
  local set=0 var
  for var in PROXY_REF_N PROXY_ID_N PROXY_REF_PREV PROXY_ID_PREV; do [ -z "${!var:-}" ] || set=$((set + 1)); done
  if [ "$set" -eq 0 ]; then
    say "proxy image: SKIPPED, no proxy image exists (riftal-infra#2); set PROXY_REF_N, PROXY_ID_N, PROXY_REF_PREV and PROXY_ID_PREV to check it"
    return 1
  fi
  [ "$set" -eq 4 ] || refuse "the proxy check needs all four of PROXY_REF_N, PROXY_ID_N, PROXY_REF_PREV and PROXY_ID_PREV"
  load_proxy_slot N PRX_N
  load_proxy_slot PREV PRX_P
}

# $1 release or proxy, $2 the running image id, $3 its tag. Prints the labels
# read back from the running image. The tag's parts, as capture groups 2 and up
# of its pattern, must start the labels named beside them.
check_labels() {
  local img="sha256:$2" tag="$3" pair label value part
  local -a pairs extra
  if [ "$1" = release ]; then
    [[ "$tag" =~ $REL_TAG_RE ]]
    pairs=(org.riftal.core-image:2 org.riftal.game-commit:3 org.riftal.infra-commit:4)
    extra=(org.riftal.phars org.riftal.grants-sha256)
  else
    [[ "$tag" =~ $PROXY_TAG_RE ]]
    pairs=(org.riftal.waterdog-commit:2 org.riftal.infra-commit:3)
    extra=()
  fi
  for pair in "${pairs[@]}"; do
    label="${pair%:*}"
    part="${BASH_REMATCH[${pair#*:}]}"
    value="$(image_label "$img" "$label")"
    say "    $label=$value"
    value="${value##*:}"
    if [ "${#value}" -lt 7 ] || [ "${value:0:7}" != "$part" ]; then
      bad "$tag: $label is \"$value\" and the tag's part is $part"
    fi
  done
  for label in "${extra[@]}"; do
    value="$(image_label "$img" "$label")"
    say "    $label=$value"
    [ -n "$value" ] || bad "$tag: $label is empty on the running image"
  done
}

# The password variables of the three logins every instance has and of each
# plugin in the definition's roster. RiftalAnvil, RiftalLogo and RiftalEnchants
# have no login or role (NO_LOGIN in images/release/start-release.sh).
login_vars() {
  local name
  printf 'RIFTAL_DB_PASSWORD_%s\n' ACCOUNTS EFFECTS ITEMS
  for name in $(env_value "$INSTANCE_ENV" RIFTAL_PLUGINS); do
    case "$name" in RiftalAnvil | RiftalLogo | RiftalEnchants) continue ;; esac
    printf 'RIFTAL_DB_PASSWORD_%s\n' "$(tr '[:lower:]' '[:upper:]' <<<"${name#Riftal}")"
  done
}

# $1 container, $2 kind. Waits for running, and for healthy where the image has
# a health check; a release instance must also have logged Done.
await_up() {
  local i status health logs
  for ((i = 0; i < TRIES; i++)); do
    status="$(cinfo "$1" "$FMT_STATUS" 2>/dev/null || true)"
    health="$(cinfo "$1" "$FMT_HEALTH" 2>/dev/null || true)"
    if [ "$status" = running ]; then
      if [ "$2" = release ]; then
        logs="$(rt logs "$1" 2>&1 || true)"
        if [ "$health" = healthy ] && grep -q 'Done (' <<<"$logs"; then return 0; fi
      elif [ -z "$health" ] || [ "$health" = healthy ]; then
        return 0
      fi
    fi
    nap
  done
  return 1
}

start_release() {
  local args=() var
  while IFS= read -r var; do args+=(-e "$var"); done < <(login_vars)
  rt run -d --name "$1" --restart on-failure --stop-timeout 60 -m 2g --cpus 2 --network "$NET" \
    --env-file "$INSTANCE_ENV" "${args[@]}" -v "$DATA_VOL:/data" -v "$CAPTURE_VOL:/capture:ro" "$2" >/dev/null
}

start_proxy() {
  rt run -d --name "$1" --restart on-failure --stop-timeout 60 -m 2g --cpus 2 --network "$NET" "$2" >/dev/null
}

# $1 container, $2 kind, $3 ref, $4 recorded id, $5 tag. Starts it, checks the
# running image id and labels, and records what the window compares against.
bring_up() {
  local name="$1" kind="$2" ref="$3" want="$4" tag="$5" got
  CREATED+=("$name")
  say "deploy $tag ($kind) as $name"
  "start_$kind" "$name" "$ref" || { bad "$name did not start from $ref"; return 1; }
  await_up "$name" "$kind" || { bad "$name from $ref was not running and healthy within ${BOOT_WAIT}s"; return 1; }
  got="$(hex64 "$(cinfo "$name" "$FMT_IMAGE")")" || { bad "$name reports no image id"; return 1; }
  if [ "$got" != "$want" ]; then
    bad "$name runs image sha256:$got and the record holds sha256:$want for $tag"
    return 1
  fi
  say "  running image id sha256:$got equals the recorded id"
  check_labels "$kind" "$got" "$tag"
  BASE_RC[$name]="$(cinfo "$name" "$FMT_RESTARTS")"
  [ "${BASE_RC[$name]}" = 0 ] || { bad "$name restarted ${BASE_RC[$name]} time(s) before the window"; return 1; }
  BASE_STARTED[$name]="$(cinfo "$name" "$FMT_STARTED")"
  EXPECT_ID[$name]="$want"
  KIND_OF[$name]="$kind"
}

# $1 container, $2 evidence log name. Stops it, saves its log and removes it.
# A release instance must have logged its shutdown line.
retire() {
  local logs
  rt stop -t 60 "$1" >/dev/null || { bad "$1 did not stop"; return 1; }
  logs="$(rt logs "$1" 2>&1)" || { bad "$1 log could not be read"; return 1; }
  printf '%s\n' "$logs" >"$EVID/$2.log"
  rt rm -v "$1" >/dev/null || { bad "$1 was not removed"; return 1; }
  if [ "${KIND_OF[$1]}" = release ] && ! grep -qF "$SHUTDOWN_LINE" <<<"$logs"; then
    bad "$1 stopped without logging \"$SHUTDOWN_LINE\""
    return 1
  fi
  say "  retired $1, log in $EVID/$2.log"
}

sample() {
  local name="$1" rc started status got health
  status="$(cinfo "$name" "$FMT_STATUS" 2>&1 || true)"
  rc="$(cinfo "$name" "$FMT_RESTARTS" 2>&1 || true)"
  started="$(cinfo "$name" "$FMT_STARTED" 2>&1 || true)"
  got="$(cinfo "$name" "$FMT_IMAGE" 2>&1 || true)"
  health="$(cinfo "$name" "$FMT_HEALTH" 2>&1 || true)"
  [ "$status" = running ] || { bad "$name is $status in the window"; return 1; }
  { [ "${KIND_OF[$name]}" != release ] && [ -z "$health" ]; } || [ "$health" = healthy ] || { bad "$name is \"$health\" and not healthy in the window"; return 1; }
  [ "$rc" = "${BASE_RC[$name]}" ] || { bad "$name RestartCount went from ${BASE_RC[$name]} to $rc"; return 1; }
  [ "$started" = "${BASE_STARTED[$name]}" ] || { bad "$name StartedAt went from ${BASE_STARTED[$name]} to $started"; return 1; }
  [ "$(hex64 "$got" || true)" = "${EXPECT_ID[$name]}" ] || { bad "$name image id is $got in the window"; return 1; }
}

hold_window() {
  local start=$SECONDS name samples=0
  say "rollback window: ${WINDOW}s, sampled every ${POLL}s"
  while :; do
    for name in "$@"; do sample "$name" || return 1; done
    samples=$((samples + 1))
    [ $((SECONDS - start)) -lt "$WINDOW" ] || break
    nap
  done
  say "  $samples samples: running and healthy, RestartCount, StartedAt and image id unchanged"
}

check_logs() {
  local name="$1" logs
  logs="$(rt logs "$name" 2>&1)" || { bad "$name log could not be read"; return 1; }
  printf '%s\n' "$logs" >"$EVID/$2.log"
  if grep -qE "$SEVERE" <<<"$logs"; then
    bad "$name log holds a severe line: $(grep -E "$SEVERE" <<<"$logs" | head -n 1)"
  else
    say "  $name log clean, in $EVID/$2.log"
  fi
}

sql() {
  local statement="$1"
  rt exec -e MYSQL_PWD "$MYSQL" mysql --user=root -N -B -e "$statement"
}

write_markers() {
  local ref="$1" tag="$2"
  NONCE="$(secret)"
  MARKER="$tag $NONCE"
  export MARKER
  rt run --rm --network none --user root -m 1g --cpus 1 -e MARKER -v "$DATA_VOL:/data" \
    --entrypoint bash "$ref" -c "printf '%s\\n' \"\$MARKER\" >$MARKER_FILE && chmod 0644 $MARKER_FILE" >/dev/null \
    || { bad "the data marker was not written"; return 1; }
  sql "CREATE DATABASE IF NOT EXISTS riftal_smoke_rollback; CREATE TABLE IF NOT EXISTS riftal_smoke_rollback.marker (tag VARCHAR(190) PRIMARY KEY, value VARCHAR(64) NOT NULL); INSERT INTO riftal_smoke_rollback.marker VALUES ('$tag', '$NONCE')" >/dev/null \
    || { bad "the database marker was not written"; return 1; }
  say "  markers written under $tag"
}

read_markers() {
  local ref="$1" tag="$2" got
  got="$(rt run --rm --network none --user root -m 1g --cpus 1 -v "$DATA_VOL:/data:ro" --entrypoint cat "$ref" "$MARKER_FILE" 2>&1 || true)"
  if [ "$got" = "$MARKER" ]; then say "  instance data marker survived: $got"; else bad "instance data marker is \"$got\" and was \"$MARKER\""; fi
  got="$(sql "SELECT value FROM riftal_smoke_rollback.marker WHERE tag = '$tag'" 2>&1 || true)"
  if [ "$got" = "$NONCE" ]; then say "  database row under $tag survived"; else bad "database row under $tag is \"$got\" and was \"$NONCE\""; fi
}

cleanup() {
  local name
  for name in "${CREATED[@]}"; do
    rt stop -t 60 "$name" >/dev/null 2>&1 || true
    rt rm -v "$name" >/dev/null 2>&1 || true
  done
  [ "${#VOLS[@]}" -eq 0 ] || rt volume rm "${VOLS[@]}" >/dev/null 2>&1 || true
  [ -z "$NET" ] || rt network rm "$NET" >/dev/null 2>&1 || true
}

setup_stack() {
  local ref="$1" var i
  NET="$PREFIX" MYSQL="${PREFIX}_mysql" DATA_VOL="${PREFIX}_data" CAPTURE_VOL="${PREFIX}_capture"
  MYSQL_VOL="${PREFIX}_mysqldata"
  VOLS=("$DATA_VOL" "$CAPTURE_VOL" "$MYSQL_VOL")
  trap cleanup EXIT
  MYSQL_ROOT_PASSWORD="$(secret)" MYSQL_DATABASE="$SCHEMA" MYSQL_HOST=mysql
  MYSQL_PASSWORD="$MYSQL_ROOT_PASSWORD" MYSQL_PWD="$MYSQL_ROOT_PASSWORD"
  MIGRATIONS_DIR=/opt/riftal/sql/migrations GRANTS_FILE=/opt/riftal/sql/grants.sql
  export MYSQL_ROOT_PASSWORD MYSQL_PASSWORD MYSQL_PWD MYSQL_DATABASE MYSQL_HOST MIGRATIONS_DIR GRANTS_FILE
  while IFS= read -r var; do
    printf -v "$var" '%s' "$(secret)"
    export "${var?}"
  done < <(login_vars)
  rt network create --internal "$NET" >/dev/null || { bad "network $NET was not created"; return 1; }
  for var in "${VOLS[@]}"; do rt volume create "$var" >/dev/null || { bad "volume $var was not created"; return 1; }; done
  CREATED+=("$MYSQL")
  rt run -d --name "$MYSQL" --network "$NET" --network-alias mysql -m 1g --cpus 1 \
    -e MYSQL_ROOT_PASSWORD -e MYSQL_DATABASE -v "$MYSQL_VOL:/var/lib/mysql" "$MYSQL_IMAGE" >/dev/null || { bad "MySQL did not start"; return 1; }
  for ((i = 0; i < TRIES; i++)); do
    rt exec -e MYSQL_PWD "$MYSQL" mysqladmin ping --host=127.0.0.1 --user=root >/dev/null 2>&1 && break
    nap
  done
  [ "$i" -lt "$TRIES" ] || { bad "MySQL did not answer within ${BOOT_WAIT}s"; return 1; }
  local -a pw_args=()
  while IFS= read -r var; do pw_args+=(-e "$var"); done < <(login_vars)
  rt run --rm --network "$NET" -m 1g --cpus 1 -e MYSQL_HOST -e MYSQL_PASSWORD -e MYSQL_DATABASE \
    -e MIGRATIONS_DIR -e GRANTS_FILE "${pw_args[@]}" "$ref" \
    bash /opt/riftal/ops/migrations/run-migrations.sh >"$EVID/migrations.log" 2>&1 \
    || { bad "run-migrations.sh failed, log in $EVID/migrations.log"; return 1; }
  say "database migrated and logins provisioned from the ops image, log in $EVID/migrations.log"
}

# $1 1 when the proxy image is checked.
rehearse() {
  local proxy="$1" rel="${PREFIX}_instance" prx="${PREFIX}_proxy"
  setup_stack "${REL_N[b_ref]}" || return 1
  bring_up "$rel" release "${REL_N[r_ref]}" "${REL_N[r_id]}" "${REL_N[tag]}" || return 1
  [ "$proxy" -eq 0 ] || bring_up "$prx" proxy "${PRX_N[ref]}" "${PRX_N[id]}" "${PRX_N[tag]}" || return 1
  write_markers "${REL_N[r_ref]}" "${REL_N[tag]}" || return 1

  say "rollback to ${REL_P[tag]}"
  if [ "$proxy" -eq 1 ]; then retire "$prx" proxy-n || return 1; fi
  retire "$rel" instance-n || return 1
  bring_up "$rel" release "${REL_P[r_ref]}" "${REL_P[r_id]}" "${REL_P[tag]}" || return 1
  [ "$proxy" -eq 0 ] || bring_up "$prx" proxy "${PRX_P[ref]}" "${PRX_P[id]}" "${PRX_P[tag]}" || return 1
  [ "$FAILS" -eq 0 ] || return 1
  if [ "$proxy" -eq 1 ]; then hold_window "$rel" "$prx" || return 1; else hold_window "$rel" || return 1; fi
  check_logs "$rel" instance-prev
  [ "$proxy" -eq 0 ] || check_logs "$prx" proxy-prev
  read_markers "${REL_P[r_ref]}" "${REL_N[tag]}"
}

run_check() {
  local dir_n="${1:?usage: rollback-check.sh <release dir N> <release dir N-1> <evidence dir>}"
  local dir_p="${2:?missing release dir N-1}" evid="${3:?missing evidence dir}" proxy=0
  read -r -a RUNTIME <<<"${CONTAINER_RUNTIME:-docker}"
  POLL="${ROLLBACK_POLL_SECONDS:-5}"
  BOOT_WAIT="${ROLLBACK_BOOT_SECONDS:-300}"
  WINDOW="${ROLLBACK_WINDOW_SECONDS:-600}"
  INSTANCE_ENV="${INSTANCE_ENV:-$SCRIPT_DIR/../instances/alpha/instance.env}"
  MYSQL_IMAGE="${MYSQL_IMAGE:-$(sed -n 's/^    image: \(mysql@sha256:[0-9a-f]\{64\}\)$/\1/p' "$SCRIPT_DIR/production/compose.yaml")}"
  PREFIX="riftal_smoke_rb_$$"
  for var in POLL BOOT_WAIT WINDOW; do
    [[ "${!var}" =~ ^[0-9]+$ ]] || refuse "$var is not a whole number of seconds"
  done
  [ "$POLL" -ge 1 ] || refuse "ROLLBACK_POLL_SECONDS is 0"
  TRIES=$((BOOT_WAIT / POLL))
  [ "$TRIES" -ge 1 ] || TRIES=1
  if [ "$WINDOW" -lt 600 ] && [ "${ROLLBACK_SELFTEST:-}" != 1 ]; then
    refuse "ROLLBACK_WINDOW_SECONDS $WINDOW is under the spec's 600 s window"
  fi
  if [ -e "$evid" ] && { [ ! -d "$evid" ] || [ -n "$(ls -A "$evid")" ]; }; then
    refuse "$evid exists and is not an empty directory"
  fi
  mkdir -p "$evid"
  EVID="$(cd "$evid" && pwd)"
  REPORT="$EVID/report.txt"
  [ -f "$INSTANCE_ENV" ] || refuse "$INSTANCE_ENV is missing"
  grep -qE '^POCKETMINE_ARGS=(.* )?--xbox-auth=true( |$)' "$INSTANCE_ENV" || refuse "$INSTANCE_ENV does not run --xbox-auth=true"
  SCHEMA="$(env_value "$INSTANCE_ENV" RIFTAL_DB_SCHEMA)"
  [[ "$SCHEMA" =~ ^[A-Za-z0-9_]+$ ]] || refuse "$INSTANCE_ENV has no RIFTAL_DB_SCHEMA"
  [ "$(env_value "$INSTANCE_ENV" RIFTAL_DB_HOST)" = mysql ] || refuse "$INSTANCE_ENV does not name the mysql service as RIFTAL_DB_HOST"
  mysql_check "$MYSQL_IMAGE" || refuse "$MYSQL_IMAGE is not on this daemon"

  load_release "$dir_n" REL_N
  load_release "$dir_p" REL_P
  [ "${REL_N[tag]}" != "${REL_P[tag]}" ] || refuse "N and N-1 are both ${REL_N[tag]}"
  [[ "${REL_N[tag]:0:10}" > "${REL_P[tag]:0:10}" || "${REL_N[tag]:0:10}" = "${REL_P[tag]:0:10}" ]] \
    || refuse "N-1 ${REL_P[tag]} is dated after N ${REL_N[tag]}"
  refuse_coupled REL_N REL_P
  if load_proxy; then proxy=1; fi
  say "rollback check: N ${REL_N[tag]}, N-1 ${REL_P[tag]}"

  rehearse "$proxy" || [ "$FAILS" -gt 0 ] || bad "the rehearsal ended before it finished"
  if [ "$FAILS" -eq 0 ]; then
    say "ROLLBACK CHECK PASS: ${REL_N[tag]} to ${REL_P[tag]}$([ "$proxy" -eq 1 ] || printf ", proxy image SKIPPED"), ${WINDOW}s window"
    return 0
  fi
  say "ROLLBACK CHECK FAIL: $FAILS finding(s)"
  return 1
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  run_check "$@"
fi

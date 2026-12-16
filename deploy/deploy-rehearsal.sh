#!/usr/bin/env bash
# CI only (release-rehearsal.sh, riftal-infra#1829). Runs deploy/riftal-deploy.sh,
# as committed, against a throwaway production stack on the runner's own daemon.
#
#   deploy-rehearsal.sh <refs file> <evidence dir>
#
# The refs file is the one level-venue.sh wrote: N is the release just built and
# N-1 the rollback tag under riftal_smoke_prev/. N-1 runs as the production stack:
# the release's compose files, a secrets file made for the run, throwaway volumes,
# one compose project of its own and the instance published on 127.0.0.1 alone.
# Then, with the script's waits shortened through its RIFTAL_DEPLOY_* variables:
#
#   status, then plan N
#   GREEN: go N must end in DONE, back must return to N-1, and go onto a third
#     image, N with a health check that always fails, must return to N-1 by itself
#   AMBER, or RED for a changed core or levels: go must refuse and change nothing
#
# riftal-deploy.sh finds the running image under RIFTAL_DEPLOY_IMAGE:<tag> and the
# new one under the same name, so N is given a second name beside N-1's, under
# riftal_smoke_prev/. That name, the third image and everything the stack creates
# carry the prefixes release-rehearsal.sh --reap removes, and N keeps its own name.
# Each tag gets a copy of the release's compose files and instance definitions
# with only the image names and tag changed, as the host holds a tree per release.
#
# The feedback worker logs "key read" and "webhook read" for any single run of
# printable characters in its two files, so they hold placeholders that belong to
# no service. The webhook names a host that never resolves.
#
# Writes <evidence dir>/result, one line for the release record. Exit 0 is a pass.
# Sourcing this file defines the functions and runs nothing.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
DEPLOY_SCRIPT="${DEPLOY_SCRIPT:-$DIR/riftal-deploy.sh}"
IMG=riftal_smoke_prev/pocketmine-mp
OPS=riftal_smoke_prev/backup
PROJECT="riftal_smoke_rb_dep_$$"
BOOT_WAIT=120
# Core and levels are release differences; every other RED reason can come from
# how this step builds its trees.
RED_ALLOWED=('red: the core image differs' 'red: the levels differ')
EVID="" WORK="" FB="" STATE="" TREE_P="" TREE_N="" TREE_X="" TAG_N="" TAG_P="" TAG_X="" OUT="" RC=0

mask() { sed -E 's/([0-9]{1,3}\.){3}[0-9]{1,3}/x.x.x.x/g' | cut -c1-240; }
secret() { od -An -N24 -tx1 /dev/urandom | tr -d ' \n'; }
# $1 a tree, then compose arguments. The form riftal-deploy.sh uses.
dc() {
  local tree="$1"
  shift
  (cd "$tree" && docker compose --project-name "$PROJECT" --env-file "$WORK/secrets.env" \
    -f deploy/production/compose.yaml -f deploy/production/feedback.compose.yaml "$@")
}

context() {
  local svc f
  [ -d "$TREE_P" ] || return 0
  printf '\n== the stack after the failure\n'
  docker ps -a --filter "label=com.docker.compose.project=$PROJECT" --format '{{.Names}} {{.Image}} {{.Status}}' 2>&1 | mask || true
  for svc in instance mysql backup feedback; do
    printf '\n-- %s, last 30 log lines\n' "$svc"
    dc "$TREE_P" logs --no-color --no-log-prefix --tail 30 "$svc" 2>&1 | mask || true
  done
  for f in run.log custody.log set.log grants.log migrate.log; do
    [ -s "$STATE/$f" ] || continue
    printf '\n-- riftal-deploy.sh %s, last 20 lines\n' "$f"
    tail -n 20 "$STATE/$f" | mask
  done
  [ ! -s "$WORK/compose.log" ] || { printf '\n-- compose output, last 20 lines\n'; tail -n 20 "$WORK/compose.log" | mask; }
}
die() {
  printf '::error::%s\n' "$1"
  context
  exit 1
}
cleanup() {
  [ -z "$WORK" ] || [ ! -d "$FB" ] \
    || docker run --rm -m 256m --cpus 1 --network none --user root -v "$FB:/f" --entrypoint sh "$OPS:$TAG_P" \
      -c 'rm -rf /f/* /f/.new' >/dev/null 2>&1 || true
  [ -z "$WORK" ] || rm -rf "$WORK"
}

# $1 an output, then patterns (ERE, no backslashes). Succeeds when each pattern
# has a line, each after the line of the one before.
in_order() {
  local out="$1" pat line n=0
  shift
  for pat in "$@"; do
    line="$(awk -v n="$n" -v p="$pat" 'NR > n && $0 ~ p { print NR; exit }' <<<"$out")"
    if [ -z "$line" ]; then
      printf 'no line matches "%s" after line %s of the output\n' "$pat" "$n" >&2
      return 1
    fi
    n="$line"
  done
}
plan_class() { sed -nE 's/^[0-9:]+Z class ([A-Z]+):.*/\1/p' <<<"$1" | head -n 1; }
plan_reasons() { sed -nE 's/^[0-9:]+Z +(red|amber): (.*)$/\1: \2/p' <<<"$1"; }
# $1 plan's output. Prints green or refused. Fails for a class it does not name,
# and for RED with a reason that is not a release difference.
judge_plan() {
  local class reason allowed ok
  class="$(plan_class "$1")"
  case "$class" in
    GREEN) echo green ;;
    AMBER) echo refused ;;
    RED)
      while IFS= read -r reason; do
        ok=0
        for allowed in "${RED_ALLOWED[@]}"; do [ "$reason" != "$allowed" ] || ok=1; done
        [ "$ok" = 1 ] || { printf 'plan says RED for a reason that is no release difference: %s\n' "$reason" >&2; return 1; }
      done <<<"$(plan_reasons "$1")"
      echo refused ;;
    *) printf 'plan printed no class\n' >&2; return 1 ;;
  esac
}
# $1 a name, $2 the exit status wanted, $3 the status got.
want_status() { [ "$2" = "$3" ] || { printf '%s exited %s, not %s\n' "$1" "$3" "$2" >&2; return 1; }; }

# Sets RC and OUT. The arguments are riftal-deploy.sh's.
run_deploy() {
  printf '\n-- riftal-deploy.sh %s\n' "$*"
  RC=0
  bash "$DEPLOY_SCRIPT" "$@" >"$WORK/out" 2>&1 || RC=$?
  OUT="$(cat "$WORK/out")"
  mask <"$WORK/out" | sed 's/^/    /'
}
instance_id() { dc "$TREE_P" ps -q instance 2>/dev/null; }
# Prints the running instance's image reference and health.
instance_is() {
  local id
  id="$(instance_id)"
  [ -n "$id" ] || return 1
  docker inspect --format '{{.Config.Image}} {{.State.Health.Status}}' "$id"
}
running_image_id() { docker inspect --format '{{.Image}}' "$(instance_id)" | sed 's/^sha256://'; }
image_id() { docker image inspect --format '{{.Id}}' "$1" | sed 's/^sha256://'; }
# $1 a tag, $2 the image ref whose id it must run.
expect_instance() {
  local got
  got="$(instance_is)" || die "the instance container cannot be read"
  [ "$got" = "$IMG:$1 healthy" ] || die "the instance reads '$got', not '$IMG:$1 healthy'"
  [ "$(running_image_id)" = "$(image_id "$2")" ] || die "the instance runs another image id than $2"
}
# $1 a service, $2 a pattern, $3 the seconds to wait.
wait_log() {
  local i log
  for ((i = 0; i < $3; i++)); do
    log="$(dc "$TREE_P" logs --no-color --no-log-prefix "$1" 2>&1 || true)"
    grep -q "$2" <<<"$log" && return 0
    sleep 1
  done
  return 1
}
# $1 the line for the release record.
finish() {
  printf '%s\n' "$1" >"$EVID/result"
  printf '\nDEPLOY REHEARSAL PASS: %s\n' "$1"
}
no_trace() { [ ! -e "$STATE/lock" ] && [ ! -e "$STATE/previous" ]; }
# One line with each container of the stack and its status.
snapshot() {
  printf 'stack:'
  docker ps -a --filter "label=com.docker.compose.project=$PROJECT" --format ' {{.Names}} {{.Status}};' | sed "s/$PROJECT-//g" | tr '\n' ' ' | mask
  printf '\n'
}

# $1 a dir, $2 a tag. The release's compose files and instance definitions, with
# every riftal/ image named under riftal_smoke_prev/ at $2.
make_tree() {
  local f
  mkdir --parents "$1/deploy/production" "$1/instances"
  cp "$DIR/production/compose.yaml" "$DIR/production/feedback.compose.yaml" "$1/deploy/production/"
  cp "$DIR/grants-revoke-check.sh" "$1/deploy/"
  cp -R "$ROOT/instances/." "$1/instances/"
  sed -i -E "s#^( +image: )riftal/(pocketmine-mp|backup):.*#\1riftal_smoke_prev/\2:$2#" "$1"/deploy/production/*.yaml
  ! grep -q 'image: riftal/' "$1"/deploy/production/*.yaml || return 1
  for f in "$1"/instances/*/image; do printf '%s:%s\n' "$IMG" "$2" >"$f"; done
}

make_secrets() {
  local name
  (umask 077; : >"$WORK/secrets.env")
  for name in $(sed -nE 's/.*\$\{([A-Z][A-Z0-9_]*):\?.*/\1/p' "$DIR/production/compose.yaml" "$DIR/production/feedback.compose.yaml" | sort -u); do
    printf '%s=%s\n' "$name" "$(secret)" >>"$WORK/secrets.env"
  done
}

make_worker_folder() {
  local pair
  mkdir -m 0700 "$FB"
  docker run --rm -m 256m --cpus 1 --network none --user root -v "$FB:/f" --entrypoint sh "$OPS:$TAG_P" \
    -c 'chown 1000:1000 /f && chmod 0700 /f' || return 1
  for pair in anthropic_api_key:rehearsal-placeholder alert_webhook:https://example.invalid/rehearsal; do
    printf '%s' "${pair#*:}" | docker run --rm -i -m 256m --cpus 1 --network none --user 1000:1000 -v "$FB:/f" --entrypoint bash "$OPS:$TAG_P" \
      -c 'umask 077; cat >/f/.new && mv -f /f/.new "/f/$0"' "${pair%%:*}" || return 1
  done
}

# $1 N's release ref, $2 N's ops ref. N under the second name, and the third image.
make_images() {
  docker tag "$1" "$IMG:$TAG_N" && docker tag "$2" "$OPS:$TAG_N" || return 1
  docker build -q -t "$IMG:$TAG_X" - >/dev/null <<EOF || return 1
FROM $IMG:$TAG_N
HEALTHCHECK --interval=2s --timeout=2s --retries=1 --start-period=0s CMD ["false"]
EOF
  docker tag "$2" "$OPS:$TAG_X"
}

# N-1 as the host runs it: volumes, migrate, then the services.
bring_up_previous() {
  local log="$WORK/migrate-previous.log" ports i
  for i in "$PRODUCTION_MYSQL_VOLUME" "$PRODUCTION_DATA_VOLUME" "$PRODUCTION_SETS_VOLUME"; do docker volume create "$i" >/dev/null; done
  dc "$TREE_P" run --rm -T migrate >"$log" 2>&1 || die "migrate on N-1 failed: $(tail -n 5 "$log" | mask)"
  grep -q 'binlog-check: PASS' "$log" || die "migrate on N-1 did not print binlog-check: PASS"
  dc "$TREE_P" up -d mysql backup instance feedback >>"$WORK/compose.log" 2>&1 || die "N-1 did not start"
  for ((i = 0; i < BOOT_WAIT; i++)); do
    [ "$(instance_is || true)" = "$IMG:$TAG_P healthy" ] && break
    sleep 1
  done
  expect_instance "$TAG_P" "$P_R"
  ports="$(docker inspect --format '{{json .NetworkSettings.Ports}}' "$(instance_id)" | grep -o '"HostIp":"[^"]*"' | sort -u)"
  [ "$ports" = '"HostIp":"127.0.0.1"' ] || die "N-1 publishes on $ports, not on 127.0.0.1 alone"
  wait_log feedback 'webhook read' 60 && wait_log feedback 'key read' 5 || die "the worker did not log key read and webhook read"
  wait_log backup 'complete at\|backup-loop: run at .* failed' 120 || die "the backup service logged neither a set nor a failed run"
  if ! wait_log backup 'complete at' 1; then
    dc "$TREE_P" stop -t 10 backup >>"$WORK/compose.log" 2>&1 || die "the backup service did not stop"
    dc "$TREE_P" run --rm -T backup /opt/riftal/ops/deploy/backup.sh >"$log" 2>&1 || die "the first set by hand failed: $(tail -n 5 "$log" | mask)"
    grep -q 'complete at' "$log" || die "the first set by hand did not end in complete at"
  fi
  printf 'N-1 %s is up and healthy, the worker reads both files, one set is taken\n' "$TAG_P"
  snapshot
}

check_go() {
  local set manifest
  in_order "$OUT" "class GREEN" "players: none for" "custody: ok" "worker and game stopped cleanly" \
    "set [0-9TZ]+ taken with everything stopped" "grants: ok" "migrate: ok" "healthy on $TAG_N" "boot checks: ok" \
    "worker: started" "watched [0-9]+s: healthy, no restarts" "DONE $TAG_N, previous $TAG_P, set [0-9TZ]+" || return 1
  set="$(sed -nE 's/.* DONE .*, set ([0-9TZ]+)$/\1/p' <<<"$OUT" | tail -n 1)"
  manifest="$(docker run --rm -m 256m --cpus 1 --network none -v "$PRODUCTION_SETS_VOLUME:/backups:ro" --entrypoint cat "$OPS:$TAG_P" "/backups/$set/manifest.txt")" || return 1
  grep -qx 'capture_mode.riftal-world: stopped' <<<"$manifest" && grep -q '^capture_fence: .' <<<"$manifest" \
    || { printf 'the manifest of set %s lacks the stopped mode or the fence\n' "$set" >&2; return 1; }
  printf 'set %s: %s\n' "$set" "$(grep -E '^capture_(mode|fence)' <<<"$manifest" | tr '\n' ' ')"
  SET_NAME="$set"
}

forced_failure() {
  run_deploy go "$TAG_X" --tree "$TREE_X"
  want_status "go onto the unhealthy image" 1 "$RC" || die "go onto the unhealthy image did not fail"
  in_order "$OUT" "class GREEN" "the new tag is not healthy" "nobody has joined: going back once" "the old tag is healthy again" \
    || die "go onto the unhealthy image did not go back once by itself"
  expect_instance "$TAG_P" "$P_R"
  no_trace || die "go onto the unhealthy image left its lock or a previous tag"
  snapshot
}

main() {
  local refs="${1:?usage: deploy-rehearsal.sh <refs file> <evidence dir>}" evid="${2:?missing evidence dir}"
  local N_R N_B verdict reasons
  [ -f "$refs" ] || { printf '::error::%s is missing\n' "$refs"; exit 1; }
  N_R="$(sed -n 's/^N_R=//p' "$refs")" N_B="$(sed -n 's/^N_B=//p' "$refs")"
  P_R="$(sed -n 's/^P_R=//p' "$refs")" P_B="$(sed -n 's/^P_B=//p' "$refs")"
  [ -n "$N_R" ] && [ -n "$N_B" ] && [ -n "$P_R" ] && [ -n "$P_B" ] || { printf '::error::%s does not name N_R, N_B, P_R and P_B\n' "$refs"; exit 1; }
  [ "${P_R%:*}" = "$IMG" ] && [ "${P_B%:*}" = "$OPS" ] || { printf '::error::N-1 is %s and %s, not %s and %s\n' "$P_R" "$P_B" "$IMG" "$OPS"; exit 1; }
  TAG_N="${N_R##*:}" TAG_P="${P_R##*:}" TAG_X="${N_R##*:}-unhealthy"
  [ "$TAG_N" != "$TAG_P" ] || { printf '::error::N and N-1 are both %s\n' "$TAG_N"; exit 1; }
  mkdir --parents "$evid"
  EVID="$evid"
  WORK="$(mktemp -d)" FB="$WORK/feedback" STATE="$WORK/state"
  chmod 0755 "$WORK"
  TREE_P="$WORK/tree-previous" TREE_N="$WORK/tree-new" TREE_X="$WORK/tree-unhealthy"
  trap cleanup EXIT

  unset INSTANCE_BIND INSTANCE_ADVERTISE
  export PRODUCTION_MYSQL_VOLUME="${PROJECT}_mysql" PRODUCTION_DATA_VOLUME="${PROJECT}_world" \
    PRODUCTION_SETS_VOLUME="${PROJECT}_sets" PRODUCTION_CAPTURE_VOLUME="${PROJECT}_capture" FEEDBACK_SECRETS_DIR="$FB"
  export RIFTAL_DEPLOY_STATE="$STATE" RIFTAL_DEPLOY_SECRETS="$WORK/secrets.env" RIFTAL_DEPLOY_RELEASES="$WORK" \
    RIFTAL_DEPLOY_PROJECT="$PROJECT" RIFTAL_DEPLOY_IMAGE="$IMG" RIFTAL_DEPLOY_OPS_IMAGE="$OPS" \
    RIFTAL_DEPLOY_POLL=1 RIFTAL_DEPLOY_IDLE_SECONDS=2 RIFTAL_DEPLOY_GIVE_UP_SECONDS=30 RIFTAL_DEPLOY_BACKUP_WAIT_SECONDS=60 \
    RIFTAL_DEPLOY_HEALTH_SECONDS=45 RIFTAL_DEPLOY_SETTLE_SECONDS=2 RIFTAL_DEPLOY_WATCH_SECONDS=8

  printf '== the throwaway production stack, project %s\n' "$PROJECT"
  make_images "$N_R" "$N_B" || die "N cannot be named under $IMG, or the unhealthy image cannot be built"
  make_tree "$TREE_P" "$TAG_P" && make_tree "$TREE_N" "$TAG_N" && make_tree "$TREE_X" "$TAG_X" \
    || die "the compose files name an image this step does not rename"
  make_secrets
  make_worker_folder || die "the worker's secrets folder cannot be made"
  bring_up_previous

  printf '\n== riftal-deploy.sh status and plan\n'
  run_deploy status
  want_status status 0 "$RC" && in_order "$OUT" "current $TAG_P, previous none" "instance healthy, restarts 0, players on 0" \
    "last saved set [0-9]+T[0-9]+Z" || die "status does not describe the stack"
  run_deploy plan "$TAG_N" --tree "$TREE_N"
  want_status plan 0 "$RC" || die "plan failed"
  verdict="$(judge_plan "$OUT")" || die "plan on a stack of N-1 and N"

  if [ "$verdict" = refused ]; then
    reasons="$(plan_reasons "$OUT" | tr '\n' ';')"
    printf '\n== plan refuses this release, so go must refuse and change nothing\n'
    run_deploy go "$TAG_N" --tree "$TREE_N"
    want_status go 1 "$RC" && in_order "$OUT" "release, nothing changed" || die "go did not refuse"
    expect_instance "$TAG_P" "$P_R"
    no_trace || die "go left its lock or a previous tag"
    finish "$(printf 'riftal-deploy.sh, %s to %s: plan refused (%s), go refused and changed nothing, %ss' "$TAG_P" "$TAG_N" "${reasons%;}" "$SECONDS")"
    return 0
  fi

  printf '\n== go N, back, and a go onto an image that never turns healthy\n'
  run_deploy go "$TAG_N" --tree "$TREE_N"
  want_status go 0 "$RC" && check_go || die "go on N did not end in DONE"
  expect_instance "$TAG_N" "$N_R"
  snapshot
  [ "$(cut -d' ' -f1 "$STATE/previous")" = "$TAG_P" ] && [ ! -e "$STATE/lock" ] || die "go recorded no previous tag, or kept its lock"
  printf 'worker log after go: %s\n' "$(dc "$TREE_N" logs --no-color --no-log-prefix feedback 2>&1 | grep -E 'read|no key|no webhook' | tr '\n' ' ' | mask)"
  run_deploy back
  want_status back 0 "$RC" && in_order "$OUT" "back on $TAG_P, healthy" || die "back did not return to N-1"
  expect_instance "$TAG_P" "$P_R"
  snapshot
  forced_failure
  run_deploy status
  want_status status 0 "$RC" && in_order "$OUT" "current $TAG_P, previous none" || die "status after the forced failure"

  finish "$(printf 'riftal-deploy.sh, %s to %s: GREEN, go DONE with set %s, back, and a go onto an unhealthy image went back once by itself, %ss' \
    "$TAG_P" "$TAG_N" "$SET_NAME" "$SECONDS")"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi

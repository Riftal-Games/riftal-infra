#!/usr/bin/env bash
# Usage: alpha-selftest.sh [--production] [--reap]
#
# CI only (spec 025 criterion 8, spec 016 criterion 5, ADR 027). Runs
# deploy/alpha/compose.yaml, or with --production
# deploy/production/compose.yaml, as committed, from images loaded out of a
# transfer-images.sh archive, with only variables changed: throwaway
# riftal_smoke_ volume names, secrets generated for the run, and the bind
# variable left unset so every publish is on the runner sidecar's 127.0.0.1.
#
# REHEARSAL_RELEASE_DIR, with --production, is what release-rehearsal.sh sets: a
# directory transfer-images.sh save wrote of a real R and B. Nothing is built,
# the list below runs on those images, GO-LIVE.md steps 2 and 7 and spec 016
# criterion 2 are read from the running instance, and one offline-mode login is
# sent to it, to be refused. R and B stay on the daemon.
#
# Without it no client or bot connects to anything, and:
#
# It builds R and B from this checkout over stub plugins (the real
# RiftalCapture.php is in R), saves them, removes them, loads them back, and
# gives the loaded images the two references the compose and
# instances/alpha/image name. In either mode an image the daemon already holds
# under one of those references is set aside and tagged back on exit. In order it
# then:
#   runs migrate, then up, so backup starts before the instance;
#   reads the instance's boot log (LOADS, RiftalCapture enabled, online mode,
#     the roster against R's labels, the zones seeded) and its published ports,
#     environment and image ids, and that neither the instance nor backup holds
#     a password that is not its own;
#   writes an account row and a marker file in the instance's level, and takes
#     a coordinated backup while the instance runs, whose manifest must carry
#     capture_mode held and a capture_fence line;
#   stops the instance (`stop` on its stdin for the alpha compose, a container
#     stop for the production one), restores that set as root in a
#     one-off B container onto fresh volumes with neither ALLOW_UNCAPTURED_SET
#     nor ALLOW_UNFENCED_SET, after showing that the fresh volumes hold neither
#     the table nor the marker, and restore.sh refuse a copy of the set that
#     lacks its capture_fence line;
#   runs migrate again, boots the instance on the restored state, and reads the
#     account balance and the marker back.
# Everything it creates is named riftal_smoke_ and removed on exit. The compose
# project is removed by --reap too, which ci.yml runs when the job is cancelled.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
RUN_ID="${GITHUB_RUN_ID:-$$}_${GITHUB_RUN_ATTEMPT:-0}"

# What differs between the two composes: the file, the instance's service name,
# the network restore joins, the directory backup mounts the instance volume
# at, and the variables that name the volumes and the bind.
STACK=alpha
if [ "${1:-}" = --production ]; then
  STACK=production
  shift
fi
case "$STACK" in
  alpha)
    SHORT=alpha INSTANCE=alpha NETWORK=riftal-alpha DATA_MOUNT=riftal-alpha-data
    VAR_PREFIX=ALPHA BIND_VAR=ALPHA_BIND
    ;;
  production)
    SHORT=prod INSTANCE=instance NETWORK=default DATA_MOUNT=riftal-world
    VAR_PREFIX=PRODUCTION BIND_VAR=INSTANCE_BIND
    ;;
esac
COMPOSE_FILE="$ROOT/deploy/$STACK/compose.yaml"
PROJECT="riftal_smoke_${SHORT}_$RUN_ID"
REAL="${REHEARSAL_RELEASE_DIR:-}"
if [ -n "$REAL" ] && [ "$STACK" != production ]; then
  printf '::error::REHEARSAL_RELEASE_DIR needs --production\n'
  exit 1
fi

. "$DIR/release-image.sh"
. "$DIR/release-fixture.sh"
. "$DIR/alpha-selftest-lib.sh"
. "$DIR/release-rehearsal-lib.sh"

# A compose project is not stamped by ci-docker-label.sh, so the job's sweep
# does not find it. SIGTERM first: a PocketMine server and mysqld both shut down
# cleanly on it.
reap() {
  local ids=() nets=() vols=()
  mapfile -t ids < <(docker ps -aq --filter "label=com.docker.compose.project=$PROJECT")
  if [ "${#ids[@]}" -gt 0 ]; then
    docker stop -t 60 "${ids[@]}" >/dev/null 2>&1 || true
    docker rm -v "${ids[@]}" >/dev/null 2>&1 || true
  fi
  mapfile -t nets < <(docker network ls -q --filter "label=com.docker.compose.project=$PROJECT")
  if [ "${#nets[@]}" -gt 0 ]; then
    docker network rm "${nets[@]}" >/dev/null 2>&1 || true
  fi
  mapfile -t vols < <(docker volume ls -q --filter "label=com.docker.compose.project=$PROJECT")
  if [ "${#vols[@]}" -gt 0 ]; then
    docker volume rm "${vols[@]}" >/dev/null 2>&1 || true
  fi
}
if [ "${1:-}" = --reap ]; then
  reap
  exit 0
fi

PASSES=0
ok() { printf '  ok    %s\n' "$1"; PASSES=$((PASSES + 1)); }
die() {
  printf '::error::%s\n' "$1"
  exit 1
}
section() { printf '\n== %s\n' "$1"; }
# $1 name, then a check from alpha-selftest-lib.sh. Its ::error:: lines stand.
check() {
  local name="$1" out
  shift
  if out="$("$@" 2>&1)"; then
    ok "$name"
    [ -z "$out" ] || printf '        %s\n' "$out"
  else
    printf '%s\n' "$out"
    die "$name"
  fi
}

work="$(mktemp -d)"
chmod 0777 "$work"
volumes=()
images=()
held=()
cleanup() {
  local pair
  reap
  docker volume rm "${volumes[@]}" >/dev/null 2>&1 || true
  docker image rm "${images[@]}" >/dev/null 2>&1 || true
  for pair in "${held[@]}"; do
    docker tag "${pair% *}" "${pair#* }" && docker image rm "${pair% *}" >/dev/null
  done
  rm -rf "$work"
}
trap cleanup EXIT

# $1 a volume name. Created here so the CI label shim stamps it.
new_volume() {
  docker volume create "$1" >/dev/null
  volumes+=("$1")
}
rand() { od -An -N16 -tx1 /dev/urandom | tr -d ' \n'; }
# $1 a service. Prints its image: value in the compose file as written.
service_image() {
  awk -v s="  $1:" '$0 == s { f = 1; next } f && /^  [a-z]/ { exit } f && $1 == "image:" { print $2; exit }' "$COMPOSE_FILE"
}
COMPOSE_FILES=(-f "$COMPOSE_FILE")
[ "$STACK" != production ] || COMPOSE_FILES+=(-f "$ROOT/deploy/production/feedback.compose.yaml")
dc() { docker compose -p "$PROJECT" "${COMPOSE_FILES[@]}" "$@"; }
cid() { dc ps -q "$1"; }
# $1 a container, $2 the seconds to wait.
await_healthy() {
  local i status=""
  for i in $(seq 1 "$2"); do
    status="$(docker inspect --format '{{.State.Health.Status}}' "$1" 2>/dev/null || true)"
    [ "$status" = healthy ] && return 0
    sleep 1
  done
  die "container $1 reads '$status' after $2 s, not healthy"
}
# $1 the instance container, $2 a file for its log. Waits for Done.
await_done() {
  local i
  for i in $(seq 1 180); do
    docker logs "$1" >"$2" 2>&1 || true
    grep -q 'Done (' "$2" && return 0
    [ "$(docker inspect --format '{{.State.Status}}' "$1")" = running ] || break
    sleep 1
  done
  die "the instance did not reach Done: $(tail -15 "$2")"
}
# $1 the instance container, $2 a file for its log. The alpha compose restarts
# only on failure, so `stop` on its stdin leaves it down. The production compose
# restarts unless stopped, which starts the game again after a console `stop`,
# so there the container is stopped. Both wait for the exit by itself.
stop_instance() {
  local i
  if [ "$STACK" = production ]; then
    docker stop -t 300 "$1" >/dev/null 2>&1 || true
  else
    printf 'stop\n' | docker attach --sig-proxy=false "$1" >/dev/null 2>&1 || true
  fi
  for i in $(seq 1 120); do
    [ "$(docker inspect --format '{{.State.Status}}' "$1")" = running ] || break
    sleep 1
  done
  docker logs "$1" >"$2" 2>&1 || true
  [ "$(docker inspect --format '{{.State.Status}} {{.State.ExitCode}}' "$1")" = "exited 0" ] \
    || die "the instance did not exit 0 after stop: $(tail -10 "$2")"
  grep -q 'Stopping other threads' "$2" || die "the instance logged no shutdown line: $(tail -10 "$2")"
}
# $1 a file for the output.
run_migrate() {
  dc run --rm -T migrate >"$1" 2>&1 || die "migrate failed: $(tail -20 "$1")"
}
# $1 SQL, as root, on the compose's mysql.
sql_root() {
  dc exec -T -e "MYSQL_PWD=$MYSQL_ROOT_PASSWORD" mysql mysql -uroot -N -B riftal_alpha -e "$1"
}
# $1 a set's directory name under /backups. One-off B container as root, with
# neither override of restore.sh set.
restore_set() {
  MYSQL_PASSWORD="$MYSQL_ROOT_PASSWORD" docker run --rm -m 1g --cpus 1 --user root \
    --network "${PROJECT}_$NETWORK" \
    -v "$SETS_VOL:/backups:ro" -v "$DATA_VOL:/worlds/$DATA_MOUNT" \
    -e MYSQL_HOST=mysql -e MYSQL_USER=root -e MYSQL_PASSWORD -e MYSQL_DATABASE=riftal_alpha \
    -e "BACKUP_SET=/backups/$1" "$B_COMMITTED" bash /opt/riftal/ops/deploy/restore.sh
}

# $1 the phase. Names its volumes and hands them to the compose.
name_volumes() {
  MYSQL_VOL="${PROJECT}_mysql_$1" DATA_VOL="${PROJECT}_data_$1" CAPTURE_VOL="${PROJECT}_capture_$1"
  export "${VAR_PREFIX}_MYSQL_VOLUME=$MYSQL_VOL" "${VAR_PREFIX}_DATA_VOLUME=$DATA_VOL" \
    "${VAR_PREFIX}_CAPTURE_VOLUME=$CAPTURE_VOL"
}
# $1 a container. Prints its environment.
env_of() { docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$1"; }

# $1 the owner as the container sees it. The folder is set the way ADR 067 item 6
# sets it, through the image the service runs, and never opened to group or other.
set_secrets_owner() {
  docker run --rm -m 256m --cpus 1 --network none --user root -v "$SECRETS_DIR:/f" --entrypoint sh \
    "$B_COMMITTED" -c 'chown "$0" /f && chmod 0700 /f' "$1"
}

# A release built from stub plugins has no worker resources in its feedback
# phar, so the worker reads this stand-in over it. A real release keeps its own.
stand_in_feedback_phar() {
  cat >"$work/feedback-stub.php" <<'PHP'
<?php
$phar = new Phar($argv[1]);
$phar->addFromString('resources/worker.yml', "bytes:\n  system: 100000\n  schema: 100000\nschema_tokens: 1000\npurge_days: 55\nseconds:\n  http_timeout: 60\n  turn_sweep: 20\n  question_sweep: 600\n  claim_age: 300\n  abuse_block: 600\ncalls:\n  in_flight: 4\n  questions: 3\ncaps:\n  day_micro_dollars: 1000000\n  month_micro_dollars: 10000000\n");
foreach (['prompt/system.md', 'prompt/questions.md', 'prompt/brief.md'] as $file) {
  $phar->addFromString("resources/$file", "stand-in\n");
}
$phar->addFromString('resources/schema.json', '{"type":"object"}');
$phar->addFromString('resources/questions.yml', "MORE:\n  picked_by: [server, model]\n  kinds: [other]\n  text: \"Can you say a bit more?\"\n");
PHP
  docker run --rm -m 256m --cpus 1 --network none -v "$work:/work" --entrypoint php "$R_COMMITTED" \
    -d phar.readonly=0 /work/feedback-stub.php /work/RiftalFeedback.phar \
    || die "the stand-in feedback phar was not built"
  cat >"$work/feedback-test.yaml" <<YAML
services:
  feedback:
    volumes:
      - $work/RiftalFeedback.phar:/opt/riftal/plugins/RiftalFeedback.phar:ro
YAML
  COMPOSE_FILES+=(-f "$work/feedback-test.yaml")
}

# Production only. An empty secrets folder in a throwaway place, a stand-in
# for the feedback phar when the release is built from stubs, and canaries in
# this shell that no container may receive. The stand-in holds the files and
# numbers the worker reads before it touches the database or a key.
setup_feedback_worker() {
  SECRETS_DIR="$work/feedback-secrets"
  mkdir "$SECRETS_DIR"
  set_secrets_owner 1000:1000
  export FEEDBACK_SECRETS_DIR="$SECRETS_DIR"
  [ -n "$REAL" ] || stand_in_feedback_phar
  canary_key="sk-ant-canary-$(rand)"
  canary_webhook="https://example.invalid/hooks/canary-$(rand)"
  export ANTHROPIC_API_KEY="$canary_key" ALERT_WEBHOOK="$canary_webhook"
}

# $1 a container, $2 a log line's text, $3 how many times it must have been
# logged, $4 a file for the log.
await_log() {
  local i
  for i in $(seq 1 60); do
    docker logs "$1" >"$4" 2>&1 || true
    [ "$(grep -cF -- "$2" "$4")" -ge "$3" ] && return 0
    sleep 1
  done
  die "the worker did not log '$2' $3 time(s) within 60 s: $(tail -5 "$4")"
}

section "the committed definitions of the $STACK compose"
command -v jq >/dev/null || die "jq is not installed"
R_COMMITTED="$(tr -d '[:space:]' <"$ROOT/instances/alpha/image")"
B_COMMITTED="$(service_image backup)"
MYSQL_REF="$(service_image mysql)"
[ "$(service_image "$INSTANCE")" = "$R_COMMITTED" ] || die "the compose's instance image is not the one instances/alpha/image names"
[ "$(service_image migrate)" = "$B_COMMITTED" ] || die "backup and migrate name different images"
[[ "$MYSQL_REF" =~ ^mysql@sha256:[0-9a-f]{64}$ ]] || die "the compose runs MySQL as '$MYSQL_REF', not by digest"
[[ "$R_COMMITTED" != *:latest && "$B_COMMITTED" != *:latest ]] || die "an image of the $STACK compose is tagged latest"
ok "the compose names $R_COMMITTED, $B_COMMITTED and $MYSQL_REF, as instances/alpha/image does"

for ref in "$R_COMMITTED" "$B_COMMITTED"; do
  if docker image inspect "$ref" >/dev/null 2>&1; then
    [ -n "${CI:-}" ] || die "$ref is on this daemon, so loading the archive would give it a second owner; remove it first"
    # This reference can be the only name a release has on the daemon that built
    # it, where its archive is saved again from, so it is set aside under a
    # second name and tagged back on exit.
    hold="riftal_smoke_held/${#held[@]}:$RUN_ID"
    docker tag "$ref" "$hold" || die "$ref cannot be set aside"
    held+=("$hold $ref")
    docker image rm "$ref" >/dev/null || die "$ref is on this CI daemon and cannot be removed"
  fi
done
images+=("$R_COMMITTED" "$B_COMMITTED")

section "R and B, saved, removed and loaded back"
read -ra zones <<<"$(sed -n 's/^RIFTAL_LEVEL_ZONES=//p' "$ROOT/instances/alpha/instance.env")"
level="$(sed -n 's/^POCKETMINE_ARGS=.*--level-name=\([a-z0-9_]*\).*/\1/p' "$ROOT/instances/alpha/instance.env")"
[ "${#zones[@]}" -gt 0 ] && [ -n "$level" ] || die "instances/alpha/instance.env names no zones or no --level-name"
read -ra roster_plugins <<<"$(sed -n 's/^RIFTAL_PLUGINS=//p' "$ROOT/instances/alpha/instance.env")"

if [ -n "$REAL" ]; then
  release="$REAL"
  r_smoke="$(sed -n 's/^R_REF=//p' "$release/meta")"
  b_smoke="$(sed -n 's/^B_REF=//p' "$release/meta")"
  [ -n "$r_smoke" ] && [ -n "$b_smoke" ] || die "$release/meta names no R_REF and B_REF"
else
core_image
core_id="$(image_config_digest "$CORE_IMAGE")"

prefix="${PROJECT}_level_"
new_volume "${PROJECT}_gen"
fixture_generate_level "${PROJECT}_gen" "$level" "$work"
mounts=()
for zone in "${zones[@]}"; do
  new_volume "$prefix$zone"
  mounts+=(-v "$prefix$zone:/out/$zone")
done
docker run --rm -m 1g --cpus 1 --network none --user root -v "${PROJECT}_gen:/gen:ro" "${mounts[@]}" \
  --entrypoint bash "$CORE_IMAGE" -c 'for d in /out/*; do cp -R "/gen/worlds/$0/." "$d/"; done' "$level"
mkdir "$work/locks"
n=0
for zone in "${zones[@]}"; do
  n=$((n + 1))
  content="$(printf '%064d' "$n")"
  fixture_manifest "$prefix$zone" "$content"
  fixture_lock "$work/locks" "$zone" "$content" "$core_id"
done

fixture_stub_php "$work/stub.php"
mkdir -m 0777 "$work/phars"
docker run --rm -m 1g --cpus 1 -v "$work:/work" --entrypoint php "$CORE_IMAGE" \
  -d phar.readonly=0 /work/stub.php /work/phars 1.0.0

mkdir "$work/migrations"
printf 'CREATE TABLE accounts (id INT NOT NULL PRIMARY KEY, balance BIGINT NOT NULL);\n' >"$work/migrations/0001_accounts.sql"
cp "$DIR/fence-fixture.sql" "$work/migrations/0027_capture_fence.sql"
cat >"$work/grants.sql" <<'SQL'
CREATE ROLE IF NOT EXISTS riftal_role_backup, riftal_role_accounts, riftal_role_mines, riftal_role_ranks,
  riftal_role_economy, riftal_role_cells, riftal_role_effects, riftal_role_gangs, riftal_role_riots, riftal_role_plots,
  riftal_role_items, riftal_role_rares, riftal_role_welcome;
GRANT SELECT, INSERT, UPDATE ON riftal_alpha.accounts TO riftal_role_accounts;
GRANT EXECUTE ON PROCEDURE riftal_alpha.capture_fence_raise TO riftal_role_backup;
GRANT EXECUTE ON PROCEDURE riftal_alpha.capture_fence_lower TO riftal_role_backup;
SQL

GAME_COMMIT=0123456789abcdef0123456789abcdef01234567
infra_sha="$(infra_commit "$ROOT")"
tag="$(release_tag 2026-12-02 "${CORE_IMAGE#*:}" "$GAME_COMMIT" "$infra_sha")"
r_smoke="$PROJECT/pocketmine-mp:$tag"
b_smoke="$PROJECT/backup:$tag"
images+=("$r_smoke" "$b_smoke")
if ! out="$(GAME_COMMIT="$GAME_COMMIT" GRANTS_SQL="$work/grants.sql" MIGRATIONS_DIR="$work/migrations" \
  LEVEL_LOCKS_DIR="$work/locks" LEVEL_VOLUME_PREFIX="$prefix" RELEASE_DATE=2026-12-02 \
  RELEASE_IMAGE="${r_smoke%:*}" BACKUP_IMAGE="${b_smoke%:*}" main "$work/phars" 2>&1)"; then
  die "the release build failed: $out"
fi
ok "R and B built under the tag $tag"

release="$work/release"
bash "$DIR/transfer-images.sh" save "$release" "$r_smoke" "$b_smoke" >"$work/save.log" 2>&1 \
  || die "save failed: $(cat "$work/save.log")"
fi
docker image rm "$r_smoke" "$b_smoke" >/dev/null
docker pull -q "$MYSQL_REF" >/dev/null
MYSQL_IMAGE="$MYSQL_REF" bash "$DIR/transfer-images.sh" load "$release" >"$work/load.log" 2>&1 \
  || die "load failed: $(cat "$work/load.log")"
grep -qx "mysql ${MYSQL_REF#*@}" "$work/load.log" || die "load did not report the MySQL digest: $(tail -3 "$work/load.log")"
R_ID="$(sed -n 's/^R_ID=//p' "$release/record")"
B_ID="$(sed -n 's/^B_ID=//p' "$release/record")"
docker tag "$r_smoke" "$R_COMMITTED"
docker tag "$b_smoke" "$B_COMMITTED"
check "R is on the daemon under the committed reference with the recorded id" \
  id_matches "$R_COMMITTED" "$(docker image inspect --format '{{.Id}}' "$R_COMMITTED")" "$R_ID"
check "B is on the daemon under the committed reference with the recorded id" \
  id_matches "$B_COMMITTED" "$(docker image inspect --format '{{.Id}}' "$B_COMMITTED")" "$B_ID"
check "the MySQL image carries the compose's digest" \
  mysql_digest_present "$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$MYSQL_REF")" "$MYSQL_REF"
phars_label="$(docker image inspect --format '{{index .Config.Labels "org.riftal.phars"}}' "$R_COMMITTED")"
scripts_label="$(docker image inspect --format '{{index .Config.Labels "org.riftal.script-plugins"}}' "$R_COMMITTED")"
levels_label="$(docker image inspect --format '{{index .Config.Labels "org.riftal.levels"}}' "$R_COMMITTED")"

section "the stack on its first volumes"
for v in $(compgen -e | grep "^${VAR_PREFIX}_" || true); do unset "$v"; done
unset "$BIND_VAR" INSTANCE_ADVERTISE ALLOW_UNCAPTURED_SET ALLOW_UNFENCED_SET
SETS_VOL="${PROJECT}_sets"
export "${VAR_PREFIX}_SETS_VOLUME=$SETS_VOL"
name_volumes a
export MYSQL_ROOT_PASSWORD
MYSQL_ROOT_PASSWORD="$(rand)"
logins=(ACCOUNTS MINES RANKS ECONOMY CELLS EFFECTS ITEMS GANGS RIOTS PLOTS RARES WELCOME FEEDBACK BACKUP)
[ "$STACK" != production ] || logins+=(FEEDBACK_WORKER)
for name in "${logins[@]}"; do
  export "RIFTAL_DB_PASSWORD_$name=$(rand)"
done
if [ "$STACK" = production ]; then
  setup_feedback_worker
fi
new_volume "$MYSQL_VOL"
new_volume "$DATA_VOL"
new_volume "$SETS_VOL"
volumes+=("$CAPTURE_VOL")

run_migrate "$work/migrate-a.log"
for want in 'binlog-check: PASS' 'provisioned login backup' 'provisioned login accounts'; do
  grep -qF "$want" "$work/migrate-a.log" || die "the first migrate did not print '$want': $(tail -20 "$work/migrate-a.log")"
done
applied="$(sed -n 's/.*applied \([1-9][0-9]*\) pending migration(s).*/\1/p' "$work/migrate-a.log")"
[ -n "$applied" ] && { [ -n "$REAL" ] || [ "$applied" = 2 ]; } \
  || die "the first migrate did not apply the migrations: $(tail -20 "$work/migrate-a.log")"
ok "migrate checked the binlog, applied $applied migration(s) and provisioned the logins"
if [ "$STACK" = production ]; then
  for login in feedback feedback_worker; do
    grep -qE "(skipped|provisioned) login $login[: ]" "$work/migrate-a.log" \
      || die "the first migrate neither provisioned nor skipped $login: $(tail -20 "$work/migrate-a.log")"
  done
  ok "migrate took both feedback logins' passwords and went on, whatever the release's grants hold: $(grep -E '(skipped|provisioned) login feedback' "$work/migrate-a.log" | tr '\n' ';')"
fi
printf '        %s\n' "$(grep -F 'binlog-check: PASS' "$work/migrate-a.log" | head -1)"

dc up -d >"$work/up-a.log" 2>&1 || die "up failed: $(tail -20 "$work/up-a.log")"
instance="$(cid "$INSTANCE")"
backup="$(cid backup)"
[ -n "$instance" ] && [ -n "$backup" ] || die "up left no instance or no backup container"
b_stat="$(docker exec "$backup" cat /proc/1/stat)" || die "backup's /proc/1/stat cannot be read"
a_stat="$(docker exec "$instance" cat /proc/1/stat)" || die "the instance's /proc/1/stat cannot be read"
check "backup's first process started before the instance's" start_order_check "$b_stat" "$a_stat"
printf '        ticks since boot: backup %s, instance %s\n' "$(start_ticks "$b_stat")" "$(start_ticks "$a_stat")"

await_done "$instance" "$work/boot-a.log"
check "the first boot reached LOADS" bash "$ROOT/images/loads-check.sh" "$work/boot-a.log"
check "RiftalCapture and the roster are enabled and online mode is on" \
  enabled_check "$work/boot-a.log" RiftalCustody RiftalAccounts RiftalContracts RiftalEffects RiftalItems RiftalDownstreamLimit RiftalCapture RiftalHeartbeat RiftalNetherNetTimeout RiftalDifficulty RiftalPitTime "${roster_plugins[@]}"
check "the roster files are the ones R's labels name" roster_check "$work/boot-a.log" "$phars_label" "$scripts_label"
check "the first boot seeded every listed zone with the tag's hashes" \
  seeded_check "$work/boot-a.log" "$levels_label" "${zones[@]}"
await_healthy "$instance" 240
ok "the instance reads healthy by R's HEALTHCHECK"
check "the instance image is R's recorded id" id_matches "the instance" "$(docker inspect --format '{{.Image}}' "$instance")" "$R_ID"
check "backup runs B's recorded id" id_matches "backup" "$(docker inspect --format '{{.Image}}' "$backup")" "$B_ID"
printf '        recorded R %s, B %s; instance %s, backup %s\n' "$R_ID" "$B_ID" \
  "$(docker inspect --format '{{.Image}}' "$instance")" "$(docker inspect --format '{{.Image}}' "$backup")"
check "the instance takes online mode and no dev path from its definition" \
  instance_env_check "$(env_of "$instance")"
check "the publishes are the three of ADR 056, on 127.0.0.1" \
  ports_check "$(docker inspect --format '{{json .NetworkSettings.Ports}}' "$instance")"
instance_environment="$(env_of "$instance")"
backup_environment="$(env_of "$backup")"
if grep -qF -e "$MYSQL_ROOT_PASSWORD" -e "$RIFTAL_DB_PASSWORD_BACKUP" <<<"$instance_environment"; then
  die "the instance holds the root password or backup's"
fi
grep -qF "$RIFTAL_DB_PASSWORD_ACCOUNTS" <<<"$instance_environment" || die "the instance lacks its accounts password"
grep -qF "$RIFTAL_DB_PASSWORD_BACKUP" <<<"$backup_environment" || die "backup lacks its own password"
for name in MYSQL_ROOT_PASSWORD RIFTAL_DB_PASSWORD_ACCOUNTS RIFTAL_DB_PASSWORD_ECONOMY; do
  ! grep -qF "${!name}" <<<"$backup_environment" || die "backup holds $name"
done
ok "neither the instance nor backup holds a password that is not its own"

if [ "$STACK" = production ]; then
  section "the feedback worker, run from the overlay with an empty secrets folder"
  worker="$(cid feedback)"
  [ -n "$worker" ] || die "up left no feedback container"
  grep -qF "$RIFTAL_DB_PASSWORD_FEEDBACK" <<<"$instance_environment" || die "the instance lacks the feedback plugin's password"
  ! grep -qF "$RIFTAL_DB_PASSWORD_FEEDBACK_WORKER" <<<"$instance_environment" || die "the instance holds the feedback worker's password"
  for name in RIFTAL_DB_PASSWORD_FEEDBACK RIFTAL_DB_PASSWORD_FEEDBACK_WORKER; do
    ! grep -qF "${!name}" <<<"$backup_environment" || die "backup holds $name"
  done
  await_log "$worker" '"status":"no key"' 1 "$work/worker-a.log"
  grep -qF '"status":"started"' "$work/worker-a.log" || die "the worker logged no started line: $(tail -5 "$work/worker-a.log")"
  ! grep -qF '"status":"died"' "$work/worker-a.log" || die "the worker died: $(tail -5 "$work/worker-a.log")"
  ok "the worker started from the overlay and logged that it holds no key: $(grep -F '"status":"no key"' "$work/worker-a.log" | head -1)"
  # Only the stand-in phar this self-test mounted is taken out; worker_check
  # stays strict about every other mount.
  check "the worker has one read-only bind, two tmpfs, no port and no foreign name" worker_check \
    "$(docker inspect "$worker" | jq -c --arg stand_in /opt/riftal/plugins/RiftalFeedback.phar \
      'map(.Mounts |= map(select(.Destination != $stand_in)))')"
  check "the worker runs the instance's image" id_matches "the worker" "$(docker inspect --format '{{.Image}}' "$worker")" "$R_ID"
  worker_environment="$(env_of "$worker")"
  grep -qF "$RIFTAL_DB_PASSWORD_FEEDBACK_WORKER" <<<"$worker_environment" || die "the worker lacks its own password"
  for name in MYSQL_ROOT_PASSWORD RIFTAL_DB_PASSWORD_ACCOUNTS RIFTAL_DB_PASSWORD_FEEDBACK RIFTAL_DB_PASSWORD_BACKUP; do
    ! grep -qF "${!name}" <<<"$worker_environment" || die "the worker holds $name"
  done
  ok "the worker holds its own password and no other"

  mkdir -m 0755 "$work/canary-folder"
  printf '%s' "$canary_key" >"$work/canary-folder/anthropic_api_key"
  printf '%s' "$canary_webhook" >"$work/canary-folder/alert_webhook"
  FEEDBACK_SECRETS_DIR="$work/canary-folder" dc config >"$work/config-canary.out" 2>&1 || die "compose cannot render both files: $(tail -5 "$work/config-canary.out")"
  grep -qF "$work/canary-folder" "$work/config-canary.out" || die "the rendered config does not name the secrets folder"
  mapfile -t project_containers < <(docker ps -aq --filter "label=com.docker.compose.project=$PROJECT")
  docker inspect "${project_containers[@]}" >"$work/inspect-all.out"
  docker logs "$worker" >"$work/worker-log.out" 2>&1
  for text in "$work/config-canary.out" "$work/inspect-all.out" "$work/worker-log.out"; do
    ! grep -qF -e "$canary_key" -e "$canary_webhook" "$text" || die "a canary key or webhook is in ${text##*/}"
  done
  ok "a canary key and webhook, in the folder and in the shell, are in no rendered config, no inspect output and no worker log"

  set_secrets_owner 0:0
  docker restart -t 10 "$worker" >/dev/null
  await_log "$worker" 'the secrets folder cannot be entered' 1 "$work/worker-b.log"
  ok "with the folder owned by the wrong user the worker logs its fixed line: $(grep -F 'cannot be entered' "$work/worker-b.log" | head -1)"
  set_secrets_owner 1000:1000
  docker restart -t 10 "$worker" >/dev/null
  await_log "$worker" '"status":"no key"' 2 "$work/worker-c.log"
  ok "with the owner set as ADR 067 item 6 sets it the worker reads the folder again"
  # A stop with no -t uses the container's own timeout, so a stop_grace_period
  # that did nothing would show here as 10, not 30.
  [ "$(docker inspect --format '{{.Config.StopTimeout}}' "$worker")" = "30" ] || die "the worker's stop timeout is not 30: $(docker inspect --format '{{.Config.StopTimeout}}' "$worker")"
  ok "the worker's stop timeout is 30 seconds, from the overlay"
  docker stop "$worker" >/dev/null
  [ "$(docker inspect --format '{{.State.Status}} {{.State.ExitCode}}' "$worker")" = "exited 0" ] || die "the worker did not exit 0 on SIGTERM"
  docker logs "$worker" >"$work/worker-d.log" 2>&1
  grep -qF '"status":"stopped"' "$work/worker-d.log" || die "the worker logged no stopped line: $(tail -5 "$work/worker-d.log")"
  ok "the worker stopped on SIGTERM within its own 30 seconds, logged stopped and exited 0"
fi

# The loop's first run starts with the container and races the instance's boot.
# Whatever its result, it is over before the run below takes the backup lock.
for _ in $(seq 1 240); do
  docker logs "$backup" >"$work/loop-a.log" 2>&1 || true
  grep -qE 'complete at /backups/|backup-loop: run at' "$work/loop-a.log" && break
  sleep 1
done
grep -qF 'dumping database riftal_alpha' "$work/loop-a.log" || die "backup's loop never began a run: $(tail -10 "$work/loop-a.log")"
grep -qE 'complete at /backups/|backup-loop: run at' "$work/loop-a.log" || die "backup's first run never ended: $(tail -10 "$work/loop-a.log")"
ok "backup's loop ran at once on the same up: $(grep -oE 'complete at /backups/[^ ]*|backup-loop: run at [^ ]* failed' "$work/loop-a.log" | head -1)"

# The marker row's table. The stubs' migrations create this accounts table; a
# real schema has its own, so the row goes in a table of the run's own, which
# the backup login's schema-wide SELECT puts in the dump.
table=accounts
if [ -n "$REAL" ]; then
  [ -n "${DEVTOOLS_IMAGE:-}" ] || die "DEVTOOLS_IMAGE is unset; release-rehearsal.sh exports it"
  # After the loop's first run, so no held capture is in the login's way.
  golive_reads "$instance" "$work/boot-a.log" "$work"
  table=riftal_smoke_marker
  sql_root "CREATE TABLE $table (id INT NOT NULL PRIMARY KEY, balance BIGINT NOT NULL)"
fi

section "a coordinated backup while the instance runs"
marker="riftal_smoke_marker_$(rand)"
sql_root "INSERT INTO $table (id, balance) VALUES (1, 500)"
dc exec -T "$INSTANCE" sh -c 'printf "%s\n" "$0" >"/data/worlds/$1/riftal-smoke-marker"' "$marker" "$level"
dc exec -T backup bash /opt/riftal/ops/deploy/backup.sh >"$work/backup-a.log" 2>&1 || die "backup.sh failed: $(tail -20 "$work/backup-a.log")"
set_dir="$(sed -n 's|.*complete at /backups/\([^ ]*\)$|\1|p' "$work/backup-a.log" | tail -n1)"
[ -n "$set_dir" ] || die "backup.sh did not report a complete set: $(tail -10 "$work/backup-a.log")"
grep -qF "volume $DATA_MOUNT is held for request" "$work/backup-a.log" || die "backup.sh did not hold the running instance: $(cat "$work/backup-a.log")"
manifest="$(dc exec -T backup cat "/backups/$set_dir/manifest.txt")"
check "the set's manifest holds the volume and carries a capture_fence line" manifest_check "$manifest" "$DATA_MOUNT"
printf '        %s\n' "$(grep -E '^capture_(mode|fence)' <<<"$manifest")"

stop_instance "$instance" "$work/stop-a.log"
ok "the instance stopped on stop and exited 0"
dc down -t 10 >/dev/null 2>&1 || die "down failed"

section "the set restored onto fresh volumes"
name_volumes b
new_volume "$MYSQL_VOL"
new_volume "$DATA_VOL"
volumes+=("$CAPTURE_VOL")
# A volume takes its owner from the image path it is first mounted at, and B has
# no /data, so the instance's user would otherwise find a root-owned one.
docker run --rm -m 1g --cpus 1 --network none -v "$DATA_VOL:/data" --entrypoint true "$R_COMMITTED"
dc up -d mysql >"$work/up-b.log" 2>&1 || die "mysql did not start: $(tail -20 "$work/up-b.log")"
await_healthy "$(cid mysql)" 120

# What is read back after the restore can then only have come from the set.
tables="$(sql_root "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'riftal_alpha' AND table_name = '$table'")"
[ "$tables" = 0 ] || die "the fresh database already holds the $table table"
docker run --rm -m 1g --cpus 1 --network none -v "$DATA_VOL:/data:ro" --entrypoint test "$B_COMMITTED" \
  ! -e "/data/worlds/$level/riftal-smoke-marker" || die "the fresh instance volume already holds the marker"
ok "before the restore the fresh volumes hold neither the $table table nor the marker"

docker run --rm -m 1g --cpus 1 --network none --user root -v "$SETS_VOL:/backups" --entrypoint bash "$B_COMMITTED" -c \
  'cp -a "/backups/$0" "/backups/$0-unfenced" && sed -i "/^capture_fence:/d" "/backups/$0-unfenced/manifest.txt"' "$set_dir"
if restore_set "$set_dir-unfenced" >"$work/restore-unfenced.log" 2>&1; then
  die "restore.sh accepted a set with no capture_fence line"
fi
grep -qF 'the manifest has no capture_fence line' "$work/restore-unfenced.log" \
  || die "restore.sh refused the unfenced set without naming its fence: $(tail -5 "$work/restore-unfenced.log")"
ok "restore.sh refuses a copy of the set that has no capture_fence line, with no override set"
printf '        %s\n' "$(grep -F 'no capture_fence line' "$work/restore-unfenced.log")"
docker run --rm -m 1g --cpus 1 --network none -v "$SETS_VOL:/backups" --entrypoint rm "$B_COMMITTED" -rf "/backups/$set_dir-unfenced"

restore_set "$set_dir" >"$work/restore.log" 2>&1 || die "restore.sh failed: $(tail -10 "$work/restore.log")"
grep -qF 'complete, database riftal_alpha and 1 world volume(s) rebuilt' "$work/restore.log" \
  || die "restore.sh did not report a rebuilt volume: $(tail -5 "$work/restore.log")"
ok "the set restored as root onto fresh volumes with neither override"
[ "$(sql_root 'SELECT COUNT(*) FROM capture_fence WHERE request_id IS NULL AND raised_until IS NULL')" = 1 ] \
  || die "the restored capture fence is still raised"
ok "the restored capture fence is lowered"

run_migrate "$work/migrate-b.log"
grep -qF "nothing pending, $applied migration(s) already applied" "$work/migrate-b.log" \
  || die "the second migrate did not find all $applied migrations applied: $(tail -10 "$work/migrate-b.log")"
for name in accounts mines ranks economy cells effects items rares welcome backup; do
  grep -qF "provisioned login $name" "$work/migrate-b.log" || die "the second migrate did not provision $name: $(tail -12 "$work/migrate-b.log")"
done
ok "the second migrate provisioned every login the dump does not carry"

dc up -d >"$work/up-b2.log" 2>&1 || die "up failed on the restored state: $(tail -20 "$work/up-b2.log")"
instance="$(cid "$INSTANCE")"
await_done "$instance" "$work/boot-b.log"
check "the boot on the restored state reached LOADS" bash "$ROOT/images/loads-check.sh" "$work/boot-b.log"
present="$(grep -c 'seed-levels: [a-z0-9_]* present at' "$work/boot-b.log" || true)"
if [ "$present" -ne "${#zones[@]}" ] || grep -qE 'seeded at|LEVEL DIFFERS' "$work/boot-b.log"; then
  die "the restored boot seeded or differed instead of finding its levels present: $(grep -E 'seed-levels|LEVEL' "$work/boot-b.log")"
fi
ok "the restored boot found every zone present and seeded nothing"
await_healthy "$instance" 240

balance="$(sql_root "SELECT balance FROM $table WHERE id = 1")"
[ "$balance" = 500 ] || die "the restored balance is '$balance', not 500"
# The accounts login holds no grant on a table of the run's own, so on real
# images it reads the schema's accounts table instead.
login_sql='SELECT balance FROM accounts WHERE id = 1' login_want=500
[ -z "$REAL" ] || login_sql='SELECT 500 FROM (SELECT COUNT(*) FROM accounts) AS readable'
login_balance="$(dc exec -T -e "MYSQL_PWD=$RIFTAL_DB_PASSWORD_ACCOUNTS" mysql mysql -h127.0.0.1 -uaccounts -N -B riftal_alpha -e "$login_sql")" \
  || die "the accounts login cannot read the restored accounts table"
[ "$login_balance" = "$login_want" ] || die "the accounts login reads '$login_balance', not $login_want"
ok "the balance read back as 500 through root, and the accounts login reads the restored accounts table"
read_marker="$(dc exec -T "$INSTANCE" cat "/data/worlds/$level/riftal-smoke-marker")"
[ "$read_marker" = "$marker" ] || die "the marker file in $level reads '$read_marker', not '$marker'"
ok "the marker file in level $level read back as it was at backup time"

stop_instance "$instance" "$work/stop-b.log"
ok "the restored instance stopped on stop and exited 0"
dc down -t 10 >/dev/null 2>&1 || die "down failed"

printf '\n%s assertions passed: the %s compose restored its own backup.\n' "$PASSES" "$STACK"

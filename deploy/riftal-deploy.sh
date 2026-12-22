#!/usr/bin/env bash
# The release update on the production host, run by the service user of rootless
# Docker (riftal-infra#1826): status, fetch <tag> <release digest> <ops digest>,
# plan <tag>, go <tag> [--now], back, on images already loaded. fetch is how they
# get loaded from the private registry: it pulls both by digest, checks them and
# gives them their local names, and touches nothing that runs. --tree <dir> is the
# new tag's tree (deploy/production/ and instances/), default
# $RELEASES_DIR/release-<tag>. The running tag and tree come from the instance
# container's labels. GREEN, AMBER and RED are in ROLLOUT.md; go takes GREEN only.
# A run killed midway keeps its lock.
set -uo pipefail

STATE_DIR="${RIFTAL_DEPLOY_STATE:-$HOME/.riftal-deploy}"
SECRETS="${RIFTAL_DEPLOY_SECRETS:-/etc/riftal/production/secrets.env}"
RELEASES_DIR="${RIFTAL_DEPLOY_RELEASES:-$HOME}"
PROJECT="${RIFTAL_DEPLOY_PROJECT:-}"
IMAGE="${RIFTAL_DEPLOY_IMAGE:-riftal/pocketmine-mp}"
OPS_IMAGE="${RIFTAL_DEPLOY_OPS_IMAGE:-riftal/backup}"
# The packages deploy/registry-push.sh sends to.
REGISTRY_RELEASE=ghcr.io/riftal-games/riftal-release
REGISTRY_OPS=ghcr.io/riftal-games/riftal-ops
DATA_VOLUME="${PRODUCTION_DATA_VOLUME:-riftal-world}"
SETS_VOLUME="${PRODUCTION_SETS_VOLUME:-riftal-sets}"
POLL="${RIFTAL_DEPLOY_POLL:-5}"
IDLE_SECONDS="${RIFTAL_DEPLOY_IDLE_SECONDS:-60}"
GIVE_UP_SECONDS="${RIFTAL_DEPLOY_GIVE_UP_SECONDS:-1800}"
NOW_GRACE_SECONDS="${RIFTAL_DEPLOY_NOW_GRACE_SECONDS:-60}"
BACKUP_WAIT_SECONDS="${RIFTAL_DEPLOY_BACKUP_WAIT_SECONDS:-300}"
HEALTH_SECONDS="${RIFTAL_DEPLOY_HEALTH_SECONDS:-300}"
SETTLE_SECONDS="${RIFTAL_DEPLOY_SETTLE_SECONDS:-15}"
WATCH_SECONDS="${RIFTAL_DEPLOY_WATCH_SECONDS:-300}"
WORKER_SECONDS="${RIFTAL_DEPLOY_WORKER_SECONDS:-60}"

NOW_LINE='say The server restarts for an update in one minute. Your progress is saved.'
GATE_CLOSED='Dev gate closed: operator item creation is off'
PROJECT_ARGS=()
[ -z "$PROJECT" ] || PROJECT_ARGS=(-p "$PROJECT")
LOCKED=0 CLASS=green LOG=/dev/null
REASONS=()
say() { printf '%s %s\n' "$(date -u +%H:%M:%SZ)" "$*"; }
stop_run() { say "STOP: $*"; exit 1; }
usage() { echo 'usage: riftal-deploy.sh status | fetch <tag> <release digest> <ops digest> | plan <tag> [--tree <dir>] | go <tag> [--now] [--tree <dir>] | back' >&2; exit 2; }
tail_log() { tail -n "$2" "$1" 2>/dev/null | sed -E 's/([0-9]{1,3}\.){3}[0-9]{1,3}/x.x.x.x/g' | cut -c1-160 | sed 's/^/    /'; }
polls() { echo $((($1 + POLL - 1) / POLL)); }
# $1 a tree, then compose arguments.
dcf() {
  local tree="$1"
  shift
  (cd "$tree" && docker compose "${PROJECT_ARGS[@]}" --env-file "$SECRETS" \
    -f deploy/production/compose.yaml -f deploy/production/feedback.compose.yaml "$@")
}
dcl() { dcf "$@" >>"$LOG" 2>&1; }
label() { docker image inspect --format "{{index .Config.Labels \"$2\"}}" "$1" 2>/dev/null; }
health() { docker inspect --format '{{.State.Health.Status}}' "$1" 2>/dev/null; }
restarts() { docker inspect --format '{{.RestartCount}}' "$1" 2>/dev/null; }
# attach returns only when the container exits, so a line that does not stop it
# is cut off after $3 seconds. docker attach ignores TERM, so the cut is a KILL,
# which ends only the attach client and leaves the container running.
console() { printf '%s\n' "$2" | timeout -s KILL "$3" docker attach --sig-proxy=false "$1" >/dev/null 2>&1; }
lock_take() {
  { mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR"; } || stop_run "cannot create the state directory"
  mkdir "$STATE_DIR/lock" 2>/dev/null || stop_run "another run holds the lock (process $(cat "$STATE_DIR/lock/pid" 2>/dev/null || echo unknown)); nothing changed"
  echo $$ >"$STATE_DIR/lock/pid"
  LOCKED=1
  LOG="$STATE_DIR/run.log"; : >"$LOG"
}
trap '[ "$LOCKED" != 1 ] || rm -rf "$STATE_DIR/lock"' EXIT
trap 'LOCKED=2; stop_run "interrupted; the lock is kept, read status before another run"' INT TERM HUP
# Sets CUR_ID, CUR_TAG and CUR_TREE from the one instance container.
current() {
  local ids wd filters=(--filter label=com.docker.compose.service=instance)
  [ -z "$PROJECT" ] || filters+=(--filter "label=com.docker.compose.project=$PROJECT")
  mapfile -t ids < <(docker ps -aq "${filters[@]}" 2>/dev/null)
  [ "${#ids[@]}" -eq 1 ] || stop_run "found ${#ids[@]} instance containers, not one"
  CUR_ID="${ids[0]}"
  CUR_TAG="$(docker inspect --format '{{.Config.Image}}' "$CUR_ID" 2>/dev/null)"
  CUR_TAG="${CUR_TAG#"$IMAGE":}"
  wd="$(docker inspect --format '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$CUR_ID" 2>/dev/null)"
  CUR_TREE="${wd%/deploy/production}"
  [ -n "$CUR_TAG" ] && [ -d "$CUR_TREE" ] || stop_run "cannot read the running tag and its tree"
}

# The larger of the status answer's count and the log's joins less leaves; no
# answer counts as one player.
players_on() {
  local c="$1" out joins leaves log_n line fields
  [ "$(docker inspect --format '{{.State.Running}}' "$c" 2>/dev/null)" = true ] || { echo 0; return; }
  out="$(docker logs "$c" 2>&1)" || { echo 1; return; }
  joins="$(grep -c 'logged in with entity id' <<<"$out")"
  leaves="$(grep -c 'left the game' <<<"$out")"
  log_n=$((joins > leaves ? joins - leaves : 0))
  line="$(docker exec "$c" php /opt/riftal/boot/raknet-ping.php 2>/dev/null)" || line=""
  IFS=';' read -r -a fields <<<"$line"
  [[ "${fields[0]:-}" = MCPE && "${fields[4]:-}" =~ ^[0-9]+$ ]] || { echo $((log_n > 0 ? log_n : 1)); return; }
  echo $((fields[4] > log_n ? fields[4] : log_n))
}

wait_empty() {
  local need i zero=0
  need="$(polls "$IDLE_SECONDS")"
  for ((i = 0; i < $(polls "$GIVE_UP_SECONDS"); i++)); do
    if [ "$(players_on "$1")" = 0 ]; then
      zero=$((zero + 1))
      [ "$zero" -lt "$need" ] || return 0
    else
      zero=0
    fi
    sleep "$POLL"
  done
  return 1
}

wait_for() {
  local i n
  n="$(polls "$1")"; shift
  for ((i = 0; i < n; i++)); do
    "$@" && return 0
    sleep "$POLL"
  done
  return 1
}
# $1 a tree. The backup service is mid-copy from its `dumping database` line to
# its `complete at` or `failed` line.
backup_idle() { ! dcf "$1" logs --no-color backup 2>&1 | awk '/dumping database/{b=1} /complete at|run at .* failed/{b=0} END{exit !b}'; }
healthy() { [ "$(health "$1")" = healthy ]; }
worker_up() { local log; log="$(dcf "$NEW_TREE" logs --no-color --no-log-prefix feedback 2>&1)"; grep -q 'webhook read' <<<"$log"; }

# $1 a tree, $2 an instance container, $3 set on the way back. The game's own
# `stop`, then exit 0 and the core's closing line. A server that never reached
# Done holds no world, and one on the way back may have crashed or been parked
# and not hear a console, so those containers are stopped as containers. Logs are
# captured before grep: a match that ends the pipe early fails docker under pipefail.
stop_game() {
  local t1 log
  [ "$(docker inspect --format '{{.State.Running}}' "$2" 2>/dev/null)" = true ] || return 0
  log="$(docker logs "$2" 2>&1)"
  if [ -n "${3:-}" ] || ! grep -q '\]: Done (' <<<"$log"; then
    dcl "$1" stop -t 120 instance
    log="$(docker logs --tail 200 "$2" 2>&1)"
    [ -z "${3:-}" ] || grep -qF 'Stopping other threads' <<<"$log" || say "the log holds no 'Stopping other threads': the game may not have saved"
    return 0
  fi
  t1="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  console "$2" stop 180
  [ "$(timeout 120 docker wait "$2" 2>/dev/null)" = 0 ] || return 1
  log="$(docker logs --since "$t1" "$2" 2>&1)"
  grep -qF 'Stopping other threads' <<<"$log"
}

# $1 red or amber, $2 why. A class only rises.
raise() {
  if [ "$CLASS" = green ] || [ "$1" = red ]; then CLASS="$1"; fi
  REASONS+=("$1: $2")
}
# $1 a tree, $2 its tag. The compose files and instance definitions, tag blanked.
bundle() {
  local f
  (cd "$1" && for f in deploy/production/compose.yaml deploy/production/feedback.compose.yaml instances/*/image instances/*/instance.env; do
    [ ! -f "$f" ] || { printf '== %s\n' "$f"; sed "s/${2//./\\.}/@TAG@/g" "$f"; }
  done)
}
names() { (cd "$1" && grep -ohE '\$\{[A-Za-z_][A-Za-z0-9_]*' deploy/production/*.yaml 2>/dev/null | sort -u); }
mysql_pin() { sed -n 's/^    image: \(mysql@sha256:[0-9a-f]\{64\}\)$/\1/p' "$1/deploy/production/compose.yaml" 2>/dev/null; }
# The sha256 of items.yml inside the image's phar: the phar's bytes change with
# every build, the list does not. Prints nothing when it is missing or empty.
item_hash() {
  # shellcheck disable=SC2016
  timeout 120 docker run --rm --network none -m 256m --cpus 1 --entrypoint php "$IMAGE:$1" -r \
    '$s = @file_get_contents("phar:///opt/riftal/plugins/RiftalItems.phar/resources/items.yml"); if ($s === false || $s === "") exit(1); echo hash("sha256", $s);' 2>/dev/null
}
# A copy of the block in images/plugins/dev-plugins.sh, since this script is
# copied to a host as one file. images/plugins/dev-plugins-selftest.sh compares them.
# dev-plugins begin
# RiftalCapture itself ships: every backup needs it (ADR 015).
DEV_PLUGINS=('RiftalDev*' 'RiftalCapture?*' 'DesignBridge*' 'DevTools*' 'DevFaults*' '*Probe*' 'CustodyShutdown*')

# $1 a plugin's file name or declared name. Succeeds when it is a dev plugin's,
# in any letter case.
dev_plugin() {
  local name="${1,,}" pattern
  name="${name%.phar}"
  name="${name%.php}"
  for pattern in "${DEV_PLUGINS[@]}"; do
    # shellcheck disable=SC2053
    if [[ "$name" == ${pattern,,} ]]; then return 0; fi
  done
  return 1
}

# Reads "<file><tab><declared name>" lines and prints one line for each that is
# a dev plugin.
dev_plugin_matches() {
  local file name
  while IFS=$'\t' read -r file name; do
    if dev_plugin "$file"; then
      printf '%s\n' "$file"
    elif dev_plugin "$name"; then
      printf '%s, which declares the name %s\n' "$file" "$name"
    fi
  done
}

# PHP for `php -r`, with a plugin folder as its argument. Prints a
# "<file><tab><declared name>" line for each entry, the name as core reads it:
# from plugin.yml in a phar, from the @name lines of a script. Exits 1, with the
# reason on stderr, for a folder it cannot list, one that holds nothing and a
# plugin whose name it cannot read.
DEV_PLUGIN_SCAN='
$dir = $argv[1] ?? "";
$files = is_dir($dir) ? array_diff(scandir($dir), [".", ".."]) : [];
if ($files === []) {
  fwrite(STDERR, "no plugin can be listed in \"$dir\"\n");
  exit(1);
}
$status = 0;
foreach ($files as $file) {
  $names = [""];
  $kind = strtolower(pathinfo($file, PATHINFO_EXTENSION));
  if ($kind === "phar") {
    $text = @file_get_contents("phar://$dir/$file/plugin.yml");
    $yml = $text === false ? null : @yaml_parse($text);
    $names = [is_array($yml) ? ($yml["name"] ?? null) : null];
  } elseif ($kind === "php") {
    $text = (string) @file_get_contents("$dir/$file");
    preg_match_all("~(*ANYCRLF)^[\\t ]*(?:/?\\*+[\\t ]*)?@name[\\t ]+(.+?)[\\t ]*(?:\\*/)?[\\t ]*$~m", $text, $found);
    $names = $found[1] === [] ? [null] : $found[1];
  }
  foreach ($names as $name) {
    if ($name !== "" && (!is_scalar($name) || preg_match("~^[A-Za-z0-9 _.-]+$~D", (string) $name) !== 1)) {
      fwrite(STDERR, "$file: its plugin name cannot be read\n");
      $status = 1;
      continue;
    }
    echo $file, "\t", $name, "\n";
  }
}
exit($status);
'
# dev-plugins end

# $1 a tag. Prints a line for each dev plugin in that release image's own plugin
# folder, and fails when the folder cannot be read.
dev_plugins_in_image() {
  local plugins
  plugins="$(timeout 120 docker run --rm --network none -m 256m --cpus 1 --entrypoint php "$IMAGE:$1" \
    -r "$DEV_PLUGIN_SCAN" /opt/riftal/plugins 2>/dev/null)" || return 1
  dev_plugin_matches <<<"$plugins"
}
# $1 a boot log. Prints a line for each dev plugin it shows on the roster,
# loading or enabled.
dev_plugins_in_log() {
  sed -nE 's/^roster [0-9a-f]{64} [ *]([^ ]+)$/\1/p; s/.*\]: (Loading|Enabling) ([^ ]+).*/\2/p' <<<"$1" | dev_plugin_matches | sort -u
}
# $1 a label, $2 the image name. Succeeds when both tags carry the same value.
same_label() { [ "$(label "$2:$CUR_TAG" "$1")" = "$(label "$2:$NEW_TAG" "$1")" ]; }

# Compares the new tag and tree with the running ones and sets CLASS and REASONS.
classify() {
  local k a b
  CLASS=green
  REASONS=()
  [ -f "$NEW_TREE/deploy/production/compose.yaml" ] || { raise red "the tree holds no deploy/production/compose.yaml"; return; }
  for k in "$IMAGE" "$OPS_IMAGE"; do
    docker image inspect "$k:$NEW_TAG" >/dev/null 2>&1 || raise red "$k:$NEW_TAG is not on this host"
  done
  [ "$CLASS" = green ] || return
  same_label org.riftal.core-image "$IMAGE" || raise red "the core image differs"
  [ "$(label "$IMAGE:$CUR_TAG" org.riftal.levels | sed 's/:[0-9a-f]*//g')" = "$(label "$IMAGE:$NEW_TAG" org.riftal.levels | sed 's/:[0-9a-f]*//g')" ] || raise red "the levels differ"
  [ "$(mysql_pin "$CUR_TREE")" = "$(mysql_pin "$NEW_TREE")" ] || raise red "the MySQL digest differs"
  [ "$(names "$CUR_TREE")" = "$(names "$NEW_TREE")" ] || raise red "the secret names the compose files read differ"
  [ "$(bundle "$CUR_TREE" "$CUR_TAG")" = "$(bundle "$NEW_TREE" "$NEW_TAG")" ] || raise red "compose files or instance definitions differ beyond the tag"
  dcf "$NEW_TREE" config --quiet >/dev/null 2>&1 || raise red "the new compose files do not resolve against the secrets file"
  same_label org.riftal.migrations-sha256 "$OPS_IMAGE" || raise amber "the migrations differ"
  same_label org.riftal.grants-sha256 "$OPS_IMAGE" || raise amber "the grants differ"
  a="$(item_hash "$CUR_TAG")" || a=
  b="$(item_hash "$NEW_TAG")" || b=
  if [[ ! "$a" =~ ^[0-9a-f]{64}$ || ! "$b" =~ ^[0-9a-f]{64}$ ]]; then
    raise red "items.yml cannot be read from both release images"
  elif [ "$a" != "$b" ]; then
    raise amber "the item list differs"
  fi
  if ! a="$(dev_plugins_in_image "$NEW_TAG")"; then
    raise red "the plugins in the new release image cannot all be read"
  elif [ -n "$a" ]; then
    raise red "the new release image holds a dev plugin: ${a//$'\n'/; }"
  fi
}

print_class() {
  local r
  say "class $(tr "[:lower:]" "[:upper:]" <<<"$CLASS"): $CUR_TAG to $NEW_TAG"
  for r in "${REASONS[@]}"; do say "  $r"; done
  if [ "$CLASS" = green ]; then
    say "way back: a tag swap, once by itself if nobody has joined, or by back"
  else
    say "go refuses this release"
  fi
}

# Prints the first finding in the new tag's start, or nothing.
boot_findings() {
  local log out want ports dev
  log="$(dcf "$NEW_TREE" logs --no-color --no-log-prefix --since "$SINCE" instance 2>&1)"
  dev="$(dev_plugins_in_log "$log")"
  [ -z "$dev" ] || { echo "the boot log names a dev plugin: ${dev//$'\n'/; }"; return; }
  out="$(docker run --rm -i -m 1g --cpus 1 --network none "$OPS_IMAGE:$NEW_TAG" \
    bash -c 'cat >/tmp/boot.log && exec /opt/riftal/ops/images/loads-check.sh /tmp/boot.log' <<<"$log" 2>&1)"
  grep -q '^LOADS PASS' <<<"$out" || { echo "the boot log does not pass LOADS"; return; }
  [ "$(grep -cF "$GATE_CLOSED" <<<"$log")" = 1 ] || { echo "the closed dev gate line is not there exactly once"; return; }
  ! grep -qE 'start-release\.sh:|RIFTAL BOOT LOOP' <<<"$log" || { echo "the boot logged a refusal"; return; }
  [ "$(restarts "$NEW_ID")" = 0 ] || { echo "the instance restarted"; return; }
  [ "$(docker inspect --format '{{.Config.Image}}' "$NEW_ID")" = "$IMAGE:$NEW_TAG" ] || { echo "the instance does not run the new tag"; return; }
  want="$(sed -n 's/^INSTANCE_BIND=//p' "$SECRETS" 2>/dev/null | tail -n 1)"
  ports="$(docker inspect --format '{{json .NetworkSettings.Ports}}' "$NEW_ID" | grep -o '"HostIp":"[^"]*"' | sort -u)"
  [ "$ports" = "\"HostIp\":\"${want:-127.0.0.1}\"" ] || echo "the ports are not published on the bound address alone"
}

# $1 the tree to leave, $2 the tree to return to. One attempt. A backup copy is
# waited out first, so one that never ends leaves the stack as it was.
swap_back() {
  local c
  wait_for "$BACKUP_WAIT_SECONDS" backup_idle "$1" || { say "a backup copy is still running, nothing stopped"; return 1; }
  dcl "$1" stop feedback
  c="$(dcf "$1" ps -q instance 2>/dev/null)"
  [ -z "$c" ] || stop_game "$1" "$c" back
  wait_for "$BACKUP_WAIT_SECONDS" backup_idle "$1" || { say "a backup copy started during the stop and is left to finish"; return 1; }
  dcl "$1" stop -t 10 backup
  dcl "$2" up -d mysql backup instance feedback
  wait_for "$HEALTH_SECONDS" healthy "$(dcf "$2" ps -q instance 2>/dev/null)"
}

# $1 why. Nothing has been migrated, so the old tag starts again as it was.
restore_old() {
  say "$1; bringing the old tag back"
  dcl "$CUR_TREE" up -d mysql backup instance feedback
  wait_for "$HEALTH_SECONDS" healthy "$(dcf "$CUR_TREE" ps -q instance 2>/dev/null)" || stop_run "$1; the old tag did not come back healthy, read the instance log"
  stop_run "$1; the old tag is healthy again"
}

# $1 what failed once the stack runs the new tag. Goes back once when nobody has
# joined. A log that cannot be read counts as a join (ROLLOUT.md, "When a restore
# is a rollback").
switched_fail() {
  local log
  say "$1"
  if [ -z "$NEW_ID" ] || { log="$(docker logs "$NEW_ID" 2>&1)" && ! grep -q 'logged in with entity id' <<<"$log"; }; then
    say "nobody has joined: going back once"
    if swap_back "$NEW_TREE" "$CUR_TREE"; then
      rm -f "$STATE_DIR/previous"
      stop_run "$1; the old tag is healthy again"
    fi
    stop_run "$1; the way back did not finish, nothing more is tried"
  fi
  stop_run "$1; a player has joined, no automatic way back, back is the owner's word"
}

plain_tag() { [ "$1" != latest ] && [[ "$1" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]]; }

resolve_new() {
  plain_tag "$1" || stop_run "'$1' is not a plain tag"
  NEW_TAG="$1"
  NEW_TREE="${TREE_ARG:-$RELEASES_DIR/release-$1}"
  [ "$NEW_TAG" != "$CUR_TAG" ] || stop_run "$1 is the running tag already"
  [ -d "$NEW_TREE" ] || stop_run "no tree for $1; extract it first"
  [ -r "$SECRETS" ] || stop_run "the secrets file cannot be read"
}

parse_release_args() {
  [ $# -ge 1 ] || usage
  NEW_TAG="$1" NOW=0 TREE_ARG=""
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --now) NOW=1 ;;
      --tree) TREE_ARG="${2:-}"; shift ;;
      *) usage ;;
    esac
    shift
  done
}

step_wait() {
  if [ "$NOW" = 1 ]; then
    console "$CUR_ID" "$NOW_LINE" 5
    say "told the players, waiting ${NOW_GRACE_SECONDS}s"
    sleep "$NOW_GRACE_SECONDS"
  else
    wait_empty "$CUR_ID" || stop_run "the server was not empty within ${GIVE_UP_SECONDS}s, nothing changed"
    say "players: none for ${IDLE_SECONDS}s"
  fi
}

step_custody() {
  local out="$STATE_DIR/custody.log" rc
  docker run --rm -i -m 1g --cpus 1 --network none -v "$DATA_VOLUME":/data:ro "$OPS_IMAGE:$CUR_TAG" bash -s >"$out" 2>&1 <<'EOF'
set -e
cd /tmp
shopt -s nullglob
cat /data/log_archive/*.log /data/server.log \
  | awk '/\/INFO\]: Loading server configuration/ { n++ } { print > sprintf("life-%03d.log", n) }'
/opt/riftal/ops/deploy/custody-alert-check.sh life-*.log
EOF
  rc=$?
  if [ "$rc" != 0 ] || ! grep -q '^CUSTODY OK' "$out"; then
    tail_log "$out" 3
    stop_run "the custody check did not pass (exit $rc), nothing changed"
  fi
  say "custody: ok"
}

step_stop() {
  wait_for "$BACKUP_WAIT_SECONDS" backup_idle "$CUR_TREE" || stop_run "a backup copy is running, nothing stopped"
  dcl "$CUR_TREE" stop feedback
  stop_game "$CUR_TREE" "$CUR_ID" || restore_old "the game did not stop cleanly"
  wait_for "$BACKUP_WAIT_SECONDS" backup_idle "$CUR_TREE" || restore_old "a backup copy started during the stop"
  dcl "$CUR_TREE" stop -t 10 backup
  say "worker and game stopped cleanly"
}
# Sets SET_NAME. The set is complete only with its stopped mode and fence lines.
step_set() {
  local log="$STATE_DIR/set.log" rc
  dcf "$CUR_TREE" run --rm -T backup /opt/riftal/ops/deploy/backup.sh >"$log" 2>&1
  rc=$?
  SET_NAME="$(sed -nE 's/^backup ([0-9TZ]+): complete at \/backups\/.*/\1/p' "$log" | tail -n 1)"
  if [ "$rc" != 0 ] || [ -z "$SET_NAME" ] \
    || ! docker run --rm -m 1g --cpus 1 --network none -v "$SETS_VOLUME":/backups:ro "$OPS_IMAGE:$CUR_TAG" \
      cat "/backups/$SET_NAME/manifest.txt" 2>/dev/null | awk '/^capture_mode\.riftal-world: stopped$/{m=1} /^capture_fence: ./{f=1} END{exit !(m&&f)}'; then
    tail_log "$log" 3
    restore_old "no complete set was taken (exit $rc)"
  fi
  say "set $SET_NAME taken with everything stopped"
}
step_grants() {
  local g="$STATE_DIR/grants" t
  for t in "$CUR_TAG" "$NEW_TAG"; do
    docker run --rm -m 256m --cpus 1 --network none "$OPS_IMAGE:$t" cat /opt/riftal/sql/grants.sql >"$g-$t.sql" 2>/dev/null || restore_old "the grants of $t cannot be read"
  done
  (cd "$NEW_TREE" && INSTANCE_IMAGE="$IMAGE" INSTANCES_DIR=instances bash deploy/grants-revoke-check.sh "$g-$NEW_TAG.sql" "$NEW_TAG" "$CUR_TAG=$g-$CUR_TAG.sql") >"$STATE_DIR/grants.log" 2>&1 \
    || { tail_log "$STATE_DIR/grants.log" 3; restore_old "the grants check refuses"; }
  say "grants: ok"
}
# No restore follows a failure here: ROLLOUT.md, "A migration that fails partway".
step_migrate() {
  local log="$STATE_DIR/migrate.log" mysql rc end start
  start="cd $CUR_TREE && docker compose ${PROJECT_ARGS[*]} --env-file $SECRETS -f deploy/production/compose.yaml -f deploy/production/feedback.compose.yaml up -d mysql backup instance feedback"
  end="the set is $SET_NAME. $CUR_TAG can be started again, unless a migration itself failed (ROLLOUT.md, \"A migration that fails partway\"), with this command:"$'\n'"    $start"$'\n'"  Do not use back, its previous tag is an older release."
  mysql="$(dcf "$NEW_TREE" ps -q mysql 2>/dev/null)"
  dcf "$NEW_TREE" run --rm -T migrate >"$log" 2>&1
  rc=$?
  if [ "$rc" != 0 ] || ! grep -q 'binlog-check: PASS' "$log"; then
    tail_log "$log" 5
    stop_run "migrate failed (exit $rc). Nothing more is done: no instance starts and nothing is restored; $end"
  fi
  grep -qE 'applied [0-9]+ pending' "$log" && stop_run "a green release applied migrations. No instance starts and nothing is restored; $end"
  [ "$mysql" = "$(dcf "$NEW_TREE" ps -q mysql 2>/dev/null)" ] || stop_run "MySQL was recreated by migrate; no instance starts; $end"
  say "migrate: ok"
}
# Sets NEW_ID. previous is written here, before the first start that can fail.
step_start() {
  local found
  printf '%s %s\n' "$CUR_TAG" "$CUR_TREE" >"$STATE_DIR/previous"
  SINCE="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  dcl "$NEW_TREE" up -d mysql backup instance
  NEW_ID="$(dcf "$NEW_TREE" ps -q instance 2>/dev/null)"
  if [ -z "$NEW_ID" ] || ! wait_for "$HEALTH_SECONDS" healthy "$NEW_ID"; then switched_fail "the new tag is not healthy"; fi
  say "healthy on $NEW_TAG"
  sleep "$SETTLE_SECONDS"
  found="$(boot_findings)"
  [ -z "$found" ] || switched_fail "boot checks: $found"
  say "boot checks: ok"
}
step_worker() {
  dcl "$NEW_TREE" up -d --no-deps feedback
  if ! wait_for "$WORKER_SECONDS" worker_up || [ "$(restarts "$(dcf "$NEW_TREE" ps -aq feedback 2>/dev/null)")" != 0 ]; then
    stop_run "the worker did not start; the game is healthy on $NEW_TAG and is left running"
  fi
  [ "$NEW_ID" = "$(dcf "$NEW_TREE" ps -q instance 2>/dev/null)" ] || stop_run "the worker start replaced the game container"
  say "worker: started"
}
step_watch() {
  local i
  for ((i = 0; i < $(polls "$WATCH_SECONDS"); i++)); do
    if [ "$(health "$NEW_ID")" != healthy ] || [ "$(restarts "$NEW_ID")" != 0 ]; then switched_fail "the watch saw the game unhealthy or restarted"; fi
    sleep "$POLL"
  done
  say "watched ${WATCH_SECONDS}s: healthy, no restarts"
}
cmd_status() {
  local sets
  current
  sets="$(docker run --rm -m 1g --cpus 1 --network none -v "$SETS_VOLUME":/backups:ro "$OPS_IMAGE:$CUR_TAG" \
    sh -c 'ls -1 /backups | grep -E "^[0-9]{8}T[0-9]+Z$" | sort | tail -n 1' 2>/dev/null)"
  say "current $CUR_TAG, previous $(cut -d' ' -f1 "$STATE_DIR/previous" 2>/dev/null || echo none)"
  say "instance $(health "$CUR_ID"), restarts $(restarts "$CUR_ID"), players on $(players_on "$CUR_ID")"
  say "last saved set ${sets:-unreadable}"
}

# $1 a pulled reference by digest, $2 its digest. The image's own RepoDigests
# must name the reference, so a pull that landed on other content is caught.
digest_held() {
  docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$1" 2>/dev/null | grep -qxF "$1"
}
# $1 a pulled reference, $2 the local one. An existing tag is left as it is when
# it holds the same image and is never moved to another.
adopt() {
  local want have
  want="$(docker image inspect --format '{{.Id}}' "$1" 2>/dev/null)" || stop_run "cannot read the id of $1"
  if have="$(docker image inspect --format '{{.Id}}' "$2" 2>/dev/null)"; then
    [ "$have" = "$want" ] || stop_run "$2 is on this host as $have and the pulled image is $want; a tag is never moved, nothing more is tagged"
    return 0
  fi
  docker tag "$1" "$2" || stop_run "cannot tag $2"
}
# $1 the tag, $2 and $3 the registry's digests of the release and the ops image.
# Pulls both by digest, checks their digests, that the release image names the ops
# image's id and that both come from one build, and only then gives them their
# local names. It never stops, starts or recreates a container, and the login it
# pulls with is the one the owner typed on this host.
cmd_fetch() {
  local tag="${1:-}" rd="${2:-}" od="${3:-}" r o k want bid out="$STATE_DIR/fetch.log"
  [ $# -eq 3 ] || usage
  plain_tag "$tag" || stop_run "'$tag' is not a plain tag"
  [[ "$rd" =~ ^sha256:[0-9a-f]{64}$ && "$od" =~ ^sha256:[0-9a-f]{64}$ ]] || stop_run "a digest is not sha256:<64 hex>"
  [ ! -d "$STATE_DIR/lock" ] || stop_run "another run holds the lock; nothing pulled"
  { mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR"; } || stop_run "cannot create the state directory"
  r="$REGISTRY_RELEASE@$rd" o="$REGISTRY_OPS@$od"
  for k in "$r" "$o"; do
    docker pull "$k" >"$out" 2>&1 || { tail_log "$out" 3; stop_run "cannot pull $k; the owner's docker login to ghcr.io must be in place, nothing tagged"; }
    digest_held "$k" || stop_run "$k is not held under that digest after the pull, nothing tagged"
  done
  for k in org.riftal.infra-commit org.riftal.game-commit org.riftal.grants-sha256; do
    want="$(label "$r" "$k")"
    [ -n "$want" ] && [ "$want" = "$(label "$o" "$k")" ] || stop_run "the two images do not come from one build: $k differs, nothing tagged"
  done
  bid="$(docker image inspect --format '{{.Id}}' "$o" 2>/dev/null)"
  want="$(label "$r" org.riftal.backup-image)"
  [ -n "$bid" ] && [ "${want#sha256:}" = "${bid#sha256:}" ] || stop_run "the release image names ops image '$want' and the pulled one is '$bid', nothing tagged"
  adopt "$r" "$IMAGE:$tag"
  adopt "$o" "$OPS_IMAGE:$tag"
  say "fetched $tag: release $rd, ops $od"
  say "$IMAGE:$tag and $OPS_IMAGE:$tag are on this host; plan $tag reads them, nothing running was touched"
}
cmd_plan() {
  parse_release_args "$@"
  current
  resolve_new "$NEW_TAG"
  classify
  print_class
}

cmd_go() {
  parse_release_args "$@"
  lock_take
  current
  resolve_new "$NEW_TAG"
  classify
  print_class
  [ "$CLASS" = green ] || stop_run "$CLASS release, nothing changed"
  for step in wait custody stop set grants migrate start worker watch; do "step_$step"; done
  say "DONE $NEW_TAG, previous $CUR_TAG, set $SET_NAME"
}

cmd_back() {
  local tree
  lock_take
  current
  read -r NEW_TAG tree <"$STATE_DIR/previous" 2>/dev/null || stop_run "no previous tag is recorded"
  NEW_TREE="$tree"
  [ -d "$NEW_TREE" ] || stop_run "the previous tree is gone"
  classify
  print_class
  [ "$CLASS" = green ] || stop_run "back is a tag swap and this is not a green release"
  say "players on $(players_on "$CUR_ID")"
  swap_back "$CUR_TREE" "$NEW_TREE" || stop_run "the way back did not finish; read the instance log"
  printf '%s %s\n' "$CUR_TAG" "$CUR_TREE" >"$STATE_DIR/previous"
  say "back on $NEW_TAG, healthy"
}

case "${1:-}" in
  status) cmd_status ;;
  fetch) shift; cmd_fetch "$@" ;;
  plan) shift; cmd_plan "$@" ;;
  go) shift; cmd_go "$@" ;;
  back) cmd_back ;;
  *) usage ;;
esac

#!/usr/bin/env bash
# The release update on the production host, run by the service user of rootless
# Docker (riftal-infra#1826): status, fetch <tag> <release digest> <ops digest>,
# plan <tag>, go <tag> [--now], back, on images already loaded. fetch is how they
# get loaded from the private registry: it pulls both by digest, checks them and
# gives them their local names, and touches nothing that runs. --tree <dir> is the
# new tag's tree (deploy/production/ and instances/), default
# $RELEASES_DIR/release-<tag>. The running tag and tree come from the instance
# container's labels. GREEN, AMBER and RED are in ROLLOUT.md; go takes GREEN only.
# A run killed midway keeps its lock, with its pid, its start time, the boot it ran
# in and the step it reached. unlock removes a lock only when that process is gone
# and no one-off container of the project runs, and says what state the stack was
# left in and the one command that follows (ROLLOUT.md, "A deploy that was cut off").
# The game is stopped as a container (`docker compose stop`), never by `stop` on its
# console: the instance restarts unless an operator stopped it, so a console stop,
# which exits 0, would be started again at once.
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
usage() { echo 'usage: riftal-deploy.sh status | fetch <tag> <release digest> <ops digest> | plan <tag> [--tree <dir>] | go <tag> [--now] [--tree <dir>] | back | unlock' >&2; exit 2; }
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
# $1 a pid. Prints field 22 of its /proc stat, its start time in ticks after boot;
# nothing when it does not run. The command name in field 2 may hold spaces, so
# everything up to its closing bracket is cut first.
proc_start() { sed -e 's/^.*) //' "/proc/$1/stat" 2>/dev/null | awk '{print $20}'; }
boot_id() { cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown; }
# $1 a file of the lock, then its content. Only a run that holds the lock writes.
lock_put() {
  [ "$LOCKED" = 1 ] || return 0
  printf '%s\n' "${*:2}" >"$STATE_DIR/lock/$1"
}
lock_hint() { echo "if that run was cut off and is gone, 'riftal-deploy.sh unlock' says what state it left and what to run next"; }
lock_take() {
  { mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR"; } || stop_run "cannot create the state directory"
  mkdir "$STATE_DIR/lock" 2>/dev/null || stop_run "another run holds the lock (process $(cat "$STATE_DIR/lock/pid" 2>/dev/null || echo unknown)); nothing changed; $(lock_hint)"
  echo $$ >"$STATE_DIR/lock/pid"
  LOCKED=1
  lock_put start "$(proc_start $$)"
  lock_put boot "$(boot_id)"
  lock_put cmd "$1"
  lock_put step begin
  LOG="$STATE_DIR/run.log"; : >"$LOG"
}
trap '[ "$LOCKED" != 1 ] || rm -rf "$STATE_DIR/lock"' EXIT
trap 'LOCKED=2; stop_run "interrupted; the lock is kept, read status before another run"' INT TERM HUP
# Sets CUR_ID, CUR_TAG and CUR_TREE from the one instance container, or FIND_ERR.
find_instance() {
  local ids wd filters=(--filter label=com.docker.compose.service=instance)
  [ -z "$PROJECT" ] || filters+=(--filter "label=com.docker.compose.project=$PROJECT")
  mapfile -t ids < <(docker ps -aq "${filters[@]}" 2>/dev/null)
  [ "${#ids[@]}" -eq 1 ] || { FIND_ERR="found ${#ids[@]} instance containers, not one"; return 1; }
  CUR_ID="${ids[0]}"
  CUR_TAG="$(docker inspect --format '{{.Config.Image}}' "$CUR_ID" 2>/dev/null)"
  CUR_TAG="${CUR_TAG#"$IMAGE":}"
  wd="$(docker inspect --format '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$CUR_ID" 2>/dev/null)"
  CUR_TREE="${wd%/deploy/production}"
  [ -n "$CUR_TAG" ] && [ -d "$CUR_TREE" ] || { FIND_ERR="cannot read the running tag and its tree"; return 1; }
}
current() { find_instance || stop_run "$FIND_ERR"; }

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

# $1 a tree, $2 an instance container, $3 set on the way back. The container is
# stopped with `docker compose stop`: core takes SIGTERM into the same shutdown() as
# its `stop` command, so the game saves, exits 0 and logs its closing line, and
# Docker records a manual stop, which the instance's restart policy honours over a
# reboot. A game that has not stopped after 300 seconds is killed by Docker and
# reads as a failed stop. A server that never reached Done holds no world, and one
# on the way back may have crashed or been parked, so those get a shorter wait and
# no closing line is demanded. Logs are captured before grep: a match that ends the
# pipe early fails docker under pipefail.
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
  dcl "$1" stop -t 300 instance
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
  lock_put set "$SET_NAME"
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
# $1 a tree. The command that starts the whole stack of that tree as it is.
start_line() { echo "cd $1 && docker compose ${PROJECT_ARGS[*]} --env-file $SECRETS -f deploy/production/compose.yaml -f deploy/production/feedback.compose.yaml up -d mysql backup instance feedback"; }
# $1 the set, $2 the tag that was stopped, $3 the start line.
migrate_advice() {
  echo "the set is $1. $2 can be started again, unless a migration itself failed (ROLLOUT.md, \"A migration that fails partway\"), with this command:"$'\n'"    $3"$'\n'"  Do not use back, its previous tag is an older release."
}
# No restore follows a failure here: ROLLOUT.md, "A migration that fails partway".
step_migrate() {
  local log="$STATE_DIR/migrate.log" mysql rc end start
  start="$(start_line "$CUR_TREE")"
  end="$(migrate_advice "$SET_NAME" "$CUR_TAG" "$start")"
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
  [ ! -d "$STATE_DIR/lock" ] || stop_run "another run holds the lock; nothing pulled; $(lock_hint)"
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
  lock_take go
  current
  lock_put from "$CUR_TAG" "$CUR_TREE"
  resolve_new "$NEW_TAG"
  lock_put to "$NEW_TAG" "$NEW_TREE"
  classify
  print_class
  [ "$CLASS" = green ] || stop_run "$CLASS release, nothing changed"
  for step in wait custody stop set grants migrate start worker watch; do
    lock_put step "$step"
    "step_$step"
  done
  say "DONE $NEW_TAG, previous $CUR_TAG, set $SET_NAME"
}

cmd_back() {
  local tree
  lock_take back
  current
  lock_put from "$CUR_TAG" "$CUR_TREE"
  read -r NEW_TAG tree <"$STATE_DIR/previous" 2>/dev/null || stop_run "no previous tag is recorded"
  NEW_TREE="$tree"
  [ -d "$NEW_TREE" ] || stop_run "the previous tree is gone"
  lock_put to "$NEW_TAG" "$NEW_TREE"
  classify
  print_class
  [ "$CLASS" = green ] || stop_run "back is a tag swap and this is not a green release"
  say "players on $(players_on "$CUR_ID")"
  lock_put step swap
  swap_back "$CUR_TREE" "$NEW_TREE" || stop_run "the way back did not finish; read the instance log"
  printf '%s %s\n' "$CUR_TAG" "$CUR_TREE" >"$STATE_DIR/previous"
  say "back on $NEW_TAG, healthy"
}

# Sets HOLDER_NOTE. Succeeds when the process that took the lock may still run. A
# lock with no pid file is one a run is taking this minute or one cut off between
# its mkdir and its pid, so only its age tells them apart. A lock that records a
# start time and a boot is held only by that very process in that very boot; one
# that records a pid alone cannot tell a reused pid, so a live pid holds it.
holder_alive() {
  local lock="$STATE_DIR/lock" pid start boot
  pid="$(cat "$lock/pid" 2>/dev/null)"
  if ! [[ "$pid" =~ ^[0-9]+$ ]]; then
    if [ -z "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then
      HOLDER_NOTE="the lock holds no pid and is under a minute old, so a run may be taking it now"
      return 0
    fi
    return 1
  fi
  [ -d "/proc/$pid" ] || return 1
  start="$(cat "$lock/start" 2>/dev/null)"
  boot="$(cat "$lock/boot" 2>/dev/null)"
  if [ -z "$start" ] || [ -z "$boot" ]; then
    HOLDER_NOTE="process $pid is alive and this lock records no start time to tell it from a reused pid ($(ps -o pid=,lstart=,args= -p "$pid" 2>/dev/null | cut -c1-120)); if it is not a riftal-deploy.sh run, remove $lock by hand"
    return 0
  fi
  [ "$boot" = "$(boot_id)" ] || return 1
  [ "$start" = "$(proc_start "$pid")" ] || return 1
  HOLDER_NOTE="process $pid, the run that took the lock, is still running"
}

# $1 the lock directory. Says what the cut-off run left and the one command that
# follows. The instance container is read as it is now.
unlock_report() {
  local lock="$1" cmd step line from_tag="" from_tree="" to_tag="" to_tree="" set_name run h
  cmd="$(cat "$lock/cmd" 2>/dev/null || echo unknown)"
  step="$(cat "$lock/step" 2>/dev/null || echo unknown)"
  read -r from_tag from_tree <"$lock/from" 2>/dev/null || true
  read -r to_tag to_tree <"$lock/to" 2>/dev/null || true
  set_name="$(cat "$lock/set" 2>/dev/null || echo unknown)"
  say "the run was $cmd and was cut off in its step $step"
  if ! find_instance; then
    say "the instance cannot be read ($FIND_ERR); no command is named, read the containers by hand"
    return 0
  fi
  run="$(docker inspect --format '{{.State.Running}}' "$CUR_ID" 2>/dev/null)"
  h="$(health "$CUR_ID")"
  say "the instance container holds $CUR_TAG, running ${run:-unknown}, health ${h:-none}"
  case "$cmd/$step" in
    go/begin | go/wait | go/custody)
      if [ "$run" = true ]; then
        say "next: nothing. The game was never stopped."
      else
        say "next: the game is down; this starts $CUR_TAG as it was:"
        say "    $(start_line "$CUR_TREE")"
      fi ;;
    go/stop | go/set | go/grants)
      say "next: nothing of the new tag started; this starts $CUR_TAG as it was:"
      say "    $(start_line "$CUR_TREE")" ;;
    go/migrate)
      while IFS= read -r line; do say "$line"; done < <(migrate_advice "$set_name" "$CUR_TAG" "$(start_line "$CUR_TREE")") ;;
    go/start | go/worker | go/watch)
      if [ -n "$from_tag" ] && [ "$CUR_TAG" = "$from_tag" ]; then
        say "next: the new tag ${to_tag:-unknown} never replaced $CUR_TAG; this starts $CUR_TAG as it was:"
        say "    $(start_line "$CUR_TREE")"
      elif [ "$h" = healthy ] && [ "$step" = watch ]; then
        say "next: nothing. The new tag runs healthy; its watch did not end, so read status again later."
      elif [ "$h" = healthy ]; then
        say "next: this starts the worker and leaves the healthy game as it is:"
        say "    $(start_line "$CUR_TREE")"
      else
        say "next: back. The new tag is not healthy and the previous tag was recorded before it started."
      fi ;;
    back/swap)
      if [ -n "$to_tag" ] && [ "$CUR_TAG" = "$to_tag" ]; then
        if [ "$run" = true ] && [ "$h" = healthy ]; then
          say "next: nothing. $to_tag, the tag back returns to, runs healthy."
          if [ "$(awk 'NR == 1 { print $1 }' "$STATE_DIR/previous" 2>/dev/null)" = "$CUR_TAG" ] && [ -n "$from_tree" ]; then
            say "the previous-tag record still names $CUR_TAG, which now runs; this sets it back to $from_tag before back runs again:"
            say "    printf '%s %s\\n' $from_tag $from_tree >$STATE_DIR/previous"
          fi
        elif [ "$run" = true ]; then
          say "next: nothing yet. $to_tag was started and is not healthy; read status again in a minute, then its log."
        elif [ -n "$to_tree" ]; then
          say "next: $to_tag was created and is not running; this starts it:"
          say "    $(start_line "$to_tree")"
        else
          say "no command is named: the lock records no target tree"
        fi
      elif [ "$run" = true ] && [ "$h" = healthy ]; then
        say "next: nothing. The game was not swapped: $CUR_TAG, the tag back was leaving, runs healthy. back can be run again if it is still wanted."
        say "back stops the feedback worker first; if it is down, this starts it and leaves the healthy game as it is:"
        say "    $(start_line "$CUR_TREE")"
      elif [ "$run" = true ]; then
        say "next: nothing yet. The game was not swapped and is not healthy: it may be in its own shutdown. Read its log for 'Stopping other threads' and status again in a minute, then decide on back."
      else
        say "the run stopped the game and $to_tag never started; read the instance log for 'Stopping other threads'."
        say "next: back, which finishes the way back with its backup wait and its backup stop. To start $CUR_TAG as it was instead:"
        say "    $(start_line "$CUR_TREE")"
      fi ;;
    back/*)
      if [ "$run" = true ]; then
        say "next: nothing. back had stopped nothing and swapped nothing. back can be run again if it is still wanted."
      else
        say "next: the game is down and back had stopped nothing, so read the instance log; this starts $CUR_TAG as it was:"
        say "    $(start_line "$CUR_TREE")"
      fi ;;
    *)
      say "no command is named: the lock records no step. Read status and the instance log." ;;
  esac
}

cmd_unlock() {
  local lock="$STATE_DIR/lock" project="$PROJECT" one filters=(--filter label=com.docker.compose.oneoff=True)
  [ -d "$lock" ] || { say "no run holds the lock; nothing to unlock"; return 0; }
  if holder_alive; then stop_run "$HOLDER_NOTE; the lock stays"; fi
  if [ -z "$project" ] && find_instance; then
    project="$(docker inspect --format '{{index .Config.Labels "com.docker.compose.project"}}' "$CUR_ID" 2>/dev/null)"
  fi
  [ -z "$project" ] || filters+=(--filter "label=com.docker.compose.project=$project")
  one="$(docker ps "${filters[@]}" --format '{{.Names}} ({{.Image}})' 2>/dev/null)" || stop_run "cannot list the one-off containers; the lock stays"
  [ -z "$one" ] || stop_run "a one-off container left by the run that was cut off still runs: ${one//$'\n'/; }. Let it finish or stop it as a container, then run unlock again; the lock stays"
  unlock_report "$lock"
  rm -rf "$lock"
  say "the lock is removed"
}

case "${1:-}" in
  status) cmd_status ;;
  fetch) shift; cmd_fetch "$@" ;;
  plan) shift; cmd_plan "$@" ;;
  go) shift; cmd_go "$@" ;;
  back) cmd_back ;;
  unlock) cmd_unlock ;;
  *) usage ;;
esac

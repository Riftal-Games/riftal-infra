#!/usr/bin/env bash
# One check of the production stack, run every minute by a systemd user timer as
# the service user of rootless Docker that runs riftal-deploy.sh (riftal-infra#1885).
# It lives on the host, outside every container, because no container is given the
# Docker socket. Three conditions, each with a state file in $STATE_DIR:
#   game    the instance is not healthy for RIFTAL_WATCH_GAME_MINUTES
#   backup  the newest complete set is older than two backup intervals
#   disk    free space where Docker keeps its data is under a limit
# Each posts one message to the alert webhook when it starts and one when it ends.
# A message counts as sent only after the webhook accepted it, so a failed post is
# tried again on the next run. The address is read into a variable and handed to
# curl on its stdin, so it is on no command line and in no output. While
# riftal-deploy.sh holds its lock the game condition waits, for at most
# RIFTAL_WATCH_LOCK_MINUTES. Runbook: deploy/ROLLOUT.md, "Watching the host".
set -uo pipefail

STATE_DIR="${RIFTAL_WATCH_STATE:-$HOME/.riftal-watch}"
DEPLOY_STATE="${RIFTAL_DEPLOY_STATE:-$HOME/.riftal-deploy}"
# A copy of the webhook the owner places for this user, tried first: it is the
# only source that still reads while Docker is down.
WEBHOOK_FILE="${RIFTAL_WATCH_WEBHOOK_FILE:-$STATE_DIR/alert_webhook}"
SECRETS_DIR="${RIFTAL_WATCH_SECRETS_DIR:-/etc/riftal/production/feedback}"
PROJECT="${RIFTAL_DEPLOY_PROJECT:-}"
SETS_VOLUME="${PRODUCTION_SETS_VOLUME:-riftal-sets}"
GAME_MINUTES="${RIFTAL_WATCH_GAME_MINUTES:-5}"
LOCK_MINUTES="${RIFTAL_WATCH_LOCK_MINUTES:-45}"
DEFAULT_INTERVAL=21600
# Under 10 GiB free is the start and 12 GiB the end. A release fetch lands two
# images, a set needs room for its dump and its world copies and the binary log
# keeps growing, so 10 GiB is a few days of headroom to act in, and the 2 GiB
# between the two keeps a value that hovers at the limit from alternating.
DISK_MIN_MB="${RIFTAL_WATCH_DISK_MIN_MB:-10240}"
DISK_MARGIN_MB="${RIFTAL_WATCH_DISK_MARGIN_MB:-2048}"
DOCKER_SECONDS="${RIFTAL_WATCH_DOCKER_SECONDS:-20}"
RUN_SECONDS="${RIFTAL_WATCH_RUN_SECONDS:-60}"
CURL_SECONDS="${RIFTAL_WATCH_CURL_SECONDS:-20}"

say() { printf '%s %s\n' "$(date -u +%H:%M:%SZ)" "$*"; }
dk() { timeout -k 5 "$DOCKER_SECONDS" docker "$@"; }
sget() { cat "$STATE_DIR/$1" 2>/dev/null; }
sput() { printf '%s\n' "$2" >"$STATE_DIR/$1"; }
sdel() { rm -f "$STATE_DIR/$1"; }
now() { date +%s; }

# The address check of images/feedback-worker/src/Webhook.php.
ADDRESS_RE='^https://((canary|ptb)\.)?discord(app)?\.com/api(/v[0-9]+)?/webhooks/[0-9]+/[A-Za-z0-9_-]+$'
WEBHOOK="" WEBHOOK_STATE=unreadable READER="" DOCKER_UP=0

take_run_lock() {
  local lock="$STATE_DIR/run.lock" pid
  mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR" || { say "cannot create the state directory"; exit 1; }
  if ! mkdir "$lock" 2>/dev/null; then
    pid="$(cat "$lock/pid" 2>/dev/null)"
    # A run ends within a few minutes whatever it waits on, so an older lock, or
    # one whose process is gone, was left by a run that was killed.
    if [[ "$pid" =~ ^[0-9]+$ ]] && [ -d "/proc/$pid" ] && [ -z "$(find "$lock" -maxdepth 0 -mmin +10 2>/dev/null)" ]; then
      exit 0
    fi
    rm -rf "$lock"
    mkdir "$lock" 2>/dev/null || exit 0
  fi
  echo $$ >"$lock/pid"
  trap 'rm -rf "$STATE_DIR/run.lock"' EXIT
}

# Sets WEBHOOK and WEBHOOK_STATE: set, unset, or unreadable.
load_webhook() {
  local v="" rc image
  WEBHOOK="" WEBHOOK_STATE=unreadable
  if [ -e "$WEBHOOK_FILE" ]; then
    [ -r "$WEBHOOK_FILE" ] || return 0
    v="$(head -c 512 "$WEBHOOK_FILE" 2>/dev/null)"
  elif [ "$DOCKER_UP" = 1 ]; then
    image="${READER:-$(sget reader-image)}"
    [ -n "$image" ] || return 0
    v="$(timeout -k 5 "$RUN_SECONDS" docker run --pull never --rm --network none -m 64m --cpus 1 --user 1000:1000 \
      -v "$SECRETS_DIR":/f:ro --entrypoint sh "$image" \
      -c 'if [ -e /f/alert_webhook ]; then head -c 512 /f/alert_webhook; else exit 3; fi' 2>/dev/null)"
    rc=$?
    if [ "$rc" = 3 ]; then v=""; elif [ "$rc" != 0 ]; then v=""; return 0; fi
  else
    return 0
  fi
  v="${v#"${v%%[![:space:]]*}"}"
  v="${v%"${v##*[![:space:]]}"}"
  if [[ "$v" =~ $ADDRESS_RE ]]; then
    WEBHOOK="$v" WEBHOOK_STATE=set
  else
    WEBHOOK_STATE=unset
  fi
}

# One line when the webhook stops being usable, never while it stays so.
log_webhook() {
  local last
  last="$(sget webhook)"
  [ "$last" = "$WEBHOOK_STATE" ] && return 0
  sput webhook "$WEBHOOK_STATE"
  case "$WEBHOOK_STATE" in
    unset) say "no alert webhook is set, so no alert can be posted" ;;
    unreadable) say "the alert webhook cannot be read now, so no alert can be posted" ;;
    set) [ -z "$last" ] || say "the alert webhook is readable again" ;;
  esac
}

# $1 the text. Succeeds only when the webhook answered 2xx. The address goes to
# curl on its stdin, in a config line, and nowhere else.
post() {
  local body="$STATE_DIR/body.json" code
  [ "$WEBHOOK_STATE" = set ] || return 1
  printf '{"content":"%s","allowed_mentions":{"parse":[]}}\n' "$1" >"$body"
  code="$(printf 'url = "%s"\n' "$WEBHOOK" | timeout -k 5 "$((CURL_SECONDS + 10))" curl --config - -sS -o /dev/null \
    -w '%{http_code}' --max-time "$CURL_SECONDS" -H 'Content-Type: application/json' \
    --data-binary "@$body" 2>/dev/null)" || return 1
  [[ "$code" =~ ^2[0-9][0-9]$ ]]
}

# $1 the condition, $2 1 when it holds now or 0 when it does not, anything else
# changes nothing, $3 the start text, $4 the end text. A start is recorded as sent
# only once the webhook took it, and so is an end, so an alert is not lost. An end
# with no recorded start sends nothing.
step() {
  local name="$1"
  case "$2" in
    1)
      [ ! -e "$STATE_DIR/$name.sent" ] || return 0
      if post "$3"; then sput "$name.sent" "$(now)"; say "$name: start posted"; else say "$name: start not posted yet"; fi ;;
    0)
      [ -e "$STATE_DIR/$name.sent" ] || return 0
      if post "$4"; then sdel "$name.sent"; say "$name: end posted"; else say "$name: end not posted yet"; fi ;;
  esac
}

# Succeeds while riftal-deploy.sh's lock is held by a process that may still run.
# A lock that records a start time and a boot is held only by that very process in
# that very boot; one that holds a pid alone is held by any live process of that pid.
deploy_running() {
  local lock="$DEPLOY_STATE/lock" pid start boot
  [ -d "$lock" ] || return 1
  pid="$(cat "$lock/pid" 2>/dev/null)"
  if ! [[ "$pid" =~ ^[0-9]+$ ]]; then
    [ -z "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]
    return
  fi
  [ -d "/proc/$pid" ] || return 1
  start="$(cat "$lock/start" 2>/dev/null)"
  boot="$(cat "$lock/boot" 2>/dev/null)"
  if [ -n "$start" ] && [ -n "$boot" ]; then
    [ "$boot" = "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown)" ] || return 1
    [ "$start" = "$(sed -e 's/^.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $20}')" ] || return 1
  fi
  return 0
}

# $1 a compose service. Prints its container ids, one a line. Fails when Docker
# does not answer.
containers() {
  local filters=(--filter "label=com.docker.compose.service=$1")
  [ -z "$PROJECT" ] || filters+=(--filter "label=com.docker.compose.project=$PROJECT")
  dk ps -aq "${filters[@]}" 2>/dev/null
}

# Sets GAME_ACTIVE to 1, 0 or hold, 0 only for a healthy instance, and GAME_REASON.
check_game() {
  local ids n state since age limit
  GAME_ACTIVE=0 GAME_REASON="" DOCKER_UP=0
  if ids="$(containers instance)"; then
    DOCKER_UP=1
    n="$(grep -c . <<<"$ids")"
    if [ "$n" = 0 ]; then
      GAME_REASON="the container is missing"
    elif [ "$n" != 1 ]; then
      GAME_REASON="there is not exactly one instance container"
    elif state="$(dk inspect --format '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$ids" 2>/dev/null)"; then
      case "$state" in
        "running healthy") ;;
        "running starting") GAME_REASON="it is still starting" ;;
        running*) GAME_REASON="its health check fails" ;;
        *) GAME_REASON="the container is stopped" ;;
      esac
    else
      DOCKER_UP=0
      GAME_REASON="Docker does not answer"
    fi
  else
    GAME_REASON="Docker does not answer"
  fi
  if [ -z "$GAME_REASON" ]; then
    sdel game.bad
    return 0
  fi
  GAME_ACTIVE=hold
  since="$(sget game.bad)"
  if ! [[ "$since" =~ ^[0-9]+$ ]]; then since="$(now)"; sput game.bad "$since"; fi
  age=$(($(now) - since))
  [ "$age" -ge $((GAME_MINUTES * 60)) ] || return 0
  limit=$((LOCK_MINUTES * 60))
  if deploy_running && [ "$age" -lt "$limit" ]; then return 0; fi
  GAME_ACTIVE=1
}

# Sets BACKUP_ACTIVE to 1, 0 or unknown, and BACKUP_HOURS.
check_backup() {
  local interval env newest epoch image limit
  BACKUP_ACTIVE=unknown
  [ "$DOCKER_UP" = 1 ] || return 0
  interval="$DEFAULT_INTERVAL"
  if env="$(dk inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$(containers backup | head -n 1)" 2>/dev/null)"; then
    env="$(sed -n 's/^BACKUP_INTERVAL_SECONDS=//p' <<<"$env" | tail -n 1)"
    if [[ "$env" =~ ^[0-9]+$ ]] && [ "$env" -gt 0 ]; then interval="$env"; fi
  fi
  image="${READER:-$(sget reader-image)}"
  [ -n "$image" ] || return 0
  newest="$(timeout -k 5 "$RUN_SECONDS" docker run --pull never --rm --network none -m 64m --cpus 1 -v "$SETS_VOLUME":/backups:ro \
    --entrypoint ls "$image" -1 /backups 2>/dev/null)" || return 0
  newest="$(grep -E '^[0-9]{8}T[0-9]{6}[0-9]*Z$' <<<"$newest" | LC_ALL=C sort | tail -n 1)"
  limit=$((interval * 2))
  BACKUP_HOURS=$(((limit + 3599) / 3600))
  BACKUP_NONE=0
  if [ -z "$newest" ]; then
    BACKUP_NONE=1 BACKUP_ACTIVE=1
    return 0
  fi
  epoch="$(date -u -d "${newest:0:4}-${newest:4:2}-${newest:6:2} ${newest:9:2}:${newest:11:2}:${newest:13:2}" +%s 2>/dev/null)" || return 0
  if [ $(($(now) - epoch)) -gt "$limit" ]; then BACKUP_ACTIVE=1; else BACKUP_ACTIVE=0; fi
}

# Sets DISK_ACTIVE to 1, 0, hold or unknown.
check_disk() {
  local root kb mb
  DISK_ACTIVE=unknown
  root="$(dk info --format '{{.DockerRootDir}}' 2>/dev/null)" || root=""
  if [ -n "$root" ]; then sput docker-root "$root"; else root="$(sget docker-root)"; fi
  [ -n "$root" ] || root="$HOME"
  kb="$(df -Pk "$root" 2>/dev/null | awk 'NR == 2 { print $4 }')"
  [[ "$kb" =~ ^[0-9]+$ ]] || return 0
  mb=$((kb / 1024))
  if [ "$mb" -lt "$DISK_MIN_MB" ]; then
    DISK_ACTIVE=1
  elif [ "$mb" -ge $((DISK_MIN_MB + DISK_MARGIN_MB)) ]; then
    DISK_ACTIVE=0
  else
    DISK_ACTIVE=hold
  fi
}

# The ops image the instance's backup service runs reads the sets and the webhook
# folder, and is kept for the runs where no container names it.
find_reader() {
  local id
  READER=""
  [ "$DOCKER_UP" = 1 ] || return 0
  id="$(containers backup | head -n 1)"
  [ -z "$id" ] || READER="$(dk inspect --format '{{.Config.Image}}' "$id" 2>/dev/null)"
  [ -z "$READER" ] || sput reader-image "$READER"
}

take_run_lock
check_game
find_reader
load_webhook
log_webhook
check_backup
check_disk

step game "$GAME_ACTIVE" \
  "Riftal alert: the game server has not been healthy for $GAME_MINUTES minutes ($GAME_REASON)." \
  "Riftal alert over: the game server is healthy again."
if [ "${BACKUP_NONE:-0}" = 1 ]; then
  backup_text="Riftal alert: there is no complete backup set."
else
  backup_text="Riftal alert: the newest complete backup set is more than ${BACKUP_HOURS:-12} hours old."
fi
step backup "$BACKUP_ACTIVE" "$backup_text" "Riftal alert over: a new complete backup set exists."
step disk "$DISK_ACTIVE" \
  "Riftal alert: free disk space for the containers is under $((DISK_MIN_MB / 1024)) GB." \
  "Riftal alert over: free disk space is back above $(((DISK_MIN_MB + DISK_MARGIN_MB) / 1024)) GB."
exit 0

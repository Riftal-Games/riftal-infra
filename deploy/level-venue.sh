#!/usr/bin/env bash
# The body of .github/workflows/level-venue.yml: rebuilds the level of every
# zone that has a lock on a core image the runner's daemon already holds, and
# either prints the new locks (relock) or builds the release image from them
# (release). Nothing is pushed, uploaded or pulled.
#
#   level-venue.sh relock|release <core pin sha> <expected core image id>
#
#   GAME_COMMIT   required, the full riftal-game sha GAME_DIR holds, recorded in
#                 each lock as its designbridge_commit and in the release image
#   GAME_DIR      required, the riftal-game tree
#   PLUGINS_DIR   required, the folder DevTools.phar is built into
#   DEVTOOLS_SRC  the DevTools plugin source, required unless PLUGINS_DIR
#                 already holds DevTools.phar
#   GAME_MAIN_COMMIT  release only, required, riftal-game main's head as the
#                 dispatcher read it; a release is refused unless it equals
#                 GAME_COMMIT
#   PHARS_DIR     release only, the folder pharynx built every plugin into, one
#                 <folder>.phar per riftal-game package
#   LEVELS_DIR    where the locks are, default designer/levels of the checkout
#   DESIGNER_CMD  the toolkit's command, default uv run on designer/
#   RELEASE_SCRIPT  default deploy/release-image.sh
#   PREV_GAME_COMMIT, PREV_GAME_DIR, PREV_PHARS_DIR and REFS_FILE, release only
#                 and all four together: also build the rollback tag N-1 from
#                 that other riftal-game commit, on the same levels, under
#                 riftal_smoke_prev/, and write N_R, N_B, P_R and P_B to
#                 REFS_FILE for release-rehearsal.sh
#
# A release is built from the riftal-game commit the workflow pins, or from the
# one named by its game_commit input. The workflow's own steps call these:
#
#   level-venue.sh game-commit <workflow>
#       the riftal-game commit the workflow's pinned checkout names
#   level-venue.sh resolve-commit <workflow> <mode> <game_commit input>
#       the commit to build: the input when it is set, otherwise the pin
#   level-venue.sh check-snapshot <riftal-game tree> [<snapshot>]
#       refuses a tree whose eight shipped configs differ from
#       images/riftal-game-snapshot
#   level-venue.sh check-head <commit> <riftal-game main's head, or empty>
#       refuses a commit that is not main's head, as far as it was read
#   level-venue.sh check-label <runner label>
#
# The pin is the tag local-pocketmine-mp:<sha>. It must resolve to the given
# image id on this daemon, or nothing is built. A release is built only on the
# pin images/core-image.sha names, since release-image.sh reads that file.
# In release mode a zone whose rebuilt content_sha256 differs from its
# committed lock refuses the run, naming it, before any image is built.
#
# Every container started here, and the volumes riftal_smoke_level_<zone> and
# riftal_smoke_levelbuild_<zone> of every zone, are removed on every exit, and
# the committed locks are put back.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
LEVELS_DIR="${LEVELS_DIR:-$ROOT/designer/levels}"
RELEASE_SCRIPT="${RELEASE_SCRIPT:-$SCRIPT_DIR/release-image.sh}"
SCRATCH=""
ZONES=()

# $1 a lock. Prints its content_sha256, nothing unless it holds exactly one.
lock_digest() {
  local found
  found="$(sed -n 's/^ *"content_sha256": *"\([0-9a-f]\{64\}\)",\{0,1\} *$/\1/p' "$1")"
  if [ "$(printf '%s' "$found" | grep -c .)" -eq 1 ]; then
    printf '%s' "$found"
  fi
}

# $1 the pin sha, $2 the expected image id. Succeeds only when the tag is on
# this daemon and its id is the expected one.
confirm_core() {
  local tag="local-pocketmine-mp:$1" id
  if ! id="$(docker image inspect --format '{{.Id}}' "$tag" 2>/dev/null)"; then
    printf '::error::%s is not on this daemon; nothing pulls it\n' "$tag"
    return 1
  fi
  if [ "$id" != "$2" ]; then
    printf '::error::%s is %s on this daemon, not the expected %s\n' "$tag" "$id" "$2"
    return 1
  fi
  printf 'core image %s is %s\n' "$tag" "$id"
}

# Fills ZONES with every zone that has a lock, in name order.
find_zones() {
  local file name
  ZONES=()
  for file in "$LEVELS_DIR"/*.lock.json; do
    [ -f "$file" ] || continue
    name="${file##*/}"
    ZONES+=("${name%.lock.json}")
  done
  if [ "${#ZONES[@]}" -eq 0 ]; then
    printf '::error::%s holds no lock\n' "$LEVELS_DIR"
    return 1
  fi
}

# $1 the pin sha. Builds DevTools.phar, which loads DesignBridge from source,
# with the PHP of the pinned image.
build_devtools() {
  [ -s "$PLUGINS_DIR/DevTools.phar" ] && return 0
  if [ ! -f "${DEVTOOLS_SRC:-}/src/ConsoleScript.php" ]; then
    printf '::error::DEVTOOLS_SRC "%s" holds no src/ConsoleScript.php\n' "${DEVTOOLS_SRC:-}"
    return 1
  fi
  chmod 0777 "$PLUGINS_DIR"
  docker run --rm -m 1g --cpus 1 \
    -v "$DEVTOOLS_SRC:/src:ro" -v "$PLUGINS_DIR:/out" "local-pocketmine-mp:$1" \
    php -dphar.readonly=0 /src/src/ConsoleScript.php \
    --make src,plugin.yml,resources,stub.php --relative /src \
    --stub stub.php --out /out/DevTools.phar
}

# $1 the pin sha, $2 a zone.
build_zone() {
  local -a designer
  read -ra designer <<<"${DESIGNER_CMD:-uv run --frozen --project $ROOT/designer designer}"
  printf '::group::level build %s\n' "$2"
  DESIGNER_RUNTIME=docker DESIGNER_CORE_IMAGE="local-pocketmine-mp:$1" \
    DESIGNER_DESIGNBRIDGE_COMMIT="$GAME_COMMIT" RIFTAL_GAME_DIR="$GAME_DIR" \
    "${designer[@]}" level build "$2" \
    --designbridge "$GAME_DIR/designbridge" --plugins "$PLUGINS_DIR" \
    --memory 2G --cpus 2 --tool-memory 1G --tool-cpus 1
  printf '::endgroup::\n'
}

# Prints each zone's lock, which a pull request commits.
print_locks() {
  local zone
  for zone in "${ZONES[@]}"; do
    printf '::group::designer/levels/%s.lock.json\n' "$zone"
    cat "$LEVELS_DIR/$zone.lock.json"
    printf '::endgroup::\n'
  done
}

# Fails, naming every zone whose rebuilt content_sha256 is not its committed one.
compare_locks() {
  local zone built committed bad=0
  for zone in "${ZONES[@]}"; do
    built="$(lock_digest "$LEVELS_DIR/$zone.lock.json")"
    committed="$(lock_digest "$SCRATCH/committed/$zone.lock.json")"
    if [ -z "$built" ] || [ "$built" != "$committed" ]; then
      printf '::error::zone %s rebuilt to content_sha256 "%s", its committed lock has "%s"\n' "$zone" "$built" "$committed"
      bad=1
    fi
  done
  return "$bad"
}

restore_locks() {
  [ -d "$SCRATCH/committed" ] && cp "$SCRATCH"/committed/*.lock.json "$LEVELS_DIR/"
  return 0
}

cleanup() {
  local zone
  for zone in "${ZONES[@]}"; do
    docker rm -f -v "riftal_smoke_levelbuild_$zone" >/dev/null 2>&1 || true
    docker volume rm -f "riftal_smoke_level_$zone" "riftal_smoke_levelbuild_$zone" >/dev/null 2>&1 || true
  done
  restore_locks
  [ -n "$SCRATCH" ] && rm -rf "$SCRATCH"
  return 0
}

# $1 the pin sha. Names each built phar after its plugin, as release-image.sh
# expects, into PHARS_DIR/named.
name_phars() {
  local phar folder name
  mkdir -p "$PHARS_DIR/named"
  for phar in "$PHARS_DIR"/*.phar; do
    [ -f "$phar" ] || continue
    folder="$(basename "$phar" .phar)"
    [ -f "$GAME_DIR/$folder/plugin.yml" ] || continue
    name="$(sed -n 's/^name: *["'\'']\{0,1\}\([A-Za-z0-9_]*\).*$/\1/p' "$GAME_DIR/$folder/plugin.yml" | head -1)"
    [ -n "$name" ] || { printf '::error::%s/plugin.yml names no plugin\n' "$folder"; return 1; }
    # contracts.phar is the one name release-image.sh takes from the folder.
    [ "$folder" = contracts ] && name=contracts
    cp "$phar" "$PHARS_DIR/named/$name.phar"
  done
}

# Builds the release image from GAME_DIR, PHARS_DIR and GAME_COMMIT and prints
# what the daemon holds for it. Sets BUILT_R and BUILT_B to the two references.
build_release() {
  local out="$SCRATCH/release.out" tag id bid
  name_phars
  GAME_COMMIT="$GAME_COMMIT" GRANTS_SQL="$GAME_DIR/lib/resources/sql/grants.sql" \
    MIGRATIONS_DIR="$GAME_DIR/lib/resources/sql/migrations" \
    bash "$RELEASE_SCRIPT" "$PHARS_DIR/named" | tee "$out"
  tag="$(sed -n 's/^release image \([^ ]*\) (\(sha256:[0-9a-f]*\)) built from .*$/\1/p' "$out")"
  id="$(sed -n 's/^release image \([^ ]*\) (\(sha256:[0-9a-f]*\)) built from .*$/\2/p' "$out")"
  bid="$(sed -n 's/^ops image \([^ ]*\) (\(sha256:[0-9a-f]*\))$/\2/p' "$out")"
  if [ -z "$tag" ] || [ -z "$id" ] || [ -z "$bid" ]; then
    printf '::error::release-image.sh printed no release and ops image lines\n'
    return 1
  fi
  BUILT_R="$tag"
  BUILT_B="$(sed -n 's/^ops image \([^ ]*\) (\(sha256:[0-9a-f]*\))$/\1/p' "$out")"
  printf 'tag %s\nR %s\nB %s\nrunner %s\n' "$tag" "$id" "$bid" "${RUNNER_NAME:-unknown}"
  docker image inspect --format '{{range $k, $v := .Config.Labels}}{{$k}}={{$v}}{{"\n"}}{{end}}' "$tag" | grep '^org\.riftal\.' | sort
}

# Builds N and, when the PREV_ variables are set, N-1 under riftal_smoke_prev/
# on the same date, since rollback-check.sh refuses an N-1 dated after N.
release() {
  local n_r n_b
  export RELEASE_DATE="${RELEASE_DATE:-$(date -u +%F)}"
  build_release
  [ -n "${PREV_GAME_COMMIT:-}" ] || return 0
  n_r="$BUILT_R" n_b="$BUILT_B"
  printf 'the rollback tag N-1, from riftal-game %s\n' "$PREV_GAME_COMMIT"
  GAME_COMMIT="$PREV_GAME_COMMIT" GAME_DIR="$PREV_GAME_DIR" PHARS_DIR="$PREV_PHARS_DIR" \
    RELEASE_IMAGE=riftal_smoke_prev/pocketmine-mp BACKUP_IMAGE=riftal_smoke_prev/backup \
    build_release
  printf 'N_R=%s\nN_B=%s\nP_R=%s\nP_B=%s\n' "$n_r" "$n_b" "$BUILT_R" "$BUILT_B" >"$REFS_FILE"
}

# Succeeds when none of the PREV_ variables and REFS_FILE are set, or all four
# are and name a riftal-game commit other than GAME_COMMIT. Checked before any
# level is built.
check_prev() {
  [ -n "${PREV_GAME_COMMIT:-}${PREV_GAME_DIR:-}${PREV_PHARS_DIR:-}${REFS_FILE:-}" ] || return 0
  if ! [[ "${PREV_GAME_COMMIT:-}" =~ ^[0-9a-f]{40}$ ]] || [ "$PREV_GAME_COMMIT" = "$GAME_COMMIT" ]; then
    printf '::error::PREV_GAME_COMMIT "%s" is not a full 40-character sha other than GAME_COMMIT\n' "${PREV_GAME_COMMIT:-}"
    return 1
  fi
  if [ ! -d "${PREV_GAME_DIR:-}" ] || [ ! -d "${PREV_PHARS_DIR:-}" ] || [ -z "${REFS_FILE:-}" ]; then
    printf '::error::N-1 needs the directories PREV_GAME_DIR and PREV_PHARS_DIR and a REFS_FILE\n'
    return 1
  fi
}

# Succeeds when GAME_MAIN_COMMIT, riftal-game main's head as the dispatcher
# read it, is a full sha equal to GAME_COMMIT. The job cannot read riftal-game's
# branches, so a release built from a commit behind main is only caught here.
check_main() {
  if ! [[ "${GAME_MAIN_COMMIT:-}" =~ ^[0-9a-f]{40}$ ]]; then
    printf '::error::GAME_MAIN_COMMIT "%s" is not a full 40-character riftal-game sha\n' "${GAME_MAIN_COMMIT:-}"
    return 1
  fi
  if [ "$GAME_MAIN_COMMIT" != "$GAME_COMMIT" ]; then
    printf '::error::GAME_MAIN_COMMIT %s is not GAME_COMMIT %s; pin riftal-game main'"'"'s head first\n' "$GAME_MAIN_COMMIT" "$GAME_COMMIT"
    return 1
  fi
}

# The plugins whose shipped config images/riftal-game-snapshot copies, the list
# images/refresh-riftal-game-snapshot.sh takes.
SNAPSHOT_PLUGINS=(mines ranks accounts economy plots gangs cells custody)

# $1 a workflow, $2 the mode, $3 the game_commit input. Prints the riftal-game
# commit to build: the input when it is set, otherwise the workflow's pin. A
# named commit is for a release alone, since a relock stamps it into the locks.
resolve_commit() {
  local pinned input="${3:-}"
  if [ -z "$input" ]; then
    pinned="$(workflow_game_commit "$1" | head -1)"
    if ! [[ "$pinned" =~ ^[0-9a-f]{40}$ ]]; then
      printf '::error::no riftal-game commit is pinned in this workflow\n'
      return 1
    fi
    printf '%s\n' "$pinned"
    return 0
  fi
  if ! [[ "$input" =~ ^[0-9a-f]{40}$ ]]; then
    printf '::error::game_commit "%s" is not a full 40-character lowercase riftal-game sha\n' "$input"
    return 1
  fi
  if [ "$2" != release ]; then
    printf '::error::game_commit names the commit of a release, and this run is %s\n' "$2"
    return 1
  fi
  printf '%s\n' "$input"
}

# $1 a riftal-game tree, $2 the snapshot, default images/riftal-game-snapshot.
# Succeeds only when each plugin's resources/config.yml is the same bytes in
# both. The snapshot is what the instance template is checked against, so a
# commit that changed a config needs the snapshot refreshed in a pull request.
check_snapshot() {
  local game="$1" snap="${2:-$ROOT/images/riftal-game-snapshot}" plugin file bad=0
  for plugin in "${SNAPSHOT_PLUGINS[@]}"; do
    file="$plugin/resources/config.yml"
    if [ ! -f "$game/$file" ]; then
      printf '::error::riftal-game holds no %s\n' "$file"
      bad=1
    elif [ ! -f "$snap/$file" ] || ! cmp -s "$game/$file" "$snap/$file"; then
      printf '::error::%s differs from images/riftal-game-snapshot/%s\n' "$file" "$file"
      bad=1
    fi
  done
  if [ "$bad" -ne 0 ]; then
    printf '::error::refresh the snapshot with images/refresh-riftal-game-snapshot.sh in a pull request, then release from the pin\n'
    return 1
  fi
  printf 'the %s shipped configs equal images/riftal-game-snapshot\n' "${#SNAPSHOT_PLUGINS[@]}"
}

# $1 the commit being built, $2 riftal-game main's head as this job read it, or
# empty when the read key could not read it. Empty leaves the dispatcher's own
# check of main's head, passed in as game_main_commit, as the only one.
check_head() {
  if [ -z "${2:-}" ]; then
    printf '::notice::this job could not read riftal-game main'"'"'s head; only the dispatcher'"'"'s check of it stands\n'
    return 0
  fi
  if ! [[ "$2" =~ ^[0-9a-f]{40}$ ]]; then
    printf '::error::riftal-game main'"'"'s head "%s" is not a full 40-character sha\n' "$2"
    return 1
  fi
  if [ "$1" != "$2" ]; then
    printf '::error::game_commit %s is not riftal-game main'"'"'s head %s; dispatch again with the head\n' "$1" "$2"
    return 1
  fi
  printf 'game_commit %s is riftal-game main'"'"'s head\n' "$1"
}

# $1 a runner label, empty for the default runners.
check_label() {
  [[ "${1:-}" =~ ^[A-Za-z0-9._-]{0,64}$ ]] || { printf '::error::runner_label "%s" is not a label\n' "$1"; return 1; }
}

main() {
  local mode="${1:-}" pin="${2:-}" id="${3:-}" zone dir pinned
  case "$mode" in
    relock | release) ;;
    *) printf 'usage: level-venue.sh relock|release <core pin sha> <expected core image id>\n' >&2; return 2 ;;
  esac
  [[ "$pin" =~ ^[0-9a-f]{40}$ ]] || { printf '::error::pin "%s" is not a full 40-character sha\n' "$pin"; return 1; }
  [[ "$id" =~ ^sha256:[0-9a-f]{64}$ ]] || { printf '::error::image id "%s" is not sha256:<64 hex>\n' "$id"; return 1; }
  [[ "${GAME_COMMIT:-}" =~ ^[0-9a-f]{40}$ ]] || { printf '::error::GAME_COMMIT "%s" is not a full 40-character sha\n' "${GAME_COMMIT:-}"; return 1; }
  for zone in GAME_DIR PLUGINS_DIR; do
    [ -d "${!zone:-}" ] || { printf '::error::%s "%s" is not a directory\n' "$zone" "${!zone:-}"; return 1; }
  done
  if [ "$mode" = release ]; then
    pinned="$(tr -d '[:space:]' < "$ROOT/images/core-image.sha")"
    if [ "$pin" != "$pinned" ]; then
      printf '::error::a release builds on the pin images/core-image.sha names (%s), not %s; merge the pin first\n' "$pinned" "$pin"
      return 1
    fi
    [ -d "${PHARS_DIR:-}" ] || { printf '::error::PHARS_DIR "%s" is not a directory\n' "${PHARS_DIR:-}"; return 1; }
    check_main || return 1
    check_prev || return 1
  fi

  confirm_core "$pin" "$id" || return 1
  find_zones || return 1
  SCRATCH="$(mktemp -d)"
  trap cleanup EXIT
  mkdir "$SCRATCH/committed"
  cp "$LEVELS_DIR"/*.lock.json "$SCRATCH/committed/"

  build_devtools "$pin"
  for zone in "${ZONES[@]}"; do
    build_zone "$pin" "$zone"
  done

  if [ "$mode" = relock ]; then
    print_locks
    return 0
  fi
  compare_locks || return 1
  restore_locks
  release
}

# $1 a workflow. Prints the ref of each step whose repository is
# Riftal-Games/riftal-game, when that ref is a full lowercase sha. A branch or
# tag prints nothing.
workflow_game_commit() {
  awk '
    function flush() {
      if (repo == "Riftal-Games/riftal-game" && length(ref) == 40 && ref ~ /^[0-9a-f]+$/) print ref
      repo = ""; ref = ""
    }
    /^ *- / { flush() }
    {
      line = $0
      sub(/^[ -]*/, "", line)
      sub(/ +#.*$/, "", line)
      sub(/ +$/, "", line)
      if (line ~ /^repository: /) { repo = line; sub(/^repository: */, "", repo) }
      if (line ~ /^ref: /) { ref = line; sub(/^ref: */, "", ref) }
    }
    END { flush() }
  ' "$1"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
    game-commit) workflow_game_commit "${2:?usage: level-venue.sh game-commit <workflow>}" ;;
    resolve-commit) resolve_commit "${2:?usage: level-venue.sh resolve-commit <workflow> <mode> <input>}" "${3:?mode}" "${4-}" ;;
    check-snapshot) check_snapshot "${2:?usage: level-venue.sh check-snapshot <riftal-game tree> [<snapshot>]}" "${3:-}" ;;
    check-head) check_head "${2:?usage: level-venue.sh check-head <commit> <main head or empty>}" "${3-}" ;;
    check-label) check_label "${2-}" ;;
    *) main "$@" ;;
  esac
fi

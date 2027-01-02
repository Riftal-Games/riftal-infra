#!/usr/bin/env bash
# The body of .github/workflows/level-venue.yml: rebuilds the level of every
# zone that has a lock on a core image the runner's daemon already holds, and
# either prints the new locks (relock) or builds the release image from them
# (release). Nothing is pushed, uploaded or pulled.
#
#   level-venue.sh relock|release <core pin sha> <expected core image id>
#
#   ZONE          relock only, optional, the one zone to build and print; without
#                 it every zone that has a lock is built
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
#   LEVELS_MODE   reuse (the default) or rebuild; see "Copying a level" below
#   REUSE_GAME_NOW, REUSE_GAME_THEN, REUSE_INFRA_NOW, REUSE_INFRA_THEN
#                 release only, what `level-venue.sh trees` printed for riftal-game
#                 and riftal-infra at the commit being built (NOW) and at the
#                 commit the last release image names (THEN)
#
# Copying a level: in a release, a zone's level folder is copied out of the
# newest release image this daemon holds, in place of building it, when
# nothing that builds it changed since that image: the zone's committed lock
# holds the content_sha256 the image records for it, the image sits on the
# pinned core image's layers, the trees of the paths in GAME_TREE_PATHS, with
# the worlds list of the mines config, and riftal-infra's shared key (see "What
# a zone's key holds" below) are the same at the image's riftal-game and
# riftal-infra commits as at the commits being built, and the zone's own key is
# the same there too. Anything missing, unreadable or different builds that
# zone, and a different shared key builds every zone. The copy
# is checked on the way: its manifest must hold the lock's content_sha256 and
# the tree_sha256 the image's levels label records, and its files must hash to
# that tree_sha256, or the run fails. release-image.sh then checks the build volume
# as it checks a built one. The log names each zone, copied from which tag or
# built and why. A relock never copies, and LEVELS_MODE=rebuild builds every zone.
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
#   level-venue.sh donor <core pin sha>
#       key=value lines tag, game and infra of the release image levels would
#       be copied from, nothing when there is none
#   level-venue.sh trees game|infra <git work tree> <revision>
#       the commit and the tree of each compared path there, or for infra its
#       shared key and each zone's key, on one line, or a failure when git
#       cannot read them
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

# $1 the workflow's zone input. Succeeds only when it is the name of a zone that
# has a committed lock. The input is compared with the names as text, never
# expanded into a command or a path.
check_zone() {
  local found
  if ! [[ "${1:-}" =~ ^[a-z0-9_]{1,32}$ ]]; then
    printf '::error::zone "%s" is not a zone name\n' "${1:-}"
    return 1
  fi
  find_zones || return 1
  for found in "${ZONES[@]}"; do
    [ "$found" = "$1" ] && return 0
  done
  printf '::error::zone "%s" has no lock in %s\n' "$1" "$LEVELS_DIR"
  return 1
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

# The riftal-game paths whose trees decide whether a level can be copied.
# DesignBridge is the plugin that builds a level, and lib's Block folder holds
# AtRest, the one class of lib it calls. The mine gate of a build (designer's
# check_mine_gate, ADR 014 item 7) reads the mines config's worlds list and
# each listed fragment in mines/resources/worlds, so those are compared too: a
# copied zone must not skip a gate a build would fail. The rest of the config
# is prices and limits the gate does not read, and it changes too often to
# compare whole. Nothing else in riftal-game changes a built level.
GAME_TREE_PATHS=(designbridge lib/src/RiftalGames/Lib/Block mines/resources/worlds)
MINES_CONFIG=mines/resources/config.yml
# What a zone's key holds. A level is built from designer/ alone, and
# infra_fingerprint splits it in two:
#
#   zone-<zone>       the zone's recipe, each spec its steps name, the folder a
#                     step's spec names as its source or its sets, the zone's own
#                     entries in world_index.json and the checks in checks.yaml
#                     that carry its zone
#   designer-shared   every other file of designer/ a build can read: the
#                     toolkit, the palettes, the stack, the specs and folders no
#                     recipe names, the rest of the index and the checks no zone
#                     owns
#
# A file two recipes name sits in both zones' keys. Locks, tests, the reports
# and snapshots folders and markdown files are read by no build and sit in
# neither. A path that cannot be shown to belong to a zone is shared.
INFRA_INERT_DIRS=(designer/tests designer/reports designer/snapshots)
# A source or sets folder inside one of these would claim the toolkit or other
# zones' files, so it is refused and every zone is built.
INFRA_UNOWNED_DIRS=(designer levels specs stack tests reports snapshots)

# $1 a level folder. Prints the tree hash seed-levels.sh checks it against,
# computed as release-image.sh does.
tree_sha256() {
  (
    cd "$1"
    find . -type f ! -path ./level-manifest.json -printf '%P\0' | LC_ALL=C sort -z | xargs -0 -r sha256sum -- | sha256sum | cut -d' ' -f1
  )
}

# $1 a level manifest, $2 the key. Prints the one hex digest the build wrote on
# its own line, nothing when the key is missing or repeated: the parse
# release-image.sh and seed-levels.sh make.
manifest_digest() {
  local found
  found="$(sed -n "s/^ *\"$2\": *\"\\([0-9a-f]\\{64\\}\\)\",\\{0,1\\} *\$/\\1/p" "$1")"
  if [ "$(printf '%s' "$found" | grep -c .)" -eq 1 ]; then
    printf '%s' "$found"
  fi
}

# $1 a git work tree, $2 a revision, then paths. Prints the revision's commit and
# each path's tree there on one line, "<commit> <path>=<tree> ...", or fails
# when git cannot name them. A shallow checkout holds only its own commit, so
# any other revision fails here and the zones are built.
tree_fingerprint() {
  local dir="$1" rev="$2" commit tree path out
  shift 2
  commit="$(git -C "$dir" rev-parse --verify --quiet "$rev^{commit}")" || return 1
  [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || return 1
  out="$commit"
  for path in "$@"; do
    tree="$(git -C "$dir" rev-parse --verify --quiet "$commit:$path")" || return 1
    [[ "$tree" =~ ^[0-9a-f]{40}$ ]] || return 1
    out+=" $path=$tree"
  done
  printf '%s\n' "$out"
}

# $1 a git work tree, $2 a commit. Prints the sha256 of the mines config's top
# level worlds: block without its comment and blank lines, and fails when the
# commit has no such block.
mines_worlds_digest() {
  local block
  block="$(git -C "$1" show "$2:$MINES_CONFIG" 2>/dev/null \
    | awk '/^worlds:/ { f = 1; print; next } f && /^[^ \t#]/ { exit } f && /^[ \t]*(#|$)/ { next } f { print }')" || return 1
  [ -n "$block" ] || return 1
  printf '%s\n' "$block" | sha256sum | cut -d' ' -f1
}

# $1 a git work tree, $2 a revision. tree_fingerprint of GAME_TREE_PATHS, then
# mines-worlds=<mines_worlds_digest>.
game_fingerprint() {
  local fp digest
  fp="$(tree_fingerprint "$1" "$2" "${GAME_TREE_PATHS[@]}")" || return 1
  digest="$(mines_worlds_digest "$1" "${fp%% *}")" || return 1
  printf '%s mines-worlds=%s\n' "$fp" "$digest"
}

# $1 a git work tree, $2 a commit. Prints "<path> <blob>" for every file under
# designer/, and fails when there is none or a path holds a newline.
designer_files() {
  local rec meta path type sha n=0
  while IFS= read -r -d '' rec; do
    meta="${rec%%$'\t'*}"
    path="${rec#*$'\t'}"
    read -r _ type sha <<<"$meta"
    [ "$type" = blob ] || continue
    [[ "$path" != *$'\n'* ]] || return 1
    printf '%s %s\n' "$path" "$sha"
    n=$((n + 1))
  done < <(git -C "$1" ls-tree -r -z --full-tree "$2" designer/)
  [ "$n" -gt 0 ]
}

# $1 a path under designer/. Succeeds for a file no build reads.
infra_inert() {
  local dir
  [[ "$1" == *.md ]] && return 0
  [[ "$1" =~ ^designer/levels/[^/]+\.lock\.json$ ]] && return 0
  for dir in "${INFRA_INERT_DIRS[@]}"; do
    [[ "$1" == "$dir"/* ]] && return 0
  done
  return 1
}

# $1 the zones, comma separated, stdin checks.yaml. Prints each line of the file
# behind its part and a tab: a check carrying a zone: line is that zone's when
# the zone is one of the zones, and every other line, a check that carries no
# zone included, is shared.
checks_parts() {
  awk -v zones=",$1," '
    function flush(   label, i) {
      if (inItem) {
        label = (zone != "" && index(zones, "," zone ",") > 0) ? zone : "shared"
        for (i = 1; i <= n; i++) print label "\t" held[i]
      }
      n = 0; zone = ""; inItem = 0
    }
    /^  - / { flush(); inItem = 1 }
    /^[^ \t#]/ { flush() }
    {
      if (!inItem) {
        print "shared\t" $0
      } else {
        held[++n] = $0
        if ($0 ~ /^(  - |    )zone: *[a-z0-9_]+ *$/) {
          zone = $0
          sub(/^(  - |    )zone: */, "", zone)
          sub(/ *$/, "", zone)
        }
      }
    }
    END { flush() }
  '
}

# jq filters. A path or folder a recipe or spec names is plain and stays in
# designer/, or the filter fails.
JQ_OK='def ok: type == "string" and test("^[A-Za-z0-9_][A-Za-z0-9_./-]*$") and (contains("..") | not);'
JQ_SPECS="$JQ_OK"'[.steps[].spec | if ok then . else error("spec") end] | if length > 0 then join(" ") else error("steps") end'
JQ_FOLDERS="$JQ_OK"'if type == "object" then [.source?, .sets?] | map(select(. != null)) | if all(ok) then join(" ") else error("folder") end else "" end'

# $1 a git work tree, $2 a revision. Prints the revision's commit, the key of
# what every zone shares and the key of each zone's own inputs, on one line,
# "<commit> designer-shared=<sha1> zone-<zone>=<sha1> ...", the keys that "What
# a zone's key holds" describes. Fails when git cannot name the commit, a
# recipe, a spec or a folder a spec names, or when a folder would claim the
# toolkit, so that every zone is built.
infra_fingerprint() {
  local dir="$1" rev="$2" commit files line path spec folder d found tmp out i zone
  local index_body checks_body zones_json zones_csv shared_files shared_index
  local -A blob=() claimed=() own=() spec_folders=() chk=()
  local -a zones=() recipe_sha=() recipes=() spec_names=() spec_sha=() spec_dirs=() sorted=() idx_zone=() keys=() words=()
  commit="$(git -C "$dir" rev-parse --verify --quiet "$rev^{commit}")" || return 1
  [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || return 1
  files="$(designer_files "$dir" "$commit")" || return 1
  while IFS= read -r line; do
    blob["${line% *}"]="${line##* }"
  done <<<"$files"
  mapfile -t sorted < <(printf '%s\n' "${!blob[@]}" | LC_ALL=C sort)
  for path in "${sorted[@]}"; do
    if [[ "$path" =~ ^designer/levels/([a-z0-9_]+)\.json$ ]]; then
      zones+=("${BASH_REMATCH[1]}")
      recipe_sha+=("${blob["$path"]}")
    fi
  done
  [ "${#zones[@]}" -gt 0 ] || return 1

  mapfile -t recipes < <(git -C "$dir" show "${recipe_sha[@]}" | jq -r "$JQ_SPECS" | tr -d '\r')
  [ "${#recipes[@]}" -eq "${#zones[@]}" ] || return 1
  local -A seen=()
  for i in "${!zones[@]}"; do
    own["${zones[i]}|designer/levels/${zones[i]}.json"]=1
    claimed["designer/levels/${zones[i]}.json"]=1
    read -ra words <<<"${recipes[i]}"
    for spec in "${words[@]}"; do
      path="designer/$spec"
      [ -n "${blob["$path"]:-}" ] || return 1
      own["${zones[i]}|$path"]=1
      claimed["$path"]=1
      if [ -z "${seen["$path"]:-}" ]; then
        seen["$path"]=1
        spec_names+=("$path")
        spec_sha+=("${blob["$path"]}")
      fi
    done
  done

  mapfile -t spec_dirs < <(git -C "$dir" show "${spec_sha[@]}" | jq -r "$JQ_FOLDERS" | tr -d '\r')
  [ "${#spec_dirs[@]}" -eq "${#spec_names[@]}" ] || return 1
  for i in "${!spec_names[@]}"; do
    read -ra words <<<"${spec_dirs[i]}"
    for folder in "${words[@]}"; do
      folder="${folder%/}"
      for d in "${INFRA_UNOWNED_DIRS[@]}"; do
        [ "${folder%%/*}" != "$d" ] || return 1
      done
      spec_folders["${spec_names[i]}"]+="$folder "
    done
  done
  for zone in "${zones[@]}"; do
    for spec in "${spec_names[@]}"; do
      [ -n "${own["$zone|$spec"]:-}" ] || continue
      for folder in ${spec_folders["$spec"]:-}; do
        found=0
        for path in "${sorted[@]}"; do
          if [[ "$path" == "designer/$folder/"* ]]; then
            own["$zone|$path"]=1
            claimed["$path"]=1
            found=1
          fi
        done
        [ "$found" -eq 1 ] || return 1
      done
    done
  done

  [ -n "${blob[designer/world_index.json]:-}" ] && [ -n "${blob[designer/checks.yaml]:-}" ] || return 1
  index_body="$(git -C "$dir" cat-file blob "${blob[designer/world_index.json]}")" || return 1
  checks_body="$(git -C "$dir" cat-file blob "${blob[designer/checks.yaml]}")" || return 1
  zones_csv="$(IFS=,; printf '%s' "${zones[*]}")"
  zones_json="[\"${zones_csv//,/\",\"}\"]"
  shared_index="$(jq -S -c --argjson z "$zones_json" '
    del(.updated)
    | .locations |= map(select((.world | IN($z[])) | not))
    | .regions |= map(select((.world | IN($z[])) | not))
    | .worlds |= map(select((.name | IN($z[])) | not))' <<<"$index_body")" || return 1
  mapfile -t idx_zone < <(jq -S -c --argjson z "$zones_json" '$z[] as $zone | {
    locations: [.locations[] | select(.world == $zone)],
    regions: [.regions[] | select(.world == $zone)],
    worlds: [.worlds[] | select(.name == $zone)]}' <<<"$index_body")
  [ "${#idx_zone[@]}" -eq "${#zones[@]}" ] || return 1
  while IFS= read -r line; do
    chk["${line%%$'\t'*}"]+="${line#*$'\t'}"$'\n'
  done < <(checks_parts "$zones_csv" <<<"$checks_body")

  tmp="$(mktemp -d)" || return 1
  shared_files=""
  for path in "${sorted[@]}"; do
    [ -z "${claimed["$path"]:-}" ] || continue
    [ "$path" != designer/world_index.json ] && [ "$path" != designer/checks.yaml ] || continue
    infra_inert "$path" || shared_files+="$path ${blob["$path"]}"$'\n'
  done
  printf 'files\n%sindex\n%s\nchecks\n%s' "$shared_files" "$shared_index" "${chk[shared]:-}" > "$tmp/shared"
  keys=(shared)
  for i in "${!zones[@]}"; do
    shared_files=""
    for path in "${sorted[@]}"; do
      [ -n "${own["${zones[i]}|$path"]:-}" ] || continue
      infra_inert "$path" || shared_files+="$path ${blob["$path"]}"$'\n'
    done
    printf 'files\n%sindex\n%s\nchecks\n%s' "$shared_files" "${idx_zone[i]}" "${chk["${zones[i]}"]:-}" > "$tmp/zone-$i"
    keys+=("zone-$i")
  done
  mapfile -t keys < <(printf '%s\n' "${keys[@]}" | (cd "$tmp" && git hash-object --no-filters --stdin-paths))
  rm -rf "$tmp"
  [ "${#keys[@]}" -eq $((${#zones[@]} + 1)) ] || return 1
  out="$commit designer-shared=${keys[0]}"
  for i in "${!zones[@]}"; do
    out+=" zone-${zones[i]}=${keys[i + 1]}"
  done
  printf '%s\n' "$out"
}

# Prints the newest image of the release repository on this daemon, nothing
# when it holds none. Any image picked is checked in full before a level is
# taken from it, so an order that is not exact only costs a build.
find_donor() {
  local tag created best="" best_at=""
  while IFS= read -r tag; do
    [[ "$tag" =~ ^[a-z0-9_./-]+:[A-Za-z0-9_.-]+$ ]] || continue
    created="$(docker image inspect --format '{{.Created}}' "$tag" 2>/dev/null)" || continue
    if [ -z "$best" ] || [[ "$created" > "$best_at" ]]; then
      best="$tag"
      best_at="$created"
    fi
  done < <(docker image ls --format '{{.Repository}}:{{.Tag}}' "${RELEASE_IMAGE:-riftal/pocketmine-mp}" 2>/dev/null || true)
  [ -z "$best" ] || printf '%s\n' "$best"
}

# $1 an image, $2 a label. Prints its value, nothing when it has none.
image_label() {
  local value
  value="$(docker image inspect --format "{{index .Config.Labels \"$2\"}}" "$1" 2>/dev/null)" || value=""
  [ "$value" != "<no value>" ] || value=""
  printf '%s' "$value"
}

# Prints key=value lines for the tag of the newest release image and the
# riftal-game and riftal-infra commits its labels name, when both are full shas.
donor_commits() {
  local tag game infra
  tag="$(find_donor)"
  [ -n "$tag" ] || return 0
  game="$(image_label "$tag" org.riftal.game-commit)"
  infra="$(image_label "$tag" org.riftal.infra-commit)"
  if [[ "$game" =~ ^[0-9a-f]{40}$ ]] && [[ "$infra" =~ ^[0-9a-f]{40}$ ]]; then
    printf 'tag=%s\ngame=%s\ninfra=%s\n' "$tag" "$game" "$infra"
  fi
}

# $1 the core image, $2 another image. Succeeds when the layers of the first
# are the first layers of the second, which no label or tag can say.
built_on() {
  local core img
  core="$(docker image inspect --format '{{json .RootFS.Layers}}' "$1" 2>/dev/null)" || return 1
  img="$(docker image inspect --format '{{json .RootFS.Layers}}' "$2" 2>/dev/null)" || return 1
  jq -en --argjson core "$core" --argjson img "$img" \
    '($core | length) > 0 and ($img[0:($core | length)] == $core)' >/dev/null 2>&1
}

# $1 a repository's name, $2 and $3 what tree_fingerprint printed for the
# commit being built and for the donor's, $4 the donor's commit, $5 the commit
# being built, empty to take it from $2. Prints why the two differ, nothing when
# every compared tree is the same. The zone-<zone> entries of riftal-infra are
# each zone's own and are read by zone_inputs_differ.
trees_differ() {
  local name="$1" now="$2" then="$3" donor="$4" built="${5:-${2%% *}}" entry differ=""
  if [ -z "$now" ] || [ "${now%% *}" != "$built" ]; then
    printf 'the trees of %s%s could not be read' "$name" "${built:+ $built}"
    return 0
  fi
  if [ "$donor" = "$built" ]; then
    return 0
  fi
  if [ -z "$then" ] || [ "${then%% *}" != "$donor" ]; then
    printf 'the trees of %s %s, the release image'"'"'s, could not be read' "$name" "$donor"
    return 0
  fi
  for entry in ${now#* }; do
    case "$entry" in zone-*) continue ;; esac
    case " ${then#* } " in
      *" $entry "*) ;;
      *) differ+="${differ:+, }${entry%%=*}" ;;
    esac
  done
  [ -z "$differ" ] || printf '%s %s differs between %s and %s' "$name" "$differ" "$donor" "$built"
}

# $1 the mode, $2 the pin sha. Sets REUSE_TAG to the release image the levels
# are copied from and REUSE_LEVELS to its org.riftal.levels label, or leaves
# REUSE_TAG empty and REUSE_WHY naming what stops every zone from being copied.
decide_reuse() {
  local tag game infra core why
  REUSE_TAG="" REUSE_LEVELS="" REUSE_WHY="" REUSE_INFRA_DONOR=""
  case "${LEVELS_MODE:-reuse}" in
    reuse) ;;
    rebuild) REUSE_WHY="levels is rebuild"; return 0 ;;
    *) printf '::error::levels "%s" is neither reuse nor rebuild\n' "${LEVELS_MODE:-}"; return 1 ;;
  esac
  if [ "$1" != release ]; then
    REUSE_WHY="a relock never copies a level"
    return 0
  fi
  tag="$(find_donor)"
  if [ -z "$tag" ]; then
    REUSE_WHY="this daemon holds no release image"
    return 0
  fi
  game="$(image_label "$tag" org.riftal.game-commit)"
  infra="$(image_label "$tag" org.riftal.infra-commit)"
  REUSE_INFRA_DONOR="$infra"
  core="$(image_label "$tag" org.riftal.core-image)"
  REUSE_LEVELS="$(image_label "$tag" org.riftal.levels)"
  if ! [[ "$game" =~ ^[0-9a-f]{40}$ ]] || ! [[ "$infra" =~ ^[0-9a-f]{40}$ ]] || [ -z "$core" ] || [ -z "$REUSE_LEVELS" ]; then
    REUSE_WHY="$tag lacks a full org.riftal.game-commit and infra-commit, a core-image or a levels label"
    return 0
  fi
  if [ "$core" != "local-pocketmine-mp:$2" ]; then
    REUSE_WHY="$tag was built on core image $core, not the pinned local-pocketmine-mp:$2"
    return 0
  fi
  if ! built_on "local-pocketmine-mp:$2" "$tag"; then
    REUSE_WHY="$tag is not built on the layers of the pinned local-pocketmine-mp:$2 on this daemon"
    return 0
  fi
  why="$(trees_differ riftal-game "${REUSE_GAME_NOW:-}" "${REUSE_GAME_THEN:-}" "$game" "$GAME_COMMIT")"
  if [ -z "$why" ]; then
    why="$(trees_differ riftal-infra "${REUSE_INFRA_NOW:-}" "${REUSE_INFRA_THEN:-}" "$infra" "")"
  fi
  if [ -n "$why" ]; then
    REUSE_WHY="$why"
    return 0
  fi
  REUSE_TAG="$tag"
}

# $1 a zone. Prints why its own key, which "What a zone's key holds" describes,
# differs between the release image's riftal-infra commit and the commit being
# built, nothing when it is the same or when both are the one commit.
zone_inputs_differ() {
  local key="zone-$1" all_now="${REUSE_INFRA_NOW:-}" all_then="${REUSE_INFRA_THEN:-}" now="" then="" entry
  local built="${all_now%% *}"
  [ "$REUSE_INFRA_DONOR" != "$built" ] || return 0
  for entry in ${all_now#* }; do
    if [ "${entry%%=*}" = "$key" ]; then now="${entry#*=}"; fi
  done
  for entry in ${all_then#* }; do
    if [ "${entry%%=*}" = "$key" ]; then then="${entry#*=}"; fi
  done
  if [ -z "$now" ] || [ -z "$then" ]; then
    printf 'its inputs could not be read at riftal-infra %s or %s' "$REUSE_INFRA_DONOR" "$built"
  elif [ "$now" != "$then" ]; then
    printf 'its recipe, specs, data or checks differ between riftal-infra %s and %s' "$REUSE_INFRA_DONOR" "$built"
  fi
}

# $1 the zone. Prints "<content_sha256>:<tree_sha256>" as the donor's levels
# label records it, nothing when the label names no such zone or a malformed pair.
donor_pair() {
  local entry pair
  while IFS= read -r entry; do
    [ "${entry%%=*}" = "$1" ] || continue
    pair="${entry#*=}"
    if [[ "$pair" =~ ^[0-9a-f]{64}:[0-9a-f]{64}$ ]]; then
      printf '%s' "$pair"
    fi
    return 0
  done < <(printf '%s\n' "$REUSE_LEVELS" | tr ',' '\n')
}

# $1 a zone. Prints why its level cannot be copied, nothing when it can.
zone_reuse_why() {
  local want have
  want="$(lock_digest "$SCRATCH/committed/$1.lock.json")"
  have="$(donor_pair "$1")"
  have="${have%%:*}"
  if [ -z "$want" ]; then
    printf 'its committed lock holds no single content_sha256'
  elif [ -z "$have" ]; then
    printf '%s records no level for it' "$REUSE_TAG"
  elif [ "$have" != "$want" ]; then
    printf 'its lock holds content_sha256 %s and %s holds %s' "$want" "$REUSE_TAG" "$have"
  else
    zone_inputs_differ "$1"
  fi
}

# $1 the pin sha, $2 a zone. Copies the zone's level folder out of REUSE_TAG
# into its build volume and checks it as release-image.sh does: the manifest
# holds the lock's content_sha256 and the files hash to the manifest's
# tree_sha256. Returns 0 for a copy that passed, 1 when the folder could not be
# copied, and 2, after an ::error::, for a copy that failed the check. The
# volume is written only from a folder that passed.
copy_zone() {
  local dir="$SCRATCH/donor/$2" vol="riftal_smoke_level_$2" content tree want odd pair
  mkdir -p "$dir" || return 1
  docker volume rm -f "$vol" >/dev/null 2>&1 || true
  if docker volume inspect "$vol" >/dev/null 2>&1; then
    return 1
  fi
  if ! docker run --rm -m 1g --cpus 1 --network none --entrypoint tar "$REUSE_TAG" -C "/etc/riftal/levels/$2" -cf - . \
    | tar -xf - -C "$dir" --no-same-owner; then
    return 1
  fi
  chmod -R u+rwX "$dir" || return 1
  odd="$(find "$dir" ! -type f ! -type d -print -quit)" || return 1
  if [ -n "$odd" ]; then
    printf '::error::zone %s: %s in %s is neither a regular file nor a directory\n' "$2" "${odd#"$dir"/}" "$REUSE_TAG"
    return 2
  fi
  content="$(manifest_digest "$dir/level-manifest.json" content_sha256 2>/dev/null)" || content=""
  tree="$(manifest_digest "$dir/level-manifest.json" tree_sha256 2>/dev/null)" || tree=""
  want="$(lock_digest "$SCRATCH/committed/$2.lock.json")"
  if [ -z "$content" ] || [ -z "$tree" ]; then
    printf '::error::zone %s: the level in %s holds no level-manifest.json with one tree_sha256 and one content_sha256\n' "$2" "$REUSE_TAG"
    return 2
  fi
  if [ "$content" != "$want" ]; then
    printf '::error::zone %s: the manifest in %s holds content_sha256 %s and the lock holds %s\n' "$2" "$REUSE_TAG" "$content" "$want"
    return 2
  fi
  pair="$(donor_pair "$2")"
  if [ "$tree" != "${pair#*:}" ]; then
    printf '::error::zone %s: the manifest in %s holds tree_sha256 %s and the levels label of the image holds %s\n' "$2" "$REUSE_TAG" "$tree" "${pair#*:}"
    return 2
  fi
  if [ "$(tree_sha256 "$dir")" != "$tree" ]; then
    printf '::error::zone %s: the files of the level in %s do not hash to the %s its manifest names\n' "$2" "$REUSE_TAG" "$tree"
    return 2
  fi
  if ! tar -C "$dir" -cf - . \
    | docker run --rm -i -m 1g --cpus 1 --network none -v "$vol:/data" --entrypoint tar "local-pocketmine-mp:$1" -C /data -xf - --no-same-owner; then
    docker volume rm -f "$vol" >/dev/null 2>&1 || true
    return 1
  fi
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
# read it, is a full sha equal to GAME_COMMIT. It cannot tell whether the
# dispatcher read main's head correctly; check_head compares GAME_COMMIT with a
# head this job read itself, when its key can read riftal-game's main.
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
      printf '::error::no riftal-game commit is pinned in this workflow\n' >&2
      return 1
    fi
    printf '%s\n' "$pinned"
    return 0
  fi
  if ! [[ "$input" =~ ^[0-9a-f]{40}$ ]]; then
    printf '::error::game_commit "%s" is not a full 40-character lowercase riftal-game sha\n' "$input" >&2
    return 1
  fi
  if [ "$2" != release ]; then
    printf '::error::game_commit names the commit of a release, and this run is %s\n' "$2" >&2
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
  local mode="${1:-}" pin="${2:-}" id="${3:-}" zone dir pinned why copied copy_status
  case "$mode" in
    relock | release) ;;
    *) printf 'usage: level-venue.sh relock|release <core pin sha> <expected core image id>\n' >&2; return 2 ;;
  esac
  if [ -n "${ZONE:-}" ] && [ "$mode" != relock ]; then
    printf '::error::a zone is for a relock, and this run is %s\n' "$mode"
    return 1
  fi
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
  if [ -n "${ZONE:-}" ]; then
    check_zone "$ZONE" || return 1
    ZONES=("$ZONE")
  else
    find_zones || return 1
  fi
  SCRATCH="$(mktemp -d)"
  trap cleanup EXIT
  mkdir "$SCRATCH/committed"
  cp "$LEVELS_DIR"/*.lock.json "$SCRATCH/committed/"

  decide_reuse "$mode" "$pin" || return 1
  if [ -n "$REUSE_TAG" ]; then
    printf 'release image to take unchanged levels from: %s\n' "$REUSE_TAG"
  else
    printf 'no level is copied: %s\n' "$REUSE_WHY"
  fi
  for zone in "${ZONES[@]}"; do
    why="$REUSE_WHY"
    [ -z "$REUSE_TAG" ] || why="$(zone_reuse_why "$zone")"
    copied=0
    if [ -z "$why" ]; then
      copy_status=0
      copy_zone "$pin" "$zone" || copy_status=$?
      case "$copy_status" in
        0) copied=1 ;;
        2) printf '::error::dispatch with levels set to rebuild to build every level instead\n'; return 1 ;;
        *) why="its level could not be copied out of $REUSE_TAG" ;;
      esac
    fi
    if [ "$copied" -eq 1 ]; then
      printf 'zone %s: copied from %s\n' "$zone" "$REUSE_TAG"
      continue
    fi
    printf 'zone %s: built, %s\n' "$zone" "$why"
    build_devtools "$pin" || return 1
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
    check-zone) check_zone "${2-}" ;;
    donor) [[ "${2:-}" =~ ^[0-9a-f]{40}$ ]] || { printf '::error::pin "%s" is not a full 40-character sha\n' "${2:-}" >&2; exit 1; }; donor_commits ;;
    trees)
      case "${2:-}" in
        game) game_fingerprint "${3:?usage: level-venue.sh trees game|infra <git work tree> <revision>}" "${4:?revision}" ;;
        infra) infra_fingerprint "${3:?usage: level-venue.sh trees game|infra <git work tree> <revision>}" "${4:?revision}" ;;
        *) printf 'usage: level-venue.sh trees game|infra <git work tree> <revision>\n' >&2; exit 2 ;;
      esac ;;
    *) main "$@" ;;
  esac
fi
